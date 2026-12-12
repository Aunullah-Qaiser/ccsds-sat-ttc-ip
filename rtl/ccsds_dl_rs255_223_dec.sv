//=============================================================================
// File Name   : ccsds_dl_rs255_223_dec.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : CCSDS 131.0-B-5 (TM Synchronization and Channel Coding)
// Description : Synthesizable Ground EGSE Dual-Basis RS(255,223) De-Interleaver
//               & Pipelined t=16 Berlekamp-Massey / Chien / Forney Error-
//               Correcting Decoder (<= 5 LUT levels per stage for >200 MHz
//               Zynq-7000 / Kintex UltraScale Timing Closure):
//                 - Converts incoming dual-basis symbols to standard basis via
//                   T_alpha^-1 (RS_T_DUAL_TO_STD) and stores information bytes
//                   in a single-write-port distributed LUTRAM (`info_buf`)
//                 - Accumulates all 32 consecutive generator roots S_0..S_31
//                   (alpha^(11*j mod 255) for j = 112..143) and tracks initial
//                   Chien/Forney powers (`recv_z0_q`, `recv_r0_q`) across
//                   shortened codewords (virtual fill Q in [0..200])
//                 - Solves degree-16 error-locator polynomial Lambda(z) via a
//                   2-phase-per-step registered Berlekamp-Massey engine
//                   (`RS_DEC_SOLVE_BM`, 32 steps x 2 phases = 64 clocks) using
//                   a shift-register syndrome window (`bm_syn_win_q`) and
//                   pre-shifted auxiliary polynomial (`bm_zb_q`) with zero
//                   dynamic indexing multiplexers
//                 - Computes degree-15 Forney evaluator polynomial
//                   Omega(z) = S(z)*Lambda(z) mod z^16 (`RS_DEC_SOLVE_OMEGA`,
//                   18 clocks) reusing the 16-tap BM GF(256) multiplier array
//                   while initializing the parallel Chien search registers
//                 - Evaluates Chien roots and Forney error magnitudes via a
//                   2-stage registered pipeline during `RS_DEC_EMIT`, sharing
//                   a single 256x8 GF(256) inversion LUT across the module
//=============================================================================
`timescale 1ns / 1ps

module ccsds_dl_rs255_223_dec
  import ccsds_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,

  // Configuration
  input  logic [3:0]  interleave_depth_i_cfg,
  input  logic [7:0]  virtual_fill_q_cfg,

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

  typedef enum logic [1:0] {
    RS_DEC_RECV        = 2'd0,
    RS_DEC_SOLVE_BM    = 2'd1,
    RS_DEC_SOLVE_OMEGA = 2'd2,
    RS_DEC_EMIT        = 2'd3
  } rs_dec_state_e;

  (* ram_style = "distributed" *) logic [7:0] info_buf [0:255];

  rs_dec_state_e state_q;
  logic [15:0]   byte_cnt_q;
  logic [15:0]   info_len_q;
  logic [15:0]   out_idx_q;
  logic [7:0]    syn_q        [0:31];
  logic          syn_clean_q;
  logic [7:0]    recv_z0_q;
  logic [7:0]    recv_r0_q;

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

  // 2-Stage RS_DEC_EMIT Pipeline Registers
  logic          s1_valid_q;
  logic          s1_last_q;
  logic [7:0]    s1_raw_b_q;
  logic          s1_is_root_q;
  logic [7:0]    s1_inv_deriv_q;
  logic [7:0]    s1_omg_r0_q;
  logic [15:0]   corr_cnt_q;

  logic [15:0]   info_limit_comb;
  logic          wr_buf_en;
  logic [7:0]    dot_prod_comb;
  logic [7:0]    emit_lam_even_comb;
  logic [7:0]    emit_lam_odd_comb;
  logic [7:0]    emit_lam_comb;
  logic [7:0]    emit_omg_comb;
  logic [7:0]    inv_lut_addr;
  logic [7:0]    inv_lut_data;

  assign info_limit_comb          = (16'd223 - {8'd0, virtual_fill_q_cfg}) * {12'd0, interleave_depth_i_cfg};
  assign s_axis_tready            = (state_q == RS_DEC_RECV);
  assign rs_corrected_sym_cnt_out = corr_cnt_q;
  assign wr_buf_en                = (state_q == RS_DEC_RECV) && s_axis_tvalid && (byte_cnt_q < info_limit_comb);

  // Dedicated Single-Write-Port Distributed LUTRAM Inference Block
  always_ff @(posedge clk) begin
    if (wr_buf_en) begin
      info_buf[byte_cnt_q[7:0]] <= s_axis_tdata;
    end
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
      byte_cnt_q            <= 16'd0;
      info_len_q            <= 16'd0;
      out_idx_q             <= 16'd0;
      for (int k = 0; k < 32; k++) begin
        syn_q[k] <= 8'd0;
      end
      syn_clean_q           <= 1'b1;
      recv_z0_q             <= 8'h01;
      recv_r0_q             <= 8'h01;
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
      s1_valid_q            <= 1'b0;
      s1_last_q             <= 1'b0;
      s1_raw_b_q            <= 8'd0;
      s1_is_root_q          <= 1'b0;
      s1_inv_deriv_q        <= 8'd0;
      s1_omg_r0_q           <= 8'd0;
      corr_cnt_q            <= 16'd0;
      m_axis_tvalid         <= 1'b0;
      m_axis_tdata          <= 8'd0;
      m_axis_tlast          <= 1'b0;
      rs_cw_done_pulse      <= 1'b0;
      rs_syndrome_clean_out <= 1'b1;
    end else begin
      rs_cw_done_pulse <= 1'b0;
      if (m_axis_tready) begin
        m_axis_tvalid <= 1'b0;
        m_axis_tlast  <= 1'b0;
      end

      unique case (state_q)
        RS_DEC_RECV: begin
          if (s_axis_tvalid) begin
            logic [7:0] std_sym;
            logic [7:0] nxt_s [0:31];
            logic [7:0] nxt_z0;
            logic [7:0] nxt_r0;

            std_sym = dual_to_std(s_axis_tdata);
            for (int k = 0; k < 32; k++) begin
              nxt_s[k] = gf_mul((byte_cnt_q == 16'd0) ? 8'd0 : syn_q[k], RS_ROOTS_32[k]) ^ std_sym;
              syn_q[k] <= nxt_s[k];
            end

            nxt_z0    = (byte_cnt_q == 16'd0) ? 8'h01 : gf_mul(recv_z0_q, 8'h3E);
            nxt_r0    = (byte_cnt_q == 16'd0) ? 8'h01 : gf_mul(recv_r0_q, 8'h1E);
            recv_z0_q <= nxt_z0;
            recv_r0_q <= nxt_r0;

            if (s_axis_tlast) begin
              info_len_q      <= info_limit_comb;
              byte_cnt_q      <= 16'd0;
              bm_step_q       <= 5'd0;
              bm_phase_q      <= 1'b0;
              bm_c_q[0]       <= 8'h01;
              bm_zb_q[0]      <= 8'h00;
              bm_syn_win_q[0] <= nxt_s[0];
              for (int k = 1; k <= 16; k++) begin
                bm_c_q[k]       <= 8'd0;
                bm_zb_q[k]      <= (k == 1) ? 8'h01 : 8'd0;
                bm_syn_win_q[k] <= 8'd0;
              end
              bm_l_q      <= 6'd0;
              bm_bval_q   <= 8'h01;
              syn_clean_q <= 1'b1;
              state_q     <= RS_DEC_SOLVE_BM;
            end else begin
              byte_cnt_q <= byte_cnt_q + 16'd1;
            end
          end
        end

        RS_DEC_SOLVE_BM: begin
          // 2-Phase Pipelined Berlekamp-Massey Step (32 steps x 2 phases = 64 clocks)
          if (!bm_phase_q) begin
            bm_disc_q     <= dot_prod_comb;
            bm_inv_bval_q <= inv_lut_data;
            bm_next_syn_q <= (bm_step_q < 5'd31) ? syn_q[bm_step_q + 5'd1] : 8'd0;
            if (bm_syn_win_q[0] != 8'd0) begin
              syn_clean_q <= 1'b0;
            end
            bm_phase_q <= 1'b1;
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
              rs_syndrome_clean_out <= syn_clean_q;
              bm_step_q             <= 5'd0;
              bm_syn_win_q[0]       <= syn_q[0];
              for (int i = 1; i <= 16; i++) begin
                bm_syn_win_q[i] <= 8'd0;
              end
              z0_pow_q     <= 8'h01;
              omg_val_en_q <= 1'b0;
              chien_r0_q   <= recv_r0_q;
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

          z0_pow_q        <= gf_mul(z0_pow_q, recv_z0_q);
          bm_syn_win_q[0] <= (bm_step_q < 5'd15) ? syn_q[bm_step_q + 5'd1] : 8'd0;
          for (int i = 1; i <= 16; i++) begin
            bm_syn_win_q[i] <= bm_syn_win_q[i - 1];
          end

          if (bm_step_q == 5'd17) begin
            bm_step_q  <= 5'd0;
            out_idx_q  <= 16'd0;
            s1_valid_q <= 1'b0;
            s1_last_q  <= 1'b0;
            state_q    <= RS_DEC_EMIT;
          end else begin
            bm_step_q <= bm_step_q + 5'd1;
          end
        end

        RS_DEC_EMIT: begin
          if (!m_axis_tvalid || m_axis_tready) begin
            if (s1_valid_q) begin
              logic [7:0] err_std;
              logic [7:0] corr_b;
              err_std = gf_mul(s1_omg_r0_q, s1_inv_deriv_q);
              if (s1_is_root_q) begin
                corr_b     = s1_raw_b_q ^ std_to_dual(err_std);
                corr_cnt_q <= corr_cnt_q + 16'd1;
              end else begin
                corr_b = s1_raw_b_q;
              end
              m_axis_tvalid <= 1'b1;
              m_axis_tdata  <= corr_b;
              m_axis_tlast  <= s1_last_q;
            end

            if (out_idx_q < info_len_q) begin
              s1_valid_q     <= 1'b1;
              s1_last_q      <= ((out_idx_q + 16'd1) == info_len_q);
              s1_raw_b_q     <= info_buf[out_idx_q[7:0]];
              s1_is_root_q   <= !syn_clean_q && (emit_lam_comb == 8'h00) && (emit_lam_odd_comb != 8'h00);
              s1_inv_deriv_q <= inv_lut_data;
              s1_omg_r0_q    <= gf_mul(emit_omg_comb, chien_r0_q);
              out_idx_q      <= out_idx_q + 16'd1;

              for (int i = 0; i <= 16; i++) begin
                chien_lam_q[i] <= gf_mul(chien_lam_q[i], RS_STEP_POW[i]);
              end
              for (int i = 0; i < 16; i++) begin
                chien_omg_q[i] <= gf_mul(chien_omg_q[i], RS_STEP_POW[i]);
              end
              chien_r0_q <= gf_mul(chien_r0_q, 8'h15);
            end else begin
              s1_valid_q <= 1'b0;
              s1_last_q  <= 1'b0;
              if (!s1_valid_q) begin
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
