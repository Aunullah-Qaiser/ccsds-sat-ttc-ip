//=============================================================================
// File Name   : tb_fec_ber_benchmark.sv
// Project     : CCSDS-SAT-TTC-IP (RTL Monte Carlo FEC Waterfall Benchmark)
// Description : High-precision, adaptive-stopping Monte Carlo BER/FER testbench
//               instantiating all 5 full-loop synthesizable RTL FEC chains:
//                 +FEC_MODE=1 : Uplink BCH(63,56) (ccsds_bch6356_enc + dec)
//                 +FEC_MODE=2 : Uplink Short-LDPC(128,64) (Table 2-1 enc + OMS dec)
//                 +FEC_MODE=3 : Downlink Conv(K=7, r=1/2) + 64-State Soft Viterbi
//                 +FEC_MODE=4 : Downlink Dual-Basis RS(255,223) t=16 (enc + dec)
//                 +FEC_MODE=5 : Downlink Concatenated RS(255,223) + Conv(K=7)
//
// Plusargs:
//   +FEC_MODE=<1..5>   : Select RTL FEC codec chain (default 1)
//   +EBN0_X10=<int>    : Information-bit Eb/N0 in 0.1 dB units (e.g. 35 = 3.5 dB)
//   +MIN_BITS=<int>    : Minimum info bits simulated (default 200000)
//   +MAX_BITS=<int>    : Maximum info bits simulated (default 5000000)
//   +TARGET_ERRS=<int> : Stop early once bit errors >= TARGET_ERRS after MIN_BITS
//   +SEED=<int>        : 64-bit PRNG seed offset (default 1)
//=============================================================================
`timescale 1ns / 1ps

module tb_fec_ber_benchmark;
  import ccsds_pkg::*;

  logic clk = 1'b0;
  always #5.0 clk = ~clk; // 100 MHz
  logic rst_n = 1'b0;

  int unsigned cfg_fec_mode    = 1;
  int          cfg_ebn0_x10    = 40;
  logic [63:0] cfg_min_bits    = 64'd200000;
  logic [63:0] cfg_max_bits    = 64'd5000000;
  logic [63:0] cfg_target_errs = 64'd200;
  int unsigned cfg_seed        = 1;

  // ---------------------------------------------------------------------------
  // 1. 64-bit SplitMix64 PRNG & Box-Muller AWGN
  // ---------------------------------------------------------------------------
  logic [63:0] rng_state = 64'h9E37_79B9_7F4A_7C15;

  function automatic logic [63:0] next_u64();
    logic [63:0] z;
    rng_state = rng_state + 64'h9E37_79B9_7F4A_7C15;
    z = rng_state;
    z = (z ^ (z >> 30)) * 64'hBF58_476D_1CE4_E5B9;
    z = (z ^ (z >> 27)) * 64'h94D0_49BB_1331_11EB;
    z = z ^ (z >> 31);
    return z;
  endfunction

  function automatic real next_uniform();
    logic [63:0] u;
    u = next_u64() >> 11;
    return (real'(u) + 0.5) / 9007199254740992.0;
  endfunction

  function automatic real next_gauss();
    real u1, u2;
    u1 = next_uniform();
    if (u1 < 1.0e-12) u1 = 1.0e-12;
    u2 = next_uniform();
    return $sqrt(-2.0 * $ln(u1)) * $cos(6.2831853071795864769 * u2);
  endfunction

  function automatic logic signed [3:0] quant_llr4(input real y_val);
    int iv;
    // Scale continuous BPSK matched-filter output (~ +-1.0) into 4-bit signed [-7, +7]
    iv = $rtoi(y_val * 4.5);
    if (iv > 7)  iv = 7;
    if (iv < -7) iv = -7;
    return iv[3:0];
  endfunction

  function automatic int unsigned popcount8(input logic [7:0] x);
    int unsigned c;
    c = 0;
    for (int k = 0; k < 8; k++) c = c + {31'd0, x[k]};
    return c;
  endfunction

  // ---------------------------------------------------------------------------
  // 2. DUT 1: Uplink BCH(63,56) Encoder & Decoder
  // ---------------------------------------------------------------------------
  logic        bch_enc_tv, bch_enc_tr, bch_enc_tl;
  logic [7:0]  bch_enc_td;
  logic        bch_enc_mv, bch_enc_ml;
  logic [7:0]  bch_enc_md;
  logic [15:0] bch_cb_cnt_unused;

  ccsds_bch6356_enc u_bch_enc (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .tc_randomize_en_cfg    (1'b0),
    .s_axis_tvalid          (bch_enc_tv),
    .s_axis_tready          (bch_enc_tr),
    .s_axis_tdata           (bch_enc_td),
    .s_axis_tlast           (bch_enc_tl),
    .m_axis_tvalid          (bch_enc_mv),
    .m_axis_tready          (1'b1),
    .m_axis_tdata           (bch_enc_md),
    .m_axis_tlast           (bch_enc_ml),
    .cltu_codeblock_cnt_out (bch_cb_cnt_unused)
  );

  logic       bch_dec_bit, bch_dec_start, bch_dec_valid;
  logic       bch_ended_p, bch_se_p, bch_de_p;
  logic [7:0] bch_dec_md;
  logic       bch_dec_mv, bch_dec_ml, bch_dec_ma;

  ccsds_bch6356_dec u_bch_dec (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .tc_derand_en           (1'b0),
    .cb_hard_bit_in         (bch_dec_bit),
    .cb_start_pulse         (bch_dec_start),
    .cb_valid_in            (bch_dec_valid),
    .cltu_ended_pulse       (bch_ended_p),
    .bch_single_err_pulse   (bch_se_p),
    .bch_double_abort_pulse (bch_de_p),
    .m_axis_tdata           (bch_dec_md),
    .m_axis_tvalid          (bch_dec_mv),
    .m_axis_tready          (1'b1),
    .m_axis_tlast           (bch_dec_ml),
    .m_axis_tabort          (bch_dec_ma)
  );

  // ---------------------------------------------------------------------------
  // 3. DUT 2: Uplink Short-LDPC(128,64) Encoder & OMS Soft-LLR Decoder
  // ---------------------------------------------------------------------------
  logic       ldpc_enc_tv, ldpc_enc_tr, ldpc_enc_tl;
  logic [7:0] ldpc_enc_td;
  logic       ldpc_enc_mv, ldpc_enc_ml;
  logic [7:0] ldpc_enc_md;

  ccsds_dl_turbo_ldpc_enc #(.PARITY_BYTES(8)) u_ldpc_enc (
    .clk           (clk),
    .rst_n         (rst_n),
    .fec_mode_cfg  (4'd0),
    .s_axis_tdata  (ldpc_enc_td),
    .s_axis_tvalid (ldpc_enc_tv),
    .s_axis_tready (ldpc_enc_tr),
    .s_axis_tlast  (ldpc_enc_tl),
    .m_axis_tdata  (ldpc_enc_md),
    .m_axis_tvalid (ldpc_enc_mv),
    .m_axis_tready (1'b1),
    .m_axis_tlast  (ldpc_enc_ml)
  );

  logic signed [3:0] ldpc_dec_llr;
  logic              ldpc_dec_bit, ldpc_dec_start, ldpc_dec_valid;
  logic              ldpc_tail_p, ldpc_conv_p, ldpc_abort_p;
  logic [7:0]        ldpc_dec_md;
  logic              ldpc_dec_mv, ldpc_dec_ml, ldpc_dec_ma;

  ccsds_ul_short_ldpc_dec u_ldpc_dec (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .ldpc_mode_512_en         (1'b0),
    .tc_derand_en             (1'b0),
    .cb_llr_in                (ldpc_dec_llr),
    .cb_hard_bit_in           (ldpc_dec_bit),
    .cb_start_pulse           (ldpc_dec_start),
    .cb_valid_in              (ldpc_dec_valid),
    .ldpc_tail_detected_pulse (ldpc_tail_p),
    .ldpc_converged_pulse     (ldpc_conv_p),
    .ldpc_uncorr_abort_pulse  (ldpc_abort_p),
    .m_axis_tdata             (ldpc_dec_md),
    .m_axis_tvalid            (ldpc_dec_mv),
    .m_axis_tready            (1'b1),
    .m_axis_tlast             (ldpc_dec_ml),
    .m_axis_tabort            (ldpc_dec_ma)
  );

  // ---------------------------------------------------------------------------
  // 4. DUT 3: Downlink Conv(K=7, r=1/2) + 64-State Soft-LLR Viterbi
  // ---------------------------------------------------------------------------
  logic              conv_tx_bit, conv_tx_valid;
  logic              conv_c1, conv_c2, conv_sym_valid;
  logic              conv_lc1_u, conv_lc2_u;
  logic signed [3:0] vit_llr1, vit_llr2;
  logic              vit_in_valid;
  logic              vit_out_bit, vit_out_valid;

  ccsds_conv_viterbi_codec #(.TRACEBACK_DEPTH(35)) u_conv_vit (
    .clk                  (clk),
    .rst_n                (rst_n),
    .c2_invert_en         (1'b1),
    .line_code_mode       (LINE_NRZ_L),
    .tx_bit_in            (conv_tx_bit),
    .tx_bit_valid_in      (conv_tx_valid),
    .tx_sym_c1_out        (conv_c1),
    .tx_sym_c2_out        (conv_c2),
    .tx_sym_valid_out     (conv_sym_valid),
    .tx_line_coded_c1_out (conv_lc1_u),
    .tx_line_coded_c2_out (conv_lc2_u),
    .rx_sym_c1_llr_in     (vit_llr1),
    .rx_sym_c2_llr_in     (vit_llr2),
    .rx_sym_valid_in      (vit_in_valid),
    .rx_dec_bit_out       (vit_out_bit),
    .rx_dec_valid_out     (vit_out_valid)
  );

  // ---------------------------------------------------------------------------
  // 5. DUT 4 & 5: Downlink Dual-Basis RS(255,223) Encoder & Decoder
  // ---------------------------------------------------------------------------
  logic        rs_enc_tv, rs_enc_tr, rs_enc_tl, rs_conv_en;
  logic [7:0]  rs_enc_td;
  logic        rs_enc_mv, rs_enc_ml;
  logic [7:0]  rs_enc_md;
  logic [15:0] rs_conv_syms;
  logic        rs_conv_valid;

  ccsds_dl_rs255_223_enc u_rs_enc (
    .clk                (clk),
    .rst_n              (rst_n),
    .interleave_depth_i (4'd1),
    .tm_rand_en         (1'b0),
    .conv_enc_en        (rs_conv_en),
    .s_axis_tdata       (rs_enc_td),
    .s_axis_tvalid      (rs_enc_tv),
    .s_axis_tready      (rs_enc_tr),
    .s_axis_tlast       (rs_enc_tl),
    .m_axis_cadu_tdata  (rs_enc_md),
    .m_axis_cadu_tvalid (rs_enc_mv),
    .m_axis_cadu_tready (1'b1),
    .m_axis_cadu_tlast  (rs_enc_ml),
    .conv_symbols_out   (rs_conv_syms),
    .conv_symbols_valid (rs_conv_valid)
  );

  logic        rs_dec_tv, rs_dec_tr, rs_dec_tl;
  logic [7:0]  rs_dec_td;
  logic        rs_dec_mv, rs_dec_ml;
  logic [7:0]  rs_dec_md;
  logic        rs_cw_done, rs_syn_clean;
  logic [15:0] rs_corr_cnt;

  ccsds_dl_rs255_223_dec u_rs_dec (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .interleave_depth_i_cfg   (4'd1),
    .virtual_fill_q_cfg       (8'd0),
    .s_axis_tvalid            (rs_dec_tv),
    .s_axis_tready            (rs_dec_tr),
    .s_axis_tdata             (rs_dec_td),
    .s_axis_tlast             (rs_dec_tl),
    .m_axis_tvalid            (rs_dec_mv),
    .m_axis_tready            (1'b1),
    .m_axis_tdata             (rs_dec_md),
    .m_axis_tlast             (rs_dec_ml),
    .rs_cw_done_pulse         (rs_cw_done),
    .rs_syndrome_clean_out    (rs_syn_clean),
    .rs_corrected_sym_cnt_out (rs_corr_cnt)
  );

  // ---------------------------------------------------------------------------
  // 6. Capture FIFOs & Counters
  // ---------------------------------------------------------------------------
  logic [7:0]  bch_enc_buf [0:31];
  int unsigned bch_enc_cnt;
  logic [7:0]  bch_dec_buf [0:15];
  int unsigned bch_dec_cnt;
  bit          bch_aborted;

  logic [7:0]  ldpc_enc_buf [0:31];
  int unsigned ldpc_enc_cnt;
  logic [7:0]  ldpc_dec_buf [0:15];
  int unsigned ldpc_dec_cnt;
  bit          ldpc_aborted;

  logic [7:0]  rs_enc_buf [0:263];
  int unsigned rs_enc_cnt;
  logic [15:0] rs_conv_buf [0:263];
  int unsigned rs_conv_cnt;
  logic [7:0]  rs_dec_buf [0:255];
  int unsigned rs_dec_cnt;
  bit          rs_done_seen;

  always @(posedge clk) begin
    if (!rst_n) begin
      bch_enc_cnt  <= 0;
      bch_dec_cnt  <= 0;
      bch_aborted  <= 1'b0;
      ldpc_enc_cnt <= 0;
      ldpc_dec_cnt <= 0;
      ldpc_aborted <= 1'b0;
      rs_enc_cnt   <= 0;
      rs_conv_cnt  <= 0;
      rs_dec_cnt   <= 0;
      rs_done_seen <= 1'b0;
    end else begin
      if (bch_enc_mv && bch_enc_cnt < 32) begin
        bch_enc_buf[bch_enc_cnt] <= bch_enc_md;
        bch_enc_cnt <= bch_enc_cnt + 1;
      end
      if (bch_dec_mv && bch_dec_cnt < 16) begin
        bch_dec_buf[bch_dec_cnt] <= bch_dec_md;
        bch_dec_cnt <= bch_dec_cnt + 1;
      end
      if (bch_de_p || bch_dec_ma) bch_aborted <= 1'b1;

      if (ldpc_enc_mv && ldpc_enc_cnt < 32) begin
        ldpc_enc_buf[ldpc_enc_cnt] <= ldpc_enc_md;
        ldpc_enc_cnt <= ldpc_enc_cnt + 1;
      end
      if (ldpc_dec_mv && ldpc_dec_cnt < 16) begin
        ldpc_dec_buf[ldpc_dec_cnt] <= ldpc_dec_md;
        ldpc_dec_cnt <= ldpc_dec_cnt + 1;
      end
      if (ldpc_abort_p || ldpc_dec_ma) ldpc_aborted <= 1'b1;

      if (rs_enc_mv && rs_enc_cnt < 264) begin
        rs_enc_buf[rs_enc_cnt] <= rs_enc_md;
        rs_enc_cnt <= rs_enc_cnt + 1;
      end
      if (rs_conv_valid && rs_conv_cnt < 264) begin
        rs_conv_buf[rs_conv_cnt] <= rs_conv_syms;
        rs_conv_cnt <= rs_conv_cnt + 1;
      end
      if (rs_dec_mv && rs_dec_cnt < 256) begin
        rs_dec_buf[rs_dec_cnt] <= rs_dec_md;
        rs_dec_cnt <= rs_dec_cnt + 1;
      end
      if (rs_cw_done) rs_done_seen <= 1'b1;
    end
  end

  // ---------------------------------------------------------------------------
  // 7. Helper Tasks (100% Race-Free: All Stimulus Driven 1ns After Posedge)
  // ---------------------------------------------------------------------------
  task automatic run_bch_frame(
    input  real         sigma_val,
    output int unsigned berr_out,
    output bit          ferr_out
  );
    logic [7:0]  info_b [0:6];
    int          w;
    int unsigned raw_info_errs;
    rst_n = 1'b0; repeat (2) @(posedge clk); #1;
    rst_n = 1'b1; @(posedge clk); #1;

    for (int i = 0; i < 7; i++) info_b[i] = next_u64()[7:0];

    for (int i = 0; i < 7; i++) begin
      bch_enc_tv = 1'b1;
      bch_enc_td = info_b[i];
      bch_enc_tl = (i == 6);
      #1;
      while (!bch_enc_tr) begin @(posedge clk); #1; end
      @(posedge clk); #1;
    end
    bch_enc_tv = 1'b0;
    bch_enc_tl = 1'b0;
    w = 0;
    while (bch_enc_cnt < 18 && w < 80) begin @(posedge clk); #1; w++; end

    // Stream 8B BCH codeblock (bytes 2..9) through AWGN into u_bch_dec
    raw_info_errs = 0;
    for (int b = 0; b < 8; b++) begin
      for (int bp = 7; bp >= 0; bp--) begin
        real  y;
        logic tx_bit, rx_bit;
        tx_bit        = bch_enc_buf[2 + b][bp];
        y             = (tx_bit ? 1.0 : -1.0) + sigma_val * next_gauss();
        rx_bit        = (y >= 0.0);
        if (b < 7 && rx_bit !== tx_bit) raw_info_errs = raw_info_errs + 1;
        bch_dec_bit   = rx_bit;
        bch_dec_start = (b == 0 && bp == 7);
        bch_dec_valid = 1'b1;
        @(posedge clk); #1;
      end
    end
    bch_dec_valid = 1'b0;
    bch_dec_start = 1'b0;
    repeat (16) begin @(posedge clk); #1; end

    if (sigma_val == 0.0) begin
      int unsigned sc_err;
      sc_err = 0;
      if (bch_aborted || bch_dec_cnt < 7) sc_err = 56;
      else for (int i = 0; i < 7; i++) sc_err = sc_err + popcount8(bch_dec_buf[i] ^ info_b[i]);
      if (sc_err != 0) begin
        $fatal(1, "[SELF-CHECK FAIL][BCH] enc_cnt=%0d dec_cnt=%0d abort=%0d info0=%02x dec0=%02x errs=%0d",
               bch_enc_cnt, bch_dec_cnt, bch_aborted, info_b[0], bch_dec_buf[0], sc_err);
      end
    end

    if (bch_aborted || bch_dec_cnt < 7) begin
      ferr_out = 1'b1;
      berr_out = (raw_info_errs > 0) ? raw_info_errs : 2;
    end else begin
      berr_out = 0;
      for (int i = 0; i < 7; i++) berr_out = berr_out + popcount8(bch_dec_buf[i] ^ info_b[i]);
      ferr_out = (berr_out > 0);
    end
  endtask

  task automatic run_ldpc_frame(
    input  real         sigma_val,
    output int unsigned berr_out,
    output bit          ferr_out
  );
    logic [7:0]  info_b [0:7];
    int          w;
    int unsigned raw_ldpc_errs;
    rst_n = 1'b0; repeat (2) @(posedge clk); #1;
    rst_n = 1'b1; @(posedge clk); #1;

    for (int i = 0; i < 8; i++) info_b[i] = next_u64()[7:0];

    for (int i = 0; i < 8; i++) begin
      ldpc_enc_tv = 1'b1;
      ldpc_enc_td = info_b[i];
      ldpc_enc_tl = (i == 7);
      #1;
      while (!ldpc_enc_tr) begin @(posedge clk); #1; end
      @(posedge clk); #1;
    end
    ldpc_enc_tv = 1'b0;
    ldpc_enc_tl = 1'b0;
    w = 0;
    while (ldpc_enc_cnt < 16 && w < 64) begin @(posedge clk); #1; w++; end

    // Stream 16B (128-bit) codeword into u_ldpc_dec (LLR: bit 0 -> +val, bit 1 -> -val)
    raw_ldpc_errs = 0;
    for (int b = 0; b < 16; b++) begin
      for (int bp = 7; bp >= 0; bp--) begin
        real  y;
        logic tx_bit;
        int   iv_ldpc;
        tx_bit         = ldpc_enc_buf[b][bp];
        y              = (tx_bit ? -1.0 : 1.0) + sigma_val * next_gauss();
        iv_ldpc        = $rtoi(y * 3.0);
        if (iv_ldpc > 7)  iv_ldpc = 7;
        if (iv_ldpc < -7) iv_ldpc = -7;
        ldpc_dec_llr   = iv_ldpc[3:0];
        ldpc_dec_bit   = (y < 0.0);
        if (b < 8 && ldpc_dec_bit !== tx_bit) raw_ldpc_errs = raw_ldpc_errs + 1;
        ldpc_dec_start = (b == 0 && bp == 7);
        ldpc_dec_valid = 1'b1;
        @(posedge clk); #1;
      end
    end
    ldpc_dec_valid = 1'b0;
    ldpc_dec_start = 1'b0;
    w = 0;
    while (ldpc_dec_cnt < 8 && !ldpc_aborted && w < 300) begin @(posedge clk); #1; w++; end

    if (sigma_val == 0.0) begin
      int unsigned sc_err;
      sc_err = 0;
      if (ldpc_aborted || ldpc_dec_cnt < 8) sc_err = 64;
      else for (int i = 0; i < 8; i++) sc_err = sc_err + popcount8(ldpc_dec_buf[i] ^ info_b[i]);
      if (sc_err != 0) begin
        $fatal(1, "[SELF-CHECK FAIL][LDPC] enc_cnt=%0d dec_cnt=%0d abort=%0d info0=%02x dec0=%02x errs=%0d",
               ldpc_enc_cnt, ldpc_dec_cnt, ldpc_aborted, info_b[0], ldpc_dec_buf[0], sc_err);
      end
    end

    if (ldpc_aborted || ldpc_dec_cnt < 8) begin
      ferr_out = 1'b1;
      berr_out = (raw_ldpc_errs > 0) ? raw_ldpc_errs : 4;
    end else begin
      berr_out = 0;
      for (int i = 0; i < 8; i++) berr_out = berr_out + popcount8(ldpc_dec_buf[i] ^ info_b[i]);
      ferr_out = (berr_out > 0);
    end
  endtask

  task automatic run_rs_frame(
    input  real         sigma_val,
    output int unsigned berr_out,
    output bit          ferr_out
  );
    logic [7:0] info_b [0:222];
    int         w;
    rst_n = 1'b0; repeat (2) @(posedge clk); #1;
    rst_n = 1'b1; @(posedge clk); #1;

    for (int i = 0; i < 223; i++) info_b[i] = next_u64()[7:0];

    for (int i = 0; i < 223; i++) begin
      rs_enc_tv = 1'b1;
      rs_enc_td = info_b[i];
      rs_enc_tl = (i == 222);
      #1;
      while (!rs_enc_tr) begin @(posedge clk); #1; end
      @(posedge clk); #1;
    end
    rs_enc_tv = 1'b0;
    rs_enc_tl = 1'b0;
    w = 0;
    while (rs_enc_cnt < 259 && w < 400) begin @(posedge clk); #1; w++; end

    // Strip 4B ASM, add hard-decision AWGN on 255B codeword, feed u_rs_dec
    for (int i = 0; i < 255; i++) begin
      logic [7:0] noisy_b;
      for (int bp = 7; bp >= 0; bp--) begin
        real y;
        y = (rs_enc_buf[4 + i][bp] ? 1.0 : -1.0) + sigma_val * next_gauss();
        noisy_b[bp] = (y >= 0.0);
      end
      rs_dec_tv = 1'b1;
      rs_dec_td = noisy_b;
      rs_dec_tl = (i == 254);
      #1;
      while (!rs_dec_tr) begin @(posedge clk); #1; end
      @(posedge clk); #1;
    end
    rs_dec_tv = 1'b0;
    rs_dec_tl = 1'b0;
    w = 0;
    while (rs_dec_cnt < 223 && w < 1500) begin @(posedge clk); #1; w++; end

    if (sigma_val == 0.0) begin
      int unsigned sc_err;
      sc_err = 0;
      if (rs_dec_cnt < 223) sc_err = 1784;
      else for (int i = 0; i < 223; i++) sc_err = sc_err + popcount8(rs_dec_buf[i] ^ info_b[i]);
      if (sc_err != 0) begin
        $fatal(1, "[SELF-CHECK FAIL][RS] enc_cnt=%0d dec_cnt=%0d done=%0d info0=%02x dec0=%02x errs=%0d",
               rs_enc_cnt, rs_dec_cnt, rs_done_seen, info_b[0], rs_dec_buf[0], sc_err);
      end
    end

    if (rs_dec_cnt < 223) begin
      berr_out = 892;
      ferr_out = 1'b1;
    end else begin
      berr_out = 0;
      for (int i = 0; i < 223; i++) berr_out = berr_out + popcount8(rs_dec_buf[i] ^ info_b[i]);
      ferr_out = (berr_out > 0);
    end
  endtask

  task automatic run_rs_conv_frame(
    input  real         sigma_val,
    output int unsigned berr_out,
    output bit          ferr_out
  );
    logic [7:0]  info_b    [0:222];
    logic [7:0]  vit_bytes [0:263];
    int unsigned vit_bit_acc_cnt;
    int unsigned vit_byte_cnt;
    logic [7:0]  vit_cur_byte;
    logic [5:0]  flush_sr;
    int          w;

    rst_n = 1'b0; repeat (2) @(posedge clk); #1;
    rst_n = 1'b1; @(posedge clk); #1;

    for (int i = 0; i < 223; i++) info_b[i] = next_u64()[7:0];

    for (int i = 0; i < 223; i++) begin
      rs_enc_tv = 1'b1;
      rs_enc_td = info_b[i];
      rs_enc_tl = (i == 222);
      #1;
      while (!rs_enc_tr) begin @(posedge clk); #1; end
      @(posedge clk); #1;
    end
    rs_enc_tv = 1'b0;
    rs_enc_tl = 1'b0;
    w = 0;
    while (rs_conv_cnt < 259 && w < 400) begin @(posedge clk); #1; w++; end

    // Reconstruct exact 6-bit conv encoder tail state from last parity byte rs_enc_buf[258]
    flush_sr = {rs_enc_buf[258][0], rs_enc_buf[258][1], rs_enc_buf[258][2],
                rs_enc_buf[258][3], rs_enc_buf[258][4], rs_enc_buf[258][5]};

    // Stream 259*8 coded symbol pairs + 34 exact trellis-flush zero pairs into soft Viterbi
    vit_bit_acc_cnt = 0;
    vit_byte_cnt    = 0;
    vit_cur_byte    = 8'd0;
    for (int sym_idx = 0; sym_idx < 259 * 8 + 34; sym_idx++) begin
      logic c1_b, c2_b;
      real  y1, y2;
      if (sym_idx < 259 * 8) begin
        int bi, pair_pos;
        bi       = sym_idx / 8;
        pair_pos = 7 - (sym_idx % 8);
        c1_b     = rs_conv_buf[bi][2 * pair_pos + 1];
        c2_b     = rs_conv_buf[bi][2 * pair_pos];
      end else begin
        logic [6:0] win;
        win      = {1'b0, flush_sr};
        c1_b     = ^(win & POLY_CONV_G1);
        c2_b     = ~(^(win & POLY_CONV_G2));
        flush_sr = {1'b0, flush_sr[5:1]};
      end
      y1           = (c1_b ? 1.0 : -1.0) + sigma_val * next_gauss();
      y2           = (c2_b ? 1.0 : -1.0) + sigma_val * next_gauss();
      vit_llr1     = quant_llr4(y1);
      vit_llr2     = quant_llr4(y2);
      vit_in_valid = 1'b1;
      @(posedge clk); #1;
      if (vit_out_valid) begin
        vit_cur_byte = {vit_cur_byte[6:0], vit_out_bit};
        vit_bit_acc_cnt++;
        if (vit_bit_acc_cnt == 8) begin
          if (vit_byte_cnt < 264) vit_bytes[vit_byte_cnt] = vit_cur_byte;
          vit_byte_cnt++;
          vit_bit_acc_cnt = 0;
        end
      end
    end
    vit_in_valid = 1'b0;
    // Drain pipelined Viterbi argmin output registers (latency-agnostic)
    for (int drain_i = 0; drain_i < 4; drain_i++) begin
      @(posedge clk); #1;
      if (vit_out_valid) begin
        vit_cur_byte = {vit_cur_byte[6:0], vit_out_bit};
        vit_bit_acc_cnt++;
        if (vit_bit_acc_cnt == 8) begin
          if (vit_byte_cnt < 264) vit_bytes[vit_byte_cnt] = vit_cur_byte;
          vit_byte_cnt++;
          vit_bit_acc_cnt = 0;
        end
      end
    end

    // Strip 4B ASM and feed 255B Viterbi-decoded codeword to u_rs_dec
    for (int i = 0; i < 255; i++) begin
      rs_dec_tv = 1'b1;
      rs_dec_td = vit_bytes[4 + i];
      rs_dec_tl = (i == 254);
      #1;
      while (!rs_dec_tr) begin @(posedge clk); #1; end
      @(posedge clk); #1;
    end
    rs_dec_tv = 1'b0;
    rs_dec_tl = 1'b0;
    w = 0;
    while (rs_dec_cnt < 223 && w < 1500) begin @(posedge clk); #1; w++; end

    if (sigma_val == 0.0) begin
      int unsigned sc_err;
      sc_err = 0;
      if (rs_dec_cnt < 223) sc_err = 1784;
      else for (int i = 0; i < 223; i++) sc_err = sc_err + popcount8(rs_dec_buf[i] ^ info_b[i]);
      if (sc_err != 0) begin
        $fatal(1, "[SELF-CHECK FAIL][RS+CONV] conv_cnt=%0d vit_bytes=%0d dec_cnt=%0d asm=%02x%02x%02x%02x info0=%02x dec0=%02x errs=%0d",
               rs_conv_cnt, vit_byte_cnt, rs_dec_cnt,
               vit_bytes[0], vit_bytes[1], vit_bytes[2], vit_bytes[3],
               info_b[0], rs_dec_buf[0], sc_err);
      end
    end

    if (rs_dec_cnt < 223) begin
      berr_out = 892;
      ferr_out = 1'b1;
    end else begin
      berr_out = 0;
      for (int i = 0; i < 223; i++) berr_out = berr_out + popcount8(rs_dec_buf[i] ^ info_b[i]);
      ferr_out = (berr_out > 0);
    end
  endtask

  // ---------------------------------------------------------------------------
  // 8. Main Benchmark Controller
  // ---------------------------------------------------------------------------
  logic [63:0] total_bits   = 64'd0;
  logic [63:0] bit_errs     = 64'd0;
  logic [63:0] total_frames = 64'd0;
  logic [63:0] frame_errs   = 64'd0;

  initial begin
    real ebn0_db;
    real ebn0_lin;
    real code_rate;
    real sigma_ch;
    int  dummy;

    dummy = $value$plusargs("FEC_MODE=%d", cfg_fec_mode);
    dummy = $value$plusargs("EBN0_X10=%d", cfg_ebn0_x10);
    dummy = $value$plusargs("MIN_BITS=%d", cfg_min_bits);
    dummy = $value$plusargs("MAX_BITS=%d", cfg_max_bits);
    dummy = $value$plusargs("TARGET_ERRS=%d", cfg_target_errs);
    dummy = $value$plusargs("SEED=%d", cfg_seed);

    rng_state = 64'h9E37_79B9_7F4A_7C15 ^ (64'(cfg_seed) * 64'hBF58_476D_1CE4_E5B9);

    ebn0_db  = real'(cfg_ebn0_x10) / 10.0;
    ebn0_lin = 10.0 ** (ebn0_db / 10.0);

    case (cfg_fec_mode)
      1: code_rate = 56.0 / 63.0;           // BCH(63,56)
      2: code_rate = 64.0 / 128.0;          // Short-LDPC(128,64)
      3: code_rate = 0.5;                   // Conv(K=7, r=1/2)
      4: code_rate = 223.0 / 255.0;         // RS(255,223)
      5: code_rate = (223.0 / 255.0) * 0.5; // Concatenated RS + Conv
      default: code_rate = 1.0;
    endcase

    // BPSK Es/N0 = R * Eb/N0 -> for unit amplitude +-1.0, noise sigma = sqrt(1 / (2 * R * Eb/N0))
    sigma_ch = $sqrt(1.0 / (2.0 * code_rate * ebn0_lin));

    // Default idle drives
    bch_enc_tv     = 1'b0; bch_enc_td = 8'd0; bch_enc_tl = 1'b0;
    bch_dec_bit    = 1'b0; bch_dec_start = 1'b0; bch_dec_valid = 1'b0;
    ldpc_enc_tv    = 1'b0; ldpc_enc_td = 8'd0; ldpc_enc_tl = 1'b0;
    ldpc_dec_llr   = 4'sd0; ldpc_dec_bit = 1'b0; ldpc_dec_start = 1'b0; ldpc_dec_valid = 1'b0;
    conv_tx_bit    = 1'b0; conv_tx_valid = 1'b0;
    vit_llr1       = 4'sd0; vit_llr2 = 4'sd0; vit_in_valid = 1'b0;
    rs_enc_tv      = 1'b0; rs_enc_td = 8'd0; rs_enc_tl = 1'b0;
    rs_conv_en     = (cfg_fec_mode == 5);
    rs_dec_tv      = 1'b0; rs_dec_td = 8'd0; rs_dec_tl = 1'b0;

    rst_n = 1'b0;
    repeat (10) @(posedge clk); #1;
    rst_n = 1'b1;
    repeat (4) @(posedge clk); #1;

    // =========================================================================
    // FEC_MODE 1: Uplink BCH(63,56)
    // =========================================================================
    if (cfg_fec_mode == 1) begin
      int unsigned berr;
      bit          ferr;
      // Mandatory 1-frame noiseless alignment self-check
      run_bch_frame(0.0, berr, ferr);
      while (total_bits < cfg_max_bits && !(total_bits >= cfg_min_bits && bit_errs >= cfg_target_errs)) begin
        run_bch_frame(sigma_ch, berr, ferr);
        total_bits   = total_bits + 64'd56;
        total_frames = total_frames + 64'd1;
        bit_errs     = bit_errs + 64'(berr);
        if (ferr) frame_errs = frame_errs + 64'd1;
      end
    end

    // =========================================================================
    // FEC_MODE 2: Uplink Short-LDPC(128,64)
    // =========================================================================
    else if (cfg_fec_mode == 2) begin
      int unsigned berr;
      bit          ferr;
      // Mandatory 1-frame noiseless alignment self-check
      run_ldpc_frame(0.0, berr, ferr);
      while (total_bits < cfg_max_bits && !(total_bits >= cfg_min_bits && bit_errs >= cfg_target_errs)) begin
        run_ldpc_frame(sigma_ch, berr, ferr);
        total_bits   = total_bits + 64'd64;
        total_frames = total_frames + 64'd1;
        bit_errs     = bit_errs + 64'(berr);
        if (ferr) frame_errs = frame_errs + 64'd1;
      end
    end

    // =========================================================================
    // FEC_MODE 3: Downlink Conv(K=7, r=1/2) + 64-State Soft-LLR Viterbi
    // =========================================================================
    else if (cfg_fec_mode == 3) begin
      logic [63:0] tx_hist;
      logic [63:0] sent_cnt;
      int unsigned vit_delay;
      int unsigned delay_hits [32:42];
      bit          delay_locked;

      tx_hist      = 64'd0;
      sent_cnt     = 64'd0;
      vit_delay    = 36;
      delay_locked = 1'b0;
      for (int d = 32; d <= 42; d++) delay_hits[d] = 0;

      // Auto-lock exact Viterbi pipeline delay over first 96 noiseless bits, then inject AWGN
      while (total_bits < cfg_max_bits && !(total_bits >= cfg_min_bits && bit_errs >= cfg_target_errs)) begin
        logic b_in;
        real  y1, y2;
        b_in = next_u64()[0];
        conv_tx_bit   = b_in;
        conv_tx_valid = 1'b1;
        tx_hist       = {tx_hist[62:0], b_in};
        @(posedge clk);
        #1;
        if (conv_sym_valid) begin
          if (!delay_locked) begin
            vit_llr1 = conv_c1 ? 4'sd7 : -4'sd7;
            vit_llr2 = conv_c2 ? 4'sd7 : -4'sd7;
          end else begin
            y1       = (conv_c1 ? 1.0 : -1.0) + sigma_ch * next_gauss();
            y2       = (conv_c2 ? 1.0 : -1.0) + sigma_ch * next_gauss();
            vit_llr1 = quant_llr4(y1);
            vit_llr2 = quant_llr4(y2);
          end
          vit_in_valid = 1'b1;
        end else begin
          vit_in_valid = 1'b0;
        end
        if (vit_out_valid) begin
          if (!delay_locked && sent_cnt >= 64'd45) begin
            for (int d = 32; d <= 42; d++) begin
              if (vit_out_bit === tx_hist[d]) delay_hits[d] = delay_hits[d] + 1;
            end
            if (sent_cnt >= 64'd110) begin
              int unsigned best_d, best_h;
              best_d = 36; best_h = 0;
              for (int d = 32; d <= 42; d++) begin
                if (delay_hits[d] > best_h) begin
                  best_h = delay_hits[d];
                  best_d = d;
                end
              end
              if (best_h < 60) $fatal(1, "[SELF-CHECK FAIL][CONV] Viterbi delay lock failed (best_h=%0d)", best_h);
              vit_delay    = best_d;
              delay_locked = 1'b1;
            end
          end else if (delay_locked && sent_cnt >= 64'd160) begin
            total_bits = total_bits + 64'd1;
            if (vit_out_bit !== tx_hist[vit_delay]) begin
              bit_errs = bit_errs + 64'd1;
            end
          end
        end
        sent_cnt = sent_cnt + 64'd1;
      end
      conv_tx_valid = 1'b0;
      vit_in_valid  = 1'b0;
      total_frames  = total_bits / 64'd1024;
    end

    // =========================================================================
    // FEC_MODE 4: Downlink RS(255,223) t=16
    // =========================================================================
    else if (cfg_fec_mode == 4) begin
      int unsigned berr;
      bit          ferr;
      // Mandatory 1-frame noiseless alignment self-check
      run_rs_frame(0.0, berr, ferr);
      while (total_bits < cfg_max_bits && !(total_bits >= cfg_min_bits && bit_errs >= cfg_target_errs)) begin
        run_rs_frame(sigma_ch, berr, ferr);
        total_bits   = total_bits + 64'd1784;
        total_frames = total_frames + 64'd1;
        bit_errs     = bit_errs + 64'(berr);
        if (ferr) frame_errs = frame_errs + 64'd1;
      end
    end

    // =========================================================================
    // FEC_MODE 5: Downlink Concatenated RS(255,223) + Conv(K=7, r=1/2)
    // =========================================================================
    else if (cfg_fec_mode == 5) begin
      int unsigned berr;
      bit          ferr;
      // Mandatory 1-frame noiseless alignment self-check
      run_rs_conv_frame(0.0, berr, ferr);
      while (total_bits < cfg_max_bits && !(total_bits >= cfg_min_bits && bit_errs >= cfg_target_errs)) begin
        run_rs_conv_frame(sigma_ch, berr, ferr);
        total_bits   = total_bits + 64'd1784;
        total_frames = total_frames + 64'd1;
        bit_errs     = bit_errs + 64'(berr);
        if (ferr) frame_errs = frame_errs + 64'd1;
      end
    end

    begin
      real ber_val, fer_val;
      ber_val = (total_bits > 0)   ? (real'(bit_errs)   / real'(total_bits))   : 0.0;
      fer_val = (total_frames > 0) ? (real'(frame_errs) / real'(total_frames)) : 0.0;
      $display("FEC_BENCH_RESULT: {\"fec_mode\":%0d,\"ebn0_db\":%.2f,\"bits\":%0d,\"errors\":%0d,\"ber\":%.8e,\"frames\":%0d,\"frame_errors\":%0d,\"fer\":%.8e}",
        cfg_fec_mode, ebn0_db, total_bits, bit_errs, ber_val, total_frames, frame_errs, fer_val);
    end

    $finish;
  end

endmodule
