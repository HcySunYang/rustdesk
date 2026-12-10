use crate::vibe_p2p::{
    fast_input::{is_vri1_packet, FastInputChannel, FastInputKeyMaterial, VRI1_MAX_PACKET_LEN},
    fec::{
        decode_feedback_packet, encode_feedback_packet, is_vrf1_packet, FecDecoder, FecEncoder,
        FecMode, VRF1_FLAG_FEEDBACK, VRF1_HDR_LEN,
    },
};
use base::message_proto::Message;
use hbb_common::{
    anyhow,
    bytes::{Bytes, BytesMut},
    bytes_codec::BytesCodec,
    config, log,
    tcp::{DynTcpStream, FramedStream},
    tokio::{
        self,
        net::UdpSocket,
        sync::{mpsc, oneshot},
    },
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
        atomic::{AtomicU32, AtomicU64, AtomicU8, Ordering},
        Arc, Mutex,
    },
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KcpTuningProfile {
    Legacy,
    VibeP2p,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct KcpVibeOptions {
    pub fec_enabled: bool,
    pub fast_input_enabled: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct KcpFecIntervalStats {
    pub effective_loss_pct: Option<f32>,
    pub raw_loss_pct: Option<f32>,
    pub fec_enabled: bool,
    pub fec_mode: String,
    pub fec_recovered_total: u64,
    pub fast_input_active: bool,
}

const VIBE_P2P_KEEPALIVE_INTERVAL: std::time::Duration = std::time::Duration::from_secs(15);
const VIBE_P2P_FEC_FEEDBACK_INTERVAL: std::time::Duration = std::time::Duration::from_secs(1);
const VIBE_P2P_KEEPALIVE_PACKET: &[u8; 4] = b"VRKA";
const VIBE_P2P_PUNCH_MAGIC: &[u8; 4] = b"VRP1";
const VIBE_P2P_PUNCH_LEN: usize = 36;
const IKCP_OVERHEAD: usize = 24;
const IKCP_CMD_PUSH: u8 = 81;
const KCP_LOSS_MIN_INTERVAL_SAMPLES: u64 = 5;
const RAW_LOSS_NONE: u32 = u32::MAX;

struct KcpFecSharedStats {
    last_raw_loss_bps: AtomicU32,
    active_mode_level: AtomicU8,
    recovered_total: AtomicU64,
}

impl Default for KcpFecSharedStats {
    fn default() -> Self {
        Self {
            last_raw_loss_bps: AtomicU32::new(RAW_LOSS_NONE),
            active_mode_level: AtomicU8::new(0),
            recovered_total: AtomicU64::new(0),
        }
    }
}

impl KcpFecSharedStats {
    fn set_mode(&self, tx_mode: FecMode, rx_mode: FecMode) {
        let reported = if rx_mode != FecMode::Bypass {
            rx_mode
        } else {
            tx_mode
        };
        self.active_mode_level
            .store(reported.level(), Ordering::Relaxed);
    }

    fn mode_str(&self, fec_enabled: bool) -> &'static str {
        if !fec_enabled {
            return "off";
        }
        FecMode::from_level(self.active_mode_level.load(Ordering::Relaxed)).as_str()
    }
}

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
    /// First-time 0-RTT FEC-recovered segments arrive behind `max_sn` by design, so they mark
    /// `sn` seen (catching any later KCP duplicate) without counting as post-FEC loss.
    fn observe_sn(&mut self, sn: u32, is_fec_recovered: bool) -> bool {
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
            // Tolerate benign 1-packet reordering (`behind == 1 && !dup`) and first-time 0-RTT
            // FEC-recovered segments; count duplicates and non-FEC late arrivals as loss.
            dup || (!is_fec_recovered && behind >= 2)
        }
    }

    #[cfg(test)]
    fn observe_kcp_payload(&mut self, payload: &[u8], counters: &KcpLossCounters) {
        self.observe_kcp_payload_dual(payload, false, counters, None);
    }

    fn observe_kcp_payload_dual(
        &mut self,
        payload: &[u8],
        is_fec_recovered: bool,
        primary: &KcpLossCounters,
        secondary: Option<&KcpLossCounters>,
    ) {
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
                primary.rx_push_segments.fetch_add(1, Ordering::Relaxed);
                if let Some(sec) = secondary {
                    sec.rx_push_segments.fetch_add(1, Ordering::Relaxed);
                }
                if self.observe_sn(sn, is_fec_recovered) {
                    primary.rx_loss_events.fetch_add(1, Ordering::Relaxed);
                    if let Some(sec) = secondary {
                        sec.rx_loss_events.fetch_add(1, Ordering::Relaxed);
                    }
                }
            }
            offset = next_offset;
        }
    }
}

