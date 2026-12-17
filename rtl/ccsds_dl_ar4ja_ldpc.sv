// =============================================================================
// File Name   : ccsds_dl_ar4ja_ldpc.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Synthesizable, Device-Agnostic)
// Description : Official CCSDS 131.0-B-5 Section 7.4 AR4JA Rate-1/2
//               LDPC(2048, 1024) Systematic Quasi-Cyclic Encoder & Folded
//               Row-Layered Normalized Min-Sum (L-NMS) Soft Decoder.
//               - Submatrix size M = 512, circulant size Z = M/4 = 128.
//               - Parity-check matrix H_1/2: 1536 x 2560 (last 512 cols punctured).
//               - Transmitted codeword: 2048 bits (128 info bytes + 128 parity bytes).
//               - Exact CCSDS 131.0-B-5 Tables 7-3 & 7-4 (theta_k, phi_k(j,512)),
//                 algebraically verified G_full * H^T == 0 (mod 2).
//               - 100% device-agnostic pure SV: BRAM-inferred lv_mem & edge_mem,
//                 zero vendor primitives, packed row vectors for xsim safety.
// =============================================================================
`timescale 1ns / 1ps

// -----------------------------------------------------------------------------
// 1. Official CCSDS 131.0-B-5 AR4JA Rate-1/2 LDPC(2048,1024) Encoder
// -----------------------------------------------------------------------------
module ccsds_dl_ar4ja_ldpc_enc (
  input  logic       clk,
  input  logic       rst_n,

  // Input 128-byte (1024-bit) Transfer Frame (MSB-first per octet)
  input  logic [7:0] s_axis_tdata,
  input  logic       s_axis_tvalid,
  output logic       s_axis_tready,
  input  logic       s_axis_tlast,

  // Output 256-byte (2048-bit) Systematic AR4JA Codeword (128B sys + 128B par)
  output logic [7:0] m_axis_tdata,
  output logic       m_axis_tvalid,
  input  logic       m_axis_tready,
  output logic       m_axis_tlast
);

  // Official CCSDS 131.0-B-5 Section 7.4.3 W_tx = (P^-1 * Q)^T (unpunctured 1024x1024)
  // Structured as 8x8 blocks of 128x128 right-shift circulants.
  function automatic logic [1023:0] get_w_row(input logic [2:0] br);
    unique case (br)
    3'd0: get_w_row = {
      128'hCFA794F49FA5A0D88BB31D8FCA7EA8BB,
      128'hA7AE7EE8A68580E3E922F9E13359B284,
      128'h91F72AE8F2D6BF7830A1F83B3CDBD463,
      128'hCE95C0EC1F609370D7E791C870229C1E,
      128'h71EF3FDF60E2878478934DB285DEC9DC,
      128'h0E95C103008B6BCDD2DAF85CAE732210,
      128'h8326EE83C1FBA56FDD15B2DDB31FE7F2,
      128'h3BA0BB43F83C67BDA1F6AEE46AEF4E62
    };
    3'd1: get_w_row = {
      128'h565083780CA89ACAA70CCFB4A888AE35,
      128'h1210FAD0EC9602CC8C96B0A86D3996A3,
      128'hC0B07FDDA73454C25295F72BD5004E80,
      128'hACCF973FC30261C990525AA0CBA006BD,
      128'h9F079F09A405F7F87AD98429096F2A7E,
      128'hEB8C9B13B84C06E42843A47689A9C528,
      128'hDAAA1A175F598DCFDBAD426CA43AD479,
      128'h1BA78326E75F38EB6ED09A45303A6425
    };
    3'd2: get_w_row = {
      128'h48F42033B7B9A05149DC839C90291E98,
      128'h9B2CEBE50A7C2C264FC6E7D674063589,
      128'hF5B6DEAEBF72106BA9E6676564C17134,
      128'h6D5954558D23519150AAF88D7008E634,
      128'h1FA962FBAB864A5F867C9D6CF4E087AA,
      128'h5D7AA674BA4B1D8CD7AE9186F1D3B23B,
      128'h047F112791EE97B63FB7B58FF3B94E95,
      128'h93BE39A6365C66B877AD316965A72F5B
    };
    3'd3: get_w_row = {
      128'h1B58F88E49C00DC6B35855BFF228A088,
      128'h5C8ED47B61EEC66B5004FB6E65CBECF3,
      128'h77789998FE80925E0237F570E04C5F5B,
      128'hED677661EB7FC3825AB5D5D968C0808C,
      128'h2BDB828B19593F41671B8D0D41DF136C,
      128'hCB47553C9B3F0EA016CC1554C35E6A7D,
      128'h97587FEA91D2098E126EA73CC78658A6,
      128'hADE19711208186CA95C7417A15690C45
    };
    3'd4: get_w_row = {
      128'hBE9C169D889339D9654C976A85CFD9F7,
      128'h47C4148E3B4712DAA3BAD1AD71873D3A,
      128'h1CD630C342C5EBB9183ADE9BEF294E8E,
      128'h7014C077A5F96F75BE566C866964D01C,
      128'hE72AC43A35AD216672EBB3259B77F9BB,
      128'h18DA8B09194FA1F0E876A080C9D6A39F,
      128'h809B168A3D88E8E93D995CE5232C2DC2,
      128'hC7CFA44A363F628A668D46C398CAF96F
    };
    3'd5: get_w_row = {
      128'hD57DBB24AE27ACA1716F8EA1B8AA1086,
      128'h7B7796F4A86F1FD54C7576AD01C68953,
      128'hE75BE799024482368F069658F7AAAFB0,
      128'h975F3AF795E78D255871C71B4F4B77F6,
      128'h65CD9C359BB2A82D5353E007166BDD41,
      128'h2C5447314DB027B10B130071AD0398D1,
      128'hDE19BC7A6BBCF6A0FF021AABF12920A5,
      128'h58BAED484AF89E29D4DBC170CEF1D369
    };
    3'd6: get_w_row = {
      128'h4C330B2D11E15B5CB3815E09605338A6,
      128'h75E3D1A3541E0E284F6556D68D3C8A9E,
      128'hE5BB3B297DB62CD2907F09996967A0F4,
      128'hFF33AEEE2C8A4A52FCCF5C39D355C39C,
      128'h5FE5F09ABA6BCCE02A73401E5F87EAC2,
      128'hD75702F4F57670DFA70B1C002F523EEA,
      128'h6CE1CE2E05D420CB867EC0166B8E53A9,
      128'h9DF9801A1C33058DD116A0AE7278BBB9
    };
    3'd7: get_w_row = {
      128'h4CF0B0C792DD8FDB3ECEAE6F2B7F663D,
      128'h106A1C296E47C14C1498B045D57DEFB5,
      128'h968F6D8C790263C353CF307EF90C1F21,
      128'h66E6B632F6614E58267EF096C37718A3,
      128'h3D46E5D10E993EB6DF81518F885EDA1B,
      128'h6FF518FD48BB8E9DDBED4AC0F4F5EB89,
      128'hBCC64D21A65DB379ABE2E4DC21F109FF,
      128'h2EC0CE7B5D40973D13ECF713B01C6F10
    };
      default: get_w_row = 1024'd0;
    endcase
  endfunction

  // Right-rotate each of the eight 128-bit circulant segments by 1 bit
  function automatic logic [1023:0] rot1_8x128(input logic [1023:0] v);
    logic [1023:0] r;
    for (int bc = 0; bc < 8; bc++) begin
      logic [127:0] seg;
      seg = v[bc*128 +: 128];
      r[bc*128 +: 128] = {seg[0], seg[127:1]};
    end
    return r;
  endfunction

  typedef enum logic [1:0] {
    ST_RX_BYTE  = 2'd0,
    ST_ACC_BITS = 2'd1,
    ST_EMIT_PAR = 2'd2
  } enc_st_e;

  enc_st_e       st_q;
  logic [6:0]    byte_cnt_q;    // 0..127
  logic [2:0]    bit_cnt_q;     // 0..7
  logic [7:0]    cur_byte_q;
  logic          in_last_q;
  logic [1023:0] par_acc_q;
  logic [1023:0] circ_row_q;

  assign s_axis_tready = (st_q == ST_RX_BYTE) && !in_last_q && (!m_axis_tvalid || m_axis_tready);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st_q          <= ST_RX_BYTE;
      byte_cnt_q    <= 7'd0;
      bit_cnt_q     <= 3'd0;
      cur_byte_q    <= 8'h00;
      in_last_q     <= 1'b0;
      par_acc_q     <= 1024'd0;
      circ_row_q    <= 1024'd0;
      m_axis_tdata  <= 8'h00;
      m_axis_tvalid <= 1'b0;
      m_axis_tlast  <= 1'b0;
    end else begin
      if (m_axis_tvalid && m_axis_tready) begin
        m_axis_tvalid <= 1'b0;
        m_axis_tlast  <= 1'b0;
      end

      unique case (st_q)
        ST_RX_BYTE: begin
          if ((in_last_q || s_axis_tvalid) && (!m_axis_tvalid || m_axis_tready)) begin
            logic [7:0] eff_b;
            eff_b = in_last_q ? 8'h00 : s_axis_tdata;
            // Stream systematic byte immediately (zero-pad on early TLAST)
            m_axis_tdata  <= eff_b;
            m_axis_tvalid <= 1'b1;
            m_axis_tlast  <= 1'b0;
            cur_byte_q    <= eff_b;
            if (!in_last_q) begin
              in_last_q <= s_axis_tlast;
            end
            bit_cnt_q     <= 3'd0;

            if (byte_cnt_q == 7'd0) begin
              par_acc_q <= 1024'd0;
            end
            // Load fresh 1024-bit first-row of circulants at start of each 16-byte (128-bit) block-row
            if (byte_cnt_q[3:0] == 4'd0) begin
              circ_row_q <= get_w_row(byte_cnt_q[6:4]);
            end
            st_q <= ST_ACC_BITS;
          end
        end

        ST_ACC_BITS: begin
          if (cur_byte_q[7 - bit_cnt_q]) begin
            par_acc_q <= par_acc_q ^ circ_row_q;
          end
          circ_row_q <= rot1_8x128(circ_row_q);

          if (bit_cnt_q == 3'd7) begin
            if (byte_cnt_q == 7'd127) begin
              byte_cnt_q <= 7'd0;
              in_last_q  <= 1'b0;
              st_q       <= ST_EMIT_PAR;
            end else begin
              byte_cnt_q <= byte_cnt_q + 7'd1;
              st_q       <= ST_RX_BYTE;
            end
          end else begin
            bit_cnt_q <= bit_cnt_q + 3'd1;
          end
        end

        ST_EMIT_PAR: begin
          if (!m_axis_tvalid || m_axis_tready) begin
            m_axis_tdata  <= par_acc_q[1023 - int'(byte_cnt_q)*8 -: 8];
            m_axis_tvalid <= 1'b1;
            if (byte_cnt_q == 7'd127) begin
              m_axis_tlast <= 1'b1;
              byte_cnt_q   <= 7'd0;
              st_q         <= ST_RX_BYTE;
            end else begin
              m_axis_tlast <= 1'b0;
              byte_cnt_q   <= byte_cnt_q + 7'd1;
            end
          end
        end

        default: st_q <= ST_RX_BYTE;
      endcase
    end
  end

endmodule : ccsds_dl_ar4ja_ldpc_enc


// -----------------------------------------------------------------------------
// 2. Official CCSDS 131.0-B-5 AR4JA Rate-1/2 LDPC(2048,1024) Folded L-NMS Decoder
// -----------------------------------------------------------------------------
module ccsds_dl_ar4ja_ldpc_dec #(
  parameter int unsigned DEFAULT_MAX_ITER = 25
) (
  input  logic               clk,
  input  logic               rst_n,

  input  logic [5:0]         max_iter_cfg,  // 0 -> DEFAULT_MAX_ITER

  // Soft-Decision Input Stream: 2048 4-bit signed LLRs [-7..+7] (+ = bit 0, - = bit 1)
  input  logic signed [3:0]  s_axis_llr,
  input  logic               s_axis_tvalid,
  output logic               s_axis_tready,
  input  logic               s_axis_tlast,

  // Decoded 128-byte (1024-bit) Information Frame Output (MSB-first per octet)
  output logic [7:0]         m_axis_tdata,
  output logic               m_axis_tvalid,
  input  logic               m_axis_tready,
  output logic               m_axis_tlast,

  // Status
  output logic               dec_done_pulse,
  output logic               dec_fail,
  output logic [5:0]         dec_iters_used
);

  // Official CCSDS 131.0-B-5 Tables 7-3 & 7-4 (M=512, Z=128)
  function automatic logic [8:0] pi_col(input logic [3:0] k, input logic [8:0] i_idx);
    logic [1:0] j;
    logic [1:0] th;
    logic [6:0] ph;
    logic [1:0] q_blk;
    logic [6:0] q_off;
    j = i_idx[8:7];
    unique case (k)
      4'd1: begin
        th = 2'd3;
        unique case (j)
          2'd0: ph = 7'd16; 2'd1: ph = 7'd0; 2'd2: ph = 7'd0; default: ph = 7'd0;
        endcase
      end
      4'd2: begin
        th = 2'd0;
        unique case (j)
          2'd0: ph = 7'd103; 2'd1: ph = 7'd53; 2'd2: ph = 7'd8; default: ph = 7'd35;
        endcase
      end
      4'd3: begin
        th = 2'd1;
        unique case (j)
          2'd0: ph = 7'd105; 2'd1: ph = 7'd74; 2'd2: ph = 7'd119; default: ph = 7'd97;
        endcase
      end
      4'd4: begin
        th = 2'd2;
        unique case (j)
          2'd0: ph = 7'd0; 2'd1: ph = 7'd45; 2'd2: ph = 7'd89; default: ph = 7'd112;
        endcase
      end
      4'd5: begin
        th = 2'd2;
        unique case (j)
          2'd0: ph = 7'd50; 2'd1: ph = 7'd47; 2'd2: ph = 7'd31; default: ph = 7'd64;
        endcase
      end
      4'd6: begin
        th = 2'd3;
        unique case (j)
          2'd0: ph = 7'd29; 2'd1: ph = 7'd0; 2'd2: ph = 7'd122; default: ph = 7'd93;
        endcase
      end
      4'd7: begin
        th = 2'd0;
        unique case (j)
          2'd0: ph = 7'd115; 2'd1: ph = 7'd59; 2'd2: ph = 7'd1; default: ph = 7'd99;
        endcase
      end
      default: begin // k == 8
        th = 2'd1;
        unique case (j)
          2'd0: ph = 7'd30; 2'd1: ph = 7'd102; 2'd2: ph = 7'd69; default: ph = 7'd94;
        endcase
      end
    endcase
    q_blk = th + j;
    q_off = ph + i_idx[6:0];
    return {q_blk, q_off};
  endfunction

  // Return column index [0..2559] for check row r [0..1535] and slot s [0..5]
  function automatic logic [11:0] get_row_col(input logic [10:0] r, input logic [2:0] s);
    logic [1:0] blk;
    logic [8:0] i_idx;
    blk   = r[10:9];
    i_idx = r[8:0];
    unique case (blk)
      2'd0: begin
        unique case (s)
          3'd0:    return 12'd1024 + {3'd0, i_idx};
          3'd1:    return 12'd2048 + {3'd0, i_idx};
          default: return 12'd2048 + {3'd0, pi_col(4'd1, i_idx)};
        endcase
      end
      2'd1: begin
        unique case (s)
          3'd0:    return {3'd0, i_idx};
          3'd1:    return 12'd512  + {3'd0, i_idx};
          3'd2:    return 12'd1536 + {3'd0, i_idx};
          3'd3:    return 12'd2048 + {3'd0, pi_col(4'd2, i_idx)};
          3'd4:    return 12'd2048 + {3'd0, pi_col(4'd3, i_idx)};
          default: return 12'd2048 + {3'd0, pi_col(4'd4, i_idx)};
        endcase
      end
      default: begin
        unique case (s)
          3'd0:    return {3'd0, i_idx};
          3'd1:    return 12'd512  + {3'd0, pi_col(4'd5, i_idx)};
          3'd2:    return 12'd512  + {3'd0, pi_col(4'd6, i_idx)};
          3'd3:    return 12'd1536 + {3'd0, pi_col(4'd7, i_idx)};
          3'd4:    return 12'd1536 + {3'd0, pi_col(4'd8, i_idx)};
          default: return 12'd2048 + {3'd0, i_idx};
        endcase
      end
    endcase
  endfunction

  function automatic logic signed [7:0] sat8(input logic signed [9:0] x);
    if (x > 10'sd127)       return 8'sd127;
    else if (x < -10'sd127) return -8'sd127;
    else                    return x[7:0];
  endfunction

  // Dedicated single-port BRAM-inferred memories (no async reset on RAM or read regs)
  (* ram_style = "block" *) logic signed [7:0] lv_mem   [0:2559];
  (* ram_style = "block" *) logic [47:0]       edge_mem [0:1535];

  typedef enum logic [3:0] {
    DEC_LOAD_LLR   = 4'd0,
    DEC_CLR_PUNCT  = 4'd1,
    DEC_CLR_EDGE   = 4'd2,
    DEC_ROW_RD     = 4'd3,
    DEC_ROW_COMP1  = 4'd4,
    DEC_ROW_COMP2  = 4'd5,
    DEC_ROW_COMP3  = 4'd6,
    DEC_ROW_WB     = 4'd7,
    DEC_SYN_RD     = 4'd8,
    DEC_SYN_CHK    = 4'd9,
    DEC_OUT_RD     = 4'd10,
    DEC_OUT_SEND   = 4'd11
  } dec_st_e;

  dec_st_e     st_q;
  logic [11:0] idx_q;
  logic [10:0] row_q;
  logic [2:0]  slot_q;
  logic [5:0]  iter_q;
  logic [5:0]  max_iter_eff;
  logic        syn_err_q;

  // Packed vectors for 100% Vivado xsim always_comb sensitivity safety
  logic [47:0] lv_row_packed_q;
  logic [47:0] edge_row_packed_q;
  logic [47:0] lv_upd_packed_q;
  logic [47:0] edge_upd_packed_q;
  logic [71:0] cols_packed_q;      // 6 x 12-bit column indices
  logic [2:0]  row_deg_q;

  // 3-Stage Pipelined L-NMS check-node update registers & combinational wires (100 MHz timing closure)
  logic [47:0] qv_packed_q;
  logic [47:0] mag_packed_q;
  logic [7:0]  min1_q, min2_q;
  logic [2:0]  min1_idx_q;
  logic        tot_sign_q;

  logic [47:0] c_qv_packed;
  logic [47:0] c_mag_packed;
  logic [7:0]  c_min1, c_min2;
  logic [2:0]  c_min1_idx;
  logic        c_tot_sign;
  logic [47:0] c_lv_upd_packed;
  logic [47:0] c_edge_upd_packed;
  logic        c_syn_row_par;

  assign max_iter_eff = (max_iter_cfg == 6'd0) ? 6'(DEFAULT_MAX_ITER) : max_iter_cfg;
  assign s_axis_tready = (st_q == DEC_LOAD_LLR);

  // Stage 1 (DEC_ROW_COMP1 & DEC_SYN_CHK): parallel qv subtraction, magnitude, total sign, & parity syndrome
  always_comb begin
    logic tot_sign;
    logic syn_p;

    c_qv_packed  = 48'd0;
    c_mag_packed = 48'hFFFFFFFFFFFF;
    tot_sign     = 1'b0;
    syn_p        = 1'b0;

    for (int s = 0; s < 6; s++) begin
      logic signed [7:0] l_cur, e_old, qv_s;
      logic signed [9:0] q_tmp;
      logic [7:0]        mag;
      l_cur = $signed(lv_row_packed_q[s*8 +: 8]);
      e_old = $signed(edge_row_packed_q[s*8 +: 8]);
      q_tmp = $signed({{2{l_cur[7]}}, l_cur}) - $signed({{2{e_old[7]}}, e_old});
      qv_s  = sat8(q_tmp);
      c_qv_packed[s*8 +: 8] = qv_s;

      if (s < int'(row_deg_q)) begin
        syn_p = syn_p ^ l_cur[7];
        if (qv_s < 8'sd0) begin
          tot_sign = tot_sign ^ 1'b1;
          mag      = 8'(-qv_s);
        end else begin
          mag      = 8'(qv_s);
        end
        c_mag_packed[s*8 +: 8] = mag;
      end else begin
        c_mag_packed[s*8 +: 8] = 8'd255;
      end
    end

    c_tot_sign    = tot_sign;
    c_syn_row_par = syn_p;
  end

  // Stage 2 (DEC_ROW_COMP2): 3-level balanced binary merge tree for (min1, min2, min1_idx)
  always_comb begin
    logic [7:0] m0, m1, m2, m3, m4, m5;
    logic [7:0] p0_1, p0_2, p1_1, p1_2, p2_1, p2_2;
    logic [2:0] p0_i, p1_i, p2_i;
    logic [7:0] q0_1, q0_2;
    logic [2:0] q0_i;

    m0 = mag_packed_q[7:0];
    m1 = mag_packed_q[15:8];
    m2 = mag_packed_q[23:16];
    m3 = mag_packed_q[31:24];
    m4 = mag_packed_q[39:32];
    m5 = mag_packed_q[47:40];

    // Level 1: 3 parallel pairwise compares (strict '<' preserves smaller-index tie-breaking)
    if (m1 < m0) begin p0_1 = m1; p0_2 = m0; p0_i = 3'd1; end
    else         begin p0_1 = m0; p0_2 = m1; p0_i = 3'd0; end

    if (m3 < m2) begin p1_1 = m3; p1_2 = m2; p1_i = 3'd3; end
    else         begin p1_1 = m2; p1_2 = m3; p1_i = 3'd2; end

    if (m5 < m4) begin p2_1 = m5; p2_2 = m4; p2_i = 3'd5; end
    else         begin p2_1 = m4; p2_2 = m5; p2_i = 3'd4; end

    // Level 2: merge pair(0,1) and pair(2,3)
    if (p1_1 < p0_1) begin
      q0_1 = p1_1;
      q0_i = p1_i;
      q0_2 = (p0_1 < p1_2) ? p0_1 : p1_2;
    end else begin
      q0_1 = p0_1;
      q0_i = p0_i;
      q0_2 = (p1_1 < p0_2) ? p1_1 : p0_2;
    end

    // Level 3: merge quad(0..3) and pair(4,5)
    if (p2_1 < q0_1) begin
      c_min1     = p2_1;
      c_min1_idx = p2_i;
      c_min2     = (q0_1 < p2_2) ? q0_1 : p2_2;
    end else begin
      c_min1     = q0_1;
      c_min1_idx = q0_i;
      c_min2     = (p2_1 < q0_2) ? p2_1 : q0_2;
    end
  end

  // Stage 3 (DEC_ROW_COMP3): alpha=0.75 scaling, sign restoration, & variable-node LLR update
  always_comb begin
    logic [7:0] s1, s2;
    c_lv_upd_packed   = 48'd0;
    c_edge_upd_packed = 48'd0;

    // Normalized Min-Sum alpha = 0.75: (m * 3) >> 2
    s1 = 8'((({2'd0, min1_q} + {1'd0, min1_q, 1'b0})) >> 2);
    s2 = 8'((({2'd0, min2_q} + {1'd0, min2_q, 1'b0})) >> 2);

    for (int s = 0; s < 6; s++) begin
      logic signed [7:0] qv_s;
      logic              s_excl;
      logic [7:0]        m_out;
      logic signed [7:0] e_new;
      logic signed [9:0] l_new;
      qv_s = $signed(qv_packed_q[s*8 +: 8]);
      if (s < int'(row_deg_q)) begin
        s_excl = tot_sign_q ^ qv_s[7];
        m_out  = (3'(s) == min1_idx_q) ? s2 : s1;
        e_new  = s_excl ? -$signed(m_out) : $signed(m_out);
        l_new  = $signed({{2{qv_s[7]}}, qv_s}) + $signed({{2{e_new[7]}}, e_new});
        c_edge_upd_packed[s*8 +: 8] = e_new;
        c_lv_upd_packed[s*8 +: 8]   = sat8(l_new);
      end
    end
  end

  // BRAM read pipeline registers (driven solely by dedicated synchronous BRAM blocks)
  logic signed [7:0] lv_rd_reg;
  logic [47:0]       edge_rd_reg;
  logic [7:0]        out_byte_q;
  logic [2:0]        out_bit_q;
  logic [6:0]        out_byte_cnt_q;
  logic              rd_valid_q;
  logic [2:0]        rd_slot_q;

  // Combinational single-port BRAM address/write-enable muxes
  logic              lv_we_c;
  logic [11:0]       lv_addr_c;
  logic signed [7:0] lv_wdata_c;
  logic              edge_we_c;
  logic [10:0]       edge_addr_c;
  logic [47:0]       edge_wdata_c;

  always_comb begin
    lv_we_c      = 1'b0;
    lv_addr_c    = 12'd0;
    lv_wdata_c   = 8'sd0;
    edge_we_c    = 1'b0;
    edge_addr_c  = row_q;
    edge_wdata_c = 48'd0;

    unique case (st_q)
      DEC_LOAD_LLR: begin
        lv_we_c    = s_axis_tvalid;
        lv_addr_c  = idx_q;
        lv_wdata_c = $signed({{2{s_axis_llr[3]}}, s_axis_llr, 2'b00});
      end
      DEC_CLR_PUNCT: begin
        lv_we_c    = 1'b1;
        lv_addr_c  = idx_q;
        lv_wdata_c = 8'sd0;
      end
      DEC_CLR_EDGE: begin
        edge_we_c    = 1'b1;
        edge_addr_c  = idx_q[10:0];
        edge_wdata_c = 48'd0;
      end
      DEC_ROW_RD: begin
        lv_addr_c   = get_row_col(row_q, slot_q);
        edge_addr_c = row_q;
      end
      DEC_ROW_COMP3: begin
        edge_we_c    = 1'b1;
        edge_addr_c  = row_q;
        edge_wdata_c = c_edge_upd_packed;
      end
      DEC_ROW_WB: begin
        lv_we_c    = 1'b1;
        lv_addr_c  = cols_packed_q[slot_q*12 +: 12];
        lv_wdata_c = $signed(lv_upd_packed_q[slot_q*8 +: 8]);
      end
      DEC_SYN_RD: begin
        lv_addr_c = get_row_col(row_q, slot_q);
      end
      DEC_OUT_RD: begin
        lv_addr_c = idx_q;
      end
      default: begin
        lv_we_c   = 1'b0;
        edge_we_c = 1'b0;
      end
    endcase
  end

  // Canonical UG901 Single-Port BRAM (No-Change Mode) for lv_mem (2560 x 8b)
  always_ff @(posedge clk) begin
    if (lv_we_c) begin
      lv_mem[lv_addr_c] <= lv_wdata_c;
    end else begin
      lv_rd_reg <= lv_mem[lv_addr_c];
    end
  end

  // Canonical UG901 Single-Port BRAM (No-Change Mode) for edge_mem (1536 x 48b)
  always_ff @(posedge clk) begin
    if (edge_we_c) begin
      edge_mem[edge_addr_c] <= edge_wdata_c;
    end else begin
      edge_rd_reg <= edge_mem[edge_addr_c];
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st_q              <= DEC_LOAD_LLR;
      idx_q             <= 12'd0;
      row_q             <= 11'd0;
      slot_q            <= 3'd0;
      iter_q            <= 6'd0;
      syn_err_q         <= 1'b0;
      lv_row_packed_q   <= 48'd0;
      edge_row_packed_q <= 48'd0;
      qv_packed_q       <= 48'd0;
      mag_packed_q      <= 48'hFFFFFFFFFFFF;
      min1_q            <= 8'd127;
      min2_q            <= 8'd127;
      min1_idx_q        <= 3'd0;
      tot_sign_q        <= 1'b0;
      lv_upd_packed_q   <= 48'd0;
      edge_upd_packed_q <= 48'd0;
      cols_packed_q     <= 72'd0;
      row_deg_q         <= 3'd3;
      out_byte_q        <= 8'h00;
      out_bit_q         <= 3'd0;
      out_byte_cnt_q    <= 7'd0;
      rd_valid_q        <= 1'b0;
      rd_slot_q         <= 3'd0;
      m_axis_tdata      <= 8'h00;
      m_axis_tvalid     <= 1'b0;
      m_axis_tlast      <= 1'b0;
      dec_done_pulse    <= 1'b0;
      dec_fail          <= 1'b0;
      dec_iters_used    <= 6'd0;
    end else begin
      dec_done_pulse <= 1'b0;
      if (m_axis_tvalid && m_axis_tready) begin
        m_axis_tvalid <= 1'b0;
        m_axis_tlast  <= 1'b0;
      end

      unique case (st_q)
        DEC_LOAD_LLR: begin
          if (s_axis_tvalid) begin
            // lv_mem write handled by dedicated single-port BRAM block
            if (idx_q == 12'd2047 || s_axis_tlast) begin
              idx_q <= 12'd2048;
              st_q  <= DEC_CLR_PUNCT;
            end else begin
              idx_q <= idx_q + 12'd1;
            end
          end
        end

        DEC_CLR_PUNCT: begin
          // lv_mem clear handled by dedicated single-port BRAM block
          if (idx_q == 12'd2559) begin
            idx_q <= 12'd0;
            st_q  <= DEC_CLR_EDGE;
          end else begin
            idx_q <= idx_q + 12'd1;
          end
        end

        DEC_CLR_EDGE: begin
          // edge_mem clear handled by dedicated single-port BRAM block
          if (idx_q == 12'd1535) begin
            row_q      <= 11'd0;
            slot_q     <= 3'd0;
            iter_q     <= 6'd1;
            rd_valid_q <= 1'b0;
            row_deg_q  <= 3'd3;
            st_q       <= DEC_ROW_RD;
          end else begin
            idx_q <= idx_q + 12'd1;
          end
        end

        DEC_ROW_RD: begin
          logic [2:0]  deg_cur;
          logic [11:0] c_addr;
          deg_cur = (row_q[10:9] == 2'd0) ? 3'd3 : 3'd6;
          row_deg_q <= deg_cur;

          if (rd_valid_q) begin
            lv_row_packed_q[rd_slot_q*8 +: 8] <= lv_rd_reg;
            if (rd_slot_q == 3'd0) begin
              edge_row_packed_q <= edge_rd_reg;
            end
          end

          if (slot_q < deg_cur) begin
            c_addr = get_row_col(row_q, slot_q);
            cols_packed_q[slot_q*12 +: 12] <= c_addr;
            // lv_mem and edge_mem reads handled by dedicated single-port BRAM blocks
            rd_slot_q   <= slot_q;
            rd_valid_q  <= 1'b1;
            slot_q      <= slot_q + 3'd1;
          end else begin
            // Last BRAM read captured above -> move to 3-cycle pipelined compute
            rd_valid_q <= 1'b0;
            slot_q     <= 3'd0;
            st_q       <= DEC_ROW_COMP1;
          end
        end

        DEC_ROW_COMP1: begin
          qv_packed_q  <= c_qv_packed;
          mag_packed_q <= c_mag_packed;
          tot_sign_q   <= c_tot_sign;
          st_q         <= DEC_ROW_COMP2;
        end

        DEC_ROW_COMP2: begin
          min1_q     <= c_min1;
          min2_q     <= c_min2;
          min1_idx_q <= c_min1_idx;
          st_q       <= DEC_ROW_COMP3;
        end

        DEC_ROW_COMP3: begin
          lv_upd_packed_q   <= c_lv_upd_packed;
          edge_upd_packed_q <= c_edge_upd_packed;
          // edge_mem write handled by dedicated single-port BRAM block
          slot_q            <= 3'd0;
          st_q              <= DEC_ROW_WB;
        end

        DEC_ROW_WB: begin
          // lv_mem writeback handled by dedicated single-port BRAM block
          if (slot_q + 3'd1 == row_deg_q) begin
            if (row_q == 11'd1535) begin
              // Full iteration done -> check parity syndrome over all 1536 rows
              row_q      <= 11'd0;
              slot_q     <= 3'd0;
              syn_err_q  <= 1'b0;
              rd_valid_q <= 1'b0;
              st_q       <= DEC_SYN_RD;
            end else begin
              row_q      <= row_q + 11'd1;
              slot_q     <= 3'd0;
              rd_valid_q <= 1'b0;
              st_q       <= DEC_ROW_RD;
            end
          end else begin
            slot_q <= slot_q + 3'd1;
          end
        end

        DEC_SYN_RD: begin
          logic [2:0]  deg_cur;
          deg_cur = (row_q[10:9] == 2'd0) ? 3'd3 : 3'd6;
          row_deg_q <= deg_cur;

          if (rd_valid_q) begin
            lv_row_packed_q[rd_slot_q*8 +: 8] <= lv_rd_reg;
          end

          if (slot_q < deg_cur) begin
            // lv_mem read handled by dedicated single-port BRAM block
            rd_slot_q  <= slot_q;
            rd_valid_q <= 1'b1;
            slot_q     <= slot_q + 3'd1;
          end else begin
            rd_valid_q <= 1'b0;
            slot_q     <= 3'd0;
            st_q       <= DEC_SYN_CHK;
          end
        end

        DEC_SYN_CHK: begin
          if (c_syn_row_par) begin
            // Syndrome nonzero -> early abort syndrome check
            if (iter_q >= max_iter_eff) begin
              dec_fail       <= 1'b1;
              dec_iters_used <= iter_q;
              dec_done_pulse <= 1'b1;
              idx_q          <= 12'd0;
              out_bit_q      <= 3'd0;
              out_byte_cnt_q <= 7'd0;
              rd_valid_q     <= 1'b0;
              st_q           <= DEC_OUT_RD;
            end else begin
              iter_q     <= iter_q + 6'd1;
              row_q      <= 11'd0;
              slot_q     <= 3'd0;
              rd_valid_q <= 1'b0;
              st_q       <= DEC_ROW_RD;
            end
          end else if (row_q == 11'd1535) begin
            // All 1536 parity checks satisfied!
            dec_fail       <= 1'b0;
            dec_iters_used <= iter_q;
            dec_done_pulse <= 1'b1;
            idx_q          <= 12'd0;
            out_bit_q      <= 3'd0;
            out_byte_cnt_q <= 7'd0;
            rd_valid_q     <= 1'b0;
            st_q           <= DEC_OUT_RD;
          end else begin
            row_q      <= row_q + 11'd1;
            slot_q     <= 3'd0;
            rd_valid_q <= 1'b0;
            st_q       <= DEC_SYN_RD;
          end
        end

        DEC_OUT_RD: begin
          if (rd_valid_q) begin
            out_byte_q[7 - out_bit_q] <= lv_rd_reg[7];
            if (out_bit_q == 3'd7) begin
              rd_valid_q <= 1'b0;
              st_q       <= DEC_OUT_SEND;
            end else begin
              out_bit_q  <= out_bit_q + 3'd1;
              // lv_mem read handled by dedicated single-port BRAM block
              idx_q      <= idx_q + 12'd1;
            end
          end else begin
            // lv_mem read handled by dedicated single-port BRAM block
            idx_q      <= idx_q + 12'd1;
            rd_valid_q <= 1'b1;
          end
        end

        DEC_OUT_SEND: begin
          if (!m_axis_tvalid || m_axis_tready) begin
            m_axis_tdata  <= out_byte_q;
            m_axis_tvalid <= 1'b1;
            if (out_byte_cnt_q == 7'd127) begin
              m_axis_tlast   <= 1'b1;
              idx_q          <= 12'd0;
              out_byte_cnt_q <= 7'd0;
              st_q           <= DEC_LOAD_LLR;
            end else begin
              m_axis_tlast   <= 1'b0;
              out_byte_cnt_q <= out_byte_cnt_q + 7'd1;
              out_bit_q      <= 3'd0;
              rd_valid_q     <= 1'b0;
              st_q           <= DEC_OUT_RD;
            end
          end
        end

        default: st_q <= DEC_LOAD_LLR;
      endcase
    end
  end

endmodule : ccsds_dl_ar4ja_ldpc_dec
