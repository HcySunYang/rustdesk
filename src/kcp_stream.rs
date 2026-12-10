use hbb_common::{
    anyhow,
    bytes::{Bytes, BytesMut},
    bytes_codec::BytesCodec,
    config, log,
    tcp::{DynTcpStream, FramedStream},
    tokio::{self, net::UdpSocket, sync::mpsc, sync::oneshot},
    tokio_util, ResultType, Stream,
};
use kcp_sys::{
    endpoint::{ConnId, KcpEndpoint},
    packet_def::{KcpPacket, KcpPacketHeader},
    stream,
};
use std::{
    net::SocketAddr,
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc,
    },
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KcpTuningProfile {
    Legacy,
    VibeP2p,
}

const VIBE_P2P_KEEPALIVE_INTERVAL: std::time::Duration = std::time::Duration::from_secs(15);
const VIBE_P2P_KEEPALIVE_PACKET: &[u8; 4] = b"VRKA";
const VIBE_P2P_PUNCH_MAGIC: &[u8; 4] = b"VRP1";
const VIBE_P2P_PUNCH_LEN: usize = 36;
const IKCP_OVERHEAD: usize = 24;
const IKCP_CMD_PUSH: u8 = 81;
const KCP_LOSS_MIN_INTERVAL_SAMPLES: u64 = 5;

#[derive(Default)]
struct KcpLossCounters {
    rx_push_segments: AtomicU64,
    rx_loss_events: AtomicU64,
    io_errors: AtomicU64,
}

impl KcpLossCounters {
    fn take_interval_loss_pct(&self) -> Option<f32> {
        let segs = self.rx_push_segments.swap(0, Ordering::Relaxed);
        let loss = self.rx_loss_events.swap(0, Ordering::Relaxed);
        let errs = self.io_errors.swap(0, Ordering::Relaxed);
        let total = segs.saturating_add(errs);
        if total < KCP_LOSS_MIN_INTERVAL_SAMPLES {
            return None;
        }
        let pct = ((loss.saturating_add(errs)) as f32 * 100.0) / (total as f32);
        Some(pct.clamp(0.0, 100.0))
    }
}

/// Zero-allocation 256-sequence sliding bitmap tracking inbound KCP `IKCP_CMD_PUSH` segments
/// to estimate downlink UDP loss/retransmission rate without modifying `kcp-sys`.
#[derive(Default)]
struct KcpSeqTracker {
    max_sn: Option<u32>,
    bitmap: [u64; 4],
}

impl KcpSeqTracker {
    fn shift_left(&mut self, shift: u32) {
        if shift == 0 {
            return;
        }
        if shift >= 256 {
            self.bitmap = [0; 4];
            return;
        }
        let word_shift = (shift / 64) as usize;
        let bit_shift = shift % 64;
        let mut next = [0u64; 4];
        for i in 0..4 {
            let dst = i + word_shift;
            if dst < 4 {
                next[dst] |= self.bitmap[i] << bit_shift;
            }
            if bit_shift > 0 && dst + 1 < 4 {
                next[dst + 1] |= self.bitmap[i] >> (64 - bit_shift);
            }
        }
        self.bitmap = next;
    }

    fn is_seen(&self, behind: u32) -> bool {
        if behind >= 256 {
            return false;
        }
        let word = (behind / 64) as usize;
        let bit = behind % 64;
        (self.bitmap[word] & (1u64 << bit)) != 0
    }

    fn mark_seen(&mut self, behind: u32) {
        if behind >= 256 {
            return;
        }
        let word = (behind / 64) as usize;
        let bit = behind % 64;
        self.bitmap[word] |= 1u64 << bit;
    }

