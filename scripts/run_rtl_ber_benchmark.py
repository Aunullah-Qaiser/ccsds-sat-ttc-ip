#!/usr/bin/env python3
"""
===============================================================================
File Name   : run_rtl_ber_benchmark.py
Project     : CCSDS-SAT-TTC-IP (Complete 21-Curve RTL Monte Carlo Benchmark)
Description : Compiles and elaborates `tb_phy_ber_benchmark` and
              `tb_fec_ber_benchmark` once via Vivado `xvlog`/`xelab`, executes
              all 21 orthogonal review-proof curves across N parallel `xsim`
              workers with adaptive error-count stopping (zero shortcuts):
                - 12 PHY Curves : All 4 Modulations x 3 Line Codes vs. AWGN Theory
                -  5 FEC Curves : BCH(63,56), Short-LDPC(128,64), Conv(K=7),
                                  RS(255,223), Concatenated RS+Conv vs. CCSDS Bounds
                -  4 Sync Curves: Worst-case CFO (+4% Rsym) + fractional tau=2
                                  across BPSK, QPSK, OQPSK, PCM/PM vs. 0-offset RTL
              Outputs JSON/CSV raw data, an automated delta-dB scorecard, and 4
              dedicated high-DPI comparison PNGs with AD9361 hardware overlays.
===============================================================================
"""

from __future__ import annotations
import argparse
import concurrent.futures
import csv
import datetime
import json
import math
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent

PHY_RTL_SRCS = [
    "rtl/ccsds_pkg.sv",
    "rtl/ccsds_conv_viterbi_codec.sv",
    "rtl/ccsds_phy_modem.sv",
    "tb/tb_phy_ber_benchmark.sv",
]
PHY_TOP = "tb_phy_ber_benchmark"
PHY_SNAP = f"{PHY_TOP}_sim"

FEC_RTL_SRCS = [
    "rtl/ccsds_pkg.sv",
    "rtl/ccsds_gf256_math.sv",
    "rtl/ccsds_lfsr_scrambler.sv",
    "rtl/ccsds_bch6356_enc.sv",
    "rtl/ccsds_bch6356_dec.sv",
    "rtl/ccsds_dl_turbo_ldpc_enc.sv",
    "rtl/ccsds_ul_short_ldpc_dec.sv",
    "rtl/ccsds_conv_viterbi_codec.sv",
    "rtl/ccsds_dl_rs255_223_enc.sv",
    "rtl/ccsds_dl_rs255_223_dec.sv",
    "tb/tb_fec_ber_benchmark.sv",
]
FEC_TOP = "tb_fec_ber_benchmark"
FEC_SNAP = f"{FEC_TOP}_sim"

# Published CCSDS 130.1-G-3 / 230.1-G-3 / AWGN reference Eb/N0 (dB) at BER=1e-5
REF_EBN0_AT_1E5_DB = {
    "COHERENT_AWGN":   9.59,
    "DIFF_NRZM_AWGN":  9.90,
    "PCMPM_COH_AWGN":  12.60,  # +3.01 dB residual-carrier power split (beta = pi/4)
    "PCMPM_DIFF_AWGN": 12.91,
    "BCH_63_56":       8.20,
    "LDPC_128_64":     4.70,  # Short-block LDPC(128,64) exact float BP @ 1e-5
    "CONV_K7_VITERBI": 4.50,
    "RS_255_223":      6.10,
    "CONCAT_RS_CONV":  2.55,
}


def q_func(x: float) -> float:
    return 0.5 * math.erfc(x / math.sqrt(2.0))


def theory_bpsk_ber(ebn0_db: float) -> float:
    return q_func(math.sqrt(2.0 * (10.0 ** (ebn0_db / 10.0))))


def theory_diff_bpsk_ber(ebn0_db: float) -> float:
    p = theory_bpsk_ber(ebn0_db)
    return 2.0 * p * (1.0 - p)


def find_vivado_bin(tool: str) -> str:
    found = shutil.which(tool)
    if found:
        return found
    for root in [Path("C:/Xilinx"), Path("C:/AMD"), Path("/tools/Xilinx"), Path("/opt/Xilinx")]:
        if not root.exists():
            continue
        for candidate in root.rglob(f"{tool}.bat" if os.name == "nt" else tool):
            if "bin" in candidate.parts:
                return str(candidate)
    raise FileNotFoundError(f"Could not locate Vivado tool '{tool}' in PATH or standard Xilinx dirs.")


