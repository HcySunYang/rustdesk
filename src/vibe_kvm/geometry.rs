use base::message_proto::{KvmDisplayRect, KvmEdge};
use std::time::Instant;

pub const DEFAULT_CORNER_DEADZONE_PX: u32 = 60;
pub const DEFAULT_EDGE_PUSH_THRESHOLD_PX: u32 = 12;
pub const DEFAULT_EDGE_DWELL_MS: u64 = 70;

const SEAM_TOLERANCE_PX: i64 = 1;
const EDGE_PUSH_GAP_RESET_MS: u64 = 250;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DisplayRect {
    pub display_id: u32,
    pub x: i32,
    pub y: i32,
    pub width: u32,
    pub height: u32,
    pub is_primary: bool,
}

impl DisplayRect {
    #[inline]
    pub fn is_valid(&self) -> bool {
        self.width > 0 && self.height > 0
    }

    #[inline]
    pub fn left(&self) -> i64 {
        self.x as i64
    }

    #[inline]
    pub fn right(&self) -> i64 {
        self.x as i64 + self.width as i64
    }

    #[inline]
    pub fn top(&self) -> i64 {
        self.y as i64
    }

    #[inline]
    pub fn bottom(&self) -> i64 {
        self.y as i64 + self.height as i64
    }

    #[inline]
    pub fn contains(&self, x: i64, y: i64) -> bool {
        self.is_valid()
            && x >= self.left()
            && x < self.right()
            && y >= self.top()
            && y < self.bottom()
    }

    #[inline]
    pub fn clamp_point(&self, x: i64, y: i64) -> (i32, i32) {
        let max_x = self.right() - 1;
        let max_y = self.bottom() - 1;
        let cx = x
            .clamp(self.left(), max_x)
            .clamp(i32::MIN as i64, i32::MAX as i64) as i32;
        let cy = y
            .clamp(self.top(), max_y)
            .clamp(i32::MIN as i64, i32::MAX as i64) as i32;
        (cx, cy)
    }

    #[inline]
    fn squared_distance_to(&self, x: i64, y: i64) -> i128 {
        let (cx, cy) = self.clamp_point(x, y);
        let dx = (x - cx as i64) as i128;
        let dy = (y - cy as i64) as i128;
        dx * dx + dy * dy
    }
}

impl From<&DisplayRect> for KvmDisplayRect {
    fn from(r: &DisplayRect) -> Self {
        KvmDisplayRect {
            display_id: r.display_id,
            x: r.x,
            y: r.y,
            width: r.width,
            height: r.height,
            is_primary: r.is_primary,
            ..Default::default()
        }
    }
}

