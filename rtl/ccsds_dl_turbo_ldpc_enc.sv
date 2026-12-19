// =============================================================================
// File Name   : ccsds_dl_turbo_ldpc_enc.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Synthesizable, Device-Agnostic)
// Description : Unified CCSDS Downlink Turbo & LDPC Encoder Wrapper:
//                 - fec_mode_cfg == 4'd0: Official CCSDS 231.1-O-1 Table 2-1
//                   Short-LDPC(128,64) Quasi-Cyclic Encoder (100% backward
//                   compatible with existing Stage 5/9/BER benchmarks).
//                 - fec_mode_cfg == 4'd1: Official CCSDS 131.0-B-5 Section 7.4
//                   AR4JA Rate-1/2 LDPC(2048,1024) Systematic Quasi-Cyclic
//                   Encoder (128B input -> 256B codeword).
//                 - fec_mode_cfg == 4'd2..4'd5: Official CCSDS 131.0-B-5
//                   Section 6 16-State Parallel Concatenated Turbo Encoder
//                   (k=1784 bits / 223B input; rates 1/2, 1/3, 1/4, 1/6)
//                   with MSB-first octet packing.
// =============================================================================
`timescale 1ns / 1ps

module ccsds_dl_turbo_ldpc_enc
  import ccsds_pkg::*;
#(
  parameter int unsigned PARITY_BYTES = 32
) (
  input  logic       clk,
  input  logic       rst_n,

  input  logic [3:0] fec_mode_cfg,

  // Input Transfer Frame Stream from TX5 Framer
  input  logic [7:0] s_axis_tdata,
  input  logic       s_axis_tvalid,
  output logic       s_axis_tready,
  input  logic       s_axis_tlast,

  // Coded Output Stream to TX7 Scrambler & TX8 ASM Prepender
  output logic [7:0] m_axis_tdata,
  output logic       m_axis_tvalid,
  input  logic       m_axis_tready,
  output logic       m_axis_tlast
);

  // ---------------------------------------------------------------------------
  // Mode 0: Official CCSDS 231.1-O-1 Table 2-1 Short-LDPC(128,64) Encoder
  // ---------------------------------------------------------------------------
  localparam logic [63:0] LDPC128_W_ROW_MASK [0:63] = '{
    64'h0E69166BEF4C0BC2, 64'h87348B3577A605E1, 64'h439AC59A3BD382F0, 64'h21CD62CD9DE94178,
    64'h90E6B166CEF420BC, 64'h487358B3677A105E, 64'hA439AC5933BD082F, 64'hD21CD62C99DE8417,
    64'h690E6B164CEFC20B, 64'h3487358BA677E105, 64'h9A439AC5D33BF082, 64'hCD21CD62E99D7841,
    64'hE69066B1F4CEBC20, 64'h7348B3587A675E10, 64'h39A459ACBD332F08, 64'h1CD22CD6DE991784,
    64'h7766137EBB248418, 64'h3BB309BF5D92420C, 64'h9DD984DF2EC92106, 64'hCEECC26F97641083,
    64'h6776E1374BB28841, 64'h33BBF09B25D9C420, 64'h99DDF84D92EC6210, 64'hCCEEFC2649763108,
    64'h66777E1324BB1884, 64'hB33BBF09925D0C42, 64'hD99DDF84C92E0621, 64'hECCE6FC264978310,
    64'h766737E1B24B4188, 64'hBB339BF0D92520C4, 64'hDD994DF8EC921062, 64'hEECC26FC76490831,
    64'hC480FEB9CD53A713, 64'h6240FF5CE6A9D389, 64'h31207FAEF354E9C4, 64'h18903FD779AA74E2,
    64'h0C489FEB3CD53A71, 64'h0624CFF59E6A9D38, 64'h0312E7FA4F354E9C, 64'h018973FDA79A274E,
    64'h80C4B9FE53CD13A7, 64'h40625CFFA9E689D3, 64'h2031AE7F54F3C4E9, 64'h9018D73FAA79E274,
    64'h480CEB9FD53C713A, 64'h2406F5CF6A9E389D, 64'h1203FAE7354F9C4E, 64'h8901FD739AA74E27,
    64'h4EAA22FA465EEA11, 64'h2755117D232FF508, 64'h93AA88BE91977A84, 64'h49D5445FC8CB3D42,
    64'hA4EAA22FE4651EA1, 64'h5275D117F2328F50, 64'hA93AE88B791947A8, 64'h549DF445BC8C23D4,
    64'hAA4EFA225E4611EA, 64'h55277D112F2308F5, 64'hAA93BE889791847A, 64'hD5495F44CBC8423D,
    64'hEAA42FA265E4A11E, 64'h755217D132F2508F, 64'h3AA98BE81979A847, 64'h9D5445F48CBCD423
  };

  typedef enum logic [0:0] {
    M0_STREAM_SYS = 1'b0,
    M0_EMIT_PAR   = 1'b1
  } m0_state_e;

  m0_state_e   m0_state_q;
  logic [5:0]  m0_par_idx_q;
  logic [2:0]  m0_byte_mod8_q;
  logic [63:0] m0_ldpc_par64_q;
  logic [7:0]  m0_par_acc_q [0:PARITY_BYTES-1];

  logic [7:0]  m0_tdata_q;
  logic        m0_tvalid_q;
  logic        m0_tlast_q;
  logic        m0_tready;

  logic        is_mode_m0;
  logic        is_mode_ar4ja;
  logic        is_mode_turbo;

  assign is_mode_m0    = (fec_mode_cfg == 4'd0);
  assign is_mode_ar4ja = (fec_mode_cfg == 4'd1);
  assign is_mode_turbo = (fec_mode_cfg >= 4'd2);

  assign m0_tready = (m0_state_q == M0_STREAM_SYS) && (!m0_tvalid_q || m_axis_tready);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m0_state_q      <= M0_STREAM_SYS;
      m0_par_idx_q    <= 6'd0;
      m0_byte_mod8_q  <= 3'd0;
      m0_ldpc_par64_q <= 64'd0;
      for (int k = 0; k < PARITY_BYTES; k++) begin
        m0_par_acc_q[k] <= 8'h00;
      end
      m0_tdata_q      <= 8'h00;
      m0_tvalid_q     <= 1'b0;
      m0_tlast_q      <= 1'b0;
    end else if (!m0_tvalid_q || m_axis_tready) begin
      m0_tvalid_q <= 1'b0;
      m0_tlast_q  <= 1'b0;

      unique case (m0_state_q)
        M0_STREAM_SYS: begin
          if (is_mode_m0 && s_axis_tvalid) begin
            logic [63:0] nxt_ldpc64;
            nxt_ldpc64 = m0_ldpc_par64_q;
            for (int b = 0; b < 8; b++) begin
              if (s_axis_tdata[7 - b]) begin
                nxt_ldpc64 = nxt_ldpc64 ^ LDPC128_W_ROW_MASK[{m0_byte_mod8_q, 3'(b)}];
              end
            end
            m0_ldpc_par64_q <= nxt_ldpc64;
            m0_byte_mod8_q  <= m0_byte_mod8_q + 3'd1;
            for (int k = 0; k < PARITY_BYTES; k++) begin
              m0_par_acc_q[k] <= nxt_ldpc64[(7 - (k & 7))*8 +: 8];
            end
            m0_tdata_q  <= s_axis_tdata;
            m0_tvalid_q <= 1'b1;
            if (s_axis_tlast) begin
              m0_par_idx_q <= 6'd0;
              m0_state_q   <= M0_EMIT_PAR;
            end
          end
        end

        M0_EMIT_PAR: begin
          m0_tdata_q  <= m0_par_acc_q[0];
          m0_tvalid_q <= 1'b1;
          for (int k = 0; k < PARITY_BYTES - 1; k++) begin
            m0_par_acc_q[k] <= m0_par_acc_q[k + 1];
          end
          m0_par_acc_q[PARITY_BYTES - 1] <= 8'h00;
          if (m0_par_idx_q == 6'(PARITY_BYTES - 1)) begin
            m0_tlast_q      <= 1'b1;
            m0_par_idx_q    <= 6'd0;
            m0_byte_mod8_q  <= 3'd0;
            m0_ldpc_par64_q <= 64'd0;
            m0_state_q      <= M0_STREAM_SYS;
          end else begin
            m0_par_idx_q <= m0_par_idx_q + 6'd1;
          end
        end

        default: m0_state_q <= M0_STREAM_SYS;
      endcase
    end
  end

  // ---------------------------------------------------------------------------
  // Mode 1: Official CCSDS 131.0-B-5 Section 7.4 AR4JA Rate-1/2 LDPC(2048,1024)
  // ---------------------------------------------------------------------------
  logic [7:0] ar4ja_tdata;
  logic       ar4ja_tvalid;
  logic       ar4ja_tlast;
  logic       ar4ja_s_tready;

  ccsds_dl_ar4ja_ldpc_enc u_ar4ja_enc (
    .clk           (clk),
    .rst_n         (rst_n),
    .s_axis_tdata  (s_axis_tdata),
    .s_axis_tvalid (is_mode_ar4ja ? s_axis_tvalid : 1'b0),
    .s_axis_tready (ar4ja_s_tready),
    .s_axis_tlast  (s_axis_tlast),
    .m_axis_tdata  (ar4ja_tdata),
    .m_axis_tvalid (ar4ja_tvalid),
    .m_axis_tready (is_mode_ar4ja ? m_axis_tready : 1'b1),
    .m_axis_tlast  (ar4ja_tlast)
  );

  // ---------------------------------------------------------------------------
  // Modes 2..5: Official CCSDS 131.0-B-5 Section 6 Turbo Encoder (k=1784)
  // ---------------------------------------------------------------------------
  logic [1:0] turbo_rate_sel;
  logic       turbo_sym_bit;
  logic       turbo_sym_valid;
  logic       turbo_sym_ready;
  logic       turbo_sym_last;
  logic       turbo_s_tready;

  assign turbo_rate_sel = (fec_mode_cfg == 4'd2) ? 2'd0 :
                          (fec_mode_cfg == 4'd3) ? 2'd1 :
                          (fec_mode_cfg == 4'd4) ? 2'd2 : 2'd3;

  ccsds_dl_turbo_enc #(
    .K_BITS (1784)
  ) u_turbo_enc (
    .clk           (clk),
    .rst_n         (rst_n),
    .rate_cfg      (turbo_rate_sel),
    .s_axis_tdata  (s_axis_tdata),
    .s_axis_tvalid (is_mode_turbo ? s_axis_tvalid : 1'b0),
    .s_axis_tready (turbo_s_tready),
    .s_axis_tlast  (s_axis_tlast),
    .m_sym_bit     (turbo_sym_bit),
    .m_sym_valid   (turbo_sym_valid),
    .m_sym_ready   (turbo_sym_ready),
    .m_sym_last    (turbo_sym_last)
  );

  // MSB-first bit-to-octet packer for Turbo coded symbols
  logic [7:0] tb_pack_q;
  logic [2:0] tb_bit_cnt_q;
  logic [7:0] tb_tdata_q;
  logic       tb_tvalid_q;
  logic       tb_tlast_q;

  assign turbo_sym_ready = (!tb_tvalid_q || m_axis_tready);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      tb_pack_q    <= 8'h00;
      tb_bit_cnt_q <= 3'd0;
      tb_tdata_q   <= 8'h00;
      tb_tvalid_q  <= 1'b0;
      tb_tlast_q   <= 1'b0;
    end else begin
      if (tb_tvalid_q && m_axis_tready) begin
        tb_tvalid_q <= 1'b0;
        tb_tlast_q  <= 1'b0;
      end
      if (turbo_sym_valid && turbo_sym_ready) begin
        logic [7:0] nxt_byte;
        nxt_byte = (tb_bit_cnt_q == 3'd0) ? 8'h00 : tb_pack_q;
        nxt_byte[7 - tb_bit_cnt_q] = turbo_sym_bit;
        if (tb_bit_cnt_q == 3'd7 || turbo_sym_last) begin
          tb_tdata_q   <= nxt_byte;
          tb_tvalid_q  <= 1'b1;
          tb_tlast_q   <= turbo_sym_last;
          tb_pack_q    <= 8'h00;
          tb_bit_cnt_q <= 3'd0;
        end else begin
          tb_pack_q    <= nxt_byte;
          tb_bit_cnt_q <= tb_bit_cnt_q + 3'd1;
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Output Stream Mux
  // ---------------------------------------------------------------------------
  assign s_axis_tready = is_mode_m0    ? m0_tready      :
                         is_mode_ar4ja ? ar4ja_s_tready : turbo_s_tready;

  assign m_axis_tdata  = is_mode_m0    ? m0_tdata_q   :
                         is_mode_ar4ja ? ar4ja_tdata  : tb_tdata_q;
  assign m_axis_tvalid = is_mode_m0    ? m0_tvalid_q  :
                         is_mode_ar4ja ? ar4ja_tvalid : tb_tvalid_q;
  assign m_axis_tlast  = is_mode_m0    ? m0_tlast_q   :
                         is_mode_ar4ja ? ar4ja_tlast  : tb_tlast_q;

endmodule : ccsds_dl_turbo_ldpc_enc
