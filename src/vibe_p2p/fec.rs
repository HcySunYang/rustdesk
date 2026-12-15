use std::{
    collections::VecDeque,
    time::{Duration, Instant},
};

pub const VRF1_MAGIC: &[u8; 4] = b"VRF1";
pub const VRF1_HDR_LEN: usize = 12;
pub const VRF1_FLAG_SHARD: u8 = 0x00;
pub const VRF1_FLAG_FEEDBACK: u8 = 0x01;

pub const MAX_FEC_DATA_SHARDS: usize = 16;
pub const MAX_FEC_PARITY_SHARDS: usize = 4;
pub const MAX_FEC_PAYLOAD_LEN: usize = 1450;
pub const MAX_ACTIVE_GROUPS: usize = 128;
/// Strict heap byte ceiling across all buffered incomplete FEC groups (anti-DoS guard).
pub const MAX_ACTIVE_BUFFER_BYTES: usize = 2 * 1024 * 1024;
pub const FEC_TAIL_FLUSH_MS: u64 = 8;

const FEC_DOWNGRADE_STREAK_REQUIRED: u8 = 2;
const FEC_FEEDBACK_IDLE_TIMEOUT: Duration = Duration::from_secs(5);
const FEC_GROUP_SETTLE_AGE: Duration = Duration::from_millis(120);

const fn build_gf_tables() -> ([u8; 512], [u8; 256]) {
    let mut exp = [0u8; 512];
    let mut log = [0u8; 256];
    let mut x: u16 = 1;
    let mut i: usize = 0;
    while i < 255 {
        exp[i] = x as u8;
        log[x as usize] = i as u8;
        x <<= 1;
        if (x & 0x100) != 0 {
            x ^= 0x11D;
        }
        i += 1;
    }
    let mut j: usize = 255;
    while j < 512 {
        exp[j] = exp[j - 255];
        j += 1;
    }
    (exp, log)
}

const GF_TABLES: ([u8; 512], [u8; 256]) = build_gf_tables();
const GF_EXP: &[u8; 512] = &GF_TABLES.0;
const GF_LOG: &[u8; 256] = &GF_TABLES.1;

#[inline]
fn gf_mul(a: u8, b: u8) -> u8 {
    if a == 0 || b == 0 {
        0
    } else {
        GF_EXP[GF_LOG[a as usize] as usize + GF_LOG[b as usize] as usize]
    }
}

#[inline]
fn gf_inv(a: u8) -> u8 {
    debug_assert!(a != 0);
    if a == 0 {
        0
    } else {
        GF_EXP[255 - GF_LOG[a as usize] as usize]
    }
}

#[inline]
fn gf_mul_add_slice(dst: &mut [u8], src: &[u8], coeff: u8) {
    if coeff == 0 {
        return;
    }
    if coeff == 1 {
        for (d, &s) in dst.iter_mut().zip(src.iter()) {
            *d ^= s;
        }
        return;
    }
    let log_c = GF_LOG[coeff as usize] as usize;
    for (d, &s) in dst.iter_mut().zip(src.iter()) {
        if s != 0 {
            *d ^= GF_EXP[GF_LOG[s as usize] as usize + log_c];
        }
    }
}

/// Cauchy matrix entry `C[parity_idx][data_idx] = 1 / ((16 + parity_idx) XOR data_idx)`.
/// Disjoint sets `{16..20}` and `{0..16}` guarantee every square submatrix is invertible over
/// `GF(2^8)` for any `1 <= K <= 16`, `1 <= P <= 4`, independent of partial-group `actual_k`.
#[inline]
fn cauchy_coeff(parity_idx: usize, data_idx: usize) -> u8 {
    let x = (MAX_FEC_DATA_SHARDS + parity_idx) as u8;
    let y = data_idx as u8;
    gf_inv(x ^ y)
}

/// Inverts an `m x m` (`1 <= m <= 4`) matrix over `GF(2^8)` via Gauss-Jordan elimination.
fn invert_gf_matrix(mut mat: [[u8; MAX_FEC_PARITY_SHARDS]; MAX_FEC_PARITY_SHARDS], m: usize) -> Option<[[u8; MAX_FEC_PARITY_SHARDS]; MAX_FEC_PARITY_SHARDS]> {
    if m == 0 || m > MAX_FEC_PARITY_SHARDS {
        return None;
    }
    let mut inv = [[0u8; MAX_FEC_PARITY_SHARDS]; MAX_FEC_PARITY_SHARDS];
    for i in 0..m {
        inv[i][i] = 1;
    }

    for col in 0..m {
        let mut pivot_row = None;
        for r in col..m {
            if mat[r][col] != 0 {
                pivot_row = Some(r);
                break;
            }
        }
        let pivot_row = pivot_row?;
        if pivot_row != col {
            mat.swap(col, pivot_row);
            inv.swap(col, pivot_row);
        }

        let pivot_inv = gf_inv(mat[col][col]);
        if pivot_inv != 1 {
            for j in 0..m {
                mat[col][j] = gf_mul(mat[col][j], pivot_inv);
                inv[col][j] = gf_mul(inv[col][j], pivot_inv);
            }
        }

        for r in 0..m {
            if r == col {
                continue;
            }
            let factor = mat[r][col];
            if factor != 0 {
                for j in 0..m {
                    mat[r][j] ^= gf_mul(factor, mat[col][j]);
                    inv[r][j] ^= gf_mul(factor, inv[col][j]);
                }
            }
        }
    }
    Some(inv)
}

/// Encodes `parity_count` (`1..=MAX_FEC_PARITY_SHARDS`) Cauchy RS parity shards over
/// `data_shards` (`1..=MAX_FEC_DATA_SHARDS`). Each data shard is virtually prefixed with its
/// 2-byte big-endian length so variable-length tail shards recover losslessly.
pub(crate) fn rs_encode_block(data_shards: &[&[u8]], parity_count: usize) -> Vec<Vec<u8>> {
    let actual_k = data_shards.len();
    if actual_k == 0
        || actual_k > MAX_FEC_DATA_SHARDS
        || parity_count == 0
        || parity_count > MAX_FEC_PARITY_SHARDS
    {
        return Vec::new();
    }
    let max_len = data_shards.iter().map(|s| s.len()).max().unwrap_or(0);
    if max_len == 0 || max_len > MAX_FEC_PAYLOAD_LEN {
        return Vec::new();
    }
    let virtual_len = 2 + max_len;
    let mut parity_vecs = vec![vec![0u8; virtual_len]; parity_count];
    let mut virtual_shard = vec![0u8; virtual_len];

    for (d_idx, payload) in data_shards.iter().enumerate() {
        let len_bytes = (payload.len() as u16).to_be_bytes();
        virtual_shard[0] = len_bytes[0];
        virtual_shard[1] = len_bytes[1];
        virtual_shard[2..2 + payload.len()].copy_from_slice(payload);
        for b in &mut virtual_shard[2 + payload.len()..] {
            *b = 0;
        }
        for (p_idx, parity) in parity_vecs.iter_mut().enumerate() {
            let coeff = cauchy_coeff(p_idx, d_idx);
            gf_mul_add_slice(parity, &virtual_shard, coeff);
        }
    }
    parity_vecs
}

