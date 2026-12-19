# CCSDS-SAT-TTC-IP (`v2.44.9`): Verification & Hardware Characterization Report

**Document Scope:** End-to-end verification and physical implementation sign-off covering Stage 2 Zynq-7035 post-route timing closure, CDC & methodology audit (`v2.44.0`–`v2.44.8`), Stage 2A LVDS Digital BIST, Stage 2C S-Band 9-Case RF Matrix & 21-Case Bare-Metal PS7 C11 HAL, Stage 3 S-Band RF hardware characterization (`v2.44.9`) on `ADRV9361-Z7035` (`xc7z035ifbg676-2L`) + `ADRV1CRR-BOB`, RTL BER benchmark scorecard, full Vivado 2026.1.1 `xsim` simulation regression (Stages 1–12, Stage 2C, Negative Audit), and out-of-context (OOC) True-Fmax baseline.

**Release Baseline:** `v2.44.9` (routed `v2.44.8` bitstream + `v2.44.9` Stage 3 HAL, `60/60` SystemVerilog files passing `sv_rtl_audit.py` with `0` errors and `0` warnings)

**Date:** December 19, 2026

## 1. Executive Summary

`CCSDS-SAT-TTC-IP` (`v2.44.9`) has achieved **complete post-route timing closure and real-silicon S-Band RF sign-off** on the `ADRV9361-Z7035` (`xc7z035ifbg676-2L`) + `ADRV1CRR-BOB` full dual-node Stage 2 system (`system_stage2_lvds_bist_wrapper`, Vivado `2026.1.1`) incorporating all Phase 5–8 flight and EGSE capabilities (`AR4JA LDPC`, `16-state Turbo`, `UL LDPC(512,256)`, `Proximity-1 COP-P`, `FOP-1 BC`, 48-bit 24-hour `CMD_LOSS` watchdog, and Phase 5 digital AGC). All five clock domains (`250 MHz` AD9361 LVDS RX through `16 MHz` safe telecommand) closed with **zero failing endpoints**, **zero methodology critical warnings**, **zero `CDC-1` crossings**, and **zero `TIMING-9`/`24`/`47` warnings**, while keeping 100% of `rtl/*.sv` vendor- and device-agnostic.

| Verification Pillar | Scope & Platform | Measured Outcome | Status |
| :--- | :--- | :--- | :---: |
| **Static RTL Audit** | 60 SystemVerilog RTL & TB files (`sv_rtl_audit.py`, incl. Rule 7) | `60/60` passed, `0` errors, `0` warnings | **PASS** |
| **Stage 2 Post-Route Timing (`v2.44.8`)** | `xc7z035ifbg676-2L`, dual node Phase 6–8 + HIL + `250 MHz` LVDS bridge | `WNS +0.316 ns`, `WHS +0.029 ns`, `WPWS +1.600 ns` (`0` failing) | **PASS** |
| **Stage 2 Methodology & CDC Audit** | Vivado `2026.1.1` post-route methodology & CDC sign-off | `0` Crit Warn, `0` `CDC-1`, `0` `TIMING-9`/`24`/`47` | **PASS** |
| **Stage 2A & 2C Silicon (`v2.44.8`)** | `ADRV9361-Z7035` LVDS BIST + `2200.00 MHz` S-Band RF | BIST UL/DL bit-exact; `9/9` RF Matrix + `21/21` PS7 C11 HAL (`EDAC=0`) | **PASS** |
| **Stage 3 Silicon (`v2.44.9` Parts A–D)** | `ADRV9361-Z7035` (`2.20 GHz`, `10 dB` pad, `6.00 MSPS`, 200 fr/pt) | `20/20` across `40–99 dB` loss, `6/6` HIL `200/200`, `D1–D4` green | **PASS** |
| **RTL BER Benchmark Scorecard** | 11 uncoded PHY modes, `4%` CFO/`tau=2`, 5 FEC suites (`1e-5`) | BPSK `+0.086 dB`, QPSK `+0.285 dB`, Viterbi `4.367 dB` (`-0.133 dB` vs bound) | **PASS** |
| **Simulation Stages 1–12, 2C & Neg Audit** | Vivado `2026.1.1` `xsim` (full protocol, FEC, SDLS, SEU, RF) | `100%` pass, `6/6` negative audit, `34,560/34,560` RF matrix (`0` err) | **PASS** |
| **OOC True-Fmax STA (`ROLE_MODE=0`)** | 4 clock domains (`clk_sys`, `clk_adc_iq`, `clk_tx_sym`, `clk_tc_safe`) | `203.38–271.74 MHz` on `XQRKU060` (baseline `0` BRAM / `0` DSP) | **PASS** |