def compile_tb(work_dir: Path, srcs: List[str], top: str, snap: str) -> None:
    xvlog = find_vivado_bin("xvlog")
    xelab = find_vivado_bin("xelab")
    if work_dir.exists():
        shutil.rmtree(work_dir, ignore_errors=True)
    work_dir.mkdir(parents=True, exist_ok=True)
    abs_srcs = [str(REPO_ROOT / s) for s in srcs]
    print(f"[BENCH] Compiling {top} ({len(abs_srcs)} SV files)...")
    subprocess.run([xvlog, "--sv", "-work", "work"] + abs_srcs, cwd=work_dir, check=True)
    print(f"[BENCH] Elaborating {top} -> {snap}...")
    subprocess.run([xelab, "-debug", "off", f"work.{top}", "-s", snap], cwd=work_dir, check=True)


def run_worker(args: Tuple[int, Dict, Path, Path, bool]) -> Dict:
    idx, job, master_xsim_dir, workers_root, echo_dbg = args
    xsim = find_vivado_bin("xsim")
    wdir = workers_root / f"w_{os.getpid()}_{idx:04d}"
    if wdir.exists():
        shutil.rmtree(wdir, ignore_errors=True)
    wdir.mkdir(parents=True, exist_ok=True)
    shutil.copytree(master_xsim_dir, wdir / "xsim.dir", dirs_exist_ok=True)

    snap = PHY_SNAP if job["tb"] == "phy" else FEC_SNAP
    cmd = [xsim, snap, "-R"]
    for pa in job["plusargs"]:
        q_pa = f'"{pa}"' if os.name == "nt" else pa
        cmd.extend(["-testplusarg", q_pa])

    t0 = time.time()
    proc = subprocess.run(cmd, cwd=wdir, capture_output=True, text=True)
    dt = time.time() - t0
    if echo_dbg:
        for line in proc.stdout.splitlines():
            if "[DBG-" in line or "[SELF-CHECK" in line:
                print(f"    {line}")
    if proc.returncode != 0:
        raise RuntimeError(f"xsim failed (rc={proc.returncode}) for {job['label']}:\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}")

    tag = "BENCHMARK_RESULT:" if job["tb"] == "phy" else "FEC_BENCH_RESULT:"
    m = re.search(rf"{tag}\s*(\{{.*\}})", proc.stdout)
    if not m:
        raise RuntimeError(f"Missing {tag} for {job['label']}:\n{proc.stdout}\n{proc.stderr}")
    res = json.loads(m.group(1))
    res["group"] = job["group"]
    res["label"] = job["label"]
    res["tb"] = job["tb"]
    res["elapsed_s"] = round(dt, 2)
    shutil.rmtree(wdir, ignore_errors=True)
    return res