    /// Observes one `IKCP_CMD_PUSH` sequence number and returns `true` if it represents a
    /// duplicate or late retransmission (arriving >= 2 segments behind `max_sn`).
    fn observe_sn(&mut self, sn: u32) -> bool {
        let Some(max_sn) = self.max_sn else {
            self.max_sn = Some(sn);
            self.bitmap = [1, 0, 0, 0];
            return false;
        };
        let diff = sn.wrapping_sub(max_sn) as i32;
        if diff > 0 {
            self.shift_left(diff as u32);
            self.mark_seen(0);
            self.max_sn = Some(sn);
            false
        } else {
            let behind = diff.unsigned_abs();
            let dup = self.is_seen(behind);
            self.mark_seen(behind);
            // Tolerate benign 1-packet reordering (`behind == 1 && !dup`); count duplicates and
            // late arrivals >= 2 segments behind `max_sn` as retransmissions after UDP loss.
            dup || behind >= 2
        }
    }

    fn observe_kcp_payload(&mut self, payload: &[u8], counters: &KcpLossCounters) {
        let mut offset = 0usize;
        while offset.saturating_add(IKCP_OVERHEAD) <= payload.len() {
            let cmd = payload[offset + 4];
            let sn = u32::from_le_bytes([
                payload[offset + 12],
                payload[offset + 13],
                payload[offset + 14],
                payload[offset + 15],
            ]);
            let seg_len = u32::from_le_bytes([
                payload[offset + 20],
                payload[offset + 21],
                payload[offset + 22],
                payload[offset + 23],
            ]) as usize;
            let next_offset = match offset
                .checked_add(IKCP_OVERHEAD)
                .and_then(|v| v.checked_add(seg_len))
            {
                Some(v) if v <= payload.len() => v,
                _ => break,
            };
            if cmd == IKCP_CMD_PUSH {
                counters.rx_push_segments.fetch_add(1, Ordering::Relaxed);
                if self.observe_sn(sn) {
                    counters.rx_loss_events.fetch_add(1, Ordering::Relaxed);
                }
            }
            offset = next_offset;
        }
    }
}

pub struct KcpStream {
    endpoint: KcpEndpoint,
    conn_id: ConnId,
    stop_sender: Option<oneshot::Sender<()>>,
    loss_counters: Arc<KcpLossCounters>,
}

const KCP_IO_ERR_LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(5);
static KCP_SEND_ERR_LOG: hbb_common::log_throttle::LogThrottle =
    hbb_common::log_throttle::LogThrottle::new(KCP_IO_ERR_LOG_INTERVAL);
static KCP_RECV_ERR_LOG: hbb_common::log_throttle::LogThrottle =
    hbb_common::log_throttle::LogThrottle::new(KCP_IO_ERR_LOG_INTERVAL);

impl KcpStream {
    // Opt in to KCP's built-in congestion window (nc=0) instead of the pure turbo profile
    // (nc=1) that has always shipped; see `get_kcp_cc_enabled` for why this is not the default.
    // Sender-side only, so no wire negotiation is needed and either peer may run either profile.
    // Requires kcp-sys from the `rustdesk-patches` branch, which wires the config factory into
    // connection setup (on older revs the factory was stored but never consulted).
    fn apply_kcp_config(endpoint: &mut KcpEndpoint) {
        if crate::get_kcp_cc_enabled() {
            endpoint.set_kcp_config_factory(Box::new(|conv| {
                let mut config = kcp_sys::ffi_safe::KcpConfig::new_turbo(conv);
                config.nc = Some(0);
                config
            }));
        }
    }

    fn apply_kcp_config_for_profile(endpoint: &mut KcpEndpoint, profile: KcpTuningProfile) {
        match profile {
            KcpTuningProfile::Legacy => Self::apply_kcp_config(endpoint),
            KcpTuningProfile::VibeP2p => {
                // Keep KCP turbo mode (`nc=1`) unless user explicitly opts into `allow-kcp-cc`:
                // on ~200ms+ cross-border links, KCP's Reno `nc=0` collapses `cwnd` to 1 on any
                // random UDP loss (~0.4 Mbps + 3s+ queue backlog), whereas `nc=1` + 1024 wnd
                // sustains 30+ Mbps while `VideoQoS` regulates application bitrate/fps.
                let nc = if crate::get_kcp_cc_enabled() { 0 } else { 1 };
                endpoint.set_kcp_config_factory(Box::new(move |conv| {
                    kcp_sys::ffi_safe::KcpConfig {
                        conv,
                        mtu: Some(1200),
                        sndwnd: Some(1024),
                        rcvwnd: Some(1024),
                        nodelay: Some(1),
                        interval: Some(10),
                        resend: Some(2),
                        nc: Some(nc),
                    }
                }));
            }
        }
    }

