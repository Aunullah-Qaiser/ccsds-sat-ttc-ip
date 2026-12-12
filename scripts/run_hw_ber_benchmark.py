#!/usr/bin/env python3
"""
CCSDS-SAT-TTC-IP (v2.43.32) -- Zynq-7035 + AD9361 Hardware Waterfall Benchmark & Overlay Suite
==============================================================================================
Reuses the existing Stage 2/3 bitstream on the Zynq-7035 + AD9361 board (zero Vivado rebuild),
runs the bare-metal ARM Cortex-A9 hardware waterfall benchmark via `xsdb`, saves structured
JSON & CSV results, and overlays:
  1. Ideal AWGN / CCSDS Theory
  2. RTL xsim Monte Carlo BER/FER curves (`reports/rtl_ber_benchmark_results.json`, if present)
  3. Measured Zynq-7035 PL HIL Silicon Waterfalls (9 modes x 12 Eb/N0 points)
  4. Measured 2.2 GHz Cabled AD9361 RF Loopback Sensitivity Waterfalls (3 modes x 12 TX Atten pts)

Usage:
  python scripts/run_hw_ber_benchmark.py --smoke      # ~15s board sanity check (20 HIL / 10 RF frames/pt)
  python scripts/run_hw_ber_benchmark.py              # Full ~3.5-min silicon + RF sweep (400 HIL / 100 RF frames/pt)
  python scripts/run_hw_ber_benchmark.py --smoke --ext-atten-db 34  # With 12+12+10 dB inline SMA stack
  python scripts/run_hw_ber_benchmark.py --plot-only  # Re-generate overlay PNGs from saved JSONs
"""

import argparse
import csv
import glob
import json
import math
import os
import re
import shutil
import subprocess
import sys
import time
from typing import Dict, List, Optional

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPORTS_DIR = os.path.join(REPO_ROOT, "reports")
PLOTS_DIR = os.path.join(REPORTS_DIR, "benchmark_plots")
HW_JSON_PATH = os.path.join(REPORTS_DIR, "hw_ber_benchmark_results.json")
HW_CSV_PATH = os.path.join(REPORTS_DIR, "hw_ber_benchmark_results.csv")
RTL_JSON_PATH = os.path.join(REPORTS_DIR, "rtl_ber_benchmark_results.json")


def find_xsdb() -> Optional[str]:
    """Locate AMD/Xilinx xsdb executable across PATH and standard Windows/Linux installs."""
    for name in ("xsdb", "xsdb.bat", "xsct", "xsct.bat"):
        found = shutil.which(name)
        if found:
            return found
    patterns = [
        r"C:\AMDDesignTools\*\Vitis\bin\xsdb.bat",
        r"C:\AMDDesignTools\*\Vivado\bin\xsdb.bat",
        r"C:\Xilinx\Vitis\*\bin\xsdb.bat",
        r"C:\Xilinx\Vivado\*\bin\xsdb.bat",
        "/opt/Xilinx/Vitis/*/bin/xsdb",
        "/tools/Xilinx/Vitis/*/bin/xsdb",
    ]
    for pat in patterns:
        matches = sorted(glob.glob(pat), reverse=True)
        if matches:
            return matches[0]
    return None


def erfc_q(x: float) -> float:
    return 0.5 * math.erfc(x / math.sqrt(2.0))


def bch6356_fer_theory(ebn0_db: float, n_cw: int = 3) -> float:
    """Ideal coherent BPSK + BCH(63,56) SEC (t=1) frame error rate for n_cw codeblocks."""
    eb = 10.0 ** (ebn0_db / 10.0)
    p = erfc_q(math.sqrt(2.0 * eb * (56.0 / 63.0)))
    p_cw_ok = ((1.0 - p) ** 63) + 63.0 * p * ((1.0 - p) ** 62)
    p_frame_ok = p_cw_ok ** n_cw
    return max(0.0, min(1.0, 1.0 - p_frame_ok))