def build_21_curve_jobs(min_bits: int, max_bits: int, target_errs: int) -> List[Dict]:
    jobs: List[Dict] = []
    seed = 1000

    # Pillar 1: All 12 Uncoded PHY Waveforms (4 Modulations x 3 Line Codes)
    mods = [(0, "BPSK"), (1, "QPSK"), (2, "OQPSK"), (3, "PCM-PM")]
    lcs = [(0, "NRZ-L"), (1, "NRZ-M"), (2, "Bi-Phi-L")]
    for mod_id, mod_name in mods:
        for lc_id, lc_name in lcs:
            eb_stop = (145 if lc_id == 1 else 140) if mod_id == 3 else (115 if lc_id == 1 else 110)
            label = f"{mod_name}_{lc_name}"
            for ebn0_x10 in range(0, eb_stop, 5):
                seed += 1
                jobs.append({
                    "tb": "phy", "group": "phy_12", "label": label,
                    "plusargs": [
                        f"MOD={mod_id}", f"LC={lc_id}", "SRRC=1", "GARDNER=1", "FEC=0",
                        f"EBN0_X10={ebn0_x10}", "CFO_STEP=0", "TAU=0",
                        f"MIN_BITS={min_bits}", f"MAX_BITS={max_bits}",
                        f"TARGET_ERRS={target_errs}", f"SEED={seed + ebn0_x10 * 131}",
                    ],
                })

    # Pillar 2: All 5 Full-Loop RTL FEC Codecs
    fec_sweeps = [
        (1, "BCH_63_56",       list(range(20, 100, 5))),                          # 2.0 .. 9.5 dB
        (2, "LDPC_128_64",     list(range(0, 60, 5))),                            # 0.0 .. 5.5 dB
        (3, "CONV_K7_VITERBI", list(range(0, 65, 5))),                            # 0.0 .. 6.0 dB
        (4, "RS_255_223",      [30, 35, 40, 45, 50, 55, 58, 60, 62, 64, 65, 70, 75]),  # 0.2 dB cliff resolution
        (5, "CONCAT_RS_CONV",  [0, 5, 10, 15, 20, 22, 24, 25, 26, 28, 30, 35, 40]),    # 0.2 dB cliff resolution
    ]
    for fec_id, label, eb_range in fec_sweeps:
        job_max_bits = min(max_bits, 2_000_000) if label == "LDPC_128_64" else max_bits
        for ebn0_x10 in eb_range:
            seed += 1
            jobs.append({
                "tb": "fec", "group": "fec_5", "label": label,
                "plusargs": [
                    f"FEC_MODE={fec_id}", f"EBN0_X10={ebn0_x10}",
                    f"MIN_BITS={min_bits}", f"MAX_BITS={job_max_bits}",
                    f"TARGET_ERRS={target_errs}", f"SEED={seed + ebn0_x10 * 131}",
                ],
            })

    # Pillar 3: Sync Penalty across all 4 Modulations (CFO = +4% Rsym, tau = 2)
    for mod_id, mod_name in mods:
        label = f"{mod_name}_CFO4pct_TAU2"
        eb_stop = 140 if mod_id == 3 else (125 if mod_id == 2 else 110)
        for ebn0_x10 in range(20, eb_stop, 10):
            seed += 1
            jobs.append({
                "tb": "phy", "group": "sync_4", "label": label,
                "plusargs": [
                    f"MOD={mod_id}", "LC=0", "SRRC=1", "GARDNER=1", "FEC=0",
                    f"EBN0_X10={ebn0_x10}", "CFO_STEP=640", "TAU=2",
                    f"MIN_BITS={min_bits}", f"MAX_BITS={max_bits}",
                    f"TARGET_ERRS={target_errs}", f"SEED={seed + ebn0_x10 * 131}",
                ],
            })

    return jobs


def interp_ebn0_at_ber(pts: List[Dict], target_ber: float = 1e-5) -> Optional[float]:
    valid = sorted([p for p in pts if p["ber"] > 0], key=lambda x: x["ebn0_db"])
    for a, b in zip(valid, valid[1:]):
        if (a["ber"] >= target_ber >= b["ber"]) or (b["ber"] >= target_ber >= a["ber"]):
            la, lb, lt = math.log10(a["ber"]), math.log10(b["ber"]), math.log10(target_ber)
            if abs(lb - la) < 1e-12:
                return a["ebn0_db"]
            frac = (lt - la) / (lb - la)
            return round(a["ebn0_db"] + frac * (b["ebn0_db"] - a["ebn0_db"]), 3)
    return None


def compute_scorecard(results: List[Dict]) -> List[Dict]:
    by_label: Dict[str, List[Dict]] = {}
    for r in results:
        by_label.setdefault(r["label"], []).append(r)

    rows: List[Dict] = []
    for label, pts in sorted(by_label.items()):
        grp = pts[0]["group"]
        meas = interp_ebn0_at_ber(pts, 1e-5)
        if grp == "phy_12":
            if label.startswith("PCM-PM"):
                ref = REF_EBN0_AT_1E5_DB["PCMPM_DIFF_AWGN"] if "NRZ-M" in label else REF_EBN0_AT_1E5_DB["PCMPM_COH_AWGN"]
                ref_name = "PCM/PM Diff AWGN Theory" if "NRZ-M" in label else "PCM/PM Coherent AWGN Theory"
            else:
                ref = REF_EBN0_AT_1E5_DB["DIFF_NRZM_AWGN"] if "NRZ-M" in label else REF_EBN0_AT_1E5_DB["COHERENT_AWGN"]
                ref_name = "Diff AWGN Theory" if "NRZ-M" in label else "Coherent AWGN Theory"
        elif grp == "fec_5":
            ref = REF_EBN0_AT_1E5_DB.get(label, 0.0)
            ref_name = "CCSDS Blue Book Bound"
        else:
            base_lbl = label.split("_")[0] + "_NRZ-L"
            default_ref = REF_EBN0_AT_1E5_DB["PCMPM_COH_AWGN"] if label.startswith("PCM-PM") else REF_EBN0_AT_1E5_DB["COHERENT_AWGN"]
            ref = interp_ebn0_at_ber(by_label.get(base_lbl, []), 1e-5) or default_ref
            ref_name = f"RTL {base_lbl} (0-CFO)"

        delta = round(meas - ref, 3) if (meas is not None and ref is not None) else None
        rows.append({
            "group": grp, "curve": label, "reference": ref_name,
            "ref_ebn0_1e5_db": ref, "rtl_ebn0_1e5_db": meas, "delta_db": delta,
        })
    return rows


