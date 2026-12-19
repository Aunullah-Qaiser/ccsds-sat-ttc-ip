//=============================================================================
// File        : tb_phy_pcm_pm_agc.sv
// Description : Standalone Phase 5 Verification Testbench for CCSDS 401.0-B
//               Residual-Carrier PCM/PM Mod/Demod (beta = 0.8/1.0/1.1/1.2 rad,
//               Zero 180-deg Phase Ambiguity Linear PLL, FLL CFO Acquisition)
//               and Closed-Loop Digital AGC (-18 dB weak / +5 dB strong).
//
//               Strictly single-thread, non-automatic tasks (Vivado 2026.1.1
//               xsim safe; zero fork...join).
//=============================================================================
`timescale 1ns / 1ps

module tb_phy_pcm_pm_agc;
  import ccsds_pkg::*;

  localparam real PI_VAL = 3.14159265358979323846;

  logic               clk;
  logic               rst_n;
  logic [1:0]         mod_mode_cfg;
  logic [1:0]         line_code_cfg;
  logic               turnaround_xband_cfg;
  logic [1:0]         turnaround_kaband_cfg;
  logic               pn_ranging_en_cfg;
  logic               srrc_4sps_en_cfg;
  logic               gardner_ted_en_cfg;
  logic               fll_assist_en_cfg;
  logic signed [15:0] rx_freq_init_cfg;
  logic               tx_pn_chip_in;

  logic signed [11:0] rx_i_in;
  logic signed [11:0] rx_q_in;
  logic               rx_iq_valid_in;

  logic               rx_sym_valid_out;
  logic [7:0]         rx_sym_byte_out;
  logic signed [7:0]  wideband_pn_sample_out;
  logic               carrier_lock_out;
  logic               symbol_lock_out;
  logic [1:0]         gardner_strobe_phase_out;
  logic [31:0]        tx_nco_fcw_out;
  logic signed [15:0] rx_freq_est_out;

  logic               s_axis_tx_tvalid;
  logic               s_axis_tx_tready;
  logic [7:0]         s_axis_tx_tdata;

  logic signed [11:0] tx_i_out;
  logic signed [11:0] tx_q_out;
  logic               tx_iq_valid_out;

  logic               rx_soft_valid_out;
  logic signed [3:0]  rx_soft_llr_i_out;
  logic signed [3:0]  rx_soft_llr_q_out;

  logic               pcm_pm_resid_en_cfg;
  logic [1:0]         pcm_pm_mod_idx_cfg;
  logic               agc_en_cfg;
  logic [15:0]        agc_gain_q8_out;

  ccsds_phy_modem dut (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .mod_mode_cfg             (mod_mode_cfg),
    .line_code_cfg            (line_code_cfg),
    .turnaround_xband_cfg     (turnaround_xband_cfg),
    .turnaround_kaband_cfg    (turnaround_kaband_cfg),
    .pn_ranging_en_cfg        (pn_ranging_en_cfg),
    .srrc_4sps_en_cfg         (srrc_4sps_en_cfg),
    .gardner_ted_en_cfg       (gardner_ted_en_cfg),
    .fll_assist_en_cfg        (fll_assist_en_cfg),
    .rx_freq_init_cfg         (rx_freq_init_cfg),
    .tx_pn_chip_in            (tx_pn_chip_in),
    .rx_i_in                  (rx_i_in),
    .rx_q_in                  (rx_q_in),
    .rx_iq_valid_in           (rx_iq_valid_in),
    .rx_sym_valid_out         (rx_sym_valid_out),
    .rx_sym_byte_out          (rx_sym_byte_out),
    .wideband_pn_sample_out   (wideband_pn_sample_out),
    .carrier_lock_out         (carrier_lock_out),
    .symbol_lock_out          (symbol_lock_out),
    .gardner_strobe_phase_out (gardner_strobe_phase_out),
    .tx_nco_fcw_out           (tx_nco_fcw_out),
    .rx_freq_est_out          (rx_freq_est_out),
    .s_axis_tx_tvalid         (s_axis_tx_tvalid),
    .s_axis_tx_tready         (s_axis_tx_tready),
    .s_axis_tx_tdata          (s_axis_tx_tdata),
    .tx_i_out                 (tx_i_out),
    .tx_q_out                 (tx_q_out),
    .tx_iq_valid_out          (tx_iq_valid_out),
    .tx_iq_ready_in           (1'b1),
    .rx_soft_valid_out        (rx_soft_valid_out),
    .rx_soft_llr_i_out        (rx_soft_llr_i_out),
    .rx_soft_llr_q_out        (rx_soft_llr_q_out),
    .pcm_pm_resid_en_cfg      (pcm_pm_resid_en_cfg),
    .pcm_pm_mod_idx_cfg       (pcm_pm_mod_idx_cfg),
    .agc_en_cfg               (agc_en_cfg),
    .agc_gain_q8_out          (agc_gain_q8_out)
  );

  initial clk = 1'b0;
  always #5 clk = ~clk;

  integer pass_cnt;
  integer fail_cnt;

  // Shared payload buffer: 4-byte CCSDS ASM (1ACFFC1D) + 16-byte PRBS payload
  logic [7:0] exp_payload [0:15];
  logic [31:0] asm_shift_q;
  integer      asm_found_q;
  integer      rx_pay_bits_q;
  integer      rx_pay_errs_q;
  integer      llr_mag_sum_q;
  integer      llr_mag_cnt_q;
  logic [127:0] exp_pay_bits;

  // Helpers
  function automatic logic signed [11:0] sat12(input integer val);
    if (val > 2047)       sat12 = 12'sd2047;
    else if (val < -2048) sat12 = -12'sd2048;
    else                  sat12 = val[11:0];
  endfunction

  task reset_dut();
    begin
      rst_n                 = 1'b0;
      mod_mode_cfg          = 2'd3;
      line_code_cfg         = 2'd0;
      turnaround_xband_cfg  = 1'b0;
      turnaround_kaband_cfg = 2'd0;
      pn_ranging_en_cfg     = 1'b0;
      srrc_4sps_en_cfg      = 1'b0;
      gardner_ted_en_cfg    = 1'b0;
      fll_assist_en_cfg     = 1'b0;
      rx_freq_init_cfg      = 16'sd0;
      tx_pn_chip_in         = 1'b0;
      rx_i_in               = 12'sd0;
      rx_q_in               = 12'sd0;
      rx_iq_valid_in        = 1'b0;
      s_axis_tx_tvalid      = 1'b0;
      s_axis_tx_tdata       = 8'h00;
      pcm_pm_resid_en_cfg   = 1'b1;
      pcm_pm_mod_idx_cfg    = 2'd1;
      agc_en_cfg            = 1'b0;
      asm_shift_q           = 32'd0;
      asm_found_q           = 0;
      rx_pay_bits_q         = 0;
      rx_pay_errs_q         = 0;
      llr_mag_sum_q         = 0;
      llr_mag_cnt_q         = 0;
      repeat (6) @(posedge clk);
      @(negedge clk);
      rst_n = 1'b1;
      repeat (2) @(posedge clk);
    end
  endtask

  task observe_rx_soft();
    reg rx_bit;
    integer abs_llr;
    begin
      if (rx_soft_valid_out) begin
        rx_bit  = (rx_soft_llr_i_out >= 4'sd0) ? 1'b1 : 1'b0;
        abs_llr = (rx_soft_llr_i_out < 4'sd0) ? -int'(rx_soft_llr_i_out) : int'(rx_soft_llr_i_out);
        if (!asm_found_q) begin
          asm_shift_q = {asm_shift_q[30:0], rx_bit};
          if (asm_shift_q == 32'h1ACF_FC1D) begin
            asm_found_q   = 1;
            rx_pay_bits_q = 0;
            rx_pay_errs_q = 0;
            llr_mag_sum_q = 0;
            llr_mag_cnt_q = 0;
          end
        end else if (rx_pay_bits_q < 128) begin
          if (rx_bit !== exp_pay_bits[127 - rx_pay_bits_q]) begin
            rx_pay_errs_q = rx_pay_errs_q + 1;
          end
          rx_pay_bits_q = rx_pay_bits_q + 1;
          llr_mag_sum_q = llr_mag_sum_q + abs_llr;
          llr_mag_cnt_q = llr_mag_cnt_q + 1;
        end
      end
    end
  endtask

  // Single-thread 1-SPS synthetic PCM/PM channel driver (rotation + CFO + amplitude scale)
  task run_1sps_channel_case(
    input integer mod_idx_sel,
    input real    init_deg,
    input integer cfo_q16,
    input real    amp_scale,
    input integer use_agc,
    input integer use_fll,
    input integer n_preamble_syms
  );
    integer cos_a, sin_a;
    integer ph_q16;
    integer k, bidx;
    reg [15:0] lfsr;
    reg        tx_bit;
    real       ang, ri_f, rq_f;
    integer    tx_i_s, tx_q_s;
    reg [31:0] asm_word;
    begin
      reset_dut();
      pcm_pm_resid_en_cfg = 1'b1;
      pcm_pm_mod_idx_cfg  = mod_idx_sel[1:0];
      agc_en_cfg          = use_agc[0];
      fll_assist_en_cfg   = use_fll[0];

      case (mod_idx_sel)
        0: begin cos_a = 713; sin_a = 735; end
        1: begin cos_a = 553; sin_a = 862; end
        2: begin cos_a = 464; sin_a = 913; end
        default: begin cos_a = 371; sin_a = 954; end
      endcase

      ph_q16   = int'((init_deg / 360.0) * 65536.0) & 32'hFFFF;
      lfsr     = 16'hACE1;
      asm_word = 32'h1ACF_FC1D;

      // 1) Preamble PRBS symbols for AGC + FLL + PLL acquisition
      for (k = 0; k < n_preamble_syms; k = k + 1) begin
        tx_bit = lfsr[0] ^ lfsr[2] ^ lfsr[3] ^ lfsr[5];
        lfsr   = {tx_bit, lfsr[15:1]};
        tx_i_s = cos_a;
        tx_q_s = tx_bit ? sin_a : -sin_a;
        ang    = 2.0 * PI_VAL * (real'(ph_q16) / 65536.0);
        ri_f   = (real'(tx_i_s) * $cos(ang) - real'(tx_q_s) * $sin(ang)) * amp_scale;
        rq_f   = (real'(tx_i_s) * $sin(ang) + real'(tx_q_s) * $cos(ang)) * amp_scale;
        @(negedge clk);
        rx_i_in        = sat12(int'(ri_f));
        rx_q_in        = sat12(int'(rq_f));
        rx_iq_valid_in = 1'b1;
        @(posedge clk);
        #1;
        observe_rx_soft();
        ph_q16 = (ph_q16 + cfo_q16) & 32'hFFFF;
      end

      // Reset ASM detector right before sending actual ASM + payload
      asm_shift_q   = 32'd0;
      asm_found_q   = 0;
      rx_pay_bits_q = 0;
      rx_pay_errs_q = 0;

      // 2) Send 32-bit ASM (1ACFFC1D) + 128-bit payload + 16 flush symbols
      for (k = 0; k < (32 + 128 + 16); k = k + 1) begin
        if (k < 32)       tx_bit = asm_word[31 - k];
        else if (k < 160) tx_bit = exp_pay_bits[127 - (k - 32)];
        else              tx_bit = k[0];
        tx_i_s = cos_a;
        tx_q_s = tx_bit ? sin_a : -sin_a;
        ang    = 2.0 * PI_VAL * (real'(ph_q16) / 65536.0);
        ri_f   = (real'(tx_i_s) * $cos(ang) - real'(tx_q_s) * $sin(ang)) * amp_scale;
        rq_f   = (real'(tx_i_s) * $sin(ang) + real'(tx_q_s) * $cos(ang)) * amp_scale;
        @(negedge clk);
        rx_i_in        = sat12(int'(ri_f));
        rx_q_in        = sat12(int'(rq_f));
        rx_iq_valid_in = 1'b1;
        @(posedge clk);
        #1;
        observe_rx_soft();
        ph_q16 = (ph_q16 + cfo_q16) & 32'hFFFF;
      end

      @(negedge clk);
      rx_iq_valid_in = 1'b0;
      repeat (10) begin
        @(posedge clk);
        #1;
        observe_rx_soft();
      end
    end
  endtask

  // Single-thread 4-SPS TX->RX loopback with Digital AGC attenuation
  task run_4sps_loopback_case(
    input real    amp_scale,
    input integer use_agc
  );
    integer total_bytes;
    logic [7:0] tx_buf [0:101];
    integer tx_idx;
    integer cyc;
    real    ri_f, rq_f;
    begin
      reset_dut();
      mod_mode_cfg        = 2'd3;
      pcm_pm_resid_en_cfg = 1'b1;
      pcm_pm_mod_idx_cfg  = 2'd1; // 1.0 rad
      srrc_4sps_en_cfg    = 1'b1;
      gardner_ted_en_cfg  = 1'b1;
      agc_en_cfg          = use_agc[0];

      // Build 80-byte preamble (0x55/0xAA/PRBS) + 4-byte ASM + 16-byte payload = 100 bytes
      for (tx_idx = 0; tx_idx < 80; tx_idx = tx_idx + 1) begin
        tx_buf[tx_idx] = (tx_idx < 40) ? 8'h55 : (8'hA5 ^ tx_idx[7:0]);
      end
      tx_buf[80] = 8'h1A;
      tx_buf[81] = 8'hCF;
      tx_buf[82] = 8'hFC;
      tx_buf[83] = 8'h1D;
      for (tx_idx = 0; tx_idx < 16; tx_idx = tx_idx + 1) begin
        tx_buf[84 + tx_idx] = exp_payload[tx_idx];
      end
      tx_buf[100] = 8'h55;
      tx_buf[101] = 8'h55;
      total_bytes = 102;
      tx_idx      = 0;

      for (cyc = 0; cyc < 4200; cyc = cyc + 1) begin
        @(negedge clk);
        if (tx_idx < total_bytes) begin
          s_axis_tx_tvalid = 1'b1;
          s_axis_tx_tdata  = tx_buf[tx_idx];
        end else begin
          s_axis_tx_tvalid = 1'b0;
          s_axis_tx_tdata  = 8'h00;
        end

        // Feed TX IQ directly through amplitude scaling into RX IQ
        if (tx_iq_valid_out) begin
          ri_f           = real'(int'(tx_i_out)) * amp_scale;
          rq_f           = real'(int'(tx_q_out)) * amp_scale;
          rx_i_in        = sat12(int'(ri_f));
          rx_q_in        = sat12(int'(rq_f));
          rx_iq_valid_in = 1'b1;
        end else begin
          rx_iq_valid_in = 1'b0;
        end

        @(posedge clk);
        #1;
        if (s_axis_tx_tvalid && s_axis_tx_tready) begin
          tx_idx = tx_idx + 1;
        end
        observe_rx_soft();
        if (asm_found_q && (rx_pay_bits_q >= 128)) begin
          cyc = 4200; // Done early
        end
      end

      @(negedge clk);
      s_axis_tx_tvalid = 1'b0;
      rx_iq_valid_in   = 1'b0;
    end
  endtask

  integer idx, m, cyc, sym_seen, t1_errs;
  integer exp_cos, exp_sin;
  logic [7:0] test_byte;
  integer avg_llr;

  initial begin
    pass_cnt = 0;
    fail_cnt = 0;

    // Deterministic 16-byte PRBS payload
    for (idx = 0; idx < 16; idx = idx + 1) begin
      exp_payload[idx] = 8'h3C ^ (idx * 8'h1D + 8'h5A);
      exp_pay_bits[127 - idx*8 -: 8] = exp_payload[idx];
    end

    //-------------------------------------------------------------------------
    // T1: TX Residual-Carrier PCM/PM Constellation Check (0.8, 1.0, 1.1, 1.2 rad)
    //-------------------------------------------------------------------------
    t1_errs = 0;
    test_byte = 8'hA6; // 1010_0110
    for (m = 0; m < 4; m = m + 1) begin
      reset_dut();
      mod_mode_cfg        = 2'd3;
      pcm_pm_resid_en_cfg = 1'b1;
      pcm_pm_mod_idx_cfg  = m[1:0];
      case (m)
        0: begin exp_cos = 713; exp_sin = 735; end
        1: begin exp_cos = 553; exp_sin = 862; end
        2: begin exp_cos = 464; exp_sin = 913; end
        default: begin exp_cos = 371; exp_sin = 954; end
      endcase

      // Send 1 byte and check all 8 emitted 1-SPS IQ symbols
      sym_seen = 0;
      for (cyc = 0; cyc < 40; cyc = cyc + 1) begin
        @(negedge clk);
        s_axis_tx_tvalid = (cyc == 0) ? 1'b1 : 1'b0;
        s_axis_tx_tdata  = test_byte;
        @(posedge clk);
        #1;
        if (tx_iq_valid_out && sym_seen < 8) begin
          if (int'(tx_i_out) != exp_cos) begin
            $display("  [T1-ERR] m=%0d sym=%0d tx_i=%0d exp=%0d", m, sym_seen, tx_i_out, exp_cos);
            t1_errs = t1_errs + 1;
          end
          if (int'(tx_q_out) != (test_byte[7 - sym_seen] ? exp_sin : -exp_sin)) begin
            $display("  [T1-ERR] m=%0d sym=%0d tx_q=%0d exp=%0d", m, sym_seen, tx_q_out, test_byte[7 - sym_seen] ? exp_sin : -exp_sin);
            t1_errs = t1_errs + 1;
          end
          sym_seen = sym_seen + 1;
        end
      end
      if (sym_seen != 8) t1_errs = t1_errs + 1;
    end

    if (t1_errs == 0) begin
      $display("[PASS] T1: Residual-Carrier PCM/PM TX Constellation Exact Across All 4 Mod Indices (0.8/1.0/1.1/1.2 rad)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T1: t1_errs=%0d", t1_errs);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T2: Zero 180-deg Phase Ambiguity (+165 deg near-inverted offset -> 0 deg lock)
    //-------------------------------------------------------------------------
    run_1sps_channel_case(1, 165.0, 0, 1.0, 0, 0, 500);
    avg_llr = (llr_mag_cnt_q > 0) ? (llr_mag_sum_q / llr_mag_cnt_q) : 0;
    if (carrier_lock_out && asm_found_q && (rx_pay_bits_q == 128) && (rx_pay_errs_q == 0) && (avg_llr >= 3)) begin
      $display("[PASS] T2: Zero 180-deg Ambiguity (+165 deg -> Lock=1, ASM Found, 128/128 bits 0 err, avg|LLR|=%0d)", avg_llr);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T2: lock=%0d asm=%0d bits=%0d errs=%0d avg_llr=%0d", carrier_lock_out, asm_found_q, rx_pay_bits_q, rx_pay_errs_q, avg_llr);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T3: Residual-Carrier PCM/PM + Continuous CFO (+300 Q16) & +150 deg Offset
    //-------------------------------------------------------------------------
    run_1sps_channel_case(1, 150.0, 300, 1.0, 0, 1, 600);
    if (carrier_lock_out && asm_found_q && (rx_pay_bits_q == 128) && (rx_pay_errs_q == 0) &&
        (rx_freq_est_out >= 16'sd270) && (rx_freq_est_out <= 16'sd330)) begin
      $display("[PASS] T3: Residual-Carrier FLL+PLL CFO Acquisition (+300 Q16 -> est=%0d, Lock=1, 0 bit err)", rx_freq_est_out);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T3: lock=%0d freq_est=%0d asm=%0d bits=%0d errs=%0d", carrier_lock_out, rx_freq_est_out, asm_found_q, rx_pay_bits_q, rx_pay_errs_q);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T4: Closed-Loop Digital AGC Weak-Signal Convergence (-18 dB / 0.125x input)
    //-------------------------------------------------------------------------
    run_1sps_channel_case(1, 140.0, 0, 0.125, 1, 0, 600);
    avg_llr = (llr_mag_cnt_q > 0) ? (llr_mag_sum_q / llr_mag_cnt_q) : 0;
    if (carrier_lock_out && asm_found_q && (rx_pay_bits_q == 128) && (rx_pay_errs_q == 0) &&
        (agc_gain_q8_out >= 16'h0600) && (avg_llr >= 3)) begin
      $display("[PASS] T4: Digital AGC Weak-Signal (-18 dB / 0.125x -> Gain=0x%04h [%.2fx], Lock=1, 0 bit err, avg|LLR|=%0d)",
               agc_gain_q8_out, real'(agc_gain_q8_out)/256.0, avg_llr);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T4: lock=%0d gain=0x%04h asm=%0d bits=%0d errs=%0d avg_llr=%0d",
               carrier_lock_out, agc_gain_q8_out, asm_found_q, rx_pay_bits_q, rx_pay_errs_q, avg_llr);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T5: Closed-Loop Digital AGC Strong-Signal Attenuation (+5 dB / 1.75x input)
    //-------------------------------------------------------------------------
    run_1sps_channel_case(1, 45.0, 0, 1.75, 1, 0, 600);
    if (carrier_lock_out && asm_found_q && (rx_pay_bits_q == 128) && (rx_pay_errs_q == 0) &&
        (agc_gain_q8_out <= 16'h00D0)) begin
      $display("[PASS] T5: Digital AGC Strong-Signal (+5 dB / 1.75x -> Gain=0x%04h [%.2fx], Lock=1, 0 bit err)",
               agc_gain_q8_out, real'(agc_gain_q8_out)/256.0);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T5: lock=%0d gain=0x%04h asm=%0d bits=%0d errs=%0d",
               carrier_lock_out, agc_gain_q8_out, asm_found_q, rx_pay_bits_q, rx_pay_errs_q);
      fail_cnt = fail_cnt + 1;
    end

    //-------------------------------------------------------------------------
    // T6: 4-SPS SRRC Residual-Carrier PCM/PM + Digital AGC (-12 dB / 0.25x) Loopback
    //-------------------------------------------------------------------------
    run_4sps_loopback_case(0.25, 1);
    if (carrier_lock_out && symbol_lock_out && asm_found_q && (rx_pay_bits_q == 128) && (rx_pay_errs_q == 0) &&
        (agc_gain_q8_out >= 16'h0300)) begin
      $display("[PASS] T6: 4-SPS SRRC PCM/PM + Digital AGC (-12 dB) TX->RX Loopback (Gain=0x%04h [%.2fx], Lock=1, 0 bit err)",
               agc_gain_q8_out, real'(agc_gain_q8_out)/256.0);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T6: car_lock=%0d sym_lock=%0d gain=0x%04h asm=%0d bits=%0d errs=%0d",
               carrier_lock_out, symbol_lock_out, agc_gain_q8_out, asm_found_q, rx_pay_bits_q, rx_pay_errs_q);
      fail_cnt = fail_cnt + 1;
    end

    $display("======================================================================");
    $display("[TB-PHY-PCM-PM-AGC] COMPLETE: %0d PASS / %0d FAIL", pass_cnt, fail_cnt);
    $display("======================================================================");
    if (fail_cnt != 0) $fatal(1, "Phase 5 PCM/PM + Digital AGC testbench failed!");
    $finish;
  end
endmodule