pub struct KcpStream {
    endpoint: KcpEndpoint,
    conn_id: ConnId,
    udp_socket: Arc<UdpSocket>,
    profile: KcpTuningProfile,
    vibe_options: KcpVibeOptions,
    stop_sender: Option<oneshot::Sender<()>>,
    loss_counters: Arc<KcpLossCounters>,
    fec_stats: Arc<KcpFecSharedStats>,
    fast_input: Arc<Mutex<Option<Arc<FastInputChannel>>>>,
    fast_input_rx: Mutex<Option<mpsc::Receiver<Message>>>,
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

    /// Consumes interval FEC and loss metrics (post-FEC effective loss + raw pre-FEC loss).
    pub fn take_interval_fec_stats(&self) -> KcpFecIntervalStats {
        let effective_loss_pct = self.loss_counters.take_interval_loss_pct();
        let fec_enabled =
            self.profile == KcpTuningProfile::VibeP2p && self.vibe_options.fec_enabled;
        let fec_mode = self.fec_stats.mode_str(fec_enabled).to_owned();
        let raw_bps = self.fec_stats.last_raw_loss_bps.load(Ordering::Relaxed);
        let raw_loss_pct = if !fec_enabled {
            effective_loss_pct
        } else if raw_bps != RAW_LOSS_NONE {
            Some((raw_bps as f32) / 100.0)
        } else {
            effective_loss_pct
        };
        KcpFecIntervalStats {
            effective_loss_pct,
            raw_loss_pct,
            fec_enabled,
            fec_mode,
            fec_recovered_total: self.fec_stats.recovered_total.load(Ordering::Relaxed),
            fast_input_active: self.is_fast_input_active(),
        }
    }

    /// Activates the encrypted `VRI1` fast-input channel once E2EE handshake succeeds.
    /// No-op unless `profile == VibeP2p` and peer negotiated `input_fastpath_v1`.
    pub fn arm_fast_input(&self, key_mat: &FastInputKeyMaterial, is_initiator: bool) {
        if self.profile != KcpTuningProfile::VibeP2p || !self.vibe_options.fast_input_enabled {
            return;
        }
        let (channel, rx) = FastInputChannel::new(key_mat, is_initiator, self.udp_socket.clone());
        let prev = {
            let mut slot = self.fast_input.lock().unwrap_or_else(|e| e.into_inner());
            slot.replace(channel)
        };
        if let Some(old) = prev {
            old.deactivate();
        }
        *self.fast_input_rx.lock().unwrap_or_else(|e| e.into_inner()) = Some(rx);
    }

    /// Takes the receiver for decrypted, validated inbound `VRI1` messages.
    pub fn take_fast_input_rx(&self) -> Option<mpsc::Receiver<Message>> {
        self.fast_input_rx
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take()
    }

    /// Immediately deactivates `VRI1`, aborts its retry task, and zeroizes key material.
    pub fn deactivate_fast_input(&self) {
        let prev = self
            .fast_input
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
        if let Some(ch) = prev {
            ch.deactivate();
        }
        let _ = self
            .fast_input_rx
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
    }

    pub fn is_fast_input_active(&self) -> bool {
        self.fast_input
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .is_some_and(|ch| ch.is_active())
    }

    /// Attempts to transmit a small `MouseEvent`, `KeyEvent`, or `TestDelay` over `VRI1`.
    /// Returns `Some(payload_bytes)` on success or `None` to fall back to reliable KCP `Stream`.
    pub fn try_send_fast_input(&self, msg: &Message) -> Option<usize> {
        let ch = self
            .fast_input
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()?;
        ch.try_send(&self.udp_socket, msg)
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
        Self::accept_with_vibe_options(
            udp_socket,
            timeout,
            init_packet,
            profile,
            KcpVibeOptions::default(),
        )
        .await
    }

