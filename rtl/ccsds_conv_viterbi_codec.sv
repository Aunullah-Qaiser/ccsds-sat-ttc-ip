// =============================================================================
// File Name   : ccsds_conv_viterbi_codec.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Synthesizable, 100% Device-Agnostic)
// Description : Shared CCSDS 131.0-B-5 (Section 3.3) & CCSDS 211.2-B-3
//               Constraint-Length K=7 Convolutional Encoder, CCSDS Puncturer
//               (Rates 1/2, 2/3, 3/4, 5/6, 7/8), True NRZ-L/NRZ-M/Bi-Phi-L
//               Line Coder (TX10), Serial-LLR Erasure Depuncturer, and
//               64-State Soft-LLR ACS Viterbi Trellis Decoder (RX1):
//                 - Generator polynomials: G1 = 7'b1111001 (171o),
//                   G2 = 7'b1011011 (133o) with configurable C2 symbol inversion
//                   (c2_invert_en=1 for basic Rate-1/2 TM/AOS per 131.0-B-5;
//                    0 for Prox-1 or punctured rates per Table 3-1).
//                 - Official CCSDS 131.0-B-5 Table 3-1 puncture patterns:
//                     0 = Rate 1/2 (P=1: C1=[1],             C2=[1])
//                     1 = Rate 2/3 (P=2: C1=[1,0],           C2=[1,1])
//                     2 = Rate 3/4 (P=3: C1=[1,0,1],         C2=[1,1,0])
//                     3 = Rate 5/6 (P=5: C1=[1,0,1,0,1],     C2=[1,1,0,1,0])
//                     4 = Rate 7/8 (P=7: C1=[1,0,0,0,1,0,1], C2=[1,1,1,1,0,1,0])
//                 - True Bi-Phase-L (Manchester) encoding for BOTH C1 and C2
//                   via tx_biphil_c1_out = {c1, ~c1} and tx_biphil_c2_out = {c2, ~c2}.
//                 - Parameterized TRACEBACK_DEPTH (default 35 for Rate 1/2;
//                   recommended 96 for Rate 7/8 punctured operation).
// =============================================================================
`timescale 1ns / 1ps

module ccsds_conv_viterbi_codec
  import ccsds_pkg::*;
#(
  parameter int unsigned TRACEBACK_DEPTH = 35
) (
  input  logic               clk,
  input  logic               rst_n,

  // Configuration
  input  logic               c2_invert_en,
  input  ccsds_line_code_e   line_code_mode,
  input  logic [2:0]         punct_rate_cfg          = 3'd0, // 0=1/2, 1=2/3, 2=3/4, 3=5/6, 4=7/8

  // TX10: Downlink / Bidirectional Convolutional Encoder, Puncturer & Line Coder
  input  logic               tx_bit_in,
  input  logic               tx_bit_valid_in,
  input  logic               tx_punct_sync_reset_in  = 1'b0,
  output logic               tx_sym_c1_out,
  output logic               tx_sym_c2_out,
  output logic               tx_sym_valid_out,
  output logic               tx_punct_c1_en_out,
  output logic               tx_punct_c2_en_out,
  output logic [1:0]         tx_punct_sym_cnt_out,
  output logic               tx_line_coded_c1_out,
  output logic               tx_line_coded_c2_out,
  output logic [1:0]         tx_biphil_c1_out,       // {c1, ~c1} (first half-bit in MSB)
  output logic [1:0]         tx_biphil_c2_out,       // {c2, ~c2} (first half-bit in MSB)

  // RX1: Parallel Pair Soft-LLR Viterbi Decoder Interface (Legacy / Pre-Depunctured)
  // LLRs: +7 = strong '1', -7 = strong '0', 0 = erasure
  input  logic signed [3:0]  rx_sym_c1_llr_in,
  input  logic signed [3:0]  rx_sym_c2_llr_in,
  input  logic               rx_sym_valid_in,

  // RX1-SER: Serial Punctured Soft-LLR Depuncturer Interface (1 LLR/cycle)
  input  logic signed [3:0]  rx_ser_llr_in           = 4'sd0,
  input  logic               rx_ser_llr_valid_in     = 1'b0,
  input  logic               rx_depunct_sync_reset_in = 1'b0,

  // Decoded Hard-Decision Output
  output logic               rx_dec_bit_out,
  output logic               rx_dec_valid_out
);

  localparam int unsigned FILL_W = $clog2(TRACEBACK_DEPTH + 1);

  // ---------------------------------------------------------------------------
  // Helper: CCSDS 131.0-B-5 Table 3-1 Puncture Mask & Period Lookup
  // ---------------------------------------------------------------------------
  function automatic logic [2:0] punct_period_minus1(input logic [2:0] rate_sel);
    unique case (rate_sel)
      3'd1:    return 3'd1; // Rate 2/3, P=2
      3'd2:    return 3'd2; // Rate 3/4, P=3
      3'd3:    return 3'd4; // Rate 5/6, P=5
      3'd4:    return 3'd6; // Rate 7/8, P=7
      default: return 3'd0; // Rate 1/2, P=1
    endcase
  endfunction

  function automatic logic [1:0] punct_mask_c1_c2(
    input logic [2:0] rate_sel,
    input logic [2:0] idx
  );
    // Returns {c1_en, c2_en}
    unique case (rate_sel)
      3'd1: begin // Rate 2/3: C1=[1,0], C2=[1,1]
        return (idx == 3'd0) ? 2'b11 : 2'b01;
      end
      3'd2: begin // Rate 3/4: C1=[1,0,1], C2=[1,1,0]
        unique case (idx)
          3'd0:    return 2'b11;
          3'd1:    return 2'b01;
          default: return 2'b10;
        endcase
      end
      3'd3: begin // Rate 5/6: C1=[1,0,1,0,1], C2=[1,1,0,1,0]
        unique case (idx)
          3'd0:    return 2'b11;
          3'd1:    return 2'b01;
          3'd2:    return 2'b10;
          3'd3:    return 2'b01;
          default: return 2'b10;
        endcase
      end
      3'd4: begin // Rate 7/8: C1=[1,0,0,0,1,0,1], C2=[1,1,1,1,0,1,0]
        unique case (idx)
          3'd0:    return 2'b11;
          3'd1:    return 2'b01;
          3'd2:    return 2'b01;
          3'd3:    return 2'b01;
          3'd4:    return 2'b10;
          3'd5:    return 2'b01;
          default: return 2'b10;
        endcase
      end
      default: begin // Rate 1/2: C1=[1], C2=[1]
        return 2'b11;
      end
    endcase
  endfunction

  // ---------------------------------------------------------------------------
  // 1. K=7 Convolutional Encoder, CCSDS Puncturer & True NRZ-L/NRZ-M/Bi-Phi-L
  // ---------------------------------------------------------------------------
  logic [5:0] conv_sr_q;
  logic       nrzm_prev_q;
  logic [2:0] tx_p_idx_q;

  function automatic logic calc_c1(input logic b_in, input logic [5:0] sr);
    logic [6:0] w;
    w = {b_in, sr};
    return ^(w & POLY_CONV_G1);
  endfunction

  function automatic logic calc_c2(input logic b_in, input logic [5:0] sr, input logic inv_c2);
    logic [6:0] w;
    logic       raw_c2;
    w      = {b_in, sr};
    raw_c2 = ^(w & POLY_CONV_G2);
    return inv_c2 ? ~raw_c2 : raw_c2;
  endfunction

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      conv_sr_q            <= 6'd0;
      nrzm_prev_q          <= 1'b0;
      tx_p_idx_q           <= 3'd0;
      tx_sym_c1_out        <= 1'b0;
      tx_sym_c2_out        <= 1'b0;
      tx_sym_valid_out     <= 1'b0;
      tx_punct_c1_en_out   <= 1'b0;
      tx_punct_c2_en_out   <= 1'b0;
      tx_punct_sym_cnt_out <= 2'd0;
      tx_line_coded_c1_out <= 1'b0;
      tx_line_coded_c2_out <= 1'b0;
      tx_biphil_c1_out     <= 2'b01;
      tx_biphil_c2_out     <= 2'b01;
    end else begin
      tx_sym_valid_out     <= 1'b0;
      tx_punct_c1_en_out   <= 1'b0;
      tx_punct_c2_en_out   <= 1'b0;
      tx_punct_sym_cnt_out <= 2'd0;

      if (tx_punct_sync_reset_in) begin
        conv_sr_q   <= 6'd0;
        nrzm_prev_q <= 1'b0;
        tx_p_idx_q  <= 3'd0;
      end else if (tx_bit_valid_in) begin
        logic       c1_val;
        logic       c2_val;
        logic       m1_val;
        logic       m2_val;
        logic [1:0] p_mask;
        logic       p_c1;
        logic       p_c2;

        c1_val = calc_c1(tx_bit_in, conv_sr_q);
        c2_val = calc_c2(tx_bit_in, conv_sr_q, c2_invert_en);
        p_mask = punct_mask_c1_c2(punct_rate_cfg, tx_p_idx_q);
        p_c1   = p_mask[1];
        p_c2   = p_mask[0];

        conv_sr_q            <= {tx_bit_in, conv_sr_q[5:1]};
        tx_sym_c1_out        <= c1_val;
        tx_sym_c2_out        <= c2_val;
        tx_sym_valid_out     <= 1'b1;
        tx_punct_c1_en_out   <= p_c1;
        tx_punct_c2_en_out   <= p_c2;
        tx_punct_sym_cnt_out <= {1'b0, p_c1} + {1'b0, p_c2};

        if (tx_p_idx_q >= punct_period_minus1(punct_rate_cfg)) begin
          tx_p_idx_q <= 3'd0;
        end else begin
          tx_p_idx_q <= tx_p_idx_q + 3'd1;
        end

        // True Bi-Phase-L 2-chip outputs for BOTH C1 and C2 (never drops C2)
        tx_biphil_c1_out <= {c1_val, ~c1_val};
        tx_biphil_c2_out <= {c2_val, ~c2_val};

        // Line coding on 1-bit symbol outputs (puncture-aware NRZ-M state tracking)
        if (line_code_mode == LINE_NRZ_M) begin
          m1_val = p_c1 ? (nrzm_prev_q ^ c1_val) : nrzm_prev_q;
          m2_val = p_c2 ? (m1_val ^ c2_val)      : m1_val;
          tx_line_coded_c1_out <= m1_val;
          tx_line_coded_c2_out <= m2_val;
          nrzm_prev_q          <= m2_val;
        end else begin
          // NRZ-L and Bi-Phi-L primary symbol outputs preserve both c1_val and c2_val
          tx_line_coded_c1_out <= c1_val;
          tx_line_coded_c2_out <= c2_val;
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // 2. Serial-LLR Depuncturer (Inserts 0-LLR Erasures for Punctured Positions)
  // ---------------------------------------------------------------------------
  logic [2:0]        rx_p_idx_q;
  logic              rx_need_c2_q;
  logic signed [3:0] rx_hold_c1_q;

  logic              depunct_valid_q;
  logic signed [3:0] depunct_c1_q;
  logic signed [3:0] depunct_c2_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_p_idx_q      <= 3'd0;
      rx_need_c2_q    <= 1'b0;
      rx_hold_c1_q    <= 4'sd0;
      depunct_valid_q <= 1'b0;
      depunct_c1_q    <= 4'sd0;
      depunct_c2_q    <= 4'sd0;
    end else begin
      depunct_valid_q <= 1'b0;
      if (rx_depunct_sync_reset_in) begin
        rx_p_idx_q   <= 3'd0;
        rx_need_c2_q <= 1'b0;
        rx_hold_c1_q <= 4'sd0;
      end else if (rx_ser_llr_valid_in) begin
        logic [1:0] r_mask;
        r_mask = punct_mask_c1_c2(punct_rate_cfg, rx_p_idx_q);

        if (r_mask == 2'b11) begin
          if (!rx_need_c2_q) begin
            rx_hold_c1_q <= rx_ser_llr_in;
            rx_need_c2_q <= 1'b1;
          end else begin
            depunct_c1_q    <= rx_hold_c1_q;
            depunct_c2_q    <= rx_ser_llr_in;
            depunct_valid_q <= 1'b1;
            rx_need_c2_q    <= 1'b0;
            if (rx_p_idx_q >= punct_period_minus1(punct_rate_cfg)) begin
              rx_p_idx_q <= 3'd0;
            end else begin
              rx_p_idx_q <= rx_p_idx_q + 3'd1;
            end
          end
        end else if (r_mask == 2'b10) begin
          // C2 punctured -> insert exact 0-LLR erasure on C2
          depunct_c1_q    <= rx_ser_llr_in;
          depunct_c2_q    <= 4'sd0;
          depunct_valid_q <= 1'b1;
          rx_need_c2_q    <= 1'b0;
          if (rx_p_idx_q >= punct_period_minus1(punct_rate_cfg)) begin
            rx_p_idx_q <= 3'd0;
          end else begin
            rx_p_idx_q <= rx_p_idx_q + 3'd1;
          end
        end else begin
          // C1 punctured -> insert exact 0-LLR erasure on C1
          depunct_c1_q    <= 4'sd0;
          depunct_c2_q    <= rx_ser_llr_in;
          depunct_valid_q <= 1'b1;
          rx_need_c2_q    <= 1'b0;
          if (rx_p_idx_q >= punct_period_minus1(punct_rate_cfg)) begin
            rx_p_idx_q <= 3'd0;
          end else begin
            rx_p_idx_q <= rx_p_idx_q + 3'd1;
          end
        end
      end
    end
  end

  // Mux between legacy parallel pair input and serial depuncturer output
  logic              vit_sym_valid_comb;
  logic signed [3:0] vit_c1_llr_comb;
  logic signed [3:0] vit_c2_llr_comb;

  assign vit_sym_valid_comb = rx_sym_valid_in || depunct_valid_q;
  assign vit_c1_llr_comb    = rx_sym_valid_in ? rx_sym_c1_llr_in : depunct_c1_q;
  assign vit_c2_llr_comb    = rx_sym_valid_in ? rx_sym_c2_llr_in : depunct_c2_q;

  // ---------------------------------------------------------------------------
  // 3. 64-State Soft-LLR ACS Viterbi Decoder (Register-Exchange + Argmin Tree)
  // ---------------------------------------------------------------------------
  logic [9:0]                 pm_q        [0:63];
  logic [TRACEBACK_DEPTH-1:0] path_hist_q [0:63];
  logic [FILL_W-1:0]          fill_cnt_q;
  logic                       tb_eval_q;
  logic [9:0]                 l3_pm_q     [0:7];
  logic [7:0]                 l3_bit_q;
  logic                       tb_eval_s2_q;
  logic                       c2_invert_en_q;

  function automatic logic [9:0] branch_dist(
    input logic signed [3:0] llr1,
    input logic signed [3:0] llr2_aligned,
    input logic              exp1,
    input logic              exp2
  );
    logic signed [5:0] d1;
    logic signed [5:0] d2;
    d1 = exp1 ? (6'sd8 - $signed({{2{llr1[3]}}, llr1})) : (6'sd8 + $signed({{2{llr1[3]}}, llr1}));
    d2 = exp2 ? (6'sd8 - $signed({{2{llr2_aligned[3]}}, llr2_aligned})) : (6'sd8 + $signed({{2{llr2_aligned[3]}}, llr2_aligned}));
    return 10'(unsigned'(d1 + d2));
  endfunction

  logic signed [3:0]          llr2_clamped;
  logic signed [3:0]          llr2_eff;
  logic [63:0]                pm_ge64_vec;
  logic [9:0]                 rescale_sub;
  logic [9:0]                 nxt_pm        [0:63];
  logic [TRACEBACK_DEPTH-1:0] nxt_path_hist [0:63];
  logic [9:0]                 l1_pm  [0:31];
  logic [31:0]                l1_bit;
  logic [9:0]                 l2_pm  [0:15];
  logic [15:0]                l2_bit;
  logic [9:0]                 l3_pm  [0:7];
  logic [7:0]                 l3_bit;
  logic [9:0]                 l4_pm  [0:3];
  logic [3:0]                 l4_bit;
  logic [9:0]                 l5_pm  [0:1];
  logic [1:0]                 l5_bit;
  logic                       best_bit;

  always_comb begin
    // Clamp -8 to -7 before negation so -(-8) never wraps in 4-bit signed arithmetic
    llr2_clamped = (vit_c2_llr_comb == -4'sd8) ? -4'sd7 : vit_c2_llr_comb;
    llr2_eff     = c2_invert_en_q ? (-llr2_clamped) : llr2_clamped;

    // Flat common-threshold rescaling computed from registered pm_q[s][9:6]
    for (int s = 0; s < 64; s++) begin
      pm_ge64_vec[s] = |pm_q[s][9:6];
    end
    rescale_sub = (&pm_ge64_vec) ? 10'd64 : 10'd0;

    for (int nxt_s = 0; nxt_s < 64; nxt_s++) begin
      logic        u_bit;
      logic [5:0]  prev_s0;
      logic [5:0]  prev_s1;
      logic [9:0]  bm0, bm1, m0, m1;

      u_bit   = nxt_s[5];
      prev_s0 = {nxt_s[4:0], 1'b0};
      prev_s1 = {nxt_s[4:0], 1'b1};

      bm0 = branch_dist(vit_c1_llr_comb, llr2_eff, calc_c1(u_bit, prev_s0), calc_c2(u_bit, prev_s0, 1'b0));
      bm1 = branch_dist(vit_c1_llr_comb, llr2_eff, calc_c1(u_bit, prev_s1), calc_c2(u_bit, prev_s1, 1'b0));

      m0 = (pm_q[prev_s0] - rescale_sub) + bm0;
      m1 = (pm_q[prev_s1] - rescale_sub) + bm1;

      if (m0 <= m1) begin
        nxt_pm[nxt_s]        = (m0 > 10'd800) ? 10'd800 : m0;
        nxt_path_hist[nxt_s] = {path_hist_q[prev_s0][TRACEBACK_DEPTH-2:0], u_bit};
      end else begin
        nxt_pm[nxt_s]        = (m1 > 10'd800) ? 10'd800 : m1;
        nxt_path_hist[nxt_s] = {path_hist_q[prev_s1][TRACEBACK_DEPTH-2:0], u_bit};
      end
    end

    // Stage 2A (64 -> 8): Device-agnostic 3-level binary argmin tree carrying 1-bit survivor MSB
    for (int i = 0; i < 32; i++) begin
      l1_pm[i]  = (pm_q[2*i] <= pm_q[2*i+1]) ? pm_q[2*i]   : pm_q[2*i+1];
      l1_bit[i] = (pm_q[2*i] <= pm_q[2*i+1]) ? path_hist_q[2*i][TRACEBACK_DEPTH-1]
                                             : path_hist_q[2*i+1][TRACEBACK_DEPTH-1];
    end
    for (int i = 0; i < 16; i++) begin
      l2_pm[i]  = (l1_pm[2*i] <= l1_pm[2*i+1]) ? l1_pm[2*i]  : l1_pm[2*i+1];
      l2_bit[i] = (l1_pm[2*i] <= l1_pm[2*i+1]) ? l1_bit[2*i] : l1_bit[2*i+1];
    end
    for (int i = 0; i < 8; i++) begin
      l3_pm[i]  = (l2_pm[2*i] <= l2_pm[2*i+1]) ? l2_pm[2*i]  : l2_pm[2*i+1];
      l3_bit[i] = (l2_pm[2*i] <= l2_pm[2*i+1]) ? l2_bit[2*i] : l2_bit[2*i+1];
    end

    // Stage 2B (8 -> 1): Registered mid-tree cut (l3_pm_q / l3_bit_q) -> final ML survivor bit
    for (int i = 0; i < 4; i++) begin
      l4_pm[i]  = (l3_pm_q[2*i] <= l3_pm_q[2*i+1]) ? l3_pm_q[2*i]  : l3_pm_q[2*i+1];
      l4_bit[i] = (l3_pm_q[2*i] <= l3_pm_q[2*i+1]) ? l3_bit_q[2*i] : l3_bit_q[2*i+1];
    end
    for (int i = 0; i < 2; i++) begin
      l5_pm[i]  = (l4_pm[2*i] <= l4_pm[2*i+1]) ? l4_pm[2*i]  : l4_pm[2*i+1];
      l5_bit[i] = (l4_pm[2*i] <= l4_pm[2*i+1]) ? l4_bit[2*i] : l4_bit[2*i+1];
    end
    best_bit = (l5_pm[0] <= l5_pm[1]) ? l5_bit[0] : l5_bit[1];
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pm_q[0] <= 10'd0;
      for (int s = 1; s < 64; s++) begin
        pm_q[s] <= 10'd256;
      end
      for (int s = 0; s < 64; s++) begin
        path_hist_q[s] <= '0;
      end
      for (int i = 0; i < 8; i++) begin
        l3_pm_q[i] <= 10'd256;
      end
      l3_bit_q         <= 8'd0;
      fill_cnt_q       <= '0;
      tb_eval_q        <= 1'b0;
      tb_eval_s2_q     <= 1'b0;
      rx_dec_bit_out   <= 1'b0;
      rx_dec_valid_out <= 1'b0;
      c2_invert_en_q   <= 1'b1;
    end else begin
      c2_invert_en_q <= c2_invert_en;

      // Stage 2B: Register final ML survivor bit from mid-tree pipeline registers
      rx_dec_valid_out <= tb_eval_s2_q;
      if (tb_eval_s2_q) begin
        rx_dec_bit_out <= best_bit;
      end

      // Stage 2A: Register 8-way reduced metrics and survivor MSBs (snapshots path_hist_q)
      tb_eval_s2_q <= tb_eval_q;
      if (tb_eval_q) begin
        for (int i = 0; i < 8; i++) begin
          l3_pm_q[i] <= l3_pm[i];
        end
        l3_bit_q <= l3_bit;
      end

      // Stage 1: 64-State Parallel ACS update (or synchronous trellis reset on depunct sync)
      tb_eval_q <= 1'b0;
      if (rx_depunct_sync_reset_in) begin
        pm_q[0] <= 10'd0;
        for (int s = 1; s < 64; s++) begin
          pm_q[s] <= 10'd256;
        end
        for (int s = 0; s < 64; s++) begin
          path_hist_q[s] <= '0;
        end
        fill_cnt_q   <= '0;
        tb_eval_s2_q <= 1'b0;
      end else if (vit_sym_valid_comb) begin
        for (int s = 0; s < 64; s++) begin
          pm_q[s]        <= nxt_pm[s];
          path_hist_q[s] <= nxt_path_hist[s];
        end

        if (fill_cnt_q == FILL_W'(TRACEBACK_DEPTH - 1)) begin
          tb_eval_q <= 1'b1;
        end else begin
          fill_cnt_q <= fill_cnt_q + FILL_W'(1);
        end
      end
    end
  end

endmodule : ccsds_conv_viterbi_codec
