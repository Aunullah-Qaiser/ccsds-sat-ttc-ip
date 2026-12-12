// =============================================================================
// File Name   : ccsds_ul_short_ldpc_dec.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Synthesizable)
// Description : Official CCSDS 231.1-O-1 Table 2-4 Uplink Short Block-Length
//               Quasi-Cyclic LDPC (128,64) Folded Row-Layered Normalized
//               Min-Sum (L-NMS, alpha=0.75) Iterative Decoder with Early
//               Syndrome Stopping, 64-bit Tail Sequence Detection
//               (0x55555555_555555AA), Inline h_TC De-Randomizer, and 100%
//               Packed-Vector State Storage (Zero Verilator BLKLOOPINIT):
//                 - Embeds the exact 64x128 parity-check matrix H_64x128 from
//                   CCSDS 231.1-O-1 Table 2-4 (d_c=8 check weight, d_v=5 info
//                   variable weight, d_v=3 parity variable weight, G*H^T == 0).
//                 - Folded 16-row-per-clock Layered Normalized Min-Sum (L-NMS)
//                   check-node processor (`LDPC_LNMS_ROW_PASS`, 4 cycles for 64
//                   rows) updating 8-bit signed posterior LLRs (Lv) and 6-bit
//                   signed check-to-variable edge messages (E_{r,s}) with
//                   normalization factor alpha = 0.75 ((3*min + 2) >>> 2).
// =============================================================================
`timescale 1ns / 1ps

module ccsds_ul_short_ldpc_dec
  import ccsds_pkg::*;
#(
  parameter int unsigned MAX_ITER = 24
) (
  input  logic              clk,
  input  logic              rst_n,

  input  logic              ldpc_mode_512_en,
  input  logic              tc_derand_en,

  // Soft-LLR Codeblock Input from RX2 (ccsds_asm_correlator)
  input  logic signed [3:0] cb_llr_in,
  input  logic              cb_hard_bit_in,
  input  logic              cb_start_pulse,
  input  logic              cb_valid_in,

  // Status & EDAC Telemetry Pulses
  output logic              ldpc_tail_detected_pulse,
  output logic              ldpc_converged_pulse,
  output logic              ldpc_uncorr_abort_pulse,

  // 8-bit Decoded & De-Randomized Information Stream to RX4 Deframer
  output logic [7:0]        m_axis_tdata,
  output logic              m_axis_tvalid,
  input  logic              m_axis_tready,
  output logic              m_axis_tlast,
  output logic              m_axis_tabort
);

  // Official CCSDS 231.1-O-1 Table 2-4 (n=128, k=64) Parity-Check Matrix Rows H[0..63]
  localparam logic [127:0] LDPC128_H_ROW_MASK [0:63] = '{
    128'h81002000000202000000800000048000,
    128'h40801000000101000000400000024000,
    128'h20400800800000800000200000012000,
    128'h10200400400000400000100080001000,
    128'h08100200200000200000080040000800,
    128'h04080100100000100000040020000400,
    128'h02040080080000080000020010000200,
    128'h01020040040000040000010008000100,
    128'h00810020020000020000008004000080,
    128'h80400010010000010000004002000040,
    128'h40200008008080000000002001000020,
    128'h20100004004040000000001000800010,
    128'h10080002002020000000000800400008,
    128'h08040001001010000000000400200004,
    128'h04028000000808000000000200100002,
    128'h02014000000404000000000100080001,
    128'h02008001800040008000000080000100,
    128'h0100C000400020004000000040000080,
    128'h00806000200010002000000020000040,
    128'h00403000100008001000000010000020,
    128'h00201800080004000800000008000010,
    128'h00100C00040002000400000004000008,
    128'h00080600020001000200000002000004,
    128'h00040300010000800100000001000002,
    128'h00020180008000400080000000800001,
    128'h000100C0004000200040000000408000,
    128'h80000060002000100020000000204000,
    128'h40000030001000080010000000102000,
    128'h20000018000800040008000000081000,
    128'h1000000C000400020004000000040800,
    128'h08000006000200010002000000020400,
    128'h04000003000180000001000000010200,
    128'h08004000800100020010800000001000,
    128'h04002000C00000010008400000000800,
    128'h02001000600080000004200000000400,
    128'h01000800300040000002100000000200,
    128'h00800400180020000001080000000100,
    128'h004002000C0010008000040000000080,
    128'h00200100060008004000020000000040,
    128'h00100080030004002000010000000020,
    128'h00080040018002001000008000000010,
    128'h0004002000C001000800004000000008,
    128'h00020010006000800400002000000004,
    128'h00010008003000400200001000000002,
    128'h80000004001800200100000800000001,
    128'h40000002000C00100080000400008000,
    128'h20000001000600080040000200004000,
    128'h10008000000300040020000100002000,
    128'h80004000004080040002400080000000,
    128'h40002000002040020001200040000000,
    128'h20001000001020018000100020000000,
    128'h10000800000890004000080010000000,
    128'h08000400000448002000040008000000,
    128'h04000200000224001000020004000000,
    128'h02000100000112000800010002000000,
    128'h01000080800009000400008001000000,
    128'h00800040400004800200004000800000,
    128'h00400020200002400100002000400000,
    128'h00200010100001200080001000200000,
    128'h00100008080000900040000800100000,
    128'h00080004040000480020000400080000,
    128'h00040002020000240010000200040000,
    128'h00020001010000120008000100020000,
    128'h00018000008000090004800000010000
  };

  // Precomputed Row-to-Column Neighbor Lists (64 rows x 8 edges)
  localparam int LDPC128_ROW_COLS [0:63][0:7] = '{
    '{  0,   7,  18,  46,  54,  80, 109, 112},
    '{  1,   8,  19,  47,  55,  81, 110, 113},
    '{  2,   9,  20,  32,  56,  82, 111, 114},
    '{  3,  10,  21,  33,  57,  83,  96, 115},
    '{  4,  11,  22,  34,  58,  84,  97, 116},
    '{  5,  12,  23,  35,  59,  85,  98, 117},
    '{  6,  13,  24,  36,  60,  86,  99, 118},
    '{  7,  14,  25,  37,  61,  87, 100, 119},
    '{  8,  15,  26,  38,  62,  88, 101, 120},
    '{  0,   9,  27,  39,  63,  89, 102, 121},
    '{  1,  10,  28,  40,  48,  90, 103, 122},
    '{  2,  11,  29,  41,  49,  91, 104, 123},
    '{  3,  12,  30,  42,  50,  92, 105, 124},
    '{  4,  13,  31,  43,  51,  93, 106, 125},
    '{  5,  14,  16,  44,  52,  94, 107, 126},
    '{  6,  15,  17,  45,  53,  95, 108, 127},
    '{  6,  16,  31,  32,  49,  64,  96, 119},
    '{  7,  16,  17,  33,  50,  65,  97, 120},
    '{  8,  17,  18,  34,  51,  66,  98, 121},
    '{  9,  18,  19,  35,  52,  67,  99, 122},
    '{ 10,  19,  20,  36,  53,  68, 100, 123},
    '{ 11,  20,  21,  37,  54,  69, 101, 124},
    '{ 12,  21,  22,  38,  55,  70, 102, 125},
    '{ 13,  22,  23,  39,  56,  71, 103, 126},
    '{ 14,  23,  24,  40,  57,  72, 104, 127},
    '{ 15,  24,  25,  41,  58,  73, 105, 112},
    '{  0,  25,  26,  42,  59,  74, 106, 113},
    '{  1,  26,  27,  43,  60,  75, 107, 114},
    '{  2,  27,  28,  44,  61,  76, 108, 115},
    '{  3,  28,  29,  45,  62,  77, 109, 116},
    '{  4,  29,  30,  46,  63,  78, 110, 117},
    '{  5,  30,  31,  47,  48,  79, 111, 118},
    '{  4,  17,  32,  47,  62,  75,  80, 115},
    '{  5,  18,  32,  33,  63,  76,  81, 116},
    '{  6,  19,  33,  34,  48,  77,  82, 117},
    '{  7,  20,  34,  35,  49,  78,  83, 118},
    '{  8,  21,  35,  36,  50,  79,  84, 119},
    '{  9,  22,  36,  37,  51,  64,  85, 120},
    '{ 10,  23,  37,  38,  52,  65,  86, 121},
    '{ 11,  24,  38,  39,  53,  66,  87, 122},
    '{ 12,  25,  39,  40,  54,  67,  88, 123},
    '{ 13,  26,  40,  41,  55,  68,  89, 124},
    '{ 14,  27,  41,  42,  56,  69,  90, 125},
    '{ 15,  28,  42,  43,  57,  70,  91, 126},
    '{  0,  29,  43,  44,  58,  71,  92, 127},
    '{  1,  30,  44,  45,  59,  72,  93, 112},
    '{  2,  31,  45,  46,  60,  73,  94, 113},
    '{  3,  16,  46,  47,  61,  74,  95, 114},
    '{  0,  17,  41,  48,  61,  78,  81,  96},
    '{  1,  18,  42,  49,  62,  79,  82,  97},
    '{  2,  19,  43,  50,  63,  64,  83,  98},
    '{  3,  20,  44,  48,  51,  65,  84,  99},
    '{  4,  21,  45,  49,  52,  66,  85, 100},
    '{  5,  22,  46,  50,  53,  67,  86, 101},
    '{  6,  23,  47,  51,  54,  68,  87, 102},
    '{  7,  24,  32,  52,  55,  69,  88, 103},
    '{  8,  25,  33,  53,  56,  70,  89, 104},
    '{  9,  26,  34,  54,  57,  71,  90, 105},
    '{ 10,  27,  35,  55,  58,  72,  91, 106},
    '{ 11,  28,  36,  56,  59,  73,  92, 107},
    '{ 12,  29,  37,  57,  60,  74,  93, 108},
    '{ 13,  30,  38,  58,  61,  75,  94, 109},
    '{ 14,  31,  39,  59,  62,  76,  95, 110},
    '{ 15,  16,  40,  60,  63,  77,  80, 111}
  };

  typedef enum logic [2:0] {
    LDPC_COLLECT_CB    = 3'd0,
    LDPC_LNMS_ROW_PASS = 3'd1,
    LDPC_EVAL_SYN      = 3'd2,
    LDPC_CHECK_SYN     = 3'd3,
    LDPC_EMIT_BYTES    = 3'd4
  } ldpc_state_e;

  ldpc_state_e         state_q;
  logic [7:0]          bit_idx_q;
  logic [1:0]          row_grp_q;
  logic [4:0]          iter_cnt_q;
  logic [3:0]          emit_idx_q;
  logic [127:0]        hard_cb_q;
  // Packed 1D vectors eliminate unpacked-array reset/loop assignments (Zero Verilator BLKLOOPINIT)
  logic [128*8-1:0]    lv_packed_q;          // 128 x 8-bit signed posterior LLRs [-127..127]
  logic [512*6-1:0]    edge_packed_q;        // 64 rows x 8 edges x 6-bit signed E_{r,s} [-31..31]
  logic [63:0]         syn_vec_q;
  logic [63:0]         info_bits_q;
  logic [7:0]          lfsr_q;

  // Clip signed integer to [-64..63] for 7-bit extrinsic q_{r,s}
  function automatic logic signed [6:0] clip_s7(input logic signed [8:0] x);
    if (x > 9'sd63)       return 7'sd63;
    else if (x < -9'sd64) return -7'sd64;
    else                  return x[6:0];
  endfunction

  // Clip signed integer to [-127..127] for 8-bit posterior L_v
  function automatic logic signed [7:0] clip_s8(input logic signed [10:0] x);
    if (x > 11'sd127)       return 8'sd127;
    else if (x < -11'sd127) return -8'sd127;
    else                    return x[7:0];
  endfunction

  // Convert 4-bit channel LLR + hard bit into 8-bit signed initial L_v = +/- (mag * 4)
  function automatic logic signed [7:0] init_lv_from_ch(
    input logic signed [3:0] llr,
    input logic              hard_bit
  );
    logic [3:0] mag4;
    logic [2:0] mag3;
    logic signed [7:0] pos_val;
    begin
      mag4    = llr[3] ? (-llr) : llr;
      if (mag4 == 4'd0) begin
        return 8'sd0;
      end else begin
        mag3    = (mag4 > 4'd7) ? 3'd7 : mag4[2:0];
        pos_val = $signed({3'b000, mag3, 2'b00});
        return hard_bit ? (-pos_val) : pos_val;
      end
    end
  endfunction

  // Balanced 3-level tournament tree computing 6-bit normalized min1/min2 (alpha=0.75) and mpos
  // Returns {w1[4:0], w2[4:0], mpos[2:0]} (13 bits)
  function automatic logic [12:0] lnms_row_eval8(
    input logic [6:0] mg0, input logic [6:0] mg1,
    input logic [6:0] mg2, input logic [6:0] mg3,
    input logic [6:0] mg4, input logic [6:0] mg5,
    input logic [6:0] mg6, input logic [6:0] mg7
  );
    logic [6:0] p_m1 [0:3];
    logic [6:0] p_m2 [0:3];
    logic [2:0] p_ps [0:3];
    logic [6:0] q_m1 [0:1];
    logic [6:0] q_m2 [0:1];
    logic [2:0] q_ps [0:1];
    logic [6:0] m1, m2;
    logic [2:0] mpos;
    logic [8:0] s1, s2;
    logic [4:0] w1, w2;
    begin
      if (mg0 <= mg1) begin p_m1[0] = mg0; p_m2[0] = mg1; p_ps[0] = 3'd0; end
      else            begin p_m1[0] = mg1; p_m2[0] = mg0; p_ps[0] = 3'd1; end
      if (mg2 <= mg3) begin p_m1[1] = mg2; p_m2[1] = mg3; p_ps[1] = 3'd2; end
      else            begin p_m1[1] = mg3; p_m2[1] = mg2; p_ps[1] = 3'd3; end
      if (mg4 <= mg5) begin p_m1[2] = mg4; p_m2[2] = mg5; p_ps[2] = 3'd4; end
      else            begin p_m1[2] = mg5; p_m2[2] = mg4; p_ps[2] = 3'd5; end
      if (mg6 <= mg7) begin p_m1[3] = mg6; p_m2[3] = mg7; p_ps[3] = 3'd6; end
      else            begin p_m1[3] = mg7; p_m2[3] = mg6; p_ps[3] = 3'd7; end

      if (p_m1[0] <= p_m1[1]) begin
        q_m1[0] = p_m1[0];
        q_ps[0] = p_ps[0];
        q_m2[0] = (p_m2[0] <= p_m1[1]) ? p_m2[0] : p_m1[1];
      end else begin
        q_m1[0] = p_m1[1];
        q_ps[0] = p_ps[1];
        q_m2[0] = (p_m1[0] <= p_m2[1]) ? p_m1[0] : p_m2[1];
      end

      if (p_m1[2] <= p_m1[3]) begin
        q_m1[1] = p_m1[2];
        q_ps[1] = p_ps[2];
        q_m2[1] = (p_m2[2] <= p_m1[3]) ? p_m2[2] : p_m1[3];
      end else begin
        q_m1[1] = p_m1[3];
        q_ps[1] = p_ps[3];
        q_m2[1] = (p_m1[2] <= p_m2[3]) ? p_m1[2] : p_m2[3];
      end

      if (q_m1[0] <= q_m1[1]) begin
        m1   = q_m1[0];
        mpos = q_ps[0];
        m2   = (q_m2[0] <= q_m1[1]) ? q_m2[0] : q_m1[1];
      end else begin
        m1   = q_m1[1];
        mpos = q_ps[1];
        m2   = (q_m1[0] <= q_m2[1]) ? q_m1[0] : q_m2[1];
      end

      // Normalized Min-Sum alpha = 0.75: (3*m + 2) >> 2, saturated to [0..15] to prevent prior saturation
      s1 = ({2'b00, m1} + {1'b0, m1, 1'b0} + 9'd2) >> 2;
      s2 = ({2'b00, m2} + {1'b0, m2, 1'b0} + 9'd2) >> 2;
      w1 = (s1 > 9'd15) ? 5'd15 : s1[4:0];
      w2 = (s2 > 9'd15) ? 5'd15 : s2[4:0];
      return {w1, w2, mpos};
    end
  endfunction

  function automatic logic [7:0] next_tc_lfsr_state(input logic [7:0] cur_lfsr);
    logic [7:0] s;
    logic       fb;
    s = cur_lfsr;
    for (int b = 0; b < 8; b++) begin
      fb = ^(s & LFSR_TC_TAP_MASK);
      s  = {fb, s[7:1]};
    end
    return s;
  endfunction

  function automatic logic [7:0] get_tc_pn_byte(input logic [7:0] cur_lfsr);
    logic [7:0] s;
    logic [7:0] pn;
    logic       fb;
    s = cur_lfsr;
    for (int b = 0; b < 8; b++) begin
      pn[7 - b] = s[0];
      fb        = ^(s & LFSR_TC_TAP_MASK);
      s         = {fb, s[7:1]};
    end
    return pn;
  endfunction

  // Combinational 16-row Layered Normalized Min-Sum update for the active row_grp_q
  logic [128*8-1:0] next_lv_comb;
  logic [16*8*6-1:0] grp_new_edges_comb;

  always_comb begin
    logic signed [7:0] dlv_acc [0:127];
    next_lv_comb       = lv_packed_q;
    grp_new_edges_comb = '0;
    for (int v = 0; v < 128; v++) begin
      dlv_acc[v] = 8'sd0;
    end

    for (int k = 0; k < 16; k++) begin
      int r_idx;
      logic signed [6:0] q_ext [0:7];
      logic              q_sgn [0:7];
      logic [6:0]        q_mag [0:7];
      logic              sgn_prod;
      logic [12:0]       eval_res;
      logic [4:0]        w1, w2;
      logic [2:0]        mpos;

      unique case (row_grp_q)
        2'd0:    r_idx = k;
        2'd1:    r_idx = 16 + k;
        2'd2:    r_idx = 32 + k;
        default: r_idx = 48 + k;
      endcase

      sgn_prod = 1'b0;
      for (int s = 0; s < 8; s++) begin
        int v_col;
        logic signed [7:0] lv_cur;
        logic signed [5:0] e_old;
        logic signed [8:0] diff;
        v_col    = LDPC128_ROW_COLS[r_idx][s];
        lv_cur   = $signed(lv_packed_q[v_col*8 +: 8]);
        e_old    = $signed(edge_packed_q[(r_idx*8 + s)*6 +: 6]);
        diff     = $signed({lv_cur[7], lv_cur}) - $signed({{3{e_old[5]}}, e_old});
        q_ext[s] = clip_s7(diff);
        q_sgn[s] = q_ext[s][6];
        q_mag[s] = q_sgn[s] ? (-q_ext[s]) : q_ext[s];
        sgn_prod = sgn_prod ^ q_sgn[s];
      end

      eval_res = lnms_row_eval8(
        q_mag[0], q_mag[1], q_mag[2], q_mag[3],
        q_mag[4], q_mag[5], q_mag[6], q_mag[7]
      );
      w1   = eval_res[12:8];
      w2   = eval_res[7:3];
      mpos = eval_res[2:0];

      for (int s = 0; s < 8; s++) begin
        int v_col;
        logic              out_sgn;
        logic [4:0]        out_mag;
        logic signed [5:0] e_old;
        logic signed [5:0] e_new;
        logic signed [7:0] e_delta;
        v_col   = LDPC128_ROW_COLS[r_idx][s];
        out_sgn = sgn_prod ^ q_sgn[s];
        out_mag = (3'(s) == mpos) ? w2 : w1;
        e_new   = out_sgn ? (-$signed({1'b0, out_mag})) : $signed({1'b0, out_mag});
        e_old   = $signed(edge_packed_q[(r_idx*8 + s)*6 +: 6]);
        e_delta = $signed({{2{e_new[5]}}, e_new}) - $signed({{2{e_old[5]}}, e_old});
        grp_new_edges_comb[(k*8 + s)*6 +: 6] = e_new;
        dlv_acc[v_col] = dlv_acc[v_col] + e_delta;
      end
    end

    for (int v = 0; v < 128; v++) begin
      logic signed [7:0]  lv_cur;
      logic signed [10:0] lv_sum;
      lv_cur = $signed(lv_packed_q[v*8 +: 8]);
      lv_sum = $signed({{3{lv_cur[7]}}, lv_cur}) + $signed({{3{dlv_acc[v][7]}}, dlv_acc[v]});
      next_lv_comb[v*8 +: 8] = clip_s8(lv_sum);
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state_q                  <= LDPC_COLLECT_CB;
      bit_idx_q                <= 8'd0;
      row_grp_q                <= 2'd0;
      iter_cnt_q               <= 5'd0;
      emit_idx_q               <= 4'd0;
      hard_cb_q                <= 128'd0;
      lv_packed_q              <= '0;
      edge_packed_q            <= '0;
      syn_vec_q                <= 64'd0;
      info_bits_q              <= 64'd0;
      lfsr_q                   <= LFSR_INIT_ALL_ONES;
      ldpc_tail_detected_pulse <= 1'b0;
      ldpc_converged_pulse     <= 1'b0;
      ldpc_uncorr_abort_pulse  <= 1'b0;
      m_axis_tdata             <= 8'h00;
      m_axis_tvalid            <= 1'b0;
      m_axis_tlast             <= 1'b0;
      m_axis_tabort            <= 1'b0;
    end else begin
      ldpc_tail_detected_pulse <= 1'b0;
      ldpc_converged_pulse     <= 1'b0;
      ldpc_uncorr_abort_pulse  <= 1'b0;
      if (m_axis_tready) begin
        m_axis_tvalid <= 1'b0;
        m_axis_tlast  <= 1'b0;
        m_axis_tabort <= 1'b0;
      end

      unique case (state_q)
        LDPC_COLLECT_CB: begin
          if (cb_valid_in) begin
            if (cb_start_pulse) begin
              lfsr_q                   <= LFSR_INIT_ALL_ONES;
              hard_cb_q[127]           <= cb_hard_bit_in;
              lv_packed_q[0 +: 8]      <= init_lv_from_ch(cb_llr_in, cb_hard_bit_in);
              edge_packed_q            <= '0;
              bit_idx_q                <= 8'd1;
            end else begin
              hard_cb_q[127 - bit_idx_q[6:0]]        <= cb_hard_bit_in;
              lv_packed_q[bit_idx_q[6:0]*8 +: 8]     <= init_lv_from_ch(cb_llr_in, cb_hard_bit_in);

              if (bit_idx_q == 8'd63) begin
                logic [63:0] first64;
                logic [63:0] tail_diff;
                logic [6:0]  tail_err_cnt;
                first64      = {hard_cb_q[127:65], cb_hard_bit_in};
                tail_diff    = first64 ^ CLTU_TAIL_SEQ_LDPC_55;
                tail_err_cnt = 7'd0;
                for (int b = 0; b < 64; b++) begin
                  tail_err_cnt = tail_err_cnt + {6'd0, tail_diff[b]};
                end
                if (tail_err_cnt <= 7'd2) begin
                  ldpc_tail_detected_pulse <= 1'b1;
                  m_axis_tvalid            <= 1'b1;
                  m_axis_tlast             <= 1'b1;
                  m_axis_tdata             <= CLTU_IDLE_FILL_OCTET;
                  bit_idx_q                <= 8'd0;
                end else begin
                  bit_idx_q <= bit_idx_q + 8'd1;
                end
              end else if (bit_idx_q == 8'd127) begin
                bit_idx_q     <= 8'd0;
                row_grp_q     <= 2'd0;
                iter_cnt_q    <= 5'd0;
                edge_packed_q <= '0;
                state_q       <= LDPC_LNMS_ROW_PASS;
              end else begin
                bit_idx_q <= bit_idx_q + 8'd1;
              end
            end
          end
        end

        LDPC_LNMS_ROW_PASS: begin
          lv_packed_q <= next_lv_comb;
          unique case (row_grp_q)
            2'd0: begin
              edge_packed_q[0*16*8*6 +: 16*8*6] <= grp_new_edges_comb;
              row_grp_q <= 2'd1;
            end
            2'd1: begin
              edge_packed_q[1*16*8*6 +: 16*8*6] <= grp_new_edges_comb;
              row_grp_q <= 2'd2;
            end
            2'd2: begin
              edge_packed_q[2*16*8*6 +: 16*8*6] <= grp_new_edges_comb;
              row_grp_q <= 2'd3;
            end
            default: begin
              edge_packed_q[3*16*8*6 +: 16*8*6] <= grp_new_edges_comb;
              row_grp_q <= 2'd0;
              state_q   <= LDPC_EVAL_SYN;
            end
          endcase
        end

        LDPC_EVAL_SYN: begin
          logic [127:0] cur_hard;
          for (int v = 0; v < 128; v++) begin
            cur_hard[127 - v] = lv_packed_q[v*8 + 7];
          end
          hard_cb_q <= cur_hard;
          for (int r = 0; r < 64; r++) begin
            syn_vec_q[r] <= ^(cur_hard & LDPC128_H_ROW_MASK[r]);
          end
          state_q <= LDPC_CHECK_SYN;
        end

        LDPC_CHECK_SYN: begin
          if (syn_vec_q == 64'd0) begin
            info_bits_q          <= hard_cb_q[127:64];
            emit_idx_q           <= 4'd0;
            ldpc_converged_pulse <= 1'b1;
            state_q              <= LDPC_EMIT_BYTES;
          end else if (iter_cnt_q >= 5'(MAX_ITER - 1)) begin
            ldpc_uncorr_abort_pulse <= 1'b1;
            m_axis_tvalid           <= 1'b1;
            m_axis_tlast            <= 1'b1;
            m_axis_tabort           <= 1'b1;
            m_axis_tdata            <= CLTU_IDLE_FILL_OCTET;
            bit_idx_q               <= 8'd0;
            state_q                 <= LDPC_COLLECT_CB;
          end else begin
            iter_cnt_q <= iter_cnt_q + 5'd1;
            row_grp_q  <= 2'd0;
            state_q    <= LDPC_LNMS_ROW_PASS;
          end
        end

        LDPC_EMIT_BYTES: begin
          if (!m_axis_tvalid || m_axis_tready) begin
            if (emit_idx_q == 4'd8) begin
              emit_idx_q <= 4'd0;
              state_q    <= LDPC_COLLECT_CB;
            end else begin
              logic [7:0] raw_byte;
              logic [7:0] pn_byte;
              raw_byte      = info_bits_q[63:56];
              pn_byte       = tc_derand_en ? get_tc_pn_byte(lfsr_q) : 8'h00;
              m_axis_tdata  <= raw_byte ^ pn_byte;
              m_axis_tvalid <= 1'b1;
              info_bits_q   <= {info_bits_q[55:0], 8'h00};
              lfsr_q        <= next_tc_lfsr_state(lfsr_q);
              emit_idx_q    <= emit_idx_q + 4'd1;
            end
          end
        end

        default: state_q <= LDPC_COLLECT_CB;
      endcase
    end
  end

endmodule : ccsds_ul_short_ldpc_dec
