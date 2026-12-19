//=============================================================================
// File Name   : ccsds_sdls_engine.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : CCSDS 355.0-B-2 (Space Data Link Security Protocol),
//               CCSDS 355.1-B-1 (SDLS Extended Procedures), NIST FIPS-197
//               (AES-128 & AES-256), & NIST SP 800-38D (AES-128/256-GCM)
// Description : Inline Synthesizable Space Data Link Security (SDLS) Engine:
//                 - Independent Uplink Rx (clk / rst_n) and Downlink Tx
//                   (clk_tx / rst_tx_n) clock domains with zero shared mutable
//                   state (Fix P0-4)
//                 - 64-Entry Security Association (SA) Sequence Table inferred
//                   as distributed LUTRAM (`sa_seq_ram`) with a 64-bit
//                   reset-clean validity bitmap (`sa_init_bm_q`) and (39,32)
//                   Hsiao SECDED ECC with single-bit scrub & double-bit abort
//                 - Phase 3 Per-SA 256-Bit Key Tables (`sa_key_ram` on clk and
//                   `tx_sa_key_ram` on clk_tx), 100% device-agnostic
//                   synchronous-read RAMs with per-SA AES-128 / AES-256 select
//                   and fallback to `master_key_cfg` / `sdls_aes256_cfg`
//                 - 32-bit Monotonic Anti-Replay Sequence Number Validator
//                 - Iterative 1-Round-Per-Clock Synthesizable NIST FIPS-197
//                   AES-128 (10 rounds) & AES-256 (14 rounds) Engine sharing a
//                   single 20-S-Box datapath (16 state + 4 key schedule)
//                 - Full NIST SP 800-38D / CCSDS 355.0-B-2 AES-128/256-GCM
//                   Mode (`sdls_gcm_mode_cfg = 1'b1`):
//                   * Reuses the single `aes_step_round_ext` instance across 3
//                     phases (H = AES_K(0^128), E_K(J0), E_K(J_ctr))
//                   * Dual Header/IV Wire Modes:
//                     - Legacy (`sdls_std_iv_mode_cfg = 0`): 6-byte Security
//                       Header `{SPI[15:0], Seq[31:0]}`, len(A) = 48 bits
//                     - CCSDS 355.0-B-2 Standard (`sdls_std_iv_mode_cfg = 1`):
//                       14-byte Security Header `{SPI[15:0], IV[95:0]}` with
//                       wire-carried 96-bit IV, J0 = {IV[95:0], 32'h0000_0001},
//                       AAD = {SPI[15:0], IV[95:0], 16'd0}, len(A) = 112 bits
//                   * True GF(2^128) GHASH modulo 1 + x + x^2 + x^7 + x^128
//                     via a 4-bit/clk step function (14-round AES-256 runs in
//                     parallel inside the 32-cycle GHASH window with 0 extra
//                     block latency)
//                   * 16-Byte Lookahead Tag Stripper on Uplink Rx & 16-Byte
//                     128-bit GCM Tag Appender on Downlink Tx (100% bit-exact
//                     against Python `cryptography.hazmat...AESGCM`)
//                 - Two-Phase COP-1 FARM-1 Commit Handshake & Audit R3-1
//                   Type-BC Control Frame Exemption (CCSDS 355.0-B-2 3.3.2.3)
//=============================================================================
`timescale 1ns / 1ps

module ccsds_sdls_engine
  import ccsds_pkg::*;
#(
  parameter int unsigned NUM_SAS         = 64,
  parameter bit          SYNC_TX_CFG_CDC = 1'b0
) (
  input  logic         clk,
  input  logic         rst_n,
  input  logic         clk_tx,
  input  logic         rst_tx_n,

  // Global Configuration
  input  logic         sdls_en_cfg,
  input  logic         sdls_gcm_mode_cfg,
  input  logic         bc_require_sdls_cfg,
  input  logic [15:0]  tx_default_spi_cfg,
  input  logic [255:0] master_key_cfg,
  // Phase 3 Standards-Compliant SDLS Configuration (default-0 for backward compatibility)
  input  logic         sdls_aes256_cfg      = 1'b0,
  input  logic         sdls_std_iv_mode_cfg = 1'b0,
  input  logic [63:0]  tx_iv_prefix_cfg     = 64'd0,

  // SA Table Provisioning Port (clk domain)
  input  logic         sa_wr_en,
  input  logic [5:0]   sa_wr_addr,
  input  logic [15:0]  sa_wr_spi,
  input  logic [31:0]  sa_wr_seq_low,
  output logic [31:0]  sa_rd_seq_out,
  // Phase 3 Per-SA 256-Bit Key Provisioning (RX clk domain & TX clk_tx domain, default-0)
  input  logic         sa_key_wr_en         = 1'b0,
  input  logic [255:0] sa_wr_key            = 256'd0,
  input  logic         sa_wr_aes256         = 1'b0,
  input  logic         tx_sa_key_wr_en      = 1'b0,
  input  logic [5:0]   tx_sa_wr_addr        = 6'd0,
  input  logic [255:0] tx_sa_wr_key         = 256'd0,
  input  logic         tx_sa_wr_aes256      = 1'b0,

  // Uplink Rx Stream (clk domain: From TC/USLP Deframer -> To Packet Reassembler)
  input  logic         s_axis_rx_tvalid,
  output logic         s_axis_rx_tready,
  input  logic [7:0]   s_axis_rx_tdata,
  input  logic         s_axis_rx_tlast,
  input  logic         rx_frame_is_type_bc,
  input  logic         rx_abort_in          = 1'b0,

  output logic         m_axis_rx_tvalid,
  input  logic         m_axis_rx_tready,
  output logic [7:0]   m_axis_rx_tdata,
  output logic         m_axis_rx_tlast,

  // Two-Phase Commit / Rollback Handshake to FARM-1 & HCPD (clk domain)
  output logic         sdls_auth_done_pulse,
  output logic         sdls_auth_ok,
  output logic [15:0]  rx_active_spi_out,
  output logic [3:0]   rx_state_dbg_out,
  output logic         sa_secded_single_err_pulse,
  output logic         sa_secded_double_err_pulse,

  // Downlink Tx Stream (clk_tx domain: From VC Arbiter -> To TM/AOS/USLP Framer)
  input  logic         s_axis_tx_tvalid,
  output logic         s_axis_tx_tready,
  input  logic [7:0]   s_axis_tx_tdata,
  input  logic         s_axis_tx_tlast,

  output logic         m_axis_tx_tvalid,
  input  logic         m_axis_tx_tready,
  output logic [7:0]   m_axis_tx_tdata,
  output logic         m_axis_tx_tlast
);

  // ---------------------------------------------------------------------------
  // 1. (39,32) Hsiao SECDED Encoder for 64-Entry Security Association RAM
  // ---------------------------------------------------------------------------
  function automatic logic [6:0] calc_ecc39(input logic [31:0] d);
    logic [6:0] p;
    begin
      p[0] = ^(d & 32'h56AA_AD5B);
      p[1] = ^(d & 32'h9B33_366D);
      p[2] = ^(d & 32'hE3C3_C78E);
      p[3] = ^(d & 32'h03FC_07F0);
      p[4] = ^(d & 32'h03FF_F800);
      p[5] = ^(d & 32'hFC00_0000);
      p[6] = ^{d, p[5:0]};
      return p;
    end
  endfunction

  // ---------------------------------------------------------------------------
  // 2. Synthesizable NIST FIPS-197 AES-128 / AES-256 Round & GF(2^128) GHASH
  // ---------------------------------------------------------------------------
  localparam logic [7:0] AES_SBOX [0:255] = '{
    8'h63, 8'h7c, 8'h77, 8'h7b, 8'hf2, 8'h6b, 8'h6f, 8'hc5, 8'h30, 8'h01, 8'h67, 8'h2b, 8'hfe, 8'hd7, 8'hab, 8'h76,
    8'hca, 8'h82, 8'hc9, 8'h7d, 8'hfa, 8'h59, 8'h47, 8'hf0, 8'had, 8'hd4, 8'ha2, 8'haf, 8'h9c, 8'ha4, 8'h72, 8'hc0,
    8'hb7, 8'hfd, 8'h93, 8'h26, 8'h36, 8'h3f, 8'hf7, 8'hcc, 8'h34, 8'ha5, 8'he5, 8'hf1, 8'h71, 8'hd8, 8'h31, 8'h15,
    8'h04, 8'hc7, 8'h23, 8'hc3, 8'h18, 8'h96, 8'h05, 8'h9a, 8'h07, 8'h12, 8'h80, 8'he2, 8'heb, 8'h27, 8'hb2, 8'h75,
    8'h09, 8'h83, 8'h2c, 8'h1a, 8'h1b, 8'h6e, 8'h5a, 8'ha0, 8'h52, 8'h3b, 8'hd6, 8'hb3, 8'h29, 8'he3, 8'h2f, 8'h84,
    8'h53, 8'hd1, 8'h00, 8'hed, 8'h20, 8'hfc, 8'hb1, 8'h5b, 8'h6a, 8'hcb, 8'hbe, 8'h39, 8'h4a, 8'h4c, 8'h58, 8'hcf,
    8'hd0, 8'hef, 8'haa, 8'hfb, 8'h43, 8'h4d, 8'h33, 8'h85, 8'h45, 8'hf9, 8'h02, 8'h7f, 8'h50, 8'h3c, 8'h9f, 8'ha8,
    8'h51, 8'ha3, 8'h40, 8'h8f, 8'h92, 8'h9d, 8'h38, 8'hf5, 8'hbc, 8'hb6, 8'hda, 8'h21, 8'h10, 8'hff, 8'hf3, 8'hd2,
    8'hcd, 8'h0c, 8'h13, 8'hec, 8'h5f, 8'h97, 8'h44, 8'h17, 8'hc4, 8'ha7, 8'h7e, 8'h3d, 8'h64, 8'h5d, 8'h19, 8'h73,
    8'h60, 8'h81, 8'h4f, 8'hdc, 8'h22, 8'h2a, 8'h90, 8'h88, 8'h46, 8'hee, 8'hb8, 8'h14, 8'hde, 8'h5e, 8'h0b, 8'hdb,
    8'he0, 8'h32, 8'h3a, 8'h0a, 8'h49, 8'h06, 8'h24, 8'h5c, 8'hc2, 8'hd3, 8'hac, 8'h62, 8'h91, 8'h95, 8'he4, 8'h79,
    8'he7, 8'hc8, 8'h37, 8'h6d, 8'h8d, 8'hd5, 8'h4e, 8'ha9, 8'h6c, 8'h56, 8'hf4, 8'hea, 8'h65, 8'h7a, 8'hae, 8'h08,
    8'hba, 8'h78, 8'h25, 8'h2e, 8'h1c, 8'ha6, 8'hb4, 8'hc6, 8'he8, 8'hdd, 8'h74, 8'h1f, 8'h4b, 8'hbd, 8'h8b, 8'h8a,
    8'h70, 8'h3e, 8'hb5, 8'h66, 8'h48, 8'h03, 8'hf6, 8'h0e, 8'h61, 8'h35, 8'h57, 8'hb9, 8'h86, 8'hc1, 8'h1d, 8'h9e,
    8'he1, 8'hf8, 8'h98, 8'h11, 8'h69, 8'hd9, 8'h8e, 8'h94, 8'h9b, 8'h1e, 8'h87, 8'he9, 8'hce, 8'h55, 8'h28, 8'hdf,
    8'h8c, 8'ha1, 8'h89, 8'h0d, 8'hbf, 8'he6, 8'h42, 8'h68, 8'h41, 8'h99, 8'h2d, 8'h0f, 8'hb0, 8'h54, 8'hbb, 8'h16
  };

  localparam logic [7:0] AES_RCON [1:10] = '{
    8'h01, 8'h02, 8'h04, 8'h08, 8'h10, 8'h20, 8'h40, 8'h80, 8'h1B, 8'h36
  };

  function automatic logic [7:0] aes_xtime(input logic [7:0] b);
    return {b[6:0], 1'b0} ^ (b[7] ? 8'h1B : 8'h00);
  endfunction

  function automatic logic [31:0] aes_mix_col(input logic [31:0] col);
    logic [7:0] s0, s1, s2, s3;
    logic [7:0] m0, m1, m2, m3;
    begin
      s0 = col[31:24];
      s1 = col[23:16];
      s2 = col[15:8];
      s3 = col[7:0];
      m0 = aes_xtime(s0 ^ s1) ^ s1 ^ s2 ^ s3;
      m1 = aes_xtime(s1 ^ s2) ^ s2 ^ s3 ^ s0;
      m2 = aes_xtime(s2 ^ s3) ^ s3 ^ s0 ^ s1;
      m3 = aes_xtime(s3 ^ s0) ^ s0 ^ s1 ^ s2;
      return {m0, m1, m2, m3};
    end
  endfunction

  // Single registered FIPS-197 AES-128 (10 rounds) / AES-256 (14 rounds) step.
  // Round 0 AddRoundKey is applied on load:
  //   - AES-128: state_0 = P ^ K[127:0],   rk_prev = 0,          rk_curr = K[127:0]
  //   - AES-256: state_0 = P ^ K[255:128], rk_prev = K[255:128], rk_curr = K[127:0]
  function automatic void aes_step_round_ext(
    input  logic [127:0] state_in,
    input  logic [127:0] rk_prev_in,
    input  logic [127:0] rk_curr_in,
    input  logic [3:0]   round_idx,
    input  logic         aes256_en,
    output logic [127:0] state_out,
    output logic [127:0] rk_prev_out,
    output logic [127:0] rk_curr_out
  );
    logic [7:0]   sb [0:15];
    logic [31:0]  sr_c0, sr_c1, sr_c2, sr_c3;
    logic [31:0]  mc_c0, mc_c1, mc_c2, mc_c3;
    logic [3:0]   final_round;
    logic [3:0]   rcon_idx;
    logic [7:0]   rcon_val;
    logic [31:0]  w0, w1, w2, w3, t_word, g_word, nw0, nw1, nw2, nw3;
    logic [127:0] round_key;
    begin
      // 1. SubBytes
      for (int i = 0; i < 16; i++) begin
        sb[i] = AES_SBOX[state_in[(15 - i)*8 +: 8]];
      end

      // 2. ShiftRows (column-major state matrix)
      sr_c0 = {sb[0],  sb[5],  sb[10], sb[15]};
      sr_c1 = {sb[4],  sb[9],  sb[14], sb[3]};
      sr_c2 = {sb[8],  sb[13], sb[2],  sb[7]};
      sr_c3 = {sb[12], sb[1],  sb[6],  sb[11]};

      // 3. MixColumns (omitted on final round 10 or 14 per FIPS-197 Sec 5.1)
      final_round = aes256_en ? 4'd14 : 4'd10;
      if (round_idx == final_round) begin
        mc_c0 = sr_c0;
        mc_c1 = sr_c1;
        mc_c2 = sr_c2;
        mc_c3 = sr_c3;
      end else begin
        mc_c0 = aes_mix_col(sr_c0);
        mc_c1 = aes_mix_col(sr_c1);
        mc_c2 = aes_mix_col(sr_c2);
        mc_c3 = aes_mix_col(sr_c3);
      end

      // 4. Key Schedule Expansion (4 shared S-Boxes for AES-128 & AES-256)
      rcon_idx = aes256_en ? {1'b0, round_idx[3:1]} : round_idx;
      rcon_val = (rcon_idx >= 4'd1 && rcon_idx <= 4'd10) ? AES_RCON[rcon_idx] : 8'h00;

      if (!aes256_en) begin
        w0     = rk_curr_in[127:96];
        w1     = rk_curr_in[95:64];
        w2     = rk_curr_in[63:32];
        w3     = rk_curr_in[31:0];
        t_word = w3;
        g_word = {AES_SBOX[t_word[23:16]] ^ rcon_val,
                  AES_SBOX[t_word[15:8]],
                  AES_SBOX[t_word[7:0]],
                  AES_SBOX[t_word[31:24]]};
        nw0         = w0 ^ g_word;
        nw1         = w1 ^ nw0;
        nw2         = w2 ^ nw1;
        nw3         = w3 ^ nw2;
        round_key   = {nw0, nw1, nw2, nw3};
        rk_prev_out = rk_curr_in;
        rk_curr_out = round_key;
      end else if (round_idx == 4'd1) begin
        // AES-256 Round 1 uses W[4..7] already stored in rk_curr_in
        round_key   = rk_curr_in;
        rk_prev_out = rk_prev_in;
        rk_curr_out = rk_curr_in;
      end else begin
        w0     = rk_prev_in[127:96];
        w1     = rk_prev_in[95:64];
        w2     = rk_prev_in[63:32];
        w3     = rk_prev_in[31:0];
        t_word = rk_curr_in[31:0];
        if (!round_idx[0]) begin
          // Even rounds (2,4,6,8,10,12,14): RotWord + SubWord + Rcon[r/2]
          g_word = {AES_SBOX[t_word[23:16]] ^ rcon_val,
                    AES_SBOX[t_word[15:8]],
                    AES_SBOX[t_word[7:0]],
                    AES_SBOX[t_word[31:24]]};
        end else begin
          // Odd rounds (3,5,7,9,11,13): SubWord only (FIPS-197 Sec 5.2, i mod 8 == 4)
          g_word = {AES_SBOX[t_word[31:24]],
                    AES_SBOX[t_word[23:16]],
                    AES_SBOX[t_word[15:8]],
                    AES_SBOX[t_word[7:0]]};
        end
        nw0         = w0 ^ g_word;
        nw1         = w1 ^ nw0;
        nw2         = w2 ^ nw1;
        nw3         = w3 ^ nw2;
        round_key   = {nw0, nw1, nw2, nw3};
        rk_prev_out = rk_curr_in;
        rk_curr_out = round_key;
      end

      state_out = {mc_c0, mc_c1, mc_c2, mc_c3} ^ round_key;
    end
  endfunction

  function automatic logic [127:0] aes_init_state(
    input logic [127:0] plain_blk,
    input logic [255:0] key256,
    input logic         aes256_en
  );
    return plain_blk ^ (aes256_en ? key256[255:128] : key256[127:0]);
  endfunction

  // Counter block formatter:
  //   - std_iv_mode=1 (CCSDS 355.0-B-2): {IV[95:0], 16'h0000, blk_idx}
  //   - std_iv_mode=0 (Legacy):          {16'hCC5D, spi, seq_num, 48'h5344_4C53_0000, blk_idx}
  function automatic logic [127:0] format_aes_ctr_block_ext(
    input logic        std_iv_mode,
    input logic [15:0] spi,
    input logic [63:0] iv_hi64,
    input logic [31:0] seq_num,
    input logic [15:0] blk_idx
  );
    if (std_iv_mode) begin
      return {iv_hi64, seq_num, 16'h0000, blk_idx};
    end else begin
      return {16'hCC5D, spi, seq_num, 48'h5344_4C53_0000, blk_idx};
    end
  endfunction

  // NIST SP 800-38D GF(2^128) GHASH 4-bit/clock iterative step function
  // Modulo polynomial: 1 + alpha + alpha^2 + alpha^7 + alpha^128 (`R = 128'hE100...0`)
  function automatic void ghash_step_4bit(
    input  logic [127:0] z_in,
    input  logic [127:0] v_in,
    input  logic [3:0]   x_top4,
    output logic [127:0] z_out,
    output logic [127:0] v_out
  );
    logic [127:0] z_tmp;
    logic [127:0] v_tmp;
    begin
      z_tmp = z_in;
      v_tmp = v_in;
      for (int b = 3; b >= 0; b--) begin
        if (x_top4[b]) begin
          z_tmp = z_tmp ^ v_tmp;
        end
        if (v_tmp[0]) begin
          v_tmp = {1'b0, v_tmp[127:1]} ^ 128'hE1000000_00000000_00000000_00000000;
        end else begin
          v_tmp = {1'b0, v_tmp[127:1]};
        end
      end
      z_out = z_tmp;
      v_out = v_tmp;
    end
  endfunction

  // Dedicated Distributed LUTRAM for 64-Entry Security Association Sequence Table
  (* ram_style = "distributed" *) logic [38:0] sa_seq_ram [0:NUM_SAS-1];
  (* ram_style = "distributed" *) logic [15:0] sa_spi_ram [0:NUM_SAS-1];
  logic [NUM_SAS-1:0] sa_init_bm_q;
  logic               sa_seq_wr_en;
  logic [5:0]         sa_seq_wr_addr;
  logic [38:0]        sa_seq_wr_data;
  logic               sa_commit_seq_en;

  // Device-Agnostic Synchronous-Read 64-Entry Per-SA 256-Bit Key RAM (RX clk domain)
  logic [255:0]       sa_key_ram [0:NUM_SAS-1];
  logic [255:0]       rx_sa_key_rd_q;
  logic [NUM_SAS-1:0] sa_key_valid_bm_q;
  logic [NUM_SAS-1:0] sa_aes256_bm_q;

  // ---------------------------------------------------------------------------
  // 3. Uplink Rx SDLS Decryptor & 1B/16B Lookahead MAC/GCM Tag Stripper (clk)
  // ---------------------------------------------------------------------------
  typedef enum logic [3:0] {
    RX_SDLS_IDLE          = 4'd0,
    RX_SDLS_BYPASS        = 4'd1,
    RX_SDLS_HDR           = 4'd2,
    RX_SDLS_AES_WAIT      = 4'd3,
    RX_SDLS_GHASH_AAD     = 4'd4,
    RX_SDLS_BODY          = 4'd5,
    RX_SDLS_GCM_BLK_GHASH = 4'd6,
    RX_SDLS_GCM_LEN_INIT  = 4'd7,
    RX_SDLS_GCM_LEN_GHASH = 4'd8
  } rx_sdls_state_e;

  rx_sdls_state_e rx_state_q;
  logic [3:0]     rx_hdr_idx_q;
  logic [15:0]    rx_spi_q;
  logic [63:0]    rx_iv_hi_q;
  logic [31:0]    rx_seq_q;
  logic [15:0]    rx_byte_idx_q;
  logic [7:0]     rx_running_tag_q;
  logic [7:0]     rx_prev_pt_q;
  logic           rx_prev_valid_q;
  logic           rx_replay_ok_q;
  logic [255:0]   rx_active_key_q;
  logic           rx_active_aes256_q;
  logic [1:0]     rx_aes_phase_q; // 0: H=AES(0), 1: E_K(J0), 2: E_K(J_ctr)
  logic [127:0]   rx_aes_state_q;
  logic [127:0]   rx_aes_rk_prev_q;
  logic [127:0]   rx_aes_rk_curr_q;
  logic [3:0]     rx_aes_round_q;
  logic [127:0]   rx_ks_block_q;

  // AES-128/256-GCM Uplink Rx state
  logic [127:0]   rx_ghash_h_q;
  logic [127:0]   rx_ek_j0_q;
  logic [127:0]   rx_ghash_y_q;
  logic [127:0]   rx_ghash_x_q;
  logic [127:0]   rx_ghash_v_q;
  logic [127:0]   rx_ct_blk_q;
  logic [4:0]     rx_ghash_step_q;
  logic [63:0]    rx_cipher_bits_q;
  logic [127:0]   rx_raw_win_q;
  logic [4:0]     rx_win_cnt_q;
  logic [127:0]   rx_rcvd_tag128_q;

  logic [3:0]     rx_final_round;
  assign rx_final_round    = rx_active_aes256_q ? 4'd14 : 4'd10;

  assign sa_rd_seq_out     = sa_init_bm_q[sa_wr_addr] ? sa_seq_ram[sa_wr_addr][31:0] : 32'd0;
  assign rx_active_spi_out = rx_spi_q;
  assign rx_state_dbg_out  = rx_state_q;
  assign s_axis_rx_tready  = m_axis_rx_tready &&
                             (rx_state_q != RX_SDLS_AES_WAIT) &&
                             (rx_state_q != RX_SDLS_GHASH_AAD) &&
                             (rx_state_q != RX_SDLS_GCM_BLK_GHASH) &&
                             (rx_state_q != RX_SDLS_GCM_LEN_INIT) &&
                             (rx_state_q != RX_SDLS_GCM_LEN_GHASH);

  always_comb begin
    sa_commit_seq_en = 1'b0;
    if (rx_state_q == RX_SDLS_BODY && s_axis_rx_tvalid && s_axis_rx_tready &&
        !sdls_gcm_mode_cfg && s_axis_rx_tlast) begin
      sa_commit_seq_en = (s_axis_rx_tdata == rx_running_tag_q) && rx_replay_ok_q;
    end else if (rx_state_q == RX_SDLS_GCM_LEN_GHASH && (rx_ghash_step_q == 5'd31) && m_axis_rx_tready) begin
      logic [127:0] nxt_z_c, nxt_v_c;
      ghash_step_4bit(rx_ghash_y_q, rx_ghash_v_q, rx_ghash_x_q[127:124], nxt_z_c, nxt_v_c);
      sa_commit_seq_en = ((nxt_z_c ^ rx_ek_j0_q) == rx_rcvd_tag128_q) && rx_replay_ok_q;
    end

    sa_seq_wr_en   = sa_wr_en || sa_commit_seq_en;
    sa_seq_wr_addr = sa_wr_en ? sa_wr_addr : rx_spi_q[5:0];
    sa_seq_wr_data = sa_wr_en ? {calc_ecc39(sa_wr_seq_low), sa_wr_seq_low}
                              : {calc_ecc39(rx_seq_q + 32'd1), rx_seq_q + 32'd1};
  end

  // Dedicated Synchronous RAM Inference Blocks (Zero Async-Clear Flip-Flops)
  always_ff @(posedge clk) begin
    if (sa_wr_en) begin
      sa_spi_ram[sa_wr_addr] <= sa_wr_spi;
    end
    if (sa_seq_wr_en) begin
      sa_seq_ram[sa_seq_wr_addr] <= sa_seq_wr_data;
    end
    if (sa_key_wr_en) begin
      sa_key_ram[sa_wr_addr] <= sa_wr_key;
    end
    rx_sa_key_rd_q <= sa_key_ram[rx_spi_q[5:0]];
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sa_init_bm_q               <= '0;
      sa_key_valid_bm_q          <= '0;
      sa_aes256_bm_q             <= '0;
      rx_state_q                 <= RX_SDLS_IDLE;
      rx_hdr_idx_q               <= 4'd0;
      rx_spi_q                   <= 16'd0;
      rx_iv_hi_q                 <= 64'd0;
      rx_seq_q                   <= 32'd0;
      rx_byte_idx_q              <= 16'd0;
      rx_running_tag_q           <= 8'd0;
      rx_prev_pt_q               <= 8'd0;
      rx_prev_valid_q            <= 1'b0;
      rx_replay_ok_q             <= 1'b0;
      rx_active_key_q            <= 256'd0;
      rx_active_aes256_q         <= 1'b0;
      rx_aes_phase_q             <= 2'd0;
      rx_aes_state_q             <= 128'd0;
      rx_aes_rk_prev_q           <= 128'd0;
      rx_aes_rk_curr_q           <= 128'd0;
      rx_aes_round_q             <= 4'd0;
      rx_ks_block_q              <= 128'd0;
      rx_ghash_h_q               <= 128'd0;
      rx_ek_j0_q                 <= 128'd0;
      rx_ghash_y_q               <= 128'd0;
      rx_ghash_x_q               <= 128'd0;
      rx_ghash_v_q               <= 128'd0;
      rx_ct_blk_q                <= 128'd0;
      rx_ghash_step_q            <= 5'd0;
      rx_cipher_bits_q           <= 64'd0;
      rx_raw_win_q               <= 128'd0;
      rx_win_cnt_q               <= 5'd0;
      rx_rcvd_tag128_q           <= 128'd0;
      m_axis_rx_tvalid           <= 1'b0;
      m_axis_rx_tdata            <= 8'd0;
      m_axis_rx_tlast            <= 1'b0;
      sdls_auth_done_pulse       <= 1'b0;
      sdls_auth_ok               <= 1'b0;
      sa_secded_single_err_pulse <= 1'b0;
      sa_secded_double_err_pulse <= 1'b0;
    end else begin
      sdls_auth_done_pulse       <= 1'b0;
      sa_secded_single_err_pulse <= 1'b0;
      sa_secded_double_err_pulse <= 1'b0;
      if (m_axis_rx_tready) begin
        m_axis_rx_tvalid <= 1'b0;
        m_axis_rx_tlast  <= 1'b0;
      end

      if (sa_seq_wr_en) begin
        sa_init_bm_q[sa_seq_wr_addr] <= 1'b1;
      end
      if (sa_key_wr_en) begin
        sa_key_valid_bm_q[sa_wr_addr] <= 1'b1;
        sa_aes256_bm_q[sa_wr_addr]    <= sa_wr_aes256;
      end

      if (rx_abort_in) begin
        rx_state_q       <= RX_SDLS_IDLE;
        rx_prev_valid_q  <= 1'b0;
        rx_win_cnt_q     <= 5'd0;
        rx_hdr_idx_q     <= 4'd0;
      end else case (rx_state_q)
        RX_SDLS_IDLE: begin
          if (s_axis_rx_tvalid && s_axis_rx_tready) begin
            if (!sdls_en_cfg || (rx_frame_is_type_bc && !bc_require_sdls_cfg)) begin
              m_axis_rx_tvalid <= 1'b1;
              m_axis_rx_tdata  <= s_axis_rx_tdata;
              m_axis_rx_tlast  <= s_axis_rx_tlast;
              if (s_axis_rx_tlast) begin
                sdls_auth_done_pulse <= 1'b1;
                sdls_auth_ok         <= 1'b1;
              end else begin
                rx_state_q <= RX_SDLS_BYPASS;
              end
            end else begin
              rx_spi_q[15:8]   <= s_axis_rx_tdata;
              rx_hdr_idx_q     <= 4'd1;
              rx_win_cnt_q     <= 5'd0;
              rx_cipher_bits_q <= 64'd0;
              rx_state_q       <= RX_SDLS_HDR;
            end
          end
        end

        RX_SDLS_BYPASS: begin
          if (s_axis_rx_tvalid && s_axis_rx_tready) begin
            m_axis_rx_tvalid <= 1'b1;
            m_axis_rx_tdata  <= s_axis_rx_tdata;
            m_axis_rx_tlast  <= s_axis_rx_tlast;
            if (s_axis_rx_tlast) begin
              sdls_auth_done_pulse <= 1'b1;
              sdls_auth_ok         <= 1'b1;
              rx_state_q           <= RX_SDLS_IDLE;
            end
          end
        end

        RX_SDLS_HDR: begin
          if (s_axis_rx_tvalid && s_axis_rx_tready) begin
            if (s_axis_rx_tlast) begin
              sdls_auth_done_pulse <= 1'b1;
              sdls_auth_ok         <= 1'b0;
              rx_state_q           <= RX_SDLS_IDLE;
            end else begin
              logic last_hdr_byte;
              last_hdr_byte = sdls_std_iv_mode_cfg ? (rx_hdr_idx_q == 4'd13) : (rx_hdr_idx_q == 4'd5);
              if (!sdls_std_iv_mode_cfg) begin
                case (rx_hdr_idx_q)
                  4'd1: rx_spi_q[7:0]   <= s_axis_rx_tdata;
                  4'd2: rx_seq_q[31:24] <= s_axis_rx_tdata;
                  4'd3: rx_seq_q[23:16] <= s_axis_rx_tdata;
                  4'd4: rx_seq_q[15:8]  <= s_axis_rx_tdata;
                  default: ;
                endcase
              end else begin
                case (rx_hdr_idx_q)
                  4'd1:  rx_spi_q[7:0]     <= s_axis_rx_tdata;
                  4'd2:  rx_iv_hi_q[63:56] <= s_axis_rx_tdata;
                  4'd3:  rx_iv_hi_q[55:48] <= s_axis_rx_tdata;
                  4'd4:  rx_iv_hi_q[47:40] <= s_axis_rx_tdata;
                  4'd5:  rx_iv_hi_q[39:32] <= s_axis_rx_tdata;
                  4'd6:  rx_iv_hi_q[31:24] <= s_axis_rx_tdata;
                  4'd7:  rx_iv_hi_q[23:16] <= s_axis_rx_tdata;
                  4'd8:  rx_iv_hi_q[15:8]  <= s_axis_rx_tdata;
                  4'd9:  rx_iv_hi_q[7:0]   <= s_axis_rx_tdata;
                  4'd10: rx_seq_q[31:24]   <= s_axis_rx_tdata;
                  4'd11: rx_seq_q[23:16]   <= s_axis_rx_tdata;
                  4'd12: rx_seq_q[15:8]    <= s_axis_rx_tdata;
                  default: ;
                endcase
              end

              if (last_hdr_byte) begin
                logic [31:0]  full_seq;
                logic [38:0]  raw_sa;
                logic [6:0]   re_ecc;
                logic [5:0]   syn;
                logic         overall_p;
                logic [255:0] eff_key;
                logic         eff_aes256;
                logic [127:0] init_blk;
                full_seq  = {rx_seq_q[31:8], s_axis_rx_tdata};
                rx_seq_q  <= full_seq;
                raw_sa    = sa_init_bm_q[rx_spi_q[5:0]] ? sa_seq_ram[rx_spi_q[5:0]]
                                                        : {calc_ecc39(32'd0), 32'd0};
                re_ecc    = calc_ecc39(raw_sa[31:0]);
                syn       = raw_sa[37:32] ^ re_ecc[5:0];
                overall_p = ^raw_sa;
                if (syn != 6'd0 && !overall_p) begin
                  sa_secded_double_err_pulse <= 1'b1;
                  rx_replay_ok_q             <= 1'b0;
                end else begin
                  if (syn != 6'd0 || overall_p) begin
                    sa_secded_single_err_pulse <= 1'b1;
                  end
                  rx_replay_ok_q <= (full_seq >= raw_sa[31:0]);
                end
                eff_key            = sa_key_valid_bm_q[rx_spi_q[5:0]] ? rx_sa_key_rd_q : master_key_cfg;
                eff_aes256         = sa_key_valid_bm_q[rx_spi_q[5:0]] ? sa_aes256_bm_q[rx_spi_q[5:0]] : sdls_aes256_cfg;
                rx_active_key_q    <= eff_key;
                rx_active_aes256_q <= eff_aes256;
                rx_byte_idx_q      <= 16'd0;
                rx_running_tag_q   <= rx_spi_q[15:8] ^ rx_spi_q[7:0] ^ full_seq[7:0] ^ 8'h5A;
                rx_prev_valid_q    <= 1'b0;
                rx_win_cnt_q       <= 5'd0;
                rx_cipher_bits_q   <= 64'd0;
                if (sdls_gcm_mode_cfg) begin
                  rx_aes_phase_q <= 2'd0;
                  init_blk        = 128'd0;
                end else begin
                  rx_aes_phase_q <= 2'd2;
                  init_blk        = format_aes_ctr_block_ext(sdls_std_iv_mode_cfg, rx_spi_q, rx_iv_hi_q, full_seq, 16'd0);
                end
                rx_aes_state_q   <= aes_init_state(init_blk, eff_key, eff_aes256);
                rx_aes_rk_prev_q <= eff_aes256 ? eff_key[255:128] : 128'd0;
                rx_aes_rk_curr_q <= eff_key[127:0];
                rx_aes_round_q   <= 4'd1;
                rx_state_q       <= RX_SDLS_AES_WAIT;
              end
              rx_hdr_idx_q <= rx_hdr_idx_q + 4'd1;
            end
          end
        end

        RX_SDLS_AES_WAIT: begin
          logic [127:0] nxt_st, nxt_rkp, nxt_rkc;
          aes_step_round_ext(rx_aes_state_q, rx_aes_rk_prev_q, rx_aes_rk_curr_q,
                             rx_aes_round_q, rx_active_aes256_q,
                             nxt_st, nxt_rkp, nxt_rkc);
          rx_aes_state_q   <= nxt_st;
          rx_aes_rk_prev_q <= nxt_rkp;
          rx_aes_rk_curr_q <= nxt_rkc;
          if (rx_aes_round_q == rx_final_round) begin
            if (sdls_gcm_mode_cfg && (rx_aes_phase_q == 2'd0)) begin
              logic [127:0] j0_blk;
              j0_blk           = format_aes_ctr_block_ext(sdls_std_iv_mode_cfg, rx_spi_q, rx_iv_hi_q, rx_seq_q, 16'd1);
              rx_ghash_h_q     <= nxt_st;
              rx_aes_phase_q   <= 2'd1;
              rx_aes_state_q   <= aes_init_state(j0_blk, rx_active_key_q, rx_active_aes256_q);
              rx_aes_rk_prev_q <= rx_active_aes256_q ? rx_active_key_q[255:128] : 128'd0;
              rx_aes_rk_curr_q <= rx_active_key_q[127:0];
              rx_aes_round_q   <= 4'd1;
            end else if (sdls_gcm_mode_cfg && (rx_aes_phase_q == 2'd1)) begin
              logic [127:0] j2_blk;
              j2_blk           = format_aes_ctr_block_ext(sdls_std_iv_mode_cfg, rx_spi_q, rx_iv_hi_q, rx_seq_q, 16'd2);
              rx_ek_j0_q       <= nxt_st;
              rx_aes_phase_q   <= 2'd2;
              rx_aes_state_q   <= aes_init_state(j2_blk, rx_active_key_q, rx_active_aes256_q);
              rx_aes_rk_prev_q <= rx_active_aes256_q ? rx_active_key_q[255:128] : 128'd0;
              rx_aes_rk_curr_q <= rx_active_key_q[127:0];
              rx_aes_round_q   <= 4'd1;
            end else begin
              rx_ks_block_q <= nxt_st;
              if (sdls_gcm_mode_cfg && (rx_byte_idx_q == 16'd0)) begin
                rx_ghash_y_q    <= 128'd0;
                rx_ghash_x_q    <= sdls_std_iv_mode_cfg ? {rx_spi_q, rx_iv_hi_q, rx_seq_q, 16'd0}
                                                        : {rx_spi_q, rx_seq_q, 80'd0};
                rx_ghash_v_q    <= rx_ghash_h_q;
                rx_ghash_step_q <= 5'd0;
                rx_state_q      <= RX_SDLS_GHASH_AAD;
              end else begin
                rx_state_q <= RX_SDLS_BODY;
              end
            end
          end else begin
            rx_aes_round_q <= rx_aes_round_q + 4'd1;
          end
        end

        RX_SDLS_GHASH_AAD: begin
          logic [127:0] nxt_z, nxt_v;
          ghash_step_4bit(rx_ghash_y_q, rx_ghash_v_q, rx_ghash_x_q[127:124], nxt_z, nxt_v);
          rx_ghash_y_q <= nxt_z;
          rx_ghash_v_q <= nxt_v;
          rx_ghash_x_q <= {rx_ghash_x_q[123:0], 4'h0};
          if (rx_ghash_step_q == 5'd31) begin
            rx_ct_blk_q <= 128'd0;
            rx_state_q  <= RX_SDLS_BODY;
          end else begin
            rx_ghash_step_q <= rx_ghash_step_q + 5'd1;
          end
        end

        RX_SDLS_BODY: begin
          if (s_axis_rx_tvalid && s_axis_rx_tready) begin
            if (!sdls_gcm_mode_cfg) begin
              // Legacy 1-byte lookahead MAC mode
              if (s_axis_rx_tlast) begin
                logic tag_match;
                tag_match = (s_axis_rx_tdata == rx_running_tag_q) && rx_replay_ok_q;
                if (rx_prev_valid_q) begin
                  m_axis_rx_tvalid <= 1'b1;
                  m_axis_rx_tdata  <= rx_prev_pt_q;
                  m_axis_rx_tlast  <= 1'b1;
                end
                sdls_auth_done_pulse <= 1'b1;
                sdls_auth_ok         <= tag_match;
                rx_prev_valid_q      <= 1'b0;
                rx_state_q           <= RX_SDLS_IDLE;
              end else begin
                logic [7:0]  ks;
                logic [7:0]  pt;
                logic [15:0] nxt_idx;
                ks      = rx_ks_block_q[(15 - rx_byte_idx_q[3:0])*8 +: 8];
                pt      = s_axis_rx_tdata ^ ks;
                nxt_idx = rx_byte_idx_q + 16'd1;
                if (rx_prev_valid_q) begin
                  m_axis_rx_tvalid <= 1'b1;
                  m_axis_rx_tdata  <= rx_prev_pt_q;
                  m_axis_rx_tlast  <= 1'b0;
                end
                rx_prev_pt_q     <= pt;
                rx_prev_valid_q  <= 1'b1;
                rx_running_tag_q <= {rx_running_tag_q[6:0], rx_running_tag_q[7]} ^ pt ^ ks;
                rx_byte_idx_q    <= nxt_idx;
                if (rx_byte_idx_q[3:0] == 4'd15) begin
                  logic [127:0] ctr_blk;
                  ctr_blk          = format_aes_ctr_block_ext(sdls_std_iv_mode_cfg, rx_spi_q, rx_iv_hi_q, rx_seq_q, {4'd0, nxt_idx[15:4]});
                  rx_aes_state_q   <= aes_init_state(ctr_blk, rx_active_key_q, rx_active_aes256_q);
                  rx_aes_rk_prev_q <= rx_active_aes256_q ? rx_active_key_q[255:128] : 128'd0;
                  rx_aes_rk_curr_q <= rx_active_key_q[127:0];
                  rx_aes_round_q   <= 4'd1;
                  rx_state_q       <= RX_SDLS_AES_WAIT;
                end
              end
            end else begin
              // Full NIST SP 800-38D AES-128/256-GCM 16-byte lookahead mode
              if (rx_win_cnt_q < 5'd16) begin
                rx_raw_win_q <= {rx_raw_win_q[119:0], s_axis_rx_tdata};
                rx_win_cnt_q <= rx_win_cnt_q + 5'd1;
                if (s_axis_rx_tlast) begin
                  sdls_auth_done_pulse <= 1'b1;
                  sdls_auth_ok         <= 1'b0;
                  rx_state_q           <= RX_SDLS_IDLE;
                end
              end else begin
                logic [7:0]  c_byte;
                logic [7:0]  ks;
                logic [7:0]  pt;
                logic [15:0] nxt_idx;
                c_byte  = rx_raw_win_q[127:120];
                ks      = rx_ks_block_q[(15 - rx_byte_idx_q[3:0])*8 +: 8];
                pt      = c_byte ^ ks;
                nxt_idx = rx_byte_idx_q + 16'd1;

                rx_ct_blk_q[(15 - rx_byte_idx_q[3:0])*8 +: 8] <= c_byte;
                rx_cipher_bits_q <= rx_cipher_bits_q + 64'd8;
                rx_byte_idx_q    <= nxt_idx;

                if (!s_axis_rx_tlast) begin
                  rx_raw_win_q     <= {rx_raw_win_q[119:0], s_axis_rx_tdata};
                  m_axis_rx_tvalid <= 1'b1;
                  m_axis_rx_tdata  <= pt;
                  m_axis_rx_tlast  <= 1'b0;
                  if (rx_byte_idx_q[3:0] == 4'd15) begin
                    logic [127:0] full_ct_blk;
                    logic [127:0] ctr_blk;
                    full_ct_blk      = {rx_ct_blk_q[127:8], c_byte};
                    ctr_blk          = format_aes_ctr_block_ext(sdls_std_iv_mode_cfg, rx_spi_q, rx_iv_hi_q, rx_seq_q, {4'd0, nxt_idx[15:4]} + 16'd2);
                    rx_ghash_x_q     <= rx_ghash_y_q ^ full_ct_blk;
                    rx_ghash_y_q     <= 128'd0;
                    rx_ghash_v_q     <= rx_ghash_h_q;
                    rx_ghash_step_q  <= 5'd0;
                    rx_aes_state_q   <= aes_init_state(ctr_blk, rx_active_key_q, rx_active_aes256_q);
                    rx_aes_rk_prev_q <= rx_active_aes256_q ? rx_active_key_q[255:128] : 128'd0;
                    rx_aes_rk_curr_q <= rx_active_key_q[127:0];
                    rx_aes_round_q   <= 4'd1;
                    rx_state_q       <= RX_SDLS_GCM_BLK_GHASH;
                  end
                end else begin
                  logic [127:0] last_ct_blk;
                  last_ct_blk = 128'd0;
                  for (int k = 0; k < 16; k++) begin
                    if (k < rx_byte_idx_q[3:0]) begin
                      last_ct_blk[(15 - k)*8 +: 8] = rx_ct_blk_q[(15 - k)*8 +: 8];
                    end else if (k == rx_byte_idx_q[3:0]) begin
                      last_ct_blk[(15 - k)*8 +: 8] = c_byte;
                    end
                  end
                  rx_prev_pt_q     <= pt;
                  rx_prev_valid_q  <= 1'b1;
                  rx_rcvd_tag128_q <= {rx_raw_win_q[119:0], s_axis_rx_tdata};
                  rx_ghash_x_q     <= rx_ghash_y_q ^ last_ct_blk;
                  rx_ghash_y_q     <= 128'd0;
                  rx_ghash_v_q     <= rx_ghash_h_q;
                  rx_ghash_step_q  <= 5'd0;
                  rx_state_q       <= RX_SDLS_GCM_LEN_INIT;
                end
              end
            end
          end
        end

        RX_SDLS_GCM_BLK_GHASH: begin
          logic [127:0] nxt_z, nxt_v;
          ghash_step_4bit(rx_ghash_y_q, rx_ghash_v_q, rx_ghash_x_q[127:124], nxt_z, nxt_v);
          rx_ghash_y_q <= nxt_z;
          rx_ghash_v_q <= nxt_v;
          rx_ghash_x_q <= {rx_ghash_x_q[123:0], 4'h0};
          if (rx_aes_round_q <= rx_final_round) begin
            logic [127:0] nxt_st, nxt_rkp, nxt_rkc;
            aes_step_round_ext(rx_aes_state_q, rx_aes_rk_prev_q, rx_aes_rk_curr_q,
                               rx_aes_round_q, rx_active_aes256_q,
                               nxt_st, nxt_rkp, nxt_rkc);
            rx_aes_state_q   <= nxt_st;
            rx_aes_rk_prev_q <= nxt_rkp;
            rx_aes_rk_curr_q <= nxt_rkc;
            if (rx_aes_round_q == rx_final_round) begin
              rx_ks_block_q <= nxt_st;
            end
            rx_aes_round_q <= rx_aes_round_q + 4'd1;
          end
          if (rx_ghash_step_q == 5'd31) begin
            rx_ct_blk_q <= 128'd0;
            rx_state_q  <= RX_SDLS_BODY;
          end else begin
            rx_ghash_step_q <= rx_ghash_step_q + 5'd1;
          end
        end

        RX_SDLS_GCM_LEN_INIT: begin
          logic [127:0] nxt_z, nxt_v;
          ghash_step_4bit(rx_ghash_y_q, rx_ghash_v_q, rx_ghash_x_q[127:124], nxt_z, nxt_v);
          rx_ghash_y_q <= nxt_z;
          rx_ghash_v_q <= nxt_v;
          rx_ghash_x_q <= {rx_ghash_x_q[123:0], 4'h0};
          if (rx_ghash_step_q == 5'd31) begin
            rx_ghash_x_q    <= nxt_z ^ {(sdls_std_iv_mode_cfg ? 64'd112 : 64'd48), rx_cipher_bits_q};
            rx_ghash_y_q    <= 128'd0;
            rx_ghash_v_q    <= rx_ghash_h_q;
            rx_ghash_step_q <= 5'd0;
            rx_state_q      <= RX_SDLS_GCM_LEN_GHASH;
          end else begin
            rx_ghash_step_q <= rx_ghash_step_q + 5'd1;
          end
        end

        RX_SDLS_GCM_LEN_GHASH: begin
          if (rx_ghash_step_q < 5'd31) begin
            logic [127:0] nxt_z, nxt_v;
            ghash_step_4bit(rx_ghash_y_q, rx_ghash_v_q, rx_ghash_x_q[127:124], nxt_z, nxt_v);
            rx_ghash_y_q    <= nxt_z;
            rx_ghash_v_q    <= nxt_v;
            rx_ghash_x_q    <= {rx_ghash_x_q[123:0], 4'h0};
            rx_ghash_step_q <= rx_ghash_step_q + 5'd1;
          end else if (m_axis_rx_tready) begin
            logic [127:0] nxt_z, nxt_v;
            logic [127:0] calc_tag128;
            logic         tag_match;
            ghash_step_4bit(rx_ghash_y_q, rx_ghash_v_q, rx_ghash_x_q[127:124], nxt_z, nxt_v);
            calc_tag128 = nxt_z ^ rx_ek_j0_q;
            tag_match   = (calc_tag128 == rx_rcvd_tag128_q) && rx_replay_ok_q;
            if (rx_prev_valid_q) begin
              m_axis_rx_tvalid <= 1'b1;
              m_axis_rx_tdata  <= rx_prev_pt_q;
              m_axis_rx_tlast  <= 1'b1;
            end
            sdls_auth_done_pulse <= 1'b1;
            sdls_auth_ok         <= tag_match;
            rx_prev_valid_q      <= 1'b0;
            rx_state_q           <= RX_SDLS_IDLE;
          end
        end

        default: rx_state_q <= RX_SDLS_IDLE;
      endcase
    end
  end

  // ---------------------------------------------------------------------------
  // 4. Downlink Tx SDLS AES-128/256-CTR & GCM Encryptor & Tag Appender (clk_tx)
  // ---------------------------------------------------------------------------
  typedef enum logic [3:0] {
    TX_SDLS_IDLE          = 4'd0,
    TX_SDLS_HDR           = 4'd1,
    TX_SDLS_AES_WAIT      = 4'd2,
    TX_SDLS_GHASH_AAD     = 4'd3,
    TX_SDLS_BODY          = 4'd4,
    TX_SDLS_GCM_BLK_GHASH = 4'd5,
    TX_SDLS_GCM_LEN_INIT  = 4'd6,
    TX_SDLS_GCM_LEN_GHASH = 4'd7,
    TX_SDLS_TAG           = 4'd8
  } tx_sdls_state_e;

  // Device-Agnostic Synchronous-Read 64-Entry Per-SA 256-Bit Key RAM (TX clk_tx domain)
  logic [255:0]       tx_sa_key_ram [0:NUM_SAS-1];
  logic [255:0]       tx_sa_key_rd_q;
  logic [NUM_SAS-1:0] tx_sa_key_valid_bm_q;
  logic [NUM_SAS-1:0] tx_sa_aes256_bm_q;

  tx_sdls_state_e tx_state_q;
  logic [3:0]     tx_hdr_idx_q;
  logic           tx_first_blk_q;
  logic [3:0]     tx_tag_idx_q;
  logic [15:0]    tx_spi_q;
  logic [63:0]    tx_iv_hi_q;
  logic [31:0]    tx_seq_cnt_q;
  logic [15:0]    tx_byte_idx_q;
  logic [7:0]     tx_running_tag_q;
  logic [7:0]     tx_first_byte_q;
  logic           tx_first_last_q;
  logic [255:0]   tx_active_key_q;
  logic           tx_active_aes256_q;
  logic [1:0]     tx_aes_phase_q; // 0: H=AES(0), 1: E_K(J0), 2: E_K(J_ctr)
  logic [127:0]   tx_aes_state_q;
  logic [127:0]   tx_aes_rk_prev_q;
  logic [127:0]   tx_aes_rk_curr_q;
  logic [3:0]     tx_aes_round_q;
  logic [127:0]   tx_ks_block_q;

  // AES-128/256-GCM Downlink Tx state
  logic [127:0]   tx_ghash_h_q;
  logic [127:0]   tx_ek_j0_q;
  logic [127:0]   tx_ghash_y_q;
  logic [127:0]   tx_ghash_x_q;
  logic [127:0]   tx_ghash_v_q;
  logic [127:0]   tx_ct_blk_q;
  logic [4:0]     tx_ghash_step_q;
  logic [63:0]    tx_cipher_bits_q;
  logic [127:0]   tx_gcm_tag128_q;

  logic [3:0]     tx_final_round;
  assign tx_final_round = tx_active_aes256_q ? 4'd14 : 4'd10;

  logic         tx_sdls_en_s;
  logic         tx_sdls_gcm_mode_s;
  logic         tx_sdls_aes256_s;
  logic         tx_std_iv_mode_s;
  logic [255:0] tx_master_key_s;
  logic [63:0]  tx_iv_prefix_s;

  (* ASYNC_REG = "TRUE" *) logic         tx_sdls_en_meta_q,     tx_sdls_en_sync_q;
  (* ASYNC_REG = "TRUE" *) logic         tx_sdls_gcm_meta_q,    tx_sdls_gcm_sync_q;
  (* ASYNC_REG = "TRUE" *) logic         tx_sdls_aes256_meta_q, tx_sdls_aes256_sync_q;
  (* ASYNC_REG = "TRUE" *) logic         tx_std_iv_meta_q,      tx_std_iv_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [255:0] tx_mkey_meta_q,        tx_mkey_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [63:0]  tx_iv_pfx_meta_q,      tx_iv_pfx_sync_q;

  generate
    if (SYNC_TX_CFG_CDC) begin : g_tx_cfg_cdc
      always_ff @(posedge clk_tx or negedge rst_tx_n) begin
        if (!rst_tx_n) begin
          tx_sdls_en_meta_q     <= 1'b0;
          tx_sdls_en_sync_q     <= 1'b0;
          tx_sdls_gcm_meta_q    <= 1'b0;
          tx_sdls_gcm_sync_q    <= 1'b0;
          tx_sdls_aes256_meta_q <= 1'b0;
          tx_sdls_aes256_sync_q <= 1'b0;
          tx_std_iv_meta_q      <= 1'b0;
          tx_std_iv_sync_q      <= 1'b0;
          tx_mkey_meta_q        <= {128'd0, 128'h10111213_14151617_18191A1B_1C1D1E1F};
          tx_mkey_sync_q        <= {128'd0, 128'h10111213_14151617_18191A1B_1C1D1E1F};
          tx_iv_pfx_meta_q      <= 64'd0;
          tx_iv_pfx_sync_q      <= 64'd0;
        end else begin
          tx_sdls_en_meta_q     <= sdls_en_cfg;
          tx_sdls_en_sync_q     <= tx_sdls_en_meta_q;
          tx_sdls_gcm_meta_q    <= sdls_gcm_mode_cfg;
          tx_sdls_gcm_sync_q    <= tx_sdls_gcm_meta_q;
          tx_sdls_aes256_meta_q <= sdls_aes256_cfg;
          tx_sdls_aes256_sync_q <= tx_sdls_aes256_meta_q;
          tx_std_iv_meta_q      <= sdls_std_iv_mode_cfg;
          tx_std_iv_sync_q      <= tx_std_iv_meta_q;
          tx_mkey_meta_q        <= master_key_cfg;
          tx_mkey_sync_q        <= tx_mkey_meta_q;
          tx_iv_pfx_meta_q      <= tx_iv_prefix_cfg;
          tx_iv_pfx_sync_q      <= tx_iv_pfx_meta_q;
        end
      end
      assign tx_sdls_en_s       = tx_sdls_en_sync_q;
      assign tx_sdls_gcm_mode_s = tx_sdls_gcm_sync_q;
      assign tx_sdls_aes256_s   = tx_sdls_aes256_sync_q;
      assign tx_std_iv_mode_s   = tx_std_iv_sync_q;
      assign tx_master_key_s    = tx_mkey_sync_q;
      assign tx_iv_prefix_s     = tx_iv_pfx_sync_q;
    end else begin : g_no_tx_cfg_cdc
      assign tx_sdls_en_s       = sdls_en_cfg;
      assign tx_sdls_gcm_mode_s = sdls_gcm_mode_cfg;
      assign tx_sdls_aes256_s   = sdls_aes256_cfg;
      assign tx_std_iv_mode_s   = sdls_std_iv_mode_cfg;
      assign tx_master_key_s    = master_key_cfg;
      assign tx_iv_prefix_s     = tx_iv_prefix_cfg;
    end
  endgenerate

  // Dedicated Synchronous TX Per-SA Key RAM Inference Block (Zero Async-Clear Flip-Flops)
  always_ff @(posedge clk_tx) begin
    if (tx_sa_key_wr_en) begin
      tx_sa_key_ram[tx_sa_wr_addr] <= tx_sa_wr_key;
    end
    tx_sa_key_rd_q <= tx_sa_key_ram[tx_default_spi_cfg[5:0]];
  end

  logic tx_out_ready;
  assign tx_out_ready = !m_axis_tx_tvalid || m_axis_tx_tready;

  always_comb begin
    if (!tx_sdls_en_s) begin
      s_axis_tx_tready = tx_out_ready;
    end else begin
      s_axis_tx_tready = (tx_state_q == TX_SDLS_IDLE || tx_state_q == TX_SDLS_BODY) && tx_out_ready;
    end
  end

  always_ff @(posedge clk_tx or negedge rst_tx_n) begin
    if (!rst_tx_n) begin
      tx_sa_key_valid_bm_q <= '0;
      tx_sa_aes256_bm_q    <= '0;
      tx_state_q           <= TX_SDLS_IDLE;
      tx_hdr_idx_q         <= 4'd0;
      tx_first_blk_q       <= 1'b0;
      tx_tag_idx_q         <= 4'd0;
      tx_spi_q             <= 16'd0;
      tx_iv_hi_q           <= 64'd0;
      tx_seq_cnt_q         <= 32'd1;
      tx_byte_idx_q        <= 16'd0;
      tx_running_tag_q     <= 8'd0;
      tx_first_byte_q      <= 8'd0;
      tx_first_last_q      <= 1'b0;
      tx_active_key_q      <= 256'd0;
      tx_active_aes256_q   <= 1'b0;
      tx_aes_phase_q       <= 2'd0;
      tx_aes_state_q       <= 128'd0;
      tx_aes_rk_prev_q     <= 128'd0;
      tx_aes_rk_curr_q     <= 128'd0;
      tx_aes_round_q       <= 4'd0;
      tx_ks_block_q        <= 128'd0;
      tx_ghash_h_q         <= 128'd0;
      tx_ek_j0_q           <= 128'd0;
      tx_ghash_y_q         <= 128'd0;
      tx_ghash_x_q         <= 128'd0;
      tx_ghash_v_q         <= 128'd0;
      tx_ct_blk_q          <= 128'd0;
      tx_ghash_step_q      <= 5'd0;
      tx_cipher_bits_q     <= 64'd0;
      tx_gcm_tag128_q      <= 128'd0;
      m_axis_tx_tvalid     <= 1'b0;
      m_axis_tx_tdata      <= 8'd0;
      m_axis_tx_tlast      <= 1'b0;
    end else begin
      if (m_axis_tx_tready) begin
        m_axis_tx_tvalid <= 1'b0;
        m_axis_tx_tlast  <= 1'b0;
      end

      if (tx_sa_key_wr_en) begin
        tx_sa_key_valid_bm_q[tx_sa_wr_addr] <= 1'b1;
        tx_sa_aes256_bm_q[tx_sa_wr_addr]    <= tx_sa_wr_aes256;
      end

      if (!tx_sdls_en_s) begin
        if (s_axis_tx_tvalid && tx_out_ready) begin
          m_axis_tx_tvalid <= 1'b1;
          m_axis_tx_tdata  <= s_axis_tx_tdata;
          m_axis_tx_tlast  <= s_axis_tx_tlast;
        end
      end else begin
        case (tx_state_q)
          TX_SDLS_IDLE: begin
            if (s_axis_tx_tvalid && tx_out_ready) begin
              tx_first_byte_q  <= s_axis_tx_tdata;
              tx_first_last_q  <= s_axis_tx_tlast;
              tx_spi_q         <= tx_default_spi_cfg;
              tx_iv_hi_q       <= tx_iv_prefix_s;
              m_axis_tx_tvalid <= 1'b1;
              m_axis_tx_tdata  <= tx_default_spi_cfg[15:8];
              m_axis_tx_tlast  <= 1'b0;
              tx_hdr_idx_q     <= 4'd1;
              tx_first_blk_q   <= 1'b1;
              tx_byte_idx_q    <= 16'd0;
              tx_cipher_bits_q <= 64'd0;
              tx_running_tag_q <= tx_default_spi_cfg[15:8] ^ tx_default_spi_cfg[7:0] ^
                                  tx_seq_cnt_q[7:0] ^ 8'h5A;
              tx_state_q       <= TX_SDLS_HDR;
            end
          end

          TX_SDLS_HDR: begin
            if (tx_out_ready) begin
              logic last_hdr_byte;
              last_hdr_byte    = tx_std_iv_mode_s ? (tx_hdr_idx_q == 4'd13) : (tx_hdr_idx_q == 4'd5);
              m_axis_tx_tvalid <= 1'b1;
              m_axis_tx_tlast  <= 1'b0;

              if (tx_hdr_idx_q == 4'd1) begin
                // tx_sa_key_rd_q captured tx_sa_key_ram[tx_spi_q[5:0]] at IDLE->HDR edge
                tx_active_key_q    <= tx_sa_key_valid_bm_q[tx_spi_q[5:0]] ? tx_sa_key_rd_q : tx_master_key_s;
                tx_active_aes256_q <= tx_sa_key_valid_bm_q[tx_spi_q[5:0]] ? tx_sa_aes256_bm_q[tx_spi_q[5:0]] : tx_sdls_aes256_s;
              end

              if (!tx_std_iv_mode_s) begin
                case (tx_hdr_idx_q)
                  4'd1: m_axis_tx_tdata <= tx_spi_q[7:0];
                  4'd2: m_axis_tx_tdata <= tx_seq_cnt_q[31:24];
                  4'd3: m_axis_tx_tdata <= tx_seq_cnt_q[23:16];
                  4'd4: m_axis_tx_tdata <= tx_seq_cnt_q[15:8];
                  4'd5: m_axis_tx_tdata <= tx_seq_cnt_q[7:0];
                  default: ;
                endcase
              end else begin
                case (tx_hdr_idx_q)
                  4'd1:  m_axis_tx_tdata <= tx_spi_q[7:0];
                  4'd2:  m_axis_tx_tdata <= tx_iv_hi_q[63:56];
                  4'd3:  m_axis_tx_tdata <= tx_iv_hi_q[55:48];
                  4'd4:  m_axis_tx_tdata <= tx_iv_hi_q[47:40];
                  4'd5:  m_axis_tx_tdata <= tx_iv_hi_q[39:32];
                  4'd6:  m_axis_tx_tdata <= tx_iv_hi_q[31:24];
                  4'd7:  m_axis_tx_tdata <= tx_iv_hi_q[23:16];
                  4'd8:  m_axis_tx_tdata <= tx_iv_hi_q[15:8];
                  4'd9:  m_axis_tx_tdata <= tx_iv_hi_q[7:0];
                  4'd10: m_axis_tx_tdata <= tx_seq_cnt_q[31:24];
                  4'd11: m_axis_tx_tdata <= tx_seq_cnt_q[23:16];
                  4'd12: m_axis_tx_tdata <= tx_seq_cnt_q[15:8];
                  4'd13: m_axis_tx_tdata <= tx_seq_cnt_q[7:0];
                  default: ;
                endcase
              end

              if (last_hdr_byte) begin
                logic [127:0] init_blk;
                if (tx_sdls_gcm_mode_s) begin
                  tx_aes_phase_q <= 2'd0;
                  init_blk        = 128'd0;
                end else begin
                  tx_aes_phase_q <= 2'd2;
                  init_blk        = format_aes_ctr_block_ext(tx_std_iv_mode_s, tx_spi_q, tx_iv_hi_q, tx_seq_cnt_q, 16'd0);
                end
                tx_aes_state_q   <= aes_init_state(init_blk, tx_active_key_q, tx_active_aes256_q);
                tx_aes_rk_prev_q <= tx_active_aes256_q ? tx_active_key_q[255:128] : 128'd0;
                tx_aes_rk_curr_q <= tx_active_key_q[127:0];
                tx_aes_round_q   <= 4'd1;
                tx_state_q       <= TX_SDLS_AES_WAIT;
              end
              tx_hdr_idx_q <= tx_hdr_idx_q + 4'd1;
            end
          end

          TX_SDLS_AES_WAIT: begin
            if (tx_aes_round_q <= tx_final_round) begin
              logic [127:0] nxt_st, nxt_rkp, nxt_rkc;
              aes_step_round_ext(tx_aes_state_q, tx_aes_rk_prev_q, tx_aes_rk_curr_q,
                                 tx_aes_round_q, tx_active_aes256_q,
                                 nxt_st, nxt_rkp, nxt_rkc);
              tx_aes_state_q   <= nxt_st;
              tx_aes_rk_prev_q <= nxt_rkp;
              tx_aes_rk_curr_q <= nxt_rkc;
              if (tx_aes_round_q == tx_final_round) begin
                if (tx_sdls_gcm_mode_s && (tx_aes_phase_q == 2'd0)) begin
                  logic [127:0] j0_blk;
                  j0_blk           = format_aes_ctr_block_ext(tx_std_iv_mode_s, tx_spi_q, tx_iv_hi_q, tx_seq_cnt_q, 16'd1);
                  tx_ghash_h_q     <= nxt_st;
                  tx_aes_phase_q   <= 2'd1;
                  tx_aes_state_q   <= aes_init_state(j0_blk, tx_active_key_q, tx_active_aes256_q);
                  tx_aes_rk_prev_q <= tx_active_aes256_q ? tx_active_key_q[255:128] : 128'd0;
                  tx_aes_rk_curr_q <= tx_active_key_q[127:0];
                  tx_aes_round_q   <= 4'd1;
                end else if (tx_sdls_gcm_mode_s && (tx_aes_phase_q == 2'd1)) begin
                  logic [127:0] j2_blk;
                  j2_blk           = format_aes_ctr_block_ext(tx_std_iv_mode_s, tx_spi_q, tx_iv_hi_q, tx_seq_cnt_q, 16'd2);
                  tx_ek_j0_q       <= nxt_st;
                  tx_aes_phase_q   <= 2'd2;
                  tx_aes_state_q   <= aes_init_state(j2_blk, tx_active_key_q, tx_active_aes256_q);
                  tx_aes_rk_prev_q <= tx_active_aes256_q ? tx_active_key_q[255:128] : 128'd0;
                  tx_aes_rk_curr_q <= tx_active_key_q[127:0];
                  tx_aes_round_q   <= 4'd1;
                end else begin
                  tx_ks_block_q <= nxt_st;
                  if (tx_sdls_gcm_mode_s && tx_first_blk_q) begin
                    tx_ghash_y_q    <= 128'd0;
                    tx_ghash_x_q    <= tx_std_iv_mode_s ? {tx_spi_q, tx_iv_hi_q, tx_seq_cnt_q, 16'd0}
                                                        : {tx_spi_q, tx_seq_cnt_q, 80'd0};
                    tx_ghash_v_q    <= tx_ghash_h_q;
                    tx_ghash_step_q <= 5'd0;
                    tx_state_q      <= TX_SDLS_GHASH_AAD;
                  end else if (tx_first_blk_q) begin
                    if (tx_out_ready) begin
                      logic [7:0] ks0;
                      ks0              = nxt_st[127:120];
                      m_axis_tx_tvalid <= 1'b1;
                      m_axis_tx_tdata  <= tx_first_byte_q ^ ks0;
                      m_axis_tx_tlast  <= 1'b0;
                      tx_running_tag_q <= {tx_running_tag_q[6:0], tx_running_tag_q[7]} ^ tx_first_byte_q ^ ks0;
                      tx_byte_idx_q    <= 16'd1;
                      tx_first_blk_q   <= 1'b0;
                      tx_tag_idx_q     <= 4'd0;
                      tx_state_q       <= tx_first_last_q ? TX_SDLS_TAG : TX_SDLS_BODY;
                    end else begin
                      tx_aes_round_q <= tx_aes_round_q + 4'd1;
                    end
                  end else begin
                    tx_state_q <= TX_SDLS_BODY;
                  end
                end
              end else begin
                tx_aes_round_q <= tx_aes_round_q + 4'd1;
              end
            end else if (tx_out_ready) begin
              // Output backpressure released after legacy CTR first-block AES completion
              logic [7:0] ks0;
              ks0              = tx_ks_block_q[127:120];
              m_axis_tx_tvalid <= 1'b1;
              m_axis_tx_tdata  <= tx_first_byte_q ^ ks0;
              m_axis_tx_tlast  <= 1'b0;
              tx_running_tag_q <= {tx_running_tag_q[6:0], tx_running_tag_q[7]} ^ tx_first_byte_q ^ ks0;
              tx_byte_idx_q    <= 16'd1;
              tx_first_blk_q   <= 1'b0;
              tx_tag_idx_q     <= 4'd0;
              tx_state_q       <= tx_first_last_q ? TX_SDLS_TAG : TX_SDLS_BODY;
            end
          end

          TX_SDLS_GHASH_AAD: begin
            if (tx_ghash_step_q < 5'd31) begin
              logic [127:0] nxt_z, nxt_v;
              ghash_step_4bit(tx_ghash_y_q, tx_ghash_v_q, tx_ghash_x_q[127:124], nxt_z, nxt_v);
              tx_ghash_y_q    <= nxt_z;
              tx_ghash_v_q    <= nxt_v;
              tx_ghash_x_q    <= {tx_ghash_x_q[123:0], 4'h0};
              tx_ghash_step_q <= tx_ghash_step_q + 5'd1;
            end else if (tx_out_ready) begin
              logic [127:0] nxt_z, nxt_v;
              logic [7:0]   ks0;
              logic [7:0]   c0;
              ghash_step_4bit(tx_ghash_y_q, tx_ghash_v_q, tx_ghash_x_q[127:124], nxt_z, nxt_v);
              tx_ghash_y_q     <= nxt_z;
              ks0              = tx_ks_block_q[127:120];
              c0               = tx_first_byte_q ^ ks0;
              m_axis_tx_tvalid <= 1'b1;
              m_axis_tx_tdata  <= c0;
              m_axis_tx_tlast  <= 1'b0;
              tx_ct_blk_q      <= {c0, 120'd0};
              tx_cipher_bits_q <= 64'd8;
              tx_byte_idx_q    <= 16'd1;
              tx_first_blk_q   <= 1'b0;
              if (tx_first_last_q) begin
                tx_ghash_x_q    <= nxt_z ^ {c0, 120'd0};
                tx_ghash_y_q    <= 128'd0;
                tx_ghash_v_q    <= tx_ghash_h_q;
                tx_ghash_step_q <= 5'd0;
                tx_state_q      <= TX_SDLS_GCM_LEN_INIT;
              end else begin
                tx_state_q <= TX_SDLS_BODY;
              end
            end
          end

          TX_SDLS_BODY: begin
            if (s_axis_tx_tvalid && tx_out_ready) begin
              logic [7:0]  ks;
              logic [7:0]  c_byte;
              logic [15:0] nxt_idx;
              ks               = tx_ks_block_q[(15 - tx_byte_idx_q[3:0])*8 +: 8];
              c_byte           = s_axis_tx_tdata ^ ks;
              nxt_idx          = tx_byte_idx_q + 16'd1;
              m_axis_tx_tvalid <= 1'b1;
              m_axis_tx_tdata  <= c_byte;
              m_axis_tx_tlast  <= 1'b0;
              tx_running_tag_q <= {tx_running_tag_q[6:0], tx_running_tag_q[7]} ^ s_axis_tx_tdata ^ ks;
              tx_ct_blk_q[(15 - tx_byte_idx_q[3:0])*8 +: 8] <= c_byte;
              tx_cipher_bits_q <= tx_cipher_bits_q + 64'd8;
              tx_byte_idx_q    <= nxt_idx;
              if (s_axis_tx_tlast) begin
                tx_tag_idx_q <= 4'd0;
                if (!tx_sdls_gcm_mode_s) begin
                  tx_state_q <= TX_SDLS_TAG;
                end else begin
                  logic [127:0] last_ct_blk;
                  last_ct_blk = 128'd0;
                  for (int k = 0; k < 16; k++) begin
                    if (k < tx_byte_idx_q[3:0]) begin
                      last_ct_blk[(15 - k)*8 +: 8] = tx_ct_blk_q[(15 - k)*8 +: 8];
                    end else if (k == tx_byte_idx_q[3:0]) begin
                      last_ct_blk[(15 - k)*8 +: 8] = c_byte;
                    end
                  end
                  tx_ghash_x_q    <= tx_ghash_y_q ^ last_ct_blk;
                  tx_ghash_y_q    <= 128'd0;
                  tx_ghash_v_q    <= tx_ghash_h_q;
                  tx_ghash_step_q <= 5'd0;
                  tx_state_q      <= TX_SDLS_GCM_LEN_INIT;
                end
              end else if (tx_byte_idx_q[3:0] == 4'd15) begin
                if (tx_sdls_gcm_mode_s) begin
                  logic [127:0] full_ct_blk;
                  logic [127:0] ctr_blk;
                  full_ct_blk      = {tx_ct_blk_q[127:8], c_byte};
                  ctr_blk          = format_aes_ctr_block_ext(tx_std_iv_mode_s, tx_spi_q, tx_iv_hi_q, tx_seq_cnt_q, {4'd0, nxt_idx[15:4]} + 16'd2);
                  tx_ghash_x_q     <= tx_ghash_y_q ^ full_ct_blk;
                  tx_ghash_y_q     <= 128'd0;
                  tx_ghash_v_q     <= tx_ghash_h_q;
                  tx_ghash_step_q  <= 5'd0;
                  tx_aes_state_q   <= aes_init_state(ctr_blk, tx_active_key_q, tx_active_aes256_q);
                  tx_aes_rk_prev_q <= tx_active_aes256_q ? tx_active_key_q[255:128] : 128'd0;
                  tx_aes_rk_curr_q <= tx_active_key_q[127:0];
                  tx_aes_round_q   <= 4'd1;
                  tx_state_q       <= TX_SDLS_GCM_BLK_GHASH;
                end else begin
                  logic [127:0] ctr_blk;
                  ctr_blk          = format_aes_ctr_block_ext(tx_std_iv_mode_s, tx_spi_q, tx_iv_hi_q, tx_seq_cnt_q, {4'd0, nxt_idx[15:4]});
                  tx_aes_state_q   <= aes_init_state(ctr_blk, tx_active_key_q, tx_active_aes256_q);
                  tx_aes_rk_prev_q <= tx_active_aes256_q ? tx_active_key_q[255:128] : 128'd0;
                  tx_aes_rk_curr_q <= tx_active_key_q[127:0];
                  tx_aes_round_q   <= 4'd1;
                  tx_state_q       <= TX_SDLS_AES_WAIT;
                end
              end
            end
          end

          TX_SDLS_GCM_BLK_GHASH: begin
            logic [127:0] nxt_z, nxt_v;
            ghash_step_4bit(tx_ghash_y_q, tx_ghash_v_q, tx_ghash_x_q[127:124], nxt_z, nxt_v);
            tx_ghash_y_q <= nxt_z;
            tx_ghash_v_q <= nxt_v;
            tx_ghash_x_q <= {tx_ghash_x_q[123:0], 4'h0};
            if (tx_aes_round_q <= tx_final_round) begin
              logic [127:0] nxt_st, nxt_rkp, nxt_rkc;
              aes_step_round_ext(tx_aes_state_q, tx_aes_rk_prev_q, tx_aes_rk_curr_q,
                                 tx_aes_round_q, tx_active_aes256_q,
                                 nxt_st, nxt_rkp, nxt_rkc);
              tx_aes_state_q   <= nxt_st;
              tx_aes_rk_prev_q <= nxt_rkp;
              tx_aes_rk_curr_q <= nxt_rkc;
              if (tx_aes_round_q == tx_final_round) begin
                tx_ks_block_q <= nxt_st;
              end
              tx_aes_round_q <= tx_aes_round_q + 4'd1;
            end
            if (tx_ghash_step_q == 5'd31) begin
              tx_ct_blk_q <= 128'd0;
              tx_state_q  <= TX_SDLS_BODY;
            end else begin
              tx_ghash_step_q <= tx_ghash_step_q + 5'd1;
            end
          end

          TX_SDLS_GCM_LEN_INIT: begin
            logic [127:0] nxt_z, nxt_v;
            ghash_step_4bit(tx_ghash_y_q, tx_ghash_v_q, tx_ghash_x_q[127:124], nxt_z, nxt_v);
            tx_ghash_y_q <= nxt_z;
            tx_ghash_v_q <= nxt_v;
            tx_ghash_x_q <= {tx_ghash_x_q[123:0], 4'h0};
            if (tx_ghash_step_q == 5'd31) begin
              tx_ghash_x_q    <= nxt_z ^ {(tx_std_iv_mode_s ? 64'd112 : 64'd48), tx_cipher_bits_q};
              tx_ghash_y_q    <= 128'd0;
              tx_ghash_v_q    <= tx_ghash_h_q;
              tx_ghash_step_q <= 5'd0;
              tx_state_q      <= TX_SDLS_GCM_LEN_GHASH;
            end else begin
              tx_ghash_step_q <= tx_ghash_step_q + 5'd1;
            end
          end

          TX_SDLS_GCM_LEN_GHASH: begin
            logic [127:0] nxt_z, nxt_v;
            ghash_step_4bit(tx_ghash_y_q, tx_ghash_v_q, tx_ghash_x_q[127:124], nxt_z, nxt_v);
            tx_ghash_y_q <= nxt_z;
            tx_ghash_v_q <= nxt_v;
            tx_ghash_x_q <= {tx_ghash_x_q[123:0], 4'h0};
            if (tx_ghash_step_q == 5'd31) begin
              tx_gcm_tag128_q <= nxt_z ^ tx_ek_j0_q;
              tx_tag_idx_q    <= 4'd0;
              tx_state_q      <= TX_SDLS_TAG;
            end else begin
              tx_ghash_step_q <= tx_ghash_step_q + 5'd1;
            end
          end

          TX_SDLS_TAG: begin
            if (tx_out_ready) begin
              m_axis_tx_tvalid <= 1'b1;
              if (!tx_sdls_gcm_mode_s) begin
                m_axis_tx_tdata <= tx_running_tag_q;
                m_axis_tx_tlast <= 1'b1;
                tx_seq_cnt_q    <= tx_seq_cnt_q + 32'd1;
                tx_state_q      <= TX_SDLS_IDLE;
              end else begin
                m_axis_tx_tdata <= tx_gcm_tag128_q[(15 - tx_tag_idx_q)*8 +: 8];
                if (tx_tag_idx_q == 4'd15) begin
                  m_axis_tx_tlast <= 1'b1;
                  tx_seq_cnt_q    <= tx_seq_cnt_q + 32'd1;
                  tx_state_q      <= TX_SDLS_IDLE;
                end else begin
                  m_axis_tx_tlast <= 1'b0;
                  tx_tag_idx_q    <= tx_tag_idx_q + 4'd1;
                end
              end
            end
          end

          default: tx_state_q <= TX_SDLS_IDLE;
        endcase
      end
    end
  end

endmodule : ccsds_sdls_engine
