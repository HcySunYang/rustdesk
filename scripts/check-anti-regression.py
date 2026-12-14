#!/usr/bin/env python3
"""VibeRemote Anti-Regression Benchmark Gate Comparator (Phase 1K · E0a · B4).

Evaluates L1 (transport weak-network simulation), L2 (IDE VideoToolbox codec
quality & speed), and L3 (real-device 60s telemetry) benchmark JSON reports
against a locked baseline using the 4 hard gates defined in
docs/viberemote/anti-regression-benchmark-spec.md §2.2.

Exit codes:
  0 - All evaluated hard gates PASS and zero HEVC_REALTIME_TIER_SHIFT findings.
  1 - One or more hard gates FAILED, or schema/anti-bypass/sanitization error.
  2 - Zero hard-gate failures, but one or more L2 H265 scenarios triggered
      HEVC_REALTIME_TIER_SHIFT (inconclusive cross-tier comparison; rerun required).
"""

from __future__ import annotations

import argparse
import getpass
import json
import math
import os
import re
import socket
import sys
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

EPS = 1e-9

CANONICAL_L1_PROFILES = (
    "P0_LAN",
    "P1_CrossNetGood",
    "P2_ScrollBurst",
    "P3_PoorCrossNet",
)
L1_GATE1_PROFILES = frozenset(("P1_CrossNetGood", "P2_ScrollBurst"))
L1_CONFIG_STRING_KEYS = ("loss_model",)
L1_CONFIG_NUMERIC_KEYS = (
    "base_rtt_ms",
    "jitter_ms",
    "bandwidth_mbps",
    "queue_bytes",
    "loss_rate_pct",
    "burst_len_min",
    "burst_len_max",
)

CANONICAL_L2_PROFILES = (
    "H265_Balanced_12Mbps",
    "H265_Best_30Mbps",
    "H264_Balanced_12Mbps",
)
CANONICAL_L2_SCENARIOS = (
    "S0_StaticDarkIde",
    "S1_ScrollIde",
    "S2_SceneCut",
)
L3_STAGE_KEYS = (
    "capture_wait_ms",
    "encode_ms",
    "tx_queue_ms",
    "net_rtt_ms",
    "decode_ms",
    "render_interval_ms",
)

GATE1_REL_LIMIT = 0.10
GATE2_REL_LIMIT = 0.15
GATE2_ABS_TARGET = 1.35
GATE3_SSIM_DROP_LIMIT = 0.005
GATE3_PSNR_DROP_LIMIT = 0.5
GATE3_BURST_REL_LIMIT = 0.20
GATE4_REL_LIMIT = 0.15
GATE4_ABS_OFFSET_MS = 20.0
CHAOTIC_DISPERSION_SPAN_LIMIT = 0.25
HEVC_TIER_THRESHOLD_MS = 7.0
HEVC_TIER_SHIFT_DELTA_MS = 2.0

# Sanitization patterns
_IPV4_RE = re.compile(
    r"\b(?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){3}\b"
)
_EMAIL_RE = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
_URL_SCHEME_RE = re.compile(r"\b(?:https?|wss?)://", re.IGNORECASE)
_HOME_PATH_RE = re.compile(r"(?:/Users/|/home/|[A-Za-z]:\\Users\\)", re.IGNORECASE)
_SECRET_PATTERN_RE = re.compile(
    r"(?:-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----|ghp_[A-Za-z0-9]{20,}|"
    r"sk-[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|LTAI[A-Za-z0-9]{12,})"
)
_FORBIDDEN_KEYS = frozenset(
    (
        "password",
        "passwd",
        "secret",
        "token",
        "access_token",
        "private_key",
        "peer_id",
        "device_id",
        "remote_id",
        "hostname",
        "username",
        "user_home",
        "public_ip",
        "ip_address",
        "email",
    )
)


@dataclass
class CheckRow:
    layer: str
    gate: str
    target: str
    metric: str
    baseline: str
    current: str
    delta: str
    status: str  # PASS | FAIL | INCONCLUSIVE | INFO
    notes: str = ""
    flags: list[str] = field(default_factory=list)


@dataclass
class GateSummary:
    verdict: str
    exit_code: int
    strict: bool
    evaluated_layers: list[str]
    baseline_meta: dict[str, Any] | None
    current_meta: dict[str, Any] | None
    counts: dict[str, int]
    errors: list[str]
    rows: list[CheckRow]


def _reject_non_finite(constant: str) -> Any:
    raise ValueError(f"Non-finite JSON constant not allowed: {constant}")


def _is_int(val: Any) -> bool:
    return not isinstance(val, bool) and isinstance(val, int)


def _is_num(val: Any) -> bool:
    return (
        not isinstance(val, bool)
        and isinstance(val, (int, float))
        and math.isfinite(float(val))
    )


def _assert_finite_tree(obj: Any, path: str = "$") -> None:
    if isinstance(obj, bool) or obj is None or isinstance(obj, str):
        return
    if isinstance(obj, (int, float)):
        if not math.isfinite(float(obj)):
            raise ValueError(f"Non-finite number at {path}: {obj!r}")
        return
    if isinstance(obj, list):
        for idx, item in enumerate(obj):
            _assert_finite_tree(item, f"{path}[{idx}]")
        return
    if isinstance(obj, dict):
        for k, v in obj.items():
            if not isinstance(k, str):
                raise ValueError(f"Non-string JSON key at {path}: {k!r}")
            _assert_finite_tree(v, f"{path}.{k}")
        return
    raise ValueError(f"Unsupported JSON type at {path}: {type(obj).__name__}")


def load_json_strict(path: Path) -> Any:
    try:
        raw = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise ValueError(f"Failed to read {path}: {exc}") from exc
    try:
        data = json.loads(raw, parse_constant=_reject_non_finite)
    except json.JSONDecodeError as exc:
        raise ValueError(f"Invalid JSON in {path}: {exc}") from exc
    _assert_finite_tree(data)
    return data


_LAYER_ALIASES: dict[str, str] = {
    "l1": "l1",
    "l1_transport": "l1",
    "l2": "l2",
    "l2_codec": "l2",
    "l3": "l3",
}


def _canonical_layer_key(raw_layer: Any) -> str | None:
    if not isinstance(raw_layer, str):
        return None
    return _LAYER_ALIASES.get(raw_layer.strip().lower())


def normalize_report(data: Any, label: str) -> dict[str, Any]:
    """Normalize either a unified bundle or a standalone L1/L2/L3 JSON report."""
    if not isinstance(data, dict):
        raise ValueError(f"{label}: top-level JSON must be an object")
    schema_version = data.get("schema_version")
    if not _is_int(schema_version) or schema_version != 1:
        raise ValueError(
            f"{label}: expected integer schema_version == 1, got {schema_version!r}"
        )

    if "layer" in data and data["layer"] is not None:
        layer = data["layer"]
        key = _canonical_layer_key(layer)
        if key is None:
            raise ValueError(
                f"{label}: invalid standalone layer {layer!r} "
                "(expected L1/l1_transport, L2/l2_codec, or L3)"
            )
        return {
            "meta": None,
            "l1": data if key == "l1" else None,
            "l2": data if key == "l2" else None,
            "l3": data if key == "l3" else None,
        }

    is_bundle = (
        data.get("kind") == "viberemote_anti_regression_benchmark"
        or any(k in data for k in ("l1", "l2", "l3"))
    )
    if not is_bundle:
        raise ValueError(
            f"{label}: unrecognized schema (missing 'layer' or bundle 'l1'/'l2'/'l3' keys)"
        )

    meta = data.get("meta")
    if meta is not None and not isinstance(meta, dict):
        raise ValueError(f"{label}: 'meta' must be an object or null")

    normalized: dict[str, Any] = {"meta": meta, "l1": None, "l2": None, "l3": None}
    for layer_key in ("l1", "l2", "l3"):
        section = data.get(layer_key)
        if section is None:
            continue
        if not isinstance(section, dict):
            raise ValueError(f"{label}: '{layer_key}' must be an object or null")
        sv = section.get("schema_version")
        if not _is_int(sv) or sv != 1:
            raise ValueError(
                f"{label}.{layer_key}: expected schema_version == 1, got {sv!r}"
            )
        sec_layer = section.get("layer")
        if _canonical_layer_key(sec_layer) != layer_key:
            raise ValueError(
                f"{label}.{layer_key}: expected layer matching '{layer_key}', got {sec_layer!r}"
            )
        normalized[layer_key] = section

    return normalized


