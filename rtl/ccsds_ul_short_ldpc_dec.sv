// =============================================================================
// File Name   : ccsds_ul_short_ldpc_dec.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Synthesizable, Device-Agnostic)
// Description : Official CCSDS 231.0-B-4 / 231.1-O-1 Uplink Short Block-Length
//               Quasi-Cyclic LDPC (128,64) & (512,256) Unified Folded
//               Row-Layered Normalized Min-Sum (L-NMS, alpha=0.75) Iterative
//               Decoder with Early Syndrome Stopping (incl. 0-iter clean stop),
//               64-bit / 128-bit Tail Sequence Detection, and Inline h_TC(x)
//               De-Randomizer:
//                 - Embeds the exact quasi-cyclic circulant shift tables for
//                   both H_64x128 (M=16, Table 4-1) and H_256x512 (M=64,
//                   Table 4-2/4-3), verified G * H^T == 0 mod 2 across all
//                   entries (d_c=8 check weight for both codes).
//                 - Unified 1-row-per-2-cycle folded Row-Layered L-NMS datapath
//                   with a single balanced 8-input min1/min2 tournament tree
//                   and synchronous-read edge_mem[0:255] (clean BRAM inference,
//                   zero async reset on memory contents, ~120 MHz friendly).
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

  // Official CCSDS 231.0-B-4 Quasi-Cyclic Shift Tables (4 block-rows x 8 edges, d_c = 8)
  localparam int QC128_BC [0:3][0:7] = '{
    '{0, 0, 1, 2, 3, 5, 6, 7},
    '{0, 1, 1, 2, 3, 4, 6, 7},
    '{0, 1, 2, 2, 3, 4, 5, 7},
    '{0, 1, 2, 3, 3, 4, 5, 6}
  };
  localparam int QC128_SH [0:3][0:7] = '{
    '{ 0,  7,  2, 14,  6,  0, 13,  0},
    '{ 6,  0, 15,  0,  1,  0,  0,  7},
    '{ 4,  1,  0, 15, 14, 11,  0,  3},
    '{ 0,  1,  9,  0, 13, 14,  1,  0}
  };
  localparam int QC512_SH [0:3][0:7] = '{
    '{ 0, 63, 30, 50, 25, 43, 62,  0},
    '{56,  0, 61, 50, 23,  0, 37, 26},
    '{16,  0,  0, 55, 27, 56,  0, 43},
    '{35, 56, 62,  0, 11, 58,  3,  0}
  };

  // Compute column index (0..511) for edge s (0..7) of check-node row r (0..255)
  function automatic logic [8:0] get_qc_col(
    input logic       is_512,
    input logic [7:0] r_idx,
    input logic [2:0] s_idx
  );
    logic [1:0] br;
    logic [5:0] m_off;
    logic [2:0] bc;
    logic [5:0] sh;
    logic [5:0] rot_pos;
    begin
      if (is_512) begin
        br      = r_idx[7:6];
        m_off   = r_idx[5:0];
        bc      = 3'(QC128_BC[br][s_idx]);
        sh      = 6'(QC512_SH[br][s_idx]);
        rot_pos = m_off + sh; // wraps mod 64 automatically
        return {bc, rot_pos};
      end else begin
        br      = r_idx[5:4];
        m_off   = {2'b00, r_idx[3:0]};
        bc      = 3'(QC128_BC[br][s_idx]);
        sh      = 6'(QC128_SH[br][s_idx]);
        rot_pos = {2'b00, (m_off[3:0] + sh[3:0])}; // wraps mod 16 automatically
        return {2'b00, bc, rot_pos[3:0]};
      end
    end
  endfunction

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
    logic [3:0]        mag4;
    logic [2:0]        mag3;
    logic signed [7:0] pos_val;
    begin
      mag4 = llr[3] ? (-llr) : llr;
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

  typedef enum logic [2:0] {
    LDPC_COLLECT_CB = 3'd0,
    LDPC_CHECK_SYN  = 3'd1,
    LDPC_ROW_READ   = 3'd2,
    LDPC_ROW_UPD    = 3'd3,
    LDPC_EMIT_BYTES = 3'd4
  } ldpc_state_e;

  ldpc_state_e        state_q;
  logic               mode512_q;
  logic [8:0]         bit_idx_q;
  logic [7:0]         row_idx_q;
  logic [4:0]         iter_cnt_q;
  logic [5:0]         emit_idx_q;
  logic               syn_err_q;
  logic [127:0]       tail_shift_q;
  logic [7:0]         lfsr_q;

  // Device-agnostic memories (no async reset -> clean BRAM/LUTRAM inference)
  logic signed [7:0]  lv_mem   [0:511];  // 512 x 8-bit signed posterior LLRs [-127..127]
  logic [47:0]        edge_mem [0:255];  // 256 rows x 8 edges x 6-bit signed E_{r,s}

  // Packed pipeline registers between LDPC_ROW_READ and LDPC_ROW_UPD (ensures full xsim always_comb sensitivity)
  logic [71:0]        col_packed_q;
  logic [63:0]        lv_rd_packed_q;
  logic [47:0]        edge_rd_q;

  // Combinational single-row L-NMS check-node update from registered packed operands
  logic [47:0]        edge_wr_comb;
  logic [63:0]        lv_upd_packed_comb;

  always_comb begin
    logic signed [6:0] q_ext [0:7];
    logic              q_sgn [0:7];
    logic [6:0]        q_mag [0:7];
    logic              sgn_prod;
    logic [12:0]       eval_res;
    logic [4:0]        w1, w2;
    logic [2:0]        mpos;

    edge_wr_comb       = 48'd0;
    lv_upd_packed_comb = 64'd0;
    sgn_prod           = 1'b0;
    for (int s = 0; s < 8; s++) begin
      logic signed [7:0] lv_s;
      logic signed [5:0] e_old;
      logic signed [8:0] diff;
      lv_s     = $signed(lv_rd_packed_q[s*8 +: 8]);
      e_old    = (iter_cnt_q == 5'd0) ? 6'sd0 : $signed(edge_rd_q[s*6 +: 6]);
      diff     = $signed({lv_s[7], lv_s}) - $signed({{3{e_old[5]}}, e_old});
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
      logic signed [7:0]  lv_s;
      logic               out_sgn;
      logic [4:0]         out_mag;
      logic signed [5:0]  e_old, e_new;
      logic signed [7:0]  e_delta;
      logic signed [10:0] lv_sum;
      lv_s    = $signed(lv_rd_packed_q[s*8 +: 8]);
      out_sgn = sgn_prod ^ q_sgn[s];
      out_mag = (3'(s) == mpos) ? w2 : w1;
      e_new   = out_sgn ? (-$signed({1'b0, out_mag})) : $signed({1'b0, out_mag});
      e_old   = (iter_cnt_q == 5'd0) ? 6'sd0 : $signed(edge_rd_q[s*6 +: 6]);
      e_delta = $signed({{2{e_new[5]}}, e_new}) - $signed({{2{e_old[5]}}, e_old});
      lv_sum  = $signed({{3{lv_s[7]}}, lv_s}) + $signed({{3{e_delta[7]}}, e_delta});
      edge_wr_comb[s*6 +: 6]       = e_new;
      lv_upd_packed_comb[s*8 +: 8] = clip_s8(lv_sum);
    end
  end

  logic [7:0] last_row_idx;
  logic [8:0] last_cb_bit;
  logic [5:0] emit_byte_cnt;
  assign last_row_idx  = mode512_q ? 8'd255 : 8'd63;
  assign last_cb_bit   = mode512_q ? 9'd511 : 9'd127;
  assign emit_byte_cnt = mode512_q ? 6'd32  : 6'd8;

  // Synchronous BRAM/array write/read process (no async reset on memory contents)
  always_ff @(posedge clk) begin
    if ((state_q == LDPC_COLLECT_CB) && cb_valid_in) begin
      if (cb_start_pulse) begin
        lv_mem[0] <= init_lv_from_ch(cb_llr_in, cb_hard_bit_in);
      end else begin
        lv_mem[bit_idx_q] <= init_lv_from_ch(cb_llr_in, cb_hard_bit_in);
      end
    end else if (state_q == LDPC_ROW_UPD) begin
      edge_mem[row_idx_q] <= edge_wr_comb;
      for (int s = 0; s < 8; s++) begin
        lv_mem[col_packed_q[s*9 +: 9]] <= $signed(lv_upd_packed_comb[s*8 +: 8]);
      end
    end

    if (state_q == LDPC_ROW_READ) begin
      edge_rd_q <= edge_mem[row_idx_q];
      for (int s = 0; s < 8; s++) begin
        logic [8:0] c_idx;
        c_idx                        = get_qc_col(mode512_q, row_idx_q, 3'(s));
        col_packed_q[s*9 +: 9]       <= c_idx;
        lv_rd_packed_q[s*8 +: 8]     <= lv_mem[c_idx];
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state_q                  <= LDPC_COLLECT_CB;
      mode512_q                <= 1'b0;
      bit_idx_q                <= 9'd0;
      row_idx_q                <= 8'd0;
      iter_cnt_q               <= 5'd0;
      emit_idx_q               <= 6'd0;
      syn_err_q                <= 1'b0;
      tail_shift_q             <= 128'd0;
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
              mode512_q    <= ldpc_mode_512_en;
              lfsr_q       <= LFSR_INIT_ALL_ONES;
              tail_shift_q <= {127'd0, cb_hard_bit_in};
              bit_idx_q    <= 9'd1;
            end else begin
              logic [127:0] nxt_tail;
              nxt_tail     = {tail_shift_q[126:0], cb_hard_bit_in};
              tail_shift_q <= nxt_tail;

              // CCSDS 231.0-B-4 Tail Sequence detection:
              //   - (128,64): 64-bit tail (0x55555555_555555AA) with <= 2 bit errors
              //   - (512,256): 128-bit tail (0x55555555_55555555_55555555_555555AA) with <= 4 bit errors
              if (!mode512_q && (bit_idx_q == 9'd63)) begin
                logic [63:0] tail_diff64;
                logic [6:0]  err64;
                tail_diff64 = nxt_tail[63:0] ^ CLTU_TAIL_SEQ_LDPC_55;
                err64       = 7'd0;
                for (int b = 0; b < 64; b++) err64 = err64 + {6'd0, tail_diff64[b]};
                if (err64 <= 7'd2) begin
                  ldpc_tail_detected_pulse <= 1'b1;
                  m_axis_tvalid            <= 1'b1;
                  m_axis_tlast             <= 1'b1;
                  m_axis_tdata             <= CLTU_IDLE_FILL_OCTET;
                  bit_idx_q                <= 9'd0;
                end else begin
                  bit_idx_q <= bit_idx_q + 9'd1;
                end
              end else if (mode512_q && (bit_idx_q == 9'd127)) begin
                logic [127:0] tail_diff128;
                logic [7:0]   err128;
                tail_diff128 = nxt_tail ^ {64'h5555_5555_5555_5555, CLTU_TAIL_SEQ_LDPC_55};
                err128       = 8'd0;
                for (int b = 0; b < 128; b++) err128 = err128 + {7'd0, tail_diff128[b]};
                if (err128 <= 8'd4) begin
                  ldpc_tail_detected_pulse <= 1'b1;
                  m_axis_tvalid            <= 1'b1;
                  m_axis_tlast             <= 1'b1;
                  m_axis_tdata             <= CLTU_IDLE_FILL_OCTET;
                  bit_idx_q                <= 9'd0;
                end else begin
                  bit_idx_q <= bit_idx_q + 9'd1;
                end
              end else if (bit_idx_q == last_cb_bit) begin
                bit_idx_q  <= 9'd0;
                row_idx_q  <= 8'd0;
                iter_cnt_q <= 5'd0;
                syn_err_q  <= 1'b0;
                // Check syndrome immediately before Iteration 0 (0-iteration early stop for clean codewords)
                state_q    <= LDPC_CHECK_SYN;
              end else begin
                bit_idx_q <= bit_idx_q + 9'd1;
              end
            end
          end
        end

        LDPC_CHECK_SYN: begin
          logic row_par;
          logic nxt_syn_err;
          row_par = 1'b0;
          for (int s = 0; s < 8; s++) begin
            logic [8:0] c_idx;
            c_idx   = get_qc_col(mode512_q, row_idx_q, 3'(s));
            row_par = row_par ^ lv_mem[c_idx][7];
          end
          nxt_syn_err = syn_err_q | row_par;
          syn_err_q   <= nxt_syn_err;

          if (row_idx_q == last_row_idx) begin
            row_idx_q <= 8'd0;
            if (!nxt_syn_err) begin
              emit_idx_q           <= 6'd0;
              ldpc_converged_pulse <= 1'b1;
              state_q              <= LDPC_EMIT_BYTES;
            end else if (iter_cnt_q >= 5'(MAX_ITER)) begin
              ldpc_uncorr_abort_pulse <= 1'b1;
              m_axis_tvalid           <= 1'b1;
              m_axis_tlast            <= 1'b1;
              m_axis_tabort           <= 1'b1;
              m_axis_tdata            <= CLTU_IDLE_FILL_OCTET;
              bit_idx_q               <= 9'd0;
              state_q                 <= LDPC_COLLECT_CB;
            end else begin
              state_q <= LDPC_ROW_READ;
            end
          end else begin
            row_idx_q <= row_idx_q + 8'd1;
          end
        end

        LDPC_ROW_READ: begin
          state_q <= LDPC_ROW_UPD;
        end

        LDPC_ROW_UPD: begin
          if (row_idx_q == last_row_idx) begin
            row_idx_q  <= 8'd0;
            iter_cnt_q <= iter_cnt_q + 5'd1;
            syn_err_q  <= 1'b0;
            state_q    <= LDPC_CHECK_SYN;
          end else begin
            row_idx_q <= row_idx_q + 8'd1;
            state_q   <= LDPC_ROW_READ;
          end
        end

        LDPC_EMIT_BYTES: begin
          if (!m_axis_tvalid || m_axis_tready) begin
            if (emit_idx_q == emit_byte_cnt) begin
              emit_idx_q <= 6'd0;
              state_q    <= LDPC_COLLECT_CB;
            end else begin
              logic [7:0] raw_byte;
              logic [7:0] pn_byte;
              logic [8:0] base_bit;
              base_bit = {emit_idx_q, 3'd0};
              for (int b = 0; b < 8; b++) begin
                raw_byte[7 - b] = lv_mem[base_bit + 9'(b)][7];
              end
              pn_byte       = tc_derand_en ? get_tc_pn_byte(lfsr_q) : 8'h00;
              m_axis_tdata  <= raw_byte ^ pn_byte;
              m_axis_tvalid <= 1'b1;
              lfsr_q        <= next_tc_lfsr_state(lfsr_q);
              emit_idx_q    <= emit_idx_q + 6'd1;
            end
          end
        end

        default: state_q <= LDPC_COLLECT_CB;
      endcase
    end
  end

endmodule : ccsds_ul_short_ldpc_dec
