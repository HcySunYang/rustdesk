#!/usr/bin/env python3
"""Unit tests for scripts/check-anti-regression.py (Phase 1K · E0a · B4)."""

from __future__ import annotations

import copy
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

SCRIPT_PATH = Path(__file__).resolve().parent / "check-anti-regression.py"


def _load_module():
    spec = importlib.util.spec_from_file_location("check_anti_regression", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = mod
    spec.loader.exec_module(mod)
    return mod


gate = _load_module()


def make_l1_profile(
    pid: str,
    *,
    base_rtt_ms: int,
    jitter_ms: int,
    bandwidth_mbps: float,
    queue_bytes: int,
    loss_model: str,
    loss_rate_pct: float,
    burst_len_min: int,
    burst_len_max: int,
    p99: float,
    max_freeze_ms: float,
    wire_to_video_ratio: float | None,
    vri1_p99_ms: float | None,
    p99_disp: tuple[float, float] | None = None,
    freeze_disp: tuple[float, float] | None = None,
    ratio_disp: tuple[float, float] | None = None,
    vri1_disp: tuple[float, float] | None = None,
    frames_sent: int = 360,
    frames_received: int = 360,
) -> dict[str, Any]:
    p99_lo, p99_hi = p99_disp if p99_disp is not None else (p99, p99)
    fr_lo, fr_hi = freeze_disp if freeze_disp is not None else (max_freeze_ms, max_freeze_ms)
    if ratio_disp is not None:
        r_disp_obj: dict[str, float] | None = {"min": ratio_disp[0], "max": ratio_disp[1]}
    elif wire_to_video_ratio is not None:
        r_disp_obj = {"min": wire_to_video_ratio, "max": wire_to_video_ratio}
    else:
        r_disp_obj = None
    if vri1_disp is not None:
        v_disp_obj: dict[str, float] | None = {"min": vri1_disp[0], "max": vri1_disp[1]}
    elif vri1_p99_ms is not None:
        v_disp_obj = {"min": vri1_p99_ms, "max": vri1_p99_ms}
    else:
        v_disp_obj = None

    return {
        "profile_id": pid,
        "trials": 3,
        "config": {
            "base_rtt_ms": base_rtt_ms,
            "jitter_ms": jitter_ms,
            "bandwidth_mbps": bandwidth_mbps,
            "queue_bytes": queue_bytes,
            "loss_model": loss_model,
            "loss_rate_pct": loss_rate_pct,
            "burst_len_min": burst_len_min,
            "burst_len_max": burst_len_max,
        },
        "frame_latency_ms": {
            "p50": round(p99 * 0.4, 3),
            "p95": round(p99 * 0.85, 3),
            "p99": p99,
            "max": round(p99 * 1.1, 3),
        },
        "hitch_gt50ms_pct": 0.0,
        "hitch_gt150ms_pct": 0.0,
        "max_freeze_ms": max_freeze_ms,
        "goodput_mbps": 8.0,
        "wire_to_video_ratio": wire_to_video_ratio,
        "vri1_p99_ms": vri1_p99_ms,
        "vri1_p50_ms": round(vri1_p99_ms * 0.7, 3) if vri1_p99_ms is not None else None,
        "vri1_sent": 175,
        "vri1_received": 175,
        "frames_sent": frames_sent,
        "frames_received": frames_received,
        "video_payload_bytes_sent": 5_000_000,
        "video_payload_bytes_received": 5_000_000,
        "wire_bytes_downlink": 5_500_000,
        "wire_bytes_uplink": 200_000,
        "wire_bytes_vri1": 30_000,
        "wire_bytes_total": 5_730_000,
        "dropped_random_or_ge_packets": 0,
        "dropped_queue_tail_packets": 0,
        "fec_recovered_total": 0,
        "fec_mode_final": "off",
        "trial_dispersion": {
            "frame_latency_p99_ms": {"min": p99_lo, "max": p99_hi},
            "max_freeze_ms": {"min": fr_lo, "max": fr_hi},
            "wire_to_video_ratio": r_disp_obj,
            "vri1_p99_ms": v_disp_obj,
            "frames_received_min": frames_received,
            "frames_received_max": frames_received,
        },
    }


def make_clean_l1() -> dict[str, Any]:
    return {
        "schema_version": 1,
        "layer": "l1_transport",
        "seed": 6220144089328292390,
        "trials": 3,
        "kcp_profile": "VibeP2p",
        "fec_enabled": True,
        "fast_input_enabled": True,
        "profiles": {
            "P0_LAN": make_l1_profile(
                "P0_LAN",
                base_rtt_ms=2,
                jitter_ms=0,
                bandwidth_mbps=100.0,
                queue_bytes=4 * 1024 * 1024,
                loss_model="none",
                loss_rate_pct=0.0,
                burst_len_min=0,
                burst_len_max=0,
                p99=18.5,
                max_freeze_ms=40.0,
                wire_to_video_ratio=1.11,
                vri1_p99_ms=16.0,
            ),
            "P1_CrossNetGood": make_l1_profile(
                "P1_CrossNetGood",
                base_rtt_ms=70,
                jitter_ms=10,
                bandwidth_mbps=20.0,
                queue_bytes=64 * 1024,
                loss_model="random",
                loss_rate_pct=0.5,
                burst_len_min=1,
                burst_len_max=1,
                p99=100.0,
                max_freeze_ms=120.0,
                wire_to_video_ratio=1.20,
                vri1_p99_ms=82.0,
            ),
            "P2_ScrollBurst": make_l1_profile(
                "P2_ScrollBurst",
                base_rtt_ms=110,
                jitter_ms=20,
                bandwidth_mbps=12.0,
                queue_bytes=48 * 1024,
                loss_model="gilbert_elliott",
                loss_rate_pct=2.0,
                burst_len_min=2,
                burst_len_max=4,
                p99=180.0,
                max_freeze_ms=200.0,
                wire_to_video_ratio=1.25,
                vri1_p99_ms=122.0,
            ),
            "P3_PoorCrossNet": make_l1_profile(
                "P3_PoorCrossNet",
                base_rtt_ms=150,
                jitter_ms=30,
                bandwidth_mbps=8.0,
                queue_bytes=48 * 1024,
                loss_model="random",
                loss_rate_pct=5.0,
                burst_len_min=1,
                burst_len_max=1,
                p99=300.0,
                max_freeze_ms=350.0,
                wire_to_video_ratio=1.30,
                vri1_p99_ms=160.0,
            ),
        },
    }


def make_l2_scenario(
    sid: str,
    *,
    y_psnr_db: float = 32.0,
    roi_rgb_edge_ssim: float = 0.8688,
    roi_cb_psnr_db: float = 28.0,
    roi_cr_psnr_db: float = 26.0,
    burst_100ms_ratio: float = 2.0,
    enc_p50: float = 5.35,
    enc_disp: tuple[float, float] | None = None,
    frames_decoded: int = 30,
) -> dict[str, Any]:
    elo, ehi = enc_disp if enc_disp is not None else (enc_p50, enc_p50)
    return {
        "scenario_id": sid,
        "trials": 3,
        "frames_total": 30,
        "frames_encoded": 30,
        "frames_decoded": frames_decoded,
        "frames_dropped_rc": 0,
        "keyframes_emitted": 1,
        "roi_pixels_avg": 120000,
        "roi_edge_blocks_avg": 4000,
        "achieved_encode_fps": 60.0,
        "y_psnr_db": y_psnr_db,
        "y_ssim": 0.96,
        "roi_rgb_edge_ssim": roi_rgb_edge_ssim,
        "roi_cb_psnr_db": roi_cb_psnr_db,
        "roi_cr_psnr_db": roi_cr_psnr_db,
        "frame_kb_p50": 10.0,
        "frame_kb_p95": 40.0,
        "frame_kb_max": 120.0,
        "avg_bitrate_mbps": 8.0,
        "burst_100ms_ratio": burst_100ms_ratio,
        "scene_cut_recovery_frames": 2 if sid == "S2_SceneCut" else None,
        "encode_ms": {"p50": enc_p50, "p95": enc_p50 + 1.0, "p99": enc_p50 + 1.5, "max": enc_p50 + 2.0},
        "decode_ms": {"p50": 1.2, "p95": 1.8, "p99": 2.1, "max": 2.5},
        "trial_dispersion": {
            "y_psnr_db": {"min": y_psnr_db, "max": y_psnr_db},
            "roi_rgb_edge_ssim": {"min": roi_rgb_edge_ssim, "max": roi_rgb_edge_ssim},
            "roi_cb_psnr_db": {"min": roi_cb_psnr_db, "max": roi_cb_psnr_db},
            "roi_cr_psnr_db": {"min": roi_cr_psnr_db, "max": roi_cr_psnr_db},
            "burst_100ms_ratio": {"min": burst_100ms_ratio, "max": burst_100ms_ratio},
            "encode_ms_p50": {"min": elo, "max": ehi},
            "decode_ms_p50": {"min": 1.2, "max": 1.2},
        },
    }


def make_clean_l2() -> dict[str, Any]:
    def make_prof(pid: str, codec: str, max_br: int, enc_p50: float) -> dict[str, Any]:
        return {
            "profile_id": pid,
            "config": {
                "codec": codec,
                "quality": 0.5,
                "max_bitrate_kbps": max_br,
                "target_bitrate_kbps": max_br,
                "fps": 60,
            },
            "scenarios": {
                "S0_StaticDarkIde": make_l2_scenario("S0_StaticDarkIde", enc_p50=enc_p50),
                "S1_ScrollIde": make_l2_scenario("S1_ScrollIde", enc_p50=enc_p50),
                "S2_SceneCut": make_l2_scenario("S2_SceneCut", enc_p50=enc_p50),
            },
        }

    return {
        "schema_version": 1,
        "layer": "l2_codec",
        "trials": 3,
        "resolution": {"width": 2560, "height": 1600},
        "fps": 60,
        "pixel_format": "420v",
        "color_matrix": "BT709_VideoRange",
        "profiles": {
            "H265_Balanced_12Mbps": make_prof("H265_Balanced_12Mbps", "H265", 12000, 5.35),
            "H265_Best_30Mbps": make_prof("H265_Best_30Mbps", "H265", 30000, 5.40),
            "H264_Balanced_12Mbps": make_prof("H264_Balanced_12Mbps", "H264", 12000, 4.10),
        },
    }


def make_clean_l3() -> dict[str, Any]:
    return {
        "schema_version": 1,
        "layer": "L3",
        "duration_sec": 60,
        "samples_collected": 60,
        "active_seconds": 58,
        "environment": {"platform": "macOS", "codec": "H265", "chroma": "4:2:0"},
        "link": {
            "transport": "P2P",
            "relay_mode": "direct",
            "avg_bitrate_mbps": 6.5,
            "static_avg_bitrate_mbps": 1.2,
            "motion_avg_bitrate_mbps": 10.4,
            "effective_loss_pct": 0.1,
            "raw_loss_pct": 0.3,
            "fec_enabled": True,
            "fec_mode": "adaptive",
            "fec_recovered_packets": 12,
            "fast_input_active": True,
        },
        "stages_ms": {
            "capture_wait_ms": {"p50": 2.0, "p95": 4.0},
            "encode_ms": {"p50": 5.2, "p95": 7.8},
            "tx_queue_ms": {"p50": 1.5, "p95": 3.5},
            "net_rtt_ms": {"p50": 35.0, "p95": 48.0},
            "decode_ms": {"p50": 1.4, "p95": 2.5},
            "render_interval_ms": {"p50": 16.6, "p95": 20.0},
        },
        "fluidity": {
            "total_render_frames": 3500,
            "fps_avg": 59.5,
            "fps_1pct_low": 50.0,
            "hitch_gt50ms": 1,
            "hitch_gt150ms": 0,
            "max_freeze_ms": 60.0,
            "dropped_frames": 0,
            "idr_frames": 4,
        },
        "ui_compositor": {"frame_build_p95_ms": 2.1, "frame_raster_p95_ms": 3.2},
    }


def make_bundle(
    l1: dict[str, Any] | None = None,
    l2: dict[str, Any] | None = None,
    l3: dict[str, Any] | None = None,
) -> dict[str, Any]:
    return {
        "schema_version": 1,
        "kind": "viberemote_anti_regression_benchmark",
        "meta": {
            "app_version": "1.5.28+96",
            "git_commit_short": "94088defd",
            "anchor_commit_short": "025302011",
            "generated_at_utc": "2026-12-14T09:00:00Z",
            "os": "macOS",
            "macos_version": "27.2.1",
            "arch": "arm64",
            "chip_model": "Apple M4 Pro",
            "build_profile": "release",
        },
        "l1": l1,
        "l2": l2,
        "l3": l3,
    }


class TestAntiRegressionGates(unittest.TestCase):
    def test_identical_bundle_passes_with_zero_exit(self) -> None:
        base = make_bundle(make_clean_l1(), make_clean_l2(), make_clean_l3())
        cur = copy.deepcopy(base)
        summary = gate.compare_reports(base, cur)
        self.assertEqual(summary.exit_code, 0)
        self.assertEqual(summary.verdict, "ALL GATES PASS")
        self.assertEqual(summary.evaluated_layers, ["l1", "l2", "l3"])
        self.assertEqual(summary.counts["fail"], 0)
        self.assertEqual(summary.counts["inconclusive"], 0)
        md = gate.render_markdown(summary)
        self.assertIn("ALL GATES PASS", md)
        self.assertIn("## L1 Benchmark Diff", md)
        self.assertIn("## L2 Benchmark Diff", md)
        self.assertIn("## L3 Benchmark Diff", md)

    def test_standalone_single_layer_reports_supported(self) -> None:
        base_l1 = make_clean_l1()
        cur_l1 = copy.deepcopy(base_l1)
        cur_l1["layer"] = "L1"
        summary = gate.compare_reports(base_l1, cur_l1)
        self.assertEqual(summary.exit_code, 0)
        self.assertEqual(summary.evaluated_layers, ["l1"])

        base_bundle = make_bundle(make_clean_l1(), make_clean_l2(), None)
        cur_l2 = make_clean_l2()
        cur_l2["layer"] = "L2"
        summary_l2 = gate.compare_reports(base_bundle, cur_l2, layers_arg="l2")
        self.assertEqual(summary_l2.exit_code, 0)
        self.assertEqual(summary_l2.evaluated_layers, ["l2"])

    def test_layers_auto_fails_if_current_missing_baseline_layer(self) -> None:
        base = make_bundle(make_clean_l1(), make_clean_l2(), None)
        cur = make_bundle(make_clean_l1(), None, None)
        summary = gate.compare_reports(base, cur, layers_arg="auto")
        self.assertEqual(summary.exit_code, 1)
        self.assertTrue(any("missing baseline layer" in e for e in summary.errors))

    def test_layers_explicit_fails_if_missing_in_either(self) -> None:
        base = make_bundle(make_clean_l1(), make_clean_l2(), None)
        cur = make_bundle(make_clean_l1(), make_clean_l2(), None)
        summary = gate.compare_reports(base, cur, layers_arg="all")
        self.assertEqual(summary.exit_code, 1)
        self.assertTrue(any("requested layer 'l3'" in e for e in summary.errors))

    # --- Gate 1: Anti-Stutter (L1 & L3) ---

    def test_gate1_l1_p1_p2_boundary_10pct_and_chaotic_noise(self) -> None:
        base = make_clean_l1()
        cur = copy.deepcopy(base)
        # Exactly +10% passes
        cur["profiles"]["P1_CrossNetGood"]["frame_latency_ms"]["p99"] = 110.0
        cur["profiles"]["P2_ScrollBurst"]["max_freeze_ms"] = 220.0
        s_ok = gate.compare_reports(base, cur)
        self.assertEqual(s_ok.exit_code, 0)

        # +10.1% fails on non-chaotic baseline
        cur["profiles"]["P1_CrossNetGood"]["frame_latency_ms"]["p99"] = 110.1
        s_fail = gate.compare_reports(base, cur)
        self.assertEqual(s_fail.exit_code, 1)

        # P0 and P3 are informational for Gate 1 (do not trigger Gate 1 fail)
        cur_p0 = copy.deepcopy(base)
        cur_p0["profiles"]["P0_LAN"]["frame_latency_ms"]["p99"] = 40.0
        cur_p0["profiles"]["P3_PoorCrossNet"]["max_freeze_ms"] = 900.0
        s_info = gate.compare_reports(base, cur_p0)
        self.assertEqual(s_info.exit_code, 0)

        # CHAOTIC_BASELINE_NOISE: span > 25% of base
        base_ch = make_clean_l1()
        base_ch["profiles"]["P1_CrossNetGood"]["frame_latency_ms"]["p99"] = 1000.0
        base_ch["profiles"]["P1_CrossNetGood"]["trial_dispersion"]["frame_latency_p99_ms"] = {
            "min": 700.0,
            "max": 1400.0,
        }
        cur_ch = copy.deepcopy(base_ch)
        # 1500 is > 1100 (1.10*base) but <= 1540 (1.10*disp.max) -> PASS in default, FAIL in strict
        cur_ch["profiles"]["P1_CrossNetGood"]["frame_latency_ms"]["p99"] = 1500.0
        s_ch_default = gate.compare_reports(base_ch, cur_ch, strict=False)
        self.assertEqual(s_ch_default.exit_code, 0)
        self.assertGreaterEqual(s_ch_default.counts["chaotic_noise"], 1)

        s_ch_strict = gate.compare_reports(base_ch, cur_ch, strict=True)
        self.assertEqual(s_ch_strict.exit_code, 1)

        # Exceeding 1.10 * disp.max (1540.0) MUST fail even in default mode
        cur_ch["profiles"]["P1_CrossNetGood"]["frame_latency_ms"]["p99"] = 1541.0
        s_ch_over = gate.compare_reports(base_ch, cur_ch, strict=False)
        self.assertEqual(s_ch_over.exit_code, 1)

    def test_gate1_l3_fluidity_and_render_interval(self) -> None:
        base = make_clean_l3()
        cur = copy.deepcopy(base)
        # Boundary: +10% max_freeze_ms, -10% fps_1pct_low, +10% render_interval p95 -> PASS
        cur["fluidity"]["max_freeze_ms"] = 66.0
        cur["fluidity"]["fps_1pct_low"] = 45.0
        cur["stages_ms"]["render_interval_ms"]["p95"] = 22.0
        self.assertEqual(gate.compare_reports(base, cur).exit_code, 0)

        # fps_1pct_low drop > 10% -> FAIL
        cur_fps = copy.deepcopy(base)
        cur_fps["fluidity"]["fps_1pct_low"] = 44.9
        self.assertEqual(gate.compare_reports(base, cur_fps).exit_code, 1)

        # max_freeze_ms increase > 10% -> FAIL
        cur_fr = copy.deepcopy(base)
        cur_fr["fluidity"]["max_freeze_ms"] = 66.1
        self.assertEqual(gate.compare_reports(base, cur_fr).exit_code, 1)

        # render_interval_ms.p95 null in current when non-null in baseline -> FAIL
        cur_null = copy.deepcopy(base)
        cur_null["stages_ms"]["render_interval_ms"] = None
        self.assertEqual(gate.compare_reports(base, cur_null).exit_code, 1)

    # --- Gate 2: Anti-Storm ---

    def test_gate2_anti_storm_relative_absolute_and_debt(self) -> None:
        base = make_clean_l1()
        # Base <= 1.35: cur=1.36 is within +15% of 1.30 (1.495) but violates absolute 1.35x -> HARD FAIL
        cur_abs = copy.deepcopy(base)
        cur_abs["profiles"]["P3_PoorCrossNet"]["wire_to_video_ratio"] = 1.36
        self.assertEqual(gate.compare_reports(base, cur_abs).exit_code, 1)

        # Base <= 1.35: cur=1.28 is <= 1.35 but +15.3% over 1.11 -> HARD FAIL
        cur_rel = copy.deepcopy(base)
        cur_rel["profiles"]["P0_LAN"]["wire_to_video_ratio"] = 1.28
        self.assertEqual(gate.compare_reports(base, cur_rel).exit_code, 1)

        # Null or <= 0 wire_to_video_ratio -> HARD FAIL
        cur_null = copy.deepcopy(base)
        cur_null["profiles"]["P1_CrossNetGood"]["wire_to_video_ratio"] = None
        self.assertEqual(gate.compare_reports(base, cur_null).exit_code, 1)

        # Historical debt (base > 1.35): PASS in default when within +15%, FAIL in --strict, FAIL if > +15%
        base_debt = make_clean_l1()
        base_debt["profiles"]["P2_ScrollBurst"]["wire_to_video_ratio"] = 5.0
        base_debt["profiles"]["P2_ScrollBurst"]["trial_dispersion"]["wire_to_video_ratio"] = {
            "min": 4.9,
            "max": 5.1,
        }
        cur_debt = copy.deepcopy(base_debt)
        cur_debt["profiles"]["P2_ScrollBurst"]["wire_to_video_ratio"] = 5.5  # +10% <= +15%
        s_debt = gate.compare_reports(base_debt, cur_debt, strict=False)
        self.assertEqual(s_debt.exit_code, 0)
        self.assertEqual(s_debt.counts["debt"], 1)

        s_debt_strict = gate.compare_reports(base_debt, cur_debt, strict=True)
        self.assertEqual(s_debt_strict.exit_code, 1)

        cur_debt["profiles"]["P2_ScrollBurst"]["wire_to_video_ratio"] = 5.8  # +16% > +15%
        self.assertEqual(gate.compare_reports(base_debt, cur_debt, strict=False).exit_code, 1)

    # --- Gate 3: Anti-Blur + HEVC_REALTIME_TIER_SHIFT + BURST_WAIVED_BY_L1_P2 ---

    def test_gate3_anti_blur_ieee754_boundary_and_failures(self) -> None:
        base = make_clean_l2()
        cur = copy.deepcopy(base)
        # 0.8688 - 0.8638 = 0.005000000000000004 in IEEE-754 -> MUST PASS via EPS
        cur["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["roi_rgb_edge_ssim"] = 0.8638
        cur["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["y_psnr_db"] = 31.5
        cur["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["roi_cb_psnr_db"] = 27.5
        cur["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["roi_cr_psnr_db"] = 25.5
        cur["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["burst_100ms_ratio"] = 2.4
        self.assertEqual(gate.compare_reports(base, cur).exit_code, 0)

        # Drop 0.0051 -> FAIL
        cur_ssim = copy.deepcopy(base)
        cur_ssim["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["roi_rgb_edge_ssim"] = 0.8637
        self.assertEqual(gate.compare_reports(base, cur_ssim).exit_code, 1)

        # Y-PSNR drop 0.51 dB -> FAIL
        cur_y = copy.deepcopy(base)
        cur_y["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S1_ScrollIde"]["y_psnr_db"] = 31.49
        self.assertEqual(gate.compare_reports(base, cur_y).exit_code, 1)

        # Cb/Cr PSNR drop 0.51 dB -> FAIL
        cur_cb = copy.deepcopy(base)
        cur_cb["profiles"]["H265_Best_30Mbps"]["scenarios"]["S2_SceneCut"]["roi_cb_psnr_db"] = 27.49
        self.assertEqual(gate.compare_reports(base, cur_cb).exit_code, 1)

    def test_gate3_burst_waiver_by_l1_p2(self) -> None:
        base_b = make_bundle(make_clean_l1(), make_clean_l2(), None)
        cur_b = copy.deepcopy(base_b)
        # Burst +30% (> +20%)
        cur_b["l2"]["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S1_ScrollIde"]["burst_100ms_ratio"] = 2.6

        # L2 alone without L1 -> FAIL
        self.assertEqual(gate.compare_reports(base_b, cur_b, layers_arg="l2").exit_code, 1)

        # L1 + L2 with P2 clean PASS -> PASS (BURST_WAIVED_BY_L1_P2)
        s_waived = gate.compare_reports(base_b, cur_b, layers_arg="l1,l2", strict=False)
        self.assertEqual(s_waived.exit_code, 0)
        self.assertTrue(
            any("BURST_WAIVED_BY_L1_P2" in r.flags for r in s_waived.rows)
        )

        # --strict disables waiver -> FAIL
        self.assertEqual(
            gate.compare_reports(base_b, cur_b, layers_arg="l1,l2", strict=True).exit_code,
            1,
        )

        # If L1 P2 fails any gate -> waiver NOT granted
        cur_p2_fail = copy.deepcopy(cur_b)
        cur_p2_fail["l1"]["profiles"]["P2_ScrollBurst"]["max_freeze_ms"] = 250.0
        s_p2_fail = gate.compare_reports(
            base_b, cur_p2_fail, layers_arg="l1,l2", strict=False
        )
        self.assertEqual(s_p2_fail.exit_code, 1)
        self.assertFalse(
            any("BURST_WAIVED_BY_L1_P2" in r.flags for r in s_p2_fail.rows)
        )

        # If L1 P2 carries historical DEBT_BASELINE_EXCEEDS_TARGET -> waiver MUST NOT be granted
        base_debt = copy.deepcopy(base_b)
        base_debt["l1"]["profiles"]["P2_ScrollBurst"]["wire_to_video_ratio"] = 7.641
        base_debt["l1"]["profiles"]["P2_ScrollBurst"]["trial_dispersion"][
            "wire_to_video_ratio"
        ] = {"min": 7.4, "max": 7.9}
        cur_debt = copy.deepcopy(base_debt)
        cur_debt["l2"]["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S1_ScrollIde"][
            "burst_100ms_ratio"
        ] = 2.6
        s_p2_debt = gate.compare_reports(
            base_debt, cur_debt, layers_arg="l1,l2", strict=False
        )
        self.assertEqual(s_p2_debt.exit_code, 1)
        self.assertFalse(
            any("BURST_WAIVED_BY_L1_P2" in r.flags for r in s_p2_debt.rows)
        )

        # If L1 P2 carries CHAOTIC_BASELINE_NOISE -> waiver MUST NOT be granted
        base_chaos = copy.deepcopy(base_b)
        base_chaos["l1"]["profiles"]["P2_ScrollBurst"]["max_freeze_ms"] = 6800.0
        base_chaos["l1"]["profiles"]["P2_ScrollBurst"]["trial_dispersion"][
            "max_freeze_ms"
        ] = {"min": 3100.0, "max": 9900.0}
        cur_chaos = copy.deepcopy(base_chaos)
        cur_chaos["l2"]["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S1_ScrollIde"][
            "burst_100ms_ratio"
        ] = 2.6
        s_p2_chaos = gate.compare_reports(
            base_chaos, cur_chaos, layers_arg="l1,l2", strict=False
        )
        self.assertEqual(s_p2_chaos.exit_code, 1)
        self.assertFalse(
            any("BURST_WAIVED_BY_L1_P2" in r.flags for r in s_p2_chaos.rows)
        )

    def test_gate3_hevc_realtime_tier_shift_exit2_and_chroma_still_strict(self) -> None:
        base = make_clean_l2()
        cur = copy.deepcopy(base)
        sc = cur["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]
        # Trigger 1: Mode A (5.35ms) -> Mode B (9.15ms), delta >= 2.0ms
        sc["encode_ms"]["p50"] = 9.15
        sc["trial_dispersion"]["encode_ms_p50"] = {"min": 9.10, "max": 9.20}
        sc["y_psnr_db"] = 36.0  # cross-tier jump must NOT be treated as clean PASS
        sc["roi_rgb_edge_ssim"] = 0.9000
        sc["burst_100ms_ratio"] = 3.0

        s_inc = gate.compare_reports(base, cur)
        self.assertEqual(s_inc.exit_code, 2)
        self.assertEqual(s_inc.verdict, "INCONCLUSIVE (HEVC_REALTIME_TIER_SHIFT)")
        self.assertEqual(s_inc.counts["inconclusive"], 3)

        # Chroma Cb/Cr MUST remain hard-gated even during H265 tier shift -> exit 1 wins!
        cur_bad_chroma = copy.deepcopy(cur)
        cur_bad_chroma["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["roi_cr_psnr_db"] = 25.0
        s_fail = gate.compare_reports(base, cur_bad_chroma)
        self.assertEqual(s_fail.exit_code, 1)
        self.assertEqual(s_fail.verdict, "GATE FAILURE")

        # Trigger 2: current trial_dispersion spans Mode A & B
        cur_mixed = copy.deepcopy(base)
        sc_m = cur_mixed["profiles"]["H265_Best_30Mbps"]["scenarios"]["S1_ScrollIde"]
        sc_m["trial_dispersion"]["encode_ms_p50"] = {"min": 5.30, "max": 9.15}
        self.assertEqual(gate.compare_reports(base, cur_mixed).exit_code, 2)

        # Trigger 3: baseline trial_dispersion spans Mode A & B AND cur shifted >= 2.0ms
        base_mixed = make_clean_l2()
        base_mixed["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S2_SceneCut"]["trial_dispersion"]["encode_ms_p50"] = {
            "min": 5.30,
            "max": 9.10,
        }
        cur_shifted = copy.deepcopy(base_mixed)
        cur_shifted["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S2_SceneCut"]["encode_ms"]["p50"] = 7.40
        cur_shifted["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S2_SceneCut"]["trial_dispersion"]["encode_ms_p50"] = {
            "min": 7.35,
            "max": 7.45,
        }
        self.assertEqual(gate.compare_reports(base_mixed, cur_shifted).exit_code, 2)

        # H264 NEVER triggers HEVC_REALTIME_TIER_SHIFT
        cur_h264 = copy.deepcopy(base)
        sc264 = cur_h264["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]
        sc264["encode_ms"]["p50"] = 9.50
        sc264["trial_dispersion"]["encode_ms_p50"] = {"min": 9.40, "max": 9.60}
        sc264["y_psnr_db"] = 30.0  # drops 2 dB -> must FAIL (exit 1), NOT exit 2!
        s_h264 = gate.compare_reports(base, cur_h264)
        self.assertEqual(s_h264.exit_code, 1)
        self.assertEqual(s_h264.counts["inconclusive"], 0)

        # Small H265 encode_ms shift (< 2.0ms across 7.0ms boundary) does NOT trigger tier shift
        base_edge = make_clean_l2()
        base_edge["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["encode_ms"]["p50"] = 6.5
        base_edge["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["trial_dispersion"]["encode_ms_p50"] = {
            "min": 6.4,
            "max": 6.6,
        }
        cur_edge = copy.deepcopy(base_edge)
        cur_edge["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["encode_ms"]["p50"] = 7.5
        cur_edge["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["trial_dispersion"]["encode_ms_p50"] = {
            "min": 7.4,
            "max": 7.6,
        }
        cur_edge["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["y_psnr_db"] = 30.0
        s_edge = gate.compare_reports(base_edge, cur_edge)
        self.assertEqual(s_edge.exit_code, 1)
        self.assertEqual(s_edge.counts["inconclusive"], 0)

    # --- Gate 4: Anti-Input-Lag ---

    def test_gate4_anti_input_lag_relative_absolute_and_debt(self) -> None:
        base = make_clean_l1()
        # P0 base_rtt=2 -> target=22ms. base=16, cur=18.4 (+15%, <=22) -> PASS
        cur = copy.deepcopy(base)
        cur["profiles"]["P0_LAN"]["vri1_p99_ms"] = 18.4
        self.assertEqual(gate.compare_reports(base, cur).exit_code, 0)

        # P1 base_rtt=70 -> target=90ms. base=82, cur=91 (+10.97% <= +15%, but > 90ms) -> FAIL
        cur_abs = copy.deepcopy(base)
        cur_abs["profiles"]["P1_CrossNetGood"]["vri1_p99_ms"] = 91.0
        self.assertEqual(gate.compare_reports(base, cur_abs).exit_code, 1)

        # Debt: base > RTT+20ms
        base_debt = make_clean_l1()
        base_debt["profiles"]["P2_ScrollBurst"]["vri1_p99_ms"] = 180.0
        base_debt["profiles"]["P2_ScrollBurst"]["trial_dispersion"]["vri1_p99_ms"] = {
            "min": 175.0,
            "max": 185.0,
        }
        cur_debt = copy.deepcopy(base_debt)
        cur_debt["profiles"]["P2_ScrollBurst"]["vri1_p99_ms"] = 200.0  # +11.1%
        self.assertEqual(gate.compare_reports(base_debt, cur_debt, strict=False).exit_code, 0)
        self.assertEqual(gate.compare_reports(base_debt, cur_debt, strict=True).exit_code, 1)

    # --- Anti-Bypass & Edge Cases ---

    def test_anti_bypass_missing_profile_or_scenario_or_config_tamper(self) -> None:
        # Missing L1 profile
        base_l1 = make_clean_l1()
        cur_l1 = copy.deepcopy(base_l1)
        del cur_l1["profiles"]["P3_PoorCrossNet"]
        self.assertEqual(gate.compare_reports(base_l1, cur_l1).exit_code, 1)

        # Tampered L1 impairment config (loosening loss rate)
        cur_l1_cfg = copy.deepcopy(base_l1)
        cur_l1_cfg["profiles"]["P2_ScrollBurst"]["config"]["loss_rate_pct"] = 0.0
        self.assertEqual(gate.compare_reports(base_l1, cur_l1_cfg).exit_code, 1)

        # Zero frames_received in L1 current
        cur_l1_zero = copy.deepcopy(base_l1)
        cur_l1_zero["profiles"]["P0_LAN"]["frames_received"] = 0
        self.assertEqual(gate.compare_reports(base_l1, cur_l1_zero).exit_code, 1)

        # Missing L2 scenario
        base_l2 = make_clean_l2()
        cur_l2 = copy.deepcopy(base_l2)
        del cur_l2["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S2_SceneCut"]
        self.assertEqual(gate.compare_reports(base_l2, cur_l2).exit_code, 1)

        # Tampered L2 resolution / max_bitrate_kbps
        cur_l2_res = copy.deepcopy(base_l2)
        cur_l2_res["resolution"]["width"] = 1280
        self.assertEqual(gate.compare_reports(base_l2, cur_l2_res).exit_code, 1)

        cur_l2_br = copy.deepcopy(base_l2)
        cur_l2_br["profiles"]["H265_Balanced_12Mbps"]["config"]["max_bitrate_kbps"] = 24000
        self.assertEqual(gate.compare_reports(base_l2, cur_l2_br).exit_code, 1)

        # Allowed L2 pixel_format / color_matrix upgrade (E1 420v -> 420f / 10-bit)
        cur_l2_e1 = copy.deepcopy(base_l2)
        cur_l2_e1["pixel_format"] = "420f"
        cur_l2_e1["color_matrix"] = "BT709_FullRange"
        self.assertEqual(gate.compare_reports(base_l2, cur_l2_e1).exit_code, 0)

        # Zero frames_decoded in L2
        cur_l2_zero = copy.deepcopy(base_l2)
        cur_l2_zero["profiles"]["H264_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["frames_decoded"] = 0
        self.assertEqual(gate.compare_reports(base_l2, cur_l2_zero).exit_code, 1)

        # Zero samples_collected / total_render_frames in L3
        base_l3 = make_clean_l3()
        cur_l3_zero = copy.deepcopy(base_l3)
        cur_l3_zero["samples_collected"] = 0
        self.assertEqual(gate.compare_reports(base_l3, cur_l3_zero).exit_code, 1)

    def test_nan_inf_bool_and_zero_division_safety(self) -> None:
        # NaN rejected
        base = make_clean_l1()
        cur_nan = copy.deepcopy(base)
        cur_nan["profiles"]["P1_CrossNetGood"]["max_freeze_ms"] = float("nan")
        self.assertEqual(gate.compare_reports(base, cur_nan).exit_code, 1)

        # Bool masquerading as int/float rejected
        cur_bool = copy.deepcopy(base)
        cur_bool["profiles"]["P1_CrossNetGood"]["max_freeze_ms"] = True
        self.assertEqual(gate.compare_reports(base, cur_bool).exit_code, 1)

        # Zero division safety: base == 0 higher-is-worse
        base_z = make_clean_l1()
        base_z["profiles"]["P1_CrossNetGood"]["max_freeze_ms"] = 0.0
        base_z["profiles"]["P1_CrossNetGood"]["trial_dispersion"]["max_freeze_ms"] = {"min": 0.0, "max": 0.0}
        cur_z_ok = copy.deepcopy(base_z)
        self.assertEqual(gate.compare_reports(base_z, cur_z_ok).exit_code, 0)
        cur_z_bad = copy.deepcopy(base_z)
        cur_z_bad["profiles"]["P1_CrossNetGood"]["max_freeze_ms"] = 1.0
        self.assertEqual(gate.compare_reports(base_z, cur_z_bad).exit_code, 1)

        # Zero division safety: base <= 0 lower-is-worse (L3 fps_1pct_low) -> fail closed
        base_l3_z = make_clean_l3()
        base_l3_z["fluidity"]["fps_1pct_low"] = 0.0
        self.assertEqual(gate.compare_reports(base_l3_z, copy.deepcopy(base_l3_z)).exit_code, 1)

    def test_sanitization_audit_catches_leaks_and_passes_clean_bundle(self) -> None:
        clean_json = json.dumps(make_bundle(make_clean_l1(), make_clean_l2(), None), indent=2)
        self.assertEqual(gate.audit_sanitization(clean_json), [])

        dirty_cases = [
            '{"schema_version": 1, "note": "connected to 203.0.113.42"}',
            '{"schema_version": 1, "note": "/Users/alice/project"}',
            '{"schema_version": 1, "note": "user@example.com"}',
            '{"schema_version": 1, "note": "https://vr.example.com"}',
            '{"schema_version": 1, "peer_id": "123456789"}',
            '{"schema_version": 1, "note": "-----BEGIN PRIVATE KEY-----"}',
        ]
        for payload in dirty_cases:
            violations = gate.audit_sanitization(payload)
            self.assertTrue(len(violations) > 0, f"Expected violation for {payload}")

    def test_cli_end_to_end_and_json_out(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            base_file = td_path / "base.json"
            cur_file = td_path / "cur.json"
            out_file = td_path / "verdict.json"

            bundle = make_bundle(make_clean_l1(), make_clean_l2(), None)
            base_file.write_text(json.dumps(bundle), encoding="utf-8")
            cur_file.write_text(json.dumps(bundle), encoding="utf-8")

            proc = subprocess.run(
                [
                    sys.executable,
                    str(SCRIPT_PATH),
                    "--baseline",
                    str(base_file),
                    "--current",
                    str(cur_file),
                    "--json-out",
                    str(out_file),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertIn("ALL GATES PASS", proc.stdout)
            verdict = json.loads(out_file.read_text(encoding="utf-8"))
            self.assertEqual(verdict["exit_code"], 0)
            self.assertEqual(verdict["evaluated_layers"], ["l1", "l2"])

            audit_proc = subprocess.run(
                [sys.executable, str(SCRIPT_PATH), "--audit-sanitization", str(base_file)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(audit_proc.returncode, 0, audit_proc.stderr)

            # CLI exit code 2 for HEVC_REALTIME_TIER_SHIFT
            shifted = copy.deepcopy(bundle)
            shifted["l2"]["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["encode_ms"]["p50"] = 9.2
            shifted["l2"]["profiles"]["H265_Balanced_12Mbps"]["scenarios"]["S0_StaticDarkIde"]["trial_dispersion"]["encode_ms_p50"] = {
                "min": 9.1,
                "max": 9.3,
            }
            shifted_file = td_path / "shifted.json"
            shifted_file.write_text(json.dumps(shifted), encoding="utf-8")
            proc_inc = subprocess.run(
                [sys.executable, str(SCRIPT_PATH), "--baseline", str(base_file), "--current", str(shifted_file)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_inc.returncode, 2, proc_inc.stderr)
            self.assertIn("INCONCLUSIVE (HEVC_REALTIME_TIER_SHIFT)", proc_inc.stdout)

            # CLI rejects literal NaN on disk (exit 1)
            nan_file = td_path / "nan.json"
            nan_file.write_text('{"schema_version": 1, "layer": "L1", "seed": NaN}', encoding="utf-8")
            proc_nan = subprocess.run(
                [sys.executable, str(SCRIPT_PATH), "--baseline", str(base_file), "--current", str(nan_file)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_nan.returncode, 1)
            self.assertIn("Non-finite", proc_nan.stdout)

    def test_gate2_and_gate4_chaotic_noise_and_l3_null_render_interval(self) -> None:
        base = make_clean_l1()
        # Gate 2 chaotic dispersion (>25% span) on a debt baseline
        base["profiles"]["P2_ScrollBurst"]["wire_to_video_ratio"] = 5.0
        base["profiles"]["P2_ScrollBurst"]["trial_dispersion"]["wire_to_video_ratio"] = {
            "min": 4.0,
            "max": 6.0,
        }
        cur = copy.deepcopy(base)
        # 6.5 is > 5.0*1.15 (5.75) but <= 6.0*1.15 (6.90) -> PASS default, FAIL strict
        cur["profiles"]["P2_ScrollBurst"]["wire_to_video_ratio"] = 6.5
        self.assertEqual(gate.compare_reports(base, cur, strict=False).exit_code, 0)
        self.assertEqual(gate.compare_reports(base, cur, strict=True).exit_code, 1)

        # L3 baseline with null render_interval_ms does not fail
        base_l3 = make_clean_l3()
        base_l3["stages_ms"]["render_interval_ms"] = None
        self.assertEqual(gate.compare_reports(base_l3, copy.deepcopy(base_l3)).exit_code, 0)


if __name__ == "__main__":
    unittest.main()