def resolve_layers(
    layers_arg: str,
    baseline: dict[str, Any],
    current: dict[str, Any],
) -> list[str]:
    """Determine layers to evaluate and fail closed on any missing required layer."""
    arg = (layers_arg or "auto").strip().lower()
    if arg == "auto":
        selected = [k for k in ("l1", "l2", "l3") if baseline[k] is not None]
        if not selected:
            raise ValueError("baseline contains zero non-null layers to evaluate")
        missing_in_current = [k for k in selected if current[k] is None]
        if missing_in_current:
            raise ValueError(
                f"anti-bypass: current is missing baseline layer(s): {', '.join(missing_in_current)}"
            )
        return selected

    tokens = [tok.strip() for tok in arg.split(",") if tok.strip()]
    if not tokens:
        raise ValueError("--layers must not be empty")

    requested_set: set[str] = set()
    for tok in tokens:
        if tok == "all":
            requested_set.update(("l1", "l2", "l3"))
        elif tok in ("l1", "l2", "l3"):
            requested_set.add(tok)
        elif tok == "auto":
            raise ValueError("--layers cannot combine 'auto' with explicit layer names")
        else:
            raise ValueError(
                f"unknown layer {tok!r} in --layers (expected auto, all, l1, l2, l3)"
            )

    selected = [k for k in ("l1", "l2", "l3") if k in requested_set]
    for k in selected:
        if baseline[k] is None:
            raise ValueError(f"requested layer '{k}' is null/missing in baseline")
        if current[k] is None:
            raise ValueError(f"requested layer '{k}' is null/missing in current")
    return selected


def _require_dict(parent: dict[str, Any], key: str, path: str) -> dict[str, Any]:
    val = parent.get(key)
    if not isinstance(val, dict):
        raise ValueError(f"missing or non-object field: {path}.{key}")
    return val


def _require_num(parent: dict[str, Any], key: str, path: str) -> float:
    val = parent.get(key)
    if not _is_num(val):
        raise ValueError(f"missing or non-numeric field: {path}.{key} (got {val!r})")
    return float(val)


def _require_int(parent: dict[str, Any], key: str, path: str) -> int:
    val = parent.get(key)
    if not _is_int(val):
        raise ValueError(f"missing or non-integer field: {path}.{key} (got {val!r})")
    return int(val)


def _require_str(parent: dict[str, Any], key: str, path: str) -> str:
    val = parent.get(key)
    if not isinstance(val, str) or not val:
        raise ValueError(f"missing or non-string field: {path}.{key} (got {val!r})")
    return val


def _ordered_keys(canonical: tuple[str, ...], base_map: dict[str, Any]) -> list[str]:
    ordered = list(canonical)
    extras = sorted(k for k in base_map.keys() if k not in ordered)
    ordered.extend(extras)
    return ordered


def _extract_dispersion_range(
    report: dict[str, Any], key: str, path: str
) -> tuple[float, float] | None:
    disp = report.get("trial_dispersion")
    if disp is None:
        return None
    if not isinstance(disp, dict):
        raise ValueError(f"{path}.trial_dispersion must be an object or null")
    entry = disp.get(key)
    if entry is None:
        return None
    if not isinstance(entry, dict):
        raise ValueError(f"{path}.trial_dispersion.{key} must be an object or null")
    lo = _require_num(entry, "min", f"{path}.trial_dispersion.{key}")
    hi = _require_num(entry, "max", f"{path}.trial_dispersion.{key}")
    return (lo, hi)


def _fmt_num(val: float, decimals: int = 3, unit: str = "") -> str:
    return f"{val:.{decimals}f}{unit}"


def _fmt_rel_delta(base: float, cur: float) -> str:
    if base == 0.0:
        if abs(cur) <= EPS:
            return "+0.00%"
        return "+inf%" if cur > 0 else "-inf%"
    pct = ((cur - base) / base) * 100.0
    sign = "+" if pct >= 0 else ""
    return f"{sign}{pct:.2f}%"


def _fmt_abs_delta(base: float, cur: float, decimals: int = 3, unit: str = "") -> str:
    diff = cur - base
    sign = "+" if diff >= 0 else ""
    return f"{sign}{diff:.{decimals}f}{unit}"


def _eval_higher_is_worse_rel(
    base: float,
    cur: float,
    rel_limit: float,
    base_disp: tuple[float, float] | None,
    strict: bool,
) -> tuple[bool, list[str], list[str]]:
    """Evaluate a higher-is-worse relative gate with optional CHAOTIC_BASELINE_NOISE."""
    flags: list[str] = []
    notes: list[str] = []

    if base < 0.0:
        return False, flags, ["invalid negative baseline metric"]
    if base == 0.0:
        if cur > EPS:
            return False, flags, [f"baseline is 0.0 while current is {cur:.3f}"]
        return True, flags, []

    is_chaotic = False
    disp_max = base
    if base_disp is not None:
        disp_min, disp_max = base_disp
        if disp_max > disp_min and ((disp_max - disp_min) / base) > (
            CHAOTIC_DISPERSION_SPAN_LIMIT + EPS
        ):
            is_chaotic = True
            flags.append("CHAOTIC_BASELINE_NOISE")

    within_base = ((cur - base) / base) <= (rel_limit + EPS)
    if not is_chaotic:
        if within_base:
            return True, flags, notes
        notes.append(f"exceeds +{rel_limit * 100:.0f}% limit")
        return False, flags, notes

    if strict:
        if within_base:
            notes.append("CHAOTIC_BASELINE_NOISE (strict mode)")
            return True, flags, notes
        notes.append(
            f"CHAOTIC_BASELINE_NOISE: exceeds strict +{rel_limit * 100:.0f}% limit"
        )
        return False, flags, notes

    ceiling_anchor = max(base, disp_max)
    within_ceiling = ((cur - ceiling_anchor) / ceiling_anchor) <= (rel_limit + EPS)
    mult_label = f"{1.0 + rel_limit:.2f}x"
    if within_base:
        notes.append("CHAOTIC_BASELINE_NOISE")
        return True, flags, notes
    if within_ceiling:
        notes.append(
            f"CHAOTIC_BASELINE_NOISE: within {mult_label} baseline trial max ({disp_max:.3f})"
        )
        return True, flags, notes
    notes.append(
        f"CHAOTIC_BASELINE_NOISE: exceeds {mult_label} baseline trial max ({disp_max:.3f})"
    )
    return False, flags, notes


