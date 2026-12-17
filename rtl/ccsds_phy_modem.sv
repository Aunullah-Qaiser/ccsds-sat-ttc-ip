//=============================================================================
// File Name   : ccsds_phy_modem.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : CCSDS 401.0-B-32 (Radio Frequency and Modulation Systems)
// Description : All-Digital Baseband Transceiver PHY & Coherent Turnaround Loop:
//                 - 2-Stage Pipelined 17-Tap (alpha = 0.35, 4 SPS) Square-Root
//                   Raised-Cosine (SRRC) LUT6 Polyphase Tx Pulse-Shaping FIR
//                   (Fix CR-28: <= 3 logic levels/stage) & 4-Stage Pipelined
//                   Canonical Signed-Digit (CSD) 17-Tap Symmetric Folded Rx
//                   Matched SRRC Filter (srrc_4sps_en_cfg, Fix CR-22 / CR-26 /
//                   CR-29)
//                 - 3-Stage Pipelined Closed-Loop Gardner / Nyquist Zero-ISI
//                   Symbol Timing Recovery Engine (gardner_ted_en_cfg, v2.27.0)
//                   tracking arbitrary 4-SPS symbol timing phase offsets
//                   tau in {0, 1, 2, 3} under CFO and AWGN in <= 3 CARRY8 levels
//                 - 2-Stage Pipelined (Stage B1 Derotator -> Stage B2 Costas PI
//                   Loop) 64-Entry Q3 One's-Complement Wire-Mux Sin/Cos NCO
//                   Complex Derotator + Carry-Free XOR 2nd-Order PI Costas Loop
//                   + Milestone 4 Sign-Quantized Differential Cross-Product
//                   FLL-Assisted Wide-CFO Pull-In Discriminator (fll_assist_en_cfg,
//                   v2.28.0) tracking static phase offset and continuous Carrier
//                   Frequency Offset (CFO) / Doppler shift across BPSK, QPSK,
//                   OQPSK, and PCM/PM
//                 - Receiver NRZ-L, NRZ-M (differential), and Bi-Phi-L
//                   (Manchester) line decoder (Fix CR-20)
//                 - Vendor-Agnostic Behavioral Q32 Fixed-Point Reciprocal
//                   Coherent Turnaround NCO Multiplier (Fix P1-1) scaling
//                   registered Rx carrier frequency by exact CCSDS 401.0-B-32
//                   turnaround ratios: S-band (240/221), X-band (880/749),
//                   Ka-band Cat-B Deep Space (3344/749), and Ka-band Cat-A
//                   Near-Earth (3360/749) with < 1e-9 relative accuracy
//                 - Downlink BPSK / QPSK / OQPSK / PCM-PM Baseband Modulator
//                   with Regenerative PN Ranging Quadrature Overlay
//=============================================================================
`timescale 1ns / 1ps

module ccsds_phy_modem
  import ccsds_pkg::*;
(
  input  logic               clk,
  input  logic               rst_n,

  // Mode Configuration
  input  logic [1:0]         mod_mode_cfg,          // 0=BPSK, 1=QPSK, 2=OQPSK, 3=PCM/PM
  input  logic [1:0]         line_code_cfg,         // 0=NRZ-L, 1=NRZ-M, 2=BI_PHI_L
  input  logic               turnaround_xband_cfg,  // 0=S-band (240/221), 1=X-band (880/749) when kaband==0
  input  logic [1:0]         turnaround_kaband_cfg, // 0=Use S/X-band, 1=Ka Cat-B (3344/749), 2=Ka Cat-A (3360/749)
  input  logic               pn_ranging_en_cfg,
  input  logic               srrc_4sps_en_cfg,      // 1=Enable 17-tap 4-SPS SRRC (alpha=0.35) Tx/Rx FIR
  input  logic               gardner_ted_en_cfg,    // 1=Enable Closed-Loop 4-SPS Gardner Symbol Timing Recovery
  input  logic               fll_assist_en_cfg,     // 1=Enable Milestone 4 FLL-Assisted Costas Wide-CFO Pull-In
  input  logic signed [15:0] rx_freq_init_cfg = 16'sd0, // Signed Q16 NCO frequency seed (v2.42.3)
  input  logic               tx_pn_chip_in,

  // Uplink Baseband IQ ADC Input
  input  logic signed [11:0] rx_i_in,
  input  logic signed [11:0] rx_q_in,
  input  logic               rx_iq_valid_in,

  // Recovered Uplink Soft Symbol Output & Status
  output logic               rx_sym_valid_out,
  output logic [7:0]         rx_sym_byte_out,
  output logic signed [7:0]  wideband_pn_sample_out,
  output logic               carrier_lock_out,
  output logic               symbol_lock_out,
  output logic [1:0]         gardner_strobe_phase_out,
  output logic [31:0]        tx_nco_fcw_out,
  output logic signed [15:0] rx_freq_est_out,

  // Downlink Byte Stream Input
  input  logic               s_axis_tx_tvalid,
  output logic               s_axis_tx_tready,
  input  logic [7:0]         s_axis_tx_tdata,

  // Downlink Baseband IQ DAC Output
  output logic signed [11:0] tx_i_out,
  output logic signed [11:0] tx_q_out,
  output logic               tx_iq_valid_out,
  input  logic               tx_iq_ready_in = 1'b1,

  // 4-Bit Signed Soft-Decision Symbol LLR Output (+7 = strong '1', -7 = strong '0')
  output logic               rx_soft_valid_out,
  output logic signed [3:0]  rx_soft_llr_i_out,
  output logic signed [3:0]  rx_soft_llr_q_out,

  // Phase 5 CCSDS 401.0-B Residual-Carrier PCM/PM & Closed-Loop Digital AGC (default-0)
  input  logic               pcm_pm_resid_en_cfg = 1'b0,
  input  logic [1:0]         pcm_pm_mod_idx_cfg  = 2'd1, // 0=0.8rad, 1=1.0rad, 2=1.1rad, 3=1.2rad
  input  logic               agc_en_cfg          = 1'b0,
  output logic [15:0]        agc_gain_q8_out
);

  // Nominal Q28 Coherent Turnaround Base FCWs (floor(2^28 * Ratio) per CCSDS 401.0-B-32):
  //   S-Band  (240 / 221)  : 32'h1160_2511
  //   X-Band  (880 / 749)  : 32'h12CC_63CD
  //   Ka-Band (3344 / 749) : 32'h476E_814E (Deep-Space Category B)
  //   Ka-Band (3360 / 749) : 32'h47C6_00DA (Near-Earth Category A)
  localparam logic [31:0] FCW_NOM_SBAND       = 32'h1160_2511;
  localparam logic [31:0] FCW_NOM_XBAND       = 32'h12CC_63CD;
  localparam logic [31:0] FCW_NOM_KABAND_3344 = 32'h476E_814E;
  localparam logic [31:0] FCW_NOM_KABAND_3360 = 32'h47C6_00DA;

  // Exact Q32 Fixed-Point Turnaround Reciprocal Multipliers (round(2^32 * Ratio), Fix P1-1):
  //   S-Band  (240 / 221)  : 64'h0000_0001_1602_5117
  //   X-Band  (880 / 749)  : 64'h0000_0001_2CC6_3CD5
  //   Ka-Band (3344 / 749) : 64'h0000_0004_76E8_14E5
  //   Ka-Band (3360 / 749) : 64'h0000_0004_7C60_0DA4
  localparam logic [63:0] TURN_RATIO_Q32_SBAND       = 64'h0000_0001_1602_5117;
  localparam logic [63:0] TURN_RATIO_Q32_XBAND       = 64'h0000_0001_2CC6_3CD5;
  localparam logic [63:0] TURN_RATIO_Q32_KABAND_3344 = 64'h0000_0004_76E8_14E5;
  localparam logic [63:0] TURN_RATIO_Q32_KABAND_3360 = 64'h0000_0004_7C60_0DA4;

  // 64-Entry Q3 CSD Sin/Cos NCO Lookup Tables (8 = +1.0)
  localparam logic signed [4:0] COS_LUT_Q3 [0:63] = '{
     5'sd8,  5'sd8,  5'sd8,  5'sd8,  5'sd7,  5'sd7,  5'sd7,  5'sd6,
     5'sd6,  5'sd5,  5'sd4,  5'sd4,  5'sd3,  5'sd2,  5'sd2,  5'sd1,
     5'sd0, -5'sd1, -5'sd2, -5'sd2, -5'sd3, -5'sd4, -5'sd4, -5'sd5,
    -5'sd6, -5'sd6, -5'sd7, -5'sd7, -5'sd7, -5'sd8, -5'sd8, -5'sd8,
    -5'sd8, -5'sd8, -5'sd8, -5'sd8, -5'sd7, -5'sd7, -5'sd7, -5'sd6,
    -5'sd6, -5'sd5, -5'sd4, -5'sd4, -5'sd3, -5'sd2, -5'sd2, -5'sd1,
     5'sd0,  5'sd1,  5'sd2,  5'sd2,  5'sd3,  5'sd4,  5'sd4,  5'sd5,
     5'sd6,  5'sd6,  5'sd7,  5'sd7,  5'sd7,  5'sd8,  5'sd8,  5'sd8
  };

  localparam logic signed [4:0] SIN_LUT_Q3 [0:63] = '{
     5'sd0,  5'sd1,  5'sd2,  5'sd2,  5'sd3,  5'sd4,  5'sd4,  5'sd5,
     5'sd6,  5'sd6,  5'sd7,  5'sd7,  5'sd7,  5'sd8,  5'sd8,  5'sd8,
     5'sd8,  5'sd8,  5'sd8,  5'sd8,  5'sd7,  5'sd7,  5'sd7,  5'sd6,
     5'sd6,  5'sd5,  5'sd4,  5'sd4,  5'sd3,  5'sd2,  5'sd2,  5'sd1,
     5'sd0, -5'sd1, -5'sd2, -5'sd2, -5'sd3, -5'sd4, -5'sd4, -5'sd5,
    -5'sd6, -5'sd6, -5'sd7, -5'sd7, -5'sd7, -5'sd8, -5'sd8, -5'sd8,
    -5'sd8, -5'sd8, -5'sd8, -5'sd8, -5'sd7, -5'sd7, -5'sd7, -5'sd6,
    -5'sd6, -5'sd5, -5'sd4, -5'sd4, -5'sd3, -5'sd2, -5'sd2, -5'sd1
  };

  // 256-Entry Q7 Sin/Cos NCO Lookup Tables (128 = +1.0, 1.406 deg phase step, <0.02 dB QPSK/OQPSK quantization loss)
  localparam logic signed [8:0] COS_LUT_Q7 [0:255] = '{
     9'sd128,  9'sd128,  9'sd128,  9'sd128,  9'sd127,  9'sd127,  9'sd127,  9'sd126,
     9'sd126,  9'sd125,  9'sd124,  9'sd123,  9'sd122,  9'sd122,  9'sd121,  9'sd119,
     9'sd118,  9'sd117,  9'sd116,  9'sd114,  9'sd113,  9'sd111,  9'sd110,  9'sd108,
     9'sd106,  9'sd105,  9'sd103,  9'sd101,  9'sd99,  9'sd97,  9'sd95,  9'sd93,
     9'sd91,  9'sd88,  9'sd86,  9'sd84,  9'sd81,  9'sd79,  9'sd76,  9'sd74,
     9'sd71,  9'sd68,  9'sd66,  9'sd63,  9'sd60,  9'sd58,  9'sd55,  9'sd52,
     9'sd49,  9'sd46,  9'sd43,  9'sd40,  9'sd37,  9'sd34,  9'sd31,  9'sd28,
     9'sd25,  9'sd22,  9'sd19,  9'sd16,  9'sd13,  9'sd9,  9'sd6,  9'sd3,
     9'sd0, -9'sd3, -9'sd6, -9'sd9, -9'sd13, -9'sd16, -9'sd19, -9'sd22,
    -9'sd25, -9'sd28, -9'sd31, -9'sd34, -9'sd37, -9'sd40, -9'sd43, -9'sd46,
    -9'sd49, -9'sd52, -9'sd55, -9'sd58, -9'sd60, -9'sd63, -9'sd66, -9'sd68,
    -9'sd71, -9'sd74, -9'sd76, -9'sd79, -9'sd81, -9'sd84, -9'sd86, -9'sd88,
    -9'sd91, -9'sd93, -9'sd95, -9'sd97, -9'sd99, -9'sd101, -9'sd103, -9'sd105,
    -9'sd106, -9'sd108, -9'sd110, -9'sd111, -9'sd113, -9'sd114, -9'sd116, -9'sd117,
    -9'sd118, -9'sd119, -9'sd121, -9'sd122, -9'sd122, -9'sd123, -9'sd124, -9'sd125,
    -9'sd126, -9'sd126, -9'sd127, -9'sd127, -9'sd127, -9'sd128, -9'sd128, -9'sd128,
    -9'sd128, -9'sd128, -9'sd128, -9'sd128, -9'sd127, -9'sd127, -9'sd127, -9'sd126,
    -9'sd126, -9'sd125, -9'sd124, -9'sd123, -9'sd122, -9'sd122, -9'sd121, -9'sd119,
    -9'sd118, -9'sd117, -9'sd116, -9'sd114, -9'sd113, -9'sd111, -9'sd110, -9'sd108,
    -9'sd106, -9'sd105, -9'sd103, -9'sd101, -9'sd99, -9'sd97, -9'sd95, -9'sd93,
    -9'sd91, -9'sd88, -9'sd86, -9'sd84, -9'sd81, -9'sd79, -9'sd76, -9'sd74,
    -9'sd71, -9'sd68, -9'sd66, -9'sd63, -9'sd60, -9'sd58, -9'sd55, -9'sd52,
    -9'sd49, -9'sd46, -9'sd43, -9'sd40, -9'sd37, -9'sd34, -9'sd31, -9'sd28,
    -9'sd25, -9'sd22, -9'sd19, -9'sd16, -9'sd13, -9'sd9, -9'sd6, -9'sd3,
     9'sd0,  9'sd3,  9'sd6,  9'sd9,  9'sd13,  9'sd16,  9'sd19,  9'sd22,
     9'sd25,  9'sd28,  9'sd31,  9'sd34,  9'sd37,  9'sd40,  9'sd43,  9'sd46,
     9'sd49,  9'sd52,  9'sd55,  9'sd58,  9'sd60,  9'sd63,  9'sd66,  9'sd68,
     9'sd71,  9'sd74,  9'sd76,  9'sd79,  9'sd81,  9'sd84,  9'sd86,  9'sd88,
     9'sd91,  9'sd93,  9'sd95,  9'sd97,  9'sd99,  9'sd101,  9'sd103,  9'sd105,
     9'sd106,  9'sd108,  9'sd110,  9'sd111,  9'sd113,  9'sd114,  9'sd116,  9'sd117,
     9'sd118,  9'sd119,  9'sd121,  9'sd122,  9'sd122,  9'sd123,  9'sd124,  9'sd125,
     9'sd126,  9'sd126,  9'sd127,  9'sd127,  9'sd127,  9'sd128,  9'sd128,  9'sd128
  };

  localparam logic signed [8:0] SIN_LUT_Q7 [0:255] = '{
     9'sd0,  9'sd3,  9'sd6,  9'sd9,  9'sd13,  9'sd16,  9'sd19,  9'sd22,
     9'sd25,  9'sd28,  9'sd31,  9'sd34,  9'sd37,  9'sd40,  9'sd43,  9'sd46,
     9'sd49,  9'sd52,  9'sd55,  9'sd58,  9'sd60,  9'sd63,  9'sd66,  9'sd68,
     9'sd71,  9'sd74,  9'sd76,  9'sd79,  9'sd81,  9'sd84,  9'sd86,  9'sd88,
     9'sd91,  9'sd93,  9'sd95,  9'sd97,  9'sd99,  9'sd101,  9'sd103,  9'sd105,
     9'sd106,  9'sd108,  9'sd110,  9'sd111,  9'sd113,  9'sd114,  9'sd116,  9'sd117,
     9'sd118,  9'sd119,  9'sd121,  9'sd122,  9'sd122,  9'sd123,  9'sd124,  9'sd125,
     9'sd126,  9'sd126,  9'sd127,  9'sd127,  9'sd127,  9'sd128,  9'sd128,  9'sd128,
     9'sd128,  9'sd128,  9'sd128,  9'sd128,  9'sd127,  9'sd127,  9'sd127,  9'sd126,
     9'sd126,  9'sd125,  9'sd124,  9'sd123,  9'sd122,  9'sd122,  9'sd121,  9'sd119,
     9'sd118,  9'sd117,  9'sd116,  9'sd114,  9'sd113,  9'sd111,  9'sd110,  9'sd108,
     9'sd106,  9'sd105,  9'sd103,  9'sd101,  9'sd99,  9'sd97,  9'sd95,  9'sd93,
     9'sd91,  9'sd88,  9'sd86,  9'sd84,  9'sd81,  9'sd79,  9'sd76,  9'sd74,
     9'sd71,  9'sd68,  9'sd66,  9'sd63,  9'sd60,  9'sd58,  9'sd55,  9'sd52,
     9'sd49,  9'sd46,  9'sd43,  9'sd40,  9'sd37,  9'sd34,  9'sd31,  9'sd28,
     9'sd25,  9'sd22,  9'sd19,  9'sd16,  9'sd13,  9'sd9,  9'sd6,  9'sd3,
     9'sd0, -9'sd3, -9'sd6, -9'sd9, -9'sd13, -9'sd16, -9'sd19, -9'sd22,
    -9'sd25, -9'sd28, -9'sd31, -9'sd34, -9'sd37, -9'sd40, -9'sd43, -9'sd46,
    -9'sd49, -9'sd52, -9'sd55, -9'sd58, -9'sd60, -9'sd63, -9'sd66, -9'sd68,
    -9'sd71, -9'sd74, -9'sd76, -9'sd79, -9'sd81, -9'sd84, -9'sd86, -9'sd88,
    -9'sd91, -9'sd93, -9'sd95, -9'sd97, -9'sd99, -9'sd101, -9'sd103, -9'sd105,
    -9'sd106, -9'sd108, -9'sd110, -9'sd111, -9'sd113, -9'sd114, -9'sd116, -9'sd117,
    -9'sd118, -9'sd119, -9'sd121, -9'sd122, -9'sd122, -9'sd123, -9'sd124, -9'sd125,
    -9'sd126, -9'sd126, -9'sd127, -9'sd127, -9'sd127, -9'sd128, -9'sd128, -9'sd128,
    -9'sd128, -9'sd128, -9'sd128, -9'sd128, -9'sd127, -9'sd127, -9'sd127, -9'sd126,
    -9'sd126, -9'sd125, -9'sd124, -9'sd123, -9'sd122, -9'sd122, -9'sd121, -9'sd119,
    -9'sd118, -9'sd117, -9'sd116, -9'sd114, -9'sd113, -9'sd111, -9'sd110, -9'sd108,
    -9'sd106, -9'sd105, -9'sd103, -9'sd101, -9'sd99, -9'sd97, -9'sd95, -9'sd93,
    -9'sd91, -9'sd88, -9'sd86, -9'sd84, -9'sd81, -9'sd79, -9'sd76, -9'sd74,
    -9'sd71, -9'sd68, -9'sd66, -9'sd63, -9'sd60, -9'sd58, -9'sd55, -9'sd52,
    -9'sd49, -9'sd46, -9'sd43, -9'sd40, -9'sd37, -9'sd34, -9'sd31, -9'sd28,
    -9'sd25, -9'sd22, -9'sd19, -9'sd16, -9'sd13, -9'sd9, -9'sd6, -9'sd3
  };


  // Saturate 15-bit derotated symbol to 4-bit signed LLR in [-7, +7] (+7 = strong '1', -7 = strong '0')
  function automatic logic signed [3:0] sat_llr4(input logic signed [14:0] v);
    logic signed [14:0] sh;
    begin
      sh = v >>> 8;
      if (sh > 15'sd7)        return  4'sd7;
      else if (sh < -15'sd7)  return -4'sd7;
      else if (sh == 15'sd0)  return v[14] ? -4'sd1 : 4'sd1;
      else                    return 4'(sh);
    end
  endfunction

  // Carry-Free One's-Complement Wire-Mux Q3 CSD Product (1 LUT6 mux + 2 CARRY8 levels)
  function automatic logic signed [14:0] mul_q3_ones_comp_mux(
    input logic signed [10:0] x,
    input logic signed [4:0]  c
  );
    logic signed [14:0] x0, x1, x2, x3, ta, tb;
    begin
      x0 = $signed({{4{x[10]}}, x});
      x1 = x0 <<< 1;
      x2 = x0 <<< 2;
      x3 = x0 <<< 3;

      if (c <= -5'sd6) begin
        ta = ~x3;
      end else if (c <= -5'sd2) begin
        ta = ~x2;
      end else if (c <= 5'sd2) begin
        ta = 15'sd0;
      end else if (c <= 5'sd6) begin
        ta = x2;
      end else begin
        ta = x3;
      end

      unique case (c)
        -5'sd6, -5'sd2,  5'sd2,  5'sd6: tb = x1;
        -5'sd7, -5'sd3,  5'sd1,  5'sd5: tb = x0;
        -5'sd5, -5'sd1,  5'sd3,  5'sd7: tb = ~x0;
        default:                        tb = 15'sd0;
      endcase

      return ta + tb;
    end
  endfunction

  // Multiplier-Free Canonical Signed-Digit (CSD) 17-Tap Symmetric SRRC Tap Products
  function automatic logic signed [23:0] csd_srrc_tap(
    input logic signed [12:0] s,
    input int                 tap_idx
  );
    logic signed [23:0] x;
    begin
      x = $signed({{11{s[12]}}, s});
      unique case (tap_idx)
        0:       return ((x <<< 5) - (x <<< 2)) + x;                       // * +29
        1:       return ((x <<< 2) - (x <<< 4)) + x;                       // * -11
        2:       return (24'sd0 - (x <<< 6)) - ((x <<< 2) + x);            // * -69
        3:       return ((x <<< 5) - (x <<< 7)) - x;                       // * -97
        4:       return ((x <<< 2) - (x <<< 5)) - ((x <<< 4) - x);         // * -43
        5:       return ((x <<< 7) - (x <<< 4)) - ((x <<< 2) + (x <<< 1)); // * +106
        6:       return ((x <<< 8) + (x <<< 6)) - (x <<< 3);               // * +312
        7:       return ((x <<< 9) - (x <<< 4)) - ((x <<< 2) + x);         // * +491
        default: return ((x <<< 9) + (x <<< 5)) + ((x <<< 4) + (x <<< 1)); // * +562
      endcase
    end
  endfunction

  // Pure 4-bit LUT4 lookup for Tap 0 (ph in 0..3, s0 in 0=0, 1=+1, 2=-1): ZERO carry chains!
  function automatic logic signed [11:0] tx_tap0_lut4(
    input logic [1:0] ph,
    input logic [1:0] s0
  );
    begin
      unique case ({ph, s0})
        {2'd0, 2'd1}: return  12'sd58;
        {2'd0, 2'd2}: return -12'sd58;
        {2'd1, 2'd1}: return -12'sd22;
        {2'd1, 2'd2}: return  12'sd22;
        {2'd2, 2'd1}: return -12'sd138;
        {2'd2, 2'd2}: return  12'sd138;
        {2'd3, 2'd1}: return -12'sd194;
        {2'd3, 2'd2}: return  12'sd194;
        default:      return  12'sd0;
      endcase
    end
  endfunction

  // Pure 6-bit LUT6 lookup for Taps (4+ph) and (8+ph): ZERO carry chains!
  function automatic logic signed [11:0] tx_pair12_lut6(
    input logic [1:0] ph,
    input logic [1:0] s1,
    input logic [1:0] s2
  );
    logic signed [11:0] v1, v2;
    begin
      unique case ({ph, s1})
        {2'd0, 2'd1}: v1 = -12'sd86;
        {2'd0, 2'd2}: v1 =  12'sd86;
        {2'd1, 2'd1}: v1 =  12'sd212;
        {2'd1, 2'd2}: v1 = -12'sd212;
        {2'd2, 2'd1}: v1 =  12'sd624;
        {2'd2, 2'd2}: v1 = -12'sd624;
        {2'd3, 2'd1}: v1 =  12'sd982;
        {2'd3, 2'd2}: v1 = -12'sd982;
        default:      v1 =  12'sd0;
      endcase
      unique case ({ph, s2})
        {2'd0, 2'd1}: v2 =  12'sd1124;
        {2'd0, 2'd2}: v2 = -12'sd1124;
        {2'd1, 2'd1}: v2 =  12'sd982;
        {2'd1, 2'd2}: v2 = -12'sd982;
        {2'd2, 2'd1}: v2 =  12'sd624;
        {2'd2, 2'd2}: v2 = -12'sd624;
        {2'd3, 2'd1}: v2 =  12'sd212;
        {2'd3, 2'd2}: v2 = -12'sd212;
        default:      v2 =  12'sd0;
      endcase
      return v1 + v2;
    end
  endfunction

  // Pure 6-bit LUT6 lookup for Tap (12+ph) and Tap 16 (when ph==0): ZERO carry chains!
  function automatic logic signed [11:0] tx_pair34_lut6(
    input logic [1:0] ph,
    input logic [1:0] s3,
    input logic [1:0] s4
  );
    logic signed [11:0] v3, v4;
    begin
      unique case ({ph, s3})
        {2'd0, 2'd1}: v3 = -12'sd86;
        {2'd0, 2'd2}: v3 =  12'sd86;
        {2'd1, 2'd1}: v3 = -12'sd194;
        {2'd1, 2'd2}: v3 =  12'sd194;
        {2'd2, 2'd1}: v3 = -12'sd138;
        {2'd2, 2'd2}: v3 =  12'sd138;
        {2'd3, 2'd1}: v3 = -12'sd22;
        {2'd3, 2'd2}: v3 =  12'sd22;
        default:      v3 =  12'sd0;
      endcase
      unique case ({ph, s4})
        {2'd0, 2'd1}: v4 =  12'sd58;
        {2'd0, 2'd2}: v4 = -12'sd58;
        default:      v4 =  12'sd0;
      endcase
      return v3 + v4;
    end
  endfunction

  logic signed [11:0] rx_srrc_i_q  [0:15];
  logic signed [11:0] rx_srrc_q_q  [0:15];
  logic               s1_valid_q;
  logic [1:0]         s1_ph_q;
  logic signed [12:0] s1_sum_i_q   [0:8];
  logic signed [12:0] s1_sum_q_q   [0:8];
  logic               s2_valid_q;
  logic [1:0]         s2_ph_q;
  logic signed [23:0] s2_prod_i_q  [0:8];
  logic signed [23:0] s2_prod_q_q  [0:8];
  logic               s3_valid_q;
  logic [1:0]         s3_ph_q;
  logic signed [24:0] s3_grp_i_q   [0:2];
  logic signed [24:0] s3_grp_q_q   [0:2];
  logic signed [13:0] mf_i_q;
  logic signed [13:0] mf_q_q;
  logic               mf_valid_q;
  logic [1:0]         mf_phase_q;

  // 4-SPS Manchester Split-Phase Matched Filter Pipeline Registers
  logic signed [13:0] manch_s1_i_q, manch_s1_q_q;
  logic signed [13:0] manch_s2_i_q, manch_s2_q_q;
  logic signed [13:0] manch_s3_i_q, manch_s3_q_q;

  // 4-Sample Matched-Filter History, Gain-Independent Eye Score & Fractional Sign-Gardner TED Registers
  logic signed [13:0] mf_hist_i_q       [0:3];
  logic signed [13:0] mf_hist_q_q       [0:3];
  logic               t1_valid_q;
  logic [1:0]         t1_ph_q;
  logic [11:0]        t1_env12_q;
  logic [11:0]        t1_prev_env12_q;
  logic [11:0]        prev_env12_q      [0:3];
  logic signed [17:0] gardner_score_q   [0:3];
  logic [7:0]         gardner_win_cnt_q;
  logic [1:0]         gardner_phase_q;
  logic               gardner_skip_strobe_q;
  logic [2:0]         gardner_pre_emitted_q;
  logic signed [4:0]  gardner_mu_q;
  logic signed [1:0]  gardner_pend_step_q;
  logic signed [3:0]  gardner_ted_cnt_q;

  logic               b1a_valid_q;
  logic signed [11:0] b1a_in_i12_q, b1a_in_q12_q, b1a_mid_i12_q, b1a_mid_q12_q;
  logic signed [8:0]  b1a_c_rx_q, b1a_s_rx_q;
  logic signed [8:0]  b1a_c_mid_q, b1a_s_mid_q;
  logic               b1_valid_q;
  logic               b2_valid_q;
  logic signed [14:0] b2_phase_err_q;
  logic               b2_oq_4sps_mid_q;
  logic [3:0]         b2_car_blk_cnt_q;
  logic               gardner_ted_en_r, fll_assist_en_r, oq_4sps_mid_r, oq_4sps_no_ted_r, pre_mix_en_r;
  logic signed [14:0] i_derot_q;
  logic signed [14:0] q_derot_q;
  logic signed [14:0] i_derot_mid_q;
  logic signed [14:0] q_derot_mid_q;
  logic               prev_i_sign_q;
  logic               prev_q_sign_q;
  logic               prev_oq_i_bit_q;
  logic signed [14:0] prev_oq_term_i_q;
  logic signed [9:0]  fll_prev_ip10_q;
  logic signed [9:0]  fll_prev_qp10_q;
  logic               fll_hist_valid_q;
  logic               fll_s1_valid_q;
  logic               fll_s1_hist_valid_q;
  logic               fll_s1_oq_mode_q;
  logic signed [9:0]  fll_s1_ip10_q;
  logic signed [9:0]  fll_s1_qp10_q;
  logic signed [9:0]  fll_s1_prev_ip10_q;
  logic signed [9:0]  fll_s1_prev_qp10_q;
  logic               fll_s2_valid_q;
  logic               fll_s2_hist_valid_q;
  logic               fll_s2_oq_mode_q;
  logic               fll_s2_wrap_q;
  logic signed [19:0] fll_s2_p1_q;
  logic signed [19:0] fll_s2_p2_q;
  logic               fll_oq_s0_valid_q;
  logic signed [15:0] fll_oq_s0_on_re_q;
  logic signed [15:0] fll_oq_s0_on_im_q;
  logic signed [15:0] fll_oq_s0_md_re_q;
  logic signed [15:0] fll_oq_s0_md_im_q;
  logic [15:0]        fll_oq_s0_e_on_q;
  logic [15:0]        fll_oq_s0_e_md_q;
  logic signed [15:0] fll_disc_q;
  logic [7:0]         rx_samp_cnt_q;
  logic [3:0]         rx_squelch_cnt_q;
  logic [4:0]         gardner_hang_cnt_q;
  logic [4:0]         oq_hang_cnt_q;
  logic [15:0]        rx_phase_q16;
  logic signed [15:0] rx_freq_q16;
  logic [3:0]         rx_freq_frac_q4;
  // Split-Loop Pre-SRRC 4-SPS Frequency Mixer (v2.43.52): removes CFO before 17-tap SRRC to eliminate OQPSK I/Q ISI
  logic               pre_a0_valid_q;
  logic signed [11:0] pre_a0_i_q, pre_a0_q_q;
  logic signed [8:0]  pre_a0_c_q, pre_a0_s_q;
  logic               pre_mix_valid_q;
  logic signed [11:0] pre_mix_i_q, pre_mix_q_q;
  logic [17:0]        pre_phase_q18;
  logic signed [15:0] pre_freq_q16, pre_freq_d1_q, pre_freq_d2_q;
  logic signed [15:0] rx_freq_est_latched_q;
  logic [31:0]        rx_nco_fcw_q;
  logic [31:0]        tx_nco_fcw_q;
  logic               fll_done_q;
  logic               carrier_lock_q;
  logic               symbol_lock_q;
  logic [5:0]         car_lock_cnt_q;
  logic [3:0]         car_blk_cnt_q;
  logic               car_blk_eval_q;
  logic [18:0]        car_acc_i_q;
  logic [18:0]        car_acc_q_q;
  logic [18:0]        car_acc_diff_q;
  logic [18:0]        car_acc_perr_q;
  logic [19:0]        car_acc_sum_q;
  logic signed [5:0]  car_acc_fll_q;
  // Snapshot registers latch completed 16-symbol block sums before next block overwrites at 100% 1-SPS duty
  logic [18:0]        car_snap_i_q;
  logic [18:0]        car_snap_q_q;
  logic [18:0]        car_snap_diff_q;
  logic [18:0]        car_snap_perr_q;
  logic [19:0]        car_snap_sum_q;
  logic signed [5:0]  car_snap_fll_q;
  logic [6:0]         car_trk_settle_q;
  logic [5:0]         sym_lock_cnt_q;
  logic [15:0]        prev_amp_sum_q;
  logic [2:0]         rx_bit_cnt_q;
  logic [7:0]         rx_shift_byte_q;
  logic               rx_nrzm_prev_q;
  logic               rx_nrzm_prev_q_ch_q;
  logic signed [14:0] rx_prev_soft_i_q;
  logic signed [14:0] rx_prev_soft_q_q;
  (* ASYNC_REG = "TRUE" *) logic [1:0] line_code_meta_q, line_code_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [1:0] mod_mode_meta_q,  mod_mode_sync_q;
  logic [1:0]         line_code_prev_q, mod_mode_prev_q;
  logic [2:0]         mode_sync_valid_q;
  logic [1:0]         mod_mode_q, line_code_q;
  logic               srrc_4sps_en_q, pn_ranging_en_q;
  logic               mode_changed;

  assign mode_changed             = mode_sync_valid_q[2] && ((line_code_sync_q != line_code_prev_q) || (mod_mode_sync_q != mod_mode_prev_q));
  assign carrier_lock_out         = carrier_lock_q;
  assign symbol_lock_out          = symbol_lock_q;
  assign gardner_strobe_phase_out = gardner_phase_q;
  assign tx_nco_fcw_out           = tx_nco_fcw_q;
  assign rx_freq_est_out          = rx_freq_est_latched_q;
  assign wideband_pn_sample_out   = rx_q_in[11:4];

  // Phase 5 CCSDS 401.0-B Residual-Carrier PCM/PM Modulation Index LUT (A = 1024)
  //   0: beta=0.8 rad (cos=713, sin=735)
  //   1: beta=1.0 rad (cos=553, sin=862) [CCSDS nominal]
  //   2: beta=1.1 rad (cos=464, sin=913)
  //   3: beta=1.2 rad (cos=371, sin=954)
  logic signed [11:0] pcm_cos_amp, pcm_sin_amp;
  always_comb begin
    unique case (pcm_pm_mod_idx_cfg)
      2'd0:    begin pcm_cos_amp = 12'sd713; pcm_sin_amp = 12'sd735; end
      2'd1:    begin pcm_cos_amp = 12'sd553; pcm_sin_amp = 12'sd862; end
      2'd2:    begin pcm_cos_amp = 12'sd464; pcm_sin_amp = 12'sd913; end
      default: begin pcm_cos_amp = 12'sd371; pcm_sin_amp = 12'sd954; end
    endcase
  end

  // Phase 5 Closed-Loop Digital AGC (Q8.8 gain: 0.25x..16.0x = 36 dB dynamic range)
  logic [15:0]        agc_gain_q8_q;
  logic [15:0]        agc_env_acc_q;
  logic signed [11:0] agc_i_q, agc_q_q;
  logic               agc_valid_q;
  logic               agc_env_upd_q;
  logic signed [11:0] rx_i_agc_eff, rx_q_agc_eff;
  logic               rx_valid_agc_eff;

  assign agc_gain_q8_out  = agc_gain_q8_q;
  assign rx_i_agc_eff     = agc_en_cfg ? agc_i_q     : rx_i_in;
  assign rx_q_agc_eff     = agc_en_cfg ? agc_q_q     : rx_q_in;
  assign rx_valid_agc_eff = agc_en_cfg ? agc_valid_q : rx_iq_valid_in;

  // Phase 5 Residual-Carrier Leaky Carrier Tracker (removes bipolar Q data for linear PLL)
  logic signed [14:0] res_i_avg_q, res_q_avg_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int k = 0; k < 16; k++) begin
        rx_srrc_i_q[k] <= 12'sd0;
        rx_srrc_q_q[k] <= 12'sd0;
      end
      s1_valid_q        <= 1'b0;
      s1_ph_q           <= 2'd0;
      s2_valid_q        <= 1'b0;
      s2_ph_q           <= 2'd0;
      s3_valid_q        <= 1'b0;
      s3_ph_q           <= 2'd0;
      for (int k = 0; k < 9; k++) begin
        s1_sum_i_q[k]  <= 13'sd0;
        s1_sum_q_q[k]  <= 13'sd0;
        s2_prod_i_q[k] <= 24'sd0;
        s2_prod_q_q[k] <= 24'sd0;
      end
      for (int k = 0; k < 3; k++) begin
        s3_grp_i_q[k]  <= 25'sd0;
        s3_grp_q_q[k]  <= 25'sd0;
      end
      mf_i_q            <= 14'sd0;
      mf_q_q            <= 14'sd0;
      mf_valid_q        <= 1'b0;
      mf_phase_q        <= 2'd0;
      manch_s1_i_q      <= 14'sd0;
      manch_s1_q_q      <= 14'sd0;
      manch_s2_i_q      <= 14'sd0;
      manch_s2_q_q      <= 14'sd0;
      manch_s3_i_q      <= 14'sd0;
      manch_s3_q_q      <= 14'sd0;
      for (int k = 0; k < 4; k++) begin
        mf_hist_i_q[k]     <= 14'sd0;
        mf_hist_q_q[k]     <= 14'sd0;
        prev_env12_q[k]    <= 12'd0;
        gardner_score_q[k] <= 18'sd0;
      end
      t1_valid_q          <= 1'b0;
      t1_ph_q             <= 2'd0;
      t1_env12_q          <= 12'd0;
      t1_prev_env12_q     <= 12'd0;
      gardner_win_cnt_q   <= 8'd0;
      gardner_phase_q     <= 2'd0;
      gardner_skip_strobe_q <= 1'b0;
      gardner_pre_emitted_q <= 3'd0;
      gardner_mu_q        <= 5'sd0;
      gardner_pend_step_q <= 2'sd0;
      gardner_ted_cnt_q   <= 4'sd0;
      b1a_valid_q         <= 1'b0;
      b1a_in_i12_q        <= 12'sd0;
      b1a_in_q12_q        <= 12'sd0;
      b1a_mid_i12_q       <= 12'sd0;
      b1a_mid_q12_q       <= 12'sd0;
      b1a_c_rx_q          <= 9'sd127;
      b1a_s_rx_q          <= 9'sd0;
      b1a_c_mid_q         <= 9'sd127;
      b1a_s_mid_q         <= 9'sd0;
      b1_valid_q          <= 1'b0;
      b2_valid_q          <= 1'b0;
      b2_phase_err_q      <= 15'sd0;
      b2_oq_4sps_mid_q    <= 1'b0;
      b2_car_blk_cnt_q    <= 4'd0;
      gardner_ted_en_r    <= 1'b0;
      fll_assist_en_r     <= 1'b0;
      oq_4sps_mid_r       <= 1'b0;
      oq_4sps_no_ted_r    <= 1'b0;
      pre_mix_en_r        <= 1'b0;
      i_derot_q           <= 15'sd0;
      q_derot_q           <= 15'sd0;
      i_derot_mid_q       <= 15'sd0;
      q_derot_mid_q       <= 15'sd0;
      prev_i_sign_q       <= 1'b0;
      prev_q_sign_q       <= 1'b0;
      prev_oq_i_bit_q     <= 1'b0;
      prev_oq_term_i_q    <= 15'sd0;
      fll_prev_ip10_q     <= 10'sd0;
      fll_prev_qp10_q     <= 10'sd0;
      fll_hist_valid_q    <= 1'b0;
      fll_s1_valid_q      <= 1'b0;
      fll_s1_hist_valid_q <= 1'b0;
      fll_s1_oq_mode_q    <= 1'b0;
      fll_s1_ip10_q       <= 10'sd0;
      fll_s1_qp10_q       <= 10'sd0;
      fll_s1_prev_ip10_q  <= 10'sd0;
      fll_s1_prev_qp10_q  <= 10'sd0;
      fll_s2_valid_q      <= 1'b0;
      fll_s2_hist_valid_q <= 1'b0;
      fll_s2_oq_mode_q    <= 1'b0;
      fll_s2_wrap_q       <= 1'b0;
      fll_s2_p1_q         <= 20'sd0;
      fll_s2_p2_q         <= 20'sd0;
      fll_oq_s0_valid_q   <= 1'b0;
      fll_oq_s0_on_re_q   <= 16'sd0;
      fll_oq_s0_on_im_q   <= 16'sd0;
      fll_oq_s0_md_re_q   <= 16'sd0;
      fll_oq_s0_md_im_q   <= 16'sd0;
      fll_oq_s0_e_on_q    <= 16'd0;
      fll_oq_s0_e_md_q    <= 16'd0;
      fll_disc_q          <= 16'sd0;
      rx_samp_cnt_q       <= 8'd0;
      rx_squelch_cnt_q    <= 4'd0;
      gardner_hang_cnt_q  <= 5'd0;
      oq_hang_cnt_q       <= 5'd0;
      agc_gain_q8_q       <= 16'h0100; // 1.0x nominal
      agc_env_acc_q       <= 16'd16384; // 16 * 1024
      agc_i_q             <= 12'sd0;
      agc_q_q             <= 12'sd0;
      agc_valid_q         <= 1'b0;
      agc_env_upd_q       <= 1'b0;
      res_i_avg_q         <= 15'sd0;
      res_q_avg_q         <= 15'sd0;
      rx_phase_q16        <= 16'd0;
      rx_freq_q16         <= 16'sd0;
      rx_freq_frac_q4     <= 4'd0;
      rx_freq_est_latched_q <= 16'sd0;
      pre_a0_valid_q      <= 1'b0;
      pre_a0_i_q          <= 12'sd0;
      pre_a0_q_q          <= 12'sd0;
      pre_a0_c_q          <= 9'sd128;
      pre_a0_s_q          <= 9'sd0;
      pre_mix_valid_q     <= 1'b0;
      pre_mix_i_q         <= 12'sd0;
      pre_mix_q_q         <= 12'sd0;
      pre_phase_q18       <= 18'd0;
      pre_freq_q16        <= 16'sd0;
      pre_freq_d1_q       <= 16'sd0;
      pre_freq_d2_q       <= 16'sd0;
      rx_nco_fcw_q        <= 32'h1000_0000;
      tx_nco_fcw_q        <= FCW_NOM_SBAND;
      fll_done_q          <= 1'b0;
      carrier_lock_q      <= 1'b0;
      symbol_lock_q       <= 1'b0;
      car_lock_cnt_q      <= 6'd0;
      car_blk_cnt_q       <= 4'd0;
      car_blk_eval_q      <= 1'b0;
      car_acc_i_q         <= 19'd0;
      car_acc_q_q         <= 19'd0;
      car_acc_diff_q      <= 19'd0;
      car_acc_perr_q      <= 19'd0;
      car_acc_sum_q       <= 20'd0;
      car_acc_fll_q       <= 6'sd0;
      car_snap_i_q        <= 19'd0;
      car_snap_q_q        <= 19'd0;
      car_snap_diff_q     <= 19'd0;
      car_snap_perr_q     <= 19'd0;
      car_snap_sum_q      <= 20'd0;
      car_snap_fll_q      <= 6'sd0;
      car_trk_settle_q    <= 7'd0;
      sym_lock_cnt_q      <= 6'd0;
      prev_amp_sum_q      <= 16'd0;
      rx_bit_cnt_q        <= 3'd0;
      rx_shift_byte_q     <= 8'd0;
      rx_nrzm_prev_q      <= 1'b0;
      rx_nrzm_prev_q_ch_q <= 1'b0;
        rx_prev_soft_i_q    <= 15'sd0;
        rx_prev_soft_q_q    <= 15'sd0;
      line_code_meta_q  <= 2'd0;
      line_code_sync_q  <= 2'd0;
      line_code_prev_q  <= 2'd0;
      mod_mode_meta_q   <= 2'd0;
      mod_mode_sync_q   <= 2'd0;
      mod_mode_prev_q   <= 2'd0;
      mode_sync_valid_q <= 3'b000;
      mod_mode_q        <= 2'd0;
      line_code_q       <= 2'd0;
      srrc_4sps_en_q    <= 1'b0;
      pn_ranging_en_q   <= 1'b0;
      rx_sym_valid_out  <= 1'b0;
      rx_soft_valid_out <= 1'b0;
      rx_soft_llr_i_out <= 4'sd0;
      rx_soft_llr_q_out <= 4'sd0;
      rx_sym_byte_out   <= 8'd0;
    end else begin
      logic [63:0]        turn_ratio_q32;
      logic [63:0]        turn_prod_q32;
      logic [1:0]         active_strobe_ph;
      logic               b1_strobe_now;
      logic [15:0]        base_phase_q16;
      logic signed [15:0] prop_step_s16, int_step_s16, nxt_freq_q16;
      logic               pre_mix_en;
      logic signed [15:0] f_post_q16;

      mod_mode_q       <= mod_mode_cfg;
      line_code_q      <= line_code_cfg;
      srrc_4sps_en_q   <= srrc_4sps_en_cfg;
      pn_ranging_en_q  <= pn_ranging_en_cfg;
      gardner_ted_en_r <= gardner_ted_en_cfg;
      fll_assist_en_r  <= fll_assist_en_cfg;
      oq_4sps_mid_r    <= (mod_mode_cfg == 2'd2) && srrc_4sps_en_cfg && gardner_ted_en_cfg && (line_code_cfg != 2'd2);
      oq_4sps_no_ted_r <= (mod_mode_cfg == 2'd2) && srrc_4sps_en_cfg && !gardner_ted_en_cfg && (line_code_cfg != 2'd2);
      pre_mix_en_r     <= srrc_4sps_en_cfg && !pn_ranging_en_cfg && (line_code_cfg != 2'd2);
      line_code_meta_q <= line_code_cfg;
      line_code_sync_q <= line_code_meta_q;
      line_code_prev_q <= line_code_sync_q;
      mod_mode_meta_q   <= mod_mode_cfg;
      mod_mode_sync_q   <= mod_mode_meta_q;
      mod_mode_prev_q   <= mod_mode_sync_q;
      mode_sync_valid_q <= {mode_sync_valid_q[1:0], 1'b1};

      rx_sym_valid_out  <= 1'b0;
      rx_soft_valid_out <= 1'b0;
      pre_a0_valid_q    <= 1'b0;
      pre_mix_valid_q   <= 1'b0;
      s1_valid_q       <= 1'b0;
      pre_mix_en        = srrc_4sps_en_cfg && !pn_ranging_en_cfg && (line_code_cfg != 2'd2);
      f_post_q16        = pre_mix_en ? (rx_freq_q16 - pre_freq_d2_q) : rx_freq_q16;
      s2_valid_q       <= 1'b0;
      s3_valid_q       <= 1'b0;
      mf_valid_q       <= 1'b0;
      t1_valid_q       <= 1'b0;
      b1a_valid_q      <= 1'b0;
      b1_valid_q       <= 1'b0;
      b2_valid_q       <= 1'b0;
      fll_oq_s0_valid_q <= 1'b0;
      fll_s1_valid_q    <= 1'b0;
      fll_s2_valid_q    <= 1'b0;
      car_blk_eval_q    <= 1'b0;

      // Vendor-Agnostic Behavioral Q32 Fixed-Point Reciprocal Turnaround NCO Multiplier (Fix P1-1)
      unique case (turnaround_kaband_cfg)
        2'd1:       turn_ratio_q32 = TURN_RATIO_Q32_KABAND_3344;
        2'd2, 2'd3: turn_ratio_q32 = TURN_RATIO_Q32_KABAND_3360;
        default:    turn_ratio_q32 = turnaround_xband_cfg ? TURN_RATIO_Q32_XBAND : TURN_RATIO_Q32_SBAND;
      endcase
      turn_prod_q32 = {32'd0, rx_nco_fcw_q} * turn_ratio_q32;
      tx_nco_fcw_q  <= turn_prod_q32[63:32];

      // Stage AGC (Phase 5): 3-Stage Pipelined Closed-Loop Digital AGC (120 MHz clean)
      // Stage 1: Gain multiply & saturate (datapath latency unchanged)
      agc_valid_q   <= 1'b0;
      agc_env_upd_q <= 1'b0;
      if (agc_en_cfg && rx_iq_valid_in) begin
        logic signed [28:0] agc_pi, agc_pq;
        logic signed [11:0] agc_is, agc_qs;
        agc_pi      = ($signed({{17{rx_i_in[11]}}, rx_i_in}) * $signed({13'd0, agc_gain_q8_q})) >>> 8;
        agc_pq      = ($signed({{17{rx_q_in[11]}}, rx_q_in}) * $signed({13'd0, agc_gain_q8_q})) >>> 8;
        agc_is      = (agc_pi > 29'sd2047) ? 12'sd2047 : ((agc_pi < -29'sd2048) ? -12'sd2048 : agc_pi[11:0]);
        agc_qs      = (agc_pq > 29'sd2047) ? 12'sd2047 : ((agc_pq < -29'sd2048) ? -12'sd2048 : agc_pq[11:0]);
        agc_i_q     <= agc_is;
        agc_q_q     <= agc_qs;
        agc_valid_q <= 1'b1;
      end
      // Stage 2: Envelope detector & leaky accumulator
      if (agc_en_cfg && agc_valid_q) begin
        logic [11:0] abs_ai, abs_aq;
        logic [12:0] env13;
        abs_ai        = agc_i_q[11] ? (12'd0 - agc_i_q) : agc_i_q;
        abs_aq        = agc_q_q[11] ? (12'd0 - agc_q_q) : agc_q_q;
        env13         = (abs_ai >= abs_aq) ? ({1'b0, abs_ai} + {2'b00, abs_aq[11:1]})
                                           : ({1'b0, abs_aq} + {2'b00, abs_ai[11:1]});
        agc_env_acc_q <= agc_env_acc_q - {4'd0, agc_env_acc_q[15:4]} + {3'd0, env13};
        agc_env_upd_q <= 1'b1;
      end
      // Stage 3: Proportional error & clamped Q8.8 gain update
      if (agc_en_cfg && agc_env_upd_q) begin
        logic signed [15:0] agc_err16, agc_step16;
        logic signed [17:0] nxt_gain_s18;
        agc_err16 = 16'sd1024 - $signed({4'd0, agc_env_acc_q[15:4]});
        if (agc_gain_q8_q >= 16'h0800)      agc_step16 = agc_err16 >>> 3;
        else if (agc_gain_q8_q >= 16'h0400) agc_step16 = agc_err16 >>> 4;
        else if (agc_gain_q8_q >= 16'h0200) agc_step16 = agc_err16 >>> 5;
        else                                agc_step16 = agc_err16 >>> 6;
        nxt_gain_s18 = $signed({2'b00, agc_gain_q8_q}) + $signed({{2{agc_step16[15]}}, agc_step16});
        if (nxt_gain_s18 < 18'sd64)         agc_gain_q8_q <= 16'h0040; // 0.25x min
        else if (nxt_gain_s18 > 18'sd4096)  agc_gain_q8_q <= 16'h1000; // 16.0x max
        else                                agc_gain_q8_q <= nxt_gain_s18[15:0];
      end

      // Stage A0a (v2.43.52): Pre-SRRC 4-SPS Frequency Mixer LUT lookup & phase accumulator
      if (rx_valid_agc_eff) begin
        logic [7:0] pre_nco_idx;
        pre_nco_idx    = pre_phase_q18[17:10];
        pre_a0_i_q     <= rx_i_agc_eff;
        pre_a0_q_q     <= rx_q_agc_eff;
        pre_a0_c_q     <= pre_mix_en ? COS_LUT_Q7[pre_nco_idx] : 9'sd128;
        pre_a0_s_q     <= pre_mix_en ? SIN_LUT_Q7[pre_nco_idx] : 9'sd0;
        pre_a0_valid_q <= 1'b1;
        pre_phase_q18  <= pre_mix_en ? (pre_phase_q18 + {{2{pre_freq_q16[15]}}, pre_freq_q16}) : 18'd0;
      end

      // Stage A0b (v2.43.52): Registered Q7 Complex Mixer (infers 2 DSP48E1 slices, 120 MHz clean)
      if (pre_a0_valid_q) begin
        logic signed [21:0] pre_rot_i_p, pre_rot_q_p, pre_i_rnd, pre_q_rnd;
        pre_rot_i_p     = (pre_a0_i_q * pre_a0_c_q) + (pre_a0_q_q * pre_a0_s_q);
        pre_rot_q_p     = (pre_a0_q_q * pre_a0_c_q) - (pre_a0_i_q * pre_a0_s_q);
        pre_i_rnd       = (pre_rot_i_p + 22'sd64) >>> 7;
        pre_q_rnd       = (pre_rot_q_p + 22'sd64) >>> 7;
        pre_mix_i_q     <= (pre_i_rnd > 22'sd2047)  ? 12'sd2047 :
                           (pre_i_rnd < -22'sd2048) ? -12'sd2048 : pre_i_rnd[11:0];
        pre_mix_q_q     <= (pre_q_rnd > 22'sd2047)  ? 12'sd2047 :
                           (pre_q_rnd < -22'sd2048) ? -12'sd2048 : pre_q_rnd[11:0];
        pre_mix_valid_q <= 1'b1;
      end

      if (pre_mix_valid_q) begin
        // Shift 17-tap Rx Matched SRRC delay line
        rx_srrc_i_q[0] <= pre_mix_i_q;
        rx_srrc_q_q[0] <= pre_mix_q_q;
        for (int k = 1; k < 16; k++) begin
          rx_srrc_i_q[k] <= rx_srrc_i_q[k - 1];
          rx_srrc_q_q[k] <= rx_srrc_q_q[k - 1];
        end

        if (!srrc_4sps_en_cfg || pn_ranging_en_cfg || mode_changed) begin
          rx_samp_cnt_q       <= 8'd0;
          gardner_win_cnt_q   <= 8'd0;
          gardner_phase_q     <= 2'd0;
        gardner_skip_strobe_q <= 1'b0;
          gardner_mu_q        <= 5'sd0;
          gardner_pend_step_q <= 2'sd0;
          gardner_ted_cnt_q   <= 4'sd0;
          rx_squelch_cnt_q    <= 4'd0;
          gardner_hang_cnt_q  <= 5'd0;
          oq_hang_cnt_q       <= 5'd0;
          for (int k = 0; k < 4; k++) begin
            mf_hist_i_q[k]     <= 14'sd0;
            mf_hist_q_q[k]     <= 14'sd0;
            prev_env12_q[k]    <= 12'd0;
            gardner_score_q[k] <= 18'sd0;
          end
        end else begin
          rx_samp_cnt_q <= (rx_samp_cnt_q == 8'd23) ? 8'd20 : (rx_samp_cnt_q + 8'd1);

          // Stage A1 (2 CARRY8 levels): Register 9 symmetric folded 13-bit pre-sums & 4-SPS Manchester sub-symbol sums
          s1_valid_q    <= (rx_samp_cnt_q >= 8'd16);
          s1_ph_q       <= rx_samp_cnt_q[1:0];
          manch_s1_i_q  <= (($signed({{2{rx_srrc_i_q[2][11]}}, rx_srrc_i_q[2]}) +
                             $signed({{2{rx_srrc_i_q[1][11]}}, rx_srrc_i_q[1]})) -
                            ($signed({{2{rx_srrc_i_q[0][11]}}, rx_srrc_i_q[0]}) +
                             $signed({{2{pre_mix_i_q[11]}},    pre_mix_i_q}))) >>> 2;
          manch_s1_q_q  <= (($signed({{2{rx_srrc_q_q[2][11]}}, rx_srrc_q_q[2]}) +
                             $signed({{2{rx_srrc_q_q[1][11]}}, rx_srrc_q_q[1]})) -
                            ($signed({{2{rx_srrc_q_q[0][11]}}, rx_srrc_q_q[0]}) +
                             $signed({{2{pre_mix_q_q[11]}},    pre_mix_q_q}))) >>> 2;
          s1_sum_i_q[0] <= $signed({pre_mix_i_q[11], pre_mix_i_q})       + $signed({rx_srrc_i_q[15][11], rx_srrc_i_q[15]});
          s1_sum_i_q[1] <= $signed({rx_srrc_i_q[0][11], rx_srrc_i_q[0]}) + $signed({rx_srrc_i_q[14][11], rx_srrc_i_q[14]});
          s1_sum_i_q[2] <= $signed({rx_srrc_i_q[1][11], rx_srrc_i_q[1]}) + $signed({rx_srrc_i_q[13][11], rx_srrc_i_q[13]});
          s1_sum_i_q[3] <= $signed({rx_srrc_i_q[2][11], rx_srrc_i_q[2]}) + $signed({rx_srrc_i_q[12][11], rx_srrc_i_q[12]});
          s1_sum_i_q[4] <= $signed({rx_srrc_i_q[3][11], rx_srrc_i_q[3]}) + $signed({rx_srrc_i_q[11][11], rx_srrc_i_q[11]});
          s1_sum_i_q[5] <= $signed({rx_srrc_i_q[4][11], rx_srrc_i_q[4]}) + $signed({rx_srrc_i_q[10][11], rx_srrc_i_q[10]});
          s1_sum_i_q[6] <= $signed({rx_srrc_i_q[5][11], rx_srrc_i_q[5]}) + $signed({rx_srrc_i_q[9][11],  rx_srrc_i_q[9]});
          s1_sum_i_q[7] <= $signed({rx_srrc_i_q[6][11], rx_srrc_i_q[6]}) + $signed({rx_srrc_i_q[8][11],  rx_srrc_i_q[8]});
          s1_sum_i_q[8] <= $signed({rx_srrc_i_q[7][11], rx_srrc_i_q[7]});

          s1_sum_q_q[0] <= $signed({pre_mix_q_q[11], pre_mix_q_q})       + $signed({rx_srrc_q_q[15][11], rx_srrc_q_q[15]});
          s1_sum_q_q[1] <= $signed({rx_srrc_q_q[0][11], rx_srrc_q_q[0]}) + $signed({rx_srrc_q_q[14][11], rx_srrc_q_q[14]});
          s1_sum_q_q[2] <= $signed({rx_srrc_q_q[1][11], rx_srrc_q_q[1]}) + $signed({rx_srrc_q_q[13][11], rx_srrc_q_q[13]});
          s1_sum_q_q[3] <= $signed({rx_srrc_q_q[2][11], rx_srrc_q_q[2]}) + $signed({rx_srrc_q_q[12][11], rx_srrc_q_q[12]});
          s1_sum_q_q[4] <= $signed({rx_srrc_q_q[3][11], rx_srrc_q_q[3]}) + $signed({rx_srrc_q_q[11][11], rx_srrc_q_q[11]});
          s1_sum_q_q[5] <= $signed({rx_srrc_q_q[4][11], rx_srrc_q_q[4]}) + $signed({rx_srrc_q_q[10][11], rx_srrc_q_q[10]});
          s1_sum_q_q[6] <= $signed({rx_srrc_q_q[5][11], rx_srrc_q_q[5]}) + $signed({rx_srrc_q_q[9][11],  rx_srrc_q_q[9]});
          s1_sum_q_q[7] <= $signed({rx_srrc_q_q[6][11], rx_srrc_q_q[6]}) + $signed({rx_srrc_q_q[8][11],  rx_srrc_q_q[8]});
          s1_sum_q_q[8] <= $signed({rx_srrc_q_q[7][11], rx_srrc_q_q[7]});

        end
      end

      // Free-running SRRC Matched Filter Pipeline Stages A2..A4 (Fix CR-29: drains ph=1..3 cleanly when rx_iq_valid_in pauses between bytes)
      if (srrc_4sps_en_cfg) begin
        logic signed [25:0] acc_mf_i, acc_mf_q;

        // Stage A2 (<= 4 CARRY8 levels): Register 9 multiplier-free CSD shift-add products
        s2_valid_q   <= s1_valid_q;
        s2_ph_q      <= s1_ph_q;
        manch_s2_i_q <= manch_s1_i_q;
        manch_s2_q_q <= manch_s1_q_q;
        for (int k = 0; k < 9; k++) begin
          s2_prod_i_q[k] <= csd_srrc_tap(s1_sum_i_q[k], k);
          s2_prod_q_q[k] <= csd_srrc_tap(s1_sum_q_q[k], k);
        end

        // Stage A3 (<= 4 CARRY8 levels): Register three 3-input partial group sums
        s3_valid_q    <= s2_valid_q;
        s3_ph_q       <= s2_ph_q;
        manch_s3_i_q  <= manch_s2_i_q;
        manch_s3_q_q  <= manch_s2_q_q;
        s3_grp_i_q[0] <= ($signed({s2_prod_i_q[0][23], s2_prod_i_q[0]}) + $signed({s2_prod_i_q[1][23], s2_prod_i_q[1]})) +
                          $signed({s2_prod_i_q[2][23], s2_prod_i_q[2]});
        s3_grp_i_q[1] <= ($signed({s2_prod_i_q[3][23], s2_prod_i_q[3]}) + $signed({s2_prod_i_q[4][23], s2_prod_i_q[4]})) +
                          $signed({s2_prod_i_q[5][23], s2_prod_i_q[5]});
        s3_grp_i_q[2] <= ($signed({s2_prod_i_q[6][23], s2_prod_i_q[6]}) + $signed({s2_prod_i_q[7][23], s2_prod_i_q[7]})) +
                          $signed({s2_prod_i_q[8][23], s2_prod_i_q[8]});

        s3_grp_q_q[0] <= ($signed({s2_prod_q_q[0][23], s2_prod_q_q[0]}) + $signed({s2_prod_q_q[1][23], s2_prod_q_q[1]})) +
                          $signed({s2_prod_q_q[2][23], s2_prod_q_q[2]});
        s3_grp_q_q[1] <= ($signed({s2_prod_q_q[3][23], s2_prod_q_q[3]}) + $signed({s2_prod_q_q[4][23], s2_prod_q_q[4]})) +
                          $signed({s2_prod_q_q[5][23], s2_prod_q_q[5]});
        s3_grp_q_q[2] <= ($signed({s2_prod_q_q[6][23], s2_prod_q_q[6]}) + $signed({s2_prod_q_q[7][23], s2_prod_q_q[7]})) +
                          $signed({s2_prod_q_q[8][23], s2_prod_q_q[8]});

        // Stage A4 (<= 4 CARRY8 levels): Select 4-SPS Manchester Split-Phase Matched Filter when line_code_cfg == 2'd2
        mf_valid_q <= s3_valid_q;
        mf_phase_q <= s3_ph_q;
        acc_mf_i   = ($signed({s3_grp_i_q[0][24], s3_grp_i_q[0]}) + $signed({s3_grp_i_q[1][24], s3_grp_i_q[1]})) +
                      $signed({s3_grp_i_q[2][24], s3_grp_i_q[2]});
        acc_mf_q   = ($signed({s3_grp_q_q[0][24], s3_grp_q_q[0]}) + $signed({s3_grp_q_q[1][24], s3_grp_q_q[1]})) +
                      $signed({s3_grp_q_q[2][24], s3_grp_q_q[2]});
        mf_i_q     <= (line_code_cfg == 2'd2) ? manch_s3_i_q : $signed(acc_mf_i[24:11]);
        mf_q_q     <= (line_code_cfg == 2'd2) ? manch_s3_q_q : $signed(acc_mf_q[24:11]);
      end

      // -----------------------------------------------------------------------
      // Scale-Invariant Constant-Modulus Eye-Opening Acquisition &
      // Fractional-Sample Linear Interpolated Sign-Gardner TED (v2.41.0):
      //   - Stage T1 (3 logic levels): Multiplier-free octant complex envelope
      //   - Stage T2 (3 logic levels): Gain-independent Score(ph) += env - |env - prev_env|
      //   - Stage T3 (3 logic levels): Preamble max-eye tournament (win_cnt < 48)
      //                                + Mid-symbol safe integer wrap step
      // -----------------------------------------------------------------------
      if (mf_valid_q) begin
        mf_hist_i_q[0] <= mf_i_q;
        mf_hist_q_q[0] <= mf_q_q;
        for (int k = 1; k < 4; k++) begin
          mf_hist_i_q[k] <= mf_hist_i_q[k - 1];
          mf_hist_q_q[k] <= mf_hist_q_q[k - 1];
        end
      end

      if (mf_valid_q && gardner_ted_en_cfg) begin
        logic signed [14:0] abs_i15, abs_q15, hi15, lo15, env15;
        abs_i15 = mf_i_q[13] ? $signed({1'b0, ~mf_i_q}) : $signed({1'b0, mf_i_q});
        abs_q15 = mf_q_q[13] ? $signed({1'b0, ~mf_q_q}) : $signed({1'b0, mf_q_q});
        hi15    = (abs_i15 >= abs_q15) ? abs_i15 : abs_q15;
        lo15    = (abs_i15 >= abs_q15) ? abs_q15 : abs_i15;
        env15   = (mod_mode_cfg == 2'd2) ? (abs_i15 + abs_q15) : (hi15 + (lo15 >>> 1));

        t1_valid_q               <= (gardner_win_cnt_q >= 8'd1) &&
                                    (gardner_win_cnt_q < ((mod_mode_cfg == 2'd1 || mod_mode_cfg == 2'd2) ? 8'd16 : 8'd48));
        t1_ph_q                  <= mf_phase_q;
        t1_env12_q               <= env15[13:2];
        t1_prev_env12_q          <= prev_env12_q[mf_phase_q];
        prev_env12_q[mf_phase_q] <= env15[13:2];

        if (mf_phase_q == 2'd3) begin
          // Physical-layer, sample-rate-independent RF envelope squelch & Gardner hang-up detector:
          //   1) RF Squelch: 16 consecutive symbols with all 4 matched-filter phases below noise floor (env15 < 32)
          //      re-arms fast eye-opening acquisition for the next RF burst on continuous ADCs (e.g., AD9361).
          //   2) Eye-Inversion Hang-Up Guard: in tracking mode (non-OQPSK), if mid-symbol eye exceeds 1.5x on-time
          //      eye for 16 net symbols (+1/-2 leaky hysteresis), re-arms acquisition to escape half-symbol hang-up.
          logic [11:0] cur_env12_0, cur_env12_1, cur_env12_2, cur_env12_3;
          logic [11:0] on_env12, mid_env12;
          logic [12:0] on_env_1p5;
          logic        sym_squelched, squelch_rearm, hang_rearm;

          cur_env12_0   = prev_env12_q[0];
          cur_env12_1   = prev_env12_q[1];
          cur_env12_2   = prev_env12_q[2];
          cur_env12_3   = env15[13:2];
          sym_squelched = (cur_env12_0[11:3] == 9'd0) && (cur_env12_1[11:3] == 9'd0) &&
                          (cur_env12_2[11:3] == 9'd0) && (cur_env12_3[11:3] == 9'd0);

          case (gardner_phase_q)
            2'd0:    begin on_env12 = cur_env12_0; mid_env12 = cur_env12_2; end
            2'd1:    begin on_env12 = cur_env12_1; mid_env12 = cur_env12_3; end
            2'd2:    begin on_env12 = cur_env12_2; mid_env12 = cur_env12_0; end
            default: begin on_env12 = cur_env12_3; mid_env12 = cur_env12_1; end
          endcase
          on_env_1p5 = {1'b0, on_env12} + {2'b00, on_env12[11:1]};

          squelch_rearm = 1'b0;
          if (sym_squelched) begin
            if (rx_squelch_cnt_q < 4'd15) begin
              rx_squelch_cnt_q <= rx_squelch_cnt_q + 4'd1;
            end else if (gardner_win_cnt_q != 8'd0) begin
              squelch_rearm = 1'b1;
            end
          end else begin
            rx_squelch_cnt_q <= 4'd0;
          end

          hang_rearm = 1'b0;
          if ((gardner_win_cnt_q >= 8'd48) && (mod_mode_cfg != 2'd2) && !sym_squelched) begin
            if ({1'b0, mid_env12} > on_env_1p5) begin
              if (gardner_hang_cnt_q == 5'd15) begin
                hang_rearm = 1'b1;
              end else begin
                gardner_hang_cnt_q <= gardner_hang_cnt_q + 5'd1;
              end
            end else if (on_env12 >= mid_env12) begin
              gardner_hang_cnt_q <= (gardner_hang_cnt_q <= 5'd2) ? 5'd0 : (gardner_hang_cnt_q - 5'd2);
            end
          end else begin
            gardner_hang_cnt_q <= 5'd0;
          end

          if (squelch_rearm || hang_rearm) begin
            gardner_win_cnt_q     <= 8'd0;
            gardner_skip_strobe_q <= 1'b0;
            gardner_pre_emitted_q <= 3'd0;
            gardner_mu_q          <= 5'sd0;
            gardner_pend_step_q   <= 2'sd0;
            gardner_ted_cnt_q     <= 4'sd0;
            gardner_hang_cnt_q    <= 5'd0;
            oq_hang_cnt_q         <= 5'd0;
            for (int k = 0; k < 4; k++) begin
              gardner_score_q[k] <= 18'sd0;
            end
          end else begin
            if ((gardner_win_cnt_q < 8'd255) && ((gardner_win_cnt_q > 8'd0) || (env15 >= 15'sd32))) begin
              gardner_win_cnt_q <= gardner_win_cnt_q + 8'd1;
            end
            if ((gardner_win_cnt_q >= ((mod_mode_cfg == 2'd1 || mod_mode_cfg == 2'd2) ? 8'd4 : 8'd8)) &&
                (gardner_win_cnt_q <  ((mod_mode_cfg == 2'd1 || mod_mode_cfg == 2'd2) ? 8'd16 : 8'd48))) begin
              logic [1:0] max02, max13, nxt_gph;
              max02           = (gardner_score_q[0] >= gardner_score_q[2]) ? 2'd0 : 2'd2;
              max13           = (gardner_score_q[1] >= gardner_score_q[3]) ? 2'd1 : 2'd3;
              nxt_gph         = (gardner_score_q[max02] >= gardner_score_q[max13]) ? max02 : max13;
              if ((gardner_phase_q != 2'd3) && (nxt_gph == 2'd3)) begin
                gardner_skip_strobe_q <= 1'b1;
              end
              gardner_phase_q <= nxt_gph;
            end
          end
        end

        // Apply any accumulated +/-1 full-sample wrap step strictly at the safe mid-symbol phase
        if ((gardner_win_cnt_q >= 8'd48) && (gardner_pend_step_q != 2'sd0) &&
            (mf_phase_q == ((gardner_phase_q + 2'd1) ^ 2'd2))) begin
          gardner_phase_q     <= gardner_phase_q + 2'(gardner_pend_step_q);
          gardner_pend_step_q <= 2'sd0;
        end
      end

      if (t1_valid_q && gardner_ted_en_cfg) begin
        logic [11:0]        disp12;
        logic signed [13:0] step_sc14;
        disp12    = (t1_env12_q >= t1_prev_env12_q) ? (t1_env12_q - t1_prev_env12_q)
                                                    : (t1_prev_env12_q - t1_env12_q);
        step_sc14 = $signed({2'b00, t1_env12_q}) - $signed({2'b00, disp12});
        gardner_score_q[t1_ph_q] <= gardner_score_q[t1_ph_q] + {{4{step_sc14[13]}}, step_sc14};
      end

      // Pipeline Stage B1 (<= 6 logic levels): Fractional Linear Interpolator + Q3 CSD Complex NCO Derotator
      // When gardner_ted_en_cfg==1, strobe fires at (gardner_phase_q + 1) so mf_hist_i_q[0] is On-Time (0),
      // mf_i_q is Late (+1), mf_hist_i_q[1] is Early (-1), and mf_hist_i_q[2] is Mid-Symbol (-2).
      // When gardner_ted_en_cfg==0 and mod_mode_cfg==2 (OQPSK), strobe fires at 2'd2 so mf_hist_i_q[1] (I_n at ph=0)
      // and mf_q_q (Q_n at ph=2) belong to the exact same symbol n.
      active_strobe_ph = gardner_ted_en_cfg ? (gardner_phase_q + 2'd1)
                                            : (((mod_mode_cfg == 2'd2) && (line_code_cfg != 2'd2)) ? 2'd2 : 2'd0);
      if (srrc_4sps_en_cfg && mf_valid_q && (mf_phase_q == 2'd0) && gardner_skip_strobe_q) begin
        gardner_skip_strobe_q <= 1'b0;
      end
      b1_strobe_now    = (srrc_4sps_en_cfg ? (mf_valid_q && (mf_phase_q == active_strobe_ph) && !gardner_skip_strobe_q) : rx_valid_agc_eff) &&
                         !pn_ranging_en_cfg;
      if (b1_strobe_now) begin
        logic signed [13:0] raw_i, raw_q, raw_mid_i, raw_mid_q;
        logic signed [11:0] in_i12, in_q12, mid_i12, mid_q12;
        logic [7:0]         nco_idx, nco_mid_idx;
        logic [15:0]        mid_phase_q16;
        logic signed [8:0]  c_rx, s_rx, c_mid, s_mid;
        logic signed [21:0] rot_i_p, rot_q_p, rot_mi_p, rot_mq_p;

        if (!srrc_4sps_en_cfg) begin
          raw_i     = $signed({{2{rx_i_agc_eff[11]}}, rx_i_agc_eff});
          raw_q     = $signed({{2{rx_q_agc_eff[11]}}, rx_q_agc_eff});
          raw_mid_i = raw_i;
          raw_mid_q = raw_q;
        end else if (!gardner_ted_en_cfg) begin
          raw_i     = mf_i_q;
          raw_q     = mf_q_q;
          raw_mid_i = mf_hist_i_q[1];
          raw_mid_q = mf_hist_q_q[1];
        end else if (gardner_mu_q >= 5'sd0) begin
          logic signed [14:0] di_on, dq_on, di_mid, dq_mid;
          di_on     = $signed({mf_i_q[13], mf_i_q}) - $signed({mf_hist_i_q[0][13], mf_hist_i_q[0]});
          dq_on     = $signed({mf_q_q[13], mf_q_q}) - $signed({mf_hist_q_q[0][13], mf_hist_q_q[0]});
          di_mid    = $signed({mf_hist_i_q[1][13], mf_hist_i_q[1]}) - $signed({mf_hist_i_q[2][13], mf_hist_i_q[2]});
          dq_mid    = $signed({mf_hist_q_q[1][13], mf_hist_q_q[1]}) - $signed({mf_hist_q_q[2][13], mf_hist_q_q[2]});
          raw_i     = mf_hist_i_q[0] + 14'((gardner_mu_q * di_on) >>> 4);
          raw_q     = mf_hist_q_q[0] + 14'((gardner_mu_q * dq_on) >>> 4);
          raw_mid_i = mf_hist_i_q[2] + 14'((gardner_mu_q * di_mid) >>> 4);
          raw_mid_q = mf_hist_q_q[2] + 14'((gardner_mu_q * dq_mid) >>> 4);
        end else begin
          logic signed [4:0]  amu;
          logic signed [14:0] di_on, dq_on, di_mid, dq_mid;
          amu       = -gardner_mu_q;
          di_on     = $signed({mf_hist_i_q[1][13], mf_hist_i_q[1]}) - $signed({mf_hist_i_q[0][13], mf_hist_i_q[0]});
          dq_on     = $signed({mf_hist_q_q[1][13], mf_hist_q_q[1]}) - $signed({mf_hist_q_q[0][13], mf_hist_q_q[0]});
          di_mid    = $signed({mf_hist_i_q[3][13], mf_hist_i_q[3]}) - $signed({mf_hist_i_q[2][13], mf_hist_i_q[2]});
          dq_mid    = $signed({mf_hist_q_q[3][13], mf_hist_q_q[3]}) - $signed({mf_hist_q_q[2][13], mf_hist_q_q[2]});
          raw_i     = mf_hist_i_q[0] + 14'((amu * di_on) >>> 4);
          raw_q     = mf_hist_q_q[0] + 14'((amu * dq_on) >>> 4);
          raw_mid_i = mf_hist_i_q[2] + 14'((amu * di_mid) >>> 4);
          raw_mid_q = mf_hist_q_q[2] + 14'((amu * dq_mid) >>> 4);
        end

        in_i12        = $signed(raw_i[13:2]);
        in_q12        = $signed(raw_q[13:2]);
        mid_i12       = $signed(raw_mid_i[13:2]);
        mid_q12       = $signed(raw_mid_q[13:2]);
        nco_idx       = rx_phase_q16[15:8];
        // Half-symbol CFO compensation (v2.43.47): mid-symbol sample occurs Ts/2 earlier than on-time sample
        mid_phase_q16 = rx_phase_q16 - {{1{f_post_q16[15]}}, f_post_q16[15:1]};
        nco_mid_idx   = mid_phase_q16[15:8];
        c_rx          = COS_LUT_Q7[nco_idx];
        s_rx          = SIN_LUT_Q7[nco_idx];
        c_mid         = COS_LUT_Q7[nco_mid_idx];
        s_mid         = SIN_LUT_Q7[nco_mid_idx];
        // Stage B1a register: break Gardner fractional interpolator -> DSP48 NCO cascade for 120 MHz closure
        b1a_in_i12_q  <= in_i12;
        b1a_in_q12_q  <= in_q12;
        b1a_mid_i12_q <= mid_i12;
        b1a_mid_q12_q <= mid_q12;
        b1a_c_rx_q    <= c_rx;
        b1a_s_rx_q    <= s_rx;
        b1a_c_mid_q   <= c_mid;
        b1a_s_mid_q   <= s_mid;
        b1a_valid_q   <= 1'b1;
        rot_i_p       = 22'sd0;
        rot_q_p       = 22'sd0;
        rot_mi_p      = 22'sd0;
        rot_mq_p      = 22'sd0;
      end

      // Pipeline Stage B1b: Q7 Complex NCO Derotator (registered inputs -> DSP48E1)
      if (b1a_valid_q) begin
        logic signed [21:0] b1b_rot_i_p, b1b_rot_q_p, b1b_rot_mi_p, b1b_rot_mq_p;
        b1b_rot_i_p   = (b1a_in_i12_q  * b1a_c_rx_q) + (b1a_in_q12_q  * b1a_s_rx_q);
        b1b_rot_q_p   = (b1a_in_q12_q  * b1a_c_rx_q) - (b1a_in_i12_q  * b1a_s_rx_q);
        b1b_rot_mi_p  = (b1a_mid_i12_q * b1a_c_mid_q) + (b1a_mid_q12_q * b1a_s_mid_q);
        b1b_rot_mq_p  = (b1a_mid_q12_q * b1a_c_mid_q) - (b1a_mid_i12_q * b1a_s_mid_q);
        i_derot_q     <= $signed(b1b_rot_i_p[19:5]);
        q_derot_q     <= $signed(b1b_rot_q_p[19:5]);
        i_derot_mid_q <= $signed(b1b_rot_mi_p[19:5]);
        q_derot_mid_q <= $signed(b1b_rot_mq_p[19:5]);
        b1_valid_q    <= 1'b1;
      end

      // Pipeline Stage B2-FLL-S0b (v2.43.68): 2nd half of 2-stage pipelined OQPSK FLL vector normalization
      // (decouples energy compare + mux + 16-bit clamp from 8x8 multipliers to close 120 MHz clk_out4 timing)
      if (fll_oq_s0_valid_q) begin
        logic signed [15:0] w_re16, w_im16;
        logic signed [9:0]  oq_ip10, oq_qp10;
        logic [17:0]        e_on_x3, e_md_x2, e_md_x3, e_on_x2;
        e_on_x3 = {1'b0, fll_oq_s0_e_on_q, 1'b0} + {2'b00, fll_oq_s0_e_on_q};
        e_md_x2 = {1'b0, fll_oq_s0_e_md_q, 1'b0};
        e_md_x3 = {1'b0, fll_oq_s0_e_md_q, 1'b0} + {2'b00, fll_oq_s0_e_md_q};
        e_on_x2 = {1'b0, fll_oq_s0_e_on_q, 1'b0};
        if (e_on_x3 < e_md_x2) begin
          w_re16 = fll_oq_s0_on_re_q >>> 1;
          w_im16 = fll_oq_s0_on_im_q >>> 1;
        end else if (e_md_x3 < e_on_x2) begin
          w_re16 = (-fll_oq_s0_md_re_q) >>> 1;
          w_im16 = (-fll_oq_s0_md_im_q) >>> 1;
        end else begin
          w_re16 = (fll_oq_s0_on_re_q - fll_oq_s0_md_re_q) >>> 2;
          w_im16 = (fll_oq_s0_on_im_q - fll_oq_s0_md_im_q) >>> 2;
        end
        oq_ip10 = (w_re16 > 16'sd511) ? 10'sd511 : ((w_re16 < -16'sd512) ? -10'sd512 : w_re16[9:0]);
        oq_qp10 = (w_im16 > 16'sd511) ? 10'sd511 : ((w_im16 < -16'sd512) ? -10'sd512 : w_im16[9:0]);
        fll_prev_ip10_q     <= oq_ip10;
        fll_prev_qp10_q     <= oq_qp10;
        fll_hist_valid_q    <= 1'b1;
        fll_s1_valid_q      <= 1'b1;
        fll_s1_hist_valid_q <= fll_hist_valid_q;
        fll_s1_oq_mode_q    <= 1'b1;
        fll_s1_ip10_q       <= oq_ip10;
        fll_s1_qp10_q       <= oq_qp10;
        fll_s1_prev_ip10_q  <= fll_prev_ip10_q;
        fll_s1_prev_qp10_q  <= fll_prev_qp10_q;
      end

      // Pipeline Stage B2a-FLL: Registered 10x10 partial products & quadrant-wrap detect (cycle-exact at 4-SPS)
      if (fll_s1_valid_q) begin
        logic fll_wrap;
        fll_s2_p1_q         <= fll_s1_prev_ip10_q * fll_s1_qp10_q;
        fll_s2_p2_q         <= fll_s1_prev_qp10_q * fll_s1_ip10_q;
        if ((mod_mode_cfg == 2'd0) || (mod_mode_cfg == 2'd3) || pn_ranging_en_cfg) begin
          logic signed [10:0] abs_pqp, abs_qp;
          abs_pqp  = fll_s1_prev_qp10_q[9] ? -fll_s1_prev_qp10_q : fll_s1_prev_qp10_q;
          abs_qp   = fll_s1_qp10_q[9] ? -fll_s1_qp10_q : fll_s1_qp10_q;
          fll_wrap = (fll_s1_prev_qp10_q[9] != fll_s1_qp10_q[9]) &&
                     ((abs_pqp > fll_s1_prev_ip10_q) || (abs_qp > fll_s1_ip10_q));
        end else begin
          logic signed [10:0] prev_y45, curr_y45, abs_py, abs_cy;
          prev_y45 = fll_s1_prev_qp10_q - fll_s1_prev_ip10_q;
          curr_y45 = fll_s1_qp10_q - fll_s1_ip10_q;
          abs_py   = prev_y45[10] ? -prev_y45 : prev_y45;
          abs_cy   = curr_y45[10] ? -curr_y45 : curr_y45;
          fll_wrap = (prev_y45[10] != curr_y45[10]) &&
                     ((abs_py + abs_cy) > (fll_s1_ip10_q + fll_s1_qp10_q));
        end
        fll_s2_wrap_q       <= fll_wrap;
        fll_s2_hist_valid_q <= fll_s1_hist_valid_q;
        fll_s2_oq_mode_q    <= fll_s1_oq_mode_q;
        fll_s2_valid_q      <= 1'b1;
      end

      // Pipeline Stage B2b-FLL: Cross-product difference & wrap-negate mux (<=6 logic levels at 120 MHz)
      if (fll_s2_valid_q) begin
        logic signed [19:0] fll_cross20;
        logic signed [15:0] fll_err16;
        fll_cross20 = fll_s2_p1_q - fll_s2_p2_q;
        if (pn_ranging_en_cfg || !fll_s2_hist_valid_q) begin
          fll_err16 = 16'sd0;
        end else if (fll_s2_oq_mode_q) begin
          // Amplitude-independent bang-bang squared-difference OQPSK FLL (v2.43.50):
          // w = z_on^2 - z_mid^2 is continuous over full 360 deg (zero quadrant wrap);
          // sign-quantizing to +/-192 eliminates SRRC A^4 roll-off asymmetry between +4% and -4% CFO.
          fll_err16 = (fll_cross20 > 20'sd0) ? 16'sd192 :
                      ((fll_cross20 < 20'sd0) ? -16'sd192 : 16'sd0);
        end else begin
          fll_err16 = fll_s2_wrap_q ? -16'(fll_cross20 >>> 1) : 16'(fll_cross20 >>> 1);
        end
        fll_disc_q <= fll_err16;
      end

      // Pipeline Stage B2 (<= 5 logic levels): Carry-Free XOR Costas Phase Detector + FLL-Assisted PI Loop + Fractional Sign-Gardner TED
      base_phase_q16 = rx_phase_q16 + (b1_strobe_now ? 16'(f_post_q16) : 16'd0);
      if (b1_valid_q) begin
        logic signed [14:0] term_i, term_q, phase_err;
        logic signed [14:0] sym_i, sym_q, ip15, qp15;
        logic signed [9:0]  ip10, qp10;
        logic signed [15:0] phase_err_s16;
        logic [14:0]        abs_sym_i, abs_sym_q, abs_diff_iq;
        logic [15:0]        amp_sum16, env_diff16;
        logic               amp_ok_car, amp_ok_sym, phase_ok, sym_ok;
        logic [5:0]         nxt_car_cnt, nxt_sym_cnt;
        logic               sliced_bit_i, sliced_bit_q;
        logic               decoded_bit_i, decoded_bit_q;
        logic               oq_4sps_mid_q;
        logic               oq_4sps_no_ted;

        oq_4sps_mid_q  = oq_4sps_mid_r;
        oq_4sps_no_ted = oq_4sps_no_ted_r;

        sym_i = oq_4sps_no_ted ? i_derot_mid_q : i_derot_q;
        sym_q = oq_4sps_mid_q  ? q_derot_mid_q : q_derot_q;

        if (oq_4sps_no_ted) begin
          term_i = i_derot_mid_q[14] ? ~q_derot_mid_q : q_derot_mid_q;
          term_q = q_derot_q[14]     ? ~i_derot_q     : i_derot_q;
        end else if (oq_4sps_mid_q) begin
          term_i = i_derot_q[14]     ? ~q_derot_q     : q_derot_q;
          term_q = q_derot_mid_q[14] ? ~i_derot_mid_q : i_derot_mid_q;
        end else begin
          term_i = i_derot_q[14] ? ~q_derot_q : q_derot_q;
          term_q = q_derot_q[14] ? ~i_derot_q : i_derot_q;
        end
        prev_oq_term_i_q <= term_i;

        // True modulation-stripped FLL discriminator (v2.42.0) +
        // 4-case zero-self-noise staggered 4-SPS OQPSK Costas detector (v2.43.21):
        //   - BPSK: fold to right half-plane (|I|, sgn(I)*Q) so b_n^2 = +1
        //   - QPSK/OQPSK: fold to 1st quadrant so j^k * z_n strips 90-deg data
        //   - Staggered OQPSK: pair prev_oq_term_i_q (t=(n-1)Ts) with term_q (t=(n-1/2)Ts);
        //     use (ti-tq)/2 when I & Q both transition or neither transitions (exact cos cancellation
        //     incl. 0x55/0xAA preamble), ti when only Q transitions, and -tq when only I transitions.
        if ((mod_mode_cfg == 2'd0) || pn_ranging_en_cfg) begin
          phase_err = term_i;
          ip15      = sym_i[14] ? -sym_i : sym_i;
          qp15      = sym_i[14] ? -sym_q : sym_q;
        end else if (mod_mode_cfg == 2'd3) begin
          if (pcm_pm_resid_en_cfg) begin
            // Phase 5 CCSDS 401.0-B True Residual-Carrier Linear PLL (Zero 180-deg ambiguity):
            // Signal is A*cos(beta) + j*A*sin(beta)*d_n. Leaky-averaging (sym_i, sym_q) strips
            // zero-mean bipolar data d_n to isolate the unmodulated +I residual carrier.
            logic signed [14:0] res_i_nxt, res_q_nxt;
            res_i_nxt   = res_i_avg_q - (res_i_avg_q >>> 3) + (sym_i >>> 3);
            res_q_nxt   = res_q_avg_q - (res_q_avg_q >>> 3) + (sym_q >>> 3);
            res_i_avg_q <= res_i_nxt;
            res_q_avg_q <= res_q_nxt;
            if (res_i_nxt >= 15'sd0) begin
              phase_err = res_q_nxt;
            end else begin
              // Anti-hangup kick out of 180-deg inverted equilibrium toward 0 deg
              phase_err = (res_q_nxt >= 15'sd0) ? 15'sd1024 : -15'sd1024;
            end
            ip15 = res_i_nxt;
            qp15 = res_q_nxt;
          end else begin
            // Legacy PCM/PM (v2.43.65): diagonal (+A,+A)/(-A,-A) constellation is 2-way BPSK along 45 deg.
            // Rotate -45 deg (u=(I+Q)/2, v=(Q-I)/2) for 2-way Costas + 2-way FLL (+3 dB loop SNR, zero 90-deg slips).
            logic signed [15:0] pcm_sum16, pcm_dif16;
            logic signed [14:0] pcm_u, pcm_v;
            pcm_sum16 = {sym_i[14], sym_i} + {sym_q[14], sym_q};
            pcm_dif16 = {sym_q[14], sym_q} - {sym_i[14], sym_i};
            pcm_u     = pcm_sum16[15:1];
            pcm_v     = pcm_dif16[15:1];
            phase_err = pcm_u[14] ? ~pcm_v : pcm_v;
            ip15      = pcm_u[14] ? -pcm_u : pcm_u;
            qp15      = pcm_u[14] ? -pcm_v : pcm_v;
          end
        end else begin
          if (oq_4sps_mid_q) begin
            logic oq_i_trans, oq_q_trans;
            oq_i_trans = (i_derot_q[14]     != prev_i_sign_q);
            oq_q_trans = (q_derot_mid_q[14] != prev_q_sign_q);
            if (oq_i_trans == oq_q_trans) begin
              phase_err = (prev_oq_term_i_q - term_q) >>> 1;
            end else if (oq_q_trans) begin
              phase_err = prev_oq_term_i_q;
            end else begin
              phase_err = -term_q;
            end
          end else begin
            phase_err = (term_i - term_q) >>> 1;
          end
          if (!sym_i[14] && !sym_q[14]) begin
            ip15 = sym_i;  qp15 = sym_q;
          end else if (sym_i[14] && !sym_q[14]) begin
            ip15 = sym_q;  qp15 = -sym_i;
          end else if (sym_i[14] && sym_q[14]) begin
            ip15 = -sym_i; qp15 = -sym_q;
          end else begin
            ip15 = -sym_q; qp15 = sym_i;
          end
        end

        if (oq_4sps_mid_q) begin
          // Stage B2-FLL-S0a (v2.43.68): Envelope-gated 7-bit squared-difference OQPSK FLL precompute
          // Registers 8x8 squared/cross terms & energies before Stage B2-FLL-S0b energy compare/clamp.
          logic signed [14:0] io_sh, qo_sh, im_sh, qm_sh;
          logic signed [7:0]  io7, qo7, im7, qm7;
          logic signed [15:0] io2, qo2, im2, qm2;
          io_sh = i_derot_q     >>> 6;
          qo_sh = q_derot_q     >>> 6;
          im_sh = i_derot_mid_q >>> 6;
          qm_sh = q_derot_mid_q >>> 6;
          io7   = (io_sh > 15'sd63) ? 8'sd63 : ((io_sh < -15'sd64) ? -8'sd64 : io_sh[7:0]);
          qo7   = (qo_sh > 15'sd63) ? 8'sd63 : ((qo_sh < -15'sd64) ? -8'sd64 : qo_sh[7:0]);
          im7   = (im_sh > 15'sd63) ? 8'sd63 : ((im_sh < -15'sd64) ? -8'sd64 : im_sh[7:0]);
          qm7   = (qm_sh > 15'sd63) ? 8'sd63 : ((qm_sh < -15'sd64) ? -8'sd64 : qm_sh[7:0]);
          io2   = io7 * io7;
          qo2   = qo7 * qo7;
          im2   = im7 * im7;
          qm2   = qm7 * qm7;
          fll_oq_s0_on_re_q <= io2 - qo2;
          fll_oq_s0_on_im_q <= (io7 * qo7) <<< 1;
          fll_oq_s0_md_re_q <= im2 - qm2;
          fll_oq_s0_md_im_q <= (im7 * qm7) <<< 1;
          fll_oq_s0_e_on_q  <= 16'(io2 + qo2);
          fll_oq_s0_e_md_q  <= 16'(im2 + qm2);
          fll_oq_s0_valid_q <= 1'b1;
        end else begin
          ip10 = $signed(ip15[14:5]);
          qp10 = $signed(qp15[14:5]);
          fll_prev_ip10_q     <= ip10;
          fll_prev_qp10_q     <= qp10;
          fll_hist_valid_q    <= 1'b1;
          fll_s1_valid_q      <= 1'b1;
          fll_s1_hist_valid_q <= fll_hist_valid_q;
          fll_s1_oq_mode_q    <= 1'b0;
          fll_s1_ip10_q       <= ip10;
          fll_s1_qp10_q       <= qp10;
          fll_s1_prev_ip10_q  <= fll_prev_ip10_q;
          fll_s1_prev_qp10_q  <= fll_prev_qp10_q;
        end

        // Negative-Feedback Fractional Sign-Gardner TED using true derotated mid-symbol sign (i_derot_mid_q[14]):
        //   - If i_derot_mid_q[14] == prev_i_sign_q: sampled EARLY -> delay sampling instant (gardner_mu_q + 1)
        //   - If i_derot_mid_q[14] == i_derot_q[14]: sampled LATE  -> advance sampling instant (gardner_mu_q - 1)
        if (srrc_4sps_en_cfg && gardner_ted_en_cfg && (gardner_win_cnt_q >= 8'd48)) begin
          logic ted_cur_s, ted_mid_s, ted_prev_s;
          ted_cur_s  = ((mod_mode_q == 2'd3) && pcm_pm_resid_en_cfg) ? q_derot_q[14]     : i_derot_q[14];
          ted_mid_s  = ((mod_mode_q == 2'd3) && pcm_pm_resid_en_cfg) ? q_derot_mid_q[14] : i_derot_mid_q[14];
          ted_prev_s = ((mod_mode_q == 2'd3) && pcm_pm_resid_en_cfg) ? prev_q_sign_q     : prev_i_sign_q;
          if (ted_cur_s != ted_prev_s) begin
            logic signed [3:0] nxt_ted_cnt;
            nxt_ted_cnt = (ted_mid_s == ted_prev_s) ? (gardner_ted_cnt_q + 4'sd1)
                                                    : (gardner_ted_cnt_q - 4'sd1);
            if (nxt_ted_cnt >= 4'sd4) begin
              gardner_ted_cnt_q <= 4'sd0;
              if (gardner_mu_q < 5'sd12) begin
                gardner_mu_q <= gardner_mu_q + 5'sd1;
              end else begin
                gardner_mu_q <= gardner_mu_q - 5'sd16;
                if (mf_valid_q && (mf_phase_q == ((gardner_phase_q + 2'd1) ^ 2'd2))) begin
                  gardner_phase_q     <= gardner_phase_q + 2'd1;
                  gardner_pend_step_q <= 2'sd0;
                end else begin
                  gardner_pend_step_q <= 2'sd1;
                end
              end
            end else if (nxt_ted_cnt <= -4'sd4) begin
              gardner_ted_cnt_q <= 4'sd0;
              if (gardner_mu_q > -5'sd12) begin
                gardner_mu_q <= gardner_mu_q - 5'sd1;
              end else begin
                gardner_mu_q <= gardner_mu_q + 5'sd16;
                if (mf_valid_q && (mf_phase_q == ((gardner_phase_q + 2'd1) ^ 2'd2))) begin
                  gardner_phase_q     <= gardner_phase_q - 2'd1;
                  gardner_pend_step_q <= 2'sd0;
                end else begin
                  gardner_pend_step_q <= -2'sd1;
                end
              end
            end else begin
              gardner_ted_cnt_q <= nxt_ted_cnt;
            end
          end
        end

        prev_i_sign_q    <= oq_4sps_no_ted ? i_derot_mid_q[14] : i_derot_q[14];
        prev_q_sign_q    <= oq_4sps_mid_q  ? q_derot_mid_q[14] : q_derot_q[14];

        // Latch Stage B2a phase error for 120 MHz pipelined Costas/FLL loop update (Stage B2b)
        b2_valid_q       <= 1'b1;
        b2_phase_err_q   <= phase_err;
        b2_oq_4sps_mid_q <= oq_4sps_mid_q;
        b2_car_blk_cnt_q <= car_blk_cnt_q;

        // 16-Symbol Block-Accumulated Carrier Lock Detector + Symbol Lock Detector (v2.43.49):
        //   - Accumulates |I|, |Q|, ||I|-|Q||, |I|+|Q| over 16 symbols (+6 dB detector SNR, 0/20 AWGN false locks)
        //   - Registered evaluation fires on next cycle via car_blk_eval_q (zero adder->compare cascade at 120 MHz)
        abs_sym_i   = sym_i[14] ? (15'd0 - sym_i) : sym_i;
        abs_sym_q   = sym_q[14] ? (15'd0 - sym_q) : sym_q;
        amp_sum16   = {1'b0, abs_sym_i} + {1'b0, abs_sym_q};
        abs_diff_iq = (abs_sym_i >= abs_sym_q) ? (abs_sym_i - abs_sym_q) : (abs_sym_q - abs_sym_i);
        env_diff16  = (amp_sum16 >= prev_amp_sum_q) ? (amp_sum16 - prev_amp_sum_q) : (prev_amp_sum_q - amp_sum16);
        prev_amp_sum_q <= amp_sum16;

        begin
          logic [14:0] abs_car_i15, abs_car_q15;
          abs_car_i15 = ((mod_mode_q == 2'd3) && !pn_ranging_en_q) ? (ip15[14] ? 15'd0 : ip15) : abs_sym_i;
          abs_car_q15 = ((mod_mode_q == 2'd3) && !pn_ranging_en_q) ? (qp15[14] ? (15'd0 - qp15) : qp15) : abs_sym_q;
          if (car_blk_cnt_q == 4'd0) begin
            car_acc_i_q    <= {4'd0, abs_car_i15};
            car_acc_q_q    <= {4'd0, abs_car_q15};
            car_acc_diff_q <= {4'd0, abs_diff_iq};
            car_acc_sum_q  <= {4'd0, amp_sum16};
            car_blk_cnt_q  <= 4'd1;
          end else begin
            car_acc_i_q    <= car_acc_i_q    + {4'd0, abs_car_i15};
            car_acc_q_q    <= car_acc_q_q    + {4'd0, abs_car_q15};
            car_acc_diff_q <= car_acc_diff_q + {4'd0, abs_diff_iq};
            car_acc_sum_q  <= car_acc_sum_q  + {4'd0, amp_sum16};
            if (car_blk_cnt_q == 4'd15) begin
              car_snap_i_q    <= car_acc_i_q    + {4'd0, abs_car_i15};
              car_snap_q_q    <= car_acc_q_q    + {4'd0, abs_car_q15};
              car_snap_diff_q <= car_acc_diff_q + {4'd0, abs_diff_iq};
              car_snap_sum_q  <= car_acc_sum_q  + {4'd0, amp_sum16};
              car_blk_cnt_q   <= 4'd0;
            end else begin
              car_blk_cnt_q  <= car_blk_cnt_q + 4'd1;
            end
          end
        end

        amp_ok_car  = 1'b0;
        phase_ok    = 1'b0;
        nxt_car_cnt = car_lock_cnt_q;
        amp_ok_sym  = (amp_sum16 > 16'd256);
        sym_ok = amp_ok_sym && (env_diff16 < (amp_sum16 >>> 1)) &&
                 (!srrc_4sps_en_q || !gardner_ted_en_r || (gardner_win_cnt_q >= 8'd16));

        nxt_sym_cnt = sym_ok   ? ((sym_lock_cnt_q == 6'd63) ? 6'd63 : (sym_lock_cnt_q + 6'd1))
                               : ((sym_lock_cnt_q == 6'd0)  ? 6'd0  : (sym_lock_cnt_q - 6'd1));
        sym_lock_cnt_q <= nxt_sym_cnt;

        // carrier_lock_q / fll_done_q / handover updated in Stage B2b

        if (sym_lock_cnt_q >= 6'd48)      symbol_lock_q <= 1'b1;
        else if (sym_lock_cnt_q <= 6'd16) symbol_lock_q <= 1'b0;

        // Rotation-invariant OQPSK half-symbol hang-up guard (v2.43.47):
        // Compare aligned staggered eye (|i_derot| + |q_derot_mid|) vs. inverted half-symbol eye
        // (|i_derot_mid| + |q_derot|). If inverted eye exceeds 1.25x aligned eye for 16 net symbols
        // (+1/-2 leaky hysteresis), flip gardner_phase_q by exact Ts/2 (^ 2'd2) without losing CFO lock.
        if (oq_4sps_mid_q && (gardner_win_cnt_q >= 8'd48)) begin
          logic [14:0] abs_mid_i15, abs_on_q15;
          logic [15:0] oq_inv_eye16;
          logic [16:0] oq_good_1p25;
          abs_mid_i15  = i_derot_mid_q[14] ? (15'd0 - i_derot_mid_q) : i_derot_mid_q;
          abs_on_q15   = q_derot_q[14]     ? (15'd0 - q_derot_q)     : q_derot_q;
          oq_inv_eye16 = {1'b0, abs_mid_i15} + {1'b0, abs_on_q15};
          oq_good_1p25 = {1'b0, amp_sum16} + {3'b000, amp_sum16[15:2]};
          if ((oq_inv_eye16 > 16'd256) && ({1'b0, oq_inv_eye16} > oq_good_1p25)) begin
            if (oq_hang_cnt_q == 5'd15) begin
              gardner_phase_q     <= gardner_phase_q ^ 2'd2;
              gardner_mu_q        <= 5'sd0;
              gardner_ted_cnt_q   <= 4'sd0;
              gardner_pend_step_q <= 2'sd0;
              oq_hang_cnt_q       <= 5'd0;
            end else begin
              oq_hang_cnt_q <= oq_hang_cnt_q + 5'd1;
            end
          end else if (amp_sum16 >= oq_inv_eye16) begin
            oq_hang_cnt_q <= (oq_hang_cnt_q <= 5'd2) ? 5'd0 : (oq_hang_cnt_q - 5'd2);
          end
        end else begin
          oq_hang_cnt_q <= 5'd0;
        end

        if (oq_4sps_no_ted) begin
          sliced_bit_i = !i_derot_mid_q[14];
          sliced_bit_q = !q_derot_q[14];
        end else if (oq_4sps_mid_q) begin
          sliced_bit_i    = prev_oq_i_bit_q;
          prev_oq_i_bit_q <= !i_derot_q[14];
          sliced_bit_q    = !q_derot_mid_q[14];
        end else if ((mod_mode_q == 2'd3) && pcm_pm_resid_en_cfg && !pn_ranging_en_q) begin
          // CCSDS 401.0-B Residual-Carrier PCM/PM: I carries unmodulated carrier, Q carries bipolar data
          sliced_bit_i = !q_derot_q[14];
          sliced_bit_q = !q_derot_q[14];
        end else begin
          sliced_bit_i = !i_derot_q[14];
          sliced_bit_q = !q_derot_q[14];
        end

        case (line_code_q)
          2'd1: begin
            decoded_bit_i = sliced_bit_i ^ rx_nrzm_prev_q;
            decoded_bit_q = sliced_bit_q ^ rx_nrzm_prev_q_ch_q;
          end
          2'd2: begin
            decoded_bit_i = ~sliced_bit_i;
            decoded_bit_q = ~sliced_bit_q;
          end
          default: begin
            decoded_bit_i = sliced_bit_i;
            decoded_bit_q = sliced_bit_q;
          end
        endcase

        if (!pn_ranging_en_q) begin
          logic signed [14:0] soft_i_eff, soft_q_eff, soft_src_i;
          logic signed [14:0] abs_ci, abs_pi, min_i, abs_cq, abs_pq, min_q;
          soft_src_i = ((mod_mode_q == 2'd3) && pcm_pm_resid_en_cfg) ? sym_q : sym_i;
          if (line_code_q == 2'd1) begin
            abs_ci     = soft_src_i[14]       ? -soft_src_i       : soft_src_i;
            abs_pi     = rx_prev_soft_i_q[14] ? -rx_prev_soft_i_q : rx_prev_soft_i_q;
            min_i      = (abs_ci < abs_pi)    ? abs_ci            : abs_pi;
            soft_i_eff = (soft_src_i[14] ^ rx_prev_soft_i_q[14]) ? min_i : -min_i;
            abs_cq     = sym_q[14]            ? -sym_q            : sym_q;
            abs_pq     = rx_prev_soft_q_q[14] ? -rx_prev_soft_q_q : rx_prev_soft_q_q;
            min_q      = (abs_cq < abs_pq)    ? abs_cq            : abs_pq;
            soft_q_eff = (sym_q[14] ^ rx_prev_soft_q_q[14]) ? min_q : -min_q;
          end else if (line_code_q == 2'd2) begin
            soft_i_eff = -soft_src_i;
            soft_q_eff = -sym_q;
          end else begin
            soft_i_eff = soft_src_i;
            soft_q_eff = sym_q;
          end
          rx_prev_soft_i_q  <= soft_src_i;
          rx_prev_soft_q_q  <= sym_q;
          rx_soft_valid_out <= 1'b1;
          rx_soft_llr_i_out <= sat_llr4(soft_i_eff);
          rx_soft_llr_q_out <= sat_llr4(soft_q_eff);
        end

        if (pn_ranging_en_q) begin
          rx_nrzm_prev_q      <= 1'b0;
          rx_nrzm_prev_q_ch_q <= 1'b0;
        rx_prev_soft_i_q    <= 15'sd0;
        rx_prev_soft_q_q    <= 15'sd0;
          prev_oq_i_bit_q     <= 1'b0;
          prev_oq_term_i_q    <= 15'sd0;
          rx_shift_byte_q     <= 8'd0;
          rx_bit_cnt_q        <= 3'd0;
        end else if ((mod_mode_q == 2'd1) || (mod_mode_q == 2'd2)) begin
          // True 2-Bit/Symbol QPSK & Ts/2-Staggered OQPSK Dibit Unpacker (4 symbols/byte)
          rx_nrzm_prev_q      <= sliced_bit_i;
          rx_nrzm_prev_q_ch_q <= sliced_bit_q;
          rx_shift_byte_q     <= {rx_shift_byte_q[5:0], decoded_bit_i, decoded_bit_q};

          if (srrc_4sps_en_cfg && gardner_ted_en_cfg && (gardner_win_cnt_q < 8'd16)) begin
            logic [7:0] sym_idx;
            logic [7:0] sym_idx_p1;
            logic [2:0] target_pre_bytes;
            sym_idx          = ((gardner_phase_q != 2'd0) ? (gardner_win_cnt_q - 8'd1) : gardner_win_cnt_q) -
                               (oq_4sps_mid_q ? 8'd1 : 8'd0);
            sym_idx_p1       = sym_idx + 8'd1;
            target_pre_bytes = sym_idx[7] ? 3'd0 : sym_idx_p1[4:2];
            if (target_pre_bytes > gardner_pre_emitted_q) begin
              gardner_pre_emitted_q <= gardner_pre_emitted_q + 3'd1;
              rx_sym_valid_out      <= 1'b1;
              rx_sym_byte_out       <= {rx_shift_byte_q[5:0], decoded_bit_i, decoded_bit_q};
            end
            rx_bit_cnt_q <= sym_idx[7] ? 3'd0 : {1'b0, sym_idx_p1[1:0]};
          end else if (rx_bit_cnt_q >= 3'd3) begin
            rx_bit_cnt_q     <= 3'd0;
            rx_sym_valid_out <= 1'b1;
            rx_sym_byte_out  <= {rx_shift_byte_q[5:0], decoded_bit_i, decoded_bit_q};
          end else begin
            rx_bit_cnt_q <= rx_bit_cnt_q + 3'd1;
          end
        end else begin
          rx_nrzm_prev_q  <= sliced_bit_i;
          rx_shift_byte_q <= {rx_shift_byte_q[6:0], decoded_bit_i};

          if (rx_bit_cnt_q == 3'd7) begin
            rx_bit_cnt_q     <= 3'd0;
            rx_sym_valid_out <= 1'b1;
            rx_sym_byte_out  <= {rx_shift_byte_q[6:0], decoded_bit_i};
          end else begin
            rx_bit_cnt_q <= rx_bit_cnt_q + 3'd1;
          end
        end
      end

      // Pipeline Stage B2b: Registered Costas/FLL Loop Filter, Pre-SRRC Slewer & Carrier Lock Handover (120 MHz closure)
      if (b2_valid_q) begin
        logic signed [15:0] b2_phase_err_s16;
        logic signed [19:0] phase_err_s20, fll_disc_s20, cur_freq_s20, int_step_s20, nxt_freq_s20;
        logic [14:0]        abs_perr15;
        logic signed [5:0]  fll_sgn6;

        b2_phase_err_s16 = $signed({b2_phase_err_q[14], b2_phase_err_q});
        phase_err_s20    = $signed({{5{b2_phase_err_q[14]}}, b2_phase_err_q});
        fll_disc_s20     = $signed({{4{fll_disc_q[15]}}, fll_disc_q});
        cur_freq_s20     = $signed({rx_freq_q16, rx_freq_frac_q4});
        if (fll_assist_en_r && !fll_done_q) begin
          if ((mod_mode_q == 2'd3) && pcm_pm_resid_en_cfg && !pn_ranging_en_q) begin
            // Phase 5 Residual-Carrier FLL acquisition: critically damped for 4-cycle pipe + 8-sym leaky filter
            int_step_s20  = (phase_err_s20 >>> 2) + (fll_disc_s20 <<< 2);
            prop_step_s16 = b2_phase_err_s16 >>> 1;
          end else if ((mod_mode_q == 2'd0) || (mod_mode_q == 2'd3) || pn_ranging_en_q) begin
            int_step_s20  = (phase_err_s20 <<< 1) + (fll_disc_s20 <<< 1);
            prop_step_s16 = b2_phase_err_s16;
          end else if (b2_oq_4sps_mid_q) begin
            logic signed [19:0] costas_int_s20;
            costas_int_s20 = phase_err_s20 <<< 1;
            if (car_lock_cnt_q < 6'd24) begin
              if (costas_int_s20 > 20'sd128)       costas_int_s20 = 20'sd128;
              else if (costas_int_s20 < -20'sd128) costas_int_s20 = -20'sd128;
            end
            int_step_s20  = costas_int_s20 + ((car_lock_cnt_q >= 6'd24) ? (fll_disc_s20 >>> 2) : fll_disc_s20);
            prop_step_s16 = b2_phase_err_s16 <<< 1;
          end else begin
            int_step_s20  = phase_err_s20 + fll_disc_s20;
            prop_step_s16 = b2_phase_err_s16;
          end
        end else if (fll_assist_en_r && carrier_lock_q && (car_trk_settle_q < 7'd32)) begin
          int_step_s20  = (phase_err_s20 + 20'sd1) >>> 1;
          prop_step_s16 = b2_phase_err_s16;
        end else if (carrier_lock_q && (car_trk_settle_q >= (fll_assist_en_r ? 7'd96 : 7'd64))) begin
          int_step_s20  = (phase_err_s20 + 20'sd16) >>> 5;
          prop_step_s16 = (b2_phase_err_s16 + 16'sd4) >>> 3;
        end else if (carrier_lock_q) begin
          int_step_s20  = (phase_err_s20 + 20'sd4) >>> 3;
          prop_step_s16 = (b2_phase_err_s16 + 16'sd2) >>> 2;
        end else if ((mod_mode_q == 2'd3) && pcm_pm_resid_en_cfg && !pn_ranging_en_q) begin
          // Gear-1 Residual-Carrier PCM/PM acquisition: critically damped for 4-cycle pipe + 8-sym leaky filter
          int_step_s20  = phase_err_s20 >>> 2;
          prop_step_s16 = b2_phase_err_s16 >>> 1;
        end else begin
          // Gear-1 non-FLL acquisition (!carrier_lock_q): 1/16 integral + 1.0x proportional
          int_step_s20  = phase_err_s20;
          prop_step_s16 = b2_phase_err_s16;
        end
        nxt_freq_s20 = cur_freq_s20 + int_step_s20;
        if (fll_assist_en_r) begin
          if (b2_oq_4sps_mid_q) begin
            if (nxt_freq_s20 > 20'sd65536)       nxt_freq_s20 = 20'sd65536;
            else if (nxt_freq_s20 < -20'sd65536) nxt_freq_s20 = -20'sd65536;
          end else begin
            if (nxt_freq_s20 > 20'sd196608)       nxt_freq_s20 = 20'sd196608;
            else if (nxt_freq_s20 < -20'sd196608) nxt_freq_s20 = -20'sd196608;
          end
        end
        nxt_freq_q16          = nxt_freq_s20[19:4];
        int_step_s16          = int_step_s20[19:4];
        rx_freq_q16           <= nxt_freq_s20[19:4];
        rx_freq_frac_q4       <= nxt_freq_s20[3:0];
        rx_freq_est_latched_q <= nxt_freq_s20[19:4];
        rx_phase_q16          <= base_phase_q16 + 16'(prop_step_s16);
        rx_nco_fcw_q          <= 32'h1000_0000 + {{16{nxt_freq_s20[19]}}, nxt_freq_s20[19:4]};

        // Delay-matched pre-SRRC frequency slewer decoupled from combinational nxt_freq_q16 (uses registered rx_freq_q16)
        if (pre_mix_en_r) begin
          logic signed [16:0] pre_fdiff17;
          logic signed [15:0] pre_fstep16;
          pre_fdiff17 = $signed({rx_freq_q16[15], rx_freq_q16}) - $signed({pre_freq_q16[15], pre_freq_q16});
          if ((pre_fdiff17 > -17'sd8) && (pre_fdiff17 < 17'sd8)) begin
            pre_fstep16 = (pre_fdiff17 > 17'sd0) ? 16'sd1 : ((pre_fdiff17 < 17'sd0) ? -16'sd1 : 16'sd0);
          end else begin
            pre_fstep16 = 16'(pre_fdiff17 >>> 3);
          end
          pre_freq_q16  <= pre_freq_q16 + pre_fstep16;
          pre_freq_d1_q <= pre_freq_q16;
          pre_freq_d2_q <= pre_freq_d1_q;
        end else begin
          pre_freq_q16  <= 16'sd0;
          pre_freq_d1_q <= 16'sd0;
          pre_freq_d2_q <= 16'sd0;
        end

        abs_perr15 = b2_phase_err_q[14] ? (15'd0 - b2_phase_err_q) : b2_phase_err_q;
        fll_sgn6   = (fll_disc_q > 16'sd0) ? 6'sd1 : ((fll_disc_q < 16'sd0) ? -6'sd1 : 6'sd0);
        if (b2_car_blk_cnt_q == 4'd0) begin
          car_acc_perr_q <= {4'd0, abs_perr15};
          car_acc_fll_q  <= fll_sgn6;
        end else begin
          car_acc_perr_q <= car_acc_perr_q + {4'd0, abs_perr15};
          car_acc_fll_q  <= car_acc_fll_q  + fll_sgn6;
          if (b2_car_blk_cnt_q == 4'd15) begin
            car_snap_perr_q <= car_acc_perr_q + {4'd0, abs_perr15};
            car_snap_fll_q  <= car_acc_fll_q  + fll_sgn6;
            car_blk_eval_q  <= 1'b1;
          end
        end

        if (car_lock_cnt_q >= 6'd48) begin
          carrier_lock_q <= 1'b1;
          fll_done_q     <= 1'b1;
          // Low-pass frequency snap on FLL->Gear-2a handover (v2.43.54): inherit 8-sym EMA pre_freq_q16
          if (pre_mix_en_r && !fll_done_q) begin
            rx_freq_q16           <= pre_freq_q16;
            rx_freq_frac_q4       <= 4'd0;
            rx_freq_est_latched_q <= pre_freq_q16;
            rx_nco_fcw_q          <= 32'h1000_0000 + {{16{pre_freq_q16[15]}}, pre_freq_q16};
          end
          if (car_trk_settle_q < 7'd96) car_trk_settle_q <= car_trk_settle_q + 7'd1;
        end else if (car_lock_cnt_q <= 6'd16) begin
          carrier_lock_q   <= 1'b0;
          fll_done_q       <= 1'b0;
          car_trk_settle_q <= 7'd0;
        end
      end else if (b1_strobe_now) begin
        rx_phase_q16 <= base_phase_q16;
      end

      // Registered 16-Symbol Carrier Lock Metric Evaluation (v2.43.49, <= 4 logic levels)
      if (car_blk_eval_q) begin
        logic amp_ok_blk, phase_ok_blk;
        amp_ok_blk = (car_snap_sum_q > 20'd2048);
        if ((mod_mode_q == 2'd0) || (mod_mode_q == 2'd3) || pn_ranging_en_q) begin
          // BPSK / PCM-PM / PN-Ranging: sum(|I|) > 1.25 * sum(|Q|) holds >90% down to Es/N0 = -1 dB
          phase_ok_blk = amp_ok_blk && ({1'b0, car_snap_i_q} > ({1'b0, car_snap_q_q} + {3'd0, car_snap_q_q[18:2]}));
        end else if ((mod_mode_q == 2'd2) && srrc_4sps_en_q && gardner_ted_en_r && (line_code_q != 2'd2)) begin
          // 4-SPS OQPSK (v2.43.61): require sum(||I|-|Q||) < 0.375*sum(|I|+|Q|),
          // sum(|phase_err|) < 0.375*sum(|I|+|Q|), AND zero-mean FLL settlement (|car_snap_fll_q| <= 6
          // out of 16 symbols) while !fll_done_q to prevent premature handover before freq reaches CFO.
          logic [19:0] thr_0p375;
          logic [5:0]  abs_fll_blk;
          logic        fll_settled_blk;
          thr_0p375       = {2'd0, car_snap_sum_q[19:2]} + {3'd0, car_snap_sum_q[19:3]};
          abs_fll_blk     = car_snap_fll_q[5] ? (6'd0 - car_snap_fll_q) : car_snap_fll_q;
          fll_settled_blk = (!fll_assist_en_cfg || fll_done_q || (abs_fll_blk <= 6'd6));
          phase_ok_blk    = amp_ok_blk && ({1'b0, car_snap_diff_q} < thr_0p375) &&
                            ({1'b0, car_snap_perr_q} < thr_0p375) && fll_settled_blk;
        end else begin
          // QPSK / 1-SPS OQPSK / PCM-PM: sum(||I|-|Q||) < 0.375 * sum(|I|+|Q|)
          phase_ok_blk = amp_ok_blk && ({1'b0, car_snap_diff_q} < ({2'd0, car_snap_sum_q[19:2]} + {3'd0, car_snap_sum_q[19:3]}));
        end
        car_lock_cnt_q <= phase_ok_blk ? ((car_lock_cnt_q >= 6'd57) ? 6'd63 : (car_lock_cnt_q + 6'd6))
                                       : ((car_lock_cnt_q <= 6'd6)  ? 6'd0  : (car_lock_cnt_q - 6'd6));
      end

      if (mode_changed) begin
        rx_samp_cnt_q       <= 8'd0;
        rx_squelch_cnt_q    <= 4'd0;
        gardner_hang_cnt_q  <= 5'd0;
        oq_hang_cnt_q       <= 5'd0;
        gardner_win_cnt_q     <= 8'd0;
        gardner_phase_q       <= 2'd0;
        gardner_skip_strobe_q <= 1'b0;
        gardner_pre_emitted_q <= 3'd0;
        gardner_mu_q        <= 5'sd0;
        gardner_pend_step_q <= 2'sd0;
        gardner_ted_cnt_q   <= 4'sd0;
        for (int k = 0; k < 4; k++) begin
          mf_hist_i_q[k]     <= 14'sd0;
          mf_hist_q_q[k]     <= 14'sd0;
          prev_env12_q[k]    <= 12'd0;
          gardner_score_q[k] <= 18'sd0;
        end
        res_i_avg_q         <= 15'sd0;
        res_q_avg_q         <= 15'sd0;
        agc_gain_q8_q       <= 16'h0100;
        agc_env_acc_q       <= 16'd16384;
        agc_valid_q         <= 1'b0;
        agc_env_upd_q       <= 1'b0;
        rx_phase_q16        <= 16'd0;
        rx_freq_q16         <= rx_freq_init_cfg;
        rx_freq_frac_q4     <= 4'd0;
        pre_phase_q18       <= 18'd0;
        pre_a0_valid_q      <= 1'b0;
        pre_mix_valid_q     <= 1'b0;
        pre_freq_q16        <= pre_mix_en ? rx_freq_init_cfg : 16'sd0;
        pre_freq_d1_q       <= pre_mix_en ? rx_freq_init_cfg : 16'sd0;
        pre_freq_d2_q       <= pre_mix_en ? rx_freq_init_cfg : 16'sd0;
        fll_prev_ip10_q     <= 10'sd0;
        fll_prev_qp10_q     <= 10'sd0;
        fll_hist_valid_q    <= 1'b0;
        fll_oq_s0_valid_q   <= 1'b0;
        fll_s1_valid_q      <= 1'b0;
        fll_s1_hist_valid_q <= 1'b0;
        fll_s2_valid_q      <= 1'b0;
      fll_s1_oq_mode_q    <= 1'b0;
        fll_disc_q          <= 16'sd0;
        prev_i_sign_q       <= 1'b0;
        prev_q_sign_q       <= 1'b0;
        prev_oq_i_bit_q     <= 1'b0;
        prev_oq_term_i_q    <= 15'sd0;
        fll_done_q          <= 1'b0;
      carrier_lock_q      <= 1'b0;
        symbol_lock_q       <= 1'b0;
        car_lock_cnt_q      <= 6'd0;
        car_blk_cnt_q       <= 4'd0;
        car_blk_eval_q      <= 1'b0;
        car_acc_i_q         <= 19'd0;
        car_acc_q_q         <= 19'd0;
        car_acc_diff_q      <= 19'd0;
      car_acc_perr_q      <= 19'd0;
        car_acc_sum_q       <= 20'd0;
      car_acc_fll_q       <= 6'sd0;
        car_trk_settle_q    <= 7'd0;
        sym_lock_cnt_q      <= 6'd0;
        prev_amp_sum_q      <= 16'd0;
        rx_bit_cnt_q        <= 3'd0;
        rx_shift_byte_q     <= 8'd0;
        rx_nrzm_prev_q      <= 1'b0;
        rx_nrzm_prev_q_ch_q <= 1'b0;
        rx_prev_soft_i_q    <= 15'sd0;
        rx_prev_soft_q_q    <= 15'sd0;
      end

      if (pn_ranging_en_cfg) begin
        b1a_valid_q         <= 1'b0;
        b1_valid_q          <= 1'b0;
        b2_valid_q          <= 1'b0;
        b2_phase_err_q      <= 15'sd0;
        b2_oq_4sps_mid_q    <= 1'b0;
        b2_car_blk_cnt_q    <= 4'd0;
        prev_i_sign_q       <= 1'b0;
        prev_q_sign_q       <= 1'b0;
        prev_oq_i_bit_q     <= 1'b0;
        prev_oq_term_i_q    <= 15'sd0;
        fll_prev_ip10_q     <= 10'sd0;
        fll_prev_qp10_q     <= 10'sd0;
        fll_hist_valid_q    <= 1'b0;
        fll_oq_s0_valid_q   <= 1'b0;
        fll_s1_valid_q      <= 1'b0;
        fll_s1_hist_valid_q <= 1'b0;
        fll_s2_valid_q      <= 1'b0;
      fll_s1_oq_mode_q    <= 1'b0;
        fll_disc_q          <= 16'sd0;
        rx_phase_q16        <= 16'd0;
        rx_freq_q16         <= rx_freq_init_cfg;
        rx_freq_frac_q4     <= 4'd0;
        rx_freq_est_latched_q <= rx_freq_init_cfg;
        pre_phase_q18       <= 18'd0;
        pre_a0_valid_q      <= 1'b0;
        pre_mix_valid_q     <= 1'b0;
        pre_freq_q16        <= pre_mix_en ? rx_freq_init_cfg : 16'sd0;
        pre_freq_d1_q       <= pre_mix_en ? rx_freq_init_cfg : 16'sd0;
        pre_freq_d2_q       <= pre_mix_en ? rx_freq_init_cfg : 16'sd0;
        fll_done_q          <= 1'b0;
        carrier_lock_q      <= 1'b0;
        symbol_lock_q       <= 1'b0;
        car_lock_cnt_q      <= 6'd0;
        car_blk_cnt_q       <= 4'd0;
        car_blk_eval_q      <= 1'b0;
        car_acc_i_q         <= 19'd0;
        car_acc_q_q         <= 19'd0;
        car_acc_diff_q      <= 19'd0;
      car_acc_perr_q      <= 19'd0;
        car_acc_sum_q       <= 20'd0;
      car_acc_fll_q       <= 6'sd0;
        car_trk_settle_q    <= 7'd0;
        sym_lock_cnt_q      <= 6'd0;
        prev_amp_sum_q      <= 16'd0;
        rx_nrzm_prev_q      <= 1'b0;
        rx_nrzm_prev_q_ch_q <= 1'b0;
        rx_prev_soft_i_q    <= 15'sd0;
        rx_prev_soft_q_q    <= 15'sd0;
        rx_shift_byte_q     <= 8'd0;
        rx_bit_cnt_q        <= 3'd0;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // 2-Stage Pipelined Downlink Modulator & 17-Tap Polyphase SRRC Filter (CR-28)
  // ---------------------------------------------------------------------------
  logic [7:0]         tx_cur_byte_q;
  logic [2:0]         tx_bit_idx_q;
  logic [1:0]         tx_sps_phase_q;
  logic               tx_busy_q;
  logic               nrzm_prev_q;
  logic               nrzm_prev_q_ch_q;
  logic               oqpsk_q_delay_q;
  logic [1:0]         oqpsk_pend_q_sym_q;
  logic               tx_acq_active_q;
  logic [5:0]         tx_idle_cnt_q;
  logic [1:0]         tx_sym_i_hist_q [0:4]; // 2'd0 = 0, 2'd1 = +1, 2'd2 = -1
  logic [1:0]         tx_sym_q_hist_q [0:4];
  logic               tx_pipe_valid_q;
  logic [1:0]         tx_pipe_phase_q;
  logic [1:0]         tx_pipe_phase_q_ch_q;
  logic signed [11:0] tx_hist_sum_i_q;
  logic signed [11:0] tx_hist_sum_q_q;

  assign s_axis_tx_tready = !tx_busy_q && !tx_pipe_valid_q && tx_iq_ready_in;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      tx_cur_byte_q        <= 8'd0;
      tx_bit_idx_q         <= 3'd0;
      tx_sps_phase_q       <= 2'd0;
      tx_busy_q            <= 1'b0;
      nrzm_prev_q          <= 1'b0;
      nrzm_prev_q_ch_q     <= 1'b0;
      oqpsk_q_delay_q      <= 1'b0;
      oqpsk_pend_q_sym_q   <= 2'd0;
      tx_acq_active_q      <= 1'b1;
      tx_idle_cnt_q        <= 6'd0;
      for (int k = 0; k < 5; k++) begin
        tx_sym_i_hist_q[k] <= 2'd0;
        tx_sym_q_hist_q[k] <= 2'd0;
      end
      tx_pipe_valid_q      <= 1'b0;
      tx_pipe_phase_q      <= 2'd0;
      tx_pipe_phase_q_ch_q <= 2'd0;
      tx_hist_sum_i_q      <= 12'sd0;
      tx_hist_sum_q_q      <= 12'sd0;
      tx_i_out             <= 12'sd0;
      tx_q_out             <= 12'sd0;
      tx_iq_valid_out      <= 1'b0;
    end else begin
      tx_iq_valid_out <= 1'b0;
      tx_pipe_valid_q <= 1'b0;

      // Tx Stage 2 (3 logic levels: 1 LUT4 + 2 CARRY8): Add Tap 0 to pre-summed history taps 1..4
      // (or output split-phase Manchester half-symbol directly when line_code_cfg == 2'd2)
      if (tx_pipe_valid_q) begin
        if ((mod_mode_cfg == 2'd3) && pcm_pm_resid_en_cfg && !pn_ranging_en_cfg) begin
          logic signed [11:0] srrc_q_full;
          logic signed [23:0] scaled_q24;
          tx_i_out <= pcm_cos_amp; // Constant unmodulated residual carrier +A*cos(beta)
          if (line_code_cfg == 2'd2) begin
            tx_q_out <= tx_hist_sum_q_q[11] ? -pcm_sin_amp : pcm_sin_amp;
          end else begin
            srrc_q_full = tx_tap0_lut4(tx_pipe_phase_q_ch_q, tx_sym_q_hist_q[0]) + tx_hist_sum_q_q;
            scaled_q24  = ($signed({{12{srrc_q_full[11]}}, srrc_q_full}) * $signed({{12{pcm_sin_amp[11]}}, pcm_sin_amp})) >>> 10;
            tx_q_out   <= scaled_q24[11:0];
          end
        end else if (line_code_cfg == 2'd2) begin
          tx_i_out <= tx_hist_sum_i_q;
          tx_q_out <= tx_hist_sum_q_q;
        end else begin
          tx_i_out <= tx_tap0_lut4(tx_pipe_phase_q,      tx_sym_i_hist_q[0]) + tx_hist_sum_i_q;
          tx_q_out <= tx_tap0_lut4(tx_pipe_phase_q_ch_q, tx_sym_q_hist_q[0]) + tx_hist_sum_q_q;
        end
        tx_iq_valid_out <= 1'b1;
      end

      if (mode_changed) begin
        nrzm_prev_q        <= 1'b0;
        nrzm_prev_q_ch_q   <= 1'b0;
        oqpsk_q_delay_q    <= 1'b0;
        oqpsk_pend_q_sym_q <= 2'd0;
        tx_acq_active_q    <= 1'b1;
        tx_idle_cnt_q      <= 6'd0;
        for (int k = 0; k < 5; k++) begin
          tx_sym_i_hist_q[k] <= 2'd0;
          tx_sym_q_hist_q[k] <= 2'd0;
        end
      end

      if (!tx_busy_q) begin
        if (s_axis_tx_tvalid && !tx_pipe_valid_q && tx_iq_ready_in) begin
          logic is_pre_b;
          is_pre_b = (s_axis_tx_tdata == 8'h00) || (s_axis_tx_tdata == 8'h55) || (s_axis_tx_tdata == 8'hAA);
          if (!is_pre_b) begin
            tx_acq_active_q <= 1'b0;
          end
          if (srrc_4sps_en_cfg && !pn_ranging_en_cfg && tx_acq_active_q && is_pre_b &&
              ((mod_mode_cfg == 2'd1) || (mod_mode_cfg == 2'd2))) begin
            if (mod_mode_cfg == 2'd1) begin
              tx_cur_byte_q <= (line_code_cfg == 2'd1) ? 8'hFF : 8'h33;
            end else begin
              tx_cur_byte_q <= (line_code_cfg == 2'd1) ? 8'hDD : 8'h1B;
            end
          end else begin
            tx_cur_byte_q <= s_axis_tx_tdata;
          end
          tx_bit_idx_q   <= 3'd7;
          tx_sps_phase_q <= 2'd0;
          tx_busy_q      <= 1'b1;
          tx_idle_cnt_q  <= 6'd0;
        end else if (tx_idle_cnt_q < 6'd32) begin
          tx_idle_cnt_q <= tx_idle_cnt_q + 6'd1;
          if (tx_idle_cnt_q == 6'd31) begin
            tx_acq_active_q <= 1'b1;
          end
        end
      end else if (!tx_iq_ready_in) begin
        // Hold modulator state when downstream DAC elastic FIFO asserts backpressure
      end else if (!srrc_4sps_en_cfg || pn_ranging_en_cfg) begin
        // 1-SPS Rectangular Symbol Mode (2-bit/symbol dibit on QPSK/OQPSK, 1-bit/symbol on BPSK/PCM-PM)
        if (!pn_ranging_en_cfg && ((mod_mode_cfg == 2'd1) || (mod_mode_cfg == 2'd2))) begin
          logic raw_i, raw_q, coded_i, coded_q;
          raw_i = tx_cur_byte_q[tx_bit_idx_q];
          raw_q = tx_cur_byte_q[tx_bit_idx_q - 3'd1];
          case (line_code_cfg)
            2'd1: begin
              coded_i = raw_i ^ nrzm_prev_q;
              coded_q = raw_q ^ nrzm_prev_q_ch_q;
            end
            2'd2: begin
              coded_i = ~raw_i;
              coded_q = ~raw_q;
            end
            default: begin
              coded_i = raw_i;
              coded_q = raw_q;
            end
          endcase
          nrzm_prev_q      <= coded_i;
          nrzm_prev_q_ch_q <= coded_q;
          tx_i_out         <= coded_i ? 12'sd1024 : -12'sd1024;
          tx_q_out         <= coded_q ? 12'sd1024 : -12'sd1024;
          tx_iq_valid_out  <= 1'b1;

          if (tx_bit_idx_q <= 3'd1) begin
            tx_busy_q <= 1'b0;
          end else begin
            tx_bit_idx_q <= tx_bit_idx_q - 3'd2;
          end
        end else begin
          logic raw_bit;
          logic coded_bit;
          logic q_bit;
          raw_bit = tx_cur_byte_q[tx_bit_idx_q];
          case (line_code_cfg)
            2'd1:    coded_bit = raw_bit ^ nrzm_prev_q;
            2'd2:    coded_bit = raw_bit ^ 1'b1;
            default: coded_bit = raw_bit;
          endcase
          nrzm_prev_q     <= coded_bit;
          q_bit           = pn_ranging_en_cfg ? tx_pn_chip_in : coded_bit;
          oqpsk_q_delay_q <= coded_bit;

          if ((mod_mode_cfg == 2'd3) && pcm_pm_resid_en_cfg && !pn_ranging_en_cfg) begin
            tx_i_out <= pcm_cos_amp;
            tx_q_out <= coded_bit ? pcm_sin_amp : -pcm_sin_amp;
          end else begin
            tx_i_out <= coded_bit ? 12'sd1024 : -12'sd1024;
            tx_q_out <= (mod_mode_cfg == 2'd0 && !pn_ranging_en_cfg) ? 12'sd0 : (q_bit ? 12'sd1024 : -12'sd1024);
          end
          tx_iq_valid_out <= 1'b1;

          if (tx_bit_idx_q == 3'd0) begin
            tx_busy_q <= 1'b0;
          end else begin
            tx_bit_idx_q <= tx_bit_idx_q - 3'd1;
          end
        end
      end else begin
        // Tx Stage 1 (<= 3 logic levels): True 2-Bit/Symbol QPSK & Ts/2-Staggered OQPSK at 4-SPS
        logic [1:0] h_i [1:4];
        logic [1:0] h_q [1:4];
        logic       is_qpsk_oqpsk;
        logic       is_oqpsk_srrc;
        logic [1:0] ph_q_eff;

        is_qpsk_oqpsk = (mod_mode_cfg == 2'd1) || (mod_mode_cfg == 2'd2);
        is_oqpsk_srrc = (mod_mode_cfg == 2'd2) && (line_code_cfg != 2'd2);
        ph_q_eff      = is_oqpsk_srrc ? (tx_sps_phase_q - 2'd2) : tx_sps_phase_q;

        if (tx_sps_phase_q == 2'd0) begin
          logic raw_i, raw_q, coded_i, coded_q;
          raw_i = tx_cur_byte_q[tx_bit_idx_q];
          raw_q = is_qpsk_oqpsk ? tx_cur_byte_q[tx_bit_idx_q - 3'd1] : raw_i;
          case (line_code_cfg)
            2'd1: begin
              coded_i = raw_i ^ nrzm_prev_q;
              coded_q = raw_q ^ nrzm_prev_q_ch_q;
            end
            2'd2: begin
              coded_i = ~raw_i;
              coded_q = ~raw_q;
            end
            default: begin
              coded_i = raw_i;
              coded_q = raw_q;
            end
          endcase
          nrzm_prev_q      <= coded_i;
          nrzm_prev_q_ch_q <= coded_q;
          oqpsk_q_delay_q  <= coded_q;

          tx_sym_i_hist_q[0] <= coded_i ? 2'd1 : 2'd2;
          for (int k = 1; k < 5; k++) begin
            tx_sym_i_hist_q[k] <= tx_sym_i_hist_q[k - 1];
            h_i[k]              = tx_sym_i_hist_q[k - 1];
          end

          if (is_oqpsk_srrc) begin
            oqpsk_pend_q_sym_q <= coded_q ? 2'd1 : 2'd2;
            for (int k = 1; k < 5; k++) begin
              h_q[k] = tx_sym_q_hist_q[k];
            end
          end else begin
            tx_sym_q_hist_q[0] <= (mod_mode_cfg == 2'd0 && !pn_ranging_en_cfg) ? 2'd0 : (coded_q ? 2'd1 : 2'd2);
            for (int k = 1; k < 5; k++) begin
              tx_sym_q_hist_q[k] <= tx_sym_q_hist_q[k - 1];
              h_q[k]              = tx_sym_q_hist_q[k - 1];
            end
          end
        end else if ((tx_sps_phase_q == 2'd2) && is_oqpsk_srrc) begin
          for (int k = 1; k < 5; k++) begin
            h_i[k] = tx_sym_i_hist_q[k];
          end
          tx_sym_q_hist_q[0] <= oqpsk_pend_q_sym_q;
          for (int k = 1; k < 5; k++) begin
            tx_sym_q_hist_q[k] <= tx_sym_q_hist_q[k - 1];
            h_q[k]              = tx_sym_q_hist_q[k - 1];
          end
        end else begin
          for (int k = 1; k < 5; k++) begin
            h_i[k] = tx_sym_i_hist_q[k];
            h_q[k] = tx_sym_q_hist_q[k];
          end
        end

        if (line_code_cfg == 2'd2) begin
          // True 4-SPS Bi-Phi-L (Manchester): first half (ph 0,1) = ~raw_bit, second half (ph 2,3) = raw_bit
          logic manch_first_i, manch_first_q, manch_half_i, manch_half_q;
          manch_first_i   = ~tx_cur_byte_q[tx_bit_idx_q];
          manch_first_q   = is_qpsk_oqpsk ? (~tx_cur_byte_q[tx_bit_idx_q - 3'd1]) : manch_first_i;
          manch_half_i    = (tx_sps_phase_q < 2'd2) ? manch_first_i : (~manch_first_i);
          manch_half_q    = (tx_sps_phase_q < 2'd2) ? manch_first_q : (~manch_first_q);
          tx_hist_sum_i_q <= manch_half_i ? 12'sd1024 : -12'sd1024;
          tx_hist_sum_q_q <= (mod_mode_cfg == 2'd0 && !pn_ranging_en_cfg) ? 12'sd0
                                                                           : (manch_half_q ? 12'sd1024 : -12'sd1024);
        end else begin
          tx_hist_sum_i_q <= tx_pair12_lut6(tx_sps_phase_q, h_i[1], h_i[2]) +
                             tx_pair34_lut6(tx_sps_phase_q, h_i[3], h_i[4]);
          tx_hist_sum_q_q <= tx_pair12_lut6(ph_q_eff,       h_q[1], h_q[2]) +
                             tx_pair34_lut6(ph_q_eff,       h_q[3], h_q[4]);
        end
        tx_pipe_phase_q      <= tx_sps_phase_q;
        tx_pipe_phase_q_ch_q <= ph_q_eff;
        tx_pipe_valid_q      <= 1'b1;

        if (tx_sps_phase_q == 2'd3) begin
          tx_sps_phase_q <= 2'd0;
          if (is_qpsk_oqpsk) begin
            if (tx_bit_idx_q <= 3'd1) begin
              tx_busy_q <= 1'b0;
            end else begin
              tx_bit_idx_q <= tx_bit_idx_q - 3'd2;
            end
          end else begin
            if (tx_bit_idx_q == 3'd0) begin
              tx_busy_q <= 1'b0;
            end else begin
              tx_bit_idx_q <= tx_bit_idx_q - 3'd1;
            end
          end
        end else begin
          tx_sps_phase_q <= tx_sps_phase_q + 2'd1;
        end
      end
    end
  end

endmodule : ccsds_phy_modem
