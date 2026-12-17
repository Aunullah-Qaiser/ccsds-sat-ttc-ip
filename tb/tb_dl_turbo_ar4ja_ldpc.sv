// =============================================================================
// File Name   : tb_dl_turbo_ar4ja_ldpc.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Vivado xsim Single-Thread Safe)
// Description : Standalone Phase 7 Verification Testbench for Official
//               CCSDS 131.0-B-5 Downlink FEC Codecs:
//                 T1: AR4JA LDPC(2048,1024) Golden First-Row + Clean Loopback
//                 T2: AR4JA LDPC(2048,1024) 60 Soft-Flipped Bits Corrected
//                 T3: AR4JA LDPC(2048,1024) 25 Hard (+-7) Bit Flips Corrected
//                 T4: AR4JA LDPC(2048,1024) Uncorrectable Noise Detection
//                 T5: CCSDS Turbo Rate 1/2 (k=1784, n=3576) 80 Soft Flips
//                 T6: CCSDS Turbo Rate 1/3 (k=1784, n=5364) 150 Soft Flips
//                 T7: CCSDS Turbo Rate 1/4 (200 Flips) & Rate 1/6 (300 Flips)
//                 T8: Unified ccsds_dl_turbo_ldpc_enc Wrapper (Modes 0, 1, 2)
// =============================================================================
`timescale 1ns / 1ps

module tb_dl_turbo_ar4ja_ldpc;
  import ccsds_pkg::*;

  logic clk;
  logic rst_n;

  initial clk = 1'b0;
  always #5 clk = ~clk;

  // ---------------------------------------------------------------------------
  // DUT 1 & 2: AR4JA LDPC(2048,1024) Encoder & Folded L-NMS Decoder
  // ---------------------------------------------------------------------------
  logic [7:0]        ar_enc_s_tdata;
  logic              ar_enc_s_tvalid;
  logic              ar_enc_s_tready;
  logic              ar_enc_s_tlast;
  logic [7:0]        ar_enc_m_tdata;
  logic              ar_enc_m_tvalid;
  logic              ar_enc_m_tready;
  logic              ar_enc_m_tlast;

  logic signed [3:0] ar_dec_s_llr;
  logic              ar_dec_s_tvalid;
  logic              ar_dec_s_tready;
  logic              ar_dec_s_tlast;
  logic [7:0]        ar_dec_m_tdata;
  logic              ar_dec_m_tvalid;
  logic              ar_dec_m_tready;
  logic              ar_dec_m_tlast;
  logic              ar_dec_done;
  logic              ar_dec_fail;
  logic [5:0]        ar_dec_iters;

  ccsds_dl_ar4ja_ldpc_enc u_ar4ja_enc (
    .clk           (clk),
    .rst_n         (rst_n),
    .s_axis_tdata  (ar_enc_s_tdata),
    .s_axis_tvalid (ar_enc_s_tvalid),
    .s_axis_tready (ar_enc_s_tready),
    .s_axis_tlast  (ar_enc_s_tlast),
    .m_axis_tdata  (ar_enc_m_tdata),
    .m_axis_tvalid (ar_enc_m_tvalid),
    .m_axis_tready (ar_enc_m_tready),
    .m_axis_tlast  (ar_enc_m_tlast)
  );

  ccsds_dl_ar4ja_ldpc_dec #(
    .DEFAULT_MAX_ITER (25)
  ) u_ar4ja_dec (
    .clk            (clk),
    .rst_n          (rst_n),
    .max_iter_cfg   (6'd25),
    .s_axis_llr     (ar_dec_s_llr),
    .s_axis_tvalid  (ar_dec_s_tvalid),
    .s_axis_tready  (ar_dec_s_tready),
    .s_axis_tlast   (ar_dec_s_tlast),
    .m_axis_tdata   (ar_dec_m_tdata),
    .m_axis_tvalid  (ar_dec_m_tvalid),
    .m_axis_tready  (ar_dec_m_tready),
    .m_axis_tlast   (ar_dec_m_tlast),
    .dec_done_pulse (ar_dec_done),
    .dec_fail       (ar_dec_fail),
    .dec_iters_used (ar_dec_iters)
  );

  // ---------------------------------------------------------------------------
  // DUT 3 & 4: CCSDS 131.0-B-5 Turbo Encoder & Max-Log-MAP BCJR Decoder (k=1784)
  // ---------------------------------------------------------------------------
  logic [1:0]        tb_rate_cfg;
  logic [7:0]        tb_enc_s_tdata;
  logic              tb_enc_s_tvalid;
  logic              tb_enc_s_tready;
  logic              tb_enc_s_tlast;
  logic              tb_enc_m_bit;
  logic              tb_enc_m_valid;
  logic              tb_enc_m_ready;
  logic              tb_enc_m_last;

  logic signed [3:0] tb_dec_s_llr;
  logic              tb_dec_s_tvalid;
  logic              tb_dec_s_tready;
  logic              tb_dec_s_tlast;
  logic [7:0]        tb_dec_m_tdata;
  logic              tb_dec_m_tvalid;
  logic              tb_dec_m_tready;
  logic              tb_dec_m_tlast;
  logic              tb_dec_done;

  ccsds_dl_turbo_enc #(
    .K_BITS (1784)
  ) u_turbo_enc (
    .clk           (clk),
    .rst_n         (rst_n),
    .rate_cfg      (tb_rate_cfg),
    .s_axis_tdata  (tb_enc_s_tdata),
    .s_axis_tvalid (tb_enc_s_tvalid),
    .s_axis_tready (tb_enc_s_tready),
    .s_axis_tlast  (tb_enc_s_tlast),
    .m_sym_bit     (tb_enc_m_bit),
    .m_sym_valid   (tb_enc_m_valid),
    .m_sym_ready   (tb_enc_m_ready),
    .m_sym_last    (tb_enc_m_last)
  );

  ccsds_dl_turbo_dec #(
    .K_BITS           (1784),
    .DEFAULT_MAX_ITER (6)
  ) u_turbo_dec (
    .clk            (clk),
    .rst_n          (rst_n),
    .rate_cfg       (tb_rate_cfg),
    .max_iter_cfg   (4'd6),
    .s_llr_tdata    (tb_dec_s_llr),
    .s_llr_tvalid   (tb_dec_s_tvalid),
    .s_llr_tready   (tb_dec_s_tready),
    .s_llr_tlast    (tb_dec_s_tlast),
    .m_axis_tdata   (tb_dec_m_tdata),
    .m_axis_tvalid  (tb_dec_m_tvalid),
    .m_axis_tready  (tb_dec_m_tready),
    .m_axis_tlast   (tb_dec_m_tlast),
    .dec_done_pulse (tb_dec_done)
  );

  // ---------------------------------------------------------------------------
  // DUT 5: Unified ccsds_dl_turbo_ldpc_enc Wrapper (PARITY_BYTES = 8)
  // ---------------------------------------------------------------------------
  logic [3:0] wr_fec_mode;
  logic [7:0] wr_s_tdata;
  logic       wr_s_tvalid;
  logic       wr_s_tready;
  logic       wr_s_tlast;
  logic [7:0] wr_m_tdata;
  logic       wr_m_tvalid;
  logic       wr_m_tready;
  logic       wr_m_tlast;

  ccsds_dl_turbo_ldpc_enc #(
    .PARITY_BYTES (8)
  ) u_wrap_enc (
    .clk           (clk),
    .rst_n         (rst_n),
    .fec_mode_cfg  (wr_fec_mode),
    .s_axis_tdata  (wr_s_tdata),
    .s_axis_tvalid (wr_s_tvalid),
    .s_axis_tready (wr_s_tready),
    .s_axis_tlast  (wr_s_tlast),
    .m_axis_tdata  (wr_m_tdata),
    .m_axis_tvalid (wr_m_tvalid),
    .m_axis_tready (wr_m_tready),
    .m_axis_tlast  (wr_m_tlast)
  );

  // Shared testbench buffers
  logic [7:0]        ar_in_bytes  [0:127];
  logic [7:0]        ar_cw_bytes  [0:255];
  logic signed [3:0] ar_llr_buf   [0:2047];
  logic [7:0]        ar_out_bytes [0:127];

  logic [7:0]        tb_in_bytes  [0:222];
  logic              tb_cw_bits   [0:10727];
  logic signed [3:0] tb_llr_buf   [0:10727];
  logic [7:0]        tb_out_bytes [0:222];

  logic [7:0]        wr_out_bytes [0:511];

  int pass_cnt;
  int fail_cnt;

  task reset_all();
    begin
      rst_n           = 1'b0;
      ar_enc_s_tdata  = 8'h00;
      ar_enc_s_tvalid = 1'b0;
      ar_enc_s_tlast  = 1'b0;
      ar_enc_m_tready = 1'b1;
      ar_dec_s_llr    = 4'sd0;
      ar_dec_s_tvalid = 1'b0;
      ar_dec_s_tlast  = 1'b0;
      ar_dec_m_tready = 1'b1;
      tb_rate_cfg     = 2'd0;
      tb_enc_s_tdata  = 8'h00;
      tb_enc_s_tvalid = 1'b0;
      tb_enc_s_tlast  = 1'b0;
      tb_enc_m_ready  = 1'b1;
      tb_dec_s_llr    = 4'sd0;
      tb_dec_s_tvalid = 1'b0;
      tb_dec_s_tlast  = 1'b0;
      tb_dec_m_tready = 1'b1;
      wr_fec_mode     = 4'd0;
      wr_s_tdata      = 8'h00;
      wr_s_tvalid     = 1'b0;
      wr_s_tlast      = 1'b0;
      wr_m_tready     = 1'b1;
      repeat (6) @(posedge clk);
      @(negedge clk);
      rst_n = 1'b1;
      repeat (2) @(posedge clk);
    end
  endtask

  // Single-thread AR4JA encode (128B -> 256B)
  task run_ar4ja_encode();
    int in_idx, out_idx, guard;
    begin
      in_idx  = 0;
      out_idx = 0;
      guard   = 0;
      while (out_idx < 256 && guard < 20000) begin
        @(negedge clk);
        if (in_idx < 128) begin
          ar_enc_s_tdata  = ar_in_bytes[in_idx];
          ar_enc_s_tvalid = 1'b1;
          ar_enc_s_tlast  = (in_idx == 127);
        end else begin
          ar_enc_s_tvalid = 1'b0;
          ar_enc_s_tlast  = 1'b0;
        end
        @(posedge clk);
        if (ar_enc_s_tvalid && ar_enc_s_tready) begin
          in_idx = in_idx + 1;
        end
        if (ar_enc_m_tvalid && ar_enc_m_tready) begin
          ar_cw_bytes[out_idx] = ar_enc_m_tdata;
          out_idx = out_idx + 1;
        end
        guard = guard + 1;
      end
      @(negedge clk);
      ar_enc_s_tvalid = 1'b0;
      ar_enc_s_tlast  = 1'b0;
    end
  endtask

  // Single-thread AR4JA decode (2048 LLRs -> 128B)
  task run_ar4ja_decode(output logic fail_out, output logic [5:0] iters_out);
    int in_idx, out_idx, guard;
    begin
      in_idx    = 0;
      out_idx   = 0;
      guard     = 0;
      fail_out  = 1'b0;
      iters_out = 6'd0;
      while (out_idx < 128 && guard < 800000) begin
        @(negedge clk);
        if (in_idx < 2048) begin
          ar_dec_s_llr    = ar_llr_buf[in_idx];
          ar_dec_s_tvalid = 1'b1;
          ar_dec_s_tlast  = (in_idx == 2047);
        end else begin
          ar_dec_s_tvalid = 1'b0;
          ar_dec_s_tlast  = 1'b0;
        end
        @(posedge clk);
        if (ar_dec_s_tvalid && ar_dec_s_tready) begin
          in_idx = in_idx + 1;
        end
        if (ar_dec_done) begin
          fail_out  = ar_dec_fail;
          iters_out = ar_dec_iters;
        end
        if (ar_dec_m_tvalid && ar_dec_m_tready) begin
          ar_out_bytes[out_idx] = ar_dec_m_tdata;
          out_idx = out_idx + 1;
        end
        guard = guard + 1;
      end
      @(negedge clk);
      ar_dec_s_tvalid = 1'b0;
      ar_dec_s_tlast  = 1'b0;
    end
  endtask

  // Single-thread Turbo encode (223B -> n_syms bits)
  task run_turbo_encode(input logic [1:0] r_cfg, input int n_syms, output int got_syms);
    int in_idx, out_idx, guard;
    begin
      tb_rate_cfg = r_cfg;
      in_idx      = 0;
      out_idx     = 0;
      guard       = 0;
      while (out_idx < n_syms && guard < 100000) begin
        @(negedge clk);
        if (in_idx < 223) begin
          tb_enc_s_tdata  = tb_in_bytes[in_idx];
          tb_enc_s_tvalid = 1'b1;
          tb_enc_s_tlast  = (in_idx == 222);
        end else begin
          tb_enc_s_tvalid = 1'b0;
          tb_enc_s_tlast  = 1'b0;
        end
        @(posedge clk);
        if (tb_enc_s_tvalid && tb_enc_s_tready) begin
          in_idx = in_idx + 1;
        end
        if (tb_enc_m_valid && tb_enc_m_ready) begin
          tb_cw_bits[out_idx] = tb_enc_m_bit;
          out_idx = out_idx + 1;
        end
        guard = guard + 1;
      end
      @(negedge clk);
      tb_enc_s_tvalid = 1'b0;
      tb_enc_s_tlast  = 1'b0;
      got_syms = out_idx;
    end
  endtask

  // Single-thread Turbo decode (n_syms LLRs -> 223B)
  task run_turbo_decode(input logic [1:0] r_cfg, input int n_syms, output int got_bytes);
    int in_idx, out_idx, guard;
    begin
      tb_rate_cfg = r_cfg;
      in_idx      = 0;
      out_idx     = 0;
      guard       = 0;
      while (out_idx < 223 && guard < 200000) begin
        @(negedge clk);
        if (in_idx < n_syms) begin
          tb_dec_s_llr    = tb_llr_buf[in_idx];
          tb_dec_s_tvalid = 1'b1;
          tb_dec_s_tlast  = (in_idx == n_syms - 1);
        end else begin
          tb_dec_s_tvalid = 1'b0;
          tb_dec_s_tlast  = 1'b0;
        end
        @(posedge clk);
        if (tb_dec_s_tvalid && tb_dec_s_tready) begin
          in_idx = in_idx + 1;
        end
        if (tb_dec_m_tvalid && tb_dec_m_tready) begin
          tb_out_bytes[out_idx] = tb_dec_m_tdata;
          out_idx = out_idx + 1;
        end
        guard = guard + 1;
      end
      @(negedge clk);
      tb_dec_s_tvalid = 1'b0;
      tb_dec_s_tlast  = 1'b0;
      got_bytes = out_idx;
    end
  endtask

  // Fill AR4JA LLR buffer from codeword bytes
  task ar_cw_to_llr();
    int i, b;
    begin
      for (i = 0; i < 256; i++) begin
        for (b = 0; b < 8; b++) begin
          ar_llr_buf[i*8 + b] = ar_cw_bytes[i][7 - b] ? -4'sd7 : 4'sd7;
        end
      end
    end
  endtask

  // Fill Turbo LLR buffer from codeword bits
  task tb_cw_to_llr(input int n_syms);
    int i;
    begin
      for (i = 0; i < n_syms; i++) begin
        tb_llr_buf[i] = tb_cw_bits[i] ? -4'sd7 : 4'sd7;
      end
    end
  endtask

  initial begin
    int i, errs, errs2, n_got, b_got, pos, in_cnt, out_cnt, guard;
    logic dfail;
    logic [5:0] diters;
    logic [127:0] par_first16;
    logic [63:0]  m0_par64;

    pass_cnt = 0;
    fail_cnt = 0;
    reset_all();

    // =========================================================================
    // T1: AR4JA LDPC(2048,1024) Golden First-Row + Clean Encode->Decode Loopback
    // =========================================================================
    for (i = 0; i < 128; i++) ar_in_bytes[i] = 8'h00;
    ar_in_bytes[0] = 8'h80; // Bit 0 = 1 -> parity must equal exact W_tx row 0!
    run_ar4ja_encode();
    par_first16 = {
      ar_cw_bytes[128], ar_cw_bytes[129], ar_cw_bytes[130], ar_cw_bytes[131],
      ar_cw_bytes[132], ar_cw_bytes[133], ar_cw_bytes[134], ar_cw_bytes[135],
      ar_cw_bytes[136], ar_cw_bytes[137], ar_cw_bytes[138], ar_cw_bytes[139],
      ar_cw_bytes[140], ar_cw_bytes[141], ar_cw_bytes[142], ar_cw_bytes[143]
    };

    // Now encode a pseudo-random 128B frame and decode clean
    for (i = 0; i < 128; i++) ar_in_bytes[i] = 8'((i * 37 + 8'h5A) & 8'hFF);
    run_ar4ja_encode();
    ar_cw_to_llr();
    run_ar4ja_decode(dfail, diters);
    errs = 0;
    for (i = 0; i < 128; i++) if (ar_out_bytes[i] !== ar_in_bytes[i]) errs = errs + 1;

    if (par_first16 === 128'hCFA794F49FA5A0D88BB31D8FCA7EA8BB && !dfail && diters == 6'd1 && errs == 0) begin
      $display("[PASS] T1: AR4JA LDPC(2048,1024) Golden W_tx Row-0 Exact + Clean Loopback (128/128B, iters=%0d)", diters);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T1: par0=%032h fail=%0b iters=%0d errs=%0d", par_first16, dfail, diters, errs);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T2: AR4JA LDPC(2048,1024) 60 Soft-Flipped Bits Corrected
    // =========================================================================
    ar_cw_to_llr();
    for (i = 0; i < 60; i++) begin
      pos = (i * 33 + 11) % 2048;
      ar_llr_buf[pos] = (ar_llr_buf[pos] > 0) ? -4'sd2 : 4'sd2;
    end
    run_ar4ja_decode(dfail, diters);
    errs = 0;
    for (i = 0; i < 128; i++) if (ar_out_bytes[i] !== ar_in_bytes[i]) errs = errs + 1;

    if (!dfail && errs == 0) begin
      $display("[PASS] T2: AR4JA LDPC(2048,1024) 60 Soft-Flipped Bits Corrected (128/128B exact, iters=%0d)", diters);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T2: fail=%0b iters=%0d errs=%0d", dfail, diters, errs);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T3: AR4JA LDPC(2048,1024) 25 Hard Full-Strength (+-7) Bit Flips Corrected
    // =========================================================================
    ar_cw_to_llr();
    for (i = 0; i < 25; i++) begin
      pos = (i * 79 + 19) % 2048;
      ar_llr_buf[pos] = -ar_llr_buf[pos];
    end
    run_ar4ja_decode(dfail, diters);
    errs = 0;
    for (i = 0; i < 128; i++) if (ar_out_bytes[i] !== ar_in_bytes[i]) errs = errs + 1;

    if (!dfail && errs == 0) begin
      $display("[PASS] T3: AR4JA LDPC(2048,1024) 25 Hard Full-Strength (+-7) Bit Flips Corrected (128/128B, iters=%0d)", diters);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T3: fail=%0b iters=%0d errs=%0d", dfail, diters, errs);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T4: AR4JA LDPC(2048,1024) Uncorrectable Noise Properly Flagged
    // =========================================================================
    ar_cw_to_llr();
    for (i = 0; i < 400; i++) begin
      pos = (i * 5 + 3) % 2048;
      ar_llr_buf[pos] = -ar_llr_buf[pos];
    end
    run_ar4ja_decode(dfail, diters);
    if (dfail && diters == 6'd25) begin
      $display("[PASS] T4: AR4JA LDPC(2048,1024) Uncorrectable Noise Flagged (dec_fail=1, iters=%0d)", diters);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T4: fail=%0b iters=%0d", dfail, diters);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T5: CCSDS 131.0-B-5 Turbo Rate 1/2 (k=1784, n=3576) 80 Soft Flips
    // =========================================================================
    for (i = 0; i < 223; i++) tb_in_bytes[i] = 8'((i * 53 + 8'hA3) & 8'hFF);
    run_turbo_encode(2'd0, 3576, n_got);
    tb_cw_to_llr(3576);
    for (i = 0; i < 80; i++) begin
      pos = (i * 43 + 7) % 3576;
      tb_llr_buf[pos] = (tb_llr_buf[pos] > 0) ? -4'sd2 : 4'sd2;
    end
    run_turbo_decode(2'd0, 3576, b_got);
    errs = 0;
    for (i = 0; i < 223; i++) if (tb_out_bytes[i] !== tb_in_bytes[i]) errs = errs + 1;

    if (n_got == 3576 && b_got == 223 && errs == 0) begin
      $display("[PASS] T5: CCSDS Turbo Rate 1/2 (k=1784, n=3576) 80 Soft-Flipped Bits Corrected (223/223B exact)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T5: n_got=%0d b_got=%0d errs=%0d", n_got, b_got, errs);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T6: CCSDS 131.0-B-5 Turbo Rate 1/3 (k=1784, n=5364) 150 Soft Flips
    // =========================================================================
    run_turbo_encode(2'd1, 5364, n_got);
    tb_cw_to_llr(5364);
    for (i = 0; i < 150; i++) begin
      pos = (i * 35 + 13) % 5364;
      tb_llr_buf[pos] = (tb_llr_buf[pos] > 0) ? -4'sd2 : 4'sd2;
    end
    run_turbo_decode(2'd1, 5364, b_got);
    errs = 0;
    for (i = 0; i < 223; i++) if (tb_out_bytes[i] !== tb_in_bytes[i]) errs = errs + 1;

    if (n_got == 5364 && b_got == 223 && errs == 0) begin
      $display("[PASS] T6: CCSDS Turbo Rate 1/3 (k=1784, n=5364) 150 Soft-Flipped Bits Corrected (223/223B exact)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T6: n_got=%0d b_got=%0d errs=%0d", n_got, b_got, errs);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T7: CCSDS 131.0-B-5 Turbo Rate 1/4 (200 Flips) & Rate 1/6 (300 Flips)
    // =========================================================================
    run_turbo_encode(2'd2, 7152, n_got);
    tb_cw_to_llr(7152);
    for (i = 0; i < 200; i++) begin
      pos = (i * 35 + 5) % 7152;
      tb_llr_buf[pos] = (tb_llr_buf[pos] > 0) ? -4'sd2 : 4'sd2;
    end
    run_turbo_decode(2'd2, 7152, b_got);
    errs = 0;
    for (i = 0; i < 223; i++) if (tb_out_bytes[i] !== tb_in_bytes[i]) errs = errs + 1;

    run_turbo_encode(2'd3, 10728, n_got);
    tb_cw_to_llr(10728);
    for (i = 0; i < 300; i++) begin
      pos = (i * 35 + 9) % 10728;
      tb_llr_buf[pos] = (tb_llr_buf[pos] > 0) ? -4'sd2 : 4'sd2;
    end
    run_turbo_decode(2'd3, 10728, b_got);
    errs2 = 0;
    for (i = 0; i < 223; i++) if (tb_out_bytes[i] !== tb_in_bytes[i]) errs2 = errs2 + 1;

    if (errs == 0 && errs2 == 0) begin
      $display("[PASS] T7: CCSDS Turbo Rate 1/4 (200 Flips) & Rate 1/6 (300 Flips) Both 223/223B Exact");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T7: r1/4_errs=%0d r1/6_errs=%0d", errs, errs2);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T8: Unified ccsds_dl_turbo_ldpc_enc Wrapper (Mode 0, Mode 1, Mode 2)
    // =========================================================================
    // Mode 0: LDPC(128,64) golden bit-0 -> parity = 64'h0E69166BEF4C0BC2
    wr_fec_mode = 4'd0;
    in_cnt = 0; out_cnt = 0; guard = 0;
    while (out_cnt < 16 && guard < 2000) begin
      @(negedge clk);
      if (in_cnt < 8) begin
        wr_s_tdata  = (in_cnt == 0) ? 8'h80 : 8'h00;
        wr_s_tvalid = 1'b1;
        wr_s_tlast  = (in_cnt == 7);
      end else begin
        wr_s_tvalid = 1'b0;
        wr_s_tlast  = 1'b0;
      end
      @(posedge clk);
      if (wr_s_tvalid && wr_s_tready) in_cnt = in_cnt + 1;
      if (wr_m_tvalid && wr_m_tready) begin
        wr_out_bytes[out_cnt] = wr_m_tdata;
        out_cnt = out_cnt + 1;
      end
      guard = guard + 1;
    end
    @(negedge clk); wr_s_tvalid = 1'b0; wr_s_tlast = 1'b0;
    m0_par64 = {wr_out_bytes[8], wr_out_bytes[9], wr_out_bytes[10], wr_out_bytes[11],
                wr_out_bytes[12], wr_out_bytes[13], wr_out_bytes[14], wr_out_bytes[15]};

    // Mode 1: AR4JA LDPC(2048,1024) bit-exact match against standalone encoder
    wr_fec_mode = 4'd1;
    in_cnt = 0; out_cnt = 0; guard = 0;
    while (out_cnt < 256 && guard < 20000) begin
      @(negedge clk);
      if (in_cnt < 128) begin
        wr_s_tdata  = ar_in_bytes[in_cnt];
        wr_s_tvalid = 1'b1;
        wr_s_tlast  = (in_cnt == 127);
      end else begin
        wr_s_tvalid = 1'b0;
        wr_s_tlast  = 1'b0;
      end
      @(posedge clk);
      if (wr_s_tvalid && wr_s_tready) in_cnt = in_cnt + 1;
      if (wr_m_tvalid && wr_m_tready) begin
        wr_out_bytes[out_cnt] = wr_m_tdata;
        out_cnt = out_cnt + 1;
      end
      guard = guard + 1;
    end
    @(negedge clk); wr_s_tvalid = 1'b0; wr_s_tlast = 1'b0;
    errs = 0;
    for (i = 0; i < 256; i++) if (wr_out_bytes[i] !== ar_cw_bytes[i]) errs = errs + 1;

    // Mode 2: Turbo Rate 1/2 (447 packed bytes)
    wr_fec_mode = 4'd2;
    in_cnt = 0; out_cnt = 0; guard = 0;
    while (out_cnt < 447 && guard < 100000) begin
      @(negedge clk);
      if (in_cnt < 223) begin
        wr_s_tdata  = tb_in_bytes[in_cnt];
        wr_s_tvalid = 1'b1;
        wr_s_tlast  = (in_cnt == 222);
      end else begin
        wr_s_tvalid = 1'b0;
        wr_s_tlast  = 1'b0;
      end
      @(posedge clk);
      if (wr_s_tvalid && wr_s_tready) in_cnt = in_cnt + 1;
      if (wr_m_tvalid && wr_m_tready) begin
        wr_out_bytes[out_cnt] = wr_m_tdata;
        out_cnt = out_cnt + 1;
      end
      guard = guard + 1;
    end
    @(negedge clk); wr_s_tvalid = 1'b0; wr_s_tlast = 1'b0;

    if (m0_par64 === 64'h0E69166BEF4C0BC2 && errs == 0 && out_cnt == 447) begin
      $display("[PASS] T8: Unified ccsds_dl_turbo_ldpc_enc Wrapper (Mode 0 LDPC128 + Mode 1 AR4JA + Mode 2 Turbo 1/2)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T8: m0_par64=%016h ar4ja_errs=%0d turbo_bytes=%0d", m0_par64, errs, out_cnt);
      fail_cnt = fail_cnt + 1;
    end

    $display("======================================================================");
    $display("[TB-DL-TURBO-AR4JA-LDPC] COMPLETE: %0d PASS / %0d FAIL", pass_cnt, fail_cnt);
    $display("======================================================================");
    if (fail_cnt != 0) $fatal(1, "Phase 7 DL Turbo / AR4JA LDPC verification failed!");
    $finish;
  end

endmodule : tb_dl_turbo_ar4ja_ldpc