def _validate_l1_prechecks(
    base_l1: dict[str, Any], cur_l1: dict[str, Any]
) -> list[str]:
    base_profiles = _require_dict(base_l1, "profiles", "baseline.l1")
    cur_profiles = _require_dict(cur_l1, "profiles", "current.l1")
    required_profiles = _ordered_keys(CANONICAL_L1_PROFILES, base_profiles)

    for pid in required_profiles:
        if pid not in base_profiles or not isinstance(base_profiles[pid], dict):
            raise ValueError(f"anti-bypass: baseline.l1.profiles missing '{pid}'")
        if pid not in cur_profiles or not isinstance(cur_profiles[pid], dict):
            raise ValueError(f"anti-bypass: current.l1.profiles missing '{pid}'")

        b_cfg = _require_dict(base_profiles[pid], "config", f"baseline.l1.{pid}")
        c_cfg = _require_dict(cur_profiles[pid], "config", f"current.l1.{pid}")

        for skey in L1_CONFIG_STRING_KEYS:
            b_val = _require_str(b_cfg, skey, f"baseline.l1.{pid}.config")
            c_val = _require_str(c_cfg, skey, f"current.l1.{pid}.config")
            if b_val != c_val:
                raise ValueError(
                    f"anti-bypass: L1 {pid}.config.{skey} mismatch "
                    f"(baseline={b_val!r}, current={c_val!r})"
                )
        for nkey in L1_CONFIG_NUMERIC_KEYS:
            b_val = _require_num(b_cfg, nkey, f"baseline.l1.{pid}.config")
            c_val = _require_num(c_cfg, nkey, f"current.l1.{pid}.config")
            if abs(b_val - c_val) > EPS:
                raise ValueError(
                    f"anti-bypass: L1 {pid}.config.{nkey} mismatch "
                    f"(baseline={b_val}, current={c_val})"
                )

        cur_sent = _require_int(cur_profiles[pid], "frames_sent", f"current.l1.{pid}")
        cur_recv = _require_int(
            cur_profiles[pid], "frames_received", f"current.l1.{pid}"
        )
        if cur_sent <= 0 or cur_recv <= 0:
            raise ValueError(
                f"anti-bypass: current.l1.{pid} requires frames_sent > 0 and "
                f"frames_received > 0 (got sent={cur_sent}, received={cur_recv})"
            )

    return required_profiles


def evaluate_l1(
    base_l1: dict[str, Any],
    cur_l1: dict[str, Any],
    strict: bool,
) -> tuple[list[CheckRow], bool]:
    """Evaluate L1 Gates 1, 2, 4. Returns (rows, p2_scroll_burst_clean_passed)."""
    profile_ids = _validate_l1_prechecks(base_l1, cur_l1)
    base_profiles = base_l1["profiles"]
    cur_profiles = cur_l1["profiles"]

    rows: list[CheckRow] = []
    p2_clean_passed = True

    def _is_clean_pass(ok: bool, flags: list[str]) -> bool:
        return (
            ok
            and "DEBT_BASELINE_EXCEEDS_TARGET" not in flags
            and "CHAOTIC_BASELINE_NOISE" not in flags
        )

    for pid in profile_ids:
        bp = base_profiles[pid]
        cp = cur_profiles[pid]

        b_lat = _require_dict(bp, "frame_latency_ms", f"baseline.l1.{pid}")
        c_lat = _require_dict(cp, "frame_latency_ms", f"current.l1.{pid}")
        b_p99 = _require_num(b_lat, "p99", f"baseline.l1.{pid}.frame_latency_ms")
        c_p99 = _require_num(c_lat, "p99", f"current.l1.{pid}.frame_latency_ms")
        b_freeze = _require_num(bp, "max_freeze_ms", f"baseline.l1.{pid}")
        c_freeze = _require_num(cp, "max_freeze_ms", f"current.l1.{pid}")

        # Gate 1: Anti-Stutter (gated for P1 & P2, informational for P0 & P3)
        if pid in L1_GATE1_PROFILES:
            p99_disp = _extract_dispersion_range(
                bp, "frame_latency_p99_ms", f"baseline.l1.{pid}"
            )
            ok, flags, notes = _eval_higher_is_worse_rel(
                b_p99, c_p99, GATE1_REL_LIMIT, p99_disp, strict
            )
            if pid == "P2_ScrollBurst" and not _is_clean_pass(ok, flags):
                p2_clean_passed = False
            rows.append(
                CheckRow(
                    layer="L1",
                    gate="Gate 1 (Anti-Stutter)",
                    target=pid,
                    metric="frame_latency_ms.p99",
                    baseline=_fmt_num(b_p99, 3, " ms"),
                    current=_fmt_num(c_p99, 3, " ms"),
                    delta=_fmt_rel_delta(b_p99, c_p99),
                    status="PASS" if ok else "FAIL",
                    notes="; ".join(notes),
                    flags=flags,
                )
            )

            freeze_disp = _extract_dispersion_range(
                bp, "max_freeze_ms", f"baseline.l1.{pid}"
            )
            ok, flags, notes = _eval_higher_is_worse_rel(
                b_freeze, c_freeze, GATE1_REL_LIMIT, freeze_disp, strict
            )
            if pid == "P2_ScrollBurst" and not _is_clean_pass(ok, flags):
                p2_clean_passed = False
            rows.append(
                CheckRow(
                    layer="L1",
                    gate="Gate 1 (Anti-Stutter)",
                    target=pid,
                    metric="max_freeze_ms",
                    baseline=_fmt_num(b_freeze, 3, " ms"),
                    current=_fmt_num(c_freeze, 3, " ms"),
                    delta=_fmt_rel_delta(b_freeze, c_freeze),
                    status="PASS" if ok else "FAIL",
                    notes="; ".join(notes),
                    flags=flags,
                )
            )
        else:
            rows.append(
                CheckRow(
                    layer="L1",
                    gate="Info",
                    target=pid,
                    metric="frame_latency_ms.p99",
                    baseline=_fmt_num(b_p99, 3, " ms"),
                    current=_fmt_num(c_p99, 3, " ms"),
                    delta=_fmt_rel_delta(b_p99, c_p99),
                    status="INFO",
                    notes="informational (Gate 1 applies to P1/P2)",
                )
            )
            rows.append(
                CheckRow(
                    layer="L1",
                    gate="Info",
                    target=pid,
                    metric="max_freeze_ms",
                    baseline=_fmt_num(b_freeze, 3, " ms"),
                    current=_fmt_num(c_freeze, 3, " ms"),
                    delta=_fmt_rel_delta(b_freeze, c_freeze),
                    status="INFO",
                    notes="informational (Gate 1 applies to P1/P2)",
                )
            )

        # Gate 2: Anti-Storm (all L1 profiles)
        b_ratio_raw = bp.get("wire_to_video_ratio")
        c_ratio_raw = cp.get("wire_to_video_ratio")
        if not _is_num(b_ratio_raw) or float(b_ratio_raw) <= 0.0:
            if pid == "P2_ScrollBurst":
                p2_clean_passed = False
            rows.append(
                CheckRow(
                    layer="L1",
                    gate="Gate 2 (Anti-Storm)",
                    target=pid,
                    metric="wire_to_video_ratio",
                    baseline=str(b_ratio_raw),
                    current=str(c_ratio_raw),
                    delta="N/A",
                    status="FAIL",
                    notes="baseline wire_to_video_ratio must be finite > 0",
                )
            )
        elif not _is_num(c_ratio_raw) or float(c_ratio_raw) <= 0.0:
            if pid == "P2_ScrollBurst":
                p2_clean_passed = False
            rows.append(
                CheckRow(
                    layer="L1",
                    gate="Gate 2 (Anti-Storm)",
                    target=pid,
                    metric="wire_to_video_ratio",
                    baseline=_fmt_num(float(b_ratio_raw), 3, "x"),
                    current=str(c_ratio_raw),
                    delta="N/A",
                    status="FAIL",
                    notes="current wire_to_video_ratio must be finite > 0",
                )
            )
        else:
            b_ratio = float(b_ratio_raw)
            c_ratio = float(c_ratio_raw)
            ratio_disp = _extract_dispersion_range(
                bp, "wire_to_video_ratio", f"baseline.l1.{pid}"
            )
            rel_ok, flags, notes = _eval_higher_is_worse_rel(
                b_ratio, c_ratio, GATE2_REL_LIMIT, ratio_disp, strict
            )
            abs_ok = True
            if b_ratio <= GATE2_ABS_TARGET + EPS:
                if c_ratio > GATE2_ABS_TARGET + EPS:
                    abs_ok = False
                    notes.append(f"exceeds absolute target <= {GATE2_ABS_TARGET:.2f}x")
            else:
                flags.append("DEBT_BASELINE_EXCEEDS_TARGET")
                notes.append(
                    f"DEBT_BASELINE_EXCEEDS_TARGET (target <= {GATE2_ABS_TARGET:.2f}x)"
                )
                if strict and c_ratio > GATE2_ABS_TARGET + EPS:
                    abs_ok = False
                    notes.append(
                        f"strict mode: exceeds target <= {GATE2_ABS_TARGET:.2f}x"
                    )
            ok = rel_ok and abs_ok
            if pid == "P2_ScrollBurst" and not _is_clean_pass(ok, flags):
                p2_clean_passed = False
            rows.append(
                CheckRow(
                    layer="L1",
                    gate="Gate 2 (Anti-Storm)",
                    target=pid,
                    metric="wire_to_video_ratio",
                    baseline=_fmt_num(b_ratio, 3, "x"),
                    current=_fmt_num(c_ratio, 3, "x"),
                    delta=_fmt_rel_delta(b_ratio, c_ratio),
                    status="PASS" if ok else "FAIL",
                    notes="; ".join(notes),
                    flags=flags,
                )
            )

        # Gate 4: Anti-Input-Lag (all L1 profiles)
        base_rtt_ms = float(bp["config"]["base_rtt_ms"])
        vri1_target = base_rtt_ms + GATE4_ABS_OFFSET_MS
        b_vri1_raw = bp.get("vri1_p99_ms")
        c_vri1_raw = cp.get("vri1_p99_ms")
        if not _is_num(b_vri1_raw) or float(b_vri1_raw) <= 0.0:
            if pid == "P2_ScrollBurst":
                p2_clean_passed = False
            rows.append(
                CheckRow(
                    layer="L1",
                    gate="Gate 4 (Anti-Input-Lag)",
                    target=pid,
                    metric="vri1_p99_ms",
                    baseline=str(b_vri1_raw),
                    current=str(c_vri1_raw),
                    delta="N/A",
                    status="FAIL",
                    notes="baseline vri1_p99_ms must be finite > 0",
                )
            )
        elif not _is_num(c_vri1_raw) or float(c_vri1_raw) <= 0.0:
            if pid == "P2_ScrollBurst":
                p2_clean_passed = False
            rows.append(
                CheckRow(
                    layer="L1",
                    gate="Gate 4 (Anti-Input-Lag)",
                    target=pid,
                    metric="vri1_p99_ms",
                    baseline=_fmt_num(float(b_vri1_raw), 3, " ms"),
                    current=str(c_vri1_raw),
                    delta="N/A",
                    status="FAIL",
                    notes="current vri1_p99_ms must be finite > 0",
                )
            )
        else:
            b_vri1 = float(b_vri1_raw)
            c_vri1 = float(c_vri1_raw)
            vri1_disp = _extract_dispersion_range(
                bp, "vri1_p99_ms", f"baseline.l1.{pid}"
            )
            rel_ok, flags, notes = _eval_higher_is_worse_rel(
                b_vri1, c_vri1, GATE4_REL_LIMIT, vri1_disp, strict
            )
            abs_ok = True
            if b_vri1 <= vri1_target + EPS:
                if c_vri1 > vri1_target + EPS:
                    abs_ok = False
                    notes.append(
                        f"exceeds absolute target <= {vri1_target:.1f} ms (RTT+20ms)"
                    )
            else:
                flags.append("DEBT_BASELINE_EXCEEDS_TARGET")
                notes.append(
                    f"DEBT_BASELINE_EXCEEDS_TARGET (target <= {vri1_target:.1f} ms)"
                )
                if strict and c_vri1 > vri1_target + EPS:
                    abs_ok = False
                    notes.append(
                        f"strict mode: exceeds target <= {vri1_target:.1f} ms"
                    )
            ok = rel_ok and abs_ok
            if pid == "P2_ScrollBurst" and not _is_clean_pass(ok, flags):
                p2_clean_passed = False
            rows.append(
                CheckRow(
                    layer="L1",
                    gate="Gate 4 (Anti-Input-Lag)",
                    target=pid,
                    metric="vri1_p99_ms",
                    baseline=_fmt_num(b_vri1, 3, " ms"),
                    current=_fmt_num(c_vri1, 3, " ms"),
                    delta=_fmt_rel_delta(b_vri1, c_vri1),
                    status="PASS" if ok else "FAIL",
                    notes="; ".join(notes),
                    flags=flags,
                )
            )

    return rows, p2_clean_passed


