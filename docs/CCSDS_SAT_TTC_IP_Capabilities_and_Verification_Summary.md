# CCSDS-SAT-TTC-IP: Technical Capabilities & Verification Summary

**Scope:** Unified Spacecraft Flight Transponder and Ground Electrical Ground Support Equipment (EGSE) IP Core — Architecture, Core Capabilities, S-Band RF Silicon Characterization, RTL BER Benchmarks, and Post-Route Timing Sign-Off (`v2.44.9`, December 19, 2026)  
**Target Platform:** `ADRV9361-Z7035` (`xc7z035ifbg676-2L`) + `ADRV1CRR-BOB`, Zynq-7000, and Space-Grade Kintex UltraScale (`XQRKU060`)

## 1. Executive Overview & Dual-Role Architecture

`CCSDS-SAT-TTC-IP` (`ccsds_sat_ttc_top`) is a technology-independent, full-duplex CCSDS Telemetry, Tracking, and Command (TT&C) baseband IP core written in pure synthesizable IEEE 1800-2017 SystemVerilog (`60/60` files passing `sv_rtl_audit.py` with `0` errors and `0` warnings). A single parameterized RTL codebase operates as a **Spacecraft Flight Transponder (`ROLE_MODE=0`)**, **Ground EGSE Terminal (`ROLE_MODE=1`)**, or **Universal Crosslink/BIST (`ROLE_MODE=2`)**, supporting both zero-BRAM/zero-DSP baseline flight profiles and full Phase 6–8 high-coding-gain FEC & Proximity-1 profiles.

| Capability Area | Spacecraft Flight Role (`ROLE_MODE = 0`) | Ground EGSE Role (`ROLE_MODE = 1`) |
| :--- | :--- | :--- |
| **Uplink / Telecommand** | Coherent RF receive, Phase 5 digital AGC, ASM sync, BCH(63,56) / LDPC(128,64) / LDPC(512,256) decode, TC/USLP/Prox-1 deframing, 3x TMR FARM-1 ARQ | Packetized TC/USLP/Prox-1 framing, FOP-1 Go-Back-N & BC directives, BCH/LDPC(128,64)/(512,256) CLTU encoding, 0x55 preamble + RF TX |
| **Downlink / Telemetry** | 8-VC priority arbiter, TM/AOS/USLP/Prox-1 framing, RS(255,223) / AR4JA LDPC / 16-state Turbo + punctured K=7 Conv, 4-SPS SRRC RF TX | 0x1ACFFC1D CADU bit-sliding sync, Viterbi + Dual-Basis RS(255,223) t=16, AR4JA LDPC & 16-state Turbo decoding, EDAC telemetry |
| **Link Security (SDLS)** | Two-phase `AES-128-CTR` & `AES-128-GCM` (128-bit GHASH) Rx verify/rollback, 64-SA FIFO, CSR `0x68` anti-replay readback | Symmetric `AES-128-CTR` & `AES-128-GCM` command encryption + telemetry authentication |
| **Ranging & Turnaround** | Regenerative 1024-chip integrate-and-dump T2B/T4B PN ranging + coherent S/X/Ka-band carrier turnaround | Wideband PN ranging correlation + asynchronous/coherent RF carrier tracking |
| **Emergency & Reliability** | Autonomous 16 MHz `clk_tc_safe`, VCID=63 HCPD, 48-bit 24h `CMD_LOSS` watchdog (`CSR 0x60[18]`), 3x TMR & SECDED FWFT FIFOs | Full AXI4-Lite observability (`0x00..0x78`), real-time CFO readback, RS EDAC counters, and link-lock status |

## 2. Core Functional Capabilities

