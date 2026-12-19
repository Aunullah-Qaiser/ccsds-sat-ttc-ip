#!/usr/bin/env python3
import glob
import os
import shutil
import subprocess
import sys

RTL_FILES = [
    "rtl/ccsds_pkg.sv",
    "rtl/ccsds_crc_universal.sv",
    "rtl/ccsds_lfsr_scrambler.sv",
    "rtl/ccsds_cdc_fifo_ecc.sv",
    "rtl/ccsds_gf256_math.sv",
    "rtl/ccsds_asm_correlator.sv",
    "rtl/ccsds_bch6356_enc.sv",
    "rtl/ccsds_bch6356_dec.sv",
    "rtl/ccsds_conv_viterbi_codec.sv",
    "rtl/ccsds_dl_rs255_223_enc.sv",
    "rtl/ccsds_dl_rs255_223_dec.sv",
    "rtl/ccsds_dl_turbo_ldpc_enc.sv",
    "rtl/ccsds_ul_short_ldpc_dec.sv",
    "rtl/ccsds_farm1_tmr.sv",
    "rtl/ccsds_fop1_engine.sv",
    "rtl/ccsds_hcpd_ctrl.sv",
    "rtl/ccsds_pn_ranging.sv",
    "rtl/ccsds_phy_modem.sv",
    "rtl/ccsds_pkt_reassembler.sv",
    "rtl/ccsds_prox1_plcw_ctrl.sv",
    "rtl/ccsds_sdls_engine.sv",
    "rtl/ccsds_tc_cltu_framer.sv",
    "rtl/ccsds_tc_uslp_deframer.sv",
    "rtl/ccsds_tm_aos_deframer.sv",
    "rtl/ccsds_tm_aos_uslp_framer.sv",
    "rtl/ccsds_vc_arbiter_mux.sv",
    "rtl/ccsds_axi_lite_csr.sv",
    "rtl/ccsds_sat_ttc_top.sv",
    "rtl/ccsds_channel_impairment_model.sv",
    "rtl/ccsds_space_flight_channel_model.sv",
]


def find_vivado_bin():
    exe_name = "xvlog.bat" if os.name == "nt" else "xvlog"
    found = shutil.which(exe_name) or shutil.which("xvlog")
    if found:
        return os.path.dirname(found)

    candidates = []
    if os.environ.get("XILINX_VIVADO"):
        candidates.append(os.path.join(os.environ["XILINX_VIVADO"], "bin"))
    for root in ("C:/AMDDesignTools", "D:/AMDDesignTools", "C:/Xilinx", "D:/Xilinx", "E:/Xilinx"):
        candidates.extend(sorted(glob.glob(f"{root}/*/Vivado/bin"), reverse=True))
        candidates.extend(sorted(glob.glob(f"{root}/Vivado/*/bin"), reverse=True))
    for bin_dir in candidates:
        if os.path.isfile(os.path.join(bin_dir, exe_name)) or os.path.isfile(os.path.join(bin_dir, "xvlog")):
            return bin_dir
    return None


def run_cmd(cmd, env):
    print("+", " ".join(cmd))
    res = subprocess.run(cmd, shell=(os.name == "nt"), env=env, capture_output=True, text=True)
    if res.stdout:
        print(res.stdout, end="")
    if res.stderr:
        print(res.stderr, end="", file=sys.stderr)
    combined = (res.stdout or "") + "\n" + (res.stderr or "")
    if res.returncode != 0 or any(tok in combined for tok in ("Fatal:", "ERROR:", "FAIL:")):
        sys.exit(res.returncode if res.returncode != 0 else 1)


def main():
    env = os.environ.copy()
    vivado_bin = find_vivado_bin()
    if not vivado_bin:
        print("ERROR: Could not find Vivado xvlog on PATH or in C:/AMDDesignTools or C:/Xilinx.", file=sys.stderr)
        print("       Run from Vivado Command Prompt or add Vivado/bin to PATH.", file=sys.stderr)
        sys.exit(1)

    env["PATH"] = vivado_bin + os.pathsep + env.get("PATH", "")
    print(f"[INFO] Using Vivado bin: {vivado_bin}")

    xvlog = "xvlog.bat" if os.name == "nt" else "xvlog"
    xelab = "xelab.bat" if os.name == "nt" else "xelab"
    xsim  = "xsim.bat"  if os.name == "nt" else "xsim"

    print("=== 1. Simulating AD9361 LVDS Bridge (Adaptive Squelch + Hangover) ===")
    run_cmd([xvlog, "--sv", "rtl/ccsds_pkg.sv", "rtl/ccsds_space_flight_channel_model.sv", "board_support/adrv9361_z7035/ad9361_lvds_if_bridge.v", "tb/tb_ad9361_lvds_if_bridge.sv"], env)
    run_cmd([xelab, "-debug", "typical", "tb_ad9361_lvds_if_bridge", "-s", "sim_bridge"], env)
    run_cmd([xsim, "sim_bridge", "-runall"], env)

    print("\n=== 2. Simulating Stage 2C (Configurable 16B TC/TM Preambles + 4-SPS SRRC + Gardner TED + USLP) ===")
    run_cmd([xvlog, "--sv", "-i", "rtl"] + RTL_FILES + ["tb/tb_stage2c_preambles_4sps.sv"], env)
    run_cmd([xelab, "-debug", "typical", "tb_stage2c_preambles_4sps", "-s", "sim_stage2c"], env)
    run_cmd([xsim, "sim_stage2c", "-runall"], env)
    print("\n=== ALL STAGE 2C SIMULATIONS PASSED ===")


if __name__ == "__main__":
    main()
