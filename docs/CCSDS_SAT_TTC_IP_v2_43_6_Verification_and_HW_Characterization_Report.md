# CCSDS-SAT-TTC-IP (`v2.43.6`): Verification & Hardware Characterization Report

**Document Scope:** End-to-end verification sign-off covering Stage 3 hardware characterization on `ADRV9361-Z7035` (`xc7z035ifbg676-2L`) + `ADRV1CRR-BOB`, full Vivado 2026.1.1 `xsim` simulation regression across Stages 1–12 and Stage 2C, `v2.43.3`–`v2.43.6` root-cause RTL remediation, and Static Timing Analysis (STA) margin baseline.

**Release Baseline:** `v2.43.6` (`sync_seq: 185`, 44/44 SystemVerilog files passing `sv_rtl_audit.py` with 0 errors and 0 warnings)

**Date:** December 5, 2026

## 1. Executive Summary

`CCSDS-SAT-TTC-IP` (`v2.43.6`) has achieved **100% pass sign-off** across the entire RTL simulation regression suite (Stages 1–12 and Stage 2C in Vivado 2026.1.1 `xsim`) and **full-green Stage 3 hardware characterization** on the `ADRV9361-Z7035` (`xc7z035ifbg676-2L`) RF SoC platform (`v2.43.1` hardware bitstream, `6.00 MSPS` / `1.50 MSym/s`, `SQ = 320 LSB`, 200 frames per operating point).

| Verification Pillar | Scope & Platform | Measured Outcome | Status | 
| ----- | ----- | ----- | ----- | 
| Static RTL Audit | 44 SystemVerilog RTL & TB files (`sv_rtl_audit.py`) | 44/44 passed, 0 errors, 0 warnings | **PASS** | 
| Simulation Stages 1–12 + 2C | Vivado 2026.1.1 `xsim` (full protocol, FEC, SDLS, SEU, RF channel) | 100% pass, 0 post-FEC bit errors | **PASS** | 
| Stage 11 RF Matrix (`v2.43.6`) | 5,760 bidirectional RF configs (11,520 packets, 8-thread `xsim`) | 5,760/5,760 (3,840 pre-FEC → 0 post-FEC) | **PASS** | 
| Stage 11 Progressive History (`v2.39.1`) | 5,760 configs × 6 profiles = 34,560 trials (69,120 packets) | 34,560/34,560 (23,040 pre-FEC → 0 post-FEC) | **PASS** | 
| Stage 3 Hardware (Parts A–D) | `ADRV9361-Z7035` + `ADRV1CRR-BOB` (200 frames/pt) | All 6 HIL modes, ±120 kHz CFO, D1–D4 green | **PASS** | 
| OOC True-Fmax STA (`ROLE_MODE=0`) | 4 clock domains (`clk_sys`, `clk_adc_iq`, `clk_tx_sym`, `clk_tc_safe`) | 203.38–271.74 MHz (117%–1171% headroom) | **PASS** | 

## 2. Stage 3 Hardware Characterization (`ADRV9361-Z7035` + `ADRV1CRR-BOB`)

Hardware validation was executed on the `xc7z035ifbg676-2L` Zynq-7035 SoC coupled with the AD9361 RF agile transceiver at `6.00 MSPS` (`1.50 MSym/s` at 4-SPS SRRC, squelch threshold `SQ = 320 LSB`, 200 frames per operating point). Three hardware-verified AXI4-Lite observability and control registers support live telemetry: `CSR 0x5C` (`REG_RX_FREQ_INIT_CFG`), `CSR 0x60` (`REG_RS_EDAC_MON` with live lock flags), and `CSR 0x64` (`REG_RX_FREQ_EST_MON` latched Q16 CFO estimate).

### Part A — Asynchronous TX–RX RFPLL CFO Sweep & NCO Tracking (`CSR 0x64`)

With independent TX and RX RFPLL frequency offsets swept across `±150 kHz`, enabling the FLL-assisted Costas loop (`FLL = 1`) achieved **19–20/20 frame closure out to `±120 kHz`** (`8.0% R_sym`, exceeding 2× worst-case LEO S-Band Doppler). Live readback of `CSR 0x64` (`REG_RX_FREQ_EST_MON`) confirmed linear physical NCO tracking across the full `±150 kHz` span:

| Applied RFPLL Offset | Measured `CSR 0x64` Tracked Estimate | Raw Q16 Register Value | Operational Lock Band | 
| ----- | ----- | ----- | ----- | 
| `-150.0 kHz` | `+140.2 kHz` | `q16 = +6125` | Linear tracking verified across `±150 kHz` | 
| `±120.0 kHz` | Linear `-CFO` lock | Tracked | **19–20/20 frames** (`8.0% R_sym`, >2× LEO S-Band) | 
| `+150.0 kHz` | `-153.2 kHz` | `q16 = -6692` | Linear tracking verified across `±150 kHz` | 

### Part B — Unclipped PL HIL Sensitivity Across All 6 Waveform & FEC Modes

All six hardware-in-the-loop (HIL) waveform and forward-error-correction modes achieved **200/200 (100.0%)** frame closure without ADC/DAC clipping at `6.00 MSPS`:

| Hardware Mode | Link Direction & Coding | 200/200 Closure Point | Near-Threshold Point | Status | 
| ----- | ----- | ----- | ----- | ----- | 
| UL BPSK + BCH | Uplink, NRZ-L, BCH(63,56) | `>= 5.71 dB` | — | **PASS** | 
| UL BPSK + Short-LDPC | Uplink, NRZ-L, LDPC(128,64) | `>= 6.18 dB` | — | **PASS** | 
| UL QPSK + BCH | Uplink, 2-bit/sym, BCH(63,56) | `>= 7.34 dB` | — | **PASS** | 
| UL BPSK NRZ-M + BCH | Uplink, differential NRZ-M, BCH(63,56) | `>= 7.57 dB` | — | **PASS** | 
| UL OQPSK + BCH | Uplink, `Ts/2` staggered, BCH(63,56) | `>= 9.31 dB` | `198/200` at `7.43 dB` | **PASS** | 
| DL BPSK + RS + Viterbi | Downlink, RS(255,223) + Conv K=7 | `>= 15.05 dB` | `199/200` at `13.17 dB` | **PASS** | 

### Parts C & D — RF Dynamic Range, Lock Stability, Doppler Ramp & RS EDAC

| Subtest | Stimulus / Operating Condition | Measured Hardware Result | Status | 
| ----- | ----- | ----- | ----- | 
| **Part C** (TX Attenuation) | AD9361 TX attenuation `30.00–89.00 dB` | `20/20` (`45.00–89.00 dB`); `19/20` at `30.00 dB` | **PASS** | 
| **D1** (Noise-Only Rejection) | Live AWGN (`sigma = 255`, no carrier) | `20/20` false-lock rejections | **PASS** | 
| **D2** (Live LOS De-Assert) | RF carrier drop during active link | `CLCW 0x0108003D → 0x0118C000`, `MON 0x00030000 → 0x00000000` | **PASS** | 
| **D3** (S-Curve Doppler Ramp) | Dynamic orbital S-curve pass | `19/20` frame closure | **PASS** | 
| **D4** (EGSE RS EDAC Monitor) | Live corrupted RS(255,223) downlink | `CSR 0x60` reported **376** corrected RS symbols | **PASS** | 

## 3. Full Simulation Regression Sign-Off (`v2.43.6`, Vivado 2026.1.1 `xsim`)

Every simulation stage from unit primitives through full top-to-top chip RF matrix stress passed with zero errors on `v2.43.6` (`sync_seq: 185`).

