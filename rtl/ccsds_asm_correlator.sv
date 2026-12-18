// =============================================================================
// File Name   : ccsds_asm_correlator.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Synthesizable)
// Description : Uplink & Crosslink Soft-LLR / Hard-Bit Synchronization
//               Correlator (RX2 in signal flow chain, Audit R1-2, v2.41.0):
//                 - Correlates against 16-bit CLTU Start (16'hEB90), 64-bit
//                   Short-LDPC Start (64'h0347_76C7_2728_95B0), 24-bit Prox-1
//                   ASM (24'hFAF320), or 32-bit TM ASM (32'h1ACFFC1D).
//                 - Resolves all 6 BPSK/QPSK/OQPSK phase & differential states:
//                     Mode 0 (0 deg):       (bi,  bq)
//                     Mode 1 (90 deg):      (~bq, bi)
//                     Mode 2 (180 deg):     (~bi, ~bq)
//                     Mode 3 (270 deg):     (bq,  ~bi)
//                     Mode 4 (NRZ-M 90/270):(bq,  bi)
//                     Mode 5 (Inv Swap):    (~bq, ~bi)
//                 - Establishes exact codeblock & dibit boundary BEFORE
//                   BCH(63,56) or Short-Block LDPC decoding.
// =============================================================================
`timescale 1ns / 1ps

module ccsds_asm_correlator
  import ccsds_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,

  // Configuration & Frame Termination Feedback
  input  logic [1:0]  sync_mode,            // 0=CLTU 16b (0xEB90), 1=LDPC 64b, 2=Prox1 24b, 3=TM 32b
  input  logic [2:0]  hamming_thresh,       // Allowed bit errors in sync marker (0..4)
  input  logic        tail_or_abort_pulse,  // Returns correlator to SEARCH state

  // Incoming Symbol Stream from Demodulator / Viterbi (clk_tc_safe)
  input  logic signed [3:0] sym_llr_in,     // +7 = strong '0', -7 = strong '1'
  input  logic              sym_valid_in,

  // Codeblock-Aligned Output Stream to BCH / Short-LDPC Decoder
  output logic signed [3:0] cb_llr_out,
  output logic              cb_hard_bit_out,
  output logic              cb_start_pulse, // Asserts on first bit following sync marker
  output logic              cb_valid_out,
  output logic              sync_locked,
  output logic              phase_inverted
);

  logic [63:0] shift_reg_q;
  logic [6:0]  bit_fill_cnt_q;
  logic        locked_q;
  logic [2:0]  rot_mode_q;
  logic        dibit_phase_q;
  logic        hold_bit_q;
  logic        start_pending_q;

  logic        hard_bit_in;
  logic [63:0] next_shift;
  logic [5:0]  match_vec;
  logic [2:0]  win_mode;
  logic        need_dibit_pair;
  logic        unrot_first_bit;
  logic        unrot_second_bit;

  // Hard bit slice: negative LLR (< 0) represents logic '1', non-negative represents logic '0'
  assign hard_bit_in     = sym_llr_in[3];
  assign next_shift      = {shift_reg_q[62:0], hard_bit_in};
  assign need_dibit_pair = (rot_mode_q == 3'd1) || (rot_mode_q == 3'd3) ||
                           (rot_mode_q == 3'd4) || (rot_mode_q == 3'd5);

  function automatic logic [6:0] popcount64(input logic [63:0] v);
    logic [6:0] cnt;
    cnt = 7'd0;
    for (int i = 0; i < 64; i++) begin
      cnt = cnt + {6'd0, v[i]};
    end
    return cnt;
  endfunction

  function automatic logic [63:0] map_asm_pattern(input logic [63:0] p, input int m);
    logic [63:0] out;
    out = 64'd0;
    for (int d = 0; d < 64; d += 2) begin
      logic bi, bq, ri, rq;
      bi = p[d + 1];
      bq = p[d];
      unique case (m)
        0: begin ri =  bi; rq =  bq; end
        1: begin ri = ~bq; rq =  bi; end
        2: begin ri = ~bi; rq = ~bq; end
        3: begin ri =  bq; rq = ~bi; end
        4: begin ri =  bq; rq =  bi; end
        default: begin ri = ~bq; rq = ~bi; end
      endcase
      out[d + 1] = ri;
      out[d]     = rq;
    end
    return out;
  endfunction

  always_comb begin
    logic [6:0] req_bits;
    req_bits  = 7'd16;
    match_vec = 6'd0;
    win_mode  = 3'd0;

    for (int m = 0; m < 6; m++) begin
      logic [63:0] diff_m;
      logic [6:0]  dist_m;
      logic [2:0]  eff_thresh;
      diff_m     = 64'd0;
      if (sync_mode == 2'd0) begin
        // CCSDS 231.0-B-4 16-bit CLTU start sequence (0xEB90): cap at <=1 bit error on 0/180 deg
        eff_thresh = ((m != 0) && (m != 2)) ? 3'd0 : ((hamming_thresh > 3'd1) ? 3'd1 : hamming_thresh);
      end else begin
        eff_thresh = hamming_thresh;
      end
      if ((sync_mode == 2'd0) && ((m == 0) || (m == 2)) &&
          ((next_shift[14:0] == 15'h6BB0) || (next_shift[14:0] == 15'h144F))) begin
        eff_thresh = 3'd0;
      end

      unique case (sync_mode)
        2'd0: begin
          logic [63:0] pat16;
          req_bits = 7'd16;
          pat16    = map_asm_pattern({48'd0, CLTU_START_SEQ_16B}, m);
          diff_m   = {48'd0, next_shift[15:0] ^ pat16[15:0]};
        end
        2'd1: begin
          logic [63:0] pat64;
          req_bits = 7'd64;
          pat64    = map_asm_pattern(UL_LDPC_START_SEQ_64B, m);
          diff_m   = next_shift ^ pat64;
        end
        2'd2: begin
          logic [63:0] pat24;
          req_bits = 7'd24;
          pat24    = map_asm_pattern({40'd0, PROX1_ASM_24B}, m);
          diff_m   = {40'd0, next_shift[23:0] ^ pat24[23:0]};
        end
        default: begin
          logic [63:0] pat32;
          req_bits = 7'd32;
          pat32    = map_asm_pattern({32'd0, DL_ASM_TM_RS_CONV_32B}, m);
          diff_m   = {32'd0, next_shift[31:0] ^ pat32[31:0]};
        end
      endcase

      dist_m       = popcount64(diff_m);
      match_vec[m] = ((bit_fill_cnt_q + 7'd1) >= req_bits) && (dist_m <= {4'd0, eff_thresh});
    end

    if (match_vec[0])      win_mode = 3'd0;
    else if (match_vec[2]) win_mode = 3'd2;
    else if (match_vec[1]) win_mode = 3'd1;
    else if (match_vec[3]) win_mode = 3'd3;
    else if (match_vec[4]) win_mode = 3'd4;
    else if (match_vec[5]) win_mode = 3'd5;

    // Inverse dibit mapping when dibit_phase_q == 1 (bi = hold_bit_q, bq = hard_bit_in):
    //   Mode 1 (90 deg:   ri=~bq, rq=bi)  -> orig_i = bq,  orig_q = ~bi
    //   Mode 3 (270 deg:  ri=bq,  rq=~bi) -> orig_i = ~bq, orig_q = bi
    //   Mode 4 (Swap:     ri=bq,  rq=bi)  -> orig_i = bq,  orig_q = bi
    //   Mode 5 (Inv Swap: ri=~bq, rq=~bi) -> orig_i = ~bq, orig_q = ~bi
    unique case (rot_mode_q)
      3'd1: begin unrot_first_bit =  hard_bit_in; unrot_second_bit = ~hold_bit_q; end
      3'd3: begin unrot_first_bit = ~hard_bit_in; unrot_second_bit =  hold_bit_q; end
      3'd4: begin unrot_first_bit =  hard_bit_in; unrot_second_bit =  hold_bit_q; end
      default: begin unrot_first_bit = ~hard_bit_in; unrot_second_bit = ~hold_bit_q; end
    endcase
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      shift_reg_q     <= 64'd0;
      bit_fill_cnt_q  <= 7'd0;
      locked_q        <= 1'b0;
      rot_mode_q      <= 3'd0;
      dibit_phase_q   <= 1'b0;
      hold_bit_q      <= 1'b0;
      start_pending_q <= 1'b0;
    end else if (tail_or_abort_pulse) begin
      shift_reg_q     <= 64'd0;
      bit_fill_cnt_q  <= 7'd0;
      locked_q        <= 1'b0;
      rot_mode_q      <= 3'd0;
      dibit_phase_q   <= 1'b0;
      hold_bit_q      <= 1'b0;
      start_pending_q <= 1'b0;
    end else if (sym_valid_in) begin
      shift_reg_q <= next_shift;
      if (bit_fill_cnt_q < 7'd64) begin
        bit_fill_cnt_q <= bit_fill_cnt_q + 7'd1;
      end

      if (!locked_q) begin
        if (|match_vec) begin
          locked_q        <= 1'b1;
          rot_mode_q      <= win_mode;
          dibit_phase_q   <= 1'b0;
          hold_bit_q      <= 1'b0;
          start_pending_q <= 1'b1;
        end
      end else begin
        dibit_phase_q <= ~dibit_phase_q;
        if (!need_dibit_pair) begin
          start_pending_q <= 1'b0;
        end else if (dibit_phase_q == 1'b0) begin
          hold_bit_q <= hard_bit_in;
        end else begin
          hold_bit_q      <= unrot_second_bit;
          start_pending_q <= 1'b0;
        end
      end
    end
  end

  assign cb_hard_bit_out = !need_dibit_pair ? ((rot_mode_q == 3'd2) ? (~hard_bit_in) : hard_bit_in)
                                            : (dibit_phase_q ? unrot_first_bit : hold_bit_q);
  assign cb_llr_out      = !need_dibit_pair ? ((rot_mode_q == 3'd2) ? (-sym_llr_in)  : sym_llr_in)
                                            : (cb_hard_bit_out ? -4'sd7 : 4'sd7);
  assign cb_start_pulse  = locked_q && sym_valid_in && start_pending_q &&
                           (!need_dibit_pair || (dibit_phase_q == 1'b1));
  assign cb_valid_out    = locked_q && sym_valid_in &&
                           (!need_dibit_pair || (dibit_phase_q == 1'b1) || !start_pending_q);
  assign sync_locked     = locked_q;
  assign phase_inverted  = (rot_mode_q == 3'd2);

endmodule : ccsds_asm_correlator