    fn tune_udp_socket_buffers(udp_socket: &UdpSocket) {
        #[cfg(unix)]
        {
            use std::os::unix::io::AsRawFd;
            let fd = udp_socket.as_raw_fd();
            for opt in [hbb_common::libc::SO_SNDBUF, hbb_common::libc::SO_RCVBUF] {
                for size in [4 * 1024 * 1024_i32, 2 * 1024 * 1024_i32, 1024 * 1024_i32] {
                    let rc = unsafe {
                        hbb_common::libc::setsockopt(
                            fd,
                            hbb_common::libc::SOL_SOCKET,
                            opt,
                            &size as *const hbb_common::libc::c_int
                                as *const hbb_common::libc::c_void,
                            std::mem::size_of::<hbb_common::libc::c_int>()
                                as hbb_common::libc::socklen_t,
                        )
                    };
                    if rc == 0 {
                        break;
                    }
                }
            }
        }
        #[cfg(not(unix))]
        {
            let _ = udp_socket;
        }
    }

    /// How long since a valid packet was last received from the peer, or `None` once the
    /// connection is gone. Answered by the KCP endpoint's own tasks, not by the session's read
    /// loop, so it stays meaningful while that loop is busy sending a large message; and the
    /// endpoint pings an idle peer often enough that silence here means the peer, not quiet.
    pub fn peer_silent_for(&self) -> Option<std::time::Duration> {
        self.endpoint.peer_silent_for(&self.conn_id)
    }

    /// Consumes and returns the estimated downlink UDP packet-loss percentage (`0.0..=100.0`)
    /// over the last reporting interval, or `None` when fewer than 5 KCP data segments arrived.
    pub fn take_interval_loss_pct(&self) -> Option<f32> {
        self.loss_counters.take_interval_loss_pct()
    }

    fn create_framed(stream: stream::KcpStream, local_addr: Option<SocketAddr>) -> Stream {
        Stream::Tcp(FramedStream(
            tokio_util::codec::Framed::new(DynTcpStream(Box::new(stream)), BytesCodec::new()),
            local_addr.unwrap_or(config::Config::get_any_listen_addr(true)),
            None,
            0,
        ))
    }

    pub async fn accept(
        udp_socket: Arc<UdpSocket>,
        timeout: std::time::Duration,
        init_packet: Option<BytesMut>,
    ) -> ResultType<(Self, Stream)> {
        Self::accept_with_profile(udp_socket, timeout, init_packet, KcpTuningProfile::Legacy).await
    }

    pub async fn accept_with_profile(
        udp_socket: Arc<UdpSocket>,
        timeout: std::time::Duration,
        init_packet: Option<BytesMut>,
        profile: KcpTuningProfile,
    ) -> ResultType<(Self, Stream)> {
        if profile == KcpTuningProfile::VibeP2p {
            Self::tune_udp_socket_buffers(&udp_socket);
        }
        let mut endpoint = KcpEndpoint::new();
        Self::apply_kcp_config_for_profile(&mut endpoint, profile);
        endpoint.run().await;

        let (input, output) = (
            endpoint.input_sender(),
            endpoint
                .output_receiver()
                .ok_or_else(|| anyhow::anyhow!("Failed to get output receiver"))?,
        );
        let (stop_sender, stop_receiver) = oneshot::channel();
        let loss_counters = Arc::new(KcpLossCounters::default());
        if let Some(packet) = init_packet {
            if packet.len() >= std::mem::size_of::<KcpPacketHeader>() {
                input.send(packet.into()).await?;
            }
        }
        Self::kcp_io(
            udp_socket.clone(),
            input,
            output,
            stop_receiver,
            profile,
            loss_counters.clone(),
        )
        .await;

        let conn_id = tokio::time::timeout(timeout, endpoint.accept()).await??;
        if let Some(stream) = stream::KcpStream::new(&endpoint, conn_id) {
            Ok((
                Self {
                    endpoint,
                    conn_id,
                    stop_sender: Some(stop_sender),
                    loss_counters,
                },
                Self::create_framed(stream, udp_socket.local_addr().ok()),
            ))
        } else {
            Err(anyhow::anyhow!("Failed to create KcpStream"))
        }
    }

