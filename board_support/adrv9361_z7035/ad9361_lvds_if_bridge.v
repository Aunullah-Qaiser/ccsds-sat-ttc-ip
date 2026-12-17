// =============================================================================
// File Name   : ad9361_lvds_if_bridge.v
// Project     : CCSDS-SAT-TTC-IP (v2.41.0) -- Board Support Package
// Target Board: Analog Devices ADRV9361-Z7035 SOM (xc7z035ifbg676-2L) + BOB
// Reference   : Analog Devices axi_ad9361_lvds_if.v / UG-570 / UG-672
// Tool        : AMD / Xilinx Vivado 2026.1.1 IP Integrator (Block Design)
//
// Description :
//   Self-contained, platform-specific AD9361 LVDS DDR Physical Interface Bridge,
//   Dual-Channel Elastic Sample CDC Engine, and Hardware 4-Wire SPI Controller
//   for Stage 2A (AD9361 Internal Digital BIST Loopback, 0x3F5 = 0x01) and
//   Stage 2B / Stage 3 (AD9361 RF Loopback & Two-Board Link).
//
//   Kept strictly in `board_support/adrv9361_z7035/` so the core `rtl/` directory
//   remains 100% vendor-neutral and platform-independent.
//
//   Key Features:
//     1. Native 7-Series Differential LVDS DDR I/O (`IBUFDS`, `OBUFDS`, `BUFG`,
//        `IDDR` with `SAME_EDGE_PIPELINED`, and `ODDR` with `SAME_EDGE`) matching
//        Analog Devices' `axi_ad9361_lvds_if.v` framing for both 2R2T (`0x010=0xCC`)
//        and 1R1T (`0x010=0xC8`) modes:
//          - Channel 1 (`I1/Q1`, bits [23:0])  : Ground EGSE TX -> AD9361 -> Flight RX
//          - Channel 2 (`I2/Q2`, bits [47:24]) : Spacecraft Flight TX -> AD9361 -> EGSE RX
//     2. Automatic Half-Cycle DDR Nibble Alignment Detector (`auto_half_shift_q`)
//        that inspects `RX_FRAME` DDR transitions and automatically locks onto
//        either `(Q1, Q2)` or `(Q2_prev, Q1_curr)` so `D1 (Q)` and `D2 (I)` are
//        always paired across any PCB/AD9361 clock-to-data phase offset.
//     3. 250 MHz Timing-Pipelined Squelch & Dual-Clock Gray-Code Asynchronous
//        Elastic Sample FIFOs (`clk_adc_iq` <-> AD9361 `l_clk`) decoupling the
//        120 MHz CCSDS PHY modem clock from any AD9361 `DATA_CLK` frequency
//        (5 MHz .. 245.76 MHz).
//     4. Built-in AXI4-Lite Slave (`0x43C4_0000`) with Hardware 24-Bit AD9361
//        SPI Master Engine (`spi_csn`, `spi_clk`, `spi_mosi`, `spi_miso`),
//        AD9361 GPIO Control Drivers (`ad9361_resetb`, `ad9361_clksel`,
//        `ad9361_enable`, `ad9361_txnrx`, `ad9361_en_agc`, `ad9361_sync_in`),
//        live `DATA_CLK` frequency counter in Hz (`0x0C`), LVDS frame lock
//        monitor, and TX/RX sample counters (`0x14..0x28`).
// =============================================================================
`timescale 1ns / 1ps

module ad9361_lvds_if_bridge #(
  parameter integer IQ_BUS_WIDTH       = 16,
  parameter integer TX_FIFO_ADDR_BITS  = 11, // 2048 samples per channel
  parameter integer RX_FIFO_ADDR_BITS  = 10  // 1024 samples per channel
)(
  // ---------------------------------------------------------------------------
  // 1. Clocks & Active-Low System Reset
  // ---------------------------------------------------------------------------
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk_sys CLK" *)
  (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi, ASSOCIATED_RESET rst_n, FREQ_HZ 100000000" *)
  input  wire                    clk_sys,

  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk_adc_iq CLK" *)
  (* X_INTERFACE_PARAMETER = "FREQ_HZ 120000000" *)
  input  wire                    clk_adc_iq,

  (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 rst_n RST" *)
  (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
  input  wire                    rst_n,

  // ---------------------------------------------------------------------------
  // 2. AXI4-Lite Control, Status & AD9361 SPI Master Interface (0x43C4_0000)
  // ---------------------------------------------------------------------------
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi AWADDR" *)
  (* X_INTERFACE_PARAMETER = "PROTOCOL AXI4LITE, DATA_WIDTH 32, ADDR_WIDTH 8" *)
  input  wire [7:0]              s_axi_awaddr,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi AWVALID" *)
  input  wire                    s_axi_awvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi AWREADY" *)
  output wire                    s_axi_awready,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi WDATA" *)
  input  wire [31:0]             s_axi_wdata,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi WSTRB" *)
  input  wire [3:0]              s_axi_wstrb,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi WVALID" *)
  input  wire                    s_axi_wvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi WREADY" *)
  output wire                    s_axi_wready,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi BRESP" *)
  output wire [1:0]              s_axi_bresp,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi BVALID" *)
  output wire                    s_axi_bvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi BREADY" *)
  input  wire                    s_axi_bready,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi ARADDR" *)
  input  wire [7:0]              s_axi_araddr,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi ARVALID" *)
  input  wire                    s_axi_arvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi ARREADY" *)
  output wire                    s_axi_arready,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi RDATA" *)
  output wire [31:0]             s_axi_rdata,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi RRESP" *)
  output wire [1:0]              s_axi_rresp,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi RVALID" *)
  output wire                    s_axi_rvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi RREADY" *)
  input  wire                    s_axi_rready,

  // ---------------------------------------------------------------------------
  // 3. CCSDS Baseband I/Q Ports (Synchronous to clk_adc_iq = 120 MHz)
  //    - Channel 1 (Uplink)   : Ground EGSE TX -> AD9361 -> Spacecraft Flight RX
  //    - Channel 2 (Downlink) : Spacecraft Flight TX -> AD9361 -> Ground EGSE RX
  // ---------------------------------------------------------------------------
  input  wire signed [IQ_BUS_WIDTH-1:0] egse_tx_i_dac_in,
  input  wire signed [IQ_BUS_WIDTH-1:0] egse_tx_q_dac_in,
  input  wire                           egse_tx_iq_valid_in,
  output wire                           egse_tx_iq_ready_out,

  output wire signed [IQ_BUS_WIDTH-1:0] flight_rx_i_adc_out,
  output wire signed [IQ_BUS_WIDTH-1:0] flight_rx_q_adc_out,
  output wire                           flight_rx_iq_valid_out,

  input  wire signed [IQ_BUS_WIDTH-1:0] flight_tx_i_dac_in,
  input  wire signed [IQ_BUS_WIDTH-1:0] flight_tx_q_dac_in,
  input  wire                           flight_tx_iq_valid_in,
  output wire                           flight_tx_iq_ready_out,

  output wire signed [IQ_BUS_WIDTH-1:0] egse_rx_i_adc_out,
  output wire signed [IQ_BUS_WIDTH-1:0] egse_rx_q_adc_out,
  output wire                           egse_rx_iq_valid_out,

  // ---------------------------------------------------------------------------
  // 4. Physical AD9361 LVDS DDR High-Speed Data & Clock Pads (Z7035 Bank 35)
  // ---------------------------------------------------------------------------
  input  wire                    rx_clk_in_p,
  input  wire                    rx_clk_in_n,
  input  wire                    rx_frame_in_p,
  input  wire                    rx_frame_in_n,
  input  wire [5:0]              rx_data_in_p,
  input  wire [5:0]              rx_data_in_n,

  output wire                    tx_clk_out_p,
  output wire                    tx_clk_out_n,
  output wire                    tx_frame_out_p,
  output wire                    tx_frame_out_n,
  output wire [5:0]              tx_data_out_p,
  output wire [5:0]              tx_data_out_n,

  // ---------------------------------------------------------------------------
  // 5. Physical AD9361 4-Wire SPI & Control/Status GPIO Pads (Bank 35 / Bank 34)
  // ---------------------------------------------------------------------------
  output wire                    spi_csn,
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 spi_clk CLK" *)
  (* X_INTERFACE_PARAMETER = "FREQ_HZ 5000000" *)
  output wire                    spi_clk,
  output wire                    spi_mosi,
  input  wire                    spi_miso,

  output wire                    ad9361_resetb,
  output wire                    ad9361_clksel,
  output wire                    ad9361_enable,
  output wire                    ad9361_txnrx,
  output wire                    ad9361_en_agc,
  output wire                    ad9361_sync_in,
  input  wire [7:0]              ad9361_gpio_status,
  output wire [3:0]              ad9361_gpio_ctl
);

  // ===========================================================================
  // 1. AXI4-Lite Control/Status Registers & Built-In AD9361 24-Bit SPI Master
  // ===========================================================================
  localparam [31:0] BRIDGE_ID_CONST = 32'hAD93_6102;

  // BRIDGE_CTRL (0x04) default:
  //   [0]     = ad9361_resetb        = 0 (held in reset until software releases)
  //   [1]     = ad9361_clksel        = 1 (select on-SOM 40.000 MHz crystal XO)
  //   [2]     = ad9361_enable        = 0
  //   [3]     = ad9361_txnrx         = 1
  //   [4]     = ad9361_en_agc        = 0
  //   [5]     = ad9361_sync_in       = 0
  //   [6]     = mode_1r1t            = 0 (0 = 2R2T full-duplex, 1 = 1R1T)
  //   [7]     = fpga_io_loopback_en  = 0 (0 = physical AD9361 LVDS pads)
  //   [8]     = tx_clk_invert        = 0 (0 = D1:1/D2:0, 1 = D1:0/D2:1)
  //   [9]     = rx_edge_swap         = 0 (1 = swap posedge/negedge IDDR nibbles)
  //   [10]    = rx_half_shift_ovr    = 0 (0 = auto-detect 0.5-UI DDR shift, 1 = force)
  //   [11]    = fifo_clr_pulse       = 0 (self-clearing FIFO & counter reset)
  //   [15:12] = spi_clk_div          = 4'd9 (5.0 MHz SPI clock from 100 MHz clk_sys)
  //   [27:16] = squelch_thresh       = 12'd1 (any non-zero sample asserts valid)
  //   [31:28] = ad9361_gpio_ctl      = 4'd0
  reg [31:0] bridge_ctrl_q;
  reg [31:0] squelch_cfg_q;
  reg        fifo_clr_pulse_q;

  // Optional AXI4-Lite PL HIL Space Channel Emulator Registers (0x34..0x48)
  reg [31:0] hil_ctrl_q;
  reg [31:0] hil_doppler_cfg_q;
  reg [19:0] hil_ramp_div_cfg_q;
  reg [20:0] hil_fade_cfg_q;
  wire [11:0] hil_ul_inst_doppler_sys;
  wire [8:0]  hil_ul_inst_fade_q8_sys;
  wire        hil_ul_fade_active_sys;
  wire [31:0] hil_ul_iq_cnt_sys;
  wire [31:0] hil_ul_pwr_sum_sys;
  wire [31:0] hil_ul_pwr_cnt_sys;
  wire [31:0] hil_dl_pwr_sum_sys;
  wire [31:0] hil_dl_pwr_cnt_sys;

  // SPI Master Engine registers (CPOL = 0, CPHA = 1 per AD9361 UG-570 Timing)
  reg        spi_busy_q;
  reg        spi_csn_q;
  reg        spi_clk_q;
  reg        spi_mosi_q;
  reg [3:0]  spi_div_cnt_q;
  reg [4:0]  spi_bit_idx_q;
  reg [23:0] spi_shreg_tx_q;
  reg [7:0]  spi_rd_data_q;
  (* ASYNC_REG = "TRUE" *) reg spi_miso_meta_q, spi_miso_sync_q;
  reg [15:0] spi_last_cmd_q;

  reg        awready_q, wready_q, bvalid_q, arready_q, rvalid_q;
  reg [7:0]  awaddr_lat_q;
  reg        aw_pend_q, w_pend_q;
  reg [31:0] wdata_lat_q;
  reg [5:0]  araddr_lat_q;
  reg        ar_pend_q;
  reg [31:0] rdata_q;

  assign s_axi_awready = awready_q;
  assign s_axi_wready  = wready_q;
  assign s_axi_bresp   = 2'b00;
  assign s_axi_bvalid  = bvalid_q;
  assign s_axi_arready = arready_q;
  assign s_axi_rdata   = rdata_q;
  assign s_axi_rresp   = 2'b00;
  assign s_axi_rvalid  = rvalid_q;

  assign spi_csn         = spi_csn_q;
  assign spi_clk         = spi_clk_q;
  assign spi_mosi        = spi_mosi_q;

  assign ad9361_resetb   = bridge_ctrl_q[0];
  assign ad9361_clksel   = bridge_ctrl_q[1];
  assign ad9361_enable   = bridge_ctrl_q[2];
  assign ad9361_txnrx    = bridge_ctrl_q[3];
  assign ad9361_en_agc   = bridge_ctrl_q[4];
  assign ad9361_sync_in  = bridge_ctrl_q[5];
  assign ad9361_gpio_ctl = bridge_ctrl_q[31:28];

  // Status signals synchronized into clk_sys
  wire [31:0] l_clk_freq_hz_sys;
  wire        l_clk_alive_sys;
  wire        rx_frame_locked_sys;
  wire        auto_half_shift_sys;
  wire [15:0] rx_frame_err_cnt_sys;
  wire        ul_tx_empty_sys, ul_rx_empty_sys, dl_tx_empty_sys, dl_rx_empty_sys;
  wire [31:0] ul_tx_cnt_sys, ul_rx_cnt_sys, dl_tx_cnt_sys, dl_rx_cnt_sys;
  wire [23:0] last_rx_ch1_iq_sys, last_rx_ch2_iq_sys;
  wire [11:0] ch1_noise_avg_sys,  ch2_noise_avg_sys;

  (* ASYNC_REG = "TRUE" *) reg [7:0] gpio_stat_meta_q, gpio_stat_sync_q;
  always @(posedge clk_sys or negedge rst_n) begin
    if (!rst_n) begin
      gpio_stat_meta_q <= 8'd0;
      gpio_stat_sync_q <= 8'd0;
    end else begin
      gpio_stat_meta_q <= ad9361_gpio_status;
      gpio_stat_sync_q <= gpio_stat_meta_q;
    end
  end

  wire [31:0] bridge_status_word = {
    rx_frame_err_cnt_sys,
    gpio_stat_sync_q,
    auto_half_shift_sys,
    dl_rx_empty_sys,
    dl_tx_empty_sys,
    ul_rx_empty_sys,
    ul_tx_empty_sys,
    spi_busy_q,
    rx_frame_locked_sys,
    l_clk_alive_sys
  };

  wire [31:0] spi_status_word = {
    spi_busy_q,
    7'd0,
    spi_last_cmd_q,
    spi_rd_data_q
  };

  always @(posedge clk_sys or negedge rst_n) begin
    if (!rst_n) begin
      bridge_ctrl_q      <= 32'h0001_900A; // squelch=1, spi_div=9, txnrx=1, clksel=1, resetb=0
      squelch_cfg_q      <= 32'h0000_2020; // hangover=32 samples, mult_shift=2 (4x), adaptive=0, bypass=0
      fifo_clr_pulse_q   <= 1'b0;
      hil_ctrl_q         <= 32'h0000_0000; // HIL disabled by default (bypass=0)
      hil_doppler_cfg_q  <= 32'h0000_0000;
      hil_ramp_div_cfg_q <= 20'd63;
      hil_fade_cfg_q     <= 21'h000100;    // fade_gain_q8=256 (0 dB), ramp_rate=0, tx_dig_shift=0, bypass_flush=0
      spi_busy_q       <= 1'b0;
      spi_csn_q        <= 1'b1;
      spi_clk_q        <= 1'b0;
      spi_mosi_q       <= 1'b0;
      spi_div_cnt_q    <= 4'd0;
      spi_bit_idx_q    <= 5'd0;
      spi_shreg_tx_q   <= 24'd0;
      spi_rd_data_q    <= 8'd0;
      spi_miso_meta_q  <= 1'b0;
      spi_miso_sync_q  <= 1'b0;
      spi_last_cmd_q   <= 16'd0;
      awready_q        <= 1'b0;
      wready_q         <= 1'b0;
      bvalid_q         <= 1'b0;
      arready_q        <= 1'b0;
      rvalid_q         <= 1'b0;
      awaddr_lat_q     <= 8'd0;
      aw_pend_q        <= 1'b0;
      w_pend_q         <= 1'b0;
      wdata_lat_q      <= 32'd0;
      araddr_lat_q     <= 6'd0;
      ar_pend_q        <= 1'b0;
      rdata_q          <= 32'd0;
    end else begin
      fifo_clr_pulse_q <= 1'b0;
      awready_q        <= 1'b0;
      wready_q         <= 1'b0;
      arready_q        <= 1'b0;

      // 2-FF ASYNC_REG synchronizer for asynchronous external spi_miso input (clears CDC-1)
      spi_miso_meta_q <= spi_miso;
      spi_miso_sync_q <= spi_miso_meta_q;

      // -----------------------------------------------------------------------
      // Hardware 24-Bit AD9361 SPI Master State Machine (CPOL=0, CPHA=1)
      // -----------------------------------------------------------------------
      if (spi_busy_q) begin
        if (spi_div_cnt_q == 4'd0) begin
          spi_div_cnt_q <= bridge_ctrl_q[15:12];
          if (!spi_clk_q) begin
            if (spi_bit_idx_q == 5'd0) begin
              spi_csn_q  <= 1'b1;
              spi_busy_q <= 1'b0;
              spi_mosi_q <= 1'b0;
            end else begin
              spi_clk_q  <= 1'b1;
              spi_mosi_q <= spi_shreg_tx_q[23];
            end
          end else begin
            spi_clk_q      <= 1'b0;
            spi_shreg_tx_q <= {spi_shreg_tx_q[22:0], 1'b0};
            if (spi_bit_idx_q <= 5'd8) begin
              spi_rd_data_q <= {spi_rd_data_q[6:0], spi_miso_sync_q};
            end
            spi_bit_idx_q <= spi_bit_idx_q - 5'd1;
          end
        end else begin
          spi_div_cnt_q <= spi_div_cnt_q - 4'd1;
        end
      end

      // -----------------------------------------------------------------------
      // AXI4-Lite Write Channel
      // -----------------------------------------------------------------------
      if (s_axi_awvalid && !aw_pend_q && !bvalid_q) begin
        awready_q    <= 1'b1;
        awaddr_lat_q <= s_axi_awaddr;
        aw_pend_q    <= 1'b1;
      end
      if (s_axi_wvalid && !w_pend_q && !bvalid_q) begin
        wready_q    <= 1'b1;
        wdata_lat_q <= s_axi_wdata;
        w_pend_q    <= 1'b1;
      end

      if (aw_pend_q && w_pend_q) begin
        aw_pend_q <= 1'b0;
        w_pend_q  <= 1'b0;
        bvalid_q  <= 1'b1;
        case (awaddr_lat_q[7:2])
          6'h01: begin // 0x04: BRIDGE_CTRL
            bridge_ctrl_q    <= {wdata_lat_q[31:12], 1'b0, wdata_lat_q[10:0]};
            fifo_clr_pulse_q <= wdata_lat_q[11];
          end
          6'h0B: begin // 0x2C: BRIDGE_SQUELCH_CFG
            squelch_cfg_q    <= wdata_lat_q;
          end
          6'h0D: begin // 0x34: HIL_CTRL
            hil_ctrl_q         <= wdata_lat_q;
          end
          6'h0E: begin // 0x38: HIL_DOPPLER_CFG
            hil_doppler_cfg_q  <= wdata_lat_q;
          end
          6'h0F: begin // 0x3C: HIL_RAMP_DIV_CFG
            hil_ramp_div_cfg_q <= wdata_lat_q[19:0];
          end
          6'h10: begin // 0x40: HIL_FADE_CFG
            hil_fade_cfg_q     <= wdata_lat_q[20:0];
          end
          6'h04: begin // 0x10: SPI_CMD_DATA
            if (!spi_busy_q) begin
              spi_busy_q     <= 1'b1;
              spi_csn_q      <= 1'b0;
              spi_clk_q      <= 1'b0;
              spi_div_cnt_q  <= bridge_ctrl_q[15:12];
              spi_bit_idx_q  <= 5'd24;
              spi_last_cmd_q <= {wdata_lat_q[31], 5'b00000, wdata_lat_q[17:8]};
              spi_shreg_tx_q <= {wdata_lat_q[31], 5'b00000, wdata_lat_q[17:8], wdata_lat_q[7:0]};
              spi_mosi_q     <= wdata_lat_q[31];
            end
          end
          default: ;
        endcase
      end else if (bvalid_q && s_axi_bready) begin
        bvalid_q <= 1'b0;
      end

      // -----------------------------------------------------------------------
      // AXI4-Lite Read Channel (1-cycle registered ARADDR stage for 100 MHz closure)
      // -----------------------------------------------------------------------
      if (s_axi_arvalid && !ar_pend_q && !rvalid_q) begin
        arready_q    <= 1'b1;
        araddr_lat_q <= s_axi_araddr[7:2];
        ar_pend_q    <= 1'b1;
      end

      if (ar_pend_q) begin
        ar_pend_q <= 1'b0;
        rvalid_q  <= 1'b1;
        case (araddr_lat_q)
          6'h00: rdata_q <= BRIDGE_ID_CONST;                                           // 0x00: BRIDGE_ID_VER
          6'h01: rdata_q <= bridge_ctrl_q;                                             // 0x04: BRIDGE_CTRL
          6'h02: rdata_q <= bridge_status_word;                                        // 0x08: BRIDGE_STATUS
          6'h03: rdata_q <= l_clk_freq_hz_sys;                                         // 0x0C: L_CLK_FREQ_HZ
          6'h04: rdata_q <= spi_status_word;                                           // 0x10: SPI_CMD_DATA
          6'h05: rdata_q <= ul_tx_cnt_sys;                                             // 0x14: UL_TX_SAMPLE_CNT
          6'h06: rdata_q <= ul_rx_cnt_sys;                                             // 0x18: UL_RX_SAMPLE_CNT
          6'h07: rdata_q <= dl_tx_cnt_sys;                                             // 0x1C: DL_TX_SAMPLE_CNT
          6'h08: rdata_q <= dl_rx_cnt_sys;                                             // 0x20: DL_RX_SAMPLE_CNT
          6'h09: rdata_q <= {4'd0, last_rx_ch1_iq_sys[23:12], 4'd0, last_rx_ch1_iq_sys[11:0]}; // 0x24: LAST_RX_CH1_IQ
          6'h0A: rdata_q <= {4'd0, last_rx_ch2_iq_sys[23:12], 4'd0, last_rx_ch2_iq_sys[11:0]}; // 0x28: LAST_RX_CH2_IQ
          6'h0B: rdata_q <= squelch_cfg_q;                                             // 0x2C: BRIDGE_SQUELCH_CFG
          6'h0C: rdata_q <= {4'd0, ch2_noise_avg_sys, 4'd0, ch1_noise_avg_sys};        // 0x30: BRIDGE_NOISE_EST
          6'h0D: rdata_q <= hil_ctrl_q;                                                // 0x34: HIL_CTRL
          6'h0E: rdata_q <= hil_doppler_cfg_q;                                         // 0x38: HIL_DOPPLER_CFG
          6'h0F: rdata_q <= {12'd0, hil_ramp_div_cfg_q};                              // 0x3C: HIL_RAMP_DIV_CFG
          6'h10: rdata_q <= {11'd0, hil_fade_cfg_q};                                  // 0x40: HIL_FADE_CFG
          6'h11: rdata_q <= {10'd0, hil_ul_fade_active_sys, hil_ul_inst_fade_q8_sys, hil_ul_inst_doppler_sys}; // 0x44: HIL_STATUS
          6'h12: rdata_q <= hil_ul_iq_cnt_sys;                                         // 0x48: HIL_UL_IQ_CNT
          6'h13: rdata_q <= hil_ul_pwr_sum_sys;                                        // 0x4C: HIL_UL_PWR_SUM
          6'h14: rdata_q <= hil_ul_pwr_cnt_sys;                                        // 0x50: HIL_UL_PWR_CNT
          6'h15: rdata_q <= hil_dl_pwr_sum_sys;                                        // 0x54: HIL_DL_PWR_SUM
          6'h16: rdata_q <= hil_dl_pwr_cnt_sys;                                        // 0x58: HIL_DL_PWR_CNT
          default: rdata_q <= 32'h0000_0000;
        endcase
      end else if (rvalid_q && s_axi_rready) begin
        rvalid_q <= 1'b0;
      end
    end
  end

  // ===========================================================================
  // 2. Physical AD9361 LVDS DDR Clock, Frame & Data Primitives (Z7035 Bank 35)
  // ===========================================================================
  wire rx_clk_ibuf_s;
  wire l_clk;
  wire rx_frame_ibuf_s;
  wire [5:0] rx_data_ibuf_s;

  wire [1:0] rx_frame_iddr_s;
  wire [5:0] rx_data_1_iddr_s; // Q1 (posedge l_clk)
  wire [5:0] rx_data_0_iddr_s; // Q2 (negedge l_clk)

  reg  [1:0] tx_clk_oddr_q;
  reg        tx_frame_oddr_q;
  reg  [5:0] tx_data_1_oddr_q; // D1 (posedge l_clk)
  reg  [5:0] tx_data_0_oddr_q; // D2 (negedge l_clk)
  (* SHREG_EXTRACT = "NO" *) reg [1:0] tx_clk_pad_q    = 2'b00;
  (* SHREG_EXTRACT = "NO" *) reg       tx_frame_pad_q  = 1'b0;
  (* SHREG_EXTRACT = "NO" *) reg [5:0] tx_data_1_pad_q = 6'd0;
  (* SHREG_EXTRACT = "NO" *) reg [5:0] tx_data_0_pad_q = 6'd0;
  always @(posedge l_clk) begin
    tx_clk_pad_q    <= tx_clk_oddr_q;
    tx_frame_pad_q  <= tx_frame_oddr_q;
    tx_data_1_pad_q <= tx_data_1_oddr_q;
    tx_data_0_pad_q <= tx_data_0_oddr_q;
  end

  wire tx_clk_obuf_s;
  wire tx_frame_obuf_s;
  wire [5:0] tx_data_obuf_s;

  // Receive Clock (AD9361 DATA_CLK): IBUFDS -> BUFG (matches ADI ad_data_clk.v)
  IBUFDS u_ibufds_rx_clk (
    .I  (rx_clk_in_p),
    .IB (rx_clk_in_n),
    .O  (rx_clk_ibuf_s)
  );

  BUFG u_bufg_rx_clk (
    .I  (rx_clk_ibuf_s),
    .O  (l_clk)
  );

  // Receive Frame: IBUFDS -> IDDR (SAME_EDGE_PIPELINED)
  IBUFDS u_ibufds_rx_frame (
    .I  (rx_frame_in_p),
    .IB (rx_frame_in_n),
    .O  (rx_frame_ibuf_s)
  );

  IDDR #(
    .DDR_CLK_EDGE ("SAME_EDGE_PIPELINED"),
    .INIT_Q1      (1'b0),
    .INIT_Q2      (1'b0),
    .SRTYPE       ("ASYNC")
  ) u_iddr_rx_frame (
    .CE (1'b1),
    .R  (1'b0),
    .S  (1'b0),
    .C  (l_clk),
    .D  (rx_frame_ibuf_s),
    .Q1 (rx_frame_iddr_s[1]),
    .Q2 (rx_frame_iddr_s[0])
  );

  // Receive Data [5:0]: IBUFDS -> IDDR (SAME_EDGE_PIPELINED)
  genvar gi;
  generate
    for (gi = 0; gi < 6; gi = gi + 1) begin : g_rx_lvds_lanes
      IBUFDS u_ibufds_rx_data (
        .I  (rx_data_in_p[gi]),
        .IB (rx_data_in_n[gi]),
        .O  (rx_data_ibuf_s[gi])
      );

      IDDR #(
        .DDR_CLK_EDGE ("SAME_EDGE_PIPELINED"),
        .INIT_Q1      (1'b0),
        .INIT_Q2      (1'b0),
        .SRTYPE       ("ASYNC")
      ) u_iddr_rx_data (
        .CE (1'b1),
        .R  (1'b0),
        .S  (1'b0),
        .C  (l_clk),
        .D  (rx_data_ibuf_s[gi]),
        .Q1 (rx_data_1_iddr_s[gi]),
        .Q2 (rx_data_0_iddr_s[gi])
      );
    end
  endgenerate

  // Transmit Clock (FB_CLK): ODDR (SAME_EDGE) -> OBUFDS
  ODDR #(
    .DDR_CLK_EDGE ("SAME_EDGE"),
    .INIT         (1'b0),
    .SRTYPE       ("ASYNC")
  ) u_oddr_tx_clk (
    .CE (1'b1),
    .R  (1'b0),
    .S  (1'b0),
    .C  (l_clk),
    .D1 (tx_clk_pad_q[1]),
    .D2 (tx_clk_pad_q[0]),
    .Q  (tx_clk_obuf_s)
  );

  OBUFDS u_obufds_tx_clk (
    .I  (tx_clk_obuf_s),
    .O  (tx_clk_out_p),
    .OB (tx_clk_out_n)
  );

  // Transmit Frame (TX_FRAME): ODDR (SAME_EDGE) -> OBUFDS
  ODDR #(
    .DDR_CLK_EDGE ("SAME_EDGE"),
    .INIT         (1'b0),
    .SRTYPE       ("ASYNC")
  ) u_oddr_tx_frame (
    .CE (1'b1),
    .R  (1'b0),
    .S  (1'b0),
    .C  (l_clk),
    .D1 (tx_frame_pad_q),
    .D2 (tx_frame_pad_q),
    .Q  (tx_frame_obuf_s)
  );

  OBUFDS u_obufds_tx_frame (
    .I  (tx_frame_obuf_s),
    .O  (tx_frame_out_p),
    .OB (tx_frame_out_n)
  );

  // Transmit Data [5:0]: ODDR (SAME_EDGE) -> OBUFDS
  generate
    for (gi = 0; gi < 6; gi = gi + 1) begin : g_tx_lvds_lanes
      ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE"),
        .INIT         (1'b0),
        .SRTYPE       ("ASYNC")
      ) u_oddr_tx_data (
        .CE (1'b1),
        .R  (1'b0),
        .S  (1'b0),
        .C  (l_clk),
        .D1 (tx_data_1_pad_q[gi]),
        .D2 (tx_data_0_pad_q[gi]),
        .Q  (tx_data_obuf_s[gi])
      );

      OBUFDS u_obufds_tx_data (
        .I  (tx_data_obuf_s[gi]),
        .O  (tx_data_out_p[gi]),
        .OB (tx_data_out_n[gi])
      );
    end
  endgenerate

  // ===========================================================================
  // 3. Live AD9361 DATA_CLK (l_clk) Frequency Counter (10 ms Gate in clk_sys)
  // ===========================================================================
  reg [23:0] l_clk_edge_cnt_q = 24'd0;
  reg [23:0] l_clk_gray_q     = 24'd0;
  wire [23:0] l_clk_edge_p1   = l_clk_edge_cnt_q + 24'd1;

  always @(posedge l_clk) begin
    l_clk_edge_cnt_q <= l_clk_edge_p1;
    l_clk_gray_q     <= l_clk_edge_p1 ^ (l_clk_edge_p1 >> 1);
  end

  (* ASYNC_REG = "TRUE" *) reg [23:0] l_clk_gray_meta_q, l_clk_gray_sync_q;
  reg [23:0] l_clk_bin_prev_q;
  reg [19:0] freq_gate_cnt_q;
  reg [31:0] l_clk_freq_hz_q;

  integer bi;
  reg [23:0] l_clk_bin_comb;
  always @(*) begin
    l_clk_bin_comb[23] = l_clk_gray_sync_q[23];
    for (bi = 22; bi >= 0; bi = bi - 1) begin
      l_clk_bin_comb[bi] = l_clk_bin_comb[bi + 1] ^ l_clk_gray_sync_q[bi];
    end
  end

  always @(posedge clk_sys or negedge rst_n) begin
    if (!rst_n) begin
      l_clk_gray_meta_q <= 24'd0;
      l_clk_gray_sync_q <= 24'd0;
      l_clk_bin_prev_q  <= 24'd0;
      freq_gate_cnt_q   <= 20'd0;
      l_clk_freq_hz_q   <= 32'd0;
    end else begin
      l_clk_gray_meta_q <= l_clk_gray_q;
      l_clk_gray_sync_q <= l_clk_gray_meta_q;
      // 1,000,000 cycles at 100 MHz = 10.0 ms gate window (multiply delta by 100 for Hz)
      if (freq_gate_cnt_q == 20'd999_999) begin
        freq_gate_cnt_q  <= 20'd0;
        l_clk_bin_prev_q <= l_clk_bin_comb;
        l_clk_freq_hz_q  <= (l_clk_bin_comb - l_clk_bin_prev_q) * 32'd100;
      end else begin
        freq_gate_cnt_q  <= freq_gate_cnt_q + 20'd1;
      end
    end
  end

  assign l_clk_freq_hz_sys = l_clk_freq_hz_q;
  assign l_clk_alive_sys   = (l_clk_freq_hz_q >= 32'd100_000);

  // ===========================================================================
  // 4. Synchronize Bridge Control & Active-High Reset into clk_adc_iq and l_clk
  //    (Registered sys_rst_req_q + active-high synchronizers eliminate LUTAR-1)
  // ===========================================================================
  reg sys_rst_req_q = 1'b1;
  always @(posedge clk_sys or negedge rst_n) begin
    if (!rst_n) begin
      sys_rst_req_q <= 1'b1;
    end else begin
      sys_rst_req_q <= fifo_clr_pulse_q;
    end
  end

  (* ASYNC_REG = "TRUE" *) reg rst_adc_meta_q = 1'b1, rst_adc_sync_q = 1'b1;
  (* max_fanout = 64 *)    reg rst_adc_tree_q = 1'b1;
  always @(posedge clk_adc_iq or posedge sys_rst_req_q) begin
    if (sys_rst_req_q) begin
      rst_adc_meta_q <= 1'b1;
      rst_adc_sync_q <= 1'b1;
      rst_adc_tree_q <= 1'b1;
    end else begin
      rst_adc_meta_q <= 1'b0;
      rst_adc_sync_q <= rst_adc_meta_q;
      rst_adc_tree_q <= rst_adc_sync_q;
    end
  end
  wire rst_adc = rst_adc_tree_q;

  (* ASYNC_REG = "TRUE" *) reg rst_l_meta_q = 1'b1, rst_l_sync_q = 1'b1;
  (* max_fanout = 32 *)    reg rst_l_tree_q = 1'b1;
  always @(posedge l_clk or posedge sys_rst_req_q) begin
    if (sys_rst_req_q) begin
      rst_l_meta_q <= 1'b1;
      rst_l_sync_q <= 1'b1;
      rst_l_tree_q <= 1'b1;
    end else begin
      rst_l_meta_q <= 1'b0;
      rst_l_sync_q <= rst_l_meta_q;
      rst_l_tree_q <= rst_l_sync_q;
    end
  end
  wire rst_l = rst_l_tree_q;

  (* ASYNC_REG = "TRUE" *) reg [4:0]  ctrl_l_meta_q      = 5'd0,  ctrl_l_sync_q      = 5'd0;
  (* max_fanout = 16 *)    reg [4:0]  ctrl_l_fan_q       = 5'd0;
  (* ASYNC_REG = "TRUE" *) reg [11:0] squelch_l_meta_q   = 12'd1, squelch_l_sync_q   = 12'd1;
  (* ASYNC_REG = "TRUE" *) reg [15:0] sq_cfg_l_meta_q    = 16'h2020, sq_cfg_l_sync_q  = 16'h2020;
  always @(posedge l_clk) begin
    ctrl_l_meta_q    <= bridge_ctrl_q[10:6]; // {rx_half_shift_ovr, rx_edge_swap, tx_clk_invert, fpga_io_loopback_en, mode_1r1t}
    ctrl_l_sync_q    <= ctrl_l_meta_q;
    ctrl_l_fan_q     <= ctrl_l_sync_q;
    squelch_l_meta_q <= bridge_ctrl_q[27:16];
    squelch_l_sync_q <= squelch_l_meta_q;
    sq_cfg_l_meta_q  <= squelch_cfg_q[15:0];
    sq_cfg_l_sync_q  <= sq_cfg_l_meta_q;
  end
  wire       sq_adaptive_en_l = sq_cfg_l_sync_q[0];
  wire       sq_bypass_l      = sq_cfg_l_sync_q[1];
  wire [1:0] sq_mult_shift_l  = sq_cfg_l_sync_q[5:4];
  wire [7:0] sq_hangover_l    = sq_cfg_l_sync_q[15:8];

  wire mode_1r1t_l         = ctrl_l_fan_q[0];
  wire fpga_loopback_l     = ctrl_l_fan_q[1];
  wire tx_clk_invert_l     = ctrl_l_fan_q[2];
  wire rx_edge_swap_l      = ctrl_l_fan_q[3];
  wire rx_half_shift_ovr_l = ctrl_l_fan_q[4];

  // ===========================================================================
  // 5. Dual-Clock Elastic Sample FIFOs (clk_adc_iq <-> l_clk)
  // ===========================================================================
  wire [11:0] egse_tx_i_12b   = egse_tx_i_dac_in[IQ_BUS_WIDTH-1 -: 12];
  wire [11:0] egse_tx_q_12b   = egse_tx_q_dac_in[IQ_BUS_WIDTH-1 -: 12];
  wire [11:0] flight_tx_i_12b = flight_tx_i_dac_in[IQ_BUS_WIDTH-1 -: 12];
  wire [11:0] flight_tx_q_12b = flight_tx_q_dac_in[IQ_BUS_WIDTH-1 -: 12];

  wire        ul_tx_fifo_empty_l, dl_tx_fifo_empty_l;
  wire        ul_tx_fifo_prog_full_adc, dl_tx_fifo_prog_full_adc;
  (* ASYNC_REG = "TRUE" *) reg [31:0] hil_ctrl_adc_meta_q      = 32'd0,       hil_ctrl_adc_sync_q      = 32'd0;
  (* ASYNC_REG = "TRUE" *) reg [31:0] hil_dopp_adc_meta_q      = 32'd0,       hil_dopp_adc_sync_q      = 32'd0;
  (* ASYNC_REG = "TRUE" *) reg [19:0] hil_ramp_adc_meta_q      = 20'd63,      hil_ramp_adc_sync_q      = 20'd63;
  (* ASYNC_REG = "TRUE" *) reg [20:0] hil_fade_adc_meta_q      = 21'h000100,  hil_fade_adc_sync_q      = 21'h000100;
  always @(posedge clk_adc_iq) begin
    hil_ctrl_adc_meta_q <= hil_ctrl_q;         hil_ctrl_adc_sync_q <= hil_ctrl_adc_meta_q;
    hil_dopp_adc_meta_q <= hil_doppler_cfg_q;  hil_dopp_adc_sync_q <= hil_dopp_adc_meta_q;
    hil_ramp_adc_meta_q <= hil_ramp_div_cfg_q; hil_ramp_adc_sync_q <= hil_ramp_adc_meta_q;
    hil_fade_adc_meta_q <= hil_fade_cfg_q;     hil_fade_adc_sync_q <= hil_fade_adc_meta_q;
  end

  wire       hil_en_adc        = hil_ctrl_adc_sync_q[0];
  wire       hil_rf_bypass_adc = hil_ctrl_adc_sync_q[1];
  wire       hil_dl_en_adc     = hil_ctrl_adc_sync_q[2];
  wire       hil_soft_rst_adc  = hil_ctrl_adc_sync_q[31];

  // Dedicated HIL reset synchronized to clk_adc_iq (active-high tree avoids LUT1 inverter)
  (* ASYNC_REG = "TRUE" *) reg rst_hil_meta_q = 1'b1, rst_hil_sync_q = 1'b1;
  (* max_fanout = 64 *)    reg rst_hil_tree_q = 1'b1;
  always @(posedge clk_adc_iq or negedge rst_n) begin
    if (!rst_n) begin
      rst_hil_meta_q <= 1'b1;
      rst_hil_sync_q <= 1'b1;
      rst_hil_tree_q <= 1'b1;
    end else begin
      rst_hil_meta_q <= hil_soft_rst_adc;
      rst_hil_sync_q <= rst_hil_meta_q;
      rst_hil_tree_q <= rst_hil_sync_q;
    end
  end
  wire rst_hil_n_sync_q = ~rst_hil_tree_q;

  assign egse_tx_iq_ready_out   = (hil_en_adc && hil_rf_bypass_adc) ? 1'b1 : !ul_tx_fifo_prog_full_adc;
  assign flight_tx_iq_ready_out = (hil_en_adc && hil_rf_bypass_adc) ? 1'b1 : !dl_tx_fifo_prog_full_adc;
  wire [2:0]         tx_dig_shift_adc   = hil_fade_adc_sync_q[19:17];
  wire               hil_bypass_flush_adc = hil_fade_adc_sync_q[20];
  wire signed [11:0] egse_tx_i_att_w    = $signed(egse_tx_i_12b) >>> tx_dig_shift_adc;
  wire signed [11:0] egse_tx_q_att_w    = $signed(egse_tx_q_12b) >>> tx_dig_shift_adc;
  wire [11:0]        egse_tx_i_nz       = ((egse_tx_i_att_w == 12'd0) && (egse_tx_q_att_w == 12'd0)) ? 12'd1 : egse_tx_i_att_w;
  wire signed [11:0] flight_tx_i_att_w  = $signed(flight_tx_i_12b) >>> tx_dig_shift_adc;
  wire signed [11:0] flight_tx_q_att_w  = $signed(flight_tx_q_12b) >>> tx_dig_shift_adc;
  wire [11:0]        flight_tx_i_nz     = ((flight_tx_i_att_w == 12'd0) && (flight_tx_q_att_w == 12'd0)) ? 12'd1 : flight_tx_i_att_w;

  wire        ul_tx_fifo_rd_en_l, dl_tx_fifo_rd_en_l;
  wire [23:0] ul_tx_fifo_dout_l,  dl_tx_fifo_dout_l;

  ad9361_async_sample_fifo #(
    .DATA_WIDTH (24),
    .ADDR_BITS  (TX_FIFO_ADDR_BITS)
  ) u_ul_tx_sample_fifo (
    .wr_clk       (clk_adc_iq),
    .wr_rst       (rst_adc),
    .wr_en        (egse_tx_iq_valid_in && !(hil_en_adc && hil_rf_bypass_adc)),
    .wr_data      ({egse_tx_q_att_w, egse_tx_i_nz}),
    .wr_full      (),
    .wr_prog_full (ul_tx_fifo_prog_full_adc),
    .rd_clk   (l_clk),
    .rd_rst   (rst_l),
    .rd_en    (ul_tx_fifo_rd_en_l),
    .rd_data  (ul_tx_fifo_dout_l),
    .rd_empty (ul_tx_fifo_empty_l)
  );

  ad9361_async_sample_fifo #(
    .DATA_WIDTH (24),
    .ADDR_BITS  (TX_FIFO_ADDR_BITS)
  ) u_dl_tx_sample_fifo (
    .wr_clk       (clk_adc_iq),
    .wr_rst       (rst_adc),
    .wr_en        (flight_tx_iq_valid_in && !(hil_en_adc && hil_rf_bypass_adc)),
    .wr_data      ({flight_tx_q_att_w, flight_tx_i_nz}),
    .wr_full      (),
    .wr_prog_full (dl_tx_fifo_prog_full_adc),
    .rd_clk   (l_clk),
    .rd_rst   (rst_l),
    .rd_en    (dl_tx_fifo_rd_en_l),
    .rd_data  (dl_tx_fifo_dout_l),
    .rd_empty (dl_tx_fifo_empty_l)
  );

  // ===========================================================================
  // 6. AD9361 LVDS DDR Transmit Serializer (Exact ADI axi_ad9361_lvds_if Timing)
  // ===========================================================================
  reg [1:0]  tx_data_sel_q = 2'd0;
  reg [47:0] tx_data_48_q  = 48'd0;

  wire tx_frame_end_l = mode_1r1t_l ? (tx_data_sel_q[0] == 1'b1) : (tx_data_sel_q == 2'd3);

  assign ul_tx_fifo_rd_en_l = tx_frame_end_l && !ul_tx_fifo_empty_l;
  assign dl_tx_fifo_rd_en_l = tx_frame_end_l && !dl_tx_fifo_empty_l &&
                              (!mode_1r1t_l || ul_tx_fifo_empty_l);

  reg [31:0] ul_tx_cnt_l_q = 32'd0;
  reg [31:0] dl_tx_cnt_l_q = 32'd0;

  always @(posedge l_clk or posedge rst_l) begin
    if (rst_l) begin
      tx_data_sel_q    <= 2'd0;
      tx_data_48_q     <= 48'd0;
      tx_clk_oddr_q    <= 2'b10;
      tx_frame_oddr_q  <= 1'b0;
      tx_data_0_oddr_q <= 6'd0;
      tx_data_1_oddr_q <= 6'd0;
      ul_tx_cnt_l_q    <= 32'd0;
      dl_tx_cnt_l_q    <= 32'd0;
    end else begin
      if (tx_frame_end_l) begin
        tx_data_sel_q <= 2'd0;
        if (mode_1r1t_l) begin
          if (!ul_tx_fifo_empty_l) begin
            tx_data_48_q[23:0] <= ul_tx_fifo_dout_l;
            ul_tx_cnt_l_q      <= ul_tx_cnt_l_q + 32'd1;
          end else if (!dl_tx_fifo_empty_l) begin
            tx_data_48_q[23:0] <= dl_tx_fifo_dout_l;
            dl_tx_cnt_l_q      <= dl_tx_cnt_l_q + 32'd1;
          end else begin
            tx_data_48_q[23:0] <= 24'd0;
          end
          tx_data_48_q[47:24] <= 24'd0;
        end else begin
          if (!ul_tx_fifo_empty_l) begin
            tx_data_48_q[23:0] <= ul_tx_fifo_dout_l;
            ul_tx_cnt_l_q      <= ul_tx_cnt_l_q + 32'd1;
          end else begin
            tx_data_48_q[23:0] <= 24'd0;
          end
          if (!dl_tx_fifo_empty_l) begin
            tx_data_48_q[47:24] <= dl_tx_fifo_dout_l;
            dl_tx_cnt_l_q       <= dl_tx_cnt_l_q + 32'd1;
          end else begin
            tx_data_48_q[47:24] <= 24'd0;
          end
        end
      end else begin
        tx_data_sel_q <= tx_data_sel_q + 2'd1;
      end

      tx_clk_oddr_q <= tx_clk_invert_l ? 2'b01 : 2'b10;

      case ({mode_1r1t_l, tx_data_sel_q})
        3'b000: begin
          tx_frame_oddr_q  <= 1'b1;
          tx_data_0_oddr_q <= tx_data_48_q[11:6];  // I1[11:6]
          tx_data_1_oddr_q <= tx_data_48_q[23:18]; // Q1[11:6]
        end
        3'b001: begin
          tx_frame_oddr_q  <= 1'b1;
          tx_data_0_oddr_q <= tx_data_48_q[5:0];   // I1[5:0]
          tx_data_1_oddr_q <= tx_data_48_q[17:12]; // Q1[5:0]
        end
        3'b010: begin
          tx_frame_oddr_q  <= 1'b0;
          tx_data_0_oddr_q <= tx_data_48_q[35:30]; // I2[11:6]
          tx_data_1_oddr_q <= tx_data_48_q[47:42]; // Q2[11:6]
        end
        3'b011: begin
          tx_frame_oddr_q  <= 1'b0;
          tx_data_0_oddr_q <= tx_data_48_q[29:24]; // I2[5:0]
          tx_data_1_oddr_q <= tx_data_48_q[41:36]; // Q2[5:0]
        end
        3'b100: begin
          tx_frame_oddr_q  <= 1'b1;
          tx_data_0_oddr_q <= tx_data_48_q[11:6];  // I1[11:6]
          tx_data_1_oddr_q <= tx_data_48_q[23:18]; // Q1[11:6]
        end
        3'b101: begin
          tx_frame_oddr_q  <= 1'b0;
          tx_data_0_oddr_q <= tx_data_48_q[5:0];   // I1[5:0]
          tx_data_1_oddr_q <= tx_data_48_q[17:12]; // Q1[5:0]
        end
        default: begin
          tx_frame_oddr_q  <= 1'b0;
          tx_data_0_oddr_q <= 6'd0;
          tx_data_1_oddr_q <= 6'd0;
        end
      endcase
    end
  end

  // ===========================================================================
  // 7. AD9361 LVDS DDR Receive Deserializer, Auto-0.5UI Phase Tracker &
  //    250 MHz 2-Stage Pipelined Magnitude Squelch + FIFO Write Engine
  // ===========================================================================
  reg [5:0] rx_d0_prev_q      = 6'd0;
  reg       rx_f0_prev_q      = 1'b0;
  reg       auto_half_shift_q = 1'b0;

  always @(posedge l_clk or posedge rst_l) begin
    if (rst_l) begin
      rx_d0_prev_q      <= 6'd0;
      rx_f0_prev_q      <= 1'b0;
      auto_half_shift_q <= 1'b0;
    end else begin
      rx_d0_prev_q <= rx_data_0_iddr_s;
      rx_f0_prev_q <= rx_frame_iddr_s[0];
      // If unshifted {Q1, Q2} has intra-cycle frame transition (Q1 != Q2) while
      // half-shifted {Q2_prev, Q1} is stable, lock onto half-cycle shifted pairing!
      if ((rx_frame_iddr_s[1] ^ rx_frame_iddr_s[0]) && !(rx_f0_prev_q ^ rx_frame_iddr_s[1])) begin
        auto_half_shift_q <= 1'b1;
      end else if (!(rx_frame_iddr_s[1] ^ rx_frame_iddr_s[0]) && (rx_f0_prev_q ^ rx_frame_iddr_s[1])) begin
        auto_half_shift_q <= 1'b0;
      end
    end
  end

  wire use_half_shift = rx_half_shift_ovr_l ? 1'b1 : auto_half_shift_q;
  reg  use_half_shift_l_q = 1'b0;
  always @(posedge l_clk or posedge rst_l) begin
    if (rst_l) use_half_shift_l_q <= 1'b0;
    else       use_half_shift_l_q <= use_half_shift;
  end

  wire [1:0] rx_frame_raw = use_half_shift ? {rx_f0_prev_q, rx_frame_iddr_s[1]} : rx_frame_iddr_s;
  wire [5:0] rx_d1_raw    = use_half_shift ? rx_d0_prev_q     : rx_data_1_iddr_s;
  wire [5:0] rx_d0_raw    = use_half_shift ? rx_data_1_iddr_s : rx_data_0_iddr_s;

  wire [1:0] rx_frame_aligned = rx_edge_swap_l ? {rx_frame_raw[0], rx_frame_raw[1]} : rx_frame_raw;
  wire [5:0] rx_d1_aligned    = rx_edge_swap_l ? rx_d0_raw : rx_d1_raw;
  wire [5:0] rx_d0_aligned    = rx_edge_swap_l ? rx_d1_raw : rx_d0_raw;

  wire [1:0] rx_frame_s = fpga_loopback_l ? {tx_frame_oddr_q, tx_frame_oddr_q} : rx_frame_aligned;
  wire [5:0] rx_data_1_s = fpga_loopback_l ? tx_data_1_oddr_q : rx_d1_aligned;
  wire [5:0] rx_data_0_s = fpga_loopback_l ? tx_data_0_oddr_q : rx_d0_aligned;

  reg [1:0]  rx_frame_d_q  = 2'd0;
  reg [5:0]  rx_data_1_d_q = 6'd0;
  reg [5:0]  rx_data_0_d_q = 6'd0;

  reg        adc_valid_p_q        = 1'b0;
  reg [47:0] adc_data_p_q         = 48'd0;
  reg        rx_frame_lock_l_q    = 1'b0;
  reg [15:0] rx_frame_err_cnt_l_q = 16'd0;

  always @(posedge l_clk or posedge rst_l) begin
    if (rst_l) begin
      rx_frame_d_q         <= 2'd0;
      rx_data_1_d_q        <= 6'd0;
      rx_data_0_d_q        <= 6'd0;
      adc_valid_p_q        <= 1'b0;
      adc_data_p_q         <= 48'd0;
      rx_frame_lock_l_q    <= 1'b0;
      rx_frame_err_cnt_l_q <= 16'd0;
    end else begin
      rx_frame_d_q  <= rx_frame_s;
      rx_data_1_d_q <= rx_data_1_s;
      rx_data_0_d_q <= rx_data_0_s;

      if (^rx_frame_s) begin
        if (rx_frame_err_cnt_l_q != 16'hFFFF) begin
          rx_frame_err_cnt_l_q <= rx_frame_err_cnt_l_q + 16'd1;
        end
      end

      case ({mode_1r1t_l, rx_frame_s, rx_frame_d_q})
        5'b01111: begin
          adc_valid_p_q       <= 1'b0;
          adc_data_p_q[23:12] <= {rx_data_1_d_q, rx_data_1_s}; // Q1[11:0]
          adc_data_p_q[11: 0] <= {rx_data_0_d_q, rx_data_0_s}; // I1[11:0]
        end
        5'b00000: begin
          adc_valid_p_q       <= 1'b1;
          adc_data_p_q[47:36] <= {rx_data_1_d_q, rx_data_1_s}; // Q2[11:0]
          adc_data_p_q[35:24] <= {rx_data_0_d_q, rx_data_0_s}; // I2[11:0]
          rx_frame_lock_l_q   <= 1'b1;
        end
        5'b10011: begin
          adc_valid_p_q       <= 1'b1;
          adc_data_p_q[47:24] <= 24'd0;
          adc_data_p_q[23:12] <= {rx_data_1_d_q, rx_data_1_s}; // Q1[11:0]
          adc_data_p_q[11: 0] <= {rx_data_0_d_q, rx_data_0_s}; // I1[11:0]
          rx_frame_lock_l_q   <= 1'b1;
        end
        default: begin
          adc_valid_p_q <= 1'b0;
        end
      endcase
    end
  end

  // ---------------------------------------------------------------------------
  // Pipeline Stage 0b (l_clk): Dedicated 1-cycle IO-to-fabric retiming stage
  // Decouples cross-die routing from LVDS I/O bank (adc_data_p_q) to 12-bit abs()
  // ---------------------------------------------------------------------------
  reg        adc_valid_p2_q = 1'b0;
  reg [47:0] adc_data_p2_q  = 48'd0;

  always @(posedge l_clk or posedge rst_l) begin
    if (rst_l) begin
      adc_valid_p2_q <= 1'b0;
      adc_data_p2_q  <= 48'd0;
    end else begin
      adc_valid_p2_q <= adc_valid_p_q;
      adc_data_p2_q  <= adc_data_p_q;
    end
  end

  // ---------------------------------------------------------------------------
  // Pipeline Stage 1 (l_clk): Register 12-bit Absolute Values (3 CARRY4 levels)
  // ---------------------------------------------------------------------------
  wire [11:0] rx_i1_s = adc_data_p2_q[11:0];
  wire [11:0] rx_q1_s = adc_data_p2_q[23:12];
  wire [11:0] rx_i2_s = adc_data_p2_q[35:24];
  wire [11:0] rx_q2_s = adc_data_p2_q[47:36];

  reg        adc_valid_s1_q = 1'b0;
  reg [47:0] adc_data_s1_q  = 48'd0;
  reg [11:0] abs_i1_q       = 12'd0;
  reg [11:0] abs_q1_q       = 12'd0;
  reg [11:0] abs_i2_q       = 12'd0;
  reg [11:0] abs_q2_q       = 12'd0;

  always @(posedge l_clk or posedge rst_l) begin
    if (rst_l) begin
      adc_valid_s1_q <= 1'b0;
      adc_data_s1_q  <= 48'd0;
      abs_i1_q       <= 12'd0;
      abs_q1_q       <= 12'd0;
      abs_i2_q       <= 12'd0;
      abs_q2_q       <= 12'd0;
    end else begin
      adc_valid_s1_q <= adc_valid_p2_q;
      adc_data_s1_q  <= adc_data_p2_q;
      abs_i1_q       <= rx_i1_s[11] ? (12'd0 - rx_i1_s) : rx_i1_s;
      abs_q1_q       <= rx_q1_s[11] ? (12'd0 - rx_q1_s) : rx_q1_s;
      abs_i2_q       <= rx_i2_s[11] ? (12'd0 - rx_i2_s) : rx_i2_s;
      abs_q2_q       <= rx_q2_s[11] ? (12'd0 - rx_q2_s) : rx_q2_s;
    end
  end

  // ---------------------------------------------------------------------------
  // Pipeline Stage 2 & 3 (l_clk): Decoupled Magnitude / Threshold Comparator
  // Stage (s2_q) -> Hangover & FIFO Gate Stage (s3_q) (<=4 logic levels/stage)
  // ---------------------------------------------------------------------------
  reg [17:0] ch1_noise_acc_q    = 18'd0; // 64 * moving-average idle peak
  reg [17:0] ch2_noise_acc_q    = 18'd0;
  reg        adc_valid_s2_q     = 1'b0;
  reg [47:0] adc_data_s2_q      = 48'd0;
  reg        ch1_above_sq_s2_q  = 1'b0;
  reg        ch2_above_sq_s2_q  = 1'b0;
  reg [11:0] ch1_mag_s2_q       = 12'd0;
  reg [11:0] ch2_mag_s2_q       = 12'd0;
  reg        ch1_noise_upd_s3_q = 1'b0;
  reg        ch2_noise_upd_s3_q = 1'b0;
  reg [11:0] ch1_mag_s3_q       = 12'd0;
  reg [11:0] ch2_mag_s3_q       = 12'd0;
  reg [11:0] ch1_eff_thresh_q   = 12'd1;
  reg [11:0] ch2_eff_thresh_q   = 12'd1;
  reg [7:0]  ch1_hangover_q     = 8'd0;
  reg [7:0]  ch2_hangover_q     = 8'd0;

  wire [11:0] ch1_mag_s1        = (abs_i1_q >= abs_q1_q) ? abs_i1_q : abs_q1_q;
  wire [11:0] ch2_mag_s1        = (abs_i2_q >= abs_q2_q) ? abs_i2_q : abs_q2_q;
  wire [11:0] ch1_noise_avg_l   = ch1_noise_acc_q[17:6];
  wire [11:0] ch2_noise_avg_l   = ch2_noise_acc_q[17:6];

  wire [13:0] ch1_scaled_noise  = ({2'd0, ch1_noise_avg_l} << sq_mult_shift_l);
  wire [13:0] ch2_scaled_noise  = ({2'd0, ch2_noise_avg_l} << sq_mult_shift_l);
  wire [11:0] ch1_adapt_sat     = (|ch1_scaled_noise[13:12]) ? 12'd2047 : ch1_scaled_noise[11:0];
  wire [11:0] ch2_adapt_sat     = (|ch2_scaled_noise[13:12]) ? 12'd2047 : ch2_scaled_noise[11:0];

  // Parallelized max(|I|,|Q|) >= thresh comparison avoids chaining two 12b CARRY4 trees
  wire ch1_above_squelch_s1     = (abs_i1_q >= ch1_eff_thresh_q) || (abs_q1_q >= ch1_eff_thresh_q);
  wire ch2_above_squelch_s1     = (abs_i2_q >= ch2_eff_thresh_q) || (abs_q2_q >= ch2_eff_thresh_q);

  wire ul_rx_pass_s2 = adc_valid_s2_q && (sq_bypass_l || ch1_above_sq_s2_q || (ch1_hangover_q != 8'd0));
  wire dl_rx_pass_s2 = adc_valid_s2_q && (sq_bypass_l ||
                       (mode_1r1t_l ? (ch1_above_sq_s2_q || (ch1_hangover_q != 8'd0))
                                    : (ch2_above_sq_s2_q || (ch2_hangover_q != 8'd0))));

  reg        ul_rx_wr_en_l_q   = 1'b0;
  reg [23:0] ul_rx_wr_data_l_q = 24'd0;
  reg        dl_rx_wr_en_l_q   = 1'b0;
  reg [23:0] dl_rx_wr_data_l_q = 24'd0;

  reg [31:0] ul_rx_cnt_l_q      = 32'd0;
  reg [31:0] dl_rx_cnt_l_q      = 32'd0;
  reg [23:0] last_rx_ch1_iq_l_q = 24'd0;
  reg [23:0] last_rx_ch2_iq_l_q = 24'd0;

  always @(posedge l_clk or posedge rst_l) begin
    if (rst_l) begin
      ch1_noise_acc_q    <= 18'd0;
      ch2_noise_acc_q    <= 18'd0;
      adc_valid_s2_q     <= 1'b0;
      adc_data_s2_q      <= 48'd0;
      ch1_above_sq_s2_q  <= 1'b0;
      ch2_above_sq_s2_q  <= 1'b0;
      ch1_mag_s2_q       <= 12'd0;
      ch2_mag_s2_q       <= 12'd0;
      ch1_noise_upd_s3_q <= 1'b0;
      ch2_noise_upd_s3_q <= 1'b0;
      ch1_mag_s3_q       <= 12'd0;
      ch2_mag_s3_q       <= 12'd0;
      ch1_eff_thresh_q   <= 12'd1;
      ch2_eff_thresh_q   <= 12'd1;
      ch1_hangover_q     <= 8'd0;
      ch2_hangover_q     <= 8'd0;
      ul_rx_wr_en_l_q    <= 1'b0;
      ul_rx_wr_data_l_q  <= 24'd0;
      dl_rx_wr_en_l_q    <= 1'b0;
      dl_rx_wr_data_l_q  <= 24'd0;
      ul_rx_cnt_l_q      <= 32'd0;
      dl_rx_cnt_l_q      <= 32'd0;
      last_rx_ch1_iq_l_q <= 24'd0;
      last_rx_ch2_iq_l_q <= 24'd0;
    end else begin
      ch1_eff_thresh_q <= (sq_adaptive_en_l && (ch1_adapt_sat > squelch_l_sync_q)) ? ch1_adapt_sat : squelch_l_sync_q;
      ch2_eff_thresh_q <= (sq_adaptive_en_l && (ch2_adapt_sat > squelch_l_sync_q)) ? ch2_adapt_sat : squelch_l_sync_q;

      // Stage 2: Register threshold comparison & peak magnitude (<=4 logic levels)
      adc_valid_s2_q    <= adc_valid_s1_q;
      adc_data_s2_q     <= adc_data_s1_q;
      ch1_above_sq_s2_q <= ch1_above_squelch_s1;
      ch2_above_sq_s2_q <= ch2_above_squelch_s1;
      ch1_mag_s2_q      <= ch1_mag_s1;
      ch2_mag_s2_q      <= ch2_mag_s1;

      // Stage 3: Evaluate hangover counters & noise update enable from registered s2_q
      ch1_noise_upd_s3_q <= adc_valid_s2_q && !ch1_above_sq_s2_q && (ch1_hangover_q == 8'd0);
      ch2_noise_upd_s3_q <= adc_valid_s2_q && !ch2_above_sq_s2_q && (ch2_hangover_q == 8'd0);
      ch1_mag_s3_q       <= ch1_mag_s2_q;
      ch2_mag_s3_q       <= ch2_mag_s2_q;

      if (adc_valid_s2_q) begin
        if (ch1_above_sq_s2_q) begin
          ch1_hangover_q <= sq_hangover_l;
        end else if (ch1_hangover_q != 8'd0) begin
          ch1_hangover_q <= ch1_hangover_q - 8'd1;
        end

        if (ch2_above_sq_s2_q) begin
          ch2_hangover_q <= sq_hangover_l;
        end else if (ch2_hangover_q != 8'd0) begin
          ch2_hangover_q <= ch2_hangover_q - 8'd1;
        end
      end

      if (ch1_noise_upd_s3_q) begin
        ch1_noise_acc_q <= ch1_noise_acc_q - {6'd0, ch1_noise_acc_q[17:6]} + {6'd0, ch1_mag_s3_q};
      end
      if (ch2_noise_upd_s3_q) begin
        ch2_noise_acc_q <= ch2_noise_acc_q - {6'd0, ch2_noise_acc_q[17:6]} + {6'd0, ch2_mag_s3_q};
      end

      ul_rx_wr_en_l_q   <= ul_rx_pass_s2;
      ul_rx_wr_data_l_q <= adc_data_s2_q[23:0];
      dl_rx_wr_en_l_q   <= dl_rx_pass_s2;
      dl_rx_wr_data_l_q <= mode_1r1t_l ? adc_data_s2_q[23:0] : adc_data_s2_q[47:24];

      if (ul_rx_wr_en_l_q) begin
        ul_rx_cnt_l_q      <= ul_rx_cnt_l_q + 32'd1;
        last_rx_ch1_iq_l_q <= {ul_rx_wr_data_l_q[11:0], ul_rx_wr_data_l_q[23:12]};
      end
      if (dl_rx_wr_en_l_q) begin
        dl_rx_cnt_l_q      <= dl_rx_cnt_l_q + 32'd1;
        last_rx_ch2_iq_l_q <= {dl_rx_wr_data_l_q[11:0], dl_rx_wr_data_l_q[23:12]};
      end
    end
  end

  wire        ul_rx_fifo_empty_adc, dl_rx_fifo_empty_adc;
  wire [23:0] ul_rx_fifo_dout_adc,  dl_rx_fifo_dout_adc;

  ad9361_async_sample_fifo #(
    .DATA_WIDTH (24),
    .ADDR_BITS  (RX_FIFO_ADDR_BITS)
  ) u_ul_rx_sample_fifo (
    .wr_prog_full (),
    .wr_clk   (l_clk),
    .wr_rst   (rst_l),
    .wr_en    (ul_rx_wr_en_l_q),
    .wr_data  (ul_rx_wr_data_l_q),
    .wr_full  (),
    .rd_clk   (clk_adc_iq),
    .rd_rst   (rst_adc),
    .rd_en    (!ul_rx_fifo_empty_adc),
    .rd_data  (ul_rx_fifo_dout_adc),
    .rd_empty (ul_rx_fifo_empty_adc)
  );

  ad9361_async_sample_fifo #(
    .DATA_WIDTH (24),
    .ADDR_BITS  (RX_FIFO_ADDR_BITS)
  ) u_dl_rx_sample_fifo (
    .wr_prog_full (),
    .wr_clk   (l_clk),
    .wr_rst   (rst_l),
    .wr_en    (dl_rx_wr_en_l_q),
    .wr_data  (dl_rx_wr_data_l_q),
    .wr_full  (),
    .rd_clk   (clk_adc_iq),
    .rd_rst   (rst_adc),
    .rd_en    (!dl_rx_fifo_empty_adc),
    .rd_data  (dl_rx_fifo_dout_adc),
    .rd_empty (dl_rx_fifo_empty_adc)
  );

  // Register RX outputs in clk_adc_iq domain (12-bit MSB-aligned in 16-bit bus)
  reg signed [IQ_BUS_WIDTH-1:0] flight_rx_i_q, flight_rx_q_q;
  reg                           flight_rx_vld_q;
  reg signed [IQ_BUS_WIDTH-1:0] egse_rx_i_q, egse_rx_q_q;
  reg                           egse_rx_vld_q;

  always @(posedge clk_adc_iq or posedge rst_adc) begin
    if (rst_adc) begin
      flight_rx_i_q   <= {IQ_BUS_WIDTH{1'b0}};
      flight_rx_q_q   <= {IQ_BUS_WIDTH{1'b0}};
      flight_rx_vld_q <= 1'b0;
      egse_rx_i_q     <= {IQ_BUS_WIDTH{1'b0}};
      egse_rx_q_q     <= {IQ_BUS_WIDTH{1'b0}};
      egse_rx_vld_q   <= 1'b0;
    end else begin
      if (!ul_rx_fifo_empty_adc) begin
        flight_rx_i_q   <= {ul_rx_fifo_dout_adc[11:0], 4'b0000};
        flight_rx_q_q   <= {ul_rx_fifo_dout_adc[23:12], 4'b0000};
        flight_rx_vld_q <= 1'b1;
      end else begin
        flight_rx_vld_q <= 1'b0;
      end

      if (!dl_rx_fifo_empty_adc) begin
        egse_rx_i_q   <= {dl_rx_fifo_dout_adc[11:0], 4'b0000};
        egse_rx_q_q   <= {dl_rx_fifo_dout_adc[23:12], 4'b0000};
        egse_rx_vld_q <= 1'b1;
      end else begin
        egse_rx_vld_q <= 1'b0;
      end
    end
  end

  // ===========================================================================
  // 7B. Optional AXI4-Lite Controlled PL HIL Space Flight Channel Emulators
  // ===========================================================================
  wire signed [11:0] hil_ul_tx_i_w = hil_rf_bypass_adc ? egse_tx_i_12b          : ul_rx_fifo_dout_adc[11:0];
  wire signed [11:0] hil_ul_tx_q_w = hil_rf_bypass_adc ? egse_tx_q_12b          : ul_rx_fifo_dout_adc[23:12];
  wire               hil_ul_tx_v_w = hil_rf_bypass_adc ? egse_tx_iq_valid_in    : !ul_rx_fifo_empty_adc;

  wire signed [11:0] hil_dl_tx_i_w = hil_rf_bypass_adc ? flight_tx_i_12b        : dl_rx_fifo_dout_adc[11:0];
  wire signed [11:0] hil_dl_tx_q_w = hil_rf_bypass_adc ? flight_tx_q_12b        : dl_rx_fifo_dout_adc[23:12];
  wire               hil_dl_tx_v_w = hil_rf_bypass_adc ? flight_tx_iq_valid_in  : !dl_rx_fifo_empty_adc;

  reg signed [11:0] hil_ul_i_p1_q    = 12'sd0;
  reg signed [11:0] hil_ul_q_p1_q    = 12'sd0;
  reg               hil_ul_v_p1_q    = 1'b0;
  reg signed [11:0] hil_dl_i_p1_q    = 12'sd0;
  reg signed [11:0] hil_dl_q_p1_q    = 12'sd0;
  reg               hil_dl_v_p1_q    = 1'b0;
  wire signed [11:0] hil_ul_rx_i_w, hil_ul_rx_q_w;
  wire               hil_ul_rx_v_w;
  wire signed [11:0] hil_dl_rx_i_w, hil_dl_rx_q_w;
  wire               hil_dl_rx_v_w;
  wire signed [11:0] hil_ul_inst_doppler_adc;
  wire [8:0]         hil_ul_inst_fade_q8_adc;
  wire               hil_ul_fade_active_adc;
  wire [31:0]        hil_ul_iq_cnt_adc;

  ccsds_space_flight_channel_model u_hil_ul_chan (
    .clk                       (clk_adc_iq),
    .rst_n                     (rst_hil_n_sync_q),
    .chan_mode_cfg             (hil_ctrl_adc_sync_q[4:3]),
    .awgn_sigma_cfg            (hil_ctrl_adc_sync_q[19:12]),
    .phase_invert_180_cfg      (hil_ctrl_adc_sync_q[11]),
    .doppler_init_step_cfg     (hil_dopp_adc_sync_q[11:0]),
    .doppler_rate_cfg          (hil_dopp_adc_sync_q[19:12]),
    .doppler_ramp_en_cfg       (hil_ctrl_adc_sync_q[5]),
    .doppler_ramp_div_cfg      (hil_ramp_adc_sync_q),
    .prop_delay_samples_cfg    (hil_ctrl_adc_sync_q[23:20]),
    .rician_multipath_en_cfg   (hil_ctrl_adc_sync_q[6]),
    .multipath_atten_shift_cfg (hil_ctrl_adc_sync_q[26:24]),
    .multipath_doppler_step_cfg(hil_dopp_adc_sync_q[31:20]),
    .multipath_delay_tap_cfg   (hil_ctrl_adc_sync_q[30:27]),
    .deep_fade_en_cfg          (hil_ctrl_adc_sync_q[7]),
    .fade_gain_q8_cfg          (hil_fade_adc_sync_q[8:0]),
    .fade_ramp_rate_cfg        (hil_fade_adc_sync_q[16:9]),
    .phase_noise_en_cfg        (hil_ctrl_adc_sync_q[8]),
    .pa_nonlin_en_cfg          (hil_ctrl_adc_sync_q[9]),
    .iq_imbalance_en_cfg       (hil_ctrl_adc_sync_q[10]),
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
    .tx_i_in                   (hil_ul_i_p1_q),
    .tx_q_in                   (hil_ul_q_p1_q),
    .tx_iq_valid_in            (hil_ul_v_p1_q),
    .rx_i_out                  (hil_ul_rx_i_w),
    .rx_q_out                  (hil_ul_rx_q_w),
    .rx_iq_valid_out           (hil_ul_rx_v_w),
    .inst_doppler_step_out     (hil_ul_inst_doppler_adc),
    .inst_fade_gain_q8_out     (hil_ul_inst_fade_q8_adc),
    .total_iq_samples_out      (hil_ul_iq_cnt_adc),
    .injected_byte_errs_out    (),
    .passed_bytes_out          (),
    .fade_active_out           (hil_ul_fade_active_adc)
  );

  ccsds_space_flight_channel_model u_hil_dl_chan (
    .clk                       (clk_adc_iq),
    .rst_n                     (rst_hil_n_sync_q),
    .chan_mode_cfg             (hil_ctrl_adc_sync_q[4:3]),
    .awgn_sigma_cfg            (hil_ctrl_adc_sync_q[19:12]),
    .phase_invert_180_cfg      (hil_ctrl_adc_sync_q[11]),
    .doppler_init_step_cfg     (hil_dopp_adc_sync_q[11:0]),
    .doppler_rate_cfg          (hil_dopp_adc_sync_q[19:12]),
    .doppler_ramp_en_cfg       (hil_ctrl_adc_sync_q[5]),
    .doppler_ramp_div_cfg      (hil_ramp_adc_sync_q),
    .prop_delay_samples_cfg    (hil_ctrl_adc_sync_q[23:20]),
    .rician_multipath_en_cfg   (hil_ctrl_adc_sync_q[6]),
    .multipath_atten_shift_cfg (hil_ctrl_adc_sync_q[26:24]),
    .multipath_doppler_step_cfg(hil_dopp_adc_sync_q[31:20]),
    .multipath_delay_tap_cfg   (hil_ctrl_adc_sync_q[30:27]),
    .deep_fade_en_cfg          (hil_ctrl_adc_sync_q[7]),
    .fade_gain_q8_cfg          (hil_fade_adc_sync_q[8:0]),
    .fade_ramp_rate_cfg        (hil_fade_adc_sync_q[16:9]),
    .phase_noise_en_cfg        (hil_ctrl_adc_sync_q[8]),
    .pa_nonlin_en_cfg          (hil_ctrl_adc_sync_q[9]),
    .iq_imbalance_en_cfg       (hil_ctrl_adc_sync_q[10]),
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
    .tx_i_in                   (hil_dl_i_p1_q),
    .tx_q_in                   (hil_dl_q_p1_q),
    .tx_iq_valid_in            (hil_dl_v_p1_q),
    .rx_i_out                  (hil_dl_rx_i_w),
    .rx_q_out                  (hil_dl_rx_q_w),
    .rx_iq_valid_out           (hil_dl_rx_v_w),
    .inst_doppler_step_out     (),
    .inst_fade_gain_q8_out     (),
    .total_iq_samples_out      (),
    .injected_byte_errs_out    (),
    .passed_bytes_out          (),
    .fade_active_out           ()
  );

  (* ASYNC_REG = "TRUE" *) reg        hil_fact_sys_meta_q = 1'b0,   hil_fact_sys_sync_q = 1'b0;
  // Active-Burst Pre-AWGN Signal Power Accumulators (for calibrated +/-0.2 dB Eb/N0)
  // Device-agnostic 2-stage pipeline: Stage 1 registers FIFO/mux outputs before squaring;
  // Stage 2 registers scaled I^2+Q^2 before the 32-bit saturating accumulator.
  reg        [16:0] hil_ul_p_p2_q    = 17'd0;
  reg               hil_ul_v_p2_q    = 1'b0;
  reg        [16:0] hil_dl_p_p2_q    = 17'd0;
  reg               hil_dl_v_p2_q    = 1'b0;
  reg        [31:0] hil_ul_pwr_sum_q = 32'd0;
  reg        [31:0] hil_ul_pwr_cnt_q = 32'd0;
  reg        [31:0] hil_dl_pwr_sum_q = 32'd0;
  reg        [31:0] hil_dl_pwr_cnt_q = 32'd0;
  wire signed [23:0] hil_ul_i2_w = hil_ul_i_p1_q * hil_ul_i_p1_q;
  wire signed [23:0] hil_ul_q2_w = hil_ul_q_p1_q * hil_ul_q_p1_q;
  wire [24:0]        hil_ul_p_w  = {1'b0, hil_ul_i2_w} + {1'b0, hil_ul_q2_w};
  wire signed [23:0] hil_dl_i2_w = hil_dl_i_p1_q * hil_dl_i_p1_q;
  wire signed [23:0] hil_dl_q2_w = hil_dl_q_p1_q * hil_dl_q_p1_q;
  wire [24:0]        hil_dl_p_w  = {1'b0, hil_dl_i2_w} + {1'b0, hil_dl_q2_w};

  always @(posedge clk_adc_iq or negedge rst_hil_n_sync_q) begin
    if (!rst_hil_n_sync_q) begin
      hil_ul_i_p1_q    <= 12'sd0;
      hil_ul_q_p1_q    <= 12'sd0;
      hil_ul_v_p1_q    <= 1'b0;
      hil_ul_p_p2_q    <= 17'd0;
      hil_ul_v_p2_q    <= 1'b0;
      hil_dl_i_p1_q    <= 12'sd0;
      hil_dl_q_p1_q    <= 12'sd0;
      hil_dl_v_p1_q    <= 1'b0;
      hil_dl_p_p2_q    <= 17'd0;
      hil_dl_v_p2_q    <= 1'b0;
      hil_ul_pwr_sum_q <= 32'd0;
      hil_ul_pwr_cnt_q <= 32'd0;
      hil_dl_pwr_sum_q <= 32'd0;
      hil_dl_pwr_cnt_q <= 32'd0;
    end else begin
      // Stage 1: Isolate FIFO/mux read path from squaring multipliers
      hil_ul_i_p1_q <= hil_ul_tx_i_w;
      hil_ul_q_p1_q <= hil_ul_tx_q_w;
      hil_ul_v_p1_q <= (hil_en_adc && hil_ul_tx_v_w);
      hil_dl_i_p1_q <= hil_dl_tx_i_w;
      hil_dl_q_p1_q <= hil_dl_tx_q_w;
      hil_dl_v_p1_q <= (hil_en_adc && hil_dl_en_adc && hil_dl_tx_v_w);

      // Stage 2: Register scaled instantaneous power I^2 + Q^2
      hil_ul_p_p2_q <= hil_ul_p_w[24:8];
      hil_ul_v_p2_q <= hil_ul_v_p1_q;
      hil_dl_p_p2_q <= hil_dl_p_w[24:8];
      hil_dl_v_p2_q <= hil_dl_v_p1_q;

      // Stage 3: Accumulate power sum & sample count in lockstep
      if (hil_ul_v_p2_q) begin
        if (hil_ul_pwr_sum_q < 32'hFFF0_0000) begin
          hil_ul_pwr_sum_q <= hil_ul_pwr_sum_q + {15'd0, hil_ul_p_p2_q};
        end
        hil_ul_pwr_cnt_q <= hil_ul_pwr_cnt_q + 32'd1;
      end
      if (hil_dl_v_p2_q) begin
        if (hil_dl_pwr_sum_q < 32'hFFF0_0000) begin
          hil_dl_pwr_sum_q <= hil_dl_pwr_sum_q + {15'd0, hil_dl_p_p2_q};
        end
        hil_dl_pwr_cnt_q <= hil_dl_pwr_cnt_q + 32'd1;
      end
    end
  end

  // Register combinational fade_active_out in clk_adc_iq before CDC to clk_sys (clears CDC-10)
  reg hil_ul_fade_active_adc_q = 1'b0;
  always @(posedge clk_adc_iq or posedge rst_adc) begin
    if (rst_adc) hil_ul_fade_active_adc_q <= 1'b0;
    else            hil_ul_fade_active_adc_q <= hil_ul_fade_active_adc;
  end

  // Closed-loop 4-phase toggle-handshake atomic snapshot for HIL multi-bit telemetry (clk_adc_iq -> clk_sys)
  // Prevents multi-bit tearing on 32-bit power sums/counts and ensures sum/count mutual coherence.
  reg        hil_stat_tog_adc_q      = 1'b0;
  reg [11:0] hil_dopp_hold_adc_q     = 12'd0;
  reg [8:0]  hil_fade_hold_adc_q     = 9'd256;
  reg [31:0] hil_cnt_hold_adc_q      = 32'd0;
  reg [31:0] hil_ul_psum_hold_adc_q  = 32'd0;
  reg [31:0] hil_ul_pcnt_hold_adc_q  = 32'd0;
  reg [31:0] hil_dl_psum_hold_adc_q  = 32'd0;
  reg [31:0] hil_dl_pcnt_hold_adc_q  = 32'd0;
  (* ASYNC_REG = "TRUE" *) reg hil_stat_ack_adc_meta_q = 1'b0, hil_stat_ack_adc_sync_q = 1'b0;

  (* ASYNC_REG = "TRUE" *) reg hil_stat_tog_sys_meta_q = 1'b0, hil_stat_tog_sys_sync_q = 1'b0;
  reg        hil_stat_ack_sys_q      = 1'b0;
  reg [11:0] hil_dopp_snap_sys_q     = 12'd0;
  reg [8:0]  hil_fade_snap_sys_q     = 9'd256;
  reg [31:0] hil_cnt_snap_sys_q      = 32'd0;
  reg [31:0] hil_ul_psum_snap_sys_q  = 32'd0;
  reg [31:0] hil_ul_pcnt_snap_sys_q  = 32'd0;
  reg [31:0] hil_dl_psum_snap_sys_q  = 32'd0;
  reg [31:0] hil_dl_pcnt_snap_sys_q  = 32'd0;

  always @(posedge clk_adc_iq or posedge rst_adc) begin
    if (rst_adc) begin
      hil_stat_ack_adc_meta_q <= 1'b0;
      hil_stat_ack_adc_sync_q <= 1'b0;
      hil_stat_tog_adc_q      <= 1'b0;
      hil_dopp_hold_adc_q     <= 12'd0;
      hil_fade_hold_adc_q     <= 9'd256;
      hil_cnt_hold_adc_q      <= 32'd0;
      hil_ul_psum_hold_adc_q  <= 32'd0;
      hil_ul_pcnt_hold_adc_q  <= 32'd0;
      hil_dl_psum_hold_adc_q  <= 32'd0;
      hil_dl_pcnt_hold_adc_q  <= 32'd0;
    end else begin
      hil_stat_ack_adc_meta_q <= hil_stat_ack_sys_q;
      hil_stat_ack_adc_sync_q <= hil_stat_ack_adc_meta_q;
      if (hil_stat_tog_adc_q == hil_stat_ack_adc_sync_q) begin
        hil_dopp_hold_adc_q    <= hil_ul_inst_doppler_adc;
        hil_fade_hold_adc_q    <= hil_ul_inst_fade_q8_adc;
        hil_cnt_hold_adc_q     <= hil_ul_iq_cnt_adc;
        hil_ul_psum_hold_adc_q <= hil_ul_pwr_sum_q;
        hil_ul_pcnt_hold_adc_q <= hil_ul_pwr_cnt_q;
        hil_dl_psum_hold_adc_q <= hil_dl_pwr_sum_q;
        hil_dl_pcnt_hold_adc_q <= hil_dl_pwr_cnt_q;
        hil_stat_tog_adc_q     <= ~hil_stat_tog_adc_q;
      end
    end
  end

  always @(posedge clk_sys or negedge rst_n) begin
    if (!rst_n) begin
      hil_fact_sys_meta_q     <= 1'b0;
      hil_fact_sys_sync_q     <= 1'b0;
      hil_stat_tog_sys_meta_q <= 1'b0;
      hil_stat_tog_sys_sync_q <= 1'b0;
      hil_stat_ack_sys_q      <= 1'b0;
      hil_dopp_snap_sys_q     <= 12'd0;
      hil_fade_snap_sys_q     <= 9'd256;
      hil_cnt_snap_sys_q      <= 32'd0;
      hil_ul_psum_snap_sys_q  <= 32'd0;
      hil_ul_pcnt_snap_sys_q  <= 32'd0;
      hil_dl_psum_snap_sys_q  <= 32'd0;
      hil_dl_pcnt_snap_sys_q  <= 32'd0;
    end else begin
      hil_fact_sys_meta_q     <= hil_ul_fade_active_adc_q;
      hil_fact_sys_sync_q     <= hil_fact_sys_meta_q;
      hil_stat_tog_sys_meta_q <= hil_stat_tog_adc_q;
      hil_stat_tog_sys_sync_q <= hil_stat_tog_sys_meta_q;
      if (hil_stat_tog_sys_sync_q != hil_stat_ack_sys_q) begin
        hil_dopp_snap_sys_q    <= hil_dopp_hold_adc_q;
        hil_fade_snap_sys_q    <= hil_fade_hold_adc_q;
        hil_cnt_snap_sys_q     <= hil_cnt_hold_adc_q;
        hil_ul_psum_snap_sys_q <= hil_ul_psum_hold_adc_q;
        hil_ul_pcnt_snap_sys_q <= hil_ul_pcnt_hold_adc_q;
        hil_dl_psum_snap_sys_q <= hil_dl_psum_hold_adc_q;
        hil_dl_pcnt_snap_sys_q <= hil_dl_pcnt_hold_adc_q;
        hil_stat_ack_sys_q     <= hil_stat_tog_sys_sync_q;
      end
    end
  end
  assign hil_ul_inst_doppler_sys = hil_dopp_snap_sys_q;
  assign hil_ul_inst_fade_q8_sys = hil_fade_snap_sys_q;
  assign hil_ul_fade_active_sys  = hil_fact_sys_sync_q;
  assign hil_ul_iq_cnt_sys       = hil_cnt_snap_sys_q;
  assign hil_ul_pwr_sum_sys      = hil_ul_psum_snap_sys_q;
  assign hil_ul_pwr_cnt_sys      = hil_ul_pcnt_snap_sys_q;
  assign hil_dl_pwr_sum_sys      = hil_dl_psum_snap_sys_q;
  assign hil_dl_pwr_cnt_sys      = hil_dl_pcnt_snap_sys_q;

  wire hil_byp_flush_act = hil_en_adc && hil_rf_bypass_adc && hil_bypass_flush_adc;
  reg  [IQ_BUS_WIDTH-1:0] flight_rx_i_out_q   = {IQ_BUS_WIDTH{1'b0}};
  reg  [IQ_BUS_WIDTH-1:0] flight_rx_q_out_q   = {IQ_BUS_WIDTH{1'b0}};
  (* max_fanout = 64 *) reg flight_rx_vld_out_q = 1'b0;
  reg  [IQ_BUS_WIDTH-1:0] egse_rx_i_out_q     = {IQ_BUS_WIDTH{1'b0}};
  reg  [IQ_BUS_WIDTH-1:0] egse_rx_q_out_q     = {IQ_BUS_WIDTH{1'b0}};
  (* max_fanout = 64 *) reg egse_rx_vld_out_q   = 1'b0;

  always @(posedge clk_adc_iq) begin
    flight_rx_i_out_q   <= hil_byp_flush_act ? {IQ_BUS_WIDTH{1'b0}} : (hil_en_adc ? {hil_ul_rx_i_w, 4'b0000} : flight_rx_i_q);
    flight_rx_q_out_q   <= hil_byp_flush_act ? {IQ_BUS_WIDTH{1'b0}} : (hil_en_adc ? {hil_ul_rx_q_w, 4'b0000} : flight_rx_q_q);
    flight_rx_vld_out_q <= hil_byp_flush_act ? 1'b1                 : (hil_en_adc ? hil_ul_rx_v_w             : flight_rx_vld_q);
    egse_rx_i_out_q     <= (hil_byp_flush_act && hil_dl_en_adc) ? {IQ_BUS_WIDTH{1'b0}} : ((hil_en_adc && hil_dl_en_adc) ? {hil_dl_rx_i_w, 4'b0000} : egse_rx_i_q);
    egse_rx_q_out_q     <= (hil_byp_flush_act && hil_dl_en_adc) ? {IQ_BUS_WIDTH{1'b0}} : ((hil_en_adc && hil_dl_en_adc) ? {hil_dl_rx_q_w, 4'b0000} : egse_rx_q_q);
    egse_rx_vld_out_q   <= (hil_byp_flush_act && hil_dl_en_adc) ? 1'b1                 : ((hil_en_adc && hil_dl_en_adc) ? hil_dl_rx_v_w             : egse_rx_vld_q);
  end

  assign flight_rx_i_adc_out    = flight_rx_i_out_q;
  assign flight_rx_q_adc_out    = flight_rx_q_out_q;
  assign flight_rx_iq_valid_out = flight_rx_vld_out_q;

  assign egse_rx_i_adc_out      = egse_rx_i_out_q;
  assign egse_rx_q_adc_out      = egse_rx_q_out_q;
  assign egse_rx_iq_valid_out   = egse_rx_vld_out_q;

  // ===========================================================================
  // 8. Status & Diagnostic Counter Synchronization into clk_sys
  //    Single-bit flags use 2-FF ASYNC_REG; multi-bit counters/IQ/noise use a
  //    closed-loop 4-phase toggle-handshake atomic snapshot (zero bit-tearing).
  // ===========================================================================
  (* ASYNC_REG = "TRUE" *) reg        lock_meta_q, lock_sync_q;
  (* ASYNC_REG = "TRUE" *) reg        hshf_meta_q, hshf_sync_q;
  (* ASYNC_REG = "TRUE" *) reg [3:0]  empty_meta_q, empty_sync_q;

  (* ASYNC_REG = "TRUE" *) reg        l_stat_ack_l_meta_q, l_stat_ack_l_sync_q;
  reg        l_stat_tog_l_q;
  reg [15:0] ferr_hold_l_q;
  reg [31:0] ul_tx_c_hold_l_q;
  reg [31:0] ul_rx_c_hold_l_q;
  reg [31:0] dl_tx_c_hold_l_q;
  reg [31:0] dl_rx_c_hold_l_q;
  reg [23:0] ch1_iq_hold_l_q;
  reg [23:0] ch2_iq_hold_l_q;
  reg [11:0] ch1_noise_hold_l_q;
  reg [11:0] ch2_noise_hold_l_q;

  (* ASYNC_REG = "TRUE" *) reg        l_stat_tog_sys_meta_q, l_stat_tog_sys_sync_q;
  reg        l_stat_ack_sys_q;
  reg [15:0] ferr_snap_sys_q;
  reg [31:0] ul_tx_c_snap_sys_q;
  reg [31:0] ul_rx_c_snap_sys_q;
  reg [31:0] dl_tx_c_snap_sys_q;
  reg [31:0] dl_rx_c_snap_sys_q;
  reg [23:0] ch1_iq_snap_sys_q;
  reg [23:0] ch2_iq_snap_sys_q;
  reg [11:0] ch1_noise_snap_sys_q;
  reg [11:0] ch2_noise_snap_sys_q;

  always @(posedge l_clk or posedge rst_l) begin
    if (rst_l) begin
      l_stat_ack_l_meta_q <= 1'b0;
      l_stat_ack_l_sync_q <= 1'b0;
      l_stat_tog_l_q      <= 1'b0;
      ferr_hold_l_q       <= 16'd0;
      ul_tx_c_hold_l_q    <= 32'd0;
      ul_rx_c_hold_l_q    <= 32'd0;
      dl_tx_c_hold_l_q    <= 32'd0;
      dl_rx_c_hold_l_q    <= 32'd0;
      ch1_iq_hold_l_q     <= 24'd0;
      ch2_iq_hold_l_q     <= 24'd0;
      ch1_noise_hold_l_q  <= 12'd0;
      ch2_noise_hold_l_q  <= 12'd0;
    end else begin
      l_stat_ack_l_meta_q <= l_stat_ack_sys_q;
      l_stat_ack_l_sync_q <= l_stat_ack_l_meta_q;
      if (l_stat_tog_l_q == l_stat_ack_l_sync_q) begin
        ferr_hold_l_q      <= rx_frame_err_cnt_l_q;
        ul_tx_c_hold_l_q   <= ul_tx_cnt_l_q;
        ul_rx_c_hold_l_q   <= ul_rx_cnt_l_q;
        dl_tx_c_hold_l_q   <= dl_tx_cnt_l_q;
        dl_rx_c_hold_l_q   <= dl_rx_cnt_l_q;
        ch1_iq_hold_l_q    <= last_rx_ch1_iq_l_q;
        ch2_iq_hold_l_q    <= last_rx_ch2_iq_l_q;
        ch1_noise_hold_l_q <= ch1_noise_avg_l;
        ch2_noise_hold_l_q <= ch2_noise_avg_l;
        l_stat_tog_l_q     <= ~l_stat_tog_l_q;
      end
    end
  end

  always @(posedge clk_sys or negedge rst_n) begin
    if (!rst_n) begin
      lock_meta_q           <= 1'b0;  lock_sync_q           <= 1'b0;
      hshf_meta_q           <= 1'b0;  hshf_sync_q           <= 1'b0;
      empty_meta_q          <= 4'hF;  empty_sync_q          <= 4'hF;
      l_stat_tog_sys_meta_q <= 1'b0;  l_stat_tog_sys_sync_q <= 1'b0;
      l_stat_ack_sys_q      <= 1'b0;
      ferr_snap_sys_q       <= 16'd0;
      ul_tx_c_snap_sys_q    <= 32'd0;
      ul_rx_c_snap_sys_q    <= 32'd0;
      dl_tx_c_snap_sys_q    <= 32'd0;
      dl_rx_c_snap_sys_q    <= 32'd0;
      ch1_iq_snap_sys_q     <= 24'd0;
      ch2_iq_snap_sys_q     <= 24'd0;
      ch1_noise_snap_sys_q  <= 12'd0;
      ch2_noise_snap_sys_q  <= 12'd0;
    end else begin
      lock_meta_q           <= rx_frame_lock_l_q;    lock_sync_q           <= lock_meta_q;
      hshf_meta_q           <= use_half_shift_l_q;   hshf_sync_q           <= hshf_meta_q;
      empty_meta_q          <= {dl_rx_fifo_empty_adc, dl_tx_fifo_empty_l, ul_rx_fifo_empty_adc, ul_tx_fifo_empty_l};
      empty_sync_q          <= empty_meta_q;
      l_stat_tog_sys_meta_q <= l_stat_tog_l_q;
      l_stat_tog_sys_sync_q <= l_stat_tog_sys_meta_q;
      if (l_stat_tog_sys_sync_q != l_stat_ack_sys_q) begin
        ferr_snap_sys_q      <= ferr_hold_l_q;
        ul_tx_c_snap_sys_q   <= ul_tx_c_hold_l_q;
        ul_rx_c_snap_sys_q   <= ul_rx_c_hold_l_q;
        dl_tx_c_snap_sys_q   <= dl_tx_c_hold_l_q;
        dl_rx_c_snap_sys_q   <= dl_rx_c_hold_l_q;
        ch1_iq_snap_sys_q    <= ch1_iq_hold_l_q;
        ch2_iq_snap_sys_q    <= ch2_iq_hold_l_q;
        ch1_noise_snap_sys_q <= ch1_noise_hold_l_q;
        ch2_noise_snap_sys_q <= ch2_noise_hold_l_q;
        l_stat_ack_sys_q     <= l_stat_tog_sys_sync_q;
      end
    end
  end

  assign rx_frame_locked_sys  = lock_sync_q;
  assign auto_half_shift_sys  = hshf_sync_q;
  assign ul_tx_empty_sys      = empty_sync_q[0];
  assign ul_rx_empty_sys      = empty_sync_q[1];
  assign dl_tx_empty_sys      = empty_sync_q[2];
  assign dl_rx_empty_sys      = empty_sync_q[3];
  assign rx_frame_err_cnt_sys = ferr_snap_sys_q;
  assign ul_tx_cnt_sys        = ul_tx_c_snap_sys_q;
  assign ul_rx_cnt_sys        = ul_rx_c_snap_sys_q;
  assign dl_tx_cnt_sys        = dl_tx_c_snap_sys_q;
  assign dl_rx_cnt_sys        = dl_rx_c_snap_sys_q;
  assign last_rx_ch1_iq_sys   = ch1_iq_snap_sys_q;
  assign last_rx_ch2_iq_sys   = ch2_iq_snap_sys_q;
  assign ch1_noise_avg_sys    = ch1_noise_snap_sys_q;
  assign ch2_noise_avg_sys    = ch2_noise_snap_sys_q;

endmodule


// =============================================================================
// Submodule: Dual-Clock Gray-Code Asynchronous Elastic Sample FIFO (FWFT)
//            Uses native Flip-Flop Clock-Enable (CE) on wr_push / pop_ram so
//            wr_en never ripples through the binary/Gray pointer CARRY4 chains!
// =============================================================================
module ad9361_async_sample_fifo #(
  parameter integer DATA_WIDTH = 24,
  parameter integer ADDR_BITS  = 11
)(
  input  wire                  wr_clk,
  input  wire                  wr_rst,
  input  wire                  wr_en,
  input  wire [DATA_WIDTH-1:0] wr_data,
  output wire                  wr_full,
  output wire                  wr_prog_full,

  input  wire                  rd_clk,
  input  wire                  rd_rst,
  input  wire                  rd_en,
  output wire [DATA_WIDTH-1:0] rd_data,
  output wire                  rd_empty
);

  localparam integer DEPTH = (1 << ADDR_BITS);

  (* ram_style = "block" *) reg [DATA_WIDTH-1:0] mem [0:DEPTH-1];

  reg [ADDR_BITS:0] wr_bin_q  = {(ADDR_BITS+1){1'b0}};
  reg [ADDR_BITS:0] wr_gray_q = {(ADDR_BITS+1){1'b0}};
  reg [ADDR_BITS:0] rd_bin_q  = {(ADDR_BITS+1){1'b0}};
  reg [ADDR_BITS:0] rd_gray_q = {(ADDR_BITS+1){1'b0}};

  (* ASYNC_REG = "TRUE" *) reg [ADDR_BITS:0] wr_gray_meta_q = {(ADDR_BITS+1){1'b0}};
  (* ASYNC_REG = "TRUE" *) reg [ADDR_BITS:0] wr_gray_sync_q = {(ADDR_BITS+1){1'b0}};
  (* ASYNC_REG = "TRUE" *) reg [ADDR_BITS:0] rd_gray_meta_q = {(ADDR_BITS+1){1'b0}};
  (* ASYNC_REG = "TRUE" *) reg [ADDR_BITS:0] rd_gray_sync_q = {(ADDR_BITS+1){1'b0}};

  assign wr_full = (wr_gray_q == {~rd_gray_sync_q[ADDR_BITS:ADDR_BITS-1], rd_gray_sync_q[ADDR_BITS-2:0]});

  reg [ADDR_BITS:0] rd_bin_sync_w;
  integer g_i;
  always @(*) begin
    rd_bin_sync_w[ADDR_BITS] = rd_gray_sync_q[ADDR_BITS];
    for (g_i = ADDR_BITS - 1; g_i >= 0; g_i = g_i - 1) begin
      rd_bin_sync_w[g_i] = rd_bin_sync_w[g_i + 1] ^ rd_gray_sync_q[g_i];
    end
  end
  wire [ADDR_BITS:0] wr_count_w = wr_bin_q - rd_bin_sync_w;
  assign wr_prog_full = (wr_count_w[ADDR_BITS:ADDR_BITS-1] != 2'b00);

  wire                  wr_push    = wr_en && !wr_full;
  wire [ADDR_BITS:0]    wr_bin_p1  = wr_bin_q + 1'b1;
  wire [ADDR_BITS:0]    wr_gray_p1 = wr_bin_p1 ^ (wr_bin_p1 >> 1);

  always @(posedge wr_clk) begin
    if (wr_push) begin
      mem[wr_bin_q[ADDR_BITS-1:0]] <= wr_data;
    end
  end

  always @(posedge wr_clk or posedge wr_rst) begin
    if (wr_rst) begin
      wr_bin_q       <= {(ADDR_BITS+1){1'b0}};
      wr_gray_q      <= {(ADDR_BITS+1){1'b0}};
      rd_gray_meta_q <= {(ADDR_BITS+1){1'b0}};
      rd_gray_sync_q <= {(ADDR_BITS+1){1'b0}};
    end else begin
      if (wr_push) begin
        wr_bin_q  <= wr_bin_p1;
        wr_gray_q <= wr_gray_p1;
      end
      rd_gray_meta_q <= rd_gray_q;
      rd_gray_sync_q <= rd_gray_meta_q;
    end
  end

  // First-Word Fall-Through (FWFT) output stage on rd_clk
  reg                  fwft_valid_q = 1'b0;
  reg [DATA_WIDTH-1:0] fwft_data_q  = {DATA_WIDTH{1'b0}};

  wire               raw_empty  = (rd_gray_q == wr_gray_sync_q);
  wire               pop_ram    = !raw_empty && (!fwft_valid_q || rd_en);
  wire [ADDR_BITS:0] rd_bin_p1  = rd_bin_q + 1'b1;
  wire [ADDR_BITS:0] rd_gray_p1 = rd_bin_p1 ^ (rd_bin_p1 >> 1);

  always @(posedge rd_clk) begin
    if (pop_ram) begin
      fwft_data_q <= mem[rd_bin_q[ADDR_BITS-1:0]];
    end
  end

  always @(posedge rd_clk or posedge rd_rst) begin
    if (rd_rst) begin
      rd_bin_q       <= {(ADDR_BITS+1){1'b0}};
      rd_gray_q      <= {(ADDR_BITS+1){1'b0}};
      wr_gray_meta_q <= {(ADDR_BITS+1){1'b0}};
      wr_gray_sync_q <= {(ADDR_BITS+1){1'b0}};
      fwft_valid_q   <= 1'b0;
    end else begin
      if (pop_ram) begin
        rd_bin_q  <= rd_bin_p1;
        rd_gray_q <= rd_gray_p1;
      end
      wr_gray_meta_q <= wr_gray_q;
      wr_gray_sync_q <= wr_gray_meta_q;
      if (pop_ram) begin
        fwft_valid_q <= 1'b1;
      end else if (rd_en) begin
        fwft_valid_q <= 1'b0;
      end
    end
  end

  assign rd_data  = fwft_data_q;
  assign rd_empty = !fwft_valid_q;

endmodule
