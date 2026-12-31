use base::message_proto::{key_event, message, Message};
use hbb_common::{
    log,
    protobuf::Message as ProtoMessage,
    sodiumoxide::crypto::secretbox,
    tokio::{
        self,
        net::UdpSocket,
        sync::mpsc,
        time::{self, Duration, Instant},
    },
};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, HashMap, VecDeque},
    fmt,
    sync::{
        atomic::{compiler_fence, AtomicBool, AtomicU32, Ordering},
        Arc, Mutex,
    },
    time::{Duration as StdDuration, Instant as StdInstant},
};

pub const VRI1_MAGIC: &[u8; 4] = b"VRI1";
pub const VRI1_HDR_LEN: usize = 17; // magic(4) + session_tag(4) + seq(8) + kind(1)
pub const VRI1_KIND_MOUSE_MOVE: u8 = 1;
pub const VRI1_KIND_RELIABLE_INPUT: u8 = 2;
pub const VRI1_KIND_TEST_DELAY: u8 = 3;
pub const VRI1_KIND_INPUT_ACK: u8 = 4;

pub const VRI1_MAX_PAYLOAD_LEN: usize = 512;
pub const VRI1_RELIABLE_SEQ_LEN: usize = 8;
pub const VRI1_MAX_PACKET_LEN: usize =
    VRI1_HDR_LEN + secretbox::MACBYTES + 1 + VRI1_RELIABLE_SEQ_LEN + VRI1_MAX_PAYLOAD_LEN; // 554
pub const MAX_REORDER_BUF_LEN: usize = 32;
pub const REORDER_HOLD_TIMEOUT: StdDuration = StdDuration::from_millis(50);

const DOMAIN_C2S_KEY: &[u8] = b"vr-vri1-c2s-key-v1\0";
const DOMAIN_S2C_KEY: &[u8] = b"vr-vri1-s2c-key-v1\0";
const DOMAIN_SESSION_TAG: &[u8] = b"vr-vri1-tag-v1\0";
const DOMAIN_C2S_NONCE: &[u8] = b"vr-vri1-c2s-nonce-v1\0";
const DOMAIN_S2C_NONCE: &[u8] = b"vr-vri1-s2c-nonce-v1\0";

const RETRY_FIRST_DELAY: Duration = Duration::from_millis(10);
const RETRY_RELEASE_DELAY: Duration = Duration::from_millis(35);
const ACK_FALLBACK_GRACE: Duration = Duration::from_millis(80);
const ACK_FALLBACK_GRACE_MAX: Duration = Duration::from_millis(500);
const RTT_SAFETY_MARGIN: Duration = Duration::from_millis(20);
const MAX_RTT_SAMPLE: Duration = Duration::from_secs(1);
const VRI1_BLACKHOLE_THRESHOLD: u32 = 3;
const MAX_PENDING_RETRIES: usize = 64;
const MAX_RECENT_SENT_TIMES: usize = 64;
const RETRY_CMD_CHANNEL_CAP: usize = 128;
const INBOUND_MSG_CHANNEL_CAP: usize = 256;
const FALLBACK_MSG_CHANNEL_CAP: usize = 64;
const MAX_TRACKED_PRESS_TARGETS: usize = 256;
const VRI1_FALLBACK_LOG_INTERVAL: StdDuration = StdDuration::from_secs(5);

#[inline]
fn zeroize_bytes(buf: &mut [u8]) {
    for b in buf.iter_mut() {
        unsafe {
            std::ptr::write_volatile(b, 0);
        }
    }
    compiler_fence(Ordering::SeqCst);
}

/// Ephemeral handshake key material extracted from `secure_connection` / `identity_handshake`
/// solely to derive directional `VRI1` keys. Zeroized on `Drop`.
pub struct FastInputKeyMaterial {
    master_key: [u8; 32],
    initiator_pk: [u8; 32],
    responder_pk: [u8; 32],
}

impl FastInputKeyMaterial {
    pub fn from_handshake(
        key: &secretbox::Key,
        initiator_pk: &[u8],
        responder_pk: &[u8],
    ) -> Option<Self> {
        let init: [u8; 32] = initiator_pk.try_into().ok()?;
        let resp: [u8; 32] = responder_pk.try_into().ok()?;
        Some(Self {
            master_key: key.0,
            initiator_pk: init,
            responder_pk: resp,
        })
    }

    pub(crate) fn derive_32(&self, domain: &[u8]) -> [u8; 32] {
        let mut hasher = Sha256::new();
        hasher.update(domain);
        hasher.update(self.master_key);
        hasher.update(self.initiator_pk);
        hasher.update(self.responder_pk);
        let digest = hasher.finalize();
        let mut out = [0u8; 32];
        out.copy_from_slice(&digest);
        out
    }
}

impl fmt::Debug for FastInputKeyMaterial {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("FastInputKeyMaterial([redacted])")
    }
}

impl Drop for FastInputKeyMaterial {
    fn drop(&mut self) {
        zeroize_bytes(&mut self.master_key);
        zeroize_bytes(&mut self.initiator_pk);
        zeroize_bytes(&mut self.responder_pk);
    }
}

/// 64-bit sliding anti-replay window. Callers MUST pre-check with `would_accept(seq)` before
/// AEAD decryption and only invoke `commit(seq)` AFTER AEAD verification succeeds.
#[derive(Debug, Default)]
pub struct ReplayWindow {
    max_seq: u64,
    bitmap: u64,
}

impl ReplayWindow {
    pub fn would_accept(&self, seq: u64) -> bool {
        if seq == 0 {
            return false;
        }
        if self.max_seq == 0 || seq > self.max_seq {
            return true;
        }
        let diff = self.max_seq - seq;
        if diff >= 64 {
            return false;
        }
        (self.bitmap & (1u64 << diff)) == 0
    }

    pub fn commit(&mut self, seq: u64) {
        if seq == 0 {
            return;
        }
        if self.max_seq == 0 {
            self.max_seq = seq;
            self.bitmap = 1;
            return;
        }
        if seq > self.max_seq {
            let shift = seq - self.max_seq;
            self.bitmap = if shift >= 64 {
                1
            } else {
                (self.bitmap << shift) | 1
            };
            self.max_seq = seq;
        } else {
            let diff = self.max_seq - seq;
            if diff < 64 {
                self.bitmap |= 1u64 << diff;
            }
        }
    }

    #[cfg(test)]
    pub fn max_seq(&self) -> u64 {
        self.max_seq
    }
}

#[inline]
fn make_nonce(prefix: &[u8; 16], seq: u64) -> secretbox::Nonce {
    let mut bytes = [0u8; secretbox::NONCEBYTES];
    bytes[..16].copy_from_slice(prefix);
    bytes[16..24].copy_from_slice(&seq.to_be_bytes());
    secretbox::Nonce(bytes)
}

#[inline]
pub fn is_vri1_packet(buf: &[u8]) -> bool {
    buf.len() >= 4 && &buf[0..4] == VRI1_MAGIC
}

/// Classifies an outbound RustDesk `Message` for the `VRI1` fast-input channel.
/// Returns `Some((kind, is_release_event))` or `None` for non-fast-path messages.
pub fn classify_fast_input(msg: &Message) -> Option<(u8, bool)> {
    match msg.union.as_ref()? {
        message::Union::MouseEvent(me) => {
            let mouse_type = me.mask & crate::common::input::MOUSE_TYPE_MASK;
            if mouse_type == crate::common::input::MOUSE_TYPE_MOVE
                || mouse_type == crate::common::input::MOUSE_TYPE_KVM_RELATIVE
            {
                Some((VRI1_KIND_MOUSE_MOVE, false))
            } else {
                let is_release = mouse_type == crate::common::input::MOUSE_TYPE_UP
                    || (mouse_type == crate::common::input::MOUSE_TYPE_TRACKPAD
                        && matches!(
                            (me.mask >> crate::common::input::MOUSE_SCROLL_PHASE_SHIFT)
                                & crate::common::input::MOUSE_SCROLL_PHASE_MASK,
                            crate::common::input::MOUSE_SCROLL_PHASE_ENDED
                                | crate::common::input::MOUSE_SCROLL_PHASE_MOMENTUM_END
                        ));
                Some((VRI1_KIND_RELIABLE_INPUT, is_release))
            }
        }
        message::Union::KeyEvent(ke) => {
            let is_release = !ke.down && !ke.press;
            Some((VRI1_KIND_RELIABLE_INPUT, is_release))
        }
        message::Union::TestDelay(_) => Some((VRI1_KIND_TEST_DELAY, false)),
        _ => None,
    }
}

/// Lightweight logical target identifier used to prevent stale release fallbacks
/// from clobbering a newer press/began event on the same mouse button, key, or scroll gesture.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
enum ReleaseTarget {
    MouseButton(i32),
    TrackpadScroll,
    TrackpadMomentum,
    KeyControl(i32),
    KeyChr(u32),
    KeyUnicode(u32),
    KeyWin2Win(u32),
    KeySeq(String),
    KeyUnknown,
}

fn key_event_target(ke: &base::message_proto::KeyEvent) -> ReleaseTarget {
    match ke.union.as_ref() {
        Some(key_event::Union::ControlKey(ck)) => ReleaseTarget::KeyControl(ck.value()),
        Some(key_event::Union::Chr(v)) => ReleaseTarget::KeyChr(*v),
        Some(key_event::Union::Unicode(v)) => ReleaseTarget::KeyUnicode(*v),
        Some(key_event::Union::Win2winHotkey(v)) => ReleaseTarget::KeyWin2Win(*v),
        Some(key_event::Union::Seq(s)) => ReleaseTarget::KeySeq(s.clone()),
        _ => ReleaseTarget::KeyUnknown,
    }
}

fn extract_release_target(msg: &Message) -> Option<ReleaseTarget> {
    match msg.union.as_ref()? {
        message::Union::MouseEvent(me) => {
            let mouse_type = me.mask & crate::common::input::MOUSE_TYPE_MASK;
            if mouse_type == crate::common::input::MOUSE_TYPE_UP {
                let button = (me.mask >> 3) & 0x1f;
                Some(ReleaseTarget::MouseButton(button))
            } else if mouse_type == crate::common::input::MOUSE_TYPE_TRACKPAD {
                let phase = (me.mask >> crate::common::input::MOUSE_SCROLL_PHASE_SHIFT)
                    & crate::common::input::MOUSE_SCROLL_PHASE_MASK;
                match phase {
                    crate::common::input::MOUSE_SCROLL_PHASE_ENDED => {
                        Some(ReleaseTarget::TrackpadScroll)
                    }
                    crate::common::input::MOUSE_SCROLL_PHASE_MOMENTUM_END => {
                        Some(ReleaseTarget::TrackpadMomentum)
                    }
                    _ => None,
                }
            } else {
                None
            }
        }
        message::Union::KeyEvent(ke) if !ke.down && !ke.press => Some(key_event_target(ke)),
        _ => None,
    }
}

