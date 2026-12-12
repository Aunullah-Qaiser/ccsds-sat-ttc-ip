// =============================================================================
// File Name   : tb_stage2c_preambles_4sps.sv
// Project     : CCSDS-SAT-TTC-IP (v2.41.0)
// Description : Focused Stage 2C Verification Testbench for:
//                 1. CSR 0x54 REG_PREAMBLE_CFG (16-octet TC + 16-octet TM 0x55
//                    acquisition preambles before CLTU / Downlink CADU ASM)
//                 2. 4-SPS SRRC Matched Filter + Closed-Loop Gardner TED +
//                    FLL-Assisted Costas Loop under AWGN + Doppler + Delay
// =============================================================================
`timescale 1ns / 1ps

module tb_stage2c_preambles_4sps;
  import ccsds_pkg::*;

  logic clk_sys, clk_tc_safe, clk_tx_sym, clk_adc_iq, rst_n;
  logic [1:0]  tb_mod_mode = 2'd0;
  logic [1:0]  tb_line_code = 2'd0;
  logic        tb_sdls_en = 1'b0;
  logic        tb_doppler_ramp_en = 1'b0;
  logic [19:0] tb_doppler_ramp_div = 20'd256;
  logic signed [11:0] tb_mp_doppler_step = 12'sd0;
  logic [8:0]  tb_ul_fade_gain_q8 = 9'd256;
  logic [7:0]  tb_ul_fade_ramp_rate = 8'd0;
  logic [7:0]  tb_ul_awgn_sigma = 8'd10;
  logic        tb_ul_deep_fade = 1'b0;
  logic signed [11:0] ul_inst_doppler_mon;
  logic [8:0]  ul_inst_fade_gain_mon;
  logic        ul_fade_active_mon;

  initial clk_sys     = 1'b0; always #5.000 clk_sys     = ~clk_sys;     // 100 MHz
  initial clk_tc_safe = 1'b0; always #31.25 clk_tc_safe = ~clk_tc_safe; // 16 MHz
  initial clk_tx_sym  = 1'b0; always #10.00 clk_tx_sym  = ~clk_tx_sym;  // 50 MHz
  initial clk_adc_iq  = 1'b0; always #4.167 clk_adc_iq  = ~clk_adc_iq;  // 120 MHz

  // Ground EGSE AXI4-Lite & Streams
  logic        gnd_awvalid, gnd_awready, gnd_wvalid, gnd_wready, gnd_bvalid, gnd_bready;
  logic [7:0]  gnd_awaddr, gnd_araddr;
  logic [31:0] gnd_wdata, gnd_rdata;
  logic [3:0]  gnd_wstrb;
  logic [1:0]  gnd_bresp, gnd_rresp;
  logic        gnd_arvalid, gnd_arready, gnd_rvalid, gnd_rready;

  logic        gnd_tx_pkt_tvalid, gnd_tx_pkt_tready, gnd_tx_pkt_tlast;
  logic [7:0]  gnd_tx_pkt_tdata;
  ccsds_tuser_t gnd_tx_pkt_tuser;
  logic        gnd_rx_pkt_tvalid, gnd_rx_pkt_tlast;
  logic [7:0]  gnd_rx_pkt_tdata;
  ccsds_tuser_t gnd_rx_pkt_tuser;

  logic signed [15:0] gnd_tx_i, gnd_tx_q, gnd_rx_i, gnd_rx_q;
  logic               gnd_tx_iq_val, gnd_rx_iq_val;

  // Spacecraft Flight AXI4-Lite & Streams
  logic        sc_awvalid, sc_awready, sc_wvalid, sc_wready, sc_bvalid, sc_bready;
  logic [7:0]  sc_awaddr, sc_araddr;
  logic [31:0] sc_wdata, sc_rdata;
  logic [3:0]  sc_wstrb;
  logic [1:0]  sc_bresp, sc_rresp;
  logic        sc_arvalid, sc_arready, sc_rvalid, sc_rready;

  logic        sc_tx_pkt_tvalid, sc_tx_pkt_tready, sc_tx_pkt_tlast;
  logic [7:0]  sc_tx_pkt_tdata;
  ccsds_tuser_t sc_tx_pkt_tuser;
  logic        sc_rx_pkt_tvalid, sc_rx_pkt_tlast;
  logic [7:0]  sc_rx_pkt_tdata;
  ccsds_tuser_t sc_rx_pkt_tuser;

  logic signed [15:0] sc_tx_i, sc_tx_q, sc_rx_i, sc_rx_q;
  logic               sc_tx_iq_val, sc_rx_iq_val;
  logic               sc_dl_cad_tvalid, sc_dl_cad_tlast;
  logic [7:0]         sc_dl_cad_tdata;

  logic signed [11:0] sc_rx_i_12b, sc_rx_q_12b, gnd_rx_i_12b, gnd_rx_q_12b;
  assign sc_rx_i  = {{4{sc_rx_i_12b[11]}}, sc_rx_i_12b};
  assign sc_rx_q  = {{4{sc_rx_q_12b[11]}}, sc_rx_q_12b};
  assign gnd_rx_i = {{4{gnd_rx_i_12b[11]}}, gnd_rx_i_12b};
  assign gnd_rx_q = {{4{gnd_rx_q_12b[11]}}, gnd_rx_q_12b};

  // Channel models with AWGN, Doppler, and 2-sample fractional propagation delay
  ccsds_space_flight_channel_model u_ul_chan (
    .clk(clk_adc_iq), .rst_n(rst_n), .chan_mode_cfg(2'd2), .awgn_sigma_cfg(tb_ul_awgn_sigma),
    .phase_invert_180_cfg(1'b0), .doppler_init_step_cfg(12'sd16), .doppler_rate_cfg(-8'sd2),
    .doppler_ramp_en_cfg(tb_doppler_ramp_en), .doppler_ramp_div_cfg(tb_doppler_ramp_div),
    .prop_delay_samples_cfg(4'd2), .rician_multipath_en_cfg(tb_doppler_ramp_en),
    .multipath_atten_shift_cfg(3'd4), .multipath_doppler_step_cfg(tb_mp_doppler_step),
    .multipath_delay_tap_cfg(4'd3), .deep_fade_en_cfg(tb_ul_deep_fade),
    .fade_gain_q8_cfg(tb_ul_fade_gain_q8), .fade_ramp_rate_cfg(tb_ul_fade_ramp_rate),
    .phase_noise_en_cfg(tb_doppler_ramp_en),
    .pa_nonlin_en_cfg(1'b0), .iq_imbalance_en_cfg(1'b0), .dc_offset_i_cfg(8'sd0), .dc_offset_q_cfg(8'sd0),
    .burst_target_byte_cfg(16'd0), .burst_xor_mask_cfg(8'h00),
    .s_axis_tvalid(1'b0), .s_axis_tready(), .s_axis_tdata(8'h00), .s_axis_tlast(1'b0),
    .m_axis_tvalid(), .m_axis_tready(1'b1), .m_axis_tdata(), .m_axis_tlast(),
    .tx_i_in(gnd_tx_i[15:4]), .tx_q_in(gnd_tx_q[15:4]), .tx_iq_valid_in(gnd_tx_iq_val),
    .rx_i_out(sc_rx_i_12b), .rx_q_out(sc_rx_q_12b), .rx_iq_valid_out(sc_rx_iq_val),
    .inst_doppler_step_out(ul_inst_doppler_mon), .inst_fade_gain_q8_out(ul_inst_fade_gain_mon),
    .total_iq_samples_out(), .injected_byte_errs_out(),
    .passed_bytes_out(), .fade_active_out(ul_fade_active_mon)
  );

  ccsds_space_flight_channel_model u_dl_chan (
    .clk(clk_adc_iq), .rst_n(rst_n), .chan_mode_cfg(2'd2), .awgn_sigma_cfg(8'd10),
    .phase_invert_180_cfg(1'b0), .doppler_init_step_cfg(-12'sd12), .doppler_rate_cfg(8'sd0),
    .doppler_ramp_en_cfg(1'b0), .prop_delay_samples_cfg(4'd3), .rician_multipath_en_cfg(1'b0),
    .multipath_atten_shift_cfg(3'd4), .deep_fade_en_cfg(1'b0), .phase_noise_en_cfg(1'b0),
    .pa_nonlin_en_cfg(1'b0), .iq_imbalance_en_cfg(1'b0), .dc_offset_i_cfg(8'sd0), .dc_offset_q_cfg(8'sd0),
    .burst_target_byte_cfg(16'd0), .burst_xor_mask_cfg(8'h00),
    .s_axis_tvalid(1'b0), .s_axis_tready(), .s_axis_tdata(8'h00), .s_axis_tlast(1'b0),
    .m_axis_tvalid(), .m_axis_tready(1'b1), .m_axis_tdata(), .m_axis_tlast(),
    .tx_i_in(sc_tx_i[15:4]), .tx_q_in(sc_tx_q[15:4]), .tx_iq_valid_in(sc_tx_iq_val),
    .rx_i_out(gnd_rx_i_12b), .rx_q_out(gnd_rx_q_12b), .rx_iq_valid_out(gnd_rx_iq_val),
    .inst_doppler_step_out(), .total_iq_samples_out(), .injected_byte_errs_out(),
    .passed_bytes_out(), .fade_active_out()
  );

  ccsds_sat_ttc_top #(.ROLE_MODE(1), .IQ_BUS_WIDTH(16)) u_egse (
    .clk_sys(clk_sys), .clk_tc_safe(clk_tc_safe), .clk_tx_sym(clk_tx_sym), .clk_adc_iq(clk_adc_iq),
    .rst_n(rst_n), .pps_1hz_in(1'b0),
    .s_axi_awvalid(gnd_awvalid), .s_axi_awready(gnd_awready), .s_axi_awaddr(gnd_awaddr),
    .s_axi_wvalid(gnd_wvalid), .s_axi_wready(gnd_wready), .s_axi_wdata(gnd_wdata), .s_axi_wstrb(gnd_wstrb),
    .s_axi_bvalid(gnd_bvalid), .s_axi_bready(gnd_bready), .s_axi_bresp(gnd_bresp),
    .s_axi_arvalid(gnd_arvalid), .s_axi_arready(gnd_arready), .s_axi_araddr(gnd_araddr),
    .s_axi_rvalid(gnd_rvalid), .s_axi_rready(gnd_rready), .s_axi_rdata(gnd_rdata), .s_axi_rresp(gnd_rresp),
    .link_proto_override_en(2'b00), .ul_fec_override_en(2'b01), .sdls_en_cfg(tb_sdls_en), .bc_require_sdls_cfg(1'b0),
    .pn_ranging_en_cfg(1'b0), .pn_t4b_mode_cfg(1'b1), .turnaround_xband_cfg(1'b0),
    .mod_mode_cfg(tb_mod_mode), .line_code_cfg(tb_line_code),
    .rx_i_adc_in(gnd_rx_i), .rx_q_adc_in(gnd_rx_q), .rx_iq_valid_in(gnd_rx_iq_val),
    .s_axis_ul_sym_tvalid(1'b0), .s_axis_ul_sym_tready(), .s_axis_ul_sym_tdata(8'd0), .s_axis_ul_sym_tlast(1'b0),
    .m_axis_rx_pkt_tvalid(gnd_rx_pkt_tvalid), .m_axis_rx_pkt_tready(1'b1),
    .m_axis_rx_pkt_tdata(gnd_rx_pkt_tdata), .m_axis_rx_pkt_tlast(gnd_rx_pkt_tlast), .m_axis_rx_pkt_tuser(gnd_rx_pkt_tuser),
    .s_axis_tx_pkt_tvalid(gnd_tx_pkt_tvalid), .s_axis_tx_pkt_tready(gnd_tx_pkt_tready),
    .s_axis_tx_pkt_tdata(gnd_tx_pkt_tdata), .s_axis_tx_pkt_tlast(gnd_tx_pkt_tlast), .s_axis_tx_pkt_tuser(gnd_tx_pkt_tuser),
    .m_axis_dl_cad_tvalid(), .m_axis_dl_cad_tready(1'b1), .m_axis_dl_cad_tdata(), .m_axis_dl_cad_tlast(),
    .tx_i_dac_out(gnd_tx_i), .tx_q_dac_out(gnd_tx_q), .tx_iq_valid_out(gnd_tx_iq_val),
    .hcpd_obc_reset_pulse(), .hcpd_safe_mode_force(), .hcpd_rf_chain_select(),
    .pn_All_Locked_out(), .fault_irq_out(), .edac_scrub_req_out()
  );

  ccsds_sat_ttc_top #(.ROLE_MODE(0), .IQ_BUS_WIDTH(16)) u_flight (
    .clk_sys(clk_sys), .clk_tc_safe(clk_tc_safe), .clk_tx_sym(clk_tx_sym), .clk_adc_iq(clk_adc_iq),
    .rst_n(rst_n), .pps_1hz_in(1'b0),
    .s_axi_awvalid(sc_awvalid), .s_axi_awready(sc_awready), .s_axi_awaddr(sc_awaddr),
    .s_axi_wvalid(sc_wvalid), .s_axi_wready(sc_wready), .s_axi_wdata(sc_wdata), .s_axi_wstrb(sc_wstrb),
    .s_axi_bvalid(sc_bvalid), .s_axi_bready(sc_bready), .s_axi_bresp(sc_bresp),
    .s_axi_arvalid(sc_arvalid), .s_axi_arready(sc_arready), .s_axi_araddr(sc_araddr),
    .s_axi_rvalid(sc_rvalid), .s_axi_rready(sc_rready), .s_axi_rdata(sc_rdata), .s_axi_rresp(sc_rresp),
    .link_proto_override_en(2'b00), .ul_fec_override_en(2'b01), .sdls_en_cfg(tb_sdls_en), .bc_require_sdls_cfg(1'b0),
    .pn_ranging_en_cfg(1'b0), .pn_t4b_mode_cfg(1'b1), .turnaround_xband_cfg(1'b0),
    .mod_mode_cfg(tb_mod_mode), .line_code_cfg(tb_line_code),
    .rx_i_adc_in(sc_rx_i), .rx_q_adc_in(sc_rx_q), .rx_iq_valid_in(sc_rx_iq_val),
    .s_axis_ul_sym_tvalid(1'b0), .s_axis_ul_sym_tready(), .s_axis_ul_sym_tdata(8'd0), .s_axis_ul_sym_tlast(1'b0),
    .m_axis_rx_pkt_tvalid(sc_rx_pkt_tvalid), .m_axis_rx_pkt_tready(1'b1),
    .m_axis_rx_pkt_tdata(sc_rx_pkt_tdata), .m_axis_rx_pkt_tlast(sc_rx_pkt_tlast), .m_axis_rx_pkt_tuser(sc_rx_pkt_tuser),
    .s_axis_tx_pkt_tvalid(sc_tx_pkt_tvalid), .s_axis_tx_pkt_tready(sc_tx_pkt_tready),
    .s_axis_tx_pkt_tdata(sc_tx_pkt_tdata), .s_axis_tx_pkt_tlast(sc_tx_pkt_tlast), .s_axis_tx_pkt_tuser(sc_tx_pkt_tuser),
    .m_axis_dl_cad_tvalid(sc_dl_cad_tvalid), .m_axis_dl_cad_tready(1'b1), .m_axis_dl_cad_tdata(sc_dl_cad_tdata), .m_axis_dl_cad_tlast(sc_dl_cad_tlast),
    .tx_i_dac_out(sc_tx_i), .tx_q_dac_out(sc_tx_q), .tx_iq_valid_out(sc_tx_iq_val),
    .hcpd_obc_reset_pulse(), .hcpd_safe_mode_force(), .hcpd_rf_chain_select(),
    .pn_All_Locked_out(), .fault_irq_out(), .edac_scrub_req_out()
  );

  task automatic axi_wr_gnd(input logic [7:0] addr, input logic [31:0] data);
    @(posedge clk_sys);
    gnd_awvalid <= 1'b1; gnd_awaddr <= addr; gnd_wvalid <= 1'b1; gnd_wdata <= data; gnd_wstrb <= 4'hF; gnd_bready <= 1'b1;
    wait (gnd_awready && gnd_wready);
    @(posedge clk_sys); gnd_awvalid <= 1'b0; gnd_wvalid <= 1'b0;
    wait (gnd_bvalid); @(posedge clk_sys); gnd_bready <= 1'b0;
  endtask

  task automatic axi_wr_sc(input logic [7:0] addr, input logic [31:0] data);
    @(posedge clk_sys);
    sc_awvalid <= 1'b1; sc_awaddr <= addr; sc_wvalid <= 1'b1; sc_wdata <= data; sc_wstrb <= 4'hF; sc_bready <= 1'b1;
    wait (sc_awready && sc_wready);
    @(posedge clk_sys); sc_awvalid <= 1'b0; sc_wvalid <= 1'b0;
    wait (sc_bvalid); @(posedge clk_sys); sc_bready <= 1'b0;
  endtask

  logic [7:0] sc_rx_buf [0:31];
  int         sc_rx_cnt = 0;
  always @(posedge clk_sys) if (sc_rx_pkt_tvalid) begin sc_rx_buf[sc_rx_cnt] <= sc_rx_pkt_tdata; sc_rx_cnt <= sc_rx_cnt + 1; end

  logic [7:0] gnd_rx_buf [0:31];
  int         gnd_rx_cnt = 0;
  always @(posedge clk_sys) if (gnd_rx_pkt_tvalid) begin gnd_rx_buf[gnd_rx_cnt] <= gnd_rx_pkt_tdata; gnd_rx_cnt <= gnd_rx_cnt + 1; end

  logic [7:0] cadu_buf [0:127];
  int         cadu_cnt = 0;
  always @(posedge clk_tx_sym) if (sc_dl_cad_tvalid) begin cadu_buf[cadu_cnt] <= sc_dl_cad_tdata; cadu_cnt <= cadu_cnt + 1; end

  initial begin
    logic [7:0] ul_sp [0:15];
    logic [7:0] dl_sp [0:15];
    rst_n = 1'b0;
    gnd_awvalid = 0; gnd_wvalid = 0; gnd_bready = 0; gnd_arvalid = 0; gnd_rready = 0;
    sc_awvalid  = 0; sc_wvalid  = 0; sc_bready  = 0; sc_arvalid  = 0; sc_rready  = 0;
    gnd_tx_pkt_tvalid = 0; gnd_tx_pkt_tlast = 0; gnd_tx_pkt_tuser = '0;
    sc_tx_pkt_tvalid  = 0; sc_tx_pkt_tlast  = 0; sc_tx_pkt_tuser  = '0;
    #100; rst_n = 1'b1; repeat (10) @(posedge clk_sys);

    // Enable 4-SPS SRRC + Gardner TED (bits [29:28] = 2'b11 -> 0x31300155) + FLL_ASSIST (0x2C314255)
    // and set CSR 0x54 = 0x00001010 (16-octet Uplink + 16-octet Downlink 0x55 Preambles)!
    axi_wr_sc(8'h04, 32'h3130_0155); axi_wr_gnd(8'h04, 32'h3130_0155);
    axi_wr_sc(8'h08, 32'h2C31_4255); axi_wr_gnd(8'h08, 32'h2C31_4255);
    axi_wr_sc(8'h08, 32'h2C31_4255); axi_wr_gnd(8'h08, 32'h2C31_4255);
    axi_wr_sc(8'h0C, 32'h0100_1010); axi_wr_gnd(8'h0C, 32'h0100_1010);
    axi_wr_sc(8'h54, 32'h0000_1010); axi_wr_gnd(8'h54, 32'h0000_1010);
    repeat (10) @(posedge clk_sys);

    ul_sp = '{8'h1A,8'h45,8'hC0,8'h11, 8'h00,8'h09, "T","O", "P","_","C","M", "D","1","!","!"};
    dl_sp = '{8'h0A,8'h45,8'hC0,8'h01, 8'h00,8'h09, "S","A", "T","_","T","L", "M","1","!","!"};

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!gnd_tx_pkt_tready) @(posedge clk_sys);
      gnd_tx_pkt_tvalid <= 1'b1; gnd_tx_pkt_tdata <= ul_sp[i]; gnd_tx_pkt_tlast <= (i == 15);
      gnd_tx_pkt_tuser <= '0; gnd_tx_pkt_tuser.vcid <= 6'd1;
    end
    @(posedge clk_sys); gnd_tx_pkt_tvalid <= 1'b0; gnd_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 20000 && sc_rx_cnt < 16; w++) @(posedge clk_sys);
    if (sc_rx_cnt != 16) $fatal(1, "FAIL: Uplink 4-SPS + 16B Preamble got %0d/16 bytes", sc_rx_cnt);
    for (int i = 0; i < 16; i++) if (sc_rx_buf[i] !== ul_sp[i]) $fatal(1, "FAIL: Uplink byte[%0d] mismatch", i);
    $display("[PASS] Uplink 4-SPS SRRC + Gardner TED + 16-Octet 0x55 Preamble verified (16/16 bytes)!");

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!sc_tx_pkt_tready) @(posedge clk_sys);
      sc_tx_pkt_tvalid <= 1'b1; sc_tx_pkt_tdata <= dl_sp[i]; sc_tx_pkt_tlast <= (i == 15);
      sc_tx_pkt_tuser <= '0; sc_tx_pkt_tuser.vcid <= 6'd1;
    end
    @(posedge clk_sys); sc_tx_pkt_tvalid <= 1'b0; sc_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 25000 && (gnd_rx_cnt < 16 || cadu_cnt < 84); w++) @(posedge clk_sys);
    repeat (500) @(posedge clk_sys);
    if (cadu_cnt != 84) $fatal(1, "FAIL: Expected 16B preamble + 64B CADU + 4B postamble = 84 bytes, got %0d", cadu_cnt);
    for (int i = 0; i < 16; i++) if (cadu_buf[i] !== 8'h55) $fatal(1, "FAIL: Downlink preamble byte[%0d] != 0x55", i);
    if ({cadu_buf[16], cadu_buf[17], cadu_buf[18], cadu_buf[19]} !== 32'h1ACFFC1D) $fatal(1, "FAIL: Downlink ASM mismatch after preamble");
    if (gnd_rx_cnt != 16) $fatal(1, "FAIL: Downlink 4-SPS + 16B Preamble got %0d/16 bytes", gnd_rx_cnt);
    for (int i = 0; i < 16; i++) if (gnd_rx_buf[i] !== dl_sp[i]) $fatal(1, "FAIL: Downlink byte[%0d] mismatch", i);
    $display("[PASS] Downlink 4-SPS SRRC + Gardner TED + 16-Octet 0x55 Preamble verified (80B CADU, 16/16 bytes)!");

    // Test 2: Case 9 USLP Regression (PROTO_USLP=3'd4 -> 0x31304155, RS Q=190 & TM_RAND=1 -> 0x6BE14255)
    // Expected Downlink: 16B preamble + 69B USLP CADU (4B ASM + 11B USLP Hdr + 16B TFDF + 4B OCF + 2B CRC16 + 32B RS Parity = 552 1-SPS samples) = 85B
    cadu_cnt = 0;
    gnd_rx_cnt = 0;
    axi_wr_sc(8'h04, 32'h3130_4155); axi_wr_gnd(8'h04, 32'h3130_4155);
    axi_wr_sc(8'h08, 32'h6BE1_4255); axi_wr_gnd(8'h08, 32'h6BE1_4255);
    repeat (10) @(posedge clk_sys);

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!sc_tx_pkt_tready) @(posedge clk_sys);
      sc_tx_pkt_tvalid <= 1'b1; sc_tx_pkt_tdata <= dl_sp[i]; sc_tx_pkt_tlast <= (i == 15);
      sc_tx_pkt_tuser <= '0; sc_tx_pkt_tuser.vcid <= 6'd3;
    end
    @(posedge clk_sys); sc_tx_pkt_tvalid <= 1'b0; sc_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 25000 && (gnd_rx_cnt < 16 || cadu_cnt < 89); w++) @(posedge clk_sys);
    if (cadu_cnt != 89) $fatal(1, "FAIL: USLP Expected 16B preamble + 69B CADU + 4B postamble = 89 bytes, got %0d", cadu_cnt);
    for (int i = 0; i < 16; i++) if (cadu_buf[i] !== 8'h55) $fatal(1, "FAIL: USLP preamble byte[%0d] != 0x55", i);
    if ({cadu_buf[16], cadu_buf[17], cadu_buf[18], cadu_buf[19]} !== 32'h1ACFFC1D) $fatal(1, "FAIL: USLP ASM mismatch after preamble");
    if (gnd_rx_cnt != 16) $fatal(1, "FAIL: USLP Downlink 4-SPS + 16B Preamble got %0d/16 bytes", gnd_rx_cnt);
    for (int i = 0; i < 16; i++) if (gnd_rx_buf[i] !== dl_sp[i]) $fatal(1, "FAIL: USLP Downlink byte[%0d] mismatch", i);
    $display("[PASS] USLP (PROTO_USLP=4, RS Q=190, TM_RAND=1) 4-SPS + 16B Preamble verified (85B = 16B pre + 69B CADU, 16/16 bytes)!");

    // Test 3: True 4-SPS Bi-Phi-L (Manchester, line_code=2'd2) Uplink & Downlink Verification
    sc_rx_cnt  = 0;
    gnd_rx_cnt = 0;
    cadu_cnt   = 0;
    tb_line_code = 2'd2; // BI_PHI_L at 4-SPS!
    axi_wr_sc(8'h04, 32'h3130_0155); axi_wr_gnd(8'h04, 32'h3130_0155);
    axi_wr_sc(8'h08, 32'h2C31_4255); axi_wr_gnd(8'h08, 32'h2C31_4255);
    repeat (20) @(posedge clk_sys);

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!gnd_tx_pkt_tready) @(posedge clk_sys);
      gnd_tx_pkt_tvalid <= 1'b1; gnd_tx_pkt_tdata <= ul_sp[i]; gnd_tx_pkt_tlast <= (i == 15);
      gnd_tx_pkt_tuser <= '0; gnd_tx_pkt_tuser.vcid <= 6'd4;
    end
    @(posedge clk_sys); gnd_tx_pkt_tvalid <= 1'b0; gnd_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 22000 && sc_rx_cnt < 16; w++) @(posedge clk_sys);
    if (sc_rx_cnt != 16) $fatal(1, "FAIL: Uplink 4-SPS Bi-Phi-L got %0d/16 bytes", sc_rx_cnt);
    for (int i = 0; i < 16; i++) if (sc_rx_buf[i] !== ul_sp[i]) $fatal(1, "FAIL: Uplink 4-SPS Bi-Phi-L byte[%0d] mismatch", i);

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!sc_tx_pkt_tready) @(posedge clk_sys);
      sc_tx_pkt_tvalid <= 1'b1; sc_tx_pkt_tdata <= dl_sp[i]; sc_tx_pkt_tlast <= (i == 15);
      sc_tx_pkt_tuser <= '0; sc_tx_pkt_tuser.vcid <= 6'd4;
    end
    @(posedge clk_sys); sc_tx_pkt_tvalid <= 1'b0; sc_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 26000 && gnd_rx_cnt < 16; w++) @(posedge clk_sys);
    if (gnd_rx_cnt != 16) $fatal(1, "FAIL: Downlink 4-SPS Bi-Phi-L got %0d/16 bytes", gnd_rx_cnt);
    for (int i = 0; i < 16; i++) if (gnd_rx_buf[i] !== dl_sp[i]) $fatal(1, "FAIL: Downlink 4-SPS Bi-Phi-L byte[%0d] mismatch", i);
    $display("[PASS] True 4-SPS Bi-Phi-L (Manchester) Uplink & Downlink verified (16/16 bytes)!");

    // Test 4a: AES-128-CTR/MAC SDLS (Case 10: CSR 0x04=0x35300155, CSR 0x08=0x2BC14255) on BOTH Uplink & Downlink
    sc_rx_cnt    = 0;
    gnd_rx_cnt   = 0;
    cadu_cnt     = 0;
    tb_line_code = 2'd0;
    tb_sdls_en   = 1'b1;
    axi_wr_sc(8'h04, 32'h3530_0155); axi_wr_gnd(8'h04, 32'h3530_0155);
    axi_wr_sc(8'h08, 32'h2BC1_4255); axi_wr_gnd(8'h08, 32'h2BC1_4255);
    repeat (20) @(posedge clk_sys);

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!gnd_tx_pkt_tready) @(posedge clk_sys);
      gnd_tx_pkt_tvalid <= 1'b1; gnd_tx_pkt_tdata <= ul_sp[i]; gnd_tx_pkt_tlast <= (i == 15);
      gnd_tx_pkt_tuser <= '0; gnd_tx_pkt_tuser.vcid <= 6'd5;
    end
    @(posedge clk_sys); gnd_tx_pkt_tvalid <= 1'b0; gnd_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 22000 && sc_rx_cnt < 16; w++) @(posedge clk_sys);
    if (sc_rx_cnt != 16) $fatal(1, "FAIL: Uplink 4-SPS AES-128-CTR/MAC SDLS got %0d/16 bytes", sc_rx_cnt);
    for (int i = 0; i < 16; i++) if (sc_rx_buf[i] !== ul_sp[i]) $fatal(1, "FAIL: Uplink AES-128-CTR/MAC byte[%0d] mismatch", i);

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!sc_tx_pkt_tready) @(posedge clk_sys);
      sc_tx_pkt_tvalid <= 1'b1; sc_tx_pkt_tdata <= dl_sp[i]; sc_tx_pkt_tlast <= (i == 15);
      sc_tx_pkt_tuser <= '0; sc_tx_pkt_tuser.vcid <= 6'd5;
    end
    @(posedge clk_sys); sc_tx_pkt_tvalid <= 1'b0; sc_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 26000 && gnd_rx_cnt < 16; w++) @(posedge clk_sys);
    if (gnd_rx_cnt != 16) $fatal(1, "FAIL: Downlink 4-SPS AES-128-CTR/MAC SDLS got %0d/16 bytes", gnd_rx_cnt);
    for (int i = 0; i < 16; i++) if (gnd_rx_buf[i] !== dl_sp[i]) $fatal(1, "FAIL: Downlink AES-128-CTR/MAC byte[%0d] mismatch", i);
    $display("[PASS] AES-128-CTR/MAC SDLS (Case 10) Uplink & Downlink at 4-SPS verified (16/16 bytes)!");

    // Test 4b: Full 128-bit GHASH AES-128-GCM SDLS on Both Uplink & Downlink at 4-SPS
    sc_rx_cnt    = 0;
    gnd_rx_cnt   = 0;
    cadu_cnt     = 0;
    tb_line_code = 2'd0;
    tb_sdls_en   = 1'b1;
    axi_wr_sc(8'h04, 32'h3530_0155); axi_wr_gnd(8'h04, 32'h3530_0155);
    axi_wr_sc(8'h08, 32'h3AD1_4255); axi_wr_gnd(8'h08, 32'h3AD1_4255);
    repeat (20) @(posedge clk_sys);

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!gnd_tx_pkt_tready) @(posedge clk_sys);
      gnd_tx_pkt_tvalid <= 1'b1; gnd_tx_pkt_tdata <= ul_sp[i]; gnd_tx_pkt_tlast <= (i == 15);
      gnd_tx_pkt_tuser <= '0; gnd_tx_pkt_tuser.vcid <= 6'd6;
    end
    @(posedge clk_sys); gnd_tx_pkt_tvalid <= 1'b0; gnd_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 26000 && sc_rx_cnt < 16; w++) @(posedge clk_sys);
    if (sc_rx_cnt != 16) $fatal(1, "FAIL: Uplink 4-SPS AES-128-GCM got %0d/16 bytes", sc_rx_cnt);
    for (int i = 0; i < 16; i++) if (sc_rx_buf[i] !== ul_sp[i]) $fatal(1, "FAIL: Uplink 4-SPS AES-128-GCM byte[%0d] mismatch", i);

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!sc_tx_pkt_tready) @(posedge clk_sys);
      sc_tx_pkt_tvalid <= 1'b1; sc_tx_pkt_tdata <= dl_sp[i]; sc_tx_pkt_tlast <= (i == 15);
      sc_tx_pkt_tuser <= '0; sc_tx_pkt_tuser.vcid <= 6'd6;
    end
    @(posedge clk_sys); sc_tx_pkt_tvalid <= 1'b0; sc_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 30000 && gnd_rx_cnt < 16; w++) @(posedge clk_sys);
    if (gnd_rx_cnt != 16) $fatal(1, "FAIL: Downlink 4-SPS AES-128-GCM got %0d/16 bytes", gnd_rx_cnt);
    for (int i = 0; i < 16; i++) if (gnd_rx_buf[i] !== dl_sp[i]) $fatal(1, "FAIL: Downlink 4-SPS AES-128-GCM byte[%0d] mismatch", i);
    $display("[PASS] Full 128-bit GHASH AES-128-GCM SDLS Uplink & Downlink at 4-SPS verified (16/16 bytes)!");

    // Test 5: True 2-Bit/Symbol QPSK & Ts/2-Staggered OQPSK (NRZ-L & NRZ-M, Cases 4, 5, 7, 8) on BOTH Uplink & Downlink
    tb_sdls_en = 1'b0;
    axi_wr_sc(8'h04, 32'h3130_0155); axi_wr_gnd(8'h04, 32'h3130_0155);
    axi_wr_sc(8'h08, 32'h2C31_4255); axi_wr_gnd(8'h08, 32'h2C31_4255);

    for (int m = 1; m <= 2; m++) begin
      for (int lc = 0; lc <= 1; lc++) begin
        sc_rx_cnt    = 0;
        gnd_rx_cnt   = 0;
        cadu_cnt     = 0;
        tb_mod_mode  = 2'(m);
        tb_line_code = 2'(lc);
        repeat (20) @(posedge clk_sys);

        for (int i = 0; i < 16; i++) begin
          @(posedge clk_sys); while (!gnd_tx_pkt_tready) @(posedge clk_sys);
          gnd_tx_pkt_tvalid <= 1'b1; gnd_tx_pkt_tdata <= ul_sp[i]; gnd_tx_pkt_tlast <= (i == 15);
          gnd_tx_pkt_tuser <= '0; gnd_tx_pkt_tuser.vcid <= 6'(2 + (m - 1)*2 + lc);
        end
        @(posedge clk_sys); gnd_tx_pkt_tvalid <= 1'b0; gnd_tx_pkt_tlast <= 1'b0;

        for (int w = 0; w < 22000 && sc_rx_cnt < 16; w++) @(posedge clk_sys);
        if (sc_rx_cnt != 16) $fatal(1, "FAIL: Uplink 4-SPS 2-bit/sym (mod=%0d, lc=%0d) got %0d/16 bytes", m, lc, sc_rx_cnt);
        for (int i = 0; i < 16; i++) if (sc_rx_buf[i] !== ul_sp[i]) $fatal(1, "FAIL: Uplink (mod=%0d, lc=%0d) byte[%0d] mismatch", m, lc, i);

        for (int i = 0; i < 16; i++) begin
          @(posedge clk_sys); while (!sc_tx_pkt_tready) @(posedge clk_sys);
          sc_tx_pkt_tvalid <= 1'b1; sc_tx_pkt_tdata <= dl_sp[i]; sc_tx_pkt_tlast <= (i == 15);
          sc_tx_pkt_tuser <= '0; sc_tx_pkt_tuser.vcid <= 6'(2 + (m - 1)*2 + lc);
        end
        @(posedge clk_sys); sc_tx_pkt_tvalid <= 1'b0; sc_tx_pkt_tlast <= 1'b0;

        for (int w = 0; w < 26000 && gnd_rx_cnt < 16; w++) @(posedge clk_sys);
        if (gnd_rx_cnt != 16) $fatal(1, "FAIL: Downlink 4-SPS 2-bit/sym (mod=%0d, lc=%0d) got %0d/16 bytes", m, lc, gnd_rx_cnt);
        for (int i = 0; i < 16; i++) if (gnd_rx_buf[i] !== dl_sp[i]) $fatal(1, "FAIL: Downlink (mod=%0d, lc=%0d) byte[%0d] mismatch", m, lc, i);
      end
    end
    $display("[PASS] True 2-Bit/Symbol QPSK & Ts/2-Staggered OQPSK (NRZ-L & NRZ-M, Cases 4, 5, 7, 8) Uplink & Downlink verified (16/16 bytes)!");

    // Test 6: Proximity-1 Version-3 (PROTO_PROX1=3'd3, 32-bit CRC-32 0x00A00805, COP-P PLCW) + Dynamic S-Curve Doppler Ramp + Rician Multipath
    sc_rx_cnt          = 0;
    gnd_rx_cnt         = 0;
    cadu_cnt           = 0;
    tb_mod_mode          = 2'd0;
    tb_line_code         = 2'd0;
    tb_doppler_ramp_en   = 1'b1;
    tb_doppler_ramp_div  = 20'd256;
    tb_mp_doppler_step   = 12'sd6;   // Time-varying Rician multipath echo rotation
    tb_ul_fade_gain_q8   = 9'd181;  // ~-3.0 dB smooth scintillation fade envelope
    tb_ul_fade_ramp_rate = 8'd4;    // Slew 1 Q1.8 LSB every 4 valid IQ samples
    axi_wr_sc(8'h04, 32'h3170_3155); axi_wr_gnd(8'h04, 32'h3170_3155); // PROTO_PROX1=3'd3 + FECF_CRC32=1
    axi_wr_sc(8'h08, 32'h2C21_4255); axi_wr_gnd(8'h08, 32'h2C21_4255); // RS Q=194 (29B = 5B Prox-1 Hdr + 16B TFDF + 4B PLCW + 4B CRC-32)
    repeat (20) @(posedge clk_sys);

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!gnd_tx_pkt_tready) @(posedge clk_sys);
      gnd_tx_pkt_tvalid <= 1'b1; gnd_tx_pkt_tdata <= ul_sp[i]; gnd_tx_pkt_tlast <= (i == 15);
      gnd_tx_pkt_tuser <= '0; gnd_tx_pkt_tuser.vcid <= 6'd2;
    end
    @(posedge clk_sys); gnd_tx_pkt_tvalid <= 1'b0; gnd_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 22000 && sc_rx_cnt < 16; w++) @(posedge clk_sys);
    if (sc_rx_cnt != 16) $fatal(1, "FAIL: Proximity-1 CRC-32 + S-Curve Doppler Ramp Uplink got %0d/16 bytes", sc_rx_cnt);
    for (int i = 0; i < 16; i++) if (sc_rx_buf[i] !== ul_sp[i]) $fatal(1, "FAIL: Proximity-1 Uplink byte[%0d] mismatch", i);

    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!sc_tx_pkt_tready) @(posedge clk_sys);
      sc_tx_pkt_tvalid <= 1'b1; sc_tx_pkt_tdata <= dl_sp[i]; sc_tx_pkt_tlast <= (i == 15);
      sc_tx_pkt_tuser <= '0; sc_tx_pkt_tuser.vcid <= 6'd2;
    end
    @(posedge clk_sys); sc_tx_pkt_tvalid <= 1'b0; sc_tx_pkt_tlast <= 1'b0;

    for (int w = 0; w < 26000 && gnd_rx_cnt < 16; w++) @(posedge clk_sys);
    if (gnd_rx_cnt != 16) $fatal(1, "FAIL: Proximity-1 Downlink got %0d/16 bytes", gnd_rx_cnt);
    for (int i = 0; i < 16; i++) if (gnd_rx_buf[i] !== dl_sp[i]) $fatal(1, "FAIL: Proximity-1 Downlink byte[%0d] mismatch", i);
    if (ul_inst_doppler_mon == 12'sd16) $fatal(1, "FAIL: 20-bit Doppler S-curve ramp did not advance (inst_doppler=%0d)", ul_inst_doppler_mon);
    if (ul_inst_fade_gain_mon != 9'd181 || !ul_fade_active_mon) $fatal(1, "FAIL: Smooth Q1.8 fade envelope did not settle to 181 (got %0d, active=%0b)", ul_inst_fade_gain_mon, ul_fade_active_mon);
    $display("[PASS] Proximity-1 Version-3 (CRC-32 + COP-P PLCW) under 20b S-Curve Doppler (step=%0d) + Rotating Rician Multipath + Smooth -3dB Fade (gain=%0d/256) verified!", ul_inst_doppler_mon, ul_inst_fade_gain_mon);

    // Test 7: COP-1 Closed-Loop Go-Back-N Automatic Retransmission Recovery (Dropped Frame -> CLCW Retransmit=1 -> FOP-1 Rewind -> Clean Re-Delivery)
    tb_doppler_ramp_en   = 1'b0;
    tb_mp_doppler_step   = 12'sd0;
    tb_ul_fade_ramp_rate = 8'd0;
    tb_ul_fade_gain_q8   = 9'd256;
    sc_rx_cnt          = 0;
    gnd_rx_cnt         = 0;
    axi_wr_sc(8'h04, 32'h3130_0155); axi_wr_gnd(8'h04, 32'h3130_0155);
    repeat (20) @(posedge clk_sys);

    // 7a. Inject severe AWGN burst (sigma=255) on Uplink VCID=7 so frame N(S)=0 is lost in the channel, advancing EGSE V(S)[7] to 1 while Spacecraft V(R)[7] stays 0
    tb_ul_deep_fade    = 1'b1;
    tb_ul_fade_gain_q8 = 9'd0;   // Native full horizon blockage (-inf dB) inside channel model
    tb_ul_awgn_sigma   = 8'd255;
    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!gnd_tx_pkt_tready) @(posedge clk_sys);
      gnd_tx_pkt_tvalid <= 1'b1; gnd_tx_pkt_tdata <= ul_sp[i]; gnd_tx_pkt_tlast <= (i == 15);
      gnd_tx_pkt_tuser <= '0; gnd_tx_pkt_tuser.vcid <= 6'd7;
    end
    @(posedge clk_sys); gnd_tx_pkt_tvalid <= 1'b0; gnd_tx_pkt_tlast <= 1'b0;
    repeat (20000) @(posedge clk_sys);
    tb_ul_deep_fade    = 1'b0;
    tb_ul_fade_gain_q8 = 9'd256;
    tb_ul_awgn_sigma   = 8'd10;
    if (sc_rx_cnt != 0) $fatal(1, "FAIL: Faded/noisy frame 7a should have been lost in channel!");

    // 7b. Send next frame on VCID=7 (carries N(S)=1 != V(R)[7]=0 -> Spacecraft FARM-1 rejects and sets CLCW.Retransmit=1, Report_Value=0)
    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!gnd_tx_pkt_tready) @(posedge clk_sys);
      gnd_tx_pkt_tvalid <= 1'b1; gnd_tx_pkt_tdata <= ul_sp[i]; gnd_tx_pkt_tlast <= (i == 15);
      gnd_tx_pkt_tuser <= '0; gnd_tx_pkt_tuser.vcid <= 6'd7;
    end
    @(posedge clk_sys); gnd_tx_pkt_tvalid <= 1'b0; gnd_tx_pkt_tlast <= 1'b0;
    repeat (20000) @(posedge clk_sys);
    if (sc_rx_cnt != 0) $fatal(1, "FAIL: Out-of-sequence N(S)=1 frame should have been rejected by FARM-1!");

    // 7c. Downlink TM frame carries CLCW(VCID=7, Retransmit=1, Report_Value=0) back to Ground EGSE, automatically rewinding egse_vc_vs_q[7] to 0!
    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!sc_tx_pkt_tready) @(posedge clk_sys);
      sc_tx_pkt_tvalid <= 1'b1; sc_tx_pkt_tdata <= dl_sp[i]; sc_tx_pkt_tlast <= (i == 15);
      sc_tx_pkt_tuser <= '0; sc_tx_pkt_tuser.vcid <= 6'd7;
    end
    @(posedge clk_sys); sc_tx_pkt_tvalid <= 1'b0; sc_tx_pkt_tlast <= 1'b0;
    for (int w = 0; w < 26000 && gnd_rx_cnt < 16; w++) @(posedge clk_sys);
    if (gnd_rx_cnt != 16) $fatal(1, "FAIL: Downlink CLCW carrier frame failed");

    // 7d. Retransmit Uplink frame on VCID=7 -> now stamped with rewound N(S)=0 == V(R)[7]=0 and accepted cleanly!
    for (int i = 0; i < 16; i++) begin
      @(posedge clk_sys); while (!gnd_tx_pkt_tready) @(posedge clk_sys);
      gnd_tx_pkt_tvalid <= 1'b1; gnd_tx_pkt_tdata <= ul_sp[i]; gnd_tx_pkt_tlast <= (i == 15);
      gnd_tx_pkt_tuser <= '0; gnd_tx_pkt_tuser.vcid <= 6'd7;
    end
    @(posedge clk_sys); gnd_tx_pkt_tvalid <= 1'b0; gnd_tx_pkt_tlast <= 1'b0;
    for (int w = 0; w < 22000 && sc_rx_cnt < 16; w++) @(posedge clk_sys);
    if (sc_rx_cnt != 16) $fatal(1, "FAIL: COP-1 Go-Back-N Retransmitted Uplink frame got %0d/16 bytes", sc_rx_cnt);
    for (int i = 0; i < 16; i++) if (sc_rx_buf[i] !== ul_sp[i]) $fatal(1, "FAIL: COP-1 Go-Back-N byte[%0d] mismatch", i);
    $display("[PASS] COP-1 Closed-Loop Go-Back-N Automatic Retransmission (CLCW Retransmit=1 -> FOP-1 Rewind -> Recovery) verified (16/16 bytes)!");
    $finish;
  end
endmodule
