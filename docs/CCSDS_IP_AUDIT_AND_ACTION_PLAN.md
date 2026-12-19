# CCSDS-SAT-TTC-IP: Independent Critical Review Audit Log & Remediation Record (`v2.44.9`)

## 1. First Critical Review (14 Findings: `P0-1..P0-5`, `P1-1..P1-8`, `P2-1`) — 100% CLOSED & VERIFIED
All 14 items from the initial deep-dive RTL and verification audit were resolved and independently confirmed in the 2nd Critical Review:
- **`P0-1` (`ccsds_ul_short_ldpc_dec.sv`):** Replaced single-cycle combinational 64x128 Syndrome + Soft-OMS tree (350 logic levels, 3.26 MHz) with a 4-phase time-multiplexed 16-row/cycle architecture (11 logic levels, **110.22 MHz True Fmax**).
- **`P0-2` (`tb_stage10_full_matrix_link_stress.sv`):** Replaced uncorrupted `MATRIX-3` LDPC(128,64) smoke test with a 50-codeblock noisy Monte-Carlo sweep (1..3 bit flips + LLR noise, 50/50 converged, 0 bit errors).
- **`P0-3` (`tb_stage3_vertical_slice.sv` & `tb_stage4_multiprotocol.sv`):** Fixed 0-byte deadlock caused by `link_proto_override_en` overriding `REG_CTRL.proto_mode` and un-pulsed `request_next_frame` on `ccsds_vc_arbiter_mux`.
- **`P0-4` (`ccsds_cdc_fifo_ecc.sv`):** Replaced `mem = '{default: '0}` full-array clear on `rst_wr_n` with pointer-guarded uninitialized LUTRAM arrays so Vivado infers `RAM64M`/`RAM32M` primitives instead of discrete flip-flops.
- **`P0-5` (`ccsds_sat_ttc_top.sv`):** Replaced truncated 1-bit `s_axis_tx_pkt_tuser[0]` with full 64-bit `ccsds_tuser_t` and registered `tx_pkt_committed_q` to trigger `u_vc_arb.request_next_frame`.
- **`P1-1` (`ccsds_sdls_engine.sv`):** Synchronized `sdls_en_cfg`, `sdls_gcm_mode_cfg`, and `bc_require_sdls_cfg` into `clk_tx` via 2-FF `(* ASYNC_REG = "TRUE" *)` synchronizers and registered `tx_key_k0`.
- **`P1-2` (`ccsds_farm1_tmr.sv`):** Exposed `bc_require_sdls` at top level of `ccsds_sat_ttc_top.sv` and wired it into `u_farm1` and `u_sdls`.
- **`P1-3` (`ccsds_conv_viterbi_codec.sv`):** Upgraded ACS path metrics from 8-bit (`[7:0]`) to 10-bit (`[9:0]`) with per-symbol minimum-metric normalization across all 64 states.
- **`P1-4` (`ccsds_sat_ttc_top.sv`):** Added a 1-stage AXI4-Stream pipeline register slice (`rx_pipe_tdata_q`, `rx_pipe_tvalid_q`, `rx_pipe_tlast_q`) between `u_rx_commit_cdc_fifo` SECDED decode and `u_reassembler` (`clk_sys` True Fmax = **116.40 MHz**).
- **`P1-5` (`ccsds_phy_modem.sv`):** Exposed programmable `sym_rate_div_cfg` (`1..255`) for multi-rate symbol strobe generation (`120 Msps` down to sub-Msps).
- **`P1-6` (`ccsds_dl_rs255_223_dec.sv`):** Pipelined the Chien/Forney evaluation loop into 2 stages (`DEC_CHIEN` and `DEC_FORNEY`), cutting combinational GF(2^8) depth in half.
- **`P1-7` (`ccsds_sat_ttc_top.sv`):** Synchronized `clcw_scheduled_tc` and `plcw_scheduled_tc` from `clk_tc_safe` into `clk_sys` via toggle-handshake `(* ASYNC_REG = "TRUE" *)` CDC synchronizers.
- **`P1-8` (`Makefile`):** Added top-level `STAGE ?= 8` default and `sim-all` target running Stages 2..12 sequentially.
- **`P2-1` (`ccsds_cdc_fifo_ecc.sv`):** Replaced fixed 32-bit zero-extension warnings with `generate if (DATA_WIDTH >= 32) ... else ...` adaptation.

