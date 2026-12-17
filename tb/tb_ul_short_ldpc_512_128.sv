// =============================================================================
// File Name   : tb_ul_short_ldpc_512_128.sv
// Description : Standalone Phase 6 Verification Testbench for Official CCSDS
//               231.0-B-4 Uplink Short-Block LDPC(128,64) & LDPC(512,256)
//               Encoder (ccsds_ul_short_ldpc_enc) & Unified Folded Row-Layered
//               L-NMS Decoder (ccsds_ul_short_ldpc_dec).
//
//               Strictly single-thread, non-automatic tasks (Vivado 2026.1.1
//               xsim safe; zero fork...join).
// =============================================================================
`timescale 1ns / 1ps

module tb_ul_short_ldpc_512_128;
  import ccsds_pkg::*;

  logic              clk;
  logic              rst_n;
  logic              mode_512;
  logic              rand_en;

  // Encoder ports
  logic [7:0]        enc_s_tdata;
  logic              enc_s_tvalid;
  logic              enc_s_tready;
  logic              enc_s_tlast;
  logic [7:0]        enc_m_tdata;
  logic              enc_m_tvalid;
  logic              enc_m_tlast;
  logic              enc_cb_bit;
  logic              enc_cb_start;
  logic              enc_cb_valid;
  logic              enc_cb_last;

  // Decoder ports
  logic signed [3:0] dec_cb_llr;
  logic              dec_cb_hard;
  logic              dec_cb_start;
  logic              dec_cb_valid;
  logic              dec_tail_det;
  logic              dec_conv_pulse;
  logic              dec_abort_pulse;
  logic [7:0]        dec_m_tdata;
  logic              dec_m_tvalid;
  logic              dec_m_tready;
  logic              dec_m_tlast;
  logic              dec_m_tabort;

  ccsds_ul_short_ldpc_enc u_enc (
    .clk              (clk),
    .rst_n            (rst_n),
    .ldpc_mode_512_en (mode_512),
    .tc_rand_en       (rand_en),
    .s_axis_tdata     (enc_s_tdata),
    .s_axis_tvalid    (enc_s_tvalid),
    .s_axis_tready    (enc_s_tready),
    .s_axis_tlast     (enc_s_tlast),
    .m_axis_tdata     (enc_m_tdata),
    .m_axis_tvalid    (enc_m_tvalid),
    .m_axis_tready    (1'b1),
    .m_axis_tlast     (enc_m_tlast),
    .cb_bit_out       (enc_cb_bit),
    .cb_start_out     (enc_cb_start),
    .cb_valid_out     (enc_cb_valid),
    .cb_last_out      (enc_cb_last)
  );

  ccsds_ul_short_ldpc_dec u_dec (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .ldpc_mode_512_en         (mode_512),
    .tc_derand_en             (rand_en),
    .cb_llr_in                (dec_cb_llr),
    .cb_hard_bit_in           (dec_cb_hard),
    .cb_start_pulse           (dec_cb_start),
    .cb_valid_in              (dec_cb_valid),
    .ldpc_tail_detected_pulse (dec_tail_det),
    .ldpc_converged_pulse     (dec_conv_pulse),
    .ldpc_uncorr_abort_pulse  (dec_abort_pulse),
    .m_axis_tdata             (dec_m_tdata),
    .m_axis_tvalid            (dec_m_tvalid),
    .m_axis_tready            (dec_m_tready),
    .m_axis_tlast             (dec_m_tlast),
    .m_axis_tabort            (dec_m_tabort)
  );

  initial clk = 1'b0;
  always #5 clk = ~clk;

  integer pass_cnt;
  integer fail_cnt;

  logic [7:0] tx_info  [0:31];
  logic       cw_bits  [0:511];
  logic [7:0] rx_info  [0:31];
  integer     cw_len;
  integer     rx_cnt;
  integer     conv_seen;
  integer     abort_seen;
  integer     tail_seen;
  integer     tlast_seen;
  integer     tabort_seen;

  task reset_all();
    begin
      rst_n        = 1'b0;
      mode_512     = 1'b0;
      rand_en      = 1'b0;
      enc_s_tdata  = 8'h00;
      enc_s_tvalid = 1'b0;
      enc_s_tlast  = 1'b0;
      dec_cb_llr   = 4'sd0;
      dec_cb_hard  = 1'b0;
      dec_cb_start = 1'b0;
      dec_cb_valid = 1'b0;
      dec_m_tready = 1'b1;
      repeat (6) @(posedge clk);
      @(negedge clk);
      rst_n = 1'b1;
      repeat (2) @(posedge clk);
    end
  endtask

  // Encode k_bytes (8 or 32) from tx_info[] into cw_bits[0..cw_len-1]
  task encode_block(input integer is_512, input integer use_rand);
    integer k_bytes, n_bits, tx_i, cyc;
    begin
      mode_512 = is_512[0];
      rand_en  = use_rand[0];
      k_bytes  = is_512 ? 32 : 8;
      n_bits   = is_512 ? 512 : 128;
      cw_len   = 0;
      tx_i     = 0;

      for (cyc = 0; cyc < 1200; cyc = cyc + 1) begin
        @(negedge clk);
        if (tx_i < k_bytes) begin
          enc_s_tvalid = 1'b1;
          enc_s_tdata  = tx_info[tx_i];
          enc_s_tlast  = (tx_i == (k_bytes - 1)) ? 1'b1 : 1'b0;
        end else begin
          enc_s_tvalid = 1'b0;
          enc_s_tdata  = 8'h00;
          enc_s_tlast  = 1'b0;
        end
        @(posedge clk);
        #1;
        if (enc_s_tvalid && enc_s_tready) begin
          tx_i = tx_i + 1;
        end
        if (enc_cb_valid && (cw_len < n_bits)) begin
          cw_bits[cw_len] = enc_cb_bit;
          cw_len          = cw_len + 1;
        end
        if (cw_len >= n_bits) begin
          cyc = 1200;
        end
      end
      @(negedge clk);
      enc_s_tvalid = 1'b0;
      enc_s_tlast  = 1'b0;
      repeat (2) @(posedge clk);
    end
  endtask

  // Stream cw_bits[0..n_bits-1] with controlled bit flips into u_dec & collect decoded bytes
  task decode_with_errors(
    input integer is_512,
    input integer use_rand,
    input integer n_flips,
    input integer flip_stride,
    input integer flip_offset,
    input integer flip_llr_mag, // e.g. 3 for soft flip, 7 for hard full-strength flip
    input integer first_block
  );
    integer n_bits, k_bytes, b, cyc, is_flipped;
    reg     ch_bit;
    integer ch_llr;
    begin
      mode_512    = is_512[0];
      rand_en     = use_rand[0];
      n_bits      = is_512 ? 512 : 128;
      k_bytes     = is_512 ? 32 : 8;
      rx_cnt      = 0;
      conv_seen   = 0;
      abort_seen  = 0;
      tail_seen   = 0;
      tlast_seen  = 0;
      tabort_seen = 0;

      for (b = 0; b < n_bits; b = b + 1) begin
        is_flipped = 0;
        if ((n_flips > 0) && (b >= flip_offset) && (((b - flip_offset) % flip_stride) == 0) &&
            (((b - flip_offset) / flip_stride) < n_flips)) begin
          is_flipped = 1;
        end
        ch_bit = is_flipped ? ~cw_bits[b] : cw_bits[b];
        ch_llr = is_flipped ? (ch_bit ? -flip_llr_mag : flip_llr_mag)
                            : (ch_bit ? -7 : 7);
        @(negedge clk);
        dec_cb_valid = 1'b1;
        dec_cb_start = (b == 0 && first_block != 0) ? 1'b1 : 1'b0;
        dec_cb_hard  = ch_bit;
        dec_cb_llr   = ch_llr[3:0];
        @(posedge clk);
        #1;
      end

      @(negedge clk);
      dec_cb_valid = 1'b0;
      dec_cb_start = 1'b0;

      // Wait for decode completion (convergence + k_bytes, or abort)
      for (cyc = 0; cyc < 20000; cyc = cyc + 1) begin
        @(posedge clk);
        #1;
        if (dec_conv_pulse)  conv_seen   = 1;
        if (dec_abort_pulse) abort_seen  = 1;
        if (dec_tail_det)    tail_seen   = 1;
        if (dec_m_tvalid) begin
          if (dec_m_tabort) begin
            tabort_seen = 1;
          end else if (dec_m_tlast) begin
            tlast_seen = 1;
          end else if (rx_cnt < 32) begin
            rx_info[rx_cnt] = dec_m_tdata;
            rx_cnt          = rx_cnt + 1;
          end
        end
        if ((rx_cnt >= k_bytes) || abort_seen || tail_seen) begin
          cyc = 20000;
        end
      end
      repeat (2) @(posedge clk);
    end
  endtask

  integer i, errs;
  logic [255:0] got_par256;
  logic [255:0] exp_row1_par;
  logic [127:0] tail128;

  initial begin
    pass_cnt     = 0;
    fail_cnt     = 0;
    exp_row1_par = 256'h1D21794A22761FAE_59945014257E130D_74D6054003794014_2DADEB9CA25EF12E;

    //-------------------------------------------------------------------------
    // T1: LDPC(128,64) Clean Encode -> Decode Loopback (0-iter early stop)
    //-------------------------------------------------------------------------
    reset_all();
    for (i = 0; i < 8; i = i + 1) tx_info[i] = 8'hA0 + i[7:0];
    encode_block(0, 0);
    decode_with_errors(0, 0, 0, 1, 0, 7, 1);
    errs = 0;
    for (i = 0; i < 8; i = i + 1) if (rx_info[i] !== tx_info[i]) errs = errs + 1;
    if ((cw_len == 128) && conv_seen && !abort_seen && (rx_cnt == 8) && (errs == 0)) begin
      $display("[PASS] T1: LDPC(128,64) Clean Encode->Decode Loopback (8/8B exact)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T1: cw_len=%0d conv=%0d abort=%0d rx_cnt=%0d errs=%0d", cw_len, conv_seen, abort_seen, rx_cnt, errs);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T2: LDPC(128,64) Noisy (6 soft-flipped bits) + TC Randomizer/De-Randomizer
    //-------------------------------------------------------------------------
    reset_all();
    for (i = 0; i < 8; i = i + 1) tx_info[i] = 8'h5C ^ (i[7:0] * 8'h1B);
    encode_block(0, 1);
    decode_with_errors(0, 1, 6, 19, 3, 3, 1);
    errs = 0;
    for (i = 0; i < 8; i = i + 1) if (rx_info[i] !== tx_info[i]) errs = errs + 1;
    if (conv_seen && !abort_seen && (rx_cnt == 8) && (errs == 0)) begin
      $display("[PASS] T2: LDPC(128,64) 6 Soft-Flipped Bits + TC Randomizer (8/8B exact)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T2: conv=%0d abort=%0d rx_cnt=%0d errs=%0d", conv_seen, abort_seen, rx_cnt, errs);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T3: LDPC(512,256) Official CCSDS 231.0-B-4 Table 4-2 Golden Row-1 Vector
    //-------------------------------------------------------------------------
    reset_all();
    for (i = 0; i < 32; i = i + 1) tx_info[i] = (i == 0) ? 8'h80 : 8'h00;
    encode_block(1, 0);
    for (i = 0; i < 256; i = i + 1) got_par256[255 - i] = cw_bits[256 + i];
    decode_with_errors(1, 0, 0, 1, 0, 7, 1);
    errs = 0;
    for (i = 0; i < 32; i = i + 1) if (rx_info[i] !== tx_info[i]) errs = errs + 1;
    if ((cw_len == 512) && (got_par256 === exp_row1_par) && conv_seen && !abort_seen && (rx_cnt == 32) && (errs == 0)) begin
      $display("[PASS] T3: LDPC(512,256) Golden CCSDS 231.0-B-4 Table 4-2 Row-1 Vector Exact + 32/32B Clean Decode");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T3: cw_len=%0d par_match=%0d conv=%0d rx_cnt=%0d errs=%0d",
               cw_len, (got_par256 === exp_row1_par), conv_seen, rx_cnt, errs);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T4: LDPC(512,256) Noisy (20 soft-flipped bits) + TC Randomizer/De-Randomizer
    //-------------------------------------------------------------------------
    reset_all();
    for (i = 0; i < 32; i = i + 1) tx_info[i] = 8'h3A ^ (i[7:0] * 8'h2D + 8'h71);
    encode_block(1, 1);
    decode_with_errors(1, 1, 20, 23, 5, 3, 1);
    errs = 0;
    for (i = 0; i < 32; i = i + 1) if (rx_info[i] !== tx_info[i]) errs = errs + 1;
    if (conv_seen && !abort_seen && (rx_cnt == 32) && (errs == 0)) begin
      $display("[PASS] T4: LDPC(512,256) 20 Soft-Flipped Bits + TC Randomizer (32/32B exact)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T4: conv=%0d abort=%0d rx_cnt=%0d errs=%0d", conv_seen, abort_seen, rx_cnt, errs);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T5: LDPC(512,256) Noisy (10 Hard Full-Strength +-7 Bit Flips)
    //-------------------------------------------------------------------------
    reset_all();
    for (i = 0; i < 32; i = i + 1) tx_info[i] = 8'hC5 + (i[7:0] * 8'h07);
    encode_block(1, 0);
    decode_with_errors(1, 0, 10, 47, 11, 7, 1);
    errs = 0;
    for (i = 0; i < 32; i = i + 1) if (rx_info[i] !== tx_info[i]) errs = errs + 1;
    if (conv_seen && !abort_seen && (rx_cnt == 32) && (errs == 0)) begin
      $display("[PASS] T5: LDPC(512,256) 10 Hard Full-Strength (+-7) Bit Flips Corrected (32/32B exact)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T5: conv=%0d abort=%0d rx_cnt=%0d errs=%0d", conv_seen, abort_seen, rx_cnt, errs);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T6: LDPC(512,256) 128-Bit Tail Sequence Detection (with 3 channel bit errors)
    //-------------------------------------------------------------------------
    reset_all();
    mode_512 = 1'b1;
    rand_en  = 1'b0;
    // Start a CLTU with 1 valid codeblock, then send 128-bit Tail Sequence (3 bit errors)
    for (i = 0; i < 32; i = i + 1) tx_info[i] = 8'h11 + i[7:0];
    encode_block(1, 0);
    decode_with_errors(1, 0, 0, 1, 0, 7, 1);
    tail128 = {64'h5555_5555_5555_5555, CLTU_TAIL_SEQ_LDPC_55} ^ 128'h0000_0001_0000_0000_0010_0000_0000_0004;
    tail_seen = 0; tlast_seen = 0; tabort_seen = 0;
    for (i = 0; i < 128; i = i + 1) begin
      @(negedge clk);
      dec_cb_valid = 1'b1;
      dec_cb_start = 1'b0;
      dec_cb_hard  = tail128[127 - i];
      dec_cb_llr   = tail128[127 - i] ? -4'sd7 : 4'sd7;
      @(posedge clk);
      #1;
      if (dec_tail_det) tail_seen = 1;
      if (dec_m_tvalid && dec_m_tlast) tlast_seen = 1;
      if (dec_m_tvalid && dec_m_tabort) tabort_seen = 1;
    end
    @(negedge clk);
    dec_cb_valid = 1'b0;
    repeat (4) begin
      @(posedge clk);
      #1;
      if (dec_tail_det) tail_seen = 1;
      if (dec_m_tvalid && dec_m_tlast) tlast_seen = 1;
      if (dec_m_tvalid && dec_m_tabort) tabort_seen = 1;
    end
    if (tail_seen && tlast_seen && !tabort_seen) begin
      $display("[PASS] T6: LDPC(512,256) 128-Bit Tail Sequence Detected (3 bit errors tolerated, clean tlast)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T6: tail=%0d tlast=%0d tabort=%0d", tail_seen, tlast_seen, tabort_seen);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T7: LDPC(512,256) Uncorrectable Codeword (120 hard bit flips) -> Fail-Fast Abort
    //-------------------------------------------------------------------------
    reset_all();
    for (i = 0; i < 32; i = i + 1) tx_info[i] = 8'hF0 ^ i[7:0];
    encode_block(1, 0);
    decode_with_errors(1, 0, 120, 4, 0, 7, 1);
    if (!conv_seen && abort_seen && tabort_seen && (rx_cnt == 0)) begin
      $display("[PASS] T7: LDPC(512,256) Uncorrectable Codeword (120 flips) -> Fail-Fast Abort (0 bytes leaked)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T7: conv=%0d abort=%0d tabort=%0d rx_cnt=%0d", conv_seen, abort_seen, tabort_seen, rx_cnt);
      fail_cnt = fail_cnt + 1;
    end

    $display("======================================================================");
    $display("[TB-UL-LDPC-512-128] COMPLETE: %0d PASS / %0d FAIL", pass_cnt, fail_cnt);
    $display("======================================================================");
    if (fail_cnt != 0) $fatal(1, "Phase 6 UL LDPC(512,256)/(128,64) testbench failed!");
    $finish;
  end
endmodule