    pub async fn connect(
        udp_socket: Arc<UdpSocket>,
        timeout: std::time::Duration,
    ) -> ResultType<(Self, Stream)> {
        Self::connect_with_profile(udp_socket, timeout, KcpTuningProfile::Legacy).await
    }

    pub async fn connect_with_profile(
        udp_socket: Arc<UdpSocket>,
        timeout: std::time::Duration,
        profile: KcpTuningProfile,
    ) -> ResultType<(Self, Stream)> {
        if profile == KcpTuningProfile::VibeP2p {
            Self::tune_udp_socket_buffers(&udp_socket);
        }
        let mut endpoint = KcpEndpoint::new();
        Self::apply_kcp_config_for_profile(&mut endpoint, profile);
        endpoint.run().await;

        let (input, output) = (
            endpoint.input_sender(),
            endpoint
                .output_receiver()
                .ok_or_else(|| anyhow::anyhow!("Failed to get output receiver"))?,
        );
        let (stop_sender, stop_receiver) = oneshot::channel();
        let loss_counters = Arc::new(KcpLossCounters::default());
        Self::kcp_io(
            udp_socket.clone(),
            input,
            output,
            stop_receiver,
            profile,
            loss_counters.clone(),
        )
        .await;

        let conn_id = endpoint.connect(timeout, 0, 0, Bytes::new()).await?;
        if let Some(stream) = stream::KcpStream::new(&endpoint, conn_id) {
            Ok((
                Self {
                    endpoint,
                    conn_id,
                    stop_sender: Some(stop_sender),
                    loss_counters,
                },
                Self::create_framed(stream, udp_socket.local_addr().ok()),
            ))
        } else {
            Err(anyhow::anyhow!("Failed to create KcpStream"))
        }
    }

    async fn kcp_io(
        udp_socket: Arc<UdpSocket>,
        input: mpsc::Sender<KcpPacket>,
        mut output: mpsc::Receiver<KcpPacket>,
        mut stop_receiver: oneshot::Receiver<()>,
        profile: KcpTuningProfile,
        loss_counters: Arc<KcpLossCounters>,
    ) {
        let udp = udp_socket.clone();
        tokio::spawn(async move {
            let mut buf = vec![0; 1500];
            let mut seq_tracker = KcpSeqTracker::default();
            let keepalive_enabled = profile == KcpTuningProfile::VibeP2p;
            let mut keepalive_tick = tokio::time::interval_at(
                tokio::time::Instant::now() + VIBE_P2P_KEEPALIVE_INTERVAL,
                VIBE_P2P_KEEPALIVE_INTERVAL,
            );
            keepalive_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
            let mut last_tx = std::time::Instant::now();
            // Socket errors are ICMP unreachable on a connected UDP socket — advisory, and
            // routine while a hole forms — so treat them as loss and let KCP's pong timeout reap
            // a link that is really dead. One throttle PER DIRECTION: the error is reported once
            // and cleared, so send-ok/recv-err alternates and a shared counter never fires.
            loop {
                tokio::select! {
                    _ = &mut stop_receiver => {
                        log::debug!("KCP io loop received stop signal");
                        break;
                    }
                    _ = keepalive_tick.tick(), if keepalive_enabled => {
                        if last_tx.elapsed() >= VIBE_P2P_KEEPALIVE_INTERVAL {
                            if let Err(e) = udp.send(VIBE_P2P_KEEPALIVE_PACKET).await {
                                if let Some(n) = KCP_SEND_ERR_LOG.due() {
                                    log::debug!("KCP keepalive send error x{n}, last: {e}");
                                }
                            } else {
                                last_tx = std::time::Instant::now();
                            }
                        }
                    }
                    Some(data) = output.recv() => {
                        if let Err(e) = udp.send(&data.inner()).await {
                            loss_counters.io_errors.fetch_add(1, Ordering::Relaxed);
                            if let Some(n) = KCP_SEND_ERR_LOG.due() {
                                log::debug!("KCP send error x{n} (treated as loss), last: {e}");
                            }
                            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
                        } else if keepalive_enabled {
                            last_tx = std::time::Instant::now();
                        }
                    }
                    result = udp.recv_from(&mut buf) => {
                        match result {
                            Ok((size, _)) => {
                                if size < std::mem::size_of::<KcpPacketHeader>() {
                                    continue;
                                }
                                // Drop trailing VRP1 punch packets (SYN/ACK/CONFIRM retransmissions)
                                // so they never pollute the KCP session after handoff.
                                if keepalive_enabled
                                    && size == VIBE_P2P_PUNCH_LEN
                                    && &buf[..4] == VIBE_P2P_PUNCH_MAGIC
                                {
                                    continue;
                                }
                                let pkt: KcpPacket = BytesMut::from(&buf[..size]).into();
                                if pkt.header().is_data() {
                                    seq_tracker.observe_kcp_payload(pkt.payload(), &loss_counters);
                                }
                                input.send(pkt).await.ok();
                            }
                            Err(e) => {
                                loss_counters.io_errors.fetch_add(1, Ordering::Relaxed);
                                if let Some(n) = KCP_RECV_ERR_LOG.due() {
                                    log::debug!("KCP recv error x{n} (treated as loss), last: {e}");
                                }
                                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
                            }
                        }
                    }
                    else => {
                        log::debug!("KCP endpoint input closed");
                        break;
                    }
                }
            }
        });
    }
}

