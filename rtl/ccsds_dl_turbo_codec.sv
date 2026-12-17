// =============================================================================
// File Name   : ccsds_dl_turbo_codec.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Synthesizable, Device-Agnostic)
// Description : Official CCSDS 131.0-B-5 Section 6 Parallel Concatenated
//               16-State Turbo Encoder & Max-Log-MAP Iterative BCJR Decoder.
//               - Supports all 4 nominal code rates via rate_cfg[1:0]:
//                   2'd0: Rate 1/2 (punctured out1a/out1b, n = 2*(k+4))
//                   2'd1: Rate 1/3 (n = 3*(k+4))
//                   2'd2: Rate 1/4 (n = 4*(k+4))
//                   2'd3: Rate 1/6 (n = 6*(k+4))
//               - Supports all 4 CCSDS Table 6-1 block sizes via K_BITS
//                 parameter (default 1784 = 223 octets; also 3568, 7136, 8920).
//               - Exact CCSDS 131.0-B-5 Section 6.3g zero-multiplier hardware
//                 interleaver pi(s) with p1..p4 = {31,37,43,47} & k1=8.
//               - Exact 16-state RSC component encoders (G0=10011, G1=11011,
//                 G2=10101, G3=11111) with independent 4-step trellis
//                 termination for both component encoders.
//               - 100% device-agnostic pure SV, BRAM-inferred memories, packed
//                 state vectors feeding always_comb for Vivado xsim safety.
// =============================================================================
`timescale 1ns / 1ps

// -----------------------------------------------------------------------------
// 1. Official CCSDS 131.0-B-5 Section 6 Turbo Encoder
// -----------------------------------------------------------------------------
module ccsds_dl_turbo_enc #(
  parameter int unsigned K_BITS = 1784  // 1784, 3568, 7136, or 8920 (8 * k2)
) (
  input  logic       clk,
  input  logic       rst_n,

  input  logic [1:0] rate_cfg,          // 0=1/2, 1=1/3, 2=1/4, 3=1/6

  // Input Transfer Frame Stream (K_BITS/8 octets, MSB-first per octet)
  input  logic [7:0] s_axis_tdata,
  input  logic       s_axis_tvalid,
  output logic       s_axis_tready,
  input  logic       s_axis_tlast,

  // Coded Symbol Stream ((K_BITS+4)/r binary symbols, 1 bit per beat)
  output logic       m_sym_bit,
  output logic       m_sym_valid,
  input  logic       m_sym_ready,
  output logic       m_sym_last
);

  localparam int unsigned K2       = K_BITS / 8;
  localparam int unsigned K_BYTES  = K_BITS / 8;
  localparam int unsigned TOT_STEP = K_BITS + 4;

  // 16-state CCSDS 131.0-B-5 RSC step: G0=10011, G1=11011, G2=10101, G3=11111
  // sr = {d1, d2, d3, d4} where d1 is MSB (bit 3) and d4 is LSB (bit 0)
  function automatic logic [7:0] rsc_step(
    input logic [3:0] sr,
    input logic       u_in,
    input logic       term
  );
    logic       d1, d2, d3, d4, fb, u_eff, ak;
    logic       o0, o1, o2, o3;
    logic [3:0] nxt_sr;
    d1     = sr[3];
    d2     = sr[2];
    d3     = sr[1];
    d4     = sr[0];
    fb     = d3 ^ d4;
    u_eff  = term ? fb : u_in;
    ak     = u_eff ^ fb;
    o0     = u_eff;
    o1     = ak ^ d1 ^ d3 ^ d4;
    o2     = ak ^ d2 ^ d4;
    o3     = ak ^ d1 ^ d2 ^ d3 ^ d4;
    nxt_sr = {ak, d1, d2, d3};
    return {o3, o2, o1, o0, nxt_sr};
  endfunction

  function automatic logic [1:0] get_t_lut(input logic [1:0] i_val);
    unique case (i_val)
      2'd0: return 2'd1;
      2'd1: return 2'd0;
      2'd2: return 2'd3;
      default: return 2'd2;
    endcase
  endfunction

  function automatic logic [6:0] get_prime(input logic [1:0] t_val);
    unique case (t_val)
      2'd0: return 7'd31;
      2'd1: return 7'd37;
      2'd2: return 7'd43;
      default: return 7'd47;
    endcase
  endfunction

  // Dedicated True Dual-Port BRAM for information block buffer (no async reset)
  (* ram_style = "block" *) logic u_mem [0:K_BITS-1];

  typedef enum logic [2:0] {
    ENC_LOAD      = 3'd0,
    ENC_LOAD_BITS = 3'd1,
    ENC_RD_MEM    = 3'd2,
    ENC_STEP      = 3'd3,
    ENC_EMIT      = 3'd4
  } enc_st_e;

  enc_st_e     st_q;
  logic [1:0]  rate_lat_q;
  logic [13:0] bit_wr_q;
  logic [10:0] byte_wr_q;
  logic [2:0]  sub_bit_q;
  logic [7:0]  in_byte_q;
  logic        in_last_q;

  // Step & zero-multiplier CCSDS interleaver registers
  logic [13:0] step_q;      // 0 .. K_BITS+3
  logic [1:0]  ilv_i_q;     // 0 .. 3
  logic [10:0] ilv_j_q;     // 0 .. K2-1
  logic        ilv_m_q;     // 0 .. 1
  logic [10:0] pj_mod_q;    // (p_q * j) mod K2
  logic        ua_rd_q;
  logic        ub_rd_q;

  logic [3:0]  sr_a_q;
  logic [3:0]  sr_b_q;
  logic [5:0]  sym_buf_q;
  logic [2:0]  sym_cnt_q;
  logic [2:0]  sym_idx_q;

  logic [13:0] pi_addr_c;

  always_comb begin
    logic [1:0]  t_val;
    logic [11:0] c_raw;
    logic [10:0] c_val;
    t_val = get_t_lut(ilv_i_q);
    c_raw = {1'b0, pj_mod_q} + (ilv_m_q ? 12'd21 : 12'd0);
    c_val = (c_raw >= 12'(K2)) ? 11'(c_raw - 12'(K2)) : c_raw[10:0];
    pi_addr_c = 14'({c_val, t_val, ~ilv_m_q});
  end

  assign s_axis_tready = (st_q == ENC_LOAD);

  // Canonical Vivado True Dual-Port BRAM for u_mem (Port A: write/read step_q, Port B: read pi_addr_c)
  logic        u_we_c;
  logic [13:0] u_a_addr_c;
  assign u_we_c     = (st_q == ENC_LOAD_BITS);
  assign u_a_addr_c = (st_q == ENC_LOAD_BITS) ? bit_wr_q : step_q;

  always_ff @(posedge clk) begin
    if (u_we_c) begin
      u_mem[u_a_addr_c] <= in_byte_q[7 - sub_bit_q];
    end else begin
      ua_rd_q <= u_mem[u_a_addr_c];
    end
  end

  always_ff @(posedge clk) begin
    ub_rd_q <= u_mem[pi_addr_c];
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st_q        <= ENC_LOAD;
      rate_lat_q  <= 2'd0;
      bit_wr_q    <= 14'd0;
      byte_wr_q   <= 11'd0;
      sub_bit_q   <= 3'd0;
      in_byte_q   <= 8'h00;
      in_last_q   <= 1'b0;
      step_q      <= 14'd0;
      ilv_i_q     <= 2'd0;
      ilv_j_q     <= 11'd0;
      ilv_m_q     <= 1'b0;
      pj_mod_q    <= 11'd0;
      sr_a_q      <= 4'd0;
      sr_b_q      <= 4'd0;
      sym_buf_q   <= 6'd0;
      sym_cnt_q   <= 3'd0;
      sym_idx_q   <= 3'd0;
      m_sym_bit   <= 1'b0;
      m_sym_valid <= 1'b0;
      m_sym_last  <= 1'b0;
    end else begin
      if (m_sym_valid && m_sym_ready) begin
        m_sym_valid <= 1'b0;
        m_sym_last  <= 1'b0;
      end

      unique case (st_q)
        ENC_LOAD: begin
          if (s_axis_tvalid) begin
            if (byte_wr_q == 11'd0) begin
              rate_lat_q <= rate_cfg;
            end
            in_byte_q <= s_axis_tdata;
            in_last_q <= s_axis_tlast;
            sub_bit_q <= 3'd0;
            st_q      <= ENC_LOAD_BITS;
          end
        end

        ENC_LOAD_BITS: begin
          // u_mem write handled by dedicated BRAM block
          bit_wr_q        <= bit_wr_q + 14'd1;
          if (sub_bit_q == 3'd7) begin
            if (byte_wr_q == 11'(K_BYTES - 1)) begin
              byte_wr_q <= 11'd0;
              bit_wr_q  <= 14'd0;
              step_q    <= 14'd0;
              ilv_i_q   <= 2'd0;
              ilv_j_q   <= 11'd0;
              ilv_m_q   <= 1'b0;
              pj_mod_q  <= 11'd0;
              sr_a_q    <= 4'd0;
              sr_b_q    <= 4'd0;
              in_last_q <= 1'b0;
              st_q      <= ENC_RD_MEM;
            end else if (in_last_q) begin
              // Early TLAST: zero-pad remaining systematic bytes into u_mem
              byte_wr_q <= byte_wr_q + 11'd1;
              in_byte_q <= 8'h00;
              sub_bit_q <= 3'd0;
            end else begin
              byte_wr_q <= byte_wr_q + 11'd1;
              st_q      <= ENC_LOAD;
            end
          end else begin
            sub_bit_q <= sub_bit_q + 3'd1;
          end
        end

        ENC_RD_MEM: begin
          // u_mem dual-port read handled by dedicated BRAM blocks (is_term ignores ua/ub)
          st_q <= ENC_STEP;
        end

        ENC_STEP: begin
          logic       is_term;
          logic [7:0] res_a, res_b;
          logic [5:0] sbuf;
          logic [2:0] scnt;

          is_term = (step_q >= 14'(K_BITS));
          res_a   = rsc_step(sr_a_q, ua_rd_q, is_term);
          res_b   = rsc_step(sr_b_q, ub_rd_q, is_term);
          sr_a_q  <= res_a[3:0];
          sr_b_q  <= res_b[3:0];

          // Multiplex & puncture per CCSDS 131.0-B-5 Figure 6-3
          sbuf = 6'd0;
          unique case (rate_lat_q)
            2'd0: begin // Rate 1/2: (out0a, out1a) on even, (out0a, out1b) on odd
              sbuf[0] = res_a[4];
              sbuf[1] = step_q[0] ? res_b[5] : res_a[5];
              scnt    = 3'd2;
            end
            2'd1: begin // Rate 1/3: (out0a, out1a, out1b)
              sbuf[0] = res_a[4];
              sbuf[1] = res_a[5];
              sbuf[2] = res_b[5];
              scnt    = 3'd3;
            end
            2'd2: begin // Rate 1/4: (out0a, out2a, out3a, out1b)
              sbuf[0] = res_a[4];
              sbuf[1] = res_a[6];
              sbuf[2] = res_a[7];
              sbuf[3] = res_b[5];
              scnt    = 3'd4;
            end
            default: begin // Rate 1/6: (out0a, out1a, out2a, out3a, out1b, out3b)
              sbuf[0] = res_a[4];
              sbuf[1] = res_a[5];
              sbuf[2] = res_a[6];
              sbuf[3] = res_a[7];
              sbuf[4] = res_b[5];
              sbuf[5] = res_b[7];
              scnt    = 3'd6;
            end
          endcase

          sym_buf_q <= sbuf;
          sym_cnt_q <= scnt;
          sym_idx_q <= 3'd0;

          // Advance zero-multiplier interleaver counters for next step
          if (!is_term) begin
            if (!ilv_m_q) begin
              ilv_m_q <= 1'b1;
            end else begin
              ilv_m_q <= 1'b0;
              if (ilv_j_q == 11'(K2 - 1)) begin
                ilv_j_q  <= 11'd0;
                ilv_i_q  <= ilv_i_q + 2'd1;
                pj_mod_q <= 11'd0;
              end else begin
                logic [6:0]  pq_cur;
                logic [11:0] pj_nxt;
                pq_cur   = get_prime(get_t_lut(ilv_i_q));
                pj_nxt   = {1'b0, pj_mod_q} + {5'd0, pq_cur};
                pj_mod_q <= (pj_nxt >= 12'(K2)) ? 11'(pj_nxt - 12'(K2)) : pj_nxt[10:0];
                ilv_j_q  <= ilv_j_q + 11'd1;
              end
            end
          end

          st_q <= ENC_EMIT;
        end

        ENC_EMIT: begin
          if (!m_sym_valid || m_sym_ready) begin
            m_sym_bit   <= sym_buf_q[sym_idx_q];
            m_sym_valid <= 1'b1;
            if (sym_idx_q + 3'd1 == sym_cnt_q) begin
              if (step_q == 14'(TOT_STEP - 1)) begin
                m_sym_last <= 1'b1;
                step_q     <= 14'd0;
                st_q       <= ENC_LOAD;
              end else begin
                m_sym_last <= 1'b0;
                step_q     <= step_q + 14'd1;
                st_q       <= ENC_RD_MEM;
              end
            end else begin
              m_sym_last <= 1'b0;
              sym_idx_q  <= sym_idx_q + 3'd1;
            end
          end
        end

        default: st_q <= ENC_LOAD;
      endcase
    end
  end

endmodule : ccsds_dl_turbo_enc


// -----------------------------------------------------------------------------
// 2. Official CCSDS 131.0-B-5 Section 6 16-State Max-Log-MAP Turbo Decoder
// -----------------------------------------------------------------------------
module ccsds_dl_turbo_dec #(
  parameter int unsigned K_BITS           = 1784,
  parameter int unsigned DEFAULT_MAX_ITER = 6
) (
  input  logic              clk,
  input  logic              rst_n,

  input  logic [1:0]        rate_cfg,      // 0=1/2, 1=1/3, 2=1/4, 3=1/6
  input  logic [3:0]        max_iter_cfg,  // 0 -> DEFAULT_MAX_ITER

  // Soft-Decision Channel Symbol Stream: 4-bit signed LLR [-7..+7] (+ = bit 0, - = bit 1)
  input  logic signed [3:0] s_llr_tdata,
  input  logic              s_llr_tvalid,
  output logic              s_llr_tready,
  input  logic              s_llr_tlast,

  // Decoded Information Frame Output (K_BITS/8 octets, MSB-first per octet)
  output logic [7:0]        m_axis_tdata,
  output logic              m_axis_tvalid,
  input  logic              m_axis_tready,
  output logic              m_axis_tlast,

  output logic              dec_done_pulse
);

  localparam int unsigned K2       = K_BITS / 8;
  localparam int unsigned K_BYTES  = K_BITS / 8;
  localparam int unsigned TOT_STEP = K_BITS + 4;
  localparam logic signed [11:0] NEG_INF = -12'sd512;

  function automatic logic [1:0] get_t_lut(input logic [1:0] i_val);
    unique case (i_val)
      2'd0: return 2'd1;
      2'd1: return 2'd0;
      2'd2: return 2'd3;
      default: return 2'd2;
    endcase
  endfunction

  function automatic logic [6:0] get_prime(input logic [1:0] t_val);
    unique case (t_val)
      2'd0: return 7'd31;
      2'd1: return 7'd37;
      2'd2: return 7'd43;
      default: return 7'd47;
    endcase
  endfunction

  // 16-state CCSDS RSC trellis helper (G0=10011, G1=11011, G2=10101, G3=11111)
  function automatic logic [6:0] rsc_branch(input logic [3:0] sr, input logic u_in);
    logic d1, d2, d3, d4, fb, ak, o1, o2, o3;
    logic [3:0] nxt_sr;
    d1 = sr[3]; d2 = sr[2]; d3 = sr[1]; d4 = sr[0];
    fb = d3 ^ d4;
    ak = u_in ^ fb;
    o1 = ak ^ d1 ^ d3 ^ d4;
    o2 = ak ^ d2 ^ d4;
    o3 = ak ^ d1 ^ d2 ^ d3 ^ d4;
    nxt_sr = {ak, d1, d2, d3};
    return {o3, o2, o1, nxt_sr};
  endfunction

  function automatic logic signed [11:0] clamp12(input logic signed [13:0] x);
    if (x < -14'sd512)      return -12'sd512;
    else if (x > 14'sd1023) return 12'sd1023;
    else                    return x[11:0];
  endfunction

  function automatic logic signed [6:0] clamp_ext7(input logic signed [13:0] x);
    if (x > 14'sd63)       return 7'sd63;
    else if (x < -14'sd63) return -7'sd63;
    else                   return x[6:0];
  endfunction

  function automatic logic signed [13:0] max2_s14(
    input logic signed [13:0] a,
    input logic signed [13:0] b
  );
    return (a > b) ? a : b;
  endfunction

  // Balanced 4-level binary max tree over 16 x 14-bit signed values (100 MHz timing closure)
  function automatic logic signed [13:0] max16_s14(input logic [223:0] vec);
    logic signed [13:0] l1 [0:7];
    logic signed [13:0] l2 [0:3];
    logic signed [13:0] l3 [0:1];
    for (int i = 0; i < 8; i++) begin
      l1[i] = max2_s14($signed(vec[(2*i)*14 +: 14]), $signed(vec[(2*i+1)*14 +: 14]));
    end
    for (int i = 0; i < 4; i++) begin
      l2[i] = max2_s14(l1[2*i], l1[2*i+1]);
    end
    l3[0] = max2_s14(l2[0], l2[1]);
    l3[1] = max2_s14(l2[2], l2[3]);
    return max2_s14(l3[0], l3[1]);
  endfunction

  // Dedicated Single-Port BRAM-inferred storage (no async reset on RAM or read regs)
  (* ram_style = "block" *) logic signed [5:0] sys_mem   [0:TOT_STEP-1]; // 6-bit scaled channel systematic LLR
  (* ram_style = "block" *) logic [29:0]       par_mem   [0:TOT_STEP-1]; // {p3b[5:0], p1b[5:0], p3a[5:0], p2a[5:0], p1a[5:0]}
  (* ram_style = "block" *) logic signed [6:0] ext_mem   [0:K_BITS-1];   // 7-bit signed extrinsic LLR [-63..+63]
  (* ram_style = "block" *) logic [191:0]      alpha_mem [0:TOT_STEP-1]; // 16 x 12-bit signed forward state metrics
  (* ram_style = "block" *) logic              dec_mem   [0:K_BITS-1];   // Final hard-decoded info bits

  typedef enum logic [3:0] {
    TD_LOAD      = 4'd0,
    TD_CLR_EXT   = 4'd1,
    TD_FWD_RD    = 4'd2,
    TD_FWD_ACS   = 4'd3,
    TD_FWD_REF   = 4'd4,
    TD_FWD_NORM  = 4'd5,
    TD_BWD_RD    = 4'd6,
    TD_BWD_ACS   = 4'd7,
    TD_BWD_MAX   = 4'd8,
    TD_BWD_WB    = 4'd9,
    TD_OUT_RD    = 4'd10,
    TD_OUT_SEND  = 4'd11
  } td_st_e;

  td_st_e      st_q;
  logic [1:0]  rate_lat_q;
  logic [3:0]  iter_q;
  logic [3:0]  max_iter_eff;
  logic        siso_b_q;      // 0 = SISO-A, 1 = SISO-B

  // Load demux counters
  logic [13:0] step_q;
  logic [2:0]  sub_sym_q;
  logic signed [5:0] ld_sys_q, ld_p1a_q, ld_p2a_q, ld_p3a_q, ld_p1b_q, ld_p3b_q;

  // Forward/backward zero-multiplier interleaver state
  logic [1:0]  ilv_i_q;
  logic [10:0] ilv_j_q;
  logic        ilv_m_q;
  logic [10:0] pj_mod_q;
  logic [13:0] pi_addr_c;
  logic [13:0] pi_addr_lat_q;

  // Packed state metric registers (100% Vivado xsim always_comb safe!)
  logic [191:0] alpha_vec_q;
  logic [191:0] beta_vec_q;
  logic [191:0] alpha_rd_q;

  // Registered BRAM outputs (driven solely by dedicated synchronous BRAM blocks)
  logic signed [5:0] sys_rd_q;
  logic [29:0]       par_rd_q;
  logic signed [6:0] ext_rd_q;
  logic              cur_term_q;
  logic              cur_enc_b_q;

  // Combinational TD_LOAD demux & BRAM control signals
  logic [2:0]        ld_sym_per_step_c;
  logic signed [5:0] ld_n_sys_c, ld_n_p1a_c, ld_n_p2a_c, ld_n_p3a_c, ld_n_p1b_c, ld_n_p3b_c;
  logic              ld_commit_c;

  logic              sys_we_c, sys_re_c;
  logic [13:0]       sys_addr_c;
  logic              par_we_c, par_re_c;
  logic [29:0]       par_wdata_c;
  logic              ext_we_c, ext_re_c;
  logic [13:0]       ext_addr_c;
  logic signed [6:0] ext_wdata_c;
  logic              alpha_we_c, alpha_re_c;
  logic              dec_we_c, dec_re_c;
  logic [13:0]       dec_addr_c;

  // Pipelined BCJR ACS -> Norm/Max -> Extrinsic WB registers & combinational wires
  logic [223:0]       ab_nxt_vec_q;
  logic [223:0]       tot0_vec_q;
  logic [223:0]       tot1_vec_q;
  logic signed [13:0] ab_ref_q;
  logic signed [13:0] max0_q, max1_q;
  logic signed [13:0] ls_la_q;

  logic [223:0]       c_a_nxt_vec;
  logic [223:0]       c_b_nxt_vec;
  logic [223:0]       c_tot0_vec;
  logic [223:0]       c_tot1_vec;
  logic signed [13:0] c_ls_la;
  logic signed [13:0] c_ab_ref;
  logic [191:0]       c_nxt_alpha_vec;
  logic [191:0]       c_nxt_beta_vec;
  logic signed [13:0] c_max0;
  logic signed [13:0] c_max1;
  logic signed [6:0]  c_ext_out;
  logic               c_hard_bit;

  // Output byte packer
  logic [13:0] out_bit_idx_q;
  logic [2:0]  out_sub_q;
  logic [10:0] out_byte_cnt_q;
  logic [7:0]  out_byte_q;
  logic        out_rd_bit_q;
  logic        out_rd_vld_q;

  assign max_iter_eff = (max_iter_cfg == 4'd0) ? 4'(DEFAULT_MAX_ITER) : max_iter_cfg;
  assign s_llr_tready = (st_q == TD_LOAD);

  // Interleaver address pi(step_q)
  always_comb begin
    logic [1:0]  t_val;
    logic [11:0] c_raw;
    logic [10:0] c_val;
    t_val     = get_t_lut(ilv_i_q);
    c_raw     = {1'b0, pj_mod_q} + (ilv_m_q ? 12'd21 : 12'd0);
    c_val     = (c_raw >= 12'(K2)) ? 11'(c_raw - 12'(K2)) : c_raw[10:0];
    pi_addr_c = 14'({c_val, t_val, ~ilv_m_q});
  end

  // Stage 1 Combinational: 16-state Forward & Backward Branch-Metric ACS (registered into ab_nxt_vec_q / tot0_vec_q / tot1_vec_q)
  always_comb begin
    logic signed [13:0] a_nxt [0:15];
    logic signed [13:0] ls_eff, la_eff, ls_la, p1_e, p2_e, p3_e;

    ls_eff = (cur_enc_b_q && cur_term_q) ? 14'sd0 : $signed({{8{sys_rd_q[5]}}, sys_rd_q});
    la_eff = cur_term_q ? 14'sd0 : $signed({{7{ext_rd_q[6]}}, ext_rd_q});
    ls_la  = ls_eff + la_eff;
    c_ls_la = ls_la;

    p1_e   = cur_enc_b_q ? $signed({{8{par_rd_q[23]}}, par_rd_q[23:18]})
                         : $signed({{8{par_rd_q[5]}},  par_rd_q[5:0]});
    p2_e   = cur_enc_b_q ? 14'sd0
                         : $signed({{8{par_rd_q[11]}}, par_rd_q[11:6]});
    p3_e   = cur_enc_b_q ? $signed({{8{par_rd_q[29]}}, par_rd_q[29:24]})
                         : $signed({{8{par_rd_q[17]}}, par_rd_q[17:12]});

    for (int s = 0; s < 16; s++) begin
      a_nxt[s] = -14'sd512;
      c_b_nxt_vec[s*14 +: 14] = -14'sd512;
      c_tot0_vec[s*14 +: 14]  = -14'sd4096;
      c_tot1_vec[s*14 +: 14]  = -14'sd4096;
    end

    // Forward ACS: alpha_{t+1}(ns) = max_{s,u} [alpha_t(s) + gamma(s,u)]
    for (int s = 0; s < 16; s++) begin
      logic signed [11:0] a_s;
      logic               term_u;
      a_s    = $signed(alpha_vec_q[s*12 +: 12]);
      term_u = s[1] ^ s[0];
      if (a_s > -12'sd500) begin
        for (int u = 0; u < 2; u++) begin
          if (!cur_term_q || (u[0] == term_u)) begin
            logic [6:0]         br;
            logic [3:0]         ns;
            logic signed [13:0] g, cand;
            br   = rsc_branch(4'(s), u[0]);
            ns   = br[3:0];
            g    = (u[0] ? 14'sd0 : ls_la)
                 + (br[4] ? 14'sd0 : p1_e)
                 + (br[5] ? 14'sd0 : p2_e)
                 + (br[6] ? 14'sd0 : p3_e);
            cand = $signed({{2{a_s[11]}}, a_s}) + g;
            if (cand > a_nxt[ns]) begin
              a_nxt[ns] = cand;
            end
          end
        end
      end
    end
    for (int s = 0; s < 16; s++) begin
      c_a_nxt_vec[s*14 +: 14] = a_nxt[s];
    end

    // Backward ACS: beta_t(s) and per-state path metrics tot0(s), tot1(s)
    for (int s = 0; s < 16; s++) begin
      logic signed [11:0] a_rd_s;
      logic signed [13:0] best_b;
      logic               term_u;
      a_rd_s = $signed(alpha_rd_q[s*12 +: 12]);
      best_b = -14'sd512;
      term_u = s[1] ^ s[0];
      for (int u = 0; u < 2; u++) begin
        if (!cur_term_q || (u[0] == term_u)) begin
          logic [6:0]         br;
          logic [3:0]         ns;
          logic signed [11:0] b_ns;
          br   = rsc_branch(4'(s), u[0]);
          ns   = br[3:0];
          b_ns = $signed(beta_vec_q[ns*12 +: 12]);
          if (b_ns > -12'sd500) begin
            logic signed [13:0] g, b_cand, tot;
            g      = (u[0] ? 14'sd0 : ls_la)
                   + (br[4] ? 14'sd0 : p1_e)
                   + (br[5] ? 14'sd0 : p2_e)
                   + (br[6] ? 14'sd0 : p3_e);
            b_cand = $signed({{2{b_ns[11]}}, b_ns}) + g;
            if (b_cand > best_b) begin
              best_b = b_cand;
            end
            if (!cur_term_q && (a_rd_s > -12'sd500)) begin
              tot = $signed({{2{a_rd_s[11]}}, a_rd_s}) + b_cand;
              if (u == 0) begin
                c_tot0_vec[s*14 +: 14] = tot;
              end else begin
                c_tot1_vec[s*14 +: 14] = tot;
              end
            end
          end
        end
      end
      c_b_nxt_vec[s*14 +: 14] = best_b;
    end
  end

  // Stage 2A Combinational: Balanced 4-level binary max trees (TD_FWD_REF / TD_BWD_MAX)
  always_comb begin
    logic signed [13:0] ab_max_all;

    ab_max_all = max16_s14(ab_nxt_vec_q);
    c_ab_ref   = ($signed(ab_nxt_vec_q[13:0]) < -14'sd459) ? ab_max_all : $signed(ab_nxt_vec_q[13:0]);

    c_max0 = max16_s14(tot0_vec_q);
    c_max1 = max16_s14(tot1_vec_q);
  end

  // Stage 2B Combinational: State metric normalization from registered ab_ref_q (TD_FWD_NORM / TD_BWD_WB)
  always_comb begin
    logic [191:0] norm_vec;

    for (int s = 0; s < 16; s++) begin
      norm_vec[s*12 +: 12] = clamp12($signed(ab_nxt_vec_q[s*14 +: 14]) - ab_ref_q);
    end
    c_nxt_alpha_vec = norm_vec;
    c_nxt_beta_vec  = norm_vec;
  end

  // Stage 3 Combinational: Extrinsic LLR scaling & hard decision (TD_BWD_WB)
  always_comb begin
    logic signed [13:0] lp_val, le_raw, le_scaled;
    lp_val     = max0_q - max1_q;
    le_raw     = lp_val - ls_la_q;
    // 0.75 extrinsic scaling: (le_raw * 3) >>> 2
    le_scaled  = ((le_raw <<< 1) + le_raw) >>> 2;
    c_ext_out  = clamp_ext7(le_scaled);
    c_hard_bit = lp_val[13]; // negative L_post -> bit 1
  end

  // Combinational TD_LOAD demux & Single-Port BRAM address/enable generation
  always_comb begin
    logic [1:0]        r_eff;
    logic signed [5:0] llr_x2;
    logic              is_term_c;
    logic [13:0]       addr_info_c;

    r_eff  = (step_q == 14'd0 && sub_sym_q == 3'd0) ? rate_cfg : rate_lat_q;
    llr_x2 = $signed({s_llr_tdata[3], s_llr_tdata, 1'b0});

    ld_n_sys_c = (sub_sym_q == 3'd0) ? 6'sd0 : ld_sys_q;
    ld_n_p1a_c = (sub_sym_q == 3'd0) ? 6'sd0 : ld_p1a_q;
    ld_n_p2a_c = (sub_sym_q == 3'd0) ? 6'sd0 : ld_p2a_q;
    ld_n_p3a_c = (sub_sym_q == 3'd0) ? 6'sd0 : ld_p3a_q;
    ld_n_p1b_c = (sub_sym_q == 3'd0) ? 6'sd0 : ld_p1b_q;
    ld_n_p3b_c = (sub_sym_q == 3'd0) ? 6'sd0 : ld_p3b_q;

    unique case (r_eff)
      2'd0: begin
        ld_sym_per_step_c = 3'd2;
        if (sub_sym_q == 3'd0) ld_n_sys_c = llr_x2;
        else if (!step_q[0])   ld_n_p1a_c = llr_x2;
        else                   ld_n_p1b_c = llr_x2;
      end
      2'd1: begin
        ld_sym_per_step_c = 3'd3;
        unique case (sub_sym_q)
          3'd0:    ld_n_sys_c = llr_x2;
          3'd1:    ld_n_p1a_c = llr_x2;
          default: ld_n_p1b_c = llr_x2;
        endcase
      end
      2'd2: begin
        ld_sym_per_step_c = 3'd4;
        unique case (sub_sym_q)
          3'd0:    ld_n_sys_c = llr_x2;
          3'd1:    ld_n_p2a_c = llr_x2;
          3'd2:    ld_n_p3a_c = llr_x2;
          default: ld_n_p1b_c = llr_x2;
        endcase
      end
      default: begin
        ld_sym_per_step_c = 3'd6;
        unique case (sub_sym_q)
          3'd0:    ld_n_sys_c = llr_x2;
          3'd1:    ld_n_p1a_c = llr_x2;
          3'd2:    ld_n_p2a_c = llr_x2;
          3'd3:    ld_n_p3a_c = llr_x2;
          3'd4:    ld_n_p1b_c = llr_x2;
          default: ld_n_p3b_c = llr_x2;
        endcase
      end
    endcase

    ld_commit_c = (st_q == TD_LOAD) && s_llr_tvalid && ((sub_sym_q + 3'd1) == ld_sym_per_step_c);

    is_term_c   = (step_q >= 14'(K_BITS));
    addr_info_c = siso_b_q ? pi_addr_c : step_q;

    // sys_mem single-port BRAM controls
    sys_we_c   = ld_commit_c;
    sys_re_c   = (st_q == TD_FWD_RD) || (st_q == TD_BWD_RD);
    sys_addr_c = (st_q == TD_LOAD || is_term_c) ? step_q : addr_info_c;

    // par_mem single-port BRAM controls
    par_we_c    = ld_commit_c;
    par_re_c    = (st_q == TD_FWD_RD) || (st_q == TD_BWD_RD);
    par_wdata_c = {ld_n_p3b_c, ld_n_p1b_c, ld_n_p3a_c, ld_n_p2a_c, ld_n_p1a_c};

    // ext_mem single-port BRAM controls
    ext_we_c    = (st_q == TD_CLR_EXT) || ((st_q == TD_BWD_WB) && !cur_term_q);
    ext_re_c    = ((st_q == TD_FWD_RD) || (st_q == TD_BWD_RD)) && !is_term_c;
    ext_addr_c  = (st_q == TD_CLR_EXT) ? step_q :
                  (st_q == TD_BWD_WB)  ? pi_addr_lat_q : addr_info_c;
    ext_wdata_c = (st_q == TD_CLR_EXT) ? 7'sd0 : c_ext_out;

    // alpha_mem single-port BRAM controls
    alpha_we_c = (st_q == TD_FWD_RD);
    alpha_re_c = (st_q == TD_BWD_RD);

    // dec_mem single-port BRAM controls
    dec_we_c   = (st_q == TD_BWD_WB) && !cur_term_q && siso_b_q && (iter_q == max_iter_eff);
    dec_re_c   = (st_q == TD_OUT_RD) && (!out_rd_vld_q || (out_sub_q != 3'd7));
    dec_addr_c = dec_we_c ? pi_addr_lat_q : out_bit_idx_q;
  end

  // Canonical UG901 Single-Port BRAM (No-Change Mode) blocks (no async reset)
  always_ff @(posedge clk) begin
    if (sys_we_c || sys_re_c) begin
      if (sys_we_c) begin
        sys_mem[sys_addr_c] <= ld_n_sys_c;
      end else begin
        sys_rd_q <= sys_mem[sys_addr_c];
      end
    end
  end

  always_ff @(posedge clk) begin
    if (par_we_c || par_re_c) begin
      if (par_we_c) begin
        par_mem[step_q] <= par_wdata_c;
      end else begin
        par_rd_q <= par_mem[step_q];
      end
    end
  end

  always_ff @(posedge clk) begin
    if (ext_we_c || ext_re_c) begin
      if (ext_we_c) begin
        ext_mem[ext_addr_c] <= ext_wdata_c;
      end else begin
        ext_rd_q <= ext_mem[ext_addr_c];
      end
    end
  end

  always_ff @(posedge clk) begin
    if (alpha_we_c || alpha_re_c) begin
      if (alpha_we_c) begin
        alpha_mem[step_q] <= alpha_vec_q;
      end else begin
        alpha_rd_q <= alpha_mem[step_q];
      end
    end
  end

  always_ff @(posedge clk) begin
    if (dec_we_c || dec_re_c) begin
      if (dec_we_c) begin
        dec_mem[dec_addr_c] <= c_hard_bit;
      end else begin
        out_rd_bit_q <= dec_mem[dec_addr_c];
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st_q           <= TD_LOAD;
      rate_lat_q     <= 2'd0;
      iter_q         <= 4'd0;
      siso_b_q       <= 1'b0;
      step_q         <= 14'd0;
      sub_sym_q      <= 3'd0;
      ld_sys_q       <= 6'sd0;
      ld_p1a_q       <= 6'sd0;
      ld_p2a_q       <= 6'sd0;
      ld_p3a_q       <= 6'sd0;
      ld_p1b_q       <= 6'sd0;
      ld_p3b_q       <= 6'sd0;
      ilv_i_q        <= 2'd0;
      ilv_j_q        <= 11'd0;
      ilv_m_q        <= 1'b0;
      pj_mod_q       <= 11'd0;
      pi_addr_lat_q  <= 14'd0;
      alpha_vec_q    <= 192'd0;
      beta_vec_q     <= 192'd0;
      ab_nxt_vec_q   <= 224'd0;
      tot0_vec_q     <= 224'd0;
      tot1_vec_q     <= 224'd0;
      ab_ref_q       <= 14'sd0;
      max0_q         <= 14'sd0;
      max1_q         <= 14'sd0;
      ls_la_q        <= 14'sd0;
      cur_term_q     <= 1'b0;
      cur_enc_b_q    <= 1'b0;
      out_bit_idx_q  <= 14'd0;
      out_sub_q      <= 3'd0;
      out_byte_cnt_q <= 11'd0;
      out_byte_q     <= 8'h00;
      out_rd_vld_q   <= 1'b0;
      m_axis_tdata   <= 8'h00;
      m_axis_tvalid  <= 1'b0;
      m_axis_tlast   <= 1'b0;
      dec_done_pulse <= 1'b0;
    end else begin
      dec_done_pulse <= 1'b0;
      if (m_axis_tvalid && m_axis_tready) begin
        m_axis_tvalid <= 1'b0;
        m_axis_tlast  <= 1'b0;
      end

      unique case (st_q)
        TD_LOAD: begin
          if (s_llr_tvalid) begin
            if (step_q == 14'd0 && sub_sym_q == 3'd0) begin
              rate_lat_q <= rate_cfg;
            end
            ld_sys_q <= ld_n_sys_c;
            ld_p1a_q <= ld_n_p1a_c;
            ld_p2a_q <= ld_n_p2a_c;
            ld_p3a_q <= ld_n_p3a_c;
            ld_p1b_q <= ld_n_p1b_c;
            ld_p3b_q <= ld_n_p3b_c;

            // sys_mem & par_mem writes handled by dedicated single-port BRAM blocks
            if ((sub_sym_q + 3'd1) == ld_sym_per_step_c) begin
              sub_sym_q <= 3'd0;
              if (step_q == 14'(TOT_STEP - 1) || s_llr_tlast) begin
                step_q <= 14'd0;
                st_q   <= TD_CLR_EXT;
              end else begin
                step_q <= step_q + 14'd1;
              end
            end else begin
              sub_sym_q <= sub_sym_q + 3'd1;
            end
          end
        end

        TD_CLR_EXT: begin
          // ext_mem clear handled by dedicated single-port BRAM block
          if (step_q == 14'(K_BITS - 1)) begin
            step_q   <= 14'd0;
            iter_q   <= 4'd1;
            siso_b_q <= 1'b0;
            ilv_i_q  <= 2'd0;
            ilv_j_q  <= 11'd0;
            ilv_m_q  <= 1'b0;
            pj_mod_q <= 11'd0;
            // Initialize alpha_0: state 0 = 0, states 1..15 = NEG_INF
            alpha_vec_q[11:0] <= 12'sd0;
            for (int s = 1; s < 16; s++) begin
              alpha_vec_q[s*12 +: 12] <= NEG_INF;
            end
            st_q <= TD_FWD_RD;
          end else begin
            step_q <= step_q + 14'd1;
          end
        end

        TD_FWD_RD: begin
          // alpha_mem write and sys_mem/par_mem/ext_mem reads handled by dedicated BRAM blocks
          cur_term_q  <= (step_q >= 14'(K_BITS));
          cur_enc_b_q <= siso_b_q;
          st_q        <= TD_FWD_ACS;
        end

        TD_FWD_ACS: begin
          ab_nxt_vec_q <= c_a_nxt_vec;
          st_q         <= TD_FWD_REF;
        end

        TD_FWD_REF: begin
          ab_ref_q <= c_ab_ref;
          st_q     <= TD_FWD_NORM;
        end

        TD_FWD_NORM: begin
          alpha_vec_q <= c_nxt_alpha_vec;

          if (step_q == 14'(TOT_STEP - 1)) begin
            // Start backward pass at t = TOT_STEP - 1
            // Initialize beta_{K+4}: state 0 = 0, states 1..15 = NEG_INF
            beta_vec_q[11:0] <= 12'sd0;
            for (int s = 1; s < 16; s++) begin
              beta_vec_q[s*12 +: 12] <= NEG_INF;
            end
            // Initialize backward interleaver state for t = K_BITS - 1 (i=3, j=K2-1, m=1)
            ilv_i_q  <= 2'd3;
            ilv_j_q  <= 11'(K2 - 1);
            ilv_m_q  <= 1'b1;
            pj_mod_q <= 11'(K2 - int'(get_prime(get_t_lut(2'd3))));
            st_q     <= TD_BWD_RD;
          end else begin
            // Advance forward interleaver if in info region
            if (step_q < 14'(K_BITS) && siso_b_q) begin
              if (!ilv_m_q) begin
                ilv_m_q <= 1'b1;
              end else begin
                ilv_m_q <= 1'b0;
                if (ilv_j_q == 11'(K2 - 1)) begin
                  ilv_j_q  <= 11'd0;
                  ilv_i_q  <= ilv_i_q + 2'd1;
                  pj_mod_q <= 11'd0;
                end else begin
                  logic [6:0]  pq_cur;
                  logic [11:0] pj_nxt;
                  pq_cur   = get_prime(get_t_lut(ilv_i_q));
                  pj_nxt   = {1'b0, pj_mod_q} + {5'd0, pq_cur};
                  pj_mod_q <= (pj_nxt >= 12'(K2)) ? 11'(pj_nxt - 12'(K2)) : pj_nxt[10:0];
                  ilv_j_q  <= ilv_j_q + 11'd1;
                end
              end
            end
            step_q <= step_q + 14'd1;
            st_q   <= TD_FWD_RD;
          end
        end

        TD_BWD_RD: begin
          // alpha_mem, sys_mem, par_mem, ext_mem reads handled by dedicated BRAM blocks
          pi_addr_lat_q <= siso_b_q ? pi_addr_c : step_q;
          cur_term_q    <= (step_q >= 14'(K_BITS));
          cur_enc_b_q   <= siso_b_q;
          st_q          <= TD_BWD_ACS;
        end

        TD_BWD_ACS: begin
          ab_nxt_vec_q <= c_b_nxt_vec;
          tot0_vec_q   <= c_tot0_vec;
          tot1_vec_q   <= c_tot1_vec;
          ls_la_q      <= c_ls_la;
          st_q         <= TD_BWD_MAX;
        end

        TD_BWD_MAX: begin
          ab_ref_q <= c_ab_ref;
          max0_q   <= c_max0;
          max1_q   <= c_max1;
          st_q     <= TD_BWD_WB;
        end

        TD_BWD_WB: begin
          // ext_mem & dec_mem writes handled by dedicated single-port BRAM blocks
          beta_vec_q <= c_nxt_beta_vec;

          if (step_q == 14'd0) begin
            // Half-iteration complete
            if (!siso_b_q) begin
              // Switch to SISO-B
              siso_b_q <= 1'b1;
              step_q   <= 14'd0;
              ilv_i_q  <= 2'd0;
              ilv_j_q  <= 11'd0;
              ilv_m_q  <= 1'b0;
              pj_mod_q <= 11'd0;
              alpha_vec_q[11:0] <= 12'sd0;
              for (int s = 1; s < 16; s++) begin
                alpha_vec_q[s*12 +: 12] <= NEG_INF;
              end
              st_q <= TD_FWD_RD;
            end else if (iter_q >= max_iter_eff) begin
              // All iterations complete -> emit decoded bytes
              dec_done_pulse <= 1'b1;
              out_bit_idx_q  <= 14'd0;
              out_sub_q      <= 3'd0;
              out_byte_cnt_q <= 11'd0;
              out_rd_vld_q   <= 1'b0;
              st_q           <= TD_OUT_RD;
            end else begin
              // Next full iteration -> SISO-A
              iter_q   <= iter_q + 4'd1;
              siso_b_q <= 1'b0;
              step_q   <= 14'd0;
              alpha_vec_q[11:0] <= 12'sd0;
              for (int s = 1; s < 16; s++) begin
                alpha_vec_q[s*12 +: 12] <= NEG_INF;
              end
              st_q <= TD_FWD_RD;
            end
          end else begin
            // Decrement backward interleaver when in info region (step_q <= K_BITS - 1)
            if (!cur_term_q && siso_b_q) begin
              if (ilv_m_q) begin
                ilv_m_q <= 1'b0;
              end else begin
                ilv_m_q <= 1'b1;
                if (ilv_j_q == 11'd0) begin
                  logic [1:0] i_prev;
                  i_prev   = ilv_i_q - 2'd1;
                  ilv_i_q  <= i_prev;
                  ilv_j_q  <= 11'(K2 - 1);
                  pj_mod_q <= 11'(K2 - int'(get_prime(get_t_lut(i_prev))));
                end else begin
                  logic [6:0] pq_cur;
                  pq_cur   = get_prime(get_t_lut(ilv_i_q));
                  pj_mod_q <= (pj_mod_q >= {4'd0, pq_cur})
                            ? (pj_mod_q - {4'd0, pq_cur})
                            : (pj_mod_q + 11'(K2) - {4'd0, pq_cur});
                  ilv_j_q  <= ilv_j_q - 11'd1;
                end
              end
            end
            step_q <= step_q - 14'd1;
            st_q   <= TD_BWD_RD;
          end
        end

        TD_OUT_RD: begin
          if (out_rd_vld_q) begin
            out_byte_q[7 - out_sub_q] <= out_rd_bit_q;
            if (out_sub_q == 3'd7) begin
              out_rd_vld_q <= 1'b0;
              st_q         <= TD_OUT_SEND;
            end else begin
              out_sub_q     <= out_sub_q + 3'd1;
              // dec_mem read handled by dedicated single-port BRAM block
              out_bit_idx_q <= out_bit_idx_q + 14'd1;
            end
          end else begin
            // dec_mem read handled by dedicated single-port BRAM block
            out_bit_idx_q <= out_bit_idx_q + 14'd1;
            out_rd_vld_q  <= 1'b1;
          end
        end

        TD_OUT_SEND: begin
          if (!m_axis_tvalid || m_axis_tready) begin
            m_axis_tdata  <= out_byte_q;
            m_axis_tvalid <= 1'b1;
            if (out_byte_cnt_q == 11'(K_BYTES - 1)) begin
              m_axis_tlast   <= 1'b1;
              step_q         <= 14'd0;
              sub_sym_q      <= 3'd0;
              out_byte_cnt_q <= 11'd0;
              st_q           <= TD_LOAD;
            end else begin
              m_axis_tlast   <= 1'b0;
              out_byte_cnt_q <= out_byte_cnt_q + 11'd1;
              out_sub_q      <= 3'd0;
              out_rd_vld_q   <= 1'b0;
              st_q           <= TD_OUT_RD;
            end
          end
        end

        default: st_q <= TD_LOAD;
      endcase
    end
  end

endmodule : ccsds_dl_turbo_dec