### Physical Layer & Carrier Synchronization
- **Modulation & Line Coding:** Supports BPSK, QPSK, staggered OQPSK, and PCM/PM across NRZ-L, differential NRZ-M, and Bi-Phase-L (Manchester) waveforms, with programmable symbol-rate division, 3-stage pipelined digital AGC, and 1-SPS / 4-SPS 17-tap Root-Raised-Cosine (alpha = 0.35) pulse shaping and matched filtering.
- **Timing & Carrier Recovery:** Closed-loop 4-SPS Gardner symbol timing recovery locks across arbitrary fractional sample offsets (`tau = 0..3`), paired with an FLL-assisted Costas loop for wide cold-start frequency acquisition and orbital S-curve Doppler tracking.
- **Coherent Turnaround & Ranging:** Implements CCSDS 401.0-B-32 coherent turnaround ratios for S-Band (`240/221`), X-Band (`880/749`), Ka-Band Cat-B (`3344/749`), and Ka-Band Cat-A (`3360/749`), alongside 1024-chip integrate-and-dump regenerative T2B/T4B PN ranging.

### Multi-Protocol Framing, Error Correction & Security
- **CCSDS Protocols:** Full support for Telecommand (TC), Telemetry (TM with optional CUC On-Board Time), AOS (with GF(2^4) FHEC), Proximity-1 (CRC-32 + SCID-filtered session/COP-P engine), and USLP (configurable VCF count length), plus automated COP-1 (`FARM-1` / `FOP-1`) Go-Back-N ARQ and BC directives.
- **Forward Error Correction:** Uplink `BCH(63,56)` SEC-DED, `Short-LDPC(128,64)`, and `LDPC(512,256)`; Downlink `RS(255,223)` (t=16 dual-basis), punctured `Convolutional (K=7)` + Viterbi, `AR4JA LDPC`, and `16-state RSC Turbo` (`r = 1/2, 1/3, 1/4, 1/6`).
- **Inline SDLS & Radiation Mitigation:** NIST FIPS-197 / SP 800-38D `AES-128-CTR` and `AES-128-GCM` (128-bit GHASH) with 64-SA anti-replay protection and two-phase speculative commit/rollback; triple-modular redundancy (`3x TMR`) on critical state machines and Hsiao `(39,32)` SECDED protection across all clock-domain-crossing FIFOs.

## 3. S-Band RF Silicon Verification (`ADRV9361-Z7035`, `v2.44.8`–`v2.44.9`)

End-to-end validation on physical `ADRV9361-Z7035` (`xc7z035ifbg676-2L`) + `ADRV1CRR-BOB` hardware at `2200.00 MHz` S-Band (`6.00 MSPS` / `1.50 MSym/s`, 4-SPS SRRC):

- **Stage 2A & 2C Silicon Bring-Up (`v2.44.8`):** Physical AD9361 LVDS DDR Digital BIST (`0x3F5=0x01`) passed bit-exact on both UL Ch1 and DL Ch2; **Stage 2C 9-Case S-Band RF Matrix** passed **9 / 9 (`EDAC=0x0000`)** at `34 dB` external attenuation; **Stage 2C 21-Case Bare-Metal PS7 ARM Cortex-A9 C11 HAL** passed **21 / 21 (`EDAC=0x00000000`)** at `24 dB` external attenuation (including Proximity-1, COP-1 Go-Back-N, and Case 21 PL HIL Orbital Doppler/Rician/Fade).
- **Stage 3 Carrier Offset, Dynamic Range & Operational Integrity (`v2.44.9`, `10 dB` inline pad, `SQ=118 LSB`):** Achieved **20 / 20 frame closure across all 8 AD9361 TX attenuation steps** (`30.00–89.00 dB` internal = `40–99 dB` total path loss), `±40 kHz` at `20/20`, `-60 kHz` flipping from `0/20` (`FLL=0`) to `20/20` (`FLL=1`) across 16B/32B/64B preambles with linear NCO tracking to `±150 kHz`, `20/20` noise-only false-lock rejections, live LOS de-assertion (`CLCW 0x0108000D -> 0x0108C00D`), `19/20` S-curve Doppler ramp, and `358` live RS(255,223) corrections on `CSR 0x60`.

