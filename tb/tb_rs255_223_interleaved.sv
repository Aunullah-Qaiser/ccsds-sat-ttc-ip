//=============================================================================
// File Name   : tb_rs255_223_interleaved.sv
// Project     : CCSDS-SAT-TTC-IP (Phase 1 Interleaved RS(255,223) Verification)
// Standard    : CCSDS 131.0-B-5 (I in {1,2,3,4,5,8}, Q in [0..222])
// Description : Standalone encoder-to-decoder interleaved RS(255,223) stress
//               testbench (zero fork/join for 100% Vivado xsim stability)
//               verifying:
//                 1. Clean frames across I in {1,2,3,4,5,8} & Q in {0,100,195}
//                 2. Maximum consecutive burst error correction (16 * I bytes:
//                    up to 80B burst at I=5 and 128B burst at I=8) -> 0 errors
//                 3. Parity-only error injection (0 info byte corruption)
//                 4. Random m_axis_tready AXI4-Stream backpressure during emit
//                 5. Uncorrectable (>16 errors in 1 branch) safe completion
//=============================================================================
`timescale 1ns / 1ps

module tb_rs255_223_interleaved;
  import ccsds_pkg::*;

  logic        clk;
  logic        rst_n;

  logic [3:0]  cfg_i;
  logic [7:0]  cfg_q;

  // Encoder interface
  logic [7:0]  enc_s_tdata;
  logic        enc_s_tvalid;
  logic        enc_s_tready;
  logic        enc_s_tlast;
  logic [7:0]  enc_m_tdata;
  logic        enc_m_tvalid;
  logic        enc_m_tready;
  logic        enc_m_tlast;
  logic [15:0] enc_conv_sym;
  logic        enc_conv_val;

  // Decoder interface
  logic [7:0]  dec_s_tdata;
  logic        dec_s_tvalid;
  logic        dec_s_tready;
  logic        dec_s_tlast;
  logic [7:0]  dec_m_tdata;
  logic        dec_m_tvalid;
  logic        dec_m_tready;
  logic        dec_m_tlast;
  logic        dec_done_pulse;
  logic        dec_syn_clean;
  logic [15:0] dec_corr_cnt;

  initial clk = 1'b0;
  always #5 clk = ~clk;

  ccsds_dl_rs255_223_enc u_enc (
    .clk                (clk),
    .rst_n              (rst_n),
    .interleave_depth_i (cfg_i),
    .tm_rand_en         (1'b0),
    .conv_enc_en        (1'b0),
    .s_axis_tdata       (enc_s_tdata),
    .s_axis_tvalid      (enc_s_tvalid),
    .s_axis_tready      (enc_s_tready),
    .s_axis_tlast       (enc_s_tlast),
    .m_axis_cadu_tdata  (enc_m_tdata),
    .m_axis_cadu_tvalid (enc_m_tvalid),
    .m_axis_cadu_tready (enc_m_tready),
    .m_axis_cadu_tlast  (enc_m_tlast),
    .conv_symbols_out   (enc_conv_sym),
    .conv_symbols_valid (enc_conv_val)
  );

  ccsds_dl_rs255_223_dec u_dec (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .interleave_depth_i_cfg   (cfg_i),
    .virtual_fill_q_cfg       (cfg_q),
    .s_axis_tvalid            (dec_s_tvalid),
    .s_axis_tready            (dec_s_tready),
    .s_axis_tdata             (dec_s_tdata),
    .s_axis_tlast             (dec_s_tlast),
    .m_axis_tvalid            (dec_m_tvalid),
    .m_axis_tready            (dec_m_tready),
    .m_axis_tdata             (dec_m_tdata),
    .m_axis_tlast             (dec_m_tlast),
    .rs_cw_done_pulse         (dec_done_pulse),
    .rs_syndrome_clean_out    (dec_syn_clean),
    .rs_corrected_sym_cnt_out (dec_corr_cnt)
  );

  logic [7:0]  tx_info_mem [0:2047];
  logic [7:0]  cw_mem      [0:2047];
  logic [7:0]  rx_info_mem [0:2047];
  int unsigned total_pass;
  int unsigned total_fail;

  task run_case(
    input logic [3:0] i_val,
    input logic [7:0] q_val,
    input int         err_mode,      // 0=clean, 1=max_burst(16*I), 2=parity_only, 3=uncorr(18 in br0)
    input bit         use_backpress,
    input int         seed
  );
    int unsigned info_len;
    int unsigned cw_len;
    int unsigned tx_idx;
    int unsigned cadu_idx;
    int unsigned cw_idx;
    int unsigned rx_idx;
    int unsigned burst_len;
    int unsigned burst_start;
    int unsigned err_cnt;
    int unsigned corr_before;
    int unsigned corr_delta;
    int unsigned bp_lfsr;
    int unsigned guard;
    bit          done_cap;
    bit          seen_done;

    cfg_i    = i_val;
    cfg_q    = q_val;
    info_len = (223 - int'(q_val)) * int'(i_val);
    cw_len   = (255 - int'(q_val)) * int'(i_val);

    for (int unsigned k = 0; k < info_len; k++) begin
      tx_info_mem[k] = 8'((k * 13 + seed * 37 + 8'h5A) & 8'hFF);
    end

    // 1. Encode via ccsds_dl_rs255_223_enc in a single synchronous loop (skip 4-byte ASM)
    tx_idx       = 0;
    cadu_idx     = 0;
    cw_idx       = 0;
    done_cap     = 1'b0;
    enc_m_tready = 1'b1;
    guard        = 0;

    while (!done_cap && (guard < 10000)) begin
      @(negedge clk);
      if (tx_idx < info_len) begin
        enc_s_tvalid = 1'b1;
        enc_s_tdata  = tx_info_mem[tx_idx];
        enc_s_tlast  = (tx_idx == (info_len - 1));
      end else begin
        enc_s_tvalid = 1'b0;
        enc_s_tdata  = 8'd0;
        enc_s_tlast  = 1'b0;
      end

      @(posedge clk);
      if (enc_s_tvalid && enc_s_tready) begin
        tx_idx++;
      end
      if (enc_m_tvalid && enc_m_tready) begin
        if (cadu_idx >= 4) begin
          cw_mem[cw_idx] = enc_m_tdata;
          cw_idx++;
        end
        cadu_idx++;
        if (enc_m_tlast) done_cap = 1'b1;
      end
      guard++;
    end

    @(negedge clk);
    enc_s_tvalid = 1'b0;
    enc_s_tlast  = 1'b0;
    enc_s_tdata  = 8'd0;

    if (cw_idx != cw_len) begin
      $display("[FAIL] I=%0d Q=%0d mode=%0d: encoder cw_idx=%0d expected=%0d", i_val, q_val, err_mode, cw_idx, cw_len);
      total_fail++;
      return;
    end

    // 2. Inject channel errors
    if (err_mode == 1) begin
      burst_len   = 16 * int'(i_val);
      if (burst_len > info_len) burst_len = info_len;
      burst_start = (info_len > (burst_len + 5)) ? 5 : 0;
      for (int unsigned j = 0; j < burst_len; j++) begin
        cw_mem[burst_start + j] = cw_mem[burst_start + j] ^ 8'(((j * 29 + 7) & 8'hFF) | 8'h01);
      end
    end else if (err_mode == 2) begin
      for (int unsigned c = 0; c < int'(i_val); c++) begin
        cw_mem[info_len + c] = cw_mem[info_len + c] ^ 8'hA5;
      end
    end else if (err_mode == 3) begin
      // 18 errors in branch 0 (exceeds t=16)
      for (int unsigned j = 0; j < 18; j++) begin
        if ((j * int'(i_val)) < cw_len) begin
          cw_mem[j * int'(i_val)] = cw_mem[j * int'(i_val)] ^ 8'hFF;
        end
      end
    end

    // 3. Stream codeword into ccsds_dl_rs255_223_dec (RS_DEC_RECV)
    corr_before = int'(dec_corr_cnt);
    tx_idx      = 0;
    guard       = 0;

    while ((tx_idx < cw_len) && (guard < 10000)) begin
      @(negedge clk);
      dec_s_tvalid = 1'b1;
      dec_s_tdata  = cw_mem[tx_idx];
      dec_s_tlast  = (tx_idx == (cw_len - 1));
      dec_m_tready = 1'b1;

      @(posedge clk);
      if (dec_s_tvalid && dec_s_tready) begin
        tx_idx++;
      end
      guard++;
    end

    @(negedge clk);
    dec_s_tvalid = 1'b0;
    dec_s_tlast  = 1'b0;
    dec_s_tdata  = 8'd0;

    // 4. Capture decoded output bytes (with optional random m_axis_tready backpressure)
    rx_idx    = 0;
    seen_done = 1'b0;
    bp_lfsr   = 32'hACE1_0001 ^ seed;
    guard     = 0;

    while (!seen_done && (guard < 25000)) begin
      @(negedge clk);
      if (use_backpress) begin
        bp_lfsr      = {bp_lfsr[30:0], bp_lfsr[31] ^ bp_lfsr[21] ^ bp_lfsr[1] ^ bp_lfsr[0]};
        dec_m_tready = bp_lfsr[0];
      end else begin
        dec_m_tready = 1'b1;
      end

      @(posedge clk);
      if (dec_m_tvalid && dec_m_tready) begin
        if (rx_idx < 2048) rx_info_mem[rx_idx] = dec_m_tdata;
        rx_idx++;
      end
      if (dec_done_pulse) seen_done = 1'b1;
      guard++;
    end

    @(negedge clk);
    dec_m_tready = 1'b1;

    corr_delta = int'(dec_corr_cnt) - corr_before;
    err_cnt    = 0;
    for (int unsigned k = 0; k < info_len; k++) begin
      if (rx_info_mem[k] !== tx_info_mem[k]) err_cnt++;
    end

    if (!seen_done || (rx_idx != info_len)) begin
      $display("[FAIL] I=%0d Q=%0d mode=%0d bp=%0d: done=%0d rx_idx=%0d exp=%0d",
               i_val, q_val, err_mode, use_backpress, seen_done, rx_idx, info_len);
      total_fail++;
    end else if (err_mode == 0) begin
      if ((err_cnt != 0) || !dec_syn_clean || (corr_delta != 0)) begin
        $display("[FAIL] CLEAN I=%0d Q=%0d: err=%0d clean=%0d corr=%0d", i_val, q_val, err_cnt, dec_syn_clean, corr_delta);
        total_fail++;
      end else begin
        total_pass++;
      end
    end else if (err_mode == 1) begin
      if ((err_cnt != 0) || dec_syn_clean || (corr_delta != burst_len)) begin
        $display("[FAIL] BURST(%0dB) I=%0d Q=%0d: err=%0d clean=%0d corr=%0d exp_corr=%0d",
                 burst_len, i_val, q_val, err_cnt, dec_syn_clean, corr_delta, burst_len);
        total_fail++;
      end else begin
        total_pass++;
      end
    end else if (err_mode == 2) begin
      if ((err_cnt != 0) || dec_syn_clean || (corr_delta != 0)) begin
        $display("[FAIL] PARITY I=%0d Q=%0d: err=%0d clean=%0d corr=%0d", i_val, q_val, err_cnt, dec_syn_clean, corr_delta);
        total_fail++;
      end else begin
        total_pass++;
      end
    end else if (err_mode == 3) begin
      if (dec_syn_clean) begin
        $display("[FAIL] UNCORR I=%0d Q=%0d: falsely reported clean!", i_val, q_val);
        total_fail++;
      end else begin
        total_pass++;
      end
    end
  endtask

  initial begin
    logic [3:0] i_list [0:5];
    logic [7:0] q_list [0:2];
    int         s;

    i_list = '{4'd1, 4'd2, 4'd3, 4'd4, 4'd5, 4'd8};
    q_list = '{8'd0, 8'd100, 8'd195};

    rst_n        = 1'b0;
    cfg_i        = 4'd1;
    cfg_q        = 8'd0;
    enc_s_tvalid = 1'b0;
    enc_s_tlast  = 1'b0;
    enc_s_tdata  = 8'd0;
    enc_m_tready = 1'b1;
    dec_s_tvalid = 1'b0;
    dec_s_tlast  = 1'b0;
    dec_s_tdata  = 8'd0;
    dec_m_tready = 1'b1;
    total_pass   = 0;
    total_fail   = 0;
    s            = 1;

    repeat (6) @(posedge clk);
    rst_n = 1'b1;
    repeat (4) @(posedge clk);

    // Sweep all 6 CCSDS interleave depths x 3 virtual-fill lengths x 3 modes + backpressure
    for (int ii = 0; ii < 6; ii++) begin
      for (int qi = 0; qi < 3; qi++) begin
        run_case(i_list[ii], q_list[qi], 0, 1'b0, s++);
        run_case(i_list[ii], q_list[qi], 1, (ii % 2 == 1), s++);
        run_case(i_list[ii], q_list[qi], 2, 1'b1, s++);
      end
    end

    // Uncorrectable (>16 errors in 1 branch) safe completion check at I=5, Q=0
    run_case(4'd5, 8'd0, 3, 1'b0, s++);

    $display("======================================================================");
    $display("[TB-RS-INTERLEAVED] COMPLETE: %0d PASS / %0d FAIL", total_pass, total_fail);
    $display("======================================================================");
    if (total_fail != 0) $fatal(1, "Interleaved RS(255,223) testbench failed!");
    $finish;
  end

endmodule : tb_rs255_223_interleaved
