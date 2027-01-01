use crate::vibe_p2p::{
    fast_input::{FastInputKeyMaterial, ReplayWindow},
    fec::{rs_encode_block, rs_recover_block, FecMode, MAX_FEC_DATA_SHARDS, MAX_FEC_PARITY_SHARDS},
};
use base::message_proto::{message, video_frame, Message, VideoFrame};
use hbb_common::{
    bytes::Bytes,
    protobuf::Message as ProtoMessage,
    sodiumoxide::crypto::secretbox,
    tokio::{
        self,
        net::UdpSocket,
        sync::{mpsc, watch, Notify},
        time::{self, Instant as TokioInstant},
    },
};
use std::{
    collections::{BTreeMap, HashMap, VecDeque},
    sync::{
        atomic::{compiler_fence, AtomicBool, AtomicU32, AtomicU64, AtomicU8, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

pub const VRV1_MAGIC: &[u8; 4] = b"VRV1";
pub const VRV1_HDR_LEN: usize = 17; // magic(4) + session_tag(4) + wire_seq(8) + kind(1)

pub const VRV1_KIND_DATA: u8 = 1;
pub const VRV1_KIND_FEC: u8 = 2;
pub const VRV1_KIND_NACK: u8 = 3;
pub const VRV1_KIND_TWCC: u8 = 4;
pub const VRV1_KIND_PLI: u8 = 5;

pub const VRV1_MAX_SHARD_PAYLOAD: usize = 1138;
const VRV1_DATA_INNER_HDR_LEN: usize = 26; // +2 bytes sender_srtt_ms +2 bytes display_seq
const VRV1_FEC_INNER_HDR_LEN: usize = 25; // +2 bytes display_seq
const VRV1_TWCC_INNER_LEN: usize = 27;
const VRV1_PLI_INNER_LEN: usize = 7;
pub const VRV1_MAX_PACKET_LEN: usize = 1200;

const FLAG_KEYFRAME: u8 = 0x01;
const FLAG_RAW_PAYLOAD: u8 = 0x02;
const FLAG_RETRANSMIT: u8 = 0x04;

const DOMAIN_S2C_KEY: &[u8] = b"vr-vrv1-s2c-key-v1\0";
const DOMAIN_C2S_KEY: &[u8] = b"vr-vrv1-c2s-key-v1\0";
const DOMAIN_SESSION_TAG: &[u8] = b"vr-vrv1-tag-v1\0";
const DOMAIN_S2C_NONCE: &[u8] = b"vr-vrv1-s2c-nonce-v1\0";
const DOMAIN_C2S_NONCE: &[u8] = b"vr-vrv1-c2s-nonce-v1\0";

// Anti-DoS bounds
pub const MAX_ACTIVE_RX_FRAMES: usize = 32;
pub const MAX_RX_BUFFER_BYTES: usize = 8 * 1024 * 1024;
const MAX_DISPLAY_READY_FRAMES: usize = 8;
const MAX_FRAME_ORIG_LEN: usize = 4 * 1024 * 1024;
const MAX_FRAME_FRAG_CNT: usize = 4096;
const MAX_TX_QUEUE_BYTES: usize = 8 * 1024 * 1024;
const MAX_TX_QUEUE_FRAMES: usize = 512;
const PROTO_MAX_TX_QUEUE_BYTES: usize = 1024 * 1024;
const PROTO_MAX_TX_QUEUE_FRAMES: usize = 16;
const RETX_MAX_BYTES: usize = 4 * 1024 * 1024;
const RETX_MAX_AGE: Duration = Duration::from_millis(600);
const MAX_NACK_ENTRIES_PER_PKT: usize = 32;
const MAX_NACK_ATTEMPTS_PER_SHARD: u8 = 4;
const MAX_COMPLETED_TRACKED: usize = 256;

// Pacer & GCC constants
const PACER_MIN_BURST_BYTES: f64 = 2_400.0; // <= 2 * 1200B on 8 Mbps links for ultra-low VRI1 queueing jitter
const PACER_MAX_BURST_BYTES: f64 = 24_000.0; // scales up on 20-100 Mbps links so 1-2ms OS timers never cap throughput
const PACER_MIN_WAIT: Duration = Duration::from_millis(1);
pub const GCC_MIN_BITRATE_KBPS: u32 = 1_000;
pub const GCC_INITIAL_BITRATE_KBPS: u32 = 12_000;
pub const GCC_DEFAULT_MAX_BITRATE_KBPS: u32 = 100_000;
const TWCC_PACKET_INTERVAL: u16 = 12;
const TWCC_OWD_SLIDING_WINDOW: usize = 24;
const TWCC_TIME_INTERVAL: Duration = Duration::from_millis(50);
const TWCC_SPARSE_INTERVAL: Duration = Duration::from_millis(100);
const TWCC_IDLE_RESET_THRESHOLD: Duration = Duration::from_secs(5);
const TWCC_MIN_BUCKET_DURATION: Duration = Duration::from_secs(10);
const RX_MAINT_TICK: Duration = Duration::from_millis(5);
const REORDER_HOLD_MS: u64 = 12;
const TAIL_STALL_HOLD_MS: u64 = 35;
const INBOUND_CHANNEL_CAP: usize = 256;
const PLI_EVENT_CHANNEL_CAP: usize = 32;
const VRV1_WARN_LOG_INTERVAL: Duration = Duration::from_secs(5);
const RAW_LOSS_NONE: u32 = u32::MAX;

#[inline]
fn zeroize_bytes(buf: &mut [u8]) {
    for b in buf.iter_mut() {
        unsafe {
            std::ptr::write_volatile(b, 0);
        }
    }
    compiler_fence(Ordering::SeqCst);
}

#[inline]
fn make_nonce(prefix: &[u8; 16], seq: u64) -> secretbox::Nonce {
    let mut bytes = [0u8; secretbox::NONCEBYTES];
    bytes[..16].copy_from_slice(prefix);
    bytes[16..24].copy_from_slice(&seq.to_be_bytes());
    secretbox::Nonce(bytes)
}

#[inline]
pub fn is_vrv1_packet(buf: &[u8]) -> bool {
    buf.len() >= 4 && &buf[0..4] == VRV1_MAGIC
}

/// Signed half-space wrapping comparison for per-display `display_seq: u16`.
/// Returns `> 0` if `a` is strictly newer than `b`, `0` if equal, `< 0` if stale.
#[inline]
fn display_seq_cmp(a: u16, b: u16) -> i16 {
    a.wrapping_sub(b) as i16
}

#[inline]
fn video_frame_is_key(vf: &VideoFrame) -> bool {
    use video_frame::Union::*;
    match &vf.union {
        Some(Vp8s(f)) | Some(Vp9s(f)) | Some(Av1s(f)) | Some(H264s(f)) | Some(H265s(f)) => {
            f.frames.iter().any(|e| e.key)
        }
        _ => false,
    }
}

/// Depth-2 intra-frame block interleaving: maps a fragment index `0..frag_cnt` to
/// `(block_id, local_idx_in_block, block_actual_k)`.
/// Consecutive blocks `(2p, 2p+1)` stripe even/odd fragments so a 4-packet burst drop hits
/// at most 2 shards per block and recovers in 0-RTT with `P = 2`.
pub(crate) fn frag_to_block(
    frag_idx: usize,
    frag_cnt: usize,
    fec_k: usize,
) -> Option<(usize, usize, usize)> {
    if fec_k == 0 || frag_cnt == 0 || frag_idx >= frag_cnt {
        return None;
    }
    let num_blocks = (frag_cnt + fec_k - 1) / fec_k;
    let raw_block = frag_idx / fec_k;
    let pair_idx = raw_block / 2;
    let b0 = pair_idx * 2;
    let b1 = b0 + 1;
    let pair_start = b0 * fec_k;
    if b1 < num_blocks {
        let pair_end = ((b1 + 1) * fec_k).min(frag_cnt);
        let pair_len = pair_end - pair_start;
        let offset = frag_idx - pair_start;
        if offset % 2 == 0 {
            Some((b0, offset / 2, (pair_len + 1) / 2))
        } else {
            Some((b1, offset / 2, pair_len / 2))
        }
    } else {
        let block_len = frag_cnt - pair_start;
        Some((b0, frag_idx - pair_start, block_len))
    }
}

/// Inverse of `frag_to_block`: maps `(block_id, local_idx)` back to `frag_idx`.
pub(crate) fn block_local_to_frag(
    block_id: usize,
    local_idx: usize,
    frag_cnt: usize,
    fec_k: usize,
) -> Option<usize> {
    if fec_k == 0 || frag_cnt == 0 {
        return None;
    }
    let num_blocks = (frag_cnt + fec_k - 1) / fec_k;
    if block_id >= num_blocks {
        return None;
    }
    let pair_idx = block_id / 2;
    let b0 = pair_idx * 2;
    let b1 = b0 + 1;
    let pair_start = b0 * fec_k;
    if b1 < num_blocks {
        let pair_end = ((b1 + 1) * fec_k).min(frag_cnt);
        let pair_len = pair_end - pair_start;
        let is_odd = (block_id % 2) == 1;
        let actual_k = if is_odd {
            pair_len / 2
        } else {
            (pair_len + 1) / 2
        };
        if local_idx >= actual_k {
            return None;
        }
        Some(pair_start + local_idx * 2 + usize::from(is_odd))
    } else {
        let actual_k = frag_cnt - pair_start;
        if local_idx >= actual_k {
            return None;
        }
        Some(pair_start + local_idx)
    }
}

/// Caps parity count on tiny tail/small blocks (`actual_k <= 5`) to `1` so small 5 KB static
/// frames never incur +40% parity bloat while scroll/IDR blocks keep full `P = 2`.
#[inline]
pub(crate) fn effective_block_p(base_p: u8, actual_k: usize) -> u8 {
    if base_p == 0 || actual_k == 0 {
        0
    } else if base_p >= 2 && actual_k <= 5 {
        1
    } else {
        base_p.min(MAX_FEC_PARITY_SHARDS as u8)
    }
}

/// Adaptive frame-level RS FEC mode selector capped at `10:2` (+20% parity) so combined
/// header + parity + NACK expansion stays comfortably `<= 1.35x` across all profiles.
#[inline]
fn select_vrv1_fec_mode(raw_loss_bps: u16) -> FecMode {
    let bps = raw_loss_bps.min(10_000);
    if bps < 25 {
        FecMode::Bypass
    } else if bps <= 120 {
        FecMode::Rs10_1
    } else {
        FecMode::Rs10_2
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VideoSendOutcome {
    Queued(usize),
    Congested,
    Oversize,
    Inactive,
}

#[derive(Debug, Clone)]
pub enum VideoChannelInbound {
    /// Serialized `Message` protobuf containing a `VideoFrame`.
    Proto(Bytes),
    /// Raw opaque frame payload (used by L1 transport benchmark and loopback tests).
    Raw {
        display_id: u16,
        is_keyframe: bool,
        payload: Bytes,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VideoChannelEvent {
    Pli { display_id: u16 },
    GccBitrateUpdate { target_bitrate_kbps: u32 },
}

/// Priority-separated receiver for server-side `VideoChannel` events:
/// `Pli` uses a dedicated bounded `mpsc` queue that always takes priority over
/// latest-value-wins `GccBitrateUpdate` updates delivered via `watch`.
pub struct VideoChannelEventRx {
    pli_rx: mpsc::Receiver<u16>,
    gcc_rx: watch::Receiver<Option<u32>>,
    pli_closed: bool,
    gcc_closed: bool,
}

impl VideoChannelEventRx {
    pub(crate) fn new(
        pli_rx: mpsc::Receiver<u16>,
        gcc_rx: watch::Receiver<Option<u32>>,
    ) -> Self {
        Self {
            pli_rx,
            gcc_rx,
            pli_closed: false,
            gcc_closed: false,
        }
    }

    pub async fn recv(&mut self) -> Option<VideoChannelEvent> {
        loop {
            if self.pli_closed && self.gcc_closed {
                return None;
            }
            if !self.pli_closed {
                match self.pli_rx.try_recv() {
                    Ok(display_id) => return Some(VideoChannelEvent::Pli { display_id }),
                    Err(mpsc::error::TryRecvError::Disconnected) => {
                        self.pli_closed = true;
                        continue;
                    }
                    Err(mpsc::error::TryRecvError::Empty) => {}
                }
            }
            tokio::select! {
                biased;
                res = self.pli_rx.recv(), if !self.pli_closed => {
                    match res {
                        Some(display_id) => return Some(VideoChannelEvent::Pli { display_id }),
                        None => self.pli_closed = true,
                    }
                }
                res = self.gcc_rx.changed(), if !self.gcc_closed => {
                    match res {
                        Ok(()) => {
                            if let Some(target_bitrate_kbps) = *self.gcc_rx.borrow_and_update() {
                                return Some(VideoChannelEvent::GccBitrateUpdate {
                                    target_bitrate_kbps,
                                });
                            }
                        }
                        Err(_) => self.gcc_closed = true,
                    }
                }
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct VideoChannelFecSnapshot {
    pub effective_loss_pct: Option<f32>,
    pub raw_loss_pct: Option<f32>,
    pub fec_mode: String,
    pub fec_saturated: bool,
    pub fec_recovered_total: u64,
}

pub struct VideoCryptoTx {
    tx_key: secretbox::Key,
    tx_nonce_prefix: [u8; 16],
    session_tag: [u8; 4],
    next_seq: u64,
    deactivated: bool,
}

impl VideoCryptoTx {
    fn new(key_mat: &FastInputKeyMaterial, is_initiator: bool) -> Self {
        let mut tag_full = key_mat.derive_32(DOMAIN_SESSION_TAG);
        let mut session_tag = [0u8; 4];
        session_tag.copy_from_slice(&tag_full[..4]);
        zeroize_bytes(&mut tag_full);

        // Initiator is client (sends C2S: NACK/TWCC/PLI); responder is server (sends S2C: DATA/FEC).
        let (key_domain, nonce_domain) = if is_initiator {
            (DOMAIN_C2S_KEY, DOMAIN_C2S_NONCE)
        } else {
            (DOMAIN_S2C_KEY, DOMAIN_S2C_NONCE)
        };
        let tx_key_bytes = key_mat.derive_32(key_domain);
        let mut nonce_full = key_mat.derive_32(nonce_domain);
        let mut tx_nonce_prefix = [0u8; 16];
        tx_nonce_prefix.copy_from_slice(&nonce_full[..16]);
        zeroize_bytes(&mut nonce_full);

        Self {
            tx_key: secretbox::Key(tx_key_bytes),
            tx_nonce_prefix,
            session_tag,
            next_seq: 1,
            deactivated: false,
        }
    }

    /// Seals `plaintext` whose first byte MUST already equal `kind`.
    fn seal(&mut self, kind: u8, plaintext: &[u8]) -> Option<(u64, Vec<u8>)> {
        if self.deactivated
            || plaintext.is_empty()
            || plaintext[0] != kind
            || !(VRV1_KIND_DATA..=VRV1_KIND_PLI).contains(&kind)
        {
            return None;
        }
        let wire_len = VRV1_HDR_LEN + secretbox::MACBYTES + plaintext.len();
        if wire_len > VRV1_MAX_PACKET_LEN {
            return None;
        }
        let seq = self.next_seq;
        let next_seq = seq.checked_add(1)?;
        self.next_seq = next_seq;

        let nonce = make_nonce(&self.tx_nonce_prefix, seq);
        let ciphertext = secretbox::seal(plaintext, &nonce, &self.tx_key);

        let mut pkt = Vec::with_capacity(VRV1_HDR_LEN + ciphertext.len());
        pkt.extend_from_slice(VRV1_MAGIC);
        pkt.extend_from_slice(&self.session_tag);
        pkt.extend_from_slice(&seq.to_be_bytes());
        pkt.push(kind);
        pkt.extend_from_slice(&ciphertext);
        Some((seq, pkt))
    }

    fn zeroize_and_deactivate(&mut self) {
        self.deactivated = true;
        zeroize_bytes(&mut self.tx_key.0);
        zeroize_bytes(&mut self.tx_nonce_prefix);
        zeroize_bytes(&mut self.session_tag);
    }
}

impl Drop for VideoCryptoTx {
    fn drop(&mut self) {
        self.zeroize_and_deactivate();
    }
}

pub struct VideoCryptoRx {
    rx_key: secretbox::Key,
    rx_nonce_prefix: [u8; 16],
    session_tag: [u8; 4],
    replay_window: ReplayWindow,
    deactivated: bool,
}

impl VideoCryptoRx {
    fn new(key_mat: &FastInputKeyMaterial, is_initiator: bool) -> Self {
        let mut tag_full = key_mat.derive_32(DOMAIN_SESSION_TAG);
        let mut session_tag = [0u8; 4];
        session_tag.copy_from_slice(&tag_full[..4]);
        zeroize_bytes(&mut tag_full);

        let (key_domain, nonce_domain) = if is_initiator {
            (DOMAIN_S2C_KEY, DOMAIN_S2C_NONCE)
        } else {
            (DOMAIN_C2S_KEY, DOMAIN_C2S_NONCE)
        };
        let rx_key_bytes = key_mat.derive_32(key_domain);
        let mut nonce_full = key_mat.derive_32(nonce_domain);
        let mut rx_nonce_prefix = [0u8; 16];
        rx_nonce_prefix.copy_from_slice(&nonce_full[..16]);
        zeroize_bytes(&mut nonce_full);

        Self {
            rx_key: secretbox::Key(rx_key_bytes),
            rx_nonce_prefix,
            session_tag,
            replay_window: ReplayWindow::default(),
            deactivated: false,
        }
    }

    /// Pre-checks `session_tag` + 64-bit `ReplayWindow` before AEAD open, verifies `kind`
    /// inside plaintext, and commits `wire_seq` ONLY after authentication passes.
    fn open(&mut self, pkt: &[u8]) -> Option<(u64, u8, Vec<u8>)> {
        if self.deactivated
            || pkt.len() < VRV1_HDR_LEN + secretbox::MACBYTES + 1
            || pkt.len() > VRV1_MAX_PACKET_LEN
            || &pkt[0..4] != VRV1_MAGIC
        {
            return None;
        }
        if pkt[4..8] != self.session_tag {
            return None;
        }
        let seq = u64::from_be_bytes([
            pkt[8], pkt[9], pkt[10], pkt[11], pkt[12], pkt[13], pkt[14], pkt[15],
        ]);
        let wire_kind = pkt[16];
        if !(VRV1_KIND_DATA..=VRV1_KIND_PLI).contains(&wire_kind) {
            return None;
        }
        if !self.replay_window.would_accept(seq) {
            return None;
        }
        let nonce = make_nonce(&self.rx_nonce_prefix, seq);
        let plaintext = secretbox::open(&pkt[VRV1_HDR_LEN..], &nonce, &self.rx_key).ok()?;
        if plaintext.is_empty() || plaintext[0] != wire_kind {
            return None;
        }
        self.replay_window.commit(seq);
        Some((seq, wire_kind, plaintext))
    }

    fn zeroize_and_deactivate(&mut self) {
        self.deactivated = true;
        zeroize_bytes(&mut self.rx_key.0);
        zeroize_bytes(&mut self.rx_nonce_prefix);
        zeroize_bytes(&mut self.session_tag);
    }
}

impl Drop for VideoCryptoRx {
    fn drop(&mut self) {
        self.zeroize_and_deactivate();
    }
}

#[derive(Debug, Clone)]
enum OutboundShard {
    Data {
        frame_id: u32,
        display_id: u16,
        display_seq: u16,
        flags: u8,
        orig_len: u32,
        frag_cnt: u16,
        frag_idx: u16,
        fec_k: u8,
        fec_p: u8,
        payload: Bytes,
        enqueued_at: Instant,
    },
    Fec {
        frame_id: u32,
        display_id: u16,
        display_seq: u16,
        flags: u8,
        orig_len: u32,
        frag_cnt: u16,
        block_id: u16,
        fec_k: u8,
        fec_p: u8,
        parity_idx: u8,
        payload: Bytes,
        enqueued_at: Instant,
    },
}

impl OutboundShard {
    fn wire_estimate_len(&self) -> usize {
        match self {
            Self::Data { payload, .. } => {
                VRV1_HDR_LEN + secretbox::MACBYTES + VRV1_DATA_INNER_HDR_LEN + payload.len()
            }
            Self::Fec { payload, .. } => {
                VRV1_HDR_LEN + secretbox::MACBYTES + VRV1_FEC_INNER_HDR_LEN + payload.len()
            }
        }
    }

    fn enqueued_at(&self) -> Instant {
        match self {
            Self::Data { enqueued_at, .. } | Self::Fec { enqueued_at, .. } => *enqueued_at,
        }
    }

    fn frame_id(&self) -> u32 {
        match self {
            Self::Data { frame_id, .. } | Self::Fec { frame_id, .. } => *frame_id,
        }
    }

    fn display_id(&self) -> u16 {
        match self {
            Self::Data { display_id, .. } | Self::Fec { display_id, .. } => *display_id,
        }
    }

    fn is_proto_pframe_for_display(&self, target_display: u16) -> bool {
        let (display_id, flags) = match self {
            Self::Data {
                display_id, flags, ..
            }
            | Self::Fec {
                display_id, flags, ..
            } => (*display_id, *flags),
        };
        display_id == target_display
            && (flags & FLAG_RAW_PAYLOAD) == 0
            && (flags & FLAG_KEYFRAME) == 0
    }

    fn is_proto_keyframe_for_display(&self, target_display: u16) -> bool {
        let (display_id, flags) = match self {
            Self::Data {
                display_id, flags, ..
            }
            | Self::Fec {
                display_id, flags, ..
            } => (*display_id, *flags),
        };
        display_id == target_display
            && (flags & FLAG_RAW_PAYLOAD) == 0
            && (flags & FLAG_KEYFRAME) != 0
    }

    fn encode_plaintext(&self, tx_ts_us: u32, sender_srtt_ms: u16) -> (u8, Vec<u8>) {
        match self {
            Self::Data {
                frame_id,
                display_id,
                display_seq,
                flags,
                orig_len,
                frag_cnt,
                frag_idx,
                fec_k,
                fec_p,
                payload,
                ..
            } => {
                let mut pt = Vec::with_capacity(VRV1_DATA_INNER_HDR_LEN + payload.len());
                pt.push(VRV1_KIND_DATA);
                pt.extend_from_slice(&tx_ts_us.to_be_bytes());
                pt.extend_from_slice(&frame_id.to_be_bytes());
                pt.extend_from_slice(&display_id.to_be_bytes());
                pt.push(*flags);
                pt.extend_from_slice(&orig_len.to_be_bytes());
                pt.extend_from_slice(&frag_cnt.to_be_bytes());
                pt.extend_from_slice(&frag_idx.to_be_bytes());
                pt.push(*fec_k);
                pt.push(*fec_p);
                pt.extend_from_slice(&sender_srtt_ms.to_be_bytes());
                pt.extend_from_slice(&display_seq.to_be_bytes());
                pt.extend_from_slice(payload);
                (VRV1_KIND_DATA, pt)
            }
            Self::Fec {
                frame_id,
                display_id,
                display_seq,
                flags,
                orig_len,
                frag_cnt,
                block_id,
                fec_k,
                fec_p,
                parity_idx,
                payload,
                ..
            } => {
                let mut pt = Vec::with_capacity(VRV1_FEC_INNER_HDR_LEN + payload.len());
                pt.push(VRV1_KIND_FEC);
                pt.extend_from_slice(&tx_ts_us.to_be_bytes());
                pt.extend_from_slice(&frame_id.to_be_bytes());
                pt.extend_from_slice(&display_id.to_be_bytes());
                pt.push(*flags);
                pt.extend_from_slice(&orig_len.to_be_bytes());
                pt.extend_from_slice(&frag_cnt.to_be_bytes());
                pt.extend_from_slice(&block_id.to_be_bytes());
                pt.push(*fec_k);
                pt.push(*fec_p);
                pt.push(*parity_idx);
                pt.extend_from_slice(&display_seq.to_be_bytes());
                pt.extend_from_slice(payload);
                (VRV1_KIND_FEC, pt)
            }
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct TwccFeedback {
    echo_tx_ts_us: u32,
    echo_hold_us: u32,
    queue_delay_us: u32,
    trend_slope_q16: i32,
    raw_loss_bps: u16,
    recv_bitrate_kbps: u32,
    rx_pkts_in_window: u16,
    fec_recovered_delta: u16,
}

impl TwccFeedback {
    fn encode_plaintext(&self) -> Vec<u8> {
        let mut pt = Vec::with_capacity(VRV1_TWCC_INNER_LEN);
        pt.push(VRV1_KIND_TWCC);
        pt.extend_from_slice(&self.echo_tx_ts_us.to_be_bytes());
        pt.extend_from_slice(&self.echo_hold_us.to_be_bytes());
        pt.extend_from_slice(&self.queue_delay_us.to_be_bytes());
        pt.extend_from_slice(&self.trend_slope_q16.to_be_bytes());
        pt.extend_from_slice(&self.raw_loss_bps.to_be_bytes());
        pt.extend_from_slice(&self.recv_bitrate_kbps.to_be_bytes());
        pt.extend_from_slice(&self.rx_pkts_in_window.to_be_bytes());
        pt.extend_from_slice(&self.fec_recovered_delta.to_be_bytes());
        pt
    }

    fn decode_plaintext(pt: &[u8]) -> Option<Self> {
        if pt.len() != VRV1_TWCC_INNER_LEN || pt[0] != VRV1_KIND_TWCC {
            return None;
        }
        Some(Self {
            echo_tx_ts_us: u32::from_be_bytes([pt[1], pt[2], pt[3], pt[4]]),
            echo_hold_us: u32::from_be_bytes([pt[5], pt[6], pt[7], pt[8]]),
            queue_delay_us: u32::from_be_bytes([pt[9], pt[10], pt[11], pt[12]]),
            trend_slope_q16: i32::from_be_bytes([pt[13], pt[14], pt[15], pt[16]]),
            raw_loss_bps: u16::from_be_bytes([pt[17], pt[18]]).min(10_000),
            recv_bitrate_kbps: u32::from_be_bytes([pt[19], pt[20], pt[21], pt[22]]),
            rx_pkts_in_window: u16::from_be_bytes([pt[23], pt[24]]),
            fec_recovered_delta: u16::from_be_bytes([pt[25], pt[26]]),
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct NackEntry {
    frame_id: u32,
    base_frag_idx: u16,
    bitmap: u32,
}

fn encode_nack_plaintext(entries: &[NackEntry]) -> Vec<u8> {
    let count = entries.len().min(MAX_NACK_ENTRIES_PER_PKT);
    let mut pt = Vec::with_capacity(2 + count * 10);
    pt.push(VRV1_KIND_NACK);
    pt.push(count as u8);
    for e in &entries[..count] {
        pt.extend_from_slice(&e.frame_id.to_be_bytes());
        pt.extend_from_slice(&e.base_frag_idx.to_be_bytes());
        pt.extend_from_slice(&e.bitmap.to_be_bytes());
    }
    pt
}

fn decode_nack_plaintext(pt: &[u8]) -> Option<Vec<NackEntry>> {
    if pt.len() < 2 || pt[0] != VRV1_KIND_NACK {
        return None;
    }
    let count = pt[1] as usize;
    if count == 0 || count > MAX_NACK_ENTRIES_PER_PKT || pt.len() != 2 + count * 10 {
        return None;
    }
    let mut out = Vec::with_capacity(count);
    for i in 0..count {
        let off = 2 + i * 10;
        out.push(NackEntry {
            frame_id: u32::from_be_bytes([pt[off], pt[off + 1], pt[off + 2], pt[off + 3]]),
            base_frag_idx: u16::from_be_bytes([pt[off + 4], pt[off + 5]]),
            bitmap: u32::from_be_bytes([pt[off + 6], pt[off + 7], pt[off + 8], pt[off + 9]]),
        });
    }
    Some(out)
}

fn encode_pli_plaintext(display_id: u16, last_dropped_frame_id: u32) -> Vec<u8> {
    let mut pt = Vec::with_capacity(VRV1_PLI_INNER_LEN);
    pt.push(VRV1_KIND_PLI);
    pt.extend_from_slice(&display_id.to_be_bytes());
    pt.extend_from_slice(&last_dropped_frame_id.to_be_bytes());
    pt
}

fn decode_pli_plaintext(pt: &[u8]) -> Option<(u16, u32)> {
    if pt.len() != VRV1_PLI_INNER_LEN || pt[0] != VRV1_KIND_PLI {
        return None;
    }
    let display_id = u16::from_be_bytes([pt[1], pt[2]]);
    let dropped_id = u32::from_be_bytes([pt[3], pt[4], pt[5], pt[6]]);
    Some((display_id, dropped_id))
}

/// 50–100 ms lightweight Google Congestion Control (delay-gradient + loss guard).
pub(crate) struct GccController {
    target_bitrate_kbps: u32,
    pacing_rate_kbps: u32,
    max_bitrate_kbps: u32,
    srtt_ms: f64,
    srtt_initialized: bool,
    acked_bitrate_kbps: f64,
    ambient_delay_ms: f64,
    in_slow_start: bool,
    drain_until: Option<Instant>,
    last_increase_at: Instant,
    last_emitted_bitrate_kbps: u32,
    last_emitted_at: Instant,
    emitted_once: bool,
    raw_loss_ewma_bps: f64,
    fec_mode: FecMode,
    fec_clean_streak: u8,
    overuse_streak: u8,
}

impl GccController {
    pub(crate) fn new(now: Instant, max_bitrate_kbps: u32) -> Self {
        let max_kbps = max_bitrate_kbps.clamp(GCC_MIN_BITRATE_KBPS, GCC_DEFAULT_MAX_BITRATE_KBPS);
        let init = GCC_INITIAL_BITRATE_KBPS.min(max_kbps);
        Self {
            target_bitrate_kbps: init,
            pacing_rate_kbps: init,
            max_bitrate_kbps: max_kbps,
            srtt_ms: 40.0,
            srtt_initialized: false,
            acked_bitrate_kbps: 0.0,
            ambient_delay_ms: 0.0,
            in_slow_start: true,
            drain_until: None,
            last_increase_at: now,
            last_emitted_bitrate_kbps: init,
            last_emitted_at: now,
            emitted_once: false,
            raw_loss_ewma_bps: 0.0,
            fec_mode: FecMode::Bypass,
            fec_clean_streak: 0,
            overuse_streak: 0,
        }
    }

    pub(crate) fn set_max_bitrate_kbps(&mut self, max_kbps: u32) {
        let clamped = max_kbps.clamp(GCC_MIN_BITRATE_KBPS, GCC_DEFAULT_MAX_BITRATE_KBPS);
        self.max_bitrate_kbps = clamped;
        if self.target_bitrate_kbps > clamped {
            self.target_bitrate_kbps = clamped;
            self.pacing_rate_kbps = self.pacing_rate_kbps.min(clamped);
        }
    }

    pub(crate) fn target_bitrate_kbps(&self) -> u32 {
        self.target_bitrate_kbps
    }

    pub(crate) fn pacing_rate_kbps(&self) -> u32 {
        self.pacing_rate_kbps
    }

    pub(crate) fn srtt_ms(&self) -> f64 {
        self.srtt_ms
    }

    pub(crate) fn fec_mode(&self) -> FecMode {
        self.fec_mode
    }

    fn update_fec_mode(&mut self, sample_raw_loss_bps: u16) {
        // Balanced EWMA so a single random packet drop in a 24-pkt window (417 bps) on a 0.5%
        // link stays in Rs10_1 (~1.15x wire), while 2% GE / 5% links promptly engage Rs10_2.
        let s = sample_raw_loss_bps as f64;
        if s > self.raw_loss_ewma_bps {
            self.raw_loss_ewma_bps = self.raw_loss_ewma_bps * 0.72 + s * 0.28;
        } else {
            self.raw_loss_ewma_bps = self.raw_loss_ewma_bps * 0.85 + s * 0.15;
        }
        let target = select_vrv1_fec_mode(self.raw_loss_ewma_bps.round() as u16);
        if target.level() > self.fec_mode.level() {
            self.fec_mode = target;
            self.fec_clean_streak = 0;
        } else if target.level() < self.fec_mode.level() {
            self.fec_clean_streak = self.fec_clean_streak.saturating_add(1);
            if self.fec_clean_streak >= 6 {
                self.fec_mode = target;
                self.fec_clean_streak = 0;
            }
        } else {
            self.fec_clean_streak = 0;
        }
    }

    /// Processes a 50–100 ms `TWCC` feedback report and returns `Some(new_target_kbps)`
    /// whenever the target changed by >= 5% or >= 150ms elapsed with a meaningful shift.
    pub(crate) fn on_twcc(
        &mut self,
        now: Instant,
        now_us: u32,
        fb: TwccFeedback,
        pacer_has_backlog: bool,
    ) -> Option<u32> {
        let total_elapsed_us = now_us.wrapping_sub(fb.echo_tx_ts_us);
        if total_elapsed_us > fb.echo_hold_us && total_elapsed_us < 5_000_000 {
            let rtt_ms = (total_elapsed_us - fb.echo_hold_us) as f64 / 1000.0;
            if (0.2..=2000.0).contains(&rtt_ms) {
                if !self.srtt_initialized {
                    self.srtt_ms = rtt_ms;
                    self.srtt_initialized = true;
                } else {
                    self.srtt_ms = self.srtt_ms * 0.75 + rtt_ms * 0.25;
                }
            }
        }

        let queue_delay_ms = fb.queue_delay_us as f64 / 1000.0;
        let trend_ms_per_sec = fb.trend_slope_q16 as f64 / 65_536.0;

        let is_sparse_app_limited = !pacer_has_backlog
            || (fb.recv_bitrate_kbps > 0
                && fb.recv_bitrate_kbps < (self.target_bitrate_kbps / 4).max(1_000)
                && trend_ms_per_sec <= 12.0
                && fb.raw_loss_bps < 200);

        if fb.rx_pkts_in_window >= 6 && fb.recv_bitrate_kbps > 0 {
            let sample = fb.recv_bitrate_kbps as f64;
            if pacer_has_backlog {
                // Prevent sparse app-limited windows from poisoning `acked_bitrate_kbps` down
                // to ~1 Mbps when a single small frame briefly latched `had_backlog_since_twcc`.
                let min_credible = (self.target_bitrate_kbps as f64) * 0.45;
                if self.acked_bitrate_kbps <= 0.0 {
                    self.acked_bitrate_kbps = sample;
                } else if sample >= min_credible || sample >= self.acked_bitrate_kbps {
                    self.acked_bitrate_kbps = self.acked_bitrate_kbps * 0.45 + sample * 0.55;
                } else {
                    self.acked_bitrate_kbps = self.acked_bitrate_kbps * 0.85 + sample * 0.15;
                }
            } else if sample > self.acked_bitrate_kbps {
                self.acked_bitrate_kbps = sample;
            }
        }

        self.update_fec_mode(fb.raw_loss_bps);

        // Learn empty-queue ambient Wi-Fi / WAN jitter floor ONLY when app-limited (never during
        // active network-limited streaming so genuine bufferbloat can never hide behind it).
        if queue_delay_ms < self.ambient_delay_ms {
            self.ambient_delay_ms = self.ambient_delay_ms * 0.50 + queue_delay_ms * 0.50;
        } else if is_sparse_app_limited && fb.raw_loss_bps < 100 && trend_ms_per_sec < 12.0 {
            self.ambient_delay_ms = (self.ambient_delay_ms * 0.75 + queue_delay_ms * 0.25).min(25.0);
        }
        let excess_delay_ms = (queue_delay_ms - self.ambient_delay_ms).max(0.0);

        // Scale FLAT/non-trending delay tolerance gently with RTT so real 150ms+ Wi-Fi/WAN
        // jitter (+/-8-15ms) never false-trips overuse at 0% loss, while keeping RISING-trend
        // (actively filling shallow 48KB router queue) detection tight at 4.2ms / 8.0ms so
        // VRI1 fast-input P99 stays <= RTT+20ms with zero queue-tail drops.
        let rtt_jitter_margin = ((self.srtt_ms - 50.0).max(0.0) * 0.06).min(7.5);
        let rising_mild_thresh = 4.2;
        let rising_spike_thresh = 8.0;
        let flat_mild_thresh = 6.0 + rtt_jitter_margin;
        let flat_spike_thresh = 13.5 + rtt_jitter_margin;
        let hold_pacer_thresh = 3.8 + rtt_jitter_margin * 0.5;
        let clean_recovery_thresh = 3.5 + rtt_jitter_margin * 0.6;

        let mild_elevated = !is_sparse_app_limited
            && ((excess_delay_ms >= rising_mild_thresh && trend_ms_per_sec > 10.0)
                || excess_delay_ms >= flat_mild_thresh);
        if mild_elevated {
            self.overuse_streak = self.overuse_streak.saturating_add(1);
        } else {
            self.overuse_streak = 0;
        }
        let delay_overuse = !is_sparse_app_limited
            && (self.overuse_streak >= 2
                || (excess_delay_ms >= rising_spike_thresh && trend_ms_per_sec > 10.0)
                || excess_delay_ms >= flat_spike_thresh);
        // Loss-based guard uses smoothed EWMA so a single 3-4 packet Gilbert-Elliott burst in a
        // 12-packet window (2500 bps) never falsely crushes bitrate when OWD is flat.
        let loss_overuse = (self.raw_loss_ewma_bps > 900.0 && excess_delay_ms >= rising_spike_thresh)
            || self.raw_loss_ewma_bps > 1800.0;

        if delay_overuse || loss_overuse {
            self.in_slow_start = false;
            let can_cut = self.drain_until.map_or(true, |until| now >= until);
            if can_cut {
                let ref_kbps = if self.acked_bitrate_kbps >= GCC_MIN_BITRATE_KBPS as f64 {
                    self.acked_bitrate_kbps
                } else {
                    self.target_bitrate_kbps as f64
                };
                let cut_factor = if excess_delay_ms >= 15.0 || loss_overuse {
                    0.85
                } else {
                    0.90
                };
                // Bound single-step drop to at most 50% of current target so a stale/sparse
                // acked_bitrate sample can never collapse 12+ Mbps straight to 1 Mbps in one tick,
                // while genuine high-rate overuse still cuts cleanly below delivery rate.
                let step_floor = (self.target_bitrate_kbps as f64) * 0.50;
                let cut_target = (ref_kbps * cut_factor)
                    .max(step_floor)
                    .clamp(GCC_MIN_BITRATE_KBPS as f64, self.max_bitrate_kbps as f64)
                    as u32;
                self.target_bitrate_kbps = cut_target.min(self.target_bitrate_kbps);
                let hold_ms = (self.srtt_ms * 1.05).clamp(35.0, 180.0) as u64;
                self.drain_until = Some(now + Duration::from_millis(hold_ms));
            }
            self.pacing_rate_kbps = ((self.target_bitrate_kbps as f64) * 0.85)
                .clamp(GCC_MIN_BITRATE_KBPS as f64, self.max_bitrate_kbps as f64)
                as u32;
        } else if mild_elevated || (!is_sparse_app_limited && excess_delay_ms >= hold_pacer_thresh)
        {
            // Mild queue present: bleed off gently below bottleneck rate without losing goodput.
            self.pacing_rate_kbps = ((self.target_bitrate_kbps as f64) * 0.94)
                .clamp(GCC_MIN_BITRATE_KBPS as f64, self.max_bitrate_kbps as f64)
                as u32;
        } else {
            // Low queue delay: finish any drain hold, then smoothly probe upward (at most 1 step/RTT).
            if self.drain_until.is_some_and(|until| now < until) {
                self.pacing_rate_kbps = ((self.target_bitrate_kbps as f64) * 0.96)
                    .clamp(GCC_MIN_BITRATE_KBPS as f64, self.max_bitrate_kbps as f64)
                    as u32;
            } else {
                self.drain_until = None;
                // Only probe higher bitrate aggressively when network-limited (pacer queued
                // backlog during the interval); when app-limited after a congestion cut, allow
                // gentle cooldown-paced recovery up to `recovery_ceiling` without inflating a
                // fresh uncongested static screen above `GCC_INITIAL_BITRATE_KBPS`.
                if !is_sparse_app_limited {
                    if self.in_slow_start
                        && excess_delay_ms < hold_pacer_thresh
                        && fb.raw_loss_bps < 100
                        && (self.srtt_ms < 20.0 || self.target_bitrate_kbps < 16_000)
                    {
                        let ss_interval =
                            Duration::from_millis((self.srtt_ms * 0.90).clamp(6.0, 130.0) as u64);
                        if now.saturating_duration_since(self.last_increase_at) >= ss_interval {
                            let mult = if self.srtt_ms < 15.0 { 2.5 } else { 1.25 };
                            let next = ((self.target_bitrate_kbps as f64) * mult)
                                .clamp(GCC_MIN_BITRATE_KBPS as f64, self.max_bitrate_kbps as f64)
                                as u32;
                            self.target_bitrate_kbps = next;
                            self.last_increase_at = now;
                        }
                    } else {
                        let min_step_interval =
                            Duration::from_millis((self.srtt_ms * 0.90).clamp(30.0, 155.0) as u64);
                        if now.saturating_duration_since(self.last_increase_at) >= min_step_interval
                        {
                            let step = (self.target_bitrate_kbps / 18).max(250);
                            let next = self
                                .target_bitrate_kbps
                                .saturating_add(step)
                                .min(self.max_bitrate_kbps);
                            self.target_bitrate_kbps = next;
                            self.last_increase_at = now;
                        }
                    }
                } else if excess_delay_ms < clean_recovery_thresh && fb.raw_loss_bps < 100 {
                    let acked_ceiling = if self.acked_bitrate_kbps > 0.0 {
                        ((self.acked_bitrate_kbps * 1.45) as u32).min(self.max_bitrate_kbps)
                    } else {
                        0
                    };
                    let recovery_ceiling = GCC_INITIAL_BITRATE_KBPS
                        .min(self.max_bitrate_kbps)
                        .max(acked_ceiling);
                    if self.target_bitrate_kbps < recovery_ceiling {
                        let rec_interval =
                            Duration::from_millis((self.srtt_ms * 1.5).max(200.0) as u64);
                        if now.saturating_duration_since(self.last_increase_at) >= rec_interval {
                            let step = (self.target_bitrate_kbps / 12).max(300);
                            self.target_bitrate_kbps = self
                                .target_bitrate_kbps
                                .saturating_add(step)
                                .min(recovery_ceiling);
                            self.last_increase_at = now;
                        }
                    }
                }
                // Give clean empty-queue links 1.20x pacing headroom so single scene-cut / window-switch
                // bursts drain promptly; immediately drops back to 0.94x / 0.85x as soon as queue forms.
                let pace_mult = if self.srtt_ms < 15.0 {
                    1.20
                } else if excess_delay_ms < 2.0 && fb.raw_loss_bps < 50 {
                    1.20
                } else {
                    1.05
                };
                self.pacing_rate_kbps = ((self.target_bitrate_kbps as f64) * pace_mult)
                    .clamp(
                        GCC_MIN_BITRATE_KBPS as f64,
                        (self.max_bitrate_kbps as f64) * 1.20,
                    ) as u32;
            }
        }

        let diff = self
            .target_bitrate_kbps
            .abs_diff(self.last_emitted_bitrate_kbps);
        let rel_changed = diff.saturating_mul(20) >= self.last_emitted_bitrate_kbps.max(1);
        let time_due =
            diff > 0 && now.saturating_duration_since(self.last_emitted_at) >= Duration::from_millis(150);
        if !self.emitted_once || rel_changed || time_due {
            self.emitted_once = true;
            self.last_emitted_bitrate_kbps = self.target_bitrate_kbps;
            self.last_emitted_at = now;
            Some(self.target_bitrate_kbps)
        } else {
            None
        }
    }
}

struct CachedFrame {
    display_id: u16,
    display_seq: u16,
    flags: u8,
    orig_len: u32,
    frag_cnt: u16,
    fec_k: u8,
    fec_p: u8,
    shards: Vec<Option<Bytes>>,
    last_retx_at: Vec<Option<Instant>>,
    last_sent_at: Instant,
    approx_bytes: usize,
}

struct RetxCache {
    frames: HashMap<u32, CachedFrame>,
    order: VecDeque<u32>,
    total_bytes: usize,
}

impl RetxCache {
    fn new() -> Self {
        Self {
            frames: HashMap::new(),
            order: VecDeque::new(),
            total_bytes: 0,
        }
    }

    /// Records a data shard at actual wire transmission time so unsent frames queued in the
    /// pacer never age out of the retransmit cache before leaving the NIC.
    #[allow(clippy::too_many_arguments)]
    fn record_sent_shard(
        &mut self,
        frame_id: u32,
        display_id: u16,
        display_seq: u16,
        flags: u8,
        orig_len: u32,
        frag_cnt: u16,
        frag_idx: u16,
        fec_k: u8,
        fec_p: u8,
        payload: Bytes,
        now: Instant,
    ) {
        let idx = frag_idx as usize;
        let cnt = frag_cnt as usize;
        if cnt == 0 || idx >= cnt {
            return;
        }
        let is_new_frame = !self.frames.contains_key(&frame_id);
        let entry = self.frames.entry(frame_id).or_insert_with(|| CachedFrame {
            display_id,
            display_seq,
            flags: flags & !FLAG_RETRANSMIT,
            orig_len,
            frag_cnt,
            fec_k,
            fec_p,
            shards: vec![None; cnt],
            last_retx_at: vec![None; cnt],
            last_sent_at: now,
            approx_bytes: 128,
        });
        entry.last_sent_at = now;
        if is_new_frame {
            self.order.push_back(frame_id);
            self.total_bytes = self.total_bytes.saturating_add(128);
        }
        if entry.shards[idx].is_none() {
            let added = payload.len();
            entry.shards[idx] = Some(payload);
            entry.approx_bytes = entry.approx_bytes.saturating_add(added);
            self.total_bytes = self.total_bytes.saturating_add(added);
        }
        self.evict(now);
    }

    fn touch_sent(&mut self, frame_id: u32, now: Instant) {
        if let Some(frame) = self.frames.get_mut(&frame_id) {
            frame.last_sent_at = now;
        }
    }

    fn evict(&mut self, now: Instant) {
        while let Some(&front_id) = self.order.front() {
            let expired = self.frames.get(&front_id).map_or(true, |f| {
                now.saturating_duration_since(f.last_sent_at) > RETX_MAX_AGE
                    || self.total_bytes > RETX_MAX_BYTES
            });
            if !expired {
                break;
            }
            self.order.pop_front();
            if let Some(removed) = self.frames.remove(&front_id) {
                self.total_bytes = self.total_bytes.saturating_sub(removed.approx_bytes);
            }
        }
    }

    fn collect_retransmits(
        &mut self,
        entries: &[NackEntry],
        now: Instant,
        cooldown: Duration,
    ) -> Vec<OutboundShard> {
        self.evict(now);
        let mut out = Vec::new();
        for entry in entries {
            let Some(frame) = self.frames.get_mut(&entry.frame_id) else {
                continue;
            };
            let mut bm = entry.bitmap;
            while bm != 0 {
                let bit = bm.trailing_zeros() as usize;
                bm &= bm - 1;
                let frag_idx = entry.base_frag_idx as usize + bit;
                if frag_idx >= frame.shards.len() {
                    continue;
                }
                let Some(ref payload) = frame.shards[frag_idx] else {
                    continue;
                };
                if let Some(prev) = frame.last_retx_at[frag_idx] {
                    if now.saturating_duration_since(prev) < cooldown {
                        continue;
                    }
                }
                frame.last_retx_at[frag_idx] = Some(now);
                out.push(OutboundShard::Data {
                    frame_id: entry.frame_id,
                    display_id: frame.display_id,
                    display_seq: frame.display_seq,
                    flags: frame.flags | FLAG_RETRANSMIT,
                    orig_len: frame.orig_len,
                    frag_cnt: frame.frag_cnt,
                    frag_idx: frag_idx as u16,
                    fec_k: frame.fec_k,
                    fec_p: frame.fec_p,
                    payload: payload.clone(),
                    enqueued_at: now,
                });
            }
        }
        out
    }
}

struct TxEngine {
    next_frame_id: u32,
    display_next_seq: HashMap<u16, u16>,
    retx_queue: VecDeque<OutboundShard>,
    data_queue: VecDeque<OutboundShard>,
    queued_payload_bytes: usize,
    queued_frames: usize,
    frame_remaining_shards: HashMap<u32, (usize, bool)>,
    tokens_bytes: f64,
    last_refill: Instant,
    had_backlog_since_twcc: bool,
    gcc: GccController,
    retx_cache: RetxCache,
}

impl TxEngine {
    fn new(now: Instant, max_bitrate_kbps: u32) -> Self {
        Self {
            next_frame_id: 1,
            display_next_seq: HashMap::new(),
            retx_queue: VecDeque::with_capacity(64),
            data_queue: VecDeque::with_capacity(256),
            queued_payload_bytes: 0,
            queued_frames: 0,
            frame_remaining_shards: HashMap::new(),
            tokens_bytes: PACER_MIN_BURST_BYTES,
            last_refill: now,
            had_backlog_since_twcc: false,
            gcc: GccController::new(now, max_bitrate_kbps),
            retx_cache: RetxCache::new(),
        }
    }

    fn has_queued_frame_for_display(&self, display_id: u16) -> bool {
        self.data_queue.iter().any(|s| s.display_id() == display_id)
    }

    fn preempt_unsent_proto_for_display(&mut self, display_id: u16) -> usize {
        let mut dropped_shards = 0usize;
        let mut kept = VecDeque::with_capacity(self.data_queue.len());
        while let Some(shard) = self.data_queue.pop_front() {
            let fid = shard.frame_id();
            let started = self
                .frame_remaining_shards
                .get(&fid)
                .is_some_and(|&(_, started)| started);
            let should_drop = shard.is_proto_pframe_for_display(display_id)
                || (shard.is_proto_keyframe_for_display(display_id) && !started);
            if should_drop {
                if let OutboundShard::Data { ref payload, .. } = shard {
                    self.queued_payload_bytes =
                        self.queued_payload_bytes.saturating_sub(payload.len());
                }
                if let Some((rem, _)) = self.frame_remaining_shards.get_mut(&fid) {
                    *rem = rem.saturating_sub(1);
                    if *rem == 0 {
                        self.frame_remaining_shards.remove(&fid);
                        self.queued_frames = self.queued_frames.saturating_sub(1);
                    }
                }
                dropped_shards += 1;
            } else {
                kept.push_back(shard);
            }
        }
        self.data_queue = kept;
        dropped_shards
    }

    fn rate_bytes_per_sec(&self) -> f64 {
        (self.gcc.pacing_rate_kbps() as f64) * 125.0
    }

    /// Scales single-tick burst ceiling cleanly with link speed:
    /// <= 3,600 B (3 packets) on <= 14 Mbps links to protect 48 KB shallow router queues,
    /// scaling up to 24,000 B (20 packets) at 100 Mbps so 1-2ms OS sleep jitter never caps LAN.
    fn current_burst_bytes(&self) -> f64 {
        (self.rate_bytes_per_sec() * 0.002).clamp(PACER_MIN_BURST_BYTES, PACER_MAX_BURST_BYTES)
    }

    fn current_max_burst_packets(&self) -> usize {
        ((self.current_burst_bytes() / 1200.0).ceil() as usize).clamp(2, 20)
    }

    fn refill(&mut self, now: Instant) {
        let elapsed = now.saturating_duration_since(self.last_refill);
        let burst = self.current_burst_bytes();
        if !elapsed.is_zero() {
            self.last_refill = now;
            let added = elapsed.as_secs_f64() * self.rate_bytes_per_sec();
            self.tokens_bytes = (self.tokens_bytes + added).min(burst);
        } else if self.tokens_bytes > burst {
            self.tokens_bytes = burst;
        }
    }

    fn has_pending(&self) -> bool {
        !self.retx_queue.is_empty() || !self.data_queue.is_empty()
    }

    fn take_backlog_since_twcc(&mut self) -> bool {
        self.has_pending() || std::mem::take(&mut self.had_backlog_since_twcc)
    }

    fn enqueue_frame(
        &mut self,
        display_id: u16,
        is_keyframe: bool,
        is_raw: bool,
        payload: Bytes,
        now: Instant,
    ) -> VideoSendOutcome {
        if payload.is_empty() || payload.len() > MAX_FRAME_ORIG_LEN {
            return VideoSendOutcome::Oversize;
        }
        let frag_cnt = (payload.len() + VRV1_MAX_SHARD_PAYLOAD - 1) / VRV1_MAX_SHARD_PAYLOAD;
        if frag_cnt == 0 || frag_cnt > MAX_FRAME_FRAG_CNT {
            return VideoSendOutcome::Oversize;
        }

        if !is_raw && is_keyframe {
            self.preempt_unsent_proto_for_display(display_id);
        }

        let (max_frames, max_bytes) = if is_raw {
            (MAX_TX_QUEUE_FRAMES, MAX_TX_QUEUE_BYTES)
        } else {
            (PROTO_MAX_TX_QUEUE_FRAMES, PROTO_MAX_TX_QUEUE_BYTES)
        };
        let allow_display_keyframe = !is_raw
            && is_keyframe
            && !self.has_queued_frame_for_display(display_id)
            && self.queued_payload_bytes.saturating_add(payload.len()) <= MAX_FRAME_ORIG_LEN;
        if !allow_display_keyframe
            && (self.queued_frames >= max_frames
                || self.queued_payload_bytes.saturating_add(payload.len()) > max_bytes)
        {
            self.had_backlog_since_twcc = true;
            return VideoSendOutcome::Congested;
        }

        let frame_id = self.next_frame_id;
        self.next_frame_id = self.next_frame_id.wrapping_add(1);
        if self.next_frame_id == 0 {
            self.next_frame_id = 1;
        }

        let display_seq = if is_raw {
            0
        } else {
            let slot = self.display_next_seq.entry(display_id).or_insert(0);
            let seq = *slot;
            *slot = slot.wrapping_add(1);
            seq
        };

        let mut flags = 0u8;
        if is_keyframe {
            flags |= FLAG_KEYFRAME;
        }
        if is_raw {
            flags |= FLAG_RAW_PAYLOAD;
        }

        let (fec_k, fec_p) = self.gcc.fec_mode().params().unwrap_or((0, 0));
        let mut shards = Vec::with_capacity(frag_cnt);
        for idx in 0..frag_cnt {
            let start = idx * VRV1_MAX_SHARD_PAYLOAD;
            let end = (start + VRV1_MAX_SHARD_PAYLOAD).min(payload.len());
            shards.push(payload.slice(start..end));
        }

        let orig_len = payload.len() as u32;
        let mut enqueued_shards = 0usize;

        if fec_k == 0 || fec_p == 0 {
            for (idx, shard) in shards.iter().enumerate() {
                self.data_queue.push_back(OutboundShard::Data {
                    frame_id,
                    display_id,
                    display_seq,
                    flags,
                    orig_len,
                    frag_cnt: frag_cnt as u16,
                    frag_idx: idx as u16,
                    fec_k: 0,
                    fec_p: 0,
                    payload: shard.clone(),
                    enqueued_at: now,
                });
                enqueued_shards += 1;
            }
        } else {
            let k_usize = fec_k as usize;
            let num_blocks = (frag_cnt + k_usize - 1) / k_usize;
            let mut b0 = 0usize;
            while b0 < num_blocks {
                let b1 = b0 + 1;
                let pair_start = b0 * k_usize;
                if b1 < num_blocks {
                    let pair_end = ((b1 + 1) * k_usize).min(frag_cnt);
                    // Send data shards in natural order (automatically alternates b0 / b1!).
                    for idx in pair_start..pair_end {
                        self.data_queue.push_back(OutboundShard::Data {
                            frame_id,
                            display_id,
                            display_seq,
                            flags,
                            orig_len,
                            frag_cnt: frag_cnt as u16,
                            frag_idx: idx as u16,
                            fec_k,
                            fec_p,
                            payload: shards[idx].clone(),
                            enqueued_at: now,
                        });
                        enqueued_shards += 1;
                    }
                    let mut b0_refs: Vec<&[u8]> = Vec::with_capacity(k_usize);
                    let mut b1_refs: Vec<&[u8]> = Vec::with_capacity(k_usize);
                    for (offset, shard) in shards[pair_start..pair_end].iter().enumerate() {
                        if offset % 2 == 0 {
                            b0_refs.push(shard.as_ref());
                        } else {
                            b1_refs.push(shard.as_ref());
                        }
                    }
                    let p0 = effective_block_p(fec_p, b0_refs.len());
                    let p1 = effective_block_p(fec_p, b1_refs.len());
                    let par0 = if p0 > 0 {
                        rs_encode_block(&b0_refs, p0 as usize)
                    } else {
                        Vec::new()
                    };
                    let par1 = if p1 > 0 {
                        rs_encode_block(&b1_refs, p1 as usize)
                    } else {
                        Vec::new()
                    };
                    let max_p = par0.len().max(par1.len());
                    // Interleave parity shards (b0.p0, b1.p0, b0.p1, b1.p1) to preserve depth-2 burst immunity.
                    for p_idx in 0..max_p {
                        if let Some(p_bytes) = par0.get(p_idx) {
                            self.data_queue.push_back(OutboundShard::Fec {
                                frame_id,
                                display_id,
                                display_seq,
                                flags,
                                orig_len,
                                frag_cnt: frag_cnt as u16,
                                block_id: b0 as u16,
                                fec_k,
                                fec_p: p0,
                                parity_idx: p_idx as u8,
                                payload: Bytes::copy_from_slice(p_bytes),
                                enqueued_at: now,
                            });
                            enqueued_shards += 1;
                        }
                        if let Some(p_bytes) = par1.get(p_idx) {
                            self.data_queue.push_back(OutboundShard::Fec {
                                frame_id,
                                display_id,
                                display_seq,
                                flags,
                                orig_len,
                                frag_cnt: frag_cnt as u16,
                                block_id: b1 as u16,
                                fec_k,
                                fec_p: p1,
                                parity_idx: p_idx as u8,
                                payload: Bytes::copy_from_slice(p_bytes),
                                enqueued_at: now,
                            });
                            enqueued_shards += 1;
                        }
                    }
                    b0 += 2;
                } else {
                    let mut b_refs: Vec<&[u8]> = Vec::with_capacity(frag_cnt - pair_start);
                    for idx in pair_start..frag_cnt {
                        self.data_queue.push_back(OutboundShard::Data {
                            frame_id,
                            display_id,
                            display_seq,
                            flags,
                            orig_len,
                            frag_cnt: frag_cnt as u16,
                            frag_idx: idx as u16,
                            fec_k,
                            fec_p,
                            payload: shards[idx].clone(),
                            enqueued_at: now,
                        });
                        enqueued_shards += 1;
                        b_refs.push(shards[idx].as_ref());
                    }
                    let bp = effective_block_p(fec_p, b_refs.len());
                    if bp > 0 {
                        for (p_idx, p_bytes) in rs_encode_block(&b_refs, bp as usize)
                            .into_iter()
                            .enumerate()
                        {
                            self.data_queue.push_back(OutboundShard::Fec {
                                frame_id,
                                display_id,
                                display_seq,
                                flags,
                                orig_len,
                                frag_cnt: frag_cnt as u16,
                                block_id: b0 as u16,
                                fec_k,
                                fec_p: bp,
                                parity_idx: p_idx as u8,
                                payload: Bytes::from(p_bytes),
                                enqueued_at: now,
                            });
                            enqueued_shards += 1;
                        }
                    }
                    b0 += 1;
                }
            }
        }

        self.queued_payload_bytes = self.queued_payload_bytes.saturating_add(payload.len());
        self.queued_frames = self.queued_frames.saturating_add(1);
        self.frame_remaining_shards
            .insert(frame_id, (enqueued_shards, false));
        if self.queued_frames > 1 {
            self.had_backlog_since_twcc = true;
        }
        VideoSendOutcome::Queued(payload.len())
    }

    fn on_nack(&mut self, entries: &[NackEntry], now: Instant) -> bool {
        let cooldown = Duration::from_millis((self.gcc.srtt_ms() * 0.75).max(25.0) as u64);
        let retxs = self.retx_cache.collect_retransmits(entries, now, cooldown);
        let added = !retxs.is_empty();
        for shard in retxs {
            if self.retx_queue.len() < 512 {
                self.retx_queue.push_back(shard);
            }
        }
        added
    }

    fn pop_ready_batch(&mut self, now: Instant) -> Vec<OutboundShard> {
        self.refill(now);
        let max_pkts = self.current_max_burst_packets();
        let burst = self.current_burst_bytes();
        let mut out = Vec::with_capacity(max_pkts);
        while out.len() < max_pkts {
            let next_is_retx = !self.retx_queue.is_empty();
            let front_len = if next_is_retx {
                self.retx_queue.front().map(|s| s.wire_estimate_len())
            } else {
                self.data_queue.front().map(|s| s.wire_estimate_len())
            };
            let Some(cost) = front_len else {
                break;
            };
            let cost_f = cost as f64;
            if self.tokens_bytes >= cost_f || (out.is_empty() && self.tokens_bytes >= burst - 1.0) {
                self.tokens_bytes = (self.tokens_bytes - cost_f).max(0.0);
                let shard = if next_is_retx {
                    self.retx_queue.pop_front()
                } else {
                    self.data_queue.pop_front()
                };
                if let Some(shard) = shard {
                    let fid = shard.frame_id();
                    if !next_is_retx {
                        if let OutboundShard::Data {
                            frame_id,
                            display_id,
                            display_seq,
                            flags,
                            orig_len,
                            frag_cnt,
                            frag_idx,
                            fec_k,
                            fec_p,
                            ref payload,
                            ..
                        } = shard
                        {
                            self.retx_cache.record_sent_shard(
                                frame_id,
                                display_id,
                                display_seq,
                                flags,
                                orig_len,
                                frag_cnt,
                                frag_idx,
                                fec_k,
                                fec_p,
                                payload.clone(),
                                now,
                            );
                            self.queued_payload_bytes = self
                                .queued_payload_bytes
                                .saturating_sub(payload.len());
                        } else {
                            self.retx_cache.touch_sent(fid, now);
                        }
                        if let Some((rem, started)) = self.frame_remaining_shards.get_mut(&fid) {
                            *started = true;
                            *rem = rem.saturating_sub(1);
                            if *rem == 0 {
                                self.frame_remaining_shards.remove(&fid);
                                self.queued_frames = self.queued_frames.saturating_sub(1);
                            }
                        }
                    } else {
                        self.retx_cache.touch_sent(fid, now);
                    }
                    out.push(shard);
                }
            } else {
                break;
            }
        }
        if self.has_pending() {
            self.had_backlog_since_twcc = true;
        }
        out
    }

    fn next_deadline(&self, now: Instant) -> Option<Instant> {
        let front_len = self
            .retx_queue
            .front()
            .or_else(|| self.data_queue.front())?
            .wire_estimate_len() as f64;
        let elapsed = now.saturating_duration_since(self.last_refill);
        let rate = self.rate_bytes_per_sec().max(1.0);
        let burst = self.current_burst_bytes();
        let projected = (self.tokens_bytes + elapsed.as_secs_f64() * rate).min(burst);
        let deficit = (front_len - projected).max(0.0);
        if deficit <= 0.0 {
            Some(now)
        } else {
            let wait = Duration::from_secs_f64(deficit / rate).max(PACER_MIN_WAIT);
            Some(now + wait)
        }
    }

    fn oldest_queued_ms(&self, now: Instant) -> u32 {
        let oldest = self
            .data_queue
            .front()
            .or_else(|| self.retx_queue.front())
            .map(|s| now.saturating_duration_since(s.enqueued_at()).as_millis() as u64)
            .unwrap_or(0);
        oldest.min(u32::MAX as u64) as u32
    }
}

/// Receiver-side TWCC window tracker (relative OWD via window-mean baseline + Trendline slope
/// + pre-FEC wire_seq loss + exact burst delivery bitrate).
struct TwccTracker {
    base_owd_offset: Option<u32>,
    min_mean_curr_bucket: Option<i32>,
    min_mean_prev_bucket: Option<i32>,
    min_bucket_started_at: Instant,
    window_started_at: Instant,
    window_first_rx_at: Option<Instant>,
    window_last_rx_at: Option<Instant>,
    window_first_pkt_bytes: usize,
    window_total_bytes: usize,
    owd_ring: VecDeque<i32>,
    owd_ring_sum: i64,
    window_pkts: u16,
    last_echo_tx_ts_us: u32,
    last_echo_rx_at: Option<Instant>,
    last_window_max_seq: Option<u64>,
    window_max_seq: u64,
    trend_samples: VecDeque<(f64, f64)>, // (time_sec, queue_delay_ms)
    epoch: Instant,
    interval_expected: u64,
    interval_received: u64,
    pending_fec_recovered: u16,
}

impl TwccTracker {
    fn new(now: Instant) -> Self {
        Self {
            base_owd_offset: None,
            min_mean_curr_bucket: None,
            min_mean_prev_bucket: None,
            min_bucket_started_at: now,
            window_started_at: now,
            window_first_rx_at: None,
            window_last_rx_at: None,
            window_first_pkt_bytes: 0,
            window_total_bytes: 0,
            owd_ring: VecDeque::with_capacity(TWCC_OWD_SLIDING_WINDOW),
            owd_ring_sum: 0,
            window_pkts: 0,
            last_echo_tx_ts_us: 0,
            last_echo_rx_at: None,
            last_window_max_seq: None,
            window_max_seq: 0,
            trend_samples: VecDeque::with_capacity(16),
            epoch: now,
            interval_expected: 0,
            interval_received: 0,
            pending_fec_recovered: 0,
        }
    }

    fn observe_packet(&mut self, wire_seq: u64, tx_ts_us: u32, pkt_len: usize, now: Instant) {
        if self
            .last_echo_rx_at
            .is_some_and(|prev| now.saturating_duration_since(prev) >= TWCC_IDLE_RESET_THRESHOLD)
        {
            self.owd_ring.clear();
            self.owd_ring_sum = 0;
            self.trend_samples.clear();
        }
        let rx_ts_us = now.saturating_duration_since(self.epoch).as_micros() as u32;
        let offset = *self
            .base_owd_offset
            .get_or_insert_with(|| rx_ts_us.wrapping_sub(tx_ts_us));
        let raw_owd_us = rx_ts_us.wrapping_sub(tx_ts_us).wrapping_sub(offset) as i32;

        if self.window_pkts == 0 {
            self.window_started_at = now;
            self.window_first_rx_at = Some(now);
            self.window_first_pkt_bytes = pkt_len;
        }
        self.window_last_rx_at = Some(now);
        self.window_total_bytes = self.window_total_bytes.saturating_add(pkt_len);
        if self.owd_ring.len() >= TWCC_OWD_SLIDING_WINDOW {
            if let Some(old) = self.owd_ring.pop_front() {
                self.owd_ring_sum -= old as i64;
            }
        }
        self.owd_ring.push_back(raw_owd_us);
        self.owd_ring_sum += raw_owd_us as i64;
        self.window_pkts = self.window_pkts.saturating_add(1);
        self.last_echo_tx_ts_us = tx_ts_us;
        self.last_echo_rx_at = Some(now);
        if wire_seq > self.window_max_seq {
            self.window_max_seq = wire_seq;
        }
    }

    fn record_fec_recovered(&mut self, count: u16) {
        self.pending_fec_recovered = self.pending_fec_recovered.saturating_add(count);
    }

    fn should_flush(&self, now: Instant) -> bool {
        if self.window_pkts == 0 {
            return false;
        }
        if self.window_pkts >= TWCC_PACKET_INTERVAL {
            return true;
        }
        let elapsed = now.saturating_duration_since(self.window_started_at);
        (self.window_pkts >= 4 && elapsed >= TWCC_TIME_INTERVAL) || elapsed >= TWCC_SPARSE_INTERVAL
    }

    fn compute_trend_slope(&self) -> f64 {
        let n = self.trend_samples.len();
        if n < 3 {
            return 0.0;
        }
        let nf = n as f64;
        let sum_x: f64 = self.trend_samples.iter().map(|(x, _)| *x).sum();
        let sum_y: f64 = self.trend_samples.iter().map(|(_, y)| *y).sum();
        let mean_x = sum_x / nf;
        let mean_y = sum_y / nf;
        let mut num = 0.0;
        let mut den = 0.0;
        for &(x, y) in &self.trend_samples {
            let dx = x - mean_x;
            num += dx * (y - mean_y);
            den += dx * dx;
        }
        if den <= 1e-6 {
            0.0
        } else {
            (num / den).clamp(-10_000.0, 10_000.0)
        }
    }

    fn flush(&mut self, now: Instant) -> Option<TwccFeedback> {
        if self.window_pkts == 0 {
            return None;
        }
        let bucket_elapsed = now.saturating_duration_since(self.min_bucket_started_at);
        if bucket_elapsed >= TWCC_MIN_BUCKET_DURATION * 2 {
            self.min_mean_prev_bucket = None;
            self.min_mean_curr_bucket = None;
            self.min_bucket_started_at = now;
        } else if bucket_elapsed >= TWCC_MIN_BUCKET_DURATION {
            self.min_mean_prev_bucket = self.min_mean_curr_bucket;
            self.min_mean_curr_bucket = None;
            self.min_bucket_started_at = now;
        }

        let ring_len = self.owd_ring.len().max(1) as i64;
        let mean_owd_us = (self.owd_ring_sum / ring_len) as i32;
        if self.owd_ring.len() >= TWCC_OWD_SLIDING_WINDOW || self.min_mean_curr_bucket.is_none() {
            self.min_mean_curr_bucket = Some(match self.min_mean_curr_bucket {
                Some(prev) => prev.min(mean_owd_us),
                None => mean_owd_us,
            });
        }
        let baseline_min = match (self.min_mean_curr_bucket, self.min_mean_prev_bucket) {
            (Some(a), Some(b)) => a.min(b),
            (Some(a), None) | (None, Some(a)) => a,
            (None, None) => mean_owd_us,
        };
        let queue_delay_us = mean_owd_us.saturating_sub(baseline_min).max(0) as u32;

        let t_sec = now.saturating_duration_since(self.epoch).as_secs_f64();
        let q_ms = queue_delay_us as f64 / 1000.0;
        if self.trend_samples.len() >= 10 {
            self.trend_samples.pop_front();
        }
        self.trend_samples.push_back((t_sec, q_ms));
        let trend_slope = self.compute_trend_slope();
        let trend_slope_q16 = (trend_slope * 65_536.0).clamp(i32::MIN as f64, i32::MAX as f64) as i32;

        let expected = match self.last_window_max_seq {
            Some(prev_max) if self.window_max_seq > prev_max => {
                (self.window_max_seq - prev_max).max(self.window_pkts as u64)
            }
            _ => self.window_pkts as u64,
        };
        self.last_window_max_seq = Some(self.window_max_seq);
        let received = self.window_pkts as u64;
        let lost = expected.saturating_sub(received);
        let raw_loss_bps = if expected > 0 {
            ((lost.saturating_mul(10_000)) / expected).min(10_000) as u16
        } else {
            0
        };
        self.interval_expected = self.interval_expected.saturating_add(expected);
        self.interval_received = self.interval_received.saturating_add(received);

        let recv_bitrate_kbps = match (self.window_first_rx_at, self.window_last_rx_at) {
            (Some(first), Some(last)) => {
                let span_us = last.saturating_duration_since(first).as_micros() as u64;
                if self.window_pkts >= 6 && span_us >= 3_000 {
                    let bytes = self
                        .window_total_bytes
                        .saturating_sub(self.window_first_pkt_bytes)
                        as u64;
                    ((bytes.saturating_mul(8_000)) / span_us).min(u32::MAX as u64) as u32
                } else {
                    let elapsed_us = now
                        .saturating_duration_since(self.window_started_at)
                        .as_micros()
                        .max(1_000) as u64;
                    (((self.window_total_bytes as u64).saturating_mul(8_000)) / elapsed_us)
                        .min(u32::MAX as u64) as u32
                }
            }
            _ => 0,
        };

        let echo_hold_us = self
            .last_echo_rx_at
            .map(|t| now.saturating_duration_since(t).as_micros().min(u32::MAX as u128) as u32)
            .unwrap_or(0);

        let fb = TwccFeedback {
            echo_tx_ts_us: self.last_echo_tx_ts_us,
            echo_hold_us,
            queue_delay_us,
            trend_slope_q16,
            raw_loss_bps,
            recv_bitrate_kbps,
            rx_pkts_in_window: self.window_pkts,
            fec_recovered_delta: self.pending_fec_recovered,
        };

        self.window_pkts = 0;
        self.window_total_bytes = 0;
        self.window_first_pkt_bytes = 0;
        self.window_first_rx_at = None;
        self.window_last_rx_at = None;
        self.pending_fec_recovered = 0;
        Some(fb)
    }

    fn take_interval_raw_loss_pct(&mut self) -> Option<f32> {
        let exp = std::mem::take(&mut self.interval_expected);
        let rec = std::mem::take(&mut self.interval_received);
        if exp < 5 {
            return None;
        }
        let lost = exp.saturating_sub(rec);
        Some(((lost as f32 * 100.0) / (exp as f32)).clamp(0.0, 100.0))
    }
}

struct RxBlockParity {
    parities: Vec<(usize, Vec<u8>)>,
    buffered_bytes: usize,
}

impl RxBlockParity {
    fn new() -> Self {
        Self {
            parities: Vec::with_capacity(MAX_FEC_PARITY_SHARDS),
            buffered_bytes: 0,
        }
    }
}

struct RxFrameState {
    frame_id: u32,
    display_id: u16,
    display_seq: u16,
    is_keyframe: bool,
    is_raw_payload: bool,
    orig_len: usize,
    frag_cnt: usize,
    fec_k: u8,
    shards: Vec<Option<Vec<u8>>>,
    received_count: usize,
    nack_sent_count: Vec<u8>,
    last_nack_at: Vec<Option<Instant>>,
    blocks: HashMap<usize, RxBlockParity>,
    highest_frag_seen: usize,
    first_rx_at: Instant,
    last_rx_at: Instant,
    buffered_bytes: usize,
}

impl RxFrameState {
    #[allow(clippy::too_many_arguments)]
    fn new(
        frame_id: u32,
        display_id: u16,
        display_seq: u16,
        flags: u8,
        orig_len: usize,
        frag_cnt: usize,
        fec_k: u8,
        now: Instant,
    ) -> Self {
        Self {
            frame_id,
            display_id,
            display_seq,
            is_keyframe: (flags & FLAG_KEYFRAME) != 0,
            is_raw_payload: (flags & FLAG_RAW_PAYLOAD) != 0,
            orig_len,
            frag_cnt,
            fec_k,
            shards: vec![None; frag_cnt],
            received_count: 0,
            nack_sent_count: vec![0; frag_cnt],
            last_nack_at: vec![None; frag_cnt],
            blocks: HashMap::new(),
            highest_frag_seen: 0,
            first_rx_at: now,
            last_rx_at: now,
            buffered_bytes: 0,
        }
    }

    fn try_recover_block(&mut self, block_id: usize) -> (usize, usize) {
        if self.fec_k == 0 {
            return (0, 0);
        }
        let k_usize = self.fec_k as usize;
        let Some(block_parity) = self.blocks.get(&block_id) else {
            return (0, 0);
        };
        if block_parity.parities.is_empty() {
            return (0, 0);
        }

        // Determine actual_k for this block.
        let mut actual_k = 0usize;
        while block_local_to_frag(block_id, actual_k, self.frag_cnt, k_usize).is_some() {
            actual_k += 1;
            if actual_k >= MAX_FEC_DATA_SHARDS {
                break;
            }
        }
        if actual_k == 0 {
            return (0, 0);
        }

        let mut received_data: Vec<Option<&[u8]>> = Vec::with_capacity(actual_k);
        let mut missing = 0usize;
        for local_idx in 0..actual_k {
            let Some(fidx) = block_local_to_frag(block_id, local_idx, self.frag_cnt, k_usize) else {
                return (0, 0);
            };
            if let Some(ref bytes) = self.shards[fidx] {
                received_data.push(Some(bytes.as_slice()));
            } else {
                received_data.push(None);
                missing += 1;
            }
        }
        if missing == 0 || missing > block_parity.parities.len() {
            return (0, 0);
        }

        let parity_refs: Vec<(usize, &[u8])> = block_parity
            .parities
            .iter()
            .map(|(p_idx, v)| (*p_idx, v.as_slice()))
            .collect();
        let Some(recovered) =
            rs_recover_block(actual_k, &received_data, &parity_refs, VRV1_MAX_SHARD_PAYLOAD)
        else {
            return (0, 0);
        };

        let mut added_bytes = 0usize;
        let mut recovered_cnt = 0usize;
        for (local_idx, data) in recovered {
            if let Some(fidx) = block_local_to_frag(block_id, local_idx, self.frag_cnt, k_usize) {
                if self.shards[fidx].is_none() {
                    added_bytes = added_bytes.saturating_add(data.len());
                    self.buffered_bytes = self.buffered_bytes.saturating_add(data.len());
                    self.shards[fidx] = Some(data);
                    self.received_count += 1;
                    recovered_cnt += 1;
                }
            }
        }
        (recovered_cnt, added_bytes)
    }

    fn assemble(&self) -> Option<Bytes> {
        if self.received_count != self.frag_cnt {
            return None;
        }
        let mut out = Vec::with_capacity(self.orig_len);
        for slot in &self.shards {
            let bytes = slot.as_ref()?;
            out.extend_from_slice(bytes);
        }
        if out.len() != self.orig_len {
            return None;
        }
        Some(Bytes::from(out))
    }
}

#[derive(Default)]
struct DisplayGopState {
    awaiting_keyframe: bool,
    idle_pli_retries: u32,
    last_pli_at: Option<Instant>,
    last_delivered_seq: Option<u64>,
    ready_frames: BTreeMap<u64, (u32, Bytes)>,
    ready_bytes: usize,
    gap_since: Option<Instant>,
}

struct DeliveredFrame {
    display_id: u16,
    item: VideoChannelInbound,
}

struct RxActions {
    delivered: Vec<DeliveredFrame>,
    nacks: Vec<NackEntry>,
    twcc: Option<TwccFeedback>,
    plis: Vec<(u16, u32)>,
}

impl RxActions {
    fn empty() -> Self {
        Self {
            delivered: Vec::new(),
            nacks: Vec::new(),
            twcc: None,
            plis: Vec::new(),
        }
    }
}

/// Computes a bounded hard-cap lifetime for an in-flight frame so large keyframes actively
/// streaming over a `GCC_MIN_BITRATE_KBPS` (1 Mbps) link are never killed mid-flight while
/// stalled frames still expire fast via `idle_age >= timeout`.
fn frame_hard_cap(orig_len: usize, total_data: u16, srtt_ms: f64) -> Duration {
    let bytes = orig_len.max((total_data as usize).saturating_mul(VRV1_MAX_SHARD_PAYLOAD));
    let expected_tx_ms = ((bytes as u64).saturating_mul(8) / (GCC_MIN_BITRATE_KBPS as u64))
        .saturating_add((srtt_ms.max(1.0) * 2.0) as u64);
    Duration::from_millis(expected_tx_ms.saturating_mul(2).clamp(1_200, 4_000))
}

struct RxEngine {
    frames: BTreeMap<u32, RxFrameState>,
    buffered_bytes: usize,
    highest_frame_id: u32,
    completed_ids: VecDeque<u32>,
    gop_by_display: HashMap<u16, DisplayGopState>,
    twcc: TwccTracker,
    srtt_ms_estimate: f64,
    last_rx_fec_mode: FecMode,
    fec_recovered_total: u64,
    interval_frames_completed: u64,
    interval_frames_expired: u64,
}

impl RxEngine {
    fn new(now: Instant) -> Self {
        Self {
            frames: BTreeMap::new(),
            buffered_bytes: 0,
            highest_frame_id: 0,
            completed_ids: VecDeque::with_capacity(MAX_COMPLETED_TRACKED),
            gop_by_display: HashMap::new(),
            twcc: TwccTracker::new(now),
            srtt_ms_estimate: 50.0,
            last_rx_fec_mode: FecMode::Bypass,
            fec_recovered_total: 0,
            interval_frames_completed: 0,
            interval_frames_expired: 0,
        }
    }

    fn is_frame_finished(&self, frame_id: u32) -> bool {
        self.completed_ids.contains(&frame_id)
    }

    fn mark_frame_finished(&mut self, frame_id: u32) {
        if self.completed_ids.len() >= MAX_COMPLETED_TRACKED {
            self.completed_ids.pop_front();
        }
        self.completed_ids.push_back(frame_id);
    }

    fn reassembly_timeout(&self) -> Duration {
        let ms = (3.0 * self.srtt_ms_estimate + 120.0).clamp(220.0, 650.0) as u64;
        Duration::from_millis(ms)
    }

    fn gap_timeout(&self) -> Duration {
        let ms = (2.0 * self.srtt_ms_estimate + 80.0).clamp(180.0, 500.0) as u64;
        Duration::from_millis(ms)
    }

    fn pli_throttle(&self) -> Duration {
        let ms = (1.5 * self.srtt_ms_estimate).max(150.0) as u64;
        Duration::from_millis(ms)
    }

    fn nack_retry_interval(&self) -> Duration {
        let ms = (self.srtt_ms_estimate + 35.0).clamp(35.0, 300.0) as u64;
        Duration::from_millis(ms)
    }

    fn maybe_emit_pli(
        &mut self,
        display_id: u16,
        dropped_frame_id: u32,
        now: Instant,
        plis: &mut Vec<(u16, u32)>,
    ) {
        let throttle = self.pli_throttle();
        let st = self.gop_by_display.entry(display_id).or_default();
        if !st.awaiting_keyframe {
            st.awaiting_keyframe = true;
            st.idle_pli_retries = 0;
        }
        let can_send = st
            .last_pli_at
            .map_or(true, |prev| now.saturating_duration_since(prev) >= throttle);
        if can_send {
            st.last_pli_at = Some(now);
            plis.push((display_id, dropped_frame_id));
        }
    }

    fn clear_display_ready_frames(&mut self, display_id: u16) {
        if let Some(st) = self.gop_by_display.get_mut(&display_id) {
            self.buffered_bytes = self.buffered_bytes.saturating_sub(st.ready_bytes);
            st.ready_frames.clear();
            st.ready_bytes = 0;
            st.gap_since = None;
        }
    }

    fn active_keyframe_seq(&self, display_id: u16) -> Option<u16> {
        let base_seq = self
            .gop_by_display
            .get(&display_id)
            .and_then(|st| st.last_delivered_seq)
            .map(|b| b as u16);
        let mut best: Option<u16> = None;
        for f in self.frames.values() {
            if !f.is_raw_payload && f.is_keyframe && f.display_id == display_id {
                if base_seq.is_some_and(|b| display_seq_cmp(f.display_seq, b) <= 0) {
                    continue;
                }
                best = Some(match best {
                    Some(cur) if display_seq_cmp(f.display_seq, cur) > 0 => f.display_seq,
                    Some(cur) => cur,
                    None => f.display_seq,
                });
            }
        }
        best
    }

    fn admit_proto_shard(
        &mut self,
        frame_id: u32,
        display_id: u16,
        display_seq: u16,
        flags: u8,
        now: Instant,
        plis: &mut Vec<(u16, u32)>,
    ) -> bool {
        if (flags & FLAG_RAW_PAYLOAD) != 0 {
            return true;
        }
        let is_keyframe = (flags & FLAG_KEYFRAME) != 0;
        let (awaiting, last_seq) = self
            .gop_by_display
            .get(&display_id)
            .map_or((false, None), |st| (st.awaiting_keyframe, st.last_delivered_seq));

        if is_keyframe {
            if let Some(st) = self.gop_by_display.get_mut(&display_id) {
                st.idle_pli_retries = 0;
            }
            if last_seq.is_none() && !self.frames.contains_key(&frame_id) {
                if let Some(prev_k) = self.active_keyframe_seq(display_id) {
                    if display_seq_cmp(display_seq, prev_k) > 0 {
                        self.clear_display_ready_frames(display_id);
                    }
                }
            }
            return true;
        }

        if awaiting || last_seq.is_none() {
            let allow_new_gop = self
                .active_keyframe_seq(display_id)
                .is_some_and(|k_seq| display_seq_cmp(display_seq, k_seq) > 0);
            if !allow_new_gop {
                self.maybe_emit_pli(display_id, frame_id, now, plis);
                return false;
            }
        }
        true
    }

    fn purge_incomplete_proto_frames_for_display(
        &mut self,
        display_id: u16,
        up_to_display_seq: u16,
        include_newer_pframes: bool,
    ) {
        let remove_ids: Vec<u32> = self
            .frames
            .iter()
            .filter_map(|(&fid, f)| {
                if f.is_raw_payload || f.display_id != display_id {
                    return None;
                }
                let older_or_eq = display_seq_cmp(f.display_seq, up_to_display_seq) <= 0;
                if older_or_eq || (include_newer_pframes && !f.is_keyframe) {
                    Some(fid)
                } else {
                    None
                }
            })
            .collect();
        for fid in remove_ids {
            if let Some(removed) = self.frames.remove(&fid) {
                self.buffered_bytes = self.buffered_bytes.saturating_sub(removed.buffered_bytes);
                self.mark_frame_finished(fid);
            }
        }
    }

    fn drop_frame(&mut self, frame_id: u32, now: Instant, plis: &mut Vec<(u16, u32)>) {
        if let Some(frame) = self.frames.remove(&frame_id) {
            self.buffered_bytes = self.buffered_bytes.saturating_sub(frame.buffered_bytes);
            self.mark_frame_finished(frame_id);
            self.interval_frames_expired = self.interval_frames_expired.saturating_add(1);
            if !frame.is_raw_payload {
                let is_stale = self
                    .gop_by_display
                    .get(&frame.display_id)
                    .and_then(|st| st.last_delivered_seq)
                    .is_some_and(|base| display_seq_cmp(frame.display_seq, base as u16) <= 0);
                if !is_stale {
                    self.clear_display_ready_frames(frame.display_id);
                    self.purge_incomplete_proto_frames_for_display(
                        frame.display_id,
                        frame.display_seq,
                        true,
                    );
                    self.maybe_emit_pli(frame.display_id, frame.frame_id, now, plis);
                }
            }
        }
    }

    fn enforce_rx_bounds(&mut self, now: Instant, plis: &mut Vec<(u16, u32)>) {
        while self.frames.len() >= MAX_ACTIVE_RX_FRAMES || self.buffered_bytes > MAX_RX_BUFFER_BYTES
        {
            if let Some(&oldest_id) = self.frames.keys().next() {
                self.drop_frame(oldest_id, now, plis);
            } else if self.buffered_bytes > MAX_RX_BUFFER_BYTES {
                let victim = self
                    .gop_by_display
                    .iter()
                    .filter(|(_, st)| st.ready_bytes > 0)
                    .max_by_key(|(_, st)| st.ready_bytes)
                    .map(|(&did, st)| {
                        let fid = st
                            .ready_frames
                            .values()
                            .next()
                            .map_or(0, |(fid, _)| *fid);
                        (did, fid)
                    });
                let Some((did, fid)) = victim else {
                    break;
                };
                self.clear_display_ready_frames(did);
                self.maybe_emit_pli(did, fid, now, plis);
            } else {
                break;
            }
        }
    }

    fn drain_contiguous_ready(
        &mut self,
        display_id: u16,
        now: Instant,
        delivered: &mut Vec<DeliveredFrame>,
    ) {
        let Some(st) = self.gop_by_display.get_mut(&display_id) else {
            return;
        };
        let Some(mut cur) = st.last_delivered_seq else {
            return;
        };
        while let Some((&next_seq, _)) = st.ready_frames.first_key_value() {
            if next_seq != cur.wrapping_add(1) {
                break;
            }
            if let Some((_, payload)) = st.ready_frames.remove(&next_seq) {
                let len = payload.len();
                st.ready_bytes = st.ready_bytes.saturating_sub(len);
                self.buffered_bytes = self.buffered_bytes.saturating_sub(len);
                cur = next_seq;
                st.last_delivered_seq = Some(cur);
                delivered.push(DeliveredFrame {
                    display_id,
                    item: VideoChannelInbound::Proto(payload),
                });
            }
        }
        st.gap_since = if st.ready_frames.is_empty() {
            None
        } else {
            Some(now)
        };
    }

    fn finalize_if_complete(&mut self, frame_id: u32, now: Instant, actions: &mut RxActions) {
        let is_complete = self
            .frames
            .get(&frame_id)
            .is_some_and(|f| f.received_count == f.frag_cnt);
        if !is_complete {
            return;
        }
        let Some(frame) = self.frames.remove(&frame_id) else {
            return;
        };
        self.buffered_bytes = self.buffered_bytes.saturating_sub(frame.buffered_bytes);
        self.mark_frame_finished(frame_id);
        let Some(payload) = frame.assemble() else {
            self.interval_frames_expired = self.interval_frames_expired.saturating_add(1);
            if !frame.is_raw_payload {
                self.clear_display_ready_frames(frame.display_id);
                self.maybe_emit_pli(frame.display_id, frame.frame_id, now, &mut actions.plis);
            }
            return;
        };
        self.interval_frames_completed = self.interval_frames_completed.saturating_add(1);

        if frame.is_raw_payload {
            actions.delivered.push(DeliveredFrame {
                display_id: frame.display_id,
                item: VideoChannelInbound::Raw {
                    display_id: frame.display_id,
                    is_keyframe: frame.is_keyframe,
                    payload,
                },
            });
            return;
        }

        // Per-display GOP continuity & strict P-frame decode-order gate for protobuf VideoFrames.
        let did = frame.display_id;
        if frame.is_keyframe {
            let (new_unwrapped, was_cold_start) = {
                let st = self.gop_by_display.entry(did).or_default();
                if let Some(base) = st.last_delivered_seq {
                    let delta = display_seq_cmp(frame.display_seq, base as u16);
                    if delta <= 0 {
                        return;
                    }
                    (base + (delta as u64), false)
                } else {
                    (frame.display_seq as u64, true)
                }
            };

            {
                let st = self.gop_by_display.entry(did).or_default();
                st.awaiting_keyframe = false;
                st.idle_pli_retries = 0;
                let min_valid = new_unwrapped.saturating_add(1);
                let max_valid = new_unwrapped.saturating_add(MAX_DISPLAY_READY_FRAMES as u64);
                let stale_keys: Vec<u64> = st
                    .ready_frames
                    .keys()
                    .copied()
                    .filter(|&k| {
                        if was_cold_start {
                            k < min_valid || k > max_valid
                        } else {
                            k <= new_unwrapped
                        }
                    })
                    .collect();
                for k in stale_keys {
                    if let Some((_, dropped_payload)) = st.ready_frames.remove(&k) {
                        let len = dropped_payload.len();
                        st.ready_bytes = st.ready_bytes.saturating_sub(len);
                        self.buffered_bytes = self.buffered_bytes.saturating_sub(len);
                    }
                }
                st.last_delivered_seq = Some(new_unwrapped);
            }

            self.purge_incomplete_proto_frames_for_display(did, frame.display_seq, false);
            actions.delivered.push(DeliveredFrame {
                display_id: did,
                item: VideoChannelInbound::Proto(payload),
            });
            self.drain_contiguous_ready(did, now, &mut actions.delivered);
            return;
        }

        // P-frame path
        let (awaiting, last_seq) = self
            .gop_by_display
            .get(&did)
            .map_or((false, None), |st| (st.awaiting_keyframe, st.last_delivered_seq));
        if awaiting || last_seq.is_none() {
            if let Some(k_seq) = self.active_keyframe_seq(did) {
                let delta_k = display_seq_cmp(frame.display_seq, k_seq);
                if delta_k > 0 {
                    let k_unwrapped = match last_seq {
                        Some(base) => {
                            let dk = display_seq_cmp(k_seq, base as u16);
                            if dk <= 0 {
                                self.maybe_emit_pli(did, frame.frame_id, now, &mut actions.plis);
                                return;
                            }
                            base + (dk as u64)
                        }
                        None => k_seq as u64,
                    };
                    let unwrapped = k_unwrapped + (delta_k as u64);
                    let can_stash = {
                        let st = self.gop_by_display.entry(did).or_default();
                        !st.ready_frames.contains_key(&unwrapped)
                            && st.ready_frames.len() < MAX_DISPLAY_READY_FRAMES
                            && self.buffered_bytes.saturating_add(payload.len())
                                <= MAX_RX_BUFFER_BYTES
                    };
                    if can_stash {
                        let added = payload.len();
                        let st = self.gop_by_display.entry(did).or_default();
                        st.ready_frames.insert(unwrapped, (frame.frame_id, payload));
                        st.ready_bytes = st.ready_bytes.saturating_add(added);
                        self.buffered_bytes = self.buffered_bytes.saturating_add(added);
                    }
                    return;
                }
            }
            self.maybe_emit_pli(did, frame.frame_id, now, &mut actions.plis);
            return;
        }
        let Some(base) = last_seq else {
            return;
        };

        let delta = display_seq_cmp(frame.display_seq, base as u16);
        if delta <= 0 {
            return;
        }
        if delta == 1 {
            let next_unwrapped = base + 1;
            if let Some(st) = self.gop_by_display.get_mut(&did) {
                st.last_delivered_seq = Some(next_unwrapped);
            }
            actions.delivered.push(DeliveredFrame {
                display_id: did,
                item: VideoChannelInbound::Proto(payload),
            });
            self.drain_contiguous_ready(did, now, &mut actions.delivered);
            return;
        }

        // Out-of-order P-frame waiting behind a missing display_seq.
        let unwrapped = base + (delta as u64);
        let overflow = {
            let st = self.gop_by_display.entry(did).or_default();
            if st.ready_frames.contains_key(&unwrapped) {
                return;
            }
            st.ready_frames.len() >= MAX_DISPLAY_READY_FRAMES
                || self.buffered_bytes.saturating_add(payload.len()) > MAX_RX_BUFFER_BYTES
        };
        if overflow {
            self.clear_display_ready_frames(did);
            self.purge_incomplete_proto_frames_for_display(did, frame.display_seq, true);
            self.interval_frames_expired = self.interval_frames_expired.saturating_add(1);
            self.maybe_emit_pli(did, frame.frame_id, now, &mut actions.plis);
            return;
        }
        let added = payload.len();
        let st = self.gop_by_display.entry(did).or_default();
        st.ready_frames.insert(unwrapped, (frame.frame_id, payload));
        st.ready_bytes = st.ready_bytes.saturating_add(added);
        self.buffered_bytes = self.buffered_bytes.saturating_add(added);
        st.gap_since.get_or_insert(now);
    }

    fn on_data_or_fec(&mut self, wire_seq: u64, kind: u8, pt: &[u8], wire_len: usize, now: Instant) -> RxActions {
        let mut actions = RxActions::empty();
        if kind == VRV1_KIND_DATA {
            if pt.len() < VRV1_DATA_INNER_HDR_LEN + 1 {
                return actions;
            }
            let tx_ts_us = u32::from_be_bytes([pt[1], pt[2], pt[3], pt[4]]);
            let frame_id = u32::from_be_bytes([pt[5], pt[6], pt[7], pt[8]]);
            let display_id = u16::from_be_bytes([pt[9], pt[10]]);
            let flags = pt[11];
            let orig_len = u32::from_be_bytes([pt[12], pt[13], pt[14], pt[15]]) as usize;
            let frag_cnt = u16::from_be_bytes([pt[16], pt[17]]) as usize;
            let frag_idx = u16::from_be_bytes([pt[18], pt[19]]) as usize;
            let fec_k = pt[20];
            let fec_p = pt[21];
            let sender_srtt_ms = u16::from_be_bytes([pt[22], pt[23]]);
            let display_seq = u16::from_be_bytes([pt[24], pt[25]]);
            let payload = &pt[VRV1_DATA_INNER_HDR_LEN..];

            if frame_id == 0
                || orig_len == 0
                || orig_len > MAX_FRAME_ORIG_LEN
                || frag_cnt == 0
                || frag_cnt > MAX_FRAME_FRAG_CNT
                || frag_idx >= frag_cnt
                || payload.is_empty()
                || payload.len() > VRV1_MAX_SHARD_PAYLOAD
                || fec_k as usize > MAX_FEC_DATA_SHARDS
                || fec_p as usize > MAX_FEC_PARITY_SHARDS
            {
                return actions;
            }

            if sender_srtt_ms > 0 {
                self.srtt_ms_estimate = sender_srtt_ms as f64;
            }
            self.twcc.observe_packet(wire_seq, tx_ts_us, wire_len, now);
            self.last_rx_fec_mode = FecMode::from_kp(fec_k, fec_p);

            if !self.is_frame_finished(frame_id)
                && self.admit_proto_shard(
                    frame_id,
                    display_id,
                    display_seq,
                    flags,
                    now,
                    &mut actions.plis,
                )
            {
                if frame_id > self.highest_frame_id {
                    self.highest_frame_id = frame_id;
                }
                if !self.frames.contains_key(&frame_id) {
                    self.enforce_rx_bounds(now, &mut actions.plis);
                    self.frames.insert(
                        frame_id,
                        RxFrameState::new(
                            frame_id,
                            display_id,
                            display_seq,
                            flags,
                            orig_len,
                            frag_cnt,
                            fec_k,
                            now,
                        ),
                    );
                }
                if let Some(frame) = self.frames.get_mut(&frame_id) {
                    if frame.frag_cnt == frag_cnt
                        && frame.orig_len == orig_len
                        && frame.display_seq == display_seq
                    {
                        frame.last_rx_at = now;
                        if frag_idx > frame.highest_frag_seen {
                            frame.highest_frag_seen = frag_idx;
                        }
                        if frame.shards[frag_idx].is_none() {
                            let bytes = payload.to_vec();
                            let added = bytes.len();
                            frame.shards[frag_idx] = Some(bytes);
                            frame.received_count += 1;
                            frame.buffered_bytes = frame.buffered_bytes.saturating_add(added);
                            self.buffered_bytes = self.buffered_bytes.saturating_add(added);

                            if fec_k > 0 {
                                if let Some((block_id, _, _)) =
                                    frag_to_block(frag_idx, frag_cnt, fec_k as usize)
                                {
                                    let (rec_cnt, rec_bytes) = frame.try_recover_block(block_id);
                                    if rec_cnt > 0 {
                                        self.buffered_bytes =
                                            self.buffered_bytes.saturating_add(rec_bytes);
                                        self.fec_recovered_total =
                                            self.fec_recovered_total.saturating_add(rec_cnt as u64);
                                        self.twcc
                                            .record_fec_recovered(rec_cnt.min(u16::MAX as usize) as u16);
                                    }
                                }
                            }
                        }
                    }
                }
                self.finalize_if_complete(frame_id, now, &mut actions);
            }
        } else if kind == VRV1_KIND_FEC {
            if pt.len() < VRV1_FEC_INNER_HDR_LEN + 3 {
                return actions;
            }
            let tx_ts_us = u32::from_be_bytes([pt[1], pt[2], pt[3], pt[4]]);
            let frame_id = u32::from_be_bytes([pt[5], pt[6], pt[7], pt[8]]);
            let display_id = u16::from_be_bytes([pt[9], pt[10]]);
            let flags = pt[11];
            let orig_len = u32::from_be_bytes([pt[12], pt[13], pt[14], pt[15]]) as usize;
            let frag_cnt = u16::from_be_bytes([pt[16], pt[17]]) as usize;
            let block_id = u16::from_be_bytes([pt[18], pt[19]]) as usize;
            let fec_k = pt[20];
            let fec_p = pt[21];
            let parity_idx = pt[22] as usize;
            let display_seq = u16::from_be_bytes([pt[23], pt[24]]);
            let payload = &pt[VRV1_FEC_INNER_HDR_LEN..];

            if frame_id == 0
                || orig_len == 0
                || orig_len > MAX_FRAME_ORIG_LEN
                || frag_cnt == 0
                || frag_cnt > MAX_FRAME_FRAG_CNT
                || fec_k == 0
                || fec_k as usize > MAX_FEC_DATA_SHARDS
                || fec_p == 0
                || fec_p as usize > MAX_FEC_PARITY_SHARDS
                || parity_idx >= fec_p as usize
                || payload.len() > 2 + VRV1_MAX_SHARD_PAYLOAD
            {
                return actions;
            }
            let num_blocks = (frag_cnt + fec_k as usize - 1) / (fec_k as usize);
            if block_id >= num_blocks {
                return actions;
            }

            self.twcc.observe_packet(wire_seq, tx_ts_us, wire_len, now);
            if self.last_rx_fec_mode == FecMode::Bypass {
                self.last_rx_fec_mode = FecMode::from_kp(fec_k, fec_p);
            }

            if !self.is_frame_finished(frame_id)
                && self.admit_proto_shard(
                    frame_id,
                    display_id,
                    display_seq,
                    flags,
                    now,
                    &mut actions.plis,
                )
            {
                if frame_id > self.highest_frame_id {
                    self.highest_frame_id = frame_id;
                }
                if !self.frames.contains_key(&frame_id) {
                    self.enforce_rx_bounds(now, &mut actions.plis);
                    self.frames.insert(
                        frame_id,
                        RxFrameState::new(
                            frame_id,
                            display_id,
                            display_seq,
                            flags,
                            orig_len,
                            frag_cnt,
                            fec_k,
                            now,
                        ),
                    );
                }
                if let Some(frame) = self.frames.get_mut(&frame_id) {
                    if frame.frag_cnt == frag_cnt
                        && frame.orig_len == orig_len
                        && frame.display_seq == display_seq
                    {
                        frame.last_rx_at = now;
                        let bp = frame
                            .blocks
                            .entry(block_id)
                            .or_insert_with(RxBlockParity::new);
                        if !bp.parities.iter().any(|(idx, _)| *idx == parity_idx) {
                            let bytes = payload.to_vec();
                            let added = bytes.len();
                            bp.buffered_bytes = bp.buffered_bytes.saturating_add(added);
                            bp.parities.push((parity_idx, bytes));
                            frame.buffered_bytes = frame.buffered_bytes.saturating_add(added);
                            self.buffered_bytes = self.buffered_bytes.saturating_add(added);

                            let (rec_cnt, rec_bytes) = frame.try_recover_block(block_id);
                            if rec_cnt > 0 {
                                self.buffered_bytes =
                                    self.buffered_bytes.saturating_add(rec_bytes);
                                self.fec_recovered_total =
                                    self.fec_recovered_total.saturating_add(rec_cnt as u64);
                                self.twcc
                                    .record_fec_recovered(rec_cnt.min(u16::MAX as usize) as u16);
                            }
                        }
                    }
                }
                self.finalize_if_complete(frame_id, now, &mut actions);
            }
        }

        if self.twcc.should_flush(now) {
            actions.twcc = self.twcc.flush(now);
        }
        // Trigger immediate NACK for any older frame or completed interleave pair that FEC could not repair.
        self.collect_due_nacks(now, &mut actions.nacks);
        actions
    }

    fn collect_due_nacks(&mut self, now: Instant, out: &mut Vec<NackEntry>) {
        if self.frames.is_empty() {
            return;
        }
        let retry_interval = self.nack_retry_interval();
        let reorder_hold = Duration::from_millis(REORDER_HOLD_MS);
        let tail_stall_hold = Duration::from_millis(TAIL_STALL_HOLD_MS);
        let highest_frame = self.highest_frame_id;

        for (&frame_id, frame) in &mut self.frames {
            let newer_frame_arrived = highest_frame > frame_id;
            let idle_dur = now.saturating_duration_since(frame.last_rx_at);
            let frame_idle = idle_dur >= reorder_hold;
            let tail_stalled = idle_dur >= tail_stall_hold;
            let k_usize = frame.fec_k as usize;

            // Never NACK future unsent shards beyond `highest_frag_seen` while a frame is still
            // actively streaming across a jittery link; only request tail shards once a newer
            // frame has started arriving or the tail genuinely stalled.
            let scan_limit = if newer_frame_arrived || tail_stalled {
                frame.frag_cnt
            } else {
                frame.highest_frag_seen
            };

            let mut cur_base: Option<usize> = None;
            let mut cur_bm: u32 = 0;

            for frag_idx in 0..scan_limit {
                if frame.shards[frag_idx].is_some() {
                    continue;
                }
                if frame.nack_sent_count[frag_idx] >= MAX_NACK_ATTEMPTS_PER_SHARD {
                    continue;
                }
                if let Some(prev) = frame.last_nack_at[frag_idx] {
                    if now.saturating_duration_since(prev) < retry_interval {
                        continue;
                    }
                }

                // Wait for the shard's RS interleave pair to finish before NACKing so 0-RTT FEC
                // handles recoverable bursts without generating wasted NACKs.
                let past_fec_window = if newer_frame_arrived || tail_stalled {
                    true
                } else if k_usize == 0 {
                    frame.highest_frag_seen > frag_idx + 1 || frame_idle
                } else {
                    let pair_end = ((frag_idx / (2 * k_usize)) + 1) * (2 * k_usize);
                    frame.highest_frag_seen >= pair_end.min(frame.frag_cnt)
                        || (frame_idle && frag_idx < frame.highest_frag_seen)
                };
                if !past_fec_window {
                    continue;
                }

                frame.nack_sent_count[frag_idx] = frame.nack_sent_count[frag_idx].saturating_add(1);
                frame.last_nack_at[frag_idx] = Some(now);

                match cur_base {
                    Some(base) if frag_idx - base < 32 => {
                        cur_bm |= 1u32 << (frag_idx - base);
                    }
                    Some(base) => {
                        out.push(NackEntry {
                            frame_id,
                            base_frag_idx: base as u16,
                            bitmap: cur_bm,
                        });
                        if out.len() >= MAX_NACK_ENTRIES_PER_PKT {
                            return;
                        }
                        cur_base = Some(frag_idx);
                        cur_bm = 1;
                    }
                    None => {
                        cur_base = Some(frag_idx);
                        cur_bm = 1;
                    }
                }
            }
            if let Some(base) = cur_base {
                out.push(NackEntry {
                    frame_id,
                    base_frag_idx: base as u16,
                    bitmap: cur_bm,
                });
                if out.len() >= MAX_NACK_ENTRIES_PER_PKT {
                    return;
                }
            }
        }
    }

    fn maintenance_tick(&mut self, now: Instant) -> RxActions {
        let mut actions = RxActions::empty();
        let timeout = self.reassembly_timeout();
        let srtt_ms = self.srtt_ms_estimate;
        let expired_ids: Vec<u32> = self
            .frames
            .iter()
            .filter_map(|(&fid, frame)| {
                let total_age = now.saturating_duration_since(frame.first_rx_at);
                let idle_age = now.saturating_duration_since(frame.last_rx_at);
                let hard_cap = frame_hard_cap(
                    frame.orig_len,
                    frame.frag_cnt.min(u16::MAX as usize) as u16,
                    srtt_ms,
                );
                // Allow large IDR frames actively streaming across slow links their dynamic
                // transmission budget, while enforcing fast expiry when shards stop arriving.
                (total_age >= hard_cap || (total_age >= timeout && idle_age >= timeout)).then_some(fid)
            })
            .collect();
        for fid in expired_ids {
            self.drop_frame(fid, now, &mut actions.plis);
        }

        // Whole-frame loss detection: expire any per-display sequence gap even when zero shards
        // of the missing frame ever arrived.
        let gap_timeout = self.gap_timeout();
        let expired_gaps: Vec<(u16, u32, u16)> = self
            .gop_by_display
            .iter()
            .filter_map(|(&did, st)| {
                let since = st.gap_since?;
                if now.saturating_duration_since(since) >= gap_timeout {
                    let first_fid = st
                        .ready_frames
                        .values()
                        .next()
                        .map_or(0, |(fid, _)| *fid);
                    let max_seq = st
                        .ready_frames
                        .keys()
                        .next_back()
                        .map_or(0, |&seq| seq as u16);
                    Some((did, first_fid, max_seq))
                } else {
                    None
                }
            })
            .collect();
        for (did, first_fid, max_seq) in expired_gaps {
            self.clear_display_ready_frames(did);
            self.purge_incomplete_proto_frames_for_display(did, max_seq, true);
            self.interval_frames_expired = self.interval_frames_expired.saturating_add(1);
            self.maybe_emit_pli(did, first_fid, now, &mut actions.plis);
        }

        // Periodic PLI self-healing while awaiting_keyframe with no in-flight keyframe
        // (recovers lost PLI datagrams even when the remote desktop is completely static).
        let base_interval = self.pli_throttle().max(Duration::from_millis(500));
        let max_interval = Duration::from_millis(2_000);
        for (&did, st) in &mut self.gop_by_display {
            if !st.awaiting_keyframe {
                continue;
            }
            let has_inflight_keyframe = self
                .frames
                .values()
                .any(|f| !f.is_raw_payload && f.is_keyframe && f.display_id == did);
            if has_inflight_keyframe {
                continue;
            }
            let retry_interval = base_interval
                .saturating_mul(1u32 << st.idle_pli_retries.min(2))
                .min(max_interval);
            let due = st
                .last_pli_at
                .map_or(true, |prev| now.saturating_duration_since(prev) >= retry_interval);
            if due {
                st.last_pli_at = Some(now);
                st.idle_pli_retries = st.idle_pli_retries.saturating_add(1);
                actions.plis.push((did, 0));
            }
        }

        if self.twcc.should_flush(now) {
            actions.twcc = self.twcc.flush(now);
        }
        self.collect_due_nacks(now, &mut actions.nacks);
        actions
    }

    fn take_interval_stats(&mut self) -> VideoChannelFecSnapshot {
        let raw_loss_pct = self.twcc.take_interval_raw_loss_pct();
        let completed = std::mem::take(&mut self.interval_frames_completed);
        let expired = std::mem::take(&mut self.interval_frames_expired);
        let total = completed.saturating_add(expired);
        let effective_loss_pct = if total >= 3 {
            Some(((expired as f32 * 100.0) / (total as f32)).clamp(0.0, 100.0))
        } else if raw_loss_pct.is_some() {
            Some(0.0)
        } else {
            None
        };
        VideoChannelFecSnapshot {
            effective_loss_pct,
            raw_loss_pct,
            fec_mode: self.last_rx_fec_mode.as_str().to_owned(),
            fec_saturated: self.last_rx_fec_mode == FecMode::Rs10_2,
            fec_recovered_total: self.fec_recovered_total,
        }
    }
}

struct VideoChannelStats {
    tx_queue_bytes: AtomicU64,
    oldest_queued_ms: AtomicU32,
    tx_fec_mode_level: AtomicU8,
    tx_raw_loss_bps: AtomicU32,
    target_bitrate_kbps: AtomicU32,
    srtt_ms_x10: AtomicU32,
}

impl Default for VideoChannelStats {
    fn default() -> Self {
        Self {
            tx_queue_bytes: AtomicU64::new(0),
            oldest_queued_ms: AtomicU32::new(0),
            tx_fec_mode_level: AtomicU8::new(0),
            tx_raw_loss_bps: AtomicU32::new(RAW_LOSS_NONE),
            target_bitrate_kbps: AtomicU32::new(GCC_INITIAL_BITRATE_KBPS),
            srtt_ms_x10: AtomicU32::new(400),
        }
    }
}

/// Encrypted `VRV1` frame-level UDP video channel with native sender pacing, depth-2
/// interleaved Cauchy RS FEC, selective NACK, GOP continuity + throttled PLI, and 50–100 ms GCC.
pub struct VideoChannel {
    active: Arc<AtomicBool>,
    epoch: Instant,
    udp: Arc<UdpSocket>,
    tx_crypto: Arc<Mutex<VideoCryptoTx>>,
    rx_crypto: Mutex<VideoCryptoRx>,
    tx_engine: Arc<Mutex<TxEngine>>,
    rx_engine: Arc<Mutex<RxEngine>>,
    tx_notify: Arc<Notify>,
    inbound_tx: mpsc::Sender<VideoChannelInbound>,
    pli_tx: mpsc::Sender<u16>,
    gcc_tx: watch::Sender<Option<u32>>,
    stats: Arc<VideoChannelStats>,
    bg_tasks: Mutex<Vec<tokio::task::JoinHandle<()>>>,
}

impl VideoChannel {
    pub fn new(
        key_mat: &FastInputKeyMaterial,
        is_initiator: bool,
        udp_socket: Arc<UdpSocket>,
    ) -> (
        Arc<Self>,
        mpsc::Receiver<VideoChannelInbound>,
        VideoChannelEventRx,
    ) {
        let now = Instant::now();
        let active = Arc::new(AtomicBool::new(true));
        let tx_crypto = Arc::new(Mutex::new(VideoCryptoTx::new(key_mat, is_initiator)));
        let rx_crypto = Mutex::new(VideoCryptoRx::new(key_mat, is_initiator));
        let tx_engine = Arc::new(Mutex::new(TxEngine::new(now, GCC_DEFAULT_MAX_BITRATE_KBPS)));
        let rx_engine = Arc::new(Mutex::new(RxEngine::new(now)));
        let tx_notify = Arc::new(Notify::new());
        let (inbound_tx, inbound_rx) = mpsc::channel(INBOUND_CHANNEL_CAP);
        let (pli_tx, pli_rx) = mpsc::channel(PLI_EVENT_CHANNEL_CAP);
        let (gcc_tx, gcc_rx) = watch::channel(None);
        let event_rx = VideoChannelEventRx::new(pli_rx, gcc_rx);
        let stats = Arc::new(VideoChannelStats::default());

        let pacer_handle = tokio::spawn(run_tx_pacer_task(
            active.clone(),
            now,
            udp_socket.clone(),
            tx_engine.clone(),
            tx_crypto.clone(),
            tx_notify.clone(),
            stats.clone(),
        ));
        let maint_handle = tokio::spawn(run_rx_maint_task(
            active.clone(),
            udp_socket.clone(),
            rx_engine.clone(),
            tx_crypto.clone(),
            inbound_tx.clone(),
        ));

        let ch = Arc::new(Self {
            active,
            epoch: now,
            udp: udp_socket,
            tx_crypto,
            rx_crypto,
            tx_engine,
            rx_engine,
            tx_notify,
            inbound_tx,
            pli_tx,
            gcc_tx,
            stats,
            bg_tasks: Mutex::new(vec![pacer_handle, maint_handle]),
        });
        (ch, inbound_rx, event_rx)
    }

    pub fn is_active(&self) -> bool {
        self.active.load(Ordering::Acquire)
    }

    pub fn deactivate(&self) {
        self.active.store(false, Ordering::Release);
        self.tx_notify.notify_waiters();
        {
            let mut tasks = self.bg_tasks.lock().unwrap_or_else(|e| e.into_inner());
            for handle in tasks.drain(..) {
                handle.abort();
            }
        }
        self.tx_crypto
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .zeroize_and_deactivate();
        self.rx_crypto
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .zeroize_and_deactivate();
    }

    pub fn set_max_bitrate_kbps(&self, kbps: u32) {
        if kbps == 0 {
            return;
        }
        let mut tx = self.tx_engine.lock().unwrap_or_else(|e| e.into_inner());
        tx.gcc.set_max_bitrate_kbps(kbps);
        self.stats
            .target_bitrate_kbps
            .store(tx.gcc.target_bitrate_kbps(), Ordering::Relaxed);
    }

    pub fn queue_depth_bytes(&self) -> usize {
        self.stats.tx_queue_bytes.load(Ordering::Relaxed) as usize
    }

    pub fn oldest_queued_ms(&self) -> u32 {
        self.stats.oldest_queued_ms.load(Ordering::Relaxed)
    }

    #[allow(dead_code)]
    pub fn target_bitrate_kbps(&self) -> u32 {
        self.stats.target_bitrate_kbps.load(Ordering::Relaxed)
    }

    pub fn srtt_ms(&self) -> u32 {
        (self.stats.srtt_ms_x10.load(Ordering::Relaxed).saturating_add(5)) / 10
    }

    /// Sends an out-of-band `VRV1_KIND_PLI` non-blockingly for `display_id`.
    /// Returns `true` if the sealed PLI datagram was accepted by the UDP socket.
    pub fn request_keyframe(&self, display_id: u16) -> bool {
        if !self.is_active() {
            return false;
        }
        let pt = encode_pli_plaintext(display_id, 0);
        let sealed = {
            let mut crypto = self.tx_crypto.lock().unwrap_or_else(|e| e.into_inner());
            crypto.seal(VRV1_KIND_PLI, &pt)
        };
        let Some((_, pkt)) = sealed else {
            return false;
        };
        let sent = self.udp.try_send(&pkt).is_ok();
        if sent {
            let mut rx = self.rx_engine.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(st) = rx.gop_by_display.get_mut(&display_id) {
                st.last_pli_at = Some(Instant::now());
            }
        }
        sent
    }

    /// Enqueues a RustDesk `Message` containing a `VideoFrame` onto the `VRV1` pacer.
    /// Non-`VideoFrame` messages return `VideoSendOutcome::Inactive` so callers keep them on reliable `Stream`.
    pub fn try_send_video_frame(&self, msg: &Message) -> VideoSendOutcome {
        if !self.is_active() {
            return VideoSendOutcome::Inactive;
        }
        let Some(message::Union::VideoFrame(vf)) = msg.union.as_ref() else {
            return VideoSendOutcome::Inactive;
        };
        let display_id = vf.display.clamp(0, u16::MAX as i32) as u16;
        let is_key = video_frame_is_key(vf);
        let Ok(raw_bytes) = msg.write_to_bytes() else {
            return VideoSendOutcome::Oversize;
        };
        self.enqueue_frame_inner(display_id, is_key, false, Bytes::from(raw_bytes))
    }

    /// Enqueues an opaque raw frame payload onto the production `VRV1` pacer (used by L1/tests).
    pub fn try_send_raw_frame(&self, display_id: u16, is_keyframe: bool, payload: Bytes) -> bool {
        if !self.is_active() {
            return false;
        }
        matches!(
            self.enqueue_frame_inner(display_id, is_keyframe, true, payload),
            VideoSendOutcome::Queued(_)
        )
    }

    fn enqueue_frame_inner(
        &self,
        display_id: u16,
        is_keyframe: bool,
        is_raw: bool,
        payload: Bytes,
    ) -> VideoSendOutcome {
        let now = Instant::now();
        let outcome = {
            let mut tx = self.tx_engine.lock().unwrap_or_else(|e| e.into_inner());
            let res = tx.enqueue_frame(display_id, is_keyframe, is_raw, payload, now);
            self.stats
                .tx_queue_bytes
                .store(tx.queued_payload_bytes as u64, Ordering::Relaxed);
            self.stats
                .oldest_queued_ms
                .store(tx.oldest_queued_ms(now), Ordering::Relaxed);
            self.stats
                .tx_fec_mode_level
                .store(tx.gcc.fec_mode().level(), Ordering::Relaxed);
            res
        };
        if matches!(outcome, VideoSendOutcome::Queued(_)) {
            self.tx_notify.notify_one();
        }
        outcome
    }

    /// Processes an inbound `VRV1` UDP datagram from `kcp_io`.
    /// Returns any immediate sealed control datagrams (`NACK`/`TWCC`/`PLI`) to send via UDP.
    pub fn on_udp_packet(&self, pkt: &[u8]) -> Vec<Vec<u8>> {
        if !self.is_active() {
            return Vec::new();
        }
        let opened = {
            let mut rx_c = self.rx_crypto.lock().unwrap_or_else(|e| e.into_inner());
            rx_c.open(pkt)
        };
        let Some((wire_seq, kind, pt)) = opened else {
            return Vec::new();
        };
        let now = Instant::now();

        match kind {
            VRV1_KIND_DATA | VRV1_KIND_FEC => {
                let actions = {
                    let mut rx = self.rx_engine.lock().unwrap_or_else(|e| e.into_inner());
                    rx.on_data_or_fec(wire_seq, kind, &pt, pkt.len(), now)
                };
                self.dispatch_rx_actions(actions, now)
            }
            VRV1_KIND_NACK => {
                if let Some(entries) = decode_nack_plaintext(&pt) {
                    let wake = {
                        let mut tx = self.tx_engine.lock().unwrap_or_else(|e| e.into_inner());
                        tx.on_nack(&entries, now)
                    };
                    if wake {
                        self.tx_notify.notify_one();
                    }
                }
                Vec::new()
            }
            VRV1_KIND_TWCC => {
                if let Some(fb) = TwccFeedback::decode_plaintext(&pt) {
                    let now_us = now.saturating_duration_since(self.epoch).as_micros() as u32;
                    let (maybe_update, srtt_ms, fec_level, target_kbps) = {
                        let mut tx = self.tx_engine.lock().unwrap_or_else(|e| e.into_inner());
                        let has_backlog = tx.take_backlog_since_twcc();
                        let upd = tx.gcc.on_twcc(now, now_us, fb, has_backlog);
                        (
                            upd,
                            tx.gcc.srtt_ms(),
                            tx.gcc.fec_mode().level(),
                            tx.gcc.target_bitrate_kbps(),
                        )
                    };
                    self.stats
                        .tx_fec_mode_level
                        .store(fec_level, Ordering::Relaxed);
                    self.stats
                        .tx_raw_loss_bps
                        .store(fb.raw_loss_bps as u32, Ordering::Relaxed);
                    self.stats
                        .target_bitrate_kbps
                        .store(target_kbps, Ordering::Relaxed);
                    self.stats
                        .srtt_ms_x10
                        .store((srtt_ms * 10.0).round() as u32, Ordering::Relaxed);
                    {
                        let mut rx = self.rx_engine.lock().unwrap_or_else(|e| e.into_inner());
                        rx.srtt_ms_estimate = srtt_ms;
                    }
                    if let Some(target_bitrate_kbps) = maybe_update {
                        self.gcc_tx.send_replace(Some(target_bitrate_kbps));
                    }
                    self.tx_notify.notify_one();
                }
                Vec::new()
            }
            VRV1_KIND_PLI => {
                if let Some((display_id, _dropped_id)) = decode_pli_plaintext(&pt) {
                    let _ = self.pli_tx.try_send(display_id);
                }
                Vec::new()
            }
            _ => Vec::new(),
        }
    }

    fn dispatch_rx_actions(&self, mut actions: RxActions, now: Instant) -> Vec<Vec<u8>> {
        deliver_inbound_or_recover(
            &self.inbound_tx,
            &self.rx_engine,
            actions.delivered,
            &mut actions.plis,
            now,
        );
        seal_control_actions(&self.tx_crypto, &actions.nacks, actions.twcc, &actions.plis)
    }

    pub fn take_interval_fec_stats(&self) -> VideoChannelFecSnapshot {
        let mut snap = {
            let mut rx = self.rx_engine.lock().unwrap_or_else(|e| e.into_inner());
            rx.take_interval_stats()
        };
        let tx_level = self.stats.tx_fec_mode_level.load(Ordering::Relaxed);
        if snap.fec_mode == "bypass" && tx_level > 0 {
            let tx_mode = FecMode::from_level(tx_level);
            snap.fec_mode = tx_mode.as_str().to_owned();
            snap.fec_saturated = tx_mode == FecMode::Rs10_2;
        }
        if snap.raw_loss_pct.is_none() {
            let tx_bps = self.stats.tx_raw_loss_bps.load(Ordering::Relaxed);
            if tx_bps != RAW_LOSS_NONE {
                snap.raw_loss_pct = Some(tx_bps as f32 / 100.0);
            }
        }
        snap
    }
}

impl Drop for VideoChannel {
    fn drop(&mut self) {
        self.deactivate();
    }
}

fn deliver_inbound_or_recover(
    inbound_tx: &mpsc::Sender<VideoChannelInbound>,
    rx_engine: &Mutex<RxEngine>,
    delivered: Vec<DeliveredFrame>,
    plis: &mut Vec<(u16, u32)>,
    now: Instant,
) {
    let mut dropped_displays: Vec<u16> = Vec::new();
    for frame in delivered {
        if dropped_displays.contains(&frame.display_id) {
            continue;
        }
        match inbound_tx.try_send(frame.item) {
            Ok(()) => {}
            Err(mpsc::error::TrySendError::Full(_)) => {
                dropped_displays.push(frame.display_id);
            }
            Err(mpsc::error::TrySendError::Closed(_)) => {
                break;
            }
        }
    }
    if !dropped_displays.is_empty() {
        {
            let mut rx = rx_engine.lock().unwrap_or_else(|e| e.into_inner());
            for &display_id in &dropped_displays {
                rx.clear_display_ready_frames(display_id);
                rx.maybe_emit_pli(display_id, 0, now, plis);
            }
        }
        hbb_common::throttled_log!(
            VRV1_WARN_LOG_INTERVAL,
            warn,
            "VRV1 inbound frame channel full; dropped frame(s) for displays={:?}, marked awaiting_keyframe and emitted PLI",
            dropped_displays,
        );
    }
}

fn seal_control_actions(
    tx_crypto: &Mutex<VideoCryptoTx>,
    nacks: &[NackEntry],
    twcc: Option<TwccFeedback>,
    plis: &[(u16, u32)],
) -> Vec<Vec<u8>> {
    if nacks.is_empty() && twcc.is_none() && plis.is_empty() {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(1 + usize::from(twcc.is_some()) + plis.len());
    let mut crypto = tx_crypto.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(fb) = twcc {
        let pt = fb.encode_plaintext();
        if let Some((_, pkt)) = crypto.seal(VRV1_KIND_TWCC, &pt) {
            out.push(pkt);
        }
    }
    if !nacks.is_empty() {
        for chunk in nacks.chunks(MAX_NACK_ENTRIES_PER_PKT) {
            let pt = encode_nack_plaintext(chunk);
            if let Some((_, pkt)) = crypto.seal(VRV1_KIND_NACK, &pt) {
                out.push(pkt);
            }
        }
    }
    for &(display_id, dropped_id) in plis {
        let pt = encode_pli_plaintext(display_id, dropped_id);
        if let Some((_, pkt)) = crypto.seal(VRV1_KIND_PLI, &pt) {
            out.push(pkt);
        }
    }
    out
}

async fn run_tx_pacer_task(
    active: Arc<AtomicBool>,
    epoch: Instant,
    udp: Arc<UdpSocket>,
    tx_engine: Arc<Mutex<TxEngine>>,
    tx_crypto: Arc<Mutex<VideoCryptoTx>>,
    tx_notify: Arc<Notify>,
    stats: Arc<VideoChannelStats>,
) {
    while active.load(Ordering::Acquire) {
        let (batch, next_deadline) = {
            let now = Instant::now();
            let mut tx = tx_engine.lock().unwrap_or_else(|e| e.into_inner());
            let batch = tx.pop_ready_batch(now);
            let deadline = tx.next_deadline(now);
            stats
                .tx_queue_bytes
                .store(tx.queued_payload_bytes as u64, Ordering::Relaxed);
            stats
                .oldest_queued_ms
                .store(tx.oldest_queued_ms(now), Ordering::Relaxed);
            (batch, deadline)
        };

        let sender_srtt_ms = (stats.srtt_ms_x10.load(Ordering::Relaxed) / 10)
            .clamp(1, u16::MAX as u32) as u16;
        for shard in batch {
            if !active.load(Ordering::Acquire) {
                return;
            }
            // Stamp tx_ts_us right before udp.send so GCC measures ONLY network + router queue delay.
            let tx_ts_us = Instant::now()
                .saturating_duration_since(epoch)
                .as_micros() as u32;
            let (kind, pt) = shard.encode_plaintext(tx_ts_us, sender_srtt_ms);
            let sealed = {
                let mut crypto = tx_crypto.lock().unwrap_or_else(|e| e.into_inner());
                crypto.seal(kind, &pt)
            };
            if let Some((_, pkt)) = sealed {
                if let Err(err) = udp.send(&pkt).await {
                    hbb_common::throttled_log!(
                        VRV1_WARN_LOG_INTERVAL,
                        warn,
                        "VRV1 udp send failed: {}",
                        err,
                    );
                }
            }
        }

        if let Some(deadline) = next_deadline {
            let now = Instant::now();
            if deadline <= now {
                tokio::task::yield_now().await;
            } else {
                tokio::select! {
                    _ = time::sleep_until(TokioInstant::from_std(deadline)) => {}
                    _ = tx_notify.notified() => {}
                }
            }
        } else {
            tx_notify.notified().await;
        }
    }
}

async fn run_rx_maint_task(
    active: Arc<AtomicBool>,
    udp: Arc<UdpSocket>,
    rx_engine: Arc<Mutex<RxEngine>>,
    tx_crypto: Arc<Mutex<VideoCryptoTx>>,
    inbound_tx: mpsc::Sender<VideoChannelInbound>,
) {
    let mut tick = time::interval(RX_MAINT_TICK);
    tick.set_missed_tick_behavior(time::MissedTickBehavior::Skip);

    while active.load(Ordering::Acquire) {
        tick.tick().await;
        if !active.load(Ordering::Acquire) {
            break;
        }
        let now = Instant::now();
        let mut actions = {
            let mut rx = rx_engine.lock().unwrap_or_else(|e| e.into_inner());
            rx.maintenance_tick(now)
        };
        deliver_inbound_or_recover(
            &inbound_tx,
            &rx_engine,
            actions.delivered,
            &mut actions.plis,
            now,
        );
        let ctrl_pkts =
            seal_control_actions(&tx_crypto, &actions.nacks, actions.twcc, &actions.plis);
        for pkt in ctrl_pkts {
            if let Err(err) = udp.send(&pkt).await {
                hbb_common::throttled_log!(
                    VRV1_WARN_LOG_INTERVAL,
                    warn,
                    "VRV1 udp send failed: {}",
                    err,
                );
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_key_mat() -> FastInputKeyMaterial {
        FastInputKeyMaterial::from_handshake(
            &secretbox::Key([0x42; 32]),
            &[0x11; 32],
            &[0x22; 32],
        )
        .expect("test key material")
    }

    #[test]
    fn vrv1_aead_tamper_replay_and_zeroization() {
        let km = test_key_mat();
        let mut s_tx = VideoCryptoTx::new(&km, false);
        let mut c_rx = VideoCryptoRx::new(&km, true);

        let pt = vec![VRV1_KIND_DATA, 1, 2, 3, 4, 5];
        let (seq, mut pkt) = s_tx.seal(VRV1_KIND_DATA, &pt).expect("seal");
        assert_eq!(seq, 1);
        assert!(is_vrv1_packet(&pkt));

        // Tampered header kind must be rejected and MUST NOT consume replay window.
        pkt[16] = VRV1_KIND_FEC;
        assert!(c_rx.open(&pkt).is_none());
        pkt[16] = VRV1_KIND_DATA;

        // Tampered session_tag must be rejected.
        pkt[4] ^= 0xFF;
        assert!(c_rx.open(&pkt).is_none());
        pkt[4] ^= 0xFF;

        // Tampered ciphertext must be rejected without advancing replay window.
        let last = pkt.len() - 1;
        pkt[last] ^= 0x01;
        assert!(c_rx.open(&pkt).is_none());
        pkt[last] ^= 0x01;

        // Valid packet opens cleanly on first try.
        let (rx_seq, rx_kind, rx_pt) = c_rx.open(&pkt).expect("valid open");
        assert_eq!(rx_seq, 1);
        assert_eq!(rx_kind, VRV1_KIND_DATA);
        assert_eq!(rx_pt, pt);

        // Exact replay must be rejected.
        assert!(c_rx.open(&pkt).is_none());

        // Zeroize on deactivate clears key bytes and rejects further seal/open.
        s_tx.zeroize_and_deactivate();
        c_rx.zeroize_and_deactivate();
        assert_eq!(s_tx.tx_key.0, [0u8; 32]);
        assert_eq!(c_rx.rx_key.0, [0u8; 32]);
        assert!(s_tx.seal(VRV1_KIND_DATA, &pt).is_none());
    }

    #[test]
    fn vrv1_depth2_interleave_mapping_is_bijection() {
        for fec_k in [4usize, 8, 10, 12, 16] {
            for frag_cnt in 1..=85 {
                let mut seen = vec![false; frag_cnt];
                for f in 0..frag_cnt {
                    let (b, l, ak) =
                        frag_to_block(f, frag_cnt, fec_k).expect("frag_to_block");
                    assert!(l < ak && ak <= fec_k);
                    let inv = block_local_to_frag(b, l, frag_cnt, fec_k)
                        .expect("block_local_to_frag");
                    assert_eq!(inv, f);
                    seen[inv] = true;
                }
                assert!(seen.into_iter().all(|v| v));
            }
        }
    }

    #[test]
    fn vrv1_depth2_interleaved_fec_recovers_4_packet_burst_in_0rtt() {
        let now = Instant::now();
        let mut tx = TxEngine::new(now, 50_000);
        tx.gcc.fec_mode = FecMode::Rs10_2;

        // 28 KB frame -> 25 data shards -> blocks (0,1) interleaved + tail block 2.
        let payload: Vec<u8> = (0usize..28_000).map(|i| (i.wrapping_mul(37) & 0xFF) as u8).collect();
        assert_eq!(
            tx.enqueue_frame(0, true, true, Bytes::from(payload.clone()), now),
            VideoSendOutcome::Queued(payload.len())
        );

        let mut all_shards = Vec::new();
        while let Some(s) = tx.data_queue.pop_front() {
            assert!(
                s.wire_estimate_len() <= VRV1_MAX_PACKET_LEN,
                "wire packet {} exceeded VRV1_MAX_PACKET_LEN {}",
                s.wire_estimate_len(),
                VRV1_MAX_PACKET_LEN
            );
            all_shards.push(s);
        }
        assert!(all_shards.len() >= 29);

        // Drop 4 consecutive wire packets (indices 4, 5, 6, 7) right inside the interleaved pair!
        let mut rx = RxEngine::new(now);
        let mut delivered = None;
        for (idx, shard) in all_shards.into_iter().enumerate() {
            if (4..=7).contains(&idx) {
                continue;
            }
            let (kind, pt) = shard.encode_plaintext(1000 + idx as u32 * 50, 40);
            let actions = rx.on_data_or_fec(idx as u64 + 1, kind, &pt, 1180, now);
            if let Some(frame) = actions.delivered.into_iter().next() {
                delivered = Some(frame.item);
            }
        }

        let Some(VideoChannelInbound::Raw { payload: got, .. }) = delivered else {
            panic!("expected 0-RTT FEC recovery of 4-packet burst loss");
        };
        assert_eq!(got.as_ref(), payload.as_slice());
        assert_eq!(rx.fec_recovered_total, 4);
    }

    #[test]
    fn vrv1_selective_nack_recovers_beyond_fec() {
        let now = Instant::now();
        let mut tx = TxEngine::new(now, 50_000);
        tx.gcc.fec_mode = FecMode::Rs10_1; // P=1, cannot recover 3 dropped shards in same block

        let payload: Vec<u8> = (0..10_000).map(|i| (i as u8).wrapping_mul(13)).collect();
        assert_eq!(
            tx.enqueue_frame(1, false, true, Bytes::from(payload.clone()), now),
            VideoSendOutcome::Queued(payload.len())
        );

        let mut shards = Vec::new();
        let mut t_tx = now;
        while tx.has_pending() {
            t_tx += Duration::from_millis(2);
            shards.extend(tx.pop_ready_batch(t_tx));
        }

        // Drop 3 data shards (0, 1, 2) -> exceeds P=1, requires NACK.
        let mut rx = RxEngine::new(now);
        let mut seq = 1u64;
        for (idx, shard) in shards.into_iter().enumerate() {
            if idx < 3 {
                seq += 1;
                continue;
            }
            let (kind, pt) = shard.encode_plaintext(1000, 40);
            let actions = rx.on_data_or_fec(seq, kind, &pt, 1180, now);
            assert!(actions.delivered.is_empty());
            seq += 1;
        }

        // Advance past reorder hold -> receiver emits NACK for missing shards 0,1,2.
        let t1 = now + Duration::from_millis(20);
        let maint = rx.maintenance_tick(t1);
        assert!(!maint.nacks.is_empty(), "expected selective NACK");
        assert!(tx.on_nack(&maint.nacks, t1));
        assert_eq!(tx.retx_queue.len(), 3);

        // Deliver the 3 retransmitted shards -> frame completes losslessly!
        let mut delivered = None;
        while let Some(retx) = tx.retx_queue.pop_front() {
            let (kind, pt) = retx.encode_plaintext(2000, 40);
            let actions = rx.on_data_or_fec(seq, kind, &pt, 1180, t1);
            seq += 1;
            if let Some(frame) = actions.delivered.into_iter().next() {
                delivered = Some(frame.item);
            }
        }
        let Some(VideoChannelInbound::Raw { payload: got, .. }) = delivered else {
            panic!("expected NACK recovery");
        };
        assert_eq!(got.as_ref(), payload.as_slice());
    }

    #[test]
    fn vrv1_proto_cross_display_non_hol_and_keyframe_fast_cut() {
        let now = Instant::now();
        let mut tx = TxEngine::new(now, 50_000);
        tx.gcc.fec_mode = FecMode::Bypass;

        // Display 0: K0 (complete), P1 (stuck incomplete), K2 (keyframe fast cut).
        // Display 1: K0 (complete), P1 (complete) -> must deliver immediately while display 0 stalls.
        let d0_k0 = vec![0x10u8; 800];
        let d0_p1 = vec![0x11u8; 3000];
        let d0_p2 = vec![0x12u8; 800];
        let d0_k3 = vec![0x13u8; 800];
        let d1_k0 = vec![0x20u8; 800];
        let d1_p1 = vec![0x21u8; 800];

        assert!(matches!(
            tx.enqueue_frame(0, true, false, Bytes::from(d0_k0.clone()), now),
            VideoSendOutcome::Queued(_)
        ));
        let d0_k0_shards: Vec<_> = tx.data_queue.drain(..).collect();

        assert!(matches!(
            tx.enqueue_frame(0, false, false, Bytes::from(d0_p1), now),
            VideoSendOutcome::Queued(_)
        ));
        let mut d0_p1_shards: Vec<_> = tx.data_queue.drain(..).collect();
        assert!(d0_p1_shards.len() >= 3);

        assert!(matches!(
            tx.enqueue_frame(0, false, false, Bytes::from(d0_p2), now),
            VideoSendOutcome::Queued(_)
        ));
        let d0_p2_shards: Vec<_> = tx.data_queue.drain(..).collect();

        assert!(matches!(
            tx.enqueue_frame(0, true, false, Bytes::from(d0_k3.clone()), now),
            VideoSendOutcome::Queued(_)
        ));
        let d0_k3_shards: Vec<_> = tx.data_queue.drain(..).collect();

        assert!(matches!(
            tx.enqueue_frame(1, true, false, Bytes::from(d1_k0.clone()), now),
            VideoSendOutcome::Queued(_)
        ));
        let d1_k0_shards: Vec<_> = tx.data_queue.drain(..).collect();

        assert!(matches!(
            tx.enqueue_frame(1, false, false, Bytes::from(d1_p1.clone()), now),
            VideoSendOutcome::Queued(_)
        ));
        let d1_p1_shards: Vec<_> = tx.data_queue.drain(..).collect();

        let mut rx = RxEngine::new(now);
        let mut seq = 1u64;

        // Establish initial keyframes on both displays.
        for (shard, expected) in [(&d0_k0_shards[0], &d0_k0), (&d1_k0_shards[0], &d1_k0)] {
            let (k, p) = shard.encode_plaintext(100, 40);
            let a = rx.on_data_or_fec(seq, k, &p, 900, now);
            seq += 1;
            assert_eq!(a.delivered.len(), 1);
            match &a.delivered[0].item {
                VideoChannelInbound::Proto(b) => assert_eq!(b.as_ref(), expected.as_slice()),
                _ => panic!("expected Proto keyframe"),
            }
        }

        // Display 0 P1 arrives only partially (stuck waiting for NACK); P2 buffers behind P1.
        let (k, p) = d0_p1_shards.remove(0).encode_plaintext(200, 40);
        assert!(rx.on_data_or_fec(seq, k, &p, 1180, now).delivered.is_empty());
        seq += 1;
        let (k, p) = d0_p2_shards[0].encode_plaintext(220, 40);
        assert!(rx.on_data_or_fec(seq, k, &p, 900, now).delivered.is_empty());
        seq += 1;

        // Display 1 P1 MUST deliver immediately (cross-display non-HOL!).
        let (k, p) = d1_p1_shards[0].encode_plaintext(250, 40);
        let a_d1 = rx.on_data_or_fec(seq, k, &p, 900, now);
        seq += 1;
        assert_eq!(a_d1.delivered.len(), 1);
        match &a_d1.delivered[0].item {
            VideoChannelInbound::Proto(b) => assert_eq!(b.as_ref(), d1_p1.as_slice()),
            _ => panic!("expected Display 1 Proto P-frame"),
        }

        // Display 0 Keyframe K3 MUST fast-cut past stuck P1 & buffered P2 and reclaim all RX bytes!
        let (k, p) = d0_k3_shards[0].encode_plaintext(300, 40);
        let a_k3 = rx.on_data_or_fec(seq, k, &p, 900, now);
        assert_eq!(a_k3.delivered.len(), 1);
        match &a_k3.delivered[0].item {
            VideoChannelInbound::Proto(b) => assert_eq!(b.as_ref(), d0_k3.as_slice()),
            _ => panic!("expected Display 0 fast-cut Keyframe"),
        }
        assert!(a_k3.plis.is_empty());
        assert_eq!(rx.buffered_bytes, 0);
        assert!(rx.frames.is_empty());
    }

    #[test]
    fn vrv1_proto_same_display_pframe_strict_order_across_nack() {
        let now = Instant::now();
        let mut tx = TxEngine::new(now, 50_000);
        tx.gcc.fec_mode = FecMode::Bypass;

        let k0 = vec![0xA0u8; 900];
        let p1 = vec![0xA1u8; 2600]; // 3 shards
        let p2 = vec![0xA2u8; 900]; // 1 shard

        assert!(matches!(
            tx.enqueue_frame(0, true, false, Bytes::from(k0.clone()), now),
            VideoSendOutcome::Queued(_)
        ));
        assert!(matches!(
            tx.enqueue_frame(0, false, false, Bytes::from(p1.clone()), now),
            VideoSendOutcome::Queued(_)
        ));
        assert!(matches!(
            tx.enqueue_frame(0, false, false, Bytes::from(p2.clone()), now),
            VideoSendOutcome::Queued(_)
        ));

        let mut all_shards = Vec::new();
        let mut t_tx = now;
        while tx.has_pending() {
            t_tx += Duration::from_millis(2);
            all_shards.extend(tx.pop_ready_batch(t_tx));
        }
        assert_eq!(all_shards.len(), 5); // K0(1) + P1(3) + P2(1)

        let mut rx = RxEngine::new(now);
        let mut wire_seq = 1u64;
        let mut delivered_order: Vec<Vec<u8>> = Vec::new();

        // Deliver K0 -> immediate delivery.
        let (k, pt) = all_shards[0].encode_plaintext(100, 40);
        for frame in rx.on_data_or_fec(wire_seq, k, &pt, 960, now).delivered {
            if let VideoChannelInbound::Proto(b) = frame.item {
                delivered_order.push(b.to_vec());
            }
        }
        wire_seq += 1;
        assert_eq!(delivered_order.len(), 1);
        assert_eq!(delivered_order[0], k0);

        // Deliver P1 shards 0 and 2 (drop shard 1), then deliver complete P2.
        // P2 MUST wait behind P1 instead of being delivered out-of-order, while triggering immediate NACK!
        let mut collected_nacks = Vec::new();
        for idx in [1usize, 3, 4] {
            let (k, pt) = all_shards[idx].encode_plaintext(200 + idx as u32 * 10, 40);
            let a = rx.on_data_or_fec(wire_seq, k, &pt, 1180, now);
            wire_seq += 1;
            assert!(
                a.delivered.is_empty(),
                "P2 must wait for P1 NACK recovery to preserve decode order"
            );
            collected_nacks.extend(a.nacks);
        }
        assert!(rx.buffered_bytes >= p2.len());
        assert!(!collected_nacks.is_empty(), "expected immediate NACK for missing P1 shard 1");

        // Retransmit missing P1 shard 1 and deliver.
        let t_nack = now + Duration::from_millis(20);
        assert!(tx.on_nack(&collected_nacks, t_nack));
        assert_eq!(tx.retx_queue.len(), 1);

        let retx = tx.retx_queue.pop_front().expect("retx shard");
        let (k, pt) = retx.encode_plaintext(500, 40);
        let a_rec = rx.on_data_or_fec(wire_seq, k, &pt, 1180, t_nack);
        for frame in a_rec.delivered {
            if let VideoChannelInbound::Proto(b) = frame.item {
                delivered_order.push(b.to_vec());
            }
        }

        // Strict decode order: [K0, P1, P2], never [K0, P2, P1]!
        assert_eq!(delivered_order.len(), 3);
        assert_eq!(delivered_order[0], k0);
        assert_eq!(delivered_order[1], p1);
        assert_eq!(delivered_order[2], p2);
        assert_eq!(rx.buffered_bytes, 0);

        // Verify u16 wraparound (65535 -> 0 -> 1) preserves strict in-order P-frame delivery.
        assert_eq!(display_seq_cmp(0, u16::MAX), 1);
        assert_eq!(display_seq_cmp(u16::MAX, 0), -1);
    }

    #[test]
    fn vrv1_proto_whole_frame_loss_triggers_gap_timeout_pli_and_keyframe_recovery() {
        let now = Instant::now();
        let mut tx = TxEngine::new(now, 50_000);
        tx.gcc.fec_mode = FecMode::Bypass;

        let k0 = vec![0xB0u8; 900];
        let p1_lost = vec![0xB1u8; 900];
        let p2 = vec![0xB2u8; 900];
        let p3_while_awaiting = vec![0xB3u8; 900];
        let k4_recover = vec![0xB4u8; 900];

        assert!(matches!(
            tx.enqueue_frame(2, true, false, Bytes::from(k0.clone()), now),
            VideoSendOutcome::Queued(_)
        ));
        let k0_s: Vec<_> = tx.data_queue.drain(..).collect();

        assert!(matches!(
            tx.enqueue_frame(2, false, false, Bytes::from(p1_lost), now),
            VideoSendOutcome::Queued(_)
        ));
        let _p1_dropped_entirely: Vec<_> = tx.data_queue.drain(..).collect();

        assert!(matches!(
            tx.enqueue_frame(2, false, false, Bytes::from(p2), now),
            VideoSendOutcome::Queued(_)
        ));
        let p2_s: Vec<_> = tx.data_queue.drain(..).collect();

        assert!(matches!(
            tx.enqueue_frame(2, false, false, Bytes::from(p3_while_awaiting), now),
            VideoSendOutcome::Queued(_)
        ));
        let p3_s: Vec<_> = tx.data_queue.drain(..).collect();

        assert!(matches!(
            tx.enqueue_frame(2, true, false, Bytes::from(k4_recover.clone()), now),
            VideoSendOutcome::Queued(_)
        ));
        let k4_s: Vec<_> = tx.data_queue.drain(..).collect();

        let mut rx = RxEngine::new(now);
        // Deliver K0.
        let (k, pt) = k0_s[0].encode_plaintext(100, 40);
        let a0 = rx.on_data_or_fec(1, k, &pt, 960, now);
        assert_eq!(a0.delivered.len(), 1);

        // P1 is 100% lost (zero shards arrive). P2 arrives -> buffered behind gap, NOT delivered!
        let t_p2 = now + Duration::from_millis(16);
        let (k, pt) = p2_s[0].encode_plaintext(200, 40);
        let a2 = rx.on_data_or_fec(2, k, &pt, 960, t_p2);
        assert!(a2.delivered.is_empty());
        assert!(rx.frames.is_empty(), "missing P1 has no RxFrameState entry");
        assert!(rx.buffered_bytes > 0);

        // Before gap timeout (srtt=40ms -> gap_timeout=180ms), no PLI yet.
        let m_early = rx.maintenance_tick(t_p2 + Duration::from_millis(100));
        assert!(m_early.plis.is_empty());

        // Past gap timeout -> discards buffered P2, enters awaiting_keyframe, emits PLI!
        let t_gap_exp = t_p2 + Duration::from_millis(200);
        let m_exp = rx.maintenance_tick(t_gap_exp);
        assert_eq!(m_exp.plis.len(), 1);
        assert_eq!(m_exp.plis[0].0, 2);
        assert_eq!(rx.buffered_bytes, 0);

        // Dependent P3 arriving 10ms later is dropped and PLI is throttled.
        let (k, pt) = p3_s[0].encode_plaintext(500, 40);
        let a3 = rx.on_data_or_fec(3, k, &pt, 960, t_gap_exp + Duration::from_millis(10));
        assert!(a3.delivered.is_empty());
        assert!(a3.plis.is_empty(), "PLI must be throttled");

        // Next Keyframe K4 clears awaiting_keyframe and delivers cleanly!
        let (k, pt) = k4_s[0].encode_plaintext(600, 40);
        let a4 = rx.on_data_or_fec(4, k, &pt, 960, t_gap_exp + Duration::from_millis(30));
        assert_eq!(a4.delivered.len(), 1);
        match &a4.delivered[0].item {
            VideoChannelInbound::Proto(b) => assert_eq!(b.as_ref(), k4_recover.as_slice()),
            _ => panic!("expected Proto recovery keyframe"),
        }
        assert_eq!(rx.buffered_bytes, 0);
    }

    #[test]
    fn vrv1_proto_tx_queue_bounds_congested_and_keyframe_preemption() {
        let now = Instant::now();
        let mut tx = TxEngine::new(now, 50_000);
        tx.gcc.fec_mode = FecMode::Bypass;

        // Enqueue 1 keyframe + 7 P-frames for display 0 (reaches PROTO_MAX_TX_QUEUE_FRAMES = 8).
        let frame = Bytes::from(vec![0x55u8; 4_000]);
        assert_eq!(
            tx.enqueue_frame(0, true, false, frame.clone(), now),
            VideoSendOutcome::Queued(4_000)
        );
        for _ in 0..(PROTO_MAX_TX_QUEUE_FRAMES - 1) {
            assert_eq!(
                tx.enqueue_frame(0, false, false, frame.clone(), now),
                VideoSendOutcome::Queued(4_000)
            );
        }
        assert_eq!(tx.queued_frames, PROTO_MAX_TX_QUEUE_FRAMES);
        assert_eq!(tx.queued_payload_bytes, PROTO_MAX_TX_QUEUE_FRAMES * 4_000);

        // Next P-frame MUST return Congested (never spill to KCP!).
        assert_eq!(
            tx.enqueue_frame(0, false, false, frame.clone(), now),
            VideoSendOutcome::Congested
        );

        // A new Proto Keyframe for display 0 preempts all 7 unsent P-frames AND the completely
        // unsent older keyframe for display 0 (back-to-back unsent keyframes never self-congest).
        let new_k = Bytes::from(vec![0x77u8; 6_000]);
        assert_eq!(
            tx.enqueue_frame(0, true, false, new_k, now),
            VideoSendOutcome::Queued(6_000)
        );
        assert_eq!(tx.queued_frames, 1);
        assert_eq!(tx.queued_payload_bytes, 6_000);

        // Once the older keyframe has started transmitting (1+ shard popped), a newer keyframe
        // preempts unsent P-frames while preserving the partially-sent older keyframe intact.
        let popped = tx.pop_ready_batch(now + Duration::from_millis(2));
        assert!(!popped.is_empty());
        assert_eq!(
            tx.enqueue_frame(0, false, false, frame.clone(), now),
            VideoSendOutcome::Queued(4_000)
        );
        let after_start_k = Bytes::from(vec![0x88u8; 5_000]);
        assert_eq!(
            tx.enqueue_frame(0, true, false, after_start_k, now),
            VideoSendOutcome::Queued(5_000)
        );
        assert_eq!(tx.queued_frames, 2);

        // Oversize frame (> MAX_FRAME_ORIG_LEN) returns Oversize.
        let huge = Bytes::from(vec![0u8; MAX_FRAME_ORIG_LEN + 1]);
        assert_eq!(
            tx.enqueue_frame(0, true, false, huge, now),
            VideoSendOutcome::Oversize
        );

        // Oldest queued age reflects elapsed time since the front shard was enqueued.
        assert_eq!(tx.oldest_queued_ms(now + Duration::from_millis(45)), 45);
    }

    #[test]
    fn vrv1_proto_per_display_large_keyframe_admitted_with_other_display_queued() {
        let now = Instant::now();
        let mut tx = TxEngine::new(now, 50_000);
        tx.gcc.fec_mode = FecMode::Bypass;

        // Display 1 has a small 4 KB Proto P-frame queued.
        let d1_p = Bytes::from(vec![0x33u8; 4_000]);
        assert_eq!(
            tx.enqueue_frame(1, false, false, d1_p, now),
            VideoSendOutcome::Queued(4_000)
        );
        assert_eq!(tx.queued_frames, 1);

        // Display 0 enqueues a 1.2 MiB (> 1 MiB PROTO_MAX_TX_QUEUE_BYTES) Proto Keyframe -> MUST
        // be admitted because display 0 has no queued frame and total stays <= MAX_FRAME_ORIG_LEN.
        let d0_k_len = 1_258_291;
        let d0_k = Bytes::from(vec![0x44u8; d0_k_len]);
        assert_eq!(
            tx.enqueue_frame(0, true, false, d0_k, now),
            VideoSendOutcome::Queued(d0_k_len)
        );
        assert_eq!(tx.queued_frames, 2);
        assert_eq!(tx.queued_payload_bytes, 4_000 + d0_k_len);

        // Back-to-back unsent 600 KB keyframes on display 0 preempt each other cleanly.
        let d0_k2 = Bytes::from(vec![0x55u8; 600_000]);
        assert_eq!(
            tx.enqueue_frame(0, true, false, d0_k2, now),
            VideoSendOutcome::Queued(600_000)
        );
        assert_eq!(tx.queued_frames, 2);
        assert_eq!(tx.queued_payload_bytes, 4_000 + 600_000);
    }

    #[test]
    fn vrv1_proto_inflight_keyframe_nack_preserves_new_gop_pframes_and_drops_dead_pframes() {
        let now = Instant::now();

        // Part A: Cold-start (last_delivered_seq == None) across u16::MAX -> 0 -> 1 wrap.
        {
            let mut tx = TxEngine::new(now, 50_000);
            tx.gcc.fec_mode = FecMode::Bypass;
            tx.display_next_seq.insert(0, u16::MAX);

            let k_cold = vec![0xC0u8; 2_600]; // 3 shards, display_seq = 65535
            let p1 = vec![0xC1u8; 800]; // 1 shard, display_seq = 0
            let p2 = vec![0xC2u8; 800]; // 1 shard, display_seq = 1

            assert!(matches!(
                tx.enqueue_frame(0, true, false, Bytes::from(k_cold.clone()), now),
                VideoSendOutcome::Queued(_)
            ));
            assert!(matches!(
                tx.enqueue_frame(0, false, false, Bytes::from(p1.clone()), now),
                VideoSendOutcome::Queued(_)
            ));
            assert!(matches!(
                tx.enqueue_frame(0, false, false, Bytes::from(p2.clone()), now),
                VideoSendOutcome::Queued(_)
            ));

            let mut shards = Vec::new();
            let mut t_tx = now;
            while tx.has_pending() {
                t_tx += Duration::from_millis(2);
                shards.extend(tx.pop_ready_batch(t_tx));
            }
            assert_eq!(shards.len(), 5); // K(3) + P1(1) + P2(1)

            let mut rx = RxEngine::new(now);
            let mut wseq = 1u64;
            let mut nacks = Vec::new();

            // Deliver K shards 0 & 2 (drop shard 1), then complete P1 & P2 before K recovers.
            for idx in [0usize, 2, 3, 4] {
                let (kind, pt) = shards[idx].encode_plaintext(100 + idx as u32 * 10, 40);
                let a = rx.on_data_or_fec(wseq, kind, &pt, 1180, now);
                wseq += 1;
                assert!(a.delivered.is_empty());
                assert!(a.plis.is_empty(), "cold-start new-GOP P-frames must not trigger PLI");
                nacks.extend(a.nacks);
            }
            assert!(!nacks.is_empty(), "expected NACK for missing K shard 1");

            // Retransmit K shard 1 -> exact delivery [K, P1, P2] with zero PLI and zero leftover bytes.
            let t_rec = now + Duration::from_millis(25);
            assert!(tx.on_nack(&nacks, t_rec));
            let retx = tx.retx_queue.pop_front().expect("K retx shard");
            let (kind, pt) = retx.encode_plaintext(400, 40);
            let a_rec = rx.on_data_or_fec(wseq, kind, &pt, 1180, t_rec);
            assert!(a_rec.plis.is_empty());
            let delivered: Vec<Vec<u8>> = a_rec
                .delivered
                .into_iter()
                .map(|frame| match frame.item {
                    VideoChannelInbound::Proto(b) => b.to_vec(),
                    _ => panic!("expected Proto frame"),
                })
                .collect();
            assert_eq!(delivered, vec![k_cold, p1, p2]);
            assert_eq!(rx.buffered_bytes, 0);
        }

        // Part B: awaiting_keyframe == true recovery + zero NACKs for dead old P-frames.
        {
            let mut tx = TxEngine::new(now, 50_000);
            tx.gcc.fec_mode = FecMode::Bypass;

            let k0 = vec![0xD0u8; 800]; // seq 0
            let p1_lost = vec![0xD1u8; 800]; // seq 1 (lost completely)
            let p2_gap = vec![0xD2u8; 800]; // seq 2 (triggers gap timeout -> awaiting_keyframe)
            let p_dead = vec![0xD3u8; 2_600]; // seq 3 (3 shards; dead old P-frame!)
            let k_rec = vec![0xD4u8; 2_600]; // seq 4 (3 shards; recovery IDR losing shard 1)
            let p_new1 = vec![0xD5u8; 800]; // seq 5
            let p_new2 = vec![0xD6u8; 800]; // seq 6

            let pop_frame = |tx: &mut TxEngine, is_key: bool, data: Vec<u8>| {
                assert!(matches!(
                    tx.enqueue_frame(1, is_key, false, Bytes::from(data), now),
                    VideoSendOutcome::Queued(_)
                ));
                let mut out = Vec::new();
                let mut t = now;
                while tx.has_pending() {
                    t += Duration::from_millis(2);
                    out.extend(tx.pop_ready_batch(t));
                }
                out
            };

            let k0_s = pop_frame(&mut tx, true, k0);
            let _p1_s = pop_frame(&mut tx, false, p1_lost);
            let p2_s = pop_frame(&mut tx, false, p2_gap);
            let p_dead_s = pop_frame(&mut tx, false, p_dead);
            let k_rec_s = pop_frame(&mut tx, true, k_rec.clone());
            let p_new1_s = pop_frame(&mut tx, false, p_new1.clone());
            let p_new2_s = pop_frame(&mut tx, false, p_new2.clone());
            assert_eq!(p_dead_s.len(), 3);
            assert_eq!(k_rec_s.len(), 3);
            let dead_frame_id = p_dead_s[0].frame_id();
            let k_rec_frame_id = k_rec_s[0].frame_id();

            let mut rx = RxEngine::new(now);
            let mut wseq = 1u64;

            // Deliver K0, then P2 (missing P1) -> gap timeout enters awaiting_keyframe & emits 1 PLI.
            let (k, pt) = k0_s[0].encode_plaintext(100, 40);
            assert_eq!(rx.on_data_or_fec(wseq, k, &pt, 900, now).delivered.len(), 1);
            wseq += 1;

            let t_p2 = now + Duration::from_millis(16);
            let (k, pt) = p2_s[0].encode_plaintext(200, 40);
            assert!(rx.on_data_or_fec(wseq, k, &pt, 900, t_p2).delivered.is_empty());
            wseq += 1;

            let t_pli = t_p2 + Duration::from_millis(200);
            let m_exp = rx.maintenance_tick(t_pli);
            assert_eq!(m_exp.plis.len(), 1);

            // Dead old P-frame arrives partially while awaiting_keyframe == true -> MUST NOT enter
            // rx.frames and MUST produce ZERO NACKs even after reorder hold!
            let t_dead = t_pli + Duration::from_millis(10);
            for idx in [0usize, 2] {
                let (k, pt) = p_dead_s[idx].encode_plaintext(500 + idx as u32 * 10, 40);
                let a = rx.on_data_or_fec(wseq, k, &pt, 1180, t_dead);
                wseq += 1;
                assert!(a.delivered.is_empty());
                assert!(a.nacks.is_empty(), "dead P-frame must never trigger NACK");
            }
            assert!(!rx.frames.contains_key(&dead_frame_id));
            let m_dead = rx.maintenance_tick(t_dead + Duration::from_millis(20));
            assert!(
                m_dead.nacks.is_empty(),
                "maintenance_tick must emit zero NACKs for dropped dead P-frame"
            );

            // Recovery Keyframe K_rec loses shard 1; dead P-frame shard 1 also arrives late;
            // new-GOP P_new1 & P_new2 complete while K_rec waits 1 RTT for NACK.
            let t_k = t_dead + Duration::from_millis(30);
            let mut k_nacks = Vec::new();
            for shard in [&k_rec_s[0], &p_dead_s[1], &k_rec_s[2], &p_new1_s[0], &p_new2_s[0]] {
                let (k, pt) = shard.encode_plaintext(700, 40);
                let a = rx.on_data_or_fec(wseq, k, &pt, 1180, t_k);
                wseq += 1;
                assert!(a.delivered.is_empty());
                assert!(a.plis.is_empty(), "must not emit secondary PLI during IDR NACK recovery");
                for n in &a.nacks {
                    assert_eq!(n.frame_id, k_rec_frame_id, "only K_rec may be NACKed");
                }
                k_nacks.extend(a.nacks);
            }
            assert!(!k_nacks.is_empty(), "expected NACK for missing K_rec shard 1");

            // Deliver missing K_rec shard 1 -> exact delivery [K_rec, P_new1, P_new2]!
            let t_rec = t_k + Duration::from_millis(25);
            assert!(tx.on_nack(&k_nacks, t_rec));
            let retx = tx.retx_queue.pop_front().expect("K_rec retx shard");
            let (k, pt) = retx.encode_plaintext(900, 40);
            let a_rec = rx.on_data_or_fec(wseq, k, &pt, 1180, t_rec);
            assert!(a_rec.plis.is_empty());
            let delivered: Vec<Vec<u8>> = a_rec
                .delivered
                .into_iter()
                .map(|frame| match frame.item {
                    VideoChannelInbound::Proto(b) => b.to_vec(),
                    _ => panic!("expected Proto frame"),
                })
                .collect();
            assert_eq!(delivered, vec![k_rec, p_new1, p_new2]);
            assert_eq!(rx.buffered_bytes, 0);
        }
    }

    #[test]
    fn vrv1_fec_stats_reports_fec_saturated_at_rs10_2_only() {
        let now = Instant::now();
        let mut rx = RxEngine::new(now);

        rx.last_rx_fec_mode = FecMode::Bypass;
        let s_bypass = rx.take_interval_stats();
        assert_eq!(s_bypass.fec_mode, "bypass");
        assert!(!s_bypass.fec_saturated);

        rx.last_rx_fec_mode = FecMode::Rs10_1;
        let s_10_1 = rx.take_interval_stats();
        assert_eq!(s_10_1.fec_mode, "10:1");
        assert!(!s_10_1.fec_saturated);

        // Exercise the real TxEngine (Rs10_2) -> RxEngine::on_data_or_fec path with a 4 KB small
        // frame (actual_k = 4 <= 5), whose tail FEC shard carries effective_block_p == 1.
        // The tail FEC shard must NOT overwrite the session-level Rs10_2 carried by DATA shards.
        let mut tx = TxEngine::new(now, 20_000);
        tx.gcc.fec_mode = FecMode::Rs10_2;
        let payload = Bytes::from(vec![0xABu8; 4_096]);
        assert_eq!(
            tx.enqueue_frame(0, true, false, payload, now),
            VideoSendOutcome::Queued(4_096)
        );
        let mut shards = Vec::new();
        let mut t_tx = now;
        while tx.has_pending() {
            t_tx += Duration::from_millis(2);
            shards.extend(tx.pop_ready_batch(t_tx));
        }
        assert!(
            shards
                .iter()
                .any(|s| matches!(s, OutboundShard::Fec { fec_p: 1, .. })),
            "4 KB small frame at Rs10_2 must emit a truncated fec_p=1 tail FEC shard"
        );
        let mut rx_real = RxEngine::new(now);
        for (i, shard) in shards.into_iter().enumerate() {
            let (kind, pt) = shard.encode_plaintext((i as u32 + 1) * 1_000, 40);
            rx_real.on_data_or_fec((i + 1) as u64, kind, &pt, 1_180, t_tx);
        }
        let s_10_2 = rx_real.take_interval_stats();
        assert_eq!(s_10_2.fec_mode, "10:2");
        assert!(s_10_2.fec_saturated);
    }

    #[test]
    fn vrv1_gcc_recovers_after_overuse_without_pacer_backlog_and_does_not_inflate_fresh_static() {
        let now = Instant::now();
        let mut gcc = GccController::new(now, 50_000);
        assert_eq!(gcc.target_bitrate_kbps(), GCC_INITIAL_BITRATE_KBPS);

        // 1. Fresh uncongested static screen (app-limited, pacer_has_backlog == false):
        // must NEVER blindly inflate above GCC_INITIAL_BITRATE_KBPS.
        let mut t = now;
        let mut ts_us = 0u32;
        for _ in 0..10 {
            t += Duration::from_millis(250);
            ts_us = ts_us.wrapping_add(250_000);
            let fb = TwccFeedback {
                echo_tx_ts_us: ts_us,
                echo_hold_us: 1_000,
                queue_delay_us: 1_000,
                trend_slope_q16: 0,
                raw_loss_bps: 0,
                recv_bitrate_kbps: 2_400,
                rx_pkts_in_window: 12,
                fec_recovered_delta: 0,
            };
            gcc.on_twcc(t, ts_us.wrapping_add(40_000), fb, false);
        }
        assert_eq!(
            gcc.target_bitrate_kbps(),
            GCC_INITIAL_BITRATE_KBPS,
            "fresh static screen must not inflate above initial bitrate"
        );

        // 2. Transient congestion pushes target_bitrate_kbps down near ~2 Mbps.
        for _ in 0..4 {
            t += Duration::from_millis(220);
            ts_us = ts_us.wrapping_add(220_000);
            let overuse_fb = TwccFeedback {
                echo_tx_ts_us: ts_us,
                echo_hold_us: 1_000,
                queue_delay_us: 20_000,
                trend_slope_q16: (60.0 * 65_536.0) as i32,
                raw_loss_bps: 0,
                recv_bitrate_kbps: 2_000,
                rx_pkts_in_window: 12,
                fec_recovered_delta: 0,
            };
            gcc.on_twcc(t, ts_us.wrapping_add(80_000), overuse_fb, true);
        }
        assert!(
            gcc.target_bitrate_kbps() <= 2_000,
            "expected overuse to depress bitrate <= 2 Mbps, got {}",
            gcc.target_bitrate_kbps()
        );

        // 3. After congestion clears, light IDE typing (pacer_has_backlog == false) still
        // smoothly recovers target_bitrate_kbps back to GCC_INITIAL_BITRATE_KBPS and stops there.
        for _ in 0..25 {
            t += Duration::from_millis(250);
            ts_us = ts_us.wrapping_add(250_000);
            let clean_fb = TwccFeedback {
                echo_tx_ts_us: ts_us,
                echo_hold_us: 1_000,
                queue_delay_us: 1_000,
                trend_slope_q16: 0,
                raw_loss_bps: 0,
                recv_bitrate_kbps: 2_000,
                rx_pkts_in_window: 12,
                fec_recovered_delta: 0,
            };
            gcc.on_twcc(t, ts_us.wrapping_add(40_000), clean_fb, false);
        }
        assert_eq!(
            gcc.target_bitrate_kbps(),
            GCC_INITIAL_BITRATE_KBPS,
            "clean app-limited TWCC must recover depressed bitrate back to initial ceiling"
        );

        // 4. TxEngine remembers pacer throttling between TWCC samples even after draining.
        let mut tx = TxEngine::new(now, 20_000);
        assert!(!tx.take_backlog_since_twcc());
        assert_eq!(
            tx.enqueue_frame(0, false, false, Bytes::from(vec![7u8; 8_000]), now),
            VideoSendOutcome::Queued(8_000)
        );
        let mut t_tx = now;
        while tx.has_pending() {
            t_tx += Duration::from_millis(2);
            let _ = tx.pop_ready_batch(t_tx);
        }
        assert!(!tx.has_pending());
        assert!(
            tx.take_backlog_since_twcc(),
            "TxEngine must preserve backlog signal across interval until TWCC consumes it"
        );
        assert!(
            !tx.take_backlog_since_twcc(),
            "backlog latch must clear once consumed by TWCC"
        );
    }

    #[test]
    fn vrv1_twcc_long_idle_with_clock_drift_resets_owd_ring_and_buckets_without_false_gcc_cut() {
        let t0 = Instant::now();
        let mut twcc = TwccTracker::new(t0);
        let mut gcc = GccController::new(t0, 50_000);
        assert_eq!(gcc.target_bitrate_kbps(), GCC_INITIAL_BITRATE_KBPS);

        // Phase 1: 15s of active scrolling fills the 24-sample owd_ring and min buckets near 0 us.
        let mut seq = 1u64;
        for batch in 0..3u64 {
            let base = t0 + Duration::from_secs(batch * 5);
            for i in 0..12u64 {
                let rx_at = base + Duration::from_millis(i * 4);
                let tx_us = (batch * 5_000_000 + i * 4_000) as u32;
                twcc.observe_packet(seq, tx_us, 1_180, rx_at);
                seq += 1;
            }
            let fb = twcc
                .flush(base + Duration::from_millis(48))
                .expect("active batch should flush TWCC");
            assert_eq!(fb.queue_delay_us, 0);
        }

        // Phase 2: 5-minute static screen idle (0 packets) while +15 ms positive clock drift
        // accumulates between the two Macs (e.g., +50 ppm over 300s).
        let resume_at = t0 + Duration::from_secs(300);
        let drift_us: u32 = 15_000;
        let mut prev_bitrate = gcc.target_bitrate_kbps();

        // Phase 3: resume scrolling across both the first 10s window and the 10-20s rotation.
        for batch in 0..6u64 {
            // Batches 0..3 in [300s, 303s], batches 3..6 in [311s, 314s] (past 10s bucket flip).
            let batch_offset_ms = if batch < 3 {
                batch * 1_000
            } else {
                11_000 + (batch - 3) * 1_000
            };
            let base = resume_at + Duration::from_millis(batch_offset_ms);
            for i in 0..12u64 {
                let rx_at = base + Duration::from_millis(i * 4);
                let elapsed_us = rx_at.saturating_duration_since(t0).as_micros() as u32;
                // Receiver clock ran +15 ms ahead of sender clock -> rx_ts - tx_ts = +15_000 us.
                let tx_us = elapsed_us.wrapping_sub(drift_us);
                twcc.observe_packet(seq, tx_us, 1_180, rx_at);
                seq += 1;
            }
            let flush_at = base + Duration::from_millis(48);
            let fb = twcc
                .flush(flush_at)
                .expect("post-idle batch should flush TWCC");
            assert_eq!(
                fb.queue_delay_us, 0,
                "post-idle batch {batch} must not report stale clock-drift queue_delay"
            );
            let sender_now_us = fb.echo_tx_ts_us.wrapping_add(40_000);
            gcc.on_twcc(flush_at, sender_now_us, fb, true);
            assert!(
                gcc.target_bitrate_kbps() >= prev_bitrate,
                "GCC must not falsely cut bitrate after idle clock drift (batch {batch}: {} -> {})",
                prev_bitrate,
                gcc.target_bitrate_kbps()
            );
            prev_bitrate = gcc.target_bitrate_kbps();
        }
    }

    #[test]
    fn vrv1_gcc_overuse_cuts_fast_and_ignores_flat_random_loss() {
        let now = Instant::now();
        let mut gcc = GccController::new(now, 50_000);
        assert_eq!(gcc.target_bitrate_kbps(), GCC_INITIAL_BITRATE_KBPS);

        // Random 5% loss (500 bps) with flat 1ms queue delay MUST NOT collapse bitrate!
        let mut t = now;
        for i in 1..=6 {
            t += Duration::from_millis(60);
            let fb = TwccFeedback {
                echo_tx_ts_us: i * 60_000,
                echo_hold_us: 1_000,
                queue_delay_us: 1_500,
                trend_slope_q16: 0,
                raw_loss_bps: 500,
                recv_bitrate_kbps: 10_000,
                rx_pkts_in_window: 24,
                fec_recovered_delta: 1,
            };
            gcc.on_twcc(t, i * 60_000 + 80_000, fb, true);
        }
        assert!(
            gcc.target_bitrate_kbps() >= GCC_INITIAL_BITRATE_KBPS,
            "5% random loss with flat OWD must not crush bitrate, got {}",
            gcc.target_bitrate_kbps()
        );
        assert_eq!(gcc.fec_mode(), FecMode::Rs10_2);

        // Now inject rising queue delay (18ms + positive slope) at 8 Mbps delivery -> cuts immediately!
        t += Duration::from_millis(60);
        let overuse_fb = TwccFeedback {
            echo_tx_ts_us: 420_000,
            echo_hold_us: 1_000,
            queue_delay_us: 18_000,
            trend_slope_q16: (80.0 * 65_536.0) as i32,
            raw_loss_bps: 50,
            recv_bitrate_kbps: 8_000,
            rx_pkts_in_window: 24,
            fec_recovered_delta: 0,
        };
        let upd = gcc.on_twcc(t, 420_000 + 80_000, overuse_fb, true);
        assert!(upd.is_some());
        assert!(
            gcc.target_bitrate_kbps() < 8_000,
            "overuse must cut below delivery rate, got {}",
            gcc.target_bitrate_kbps()
        );
        assert!(gcc.pacing_rate_kbps() < gcc.target_bitrate_kbps());
    }

    #[test]
    fn vrv1_gcc_wifi_156ms_jitter_and_app_limited_typing_do_not_collapse_bitrate() {
        let now = Instant::now();
        let mut gcc = GccController::new(now, 30_000);
        let mut t = now;
        let mut ts_us = 0u32;

        // 1. Real 156ms RTT Wi-Fi IDE typing / reading (0% loss, sparse 300-1200 kbps windows,
        // correlated 6-14ms empty-queue Wi-Fi OWD wander, occasionally latching pacer_has_backlog).
        for i in 0..24u32 {
            t += Duration::from_millis(100);
            ts_us = ts_us.wrapping_add(100_000);
            let wifi_jitter_us = 6_000 + ((i % 5) * 2_000); // 6ms..14ms
            let fb = TwccFeedback {
                echo_tx_ts_us: ts_us,
                echo_hold_us: 1_000,
                queue_delay_us: wifi_jitter_us,
                trend_slope_q16: 0,
                raw_loss_bps: 0,
                recv_bitrate_kbps: if i % 3 == 0 { 1_100 } else { 350 },
                rx_pkts_in_window: 12,
                fec_recovered_delta: 0,
            };
            gcc.on_twcc(t, ts_us.wrapping_add(157_000), fb, i % 3 == 0);
        }
        assert!(
            gcc.target_bitrate_kbps() >= GCC_INITIAL_BITRATE_KBPS,
            "156ms Wi-Fi jitter on app-limited IDE traffic must never crush bitrate below {} kbps, got {}",
            GCC_INITIAL_BITRATE_KBPS,
            gcc.target_bitrate_kbps()
        );

        // 2. Active scrolling on the same healthy 156ms Wi-Fi link with 0% loss and 8-12ms
        // ambient Wi-Fi OWD must ramp upward instead of collapsing to 1 Mbps.
        for i in 0..16u32 {
            t += Duration::from_millis(160);
            ts_us = ts_us.wrapping_add(160_000);
            let wifi_owd_us = 8_000 + ((i % 3) * 2_000); // 8ms..12ms flat jitter
            let fb = TwccFeedback {
                echo_tx_ts_us: ts_us,
                echo_hold_us: 1_000,
                queue_delay_us: wifi_owd_us,
                trend_slope_q16: 0,
                raw_loss_bps: 0,
                recv_bitrate_kbps: 10_000,
                rx_pkts_in_window: 12,
                fec_recovered_delta: 0,
            };
            gcc.on_twcc(t, ts_us.wrapping_add(157_000), fb, true);
        }
        let ramped = gcc.target_bitrate_kbps();
        assert!(
            ramped > GCC_INITIAL_BITRATE_KBPS,
            "healthy 156ms Wi-Fi scrolling must probe above {} kbps, got {}",
            GCC_INITIAL_BITRATE_KBPS,
            ramped
        );

        // 3. Genuine rising queue congestion (+28ms OWD, +90 ms/s slope) still cuts cleanly
        // without collapsing >35% in a single tick.
        t += Duration::from_millis(160);
        ts_us = ts_us.wrapping_add(160_000);
        let real_overuse = TwccFeedback {
            echo_tx_ts_us: ts_us,
            echo_hold_us: 1_000,
            queue_delay_us: 35_000,
            trend_slope_q16: (90.0 * 65_536.0) as i32,
            raw_loss_bps: 0,
            recv_bitrate_kbps: 6_000,
            rx_pkts_in_window: 12,
            fec_recovered_delta: 0,
        };
        let upd = gcc.on_twcc(t, ts_us.wrapping_add(190_000), real_overuse, true);
        assert!(upd.is_some());
        assert!(gcc.target_bitrate_kbps() < ramped);
        assert!(
            gcc.target_bitrate_kbps() >= ((ramped as f64) * 0.49) as u32,
            "single overuse cut must be bounded: {} -> {}",
            ramped,
            gcc.target_bitrate_kbps()
        );
    }

    #[test]
    fn vrv1_rx_idle_awaiting_keyframe_retries_pli_with_backoff_and_stops_on_keyframe() {
        let t0 = Instant::now();
        let mut tx = TxEngine::new(t0, 50_000);
        tx.gcc.fec_mode = FecMode::Bypass;

        let mut pop_frame = |is_key: bool, fill: u8| {
            assert!(matches!(
                tx.enqueue_frame(0, is_key, false, Bytes::from(vec![fill; 800]), t0),
                VideoSendOutcome::Queued(_)
            ));
            let shards: Vec<_> = tx.data_queue.drain(..).collect();
            assert_eq!(shards.len(), 1);
            shards.into_iter().next().expect("single shard")
        };

        let k0 = pop_frame(true, 0x10);
        let _p1_lost = pop_frame(false, 0x11);
        let p2_gap = pop_frame(false, 0x12);
        let k3_recover = pop_frame(true, 0x13);

        let mut rx = RxEngine::new(t0);
        let (k, pt) = k0.encode_plaintext(100, 40);
        assert_eq!(rx.on_data_or_fec(1, k, &pt, 900, t0).delivered.len(), 1);

        // Missing P1 creates a gap; P2 arrives at t0 + 16ms.
        let t_p2 = t0 + Duration::from_millis(16);
        let (k, pt) = p2_gap.encode_plaintext(200, 40);
        assert!(rx.on_data_or_fec(2, k, &pt, 900, t_p2).delivered.is_empty());

        // Gap timeout (srtt=40ms -> 180ms) fires at t_gap -> initial PLI, awaiting_keyframe=true.
        let t_gap = t_p2 + Duration::from_millis(200);
        let m0 = rx.maintenance_tick(t_gap);
        assert_eq!(m0.plis, vec![(0, p2_gap.frame_id())]);
        assert!(rx.gop_by_display[&0].awaiting_keyframe);
        assert_eq!(rx.gop_by_display[&0].idle_pli_retries, 0);

        // Completely static screen (zero packets arrive):
        // Backoff schedule with srtt=40ms -> base=500ms -> 500ms, 1000ms, 2000ms, 2000ms...
        assert!(rx
            .maintenance_tick(t_gap + Duration::from_millis(499))
            .plis
            .is_empty());

        let t_r1 = t_gap + Duration::from_millis(500);
        assert_eq!(rx.maintenance_tick(t_r1).plis, vec![(0, 0)]);
        assert_eq!(rx.gop_by_display[&0].idle_pli_retries, 1);

        assert!(rx
            .maintenance_tick(t_r1 + Duration::from_millis(999))
            .plis
            .is_empty());

        let t_r2 = t_r1 + Duration::from_millis(1_000);
        assert_eq!(rx.maintenance_tick(t_r2).plis, vec![(0, 0)]);
        assert_eq!(rx.gop_by_display[&0].idle_pli_retries, 2);

        assert!(rx
            .maintenance_tick(t_r2 + Duration::from_millis(1_999))
            .plis
            .is_empty());

        let t_r3 = t_r2 + Duration::from_millis(2_000);
        assert_eq!(rx.maintenance_tick(t_r3).plis, vec![(0, 0)]);
        assert_eq!(rx.gop_by_display[&0].idle_pli_retries, 3);

        // Capped at 2_000ms for subsequent retries.
        let t_r4 = t_r3 + Duration::from_millis(2_000);
        assert_eq!(rx.maintenance_tick(t_r4).plis, vec![(0, 0)]);

        // Recovery keyframe arrives -> clears awaiting_keyframe & idle_pli_retries, stops PLIs.
        let t_k3 = t_r4 + Duration::from_millis(50);
        let (k, pt) = k3_recover.encode_plaintext(900, 40);
        let a_k3 = rx.on_data_or_fec(3, k, &pt, 900, t_k3);
        assert_eq!(a_k3.delivered.len(), 1);
        assert!(!rx.gop_by_display[&0].awaiting_keyframe);
        assert_eq!(rx.gop_by_display[&0].idle_pli_retries, 0);
        assert!(rx
            .maintenance_tick(t_k3 + Duration::from_secs(5))
            .plis
            .is_empty());
    }

    #[test]
    fn vrv1_rx_dynamic_hard_cap_protects_active_large_keyframe_and_expires_stalled() {
        let t0 = Instant::now();
        let mut tx = TxEngine::new(t0, 50_000);
        tx.gcc.fec_mode = FecMode::Bypass;

        // 250 KB keyframe (~220 shards): at GCC_MIN_BITRATE_KBPS (1 Mbps = 125 B/ms),
        // transmission takes ~2000ms, well beyond the old fixed 1200ms hard cap.
        let payload = vec![0x5Au8; 250_000];
        assert_eq!(
            tx.enqueue_frame(0, true, false, Bytes::from(payload.clone()), t0),
            VideoSendOutcome::Queued(payload.len())
        );
        let shards: Vec<_> = tx.data_queue.drain(..).collect();
        let fid = shards[0].frame_id();
        assert!(shards.len() >= 215);

        let mut rx = RxEngine::new(t0);
        rx.srtt_ms_estimate = 50.0;
        let mut wseq = 1u64;
        let mut now = t0;

        // Stream shards steadily at 8ms/shard (~1.76s total > 1200ms): must NOT be killed mid-flight!
        let mut delivered_payload = None;
        for (idx, shard) in shards.into_iter().enumerate() {
            let (k, pt) = shard.encode_plaintext((idx as u32 + 1) * 8_000, 50);
            let actions = rx.on_data_or_fec(wseq, k, &pt, 1_180, now);
            wseq += 1;
            if let Some(frame) = actions.delivered.into_iter().next() {
                if let VideoChannelInbound::Proto(b) = frame.item {
                    delivered_payload = Some(b);
                }
            }
            if idx + 1 < 215 {
                let maint = rx.maintenance_tick(now);
                assert!(
                    maint.plis.is_empty(),
                    "actively streaming 250KB keyframe must not expire at {}ms (shard {idx})",
                    now.saturating_duration_since(t0).as_millis()
                );
                assert!(rx.frames.contains_key(&fid));
            }
            now += Duration::from_millis(8);
        }
        assert!(
            now.saturating_duration_since(t0) > Duration::from_millis(1_500),
            "test must span past the old 1200ms hard cap"
        );
        let got = delivered_payload.expect("250KB keyframe must complete cleanly past 1200ms");
        assert_eq!(got.as_ref(), payload.as_slice());

        // Now start a second 250KB keyframe and stall after shard 0 -> must still expire fast
        // once idle_age >= reassembly_timeout (270ms at srtt=50ms).
        assert_eq!(
            tx.enqueue_frame(0, true, false, Bytes::from(payload), now),
            VideoSendOutcome::Queued(250_000)
        );
        let stalled_shards: Vec<_> = tx.data_queue.drain(..).collect();
        let stalled_fid = stalled_shards[0].frame_id();
        let (k, pt) = stalled_shards[0].encode_plaintext(999_000, 50);
        let _ = rx.on_data_or_fec(wseq, k, &pt, 1_180, now);
        assert!(rx.frames.contains_key(&stalled_fid));

        let m_stalled = rx.maintenance_tick(now + Duration::from_millis(350));
        assert!(!rx.frames.contains_key(&stalled_fid));
        assert_eq!(m_stalled.plis, vec![(0, stalled_fid)]);
    }

    #[test]
    fn vrv1_inbound_full_drop_marks_awaiting_keyframe_clears_ready_and_emits_pli() {
        let now = Instant::now();
        let (inbound_tx, _inbound_rx) = mpsc::channel(1);
        inbound_tx
            .try_send(VideoChannelInbound::Proto(Bytes::from_static(b"occupy")))
            .expect("fill channel");

        let rx_engine = Mutex::new(RxEngine::new(now));
        {
            let mut rx = rx_engine.lock().unwrap_or_else(|e| e.into_inner());
            let st = rx.gop_by_display.entry(0).or_default();
            st.awaiting_keyframe = false;
            st.last_delivered_seq = Some(10);
            let stashed = Bytes::from(vec![0xCCu8; 64]);
            st.ready_frames.insert(12, (99, stashed.clone()));
            st.ready_bytes = stashed.len();
            st.gap_since = Some(now);
            rx.buffered_bytes = stashed.len();
        }

        let mut plis = Vec::new();
        deliver_inbound_or_recover(
            &inbound_tx,
            &rx_engine,
            vec![DeliveredFrame {
                display_id: 0,
                item: VideoChannelInbound::Proto(Bytes::from_static(b"overflow")),
            }],
            &mut plis,
            now,
        );

        assert_eq!(plis, vec![(0, 0)]);
        let rx = rx_engine.lock().unwrap_or_else(|e| e.into_inner());
        let st = rx.gop_by_display.get(&0).expect("display 0 state");
        assert!(st.awaiting_keyframe);
        assert!(st.ready_frames.is_empty());
        assert_eq!(st.ready_bytes, 0);
        assert!(st.gap_since.is_none());
        assert_eq!(rx.buffered_bytes, 0);
    }

    #[tokio::test]
    async fn vrv1_event_rx_prioritizes_pli_over_gcc_and_delivers_latest_bitrate() {
        let (pli_tx, pli_rx) = mpsc::channel(PLI_EVENT_CHANNEL_CAP);
        let (gcc_tx, gcc_rx) = watch::channel(None);
        let mut ev_rx = VideoChannelEventRx::new(pli_rx, gcc_rx);

        // Flood 100 rapid GCC bitrate updates + 1 critical PLI before consumer polls.
        for i in 0..100u32 {
            gcc_tx.send_replace(Some(1_000 + i * 100));
        }
        pli_tx.try_send(3).expect("pli_tx must never be full");

        // PLI must always be delivered first (strict priority).
        assert_eq!(
            ev_rx.recv().await,
            Some(VideoChannelEvent::Pli { display_id: 3 })
        );
        // Latest GCC bitrate update wins without intermediate queue buildup.
        assert_eq!(
            ev_rx.recv().await,
            Some(VideoChannelEvent::GccBitrateUpdate {
                target_bitrate_kbps: 10_900,
            })
        );

        // Closing pli_tx alone must not close or busy-spin VideoChannelEventRx while gcc_tx lives.
        drop(pli_tx);
        gcc_tx.send_replace(Some(15_000));
        assert_eq!(
            ev_rx.recv().await,
            Some(VideoChannelEvent::GccBitrateUpdate {
                target_bitrate_kbps: 15_000,
            })
        );

        // Closing both senders terminates cleanly with None.
        drop(gcc_tx);
        assert_eq!(ev_rx.recv().await, None);
    }
}
