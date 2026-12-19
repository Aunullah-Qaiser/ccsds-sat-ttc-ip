# CCSDS-SAT-TTC-IP (`v2.44.9`)
**Radiation-Mitigated Multi-Protocol Spacecraft Flight (`ROLE_MODE=0`), Hardware Ground EGSE (`ROLE_MODE=1`), and Universal Crosslink/BIST (`ROLE_MODE=2`) TT&C Transceiver IP Core**

[![Standard](https://img.shields.io/badge/IEEE_1800--2017-SystemVerilog-blue.svg)](rtl/ccsds_sat_ttc_top.sv)
[![Protocols](https://img.shields.io/badge/CCSDS-TM_%7C_TC_%7C_AOS_%7C_Prox1_%7C_USLP-0F766E.svg)](docs/CCSDS_SAT_TTC_IP_Product_User_Guide.pdf)
[![Security](https://img.shields.io/badge/SDLS-AES--128--CTR_%26_GCM_(GHASH)-047857.svg)](rtl/ccsds_sdls_engine.sv)
[![Audit](https://img.shields.io/badge/RTL_Audit-60%2F60_Pass_%7C_3x_TMR-6D28D9.svg)](scripts/sv_rtl_audit.py)
[![Timing](https://img.shields.io/badge/Z7035_Stage_2-WNS_%2B0.316ns_%7C_0_Crit_Warn-15803D.svg)](docs/CCSDS_SAT_TTC_IP_v2_44_9_Verification_and_HW_Characterization_Report.pdf)
[![Silicon](https://img.shields.io/badge/ADRV9361--Z7035-21%2F21_HAL_%7C_Stage_3_PASS-15803D.svg)](docs/CCSDS_SAT_TTC_IP_v2_44_9_Verification_and_HW_Characterization_Report.pdf)
[![License](https://img.shields.io/badge/License-Apache_2.0-orange.svg)](LICENSE)

`CCSDS-SAT-TTC-IP` (`ccsds_sat_ttc_top`) is a technology-independent, full-duplex digital baseband modem, Forward Error Correction (FEC) codec, multi-protocol data link framer/deframer, closed-loop COP-1/COP-P ARQ engine, wideband regenerative PN ranging correlator, and inline NIST SP 800-38D `AES-128-GCM` cryptographic security core written in pure synthesizable IEEE 1800-2017 SystemVerilog (`60/60` files passing `scripts/sv_rtl_audit.py` with `0` errors and `0` warnings).

The core supports both zero-BRAM/zero-DSP baseline flight profiles (`BCH`/`Short-LDPC(128,64)`/`RS(255,223)`/`Conv K=7`) and full Phase 6–8 high-coding-gain profiles (`UL LDPC(512,256)`, `DL AR4JA LDPC`, `16-state Turbo`, and `Proximity-1 COP-P` with UG901 synchronous BRAM inference), and includes a complete **Vivado 2026.1.1 Block-Design, Post-Route Timing Closure, & JTAG Bring-Up Suite** verified on real [Analog Devices ADRV9361-Z7035 SOM](https://www.analog.com/en/resources/evaluation-hardware-and-software/evaluation-boards-kits/adrv9361-z7035.html) (`xc7z035ifbg676-2L`) + [ADRV1CRR-BOB](https://www.analog.com/en/resources/evaluation-hardware-and-software/evaluation-boards-kits/adrv1crr-bob.html) S-Band RF hardware.

---

## 1. Documentation & Verification Reports (`v2.44.9`)

| Document | Scope & Contents |
| :--- | :--- |
| **[Verification & Hardware Characterization Report (`v2.44.9`)](docs/CCSDS_SAT_TTC_IP_v2_44_9_Verification_and_HW_Characterization_Report.pdf)** | Full `v2.44.9` silicon & timing sign-off: Stage 2 Zynq-7035 post-route closure (`WNS +0.316 ns`, `WHS +0.029 ns`, `0` methodology critical warnings, `0` `CDC-1`), Stage 2A LVDS BIST, Stage 2C 9/9 RF Matrix & 21/21 PS7 C11 HAL, Stage 3 `2.20 GHz` RF characterization (`40–99 dB` dynamic range, 6-mode HIL waterfalls), RTL BER scorecard, and OOC True-$F_{\max}$. |
| **[Technical Capabilities & Verification Summary (`v2.44.9`)](docs/CCSDS_SAT_TTC_IP_Capabilities_and_Verification_Summary.pdf)** | Concise executive summary of dual-role architecture (`ROLE_MODE=0/1`), physical-layer & protocol capabilities (including Phase 6–8 FEC & Prox-1 COP-P), `ADRV9361-Z7035` S-Band silicon results, RTL BER scorecard, and Zynq-7035 / UltraScale timing & utilization. |
| **[Independent Audit Log & Remediation Record (`v2.44.9`)](docs/CCSDS_IP_AUDIT_AND_ACTION_PLAN.md)** | Complete chronological audit closure record from `v2.34.0` through `v2.44.9` covering all 6 independent review rounds, Phase 5–8 RTL integration, Stage 2 timing/CDC closure, and Stage 2A/2C/3 hardware sign-off. |
| **[Volume I — Product Guide & Hardware Integration Manual](docs/CCSDS_SAT_TTC_IP_Product_User_Guide.pdf)** | Module RTL inventory, compile-time generics, 4-clock timing architecture, port signal dictionary, AXI4-Lite register map, ISO C11 HAL SDK (`sw/ccsds_ttc_hal.h`), S-Band transceiver wiring/BOM, and regression execution guide. |
| **[Volume II — Engineering Architecture & Mathematical Monograph](docs/ccsds_ttc_ip_engineering_book.pdf)** | First-principles finite-field proofs ($GF(2^8)$ dual-basis, 16-bit unrolled CRC-16/32), Hsiao $(39,32)$ SECDED, Cycle-0 `FHP` induction proof, Two-Phase `FARM-1`/`SDLS` speculative commit, 17-tap 4-SPS CSD SRRC filter ($\alpha=0.35$), and $600\,\text{km}$ LEO link budgets. |

![Four-Clock Domain Architecture of ccsds_sat_ttc_top](docs/figures/fig1_top_level_architecture.png)

![Seven-Stage Uplink Receive and Downlink Transmit Signal Flow](docs/figures/fig_ul_dl_signal_flow.png)

---

## 2. Key Architectural Capabilities

* **Three Compile-Time Synthesizable Personas (`ROLE_MODE` sharing 78.6% of RTL):**
  * `ROLE_MODE = 0` (**Spacecraft Flight Transceiver**): Uplink `BCH(63,56)` SEC-DED & 4-phase `Short-LDPC(128,64)` / `LDPC(512,256)` decoders, 3x TMR `FARM-1` with 48-bit 24-hour flight-safe command-loss watchdog, 3x TMR Emergency `HCPD` (`VCID=63`), `Proximity-1` session/COP-P engine, and downlink dual-basis `RS(255,223)` ($I \in \{1..8\}$, implicit virtual fill $Q$), punctured `Conv(K=7)`, `16-state RSC Turbo`, and `AR4JA LDPC` encoders.
  * `ROLE_MODE = 1` (**Hardware Ground EGSE Transceiver**): Ground `FOP-1` Go-Back-$N$ command initiator with BC directives, `TC/CLTU` framer & `BCH(63,56)`/`LDPC(128,64)`/`LDPC(512,256)` encoder, pipelined $t=16$ Berlekamp-Massey/Chien/Forney `RS(255,223)` decoder, 64-state Radix-2 ACS soft Viterbi decoder, `AR4JA LDPC` & `16-state Turbo` decoders, and ground `TM/AOS/USLP/Prox-1` deframer with live `CLCW` extraction.
  * `ROLE_MODE = 2` (**Universal Crosslink & On-Orbit BIST**): Elaborates both flight and ground endpoints simultaneously.
* **Four Isolated Clock Domains & Radiation-Mitigated Memory Fabric:**
  * `clk_adc_iq` (`120 MHz` Baseband RF PHY, Phase 5 digital AGC, & PN Ranging), `clk_tc_safe` (`16 MHz` independent telecommand oscillator & emergency `HCPD`), `clk_sys` (`100 MHz` AXI4-Lite CSR `0x00..0x78`, `SDLS`, & packet layer), and `clk_tx_sym` (`50 MHz` high-watermark CADU & inner $K=7$ convolutional codec).
  * All CDC FIFOs (`rtl/ccsds_cdc_fifo_ecc.sv`) use a 1-entry registered FWFT output stage (`0` `CDC-1` paths) with combinational **Hsiao $(39,32)$ SECDED** and speculative pointer rollback (`u_rx_commit_cdc_fifo`).
* **Zero-Trust Two-Phase `FARM-1` $\leftrightarrow$ `SDLS` Speculative Commit (`CCSDS 355.0-B-2`):**
  * Prevents unauthenticated spoofed frames from advancing $V(R)$ or triggering `FARM-1` Lockout, supports full 64-SA provisioning (`0..63`), and enforces domain-separated 96-bit `AES-128-GCM` IVs ($\text{IV}_{96} = \{\texttt{16'hCC5D}, \text{SCID}[9:0], \text{VCID}[5:0], \text{Seq}[31:0], \texttt{32'h5344\_4C53}\}$).

---

## 3. Hardware Bring-Up on Analog Devices `ADRV9361-Z7035` + `ADRV1CRR-BOB` (Vivado 2026.1.1)

The repository provides a staged hardware bring-up workflow targeting the **Xilinx Zynq-7000 `xc7z035ifbg676-2L`** on the Analog Devices `ADRV9361-Z7035` SOM mounted on the `ADRV1CRR-BOB` breakout carrier while keeping `rtl/` 100% device- and vendor-agnostic:

* **Stage 1 (Verified in Z7035 Silicon — In-Fabric Baseband I/Q Loopback):** Instantiates both `ccsds_gnd_egse` (`ROLE_MODE=1` at `0x43C0_0000`) and `ccsds_sc_flight` (`ROLE_MODE=0` at `0x43C2_0000`) inside a Vivado 2026.1.1 Block Design (`system_stage1_loopback.bd`), cross-wiring their 16-bit baseband I/Q buses (`0` bit errors on Uplink `TOP_CMD1!!`, Downlink `SAT_TLM_OK` `RS(255,223)`, and closed-loop `CLCW = 0x01040001`).
* **Stage 2 (`v2.44.8` Post-Route Sign-Off — Physical AD9361 LVDS DDR + PL HIL + `0x3F5` Digital BIST & S-Band RF Loopback):** Instantiates both full Phase 6–8 transceivers, the PL HIL space channel emulator, and the standalone board-support bridge `board_support/adrv9361_z7035/ad9361_lvds_if_bridge.v` (`0x43C4_0000`) with 7-Series `IBUFDS`/`OBUFDS`, `IDDR`/`ODDR`, automatic 0.5-UI DDR phase alignment, dual-clock elastic sample FIFOs (`clk_adc_iq` $\leftrightarrow$ `ad9361_rx_clk` at `250 MHz`), and a 24-bit AD9361 SPI0 Master (`C11`/`B11`/`A13`/`A12`).
  * **Post-Route Timing (`v2.44.8`, `xc7z035ifbg676-2L`):** **`WNS = +0.316 ns`** (`0 / 168,082` failing), **`WHS = +0.029 ns`** (`0 / 166,655` failing), **`WPWS = +1.600 ns`** (`0 / 57,921` failing), **`0` Methodology Critical Warnings**, **`0` `CDC-1`**, **`0` `TIMING-9`**, **`0` `TIMING-24`**, **`0` `TIMING-47`**.
  * **Full Dual-Node + Phase 6–8 + HIL + Bridge Utilization (`xc7z035ifbg676-2L`):** `106,702` Slice LUTs (`62.07%`), `55,284` Slice Registers (`16.08%`, `0` latches), `32,454` Occupied Slices (`59.39%`), `29.5` Block RAM tiles (`5.90%`), `54` DSP48E1 slices (`6.00%`), `0` black boxes.
  * **Stage 2A & 2C Silicon Verification (`v2.44.8`):** Physical AD9361 LVDS DDR Digital BIST (`0x3F5=0x01`) passed bit-exact on both UL Ch1 and DL Ch2; **Stage 2C 9-Case S-Band 2200.00 MHz RF Matrix** passed **9 / 9 (`EDAC=0x0000`)** at `34 dB` external attenuation; **Stage 2C 21-Case Bare-Metal PS7 ARM Cortex-A9 C11 HAL** passed **21 / 21 (`EDAC=0x00000000`)** at `24 dB` external attenuation (including Proximity-1, COP-1 Go-Back-N, and Case 21 PL HIL Orbital Doppler/Rician/Fade).
* **Stage 3 (`v2.44.9` Hardware-in-the-Loop S-Band RF Characterization):** Verified on `ADRV9361-Z7035` at `2200.00 MHz`, `6.00 MSPS` (`1.50 MSym/s`, `10 dB` inline pad, `SQ=118 LSB`, `200 frames/pt`): **20/20** across all 8 analog TX attenuation steps (`30–89 dB` internal = `40–99 dB` total path loss), all 6 unclipped HIL waveform/FEC modes at **200/200**, `-60 kHz` CFO flip from `0/20` (`FLL=0`) to `20/20` (`FLL=1`) with linear NCO tracking to `±150 kHz`, `20/20` noise-only false-lock rejection, live LOS de-assertion (`CLCW 0x0108000D -> 0x0108C00D`), dynamic S-curve Doppler ramp (`19/20`), and `358` live RS(255,223) symbol corrections on `CSR 0x60`.

### 3.1 Running Stage 1 (PL Baseband Loopback) in Vivado 2026.1.1 & XSDB

```powershell
# 1. Build the Stage 1 Vivado 2026.1.1 Project & Block Design:
vivado -mode batch -source scripts/create_z7035_stage1_bd_loopback.tcl

# 2. Run the 1-command XSDB JTAG hardware loopback test:
xsdb scripts/run_z7035_stage1_xsdb_test.tcl
```

### 3.2 Building & Running Stage 2 & Stage 3 (AD9361 LVDS DDR + PL HIL + S-Band RF Characterization)

```powershell
# 1. One-time Stage 2 Vivado 2026.1.1 project creation (if not already present):
vivado -mode batch -source scripts/create_z7035_stage2_lvds_bist.tcl

# 2. Fail-fast Stage 2 synthesis, Explore implementation, timing/CDC/methodology sign-off & bitstream:
vivado -mode batch -source scripts/update_z7035_stage2_timing_fix.tcl

# 3. Run Stage 2A (AD9361 0x3F5 = 0x01 Digital BIST Loopback, RF cables disconnected):
xsdb scripts/run_z7035_stage2_bist_xsdb_test.tcl

# 4. Run Stage 2C 9-Case S-Band 2200.00 MHz RF Matrix (J2 TX1A -> 24..34 dB pad -> J1 RX1A):
xsdb scripts/run_z7035_stage2c_4sps_rf_matrix.tcl

# 5. Run Stage 2C 21-Case Extended Bare-Metal PS7 ARM Cortex-A9 C11 HAL (24 dB inline pad):
xsdb scripts/run_z7035_stage2c_hal_ps7.tcl

# 6. Run Stage 3 Calibrated Implementation Loss & S-Band RF Characterization (10 dB inline pad):
xsdb scripts/run_z7035_stage3_char_ps7.tcl
```

---

## 4. RTL Simulation, BER Benchmarks & 34,560-Trial RF Matrix Verification

### 4.1 Running Verification Stages (`Stages 2..12` & Negative Audit) in Vivado `xsim` or `Verilator`

```powershell
# Windows PowerShell / CMD with AMD Vivado xsim:
.\scripts\run_eda_sim.bat xsim 8    # Stage 8 : 5-Protocol Loopback + Real VCD Waveform Matcher
.\scripts\run_eda_sim.bat xsim 9    # Stage 9 : External spacepackets-py & PyCA cryptography NIST Vectors
.\scripts\run_eda_sim.bat xsim 10   # Stage 10: 5-Matrix Impaired-Channel Link-Closure Stress Suite
.\scripts\run_eda_sim.bat xsim 11   # Stage 11: Top-to-Top (ROLE=1 <-> ROLE=0) RF Baseband Link Testbench
.\scripts\run_eda_sim.bat xsim 12   # Stage 12: 550 km LEO Orbital Pass S-Curve Doppler & Deep-Fade Replay
```

```bash
# Linux / WSL using Makefile (supports SIM=xsim | verilator | questa | icarus):
make audit                          # Gate 1: Static IEEE 1800-2017 AST & Unused-Port Audit (60 .sv files)
make lint                           # Gate 2: Verilator Full-Hierarchy Synthesizable RTL Lint
make hal-test                       # Gate 3: Bare-Metal ISO C11 HAL SDK Unit Test (sw/test_ccsds_ttc_hal.c)
make sim SIM=verilator STAGE=11     # Gate 4: Cycle-Accurate SystemVerilog Simulation
```

### 4.2 Verification & RTL BER Benchmark Highlights

```powershell
# Launch 12 parallel Vivado xsim workers across all 5,760 valid CCSDS configurations x 6 channel profiles:
.\scripts\run_stage11_matrix_parallel.bat 12 6 progressive
```

![12-Worker Parallel xsim Matrix & Measured Two-Pass True Fmax](docs/figures/fig3_stage11_matrix_and_fmax.png)

| Verification Suite | Scope & Impairment Coverage | Measured Result |
| :--- | :--- | :--- |
| **Static RTL Audit (`sv_rtl_audit.py`)** | All 60 SystemVerilog RTL & testbench files (incl. Rule 7 unused-input sweep) | **PASS (`60/60`, `0` errors, `0` warnings)** |
| **Negative & Retraction Audit (`tb_negative_audit`)** | Red-first verification of PN ranging false-lock, FOP-1 lockout/window guard, LDPC(512,256) & CMD_LOSS watchdog | **PASS (`6/6` post-fix)** |
| **`Stages 2–9` & `Stage 2C`** | CRC-16/32, $GF(2^8)$, Hsiao SECDED, 5 protocols, `BCH`/`LDPC`/`RS`/`Viterbi`/`Turbo`/`AR4JA`, 3x TMR `FARM-1`/`HCPD`, AD9361 LVDS bridge, and [`spacepackets-py`](https://github.com/us-irs/spacepackets-py) + [`cryptography`](https://cryptography.io/) NIST `AES-128-CTR/GCM` vectors | **PASS (`100%` bit-exact match)** |
| **RTL BER Benchmark Scorecard (`BER = 1e-5`)** | 11 uncoded PHY waveforms + 4% CFO/`tau=2` sync stress + `Conv(K=7)`, `BCH(63,56)`, `RS(255,223)`, `Concat`, `LDPC(128,64)` | **PASS (BPSK `+0.086 dB`, QPSK `+0.285 dB`, OQPSK `+0.212 dB`, Viterbi `4.367 dB` vs `4.5 dB` CCSDS bound)** |
| **`Stage 11` 34,560-Trial RF Matrix** | 5,760 valid CCSDS configs $\times$ 6 profiles (`P0..P5`) across `39,306,240` I/Q samples (`23,040` pre-FEC errors) | **PASS (`34,560 / 34,560`, `0` post-FEC errors)** |
| **`Stage 12` LEO Orbital Pass (`CFG-1..6`)** | 28 Gardner phases ($\tau \in \{0..3\}$), S/X/Ka S-curve Doppler, PN ranging, $-16.5\,\text{dB}$ Rician deep fade + COP-1 recovery, `VCID=63` `HCPD` | **PASS (`0` lost or duplicate packets)** |
| **`ADRV9361-Z7035` Silicon (`Stage 2A/2C/3`)** | Physical LVDS BIST + `2200.00 MHz` S-Band 9-case RF Matrix + 21-case PS7 C11 HAL + Stage 3 A–D Characterization | **PASS (`9/9` + `21/21`, `20/20` across `40–99 dB` path loss, `6/6` HIL waterfalls)** |

---

## 5. Resource Utilization & Timing Closure

### 5.1 Standalone Core OOC Synthesis & True-$F_{\max}$ (`ROLE_MODE = 0`)

Baseline standalone core memory buffers map to **Distributed LUTRAMs (`RAM64M`)** with Hsiao $(39,32)$ SECDED scrubbing, and all matched filters use multiplier-free Canonical Signed-Digit (CSD) shift-add trees (`0` BRAMs, `0` DSPs in the baseline flight profile; optional Phase 6–8 `AR4JA LDPC` and `16-state Turbo` codecs infer canonical UG901 synchronous BRAMs):

| Synthesis Profile (`ROLE_MODE = 0`) | Total LUTs (Logic + LUTRAM) | Slice Flip-Flops | BRAM / DSP | Zynq-7020 (`53.2k` LUT6) | Zynq-7035 (`171.9k` LUT6) | Kintex UltraScale (`XQRKU060`) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Baseline Flight (`SDLS=1, LDPC=1`)** | **28,861** (`27.6k + 1.2k`) | **13,864** | **0 / 0** | `54.25%` | **`16.79%`** | `8.70%` |
| **BCH + GCM (`SDLS=1, LDPC=0`)** | **16,251** (`15.0k + 1.2k`) | **12,732** | **0 / 0** | `30.55%` | **`9.45%`** | `4.90%` |
| **Compact (`SDLS=0, LDPC=0`)** | **8,332** (`7.1k + 1.2k`) | **7,161** | **0 / 0** | `15.66%` | **`4.85%`** | `2.51%` |

| Clock Domain | Nominal Target | Zynq-7035 Stage 2 Post-Route (`v2.44.8`) | Slowest-Grade Zynq-7010 (`-1L`) OOC $F_{\max}$ | Kintex UltraScale (`XQRKU060`) OOC $F_{\max}$ |
| :--- | :---: | :---: | :---: | :---: |
| **`ad9361_rx_clk`** (Bridge) | `250.0 MHz` (`4.00 ns`) | **`WNS +0.591 ns / WHS +0.083 ns`** | — (Board Bridge) | — (Board Bridge) |
| **`clk_sys`** (`clk_out1`) | `100.0 MHz` (`10.0 ns`) | **`WNS +0.316 ns / WHS +0.051 ns`** | **`116.40 MHz`** | **`217.34 MHz`** |
| **`clk_adc_iq`** (`clk_out4`) | `120.0 MHz` (`8.33 ns`) | **`WNS +0.668 ns / WHS +0.030 ns`** | **`135.41 MHz`** | **`271.74 MHz`** |
| **`clk_tx_sym`** (`clk_out3`) | `50.0 MHz` (`20.0 ns`) | **`WNS +14.265 ns / WHS +0.074 ns`** | **`169.46 MHz`** | **`232.50 MHz`** |
| **`clk_tc_safe`** (`clk_out2`) | `16.0 MHz` (`62.5 ns`) | **`WNS +34.675 ns / WHS +0.062 ns`** | **`110.22 MHz`** | **`203.38 MHz`** |

### 5.2 Multi-Vendor Portability & Untested Target Implementation Note

> [!WARNING]
> **Physical Implementation Across FPGA Vendors:**  
> While all synthesizable RTL modules (`rtl/*.sv`) are written in vendor-neutral IEEE 1800-2017 SystemVerilog with zero proprietary hard macros (`UNISIM`, BRAM, or DSP primitives), physical synthesis, place-and-route, and static timing closure have only been executed and verified on **AMD/Xilinx 7-Series (`xc7z010`, `xc7z020`, `xc7z035`) and Kintex UltraScale (`xcku040` / `xqrku060`) in Vivado**. Porting to `LUT4` or non-Xilinx toolchains (Microchip Libero/Synplify for RTG4/PolarFire, Intel Quartus, Lattice Radiant, NanoXplore Impulse) requires translating Vivado `.xdc` queries to `.sdc`/`.pdc`, mapping Vivado attributes (`ASYNC_REG`, `ram_style`, `max_fanout`) to vendor equivalents, and verifying `3x TMR` voter preservation and synchronous/distributed RAM inference.

---

## 6. Repository Directory Structure

```text
ccsds_sat_ttc_ip/
├── rtl/                                      # Vendor-Neutral SV Modules + Channel Models + .v BD Wrapper
│   ├── ccsds_sat_ttc_top.sv                  # Top-level parameterized transceiver (ROLE_MODE = 0, 1, 2)
│   ├── ccsds_sat_ttc_bd_wrapper.v            # Verilog-2001 Vivado IP Integrator Module Reference wrapper
│   └── ...
├── board_support/                            # Platform-Specific Transceiver & Board-Support Wrappers
│   └── adrv9361_z7035/
│       └── ad9361_lvds_if_bridge.v           # AD9361 7-Series LVDS DDR + Elastic CDC + SPI0 Bridge (0x43C4_0000)
├── sw/                                       # Zero-Dependency Bare-Metal ISO C11 HAL SDK & PS7 Tests
│   ├── ccsds_ttc_hal.h / ccsds_ttc_hal.c     # Register-accurate HAL driver & Blue Book config validator
│   ├── test_ccsds_ttc_hal.c                  # Host/CI unit test suite for the C11 HAL SDK
│   ├── z7035_stage2b_rf_loopback_test.c      # Bare-metal Zynq-7035 ARM Cortex-A9 21-case RF HAL suite
│   └── z7035_stage3_char_test.c              # Bare-metal Zynq-7035 Stage 3 S-Band RF characterization suite
├── scripts/                                  # Simulation, Synthesis, Vivado 2026.1.1 BD & XSDB JTAG Scripts
│   ├── apply_stage2_cdc_constraints.tcl      # Scoped Stage 2 CDC & inter-MMCM timing constraints (0 TIMING-24/47)
│   ├── update_z7035_stage2_timing_fix.tcl    # Fail-fast Stage 2 synth/Explore impl/sign-off report & bitstream flow
│   ├── create_z7035_stage1_bd_loopback.tcl   # Stage 1 Vivado 2026.1.1 Block Design generator
│   ├── create_z7035_stage2_lvds_bist.tcl     # Stage 2 Vivado 2026.1.1 Block Design generator
│   ├── run_z7035_stage1_xsdb_test.tcl        # Stage 1 XSDB JTAG hardware loopback test
│   ├── run_z7035_stage2_bist_xsdb_test.tcl   # Stage 2A XSDB JTAG AD9361 SPI + LVDS BIST test
│   ├── run_z7035_stage2c_4sps_rf_matrix.tcl  # Stage 2C 9-case S-Band 2.20 GHz 4-SPS RF Matrix runner
│   ├── run_z7035_stage2c_hal_ps7.tcl         # Stage 2C 21-case PS7 ARM Cortex-A9 C11 HAL runner
│   ├── run_z7035_stage3_char_ps7.tcl         # Stage 3 S-Band RF characterization & implementation-loss runner
│   ├── run_stage11_matrix_parallel.py        # 12-worker parallel 34,560-trial full-chip RF matrix runner
│   ├── sv_rtl_audit.py                       # Static IEEE 1800-2017 RTL & testbench auditor (60/60 pass)
│   └── sync_from_gdrive.py / .bat            # Local Google Drive synchronization utility
├── docs/                                     # Verification Reports, Summary & Two-Volume Publication Suite
│   ├── CCSDS_SAT_TTC_IP_v2_44_9_Verification_and_HW_Characterization_Report.pdf
│   ├── CCSDS_SAT_TTC_IP_Capabilities_and_Verification_Summary.pdf
│   ├── CCSDS_IP_AUDIT_AND_ACTION_PLAN.md
│   ├── CCSDS_SAT_TTC_IP_Product_User_Guide.pdf
│   ├── ccsds_ttc_ip_engineering_book.pdf
│   └── figures/                              # Vector (.pdf) & Raster (.png) architectural block diagrams
├── constraints/                              # Timing & Board XDC Constraints
│   ├── ccsds_kintex_ultrascale.xdc
│   ├── adrv9361_z7035_bob_stage1.xdc
│   └── adrv9361_z7035_bob_stage2_lvds.xdc
├── tb/                                       # Self-Checking SystemVerilog Testbenches (Stages 2..12 + BER + Negative Audit)
└── reports/                                  # Measured STA, Utilization, BER Scorecard & Matrix JSON/CSV/PNG Reports
```