def _validate_l2_prechecks(
    base_l2: dict[str, Any], cur_l2: dict[str, Any]
) -> list[tuple[str, str, list[str]]]:
    """Validate L2 anti-bypass invariants. Returns list of (profile_id, codec, scenario_ids)."""
    b_res = _require_dict(base_l2, "resolution", "baseline.l2")
    c_res = _require_dict(cur_l2, "resolution", "current.l2")
    b_w = _require_int(b_res, "width", "baseline.l2.resolution")
    b_h = _require_int(b_res, "height", "baseline.l2.resolution")
    c_w = _require_int(c_res, "width", "current.l2.resolution")
    c_h = _require_int(c_res, "height", "current.l2.resolution")
    if b_w <= 0 or b_h <= 0 or b_w != c_w or b_h != c_h:
        raise ValueError(
            f"anti-bypass: L2 resolution mismatch "
            f"(baseline={b_w}x{b_h}, current={c_w}x{c_h})"
        )

    b_fps = _require_int(base_l2, "fps", "baseline.l2")
    c_fps = _require_int(cur_l2, "fps", "current.l2")
    if b_fps <= 0 or b_fps != c_fps:
        raise ValueError(
            f"anti-bypass: L2 fps mismatch (baseline={b_fps}, current={c_fps})"
        )

    base_profiles = _require_dict(base_l2, "profiles", "baseline.l2")
    cur_profiles = _require_dict(cur_l2, "profiles", "current.l2")
    required_profiles = _ordered_keys(CANONICAL_L2_PROFILES, base_profiles)

    plan: list[tuple[str, str, list[str]]] = []
    for pid in required_profiles:
        if pid not in base_profiles or not isinstance(base_profiles[pid], dict):
            raise ValueError(f"anti-bypass: baseline.l2.profiles missing '{pid}'")
        if pid not in cur_profiles or not isinstance(cur_profiles[pid], dict):
            raise ValueError(f"anti-bypass: current.l2.profiles missing '{pid}'")

        b_cfg = _require_dict(base_profiles[pid], "config", f"baseline.l2.{pid}")
        c_cfg = _require_dict(cur_profiles[pid], "config", f"current.l2.{pid}")

        b_codec = _require_str(b_cfg, "codec", f"baseline.l2.{pid}.config")
        c_codec = _require_str(c_cfg, "codec", f"current.l2.{pid}.config")
        if b_codec != c_codec:
            raise ValueError(
                f"anti-bypass: L2 {pid}.config.codec mismatch "
                f"(baseline={b_codec!r}, current={c_codec!r})"
            )

        b_max_br = _require_num(b_cfg, "max_bitrate_kbps", f"baseline.l2.{pid}.config")
        c_max_br = _require_num(c_cfg, "max_bitrate_kbps", f"current.l2.{pid}.config")
        if abs(b_max_br - c_max_br) > EPS:
            raise ValueError(
                f"anti-bypass: L2 {pid}.config.max_bitrate_kbps mismatch "
                f"(baseline={b_max_br}, current={c_max_br})"
            )

        b_pfps = _require_int(b_cfg, "fps", f"baseline.l2.{pid}.config")
        c_pfps = _require_int(c_cfg, "fps", f"current.l2.{pid}.config")
        if b_pfps != c_pfps:
            raise ValueError(
                f"anti-bypass: L2 {pid}.config.fps mismatch "
                f"(baseline={b_pfps}, current={c_pfps})"
            )

        b_scenarios = _require_dict(
            base_profiles[pid], "scenarios", f"baseline.l2.{pid}"
        )
        c_scenarios = _require_dict(
            cur_profiles[pid], "scenarios", f"current.l2.{pid}"
        )
        required_scenarios = _ordered_keys(CANONICAL_L2_SCENARIOS, b_scenarios)

        for sid in required_scenarios:
            if sid not in b_scenarios or not isinstance(b_scenarios[sid], dict):
                raise ValueError(
                    f"anti-bypass: baseline.l2.{pid}.scenarios missing '{sid}'"
                )
            if sid not in c_scenarios or not isinstance(c_scenarios[sid], dict):
                raise ValueError(
                    f"anti-bypass: current.l2.{pid}.scenarios missing '{sid}'"
                )
            decoded = _require_int(
                c_scenarios[sid],
                "frames_decoded",
                f"current.l2.{pid}.scenarios.{sid}",
            )
            if decoded <= 0:
                raise ValueError(
                    f"anti-bypass: current.l2.{pid}.{sid} requires frames_decoded > 0 "
                    f"(got {decoded})"
                )

        plan.append((pid, b_codec, required_scenarios))

    return plan