| Stage | Testbench / Runner | Verification Coverage | Outcome | 
| ----- | ----- | ----- | ----- | 
| **Stages 1–6** | `run_regression_suite.py --stage 6` | Primitives, vertical slice, multiprotocol, FEC/HCPD, full system (`44/44` audit) | **PASS** | 
| **Stage 7** | `tb_stage7_hw_egse_loopback` | Hardware EGSE full-duplex loopback | **PASS** | 
| **Stage 8** | `tb_stage8_all_protocols_channel_loopback` | TM/AOS/Prox-1/USLP channel loopback + `vcd_waveform_matcher.py` | **PASS** | 
| **Stage 9** | `tb_stage9_external_ref_check` | All 7 external-ref checks: CLTU/BCH, USLP, TM+RS, AES-128-CTR, RS(255,223) `t=16`, LDPC(128,64), AES-128-GCM GHASH | **PASS** | 
| **Stage 10** | `tb_stage10_full_matrix_link_stress` | 12 PHY modes, 48 4-SPS Gardner configs, `±640` CFO FLL-Costas, Viterbi+RS, AOS FHEC + Turbo/LDPC, AES-CTR/GCM + COP-1 Go-Back-N, SEU storm | **PASS** | 
| **Stage 11** | `run_stage11_matrix_parallel.py --threads 8` | **5,760/5,760** bidirectional RF configs (11,520 packets, 3,840 pre-FEC → 0 post-FEC, `194.96 s`) | **PASS** | 
| **Stage 12** | `tb_stage12_space_channel_loopback` | 28 multi-rate/4-SPS configs, S/X/Ka turnaround + S-curve Doppler, T4B/T2B PN ranging, 5 protocols, Rician fade COP-1 recovery, emergency HCPD (`2,800` UL / `3,568` DL IQ) | **PASS** | 
| **Stage 2C** | `run_stage2c_sim.py` | AD9361 LVDS DDR bridge (6 subtests) + 9 4-SPS SRRC/Gardner/USLP/Bi-Phi-L/SDLS/COP-1 subtests | **PASS** | 

### Stage 11 Multi-Profile RF Matrix Depth

The `v2.43.6` 8-thread auto-impairment verification run (`194.96 s`) passed all **5,760/5,760** valid CCSDS RF configurations (`960/960` in each of the 6 profiles: `P0_CLEAN_REF`, `P1_OAT_AWGN_FEC`, `P2_OAT_DOPPLER_PN`, `P3_OAT_DELAY_MP`, `P4_OAT_RF_ANALOG`, `P5_COMBINED_MC`) with `0` post-FEC bit errors (`BER = 0.0`, `FER = 0.0`). In the full 6-profile progressive Monte Carlo archive (`reports/stage11_rf_matrix_coverage.json`), all **34,560/34,560** bidirectional trials (`69,120` RF packets, `39,306,240` 16-bit I/Q samples) corrected **23,040** injected pre-FEC channel errors to **0** post-FEC bit errors.

## 4. Root-Cause RTL & Testbench Remediation (`v2.43.3`–`v2.43.6`)

Four genuine hardware and verification defects surfaced during the full regression push and were resolved at the root cause without workarounds:

1. **Independent I/Q Burst-Error Rail Inversion (`v2.43.3`, `rtl/ccsds_space_flight_channel_model.sv` & `tb_stage11_top_to_top_rf_link.sv`)**: Split `s1_ph_inv_q`/`s2_ph_inv_q` into independent I and Q rail inverters (`s*_ph_inv_i_q`, `s*_ph_inv_q_q`), adding single-rail masks `8'hA1` (I-only) and `8'hA2` (Q-only) alongside `8'hA5` (I+Q). Scaled Stage 11 expected I/Q sample budgets by `iq_per_byte` (`4` for QPSK/OQPSK; `8` for BPSK/PCM-PM), resolving all QPSK/OQPSK Stage 11 failures.

2. **AXI4-Stream Backpressure Propagation (`v2.43.4`, `rtl/ccsds_tc_uslp_deframer.sv`)**: Replaced unconditional `s_axis_tready = 1'b1` with `s_axis_tready = (!m_axis_tvalid) || m_axis_tready` so direct deframer-to-reassembler connections never overwrite `m_axis_tdata` during `REASM_EMIT_HDR_1_5`.

3. **4-SPS Gardner Strobe Wrap & Preamble Monotonicity (`v2.43.4`–`v2.43.5`, `rtl/ccsds_phy_modem.sv`)**:

   * Added 1-bit `gardner_skip_strobe_q` to suppress a duplicate `mf_phase_q == 0` strobe when `gardner_phase_q` wraps from `!= 2'd3` into `2'd3` at `mf_phase_q == 3` (fixed the 1-bit right-shift on `tau = 3`).

   * Added 3-bit monotonic preamble-byte counter `gardner_pre_emitted_q` (reset on `!rst_n` and `mode_changed` alongside `gardner_skip_strobe_q`) so mid-preamble `0 → 2` phase transitions under CFO cannot emit a duplicate OQPSK/QPSK preamble byte (`0xDD` shifting into `rx_buf[4]`).

