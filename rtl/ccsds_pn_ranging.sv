//=============================================================================
// File Name   : ccsds_pn_ranging.sv
// Project     : CCSDS-SAT-TTC-IP (Spacecraft Flight TT&C & Hardware EGSE IP)
// Standard    : CCSDS 414.1-B-3 (Pseudo-Noise (PN) Ranging Systems)
// Description : Wideband T2B / T4B Weighted-Voting Balanced PN Ranging
//               Correlator & Regenerative Turnaround Generator:
//                 - 6-Component PN Code Bank (Lengths L1=2, L2=7, L3=11,
//                   L4=15, L5=19, L6=23; Total Composite Period = 1,009,470 chips)
//                 - Selectable T4B (4*C1 + C2 + C3 + C4 + C5 + C6) or
//                   T2B (2*C1 + C2 + C3 + C4 + C5 + C6) weighted majority vote
//                   computed via a 2-LUT 3-bit popcount and registered lookahead
//                   output tx_pn_chip_q (Fix CR-12).
//                 - Fixed-length integrate-and-dump correlator (INTEG_CHIPS)
//                   with port-derived non-overflowing signed accumulators
//                   (ACC_W = $bits(rx_chip_sample_in) + $clog2(INTEG_CHIPS) + 1),
//                   epoch-scaled lock thresholds, per-epoch lock retraction on
//                   noise/signal loss, and 1-chip-per-epoch serial phase search
//                   for unlocked C2..C6 components.
//=============================================================================
`timescale 1ns / 1ps

module ccsds_pn_ranging
  import ccsds_pkg::*;
#(
  parameter int unsigned  INTEG_CHIPS    = 1024,
  parameter logic [15:0]  LOCK_THRESHOLD = 16'd64 // Retained for legacy parameter compatibility
) (
  input  logic               clk,
  input  logic               rst_n,

  // Control & Mode Configuration
  input  logic               pn_ranging_en_cfg,
  input  logic               t4b_mode_cfg,
  input  logic               chip_en_in,

  // Wideband Rx Phase-Error Input from Costas Loop (Bypasses Narrowband TC Path)
  input  logic signed [7:0]  rx_chip_sample_in,

  // Regenerated Clean PN Chip Output to Downlink Phase Modulator
  output logic                     tx_pn_chip_out,
  output logic                     pn_c1_locked_out,
  output logic                     pn_all_locked_out,
  output logic [19:0]              composite_epoch_idx_out
);

  localparam int SAMP_W = $bits(rx_chip_sample_in);
  localparam int EPOCH_W = (INTEG_CHIPS > 1) ? $clog2(INTEG_CHIPS) : 1;
  // Carry +1 spare sign/headroom bit per review constraint
  localparam int ACC_W  = SAMP_W + EPOCH_W + 1;

  // Maximum possible coherent correlation for N=INTEG_CHIPS at full-scale |sample| = 2^(SAMP_W-1)
  localparam logic signed [ACC_W-1:0] MAX_CORR  = ACC_W'(INTEG_CHIPS) <<< (SAMP_W - 1);
  // C1 threshold = 12.5% of MAX_CORR (16,384 for N=1024, 8-bit sample; ~8.5 sigma AWGN rejection)
  localparam logic signed [ACC_W-1:0] C1_THRESH = MAX_CORR >>> 3;
  // C2..C6 thresholds: 3/128 (~2.34%) for T4B, 1/16 (6.25%) for T2B (sidelobe-free up to full scale)
  localparam logic signed [ACC_W-1:0] CK_THRESH_T4B = (MAX_CORR * 3) >>> 7;
  localparam logic signed [ACC_W-1:0] CK_THRESH_T2B = MAX_CORR >>> 4;

  localparam logic [1:0]  SEQ_C1 = 2'b10;
  localparam logic [6:0]  SEQ_C2 = 7'b1110010;
  localparam logic [10:0] SEQ_C3 = 11'b11100010110;
  localparam logic [14:0] SEQ_C4 = 15'b111100010011010;
  localparam logic [18:0] SEQ_C5 = 19'b1111010100001101100;
  localparam logic [22:0] SEQ_C6 = 23'b11111010110011001010000;

  logic [0:0]  idx_c1_q, nxt_idx_c1;
  logic [2:0]  idx_c2_q, nxt_idx_c2;
  logic [3:0]  idx_c3_q, nxt_idx_c3;
  logic [3:0]  idx_c4_q, nxt_idx_c4;
  logic [4:0]  idx_c5_q, nxt_idx_c5;
  logic [4:0]  idx_c6_q, nxt_idx_c6;
  logic [19:0] composite_idx_q;
  logic [EPOCH_W-1:0] integ_cnt_q;

  logic signed [ACC_W-1:0] corr_c1_q, corr_c2_q, corr_c3_q, corr_c4_q, corr_c5_q, corr_c6_q;
  logic                    c1_lock_q, c2_lock_q, c3_lock_q, c4_lock_q, c5_lock_q, c6_lock_q, all_lock_q;
  logic                    slip_c2_q, slip_c3_q, slip_c4_q, slip_c5_q, slip_c6_q;
  logic                    tx_pn_chip_q;

  logic c1_bit, c2_bit, c3_bit, c4_bit, c5_bit, c6_bit;
  logic nxt_c1_bit, nxt_c2_bit, nxt_c3_bit, nxt_c4_bit, nxt_c5_bit, nxt_c6_bit;
  logic [2:0] nxt_cnt5;
  logic       nxt_tx_pn_chip;

  assign c1_bit = SEQ_C1[1 - idx_c1_q];
  assign c2_bit = SEQ_C2[6 - idx_c2_q];
  assign c3_bit = SEQ_C3[10 - idx_c3_q];
  assign c4_bit = SEQ_C4[14 - idx_c4_q];
  assign c5_bit = SEQ_C5[18 - idx_c5_q];
  assign c6_bit = SEQ_C6[22 - idx_c6_q];

  always_comb begin
    if (!pn_ranging_en_cfg) begin
      nxt_idx_c1 = 1'd0;
      nxt_idx_c2 = 3'd0;
      nxt_idx_c3 = 4'd0;
      nxt_idx_c4 = 4'd0;
      nxt_idx_c5 = 5'd0;
      nxt_idx_c6 = 5'd0;
    end else if (chip_en_in) begin
      nxt_idx_c1 = (idx_c1_q == 1'd1)  ? 1'd0 : (idx_c1_q + 1'd1);
      nxt_idx_c2 = slip_c2_q ? idx_c2_q : ((idx_c2_q == 3'd6)  ? 3'd0 : (idx_c2_q + 3'd1));
      nxt_idx_c3 = slip_c3_q ? idx_c3_q : ((idx_c3_q == 4'd10) ? 4'd0 : (idx_c3_q + 4'd1));
      nxt_idx_c4 = slip_c4_q ? idx_c4_q : ((idx_c4_q == 4'd14) ? 4'd0 : (idx_c4_q + 4'd1));
      nxt_idx_c5 = slip_c5_q ? idx_c5_q : ((idx_c5_q == 5'd18) ? 5'd0 : (idx_c5_q + 5'd1));
      nxt_idx_c6 = slip_c6_q ? idx_c6_q : ((idx_c6_q == 5'd22) ? 5'd0 : (idx_c6_q + 5'd1));
    end else begin
      nxt_idx_c1 = idx_c1_q;
      nxt_idx_c2 = idx_c2_q;
      nxt_idx_c3 = idx_c3_q;
      nxt_idx_c4 = idx_c4_q;
      nxt_idx_c5 = idx_c5_q;
      nxt_idx_c6 = idx_c6_q;
    end

    nxt_c1_bit = SEQ_C1[1 - nxt_idx_c1];
    nxt_c2_bit = SEQ_C2[6 - nxt_idx_c2];
    nxt_c3_bit = SEQ_C3[10 - nxt_idx_c3];
    nxt_c4_bit = SEQ_C4[14 - nxt_idx_c4];
    nxt_c5_bit = SEQ_C5[18 - nxt_idx_c5];
    nxt_c6_bit = SEQ_C6[22 - nxt_idx_c6];

    // 3-bit LUT popcount of C2..C6 replaces 32-bit int signed adder chain
    nxt_cnt5 = 3'(nxt_c2_bit) + 3'(nxt_c3_bit) + 3'(nxt_c4_bit) + 3'(nxt_c5_bit) + 3'(nxt_c6_bit);
    if (t4b_mode_cfg) begin
      nxt_tx_pn_chip = nxt_c1_bit ? (nxt_cnt5 >= 3'd1) : (nxt_cnt5 == 3'd5);
    end else begin
      nxt_tx_pn_chip = nxt_c1_bit ? (nxt_cnt5 >= 3'd2) : (nxt_cnt5 >= 3'd4);
    end
  end

  assign tx_pn_chip_out          = tx_pn_chip_q;
  assign pn_c1_locked_out        = c1_lock_q;
  assign pn_all_locked_out       = all_lock_q;
  assign composite_epoch_idx_out = composite_idx_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      idx_c1_q        <= 1'd0;
      idx_c2_q        <= 3'd0;
      idx_c3_q        <= 4'd0;
      idx_c4_q        <= 4'd0;
      idx_c5_q        <= 5'd0;
      idx_c6_q        <= 5'd0;
      composite_idx_q <= 20'd0;
      integ_cnt_q     <= {EPOCH_W{1'b0}};
      corr_c1_q       <= {ACC_W{1'b0}};
      corr_c2_q       <= {ACC_W{1'b0}};
      corr_c3_q       <= {ACC_W{1'b0}};
      corr_c4_q       <= {ACC_W{1'b0}};
      corr_c5_q       <= {ACC_W{1'b0}};
      corr_c6_q       <= {ACC_W{1'b0}};
      c1_lock_q       <= 1'b0;
      c2_lock_q       <= 1'b0;
      c3_lock_q       <= 1'b0;
      c4_lock_q       <= 1'b0;
      c5_lock_q       <= 1'b0;
      c6_lock_q       <= 1'b0;
      all_lock_q      <= 1'b0;
      slip_c2_q       <= 1'b0;
      slip_c3_q       <= 1'b0;
      slip_c4_q       <= 1'b0;
      slip_c5_q       <= 1'b0;
      slip_c6_q       <= 1'b0;
      tx_pn_chip_q    <= 1'b1;
    end else if (!pn_ranging_en_cfg) begin
      idx_c1_q        <= 1'd0;
      idx_c2_q        <= 3'd0;
      idx_c3_q        <= 4'd0;
      idx_c4_q        <= 4'd0;
      idx_c5_q        <= 5'd0;
      idx_c6_q        <= 5'd0;
      composite_idx_q <= 20'd0;
      integ_cnt_q     <= {EPOCH_W{1'b0}};
      corr_c1_q       <= {ACC_W{1'b0}};
      corr_c2_q       <= {ACC_W{1'b0}};
      corr_c3_q       <= {ACC_W{1'b0}};
      corr_c4_q       <= {ACC_W{1'b0}};
      corr_c5_q       <= {ACC_W{1'b0}};
      corr_c6_q       <= {ACC_W{1'b0}};
      c1_lock_q       <= 1'b0;
      c2_lock_q       <= 1'b0;
      c3_lock_q       <= 1'b0;
      c4_lock_q       <= 1'b0;
      c5_lock_q       <= 1'b0;
      c6_lock_q       <= 1'b0;
      all_lock_q      <= 1'b0;
      slip_c2_q       <= 1'b0;
      slip_c3_q       <= 1'b0;
      slip_c4_q       <= 1'b0;
      slip_c5_q       <= 1'b0;
      slip_c6_q       <= 1'b0;
      tx_pn_chip_q    <= 1'b1;
    end else begin
      idx_c1_q     <= nxt_idx_c1;
      idx_c2_q     <= nxt_idx_c2;
      idx_c3_q     <= nxt_idx_c3;
      idx_c4_q     <= nxt_idx_c4;
      idx_c5_q     <= nxt_idx_c5;
      idx_c6_q     <= nxt_idx_c6;
      tx_pn_chip_q <= nxt_tx_pn_chip;

      if (chip_en_in) begin
        logic signed [ACC_W-1:0] samp_ext;
        logic signed [ACC_W-1:0] sum_c1, sum_c2, sum_c3, sum_c4, sum_c5, sum_c6;
        logic signed [ACC_W-1:0] abs_c1, abs_c2, abs_c3, abs_c4, abs_c5, abs_c6;
        logic signed [ACC_W-1:0] ck_thresh;
        logic                    c1_hit, c2_hit, c3_hit, c4_hit, c5_hit, c6_hit;

        samp_ext = {{(ACC_W - SAMP_W){rx_chip_sample_in[SAMP_W-1]}}, rx_chip_sample_in};

        sum_c1 = corr_c1_q + (c1_bit ? samp_ext : -samp_ext);
        sum_c2 = corr_c2_q + (c2_bit ? samp_ext : -samp_ext);
        sum_c3 = corr_c3_q + (c3_bit ? samp_ext : -samp_ext);
        sum_c4 = corr_c4_q + (c4_bit ? samp_ext : -samp_ext);
        sum_c5 = corr_c5_q + (c5_bit ? samp_ext : -samp_ext);
        sum_c6 = corr_c6_q + (c6_bit ? samp_ext : -samp_ext);

        composite_idx_q <= (composite_idx_q == 20'd1009469) ? 20'd0 : (composite_idx_q + 20'd1);
        slip_c2_q <= 1'b0;
        slip_c3_q <= 1'b0;
        slip_c4_q <= 1'b0;
        slip_c5_q <= 1'b0;
        slip_c6_q <= 1'b0;

        if (integ_cnt_q == EPOCH_W'(INTEG_CHIPS - 1)) begin
          abs_c1    = sum_c1[ACC_W-1] ? (-sum_c1) : sum_c1;
          abs_c2    = sum_c2[ACC_W-1] ? (-sum_c2) : sum_c2;
          abs_c3    = sum_c3[ACC_W-1] ? (-sum_c3) : sum_c3;
          abs_c4    = sum_c4[ACC_W-1] ? (-sum_c4) : sum_c4;
          abs_c5    = sum_c5[ACC_W-1] ? (-sum_c5) : sum_c5;
          abs_c6    = sum_c6[ACC_W-1] ? (-sum_c6) : sum_c6;
          ck_thresh = t4b_mode_cfg ? CK_THRESH_T4B : CK_THRESH_T2B;

          c1_hit = (abs_c1 >= C1_THRESH);
          c2_hit = (abs_c2 >= ck_thresh);
          c3_hit = (abs_c3 >= ck_thresh);
          c4_hit = (abs_c4 >= ck_thresh);
          c5_hit = (abs_c5 >= ck_thresh);
          c6_hit = (abs_c6 >= ck_thresh);

          // Lock flags update on every dump boundary (allows clean retraction on signal loss)
          c1_lock_q  <= c1_hit;
          c2_lock_q  <= c2_hit;
          c3_lock_q  <= c3_hit;
          c4_lock_q  <= c4_hit;
          c5_lock_q  <= c5_hit;
          c6_lock_q  <= c6_hit;
          all_lock_q <= c1_hit && c2_hit && c3_hit && c4_hit && c5_hit && c6_hit;

          // Slip unlocked minor components by 1 chip on the next epoch start to acquire phase
          slip_c2_q <= !c2_hit;
          slip_c3_q <= !c3_hit;
          slip_c4_q <= !c4_hit;
          slip_c5_q <= !c5_hit;
          slip_c6_q <= !c6_hit;

          // Dump and clear accumulators for the next integration epoch
          integ_cnt_q <= {EPOCH_W{1'b0}};
          corr_c1_q   <= {ACC_W{1'b0}};
          corr_c2_q   <= {ACC_W{1'b0}};
          corr_c3_q   <= {ACC_W{1'b0}};
          corr_c4_q   <= {ACC_W{1'b0}};
          corr_c5_q   <= {ACC_W{1'b0}};
          corr_c6_q   <= {ACC_W{1'b0}};
        end else begin
          integ_cnt_q <= integ_cnt_q + EPOCH_W'(1);
          corr_c1_q   <= sum_c1;
          corr_c2_q   <= sum_c2;
          corr_c3_q   <= sum_c3;
          corr_c4_q   <= sum_c4;
          corr_c5_q   <= sum_c5;
          corr_c6_q   <= sum_c6;
        end
      end
    end
  end

endmodule