def _hevc_tier(encode_p50_ms: float) -> str:
    return "Mode A" if encode_p50_ms < HEVC_TIER_THRESHOLD_MS else "Mode B"


def _spans_both_hevc_tiers(disp: tuple[float, float] | None) -> bool:
    if disp is None:
        return False
    lo, hi = disp
    return (
        lo < HEVC_TIER_THRESHOLD_MS
        and hi >= HEVC_TIER_THRESHOLD_MS
        and (hi - lo) >= (HEVC_TIER_SHIFT_DELTA_MS - EPS)
    )


def _detect_hevc_tier_shift(
    codec: str,
    b_sc: dict[str, Any],
    c_sc: dict[str, Any],
    target_path: str,
) -> tuple[bool, str, float, float]:
    b_enc = _require_dict(b_sc, "encode_ms", f"baseline.l2.{target_path}")
    c_enc = _require_dict(c_sc, "encode_ms", f"current.l2.{target_path}")
    b_p50 = _require_num(b_enc, "p50", f"baseline.l2.{target_path}.encode_ms")
    c_p50 = _require_num(c_enc, "p50", f"current.l2.{target_path}.encode_ms")

    if codec != "H265":
        return False, "", b_p50, c_p50

    b_disp = _extract_dispersion_range(
        b_sc, "encode_ms_p50", f"baseline.l2.{target_path}"
    )
    c_disp = _extract_dispersion_range(
        c_sc, "encode_ms_p50", f"current.l2.{target_path}"
    )

    b_tier = _hevc_tier(b_p50)
    c_tier = _hevc_tier(c_p50)
    diff = abs(c_p50 - b_p50)

    cond1 = (b_tier != c_tier) and (diff >= HEVC_TIER_SHIFT_DELTA_MS - EPS)
    cond2 = _spans_both_hevc_tiers(c_disp)
    cond3 = _spans_both_hevc_tiers(b_disp) and (diff >= HEVC_TIER_SHIFT_DELTA_MS - EPS)

    if not (cond1 or cond2 or cond3):
        return False, "", b_p50, c_p50

    reasons: list[str] = [f"base {b_tier} ({b_p50:.2f}ms) -> cur {c_tier} ({c_p50:.2f}ms)"]
    if cond2 and c_disp is not None:
        reasons.append(
            f"current trials span Mode A/B [{c_disp[0]:.2f}..{c_disp[1]:.2f}ms]"
        )
    if cond3 and b_disp is not None:
        reasons.append(
            f"baseline trials span Mode A/B [{b_disp[0]:.2f}..{b_disp[1]:.2f}ms] "
            f"with delta {diff:.2f}ms"
        )
    detail = f"HEVC_REALTIME_TIER_SHIFT: {', '.join(reasons)}, rerun required"
    return True, detail, b_p50, c_p50


