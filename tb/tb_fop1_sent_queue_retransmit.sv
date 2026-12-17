//=============================================================================
// File Name   : tb_fop1_sent_queue_retransmit.sv
// Project     : CCSDS-SAT-TTC-IP
// Description : Phase 4 Standalone Verification Testbench for Full COP-1 FOP-1
//               BRAM Sent_Queue & Go-Back-N Retransmission (`ccsds_fop1_engine`):
//                 1. Multi-frame cut-through enqueue (N(S)=0..3) + backpressure
//                    + partial CLCW ACK & Sent_Queue slot purge
//                 2. CLCW Retransmit_Flag==1 automatic Go-Back-N BRAM replay
//                    with random m_axis_fop_tready stalls
//                 3. T1 timeout automatic replay, TRANSMISSION_LIMIT -> S6
//                    suspension, and manual fop1_resume_pulse recovery
//                 4. CLCW Wait_Flag -> S3_RETX_WITH_WAIT pause & recovery
//                 5. CLCW Lockout_Flag -> auto Type-BC Unlock (8'h00)
//                 6. Manual Type-BC Set V(R) (8'h82, 8'h00, V*(R)) + V(S) sync
//                 7. 8-bit sequence wraparound (N(S)=254, 255, 0, 1) purge & replay
//               Single-thread synchronous design (Vivado 2026.1.1 xsim-safe).
//=============================================================================
`timescale 1ns / 1ps

module tb_fop1_sent_queue_retransmit;
  import ccsds_pkg::*;

  logic        clk;
  logic        rst_n;
  logic [5:0]  target_vcid_cfg;
  logic [7:0]  sliding_win_k_cfg;
  logic [15:0] t1_timeout_cycles_cfg;
  logic        tx_type_ad_req_pulse;
  logic        tx_window_open_out;
  logic [7:0]  fop1_vs_out;
  logic [7:0]  fop1_nnr_out;
  logic        rx_clcw_valid_pulse;
  ccsds_clcw_t rx_clcw_in;
  logic        fop1_retransmit_pulse_out;
  logic [7:0]  fop1_replay_from_seq_out;
  logic        fop1_unlock_req_out;
  logic        fop1_alert_tx_limit_out;
  logic [15:0] fop1_ack_cnt_out;
  logic [15:0] fop1_retransmit_cnt_out;

  logic        auto_bc_unlock_en_cfg;
  logic        bc_unlock_cmd_pulse;
  logic        bc_set_vr_cmd_pulse;
  logic [7:0]  bc_set_vr_val_in;
  logic        fop1_resume_pulse;

  logic        s_axis_ad_tvalid;
  logic        s_axis_ad_tready;
  logic [7:0]  s_axis_ad_tdata;
  logic        s_axis_ad_tlast;
  logic [9:0]  s_axis_ad_len_in;

  logic        m_axis_fop_tvalid;
  logic        m_axis_fop_tready;
  logic [7:0]  m_axis_fop_tdata;
  logic        m_axis_fop_tlast;
  logic [7:0]  m_axis_fop_ns_out;
  logic [9:0]  m_axis_fop_len_out;
  logic        m_axis_fop_is_bc_out;
  logic        m_axis_fop_is_retx_out;
  logic [1:0]  fop1_state_out;
  logic [7:0]  fop1_sent_q_count_out;

  ccsds_fop1_engine #(
    .TRANSMISSION_LIMIT(2),
    .QUEUE_DEPTH       (16),
    .MAX_FRAME_BYTES   (256)
  ) u_dut (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .target_vcid_cfg          (target_vcid_cfg),
    .sliding_win_k_cfg        (sliding_win_k_cfg),
    .t1_timeout_cycles_cfg    (t1_timeout_cycles_cfg),
    .tx_type_ad_req_pulse     (tx_type_ad_req_pulse),
    .tx_window_open_out       (tx_window_open_out),
    .fop1_vs_out              (fop1_vs_out),
    .fop1_nnr_out             (fop1_nnr_out),
    .rx_clcw_valid_pulse      (rx_clcw_valid_pulse),
    .rx_clcw_in               (rx_clcw_in),
    .fop1_retransmit_pulse_out(fop1_retransmit_pulse_out),
    .fop1_replay_from_seq_out (fop1_replay_from_seq_out),
    .fop1_unlock_req_out      (fop1_unlock_req_out),
    .fop1_alert_tx_limit_out  (fop1_alert_tx_limit_out),
    .fop1_ack_cnt_out         (fop1_ack_cnt_out),
    .fop1_retransmit_cnt_out  (fop1_retransmit_cnt_out),
    .auto_bc_unlock_en_cfg    (auto_bc_unlock_en_cfg),
    .bc_unlock_cmd_pulse      (bc_unlock_cmd_pulse),
    .bc_set_vr_cmd_pulse      (bc_set_vr_cmd_pulse),
    .bc_set_vr_val_in         (bc_set_vr_val_in),
    .fop1_resume_pulse        (fop1_resume_pulse),
    .s_axis_ad_tvalid         (s_axis_ad_tvalid),
    .s_axis_ad_tready         (s_axis_ad_tready),
    .s_axis_ad_tdata          (s_axis_ad_tdata),
    .s_axis_ad_tlast          (s_axis_ad_tlast),
    .s_axis_ad_len_in         (s_axis_ad_len_in),
    .m_axis_fop_tvalid        (m_axis_fop_tvalid),
    .m_axis_fop_tready        (m_axis_fop_tready),
    .m_axis_fop_tdata         (m_axis_fop_tdata),
    .m_axis_fop_tlast         (m_axis_fop_tlast),
    .m_axis_fop_ns_out        (m_axis_fop_ns_out),
    .m_axis_fop_len_out       (m_axis_fop_len_out),
    .m_axis_fop_is_bc_out     (m_axis_fop_is_bc_out),
    .m_axis_fop_is_retx_out   (m_axis_fop_is_retx_out),
    .fop1_state_out           (fop1_state_out),
    .fop1_sent_q_count_out    (fop1_sent_q_count_out)
  );

  initial clk = 1'b0;
  always #5 clk = ~clk;

  // Shared non-automatic buffers for xsim stability
  logic [7:0] send_buf [0:255];
  logic [7:0] cap_buf  [0:255];
  int         cap_len;
  logic [7:0] cap_ns;
  logic [9:0] cap_meta_len;
  logic       cap_is_bc;
  logic       cap_is_retx;
  logic       cap_done;

  int pass_cnt;
  int fail_cnt;

  task send_clcw(
    input logic [7:0] report_val,
    input logic       retx_flag,
    input logic       wait_f,
    input logic       lockout_f
  );
    begin
      @(negedge clk);
      rx_clcw_in                = '0;
      rx_clcw_in.ctrl_word_type = 1'b0;
      rx_clcw_in.clcw_version   = 2'b00;
      rx_clcw_in.cop_in_effect  = 2'b01;
      rx_clcw_in.vcid           = target_vcid_cfg;
      rx_clcw_in.lockout        = lockout_f;
      rx_clcw_in.wait_flag      = wait_f;
      rx_clcw_in.retransmit     = retx_flag;
      rx_clcw_in.report_value   = report_val;
      rx_clcw_valid_pulse       = 1'b1;
      @(posedge clk);
      @(negedge clk);
      rx_clcw_valid_pulse       = 1'b0;
      @(posedge clk);
    end
  endtask

  // Single-thread send one Type-AD frame and simultaneously capture its cut-through output
  task send_and_capture_ad(input int flen, input logic [7:0] seed, input logic bp_en);
    int tx_i;
    int cyc;
    begin
      for (int k = 0; k < flen; k = k + 1) begin
        send_buf[k] = seed ^ k[7:0];
      end
      tx_i     = 0;
      cap_len  = 0;
      cap_done = 1'b0;
      cyc      = 0;
      @(negedge clk);
      while (!cap_done && cyc < 1000) begin
        m_axis_fop_tready = bp_en ? ((cyc % 3) != 1) : 1'b1;
        if (tx_i < flen) begin
          s_axis_ad_tvalid = 1'b1;
          s_axis_ad_tdata  = send_buf[tx_i];
          s_axis_ad_tlast  = (tx_i == flen - 1);
          s_axis_ad_len_in = flen[9:0];
        end else begin
          s_axis_ad_tvalid = 1'b0;
          s_axis_ad_tdata  = 8'h00;
          s_axis_ad_tlast  = 1'b0;
        end
        @(posedge clk);
        if (s_axis_ad_tvalid && s_axis_ad_tready) begin
          tx_i = tx_i + 1;
        end
        if (m_axis_fop_tvalid && m_axis_fop_tready) begin
          if (cap_len == 0) begin
            cap_ns       = m_axis_fop_ns_out;
            cap_meta_len = m_axis_fop_len_out;
            cap_is_bc    = m_axis_fop_is_bc_out;
            cap_is_retx  = m_axis_fop_is_retx_out;
          end
          cap_buf[cap_len] = m_axis_fop_tdata;
          cap_len          = cap_len + 1;
          if (m_axis_fop_tlast) begin
            cap_done = 1'b1;
          end
        end
        @(negedge clk);
        cyc = cyc + 1;
      end
      s_axis_ad_tvalid  = 1'b0;
      s_axis_ad_tlast   = 1'b0;
      m_axis_fop_tready = 1'b1;
      @(posedge clk);
    end
  endtask

  // Single-thread capture one autonomously emitted frame (RETX or Type-BC)
  // Zero-bubble safe: never drops back-to-back beats between consecutive frames
  task capture_auto_frame(input logic bp_en, input int max_wait);
    int cyc;
    begin
      cap_len  = 0;
      cap_done = 1'b0;
      cyc      = 0;
      while (!cap_done && cyc < max_wait) begin
        m_axis_fop_tready = bp_en ? ((cyc % 3) != 2) : 1'b1;
        @(posedge clk);
        if (m_axis_fop_tvalid && m_axis_fop_tready) begin
          if (cap_len == 0) begin
            cap_ns       = m_axis_fop_ns_out;
            cap_meta_len = m_axis_fop_len_out;
            cap_is_bc    = m_axis_fop_is_bc_out;
            cap_is_retx  = m_axis_fop_is_retx_out;
          end
          cap_buf[cap_len] = m_axis_fop_tdata;
          cap_len          = cap_len + 1;
          if (m_axis_fop_tlast) begin
            cap_done = 1'b1;
          end
        end
        @(negedge clk);
        cyc = cyc + 1;
      end
      m_axis_fop_tready = 1'b0;
    end
  endtask

  int errs;
  int k;

  initial begin
    pass_cnt              = 0;
    fail_cnt              = 0;
    rst_n                 = 1'b0;
    target_vcid_cfg       = 6'd1;
    sliding_win_k_cfg     = 8'd8;
    t1_timeout_cycles_cfg = 16'd5000;
    tx_type_ad_req_pulse  = 1'b0;
    rx_clcw_valid_pulse   = 1'b0;
    rx_clcw_in            = '0;
    auto_bc_unlock_en_cfg = 1'b0;
    bc_unlock_cmd_pulse   = 1'b0;
    bc_set_vr_cmd_pulse   = 1'b0;
    bc_set_vr_val_in      = 8'd0;
    fop1_resume_pulse     = 1'b0;
    s_axis_ad_tvalid      = 1'b0;
    s_axis_ad_tdata       = 8'h00;
    s_axis_ad_tlast       = 1'b0;
    s_axis_ad_len_in      = 10'd0;
    m_axis_fop_tready     = 1'b1;

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (3) @(posedge clk);

    // -------------------------------------------------------------------------
    // TEST 1: Multi-Frame Enqueue (N(S)=0..3) + Backpressure + Partial ACK Purge
    // -------------------------------------------------------------------------
    errs = 0;
    send_and_capture_ad(17, 8'h10, 1'b1);
    if (!cap_done || cap_len != 17 || cap_ns != 8'd0 || cap_is_retx || cap_is_bc) errs = errs + 1;
    send_and_capture_ad(23, 8'h20, 1'b1);
    if (!cap_done || cap_len != 23 || cap_ns != 8'd1 || cap_is_retx || cap_is_bc) errs = errs + 1;
    send_and_capture_ad(11, 8'h30, 1'b1);
    if (!cap_done || cap_len != 11 || cap_ns != 8'd2 || cap_is_retx || cap_is_bc) errs = errs + 1;
    send_and_capture_ad(31, 8'h40, 1'b1);
    if (!cap_done || cap_len != 31 || cap_ns != 8'd3 || cap_is_retx || cap_is_bc) errs = errs + 1;
    if (fop1_sent_q_count_out !== 8'd4 || fop1_vs_out !== 8'd4) errs = errs + 1;

    // Partial ACK: report_value = 2 -> purges N(S)=0,1; retains N(S)=2,3
    send_clcw(8'd2, 1'b0, 1'b0, 1'b0);
    if (fop1_nnr_out !== 8'd2 || fop1_ack_cnt_out !== 16'd2 || fop1_sent_q_count_out !== 8'd2) errs = errs + 1;
    if (errs == 0) begin
      $display("[PASS] T1: Multi-frame Cut-Through Enqueue + Partial CLCW ACK Purge (q_cnt: 4->2)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T1: errs=%0d vs=%0d nnr=%0d q_cnt=%0d", errs, fop1_vs_out, fop1_nnr_out, fop1_sent_q_count_out);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 2: CLCW Retransmit_Flag==1 Auto Go-Back-N BRAM Replay w/ Stalls
    // -------------------------------------------------------------------------
    errs = 0;
    send_clcw(8'd2, 1'b1, 1'b0, 1'b0);
    // Expect Frame 2 (11B, seed=0x30) then Frame 3 (31B, seed=0x40)
    capture_auto_frame(1'b1, 300);
    if (!cap_done || cap_len != 11 || cap_ns != 8'd2 || !cap_is_retx || cap_is_bc || cap_meta_len != 10'd11) errs = errs + 1;
    for (k = 0; k < 11; k = k + 1) begin
      if (cap_buf[k] !== (8'h30 ^ k[7:0])) errs = errs + 1;
    end
    capture_auto_frame(1'b1, 300);
    if (!cap_done || cap_len != 31 || cap_ns != 8'd3 || !cap_is_retx || cap_is_bc || cap_meta_len != 10'd31) errs = errs + 1;
    for (k = 0; k < 31; k = k + 1) begin
      if (cap_buf[k] !== (8'h40 ^ k[7:0])) errs = errs + 1;
    end
    send_clcw(8'd4, 1'b0, 1'b0, 1'b0);
    if (fop1_sent_q_count_out !== 8'd0 || fop1_nnr_out !== 8'd4 || fop1_state_out !== 2'd0) errs = errs + 1;
    if (errs == 0) begin
      $display("[PASS] T2: CLCW Go-Back-N BRAM Replay (Frames 2 & 3 bit-exact under stalls)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T2: errs=%0d cap_len=%0d cap_ns=%0d retx=%0b q_cnt=%0d", errs, cap_len, cap_ns, cap_is_retx, fop1_sent_q_count_out);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 3: T1 Timeout Auto Replay -> TRANSMISSION_LIMIT (2) -> S6 Suspend -> Resume
    // -------------------------------------------------------------------------
    errs = 0;
    t1_timeout_cycles_cfg = 16'd25;
    send_and_capture_ad(19, 8'h55, 1'b0); // N(S)=4
    send_and_capture_ad(13, 8'h66, 1'b0); // N(S)=5

    // Timeout #1 -> replays 4 & 5
    capture_auto_frame(1'b0, 200);
    if (!cap_done || cap_len != 19 || cap_ns != 8'd4 || !cap_is_retx) errs = errs + 1;
    capture_auto_frame(1'b0, 200);
    if (!cap_done || cap_len != 13 || cap_ns != 8'd5 || !cap_is_retx) errs = errs + 1;

    // Timeout #2 -> replays 4 & 5
    capture_auto_frame(1'b0, 200);
    if (!cap_done || cap_len != 19 || cap_ns != 8'd4 || !cap_is_retx) errs = errs + 1;
    capture_auto_frame(1'b0, 200);
    if (!cap_done || cap_len != 13 || cap_ns != 8'd5 || !cap_is_retx) errs = errs + 1;

    // Timeout #3 -> exceeds TRANSMISSION_LIMIT=2 -> S6_SUSPENDED
    repeat (40) @(posedge clk);
    if (!fop1_alert_tx_limit_out || fop1_state_out !== 2'd3 || tx_window_open_out !== 1'b0) errs = errs + 1;

    // Resume & ACK
    @(negedge clk);
    fop1_resume_pulse = 1'b1;
    @(posedge clk);
    @(negedge clk);
    fop1_resume_pulse = 1'b0;
    @(posedge clk);
    if (fop1_alert_tx_limit_out || fop1_state_out !== 2'd0) errs = errs + 1;
    t1_timeout_cycles_cfg = 16'd5000;
    send_clcw(8'd6, 1'b0, 1'b0, 1'b0);
    if (fop1_sent_q_count_out !== 8'd0) errs = errs + 1;
    if (errs == 0) begin
      $display("[PASS] T3: T1 Timeout Auto-Replay, S6 Suspension (Limit=2), & Resume");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T3: errs=%0d alert=%0b state=%0d q_cnt=%0d", errs, fop1_alert_tx_limit_out, fop1_state_out, fop1_sent_q_count_out);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 4: CLCW Wait_Flag -> S3_RETX_WITH_WAIT Pause & Recovery
    // -------------------------------------------------------------------------
    errs = 0;
    t1_timeout_cycles_cfg = 16'd20;
    send_and_capture_ad(15, 8'h77, 1'b0); // N(S)=6
    send_clcw(8'd6, 1'b0, 1'b1, 1'b0);    // wait_flag = 1
    if (fop1_state_out !== 2'd2 || tx_window_open_out !== 1'b0) errs = errs + 1;
    repeat (40) @(posedge clk);
    if (m_axis_fop_tvalid) errs = errs + 1; // Must stay paused!
    send_clcw(8'd6, 1'b1, 1'b0, 1'b0);    // wait_flag = 0, retransmit = 1
    capture_auto_frame(1'b0, 200);
    if (!cap_done || cap_len != 15 || cap_ns != 8'd6 || !cap_is_retx) errs = errs + 1;
    for (k = 0; k < 15; k = k + 1) begin
      if (cap_buf[k] !== (8'h77 ^ k[7:0])) errs = errs + 1;
    end
    t1_timeout_cycles_cfg = 16'd5000;
    send_clcw(8'd7, 1'b0, 1'b0, 1'b0);
    if (errs == 0) begin
      $display("[PASS] T4: CLCW Wait_Flag Pause (S3) & Recovery Replay");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T4: errs=%0d state=%0d cap_len=%0d", errs, fop1_state_out, cap_len);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 5: CLCW Lockout_Flag -> Auto Type-BC Unlock Directive (1B: 8'h00)
    // -------------------------------------------------------------------------
    errs = 0;
    auto_bc_unlock_en_cfg = 1'b1;
    send_clcw(8'd7, 1'b0, 1'b0, 1'b1); // lockout = 1
    capture_auto_frame(1'b0, 50);
    if (!cap_done || cap_len != 1 || cap_meta_len != 10'd1 || !cap_is_bc || cap_buf[0] !== 8'h00) errs = errs + 1;
    if (!fop1_unlock_req_out || tx_window_open_out !== 1'b0) errs = errs + 1;
    auto_bc_unlock_en_cfg = 1'b0;
    if (errs == 0) begin
      $display("[PASS] T5: CLCW Lockout -> Auto Type-BC Unlock Directive (8'h00)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T5: errs=%0d cap_len=%0d is_bc=%0b b0=%02h", errs, cap_len, cap_is_bc, cap_buf[0]);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 6: Manual Type-BC Set V(R) Directive (8'h82, 8'h00, 8'h5A) & Sync
    // -------------------------------------------------------------------------
    errs = 0;
    @(negedge clk);
    bc_set_vr_val_in    = 8'h5A;
    bc_set_vr_cmd_pulse = 1'b1;
    @(posedge clk);
    @(negedge clk);
    bc_set_vr_cmd_pulse = 1'b0;
    capture_auto_frame(1'b0, 50);
    if (!cap_done || cap_len != 3 || cap_meta_len != 10'd3 || !cap_is_bc) errs = errs + 1;
    if (cap_buf[0] !== 8'h82 || cap_buf[1] !== 8'h00 || cap_buf[2] !== 8'h5A) errs = errs + 1;
    if (fop1_vs_out !== 8'h5A || fop1_nnr_out !== 8'h5A || !tx_window_open_out) errs = errs + 1;
    if (errs == 0) begin
      $display("[PASS] T6: Type-BC Set V(R) (8'h82,8'h00,8'h5A) & V(S)/NN(R) Sync");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T6: errs=%0d cap_len=%0d bytes=%02h_%02h_%02h vs=%02h",
               errs, cap_len, cap_buf[0], cap_buf[1], cap_buf[2], fop1_vs_out);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 7: 8-Bit Sequence Wraparound (N(S)=254, 255, 0, 1) Purge & Replay
    // -------------------------------------------------------------------------
    errs = 0;
    @(negedge clk);
    bc_set_vr_val_in    = 8'd254;
    bc_set_vr_cmd_pulse = 1'b1;
    @(posedge clk);
    @(negedge clk);
    bc_set_vr_cmd_pulse = 1'b0;
    capture_auto_frame(1'b0, 50); // consume Set V(R) BC frame

    send_and_capture_ad(10, 8'hA0, 1'b0); // 254
    send_and_capture_ad(12, 8'hB0, 1'b0); // 255
    send_and_capture_ad(14, 8'hC0, 1'b0); // 0
    send_and_capture_ad(16, 8'hD0, 1'b0); // 1
    if (fop1_vs_out !== 8'd2 || fop1_sent_q_count_out !== 8'd4) errs = errs + 1;

    // ACK up to 0 (purges 254 and 255 across wrap boundary) + trigger retransmit of 0 and 1
    send_clcw(8'd0, 1'b1, 1'b0, 1'b0);
    if (fop1_sent_q_count_out !== 8'd2 || fop1_nnr_out !== 8'd0) errs = errs + 1;
    capture_auto_frame(1'b1, 200);
    if (!cap_done || cap_len != 14 || cap_ns != 8'd0 || !cap_is_retx) errs = errs + 1;
    for (k = 0; k < 14; k = k + 1) if (cap_buf[k] !== (8'hC0 ^ k[7:0])) errs = errs + 1;
    capture_auto_frame(1'b1, 200);
    if (!cap_done || cap_len != 16 || cap_ns != 8'd1 || !cap_is_retx) errs = errs + 1;
    for (k = 0; k < 16; k = k + 1) if (cap_buf[k] !== (8'hD0 ^ k[7:0])) errs = errs + 1;
    send_clcw(8'd2, 1'b0, 1'b0, 1'b0);
    if (fop1_sent_q_count_out !== 8'd0) errs = errs + 1;
    if (errs == 0) begin
      $display("[PASS] T7: 8-Bit Wraparound (254,255,0,1) Purge & Go-Back-N Replay");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T7: errs=%0d vs=%0d nnr=%0d q_cnt=%0d", errs, fop1_vs_out, fop1_nnr_out, fop1_sent_q_count_out);
      fail_cnt = fail_cnt + 1;
    end

    $display("======================================================================");
    $display("[TB-FOP1-SENTQ] COMPLETE: %0d PASS / %0d FAIL", pass_cnt, fail_cnt);
    $display("======================================================================");
    if (fail_cnt != 0) $fatal(1, "FOP-1 Sent_Queue testbench failed!");
    $finish;
  end
endmodule : tb_fop1_sent_queue_retransmit
