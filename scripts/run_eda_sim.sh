#!/usr/bin/env bash
# ==============================================================================
# File Name   : run_eda_sim.sh
# Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
# Version     : v2.31.0 (Supports STAGE 2..12 + Space Flight Channel Loopback)
# Description : Unified RTL Simulator Runner for Verilator, Icarus Verilog,
#               Xilinx Vivado (xsim), and Siemens QuestaSim.
# ==============================================================================
set -euo pipefail

SIM="${1:-auto}"
STAGE="${2:-12}"

RTL_SRCS=(
  rtl/ccsds_pkg.sv
  rtl/ccsds_crc_universal.sv
  rtl/ccsds_lfsr_scrambler.sv
  rtl/ccsds_cdc_fifo_ecc.sv
  rtl/ccsds_gf256_math.sv
  rtl/ccsds_asm_correlator.sv
  rtl/ccsds_bch6356_dec.sv
  rtl/ccsds_farm1_tmr.sv
  rtl/ccsds_vc_arbiter_mux.sv
  rtl/ccsds_dl_rs255_223_enc.sv
  rtl/ccsds_tc_uslp_deframer.sv
  rtl/ccsds_tm_aos_uslp_framer.sv
  rtl/ccsds_pkt_reassembler.sv
  rtl/ccsds_prox1_plcw_ctrl.sv
  rtl/ccsds_axi_lite_csr.sv
  rtl/ccsds_conv_viterbi_codec.sv
  rtl/ccsds_ul_short_ldpc_dec.sv
  rtl/ccsds_ul_short_ldpc_enc.sv
  rtl/ccsds_dl_ar4ja_ldpc.sv
  rtl/ccsds_dl_turbo_codec.sv
  rtl/ccsds_dl_turbo_ldpc_enc.sv
  rtl/ccsds_prox1_session_copp.sv
  rtl/ccsds_hcpd_ctrl.sv
  rtl/ccsds_sdls_engine.sv
  rtl/ccsds_pn_ranging.sv
  rtl/ccsds_phy_modem.sv
  rtl/ccsds_bch6356_enc.sv
  rtl/ccsds_tc_cltu_framer.sv
  rtl/ccsds_fop1_engine.sv
  rtl/ccsds_tm_aos_deframer.sv
  rtl/ccsds_dl_rs255_223_dec.sv
  rtl/ccsds_channel_impairment_model.sv
  rtl/ccsds_space_flight_channel_model.sv
  rtl/ccsds_sat_ttc_top.sv
)

case "${STAGE}" in
  2)  TB_TOP="tb_stage2_primitives";                     TB_SRC="tb/tb_stage2_primitives.sv" ;;
  3)  TB_TOP="tb_stage3_vertical_slice";                 TB_SRC="tb/tb_stage3_vertical_slice.sv" ;;
  4)  TB_TOP="tb_stage4_multiprotocol";                  TB_SRC="tb/tb_stage4_multiprotocol.sv" ;;
  5)  TB_TOP="tb_stage5_fec_hcpd";                       TB_SRC="tb/tb_stage5_fec_hcpd.sv" ;;
  6)  TB_TOP="tb_stage6_full_system";                    TB_SRC="tb/tb_stage6_full_system.sv" ;;
  7)  TB_TOP="tb_stage7_hw_egse_loopback";               TB_SRC="tb/tb_stage7_hw_egse_loopback.sv" ;;
  8)  TB_TOP="tb_stage8_all_protocols_channel_loopback"; TB_SRC="tb/tb_stage8_all_protocols_channel_loopback.sv" ;;
  9)  TB_TOP="tb_stage9_external_ref_check";             TB_SRC="tb/tb_stage9_external_ref_check.sv" ;;
  10) TB_TOP="tb_stage10_full_matrix_link_stress";       TB_SRC="tb/tb_stage10_full_matrix_link_stress.sv" ;;
  11) TB_TOP="tb_stage11_top_to_top_rf_link";            TB_SRC="tb/tb_stage11_top_to_top_rf_link.sv" ;;
  12) TB_TOP="tb_stage12_space_channel_loopback";        TB_SRC="tb/tb_stage12_space_channel_loopback.sv" ;;
  neg|tb_negative_audit) TB_TOP="tb_negative_audit";     TB_SRC="tb/tb_negative_audit.sv" ;;
  *) echo "Unknown STAGE=${STAGE} (expected 2..12 or neg/tb_negative_audit)"; exit 1 ;;
esac

mkdir -p sim_waves

if [[ "${STAGE}" == "9" ]]; then
  echo "[CCSDS-SIM] Generating Stage 9 external reference vectors via spacepackets-py / cryptography..."
  python3 scripts/run_external_ref_check.py --generate
fi