def evaluate_l2(
    base_l2: dict[str, Any],
    cur_l2: dict[str, Any],
    strict: bool,
    l1_evaluated: bool,
    l1_p2_passed: bool,
) -> list[CheckRow]:
    plan = _validate_l2_prechecks(base_l2, cur_l2)
    rows: list[CheckRow] = []

    for pid, codec, scenario_ids in plan:
        b_scenarios = base_l2["profiles"][pid]["scenarios"]
        c_scenarios = cur_l2["profiles"][pid]["scenarios"]

        for sid in scenario_ids:
            target = f"{pid}/{sid}"
            b_sc = b_scenarios[sid]
            c_sc = c_scenarios[sid]

            tier_shifted, tier_note, b_enc_p50, c_enc_p50 = _detect_hevc_tier_shift(
                codec, b_sc, c_sc, target
            )

            # 1. roi_rgb_edge_ssim (lower is worse, drop > 0.005 -> FAIL; tier-shift aware on H265)
            b_ssim = _require_num(b_sc, "roi_rgb_edge_ssim", f"baseline.l2.{target}")
            c_ssim = _require_num(c_sc, "roi_rgb_edge_ssim", f"current.l2.{target}")
            if tier_shifted:
                rows.append(
                    CheckRow(
                        layer="L2",
                        gate="Gate 3 (Anti-Blur)",
                        target=target,
                        metric="roi_rgb_edge_ssim",
                        baseline=_fmt_num(b_ssim, 4),
                        current=_fmt_num(c_ssim, 4),
                        delta=_fmt_abs_delta(b_ssim, c_ssim, 4),
                        status="INCONCLUSIVE",
                        notes=tier_note,
                        flags=["HEVC_REALTIME_TIER_SHIFT"],
                    )
                )
            else:
                ssim_drop = b_ssim - c_ssim
                ok = ssim_drop <= (GATE3_SSIM_DROP_LIMIT + EPS)
                rows.append(
                    CheckRow(
                        layer="L2",
                        gate="Gate 3 (Anti-Blur)",
                        target=target,
                        metric="roi_rgb_edge_ssim",
                        baseline=_fmt_num(b_ssim, 4),
                        current=_fmt_num(c_ssim, 4),
                        delta=_fmt_abs_delta(b_ssim, c_ssim, 4),
                        status="PASS" if ok else "FAIL",
                        notes=""
                        if ok
                        else f"drop {ssim_drop:.4f} exceeds {GATE3_SSIM_DROP_LIMIT:.3f}",
                    )
                )

            # 2. y_psnr_db (lower is worse, drop > 0.5 dB -> FAIL; tier-shift aware on H265)
            b_y = _require_num(b_sc, "y_psnr_db", f"baseline.l2.{target}")
            c_y = _require_num(c_sc, "y_psnr_db", f"current.l2.{target}")
            if tier_shifted:
                rows.append(
                    CheckRow(
                        layer="L2",
                        gate="Gate 3 (Anti-Blur)",
                        target=target,
                        metric="y_psnr_db",
                        baseline=_fmt_num(b_y, 3, " dB"),
                        current=_fmt_num(c_y, 3, " dB"),
                        delta=_fmt_abs_delta(b_y, c_y, 3, " dB"),
                        status="INCONCLUSIVE",
                        notes=tier_note,
                        flags=["HEVC_REALTIME_TIER_SHIFT"],
                    )
                )
            else:
                y_drop = b_y - c_y
                ok = y_drop <= (GATE3_PSNR_DROP_LIMIT + EPS)
                rows.append(
                    CheckRow(
                        layer="L2",
                        gate="Gate 3 (Anti-Blur)",
                        target=target,
                        metric="y_psnr_db",
                        baseline=_fmt_num(b_y, 3, " dB"),
                        current=_fmt_num(c_y, 3, " dB"),
                        delta=_fmt_abs_delta(b_y, c_y, 3, " dB"),
                        status="PASS" if ok else "FAIL",
                        notes=""
                        if ok
                        else f"drop {y_drop:.3f} dB exceeds {GATE3_PSNR_DROP_LIMIT:.1f} dB",
                    )
                )

            # 3 & 4. roi_cb_psnr_db and roi_cr_psnr_db (ALWAYS strict hard gate!)
            for chroma_key in ("roi_cb_psnr_db", "roi_cr_psnr_db"):
                b_c = _require_num(b_sc, chroma_key, f"baseline.l2.{target}")
                c_c = _require_num(c_sc, chroma_key, f"current.l2.{target}")
                c_drop = b_c - c_c
                ok = c_drop <= (GATE3_PSNR_DROP_LIMIT + EPS)
                rows.append(
                    CheckRow(
                        layer="L2",
                        gate="Gate 3 (Anti-Blur)",
                        target=target,
                        metric=chroma_key,
                        baseline=_fmt_num(b_c, 3, " dB"),
                        current=_fmt_num(c_c, 3, " dB"),
                        delta=_fmt_abs_delta(b_c, c_c, 3, " dB"),
                        status="PASS" if ok else "FAIL",
                        notes=""
                        if ok
                        else f"drop {c_drop:.3f} dB exceeds {GATE3_PSNR_DROP_LIMIT:.1f} dB",
                    )
                )

            # 5. burst_100ms_ratio (higher is worse, > +20% -> FAIL unless waived by L1 P2; tier-shift aware on H265)
            b_burst = _require_num(b_sc, "burst_100ms_ratio", f"baseline.l2.{target}")
            c_burst = _require_num(c_sc, "burst_100ms_ratio", f"current.l2.{target}")
            if tier_shifted:
                rows.append(
                    CheckRow(
                        layer="L2",
                        gate="Gate 3 (Anti-Blur)",
                        target=target,
                        metric="burst_100ms_ratio",
                        baseline=_fmt_num(b_burst, 3, "x"),
                        current=_fmt_num(c_burst, 3, "x"),
                        delta=_fmt_rel_delta(b_burst, c_burst),
                        status="INCONCLUSIVE",
                        notes=tier_note,
                        flags=["HEVC_REALTIME_TIER_SHIFT"],
                    )
                )
            else:
                if b_burst < 0.0:
                    ok = False
                    flags: list[str] = []
                    notes_str = "invalid negative baseline burst_100ms_ratio"
                elif b_burst == 0.0:
                    ok = c_burst <= EPS
                    flags = []
                    notes_str = (
                        "" if ok else f"baseline is 0.0 while current is {c_burst:.3f}"
                    )
                else:
                    within_burst = ((c_burst - b_burst) / b_burst) <= (
                        GATE3_BURST_REL_LIMIT + EPS
                    )
                    if within_burst:
                        ok = True
                        flags = []
                        notes_str = ""
                    elif (not strict) and l1_evaluated and l1_p2_passed:
                        ok = True
                        flags = ["BURST_WAIVED_BY_L1_P2"]
                        notes_str = "BURST_WAIVED_BY_L1_P2 (L1 P2_ScrollBurst passed all gates cleanly)"
                    else:
                        ok = False
                        flags = []
                        notes_str = (
                            f"exceeds +{GATE3_BURST_REL_LIMIT * 100:.0f}% limit"
                            + (
                                " (waiver disabled in --strict mode)"
                                if strict and l1_evaluated and l1_p2_passed
                                else " (requires clean L1 P2_ScrollBurst pass without DEBT/CHAOTIC_BASELINE_NOISE to waive)"
                            )
                        )
                rows.append(
                    CheckRow(
                        layer="L2",
                        gate="Gate 3 (Anti-Blur)",
                        target=target,
                        metric="burst_100ms_ratio",
                        baseline=_fmt_num(b_burst, 3, "x"),
                        current=_fmt_num(c_burst, 3, "x"),
                        delta=_fmt_rel_delta(b_burst, c_burst),
                        status="PASS" if ok else "FAIL",
                        notes=notes_str,
                        flags=flags,
                    )
                )

            # Informational encode_ms.p50 row (makes AppleAVE tier transparent)
            tier_info = (
                f"{_hevc_tier(b_enc_p50)} -> {_hevc_tier(c_enc_p50)}"
                if codec == "H265"
                else "H264"
            )
            rows.append(
                CheckRow(
                    layer="L2",
                    gate="Info",
                    target=target,
                    metric="encode_ms.p50",
                    baseline=_fmt_num(b_enc_p50, 3, " ms"),
                    current=_fmt_num(c_enc_p50, 3, " ms"),
                    delta=_fmt_rel_delta(b_enc_p50, c_enc_p50),
                    status="INFO",
                    notes=tier_info,
                )
            )

    return rows