## 2. Second Critical Review Findings & Remediation (`v2.39.1`)

### Finding 1 (Critical CDC): Downlink TX Symbol (`clk_tx_sym`, 50 MHz) to PHY Modem (`clk_adc_iq`, 120 MHz) Crossing
- **Root Cause Identified in `vivado_cdc_role0.rpt`:** In `rtl/ccsds_sat_ttc_top.sv`, `m_axis_dl_cad_tvalid` and `m_axis_dl_cad_tdata` exiting `u_tx_hwm_cdc_fifo` on `clk_tx_sym` (50 MHz) were wired directly to `tx_phy_tvalid` and `tx_phy_tdata` on `u_phy_modem` (`clk_adc_iq`, 120 MHz), creating 2 `CDC-1 (Critical)` paths and 8 `CDC-15` paths.
- **Hardware Fix (`v2.39.1`):** Instantiated a dedicated dual-clock Gray-code SECDED CDC FIFO (`u_tx_phy_cdc_fifo`, `DEPTH_WORDS = 128`) with a 1-stage `clk_adc_iq` pipeline register, added 2-FF `ASYNC_REG` synchronizers for all cross-domain configuration and event pulses, and unified `g_ground_egse_endpoints` in `clk_sys`.

### Finding 2 (Physical Synthesis / Device Target & Modular Parameterization): 28,861 Slice LUTs vs. Target Device Capacity
- **Hardware & Script Fix (`v2.39.1`):** Added top-level compile-time parameters `ENABLE_SDLS` and `ENABLE_UL_LDPC` to `rtl/ccsds_sat_ttc_top.sv` (`8,332` LUTs compact build, `28,861` LUTs baseline flight build = `54.25%` of `xc7z020`, `16.79%` of `xc7z035`, `8.70%` of `xqrku060`).

## 3. Pre-Hardware Deployment Audit Upgrades (`v2.34.0`) — 100% CLOSED & VERIFIED
- **Upgrade 1 (`IQ_BUS_WIDTH = 16`):** AD9361 12-bit/16-bit I/Q bus adaptation.
- **Upgrade 2 (`u_rx_phy_cdc_fifo`):** Uplink Rx async CDC FIFO & 8-bit soft-LLR serializer.
- **Upgrade 3 (Reset Synchronizers):** Per-domain 2-FF `ASYNC_REG` reset bridges across all 4 clock domains.
- **Upgrade 4 (Runtime SDLS Provisioning):** CSR `0x28..0x50` master key & SA provisioning with 2-FF toggle-handshake CDC.
- **Upgrade 5 (`pps_1hz_in`):** Active 1-PPS OBT timebase with 100 MHz fallback divider.
- **Upgrade 6 (`tm_rand_en_cfg` & XDC):** Downlink CADU pseudo-randomizer and board XDC constraints.

## 4. Stage 11 Chip-to-Chip 16-Bit AD9361 RF Uplink CLTU & Downlink CADU Loopback (`v2.35.0`–`v2.35.2`)
- Added full Ground EGSE Uplink TC/CLTU framer and Downlink `0x1ACFFC1D` bit-sliding CADU ASM synchronizer, eliminated cyclic `TVALID`/`TREADY` deadlock in `u_egse_bch_enc`, and gated `u_short_ldpc_dec` abort pulses by `ul_ldpc_mode_en`.

## 5. Third Critical Review Audit & 34,560-Trial Stage 11 RF Matrix Sign-Off (`v2.36.0`–`v2.39.0`)
- Added `ccsds_ttc_hal_validate_config()` Blue Book compatibility gating in `sw/ccsds_ttc_hal.c`.
- Verified **`5,760 / 5,760`** bidirectional RF configurations and **`34,560 / 34,560` progressive Monte Carlo trials** (`P0..P5`, `39,306,240` I/Q samples, `23,040` pre-FEC errors -> `0` post-FEC errors, `BER = 0.0`, `FER = 0.0`).

