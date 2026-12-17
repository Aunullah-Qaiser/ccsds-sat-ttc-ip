//=============================================================================
// File Name   : ccsds_dl_rs255_223_dec.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : CCSDS 131.0-B-5 (TM Synchronization and Channel Coding)
// Description : Synthesizable Ground EGSE Interleaved Dual-Basis RS(255,223)
//               De-Interleaver (I in {1..5,8}, Q in [0..222]) & Pipelined
//               t=16 Berlekamp-Massey / Chien / Forney Error-Correcting
//               Decoder (100% Device-Agnostic IEEE 1800-2017 SystemVerilog):
//                 - Stores received interleaved information symbols (up to
//                   223 * 8 = 1784 bytes) in a synchronous Simple Dual-Port
//                   (1W/1R) BRAM-inferred buffer (`info_buf [0:2047]`).
//                 - De-interleaves incoming dual-basis symbols on the fly into
//                   I independent 32-root syndrome banks (`syn_q[0:7][0:31]`)
//                   and per-branch Chien/Forney initial powers (`recv_z0_q`,
//                   `recv_r0_q`) across shortened codewords (virtual fill Q).
//                 - Iterates over branches c = 0..I-1:
//                     * Clean branch fast-path: skips BM/Omega/Chien in 1 clk.
//                     * Dirty branch: solves degree-16 Lambda(z) via 2-phase
//                       pipelined BM (64 clks), computes Omega(z) (18 clks),
//                       and runs a 2-stage pipelined Chien/Forney in-place
//                       BRAM correction pass (`RS_DEC_CORR_BRANCH`) with
//                       uncorrectable guard (`1 <= bm_l_q <= 16`).
//                 - Streams corrected interleaved information bytes out on
//                   AXI4-Stream (`RS_DEC_EMIT`) with full backpressure support.
//=============================================================================
`timescale 1ns / 1ps

module ccsds_dl_rs255_223_dec
  import ccsds_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,

  // Configuration
  input  logic [3:0]  interleave_depth_i_cfg, // 1..8 (CCSDS: 1, 2, 3, 4, 5, 8)
  input  logic [7:0]  virtual_fill_q_cfg,     // 0..222 shortened fill bytes

  // Input RS-Coded Block Stream ((255 - Q) * I bytes)
  input  logic        s_axis_tvalid,
  output logic        s_axis_tready,
  input  logic [7:0]  s_axis_tdata,
  input  logic        s_axis_tlast,

  // Output Decoded Information Block Stream ((223 - Q) * I bytes)
  output logic        m_axis_tvalid,
  input  logic        m_axis_tready,
  output logic [7:0]  m_axis_tdata,
  output logic        m_axis_tlast,

  // Status Pulses
  output logic        rs_cw_done_pulse,
  output logic        rs_syndrome_clean_out,
  output logic [15:0] rs_corrected_sym_cnt_out
);

  function automatic logic [7:0] dual_to_std(input logic [7:0] d);
    logic [7:0] s;
    begin
      for (int i = 0; i < 8; i++) begin
        s[7 - i] = ^(d & RS_T_DUAL_TO_STD[i]);
      end
      return s;
    end
  endfunction

  function automatic logic [7:0] std_to_dual(input logic [7:0] s);
    logic [7:0] d;
    begin
      for (int i = 0; i < 8; i++) begin
        d[7 - i] = ^(s & RS_T_STD_TO_DUAL[i]);
      end
      return d;
    end
  endfunction

  function automatic logic [7:0] gf_mul(input logic [7:0] a, input logic [7:0] b);
    logic [7:0] p;
    logic [7:0] cur;
    begin
      p   = 8'd0;
      cur = a;
      for (int i = 0; i < 8; i++) begin
        if (b[i]) p = p ^ cur;
        if (cur[7]) cur = (cur << 1) ^ 8'h87;
        else        cur = (cur << 1);
      end
      return p;
    end
  endfunction

  // All 32 consecutive generator roots alpha^(11*j mod 255) for j = 112..143 (CCSDS 131.0-B-5 Sec 4.3.4)
  localparam logic [7:0] RS_ROOTS_32 [0:31] = '{
    8'h15, 8'h64, 8'h8C, 8'h7C, 8'h02, 8'hDD, 8'hFB, 8'h74,
    8'h78, 8'h3F, 8'hAC, 8'h13, 8'h84, 8'h06, 8'hE0, 8'h8A,
    8'h9C, 8'h88, 8'h41, 8'h73, 8'h35, 8'h0B, 8'h0A, 8'hA7,
    8'h19, 8'h23, 8'h1F, 8'hC3, 8'h95, 8'h5F, 8'h1D, 8'h1E
  };

  // Constant Chien step multipliers (alpha^11)^i = (8'hAD)^i for i = 0..16
  localparam logic [7:0] RS_STEP_POW [0:16] = '{
    8'h01, 8'hAD, 8'hBE, 8'h3A, 8'h3C, 8'hDC, 8'h56, 8'hCA,
    8'h42, 8'h03, 8'h70, 8'h45, 8'h4E, 8'h44, 8'hE3, 8'hFA,
    8'hD9
  };

  // Shared 256x8 GF(256) multiplicative inverse LUT modulo x^8 + x^7 + x^2 + x + 1 (0x187)
  localparam logic [7:0] GF_INV_LUT [0:255] = '{
    8'h00, 8'h01, 8'hC3, 8'h82, 8'hA2, 8'h7E, 8'h41, 8'h5A, 8'h51, 8'h36, 8'h3F, 8'hAC, 8'hE3, 8'h68, 8'h2D, 8'h2A,
    8'hEB, 8'h9B, 8'h1B, 8'h35, 8'hDC, 8'h1E, 8'h56, 8'hA5, 8'hB2, 8'h74, 8'h34, 8'h12, 8'hD5, 8'h64, 8'h15, 8'hDD,
    8'hB6, 8'h4B, 8'h8E, 8'hFB, 8'hCE, 8'hE9, 8'hD9, 8'hA1, 8'h6E, 8'hDB, 8'h0F, 8'h2C, 8'h2B, 8'h0E, 8'h91, 8'hF1,
    8'h59, 8'hD7, 8'h3A, 8'hF4, 8'h1A, 8'h13, 8'h09, 8'h50, 8'hA9, 8'h63, 8'h32, 8'hF5, 8'hC9, 8'hCC, 8'hAD, 8'h0A,
    8'h5B, 8'h06, 8'hE6, 8'hF7, 8'h47, 8'hBF, 8'hBE, 8'h44, 8'h67, 8'h7B, 8'hB7, 8'h21, 8'hAF, 8'h53, 8'h93, 8'hFF,
    8'h37, 8'h08, 8'hAE, 8'h4D, 8'hC4, 8'hD1, 8'h16, 8'hA4, 8'hD6, 8'h30, 8'h07, 8'h40, 8'h8B, 8'h9D, 8'hBB, 8'h8C,
    8'hEF, 8'h81, 8'hA8, 8'h39, 8'h1D, 8'hD4, 8'h7A, 8'h48, 8'h0D, 8'hE2, 8'hCA, 8'hB0, 8'hC7, 8'hDE, 8'h28, 8'hDA,
    8'h97, 8'hD2, 8'hF2, 8'h84, 8'h19, 8'hB3, 8'hB9, 8'h87, 8'hA7, 8'hE4, 8'h66, 8'h49, 8'h95, 8'h99, 8'h05, 8'hA3,
    8'hEE, 8'h61, 8'h03, 8'hC2, 8'h73, 8'hF3, 8'hB8, 8'h77, 8'hE0, 8'hF8, 8'h9C, 8'h5C, 8'h5F, 8'hBA, 8'h22, 8'hFA,
    8'hF0, 8'h2E, 8'hFE, 8'h4E, 8'h98, 8'h7C, 8'hD3, 8'h70, 8'h94, 8'h7D, 8'hEA, 8'h11, 8'h8A, 8'h5D, 8'hBC, 8'hEC,
    8'hD8, 8'h27, 8'h04, 8'h7F, 8'h57, 8'h17, 8'hE5, 8'h78, 8'h62, 8'h38, 8'hAB, 8'hAA, 8'h0B, 8'h3E, 8'h52, 8'h4C,
    8'h6B, 8'hCB, 8'h18, 8'h75, 8'hC0, 8'hFD, 8'h20, 8'h4A, 8'h86, 8'h76, 8'h8D, 8'h5E, 8'h9E, 8'hED, 8'h46, 8'h45,
    8'hB4, 8'hFC, 8'h83, 8'h02, 8'h54, 8'hD0, 8'hDF, 8'h6C, 8'hCD, 8'h3C, 8'h6A, 8'hB1, 8'h3D, 8'hC8, 8'h24, 8'hE8,
    8'hC5, 8'h55, 8'h71, 8'h96, 8'h65, 8'h1C, 8'h58, 8'h31, 8'hA0, 8'h26, 8'h6F, 8'h29, 8'h14, 8'h1F, 8'h6D, 8'hC6,
    8'h88, 8'hF9, 8'h69, 8'h0C, 8'h79, 8'hA6, 8'h42, 8'hF6, 8'hCF, 8'h25, 8'h9A, 8'h10, 8'h9F, 8'hBD, 8'h80, 8'h60,
    8'h90, 8'h2F, 8'h72, 8'h85, 8'h33, 8'h3B, 8'hE7, 8'h43, 8'h89, 8'hE1, 8'h8F, 8'h23, 8'hC1, 8'hB5, 8'h92, 8'h4F
  };

  typedef enum logic [2:0] {
    RS_DEC_RECV        = 3'd0,
    RS_DEC_LOAD_SYN    = 3'd1,
    RS_DEC_SOLVE_BM    = 3'd2,
    RS_DEC_SOLVE_OMEGA = 3'd3,
    RS_DEC_CORR_BRANCH = 3'd4,
    RS_DEC_EMIT        = 3'd5
  } rs_dec_state_e;

  // Device-Agnostic Synchronous Simple Dual-Port (1W/1R) BRAM Buffer (2048 x 8 = 1x 18Kb BRAM)
  logic [7:0] info_buf [0:2047];
  logic [7:0] buf_rd_data_q;

  rs_dec_state_e state_q;

  // Latched Per-Block Interleaving & Shortening Configuration
  logic [3:0]    eff_i_q;
  logic [7:0]    eff_q_q;
  logic [7:0]    branch_info_len_q;
  logic [15:0]   info_len_q;

  // Receive & De-Interleave Counters
  logic [15:0]   byte_cnt_q;
  logic [2:0]    rx_branch_q;
  logic [7:0]    rx_sym_q;

  // 8 Interleaved Syndrome Banks + Per-Branch Chien/Forney Initial Powers
  logic [7:0]    syn_q      [0:7][0:31];
  logic [7:0]    recv_z0_q  [0:7];
  logic [7:0]    recv_r0_q  [0:7];

  // Active Branch Solver Context (Loaded in RS_DEC_LOAD_SYN to keep <= 5 LUT levels)
  logic [2:0]    solve_branch_q;
  logic [7:0]    cur_syn_q  [0:31];
  logic [7:0]    cur_z0_q;
  logic [7:0]    cur_r0_q;
  logic          frame_syn_clean_q;
  logic          branch_corr_ok_q;

  // Pipelined Berlekamp-Massey, Omega & Chien Search Registers (t = 16)
  logic [4:0]    bm_step_q;
  logic          bm_phase_q;
  logic [7:0]    bm_c_q       [0:16];
  logic [7:0]    bm_zb_q      [0:16];
  logic [7:0]    bm_syn_win_q [0:16];
  logic [5:0]    bm_l_q;
  logic [7:0]    bm_bval_q;
  logic [7:0]    bm_disc_q;
  logic [7:0]    bm_inv_bval_q;
  logic [7:0]    bm_next_syn_q;

  // Omega & Chien Initialization Pipeline Registers
  logic [7:0]    z0_pow_q;
  logic [7:0]    omg_val_q;
  logic [7:0]    omg_z0_pow_q;
  logic [3:0]    omg_idx_dly_q;
  logic          omg_val_en_q;
  logic [7:0]    chien_lam_q  [0:16];
  logic [7:0]    chien_omg_q  [0:15];
  logic [7:0]    chien_r0_q;

  // 2-Stage Pipelined In-Place Branch Correction Registers (RS_DEC_CORR_BRANCH)
  logic [7:0]    corr_sym_q;
  logic [10:0]   corr_addr_q;
  logic          s1_valid_q;
  logic [10:0]   s1_addr_q;
  logic          s1_is_root_q;
  logic [7:0]    s1_inv_deriv_q;
  logic [7:0]    s1_omg_r0_q;
  logic          s2_wr_en_q;
  logic [10:0]   s2_wr_addr_q;
  logic [7:0]    s2_wr_data_q;
  logic [15:0]   corr_cnt_q;

  // Stall-Safe AXI4-Stream BRAM Readout Pipeline (RS_DEC_EMIT)
  logic [15:0]   out_idx_q;
  logic          emit_s1_valid_q;
  logic          emit_s1_last_q;

  // Combinational Control & Math Wires
  logic [3:0]    san_i_cfg;
  logic [7:0]    san_q_cfg;
  logic [3:0]    cur_i_comb;
  logic [7:0]    cur_q_comb;
  logic [7:0]    branch_info_len_comb;
  logic [15:0]   info_limit_comb;
  logic          recv_wr_en;
  logic          buf_wr_en_comb;
  logic [10:0]   buf_wr_addr_comb;
  logic [7:0]    buf_wr_data_comb;
  logic          emit_advance_comb;
  logic          buf_rd_en_comb;
  logic [10:0]   buf_rd_addr_comb;
  logic [7:0]    branch_syn_or_comb;
  logic          branch_syn_zero_comb;
  logic [7:0]    dot_prod_comb;
  logic [7:0]    emit_lam_even_comb;
  logic [7:0]    emit_lam_odd_comb;
  logic [7:0]    emit_lam_comb;
  logic [7:0]    emit_omg_comb;
  logic [7:0]    inv_lut_addr;
  logic [7:0]    inv_lut_data;

  assign san_i_cfg            = (interleave_depth_i_cfg == 4'd0) ? 4'd1 :
                                ((interleave_depth_i_cfg > 4'd8) ? 4'd8 : interleave_depth_i_cfg);
  assign san_q_cfg            = (virtual_fill_q_cfg > 8'd222) ? 8'd222 : virtual_fill_q_cfg;
  assign cur_i_comb           = (byte_cnt_q == 16'd0) ? san_i_cfg : eff_i_q;
  assign cur_q_comb           = (byte_cnt_q == 16'd0) ? san_q_cfg : eff_q_q;
  assign branch_info_len_comb = 8'd223 - cur_q_comb;
  assign info_limit_comb      = {8'd0, branch_info_len_comb} * {12'd0, cur_i_comb};

  assign s_axis_tready            = (state_q == RS_DEC_RECV);
  assign rs_corrected_sym_cnt_out = corr_cnt_q;
  assign recv_wr_en               = (state_q == RS_DEC_RECV) && s_axis_tvalid && (byte_cnt_q < info_limit_comb);
  assign emit_advance_comb        = (!m_axis_tvalid || m_axis_tready);

  // Simple Dual-Port BRAM Write Mux (RS_DEC_RECV ingest OR RS_DEC_CORR_BRANCH registered writeback)
  assign buf_wr_en_comb   = recv_wr_en || ((state_q == RS_DEC_CORR_BRANCH) && s2_wr_en_q);
  assign buf_wr_addr_comb = (state_q == RS_DEC_RECV) ? byte_cnt_q[10:0] : s2_wr_addr_q;
  assign buf_wr_data_comb = (state_q == RS_DEC_RECV) ? s_axis_tdata     : s2_wr_data_q;

  // Simple Dual-Port BRAM Read Mux (RS_DEC_CORR_BRANCH Chien read OR RS_DEC_EMIT readout)
  assign buf_rd_en_comb   = ((state_q == RS_DEC_CORR_BRANCH) && (corr_sym_q < branch_info_len_q)) ||
                            ((state_q == RS_DEC_EMIT) && emit_advance_comb && (out_idx_q < info_len_q));
  assign buf_rd_addr_comb = (state_q == RS_DEC_CORR_BRANCH) ? corr_addr_q : out_idx_q[10:0];

  // Pure Synchronous 1W/1R BRAM Inference Block (No Async Reset on Array)
  always_ff @(posedge clk) begin
    if (buf_wr_en_comb) begin
      info_buf[buf_wr_addr_comb] <= buf_wr_data_comb;
    end
    if (buf_rd_en_comb) begin
      buf_rd_data_q <= info_buf[buf_rd_addr_comb];
    end
  end

  // Fast-Path Clean-Branch Zero-Syndrome Check for Active solve_branch_q
  always_comb begin
    branch_syn_or_comb = 8'd0;
    for (int k = 0; k < 32; k++) begin
      branch_syn_or_comb = branch_syn_or_comb | syn_q[solve_branch_q][k];
    end
    branch_syn_zero_comb = (branch_syn_or_comb == 8'd0);
  end

  // Shared 16-Tap GF(256) Inner-Product Tree (Used by Both BM Discrepancy and Omega Polynomial)
  always_comb begin
    dot_prod_comb = bm_syn_win_q[0];
    for (int i = 1; i <= 16; i++) begin
      logic tap_en;
      if (state_q == RS_DEC_SOLVE_BM) begin
        tap_en = (bm_l_q >= 6'(i));
      end else begin
        tap_en = (i < 16);
      end
      if (tap_en) begin
        dot_prod_comb = dot_prod_comb ^ gf_mul(bm_c_q[i], bm_syn_win_q[i]);
      end
    end
  end

  // Chien Search Even/Odd Sum and Shared GF(256) Inversion LUT
  always_comb begin
    emit_lam_even_comb = 8'd0;
    emit_lam_odd_comb  = 8'd0;
    for (int i = 0; i <= 16; i++) begin
      if ((i % 2) == 0) begin
        emit_lam_even_comb = emit_lam_even_comb ^ chien_lam_q[i];
      end else begin
        emit_lam_odd_comb  = emit_lam_odd_comb  ^ chien_lam_q[i];
      end
    end
    emit_lam_comb = emit_lam_even_comb ^ emit_lam_odd_comb;

    emit_omg_comb = 8'd0;
    for (int i = 0; i < 16; i++) begin
      emit_omg_comb = emit_omg_comb ^ chien_omg_q[i];
    end

    inv_lut_addr = (state_q == RS_DEC_SOLVE_BM) ? bm_bval_q : emit_lam_odd_comb;
    inv_lut_data = GF_INV_LUT[inv_lut_addr];
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state_q               <= RS_DEC_RECV;
      eff_i_q               <= 4'd1;
      eff_q_q               <= 8'd0;
      branch_info_len_q     <= 8'd223;
      info_len_q            <= 16'd223;
      byte_cnt_q            <= 16'd0;
      rx_branch_q           <= 3'd0;
      rx_sym_q              <= 8'd0;
      for (int c = 0; c < 8; c++) begin
        for (int k = 0; k < 32; k++) begin
          syn_q[c][k] <= 8'd0;
        end
        recv_z0_q[c] <= 8'h01;
        recv_r0_q[c] <= 8'h01;
      end
      solve_branch_q        <= 3'd0;
      for (int k = 0; k < 32; k++) begin
        cur_syn_q[k] <= 8'd0;
      end
      cur_z0_q              <= 8'h01;
      cur_r0_q              <= 8'h01;
      frame_syn_clean_q     <= 1'b1;
      branch_corr_ok_q      <= 1'b0;
      bm_step_q             <= 5'd0;
      bm_phase_q            <= 1'b0;
      bm_c_q[0]             <= 8'h01;
      bm_zb_q[0]            <= 8'h00;
      bm_syn_win_q[0]       <= 8'h00;
      for (int k = 1; k <= 16; k++) begin
        bm_c_q[k]       <= 8'd0;
        bm_zb_q[k]      <= (k == 1) ? 8'h01 : 8'd0;
        bm_syn_win_q[k] <= 8'd0;
      end
      bm_l_q                <= 6'd0;
      bm_bval_q             <= 8'h01;
      bm_disc_q             <= 8'd0;
      bm_inv_bval_q         <= 8'h01;
      bm_next_syn_q         <= 8'd0;
      z0_pow_q              <= 8'h01;
      omg_val_q             <= 8'd0;
      omg_z0_pow_q          <= 8'h01;
      omg_idx_dly_q         <= 4'd0;
      omg_val_en_q          <= 1'b0;
      for (int k = 0; k <= 16; k++) begin
        chien_lam_q[k] <= 8'd0;
      end
      for (int k = 0; k < 16; k++) begin
        chien_omg_q[k] <= 8'd0;
      end
      chien_r0_q            <= 8'h01;
      corr_sym_q            <= 8'd0;
      corr_addr_q           <= 11'd0;
      s1_valid_q            <= 1'b0;
      s1_addr_q             <= 11'd0;
      s1_is_root_q          <= 1'b0;
      s1_inv_deriv_q        <= 8'd0;
      s1_omg_r0_q           <= 8'd0;
      s2_wr_en_q            <= 1'b0;
      s2_wr_addr_q          <= 11'd0;
      s2_wr_data_q          <= 8'd0;
      corr_cnt_q            <= 16'd0;
      out_idx_q             <= 16'd0;
      emit_s1_valid_q       <= 1'b0;
      emit_s1_last_q        <= 1'b0;
      m_axis_tvalid         <= 1'b0;
      m_axis_tdata          <= 8'd0;
      m_axis_tlast          <= 1'b0;
      rs_cw_done_pulse      <= 1'b0;
      rs_syndrome_clean_out <= 1'b1;
    end else begin
      rs_cw_done_pulse <= 1'b0;

      unique case (state_q)
        RS_DEC_RECV: begin
          if (m_axis_tready) begin
            m_axis_tvalid <= 1'b0;
            m_axis_tlast  <= 1'b0;
          end

          if (s_axis_tvalid) begin
            logic [7:0] std_sym;
            logic [7:0] prev_s;
            logic [7:0] nxt_z0;
            logic [7:0] nxt_r0;
            logic [2:0] act_branch;
            logic [7:0] act_sym;

            if (byte_cnt_q == 16'd0) begin
              eff_i_q    <= san_i_cfg;
              eff_q_q    <= san_q_cfg;
              act_branch = 3'd0;
              act_sym    = 8'd0;
            end else begin
              act_branch = rx_branch_q;
              act_sym    = rx_sym_q;
            end

            std_sym = dual_to_std(s_axis_tdata);
            for (int k = 0; k < 32; k++) begin
              prev_s = (act_sym == 8'd0) ? 8'd0 : syn_q[act_branch][k];
              syn_q[act_branch][k] <= gf_mul(prev_s, RS_ROOTS_32[k]) ^ std_sym;
            end

            nxt_z0 = (act_sym == 8'd0) ? 8'h01 : gf_mul(recv_z0_q[act_branch], 8'h3E);
            nxt_r0 = (act_sym == 8'd0) ? 8'h01 : gf_mul(recv_r0_q[act_branch], 8'h1E);
            recv_z0_q[act_branch] <= nxt_z0;
            recv_r0_q[act_branch] <= nxt_r0;

            if (s_axis_tlast) begin
              info_len_q        <= info_limit_comb;
              branch_info_len_q <= branch_info_len_comb;
              byte_cnt_q        <= 16'd0;
              rx_branch_q       <= 3'd0;
              rx_sym_q          <= 8'd0;
              solve_branch_q    <= 3'd0;
              frame_syn_clean_q <= 1'b1;
              state_q           <= RS_DEC_LOAD_SYN;
            end else begin
              byte_cnt_q <= byte_cnt_q + 16'd1;
              if (({1'b0, act_branch} + 4'd1) >= cur_i_comb) begin
                rx_branch_q <= 3'd0;
                rx_sym_q    <= act_sym + 8'd1;
              end else begin
                rx_branch_q <= act_branch + 3'd1;
                rx_sym_q    <= act_sym;
              end
            end
          end
        end

        RS_DEC_LOAD_SYN: begin
          // Load active branch syndrome bank & check clean fast-path
          for (int k = 0; k < 32; k++) begin
            cur_syn_q[k] <= syn_q[solve_branch_q][k];
          end
          cur_z0_q <= recv_z0_q[solve_branch_q];
          cur_r0_q <= recv_r0_q[solve_branch_q];

          if (branch_syn_zero_comb) begin
            // Branch is error-free: skip BM, Omega, and Chien/Forney
            if (({1'b0, solve_branch_q} + 4'd1) >= eff_i_q) begin
              rs_syndrome_clean_out <= frame_syn_clean_q;
              out_idx_q             <= 16'd0;
              emit_s1_valid_q       <= 1'b0;
              emit_s1_last_q        <= 1'b0;
              state_q               <= RS_DEC_EMIT;
            end else begin
              solve_branch_q <= solve_branch_q + 3'd1;
            end
          end else begin
            frame_syn_clean_q <= 1'b0;
            bm_step_q         <= 5'd0;
            bm_phase_q        <= 1'b0;
            bm_c_q[0]         <= 8'h01;
            bm_zb_q[0]        <= 8'h00;
            bm_syn_win_q[0]   <= syn_q[solve_branch_q][0];
            for (int k = 1; k <= 16; k++) begin
              bm_c_q[k]       <= 8'd0;
              bm_zb_q[k]      <= (k == 1) ? 8'h01 : 8'd0;
              bm_syn_win_q[k] <= 8'd0;
            end
            bm_l_q    <= 6'd0;
            bm_bval_q <= 8'h01;
            state_q   <= RS_DEC_SOLVE_BM;
          end
        end

        RS_DEC_SOLVE_BM: begin
          // 2-Phase Pipelined Berlekamp-Massey Step (32 steps x 2 phases = 64 clocks)
          if (!bm_phase_q) begin
            bm_disc_q     <= dot_prod_comb;
            bm_inv_bval_q <= inv_lut_data;
            bm_next_syn_q <= (bm_step_q < 5'd31) ? cur_syn_q[bm_step_q + 5'd1] : 8'd0;
            bm_phase_q    <= 1'b1;
          end else begin
            logic [7:0] coef;
            coef = gf_mul(bm_disc_q, bm_inv_bval_q);

            if (bm_disc_q != 8'd0) begin
              for (int i = 1; i <= 16; i++) begin
                bm_c_q[i] <= bm_c_q[i] ^ gf_mul(coef, bm_zb_q[i]);
              end
            end

            if ((bm_disc_q != 8'd0) && ((bm_l_q << 1) <= {1'b0, bm_step_q})) begin
              bm_l_q     <= ({1'b0, bm_step_q} + 6'd1) - bm_l_q;
              bm_bval_q  <= bm_disc_q;
              bm_zb_q[0] <= 8'd0;
              for (int i = 1; i <= 16; i++) begin
                bm_zb_q[i] <= bm_c_q[i - 1];
              end
            end else begin
              bm_zb_q[0] <= 8'd0;
              for (int i = 1; i <= 16; i++) begin
                bm_zb_q[i] <= bm_zb_q[i - 1];
              end
            end

            bm_phase_q <= 1'b0;
            if (bm_step_q == 5'd31) begin
              bm_step_q       <= 5'd0;
              bm_syn_win_q[0] <= cur_syn_q[0];
              for (int i = 1; i <= 16; i++) begin
                bm_syn_win_q[i] <= 8'd0;
              end
              z0_pow_q     <= 8'h01;
              omg_val_en_q <= 1'b0;
              chien_r0_q   <= cur_r0_q;
              state_q      <= RS_DEC_SOLVE_OMEGA;
            end else begin
              bm_step_q       <= bm_step_q + 5'd1;
              bm_syn_win_q[0] <= bm_next_syn_q;
              for (int i = 1; i <= 16; i++) begin
                bm_syn_win_q[i] <= bm_syn_win_q[i - 1];
              end
            end
          end
        end

        RS_DEC_SOLVE_OMEGA: begin
          // Iteratively compute Omega(z) = S(z)*Lambda(z) mod z^16 and initialize Chien registers
          if (omg_val_en_q) begin
            chien_omg_q[omg_idx_dly_q] <= gf_mul(omg_val_q, omg_z0_pow_q);
          end

          if (bm_step_q <= 5'd16) begin
            chien_lam_q[bm_step_q] <= gf_mul(bm_c_q[bm_step_q], z0_pow_q);
          end

          if (bm_step_q < 5'd16) begin
            omg_val_q     <= dot_prod_comb;
            omg_z0_pow_q  <= z0_pow_q;
            omg_idx_dly_q <= bm_step_q[3:0];
            omg_val_en_q  <= 1'b1;
          end else begin
            omg_val_en_q <= 1'b0;
          end

          z0_pow_q        <= gf_mul(z0_pow_q, cur_z0_q);
          bm_syn_win_q[0] <= (bm_step_q < 5'd15) ? cur_syn_q[bm_step_q + 5'd1] : 8'd0;
          for (int i = 1; i <= 16; i++) begin
            bm_syn_win_q[i] <= bm_syn_win_q[i - 1];
          end

          if (bm_step_q == 5'd17) begin
            bm_step_q        <= 5'd0;
            branch_corr_ok_q <= (bm_l_q > 6'd0) && (bm_l_q <= 6'd16);
            corr_sym_q       <= 8'd0;
            corr_addr_q      <= {8'd0, solve_branch_q};
            s1_valid_q       <= 1'b0;
            s2_wr_en_q       <= 1'b0;
            state_q          <= RS_DEC_CORR_BRANCH;
          end else begin
            bm_step_q <= bm_step_q + 5'd1;
          end
        end

        RS_DEC_CORR_BRANCH: begin
          // Stage 1 -> Stage 2: compute Forney error magnitude and schedule registered BRAM writeback
          if (s1_valid_q && s1_is_root_q && branch_corr_ok_q) begin
            logic [7:0] err_std;
            err_std      = gf_mul(s1_omg_r0_q, s1_inv_deriv_q);
            s2_wr_en_q   <= 1'b1;
            s2_wr_addr_q <= s1_addr_q;
            s2_wr_data_q <= buf_rd_data_q ^ std_to_dual(err_std);
            corr_cnt_q   <= corr_cnt_q + 16'd1;
          end else begin
            s2_wr_en_q <= 1'b0;
          end

          // Stage 0 -> Stage 1: evaluate Chien root and step polynomials across branch symbols
          if (corr_sym_q < branch_info_len_q) begin
            s1_valid_q     <= 1'b1;
            s1_addr_q      <= corr_addr_q;
            s1_is_root_q   <= (emit_lam_comb == 8'h00) && (emit_lam_odd_comb != 8'h00);
            s1_inv_deriv_q <= inv_lut_data;
            s1_omg_r0_q    <= gf_mul(emit_omg_comb, chien_r0_q);
            corr_sym_q     <= corr_sym_q + 8'd1;
            corr_addr_q    <= corr_addr_q + {7'd0, eff_i_q};

            for (int i = 0; i <= 16; i++) begin
              chien_lam_q[i] <= gf_mul(chien_lam_q[i], RS_STEP_POW[i]);
            end
            for (int i = 0; i < 16; i++) begin
              chien_omg_q[i] <= gf_mul(chien_omg_q[i], RS_STEP_POW[i]);
            end
            chien_r0_q <= gf_mul(chien_r0_q, 8'h15);
          end else begin
            s1_valid_q <= 1'b0;
            if (!s1_valid_q && !s2_wr_en_q) begin
              if (({1'b0, solve_branch_q} + 4'd1) >= eff_i_q) begin
                rs_syndrome_clean_out <= frame_syn_clean_q;
                out_idx_q             <= 16'd0;
                emit_s1_valid_q       <= 1'b0;
                emit_s1_last_q        <= 1'b0;
                state_q               <= RS_DEC_EMIT;
              end else begin
                solve_branch_q <= solve_branch_q + 3'd1;
                state_q        <= RS_DEC_LOAD_SYN;
              end
            end
          end
        end

        RS_DEC_EMIT: begin
          if (emit_advance_comb) begin
            if (emit_s1_valid_q) begin
              m_axis_tvalid <= 1'b1;
              m_axis_tdata  <= buf_rd_data_q;
              m_axis_tlast  <= emit_s1_last_q;
            end else begin
              m_axis_tvalid <= 1'b0;
              m_axis_tlast  <= 1'b0;
            end

            if (out_idx_q < info_len_q) begin
              emit_s1_valid_q <= 1'b1;
              emit_s1_last_q  <= ((out_idx_q + 16'd1) == info_len_q);
              out_idx_q       <= out_idx_q + 16'd1;
            end else begin
              emit_s1_valid_q <= 1'b0;
              emit_s1_last_q  <= 1'b0;
              if (!emit_s1_valid_q) begin
                rs_cw_done_pulse <= 1'b1;
                state_q          <= RS_DEC_RECV;
              end
            end
          end
        end

        default: state_q <= RS_DEC_RECV;
      endcase
    end
  end

endmodule : ccsds_dl_rs255_223_dec
