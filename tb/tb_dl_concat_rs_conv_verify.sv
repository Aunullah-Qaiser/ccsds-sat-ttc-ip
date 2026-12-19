//=============================================================================
// File Name   : tb_dl_concat_rs_conv_verify.sv
// Project     : CCSDS-SAT-TTC-IP (Tier 2A + Tier 2B-UL Verification Testbench)
// Description : End-to-End Top-Level SoC Verification for:
//                 A) Tier 2A Live Soft-Decision Concatenated RS(255,223) +
//                    Conv(K=7, r=1/2) Viterbi Downlink (csr_fec_mode=4'd7)
//                 B) Tier 2B Live 4-Bit Soft-Decision LLR Uplink
//                    Short-LDPC(128,64) (BPSK/QPSK, NRZ-L/NRZ-M, AWGN + BCH compat)
//=============================================================================
`timescale 1ns / 1ps

module tb_dl_concat_rs_conv_verify;
  import ccsds_pkg::*;

  logic clk_sys     = 1'b0;
  logic clk_adc_iq  = 1'b0;
  logic clk_tx_sym  = 1'b0;
  logic clk_tc_safe = 1'b0;
  logic rst_n       = 1'b0;

  always #5.000  clk_sys     = ~clk_sys;     // 100.0 MHz
  always #4.167  clk_adc_iq  = ~clk_adc_iq;  // 120.0 MHz
  always #10.000 clk_tx_sym  = ~clk_tx_sym;  //  50.0 MHz
  always #31.250 clk_tc_safe = ~clk_tc_safe; //  16.0 MHz

  // Ground EGSE (ROLE_MODE=1) signals
  logic               gnd_awvalid, gnd_awready, gnd_wvalid, gnd_wready;
  logic [7:0]         gnd_awaddr,  gnd_araddr;
  logic [31:0]        gnd_wdata,   gnd_rdata;
  logic [3:0]         gnd_wstrb;
  logic               gnd_bvalid,  gnd_bready,  gnd_arvalid, gnd_arready;
  logic               gnd_rvalid,  gnd_rready;
  logic [1:0]         gnd_bresp,   gnd_rresp;
  logic signed [15:0] gnd_tx_i, gnd_tx_q, gnd_rx_i, gnd_rx_q;
  logic signed [11:0] gnd_rx_i_12b, gnd_rx_q_12b;
  logic               gnd_tx_iq_val, gnd_rx_iq_val;
  logic               gnd_rx_pkt_tvalid, gnd_rx_pkt_tready, gnd_rx_pkt_tlast;
  logic [7:0]         gnd_rx_pkt_tdata;
  ccsds_tuser_t       gnd_rx_pkt_tuser;
  logic               gnd_tx_pkt_tvalid, gnd_tx_pkt_tready, gnd_tx_pkt_tlast;
  logic [7:0]         gnd_tx_pkt_tdata;
  ccsds_tuser_t       gnd_tx_pkt_tuser;

  // Spacecraft Flight (ROLE_MODE=0) signals
  logic               sc_awvalid, sc_awready, sc_wvalid, sc_wready;
  logic [7:0]         sc_awaddr,  sc_araddr;
  logic [31:0]        sc_wdata,   sc_rdata;
  logic [3:0]         sc_wstrb;
  logic               sc_bvalid,  sc_bready,  sc_arvalid, sc_arready;
  logic               sc_rvalid,  sc_rready;
  logic [1:0]         sc_bresp,   sc_rresp;
  logic signed [15:0] sc_tx_i, sc_tx_q, sc_rx_i, sc_rx_q;
  logic signed [11:0] sc_rx_i_12b, sc_rx_q_12b;
  logic               sc_tx_iq_val, sc_rx_iq_val;
  logic               sc_tx_pkt_tvalid, sc_tx_pkt_tready, sc_tx_pkt_tlast;
  logic [7:0]         sc_tx_pkt_tdata;
  ccsds_tuser_t       sc_tx_pkt_tuser;
  logic               sc_rx_pkt_tvalid, sc_rx_pkt_tready, sc_rx_pkt_tlast;
  logic [7:0]         sc_rx_pkt_tdata;
  ccsds_tuser_t       sc_rx_pkt_tuser;

  // Mode straps & channel controls
  logic [1:0] cfg_ul_fec_ovr;
  logic [1:0] cfg_mod_mode;
  logic [1:0] cfg_line_code;
  logic [1:0] dl_chan_mode,  ul_chan_mode;
  logic [7:0] dl_awgn_sigma, ul_awgn_sigma;
  logic       dl_phase_inv,  ul_phase_inv;
  logic [3:0] dl_prop_delay, ul_prop_delay;

  assign gnd_rx_i = {{4{gnd_rx_i_12b[11]}}, gnd_rx_i_12b};
  assign gnd_rx_q = {{4{gnd_rx_q_12b[11]}}, gnd_rx_q_12b};
  assign sc_rx_i  = {{4{sc_rx_i_12b[11]}},  sc_rx_i_12b};
  assign sc_rx_q  = {{4{sc_rx_q_12b[11]}},  sc_rx_q_12b};

  ccsds_space_flight_channel_model u_ul_rf_channel (
    .clk                       (clk_adc_iq),
    .rst_n                     (rst_n),
    .chan_mode_cfg             (ul_chan_mode),
    .awgn_sigma_cfg            (ul_awgn_sigma),
    .phase_invert_180_cfg      (ul_phase_inv),
    .doppler_init_step_cfg     (12'sd0),
    .doppler_rate_cfg          (8'sd0),
    .doppler_ramp_en_cfg       (1'b0),
    .prop_delay_samples_cfg    (ul_prop_delay),
    .rician_multipath_en_cfg   (1'b0),
    .multipath_atten_shift_cfg (3'd4),
    .deep_fade_en_cfg          (1'b0),
    .phase_noise_en_cfg        (1'b0),
    .pa_nonlin_en_cfg          (1'b0),
    .iq_imbalance_en_cfg       (1'b0),
    .dc_offset_i_cfg           (8'sd0),
    .dc_offset_q_cfg           (8'sd0),
    .burst_target_byte_cfg     (16'd0),
    .burst_xor_mask_cfg        (8'h00),
    .s_axis_tvalid             (1'b0),
    .s_axis_tready             (),
    .s_axis_tdata              (8'h00),
    .s_axis_tlast              (1'b0),
    .m_axis_tvalid             (),
    .m_axis_tready             (1'b1),
    .m_axis_tdata              (),
    .m_axis_tlast              (),
    .tx_i_in                   (gnd_tx_i[15:4]),
    .tx_q_in                   (gnd_tx_q[15:4]),
    .tx_iq_valid_in            (gnd_tx_iq_val),
    .rx_i_out                  (sc_rx_i_12b),
    .rx_q_out                  (sc_rx_q_12b),
    .rx_iq_valid_out           (sc_rx_iq_val),
    .inst_doppler_step_out     (),
    .total_iq_samples_out      (),
    .injected_byte_errs_out    (),
    .passed_bytes_out          (),
    .fade_active_out           ()
  );

  ccsds_space_flight_channel_model u_dl_rf_channel (
    .clk                       (clk_adc_iq),
    .rst_n                     (rst_n),
    .chan_mode_cfg             (dl_chan_mode),
    .awgn_sigma_cfg            (dl_awgn_sigma),
    .phase_invert_180_cfg      (dl_phase_inv),
    .doppler_init_step_cfg     (12'sd0),
    .doppler_rate_cfg          (8'sd0),
    .doppler_ramp_en_cfg       (1'b0),
    .prop_delay_samples_cfg    (dl_prop_delay),
    .rician_multipath_en_cfg   (1'b0),
    .multipath_atten_shift_cfg (3'd4),
    .deep_fade_en_cfg          (1'b0),
    .phase_noise_en_cfg        (1'b0),
    .pa_nonlin_en_cfg          (1'b0),
    .iq_imbalance_en_cfg       (1'b0),
    .dc_offset_i_cfg           (8'sd0),
    .dc_offset_q_cfg           (8'sd0),
    .burst_target_byte_cfg     (16'd0),
    .burst_xor_mask_cfg        (8'h00),
    .s_axis_tvalid             (1'b0),
    .s_axis_tready             (),
    .s_axis_tdata              (8'h00),
    .s_axis_tlast              (1'b0),
    .m_axis_tvalid             (),
    .m_axis_tready             (1'b1),
    .m_axis_tdata              (),
    .m_axis_tlast              (),
    .tx_i_in                   (sc_tx_i[15:4]),
    .tx_q_in                   (sc_tx_q[15:4]),
    .tx_iq_valid_in            (sc_tx_iq_val),
    .rx_i_out                  (gnd_rx_i_12b),
    .rx_q_out                  (gnd_rx_q_12b),
    .rx_iq_valid_out           (gnd_rx_iq_val),
    .inst_doppler_step_out     (),
    .total_iq_samples_out      (),
    .injected_byte_errs_out    (),
    .passed_bytes_out          (),
    .fade_active_out           ()
  );

  ccsds_sat_ttc_top #(
    .ROLE_MODE    (1),
    .IQ_BUS_WIDTH (16)
  ) u_ground_egse_top (
    .clk_sys                (clk_sys),
    .clk_tc_safe            (clk_tc_safe),
    .clk_tx_sym             (clk_tx_sym),
    .clk_adc_iq             (clk_adc_iq),
    .rst_n                  (rst_n),
    .pps_1hz_in             (1'b0),
    .s_axi_awvalid          (gnd_awvalid),
    .s_axi_awready          (gnd_awready),
    .s_axi_awaddr           (gnd_awaddr),
    .s_axi_wvalid           (gnd_wvalid),
    .s_axi_wready           (gnd_wready),
    .s_axi_wdata            (gnd_wdata),
    .s_axi_wstrb            (gnd_wstrb),
    .s_axi_bvalid           (gnd_bvalid),
    .s_axi_bready           (gnd_bready),
    .s_axi_bresp            (gnd_bresp),
    .s_axi_arvalid          (gnd_arvalid),
    .s_axi_arready          (gnd_arready),
    .s_axi_araddr           (gnd_araddr),
    .s_axi_rvalid           (gnd_rvalid),
    .s_axi_rready           (gnd_rready),
    .s_axi_rdata            (gnd_rdata),
    .s_axi_rresp            (gnd_rresp),
    .link_proto_override_en (2'b00),
    .ul_fec_override_en     (cfg_ul_fec_ovr),
    .sdls_en_cfg            (1'b0),
    .bc_require_sdls_cfg    (1'b0),
    .pn_ranging_en_cfg      (1'b0),
    .pn_t4b_mode_cfg        (1'b1),
    .turnaround_xband_cfg   (1'b0),
    .mod_mode_cfg           (cfg_mod_mode),
    .line_code_cfg          (cfg_line_code),
    .rx_i_adc_in            (gnd_rx_i),
    .rx_q_adc_in            (gnd_rx_q),
    .rx_iq_valid_in         (gnd_rx_iq_val),
    .s_axis_ul_sym_tvalid   (1'b0),
    .s_axis_ul_sym_tready   (),
    .s_axis_ul_sym_tdata    (8'h00),
    .s_axis_ul_sym_tlast    (1'b0),
    .m_axis_rx_pkt_tvalid   (gnd_rx_pkt_tvalid),
    .m_axis_rx_pkt_tready   (gnd_rx_pkt_tready),
    .m_axis_rx_pkt_tdata    (gnd_rx_pkt_tdata),
    .m_axis_rx_pkt_tlast    (gnd_rx_pkt_tlast),
    .m_axis_rx_pkt_tuser    (gnd_rx_pkt_tuser),
    .s_axis_tx_pkt_tvalid   (gnd_tx_pkt_tvalid),
    .s_axis_tx_pkt_tready   (gnd_tx_pkt_tready),
    .s_axis_tx_pkt_tdata    (gnd_tx_pkt_tdata),
    .s_axis_tx_pkt_tlast    (gnd_tx_pkt_tlast),
    .s_axis_tx_pkt_tuser    (gnd_tx_pkt_tuser),
    .m_axis_dl_cad_tvalid   (),
    .m_axis_dl_cad_tready   (1'b1),
    .m_axis_dl_cad_tdata    (),
    .m_axis_dl_cad_tlast    (),
    .tx_i_dac_out           (gnd_tx_i),
    .tx_q_dac_out           (gnd_tx_q),
    .tx_iq_valid_out        (gnd_tx_iq_val),
    .hcpd_obc_reset_pulse   (),
    .hcpd_safe_mode_force   (),
    .hcpd_rf_chain_select   (),
    .pn_All_Locked_out      (),
    .fault_irq_out          (),
    .edac_scrub_req_out     ()
  );

  ccsds_sat_ttc_top #(
    .ROLE_MODE    (0),
    .IQ_BUS_WIDTH (16)
  ) u_spacecraft_top (
    .clk_sys                (clk_sys),
    .clk_tc_safe            (clk_tc_safe),
    .clk_tx_sym             (clk_tx_sym),
    .clk_adc_iq             (clk_adc_iq),
    .rst_n                  (rst_n),
    .pps_1hz_in             (1'b0),
    .s_axi_awvalid          (sc_awvalid),
    .s_axi_awready          (sc_awready),
    .s_axi_awaddr           (sc_awaddr),
    .s_axi_wvalid           (sc_wvalid),
    .s_axi_wready           (sc_wready),
    .s_axi_wdata            (sc_wdata),
    .s_axi_wstrb            (sc_wstrb),
    .s_axi_bvalid           (sc_bvalid),
    .s_axi_bready           (sc_bready),
    .s_axi_bresp            (sc_bresp),
    .s_axi_arvalid          (sc_arvalid),
    .s_axi_arready          (sc_arready),
    .s_axi_araddr           (sc_araddr),
    .s_axi_rvalid           (sc_rvalid),
    .s_axi_rready           (sc_rready),
    .s_axi_rdata            (sc_rdata),
    .s_axi_rresp            (sc_rresp),
    .link_proto_override_en (2'b00),
    .ul_fec_override_en     (cfg_ul_fec_ovr),
    .sdls_en_cfg            (1'b0),
    .bc_require_sdls_cfg    (1'b0),
    .pn_ranging_en_cfg      (1'b0),
    .pn_t4b_mode_cfg        (1'b1),
    .turnaround_xband_cfg   (1'b0),
    .mod_mode_cfg           (cfg_mod_mode),
    .line_code_cfg          (cfg_line_code),
    .rx_i_adc_in            (sc_rx_i),
    .rx_q_adc_in            (sc_rx_q),
    .rx_iq_valid_in         (sc_rx_iq_val),
    .s_axis_ul_sym_tvalid   (1'b0),
    .s_axis_ul_sym_tready   (),
    .s_axis_ul_sym_tdata    (8'h00),
    .s_axis_ul_sym_tlast    (1'b0),
    .m_axis_rx_pkt_tvalid   (sc_rx_pkt_tvalid),
    .m_axis_rx_pkt_tready   (sc_rx_pkt_tready),
    .m_axis_rx_pkt_tdata    (sc_rx_pkt_tdata),
    .m_axis_rx_pkt_tlast    (sc_rx_pkt_tlast),
    .m_axis_rx_pkt_tuser    (sc_rx_pkt_tuser),
    .s_axis_tx_pkt_tvalid   (sc_tx_pkt_tvalid),
    .s_axis_tx_pkt_tready   (sc_tx_pkt_tready),
    .s_axis_tx_pkt_tdata    (sc_tx_pkt_tdata),
    .s_axis_tx_pkt_tlast    (sc_tx_pkt_tlast),
    .s_axis_tx_pkt_tuser    (sc_tx_pkt_tuser),
    .m_axis_dl_cad_tvalid   (),
    .m_axis_dl_cad_tready   (1'b1),
    .m_axis_dl_cad_tdata    (),
    .m_axis_dl_cad_tlast    (),
    .tx_i_dac_out           (sc_tx_i),
    .tx_q_dac_out           (sc_tx_q),
    .tx_iq_valid_out        (sc_tx_iq_val),
    .hcpd_obc_reset_pulse   (),
    .hcpd_safe_mode_force   (),
    .hcpd_rf_chain_select   (),
    .pn_All_Locked_out      (),
    .fault_irq_out          (),
    .edac_scrub_req_out     ()
  );

  // Capture EGSE (DL) and Spacecraft (UL) received Space Packet bytes
  byte unsigned dl_rx_buf[0:63], ul_rx_buf[0:63];
  int           dl_rx_cnt,       ul_rx_cnt;
  logic         dl_rx_clear,     ul_rx_clear;
  int           dbg_ul_iq_cnt, dbg_soft_wr_cnt, dbg_asm_lock_cnt, dbg_ldpc_conv_cnt, dbg_ldpc_abort_cnt, dbg_ldpc_tail_cnt, dbg_ul_done_cnt, dbg_ul_crc_cnt;
  int           dbg_dl_iq_cnt, dbg_dl_soft_cnt, dbg_dl_weak_cnt, dbg_dl_strong_cnt;
  byte unsigned dbg_ldpc_bytes[0:31];
  int           dbg_ldpc_bcnt;

  always_ff @(posedge clk_adc_iq or negedge rst_n) begin
    if (!rst_n || ul_rx_clear) begin
      dbg_ul_iq_cnt   <= 0;
      dbg_soft_wr_cnt <= 0;
    end else begin
      if (sc_rx_iq_val) dbg_ul_iq_cnt <= dbg_ul_iq_cnt + 1;
      if (u_spacecraft_top.ul_soft_wr_valid) dbg_soft_wr_cnt <= dbg_soft_wr_cnt + 1;
    end
    if (!rst_n || dl_rx_clear) begin
      dbg_dl_iq_cnt     <= 0;
      dbg_dl_soft_cnt   <= 0;
      dbg_dl_weak_cnt   <= 0;
      dbg_dl_strong_cnt <= 0;
    end else begin
      if (gnd_rx_iq_val) dbg_dl_iq_cnt <= dbg_dl_iq_cnt + 1;
      if (u_ground_egse_top.phy_rx_soft_valid) begin
        dbg_dl_soft_cnt <= dbg_dl_soft_cnt + 1;
        if ((u_ground_egse_top.phy_rx_soft_llr_i >= -4'sd1) && (u_ground_egse_top.phy_rx_soft_llr_i <= 4'sd1))
          dbg_dl_weak_cnt <= dbg_dl_weak_cnt + 1;
        else if ((u_ground_egse_top.phy_rx_soft_llr_i >= 4'sd5) || (u_ground_egse_top.phy_rx_soft_llr_i <= -4'sd5))
          dbg_dl_strong_cnt <= dbg_dl_strong_cnt + 1;
      end
    end
  end
  always_ff @(posedge clk_tc_safe or negedge rst_n) begin
    if (!rst_n || ul_rx_clear) begin
      dbg_asm_lock_cnt   <= 0;
      dbg_ldpc_conv_cnt  <= 0;
      dbg_ldpc_abort_cnt <= 0;
      dbg_ldpc_tail_cnt  <= 0;
      dbg_ul_done_cnt    <= 0;
      dbg_ul_crc_cnt     <= 0;
      dbg_ldpc_bcnt      <= 0;
    end else begin
      if (u_spacecraft_top.ldpc_dec_tvalid && u_spacecraft_top.ldpc_dec_tready && dbg_ldpc_bcnt < 32) begin
        dbg_ldpc_bytes[dbg_ldpc_bcnt] <= u_spacecraft_top.ldpc_dec_tdata;
        dbg_ldpc_bcnt <= dbg_ldpc_bcnt + 1;
      end
      if (u_spacecraft_top.asm_cb_start_pulse)   dbg_asm_lock_cnt   <= dbg_asm_lock_cnt + 1;
      if (u_spacecraft_top.ldpc_converged_pulse) dbg_ldpc_conv_cnt  <= dbg_ldpc_conv_cnt + 1;
      if (u_spacecraft_top.ldpc_abort_pulse)     dbg_ldpc_abort_cnt <= dbg_ldpc_abort_cnt + 1;
      if (u_spacecraft_top.ldpc_tail_pulse)      dbg_ldpc_tail_cnt  <= dbg_ldpc_tail_cnt + 1;
      if (u_spacecraft_top.ul_frame_done_pulse)  dbg_ul_done_cnt    <= dbg_ul_done_cnt + 1;
      if (u_spacecraft_top.ul_frame_done_pulse && u_spacecraft_top.ul_frame_crc_ok) dbg_ul_crc_cnt <= dbg_ul_crc_cnt + 1;
    end
  end

  always_ff @(posedge clk_sys or negedge rst_n) begin
    if (!rst_n || dl_rx_clear) begin
      dl_rx_cnt <= 0;
    end else if (gnd_rx_pkt_tvalid && gnd_rx_pkt_tready) begin
      if (dl_rx_cnt < 64) begin
        dl_rx_buf[dl_rx_cnt] <= gnd_rx_pkt_tdata;
        dl_rx_cnt <= dl_rx_cnt + 1;
      end
    end
  end

  always_ff @(posedge clk_sys or negedge rst_n) begin
    if (!rst_n || ul_rx_clear) begin
      ul_rx_cnt <= 0;
    end else if (sc_rx_pkt_tvalid && sc_rx_pkt_tready) begin
      if (ul_rx_cnt < 64) begin
        ul_rx_buf[ul_rx_cnt] <= sc_rx_pkt_tdata;
        ul_rx_cnt <= ul_rx_cnt + 1;
      end
    end
  end

  task automatic axi_write_sc(input logic [7:0] addr, input logic [31:0] data);
    int timeout_cnt;
    @(posedge clk_sys); #1;
    sc_awaddr  = addr; sc_awvalid = 1'b1;
    sc_wdata   = data; sc_wstrb   = 4'hF; sc_wvalid = 1'b1;
    sc_bready  = 1'b1;
    timeout_cnt = 0;
    @(posedge clk_sys);
    while (!(sc_awready && sc_wready)) begin
      @(posedge clk_sys);
      timeout_cnt++;
      if (timeout_cnt > 100) $fatal(1, "[VERIFY FAIL] Timeout in axi_write_sc");
    end
    #1; sc_awvalid = 1'b0; sc_wvalid = 1'b0; sc_bready = 1'b0;
  endtask

  task automatic axi_write_gnd(input logic [7:0] addr, input logic [31:0] data);
    int timeout_cnt;
    @(posedge clk_sys); #1;
    gnd_awaddr  = addr; gnd_awvalid = 1'b1;
    gnd_wdata   = data; gnd_wstrb   = 4'hF; gnd_wvalid = 1'b1;
    gnd_bready  = 1'b1;
    timeout_cnt = 0;
    @(posedge clk_sys);
    while (!(gnd_awready && gnd_wready)) begin
      @(posedge clk_sys);
      timeout_cnt++;
      if (timeout_cnt > 100) $fatal(1, "[VERIFY FAIL] Timeout in axi_write_gnd");
    end
    #1; gnd_awvalid = 1'b0; gnd_wvalid = 1'b0; gnd_bready = 1'b0;
  endtask

  task automatic axi_read_gnd(input logic [7:0] addr, output logic [31:0] data);
    int timeout_cnt;
    @(posedge clk_sys); #1;
    gnd_araddr  = addr; gnd_arvalid = 1'b1; gnd_rready = 1'b1;
    timeout_cnt = 0;
    @(posedge clk_sys);
    while (!gnd_arready) begin
      @(posedge clk_sys);
      timeout_cnt++;
      if (timeout_cnt > 100) $fatal(1, "[VERIFY FAIL] Timeout in axi_read_gnd");
    end
    data = gnd_rdata;
    #1; gnd_arvalid = 1'b0; gnd_rready = 1'b0;
  endtask

  initial begin
    #30_000_000;
    $fatal(1, "[VERIFY FAIL] Global 30ms simulation watchdog timeout!");
  end

  task automatic run_dl_frame(input string label, input byte unsigned seq_id);
    byte unsigned sp[0:15];
    int wait_c;
    sp[0]  = 8'h09; sp[1]  = 8'h09;
    sp[2]  = 8'hC0; sp[3]  = seq_id;
    sp[4]  = 8'h00; sp[5]  = 8'h09;
    sp[6]  = "C";   sp[7]  = "O";   sp[8]  = "N";   sp[9]  = "C";
    sp[10] = "A";   sp[11] = "T";   sp[12] = "_";   sp[13] = "O";
    sp[14] = "K";   sp[15] = seq_id;

    @(posedge clk_sys); #1; dl_rx_clear = 1'b1;
    @(posedge clk_sys); #1; dl_rx_clear = 1'b0;

    for (int i = 0; i < 16; i++) begin
      wait_c = 0;
      @(posedge clk_sys);
      while (!sc_tx_pkt_tready) begin
        @(posedge clk_sys);
        wait_c++;
        if (wait_c > 500) $fatal(1, "[VERIFY FAIL] %s: timeout waiting for sc_tx_pkt_tready", label);
      end
      #1;
      sc_tx_pkt_tvalid     = 1'b1;
      sc_tx_pkt_tdata      = sp[i];
      sc_tx_pkt_tlast      = (i == 15);
      sc_tx_pkt_tuser      = '0;
      sc_tx_pkt_tuser.vcid = 6'd1;
    end
    @(posedge clk_sys); #1;
    sc_tx_pkt_tvalid = 1'b0;
    sc_tx_pkt_tlast  = 1'b0;

    for (int w = 0; w < 18000 && dl_rx_cnt < 16; w++) @(posedge clk_sys);
    repeat (40) @(posedge clk_sys);

    if (dl_rx_cnt != 16) begin
      $display("[DEBUG %s] dl_iq=%0d dl_soft=%0d weak_llr=%0d strong_llr=%0d | g_ph=%0d car=%0b sym=%0b frq=%0d",
               label, dbg_dl_iq_cnt, dbg_dl_soft_cnt, dbg_dl_weak_cnt, dbg_dl_strong_cnt,
               u_ground_egse_top.gardner_phase_unused,
               u_ground_egse_top.phy_carrier_lock,
               u_ground_egse_top.phy_symbol_lock,
               u_ground_egse_top.phy_rx_freq_est);
      $fatal(1, "[VERIFY FAIL] %s: expected 16 DL RX bytes on EGSE, got %0d", label, dl_rx_cnt);
    end
    for (int i = 0; i < 16; i++) begin
      if (dl_rx_buf[i] !== sp[i])
        $fatal(1, "[VERIFY FAIL] %s: DL byte[%0d] mismatch: got 0x%02X, exp 0x%02X",
               label, i, dl_rx_buf[i], sp[i]);
    end
    $display("[VERIFY PASS] %s (16/16 DL bytes bit-exact, seq=0x%02X)", label, seq_id);
  endtask

  task automatic run_ul_frame(input string label, input byte unsigned seq_id);
    byte unsigned sp[0:15];
    int wait_c;
    sp[0]  = 8'h1A; sp[1]  = 8'h45;
    sp[2]  = 8'hC0; sp[3]  = seq_id;
    sp[4]  = 8'h00; sp[5]  = 8'h09;
    sp[6]  = "L";   sp[7]  = "D";   sp[8]  = "P";   sp[9]  = "C";
    sp[10] = "_";   sp[11] = "S";   sp[12] = "O";   sp[13] = "F";
    sp[14] = "T";   sp[15] = seq_id;

    @(posedge clk_sys); #1; ul_rx_clear = 1'b1;
    @(posedge clk_sys); #1; ul_rx_clear = 1'b0;

    for (int i = 0; i < 16; i++) begin
      wait_c = 0;
      @(posedge clk_sys);
      while (!gnd_tx_pkt_tready) begin
        @(posedge clk_sys);
        wait_c++;
        if (wait_c > 500) $fatal(1, "[VERIFY FAIL] %s: timeout waiting for gnd_tx_pkt_tready", label);
      end
      #1;
      gnd_tx_pkt_tvalid     = 1'b1;
      gnd_tx_pkt_tdata      = sp[i];
      gnd_tx_pkt_tlast      = (i == 15);
      gnd_tx_pkt_tuser      = '0;
      gnd_tx_pkt_tuser.vcid = 6'd1;
    end
    @(posedge clk_sys); #1;
    gnd_tx_pkt_tvalid = 1'b0;
    gnd_tx_pkt_tlast  = 1'b0;

    for (int w = 0; w < 25000 && ul_rx_cnt < 16; w++) @(posedge clk_sys);
    repeat (60) @(posedge clk_sys);

    if (ul_rx_cnt != 16) begin
      $display("[DEBUG %s] iq=%0d soft_wr=%0d asm_start=%0d ldpc_conv=%0d ldpc_abort=%0d ldpc_tail=%0d ul_done=%0d ul_crc_ok=%0d fifo_comm=%0d wait=%0b lock=%0b",
               label, dbg_ul_iq_cnt, dbg_soft_wr_cnt, dbg_asm_lock_cnt, dbg_ldpc_conv_cnt,
               dbg_ldpc_abort_cnt, dbg_ldpc_tail_cnt, dbg_ul_done_cnt, dbg_ul_crc_cnt,
               u_spacecraft_top.ul_soft_fifo_comm_unused, u_spacecraft_top.ldpc_ser_wait_q,
               u_spacecraft_top.asm_sync_locked);
      $write("[DEBUG %s] ldpc_bytes(%0d):", label, dbg_ldpc_bcnt);
      for (int k = 0; k < dbg_ldpc_bcnt; k++) $write(" %02X", dbg_ldpc_bytes[k]);
      $display("");
      $fatal(1, "[VERIFY FAIL] %s: expected 16 UL RX bytes on Spacecraft, got %0d", label, ul_rx_cnt);
    end
    for (int i = 0; i < 16; i++) begin
      if (ul_rx_buf[i] !== sp[i])
        $fatal(1, "[VERIFY FAIL] %s: UL byte[%0d] mismatch: got 0x%02X, exp 0x%02X",
               label, i, ul_rx_buf[i], sp[i]);
    end
    $display("[VERIFY PASS] %s (16/16 UL bytes bit-exact, seq=0x%02X)", label, seq_id);
  endtask

  logic [31:0] mon_val;

  initial begin
    gnd_awvalid = 0; gnd_wvalid = 0; gnd_bready = 0; gnd_arvalid = 0; gnd_rready = 0;
    gnd_awaddr  = 0; gnd_araddr = 0; gnd_wdata  = 0; gnd_wstrb   = 0;
    sc_awvalid  = 0; sc_wvalid  = 0; sc_bready  = 0; sc_arvalid  = 0; sc_rready  = 0;
    sc_awaddr   = 0; sc_araddr  = 0; sc_wdata   = 0; sc_wstrb    = 0;
    sc_tx_pkt_tvalid  = 0; sc_tx_pkt_tdata  = 0; sc_tx_pkt_tlast  = 0; sc_tx_pkt_tuser  = '0;
    gnd_tx_pkt_tvalid = 0; gnd_tx_pkt_tdata = 0; gnd_tx_pkt_tlast = 0; gnd_tx_pkt_tuser = '0;
    gnd_rx_pkt_tready = 1'b1;
    sc_rx_pkt_tready  = 1'b1;
    dl_rx_clear       = 1'b0;
    ul_rx_clear       = 1'b0;
    cfg_ul_fec_ovr    = 2'd1;
    cfg_mod_mode      = 2'd0;
    cfg_line_code     = 2'd0;
    dl_chan_mode      = 2'd0; ul_chan_mode  = 2'd0;
    dl_awgn_sigma     = 8'd0; ul_awgn_sigma = 8'd0;
    dl_phase_inv      = 1'b0; ul_phase_inv  = 1'b0;
    dl_prop_delay     = 4'd0; ul_prop_delay = 4'd0;

    rst_n = 1'b0;
    repeat (30) @(posedge clk_sys);
    rst_n = 1'b1;
    repeat (30) @(posedge clk_sys);

    // Part A: Tier 2A Live DL RS(255,223)+Conv(K=7,r=1/2) Soft-Decision Viterbi
    axi_write_sc (8'h04, 32'h3137_0155);
    axi_write_gnd(8'h04, 32'h3137_0155);
    axi_write_sc (8'h08, 32'h2C31_4255);
    axi_write_gnd(8'h08, 32'h2C31_4255);
    axi_write_sc (8'h0C, 32'h0100_1010);
    axi_write_gnd(8'h0C, 32'h0100_1010);
    axi_write_sc (8'h54, 32'h0000_1010);
    axi_write_gnd(8'h54, 32'h0000_1010);
    repeat (20) @(posedge clk_sys);

    run_dl_frame("T1_CLEAN_RS_CONV", 8'h11);

    dl_phase_inv = 1'b1;
    repeat (40) @(posedge clk_sys);
    run_dl_frame("T2_PHASE_INV_180", 8'h22);
    dl_phase_inv = 1'b0;

    dl_prop_delay = 4'd4;
    repeat (40) @(posedge clk_sys);
    run_dl_frame("T3A_DELAY_4SAMP_ODD_SYM", 8'h33);
    dl_prop_delay = 4'd2;
    repeat (40) @(posedge clk_sys);
    run_dl_frame("T3B_DELAY_2SAMP_HALF_SYM", 8'h34);
    dl_prop_delay = 4'd0;

    dl_chan_mode  = 2'd2;
    dl_awgn_sigma = 8'd128;
    repeat (40) @(posedge clk_sys);
    run_dl_frame("T4A_AWGN128_FRAME1", 8'h41);
    run_dl_frame("T4B_AWGN128_FRAME2", 8'h42);
    run_dl_frame("T4C_AWGN128_FRAME3", 8'h43);
    axi_read_gnd(8'h60, mon_val);
    $display("[VERIFY INFO] EGSE CSR 0x60 (RS_EDAC_MON) = 0x%08X (rs_corr=%0d, carrier_lock=%0b, sym_lock=%0b)",
             mon_val, mon_val[15:0], mon_val[16], mon_val[17]);

    dl_chan_mode  = 2'd0;
    dl_awgn_sigma = 8'd0;
    axi_write_sc (8'h04, 32'h3130_0155);
    axi_write_gnd(8'h04, 32'h3130_0155);
    repeat (40) @(posedge clk_sys);
    run_dl_frame("T5_MODE0_RS_ONLY_COMPAT", 8'h55);

    // Part B: Tier 2B Live 4-Bit Soft-Decision LLR Uplink Short-LDPC(128,64)
    // (Send a clean DL CLCW ACK between UL frames to advance COP-1 FOP-1 V(S))
    cfg_ul_fec_ovr = 2'd3; // Short-LDPC(128,64)
    cfg_mod_mode   = 2'd0; // BPSK
    cfg_line_code  = 2'd0; // NRZ-L
    repeat (60) @(posedge clk_sys);
    run_ul_frame("T6_UL_LDPC_CLEAN_BPSK_NRZL", 8'h61);
    run_dl_frame("CLCW_ACK_6", 8'h62);

    ul_chan_mode  = 2'd2;
    ul_awgn_sigma = 8'd128;
    repeat (40) @(posedge clk_sys);
    run_ul_frame("T7A_UL_LDPC_AWGN128_FRAME1", 8'h71);
    run_dl_frame("CLCW_ACK_7A", 8'h72);
    run_ul_frame("T7B_UL_LDPC_AWGN128_FRAME2", 8'h73);
    run_dl_frame("CLCW_ACK_7B", 8'h74);
    ul_chan_mode  = 2'd0;
    ul_awgn_sigma = 8'd0;

    cfg_mod_mode  = 2'd1; // QPSK (2-bit packed soft LLR)
    cfg_line_code = 2'd0; // NRZ-L
    repeat (60) @(posedge clk_sys);
    run_ul_frame("T8_UL_LDPC_QPSK_NRZL", 8'h81);
    cfg_mod_mode  = 2'd0;
    repeat (40) @(posedge clk_sys);
    run_dl_frame("CLCW_ACK_8", 8'h82);

    cfg_mod_mode  = 2'd0; // BPSK
    cfg_line_code = 2'd1; // NRZ-M (soft min-sum differential LLR)
    repeat (60) @(posedge clk_sys);
    run_ul_frame("T9_UL_LDPC_BPSK_NRZM", 8'h91);
    cfg_line_code = 2'd0;
    repeat (40) @(posedge clk_sys);
    run_dl_frame("CLCW_ACK_9", 8'h92);

    cfg_ul_fec_ovr = 2'd1; // BCH(63,56) backward compat
    cfg_mod_mode   = 2'd0;
    cfg_line_code  = 2'd0;
    repeat (60) @(posedge clk_sys);
    run_ul_frame("T10_UL_BCH_COMPAT", 8'hA1);

    $display("======================================================================");
    $display("[TB_DL_CONCAT_VERIFY] ALL 12 END-TO-END SOC DL+UL TESTS PASSED!");
    $display("======================================================================");
    $finish;
  end

endmodule