def plot_21_curves(results: List[Dict], scorecard: List[Dict], out_dir: Path) -> List[Path]:
    out_dir.mkdir(parents=True, exist_ok=True)
    plt.rcParams["font.size"] = 9.5
    saved: List[Path] = []

    eb_grid = np.linspace(0.0, 14.5, 146)
    th_coh = [theory_bpsk_ber(e) for e in eb_grid]
    th_dif = [theory_diff_bpsk_ber(e) for e in eb_grid]
    th_pcm_coh = [theory_bpsk_ber(e - 3.0103) for e in eb_grid]
    th_pcm_dif = [theory_diff_bpsk_ber(e - 3.0103) for e in eb_grid]
    mod_colors = {"BPSK": "#0E7490", "QPSK": "#1D4ED8", "OQPSK": "#059669", "PCM-PM": "#D97706"}
    lc_styles = [
        ("NRZ-L",    "#0E7490", "o", "RTL NRZ-L"),
        ("NRZ-M",    "#059669", "s", "RTL NRZ-M (Diff)"),
        ("Bi-Phi-L", "#D97706", "^", "RTL Bi-Phase-L"),
    ]

    # 1. Pillar 1: 2x2 grid (1 modulation per subplot -> only 3 RTL curves each, zero clutter)
    fig, axes = plt.subplots(2, 2, figsize=(13.0, 9.2), dpi=220, constrained_layout=True)
    for ax, mod in zip(axes.ravel(), ["BPSK", "QPSK", "OQPSK", "PCM-PM"]):
        if mod == "PCM-PM":
            ax.semilogy(eb_grid, th_pcm_coh, "k--", lw=1.6, label="PCM/PM AWGN Theory (beta=pi/4)")
            ax.semilogy(eb_grid, th_pcm_dif, ":", color="#475569", lw=1.5, label="PCM/PM Diff NRZ-M Theory")
            max_eb = 13.5
        else:
            ax.semilogy(eb_grid, th_coh, "k--", lw=1.6, label="AWGN Theory (Coherent)")
            ax.semilogy(eb_grid, th_dif, ":", color="#475569", lw=1.5, label="AWGN Theory (Diff NRZ-M)")
            max_eb = 10.5
        for lc, col, mk, title in lc_styles:
            lbl = f"{mod}_{lc}"
            pts = sorted([r for r in results if r["label"] == lbl and r["ber"] > 0], key=lambda x: x["ebn0_db"])
            if pts:
                max_eb = max(max_eb, max(p["ebn0_db"] for p in pts))
                ax.semilogy([p["ebn0_db"] for p in pts], [p["ber"] for p in pts],
                            marker=mk, ms=4.5, lw=1.6, color=col, label=title)
        ax.set_xlim(0.0, max_eb + 0.3)
        ax.set_title(f"{mod} (4-SPS SRRC + Gardner TED)", fontweight="bold")
        ax.set_xlabel("Eb/N0 (dB)")
        ax.set_ylabel("Bit Error Rate (BER)")
        ax.set_ylim(1e-6, 0.85)
        ax.grid(True, which="both", alpha=0.3)
        ax.legend(fontsize=8.0)
    fig.suptitle("Pillar 1: Uncoded PHY Implementation Loss — All 12 Waveforms vs. AWGN Theory", fontsize=12.5, fontweight="bold")
    p1 = out_dir / "01_phy_12_waveforms_vs_theory.png"
    fig.savefig(p1, dpi=220, bbox_inches="tight")
    plt.close(fig)
    saved.append(p1)

    # 2. Pillar 2: 1x2 side-by-side (BER + FER waterfalls for all 5 RTL FEC codecs)
    fig, (ax_ber, ax_fer) = plt.subplots(1, 2, figsize=(13.5, 5.6), dpi=220, constrained_layout=True)
    ax_ber.semilogy(eb_grid[:106], th_coh[:106], "k--", lw=1.5, label="Uncoded AWGN Theory")
    fec_styles = [
        ("BCH_63_56",       "#D97706", "o", "RTL BCH(63,56)"),
        ("RS_255_223",      "#0E7490", "s", "RTL RS(255,223) t=16"),
        ("CONV_K7_VITERBI", "#1D4ED8", "^", "RTL Conv(K=7) Soft Viterbi"),
        ("LDPC_128_64",     "#059669", "D", "RTL Short-LDPC(128,64) OMS"),
        ("CONCAT_RS_CONV",  "#7C3AED", "v", "RTL Concat RS(255,223)+Conv"),
    ]
    for lbl, col, mk, title in fec_styles:
        pts = sorted([r for r in results if r["label"] == lbl and r["ber"] > 0], key=lambda x: x["ebn0_db"])
        if pts:
            ax_ber.semilogy([p["ebn0_db"] for p in pts], [p["ber"] for p in pts],
                            marker=mk, ms=4.8, lw=1.7, color=col, label=title)
        fpts = sorted([r for r in results if r["label"] == lbl and r.get("fer", 0) > 0], key=lambda x: x["ebn0_db"])
        if fpts:
            ax_fer.semilogy([p["ebn0_db"] for p in fpts], [p["fer"] for p in fpts],
                            marker=mk, ms=4.8, lw=1.7, color=col, label=title)
    ax_ber.set_title("A. Post-FEC Bit Error Rate (BER)", fontweight="bold")
    ax_ber.set_xlabel("Information-Bit Eb/N0 (dB)")
    ax_ber.set_ylabel("Post-FEC BER")
    ax_ber.set_ylim(1e-6, 0.85)
    ax_ber.grid(True, which="both", alpha=0.3)
    ax_ber.legend(fontsize=8.2)

    ax_fer.set_title("B. Post-FEC Frame / Codeblock Error Rate (FER)", fontweight="bold")
    ax_fer.set_xlabel("Information-Bit Eb/N0 (dB)")
    ax_fer.set_ylabel("Post-FEC FER")
    ax_fer.set_ylim(1e-5, 1.0)
    ax_fer.grid(True, which="both", alpha=0.3)
    ax_fer.legend(fontsize=8.2)
    fig.suptitle("Pillar 2: Baseband RTL Channel Coding Gain — All 5 CCSDS Codecs (1-SPS Ideal Sync)", fontsize=12.5, fontweight="bold")
    p2 = out_dir / "02_fec_5_codecs_vs_ccsds_theory.png"
    fig.savefig(p2, dpi=220, bbox_inches="tight")
    plt.close(fig)
    saved.append(p2)

    # 3. Pillar 3: 2x2 grid (Sync penalty per modulation: 0-CFO baseline vs +4% CFO & tau=2)
    fig, axes = plt.subplots(2, 2, figsize=(13.0, 9.2), dpi=220, constrained_layout=True)
    for ax, mod in zip(axes.ravel(), ["BPSK", "QPSK", "OQPSK", "PCM-PM"]):
        base = sorted([r for r in results if r["label"] == f"{mod}_NRZ-L" and r["ber"] > 0], key=lambda x: x["ebn0_db"])
        sync = sorted([r for r in results if r["label"] == f"{mod}_CFO4pct_TAU2" and r["ber"] > 0], key=lambda x: x["ebn0_db"])
        max_eb = 13.5 if mod == "PCM-PM" else 10.5
        for p_item in (base + sync):
            max_eb = max(max_eb, p_item["ebn0_db"])
        if mod == "PCM-PM":
            ax.semilogy(eb_grid, th_pcm_coh, "k--", lw=1.3, alpha=0.7, label="PCM/PM AWGN Theory")
        else:
            ax.semilogy(eb_grid, th_coh, "k--", lw=1.3, alpha=0.7, label="AWGN Theory")
        if base:
            ax.semilogy([p["ebn0_db"] for p in base], [p["ber"] for p in base],
                        "o-", ms=4.5, lw=1.6, color="#0F2942", label=f"RTL {mod} (0 CFO, tau=0)")
        if sync:
            ax.semilogy([p["ebn0_db"] for p in sync], [p["ber"] for p in sync],
                        "s-", ms=4.8, lw=1.7, color=mod_colors[mod], label=f"RTL {mod} (+4% Rsym CFO, tau=2)")
        ax.set_xlim(0.0, max_eb + 0.3)
        ax.set_title(f"{mod} FLL-Costas + Gardner Tracking Penalty", fontweight="bold")
        ax.set_xlabel("Eb/N0 (dB)")
        ax.set_ylabel("Bit Error Rate (BER)")
        ax.set_ylim(1e-6, 0.85)
        ax.grid(True, which="both", alpha=0.3)
        ax.legend(fontsize=8.2)
    fig.suptitle("Pillar 3: Carrier Frequency Offset (+4% Rsym) & Timing Offset (tau=2) Sync Penalty", fontsize=12.5, fontweight="bold")
    p3 = out_dir / "03_sync_cfo_tau_penalty.png"
    fig.savefig(p3, dpi=220, bbox_inches="tight")
    plt.close(fig)
    saved.append(p3)

    # 4. Pillar 4: 1x2 Scorecard Delta-dB Bar Chart + AD9361 Hardware Closure Reference
    fig, (ax_sc, ax_hw) = plt.subplots(1, 2, figsize=(14.0, 6.8), dpi=220, constrained_layout=True)
    valid_sc = [r for r in scorecard if r["delta_db"] is not None]
    if valid_sc:
        y_sc = np.arange(len(valid_sc))
        vals = [r["delta_db"] for r in valid_sc]
        cols = ["#059669" if v <= 1.0 else ("#D97706" if v <= 1.5 else "#DC2626") for v in vals]
        ax_sc.barh(y_sc, vals, color=cols, height=0.65)
        ax_sc.axvline(0.0, color="#0F2942", lw=1.0)
        for i, v in enumerate(vals):
            ax_sc.text(v + 0.04, i, f"{v:+.2f} dB", va="center", fontsize=7.8, fontweight="bold")
        ax_sc.set_yticks(y_sc)
        ax_sc.set_yticklabels([r["curve"] for r in valid_sc], fontsize=8.0)
        ax_sc.invert_yaxis()
        lo_x, hi_x = min(min(vals), 0.0) - 0.15, max(max(vals), 0.2) + 0.28
        ax_sc.set_xlim(lo_x, hi_x)
    ax_sc.set_xlabel("Gap to Theory / Baseline at BER = 1e-5 (dB)")
    ax_sc.set_title(f"A. RTL Delta-dB Scorecard ({len(valid_sc)}/{len(scorecard)} Curves at 1e-5)", fontweight="bold")
    ax_sc.grid(True, axis="x", alpha=0.3)

    hw_modes = [
        ("UL BPSK + BCH", 5.71, "#0E7490"),
        ("UL BPSK + Short-LDPC", 6.18, "#059669"),
        ("UL QPSK + BCH", 7.34, "#1D4ED8"),
        ("UL BPSK NRZ-M + BCH", 7.57, "#0F2942"),
        ("UL OQPSK + BCH", 9.31, "#D97706"),
        ("DL BPSK + RS + Viterbi", 15.05, "#7C3AED"),
    ]
    y_hw = np.arange(len(hw_modes))
    ax_hw.barh(y_hw, [m[1] for m in hw_modes], color=[m[2] for m in hw_modes], height=0.55)
    for i, (_, val, _) in enumerate(hw_modes):
        ax_hw.text(val + 0.25, i, f"{val:.2f} dB (200/200)", va="center", fontsize=8.5, fontweight="bold")
    ax_hw.set_yticks(y_hw)
    ax_hw.set_yticklabels([m[0] for m in hw_modes])
    ax_hw.invert_yaxis()
    ax_hw.set_xlim(0, 23.5)
    ax_hw.set_xlabel("Measured AD9361 RF SNR for 100% Closure (dB)")
    ax_hw.set_title("B. Baseline Zynq-7035 + AD9361 Hardware Closure Reference", fontweight="bold")
    ax_hw.grid(True, axis="x", alpha=0.3)
    fig.suptitle("Pillar 4: Automated RTL Delta-dB Scorecard & Physical Hardware Reference", fontsize=12.5, fontweight="bold")
    p4 = out_dir / "04_scorecard_and_hw_overlay.png"
    fig.savefig(p4, dpi=220, bbox_inches="tight")
    plt.close(fig)
    saved.append(p4)

    return saved