def parse_xsdb_output(stdout_text: str) -> Dict:
    meta: Dict[str, int] = {}
    hil_curves: Dict[str, List[Dict]] = {}
    rf_curves: Dict[str, List[Dict]] = {}

    for line in stdout_text.splitlines():
        line = line.strip()
        if line.startswith("HW_BENCH_META:"):
            for k, v in re.findall(r"(\w+)=([^\s]+)", line):
                try:
                    meta[k] = int(v)
                except ValueError:
                    pass
        elif line.startswith("HW_BENCH_HIL:"):
            kv = dict(re.findall(r"(\w+)=([^\s]+)", line))
            mode = kv.get("mode", "UNKNOWN")
            hil_curves.setdefault(mode, []).append({
                "gain_q8": int(kv["gain_q8"]),
                "rms_lsb": float(kv["rms_lsb"]),
                "esn0_db": float(kv["esn0_db"]),
                "ebn0_db": float(kv["ebn0_db"]),
                "pass": int(kv["pass"]),
                "sent": int(kv["sent"]),
                "fer": float(kv["fer"]),
                "ber_est": float(kv["ber_est"]),
                "edac": int(kv["edac"]),
                "bit_errs": int(kv["bit_errs"]),
            })
        elif line.startswith("HW_BENCH_RF:"):
            kv = dict(re.findall(r"(\w+)=([^\s]+)", line))
            mode = kv.get("mode", "UNKNOWN")
            rf_curves.setdefault(mode, []).append({
                "qdb": int(kv["qdb"]),
                "atten_db": float(kv["atten_db"]),
                "pass": int(kv["pass"]),
                "sent": int(kv["sent"]),
                "fer": float(kv["fer"]),
                "edac": int(kv["edac"]),
            })

    return {"meta": meta, "hil_curves": hil_curves, "rf_curves": rf_curves}


def save_results(data: Dict) -> None:
    os.makedirs(REPORTS_DIR, exist_ok=True)
    with open(HW_JSON_PATH, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)

    with open(HW_CSV_PATH, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["domain", "mode", "x_param", "x_value", "esn0_db", "pass", "sent", "fer", "edac", "bit_errs"])
        for mode, pts in data.get("hil_curves", {}).items():
            for p in pts:
                w.writerow([
                    "PL_HIL_SILICON", mode, "ebn0_db", f"{p['ebn0_db']:.4f}",
                    f"{p['esn0_db']:.4f}", p["pass"], p["sent"], f"{p['fer']:.6f}", p["edac"], p["bit_errs"],
                ])
        for mode, pts in data.get("rf_curves", {}).items():
            for p in pts:
                w.writerow([
                    "AD9361_2G2_RF", mode, "tx_atten_db", f"{p['atten_db']:.2f}",
                    "", p["pass"], p["sent"], f"{p['fer']:.6f}", p["edac"], "",
                ])
    print(f"  -> Saved JSON : {HW_JSON_PATH}")
    print(f"  -> Saved CSV  : {HW_CSV_PATH}")


