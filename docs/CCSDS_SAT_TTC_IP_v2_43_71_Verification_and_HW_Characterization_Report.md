# CCSDS-SAT-TTC-IP (`v2.43.71`): Verification & Hardware Characterization Report

**Document Scope:** End-to-end verification and physical implementation sign-off covering Stage 2 Zynq-7035 post-route timing closure, CDC & methodology audit (`v2.43.67`–`v2.43.71`), Stage 3 RF hardware characterization on `ADRV9361-Z7035` (`xc7z035ifbg676-2L`) + `ADRV1CRR-BOB`, RTL BER benchmark scorecard, full Vivado 2026.1.1 `xsim` simulation regression (Stages 1–12 and Stage 2C), and out-of-context (OOC) True-Fmax baseline.

**Release Baseline:** `v2.43.71` (`sync_seq: 250`, 47/47 SystemVerilog files passing `sv_rtl_audit.py` with 0 errors and 0 warnings)

**Date:** December 12, 2026

## 1. Executive Summary

`CCSDS-SAT-TTC-IP` (`v2.43.71`) has achieved **clean post-route physical implementation sign-off** on the `ADRV9361-Z7035` (`xc7z035ifbg676-2L`) full dual-node Stage 2 system (`system_stage2_lvds_bist_wrapper`, Vivado `2026.1.1`), closing timing across all five clock domains (`250 MHz` AD9361 LVDS RX through `16 MHz` safe telecommand) with **zero failing endpoints**, **zero methodology critical warnings**, and **zero `TIMING-24` / `TIMING-47` constraint overrides**, while keeping 100% of `rtl/*.sv` vendor- and device-agnostic. This physical sign-off builds on **100% pass sign-off** across Stages 1–12 + 2C simulation, RTL BER benchmarking, and **full-green Stage 3 RF hardware characterization**.

| Verification Pillar | Scope & Platform | Measured Outcome | Status |
| :--- | :--- | :--- | :---: |
| **Static RTL Audit** | 47 SystemVerilog RTL & TB files (`sv_rtl_audit.py`) | `47/47` passed, `0` errors, `0` warnings | **PASS** |
| **Stage 2 Post-Route Timing (`v2.43.71`)** | `xc7z035ifbg676-2L`, dual node + HIL + `250 MHz` LVDS bridge | `WNS +0.439 ns`, `WHS +0.046 ns`, `WPWS +1.600 ns` (`0` failing) | **PASS** |
| **Stage 2 Methodology & CDC Audit** | Vivado `2026.1.1` post-route methodology & CDC sign-off | `0` Critical Warnings, `0` Errors, `0` `TIMING-24`, `0` `TIMING-47` | **PASS** |
| **RTL BER Benchmark Scorecard** | 11 uncoded PHY modes, `4%` CFO/`tau=2`, 5 FEC suites (`1e-5`) | BPSK `+0.086 dB`, QPSK `+0.285 dB`, Viterbi `4.367 dB` (`-0.133 dB` vs bound) | **PASS** |
| **Stage 3 Hardware (Parts A–D)** | `ADRV9361-Z7035` + `ADRV1CRR-BOB` (`6.00 MSPS`, 200 frames/pt) | All 6 HIL modes `200/200`, `±120 kHz` CFO, Parts C & D1–D4 green | **PASS** |
| **Simulation Stages 1–12 + 2C** | Vivado `2026.1.1` `xsim` (full protocol, FEC, SDLS, SEU, RF) | `100%` pass, `5,760/5,760` + `34,560/34,560` RF matrix (`0` post-FEC errors) | **PASS** |
| **OOC True-Fmax STA (`ROLE_MODE=0`)** | 4 clock domains (`clk_sys`, `clk_adc_iq`, `clk_tx_sym`, `clk_tc_safe`) | `203.38–271.74 MHz` on `XQRKU060` (`0` BRAMs, `0` DSPs in core) | **PASS** |

## 2. Stage 2 Zynq-7035 Post-Route Timing, CDC & Utilization Sign-Off (`v2.43.71`)

