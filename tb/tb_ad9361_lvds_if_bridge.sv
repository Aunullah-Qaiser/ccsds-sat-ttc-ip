// =============================================================================
// File Name   : tb_ad9361_lvds_if_bridge.sv
// Project     : CCSDS-SAT-TTC-IP (v2.41.0)
// Description : Self-Checking Unit & Behavioral AD9361 Chip-Loopback Testbench
//               for `board_support/adrv9361_z7035/ad9361_lvds_if_bridge.v`.
//               Verifies:
//                 1. AXI4-Lite CSR Read/Write & AD9361 GPIO Pin Control
//                 2. Built-in 24-Bit AD9361 SPI Master Read/Write (CPOL=0, CPHA=1)
//                 3. 2R2T Full-Duplex LVDS DDR Serialization + AD9361 0x3F5=0x01
//                    BIST Loopback + IDDR Deserialization + Elastic Sample CDC
//                 4. 1R1T Single-Channel LVDS DDR Mode Verification
// =============================================================================
`timescale 1ns / 1ps
`define SIM_BEHAV_IO

// -----------------------------------------------------------------------------
// Behavioral Xilinx 7-Series SelectIO Primitives for Simulation
// -----------------------------------------------------------------------------
module IBUFDS (
  input  wire I,
  input  wire IB,
  output wire O
);
  assign O = I;
endmodule

module OBUFDS (
  input  wire I,
  output wire O,
  output wire OB
);
  assign O  =  I;
  assign OB = ~I;
endmodule

module BUFG (
  input  wire I,
  output wire O
);
  assign O = I;
endmodule

module IDDR #(
  parameter DDR_CLK_EDGE = "SAME_EDGE_PIPELINED",
  parameter INIT_Q1      = 1'b0,
  parameter INIT_Q2      = 1'b0,
  parameter SRTYPE       = "ASYNC"
)(
  input  wire CE,
  input  wire R,
  input  wire S,
  input  wire C,
  input  wire D,
  output reg  Q1 = INIT_Q1,
  output reg  Q2 = INIT_Q2
);
  reg q1_pos = INIT_Q1;
  reg q2_neg = INIT_Q2;

  always @(posedge C) begin
    if (R)      q1_pos <= 1'b0;
    else if (S) q1_pos <= 1'b1;
    else if (CE) q1_pos <= D;
  end

  always @(negedge C) begin
    if (R)      q2_neg <= 1'b0;
    else if (S) q2_neg <= 1'b1;
    else if (CE) q2_neg <= D;
  end

  always @(posedge C) begin
    if (R) begin
      Q1 <= 1'b0;
      Q2 <= 1'b0;
    end else if (CE) begin
      Q1 <= q1_pos;
      Q2 <= q2_neg;
    end
  end
endmodule

module ODDR #(
  parameter DDR_CLK_EDGE = "SAME_EDGE",
  parameter INIT         = 1'b0,
  parameter SRTYPE       = "ASYNC"
)(
  input  wire CE,
  input  wire R,
  input  wire S,
  input  wire C,
  input  wire D1,
  input  wire D2,
  output reg  Q = INIT
);
  reg d2_lat = INIT;

  always @(posedge C) begin
    if (R) begin
      Q      <= 1'b0;
      d2_lat <= 1'b0;
    end else if (CE) begin
      Q      <= D1;
      d2_lat <= D2;
    end
  end

  always @(negedge C) begin
    if (R) begin
      Q <= 1'b0;
    end else if (CE) begin
      Q <= d2_lat;
    end
  end
endmodule


