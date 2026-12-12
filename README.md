# CCSDS-SAT-TTC-IP (`v2.43.71`)
**Radiation-Mitigated Multi-Protocol Spacecraft Flight (`ROLE_MODE=0`), Hardware Ground EGSE (`ROLE_MODE=1`), and Universal Crosslink/BIST (`ROLE_MODE=2`) TT&C Transceiver IP Core**

[![Standard](https://img.shields.io/badge/IEEE_1800--2017-SystemVerilog-blue.svg)](rtl/ccsds_sat_ttc_top.sv)
[![Protocols](https://img.shields.io/badge/CCSDS-TM_%7C_TC_%7C_AOS_%7C_Prox1_%7C_USLP-0F766E.svg)](docs/CCSDS_SAT_TTC_IP_Product_User_Guide.pdf)
[![Security](https://img.shields.io/badge/SDLS-AES--128--CTR_%26_GCM_(GHASH)-047857.svg)](rtl/ccsds_sdls_engine.sv)
[![Hardware](https://img.shields.io/badge/FPGA-0_BRAM_%7C_0_DSP_%7C_3x_TMR-6D28D9.svg)](docs/ccsds_ttc_ip_engineering_book.pdf)
[![Timing](https://img.shields.io/badge/Z7035_Stage_2-WNS_%2B0.439ns_%7C_0_Crit_Warn-15803D.svg)](docs/CCSDS_SAT_TTC_IP_v2_43_71_Verification_and_HW_Characterization_Report.pdf)
[![License](https://img.shields.io/badge/License-Apache_2.0-orange.svg)](LICENSE)

`CCSDS-SAT-TTC-IP` (`ccsds_sat_ttc_top`) is a technology-independent, full-duplex digital baseband modem, Forward Error Correction (FEC) codec, multi-protocol data link framer/deframer, closed-loop COP-1/COP-P ARQ engine, wideband regenerative PN ranging correlator, and inline NIST SP 800-38D `AES-128-GCM` cryptographic security core written in pure synthesizable IEEE 1800-2017 SystemVerilog (`47/47` files passing `scripts/sv_rtl_audit.py` with `0` errors and `0` warnings).

The standalone `ccsds_sat_ttc_top` RTL core requires **0 Block RAMs (`0 RAMB36`)** and **0 DSP slices (`0 DSP48E1/E2`)**—eliminating hard-macro Single-Event Functional Interrupts (SEFIs) in radiation environments—and includes a complete **Vivado 2026.1.1 Block-Design, Post-Route Timing Closure, & JTAG Bring-Up Suite** for the [Analog Devices ADRV9361-Z7035 SOM](https://www.analog.com/en/resources/evaluation-hardware-and-software/evaluation-boards-kits/adrv9361-z7035.html) (`xc7z035ifbg676-2L`) + [ADRV1CRR-BOB](https://www.analog.com/en/resources/evaluation-hardware-and-software/evaluation-boards-kits/adrv1crr-bob.html) breakout carrier.

---

## 1. Documentation & Verification Reports (`v2.43.71`)

| Document | Scope & Contents |
| :--- | :--- |
| **[Verification & Hardware Characterization Report (`v2.43.71`)](docs/CCSDS_SAT_TTC_IP_v2_43_71_Verification_and_HW_Characterization_Report.pdf)** | Full `v2.43.71` sign-off: Stage 2 Zynq-7035 post-route timing closure (`WNS +0.439 ns`, `WHS +0.046 ns`, `0` methodology critical warnings), CDC audit, RTL BER benchmark scorecard, Stage 3 AD9361 RF characterization, Stages 1–12 + 2C `xsim` regression, and OOC True-$F_{\max}$. |
| **[Technical Capabilities & Verification Summary (`v2.43.71`)](docs/CCSDS_SAT_TTC_IP_Capabilities_and_Verification_Summary.pdf)** | Concise executive summary of dual-role architecture (`ROLE_MODE=0/1`), physical-layer & protocol capabilities, ADRV9361-Z7035 RF hardware metrics, RTL BER scorecard, and Zynq-7035 / UltraScale timing & utilization. |
| **[Volume I — Product Guide & Hardware Integration Manual](docs/CCSDS_SAT_TTC_IP_Product_User_Guide.pdf)** | Module RTL inventory, compile-time generics, 4-clock timing architecture, port signal dictionary, `0x00..0x64` register map, ISO C11 HAL SDK (`sw/ccsds_ttc_hal.h`), S-Band transceiver wiring/BOM, and regression execution guide. |
| **[Volume II — Engineering Architecture & Mathematical Monograph](docs/ccsds_ttc_ip_engineering_book.pdf)** | First-principles finite-field proofs ($GF(2^8)$ dual-basis, 16-bit unrolled CRC-16/32), Hsiao $(39,32)$ SECDED, Cycle-0 `FHP` induction proof, Two-Phase `FARM-1`/`SDLS` speculative commit, 17-tap 4-SPS CSD SRRC filter ($\alpha=0.35$), and $600\,\text{km}$ LEO link budgets. |

![Four-Clock Domain Architecture of ccsds_sat_ttc_top](docs/figures/fig1_top_level_architecture.png)

![Seven-Stage Uplink Receive and Downlink Transmit Signal Flow](docs/figures/fig_ul_dl_signal_flow.png)

---

## 2. Key Architectural Capabilities

* **Three Compile-Time Synthesizable Personas (`ROLE_MODE` sharing 78.6% of RTL):**
  * `ROLE_MODE = 0` (**Spacecraft Flight Transceiver**): Uplink `BCH(63,56)` SEC-DED & 4-phase `Short-LDPC(128,64)` Soft-OMS decoders, 3x TMR `FARM-1`, 3x TMR Emergency `HCPD` (`VCID=63`), and downlink dual-basis `RS(255,223)` ($I \in \{1..8\}$, implicit virtual fill $Q$) & 16-state RSC Turbo / AR4JA encoders.
  * `ROLE_MODE = 1` (**Hardware Ground EGSE Transceiver**): Ground `FOP-1` Go-Back-$N$ command initiator, `TC/CLTU` framer & `BCH(63,56)`/`LDPC(128,64)` encoder, pipelined $t=16$ Berlekamp-Massey/Chien/Forney `RS(255,223)` decoder, 64-state Radix-2 ACS soft Viterbi decoder, and ground `TM/AOS` deframer with live `CLCW` extraction.
  * `ROLE_MODE = 2` (**Universal Crosslink & On-Orbit BIST**): Elaborates both flight and ground endpoints simultaneously.
* **Four Isolated Clock Domains & Zero-BRAM/Zero-DSP Core Footprint:**
  * `clk_adc_iq` (`120 MHz` Baseband RF PHY & PN Ranging), `clk_tc_safe` (`16 MHz` independent telecommand oscillator & emergency `HCPD`), `clk_sys` (`100 MHz` AXI4-Lite CSR, `SDLS`, & packet layer), and `clk_tx_sym` (`50 MHz` high-watermark CADU & inner $K=7$ convolutional codec).
  * All CDC FIFOs (`rtl/ccsds_cdc_fifo_ecc.sv`) and lookup buffers (`sa_seq_ram`, `info_buf`, `egse_pkt_buf_q`) infer **Distributed LUTRAMs (`RAM64M`)** protected by combinational **Hsiao $(39,32)$ SECDED** with speculative pointer rollback (`u_rx_commit_cdc_fifo`).
* **Zero-Trust Two-Phase `FARM-1` $\leftrightarrow$ `SDLS` Speculative Commit (`CCSDS 355.0-B-2`):**
  * Prevents unauthenticated spoofed frames from advancing $V(R)$ or triggering `FARM-1` Lockout, while enforcing domain-separated 96-bit `AES-128-GCM` IVs ($\text{IV}_{96} = \{\texttt{16'hCC5D}, \text{SCID}[9:0], \text{VCID}[5:0], \text{Seq}[31:0], \texttt{32'h5344\_4C53}\}$).

---

## 3. Hardware Bring-Up on Analog Devices `ADRV9361-Z7035` + `ADRV1CRR-BOB` (Vivado 2026.1.1)

The repository provides a staged hardware bring-up workflow targeting the **Xilinx Zynq-7000 `xc7z035ifbg676-2L`** on the Analog Devices `ADRV9361-Z7035` SOM mounted on the `ADRV1CRR-BOB` breakout carrier while keeping `rtl/` 100% device- and vendor-agnostic:

* **Stage 1 (Verified in Z7035 Silicon — In-Fabric Baseband I/Q Loopback):** Instantiates both `ccsds_gnd_egse` (`ROLE_MODE=1` at `0x43C0_0000`) and `ccsds_sc_flight` (`ROLE_MODE=0` at `0x43C2_0000`) inside a Vivado 2026.1.1 Block Design (`system_stage1_loopback.bd`), cross-wiring their 16-bit baseband I/Q buses (`0` bit errors on Uplink `TOP_CMD1!!`, Downlink `SAT_TLM_OK` `RS(255,223)`, and closed-loop `CLCW = 0x01040001`).
* **Stage 2 (`v2.43.71` Post-Route Sign-Off — Physical AD9361 LVDS DDR + PL HIL + `0x3F5` Digital BIST & S-Band RF Loopback):** Instantiates both transceivers, the PL HIL space channel emulator, and the standalone board-support bridge `board_support/adrv9361_z7035/ad9361_lvds_if_bridge.v` (`0x43C4_0000`) with 7-Series `IBUFDS`/`OBUFDS`, `IDDR`/`ODDR`, automatic 0.5-UI DDR phase alignment, dual-clock elastic sample FIFOs (`clk_adc_iq` $\leftrightarrow$ `ad9361_rx_clk` at `250 MHz`), and a 24-bit AD9361 SPI0 Master (`C11`/`B11`/`A13`/`A12`).
  * **Post-Route Timing (`v2.43.71`, `xc7z035ifbg676-2L`):** **`WNS = +0.439 ns`** (`0 / 143,354` failing), **`WHS = +0.046 ns`** (`0 / 142,267` failing), **`WPWS = +1.600 ns`** (`0 / 47,127` failing), **`0` Methodology Critical Warnings**, **`0` `TIMING-24`**, **`0` `TIMING-47`**.
  * **Full Dual-Node + HIL + Bridge Utilization (`xc7z035ifbg676-2L`):** `83,140` Slice LUTs (`48.37%`), `44,559` Slice Registers (`12.96%`, `0` latches), `8` Block RAM tiles (`1.60%`), `48` DSP48E1 slices (`5.33%`).
* **Stage 3 (Hardware-in-the-Loop S-Band RF Characterization):** Verified on `ADRV9361-Z7035` at `6.00 MSPS` (`1.50 MSym/s`, 200 frames/point): `±120 kHz` asynchronous RFPLL CFO lock (`19–20/20`, >2x LEO S-Band Doppler), all 6 unclipped HIL waveform/FEC modes at `200/200`, `45–89 dB` TX attenuation dynamic range, `20/20` noise-only false-lock rejection, live LOS de-assertion, dynamic S-curve Doppler ramp (`19/20`), and `376` live RS(255,223) symbol corrections on `CSR 0x60`.

### 3.1 Running Stage 1 (PL Baseband Loopback) in Vivado 2026.1.1 & XSDB

```powershell
# 1. Build the Stage 1 Vivado 2026.1.1 Project & Block Design:
vivado -mode batch -source scripts/create_z7035_stage1_bd_loopback.tcl

# 2. Run the 1-command XSDB JTAG hardware loopback test:
xsdb scripts/run_z7035_stage1_xsdb_test.tcl
```

### 3.2 Building & Running Stage 2 (AD9361 LVDS DDR + PL HIL + BIST / S-Band RF Loopback)

```powershell
# 1. One-time Stage 2 Vivado 2026.1.1 project creation (if not already present):
vivado -mode batch -source scripts/create_z7035_stage2_lvds_bist.tcl

# 2. Fail-fast Stage 2 synthesis, Explore implementation, timing/CDC/methodology sign-off & bitstream:
vivado -mode batch -source scripts/update_z7035_stage2_timing_fix.tcl

# 3. Run Stage 2A (AD9361 0x3F5 = 0x01 Digital BIST Loopback):
xsdb scripts/run_z7035_stage2_bist_xsdb_test.tcl

# 4. Run Stage 2B (External S-Band 2200.00 MHz SMA Coax RF Loopback, 0x3F5 = 0x00, 20..30 dB inline attenuator):
xsdb scripts/run_z7035_stage2b_rf_loopback_xsdb_test.tcl
```

---

## 4. RTL Simulation, BER Benchmarks & 34,560-Trial RF Matrix Verification

### 4.1 Running Verification Stages (`Stages 2..12`) in Vivado `xsim` or `Verilator`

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
make audit                          # Gate 1: Static IEEE 1800-2017 AST & Hierarchy Audit (47 .sv files)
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
| **Static RTL Audit (`sv_rtl_audit.py`)** | All 47 SystemVerilog RTL & testbench files | **PASS (`47/47`, `0` errors, `0` warnings)** |
| **`Stages 2–9` & `Stage 2C`** | CRC-16/32, $GF(2^8)$, Hsiao SECDED, 5 protocols, `BCH`/`LDPC`/`RS`/`Viterbi`, 3x TMR `FARM-1`/`HCPD`, AD9361 LVDS bridge, and [`spacepackets-py`](https://github.com/us-irs/spacepackets-py) + [`cryptography`](https://cryptography.io/) NIST `AES-128-CTR/GCM` vectors | **PASS (`100%` bit-exact match)** |
| **RTL BER Benchmark Scorecard (`BER = 1e-5`)** | 11 uncoded PHY waveforms + 4% CFO/`tau=2` sync stress + `Conv(K=7)`, `BCH(63,56)`, `RS(255,223)`, `Concat`, `LDPC(128,64)` | **PASS (BPSK `+0.086 dB`, QPSK `+0.285 dB`, OQPSK `+0.212 dB`, Viterbi `4.367 dB` vs `4.5 dB` CCSDS bound)** |
| **`Stage 11` 34,560-Trial RF Matrix** | 5,760 valid CCSDS configs $\times$ 6 profiles (`P0..P5`) across `39,306,240` I/Q samples (`23,040` pre-FEC errors) | **PASS (`34,560 / 34,560`, `0` post-FEC errors)** |
| **`Stage 12` LEO Orbital Pass (`CFG-1..6`)** | 28 Gardner phases ($\tau \in \{0..3\}$), S/X/Ka S-curve Doppler, PN ranging, $-16.5\,\text{dB}$ Rician deep fade + COP-1 recovery, `VCID=63` `HCPD` | **PASS (`0` lost or duplicate packets)** |

---

## 5. Resource Utilization & Timing Closure

### 5.1 Standalone Core OOC Synthesis & True-$F_{\max}$ (`ROLE_MODE = 0`)

All standalone core memory buffers map to **Distributed LUTRAMs (`RAM64M`)** with Hsiao $(39,32)$ SECDED scrubbing, and all matched filters use multiplier-free Canonical Signed-Digit (CSD) shift-add trees (`0` BRAMs, `0` DSPs):

| Synthesis Profile (`ROLE_MODE = 0`) | Total LUTs (Logic + LUTRAM) | Slice Flip-Flops | BRAM / DSP | Zynq-7020 (`53.2k` LUT6) | Zynq-7035 (`171.9k` LUT6) | Kintex UltraScale (`XQRKU060`) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Full Flight (`SDLS=1, LDPC=1`)** | **28,861** (`27.6k + 1.2k`) | **13,864** | **0 / 0** | `54.25%` | **`16.79%`** | `8.70%` |
| **BCH + GCM (`SDLS=1, LDPC=0`)** | **16,251** (`15.0k + 1.2k`) | **12,732** | **0 / 0** | `30.55%` | **`9.45%`** | `4.90%` |
| **Compact (`SDLS=0, LDPC=0`)** | **8,332** (`7.1k + 1.2k`) | **7,161** | **0 / 0** | `15.66%` | **`4.85%`** | `2.51%` |

| Clock Domain | Nominal Target | Zynq-7035 Stage 2 Post-Route (`v2.43.71`) | Slowest-Grade Zynq-7010 (`-1L`) OOC $F_{\max}$ | Kintex UltraScale (`XQRKU060`) OOC $F_{\max}$ |
| :--- | :---: | :---: | :---: | :---: |
| **`ad9361_rx_clk`** (Bridge) | `250.0 MHz` (`4.00 ns`) | **`WNS +0.536 ns / WHS +0.077 ns`** | — (Board Bridge) | — (Board Bridge) |
| **`clk_sys`** (`clk_out1`) | `100.0 MHz` (`10.0 ns`) | **`WNS +1.172 ns / WHS +0.049 ns`** | **`116.40 MHz`** | **`217.34 MHz`** |
| **`clk_adc_iq`** (`clk_out4`) | `120.0 MHz` (`8.33 ns`) | **`WNS +0.645 ns / WHS +0.046 ns`** | **`135.41 MHz`** | **`271.74 MHz`** |
| **`clk_tx_sym`** (`clk_out3`) | `50.0 MHz` (`20.0 ns`) | **`WNS +13.430 ns / WHS +0.109 ns`** | **`169.46 MHz`** | **`232.50 MHz`** |
| **`clk_tc_safe`** (`clk_out2`) | `16.0 MHz` (`62.5 ns`) | **`WNS +20.287 ns / WHS +0.064 ns`** | **`110.22 MHz`** | **`203.38 MHz`** |

### 5.2 Multi-Vendor Portability & Untested Target Implementation Note

> [!WARNING]
> **Physical Implementation Across FPGA Vendors:**  
> While all synthesizable RTL modules (`rtl/*.sv`) are written in vendor-neutral IEEE 1800-2017 SystemVerilog with zero proprietary hard macros (`UNISIM`, BRAM, or DSP primitives), physical synthesis, place-and-route, and static timing closure have only been executed and verified on **AMD/Xilinx 7-Series (`xc7z010`, `xc7z020`, `xc7z035`) and Kintex UltraScale (`xcku040` / `xqrku060`) in Vivado**. Porting to `LUT4` or non-Xilinx toolchains (Microchip Libero/Synplify for RTG4/PolarFire, Intel Quartus, Lattice Radiant, NanoXplore Impulse) requires translating Vivado `.xdc` queries to `.sdc`/`.pdc`, mapping Vivado attributes (`ASYNC_REG`, `ram_style`, `max_fanout`) to vendor equivalents, and verifying `3x TMR` voter preservation and asynchronous-read LUTRAM inference.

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
│   └── z7035_stage1_ps7_loopback_test.c      # Bare-metal Zynq-7035 ARM Cortex-A9 loopback test
├── scripts/                                  # Simulation, Synthesis, Vivado 2026.1.1 BD & XSDB JTAG Scripts
│   ├── apply_stage2_cdc_constraints.tcl      # Scoped Stage 2 CDC & inter-MMCM timing constraints (0 TIMING-24/47)
│   ├── update_z7035_stage2_timing_fix.tcl    # Fail-fast Stage 2 synth/Explore impl/sign-off report & bitstream flow
│   ├── create_z7035_stage1_bd_loopback.tcl   # Stage 1 Vivado 2026.1.1 Block Design generator
│   ├── create_z7035_stage2_lvds_bist.tcl     # Stage 2 Vivado 2026.1.1 Block Design generator
│   ├── run_z7035_stage1_xsdb_test.tcl        # Stage 1 XSDB JTAG hardware loopback test
│   ├── run_z7035_stage2_bist_xsdb_test.tcl   # Stage 2A XSDB JTAG AD9361 SPI + LVDS BIST test
│   ├── run_z7035_stage2b_rf_loopback_xsdb_test.tcl # Stage 2B XSDB JTAG S-Band 2.20 GHz External RF Loopback test
│   ├── run_stage11_matrix_parallel.py        # 12-worker parallel 34,560-trial full-chip RF matrix runner
│   ├── sv_rtl_audit.py                       # Static IEEE 1800-2017 RTL & testbench auditor (47/47 pass)
│   └── sync_from_gdrive.py / .bat            # Local Google Drive synchronization utility
├── docs/                                     # Verification Reports, Summary & Two-Volume Publication Suite
│   ├── CCSDS_SAT_TTC_IP_v2_43_71_Verification_and_HW_Characterization_Report.pdf
│   ├── CCSDS_SAT_TTC_IP_Capabilities_and_Verification_Summary.pdf
│   ├── CCSDS_SAT_TTC_IP_Product_User_Guide.pdf
│   ├── ccsds_ttc_ip_engineering_book.pdf
│   └── figures/                              # Vector (.pdf) & Raster (.png) architectural block diagrams
├── constraints/                              # Timing & Board XDC Constraints
│   ├── ccsds_kintex_ultrascale.xdc
│   ├── adrv9361_z7035_bob_stage1.xdc
│   └── adrv9361_z7035_bob_stage2_lvds.xdc
├── tb/                                       # Self-Checking SystemVerilog Testbenches (Stages 2..12 + BER + Bridge)
└── reports/                                  # Measured STA, Utilization, BER Scorecard & Matrix JSON/CSV/PNG Reports
```