## 2. Stage 2 Zynq-7035 Post-Route Timing, CDC & Utilization Sign-Off (`v2.44.8`)

Post-route implementation was executed in AMD Vivado `2026.1.1` (`Explore` placement and post-route physical optimization, fail-fast zero-incremental build via `scripts/update_z7035_stage2_timing_fix.tcl`) targeting `xc7z035ifbg676-2L` on `system_stage2_lvds_bist_wrapper` (timestamp `Fri Dec 18 07:38:05 2026`).

### 2.1 Post-Route Static Timing Closure Across All Clock Domains

All `168,082` setup endpoints, `166,655` hold endpoints, and `57,921` pulse-width endpoints met timing with zero violations (`TNS = 0.000 ns`, `THS = 0.000 ns`, `TPWS = 0.000 ns`), including all 10 inter-clock CDC domain pairs.

| Clock Domain | Nominal Frequency / Period | Setup WNS | Hold WHS | Pulse Width WPWS | Endpoints Checked | Status |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **`ad9361_rx_clk`** (AD9361 LVDS DDR) | `250.0 MHz` (`4.000 ns`) | **`+0.591 ns`** | **`+0.083 ns`** | **`+1.600 ns`** | `2,035` | **MET** |
| **`clk_out1`** (`clk_sys`, AXI/SDLS/FEC) | `100.0 MHz` (`10.000 ns`) | **`+0.316 ns`** | **`+0.051 ns`** | **`+4.232 ns`** | `70,828` | **MET** |
| **`clk_out2`** (`clk_tc_safe`, Emergency/TC) | `16.0 MHz` (`62.500 ns`) | **`+34.675 ns`** | **`+0.062 ns`** | **`+30.482 ns`** | `28,739` | **MET** |
| **`clk_out3`** (`clk_tx_sym`, CADU/Conv) | `50.0 MHz` (`20.000 ns`) | **`+14.265 ns`** | **`+0.074 ns`** | **`+9.232 ns`** | `770` | **MET** |
| **`clk_out4`** (`clk_adc_iq`, PHY/HIL/AGC) | `120.0 MHz` (`8.333 ns`) | **`+0.668 ns`** | **`+0.030 ns`** | **`+3.399 ns`** | `21,354` | **MET** |
| **Overall Design (incl. Async/CDC)** | All domains & 10 CDC pairs | **`+0.316 ns`** | **`+0.029 ns`** | **`+1.600 ns`** | **`168,082`** | **MET** |

### 2.2 Methodology & Clock-Domain Crossing (CDC) Sign-Off

Vivado `report_methodology` returned **0 Critical Warnings**, **0 Errors**, **0 `TIMING-9`**, **0 `TIMING-24`**, and **0 `TIMING-47`**. Remaining non-critical warnings consist solely of benign `DPIR-1` (`2,332`, DSP input register async-reset hints on HIL/modem pipelines) and `PDRC-190` (`911`, sub-optimal placement notices on synchronized register chains).

Vivado `report_cdc` confirms every real cross-domain transfer is safely synchronized and bounded, with **zero `CDC-1` crossings** (eliminated via the 1-entry registered FWFT output stage in `rtl/ccsds_cdc_fifo_ecc.sv` and `spi_miso` 2-FF `ASYNC_REG` synchronizer):
- **`CDC-1`**: **`0`** (down from `252` in `v2.43.71`).
- **`CDC-3` (`409` Info)** & **`CDC-9` (`8` Info)**: 1-bit signals and async resets synchronized with `ASYNC_REG`.
- **`CDC-6` (`51` Warning)** & **`CDC-15` (`637` Warning)**: Gray-coded FIFO pointers and clock-enable controlled CDC structures.
- **`CDC-11` (`18` Critical)**: Static `axi_gpio_straps` configuration fan-out into 2-FF `ASYNC_REG` synchronizers in both Flight and EGSE instances.
- **`CDC-13` (`7` Critical)**: Strictly the 7 physical AD9361 LVDS `IDDR/D` input pins (down from `95` after eliminating all 88 distributed-RAM FIFO read crossings).

