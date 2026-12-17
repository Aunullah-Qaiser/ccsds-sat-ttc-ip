// =============================================================================
// File Name   : ccsds_prox1_session_copp.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Synthesizable, Device-Agnostic)
// Description : Full CCSDS 211.0-B-6 Proximity-1 Session Establishment,
//               Hailing, Half/Full-Duplex Turnaround, SPDU Directive Engine,
//               and COP-P Reliable Delivery (Sender + Receiver) Engine:
//                 1. Dual-Role Session FSM (Caller & Responder):
//                      - S_INACTIVE -> S_HAIL_TX -> S_HAIL_WAIT (Caller)
//                      - S_INACTIVE -> S_HAIL_ACK (Responder)
//                      - S_DATA_ACTIVE (Full-Duplex or Half-Duplex TX Token)
//                      - S_HDX_RX (Half-Duplex RX waiting for remote Token)
//                      - S_TERMINATING (Coordinated RNMD X=5 handshake)
//                 2. Official CCSDS 211.0-B-6 Annex B Type-1 & Type-2 SPDUs:
//                      - Type-1 (SPDU_Type=3'b000): 16-bit directives
//                          3'b000 = SET TRANSMITTER PARAMETERS
//                          3'b001 = SET CONTROL PARAMETERS (Duplex, Token, RNMD)
//                          3'b010 = SET RECEIVER PARAMETERS
//                          3'b011 = SET V(R) (New V(R) + PCID)
//                          3'b100 = REPORT REQUEST (PLCW Request)
//                          3'b110 = SET PL EXTENSIONS
//                      - Type-2 (SPDU_Type=3'b001): 32-bit ccsds_plcw_t report
//                 3. COP-P Reliable Sender with Inferred-BRAM Sent_Queue:
//                      - 8-slot x 256-byte BRAM Sent_Queue (2 KB, no async
//                        reset on memory contents for clean BRAM inference).
//                      - Sequence-Controlled (QoS=0) enqueue, V(S) tagging,
//                        PLCW NN(R) ACK purging, automatic Go-Back-N BRAM
//                        replay on PLCW Retransmit=1 or T_retrans timeout,
//                        and automatic SET V(R) recovery on PLCW Lockout=1.
//                      - Expedited (QoS=1) user frames bypass Sent_Queue and
//                        V(S) immediately without blocking.
//                 4. Integrated COP-P Receiver + Automatic PLCW Generation:
//                      - Sliding-window V(R) acceptance/rejection, lockout,
//                        4-bit Expedited_Counter, and automatic Type-2 SPDU
//                        PLCW emission back to peer.
// =============================================================================
`timescale 1ns / 1ps

module ccsds_prox1_session_copp
  import ccsds_pkg::*;
#(
  parameter int unsigned Q_DEPTH_LOG2   = 3,    // 8 Sent_Queue slots
  parameter int unsigned MAX_PAYLOAD_B  = 256   // 256B max user payload/frame
) (
  input  logic        clk,
  input  logic        rst_n,

  // ---------------------------------------------------------------------------
  // Role & Session Configuration (CCSDS 211.0-B-6 MIB Parameters)
  // ---------------------------------------------------------------------------
  input  logic        cfg_is_caller,         // 1 = Caller (Initiator), 0 = Responder
  input  logic [9:0]  cfg_local_scid,        // 10-bit Local Spacecraft ID
  input  logic [9:0]  cfg_remote_scid,       // 10-bit Remote Spacecraft ID
  input  logic        cfg_pcid,              // Physical Channel ID (0 or 1)
  input  logic [2:0]  cfg_port_id,           // Port ID (0..7)
  input  logic [2:0]  cfg_duplex_mode,       // 3'b001=Full Duplex, 3'b010=Half Duplex
  input  logic [12:0] cfg_tx_param_bits,     // Upper 13 bits of SET TRANSMITTER PARAMETERS
  input  logic [12:0] cfg_rx_param_bits,     // Upper 13 bits of SET RECEIVER PARAMETERS
  input  logic [12:0] cfg_pl_ext_bits,       // Upper 13 bits of SET PL EXTENSIONS
  input  logic        cfg_send_pl_ext,       // 1 = Include SET PL EXTENSIONS during Hail
  input  logic [7:0]  cfg_window_half_w,     // COP-P RX sliding window half-width W
  input  logic [15:0] cfg_t_hail_cycles,     // Hail response timeout (cycles)
  input  logic [3:0]  cfg_hail_retry_max,    // Max Hail retries before abort
  input  logic [15:0] cfg_t_retrans_cycles,  // COP-P Go-Back-N retransmission timeout
  input  logic [3:0]  cfg_retrans_limit,     // Max Go-Back-N retries before fault

  // Physical Layer Status Inputs
  input  logic        phy_no_rf_avail,
  input  logic        phy_no_bit_lock,
  input  logic        rx_wait_flag_in,       // Local RX backpressure -> PLCW Wait=1

  // Session Control Pulses (from Flight Software / Vehicle Controller)
  input  logic        start_session_pulse,   // Caller: initiate Hailing
  input  logic        pass_token_pulse,      // Half-Duplex: relinquish TX token
  input  logic        local_nmd_pulse,       // Assert Local No More Data (terminate)
  input  logic        req_plcw_pulse,        // Manual REPORT REQUEST SPDU trigger
  input  logic        force_reset_pulse,     // Force session back to S_INACTIVE

  // ---------------------------------------------------------------------------
  // Local User Data TX Interface (AXI4-Stream, QoS=0 Seq-Ctrl or QoS=1 Expedited)
  // ---------------------------------------------------------------------------
  input  logic [7:0]  s_user_tx_tdata,
  input  logic        s_user_tx_tvalid,
  output logic        s_user_tx_tready,
  input  logic        s_user_tx_tlast,
  input  logic        s_user_tx_qos_exp,     // 0 = Sequence-Controlled, 1 = Expedited

  // ---------------------------------------------------------------------------
  // Local User Data RX Interface (Accepted U-Frame Payloads to Upper Layer)
  // ---------------------------------------------------------------------------
  output logic [7:0]  m_user_rx_tdata,
  output logic        m_user_rx_tvalid,
  output logic        m_user_rx_tlast,
  output logic        m_user_rx_qos_exp,
  output logic [7:0]  m_user_rx_seq_num,

  // ---------------------------------------------------------------------------
  // Link Wire TX Interface (5B Prox-1 Primary Header + Payload/SPDU)
  // ---------------------------------------------------------------------------
  output logic [7:0]  m_link_tx_tdata,
  output logic        m_link_tx_tvalid,
  input  logic        m_link_tx_tready,
  output logic        m_link_tx_tlast,

  // ---------------------------------------------------------------------------
  // Link Wire RX Interface (5B Prox-1 Primary Header + Payload/SPDU + CRC OK)
  // ---------------------------------------------------------------------------
  input  logic [7:0]  s_link_rx_tdata,
  input  logic        s_link_rx_tvalid,
  output logic        s_link_rx_tready,
  input  logic        s_link_rx_tlast,
  input  logic        s_link_rx_crc_ok,

  // ---------------------------------------------------------------------------
  // Status, Telemetry & Negotiated MIB Outputs
  // ---------------------------------------------------------------------------
  output logic [2:0]  session_state,
  output logic        session_active,
  output logic        tx_token_held,
  output logic        session_closed_pulse,
  output logic        session_fault,
  output logic [2:0]  neg_duplex_mode,
  output logic [12:0] neg_tx_param_bits,
  output logic [12:0] neg_rx_param_bits,
  output logic [12:0] neg_pl_ext_bits,
  output logic [7:0]  tx_vs_out,
  output logic [7:0]  tx_nnr_out,
  output logic [7:0]  rx_vr_out,
  output logic [3:0]  rx_exp_cnt_out,
  output logic        rx_lockout_out,
  output logic [3:0]  sent_q_count_out,
  output logic [15:0] retrans_count_out,
  output ccsds_plcw_t last_rx_plcw_out,
  output logic        last_rx_plcw_valid
);

  // ---------------------------------------------------------------------------
  // Local Parameters & Constants (CCSDS 211.0-B-6)
  // ---------------------------------------------------------------------------
  localparam int unsigned Q_DEPTH       = (1 << Q_DEPTH_LOG2);
  localparam int unsigned SLOT_ADDR_W   = $clog2(MAX_PAYLOAD_B);
  localparam int unsigned MEM_DEPTH     = Q_DEPTH * MAX_PAYLOAD_B;
  localparam int unsigned MEM_ADDR_W    = Q_DEPTH_LOG2 + SLOT_ADDR_W;

  // Session FSM States
  localparam logic [2:0] S_INACTIVE       = 3'd0;
  localparam logic [2:0] S_HAIL_TX        = 3'd1;
  localparam logic [2:0] S_HAIL_WAIT      = 3'd2;
  localparam logic [2:0] S_HAIL_ACK       = 3'd3;
  localparam logic [2:0] S_DATA_ACTIVE    = 3'd4;
  localparam logic [2:0] S_HDX_RX         = 3'd5;
  localparam logic [2:0] S_TERMINATING    = 3'd6;

  // Duplex Modes (CCSDS 211.0-B-6 Section B1.3 Bits 6..8)
  localparam logic [2:0] DUPLEX_NO_CHANGE = 3'b000;
  localparam logic [2:0] DUPLEX_FULL      = 3'b001;
  localparam logic [2:0] DUPLEX_HALF      = 3'b010;

  // SPDU Type Identifiers (Byte 5 bits [7:5])
  localparam logic [2:0] SPDU_TYPE_1_DIR  = 3'b000;
  localparam logic [2:0] SPDU_TYPE_2_PLCW = 3'b001;

  // Annex B 16-bit Type-1 SPDU Directive Types (bits [2:0])
  localparam logic [2:0] DIR_SET_TX_PARAM = 3'b000;
  localparam logic [2:0] DIR_SET_CTRL     = 3'b001;
  localparam logic [2:0] DIR_SET_RX_PARAM = 3'b010;
  localparam logic [2:0] DIR_SET_VR       = 3'b011;
  localparam logic [2:0] DIR_REPORT_REQ   = 3'b100;
  localparam logic [2:0] DIR_SET_PL_EXT   = 3'b110;

  // ---------------------------------------------------------------------------
  // Session Control & Negotiated MIB Registers
  // ---------------------------------------------------------------------------
  logic [2:0]  state_q;
  logic        tx_token_q;
  logic        local_nmd_q;
  logic        remote_nmd_q;
  logic        session_fault_q;
  logic        session_closed_q;
  logic        hail_ack_seen_q;

  logic [2:0]  neg_duplex_q;
  logic [12:0] neg_tx_param_q;
  logic [12:0] neg_rx_param_q;
  logic [12:0] neg_pl_ext_q;

  logic [2:0]  hail_step_q;       // 0=SET_TX, 1=SET_RX, 2=SET_CTRL, 3=SET_PL_EXT, 4=REPORT_REQ
  logic [15:0] hail_timer_q;
  logic [3:0]  hail_retry_q;

  // ---------------------------------------------------------------------------
  // COP-P Sender State & BRAM Sent_Queue (Device-Agnostic Inferred BRAM)
  // ---------------------------------------------------------------------------
  logic [7:0]  vs_q;              // Next Sequence Number to assign
  logic [7:0]  nnr_q;             // Oldest unacknowledged Sequence Number
  logic [Q_DEPTH_LOG2-1:0] q_head_q;
  logic [Q_DEPTH_LOG2-1:0] q_tail_q;
  logic [Q_DEPTH_LOG2:0]   q_cnt_q;
  logic [Q_DEPTH_LOG2-1:0] replay_slot_q;
  logic [Q_DEPTH_LOG2:0]   replay_rem_q;
  logic        replay_active_q;
  logic        need_set_vr_q;
  logic        need_plcw_tx_q;
  logic        need_ctrl_tx_q;
  logic        ctrl_tx_token_q;
  logic        ctrl_tx_rnmd_q;
  logic        need_report_req_q;

  logic [15:0] retrans_timer_q;
  logic [3:0]  retrans_attempt_q;
  logic [15:0] retrans_total_q;

  // Slot Metadata (small distributed register array, 8 entries)
  logic [8:0]  slot_len_q [0:Q_DEPTH-1]; // Payload length in bytes (1..256)
  logic [7:0]  slot_seq_q [0:Q_DEPTH-1]; // Frame Sequence Number N(S)

  // Inferred BRAM for Sent_Queue payload bytes (NO async reset on contents)
  logic [7:0]  sent_mem [0:MEM_DEPTH-1];
  logic        mem_we;
  logic [MEM_ADDR_W-1:0] mem_waddr;
  logic [7:0]  mem_wdata;
  logic [MEM_ADDR_W-1:0] mem_raddr;
  logic [7:0]  mem_rdata_q;

  always_ff @(posedge clk) begin
    if (mem_we) begin
      sent_mem[mem_waddr] <= mem_wdata;
    end
    mem_rdata_q <= sent_mem[mem_raddr];
  end

  // Local Staging Buffer for incoming Expedited (QoS=1) User TX Frame (256B BRAM)
  logic [7:0]  stage_mem [0:MAX_PAYLOAD_B-1];
  logic        stage_we;
  logic [SLOT_ADDR_W-1:0] stage_waddr;
  logic [7:0]  stage_wdata;
  logic [SLOT_ADDR_W-1:0] stage_raddr;
  logic [7:0]  stage_rdata_q;

  always_ff @(posedge clk) begin
    if (stage_we) begin
      stage_mem[stage_waddr] <= stage_wdata;
    end
    stage_rdata_q <= stage_mem[stage_raddr];
  end

  logic        stage_full_q;
  logic        stage_qos_exp_q;
  logic [8:0]  stage_len_q;
  logic [8:0]  stage_wr_cnt_q;

  // ---------------------------------------------------------------------------
  // Link TX Framer Sub-FSM
  // ---------------------------------------------------------------------------
  typedef enum logic [2:0] {
    TX_IDLE       = 3'd0,
    TX_HDR        = 3'd1,
    TX_SPDU_BODY  = 3'd2,
    TX_PAY_PREF   = 3'd3,
    TX_PAY_DATA   = 3'd4
  } tx_fsm_e;

  tx_fsm_e     tx_fsm_q;
  logic [39:0] tx_hdr_q;
  logic [2:0]  tx_hdr_idx_q;
  logic        tx_is_spdu_q;
  logic        tx_spdu_is_plcw_q;
  logic [15:0] tx_spdu_dir_q;
  logic [31:0] tx_spdu_plcw_q;
  logic [2:0]  tx_spdu_idx_q;
  logic        tx_from_mem_q;
  logic [Q_DEPTH_LOG2-1:0] tx_slot_q;
  logic [8:0]  tx_pay_len_q;
  logic [8:0]  tx_pay_idx_q;
  logic        tx_end_trigger_hdx_q;
  logic        tx_end_trigger_close_q;

  // ---------------------------------------------------------------------------
  // Link RX Deframer & COP-P Receiver State
  // ---------------------------------------------------------------------------
  logic [39:0] rx_hdr_shift_q;
  logic [8:0]  rx_byte_cnt_q;
  logic [7:0]  rx_spdu_hdr_q;
  logic [31:0] rx_spdu_data_q;
  logic [7:0]  rx_pay_buf [0:MAX_PAYLOAD_B-1];
  logic        rx_pay_we;
  logic [SLOT_ADDR_W-1:0] rx_pay_waddr;
  logic [7:0]  rx_pay_wdata;
  logic [SLOT_ADDR_W-1:0] rx_pay_raddr;
  logic [7:0]  rx_pay_rdata_q;

  always_ff @(posedge clk) begin
    if (rx_pay_we) begin
      rx_pay_buf[rx_pay_waddr] <= rx_pay_wdata;
    end
    rx_pay_rdata_q <= rx_pay_buf[rx_pay_raddr];
  end

  logic        rx_out_active_q;
  logic [8:0]  rx_out_len_q;
  logic [8:0]  rx_out_idx_q;
  logic        rx_out_qos_q;
  logic [7:0]  rx_out_seq_q;

  // Integrated COP-P Receiver (ccsds_prox1_plcw_ctrl)
  ccsds_prox1_prim_hdr_t rx_plcw_hdr_q;
  logic [7:0]  rx_plcw_cmd0_q;
  logic [7:0]  rx_plcw_cmd1_q;
  logic        rx_plcw_done_q;
  logic        rx_plcw_crc_q;
  logic        rx_copp_acc;
  logic        rx_copp_rej;
  ccsds_plcw_t rx_gen_plcw;
  logic        rx_gen_plcw_valid;

  ccsds_prox1_plcw_ctrl u_rx_copp (
    .clk               (clk),
    .rst_n             (rst_n),
    .no_rf_avail       (phy_no_rf_avail),
    .no_bit_lock       (phy_no_bit_lock),
    .wait_flag_in      (rx_wait_flag_in),
    .window_half_w     (cfg_window_half_w),
    .prox1_hdr_in      (rx_plcw_hdr_q),
    .spdu_cmd_byte0    (rx_plcw_cmd0_q),
    .spdu_cmd_byte1    (rx_plcw_cmd1_q),
    .frame_done_pulse  (rx_plcw_done_q),
    .frame_crc_ok      (rx_plcw_crc_q),
    .copp_accept_pulse (rx_copp_acc),
    .copp_reject_pulse (rx_copp_rej),
    .plcw_out          (rx_gen_plcw),
    .plcw_valid_pulse  (rx_gen_plcw_valid)
  );

  // Pending RX U-frame delivery wait (2-cycle pipeline: rx_plcw_done_q + u_rx_copp reg)
  logic        rx_pend_uframe_q;
  logic        rx_pend_uframe_d2_q;
  logic [8:0]  rx_pend_len_q;
  logic        rx_pend_qos_q;
  logic [7:0]  rx_pend_seq_q;

  ccsds_plcw_t latest_local_plcw_q;
  ccsds_plcw_t last_rx_plcw_q;
  logic        last_rx_plcw_valid_q;

  // Helper function: build 40-bit CCSDS 211.0-B-6 Proximity-1 Primary Header
  function automatic logic [39:0] build_prox1_hdr(
    input logic        qos_exp,
    input logic        pdu_spdu,
    input logic [1:0]  dfc_id,
    input logic [9:0]  scid,
    input logic        pcid,
    input logic [2:0]  port_id,
    input logic [10:0] total_octets,
    input logic [7:0]  seq_num
  );
    ccsds_prox1_prim_hdr_t h;
    h.tfvn          = 2'b10;
    h.qos_ind       = qos_exp;
    h.pdu_type_id   = pdu_spdu;
    h.dfc_id        = dfc_id;
    h.scid          = scid;
    h.pcid          = pcid;
    h.port_id       = port_id;
    h.src_dst_id    = 1'b1; // Destination SCID
    h.frame_len     = total_octets - 11'd1;
    h.frame_seq_num = seq_num;
    return h;
  endfunction

  // ---------------------------------------------------------------------------
  // Combinational Assignments (User TX Ready, Link RX Ready, Memory Wiring)
  // ---------------------------------------------------------------------------
  logic stage_tx_busy;
  assign stage_tx_busy = (tx_fsm_q != TX_IDLE) && (!tx_is_spdu_q) && (!tx_from_mem_q);

  logic can_accept_user_tx;
  assign can_accept_user_tx = (!stage_full_q) && (!stage_tx_busy) &&
                              (state_q == S_DATA_ACTIVE) && tx_token_q &&
                              (!local_nmd_q) && (!session_fault_q) &&
                              (s_user_tx_qos_exp || (q_cnt_q < Q_DEPTH[Q_DEPTH_LOG2:0]));
  assign s_user_tx_tready   = can_accept_user_tx;

  // Accept incoming link RX bytes whenever not busy draining an accepted U-frame
  assign s_link_rx_tready   = !rx_out_active_q && !rx_pend_uframe_q && !rx_pend_uframe_d2_q;

  // Stage memory write (for Expedited QoS=1 User TX frames)
  assign stage_we    = s_user_tx_tvalid && s_user_tx_tready && s_user_tx_qos_exp;
  assign stage_waddr = stage_wr_cnt_q[SLOT_ADDR_W-1:0];
  assign stage_wdata = s_user_tx_tdata;

  // Sent_Queue BRAM write (directly into q_tail_q for QoS=0 User TX frames)
  assign mem_we    = s_user_tx_tvalid && s_user_tx_tready && (!s_user_tx_qos_exp);
  assign mem_waddr = {q_tail_q, stage_wr_cnt_q[SLOT_ADDR_W-1:0]};
  assign mem_wdata = s_user_tx_tdata;

  // Read addresses for TX payload streaming (prefetch 1 cycle ahead)
  logic [SLOT_ADDR_W-1:0] tx_next_pay_idx;
  always_comb begin
    if (tx_fsm_q == TX_PAY_PREF) begin
      tx_next_pay_idx = '0;
    end else if (tx_fsm_q == TX_PAY_DATA && m_link_tx_tvalid && m_link_tx_tready) begin
      tx_next_pay_idx = tx_pay_idx_q[SLOT_ADDR_W-1:0] + {{(SLOT_ADDR_W-1){1'b0}}, 1'b1};
    end else begin
      tx_next_pay_idx = tx_pay_idx_q[SLOT_ADDR_W-1:0];
    end
  end

  assign mem_raddr   = {tx_slot_q, tx_next_pay_idx};
  assign stage_raddr = tx_next_pay_idx;

  // Link RX payload buffer write/read
  assign rx_pay_we    = s_link_rx_tvalid && s_link_rx_tready && (rx_byte_cnt_q >= 9'd5) &&
                        (rx_byte_cnt_q < (9'd5 + MAX_PAYLOAD_B[8:0])) &&
                        (rx_hdr_shift_q[36] == 1'b0); // U-Frame payload only
  assign rx_pay_waddr = rx_byte_cnt_q[SLOT_ADDR_W-1:0] - 8'd5;
  assign rx_pay_wdata = s_link_rx_tdata;

  logic [SLOT_ADDR_W-1:0] rx_next_out_idx;
  always_comb begin
    if (rx_out_active_q) begin
      rx_next_out_idx = rx_out_idx_q[SLOT_ADDR_W-1:0] + {{(SLOT_ADDR_W-1){1'b0}}, 1'b1};
    end else begin
      rx_next_out_idx = '0;
    end
  end
  assign rx_pay_raddr = rx_next_out_idx;

  // Link TX AXI-Stream output mux
  always_comb begin
    m_link_tx_tvalid = 1'b0;
    m_link_tx_tdata  = 8'h00;
    m_link_tx_tlast  = 1'b0;

    case (tx_fsm_q)
      TX_HDR: begin
        m_link_tx_tvalid = 1'b1;
        case (tx_hdr_idx_q)
          3'd0: m_link_tx_tdata = tx_hdr_q[39:32];
          3'd1: m_link_tx_tdata = tx_hdr_q[31:24];
          3'd2: m_link_tx_tdata = tx_hdr_q[23:16];
          3'd3: m_link_tx_tdata = tx_hdr_q[15:8];
          default: m_link_tx_tdata = tx_hdr_q[7:0];
        endcase
      end
      TX_SPDU_BODY: begin
        m_link_tx_tvalid = 1'b1;
        if (tx_spdu_is_plcw_q) begin
          case (tx_spdu_idx_q)
            3'd0: m_link_tx_tdata = {SPDU_TYPE_2_PLCW, 5'b00000};
            3'd1: m_link_tx_tdata = tx_spdu_plcw_q[31:24];
            3'd2: m_link_tx_tdata = tx_spdu_plcw_q[23:16];
            3'd3: m_link_tx_tdata = tx_spdu_plcw_q[15:8];
            default: begin
              m_link_tx_tdata = tx_spdu_plcw_q[7:0];
              m_link_tx_tlast = 1'b1;
            end
          endcase
        end else begin
          case (tx_spdu_idx_q)
            3'd0: m_link_tx_tdata = {SPDU_TYPE_1_DIR, 5'b00000};
            3'd1: m_link_tx_tdata = tx_spdu_dir_q[15:8];
            default: begin
              m_link_tx_tdata = tx_spdu_dir_q[7:0];
              m_link_tx_tlast = 1'b1;
            end
          endcase
        end
      end
      TX_PAY_DATA: begin
        m_link_tx_tvalid = 1'b1;
        m_link_tx_tdata  = tx_from_mem_q ? mem_rdata_q : stage_rdata_q;
        m_link_tx_tlast  = (tx_pay_idx_q + 9'd1 == tx_pay_len_q);
      end
      default: begin
        m_link_tx_tvalid = 1'b0;
      end
    endcase
  end

  // Local User RX output
  assign m_user_rx_tvalid  = rx_out_active_q;
  assign m_user_rx_tdata   = rx_pay_rdata_q;
  assign m_user_rx_tlast   = rx_out_active_q && (rx_out_idx_q + 9'd1 == rx_out_len_q);
  assign m_user_rx_qos_exp = rx_out_qos_q;
  assign m_user_rx_seq_num = rx_out_seq_q;

  // Status outputs
  assign session_state        = state_q;
  assign session_active       = (state_q == S_DATA_ACTIVE) || (state_q == S_HDX_RX);
  assign tx_token_held        = tx_token_q;
  assign session_closed_pulse = session_closed_q;
  assign session_fault        = session_fault_q;
  assign neg_duplex_mode      = neg_duplex_q;
  assign neg_tx_param_bits    = neg_tx_param_q;
  assign neg_rx_param_bits    = neg_rx_param_q;
  assign neg_pl_ext_bits      = neg_pl_ext_q;
  assign tx_vs_out            = vs_q;
  assign tx_nnr_out           = nnr_q;
  assign rx_vr_out            = latest_local_plcw_q.report_value;
  assign rx_exp_cnt_out       = latest_local_plcw_q.expedited_cnt;
  assign rx_lockout_out       = latest_local_plcw_q.lockout;
  assign sent_q_count_out     = {{(4-(Q_DEPTH_LOG2+1)){1'b0}}, q_cnt_q};
  assign retrans_count_out    = retrans_total_q;
  assign last_rx_plcw_out     = last_rx_plcw_q;
  assign last_rx_plcw_valid   = last_rx_plcw_valid_q;

  // ---------------------------------------------------------------------------
  // Main Sequential Logic: Session FSM, COP-P Sender, Link TX & Link RX
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state_q                <= S_INACTIVE;
      tx_token_q             <= 1'b0;
      local_nmd_q            <= 1'b0;
      remote_nmd_q           <= 1'b0;
      session_fault_q        <= 1'b0;
      session_closed_q       <= 1'b0;
      hail_ack_seen_q        <= 1'b0;

      neg_duplex_q           <= DUPLEX_FULL;
      neg_tx_param_q         <= 13'd0;
      neg_rx_param_q         <= 13'd0;
      neg_pl_ext_q           <= 13'd0;

      hail_step_q            <= 3'd0;
      hail_timer_q           <= 16'd0;
      hail_retry_q           <= 4'd0;

      vs_q                   <= 8'd0;
      nnr_q                  <= 8'd0;
      q_head_q               <= '0;
      q_tail_q               <= '0;
      q_cnt_q                <= '0;
      replay_slot_q          <= '0;
      replay_rem_q           <= '0;
      replay_active_q        <= 1'b0;
      need_set_vr_q          <= 1'b0;
      need_plcw_tx_q         <= 1'b0;
      need_ctrl_tx_q         <= 1'b0;
      ctrl_tx_token_q        <= 1'b0;
      ctrl_tx_rnmd_q         <= 1'b0;
      need_report_req_q      <= 1'b0;

      retrans_timer_q        <= 16'd0;
      retrans_attempt_q      <= 4'd0;
      retrans_total_q        <= 16'd0;

      stage_full_q           <= 1'b0;
      stage_qos_exp_q        <= 1'b0;
      stage_len_q            <= 9'd0;
      stage_wr_cnt_q         <= 9'd0;

      tx_fsm_q               <= TX_IDLE;
      tx_hdr_q               <= 40'd0;
      tx_hdr_idx_q           <= 3'd0;
      tx_is_spdu_q           <= 1'b0;
      tx_spdu_is_plcw_q      <= 1'b0;
      tx_spdu_dir_q          <= 16'd0;
      tx_spdu_plcw_q         <= 32'd0;
      tx_spdu_idx_q          <= 3'd0;
      tx_from_mem_q          <= 1'b0;
      tx_slot_q              <= '0;
      tx_pay_len_q           <= 9'd0;
      tx_pay_idx_q           <= 9'd0;
      tx_end_trigger_hdx_q   <= 1'b0;
      tx_end_trigger_close_q <= 1'b0;

      rx_hdr_shift_q         <= 40'd0;
      rx_byte_cnt_q          <= 9'd0;
      rx_spdu_hdr_q          <= 8'd0;
      rx_spdu_data_q         <= 32'd0;
      rx_out_active_q        <= 1'b0;
      rx_out_len_q           <= 9'd0;
      rx_out_idx_q           <= 9'd0;
      rx_out_qos_q           <= 1'b0;
      rx_out_seq_q           <= 8'd0;

      rx_plcw_hdr_q          <= '0;
      rx_plcw_cmd0_q         <= 8'd0;
      rx_plcw_cmd1_q         <= 8'd0;
      rx_plcw_done_q         <= 1'b0;
      rx_plcw_crc_q          <= 1'b0;
      rx_pend_uframe_q       <= 1'b0;
      rx_pend_uframe_d2_q    <= 1'b0;
      rx_pend_len_q          <= 9'd0;
      rx_pend_qos_q          <= 1'b0;
      rx_pend_seq_q          <= 8'd0;

      latest_local_plcw_q    <= '0;
      last_rx_plcw_q         <= '0;
      last_rx_plcw_valid_q   <= 1'b0;
    end else begin
      // Single-cycle pulse defaults
      session_closed_q     <= 1'b0;
      rx_plcw_done_q       <= 1'b0;
      last_rx_plcw_valid_q <= 1'b0;

      // Capture updated local PLCW from u_rx_copp
      if (rx_gen_plcw_valid) begin
        latest_local_plcw_q <= rx_gen_plcw;
        // Automatically schedule Type-2 SPDU PLCW report back to peer when in session
        if (state_q == S_DATA_ACTIVE || state_q == S_HAIL_ACK) begin
          need_plcw_tx_q <= 1'b1;
        end
      end

      // Pending RX U-frame delivery decision (2 cycles after s_link_rx_tlast:
      // cycle 1 = rx_plcw_done_q feeds u_rx_copp; cycle 2 = rx_copp_acc is valid)
      rx_pend_uframe_d2_q <= rx_pend_uframe_q;
      if (rx_pend_uframe_q) begin
        rx_pend_uframe_q <= 1'b0;
      end
      if (rx_pend_uframe_d2_q) begin
        if (rx_copp_acc && (rx_pend_len_q > 9'd0)) begin
          rx_out_active_q <= 1'b1;
          rx_out_len_q    <= rx_pend_len_q;
          rx_out_idx_q    <= 9'd0;
          rx_out_qos_q    <= rx_pend_qos_q;
          rx_out_seq_q    <= rx_pend_seq_q;
        end
      end

      // Drain accepted RX U-frame payload to local user port
      if (rx_out_active_q) begin
        if (rx_out_idx_q + 9'd1 == rx_out_len_q) begin
          rx_out_active_q <= 1'b0;
        end else begin
          rx_out_idx_q <= rx_out_idx_q + 9'd1;
        end
      end

      // -----------------------------------------------------------------------
      // Force Reset Override
      // -----------------------------------------------------------------------
      if (force_reset_pulse) begin
        state_q           <= S_INACTIVE;
        tx_token_q        <= 1'b0;
        local_nmd_q       <= 1'b0;
        remote_nmd_q      <= 1'b0;
        session_fault_q   <= 1'b0;
        hail_ack_seen_q   <= 1'b0;
        q_head_q          <= '0;
        q_tail_q          <= '0;
        q_cnt_q           <= '0;
        replay_active_q   <= 1'b0;
        stage_full_q      <= 1'b0;
        stage_wr_cnt_q    <= 9'd0;
        tx_fsm_q          <= TX_IDLE;
        need_set_vr_q     <= 1'b0;
        need_plcw_tx_q    <= 1'b0;
        need_ctrl_tx_q    <= 1'b0;
        need_report_req_q <= 1'b0;
        retrans_timer_q   <= 16'd0;
        retrans_attempt_q <= 4'd0;
      end else begin
        // ---------------------------------------------------------------------
        // 1. User TX Ingestion into Stage Buffer (QoS=1) or Sent_Queue (QoS=0)
        // ---------------------------------------------------------------------
        if (s_user_tx_tvalid && s_user_tx_tready) begin
          if (s_user_tx_tlast) begin
            stage_full_q    <= 1'b1;
            stage_qos_exp_q <= s_user_tx_qos_exp;
            stage_len_q     <= stage_wr_cnt_q + 9'd1;
            stage_wr_cnt_q  <= 9'd0;
          end else begin
            stage_wr_cnt_q  <= stage_wr_cnt_q + 9'd1;
          end
        end

        // ---------------------------------------------------------------------
        // 2. Manual / Host Control Triggers
        // ---------------------------------------------------------------------
        if (req_plcw_pulse && (state_q == S_DATA_ACTIVE)) begin
          need_report_req_q <= 1'b1;
        end

        if (pass_token_pulse && (state_q == S_DATA_ACTIVE) && (neg_duplex_q == DUPLEX_HALF) && tx_token_q) begin
          need_ctrl_tx_q  <= 1'b1;
          ctrl_tx_token_q <= 1'b1;
          ctrl_tx_rnmd_q  <= local_nmd_q;
        end

        if (local_nmd_pulse && ((state_q == S_DATA_ACTIVE) || (state_q == S_HDX_RX))) begin
          local_nmd_q     <= 1'b1;
          if (tx_token_q) begin
            need_ctrl_tx_q  <= 1'b1;
            ctrl_tx_token_q <= (neg_duplex_q == DUPLEX_HALF) ? 1'b1 : 1'b0;
            ctrl_tx_rnmd_q  <= 1'b1;
            if (remote_nmd_q) begin
              state_q <= S_TERMINATING;
            end
          end
        end

        // ---------------------------------------------------------------------
        // 3. Link RX Deframer & SPDU/PLCW Processing
        // ---------------------------------------------------------------------
        if (s_link_rx_tvalid && s_link_rx_tready) begin
          if (rx_byte_cnt_q < 9'd5) begin
            rx_hdr_shift_q <= {rx_hdr_shift_q[31:0], s_link_rx_tdata};
          end else if (rx_hdr_shift_q[36] == 1'b1) begin
            // SPDU Body
            if (rx_byte_cnt_q == 9'd5) begin
              rx_spdu_hdr_q <= s_link_rx_tdata;
            end else begin
              rx_spdu_data_q <= {rx_spdu_data_q[23:0], s_link_rx_tdata};
            end
          end

          if (s_link_rx_tlast) begin
            logic [8:0] total_rx_bytes;
            ccsds_prox1_prim_hdr_t rx_hdr_parsed;
            logic [31:0] spdu_word_final;

            total_rx_bytes  = rx_byte_cnt_q + 9'd1;
            rx_hdr_parsed   = rx_hdr_shift_q;
            spdu_word_final = {rx_spdu_data_q[23:0], s_link_rx_tdata};
            rx_byte_cnt_q   <= 9'd0;

            if (s_link_rx_crc_ok && (rx_hdr_parsed.tfvn == 2'b10) &&
                (rx_hdr_parsed.src_dst_id ? (rx_hdr_parsed.scid == cfg_local_scid)
                                          : (rx_hdr_parsed.scid == cfg_remote_scid))) begin
              if (rx_hdr_parsed.pdu_type_id == 1'b0) begin
                // User Data U-Frame: forward to u_rx_copp for V(R) / QoS check
                rx_plcw_hdr_q    <= rx_hdr_parsed;
                rx_plcw_cmd0_q   <= 8'h00;
                rx_plcw_cmd1_q   <= 8'h00;
                rx_plcw_done_q   <= 1'b1;
                rx_plcw_crc_q    <= 1'b1;
                rx_pend_uframe_q <= 1'b1;
                rx_pend_len_q    <= (total_rx_bytes >= 9'd5) ? (total_rx_bytes - 9'd5) : 9'd0;
                rx_pend_qos_q    <= rx_hdr_parsed.qos_ind;
                rx_pend_seq_q    <= rx_hdr_parsed.frame_seq_num;
              end else begin
                // SPDU P-Frame: Type-1 Directive or Type-2 PLCW Report
                if (rx_spdu_hdr_q[7:5] == SPDU_TYPE_1_DIR) begin
                  logic [15:0] dir16;
                  logic [2:0]  dir_type;
                  dir16    = spdu_word_final[15:0];
                  dir_type = dir16[2:0];

                  // Forward directive to u_rx_copp (handles SET V(R), exp_cnt, PLCW gen)
                  rx_plcw_hdr_q  <= rx_hdr_parsed;
                  rx_plcw_cmd0_q <= dir16[15:8];
                  rx_plcw_cmd1_q <= dir16[7:0];
                  rx_plcw_done_q <= 1'b1;
                  rx_plcw_crc_q  <= 1'b1;

                  case (dir_type)
                    DIR_SET_TX_PARAM: begin
                      neg_tx_param_q <= dir16[15:3];
                      if (!cfg_is_caller && (state_q == S_INACTIVE)) begin
                        local_nmd_q  <= 1'b0;
                        remote_nmd_q <= 1'b0;
                      end
                    end
                    DIR_SET_RX_PARAM: begin
                      neg_rx_param_q <= dir16[15:3];
                    end
                    DIR_SET_PL_EXT: begin
                      neg_pl_ext_q <= dir16[15:3];
                    end
                    DIR_SET_CTRL: begin
                      // Bits [9:7] = Duplex, Bit [15] = Token, Bit [14] = RNMD
                      if (dir16[9:7] != DUPLEX_NO_CHANGE) begin
                        neg_duplex_q <= dir16[9:7];
                      end
                      if (dir16[14]) begin
                        remote_nmd_q <= 1'b1;
                      end

                      // Responder receives Caller's Hail SET_CTRL
                      if (!cfg_is_caller && ((state_q == S_INACTIVE) || (state_q == S_HAIL_ACK)) &&
                          !phy_no_rf_avail && !phy_no_bit_lock) begin
                        state_q         <= S_HAIL_ACK;
                        need_ctrl_tx_q  <= 1'b1;
                        ctrl_tx_token_q <= 1'b0;
                        ctrl_tx_rnmd_q  <= 1'b0;
                        need_plcw_tx_q  <= 1'b1;
                        tx_token_q      <= 1'b1; // Temporarily hold TX to emit Hail ACK
                      end else if (cfg_is_caller && (state_q == S_HAIL_TX)) begin
                        hail_ack_seen_q <= 1'b1;
                      end else if (cfg_is_caller && (state_q == S_HAIL_WAIT)) begin
                        // Caller received Responder's Hail ACK!
                        state_q      <= S_DATA_ACTIVE;
                        tx_token_q   <= 1'b1;
                        hail_timer_q <= 16'd0;
                      end else if (state_q == S_HDX_RX && dir16[15]) begin
                        // Half-Duplex: Peer passed TX token to us!
                        tx_token_q <= 1'b1;
                        if (local_nmd_q && dir16[14]) begin
                          state_q         <= S_TERMINATING;
                          need_ctrl_tx_q  <= 1'b1;
                          ctrl_tx_token_q <= 1'b0;
                          ctrl_tx_rnmd_q  <= 1'b1;
                        end else begin
                          state_q        <= S_DATA_ACTIVE;
                          need_plcw_tx_q <= 1'b1;
                        end
                      end else if (state_q == S_DATA_ACTIVE && dir16[14] && local_nmd_q) begin
                        // Full-Duplex coordinated termination (X=5: both NMD)
                        state_q          <= S_INACTIVE;
                        tx_token_q       <= 1'b0;
                        session_closed_q <= 1'b1;
                      end else if (state_q == S_TERMINATING && dir16[14]) begin
                        state_q          <= S_INACTIVE;
                        tx_token_q       <= 1'b0;
                        session_closed_q <= 1'b1;
                      end
                    end
                    DIR_REPORT_REQ: begin
                      // Peer requests immediate PLCW report
                      need_plcw_tx_q <= 1'b1;
                    end
                    default: begin
                      // DIR_SET_VR handled by u_rx_copp
                    end
                  endcase
                end else if (rx_spdu_hdr_q[7:5] == SPDU_TYPE_2_PLCW) begin
                  // Received 32-bit PLCW from peer!
                  ccsds_plcw_t rx_plcw;
                  logic [7:0]  ack_cnt;
                  rx_plcw              = spdu_word_final;
                  last_rx_plcw_q       <= rx_plcw;
                  last_rx_plcw_valid_q <= 1'b1;

                  // Caller can also complete Hail on receiving Responder's PLCW
                  if (cfg_is_caller && (state_q == S_HAIL_TX)) begin
                    hail_ack_seen_q <= 1'b1;
                  end else if (cfg_is_caller && (state_q == S_HAIL_WAIT)) begin
                    state_q      <= S_DATA_ACTIVE;
                    tx_token_q   <= 1'b1;
                    hail_timer_q <= 16'd0;
                  end

                  // COP-P Sender ACK Purge: advance NN(R) up to rx_plcw.report_value
                  ack_cnt = rx_plcw.report_value - nnr_q;
                  if ((ack_cnt > 8'd0) && ({1'b0, ack_cnt} <= {{(9-(Q_DEPTH_LOG2+1)){1'b0}}, q_cnt_q})) begin
                    nnr_q             <= rx_plcw.report_value;
                    q_head_q          <= q_head_q + ack_cnt[Q_DEPTH_LOG2-1:0];
                    q_cnt_q           <= q_cnt_q - ack_cnt[Q_DEPTH_LOG2:0];
                    retrans_timer_q   <= 16'd0;
                    retrans_attempt_q <= 4'd0;
                  end

                  // COP-P Lockout Recovery: schedule SET V(R) directive + replay
                  if (rx_plcw.lockout) begin
                    need_set_vr_q <= 1'b1;
                    if (q_cnt_q > 0 && !replay_active_q) begin
                      logic [Q_DEPTH_LOG2-1:0] new_head;
                      logic [Q_DEPTH_LOG2:0]   new_cnt;
                      new_head = ((ack_cnt > 8'd0) && ({1'b0, ack_cnt} <= {{(9-(Q_DEPTH_LOG2+1)){1'b0}}, q_cnt_q})) ?
                                 (q_head_q + ack_cnt[Q_DEPTH_LOG2-1:0]) : q_head_q;
                      new_cnt  = ((ack_cnt > 8'd0) && ({1'b0, ack_cnt} <= {{(9-(Q_DEPTH_LOG2+1)){1'b0}}, q_cnt_q})) ?
                                 (q_cnt_q - ack_cnt[Q_DEPTH_LOG2:0]) : q_cnt_q;
                      if (new_cnt > 0) begin
                        replay_active_q <= 1'b1;
                        replay_slot_q   <= new_head;
                        replay_rem_q    <= new_cnt;
                        retrans_total_q <= retrans_total_q + 16'd1;
                      end
                    end
                  end else if (rx_plcw.retransmit && !rx_plcw.wait_flag) begin
                    // COP-P Go-Back-N Replay from Sent_Queue
                    logic [Q_DEPTH_LOG2-1:0] new_head;
                    logic [Q_DEPTH_LOG2:0]   new_cnt;
                    new_head = ((ack_cnt > 8'd0) && ({1'b0, ack_cnt} <= {{(9-(Q_DEPTH_LOG2+1)){1'b0}}, q_cnt_q})) ?
                               (q_head_q + ack_cnt[Q_DEPTH_LOG2-1:0]) : q_head_q;
                    new_cnt  = ((ack_cnt > 8'd0) && ({1'b0, ack_cnt} <= {{(9-(Q_DEPTH_LOG2+1)){1'b0}}, q_cnt_q})) ?
                               (q_cnt_q - ack_cnt[Q_DEPTH_LOG2:0]) : q_cnt_q;
                    if ((new_cnt > 0) && !replay_active_q) begin
                      replay_active_q <= 1'b1;
                      replay_slot_q   <= new_head;
                      replay_rem_q    <= new_cnt;
                      retrans_timer_q <= 16'd0;
                      retrans_total_q <= retrans_total_q + 16'd1;
                    end
                  end
                end
              end
            end else if (!s_link_rx_crc_ok) begin
              // Notify u_rx_copp of bad CRC frame (will reject & keep V(R))
              rx_plcw_hdr_q  <= rx_hdr_parsed;
              rx_plcw_done_q <= 1'b1;
              rx_plcw_crc_q  <= 1'b0;
            end
          end else begin
            rx_byte_cnt_q <= rx_byte_cnt_q + 9'd1;
          end
        end

        // ---------------------------------------------------------------------
        // 4. Session Timers (Hail Timeout & COP-P T_retrans Timeout)
        // ---------------------------------------------------------------------
        if (state_q == S_INACTIVE) begin
          if (cfg_is_caller && start_session_pulse) begin
            state_q         <= S_HAIL_TX;
            hail_step_q     <= 3'd0;
            hail_timer_q    <= 16'd0;
            hail_retry_q    <= 4'd0;
            hail_ack_seen_q <= 1'b0;
            local_nmd_q     <= 1'b0;
            remote_nmd_q    <= 1'b0;
            session_fault_q <= 1'b0;
            neg_duplex_q    <= cfg_duplex_mode;
            neg_tx_param_q  <= cfg_tx_param_bits;
            neg_rx_param_q  <= cfg_rx_param_bits;
            neg_pl_ext_q    <= cfg_pl_ext_bits;
            tx_token_q      <= 1'b1;
          end
        end else if (state_q == S_HAIL_WAIT) begin
          if (hail_ack_seen_q) begin
            state_q      <= S_DATA_ACTIVE;
            tx_token_q   <= 1'b1;
            hail_timer_q <= 16'd0;
          end else if (hail_timer_q >= cfg_t_hail_cycles) begin
            hail_timer_q <= 16'd0;
            if (hail_retry_q >= cfg_hail_retry_max) begin
              state_q         <= S_INACTIVE;
              session_fault_q <= 1'b1;
              tx_token_q      <= 1'b0;
            end else begin
              hail_retry_q <= hail_retry_q + 4'd1;
              hail_step_q  <= 3'd0;
              state_q      <= S_HAIL_TX;
            end
          end else begin
            hail_timer_q <= hail_timer_q + 16'd1;
          end
        end else if (state_q == S_DATA_ACTIVE) begin
          // COP-P T_retrans timeout for unacknowledged Sent_Queue frames
          if ((q_cnt_q > 0) && !replay_active_q && (tx_fsm_q == TX_IDLE) && (cfg_t_retrans_cycles > 16'd0)) begin
            if (retrans_timer_q >= cfg_t_retrans_cycles) begin
              retrans_timer_q <= 16'd0;
              if (retrans_attempt_q >= cfg_retrans_limit) begin
                session_fault_q <= 1'b1;
              end else begin
                retrans_attempt_q <= retrans_attempt_q + 4'd1;
                replay_active_q   <= 1'b1;
                replay_slot_q     <= q_head_q;
                replay_rem_q      <= q_cnt_q;
                retrans_total_q   <= retrans_total_q + 16'd1;
              end
            end else begin
              retrans_timer_q <= retrans_timer_q + 16'd1;
            end
          end else if (q_cnt_q == 0) begin
            retrans_timer_q <= 16'd0;
          end
        end

        // ---------------------------------------------------------------------
        // 5. Link TX Arbiter & Framer FSM
        // ---------------------------------------------------------------------
        case (tx_fsm_q)
          TX_IDLE: begin
            tx_end_trigger_hdx_q   <= 1'b0;
            tx_end_trigger_close_q <= 1'b0;

            // Priority 1: Caller Hailing SPDU sequence
            if (state_q == S_HAIL_TX) begin
              tx_is_spdu_q      <= 1'b1;
              tx_spdu_is_plcw_q <= 1'b0;
              tx_hdr_idx_q      <= 3'd0;
              tx_spdu_idx_q     <= 3'd0;
              tx_hdr_q          <= build_prox1_hdr(1'b1, 1'b1, 2'b11, cfg_remote_scid, cfg_pcid, cfg_port_id, 11'd8, 8'd0);
              tx_fsm_q          <= TX_HDR;

              case (hail_step_q)
                3'd0: begin
                  tx_spdu_dir_q <= {cfg_tx_param_bits, DIR_SET_TX_PARAM};
                  hail_step_q   <= 3'd1;
                end
                3'd1: begin
                  tx_spdu_dir_q <= {cfg_rx_param_bits, DIR_SET_RX_PARAM};
                  hail_step_q   <= 3'd2;
                end
                3'd2: begin
                  // SET CONTROL PARAMETERS: Token=0, RNMD=0, Duplex=cfg_duplex_mode
                  tx_spdu_dir_q <= {1'b0, 1'b0, 4'b0000, cfg_duplex_mode, 4'b0000, DIR_SET_CTRL};
                  hail_step_q   <= cfg_send_pl_ext ? 3'd3 : 3'd4;
                end
                3'd3: begin
                  tx_spdu_dir_q <= {cfg_pl_ext_bits, DIR_SET_PL_EXT};
                  hail_step_q   <= 3'd4;
                end
                default: begin
                  // Final Hail step: REPORT REQUEST (PCID 0 & 1 PLCW Req)
                  tx_spdu_dir_q <= {8'h00, 1'b0, 1'b0, ~cfg_pcid, cfg_pcid, 1'b0, DIR_REPORT_REQ};
                  hail_step_q   <= 3'd0;
                  state_q       <= hail_ack_seen_q ? S_DATA_ACTIVE : S_HAIL_WAIT;
                  hail_timer_q  <= 16'd0;
                end
              endcase

            // Priority 2: SET V(R) Lockout Recovery Directive
            end else if (need_set_vr_q && tx_token_q) begin
              need_set_vr_q     <= 1'b0;
              tx_is_spdu_q      <= 1'b1;
              tx_spdu_is_plcw_q <= 1'b0;
              tx_spdu_dir_q     <= {nnr_q, cfg_pcid, 4'b0000, DIR_SET_VR};
              tx_hdr_q          <= build_prox1_hdr(1'b1, 1'b1, 2'b11, cfg_remote_scid, cfg_pcid, cfg_port_id, 11'd8, 8'd0);
              tx_hdr_idx_q      <= 3'd0;
              tx_spdu_idx_q     <= 3'd0;
              tx_fsm_q          <= TX_HDR;

            // Priority 3: Type-2 SPDU PLCW Report back to peer
            end else if (need_plcw_tx_q && (tx_token_q || state_q == S_HAIL_ACK)) begin
              need_plcw_tx_q    <= 1'b0;
              tx_is_spdu_q      <= 1'b1;
              tx_spdu_is_plcw_q <= 1'b1;
              tx_spdu_plcw_q    <= latest_local_plcw_q;
              tx_hdr_q          <= build_prox1_hdr(1'b1, 1'b1, 2'b11, cfg_remote_scid, cfg_pcid, cfg_port_id, 11'd10, 8'd0);
              tx_hdr_idx_q      <= 3'd0;
              tx_spdu_idx_q     <= 3'd0;
              tx_fsm_q          <= TX_HDR;

            // Priority 4: SET CONTROL PARAMETERS (Hail ACK, HDX Token Pass, or RNMD)
            end else if (need_ctrl_tx_q && (tx_token_q || state_q == S_HAIL_ACK || state_q == S_TERMINATING)) begin
              need_ctrl_tx_q    <= 1'b0;
              tx_is_spdu_q      <= 1'b1;
              tx_spdu_is_plcw_q <= 1'b0;
              tx_spdu_dir_q     <= {ctrl_tx_token_q, ctrl_tx_rnmd_q, 4'b0000, neg_duplex_q, 4'b0000, DIR_SET_CTRL};
              tx_hdr_q          <= build_prox1_hdr(1'b1, 1'b1, 2'b11, cfg_remote_scid, cfg_pcid, cfg_port_id, 11'd8, 8'd0);
              tx_hdr_idx_q      <= 3'd0;
              tx_spdu_idx_q     <= 3'd0;
              tx_fsm_q          <= TX_HDR;
              if (ctrl_tx_token_q && (neg_duplex_q == DUPLEX_HALF) && (state_q == S_DATA_ACTIVE)) begin
                tx_end_trigger_hdx_q <= 1'b1;
              end
              if (state_q == S_TERMINATING) begin
                tx_end_trigger_close_q <= 1'b1;
              end

            // Priority 5: Responder transitions from S_HAIL_ACK -> Active/HDX_RX once ACK & PLCW sent
            end else if (state_q == S_HAIL_ACK && !need_ctrl_tx_q && !need_plcw_tx_q) begin
              if (neg_duplex_q == DUPLEX_HALF) begin
                state_q    <= S_HDX_RX;
                tx_token_q <= 1'b0; // Caller holds initial token in Half-Duplex
              end else begin
                state_q    <= S_DATA_ACTIVE;
                tx_token_q <= 1'b1;
              end

            // Priority 6: Manual REPORT REQUEST SPDU
            end else if (need_report_req_q && tx_token_q) begin
              need_report_req_q <= 1'b0;
              tx_is_spdu_q      <= 1'b1;
              tx_spdu_is_plcw_q <= 1'b0;
              tx_spdu_dir_q     <= {8'h00, 1'b0, 1'b0, ~cfg_pcid, cfg_pcid, 1'b0, DIR_REPORT_REQ};
              tx_hdr_q          <= build_prox1_hdr(1'b1, 1'b1, 2'b11, cfg_remote_scid, cfg_pcid, cfg_port_id, 11'd8, 8'd0);
              tx_hdr_idx_q      <= 3'd0;
              tx_spdu_idx_q     <= 3'd0;
              tx_fsm_q          <= TX_HDR;

            // Priority 7: Expedited (QoS=1) User Data Frame (bypasses Sent_Queue & replay)
            end else if (stage_full_q && stage_qos_exp_q && (state_q == S_DATA_ACTIVE) && tx_token_q) begin
              stage_full_q     <= 1'b0;
              tx_is_spdu_q     <= 1'b0;
              tx_from_mem_q    <= 1'b0;
              tx_pay_len_q     <= stage_len_q;
              tx_pay_idx_q     <= 9'd0;
              tx_hdr_q         <= build_prox1_hdr(1'b1, 1'b0, 2'b00, cfg_remote_scid, cfg_pcid, cfg_port_id,
                                                  {2'b00, stage_len_q} + 11'd5, 8'd0);
              tx_hdr_idx_q     <= 3'd0;
              tx_fsm_q         <= TX_HDR;

            // Priority 8: COP-P Go-Back-N BRAM Replay from Sent_Queue
            end else if (replay_active_q && (state_q == S_DATA_ACTIVE) && tx_token_q) begin
              if (replay_rem_q == 0) begin
                replay_active_q <= 1'b0;
              end else begin
                tx_is_spdu_q     <= 1'b0;
                tx_from_mem_q    <= 1'b1;
                tx_slot_q        <= replay_slot_q;
                tx_pay_len_q     <= slot_len_q[replay_slot_q];
                tx_pay_idx_q     <= 9'd0;
                tx_hdr_q         <= build_prox1_hdr(1'b0, 1'b0, 2'b00, cfg_remote_scid, cfg_pcid, cfg_port_id,
                                                    {2'b00, slot_len_q[replay_slot_q]} + 11'd5,
                                                    slot_seq_q[replay_slot_q]);
                tx_hdr_idx_q     <= 3'd0;
                tx_fsm_q         <= TX_HDR;
                replay_slot_q    <= replay_slot_q + {{(Q_DEPTH_LOG2-1){1'b0}}, 1'b1};
                replay_rem_q     <= replay_rem_q - {{Q_DEPTH_LOG2{1'b0}}, 1'b1};
                if (replay_rem_q == {{Q_DEPTH_LOG2{1'b0}}, 1'b1}) begin
                  replay_active_q <= 1'b0;
                end
              end

            // Priority 9: New Sequence-Controlled (QoS=0) User Data Frame -> Enqueue & Send from BRAM
            end else if (stage_full_q && !stage_qos_exp_q && (state_q == S_DATA_ACTIVE) && tx_token_q &&
                         (q_cnt_q < Q_DEPTH[Q_DEPTH_LOG2:0])) begin
              stage_full_q         <= 1'b0;
              slot_len_q[q_tail_q] <= stage_len_q;
              slot_seq_q[q_tail_q] <= vs_q;
              q_tail_q             <= q_tail_q + {{(Q_DEPTH_LOG2-1){1'b0}}, 1'b1};
              q_cnt_q              <= q_cnt_q + {{Q_DEPTH_LOG2{1'b0}}, 1'b1};
              vs_q                 <= vs_q + 8'd1;

              tx_is_spdu_q         <= 1'b0;
              tx_from_mem_q        <= 1'b1;
              tx_slot_q            <= q_tail_q;
              tx_pay_len_q         <= stage_len_q;
              tx_pay_idx_q         <= 9'd0;
              tx_hdr_q             <= build_prox1_hdr(1'b0, 1'b0, 2'b00, cfg_remote_scid, cfg_pcid, cfg_port_id,
                                                      {2'b00, stage_len_q} + 11'd5, vs_q);
              tx_hdr_idx_q         <= 3'd0;
              tx_fsm_q             <= TX_HDR;
            end
          end

          TX_HDR: begin
            if (m_link_tx_tvalid && m_link_tx_tready) begin
              if (tx_hdr_idx_q == 3'd4) begin
                if (tx_is_spdu_q) begin
                  tx_fsm_q      <= TX_SPDU_BODY;
                  tx_spdu_idx_q <= 3'd0;
                end else begin
                  tx_fsm_q      <= TX_PAY_PREF;
                end
              end else begin
                tx_hdr_idx_q <= tx_hdr_idx_q + 3'd1;
              end
            end
          end

          TX_SPDU_BODY: begin
            if (m_link_tx_tvalid && m_link_tx_tready) begin
              if ((tx_spdu_is_plcw_q && (tx_spdu_idx_q == 3'd4)) ||
                  (!tx_spdu_is_plcw_q && (tx_spdu_idx_q == 3'd2))) begin
                tx_fsm_q <= TX_IDLE;
                if (tx_end_trigger_hdx_q) begin
                  state_q    <= S_HDX_RX;
                  tx_token_q <= 1'b0;
                end
                if (tx_end_trigger_close_q) begin
                  state_q          <= S_INACTIVE;
                  tx_token_q       <= 1'b0;
                  session_closed_q <= 1'b1;
                end
              end else begin
                tx_spdu_idx_q <= tx_spdu_idx_q + 3'd1;
              end
            end
          end

          TX_PAY_PREF: begin
            // 1-cycle synchronous BRAM read latency before streaming payload
            tx_pay_idx_q <= 9'd0;
            tx_fsm_q     <= TX_PAY_DATA;
          end

          TX_PAY_DATA: begin
            if (m_link_tx_tvalid && m_link_tx_tready) begin
              if (tx_pay_idx_q + 9'd1 == tx_pay_len_q) begin
                tx_fsm_q <= TX_IDLE;
              end else begin
                tx_pay_idx_q <= tx_pay_idx_q + 9'd1;
              end
            end
          end

          default: tx_fsm_q <= TX_IDLE;
        endcase
      end
    end
  end

endmodule : ccsds_prox1_session_copp
