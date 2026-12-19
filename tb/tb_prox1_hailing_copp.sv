// =============================================================================
// File Name   : tb_prox1_hailing_copp.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Vivado 2026.1.1 xsim-safe)
// Description : Standalone Verification Suite for Phase 8 — Full CCSDS 211.0-B-6
//               Proximity-1 Session Establishment, Hailing, Duplex Turnaround,
//               SPDU Directives & COP-P Reliable Delivery Engine.
//               Instantiates TWO back-to-back ccsds_prox1_session_copp nodes
//               (Node A = Caller / Orbiter, Node B = Responder / Lander) with
//               a programmable channel impairment injector between them:
//                 T1: Full-Duplex Hailing & Session Establishment (SET TX,
//                     SET RX, SET CONTROL, SET PL EXTENSIONS, REPORT REQUEST,
//                     Responder Hail ACK + PLCW -> both S_DATA_ACTIVE)
//                 T2: COP-P Sequence-Controlled (QoS=0) Multi-Frame Transfer
//                     (4 frames Caller->Responder, bit-exact payload, V(S)/NN(R)/
//                     V(R)=4, Sent_Queue purged to 0)
//                 T3: COP-P Packet Loss (CRC Error on Frame #5) -> Automatic
//                     PLCW Retransmit=1 & Go-Back-N BRAM Replay (Frames #5 & #6
//                     recovered bit-exact at Responder)
//                 T4: COP-P Expedited (QoS=1) Bypass Transfer (bypasses V(S)/
//                     V(R), increments Responder 4-bit Expedited_Counter)
//                 T5: COP-P Lockout Injection -> Automatic CCSDS 211.0-B-6
//                     Annex B SET V(R) SPDU Recovery & Queue Replay
//                 T6: Half-Duplex Hailing, Token Pass (Caller -> Responder),
//                     Reverse Data Transfer (Responder -> Caller), & Token Return
//                 T7: Coordinated Session Termination (RNMD X=5 Handshake ->
//                     both nodes return cleanly to S_INACTIVE)
//                 T8: Hail Retry & Timeout Fault Detection (Responder offline
//                     -> Caller retries cfg_hail_retry_max times & flags fault)
//               Single-thread synchronous TB (zero fork/join, non-automatic
//               tasks for 100% Vivado 2026.1.1 xsim stability).
// =============================================================================
`timescale 1ns / 1ps

module tb_prox1_hailing_copp;
  import ccsds_pkg::*;

  logic clk;
  logic rst_n;
  initial clk = 1'b0;
  always #5 clk = ~clk; // 100 MHz

  // ---------------------------------------------------------------------------
  // Node A (Caller / Orbiter) & Node B (Responder / Lander) Signals
  // ---------------------------------------------------------------------------
  logic [2:0]  cfg_duplex;
  logic [12:0] cfg_tx_p;
  logic [12:0] cfg_rx_p;
  logic [12:0] cfg_pl_ext;
  logic        cfg_send_ext;
  logic [15:0] cfg_t_hail;
  logic [3:0]  cfg_hail_max;
  logic [15:0] cfg_t_retrans;

  logic        a_start, a_pass_tok, a_nmd, a_req_plcw, a_force_rst;
  logic        b_start, b_pass_tok, b_nmd, b_req_plcw, b_force_rst;
  logic        b_offline;

  // User TX/RX streams
  logic [7:0]  a_utx_tdata;  logic a_utx_tvalid, a_utx_tready, a_utx_tlast, a_utx_qos;
  logic [7:0]  a_urx_tdata;  logic a_urx_tvalid, a_urx_tlast, a_urx_qos; logic [7:0] a_urx_seq;

  logic [7:0]  b_utx_tdata;  logic b_utx_tvalid, b_utx_tready, b_utx_tlast, b_utx_qos;
  logic [7:0]  b_urx_tdata;  logic b_urx_tvalid, b_urx_tlast, b_urx_qos; logic [7:0] b_urx_seq;

  // Link wires (A -> B and B -> A)
  logic [7:0]  a2b_tdata; logic a2b_tvalid, a2b_tready, a2b_tlast;
  logic [7:0]  b2a_tdata; logic b2a_tvalid, b2a_tready, b2a_tlast;

  // Channel impairment controls on A -> B link (single-driver arm pulses)
  logic        arm_crc_err_pulse;
  logic        arm_corrupt_seq_pulse;
  logic        crc_err_armed_q;
  logic        corrupt_seq_armed_q;
  logic [7:0]  inj_fake_seq_val;
  logic        a2b_crc_ok_wire;
  logic [7:0]  a2b_tdata_imp;
  logic [8:0]  a2b_byte_idx_q;
  logic        a2b_is_uframe_q;
  logic        a2b_drop_active_q;
  logic        a2b_seq_mod_active_q;

  // Status outputs
  logic [2:0]  a_state, b_state;
  logic        a_active, b_active;
  logic        a_tok, b_tok;
  logic        a_closed, b_closed;
  logic        a_fault, b_fault;
  logic [2:0]  a_neg_dup, b_neg_dup;
  logic [12:0] a_neg_tx, b_neg_tx;
  logic [12:0] a_neg_rx, b_neg_rx;
  logic [12:0] a_neg_ext, b_neg_ext;
  logic [7:0]  a_vs, a_nnr, a_vr, b_vs, b_nnr, b_vr;
  logic [3:0]  a_exp_cnt, b_exp_cnt;
  logic        a_lock, b_lock;
  logic [3:0]  a_qcnt, b_qcnt;
  logic [15:0] a_retx, b_retx;
  ccsds_plcw_t a_last_plcw, b_last_plcw;
  logic        a_plcw_v, b_plcw_v;

  // Channel impairment tracker on A -> B link
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      a2b_byte_idx_q       <= 9'd0;
      a2b_is_uframe_q      <= 1'b0;
      a2b_drop_active_q    <= 1'b0;
      a2b_seq_mod_active_q <= 1'b0;
      crc_err_armed_q      <= 1'b0;
      corrupt_seq_armed_q  <= 1'b0;
    end else begin
      if (arm_crc_err_pulse)     crc_err_armed_q     <= 1'b1;
      if (arm_corrupt_seq_pulse) corrupt_seq_armed_q <= 1'b1;

      if (a2b_tvalid && a2b_tready && !b_offline) begin
        if (a2b_byte_idx_q == 9'd0) begin
          // Byte 0 bit [4] is pdu_type_id (0 = U-frame, 1 = SPDU)
          a2b_is_uframe_q <= ~a2b_tdata[4];
          if (~a2b_tdata[4]) begin
            if (crc_err_armed_q) begin
              a2b_drop_active_q <= 1'b1;
              crc_err_armed_q   <= 1'b0;
            end
            if (corrupt_seq_armed_q) begin
              a2b_seq_mod_active_q <= 1'b1;
              corrupt_seq_armed_q  <= 1'b0;
            end
          end
        end
        if (a2b_tlast) begin
          a2b_byte_idx_q       <= 9'd0;
          a2b_drop_active_q    <= 1'b0;
          a2b_seq_mod_active_q <= 1'b0;
        end else begin
          a2b_byte_idx_q <= a2b_byte_idx_q + 9'd1;
        end
      end
    end
  end

  assign a2b_crc_ok_wire = ~a2b_drop_active_q;
  assign a2b_tdata_imp   = (a2b_seq_mod_active_q && (a2b_byte_idx_q == 9'd4)) ? inj_fake_seq_val : a2b_tdata;

  // ---------------------------------------------------------------------------
  // Instantiate Node A (Caller / Orbiter, SCID=0x111)
  // ---------------------------------------------------------------------------
  ccsds_prox1_session_copp u_caller (
    .clk                  (clk),
    .rst_n                (rst_n),
    .cfg_is_caller        (1'b1),
    .cfg_local_scid       (10'h111),
    .cfg_remote_scid      (10'h222),
    .cfg_pcid             (1'b0),
    .cfg_port_id          (3'd2),
    .cfg_duplex_mode      (cfg_duplex),
    .cfg_tx_param_bits    (cfg_tx_p),
    .cfg_rx_param_bits    (cfg_rx_p),
    .cfg_pl_ext_bits      (cfg_pl_ext),
    .cfg_send_pl_ext      (cfg_send_ext),
    .cfg_window_half_w    (8'd16),
    .cfg_t_hail_cycles    (cfg_t_hail),
    .cfg_hail_retry_max   (cfg_hail_max),
    .cfg_t_retrans_cycles (cfg_t_retrans),
    .cfg_retrans_limit    (4'd4),
    .phy_no_rf_avail      (1'b0),
    .phy_no_bit_lock      (1'b0),
    .rx_wait_flag_in      (1'b0),
    .start_session_pulse  (a_start),
    .pass_token_pulse     (a_pass_tok),
    .local_nmd_pulse      (a_nmd),
    .req_plcw_pulse       (a_req_plcw),
    .force_reset_pulse    (a_force_rst),
    .s_user_tx_tdata      (a_utx_tdata),
    .s_user_tx_tvalid     (a_utx_tvalid),
    .s_user_tx_tready     (a_utx_tready),
    .s_user_tx_tlast      (a_utx_tlast),
    .s_user_tx_qos_exp    (a_utx_qos),
    .m_user_rx_tdata      (a_urx_tdata),
    .m_user_rx_tvalid     (a_urx_tvalid),
    .m_user_rx_tlast      (a_urx_tlast),
    .m_user_rx_qos_exp    (a_urx_qos),
    .m_user_rx_seq_num    (a_urx_seq),
    .m_link_tx_tdata      (a2b_tdata),
    .m_link_tx_tvalid     (a2b_tvalid),
    .m_link_tx_tready     (b_offline ? 1'b1 : a2b_tready),
    .m_link_tx_tlast      (a2b_tlast),
    .s_link_rx_tdata      (b2a_tdata),
    .s_link_rx_tvalid     (b_offline ? 1'b0 : b2a_tvalid),
    .s_link_rx_tready     (b2a_tready),
    .s_link_rx_tlast      (b2a_tlast),
    .s_link_rx_crc_ok     (1'b1),
    .session_state        (a_state),
    .session_active       (a_active),
    .tx_token_held        (a_tok),
    .session_closed_pulse (a_closed),
    .session_fault        (a_fault),
    .neg_duplex_mode      (a_neg_dup),
    .neg_tx_param_bits    (a_neg_tx),
    .neg_rx_param_bits    (a_neg_rx),
    .neg_pl_ext_bits      (a_neg_ext),
    .tx_vs_out            (a_vs),
    .tx_nnr_out           (a_nnr),
    .rx_vr_out            (a_vr),
    .rx_exp_cnt_out       (a_exp_cnt),
    .rx_lockout_out       (a_lock),
    .sent_q_count_out     (a_qcnt),
    .retrans_count_out    (a_retx),
    .last_rx_plcw_out     (a_last_plcw),
    .last_rx_plcw_valid   (a_plcw_v)
  );

  // ---------------------------------------------------------------------------
  // Instantiate Node B (Responder / Lander, SCID=0x222)
  // ---------------------------------------------------------------------------
  ccsds_prox1_session_copp u_responder (
    .clk                  (clk),
    .rst_n                (rst_n),
    .cfg_is_caller        (1'b0),
    .cfg_local_scid       (10'h222),
    .cfg_remote_scid      (10'h111),
    .cfg_pcid             (1'b0),
    .cfg_port_id          (3'd2),
    .cfg_duplex_mode      (cfg_duplex),
    .cfg_tx_param_bits    (13'd0),
    .cfg_rx_param_bits    (13'd0),
    .cfg_pl_ext_bits      (13'd0),
    .cfg_send_pl_ext      (1'b0),
    .cfg_window_half_w    (8'd16),
    .cfg_t_hail_cycles    (cfg_t_hail),
    .cfg_hail_retry_max   (cfg_hail_max),
    .cfg_t_retrans_cycles (cfg_t_retrans),
    .cfg_retrans_limit    (4'd4),
    .phy_no_rf_avail      (1'b0),
    .phy_no_bit_lock      (1'b0),
    .rx_wait_flag_in      (1'b0),
    .start_session_pulse  (b_start),
    .pass_token_pulse     (b_pass_tok),
    .local_nmd_pulse      (b_nmd),
    .req_plcw_pulse       (b_req_plcw),
    .force_reset_pulse    (b_force_rst),
    .s_user_tx_tdata      (b_utx_tdata),
    .s_user_tx_tvalid     (b_utx_tvalid),
    .s_user_tx_tready     (b_utx_tready),
    .s_user_tx_tlast      (b_utx_tlast),
    .s_user_tx_qos_exp    (b_utx_qos),
    .m_user_rx_tdata      (b_urx_tdata),
    .m_user_rx_tvalid     (b_urx_tvalid),
    .m_user_rx_tlast      (b_urx_tlast),
    .m_user_rx_qos_exp    (b_urx_qos),
    .m_user_rx_seq_num    (b_urx_seq),
    .m_link_tx_tdata      (b2a_tdata),
    .m_link_tx_tvalid     (b2a_tvalid),
    .m_link_tx_tready     (b2a_tready),
    .m_link_tx_tlast      (b2a_tlast),
    .s_link_rx_tdata      (a2b_tdata_imp),
    .s_link_rx_tvalid     (b_offline ? 1'b0 : a2b_tvalid),
    .s_link_rx_tready     (a2b_tready),
    .s_link_rx_tlast      (a2b_tlast),
    .s_link_rx_crc_ok     (a2b_crc_ok_wire),
    .session_state        (b_state),
    .session_active       (b_active),
    .tx_token_held        (b_tok),
    .session_closed_pulse (b_closed),
    .session_fault        (b_fault),
    .neg_duplex_mode      (b_neg_dup),
    .neg_tx_param_bits    (b_neg_tx),
    .neg_rx_param_bits    (b_neg_rx),
    .neg_pl_ext_bits      (b_neg_ext),
    .tx_vs_out            (b_vs),
    .tx_nnr_out           (b_nnr),
    .rx_vr_out            (b_vr),
    .rx_exp_cnt_out       (b_exp_cnt),
    .rx_lockout_out       (b_lock),
    .sent_q_count_out     (b_qcnt),
    .retrans_count_out    (b_retx),
    .last_rx_plcw_out     (b_last_plcw),
    .last_rx_plcw_valid   (b_plcw_v)
  );

  // ---------------------------------------------------------------------------
  // RX Capture Monitors (Synchronous Posedge Capture)
  // ---------------------------------------------------------------------------
  logic [7:0] b_rx_frames [0:15][0:63];
  int         b_rx_len    [0:15];
  logic       b_rx_qos    [0:15];
  logic [7:0] b_rx_seq    [0:15];
  int         b_rx_fcnt;
  int         b_rx_bcnt;

  logic [7:0] a_rx_frames [0:15][0:63];
  int         a_rx_len    [0:15];
  logic       a_rx_qos    [0:15];
  logic [7:0] a_rx_seq    [0:15];
  int         a_rx_fcnt;
  int         a_rx_bcnt;

  logic       a_closed_seen;
  logic       b_closed_seen;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      b_rx_fcnt     <= 0;
      b_rx_bcnt     <= 0;
      a_rx_fcnt     <= 0;
      a_rx_bcnt     <= 0;
      a_closed_seen <= 1'b0;
      b_closed_seen <= 1'b0;
    end else begin
      if (a_closed) a_closed_seen <= 1'b1;
      if (b_closed) b_closed_seen <= 1'b1;

      if (b_urx_tvalid) begin
        if (b_rx_fcnt < 16 && b_rx_bcnt < 64) begin
          b_rx_frames[b_rx_fcnt][b_rx_bcnt] <= b_urx_tdata;
        end
        if (b_urx_tlast) begin
          if (b_rx_fcnt < 16) begin
            b_rx_len[b_rx_fcnt] <= b_rx_bcnt + 1;
            b_rx_qos[b_rx_fcnt] <= b_urx_qos;
            b_rx_seq[b_rx_fcnt] <= b_urx_seq;
          end
          b_rx_fcnt <= b_rx_fcnt + 1;
          b_rx_bcnt <= 0;
        end else begin
          b_rx_bcnt <= b_rx_bcnt + 1;
        end
      end

      if (a_urx_tvalid) begin
        if (a_rx_fcnt < 16 && a_rx_bcnt < 64) begin
          a_rx_frames[a_rx_fcnt][a_rx_bcnt] <= a_urx_tdata;
        end
        if (a_urx_tlast) begin
          if (a_rx_fcnt < 16) begin
            a_rx_len[a_rx_fcnt] <= a_rx_bcnt + 1;
            a_rx_qos[a_rx_fcnt] <= a_urx_qos;
            a_rx_seq[a_rx_fcnt] <= a_urx_seq;
          end
          a_rx_fcnt <= a_rx_fcnt + 1;
          a_rx_bcnt <= 0;
        end else begin
          a_rx_bcnt <= a_rx_bcnt + 1;
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Testbench Helpers (Single-Thread, Non-Automatic Tasks)
  // ---------------------------------------------------------------------------
  int pass_cnt;
  int fail_cnt;

  task reset_all();
    begin
      rst_n             = 1'b0;
      cfg_duplex        = 3'b001; // Full Duplex
      cfg_tx_p          = 13'h1A55;
      cfg_rx_p          = 13'h0C33;
      cfg_pl_ext        = 13'h15A7;
      cfg_send_ext      = 1'b1;
      cfg_t_hail        = 16'd120;
      cfg_hail_max      = 4'd2;
      cfg_t_retrans     = 16'd150;
      a_start           = 1'b0;
      a_pass_tok        = 1'b0;
      a_nmd             = 1'b0;
      a_req_plcw        = 1'b0;
      a_force_rst       = 1'b0;
      b_start           = 1'b0;
      b_pass_tok        = 1'b0;
      b_nmd             = 1'b0;
      b_req_plcw        = 1'b0;
      b_force_rst       = 1'b0;
      b_offline         = 1'b0;
      a_utx_tdata       = 8'h00;
      a_utx_tvalid      = 1'b0;
      a_utx_tlast       = 1'b0;
      a_utx_qos         = 1'b0;
      b_utx_tdata       = 8'h00;
      b_utx_tvalid      = 1'b0;
      b_utx_tlast       = 1'b0;
      b_utx_qos         = 1'b0;
      arm_crc_err_pulse     = 1'b0;
      arm_corrupt_seq_pulse = 1'b0;
      inj_fake_seq_val      = 8'h80;
      repeat (6) @(posedge clk);
      @(negedge clk);
      rst_n = 1'b1;
      repeat (4) @(posedge clk);
    end
  endtask

  task step_cycles(input int n);
    begin
      repeat (n) @(posedge clk);
    end
  endtask

  task send_caller_frame(input logic qos_exp, input int len, input logic [7:0] seed);
    int i;
    int guard;
    begin
      for (i = 0; i < len; i = i + 1) begin
        @(negedge clk);
        a_utx_tvalid = 1'b1;
        a_utx_qos    = qos_exp;
        a_utx_tdata  = seed + i[7:0];
        a_utx_tlast  = (i == (len - 1));
        guard = 0;
        @(posedge clk);
        while (!a_utx_tready && guard < 2000) begin
          guard = guard + 1;
          @(posedge clk);
        end
      end
      @(negedge clk);
      a_utx_tvalid = 1'b0;
      a_utx_tlast  = 1'b0;
    end
  endtask

  task send_responder_frame(input logic qos_exp, input int len, input logic [7:0] seed);
    int i;
    int guard;
    begin
      for (i = 0; i < len; i = i + 1) begin
        @(negedge clk);
        b_utx_tvalid = 1'b1;
        b_utx_qos    = qos_exp;
        b_utx_tdata  = seed + i[7:0];
        b_utx_tlast  = (i == (len - 1));
        guard = 0;
        @(posedge clk);
        while (!b_utx_tready && guard < 2000) begin
          guard = guard + 1;
          @(posedge clk);
        end
      end
      @(negedge clk);
      b_utx_tvalid = 1'b0;
      b_utx_tlast  = 1'b0;
    end
  endtask

  // ---------------------------------------------------------------------------
  // Main Test Sequence
  // ---------------------------------------------------------------------------
  initial begin : main_tb
    int i, j, errs;
    int exp_before;
    int retx_before;
    pass_cnt = 0;
    fail_cnt = 0;

    // =========================================================================
    // T1: Full-Duplex Hailing & Session Establishment + MIB Negotiation
    // =========================================================================
    reset_all();
    @(negedge clk);
    a_start = 1'b1;
    @(posedge clk);
    @(negedge clk);
    a_start = 1'b0;

    step_cycles(120);
    if (a_active && b_active && (a_state == 3'd4) && (b_state == 3'd4) &&
        (b_neg_dup == 3'b001) && (b_neg_tx == 13'h1A55) &&
        (b_neg_rx == 13'h0C33) && (b_neg_ext == 13'h15A7)) begin
      $display("[PASS] T1: Full-Duplex Hailing & Session Active (TX=0x%04h RX=0x%04h EXT=0x%04h)",
               b_neg_tx, b_neg_rx, b_neg_ext);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T1: a_st=%0d b_st=%0d dup=%0d tx=0x%04h rx=0x%04h ext=0x%04h",
               a_state, b_state, b_neg_dup, b_neg_tx, b_neg_rx, b_neg_ext);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T2: COP-P Sequence-Controlled (QoS=0) 4-Frame Transfer + ACK Purge
    // =========================================================================
    send_caller_frame(1'b0, 12, 8'h10);
    send_caller_frame(1'b0, 12, 8'h20);
    send_caller_frame(1'b0, 12, 8'h30);
    send_caller_frame(1'b0, 12, 8'h40);
    step_cycles(180);

    errs = 0;
    if (b_rx_fcnt != 4) errs = errs + 1;
    for (i = 0; i < 4; i = i + 1) begin
      if (b_rx_len[i] != 12 || b_rx_seq[i] != i[7:0] || b_rx_qos[i] != 1'b0) errs = errs + 1;
      for (j = 0; j < 12; j = j + 1) begin
        if (b_rx_frames[i][j] !== (((i + 1) << 4) + j)) errs = errs + 1;
      end
    end
    if (errs == 0 && (a_vs == 8'd4) && (a_nnr == 8'd4) && (b_vr == 8'd4) && (a_qcnt == 4'd0)) begin
      $display("[PASS] T2: COP-P Seq-Ctrl 4-Frame Transfer (V(S)=%0d NN(R)=%0d V(R)=%0d Q=%0d, 48/48B exact)",
               a_vs, a_nnr, b_vr, a_qcnt);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T2: errs=%0d fcnt=%0d vs=%0d nnr=%0d vr=%0d q=%0d",
               errs, b_rx_fcnt, a_vs, a_nnr, b_vr, a_qcnt);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T3: COP-P Packet Loss (CRC Error on Frame #4) -> Go-Back-N BRAM Replay
    // =========================================================================
    retx_before = a_retx;
    @(negedge clk);
    arm_crc_err_pulse = 1'b1; // Corrupt Frame #4 (seq=4) on the wire
    @(posedge clk);
    @(negedge clk);
    arm_crc_err_pulse = 1'b0;
    send_caller_frame(1'b0, 10, 8'h50); // seq=4 (corrupted -> rejected)
    send_caller_frame(1'b0, 10, 8'h60); // seq=5 (gap -> triggers PLCW retransmit=1!)
    step_cycles(300);

    errs = 0;
    if (b_rx_fcnt != 6) errs = errs + 1;
    for (j = 0; j < 10; j = j + 1) begin
      if (b_rx_frames[4][j] !== (8'h50 + j[7:0])) errs = errs + 1;
      if (b_rx_frames[5][j] !== (8'h60 + j[7:0])) errs = errs + 1;
    end
    if (errs == 0 && (a_vs == 8'd6) && (a_nnr == 8'd6) && (b_vr == 8'd6) &&
        (a_qcnt == 4'd0) && (a_retx > retx_before)) begin
      $display("[PASS] T3: COP-P CRC Loss -> Automatic Go-Back-N BRAM Replay (V(R)=%0d, Retx=%0d, 20/20B exact)",
               b_vr, a_retx);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T3: errs=%0d fcnt=%0d vs=%0d nnr=%0d vr=%0d q=%0d retx=%0d",
               errs, b_rx_fcnt, a_vs, a_nnr, b_vr, a_qcnt, a_retx);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T4: COP-P Expedited (QoS=1) Bypass Transfer
    // =========================================================================
    exp_before = b_exp_cnt;
    send_caller_frame(1'b1, 8, 8'hA0); // QoS=1 Expedited
    step_cycles(120);

    errs = 0;
    if (b_rx_fcnt != 7 || b_rx_qos[6] != 1'b1 || b_rx_len[6] != 8) errs = errs + 1;
    for (j = 0; j < 8; j = j + 1) begin
      if (b_rx_frames[6][j] !== (8'hA0 + j[7:0])) errs = errs + 1;
    end
    if (errs == 0 && (a_vs == 8'd6) && (b_vr == 8'd6) && (b_exp_cnt == ((exp_before + 1) & 4'hF))) begin
      $display("[PASS] T4: COP-P Expedited (QoS=1) Bypass (V(S)=%0d unchanged, ExpCnt=%0d->%0d, 8/8B exact)",
               a_vs, exp_before, b_exp_cnt);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T4: errs=%0d fcnt=%0d qos=%0d vs=%0d vr=%0d exp=%0d->%0d",
               errs, b_rx_fcnt, b_rx_qos[6], a_vs, b_vr, exp_before, b_exp_cnt);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T5: COP-P Lockout Injection -> Automatic Annex B SET V(R) Recovery + Replay
    // =========================================================================
    @(negedge clk);
    inj_fake_seq_val      = 8'h80; // Far outside [-16, +16) window -> forces Lockout!
    arm_corrupt_seq_pulse = 1'b1;
    @(posedge clk);
    @(negedge clk);
    arm_corrupt_seq_pulse = 1'b0;
    send_caller_frame(1'b0, 10, 8'h70); // seq=6 on wire corrupted to 0x80 -> Lockout -> SET V(R)=6 -> Replay!
    step_cycles(350);

    errs = 0;
    if (b_rx_fcnt != 8 || b_rx_seq[7] != 8'd6) errs = errs + 1;
    for (j = 0; j < 10; j = j + 1) begin
      if (b_rx_frames[7][j] !== (8'h70 + j[7:0])) errs = errs + 1;
    end
    if (errs == 0 && !b_lock && (a_vs == 8'd7) && (a_nnr == 8'd7) && (b_vr == 8'd7) && (a_qcnt == 4'd0)) begin
      $display("[PASS] T5: COP-P Lockout -> Automatic SET V(R) SPDU Recovery & Replay (Lockout=0, V(R)=%0d)",
               b_vr);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T5: errs=%0d lock=%0d fcnt=%0d vs=%0d nnr=%0d vr=%0d q=%0d",
               errs, b_lock, b_rx_fcnt, a_vs, a_nnr, b_vr, a_qcnt);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T6: Half-Duplex Hailing, Token Pass (A -> B), Reverse Data (B -> A), Token Return
    // =========================================================================
    reset_all();
    cfg_duplex = 3'b010; // Half Duplex
    @(negedge clk);
    a_start = 1'b1;
    @(posedge clk);
    @(negedge clk);
    a_start = 1'b0;
    step_cycles(120);

    // Caller should be S_DATA_ACTIVE (tok=1), Responder should be S_HDX_RX (tok=0)
    errs = 0;
    if (!(a_state == 3'd4 && a_tok == 1'b1 && b_state == 3'd5 && b_tok == 1'b0 && b_neg_dup == 3'b010)) begin
      errs = errs + 1;
    end

    // Caller sends 1 frame, then passes TX token to Responder
    send_caller_frame(1'b0, 8, 8'hB0);
    step_cycles(40);
    @(negedge clk);
    a_pass_tok = 1'b1;
    @(posedge clk);
    @(negedge clk);
    a_pass_tok = 1'b0;
    step_cycles(80);

    // Now Responder should hold token (S_DATA_ACTIVE, b_tok=1) and Caller is S_HDX_RX (a_tok=0)
    if (!(a_state == 3'd5 && a_tok == 1'b0 && b_state == 3'd4 && b_tok == 1'b1)) begin
      errs = errs + 1;
    end

    // Responder sends reverse-link frame to Caller, then returns token
    send_responder_frame(1'b0, 10, 8'hC0);
    step_cycles(40);
    @(negedge clk);
    b_pass_tok = 1'b1;
    @(posedge clk);
    @(negedge clk);
    b_pass_tok = 1'b0;
    step_cycles(80);

    if (a_rx_fcnt != 1 || a_rx_len[0] != 10 || !(a_state == 3'd4 && a_tok == 1'b1 && b_state == 3'd5)) begin
      errs = errs + 1;
    end
    for (j = 0; j < 10; j = j + 1) begin
      if (a_rx_frames[0][j] !== (8'hC0 + j[7:0])) errs = errs + 1;
    end

    if (errs == 0) begin
      $display("[PASS] T6: Half-Duplex Hailing, Token Pass (A->B), Reverse Data (10/10B), & Token Return");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T6: errs=%0d a_st=%0d a_tok=%0d b_st=%0d b_tok=%0d a_fcnt=%0d",
               errs, a_state, a_tok, b_state, b_tok, a_rx_fcnt);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T7: Coordinated Session Termination (RNMD X=5 Handshake)
    // =========================================================================
    reset_all();
    cfg_duplex = 3'b001; // Full Duplex
    @(negedge clk);
    a_start = 1'b1;
    @(posedge clk);
    @(negedge clk);
    a_start = 1'b0;
    step_cycles(120);

    // Caller asserts Local No More Data (RNMD), then Responder asserts Local NMD
    @(negedge clk);
    a_nmd = 1'b1;
    @(posedge clk);
    @(negedge clk);
    a_nmd = 1'b0;
    step_cycles(40);

    @(negedge clk);
    b_nmd = 1'b1;
    @(posedge clk);
    @(negedge clk);
    b_nmd = 1'b0;
    step_cycles(60);

    if ((a_state == 3'd0) && (b_state == 3'd0) && a_closed_seen && b_closed_seen) begin
      $display("[PASS] T7: Coordinated Session Termination (RNMD X=5 -> Both Nodes S_INACTIVE)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T7: a_st=%0d b_st=%0d a_cl=%0d b_cl=%0d",
               a_state, b_state, a_closed_seen, b_closed_seen);
      fail_cnt = fail_cnt + 1;
    end

    // =========================================================================
    // T8: Hail Timeout & Retry Exhaustion Fault Detection (Responder Offline)
    // =========================================================================
    reset_all();
    b_offline    = 1'b1;
    cfg_t_hail   = 16'd40;
    cfg_hail_max = 4'd2;
    @(negedge clk);
    a_start = 1'b1;
    @(posedge clk);
    @(negedge clk);
    a_start = 1'b0;
    step_cycles(450);

    if ((a_state == 3'd0) && a_fault) begin
      $display("[PASS] T8: Hail Timeout & Retry Exhaustion (Offline Responder -> S_INACTIVE + Fault=1)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T8: a_st=%0d a_fault=%0d", a_state, a_fault);
      fail_cnt = fail_cnt + 1;
    end

    $display("======================================================================");
    $display("[TB-PROX1-HAILING-COPP] COMPLETE: %0d PASS / %0d FAIL", pass_cnt, fail_cnt);
    $display("======================================================================");
    if (fail_cnt != 0) $fatal(1, "Proximity-1 Hailing/COP-P verification failed!");
    $finish;
  end

endmodule : tb_prox1_hailing_copp