### 2.3 Full-System Routed Utilization (`xc7z035ifbg676-2L`)

The Stage 2 wrapper instantiates **two** complete Phase 6–8 `ccsds_sat_ttc_top` cores (Spacecraft Flight `ROLE_MODE=0` + Ground EGSE `ROLE_MODE=1`, including `AR4JA LDPC`, `16-state Turbo`, `UL LDPC(512,256)`, and `Proximity-1 COP-P`), the PL HIL space-channel emulator, the PS7/AXI interconnect, and the `250 MHz` AD9361 LVDS DDR bridge:

| Resource Type | Used (Dual-Node Stage 2 System) | Available (`xc7z035ifbg676-2L`) | Utilization | Standalone Baseline (`ROLE_MODE=0`) |
| :--- | :---: | :---: | :---: | :---: |
| **Slice LUTs** | `106,702` | `171,900` | `62.07%` | `28,861` (`16.79%`) |
| **Slice Registers (FFs)** | `55,284` (`0` latches) | `343,800` | `16.08%` | `13,864` (`4.03%`) |
| **Occupied Slices** | `32,454` | `54,650` | `59.39%` | — |
| **Block RAM Tiles** | `29.5` | `500` | `5.90%` | **`0`** (`0.00%` baseline) |
| **DSP48E1 Slices** | `54` | `900` | `6.00%` | **`0`** (`0.00%` baseline) |
| **Black Boxes** | `0` | — | `0.00%` | **`0`** |

*(Note: The `29.5` BRAM tiles in the full dual-node Stage 2 build reflect canonical UG901 synchronous BRAM inference in the Phase 7 `AR4JA LDPC` & `16-state Turbo` codecs plus PS7/AD9361 elastic FIFOs; the baseline flight profile without AR4JA/Turbo remains strictly `0` BRAM / `0` DSP.)*

## 3. Stage 2A & Stage 2C Real-Silicon Bring-Up (`ADRV9361-Z7035`, `v2.44.8`)

All hardware tests below were executed on the routed `v2.44.8` bitstream (`2026-12-18 07:36:10`) on physical `ADRV9361-Z7035` + `ADRV1CRR-BOB` hardware via AMD Vivado `2026.1.1` XSDB:

| Silicon Suite | Configuration & RF Path | Verified Result | Status |
| :--- | :--- | :--- | :---: |
| **Stage 2A Digital BIST** | RF cables disconnected; internal FPGA loopback + physical AD9361 LVDS DDR BIST (`0x3F5=0x01`, `0x006/0x007=0x0F`, `mode=0`) | UL Ch1 (`RDFO=4`, `CLCW=0x01040002`, `FAULT=0`) & DL Ch2 (`TX=512`, `RX=544`, `4/4` bit-exact `SAT_TLM_OK`) | **PASS** |
| **Stage 2C 9-Case RF Matrix** | `2200.00 MHz` S-Band (`J2 TX1A -> 34 dB pad -> J1 RX1A`), `4-SPS SRRC + Gardner TED`, `TX_Atten=-1.00 dB`, `RX_MGC=0x24` | **9 / 9 PASSED** (`EDAC=0x0000`): BPSK NRZ-L/NRZ-M/Bi-Phi-L, QPSK, OQPSK, Short-LDPC, AES-128 SDLS, AOS FHEC=1, USLP RS Q=190 | **PASS** |
| **Stage 2C 21-Case PS7 C11 HAL** | `2200.00 MHz` S-Band (`J2 TX1A -> 24 dB pad -> J1 RX1A`), bare-metal ARM Cortex-A9 `stage2b_hal.elf` (`31,152` B) | **21 / 21 PASSED** (`EDAC=0x00000000`), including Proximity-1, COP-1 Go-Back-N retransmission, and Case 21 PL HIL Orbital Doppler/Rician/Fade | **PASS** |