// -----------------------------------------------------------------------------
// Top-Level Self-Checking Testbench
// -----------------------------------------------------------------------------
module tb_ad9361_lvds_if_bridge;

  logic clk_sys     = 1'b0; // 100.0 MHz (10.0 ns period)
  logic clk_adc_iq  = 1'b0; // 120.0 MHz (8.333 ns period)
  logic ad9361_dclk = 1'b0; // 48.0 MHz AD9361 DATA_CLK (20.833 ns period)
  logic rst_n       = 1'b0;

  always #5.000  clk_sys     = ~clk_sys;
  always #4.167  clk_adc_iq  = ~clk_adc_iq;
  always #10.417 ad9361_dclk = ~ad9361_dclk;

  // AXI4-Lite signals
  logic [7:0]  s_axi_awaddr  = 8'd0;
  logic        s_axi_awvalid = 1'b0;
  wire         s_axi_awready;
  logic [31:0] s_axi_wdata   = 32'd0;
  logic [3:0]  s_axi_wstrb   = 4'hF;
  logic        s_axi_wvalid  = 1'b0;
  wire         s_axi_wready;
  wire [1:0]   s_axi_bresp;
  wire         s_axi_bvalid;
  logic        s_axi_bready  = 1'b1;
  logic [7:0]  s_axi_araddr  = 8'd0;
  logic        s_axi_arvalid = 1'b0;
  wire         s_axi_arready;
  wire [31:0]  s_axi_rdata;
  wire [1:0]   s_axi_rresp;
  wire         s_axi_rvalid;
  logic        s_axi_rready  = 1'b1;

  // Baseband I/Q ports
  logic signed [15:0] egse_tx_i   = 16'sd0;
  logic signed [15:0] egse_tx_q   = 16'sd0;
  logic               egse_tx_vld = 1'b0;

  wire signed [15:0]  flight_rx_i;
  wire signed [15:0]  flight_rx_q;
  wire                flight_rx_vld;

  logic signed [15:0] flight_tx_i   = 16'sd0;
  logic signed [15:0] flight_tx_q   = 16'sd0;
  logic               flight_tx_vld = 1'b0;

  wire signed [15:0]  egse_rx_i;
  wire signed [15:0]  egse_rx_q;
  wire                egse_rx_vld;

  // Physical LVDS & SPI signals
  wire        rx_clk_in_p, rx_clk_in_n;
  wire        rx_frame_in_p, rx_frame_in_n;
  wire [5:0]  rx_data_in_p, rx_data_in_n;

  wire        tx_clk_out_p, tx_clk_out_n;
  wire        tx_frame_out_p, tx_frame_out_n;
  wire [5:0]  tx_data_out_p, tx_data_out_n;

  wire        spi_csn, spi_clk, spi_mosi;
  logic       spi_miso = 1'b0;

  wire        ad9361_resetb, ad9361_clksel, ad9361_enable, ad9361_txnrx;
  wire        ad9361_en_agc, ad9361_sync_in;
  logic [7:0] ad9361_gpio_status = 8'hA5;
  wire [3:0]  ad9361_gpio_ctl;

  // ---------------------------------------------------------------------------
  // Behavioral AD9361 Transceiver Model (SPI Slave + 0x3F5=0x01 BIST Loopback)
  // ---------------------------------------------------------------------------
  reg [7:0]  ad9361_regs [0:1023];
  reg [4:0]  spi_bit_cnt;
  reg [23:0] spi_rx_shreg;
  reg [7:0]  spi_tx_byte;

  initial begin
    for (int k = 0; k < 1024; k++) ad9361_regs[k] = 8'h00;
    ad9361_regs[10'h037] = 8'h0A; // AD9361 Product ID = 0x0A
    ad9361_regs[10'h05E] = 8'h80; // BBPLL Locked = bit[7]
    ad9361_regs[10'h017] = 8'h1A; // ENSM FDD State
  end

  always @(negedge spi_csn) begin
    spi_bit_cnt  = 5'd0;
    spi_rx_shreg = 24'd0;
    spi_tx_byte  = 8'h00;
  end

  // AD9361 SPI Slave samples MOSI on falling SCLK edge and updates MISO on rising SCLK edge
  always @(negedge spi_clk) begin
    if (!spi_csn) begin
      spi_rx_shreg = {spi_rx_shreg[22:0], spi_mosi};
      spi_bit_cnt  = spi_bit_cnt + 5'd1;
      if (spi_bit_cnt == 5'd16) begin
        spi_tx_byte = ad9361_regs[spi_rx_shreg[9:0]];
      end else if (spi_bit_cnt == 5'd24) begin
        if (spi_rx_shreg[23]) begin
          ad9361_regs[spi_rx_shreg[17:8]] = spi_rx_shreg[7:0];
        end
      end
    end
  end

  always @(posedge spi_clk) begin
    if (!spi_csn && (spi_bit_cnt >= 5'd16) && (spi_bit_cnt < 5'd24)) begin
      spi_miso <= spi_tx_byte[23 - spi_bit_cnt];
    end else begin
      spi_miso <= 1'b0;
    end
  end

  // AD9361 LVDS DATA_CLK & 0x3F5=0x01 Digital BIST Loopback Model
  wire bist_loop_en;
  assign bist_loop_en  = ad9361_resetb && (ad9361_regs[10'h3F5] == 8'h01);
  assign rx_clk_in_p   = ad9361_resetb ?  ad9361_dclk : 1'b0;
  assign rx_clk_in_n   = ad9361_resetb ? ~ad9361_dclk : 1'b1;

  assign #1.0 rx_frame_in_p = bist_loop_en ? tx_frame_out_p : 1'b0;
  assign #1.0 rx_frame_in_n = bist_loop_en ? tx_frame_out_n : 1'b1;
  assign #1.0 rx_data_in_p  = bist_loop_en ? tx_data_out_p  : 6'h00;
  assign #1.0 rx_data_in_n  = bist_loop_en ? tx_data_out_n  : 6'h3F;

  // ---------------------------------------------------------------------------
  // Instantiate DUT: ad9361_lvds_if_bridge
  // ---------------------------------------------------------------------------
  ad9361_lvds_if_bridge #(
    .IQ_BUS_WIDTH      (16),
    .TX_FIFO_ADDR_BITS (11),
    .RX_FIFO_ADDR_BITS (10)
  ) dut (
    .clk_sys                (clk_sys),
    .clk_adc_iq             (clk_adc_iq),
    .rst_n                  (rst_n),
    .s_axi_awaddr           (s_axi_awaddr),
    .s_axi_awvalid          (s_axi_awvalid),
    .s_axi_awready          (s_axi_awready),
    .s_axi_wdata            (s_axi_wdata),
    .s_axi_wstrb            (s_axi_wstrb),
    .s_axi_wvalid           (s_axi_wvalid),
    .s_axi_wready           (s_axi_wready),
    .s_axi_bresp            (s_axi_bresp),
    .s_axi_bvalid           (s_axi_bvalid),
    .s_axi_bready           (s_axi_bready),
    .s_axi_araddr           (s_axi_araddr),
    .s_axi_arvalid          (s_axi_arvalid),
    .s_axi_arready          (s_axi_arready),
    .s_axi_rdata            (s_axi_rdata),
    .s_axi_rresp            (s_axi_rresp),
    .s_axi_rvalid           (s_axi_rvalid),
    .s_axi_rready           (s_axi_rready),
    .egse_tx_i_dac_in       (egse_tx_i),
    .egse_tx_q_dac_in       (egse_tx_q),
    .egse_tx_iq_valid_in    (egse_tx_vld),
    .flight_rx_i_adc_out    (flight_rx_i),
    .flight_rx_q_adc_out    (flight_rx_q),
    .flight_rx_iq_valid_out (flight_rx_vld),
    .flight_tx_i_dac_in     (flight_tx_i),
    .flight_tx_q_dac_in     (flight_tx_q),
    .flight_tx_iq_valid_in  (flight_tx_vld),
    .egse_rx_i_adc_out      (egse_rx_i),
    .egse_rx_q_adc_out      (egse_rx_q),
    .egse_rx_iq_valid_out   (egse_rx_vld),
    .rx_clk_in_p            (rx_clk_in_p),
    .rx_clk_in_n            (rx_clk_in_n),
    .rx_frame_in_p          (rx_frame_in_p),
    .rx_frame_in_n          (rx_frame_in_n),
    .rx_data_in_p           (rx_data_in_p),
    .rx_data_in_n           (rx_data_in_n),
    .tx_clk_out_p           (tx_clk_out_p),
    .tx_clk_out_n           (tx_clk_out_n),
    .tx_frame_out_p         (tx_frame_out_p),
    .tx_frame_out_n         (tx_frame_out_n),
    .tx_data_out_p          (tx_data_out_p),
    .tx_data_out_n          (tx_data_out_n),
    .spi_csn                (spi_csn),
    .spi_clk                (spi_clk),
    .spi_mosi               (spi_mosi),
    .spi_miso               (spi_miso),
    .ad9361_resetb          (ad9361_resetb),
    .ad9361_clksel          (ad9361_clksel),
    .ad9361_enable          (ad9361_enable),
    .ad9361_txnrx           (ad9361_txnrx),
    .ad9361_en_agc          (ad9361_en_agc),
    .ad9361_sync_in         (ad9361_sync_in),
    .ad9361_gpio_status     (ad9361_gpio_status),
    .ad9361_gpio_ctl        (ad9361_gpio_ctl)
  );

  // ---------------------------------------------------------------------------
  // AXI4-Lite Helper Tasks
  // ---------------------------------------------------------------------------
  task automatic axi_write(input [7:0] addr, input [31:0] data);
    begin
      @(posedge clk_sys);
      s_axi_awaddr  <= addr;
      s_axi_awvalid <= 1'b1;
      s_axi_wdata   <= data;
      s_axi_wvalid  <= 1'b1;
      wait (s_axi_awready && s_axi_wready);
      @(posedge clk_sys);
      s_axi_awvalid <= 1'b0;
      s_axi_wvalid  <= 1'b0;
      wait (s_axi_bvalid);
      @(posedge clk_sys);
    end
  endtask

  task automatic axi_read(input [7:0] addr, output [31:0] data);
    begin
      @(posedge clk_sys);
      s_axi_araddr  <= addr;
      s_axi_arvalid <= 1'b1;
      wait (s_axi_arready);
      @(posedge clk_sys);
      s_axi_arvalid <= 1'b0;
      wait (s_axi_rvalid);
      data = s_axi_rdata;
      @(posedge clk_sys);
    end
  endtask

  task automatic ad9361_spi_wr(input [9:0] reg_addr, input [7:0] reg_val);
    logic [31:0] rstat;
    begin
      axi_write(8'h10, {1'b1, 13'd0, reg_addr, reg_val});
      do begin
        axi_read(8'h10, rstat);
      end while (rstat[31]);
    end
  endtask

  task automatic ad9361_spi_rd(input [9:0] reg_addr, output [7:0] reg_val);
    logic [31:0] rstat;
    begin
      axi_write(8'h10, {1'b0, 13'd0, reg_addr, 8'h00});
      do begin
        axi_read(8'h10, rstat);
      end while (rstat[31]);
      reg_val = rstat[7:0];
    end
  endtask

  // Capture buffers for received I/Q samples
  logic signed [11:0] ul_rx_i_q [0:63];
  logic signed [11:0] ul_rx_q_q [0:63];
  logic signed [11:0] dl_rx_i_q [0:63];
  logic signed [11:0] dl_rx_q_q [0:63];
  int                 ul_rx_cnt = 0;
  int                 dl_rx_cnt = 0;
  logic               clr_rx_bufs = 1'b0;

  always @(posedge clk_adc_iq) begin
    if (clr_rx_bufs) begin
      ul_rx_cnt <= 0;
      dl_rx_cnt <= 0;
    end else begin
      if (flight_rx_vld && (ul_rx_cnt < 64)) begin
        ul_rx_i_q[ul_rx_cnt] <= flight_rx_i[15:4];
        ul_rx_q_q[ul_rx_cnt] <= flight_rx_q[15:4];
        ul_rx_cnt            <= ul_rx_cnt + 1;
      end
      if (egse_rx_vld && (dl_rx_cnt < 64)) begin
        dl_rx_i_q[dl_rx_cnt] <= egse_rx_i[15:4];
        dl_rx_q_q[dl_rx_cnt] <= egse_rx_q[15:4];
        dl_rx_cnt            <= dl_rx_cnt + 1;
      end
    end
  end

  int                 err_cnt = 0;
  logic [31:0]        rd32;
  logic [7:0]         spi_val;
  logic signed [11:0] exp_ul_i;
  logic signed [11:0] exp_ul_q;
  logic signed [11:0] exp_dl_i;
  logic signed [11:0] exp_dl_q;

  initial begin
    rst_n = 1'b0;
    repeat (20) @(posedge clk_sys);
    rst_n = 1'b1;
    repeat (20) @(posedge clk_sys);

    $display("======================================================================");
    $display(" TB: AD9361 LVDS DDR Interface Bridge (Stage 2A BIST Loopback)");
    $display("======================================================================");

    // 1. Check BRIDGE_ID_VER & release AD9361 Reset (set spi_div=1 for fast sim)
    axi_read(8'h00, rd32);
    $display("[SUBTEST 1] BRIDGE_ID_VER (0x00) = 0x%08X", rd32);
    if (rd32 !== 32'hAD93_6102) begin
      $display("  -> [FAIL] Expected 0xAD936102!");
      err_cnt++;
    end

    // Set squelch=1, spi_div=1, enable=1, txnrx=1, clksel=1, resetb=1
    axi_write(8'h04, 32'h0001_100F);
    repeat (10) @(posedge clk_sys);
    if (!ad9361_resetb || !ad9361_clksel || !ad9361_enable || !ad9361_txnrx) begin
      $display("  -> [FAIL] AD9361 control pins did not assert!");
      err_cnt++;
    end else begin
      $display("  -> [PASS] AD9361 Reset released (resetb=1, clksel=1, enable=1, txnrx=1)");
    end

    // 2. Test Built-in 24-Bit AD9361 SPI Master Controller
    ad9361_spi_rd(10'h037, spi_val);
    $display("[SUBTEST 2] AD9361 SPI Product ID (0x037) = 0x%02X", spi_val);
    if (spi_val !== 8'h0A) begin
      $display("  -> [FAIL] Expected AD9361 Product ID 0x0A!");
      err_cnt++;
    end

    // Configure AD9361 for 2R2T LVDS DDR (0x010=0xCC, 0x012=0x10) & Digital BIST Loopback (0x3F5=0x01)
    ad9361_spi_wr(10'h010, 8'hCC);
    ad9361_spi_wr(10'h012, 8'h10);
    ad9361_spi_wr(10'h3F5, 8'h01);

    ad9361_spi_rd(10'h3F5, spi_val);
    $display("  -> AD9361 BIST Loopback Reg (0x3F5) Readback = 0x%02X [PASS]", spi_val);
    if (spi_val !== 8'h01) err_cnt++;

    // Wait a few l_clk cycles and clear elastic FIFOs now that BIST loopback is active
    repeat (40) @(posedge clk_sys);
    axi_write(8'h04, 32'h0001_180F); // pulse fifo_clr_pulse (bit 11)
    repeat (20) @(posedge clk_sys);

    // 3. Test 2R2T Full-Duplex Simultaneous Uplink (Ch1) + Downlink (Ch2) LVDS DDR Loopback
    $display("[SUBTEST 3] Streaming 32 Simultaneous Uplink (Ch1) & Downlink (Ch2) I/Q Samples...");
    for (int s = 0; s < 32; s++) begin
      @(posedge clk_adc_iq);
      egse_tx_vld   <= 1'b1;
      egse_tx_i     <= ((s & 1) ? -16'sd1024 : 16'sd1024) <<< 4;
      egse_tx_q     <= ((s & 2) ?  16'sd512  : -16'sd512) <<< 4;

      flight_tx_vld <= 1'b1;
      flight_tx_i   <= ((s & 1) ?  16'sd768  : -16'sd768) <<< 4;
      flight_tx_q   <= ((s & 2) ? -16'sd256  :  16'sd256) <<< 4;
    end
    @(posedge clk_adc_iq);
    egse_tx_vld   <= 1'b0;
    flight_tx_vld <= 1'b0;

    // Wait for all 32 samples to serialize across 48 MHz LVDS DDR, loop through AD9361, and deserialize
    fork
      begin
        wait (ul_rx_cnt == 32 && dl_rx_cnt == 32);
      end
      begin
        #20000;
      end
    join_any

    $display("  -> Received Uplink Ch1 Samples = %0d | Downlink Ch2 Samples = %0d",
             ul_rx_cnt, dl_rx_cnt);
    if (ul_rx_cnt != 32 || dl_rx_cnt != 32) begin
      $display("  -> [FAIL] Sample count mismatch!");
      err_cnt++;
    end else begin
      for (int s = 0; s < 32; s++) begin
        exp_ul_i = (s & 1) ? -12'sd1024 : 12'sd1024;
        exp_ul_q = (s & 2) ?  12'sd512  : -12'sd512;
        exp_dl_i = (s & 1) ?  12'sd768  : -12'sd768;
        exp_dl_q = (s & 2) ? -12'sd256  :  12'sd256;
        if (ul_rx_i_q[s] !== exp_ul_i || ul_rx_q_q[s] !== exp_ul_q) begin
          $display("  -> [FAIL] Ch1 Sample[%0d] got (%0d, %0d) exp (%0d, %0d)",
                   s, ul_rx_i_q[s], ul_rx_q_q[s], exp_ul_i, exp_ul_q);
          err_cnt++;
        end
        if (dl_rx_i_q[s] !== exp_dl_i || dl_rx_q_q[s] !== exp_dl_q) begin
          $display("  -> [FAIL] Ch2 Sample[%0d] got (%0d, %0d) exp (%0d, %0d)",
                   s, dl_rx_i_q[s], dl_rx_q_q[s], exp_dl_i, exp_dl_q);
          err_cnt++;
        end
      end
      if (err_cnt == 0) begin
        $display("  -> [PASS] All 32 Uplink (Ch1) & 32 Downlink (Ch2) LVDS DDR Samples Matched Bit-Exact!");
      end
    end

    // Read diagnostic counters over AXI4-Lite
    repeat (10) @(posedge clk_sys);
    axi_read(8'h08, rd32);
    $display("  -> BRIDGE_STATUS (0x08)    = 0x%08X (rx_frame_locked=%0d, frame_errs=%0d)",
             rd32, rd32[1], rd32[31:16]);
    axi_read(8'h14, rd32);
    $display("  -> UL_TX_SAMPLE_CNT (0x14) = %0d", rd32);
    axi_read(8'h18, rd32);
    $display("  -> UL_RX_SAMPLE_CNT (0x18) = %0d", rd32);

    // 4. Test 1R1T Single-Channel Mode (mode_1r1t = 1, bit 6 of BRIDGE_CTRL)
    axi_write(8'h04, 32'h0001_184F); // mode_1r1t=1 (bit 6), fifo_clr_pulse=1 (bit 11)
    repeat (20) @(posedge clk_sys);
    @(posedge clk_adc_iq);
    clr_rx_bufs <= 1'b1;
    @(posedge clk_adc_iq);
    clr_rx_bufs <= 1'b0;
    @(posedge clk_adc_iq);

    $display("[SUBTEST 4] Streaming 16 Samples in 1R1T Mode (2 l_clk cycles/sample)...");
    for (int s = 0; s < 16; s++) begin
      @(posedge clk_adc_iq);
      egse_tx_vld <= 1'b1;
      egse_tx_i   <= (16'sd100 + 16'(s * 10)) <<< 4;
      egse_tx_q   <= (-16'sd100 - 16'(s * 10)) <<< 4;
    end
    @(posedge clk_adc_iq);
    egse_tx_vld <= 1'b0;

    fork
      begin
        wait (ul_rx_cnt == 16);
      end
      begin
        #20000;
      end
    join_any

    if (ul_rx_cnt != 16) begin
      $display("  -> [FAIL] 1R1T sample count = %0d (expected 16)", ul_rx_cnt);
      err_cnt++;
    end else begin
      for (int s = 0; s < 16; s++) begin
        if (ul_rx_i_q[s] !== (12'sd100 + 12'(s * 10)) ||
            ul_rx_q_q[s] !== (-12'sd100 - 12'(s * 10))) begin
          $display("  -> [FAIL] 1R1T Sample[%0d] mismatch!", s);
          err_cnt++;
        end
      end
      $display("  -> [PASS] All 16 1R1T LVDS DDR Samples Matched Bit-Exact!");
    end

    // 5. Test Adaptive Squelch + Hangover Counter (0x2C / 0x30)
    $display("[SUBTEST 5] Verifying Adaptive Noise-Floor Squelch + Hangover Counter...");
    // 2R2T mode, static floor = 40 LSB, adaptive_en = 1, hangover = 4 samples, mult_shift = 1 (2x)
    axi_write(8'h04, 32'h0028_180F);
    axi_write(8'h2C, 32'h0000_0411);
    repeat (20) @(posedge clk_sys);
    @(posedge clk_adc_iq);
    clr_rx_bufs <= 1'b1;
    @(posedge clk_adc_iq);
    clr_rx_bufs <= 1'b0;
    @(posedge clk_adc_iq);

    // Feed 16 low-amplitude noise samples (magnitude 20 LSB < floor 40 LSB) -> must be gated out
    for (int s = 0; s < 16; s++) begin
      @(posedge clk_adc_iq);
      egse_tx_vld <= 1'b1;
      egse_tx_i   <= ((s & 1) ? 16'sd20 : -16'sd20) <<< 4;
      egse_tx_q   <= ((s & 2) ? 16'sd10 : -16'sd10) <<< 4;
    end
    @(posedge clk_adc_iq);
    egse_tx_vld <= 1'b0;
    #5000;
    if (ul_rx_cnt != 0) begin
      $display("  -> [FAIL] Adaptive squelch leaked %0d idle noise samples!", ul_rx_cnt);
      err_cnt++;
    end

    // Now feed 1 burst peak (400 LSB) followed by 4 zero-crossing samples (15 LSB) -> hangover must keep all 5!
    @(posedge clk_adc_iq);
    egse_tx_vld <= 1'b1;
    egse_tx_i   <= 16'sd400 <<< 4;
    egse_tx_q   <= 16'sd0;
    for (int s = 0; s < 4; s++) begin
      @(posedge clk_adc_iq);
      egse_tx_vld <= 1'b1;
      egse_tx_i   <= 16'sd15 <<< 4;
      egse_tx_q   <= -16'sd10 <<< 4;
    end
    @(posedge clk_adc_iq);
    egse_tx_vld <= 1'b0;
    #5000;

    axi_read(8'h30, rd32);
    $display("  -> Hangover captured %0d samples (expected 5) | BRIDGE_NOISE_EST (0x30) = 0x%08X", ul_rx_cnt, rd32);
    if (ul_rx_cnt != 5) begin
      $display("  -> [FAIL] Squelch hangover dropped zero-crossing samples!");
      err_cnt++;
    end else begin
      $display("  -> [PASS] Adaptive Squelch + Hangover Counter Verified!");
    end

    // 6. Test Optional AXI4-Lite Controlled PL HIL Space Channel Emulator (0x34..0x48)
    $display("[SUBTEST 6] Verifying Optional AXI4-Lite PL HIL Space Channel Emulator...");
    @(posedge clk_adc_iq);
    clr_rx_bufs <= 1'b1;
    @(posedge clk_adc_iq);
    clr_rx_bufs <= 1'b0;
    @(posedge clk_adc_iq);

    // Enable PL HIL (hil_en=1, hil_rf_bypass=1, mode=2 AWGN sigma=4, doppler_ramp_en=1, rician=1, delay=2, mp_atten=4)
    axi_write(8'h38, 32'h004F_E010); // init=16, rate=-2, mp_step=4
    axi_write(8'h3C, 32'h0000_000F); // ramp_div=15 samples
    axi_write(8'h40, 32'h0000_0280); // fade_gain_q8=128 (-6 dB), fade_ramp_rate=1
    axi_write(8'h34, 32'h3420_4073); // hil_en=1, hil_rf_bypass=1, mode=2, dopp_ramp=1, rician=1, sigma=4, delay=2, mp_atten=4, mp_tap=3
    repeat (30) @(posedge clk_sys);

    for (int s = 0; s < 32; s++) begin
      @(posedge clk_adc_iq);
      egse_tx_vld <= 1'b1;
      egse_tx_i   <= 16'sd800 <<< 4;
      egse_tx_q   <= 16'sd0;
    end
    @(posedge clk_adc_iq);
    egse_tx_vld <= 1'b0;
    repeat (40) @(posedge clk_sys);

    axi_read(8'h44, rd32);
    $display("  -> HIL_STATUS (0x44)=0x%08X (doppler=%0d, fade_q8=%0d, fade_act=%0b)",
             rd32, $signed(rd32[11:0]), rd32[20:12], rd32[21]);
    if (rd32[21] !== 1'b1 || rd32[20:12] == 9'd256) begin
      $display("  -> [FAIL] HIL_STATUS fade telemetry did not update!");
      err_cnt++;
    end
    axi_read(8'h48, rd32);
    $display("  -> HIL_UL_IQ_CNT (0x48)=%0d | ul_rx_cnt=%0d", rd32, ul_rx_cnt);
    if (rd32 < 32'd30 || ul_rx_cnt < 30) begin
      $display("  -> [FAIL] PL HIL channel did not forward IQ samples!");
      err_cnt++;
    end else begin
      $display("  -> [PASS] Optional AXI4-Lite PL HIL Space Channel Emulator Verified!");
    end
    axi_read(8'h4C, rd32);
    $display("  -> HIL_UL_PWR_SUM (0x4C)=%0d", rd32);
    if (rd32 == 32'd0) begin
      $display("  -> [FAIL] HIL_UL_PWR_SUM did not accumulate signal power!");
      err_cnt++;
    end
    axi_read(8'h50, rd32);
    $display("  -> HIL_UL_PWR_CNT (0x50)=%0d", rd32);
    if (rd32 < 32'd32) begin
      $display("  -> [FAIL] HIL_UL_PWR_CNT expected >= 32!");
      err_cnt++;
    end
    // Restore default HIL bypass before exit
    axi_write(8'h34, 32'h0000_0000);

    $display("======================================================================");
    if (err_cnt == 0) begin
      $display(" >>> ALL AD9361 LVDS IF BRIDGE TESTS PASSED (0 ERRORS) <<<");
    end else begin
      $display(" >>> FAIL: %0d ERRORS DETECTED <<<", err_cnt);
      $fatal(1);
    end
    $display("======================================================================");
    $finish;
  end

endmodule