## 6. Fourth Critical Review (`v2.38.0` Fresh Re-Audit Findings 1–4) — 100% CLOSED & VERIFIED (`v2.39.1`)
- Decoupled internal RF transmit path from external `m_axis_dl_cad_tready`, removed all combinational `TVALID`-on-`TREADY` dependencies (ARM IHI 0051A §2.2.1), clarified CDC port domain annotations, and updated `scripts/sync_from_gdrive.py`.

## 7. Fifth Independent Audit, Red-First Negative Verification & Stage 2 CDC Hardening (`v2.43.75`–`v2.43.77`)
- **Red-First Negative Audit (`v2.43.75`, `tb/tb_negative_audit.sv`):** Proven 0/6 pre-fix -> **6/6 PASS** post-fix (1024-chip integrate-and-dump PN ranging, FOP-1 modular window guard & lockout halt, explicit LDPC(512,256) abort, and ungated FARM-1/HCPD/SDLS `CMD_LOSS` recovery watchdog + CSR `0x68` anti-replay readback).
- **CDC Bit-Tearing & 64-SA Provisioning (`v2.43.76`–`v2.43.77`):** Closed-loop 4-phase toggle-handshake snapshots for `sa_rd_seq`, HIL telemetry, and LVDS counters; 2-FF `ASYNC_REG` on `spi_miso`; full 6-bit (`0..63`) 64-SA provisioning FIFO.

## 8. Phase 5–8 Full Top-Level Integration, Stage 2 Timing/CDC Closure & Sixth Audit (`v2.44.0`–`v2.44.8`) — 100% CLOSED & VERIFIED
- **Phase 5–8 Top-Level Integration (`v2.44.0`):** Integrated Phase 5 PHY digital AGC & PCM/PM CSRs (`0x6C/0x70`), Phase 2 punctured convolutional CSRs, Phase 8 Proximity-1 session/COP-P engine (`0x6C..0x78`), Phase 4 FOP-1 BC directives, Phase 6 EGSE UL `LDPC(128,64)` & `LDPC(512,256)` encoder, and Phase 7 EGSE DL `AR4JA LDPC` & `16-state Turbo` decoders; cleared all top-level `VRFC 10-3645` warnings.
- **UG901 Synchronous BRAM Refactor (`v2.44.2`):** Refactored `AR4JA LDPC` (`lv_mem`, `edge_mem`) and `16-state Turbo` (`u_mem`, `sys_mem`, `par_mem`, `ext_mem`, `alpha_mem`, `dec_mem`) to canonical UG901 synchronous BRAM blocks, resolving Vivado `Synth 8-3391`.
- **Clean XDC Constraints (`v2.44.3`):** Removed unsupported Tcl `if` blocks from `constraints/adrv9361_z7035_bob_stage2_lvds.xdc`, eliminating `Designutils 20-1307` critical warnings.
- **Stage 2 Zynq-7035 100/120/250 MHz Timing & CDC Closure (`v2.44.4`–`v2.44.5`):**
  - Added 1-entry registered FWFT output stage in `rtl/ccsds_cdc_fifo_ecc.sv` (eliminating all `CDC-1`, all FIFO `CDC-13`, and `TIMING-9`).
  - Pipelined `ccsds_dl_ar4ja_ldpc.sv` check-node update into 3 stages (`DEC_ROW_COMP1/2/3`, balanced binary min1/min2 tree, cutting 26 logic levels to <=11) and `ccsds_dl_turbo_codec.sv` BCJR ACS/Norm/WB + `ab_ref_q` normalization stage.
  - Added 3-stage pipelined Phase 5 digital AGC loop in `rtl/ccsds_phy_modem.sv`, 2-FF `ASYNC_REG` on `ul_frame_crc_ok`, and registered AXI4-Lite `ARADDR` in `ad9361_lvds_if_bridge.v`.