Post-route implementation was executed in AMD Vivado `2026.1.1` (`Explore` placement and post-route physical optimization, fail-fast zero-incremental build via `scripts/update_z7035_stage2_timing_fix.tcl`) targeting `xc7z035ifbg676-2L` on `system_stage2_lvds_bist_wrapper` (timestamp `Sat Dec 12 18:07:41 2026`).

### 2.1 Post-Route Static Timing Closure Across All Clock Domains

All `143,354` setup endpoints, `142,267` hold endpoints, and `47,127` pulse-width endpoints met timing with zero violations (`TNS = 0.000 ns`, `THS = 0.000 ns`, `TPWS = 0.000 ns`).

| Clock Domain | Nominal Frequency / Period | Setup WNS | Hold WHS | Pulse Width WPWS | Endpoints Checked | Status |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **`ad9361_rx_clk`** (AD9361 LVDS DDR) | `250.0 MHz` (`4.000 ns`) | **`+0.536 ns`** | **`+0.077 ns`** | **`+1.600 ns`** | `1,593` | **MET** |
| **`clk_out1`** (`clk_sys`, AXI/SDLS) | `100.0 MHz` (`10.000 ns`) | **`+1.172 ns`** | **`+0.049 ns`** | **`+4.232 ns`** | `53,395` | **MET** |
| **`clk_out2`** (`clk_tc_safe`, Emergency/TC) | `16.0 MHz` (`62.500 ns`) | **`+20.287 ns`** | **`+0.064 ns`** | **`+30.482 ns`** | `26,068` | **MET** |
| **`clk_out3`** (`clk_tx_sym`, CADU/Conv) | `50.0 MHz` (`20.000 ns`) | **`+13.430 ns`** | **`+0.109 ns`** | **`+9.232 ns`** | `712` | **MET** |
| **`clk_out4`** (`clk_adc_iq`, PHY/HIL) | `120.0 MHz` (`8.333 ns`) | **`+0.645 ns`** | **`+0.046 ns`** | **`+3.399 ns`** | `19,938` | **MET** |
| **Overall Design (incl. Async/CDC)** | All domains & CDC bounds | **`+0.439 ns`** | **`+0.046 ns`** | **`+1.600 ns`** | **`143,354`** | **MET** |

**Tightest Remaining Post-Route Paths:**
- `**async_default**` on `ad9361_rx_clk` (`+0.439 ns`): `rst_l_tree_q_reg_rep -> rx_d0_prev_q_reg[3]/CLR` (synchronous-deasserted reset recovery).
- `clk_out4 -> clk_out2` CDC bound (`+0.515 ns` against `8.000 ns` `-datapath_only`).
- `ad9361_rx_clk` intra-clock (`+0.536 ns`), `clk_out4 -> clk_out1` CDC bound (`+0.586 ns` against `8.000 ns`), and `clk_out4` intra-clock (`+0.645 ns`).

### 2.2 Methodology & Clock-Domain Crossing (CDC) Sign-Off

Vivado `report_methodology` returned **0 Critical Warnings** and **0 Errors** (eliminating all `TIMING-47` inter-clock false-path risks in `v2.43.70` and all 4 `TIMING-24` constraint overrides in `v2.43.71`). Non-critical warnings are strictly benign informational items: `DPIR-1` (`2,268`, DSP input register hints on HIL/modem pipelines), `PDRC-190` (`502`, sub-optimal pulse-width check notice on inferred LUTRAMs), and `TIMING-9` (`1`, unknown CDC summary notice).

Vivado `report_cdc` confirms every real cross-domain transfer is safely synchronized and bounded:
- **`CDC-1` (`252`)**: `251` Gray-pointer-gated distributed-RAM FIFO read paths constrained with `Max Delay Datapath Only` plus `1` asynchronous `spi_miso` false path.
- **`CDC-13` (`95`)**: `88` FIFO distributed-RAM read crossings plus `7` AD9361 LVDS `IDDR/D` input false paths.
- **`CDC-11` (`16`)**: Static `axi_gpio_straps` configuration fanout into 2-FF `ASYNC_REG` synchronizers in both Flight and EGSE instances.
- **Zero unmitigated critical CDC bugs**: All 4 Stage 2 RTL CDC defects (`u_farm1.rx_buffer_wait`, `ROLE_MODE==1` `u_sdls -> u_farm1/u_hcpd/evt_tc`, `clk_adc_iq` FIFO mode/PN sync, and all 8 `CDC-10` combinational-before-synchronizer launch registers) were resolved at the RTL root cause in `v2.43.70`.