fn extract_press_targets(msg: &Message) -> Option<(ReleaseTarget, Option<ReleaseTarget>)> {
    match msg.union.as_ref()? {
        message::Union::MouseEvent(me) => {
            let mouse_type = me.mask & crate::common::input::MOUSE_TYPE_MASK;
            if mouse_type == crate::common::input::MOUSE_TYPE_DOWN {
                let button = (me.mask >> 3) & 0x1f;
                Some((ReleaseTarget::MouseButton(button), None))
            } else if mouse_type == crate::common::input::MOUSE_TYPE_TRACKPAD {
                let phase = (me.mask >> crate::common::input::MOUSE_SCROLL_PHASE_SHIFT)
                    & crate::common::input::MOUSE_SCROLL_PHASE_MASK;
                match phase {
                    crate::common::input::MOUSE_SCROLL_PHASE_BEGAN => Some((
                        ReleaseTarget::TrackpadScroll,
                        Some(ReleaseTarget::TrackpadMomentum),
                    )),
                    crate::common::input::MOUSE_SCROLL_PHASE_MOMENTUM_BEGIN => {
                        Some((ReleaseTarget::TrackpadMomentum, None))
                    }
                    _ => None,
                }
            } else {
                None
            }
        }
        message::Union::KeyEvent(ke) if ke.down => Some((key_event_target(ke), None)),
        _ => None,
    }
}

fn record_press_target(map: &mut HashMap<ReleaseTarget, u64>, target: ReleaseTarget, seq: u64) {
    if let Some(existing) = map.get_mut(&target) {
        if seq > *existing {
            *existing = seq;
        }
        return;
    }
    if map.len() >= MAX_TRACKED_PRESS_TARGETS {
        if let Some(oldest_key) = map
            .iter()
            .min_by_key(|(_, &v)| v)
            .map(|(k, _)| k.clone())
        {
            map.remove(&oldest_key);
        }
    }
    map.insert(target, seq);
}

fn record_press_targets(
    last_press_seq: &Mutex<HashMap<ReleaseTarget, u64>>,
    targets: (ReleaseTarget, Option<ReleaseTarget>),
    seq: u64,
) {
    let mut map = last_press_seq.lock().unwrap_or_else(|e| e.into_inner());
    record_press_target(&mut map, targets.0, seq);
    if let Some(second) = targets.1 {
        record_press_target(&mut map, second, seq);
    }
}

fn should_emit_release_fallback(
    release_seq: u64,
    target: &ReleaseTarget,
    last_press_seq: &Mutex<HashMap<ReleaseTarget, u64>>,
) -> bool {
    let map = last_press_seq.lock().unwrap_or_else(|e| e.into_inner());
    let latest_press = map.get(target).copied().unwrap_or(0);
    release_seq > latest_press
}

pub struct FastInputTx {
    tx_key: secretbox::Key,
    tx_nonce_prefix: [u8; 16],
    session_tag: [u8; 4],
    next_seq: u64,
    next_rseq: u64,
    deactivated: bool,
}

impl FastInputTx {
    fn new(key_mat: &FastInputKeyMaterial, is_initiator: bool) -> Self {
        let mut tag_full = key_mat.derive_32(DOMAIN_SESSION_TAG);
        let mut session_tag = [0u8; 4];
        session_tag.copy_from_slice(&tag_full[..4]);
        zeroize_bytes(&mut tag_full);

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
            next_rseq: 1,
            deactivated: false,
        }
    }

    pub fn seal_payload(&mut self, kind: u8, payload: &[u8]) -> Option<(u64, Vec<u8>)> {
        if self.deactivated || payload.len() > VRI1_MAX_PAYLOAD_LEN {
            return None;
        }
        if !(VRI1_KIND_MOUSE_MOVE..=VRI1_KIND_INPUT_ACK).contains(&kind) {
            return None;
        }
        let seq = self.next_seq;
        // Fail-closed on sequence overflow so no nonce can ever be reused.
        let next_seq = seq.checked_add(1)?;

        let rseq_opt = if kind == VRI1_KIND_RELIABLE_INPUT {
            let rseq = self.next_rseq;
            let next_rseq = rseq.checked_add(1)?;
            self.next_rseq = next_rseq;
            Some(rseq)
        } else {
            None
        };
        self.next_seq = next_seq;

        let extra = if rseq_opt.is_some() {
            VRI1_RELIABLE_SEQ_LEN
        } else {
            0
        };
        let mut plaintext = Vec::with_capacity(1 + extra + payload.len());
        plaintext.push(kind);
        if let Some(rseq) = rseq_opt {
            plaintext.extend_from_slice(&rseq.to_be_bytes());
        }
        plaintext.extend_from_slice(payload);

        let nonce = make_nonce(&self.tx_nonce_prefix, seq);
        let ciphertext = secretbox::seal(&plaintext, &nonce, &self.tx_key);

        let mut pkt = Vec::with_capacity(VRI1_HDR_LEN + ciphertext.len());
        pkt.extend_from_slice(VRI1_MAGIC);
        pkt.extend_from_slice(&self.session_tag);
        pkt.extend_from_slice(&seq.to_be_bytes());
        pkt.push(kind);
        pkt.extend_from_slice(&ciphertext);
        Some((seq, pkt))
    }

    pub fn seal_ack(&mut self, ack_seq: u64) -> Option<Vec<u8>> {
        self.seal_payload(VRI1_KIND_INPUT_ACK, &ack_seq.to_be_bytes())
            .map(|(_, pkt)| pkt)
    }

    fn zeroize_and_deactivate(&mut self) {
        self.deactivated = true;
        zeroize_bytes(&mut self.tx_key.0);
        zeroize_bytes(&mut self.tx_nonce_prefix);
        zeroize_bytes(&mut self.session_tag);
    }
}

impl Drop for FastInputTx {
    fn drop(&mut self) {
        self.zeroize_and_deactivate();
    }
}

#[derive(Debug, PartialEq)]
pub enum DecryptedFastInput {
    MouseMove { seq: u64, payload: Vec<u8> },
    ReliableInput { seq: u64, rseq: u64, payload: Vec<u8> },
    TestDelay { seq: u64, payload: Vec<u8> },
    InputAck { ack_seq: u64 },
}

pub struct FastInputRx {
    rx_key: secretbox::Key,
    rx_nonce_prefix: [u8; 16],
    session_tag: [u8; 4],
    replay_window: ReplayWindow,
    last_mouse_move_seq: u64,
    expected_rseq: u64,
    reorder_buf: BTreeMap<u64, (Message, StdInstant)>,
    deactivated: bool,
}

impl FastInputRx {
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
            last_mouse_move_seq: 0,
            expected_rseq: 1,
            reorder_buf: BTreeMap::new(),
            deactivated: false,
        }
    }

    pub fn open_packet(&mut self, pkt: &[u8]) -> Option<DecryptedFastInput> {
        if self.deactivated
            || pkt.len() < VRI1_HDR_LEN + secretbox::MACBYTES + 1
            || pkt.len() > VRI1_MAX_PACKET_LEN
            || &pkt[0..4] != VRI1_MAGIC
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
        if !(VRI1_KIND_MOUSE_MOVE..=VRI1_KIND_INPUT_ACK).contains(&wire_kind) {
            return None;
        }
        // Pre-check replay window WITHOUT mutating state before AEAD authentication succeeds.
        if !self.replay_window.would_accept(seq) {
            return None;
        }

        let nonce = make_nonce(&self.rx_nonce_prefix, seq);
        let plaintext = secretbox::open(&pkt[VRI1_HDR_LEN..], &nonce, &self.rx_key).ok()?;
        if plaintext.is_empty() || plaintext[0] != wire_kind {
            return None;
        }

        // Only advance replay window after AEAD verification and kind binding both pass!
        self.replay_window.commit(seq);

        let payload = &plaintext[1..];
        match wire_kind {
            VRI1_KIND_MOUSE_MOVE => {
                if seq <= self.last_mouse_move_seq {
                    return None;
                }
                self.last_mouse_move_seq = seq;
                Some(DecryptedFastInput::MouseMove {
                    seq,
                    payload: payload.to_vec(),
                })
            }
            VRI1_KIND_RELIABLE_INPUT => {
                if payload.len() < VRI1_RELIABLE_SEQ_LEN {
                    return None;
                }
                let rseq = u64::from_be_bytes([
                    payload[0], payload[1], payload[2], payload[3], payload[4], payload[5],
                    payload[6], payload[7],
                ]);
                if rseq == 0 {
                    return None;
                }
                Some(DecryptedFastInput::ReliableInput {
                    seq,
                    rseq,
                    payload: payload[VRI1_RELIABLE_SEQ_LEN..].to_vec(),
                })
            }
            VRI1_KIND_TEST_DELAY => Some(DecryptedFastInput::TestDelay {
                seq,
                payload: payload.to_vec(),
            }),
            VRI1_KIND_INPUT_ACK => {
                if payload.len() != 8 {
                    return None;
                }
                let ack_seq = u64::from_be_bytes([
                    payload[0], payload[1], payload[2], payload[3], payload[4], payload[5],
                    payload[6], payload[7],
                ]);
                Some(DecryptedFastInput::InputAck { ack_seq })
            }
            _ => None,
        }
    }

    /// Enforces causal `rseq` ordering for `VRI1_KIND_RELIABLE_INPUT` so a late/retransmitted
    /// `Down` event can never be injected after its corresponding `Up` event.
    pub fn order_reliable_message(
        &mut self,
        rseq: u64,
        msg: Message,
        now: StdInstant,
    ) -> Vec<Message> {
        if rseq < self.expected_rseq {
            return Vec::new();
        }
        if rseq == self.expected_rseq {
            let mut out = vec![msg];
            self.expected_rseq = self.expected_rseq.saturating_add(1);
            self.drain_contiguous(&mut out);
            return out;
        }
        self.reorder_buf.entry(rseq).or_insert((msg, now));
        if self.reorder_buf.len() >= MAX_REORDER_BUF_LEN {
            let mut out = Vec::new();
            if let Some((oldest_rseq, (oldest_msg, _))) = self.reorder_buf.pop_first() {
                self.expected_rseq = oldest_rseq.saturating_add(1);
                out.push(oldest_msg);
                self.drain_contiguous(&mut out);
            }
            return out;
        }
        Vec::new()
    }

    fn drain_contiguous(&mut self, out: &mut Vec<Message>) {
        while let Some((msg, _)) = self.reorder_buf.remove(&self.expected_rseq) {
            out.push(msg);
            self.expected_rseq = self.expected_rseq.saturating_add(1);
        }
    }

    pub fn next_reorder_deadline(&self) -> Option<StdInstant> {
        self.reorder_buf
            .values()
            .map(|(_, inserted_at)| *inserted_at + REORDER_HOLD_TIMEOUT)
            .min()
    }

    pub fn drain_expired_reorder(&mut self, now: StdInstant) -> Vec<Message> {
        let mut out = Vec::new();
        loop {
            let has_expired = self
                .reorder_buf
                .values()
                .any(|(_, inserted_at)| now.saturating_duration_since(*inserted_at) >= REORDER_HOLD_TIMEOUT);
            if !has_expired {
                break;
            }
            let Some((oldest_rseq, (oldest_msg, _))) = self.reorder_buf.pop_first() else {
                break;
            };
            self.expected_rseq = oldest_rseq.saturating_add(1);
            out.push(oldest_msg);
            self.drain_contiguous(&mut out);
        }
        out
    }

    fn zeroize_and_deactivate(&mut self) {
        self.deactivated = true;
        self.reorder_buf.clear();
        zeroize_bytes(&mut self.rx_key.0);
        zeroize_bytes(&mut self.rx_nonce_prefix);
        zeroize_bytes(&mut self.session_tag);
    }
}