    pub async fn accept_with_vibe_options(
        udp_socket: Arc<UdpSocket>,
        timeout: std::time::Duration,
        init_packet: Option<BytesMut>,
        profile: KcpTuningProfile,
        vibe_options: KcpVibeOptions,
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
        let fec_stats = Arc::new(KcpFecSharedStats::default());
        let fast_input = Arc::new(Mutex::new(None));
        let fec_active = profile == KcpTuningProfile::VibeP2p && vibe_options.fec_enabled;
        let deferred_vrf1_init = if let Some(packet) = init_packet {
            if fec_active && is_vrf1_packet(&packet) {
                Some(packet)
            } else {
                if packet.len() >= std::mem::size_of::<KcpPacketHeader>() {
                    input.send(packet.into()).await?;
                }
                None
            }
        } else {
            None
        };
        Self::kcp_io(
            udp_socket.clone(),
            input,
            output,
            stop_receiver,
            profile,
            vibe_options,
            loss_counters.clone(),
            fec_stats.clone(),
            fast_input.clone(),
            deferred_vrf1_init,
        )
        .await;

        let conn_id = tokio::time::timeout(timeout, endpoint.accept()).await??;
        if let Some(stream) = stream::KcpStream::new(&endpoint, conn_id) {
            let local_addr = udp_socket.local_addr().ok();
            Ok((
                Self {
                    endpoint,
                    conn_id,
                    udp_socket,
                    profile,
                    vibe_options,
                    stop_sender: Some(stop_sender),
                    loss_counters,
                    fec_stats,
                    fast_input,
                    fast_input_rx: Mutex::new(None),
                },
                Self::create_framed(stream, local_addr),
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
        Self::connect_with_vibe_options(
            udp_socket,
            timeout,
            profile,
            KcpVibeOptions::default(),
        )
        .await
    }

    pub async fn connect_with_vibe_options(
        udp_socket: Arc<UdpSocket>,
        timeout: std::time::Duration,
        profile: KcpTuningProfile,
        vibe_options: KcpVibeOptions,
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
        let fec_stats = Arc::new(KcpFecSharedStats::default());
        let fast_input = Arc::new(Mutex::new(None));
        Self::kcp_io(
            udp_socket.clone(),
            input,
            output,
            stop_receiver,
            profile,
            vibe_options,
            loss_counters.clone(),
            fec_stats.clone(),
            fast_input.clone(),
            None,
        )
        .await;

        let conn_id = endpoint.connect(timeout, 0, 0, Bytes::new()).await?;
        if let Some(stream) = stream::KcpStream::new(&endpoint, conn_id) {
            let local_addr = udp_socket.local_addr().ok();
            Ok((
                Self {
                    endpoint,
                    conn_id,
                    udp_socket,
                    profile,
                    vibe_options,
                    stop_sender: Some(stop_sender),
                    loss_counters,
                    fec_stats,
                    fast_input,
                    fast_input_rx: Mutex::new(None),
                },
                Self::create_framed(stream, local_addr),
            ))
        } else {
            Err(anyhow::anyhow!("Failed to create KcpStream"))
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn kcp_io(
        udp_socket: Arc<UdpSocket>,
        input: mpsc::Sender<KcpPacket>,
        mut output: mpsc::Receiver<KcpPacket>,
        mut stop_receiver: oneshot::Receiver<()>,
        profile: KcpTuningProfile,
        vibe_options: KcpVibeOptions,
        loss_counters: Arc<KcpLossCounters>,
        fec_stats: Arc<KcpFecSharedStats>,
        fast_input: Arc<Mutex<Option<Arc<FastInputChannel>>>>,
        deferred_vrf1_init: Option<BytesMut>,
    ) {
        let udp = udp_socket.clone();
        tokio::spawn(async move {
            let mut buf = vec![0u8; 2048];
            let mut seq_tracker = KcpSeqTracker::default();
            let bypass_loss_counters = KcpLossCounters::default();
            let keepalive_enabled = profile == KcpTuningProfile::VibeP2p;
            let fec_active = keepalive_enabled && vibe_options.fec_enabled;
            let fast_input_allowed = keepalive_enabled && vibe_options.fast_input_enabled;

            let mut fec_encoder = FecEncoder::new();
            let mut fec_decoder = FecDecoder::new();

            if let Some(init_vrf1) = deferred_vrf1_init {
                let now = std::time::Instant::now();
                for item in fec_decoder.on_shard(&init_vrf1, now) {
                    if item.payload.len() >= std::mem::size_of::<KcpPacketHeader>() {
                        let pkt: KcpPacket = BytesMut::from(&item.payload[..]).into();
                        if pkt.header().is_data() {
                            seq_tracker.observe_kcp_payload_dual(
                                pkt.payload(),
                                item.recovered,
                                &loss_counters,
                                Some(&bypass_loss_counters),
                            );
                        }
                        input.send(pkt).await.ok();
                    }
                }
            }

            let mut keepalive_tick = tokio::time::interval_at(
                tokio::time::Instant::now() + VIBE_P2P_KEEPALIVE_INTERVAL,
                VIBE_P2P_KEEPALIVE_INTERVAL,
            );
            keepalive_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);

            let mut fec_feedback_tick = tokio::time::interval_at(
                tokio::time::Instant::now() + VIBE_P2P_FEC_FEEDBACK_INTERVAL,
                VIBE_P2P_FEC_FEEDBACK_INTERVAL,
            );
            fec_feedback_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);

            let mut last_tx = std::time::Instant::now();

            async fn sleep_opt_deadline(deadline: Option<std::time::Instant>) {
                if let Some(d) = deadline {
                    tokio::time::sleep_until(tokio::time::Instant::from_std(d)).await;
                } else {
                    std::future::pending::<()>().await;
                }
            }

            // Socket errors are ICMP unreachable on a connected UDP socket — advisory, and
            // routine while a hole forms — so treat them as loss and let KCP's pong timeout reap
            // a link that is really dead. One throttle PER DIRECTION: the error is reported once
            // and cleared, so send-ok/recv-err alternates and a shared counter never fires.
            loop {
                let tail_deadline = if fec_active {
                    fec_encoder.next_flush_deadline()
                } else {
                    None
                };
                let reorder_deadline = if fast_input_allowed {
                    fast_input
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .as_ref()
                        .and_then(|ch| ch.next_reorder_deadline())
                } else {
                    None
                };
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
                    _ = sleep_opt_deadline(tail_deadline), if tail_deadline.is_some() => {
                        let now = std::time::Instant::now();
                        for pkt in fec_encoder.poll_tail_flush(now) {
                            if udp.send(&pkt).await.is_ok() {
                                last_tx = now;
                            }
                        }
                    }
                    _ = sleep_opt_deadline(reorder_deadline), if reorder_deadline.is_some() => {
                        let ch = fast_input
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .clone();
                        if let Some(ch) = ch {
                            ch.flush_expired_reorder(std::time::Instant::now());
                        }
                    }
                    _ = fec_feedback_tick.tick(), if fec_active => {
                        let now = std::time::Instant::now();
                        let feedback_sample = if let Some((bps, rec_delta)) =
                            fec_decoder.take_interval_raw_loss(now)
                        {
                            // Clear bypass tracker so stale Bypass samples do not bleed across.
                            let _ = bypass_loss_counters.take_interval_loss_pct();
                            Some((bps, rec_delta))
                        } else if let Some(bypass_loss_pct) =
                            bypass_loss_counters.take_interval_loss_pct()
                        {
                            let bps = (bypass_loss_pct * 100.0).round().clamp(0.0, 10_000.0) as u16;
                            Some((bps, 0u32))
                        } else {
                            None
                        };

                        if let Some((raw_loss_bps, rec_delta)) = feedback_sample {
                            fec_stats
                                .last_raw_loss_bps
                                .store(raw_loss_bps as u32, Ordering::Relaxed);
                            let fb = encode_feedback_packet(raw_loss_bps, rec_delta);
                            if udp.send(&fb).await.is_ok() {
                                last_tx = now;
                            }
                        } else {
                            fec_stats
                                .last_raw_loss_bps
                                .store(RAW_LOSS_NONE, Ordering::Relaxed);
                        }

                        for pkt in fec_encoder.on_idle_tick(now) {
                            let _ = udp.send(&pkt).await;
                        }
                        fec_stats.set_mode(fec_encoder.mode(), fec_decoder.rx_mode(now));
                        fec_stats
                            .recovered_total
                            .store(fec_decoder.total_recovered_packets(), Ordering::Relaxed);
                    }
                    Some(data) = output.recv() => {
                        let raw = data.inner();
                        if fec_active {
                            let now = std::time::Instant::now();
                            let pkts = fec_encoder.encode_packet(&raw, now);
                            let mut send_err = None;
                            for pkt in pkts {
                                if let Err(e) = udp.send(&pkt).await {
                                    send_err = Some(e);
                                    break;
                                } else {
                                    last_tx = now;
                                }
                            }
                            if let Some(e) = send_err {
                                loss_counters.io_errors.fetch_add(1, Ordering::Relaxed);
                                bypass_loss_counters.io_errors.fetch_add(1, Ordering::Relaxed);
                                if let Some(n) = KCP_SEND_ERR_LOG.due() {
                                    log::debug!("KCP send error x{n} (treated as loss), last: {e}");
                                }
                                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
                            }
                        } else if let Err(e) = udp.send(&raw).await {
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
                                if keepalive_enabled {
                                    if size == 4 && &buf[..4] == VIBE_P2P_KEEPALIVE_PACKET {
                                        continue;
                                    }
                                    // Drop trailing VRP1 punch packets (SYN/ACK/CONFIRM retransmissions)
                                    // so they never pollute the KCP session after handoff.
                                    if size == VIBE_P2P_PUNCH_LEN
                                        && &buf[..4] == VIBE_P2P_PUNCH_MAGIC
                                    {
                                        continue;
                                    }
                                    if is_vri1_packet(&buf[..size]) {
                                        if fast_input_allowed && size <= VRI1_MAX_PACKET_LEN {
                                            let ch = fast_input
                                                .lock()
                                                .unwrap_or_else(|e| e.into_inner())
                                                .clone();
                                            if let Some(ch) = ch {
                                                if let Some(ack_pkt) = ch.on_udp_packet(&buf[..size]) {
                                                    let _ = udp.try_send(&ack_pkt);
                                                }
                                            }
                                        }
                                        continue;
                                    }
                                    if is_vrf1_packet(&buf[..size]) {
                                        if fec_active {
                                            let now = std::time::Instant::now();
                                            if size == VRF1_HDR_LEN && buf[11] == VRF1_FLAG_FEEDBACK {
                                                if let Some((raw_loss_bps, _rec_delta)) =
                                                    decode_feedback_packet(&buf[..size])
                                                {
                                                    for pkt in fec_encoder.on_peer_feedback(raw_loss_bps, now) {
                                                        let _ = udp.send(&pkt).await;
                                                    }
                                                    fec_stats.set_mode(
                                                        fec_encoder.mode(),
                                                        fec_decoder.rx_mode(now),
                                                    );
                                                }
                                            } else {
                                                let delivered = fec_decoder.on_shard(&buf[..size], now);
                                                fec_stats.set_mode(
                                                    fec_encoder.mode(),
                                                    fec_decoder.rx_mode(now),
                                                );
                                                fec_stats.recovered_total.store(
                                                    fec_decoder.total_recovered_packets(),
                                                    Ordering::Relaxed,
                                                );
                                                for item in delivered {
                                                    if item.payload.len()
                                                        < std::mem::size_of::<KcpPacketHeader>()
                                                    {
                                                        continue;
                                                    }
                                                    let pkt: KcpPacket =
                                                        BytesMut::from(&item.payload[..]).into();
                                                    if pkt.header().is_data() {
                                                        seq_tracker.observe_kcp_payload_dual(
                                                            pkt.payload(),
                                                            item.recovered,
                                                            &loss_counters,
                                                            Some(&bypass_loss_counters),
                                                        );
                                                    }
                                                    input.send(pkt).await.ok();
                                                }
                                            }
                                        }
                                        continue;
                                    }
                                }
                                if size < std::mem::size_of::<KcpPacketHeader>() {
                                    continue;
                                }
                                let pkt: KcpPacket = BytesMut::from(&buf[..size]).into();
                                if pkt.header().is_data() {
                                    seq_tracker.observe_kcp_payload_dual(
                                        pkt.payload(),
                                        false,
                                        &loss_counters,
                                        fec_active.then_some(&bypass_loss_counters),
                                    );
                                }
                                input.send(pkt).await.ok();
                            }
                            Err(e) => {
                                loss_counters.io_errors.fetch_add(1, Ordering::Relaxed);
                                if fec_active {
                                    bypass_loss_counters.io_errors.fetch_add(1, Ordering::Relaxed);
                                }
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
        self.deactivate_fast_input();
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

    async fn proxied_pair(
        block_non_vri1: Arc<std::sync::atomic::AtomicBool>,
        drop_pct_b_to_a: Arc<std::sync::atomic::AtomicU32>,
    ) -> (Arc<UdpSocket>, Arc<UdpSocket>, tokio::task::JoinHandle<()>) {
        let ep_a = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let ep_b = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let proxy_a = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let proxy_b = UdpSocket::bind("127.0.0.1:0").await.unwrap();

        ep_a.connect(proxy_a.local_addr().unwrap()).await.unwrap();
        proxy_a.connect(ep_a.local_addr().unwrap()).await.unwrap();
        ep_b.connect(proxy_b.local_addr().unwrap()).await.unwrap();
        proxy_b.connect(ep_b.local_addr().unwrap()).await.unwrap();

        let task = tokio::spawn(async move {
            let mut buf_a = vec![0u8; 2048];
            let mut buf_b = vec![0u8; 2048];
            let mut lcg_state: u64 = 0x9E37_79B9_7F4A_7C15;
            loop {
                tokio::select! {
                    res = proxy_a.recv(&mut buf_a) => {
                        let Ok(n) = res else { break };
                        let pkt = &buf_a[..n];
                        if block_non_vri1.load(Ordering::Relaxed) && !is_vri1_packet(pkt) {
                            continue;
                        }
                        let _ = proxy_b.send(pkt).await;
                    }
                    res = proxy_b.recv(&mut buf_b) => {
                        let Ok(n) = res else { break };
                        let pkt = &buf_b[..n];
                        if block_non_vri1.load(Ordering::Relaxed) && !is_vri1_packet(pkt) {
                            continue;
                        }
                        let drop_pct = drop_pct_b_to_a.load(Ordering::Relaxed);
                        if drop_pct > 0 && !is_vri1_packet(pkt) {
                            // Pseudo-random ~drop_pct% loss (no lockstep resonance with group size)
                            // while preserving small VRF1 feedback packets.
                            let is_feedback = pkt.len() == VRF1_HDR_LEN
                                && is_vrf1_packet(pkt)
                                && pkt[11] == VRF1_FLAG_FEEDBACK;
                            lcg_state = lcg_state
                                .wrapping_mul(6364136223846793005)
                                .wrapping_add(1442695040888963407);
                            let roll = ((lcg_state >> 32) as u32) % 100;
                            if !is_feedback && roll < drop_pct {
                                continue;
                            }
                        }
                        let _ = proxy_a.send(pkt).await;
                    }
                }
            }
        });

        (Arc::new(ep_a), Arc::new(ep_b), task)
    }

    #[tokio::test]
    async fn test_vri1_fast_input_bypasses_100pct_blocked_kcp_under_20ms() {
        use base::message_proto::{message, KeyEvent, MouseEvent, TestDelay};
        use hbb_common::sodiumoxide::crypto::secretbox;

        let block_kcp = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let zero_loss = Arc::new(std::sync::atomic::AtomicU32::new(0));
        let (a, b, proxy_handle) = proxied_pair(block_kcp.clone(), zero_loss).await;

        let opts = KcpVibeOptions {
            fec_enabled: true,
            fast_input_enabled: true,
        };
        let (accept_res, connect_res) = tokio::join!(
            KcpStream::accept_with_vibe_options(
                b,
                Duration::from_secs(5),
                None,
                KcpTuningProfile::VibeP2p,
                opts,
            ),
            KcpStream::connect_with_vibe_options(
                a,
                Duration::from_secs(5),
                KcpTuningProfile::VibeP2p,
                opts,
            ),
        );
        let (kcp_a, mut stream_a) = connect_res.expect("connect");
        let (kcp_b, _stream_b) = accept_res.expect("accept");

        let mat = FastInputKeyMaterial::from_handshake(
            &secretbox::Key([0x77; 32]),
            &[0x11; 32],
            &[0x22; 32],
        )
        .unwrap();
        kcp_a.arm_fast_input(&mat, true);
        kcp_b.arm_fast_input(&mat, false);
        let mut rx_a = kcp_a.take_fast_input_rx().unwrap();
        let mut rx_b = kcp_b.take_fast_input_rx().unwrap();

        // Impose 100% KCP video blockage on the proxy!
        block_kcp.store(true, Ordering::Relaxed);
        let video_blob = Bytes::from(vec![0xCDu8; 32 * 1024]);
        let _ = stream_a.send_bytes(video_blob).await;

        // 1. MouseEvent arrives < 20ms despite 100% KCP blockage
        let mut mouse_msg = Message::new();
        mouse_msg.set_mouse_event(MouseEvent {
            mask: crate::common::input::MOUSE_TYPE_MOVE,
            x: 1234,
            y: 567,
            ..Default::default()
        });
        let t0 = std::time::Instant::now();
        assert!(kcp_a.try_send_fast_input(&mouse_msg).is_some());
        let got_mouse = tokio::time::timeout(Duration::from_millis(50), rx_b.recv())
            .await
            .unwrap()
            .unwrap();
        let mouse_ms = t0.elapsed().as_millis();
        assert!(mouse_ms < 20, "MouseEvent took {mouse_ms}ms >= 20ms");
        assert!(matches!(
            got_mouse.union,
            Some(message::Union::MouseEvent(m)) if m.x == 1234 && m.y == 567
        ));

        // 2. KeyEvent arrives < 20ms despite 100% KCP blockage
        let mut key_msg = Message::new();
        key_msg.set_key_event(KeyEvent {
            down: true,
            ..Default::default()
        });
        let t1 = std::time::Instant::now();
        assert!(kcp_a.try_send_fast_input(&key_msg).is_some());
        let got_key = tokio::time::timeout(Duration::from_millis(50), rx_b.recv())
            .await
            .unwrap()
            .unwrap();
        let key_ms = t1.elapsed().as_millis();
        assert!(key_ms < 20, "KeyEvent took {key_ms}ms >= 20ms");
        assert!(matches!(
            got_key.union,
            Some(message::Union::KeyEvent(k)) if k.down
        ));

        // 3. TestDelay roundtrip Server -> Client -> Server < 20ms despite 100% KCP blockage
        let mut probe_msg = Message::new();
        probe_msg.set_test_delay(TestDelay {
            time: 42,
            last_delay: 12,
            ..Default::default()
        });
        let t2 = std::time::Instant::now();
        assert!(kcp_b.try_send_fast_input(&probe_msg).is_some());
        let got_probe = tokio::time::timeout(Duration::from_millis(50), rx_a.recv())
            .await
            .unwrap()
            .unwrap();
        assert!(kcp_a.try_send_fast_input(&got_probe).is_some());
        let got_reply = tokio::time::timeout(Duration::from_millis(50), rx_b.recv())
            .await
            .unwrap()
            .unwrap();
        let probe_ms = t2.elapsed().as_millis();
        assert!(probe_ms < 20, "TestDelay RTT took {probe_ms}ms >= 20ms");
        assert!(matches!(
            got_reply.union,
            Some(message::Union::TestDelay(td)) if td.time == 42
        ));

        proxy_handle.abort();
    }

    #[tokio::test]
    async fn test_kcp_fec_loopback_under_5pct_loss_and_legacy_peer_interop() {
        // Part A: 5% UDP loss with FEC enabled adapts out of Bypass and recovers packets
        let block_kcp = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let drop_pct = Arc::new(std::sync::atomic::AtomicU32::new(0));
        let (a, b, proxy_handle) = proxied_pair(block_kcp, drop_pct.clone()).await;

        let fec_opts = KcpVibeOptions {
            fec_enabled: true,
            fast_input_enabled: false,
        };
        let (accept_res, connect_res) = tokio::join!(
            KcpStream::accept_with_vibe_options(
                b,
                Duration::from_secs(5),
                None,
                KcpTuningProfile::VibeP2p,
                fec_opts,
            ),
            KcpStream::connect_with_vibe_options(
                a,
                Duration::from_secs(5),
                KcpTuningProfile::VibeP2p,
                fec_opts,
            ),
        );
        let (kcp_client, mut stream_client) = connect_res.expect("fec connect");
        let (_kcp_server, mut stream_server) = accept_res.expect("fec accept");

        // Enable 5% loss on Server -> Client downlink
        drop_pct.store(5, Ordering::Relaxed);

        // Phase 1 (~1.2s): warm up under 5% loss so 1s feedback triggers adaptive RS FEC.
        let chunk = Bytes::from(vec![0x5Au8; 16 * 1024]);
        let sender_chunk = chunk.clone();
        let send_task = tokio::spawn(async move {
            for _ in 0..45 {
                stream_server.send_bytes(sender_chunk.clone()).await.unwrap();
                tokio::time::sleep(Duration::from_millis(60)).await;
            }
            stream_server
        });

        for i in 0..45 {
            let got = stream_client.next_timeout(5000).await.unwrap().unwrap();
            assert_eq!(&got[..], &chunk[..]);
            if i == 20 {
                // Drain Bypass-phase interval so the final snapshot reflects active-FEC effective loss.
                let _ = kcp_client.take_interval_fec_stats();
            }
        }
        let _stream_server = send_task.await.unwrap();
        let stats = kcp_client.take_interval_fec_stats();
        assert!(stats.fec_enabled);
        assert!(
            stats.fec_recovered_total > 0,
            "expected FEC to recover dropped packets under 5% loss, stats={stats:?}"
        );
        assert_ne!(
            stats.fec_mode, "bypass",
            "expected adaptive FEC to leave bypass under 5% loss, stats={stats:?}"
        );
        let eff = stats.effective_loss_pct.expect("effective loss sample");
        let raw = stats.raw_loss_pct.expect("raw loss sample");
        assert!(
            eff < raw,
            "expected post-FEC effective_loss_pct ({eff}%) < raw_loss_pct ({raw}%), stats={stats:?}"
        );
        proxy_handle.abort();

        // Part B: Legacy peer (FEC/FastInput disabled) interoperates cleanly with pure KCP
        let (la, lb) = connected_pair().await;
        let legacy_opts = KcpVibeOptions::default();
        let (acc, con) = tokio::join!(
            KcpStream::accept_with_vibe_options(
                lb,
                Duration::from_secs(5),
                None,
                KcpTuningProfile::VibeP2p,
                legacy_opts,
            ),
            KcpStream::connect_with_vibe_options(
                la,
                Duration::from_secs(5),
                KcpTuningProfile::VibeP2p,
                legacy_opts,
            ),
        );
        let (k_con, mut s_con) = con.expect("legacy connect");
        let (_k_acc, mut s_acc) = acc.expect("legacy accept");
        let legacy_stats = k_con.take_interval_fec_stats();
        assert!(!legacy_stats.fec_enabled);
        assert_eq!(legacy_stats.fec_mode, "off");
        assert!(!legacy_stats.fast_input_active);

        s_con
            .send_bytes(Bytes::from_static(b"legacy-interop-ok"))
            .await
            .unwrap();
        let got = s_acc.next_timeout(3000).await.unwrap().unwrap();
        assert_eq!(&got[..], b"legacy-interop-ok");
    }

    #[test]
    fn kcp_seq_tracker_zero_loss_on_fec_recovered_shard_but_still_catches_kcp_duplicate() {
        let mut enc = FecEncoder::new();
        enc.set_mode_for_test(FecMode::Rs10_2);
        let mut dec = FecDecoder::new();
        let mut tracker = KcpSeqTracker::default();
        let counters = KcpLossCounters::default();
        let now = std::time::Instant::now();

        // Build K=10 KCP segments sn=100..=109, wrap with RS(10, 2)
        let mut wire = Vec::new();
        for sn in 100u32..110 {
            wire.extend(enc.encode_packet(&make_kcp_push_segment(sn, 20), now));
        }
        assert_eq!(wire.len(), 12);

        // Drop shard 1 (sn=101); deliver shards 0, 2..9, then parity 0 (recovers sn=101 at 0-RTT!)
        for (idx, pkt) in wire.iter().enumerate() {
            if idx == 1 {
                continue;
            }
            for item in dec.on_shard(pkt, now) {
                tracker.observe_kcp_payload_dual(&item.payload, item.recovered, &counters, None);
            }
        }
        assert_eq!(dec.total_recovered_packets(), 1);
        // 0-RTT FEC recovery MUST NOT be miscounted as post-FEC loss!
        assert_eq!(counters.take_interval_loss_pct(), Some(0.0));

        // If KCP later retransmits a duplicate sn=101 anyway, dup == true MUST still count as loss!
        for sn in [110u32, 111, 112, 113, 101] {
            tracker.observe_kcp_payload_dual(&make_kcp_push_segment(sn, 20), false, &counters, None);
        }
        let dup_loss = counters.take_interval_loss_pct().unwrap();
        assert!(
            (dup_loss - 20.0).abs() < 0.01,
            "expected subsequent duplicate sn=101 to count as 20% loss, got {dup_loss}"
        );
    }
}
