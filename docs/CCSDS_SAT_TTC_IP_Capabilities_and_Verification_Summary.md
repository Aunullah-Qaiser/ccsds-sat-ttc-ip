# CCSDS-SAT-TTC-IP: Technical Capabilities & Verification Summary

**Scope:** Unified Spacecraft Flight Transponder and Ground Electrical Ground Support Equipment (EGSE) IP Core — Architecture, Core Capabilities, RF Hardware Characterization, and Standards Verification (`v2.43.6`)  
**Target Platform:** `ADRV9361-Z7035` (`xc7z035ifbg676-2L`) + `ADRV1CRR-BOB`, Zynq-7000, and Space-Grade Kintex UltraScale (`XQRKU060`)

## 1. Executive Overview & Dual-Role Architecture

`CCSDS-SAT-TTC-IP` (`ccsds_sat_ttc_top`) is a technology-independent, full-duplex CCSDS Telemetry, Tracking, and Command (TT&C) baseband IP core written in synthesizable IEEE 1800-2017 SystemVerilog. Designed with **0 Block RAMs** and **0 DSP slices** to eliminate hard-macro Single-Event Functional Interrupts (SEFIs), a single parameterized RTL codebase operates seamlessly as either a **Spacecraft Flight Transponder** or a **Ground EGSE Terminal**.

| Capability Area | Spacecraft Flight Role (`ROLE_MODE = 0`) | Ground EGSE Role (`ROLE_MODE = 1`) |
| :--- | :--- | :--- |
| **Uplink / Telecommand** | Coherent RF receive, ASM sync, BCH(63,56) / Short-LDPC(128,64) decode, TC/USLP/Prox-1 deframing, 3× TMR FARM-1 ARQ | Packetized TC/USLP/Prox-1 framing, FOP-1 Go-Back-N retransmission, BCH/LDPC CLTU encoding, 0x55 preamble + RF modulation |
| **Downlink / Telemetry** | 8-VC priority arbiter, TM/AOS/USLP/Prox-1 framing, RS(255,223) / LDPC / Turbo + K=7 Conv encoding, 4-SPS SRRC RF TX | 0x1ACFFC1D CADU bit-sliding sync, Viterbi + Dual-Basis RS(255,223) t=16 decoding, EDAC symbol error telemetry, packet reassembly |
| **Link Security (SDLS)** | Two-phase `AES-128-CTR` & `AES-128-GCM` (128-bit GHASH) Rx verify/rollback + Tx encryption | Symmetric `AES-128-CTR` & `AES-128-GCM` command encryption + telemetry authentication |
| **Ranging & Turnaround** | Regenerative T2B/T4B PN ranging + coherent S/X/Ka-band carrier turnaround | Wideband PN ranging correlation + asynchronous/coherent RF carrier tracking |
| **Emergency & Reliability** | Autonomous 16 MHz command clock (`clk_tc_safe`), VCID=63 hardware pulse decode (HCPD), 3× TMR & SECDED FIFOs | Full AXI4-Lite observability (`0x00..0x64`), real-time CFO readback, RS EDAC counters, and link-lock status |

---

## 2. Core Functional Capabilities

### Physical Layer & Carrier Synchronization
- **Modulation & Line Coding:** Supports BPSK, QPSK, staggered OQPSK, and PCM/PM across NRZ-L, differential NRZ-M, and Bi-Phase-L (Manchester) waveforms, with programmable symbol-rate division and 1-SPS / 4-SPS 17-tap Root-Raised-Cosine ($\alpha = 0.35$) pulse shaping and matched filtering.
- **Timing & Carrier Recovery:** Closed-loop 4-SPS Gardner symbol timing recovery locks across arbitrary fractional sample offsets (`tau = 0..3`), paired with an FLL-assisted Costas loop for wide cold-start frequency acquisition and orbital S-curve Doppler tracking.
- **Coherent Turnaround & Ranging:** Implements CCSDS 401.0-B-32 coherent turnaround ratios for S-Band (`240/221`), X-Band (`880/749`), Ka-Band Cat-B (`3344/749`), and Ka-Band Cat-A (`3360/749`), alongside regenerative T2B and T4B PN ranging.