impl Drop for FastInputRx {
    fn drop(&mut self) {
        self.zeroize_and_deactivate();
    }
}

enum RetryCmd {
    SendNow {
        seq: u64,
        packet: Vec<u8>,
        reliable: bool,
        is_release: bool,
        release_target: Option<ReleaseTarget>,
        fallback_msg: Option<Message>,
    },
    Schedule {
        seq: u64,
        packet: Vec<u8>,
        is_release: bool,
        release_target: Option<ReleaseTarget>,
        fallback_msg: Option<Message>,
    },
    Ack(u64),
    ObserveRtt(Duration),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RetryStage {
    FirstRetry { second_retry_at: Option<Instant> },
    SecondRetry,
    GraceWait { started_at: Instant },
}

struct PendingRetry {
    seq: u64,
    packet: Vec<u8>,
    deadline: Instant,
    stage: RetryStage,
    release_target: Option<ReleaseTarget>,
    fallback_msg: Option<Message>,
}

/// Lightweight RFC 6298-style EWMA RTT estimator fed by `VRI1` `INPUT_ACK` (and optional
/// `TestDelay` RTT hints) so `ACK_FALLBACK_GRACE` stays at `80ms` on LAN/low-RTT/cold-start
/// while adapting smoothly up to `500ms` on healthy high-RTT cellular/cross-region WAN links.
#[derive(Debug, Default, Clone, Copy)]
struct RttEstimator {
    srtt_us: Option<u64>,
    rttvar_us: u64,
}

impl RttEstimator {
    fn observe(&mut self, sample: Duration) {
        let clamped_us = sample.min(MAX_RTT_SAMPLE).as_micros() as u64;
        match self.srtt_us {
            None => {
                self.srtt_us = Some(clamped_us);
                self.rttvar_us = clamped_us / 2;
            }
            Some(srtt) => {
                let diff = srtt.abs_diff(clamped_us);
                self.rttvar_us = (self.rttvar_us.saturating_mul(3).saturating_add(diff)) / 4;
                self.srtt_us = Some((srtt.saturating_mul(7).saturating_add(clamped_us)) / 8);
            }
        }
    }

    fn effective_grace(&self) -> Duration {
        let Some(srtt_us) = self.srtt_us else {
            return ACK_FALLBACK_GRACE;
        };
        let rto_us = srtt_us
            .saturating_add(self.rttvar_us.saturating_mul(4))
            .saturating_add(RTT_SAFETY_MARGIN.as_micros() as u64);
        Duration::from_micros(rto_us).clamp(ACK_FALLBACK_GRACE, ACK_FALLBACK_GRACE_MAX)
    }
}

fn record_recent_sent_time(recent: &mut VecDeque<(u64, Instant)>, seq: u64, sent_at: Instant) {
    if recent.len() >= MAX_RECENT_SENT_TIMES {
        recent.pop_front();
    }
    recent.push_back((seq, sent_at));
}

fn take_recent_sent_time(recent: &mut VecDeque<(u64, Instant)>, ack_seq: u64) -> Option<Instant> {
    let pos = recent.iter().position(|&(seq, _)| seq == ack_seq)?;
    recent.remove(pos).map(|(_, sent_at)| sent_at)
}

fn extend_active_grace_deadlines(pending: &mut VecDeque<PendingRetry>, grace: Duration) {
    for entry in pending.iter_mut() {
        if let RetryStage::GraceWait { started_at } = entry.stage {
            let desired = started_at + grace;
            if desired > entry.deadline {
                entry.deadline = desired;
            }
        }
    }
}

fn push_pending_retry(
    pending: &mut VecDeque<PendingRetry>,
    recent_sent: &mut VecDeque<(u64, Instant)>,
    seq: u64,
    packet: Vec<u8>,
    is_release: bool,
    release_target: Option<ReleaseTarget>,
    fallback_msg: Option<Message>,
    now: Instant,
) {
    record_recent_sent_time(recent_sent, seq, now);
    if pending.len() >= MAX_PENDING_RETRIES {
        // Prefer evicting the oldest non-release entry so release fallbacks are not starved by
        // high-rate scroll/down bursts.
        if let Some(pos) = pending.iter().position(|p| p.fallback_msg.is_none()) {
            pending.remove(pos);
        } else {
            pending.pop_front();
        }
    }
    pending.push_back(PendingRetry {
        seq,
        packet,
        deadline: now + RETRY_FIRST_DELAY,
        stage: RetryStage::FirstRetry {
            second_retry_at: if is_release {
                Some(now + RETRY_RELEASE_DELAY)
            } else {
                None
            },
        },
        release_target,
        fallback_msg,
    });
}

fn handle_unacked_reliable(
    entry: PendingRetry,
    last_press_seq: &Mutex<HashMap<ReleaseTarget, u64>>,
    fallback_tx: &mpsc::Sender<Message>,
    consecutive_unacked: &AtomicU32,
    circuit_open: &AtomicBool,
) {
    if let (Some(target), Some(msg)) = (entry.release_target, entry.fallback_msg) {
        if should_emit_release_fallback(entry.seq, &target, last_press_seq) {
            match fallback_tx.try_send(msg) {
                Ok(()) => {
                    hbb_common::throttled_log!(
                        VRI1_FALLBACK_LOG_INTERVAL,
                        warn,
                        "vri1: release event unacked after retries+grace; falling back to reliable KCP (seq={}, target={:?})",
                        entry.seq,
                        target,
                    );
                }
                Err(_) => {
                    hbb_common::throttled_log!(
                        VRI1_FALLBACK_LOG_INTERVAL,
                        warn,
                        "vri1: release fallback channel full or closed; dropping KCP fallback (seq={}, target={:?})",
                        entry.seq,
                        target,
                    );
                }
            }
        } else {
            log::trace!(
                "vri1: suppressed stale release fallback (seq={}, target={:?}) superseded by newer press",
                entry.seq,
                target,
            );
        }
    }

    let count = consecutive_unacked
        .fetch_add(1, Ordering::AcqRel)
        .saturating_add(1);
    if count >= VRI1_BLACKHOLE_THRESHOLD && !circuit_open.swap(true, Ordering::AcqRel) {
        log::warn!(
            "vri1: circuit breaker opened after {} consecutive unacked reliable inputs; degrading to reliable KCP for current stream",
            count,
        );
    }
}

async fn apply_retry_cmd(
    cmd: RetryCmd,
    udp: &UdpSocket,
    pending: &mut VecDeque<PendingRetry>,
    recent_sent: &mut VecDeque<(u64, Instant)>,
    rtt: &mut RttEstimator,
) {
    match cmd {
        RetryCmd::SendNow {
            seq,
            packet,
            reliable,
            is_release,
            release_target,
            fallback_msg,
        } => {
            let _ = udp.send(&packet).await;
            if reliable {
                push_pending_retry(
                    pending,
                    recent_sent,
                    seq,
                    packet,
                    is_release,
                    release_target,
                    fallback_msg,
                    Instant::now(),
                );
            }
        }
        RetryCmd::Schedule {
            seq,
            packet,
            is_release,
            release_target,
            fallback_msg,
        } => {
            push_pending_retry(
                pending,
                recent_sent,
                seq,
                packet,
                is_release,
                release_target,
                fallback_msg,
                Instant::now(),
            );
        }
        RetryCmd::Ack(ack_seq) => {
            if let Some(sent_at) = take_recent_sent_time(recent_sent, ack_seq) {
                rtt.observe(Instant::now().saturating_duration_since(sent_at));
                extend_active_grace_deadlines(pending, rtt.effective_grace());
            }
            pending.retain(|p| p.seq != ack_seq);
        }
        RetryCmd::ObserveRtt(sample) => {
            if !sample.is_zero() {
                rtt.observe(sample);
                extend_active_grace_deadlines(pending, rtt.effective_grace());
            }
        }
    }
}

async fn run_retry_task(
    udp: Arc<UdpSocket>,
    mut cmd_rx: mpsc::Receiver<RetryCmd>,
    fallback_tx: mpsc::Sender<Message>,
    last_press_seq: Arc<Mutex<HashMap<ReleaseTarget, u64>>>,
    consecutive_unacked: Arc<AtomicU32>,
    circuit_open: Arc<AtomicBool>,
    initial_rtt: Option<Duration>,
) {
    let mut pending: VecDeque<PendingRetry> = VecDeque::with_capacity(MAX_PENDING_RETRIES);
    let mut recent_sent: VecDeque<(u64, Instant)> = VecDeque::with_capacity(MAX_RECENT_SENT_TIMES);
    let mut rtt = RttEstimator::default();
    if let Some(sample) = initial_rtt.filter(|d| !d.is_zero()) {
        rtt.observe(sample);
    }

    loop {
        let next_deadline = pending.iter().map(|p| p.deadline).min();
        tokio::select! {
            maybe_cmd = cmd_rx.recv() => {
                let Some(cmd) = maybe_cmd else {
                    break;
                };
                apply_retry_cmd(cmd, &udp, &mut pending, &mut recent_sent, &mut rtt).await;
            }
            _ = async {
                if let Some(deadline) = next_deadline {
                    time::sleep_until(deadline).await;
                } else {
                    std::future::pending::<()>().await;
                }
            } => {
                // Drain any already-queued ACKs/commands before evaluating expired entries so
                // an ACK that arrived right before the deadline is never misclassified as unacked.
                while let Ok(cmd) = cmd_rx.try_recv() {
                    apply_retry_cmd(cmd, &udp, &mut pending, &mut recent_sent, &mut rtt).await;
                }
                let now = Instant::now();
                let grace = rtt.effective_grace();
                let mut i = 0;
                while i < pending.len() {
                    if pending[i].deadline <= now {
                        match pending[i].stage {
                            RetryStage::FirstRetry {
                                second_retry_at: Some(second),
                            } => {
                                let _ = udp.send(&pending[i].packet).await;
                                pending[i].deadline = second;
                                pending[i].stage = RetryStage::SecondRetry;
                                i += 1;
                            }
                            RetryStage::FirstRetry {
                                second_retry_at: None,
                            }
                            | RetryStage::SecondRetry => {
                                let _ = udp.send(&pending[i].packet).await;
                                pending[i].packet.clear();
                                pending[i].deadline = now + grace;
                                pending[i].stage = RetryStage::GraceWait { started_at: now };
                                i += 1;
                            }
                            RetryStage::GraceWait { .. } => {
                                if let Some(entry) = pending.remove(i) {
                                    handle_unacked_reliable(
                                        entry,
                                        &last_press_seq,
                                        &fallback_tx,
                                        &consecutive_unacked,
                                        &circuit_open,
                                    );
                                }
                            }
                        }
                    } else {
                        i += 1;
                    }
                }
            }
        }
    }
}

pub enum ReceiveFastInputOutcome {
    Ignored,
    AckHandled,
    Deliver {
        msgs: Vec<Message>,
        ack_pkt: Option<Vec<u8>>,
    },
}

#[allow(dead_code)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WmmQosApplied {
    NetServiceTypeVo,
    NetServiceTypeVi,
    IpTosLowDelay,
    Ipv6TclassLowDelay,
    Failed,
    Unsupported,
}