### 2.3 Full-System Routed Utilization (`xc7z035ifbg676-2L`)

The Stage 2 wrapper instantiates **two** complete `ccsds_sat_ttc_top` cores (Spacecraft Flight `ROLE_MODE=0` + Ground EGSE `ROLE_MODE=1`), the PL HIL space-channel emulator, the PS7/AXI interconnect, and the `250 MHz` AD9361 LVDS DDR bridge:

| Resource Type | Used (Dual-Node Stage 2 System) | Available (`xc7z035ifbg676-2L`) | Utilization | Standalone `ccsds_sat_ttc_top` (`ROLE_MODE=0`) |
| :--- | :---: | :---: | :---: | :---: |
| **Slice LUTs** | `83,140` | `171,900` | `48.37%` | `28,861` (`16.79%`) |
| **Slice Registers (FFs)** | `44,559` (`0` latches) | `343,800` | `12.96%` | `13,864` (`4.03%`) |
| **Occupied Slices** | `27,538` | `54,650` | `50.39%` | — |
| **Block RAM Tiles** | `8` (`6` RAMB36E1, `4` RAMB18E1) | `500` | `1.60%` | **`0`** (`0.00%`) |
| **DSP48E1 Slices** | `48` | `900` | `5.33%` | **`0`** (`0.00%`) |

*(Note: All `8` Block RAM tiles and `48` DSP48E1 slices in the Stage 2 system belong to the PS7/AXI infrastructure, AD9361 elastic sample FIFOs, and PL HIL channel emulator; the standalone `ccsds_sat_ttc_top` RTL core remains strictly `0` BRAM / `0` DSP.)*

## 3. RTL BER Benchmark Scorecard (`BER = 1e-5`)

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

## 4. Stage 3 Hardware Characterization (`ADRV9361-Z7035` + `ADRV1CRR-BOB`)

End-to-end RF validation was executed on the `xc7z035ifbg676-2L` Zynq-7035 SoC coupled with the AD9361 RF agile transceiver at `6.00 MSPS` (`1.50 MSym/s` at 4-SPS SRRC, squelch threshold `SQ = 320 LSB`, 200 frames per operating point), utilizing hardware AXI4-Lite registers `CSR 0x5C` (`REG_RX_FREQ_INIT_CFG`), `CSR 0x60` (`REG_RS_EDAC_MON`), and `CSR 0x64` (`REG_RX_FREQ_EST_MON`).

### Part A — Asynchronous TX–RX RFPLL CFO Sweep & NCO Tracking (`CSR 0x64`)

| Applied RFPLL Offset | Measured `CSR 0x64` Tracked Estimate | Raw Q16 Register Value | Operational Lock Band |
| :--- | :--- | :---: | :--- |
| `-150.0 kHz` | `+140.2 kHz` | `q16 = +6125` | Linear tracking verified across `±150 kHz` |
| `±120.0 kHz` | Linear `-CFO` lock | Tracked | **19–20/20 frames** (`8.0% R_sym`, >2x LEO S-Band) |
| `+150.0 kHz` | `-153.2 kHz` | `q16 = -6692` | Linear tracking verified across `±150 kHz` |

### Part B — Unclipped PL HIL Sensitivity Across All 6 Waveform & FEC Modes