### Multi-Protocol Framing, Error Correction & Security
- **CCSDS Protocols:** Full support for Telecommand (TC), Telemetry (TM with optional CUC On-Board Time), AOS (with GF(2⁴) FHEC), Proximity-1 (CRC-32 + COP-P), and USLP, plus automated COP-1 (`FARM-1` / `FOP-1`) Go-Back-N ARQ recovery.
- **Forward Error Correction:** Uplink `BCH(63,56)` SEC-DED and `LDPC(128,64)`; Downlink `RS(255,223)` ($t=16$ dual-basis), concatenated `Convolutional (K=7, r=1/2)` + Viterbi, and `Turbo / AR4JA LDPC` (`r = 1/2, 1/3, 1/4, 1/6`).
- **Inline SDLS & Radiation Mitigation:** NIST FIPS-197 / SP 800-38D `AES-128-CTR` and `AES-128-GCM` (128-bit GHASH) with anti-replay protection and two-phase speculative commit/rollback; triple-modular redundancy (`3× TMR`) on critical state machines and Hsiao `(39,32)` SECDED protection across all clock-domain-crossing FIFOs.

---

## 3. Hardware-in-the-Loop RF Characterization (`ADRV9361-Z7035`)

End-to-end RF validation was conducted on the `ADRV9361-Z7035` (`xc7z035ifbg676-2L`) + `ADRV1CRR-BOB` hardware platform at `6.00 MSPS` (`1.50 MSym/s`, 200 frames per operating point) across unclipped RF links:

- **Carrier Offset & Doppler Tracking:** Under independent TX–RX RFPLL frequency offsets swept across `±150 kHz`, the FLL-assisted Costas loop achieved **19–20/20 frame closure out to `±120 kHz`** (`8.0%` of symbol rate, exceeding 2× LEO S-Band Doppler) with linear on-chip NCO tracking (`+140.2 kHz` to `-153.2 kHz`) and `19/20` closure under dynamic orbital S-curve Doppler ramps.
- **Dynamic Range & Link Integrity:** Achieved `20/20` frame closure across `45–89 dB` AD9361 TX attenuation (`19/20` at `30 dB`), `20/20` false-lock rejections under pure noise (`sigma = 255`), immediate loss-of-signal de-assertion on carrier drop, and `376` live RS(255,223) symbol corrections logged by the EGSE EDAC monitor.

| Hardware RF Mode | Link Direction & Coding | 100% Closure (200/200) | Near-Threshold Check |
| :--- | :--- | :---: | :--- |
| **UL BPSK + BCH** | Uplink, NRZ-L, BCH(63,56) | `≥ 5.71 dB` | `200/200` (100.0%) |
| **UL BPSK + Short-LDPC** | Uplink, NRZ-L, LDPC(128,64) | `≥ 6.18 dB` | `200/200` (100.0%) |
| **UL QPSK + BCH** | Uplink, 2-bit/sym, BCH(63,56) | `≥ 7.34 dB` | `200/200` (100.0%) |
| **UL BPSK NRZ-M + BCH** | Uplink, differential NRZ-M, BCH(63,56) | `≥ 7.57 dB` | `200/200` (100.0%) |
| **UL OQPSK + BCH** | Uplink, `Ts/2` staggered, BCH(63,56) | `≥ 9.31 dB` | `198/200` at `7.43 dB` |
| **DL BPSK + RS + Viterbi** | Downlink, RS(255,223) + Conv K=7 | `≥ 15.05 dB` | `199/200` at `13.17 dB` |

---

## 4. Standards Verification, Full-Matrix Stress & Timing Closure

- **Cryptographic & Protocol Interoperability:** Verified bit-exact against independent reference vectors for CCSDS TC/USLP/TM framing, NIST `AES-128-CTR` and `AES-128-GCM` (128-bit GHASH), Dual-Basis `RS(255,223)` ($t=16$), and `LDPC(128,64)`.
- **Full-Matrix Impaired RF Link Verification:** Passed **5,760 / 5,760 (100.0%)** valid CCSDS RF configurations across all waveforms, turnaround bands, packet sizes, FEC modes, protocols, and SDLS modes (`11,520` bidirectional RF packet transfers, `3,840` injected pre-FEC errors → `0` post-FEC bit errors), as well as **34,560 / 34,560** progressive Monte Carlo trials (`23,040` pre-FEC errors → `0` post-FEC errors, `BER = 0.0`). Closed-loop COP-1 Go-Back-N retransmission under Rician deep fades and simultaneous SEU fault-injection recovery passed with zero lost packets.
- **Resource Footprint & Timing Closure:** Full-featured synthesis requires **28,861 Slice LUTs** and **13,864 Slice Flip-Flops** (`0` BRAMs, `0` DSPs) — `54.25%` of `xc7z020`, `11.91%` of `xcku040`, and `8.70%` of `xqrku060` (compact builds without SDLS/LDPC fit in `~8,332` LUTs). Two-pass out-of-context static timing analysis confirms **203.38–271.74 MHz** `Fmax` across all four clock domains (`+117%` to `+1,171%` margin over mission targets).
