// =============================================================================
// File Name   : tb_negative_audit.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog
// Description : Red-First Negative & Retraction Audit Testbench.
//               Tests all 6 independent-review failure modes against the
//               unmodified d27fcda baseline (where all 6 must FAIL RED) and
//               subsequently against the remediated RTL (where all 6 must
//               PASS GREEN):
//                 T1: PN Ranging must NOT false-lock on uncorrelated AWGN
//                 T2: PN Ranging must RETRACT lock on carrier/signal drop
//                 T3: FOP-1 must REJECT ahead/malformed CLCW (no window wrap)
//                 T4: FOP-1 must HALT AD on lockout & bound retransmissions
//                 T5: UL LDPC decoder must ABORT on unsupported ldpc_mode_512_en
//                 T6: FARM-1 + HCPD must NOT permanently deadlock under SDLS desync
// =============================================================================
`timescale 1ns / 1ps

module tb_negative_audit;
  import ccsds_pkg::*;

  logic clk;
  logic rst_n;

  initial clk = 1'b0;
  always #5 clk = ~clk;

  int pass_cnt = 0;
  int fail_cnt = 0;

  task automatic report_result(input string name, input logic ok, input string detail);
    if (ok) begin
      pass_cnt = pass_cnt + 1;
      $display("[NEG-AUDIT] PASS | %-38s | %s", name, detail);
    end else begin
      fail_cnt = fail_cnt + 1;
      $display("[NEG-AUDIT] FAIL | %-38s | %s", name, detail);
    end
  endtask

  // ---------------------------------------------------------------------------
  // DUT 1: PN Ranging Correlator (T1 & T2)
  // ---------------------------------------------------------------------------
  logic              pn_en;
  logic              pn_t4b;
  logic              pn_chip_en;
  logic signed [7:0] pn_rx_samp;
  logic              pn_tx_chip;
  logic              pn_c1_locked;
  logic              pn_all_locked;
  logic [19:0]       pn_epoch_idx;

  ccsds_pn_ranging u_dut_pn (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .pn_ranging_en_cfg      (pn_en),
    .t4b_mode_cfg           (pn_t4b),
    .chip_en_in             (pn_chip_en),
    .rx_chip_sample_in      (pn_rx_samp),
    .tx_pn_chip_out         (pn_tx_chip),
    .pn_c1_locked_out       (pn_c1_locked),
    .pn_all_locked_out      (pn_all_locked),
    .composite_epoch_idx_out(pn_epoch_idx)
  );

  // ---------------------------------------------------------------------------
  // DUT 2: FOP-1 Initiator Engine (T3 & T4)
  // ---------------------------------------------------------------------------
  logic [5:0]  fop_vcid;
  logic [7:0]  fop_win_k;
  logic [15:0] fop_t1_cfg;
  logic        fop_ad_req;
  logic        fop_win_open;
  logic [7:0]  fop_vs;
  logic [7:0]  fop_nnr;
  logic        fop_clcw_vld;
  ccsds_clcw_t fop_clcw_in;
  logic        fop_retx_pulse;
  logic [7:0]  fop_replay_seq;
  logic        fop_unlock_req;
  logic [15:0] fop_ack_cnt;
  logic        fop_alert_tx_limit;
  logic [15:0] fop_retx_cnt;

  ccsds_fop1_engine u_dut_fop1 (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .target_vcid_cfg          (fop_vcid),
    .sliding_win_k_cfg        (fop_win_k),
    .t1_timeout_cycles_cfg    (fop_t1_cfg),
    .tx_type_ad_req_pulse     (fop_ad_req),
    .tx_window_open_out       (fop_win_open),
    .fop1_vs_out              (fop_vs),
    .fop1_nnr_out             (fop_nnr),
    .rx_clcw_valid_pulse      (fop_clcw_vld),
    .rx_clcw_in               (fop_clcw_in),
    .fop1_retransmit_pulse_out(fop_retx_pulse),
    .fop1_replay_from_seq_out (fop_replay_seq),
    .fop1_unlock_req_out      (fop_unlock_req),
    .fop1_alert_tx_limit_out  (fop_alert_tx_limit),
    .fop1_ack_cnt_out         (fop_ack_cnt),
    .fop1_retransmit_cnt_out  (fop_retx_cnt)
  );

  // ---------------------------------------------------------------------------
  // DUT 3: Uplink Short-LDPC Decoder (T5)
  // ---------------------------------------------------------------------------
  logic              ldpc_512_en;
  logic              ldpc_derand_en;
  logic signed [3:0] ldpc_llr_in;
  logic              ldpc_hard_in;
  logic              ldpc_cb_start;
  logic              ldpc_cb_valid;
  logic              ldpc_tail_det;
  logic              ldpc_conv_pulse;
  logic              ldpc_abort_pulse;
  logic [7:0]        ldpc_m_tdata;
  logic              ldpc_m_tvalid;
  logic              ldpc_m_tlast;
  logic              ldpc_m_tabort;

  ccsds_ul_short_ldpc_dec u_dut_ldpc (
    .clk                     (clk),
    .rst_n                   (rst_n),
    .ldpc_mode_512_en        (ldpc_512_en),
    .tc_derand_en            (ldpc_derand_en),
    .cb_llr_in               (ldpc_llr_in),
    .cb_hard_bit_in          (ldpc_hard_in),
    .cb_start_pulse          (ldpc_cb_start),
    .cb_valid_in             (ldpc_cb_valid),
    .ldpc_tail_detected_pulse(ldpc_tail_det),
    .ldpc_converged_pulse    (ldpc_conv_pulse),
    .ldpc_uncorr_abort_pulse (ldpc_abort_pulse),
    .m_axis_tdata            (ldpc_m_tdata),
    .m_axis_tvalid           (ldpc_m_tvalid),
    .m_axis_tready           (1'b1),
    .m_axis_tlast            (ldpc_m_tlast),
    .m_axis_tabort           (ldpc_m_tabort)
  );

  // ---------------------------------------------------------------------------
  // DUT 4 & 5: FARM-1 TMR + HCPD Controller (T6)
  // ---------------------------------------------------------------------------
  logic               farm_sdls_en;
  logic               farm_bc_req_sdls;
  ccsds_tc_prim_hdr_t tc_hdr;
  logic [7:0]         bc_b0, bc_b1, bc_b2;
  logic [2:0]         bc_len;
  logic               tc_frame_done;
  logic               tc_crc_ok;
  logic               tc_sdls_auth_ok;
  logic               farm_acc, farm_rej;
  ccsds_clcw_t        farm_clcw;
  logic               farm_clcw_vld;
  logic               farm_seu_corr;

  logic [7:0]         hcpd_s_tdata;
  logic               hcpd_s_tvalid;
  logic [7:0]         hcpd_pulse_out;
  logic               hcpd_fired;
  logic               hcpd_rejected;
  logic               hcpd_seu_corr;

  logic               farm_cmd_loss_rec;
  logic               hcpd_cmd_loss_rec;

  ccsds_farm1_tmr #(
    .CMD_LOSS_CYCLES (48'd256)
  ) u_dut_farm1 (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .sdls_en                (farm_sdls_en),
    .bc_require_sdls        (farm_bc_req_sdls),
    .window_half_w          (8'd16),
    .no_rf_avail            (1'b0),
    .no_bit_lock            (1'b0),
    .rx_buffer_wait         (1'b0),
    .tmr_seu_inject_en      (1'b0),
    .tmr_seu_replica_sel    (2'd0),
    .tmr_seu_vc_sel         (3'd0),
    .tmr_seu_xor_mask       (8'h00),
    .tc_hdr_in              (tc_hdr),
    .bc_cmd_byte0           (bc_b0),
    .bc_cmd_byte1           (bc_b1),
    .bc_cmd_byte2           (bc_b2),
    .bc_cmd_len             (bc_len),
    .frame_done_pulse       (tc_frame_done),
    .frame_crc_ok           (tc_crc_ok),
    .sdls_auth_ok           (tc_sdls_auth_ok),
    .farm_accept_pulse      (farm_acc),
    .farm_reject_pulse      (farm_rej),
    .clcw_scheduled_out     (farm_clcw),
    .clcw_valid_pulse       (farm_clcw_vld),
    .tmr_seu_corrected_pulse(farm_seu_corr),
    .cmd_loss_recovery_out  (farm_cmd_loss_rec)
  );

  ccsds_hcpd_ctrl #(
    .CMD_LOSS_CYCLES (48'd256)
  ) u_dut_hcpd (
    .clk                         (clk),
    .rst_n                       (rst_n),
    .hcpd_en_cfg                 (1'b1),
    .hcpd_vcid_cfg               (6'd63),
    .hcpd_magic_word_cfg         (32'hC0DE_CAFE),
    .sdls_en_cfg                 (farm_sdls_en),
    .hcpd_seu_inject_en          (1'b0),
    .hcpd_seu_xor_mask           (8'h00),
    .tc_hdr_in                   (tc_hdr),
    .s_axis_tdata                (hcpd_s_tdata),
    .s_axis_tvalid               (hcpd_s_tvalid),
    .frame_done_pulse            (tc_frame_done),
    .frame_crc_ok                (tc_crc_ok),
    .sdls_auth_ok                (tc_sdls_auth_ok),
    .hcpd_pulse_out              (hcpd_pulse_out),
    .hcpd_fired_pulse            (hcpd_fired),
    .hcpd_rejected_pulse         (hcpd_rejected),
    .hcpd_tmr_seu_corrected_pulse(hcpd_seu_corr),
    .cmd_loss_recovery_out       (hcpd_cmd_loss_rec)
  );

  // Helper: deterministic 32-bit xorshift PRNG for zero-mean AWGN stimulus
  function automatic logic [31:0] xorshift32(input logic [31:0] s);
    logic [31:0] x;
    x = s;
    x = x ^ (x << 13);
    x = x ^ (x >> 17);
    x = x ^ (x << 5);
    return x;
  endfunction

  task automatic reset_all();
    rst_n           = 1'b0;
    pn_en           = 1'b0;
    pn_t4b          = 1'b1;
    pn_chip_en      = 1'b0;
    pn_rx_samp      = 8'sd0;
    fop_vcid        = 6'd0;
    fop_win_k       = 8'd16;
    fop_t1_cfg      = 16'd8;
    fop_ad_req      = 1'b0;
    fop_clcw_vld    = 1'b0;
    fop_clcw_in     = '0;
    ldpc_512_en     = 1'b0;
    ldpc_derand_en  = 1'b0;
    ldpc_llr_in     = 4'sd7;
    ldpc_hard_in    = 1'b0;
    ldpc_cb_start   = 1'b0;
    ldpc_cb_valid   = 1'b0;
    farm_sdls_en    = 1'b1;
    farm_bc_req_sdls= 1'b1;
    tc_hdr          = '0;
    bc_b0           = 8'h00;
    bc_b1           = 8'h00;
    bc_b2           = 8'h00;
    bc_len          = 3'd0;
    tc_frame_done   = 1'b0;
    tc_crc_ok       = 1'b0;
    tc_sdls_auth_ok = 1'b0;
    hcpd_s_tdata    = 8'h00;
    hcpd_s_tvalid   = 1'b0;
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);
  endtask

  initial begin
    logic [31:0] prng;
    logic        t1_false_lock;
    logic        t2_locked_first;
    logic        t2_retracted;
    logic        t3_ahead_rejected;
    logic        t3_badtype_rejected;
    logic        t4_retx_bounded;
    logic        t4_lockout_halted;
    logic [15:0] t4_retx_snap;
    logic        t5_abort_seen;
    logic        t6_locked_out;
    logic        t6_recovered;
    int          i;
    logic [63:0] hcpd_cmd;

    $display("=========================================================================");
    $display("  CCSDS-SAT-TTC-IP Red-First Negative & Retraction Audit (6 Checks)");
    $display("=========================================================================");

    // -------------------------------------------------------------------------
    // T1: PN Ranging must NOT false-lock under uncorrelated AWGN
    // -------------------------------------------------------------------------
    reset_all();
    prng          = 32'hACE1_1337;
    t1_false_lock = 1'b0;
    pn_en         = 1'b1;
    pn_t4b        = 1'b1;
    pn_chip_en    = 1'b1;
    for (i = 0; i < 4096; i = i + 1) begin
      prng = xorshift32(prng);
      // Zero-mean pseudo-noise in [-96, +95]
      pn_rx_samp = $signed({prng[7], prng[6:0]}) >>> 1;
      if (pn_rx_samp >= 8'sd0) pn_rx_samp = pn_rx_samp + 8'sd32;
      else                     pn_rx_samp = pn_rx_samp - 8'sd32;
      @(posedge clk);
      if (pn_c1_locked || pn_all_locked) t1_false_lock = 1'b1;
    end
    pn_chip_en = 1'b0;
    report_result(
      "T1_PN_AWGN_NO_FALSE_LOCK",
      !t1_false_lock,
      $sformatf("c1_lock=%0b all_lock=%0b after 4096 AWGN chips", pn_c1_locked, pn_all_locked)
    );

    // -------------------------------------------------------------------------
    // T2: PN Ranging must RETRACT lock on carrier/signal drop
    // -------------------------------------------------------------------------
    reset_all();
    pn_en           = 1'b1;
    pn_t4b          = 1'b1;
    pn_chip_en      = 1'b1;
    t2_locked_first = 1'b0;
    // Drive clean T4B PN chips for 4096 cycles so correlator locks
    for (i = 0; i < 4096; i = i + 1) begin
      pn_rx_samp = pn_tx_chip ? 8'sd96 : -8'sd96;
      @(posedge clk);
      if (pn_c1_locked && pn_all_locked) t2_locked_first = 1'b1;
    end
    // Drop signal to zero for 4096 cycles; lock MUST retract
    for (i = 0; i < 4096; i = i + 1) begin
      pn_rx_samp = 8'sd0;
      @(posedge clk);
    end
    pn_chip_en   = 1'b0;
    t2_retracted = t2_locked_first && (!pn_c1_locked) && (!pn_all_locked);
    report_result(
      "T2_PN_SIGNAL_DROP_RETRACTION",
      t2_retracted,
      $sformatf("locked_first=%0b post_drop c1_lock=%0b all_lock=%0b",
                t2_locked_first, pn_c1_locked, pn_all_locked)
    );

    // -------------------------------------------------------------------------
    // T3: FOP-1 must REJECT ahead report_value (nnr=vs=5, rv=10) & malformed CLCW
    // -------------------------------------------------------------------------
    reset_all();
    fop_vcid   = 6'd1;
    fop_win_k  = 8'd16;
    fop_t1_cfg = 16'd200;
    // Advance vs_q to 5 and ack to nnr_q = 5
    for (i = 0; i < 5; i = i + 1) begin
      fop_ad_req = 1'b1;
      @(posedge clk);
      fop_ad_req = 1'b0;
      @(posedge clk);
    end
    fop_clcw_in                = '0;
    fop_clcw_in.ctrl_word_type = 1'b0;
    fop_clcw_in.clcw_version   = 2'b00;
    fop_clcw_in.cop_in_effect  = 2'b01;
    fop_clcw_in.vcid           = 6'd1;
    fop_clcw_in.report_value   = 8'd5;
    fop_clcw_vld               = 1'b1;
    @(posedge clk);
    fop_clcw_vld               = 1'b0;
    @(posedge clk);

    // Inject ahead CLCW (rv=10 when nnr=vs=5 -> must be rejected!)
    fop_clcw_in.report_value   = 8'd10;
    fop_clcw_vld               = 1'b1;
    @(posedge clk);
    fop_clcw_vld               = 1'b0;
    @(posedge clk);
    t3_ahead_rejected = (fop_nnr == 8'd5) && (fop_win_open == 1'b1);

    // Inject malformed CLCW (ctrl_word_type=1, cop_in_effect=0, rv=3 -> must be rejected!)
    fop_clcw_in.ctrl_word_type = 1'b1;
    fop_clcw_in.cop_in_effect  = 2'b00;
    fop_clcw_in.report_value   = 8'd3;
    fop_clcw_vld               = 1'b1;
    @(posedge clk);
    fop_clcw_vld               = 1'b0;
    @(posedge clk);
    t3_badtype_rejected = (fop_nnr == 8'd5) && (fop_win_open == 1'b1);

    report_result(
      "T3_FOP1_CLCW_GUARD_AND_VALIDITY",
      t3_ahead_rejected && t3_badtype_rejected,
      $sformatf("ahead_rej=%0b badtype_rej=%0b vs=%0d nnr=%0d win_open=%0b",
                t3_ahead_rejected, t3_badtype_rejected, fop_vs, fop_nnr, fop_win_open)
    );

    // -------------------------------------------------------------------------
    // T4: FOP-1 must HALT AD on lockout and bound retransmissions via TX limit
    // -------------------------------------------------------------------------
    reset_all();
    fop_vcid   = 6'd1;
    fop_win_k  = 8'd16;
    fop_t1_cfg = 16'd4;
    // Send 1 AD frame and wait 200 cycles without ACK (unbounded T1 would fire ~40 times)
    fop_ad_req = 1'b1;
    @(posedge clk);
    fop_ad_req = 1'b0;
    repeat (200) @(posedge clk);
    // Any finite transmission limit (e.g. <= 10) must cap retx_cnt_q well below 20
    t4_retx_snap    = fop_retx_cnt;
    t4_retx_bounded = (t4_retx_snap <= 16'd10) && (fop_alert_tx_limit == 1'b1);

    // Now reset FOP-1, inject valid CLCW with lockout=1, verify AD window closes
    reset_all();
    fop_vcid                   = 6'd1;
    fop_win_k                  = 8'd16;
    fop_clcw_in                = '0;
    fop_clcw_in.ctrl_word_type = 1'b0;
    fop_clcw_in.clcw_version   = 2'b00;
    fop_clcw_in.cop_in_effect  = 2'b01;
    fop_clcw_in.vcid           = 6'd1;
    fop_clcw_in.lockout        = 1'b1;
    fop_clcw_vld               = 1'b1;
    @(posedge clk);
    fop_clcw_vld               = 1'b0;
    @(posedge clk);
    t4_lockout_halted = (fop_win_open == 1'b0);

    report_result(
      "T4_FOP1_TX_LIMIT_AND_LOCKOUT_HALT",
      t4_retx_bounded && t4_lockout_halted,
      $sformatf("retx_bounded=%0b (cnt=%0d) lockout_halted=%0b (win_open=%0b)",
                t4_retx_bounded, t4_retx_snap, t4_lockout_halted, fop_win_open)
    );

    // -------------------------------------------------------------------------
    // T5: Uncorrectable LDPC(512,256) codeword must raise explicit abort/tabort
    // -------------------------------------------------------------------------
    reset_all();
    ldpc_512_en   = 1'b1;
    ldpc_derand_en= 1'b0;
    t5_abort_seen = 1'b0;
    // Feed 512 hard full-strength non-codeword bits (1010... with odd parity flips)
    for (i = 0; i < 512; i = i + 1) begin
      ldpc_cb_start = (i == 0);
      ldpc_cb_valid = 1'b1;
      ldpc_hard_in  = (i == 0) ? 1'b1 : ((i % 7) == 0);
      ldpc_llr_in   = ldpc_hard_in ? -4'sd7 : 4'sd7;
      @(posedge clk);
      #1;
    end
    ldpc_cb_start = 1'b0;
    ldpc_cb_valid = 1'b0;
    // Wait up to 22,000 cycles (24 iterations x 512 + 25 x 256 syn checks = 18,688 cycles)
    for (i = 0; i < 22000; i = i + 1) begin
      if (ldpc_abort_pulse || ldpc_m_tabort) begin
        t5_abort_seen = 1'b1;
        break;
      end
      @(posedge clk);
      #1;
    end
    report_result(
      "T5_LDPC512_UNCORR_NOISE_ABORT",
      t5_abort_seen,
      $sformatf("abort_seen=%0b on uncorrectable ldpc_mode_512_en=1 codeword", t5_abort_seen)
    );

    // -------------------------------------------------------------------------
    // T6: FARM-1 + HCPD must NOT permanently deadlock under persistent SDLS desync
    // -------------------------------------------------------------------------
    reset_all();
    farm_sdls_en     = 1'b1;
    farm_bc_req_sdls = 1'b1;
    // Step 1: Force FARM-1 VC0 into LOCKOUT via out-of-window authenticated AD frame (ns=128)
    tc_hdr               = '0;
    tc_hdr.vcid          = 6'd0;
    tc_hdr.bypass_flag   = 1'b0;
    tc_hdr.ctrl_cmd_flag = 1'b0;
    tc_hdr.frame_seq_num = 8'd128;
    tc_crc_ok            = 1'b1;
    tc_sdls_auth_ok      = 1'b1;
    tc_frame_done        = 1'b1;
    @(posedge clk);
    #1;
    t6_locked_out        = farm_clcw.lockout;
    tc_frame_done        = 1'b0;
    @(posedge clk);

    // Step 1b: Before command-loss timeout expires, unauthenticated BC Unlock must be REJECTED
    tc_sdls_auth_ok      = 1'b0;
    tc_hdr               = '0;
    tc_hdr.vcid          = 6'd0;
    tc_hdr.bypass_flag   = 1'b1;
    tc_hdr.ctrl_cmd_flag = 1'b1;
    bc_b0                = COP1_CMD_UNLOCK;
    bc_len               = 3'd1;
    tc_crc_ok            = 1'b1;
    tc_frame_done        = 1'b1;
    @(posedge clk);
    #1;
    if (!farm_clcw.lockout || farm_cmd_loss_rec || hcpd_cmd_loss_rec) t6_locked_out = 1'b0; // Must remain locked out & recovery inactive pre-timeout!
    tc_frame_done        = 1'b0;
    @(posedge clk);

    // Step 2: Simulate persistent SDLS desync (sdls_auth_ok=0) past command-loss window
    repeat (512) @(posedge clk);

    // Step 3: Send valid emergency HCPD frame (VCID=63, magic 0xC0DE_CAFE, mask=0x55/0xAA, dur=4)
    hcpd_cmd             = 64'hC0DE_CAFE_55AA_0004;
    tc_hdr               = '0;
    tc_hdr.vcid          = 6'd63;
    tc_hdr.bypass_flag   = 1'b1;
    tc_hdr.ctrl_cmd_flag = 1'b0;
    for (i = 7; i >= 0; i = i - 1) begin
      hcpd_s_tdata  = hcpd_cmd[i*8 +: 8];
      hcpd_s_tvalid = 1'b1;
      @(posedge clk);
    end
    hcpd_s_tvalid   = 1'b0;
    tc_crc_ok       = 1'b1;
    tc_sdls_auth_ok = 1'b0;
    tc_frame_done   = 1'b1;
    @(posedge clk);
    #1;
    t6_recovered    = hcpd_fired;
    tc_frame_done   = 1'b0;
    @(posedge clk);

    // Also attempt BC Unlock on VC0 with sdls_auth_ok=0
    tc_hdr               = '0;
    tc_hdr.vcid          = 6'd0;
    tc_hdr.bypass_flag   = 1'b1;
    tc_hdr.ctrl_cmd_flag = 1'b1;
    bc_b0                = COP1_CMD_UNLOCK;
    bc_len               = 3'd1;
    tc_crc_ok            = 1'b1;
    tc_sdls_auth_ok      = 1'b0;
    tc_frame_done        = 1'b1;
    @(posedge clk);
    #1;
    if (!farm_clcw.lockout && farm_cmd_loss_rec && hcpd_cmd_loss_rec) t6_recovered = 1'b1;
    report_result(
      "T6_FARM1_HCPD_SDLS_DESYNC_RECOVERY",
      t6_locked_out && t6_recovered,
      $sformatf("locked_out=%0b hcpd_fired=%0b post_unlock_lockout=%0b",
                t6_locked_out, hcpd_fired, farm_clcw.lockout)
    );
    tc_frame_done        = 1'b0;
    @(posedge clk);

    $display("=========================================================================");
    $display("  NEGATIVE AUDIT SUMMARY: %0d PASSED, %0d FAILED", pass_cnt, fail_cnt);
    $display("=========================================================================");
    $finish;
  end

endmodule