| Hardware Mode | Link Direction & Coding | 200/200 Closure Point | Near-Threshold Point | Status |
| :--- | :--- | :---: | :--- | :---: |
| **UL BPSK + BCH** | Uplink, NRZ-L, BCH(63,56) | `>= 5.71 dB` | — | **PASS** |
| **UL BPSK + Short-LDPC** | Uplink, NRZ-L, LDPC(128,64) | `>= 6.18 dB` | — | **PASS** |
| **UL QPSK + BCH** | Uplink, 2-bit/sym, BCH(63,56) | `>= 7.34 dB` | — | **PASS** |
| **UL BPSK NRZ-M + BCH** | Uplink, differential NRZ-M, BCH(63,56) | `>= 7.57 dB` | — | **PASS** |
| **UL OQPSK + BCH** | Uplink, `Ts/2` staggered, BCH(63,56) | `>= 9.31 dB` | `198/200` at `7.43 dB` | **PASS** |
| **DL BPSK + RS + Viterbi** | Downlink, RS(255,223) + Conv K=7 | `>= 15.05 dB` | `199/200` at `13.17 dB` | **PASS** |

### Parts C & D — RF Dynamic Range, Lock Stability, Doppler Ramp & RS EDAC

| Subtest | Stimulus / Operating Condition | Measured Hardware Result | Status |
| :--- | :--- | :--- | :---: |
| **Part C** (TX Attenuation) | AD9361 TX attenuation `30.00–89.00 dB` | `20/20` (`45.00–89.00 dB`); `19/20` at `30.00 dB` | **PASS** |
| **D1** (Noise-Only Rejection) | Live AWGN (`sigma = 255`, no carrier) | `20/20` false-lock rejections | **PASS** |
| **D2** (Live LOS De-Assert) | RF carrier drop during active link | `CLCW 0x0108003D -> 0x0118C000`, `MON 0x00030000 -> 0x00000000` | **PASS** |
| **D3** (S-Curve Doppler Ramp) | Dynamic orbital S-curve pass | `19/20` frame closure | **PASS** |
| **D4** (EGSE RS EDAC Monitor) | Live corrupted RS(255,223) downlink | `CSR 0x60` reported **376** corrected RS symbols | **PASS** |

## 5. Full Simulation Regression Sign-Off (Vivado 2026.1.1 `xsim`)

| Stage | Testbench / Runner | Verification Coverage | Outcome |
| :--- | :--- | :--- | :---: |
| **Stages 1–6** | `run_regression_suite.py --stage 6` | Primitives, vertical slice, multiprotocol, FEC/HCPD, full system (`47/47` audit) | **PASS** |
| **Stage 7** | `tb_stage7_hw_egse_loopback` | Hardware EGSE full-duplex loopback | **PASS** |
| **Stage 8** | `tb_stage8_all_protocols_channel_loopback` | TM/AOS/Prox-1/USLP channel loopback + `vcd_waveform_matcher.py` | **PASS** |
| **Stage 9** | `tb_stage9_external_ref_check` | All 7 external-ref checks: CLTU/BCH, USLP, TM+RS, AES-128-CTR, RS(255,223) `t=16`, LDPC(128,64), AES-128-GCM GHASH | **PASS** |
| **Stage 10** | `tb_stage10_full_matrix_link_stress` | 12 PHY modes, 48 4-SPS Gardner configs, `±640` CFO FLL-Costas, Viterbi+RS, AOS FHEC + Turbo/LDPC, AES-CTR/GCM + COP-1 Go-Back-N, SEU storm | **PASS** |
| **Stage 11** | `run_stage11_matrix_parallel.py` | **5,760/5,760** bidirectional RF configs (`3,840` pre-FEC -> `0` post-FEC) + **34,560/34,560** progressive archive (`23,040` pre-FEC -> `0` post-FEC) | **PASS** |
| **Stage 12** | `tb_stage12_space_channel_loopback` | 28 multi-rate/4-SPS configs, S/X/Ka turnaround + S-curve Doppler, T4B/T2B PN ranging, 5 protocols, Rician fade COP-1 recovery, emergency HCPD | **PASS** |
| **Stage 2C** | `run_stage2c_sim.py` | AD9361 LVDS DDR bridge (6 subtests) + 9 4-SPS SRRC/Gardner/USLP/Bi-Phi-L/SDLS/COP-1 subtests | **PASS** |

## 6. Stage 2 Timing Closure & CDC Remediation History (`v2.43.67`–`v2.43.71`)

Following the `v2.43.6` functional regression lock, five focused engineering iterations closed all Stage 2 post-route timing and CDC gaps without introducing vendor primitives into `rtl/`:

1. **Modem Pipeline & Sync Polish (`v2.43.67`–`v2.43.68`, `rtl/ccsds_phy_modem.sv`)**: Refined baseband symbol/carrier synchronization datapaths to improve `120 MHz` `clk_adc_iq` timing slack and steady-state tracking stability.
2. **Stage 2 `250 MHz` LVDS Retiming & `120 MHz` HIL Pipelining (`v2.43.69`)**: Retimed the `250 MHz` `ad9361_rx_clk` capture pipeline in `board_support/adrv9361_z7035/ad9361_lvds_if_bridge.v`, pipelined the `120 MHz` HIL DSP/FLL paths in `rtl/ccsds_space_flight_channel_model.sv` and `rtl/ccsds_phy_modem.sv`, added `ASYNC_REG` / `SHREG_EXTRACT` attributes, and updated `scripts/update_z7035_stage2_timing_fix.tcl` to run `Explore` placement/phys_opt with automated timing, utilization, CDC, and methodology report generation.
3. **Root-Cause RTL CDC Fixes & `TIMING-47` Elimination (`v2.43.70`)**: Fixed all four Stage 2 RTL CDC defects in `rtl/ccsds_sat_ttc_top.sv` (`u_farm1.rx_buffer_wait` 2-FF synchronizer, `ROLE_MODE == 1` gating of `u_sdls -> u_farm1/u_hcpd/evt_tc`, synchronized `pn_en_adc_sync_q` / `mod_mode_adc_sync_q` on `clk_adc_iq` FIFOs, and all 8 `CDC-10` combinational-before-synchronizer launch registers) and replaced blanket inter-MMCM `set_max_delay` rules with pin/cell-scoped CDC constraints in `scripts/apply_stage2_cdc_constraints.tcl` to eliminate `TIMING-47`.
4. **Scoped Inter-MMCM Synchronizer Bounds (`v2.43.71`)**: Restricted inter-MMCM stage-1 synchronizer `set_max_delay -datapath_only` in `scripts/apply_stage2_cdc_constraints.tcl` to MMCM-clocked registers (`all_registers -clock $mmcm_clks`) and excluded `ad9361_rx_clk` `sample_fifo` cells—eliminating all 4 `TIMING-24` constraint overrides with zero RTL changes and achieving final post-route sign-off (`WNS = +0.439 ns`, `WHS = +0.046 ns`, `0` critical warnings).

## 7. Standalone Core Two-Pass OOC True-Fmax Baseline (`ROLE_MODE = 0`)

From `reports/kintex_ultrascale_sta_and_utilization.json` (two-pass OOC synthesis with `-keep_equivalent_registers` preserving 3x TMR voters, `ENABLE_SDLS = 1`, `ENABLE_UL_LDPC = 1`, `0` BRAMs, `0` DSPs):

| Clock Domain | Nominal Target | Kintex UltraScale (`XQRKU060`) True Fmax | Min Period | Headroom | Logic Levels | Limiting Physical Path |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| **`clk_sys`** | `100.0 MHz` | **`217.34 MHz`** | `4.601 ns` | `+117.3%` | `13` | `u_vc_arb/cur_pkt_byte_cnt_q_reg[5]/C -> wr_spec_ptr_q_reg[3]/D` |
| **`clk_adc_iq`** | `120.0 MHz` | **`271.74 MHz`** | `3.680 ns` | `+126.5%` | `7` | `u_phy_modem/rx_phase_q16_reg[10]/C -> q_derot_q_reg[13]/D` |
| **`clk_tx_sym`** | `50.0 MHz` | **`232.50 MHz`** | `4.301 ns` | `+365.0%` | `6` | `u_tx_hwm_cdc_fifo/rd_ptr_q_reg[0]/C -> u_tx_phy_cdc_fifo/mem_ecc_reg` |
| **`clk_tc_safe`** | `16.0 MHz` | **`203.38 MHz`** | `4.917 ns` | `+1171.1%` | `11` | `u_ul_deframer/cur_tc_hdr_q_reg[vcid][4]/C -> u_farm1/clcw_scheduled_out` |