def generate_overlay_plots(hw_data: Dict, ext_atten_db: float = 0.0) -> None:
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        import numpy as np
    except ImportError:
        print("  -> [WARN] matplotlib/numpy not installed; skipping PNG plot generation.")
        return

    os.makedirs(PLOTS_DIR, exist_ok=True)
    rtl_data = None
    if os.path.exists(RTL_JSON_PATH):
        with open(RTL_JSON_PATH, "r", encoding="utf-8") as f:
            rtl_data = json.load(f)

    hil = hw_data.get("hil_curves", {})
    rf = hw_data.get("rf_curves", {})

    # ------------------------------------------------------------------
    # Plot 05: Zynq-7035 Silicon PL HIL vs RTL xsim vs Theory Overlay
    # ------------------------------------------------------------------
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(15, 6.2), dpi=160)
    fig.patch.set_facecolor("white")

    # Left panel: Modulation, Line Code & CFO Silicon Waterfalls (FER)
    eb_grid = np.linspace(0.0, 14.0, 200)
    bch_th = [max(1e-4, bch6356_fer_theory(x, n_cw=3)) for x in eb_grid]
    ax1.semilogy(eb_grid, bch_th, "k--", lw=1.4, alpha=0.7, label="Theory: Coherent BPSK + BCH(63,56) (3 CB)")

    left_specs = [
        ("HW_UL_BPSK_NRZL_BCH",    "#2563EB", "o", "Zynq-7035 UL BPSK NRZ-L + BCH"),
        ("HW_UL_BPSK_NRZM_LDPC",   "#7C3AED", "s", "Zynq-7035 UL BPSK NRZ-M + LDPC"),
        ("HW_UL_BPSK_NRZM_BCH",    "#7C3AED", "s", "Zynq-7035 UL BPSK NRZ-M + BCH"),
        ("HW_UL_BPSK_BIPHIL_BCH",  "#0891B2", "^", "Zynq-7035 UL BPSK Bi-Phi-L + BCH"),
        ("HW_UL_QPSK_NRZL_BCH",    "#059669", "D", "Zynq-7035 UL QPSK NRZ-L + BCH"),
        ("HW_UL_OQPSK_NRZL_BCH",   "#D97706", "v", "Zynq-7035 UL OQPSK NRZ-L + BCH"),
        ("HW_UL_PCMPM_NRZL_BCH",   "#DC2626", "P", "Zynq-7035 UL PCM/PM + BCH"),
        ("HW_UL_BPSK_CFO4PCT_BCH", "#111827", "X", "Zynq-7035 UL BPSK +3.91% CFO + BCH"),
    ]
    for key, color, marker, label in left_specs:
        pts = sorted(hil.get(key, []), key=lambda p: p["ebn0_db"])
        if not pts:
            continue
        xs = [p["ebn0_db"] for p in pts]
        ys = [max(p["fer"], 0.5 / max(1, p["sent"])) for p in pts]
        ax1.semilogy(xs, ys, color=color, marker=marker, ms=5.5, lw=1.8, label=label)

    ax1.set_title("Zynq-7035 Silicon PL HIL: Modulation, Line Code & CFO (FER)", fontsize=11.5, fontweight="bold")
    ax1.set_xlabel(r"Calibrated $E_b/N_0$ (dB)", fontsize=10.5)
    ax1.set_ylabel("Measured Frame Error Rate (FER)", fontsize=10.5)
    ax1.set_xlim(0.0, 16.0)
    ax1.set_ylim(1e-3, 1.2)
    ax1.grid(True, which="both", ls=":", alpha=0.55)
    ax1.legend(fontsize=8.2, loc="lower left", framealpha=0.92)

    # Right panel: FEC Codecs (Zynq-7035 Silicon FER + RTL xsim FER overlay if available)
    fec_hw_specs = [
        ("HW_UL_BPSK_NRZL_BCH",     "#2563EB", "o", "Zynq-7035 UL BCH(63,56) (Full Frame)"),
        ("HW_UL_BPSK_NRZL_LDPC",    "#059669", "D", "Zynq-7035 UL Short-LDPC(128,64) NRZ-L (Full Frame)"),
        ("HW_UL_BPSK_NRZM_LDPC",    "#7C3AED", "^", "Zynq-7035 UL Short-LDPC(128,64) NRZ-M (Soft-Diff)"),
        ("HW_DL_BPSK_NRZL_RS_CONV", "#DC2626", "s", "Zynq-7035 DL RS(255,223)+Viterbi (Full Frame)"),
    ]
    for key, color, marker, label in fec_hw_specs:
        pts = sorted(hil.get(key, []), key=lambda p: p["ebn0_db"])
        if not pts:
            continue
        xs = [p["ebn0_db"] for p in pts]
        ys = [max(p["fer"], 0.5 / max(1, p["sent"])) for p in pts]
        ax2.semilogy(xs, ys, color=color, marker=marker, ms=6.0, lw=2.0, label=label)

    if rtl_data and "curves" in rtl_data:
        rtl_overlay = [
            ("BCH_63_56",      "#2563EB", "RTL xsim BCH(63,56) (Codeblock FER)"),
            ("LDPC_128_64",    "#059669", "RTL xsim Short-LDPC(128,64) (Codeblock FER)"),
            ("CONCAT_RS_CONV", "#DC2626", "RTL xsim RS+Viterbi (Codeblock FER)"),
        ]
        for rkey, color, rlabel in rtl_overlay:
            rpts = sorted(rtl_data["curves"].get(rkey, []), key=lambda p: p["ebn0_db"])
            if not rpts:
                continue
            rxs = [p["ebn0_db"] for p in rpts if p.get("fer", 0.0) > 0.0]
            rys = [p["fer"] for p in rpts if p.get("fer", 0.0) > 0.0]
            if rxs:
                ax2.semilogy(rxs, rys, color=color, ls="--", lw=1.5, alpha=0.75, label=rlabel)

    ax2.set_title("Zynq-7035 Full-Loop Silicon vs RTL xsim FEC Waterfalls (FER)", fontsize=11.5, fontweight="bold")
    ax2.set_xlabel(r"Calibrated $E_b/N_0$ (dB)", fontsize=10.5)
    ax2.set_ylabel("Frame / Codeblock Error Rate (FER)", fontsize=10.5)
    ax2.set_xlim(0.0, 16.0)
    ax2.set_ylim(1e-4, 1.2)
    ax2.grid(True, which="both", ls=":", alpha=0.55)
    ax2.legend(fontsize=8.2, loc="lower left", framealpha=0.92)

    fig.suptitle("CCSDS-SAT-TTC-IP — Zynq-7035 Hardware Silicon vs RTL & AWGN Theory", fontsize=13, fontweight="bold")
    plt.tight_layout(rect=[0, 0, 1, 0.95])
    out_p5 = os.path.join(PLOTS_DIR, "05_hw_vs_rtl_vs_theory_overlay.png")
    fig.savefig(out_p5, dpi=160)
    plt.close(fig)
    print(f"  -> Saved Plot : {out_p5}")

    # ------------------------------------------------------------------
    # Plot 06: Real 2.2 GHz Cabled AD9361 RF Loopback Sensitivity Waterfall
    # ------------------------------------------------------------------
    if rf:
        fig, ax = plt.subplots(figsize=(9.5, 5.5), dpi=160)
        fig.patch.set_facecolor("white")
        rf_specs = [
            ("HW_RF_AD9361_BPSK_BCH",  "#2563EB", "o", "2.2 GHz AD9361 RF: UL BPSK + BCH(63,56)"),
            ("HW_RF_AD9361_BPSK_LDPC", "#059669", "D", "2.2 GHz AD9361 RF: UL BPSK + Short-LDPC(128,64)"),
            ("HW_RF_AD9361_QPSK_BCH",  "#D97706", "s", "2.2 GHz AD9361 RF: UL QPSK + BCH(63,56)"),
        ]
        for key, color, marker, label in rf_specs:
            pts = sorted(rf.get(key, []), key=lambda p: p["atten_db"])
            if not pts:
                continue
            xs = [p["atten_db"] + ext_atten_db for p in pts]
            ys = [max(p["fer"], 0.5 / max(1, p["sent"])) for p in pts]
            ax.semilogy(xs, ys, color=color, marker=marker, ms=6.0, lw=2.0, label=label)

        if ext_atten_db > 0.0:
            ax.set_title(
                f"CCSDS-SAT-TTC-IP — 2.2 GHz Cabled AD9361 RF Sensitivity Waterfall (+{ext_atten_db:.1f} dB Ext SMA)",
                fontsize=11.5, fontweight="bold"
            )
            ax.set_xlabel(
                f"Total RF Path Attenuation (dB)  [AD9361 TX Atten + {ext_atten_db:.1f} dB External SMA Stack]",
                fontsize=10.5
            )
        else:
            ax.set_title("CCSDS-SAT-TTC-IP — 2.2 GHz Cabled AD9361 RF Loopback Sensitivity Waterfall", fontsize=12, fontweight="bold")
            ax.set_xlabel("AD9361 TX Attenuation (dB)  [Higher = Weaker Received RF Signal]", fontsize=10.5)
        ax.set_ylabel("Measured Frame Error Rate (FER)", fontsize=10.5)
        ax.set_ylim(5e-3, 1.2)
        ax.grid(True, which="both", ls=":", alpha=0.55)
        ax.legend(fontsize=9.2, loc="upper left", framealpha=0.92)
        plt.tight_layout()
        out_p6 = os.path.join(PLOTS_DIR, "06_ad9361_rf_waterfall.png")
        fig.savefig(out_p6, dpi=160)
        plt.close(fig)
        print(f"  -> Saved Plot : {out_p6}")


