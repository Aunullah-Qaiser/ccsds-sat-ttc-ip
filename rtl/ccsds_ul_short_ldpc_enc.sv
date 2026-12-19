// =============================================================================
// File Name   : ccsds_ul_short_ldpc_enc.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Synthesizable, Device-Agnostic)
// Description : Official CCSDS 231.0-B-4 Table 4-1 & Table 4-2 Uplink Short
//               Block-Length Quasi-Cyclic Systematic LDPC Encoder supporting
//               both (n=128, k=64) and (n=512, k=256) rate-1/2 codes with
//               optional inline CCSDS TC Randomizer h_TC(x).
//                 - Systematic codeword c = [u | u * W] where W is block-
//                   circulant (4x4 circulants of size M=16 or M=64).
//                 - Streams out both AXI4-Stream bytes (16B or 64B) and
//                   bit-serial codeblock signals for direct decoder/PHY feed.
// =============================================================================
`timescale 1ns / 1ps

module ccsds_ul_short_ldpc_enc
  import ccsds_pkg::*;
(
  input  logic       clk,
  input  logic       rst_n,

  input  logic       ldpc_mode_512_en, // 0=(128,64), 1=(512,256)
  input  logic       tc_rand_en,       // 1=Apply CCSDS h_TC(x) randomizer prior to encoding

  // Information Block Input (8 bytes for 128,64; 32 bytes for 512,256)
  input  logic [7:0] s_axis_tdata,
  input  logic       s_axis_tvalid,
  output logic       s_axis_tready,
  input  logic       s_axis_tlast,

  // Encoded Codeword Byte Output (16 bytes for 128,64; 64 bytes for 512,256)
  output logic [7:0] m_axis_tdata,
  output logic       m_axis_tvalid,
  input  logic       m_axis_tready,
  output logic       m_axis_tlast,

  // Bit-Serial Codeblock Output (active during encoding/parity shift-out)
  output logic       cb_bit_out,
  output logic       cb_start_out,
  output logic       cb_valid_out,
  output logic       cb_last_out
);

  // Official CCSDS 231.0-B-4 Table 4-1 W_64x64 Base Circulant Rows (M=16)
  localparam logic [63:0] W128_BASE [0:3] = '{
    64'h0E69_166B_EF4C_0BC2,
    64'h7766_137E_BB24_8418,
    64'hC480_FEB9_CD53_A713,
    64'h4EAA_22FA_465E_EA11
  };

  // Official CCSDS 231.0-B-4 Table 4-2 W_256x256 Base Circulant Rows (M=64)
  localparam logic [255:0] W512_BASE [0:3] = '{
    256'h1D21794A22761FAE_59945014257E130D_74D6054003794014_2DADEB9CA25EF12E,
    256'h60E0B6623C5CE512_4D2C81ECC7F469AB_20678DBFB7523ECE_2B54B906A9DBE98C,
    256'hF6739BCF54273E77_167BDA120C6C4774_4C071EFF5E32A759_3138670C095C39B5,
    256'h28706BD045300258_2DAB85F05B9201D0_8DFDEE2D9D84CA88_B371FAE63A4EB07E
  };

  typedef enum logic [1:0] {
    ENC_IDLE     = 2'd0,
    ENC_INFO_BIT = 2'd1,
    ENC_PAR_OUT  = 2'd2
  } enc_state_e;

  enc_state_e   state_q;
  logic         mode512_q;
  logic [8:0]   bit_cnt_q;
  logic [2:0]   sub_bit_q;
  logic [7:0]   cur_byte_q;
  logic [7:0]   out_byte_q;
  logic         in_last_q;
  logic [7:0]   lfsr_q;
  logic [255:0] gen_row_q;
  logic [255:0] par_acc_q;

  function automatic logic [255:0] rot_circ_row(
    input logic [255:0] row_in,
    input logic         is_512
  );
    logic [255:0] res;
    if (is_512) begin
      res[255:192] = {row_in[192], row_in[255:193]};
      res[191:128] = {row_in[128], row_in[191:129]};
      res[127:64]  = {row_in[64],  row_in[127:65]};
      res[63:0]    = {row_in[0],   row_in[63:1]};
    end else begin
      res          = 256'd0;
      res[63:48]   = {row_in[48], row_in[63:49]};
      res[47:32]   = {row_in[32], row_in[47:33]};
      res[31:16]   = {row_in[16], row_in[31:17]};
      res[15:0]    = {row_in[0],  row_in[15:1]};
    end
    return res;
  endfunction

  function automatic logic [255:0] load_base_row(
    input logic [1:0] br,
    input logic       is_512
  );
    if (is_512) return W512_BASE[br];
    else        return {192'd0, W128_BASE[br]};
  endfunction

  function automatic logic [7:0] next_tc_lfsr_byte(input logic [7:0] cur_lfsr);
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
    logic [7:0] s, pn;
    logic       fb;
    s = cur_lfsr;
    for (int b = 0; b < 8; b++) begin
      pn[7 - b] = s[0];
      fb        = ^(s & LFSR_TC_TAP_MASK);
      s         = {fb, s[7:1]};
    end
    return pn;
  endfunction

  // Accept input byte when idle or on the final bit of the current byte (when output is clear)
  logic       out_can_accept;
  logic [8:0] info_bits_lim;
  logic [8:0] par_bits_lim;
  assign out_can_accept = (!m_axis_tvalid || m_axis_tready);
  assign info_bits_lim  = mode512_q ? 9'd255 : 9'd63;
  assign par_bits_lim   = mode512_q ? 9'd255 : 9'd63;

  assign s_axis_tready = (state_q == ENC_IDLE) ||
                         ((state_q == ENC_INFO_BIT) && !in_last_q && (sub_bit_q == 3'd7) &&
                          (bit_cnt_q < info_bits_lim) && out_can_accept);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state_q       <= ENC_IDLE;
      mode512_q     <= 1'b0;
      bit_cnt_q     <= 9'd0;
      sub_bit_q     <= 3'd0;
      cur_byte_q    <= 8'h00;
      out_byte_q    <= 8'h00;
      in_last_q     <= 1'b0;
      lfsr_q        <= LFSR_INIT_ALL_ONES;
      gen_row_q     <= 256'd0;
      par_acc_q     <= 256'd0;
      m_axis_tdata  <= 8'h00;
      m_axis_tvalid <= 1'b0;
      m_axis_tlast  <= 1'b0;
      cb_bit_out    <= 1'b0;
      cb_start_out  <= 1'b0;
      cb_valid_out  <= 1'b0;
      cb_last_out   <= 1'b0;
    end else begin
      cb_start_out <= 1'b0;
      cb_valid_out <= 1'b0;
      cb_last_out  <= 1'b0;
      if (m_axis_tvalid && m_axis_tready) begin
        m_axis_tvalid <= 1'b0;
        m_axis_tlast  <= 1'b0;
      end

      unique case (state_q)
        ENC_IDLE: begin
          if (s_axis_tvalid) begin
            logic [7:0] pn_b, eff_b;
            pn_b       = tc_rand_en ? get_tc_pn_byte(LFSR_INIT_ALL_ONES) : 8'h00;
            eff_b      = s_axis_tdata ^ pn_b;
            mode512_q  <= ldpc_mode_512_en;
            cur_byte_q <= eff_b;
            out_byte_q <= eff_b;
            in_last_q  <= s_axis_tlast;
            lfsr_q     <= next_tc_lfsr_byte(LFSR_INIT_ALL_ONES);
            gen_row_q  <= load_base_row(2'd0, ldpc_mode_512_en);
            par_acc_q  <= 256'd0;
            bit_cnt_q  <= 9'd0;
            sub_bit_q  <= 3'd0;
            state_q    <= ENC_INFO_BIT;
          end
        end

        ENC_INFO_BIT: begin
          if (out_can_accept) begin
            logic cur_b;
            logic [255:0] nxt_par;
            logic [8:0]   nxt_cnt;
            cur_b   = cur_byte_q[7 - sub_bit_q];
            nxt_par = cur_b ? (par_acc_q ^ gen_row_q) : par_acc_q;
            nxt_cnt = bit_cnt_q + 9'd1;

            par_acc_q    <= nxt_par;
            cb_bit_out   <= cur_b;
            cb_start_out <= (bit_cnt_q == 9'd0);
            cb_valid_out <= 1'b1;

            // Emit completed systematic byte on bit 7
            if (sub_bit_q == 3'd7) begin
              m_axis_tdata  <= out_byte_q;
              m_axis_tvalid <= 1'b1;
              m_axis_tlast  <= 1'b0;
            end

            if (bit_cnt_q == info_bits_lim) begin
              // All info bits processed -> transition to parity shift-out
              bit_cnt_q <= 9'd0;
              sub_bit_q <= 3'd0;
              in_last_q <= 1'b0;
              state_q   <= ENC_PAR_OUT;
            end else begin
              // Update circulant generator row (reload on block boundary, else rotate right by 1)
              if (mode512_q && (nxt_cnt[5:0] == 6'd0)) begin
                gen_row_q <= load_base_row(nxt_cnt[7:6], 1'b1);
              end else if (!mode512_q && (nxt_cnt[3:0] == 4'd0)) begin
                gen_row_q <= load_base_row(nxt_cnt[5:4], 1'b0);
              end else begin
                gen_row_q <= rot_circ_row(gen_row_q, mode512_q);
              end

              if (sub_bit_q == 3'd7) begin
                if (in_last_q || s_axis_tvalid) begin
                  logic [7:0] pn_b, raw_b, eff_b;
                  pn_b       = tc_rand_en ? get_tc_pn_byte(lfsr_q) : 8'h00;
                  raw_b      = in_last_q ? 8'h00 : s_axis_tdata;
                  eff_b      = raw_b ^ pn_b;
                  cur_byte_q <= eff_b;
                  out_byte_q <= eff_b;
                  if (!in_last_q) begin
                    in_last_q <= s_axis_tlast;
                  end
                  lfsr_q     <= next_tc_lfsr_byte(lfsr_q);
                  bit_cnt_q  <= nxt_cnt;
                  sub_bit_q  <= 3'd0;
                end else begin
                  // Wait for next input byte (stall without advancing bit_cnt_q)
                  par_acc_q    <= par_acc_q;
                  gen_row_q    <= gen_row_q;
                  cb_valid_out <= 1'b0;
                  m_axis_tvalid <= 1'b0;
                end
              end else begin
                bit_cnt_q <= nxt_cnt;
                sub_bit_q <= sub_bit_q + 3'd1;
              end
            end
          end
        end

        ENC_PAR_OUT: begin
          if (out_can_accept) begin
            logic p_bit;
            logic [7:0] nxt_out_b;
            p_bit     = mode512_q ? par_acc_q[255 - bit_cnt_q[7:0]] : par_acc_q[63 - bit_cnt_q[5:0]];
            nxt_out_b = {out_byte_q[6:0], p_bit};
            out_byte_q   <= nxt_out_b;
            cb_bit_out   <= p_bit;
            cb_valid_out <= 1'b1;
            cb_last_out  <= (bit_cnt_q == par_bits_lim);

            if (sub_bit_q == 3'd7) begin
              m_axis_tdata  <= nxt_out_b;
              m_axis_tvalid <= 1'b1;
              m_axis_tlast  <= (bit_cnt_q == par_bits_lim);
              sub_bit_q     <= 3'd0;
            end else begin
              sub_bit_q <= sub_bit_q + 3'd1;
            end

            if (bit_cnt_q == par_bits_lim) begin
              bit_cnt_q <= 9'd0;
              state_q   <= ENC_IDLE;
            end else begin
              bit_cnt_q <= bit_cnt_q + 9'd1;
            end
          end
        end

        default: state_q <= ENC_IDLE;
      endcase
    end
  end

endmodule : ccsds_ul_short_ldpc_enc
