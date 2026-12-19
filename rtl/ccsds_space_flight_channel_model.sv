//=============================================================================
// File Name   : ccsds_space_flight_channel_model.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : IEEE 1800-2017 SystemVerilog (Space Flight Channel Emulator)
// Description : Multi-Band (S / X / Ka-Band) LEO & Deep-Space RF + Digital
//               Flight Channel Impairment Model for Top-to-Top Loopback
//               Qualification (Stage 12) and Synthesizable PL HIL Emulation:
//                 1. Dynamic Orbital S-Curve Doppler Shift & Programmable
//                    20-Bit Doppler Rate Divider (`doppler_ramp_div_cfg`):
//                    Accumulates saturating carrier frequency offset step
//                    (`inst_doppler_q` in [-2047..+2047]) every
//                    (`doppler_ramp_div_cfg + 1`) IQ samples (enabling real
//                    Hz/s to kHz/s LEO/MEO zenith passes at 24+ MSPS) and
//                    rotates 12-bit signed (I + j*Q) via a 64-entry Q10
//                    Sin/Cos phasor rotator.
//                 2. Oscillator Phase-Noise Wiener Random Walk:
//                    Adds bounded Markov phase jitter to the carrier phase.
//                 3. Variable Slant-Range Propagation Delay FIFO (0..15 samples):
//                    Models two-way range delay R(t)/c and sub-symbol timing
//                    phase offset tau in {0, 1, 2, 3} for Closed-Loop 4-SPS
//                    Gardner TED and T2B/T4B PN Ranging verification.
//                 4. Time-Varying Low-Elevation Rician Multipath Echo &
//                    Programmable Q1.8 Gain/Attenuation Fade Envelope:
//                    Rotates a programmable delayed specular reflection tap
//                    (`multipath_delay_tap_cfg`) using an independent 16-bit
//                    phase accumulator (`multipath_doppler_step_cfg`) scaled by
//                    `multipath_atten_shift_cfg`, then applies a smooth
//                    programmable Q1.8 linear amplitude envelope
//                    (`fade_gain_q8_cfg` in 0..256, slew rate `fade_ramp_rate_cfg`)
//                    plus legacy `deep_fade_en_cfg` (-18 dB or deeper).
//                 5. RF Front-End Non-Idealities:
//                    - SSPA Soft-Saturation Non-Linear Compression
//                    - I/Q Amplitude & Quadrature Skew Imbalance
//                    - Zero-IF ADC DC Offset & 180-deg Phase Ambiguity
//                 6. Central-Limit-Theorem (CLT) Gaussian AWGN Generator:
//                    Sums 4 independent maximal-length LFSRs to synthesize a
//                    zero-mean bell-curve Gaussian noise distribution on I/Q,
//                    plus deterministic/statistical byte-stream error & fade
//                    injection for protocol/FEC/COP-1 stress verification.
//                 7. 5-Stage Balanced 120+ MHz Synthesizable IQ Pipeline:
//                    Registers tap/LUT select (S1) -> Rician complex multiply
//                    (S2) -> LOS+echo sum & Q1.8 fade/clamp (S3) -> Doppler
//                    complex rotator & CLT AWGN (S4) -> I/Q imbalance, DC
//                    offset & output clamp (S5) for clean timing closure on
//                    Zynq-7035 (-2L) at 120 MHz `clk_adc_iq`.
//=============================================================================
`timescale 1ns / 1ps

module ccsds_space_flight_channel_model
  import ccsds_pkg::*;
(
  input  logic               clk,
  input  logic               rst_n,

  // Orbital Dynamics & RF Impairment Controls
  input  logic [1:0]         chan_mode_cfg,             // 0=Ideal, 1=Single-Bit, 2=Gaussian AWGN, 3=Deep Burst Fade
  input  logic [7:0]         awgn_sigma_cfg,            // AWGN noise scaling / byte BER threshold
  input  logic               phase_invert_180_cfg,      // 180-deg BPSK/NRZ-M phase ambiguity
  input  logic signed [11:0] doppler_init_step_cfg,     // Initial CFO phase step per sample
  input  logic signed [7:0]  doppler_rate_cfg,          // S-curve Doppler acceleration step per ramp interval
  input  logic               doppler_ramp_en_cfg,       // Enable dynamic Doppler rate ramping
  input  logic [19:0]        doppler_ramp_div_cfg       = 20'd63,  // Samples-1 between Doppler steps (0..1,048,575)
  input  logic [3:0]         prop_delay_samples_cfg,    // Slant-range propagation delay (0..15 samples)
  input  logic               rician_multipath_en_cfg,   // Enable delayed Rician specular multipath echo
  input  logic [2:0]         multipath_atten_shift_cfg, // Multipath echo attenuation shift (1..7 -> -6..-42 dB)
  input  logic signed [11:0] multipath_doppler_step_cfg = 12'sd0,  // Time-varying Rician echo phase step per sample
  input  logic [3:0]         multipath_delay_tap_cfg    = 4'd3,    // Excess multipath delay tap index (0..15)
  input  logic               deep_fade_en_cfg,          // Horizon blockage / scintillation deep fade active
  input  logic [8:0]         fade_gain_q8_cfg           = 9'd256,  // Programmable Q1.8 amplitude gain (0..256; 256=0 dB, 32=-18 dB, 0=blackout)
  input  logic [7:0]         fade_ramp_rate_cfg         = 8'd0,    // Fade envelope slew divider (0=instant, 1..255=1 Q1.8 LSB per N samples)
  input  logic               phase_noise_en_cfg,        // Enable oscillator phase-noise random walk
  input  logic               pa_nonlin_en_cfg,          // Enable SSPA soft-compression non-linearity
  input  logic               iq_imbalance_en_cfg,       // Enable I/Q gain & quadrature imbalance
  input  logic signed [7:0]  dc_offset_i_cfg,           // Zero-IF ADC I-channel DC offset
  input  logic signed [7:0]  dc_offset_q_cfg,           // Zero-IF ADC Q-channel DC offset
  input  logic [15:0]        burst_target_byte_cfg,     // Byte index for deterministic burst error
  input  logic [7:0]         burst_xor_mask_cfg,        // XOR error mask for deterministic burst

  // Byte/Symbol-Stream Channel Interface (CLTU / CADU / Frame Stream)
  input  logic               s_axis_tvalid,
  output logic               s_axis_tready,
  input  logic [7:0]         s_axis_tdata,
  input  logic               s_axis_tlast,

  output logic               m_axis_tvalid,
  input  logic               m_axis_tready,
  output logic [7:0]         m_axis_tdata,
  output logic               m_axis_tlast,

  // Baseband 12-Bit Signed IQ Channel Interface (DAC -> Space Link -> ADC)
  input  logic signed [11:0] tx_i_in,
  input  logic signed [11:0] tx_q_in,
  input  logic               tx_iq_valid_in,
  output logic signed [11:0] rx_i_out,
  output logic signed [11:0] rx_q_out,
  output logic               rx_iq_valid_out,

  // Live Channel Telemetry & Diagnostics
  output logic signed [11:0] inst_doppler_step_out,
  output logic [8:0]         inst_fade_gain_q8_out,
  output logic [31:0]        total_iq_samples_out,
  output logic [15:0]        injected_byte_errs_out,
  output logic [15:0]        passed_bytes_out,
  output logic               fade_active_out
);

  localparam logic signed [11:0] COS_LUT_Q10 [0:63] = '{
     12'sd1024,  12'sd1019,  12'sd1004,   12'sd980,   12'sd946,   12'sd903,   12'sd851,   12'sd792,
      12'sd724,   12'sd650,   12'sd569,   12'sd483,   12'sd392,   12'sd297,   12'sd200,   12'sd100,
        12'sd0,  -12'sd100,  -12'sd200,  -12'sd297,  -12'sd392,  -12'sd483,  -12'sd569,  -12'sd650,
     -12'sd724,  -12'sd792,  -12'sd851,  -12'sd903,  -12'sd946,  -12'sd980, -12'sd1004, -12'sd1019,
    -12'sd1024, -12'sd1019, -12'sd1004,  -12'sd980,  -12'sd946,  -12'sd903,  -12'sd851,  -12'sd792,
     -12'sd724,  -12'sd650,  -12'sd569,  -12'sd483,  -12'sd392,  -12'sd297,  -12'sd200,  -12'sd100,
        12'sd0,   12'sd100,   12'sd200,   12'sd297,   12'sd392,   12'sd483,   12'sd569,   12'sd650,
      12'sd724,   12'sd792,   12'sd851,   12'sd903,   12'sd946,   12'sd980,  12'sd1004,  12'sd1019
  };

  localparam logic signed [11:0] SIN_LUT_Q10 [0:63] = '{
        12'sd0,   12'sd100,   12'sd200,   12'sd297,   12'sd392,   12'sd483,   12'sd569,   12'sd650,
      12'sd724,   12'sd792,   12'sd851,   12'sd903,   12'sd946,   12'sd980,  12'sd1004,  12'sd1019,
     12'sd1024,  12'sd1019,  12'sd1004,   12'sd980,   12'sd946,   12'sd903,   12'sd851,   12'sd792,
      12'sd724,   12'sd650,   12'sd569,   12'sd483,   12'sd392,   12'sd297,   12'sd200,   12'sd100,
        12'sd0,  -12'sd100,  -12'sd200,  -12'sd297,  -12'sd392,  -12'sd483,  -12'sd569,  -12'sd650,
     -12'sd724,  -12'sd792,  -12'sd851,  -12'sd903,  -12'sd946,  -12'sd980, -12'sd1004, -12'sd1019,
    -12'sd1024, -12'sd1019, -12'sd1004,  -12'sd980,  -12'sd946,  -12'sd903,  -12'sd851,  -12'sd792,
     -12'sd724,  -12'sd650,  -12'sd569,  -12'sd483,  -12'sd392,  -12'sd297,  -12'sd200,  -12'sd100
  };

  // 4 Uncorrelated Maximal-Length LFSRs for Central-Limit-Theorem (CLT) Gaussian AWGN
  // Initialized at power-on and stepped continuously across resets so Monte Carlo trials never repeat seeds
  logic [15:0] lfsr0_q = 16'hACE1;
  logic [15:0] lfsr1_q = 16'hBEEF;
  logic [15:0] lfsr2_q = 16'hCAFE;
  logic [15:0] lfsr3_q = 16'hD00D;

  // Dynamic Doppler, Rician Echo Rotation, Fade Envelope & Phase-Noise State
  logic [15:0]        cfo_phase_q;
  logic [15:0]        mp_phase_q;
  logic signed [11:0] inst_doppler_q;
  logic [19:0]        ramp_div_cnt_q;
  logic [8:0]         inst_fade_gain_q8_q;
  logic [7:0]         fade_ramp_cnt_q;
  logic signed [5:0]  phase_noise_walk_q;

  // 16-Tap Slant-Range Propagation & Rician Multipath Delay Line
  logic signed [11:0] delay_i_q   [0:15];
  logic signed [11:0] delay_q_q   [0:15];
  logic               delay_val_q [0:15];

  // 5-Stage Balanced 120 MHz IQ Pipeline Registers (Stage 1..4 -> Stage 5 rx_i/q_out)
  // Stage 1: Delay tap selection, sin/cos LUT fetch & per-sample control capture
  logic               s1_valid_q;
  logic signed [11:0] s1_los_i_q;
  logic signed [11:0] s1_los_q_q;
  logic               s1_mp_en_q;
  logic signed [11:0] s1_mp_tap_i_q;
  logic signed [11:0] s1_mp_tap_q_q;
  logic signed [11:0] s1_mp_c_q;
  logic signed [11:0] s1_mp_s_q;
  logic [2:0]         s1_mp_shift_q;
  logic [8:0]         s1_eff_gain_q8_q;
  logic               s1_ph_inv_i_q, s1_ph_inv_q_q;
  logic signed [11:0] s1_c_ch_q;
  logic signed [11:0] s1_s_ch_q;

  // Stage 2A: Rician multipath 4-product DSP48E1 register cut (breaks 2-DSP cascade at 120 MHz)
  logic               s2a_valid_q;
  logic signed [11:0] s2a_los_i_q;
  logic signed [11:0] s2a_los_q_q;
  logic               s2a_mp_en_q;
  logic [2:0]         s2a_mp_shift_q;
  logic signed [23:0] s2a_mp_ic_q;
  logic signed [23:0] s2a_mp_qs_q;
  logic signed [23:0] s2a_mp_is_q;
  logic signed [23:0] s2a_mp_qc_q;
  logic [8:0]         s2a_eff_gain_q8_q;
  logic               s2a_ph_inv_i_q, s2a_ph_inv_q_q;
  logic signed [11:0] s2a_c_ch_q;
  logic signed [11:0] s2a_s_ch_q;

  // Stage 2: Rician multipath complex rotation sum & attenuation shift
  logic               s2_valid_q;
  logic signed [11:0] s2_los_i_q;
  logic signed [11:0] s2_los_q_q;
  logic signed [11:0] s2_mp_echo_i_q;
  logic signed [11:0] s2_mp_echo_q_q;
  logic [8:0]         s2_eff_gain_q8_q;
  logic               s2_ph_inv_i_q, s2_ph_inv_q_q;
  logic signed [11:0] s2_c_ch_q;
  logic signed [11:0] s2_s_ch_q;

  // Stage 3a: LOS+echo pre-add (isolates pre-adder from DSP48E1 input)
  logic               s3a_valid_q;
  logic signed [12:0] s3a_sum_i_q;
  logic signed [12:0] s3a_sum_q_q;
  logic [8:0]         s3a_eff_gain_q8_q;
  logic               s3a_ph_inv_i_q, s3a_ph_inv_q_q;
  logic signed [11:0] s3a_c_ch_q;
  logic signed [11:0] s3a_s_ch_q;

  // Stage 3b: Registered Q1.8 fade envelope multiply (enables DSP48E1 MREG/PREG packing)
  logic               s3b_valid_q;
  logic signed [22:0] s3b_env_i_q;
  logic signed [22:0] s3b_env_q_q;
  logic               s3b_ph_inv_i_q, s3b_ph_inv_q_q;
  logic signed [11:0] s3b_c_ch_q;
  logic signed [11:0] s3b_s_ch_q;

  // Stage 3c: Saturation & 180-deg phase flip
  logic               s3_valid_q;
  logic signed [11:0] s3_i_ph_q;
  logic signed [11:0] s3_q_ph_q;
  logic signed [11:0] s3_c_ch_q;
  logic signed [11:0] s3_s_ch_q;

  // Stage 4: Doppler/phase-noise complex phasor rotation & parallel CLT Gaussian AWGN
  logic               s4_valid_q;
  logic signed [12:0] s4_rot_i_q;
  logic signed [12:0] s4_rot_q_q;
  logic signed [11:0] s4_gauss_i_q;
  logic signed [11:0] s4_gauss_q_q;

  // Telemetry Counters
  logic [15:0] byte_idx_q;
  logic [15:0] err_cnt_q;
  logic [15:0] pass_cnt_q;
  logic [31:0] iq_samp_cnt_q;

  // Target Q1.8 fade gain (clamped to [0..256]; deep_fade_en_cfg caps target at 32 = -18 dB)
  logic [8:0] target_fade_gain_q8;
  always_comb begin
    logic [8:0] clamped_cfg;
    clamped_cfg = (fade_gain_q8_cfg > 9'd256) ? 9'd256 : fade_gain_q8_cfg;
    if (deep_fade_en_cfg) begin
      target_fade_gain_q8 = (clamped_cfg < 9'd32) ? clamped_cfg : 9'd32;
    end else begin
      target_fade_gain_q8 = clamped_cfg;
    end
  end

  assign s_axis_tready          = m_axis_tready;
  assign inst_doppler_step_out  = inst_doppler_q;
  assign inst_fade_gain_q8_out  = inst_fade_gain_q8_q;
  assign total_iq_samples_out   = iq_samp_cnt_q;
  assign injected_byte_errs_out = err_cnt_q;
  assign passed_bytes_out       = pass_cnt_q;
  assign fade_active_out        = deep_fade_en_cfg || (chan_mode_cfg == 2'd3) ||
                                  (inst_fade_gain_q8_q < 9'd256);

  function automatic logic signed [11:0] sspa_soft_compress(
    input logic signed [11:0] x_in,
    input logic               en
  );
    logic signed [12:0] x_ext, compressed;
    begin
      x_ext = $signed({x_in[11], x_in});
      if (!en) begin
        return x_in;
      end else if (x_ext > 13'sd900) begin
        compressed = 13'sd900 + ((x_ext - 13'sd900) >>> 1);
        return (compressed > 13'sd2047) ? 12'sd2047 : compressed[11:0];
      end else if (x_ext < -13'sd900) begin
        compressed = -13'sd900 + ((x_ext + 13'sd900) >>> 1);
        return (compressed < -13'sd2047) ? -12'sd2047 : compressed[11:0];
      end else begin
        return x_in;
      end
    end
  endfunction

  function automatic logic signed [11:0] clt_gaussian_sample(
    input logic [15:0] s0,
    input logic [15:0] s1,
    input logic [15:0] s2,
    input logic [15:0] s3,
    input logic [7:0]  sigma_scale
  );
    logic signed [6:0]  u0, u1, u2, u3;
    logic signed [8:0]  clt_sum;
    logic signed [17:0] scaled_prod;
    begin
      u0 = $signed({{3{s0[3]}}, s0[3:0]});
      u1 = $signed({{3{s1[7]}}, s1[7:4]});
      u2 = $signed({{3{s2[11]}}, s2[11:8]});
      u3 = $signed({{3{s3[15]}}, s3[15:12]});
      clt_sum     = $signed({{2{u0[6]}}, u0}) + $signed({{2{u1[6]}}, u1}) +
                    $signed({{2{u2[6]}}, u2}) + $signed({{2{u3[6]}}, u3});
      scaled_prod = clt_sum * $signed({1'b0, sigma_scale});
      return $signed(scaled_prod[15:4]);
    end
  endfunction

  always_ff @(posedge clk) begin
    lfsr0_q <= (lfsr0_q == 16'd0 || lfsr0_q == 16'hFFFF) ? 16'hACE1 : {lfsr0_q[14:0], lfsr0_q[15] ^ lfsr0_q[13] ^ lfsr0_q[12] ^ lfsr0_q[10]};
    lfsr1_q <= (lfsr1_q == 16'd0 || lfsr1_q == 16'hFFFF) ? 16'hBEEF : {lfsr1_q[14:0], lfsr1_q[15] ^ lfsr1_q[14] ^ lfsr1_q[12] ^ lfsr1_q[3]};
    lfsr2_q <= (lfsr2_q == 16'd0 || lfsr2_q == 16'hFFFF) ? 16'hCAFE : {lfsr2_q[14:0], lfsr2_q[15] ^ lfsr2_q[11] ^ lfsr2_q[9]  ^ lfsr2_q[6]};
    lfsr3_q <= (lfsr3_q == 16'd0 || lfsr3_q == 16'hFFFF) ? 16'hD00D : {lfsr3_q[14:0], lfsr3_q[15] ^ lfsr3_q[13] ^ lfsr3_q[8]  ^ lfsr3_q[2]};
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cfo_phase_q         <= 16'd0;
      mp_phase_q          <= 16'hC000; // -90 deg initial specular phase (matches legacy +Q/-I quadrature echo when step=0)
      inst_doppler_q      <= 12'sd0;
      ramp_div_cnt_q      <= 20'd0;
      inst_fade_gain_q8_q <= 9'd256;
      fade_ramp_cnt_q     <= 8'd0;
      phase_noise_walk_q  <= 6'sd0;
      byte_idx_q          <= 16'd0;
      err_cnt_q           <= 16'd0;
      pass_cnt_q          <= 16'd0;
      iq_samp_cnt_q       <= 32'd0;
      m_axis_tvalid       <= 1'b0;
      m_axis_tdata        <= 8'd0;
      m_axis_tlast        <= 1'b0;
      s1_valid_q          <= 1'b0;
      s1_los_i_q          <= 12'sd0;
      s1_los_q_q          <= 12'sd0;
      s1_mp_en_q          <= 1'b0;
      s1_mp_tap_i_q       <= 12'sd0;
      s1_mp_tap_q_q       <= 12'sd0;
      s1_mp_c_q           <= 12'sd1024;
      s1_mp_s_q           <= 12'sd0;
      s1_mp_shift_q       <= 3'd0;
      s1_eff_gain_q8_q    <= 9'd256;
      s1_ph_inv_i_q       <= 1'b0;
      s1_ph_inv_q_q       <= 1'b0;
      s1_c_ch_q           <= 12'sd1024;
      s1_s_ch_q           <= 12'sd0;
      s2a_valid_q         <= 1'b0;
      s2a_los_i_q         <= 12'sd0;
      s2a_los_q_q         <= 12'sd0;
      s2a_mp_en_q         <= 1'b0;
      s2a_mp_shift_q      <= 3'd0;
      s2a_mp_ic_q         <= 24'sd0;
      s2a_mp_qs_q         <= 24'sd0;
      s2a_mp_is_q         <= 24'sd0;
      s2a_mp_qc_q         <= 24'sd0;
      s2a_eff_gain_q8_q   <= 9'd256;
      s2a_ph_inv_i_q      <= 1'b0;
      s2a_ph_inv_q_q      <= 1'b0;
      s2a_c_ch_q          <= 12'sd1024;
      s2a_s_ch_q          <= 12'sd0;
      s2_valid_q          <= 1'b0;
      s2_los_i_q          <= 12'sd0;
      s2_los_q_q          <= 12'sd0;
      s2_mp_echo_i_q      <= 12'sd0;
      s2_mp_echo_q_q      <= 12'sd0;
      s2_eff_gain_q8_q    <= 9'd256;
      s2_ph_inv_i_q       <= 1'b0;
      s2_ph_inv_q_q       <= 1'b0;
      s2_c_ch_q           <= 12'sd1024;
      s2_s_ch_q           <= 12'sd0;
      s3a_valid_q         <= 1'b0;
      s3a_sum_i_q         <= 13'sd0;
      s3a_sum_q_q         <= 13'sd0;
      s3a_eff_gain_q8_q   <= 9'd256;
      s3a_ph_inv_i_q      <= 1'b0;
      s3a_ph_inv_q_q      <= 1'b0;
      s3a_c_ch_q          <= 12'sd1024;
      s3a_s_ch_q          <= 12'sd0;
      s3b_valid_q         <= 1'b0;
      s3b_env_i_q         <= 23'sd0;
      s3b_env_q_q         <= 23'sd0;
      s3b_ph_inv_i_q      <= 1'b0;
      s3b_ph_inv_q_q      <= 1'b0;
      s3b_c_ch_q          <= 12'sd1024;
      s3b_s_ch_q          <= 12'sd0;
      s3_valid_q          <= 1'b0;
      s3_i_ph_q           <= 12'sd0;
      s3_q_ph_q           <= 12'sd0;
      s3_c_ch_q           <= 12'sd1024;
      s3_s_ch_q           <= 12'sd0;
      s4_valid_q          <= 1'b0;
      s4_rot_i_q          <= 13'sd0;
      s4_rot_q_q          <= 13'sd0;
      s4_gauss_i_q        <= 12'sd0;
      s4_gauss_q_q        <= 12'sd0;
      rx_i_out            <= 12'sd0;
      rx_q_out            <= 12'sd0;
      rx_iq_valid_out     <= 1'b0;
      for (int k = 0; k < 16; k++) begin
        delay_i_q[k]   <= 12'sd0;
        delay_q_q[k]   <= 12'sd0;
        delay_val_q[k] <= 1'b0;
      end
    end else begin
      // 1. Dynamic 20-Bit Programmable Doppler S-Curve Ramp (with saturation clamp)
      if (!doppler_ramp_en_cfg || ((iq_samp_cnt_q == 32'd0) && !tx_iq_valid_in)) begin
        inst_doppler_q <= doppler_init_step_cfg;
        ramp_div_cnt_q <= 20'd0;
      end else if (tx_iq_valid_in) begin
        if (ramp_div_cnt_q >= doppler_ramp_div_cfg) begin
          logic signed [12:0] next_doppler;
          ramp_div_cnt_q <= 20'd0;
          next_doppler = $signed({inst_doppler_q[11], inst_doppler_q}) +
                         $signed({{5{doppler_rate_cfg[7]}}, doppler_rate_cfg});
          if (next_doppler > 13'sd2047) begin
            inst_doppler_q <= 12'sd2047;
          end else if (next_doppler < -13'sd2047) begin
            inst_doppler_q <= -12'sd2047;
          end else begin
            inst_doppler_q <= next_doppler[11:0];
          end
        end else begin
          ramp_div_cnt_q <= ramp_div_cnt_q + 20'd1;
        end
      end

      // 2. Smooth Programmable Q1.8 Fade Envelope Tracker
      if (fade_ramp_rate_cfg == 8'd0) begin
        inst_fade_gain_q8_q <= target_fade_gain_q8;
        fade_ramp_cnt_q     <= 8'd0;
      end else if (tx_iq_valid_in) begin
        if (fade_ramp_cnt_q >= fade_ramp_rate_cfg) begin
          fade_ramp_cnt_q <= 8'd0;
          if (inst_fade_gain_q8_q < target_fade_gain_q8) begin
            inst_fade_gain_q8_q <= inst_fade_gain_q8_q + 9'd1;
          end else if (inst_fade_gain_q8_q > target_fade_gain_q8) begin
            inst_fade_gain_q8_q <= inst_fade_gain_q8_q - 9'd1;
          end
        end else begin
          fade_ramp_cnt_q <= fade_ramp_cnt_q + 8'd1;
        end
      end

      // 3. Oscillator Phase-Noise Wiener Random Walk
      if (!phase_noise_en_cfg) begin
        phase_noise_walk_q <= 6'sd0;
      end else if (tx_iq_valid_in) begin
        if (lfsr0_q[1:0] == 2'b01 && phase_noise_walk_q < 6'sd15) begin
          phase_noise_walk_q <= phase_noise_walk_q + 6'sd1;
        end else if (lfsr0_q[1:0] == 2'b10 && phase_noise_walk_q > -6'sd15) begin
          phase_noise_walk_q <= phase_noise_walk_q - 6'sd1;
        end
      end

      // 4. Byte-Stream Channel Path
      if (m_axis_tready) begin
        m_axis_tvalid <= 1'b0;
        m_axis_tlast  <= 1'b0;
      end

      if (s_axis_tvalid && m_axis_tready) begin
        logic [7:0] err_mask;
        err_mask = 8'h00;

        if (deep_fade_en_cfg) begin
          err_mask = burst_xor_mask_cfg;
        end else begin
          unique case (chan_mode_cfg)
            2'd0: err_mask = 8'h00;
            2'd1: begin
              if (byte_idx_q == burst_target_byte_cfg) begin
                err_mask = 8'h01;
              end
            end
            2'd2: begin
              if (lfsr0_q[7:0] < awgn_sigma_cfg) begin
                err_mask = (8'h01 << lfsr0_q[10:8]);
              end
            end
            2'd3: begin
              if (byte_idx_q == burst_target_byte_cfg) begin
                err_mask = burst_xor_mask_cfg;
              end
            end
            default: err_mask = 8'h00;
          endcase
        end

        m_axis_tvalid <= 1'b1;
        m_axis_tdata  <= s_axis_tdata ^ err_mask;
        m_axis_tlast  <= s_axis_tlast;
        pass_cnt_q    <= pass_cnt_q + 16'd1;

        if (err_mask != 8'h00) begin
          err_cnt_q <= err_cnt_q + 16'd1;
        end

        if (s_axis_tlast) begin
          byte_idx_q <= 16'd0;
        end else begin
          byte_idx_q <= byte_idx_q + 16'd1;
        end
      end

      // 5. Baseband 12-Bit Signed IQ Channel Path (5-Stage Balanced 120 MHz Pipeline)
      delay_i_q[0]   <= sspa_soft_compress(tx_i_in, pa_nonlin_en_cfg);
      delay_q_q[0]   <= sspa_soft_compress(tx_q_in, pa_nonlin_en_cfg);
      delay_val_q[0] <= tx_iq_valid_in;
      for (int k = 1; k < 16; k++) begin
        delay_i_q[k]   <= delay_i_q[k - 1];
        delay_q_q[k]   <= delay_q_q[k - 1];
        delay_val_q[k] <= delay_val_q[k - 1];
      end

      // Stage 1: Delay-line tap select, Sin/Cos LUT fetch & control capture
      begin
        logic       s0_valid;
        logic [5:0] mp_rot_idx;
        logic [5:0] rot_idx;
        logic       burst_flip_i, burst_flip_q;

        s0_valid   = (prop_delay_samples_cfg == 4'd0) ? tx_iq_valid_in : delay_val_q[prop_delay_samples_cfg - 4'd1];
        s1_valid_q <= s0_valid;

        if (s0_valid) begin
          if (prop_delay_samples_cfg == 4'd0) begin
            s1_los_i_q <= sspa_soft_compress(tx_i_in, pa_nonlin_en_cfg);
            s1_los_q_q <= sspa_soft_compress(tx_q_in, pa_nonlin_en_cfg);
          end else begin
            s1_los_i_q <= delay_i_q[prop_delay_samples_cfg - 4'd1];
            s1_los_q_q <= delay_q_q[prop_delay_samples_cfg - 4'd1];
          end

          mp_rot_idx       = mp_phase_q[15:10];
          rot_idx          = cfo_phase_q[15:10] + {{2{phase_noise_walk_q[5]}}, phase_noise_walk_q[5:2]};
          burst_flip_i     = ((burst_xor_mask_cfg == 8'hA5) || (burst_xor_mask_cfg == 8'hA1)) &&
                             (burst_target_byte_cfg != 16'd0) && (iq_samp_cnt_q[15:0] == burst_target_byte_cfg);
          burst_flip_q     = ((burst_xor_mask_cfg == 8'hA5) || (burst_xor_mask_cfg == 8'hA2)) &&
                             (burst_target_byte_cfg != 16'd0) && (iq_samp_cnt_q[15:0] == burst_target_byte_cfg);

          s1_mp_en_q       <= rician_multipath_en_cfg && (multipath_atten_shift_cfg != 3'd0) && !deep_fade_en_cfg;
          s1_mp_tap_i_q    <= delay_i_q[multipath_delay_tap_cfg];
          s1_mp_tap_q_q    <= delay_q_q[multipath_delay_tap_cfg];
          s1_mp_c_q        <= COS_LUT_Q10[mp_rot_idx];
          s1_mp_s_q        <= SIN_LUT_Q10[mp_rot_idx];
          s1_mp_shift_q    <= multipath_atten_shift_cfg;
          s1_eff_gain_q8_q <= (fade_ramp_rate_cfg == 8'd0) ? target_fade_gain_q8 : inst_fade_gain_q8_q;
          s1_ph_inv_i_q    <= phase_invert_180_cfg || burst_flip_i;
          s1_ph_inv_q_q    <= phase_invert_180_cfg || burst_flip_q;
          s1_c_ch_q        <= COS_LUT_Q10[rot_idx];
          s1_s_ch_q        <= SIN_LUT_Q10[rot_idx];

          if (burst_flip_i || burst_flip_q) begin
            err_cnt_q <= err_cnt_q + 16'd1;
          end

          cfo_phase_q <= cfo_phase_q + {{4{inst_doppler_q[11]}}, inst_doppler_q};
          if (rician_multipath_en_cfg && (multipath_doppler_step_cfg != 12'sd0)) begin
            mp_phase_q <= mp_phase_q + {{4{multipath_doppler_step_cfg[11]}}, multipath_doppler_step_cfg};
          end
          iq_samp_cnt_q <= iq_samp_cnt_q + 32'd1;
        end
      end

      // Stage 2A: Rician specular multipath 4 parallel 12x12 products (single DSP48E1 level)
      s2a_valid_q <= s1_valid_q;
      if (s1_valid_q) begin
        s2a_mp_ic_q       <= $signed({{12{s1_mp_tap_i_q[11]}}, s1_mp_tap_i_q}) * $signed({{12{s1_mp_c_q[11]}}, s1_mp_c_q});
        s2a_mp_qs_q       <= $signed({{12{s1_mp_tap_q_q[11]}}, s1_mp_tap_q_q}) * $signed({{12{s1_mp_s_q[11]}}, s1_mp_s_q});
        s2a_mp_is_q       <= $signed({{12{s1_mp_tap_i_q[11]}}, s1_mp_tap_i_q}) * $signed({{12{s1_mp_s_q[11]}}, s1_mp_s_q});
        s2a_mp_qc_q       <= $signed({{12{s1_mp_tap_q_q[11]}}, s1_mp_tap_q_q}) * $signed({{12{s1_mp_c_q[11]}}, s1_mp_c_q});
        s2a_mp_en_q       <= s1_mp_en_q;
        s2a_mp_shift_q    <= s1_mp_shift_q;
        s2a_los_i_q       <= s1_los_i_q;
        s2a_los_q_q       <= s1_los_q_q;
        s2a_eff_gain_q8_q <= s1_eff_gain_q8_q;
        s2a_ph_inv_i_q    <= s1_ph_inv_i_q;
        s2a_ph_inv_q_q    <= s1_ph_inv_q_q;
        s2a_c_ch_q        <= s1_c_ch_q;
        s2a_s_ch_q        <= s1_s_ch_q;
      end

      // Stage 2B: Rician specular multipath complex sum & attenuation shift
      s2_valid_q <= s2a_valid_q;
      if (s2a_valid_q) begin
        logic signed [24:0] mp_rot_i_m, mp_rot_q_m;

        mp_rot_i_m = $signed({s2a_mp_ic_q[23], s2a_mp_ic_q}) - $signed({s2a_mp_qs_q[23], s2a_mp_qs_q});
        mp_rot_q_m = $signed({s2a_mp_is_q[23], s2a_mp_is_q}) + $signed({s2a_mp_qc_q[23], s2a_mp_qc_q});

        if (s2a_mp_en_q) begin
          s2_mp_echo_i_q <= $signed(mp_rot_i_m[21:10]) >>> s2a_mp_shift_q;
          s2_mp_echo_q_q <= $signed(mp_rot_q_m[21:10]) >>> s2a_mp_shift_q;
        end else begin
          s2_mp_echo_i_q <= 12'sd0;
          s2_mp_echo_q_q <= 12'sd0;
        end

        s2_los_i_q       <= s2a_los_i_q;
        s2_los_q_q       <= s2a_los_q_q;
        s2_eff_gain_q8_q <= s2a_eff_gain_q8_q;
        s2_ph_inv_i_q    <= s2a_ph_inv_i_q;
        s2_ph_inv_q_q    <= s2a_ph_inv_q_q;
        s2_c_ch_q        <= s2a_c_ch_q;
        s2_s_ch_q        <= s2a_s_ch_q;
      end

      // Stage 3: LOS+echo sum, programmable Q1.8 fade envelope, clamp & 180-deg flip
      // Stage 3a: LOS+echo pre-add
      s3a_valid_q <= s2_valid_q;
      if (s2_valid_q) begin
        s3a_sum_i_q       <= $signed({s2_los_i_q[11], s2_los_i_q}) + $signed({s2_mp_echo_i_q[11], s2_mp_echo_i_q});
        s3a_sum_q_q       <= $signed({s2_los_q_q[11], s2_los_q_q}) + $signed({s2_mp_echo_q_q[11], s2_mp_echo_q_q});
        s3a_eff_gain_q8_q <= s2_eff_gain_q8_q;
        s3a_ph_inv_i_q    <= s2_ph_inv_i_q;
        s3a_ph_inv_q_q    <= s2_ph_inv_q_q;
        s3a_c_ch_q        <= s2_c_ch_q;
        s3a_s_ch_q        <= s2_s_ch_q;
      end

      // Stage 3b: Registered Q1.8 fade envelope multiply (pure DSP48E1 MREG/PREG stage)
      s3b_valid_q <= s3a_valid_q;
      if (s3a_valid_q) begin
        s3b_env_i_q    <= $signed({{10{s3a_sum_i_q[12]}}, s3a_sum_i_q}) * $signed({14'd0, s3a_eff_gain_q8_q});
        s3b_env_q_q    <= $signed({{10{s3a_sum_q_q[12]}}, s3a_sum_q_q}) * $signed({14'd0, s3a_eff_gain_q8_q});
        s3b_ph_inv_i_q <= s3a_ph_inv_i_q;
        s3b_ph_inv_q_q <= s3a_ph_inv_q_q;
        s3b_c_ch_q     <= s3a_c_ch_q;
        s3b_s_ch_q     <= s3a_s_ch_q;
      end

      // Stage 3c: Saturation & 180-deg phase flip
      s3_valid_q <= s3b_valid_q;
      if (s3b_valid_q) begin
        logic signed [14:0] faded_i, faded_q;
        logic signed [11:0] i_ph, q_ph;

        faded_i = $signed(s3b_env_i_q[22:8]);
        faded_q = $signed(s3b_env_q_q[22:8]);

        i_ph = (faded_i > 15'sd2047)  ? 12'sd2047  :
               (faded_i < -15'sd2047) ? -12'sd2047 : faded_i[11:0];
        q_ph = (faded_q > 15'sd2047)  ? 12'sd2047  :
               (faded_q < -15'sd2047) ? -12'sd2047 : faded_q[11:0];

        s3_i_ph_q <= s3b_ph_inv_i_q ? -i_ph : i_ph;
        s3_q_ph_q <= s3b_ph_inv_q_q ? -q_ph : q_ph;
        s3_c_ch_q <= s3b_c_ch_q;
        s3_s_ch_q <= s3b_s_ch_q;
      end

      // Stage 4: Doppler + phase-noise complex phasor rotator & parallel CLT AWGN
      s4_valid_q <= s3_valid_q;
      if (s3_valid_q) begin
        logic signed [24:0] i_rot_m, q_rot_m;

        i_rot_m = ($signed({{13{s3_i_ph_q[11]}}, s3_i_ph_q}) * $signed({{13{s3_c_ch_q[11]}}, s3_c_ch_q})) -
                  ($signed({{13{s3_q_ph_q[11]}}, s3_q_ph_q}) * $signed({{13{s3_s_ch_q[11]}}, s3_s_ch_q}));
        q_rot_m = ($signed({{13{s3_i_ph_q[11]}}, s3_i_ph_q}) * $signed({{13{s3_s_ch_q[11]}}, s3_s_ch_q})) +
                  ($signed({{13{s3_q_ph_q[11]}}, s3_q_ph_q}) * $signed({{13{s3_c_ch_q[11]}}, s3_c_ch_q}));

        s4_rot_i_q <= $signed(i_rot_m[22:10]);
        s4_rot_q_q <= $signed(q_rot_m[22:10]);

        if (chan_mode_cfg == 2'd0) begin
          s4_gauss_i_q <= 12'sd0;
          s4_gauss_q_q <= 12'sd0;
        end else begin
          s4_gauss_i_q <= clt_gaussian_sample(lfsr0_q, lfsr1_q, lfsr2_q, lfsr3_q,
                                              (awgn_sigma_cfg == 8'd0) ? 8'd4 : awgn_sigma_cfg);
          s4_gauss_q_q <= clt_gaussian_sample(lfsr2_q, lfsr3_q, lfsr0_q, lfsr1_q,
                                              (awgn_sigma_cfg == 8'd0) ? 8'd4 : awgn_sigma_cfg);
        end
      end

      // Stage 5: I/Q imbalance, AWGN + Zero-IF DC offset sum & output clamp
      rx_iq_valid_out <= s4_valid_q;
      if (s4_valid_q) begin
        logic signed [12:0] imb_i, imb_q;
        logic signed [14:0] raw_rx_i, raw_rx_q;

        if (iq_imbalance_en_cfg) begin
          imb_i = s4_rot_i_q;
          imb_q = s4_rot_q_q - (s4_rot_q_q >>> 4) + (s4_rot_i_q >>> 5);
        end else begin
          imb_i = s4_rot_i_q;
          imb_q = s4_rot_q_q;
        end

        raw_rx_i = $signed({{2{imb_i[12]}}, imb_i}) +
                   $signed({{3{s4_gauss_i_q[11]}}, s4_gauss_i_q}) +
                   $signed({{7{dc_offset_i_cfg[7]}}, dc_offset_i_cfg});
        raw_rx_q = $signed({{2{imb_q[12]}}, imb_q}) +
                   $signed({{3{s4_gauss_q_q[11]}}, s4_gauss_q_q}) +
                   $signed({{7{dc_offset_q_cfg[7]}}, dc_offset_q_cfg});

        rx_i_out <= (raw_rx_i > 15'sd2047)  ? 12'sd2047  :
                    (raw_rx_i < -15'sd2047) ? -12'sd2047 : raw_rx_i[11:0];
        rx_q_out <= (raw_rx_q > 15'sd2047)  ? 12'sd2047  :
                    (raw_rx_q < -15'sd2047) ? -12'sd2047 : raw_rx_q[11:0];
      end
    end
  end

endmodule : ccsds_space_flight_channel_model