impl Drop for KcpStream {
    fn drop(&mut self) {
        if let Some(sender) = self.stop_sender.take() {
            let _ = sender.send(());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    async fn connected_pair() -> (Arc<UdpSocket>, Arc<UdpSocket>) {
        let a = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let b = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();
        (Arc::new(a), Arc::new(b))
    }

    async fn establish() -> ((KcpStream, Stream), (KcpStream, Stream)) {
        let (a, b) = connected_pair().await;
        let (accept_res, connect_res) = tokio::join!(
            KcpStream::accept(b, Duration::from_secs(5), None),
            KcpStream::connect(a, Duration::from_secs(5))
        );
        (
            connect_res.expect("connect over loopback"),
            accept_res.expect("accept over loopback"),
        )
    }

    // The full client path over real loopback sockets: handshake through the kcp_io
    // pumps, framed data both ways, then a graceful close. The endpoint guard stays
    // alive across the stream drop so the FIN can go out, and the peer's framed
    // stream must end (BrokenPipe from the kcp reader) instead of hanging.
    #[tokio::test]
    async fn test_kcp_stream_loopback_roundtrip_and_close() {
        let ((_guard_a, mut stream_a), (_guard_b, mut stream_b)) = establish().await;

        stream_a
            .send_bytes(Bytes::from_static(b"ping"))
            .await
            .unwrap();
        let got = stream_b.next_timeout(5000).await.unwrap().unwrap();
        assert_eq!(&got[..], b"ping");

        stream_b
            .send_bytes(Bytes::from_static(b"pong"))
            .await
            .unwrap();
        let got = stream_a.next_timeout(5000).await.unwrap().unwrap();
        assert_eq!(&got[..], b"pong");

        drop(stream_a);
        match stream_b.next_timeout(10_000).await {
            None | Some(Err(_)) => {}
            Some(Ok(data)) => panic!("unexpected data after close: {:?}", data),
        }
    }

    // A writer that queues many frames and closes immediately must not cost the
    // reader any of them: every frame arrives intact, in order, before end-of-stream.
    // This is the client-side pin for the kcp-sys close-tail-drain semantics, through
    // the real BytesCodec framing rustdesk sessions use.
    #[tokio::test]
    async fn test_kcp_stream_close_delivers_all_frames() {
        let ((_guard_a, mut tx), (_guard_b, mut rx)) = establish().await;

        const N: usize = 50;
        let payload = vec![7u8; 32 * 1024];
        for _ in 0..N {
            tx.send_bytes(Bytes::from(payload.clone())).await.unwrap();
        }
        drop(tx);

        let mut got = 0usize;
        loop {
            match rx.next_timeout(10_000).await {
                Some(Ok(data)) => {
                    assert_eq!(data.len(), payload.len(), "frame boundary broken");
                    assert!(data.iter().all(|&b| b == 7), "frame content corrupted");
                    got += 1;
                }
                // BrokenPipe (kcp reader end) or timeout-None both end the stream.
                None | Some(Err(_)) => break,
            }
        }
        assert_eq!(got, N, "graceful close lost frames");
    }

    #[tokio::test]
    async fn test_kcp_stream_vibe_p2p_profile_loopback_roundtrip_and_close() {
        let (a, b) = connected_pair().await;
        let (accept_res, connect_res) = tokio::join!(
            KcpStream::accept_with_profile(
                b,
                Duration::from_secs(5),
                None,
                KcpTuningProfile::VibeP2p
            ),
            KcpStream::connect_with_profile(
                a,
                Duration::from_secs(5),
                KcpTuningProfile::VibeP2p
            ),
        );
        let (_guard_a, mut stream_a) = connect_res.expect("VibeP2p connect over loopback");
        let (_guard_b, mut stream_b) = accept_res.expect("VibeP2p accept over loopback");

        // Verify multi-MTU transfer (16 KiB > 1200B MTU) works cleanly under VibeP2p profile.
        let big = vec![0xA5u8; 16 * 1024];
        stream_a
            .send_bytes(Bytes::from(big.clone()))
            .await
            .unwrap();
        let got = stream_b.next_timeout(5000).await.unwrap().unwrap();
        assert_eq!(&got[..], &big[..]);

        stream_b
            .send_bytes(Bytes::from_static(b"vibe-p2p-ack"))
            .await
            .unwrap();
        let got = stream_a.next_timeout(5000).await.unwrap().unwrap();
        assert_eq!(&got[..], b"vibe-p2p-ack");

        // Real multi-MTU transfer over clean loopback produces >= 5 KCP segments with 0% loss.
        let loss_pct = _guard_b.take_interval_loss_pct();
        assert_eq!(loss_pct, Some(0.0));

        drop(stream_a);
        match stream_b.next_timeout(10_000).await {
            None | Some(Err(_)) => {}
            Some(Ok(data)) => panic!("unexpected data after VibeP2p close: {:?}", data),
        }
    }

    fn make_kcp_push_segment(sn: u32, payload_len: usize) -> Vec<u8> {
        let mut buf = vec![0u8; IKCP_OVERHEAD + payload_len];
        buf[4] = IKCP_CMD_PUSH;
        buf[12..16].copy_from_slice(&sn.to_le_bytes());
        buf[20..24].copy_from_slice(&(payload_len as u32).to_le_bytes());
        buf
    }

    #[test]
    fn kcp_seq_tracker_measures_clean_reordered_and_retransmitted_loss() {
        let mut tracker = KcpSeqTracker::default();
        let counters = KcpLossCounters::default();

        // Fewer than 5 segments returns None (idle screen).
        for sn in 0..4u32 {
            tracker.observe_kcp_payload(&make_kcp_push_segment(sn, 10), &counters);
        }
        assert_eq!(counters.take_interval_loss_pct(), None);

        // Clean in-order + benign 1-packet reordering (10, 12, 11, 13..20) => 0% loss.
        for sn in [10u32, 12, 11, 13, 14, 15, 16, 17, 18, 19] {
            tracker.observe_kcp_payload(&make_kcp_push_segment(sn, 10), &counters);
        }
        assert_eq!(counters.take_interval_loss_pct(), Some(0.0));

        // 10 segments with 2 retransmissions (1 duplicate + 1 late sn >= 2 behind max_sn) => 20%.
        for sn in [20u32, 21, 22, 23, 24, 21, 25, 26, 27, 22] {
            tracker.observe_kcp_payload(&make_kcp_push_segment(sn, 10), &counters);
        }
        let loss = counters.take_interval_loss_pct().unwrap();
        assert!((loss - 20.0).abs() < 0.01, "expected 20.0% loss, got {loss}");
    }
}
