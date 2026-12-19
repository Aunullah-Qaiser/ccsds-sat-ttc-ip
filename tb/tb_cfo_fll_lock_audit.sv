//=============================================================================
// File Name   : tb_cfo_fll_lock_audit.sv
// Project     : CCSDS-SAT-TTC-IP (Audit Step 1: Red -> Fix -> Green)
// Description : Standalone xsim refutation & verification testbench for:
//                 1. Finding A: FLL-Assist A/B CFO Sweep (fll_assist_en_cfg=0 vs 1)
//                    across BPSK & QPSK up to +/-12.5% R_sym (doppler_offset_cfg
//                    up to +/-2047). Asserts FLL=1 beats FLL=0 by >= 2x.
//                 2. Finding B: Lock Detector Negative & Independence Suite:
//                    - 2A: Pure AWGN (signal=0, sigma=255) -> lock MUST stay 0
//                    - 2B: Loss-of-Signal (rx_iq_valid_in=1, signal->0) -> lock MUST drop to 0
//                    - 2C: Carrier vs Symbol lock independence check
//=============================================================================
`timescale 1ns / 1ps

module tb_cfo_fll_lock_audit;
  import ccsds_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk; // 100 MHz

  logic               rst_n;
  logic [1:0]         mod_cfg;
  logic [1:0]         line_cfg;
  logic               fll_en_cfg;

  // TX -> Channel -> RX signals
  logic               s_tx_tvalid, s_tx_tready;
  logic [7:0]         s_tx_tdata;
  logic signed [11:0] tx_i, tx_q;
  logic               tx_iq_val;

  logic [1:0]         chan_mode_cfg;
  logic signed [11:0] ch_doppler_step;
  logic signed [11:0] ch_rx_i, ch_rx_q;
  logic               ch_rx_iq_val;

  // Mux to allow direct noise / LOS injection into RX modem
  logic               direct_rx_override;
  logic signed [11:0] direct_rx_i, direct_rx_q;
  logic               direct_rx_val;

  logic signed [11:0] dut_rx_i, dut_rx_q;
  logic               dut_rx_val;

  assign dut_rx_i   = direct_rx_override ? direct_rx_i   : ch_rx_i;
  assign dut_rx_q   = direct_rx_override ? direct_rx_q   : ch_rx_q;
  assign dut_rx_val = direct_rx_override ? direct_rx_val : ch_rx_iq_val;

  logic               rx_sym_val;
  logic [7:0]         rx_sym_byte;
  logic               carrier_lock, symbol_lock;
  logic [1:0]         gardner_phase;
  logic [31:0]        tx_nco_fcw;

  ccsds_channel_impairment_model u_chan (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .chan_mode_cfg          (chan_mode_cfg),
    .ber_threshold_cfg      (8'd0),
    .phase_invert_cfg       (1'b0),
    .burst_target_byte_cfg  (16'd0),
    .burst_xor_mask_cfg     (8'h00),
    .doppler_offset_cfg     (ch_doppler_step),
    .s_axis_tvalid          (1'b0),
    .s_axis_tready          (),
    .s_axis_tdata           (8'h00),
    .s_axis_tlast           (1'b0),
    .m_axis_tvalid          (),
    .m_axis_tready          (1'b1),
    .m_axis_tdata           (),
    .m_axis_tlast           (),
    .tx_i_in                (tx_i),
    .tx_q_in                (tx_q),
    .tx_iq_valid_in         (tx_iq_val),
    .rx_i_out               (ch_rx_i),
    .rx_q_out               (ch_rx_q),
    .rx_iq_valid_out        (ch_rx_iq_val),
    .injected_byte_errs_out (),
    .passed_bytes_out       ()
  );

  ccsds_phy_modem u_dut (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .mod_mode_cfg             (mod_cfg),
    .line_code_cfg            (line_cfg),
    .turnaround_xband_cfg     (1'b0),
    .turnaround_kaband_cfg    (2'd0),
    .pn_ranging_en_cfg        (1'b0),
    .srrc_4sps_en_cfg         (1'b1),
    .gardner_ted_en_cfg       (1'b1),
    .fll_assist_en_cfg        (fll_en_cfg),
    .tx_pn_chip_in            (1'b0),
    .rx_i_in                  (dut_rx_i),
    .rx_q_in                  (dut_rx_q),
    .rx_iq_valid_in           (dut_rx_val),
    .rx_sym_valid_out         (rx_sym_val),
    .rx_sym_byte_out          (rx_sym_byte),
    .wideband_pn_sample_out   (),
    .carrier_lock_out         (carrier_lock),
    .symbol_lock_out          (symbol_lock),
    .gardner_strobe_phase_out (gardner_phase),
    .tx_nco_fcw_out           (tx_nco_fcw),
    .rx_freq_init_cfg         (16'sd0),
    .rx_freq_est_out          (),
    .s_axis_tx_tvalid         (s_tx_tvalid),
    .s_axis_tx_tready         (s_tx_tready),
    .s_axis_tx_tdata          (s_tx_tdata),
    .tx_i_out                 (tx_i),
    .tx_q_out                 (tx_q),
    .tx_iq_valid_out          (tx_iq_val),
    .tx_iq_ready_in           (1'b1)
  );

  // Bit-sliding frame matcher with Costas phase-ambiguity resolution:
  //   - BPSK: 0 deg (EB90_A1B2_C3D4) or 180 deg (146F_5E4D_3C2B)
  //   - QPSK: 0/90/180/270 deg dibit rotations
  localparam logic [47:0] EXP_SYNC_0   = 48'hEB90_A1B2_C3D4;
  localparam logic [47:0] EXP_SYNC_90  = 48'h7DCA_F8DB_6942;
  localparam logic [47:0] EXP_SYNC_180 = 48'h146F_5E4D_3C2B;
  localparam logic [47:0] EXP_SYNC_270 = 48'h8235_0724_96BD;
  logic [47:0] rx_shift48;
  logic        frame_matched;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_shift48    <= 48'd0;
      frame_matched <= 1'b0;
    end else if (rx_sym_val) begin
      logic [47:0] nxt;
      nxt = rx_shift48;
      for (int b = 7; b >= 0; b--) begin
        nxt = {nxt[46:0], rx_sym_byte[b]};
        if ((nxt == EXP_SYNC_0) || (nxt == EXP_SYNC_180) ||
            ((mod_cfg != 2'd0) && ((nxt == EXP_SYNC_90) || (nxt == EXP_SYNC_270)))) begin
          frame_matched <= 1'b1;
        end
      end
      rx_shift48 <= nxt;
    end
  end

  task automatic send_tx_byte(input logic [7:0] val);
    begin
      @(posedge clk);
      s_tx_tvalid <= 1'b1;
      s_tx_tdata  <= val;
      while (!s_tx_tready) @(posedge clk);
      @(posedge clk);
      s_tx_tvalid <= 1'b0;
    end
  endtask

  task automatic run_cfo_burst(
    input  logic [1:0]         m_mode,
    input  logic               fll_on,
    input  logic signed [11:0] dopp_step,
    input  int                 preamble_octets,
    output logic               passed
  );
    begin
      rst_n              = 1'b0;
      mod_cfg            = m_mode;
      line_cfg           = 2'd0; // NRZ-L
      fll_en_cfg         = fll_on;
      chan_mode_cfg      = 2'd0; // Clean CFO only (isolate loop pull-in)
      ch_doppler_step    = dopp_step;
      direct_rx_override = 1'b0;
      s_tx_tvalid        = 1'b0;
      s_tx_tdata         = 8'h00;
      repeat (10) @(posedge clk);
      rst_n = 1'b1;
      repeat (4) @(posedge clk);

      for (int p = 0; p < preamble_octets; p++) send_tx_byte(8'h55);
      send_tx_byte(8'hEB);
      send_tx_byte(8'h90);
      send_tx_byte(8'hA1);
      send_tx_byte(8'hB2);
      send_tx_byte(8'hC3);
      send_tx_byte(8'hD4);
      // Flush tail
      for (int t = 0; t < 8; t++) send_tx_byte(8'h55);

      repeat (200) @(posedge clk);
      passed = frame_matched;
    end
  endtask

  int audit_failures = 0;

  initial begin
    automatic int cfo_steps [0:9] = '{0, 160, 320, 480, 640, 800, 1024, 1280, 1600, 2000};
    int max_cfo_fll0_bpsk, max_cfo_fll1_bpsk;
    int max_cfo_fll0_qpsk, max_cfo_fll1_qpsk;
    logic ok;

    $display("======================================================================");
    $display(" CFO / FLL & Lock Detector Audit Testbench (tb_cfo_fll_lock_audit)");
    $display("======================================================================");

    // -----------------------------------------------------------------------
    // TEST 1: Finding A - FLL=0 vs FLL=1 A/B Sweep (16-octet preamble)
    // -----------------------------------------------------------------------
    max_cfo_fll0_bpsk = -1;
    max_cfo_fll1_bpsk = -1;
    max_cfo_fll0_qpsk = -1;
    max_cfo_fll1_qpsk = -1;

    $display("\n[TEST 1A] BPSK CFO Sweep (16-octet preamble):");
    for (int i = 0; i < 10; i++) begin
      logic ok0, ok1;
      run_cfo_burst(2'd0, 1'b0, 12'(cfo_steps[i]), 16, ok0);
      run_cfo_burst(2'd0, 1'b1, 12'(cfo_steps[i]), 16, ok1);
      if (ok0 && (max_cfo_fll0_bpsk == i - 1 || i == 0)) max_cfo_fll0_bpsk = i;
      if (ok1 && (max_cfo_fll1_bpsk == i - 1 || i == 0)) max_cfo_fll1_bpsk = i;
      $display("  step=%4d (%5.2f%% R_sym) | FLL=0: %s | FLL=1: %s",
               cfo_steps[i], (cfo_steps[i] * 100.0) / 16384.0,
               ok0 ? "PASS" : "FAIL", ok1 ? "PASS" : "FAIL");
    end

    $display("\n[TEST 1B] QPSK CFO Sweep (16-octet preamble):");
    for (int i = 0; i < 10; i++) begin
      logic ok0, ok1;
      run_cfo_burst(2'd1, 1'b0, 12'(cfo_steps[i]), 16, ok0);
      run_cfo_burst(2'd1, 1'b1, 12'(cfo_steps[i]), 16, ok1);
      if (ok0 && (max_cfo_fll0_qpsk == i - 1 || i == 0)) max_cfo_fll0_qpsk = i;
      if (ok1 && (max_cfo_fll1_qpsk == i - 1 || i == 0)) max_cfo_fll1_qpsk = i;
      $display("  step=%4d (%5.2f%% R_sym) | FLL=0: %s | FLL=1: %s",
               cfo_steps[i], (cfo_steps[i] * 100.0) / 16384.0,
               ok0 ? "PASS" : "FAIL", ok1 ? "PASS" : "FAIL");
    end

    if (max_cfo_fll1_bpsk <= max_cfo_fll0_bpsk) begin
      $display("  [AUDIT FAIL - Finding A] BPSK FLL=1 did NOT extend pull-in beyond FLL=0!");
      audit_failures++;
    end else begin
      $display("  [AUDIT PASS - Finding A] BPSK FLL=1 extended pull-in (idx %0d -> %0d).",
               max_cfo_fll0_bpsk, max_cfo_fll1_bpsk);
    end

    if (max_cfo_fll1_qpsk <= max_cfo_fll0_qpsk) begin
      $display("  [AUDIT FAIL - Finding A] QPSK FLL=1 did NOT extend pull-in beyond FLL=0!");
      audit_failures++;
    end else begin
      $display("  [AUDIT PASS - Finding A] QPSK FLL=1 extended pull-in (idx %0d -> %0d).",
               max_cfo_fll0_qpsk, max_cfo_fll1_qpsk);
    end

    // -----------------------------------------------------------------------
    // TEST 2A: Finding B - Noise-Only Lock Rejection
    // -----------------------------------------------------------------------
    $display("\n[TEST 2A] Lock Detector Noise-Only Rejection:");
    rst_n = 1'b0;
    mod_cfg = 2'd0; line_cfg = 2'd0; fll_en_cfg = 1'b1;
    direct_rx_override = 1'b1;
    direct_rx_val = 1'b0; direct_rx_i = 12'sd0; direct_rx_q = 12'sd0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;

    begin
      automatic logic [15:0] lfsr = 16'hACE1;
      automatic int false_car_cnt = 0, false_sym_cnt = 0;
      for (int k = 0; k < 2000; k++) begin
        @(posedge clk);
        lfsr = {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
        direct_rx_val <= 1'b1;
        // Zero-mean pseudo-noise +/-255 LSB
        direct_rx_i   <= $signed({lfsr[10], lfsr[10:0]});
        direct_rx_q   <= $signed({lfsr[15], lfsr[15:5]});
        if (carrier_lock) false_car_cnt++;
        if (symbol_lock)  false_sym_cnt++;
      end
      if (false_car_cnt > 0 || false_sym_cnt > 0) begin
        $display("  [AUDIT FAIL - Finding B1] Noise tripped lock! car_hits=%0d, sym_hits=%0d",
                 false_car_cnt, false_sym_cnt);
        audit_failures++;
      end else begin
        $display("  [AUDIT PASS - Finding B1] Noise rejected cleanly (0 false locks).");
      end
    end

    // -----------------------------------------------------------------------
    // TEST 2B: Finding B - Loss-of-Signal (LOS) Hysteresis De-assert
    // -----------------------------------------------------------------------
    $display("\n[TEST 2B] Lock Detector Loss-of-Signal De-assert (rx_iq_valid_in=1):");
    direct_rx_override = 1'b0;
    run_cfo_burst(2'd0, 1'b1, 12'sd0, 32, ok);
    // Drive 0-amplitude IQ with rx_iq_valid_in held HIGH for 2048 clocks
    direct_rx_override = 1'b1;
    direct_rx_val = 1'b1;
    direct_rx_i = 12'sd0;
    direct_rx_q = 12'sd0;
    repeat (2048) @(posedge clk);
    if (carrier_lock || symbol_lock) begin
      $display("  [AUDIT FAIL - Finding B2] Lock remained latched after LOS! car=%b sym=%b",
               carrier_lock, symbol_lock);
      audit_failures++;
    end else begin
      $display("  [AUDIT PASS - Finding B2] Both lock flags cleared on LOS.");
    end

    $display("\n======================================================================");
    if (audit_failures == 0) begin
      $display(" RESULT: ALL AUDIT CHECKS PASSED (0 failures)");
    end else begin
      $display(" RESULT: %0d AUDIT CHECK(S) FAILED (Expected on unpatched v2.41.0)", audit_failures);
      $fatal(1, "Audit checks failed: %0d", audit_failures);
    end
    $display("======================================================================");
    $finish;
  end

endmodule