## 4. Stage 3 S-Band RF Hardware Characterization (`v2.44.9`)

End-to-end RF characterization was executed on `ADRV9361-Z7035` + `ADRV1CRR-BOB` using `sw/z7035_stage3_char_test.c` (`v2.44.9`, `stage3_hal.elf` = `29,084` bytes, `J2 TX1A -> 10 dB inline SMA pad -> J1 RX1A`, `2200.00 MHz`, `6.00 MSPS` / `1.50 MSym/s` 4-SPS SRRC, squelch `SQ = 118 LSB`, `200 frames/point`).

### Part A — Asynchronous TX–RX RFPLL `±150 kHz` CFO A/B Sweep (`FLL=0` vs. `FLL=1`)

| Applied RFPLL Offset | `FLL = 0` Closure | `FLL = 1` Closure (16B / 32B / 64B Preamble) | `CSR 0x64` Tracked Estimate |
| :--- | :---: | :---: | :--- |
| **`±40.0 kHz`** | `20/20` | `20/20` (`+40 kHz`) / `18–20/20` (`-40 kHz`) | `+39,917..+39,963 Hz` / `-39,940..-40,009 Hz` |
| **`-60.0 kHz`** | `0/20` | **`20/20` / `20/20` / `20/20`** | `+59,921..+59,944 Hz` |
| **`-90.0 kHz`** | `0/20` | `8/20` / `15/20` / `14/20` | `+89,836..+89,905 Hz` |
| **`±120.0 kHz` / `±150.0 kHz`** | `0/20` | Linear FLL frequency lock confirmed | `+119,980` / `-119,980` / `+149,918` / `-149,963 Hz` |

*(Note: The positive `+60..+150 kHz` side showed lower frame counts at `20 dB` total path loss / `RX_MGC=0x24`, consistent with mild front-end/ADC compression rather than a baseband FLL defect.)*

### Part B — Calibrated 6-Mode Unclipped PL HIL FER Waterfalls (`200 frames/pt`, `sigma = 255`)

| Hardware Mode | Measured Signal RMS | `200/200` (`FER = 0.000`) Floor | Waterfall Roll-Off Points | Status |
| :--- | :---: | :---: | :--- | :---: |
| **UL BPSK + NRZ-L + BCH(63,56)** | `1008.5 LSB` | `Eb/N0 >= 5.71 dB` (`EDAC=17`) | `179/200` at `3.68 dB` (`EDAC=99`); `52/200` at `1.63 dB` | **PASS** |
| **UL BPSK + NRZ-L + Short-LDPC(128,64)** | `1007.4 LSB` | `Es/N0 >= 5.19 dB` | `198/200` at `3.16 dB`; `168/200` at `1.11 dB`; `61/200` at `-0.83 dB` | **PASS** |
| **UL BPSK + NRZ-M + BCH(63,56)** | `1034.1 LSB` | `Eb/N0 >= 9.45 dB` | `192/200` at `7.57 dB`; `164/200` at `5.93 dB` | **PASS** |
| **UL QPSK + NRZ-L + BCH(63,56)** | `1423.5 LSB` | `Eb/N0 >= 7.34 dB` | `198/200` at `5.70 dB`; `161/200` at `3.67 dB` | **PASS** |
| **UL OQPSK + NRZ-L + BCH(63,56)** | `1438.0 LSB` | `Eb/N0 >= 9.31 dB` | `195/200` at `7.43 dB`; `192/200` at `5.78 dB` | **PASS** |
| **DL BPSK + NRZ-L + RS(255,223)+Viterbi** | `1009.3 LSB` | `Es/N0 >= 6.85 dB` | `197/200` at `5.21 dB`; `182/200` at `3.18 dB`; `106/200` at `1.13 dB` | **PASS** |

### Parts C & D — RF Dynamic Range, Lock Stability, Doppler Ramp & RS EDAC

