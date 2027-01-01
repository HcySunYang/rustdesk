use crate::vibe_p2p::{
    fast_input::{is_vri1_packet, FastInputChannel, FastInputKeyMaterial, VRI1_MAX_PACKET_LEN},
    fec::{
        decode_feedback_packet, encode_feedback_packet, is_vrf1_packet, FecDecoder, FecEncoder,
        FecMode, VRF1_FLAG_FEEDBACK, VRF1_HDR_LEN,
    },
    video_channel::{
        is_vrv1_packet, VideoChannel, VideoChannelEventRx, VideoChannelInbound, VideoSendOutcome,
        VRV1_MAX_PACKET_LEN,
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
    collections::VecDeque,
    net::SocketAddr,
    sync::{
        atomic::{AtomicU32, AtomicU64, AtomicU8, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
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
    pub video_udp_enabled: bool,
    pub mtu_override: Option<u16>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct KcpFecIntervalStats {
    pub effective_loss_pct: Option<f32>,
    pub raw_loss_pct: Option<f32>,
    pub fec_enabled: bool,
    pub fec_mode: String,
    pub fec_saturated: bool,
    pub fec_recovered_total: u64,
    pub fast_input_active: bool,
}

#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct KcpSendCongestionSnapshot {
    pub waitsnd_segs: u32,
    pub oldest_unacked_ms: u32,
    pub pacer_queue_len: u32,
    pub tx_residual_loss_pct: Option<f32>,
}

const VIBE_P2P_KEEPALIVE_INTERVAL: Duration = Duration::from_secs(15);
const VIBE_P2P_FEC_FEEDBACK_INTERVAL: Duration = Duration::from_secs(1);
const VIBE_P2P_KEEPALIVE_PACKET: &[u8; 4] = b"VRKA";
const VIBE_P2P_PUNCH_MAGIC: &[u8; 4] = b"VRP1";
const VIBE_P2P_PUNCH_LEN: usize = 36;
const IKCP_OVERHEAD: usize = 24;
const IKCP_CMD_PUSH: u8 = 81;
const IKCP_CMD_ACK: u8 = 82;
const KCP_LOSS_MIN_INTERVAL_SAMPLES: u64 = 5;
const KCP_TX_LOSS_MIN_INTERVAL_SAMPLES: u64 = 10;
const KCP_TX_MAX_TRACKED_UNACKED: usize = 2048;
const PACER_MIN_RATE_KBPS: u32 = 4_000;
const PACER_DEFAULT_TARGET_BITRATE_KBPS: u32 = 20_000;
const PACER_MAX_RATE_KBPS: u32 = 200_000;
const PACER_BURST_MIN_BYTES: usize = 4_800;
const PACER_BURST_MAX_BYTES: usize = 14_400;
const PACER_MAX_QUEUE_PACKETS: usize = 2048;
const PACER_MIN_WAIT: Duration = Duration::from_millis(1);
const RAW_LOSS_NONE: u32 = u32::MAX;

#[derive(Default)]
struct KcpSendCongestionStats {
    unacked_segs: AtomicU32,
    pacer_queue_len: AtomicU32,
    oldest_unacked_since_epoch_ms: AtomicU64,
    tx_push_segs: AtomicU64,
    tx_retrans_segs: AtomicU64,
    pacing_bitrate_kbps: AtomicU32,
}

impl KcpSendCongestionStats {
    fn snapshot(&self, epoch: Instant) -> KcpSendCongestionSnapshot {
        let unacked = self.unacked_segs.load(Ordering::Relaxed);
        let pacer_q = self.pacer_queue_len.load(Ordering::Relaxed);
        let raw_oldest = self.oldest_unacked_since_epoch_ms.load(Ordering::Relaxed);
        let oldest_unacked_ms = if raw_oldest == 0 {
            0
        } else {
            let now_ms = epoch.elapsed().as_millis() as u64;
            now_ms.saturating_sub(raw_oldest - 1).min(u32::MAX as u64) as u32
        };
        let total_push = self.tx_push_segs.swap(0, Ordering::Relaxed);
        let retrans = self.tx_retrans_segs.swap(0, Ordering::Relaxed);
        let tx_residual_loss_pct = if total_push >= KCP_TX_LOSS_MIN_INTERVAL_SAMPLES {
            Some(((retrans as f32 * 100.0) / (total_push as f32)).clamp(0.0, 100.0))
        } else {
            None
        };
        KcpSendCongestionSnapshot {
            waitsnd_segs: unacked,
            oldest_unacked_ms,
            pacer_queue_len: pacer_q,
            tx_residual_loss_pct,
        }
    }
}

/// Sender-side KCP wire-header tracker that estimates unacked send-window backlog (`waitsnd`),
/// oldest unacknowledged segment age, and post-FEC residual retransmission rate without modifying
/// `kcp-sys`.
#[derive(Default)]
struct KcpTxBacklogTracker {
    max_tx_sn: Option<u32>,
    peer_una: Option<u32>,
    unacked: VecDeque<(u32, Instant, bool)>,
    unacked_count: u32,
}

impl KcpTxBacklogTracker {
    fn publish(&self, epoch: Instant, stats: &KcpSendCongestionStats) {
        stats
            .unacked_segs
            .store(self.unacked_count, Ordering::Relaxed);
        let oldest_raw = self
            .unacked
            .front()
            .map(|(_, sent_at, _)| sent_at.saturating_duration_since(epoch).as_millis() as u64 + 1)
            .unwrap_or(0);
        stats
            .oldest_unacked_since_epoch_ms
            .store(oldest_raw, Ordering::Relaxed);
    }

    fn drain_acked_front(&mut self) {
        while let Some(&(sn, _, acked)) = self.unacked.front() {
            let passed_una = self
                .peer_una
                .is_some_and(|una| (sn.wrapping_sub(una) as i32) < 0);
            if !acked && !passed_una {
                break;
            }
            if !acked {
                self.unacked_count = self.unacked_count.saturating_sub(1);
            }
            self.unacked.pop_front();
        }
    }

    fn mark_acked_sn(&mut self, ack_sn: u32) {
        let Some(&(front_sn, _, _)) = self.unacked.front() else {
            return;
        };
        let offset = ack_sn.wrapping_sub(front_sn) as usize;
        if let Some(entry) = self.unacked.get_mut(offset) {
            if entry.0 == ack_sn {
                if !entry.2 {
                    entry.2 = true;
                    self.unacked_count = self.unacked_count.saturating_sub(1);
                }
                return;
            }
        }
        for entry in &mut self.unacked {
            if entry.0 == ack_sn {
                if !entry.2 {
                    entry.2 = true;
                    self.unacked_count = self.unacked_count.saturating_sub(1);
                }
                break;
            }
        }
    }

    /// Inspects an outbound KCP payload. Returns `true` if at least one `IKCP_CMD_PUSH` data
    /// segment is present (as opposed to pure ACK / window probe control traffic).
    fn on_tx_kcp_payload(
        &mut self,
        payload: &[u8],
        now: Instant,
        epoch: Instant,
        stats: &KcpSendCongestionStats,
    ) -> bool {
        let mut has_push = false;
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
                has_push = true;
                stats.tx_push_segs.fetch_add(1, Ordering::Relaxed);
                let is_new = match self.max_tx_sn {
                    None => true,
                    Some(max_sn) => (sn.wrapping_sub(max_sn) as i32) > 0,
                };
                if is_new {
                    self.max_tx_sn = Some(sn);
                    let already_acked = self
                        .peer_una
                        .is_some_and(|una| (sn.wrapping_sub(una) as i32) < 0);
                    if !already_acked {
                        if self.unacked.len() >= KCP_TX_MAX_TRACKED_UNACKED {
                            if let Some((_, _, acked)) = self.unacked.pop_front() {
                                if !acked {
                                    self.unacked_count = self.unacked_count.saturating_sub(1);
                                }
                            }
                        }
                        self.unacked.push_back((sn, now, false));
                        self.unacked_count = self.unacked_count.saturating_add(1);
                    }
                } else {
                    stats.tx_retrans_segs.fetch_add(1, Ordering::Relaxed);
                }
            }
            offset = next_offset;
        }
        if has_push {
            self.drain_acked_front();
            self.publish(epoch, stats);
        }
        has_push
    }

    /// Inspects an inbound KCP payload to advance `peer_una` and mark individual `IKCP_CMD_ACK`
    /// segments as acknowledged.
    fn on_rx_kcp_payload(
        &mut self,
        payload: &[u8],
        epoch: Instant,
        stats: &KcpSendCongestionStats,
    ) {
        let mut updated = false;
        let mut offset = 0usize;
        while offset.saturating_add(IKCP_OVERHEAD) <= payload.len() {
            let cmd = payload[offset + 4];
            let sn = u32::from_le_bytes([
                payload[offset + 12],
                payload[offset + 13],
                payload[offset + 14],
                payload[offset + 15],
            ]);
            let una = u32::from_le_bytes([
                payload[offset + 16],
                payload[offset + 17],
                payload[offset + 18],
                payload[offset + 19],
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
            let advance_una = match self.peer_una {
                None => true,
                Some(prev) => (una.wrapping_sub(prev) as i32) > 0,
            };
            if advance_una {
                self.peer_una = Some(una);
                updated = true;
            }
            if cmd == IKCP_CMD_ACK {
                self.mark_acked_sn(sn);
                updated = true;
            }
            offset = next_offset;
        }
        if updated {
            self.drain_acked_front();
            self.publish(epoch, stats);
        }
    }
}

/// Lightweight token-bucket pacer for `KcpTuningProfile::VibeP2p` outbound KCP/FEC data bursts.
/// Spreads large IDR keyframes across 1–2 ms pacing ticks at `max(target_bitrate * 1.35, 4 Mbps)`
/// with a strict single-burst ceiling so shallow router queues never suffer micro-burst tail drop.
struct PacketPacer {
    queue: VecDeque<Vec<u8>>,
    tokens_bytes: f64,
    last_refill: Instant,
    rate_bytes_per_sec: f64,
    burst_bytes: f64,
    configured_target_kbps: u32,
}

impl PacketPacer {
    fn new(now: Instant) -> Self {
        let mut pacer = Self {
            queue: VecDeque::with_capacity(256),
            tokens_bytes: 0.0,
            last_refill: now,
            rate_bytes_per_sec: 0.0,
            burst_bytes: 0.0,
            configured_target_kbps: u32::MAX,
        };
        pacer.update_target_bitrate_kbps(0);
        pacer.tokens_bytes = pacer.burst_bytes;
        pacer
    }

    fn update_target_bitrate_kbps(&mut self, target_bitrate_kbps: u32) {
        if target_bitrate_kbps == self.configured_target_kbps {
            return;
        }
        self.configured_target_kbps = target_bitrate_kbps;
        let effective_target = if target_bitrate_kbps == 0 {
            PACER_DEFAULT_TARGET_BITRATE_KBPS
        } else {
            target_bitrate_kbps
        };
        let paced_kbps = ((effective_target as u64).saturating_mul(135) / 100)
            .clamp(PACER_MIN_RATE_KBPS as u64, PACER_MAX_RATE_KBPS as u64);
        let rate_bps = (paced_kbps as f64) * 125.0; // kbps * 1000 / 8
        let burst = (rate_bps * 0.002)
            .clamp(PACER_BURST_MIN_BYTES as f64, PACER_BURST_MAX_BYTES as f64);
        self.rate_bytes_per_sec = rate_bps;
        self.burst_bytes = burst;
        if self.tokens_bytes > self.burst_bytes {
            self.tokens_bytes = self.burst_bytes;
        }
    }

    fn can_accept(&self) -> bool {
        self.queue.len() < PACER_MAX_QUEUE_PACKETS
    }

    fn len(&self) -> usize {
        self.queue.len()
    }

    fn enqueue(&mut self, pkt: Vec<u8>) {
        self.queue.push_back(pkt);
    }

    fn refill(&mut self, now: Instant) {
        let elapsed = now.saturating_duration_since(self.last_refill);
        if !elapsed.is_zero() {
            self.last_refill = now;
            self.tokens_bytes = (self.tokens_bytes
                + elapsed.as_secs_f64() * self.rate_bytes_per_sec)
                .min(self.burst_bytes);
        }
    }

    fn pop_ready(&mut self, now: Instant) -> Vec<Vec<u8>> {
        self.refill(now);
        let mut out = Vec::new();
        while let Some(front) = self.queue.front() {
            let cost = front.len() as f64;
            if self.tokens_bytes >= cost || (out.is_empty() && self.tokens_bytes >= self.burst_bytes)
            {
                self.tokens_bytes = (self.tokens_bytes - cost).max(0.0);
                if let Some(pkt) = self.queue.pop_front() {
                    out.push(pkt);
                }
            } else {
                break;
            }
        }
        out
    }

    fn next_deadline(&self, now: Instant) -> Option<Instant> {
        let front = self.queue.front()?;
        let elapsed = now.saturating_duration_since(self.last_refill);
        let projected_tokens = (self.tokens_bytes
            + elapsed.as_secs_f64() * self.rate_bytes_per_sec)
            .min(self.burst_bytes);
        let deficit = (front.len() as f64 - projected_tokens).max(0.0);
        if deficit <= 0.0 {
            Some(now)
        } else {
            let wait = Duration::from_secs_f64(deficit / self.rate_bytes_per_sec).max(PACER_MIN_WAIT);
            Some(now + wait)
        }
    }
}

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
    send_congestion: Arc<KcpSendCongestionStats>,
    epoch: Instant,
    initial_rtt: Option<Duration>,
    fast_input: Arc<Mutex<Option<Arc<FastInputChannel>>>>,
    fast_input_rx: Mutex<Option<mpsc::Receiver<Message>>>,
    fast_input_fallback_rx: Mutex<Option<mpsc::Receiver<Message>>>,
    video_channel: Arc<Mutex<Option<Arc<VideoChannel>>>>,
    video_rx: Mutex<Option<mpsc::Receiver<VideoChannelInbound>>>,
    video_events_rx: Mutex<Option<VideoChannelEventRx>>,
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

    fn effective_vibe_mtu(mtu_override: Option<u16>) -> i32 {
        mtu_override.map(|m| m.clamp(576, 1200) as i32).unwrap_or(1200)
    }

    fn apply_kcp_config_for_profile(
        endpoint: &mut KcpEndpoint,
        profile: KcpTuningProfile,
        mtu_override: Option<u16>,
    ) {
        match profile {
            KcpTuningProfile::Legacy => Self::apply_kcp_config(endpoint),
            KcpTuningProfile::VibeP2p => {
                // Keep KCP turbo mode (`nc=1`) unless user explicitly opts into `allow-kcp-cc`:
                // on ~200ms+ cross-border links, KCP's Reno `nc=0` collapses `cwnd` to 1 on any
                // random UDP loss (~0.4 Mbps + 3s+ queue backlog), whereas `nc=1` + 1024 wnd
                // sustains 30+ Mbps while `VideoQoS` regulates application bitrate/fps.
                let nc = if crate::get_kcp_cc_enabled() { 0 } else { 1 };
                let mtu = Self::effective_vibe_mtu(mtu_override);
                endpoint.set_kcp_config_factory(Box::new(move |conv| {
                    kcp_sys::ffi_safe::KcpConfig {
                        conv,
                        mtu: Some(mtu),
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

    /// Returns `true` when this KCP stream runs the `VibeP2p` profile.
    pub fn is_vibe_p2p(&self) -> bool {
        self.profile == KcpTuningProfile::VibeP2p
    }

    /// Updates the target video bitrate (kbps) used by the `VibeP2p` token-bucket pacer
    /// (`pacing_rate = max(target_bitrate * 1.35, 4 Mbps)`). Passing `0` restores default pacing.
    pub fn set_pacing_bitrate_kbps(&self, bitrate_kbps: u32) {
        self.send_congestion
            .pacing_bitrate_kbps
            .store(bitrate_kbps, Ordering::Relaxed);
    }

    /// Consumes sender-side KCP send-queue backlog and post-FEC residual retransmission stats.
    pub fn take_send_congestion_snapshot(&self) -> KcpSendCongestionSnapshot {
        self.send_congestion.snapshot(self.epoch)
    }

    /// Consumes interval FEC and loss metrics (post-FEC effective loss + raw pre-FEC loss).
    pub fn take_interval_fec_stats(&self) -> KcpFecIntervalStats {
        let vrv1 = self
            .video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone();
        if let Some(ch) = vrv1.filter(|c| c.is_active()) {
            let snap = ch.take_interval_fec_stats();
            return KcpFecIntervalStats {
                effective_loss_pct: snap.effective_loss_pct,
                raw_loss_pct: snap.raw_loss_pct,
                fec_enabled: true,
                fec_mode: snap.fec_mode,
                fec_saturated: snap.fec_saturated,
                fec_recovered_total: snap.fec_recovered_total,
                fast_input_active: self.is_fast_input_active(),
            };
        }

        let effective_loss_pct = self.loss_counters.take_interval_loss_pct();
        let fec_enabled =
            self.profile == KcpTuningProfile::VibeP2p && self.vibe_options.fec_enabled;
        let fec_mode = self.fec_stats.mode_str(fec_enabled).to_owned();
        let fec_saturated = fec_enabled && fec_mode == "8:3";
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
            fec_saturated,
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
        let (channel, rx, fallback_rx) = FastInputChannel::new_with_initial_rtt(
            key_mat,
            is_initiator,
            self.udp_socket.clone(),
            self.initial_rtt,
        );
        let prev = {
            let mut slot = self.fast_input.lock().unwrap_or_else(|e| e.into_inner());
            slot.replace(channel)
        };
        if let Some(old) = prev {
            old.deactivate();
        }
        *self.fast_input_rx.lock().unwrap_or_else(|e| e.into_inner()) = Some(rx);
        *self
            .fast_input_fallback_rx
            .lock()
            .unwrap_or_else(|e| e.into_inner()) = Some(fallback_rx);
    }

    /// Takes the receiver for decrypted, validated inbound `VRI1` messages.
    pub fn take_fast_input_rx(&self) -> Option<mpsc::Receiver<Message>> {
        self.fast_input_rx
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take()
    }

    /// Takes the receiver for unacked `VRI1` release/phase-end messages that must be resent
    /// over the reliable KCP `Stream`.
    pub fn take_fast_input_fallback_rx(&self) -> Option<mpsc::Receiver<Message>> {
        self.fast_input_fallback_rx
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
        let _ = self
            .fast_input_fallback_rx
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
    }

    pub fn is_fast_input_active(&self) -> bool {
        self.fast_input
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .is_some_and(|ch| ch.is_active() && !ch.is_circuit_open())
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

    /// Feeds a measured path RTT sample into `VRI1`'s adaptive ACK grace estimator.
    pub fn observe_fast_input_rtt(&self, rtt: Duration) {
        if let Some(ch) = self
            .fast_input
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
        {
            ch.observe_rtt_sample(rtt);
        }
    }

    /// Activates the encrypted `VRV1` frame-level UDP video channel once E2EE handshake succeeds.
    /// No-op unless `profile == VibeP2p` and peer negotiated `video_frame_udp_v1`.
    pub fn arm_video_channel(&self, key_mat: &FastInputKeyMaterial, is_initiator: bool) {
        if self.profile != KcpTuningProfile::VibeP2p || !self.vibe_options.video_udp_enabled {
            return;
        }
        let (channel, rx, ev_rx) =
            VideoChannel::new(key_mat, is_initiator, self.udp_socket.clone());
        let prev = {
            let mut slot = self
                .video_channel
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            slot.replace(channel)
        };
        if let Some(old) = prev {
            old.deactivate();
        }
        *self.video_rx.lock().unwrap_or_else(|e| e.into_inner()) = Some(rx);
        *self
            .video_events_rx
            .lock()
            .unwrap_or_else(|e| e.into_inner()) = Some(ev_rx);
    }

    /// Immediately deactivates `VRV1`, stops its pacer/maintenance tasks, and zeroizes key material.
    pub fn deactivate_video_channel(&self) {
        let prev = self
            .video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
        if let Some(ch) = prev {
            ch.deactivate();
        }
        let _ = self.video_rx.lock().unwrap_or_else(|e| e.into_inner()).take();
        let _ = self
            .video_events_rx
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
    }

    pub fn is_video_channel_active(&self) -> bool {
        self.video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .is_some_and(|ch| ch.is_active())
    }

    pub fn video_srtt_ms(&self) -> Option<u32> {
        self.video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .filter(|ch| ch.is_active())
            .map(|ch| ch.srtt_ms())
    }

    pub fn video_target_bitrate_kbps(&self) -> Option<u32> {
        self.video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .filter(|ch| ch.is_active())
            .map(|ch| ch.target_bitrate_kbps())
    }

    pub fn take_video_rx(&self) -> Option<mpsc::Receiver<VideoChannelInbound>> {
        self.video_rx.lock().unwrap_or_else(|e| e.into_inner()).take()
    }

    pub fn take_video_events_rx(&self) -> Option<VideoChannelEventRx> {
        self.video_events_rx
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take()
    }

    /// Sends an out-of-band `VRV1_KIND_PLI` non-blockingly on the active `VideoChannel`.
    /// Returns `false` if no `VideoChannel` is armed/active or the socket would block.
    pub fn request_video_keyframe(&self, display_id: u16) -> bool {
        let Some(ch) = self
            .video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
        else {
            return false;
        };
        ch.request_keyframe(display_id)
    }

    pub fn try_send_video_frame(&self, msg: &Message) -> VideoSendOutcome {
        let Some(ch) = self
            .video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
        else {
            return VideoSendOutcome::Inactive;
        };
        ch.try_send_video_frame(msg)
    }

    pub fn try_send_raw_video_frame(
        &self,
        display_id: u16,
        is_keyframe: bool,
        payload: Bytes,
    ) -> bool {
        let Some(ch) = self
            .video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
        else {
            return false;
        };
        ch.try_send_raw_frame(display_id, is_keyframe, payload)
    }

    pub fn set_video_max_bitrate_kbps(&self, kbps: u32) {
        let ch = self
            .video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone();
        if let Some(ch) = ch {
            ch.set_max_bitrate_kbps(kbps);
        }
    }

    pub fn video_queue_depth_bytes(&self) -> usize {
        self.video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .map_or(0, |ch| ch.queue_depth_bytes())
    }

    pub fn video_oldest_queued_ms(&self) -> u32 {
        self.video_channel
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .map_or(0, |ch| ch.oldest_queued_ms())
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
        Self::apply_kcp_config_for_profile(&mut endpoint, profile, vibe_options.mtu_override);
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
        let send_congestion = Arc::new(KcpSendCongestionStats::default());
        let epoch = Instant::now();
        let fast_input = Arc::new(Mutex::new(None));
        let video_channel = Arc::new(Mutex::new(None));
        let fec_active = profile == KcpTuningProfile::VibeP2p
            && vibe_options.fec_enabled
            && !vibe_options.video_udp_enabled;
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
            send_congestion.clone(),
            epoch,
            fast_input.clone(),
            video_channel.clone(),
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
                    send_congestion,
                    epoch,
                    initial_rtt: None,
                    fast_input,
                    fast_input_rx: Mutex::new(None),
                    fast_input_fallback_rx: Mutex::new(None),
                    video_channel,
                    video_rx: Mutex::new(None),
                    video_events_rx: Mutex::new(None),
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
        Self::apply_kcp_config_for_profile(&mut endpoint, profile, vibe_options.mtu_override);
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
        let send_congestion = Arc::new(KcpSendCongestionStats::default());
        let epoch = Instant::now();
        let fast_input = Arc::new(Mutex::new(None));
        let video_channel = Arc::new(Mutex::new(None));
        Self::kcp_io(
            udp_socket.clone(),
            input,
            output,
            stop_receiver,
            profile,
            vibe_options,
            loss_counters.clone(),
            fec_stats.clone(),
            send_congestion.clone(),
            epoch,
            fast_input.clone(),
            video_channel.clone(),
            None,
        )
        .await;

        let connect_started = Instant::now();
        let conn_id = endpoint.connect(timeout, 0, 0, Bytes::new()).await?;
        let connect_rtt = connect_started.elapsed();
        let initial_rtt = if connect_rtt.is_zero() {
            None
        } else {
            Some(connect_rtt)
        };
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
                    send_congestion,
                    epoch,
                    initial_rtt,
                    fast_input,
                    fast_input_rx: Mutex::new(None),
                    fast_input_fallback_rx: Mutex::new(None),
                    video_channel,
                    video_rx: Mutex::new(None),
                    video_events_rx: Mutex::new(None),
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
        send_congestion: Arc<KcpSendCongestionStats>,
        epoch: Instant,
        fast_input: Arc<Mutex<Option<Arc<FastInputChannel>>>>,
        video_channel: Arc<Mutex<Option<Arc<VideoChannel>>>>,
        deferred_vrf1_init: Option<BytesMut>,
    ) {
        let udp = udp_socket.clone();
        tokio::spawn(async move {
            let mut buf = vec![0u8; 2048];
            let mut seq_tracker = KcpSeqTracker::default();
            let mut tx_tracker = KcpTxBacklogTracker::default();
            let bypass_loss_counters = KcpLossCounters::default();
            let keepalive_enabled = profile == KcpTuningProfile::VibeP2p;
            let track_tx_backlog = keepalive_enabled;
            // Userspace pacing AFTER `kcp-sys` violates KCP's internal RTO clock (kcp-sys starts
            // retransmit timers the instant it flushes to `output`, so holding burst frames in a
            // post-KCP queue for 200-400ms triggers KCP self-retransmission storms on cross-network
            // RTT links). Flush KCP/FEC packets straight to the 4 MB kernel UDP buffer while
            // keeping passive `tx_tracker` congestion telemetry active.
            let pacer_enabled = false;
            let video_udp_allowed = keepalive_enabled && vibe_options.video_udp_enabled;
            let fec_active =
                keepalive_enabled && vibe_options.fec_enabled && !vibe_options.video_udp_enabled;
            let fast_input_allowed = keepalive_enabled && vibe_options.fast_input_enabled;

            let mut fec_encoder = FecEncoder::new();
            let mut fec_decoder = FecDecoder::new();
            let mut pacer = PacketPacer::new(Instant::now());

            if let Some(init_vrf1) = deferred_vrf1_init {
                let now = Instant::now();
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
                            if track_tx_backlog {
                                tx_tracker.on_rx_kcp_payload(
                                    pkt.payload(),
                                    epoch,
                                    &send_congestion,
                                );
                            }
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

            let mut last_tx = Instant::now();

            async fn sleep_opt_deadline(deadline: Option<Instant>) {
                if let Some(d) = deadline {
                    tokio::time::sleep_until(tokio::time::Instant::from_std(d)).await;
                } else {
                    std::future::pending::<()>().await;
                }
            }

            async fn send_paced_batch(
                udp: &UdpSocket,
                pacer: &mut PacketPacer,
                now: Instant,
                last_tx: &mut Instant,
                loss_counters: &KcpLossCounters,
                bypass_loss_counters: &KcpLossCounters,
                fec_active: bool,
                send_congestion: &KcpSendCongestionStats,
            ) {
                pacer.update_target_bitrate_kbps(
                    send_congestion.pacing_bitrate_kbps.load(Ordering::Relaxed),
                );
                let ready = pacer.pop_ready(now);
                send_congestion
                    .pacer_queue_len
                    .store(pacer.len() as u32, Ordering::Relaxed);
                let mut send_err = None;
                for pkt in ready {
                    if let Err(e) = udp.send(&pkt).await {
                        send_err = Some(e);
                        break;
                    } else {
                        *last_tx = now;
                    }
                }
                if let Some(e) = send_err {
                    loss_counters.io_errors.fetch_add(1, Ordering::Relaxed);
                    if fec_active {
                        bypass_loss_counters.io_errors.fetch_add(1, Ordering::Relaxed);
                    }
                    if let Some(n) = KCP_SEND_ERR_LOG.due() {
                        log::debug!("KCP send error x{n} (treated as loss), last: {e}");
                    }
                    tokio::time::sleep(Duration::from_millis(10)).await;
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
                let pacer_deadline = if pacer_enabled {
                    pacer.next_deadline(Instant::now())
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
                let accept_output = !pacer_enabled || pacer.can_accept();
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
                                last_tx = Instant::now();
                            }
                        }
                    }
                    _ = sleep_opt_deadline(pacer_deadline), if pacer_deadline.is_some() => {
                        let now = Instant::now();
                        send_paced_batch(
                            &udp,
                            &mut pacer,
                            now,
                            &mut last_tx,
                            &loss_counters,
                            &bypass_loss_counters,
                            fec_active,
                            &send_congestion,
                        )
                        .await;
                    }
                    _ = sleep_opt_deadline(tail_deadline), if tail_deadline.is_some() => {
                        let now = Instant::now();
                        let parity_pkts = fec_encoder.poll_tail_flush(now);
                        if pacer_enabled {
                            for pkt in parity_pkts {
                                pacer.enqueue(pkt);
                            }
                            send_paced_batch(
                                &udp,
                                &mut pacer,
                                now,
                                &mut last_tx,
                                &loss_counters,
                                &bypass_loss_counters,
                                fec_active,
                                &send_congestion,
                            )
                            .await;
                        } else {
                            for pkt in parity_pkts {
                                if udp.send(&pkt).await.is_ok() {
                                    last_tx = now;
                                }
                            }
                        }
                    }
                    _ = sleep_opt_deadline(reorder_deadline), if reorder_deadline.is_some() => {
                        let ch = fast_input
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .clone();
                        if let Some(ch) = ch {
                            ch.flush_expired_reorder(Instant::now());
                        }
                    }
                    _ = fec_feedback_tick.tick(), if fec_active => {
                        let now = Instant::now();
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

                        let idle_parity = fec_encoder.on_idle_tick(now);
                        if !idle_parity.is_empty() {
                            if pacer_enabled {
                                for pkt in idle_parity {
                                    pacer.enqueue(pkt);
                                }
                                send_paced_batch(
                                    &udp,
                                    &mut pacer,
                                    now,
                                    &mut last_tx,
                                    &loss_counters,
                                    &bypass_loss_counters,
                                    fec_active,
                                    &send_congestion,
                                )
                                .await;
                            } else {
                                for pkt in idle_parity {
                                    let _ = udp.send(&pkt).await;
                                }
                            }
                        }
                        fec_stats.set_mode(fec_encoder.mode(), fec_decoder.rx_mode(now));
                        fec_stats
                            .recovered_total
                            .store(fec_decoder.total_recovered_packets(), Ordering::Relaxed);
                    }
                    Some(data) = output.recv(), if accept_output => {
                        let now = Instant::now();
                        let is_push = track_tx_backlog
                            && data.header().is_data()
                            && tx_tracker.on_tx_kcp_payload(
                                data.payload(),
                                now,
                                epoch,
                                &send_congestion,
                            );
                        let raw = data.inner();
                        if pacer_enabled && is_push {
                            if fec_active {
                                for pkt in fec_encoder.encode_packet(&raw, now) {
                                    pacer.enqueue(pkt);
                                }
                            } else {
                                pacer.enqueue(raw.to_vec());
                            }
                            send_paced_batch(
                                &udp,
                                &mut pacer,
                                now,
                                &mut last_tx,
                                &loss_counters,
                                &bypass_loss_counters,
                                fec_active,
                                &send_congestion,
                            )
                            .await;
                        } else if fec_active && is_push {
                            let mut send_err = None;
                            for pkt in fec_encoder.encode_packet(&raw, now) {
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
                                tokio::time::sleep(Duration::from_millis(10)).await;
                            }
                        } else if let Err(e) = udp.send(&raw).await {
                            // Pure ACK/control packets in VibeP2p bypass BOTH FecEncoder and
                            // PacketPacer so they never allocate a newer VRF1 group_id ahead of
                            // paced video shards (and Legacy profile keeps raw UDP behavior).
                            loss_counters.io_errors.fetch_add(1, Ordering::Relaxed);
                            if fec_active {
                                bypass_loss_counters.io_errors.fetch_add(1, Ordering::Relaxed);
                            }
                            if let Some(n) = KCP_SEND_ERR_LOG.due() {
                                log::debug!("KCP send error x{n} (treated as loss), last: {e}");
                            }
                            tokio::time::sleep(Duration::from_millis(10)).await;
                        } else if keepalive_enabled {
                            last_tx = now;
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
                                    // Drop trailing VRTS1_GO retransmissions after VRTS1 -> KCP handoff.
                                    if crate::vibe_p2p::tailscale::direct::is_vrts_go_packet(
                                        &buf[..size],
                                    ) {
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
                                    if is_vrv1_packet(&buf[..size]) {
                                        if video_udp_allowed && size <= VRV1_MAX_PACKET_LEN {
                                            let ch = video_channel
                                                .lock()
                                                .unwrap_or_else(|e| e.into_inner())
                                                .clone();
                                            if let Some(ch) = ch {
                                                for ctrl_pkt in ch.on_udp_packet(&buf[..size]) {
                                                    let _ = udp.try_send(&ctrl_pkt);
                                                }
                                            }
                                        }
                                        continue;
                                    }
                                    if is_vrf1_packet(&buf[..size]) {
                                        if fec_active {
                                            let now = Instant::now();
                                            if size == VRF1_HDR_LEN && buf[11] == VRF1_FLAG_FEEDBACK {
                                                if let Some((raw_loss_bps, _rec_delta)) =
                                                    decode_feedback_packet(&buf[..size])
                                                {
                                                    let fb_parity = fec_encoder
                                                        .on_peer_feedback(raw_loss_bps, now);
                                                    if !fb_parity.is_empty() {
                                                        if pacer_enabled {
                                                            for pkt in fb_parity {
                                                                pacer.enqueue(pkt);
                                                            }
                                                            send_paced_batch(
                                                                &udp,
                                                                &mut pacer,
                                                                now,
                                                                &mut last_tx,
                                                                &loss_counters,
                                                                &bypass_loss_counters,
                                                                fec_active,
                                                                &send_congestion,
                                                            )
                                                            .await;
                                                        } else {
                                                            for pkt in fb_parity {
                                                                let _ = udp.send(&pkt).await;
                                                            }
                                                        }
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
                                                        if track_tx_backlog {
                                                            tx_tracker.on_rx_kcp_payload(
                                                                pkt.payload(),
                                                                epoch,
                                                                &send_congestion,
                                                            );
                                                        }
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
                                    if track_tx_backlog {
                                        tx_tracker.on_rx_kcp_payload(
                                            pkt.payload(),
                                            epoch,
                                            &send_congestion,
                                        );
                                    }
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
                                tokio::time::sleep(Duration::from_millis(10)).await;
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
        self.deactivate_video_channel();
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
            video_udp_enabled: false,
            ..Default::default()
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
            video_udp_enabled: false,
            ..Default::default()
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

    fn make_kcp_ack_segment(ack_sn: u32, una: u32) -> Vec<u8> {
        let mut buf = vec![0u8; IKCP_OVERHEAD];
        buf[4] = IKCP_CMD_ACK;
        buf[12..16].copy_from_slice(&ack_sn.to_le_bytes());
        buf[16..20].copy_from_slice(&una.to_le_bytes());
        buf
    }

    #[test]
    fn packet_pacer_spreads_200kb_idr_burst_with_bounded_single_burst_and_target_rate() {
        let t0 = Instant::now();
        let mut pacer = PacketPacer::new(t0);
        // 10 Mbps target video bitrate -> 13.5 Mbps paced wire rate (1.6875 MB/s).
        pacer.update_target_bitrate_kbps(10_000);

        // Enqueue a ~200 KB IDR burst (~170 MTU packets of 1200 bytes).
        const PACKET_LEN: usize = 1200;
        const TOTAL_PACKETS: usize = 170;
        for i in 0..TOTAL_PACKETS {
            pacer.enqueue(vec![(i & 0xFF) as u8; PACKET_LEN]);
        }

        // First burst at t0 MUST be strictly bounded (never dump all 170 packets in 0 ms).
        let first_batch = pacer.pop_ready(t0);
        assert!(
            !first_batch.is_empty() && first_batch.len() <= 12,
            "expected bounded initial burst <= 12 packets, got {}",
            first_batch.len()
        );
        assert!(pacer.len() > 150);

        // Advance in 2 ms pacing ticks until drained; verify every single tick stays bounded
        // and total drain duration matches ~200 KB / 1.6875 MB/s (~110–130 ms).
        let mut sent_packets = first_batch.len();
        let mut max_tick_packets = first_batch.len();
        let mut elapsed_ms = 0u64;
        while pacer.len() > 0 {
            elapsed_ms += 2;
            let batch = pacer.pop_ready(t0 + Duration::from_millis(elapsed_ms));
            max_tick_packets = max_tick_packets.max(batch.len());
            sent_packets += batch.len();
            assert!(elapsed_ms < 500, "pacer failed to drain within 500 ms");
        }
        assert_eq!(sent_packets, TOTAL_PACKETS);
        assert!(
            max_tick_packets <= 12,
            "single tick burst exceeded ceiling: {max_tick_packets}"
        );
        assert!(
            (95..=145).contains(&elapsed_ms),
            "expected 200 KB burst at 13.5 Mbps to spread over ~115 ms, got {elapsed_ms} ms"
        );

        // Low target bitrate (1 Mbps) must obey the 4 Mbps pacing floor.
        pacer.update_target_bitrate_kbps(1_000);
        assert!(
            (pacer.rate_bytes_per_sec - 500_000.0).abs() < 1.0,
            "expected 4 Mbps (500 KB/s) floor, got {} B/s",
            pacer.rate_bytes_per_sec
        );
    }

    #[test]
    fn kcp_tx_backlog_tracker_measures_waitsnd_oldest_age_and_residual_retransmits() {
        let epoch = Instant::now();
        let stats = KcpSendCongestionStats::default();
        let mut tracker = KcpTxBacklogTracker::default();

        // Send 20 new PUSH segments (sn 1..=20)
        for sn in 1u32..=20 {
            let seg = make_kcp_push_segment(sn, 1000);
            assert!(tracker.on_tx_kcp_payload(&seg, epoch, epoch, &stats));
        }
        // Pure ACK outbound payload must return false (bypasses pacer).
        assert!(!tracker.on_tx_kcp_payload(&make_kcp_ack_segment(1, 1), epoch, epoch, &stats));
        // Retransmit 4 segments (20% of total 24 pushes -> ~16.7% residual loss)
        for sn in [3u32, 4, 5, 6] {
            assert!(tracker.on_tx_kcp_payload(
                &make_kcp_push_segment(sn, 1000),
                epoch + Duration::from_millis(50),
                epoch,
                &stats
            ));
        }

        // Peer cumulatively ACKs sn < 11 (una=11) plus selective ACKs sn=12, 13 -> 8 still unacked.
        let mut ack_payload = make_kcp_ack_segment(12, 11);
        ack_payload.extend_from_slice(&make_kcp_ack_segment(13, 11));
        tracker.on_rx_kcp_payload(&ack_payload, epoch, &stats);
        // Pacer backlog must NOT be double-counted into waitsnd_segs (unacked already covers it).
        stats.pacer_queue_len.store(5, Ordering::Relaxed);

        let snap = stats.snapshot(epoch);
        assert_eq!(snap.waitsnd_segs, 8);
        assert_eq!(snap.pacer_queue_len, 5);
        let loss = snap.tx_residual_loss_pct.expect("expected tx loss sample");
        assert!(
            (loss - (4.0 * 100.0 / 24.0)).abs() < 0.2,
            "unexpected tx residual loss: {loss}"
        );

        // Peer ACKs everything (una=21) -> waitsnd & oldest_unacked_ms return to 0.
        stats.pacer_queue_len.store(0, Ordering::Relaxed);
        tracker.on_rx_kcp_payload(&make_kcp_ack_segment(20, 21), epoch, &stats);
        let drained = stats.snapshot(epoch);
        assert_eq!(drained.waitsnd_segs, 0);
        assert_eq!(drained.oldest_unacked_ms, 0);
    }

    #[tokio::test]
    async fn fec_active_pacer_keeps_vrf1_group_ids_monotonic_when_pure_acks_bypass() {
        // Reproduce P1-1: enable FEC + pacing at 4 Mbps, push a large IDR-sized burst while
        // the receiver continuously sends data/ACKs (triggering pure ACK & control traffic on
        // the sender side). Verify every VRF1 packet arrives with monotonic group_ids (never
        // jumped ahead by bypassed control traffic) and 0% phantom raw loss!
        let ep_server = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let ep_client = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let proxy_server = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let proxy_client = UdpSocket::bind("127.0.0.1:0").await.unwrap();

        ep_server.connect(proxy_server.local_addr().unwrap()).await.unwrap();
        proxy_server.connect(ep_server.local_addr().unwrap()).await.unwrap();
        ep_client.connect(proxy_client.local_addr().unwrap()).await.unwrap();
        proxy_client.connect(ep_client.local_addr().unwrap()).await.unwrap();

        let inject_one_feedback = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let max_group_gap = Arc::new(AtomicU32::new(0));
        let max_gap_clone = max_group_gap.clone();
        let inject_clone = inject_one_feedback.clone();
        let proxy_task = tokio::spawn(async move {
            let mut buf_s = vec![0u8; 2048];
            let mut buf_c = vec![0u8; 2048];
            let mut last_gid: Option<u32> = None;
            loop {
                tokio::select! {
                    res = proxy_server.recv(&mut buf_s) => {
                        let Ok(n) = res else { break };
                        let pkt = &buf_s[..n];
                        if is_vrf1_packet(pkt) && pkt[11] != VRF1_FLAG_FEEDBACK {
                            let gid = u32::from_be_bytes([pkt[4], pkt[5], pkt[6], pkt[7]]);
                            if let Some(prev) = last_gid {
                                let diff = gid.wrapping_sub(prev) as i32;
                                if diff < 0 {
                                    let back = diff.unsigned_abs();
                                    max_gap_clone.fetch_max(back, Ordering::Relaxed);
                                }
                            }
                            last_gid = Some(match last_gid {
                                Some(prev) if (gid.wrapping_sub(prev) as i32) > 0 => gid,
                                Some(prev) => prev,
                                None => gid,
                            });
                        }
                        let _ = proxy_client.send(pkt).await;
                    }
                    res = proxy_client.recv(&mut buf_c) => {
                        let Ok(n) = res else { break };
                        if inject_clone.swap(false, Ordering::Relaxed) {
                            // Force sender FEC into Rs10_2 (4% feedback) so VRF1 shards are active.
                            let fb = encode_feedback_packet(400, 0);
                            let _ = proxy_server.send(&fb).await;
                        }
                        let _ = proxy_server.send(&buf_c[..n]).await;
                    }
                }
            }
        });

        let fec_opts = KcpVibeOptions {
            fec_enabled: true,
            fast_input_enabled: false,
            video_udp_enabled: false,
            ..Default::default()
        };
        let (acc_res, con_res) = tokio::join!(
            KcpStream::accept_with_vibe_options(
                Arc::new(ep_server),
                Duration::from_secs(5),
                None,
                KcpTuningProfile::VibeP2p,
                fec_opts,
            ),
            KcpStream::connect_with_vibe_options(
                Arc::new(ep_client),
                Duration::from_secs(5),
                KcpTuningProfile::VibeP2p,
                fec_opts,
            ),
        );
        let (kcp_server, mut stream_server) = acc_res.expect("server accept");
        let (kcp_client, mut stream_client) = con_res.expect("client connect");

        // Trigger Rs10_2 on server and pace at 4 Mbps floor so pacer holds a deep queue.
        kcp_server.set_pacing_bitrate_kbps(1_000);
        inject_one_feedback.store(true, Ordering::Relaxed);
        stream_client
            .send_bytes(Bytes::from_static(b"wake-fec"))
            .await
            .unwrap();
        let _ = stream_server.next_timeout(2000).await.unwrap().unwrap();
        tokio::time::sleep(Duration::from_millis(30)).await;

        // Send a 180 KB video burst from server while client sends 20 small reverse messages
        // (forcing server KCP to emit pure ACKs mid-burst while pacer is queued).
        let idr = Bytes::from(vec![0x7Au8; 180 * 1024]);
        let recv_task = tokio::spawn(async move {
            for i in 0..20u8 {
                let _ = stream_client.send_bytes(Bytes::from(vec![i; 16])).await;
                tokio::time::sleep(Duration::from_millis(8)).await;
            }
            let got = stream_client.next_timeout(5000).await.unwrap().unwrap();
            assert_eq!(got.len(), 180 * 1024);
            stream_client
        });

        stream_server.send_bytes(idr).await.unwrap();
        for _ in 0..20 {
            let _ = stream_server.next_timeout(3000).await.unwrap().unwrap();
        }
        let _stream_client = recv_task.await.unwrap();

        // Zero VRF1 group_id backward inversion (no control packet ever leaped ahead!).
        assert_eq!(
            max_group_gap.load(Ordering::Relaxed),
            0,
            "VRF1 group_id regressed because a bypassed packet allocated a newer group_id"
        );
        let stats = kcp_client.take_interval_fec_stats();
        assert_eq!(stats.effective_loss_pct.unwrap_or(0.0), 0.0);
        proxy_task.abort();
    }

    #[tokio::test]
    async fn bandwidth_limited_udp_with_vri1_active_surfaces_kcp_backlog_while_vri1_stays_fast() {
        use base::message_proto::{message, TestDelay};
        use hbb_common::sodiumoxide::crypto::secretbox;

        // Build a bandwidth-limited proxy (~400 KB/s = 3.2 Mbps) on non-VRI1 packets while
        // letting VRI1 pass immediately (reproducing the exact VRI1 x VideoQoS blind-spot).
        let ep_server = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let ep_client = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let proxy_server = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let proxy_client = UdpSocket::bind("127.0.0.1:0").await.unwrap();

        ep_server.connect(proxy_server.local_addr().unwrap()).await.unwrap();
        proxy_server.connect(ep_server.local_addr().unwrap()).await.unwrap();
        ep_client.connect(proxy_client.local_addr().unwrap()).await.unwrap();
        proxy_client.connect(ep_client.local_addr().unwrap()).await.unwrap();

        let throttle_on = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let throttle_flag = throttle_on.clone();
        let proxy_task = tokio::spawn(async move {
            let mut buf_s = vec![0u8; 2048];
            let mut buf_c = vec![0u8; 2048];
            // Non-blocking 1.2 Mbps (150 KB/s) policer on non-VRI1 packets so VRI1 is never
            // head-of-line blocked by the proxy itself.
            let rate_bytes_per_sec = 150_000.0_f64;
            let burst_cap = 6_000.0_f64;
            let mut tokens = burst_cap;
            let mut last_refill = Instant::now();
            loop {
                tokio::select! {
                    res = proxy_server.recv(&mut buf_s) => {
                        let Ok(n) = res else { break };
                        let pkt = &buf_s[..n];
                        if is_vri1_packet(pkt) || !throttle_flag.load(Ordering::Relaxed) {
                            let _ = proxy_client.send(pkt).await;
                        } else {
                            let now = Instant::now();
                            let elapsed = now.saturating_duration_since(last_refill).as_secs_f64();
                            last_refill = now;
                            tokens = (tokens + elapsed * rate_bytes_per_sec).min(burst_cap);
                            if tokens >= n as f64 {
                                tokens -= n as f64;
                                let _ = proxy_client.send(pkt).await;
                            }
                        }
                    }
                    res = proxy_client.recv(&mut buf_c) => {
                        let Ok(n) = res else { break };
                        let _ = proxy_server.send(&buf_c[..n]).await;
                    }
                }
            }
        });

        let opts = KcpVibeOptions {
            fec_enabled: true,
            fast_input_enabled: true,
            video_udp_enabled: false,
            ..Default::default()
        };
        let (acc_res, con_res) = tokio::join!(
            KcpStream::accept_with_vibe_options(
                Arc::new(ep_server),
                Duration::from_secs(5),
                None,
                KcpTuningProfile::VibeP2p,
                opts,
            ),
            KcpStream::connect_with_vibe_options(
                Arc::new(ep_client),
                Duration::from_secs(5),
                KcpTuningProfile::VibeP2p,
                opts,
            ),
        );
        let (kcp_server, mut stream_server) = acc_res.expect("server accept");
        let (kcp_client, mut stream_client) = con_res.expect("client connect");

        let mat = FastInputKeyMaterial::from_handshake(
            &secretbox::Key([0x44; 32]),
            &[0x33; 32],
            &[0x55; 32],
        )
        .unwrap();
        kcp_client.arm_fast_input(&mat, true);
        kcp_server.arm_fast_input(&mat, false);
        let mut rx_client = kcp_client.take_fast_input_rx().unwrap();
        let mut rx_server = kcp_server.take_fast_input_rx().unwrap();

        // Turn on 1.6 Mbps bottleneck while server pushes ~600 KB of video frames at 20 Mbps pacing.
        throttle_on.store(true, Ordering::Relaxed);
        kcp_server.set_pacing_bitrate_kbps(20_000);
        let drain_client = tokio::spawn(async move {
            while let Some(Ok(_)) = stream_client.next_timeout(2000).await {}
        });
        let video_frame = Bytes::from(vec![0xEFu8; 40 * 1024]);
        for _ in 0..15 {
            let _ = stream_server.send_bytes(video_frame.clone()).await;
        }
        tokio::time::sleep(Duration::from_millis(250)).await;

        // 1. VRI1 bare-path probe still completes < 30 ms despite KCP backlog.
        let mut vri_probe = Message::new();
        vri_probe.set_test_delay(TestDelay {
            time: -1,
            ..Default::default()
        });
        let t0 = Instant::now();
        assert!(kcp_server.try_send_fast_input(&vri_probe).is_some());
        let got_at_client = tokio::time::timeout(Duration::from_millis(100), rx_client.recv())
            .await
            .unwrap()
            .unwrap();
        assert!(kcp_client.try_send_fast_input(&got_at_client).is_some());
        let got_at_server = tokio::time::timeout(Duration::from_millis(100), rx_server.recv())
            .await
            .unwrap()
            .unwrap();
        assert!(matches!(
            got_at_server.union,
            Some(message::Union::TestDelay(td)) if td.time == -1
        ));
        assert!(t0.elapsed() < Duration::from_millis(50));

        // 2. Server-side KCP congestion snapshot accurately exposes the real backlog (`waitsnd` + age).
        let snap = kcp_server.take_send_congestion_snapshot();
        assert!(
            snap.waitsnd_segs >= 32 && snap.oldest_unacked_ms >= 50,
            "expected KCP send backlog to be visible despite fast VRI1, got {snap:?}"
        );

        drain_client.abort();
        proxy_task.abort();
    }

    #[tokio::test]
    async fn vrv1_loopback_delivers_frames_and_respects_legacy_kcp_fallback() {
        use hbb_common::sodiumoxide::crypto::secretbox;

        // 1. Legacy fallback: video_udp_enabled = false leaves VRV1 inactive even after arming.
        let (a_leg, b_leg) = connected_pair().await;
        let leg_opts = KcpVibeOptions {
            fec_enabled: true,
            fast_input_enabled: true,
            video_udp_enabled: false,
            ..Default::default()
        };
        let (acc_l, con_l) = tokio::join!(
            KcpStream::accept_with_vibe_options(
                b_leg,
                Duration::from_secs(5),
                None,
                KcpTuningProfile::VibeP2p,
                leg_opts,
            ),
            KcpStream::connect_with_vibe_options(
                a_leg,
                Duration::from_secs(5),
                KcpTuningProfile::VibeP2p,
                leg_opts,
            ),
        );
        let (kcp_s_leg, mut st_s_leg) = acc_l.expect("legacy accept");
        let (kcp_c_leg, mut st_c_leg) = con_l.expect("legacy connect");
        let km = FastInputKeyMaterial::from_handshake(
            &secretbox::Key([0x77; 32]),
            &[0x12; 32],
            &[0x34; 32],
        )
        .unwrap();
        kcp_s_leg.arm_video_channel(&km, false);
        kcp_c_leg.arm_video_channel(&km, true);
        assert!(!kcp_s_leg.is_video_channel_active());
        assert!(!kcp_c_leg.is_video_channel_active());
        assert!(kcp_c_leg.take_video_rx().is_none());
        assert_eq!(
            kcp_s_leg.try_send_video_frame(&Message::new()),
            VideoSendOutcome::Inactive
        );
        assert_eq!(kcp_s_leg.video_oldest_queued_ms(), 0);
        st_s_leg.send_bytes(Bytes::from_static(b"legacy-kcp-ok")).await.unwrap();
        let got_leg = st_c_leg.next_timeout(2000).await.unwrap().unwrap();
        assert_eq!(&got_leg[..], b"legacy-kcp-ok");
        drop((kcp_s_leg, kcp_c_leg, st_s_leg, st_c_leg));

        // 2. VRV1 enabled: delivers large fragmented frames over VRV1 while control stays on KCP.
        let (a, b) = connected_pair().await;
        let opts = KcpVibeOptions {
            fec_enabled: true,
            fast_input_enabled: true,
            video_udp_enabled: true,
            ..Default::default()
        };
        let (acc, con) = tokio::join!(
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
        let (kcp_s, mut st_s) = acc.expect("vrv1 server accept");
        let (kcp_c, mut st_c) = con.expect("vrv1 client connect");
        kcp_s.arm_video_channel(&km, false);
        kcp_c.arm_video_channel(&km, true);
        assert!(kcp_s.is_video_channel_active());
        assert!(kcp_c.is_video_channel_active());
        let mut video_rx = kcp_c.take_video_rx().expect("client video_rx");

        let frame_bytes = Bytes::from(
            (0usize..64 * 1024)
                .map(|i| (i.wrapping_mul(19) & 0xFF) as u8)
                .collect::<Vec<u8>>(),
        );
        assert!(kcp_s.try_send_raw_video_frame(0, true, frame_bytes.clone()));

        let inbound = tokio::time::timeout(Duration::from_secs(2), video_rx.recv())
            .await
            .expect("vrv1 frame timeout")
            .expect("vrv1 frame recv");
        match inbound {
            VideoChannelInbound::Raw {
                display_id,
                is_keyframe,
                payload,
            } => {
                assert_eq!(display_id, 0);
                assert!(is_keyframe);
                assert_eq!(payload, frame_bytes);
            }
            _ => panic!("expected Raw frame"),
        }

        // Control plane over KCP remains unaffected.
        st_s.send_bytes(Bytes::from_static(b"ctrl-ok")).await.unwrap();
        let ctrl = st_c.next_timeout(2000).await.unwrap().unwrap();
        assert_eq!(&ctrl[..], b"ctrl-ok");
        assert_eq!(kcp_s.video_oldest_queued_ms(), 0);
        assert_eq!(
            kcp_s.try_send_video_frame(&Message::new()),
            VideoSendOutcome::Inactive
        );
    }

    #[tokio::test]
    async fn vibe_p2p_mtu_override_clamps_and_transfers_at_1160() {
        assert_eq!(KcpStream::effective_vibe_mtu(None), 1200);
        assert_eq!(KcpStream::effective_vibe_mtu(Some(1160)), 1160);
        assert_eq!(KcpStream::effective_vibe_mtu(Some(200)), 576);
        assert_eq!(KcpStream::effective_vibe_mtu(Some(1500)), 1200);

        let (a, b) = connected_pair().await;
        let opts = KcpVibeOptions {
            fec_enabled: true,
            fast_input_enabled: true,
            video_udp_enabled: true,
            mtu_override: Some(1160),
        };
        let (acc, con) = tokio::join!(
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
        let (_kcp_s, mut st_s) = acc.expect("mtu=1160 server accept");
        let (_kcp_c, mut st_c) = con.expect("mtu=1160 client connect");
        let payload = Bytes::from(vec![0x5Au8; 16 * 1024]);
        st_s.send_bytes(payload.clone()).await.unwrap();
        let got = st_c.next_timeout(2_000).await.unwrap().unwrap();
        assert_eq!(&got[..], &payload[..]);
    }

    #[tokio::test]
    async fn test_vri1_logical_blackhole_rescues_release_via_fallback_rx_and_degrades_to_kcp() {
        use base::message_proto::{message, MouseEvent};

        let opts = KcpVibeOptions {
            fec_enabled: false,
            fast_input_enabled: true,
            video_udp_enabled: false,
            mtu_override: None,
        };
        let a = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let b = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();

        let (acc, con) = tokio::join!(
            KcpStream::accept_with_vibe_options(b, Duration::from_secs(5), None, KcpTuningProfile::VibeP2p, opts),
            KcpStream::connect_with_vibe_options(a, Duration::from_secs(5), KcpTuningProfile::VibeP2p, opts),
        );
        let (_kcp_server, mut st_server) = acc.unwrap();
        let (kcp_client, mut st_client) = con.unwrap();

        // Client arms VRI1 while server intentionally does NOT arm VRI1 (simulating a logical
        // VRI1 blackhole / hot-swap desync while underlying KCP stream remains healthy).
        let mat = FastInputKeyMaterial::from_handshake(
            &hbb_common::sodiumoxide::crypto::secretbox::Key([0x44; 32]),
            &[0x11; 32],
            &[0x22; 32],
        )
        .unwrap();
        kcp_client.arm_fast_input(&mat, true);
        let mut fallback_rx = kcp_client
            .take_fast_input_fallback_rx()
            .expect("expected fallback_rx after arm_fast_input");
        assert!(kcp_client.is_fast_input_active());

        let mut down = Message::new();
        down.set_mouse_event(MouseEvent {
            mask: crate::common::input::MOUSE_TYPE_DOWN
                | (crate::common::input::MOUSE_BUTTON_LEFT << 3),
            ..Default::default()
        });
        let mut up = Message::new();
        up.set_mouse_event(MouseEvent {
            mask: crate::common::input::MOUSE_TYPE_UP
                | (crate::common::input::MOUSE_BUTTON_LEFT << 3),
            ..Default::default()
        });

        assert!(kcp_client.try_send_fast_input(&down).is_some());
        assert!(kcp_client.try_send_fast_input(&down).is_some());
        assert!(kcp_client.try_send_fast_input(&up).is_some());

        // Rescued MouseUp must emerge from fallback_rx and deliver over healthy KCP Stream!
        let rescued = tokio::time::timeout(Duration::from_millis(400), fallback_rx.recv())
            .await
            .expect("fallback_rx timed out")
            .expect("fallback_rx closed");
        assert!(matches!(
            rescued.union,
            Some(message::Union::MouseEvent(ref m))
                if m.mask == (crate::common::input::MOUSE_TYPE_UP | (crate::common::input::MOUSE_BUTTON_LEFT << 3))
        ));

        st_client.send(&rescued).await.unwrap();
        let bytes = st_server.next_timeout(2_000).await.unwrap().unwrap();
        let received: Message =
            hbb_common::protobuf::Message::parse_from_bytes(&bytes).unwrap();
        assert_eq!(received, rescued);

        // Circuit breaker must have opened and degraded subsequent fast-input sends to KCP.
        let mut degraded = false;
        for _ in 0..20 {
            if !kcp_client.is_fast_input_active() {
                degraded = true;
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert!(degraded, "expected VRI1 circuit breaker to open on logical blackhole");
        assert!(kcp_client.try_send_fast_input(&down).is_none());
    }

    #[tokio::test]
    async fn test_vri1_cold_start_140ms_rtt_kcp_handshake_seeds_grace_with_zero_warmup_scroll_and_click()
    {
        use base::message_proto::MouseEvent;
        use crate::common::input::*;

        // Build a 0%-loss, 140ms RTT (70ms one-way) UDP proxy pair so KCP handshake itself
        // experiences real 140ms RTT and seeds `KcpStream.initial_rtt` automatically.
        let ep_c = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let ep_s = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let proxy_c = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let proxy_s = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        ep_c.connect(proxy_c.local_addr().unwrap()).await.unwrap();
        proxy_c.connect(ep_c.local_addr().unwrap()).await.unwrap();
        ep_s.connect(proxy_s.local_addr().unwrap()).await.unwrap();
        proxy_s.connect(ep_s.local_addr().unwrap()).await.unwrap();

        let one_way = Duration::from_millis(70);
        let proxy_c_tx = proxy_c.clone();
        let proxy_s_tx = proxy_s.clone();
        let proxy_task = tokio::spawn(async move {
            let mut buf_c = vec![0u8; 2048];
            let mut buf_s = vec![0u8; 2048];
            loop {
                tokio::select! {
                    res = proxy_c.recv(&mut buf_c) => {
                        let Ok(n) = res else { break };
                        let pkt = buf_c[..n].to_vec();
                        let dst = proxy_s_tx.clone();
                        tokio::spawn(async move {
                            tokio::time::sleep(one_way).await;
                            let _ = dst.send(&pkt).await;
                        });
                    }
                    res = proxy_s.recv(&mut buf_s) => {
                        let Ok(n) = res else { break };
                        let pkt = buf_s[..n].to_vec();
                        let dst = proxy_c_tx.clone();
                        tokio::spawn(async move {
                            tokio::time::sleep(one_way).await;
                            let _ = dst.send(&pkt).await;
                        });
                    }
                }
            }
        });

        let opts = KcpVibeOptions {
            fec_enabled: false,
            fast_input_enabled: true,
            video_udp_enabled: false,
            mtu_override: None,
        };
        let (acc, con) = tokio::join!(
            KcpStream::accept_with_vibe_options(
                ep_s,
                Duration::from_secs(5),
                None,
                KcpTuningProfile::VibeP2p,
                opts,
            ),
            KcpStream::connect_with_vibe_options(
                ep_c,
                Duration::from_secs(5),
                KcpTuningProfile::VibeP2p,
                opts,
            ),
        );
        let (kcp_server, _st_server) = acc.unwrap();
        let (kcp_client, _st_client) = con.unwrap();
        assert!(
            kcp_client
                .initial_rtt
                .is_some_and(|d| d >= Duration::from_millis(120)),
            "expected KCP 1-RTT connect handshake to capture >=120ms initial_rtt, got {:?}",
            kcp_client.initial_rtt
        );

        let mat = FastInputKeyMaterial::from_handshake(
            &hbb_common::sodiumoxide::crypto::secretbox::Key([0x55; 32]),
            &[0x33; 32],
            &[0x44; 32],
        )
        .unwrap();
        kcp_client.arm_fast_input(&mat, true);
        kcp_server.arm_fast_input(&mat, false);
        let mut rx_server = kcp_server.take_fast_input_rx().unwrap();
        let mut fallback_rx = kcp_client.take_fast_input_fallback_rx().unwrap();

        // NO warmup sleep and NO manual observe_fast_input_rtt call: immediately fire a 60Hz
        // Trackpad scroll burst + a 30ms MouseDown/MouseUp click!
        let phases = [
            MOUSE_SCROLL_PHASE_BEGAN,
            MOUSE_SCROLL_PHASE_CHANGED,
            MOUSE_SCROLL_PHASE_CHANGED,
            MOUSE_SCROLL_PHASE_CHANGED,
            MOUSE_SCROLL_PHASE_CHANGED,
            MOUSE_SCROLL_PHASE_ENDED,
        ];
        for phase in phases {
            let mut tp = Message::new();
            tp.set_mouse_event(MouseEvent {
                mask: MOUSE_TYPE_TRACKPAD | (phase << MOUSE_SCROLL_PHASE_SHIFT),
                y: 16,
                ..Default::default()
            });
            assert!(kcp_client.try_send_fast_input(&tp).is_some());
            tokio::time::sleep(Duration::from_millis(17)).await;
        }
        let mut down = Message::new();
        down.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_DOWN | (MOUSE_BUTTON_LEFT << 3),
            ..Default::default()
        });
        let mut up = Message::new();
        up.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_UP | (MOUSE_BUTTON_LEFT << 3),
            ..Default::default()
        });
        assert!(kcp_client.try_send_fast_input(&down).is_some());
        tokio::time::sleep(Duration::from_millis(30)).await;
        assert!(kcp_client.try_send_fast_input(&up).is_some());

        // Wait past full 140ms RTT + margin: zero spurious KCP fallback and circuit stays closed!
        let spurious = tokio::time::timeout(Duration::from_millis(300), fallback_rx.recv()).await;
        assert!(
            spurious.is_err(),
            "cold-start 140ms RTT KcpStream must emit zero spurious KCP fallbacks"
        );
        assert!(
            kcp_client.is_fast_input_active(),
            "cold-start 140ms RTT 60Hz scroll must not trip VRI1 circuit breaker"
        );

        let mut delivered = 0usize;
        while rx_server.try_recv().is_ok() {
            delivered += 1;
        }
        assert_eq!(delivered, 8, "all 6 trackpad events + down + up must arrive");

        kcp_client.deactivate_fast_input();
        kcp_server.deactivate_fast_input();
        proxy_task.abort();
    }
}