/// Recovers all missing data shards in a Cauchy RS block of `actual_k` (`1..=MAX_FEC_DATA_SHARDS`)
/// shards from `received_data` and `received_parity` (`(parity_idx, parity_bytes)`).
/// Returns `Some(Vec<(data_idx, recovered_bytes)>)` on atomic success, or `None` if unrecoverable.
pub(crate) fn rs_recover_block(
    actual_k: usize,
    received_data: &[Option<&[u8]>],
    received_parity: &[(usize, &[u8])],
    max_payload_len: usize,
) -> Option<Vec<(usize, Vec<u8>)>> {
    if actual_k == 0
        || actual_k > MAX_FEC_DATA_SHARDS
        || received_data.len() != actual_k
        || max_payload_len == 0
        || max_payload_len > MAX_FEC_PAYLOAD_LEN
    {
        return None;
    }

    let mut missing_indices = [0usize; MAX_FEC_PARITY_SHARDS];
    let mut missing_count = 0usize;
    for (d, slot) in received_data.iter().enumerate() {
        if slot.is_none() {
            if missing_count >= MAX_FEC_PARITY_SHARDS {
                return None;
            }
            missing_indices[missing_count] = d;
            missing_count += 1;
        }
    }
    if missing_count == 0 {
        return Some(Vec::new());
    }
    if received_parity.len() < missing_count {
        return None;
    }

    let mut chosen_parities = [0usize; MAX_FEC_PARITY_SHARDS];
    let mut chosen_slices: [&[u8]; MAX_FEC_PARITY_SHARDS] = [&[]; MAX_FEC_PARITY_SHARDS];
    let mut shard_len = 0usize;
    let mut p_pos = 0usize;
    let mut seen_p_mask = 0u8;
    for &(p_idx, p_bytes) in received_parity {
        if p_idx >= MAX_FEC_PARITY_SHARDS || (seen_p_mask & (1u8 << p_idx)) != 0 {
            continue;
        }
        if p_bytes.len() < 3 || p_bytes.len() > 2 + max_payload_len {
            return None;
        }
        if shard_len == 0 {
            shard_len = p_bytes.len();
        } else if p_bytes.len() != shard_len {
            return None;
        }
        seen_p_mask |= 1u8 << p_idx;
        chosen_parities[p_pos] = p_idx;
        chosen_slices[p_pos] = p_bytes;
        p_pos += 1;
        if p_pos == missing_count {
            break;
        }
    }
    if p_pos != missing_count || shard_len < 3 {
        return None;
    }

    let mut submat = [[0u8; MAX_FEC_PARITY_SHARDS]; MAX_FEC_PARITY_SHARDS];
    for row in 0..missing_count {
        for col in 0..missing_count {
            submat[row][col] = cauchy_coeff(chosen_parities[row], missing_indices[col]);
        }
    }
    let inv = invert_gf_matrix(submat, missing_count)?;

    let mut rhs: Vec<Vec<u8>> = Vec::with_capacity(missing_count);
    for row in 0..missing_count {
        rhs.push(chosen_slices[row].to_vec());
    }

    let mut virtual_buf = vec![0u8; shard_len];
    for (d, slot) in received_data.iter().enumerate() {
        if let Some(data_bytes) = slot {
            if 2 + data_bytes.len() > shard_len {
                return None;
            }
            let len_bytes = (data_bytes.len() as u16).to_be_bytes();
            virtual_buf[0] = len_bytes[0];
            virtual_buf[1] = len_bytes[1];
            virtual_buf[2..2 + data_bytes.len()].copy_from_slice(data_bytes);
            for b in &mut virtual_buf[2 + data_bytes.len()..] {
                *b = 0;
            }
            for row in 0..missing_count {
                let coeff = cauchy_coeff(chosen_parities[row], d);
                gf_mul_add_slice(&mut rhs[row], &virtual_buf, coeff);
            }
        }
    }

    let mut solved = Vec::with_capacity(missing_count);
    let mut recovered_vec = vec![0u8; shard_len];
    for col in 0..missing_count {
        for b in &mut recovered_vec {
            *b = 0;
        }
        for row in 0..missing_count {
            gf_mul_add_slice(&mut recovered_vec, &rhs[row], inv[col][row]);
        }
        let payload_len = u16::from_be_bytes([recovered_vec[0], recovered_vec[1]]) as usize;
        if payload_len == 0 || payload_len > max_payload_len || 2 + payload_len > shard_len {
            return None;
        }
        solved.push((missing_indices[col], recovered_vec[2..2 + payload_len].to_vec()));
    }
    Some(solved)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FecMode {
    Bypass,
    Rs10_1,
    Rs10_2,
    Rs8_3,
}

impl FecMode {
    pub fn from_raw_loss_bps(raw_loss_bps: u16) -> Self {
        let bps = raw_loss_bps.min(10_000);
        if bps < 50 {
            Self::Bypass
        } else if bps <= 250 {
            Self::Rs10_1
        } else if bps <= 600 {
            Self::Rs10_2
        } else {
            Self::Rs8_3
        }
    }

    pub fn from_kp(k: u8, p: u8) -> Self {
        match (k, p) {
            (_, 1) => Self::Rs10_1,
            (_, 2) => Self::Rs10_2,
            (_, p) if p >= 3 => Self::Rs8_3,
            _ => Self::Bypass,
        }
    }

    pub fn params(self) -> Option<(u8, u8)> {
        match self {
            Self::Bypass => None,
            Self::Rs10_1 => Some((10, 1)),
            Self::Rs10_2 => Some((10, 2)),
            Self::Rs8_3 => Some((8, 3)),
        }
    }

    pub fn level(self) -> u8 {
        match self {
            Self::Bypass => 0,
            Self::Rs10_1 => 1,
            Self::Rs10_2 => 2,
            Self::Rs8_3 => 3,
        }
    }

    pub fn from_level(level: u8) -> Self {
        match level {
            1 => Self::Rs10_1,
            2 => Self::Rs10_2,
            3 => Self::Rs8_3,
            _ => Self::Bypass,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Bypass => "bypass",
            Self::Rs10_1 => "10:1",
            Self::Rs10_2 => "10:2",
            Self::Rs8_3 => "8:3",
        }
    }
}

/// Encodes a 12-byte `VRF1` downlink raw-loss feedback packet (`flags = 0x01` at byte `[11]`).
pub fn encode_feedback_packet(raw_loss_bps: u16, recovered_delta: u32) -> [u8; VRF1_HDR_LEN] {
    let clamped_bps = raw_loss_bps.min(10_000);
    let mut pkt = [0u8; VRF1_HDR_LEN];
    pkt[0..4].copy_from_slice(VRF1_MAGIC);
    pkt[4..6].copy_from_slice(&clamped_bps.to_be_bytes());
    pkt[6] = 0;
    pkt[7..11].copy_from_slice(&recovered_delta.to_be_bytes());
    pkt[11] = VRF1_FLAG_FEEDBACK;
    pkt
}

/// Decodes a 12-byte `VRF1` downlink raw-loss feedback packet into `(raw_loss_bps, recovered_delta)`.
pub fn decode_feedback_packet(buf: &[u8]) -> Option<(u16, u32)> {
    if buf.len() != VRF1_HDR_LEN || &buf[0..4] != VRF1_MAGIC || buf[11] != VRF1_FLAG_FEEDBACK {
        return None;
    }
    let raw_loss_bps = u16::from_be_bytes([buf[4], buf[5]]).min(10_000);
    let recovered_delta = u32::from_be_bytes([buf[7], buf[8], buf[9], buf[10]]);
    Some((raw_loss_bps, recovered_delta))
}

#[inline]
pub fn is_vrf1_packet(buf: &[u8]) -> bool {
    buf.len() >= VRF1_HDR_LEN && &buf[0..4] == VRF1_MAGIC
}

pub struct FecEncoder {
    next_group_id: u32,
    mode: FecMode,
    clean_downgrade_streak: u8,
    last_feedback_at: Option<Instant>,
    pending_group_id: u32,
    pending_k: u8,
    pending_p: u8,
    pending_shards: Vec<Vec<u8>>,
    pending_first_at: Option<Instant>,
    pending_max_len: usize,
}

impl Default for FecEncoder {
    fn default() -> Self {
        Self::new()
    }
}

impl FecEncoder {
    pub fn new() -> Self {
        Self {
            next_group_id: 1,
            mode: FecMode::Bypass,
            clean_downgrade_streak: 0,
            last_feedback_at: None,
            pending_group_id: 0,
            pending_k: 0,
            pending_p: 0,
            pending_shards: Vec::with_capacity(MAX_FEC_DATA_SHARDS),
            pending_first_at: None,
            pending_max_len: 0,
        }
    }

    pub fn mode(&self) -> FecMode {
        self.mode
    }

    #[cfg(test)]
    pub fn set_mode_for_test(&mut self, mode: FecMode) {
        self.mode = mode;
        self.clean_downgrade_streak = 0;
    }

    fn alloc_group_id(&mut self) -> u32 {
        let gid = self.next_group_id;
        self.next_group_id = self.next_group_id.wrapping_add(1);
        if self.next_group_id == 0 {
            self.next_group_id = 1;
        }
        gid
    }

    /// Updates adaptive redundancy profile from peer raw-loss feedback.
    /// Upgrades immediately on higher raw loss; downgrades after 2 clean intervals (hysteresis).
    /// Returns any parity packets flushed if an active partial group had to close on mode change.
    pub fn on_peer_feedback(&mut self, raw_loss_bps: u16, now: Instant) -> Vec<Vec<u8>> {
        self.last_feedback_at = Some(now);
        let target = FecMode::from_raw_loss_bps(raw_loss_bps);
        let new_mode = if target.level() > self.mode.level() {
            self.clean_downgrade_streak = 0;
            target
        } else if target.level() < self.mode.level() {
            self.clean_downgrade_streak = self.clean_downgrade_streak.saturating_add(1);
            if self.clean_downgrade_streak >= FEC_DOWNGRADE_STREAK_REQUIRED {
                self.clean_downgrade_streak = 0;
                target
            } else {
                self.mode
            }
        } else {
            self.clean_downgrade_streak = 0;
            self.mode
        };

        if new_mode != self.mode {
            let flushed = self.flush_pending();
            self.mode = new_mode;
            flushed
        } else {
            Vec::new()
        }
    }

    /// Drops back to `Bypass` if no peer feedback has arrived for 5 seconds.
    pub fn on_idle_tick(&mut self, now: Instant) -> Vec<Vec<u8>> {
        if self.mode == FecMode::Bypass {
            return Vec::new();
        }
        let timed_out = self
            .last_feedback_at
            .is_some_and(|t| now.saturating_duration_since(t) >= FEC_FEEDBACK_IDLE_TIMEOUT);
        if timed_out {
            let flushed = self.flush_pending();
            self.mode = FecMode::Bypass;
            self.clean_downgrade_streak = 0;
            flushed
        } else {
            Vec::new()
        }
    }

    /// Encodes one outbound KCP UDP datagram.
    /// - In `Bypass` mode (or if payload exceeds `MAX_FEC_PAYLOAD_LEN`), returns raw payload directly
    ///   with 0% overhead.
    /// - In RS mode, returns the data shard immediately (0 ms delay) plus `P` parity shards when
    ///   the group reaches `K` data shards.
    pub fn encode_packet(&mut self, payload: &[u8], now: Instant) -> Vec<Vec<u8>> {
        if payload.is_empty() || payload.len() > MAX_FEC_PAYLOAD_LEN {
            return vec![payload.to_vec()];
        }
        let Some((k, p)) = self.mode.params() else {
            let mut out = self.flush_pending();
            out.push(payload.to_vec());
            return out;
        };

        if self.pending_shards.is_empty() {
            self.pending_group_id = self.alloc_group_id();
            self.pending_k = k;
            self.pending_p = p;
            self.pending_first_at = Some(now);
            self.pending_max_len = 0;
        }

        let shard_idx = self.pending_shards.len() as u8;
        let mut data_pkt = Vec::with_capacity(VRF1_HDR_LEN + payload.len());
        data_pkt.extend_from_slice(VRF1_MAGIC);
        data_pkt.extend_from_slice(&self.pending_group_id.to_be_bytes());
        data_pkt.push(self.pending_k);
        data_pkt.push(self.pending_p);
        data_pkt.push(shard_idx);
        data_pkt.push(VRF1_FLAG_SHARD);
        data_pkt.extend_from_slice(payload);

        self.pending_shards.push(payload.to_vec());
        if payload.len() > self.pending_max_len {
            self.pending_max_len = payload.len();
        }

        let mut out = Vec::with_capacity(1 + self.pending_p as usize);
        out.push(data_pkt);

        if self.pending_shards.len() >= self.pending_k as usize {
            out.extend(self.flush_pending());
        }
        out
    }

    /// Returns the instant at which the currently buffered partial group should be tail-flushed.
    pub fn next_flush_deadline(&self) -> Option<Instant> {
        if self.pending_shards.is_empty() {
            None
        } else {
            self.pending_first_at
                .map(|t| t + Duration::from_millis(FEC_TAIL_FLUSH_MS))
        }
    }

    /// Flushes a partial group with `actual_k = buffered.len()` if `>= 8 ms` has elapsed since its
    /// first shard.
    pub fn poll_tail_flush(&mut self, now: Instant) -> Vec<Vec<u8>> {
        if self.pending_shards.is_empty() {
            return Vec::new();
        }
        let due = self
            .pending_first_at
            .is_some_and(|t| now.saturating_duration_since(t) >= Duration::from_millis(FEC_TAIL_FLUSH_MS));
        if due {
            self.flush_pending()
        } else {
            Vec::new()
        }
    }

    /// Immediately finalizes any buffered partial group and emits `P` Cauchy parity shards carrying
    /// `data_shards = actual_k`.
    pub fn flush_pending(&mut self) -> Vec<Vec<u8>> {
        let actual_k = self.pending_shards.len();
        if actual_k == 0 {
            return Vec::new();
        }
        let p_count = self.pending_p as usize;
        let group_id = self.pending_group_id;
        let virtual_len = 2 + self.pending_max_len;
        let mut parity_vecs = vec![vec![0u8; virtual_len]; p_count];
        let mut virtual_shard = vec![0u8; virtual_len];

        for (d_idx, payload) in self.pending_shards.iter().enumerate() {
            let len_bytes = (payload.len() as u16).to_be_bytes();
            virtual_shard[0] = len_bytes[0];
            virtual_shard[1] = len_bytes[1];
            virtual_shard[2..2 + payload.len()].copy_from_slice(payload);
            for b in &mut virtual_shard[2 + payload.len()..] {
                *b = 0;
            }
            for (p_idx, parity) in parity_vecs.iter_mut().enumerate() {
                let coeff = cauchy_coeff(p_idx, d_idx);
                gf_mul_add_slice(parity, &virtual_shard, coeff);
            }
        }

        let mut out = Vec::with_capacity(p_count);
        for (p_idx, parity) in parity_vecs.into_iter().enumerate() {
            let mut pkt = Vec::with_capacity(VRF1_HDR_LEN + parity.len());
            pkt.extend_from_slice(VRF1_MAGIC);
            pkt.extend_from_slice(&group_id.to_be_bytes());
            pkt.push(actual_k as u8);
            pkt.push(self.pending_p);
            pkt.push((actual_k + p_idx) as u8);
            pkt.push(VRF1_FLAG_SHARD);
            pkt.extend_from_slice(&parity);
            out.push(pkt);
        }

        self.pending_shards.clear();
        self.pending_first_at = None;
        self.pending_max_len = 0;
        out
    }
}

struct FecGroup {
    group_id: u32,
    provisional_k: u8,
    actual_k: Option<u8>,
    p: u8,
    parity_shard_len: Option<usize>,
    data_shards: [Option<Vec<u8>>; MAX_FEC_DATA_SHARDS],
    delivered_data_mask: u16,
    received_data_mask: u16,
    data_present_count: u8,
    max_seen_data_idx: Option<u8>,
    parity_shards: [Option<Vec<u8>>; MAX_FEC_PARITY_SHARDS],
    received_parity_mask: u8,
    parity_received_count: u8,
    buffered_bytes: usize,
    last_updated: Instant,
    loss_accounted: bool,
}

impl FecGroup {
    fn new(group_id: u32, provisional_k: u8, p: u8, now: Instant) -> Self {
        Self {
            group_id,
            provisional_k,
            actual_k: None,
            p,
            parity_shard_len: None,
            data_shards: std::array::from_fn(|_| None),
            delivered_data_mask: 0,
            received_data_mask: 0,
            data_present_count: 0,
            max_seen_data_idx: None,
            parity_shards: std::array::from_fn(|_| None),
            received_parity_mask: 0,
            parity_received_count: 0,
            buffered_bytes: 0,
            last_updated: now,
            loss_accounted: false,
        }
    }

    fn is_data_complete(&self) -> bool {
        self.actual_k
            .is_some_and(|ak| self.data_present_count >= ak)
    }

    fn release_buffers(&mut self) -> usize {
        if self.buffered_bytes == 0 {
            return 0;
        }
        for slot in &mut self.data_shards {
            *slot = None;
        }
        for slot in &mut self.parity_shards {
            *slot = None;
        }
        std::mem::take(&mut self.buffered_bytes)
    }

    fn is_all_raw_shards_received(&self) -> bool {
        if let Some(ak) = self.actual_k {
            self.received_data_mask.count_ones() as u8 == ak && self.parity_received_count == self.p
        } else {
            false
        }
    }

    fn raw_expected_and_received(&self) -> (u32, u32) {
        let received = self.received_data_mask.count_ones() + self.parity_received_count as u32;
        let expected = if let Some(ak) = self.actual_k {
            ak as u32 + self.p as u32
        } else {
            let est_k = self.max_seen_data_idx.map(|m| m as u32 + 1).unwrap_or(0);
            est_k + self.p as u32
        };
        (expected.max(received), received)
    }

    fn try_recover(&mut self) -> Vec<Vec<u8>> {
        let Some(actual_k) = self.actual_k else {
            return Vec::new();
        };
        let Some(shard_len) = self.parity_shard_len else {
            return Vec::new();
        };
        if self.data_present_count >= actual_k {
            return Vec::new();
        }
        let missing_count = (actual_k - self.data_present_count) as usize;
        if missing_count == 0
            || missing_count > MAX_FEC_PARITY_SHARDS
            || (self.parity_received_count as usize) < missing_count
        {
            return Vec::new();
        }

        let mut missing_indices = [0usize; MAX_FEC_PARITY_SHARDS];
        let mut m_pos = 0usize;
        for d in 0..(actual_k as usize) {
            if self.data_shards[d].is_none() {
                if m_pos >= MAX_FEC_PARITY_SHARDS {
                    return Vec::new();
                }
                missing_indices[m_pos] = d;
                m_pos += 1;
            }
        }
        if m_pos != missing_count {
            return Vec::new();
        }

        let mut chosen_parities = [0usize; MAX_FEC_PARITY_SHARDS];
        let mut p_pos = 0usize;
        for p_idx in 0..(self.p as usize) {
            if self.parity_shards[p_idx].is_some() {
                chosen_parities[p_pos] = p_idx;
                p_pos += 1;
                if p_pos == missing_count {
                    break;
                }
            }
        }
        if p_pos != missing_count {
            return Vec::new();
        }

        // Build m x m Cauchy submatrix A[row][col] = C[chosen_parities[row]][missing_indices[col]]
        let mut submat = [[0u8; MAX_FEC_PARITY_SHARDS]; MAX_FEC_PARITY_SHARDS];
        for row in 0..missing_count {
            for col in 0..missing_count {
                submat[row][col] = cauchy_coeff(chosen_parities[row], missing_indices[col]);
            }
        }
        let Some(inv) = invert_gf_matrix(submat, missing_count) else {
            return Vec::new();
        };

        // Compute RHS vectors R[row] = parity[p_row] XOR sum_{d present} C[p_row][d] * V[d]
        let mut rhs: Vec<Vec<u8>> = Vec::with_capacity(missing_count);
        for &p_idx in &chosen_parities[..missing_count] {
            let Some(ref parity_bytes) = self.parity_shards[p_idx] else {
                return Vec::new();
            };
            if parity_bytes.len() != shard_len {
                return Vec::new();
            }
            rhs.push(parity_bytes.clone());
        }

        let mut virtual_buf = vec![0u8; shard_len];
        for d in 0..(actual_k as usize) {
            if let Some(ref data_bytes) = self.data_shards[d] {
                if 2 + data_bytes.len() > shard_len {
                    return Vec::new();
                }
                let len_bytes = (data_bytes.len() as u16).to_be_bytes();
                virtual_buf[0] = len_bytes[0];
                virtual_buf[1] = len_bytes[1];
                virtual_buf[2..2 + data_bytes.len()].copy_from_slice(data_bytes);
                for b in &mut virtual_buf[2 + data_bytes.len()..] {
                    *b = 0;
                }
                for (row, &p_idx) in chosen_parities[..missing_count].iter().enumerate() {
                    let coeff = cauchy_coeff(p_idx, d);
                    gf_mul_add_slice(&mut rhs[row], &virtual_buf, coeff);
                }
            }
        }

        // Solve V[d_col] = sum_{row} inv[col][row] * R[row] and validate ALL recovered lengths
        // before mutating group state (atomic fail-closed recovery).
        let mut solved: Vec<(usize, Vec<u8>)> = Vec::with_capacity(missing_count);
        let mut recovered_vec = vec![0u8; shard_len];
        for col in 0..missing_count {
            for b in &mut recovered_vec {
                *b = 0;
            }
            for row in 0..missing_count {
                gf_mul_add_slice(&mut recovered_vec, &rhs[row], inv[col][row]);
            }
            let payload_len = u16::from_be_bytes([recovered_vec[0], recovered_vec[1]]) as usize;
            if payload_len == 0 || payload_len > MAX_FEC_PAYLOAD_LEN || 2 + payload_len > shard_len {
                return Vec::new();
            }
            solved.push((missing_indices[col], recovered_vec[2..2 + payload_len].to_vec()));
        }

        let mut delivered = Vec::with_capacity(solved.len());
        for (d_idx, bytes) in solved {
            self.delivered_data_mask |= 1u16 << d_idx;
            self.buffered_bytes = self.buffered_bytes.saturating_add(bytes.len());
            self.data_shards[d_idx] = Some(bytes.clone());
            self.data_present_count = self.data_present_count.saturating_add(1);
            delivered.push(bytes);
        }
        delivered
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FecDelivered {
    pub payload: Vec<u8>,
    pub recovered: bool,
}

pub struct FecDecoder {
    groups: VecDeque<FecGroup>,
    buffered_bytes: usize,
    highest_group_id: Option<u32>,
    interval_expected_shards: u64,
    interval_received_shards: u64,
    interval_recovered_packets: u32,
    total_recovered_packets: u64,
    saw_vrf1_in_interval: bool,
    last_rx_mode: FecMode,
    last_rx_vrf1_at: Option<Instant>,
}

impl Default for FecDecoder {
    fn default() -> Self {
        Self::new()
    }
}

impl FecDecoder {
    pub fn new() -> Self {
        Self {
            groups: VecDeque::with_capacity(MAX_ACTIVE_GROUPS),
            buffered_bytes: 0,
            highest_group_id: None,
            interval_expected_shards: 0,
            interval_received_shards: 0,
            interval_recovered_packets: 0,
            total_recovered_packets: 0,
            saw_vrf1_in_interval: false,
            last_rx_mode: FecMode::Bypass,
            last_rx_vrf1_at: None,
        }
    }

    #[cfg(test)]
    pub fn active_group_count(&self) -> usize {
        self.groups.len()
    }

    #[cfg(test)]
    pub fn buffered_bytes(&self) -> usize {
        self.buffered_bytes
    }

    pub fn total_recovered_packets(&self) -> u64 {
        self.total_recovered_packets
    }

    pub fn rx_mode(&self, now: Instant) -> FecMode {
        if let Some(last) = self.last_rx_vrf1_at {
            if now.saturating_duration_since(last) <= Duration::from_secs(2) {
                return self.last_rx_mode;
            }
        }
        FecMode::Bypass
    }

    fn account_group(&mut self, group: &mut FecGroup) {
        if group.loss_accounted {
            return;
        }
        group.loss_accounted = true;
        let (expected, received) = group.raw_expected_and_received();
        self.interval_expected_shards = self.interval_expected_shards.saturating_add(expected as u64);
        self.interval_received_shards = self.interval_received_shards.saturating_add(received as u64);
    }

    /// Processes an incoming `VRF1` data or parity shard (`flags == 0x00`).
    /// - Data shards are delivered IMMEDIATELY (0 ms queuing delay) on first receipt.
    /// - Duplicate `(group_id, shard_idx)` are ignored without re-delivery.
    /// - Malformed, out-of-bounds, or inconsistent shards are rejected fail-closed.
    pub fn on_shard(&mut self, pkt: &[u8], now: Instant) -> Vec<FecDelivered> {
        if pkt.len() <= VRF1_HDR_LEN || &pkt[0..4] != VRF1_MAGIC || pkt[11] != VRF1_FLAG_SHARD {
            return Vec::new();
        }
        let group_id = u32::from_be_bytes([pkt[4], pkt[5], pkt[6], pkt[7]]);
        if group_id == 0 {
            return Vec::new();
        }
        let hdr_k = pkt[8];
        let hdr_p = pkt[9];
        let shard_idx = pkt[10];
        if hdr_k == 0
            || (hdr_k as usize) > MAX_FEC_DATA_SHARDS
            || hdr_p == 0
            || (hdr_p as usize) > MAX_FEC_PARITY_SHARDS
        {
            return Vec::new();
        }
        let total_shards = hdr_k.saturating_add(hdr_p);
        if shard_idx >= total_shards {
            return Vec::new();
        }

        let is_parity = shard_idx >= hdr_k;
        let payload = &pkt[VRF1_HDR_LEN..];
        if is_parity {
            if payload.len() < 3 || payload.len() > 2 + MAX_FEC_PAYLOAD_LEN {
                return Vec::new();
            }
        } else if payload.is_empty() || payload.len() > MAX_FEC_PAYLOAD_LEN {
            return Vec::new();
        }

        // Reject stale group_ids far behind the active window so old packets cannot evict live groups.
        if let Some(hi) = self.highest_group_id {
            let behind = hi.wrapping_sub(group_id);
            if behind >= MAX_ACTIVE_GROUPS as u32 && behind < 0x8000_0000 {
                return Vec::new();
            }
        }

        let pos = self.groups.iter().position(|g| g.group_id == group_id);
        let group_idx = match pos {
            Some(idx) => idx,
            None => {
                if self.groups.len() >= MAX_ACTIVE_GROUPS {
                    if let Some(mut evicted) = self.groups.pop_front() {
                        self.buffered_bytes =
                            self.buffered_bytes.saturating_sub(evicted.release_buffers());
                        self.account_group(&mut evicted);
                    }
                }
                let provisional_k = hdr_k;
                self.groups
                    .push_back(FecGroup::new(group_id, provisional_k, hdr_p, now));
                if match self.highest_group_id {
                    None => true,
                    Some(hi) => (group_id.wrapping_sub(hi) as i32) > 0,
                } {
                    self.highest_group_id = Some(group_id);
                }
                self.groups.len() - 1
            }
        };

        self.saw_vrf1_in_interval = true;
        self.last_rx_vrf1_at = Some(now);
        if !is_parity {
            self.last_rx_mode = FecMode::from_kp(hdr_k, hdr_p);
        }

        let mut delivered = Vec::new();
        let recovered = {
            let group = &mut self.groups[group_idx];
            if hdr_p != group.p {
                return Vec::new();
            }

            let prev_group_bytes = group.buffered_bytes;
            let rec = if !is_parity {
                if let Some(ak) = group.actual_k {
                    if shard_idx >= ak || hdr_k < ak {
                        return Vec::new();
                    }
                } else if hdr_k != group.provisional_k {
                    return Vec::new();
                }
                if let Some(plen) = group.parity_shard_len {
                    if 2 + payload.len() > plen {
                        return Vec::new();
                    }
                }

                let idx = shard_idx as usize;
                let bit = 1u16 << idx;
                let already_received_raw = (group.received_data_mask & bit) != 0;
                if !already_received_raw && !group.loss_accounted {
                    group.received_data_mask |= bit;
                }
                group.max_seen_data_idx = Some(
                    group
                        .max_seen_data_idx
                        .map_or(shard_idx, |m| m.max(shard_idx)),
                );
                group.last_updated = now;

                if (group.delivered_data_mask & bit) != 0 {
                    // Duplicate or already recovered via FEC: do NOT re-deliver to KCP.
                    return Vec::new();
                }

                group.delivered_data_mask |= bit;
                group.data_present_count = group.data_present_count.saturating_add(1);
                if !group.is_data_complete() {
                    group.data_shards[idx] = Some(payload.to_vec());
                    group.buffered_bytes = group.buffered_bytes.saturating_add(payload.len());
                }
                delivered.push(FecDelivered {
                    payload: payload.to_vec(),
                    recovered: false,
                });
                group.try_recover()
            } else {
                let actual_k = hdr_k;
                let parity_idx = (shard_idx - actual_k) as usize;
                if parity_idx >= group.p as usize {
                    return Vec::new();
                }
                if let Some(existing_ak) = group.actual_k {
                    if existing_ak != actual_k || group.parity_shard_len != Some(payload.len()) {
                        return Vec::new();
                    }
                } else {
                    if group.max_seen_data_idx.is_some() && actual_k > group.provisional_k {
                        return Vec::new();
                    }
                    if let Some(max_seen) = group.max_seen_data_idx {
                        if max_seen >= actual_k {
                            return Vec::new();
                        }
                    }
                    for d in 0..(actual_k as usize) {
                        if let Some(ref data_bytes) = group.data_shards[d] {
                            if 2 + data_bytes.len() > payload.len() {
                                return Vec::new();
                            }
                        }
                    }
                    group.actual_k = Some(actual_k);
                    group.parity_shard_len = Some(payload.len());
                }

                group.last_updated = now;
                let p_bit = 1u8 << parity_idx;
                if (group.received_parity_mask & p_bit) != 0 {
                    return Vec::new();
                }
                group.received_parity_mask |= p_bit;
                group.parity_received_count = group.parity_received_count.saturating_add(1);
                if !group.is_data_complete() {
                    group.parity_shards[parity_idx] = Some(payload.to_vec());
                    group.buffered_bytes = group.buffered_bytes.saturating_add(payload.len());
                    group.try_recover()
                } else {
                    Vec::new()
                }
            };

            if group.is_data_complete() {
                group.release_buffers();
            }
            let next_group_bytes = group.buffered_bytes;
            self.buffered_bytes = self
                .buffered_bytes
                .saturating_sub(prev_group_bytes)
                .saturating_add(next_group_bytes);
            rec
        };

        // Enforce strict total heap byte cap across active incomplete groups AFTER validating
        // and processing the shard so invalid/duplicate packets can never evict live groups.
        let mut live_group_idx = group_idx;
        while self.buffered_bytes > MAX_ACTIVE_BUFFER_BYTES && live_group_idx > 0 {
            if let Some(mut evicted) = self.groups.pop_front() {
                self.buffered_bytes =
                    self.buffered_bytes.saturating_sub(evicted.release_buffers());
                self.account_group(&mut evicted);
                live_group_idx -= 1;
            } else {
                break;
            }
        }
        let group_idx = live_group_idx;

        if !recovered.is_empty() {
            let count = recovered.len() as u64;
            self.total_recovered_packets = self.total_recovered_packets.saturating_add(count);
            self.interval_recovered_packets =
                self.interval_recovered_packets.saturating_add(count as u32);
            delivered.extend(recovered.into_iter().map(|payload| FecDelivered {
                payload,
                recovered: true,
            }));
        }

        if self.groups[group_idx].is_all_raw_shards_received() {
            let mut g_tmp_account = false;
            if !self.groups[group_idx].loss_accounted {
                g_tmp_account = true;
            }
            if g_tmp_account {
                let (expected, received) = self.groups[group_idx].raw_expected_and_received();
                self.groups[group_idx].loss_accounted = true;
                self.interval_expected_shards =
                    self.interval_expected_shards.saturating_add(expected as u64);
                self.interval_received_shards =
                    self.interval_received_shards.saturating_add(received as u64);
            }
        }

        delivered
    }

    /// Consumes raw-loss statistics over settled/evicted `VRF1` groups for the 1-second feedback
    /// interval. Returns `Some((raw_loss_bps, recovered_delta))` when `VRF1` shards were observed,
    /// or `None` when peer was in Bypass (caller falls back to KCP seq-tracker raw loss).
    pub fn take_interval_raw_loss(&mut self, now: Instant) -> Option<(u16, u32)> {
        let hi = self.highest_group_id;
        let mut newly_expected = 0u64;
        let mut newly_received = 0u64;
        for group in &mut self.groups {
            if group.loss_accounted {
                continue;
            }
            let settled_by_age =
                now.saturating_duration_since(group.last_updated) >= FEC_GROUP_SETTLE_AGE;
            let settled_by_gap = hi.is_some_and(|h| {
                let diff = h.wrapping_sub(group.group_id);
                diff >= 4 && diff < 0x8000_0000
            });
            if group.is_all_raw_shards_received() || settled_by_age || settled_by_gap {
                group.loss_accounted = true;
                let (exp, rec) = group.raw_expected_and_received();
                newly_expected = newly_expected.saturating_add(exp as u64);
                newly_received = newly_received.saturating_add(rec as u64);
            }
        }
        self.interval_expected_shards = self.interval_expected_shards.saturating_add(newly_expected);
        self.interval_received_shards = self.interval_received_shards.saturating_add(newly_received);

        let saw_vrf1 = self.saw_vrf1_in_interval;
        self.saw_vrf1_in_interval = false;
        let expected = std::mem::take(&mut self.interval_expected_shards);
        let received = std::mem::take(&mut self.interval_received_shards);
        let recovered = std::mem::take(&mut self.interval_recovered_packets);

        if !saw_vrf1 || expected == 0 {
            return None;
        }
        let lost = expected.saturating_sub(received);
        let raw_loss_bps = ((lost as u128 * 10_000) / expected as u128).min(10_000) as u16;
        Some((raw_loss_bps, recovered))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Lcg(u64);
    impl Lcg {
        fn new(seed: u64) -> Self {
            Self(seed)
        }
        fn next_u32(&mut self) -> u32 {
            self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            (self.0 >> 32) as u32
        }
        fn next_f64(&mut self) -> f64 {
            (self.next_u32() as f64) / (u32::MAX as f64)
        }
    }

    fn make_var_payloads(count: usize, rng: &mut Lcg) -> Vec<Vec<u8>> {
        (0..count)
            .map(|i| {
                let len = match i % 5 {
                    0 => 1,
                    1 => 24,
                    2 => 187,
                    3 => 1200,
                    _ => (rng.next_u32() as usize % MAX_FEC_PAYLOAD_LEN).max(1),
                };
                (0..len)
                    .map(|j| ((i.wrapping_mul(31) ^ j.wrapping_mul(17) ^ 0xA5) & 0xFF) as u8)
                    .collect()
            })
            .collect()
    }

    #[test]
    fn variable_length_roundtrip_with_1_2_3_random_and_burst_losses() {
        let now = Instant::now();
        let mut rng = Lcg::new(0x5EED_1234);

        for (mode, k, p) in [
            (FecMode::Rs10_1, 10usize, 1usize),
            (FecMode::Rs10_2, 10usize, 2usize),
            (FecMode::Rs8_3, 8usize, 3usize),
        ] {
            // Test consecutive burst loss of `p` shards starting at multiple positions
            for drop_start in [0usize, 2, k - p] {
                let mut enc = FecEncoder::new();
                enc.set_mode_for_test(mode);
                let mut dec = FecDecoder::new();

                let originals = make_var_payloads(k, &mut rng);
                let mut wire_packets = Vec::new();
                for orig in &originals {
                    wire_packets.extend(enc.encode_packet(orig, now));
                }
                assert_eq!(wire_packets.len(), k + p);

                let mut delivered = Vec::new();
                for (idx, pkt) in wire_packets.iter().enumerate() {
                    if idx >= drop_start && idx < drop_start + p {
                        continue;
                    }
                    delivered.extend(dec.on_shard(pkt, now).into_iter().map(|d| d.payload));
                }

                assert_eq!(
                    delivered.len(),
                    k,
                    "mode={mode:?} drop_start={drop_start} failed to recover all {k} shards"
                );
                for orig in &originals {
                    assert!(
                        delivered.contains(orig),
                        "mode={mode:?} missing recovered payload of len {}",
                        orig.len()
                    );
                }
                assert_eq!(dec.total_recovered_packets(), p as u64);
            }

            // Test non-consecutive random losses of `p` data shards
            let mut enc = FecEncoder::new();
            enc.set_mode_for_test(mode);
            let mut dec = FecDecoder::new();
            let originals = make_var_payloads(k, &mut rng);
            let mut wire_packets = Vec::new();
            for orig in &originals {
                wire_packets.extend(enc.encode_packet(orig, now));
            }
            let dropped: Vec<usize> = (0..p).map(|i| (i * 3) % k).collect();
            let mut delivered = Vec::new();
            for (idx, pkt) in wire_packets.iter().enumerate() {
                if dropped.contains(&idx) {
                    continue;
                }
                delivered.extend(dec.on_shard(pkt, now).into_iter().map(|d| d.payload));
            }
            assert_eq!(delivered.len(), k);
            for orig in &originals {
                assert!(delivered.contains(orig));
            }
        }
    }

    #[test]
    fn simulation_3pct_and_5pct_random_plus_2pkt_burst_exceeds_90pct_recovery() {
        let now = Instant::now();
        // Part A: 3% and 5% independent random loss under adaptive modes
        for (loss_rate, mode, min_recovery) in [
            (0.03_f64, FecMode::Rs10_2, 0.94_f64),
            (0.05_f64, FecMode::Rs10_2, 0.90_f64),
            (0.05_f64, FecMode::Rs8_3, 0.97_f64),
        ] {
            let mut rng = Lcg::new(0xCAFE_BABE_0001 ^ ((loss_rate * 1000.0) as u64));
            let mut enc = FecEncoder::new();
            enc.set_mode_for_test(mode);
            let mut dec = FecDecoder::new();

            let total_data = 3000usize;
            let mut lost_data_raw = 0usize;
            let mut delivered_count = 0usize;

            for i in 0..total_data {
                let len = 400 + (i % 800);
                let payload = vec![(i & 0xFF) as u8; len];
                let pkts = enc.encode_packet(&payload, now);
                for (j, pkt) in pkts.iter().enumerate() {
                    let is_data = j == 0;
                    if rng.next_f64() < loss_rate {
                        if is_data {
                            lost_data_raw += 1;
                        }
                        continue;
                    }
                    delivered_count += dec.on_shard(pkt, now).len();
                }
            }
            for pkt in enc.flush_pending() {
                delivered_count += dec.on_shard(&pkt, now).len();
            }

            let recovered = dec.total_recovered_packets() as usize;
            let recovery_ratio = (recovered as f64) / (lost_data_raw.max(1) as f64);
            assert!(lost_data_raw >= 50, "expected meaningful simulated loss");
            assert!(
                recovery_ratio >= min_recovery,
                "loss_rate={loss_rate} mode={mode:?}: recovered {recovered}/{lost_data_raw} ({:.1}%) < {:.1}%",
                recovery_ratio * 100.0,
                min_recovery * 100.0
            );
            assert!(delivered_count >= total_data - (lost_data_raw - recovered));
        }

        // Part B: 2-packet consecutive burst loss (e.g. Wi-Fi/WAN micro-fade bursts)
        for mode in [FecMode::Rs10_2, FecMode::Rs8_3] {
            let mut enc = FecEncoder::new();
            enc.set_mode_for_test(mode);
            let mut dec = FecDecoder::new();

            let mut lost_data_raw = 0usize;
            let mut burst_rem = 0usize;
            let mut wire_idx = 0usize;
            for i in 0..1000usize {
                let payload = vec![(i & 0xFF) as u8; 512];
                for (j, pkt) in enc.encode_packet(&payload, now).iter().enumerate() {
                    wire_idx += 1;
                    // Drop a 2-packet consecutive burst every 37 wire packets (~5.4% bursty loss)
                    let drop = if burst_rem > 0 {
                        burst_rem -= 1;
                        true
                    } else if wire_idx % 37 == 5 {
                        burst_rem = 1;
                        true
                    } else {
                        false
                    };
                    if drop {
                        if j == 0 {
                            lost_data_raw += 1;
                        }
                        continue;
                    }
                    let _ = dec.on_shard(pkt, now);
                }
            }
            for pkt in enc.flush_pending() {
                let _ = dec.on_shard(&pkt, now);
            }
            let recovered = dec.total_recovered_packets() as usize;
            let ratio = (recovered as f64) / (lost_data_raw.max(1) as f64);
            assert!(lost_data_raw >= 20);
            assert!(
                ratio >= 0.95,
                "2-pkt burst loss mode={mode:?}: recovered {recovered}/{lost_data_raw} ({:.1}%) < 95%",
                ratio * 100.0
            );
        }
    }

    #[test]
    fn bypass_has_zero_overhead_and_adaptive_hysteresis_transitions() {
        let t0 = Instant::now();
        let mut enc = FecEncoder::new();
        assert_eq!(enc.mode(), FecMode::Bypass);

        // Bypass emits raw packets without VRF1 header (0% overhead)
        let raw = b"raw-kcp-packet-bytes".to_vec();
        let out = enc.encode_packet(&raw, t0);
        assert_eq!(out.len(), 1);
        assert_eq!(out[0], raw);
        assert!(!is_vrf1_packet(&out[0]));

        // Upgrade immediately: Bypass -> (10,1) -> (10,2) -> (8,3)
        let _ = enc.on_peer_feedback(100, t0 + Duration::from_secs(1)); // 1.0%
        assert_eq!(enc.mode(), FecMode::Rs10_1);
        let _ = enc.on_peer_feedback(400, t0 + Duration::from_secs(2)); // 4.0%
        assert_eq!(enc.mode(), FecMode::Rs10_2);
        let _ = enc.on_peer_feedback(750, t0 + Duration::from_secs(3)); // 7.5%
        assert_eq!(enc.mode(), FecMode::Rs8_3);

        // Single clean feedback does NOT flap immediately (hysteresis)
        let _ = enc.on_peer_feedback(0, t0 + Duration::from_secs(4));
        assert_eq!(enc.mode(), FecMode::Rs8_3);

        // Second consecutive clean feedback returns cleanly to Bypass
        let _ = enc.on_peer_feedback(0, t0 + Duration::from_secs(5));
        assert_eq!(enc.mode(), FecMode::Bypass);

        // Feedback packet roundtrip
        let fb = encode_feedback_packet(425, 19);
        assert_eq!(fb.len(), VRF1_HDR_LEN);
        assert_eq!(decode_feedback_packet(&fb), Some((425, 19)));
        assert_eq!(decode_feedback_packet(&encode_feedback_packet(20_000, 1)), Some((10_000, 1)));

        // Idle 5s without feedback steps back to Bypass
        let _ = enc.on_peer_feedback(350, t0 + Duration::from_secs(6));
        assert_eq!(enc.mode(), FecMode::Rs10_2);
        let _ = enc.on_idle_tick(t0 + Duration::from_secs(10));
        assert_eq!(enc.mode(), FecMode::Rs10_2);
        let _ = enc.on_idle_tick(t0 + Duration::from_secs(12));
        assert_eq!(enc.mode(), FecMode::Bypass);
    }

    #[test]
    fn partial_group_tail_flush_including_actual_k_1_and_accurate_raw_loss() {
        let t0 = Instant::now();
        let mut enc = FecEncoder::new();
        enc.set_mode_for_test(FecMode::Rs10_2);
        let mut dec = FecDecoder::new();

        // Case 1: actual_k == 1, single data shard lost, parity arrives -> recovers!
        let only = b"single-tail-packet".to_vec();
        let data_pkts = enc.encode_packet(&only, t0);
        assert_eq!(data_pkts.len(), 1);
        assert!(enc.poll_tail_flush(t0 + Duration::from_millis(5)).is_empty());
        let parity_pkts = enc.poll_tail_flush(t0 + Duration::from_millis(9));
        assert_eq!(parity_pkts.len(), 2);
        assert_eq!(parity_pkts[0][8], 1); // actual_k = 1
        assert_eq!(parity_pkts[0][10], 1); // shard_idx = actual_k + 0

        // Drop data shard, deliver parity 0 & 1
        let rec0 = dec.on_shard(&parity_pkts[0], t0 + Duration::from_millis(10));
        assert_eq!(
            rec0,
            vec![FecDelivered {
                payload: only.clone(),
                recovered: true
            }]
        );
        // Late original data shard arriving after recovery must NOT re-deliver
        let late = dec.on_shard(&data_pkts[0], t0 + Duration::from_millis(11));
        assert!(late.is_empty());
        let dup_parity = dec.on_shard(&parity_pkts[1], t0 + Duration::from_millis(12));
        assert!(dup_parity.is_empty());

        // Case 2: actual_k == 3, all 3 data arrive, BOTH parities lost -> no phantom data loss
        let mut dec2 = FecDecoder::new();
        let t1 = t0 + Duration::from_secs(1);
        for i in 0..3u8 {
            let pkts = enc.encode_packet(&[i; 64], t1);
            let out = dec2.on_shard(&pkts[0], t1);
            assert_eq!(out.len(), 1);
        }
        let _dropped_parities = enc.poll_tail_flush(t1 + Duration::from_millis(10));
        // After settle age: expected = est_k(3) + p(2) = 5, received = 3 -> raw_loss = 2/5 = 4000 bps
        // (NOT 9/12 = 7500 bps from phantom K=10 data shards!)
        let (bps, rec_delta) = dec2
            .take_interval_raw_loss(t1 + Duration::from_millis(200))
            .expect("raw loss sample");
        assert_eq!(bps, 4000);
        assert_eq!(rec_delta, 0);
    }

    #[test]
    fn dos_malformed_and_bounded_group_eviction() {
        let now = Instant::now();
        let mut dec = FecDecoder::new();

        // Malformed headers: K=0, K=17, P=0, P=5, shard_idx >= K+P, truncated, oversized
        let bad_cases: Vec<Vec<u8>> = vec![
            vec![],
            b"VRF1".to_vec(),
            b"VRF1\x00\x00\x00\x01\x0a\x02\x00\x00".to_vec(), // 12B empty payload
            b"VRF1\x00\x00\x00\x00\x0a\x02\x00\x00abc".to_vec(), // group_id == 0
            b"VRF1\x00\x00\x00\x01\x00\x02\x00\x00abc".to_vec(), // K == 0
            b"VRF1\x00\x00\x00\x01\x11\x02\x00\x00abc".to_vec(), // K == 17
            b"VRF1\x00\x00\x00\x01\x0a\x00\x00\x00abc".to_vec(), // P == 0
            b"VRF1\x00\x00\x00\x01\x0a\x05\x00\x00abc".to_vec(), // P == 5
            b"VRF1\x00\x00\x00\x01\x0a\x02\x0c\x00abc".to_vec(), // shard_idx == K+P
            b"VRF1\x00\x00\x00\x01\x0a\x02\x00\x99abc".to_vec(), // unknown flag
            {
                let mut big = b"VRF1\x00\x00\x00\x01\x0a\x02\x00\x00".to_vec();
                big.extend(vec![0x42; MAX_FEC_PAYLOAD_LEN + 1]);
                big
            },
            b"VRF1\x00\x00\x00\x01\x04\x02\x04\x00ab".to_vec(), // parity len < 3
        ];
        for bad in &bad_cases {
            assert!(dec.on_shard(bad, now).is_empty());
        }
        assert_eq!(dec.active_group_count(), 0);

        // Inconsistent actual_k / parity length rejected cleanly
        let mut d0 = b"VRF1\x00\x00\x00\x05\x0a\x02\x04\x00".to_vec();
        d0.extend_from_slice(&[1u8; 50]);
        assert_eq!(dec.on_shard(&d0, now).len(), 1);
        // Parity claiming actual_k=3 when shard_idx=4 already seen -> rejected
        let mut bad_parity = b"VRF1\x00\x00\x00\x05\x03\x02\x03\x00".to_vec();
        bad_parity.extend_from_slice(&[0u8; 60]);
        assert!(dec.on_shard(&bad_parity, now).is_empty());
        // Parity shorter than 2 + data_shard_len -> rejected
        let mut short_parity = b"VRF1\x00\x00\x00\x05\x05\x02\x05\x00".to_vec();
        short_parity.extend_from_slice(&[0u8; 20]);
        assert!(dec.on_shard(&short_parity, now).is_empty());

        // > 1000 group IDs strictly bounded to MAX_ACTIVE_GROUPS (128)
        for gid in 1u32..=1200 {
            let mut pkt = Vec::with_capacity(VRF1_HDR_LEN + 16);
            pkt.extend_from_slice(VRF1_MAGIC);
            pkt.extend_from_slice(&gid.to_be_bytes());
            pkt.extend_from_slice(&[10, 2, 0, VRF1_FLAG_SHARD]);
            pkt.extend_from_slice(&[0x55; 16]);
            let out = dec.on_shard(&pkt, now);
            assert_eq!(out.len(), 1);
            assert!(dec.active_group_count() <= MAX_ACTIVE_GROUPS);
            assert!(dec.buffered_bytes() <= MAX_ACTIVE_BUFFER_BYTES);
        }
        assert_eq!(dec.active_group_count(), MAX_ACTIVE_GROUPS);
    }

    #[test]
    fn expanded_128_group_window_recovers_in_flight_groups_and_enforces_dos_byte_cap() {
        let now = Instant::now();
        let mut enc = FecEncoder::new();
        enc.set_mode_for_test(FecMode::Rs10_1);
        let mut dec = FecDecoder::new();

        // Hold 80 concurrent in-flight groups (> old 32 limit, < new 128 limit),
        // dropping shard 0 and deferring parity until all 80 groups' data shards arrive.
        let mut deferred_parities = Vec::new();
        let mut expected_missing = Vec::new();
        for g in 0..80usize {
            let mut wire = Vec::new();
            for s in 0..10usize {
                let payload = vec![((g * 13 + s) & 0xFF) as u8; 400];
                if s == 0 {
                    expected_missing.push(payload.clone());
                }
                wire.extend(enc.encode_packet(&payload, now));
            }
            assert_eq!(wire.len(), 11);
            for shard in &wire[1..10] {
                assert_eq!(dec.on_shard(shard, now).len(), 1);
            }
            deferred_parities.push(wire[10].clone());
        }
        assert_eq!(dec.active_group_count(), 80);

        // Now deliver all 80 deferred parities: every single group must recover without eviction,
        // and completed groups must release their shard heap buffers down to 0 bytes.
        for (idx, parity) in deferred_parities.iter().enumerate() {
            let rec = dec.on_shard(parity, now);
            assert_eq!(rec.len(), 1, "group {idx} was prematurely evicted");
            assert!(rec[0].recovered);
            assert_eq!(rec[0].payload, expected_missing[idx]);
        }
        assert_eq!(dec.buffered_bytes(), 0);

        // Worst-case DoS flood: 128 incomplete max-size groups (16 shards x 1450B each ~= 2.97 MiB)
        // must stay strictly within MAX_ACTIVE_BUFFER_BYTES (2 MiB).
        let mut dos_dec = FecDecoder::new();
        for gid in 1u32..=128 {
            for shard_idx in 0..15u8 {
                let mut pkt = Vec::with_capacity(VRF1_HDR_LEN + MAX_FEC_PAYLOAD_LEN);
                pkt.extend_from_slice(VRF1_MAGIC);
                pkt.extend_from_slice(&gid.to_be_bytes());
                pkt.extend_from_slice(&[16, 4, shard_idx, VRF1_FLAG_SHARD]);
                pkt.extend(std::iter::repeat(0xAA).take(MAX_FEC_PAYLOAD_LEN));
                let _ = dos_dec.on_shard(&pkt, now);
                assert!(dos_dec.active_group_count() <= MAX_ACTIVE_GROUPS);
                assert!(
                    dos_dec.buffered_bytes() <= MAX_ACTIVE_BUFFER_BYTES,
                    "buffered_bytes {} exceeded cap {}",
                    dos_dec.buffered_bytes(),
                    MAX_ACTIVE_BUFFER_BYTES
                );
            }
        }
    }
}