def main() -> None:
    parser = argparse.ArgumentParser(description="Run complete 21-curve RTL Monte Carlo BER benchmark in Vivado xsim.")
    parser.add_argument("--threads", type=int, default=12, help="Parallel xsim workers (default: 12)")
    parser.add_argument("--min-bits", type=int, default=200000, help="Min info bits per Eb/N0 point (default: 200000)")
    parser.add_argument("--max-bits", type=int, default=10000000, help="Max info bits per Eb/N0 point (default: 10000000)")
    parser.add_argument("--target-errs", type=int, default=200, help="Adaptive stop error target (default: 200)")
    parser.add_argument("--smoke", action="store_true", help="Fast ~20s sanity check (1 high-SNR point per curve, 8000 bits) before full Monte Carlo run")
    parser.add_argument("--only", type=str, default="", help="Comma-separated curve labels to run (e.g. LDPC_128_64,BCH_63_56)")
    parser.add_argument("--resume", action="store_true", help="Skip (label, ebn0_db) points already present in reports/rtl_ber_benchmark_results.json")
    parser.add_argument("--replace-only", action="store_true", help="With --only: keep untouched curves in existing reports/rtl_ber_benchmark_results.json, replace only the selected curves, and regenerate full 21-curve scorecard & plots")
    parser.add_argument("--coupled-fec", action="store_true", help="Run coupled Modem + FEC=2 (BPSK Conv K=7 Soft Viterbi, 1.5..5.0 dB) into reports/rtl_coupled_fec_results.json")
    args = parser.parse_args()

    if args.replace_only and not args.only:
        parser.error("--replace-only requires --only <curve1,curve2,...>")
    if args.replace_only and args.resume:
        parser.error("--replace-only and --resume cannot be combined (if a --replace-only run is interrupted, resume it with --only <same_curves> --resume)")

    work_root = REPO_ROOT / "sim_bench_work"
    phy_work = work_root / "phy"
    fec_work = work_root / "fec"
    workers_root = work_root / "workers"
    reports_dir = REPO_ROOT / "reports"
    reports_dir.mkdir(parents=True, exist_ok=True)

    if args.smoke:
        all_jobs = build_21_curve_jobs(8000, 8000, 200)
        seen = set()
        jobs = []
        for j in reversed(all_jobs):
            if j["label"] not in seen:
                seen.add(j["label"])
                jobs.append(j)
        jobs.reverse()
        print(f"[SMOKE] Running 1 high-SNR lock/alignment sanity point per curve ({len(jobs)} points)...")
    elif args.coupled_fec:
        c_min = 100000 if args.min_bits == 200000 else args.min_bits
        c_max = 5000000 if args.max_bits == 10000000 else args.max_bits
        jobs = [
            {
                "label": "BPSK_CONV_COUPLED",
                "group": "coupled_fec",
                "tb": "phy",
                "plusargs": [
                    "MOD=0", "LC=0", "SRRC=1", "GARDNER=1", "FEC=2",
                    f"EBN0_X10={eb}", "CFO_STEP=0", "TAU=0",
                    f"MIN_BITS={c_min}", f"MAX_BITS={c_max}", f"TARGET_ERRS={args.target_errs}",
                    f"SEED={12345 + eb}",
                ],
            }
            for eb in (15, 20, 25, 30, 35, 40, 45, 50)
        ]
    else:
        jobs = build_21_curve_jobs(args.min_bits, args.max_bits, args.target_errs)

    allow = set()
    if args.only:
        valid_labels = {j["label"] for j in jobs}
        allow = {s.strip() for s in args.only.split(",") if s.strip()}
        unknown = sorted(allow - valid_labels)
        if unknown:
            parser.error(f"Unknown --only curve label(s): {', '.join(unknown)}. Valid labels: {', '.join(sorted(valid_labels))}")
        jobs = [j for j in jobs if j["label"] in allow]

    out_json = reports_dir / ("rtl_coupled_fec_results.json" if args.coupled_fec else "rtl_ber_benchmark_results.json")
    results: List[Dict] = []
    if args.replace_only and not args.smoke and out_json.exists():
        ts = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
        bak_json = reports_dir / f"rtl_ber_benchmark_results.bak_{ts}.json"
        bak_json.write_text(out_json.read_text(encoding="utf-8"), encoding="utf-8")
        prev = json.loads(out_json.read_text(encoding="utf-8"))
        prev_results = list(prev.get("results", []))
        results = [r for r in prev_results if r.get("label") not in allow]
        dropped = len(prev_results) - len(results)
        print(f"[REPLACE-ONLY] Backed up {out_json.name} -> {bak_json.name}")
        print(f"[REPLACE-ONLY] Preserved {len(results)} untouched points; dropped {dropped} old points across {len(allow)} curve(s); running {len(jobs)} fresh points.")
    elif args.resume and not args.smoke and out_json.exists():
        prev = json.loads(out_json.read_text(encoding="utf-8"))
        results = list(prev.get("results", []))
        done_keys = {(r["label"], round(float(r["ebn0_db"]), 2)) for r in results}
        def _job_eb(j):
            for pa in j["plusargs"]:
                if pa.startswith("EBN0_X10="):
                    return round(int(pa.split("=", 1)[1]) / 10.0, 2)
            return -999.0
        jobs = [j for j in jobs if (j["label"], _job_eb(j)) not in done_keys]
        print(f"[RESUME] Loaded {len(results)} saved points; {len(jobs)} remaining.")

    if any(j["tb"] == "phy" for j in jobs):
        compile_tb(phy_work, PHY_RTL_SRCS, PHY_TOP, PHY_SNAP)
    if any(j["tb"] == "fec" for j in jobs):
        compile_tb(fec_work, FEC_RTL_SRCS, FEC_TOP, FEC_SNAP)
    workers_root.mkdir(parents=True, exist_ok=True)

    print(f"[BENCH] Running {len(jobs)} Monte Carlo points across 21 curves ({args.threads} parallel xsim workers)...")
    t0 = time.time()
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.threads) as ex:
        futs = []
        for i, j in enumerate(jobs):
            mdir = (phy_work if j["tb"] == "phy" else fec_work) / "xsim.dir"
            futs.append(ex.submit(run_worker, (i, j, mdir, workers_root, args.smoke)))
        for done_i, fut in enumerate(concurrent.futures.as_completed(futs), 1):
            r = fut.result()
            results.append(r)
            print(f"  [{done_i:3d}/{len(jobs)}] {r['label']:22s} Eb/N0={r['ebn0_db']:4.1f} dB -> bits={r['bits']:9d}, errs={r['errors']:5d}, BER={r['ber']:.3e} ({r['elapsed_s']}s)")
            if not args.smoke:
                out_json.write_text(json.dumps({"total_time_s": round(time.time() - t0, 2), "results": results}, indent=2), encoding="utf-8")

    results.sort(key=lambda r: (r["group"], r["label"], r["ebn0_db"]))
    if args.smoke:
        bad = [r for r in results if r["ber"] > 0.05]
        if bad:
            print("\n[SMOKE FAIL] High-SNR sanity check failed on:")
            for r in bad:
                print(f"  FAIL: {r['label']} at {r['ebn0_db']} dB -> BER={r['ber']:.4e}")
            sys.exit(1)
        print(f"\n[SMOKE PASS] All {len(results)}/21 curves locked & aligned with high-SNR BER < 0.05 ({time.time() - t0:.1f}s)!")
        return

    if args.coupled_fec:
        out_json.write_text(json.dumps({"total_time_s": round(time.time() - t0, 2), "results": results}, indent=2), encoding="utf-8")
        print(f"\n[COUPLED-FEC DONE] Saved {len(results)} points to {out_json} ({time.time() - t0:.1f}s).")
        return

    scorecard = compute_scorecard(results)

    out_json = reports_dir / "rtl_ber_benchmark_results.json"
    out_csv = reports_dir / "rtl_ber_benchmark_results.csv"
    out_sc = reports_dir / "rtl_ber_benchmark_scorecard.json"
    plots_dir = reports_dir / "benchmark_plots"

    out_json.write_text(json.dumps({"total_time_s": round(time.time() - t0, 2), "results": results}, indent=2), encoding="utf-8")
    out_sc.write_text(json.dumps({"scorecard_at_ber_1e5": scorecard}, indent=2), encoding="utf-8")
    fieldnames = sorted({k for r in results for k in r.keys()})
    with out_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=fieldnames)
        w.writeheader()
        w.writerows(results)

    saved_pngs = plot_21_curves(results, scorecard, plots_dir)
    print("\n=== 21-Curve Delta-dB Scorecard (at BER = 1e-5) ===")
    for row in scorecard:
        print(f"  {row['curve']:24s} | Ref={row['ref_ebn0_1e5_db']} dB | RTL={row['rtl_ebn0_1e5_db']} dB | Delta={row['delta_db']} dB")
    print(f"\n[BENCH DONE] Saved {out_json}, {out_csv}, {out_sc}, and {len(saved_pngs)} PNGs in {plots_dir} ({time.time() - t0:.1f}s).")


if __name__ == "__main__":
    main()
