//=============================================================================
// File Name   : tb_phy_ber_benchmark.sv
// Project     : CCSDS-SAT-TTC-IP (RTL Monte Carlo BER/FER Benchmark Suite)
// Description : Framed-ASM, adaptive-stopping Monte Carlo BER/FER testbench
//               instantiating the real synthesizable `ccsds_phy_modem` (and
//               `ccsds_conv_viterbi_codec`) over calibrated double-precision
//               Box-Muller AWGN, CFO, and fractional 4-SPS timing offsets.
//
//               Transmits 48B preamble followed by continuous 132B CCSDS frames:
//                 [4B ASM (0x1ACFFC1D)] + [128B (1,024-bit) PRBS-15 Payload]
//               At the receiver, each frame's 32-bit ASM resolves 2-way (BPSK/
//               PCM-PM) or 4-way (QPSK/OQPSK, including NRZ-M and OQPSK 90/270
//               Ts/2-staggered) Costas phase ambiguity per frame.
//
// Plusargs:
//   +MOD=<0..3>        : 0=BPSK, 1=QPSK, 2=OQPSK, 3=PCM/PM (default 0)
//   +LC=<0..2>         : 0=NRZ-L, 1=NRZ-M, 2=Bi-Phi-L (default 0)
//   +SRRC=<0|1>        : 0=1-SPS rect, 1=4-SPS 17-tap SRRC (default 1)
//   +GARDNER=<0|1>     : 0=off, 1=on (default 1 when SRRC=1)
//   +FEC=<0|2>         : 0=Uncoded, 2=Conv(K=7,r=1/2) + Viterbi
//   +EBN0_X10=<int>    : Eb/N0 in 0.1 dB units (e.g., 65 = 6.5 dB)
//   +CFO_STEP=<int>    : Per-sample CFO phase increment (2^16 = 2*pi rad)
//   +TAU=<0..3>        : Fractional 4-SPS sample delay (default 0)
//   +MIN_BITS=<int>    : Minimum information bits per point (default 200000)
//   +MAX_BITS=<int>    : Maximum information bits per point (default 10000000)
//   +TARGET_ERRS=<int> : Stop early once errors >= TARGET_ERRS after MIN_BITS
//   +SEED=<int>        : 64-bit PRNG seed offset (default 1)
//=============================================================================
`timescale 1ns / 1ps

module tb_phy_ber_benchmark;
  import ccsds_pkg::*;

  localparam logic [31:0] CCSDS_ASM_WORD  = 32'h1ACFFC1D;
  localparam int unsigned PREAMBLE_BYTES  = 48;
  localparam int unsigned PAYLOAD_BYTES   = 128;
  localparam int unsigned PAYLOAD_BITS    = PAYLOAD_BYTES * 8; // 1024 bits
  localparam int unsigned FRAME_BITS      = 32 + PAYLOAD_BITS; // 1056 bits

  // ---------------------------------------------------------------------------
  // 1. Clock & Reset
  // ---------------------------------------------------------------------------
  logic clk = 1'b0;
  always #4.167 clk = ~clk; // 120.0 MHz baseband DSP clock

  logic rst_n = 1'b0;

  // ---------------------------------------------------------------------------
  // 2. Runtime Plusarg Configuration
  // ---------------------------------------------------------------------------
  int unsigned cfg_mod         = 0;
  int unsigned cfg_lc          = 0;
  int unsigned cfg_srrc        = 1;
  int unsigned cfg_gardner     = 1;
  int unsigned cfg_fec         = 0;
  int          cfg_ebn0_x10    = 60;
  int          cfg_cfo_step    = 0;
  int unsigned cfg_tau         = 0;
  logic [63:0] cfg_min_bits    = 200000;
  logic [63:0] cfg_max_bits    = 10000000;
  logic [63:0] cfg_target_errs = 200;
  int unsigned cfg_seed        = 1;
  int unsigned cfg_dbg_frames  = 0;

  // ---------------------------------------------------------------------------
  // 3. DUT Signals (`ccsds_phy_modem` + `ccsds_conv_viterbi_codec`)
  // ---------------------------------------------------------------------------
  logic [1:0]         mod_mode_cfg;
  logic [1:0]         line_code_cfg;
  logic               srrc_4sps_en_cfg;
  logic               gardner_ted_en_cfg;
  logic               fll_assist_en_cfg;
  logic signed [15:0] rx_freq_init_cfg;

  logic               s_axis_tx_tvalid;
  logic               s_axis_tx_tready;
  logic [7:0]         s_axis_tx_tdata;

  logic signed [11:0] tx_i_out, tx_q_out;
  logic               tx_iq_valid_out;

  logic signed [11:0] rx_i_in, rx_q_in;
  logic               rx_iq_valid_in;

  logic               rx_sym_valid_out;
  logic [7:0]         rx_sym_byte_out;
  logic signed [7:0]  wideband_pn_sample_out;
  logic               carrier_lock_out;
  logic               symbol_lock_out;
  logic [1:0]         gardner_strobe_phase_out;
  logic [31:0]        tx_nco_fcw_out;
  logic signed [15:0] rx_freq_est_out;
  logic               rx_soft_valid_out;
  logic signed [3:0]  rx_soft_llr_i_out;
  logic signed [3:0]  rx_soft_llr_q_out;

  ccsds_phy_modem u_modem (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .mod_mode_cfg             (mod_mode_cfg),
    .line_code_cfg            (line_code_cfg),
    .turnaround_xband_cfg     (1'b0),
    .turnaround_kaband_cfg    (2'd0),
    .pn_ranging_en_cfg        (1'b0),
    .srrc_4sps_en_cfg         (srrc_4sps_en_cfg),
    .gardner_ted_en_cfg       (gardner_ted_en_cfg),
    .fll_assist_en_cfg        (fll_assist_en_cfg),
    .rx_freq_init_cfg         (rx_freq_init_cfg),
    .tx_pn_chip_in            (1'b0),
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
    .rx_soft_llr_q_out        (rx_soft_llr_q_out)
  );

  // Convolutional (K=7, r=1/2) + Viterbi Codec for FEC=2
  logic              conv_tx_c1_unused, conv_tx_c2_unused, conv_tx_valid_unused;
  logic              conv_lc_c1_unused, conv_lc_c2_unused;
  logic signed [3:0] vit_c1_llr, vit_c2_llr;
  logic              vit_sym_valid;
  logic              vit_dec_bit, vit_dec_valid;

  ccsds_conv_viterbi_codec #(
    .TRACEBACK_DEPTH(35)
  ) u_conv_viterbi (
    .clk                  (clk),
    .rst_n                (rst_n),
    .c2_invert_en         (1'b1),
    .line_code_mode       (LINE_NRZ_L),
    .tx_bit_in            (1'b0),
    .tx_bit_valid_in      (1'b0),
    .tx_sym_c1_out        (conv_tx_c1_unused),
    .tx_sym_c2_out        (conv_tx_c2_unused),
    .tx_sym_valid_out     (conv_tx_valid_unused),
    .tx_line_coded_c1_out (conv_lc_c1_unused),
    .tx_line_coded_c2_out (conv_lc_c2_unused),
    .rx_sym_c1_llr_in     (vit_c1_llr),
    .rx_sym_c2_llr_in     (vit_c2_llr),
    .rx_sym_valid_in      (vit_sym_valid),
    .rx_dec_bit_out       (vit_dec_bit),
    .rx_dec_valid_out     (vit_dec_valid)
  );

  logic              conv_alt_tx_c1_u, conv_alt_tx_c2_u, conv_alt_tx_v_u;
  logic              conv_alt_lc_c1_u, conv_alt_lc_c2_u;
  logic signed [3:0] vit_alt_c1_llr, vit_alt_c2_llr;
  logic              vit_alt_sym_valid;
  logic              vit_alt_dec_bit, vit_alt_dec_valid;

  ccsds_conv_viterbi_codec #(
    .TRACEBACK_DEPTH(35)
  ) u_conv_viterbi_alt (
    .clk                  (clk),
    .rst_n                (rst_n),
    .c2_invert_en         (1'b1),
    .line_code_mode       (LINE_NRZ_L),
    .tx_bit_in            (1'b0),
    .tx_bit_valid_in      (1'b0),
    .tx_sym_c1_out        (conv_alt_tx_c1_u),
    .tx_sym_c2_out        (conv_alt_tx_c2_u),
    .tx_sym_valid_out     (conv_alt_tx_v_u),
    .tx_line_coded_c1_out (conv_alt_lc_c1_u),
    .tx_line_coded_c2_out (conv_alt_lc_c2_u),
    .rx_sym_c1_llr_in     (vit_alt_c1_llr),
    .rx_sym_c2_llr_in     (vit_alt_c2_llr),
    .rx_sym_valid_in      (vit_alt_sym_valid),
    .rx_dec_bit_out       (vit_alt_dec_bit),
    .rx_dec_valid_out     (vit_alt_dec_valid)
  );

  // ---------------------------------------------------------------------------
  // 4. 64-bit SplitMix64 PRNG & Double-Precision Box-Muller AWGN
  // ---------------------------------------------------------------------------
  logic [63:0] rng_state = 64'h9E37_79B9_7F4A_7C15;

  function automatic logic [63:0] next_u64();
    logic [63:0] z;
    rng_state = rng_state + 64'h9E37_79B9_7F4A_7C15;
    z = rng_state;
    z = (z ^ (z >> 30)) * 64'hBF58_476D_1CE4_E5B9;
    z = (z ^ (z >> 27)) * 64'h94D0_49BB_1331_11EB;
    z = z ^ (z >> 31);
    return z;
  endfunction

  function automatic real next_uniform();
    logic [63:0] u;
    u = next_u64() >> 11;
    return (real'(u) + 0.5) / 9007199254740992.0;
  endfunction

  function automatic void box_muller(output real g0, output real g1);
    real u1, u2, mag, ang;
    u1  = next_uniform();
    if (u1 < 1.0e-12) u1 = 1.0e-12;
    u2  = next_uniform();
    mag = $sqrt(-2.0 * $ln(u1));
    ang = 6.2831853071795864769 * u2;
    g0  = mag * $cos(ang);
    g1  = mag * $sin(ang);
  endfunction

  function automatic logic signed [11:0] clamp_s12(input real val);
    int iv;
    iv = $rtoi(val);
    if (iv > 2047)  iv = 2047;
    if (iv < -2048) iv = -2048;
    return iv[11:0];
  endfunction

  // ---------------------------------------------------------------------------
  // 5. ITU-T O.150 PRBS-15 Generator & Deterministic Frame Ring Buffer
  // ---------------------------------------------------------------------------
  logic [14:0] tx_prbs_sr     = 15'h7FFF;
  logic [5:0]  conv_sr_shadow = 6'd0;

  function automatic logic step_prbs15(inout logic [14:0] sr);
    logic fb;
    fb = sr[14] ^ sr[13];
    sr = {sr[13:0], fb};
    return fb;
  endfunction

  // 16-slot ring buffer holding transmitted 1,024-bit payloads for exact RX check
  logic [PAYLOAD_BITS-1:0] tx_frame_ring [0:15];
  int unsigned             tx_frame_seq = 0;

  // ---------------------------------------------------------------------------
  // 6. Channel Model State (2-Phase: Calibrate Eb -> Reset DUT -> Acquire CFO/Tau)
  // ---------------------------------------------------------------------------
  logic signed [11:0] tau_pipe_i [0:3];
  logic signed [11:0] tau_pipe_q [0:3];
  logic               tau_pipe_v [0:3];

  real cfo_phase_rad;
  real eb_meas;
  real sigma_iq;
  real energy_acc;
  logic [63:0] cal_samples   = 64'd0;
  bit          cal_done      = 1'b0;
  bit          meas_active   = 1'b0;

  // ---------------------------------------------------------------------------
  // 7. Framed TX Streamer: 48B 0x55 Preamble + Repeated [4B ASM + 128B Payload]
  // ---------------------------------------------------------------------------
  int unsigned preamble_bytes_left = PREAMBLE_BYTES;
  int unsigned tx_frame_byte_idx   = 0;
  logic [7:0]  fec2_tx_low_byte    = 8'd0;
  bit          fec2_tx_have_low    = 1'b0;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      s_axis_tx_tvalid    <= 1'b0;
      s_axis_tx_tdata     <= 8'h55;
      tx_prbs_sr          <= 15'h7FFF;
      conv_sr_shadow      <= 6'd0;
      preamble_bytes_left <= PREAMBLE_BYTES;
      tx_frame_byte_idx   <= 0;
      tx_frame_seq        <= 0;
      fec2_tx_low_byte    <= 8'd0;
      fec2_tx_have_low    <= 1'b0;
    end else begin
      if (!s_axis_tx_tvalid || s_axis_tx_tready) begin
        s_axis_tx_tvalid <= 1'b1;
        if (preamble_bytes_left > 0) begin
          // CCSDS alternating-symbol preamble: 0x33 (0011_0011) toggles both I & Q every symbol
          // for QPSK/OQPSK NRZ-L (0x55 is constant DC on I=0,Q=1 under NRZ-L); 0x55 toggles BPSK & NRZ-M.
          s_axis_tx_tdata     <= (((cfg_mod == 1) || (cfg_mod == 2)) && (cfg_lc == 0)) ? 8'h33 : 8'h55;
          preamble_bytes_left <= preamble_bytes_left - 1;
        end else if ((cfg_fec == 2) && fec2_tx_have_low) begin
          s_axis_tx_tdata  <= fec2_tx_low_byte;
          fec2_tx_have_low <= 1'b0;
        end else begin
          logic [7:0] info_b;
          if (tx_frame_byte_idx < 4) begin
            info_b            = CCSDS_ASM_WORD[31 - tx_frame_byte_idx*8 -: 8];
            tx_frame_byte_idx <= tx_frame_byte_idx + 1;
          end else begin
            int unsigned pbyte;
            int unsigned slot;
            pbyte = tx_frame_byte_idx - 4;
            slot  = tx_frame_seq % 16;
            for (int k = 7; k >= 0; k--) begin
              info_b[k] = step_prbs15(tx_prbs_sr);
            end
            tx_frame_ring[slot][PAYLOAD_BITS - 1 - pbyte*8 -: 8] <= info_b;
            if (tx_frame_byte_idx == (4 + PAYLOAD_BYTES - 1)) begin
              tx_frame_byte_idx <= 0;
              tx_frame_seq      <= tx_frame_seq + 1;
            end else begin
              tx_frame_byte_idx <= tx_frame_byte_idx + 1;
            end
          end

          if (cfg_fec == 2) begin
            logic [7:0] hi_b, lo_b;
            logic [5:0] sr_v;
            sr_v = conv_sr_shadow;
            for (int k = 0; k < 4; k++) begin
              logic inf;
              inf = info_b[7 - k];
              hi_b[7 - 2*k] = ^({inf, sr_v} & POLY_CONV_G1);
              hi_b[6 - 2*k] = ^({inf, sr_v} & POLY_CONV_G2) ^ 1'b1;
              sr_v = {inf, sr_v[5:1]};
            end
            for (int k = 0; k < 4; k++) begin
              logic inf;
              inf = info_b[3 - k];
              lo_b[7 - 2*k] = ^({inf, sr_v} & POLY_CONV_G1);
              lo_b[6 - 2*k] = ^({inf, sr_v} & POLY_CONV_G2) ^ 1'b1;
              sr_v = {inf, sr_v[5:1]};
            end
            conv_sr_shadow   <= sr_v;
            s_axis_tx_tdata  <= hi_b;
            fec2_tx_low_byte <= lo_b;
            fec2_tx_have_low <= 1'b1;
          end else begin
            s_axis_tx_tdata <= info_b;
          end
        end
      end
    end
  end

  // Channel & AWGN injection on every valid TX sample
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (int k = 0; k < 4; k++) begin
        tau_pipe_i[k] <= 12'sd0;
        tau_pipe_q[k] <= 12'sd0;
        tau_pipe_v[k] <= 1'b0;
      end
      rx_i_in        <= 12'sd0;
      rx_q_in        <= 12'sd0;
      rx_iq_valid_in <= 1'b0;
      cfo_phase_rad  <= 0.0;
      if (!cal_done) begin
        energy_acc  <= 0.0;
        eb_meas     <= 0.0;
        sigma_iq    <= 0.0;
        cal_samples <= 64'd0;
      end
    end else begin
      if (tx_iq_valid_out) begin
        tau_pipe_i[0] <= tx_i_out;
        tau_pipe_q[0] <= tx_q_out;
        tau_pipe_v[0] <= 1'b1;
        for (int k = 1; k < 4; k++) begin
          tau_pipe_i[k] <= tau_pipe_i[k - 1];
          tau_pipe_q[k] <= tau_pipe_q[k - 1];
          tau_pipe_v[k] <= tau_pipe_v[k - 1];
        end

        begin
          real si, sq, ri, rq, g0, g1, c, s;
          si = real'(tau_pipe_i[cfg_tau]);
          sq = real'(tau_pipe_q[cfg_tau]);

          if (!cal_done) begin
            if (cal_samples >= 64) begin
              energy_acc <= energy_acc + (si * si + sq * sq);
            end
            cal_samples <= cal_samples + 1;
            if (cal_samples == 4159) begin
              real sps_val, bps_val, code_rate, eb_lin, eb_n0_lin;
              sps_val   = (cfg_srrc != 0) ? 4.0 : 1.0;
              bps_val   = ((cfg_mod == 1) || (cfg_mod == 2)) ? 2.0 : 1.0;
              code_rate = (cfg_fec == 2) ? 0.5 : 1.0;
              eb_lin    = ((energy_acc / 4096.0) * sps_val) / (bps_val * code_rate);
              eb_n0_lin = 10.0 ** (real'(cfg_ebn0_x10) / 100.0);
              eb_meas   <= eb_lin;
              sigma_iq  <= $sqrt(eb_lin / (2.0 * eb_n0_lin));
              cal_done  <= 1'b1;
            end
            rx_i_in        <= tau_pipe_i[cfg_tau];
            rx_q_in        <= tau_pipe_q[cfg_tau];
            rx_iq_valid_in <= tau_pipe_v[cfg_tau];
          end else if (meas_active) begin
            c  = $cos(cfo_phase_rad);
            s  = $sin(cfo_phase_rad);
            ri = si * c - sq * s;
            rq = si * s + sq * c;
            cfo_phase_rad <= cfo_phase_rad + (real'(cfg_cfo_step) * 6.2831853071795864769 / 65536.0);

            box_muller(g0, g1);
            rx_i_in        <= clamp_s12(ri + sigma_iq * g0);
            rx_q_in        <= clamp_s12(rq + sigma_iq * g1);
            rx_iq_valid_in <= tau_pipe_v[cfg_tau];
          end else begin
            rx_i_in        <= 12'sd0;
            rx_q_in        <= 12'sd0;
            rx_iq_valid_in <= 1'b0;
          end
        end
      end else begin
        rx_iq_valid_in <= 1'b0;
      end
    end
  end

  // Feed true 4-bit soft LLRs from modem into dual (even/odd or 0/90-deg) Viterbi decoders when FEC=2
  logic signed [3:0] fec2_prev_llr      = 4'sd0;
  bit                fec2_have_prev_llr = 1'b0;
  bit                fec2_sym_parity    = 1'b0;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      vit_sym_valid      <= 1'b0;
      vit_c1_llr         <= 4'sd0;
      vit_c2_llr         <= 4'sd0;
      vit_alt_sym_valid  <= 1'b0;
      vit_alt_c1_llr     <= 4'sd0;
      vit_alt_c2_llr     <= 4'sd0;
      fec2_prev_llr      <= 4'sd0;
      fec2_have_prev_llr <= 1'b0;
      fec2_sym_parity    <= 1'b0;
    end else begin
      vit_sym_valid     <= 1'b0;
      vit_alt_sym_valid <= 1'b0;
      if ((cfg_fec == 2) && meas_active && rx_soft_valid_out) begin
        if ((cfg_mod == 1) || (cfg_mod == 2)) begin
          // QPSK/OQPSK: 1 dibit (I,Q) per symbol; even branch handles 0/180 deg, alt handles 90/270 deg
          vit_c1_llr        <= rx_soft_llr_i_out;
          vit_c2_llr        <= rx_soft_llr_q_out;
          vit_sym_valid     <= 1'b1;
          vit_alt_c1_llr    <= -rx_soft_llr_q_out;
          vit_alt_c2_llr    <= rx_soft_llr_i_out;
          vit_alt_sym_valid <= 1'b1;
        end else begin
          // BPSK/PCM-PM: 1 soft LLR per symbol; even pairs (0,1),(2,3) and alt pairs (1,2),(3,4)
          if (fec2_have_prev_llr) begin
            if (fec2_sym_parity) begin
              vit_c1_llr    <= fec2_prev_llr;
              vit_c2_llr    <= rx_soft_llr_i_out;
              vit_sym_valid <= 1'b1;
            end else begin
              vit_alt_c1_llr    <= fec2_prev_llr;
              vit_alt_c2_llr    <= rx_soft_llr_i_out;
              vit_alt_sym_valid <= 1'b1;
            end
          end
          fec2_prev_llr      <= rx_soft_llr_i_out;
          fec2_have_prev_llr <= 1'b1;
          fec2_sym_parity    <= ~fec2_sym_parity;
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // 8. Framed ASM Correlator + 2/4-Way (+OQPSK Staggered) Phase Resolver
  // ---------------------------------------------------------------------------
  // Rotations 0..3: standard QPSK (0, 90, 180, 270 deg)
  // Rotations 4..5: OQPSK 90/270 deg where Ts/2 stagger shifts I vs Q by 1 dibit:
  //   rot=4 -> pair (b_q_prev, b_i_cur) [or (~b_q_prev, b_i_cur) for NRZ-L]
  //   rot=5 -> pair (b_q_cur,  b_i_prev) [or (b_q_cur, ~b_i_prev) for NRZ-L]
  logic [33:0]             rx_asm_sr;
  logic [PAYLOAD_BITS+1:0] rx_pay_buf; // +2 bits prefix for OQPSK staggered Q_{k-1}
  int unsigned             rx_bit_in_frame = 0;
  int unsigned             rx_frame_seq    = 0;
  bit                      rx_asm_locked   = 1'b0;
  bit                      rx_seq_aligned  = 1'b0;
  int unsigned             rx_locked_rot   = 0;
  int unsigned             rx_asm_miss_cnt = 0;
  logic [63:0]             rx_warmup_bits  = 64'd0;
  logic [63:0]             measured_bits   = 64'd0;
  logic [63:0]             err_bits        = 64'd0;
  bit                      lock_failed     = 1'b0;

  function automatic void map_dibit(
    input  logic        b0_cur,
    input  logic        b1_cur,
    input  logic        b0_prev,
    input  logic        b1_prev,
    input  int unsigned rot,
    input  bit          is_nrzm,
    output logic        o0,
    output logic        o1
  );
    if (is_nrzm) begin
      case (rot)
        1, 3:    begin o0 = b1_cur;  o1 = b0_cur;  end
        4:       begin o0 = b1_prev; o1 = b0_cur;  end
        5:       begin o0 = b1_cur;  o1 = b0_prev; end
        default: begin o0 = b0_cur;  o1 = b1_cur;  end
      endcase
    end else begin
      case (rot)
        0:       begin o0 = b0_cur;   o1 = b1_cur;   end
        1:       begin o0 = ~b1_cur;  o1 = b0_cur;   end
        2:       begin o0 = ~b0_cur;  o1 = ~b1_cur;  end
        3:       begin o0 = b1_cur;   o1 = ~b0_cur;  end
        4:       begin o0 = ~b1_prev; o1 = b0_cur;   end
        5:       begin o0 = b1_prev;  o1 = ~b0_cur;  end
        6:       begin o0 = ~b1_cur;  o1 = b0_prev;  end
        7:       begin o0 = b1_cur;   o1 = ~b0_prev; end
        default: begin o0 = b0_cur;   o1 = b1_cur;   end
      endcase
    end
  endfunction

  function automatic logic [31:0] rotate_word34(
    input logic [33:0] w34,
    input int unsigned rot,
    input bit          is_qpsk,
    input bit          is_nrzm
  );
    logic [31:0] res;
    if (!is_qpsk) begin
      res = (rot == 2) ? (~w34[31:0]) : w34[31:0];
    end else begin
      for (int k = 31; k >= 1; k = k - 2) begin
        logic o0, o1;
        map_dibit(w34[k], w34[k - 1], w34[k + 2], w34[k + 1], rot, is_nrzm, o0, o1);
        res[k]     = o0;
        res[k - 1] = o1;
      end
    end
    return res;
  endfunction

  function automatic int unsigned popcount32(input logic [31:0] v);
    int unsigned c;
    c = 0;
    for (int i = 0; i < 32; i++) c = c + {31'd0, v[i]};
    return c;
  endfunction

  function automatic int unsigned best_asm_rot(
    input  logic [33:0] sr34,
    input  bit          is_qpsk,
    input  bit          is_oqpsk,
    input  bit          is_nrzm,
    output int unsigned best_dist
  );
    int unsigned b_rot;
    int unsigned b_dst;
    int unsigned max_r;
    b_rot = 0;
    b_dst = 32;
    max_r = is_oqpsk ? (is_nrzm ? 6 : 8) : 4;
    for (int unsigned r = 0; r < max_r; r++) begin
      if (is_qpsk || (r == 0) || (r == 2)) begin
        logic [31:0] cand;
        int unsigned d;
        cand = rotate_word34(sr34, r, is_qpsk, is_nrzm);
        d    = popcount32(cand ^ CCSDS_ASM_WORD);
        if (d < b_dst) begin
          b_dst = d;
          b_rot = r;
        end
      end
    end
    best_dist = b_dst;
    return b_rot;
  endfunction

  task automatic score_completed_frame(input int unsigned rot, input bit is_qpsk, input bit is_nrzm);
    int unsigned best_slot;
    int unsigned best_errs;
    if (!rx_seq_aligned) begin
      best_slot = 0;
      best_errs = PAYLOAD_BITS + 1;
      for (int unsigned s = 0; s < 16; s++) begin
        if (s < tx_frame_seq) begin
          int unsigned e;
          e = 0;
          for (int k = 0; k < PAYLOAD_BITS; k++) begin
            logic rbit;
            if (!is_qpsk) begin
              rbit = (rot == 2) ? (~rx_pay_buf[k]) : rx_pay_buf[k];
            end else begin
              logic o0, o1;
              int   even_k;
              even_k = (k / 2) * 2;
              map_dibit(
                rx_pay_buf[even_k + 1], rx_pay_buf[even_k],
                rx_pay_buf[even_k + 3], rx_pay_buf[even_k + 2],
                rot, is_nrzm, o0, o1
              );
              rbit = ((k % 2) == 1) ? o0 : o1;
            end
            if (rbit !== tx_frame_ring[s][k]) e = e + 1;
          end
          if (e < best_errs) begin
            best_errs = e;
            best_slot = s;
          end
        end
      end
      if (cfg_dbg_frames != 0)
        $display("[DBG-FRAME] FIRST seq=%0d errs=%0d rot=%0d car_lock=%0d sym_lock=%0d fll_done=%0d settle=%0d freq=%0d pre_freq=%0d g_ph=%0d g_mu=%0d oq_hang=%0d",
                 best_slot, best_errs, rot, carrier_lock_out, symbol_lock_out,
                 u_modem.fll_done_q, u_modem.car_trk_settle_q, rx_freq_est_out,
                 u_modem.pre_freq_q16, gardner_strobe_phase_out, u_modem.gardner_mu_q,
                 u_modem.oq_hang_cnt_q);
      // v2.43.64: Only latch TX ring-buffer slot alignment once payload actually matches
      // a transmitted frame (<25% BER); latching on ~50% random noise from a premature
      // mid-pull-in ASM_LOCK permanently misaligned all subsequent clean locked frames.
      if (best_errs < (PAYLOAD_BITS / 4)) begin
        rx_frame_seq   = best_slot + 1;
        rx_seq_aligned = 1'b1;
        measured_bits  = measured_bits + PAYLOAD_BITS;
        err_bits       = err_bits + best_errs;
      end
    end else begin
      int unsigned slot;
      int unsigned e;
      slot = rx_frame_seq % 16;
      e    = 0;
      for (int k = 0; k < PAYLOAD_BITS; k++) begin
        logic rbit;
        if (!is_qpsk) begin
          rbit = (rot == 2) ? (~rx_pay_buf[k]) : rx_pay_buf[k];
        end else begin
          logic o0, o1;
          int   even_k;
          even_k = (k / 2) * 2;
          map_dibit(
            rx_pay_buf[even_k + 1], rx_pay_buf[even_k],
            rx_pay_buf[even_k + 3], rx_pay_buf[even_k + 2],
            rot, is_nrzm, o0, o1
          );
          rbit = ((k % 2) == 1) ? o0 : o1;
        end
        if (rbit !== tx_frame_ring[slot][k]) e = e + 1;
      end
      if ((cfg_dbg_frames != 0) && (e > 50))
        $display("[DBG-FRAME] HIGH_ERR seq=%0d errs=%0d rot=%0d car_lock=%0d sym_lock=%0d fll_done=%0d settle=%0d freq=%0d pre_freq=%0d g_ph=%0d g_mu=%0d oq_hang=%0d",
                 rx_frame_seq, e, rot, carrier_lock_out, symbol_lock_out,
                 u_modem.fll_done_q, u_modem.car_trk_settle_q, rx_freq_est_out,
                 u_modem.pre_freq_q16, gardner_strobe_phase_out, u_modem.gardner_mu_q,
                 u_modem.oq_hang_cnt_q);
      rx_frame_seq  = rx_frame_seq + 1;
      measured_bits = measured_bits + PAYLOAD_BITS;
      err_bits      = err_bits + e;
    end
  endtask

  task automatic push_rx_bit(input logic b_in, input bit is_qpsk, input bit is_oqpsk, input bit is_nrzm);
    if (!meas_active) return;
    if (rx_warmup_bits < 320) begin
      rx_warmup_bits = rx_warmup_bits + 1;
      return;
    end

    rx_asm_sr = {rx_asm_sr[32:0], b_in};

    if (!rx_asm_locked) begin
      if (!is_qpsk || ((rx_warmup_bits % 2) == 1)) begin
        int unsigned dist_v;
        int unsigned rot_v;
        rot_v = best_asm_rot(rx_asm_sr, is_qpsk, is_oqpsk, is_nrzm, dist_v);
        if (dist_v <= 4) begin
          rx_asm_locked   = 1'b1;
          rx_locked_rot   = rot_v;
          rx_asm_miss_cnt = 0;
          rx_bit_in_frame = 32;
          rx_pay_buf[PAYLOAD_BITS + 1] = rx_asm_sr[1];
          rx_pay_buf[PAYLOAD_BITS]     = rx_asm_sr[0];
          if (cfg_dbg_frames != 0)
            $display("[DBG-FRAME] ASM_LOCK warmup_bits=%0d dist=%0d rot=%0d car_lock=%0d sym_lock=%0d fll_done=%0d freq=%0d pre_freq=%0d g_ph=%0d g_mu=%0d",
                     rx_warmup_bits, dist_v, rot_v, carrier_lock_out, symbol_lock_out,
                     u_modem.fll_done_q, rx_freq_est_out, u_modem.pre_freq_q16,
                     gardner_strobe_phase_out, u_modem.gardner_mu_q);
        end
      end
      rx_warmup_bits = rx_warmup_bits + 1;
    end else begin
      if (rx_bit_in_frame < 32) begin
        rx_bit_in_frame = rx_bit_in_frame + 1;
        if (rx_bit_in_frame == 32) begin
          int unsigned dist_v;
          int unsigned new_rot;
          new_rot = best_asm_rot(rx_asm_sr, is_qpsk, is_oqpsk, is_nrzm, dist_v);
          if ((cfg_dbg_frames != 0) && ((dist_v > 4) || (new_rot != rx_locked_rot)))
            $display("[DBG-FRAME] ASM_CHG seq=%0d dist=%0d rot=%0d->%0d car_lock=%0d fll_done=%0d settle=%0d freq=%0d g_ph=%0d g_mu=%0d oq_hang=%0d",
                     rx_frame_seq, dist_v, rx_locked_rot, new_rot, carrier_lock_out,
                     u_modem.fll_done_q, u_modem.car_trk_settle_q, rx_freq_est_out,
                     gardner_strobe_phase_out, u_modem.gardner_mu_q, u_modem.oq_hang_cnt_q);
          rx_locked_rot = new_rot;
          if (dist_v <= 6) begin
            rx_asm_miss_cnt = 0;
            rx_pay_buf[PAYLOAD_BITS + 1] = rx_asm_sr[1];
            rx_pay_buf[PAYLOAD_BITS]     = rx_asm_sr[0];
          end else begin
            rx_asm_miss_cnt = rx_asm_miss_cnt + 1;
            if (rx_asm_miss_cnt >= 2) begin
              rx_asm_locked   = 1'b0;
              rx_seq_aligned  = 1'b0;
              rx_asm_miss_cnt = 0;
              rx_bit_in_frame = 0;
            end else begin
              rx_pay_buf[PAYLOAD_BITS + 1] = rx_asm_sr[1];
              rx_pay_buf[PAYLOAD_BITS]     = rx_asm_sr[0];
            end
          end
        end
      end else begin
        int unsigned pidx;
        pidx = rx_bit_in_frame - 32;
        rx_pay_buf[PAYLOAD_BITS - 1 - pidx] = b_in;
        rx_bit_in_frame = rx_bit_in_frame + 1;
        if (rx_bit_in_frame == FRAME_BITS) begin
          score_completed_frame(rx_locked_rot, is_qpsk, is_nrzm);
          rx_bit_in_frame = 0;
        end
      end
    end
  endtask

  bit          vit_branch_locked = 1'b0;
  bit          vit_use_alt       = 1'b0;
  logic [31:0] vit_asm_sr_even   = 32'd0;
  logic [31:0] vit_asm_sr_alt    = 32'd0;
  int unsigned vit_warmup_bits   = 0;

  always @(posedge clk) begin
    if (!rst_n) begin
      rx_asm_sr         = 34'd0;
      rx_pay_buf        = '0;
      rx_bit_in_frame   = 0;
      rx_frame_seq      = 0;
      rx_asm_locked     = 1'b0;
      rx_seq_aligned    = 1'b0;
      rx_locked_rot     = 0;
      rx_asm_miss_cnt   = 0;
      rx_warmup_bits    = 64'd0;
      measured_bits     = 64'd0;
      err_bits          = 64'd0;
      vit_branch_locked = 1'b0;
      vit_use_alt       = 1'b0;
      vit_asm_sr_even   = 32'd0;
      vit_asm_sr_alt    = 32'd0;
      vit_warmup_bits   = 0;
    end else if (meas_active && cfg_fec == 0 && rx_sym_valid_out) begin
      bit is_qpsk_mode;
      bit is_oqpsk_mode;
      bit is_nrzm_mode;
      is_qpsk_mode  = (cfg_mod == 1) || (cfg_mod == 2);
      is_oqpsk_mode = (cfg_mod == 2);
      is_nrzm_mode  = (cfg_lc == 1);
      for (int k = 7; k >= 0; k--) begin
        push_rx_bit(rx_sym_byte_out[k], is_qpsk_mode, is_oqpsk_mode, is_nrzm_mode);
      end
    end else if (meas_active && cfg_fec == 2) begin
      if (!vit_branch_locked) begin
        int unsigned d_even, r_even, d_alt, r_alt;
        if (vit_dec_valid) begin
          vit_asm_sr_even = {vit_asm_sr_even[30:0], vit_dec_bit};
          vit_warmup_bits = vit_warmup_bits + 1;
          if (vit_warmup_bits >= 200) begin
            r_even = best_asm_rot({2'b00, vit_asm_sr_even}, 1'b0, 1'b0, 1'b0, d_even);
            if (d_even <= 2) begin
              vit_branch_locked = 1'b1;
              vit_use_alt       = 1'b0;
              rx_asm_sr         = {2'b00, vit_asm_sr_even};
              rx_asm_locked     = 1'b1;
              rx_locked_rot     = r_even;
              rx_asm_miss_cnt   = 0;
              rx_bit_in_frame   = 32;
              rx_warmup_bits    = 64'd320;
            end
          end
        end
        if (!vit_branch_locked && vit_alt_dec_valid) begin
          vit_asm_sr_alt = {vit_asm_sr_alt[30:0], vit_alt_dec_bit};
          if (vit_warmup_bits >= 200) begin
            r_alt = best_asm_rot({2'b00, vit_asm_sr_alt}, 1'b0, 1'b0, 1'b0, d_alt);
            if (d_alt <= 2) begin
              vit_branch_locked = 1'b1;
              vit_use_alt       = 1'b1;
              rx_asm_sr         = {2'b00, vit_asm_sr_alt};
              rx_asm_locked     = 1'b1;
              rx_locked_rot     = r_alt;
              rx_asm_miss_cnt   = 0;
              rx_bit_in_frame   = 32;
              rx_warmup_bits    = 64'd320;
            end
          end
        end
      end else begin
        if (!vit_use_alt && vit_dec_valid) begin
          push_rx_bit(vit_dec_bit, 1'b0, 1'b0, 1'b0);
        end else if (vit_use_alt && vit_alt_dec_valid) begin
          push_rx_bit(vit_alt_dec_bit, 1'b0, 1'b0, 1'b0);
        end
        if (!rx_asm_locked) begin
          vit_branch_locked = 1'b0;
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // 9. Main Benchmark Control & JSON Result Emission
  // ---------------------------------------------------------------------------
  initial begin
    logic [63:0] cycle_cnt;
    logic [63:0] max_cycles;
    int          dummy;

    dummy = $value$plusargs("MOD=%d", cfg_mod);
    dummy = $value$plusargs("LC=%d", cfg_lc);
    dummy = $value$plusargs("SRRC=%d", cfg_srrc);
    dummy = $value$plusargs("GARDNER=%d", cfg_gardner);
    dummy = $value$plusargs("FEC=%d", cfg_fec);
    dummy = $value$plusargs("EBN0_X10=%d", cfg_ebn0_x10);
    dummy = $value$plusargs("CFO_STEP=%d", cfg_cfo_step);
    dummy = $value$plusargs("TAU=%d", cfg_tau);
    dummy = $value$plusargs("MIN_BITS=%d", cfg_min_bits);
    dummy = $value$plusargs("MAX_BITS=%d", cfg_max_bits);
    dummy = $value$plusargs("TARGET_ERRS=%d", cfg_target_errs);
    dummy = $value$plusargs("SEED=%d", cfg_seed);
    dummy = $value$plusargs("DEBUG_FRAME_ERRS=%d", cfg_dbg_frames);

    rng_state = 64'h9E37_79B9_7F4A_7C15 ^ (64'(cfg_seed) * 64'hBF58_476D_1CE4_E5B9);

    mod_mode_cfg       = cfg_mod[1:0];
    line_code_cfg      = cfg_lc[1:0];
    srrc_4sps_en_cfg   = cfg_srrc[0];
    gardner_ted_en_cfg = (cfg_srrc != 0) ? cfg_gardner[0] : 1'b0;
    fll_assist_en_cfg  = 1'b1;
    rx_freq_init_cfg   = 16'sd0;

    // Phase 1: Calibrate exact TX waveform Eb over 4096 samples
    meas_active = 1'b0;
    rst_n       = 1'b0;
    repeat (20) @(posedge clk);
    rst_n = 1'b1;
    while (!cal_done) @(posedge clk);

    // Phase 2: Clean DUT reset so FLL-Costas + Gardner acquire CFO & tau on 48B preamble from sample 0
    rst_n = 1'b0;
    repeat (20) @(posedge clk);
    meas_active = 1'b1;
    rst_n       = 1'b1;

    cycle_cnt  = 0;
    max_cycles = cfg_max_bits * 16 + 250000;

    forever begin
      @(posedge clk);
      cycle_cnt++;
      if (measured_bits >= cfg_max_bits) break;
      if ((measured_bits >= cfg_min_bits) && (err_bits >= cfg_target_errs)) break;
      if (cycle_cnt >= max_cycles) begin
        lock_failed = !rx_asm_locked || !rx_seq_aligned;
        break;
      end
    end

    begin
      real ber_val, ebn0_db;
      ebn0_db = real'(cfg_ebn0_x10) / 10.0;
      ber_val = (measured_bits > 0) ? (real'(err_bits) / real'(measured_bits)) : 0.5;
      $display("BENCHMARK_RESULT: {\"mod\":%0d,\"lc\":%0d,\"srrc\":%0d,\"fec\":%0d,\"ebn0_db\":%.2f,\"cfo_step\":%0d,\"tau\":%0d,\"bits\":%0d,\"errors\":%0d,\"ber\":%.8e,\"eb_meas\":%.2f,\"sigma_iq\":%.4f,\"carrier_lock\":%0d,\"symbol_lock\":%0d,\"lock_failed\":%0d}",
        cfg_mod, cfg_lc, cfg_srrc, cfg_fec, ebn0_db, cfg_cfo_step, cfg_tau,
        measured_bits, err_bits, ber_val, eb_meas, sigma_iq, carrier_lock_out, symbol_lock_out, lock_failed);
    end

    $finish;
  end

endmodule