- **Sixth Independent Re-Review Closure (`v2.44.6`–`v2.44.8`):**
  - Upgraded `FARM-1` & `HCPD` command-loss watchdog to 48-bit counter with flight-safe 24-hour default (`48'd1_382_400_000_000` @ 16 MHz), exposed `CMD_LOSS_CYCLES` at `ccsds_sat_ttc_top`, and wired `cmd_loss_recovery_out` via 2-FF CDC to `CSR 0x60[18]` & HAL.
  - Enforced Proximity-1 SCID filtering (`cfg_local_scid`/`cfg_remote_scid`), consumed early `s_axis_tlast` zero-padding in Turbo/LDPC encoders and `uslp_vcf_cnt_len_cfg` in USLP framer, and added Rule 7 unused-input port sweep to `scripts/sv_rtl_audit.py` (**`60/60` PASS**).
  - Enforced per-mode ASM `hamming_thresh` (1-bit cap on 16-bit CLTU `0xEB90` per CCSDS 231.0-B-4, 3-bit on 64-bit UL-LDPC) and unified single-source-of-truth `step_crc16`/`step_crc32` in `rtl/ccsds_pkg.sv`.
- **Routed Vivado `2026.1.1` Sign-Off (`v2.44.8`, `xc7z035ifbg676-2L`, `Fri Dec 18 07:38:05 2026`):**
  - **`WNS = +0.316 ns`** (`0 / 168,082` failing), **`WHS = +0.029 ns`** (`0 / 166,655` failing), **`WPWS = +1.600 ns`** (`0 / 57,921` failing), **`0` Methodology Critical Warnings**, **`0` `CDC-1`**, **`0` `TIMING-9`/`24`/`47`**, `106,702` LUTs (`62.07%`), `55,284` FFs (`16.08%`, `0` latches), `29.5` BRAM (`5.90%`), `54` DSP (`6.00%`), `0` black boxes.

## 9. Stage 2A, Stage 2C & Stage 3 Real-Silicon Sign-Off (`v2.44.8`–`v2.44.9`, December 19, 2026) — 100% PASSED
- **Stage 2A (Digital BIST, RF disconnected):** Verified `v2.44.8` bitstream via internal FPGA loopback (`fpga_io_loopback_en=1`) and physical AD9361 LVDS DDR Digital BIST (`0x3F5=0x01`, `0x006/0x007=0x0F`, `mode=0`) bit-exact on UL Ch1 (`RDFO=4`, `CLCW=0x01040002`, `FAULT=0`) and DL Ch2 (`TX=512`, `RX=544`, `4/4` `SAT_TLM_OK`).
- **Stage 2C 9-Case S-Band 2200.00 MHz RF Matrix (`34 dB` pad):** **9 / 9 PASSED** (`EDAC=0x0000`).
- **Stage 2C 21-Case Bare-Metal PS7 ARM Cortex-A9 C11 HAL (`24 dB` pad):** **21 / 21 PASSED** (`EDAC=0x00000000`), including Proximity-1, COP-1 Go-Back-N, and Case 21 PL HIL Orbital Doppler/Rician/Fade.
- **Stage 3 (`v2.44.9`) S-Band RF Characterization Fix & Sign-Off (`sw/z7035_stage3_char_test.c`, `10 dB` pad, `SQ=118 LSB`):**
  - Added automatic `single_cable_ch_swap` detection, 10 dB pad-safe `TX_Atten=40 qdB` (`10 dB` internal) & `60 LSB` squelch floor, and D2 LOS `V(S)`/`V(R)` resync.
  - **Part C:** **20 / 20 passed** across all 8 steps (`30.00–89.00 dB` internal = `40–99 dB` total path loss).
  - **Part D:** `D1` **20/20** noise-only rejection, `D2` **PASS** (`CLCW 0x0108000D -> 0x0108C00D`, `MON 0x00030000 -> 0x00000000`), `D3` **19/20** S-curve Doppler ramp, `D4` **358** live RS(255,223) corrections on `CSR 0x60`.
  - **Part B:** All 6 calibrated HIL FER waterfalls hit **200/200 (`FER = 0.000`)** at high SNR (`Short-LDPC(128,64)` holding `198/200` at `Es/N0 = 3.16 dB`).
  - **Part A:** `±40 kHz` **20/20**, `-60 kHz` **0/20 (`FLL=0`) -> 20/20 (`FLL=1`)** across 16B/32B/64B preambles, `-90 kHz` `15/20`, linear NCO tracking verified out to `±150 kHz`.