| Stage 3 Hardware RF Mode (`v2.44.9`) | Link Direction & Coding | 100% Closure (`200/200`) | Measured Waterfall Roll-Off |
| :--- | :--- | :---: | :--- |
| **UL BPSK + BCH** | Uplink, NRZ-L, BCH(63,56) | `Eb/N0 >= 5.71 dB` | `179/200` at `3.68 dB` (`52/200` at `1.63 dB`) |
| **UL BPSK + Short-LDPC** | Uplink, NRZ-L, LDPC(128,64) | `Es/N0 >= 5.19 dB` | `198/200` at `3.16 dB` (`168/200` at `1.11 dB`) |
| **UL BPSK NRZ-M + BCH** | Uplink, differential NRZ-M, BCH(63,56) | `Eb/N0 >= 9.45 dB` | `192/200` at `7.57 dB` (`164/200` at `5.93 dB`) |
| **UL QPSK + BCH** | Uplink, 2-bit/sym, BCH(63,56) | `Eb/N0 >= 7.34 dB` | `198/200` at `5.70 dB` (`161/200` at `3.67 dB`) |
| **UL OQPSK + BCH** | Uplink, `Ts/2` staggered, BCH(63,56) | `Eb/N0 >= 9.31 dB` | `195/200` at `7.43 dB` (`192/200` at `5.78 dB`) |
| **DL BPSK + RS + Viterbi** | Downlink, RS(255,223) + Conv K=7 | `Es/N0 >= 6.85 dB` | `197/200` at `5.21 dB` (`182/200` at `3.18 dB`) |

## 4. RTL BER Benchmarks, Full-Matrix Stress & Post-Route Timing Sign-Off (`v2.44.8`–`v2.44.9`)

- **RTL BER Benchmark Scorecard (`BER = 1e-5`):** Uncoded RTL modem implementation loss vs. ideal theory is `+0.086 dB` (`BPSK Bi-Phi-L`, `9.676 dB`), `+0.165 dB` (`BPSK NRZ-L`, `9.755 dB`), `+0.285 dB` (`QPSK Bi-Phi-L`, `9.875 dB`), `+0.212 dB` (`OQPSK Bi-Phi-L`, `9.802 dB`), and `+0.309 dB` (`PCM-PM Bi-Phi-L`, `12.909 dB`). Coded `Conv(K=7)` Viterbi reaches `BER = 1e-5` at `4.367 dB` (`-0.133 dB` ahead of the `4.5 dB` CCSDS bound), and `BCH(63,56)` at `8.816 dB`.
- **Standards Interoperability & 34,560-Trial RF Matrix:** Verified bit-exact against independent reference vectors for CCSDS TC/USLP/TM framing, NIST `AES-128-CTR/GCM`, Dual-Basis `RS(255,223)`, and `LDPC(128,64)`. Passed **6/6** negative-audit retraction checks, **5,760 / 5,760** bidirectional RF configs, and **34,560 / 34,560** progressive Monte Carlo trials (`23,040` pre-FEC errors -> `0` post-FEC errors, `BER = 0.0`).
- **Stage 2 Zynq-7035 Post-Route Sign-Off (`v2.44.8`, Vivado 2026.1.1, `xc7z035ifbg676-2L`):** Full dual-node Phase 6–8 system (Flight + EGSE + AR4JA LDPC + 16-state Turbo + Prox-1 COP-P + PL HIL + `250 MHz` AD9361 LVDS DDR Bridge) closes post-route timing cleanly with **`WNS = +0.316 ns`** (`0 / 168,082` failing), **`WHS = +0.029 ns`** (`0 / 166,655` failing), **`WPWS = +1.600 ns`** (`0 / 57,921` failing), **`0` Methodology Critical Warnings**, **`0` `CDC-1`**, and **`0` `TIMING-9`/`24`/`47`**. Routed utilization is `106,702` LUTs (`62.07%`), `55,284` FFs (`16.08%`, `0` latches), `29.5` BRAM tiles (`5.90%`), and `54` DSP48E1 slices (`6.00%`).
- **Standalone Baseline Footprint & OOC True-Fmax:** Baseline standalone `ccsds_sat_ttc_top` (`ROLE_MODE = 0`, `SDLS = 1`, `LDPC = 1`) synthesizes to **28,861 Slice LUTs** and **13,864 Slice Flip-Flops** (`0` BRAMs, `0` DSPs) — `54.25%` of `xc7z020`, `16.79%` of `xc7z035`, and `8.70%` of `xqrku060` (compact builds fit in `8,332` LUTs), achieving **203.38–271.74 MHz** OOC True-Fmax across all four clock domains on Kintex UltraScale.