def main() -> int:
    ap = argparse.ArgumentParser(description="Zynq-7035 + AD9361 Hardware Waterfall Benchmark Runner")
    ap.add_argument("--smoke", action="store_true", help="Fast ~15s board smoke check (20 HIL / 10 RF frames/pt)")
    ap.add_argument("--plot-only", action="store_true", help="Regenerate overlay PNGs from existing JSON results")
    ap.add_argument(
        "--ext-atten-db", type=float, default=None,
        help="External inline SMA attenuation in dB (e.g., 34 for 12+12+10 dB stack)"
    )
    args = ap.parse_args()

    if args.plot_only:
        if not os.path.exists(HW_JSON_PATH):
            print(f"[FAIL] {HW_JSON_PATH} not found. Run without --plot-only first.")
            return 1
        with open(HW_JSON_PATH, "r", encoding="utf-8") as f:
            hw_data = json.load(f)
        ext_db = args.ext_atten_db if args.ext_atten_db is not None else float(hw_data.get("ext_atten_db", 0.0))
        generate_overlay_plots(hw_data, ext_atten_db=ext_db)
        return 0

    xsdb_bin = find_xsdb()
    if not xsdb_bin:
        print("[FAIL] `xsdb` not found on PATH or standard Vivado/Vitis paths!")
        return 1

    tcl_script = os.path.join(REPO_ROOT, "scripts", "run_z7035_hw_ber_ps7.tcl")
    cmd = [xsdb_bin, tcl_script]
    if args.smoke:
        cmd.append("smoke")

    print(f"[HW_BENCH] Launching: {' '.join(cmd)}")
    t0 = time.time()
    proc = subprocess.Popen(
        cmd, cwd=REPO_ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1
    )
    lines: List[str] = []
    assert proc.stdout is not None
    for line in proc.stdout:
        sys.stdout.write(line)
        sys.stdout.flush()
        lines.append(line)
    rc = proc.wait()
    elapsed = time.time() - t0
    if rc != 0:
        print(f"[FAIL] xsdb exited with code {rc} after {elapsed:.1f}s")
        return rc

    data = parse_xsdb_output("".join(lines))
    ext_db = args.ext_atten_db if args.ext_atten_db is not None else 0.0
    data["elapsed_s"] = round(elapsed, 2)
    data["mode"] = "smoke" if args.smoke else "full"
    data["ext_atten_db"] = ext_db
    save_results(data)
    generate_overlay_plots(data, ext_atten_db=ext_db)

    n_hil = sum(len(v) for v in data["hil_curves"].values())
    n_rf = sum(len(v) for v in data["rf_curves"].values())
    print(f"\n[HW_BENCH PASS] Collected {n_hil} PL HIL points ({len(data['hil_curves'])} modes) + "
          f"{n_rf} AD9361 RF points ({len(data['rf_curves'])} modes) in {elapsed:.1f}s.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