impl From<&KvmDisplayRect> for DisplayRect {
    fn from(r: &KvmDisplayRect) -> Self {
        DisplayRect {
            display_id: r.display_id,
            x: r.x,
            y: r.y,
            width: r.width,
            height: r.height,
            is_primary: r.is_primary,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EdgeSegment {
    pub display_id: u32,
    pub edge: KvmEdge,
    /// Valid interior pixel coordinate on the fixed axis of this edge.
    pub fixed_coord: i32,
    /// Half-open `[start, end)` span along the varying axis (Y for Left/Right, X for Top/Bottom).
    pub start: i32,
    pub end: i32,
}

impl EdgeSegment {
    #[inline]
    pub fn len(&self) -> i64 {
        (self.end as i64 - self.start as i64).max(0)
    }

    #[inline]
    pub fn contains_point(&self, x: i32, y: i32) -> bool {
        match self.edge {
            KvmEdge::KVM_EDGE_LEFT | KvmEdge::KVM_EDGE_RIGHT => {
                x == self.fixed_coord && y >= self.start && y < self.end
            }
            KvmEdge::KVM_EDGE_TOP | KvmEdge::KVM_EDGE_BOTTOM => {
                y == self.fixed_coord && x >= self.start && x < self.end
            }
            KvmEdge::KVM_EDGE_UNSPECIFIED => false,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EdgeTriggerConfig {
    pub target_display_id: Option<u32>,
    pub edge: KvmEdge,
    pub corner_deadzone_px: u32,
    pub edge_push_threshold_px: u32,
    pub dwell_ms: u64,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EdgeReturnTrigger {
    pub return_edge: KvmEdge,
    pub axis_ratio: f32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RelativeStepOutcome {
    pub new_x: i32,
    pub new_y: i32,
    pub edge_trigger: Option<EdgeReturnTrigger>,
}

#[derive(Debug, Default, Clone)]
pub struct KvmPointerState {
    push_accum_px: u32,
    edge_dwell_since: Option<Instant>,
    last_push_at: Option<Instant>,
}

impl KvmPointerState {
    pub fn reset(&mut self) {
        self.push_accum_px = 0;
        self.edge_dwell_since = None;
        self.last_push_at = None;
    }

    /// Applies relative cursor delta `(dx, dy)` across the multi-display logical rectangle union
    /// without ever snapping to screen center. Slides smoothly along outer edges and L-shaped
    /// concave corners, and emits `EdgeReturnTrigger` when outward push or dwell reaches threshold
    /// on an open exterior segment of `trigger_cfg.edge`.
    pub fn step_relative_move(
        &mut self,
        cx: i32,
        cy: i32,
        dx: i32,
        dy: i32,
        displays: &[DisplayRect],
        trigger_cfg: Option<&EdgeTriggerConfig>,
        now: Instant,
    ) -> RelativeStepOutcome {
        let valid_displays: Vec<DisplayRect> = displays
            .iter()
            .copied()
            .filter(DisplayRect::is_valid)
            .collect();
        if valid_displays.is_empty() {
            self.reset();
            return RelativeStepOutcome {
                new_x: cx,
                new_y: cy,
                edge_trigger: None,
            };
        }

        let cand_x = cx as i64 + dx as i64;
        let cand_y = cy as i64 + dy as i64;

        let (new_x, new_y) = if valid_displays.iter().any(|d| d.contains(cand_x, cand_y)) {
            (
                cand_x.clamp(i32::MIN as i64, i32::MAX as i64) as i32,
                cand_y.clamp(i32::MIN as i64, i32::MAX as i64) as i32,
            )
        } else {
            clamp_to_display_union(cx, cy, cand_x, cand_y, &valid_displays)
        };

        let Some(cfg) = trigger_cfg else {
            self.reset();
            return RelativeStepOutcome {
                new_x,
                new_y,
                edge_trigger: None,
            };
        };

        if cfg.edge == KvmEdge::KVM_EDGE_UNSPECIFIED {
            self.reset();
            return RelativeStepOutcome {
                new_x,
                new_y,
                edge_trigger: None,
            };
        }

        let segments = open_exterior_segments(
            &valid_displays,
            cfg.target_display_id,
            cfg.edge,
            cfg.corner_deadzone_px,
        );
        let on_open_edge = segments.iter().any(|s| s.contains_point(new_x, new_y));
        if !on_open_edge {
            self.reset();
            return RelativeStepOutcome {
                new_x,
                new_y,
                edge_trigger: None,
            };
        }

        let outward_px = outward_overflow_px(cfg.edge, cand_x, cand_y, new_x, new_y);
        if outward_px == 0 {
            return RelativeStepOutcome {
                new_x,
                new_y,
                edge_trigger: None,
            };
        }

        let gap_limit_ms = cfg.dwell_ms.saturating_add(EDGE_PUSH_GAP_RESET_MS);
        if let Some(prev) = self.last_push_at {
            if now.saturating_duration_since(prev).as_millis() as u64 > gap_limit_ms {
                self.push_accum_px = 0;
                self.edge_dwell_since = Some(now);
            }
        }
        self.last_push_at = Some(now);
        self.push_accum_px = self.push_accum_px.saturating_add(outward_px);
        let dwell_start = *self.edge_dwell_since.get_or_insert(now);
        let dwelled_ms = now.saturating_duration_since(dwell_start).as_millis() as u64;

        let push_reached = self.push_accum_px >= cfg.edge_push_threshold_px;
        let dwell_reached = cfg.dwell_ms > 0 && dwelled_ms >= cfg.dwell_ms;

        if push_reached || dwell_reached {
            let varying = match cfg.edge {
                KvmEdge::KVM_EDGE_LEFT | KvmEdge::KVM_EDGE_RIGHT => new_y,
                KvmEdge::KVM_EDGE_TOP | KvmEdge::KVM_EDGE_BOTTOM => new_x,
                KvmEdge::KVM_EDGE_UNSPECIFIED => 0,
            };
            let axis_ratio = pos_to_ratio(&segments, varying);
            self.reset();
            return RelativeStepOutcome {
                new_x,
                new_y,
                edge_trigger: Some(EdgeReturnTrigger {
                    return_edge: cfg.edge,
                    axis_ratio,
                }),
            };
        }

        RelativeStepOutcome {
            new_x,
            new_y,
            edge_trigger: None,
        }
    }
}

fn clamp_to_display_union(
    cx: i32,
    cy: i32,
    cand_x: i64,
    cand_y: i64,
    displays: &[DisplayRect],
) -> (i32, i32) {
    let cur_x = cx as i64;
    let cur_y = cy as i64;
    let mut best_point = displays[0].clamp_point(cand_x, cand_y);
    let mut best_dist2 = displays[0].squared_distance_to(cand_x, cand_y);
    let mut best_contains_cur = displays[0].contains(cur_x, cur_y);

    for d in displays.iter().skip(1) {
        let dist2 = d.squared_distance_to(cand_x, cand_y);
        let contains_cur = d.contains(cur_x, cur_y);
        if dist2 < best_dist2 || (dist2 == best_dist2 && contains_cur && !best_contains_cur) {
            best_dist2 = dist2;
            best_point = d.clamp_point(cand_x, cand_y);
            best_contains_cur = contains_cur;
        }
    }
    best_point
}

#[inline]
fn outward_overflow_px(edge: KvmEdge, cand_x: i64, cand_y: i64, new_x: i32, new_y: i32) -> u32 {
    let overflow = match edge {
        KvmEdge::KVM_EDGE_LEFT => (new_x as i64 - cand_x).max(0),
        KvmEdge::KVM_EDGE_RIGHT => (cand_x - new_x as i64).max(0),
        KvmEdge::KVM_EDGE_TOP => (new_y as i64 - cand_y).max(0),
        KvmEdge::KVM_EDGE_BOTTOM => (cand_y - new_y as i64).max(0),
        KvmEdge::KVM_EDGE_UNSPECIFIED => 0,
    };
    overflow.min(u32::MAX as i64) as u32
}

/// Computes all open exterior edge segments along `edge` that are NOT occluded/abutting
/// any other local display, with corner deadzones applied at free outer corners and clamped
/// via `deadzone.min(seg_len / 6)`.
pub fn open_exterior_segments(
    displays: &[DisplayRect],
    target_display_id: Option<u32>,
    edge: KvmEdge,
    corner_deadzone_px: u32,
) -> Vec<EdgeSegment> {
    if edge == KvmEdge::KVM_EDGE_UNSPECIFIED {
        return Vec::new();
    }
    let valid: Vec<DisplayRect> = displays
        .iter()
        .copied()
        .filter(DisplayRect::is_valid)
        .collect();
    if valid.is_empty() {
        return Vec::new();
    }

    let mut out = Vec::new();
    for (idx, d) in valid.iter().enumerate() {
        if let Some(target_id) = target_display_id {
            if d.display_id != target_id {
                continue;
            }
        } else if has_display_outward_of(&valid, idx, edge) {
            continue;
        }
        let (line_coord, fixed_coord, span_start, span_end) = display_edge_bounds(d, edge);
        let mut occluders = Vec::new();
        for (other_idx, other) in valid.iter().enumerate() {
            if other_idx == idx {
                continue;
            }
            if let Some((os, oe)) = occluding_interval(other, edge, line_coord) {
                if oe > os {
                    occluders.push((os, oe));
                }
            }
        }
        let raw_open = subtract_intervals(span_start, span_end, &mut occluders);
        for (raw_start, raw_end) in raw_open {
            if raw_end <= raw_start {
                continue;
            }
            let seg_len = (raw_end - raw_start).min(u32::MAX as i64) as u32;
            let effective_dz = corner_deadzone_px.min(seg_len / 6) as i64;

            let start_is_free = raw_start == span_start
                && !edge_continues_across(&valid, idx, edge, line_coord, raw_start, false);
            let end_is_free = raw_end == span_end
                && !edge_continues_across(&valid, idx, edge, line_coord, raw_end, true);

            let adj_start = if start_is_free {
                raw_start + effective_dz
            } else {
                raw_start
            };
            let adj_end = if end_is_free {
                raw_end - effective_dz
            } else {
                raw_end
            };

            if adj_end > adj_start {
                out.push(EdgeSegment {
                    display_id: d.display_id,
                    edge,
                    fixed_coord,
                    start: adj_start.clamp(i32::MIN as i64, i32::MAX as i64) as i32,
                    end: adj_end.clamp(i32::MIN as i64, i32::MAX as i64) as i32,
                });
            }
        }
    }

    out.sort_by_key(|s| (s.start, s.end, s.display_id));
    out
}

/// Returns true if another display sits strictly outward beyond `displays[self_idx]` along `edge`,
/// meaning `displays[self_idx]`'s unoccluded overhang on `edge` is an interior step rather than
/// part of the desktop's outer envelope.
#[inline]
fn has_display_outward_of(displays: &[DisplayRect], self_idx: usize, edge: KvmEdge) -> bool {
    let d = displays[self_idx];
    displays.iter().enumerate().any(|(i, other)| {
        i != self_idx
            && match edge {
                KvmEdge::KVM_EDGE_LEFT => other.right() <= d.left() + SEAM_TOLERANCE_PX,
                KvmEdge::KVM_EDGE_RIGHT => other.left() >= d.right() - SEAM_TOLERANCE_PX,
                KvmEdge::KVM_EDGE_TOP => other.bottom() <= d.top() + SEAM_TOLERANCE_PX,
                KvmEdge::KVM_EDGE_BOTTOM => other.top() >= d.bottom() - SEAM_TOLERANCE_PX,
                KvmEdge::KVM_EDGE_UNSPECIFIED => false,
            }
    })
}

#[inline]
fn display_edge_bounds(d: &DisplayRect, edge: KvmEdge) -> (i64, i32, i64, i64) {
    match edge {
        KvmEdge::KVM_EDGE_LEFT => (d.left(), d.x, d.top(), d.bottom()),
        KvmEdge::KVM_EDGE_RIGHT => (
            d.right(),
            (d.right() - 1).clamp(i32::MIN as i64, i32::MAX as i64) as i32,
            d.top(),
            d.bottom(),
        ),
        KvmEdge::KVM_EDGE_TOP => (d.top(), d.y, d.left(), d.right()),
        KvmEdge::KVM_EDGE_BOTTOM => (
            d.bottom(),
            (d.bottom() - 1).clamp(i32::MIN as i64, i32::MAX as i64) as i32,
            d.left(),
            d.right(),
        ),
        KvmEdge::KVM_EDGE_UNSPECIFIED => (0, 0, 0, 0),
    }
}

#[inline]
fn occluding_interval(other: &DisplayRect, edge: KvmEdge, line_coord: i64) -> Option<(i64, i64)> {
    match edge {
        KvmEdge::KVM_EDGE_LEFT => {
            if other.right() >= line_coord - SEAM_TOLERANCE_PX && other.left() < line_coord {
                Some((other.top(), other.bottom()))
            } else {
                None
            }
        }
        KvmEdge::KVM_EDGE_RIGHT => {
            if other.left() <= line_coord + SEAM_TOLERANCE_PX && other.right() > line_coord {
                Some((other.top(), other.bottom()))
            } else {
                None
            }
        }
        KvmEdge::KVM_EDGE_TOP => {
            if other.bottom() >= line_coord - SEAM_TOLERANCE_PX && other.top() < line_coord {
                Some((other.left(), other.right()))
            } else {
                None
            }
        }
        KvmEdge::KVM_EDGE_BOTTOM => {
            if other.top() <= line_coord + SEAM_TOLERANCE_PX && other.bottom() > line_coord {
                Some((other.left(), other.right()))
            } else {
                None
            }
        }
        KvmEdge::KVM_EDGE_UNSPECIFIED => None,
    }
}

/// Checks if another display extends the same exterior edge across `boundary` (e.g. stacked
/// vertically with aligned Left edges), in which case `boundary` is a shared join rather than
/// a free outer corner.
fn edge_continues_across(
    displays: &[DisplayRect],
    self_idx: usize,
    edge: KvmEdge,
    line_coord: i64,
    boundary: i64,
    is_end: bool,
) -> bool {
    for (other_idx, other) in displays.iter().enumerate() {
        if other_idx == self_idx {
            continue;
        }
        let (other_line, _, other_start, other_end) = display_edge_bounds(other, edge);
        if (other_line - line_coord).abs() > SEAM_TOLERANCE_PX {
            continue;
        }
        if is_end {
            if other_start <= boundary + SEAM_TOLERANCE_PX && other_end > boundary {
                return true;
            }
        } else if other_end >= boundary - SEAM_TOLERANCE_PX && other_start < boundary {
            return true;
        }
    }
    false
}

fn subtract_intervals(start: i64, end: i64, occluders: &mut [(i64, i64)]) -> Vec<(i64, i64)> {
    if end <= start {
        return Vec::new();
    }
    occluders.sort_by_key(|&(s, e)| (s, e));
    let mut cursor = start;
    let mut result = Vec::new();
    for &(os, oe) in occluders.iter() {
        let cs = os.max(start);
        let ce = oe.min(end);
        if ce <= cs {
            continue;
        }
        if cs > cursor {
            result.push((cursor, cs));
        }
        if ce > cursor {
            cursor = ce;
        }
        if cursor >= end {
            break;
        }
    }
    if cursor < end {
        result.push((cursor, end));
    }
    result
}

#[inline]
pub fn sanitize_ratio(ratio: f32) -> f32 {
    if ratio.is_finite() {
        ratio.clamp(0.0, 1.0)
    } else {
        0.5
    }
}

/// Maps a logical coordinate along the varying axis of `segments` to a normalized ratio `[0.0, 1.0]`.
pub fn pos_to_ratio(segments: &[EdgeSegment], pos: i32) -> f32 {
    let total_len: i64 = segments.iter().map(EdgeSegment::len).sum();
    if total_len <= 1 {
        return 0.5;
    }
    let pos64 = pos as i64;
    let mut offset_so_far: i64 = 0;
    let mut best_offset: i64 = 0;
    let mut best_dist: i64 = i64::MAX;

    for seg in segments {
        let len = seg.len();
        if len <= 0 {
            continue;
        }
        let s = seg.start as i64;
        let last = seg.end as i64 - 1;
        if pos64 >= s && pos64 <= last {
            let off = offset_so_far + (pos64 - s);
            return ((off as f64) / ((total_len - 1) as f64)).clamp(0.0, 1.0) as f32;
        }
        let clamped = pos64.clamp(s, last);
        let dist = (pos64 - clamped).abs();
        if dist < best_dist {
            best_dist = dist;
            best_offset = offset_so_far + (clamped - s);
        }
        offset_so_far += len;
    }

    ((best_offset as f64) / ((total_len - 1) as f64)).clamp(0.0, 1.0) as f32
}

/// Maps a normalized ratio `[0.0, 1.0]` to an exact logical entry coordinate `(x, y)` on the
/// open exterior edge of `displays`. Falls back to the target/primary display's raw edge if
/// no open exterior segment exists, guaranteeing a valid coordinate inside `displays`.
pub fn ratio_to_entry_pos(
    displays: &[DisplayRect],
    target_display_id: Option<u32>,
    entry_edge: KvmEdge,
    corner_deadzone_px: u32,
    ratio: f32,
) -> Option<(i32, i32)> {
    let valid: Vec<DisplayRect> = displays
        .iter()
        .copied()
        .filter(DisplayRect::is_valid)
        .collect();
    if valid.is_empty() {
        return None;
    }
    let safe_ratio = sanitize_ratio(ratio) as f64;

    if entry_edge == KvmEdge::KVM_EDGE_UNSPECIFIED {
        let primary = valid.iter().find(|d| d.is_primary).unwrap_or(&valid[0]);
        return Some((
            (primary.left() + primary.width as i64 / 2) as i32,
            (primary.top() + primary.height as i64 / 2) as i32,
        ));
    }

    let mut segments =
        open_exterior_segments(&valid, target_display_id, entry_edge, corner_deadzone_px);
    if segments.is_empty() {
        let fallback = target_display_id
            .and_then(|id| valid.iter().find(|d| d.display_id == id))
            .or_else(|| valid.iter().find(|d| d.is_primary))
            .unwrap_or(&valid[0]);
        let (_, fixed_coord, span_start, span_end) = display_edge_bounds(fallback, entry_edge);
        segments.push(EdgeSegment {
            display_id: fallback.display_id,
            edge: entry_edge,
            fixed_coord,
            start: span_start as i32,
            end: span_end as i32,
        });
    }

    let total_len: i64 = segments.iter().map(EdgeSegment::len).sum();
    if total_len <= 0 {
        return None;
    }
    let target_offset = (safe_ratio * ((total_len - 1) as f64)).round() as i64;
    let mut rem = target_offset.clamp(0, total_len - 1);

    for seg in &segments {
        let len = seg.len();
        if len <= 0 {
            continue;
        }
        if rem < len {
            let varying = (seg.start as i64 + rem) as i32;
            return Some(match entry_edge {
                KvmEdge::KVM_EDGE_LEFT | KvmEdge::KVM_EDGE_RIGHT => (seg.fixed_coord, varying),
                KvmEdge::KVM_EDGE_TOP | KvmEdge::KVM_EDGE_BOTTOM => (varying, seg.fixed_coord),
                KvmEdge::KVM_EDGE_UNSPECIFIED => (seg.fixed_coord, varying),
            });
        }
        rem -= len;
    }

    let last = segments.last()?;
    let varying = last.end.saturating_sub(1);
    Some(match entry_edge {
        KvmEdge::KVM_EDGE_LEFT | KvmEdge::KVM_EDGE_RIGHT => (last.fixed_coord, varying),
        KvmEdge::KVM_EDGE_TOP | KvmEdge::KVM_EDGE_BOTTOM => (varying, last.fixed_coord),
        KvmEdge::KVM_EDGE_UNSPECIFIED => (last.fixed_coord, varying),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    fn rect(id: u32, x: i32, y: i32, width: u32, height: u32, is_primary: bool) -> DisplayRect {
        DisplayRect {
            display_id: id,
            x,
            y,
            width,
            height,
            is_primary,
        }
    }

    #[test]
    fn single_display_open_edge_and_deadzone_clamp() {
        let d = [rect(1, 0, 0, 1920, 1080, true)];
        let right = open_exterior_segments(&d, Some(1), KvmEdge::KVM_EDGE_RIGHT, 60);
        assert_eq!(
            right,
            vec![EdgeSegment {
                display_id: 1,
                edge: KvmEdge::KVM_EDGE_RIGHT,
                fixed_coord: 1919,
                start: 60,
                end: 1020,
            }]
        );

        let small = [rect(2, 0, 0, 200, 120, true)];
        let small_left = open_exterior_segments(&small, Some(2), KvmEdge::KVM_EDGE_LEFT, 60);
        assert_eq!(
            small_left,
            vec![EdgeSegment {
                display_id: 2,
                edge: KvmEdge::KVM_EDGE_LEFT,
                fixed_coord: 0,
                start: 20,
                end: 100,
            }]
        );
    }

    #[test]
    fn dual_display_internal_seam_is_never_open() {
        let dual = [
            rect(1, 0, 0, 1920, 1080, true),
            rect(2, 1920, 0, 2560, 1440, false),
        ];
        assert!(open_exterior_segments(&dual, Some(1), KvmEdge::KVM_EDGE_RIGHT, 60).is_empty());

        let d2_left = open_exterior_segments(&dual, Some(2), KvmEdge::KVM_EDGE_LEFT, 60);
        assert_eq!(
            d2_left,
            vec![EdgeSegment {
                display_id: 2,
                edge: KvmEdge::KVM_EDGE_LEFT,
                fixed_coord: 1920,
                start: 1080,
                end: 1380,
            }]
        );

        let gap_dual = [
            rect(1, 0, 0, 1919, 1080, true),
            rect(2, 1920, 0, 1920, 1080, false),
        ];
        assert!(open_exterior_segments(&gap_dual, Some(1), KvmEdge::KVM_EDGE_RIGHT, 60).is_empty());
        assert!(open_exterior_segments(&gap_dual, Some(2), KvmEdge::KVM_EDGE_LEFT, 60).is_empty());
    }

    #[test]
    fn negative_origin_and_l_shaped_sliding_without_centering() {
        let displays = [
            rect(1, 0, 0, 1920, 1080, true),
            rect(2, -1440, 300, 1440, 900, false),
        ];
        let mut ptr = KvmPointerState::default();
        let now = Instant::now();

        let s1 = ptr.step_relative_move(5, 500, -20, 10, &displays, None, now);
        assert_eq!((s1.new_x, s1.new_y), (-15, 510));

        let s2 = ptr.step_relative_move(-15, 305, -10, -20, &displays, None, now);
        assert_eq!((s2.new_x, s2.new_y), (-25, 300));

        let s3 = ptr.step_relative_move(-1435, 600, -30, 15, &displays, None, now);
        assert_eq!((s3.new_x, s3.new_y), (-1440, 615));
    }

    #[test]
    fn edge_return_triggers_on_push_threshold_and_dwell_and_respects_deadzone() {
        let displays = [rect(1, 0, 0, 1920, 1080, true)];
        let cfg = EdgeTriggerConfig {
            target_display_id: None,
            edge: KvmEdge::KVM_EDGE_LEFT,
            corner_deadzone_px: 60,
            edge_push_threshold_px: 12,
            dwell_ms: 70,
        };
        let t0 = Instant::now();
        let mut ptr = KvmPointerState::default();

        let dead = ptr.step_relative_move(0, 20, -50, 0, &displays, Some(&cfg), t0);
        assert_eq!((dead.new_x, dead.new_y), (0, 20));
        assert!(dead.edge_trigger.is_none());

        let p1 = ptr.step_relative_move(0, 540, -6, 0, &displays, Some(&cfg), t0);
        assert!(p1.edge_trigger.is_none());
        let p2 = ptr.step_relative_move(
            0,
            540,
            -6,
            0,
            &displays,
            Some(&cfg),
            t0 + Duration::from_millis(10),
        );
        let trig = p2.edge_trigger.expect("push threshold should trigger");
        assert_eq!(trig.return_edge, KvmEdge::KVM_EDGE_LEFT);
        assert!((trig.axis_ratio - 0.5).abs() < 0.01);

        let _ = ptr.step_relative_move(0, 540, -8, 0, &displays, Some(&cfg), t0);
        let away = ptr.step_relative_move(
            0,
            540,
            5,
            0,
            &displays,
            Some(&cfg),
            t0 + Duration::from_millis(5),
        );
        assert_eq!(away.new_x, 5);
        assert!(away.edge_trigger.is_none());

        let d1 = ptr.step_relative_move(0, 540, -1, 0, &displays, Some(&cfg), t0);
        assert!(d1.edge_trigger.is_none());
        let d2 = ptr.step_relative_move(
            0,
            540,
            -1,
            0,
            &displays,
            Some(&cfg),
            t0 + Duration::from_millis(75),
        );
        assert!(d2.edge_trigger.is_some());

        // A stale 1px touch after a long idle pause on the edge must not falsely eject.
        let s1 = ptr.step_relative_move(0, 540, -1, 0, &displays, Some(&cfg), t0);
        assert!(s1.edge_trigger.is_none());
        let s2 = ptr.step_relative_move(
            0,
            540,
            -1,
            0,
            &displays,
            Some(&cfg),
            t0 + Duration::from_secs(3),
        );
        assert!(s2.edge_trigger.is_none());
    }

    #[test]
    fn ratio_mapping_roundtrip_and_sanitization() {
        let displays = [rect(1, -1920, -200, 1920, 1080, true)];
        let segs = open_exterior_segments(&displays, Some(1), KvmEdge::KVM_EDGE_RIGHT, 60);
        assert_eq!(segs.len(), 1);
        assert_eq!(segs[0].start, -140);
        assert_eq!(segs[0].end, 820);

        let (x0, y0) =
            ratio_to_entry_pos(&displays, Some(1), KvmEdge::KVM_EDGE_RIGHT, 60, 0.0).unwrap();
        assert_eq!((x0, y0), (-1, -140));
        assert!((pos_to_ratio(&segs, y0) - 0.0).abs() < 1e-6);

        let (x1, y1) =
            ratio_to_entry_pos(&displays, Some(1), KvmEdge::KVM_EDGE_RIGHT, 60, 1.0).unwrap();
        assert_eq!((x1, y1), (-1, 819));
        assert!((pos_to_ratio(&segs, y1) - 1.0).abs() < 1e-6);

        for bad in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY, -5.0, 99.0] {
            let (bx, by) =
                ratio_to_entry_pos(&displays, Some(1), KvmEdge::KVM_EDGE_RIGHT, 60, bad).unwrap();
            assert!(displays[0].contains(bx as i64, by as i64));
        }
    }

    #[test]
    fn proto_display_rect_roundtrip() {
        let orig = rect(42, -2560, 120, 2560, 1440, false);
        let proto: KvmDisplayRect = (&orig).into();
        let back: DisplayRect = (&proto).into();
        assert_eq!(orig, back);
    }

    #[test]
    fn unequal_height_side_by_side_excludes_interior_overhang_for_auto_edge() {
        // Primary real-world layout: MBP built-in (1512x982) + external 27" (2560x1440) side by side.
        let top_aligned = [
            rect(1, 0, 0, 1512, 982, true),
            rect(2, 1512, 0, 2560, 1440, false),
        ];
        let left_segs = open_exterior_segments(&top_aligned, None, KvmEdge::KVM_EDGE_LEFT, 60);
        assert_eq!(
            left_segs,
            vec![EdgeSegment {
                display_id: 1,
                edge: KvmEdge::KVM_EDGE_LEFT,
                fixed_coord: 0,
                start: 60,
                end: 922,
            }]
        );

        let (ex, ey) =
            ratio_to_entry_pos(&top_aligned, None, KvmEdge::KVM_EDGE_LEFT, 60, 0.75).unwrap();
        assert_eq!(ex, 0);
        assert!((60..922).contains(&ey));

        // Pushing left into the right monitor's lower overhang wall (x=1512, y=1100) must NOT fire EdgeReturn.
        let cfg = EdgeTriggerConfig {
            target_display_id: None,
            edge: KvmEdge::KVM_EDGE_LEFT,
            corner_deadzone_px: 60,
            edge_push_threshold_px: 12,
            dwell_ms: 70,
        };
        let mut ptr = KvmPointerState::default();
        let t0 = Instant::now();
        let res = ptr.step_relative_move(1512, 1100, -25, 0, &top_aligned, Some(&cfg), t0);
        assert_eq!((res.new_x, res.new_y), (1512, 1100));
        assert!(res.edge_trigger.is_none());

        // Bottom-aligned MBP (y=458) + tall external monitor: entry at top ratio still lands on left display (x=0).
        let bottom_aligned = [
            rect(1, 0, 458, 1512, 982, true),
            rect(2, 1512, 0, 2560, 1440, false),
        ];
        let (bx, by) =
            ratio_to_entry_pos(&bottom_aligned, None, KvmEdge::KVM_EDGE_LEFT, 60, 0.1).unwrap();
        assert_eq!(bx, 0);
        assert!((518..1380).contains(&by));

        // Vertically stacked displays retain both screens along the shared outer LEFT envelope.
        let stacked = [
            rect(1, 0, -1080, 1920, 1080, false),
            rect(2, 0, 0, 2560, 1440, true),
        ];
        let stacked_left = open_exterior_segments(&stacked, None, KvmEdge::KVM_EDGE_LEFT, 60);
        assert_eq!(stacked_left.len(), 2);
        assert!(stacked_left.iter().all(|s| s.fixed_coord == 0));
    }
}