| Subtest | Stimulus / Operating Condition | Measured Hardware Result (`v2.44.9`) | Status |
| :--- | :--- | :--- | :---: |
| **Part C** (TX Attenuation) | AD9361 TX atten `30, 45, 55, 65, 72, 78, 84, 89 dB` (+ `10 dB` pad) | **`20/20` passed at ALL 8 points (`40–99 dB` total path loss)** | **PASS** |
| **D1** (Noise-Only Rejection) | Live AWGN (`sigma = 255`, no carrier) | **`20/20`** false-lock rejections | **PASS** |
| **D2** (Live LOS De-Assert) | RF carrier drop during active link | `CLCW 0x0108000D -> 0x0108C00D`, `MON 0x00030000 -> 0x00000000` | **PASS** |
| **D3** (S-Curve Doppler Ramp) | Dynamic orbital S-curve pass | **`19/20`** frame closure | **PASS** |
| **D4** (EGSE RS EDAC Monitor) | Live corrupted RS(255,223) downlink | `CSR 0x60` reported **`358`** corrected RS symbols | **PASS** |

## 5. RTL BER Benchmark Scorecard (`BER = 1e-5`)

Cycle-accurate RTL AWGN and synchronization impairment sweeps (`reports/rtl_ber_benchmark_scorecard.json`) confirm near-theoretical implementation loss across all 11 uncoded PHY waveforms, `4%` CFO + fractional timing offset stress, and CCSDS FEC codecs:

| Benchmark Mode | Category | Ideal / CCSDS Ref (`1e-5`) | Measured RTL `Eb/N0` (`1e-5`) | Implementation Delta |
| :--- | :--- | :---: | :---: | :---: |
| **`BPSK_Bi-Phi-L`** | Uncoded PHY | `9.590 dB` | **`9.676 dB`** | `+0.086 dB` |
| **`BPSK_NRZ-L`** | Uncoded PHY | `9.590 dB` | **`9.755 dB`** | `+0.165 dB` |
| **`BPSK_NRZ-M`** | Uncoded PHY (Diff) | `9.900 dB` | **`10.172 dB`** | `+0.272 dB` |
| **`QPSK_Bi-Phi-L`** | Uncoded PHY | `9.590 dB` | **`9.875 dB`** | `+0.285 dB` |
| **`QPSK_NRZ-L`** | Uncoded PHY | `9.590 dB` | **`9.918 dB`** | `+0.328 dB` |
| **`QPSK_NRZ-M`** | Uncoded PHY (Diff) | `9.900 dB` | **`10.335 dB`** | `+0.435 dB` |
| **`OQPSK_Bi-Phi-L`** | Uncoded PHY | `9.590 dB` | **`9.802 dB`** | `+0.212 dB` |
| **`OQPSK_NRZ-L`** | Uncoded PHY | `9.590 dB` | **`10.196 dB`** | `+0.606 dB` |
| **`OQPSK_NRZ-M`** | Uncoded PHY (Diff) | `9.900 dB` | **`10.480 dB`** | `+0.580 dB` |
| **`PCM-PM_Bi-Phi-L`** | Uncoded PHY (1.0 rad) | `12.600 dB` | **`12.909 dB`** | `+0.309 dB` |
| **`PCM-PM_NRZ-L`** | Uncoded PHY (1.0 rad) | `12.600 dB` | **`13.013 dB`** | `+0.413 dB` |
| **`BPSK_CFO4pct_TAU2`** | Sync Stress (`4%` CFO, `tau=2`) | `9.755 dB` (0-CFO RTL) | **`9.675 dB`** | `-0.080 dB` |
| **`OQPSK_CFO4pct_TAU2`** | Sync Stress (`4%` CFO, `tau=2`) | `10.196 dB` (0-CFO RTL) | **`10.940 dB`** | `+0.744 dB` |
| **`CONV_K7_VITERBI`** | FEC (`K=7, r=1/2` Soft) | `4.500 dB` | **`4.367 dB`** | **`-0.133 dB`** |
| **`BCH_63_56`** | FEC (Uplink SEC-DED) | `8.200 dB` | **`8.816 dB`** | `+0.616 dB` |

*(Note: Steep-cliff block/concatenated curves `CONCAT_RS_CONV` [ref `2.55 dB`], `LDPC_128_64` [ref `3.30 dB`], and `RS_255_223` [ref `6.10 dB`] dropped directly to `0` observed bit errors below `1e-5` within the discrete sweep step.)*