4. **Pipelined RS(255,223) & GHASH Handshake Synchronization (`v2.43.5`–`v2.43.6`, `tb_stage9_external_ref_check.sv` & `tb_stage10_full_matrix_link_stress.sv`)**: Replaced legacy hardcoded `repeat (60)` / `repeat (65)` waits with bounded handshakes on `rs_cw_done_pulse` (matching the pipelined 112–116 clock BM/Omega/Chien latency of `ccsds_dl_rs255_223_dec`) and increased AES-128-GCM settle margins from 120 to 256 clocks for the 4-bit/clk GHASH engine.

## 5. Static Timing Analysis (STA), Resource Utilization & Timing Margin Roadmap

### Two-Pass OOC True-Fmax Baseline (`ROLE_MODE = 0`, `ENABLE_SDLS = 1`, `ENABLE_UL_LDPC = 1`)

From `reports/kintex_ultrascale_sta_and_utilization.json` (two-pass OOC synthesis with `-keep_equivalent_registers` preserving 3× TMR voters):

| Clock Domain | Nominal Target | OOC True Fmax | Min Period | Headroom | Logic Levels | Limiting Physical Path | 
| ----- | ----- | ----- | ----- | ----- | ----- | ----- | 
| `clk_sys` | `100.0 MHz` | **`217.34 MHz`** | `4.601 ns` | `+117.3%` | 13 | `u_vc_arb/cur_pkt_byte_cnt_q_reg[5]/C → wr_spec_ptr_q_reg[3]/D` | 
| `clk_adc_iq` | `120.0 MHz` | **`271.74 MHz`** | `3.680 ns` | `+126.5%` | 7 | `u_phy_modem/rx_phase_q16_reg[10]/C → q_derot_q_reg[13]/D` | 
| `clk_tx_sym` | `50.0 MHz` | **`232.50 MHz`** | `4.301 ns` | `+365.0%` | 6 | `u_tx_hwm_cdc_fifo/rd_ptr_q_reg[0]/C → u_tx_phy_cdc_fifo/mem_ecc_reg` | 
| `clk_tc_safe` | `16.0 MHz` | **`203.38 MHz`** | `4.917 ns` | `+1171.1%` | 11 | `u_ul_deframer/cur_tc_hdr_q_reg[vcid][4]/C → u_farm1/clcw_scheduled_out` | 

### Resource Utilization Envelope

The full-featured core (`ENABLE_SDLS = 1`, `ENABLE_UL_LDPC = 1`, zero BRAMs, zero DSPs) synthesizes to **`28,861` Slice LUTs** and **`13,864` Slice Flip-Flops**, fitting comfortably on mid-range Zynq-7000 (`xc7z020`: `54.25%` of `53,200` LUTs; `xc7z035`: ample margin for dual spacecraft + EGSE + PL HIL) and space-grade Kintex UltraScale (`xcku040`: `11.91%` of `242,400` LUTs; `xqrku060`: `8.70%` of `331,680` LUTs). Compact builds with `ENABLE_SDLS = 0, ENABLE_UL_LDPC = 0` require `~8,332` Slice LUTs (`47.3%` of `xc7z010`).

### Next Phase: Zynq-7035 Post-Route Timing Margin Polish

With functional verification locked at 100%, two targeted implementation improvements remain for the `ADRV9361-Z7035` board build:

1. **`u_phy_modem` `clk_out4` Critical-Path Pipelining**: Increase post-route setup margin above the current `WNS = 0.078 ns` baseline on `xc7z035ifbg676-2L` by adding a registered pipeline stage along the limiting `clk_out4` datapath.

2. **XDC Timing Check Cleanup (`TIMING-9`, `TIMING-10`, `TIMING-47`)**: Audit and resolve remaining Vivado methodology advisories in `constraints/adrv9361_z7035_bob_stage2_lvds.xdc` while preserving zero-fallback fail-fast build scripts (`AUTO_INCREMENTAL_CHECKPOINT = 0`).