#[cfg(target_os = "macos")]
const MACOS_SO_NET_SERVICE_TYPE: hbb_common::libc::c_int = 0x1116;
#[cfg(target_os = "macos")]
const MACOS_NET_SERVICE_TYPE_VI: hbb_common::libc::c_int = 3;
#[cfg(target_os = "macos")]
const MACOS_NET_SERVICE_TYPE_VO: hbb_common::libc::c_int = 4;
#[cfg(target_os = "macos")]
const MACOS_IPTOS_LOWDELAY: hbb_common::libc::c_int = 0x10;

/// Applies Wi-Fi WMM interactive priority to a `VRI1` UDP socket on macOS.
/// - When `prefer_voice == true` (controlling side `is_initiator == true`, outbound traffic is
///   low-rate interactive `VRI1` input + KCP ACKs), requests `NET_SERVICE_TYPE_VO` (`AC_VO`),
///   falling back to `NET_SERVICE_TYPE_VI`, then `IP_TOS` / `IPV6_TCLASS = IPTOS_LOWDELAY`.
/// - When `prefer_voice == false` (controlled/server side `is_initiator == false`, which shares
///   the same UDP fd with high-bitrate `VRV1` video frames & KCP streams in normal remote desktop),
///   requests `NET_SERVICE_TYPE_VI` (`AC_VI`) directly so video frames keep full TXOP / A-MPDU
///   aggregation and never trip enterprise Wi-Fi AP `AC_VO` voice policers.
/// No-op on non-macOS targets.
pub fn apply_interactive_wmm_qos(udp: &UdpSocket, prefer_voice: bool) -> WmmQosApplied {
    #[cfg(target_os = "macos")]
    {
        use hbb_common::libc;
        use std::{net::SocketAddr, os::unix::io::AsRawFd};

        let fd = udp.as_raw_fd();
        let set_int_opt = |level: libc::c_int, optname: libc::c_int, val: libc::c_int| -> bool {
            unsafe {
                libc::setsockopt(
                    fd,
                    level,
                    optname,
                    &val as *const libc::c_int as *const libc::c_void,
                    std::mem::size_of::<libc::c_int>() as libc::socklen_t,
                ) == 0
            }
        };

        if prefer_voice
            && set_int_opt(
                libc::SOL_SOCKET,
                MACOS_SO_NET_SERVICE_TYPE,
                MACOS_NET_SERVICE_TYPE_VO,
            )
        {
            log::debug!("vri1: applied macOS WMM QoS SO_NET_SERVICE_TYPE=VO (controller)");
            return WmmQosApplied::NetServiceTypeVo;
        }
        if set_int_opt(
            libc::SOL_SOCKET,
            MACOS_SO_NET_SERVICE_TYPE,
            MACOS_NET_SERVICE_TYPE_VI,
        ) {
            log::debug!(
                "vri1: applied macOS WMM QoS SO_NET_SERVICE_TYPE=VI ({})",
                if prefer_voice {
                    "VO fallback"
                } else {
                    "controlled/shared video socket"
                }
            );
            return WmmQosApplied::NetServiceTypeVi;
        }
        match udp.local_addr() {
            Ok(SocketAddr::V4(_)) => {
                if set_int_opt(libc::IPPROTO_IP, libc::IP_TOS, MACOS_IPTOS_LOWDELAY) {
                    log::debug!("vri1: applied macOS IP_TOS=IPTOS_LOWDELAY fallback");
                    return WmmQosApplied::IpTosLowDelay;
                }
            }
            Ok(SocketAddr::V6(_)) => {
                if set_int_opt(libc::IPPROTO_IPV6, libc::IPV6_TCLASS, MACOS_IPTOS_LOWDELAY) {
                    log::debug!("vri1: applied macOS IPV6_TCLASS=IPTOS_LOWDELAY fallback");
                    return WmmQosApplied::Ipv6TclassLowDelay;
                }
            }
            Err(_) => {}
        }
        log::debug!("vri1: failed to apply macOS WMM interactive QoS socket options");
        WmmQosApplied::Failed
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (udp, prefer_voice);
        WmmQosApplied::Unsupported
    }
}

pub struct FastInputChannel {
    tx: Mutex<FastInputTx>,
    rx: Mutex<FastInputRx>,
    retry_tx: mpsc::Sender<RetryCmd>,
    retry_task: Mutex<Option<tokio::task::JoinHandle<()>>>,
    inbound_tx: mpsc::Sender<Message>,
    last_press_seq: Arc<Mutex<HashMap<ReleaseTarget, u64>>>,
    consecutive_unacked_reliable: Arc<AtomicU32>,
    circuit_open: Arc<AtomicBool>,
    active: AtomicBool,
}

impl FastInputChannel {
    #[cfg(test)]
    pub fn new(
        key_mat: &FastInputKeyMaterial,
        is_initiator: bool,
        udp: Arc<UdpSocket>,
    ) -> (Arc<Self>, mpsc::Receiver<Message>, mpsc::Receiver<Message>) {
        Self::new_with_initial_rtt(key_mat, is_initiator, udp, None)
    }

    pub fn new_with_initial_rtt(
        key_mat: &FastInputKeyMaterial,
        is_initiator: bool,
        udp: Arc<UdpSocket>,
        initial_rtt: Option<Duration>,
    ) -> (Arc<Self>, mpsc::Receiver<Message>, mpsc::Receiver<Message>) {
        let _ = apply_interactive_wmm_qos(&udp, is_initiator);
        let (retry_tx, retry_rx) = mpsc::channel(RETRY_CMD_CHANNEL_CAP);
        let (inbound_tx, inbound_rx) = mpsc::channel(INBOUND_MSG_CHANNEL_CAP);
        let (fallback_tx, fallback_rx) = mpsc::channel(FALLBACK_MSG_CHANNEL_CAP);
        let last_press_seq = Arc::new(Mutex::new(HashMap::new()));
        let consecutive_unacked_reliable = Arc::new(AtomicU32::new(0));
        let circuit_open = Arc::new(AtomicBool::new(false));
        let retry_handle = tokio::spawn(run_retry_task(
            udp,
            retry_rx,
            fallback_tx,
            last_press_seq.clone(),
            consecutive_unacked_reliable.clone(),
            circuit_open.clone(),
            initial_rtt,
        ));

        let ch = Arc::new(Self {
            tx: Mutex::new(FastInputTx::new(key_mat, is_initiator)),
            rx: Mutex::new(FastInputRx::new(key_mat, is_initiator)),
            retry_tx,
            retry_task: Mutex::new(Some(retry_handle)),
            inbound_tx,
            last_press_seq,
            consecutive_unacked_reliable,
            circuit_open,
            active: AtomicBool::new(true),
        });
        (ch, inbound_rx, fallback_rx)
    }

    pub fn is_active(&self) -> bool {
        self.active.load(Ordering::Acquire)
    }

    pub fn is_circuit_open(&self) -> bool {
        self.circuit_open.load(Ordering::Acquire)
    }

    /// Feeds an external RTT measurement (e.g. `TestDelay.last_delay`) into the retry task's
    /// adaptive ACK grace estimator so high-RTT cellular/WAN links are already calibrated before
    /// the first reliable input burst arrives.
    pub fn observe_rtt_sample(&self, rtt: Duration) {
        if !self.is_active() || rtt.is_zero() {
            return;
        }
        let _ = self.retry_tx.try_send(RetryCmd::ObserveRtt(rtt));
    }