def evaluate_l3(
    base_l3: dict[str, Any],
    cur_l3: dict[str, Any],
) -> list[CheckRow]:
    samples_cur = _require_int(cur_l3, "samples_collected", "current.l3")
    if samples_cur <= 0:
        raise ValueError(
            f"anti-bypass: current.l3 requires samples_collected > 0 (got {samples_cur})"
        )

    b_fluid = _require_dict(base_l3, "fluidity", "baseline.l3")
    c_fluid = _require_dict(cur_l3, "fluidity", "current.l3")
    cur_frames = _require_int(c_fluid, "total_render_frames", "current.l3.fluidity")
    if cur_frames <= 0:
        raise ValueError(
            f"anti-bypass: current.l3.fluidity requires total_render_frames > 0 "
            f"(got {cur_frames})"
        )

    b_stages = _require_dict(base_l3, "stages_ms", "baseline.l3")
    c_stages = _require_dict(cur_l3, "stages_ms", "current.l3")

    rows: list[CheckRow] = []

    # Gate 1: fluidity.max_freeze_ms (higher is worse, > +10% -> FAIL)
    b_freeze = _require_num(b_fluid, "max_freeze_ms", "baseline.l3.fluidity")
    c_freeze = _require_num(c_fluid, "max_freeze_ms", "current.l3.fluidity")
    ok_freeze, _, freeze_notes = _eval_higher_is_worse_rel(
        b_freeze, c_freeze, GATE1_REL_LIMIT, None, strict=True
    )
    rows.append(
        CheckRow(
            layer="L3",
            gate="Gate 1 (Anti-Stutter)",
            target="RealDevice60s",
            metric="fluidity.max_freeze_ms",
            baseline=_fmt_num(b_freeze, 2, " ms"),
            current=_fmt_num(c_freeze, 2, " ms"),
            delta=_fmt_rel_delta(b_freeze, c_freeze),
            status="PASS" if ok_freeze else "FAIL",
            notes="; ".join(freeze_notes),
        )
    )

    # Gate 1: fluidity.fps_1pct_low (lower is worse, drop > 10% -> FAIL)
    b_fps = _require_num(b_fluid, "fps_1pct_low", "baseline.l3.fluidity")
    c_fps = _require_num(c_fluid, "fps_1pct_low", "current.l3.fluidity")
    if b_fps <= 0.0:
        ok_fps = False
        fps_note = "invalid baseline fps_1pct_low <= 0 (fail closed)"
    else:
        drop_ratio = (b_fps - c_fps) / b_fps
        ok_fps = drop_ratio <= (GATE1_REL_LIMIT + EPS)
        fps_note = "" if ok_fps else f"drop {drop_ratio * 100:.2f}% exceeds 10% limit"
    rows.append(
        CheckRow(
            layer="L3",
            gate="Gate 1 (Anti-Stutter)",
            target="RealDevice60s",
            metric="fluidity.fps_1pct_low",
            baseline=_fmt_num(b_fps, 2, " fps"),
            current=_fmt_num(c_fps, 2, " fps"),
            delta=_fmt_rel_delta(b_fps, c_fps),
            status="PASS" if ok_fps else "FAIL",
            notes=fps_note,
        )
    )

    # Gate 1: stages_ms.render_interval_ms.p95 (when non-null in baseline)
    b_ri = b_stages.get("render_interval_ms")
    c_ri = c_stages.get("render_interval_ms")
    if b_ri is not None:
        if not isinstance(b_ri, dict):
            raise ValueError("baseline.l3.stages_ms.render_interval_ms must be object or null")
        b_ri_p95 = _require_num(
            b_ri, "p95", "baseline.l3.stages_ms.render_interval_ms"
        )
        if not isinstance(c_ri, dict) or not _is_num(c_ri.get("p95")):
            rows.append(
                CheckRow(
                    layer="L3",
                    gate="Gate 1 (Anti-Stutter)",
                    target="RealDevice60s",
                    metric="stages_ms.render_interval_ms.p95",
                    baseline=_fmt_num(b_ri_p95, 2, " ms"),
                    current="null",
                    delta="N/A",
                    status="FAIL",
                    notes="current missing render_interval_ms.p95 present in baseline",
                )
            )
        else:
            c_ri_p95 = float(c_ri["p95"])
            ok_ri, _, ri_notes = _eval_higher_is_worse_rel(
                b_ri_p95, c_ri_p95, GATE1_REL_LIMIT, None, strict=True
            )
            rows.append(
                CheckRow(
                    layer="L3",
                    gate="Gate 1 (Anti-Stutter)",
                    target="RealDevice60s",
                    metric="stages_ms.render_interval_ms.p95",
                    baseline=_fmt_num(b_ri_p95, 2, " ms"),
                    current=_fmt_num(c_ri_p95, 2, " ms"),
                    delta=_fmt_rel_delta(b_ri_p95, c_ri_p95),
                    status="PASS" if ok_ri else "FAIL",
                    notes="; ".join(ri_notes),
                )
            )

    # Informational 6-stage P50/P95 breakdown
    for stage_key in L3_STAGE_KEYS:
        bs = b_stages.get(stage_key)
        cs = c_stages.get(stage_key)
        if bs is not None and not isinstance(bs, dict):
            raise ValueError(f"baseline.l3.stages_ms.{stage_key} must be object or null")
        if cs is not None and not isinstance(cs, dict):
            raise ValueError(f"current.l3.stages_ms.{stage_key} must be object or null")
        for stat in ("p50", "p95"):
            if stage_key == "render_interval_ms" and stat == "p95" and b_ri is not None:
                continue  # Already shown as gated row above
            bv = bs.get(stat) if isinstance(bs, dict) else None
            cv = cs.get(stat) if isinstance(cs, dict) else None
            b_str = _fmt_num(float(bv), 2, " ms") if _is_num(bv) else "-"
            c_str = _fmt_num(float(cv), 2, " ms") if _is_num(cv) else "-"
            d_str = (
                _fmt_rel_delta(float(bv), float(cv))
                if (_is_num(bv) and _is_num(cv))
                else "-"
            )
            rows.append(
                CheckRow(
                    layer="L3",
                    gate="Info",
                    target="RealDevice60s",
                    metric=f"stages_ms.{stage_key}.{stat}",
                    baseline=b_str,
                    current=c_str,
                    delta=d_str,
                    status="INFO",
                    notes="6-stage telemetry",
                )
            )

    return rows


def compare_reports(
    baseline_raw: Any,
    current_raw: Any,
    layers_arg: str = "auto",
    strict: bool = False,
) -> GateSummary:
    errors: list[str] = []
    rows: list[CheckRow] = []
    evaluated_layers: list[str] = []
    base_meta: dict[str, Any] | None = None
    cur_meta: dict[str, Any] | None = None

    try:
        _assert_finite_tree(baseline_raw, "baseline")
        _assert_finite_tree(current_raw, "current")
        baseline = normalize_report(baseline_raw, "baseline")
        current = normalize_report(current_raw, "current")
        base_meta = baseline.get("meta")
        cur_meta = current.get("meta")
        evaluated_layers = resolve_layers(layers_arg, baseline, current)

        l1_p2_passed = False
        l1_evaluated = "l1" in evaluated_layers

        if l1_evaluated:
            l1_rows, l1_p2_passed = evaluate_l1(
                baseline["l1"], current["l1"], strict=strict
            )
            rows.extend(l1_rows)

        if "l2" in evaluated_layers:
            l2_rows = evaluate_l2(
                baseline["l2"],
                current["l2"],
                strict=strict,
                l1_evaluated=l1_evaluated,
                l1_p2_passed=l1_p2_passed,
            )
            rows.extend(l2_rows)

        if "l3" in evaluated_layers:
            l3_rows = evaluate_l3(baseline["l3"], current["l3"])
            rows.extend(l3_rows)
    except ValueError as exc:
        errors.append(str(exc))

    pass_cnt = sum(1 for r in rows if r.status == "PASS")
    fail_cnt = sum(1 for r in rows if r.status == "FAIL")
    inc_cnt = sum(1 for r in rows if r.status == "INCONCLUSIVE")
    debt_cnt = sum(1 for r in rows if "DEBT_BASELINE_EXCEEDS_TARGET" in r.flags)
    chaotic_cnt = sum(1 for r in rows if "CHAOTIC_BASELINE_NOISE" in r.flags)

    if errors or fail_cnt > 0:
        verdict = "GATE FAILURE"
        exit_code = 1
    elif inc_cnt > 0:
        verdict = "INCONCLUSIVE (HEVC_REALTIME_TIER_SHIFT)"
        exit_code = 2
    else:
        verdict = "ALL GATES PASS"
        exit_code = 0

    return GateSummary(
        verdict=verdict,
        exit_code=exit_code,
        strict=strict,
        evaluated_layers=evaluated_layers,
        baseline_meta=base_meta,
        current_meta=cur_meta,
        counts={
            "pass": pass_cnt,
            "fail": fail_cnt,
            "inconclusive": inc_cnt,
            "debt": debt_cnt,
            "chaotic_noise": chaotic_cnt,
        },
        errors=errors,
        rows=rows,
    )


def _format_meta_line(label: str, meta: dict[str, Any] | None) -> str:
    if not meta:
        return f"- **{label}**: (standalone report, no bundle meta)"
    parts = [
        f"app={meta.get('app_version', '-')}",
        f"commit={meta.get('git_commit_short', '-')}",
        f"chip={meta.get('chip_model', '-')}",
        f"macOS={meta.get('macos_version', '-')}",
    ]
    return f"- **{label}**: " + " | ".join(parts)


