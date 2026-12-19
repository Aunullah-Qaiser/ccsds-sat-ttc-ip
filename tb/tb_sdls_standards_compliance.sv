//=============================================================================
// File Name   : tb_sdls_standards_compliance.sv
// Project     : CCSDS-SAT-TTC-IP
// Description : Phase 3 Standalone Verification Testbench for Standards-Compliant
//               SDLS (`ccsds_sdls_engine`):
//                 1. Golden NIST SP 800-38D AES-256-GCM vector (14B CCSDS
//                    355.0-B-2 header + 37B non-aligned PT + 16B tag) on SA #7
//                 2. Golden NIST SP 800-38D AES-128-GCM vector (14B header +
//                    24B PT + 16B tag) on SA #12 (per-SA key & mode isolation)
//                 3. TX -> RX AES-256-GCM loopback with 14B wire IV on SA #3
//                    (53B payload, independent TX/RX per-SA 256-bit key RAMs)
//                 4. Per-SA key isolation negative check (wrong SA -> auth fail)
//                 5. Tampered 128-bit GCM tag rejection (seq not committed)
//                 6. Monotonic anti-replay rejection on replayed golden frame
//                 7. Legacy 6B-header AES-128-GCM fallback backward compatibility
//               Single-thread synchronous design (Vivado 2026.1.1 xsim-safe).
//=============================================================================
`timescale 1ns / 1ps

module tb_sdls_standards_compliance;
  import ccsds_pkg::*;

  logic         clk;
  logic         rst_n;
  logic         sdls_en_cfg;
  logic         sdls_gcm_mode_cfg;
  logic         bc_require_sdls_cfg;
  logic [15:0]  tx_default_spi_cfg;
  logic [255:0] master_key_cfg;
  logic         sdls_aes256_cfg;
  logic         sdls_std_iv_mode_cfg;
  logic [63:0]  tx_iv_prefix_cfg;

  logic         sa_wr_en;
  logic [5:0]   sa_wr_addr;
  logic [15:0]  sa_wr_spi;
  logic [31:0]  sa_wr_seq_low;
  logic [31:0]  sa_rd_seq_out;
  logic         sa_key_wr_en;
  logic [255:0] sa_wr_key;
  logic         sa_wr_aes256;
  logic         tx_sa_key_wr_en;
  logic [5:0]   tx_sa_wr_addr;
  logic [255:0] tx_sa_wr_key;
  logic         tx_sa_wr_aes256;

  logic         s_axis_rx_tvalid;
  logic         s_axis_rx_tready;
  logic [7:0]   s_axis_rx_tdata;
  logic         s_axis_rx_tlast;
  logic         rx_frame_is_type_bc;
  logic         rx_abort_in;
  logic         m_axis_rx_tvalid;
  logic         m_axis_rx_tready;
  logic [7:0]   m_axis_rx_tdata;
  logic         m_axis_rx_tlast;
  logic         sdls_auth_done_pulse;
  logic         sdls_auth_ok;
  logic [15:0]  rx_active_spi_out;
  logic [3:0]   rx_state_dbg_out;
  logic         sa_secded_single_err_pulse;
  logic         sa_secded_double_err_pulse;

  logic         s_axis_tx_tvalid;
  logic         s_axis_tx_tready;
  logic [7:0]   s_axis_tx_tdata;
  logic         s_axis_tx_tlast;
  logic         m_axis_tx_tvalid;
  logic         m_axis_tx_tready;
  logic [7:0]   m_axis_tx_tdata;
  logic         m_axis_tx_tlast;

  ccsds_sdls_engine #(
    .NUM_SAS        (64),
    .SYNC_TX_CFG_CDC(1'b0)
  ) u_dut (
    .clk                       (clk),
    .rst_n                     (rst_n),
    .clk_tx                    (clk),
    .rst_tx_n                  (rst_n),
    .sdls_en_cfg               (sdls_en_cfg),
    .sdls_gcm_mode_cfg         (sdls_gcm_mode_cfg),
    .bc_require_sdls_cfg       (bc_require_sdls_cfg),
    .tx_default_spi_cfg        (tx_default_spi_cfg),
    .master_key_cfg            (master_key_cfg),
    .sdls_aes256_cfg           (sdls_aes256_cfg),
    .sdls_std_iv_mode_cfg      (sdls_std_iv_mode_cfg),
    .tx_iv_prefix_cfg          (tx_iv_prefix_cfg),
    .sa_wr_en                  (sa_wr_en),
    .sa_wr_addr                (sa_wr_addr),
    .sa_wr_spi                 (sa_wr_spi),
    .sa_wr_seq_low             (sa_wr_seq_low),
    .sa_rd_seq_out             (sa_rd_seq_out),
    .sa_key_wr_en              (sa_key_wr_en),
    .sa_wr_key                 (sa_wr_key),
    .sa_wr_aes256              (sa_wr_aes256),
    .tx_sa_key_wr_en           (tx_sa_key_wr_en),
    .tx_sa_wr_addr             (tx_sa_wr_addr),
    .tx_sa_wr_key              (tx_sa_wr_key),
    .tx_sa_wr_aes256           (tx_sa_wr_aes256),
    .s_axis_rx_tvalid          (s_axis_rx_tvalid),
    .s_axis_rx_tready          (s_axis_rx_tready),
    .s_axis_rx_tdata           (s_axis_rx_tdata),
    .s_axis_rx_tlast           (s_axis_rx_tlast),
    .rx_frame_is_type_bc       (rx_frame_is_type_bc),
    .rx_abort_in               (rx_abort_in),
    .m_axis_rx_tvalid          (m_axis_rx_tvalid),
    .m_axis_rx_tready          (m_axis_rx_tready),
    .m_axis_rx_tdata           (m_axis_rx_tdata),
    .m_axis_rx_tlast           (m_axis_rx_tlast),
    .sdls_auth_done_pulse      (sdls_auth_done_pulse),
    .sdls_auth_ok              (sdls_auth_ok),
    .rx_active_spi_out         (rx_active_spi_out),
    .rx_state_dbg_out          (rx_state_dbg_out),
    .sa_secded_single_err_pulse(sa_secded_single_err_pulse),
    .sa_secded_double_err_pulse(sa_secded_double_err_pulse),
    .s_axis_tx_tvalid          (s_axis_tx_tvalid),
    .s_axis_tx_tready          (s_axis_tx_tready),
    .s_axis_tx_tdata           (s_axis_tx_tdata),
    .s_axis_tx_tlast           (s_axis_tx_tlast),
    .m_axis_tx_tvalid          (m_axis_tx_tvalid),
    .m_axis_tx_tready          (m_axis_tx_tready),
    .m_axis_tx_tdata           (m_axis_tx_tdata),
    .m_axis_tx_tlast           (m_axis_tx_tlast)
  );

  initial clk = 1'b0;
  always #5 clk = ~clk;

  // Shared buffers (non-automatic for xsim stability)
  logic [7:0] tx_in_buf   [0:255];
  logic [7:0] tx_out_buf  [0:255];
  logic [7:0] rx_in_buf   [0:255];
  logic [7:0] rx_out_buf  [0:255];
  int         tx_out_len;
  int         rx_out_len;
  logic       rx_auth_seen;
  logic       rx_auth_res;

  int pass_cnt;
  int fail_cnt;

  task provision_rx_sa(
    input logic [5:0]   addr,
    input logic [15:0]  spi,
    input logic [31:0]  seq_low,
    input logic [255:0] key256,
    input logic         is_aes256
  );
    begin
      @(negedge clk);
      sa_wr_en      = 1'b1;
      sa_key_wr_en  = 1'b1;
      sa_wr_addr    = addr;
      sa_wr_spi     = spi;
      sa_wr_seq_low = seq_low;
      sa_wr_key     = key256;
      sa_wr_aes256  = is_aes256;
      @(posedge clk);
      @(negedge clk);
      sa_wr_en     = 1'b0;
      sa_key_wr_en = 1'b0;
      @(posedge clk);
    end
  endtask

  task provision_tx_sa_key(
    input logic [5:0]   addr,
    input logic [255:0] key256,
    input logic         is_aes256
  );
    begin
      @(negedge clk);
      tx_sa_key_wr_en = 1'b1;
      tx_sa_wr_addr   = addr;
      tx_sa_wr_key    = key256;
      tx_sa_wr_aes256 = is_aes256;
      @(posedge clk);
      @(negedge clk);
      tx_sa_key_wr_en = 1'b0;
      @(posedge clk);
    end
  endtask

  // Single-thread TX encryptor driver/capture
  task run_tx_frame(input int pt_len);
    int tx_idx;
    int cyc;
    logic done;
    begin
      tx_idx     = 0;
      tx_out_len = 0;
      cyc        = 0;
      done       = 1'b0;
      @(negedge clk);
      m_axis_tx_tready = 1'b1;
      while (!done && cyc < 4000) begin
        if (tx_idx < pt_len) begin
          s_axis_tx_tvalid = 1'b1;
          s_axis_tx_tdata  = tx_in_buf[tx_idx];
          s_axis_tx_tlast  = (tx_idx == pt_len - 1);
        end else begin
          s_axis_tx_tvalid = 1'b0;
          s_axis_tx_tdata  = 8'h00;
          s_axis_tx_tlast  = 1'b0;
        end
        @(posedge clk);
        if (s_axis_tx_tvalid && s_axis_tx_tready) begin
          tx_idx = tx_idx + 1;
        end
        if (m_axis_tx_tvalid && m_axis_tx_tready) begin
          tx_out_buf[tx_out_len] = m_axis_tx_tdata;
          tx_out_len = tx_out_len + 1;
          if (m_axis_tx_tlast) begin
            done = 1'b1;
          end
        end
        @(negedge clk);
        cyc = cyc + 1;
      end
      s_axis_tx_tvalid = 1'b0;
      s_axis_tx_tlast  = 1'b0;
      @(posedge clk);
    end
  endtask

  // Single-thread RX decryptor driver/capture
  task run_rx_frame(input int wire_len);
    int rx_idx;
    int cyc;
    begin
      rx_idx       = 0;
      rx_out_len   = 0;
      rx_auth_seen = 1'b0;
      rx_auth_res  = 1'b0;
      cyc          = 0;
      @(negedge clk);
      m_axis_rx_tready = 1'b1;
      while (!rx_auth_seen && cyc < 4000) begin
        if (rx_idx < wire_len) begin
          s_axis_rx_tvalid = 1'b1;
          s_axis_rx_tdata  = rx_in_buf[rx_idx];
          s_axis_rx_tlast  = (rx_idx == wire_len - 1);
        end else begin
          s_axis_rx_tvalid = 1'b0;
          s_axis_rx_tdata  = 8'h00;
          s_axis_rx_tlast  = 1'b0;
        end
        @(posedge clk);
        if (s_axis_rx_tvalid && s_axis_rx_tready) begin
          rx_idx = rx_idx + 1;
        end
        if (m_axis_rx_tvalid && m_axis_rx_tready) begin
          rx_out_buf[rx_out_len] = m_axis_rx_tdata;
          rx_out_len = rx_out_len + 1;
        end
        if (sdls_auth_done_pulse) begin
          rx_auth_seen = 1'b1;
          rx_auth_res  = sdls_auth_ok;
        end
        @(negedge clk);
        cyc = cyc + 1;
      end
      s_axis_rx_tvalid = 1'b0;
      s_axis_rx_tlast  = 1'b0;
      @(posedge clk);
    end
  endtask

  // Golden NIST SP 800-38D AES-256-GCM vector (SPI=0x0007, 14B AAD, 37B PT, 16B Tag)
  localparam logic [7:0] G256_WIRE [0:66] = '{
    // 14B AAD: SPI=0x0007, IV=112233445566778800000005
    8'h00, 8'h07, 8'h11, 8'h22, 8'h33, 8'h44, 8'h55, 8'h66, 8'h77, 8'h88, 8'h00, 8'h00, 8'h00, 8'h05,
    // 37B Ciphertext
    8'hcf, 8'h9c, 8'h1c, 8'h12, 8'h34, 8'h2a, 8'h6e, 8'ha6, 8'h06, 8'h3e, 8'h98, 8'h58, 8'h7f, 8'hc5, 8'hac, 8'h03,
    8'h91, 8'h31, 8'h5d, 8'h2c, 8'h0f, 8'h5c, 8'ha3, 8'h94, 8'h72, 8'h38, 8'h46, 8'hb9, 8'hde, 8'h0c, 8'hbb, 8'ha2,
    8'hf2, 8'h3c, 8'h39, 8'h8c, 8'ha4,
    // 16B GCM Tag
    8'he1, 8'h17, 8'h2f, 8'hd2, 8'hb9, 8'h0b, 8'h29, 8'h41, 8'h0b, 8'h4b, 8'ha4, 8'h7c, 8'hd5, 8'h01, 8'h64, 8'h7a
  };

  // Golden NIST SP 800-38D AES-128-GCM vector (SPI=0x000C, 14B AAD, 24B PT, 16B Tag)
  localparam logic [7:0] G128_WIRE [0:53] = '{
    // 14B AAD: SPI=0x000C, IV=cafebabefacedbad0000000a
    8'h00, 8'h0c, 8'hca, 8'hfe, 8'hba, 8'hbe, 8'hfa, 8'hce, 8'hdb, 8'had, 8'h00, 8'h00, 8'h00, 8'h0a,
    // 24B Ciphertext
    8'ha9, 8'h3e, 8'hfb, 8'hde, 8'h4f, 8'hb8, 8'hac, 8'h0e, 8'hb5, 8'h15, 8'hc8, 8'h9d, 8'h70, 8'h9a, 8'h35, 8'hcc,
    8'h22, 8'h70, 8'h55, 8'h21, 8'he7, 8'h7c, 8'h50, 8'ha5,
    // 16B GCM Tag
    8'h00, 8'haf, 8'hbb, 8'h01, 8'h42, 8'h55, 8'h0c, 8'hf3, 8'ha1, 8'h9e, 8'h7b, 8'hef, 8'hb4, 8'hb2, 8'h48, 8'h85
  };

  int i;
  int errs;
  logic [31:0] seq_before;

  initial begin
    pass_cnt             = 0;
    fail_cnt             = 0;
    rst_n                = 1'b0;
    sdls_en_cfg          = 1'b1;
    sdls_gcm_mode_cfg    = 1'b1;
    bc_require_sdls_cfg  = 1'b0;
    tx_default_spi_cfg   = 16'h0003;
    master_key_cfg       = 256'h99887766_55443322_1100FFEEDDCCBBAA_1011121314151617_18191A1B1C1D1E1F;
    sdls_aes256_cfg      = 1'b0;
    sdls_std_iv_mode_cfg = 1'b1;
    tx_iv_prefix_cfg     = 64'hCAFE_0123_4567_89AB;
    sa_wr_en             = 1'b0;
    sa_wr_addr           = 6'd0;
    sa_wr_spi            = 16'd0;
    sa_wr_seq_low        = 32'd0;
    sa_key_wr_en         = 1'b0;
    sa_wr_key            = 256'd0;
    sa_wr_aes256         = 1'b0;
    tx_sa_key_wr_en      = 1'b0;
    tx_sa_wr_addr        = 6'd0;
    tx_sa_wr_key         = 256'd0;
    tx_sa_wr_aes256      = 1'b0;
    s_axis_rx_tvalid     = 1'b0;
    s_axis_rx_tdata      = 8'h00;
    s_axis_rx_tlast      = 1'b0;
    rx_frame_is_type_bc  = 1'b0;
    rx_abort_in          = 1'b0;
    m_axis_rx_tready     = 1'b1;
    s_axis_tx_tvalid     = 1'b0;
    s_axis_tx_tdata      = 8'h00;
    s_axis_tx_tlast      = 1'b0;
    m_axis_tx_tready     = 1'b1;

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    repeat (3) @(posedge clk);

    // -------------------------------------------------------------------------
    // TEST 1: Golden NIST SP 800-38D AES-256-GCM Vector (SA #7, 14B Wire IV)
    // -------------------------------------------------------------------------
    provision_rx_sa(6'd7, 16'h0007, 32'd1,
      256'h00010203_04050607_08090a0b_0c0d0e0f_10111213_14151617_18191a1b_1c1d1e1f,
      1'b1);
    for (i = 0; i < 67; i = i + 1) rx_in_buf[i] = G256_WIRE[i];
    run_rx_frame(67);
    errs = 0;
    if (!rx_auth_seen || !rx_auth_res || rx_out_len != 37 || rx_active_spi_out != 16'h0007) errs = errs + 1;
    for (i = 0; i < 37; i = i + 1) begin
      if (rx_out_buf[i] !== (8'hA0 + i[7:0])) errs = errs + 1;
    end
    @(negedge clk);
    sa_wr_addr = 6'd7;
    #1;
    if (sa_rd_seq_out !== 32'd6) errs = errs + 1;
    if (errs == 0) begin
      $display("[PASS] T1: Golden NIST AES-256-GCM (14B IV, 37B PT, SA#7, seq->6)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T1: auth_seen=%0b auth_ok=%0b len=%0d spi=%04h seq=%0d errs=%0d",
               rx_auth_seen, rx_auth_res, rx_out_len, rx_active_spi_out, sa_rd_seq_out, errs);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 2: Golden NIST SP 800-38D AES-128-GCM Vector (SA #12, Per-SA Key)
    // -------------------------------------------------------------------------
    provision_rx_sa(6'd12, 16'h000C, 32'd1,
      {128'd0, 128'hfeffe992_8665731c_6d6a8f94_67308308},
      1'b0);
    for (i = 0; i < 54; i = i + 1) rx_in_buf[i] = G128_WIRE[i];
    run_rx_frame(54);
    errs = 0;
    if (!rx_auth_seen || !rx_auth_res || rx_out_len != 24 || rx_active_spi_out != 16'h000C) errs = errs + 1;
    for (i = 0; i < 24; i = i + 1) begin
      if (rx_out_buf[i] !== (8'h10 + i[7:0])) errs = errs + 1;
    end
    if (errs == 0) begin
      $display("[PASS] T2: Golden NIST AES-128-GCM (14B IV, 24B PT, SA#12 key isolation)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T2: auth_seen=%0b auth_ok=%0b len=%0d spi=%04h errs=%0d",
               rx_auth_seen, rx_auth_res, rx_out_len, rx_active_spi_out, errs);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 3: TX -> RX AES-256-GCM Loopback (14B Wire IV, SA #3, 53B PT)
    // -------------------------------------------------------------------------
    provision_tx_sa_key(6'd3,
      256'hDEADBEEF_CAFEBABE_01234567_89ABCDEF_FEDCBA98_76543210_A5A55A5A_3C3CC3C3,
      1'b1);
    provision_rx_sa(6'd3, 16'h0003, 32'd1,
      256'hDEADBEEF_CAFEBABE_01234567_89ABCDEF_FEDCBA98_76543210_A5A55A5A_3C3CC3C3,
      1'b1);
    tx_default_spi_cfg   = 16'h0003;
    sdls_std_iv_mode_cfg = 1'b1;
    tx_iv_prefix_cfg     = 64'hCAFE_0123_4567_89AB;
    for (i = 0; i < 53; i = i + 1) tx_in_buf[i] = 8'h30 ^ i[7:0];
    run_tx_frame(53);
    errs = 0;
    if (tx_out_len != (14 + 53 + 16)) errs = errs + 1;
    if ({tx_out_buf[0], tx_out_buf[1]} !== 16'h0003) errs = errs + 1;
    if ({tx_out_buf[2], tx_out_buf[3], tx_out_buf[4], tx_out_buf[5],
         tx_out_buf[6], tx_out_buf[7], tx_out_buf[8], tx_out_buf[9]} !== 64'hCAFE_0123_4567_89AB) errs = errs + 1;
    if ({tx_out_buf[10], tx_out_buf[11], tx_out_buf[12], tx_out_buf[13]} !== 32'd1) errs = errs + 1;
    for (i = 0; i < tx_out_len; i = i + 1) rx_in_buf[i] = tx_out_buf[i];
    run_rx_frame(tx_out_len);
    if (!rx_auth_seen || !rx_auth_res || rx_out_len != 53) errs = errs + 1;
    for (i = 0; i < 53; i = i + 1) begin
      if (rx_out_buf[i] !== tx_in_buf[i]) errs = errs + 1;
    end
    if (errs == 0) begin
      $display("[PASS] T3: TX->RX AES-256-GCM Loopback (14B IV, 53B PT, SA#3)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T3: tx_len=%0d rx_len=%0d auth_ok=%0b errs=%0d",
               tx_out_len, rx_out_len, rx_auth_res, errs);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 4: Per-SA Key Isolation Negative Check (SA#3 frame sent as SA#7)
    // -------------------------------------------------------------------------
    for (i = 0; i < tx_out_len; i = i + 1) rx_in_buf[i] = tx_out_buf[i];
    rx_in_buf[0]  = 8'h00;
    rx_in_buf[1]  = 8'h07; // SA #7 has different 256-bit key
    rx_in_buf[13] = 8'h09; // seq=9 >= 6 so anti-replay passes, only key/tag fails
    run_rx_frame(tx_out_len);
    if (rx_auth_seen && !rx_auth_res) begin
      $display("[PASS] T4: Cross-SA Wrong-Key Rejection (auth_ok=0)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T4: expected auth_ok=0, got auth_seen=%0b auth_ok=%0b",
               rx_auth_seen, rx_auth_res);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 5: Tampered GCM Tag Rejection (Must NOT Commit SA Seq)
    // -------------------------------------------------------------------------
    provision_rx_sa(6'd15, 16'h000F, 32'd1,
      256'h00010203_04050607_08090a0b_0c0d0e0f_10111213_14151617_18191a1b_1c1d1e1f,
      1'b1);
    for (i = 0; i < 67; i = i + 1) rx_in_buf[i] = G256_WIRE[i];
    rx_in_buf[1]  = 8'h0F;
    rx_in_buf[66] = rx_in_buf[66] ^ 8'h01; // Flip 1 bit in GCM tag
    @(negedge clk);
    sa_wr_addr = 6'd15;
    #1;
    seq_before = sa_rd_seq_out;
    run_rx_frame(67);
    @(negedge clk);
    sa_wr_addr = 6'd15;
    #1;
    if (rx_auth_seen && !rx_auth_res && (sa_rd_seq_out == seq_before)) begin
      $display("[PASS] T5: Tampered 128-bit GCM Tag Rejected & SA Seq Unchanged (%0d)", sa_rd_seq_out);
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T5: auth_seen=%0b auth_ok=%0b seq_before=%0d seq_after=%0d",
               rx_auth_seen, rx_auth_res, seq_before, sa_rd_seq_out);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 6: Monotonic Anti-Replay Rejection (Replay Valid T1 Frame on SA#7)
    // -------------------------------------------------------------------------
    for (i = 0; i < 67; i = i + 1) rx_in_buf[i] = G256_WIRE[i];
    run_rx_frame(67);
    if (rx_auth_seen && !rx_auth_res) begin
      $display("[PASS] T6: Anti-Replay Rejection on Valid Replayed Golden Frame (seq=5 < 6)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T6: expected anti-replay reject, got auth_seen=%0b auth_ok=%0b",
               rx_auth_seen, rx_auth_res);
      fail_cnt = fail_cnt + 1;
    end

    // -------------------------------------------------------------------------
    // TEST 7: Legacy 6B-Header AES-128-GCM Fallback Backward Compatibility
    // -------------------------------------------------------------------------
    sdls_std_iv_mode_cfg = 1'b0;
    sdls_aes256_cfg      = 1'b0;
    tx_default_spi_cfg   = 16'h0014; // SA #20 unprovisioned -> fallback to master_key_cfg[127:0]
    for (i = 0; i < 33; i = i + 1) tx_in_buf[i] = 8'h55 + i[7:0];
    run_tx_frame(33);
    errs = 0;
    if (tx_out_len != (6 + 33 + 16)) errs = errs + 1;
    for (i = 0; i < tx_out_len; i = i + 1) rx_in_buf[i] = tx_out_buf[i];
    run_rx_frame(tx_out_len);
    if (!rx_auth_seen || !rx_auth_res || rx_out_len != 33) errs = errs + 1;
    for (i = 0; i < 33; i = i + 1) begin
      if (rx_out_buf[i] !== tx_in_buf[i]) errs = errs + 1;
    end
    if (errs == 0) begin
      $display("[PASS] T7: Legacy 6B-Header AES-128-GCM Fallback Loopback (33B PT)");
      pass_cnt = pass_cnt + 1;
    end else begin
      $display("[FAIL] T7: tx_len=%0d rx_len=%0d auth_ok=%0b errs=%0d",
               tx_out_len, rx_out_len, rx_auth_res, errs);
      fail_cnt = fail_cnt + 1;
    end

    $display("======================================================================");
    $display("[TB-SDLS-STANDARDS] COMPLETE: %0d PASS / %0d FAIL", pass_cnt, fail_cnt);
    $display("======================================================================");
    if (fail_cnt != 0) $fatal(1, "SDLS standards compliance testbench failed!");
    $finish;
  end
endmodule : tb_sdls_standards_compliance