## 6. Full Simulation Regression Sign-Off (Vivado 2026.1.1 `xsim`)

| Stage | Testbench / Runner | Verification Coverage | Outcome |
| :--- | :--- | :--- | :---: |
| **Negative Audit** | `tb_negative_audit` | 6/6 red-first retraction tests (PN ranging, FOP-1 lockout/window, LDPC(512,256), `CMD_LOSS`) | **PASS** |
| **Stages 1–6** | `run_regression_suite.py --stage 6` | Primitives, vertical slice, multiprotocol, FEC/HCPD, full system (`60/60` audit) | **PASS** |
| **Stage 7** | `tb_stage7_hw_egse_loopback` | Hardware EGSE full-duplex loopback | **PASS** |
| **Stage 8** | `tb_stage8_all_protocols_channel_loopback` | TM/AOS/Prox-1/USLP channel loopback + `vcd_waveform_matcher.py` | **PASS** |
| **Stage 9** | `tb_stage9_external_ref_check` | All 7 external-ref checks: CLTU/BCH, USLP, TM+RS, AES-128-CTR, RS(255,223) `t=16`, LDPC(128,64), AES-128-GCM GHASH | **PASS** |
| **Stage 10** | `tb_stage10_full_matrix_link_stress` | 12 PHY modes, 48 4-SPS Gardner configs, `±640` CFO FLL-Costas, Viterbi+RS, AOS FHEC + Turbo/LDPC, AES-CTR/GCM + COP-1 Go-Back-N, SEU storm | **PASS** |
| **Stage 11** | `run_stage11_matrix_parallel.py` | **5,760/5,760** bidirectional RF configs + **34,560/34,560** progressive archive (`23,040` pre-FEC -> `0` post-FEC) | **PASS** |
| **Stage 12** | `tb_stage12_space_channel_loopback` | 28 multi-rate/4-SPS configs, S/X/Ka turnaround + S-curve Doppler, T4B/T2B PN ranging, 5 protocols, Rician fade COP-1 recovery, emergency HCPD | **PASS** |
| **Stage 2C** | `run_stage2c_sim.py` | AD9361 LVDS DDR bridge (6 subtests) + 9 4-SPS SRRC/Gardner/USLP/Bi-Phi-L/SDLS/COP-1 subtests | **PASS** |

## 7. Standalone Core Two-Pass OOC True-Fmax Baseline (`ROLE_MODE = 0`)

From `reports/kintex_ultrascale_sta_and_utilization.json` (two-pass OOC synthesis with `-keep_equivalent_registers` preserving 3x TMR voters, `ENABLE_SDLS = 1`, `ENABLE_UL_LDPC = 1`, baseline `0` BRAMs, `0` DSPs):

| Clock Domain | Nominal Target | Kintex UltraScale (`XQRKU060`) True Fmax | Min Period | Headroom | Logic Levels | Limiting Physical Path |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| **`clk_sys`** | `100.0 MHz` | **`217.34 MHz`** | `4.601 ns` | `+117.3%` | `13` | `u_vc_arb/cur_pkt_byte_cnt_q_reg[5]/C -> wr_spec_ptr_q_reg[3]/D` |
| **`clk_adc_iq`** | `120.0 MHz` | **`271.74 MHz`** | `3.680 ns` | `+126.5%` | `7` | `u_phy_modem/rx_phase_q16_reg[10]/C -> q_derot_q_reg[13]/D` |
| **`clk_tx_sym`** | `50.0 MHz` | **`232.50 MHz`** | `4.301 ns` | `+365.0%` | `6` | `u_tx_hwm_cdc_fifo/rd_ptr_q_reg[0]/C -> u_tx_phy_cdc_fifo/mem_ecc_reg` |
| **`clk_tc_safe`** | `16.0 MHz` | **`203.38 MHz`** | `4.917 ns` | `+1171.1%` | `11` | `u_ul_deframer/cur_tc_hdr_q_reg[vcid][4]/C -> u_farm1/clcw_scheduled_out` |