def render_markdown(summary: GateSummary) -> str:
    lines: list[str] = []
    lines.append(f"# VibeRemote Anti-Regression Gate Report: **{summary.verdict}**")
    lines.append("")
    lines.append(
        f"- **Evaluated Layers**: `{','.join(summary.evaluated_layers) or 'none'}`"
        f" | **Strict Mode**: `{'on' if summary.strict else 'off'}`"
        f" | **Exit Code**: `{summary.exit_code}`"
    )
    lines.append(_format_meta_line("Baseline", summary.baseline_meta))
    lines.append(_format_meta_line("Current", summary.current_meta))
    c = summary.counts
    lines.append(
        f"- **Summary Counts**: PASS=`{c['pass']}` | FAIL=`{c['fail']}`"
        f" | INCONCLUSIVE=`{c['inconclusive']}` | DEBT=`{c['debt']}`"
        f" | CHAOTIC_NOISE=`{c['chaotic_noise']}`"
    )
    lines.append("")

    if summary.errors:
        lines.append("## Pre-Check / Schema Errors")
        for err in summary.errors:
            lines.append(f"- **FAIL**: {err}")
        lines.append("")

    for layer_name in ("L1", "L2", "L3"):
        layer_rows = [r for r in summary.rows if r.layer == layer_name]
        if not layer_rows:
            continue
        lines.append(f"## {layer_name} Benchmark Diff")
        lines.append("")
        lines.append(
            "| Gate | Target | Metric | Baseline | Current | Delta | Status / Notes |"
        )
        lines.append("|---|---|---|---:|---:|---:|---|")
        for r in layer_rows:
            status_cell = f"**{r.status}**" if r.status in ("FAIL", "INCONCLUSIVE") else r.status
            if r.notes:
                status_cell = f"{status_cell} ({r.notes})"
            lines.append(
                f"| {r.gate} | `{r.target}` | `{r.metric}` | {r.baseline} | {r.current} | {r.delta} | {status_cell} |"
            )
        lines.append("")

    special_notes = [
        r
        for r in summary.rows
        if any(
            f in r.flags
            for f in (
                "DEBT_BASELINE_EXCEEDS_TARGET",
                "CHAOTIC_BASELINE_NOISE",
                "HEVC_REALTIME_TIER_SHIFT",
                "BURST_WAIVED_BY_L1_P2",
            )
        )
    ]
    if special_notes:
        lines.append("## Annotations & Governance Notes")
        for r in special_notes:
            lines.append(
                f"- `{r.layer} {r.target} {r.metric}` [{r.status}]: {r.notes}"
            )
        lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def audit_sanitization(
    raw_text: str,
    extra_forbidden_literals: tuple[str, ...] = (),
) -> list[str]:
    """Audit JSON text for zero leaked IPs, home paths, usernames, hostnames, emails, or secrets."""
    violations: list[str] = []

    try:
        parsed = json.loads(raw_text, parse_constant=_reject_non_finite)
        _assert_finite_tree(parsed)
    except (json.JSONDecodeError, ValueError) as exc:
        violations.append(f"invalid JSON or non-finite value: {exc}")
        parsed = None

    for m in _IPV4_RE.finditer(raw_text):
        violations.append(f"IPv4 literal detected: {m.group(0)}")
    for m in _HOME_PATH_RE.finditer(raw_text):
        violations.append(f"local home path detected: {m.group(0)}")
    for m in _EMAIL_RE.finditer(raw_text):
        violations.append("email literal detected")
    for m in _URL_SCHEME_RE.finditer(raw_text):
        violations.append(f"URL scheme detected: {m.group(0)}")
    for m in _SECRET_PATTERN_RE.finditer(raw_text):
        violations.append("secret/key pattern detected")

    # Check local username and hostname dynamically without echoing them back
    dynamic_tokens: list[tuple[str, str]] = []
    for candidate_label, candidate in (
        ("local username", os.environ.get("USER", "")),
        ("local username", _safe_getuser()),
        ("local hostname", _safe_gethostname()),
        ("local hostname short", _safe_gethostname().split(".")[0]),
    ):
        tok = candidate.strip()
        if len(tok) >= 4 and tok.lower() not in ("localhost", "root", "user", "macos"):
            dynamic_tokens.append((candidate_label, tok))
    for tok in extra_forbidden_literals:
        if tok and len(tok.strip()) >= 3:
            dynamic_tokens.append(("forbidden literal", tok.strip()))

    seen_token_labels: set[tuple[str, str]] = set()
    for label, tok in dynamic_tokens:
        key = (label, tok.lower())
        if key in seen_token_labels:
            continue
        seen_token_labels.add(key)
        pattern = re.compile(rf"(?<![A-Za-z0-9]){re.escape(tok)}(?![A-Za-z0-9])", re.IGNORECASE)
        if pattern.search(raw_text):
            violations.append(f"{label} detected in output")

    if parsed is not None:
        _check_forbidden_keys(parsed, "$", violations)

    return violations


def _safe_getuser() -> str:
    try:
        return getpass.getuser()
    except Exception:
        return ""


def _safe_gethostname() -> str:
    try:
        return socket.gethostname()
    except Exception:
        return ""


def _check_forbidden_keys(obj: Any, path: str, violations: list[str]) -> None:
    if isinstance(obj, dict):
        for k, v in obj.items():
            if isinstance(k, str) and k.lower() in _FORBIDDEN_KEYS:
                violations.append(f"forbidden sensitive JSON key at {path}.{k}")
            _check_forbidden_keys(v, f"{path}.{k}", violations)
    elif isinstance(obj, list):
        for idx, item in enumerate(obj):
            _check_forbidden_keys(item, f"{path}[{idx}]", violations)


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="VibeRemote Anti-Regression Benchmark Gate Comparator"
    )
    parser.add_argument("--baseline", type=Path, help="Path to locked baseline JSON")
    parser.add_argument("--current", type=Path, help="Path to current benchmark JSON")
    parser.add_argument(
        "--layers",
        default="auto",
        help="Comma-separated layers to evaluate: auto (default), all, l1, l2, l3",
    )
    parser.add_argument(
        "--strict",
        action="store_true",
        help=(
            "Disable CHAOTIC_BASELINE_NOISE dispersion ceiling, treat "
            "DEBT_BASELINE_EXCEEDS_TARGET as hard FAIL, and disable BURST_WAIVED_BY_L1_P2"
        ),
    )
    parser.add_argument(
        "--json-out",
        type=Path,
        help="Optional path to write machine-readable gate verdict JSON",
    )
    parser.add_argument(
        "--audit-sanitization",
        type=Path,
        help="Standalone mode: audit a JSON file for zero leaked IPs/paths/secrets and exit",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    if args.audit_sanitization is not None:
        try:
            raw_text = args.audit_sanitization.read_text(encoding="utf-8")
        except OSError as exc:
            print(f"[FAIL] Sanitization audit could not read file: {exc}", file=sys.stderr)
            return 1
        violations = audit_sanitization(raw_text)
        if violations:
            print(
                f"[FAIL] Sanitization audit failed for {args.audit_sanitization}:",
                file=sys.stderr,
            )
            for v in violations:
                print(f"  - {v}", file=sys.stderr)
            return 1
        print(f"[OK]   Sanitization audit clean: {args.audit_sanitization}")
        return 0

    if args.baseline is None or args.current is None:
        parser.error("--baseline and --current are required unless --audit-sanitization is used")

    try:
        baseline_raw = load_json_strict(args.baseline)
        current_raw = load_json_strict(args.current)
        summary = compare_reports(
            baseline_raw,
            current_raw,
            layers_arg=args.layers,
            strict=args.strict,
        )
    except ValueError as exc:
        summary = GateSummary(
            verdict="GATE FAILURE",
            exit_code=1,
            strict=args.strict,
            evaluated_layers=[],
            baseline_meta=None,
            current_meta=None,
            counts={
                "pass": 0,
                "fail": 0,
                "inconclusive": 0,
                "debt": 0,
                "chaotic_noise": 0,
            },
            errors=[str(exc)],
            rows=[],
        )

    sys.stdout.write(render_markdown(summary))

    if args.json_out is not None:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        payload = asdict(summary)
        args.json_out.write_text(
            json.dumps(payload, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    return summary.exit_code


if __name__ == "__main__":
    raise SystemExit(main())