    /// Attempts to encrypt and transmit a fast-path `MouseEvent`, `KeyEvent`, or `TestDelay` over
    /// the raw UDP socket. Returns `Some(payload_bytes)` on success or `None` if the message must
    /// fall back to the reliable KCP `Stream`.
    pub fn try_send(&self, udp: &UdpSocket, msg: &Message) -> Option<usize> {
        if !self.is_active() {
            return None;
        }
        let (kind, is_release) = classify_fast_input(msg)?;
        if self.is_circuit_open() {
            // Even after circuit breaker opens and outbound presses fall back to KCP, advance
            // `last_press_seq` so no in-flight stale VRI1 release can fire after a newer KCP press.
            if kind == VRI1_KIND_RELIABLE_INPUT {
                if let Some(press_targets) = extract_press_targets(msg) {
                    record_press_targets(&self.last_press_seq, press_targets, u64::MAX);
                }
            }
            return None;
        }
        let payload = msg.write_to_bytes().ok()?;
        if payload.len() > VRI1_MAX_PAYLOAD_LEN {
            return None;
        }
        let (seq, packet) = {
            let mut tx = self.tx.lock().unwrap_or_else(|e| e.into_inner());
            tx.seal_payload(kind, &payload)?
        };
        if kind == VRI1_KIND_RELIABLE_INPUT {
            if let Some(press_targets) = extract_press_targets(msg) {
                record_press_targets(&self.last_press_seq, press_targets, seq);
            }
        }
        let release_target = if is_release {
            extract_release_target(msg)
        } else {
            None
        };
        match udp.try_send(&packet) {
            Ok(n) if n == packet.len() => {
                if kind == VRI1_KIND_RELIABLE_INPUT {
                    let _ = self.retry_tx.try_send(RetryCmd::Schedule {
                        seq,
                        packet,
                        is_release,
                        release_target,
                        fallback_msg: if is_release { Some(msg.clone()) } else { None },
                    });
                }
                Some(payload.len())
            }
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                if self
                    .retry_tx
                    .try_send(RetryCmd::SendNow {
                        seq,
                        packet,
                        reliable: kind == VRI1_KIND_RELIABLE_INPUT,
                        is_release,
                        release_target,
                        fallback_msg: if is_release { Some(msg.clone()) } else { None },
                    })
                    .is_ok()
                {
                    Some(payload.len())
                } else {
                    None
                }
            }
            _ => None,
        }
    }

    /// Decrypts, anti-replay verifies, and strictly validates an inbound `VRI1` UDP packet.
    /// Delivers valid messages into `inbound_tx` and returns any encrypted `INPUT_ACK` bytes to be
    /// sent back immediately over UDP.
    pub fn on_udp_packet(&self, pkt: &[u8]) -> Option<Vec<u8>> {
        self.on_udp_packet_at(pkt, StdInstant::now())
    }

    pub fn on_udp_packet_at(&self, pkt: &[u8], now: StdInstant) -> Option<Vec<u8>> {
        if !self.is_active() {
            return None;
        }
        let outcome = self.process_packet(pkt, now);
        match outcome {
            ReceiveFastInputOutcome::Ignored | ReceiveFastInputOutcome::AckHandled => None,
            ReceiveFastInputOutcome::Deliver { msgs, ack_pkt } => {
                for msg in msgs {
                    if self.inbound_tx.try_send(msg).is_err() {
                        log::trace!("vri1 inbound channel full or closed; dropping fast-input packet");
                        break;
                    }
                }
                ack_pkt
            }
        }
    }

    pub fn next_reorder_deadline(&self) -> Option<StdInstant> {
        if !self.is_active() {
            return None;
        }
        self.rx
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .next_reorder_deadline()
    }

    pub fn drain_expired_reorder(&self, now: StdInstant) -> Vec<Message> {
        if !self.is_active() {
            return Vec::new();
        }
        self.rx
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .drain_expired_reorder(now)
    }

    pub fn flush_expired_reorder(&self, now: StdInstant) {
        for msg in self.drain_expired_reorder(now) {
            if self.inbound_tx.try_send(msg).is_err() {
                log::trace!("vri1 inbound channel full or closed; dropping expired reorder packet");
                break;
            }
        }
    }

    fn process_packet(&self, pkt: &[u8], now: StdInstant) -> ReceiveFastInputOutcome {
        let decrypted = {
            let mut rx = self.rx.lock().unwrap_or_else(|e| e.into_inner());
            rx.open_packet(pkt)
        };
        let Some(decrypted) = decrypted else {
            return ReceiveFastInputOutcome::Ignored;
        };

        match decrypted {
            DecryptedFastInput::InputAck { ack_seq } => {
                self.consecutive_unacked_reliable.store(0, Ordering::Release);
                let _ = self.retry_tx.try_send(RetryCmd::Ack(ack_seq));
                ReceiveFastInputOutcome::AckHandled
            }
            DecryptedFastInput::MouseMove { payload, .. } => {
                let Ok(msg) = Message::parse_from_bytes(&payload) else {
                    return ReceiveFastInputOutcome::Ignored;
                };
                if !matches!(msg.union.as_ref(), Some(message::Union::MouseEvent(_))) {
                    return ReceiveFastInputOutcome::Ignored;
                }
                ReceiveFastInputOutcome::Deliver {
                    msgs: vec![msg],
                    ack_pkt: None,
                }
            }
            DecryptedFastInput::ReliableInput { seq, rseq, payload } => {
                let Ok(msg) = Message::parse_from_bytes(&payload) else {
                    return ReceiveFastInputOutcome::Ignored;
                };
                if !matches!(
                    msg.union.as_ref(),
                    Some(message::Union::MouseEvent(_) | message::Union::KeyEvent(_))
                ) {
                    return ReceiveFastInputOutcome::Ignored;
                }
                let ack_pkt = {
                    let mut tx = self.tx.lock().unwrap_or_else(|e| e.into_inner());
                    tx.seal_ack(seq)
                };
                let msgs = {
                    let mut rx = self.rx.lock().unwrap_or_else(|e| e.into_inner());
                    rx.order_reliable_message(rseq, msg, now)
                };
                ReceiveFastInputOutcome::Deliver { msgs, ack_pkt }
            }
            DecryptedFastInput::TestDelay { payload, .. } => {
                let Ok(msg) = Message::parse_from_bytes(&payload) else {
                    return ReceiveFastInputOutcome::Ignored;
                };
                if !matches!(msg.union.as_ref(), Some(message::Union::TestDelay(_))) {
                    return ReceiveFastInputOutcome::Ignored;
                }
                ReceiveFastInputOutcome::Deliver {
                    msgs: vec![msg],
                    ack_pkt: None,
                }
            }
        }
    }

    /// Immediately deactivates the channel, aborts its bounded retry task, and zeroizes all
    /// cryptographic key/nonce state synchronously.
    pub fn deactivate(&self) {
        self.active.store(false, Ordering::Release);
        if let Some(handle) = self
            .retry_task
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take()
        {
            handle.abort();
        }
        self.tx
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .zeroize_and_deactivate();
        self.rx
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .zeroize_and_deactivate();
    }
}

