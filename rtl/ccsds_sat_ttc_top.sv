//=============================================================================
// File Name   : ccsds_sat_ttc_top.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Version     : v2.34.0 (Pre-Hardware Deployment Audit Release)
// Description : Top-Level Parameterized Spacecraft Flight Transceiver
//               (ROLE_MODE=0), Hardware Ground EGSE Transceiver (ROLE_MODE=1),
//               and Symmetric Crosslink / On-Orbit BIST Transceiver (ROLE_MODE=2).
//               Supports compile-time modular feature parameterization
//               (ENABLE_SDLS, ENABLE_UL_LDPC, IQ_BUS_WIDTH) for compact FPGA
//               targets (xc7z010) as well as full-featured deployment on
//               xc7z020 / Kintex UltraScale + Analog Devices axi_ad9361.
//               Includes:
//                 1. Internal 4-bit AD9361 I/Q Bus Slice/Pad (IQ_BUS_WIDTH=16/12)
//                 2. Uplink Rx CDC FIFO (`u_rx_phy_cdc_fifo`) + MSB-first
//                    bit-to-LLR serializer (`clk_adc_iq` -> `clk_tc_safe`)
//                 3. Standard 2-FF Asynchronous-Assert / Synchronous-Deassert
//                    Reset Synchronizer Bridges across all 4 clock domains
//                 4. Runtime SDLS 256-bit Master Key & Security Association
//                    Provisioning via AXI4-Lite CSR (`0x28..0x50`)
//                 5. External `pps_1hz_in` pin with 2-FF `ASYNC_REG` synchronizer,
//                    rising-edge detector, and 100 MHz internal 1 Hz fallback divider
//                 6. Programmable Downlink CADU Pseudo-Randomizer (`tm_rand_en_cfg`)
//=============================================================================
`timescale 1ns / 1ps

module ccsds_sat_ttc_top
  import ccsds_pkg::*;
#(
  parameter int unsigned ROLE_MODE      = 0,
  parameter bit          ENABLE_SDLS    = 1'b1,
  parameter bit          ENABLE_UL_LDPC = 1'b1,
  parameter int unsigned IQ_BUS_WIDTH    = 16,
  parameter logic [47:0] CMD_LOSS_CYCLES = 48'd1_382_400_000_000
) (
  input  logic               clk_sys,
  input  logic               clk_tc_safe,
  input  logic               clk_tx_sym,
  input  logic               clk_adc_iq,
  input  logic               rst_n,
  input  logic               pps_1hz_in,

  // AXI4-Lite Control & Status Register Interface
  input  logic               s_axi_awvalid,
  output logic               s_axi_awready,
  input  logic [7:0]         s_axi_awaddr,
  input  logic               s_axi_wvalid,
  output logic               s_axi_wready,
  input  logic [31:0]        s_axi_wdata,
  input  logic [3:0]         s_axi_wstrb,
  output logic               s_axi_bvalid,
  input  logic               s_axi_bready,
  output logic [1:0]         s_axi_bresp,
  input  logic               s_axi_arvalid,
  output logic               s_axi_arready,
  input  logic [7:0]         s_axi_araddr,
  output logic               s_axi_rvalid,
  input  logic               s_axi_rready,
  output logic [31:0]        s_axi_rdata,
  output logic [1:0]         s_axi_rresp,

  // Mission Strap & Mode Overrides
  input  logic [1:0]         link_proto_override_en,
  input  logic [1:0]         ul_fec_override_en,
  input  logic               sdls_en_cfg,
  input  logic               bc_require_sdls_cfg,
  input  logic               pn_ranging_en_cfg,
  input  logic               pn_t4b_mode_cfg,
  input  logic               turnaround_xband_cfg,
  input  logic [1:0]         mod_mode_cfg,
  input  logic [1:0]         line_code_cfg,

  // Uplink Baseband IQ ADC & Direct Symbol Stream Inputs
  input  logic signed [IQ_BUS_WIDTH-1:0] rx_i_adc_in,
  input  logic signed [IQ_BUS_WIDTH-1:0] rx_q_adc_in,
  input  logic                           rx_iq_valid_in,
  input  logic                           s_axis_ul_sym_tvalid,
  output logic                           s_axis_ul_sym_tready,
  input  logic [7:0]                     s_axis_ul_sym_tdata,
  input  logic                           s_axis_ul_sym_tlast,

  // Uplink Reassembled Space Packet / MAP SDU Output to OBC
  output logic               m_axis_rx_pkt_tvalid,
  input  logic               m_axis_rx_pkt_tready,
  output logic [7:0]         m_axis_rx_pkt_tdata,
  output logic               m_axis_rx_pkt_tlast,
  output ccsds_tuser_t       m_axis_rx_pkt_tuser,

  // Downlink Space Packet Ingress from OBC
  input  logic               s_axis_tx_pkt_tvalid,
  output logic               s_axis_tx_pkt_tready,
  input  logic [7:0]         s_axis_tx_pkt_tdata,
  input  logic               s_axis_tx_pkt_tlast,
  input  ccsds_tuser_t       s_axis_tx_pkt_tuser,

  // Downlink CADU / Baseband IQ DAC Outputs
  output logic                           m_axis_dl_cad_tvalid,
  input  logic                           m_axis_dl_cad_tready,
  output logic [7:0]                     m_axis_dl_cad_tdata,
  output logic                           m_axis_dl_cad_tlast,
  output logic signed [IQ_BUS_WIDTH-1:0] tx_i_dac_out,
  output logic signed [IQ_BUS_WIDTH-1:0] tx_q_dac_out,
  output logic                           tx_iq_valid_out,
  input  logic                           tx_iq_ready_in = 1'b1,

  // Emergency HCPD & Fault Outputs
  output logic               hcpd_obc_reset_pulse,
  output logic               hcpd_safe_mode_force,
  output logic [1:0]         hcpd_rf_chain_select,
  output logic               pn_All_Locked_out,
  output logic               fault_irq_out,
  output logic               edac_scrub_req_out
);

  //---------------------------------------------------------------------------
  // 0A. Internal 4-Bit AD9361 I/Q Bus Adaptation (`IQ_BUS_WIDTH` 16 <-> 12-bit Q1.11)
  //     - Rx ADC (`axi_ad9361` sign-extends 12-bit two's complement in [11:0]):
  //       slices lower 12 bits `rx_i_adc_in[11:0]` / `rx_q_adc_in[11:0]`.
  //     - Tx DAC (`axi_ad9361` expects 12-bit sample MSB-aligned in [15:4]):
  //       pads 4 LSB zeros `{phy_tx_i_12b, 4'b0000}` / `{phy_tx_q_12b, 4'b0000}`.
  //---------------------------------------------------------------------------
  logic signed [11:0] phy_rx_i_12b, phy_rx_q_12b;
  logic signed [11:0] phy_tx_i_12b, phy_tx_q_12b;

  generate
    if (IQ_BUS_WIDTH == 16) begin : g_ad9361_16b_iq_slice_pad
      assign phy_rx_i_12b = rx_i_adc_in[11:0];
      assign phy_rx_q_12b = rx_q_adc_in[11:0];
      assign tx_i_dac_out = {phy_tx_i_12b, 4'b0000};
      assign tx_q_dac_out = {phy_tx_q_12b, 4'b0000};
    end else begin : g_direct_12b_iq
      assign phy_rx_i_12b = rx_i_adc_in[11:0];
      assign phy_rx_q_12b = rx_q_adc_in[11:0];
      assign tx_i_dac_out = phy_tx_i_12b;
      assign tx_q_dac_out = phy_tx_q_12b;
    end
  endgenerate

  //---------------------------------------------------------------------------
  // 0B. Per-Domain 2-FF Reset Synchronizer Bridges + Active-High Fanout Trees
  //     (Active-high tree flops cancel `!rst_*_n` inversion in synthesis so
  //      max_fanout replication applies directly to the flop without a LUT1)
  //---------------------------------------------------------------------------
  (* ASYNC_REG = "TRUE" *) logic rst_sys_meta_q, rst_sys_sync_q;
  (* ASYNC_REG = "TRUE" *) logic rst_tc_meta_q,  rst_tc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic rst_tx_meta_q,  rst_tx_sync_q;
  (* ASYNC_REG = "TRUE" *) logic rst_adc_meta_q, rst_adc_sync_q;

  (* max_fanout = 64 *) logic rst_sys_tree_q;
  (* max_fanout = 64 *) logic rst_tc_tree_q;
  (* max_fanout = 64 *) logic rst_tx_tree_q;
  (* max_fanout = 64 *) logic rst_adc_tree_q;

  logic rst_sys_n, rst_tc_n, rst_tx_n, rst_adc_n;

  always_ff @(posedge clk_sys or negedge rst_n) begin
    if (!rst_n) begin
      rst_sys_meta_q <= 1'b1;
      rst_sys_sync_q <= 1'b1;
      rst_sys_tree_q <= 1'b1;
    end else begin
      rst_sys_meta_q <= 1'b0;
      rst_sys_sync_q <= rst_sys_meta_q;
      rst_sys_tree_q <= rst_sys_sync_q;
    end
  end
  assign rst_sys_n = ~rst_sys_tree_q;

  always_ff @(posedge clk_tc_safe or negedge rst_n) begin
    if (!rst_n) begin
      rst_tc_meta_q <= 1'b1;
      rst_tc_sync_q <= 1'b1;
      rst_tc_tree_q <= 1'b1;
    end else begin
      rst_tc_meta_q <= 1'b0;
      rst_tc_sync_q <= rst_tc_meta_q;
      rst_tc_tree_q <= rst_tc_sync_q;
    end
  end
  assign rst_tc_n = ~rst_tc_tree_q;

  always_ff @(posedge clk_tx_sym or negedge rst_n) begin
    if (!rst_n) begin
      rst_tx_meta_q <= 1'b1;
      rst_tx_sync_q <= 1'b1;
      rst_tx_tree_q <= 1'b1;
    end else begin
      rst_tx_meta_q <= 1'b0;
      rst_tx_sync_q <= rst_tx_meta_q;
      rst_tx_tree_q <= rst_tx_sync_q;
    end
  end
  assign rst_tx_n = ~rst_tx_tree_q;

  always_ff @(posedge clk_adc_iq or negedge rst_n) begin
    if (!rst_n) begin
      rst_adc_meta_q <= 1'b1;
      rst_adc_sync_q <= 1'b1;
      rst_adc_tree_q <= 1'b1;
    end else begin
      rst_adc_meta_q <= 1'b0;
      rst_adc_sync_q <= rst_adc_meta_q;
      rst_adc_tree_q <= rst_adc_sync_q;
    end
  end
  assign rst_adc_n = ~rst_adc_tree_q;

  //---------------------------------------------------------------------------
  // 0C. 1 PPS Synchronization & Internal 100 MHz Fallback Timebase Divider
  //---------------------------------------------------------------------------
  (* ASYNC_REG = "TRUE" *) logic pps_meta_q, pps_sync_q;
  logic        pps_prev_q;
  logic        pps_ext_rising;
  logic [26:0] pps_fallback_cnt_q;
  logic        pps_1hz_pulse_sys;

  assign pps_ext_rising = pps_sync_q && !pps_prev_q;

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      pps_meta_q         <= 1'b0;
      pps_sync_q         <= 1'b0;
      pps_prev_q         <= 1'b0;
      pps_fallback_cnt_q <= 27'd0;
      pps_1hz_pulse_sys  <= 1'b0;
    end else begin
      pps_meta_q <= pps_1hz_in;
      pps_sync_q <= pps_meta_q;
      pps_prev_q <= pps_sync_q;

      if (pps_ext_rising) begin
        pps_fallback_cnt_q <= 27'd0;
        pps_1hz_pulse_sys  <= 1'b1;
      end else if (pps_fallback_cnt_q == 27'd99_999_999) begin
        pps_fallback_cnt_q <= 27'd0;
        pps_1hz_pulse_sys  <= 1'b1;
      end else begin
        pps_fallback_cnt_q <= pps_fallback_cnt_q + 27'd1;
        pps_1hz_pulse_sys  <= 1'b0;
      end
    end
  end

  //---------------------------------------------------------------------------
  // 1. CSR & Runtime Configuration Buses (clk_sys)
  //---------------------------------------------------------------------------
  logic [9:0]   csr_scid_10b;
  logic [15:0]  csr_scid_16b;
  logic [2:0]   csr_proto_mode;
  logic [3:0]   csr_fec_mode;
  logic         csr_ocf_en;
  logic         csr_fecf_en;
  logic         csr_fecf_crc32;
  logic         csr_aos_fhec_en;
  logic         csr_tc_seg_hdr_en;
  logic         csr_obt_sec_hdr_en;
  logic         csr_sdls_en;
  logic         csr_bc_req_sdls;
  logic         csr_srrc_4sps_en;
  logic         csr_gardner_ted_en;
  logic         csr_fll_assist_en;
  logic         csr_sdls_gcm_mode;
  logic         csr_tm_rand_en;
  logic [1:0]   csr_turnaround_kaband;
  logic [7:0]   csr_win_half_w;
  logic [3:0]   csr_rs_interleave;
  logic [7:0]   csr_rs_q_fill;
  logic [10:0]  csr_tfdf_len;
  logic [7:0]   csr_ul_preamble_octets;
  logic [7:0]   csr_dl_preamble_octets;
  logic [15:0]  csr_tx_default_spi;
  logic [255:0] csr_master_key;
  logic         csr_sa_wr_en;
  logic [5:0]   csr_sa_wr_addr;
  logic [15:0]  csr_sa_wr_spi;
  logic [31:0]  csr_sa_wr_seq_low;
  logic [47:0]  csr_obt_cuc_ts;
  logic [31:0]  sdls_sa_rd_seq;
  logic [31:0]  sa_rd_seq_hold_tc_q;
  logic         sa_rd_seq_tog_tc_q;
  (* ASYNC_REG = "TRUE" *) logic sa_rd_seq_tog_sys_meta_q, sa_rd_seq_tog_sys_sync_q;
  logic         sa_rd_seq_ack_sys_q;
  (* ASYNC_REG = "TRUE" *) logic sa_rd_seq_ack_tc_meta_q,  sa_rd_seq_ack_tc_sync_q;
  logic [31:0]  sa_rd_seq_snap_sys_q;
  logic         csr_tmr_seu_pulse;
  logic         csr_pcm_pm_resid_en;
  logic [1:0]   csr_pcm_pm_mod_idx;
  logic         csr_agc_en;
  logic [2:0]   csr_conv_punct_rate;
  logic         csr_fop1_auto_bc_unlock_en;
  logic         csr_prox1_session_en;
  logic         csr_prox1_is_caller;
  logic [2:0]   csr_prox1_duplex_mode;
  logic [2:0]   csr_prox1_port_id;
  logic [7:0]   csr_fop1_bc_set_vr_val;
  logic [5:0]   csr_dl_ldpc_max_iter;
  logic         csr_prox1_start_pulse;
  logic         csr_prox1_pass_tok_pulse;
  logic         csr_prox1_local_nmd_pulse;
  logic         csr_prox1_req_plcw_pulse;
  logic         csr_prox1_force_rst_pulse;
  logic         csr_fop1_bc_unlock_pulse;
  logic         csr_fop1_bc_set_vr_pulse;
  logic         csr_fop1_resume_pulse;

  logic [15:0]  phy_agc_gain_q8;
  (* ASYNC_REG = "TRUE" *) logic [15:0] phy_agc_gain_sys_meta_q, phy_agc_gain_sys_sync_q;
  logic [2:0]   prox1_sess_state_sys;
  logic         prox1_sess_active_sys;
  logic         prox1_tx_tok_held_sys;
  logic         prox1_sess_fault_sys;
  logic         prox1_rx_lockout_sys;
  logic [7:0]   prox1_tx_vs_sys;
  logic [7:0]   prox1_tx_nnr_sys;
  logic [7:0]   prox1_rx_vr_sys;
  logic [3:0]   prox1_rx_exp_cnt_sys;
  logic [3:0]   prox1_sent_q_cnt_sys;
  ccsds_plcw_t  prox1_last_rx_plcw_sys;
  logic         prox1_last_rx_plcw_val_sys;
  logic         egse_ar4ja_dec_fail_sys;
  logic [1:0]   egse_fop1_state_sys;
  logic [7:0]   egse_fop1_sent_q_cnt_sys;

  (* max_fanout = 32 *) logic [2:0] active_proto_mode;
  logic        active_sdls_en;
  logic        active_bc_req_sdls;

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      active_proto_mode  <= PROTO_TM;
      active_sdls_en     <= 1'b0;
      active_bc_req_sdls <= 1'b0;
    end else begin
      active_proto_mode  <= (link_proto_override_en != 2'b00) ? {1'b0, link_proto_override_en} : csr_proto_mode;
      active_sdls_en     <= sdls_en_cfg | csr_sdls_en;
      active_bc_req_sdls <= bc_require_sdls_cfg | csr_bc_req_sdls;
    end
  end

  // Event & Fault Telemetry Wires
  logic        bch_single_err_pulse;
  logic        bch_double_err_pulse;
  logic        sa_secded_single_pulse;
  logic        sa_secded_double_pulse;
  logic        rx_fifo_secded_single;
  logic        rx_fifo_secded_double;
  logic        rx_phy_fifo_secded_single;
  logic        rx_phy_fifo_secded_double;
  logic        tx_fifo_secded_single;
  logic        tx_fifo_secded_double;
  logic        tx_phy_fifo_secded_single;
  logic        tx_phy_fifo_secded_double;
  logic        rx_phy_fifo_ovf_pulse;
  logic        tx_phy_fifo_ovf_pulse;
  logic        ul_fecf_crc_err_pulse;
  logic        farm_tmr_seu_pulse;
  logic        hcpd_tmr_seu_pulse;
  logic        sdls_auth_done_pulse;
  logic        sdls_auth_ok;
  logic        vc_pkt_len_err;
  logic        reasm_pkt_len_err;

  ccsds_clcw_t clcw_scheduled_tc;
  ccsds_clcw_t clcw_scheduled_sys_q;
  logic        clcw_valid_pulse_tc;
  ccsds_plcw_t plcw_scheduled_tc;
  ccsds_plcw_t plcw_scheduled_sys_q;
  logic        plcw_valid_pulse_tc;
  logic [3:0]  sdls_rx_state_dbg;
  logic [31:0]        link_debug_mon_sys;
  logic [15:0]        egse_rs_corr_cnt_sys;
  logic signed [15:0] csr_rx_freq_init;
  logic               phy_carrier_lock;
  logic               phy_symbol_lock;
  (* ASYNC_REG = "TRUE" *) logic phy_car_lock_sys_meta_q, phy_car_lock_sys_sync_q;
  (* ASYNC_REG = "TRUE" *) logic phy_sym_lock_sys_meta_q, phy_sym_lock_sys_sync_q;
  logic signed [15:0] phy_rx_freq_est;
  (* ASYNC_REG = "TRUE" *) logic signed [15:0] phy_freq_est_sys_meta_q, phy_freq_est_sys_sync_q;

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      phy_car_lock_sys_meta_q <= 1'b0;
      phy_car_lock_sys_sync_q <= 1'b0;
      phy_sym_lock_sys_meta_q <= 1'b0;
      phy_sym_lock_sys_sync_q <= 1'b0;
      phy_freq_est_sys_meta_q <= 16'sd0;
      phy_freq_est_sys_sync_q <= 16'sd0;
    end else begin
      phy_car_lock_sys_meta_q <= phy_carrier_lock;
      phy_car_lock_sys_sync_q <= phy_car_lock_sys_meta_q;
      phy_sym_lock_sys_meta_q <= phy_symbol_lock;
      phy_sym_lock_sys_sync_q <= phy_sym_lock_sys_meta_q;
      phy_freq_est_sys_meta_q <= phy_rx_freq_est;
      phy_freq_est_sys_sync_q <= phy_freq_est_sys_meta_q;
    end
  end
  logic [31:0] flt_debug_word_tc;
  logic [31:0] flt_debug_word_tc_q;
  (* ASYNC_REG = "TRUE" *) logic [31:0] flt_debug_meta_q, flt_debug_sync_q;
  logic [31:0] egse_debug_word_sys;

  // Runtime SDLS Provisioning Hardware-Paced 8-Deep Full-64-SA CDC FIFO (clk_sys 100 MHz -> clk_tc_safe 16 MHz)
  // Preserves full 6-bit csr_sa_wr_addr[5:0] (SAs 0..63) with zero modulo-8 aliasing.
  logic         sa_wr_tog_sys_q;
  logic [5:0]   sa_wr_addr_hold_sys_q;
  logic [15:0]  sa_wr_spi_hold_sys_q;
  logic [31:0]  sa_wr_seq_hold_sys_q;
  logic [5:0]   sa_addr_fifo_sys_q [0:7];
  logic [15:0]  sa_spi_fifo_sys_q  [0:7];
  logic [31:0]  sa_seq_fifo_sys_q  [0:7];
  logic [2:0]   sa_fifo_wr_ptr_q;
  logic [2:0]   sa_fifo_rd_ptr_q;
  logic [3:0]   sa_fifo_cnt_q;
  logic [4:0]   sa_cdc_pace_cnt_q;

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      sa_wr_tog_sys_q       <= 1'b0;
      sa_wr_addr_hold_sys_q <= 6'd1;
      sa_wr_spi_hold_sys_q  <= 16'h0001;
      sa_wr_seq_hold_sys_q  <= 32'd0;
      sa_fifo_wr_ptr_q      <= 3'd0;
      sa_fifo_rd_ptr_q      <= 3'd0;
      sa_fifo_cnt_q         <= 4'd0;
      sa_cdc_pace_cnt_q     <= 5'd0;
      for (int k = 0; k < 8; k++) begin
        sa_addr_fifo_sys_q[k] <= 6'd0;
        sa_spi_fifo_sys_q[k]  <= 16'h0001;
        sa_seq_fifo_sys_q[k]  <= 32'd0;
      end
    end else begin
      logic sa_push, sa_pop;
      sa_push = csr_sa_wr_en && (sa_fifo_cnt_q < 4'd8);
      sa_pop  = (sa_cdc_pace_cnt_q == 5'd0) && (sa_fifo_cnt_q != 4'd0);

      if (sa_push) begin
        sa_addr_fifo_sys_q[sa_fifo_wr_ptr_q] <= csr_sa_wr_addr;
        sa_spi_fifo_sys_q[sa_fifo_wr_ptr_q]  <= csr_sa_wr_spi;
        sa_seq_fifo_sys_q[sa_fifo_wr_ptr_q]  <= csr_sa_wr_seq_low;
        sa_fifo_wr_ptr_q                     <= sa_fifo_wr_ptr_q + 3'd1;
      end

      if (sa_cdc_pace_cnt_q != 5'd0) begin
        sa_cdc_pace_cnt_q <= sa_cdc_pace_cnt_q - 5'd1;
      end else if (sa_pop) begin
        sa_wr_tog_sys_q       <= ~sa_wr_tog_sys_q;
        sa_wr_addr_hold_sys_q <= sa_addr_fifo_sys_q[sa_fifo_rd_ptr_q];
        sa_wr_spi_hold_sys_q  <= sa_spi_fifo_sys_q[sa_fifo_rd_ptr_q];
        sa_wr_seq_hold_sys_q  <= sa_seq_fifo_sys_q[sa_fifo_rd_ptr_q];
        sa_fifo_rd_ptr_q      <= sa_fifo_rd_ptr_q + 3'd1;
        sa_cdc_pace_cnt_q     <= 5'd24; // 240 ns (> 3.8 clk_tc_safe cycles) between toggle edges
      end

      unique case ({sa_push, sa_pop})
        2'b10:   sa_fifo_cnt_q <= sa_fifo_cnt_q + 4'd1;
        2'b01:   sa_fifo_cnt_q <= sa_fifo_cnt_q - 4'd1;
        default: sa_fifo_cnt_q <= sa_fifo_cnt_q;
      endcase
    end
  end

  // 2-FF CDC Synchronizers for CSR control signals into clk_tc_safe
  (* ASYNC_REG = "TRUE" *) logic         sdls_en_tc_meta_q,    sdls_en_tc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic         sdls_gcm_tc_meta_q,   sdls_gcm_tc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic         bc_req_tc_meta_q,     bc_req_tc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic         fecf_crc32_tc_meta_q, fecf_crc32_tc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic         tc_seg_tc_meta_q,     tc_seg_tc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [9:0]   scid_10b_tc_meta_q,   scid_10b_tc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [15:0]  scid_16b_tc_meta_q,   scid_16b_tc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [7:0]   win_half_w_tc_meta_q, win_half_w_tc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic         tc_sa_wr_tog_meta_q,  tc_sa_wr_tog_sync_q;
  logic                                  tc_sa_wr_tog_prev_q;
  logic                                  tc_sa_wr_en_pulse;
  (* ASYNC_REG = "TRUE" *) logic [5:0]   tc_sa_wr_addr_meta_q, tc_sa_wr_addr_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [15:0]  tc_sa_wr_spi_meta_q,  tc_sa_wr_spi_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [31:0]  tc_sa_wr_seq_meta_q,  tc_sa_wr_seq_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [15:0]  tc_tx_spi_meta_q,     tc_tx_spi_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [255:0] tc_mkey_meta_q,       tc_mkey_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [1:0]   ul_fec_tc_meta_q,     ul_fec_tc_sync_q;

  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      sdls_en_tc_meta_q    <= 1'b0;
      sdls_en_tc_sync_q    <= 1'b0;
      sdls_gcm_tc_meta_q   <= 1'b0;
      sdls_gcm_tc_sync_q   <= 1'b0;
      bc_req_tc_meta_q     <= 1'b0;
      bc_req_tc_sync_q     <= 1'b0;
      fecf_crc32_tc_meta_q <= 1'b0;
      fecf_crc32_tc_sync_q <= 1'b0;
      tc_seg_tc_meta_q     <= 1'b1;
      tc_seg_tc_sync_q     <= 1'b1;
      scid_10b_tc_meta_q   <= 10'h1AB;
      scid_10b_tc_sync_q   <= 10'h1AB;
      scid_16b_tc_meta_q   <= 16'h1AB0;
      scid_16b_tc_sync_q   <= 16'h1AB0;
      win_half_w_tc_meta_q <= 8'd16;
      win_half_w_tc_sync_q <= 8'd16;
      tc_sa_wr_tog_meta_q  <= 1'b0;
      tc_sa_wr_tog_sync_q  <= 1'b0;
      tc_sa_wr_tog_prev_q  <= 1'b0;
      tc_sa_wr_addr_meta_q <= 6'd1;
      tc_sa_wr_addr_sync_q <= 6'd1;
      tc_sa_wr_spi_meta_q  <= 16'h0001;
      tc_sa_wr_spi_sync_q  <= 16'h0001;
      tc_sa_wr_seq_meta_q  <= 32'd0;
      tc_sa_wr_seq_sync_q  <= 32'd0;
      tc_tx_spi_meta_q     <= 16'h0001;
      tc_tx_spi_sync_q     <= 16'h0001;
      tc_mkey_meta_q       <= 256'h00010203_04050607_08090A0B_0C0D0E0F_10111213_14151617_18191A1B_1C1D1E1F;
      tc_mkey_sync_q       <= 256'h00010203_04050607_08090A0B_0C0D0E0F_10111213_14151617_18191A1B_1C1D1E1F;
      ul_fec_tc_meta_q     <= 2'd1;
      ul_fec_tc_sync_q     <= 2'd1;
    end else begin
      sdls_en_tc_meta_q    <= active_sdls_en;
      sdls_en_tc_sync_q    <= sdls_en_tc_meta_q;
      sdls_gcm_tc_meta_q   <= csr_sdls_gcm_mode;
      sdls_gcm_tc_sync_q   <= sdls_gcm_tc_meta_q;
      bc_req_tc_meta_q     <= active_bc_req_sdls;
      bc_req_tc_sync_q     <= bc_req_tc_meta_q;
      fecf_crc32_tc_meta_q <= csr_fecf_crc32;
      fecf_crc32_tc_sync_q <= fecf_crc32_tc_meta_q;
      tc_seg_tc_meta_q     <= csr_tc_seg_hdr_en;
      tc_seg_tc_sync_q     <= tc_seg_tc_meta_q;
      scid_10b_tc_meta_q   <= csr_scid_10b;
      scid_10b_tc_sync_q   <= scid_10b_tc_meta_q;
      scid_16b_tc_meta_q   <= csr_scid_16b;
      scid_16b_tc_sync_q   <= scid_16b_tc_meta_q;
      win_half_w_tc_meta_q <= csr_win_half_w;
      win_half_w_tc_sync_q <= win_half_w_tc_meta_q;
      tc_sa_wr_tog_meta_q  <= sa_wr_tog_sys_q;
      tc_sa_wr_tog_sync_q  <= tc_sa_wr_tog_meta_q;
      tc_sa_wr_tog_prev_q  <= tc_sa_wr_tog_sync_q;
      tc_sa_wr_addr_meta_q <= sa_wr_addr_hold_sys_q;
      tc_sa_wr_addr_sync_q <= tc_sa_wr_addr_meta_q;
      tc_sa_wr_spi_meta_q  <= sa_wr_spi_hold_sys_q;
      tc_sa_wr_spi_sync_q  <= tc_sa_wr_spi_meta_q;
      tc_sa_wr_seq_meta_q  <= sa_wr_seq_hold_sys_q;
      tc_sa_wr_seq_sync_q  <= tc_sa_wr_seq_meta_q;
      tc_tx_spi_meta_q     <= csr_tx_default_spi;
      tc_tx_spi_sync_q     <= tc_tx_spi_meta_q;
      tc_mkey_meta_q       <= csr_master_key;
      tc_mkey_sync_q       <= tc_mkey_meta_q;
      ul_fec_tc_meta_q     <= ul_fec_override_en;
      ul_fec_tc_sync_q     <= ul_fec_tc_meta_q;
    end
  end
  assign tc_sa_wr_en_pulse = tc_sa_wr_tog_sync_q ^ tc_sa_wr_tog_prev_q;

  // Toggle-to-Pulse 2-FF ASYNC_REG Event Synchronizers into clk_sys for CSR counters
  logic [6:0] evt_tc_pulse_vec;
  logic [6:0] evt_tc_tog_q;
  logic [1:0] evt_tx_pulse_vec;
  logic [1:0] evt_tx_tog_q;
  logic [1:0] evt_adc_pulse_vec;
  logic [1:0] evt_adc_tog_q;

  assign evt_tc_pulse_vec = {
    (ROLE_MODE == 1) ? 1'b0 : (sdls_auth_done_pulse & ~sdls_auth_ok),
    ul_fecf_crc_err_pulse,
    farm_tmr_seu_pulse | hcpd_tmr_seu_pulse,
    ((ROLE_MODE == 1) ? 1'b0 : sa_secded_double_pulse) | rx_phy_fifo_secded_double,
    ((ROLE_MODE == 1) ? 1'b0 : sa_secded_single_pulse) | rx_phy_fifo_secded_single,
    bch_double_err_pulse,
    bch_single_err_pulse
  };
  assign evt_tx_pulse_vec  = {tx_fifo_secded_double | tx_phy_fifo_ovf_pulse, tx_fifo_secded_single};
  assign evt_adc_pulse_vec = {tx_phy_fifo_secded_double | rx_phy_fifo_ovf_pulse, tx_phy_fifo_secded_single};

  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      evt_tc_tog_q <= 7'd0;
    end else begin
      evt_tc_tog_q <= evt_tc_tog_q ^ evt_tc_pulse_vec;
    end
  end

  always_ff @(posedge clk_tx_sym or negedge rst_tx_n) begin
    if (!rst_tx_n) begin
      evt_tx_tog_q <= 2'd0;
    end else begin
      evt_tx_tog_q <= evt_tx_tog_q ^ evt_tx_pulse_vec;
    end
  end

  always_ff @(posedge clk_adc_iq or negedge rst_adc_n) begin
    if (!rst_adc_n) begin
      evt_adc_tog_q <= 2'd0;
    end else begin
      evt_adc_tog_q <= evt_adc_tog_q ^ evt_adc_pulse_vec;
    end
  end

  (* ASYNC_REG = "TRUE" *) logic [10:0] evt_sys_meta_q, evt_sys_sync_q;
  logic [10:0] evt_sys_prev_q;
  logic [10:0] evt_sys_pulse;

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      evt_sys_meta_q <= 11'd0;
      evt_sys_sync_q <= 11'd0;
      evt_sys_prev_q <= 11'd0;
    end else begin
      evt_sys_meta_q <= {evt_adc_tog_q, evt_tx_tog_q, evt_tc_tog_q};
      evt_sys_sync_q <= evt_sys_meta_q;
      evt_sys_prev_q <= evt_sys_sync_q;
    end
  end

  assign evt_sys_pulse = evt_sys_sync_q ^ evt_sys_prev_q;

  // Register LUTRAM FIFO SECDED pulses & PHY AGC gain on clk_sys before CSR logic
  logic rx_fifo_secded_single_q, rx_fifo_secded_double_q;
  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      rx_fifo_secded_single_q <= 1'b0;
      rx_fifo_secded_double_q <= 1'b0;
      phy_agc_gain_sys_meta_q <= 16'd256;
      phy_agc_gain_sys_sync_q <= 16'd256;
    end else begin
      rx_fifo_secded_single_q <= rx_fifo_secded_single;
      rx_fifo_secded_double_q <= rx_fifo_secded_double;
      phy_agc_gain_sys_meta_q <= phy_agc_gain_q8;
      phy_agc_gain_sys_sync_q <= phy_agc_gain_sys_meta_q;
    end
  end

  logic farm_cmd_loss_rec_tc;
  logic hcpd_cmd_loss_rec_tc;
  logic cmd_loss_rec_tc_q;
  (* ASYNC_REG = "TRUE" *) logic cmd_loss_rec_sys_meta_q, cmd_loss_rec_sys_sync_q;

  ccsds_axi_lite_csr u_csr (
    .clk                         (clk_sys),
    .rst_n                       (rst_sys_n),
    .s_axi_awaddr                (s_axi_awaddr),
    .s_axi_awvalid               (s_axi_awvalid),
    .s_axi_awready               (s_axi_awready),
    .s_axi_wdata                 (s_axi_wdata),
    .s_axi_wstrb                 (s_axi_wstrb),
    .s_axi_wvalid                (s_axi_wvalid),
    .s_axi_wready                (s_axi_wready),
    .s_axi_bresp                 (s_axi_bresp),
    .s_axi_bvalid                (s_axi_bvalid),
    .s_axi_bready                (s_axi_bready),
    .s_axi_araddr                (s_axi_araddr),
    .s_axi_arvalid               (s_axi_arvalid),
    .s_axi_arready               (s_axi_arready),
    .s_axi_rdata                 (s_axi_rdata),
    .s_axi_rresp                 (s_axi_rresp),
    .s_axi_rvalid                (s_axi_rvalid),
    .s_axi_rready                (s_axi_rready),
    .pps_1hz_pulse               (pps_1hz_pulse_sys),
    .csr_seu_inject_en           (1'b0),
    .csr_seu_xor_mask            (32'd0),
    .bch_single_err_pulse        (evt_sys_pulse[0]),
    .bch_double_abort_pulse      (evt_sys_pulse[1]),
    .fifo_secded_single_pulse    (evt_sys_pulse[2] | rx_fifo_secded_single_q | evt_sys_pulse[7] | evt_sys_pulse[9] | ((ROLE_MODE == 1) ? sa_secded_single_pulse : 1'b0)),
    .fifo_secded_double_pulse    (evt_sys_pulse[3] | rx_fifo_secded_double_q | evt_sys_pulse[8] | evt_sys_pulse[10] | ((ROLE_MODE == 1) ? sa_secded_double_pulse : 1'b0)),
    .farm1_tmr_seu_pulse         (evt_sys_pulse[4]),
    .frame_crc_err_pulse         (evt_sys_pulse[5]),
    .pkt_len_err_pulse           (vc_pkt_len_err | reasm_pkt_len_err),
    .sdls_mac_err_pulse          (evt_sys_pulse[6] | ((ROLE_MODE == 1) ? (sdls_auth_done_pulse & ~sdls_auth_ok) : 1'b0)),
    .latest_clcw_in              ((active_proto_mode == PROTO_PROX1) ? ccsds_clcw_t'(plcw_scheduled_sys_q) : clcw_scheduled_sys_q),
    .latest_plcw_in              ((csr_prox1_session_en && prox1_last_rx_plcw_val_sys) ? prox1_last_rx_plcw_sys : plcw_scheduled_sys_q),
    .link_debug_mon_in           (link_debug_mon_sys),
    .rs_corr_cnt_in              ((ROLE_MODE == 1) ? egse_rs_corr_cnt_sys : 16'd0),
    .phy_carrier_lock_in         (phy_car_lock_sys_sync_q),
    .phy_symbol_lock_in          (phy_sym_lock_sys_sync_q),
    .cmd_loss_recovery_in        (cmd_loss_rec_sys_sync_q),
    .rx_freq_est_in              (phy_freq_est_sys_sync_q),
    .sa_rd_seq_in                (sa_rd_seq_snap_sys_q),
    .agc_gain_q8_in              (phy_agc_gain_sys_sync_q),
    .prox1_session_state_in      (prox1_sess_state_sys),
    .prox1_session_active_in     (prox1_sess_active_sys),
    .prox1_tx_token_held_in      (prox1_tx_tok_held_sys),
    .prox1_session_fault_in      (prox1_sess_fault_sys),
    .prox1_rx_lockout_in         (prox1_rx_lockout_sys),
    .dl_ar4ja_dec_fail_in        ((ROLE_MODE == 1) ? egse_ar4ja_dec_fail_sys : 1'b0),
    .fop1_state_in               ((ROLE_MODE == 1) ? egse_fop1_state_sys : 2'd0),
    .fop1_sent_q_count_in        ((ROLE_MODE == 1) ? egse_fop1_sent_q_cnt_sys : 8'd0),
    .prox1_tx_vs_in              (prox1_tx_vs_sys),
    .prox1_tx_nnr_in             (prox1_tx_nnr_sys),
    .prox1_rx_vr_in              (prox1_rx_vr_sys),
    .prox1_rx_exp_cnt_in         (prox1_rx_exp_cnt_sys),
    .prox1_sent_q_count_in       (prox1_sent_q_cnt_sys),
    .spacecraft_id_cfg           (csr_scid_10b),
    .uslp_scid_cfg               (csr_scid_16b),
    .proto_mode_cfg              (csr_proto_mode),
    .fec_mode_cfg                (csr_fec_mode),
    .ocf_en_cfg                  (csr_ocf_en),
    .fecf_en_cfg                 (csr_fecf_en),
    .fecf_crc32_cfg              (csr_fecf_crc32),
    .aos_fhec_en_cfg             (csr_aos_fhec_en),
    .tc_seg_hdr_present_cfg      (csr_tc_seg_hdr_en),
    .obt_sec_hdr_en_cfg          (csr_obt_sec_hdr_en),
    .sdls_en_cfg                 (csr_sdls_en),
    .bc_require_sdls_cfg         (csr_bc_req_sdls),
    .srrc_4sps_en_cfg            (csr_srrc_4sps_en),
    .gardner_ted_en_cfg          (csr_gardner_ted_en),
    .fll_assist_en_cfg           (csr_fll_assist_en),
    .sdls_gcm_mode_cfg           (csr_sdls_gcm_mode),
    .tm_rand_en_cfg              (csr_tm_rand_en),
    .turnaround_kaband_cfg       (csr_turnaround_kaband),
    .window_half_w_cfg           (csr_win_half_w),
    .rs_interleave_i_cfg         (csr_rs_interleave),
    .rs_virt_fill_q_cfg          (csr_rs_q_fill),
    .tfdf_byte_len_cfg           (csr_tfdf_len),
    .ul_preamble_octets_cfg      (csr_ul_preamble_octets),
    .dl_preamble_octets_cfg      (csr_dl_preamble_octets),
    .rx_freq_init_cfg            (csr_rx_freq_init),
    .tx_default_spi_cfg          (csr_tx_default_spi),
    .master_key_cfg              (csr_master_key),
    .sa_wr_en                    (csr_sa_wr_en),
    .sa_wr_addr                  (csr_sa_wr_addr),
    .sa_wr_spi                   (csr_sa_wr_spi),
    .sa_wr_seq_low               (csr_sa_wr_seq_low),
    .obt_cuc_timestamp_48b       (csr_obt_cuc_ts),
    .csr_tmr_seu_corrected_pulse (csr_tmr_seu_pulse),
    .fault_irq_out               (fault_irq_out),
    .edac_scrub_req_out          (edac_scrub_req_out),
    .pcm_pm_resid_en_cfg         (csr_pcm_pm_resid_en),
    .pcm_pm_mod_idx_cfg          (csr_pcm_pm_mod_idx),
    .agc_en_cfg                  (csr_agc_en),
    .conv_punct_rate_cfg         (csr_conv_punct_rate),
    .fop1_auto_bc_unlock_en_cfg  (csr_fop1_auto_bc_unlock_en),
    .prox1_session_en_cfg        (csr_prox1_session_en),
    .prox1_is_caller_cfg         (csr_prox1_is_caller),
    .prox1_duplex_mode_cfg       (csr_prox1_duplex_mode),
    .prox1_port_id_cfg           (csr_prox1_port_id),
    .fop1_bc_set_vr_val_cfg      (csr_fop1_bc_set_vr_val),
    .dl_ldpc_max_iter_cfg        (csr_dl_ldpc_max_iter),
    .prox1_start_session_pulse   (csr_prox1_start_pulse),
    .prox1_pass_token_pulse      (csr_prox1_pass_tok_pulse),
    .prox1_local_nmd_pulse       (csr_prox1_local_nmd_pulse),
    .prox1_req_plcw_pulse        (csr_prox1_req_plcw_pulse),
    .prox1_force_reset_pulse     (csr_prox1_force_rst_pulse),
    .fop1_bc_unlock_cmd_pulse    (csr_fop1_bc_unlock_pulse),
    .fop1_bc_set_vr_cmd_pulse    (csr_fop1_bc_set_vr_pulse),
    .fop1_resume_pulse           (csr_fop1_resume_pulse)
  );

  //---------------------------------------------------------------------------
  // 2. Baseband PHY Modem & Wideband T2B/T4B PN Ranging (clk_adc_iq)
  //---------------------------------------------------------------------------
  logic               phy_rx_sym_valid;
  logic [7:0]         phy_rx_sym_byte;
  logic signed [7:0]  wideband_pn_sample;

  logic [31:0]        tx_nco_fcw_unused;
  logic               tx_pn_chip;
  logic               pn_c1_locked_unused;
  logic [19:0]        pn_epoch_unused;

  logic               tx_phy_tvalid;
  logic               tx_phy_tready;
  logic [7:0]         tx_phy_tdata;
  logic [1:0]         gardner_phase_unused;
  (* ASYNC_REG = "TRUE" *) logic       srrc_en_meta_q,    srrc_en_sync_q;
  (* ASYNC_REG = "TRUE" *) logic       gardner_en_meta_q, gardner_en_sync_q;
  (* ASYNC_REG = "TRUE" *) logic       fll_en_meta_q,     fll_en_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [1:0]         kaband_meta_q,     kaband_sync_q;
  (* ASYNC_REG = "TRUE" *) logic signed [15:0] rx_freq_init_meta_q, rx_freq_init_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [1:0]         mod_mode_adc_meta_q,  mod_mode_adc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [1:0]         line_code_adc_meta_q, line_code_adc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic               xband_adc_meta_q,     xband_adc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic               pn_en_adc_meta_q,     pn_en_adc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic               pn_t4b_adc_meta_q,    pn_t4b_adc_sync_q;
  (* ASYNC_REG = "TRUE" *) logic               pcm_pm_resid_meta_q,  pcm_pm_resid_sync_q;
  (* ASYNC_REG = "TRUE" *) logic [1:0]         pcm_pm_idx_meta_q,    pcm_pm_idx_sync_q;
  (* ASYNC_REG = "TRUE" *) logic               agc_en_meta_q,        agc_en_sync_q;

  always_ff @(posedge clk_adc_iq or negedge rst_adc_n) begin
    if (!rst_adc_n) begin
      srrc_en_meta_q       <= 1'b0;
      srrc_en_sync_q       <= 1'b0;
      gardner_en_meta_q    <= 1'b0;
      gardner_en_sync_q    <= 1'b0;
      fll_en_meta_q        <= 1'b0;
      fll_en_sync_q        <= 1'b0;
      kaband_meta_q        <= 2'd0;
      kaband_sync_q        <= 2'd0;
      rx_freq_init_meta_q  <= 16'sd0;
      rx_freq_init_sync_q  <= 16'sd0;
      mod_mode_adc_meta_q  <= 2'd0;
      mod_mode_adc_sync_q  <= 2'd0;
      line_code_adc_meta_q <= 2'd0;
      line_code_adc_sync_q <= 2'd0;
      xband_adc_meta_q     <= 1'b0;
      xband_adc_sync_q     <= 1'b0;
      pn_en_adc_meta_q     <= 1'b0;
      pn_en_adc_sync_q     <= 1'b0;
      pn_t4b_adc_meta_q    <= 1'b0;
      pn_t4b_adc_sync_q    <= 1'b0;
      pcm_pm_resid_meta_q  <= 1'b0;
      pcm_pm_resid_sync_q  <= 1'b0;
      pcm_pm_idx_meta_q    <= 2'd1;
      pcm_pm_idx_sync_q    <= 2'd1;
      agc_en_meta_q        <= 1'b0;
      agc_en_sync_q        <= 1'b0;
    end else begin
      srrc_en_meta_q       <= csr_srrc_4sps_en;
      srrc_en_sync_q       <= srrc_en_meta_q;
      gardner_en_meta_q    <= csr_gardner_ted_en;
      gardner_en_sync_q    <= gardner_en_meta_q;
      fll_en_meta_q        <= csr_fll_assist_en;
      fll_en_sync_q        <= fll_en_meta_q;
      kaband_meta_q        <= csr_turnaround_kaband;
      kaband_sync_q        <= kaband_meta_q;
      rx_freq_init_meta_q  <= csr_rx_freq_init;
      rx_freq_init_sync_q  <= rx_freq_init_meta_q;
      mod_mode_adc_meta_q  <= mod_mode_cfg;
      mod_mode_adc_sync_q  <= mod_mode_adc_meta_q;
      line_code_adc_meta_q <= line_code_cfg;
      line_code_adc_sync_q <= line_code_adc_meta_q;
      xband_adc_meta_q     <= turnaround_xband_cfg;
      xband_adc_sync_q     <= xband_adc_meta_q;
      pn_en_adc_meta_q     <= pn_ranging_en_cfg;
      pn_en_adc_sync_q     <= pn_en_adc_meta_q;
      pn_t4b_adc_meta_q    <= pn_t4b_mode_cfg;
      pn_t4b_adc_sync_q    <= pn_t4b_adc_meta_q;
      pcm_pm_resid_meta_q  <= csr_pcm_pm_resid_en;
      pcm_pm_resid_sync_q  <= pcm_pm_resid_meta_q;
      pcm_pm_idx_meta_q    <= csr_pcm_pm_mod_idx;
      pcm_pm_idx_sync_q    <= pcm_pm_idx_meta_q;
      agc_en_meta_q        <= csr_agc_en;
      agc_en_sync_q        <= agc_en_meta_q;
    end
  end

  logic              phy_rx_soft_valid;
  logic signed [3:0] phy_rx_soft_llr_i;
  logic signed [3:0] phy_rx_soft_llr_q;
  (* ASYNC_REG = "TRUE" *) logic pn_en_sys_meta_q, pn_en_sys_sync_q;

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      pn_en_sys_meta_q <= 1'b0;
      pn_en_sys_sync_q <= 1'b0;
    end else begin
      pn_en_sys_meta_q <= pn_ranging_en_cfg;
      pn_en_sys_sync_q <= pn_en_sys_meta_q;
    end
  end

  ccsds_phy_modem u_phy_modem (
    .clk                      (clk_adc_iq),
    .rst_n                    (rst_adc_n),
    .mod_mode_cfg             (mod_mode_adc_sync_q),
    .line_code_cfg            (line_code_adc_sync_q),
    .turnaround_xband_cfg     (xband_adc_sync_q),
    .turnaround_kaband_cfg    (kaband_sync_q),
    .pn_ranging_en_cfg        (pn_en_adc_sync_q),
    .srrc_4sps_en_cfg         (srrc_en_sync_q),
    .gardner_ted_en_cfg       (gardner_en_sync_q),
    .fll_assist_en_cfg        (fll_en_sync_q),
    .rx_freq_init_cfg         (rx_freq_init_sync_q),
    .tx_pn_chip_in            (tx_pn_chip),
    .rx_i_in                  (phy_rx_i_12b),
    .rx_q_in                  (phy_rx_q_12b),
    .rx_iq_valid_in           (rx_iq_valid_in),
    .rx_sym_valid_out         (phy_rx_sym_valid),
    .rx_sym_byte_out          (phy_rx_sym_byte),
    .wideband_pn_sample_out   (wideband_pn_sample),
    .carrier_lock_out         (phy_carrier_lock),
    .symbol_lock_out          (phy_symbol_lock),
    .gardner_strobe_phase_out (gardner_phase_unused),
    .tx_nco_fcw_out           (tx_nco_fcw_unused),
    .rx_freq_est_out          (phy_rx_freq_est),
    .s_axis_tx_tvalid         (tx_phy_tvalid),
    .s_axis_tx_tready         (tx_phy_tready),
    .s_axis_tx_tdata          (tx_phy_tdata),
    .tx_i_out                 (phy_tx_i_12b),
    .tx_q_out                 (phy_tx_q_12b),
    .tx_iq_valid_out          (tx_iq_valid_out),
    .tx_iq_ready_in           (tx_iq_ready_in),
    .rx_soft_valid_out        (phy_rx_soft_valid),
    .rx_soft_llr_i_out        (phy_rx_soft_llr_i),
    .rx_soft_llr_q_out        (phy_rx_soft_llr_q),
    .pcm_pm_resid_en_cfg      (pcm_pm_resid_sync_q),
    .pcm_pm_mod_idx_cfg       (pcm_pm_idx_sync_q),
    .agc_en_cfg               (agc_en_sync_q),
    .agc_gain_q8_out          (phy_agc_gain_q8)
  );

  ccsds_pn_ranging u_pn_ranging (
    .clk                     (clk_adc_iq),
    .rst_n                   (rst_adc_n),
    .pn_ranging_en_cfg       (pn_en_adc_sync_q),
    .t4b_mode_cfg            (pn_t4b_adc_sync_q),
    .chip_en_in              (rx_iq_valid_in),
    .rx_chip_sample_in       (wideband_pn_sample),
    .tx_pn_chip_out          (tx_pn_chip),
    .pn_c1_locked_out        (pn_c1_locked_unused),
    .pn_all_locked_out       (pn_All_Locked_out),
    .composite_epoch_idx_out (pn_epoch_unused)
  );

  // 2-FF CDC Synchronizers from clk_adc_iq to clk_tc_safe
  (* ASYNC_REG = "TRUE" *) logic carrier_lock_meta_q, carrier_lock_sync_q;
  (* ASYNC_REG = "TRUE" *) logic symbol_lock_meta_q,  symbol_lock_sync_q;
  (* ASYNC_REG = "TRUE" *) logic pn_en_tc_meta_q,     pn_en_tc_sync_q;
  logic ul_burst_flush_tc;

  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      carrier_lock_meta_q <= 1'b0;
      carrier_lock_sync_q <= 1'b0;
      symbol_lock_meta_q  <= 1'b0;
      symbol_lock_sync_q  <= 1'b0;
      pn_en_tc_meta_q     <= 1'b0;
      pn_en_tc_sync_q     <= 1'b0;
    end else begin
      carrier_lock_meta_q <= phy_carrier_lock;
      carrier_lock_sync_q <= carrier_lock_meta_q;
      symbol_lock_meta_q  <= phy_symbol_lock;
      symbol_lock_sync_q  <= symbol_lock_meta_q;
      pn_en_tc_meta_q     <= pn_ranging_en_cfg;
      pn_en_tc_sync_q     <= pn_en_tc_meta_q;
    end
  end

  assign ul_burst_flush_tc = pn_en_tc_sync_q;

  //---------------------------------------------------------------------------
  // 2B. Uplink Rx Asynchronous CDC FIFO (`u_rx_phy_cdc_fifo`) & MSB-First
  //     Bit-to-LLR Serializer (`clk_adc_iq` -> `clk_tc_safe`)
  //---------------------------------------------------------------------------
  logic [7:0]        rx_phy_fifo_tdata;
  logic [0:0]        rx_phy_fifo_tkeep_unused;
  logic              rx_phy_fifo_tvalid;
  logic              rx_phy_fifo_tready;
  logic              rx_phy_fifo_tlast_unused;
  ccsds_tuser_t      rx_phy_fifo_tuser_unused;
  logic              rx_phy_fifo_wr_ready_unused;
  logic [8:0]        rx_phy_fifo_comm_cnt_unused;
  logic [8:0]        rx_phy_fifo_spec_cnt_unused;

  logic              rx_phy_ser_busy_q;
  logic [7:0]        rx_phy_ser_byte_q;
  logic [2:0]        rx_phy_ser_bit_idx_q;
  logic              phy_tc_sym_valid;
  logic signed [3:0] phy_tc_sym_llr;

  ccsds_cdc_fifo_ecc #(
    .DATA_WIDTH    (8),
    .DEPTH_WORDS   (256),
    .ROLLBACK_MODE (1'b0),
    .WATERMARK_MODE(1'b0)
  ) u_rx_phy_cdc_fifo (
    .clk_wr                   (clk_adc_iq),
    .rst_wr_n                 (rst_adc_n),
    .clk_rd                   (clk_tc_safe),
    .rst_rd_n                 (rst_tc_n),
    .cut_through_en           (1'b1),
    .watermark_words          (9'd0),
    .frame_commit_pulse       (1'b0),
    .frame_rollback_pulse     (1'b0),
    .seu_inject_en            (1'b0),
    .seu_inject_addr          (8'd0),
    .seu_inject_bit           (6'd0),
    .s_axis_tdata             (phy_rx_sym_byte),
    .s_axis_tkeep             (1'b1),
    .s_axis_tvalid            (phy_rx_sym_valid && !pn_en_adc_sync_q),
    .s_axis_tready            (rx_phy_fifo_wr_ready_unused),
    .s_axis_tlast             (1'b0),
    .s_axis_tuser             ('0),
    .m_axis_tdata             (rx_phy_fifo_tdata),
    .m_axis_tkeep             (rx_phy_fifo_tkeep_unused),
    .m_axis_tvalid            (rx_phy_fifo_tvalid),
    .m_axis_tready            (rx_phy_fifo_tready),
    .m_axis_tlast             (rx_phy_fifo_tlast_unused),
    .m_axis_tuser             (rx_phy_fifo_tuser_unused),
    .committed_count          (rx_phy_fifo_comm_cnt_unused),
    .speculative_count        (rx_phy_fifo_spec_cnt_unused),
    .ecc_single_err_corrected (rx_phy_fifo_secded_single),
    .ecc_double_err_uncorr    (rx_phy_fifo_secded_double),
    .rollback_overflow_err    (rx_phy_fifo_ovf_pulse)
  );

  // 4-Bit Soft-Decision LLR CDC FIFO for Uplink Short-LDPC(128,64) (`clk_adc_iq` -> `clk_tc_safe`)
  // Packs 2 LLRs {llr_i, llr_q} with tlast=1 for QPSK/OQPSK, or 1 LLR {4'd0, llr_i} with tlast=0 for BPSK/PCM-PM.
  // Sign convention negated from modem (+7='1') to ASM/LDPC (+7='0', -7='1').
  logic              ul_soft_is_2bit_adc;
  logic signed [3:0] ul_soft_llr_i_ldpc;
  logic signed [3:0] ul_soft_llr_q_ldpc;
  logic signed [3:0] ul_soft_pack_hi_q;
  logic              ul_soft_pack_has_hi_q;
  logic              ul_soft_wr_valid;
  logic [7:0]        ul_soft_wr_data;
  logic [7:0]        ul_soft_fifo_tdata;
  logic [0:0]        ul_soft_fifo_tkeep_unused;
  logic              ul_soft_fifo_tvalid;
  logic              ul_soft_fifo_tready;
  logic              ul_soft_fifo_tlast;
  ccsds_tuser_t      ul_soft_fifo_tuser_unused;
  logic              ul_soft_fifo_wr_rdy_unused;
  logic [10:0]       ul_soft_fifo_comm_unused;
  logic [10:0]       ul_soft_fifo_spec_unused;
  logic              ul_soft_fifo_s_unused, ul_soft_fifo_d_unused, ul_soft_fifo_o_unused;
  logic              ul_soft_hi_done_q;
  logic              ul_soft_tc_valid;
  logic signed [3:0] ul_soft_tc_llr;

  assign ul_soft_is_2bit_adc = (mod_mode_adc_sync_q == 2'd1) || (mod_mode_adc_sync_q == 2'd2);
  assign ul_soft_llr_i_ldpc  = -phy_rx_soft_llr_i;
  assign ul_soft_llr_q_ldpc  = -phy_rx_soft_llr_q;

  always_ff @(posedge clk_adc_iq or negedge rst_adc_n) begin
    if (!rst_adc_n) begin
      ul_soft_pack_hi_q     <= 4'sd0;
      ul_soft_pack_has_hi_q <= 1'b0;
    end else if (pn_en_adc_sync_q || ul_soft_is_2bit_adc || (ROLE_MODE == 1)) begin
      ul_soft_pack_has_hi_q <= 1'b0;
    end else if (phy_rx_soft_valid) begin
      if (!ul_soft_pack_has_hi_q) begin
        ul_soft_pack_hi_q     <= ul_soft_llr_i_ldpc;
        ul_soft_pack_has_hi_q <= 1'b1;
      end else begin
        ul_soft_pack_has_hi_q <= 1'b0;
      end
    end
  end

  assign ul_soft_wr_valid = phy_rx_soft_valid && !pn_en_adc_sync_q && (ROLE_MODE != 1) &&
                            (ul_soft_is_2bit_adc || ul_soft_pack_has_hi_q);
  assign ul_soft_wr_data  = ul_soft_is_2bit_adc
                            ? {ul_soft_llr_i_ldpc, ul_soft_llr_q_ldpc}
                            : {ul_soft_pack_hi_q,  ul_soft_llr_i_ldpc};

  ccsds_cdc_fifo_ecc #(
    .DATA_WIDTH    (8),
    .DEPTH_WORDS   (1024),
    .ROLLBACK_MODE (1'b0),
    .WATERMARK_MODE(1'b0)
  ) u_ul_soft_llr_cdc_fifo (
    .clk_wr                   (clk_adc_iq),
    .rst_wr_n                 (rst_adc_n),
    .clk_rd                   (clk_tc_safe),
    .rst_rd_n                 (rst_tc_n),
    .cut_through_en           (1'b1),
    .watermark_words          (11'd0),
    .frame_commit_pulse       (1'b0),
    .frame_rollback_pulse     (1'b0),
    .seu_inject_en            (1'b0),
    .seu_inject_addr          (10'd0),
    .seu_inject_bit           (6'd0),
    .s_axis_tdata             (ul_soft_wr_data),
    .s_axis_tkeep             (1'b1),
    .s_axis_tvalid            (ul_soft_wr_valid),
    .s_axis_tready            (ul_soft_fifo_wr_rdy_unused),
    .s_axis_tlast             (1'b1),
    .s_axis_tuser             ('0),
    .m_axis_tdata             (ul_soft_fifo_tdata),
    .m_axis_tkeep             (ul_soft_fifo_tkeep_unused),
    .m_axis_tvalid            (ul_soft_fifo_tvalid),
    .m_axis_tready            (ul_soft_fifo_tready),
    .m_axis_tlast             (ul_soft_fifo_tlast),
    .m_axis_tuser             (ul_soft_fifo_tuser_unused),
    .committed_count          (ul_soft_fifo_comm_unused),
    .speculative_count        (ul_soft_fifo_spec_unused),
    .ecc_single_err_corrected (ul_soft_fifo_s_unused),
    .ecc_double_err_uncorr    (ul_soft_fifo_d_unused),
    .rollback_overflow_err    (ul_soft_fifo_o_unused)
  );

  logic signed [3:0] asm_cb_llr;
  logic              asm_cb_hard_bit;
  logic              asm_cb_start_pulse;
  logic              asm_cb_valid;
  logic              asm_sync_locked;
  logic              asm_phase_inverted;
  logic              bch_cltu_ended_pulse;
  logic              ldpc_tail_pulse;
  logic              ldpc_converged_pulse;
  logic              ldpc_abort_pulse;
  logic              ul_ldpc_mode_en;
  logic              ul_ldpc_mode_tc_en;
  logic [6:0]        ldpc_ser_bit_cnt_q;
  logic [62:0]       ldpc_ser_hdr63_q;
  logic              ldpc_ser_wait_q;
  logic [3:0]        ldpc_ser_emit_cnt_q;
  logic [7:0]        ldpc_dec_tdata;
  logic              ldpc_dec_tvalid;
  logic              ldpc_dec_tready;
  logic              ldpc_dec_tlast;
  logic              ldpc_dec_tabort;

  assign ul_ldpc_mode_en    = (ul_fec_override_en == 2'd2) || (ul_fec_override_en == 2'd3);
  assign ul_ldpc_mode_tc_en = (ul_fec_tc_sync_q == 2'd2)   || (ul_fec_tc_sync_q == 2'd3);
  assign rx_phy_fifo_tready = ul_burst_flush_tc || ul_ldpc_mode_tc_en ||
                              ((!rx_phy_ser_busy_q || (rx_phy_ser_bit_idx_q == 3'd0)) &&
                               !s_axis_ul_sym_tvalid && !ldpc_ser_wait_q);
  assign ul_soft_fifo_tready = ul_burst_flush_tc || !ul_ldpc_mode_tc_en || s_axis_ul_sym_tvalid ||
                               (!ldpc_ser_wait_q && (!ul_soft_fifo_tlast || ul_soft_hi_done_q));

  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      rx_phy_ser_busy_q    <= 1'b0;
      rx_phy_ser_byte_q    <= 8'd0;
      rx_phy_ser_bit_idx_q <= 3'd7;
      ldpc_ser_bit_cnt_q   <= 7'd0;
      ldpc_ser_hdr63_q     <= 63'd0;
      ldpc_ser_wait_q      <= 1'b0;
      ldpc_ser_emit_cnt_q  <= 4'd0;
      ul_soft_hi_done_q    <= 1'b0;
    end else begin
      if (ul_burst_flush_tc || !ul_ldpc_mode_tc_en || !asm_sync_locked || ldpc_tail_pulse || ldpc_abort_pulse) begin
        ldpc_ser_bit_cnt_q  <= 7'd0;
        ldpc_ser_hdr63_q    <= 63'd0;
        ldpc_ser_wait_q     <= 1'b0;
        ldpc_ser_emit_cnt_q <= 4'd0;
      end else if (ldpc_ser_wait_q) begin
        if (ldpc_ser_emit_cnt_q == 4'd8) begin
          if (!ldpc_dec_tvalid || ldpc_dec_tready) begin
            ldpc_ser_wait_q     <= 1'b0;
            ldpc_ser_emit_cnt_q <= 4'd0;
          end
        end else if (ldpc_dec_tvalid && ldpc_dec_tready) begin
          ldpc_ser_emit_cnt_q <= ldpc_ser_emit_cnt_q + 4'd1;
        end
      end else if (asm_cb_valid) begin
        if (asm_cb_start_pulse) begin
          ldpc_ser_hdr63_q   <= {62'd0, asm_cb_hard_bit};
          ldpc_ser_bit_cnt_q <= 7'd1;
        end else begin
          logic [63:0] ser_tail_diff;
          logic [6:0]  ser_tail_err;
          ser_tail_diff = {ldpc_ser_hdr63_q, asm_cb_hard_bit} ^ CLTU_TAIL_SEQ_LDPC_55;
          ser_tail_err  = 7'd0;
          for (int b = 0; b < 64; b++) begin
            ser_tail_err = ser_tail_err + {6'd0, ser_tail_diff[b]};
          end
          if (ldpc_ser_bit_cnt_q < 7'd63) begin
            ldpc_ser_hdr63_q <= {ldpc_ser_hdr63_q[61:0], asm_cb_hard_bit};
          end
          if ((ldpc_ser_bit_cnt_q == 7'd63) && (ser_tail_err <= 7'd2)) begin
            ldpc_ser_bit_cnt_q <= 7'd0;
          end else if (ldpc_ser_bit_cnt_q == 7'd127) begin
            ldpc_ser_bit_cnt_q  <= 7'd0;
            ldpc_ser_wait_q     <= 1'b1;
            ldpc_ser_emit_cnt_q <= 4'd0;
          end else begin
            ldpc_ser_bit_cnt_q <= ldpc_ser_bit_cnt_q + 7'd1;
          end
        end
      end

      if (s_axis_ul_sym_tvalid || ul_burst_flush_tc || !ul_ldpc_mode_tc_en) begin
        ul_soft_hi_done_q <= 1'b0;
      end else if (!ldpc_ser_wait_q && ul_soft_fifo_tvalid) begin
        if (ul_soft_fifo_tlast) begin
          ul_soft_hi_done_q <= ~ul_soft_hi_done_q;
        end else begin
          ul_soft_hi_done_q <= 1'b0;
        end
      end

      if (s_axis_ul_sym_tvalid || ul_burst_flush_tc || ul_ldpc_mode_tc_en) begin
        rx_phy_ser_busy_q    <= 1'b0;
        rx_phy_ser_bit_idx_q <= 3'd7;
      end else if (!ldpc_ser_wait_q) begin
        if (!rx_phy_ser_busy_q) begin
          if (rx_phy_fifo_tvalid) begin
            rx_phy_ser_busy_q    <= 1'b1;
            rx_phy_ser_byte_q    <= rx_phy_fifo_tdata;
            rx_phy_ser_bit_idx_q <= 3'd7;
          end
        end else begin
          if (rx_phy_ser_bit_idx_q == 3'd0) begin
            if (rx_phy_fifo_tvalid) begin
              rx_phy_ser_busy_q    <= 1'b1;
              rx_phy_ser_byte_q    <= rx_phy_fifo_tdata;
              rx_phy_ser_bit_idx_q <= 3'd7;
            end else begin
              rx_phy_ser_busy_q    <= 1'b0;
              rx_phy_ser_bit_idx_q <= 3'd7;
            end
          end else begin
            rx_phy_ser_bit_idx_q <= rx_phy_ser_bit_idx_q - 3'd1;
          end
        end
      end
    end
  end

  assign ul_soft_tc_valid = ul_soft_fifo_tvalid && !s_axis_ul_sym_tvalid && !ldpc_ser_wait_q;
  assign ul_soft_tc_llr   = (ul_soft_fifo_tlast && !ul_soft_hi_done_q)
                            ? $signed(ul_soft_fifo_tdata[7:4])
                            : $signed(ul_soft_fifo_tdata[3:0]);

  assign phy_tc_sym_valid = ul_ldpc_mode_tc_en
                            ? ul_soft_tc_valid
                            : (rx_phy_ser_busy_q && !s_axis_ul_sym_tvalid && !ldpc_ser_wait_q);
  assign phy_tc_sym_llr   = ul_ldpc_mode_tc_en
                            ? ul_soft_tc_llr
                            : (rx_phy_ser_byte_q[rx_phy_ser_bit_idx_q] ? -4'sd7 : 4'sd7);

  //---------------------------------------------------------------------------
  // 3. Uplink ASM Correlator, BCH(63,56), Short-LDPC & TC Scrambler (clk_tc_safe)
  //---------------------------------------------------------------------------

  ccsds_asm_correlator u_asm_corr (
    .clk                 (clk_tc_safe),
    .rst_n               (rst_tc_n),
    .sync_mode           (ul_ldpc_mode_tc_en ? 2'd1 : 2'd0),
    .hamming_thresh      (ul_ldpc_mode_tc_en ? 3'd3 : 3'd1),
    .tail_or_abort_pulse (ul_burst_flush_tc || (ul_ldpc_mode_tc_en ? (ldpc_tail_pulse | ldpc_abort_pulse) : bch_cltu_ended_pulse)),
    .sym_llr_in          (s_axis_ul_sym_tvalid ? s_axis_ul_sym_tdata[3:0] : phy_tc_sym_llr),
    .sym_valid_in        (s_axis_ul_sym_tvalid ? 1'b1 : phy_tc_sym_valid),
    .cb_llr_out          (asm_cb_llr),
    .cb_hard_bit_out     (asm_cb_hard_bit),
    .cb_start_pulse      (asm_cb_start_pulse),
    .cb_valid_out        (asm_cb_valid),
    .sync_locked         (asm_sync_locked),
    .phase_inverted      (asm_phase_inverted)
  );

  logic [7:0] bch_dec_tdata;
  logic       bch_dec_tvalid;
  logic       bch_dec_tready;
  logic       bch_dec_tlast;
  logic       bch_dec_tabort;

  ccsds_bch6356_dec u_bch_dec (
    .clk                    (clk_tc_safe),
    .rst_n                  (rst_tc_n),
    .tc_derand_en           (1'b1),
    .cb_hard_bit_in         (asm_cb_hard_bit),
    .cb_start_pulse         (asm_cb_start_pulse && !ul_ldpc_mode_tc_en),
    .cb_valid_in            (asm_cb_valid && !ul_ldpc_mode_tc_en),
    .cltu_ended_pulse       (bch_cltu_ended_pulse),
    .bch_single_err_pulse   (bch_single_err_pulse),
    .bch_double_abort_pulse (bch_double_err_pulse),
    .m_axis_tdata           (bch_dec_tdata),
    .m_axis_tvalid          (bch_dec_tvalid),
    .m_axis_tready          (bch_dec_tready),
    .m_axis_tlast           (bch_dec_tlast),
    .m_axis_tabort          (bch_dec_tabort)
  );

  generate
    if (ENABLE_UL_LDPC) begin : g_ul_short_ldpc
      ccsds_ul_short_ldpc_dec u_short_ldpc_dec (
        .clk                      (clk_tc_safe),
        .rst_n                    (rst_tc_n),
        .ldpc_mode_512_en         (ul_fec_tc_sync_q == 2'd2),
        .tc_derand_en             (1'b1),
        .cb_llr_in                (asm_cb_llr),
        .cb_hard_bit_in           (asm_cb_hard_bit),
        .cb_start_pulse           (asm_cb_start_pulse && ul_ldpc_mode_tc_en),
        .cb_valid_in              (asm_cb_valid && ul_ldpc_mode_tc_en),
        .ldpc_tail_detected_pulse (ldpc_tail_pulse),
        .ldpc_converged_pulse     (ldpc_converged_pulse),
        .ldpc_uncorr_abort_pulse  (ldpc_abort_pulse),
        .m_axis_tdata             (ldpc_dec_tdata),
        .m_axis_tvalid            (ldpc_dec_tvalid),
        .m_axis_tready            (ldpc_dec_tready),
        .m_axis_tlast             (ldpc_dec_tlast),
        .m_axis_tabort            (ldpc_dec_tabort)
      );
    end else begin : g_no_ul_short_ldpc
      assign ldpc_tail_pulse      = 1'b0;
      assign ldpc_converged_pulse = 1'b0;
      assign ldpc_abort_pulse     = 1'b0;
      assign ldpc_dec_tdata       = 8'd0;
      assign ldpc_dec_tvalid      = 1'b0;
      assign ldpc_dec_tlast       = 1'b0;
      assign ldpc_dec_tabort      = 1'b0;
    end
  endgenerate

  logic [7:0]   tc_descram_tdata;
  logic [0:0]   tc_descram_tkeep;
  logic         tc_descram_tvalid;
  logic         tc_descram_tready;
  logic         tc_descram_tlast;
  ccsds_tuser_t tc_descram_tuser;

  ccsds_lfsr_scrambler #(
    .DATA_WIDTH(8)
  ) u_tc_descram (
    .clk              (clk_tc_safe),
    .rst_n            (rst_tc_n),
    .bypass_en        (1'b1),
    .mode_tc_not_tm   (1'b1),
    .lfsr_reseed_sync (asm_cb_start_pulse),
    .s_axis_tdata     ((ul_fec_tc_sync_q == 2'd2 || ul_fec_tc_sync_q == 2'd3) ? ldpc_dec_tdata  :
                       (s_axis_ul_sym_tvalid && (ul_fec_tc_sync_q == 2'd0))     ? s_axis_ul_sym_tdata  : bch_dec_tdata),
    .s_axis_tkeep     (1'b1),
    .s_axis_tvalid    ((ul_fec_tc_sync_q == 2'd2 || ul_fec_tc_sync_q == 2'd3) ? ldpc_dec_tvalid :
                       (s_axis_ul_sym_tvalid && (ul_fec_tc_sync_q == 2'd0))     ? s_axis_ul_sym_tvalid : bch_dec_tvalid),
    .s_axis_tready    (s_axis_ul_sym_tready),
    .s_axis_tlast     ((ul_fec_tc_sync_q == 2'd2 || ul_fec_tc_sync_q == 2'd3) ? ldpc_dec_tlast  :
                       (s_axis_ul_sym_tvalid && (ul_fec_tc_sync_q == 2'd0))     ? s_axis_ul_sym_tlast  : bch_dec_tlast),
    .s_axis_tuser     ('0),
    .m_axis_tdata     (tc_descram_tdata),
    .m_axis_tkeep     (tc_descram_tkeep),
    .m_axis_tvalid    (tc_descram_tvalid),
    .m_axis_tready    (tc_descram_tready),
    .m_axis_tlast     (tc_descram_tlast),
    .m_axis_tuser     (tc_descram_tuser)
  );

  assign bch_dec_tready  = tc_descram_tready;
  assign ldpc_dec_tready = tc_descram_tready;

  //---------------------------------------------------------------------------
  // 4. Uplink Deframer, Proximity-1 PLCW, COP-1 FARM-1, SDLS & HCPD (clk_tc_safe)
  //---------------------------------------------------------------------------
  ccsds_tc_prim_hdr_t    parsed_tc_hdr;
  ccsds_tc_seg_hdr_t     parsed_tc_seg_hdr;
  ccsds_prox1_prim_hdr_t parsed_prox1_hdr;
  ccsds_uslp_trunc_hdr_t parsed_uslp_trunc_hdr;
  ccsds_uslp_ext_hdr_t   parsed_uslp_ext_hdr;
  ccsds_uslp_tfdf_hdr_t  parsed_uslp_tfdf_hdr;
  logic [2:0]            detected_proto_mode;
  logic [31:0]           extracted_ocf_word;
  logic                  extracted_ocf_valid;
  logic                  ul_frame_done_pulse;
  logic                  ul_frame_crc_ok;
  logic                  ul_frame_commit_pulse;
  logic                  ul_frame_rollback_pulse;

  logic [7:0]            ul_deframed_tdata;
  logic                  ul_deframed_tvalid;
  logic                  ul_deframed_tready;
  logic                  ul_deframed_tlast;

  ccsds_tc_uslp_deframer u_ul_deframer (
    .clk                      (clk_tc_safe),
    .rst_n                    (rst_tc_n),
    .spacecraft_id_cfg        (scid_10b_tc_sync_q),
    .uslp_scid_cfg            (scid_16b_tc_sync_q),
    .uslp_trunc_frame_len_cfg (16'd16),
    .uslp_tfdf_3byte_en_cfg   (1'b0),
    .fecf_crc32_cfg           (fecf_crc32_tc_sync_q),
    .tc_seg_hdr_present_cfg   (tc_seg_tc_sync_q),
    .s_axis_tdata             (tc_descram_tdata),
    .s_axis_tvalid            (tc_descram_tvalid),
    .s_axis_tready            (tc_descram_tready),
    .s_axis_tlast             (tc_descram_tlast),
    .s_axis_tabort            (ul_burst_flush_tc || ((ul_fec_tc_sync_q == 2'd2 || ul_fec_tc_sync_q == 2'd3) ? ldpc_dec_tabort : bch_dec_tabort)),
    .parsed_tc_hdr            (parsed_tc_hdr),
    .parsed_tc_seg_hdr        (parsed_tc_seg_hdr),
    .parsed_prox1_hdr         (parsed_prox1_hdr),
    .parsed_uslp_trunc_hdr    (parsed_uslp_trunc_hdr),
    .parsed_uslp_ext_hdr      (parsed_uslp_ext_hdr),
    .parsed_uslp_tfdf_hdr     (parsed_uslp_tfdf_hdr),
    .detected_proto_mode      (detected_proto_mode),
    .extracted_ocf_word       (extracted_ocf_word),
    .extracted_ocf_valid      (extracted_ocf_valid),
    .frame_done_pulse         (ul_frame_done_pulse),
    .frame_crc_ok             (ul_frame_crc_ok),
    .frame_crc_err_pulse      (ul_fecf_crc_err_pulse),
    .frame_commit_pulse       (ul_frame_commit_pulse),
    .frame_rollback_pulse     (ul_frame_rollback_pulse),
    .m_axis_tdata             (ul_deframed_tdata),
    .m_axis_tvalid            (ul_deframed_tvalid),
    .m_axis_tready            (ul_deframed_tready),
    .m_axis_tlast             (ul_deframed_tlast)
  );

  // Capture first 3 command bytes for COP-1 Type-BC / Proximity-1 SPDU directives
  logic [7:0] cmd_byte0_q, cmd_byte1_q, cmd_byte2_q;
  logic [2:0] cmd_len_q;

  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      cmd_byte0_q <= 8'd0;
      cmd_byte1_q <= 8'd0;
      cmd_byte2_q <= 8'd0;
      cmd_len_q   <= 3'd0;
    end else if (ul_frame_done_pulse || ul_frame_rollback_pulse || ul_burst_flush_tc) begin
      cmd_len_q   <= 3'd0;
    end else if (ul_deframed_tvalid && ul_deframed_tready) begin
      if (cmd_len_q == 3'd0) cmd_byte0_q <= ul_deframed_tdata;
      if (cmd_len_q == 3'd1) cmd_byte1_q <= ul_deframed_tdata;
      if (cmd_len_q == 3'd2) cmd_byte2_q <= ul_deframed_tdata;
      if (cmd_len_q < 3'd7)  cmd_len_q   <= cmd_len_q + 3'd1;
    end
  end

  logic copp_accept_pulse, copp_reject_pulse;
  logic ul_sdls_req_auth;
  logic ul_sdls_auth_seen_q;
  logic ul_frame_done_pend_q;
  logic ul_frame_crc_ok_pend_q;
  logic ul_frame_done_synced;
  logic ul_frame_crc_ok_synced;

  ccsds_prox1_plcw_ctrl u_prox1_plcw (
    .clk               (clk_tc_safe),
    .rst_n             (rst_tc_n),
    .no_rf_avail       (~carrier_lock_sync_q),
    .no_bit_lock       (~symbol_lock_sync_q),
    .wait_flag_in      (1'b0),
    .window_half_w     (win_half_w_tc_sync_q),
    .prox1_hdr_in      (parsed_prox1_hdr),
    .spdu_cmd_byte0    (cmd_byte0_q),
    .spdu_cmd_byte1    (cmd_byte1_q),
    .frame_done_pulse  (ul_frame_done_synced && (detected_proto_mode == PROTO_PROX1)),
    .frame_crc_ok      (ul_frame_crc_ok_synced && (!ul_sdls_req_auth || sdls_auth_ok)),
    .copp_accept_pulse (copp_accept_pulse),
    .copp_reject_pulse (copp_reject_pulse),
    .plcw_out          (plcw_scheduled_tc),
    .plcw_valid_pulse  (plcw_valid_pulse_tc)
  );

  logic [7:0]  sdls_rx_tdata;
  logic        sdls_rx_tvalid;
  logic        sdls_rx_tready;
  logic        sdls_rx_tlast;
  logic [15:0] rx_active_spi_unused;

  logic [7:0]  vc_tfdf_tdata;
  logic        vc_tfdf_tvalid;
  logic        vc_tfdf_tready;
  logic        vc_tfdf_tlast;
  logic [2:0]  vc_tfdf_vcid;
  logic [10:0] vc_tfdf_fhp;
  logic        vc_tfdf_is_oid;

  logic [7:0]  sdls_tx_tdata;
  logic        sdls_tx_tvalid;
  logic        sdls_tx_tready;
  logic        sdls_tx_tlast;
  logic        dl_framer_tfdf_tready;
  logic [7:0]  egse_ul_sdls_in_tdata;
  logic        egse_ul_sdls_in_tvalid;
  logic        egse_ul_sdls_in_tlast;
  logic        egse_ul_sdls_out_tready;
  logic [7:0]  egse_dl_sdls_in_tdata;
  logic        egse_dl_sdls_in_tvalid;
  logic        egse_dl_sdls_in_tready;
  logic        egse_dl_sdls_in_tlast;
  logic        sdls_rx_in_tready;
  logic        rx_reasm_tready;
  logic        egse_dl_crc_err;

  // 128-Byte Synchronous Elastic Buffer between u_ul_deframer and u_sdls (clk_tc_safe)
  // Absorbs 62-cycle AES-128-GCM keystream/GHASH pauses without stalling u_bch_dec or dropping octets
  (* ram_style = "distributed" *) logic [8:0] ul_sdls_fifo_mem [0:127];
  logic [6:0] ul_sdls_wr_ptr_q, ul_sdls_rd_ptr_q;
  logic [7:0] ul_sdls_cnt_q;
  logic       ul_sdls_fifo_tvalid;
  logic [7:0] ul_sdls_fifo_tdata;
  logic       ul_sdls_fifo_tlast;
  logic       ul_sdls_fifo_push, ul_sdls_fifo_pop;

  assign ul_deframed_tready  = 1'b1;
  assign ul_sdls_fifo_tvalid = (ul_sdls_cnt_q != 8'd0);
  assign ul_sdls_fifo_tdata  = ul_sdls_fifo_mem[ul_sdls_rd_ptr_q][7:0];
  assign ul_sdls_fifo_tlast  = ul_sdls_fifo_mem[ul_sdls_rd_ptr_q][8];
  assign ul_sdls_fifo_push   = (ROLE_MODE != 1) && ul_deframed_tvalid && (ul_sdls_cnt_q < 8'd128);
  assign ul_sdls_fifo_pop    = (ROLE_MODE != 1) && ul_sdls_fifo_tvalid && sdls_rx_in_tready;

  always_ff @(posedge clk_tc_safe) begin
    if (ul_sdls_fifo_push) begin
      ul_sdls_fifo_mem[ul_sdls_wr_ptr_q] <= {ul_deframed_tlast, ul_deframed_tdata};
    end
  end

  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      ul_sdls_wr_ptr_q <= 7'd0;
      ul_sdls_rd_ptr_q <= 7'd0;
      ul_sdls_cnt_q    <= 8'd0;
    end else if (ul_frame_rollback_pulse || ul_burst_flush_tc) begin
      ul_sdls_wr_ptr_q <= 7'd0;
      ul_sdls_rd_ptr_q <= 7'd0;
      ul_sdls_cnt_q    <= 8'd0;
    end else begin
      if (ul_sdls_fifo_push) begin
        ul_sdls_wr_ptr_q <= ul_sdls_wr_ptr_q + 7'd1;
      end
      if (ul_sdls_fifo_pop) begin
        ul_sdls_rd_ptr_q <= ul_sdls_rd_ptr_q + 7'd1;
      end
      case ({ul_sdls_fifo_push, ul_sdls_fifo_pop})
        2'b10:  ul_sdls_cnt_q <= ul_sdls_cnt_q + 8'd1;
        2'b01:  ul_sdls_cnt_q <= ul_sdls_cnt_q - 8'd1;
        default: ul_sdls_cnt_q <= ul_sdls_cnt_q;
      endcase
    end
  end

  assign egse_dl_sdls_in_tready = (ROLE_MODE == 1) ? sdls_rx_in_tready : 1'b1;
  assign sdls_tx_tready         = (ROLE_MODE == 1) ? egse_ul_sdls_out_tready : dl_framer_tfdf_tready;

  generate
    if (ENABLE_SDLS) begin : g_sdls_engine
      ccsds_sdls_engine #(
        .SYNC_TX_CFG_CDC            (ROLE_MODE != 1)
      ) u_sdls (
        .clk                        ((ROLE_MODE == 1) ? clk_sys : clk_tc_safe),
        .rst_n                      ((ROLE_MODE == 1) ? rst_sys_n : rst_tc_n),
        .clk_tx                     (clk_sys),
        .rst_tx_n                   (rst_sys_n),
        .sdls_en_cfg                ((ROLE_MODE == 1) ? active_sdls_en : sdls_en_tc_sync_q),
        .sdls_gcm_mode_cfg          ((ROLE_MODE == 1) ? csr_sdls_gcm_mode : sdls_gcm_tc_sync_q),
        .bc_require_sdls_cfg        ((ROLE_MODE == 1) ? active_bc_req_sdls : bc_req_tc_sync_q),
        .tx_default_spi_cfg         (csr_tx_default_spi),
        .master_key_cfg             ((ROLE_MODE == 1) ? csr_master_key : tc_mkey_sync_q),
        .sa_wr_en                   ((ROLE_MODE == 1) ? csr_sa_wr_en : tc_sa_wr_en_pulse),
        .sa_wr_addr                 ((ROLE_MODE == 1) ? csr_sa_wr_addr : tc_sa_wr_addr_sync_q),
        .sa_wr_spi                  ((ROLE_MODE == 1) ? csr_sa_wr_spi : tc_sa_wr_spi_sync_q),
        .sa_wr_seq_low              ((ROLE_MODE == 1) ? csr_sa_wr_seq_low : tc_sa_wr_seq_sync_q),
        .sa_rd_seq_out              (sdls_sa_rd_seq),
        .s_axis_rx_tvalid           ((ROLE_MODE == 1) ? egse_dl_sdls_in_tvalid : ul_sdls_fifo_tvalid),
        .s_axis_rx_tready           (sdls_rx_in_tready),
        .s_axis_rx_tdata            ((ROLE_MODE == 1) ? egse_dl_sdls_in_tdata : ul_sdls_fifo_tdata),
        .s_axis_rx_tlast            ((ROLE_MODE == 1) ? egse_dl_sdls_in_tlast : ul_sdls_fifo_tlast),
        .rx_frame_is_type_bc        ((ROLE_MODE == 1) ? 1'b0 : (parsed_tc_hdr.bypass_flag & parsed_tc_hdr.ctrl_cmd_flag)),
        .rx_abort_in                ((ROLE_MODE == 1) ? egse_dl_crc_err : (ul_frame_rollback_pulse | ul_burst_flush_tc)),
        .m_axis_rx_tvalid           (sdls_rx_tvalid),
        .m_axis_rx_tready           ((ROLE_MODE == 1) ? rx_reasm_tready : sdls_rx_tready),
        .m_axis_rx_tdata            (sdls_rx_tdata),
        .m_axis_rx_tlast            (sdls_rx_tlast),
        .sdls_auth_done_pulse       (sdls_auth_done_pulse),
        .sdls_auth_ok               (sdls_auth_ok),
        .rx_active_spi_out          (rx_active_spi_unused),
        .rx_state_dbg_out           (sdls_rx_state_dbg),
        .sa_secded_single_err_pulse (sa_secded_single_pulse),
        .sa_secded_double_err_pulse (sa_secded_double_pulse),
        .s_axis_tx_tvalid           ((ROLE_MODE == 1) ? egse_ul_sdls_in_tvalid : vc_tfdf_tvalid),
        .s_axis_tx_tready           (vc_tfdf_tready),
        .s_axis_tx_tdata            ((ROLE_MODE == 1) ? egse_ul_sdls_in_tdata : vc_tfdf_tdata),
        .s_axis_tx_tlast            ((ROLE_MODE == 1) ? egse_ul_sdls_in_tlast : vc_tfdf_tlast),
        .m_axis_tx_tvalid           (sdls_tx_tvalid),
        .m_axis_tx_tready           (sdls_tx_tready),
        .m_axis_tx_tdata            (sdls_tx_tdata),
        .m_axis_tx_tlast            (sdls_tx_tlast)
      );
    end else begin : g_no_sdls_engine
      assign sdls_rx_tvalid         = (ROLE_MODE == 1) ? egse_dl_sdls_in_tvalid : ul_deframed_tvalid;
      assign sdls_rx_in_tready      = (ROLE_MODE == 1) ? rx_reasm_tready : sdls_rx_tready;
      assign sdls_rx_tdata          = (ROLE_MODE == 1) ? egse_dl_sdls_in_tdata : ul_deframed_tdata;
      assign sdls_rx_tlast          = (ROLE_MODE == 1) ? egse_dl_sdls_in_tlast : ul_deframed_tlast;
      assign sdls_auth_done_pulse   = ul_frame_done_pulse;
      assign sdls_auth_ok           = 1'b1;
      assign rx_active_spi_unused   = 16'd0;
      assign sdls_rx_state_dbg      = 4'd0;
      assign sa_secded_single_pulse = 1'b0;
      assign sa_secded_double_pulse = 1'b0;
      assign sdls_tx_tvalid         = (ROLE_MODE == 1) ? egse_ul_sdls_in_tvalid : vc_tfdf_tvalid;
      assign vc_tfdf_tready         = sdls_tx_tready;
      assign sdls_tx_tdata          = (ROLE_MODE == 1) ? egse_ul_sdls_in_tdata : vc_tfdf_tdata;
      assign sdls_tx_tlast          = (ROLE_MODE == 1) ? egse_ul_sdls_in_tlast : vc_tfdf_tlast;
    end
  endgenerate

  logic farm_accept_pulse;
  logic farm_reject_pulse;

  // Synchronize ul_frame_done_pulse with sdls_auth_done_pulse when Uplink SDLS (e.g., 64-cycle AES-128-GCM GHASH)
  // is still computing the tag and holding the final plaintext byte after the 2-octet TC FECF CRC-16 completes


  assign ul_sdls_req_auth = (ROLE_MODE != 1) && sdls_en_tc_sync_q &&
                            !((parsed_tc_hdr.bypass_flag && parsed_tc_hdr.ctrl_cmd_flag) && !bc_req_tc_sync_q);

  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      ul_sdls_auth_seen_q    <= 1'b0;
      ul_frame_done_pend_q   <= 1'b0;
      ul_frame_crc_ok_pend_q <= 1'b0;
      ul_frame_done_synced   <= 1'b0;
      ul_frame_crc_ok_synced <= 1'b0;
    end else begin
      ul_frame_done_synced <= 1'b0;
      if (!ul_sdls_req_auth || ul_frame_rollback_pulse || ul_burst_flush_tc) begin
        ul_sdls_auth_seen_q    <= 1'b0;
        ul_frame_done_pend_q   <= 1'b0;
        ul_frame_done_synced   <= ul_frame_done_pulse;
        ul_frame_crc_ok_synced <= ul_frame_crc_ok;
      end else begin
        if (ul_frame_done_pulse && sdls_auth_done_pulse) begin
          ul_frame_done_synced   <= 1'b1;
          ul_frame_crc_ok_synced <= ul_frame_crc_ok;
          ul_sdls_auth_seen_q    <= 1'b0;
          ul_frame_done_pend_q   <= 1'b0;
        end else if (ul_frame_done_pulse) begin
          if (ul_sdls_auth_seen_q) begin
            ul_frame_done_synced   <= 1'b1;
            ul_frame_crc_ok_synced <= ul_frame_crc_ok;
            ul_sdls_auth_seen_q    <= 1'b0;
            ul_frame_done_pend_q   <= 1'b0;
          end else begin
            ul_frame_done_pend_q   <= 1'b1;
            ul_frame_crc_ok_pend_q <= ul_frame_crc_ok;
          end
        end else if (sdls_auth_done_pulse) begin
          if (ul_frame_done_pend_q) begin
            ul_frame_done_synced   <= 1'b1;
            ul_frame_crc_ok_synced <= ul_frame_crc_ok_pend_q;
            ul_frame_done_pend_q   <= 1'b0;
            ul_sdls_auth_seen_q    <= 1'b0;
          end else begin
            ul_sdls_auth_seen_q    <= 1'b1;
          end
        end else if (ul_deframed_tvalid && (cmd_len_q == 3'd0)) begin
          ul_sdls_auth_seen_q  <= 1'b0;
          ul_frame_done_pend_q <= 1'b0;
        end
      end
    end
  end

  // 2-FF ASYNC_REG synchronizer for clk_sys m_axis_rx_pkt_tready -> clk_tc_safe u_farm1
  (* ASYNC_REG = "TRUE" *) logic rx_pkt_tready_tc_meta_q, rx_pkt_tready_tc_sync_q;
  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      rx_pkt_tready_tc_meta_q <= 1'b1;
      rx_pkt_tready_tc_sync_q <= 1'b1;
    end else begin
      rx_pkt_tready_tc_meta_q <= m_axis_rx_pkt_tready;
      rx_pkt_tready_tc_sync_q <= rx_pkt_tready_tc_meta_q;
    end
  end

  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      cmd_loss_rec_tc_q <= 1'b0;
    end else begin
      cmd_loss_rec_tc_q <= farm_cmd_loss_rec_tc || hcpd_cmd_loss_rec_tc;
    end
  end
  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      cmd_loss_rec_sys_meta_q <= 1'b0;
      cmd_loss_rec_sys_sync_q <= 1'b0;
    end else begin
      cmd_loss_rec_sys_meta_q <= cmd_loss_rec_tc_q;
      cmd_loss_rec_sys_sync_q <= cmd_loss_rec_sys_meta_q;
    end
  end

  ccsds_farm1_tmr #(
    .CMD_LOSS_CYCLES (CMD_LOSS_CYCLES)
  ) u_farm1 (
    .clk                     (clk_tc_safe),
    .rst_n                   (rst_tc_n),
    .sdls_en                 (sdls_en_tc_sync_q),
    .bc_require_sdls         (bc_req_tc_sync_q),
    .window_half_w           (win_half_w_tc_sync_q),
    .no_rf_avail             (~carrier_lock_sync_q),
    .no_bit_lock             (~symbol_lock_sync_q),
    .rx_buffer_wait          (~rx_pkt_tready_tc_sync_q),
    .tmr_seu_inject_en       (1'b0),
    .tmr_seu_replica_sel     (2'd0),
    .tmr_seu_vc_sel          (3'd0),
    .tmr_seu_xor_mask        (8'd0),
    .tc_hdr_in               (parsed_tc_hdr),
    .bc_cmd_byte0            (cmd_byte0_q),
    .bc_cmd_byte1            (cmd_byte1_q),
    .bc_cmd_byte2            (cmd_byte2_q),
    .bc_cmd_len              (cmd_len_q),
    .frame_done_pulse        (ul_frame_done_synced && (detected_proto_mode != PROTO_PROX1)),
    .frame_crc_ok            (ul_frame_crc_ok_synced),
    .sdls_auth_ok            ((ROLE_MODE == 1) ? 1'b0 : sdls_auth_ok),
    .farm_accept_pulse       (farm_accept_pulse),
    .farm_reject_pulse       (farm_reject_pulse),
    .clcw_scheduled_out      (clcw_scheduled_tc),
    .clcw_valid_pulse        (clcw_valid_pulse_tc),
    .tmr_seu_corrected_pulse (farm_tmr_seu_pulse),
    .cmd_loss_recovery_out   (farm_cmd_loss_rec_tc)
  );

  // Closed-loop 4-phase toggle-handshake snapshot for SA sequence readback (CSR 0x68)
  // Prevents multi-bit tearing when clk_sys reads while clk_tc_safe increments sa_seq_ram.
  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      sa_rd_seq_ack_tc_meta_q <= 1'b0;
      sa_rd_seq_ack_tc_sync_q <= 1'b0;
      sa_rd_seq_hold_tc_q     <= 32'd0;
      sa_rd_seq_tog_tc_q      <= 1'b0;
    end else begin
      sa_rd_seq_ack_tc_meta_q <= sa_rd_seq_ack_sys_q;
      sa_rd_seq_ack_tc_sync_q <= sa_rd_seq_ack_tc_meta_q;
      if ((sa_rd_seq_tog_tc_q == sa_rd_seq_ack_tc_sync_q) &&
          ((ENABLE_SDLS ? sdls_sa_rd_seq : 32'd0) != sa_rd_seq_hold_tc_q)) begin
        sa_rd_seq_hold_tc_q <= ENABLE_SDLS ? sdls_sa_rd_seq : 32'd0;
        sa_rd_seq_tog_tc_q  <= ~sa_rd_seq_tog_tc_q;
      end
    end
  end

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      sa_rd_seq_tog_sys_meta_q <= 1'b0;
      sa_rd_seq_tog_sys_sync_q <= 1'b0;
      sa_rd_seq_ack_sys_q      <= 1'b0;
      sa_rd_seq_snap_sys_q     <= 32'd0;
    end else if (ROLE_MODE == 1) begin
      sa_rd_seq_tog_sys_meta_q <= 1'b0;
      sa_rd_seq_tog_sys_sync_q <= 1'b0;
      sa_rd_seq_ack_sys_q      <= 1'b0;
      sa_rd_seq_snap_sys_q     <= ENABLE_SDLS ? sdls_sa_rd_seq : 32'd0;
    end else begin
      sa_rd_seq_tog_sys_meta_q <= sa_rd_seq_tog_tc_q;
      sa_rd_seq_tog_sys_sync_q <= sa_rd_seq_tog_sys_meta_q;
      if (sa_rd_seq_tog_sys_sync_q != sa_rd_seq_ack_sys_q) begin
        sa_rd_seq_snap_sys_q <= sa_rd_seq_hold_tc_q;
        sa_rd_seq_ack_sys_q  <= sa_rd_seq_tog_sys_sync_q;
      end
    end
  end

  // Toggle CDC Synchronizer for CLCW & PLCW from clk_tc_safe into clk_sys
  ccsds_clcw_t clcw_hold_tc_q;
  logic        clcw_tog_tc_q;
  (* ASYNC_REG = "TRUE" *) logic clcw_tog_meta_q, clcw_tog_sync_q;
  logic        clcw_tog_prev_q;

  ccsds_plcw_t plcw_hold_tc_q;
  logic        plcw_tog_tc_q;
  (* ASYNC_REG = "TRUE" *) logic plcw_tog_meta_q, plcw_tog_sync_q;
  logic        plcw_tog_prev_q;
  logic        egse_rx_clcw_valid;
  ccsds_clcw_t egse_rx_clcw_word;

  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      clcw_hold_tc_q <= '0;
      clcw_tog_tc_q  <= 1'b0;
      plcw_hold_tc_q <= '0;
      plcw_tog_tc_q  <= 1'b0;
    end else begin
      if (clcw_valid_pulse_tc) begin
        if (((clcw_scheduled_tc.vcid == parsed_tc_hdr.vcid) || (clcw_hold_tc_q == '0)) &&
            (clcw_scheduled_tc != clcw_hold_tc_q)) begin
          clcw_hold_tc_q <= clcw_scheduled_tc;
          clcw_tog_tc_q  <= ~clcw_tog_tc_q;
        end
      end
      if (plcw_valid_pulse_tc && (plcw_scheduled_tc != plcw_hold_tc_q)) begin
        plcw_hold_tc_q <= plcw_scheduled_tc;
        plcw_tog_tc_q  <= ~plcw_tog_tc_q;
      end
    end
  end

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      clcw_tog_meta_q      <= 1'b0;
      clcw_tog_sync_q      <= 1'b0;
      clcw_tog_prev_q      <= 1'b0;
      clcw_scheduled_sys_q <= '0;
      plcw_tog_meta_q      <= 1'b0;
      plcw_tog_sync_q      <= 1'b0;
      plcw_tog_prev_q      <= 1'b0;
      plcw_scheduled_sys_q <= '0;
      flt_debug_meta_q     <= 32'd0;
      flt_debug_sync_q     <= 32'd0;
    end else begin
      clcw_tog_meta_q <= clcw_tog_tc_q;
      clcw_tog_sync_q <= clcw_tog_meta_q;
      clcw_tog_prev_q <= clcw_tog_sync_q;
      if ((ROLE_MODE == 1) && egse_rx_clcw_valid) begin
        clcw_scheduled_sys_q <= egse_rx_clcw_word;
      end else if (clcw_tog_sync_q ^ clcw_tog_prev_q) begin
        clcw_scheduled_sys_q <= clcw_hold_tc_q;
      end
      plcw_tog_meta_q <= plcw_tog_tc_q;
      plcw_tog_sync_q <= plcw_tog_meta_q;
      plcw_tog_prev_q <= plcw_tog_sync_q;
      if (plcw_tog_sync_q ^ plcw_tog_prev_q) begin
        plcw_scheduled_sys_q <= plcw_hold_tc_q;
      end
      flt_debug_meta_q <= flt_debug_word_tc_q;
      flt_debug_sync_q <= flt_debug_meta_q;
    end
  end

  assign flt_debug_word_tc  = {parsed_tc_hdr.frame_seq_num, parsed_tc_hdr.vcid,
                               ul_frame_done_pend_q, ul_sdls_auth_seen_q,
                               (ROLE_MODE == 1) ? 1'b0 : sdls_auth_ok, ul_sdls_req_auth,
                               (ROLE_MODE == 1) ? 4'd0 : sdls_rx_state_dbg, 2'd0, ul_sdls_cnt_q};
  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      flt_debug_word_tc_q <= 32'd0;
    end else begin
      flt_debug_word_tc_q <= flt_debug_word_tc;
    end
  end
  assign link_debug_mon_sys = (ROLE_MODE == 1) ? egse_debug_word_sys : flt_debug_sync_q;

  logic [7:0] hcpd_pulse_bus;
  logic       hcpd_fired_unused;
  logic       hcpd_rejected_unused;

  ccsds_hcpd_ctrl #(
    .CMD_LOSS_CYCLES (CMD_LOSS_CYCLES)
  ) u_hcpd (
    .clk                          (clk_tc_safe),
    .rst_n                        (rst_tc_n),
    .hcpd_en_cfg                  (1'b1),
    .hcpd_vcid_cfg                (EMERGENCY_VCID),
    .hcpd_magic_word_cfg          (MAGIC_OBC_HARD_RESET[63:32]),
    .sdls_en_cfg                  (sdls_en_tc_sync_q),
    .hcpd_seu_inject_en           (1'b0),
    .hcpd_seu_xor_mask            (8'd0),
    .tc_hdr_in                    (parsed_tc_hdr),
    .s_axis_tdata                 ((ROLE_MODE == 1) ? 8'd0 : sdls_rx_tdata),
    .s_axis_tvalid                ((ROLE_MODE == 1) ? 1'b0 : sdls_rx_tvalid),
    .frame_done_pulse             (ul_frame_done_synced),
    .frame_crc_ok                 (ul_frame_crc_ok_synced),
    .sdls_auth_ok                 ((ROLE_MODE == 1) ? 1'b0 : sdls_auth_ok),
    .hcpd_pulse_out               (hcpd_pulse_bus),
    .hcpd_fired_pulse             (hcpd_fired_unused),
    .hcpd_rejected_pulse          (hcpd_rejected_unused),
    .hcpd_tmr_seu_corrected_pulse (hcpd_tmr_seu_pulse),
    .cmd_loss_recovery_out        (hcpd_cmd_loss_rec_tc)
  );

  // Register TMR-voted HCPD pulse bus on clk_tc_safe before external/GPIO CDC (clears CDC-10)
  logic [3:0] hcpd_pulse_bus_q;
  always_ff @(posedge clk_tc_safe or negedge rst_tc_n) begin
    if (!rst_tc_n) begin
      hcpd_pulse_bus_q <= 4'd0;
    end else begin
      hcpd_pulse_bus_q <= hcpd_pulse_bus[3:0];
    end
  end

  assign hcpd_obc_reset_pulse = hcpd_pulse_bus_q[0];
  assign hcpd_safe_mode_force = hcpd_pulse_bus_q[1];
  assign hcpd_rf_chain_select = hcpd_pulse_bus_q[3:2];

  // Store-and-Forward Dual-Clock Commit/Rollback FIFO (RX7: clk_tc_safe -> clk_sys)
  logic [7:0]   rx_fifo_tdata;
  logic [0:0]   rx_fifo_tkeep_unused;
  logic         rx_fifo_tvalid;
  logic         rx_fifo_tready;
  logic         rx_fifo_tlast;
  ccsds_tuser_t rx_fifo_tuser_unused;
  logic [9:0]   rx_fifo_comm_cnt_unused;
  logic [9:0]   rx_fifo_spec_cnt_unused;
  logic         rx_fifo_ovf_unused;

  ccsds_cdc_fifo_ecc #(
    .DATA_WIDTH    (8),
    .DEPTH_WORDS   (512),
    .ROLLBACK_MODE (1'b1),
    .WATERMARK_MODE(1'b0)
  ) u_rx_commit_cdc_fifo (
    .clk_wr                   (clk_tc_safe),
    .rst_wr_n                 (rst_tc_n),
    .clk_rd                   (clk_sys),
    .rst_rd_n                 (rst_sys_n),
    .cut_through_en           (1'b0),
    .watermark_words          (10'd0),
    .frame_commit_pulse       (farm_accept_pulse | copp_accept_pulse),
    .frame_rollback_pulse     (farm_reject_pulse | copp_reject_pulse | ul_frame_rollback_pulse | ul_burst_flush_tc),
    .seu_inject_en            (1'b0),
    .seu_inject_addr          (9'd0),
    .seu_inject_bit           (6'd0),
    .s_axis_tdata             (sdls_rx_tdata),
    .s_axis_tkeep             (1'b1),
    .s_axis_tvalid            ((ROLE_MODE == 1) ? 1'b0 : sdls_rx_tvalid),
    .s_axis_tready            (sdls_rx_tready),
    .s_axis_tlast             (sdls_rx_tlast),
    .s_axis_tuser             ('0),
    .m_axis_tdata             (rx_fifo_tdata),
    .m_axis_tkeep             (rx_fifo_tkeep_unused),
    .m_axis_tvalid            (rx_fifo_tvalid),
    .m_axis_tready            (rx_fifo_tready),
    .m_axis_tlast             (rx_fifo_tlast),
    .m_axis_tuser             (rx_fifo_tuser_unused),
    .committed_count          (rx_fifo_comm_cnt_unused),
    .speculative_count        (rx_fifo_spec_cnt_unused),
    .ecc_single_err_corrected (rx_fifo_secded_single),
    .ecc_double_err_uncorr    (rx_fifo_secded_double),
    .rollback_overflow_err    (rx_fifo_ovf_unused)
  );

  // 2-FF ASYNC_REG Synchronizer for ul_frame_crc_ok (clk_tc -> clk_sys)
  (* ASYNC_REG = "TRUE" *) logic ul_frame_crc_ok_sys_meta_q, ul_frame_crc_ok_sys_sync_q;

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      ul_frame_crc_ok_sys_meta_q <= 1'b0;
      ul_frame_crc_ok_sys_sync_q <= 1'b0;
    end else begin
      ul_frame_crc_ok_sys_meta_q <= ul_frame_crc_ok;
      ul_frame_crc_ok_sys_sync_q <= ul_frame_crc_ok_sys_meta_q;
    end
  end

  // 1-Stage AXI4-Stream Pipeline Slice between u_rx_commit_cdc_fifo SECDED and u_reassembler
  logic [7:0]           rx_pipe_tdata_q;
  logic                 rx_pipe_tvalid_q;
  logic                 rx_pipe_tlast_q;

  assign rx_fifo_tready = !rx_pipe_tvalid_q || rx_reasm_tready;

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      rx_pipe_tvalid_q <= 1'b0;
      rx_pipe_tdata_q  <= 8'h00;
      rx_pipe_tlast_q  <= 1'b0;
    end else if (rx_fifo_tready) begin
      rx_pipe_tvalid_q <= rx_fifo_tvalid;
      rx_pipe_tdata_q  <= rx_fifo_tdata;
      rx_pipe_tlast_q  <= rx_fifo_tlast;
    end
  end

  ccsds_space_pkt_hdr_t parsed_pkt_hdr_unused;
  logic                 pkt_completed_unused;
  logic                 idle_pkt_stripped_unused;
  logic [7:0]           egse_dl_tfdf_tdata;
  logic                 egse_dl_tfdf_tvalid;
  logic                 egse_dl_tfdf_tlast;
  logic                 egse_ul_tx_tvalid;
  logic                 egse_ul_tx_tready;
  logic [7:0]           egse_ul_tx_tdata;
  logic                 egse_ul_tx_tlast;
  logic                 egse_pkt_in_tready;
  logic                 vc_arb_pkt_tready;
  logic                 tx_hwm_in_tready;

  ccsds_pkt_reassembler u_reassembler (
    .clk                     (clk_sys),
    .rst_n                   (rst_sys_n),
    .fhp_resync_en           (1'b0),
    .frame_fhp_in            (11'd0),
    .frame_start_pulse       (1'b0),
    .s_axis_tdata            (((ROLE_MODE == 1) && egse_dl_tfdf_tvalid) ? egse_dl_tfdf_tdata  : rx_pipe_tdata_q),
    .s_axis_tvalid           (((ROLE_MODE == 1) && egse_dl_tfdf_tvalid) ? egse_dl_tfdf_tvalid : rx_pipe_tvalid_q),
    .s_axis_tready           (rx_reasm_tready),
    .s_axis_tlast            (((ROLE_MODE == 1) && egse_dl_tfdf_tvalid) ? egse_dl_tfdf_tlast  : rx_pipe_tlast_q),
    .m_axis_pkt_tdata        (m_axis_rx_pkt_tdata),
    .m_axis_pkt_tvalid       (m_axis_rx_pkt_tvalid),
    .m_axis_pkt_tready       (m_axis_rx_pkt_tready),
    .m_axis_pkt_tlast        (m_axis_rx_pkt_tlast),
    .parsed_pkt_hdr          (parsed_pkt_hdr_unused),
    .pkt_completed_pulse     (pkt_completed_unused),
    .idle_pkt_stripped_pulse (idle_pkt_stripped_unused),
    .pkt_len_err_pulse       (reasm_pkt_len_err)
  );

  always_comb begin
    m_axis_rx_pkt_tuser              = '0;
    m_axis_rx_pkt_tuser.vcid         = parsed_tc_hdr.vcid;
    m_axis_rx_pkt_tuser.map_id       = parsed_tc_seg_hdr.map_id;
    m_axis_rx_pkt_tuser.crc_err      = ~ul_frame_crc_ok_sys_sync_q;
    m_axis_rx_pkt_tuser.sdls_mac_err = ~sdls_auth_ok;
  end

  //---------------------------------------------------------------------------
  // 5. Downlink VC Arbiter, Framer, Outer FEC, Scrambler & High-Watermark FIFO
  //---------------------------------------------------------------------------
  // Flight-grade pending-frame queue for back-to-back OBC Space Packet bursts:
  // u_vc_arb buffers up to 2048B in pkt_buf; track committed valid packets
  // (after u_vc_arb's 1-cycle length validator) and assert request_next_frame
  // strictly when u_vc_arb is idle and ready to launch the next TFDF frame.
  logic       tx_pkt_tlast_d1_q;
  logic [9:0] tx_pending_frames_q;
  logic       vc_frame_active_q;
  logic       tx_pkt_commit_ok;
  logic       tx_req_next_frame;
  logic       vc_frame_done_hs;

  assign tx_pkt_commit_ok  = tx_pkt_tlast_d1_q && !vc_pkt_len_err;
  assign vc_frame_done_hs  = vc_tfdf_tvalid && vc_tfdf_tready && vc_tfdf_tlast;
  assign tx_req_next_frame = (!vc_frame_active_q) && (tx_pending_frames_q != 10'd0) &&
                             (!vc_tfdf_tvalid || vc_tfdf_tready);

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      tx_pkt_tlast_d1_q   <= 1'b0;
      tx_pending_frames_q <= 10'd0;
      vc_frame_active_q   <= 1'b0;
    end else begin
      tx_pkt_tlast_d1_q <= (ROLE_MODE != 1) && s_axis_tx_pkt_tvalid &&
                           s_axis_tx_pkt_tready && s_axis_tx_pkt_tlast;

      if (tx_pkt_commit_ok && !tx_req_next_frame) begin
        if (tx_pending_frames_q != 10'h3FF) begin
          tx_pending_frames_q <= tx_pending_frames_q + 10'd1;
        end
      end else if (!tx_pkt_commit_ok && tx_req_next_frame) begin
        tx_pending_frames_q <= tx_pending_frames_q - 10'd1;
      end

      if (tx_req_next_frame) begin
        vc_frame_active_q <= 1'b1;
      end else if (vc_frame_done_hs) begin
        vc_frame_active_q <= 1'b0;
      end
    end
  end

  assign s_axis_tx_pkt_tready = (ROLE_MODE == 1) ? egse_pkt_in_tready : vc_arb_pkt_tready;

  ccsds_vc_arbiter_mux u_vc_arb (
    .clk                 (clk_sys),
    .rst_n               (rst_sys_n),
    .tfdf_byte_len_cfg   (csr_tfdf_len),
    .request_next_frame  (tx_req_next_frame),
    .s_axis_pkt_tdata    (s_axis_tx_pkt_tdata),
    .s_axis_pkt_vcid     (s_axis_tx_pkt_tuser.vcid[2:0]),
    .s_axis_pkt_tvalid   ((ROLE_MODE == 1) ? 1'b0 : s_axis_tx_pkt_tvalid),
    .s_axis_pkt_tready   (vc_arb_pkt_tready),
    .s_axis_pkt_tlast    (s_axis_tx_pkt_tlast),
    .m_axis_tfdf_tdata   (vc_tfdf_tdata),
    .m_axis_tfdf_tvalid  (vc_tfdf_tvalid),
    .m_axis_tfdf_tready  (vc_tfdf_tready),
    .m_axis_tfdf_tlast   (vc_tfdf_tlast),
    .m_axis_tfdf_vcid    (vc_tfdf_vcid),
    .m_axis_tfdf_fhp     (vc_tfdf_fhp),
    .m_axis_tfdf_is_oid  (vc_tfdf_is_oid),
    .irq_obc_pkt_len_err (vc_pkt_len_err)
  );

  logic [7:0] dl_frame_tdata;
  logic       dl_frame_tvalid;
  logic       dl_frame_tready;
  logic       dl_frame_tlast;

  ccsds_tm_aos_uslp_framer u_dl_framer (
    .clk                   (clk_sys),
    .rst_n                 (rst_sys_n),
    .spacecraft_id_cfg     (csr_scid_10b),
    .ocf_en_cfg            (csr_ocf_en),
    .fecf_en_cfg           (csr_fecf_en),
    .clcw_mbox_in          ((active_proto_mode == PROTO_PROX1) ? ccsds_clcw_t'(plcw_scheduled_sys_q) : clcw_scheduled_sys_q),
    .proto_mode_cfg        (active_proto_mode),
    .aos_fhec_en_cfg       (csr_aos_fhec_en),
    .uslp_scid_cfg         (csr_scid_16b),
    .uslp_trunc_mode_cfg   (1'b0),
    .uslp_vcf_cnt_len_cfg  (3'd1),
    .uslp_upid_cfg         (5'd1),
    .fecf_crc32_cfg        (csr_fecf_crc32),
    .tfdf_byte_len_cfg     (csr_tfdf_len + (active_sdls_en ? (csr_sdls_gcm_mode ? 11'd22 : 11'd7) : 11'd0)),
    .obt_sec_hdr_en_cfg    (csr_obt_sec_hdr_en),
    .obt_cuc_timestamp_48b (csr_obt_cuc_ts),
    .s_axis_tfdf_tdata     (sdls_tx_tdata),
    .s_axis_tfdf_tvalid    ((ROLE_MODE == 1) ? 1'b0 : sdls_tx_tvalid),
    .s_axis_tfdf_tready    (dl_framer_tfdf_tready),
    .s_axis_tfdf_tlast     (sdls_tx_tlast),
    .s_axis_tfdf_vcid      (vc_tfdf_vcid),
    .s_axis_tfdf_fhp       (vc_tfdf_fhp),
    .m_axis_frame_tdata    (dl_frame_tdata),
    .m_axis_frame_tvalid   (dl_frame_tvalid),
    .m_axis_frame_tready   (dl_frame_tready),
    .m_axis_frame_tlast    (dl_frame_tlast)
  );

  // Phase 8 CCSDS 211.0-B-6 Proximity-1 Session Establishment, Hailing & COP-P Engine
  // Active when active_proto_mode == PROTO_PROX1 && csr_prox1_session_en == 1'b1
  logic        prox1_user_tx_tready_u;
  logic [7:0]  prox1_user_rx_tdata_u;
  logic        prox1_user_rx_tvalid_u;
  logic        prox1_user_rx_tlast_u;
  logic        prox1_user_rx_qos_u;
  logic [7:0]  prox1_user_rx_seq_u;
  logic [7:0]  prox1_link_tx_tdata_u;
  logic        prox1_link_tx_tvalid_u;
  logic        prox1_link_tx_tlast_u;
  logic        prox1_link_rx_tready_u;
  logic        prox1_sess_closed_u;
  logic [2:0]  prox1_neg_duplex_u;
  logic [12:0] prox1_neg_tx_p_u, prox1_neg_rx_p_u, prox1_neg_ext_p_u;
  logic [15:0] prox1_retx_cnt_u;

  ccsds_prox1_session_copp #(
    .Q_DEPTH_LOG2  (3),
    .MAX_PAYLOAD_B (256)
  ) u_prox1_session (
    .clk                  (clk_sys),
    .rst_n                (rst_sys_n),
    .cfg_is_caller        (csr_prox1_is_caller),
    .cfg_local_scid       (csr_scid_10b),
    .cfg_remote_scid      (csr_scid_10b),
    .cfg_pcid             (1'b0),
    .cfg_port_id          (csr_prox1_port_id),
    .cfg_duplex_mode      (csr_prox1_duplex_mode),
    .cfg_tx_param_bits    (13'h0A55),
    .cfg_rx_param_bits    (13'h0C33),
    .cfg_pl_ext_bits      (13'h0000),
    .cfg_send_pl_ext      (1'b0),
    .cfg_window_half_w    (csr_win_half_w),
    .cfg_t_hail_cycles    (16'd4096),
    .cfg_hail_retry_max   (4'd3),
    .cfg_t_retrans_cycles (16'd2048),
    .cfg_retrans_limit    (4'd4),
    .phy_no_rf_avail      (~phy_car_lock_sys_sync_q),
    .phy_no_bit_lock      (~phy_sym_lock_sys_sync_q),
    .rx_wait_flag_in      (1'b0),
    .start_session_pulse  (csr_prox1_session_en && csr_prox1_start_pulse),
    .pass_token_pulse     (csr_prox1_session_en && csr_prox1_pass_tok_pulse),
    .local_nmd_pulse      (csr_prox1_session_en && csr_prox1_local_nmd_pulse),
    .req_plcw_pulse       (csr_prox1_session_en && csr_prox1_req_plcw_pulse),
    .force_reset_pulse    ((!csr_prox1_session_en) || csr_prox1_force_rst_pulse),
    .s_user_tx_tdata      (s_axis_tx_pkt_tdata),
    .s_user_tx_tvalid     (csr_prox1_session_en && (active_proto_mode == PROTO_PROX1) && s_axis_tx_pkt_tvalid),
    .s_user_tx_tready     (prox1_user_tx_tready_u),
    .s_user_tx_tlast      (s_axis_tx_pkt_tlast),
    .s_user_tx_qos_exp    (1'b0),
    .m_user_rx_tdata      (prox1_user_rx_tdata_u),
    .m_user_rx_tvalid     (prox1_user_rx_tvalid_u),
    .m_user_rx_tlast      (prox1_user_rx_tlast_u),
    .m_user_rx_qos_exp    (prox1_user_rx_qos_u),
    .m_user_rx_seq_num    (prox1_user_rx_seq_u),
    .m_link_tx_tdata      (prox1_link_tx_tdata_u),
    .m_link_tx_tvalid     (prox1_link_tx_tvalid_u),
    .m_link_tx_tready     (1'b1),
    .m_link_tx_tlast      (prox1_link_tx_tlast_u),
    .s_link_rx_tdata      (rx_pipe_tdata_q),
    .s_link_rx_tvalid     (csr_prox1_session_en && (active_proto_mode == PROTO_PROX1) && rx_pipe_tvalid_q),
    .s_link_rx_tready     (prox1_link_rx_tready_u),
    .s_link_rx_tlast      (rx_pipe_tlast_q),
    .s_link_rx_crc_ok     (ul_frame_crc_ok_sys_sync_q),
    .session_state        (prox1_sess_state_sys),
    .session_active       (prox1_sess_active_sys),
    .tx_token_held        (prox1_tx_tok_held_sys),
    .session_closed_pulse (prox1_sess_closed_u),
    .session_fault        (prox1_sess_fault_sys),
    .neg_duplex_mode      (prox1_neg_duplex_u),
    .neg_tx_param_bits    (prox1_neg_tx_p_u),
    .neg_rx_param_bits    (prox1_neg_rx_p_u),
    .neg_pl_ext_bits      (prox1_neg_ext_p_u),
    .tx_vs_out            (prox1_tx_vs_sys),
    .tx_nnr_out           (prox1_tx_nnr_sys),
    .rx_vr_out            (prox1_rx_vr_sys),
    .rx_exp_cnt_out       (prox1_rx_exp_cnt_sys),
    .rx_lockout_out       (prox1_rx_lockout_sys),
    .sent_q_count_out     (prox1_sent_q_cnt_sys),
    .retrans_count_out    (prox1_retx_cnt_u),
    .last_rx_plcw_out     (prox1_last_rx_plcw_sys),
    .last_rx_plcw_valid   (prox1_last_rx_plcw_val_sys)
  );

  logic        dl_is_rs_mode;
  logic        dl_conv_en;
  assign dl_is_rs_mode = (csr_fec_mode == 4'd0) || (csr_fec_mode == FEC_DL_CONCAT_RS_CV);
  assign dl_conv_en    = (csr_fec_mode == FEC_DL_CONCAT_RS_CV);

  logic [7:0]  rs_enc_tdata;
  logic        rs_enc_tvalid;
  logic        rs_enc_tready;
  logic        rs_enc_tlast;
  logic        tm_scram_in_ready;
  logic [15:0] rs_conv_sym_unused;
  logic        rs_conv_valid_unused;

  ccsds_dl_rs255_223_enc u_rs_enc (
    .clk                (clk_sys),
    .rst_n              (rst_sys_n),
    .interleave_depth_i (csr_rs_interleave),
    .tm_rand_en         (csr_tm_rand_en),
    .conv_enc_en        (1'b0),
    .s_axis_tdata       (dl_frame_tdata),
    .s_axis_tvalid      (dl_is_rs_mode ? dl_frame_tvalid : 1'b0),
    .s_axis_tready      (rs_enc_tready),
    .s_axis_tlast       (dl_frame_tlast),
    .m_axis_cadu_tdata  (rs_enc_tdata),
    .m_axis_cadu_tvalid (rs_enc_tvalid),
    .m_axis_cadu_tready (tm_scram_in_ready),
    .m_axis_cadu_tlast  (rs_enc_tlast),
    .conv_symbols_out   (rs_conv_sym_unused),
    .conv_symbols_valid (rs_conv_valid_unused)
  );

  logic [7:0] turbo_enc_tdata;
  logic       turbo_enc_tvalid;
  logic       turbo_enc_tready;
  logic       turbo_enc_tlast;

  ccsds_dl_turbo_ldpc_enc u_turbo_ldpc_enc (
    .clk           (clk_sys),
    .rst_n         (rst_sys_n),
    .fec_mode_cfg  (csr_fec_mode),
    .s_axis_tdata  (dl_frame_tdata),
    .s_axis_tvalid ((!dl_is_rs_mode) ? dl_frame_tvalid : 1'b0),
    .s_axis_tready (turbo_enc_tready),
    .s_axis_tlast  (dl_frame_tlast),
    .m_axis_tdata  (turbo_enc_tdata),
    .m_axis_tvalid (turbo_enc_tvalid),
    .m_axis_tready (tm_scram_in_ready),
    .m_axis_tlast  (turbo_enc_tlast)
  );

  assign dl_frame_tready = dl_is_rs_mode ? rs_enc_tready : turbo_enc_tready;

  logic [7:0]   tm_scram_tdata;
  logic [0:0]   tm_scram_tkeep_unused;
  logic         tm_scram_tvalid;
  logic         tm_scram_tready;
  logic         tm_scram_tlast;
  ccsds_tuser_t tm_scram_tuser_unused;

  ccsds_lfsr_scrambler #(
    .DATA_WIDTH(8)
  ) u_tm_scram (
    .clk              (clk_sys),
    .rst_n            (rst_sys_n),
    .bypass_en        (dl_is_rs_mode ? 1'b1 : ~csr_tm_rand_en),
    .mode_tc_not_tm   (1'b0),
    .lfsr_reseed_sync (1'b0),
    .s_axis_tdata     (dl_is_rs_mode ? rs_enc_tdata  : turbo_enc_tdata),
    .s_axis_tkeep     (1'b1),
    .s_axis_tvalid    (dl_is_rs_mode ? rs_enc_tvalid : turbo_enc_tvalid),
    .s_axis_tready    (tm_scram_in_ready),
    .s_axis_tlast     (dl_is_rs_mode ? rs_enc_tlast  : turbo_enc_tlast),
    .s_axis_tuser     ('0),
    .m_axis_tdata     (tm_scram_tdata),
    .m_axis_tkeep     (tm_scram_tkeep_unused),
    .m_axis_tvalid    (tm_scram_tvalid),
    .m_axis_tready    (tm_scram_tready),
    .m_axis_tlast     (tm_scram_tlast),
    .m_axis_tuser     (tm_scram_tuser_unused)
  );

  // Live CCSDS 131.0-B-5 Rate-1/2 K=7 Convolutional Encoder (active when csr_fec_mode == FEC_DL_CONCAT_RS_CV)
  // Encodes full CADU (ASM + TM-randomized RS codeword) + 6 zero-input flush bytes (48 zeros > 35-bit Viterbi traceback)
  typedef enum logic [2:0] {
    DL_CONV_IDLE     = 3'd0,
    DL_CONV_EMIT_HI  = 3'd1,
    DL_CONV_EMIT_LO  = 3'd2,
    DL_CONV_FLUSH_HI = 3'd3,
    DL_CONV_FLUSH_LO = 3'd4
  } dl_conv_state_e;

  dl_conv_state_e dl_conv_st_q;
  logic [5:0]     dl_conv_sr_q;
  logic [7:0]     dl_conv_hi_q;
  logic [7:0]     dl_conv_lo_q;
  logic           dl_conv_last_q;
  logic [2:0]     dl_conv_flush_rem_q;
  logic           dl_conv_c2_inv;
  logic           dl_pre_src_tvalid;
  logic [7:0]     dl_pre_src_tdata;
  logic           dl_pre_src_tlast;
  logic           dl_tx_pre_in_ready;
  logic           dl_conv_in_ready;

  assign dl_conv_c2_inv = (active_proto_mode != PROTO_PROX1);

  function automatic logic [21:0] conv_encode_byte_k7(
    input logic [7:0] b_in,
    input logic [5:0] sr_in,
    input logic       inv_c2
  );
    logic [5:0]  sr;
    logic [15:0] sym16;
    logic [6:0]  w;
    logic        c1, c2;
    begin
      sr    = sr_in;
      sym16 = 16'd0;
      for (int i = 7; i >= 0; i--) begin
        w  = {b_in[i], sr};
        c1 = ^(w & POLY_CONV_G1);
        c2 = inv_c2 ? (~(^(w & POLY_CONV_G2))) : (^(w & POLY_CONV_G2));
        sym16[2*i + 1] = c1;
        sym16[2*i]     = c2;
        sr = {b_in[i], sr[5:1]};
      end
      return {sr, sym16};
    end
  endfunction

  always_comb begin
    if (!dl_conv_en) begin
      dl_pre_src_tvalid = tm_scram_tvalid;
      dl_pre_src_tdata  = tm_scram_tdata;
      dl_pre_src_tlast  = tm_scram_tlast;
      dl_conv_in_ready  = dl_tx_pre_in_ready;
    end else begin
      dl_conv_in_ready = (dl_conv_st_q == DL_CONV_IDLE);
      unique case (dl_conv_st_q)
        DL_CONV_EMIT_HI, DL_CONV_FLUSH_HI: begin
          dl_pre_src_tvalid = 1'b1;
          dl_pre_src_tdata  = dl_conv_hi_q;
          dl_pre_src_tlast  = 1'b0;
        end
        DL_CONV_EMIT_LO: begin
          dl_pre_src_tvalid = 1'b1;
          dl_pre_src_tdata  = dl_conv_lo_q;
          dl_pre_src_tlast  = 1'b0;
        end
        DL_CONV_FLUSH_LO: begin
          dl_pre_src_tvalid = 1'b1;
          dl_pre_src_tdata  = dl_conv_lo_q;
          dl_pre_src_tlast  = (dl_conv_flush_rem_q == 3'd1);
        end
        default: begin
          dl_pre_src_tvalid = 1'b0;
          dl_pre_src_tdata  = 8'd0;
          dl_pre_src_tlast  = 1'b0;
        end
      endcase
    end
  end

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      dl_conv_st_q        <= DL_CONV_IDLE;
      dl_conv_sr_q        <= 6'd0;
      dl_conv_hi_q        <= 8'd0;
      dl_conv_lo_q        <= 8'd0;
      dl_conv_last_q      <= 1'b0;
      dl_conv_flush_rem_q <= 3'd0;
    end else if (!dl_conv_en || (ROLE_MODE == 1)) begin
      dl_conv_st_q        <= DL_CONV_IDLE;
      dl_conv_sr_q        <= 6'd0;
      dl_conv_last_q      <= 1'b0;
      dl_conv_flush_rem_q <= 3'd0;
    end else begin
      unique case (dl_conv_st_q)
        DL_CONV_IDLE: begin
          if (tm_scram_tvalid) begin
            logic [21:0] enc_res;
            enc_res        = conv_encode_byte_k7(tm_scram_tdata, dl_conv_sr_q, dl_conv_c2_inv);
            dl_conv_sr_q   <= enc_res[21:16];
            dl_conv_hi_q   <= enc_res[15:8];
            dl_conv_lo_q   <= enc_res[7:0];
            dl_conv_last_q <= tm_scram_tlast;
            dl_conv_st_q   <= DL_CONV_EMIT_HI;
          end
        end
        DL_CONV_EMIT_HI: begin
          if (dl_tx_pre_in_ready) dl_conv_st_q <= DL_CONV_EMIT_LO;
        end
        DL_CONV_EMIT_LO: begin
          if (dl_tx_pre_in_ready) begin
            if (dl_conv_last_q) begin
              logic [21:0] enc_fl;
              enc_fl              = conv_encode_byte_k7(8'h00, dl_conv_sr_q, dl_conv_c2_inv);
              dl_conv_sr_q        <= enc_fl[21:16];
              dl_conv_hi_q        <= enc_fl[15:8];
              dl_conv_lo_q        <= enc_fl[7:0];
              dl_conv_flush_rem_q <= 3'd6;
              dl_conv_st_q        <= DL_CONV_FLUSH_HI;
            end else begin
              dl_conv_st_q <= DL_CONV_IDLE;
            end
          end
        end
        DL_CONV_FLUSH_HI: begin
          if (dl_tx_pre_in_ready) dl_conv_st_q <= DL_CONV_FLUSH_LO;
        end
        DL_CONV_FLUSH_LO: begin
          if (dl_tx_pre_in_ready) begin
            if (dl_conv_flush_rem_q <= 3'd1) begin
              dl_conv_sr_q        <= 6'd0;
              dl_conv_flush_rem_q <= 3'd0;
              dl_conv_st_q        <= DL_CONV_IDLE;
            end else begin
              logic [21:0] enc_fl;
              enc_fl              = conv_encode_byte_k7(8'h00, dl_conv_sr_q, dl_conv_c2_inv);
              dl_conv_sr_q        <= enc_fl[21:16];
              dl_conv_hi_q        <= enc_fl[15:8];
              dl_conv_lo_q        <= enc_fl[7:0];
              dl_conv_flush_rem_q <= dl_conv_flush_rem_q - 3'd1;
              dl_conv_st_q        <= DL_CONV_FLUSH_HI;
            end
          end
        end
        default: dl_conv_st_q <= DL_CONV_IDLE;
      endcase
    end
  end

  // Configurable Downlink RF Acquisition Preamble & 4-Octet 0x55 Postamble Inserter
  logic       dl_pre_active_q;
  logic       dl_post_active_q;
  logic [7:0] dl_pre_cnt_q;
  logic       dl_tx_pre_tvalid;
  logic [7:0] dl_tx_pre_tdata;
  logic       dl_tx_pre_tlast;

  always_comb begin
    if (csr_dl_preamble_octets == 8'd0) begin
      dl_tx_pre_tvalid   = dl_pre_src_tvalid;
      dl_tx_pre_tdata    = dl_pre_src_tdata;
      dl_tx_pre_tlast    = dl_pre_src_tlast;
      dl_tx_pre_in_ready = tx_hwm_in_tready;
    end else if (dl_post_active_q) begin
      dl_tx_pre_tvalid   = 1'b1;
      dl_tx_pre_tdata    = 8'h55;
      dl_tx_pre_tlast    = (dl_pre_cnt_q == 8'd3);
      dl_tx_pre_in_ready = 1'b0;
    end else if (dl_pre_active_q) begin
      dl_tx_pre_tvalid   = 1'b1;
      dl_tx_pre_tdata    = 8'h55;
      dl_tx_pre_tlast    = 1'b0;
      dl_tx_pre_in_ready = 1'b0;
    end else if (dl_pre_src_tvalid && (dl_pre_cnt_q == 8'd0)) begin
      dl_tx_pre_tvalid   = 1'b1;
      dl_tx_pre_tdata    = 8'h55;
      dl_tx_pre_tlast    = 1'b0;
      dl_tx_pre_in_ready = 1'b0;
    end else begin
      dl_tx_pre_tvalid   = dl_pre_src_tvalid;
      dl_tx_pre_tdata    = dl_pre_src_tdata;
      dl_tx_pre_tlast    = 1'b0;
      dl_tx_pre_in_ready = tx_hwm_in_tready;
    end
  end

  always_ff @(posedge clk_sys or negedge rst_sys_n) begin
    if (!rst_sys_n) begin
      dl_pre_active_q  <= 1'b0;
      dl_post_active_q <= 1'b0;
      dl_pre_cnt_q     <= 8'd0;
    end else if (ROLE_MODE != 1) begin
      if (csr_dl_preamble_octets == 8'd0) begin
        dl_pre_active_q  <= 1'b0;
        dl_post_active_q <= 1'b0;
        dl_pre_cnt_q     <= 8'd0;
      end else if (dl_post_active_q) begin
        if (tx_hwm_in_tready) begin
          if (dl_pre_cnt_q == 8'd3) begin
            dl_post_active_q <= 1'b0;
            dl_pre_cnt_q     <= 8'd0;
          end else begin
            dl_pre_cnt_q <= dl_pre_cnt_q + 8'd1;
          end
        end
      end else if (!dl_pre_active_q) begin
        if (dl_pre_src_tvalid && (dl_pre_cnt_q == 8'd0) && tx_hwm_in_tready) begin
          if (csr_dl_preamble_octets == 8'd1) begin
            dl_pre_cnt_q <= 8'd1;
          end else begin
            dl_pre_active_q <= 1'b1;
            dl_pre_cnt_q    <= 8'd1;
          end
        end else if (dl_pre_src_tvalid && tx_hwm_in_tready && dl_pre_src_tlast) begin
          dl_post_active_q <= 1'b1;
          dl_pre_cnt_q     <= 8'd0;
        end
      end else if (tx_hwm_in_tready) begin
        if ((dl_pre_cnt_q + 8'd1) >= csr_dl_preamble_octets) begin
          dl_pre_active_q <= 1'b0;
          dl_pre_cnt_q    <= csr_dl_preamble_octets;
        end else begin
          dl_pre_cnt_q <= dl_pre_cnt_q + 8'd1;
        end
      end
    end
  end

  // Downlink High-Watermark Dual-Clock FIFO (TX9: clk_sys -> clk_tx_sym)
  logic [0:0]   tx_hwm_tkeep_unused;
  ccsds_tuser_t tx_hwm_tuser_unused;
  logic [9:0]   tx_hwm_comm_cnt_unused;
  logic [9:0]   tx_hwm_spec_cnt_unused;
  logic         tx_hwm_ovf_unused;
  logic         tx_hwm_cad_tvalid;
  logic         tx_phy_fifo_wr_ready;
  logic         tx_hwm_rd_ready;

  // External parallel CADU monitor tap (unconditionally reflects CADU byte availability in clk_tx_sym;
  // internal RF path u_tx_hwm_cdc_fifo -> u_tx_phy_cdc_fifo is decoupled so tying m_axis_dl_cad_tready=0 cannot stall RF TX)
  assign m_axis_dl_cad_tvalid = tx_hwm_cad_tvalid;
  assign tx_hwm_rd_ready      = tx_phy_fifo_wr_ready && (m_axis_dl_cad_tready || 1'b1);

  ccsds_cdc_fifo_ecc #(
    .DATA_WIDTH    (8),
    .DEPTH_WORDS   (512),
    .ROLLBACK_MODE (1'b0),
    .WATERMARK_MODE(1'b1)
  ) u_tx_hwm_cdc_fifo (
    .clk_wr                   (clk_sys),
    .rst_wr_n                 (rst_sys_n),
    .clk_rd                   (clk_tx_sym),
    .rst_rd_n                 (rst_tx_n),
    .cut_through_en           (1'b1),
    .watermark_words          (10'd4),
    .frame_commit_pulse       (1'b0),
    .frame_rollback_pulse     (1'b0),
    .seu_inject_en            (1'b0),
    .seu_inject_addr          (9'd0),
    .seu_inject_bit           (6'd0),
    .s_axis_tdata             ((ROLE_MODE == 1) ? egse_ul_tx_tdata  : dl_tx_pre_tdata),
    .s_axis_tkeep             (1'b1),
    .s_axis_tvalid            ((ROLE_MODE == 1) ? egse_ul_tx_tvalid : dl_tx_pre_tvalid),
    .s_axis_tready            (tx_hwm_in_tready),
    .s_axis_tlast             ((ROLE_MODE == 1) ? egse_ul_tx_tlast  : dl_tx_pre_tlast),
    .s_axis_tuser             ('0),
    .m_axis_tdata             (m_axis_dl_cad_tdata),
    .m_axis_tkeep             (tx_hwm_tkeep_unused),
    .m_axis_tvalid            (tx_hwm_cad_tvalid),
    .m_axis_tready            (tx_hwm_rd_ready),
    .m_axis_tlast             (m_axis_dl_cad_tlast),
    .m_axis_tuser             (tx_hwm_tuser_unused),
    .committed_count          (tx_hwm_comm_cnt_unused),
    .speculative_count        (tx_hwm_spec_cnt_unused),
    .ecc_single_err_corrected (tx_fifo_secded_single),
    .ecc_double_err_uncorr    (tx_fifo_secded_double),
    .rollback_overflow_err    (tx_hwm_ovf_unused)
  );

  assign tm_scram_tready   = (ROLE_MODE == 1) ? 1'b1 : dl_conv_in_ready;
  assign egse_ul_tx_tready = (ROLE_MODE == 1) ? tx_hwm_in_tready : 1'b0;

  // (Live K=7 Convolutional Encoder now runs in clk_sys before dl_tx_pre; Dual-Phase Soft-LLR Viterbi runs in EGSE RX)

  // Dedicated Dual-Clock Gray-Code SECDED CDC FIFO (TX10: clk_tx_sym -> clk_adc_iq)
  // Bridges Downlink CADU stream into Baseband PHY Modem IQ clock domain with zero CDC violations
  logic [7:0]   tx_phy_fifo_tdata;
  logic [0:0]   tx_phy_fifo_tkeep_unused;
  logic         tx_phy_fifo_tvalid;
  logic         tx_phy_fifo_tready;
  logic         tx_phy_fifo_tlast_unused;
  ccsds_tuser_t tx_phy_fifo_tuser_unused;
  logic [7:0]   tx_phy_fifo_comm_cnt_unused;
  logic [7:0]   tx_phy_fifo_spec_cnt_unused;

  ccsds_cdc_fifo_ecc #(
    .DATA_WIDTH    (8),
    .DEPTH_WORDS   (128),
    .ROLLBACK_MODE (1'b0),
    .WATERMARK_MODE(1'b0)
  ) u_tx_phy_cdc_fifo (
    .clk_wr                   (clk_tx_sym),
    .rst_wr_n                 (rst_tx_n),
    .clk_rd                   (clk_adc_iq),
    .rst_rd_n                 (rst_adc_n),
    .cut_through_en           (1'b1),
    .watermark_words          (8'd0),
    .frame_commit_pulse       (1'b0),
    .frame_rollback_pulse     (1'b0),
    .seu_inject_en            (1'b0),
    .seu_inject_addr          (7'd0),
    .seu_inject_bit           (6'd0),
    .s_axis_tdata             (m_axis_dl_cad_tdata),
    .s_axis_tkeep             (1'b1),
    .s_axis_tvalid            (tx_hwm_cad_tvalid),
    .s_axis_tready            (tx_phy_fifo_wr_ready),
    .s_axis_tlast             (m_axis_dl_cad_tlast),
    .s_axis_tuser             ('0),
    .m_axis_tdata             (tx_phy_fifo_tdata),
    .m_axis_tkeep             (tx_phy_fifo_tkeep_unused),
    .m_axis_tvalid            (tx_phy_fifo_tvalid),
    .m_axis_tready            (tx_phy_fifo_tready),
    .m_axis_tlast             (tx_phy_fifo_tlast_unused),
    .m_axis_tuser             (tx_phy_fifo_tuser_unused),
    .committed_count          (tx_phy_fifo_comm_cnt_unused),
    .speculative_count        (tx_phy_fifo_spec_cnt_unused),
    .ecc_single_err_corrected (tx_phy_fifo_secded_single),
    .ecc_double_err_uncorr    (tx_phy_fifo_secded_double),
    .rollback_overflow_err    (tx_phy_fifo_ovf_pulse)
  );

  // 1-Stage AXI4-Stream Pipeline Slice in clk_adc_iq feeding u_phy_modem
  logic [7:0] tx_phy_pipe_tdata_q;
  logic       tx_phy_pipe_tvalid_q;

  assign tx_phy_fifo_tready = !tx_phy_pipe_tvalid_q || tx_phy_tready;

  always_ff @(posedge clk_adc_iq or negedge rst_adc_n) begin
    if (!rst_adc_n) begin
      tx_phy_pipe_tvalid_q <= 1'b0;
      tx_phy_pipe_tdata_q  <= 8'h00;
    end else if (tx_phy_fifo_tready) begin
      tx_phy_pipe_tvalid_q <= tx_phy_fifo_tvalid;
      tx_phy_pipe_tdata_q  <= tx_phy_fifo_tdata;
    end
  end

  assign tx_phy_tvalid = tx_phy_pipe_tvalid_q;
  assign tx_phy_tdata  = tx_phy_pipe_tdata_q;

  //---------------------------------------------------------------------------
  // 6. Optional Ground EGSE / Universal BIST Endpoints (ROLE_MODE = 1 or 2)
  //---------------------------------------------------------------------------
  generate
    if (ROLE_MODE == 1 || ROLE_MODE == 2) begin : g_ground_egse_endpoints
      logic              egse_win_open;
      logic [7:0]        egse_vs, egse_nnr, egse_replay_seq;
      logic              egse_retx_pulse, egse_unlock_req;
      logic [15:0]       egse_ack_cnt, egse_retx_cnt;
      logic              egse_clcw_valid;
      ccsds_clcw_t       egse_rx_clcw;

      logic              egse_tc_tvalid, egse_tc_tready, egse_tc_tlast;
      logic [7:0]        egse_tc_tdata;
      logic              egse_cltu_tvalid, egse_cltu_tready, egse_cltu_tlast;
      logic [7:0]        egse_cltu_tdata;
      logic [15:0]       egse_cb_cnt;

      logic              egse_rs_dec_tvalid, egse_rs_dec_tready, egse_rs_dec_tlast;
      logic [7:0]        egse_rs_dec_tdata;
      logic              egse_rs_done, egse_rs_clean;
      logic [15:0]       egse_rs_corr_cnt;
      logic              egse_rs_in_ready;

      logic              egse_tfdf_tvalid, egse_tfdf_tlast;
      logic [7:0]        egse_tfdf_tdata;
      ccsds_tm_prim_hdr_t egse_rx_tm_hdr;
      logic [47:0]       egse_rx_obt;
      logic              egse_crc_ok, egse_crc_err;
      logic              egse_tc_in_ready;

      // Ground EGSE Telecommand Space Packet Store-and-Length Buffer (clk_sys)
      typedef enum logic [1:0] {
        EGSE_PKT_COLLECT   = 2'd0,
        EGSE_PKT_DRAIN     = 2'd1,
        EGSE_PKT_WAIT_CLTU = 2'd2
      } egse_pkt_state_e;

      egse_pkt_state_e egse_pkt_state_q;
      (* ram_style = "distributed" *) logic [7:0] egse_pkt_buf_q [0:63];
      logic [6:0]      egse_pkt_wr_cnt_q;
      logic [6:0]      egse_pkt_rd_idx_q;
      logic [5:0]      egse_pkt_vcid_q;
      logic            egse_frm_in_tvalid;
      logic [7:0]      egse_frm_in_tdata;
      logic            egse_frm_in_tlast;
      logic            egse_type_ad_sent_pulse;

      assign egse_pkt_in_tready       = (egse_pkt_state_q == EGSE_PKT_COLLECT);
      assign egse_frm_in_tvalid       = (egse_pkt_state_q == EGSE_PKT_DRAIN);
      assign egse_frm_in_tdata        = egse_pkt_buf_q[egse_pkt_rd_idx_q[5:0]];
      assign egse_frm_in_tlast        = (egse_pkt_state_q == EGSE_PKT_DRAIN) &&
                                        ((egse_pkt_rd_idx_q + 7'd1) == egse_pkt_wr_cnt_q);
      assign egse_ul_sdls_in_tvalid   = egse_frm_in_tvalid;
      assign egse_ul_sdls_in_tdata    = egse_frm_in_tdata;
      assign egse_ul_sdls_in_tlast    = egse_frm_in_tlast;
      assign egse_ul_sdls_out_tready  = egse_tc_in_ready;
      assign egse_type_ad_sent_pulse  = sdls_tx_tvalid && egse_tc_in_ready && sdls_tx_tlast;

      always_ff @(posedge clk_sys) begin
        if ((egse_pkt_state_q == EGSE_PKT_COLLECT) && s_axis_tx_pkt_tvalid && egse_pkt_in_tready) begin
          egse_pkt_buf_q[egse_pkt_wr_cnt_q[5:0]] <= s_axis_tx_pkt_tdata;
        end
      end

      always_ff @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
          egse_pkt_state_q  <= EGSE_PKT_COLLECT;
          egse_pkt_wr_cnt_q <= 7'd0;
          egse_pkt_rd_idx_q <= 7'd0;
          egse_pkt_vcid_q   <= 6'd1;
        end else begin
          unique case (egse_pkt_state_q)
            EGSE_PKT_COLLECT: begin
              if (s_axis_tx_pkt_tvalid && egse_pkt_in_tready) begin
                if (egse_pkt_wr_cnt_q == 7'd0) begin
                  egse_pkt_vcid_q <= (s_axis_tx_pkt_tuser.vcid != 6'd0) ? s_axis_tx_pkt_tuser.vcid : 6'd1;
                end
                egse_pkt_wr_cnt_q <= egse_pkt_wr_cnt_q + 7'd1;
                if (s_axis_tx_pkt_tlast) begin
                  egse_pkt_rd_idx_q <= 7'd0;
                  egse_pkt_state_q  <= EGSE_PKT_DRAIN;
                end
              end
            end

            EGSE_PKT_DRAIN: begin
              if (vc_tfdf_tready) begin
                if (egse_frm_in_tlast) begin
                  egse_pkt_state_q <= EGSE_PKT_WAIT_CLTU;
                end else begin
                  egse_pkt_rd_idx_q <= egse_pkt_rd_idx_q + 7'd1;
                end
              end
            end

            EGSE_PKT_WAIT_CLTU: begin
              if (egse_cltu_tvalid && egse_cltu_tready && egse_cltu_tlast) begin
                egse_pkt_wr_cnt_q <= 7'd0;
                egse_pkt_state_q  <= EGSE_PKT_COLLECT;
              end
            end

            default: egse_pkt_state_q <= EGSE_PKT_COLLECT;
          endcase
        end
      end

      // Per-VCID COP-1 FOP-1 V(S)[0..7], NN(R)[0..7] & Proximity-1 COP-P V(S)/NN(R) Sequence Counters
      logic [7:0] egse_vc_vs_q  [0:7];
      logic [7:0] egse_vc_nnr_q [0:7];
      logic [7:0] egse_prox1_vs_q;
      logic [7:0] egse_prox1_nnr_q;

      always_ff @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
          for (int v = 0; v < 8; v++) begin
            egse_vc_vs_q[v]  <= 8'd0;
            egse_vc_nnr_q[v] <= 8'd0;
          end
          egse_prox1_vs_q  <= 8'd0;
          egse_prox1_nnr_q <= 8'd0;
        end else begin
          if (egse_type_ad_sent_pulse) begin
            if (active_proto_mode == PROTO_PROX1) begin
              if (egse_prox1_vs_q == egse_prox1_nnr_q) begin
                egse_prox1_vs_q <= egse_prox1_vs_q + 8'd1;
              end else begin
                egse_prox1_vs_q <= egse_prox1_nnr_q;
              end
            end else begin
              logic [2:0] tx_vc;
              tx_vc = egse_pkt_vcid_q[2:0];
              if (egse_vc_vs_q[tx_vc] == egse_vc_nnr_q[tx_vc]) begin
                egse_vc_vs_q[tx_vc] <= egse_vc_vs_q[tx_vc] + 8'd1;
              end else begin
                egse_vc_vs_q[tx_vc] <= egse_vc_nnr_q[tx_vc];
              end
            end
          end
          if (egse_clcw_valid) begin
            ccsds_plcw_t rx_plcw_cast;
            rx_plcw_cast = ccsds_plcw_t'(egse_rx_clcw);
            if (egse_rx_clcw.cop_in_effect == 2'b10) begin
              egse_prox1_nnr_q <= egse_rx_clcw.report_value;
              if (rx_plcw_cast.retransmit) begin
                egse_prox1_vs_q <= egse_rx_clcw.report_value;
              end
            end else begin
              egse_vc_nnr_q[egse_rx_clcw.vcid[2:0]] <= egse_rx_clcw.report_value;
              if (egse_rx_clcw.retransmit) begin
                egse_vc_vs_q[egse_rx_clcw.vcid[2:0]] <= egse_rx_clcw.report_value;
              end
            end
          end
        end
      end

      logic egse_fop1_ad_tready_u;
      ccsds_fop1_engine u_egse_fop1 (
        .clk                       (clk_sys),
        .rst_n                     (rst_sys_n),
        .target_vcid_cfg           (egse_pkt_vcid_q),
        .sliding_win_k_cfg         (8'd16),
        .t1_timeout_cycles_cfg     (16'd65535),
        .tx_type_ad_req_pulse      (egse_type_ad_sent_pulse),
        .tx_window_open_out        (egse_win_open),
        .fop1_vs_out               (egse_vs),
        .fop1_nnr_out              (egse_nnr),
        .rx_clcw_valid_pulse       (egse_clcw_valid),
        .rx_clcw_in                (egse_rx_clcw),
        .fop1_retransmit_pulse_out (egse_retx_pulse),
        .fop1_replay_from_seq_out  (egse_replay_seq),
        .fop1_unlock_req_out       (egse_unlock_req),
        .fop1_alert_tx_limit_out   (),
        .fop1_ack_cnt_out          (egse_ack_cnt),
        .fop1_retransmit_cnt_out   (egse_retx_cnt),
        .auto_bc_unlock_en_cfg     (csr_fop1_auto_bc_unlock_en),
        .bc_unlock_cmd_pulse       (csr_fop1_bc_unlock_pulse),
        .bc_set_vr_cmd_pulse       (csr_fop1_bc_set_vr_pulse),
        .bc_set_vr_val_in          (csr_fop1_bc_set_vr_val),
        .fop1_resume_pulse         (csr_fop1_resume_pulse),
        .s_axis_ad_tvalid          (1'b0),
        .s_axis_ad_tready          (egse_fop1_ad_tready_u),
        .s_axis_ad_tdata           (8'd0),
        .s_axis_ad_tlast           (1'b0),
        .s_axis_ad_len_in          (10'd0),
        .m_axis_fop_tvalid         (),
        .m_axis_fop_tready         (1'b1),
        .m_axis_fop_tdata          (),
        .m_axis_fop_tlast          (),
        .m_axis_fop_ns_out         (),
        .m_axis_fop_len_out        (),
        .m_axis_fop_is_bc_out      (),
        .m_axis_fop_is_retx_out    (),
        .fop1_state_out            (egse_fop1_state_sys),
        .fop1_sent_q_count_out     (egse_fop1_sent_q_cnt_sys)
      );

      ccsds_tc_cltu_framer u_egse_tc_framer (
        .clk                 (clk_sys),
        .rst_n               (rst_sys_n),
        .scid_10b_cfg        (csr_scid_10b),
        .vcid_cfg            (egse_pkt_vcid_q),
        .prox1_mode_cfg      (active_proto_mode == PROTO_PROX1),
        .bypass_flag_cfg     (1'b0),
        .ctrl_cmd_flag_cfg   (1'b0),
        .seg_hdr_en_cfg      (csr_tc_seg_hdr_en),
        .seq_flags_cfg       (2'b11),
        .map_id_cfg          (6'd0),
        .fop1_ns_in          ((active_proto_mode == PROTO_PROX1) ? egse_prox1_vs_q : egse_vc_vs_q[egse_pkt_vcid_q[2:0]]),
        .payload_byte_len_in ({3'd0, egse_pkt_wr_cnt_q} + (active_sdls_en ? (csr_sdls_gcm_mode ? 10'd22 : 10'd7) : 10'd0)),
        .s_axis_tvalid       (sdls_tx_tvalid),
        .s_axis_tready       (egse_tc_in_ready),
        .s_axis_tdata        (sdls_tx_tdata),
        .s_axis_tlast        (sdls_tx_tlast),
        .m_axis_tvalid       (egse_tc_tvalid),
        .m_axis_tready       (egse_tc_tready),
        .m_axis_tdata        (egse_tc_tdata),
        .m_axis_tlast        (egse_tc_tlast)
      );

      logic        egse_bch_tc_tready;
      logic        egse_bch_cltu_tvalid;
      logic [7:0]  egse_bch_cltu_tdata;
      logic        egse_bch_cltu_tlast;

      ccsds_bch6356_enc u_egse_bch_enc (
        .clk                    (clk_sys),
        .rst_n                  (rst_sys_n),
        .tc_randomize_en_cfg    (1'b1),
        .s_axis_tvalid          (egse_tc_tvalid && !ul_ldpc_mode_en),
        .s_axis_tready          (egse_bch_tc_tready),
        .s_axis_tdata           (egse_tc_tdata),
        .s_axis_tlast           (egse_tc_tlast),
        .m_axis_tvalid          (egse_bch_cltu_tvalid),
        .m_axis_tready          (egse_cltu_tready),
        .m_axis_tdata           (egse_bch_cltu_tdata),
        .m_axis_tlast           (egse_bch_cltu_tlast),
        .cltu_codeblock_cnt_out (egse_cb_cnt)
      );

      // Phase 6 CCSDS 231.0-B-4 Uplink Short-Block LDPC(128,64) & LDPC(512,256) CLTU Encoder
      // (ul_fec_override_en == 2'd3 -> LDPC(128,64), ul_fec_override_en == 2'd2 -> LDPC(512,256))
      typedef enum logic [2:0] {
        EGSE_LDPC_IDLE    = 3'd0,
        EGSE_LDPC_START   = 3'd1,
        EGSE_LDPC_FEED    = 3'd2,
        EGSE_LDPC_PAD     = 3'd3,
        EGSE_LDPC_DRAIN   = 3'd4,
        EGSE_LDPC_TAIL    = 3'd5
      } egse_ldpc_state_e;

      egse_ldpc_state_e egse_ldpc_state_q;
      logic             egse_ldpc_512_q;
      logic [4:0]       egse_ldpc_idx_q;
      logic [7:0]       egse_ldpc_lfsr_q;
      logic             egse_ldpc_done_pend_q;
      logic [7:0]       egse_ldpc_first_b_q;
      logic             egse_ldpc_first_last_q;
      logic             egse_ldpc_first_pend_q;

      logic             egse_ldpc_enc_in_valid;
      logic [7:0]       egse_ldpc_enc_in_data;
      logic             egse_ldpc_enc_in_last;
      logic             egse_ldpc_enc_in_ready;
      logic [7:0]       egse_ldpc_enc_out_data;
      logic             egse_ldpc_enc_out_valid;
      logic             egse_ldpc_enc_out_last;
      logic             egse_ldpc_enc_out_ready;
      logic             egse_ldpc_cb_b_u, egse_ldpc_cb_s_u, egse_ldpc_cb_v_u, egse_ldpc_cb_l_u;

      logic             egse_ldpc_tc_tready;
      logic             egse_ldpc_cltu_tvalid;
      logic [7:0]       egse_ldpc_cltu_tdata;
      logic             egse_ldpc_cltu_tlast;
      logic             egse_ldpc_hdr_tvalid_q;
      logic [7:0]       egse_ldpc_hdr_tdata_q;
      logic             egse_ldpc_hdr_tlast_q;

      logic [4:0]       egse_ldpc_blk_lim;
      assign egse_ldpc_blk_lim = egse_ldpc_512_q ? 5'd31 : 5'd7;

      ccsds_ul_short_ldpc_enc u_egse_ul_ldpc_enc (
        .clk              (clk_sys),
        .rst_n            (rst_sys_n),
        .ldpc_mode_512_en (egse_ldpc_512_q),
        .tc_rand_en       (1'b0), // Continuous CLTU h_TC(x) randomization applied in wrapper below
        .s_axis_tdata     (egse_ldpc_enc_in_data),
        .s_axis_tvalid    (egse_ldpc_enc_in_valid),
        .s_axis_tready    (egse_ldpc_enc_in_ready),
        .s_axis_tlast     (egse_ldpc_enc_in_last),
        .m_axis_tdata     (egse_ldpc_enc_out_data),
        .m_axis_tvalid    (egse_ldpc_enc_out_valid),
        .m_axis_tready    (egse_ldpc_enc_out_ready),
        .m_axis_tlast     (egse_ldpc_enc_out_last),
        .cb_bit_out       (egse_ldpc_cb_b_u),
        .cb_start_out     (egse_ldpc_cb_s_u),
        .cb_valid_out     (egse_ldpc_cb_v_u),
        .cb_last_out      (egse_ldpc_cb_l_u)
      );

      logic [7:0] egse_ldpc_pn_byte;
      logic [7:0] egse_ldpc_nxt_lfsr;
      always_comb begin
        logic [7:0] cur_l, pn_b;
        logic       fb_b;
        cur_l = egse_ldpc_lfsr_q;
        pn_b  = 8'h00;
        for (int i = 0; i < 8; i++) begin
          pn_b  = {pn_b[6:0], cur_l[0]};
          fb_b  = ^(cur_l & 8'h5F);
          cur_l = {fb_b, cur_l[7:1]};
        end
        egse_ldpc_pn_byte  = pn_b;
        egse_ldpc_nxt_lfsr = cur_l;
      end

      always_comb begin
        egse_ldpc_enc_in_valid = 1'b0;
        egse_ldpc_enc_in_data  = 8'h00;
        egse_ldpc_enc_in_last  = 1'b0;
        if (egse_ldpc_state_q == EGSE_LDPC_FEED) begin
          if (egse_ldpc_first_pend_q) begin
            egse_ldpc_enc_in_valid = 1'b1;
            egse_ldpc_enc_in_data  = egse_ldpc_first_b_q ^ egse_ldpc_pn_byte;
            egse_ldpc_enc_in_last  = (egse_ldpc_idx_q == egse_ldpc_blk_lim);
          end else if (egse_tc_tvalid && ul_ldpc_mode_en) begin
            egse_ldpc_enc_in_valid = 1'b1;
            egse_ldpc_enc_in_data  = egse_tc_tdata ^ egse_ldpc_pn_byte;
            egse_ldpc_enc_in_last  = (egse_ldpc_idx_q == egse_ldpc_blk_lim);
          end
        end else if (egse_ldpc_state_q == EGSE_LDPC_PAD) begin
          egse_ldpc_enc_in_valid = 1'b1;
          egse_ldpc_enc_in_data  = 8'h55 ^ egse_ldpc_pn_byte;
          egse_ldpc_enc_in_last  = (egse_ldpc_idx_q == egse_ldpc_blk_lim);
        end
      end

      assign egse_ldpc_tc_tready     = ((egse_ldpc_state_q == EGSE_LDPC_IDLE) && egse_cltu_tready) ||
                                       ((egse_ldpc_state_q == EGSE_LDPC_FEED) && !egse_ldpc_first_pend_q && egse_ldpc_enc_in_ready);
      assign egse_ldpc_enc_out_ready = (!egse_ldpc_hdr_tvalid_q) && egse_cltu_tready;

      assign egse_ldpc_cltu_tvalid   = egse_ldpc_hdr_tvalid_q ? 1'b1                 : egse_ldpc_enc_out_valid;
      assign egse_ldpc_cltu_tdata    = egse_ldpc_hdr_tvalid_q ? egse_ldpc_hdr_tdata_q : egse_ldpc_enc_out_data;
      assign egse_ldpc_cltu_tlast    = egse_ldpc_hdr_tvalid_q ? egse_ldpc_hdr_tlast_q : 1'b0;

      assign egse_tc_tready          = ul_ldpc_mode_en ? egse_ldpc_tc_tready   : egse_bch_tc_tready;
      assign egse_cltu_tvalid        = ul_ldpc_mode_en ? egse_ldpc_cltu_tvalid : egse_bch_cltu_tvalid;
      assign egse_cltu_tdata         = ul_ldpc_mode_en ? egse_ldpc_cltu_tdata  : egse_bch_cltu_tdata;
      assign egse_cltu_tlast         = ul_ldpc_mode_en ? egse_ldpc_cltu_tlast  : egse_bch_cltu_tlast;

      always_ff @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
          egse_ldpc_state_q      <= EGSE_LDPC_IDLE;
          egse_ldpc_512_q        <= 1'b0;
          egse_ldpc_idx_q        <= 5'd0;
          egse_ldpc_lfsr_q       <= 8'hFF;
          egse_ldpc_done_pend_q  <= 1'b0;
          egse_ldpc_first_b_q    <= 8'h00;
          egse_ldpc_first_last_q <= 1'b0;
          egse_ldpc_first_pend_q <= 1'b0;
          egse_ldpc_hdr_tvalid_q <= 1'b0;
          egse_ldpc_hdr_tdata_q  <= 8'h00;
          egse_ldpc_hdr_tlast_q  <= 1'b0;
        end else begin
          if (egse_ldpc_hdr_tvalid_q && egse_cltu_tready) begin
            egse_ldpc_hdr_tvalid_q <= 1'b0;
            egse_ldpc_hdr_tlast_q  <= 1'b0;
          end

          unique case (egse_ldpc_state_q)
            EGSE_LDPC_IDLE: begin
              if (egse_tc_tvalid && ul_ldpc_mode_en && egse_cltu_tready) begin
                egse_ldpc_512_q        <= (ul_fec_override_en == 2'd2);
                egse_ldpc_first_b_q    <= egse_tc_tdata;
                egse_ldpc_first_last_q <= egse_tc_tlast;
                egse_ldpc_first_pend_q <= 1'b1;
                egse_ldpc_lfsr_q       <= 8'hFF;
                egse_ldpc_done_pend_q  <= 1'b0;
                egse_ldpc_idx_q        <= 5'd1;
                egse_ldpc_hdr_tvalid_q <= 1'b1;
                egse_ldpc_hdr_tdata_q  <= UL_LDPC_START_SEQ_64B[63:56];
                egse_ldpc_hdr_tlast_q  <= 1'b0;
                egse_ldpc_state_q      <= EGSE_LDPC_START;
              end
            end

            EGSE_LDPC_START: begin
              if (!egse_ldpc_hdr_tvalid_q || egse_cltu_tready) begin
                egse_ldpc_hdr_tvalid_q <= 1'b1;
                egse_ldpc_hdr_tdata_q  <= UL_LDPC_START_SEQ_64B[(7 - egse_ldpc_idx_q[2:0])*8 +: 8];
                egse_ldpc_hdr_tlast_q  <= 1'b0;
                if (egse_ldpc_idx_q[2:0] == 3'd7) begin
                  egse_ldpc_idx_q   <= 5'd0;
                  egse_ldpc_state_q <= EGSE_LDPC_FEED;
                end else begin
                  egse_ldpc_idx_q <= egse_ldpc_idx_q + 5'd1;
                end
              end
            end

            EGSE_LDPC_FEED: begin
              if (egse_ldpc_enc_in_valid && egse_ldpc_enc_in_ready) begin
                logic in_last;
                in_last                = egse_ldpc_first_pend_q ? egse_ldpc_first_last_q : egse_tc_tlast;
                egse_ldpc_first_pend_q <= 1'b0;
                egse_ldpc_lfsr_q       <= egse_ldpc_nxt_lfsr;
                if (egse_ldpc_idx_q == egse_ldpc_blk_lim) begin
                  egse_ldpc_idx_q       <= 5'd0;
                  egse_ldpc_done_pend_q <= in_last;
                  egse_ldpc_state_q     <= EGSE_LDPC_DRAIN;
                end else begin
                  egse_ldpc_idx_q <= egse_ldpc_idx_q + 5'd1;
                  if (in_last) begin
                    egse_ldpc_done_pend_q <= 1'b1;
                    egse_ldpc_state_q     <= EGSE_LDPC_PAD;
                  end
                end
              end
            end

            EGSE_LDPC_PAD: begin
              if (egse_ldpc_enc_in_valid && egse_ldpc_enc_in_ready) begin
                egse_ldpc_lfsr_q <= egse_ldpc_nxt_lfsr;
                if (egse_ldpc_idx_q == egse_ldpc_blk_lim) begin
                  egse_ldpc_idx_q   <= 5'd0;
                  egse_ldpc_state_q <= EGSE_LDPC_DRAIN;
                end else begin
                  egse_ldpc_idx_q <= egse_ldpc_idx_q + 5'd1;
                end
              end
            end

            EGSE_LDPC_DRAIN: begin
              if (egse_ldpc_enc_out_valid && egse_ldpc_enc_out_ready && egse_ldpc_enc_out_last) begin
                egse_ldpc_idx_q <= 5'd0;
                if (egse_ldpc_done_pend_q) begin
                  egse_ldpc_state_q <= EGSE_LDPC_TAIL;
                end else begin
                  egse_ldpc_state_q <= EGSE_LDPC_FEED;
                end
              end
            end

            EGSE_LDPC_TAIL: begin
              if (!egse_ldpc_hdr_tvalid_q || egse_cltu_tready) begin
                egse_ldpc_hdr_tvalid_q <= 1'b1;
                egse_ldpc_hdr_tdata_q  <= CLTU_TAIL_SEQ_LDPC_55[(7 - egse_ldpc_idx_q[2:0])*8 +: 8];
                egse_ldpc_hdr_tlast_q  <= (egse_ldpc_idx_q[2:0] == 3'd7);
                if (egse_ldpc_idx_q[2:0] == 3'd7) begin
                  egse_ldpc_idx_q   <= 5'd0;
                  egse_ldpc_state_q <= EGSE_LDPC_IDLE;
                end else begin
                  egse_ldpc_idx_q <= egse_ldpc_idx_q + 5'd1;
                end
              end
            end

            default: egse_ldpc_state_q <= EGSE_LDPC_IDLE;
          endcase
        end
      end

      // Ground EGSE Uplink RF Acquisition Preamble (0x00, 0x55, 0xAA, 0x00) + CLTU + Postamble (0x55, 0x55) Wrapper
      typedef enum logic [1:0] {
        EGSE_TX_IDLE      = 2'd0,
        EGSE_TX_PREAMBLE  = 2'd1,
        EGSE_TX_CLTU      = 2'd2,
        EGSE_TX_POSTAMBLE = 2'd3
      } egse_tx_state_e;

      egse_tx_state_e egse_tx_state_q;
      logic [7:0]     egse_tx_cnt_q;

      always_comb begin
        egse_ul_tx_tvalid = 1'b0;
        egse_ul_tx_tdata  = 8'h55;
        egse_ul_tx_tlast  = 1'b0;
        egse_cltu_tready  = 1'b0;

        unique case (egse_tx_state_q)
          EGSE_TX_PREAMBLE: begin
            egse_ul_tx_tvalid = 1'b1;
            if (csr_ul_preamble_octets == 8'd4) begin
              unique case (egse_tx_cnt_q[1:0])
                2'd0: egse_ul_tx_tdata = 8'h00;
                2'd1: egse_ul_tx_tdata = 8'h55;
                2'd2: egse_ul_tx_tdata = 8'hAA;
                default: egse_ul_tx_tdata = 8'h00;
              endcase
            end else begin
              egse_ul_tx_tdata = 8'h55;
            end
          end

          EGSE_TX_CLTU: begin
            egse_ul_tx_tvalid = egse_cltu_tvalid;
            egse_ul_tx_tdata  = egse_cltu_tdata;
            egse_cltu_tready  = egse_ul_tx_tready;
          end

          EGSE_TX_POSTAMBLE: begin
            egse_ul_tx_tvalid = 1'b1;
            egse_ul_tx_tdata  = 8'h55;
            egse_ul_tx_tlast  = (egse_tx_cnt_q == 8'd3);
          end

          default: begin
            egse_ul_tx_tvalid = 1'b0;
          end
        endcase
      end

      always_ff @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
          egse_tx_state_q <= EGSE_TX_IDLE;
          egse_tx_cnt_q   <= 8'd0;
        end else begin
          unique case (egse_tx_state_q)
            EGSE_TX_IDLE: begin
              if (egse_pkt_state_q == EGSE_PKT_DRAIN) begin
                egse_tx_cnt_q   <= 8'd0;
                egse_tx_state_q <= (csr_ul_preamble_octets == 8'd0) ? EGSE_TX_CLTU : EGSE_TX_PREAMBLE;
              end
            end

            EGSE_TX_PREAMBLE: begin
              if (egse_ul_tx_tready) begin
                if ((egse_tx_cnt_q + 8'd1) >= csr_ul_preamble_octets) begin
                  egse_tx_cnt_q   <= 8'd0;
                  egse_tx_state_q <= EGSE_TX_CLTU;
                end else begin
                  egse_tx_cnt_q <= egse_tx_cnt_q + 8'd1;
                end
              end
            end

            EGSE_TX_CLTU: begin
              if (egse_cltu_tvalid && egse_ul_tx_tready && egse_cltu_tlast) begin
                egse_tx_cnt_q   <= 8'd0;
                egse_tx_state_q <= EGSE_TX_POSTAMBLE;
              end
            end

            EGSE_TX_POSTAMBLE: begin
              if (egse_ul_tx_tready) begin
                if (egse_tx_cnt_q == 8'd3) begin
                  egse_tx_cnt_q   <= 8'd0;
                  egse_tx_state_q <= EGSE_TX_IDLE;
                end else begin
                  egse_tx_cnt_q <= egse_tx_cnt_q + 8'd1;
                end
              end
            end

            default: egse_tx_state_q <= EGSE_TX_IDLE;
          endcase
        end
      end

      // Ground EGSE Downlink RF Demodulator CDC FIFO (clk_adc_iq -> clk_sys) & 32-bit ASM (0x1ACFFC1D) Synchronizer
      logic [7:0]   egse_dl_fifo_tdata;
      logic [0:0]   egse_dl_fifo_tkeep_unused;
      logic         egse_dl_fifo_tvalid;
      logic         egse_dl_fifo_tready;
      logic         egse_dl_fifo_tlast_unused;
      ccsds_tuser_t egse_dl_fifo_tuser_unused;
      logic         egse_dl_fifo_wr_ready_unused;
      logic [7:0]   egse_dl_fifo_comm_cnt_unused;
      logic [7:0]   egse_dl_fifo_spec_cnt_unused;
      logic         egse_dl_fifo_single_unused;
      logic         egse_dl_fifo_double_unused;
      logic         egse_dl_fifo_ovf_unused;

      ccsds_cdc_fifo_ecc #(
        .DATA_WIDTH    (8),
        .DEPTH_WORDS   (128),
        .ROLLBACK_MODE (1'b0),
        .WATERMARK_MODE(1'b0)
      ) u_egse_dl_cdc_fifo (
        .clk_wr                   (clk_adc_iq),
        .rst_wr_n                 (rst_adc_n),
        .clk_rd                   (clk_sys),
        .rst_rd_n                 (rst_sys_n),
        .cut_through_en           (1'b1),
        .watermark_words          (8'd0),
        .frame_commit_pulse       (1'b0),
        .frame_rollback_pulse     (1'b0),
        .seu_inject_en            (1'b0),
        .seu_inject_addr          (7'd0),
        .seu_inject_bit           (6'd0),
        .s_axis_tdata             (phy_rx_sym_byte),
        .s_axis_tkeep             (1'b1),
        .s_axis_tvalid            (phy_rx_sym_valid && !pn_en_adc_sync_q),
        .s_axis_tready            (egse_dl_fifo_wr_ready_unused),
        .s_axis_tlast             (1'b0),
        .s_axis_tuser             ('0),
        .m_axis_tdata             (egse_dl_fifo_tdata),
        .m_axis_tkeep             (egse_dl_fifo_tkeep_unused),
        .m_axis_tvalid            (egse_dl_fifo_tvalid),
        .m_axis_tready            (egse_dl_fifo_tready),
        .m_axis_tlast             (egse_dl_fifo_tlast_unused),
        .m_axis_tuser             (egse_dl_fifo_tuser_unused),
        .committed_count          (egse_dl_fifo_comm_cnt_unused),
        .speculative_count        (egse_dl_fifo_spec_cnt_unused),
        .ecc_single_err_corrected (egse_dl_fifo_single_unused),
        .ecc_double_err_uncorr    (egse_dl_fifo_double_unused),
        .rollback_overflow_err    (egse_dl_fifo_ovf_unused)
      );

      function automatic logic [7:0] unrot_dl_byte(input logic [7:0] b, input logic [2:0] m);
        logic [7:0] out;
        out = 8'd0;
        for (int d = 0; d < 8; d += 2) begin
          logic bi, bq, ui, uq;
          bi = b[d + 1];
          bq = b[d];
          unique case (m)
            3'd0: begin ui =  bi; uq =  bq; end
            3'd1: begin ui =  bq; uq = ~bi; end // Inverse of 90 deg (~bq, bi)
            3'd2: begin ui = ~bi; uq = ~bq; end // Inverse of 180 deg (~bi, ~bq)
            3'd3: begin ui = ~bq; uq =  bi; end // Inverse of 270 deg (bq, ~bi)
            3'd4: begin ui =  bq; uq =  bi; end // Inverse of NRZ-M I/Q swap (bq, bi)
            default: begin ui = ~bq; uq = ~bi; end // Inverse of inverted swap (~bq, ~bi)
          endcase
          out[d + 1] = ui;
          out[d]     = uq;
        end
        return out;
      endfunction

      localparam logic [31:0] DL_ASM_ROT_TABLE [0:5] = '{
        32'h1ACFFC1D, // Mode 0: 0 deg
        32'h8F655684, // Mode 1: 90 deg
        32'hE53003E2, // Mode 2: 180 deg
        32'h709AA97B, // Mode 3: 270 deg
        32'h25CFFC2E, // Mode 4: NRZ-M 90/270 I/Q swap
        32'hDA3003D1  // Mode 5: Inverted I/Q swap
      };

      logic [31:0] egse_dl_asm_sr_q;
      logic        egse_dl_sync_q;
      logic [2:0]  egse_dl_rot_mode_q;
      logic [2:0]  egse_dl_bit_off_q;
      logic [15:0] egse_dl_rem_cnt_q;
      logic [7:0]  egse_dl_tm_lfsr_q;
      logic [7:0]  egse_dl_tm_nxt_sr;
      logic [7:0]  egse_dl_tm_pn_b;
      logic [39:0] egse_dl_win40;
      logic [7:0]  egse_dl_aligned_byte;
      logic [7:0]  egse_dl_pol_byte;
      logic        egse_rs_in_tvalid;
      logic [7:0]  egse_rs_in_tdata;
      logic        egse_rs_in_tlast;

      // Dual-Phase Parallel 64-State Soft-LLR Viterbi Receiver for Concatenated RS+Conv (csr_fec_mode == 4'd7)
      logic [7:0]        egse_dl_llr_tdata;
      logic [0:0]        egse_dl_llr_tkeep_unused;
      logic              egse_dl_llr_tvalid;
      logic              egse_dl_llr_tready;
      logic              egse_dl_llr_tlast_unused;
      ccsds_tuser_t      egse_dl_llr_tuser_unused;
      logic              egse_dl_llr_wr_rdy_unused;
      logic [8:0]        egse_dl_llr_comm_unused;
      logic [8:0]        egse_dl_llr_spec_unused;
      logic              egse_dl_llr_s_unused, egse_dl_llr_d_unused, egse_dl_llr_o_unused;

      ccsds_cdc_fifo_ecc #(
        .DATA_WIDTH    (8),
        .DEPTH_WORDS   (256),
        .ROLLBACK_MODE (1'b0),
        .WATERMARK_MODE(1'b0)
      ) u_egse_dl_llr_cdc_fifo (
        .clk_wr                   (clk_adc_iq),
        .rst_wr_n                 (rst_adc_n),
        .clk_rd                   (clk_sys),
        .rst_rd_n                 (rst_sys_n),
        .cut_through_en           (1'b1),
        .watermark_words          (9'd0),
        .frame_commit_pulse       (1'b0),
        .frame_rollback_pulse     (1'b0),
        .seu_inject_en            (1'b0),
        .seu_inject_addr          (8'd0),
        .seu_inject_bit           (6'd0),
        .s_axis_tdata             ({4'd0, phy_rx_soft_llr_i}),
        .s_axis_tkeep             (1'b1),
        .s_axis_tvalid            (phy_rx_soft_valid && !pn_en_adc_sync_q),
        .s_axis_tready            (egse_dl_llr_wr_rdy_unused),
        .s_axis_tlast             (1'b0),
        .s_axis_tuser             ('0),
        .m_axis_tdata             (egse_dl_llr_tdata),
        .m_axis_tkeep             (egse_dl_llr_tkeep_unused),
        .m_axis_tvalid            (egse_dl_llr_tvalid),
        .m_axis_tready            (egse_dl_llr_tready),
        .m_axis_tlast             (egse_dl_llr_tlast_unused),
        .m_axis_tuser             (egse_dl_llr_tuser_unused),
        .committed_count          (egse_dl_llr_comm_unused),
        .speculative_count        (egse_dl_llr_spec_unused),
        .ecc_single_err_corrected (egse_dl_llr_s_unused),
        .ecc_double_err_uncorr    (egse_dl_llr_d_unused),
        .rollback_overflow_err    (egse_dl_llr_o_unused)
      );

      assign egse_dl_llr_tready = dl_conv_en ? egse_rs_in_ready : 1'b1;

      logic signed [3:0] egse_prev_llr_q;
      logic              egse_llr_have_prev_q;
      logic              egse_llr_odd_q;
      logic              egse_vit_p0_valid_q, egse_vit_p1_valid_q;
      (* max_fanout = 16 *) logic signed [3:0] egse_vit_c1_q;
      (* max_fanout = 16 *) logic signed [3:0] egse_vit_c2_q;
      logic              egse_vit_p0_valid_in, egse_vit_p1_valid_in;
      logic signed [3:0] egse_vit_c1_in, egse_vit_c2_in;
      logic              egse_vit_p0_bit, egse_vit_p0_valid;
      logic              egse_vit_p1_bit, egse_vit_p1_valid;
      logic              vit_p0_tx1_u, vit_p0_tx2_u, vit_p0_txv_u, vit_p0_lc1_u, vit_p0_lc2_u;
      logic              vit_p1_tx1_u, vit_p1_tx2_u, vit_p1_txv_u, vit_p1_lc1_u, vit_p1_lc2_u;

      assign egse_vit_c1_in       = egse_vit_c1_q;
      assign egse_vit_c2_in       = egse_vit_c2_q;
      assign egse_vit_p0_valid_in = egse_vit_p0_valid_q;
      assign egse_vit_p1_valid_in = egse_vit_p1_valid_q;

      ccsds_conv_viterbi_codec u_egse_vit_p0 (
        .clk                      (clk_sys),
        .rst_n                    (rst_sys_n),
        .c2_invert_en             (dl_conv_c2_inv),
        .line_code_mode           (LINE_NRZ_L),
        .punct_rate_cfg           (csr_conv_punct_rate),
        .tx_bit_in                (1'b0),
        .tx_bit_valid_in          (1'b0),
        .tx_punct_sync_reset_in   (1'b0),
        .tx_sym_c1_out            (vit_p0_tx1_u),
        .tx_sym_c2_out            (vit_p0_tx2_u),
        .tx_sym_valid_out         (vit_p0_txv_u),
        .tx_punct_c1_en_out       (),
        .tx_punct_c2_en_out       (),
        .tx_punct_sym_cnt_out     (),
        .tx_line_coded_c1_out     (vit_p0_lc1_u),
        .tx_line_coded_c2_out     (vit_p0_lc2_u),
        .tx_biphil_c1_out         (),
        .tx_biphil_c2_out         (),
        .rx_sym_c1_llr_in         (egse_vit_c1_in),
        .rx_sym_c2_llr_in         (egse_vit_c2_in),
        .rx_sym_valid_in          (egse_vit_p0_valid_in),
        .rx_ser_llr_in            (4'sd0),
        .rx_ser_llr_valid_in      (1'b0),
        .rx_depunct_sync_reset_in (1'b0),
        .rx_dec_bit_out           (egse_vit_p0_bit),
        .rx_dec_valid_out         (egse_vit_p0_valid)
      );

      ccsds_conv_viterbi_codec u_egse_vit_p1 (
        .clk                      (clk_sys),
        .rst_n                    (rst_sys_n),
        .c2_invert_en             (dl_conv_c2_inv),
        .line_code_mode           (LINE_NRZ_L),
        .punct_rate_cfg           (csr_conv_punct_rate),
        .tx_bit_in                (1'b0),
        .tx_bit_valid_in          (1'b0),
        .tx_punct_sync_reset_in   (1'b0),
        .tx_sym_c1_out            (vit_p1_tx1_u),
        .tx_sym_c2_out            (vit_p1_tx2_u),
        .tx_sym_valid_out         (vit_p1_txv_u),
        .tx_punct_c1_en_out       (),
        .tx_punct_c2_en_out       (),
        .tx_punct_sym_cnt_out     (),
        .tx_line_coded_c1_out     (vit_p1_lc1_u),
        .tx_line_coded_c2_out     (vit_p1_lc2_u),
        .tx_biphil_c1_out         (),
        .tx_biphil_c2_out         (),
        .rx_sym_c1_llr_in         (egse_vit_c1_in),
        .rx_sym_c2_llr_in         (egse_vit_c2_in),
        .rx_sym_valid_in          (egse_vit_p1_valid_in),
        .rx_ser_llr_in            (4'sd0),
        .rx_ser_llr_valid_in      (1'b0),
        .rx_depunct_sync_reset_in (1'b0),
        .rx_dec_bit_out           (egse_vit_p1_bit),
        .rx_dec_valid_out         (egse_vit_p1_valid)
      );

      function automatic logic [5:0] popcnt32_asm(input logic [31:0] v);
        logic [5:0] c;
        begin
          c = 6'd0;
          for (int i = 0; i < 32; i++) c = c + {5'd0, v[i]};
          return c;
        end
      endfunction

      logic [31:0] egse_vit_p0_sr_q, egse_vit_p1_sr_q;
      logic        egse_vit_sync_q;
      logic        egse_vit_sel_q;
      logic        egse_vit_inv_q;
      logic [2:0]  egse_vit_bit_cnt_q;
      logic [7:0]  egse_vit_byte_q;
      logic [15:0] egse_vit_rem_cnt_q;
      logic [7:0]  egse_vit_lfsr_q;
      logic [7:0]  egse_vit_nxt_sr;
      logic [7:0]  egse_vit_pn_b;
      logic        egse_vit_out_tvalid;
      logic [7:0]  egse_vit_out_tdata;
      logic        egse_vit_out_tlast;

      always_comb begin
        logic [7:0] sr;
        logic [7:0] b_val;
        logic       fb;
        logic       sel_v;
        logic       sel_b;
        logic [7:0] raw_b;
        sr    = egse_vit_lfsr_q;
        b_val = 8'h00;
        for (int b = 0; b < 8; b++) begin
          b_val = {b_val[6:0], sr[0]};
          fb    = ^(sr & LFSR_TM_TAP_MASK);
          sr    = {fb, sr[7:1]};
        end
        egse_vit_nxt_sr = sr;
        egse_vit_pn_b   = b_val;

        sel_v = egse_vit_sel_q ? egse_vit_p1_valid : egse_vit_p0_valid;
        sel_b = egse_vit_sel_q ? egse_vit_p1_bit   : egse_vit_p0_bit;
        raw_b = {egse_vit_byte_q[6:0], sel_b} ^ (egse_vit_inv_q ? 8'hFF : 8'h00);

        egse_vit_out_tvalid = egse_vit_sync_q && sel_v && (egse_vit_bit_cnt_q == 3'd7);
        egse_vit_out_tdata  = csr_tm_rand_en ? (raw_b ^ egse_vit_pn_b) : raw_b;
        egse_vit_out_tlast  = (egse_vit_rem_cnt_q == 16'd1);
      end

      always_ff @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
          egse_prev_llr_q      <= 4'sd0;
          egse_llr_have_prev_q <= 1'b0;
          egse_llr_odd_q       <= 1'b0;
          egse_vit_c1_q        <= 4'sd0;
          egse_vit_c2_q        <= 4'sd0;
          egse_vit_p0_valid_q  <= 1'b0;
          egse_vit_p1_valid_q  <= 1'b0;
          egse_vit_p0_sr_q     <= 32'd0;
          egse_vit_p1_sr_q     <= 32'd0;
          egse_vit_sync_q      <= 1'b0;
          egse_vit_sel_q       <= 1'b0;
          egse_vit_inv_q       <= 1'b0;
          egse_vit_bit_cnt_q   <= 3'd0;
          egse_vit_byte_q      <= 8'd0;
          egse_vit_rem_cnt_q   <= 16'd0;
          egse_vit_lfsr_q      <= LFSR_INIT_ALL_ONES;
        end else if (!dl_conv_en || pn_en_sys_sync_q) begin
          egse_llr_have_prev_q <= 1'b0;
          egse_llr_odd_q       <= 1'b0;
          egse_vit_c1_q        <= 4'sd0;
          egse_vit_c2_q        <= 4'sd0;
          egse_vit_p0_valid_q  <= 1'b0;
          egse_vit_p1_valid_q  <= 1'b0;
          egse_vit_p0_sr_q     <= 32'd0;
          egse_vit_p1_sr_q     <= 32'd0;
          egse_vit_sync_q      <= 1'b0;
          egse_vit_bit_cnt_q   <= 3'd0;
          egse_vit_rem_cnt_q   <= 16'd0;
          egse_vit_lfsr_q      <= LFSR_INIT_ALL_ONES;
        end else begin
          egse_vit_p0_valid_q <= 1'b0;
          egse_vit_p1_valid_q <= 1'b0;
          if (egse_dl_llr_tvalid && egse_rs_in_ready) begin
            egse_prev_llr_q      <= $signed(egse_dl_llr_tdata[3:0]);
            egse_llr_have_prev_q <= 1'b1;
            egse_llr_odd_q       <= ~egse_llr_odd_q;
            if (egse_llr_have_prev_q) begin
              egse_vit_c1_q       <= egse_prev_llr_q;
              egse_vit_c2_q       <= $signed(egse_dl_llr_tdata[3:0]);
              egse_vit_p0_valid_q <=  egse_llr_odd_q;
              egse_vit_p1_valid_q <= !egse_llr_odd_q;
            end
          end

          if (egse_vit_p0_valid) egse_vit_p0_sr_q <= {egse_vit_p0_sr_q[30:0], egse_vit_p0_bit};
          if (egse_vit_p1_valid) egse_vit_p1_sr_q <= {egse_vit_p1_sr_q[30:0], egse_vit_p1_bit};

          if (!egse_vit_sync_q) begin
            logic [31:0] cand_p0, cand_p1;
            cand_p0 = {egse_vit_p0_sr_q[30:0], egse_vit_p0_bit};
            cand_p1 = {egse_vit_p1_sr_q[30:0], egse_vit_p1_bit};
            if (egse_vit_p0_valid && (popcnt32_asm(cand_p0 ^ 32'h1ACFFC1D) <= 6'd2)) begin
              egse_vit_sync_q    <= 1'b1;
              egse_vit_sel_q     <= 1'b0;
              egse_vit_inv_q     <= 1'b0;
              egse_vit_bit_cnt_q <= 3'd0;
              egse_vit_rem_cnt_q <= (16'd255 - {8'd0, csr_rs_q_fill}) * {12'd0, csr_rs_interleave};
              egse_vit_lfsr_q    <= LFSR_INIT_ALL_ONES;
            end else if (egse_vit_p0_valid && (popcnt32_asm(cand_p0 ^ 32'hE53003E2) <= 6'd2)) begin
              egse_vit_sync_q    <= 1'b1;
              egse_vit_sel_q     <= 1'b0;
              egse_vit_inv_q     <= 1'b1;
              egse_vit_bit_cnt_q <= 3'd0;
              egse_vit_rem_cnt_q <= (16'd255 - {8'd0, csr_rs_q_fill}) * {12'd0, csr_rs_interleave};
              egse_vit_lfsr_q    <= LFSR_INIT_ALL_ONES;
            end else if (egse_vit_p1_valid && (popcnt32_asm(cand_p1 ^ 32'h1ACFFC1D) <= 6'd2)) begin
              egse_vit_sync_q    <= 1'b1;
              egse_vit_sel_q     <= 1'b1;
              egse_vit_inv_q     <= 1'b0;
              egse_vit_bit_cnt_q <= 3'd0;
              egse_vit_rem_cnt_q <= (16'd255 - {8'd0, csr_rs_q_fill}) * {12'd0, csr_rs_interleave};
              egse_vit_lfsr_q    <= LFSR_INIT_ALL_ONES;
            end else if (egse_vit_p1_valid && (popcnt32_asm(cand_p1 ^ 32'hE53003E2) <= 6'd2)) begin
              egse_vit_sync_q    <= 1'b1;
              egse_vit_sel_q     <= 1'b1;
              egse_vit_inv_q     <= 1'b1;
              egse_vit_bit_cnt_q <= 3'd0;
              egse_vit_rem_cnt_q <= (16'd255 - {8'd0, csr_rs_q_fill}) * {12'd0, csr_rs_interleave};
              egse_vit_lfsr_q    <= LFSR_INIT_ALL_ONES;
            end
          end else begin
            logic sel_v, sel_b;
            sel_v = egse_vit_sel_q ? egse_vit_p1_valid : egse_vit_p0_valid;
            sel_b = egse_vit_sel_q ? egse_vit_p1_bit   : egse_vit_p0_bit;
            if (sel_v) begin
              egse_vit_byte_q <= {egse_vit_byte_q[6:0], sel_b};
              if (egse_vit_bit_cnt_q == 3'd7) begin
                egse_vit_bit_cnt_q <= 3'd0;
                egse_vit_lfsr_q    <= csr_tm_rand_en ? egse_vit_nxt_sr : egse_vit_lfsr_q;
                if (egse_vit_rem_cnt_q == 16'd1) begin
                  egse_vit_sync_q    <= 1'b0;
                  egse_vit_p0_sr_q   <= 32'd0;
                  egse_vit_p1_sr_q   <= 32'd0;
                  egse_vit_rem_cnt_q <= 16'd0;
                end else begin
                  egse_vit_rem_cnt_q <= egse_vit_rem_cnt_q - 16'd1;
                end
              end else begin
                egse_vit_bit_cnt_q <= egse_vit_bit_cnt_q + 3'd1;
              end
            end
          end
        end
      end

      logic egse_dl_is_ar4ja;
      logic egse_dl_is_turbo;
      logic egse_llr_in_ready;
      assign egse_dl_is_ar4ja    = (csr_fec_mode == 4'd1);
      assign egse_dl_is_turbo    = (csr_fec_mode >= 4'd2) && (csr_fec_mode <= 4'd5);
      assign egse_dl_fifo_tready = dl_conv_en ? 1'b1 :
                                   ((egse_dl_is_ar4ja || egse_dl_is_turbo) ? egse_llr_in_ready : egse_rs_in_ready);
      assign egse_dl_win40        = {egse_dl_asm_sr_q, egse_dl_fifo_tdata};
      assign egse_dl_aligned_byte = egse_dl_win40[{3'd0, egse_dl_bit_off_q} +: 8];
      assign egse_dl_pol_byte     = unrot_dl_byte(egse_dl_aligned_byte, egse_dl_rot_mode_q);

      always_comb begin
        logic [7:0] sr;
        logic [7:0] b_val;
        logic       fb;
        sr    = egse_dl_tm_lfsr_q;
        b_val = 8'h00;
        for (int b = 0; b < 8; b++) begin
          b_val = {b_val[6:0], sr[0]};
          fb    = ^(sr & LFSR_TM_TAP_MASK);
          sr    = {fb, sr[7:1]};
        end
        egse_dl_tm_nxt_sr = sr;
        egse_dl_tm_pn_b   = b_val;

        if (ROLE_MODE == 1) begin
          if (dl_conv_en) begin
            egse_rs_in_tvalid = egse_vit_out_tvalid;
            egse_rs_in_tdata  = egse_vit_out_tdata;
            egse_rs_in_tlast  = egse_vit_out_tlast;
          end else begin
            egse_rs_in_tvalid = egse_dl_sync_q && egse_dl_fifo_tvalid;
            egse_rs_in_tdata  = csr_tm_rand_en ? (egse_dl_pol_byte ^ egse_dl_tm_pn_b) : egse_dl_pol_byte;
            egse_rs_in_tlast  = (egse_dl_rem_cnt_q == 16'd1);
          end
        end else begin
          egse_rs_in_tvalid = tm_scram_tvalid;
          egse_rs_in_tdata  = tm_scram_tdata;
          egse_rs_in_tlast  = tm_scram_tlast;
        end
      end

      always_ff @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
          egse_dl_asm_sr_q   <= 32'd0;
          egse_dl_sync_q     <= 1'b0;
          egse_dl_rot_mode_q <= 3'd0;
          egse_dl_bit_off_q  <= 3'd0;
          egse_dl_rem_cnt_q  <= 16'd0;
          egse_dl_tm_lfsr_q  <= LFSR_INIT_ALL_ONES;
        end else if (egse_dl_fifo_tvalid && ((egse_dl_is_ar4ja || egse_dl_is_turbo) ? egse_llr_in_ready : egse_rs_in_ready)) begin
          egse_dl_asm_sr_q <= egse_dl_win40[31:0];
          if (!egse_dl_sync_q) begin
            logic       hit_found;
            logic [2:0] hit_k;
            logic [2:0] hit_m;
            hit_found = 1'b0;
            hit_k     = 3'd0;
            hit_m     = 3'd0;
            for (int k = 7; k >= 0; k--) begin
              for (int m = 0; m < 6; m++) begin
                if (!hit_found && (egse_dl_win40[k +: 32] == DL_ASM_ROT_TABLE[m])) begin
                  hit_found = 1'b1;
                  hit_k     = k[2:0];
                  hit_m     = m[2:0];
                end
              end
            end
            if (hit_found) begin
              egse_dl_sync_q     <= 1'b1;
              egse_dl_rot_mode_q <= hit_m;
              egse_dl_bit_off_q  <= hit_k;
              unique case (csr_fec_mode)
                4'd1:    egse_dl_rem_cnt_q <= 16'd256;
                4'd2:    egse_dl_rem_cnt_q <= 16'd447;
                4'd3:    egse_dl_rem_cnt_q <= 16'd671;
                4'd4:    egse_dl_rem_cnt_q <= 16'd894;
                4'd5:    egse_dl_rem_cnt_q <= 16'd1341;
                default: egse_dl_rem_cnt_q <= (16'd255 - {8'd0, csr_rs_q_fill}) * {12'd0, csr_rs_interleave};
              endcase
              egse_dl_tm_lfsr_q  <= LFSR_INIT_ALL_ONES;
            end
          end else begin
            egse_dl_tm_lfsr_q <= csr_tm_rand_en ? egse_dl_tm_nxt_sr : egse_dl_tm_lfsr_q;
            if (egse_dl_rem_cnt_q == 16'd1) begin
              egse_dl_sync_q     <= 1'b0;
              egse_dl_rot_mode_q <= 3'd0;
              egse_dl_asm_sr_q   <= 32'd0;
              egse_dl_rem_cnt_q  <= 16'd0;
            end else begin
              egse_dl_rem_cnt_q <= egse_dl_rem_cnt_q - 16'd1;
            end
          end
        end
      end

      ccsds_dl_rs255_223_dec u_egse_rs_dec (
        .clk                      (clk_sys),
        .rst_n                    (rst_sys_n),
        .interleave_depth_i_cfg   (csr_rs_interleave),
        .virtual_fill_q_cfg       (csr_rs_q_fill),
        .s_axis_tvalid            ((!(egse_dl_is_ar4ja || egse_dl_is_turbo)) && egse_rs_in_tvalid),
        .s_axis_tready            (egse_rs_in_ready),
        .s_axis_tdata             (egse_rs_in_tdata),
        .s_axis_tlast             (egse_rs_in_tlast),
        .m_axis_tvalid            (egse_rs_dec_tvalid),
        .m_axis_tready            ((!(egse_dl_is_ar4ja || egse_dl_is_turbo)) && egse_rs_dec_tready),
        .m_axis_tdata             (egse_rs_dec_tdata),
        .m_axis_tlast             (egse_rs_dec_tlast),
        .rs_cw_done_pulse         (egse_rs_done),
        .rs_syndrome_clean_out    (egse_rs_clean),
        .rs_corrected_sym_cnt_out (egse_rs_corr_cnt)
      );

      // Phase 7 Ground EGSE Byte-to-4b-LLR Serializer + AR4JA LDPC(2048,1024) & 16-State Turbo Decoders
      logic        egse_llr_busy_q;
      logic [7:0]  egse_llr_byte_q;
      logic [2:0]  egse_llr_bidx_q;
      logic [13:0] egse_llr_rem_bits_q;
      logic        egse_ar4ja_in_ready, egse_turbo_in_ready;
      logic        egse_ar4ja_out_valid, egse_ar4ja_out_last;
      logic [7:0]  egse_ar4ja_out_data;
      logic        egse_ar4ja_done_u;
      logic [5:0]  egse_ar4ja_iters_u;
      logic        egse_turbo_out_valid, egse_turbo_out_last;
      logic [7:0]  egse_turbo_out_data;
      logic        egse_turbo_done_u;

      logic signed [3:0] egse_llr_val;
      logic              egse_llr_valid;
      logic              egse_llr_last;
      logic              egse_llr_dec_ready;

      assign egse_llr_dec_ready = egse_dl_is_ar4ja ? egse_ar4ja_in_ready : egse_turbo_in_ready;
      assign egse_llr_in_ready  = (!egse_llr_busy_q) && egse_llr_dec_ready;
      assign egse_llr_valid     = egse_llr_busy_q;
      assign egse_llr_val       = egse_llr_byte_q[7 - egse_llr_bidx_q] ? -4'sd7 : 4'sd7;
      assign egse_llr_last      = egse_llr_busy_q && (egse_llr_rem_bits_q == 14'd1);

      always_ff @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
          egse_llr_busy_q     <= 1'b0;
          egse_llr_byte_q     <= 8'd0;
          egse_llr_bidx_q     <= 3'd0;
          egse_llr_rem_bits_q <= 14'd0;
        end else if (!(egse_dl_is_ar4ja || egse_dl_is_turbo)) begin
          egse_llr_busy_q     <= 1'b0;
          egse_llr_rem_bits_q <= 14'd0;
        end else if (!egse_llr_busy_q) begin
          if (egse_rs_in_tvalid && egse_llr_dec_ready) begin
            egse_llr_busy_q <= 1'b1;
            egse_llr_byte_q <= egse_rs_in_tdata;
            egse_llr_bidx_q <= 3'd0;
            if (egse_llr_rem_bits_q == 14'd0) begin
              unique case (csr_fec_mode)
                4'd1:    egse_llr_rem_bits_q <= 14'd2048;
                4'd2:    egse_llr_rem_bits_q <= 14'd3576;
                4'd3:    egse_llr_rem_bits_q <= 14'd5364;
                4'd4:    egse_llr_rem_bits_q <= 14'd7152;
                4'd5:    egse_llr_rem_bits_q <= 14'd10728;
                default: egse_llr_rem_bits_q <= 14'd2048;
              endcase
            end
          end
        end else if (egse_llr_dec_ready) begin
          if ((egse_llr_rem_bits_q == 14'd1) || (egse_llr_bidx_q == 3'd7)) begin
            egse_llr_busy_q <= 1'b0;
          end else begin
            egse_llr_bidx_q <= egse_llr_bidx_q + 3'd1;
          end
          if (egse_llr_rem_bits_q > 14'd0) begin
            egse_llr_rem_bits_q <= egse_llr_rem_bits_q - 14'd1;
          end
        end
      end

      ccsds_dl_ar4ja_ldpc_dec u_egse_ar4ja_dec (
        .clk            (clk_sys),
        .rst_n          (rst_sys_n),
        .max_iter_cfg   (csr_dl_ldpc_max_iter),
        .s_axis_llr     (egse_llr_val),
        .s_axis_tvalid  (egse_dl_is_ar4ja && egse_llr_valid),
        .s_axis_tready  (egse_ar4ja_in_ready),
        .s_axis_tlast   (egse_llr_last),
        .m_axis_tdata   (egse_ar4ja_out_data),
        .m_axis_tvalid  (egse_ar4ja_out_valid),
        .m_axis_tready  (egse_dl_is_ar4ja && egse_rs_dec_tready),
        .m_axis_tlast   (egse_ar4ja_out_last),
        .dec_done_pulse (egse_ar4ja_done_u),
        .dec_fail       (egse_ar4ja_dec_fail_sys),
        .dec_iters_used (egse_ar4ja_iters_u)
      );

      ccsds_dl_turbo_dec u_egse_turbo_dec (
        .clk            (clk_sys),
        .rst_n          (rst_sys_n),
        .rate_cfg       (2'(csr_fec_mode - 4'd2)),
        .max_iter_cfg   (4'd6),
        .s_llr_tdata    (egse_llr_val),
        .s_llr_tvalid   (egse_dl_is_turbo && egse_llr_valid),
        .s_llr_tready   (egse_turbo_in_ready),
        .s_llr_tlast    (egse_llr_last),
        .m_axis_tdata   (egse_turbo_out_data),
        .m_axis_tvalid  (egse_turbo_out_valid),
        .m_axis_tready  (egse_dl_is_turbo && egse_rs_dec_tready),
        .m_axis_tlast   (egse_turbo_out_last),
        .dec_done_pulse (egse_turbo_done_u)
      );

      logic [15:0] egse_proto_extra_hdr;
      logic [15:0] egse_sdls_ovh_bytes;
      logic [3:0]  egse_hdr_strip_cnt_q;
      logic        egse_dl_commit_in_tready;

      assign egse_proto_extra_hdr = (active_proto_mode == PROTO_AOS) ? 16'd2 :
                                    ((active_proto_mode == PROTO_USLP) ? 16'd5 : 16'd0);
      assign egse_sdls_ovh_bytes  = active_sdls_en ? (csr_sdls_gcm_mode ? 16'd22 : 16'd7) : 16'd0;

      ccsds_tm_aos_deframer u_egse_tm_deframer (
        .clk                      (clk_sys),
        .rst_n                    (rst_sys_n),
        .aos_mode_cfg             (active_proto_mode == PROTO_AOS),
        .aos_fhec_en_cfg          (csr_aos_fhec_en),
        .prox1_mode_cfg           (active_proto_mode == PROTO_PROX1),
        .fecf_crc32_cfg           (csr_fecf_crc32 || (active_proto_mode == PROTO_PROX1)),
        .tm_sec_hdr_en_cfg        ((active_proto_mode == PROTO_TM) && csr_obt_sec_hdr_en),
        .ocf_en_cfg               (csr_ocf_en),
        .fecf_en_cfg              (csr_fecf_en),
        .tfdf_byte_len_cfg        ({5'd0, csr_tfdf_len} + egse_sdls_ovh_bytes + egse_proto_extra_hdr),
        .s_axis_tvalid            (egse_dl_is_ar4ja ? egse_ar4ja_out_valid :
                                   egse_dl_is_turbo ? egse_turbo_out_valid : egse_rs_dec_tvalid),
        .s_axis_tready            (egse_rs_dec_tready),
        .s_axis_tdata             (egse_dl_is_ar4ja ? egse_ar4ja_out_data  :
                                   egse_dl_is_turbo ? egse_turbo_out_data  : egse_rs_dec_tdata),
        .s_axis_tlast             (egse_dl_is_ar4ja ? egse_ar4ja_out_last  :
                                   egse_dl_is_turbo ? egse_turbo_out_last  : egse_rs_dec_tlast),
        .m_axis_tfdf_tvalid       (egse_tfdf_tvalid),
        .m_axis_tfdf_tready       (egse_dl_commit_in_tready),
        .m_axis_tfdf_tdata        (egse_tfdf_tdata),
        .m_axis_tfdf_tlast        (egse_tfdf_tlast),
        .rx_tm_hdr_out            (egse_rx_tm_hdr),
        .rx_obt_cuc_timestamp_out (egse_rx_obt),
        .extracted_clcw_out       (egse_rx_clcw),
        .clcw_valid_pulse         (egse_clcw_valid),
        .frame_crc_ok_pulse       (egse_crc_ok),
        .frame_crc_err_pulse      (egse_crc_err)
      );

      always_ff @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
          egse_hdr_strip_cnt_q <= 4'd0;
        end else if (egse_tfdf_tvalid && egse_dl_commit_in_tready) begin
          if (egse_tfdf_tlast) begin
            egse_hdr_strip_cnt_q <= 4'd0;
          end else if (egse_hdr_strip_cnt_q < egse_proto_extra_hdr[3:0]) begin
            egse_hdr_strip_cnt_q <= egse_hdr_strip_cnt_q + 4'd1;
          end
        end
      end

      // Ground EGSE Downlink FECF CRC-16 Store-and-Forward Commit/Rollback FIFO
      logic [0:0]   egse_dl_comm_tkeep_unused;
      ccsds_tuser_t egse_dl_comm_tuser_unused;
      logic [9:0]   egse_dl_comm_cnt_unused;
      logic [9:0]   egse_dl_spec_cnt_unused;
      logic         egse_dl_comm_single_unused;
      logic         egse_dl_comm_double_unused;
      logic         egse_dl_comm_ovf_unused;

      ccsds_cdc_fifo_ecc #(
        .DATA_WIDTH    (8),
        .DEPTH_WORDS   (512),
        .ROLLBACK_MODE (1'b1),
        .WATERMARK_MODE(1'b0)
      ) u_egse_dl_commit_fifo (
        .clk_wr                   (clk_sys),
        .rst_wr_n                 (rst_sys_n),
        .clk_rd                   (clk_sys),
        .rst_rd_n                 (rst_sys_n),
        .cut_through_en           (~csr_fecf_en),
        .watermark_words          (10'd0),
        .frame_commit_pulse       (egse_crc_ok),
        .frame_rollback_pulse     (egse_crc_err),
        .seu_inject_en            (1'b0),
        .seu_inject_addr          (9'd0),
        .seu_inject_bit           (6'd0),
        .s_axis_tdata             (egse_tfdf_tdata),
        .s_axis_tkeep             (1'b1),
        .s_axis_tvalid            (egse_tfdf_tvalid && (egse_hdr_strip_cnt_q >= egse_proto_extra_hdr[3:0])),
        .s_axis_tready            (egse_dl_commit_in_tready),
        .s_axis_tlast             (egse_tfdf_tlast),
        .s_axis_tuser             ('0),
        .m_axis_tdata             (egse_dl_sdls_in_tdata),
        .m_axis_tkeep             (egse_dl_comm_tkeep_unused),
        .m_axis_tvalid            (egse_dl_sdls_in_tvalid),
        .m_axis_tready            (egse_dl_sdls_in_tready),
        .m_axis_tlast             (egse_dl_sdls_in_tlast),
        .m_axis_tuser             (egse_dl_comm_tuser_unused),
        .committed_count          (egse_dl_comm_cnt_unused),
        .speculative_count        (egse_dl_spec_cnt_unused),
        .ecc_single_err_corrected (egse_dl_comm_single_unused),
        .ecc_double_err_uncorr    (egse_dl_comm_double_unused),
        .rollback_overflow_err    (egse_dl_comm_ovf_unused)
      );
      assign egse_dl_tfdf_tdata     = sdls_rx_tdata;
      assign egse_dl_tfdf_tvalid    = sdls_rx_tvalid;
      assign egse_dl_tfdf_tlast     = sdls_rx_tlast;
      assign egse_rx_clcw_valid     = egse_clcw_valid;
      assign egse_rx_clcw_word      = egse_rx_clcw;
      assign egse_dl_crc_err        = egse_crc_err;
      assign egse_debug_word_sys    = {egse_vc_vs_q[5], egse_vc_nnr_q[5], egse_vc_vs_q[6], egse_vc_nnr_q[6]};
      assign egse_rs_corr_cnt_sys   = egse_rs_corr_cnt;
    end else begin : g_no_ground_egse_endpoints
      assign egse_ul_sdls_in_tvalid  = 1'b0;
      assign egse_ul_sdls_in_tdata   = 8'd0;
      assign egse_ul_sdls_in_tlast   = 1'b0;
      assign egse_ul_sdls_out_tready = 1'b0;
      assign egse_dl_sdls_in_tvalid  = 1'b0;
      assign egse_dl_sdls_in_tdata   = 8'd0;
      assign egse_dl_sdls_in_tlast   = 1'b0;
      assign egse_dl_tfdf_tdata      = 8'd0;
      assign egse_dl_tfdf_tvalid     = 1'b0;
      assign egse_dl_tfdf_tlast      = 1'b0;
      assign egse_ul_tx_tvalid       = 1'b0;
      assign egse_ul_tx_tdata        = 8'd0;
      assign egse_ul_tx_tlast        = 1'b0;
      assign egse_pkt_in_tready      = 1'b0;
      assign egse_rx_clcw_valid      = 1'b0;
      assign egse_rx_clcw_word       = '0;
      assign egse_dl_crc_err         = 1'b0;
      assign egse_debug_word_sys     = 32'd0;
      assign egse_rs_corr_cnt_sys    = 16'd0;
      assign egse_ar4ja_dec_fail_sys = 1'b0;
      assign egse_fop1_state_sys     = 2'd0;
      assign egse_fop1_sent_q_cnt_sys = 8'd0;
    end
  endgenerate

endmodule
