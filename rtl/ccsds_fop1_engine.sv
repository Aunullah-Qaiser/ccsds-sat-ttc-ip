//=============================================================================
// File Name   : ccsds_fop1_engine.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : CCSDS 232.1-B-2 (Communications Operation Procedure-1, FOP-1)
// Description : Synthesizable Full COP-1 FOP-1 Engine with Device-Agnostic
//               BRAM-Inferred Sent_Queue & Go-Back-N Retransmission:
//                 - Tracks FOP-1 operational state (S1_ACTIVE, S2_RETX_NO_WAIT,
//                   S3_RETX_WITH_WAIT, S6_SUSPENDED)
//                 - Maintains Transmitter Frame Sequence Number V(S),
//                   Expected Acknowledgment Number NN(R), and highest sent
//                   sequence bound V(S)_high
//                 - Device-agnostic synchronous Simple Dual-Port BRAM
//                   Sent_Queue (`sent_q_ram`: QUEUE_DEPTH x MAX_FRAME_BYTES,
//                   default 16 x 256B = 4 KB = 1x 36Kb BRAM) with zero async
//                   reset on memory contents
//                 - Cut-through AXI4-Stream Type-AD ingest (`s_axis_ad_*`)
//                   that simultaneously streams out on `m_axis_fop_*` and
//                   records frames into `sent_q_ram`
//                 - Automatic Go-Back-N Sent_Queue replay on T1 timeout or
//                   CLCW Retransmit_Flag == 1, with stall-safe 1-byte/clk
//                   BRAM streaming and dynamic skip of mid-replay ACKed frames
//                 - Full CLCW validation (ctrl_word_type==0, clcw_version==0,
//                   cop_in_effect==2'b01, vcid==target_vcid_cfg, modular window
//                   guard), Wait_Flag suspension (S3_RETX_WITH_WAIT),
//                   Lockout_Flag halt, and Transmission_Limit suspension (S6)
//                 - Official CCSDS 232.1-B-2 Type-BC Control Directives:
//                   * Unlock (1B: 8'h00) — manual or auto on CLCW Lockout
//                   * Set V(R) (3B: 8'h82, 8'h00, V*(R)) with V(S)/NN(R) sync
//                 - 100% backward compatible with legacy pulse-only callers
//=============================================================================
`timescale 1ns / 1ps

module ccsds_fop1_engine
  import ccsds_pkg::*;
#(
  parameter int unsigned TRANSMISSION_LIMIT = 4,
  parameter int unsigned QUEUE_DEPTH        = 16,
  parameter int unsigned MAX_FRAME_BYTES    = 256
) (
  input  logic        clk,
  input  logic        rst_n,

  // Configuration
  input  logic [5:0]  target_vcid_cfg,
  input  logic [7:0]  sliding_win_k_cfg,
  input  logic [15:0] t1_timeout_cycles_cfg,

  // Legacy Outgoing Type-AD Frame Handshake (preserved for backward compatibility)
  input  logic        tx_type_ad_req_pulse,
  output logic        tx_window_open_out,
  output logic [7:0]  fop1_vs_out,
  output logic [7:0]  fop1_nnr_out,

  // Incoming Downlink CLCW from TM/AOS Deframer
  input  logic        rx_clcw_valid_pulse,
  input  ccsds_clcw_t rx_clcw_in,

  // FOP-1 Directives & Alerts (existing)
  output logic        fop1_retransmit_pulse_out,
  output logic [7:0]  fop1_replay_from_seq_out,
  output logic        fop1_unlock_req_out,
  output logic        fop1_alert_tx_limit_out,
  output logic [15:0] fop1_ack_cnt_out,
  output logic [15:0] fop1_retransmit_cnt_out,

  // Phase 4 Full FOP-1 Control & Type-BC Directives (default-0)
  input  logic        auto_bc_unlock_en_cfg = 1'b0,
  input  logic        bc_unlock_cmd_pulse   = 1'b0,
  input  logic        bc_set_vr_cmd_pulse   = 1'b0,
  input  logic [7:0]  bc_set_vr_val_in      = 8'd0,
  input  logic        fop1_resume_pulse     = 1'b0,

  // Phase 4 Type-AD AXI4-Stream Input to Sent_Queue (default-0)
  input  logic        s_axis_ad_tvalid      = 1'b0,
  output logic        s_axis_ad_tready,
  input  logic [7:0]  s_axis_ad_tdata       = 8'd0,
  input  logic        s_axis_ad_tlast       = 1'b0,
  input  logic [9:0]  s_axis_ad_len_in      = 10'd0,

  // Phase 4 FOP-1 AXI4-Stream Output to TC CLTU Framer (default-ready)
  output logic        m_axis_fop_tvalid,
  input  logic        m_axis_fop_tready     = 1'b1,
  output logic [7:0]  m_axis_fop_tdata,
  output logic        m_axis_fop_tlast,
  output logic [7:0]  m_axis_fop_ns_out,
  output logic [9:0]  m_axis_fop_len_out,
  output logic        m_axis_fop_is_bc_out,
  output logic        m_axis_fop_is_retx_out,
  output logic [1:0]  fop1_state_out,
  output logic [7:0]  fop1_sent_q_count_out
);

  localparam int unsigned SLOT_W    = $clog2(QUEUE_DEPTH);
  localparam int unsigned BYTE_W    = $clog2(MAX_FRAME_BYTES);
  localparam int unsigned RAM_DEPTH = QUEUE_DEPTH * MAX_FRAME_BYTES;
  localparam int unsigned RAM_AW    = SLOT_W + BYTE_W;

  typedef enum logic [1:0] {
    FOP_S1_ACTIVE         = 2'd0,
    FOP_S2_RETX_NO_WAIT   = 2'd1,
    FOP_S3_RETX_WITH_WAIT = 2'd2,
    FOP_S6_SUSPENDED      = 2'd3
  } fop1_state_e;

  typedef enum logic [1:0] {
    SQ_IDLE      = 2'd0,
    SQ_TX_NEW    = 2'd1,
    SQ_RETX_SEND = 2'd2,
    SQ_BC_SEND   = 2'd3
  } sq_state_e;

  fop1_state_e fop_state_q;
  sq_state_e   sq_state_q;

  logic [7:0]  vs_q;
  logic [7:0]  vs_high_q;
  logic [7:0]  nnr_q;
  logic [15:0] t1_cnt_q;
  logic        timer_active_q;
  logic        lockout_halted_q;
  logic        wait_flag_q;
  logic        suspended_q;
  logic [15:0] consec_retx_q;
  logic [15:0] ack_cnt_q;
  logic [15:0] retx_cnt_q;

  // Sent_Queue metadata (per-slot)
  logic [QUEUE_DEPTH-1:0] slot_valid_q;
  logic [7:0]             slot_seq_q [0:QUEUE_DEPTH-1];
  logic [9:0]             slot_len_q [0:QUEUE_DEPTH-1];

  // Sent_Queue active ingest / replay / Type-BC state
  logic [BYTE_W-1:0] wr_byte_idx_q;
  logic              retx_pending_q;
  logic [7:0]        retx_seq_q;
  logic [7:0]        retx_end_q;
  logic [BYTE_W-1:0] retx_byte_idx_q;
  logic [9:0]        retx_frame_len_q;

  logic              bc_pending_q;
  logic              bc_is_set_vr_q;
  logic [7:0]        bc_set_vr_val_q;
  logic [1:0]        bc_byte_idx_q;

  // Device-Agnostic Simple Dual-Port BRAM for Sent_Queue (Zero Async Reset)
  logic [7:0]        sent_q_ram [0:RAM_DEPTH-1];
  logic              ram_wr_en;
  logic [RAM_AW-1:0] ram_wr_addr;
  logic [7:0]        ram_wr_data;
  logic [RAM_AW-1:0] ram_rd_addr;
  logic [7:0]        ram_rd_data_q;

  always_ff @(posedge clk) begin
    if (ram_wr_en) begin
      sent_q_ram[ram_wr_addr] <= ram_wr_data;
    end
    ram_rd_data_q <= sent_q_ram[ram_rd_addr];
  end

  logic       sq_mode_active;
  logic [7:0] outstanding_frames;
  logic       fop_out_ready;
  logic       sq_can_accept_ad;

  assign sq_mode_active     = (slot_valid_q != '0) || (sq_state_q == SQ_TX_NEW) || retx_pending_q;
  assign outstanding_frames = sq_mode_active ? (vs_high_q - nnr_q) : (vs_q - nnr_q);
  assign fop_out_ready      = !m_axis_fop_tvalid || m_axis_fop_tready;

  assign tx_window_open_out = (!lockout_halted_q) && (!suspended_q) && (!wait_flag_q) &&
                              (outstanding_frames < sliding_win_k_cfg);

  assign sq_can_accept_ad   = tx_window_open_out &&
                              (outstanding_frames < 8'(QUEUE_DEPTH)) &&
                              !bc_pending_q && !retx_pending_q &&
                              !slot_valid_q[vs_q[SLOT_W-1:0]];

  assign fop1_vs_out             = vs_q;
  assign fop1_nnr_out            = nnr_q;
  assign fop1_ack_cnt_out        = ack_cnt_q;
  assign fop1_retransmit_cnt_out = retx_cnt_q;
  assign fop1_alert_tx_limit_out = suspended_q;
  assign fop1_state_out          = fop_state_q;

  // Count occupied Sent_Queue slots
  always_comb begin
    logic [7:0] cnt;
    cnt = 8'd0;
    for (int s = 0; s < QUEUE_DEPTH; s++) begin
      if (slot_valid_q[s]) cnt = cnt + 8'd1;
    end
    fop1_sent_q_count_out = cnt;
  end

  // AXI4-Stream input backpressure & BRAM write/read address mux
  always_comb begin
    s_axis_ad_tready = 1'b0;
    ram_wr_en        = 1'b0;
    ram_wr_addr      = {vs_q[SLOT_W-1:0], {BYTE_W{1'b0}}};
    ram_wr_data      = s_axis_ad_tdata;
    ram_rd_addr      = {retx_seq_q[SLOT_W-1:0], {BYTE_W{1'b0}}};

    if (sq_state_q == SQ_IDLE) begin
      if (sq_can_accept_ad && fop_out_ready) begin
        s_axis_ad_tready = 1'b1;
        if (s_axis_ad_tvalid) begin
          ram_wr_en   = 1'b1;
          ram_wr_addr = {vs_q[SLOT_W-1:0], {BYTE_W{1'b0}}};
        end
      end
      ram_rd_addr = {retx_seq_q[SLOT_W-1:0], {BYTE_W{1'b0}}};
    end else if (sq_state_q == SQ_TX_NEW) begin
      s_axis_ad_tready = fop_out_ready;
      if (s_axis_ad_tvalid && fop_out_ready) begin
        ram_wr_en   = 1'b1;
        ram_wr_addr = {vs_q[SLOT_W-1:0], wr_byte_idx_q};
      end
    end else if (sq_state_q == SQ_RETX_SEND) begin
      if (fop_out_ready) begin
        ram_rd_addr = {retx_seq_q[SLOT_W-1:0], retx_byte_idx_q + BYTE_W'(1)};
      end else begin
        ram_rd_addr = {retx_seq_q[SLOT_W-1:0], retx_byte_idx_q};
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      fop_state_q               <= FOP_S1_ACTIVE;
      sq_state_q                <= SQ_IDLE;
      vs_q                      <= 8'd0;
      vs_high_q                 <= 8'd0;
      nnr_q                     <= 8'd0;
      t1_cnt_q                  <= 16'd0;
      timer_active_q            <= 1'b0;
      lockout_halted_q          <= 1'b0;
      wait_flag_q               <= 1'b0;
      suspended_q               <= 1'b0;
      consec_retx_q             <= 16'd0;
      ack_cnt_q                 <= 16'd0;
      retx_cnt_q                <= 16'd0;
      slot_valid_q              <= '0;
      for (int s = 0; s < QUEUE_DEPTH; s++) begin
        slot_seq_q[s] <= 8'd0;
        slot_len_q[s] <= 10'd0;
      end
      wr_byte_idx_q             <= '0;
      retx_pending_q            <= 1'b0;
      retx_seq_q                <= 8'd0;
      retx_end_q                <= 8'd0;
      retx_byte_idx_q           <= '0;
      retx_frame_len_q          <= 10'd0;
      bc_pending_q              <= 1'b0;
      bc_is_set_vr_q            <= 1'b0;
      bc_set_vr_val_q           <= 8'd0;
      bc_byte_idx_q             <= 2'd0;
      fop1_retransmit_pulse_out <= 1'b0;
      fop1_replay_from_seq_out  <= 8'd0;
      fop1_unlock_req_out       <= 1'b0;
      m_axis_fop_tvalid         <= 1'b0;
      m_axis_fop_tdata          <= 8'd0;
      m_axis_fop_tlast          <= 1'b0;
      m_axis_fop_ns_out         <= 8'd0;
      m_axis_fop_len_out        <= 10'd0;
      m_axis_fop_is_bc_out      <= 1'b0;
      m_axis_fop_is_retx_out    <= 1'b0;
    end else begin
      fop1_retransmit_pulse_out <= 1'b0;

      if (m_axis_fop_tready) begin
        m_axis_fop_tvalid <= 1'b0;
        m_axis_fop_tlast  <= 1'b0;
      end

      // Manual resume from S6_SUSPENDED
      if (fop1_resume_pulse && suspended_q) begin
        suspended_q   <= 1'b0;
        consec_retx_q <= 16'd0;
        fop_state_q   <= FOP_S1_ACTIVE;
      end

      // Manual Type-BC Directives
      if (bc_unlock_cmd_pulse) begin
        bc_pending_q   <= 1'b1;
        bc_is_set_vr_q <= 1'b0;
      end else if (bc_set_vr_cmd_pulse) begin
        bc_pending_q    <= 1'b1;
        bc_is_set_vr_q  <= 1'b1;
        bc_set_vr_val_q <= bc_set_vr_val_in;
        vs_q            <= bc_set_vr_val_in;
        vs_high_q       <= bc_set_vr_val_in;
        nnr_q           <= bc_set_vr_val_in;
        slot_valid_q    <= '0;
        retx_pending_q  <= 1'b0;
        timer_active_q  <= 1'b0;
        t1_cnt_q        <= 16'd0;
        consec_retx_q   <= 16'd0;
        lockout_halted_q <= 1'b0;
        fop1_unlock_req_out <= 1'b0;
        if (!suspended_q) fop_state_q <= FOP_S1_ACTIVE;
      end

      // -----------------------------------------------------------------------
      // Sent_Queue & Type-BC AXI4-Stream Datapath FSM
      // -----------------------------------------------------------------------
      case (sq_state_q)
        SQ_IDLE: begin
          if (bc_pending_q) begin
            bc_byte_idx_q <= 2'd0;
            sq_state_q    <= SQ_BC_SEND;
          end else if (retx_pending_q && !wait_flag_q && !lockout_halted_q && !suspended_q) begin
            if (retx_seq_q == retx_end_q) begin
              retx_pending_q <= 1'b0;
              if (slot_valid_q != '0) begin
                timer_active_q <= 1'b1;
                t1_cnt_q       <= 16'd0;
              end
            end else if (!slot_valid_q[retx_seq_q[SLOT_W-1:0]]) begin
              // Skip slot already acknowledged by a CLCW
              retx_seq_q <= retx_seq_q + 8'd1;
            end else begin
              // ram_rd_data_q latches byte 0 at this edge
              retx_byte_idx_q  <= '0;
              retx_frame_len_q <= slot_len_q[retx_seq_q[SLOT_W-1:0]];
              sq_state_q       <= SQ_RETX_SEND;
            end
          end else if (s_axis_ad_tvalid && s_axis_ad_tready) begin
            m_axis_fop_tvalid      <= 1'b1;
            m_axis_fop_tdata       <= s_axis_ad_tdata;
            m_axis_fop_tlast       <= s_axis_ad_tlast;
            m_axis_fop_ns_out      <= vs_q;
            m_axis_fop_len_out     <= s_axis_ad_len_in;
            m_axis_fop_is_bc_out   <= 1'b0;
            m_axis_fop_is_retx_out <= 1'b0;
            if (s_axis_ad_tlast) begin
              slot_valid_q[vs_q[SLOT_W-1:0]] <= 1'b1;
              slot_seq_q[vs_q[SLOT_W-1:0]]   <= vs_q;
              slot_len_q[vs_q[SLOT_W-1:0]]   <= 10'd1;
              vs_q                           <= vs_q + 8'd1;
              vs_high_q                      <= vs_q + 8'd1;
              timer_active_q                 <= 1'b1;
              t1_cnt_q                       <= 16'd0;
            end else begin
              wr_byte_idx_q <= BYTE_W'(1);
              sq_state_q    <= SQ_TX_NEW;
            end
          end
        end

        SQ_TX_NEW: begin
          if (s_axis_ad_tvalid && fop_out_ready) begin
            m_axis_fop_tvalid      <= 1'b1;
            m_axis_fop_tdata       <= s_axis_ad_tdata;
            m_axis_fop_tlast       <= s_axis_ad_tlast;
            m_axis_fop_ns_out      <= vs_q;
            m_axis_fop_len_out     <= s_axis_ad_len_in;
            m_axis_fop_is_bc_out   <= 1'b0;
            m_axis_fop_is_retx_out <= 1'b0;
            if (s_axis_ad_tlast) begin
              slot_valid_q[vs_q[SLOT_W-1:0]] <= 1'b1;
              slot_seq_q[vs_q[SLOT_W-1:0]]   <= vs_q;
              slot_len_q[vs_q[SLOT_W-1:0]]   <= 10'(wr_byte_idx_q) + 10'd1;
              vs_q                           <= vs_q + 8'd1;
              vs_high_q                      <= vs_q + 8'd1;
              timer_active_q                 <= 1'b1;
              t1_cnt_q                       <= 16'd0;
              sq_state_q                     <= SQ_IDLE;
            end else begin
              wr_byte_idx_q <= wr_byte_idx_q + BYTE_W'(1);
            end
          end
        end

        SQ_RETX_SEND: begin
          if (fop_out_ready) begin
            logic is_last_byte;
            is_last_byte           = ((10'(retx_byte_idx_q) + 10'd1) >= retx_frame_len_q);
            m_axis_fop_tvalid      <= 1'b1;
            m_axis_fop_tdata       <= ram_rd_data_q;
            m_axis_fop_tlast       <= is_last_byte;
            m_axis_fop_ns_out      <= retx_seq_q;
            m_axis_fop_len_out     <= retx_frame_len_q;
            m_axis_fop_is_bc_out   <= 1'b0;
            m_axis_fop_is_retx_out <= 1'b1;
            if (is_last_byte) begin
              retx_seq_q <= retx_seq_q + 8'd1;
              sq_state_q <= SQ_IDLE;
            end else begin
              retx_byte_idx_q <= retx_byte_idx_q + BYTE_W'(1);
            end
          end
        end

        SQ_BC_SEND: begin
          if (fop_out_ready) begin
            m_axis_fop_tvalid      <= 1'b1;
            m_axis_fop_ns_out      <= 8'd0;
            m_axis_fop_is_bc_out   <= 1'b1;
            m_axis_fop_is_retx_out <= 1'b0;
            if (!bc_is_set_vr_q) begin
              // CCSDS 232.1-B-2 Type-BC Unlock: 1 byte (8'h00)
              m_axis_fop_tdata   <= 8'h00;
              m_axis_fop_len_out <= 10'd1;
              m_axis_fop_tlast   <= 1'b1;
              bc_pending_q       <= 1'b0;
              sq_state_q         <= SQ_IDLE;
            end else begin
              // CCSDS 232.1-B-2 Type-BC Set V(R): 3 bytes (8'h82, 8'h00, V*(R))
              m_axis_fop_len_out <= 10'd3;
              case (bc_byte_idx_q)
                2'd0: begin
                  m_axis_fop_tdata <= 8'h82;
                  m_axis_fop_tlast <= 1'b0;
                  bc_byte_idx_q    <= 2'd1;
                end
                2'd1: begin
                  m_axis_fop_tdata <= 8'h00;
                  m_axis_fop_tlast <= 1'b0;
                  bc_byte_idx_q    <= 2'd2;
                end
                default: begin
                  m_axis_fop_tdata <= bc_set_vr_val_q;
                  m_axis_fop_tlast <= 1'b1;
                  bc_pending_q     <= 1'b0;
                  sq_state_q       <= SQ_IDLE;
                end
              endcase
            end
          end
        end

        default: sq_state_q <= SQ_IDLE;
      endcase

      // -----------------------------------------------------------------------
      // Legacy Pulse-Only Type-AD Request & T1 Retransmission Timer
      // -----------------------------------------------------------------------
      if (tx_type_ad_req_pulse && tx_window_open_out && (sq_state_q == SQ_IDLE) && !s_axis_ad_tvalid) begin
        vs_q           <= vs_q + 8'd1;
        vs_high_q      <= vs_q + 8'd1;
        timer_active_q <= 1'b1;
        t1_cnt_q       <= 16'd0;
      end else if (timer_active_q && !lockout_halted_q && !wait_flag_q && !suspended_q &&
                   (sq_state_q == SQ_IDLE) && !retx_pending_q) begin
        if (t1_cnt_q >= t1_timeout_cycles_cfg) begin
          t1_cnt_q <= 16'd0;
          if (consec_retx_q >= 16'(TRANSMISSION_LIMIT)) begin
            fop_state_q    <= FOP_S6_SUSPENDED;
            suspended_q    <= 1'b1;
            timer_active_q <= 1'b0;
          end else begin
            fop_state_q               <= FOP_S2_RETX_NO_WAIT;
            fop1_retransmit_pulse_out <= 1'b1;
            fop1_replay_from_seq_out  <= nnr_q;
            retx_cnt_q                <= retx_cnt_q + 16'd1;
            consec_retx_q             <= consec_retx_q + 16'd1;
            if (slot_valid_q != '0) begin
              retx_pending_q <= 1'b1;
              retx_seq_q     <= nnr_q;
              retx_end_q     <= vs_high_q;
            end else begin
              vs_q <= nnr_q;
            end
          end
        end else begin
          t1_cnt_q <= t1_cnt_q + 16'd1;
        end
      end

      // -----------------------------------------------------------------------
      // Incoming Downlink CLCW Validation & State Machine Update
      // -----------------------------------------------------------------------
      if (rx_clcw_valid_pulse) begin
        logic       clcw_hdr_valid;
        logic       clcw_win_valid;
        logic [7:0] ref_vs_upper;

        ref_vs_upper   = sq_mode_active ? vs_high_q : vs_q;
        clcw_hdr_valid = (rx_clcw_in.ctrl_word_type == 1'b0) &&
                         (rx_clcw_in.clcw_version   == 2'b00) &&
                         (rx_clcw_in.cop_in_effect  == 2'b01) &&
                         (rx_clcw_in.vcid           == target_vcid_cfg);
        clcw_win_valid = ((rx_clcw_in.report_value - nnr_q) <= (ref_vs_upper - nnr_q));

        if (clcw_hdr_valid && clcw_win_valid) begin
          fop1_unlock_req_out <= rx_clcw_in.lockout;
          lockout_halted_q    <= rx_clcw_in.lockout;
          wait_flag_q         <= rx_clcw_in.wait_flag;

          if (rx_clcw_in.lockout && auto_bc_unlock_en_cfg && !bc_pending_q) begin
            bc_pending_q   <= 1'b1;
            bc_is_set_vr_q <= 1'b0;
          end

          if (rx_clcw_in.report_value != nnr_q) begin
            logic [7:0] newly_acked;
            newly_acked   = rx_clcw_in.report_value - nnr_q;
            nnr_q         <= rx_clcw_in.report_value;
            ack_cnt_q     <= ack_cnt_q + {8'd0, newly_acked};
            consec_retx_q <= 16'd0;
            t1_cnt_q      <= 16'd0;
            // Purge all newly acknowledged frames from Sent_Queue (modular wrap-safe)
            for (int s = 0; s < QUEUE_DEPTH; s++) begin
              if (slot_valid_q[s] && ((slot_seq_q[s] - nnr_q) < newly_acked)) begin
                slot_valid_q[s] <= 1'b0;
              end
            end
            if (rx_clcw_in.report_value == ref_vs_upper) begin
              timer_active_q <= 1'b0;
              retx_pending_q <= 1'b0;
              if (!rx_clcw_in.lockout && !rx_clcw_in.wait_flag && !suspended_q) begin
                fop_state_q <= FOP_S1_ACTIVE;
              end
            end
          end

          if (rx_clcw_in.lockout || rx_clcw_in.wait_flag) begin
            fop_state_q    <= FOP_S3_RETX_WITH_WAIT;
            timer_active_q <= 1'b0;
          end else if (!suspended_q) begin
            if (rx_clcw_in.retransmit && (rx_clcw_in.report_value != ref_vs_upper)) begin
              if (consec_retx_q >= 16'(TRANSMISSION_LIMIT)) begin
                fop_state_q    <= FOP_S6_SUSPENDED;
                suspended_q    <= 1'b1;
                timer_active_q <= 1'b0;
              end else begin
                fop_state_q               <= FOP_S2_RETX_NO_WAIT;
                fop1_retransmit_pulse_out <= 1'b1;
                fop1_replay_from_seq_out  <= rx_clcw_in.report_value;
                retx_cnt_q                <= retx_cnt_q + 16'd1;
                consec_retx_q             <= consec_retx_q + 16'd1;
                t1_cnt_q                  <= 16'd0;
                if (slot_valid_q != '0) begin
                  retx_pending_q <= 1'b1;
                  retx_seq_q     <= rx_clcw_in.report_value;
                  retx_end_q     <= vs_high_q;
                end else begin
                  vs_q <= rx_clcw_in.report_value;
                end
              end
            end else if (rx_clcw_in.report_value != ref_vs_upper) begin
              timer_active_q <= 1'b1;
              if (!timer_active_q) begin
                t1_cnt_q <= 16'd0;
              end
              fop_state_q <= FOP_S1_ACTIVE;
            end else if (!timer_active_q) begin
              fop_state_q <= FOP_S1_ACTIVE;
            end
          end
        end
      end
    end
  end

endmodule