if [[ "${SIM}" == "auto" ]]; then
  if command -v verilator >/dev/null 2>&1; then
    SIM="verilator"
  elif command -v xvlog >/dev/null 2>&1 || command -v xvlog.bat >/dev/null 2>&1; then
    SIM="xsim"
  elif command -v vlog >/dev/null 2>&1; then
    SIM="questa"
  elif command -v iverilog >/dev/null 2>&1; then
    SIM="icarus"
  else
    echo "[CCSDS-SIM ERROR] No SystemVerilog simulator (verilator, xsim, questa, icarus) found in PATH!"
    exit 1
  fi
fi

echo "[CCSDS-SIM] Selected Simulator: ${SIM} | Target Testbench: ${TB_TOP}"

case "${SIM}" in
  verilator)
    verilator --binary --timing --trace --assert -Irtl \
      -Wno-TIMESCALEMOD -Wno-BLKSEQ -Wno-UNUSED -Wno-UNDRIVEN -Wno-UNOPTFLAT \
      -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-CASEINCOMPLETE -Wno-PINCONNECTEMPTY \
      --top-module "${TB_TOP}" "${RTL_SRCS[@]}" "${TB_SRC}"
    "./obj_dir/V${TB_TOP}" | tee "sim_waves/${TB_TOP}_sim.log"
    if grep -Eq "Fatal:|%Error|ERROR:|\[FAIL\]|\[NEG-AUDIT\] FAIL" "sim_waves/${TB_TOP}_sim.log"; then
      echo "[CCSDS-SIM FAIL] Simulation reported Fatal/Error/FAIL in ${TB_TOP}"
      exit 1
    fi
    ;;
  xsim)
    XVLOG_PATH="$(command -v xvlog || true)"
    if [[ -n "${WSL_DISTRO_NAME:-}" ]] || [[ "${XVLOG_PATH}" == /mnt/* ]] || command -v xvlog.bat >/dev/null 2>&1; then
      echo "[CCSDS-SIM] Detected Windows Vivado installation; invoking xvlog.bat / xelab.bat / xsim.bat via cmd.exe..."
      cmd.exe /c "xvlog.bat -sv -i rtl ${RTL_SRCS[*]} ${TB_SRC}"
      cmd.exe /c "xelab.bat -timescale 1ns/1ps -debug typical ${TB_TOP} -s ${TB_TOP}_sim"
      cmd.exe /c "xsim.bat ${TB_TOP}_sim -R" | tee "sim_waves/${TB_TOP}_sim.log"
    else
      xvlog -sv -i rtl "${RTL_SRCS[@]}" "${TB_SRC}"
      xelab -timescale 1ns/1ps -debug typical "${TB_TOP}" -s "${TB_TOP}_sim"
      xsim "${TB_TOP}_sim" -R | tee "sim_waves/${TB_TOP}_sim.log"
    fi
    if grep -Eq "Fatal:|ERROR:|\[FAIL\]|\[NEG-AUDIT\] FAIL" "sim_waves/${TB_TOP}_sim.log"; then
      echo "[CCSDS-SIM FAIL] Vivado xsim reported Fatal/ERROR/FAIL in ${TB_TOP}"
      exit 1
    fi
    ;;
  questa)
    vlib work
    vlog -sv +incdir+rtl "${RTL_SRCS[@]}" "${TB_SRC}"
    vsim -c -do "run -all; quit -f" "work.${TB_TOP}" | tee "sim_waves/${TB_TOP}_sim.log"
    if grep -Eq "Fatal:|\\*\\* Error:|ERROR:|\\[FAIL\\]|\\[NEG-AUDIT\\] FAIL" "sim_waves/${TB_TOP}_sim.log"; then
      exit 1
    fi
    ;;
  icarus)
    iverilog -g2012 -I rtl -s "${TB_TOP}" -o "obj_${TB_TOP}.vvp" "${RTL_SRCS[@]}" "${TB_SRC}"
    vvp "obj_${TB_TOP}.vvp" | tee "sim_waves/${TB_TOP}_sim.log"
    if grep -Eq "Fatal:|ERROR:|\[FAIL\]|\[NEG-AUDIT\] FAIL" "sim_waves/${TB_TOP}_sim.log"; then
      exit 1
    fi
    ;;
  *)
    echo "Unknown SIM=${SIM} (expected verilator, xsim, questa, icarus)"
    exit 1
    ;;
esac

if [[ "${STAGE}" == "8" ]]; then
  echo "[CCSDS-SIM] Verifying real simulator-dumped VCD (sim_waves/stage8_xsim_rtl.vcd)..."
  python3 scripts/vcd_waveform_matcher.py --rtl-vcd sim_waves/stage8_xsim_rtl.vcd
fi

if [[ "${STAGE}" == "9" ]]; then
  echo "[CCSDS-SIM] Verifying RTL output hex dumps against external spacepackets-py and AESGCM..."
  python3 scripts/run_external_ref_check.py --verify
fi