impl Drop for FastInputChannel {
    fn drop(&mut self) {
        self.deactivate();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::message_proto::{KeyEvent, MouseEvent, TestDelay};

    fn test_key_material(seed: u8) -> FastInputKeyMaterial {
        let key = secretbox::Key([seed; 32]);
        let init_pk = [seed.wrapping_add(1); 32];
        let resp_pk = [seed.wrapping_add(2); 32];
        FastInputKeyMaterial::from_handshake(&key, &init_pk, &resp_pk).unwrap()
    }

    #[test]
    fn bidirectional_roundtrip_direction_separation_tag_mac_and_kind_binding() {
        let mat = test_key_material(0x42);
        let mut c_tx = FastInputTx::new(&mat, true);
        let mut c_rx = FastInputRx::new(&mat, true);
        let mut s_tx = FastInputTx::new(&mat, false);
        let mut s_rx = FastInputRx::new(&mat, false);

        // Client -> Server succeeds
        let (seq, mut pkt) = c_tx
            .seal_payload(VRI1_KIND_RELIABLE_INPUT, b"hello-key")
            .unwrap();
        assert_eq!(seq, 1);

        // Direction separation: Client RX must reject Client TX packet!
        assert_eq!(c_rx.open_packet(&pkt), None);

        // Tampered session_tag rejected
        let mut bad_tag = pkt.clone();
        bad_tag[4] ^= 0xFF;
        assert_eq!(s_rx.open_packet(&bad_tag), None);

        // Tampered wire kind rejected (kind is bound inside AEAD plaintext)
        let mut bad_kind = pkt.clone();
        bad_kind[16] = VRI1_KIND_MOUSE_MOVE;
        assert_eq!(s_rx.open_packet(&bad_kind), None);

        // Corrupted MAC/ciphertext rejected
        let mut bad_mac = pkt.clone();
        let last = bad_mac.len() - 1;
        bad_mac[last] ^= 0x01;
        assert_eq!(s_rx.open_packet(&bad_mac), None);

        // Valid packet accepted by Server RX
        assert_eq!(
            s_rx.open_packet(&pkt),
            Some(DecryptedFastInput::ReliableInput {
                seq: 1,
                rseq: 1,
                payload: b"hello-key".to_vec()
            })
        );
        // Replay rejected
        assert_eq!(s_rx.open_packet(&pkt), None);

        // Server -> Client succeeds
        let (_, s_pkt) = s_tx.seal_payload(VRI1_KIND_TEST_DELAY, b"probe").unwrap();
        assert_eq!(s_rx.open_packet(&s_pkt), None);
        assert_eq!(
            c_rx.open_packet(&s_pkt),
            Some(DecryptedFastInput::TestDelay {
                seq: 1,
                payload: b"probe".to_vec()
            })
        );

        // Wrong session material rejected
        let other_mat = test_key_material(0x99);
        let mut other_rx = FastInputRx::new(&other_mat, false);
        pkt[4..8].copy_from_slice(&other_rx.session_tag);
        assert_eq!(other_rx.open_packet(&pkt), None);
    }

    #[test]
    fn replay_window_idempotent_dedup_ooo_bounds_and_forged_u64_max_immunity() {
        let mat = test_key_material(0x11);
        let mut tx = FastInputTx::new(&mat, true);
        let mut rx = FastInputRx::new(&mat, false);

        // seq == 0 always rejected
        assert!(!rx.replay_window.would_accept(0));

        // Forged packet with seq = u64::MAX fails AEAD and MUST NOT advance replay window!
        let mut forged = Vec::with_capacity(VRI1_HDR_LEN + 24);
        forged.extend_from_slice(VRI1_MAGIC);
        forged.extend_from_slice(&rx.session_tag);
        forged.extend_from_slice(&u64::MAX.to_be_bytes());
        forged.push(VRI1_KIND_RELIABLE_INPUT);
        forged.extend_from_slice(&[0xAA; 24]);
        assert_eq!(rx.open_packet(&forged), None);
        assert_eq!(rx.replay_window.max_seq(), 0);

        // Generate 70 valid packets
        let pkts: Vec<(u64, Vec<u8>)> = (0..70)
            .map(|i| {
                tx.seal_payload(VRI1_KIND_RELIABLE_INPUT, &[i as u8])
                    .unwrap()
            })
            .collect();

        // Deliver seq 1 twice (simulating 10ms dual-send): accepted exactly once!
        assert!(rx.open_packet(&pkts[0].1).is_some());
        assert!(rx.open_packet(&pkts[0].1).is_none());

        // Advance to seq 66
        assert!(rx.open_packet(&pkts[65].1).is_some());
        assert_eq!(rx.replay_window.max_seq(), 66);

        // Out-of-order within 64 (seq 3, diff = 63) accepted once then rejected
        assert!(rx.open_packet(&pkts[2].1).is_some());
        assert!(rx.open_packet(&pkts[2].1).is_none());

        // > 63 behind (seq 2, diff = 64) rejected
        assert!(rx.open_packet(&pkts[1].1).is_none());
    }

    #[test]
    fn latest_wins_mouse_move_drops_stale_without_blocking_earlier_key_event() {
        let mat = test_key_material(0x33);
        let mut tx = FastInputTx::new(&mat, true);
        let mut rx = FastInputRx::new(&mat, false);

        let (_, move1) = tx.seal_payload(VRI1_KIND_MOUSE_MOVE, b"m1").unwrap(); // seq 1
        let (_, key2) = tx.seal_payload(VRI1_KIND_RELIABLE_INPUT, b"k2").unwrap(); // seq 2
        let (_, move3) = tx.seal_payload(VRI1_KIND_MOUSE_MOVE, b"m3").unwrap(); // seq 3

        // Newer move (seq 3) arrives first
        assert_eq!(
            rx.open_packet(&move3),
            Some(DecryptedFastInput::MouseMove {
                seq: 3,
                payload: b"m3".to_vec()
            })
        );
        // Stale older move (seq 1) is dropped by Latest-Wins
        assert_eq!(rx.open_packet(&move1), None);
        // Earlier KeyEvent (seq 2, within 64-packet replay window) MUST STILL BE ACCEPTED!
        assert_eq!(
            rx.open_packet(&key2),
            Some(DecryptedFastInput::ReliableInput {
                seq: 2,
                rseq: 1,
                payload: b"k2".to_vec()
            })
        );
    }

    #[tokio::test]
    async fn causal_ordering_prevents_down_up_inversion_and_expires_missing_without_blocking_move() {
        let a = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let b = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();

        let mat = test_key_material(0x66);
        let mut c_tx = FastInputTx::new(&mat, true);
        let (ch_s, mut rx_s, _fb_s) = FastInputChannel::new(&mat, false, b.clone());
        let t0 = StdInstant::now();

        let mut key_down = Message::new();
        key_down.set_key_event(KeyEvent {
            down: true,
            ..Default::default()
        });
        let mut key_up = Message::new();
        key_up.set_key_event(KeyEvent {
            down: false,
            press: false,
            ..Default::default()
        });
        let mut mouse_move = Message::new();
        mouse_move.set_mouse_event(MouseEvent {
            mask: crate::common::input::MOUSE_TYPE_MOVE,
            x: 321,
            y: 654,
            ..Default::default()
        });
        let mut probe = Message::new();
        probe.set_test_delay(TestDelay {
            time: 99,
            ..Default::default()
        });

        // Case 1: 1st copy of KeyDown (rseq=1) dropped, KeyUp (rseq=2) arrives first,
        // then +10ms retry of KeyDown (rseq=1) arrives -> strictly delivered as [Down, Up]!
        let (_, pkt_down1) = c_tx
            .seal_payload(VRI1_KIND_RELIABLE_INPUT, &key_down.write_to_bytes().unwrap())
            .unwrap();
        let (_, pkt_up2) = c_tx
            .seal_payload(VRI1_KIND_RELIABLE_INPUT, &key_up.write_to_bytes().unwrap())
            .unwrap();
        let (_, pkt_move) = c_tx
            .seal_payload(VRI1_KIND_MOUSE_MOVE, &mouse_move.write_to_bytes().unwrap())
            .unwrap();
        let (_, pkt_probe) = c_tx
            .seal_payload(VRI1_KIND_TEST_DELAY, &probe.write_to_bytes().unwrap())
            .unwrap();

        // Deliver KeyUp (rseq=2) first: ACK is still emitted, but Up is held in reorder_buf!
        assert!(ch_s.on_udp_packet_at(&pkt_up2, t0).is_some());
        assert!(rx_s.try_recv().is_err(), "rseq=2 must wait for rseq=1");
        assert!(ch_s.next_reorder_deadline().is_some());

        // MouseMove & TestDelay MUST still deliver immediately (0ms delay) while reorder_buf holds rseq=2!
        assert!(ch_s.on_udp_packet_at(&pkt_move, t0 + StdDuration::from_millis(2)).is_none());
        let got_move = rx_s.try_recv().expect("MouseMove must not be blocked by reorder_buf");
        assert!(matches!(
            got_move.union,
            Some(message::Union::MouseEvent(m)) if m.x == 321 && m.y == 654
        ));
        assert!(ch_s.on_udp_packet_at(&pkt_probe, t0 + StdDuration::from_millis(3)).is_none());
        let got_probe = rx_s.try_recv().expect("TestDelay must not be blocked by reorder_buf");
        assert!(matches!(
            got_probe.union,
            Some(message::Union::TestDelay(td)) if td.time == 99
        ));

        // Now +10ms retry of KeyDown (rseq=1) arrives -> delivers strictly [Down, Up]!
        assert!(ch_s.on_udp_packet_at(&pkt_down1, t0 + StdDuration::from_millis(10)).is_some());
        let first = rx_s.try_recv().expect("Down delivered first");
        let second = rx_s.try_recv().expect("Up drained second");
        assert!(matches!(first.union, Some(message::Union::KeyEvent(k)) if k.down));
        assert!(matches!(second.union, Some(message::Union::KeyEvent(k)) if !k.down && !k.press));
        assert!(ch_s.next_reorder_deadline().is_none());

        // Case 2: ALL copies of MouseDown (rseq=3) are lost, MouseUp (rseq=4) arrives,
        // 50ms hold expires -> Up delivered and expected_rseq advances to 5;
        // ultra-late MouseDown (rseq=3) arriving afterwards MUST BE DROPPED!
        let mut mouse_down = Message::new();
        mouse_down.set_mouse_event(MouseEvent {
            mask: crate::common::input::MOUSE_TYPE_DOWN,
            ..Default::default()
        });
        let mut mouse_up = Message::new();
        mouse_up.set_mouse_event(MouseEvent {
            mask: crate::common::input::MOUSE_TYPE_UP,
            ..Default::default()
        });
        let (_, pkt_mdown3) = c_tx
            .seal_payload(VRI1_KIND_RELIABLE_INPUT, &mouse_down.write_to_bytes().unwrap())
            .unwrap();
        let (_, pkt_mup4) = c_tx
            .seal_payload(VRI1_KIND_RELIABLE_INPUT, &mouse_up.write_to_bytes().unwrap())
            .unwrap();

        let t1 = t0 + StdDuration::from_millis(20);
        assert!(ch_s.on_udp_packet_at(&pkt_mup4, t1).is_some());
        assert!(rx_s.try_recv().is_err());

        // Before 50ms: still held
        ch_s.flush_expired_reorder(t1 + StdDuration::from_millis(40));
        assert!(rx_s.try_recv().is_err());

        // After 50ms: Up is drained and expected_rseq advances past 4 -> 5
        ch_s.flush_expired_reorder(t1 + StdDuration::from_millis(55));
        let got_up = rx_s.try_recv().expect("Up released on 50ms hold timeout");
        assert!(matches!(
            got_up.union,
            Some(message::Union::MouseEvent(m)) if m.mask == crate::common::input::MOUSE_TYPE_UP
        ));

        // Ultra-late MouseDown (rseq=3) arrives after Up: ACKed but DROPPED (never injected after Up!)
        assert!(ch_s.on_udp_packet_at(&pkt_mdown3, t1 + StdDuration::from_millis(80)).is_some());
        assert!(
            rx_s.try_recv().is_err(),
            "late Down (rseq < expected_rseq) must never be injected after Up"
        );
    }

    #[tokio::test]
    async fn anti_stuck_key_retransmit_and_ack_cancellation_and_deactivation() {
        let a = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let b = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();

        let mat = test_key_material(0x55);
        let (ch_c, _rx_c, _fb_c) = FastInputChannel::new(&mat, true, a.clone());
        let (ch_s, mut rx_s, _fb_s) = FastInputChannel::new(&mat, false, b.clone());

        // 1. KeyDown: drop 1st copy, verify 10ms retry still delivers!
        let mut key_down = Message::new();
        key_down.set_key_event(KeyEvent {
            down: true,
            ..Default::default()
        });
        assert!(ch_c.try_send(&a, &key_down).is_some());

        let mut buf = [0u8; 1024];
        // Drop first copy
        let _ = time::timeout(Duration::from_millis(200), b.recv(&mut buf))
            .await
            .unwrap()
            .unwrap();
        // Receive 10ms retry
        let n = time::timeout(Duration::from_millis(200), b.recv(&mut buf))
            .await
            .unwrap()
            .unwrap();
        let ack_pkt = ch_s.on_udp_packet(&buf[..n]);
        assert!(ack_pkt.is_some());
        let delivered = rx_s.recv().await.unwrap();
        assert!(matches!(delivered.union, Some(message::Union::KeyEvent(k)) if k.down));

        // 2. KeyUp (release): drop BOTH 1st and 2nd copies, verify 35ms 3rd copy still delivers!
        let mut key_up = Message::new();
        key_up.set_key_event(KeyEvent {
            down: false,
            press: false,
            ..Default::default()
        });
        assert!(ch_c.try_send(&a, &key_up).is_some());
        // Drop 1st copy
        let _ = time::timeout(Duration::from_millis(200), b.recv(&mut buf))
            .await
            .unwrap()
            .unwrap();
        // Drop 2nd (10ms) copy
        let _ = time::timeout(Duration::from_millis(200), b.recv(&mut buf))
            .await
            .unwrap()
            .unwrap();
        // Receive 3rd (35ms) copy
        let n = time::timeout(Duration::from_millis(200), b.recv(&mut buf))
            .await
            .unwrap()
            .unwrap();
        let ack_pkt = ch_s.on_udp_packet(&buf[..n]).unwrap();
        let delivered = rx_s.recv().await.unwrap();
        assert!(matches!(
            delivered.union,
            Some(message::Union::KeyEvent(k)) if !k.down && !k.press
        ));
        let _ = ack_pkt;

        // 3. ACK cancels pending 35ms release retry
        let mut mouse_up = Message::new();
        mouse_up.set_mouse_event(MouseEvent {
            mask: crate::common::input::MOUSE_TYPE_UP,
            ..Default::default()
        });
        assert!(ch_c.try_send(&a, &mouse_up).is_some());
        let n = time::timeout(Duration::from_millis(200), b.recv(&mut buf))
            .await
            .unwrap()
            .unwrap();
        let ack_pkt = ch_s.on_udp_packet(&buf[..n]).unwrap();
        let _ = rx_s.recv().await.unwrap();
        // Feed ACK back to client immediately -> cancels both 10ms and 35ms retries
        assert!(ch_c.on_udp_packet(&ack_pkt).is_none());
        let extra = time::timeout(Duration::from_millis(70), b.recv(&mut buf)).await;
        assert!(extra.is_err(), "ACK must cancel pending retries");

        // 4. Deactivation zeroizes and rejects all subsequent send/recv
        ch_c.deactivate();
        ch_s.deactivate();
        assert!(!ch_c.is_active());
        assert!(ch_c.try_send(&a, &key_down).is_none());

        // Even a freshly sealed packet from another encoder with same mat is rejected after deactivate
        let mut rogue_tx = FastInputTx::new(&mat, true);
        let (_, pkt) = rogue_tx
            .seal_payload(VRI1_KIND_TEST_DELAY, &TestDelay::new().write_to_bytes().unwrap())
            .unwrap();
        assert!(ch_s.on_udp_packet(&pkt).is_none());
    }

    #[test]
    fn classify_fast_input_routes_kvm_relative_to_mouse_move() {
        let mut msg = Message::new();
        msg.set_mouse_event(MouseEvent {
            mask: crate::common::input::MOUSE_TYPE_KVM_RELATIVE,
            x: 12,
            y: -8,
            ..Default::default()
        });
        assert_eq!(classify_fast_input(&msg), Some((VRI1_KIND_MOUSE_MOVE, false)));
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn apply_interactive_wmm_qos_sets_net_service_type_on_macos_udp_sockets() {
        use hbb_common::libc;
        use std::os::unix::io::AsRawFd;

        let read_service_type = |sock: &UdpSocket, label: &str| -> libc::c_int {
            let mut val: libc::c_int = -1;
            let mut len = std::mem::size_of::<libc::c_int>() as libc::socklen_t;
            let rc = unsafe {
                libc::getsockopt(
                    sock.as_raw_fd(),
                    libc::SOL_SOCKET,
                    MACOS_SO_NET_SERVICE_TYPE,
                    &mut val as *mut libc::c_int as *mut libc::c_void,
                    &mut len,
                )
            };
            assert_eq!(rc, 0, "getsockopt(SO_NET_SERVICE_TYPE) failed on {label}");
            val
        };

        for bind_addr in ["127.0.0.1:0", "[::1]:0"] {
            // Controlling side (`prefer_voice = true`): requests VO (or falls back to VI).
            let ctrl_sock = match UdpSocket::bind(bind_addr).await {
                Ok(s) => s,
                Err(_) if bind_addr.starts_with('[') => continue,
                Err(e) => panic!("failed to bind {bind_addr}: {e}"),
            };
            let applied_ctrl = apply_interactive_wmm_qos(&ctrl_sock, true);
            assert!(
                matches!(
                    applied_ctrl,
                    WmmQosApplied::NetServiceTypeVo | WmmQosApplied::NetServiceTypeVi
                ),
                "expected VO or VI WMM QoS on macOS controller socket {bind_addr}, got {applied_ctrl:?}"
            );
            let expected_ctrl = match applied_ctrl {
                WmmQosApplied::NetServiceTypeVo => MACOS_NET_SERVICE_TYPE_VO,
                WmmQosApplied::NetServiceTypeVi => MACOS_NET_SERVICE_TYPE_VI,
                _ => unreachable!(),
            };
            assert_eq!(read_service_type(&ctrl_sock, bind_addr), expected_ctrl);

            // Controlled/server side (`prefer_voice = false`): MUST use VI, never VO, so shared
            // VRV1 video frames are not misclassified into the WMM AC_VO voice queue.
            let srv_sock = UdpSocket::bind(bind_addr)
                .await
                .unwrap_or_else(|e| panic!("failed to bind server {bind_addr}: {e}"));
            let applied_srv = apply_interactive_wmm_qos(&srv_sock, false);
            assert_eq!(
                applied_srv,
                WmmQosApplied::NetServiceTypeVi,
                "expected VI (never VO) on controlled/server socket {bind_addr}, got {applied_srv:?}"
            );
            assert_eq!(
                read_service_type(&srv_sock, bind_addr),
                MACOS_NET_SERVICE_TYPE_VI
            );
        }

        // End-to-end role check through FastInputChannel::new.
        let mat = test_key_material(0x5A);
        let init_sock = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let resp_sock = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let (ch_init, _rx_init, _fb_init) = FastInputChannel::new(&mat, true, init_sock.clone());
        let (ch_resp, _rx_resp, _fb_resp) = FastInputChannel::new(&mat, false, resp_sock.clone());
        assert_eq!(
            read_service_type(&init_sock, "FastInputChannel initiator"),
            MACOS_NET_SERVICE_TYPE_VO
        );
        assert_eq!(
            read_service_type(&resp_sock, "FastInputChannel responder"),
            MACOS_NET_SERVICE_TYPE_VI
        );
        ch_init.deactivate();
        ch_resp.deactivate();
    }

    #[test]
    fn classify_fast_input_marks_trackpad_ended_and_momentum_end_as_release() {
        use crate::common::input::*;

        let make_trackpad = |phase: i32| {
            let mut msg = Message::new();
            msg.set_mouse_event(MouseEvent {
                mask: MOUSE_TYPE_TRACKPAD | (phase << MOUSE_SCROLL_PHASE_SHIFT),
                ..Default::default()
            });
            msg
        };

        assert_eq!(
            classify_fast_input(&make_trackpad(MOUSE_SCROLL_PHASE_BEGAN)),
            Some((VRI1_KIND_RELIABLE_INPUT, false))
        );
        assert_eq!(
            classify_fast_input(&make_trackpad(MOUSE_SCROLL_PHASE_CHANGED)),
            Some((VRI1_KIND_RELIABLE_INPUT, false))
        );
        assert_eq!(
            classify_fast_input(&make_trackpad(MOUSE_SCROLL_PHASE_ENDED)),
            Some((VRI1_KIND_RELIABLE_INPUT, true))
        );
        assert_eq!(
            classify_fast_input(&make_trackpad(MOUSE_SCROLL_PHASE_MOMENTUM_BEGIN)),
            Some((VRI1_KIND_RELIABLE_INPUT, false))
        );
        assert_eq!(
            classify_fast_input(&make_trackpad(MOUSE_SCROLL_PHASE_MOMENTUM_CONTINUE)),
            Some((VRI1_KIND_RELIABLE_INPUT, false))
        );
        assert_eq!(
            classify_fast_input(&make_trackpad(MOUSE_SCROLL_PHASE_MOMENTUM_END)),
            Some((VRI1_KIND_RELIABLE_INPUT, true))
        );
    }

    #[tokio::test]
    async fn release_fallback_delivers_unacked_mouse_up_key_up_and_trackpad_ended_over_fallback_rx() {
        use crate::common::input::*;

        let a = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let b = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();

        let mat = test_key_material(0x71);
        let (ch_c, _rx_c, mut fb_c) = FastInputChannel::new(&mat, true, a.clone());

        // Drop 100% of UDP packets (peer never ACKs): MouseUp, KeyUp, Trackpad ended must each
        // emit onto fallback_rx after retries (35ms) + ACK grace (80ms) = ~115ms.
        let mut mouse_up = Message::new();
        mouse_up.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_UP | (MOUSE_BUTTON_RIGHT << 3),
            ..Default::default()
        });
        let mut key_up = Message::new();
        key_up.set_key_event(KeyEvent {
            down: false,
            press: false,
            union: Some(key_event::Union::Chr('a' as u32)),
            ..Default::default()
        });
        let mut trackpad_ended = Message::new();
        trackpad_ended.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_TRACKPAD | (MOUSE_SCROLL_PHASE_ENDED << MOUSE_SCROLL_PHASE_SHIFT),
            ..Default::default()
        });

        assert!(ch_c.try_send(&a, &mouse_up).is_some());
        assert!(ch_c.try_send(&a, &key_up).is_some());
        assert!(ch_c.try_send(&a, &trackpad_ended).is_some());

        // Should NOT fire prematurely before retries + grace (~115ms)
        assert!(
            time::timeout(Duration::from_millis(60), fb_c.recv())
                .await
                .is_err(),
            "release fallback must wait for retries + 80ms ACK grace window"
        );

        let fb1 = time::timeout(Duration::from_millis(300), fb_c.recv())
            .await
            .expect("mouse_up fallback timed out")
            .expect("fallback channel closed");
        let fb2 = time::timeout(Duration::from_millis(300), fb_c.recv())
            .await
            .expect("key_up fallback timed out")
            .expect("fallback channel closed");
        let fb3 = time::timeout(Duration::from_millis(300), fb_c.recv())
            .await
            .expect("trackpad_ended fallback timed out")
            .expect("fallback channel closed");

        assert!(matches!(
            fb1.union,
            Some(message::Union::MouseEvent(m))
                if m.mask == (MOUSE_TYPE_UP | (MOUSE_BUTTON_RIGHT << 3))
        ));
        assert!(matches!(
            fb2.union,
            Some(message::Union::KeyEvent(k))
                if !k.down && !k.press && k.union == Some(key_event::Union::Chr('a' as u32))
        ));
        assert!(matches!(
            fb3.union,
            Some(message::Union::MouseEvent(m))
                if m.mask == (MOUSE_TYPE_TRACKPAD | (MOUSE_SCROLL_PHASE_ENDED << MOUSE_SCROLL_PHASE_SHIFT))
        ));

        ch_c.deactivate();
    }

    #[tokio::test]
    async fn release_fallback_suppresses_stale_release_when_same_target_repressed_but_keeps_other_target() {
        use crate::common::input::*;

        let a = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let b = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();

        let mat = test_key_material(0x72);
        let (ch_c, _rx_c, mut fb_c) = FastInputChannel::new(&mat, true, a.clone());

        // Left Down (seq 1) -> Left Up (seq 2, unacked) -> Right Up (seq 3, unacked) ->
        // Left Down again (seq 4, supersedes seq 2!).
        let mut left_down = Message::new();
        left_down.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_DOWN | (MOUSE_BUTTON_LEFT << 3),
            ..Default::default()
        });
        let mut left_up = Message::new();
        left_up.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_UP | (MOUSE_BUTTON_LEFT << 3),
            ..Default::default()
        });
        let mut right_up = Message::new();
        right_up.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_UP | (MOUSE_BUTTON_RIGHT << 3),
            ..Default::default()
        });

        assert!(ch_c.try_send(&a, &left_down).is_some());
        assert!(ch_c.try_send(&a, &left_up).is_some());
        assert!(ch_c.try_send(&a, &right_up).is_some());
        // Repress Left during the 80ms grace window: stale Left Up MUST be suppressed,
        // while unrelated Right Up MUST still be delivered over fallback_rx.
        assert!(ch_c.try_send(&a, &left_down).is_some());

        let fb = time::timeout(Duration::from_millis(350), fb_c.recv())
            .await
            .expect("right_up fallback timed out")
            .expect("fallback channel closed");
        assert!(matches!(
            fb.union,
            Some(message::Union::MouseEvent(m))
                if m.mask == (MOUSE_TYPE_UP | (MOUSE_BUTTON_RIGHT << 3))
        ));

        // Ensure stale Left Up was NOT emitted!
        let extra = time::timeout(Duration::from_millis(180), fb_c.recv()).await;
        assert!(
            extra.is_err(),
            "stale Left Up superseded by newer Left Down must be suppressed"
        );

        ch_c.deactivate();
    }

    #[tokio::test]
    async fn clean_network_acks_produce_zero_fallback_and_never_open_circuit_breaker() {
        use crate::common::input::*;

        let a = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let b = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();

        let mat = test_key_material(0x73);
        let (ch_c, _rx_c, mut fb_c) = FastInputChannel::new(&mat, true, a.clone());
        let (ch_s, mut rx_s, _fb_s) = FastInputChannel::new(&mat, false, b.clone());

        let mut buf = [0u8; 1024];
        for i in 0..5 {
            let mut msg = Message::new();
            msg.set_mouse_event(MouseEvent {
                mask: if i % 2 == 0 {
                    MOUSE_TYPE_DOWN | (MOUSE_BUTTON_LEFT << 3)
                } else {
                    MOUSE_TYPE_UP | (MOUSE_BUTTON_LEFT << 3)
                },
                ..Default::default()
            });
            assert!(ch_c.try_send(&a, &msg).is_some());
            let n = time::timeout(Duration::from_millis(200), b.recv(&mut buf))
                .await
                .unwrap()
                .unwrap();
            let ack = ch_s.on_udp_packet(&buf[..n]).expect("expected ACK");
            let _ = rx_s.recv().await.unwrap();
            assert!(ch_c.on_udp_packet(&ack).is_none());
        }

        // Wait past retry + grace window to confirm zero spurious fallbacks and closed circuit.
        let extra = time::timeout(Duration::from_millis(180), fb_c.recv()).await;
        assert!(extra.is_err(), "clean ACKed network must produce zero KCP fallbacks");
        assert!(!ch_c.is_circuit_open(), "clean ACKed network must keep circuit closed");

        ch_c.deactivate();
        ch_s.deactivate();
    }

    #[tokio::test]
    async fn three_consecutive_unacked_reliable_inputs_open_circuit_and_reset_on_ack() {
        use crate::common::input::*;

        let a = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let b = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();

        let mat = test_key_material(0x74);
        let (ch_c, _rx_c, mut fb_c) = FastInputChannel::new(&mat, true, a.clone());
        let (ch_s, mut rx_s, _fb_s) = FastInputChannel::new(&mat, false, b.clone());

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
        let mut move_msg = Message::new();
        move_msg.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_MOVE,
            x: 100,
            y: 200,
            ..Default::default()
        });
        let mut probe = Message::new();
        probe.set_test_delay(TestDelay {
            time: 1234,
            ..Default::default()
        });

        // 2 consecutive unacked Downs (non-release -> no KCP fallback, count=2 < 3)
        assert!(ch_c.try_send(&a, &down).is_some());
        assert!(ch_c.try_send(&a, &down).is_some());
        time::sleep(Duration::from_millis(150)).await;
        assert!(!ch_c.is_circuit_open(), "2 unacked must not open threshold-3 circuit");
        assert!(fb_c.try_recv().is_err(), "stale Down must never emit KCP fallback");

        // Drain UDP socket and deliver a 3rd packet WITH ACK -> resets consecutive counter to 0!
        let mut buf = [0u8; 1024];
        while b.try_recv(&mut buf).is_ok() {}
        assert!(ch_c.try_send(&a, &down).is_some());
        let n = time::timeout(Duration::from_millis(200), b.recv(&mut buf))
            .await
            .unwrap()
            .unwrap();
        let ack = ch_s.on_udp_packet(&buf[..n]).expect("expected ACK");
        let _ = rx_s.try_recv();
        assert!(ch_c.on_udp_packet(&ack).is_none());

        // Now simulate a VRI1 blackhole: 3 consecutive unacked reliable inputs (2 Downs + 1 Up).
        assert!(ch_c.try_send(&a, &down).is_some());
        assert!(ch_c.try_send(&a, &down).is_some());
        assert!(ch_c.try_send(&a, &up).is_some());

        // The Up must still be rescued via fallback_rx, and circuit must open after the 3rd expires!
        let rescued_up = time::timeout(Duration::from_millis(350), fb_c.recv())
            .await
            .expect("Up fallback timed out")
            .expect("fallback channel closed");
        assert!(matches!(
            rescued_up.union,
            Some(message::Union::MouseEvent(m))
                if m.mask == (MOUSE_TYPE_UP | (MOUSE_BUTTON_LEFT << 3))
        ));

        // Poll briefly for atomic circuit_open update right after fallback send.
        let mut opened = false;
        for _ in 0..20 {
            if ch_c.is_circuit_open() {
                opened = true;
                break;
            }
            time::sleep(Duration::from_millis(10)).await;
        }
        assert!(
            opened,
            "3 consecutive unacked reliable inputs must open VRI1 circuit breaker"
        );

        // Once circuit_open == true, ALL outbound fast-input types return None (transparent KCP fallback).
        assert!(ch_c.try_send(&a, &move_msg).is_none());
        assert!(ch_c.try_send(&a, &down).is_none());
        assert!(ch_c.try_send(&a, &up).is_none());
        assert!(ch_c.try_send(&a, &probe).is_none());

        ch_c.deactivate();
        ch_s.deactivate();
    }

    #[test]
    fn rtt_estimator_enforces_80ms_floor_500ms_ceiling_and_tracks_cellular_rtt() {
        let mut est = RttEstimator::default();
        // Cold start stays at 80ms floor.
        assert_eq!(est.effective_grace(), ACK_FALLBACK_GRACE);

        // Low-RTT LAN stays clamped at 80ms floor.
        est.observe(Duration::from_millis(2));
        assert_eq!(est.effective_grace(), ACK_FALLBACK_GRACE);

        // Cellular 130ms RTT adapts cleanly above 130ms and converges around 150-200ms.
        let mut cell = RttEstimator::default();
        cell.observe(Duration::from_millis(130));
        let first = cell.effective_grace();
        assert!(
            first >= Duration::from_millis(150) && first <= ACK_FALLBACK_GRACE_MAX,
            "first 130ms sample grace={first:?}"
        );
        for _ in 0..16 {
            cell.observe(Duration::from_millis(130));
        }
        let steady = cell.effective_grace();
        assert!(
            steady >= Duration::from_millis(145) && steady <= Duration::from_millis(220),
            "steady 130ms grace={steady:?}"
        );

        // Extreme RTT is capped at 500ms ceiling so blackhole detection remains bounded.
        let mut slow = RttEstimator::default();
        slow.observe(Duration::from_millis(800));
        assert_eq!(slow.effective_grace(), ACK_FALLBACK_GRACE_MAX);
    }

    #[tokio::test]
    async fn high_rtt_130ms_60hz_trackpad_scroll_and_click_produce_zero_fallback_and_stay_closed() {
        use crate::common::input::*;

        let a = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let b = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();

        let mat = test_key_material(0x75);
        let (ch_c, _rx_c, mut fb_c) = FastInputChannel::new(&mat, true, a.clone());
        let (ch_s, mut rx_s, _fb_s) = FastInputChannel::new(&mat, false, b.clone());

        // Background task simulates a 0%-loss, 130ms RTT cellular/WAN link (65ms each way).
        let b_rx = b.clone();
        let ch_s_bg = ch_s.clone();
        let ch_c_bg = ch_c.clone();
        let stop = Arc::new(AtomicBool::new(false));
        let stop_bg = stop.clone();
        let relay = tokio::spawn(async move {
            let mut buf = [0u8; 1024];
            while !stop_bg.load(Ordering::Relaxed) {
                match time::timeout(Duration::from_millis(20), b_rx.recv(&mut buf)).await {
                    Ok(Ok(n)) => {
                        let pkt = buf[..n].to_vec();
                        let ch_s_in = ch_s_bg.clone();
                        let ch_c_in = ch_c_bg.clone();
                        let stop_in = stop_bg.clone();
                        tokio::spawn(async move {
                            time::sleep(Duration::from_millis(65)).await;
                            if stop_in.load(Ordering::Relaxed) {
                                return;
                            }
                            if let Some(ack_pkt) = ch_s_in.on_udp_packet(&pkt) {
                                time::sleep(Duration::from_millis(65)).await;
                                if !stop_in.load(Ordering::Relaxed) {
                                    let _ = ch_c_in.on_udp_packet(&ack_pkt);
                                }
                            }
                        });
                    }
                    _ => {}
                }
            }
        });

        // 1. Single initial click warms RttEstimator naturally via real 130ms INPUT_ACK.
        let mut down = Message::new();
        down.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_DOWN | (MOUSE_BUTTON_LEFT << 3),
            ..Default::default()
        });
        assert!(ch_c.try_send(&a, &down).is_some());
        time::sleep(Duration::from_millis(180)).await;
        assert!(!ch_c.is_circuit_open());

        // 2. 60Hz Trackpad scroll burst (17ms spacing) + ENDED + MouseDown/MouseUp on 130ms RTT.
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
                y: 12,
                ..Default::default()
            });
            assert!(ch_c.try_send(&a, &tp).is_some());
            time::sleep(Duration::from_millis(17)).await;
        }
        let mut up = Message::new();
        up.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_UP | (MOUSE_BUTTON_LEFT << 3),
            ..Default::default()
        });
        assert!(ch_c.try_send(&a, &down).is_some());
        time::sleep(Duration::from_millis(17)).await;
        assert!(ch_c.try_send(&a, &up).is_some());

        // Wait past full 130ms RTT + margin: verify ZERO redundant KCP fallback & circuit stays closed!
        let spurious = time::timeout(Duration::from_millis(260), fb_c.recv()).await;
        assert!(
            spurious.is_err(),
            "0%-loss 130ms RTT link must emit zero redundant KCP fallbacks"
        );
        assert!(
            !ch_c.is_circuit_open(),
            "0%-loss 130ms RTT 60Hz scroll must never trip circuit breaker"
        );

        // Drain delivered server messages to confirm end-to-end delivery.
        let mut delivered = 0usize;
        while rx_s.try_recv().is_ok() {
            delivered += 1;
        }
        assert!(delivered >= 8, "expected all scroll+click events delivered, got {delivered}");

        stop.store(true, Ordering::Relaxed);
        let _ = relay.await;
        ch_c.deactivate();
        ch_s.deactivate();
    }

    #[tokio::test]
    async fn high_rtt_130ms_channel_still_rescues_release_and_opens_circuit_on_blackhole() {
        use crate::common::input::*;

        let a = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let b = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();

        let mat = test_key_material(0x76);
        let (ch_c, _rx_c, mut fb_c) = FastInputChannel::new(&mat, true, a.clone());

        // Seed steady 130ms RTT samples (converges effective_grace to ~150-200ms).
        for _ in 0..8 {
            ch_c.observe_rtt_sample(Duration::from_millis(130));
        }

        // Now enter a 100% blackhole (peer drops all packets, zero ACKs returned).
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

        assert!(ch_c.try_send(&a, &down).is_some());
        assert!(ch_c.try_send(&a, &down).is_some());
        assert!(ch_c.try_send(&a, &up).is_some());

        // Release must still be rescued via fallback_rx within bounded adaptive grace (<= 535ms).
        let rescued = time::timeout(Duration::from_millis(750), fb_c.recv())
            .await
            .expect("blackhole release fallback timed out on 130ms-calibrated channel")
            .expect("fallback channel closed");
        assert!(matches!(
            rescued.union,
            Some(message::Union::MouseEvent(m))
                if m.mask == (MOUSE_TYPE_UP | (MOUSE_BUTTON_LEFT << 3))
        ));

        let mut opened = false;
        for _ in 0..30 {
            if ch_c.is_circuit_open() {
                opened = true;
                break;
            }
            time::sleep(Duration::from_millis(10)).await;
        }
        assert!(
            opened,
            "130ms-calibrated channel must still open circuit breaker on 3 consecutive blackhole inputs"
        );
        assert!(ch_c.try_send(&a, &down).is_none());

        ch_c.deactivate();
    }

    #[tokio::test]
    async fn lan_2ms_initial_rtt_keeps_80ms_floor_for_fast_blackhole_fallback() {
        use crate::common::input::*;

        let a = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let b = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        a.connect(b.local_addr().unwrap()).await.unwrap();
        b.connect(a.local_addr().unwrap()).await.unwrap();

        let mat = test_key_material(0x77);
        let (ch_c, _rx_c, mut fb_c) = FastInputChannel::new_with_initial_rtt(
            &mat,
            true,
            a.clone(),
            Some(Duration::from_millis(2)),
        );

        let mut up = Message::new();
        up.set_mouse_event(MouseEvent {
            mask: MOUSE_TYPE_UP | (MOUSE_BUTTON_LEFT << 3),
            ..Default::default()
        });
        assert!(ch_c.try_send(&a, &up).is_some());

        // Must stay at 80ms floor (35ms retry + 80ms grace = ~115ms), NOT slowed down.
        let rescued = time::timeout(Duration::from_millis(250), fb_c.recv())
            .await
            .expect("LAN 2ms initial_rtt must keep fast ~115ms fallback")
            .expect("fallback channel closed");
        assert!(matches!(
            rescued.union,
            Some(message::Union::MouseEvent(m))
                if m.mask == (MOUSE_TYPE_UP | (MOUSE_BUTTON_LEFT << 3))
        ));

        ch_c.deactivate();
    }
}
