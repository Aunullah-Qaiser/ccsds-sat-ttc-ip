# ==============================================================================
# File Name   : create_z7035_stage2_lvds_bist.tcl
# Project     : CCSDS-SAT-TTC-IP (v2.41.0)
# Target Hardware:
#   - SOM     : Analog Devices ADRV9361-Z7035 (Xilinx Zynq-7000 xc7z035ifbg676-2L)
#   - Carrier : Analog Devices ADRV1CRR-BOB Breakout Carrier
# Tool Version: AMD / Xilinx Vivado 2026.1.1 (version-agnostic IP lookup)
#
# Description :
#   Stage 2A of the 3-Stage Hardware Bring-Up Plan:
#     - Stage 1 (Completed)   : Pure PL Block-Design Baseband I/Q Loopback.
#     - Stage 2A (This Script): Physical AD9361 LVDS DDR Interface + Internal
#                               AD9361 Digital BIST Loopback (SPI Reg 0x3F5 = 0x01).
#     - Stage 2B / Stage 3    : External SMA RF Cable Loopback / Two-Board RF Link.
#
#   Architecture:
#     - Keeps `rtl/` 100% untouched and platform-independent.
#     - Instantiates:
#         1. `ccsds_gnd_egse`  (`ROLE_MODE = 1`, CSR @ `0x43C0_0000`, FIFO @ `0x43C1_0000`)
#         2. `ccsds_sc_flight` (`ROLE_MODE = 0`, CSR @ `0x43C2_0000`, FIFO @ `0x43C3_0000`)
#         3. `ad9361_lvds_if_bridge_0` (`board_support/adrv9361_z7035/ad9361_lvds_if_bridge.v`,
#            CSR & SPI Master @ `0x43C4_0000`) bridging both cores' baseband I/Q
#            streams across the physical Zynq-7035 Bank 35 LVDS DDR pads (`rx_clk_in_p/n`,
#            `rx_frame_in_p/n`, `rx_data_in_p/n[5:0]`, `tx_clk_out_p/n`, `tx_frame_out_p/n`,
#            `tx_data_out_p/n[5:0]`) to the on-SOM AD9361 transceiver IC!
#
# Usage (from Vivado 2026.1.1 Tcl Console or Command Line at repo root):
#   vivado -mode batch -source scripts/create_z7035_stage2_lvds_bist.tcl
#   -- or inside Vivado GUI Tcl Console:
#   cd <path-to-ccsds_sat_ttc_ip>
#   source scripts/create_z7035_stage2_lvds_bist.tcl
# ==============================================================================

set PROJ_NAME          "ccsds_z7035_stage2_lvds_bist"
set PROJ_DIR           "./vivado_z7035_stage2"
set PART_NAME          "xc7z035ifbg676-2L"
set BD_NAME            "system_stage2_lvds_bist"

if {![info exists RUN_BITSTREAM]} {
    set RUN_BITSTREAM 0
}

puts "======================================================================"
puts " Creating Vivado 2026.1.1 Stage 2A AD9361 LVDS DDR BIST Loopback Project"
puts " Target Part : $PART_NAME (ADRV9361-Z7035 SOM + ADRV1CRR-BOB)"
puts "======================================================================"

# ------------------------------------------------------------------------------
# 1. Create Project & Add Core RTL + Board-Support AD9361 LVDS Bridge + XDC
# ------------------------------------------------------------------------------
create_project -force $PROJ_NAME $PROJ_DIR -part $PART_NAME
set_property target_language Verilog [current_project]

set RTL_SV_FILES [list \
    [file normalize "rtl/ccsds_pkg.sv"] \
    [file normalize "rtl/ccsds_crc_universal.sv"] \
    [file normalize "rtl/ccsds_lfsr_scrambler.sv"] \
    [file normalize "rtl/ccsds_cdc_fifo_ecc.sv"] \
    [file normalize "rtl/ccsds_gf256_math.sv"] \
    [file normalize "rtl/ccsds_asm_correlator.sv"] \
    [file normalize "rtl/ccsds_bch6356_dec.sv"] \
    [file normalize "rtl/ccsds_bch6356_enc.sv"] \
    [file normalize "rtl/ccsds_ul_short_ldpc_dec.sv"] \
    [file normalize "rtl/ccsds_tc_uslp_deframer.sv"] \
    [file normalize "rtl/ccsds_farm1_tmr.sv"] \
    [file normalize "rtl/ccsds_hcpd_ctrl.sv"] \
    [file normalize "rtl/ccsds_sdls_engine.sv"] \
    [file normalize "rtl/ccsds_pkt_reassembler.sv"] \
    [file normalize "rtl/ccsds_vc_arbiter_mux.sv"] \
    [file normalize "rtl/ccsds_tm_aos_uslp_framer.sv"] \
    [file normalize "rtl/ccsds_dl_rs255_223_enc.sv"] \
    [file normalize "rtl/ccsds_dl_rs255_223_dec.sv"] \
    [file normalize "rtl/ccsds_ul_short_ldpc_enc.sv"] \
    [file normalize "rtl/ccsds_dl_ar4ja_ldpc.sv"] \
    [file normalize "rtl/ccsds_dl_turbo_codec.sv"] \
    [file normalize "rtl/ccsds_dl_turbo_ldpc_enc.sv"] \
    [file normalize "rtl/ccsds_prox1_session_copp.sv"] \
    [file normalize "rtl/ccsds_conv_viterbi_codec.sv"] \
    [file normalize "rtl/ccsds_fop1_engine.sv"] \
    [file normalize "rtl/ccsds_tc_cltu_framer.sv"] \
    [file normalize "rtl/ccsds_tm_aos_deframer.sv"] \
    [file normalize "rtl/ccsds_prox1_plcw_ctrl.sv"] \
    [file normalize "rtl/ccsds_axi_lite_csr.sv"] \
    [file normalize "rtl/ccsds_pn_ranging.sv"] \
    [file normalize "rtl/ccsds_phy_modem.sv"] \
    [file normalize "rtl/ccsds_space_flight_channel_model.sv"] \
    [file normalize "rtl/ccsds_sat_ttc_top.sv"] \
]

add_files -norecurse -fileset sources_1 $RTL_SV_FILES
set_property file_type SystemVerilog [get_files $RTL_SV_FILES]

set VERILOG_WRAPPERS [list \
    [file normalize "rtl/ccsds_sat_ttc_bd_wrapper.v"] \
    [file normalize "board_support/adrv9361_z7035/ad9361_lvds_if_bridge.v"] \
]
add_files -norecurse -fileset sources_1 $VERILOG_WRAPPERS
set_property file_type Verilog [get_files $VERILOG_WRAPPERS]

set STAGE2_XDC [file normalize "constraints/adrv9361_z7035_bob_stage2_lvds.xdc"]
if {[file exists $STAGE2_XDC]} {
    add_files -fileset constrs_1 -norecurse $STAGE2_XDC
    set_property PROCESSING_ORDER LATE [get_files $STAGE2_XDC]
}
set CDC_HOOK [file normalize "scripts/apply_stage2_cdc_constraints.tcl"]
if {![file exists $CDC_HOOK]} {
    error "ERROR: Missing CDC constraint hook $CDC_HOOK!"
}
set_property STEPS.OPT_DESIGN.TCL.POST $CDC_HOOK [get_runs impl_1]

update_compile_order -fileset sources_1

# ------------------------------------------------------------------------------
# 2. Helper Procedure: Version-Agnostic IP VLNV Lookup for Vivado 2026.1.1
# ------------------------------------------------------------------------------
proc create_ip_cell {ip_name cell_name} {
    set inline_map [dict create "xlslice" "ilslice" "xlconstant" "ilconstant" "xlconcat" "ilconcat"]
    if {[dict exists $inline_map $ip_name]} {
        set il_name [dict get $inline_map $ip_name]
        set il_defs [lsort -dictionary [get_ipdefs -all -filter "NAME == $il_name && DESIGN_TOOL_CONTEXTS =~ *IPI*"]]
        if {[llength $il_defs] > 0} {
            set latest_vlnv [lindex $il_defs end]
            puts "  -> Instantiating $cell_name ($latest_vlnv)"
            return [create_bd_cell -type inline_hdl -vlnv $latest_vlnv $cell_name]
        }
    }
    set ip_defs [lsort -dictionary [get_ipdefs -all -filter "NAME == $ip_name && DESIGN_TOOL_CONTEXTS =~ *IPI*"]]
    if {[llength $ip_defs] == 0} {
        error "ERROR: Could not find IP '$ip_name' in Vivado IP catalog!"
    }
    set latest_vlnv [lindex $ip_defs end]
    puts "  -> Instantiating $cell_name ($latest_vlnv)"
    return [create_bd_cell -type ip -vlnv $latest_vlnv $cell_name]
}

# ------------------------------------------------------------------------------
# 3. Create Block Design & Instantiate Zynq-7035 PS7 + 4-Clock Generator
# ------------------------------------------------------------------------------
create_bd_design $BD_NAME
current_bd_design $BD_NAME

set ps7 [create_ip_cell "processing_system7" "processing_system7_0"]
set_property -dict [list \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100.0} \
    CONFIG.PCW_USE_M_AXI_GP0            {1} \
    CONFIG.PCW_USE_FABRIC_INTERRUPT     {1} \
    CONFIG.PCW_IRQ_F2P_INTR             {1} \
    CONFIG.PCW_UART0_PERIPHERAL_ENABLE  {1} \
    CONFIG.PCW_UART0_UART0_IO           {MIO 14 .. 15} \
    CONFIG.PCW_UART1_PERIPHERAL_ENABLE  {1} \
    CONFIG.PCW_UART1_UART1_IO           {MIO 48 .. 49} \
    CONFIG.PCW_UIPARAM_DDR_PARTNO       {MT41K256M16 RE-125} \
] $ps7

apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" Master "Disable" Slave "Disable"} $ps7

set clk_wiz [create_ip_cell "clk_wiz" "clk_wiz_ccsds"]
set_property -dict [list \
    CONFIG.PRIM_SOURCE                  {No_buffer} \
    CONFIG.PRIM_IN_FREQ.VALUE_SRC       {USER} \
    CONFIG.PRIM_IN_FREQ                 {100.000} \
    CONFIG.CLKOUT2_USED                 {true} \
    CONFIG.CLKOUT3_USED                 {true} \
    CONFIG.CLKOUT4_USED                 {true} \
    CONFIG.CLKOUT1_REQUESTED_OUT_FREQ   {100.000} \
    CONFIG.CLKOUT2_REQUESTED_OUT_FREQ   {16.000} \
    CONFIG.CLKOUT3_REQUESTED_OUT_FREQ   {50.000} \
    CONFIG.CLKOUT4_REQUESTED_OUT_FREQ   {120.000} \
    CONFIG.RESET_TYPE                   {ACTIVE_LOW} \
    CONFIG.RESET_PORT                   {resetn} \
] $clk_wiz

connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0]     [get_bd_pins clk_wiz_ccsds/clk_in1]
connect_bd_net [get_bd_pins processing_system7_0/FCLK_RESET0_N] [get_bd_pins clk_wiz_ccsds/resetn]

set rst_sys [create_ip_cell "proc_sys_reset" "rst_clk_sys_100M"]
connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out1]             [get_bd_pins rst_clk_sys_100M/slowest_sync_clk]
connect_bd_net [get_bd_pins processing_system7_0/FCLK_RESET0_N] [get_bd_pins rst_clk_sys_100M/ext_reset_in]
connect_bd_net [get_bd_pins clk_wiz_ccsds/locked]               [get_bd_pins rst_clk_sys_100M/dcm_locked]

connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out1]             [get_bd_pins processing_system7_0/M_AXI_GP0_ACLK]

# 6 AXI4-Lite Master Ports:
#   M00_AXI : axi_gpio_straps        (0x4120_0000)
#   M01_AXI : ccsds_gnd_egse CSR     (0x43C0_0000)
#   M02_AXI : ccsds_gnd_egse FIFO    (0x43C1_0000)
#   M03_AXI : ccsds_sc_flight CSR    (0x43C2_0000)
#   M04_AXI : ccsds_sc_flight FIFO   (0x43C3_0000)
#   M05_AXI : ad9361_lvds_if_bridge  (0x43C4_0000)
set axi_ic [create_ip_cell "axi_interconnect" "axi_ic_gp0"]
set num_masters 6
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI $num_masters] $axi_ic

connect_bd_intf_net [get_bd_intf_pins processing_system7_0/M_AXI_GP0] [get_bd_intf_pins axi_ic_gp0/S00_AXI]
connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out1]                   [get_bd_pins axi_ic_gp0/ACLK]
connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out1]                   [get_bd_pins axi_ic_gp0/S00_ACLK]
connect_bd_net [get_bd_pins rst_clk_sys_100M/interconnect_aresetn]    [get_bd_pins axi_ic_gp0/ARESETN]
connect_bd_net [get_bd_pins rst_clk_sys_100M/peripheral_aresetn]      [get_bd_pins axi_ic_gp0/S00_ARESETN]
for {set i 0} {$i < $num_masters} {incr i} {
    set m_aclk   [format "M%02d_ACLK" $i]
    set m_areset [format "M%02d_ARESETN" $i]
    connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out1]               [get_bd_pins axi_ic_gp0/$m_aclk]
    connect_bd_net [get_bd_pins rst_clk_sys_100M/peripheral_aresetn]  [get_bd_pins axi_ic_gp0/$m_areset]
}

set axi_gpio [create_ip_cell "axi_gpio" "axi_gpio_straps"]
set_property -dict [list \
    CONFIG.C_GPIO_WIDTH       {20} \
    CONFIG.C_GPIO2_WIDTH      {7} \
    CONFIG.C_IS_DUAL          {1} \
    CONFIG.C_ALL_OUTPUTS      {1} \
    CONFIG.C_ALL_INPUTS_2     {1} \
    CONFIG.C_DOUT_DEFAULT     {0x00000004} \
] $axi_gpio
connect_bd_intf_net [get_bd_intf_pins axi_ic_gp0/M00_AXI]            [get_bd_intf_pins axi_gpio_straps/S_AXI]
connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out1]                  [get_bd_pins axi_gpio_straps/s_axi_aclk]
connect_bd_net [get_bd_pins rst_clk_sys_100M/peripheral_aresetn]     [get_bd_pins axi_gpio_straps/s_axi_aresetn]

proc make_slice {name din_width from_bit to_bit src_pin} {
    set sl [create_ip_cell "xlslice" $name]
    set_property -dict [list \
        CONFIG.DIN_WIDTH $din_width \
        CONFIG.DIN_FROM  $from_bit \
        CONFIG.DIN_TO    $to_bit \
        CONFIG.DOUT_WIDTH [expr {$from_bit - $to_bit + 1}] \
    ] $sl
    connect_bd_net $src_pin [get_bd_pins $sl/Din]
    return [get_bd_pins $sl/Dout]
}

set gpio_out_pin [get_bd_pins axi_gpio_straps/gpio_io_o]
set p_proto_ovr  [make_slice "sl_proto_ovr"  20 1  0  $gpio_out_pin]
set p_ul_fec     [make_slice "sl_ul_fec"     20 3  2  $gpio_out_pin]
set p_sdls_en    [make_slice "sl_sdls_en"    20 4  4  $gpio_out_pin]
set p_bc_sdls    [make_slice "sl_bc_sdls"    20 5  5  $gpio_out_pin]
set p_pn_en      [make_slice "sl_pn_en"      20 6  6  $gpio_out_pin]
set p_pn_t4b     [make_slice "sl_pn_t4b"     20 7  7  $gpio_out_pin]
set p_turn_xb    [make_slice "sl_turn_xb"    20 8  8  $gpio_out_pin]
set p_mod_mode   [make_slice "sl_mod_mode"   20 10 9  $gpio_out_pin]
set p_line_code  [make_slice "sl_line_code"  20 12 11 $gpio_out_pin]
set p_tx_vcid    [make_slice "sl_tx_vcid"    20 18 13 $gpio_out_pin]
set p_pps_pulse  [make_slice "sl_pps_pulse"  20 19 19 $gpio_out_pin]

# ------------------------------------------------------------------------------
# 4. Instantiate Ground EGSE (ROLE=1) & Spacecraft Flight (ROLE=0) Cores
# ------------------------------------------------------------------------------
proc create_ccsds_node {node_name role_mode m_csr_idx m_fifo_idx} {
    upvar 1 p_proto_ovr p_proto_ovr p_ul_fec p_ul_fec p_sdls_en p_sdls_en \
            p_bc_sdls p_bc_sdls p_pn_en p_pn_en p_pn_t4b p_pn_t4b \
            p_turn_xb p_turn_xb p_mod_mode p_mod_mode p_line_code p_line_code \
            p_tx_vcid p_tx_vcid p_pps_pulse p_pps_pulse

    set core [create_bd_cell -type module -reference ccsds_sat_ttc_bd_wrapper $node_name]
    set_property -dict [list \
        CONFIG.ROLE_MODE      $role_mode \
        CONFIG.ENABLE_SDLS    {1} \
        CONFIG.ENABLE_UL_LDPC {1} \
        CONFIG.IQ_BUS_WIDTH   {16} \
        CONFIG.RX_MSB_ALIGNED {1} \
    ] $core

    catch {set_property CONFIG.ASSOCIATED_BUSIF {s_axi:s_axis_tx_pkt:m_axis_rx_pkt} [get_bd_pins $core/clk_sys]}

    connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out1]               [get_bd_pins $core/clk_sys]
    connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out2]               [get_bd_pins $core/clk_tc_safe]
    connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out3]               [get_bd_pins $core/clk_tx_sym]
    connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out4]               [get_bd_pins $core/clk_adc_iq]
    connect_bd_net [get_bd_pins rst_clk_sys_100M/peripheral_aresetn]  [get_bd_pins $core/rst_n]
    connect_bd_net $p_pps_pulse                                       [get_bd_pins $core/pps_1hz_in]

    connect_bd_net $p_proto_ovr [get_bd_pins $core/link_proto_override_en]
    connect_bd_net $p_ul_fec    [get_bd_pins $core/ul_fec_override_en]
    connect_bd_net $p_sdls_en   [get_bd_pins $core/sdls_en_cfg]
    connect_bd_net $p_bc_sdls   [get_bd_pins $core/bc_require_sdls_cfg]
    connect_bd_net $p_pn_en     [get_bd_pins $core/pn_ranging_en_cfg]
    connect_bd_net $p_pn_t4b    [get_bd_pins $core/pn_t4b_mode_cfg]
    connect_bd_net $p_turn_xb   [get_bd_pins $core/turnaround_xband_cfg]
    connect_bd_net $p_mod_mode  [get_bd_pins $core/mod_mode_cfg]
    connect_bd_net $p_line_code [get_bd_pins $core/line_code_cfg]
    connect_bd_net $p_tx_vcid   [get_bd_pins $core/default_tx_vcid_cfg]

    set m_csr_port [format "M%02d_AXI" $m_csr_idx]
    connect_bd_intf_net [get_bd_intf_pins axi_ic_gp0/$m_csr_port] [get_bd_intf_pins $core/s_axi]

    set fifo [create_ip_cell "axi_fifo_mm_s" "${node_name}_pkt_fifo"]
    set_property -dict [list \
        CONFIG.C_DATA_INTERFACE_TYPE {0} \
        CONFIG.C_USE_TX_DATA         {1} \
        CONFIG.C_USE_RX_DATA         {1} \
        CONFIG.C_USE_TX_CTRL         {0} \
        CONFIG.C_HAS_AXIS_TKEEP      {1} \
    ] $fifo

    set dw_tx [create_ip_cell "axis_dwidth_converter" "${node_name}_dw_32to8"]
    set_property -dict [list CONFIG.S_TDATA_NUM_BYTES {4} CONFIG.M_TDATA_NUM_BYTES {1}] $dw_tx

    set dw_rx [create_ip_cell "axis_dwidth_converter" "${node_name}_dw_8to32"]
    set_property -dict [list CONFIG.S_TDATA_NUM_BYTES {1} CONFIG.M_TDATA_NUM_BYTES {4} CONFIG.HAS_MI_TKEEP {1}] $dw_rx

    foreach blk [list $fifo $dw_tx $dw_rx] {
        connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out1]              [lindex [get_bd_pins $blk/*aclk] 0]
        connect_bd_net [get_bd_pins rst_clk_sys_100M/peripheral_aresetn] [lindex [get_bd_pins $blk/*aresetn] 0]
    }

    set m_fifo_port [format "M%02d_AXI" $m_fifo_idx]
    connect_bd_intf_net [get_bd_intf_pins axi_ic_gp0/$m_fifo_port]       [get_bd_intf_pins $fifo/S_AXI]
    connect_bd_intf_net [get_bd_intf_pins $fifo/AXI_STR_TXD]             [get_bd_intf_pins $dw_tx/S_AXIS]
    connect_bd_intf_net [get_bd_intf_pins $dw_tx/M_AXIS]                 [get_bd_intf_pins $core/s_axis_tx_pkt]
    connect_bd_intf_net [get_bd_intf_pins $core/m_axis_rx_pkt]           [get_bd_intf_pins $dw_rx/S_AXIS]
    connect_bd_intf_net [get_bd_intf_pins $dw_rx/M_AXIS]                 [get_bd_intf_pins $fifo/AXI_STR_RXD]

    return $core
}

set u_egse   [create_ccsds_node "ccsds_gnd_egse"  1 1 2]
set u_flight [create_ccsds_node "ccsds_sc_flight" 0 3 4]

# ------------------------------------------------------------------------------
# 5. Instantiate AD9361 LVDS DDR Interface Bridge (`ad9361_lvds_if_bridge_0`)
# ------------------------------------------------------------------------------
puts "  -> Instantiating ad9361_lvds_if_bridge_0 (board_support/adrv9361_z7035)"
set u_ad9361 [create_bd_cell -type module -reference ad9361_lvds_if_bridge "ad9361_lvds_if_bridge_0"]
catch {set_property CONFIG.ASSOCIATED_BUSIF {s_axi} [get_bd_pins $u_ad9361/clk_sys]}

connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out1]              [get_bd_pins $u_ad9361/clk_sys]
connect_bd_net [get_bd_pins clk_wiz_ccsds/clk_out4]              [get_bd_pins $u_ad9361/clk_adc_iq]
connect_bd_net [get_bd_pins rst_clk_sys_100M/peripheral_aresetn] [get_bd_pins $u_ad9361/rst_n]
connect_bd_intf_net [get_bd_intf_pins axi_ic_gp0/M05_AXI]        [get_bd_intf_pins $u_ad9361/s_axi]

# Wire Channel 1 (Uplink): Ground EGSE TX -> AD9361 LVDS Bridge -> Spacecraft Flight RX
connect_bd_net [get_bd_pins $u_egse/tx_i_dac_out]                [get_bd_pins $u_ad9361/egse_tx_i_dac_in]
connect_bd_net [get_bd_pins $u_egse/tx_q_dac_out]                [get_bd_pins $u_ad9361/egse_tx_q_dac_in]
connect_bd_net [get_bd_pins $u_egse/tx_iq_valid_out]             [get_bd_pins $u_ad9361/egse_tx_iq_valid_in]
connect_bd_net [get_bd_pins $u_ad9361/egse_tx_iq_ready_out]        [get_bd_pins $u_egse/tx_iq_ready_in]

connect_bd_net [get_bd_pins $u_ad9361/flight_rx_i_adc_out]       [get_bd_pins $u_flight/rx_i_adc_in]
connect_bd_net [get_bd_pins $u_ad9361/flight_rx_q_adc_out]       [get_bd_pins $u_flight/rx_q_adc_in]
connect_bd_net [get_bd_pins $u_ad9361/flight_rx_iq_valid_out]    [get_bd_pins $u_flight/rx_iq_valid_in]

# Wire Channel 2 (Downlink): Spacecraft Flight TX -> AD9361 LVDS Bridge -> Ground EGSE RX
connect_bd_net [get_bd_pins $u_flight/tx_i_dac_out]              [get_bd_pins $u_ad9361/flight_tx_i_dac_in]
connect_bd_net [get_bd_pins $u_flight/tx_q_dac_out]              [get_bd_pins $u_ad9361/flight_tx_q_dac_in]
connect_bd_net [get_bd_pins $u_flight/tx_iq_valid_out]           [get_bd_pins $u_ad9361/flight_tx_iq_valid_in]
connect_bd_net [get_bd_pins $u_ad9361/flight_tx_iq_ready_out]      [get_bd_pins $u_flight/tx_iq_ready_in]

connect_bd_net [get_bd_pins $u_ad9361/egse_rx_i_adc_out]         [get_bd_pins $u_egse/rx_i_adc_in]
connect_bd_net [get_bd_pins $u_ad9361/egse_rx_q_adc_out]         [get_bd_pins $u_egse/rx_q_adc_in]
connect_bd_net [get_bd_pins $u_ad9361/egse_rx_iq_valid_out]      [get_bd_pins $u_egse/rx_iq_valid_in]

# Export Top-Level Physical AD9361 LVDS, SPI & Control GPIO Ports (matching XDC names)
foreach p_in [list rx_clk_in_p rx_clk_in_n rx_frame_in_p rx_frame_in_n spi_miso] {
    set port [create_bd_port -dir I $p_in]
    connect_bd_net $port [get_bd_pins $u_ad9361/$p_in]
}
set p_rx_d_p [create_bd_port -dir I -from 5 -to 0 rx_data_in_p]
set p_rx_d_n [create_bd_port -dir I -from 5 -to 0 rx_data_in_n]
set p_gstat  [create_bd_port -dir I -from 7 -to 0 ad9361_gpio_status]
connect_bd_net $p_rx_d_p [get_bd_pins $u_ad9361/rx_data_in_p]
connect_bd_net $p_rx_d_n [get_bd_pins $u_ad9361/rx_data_in_n]
connect_bd_net $p_gstat  [get_bd_pins $u_ad9361/ad9361_gpio_status]

foreach p_out [list tx_clk_out_p tx_clk_out_n tx_frame_out_p tx_frame_out_n \
                    spi_csn spi_clk spi_mosi ad9361_resetb ad9361_clksel \
                    ad9361_enable ad9361_txnrx ad9361_en_agc ad9361_sync_in] {
    set port [create_bd_port -dir O $p_out]
    connect_bd_net [get_bd_pins $u_ad9361/$p_out] $port
}
set p_tx_d_p [create_bd_port -dir O -from 5 -to 0 tx_data_out_p]
set p_tx_d_n [create_bd_port -dir O -from 5 -to 0 tx_data_out_n]
set p_gctl   [create_bd_port -dir O -from 3 -to 0 ad9361_gpio_ctl]
connect_bd_net [get_bd_pins $u_ad9361/tx_data_out_p]   $p_tx_d_p
connect_bd_net [get_bd_pins $u_ad9361/tx_data_out_n]   $p_tx_d_n
connect_bd_net [get_bd_pins $u_ad9361/ad9361_gpio_ctl] $p_gctl

# Concatenate status outputs into AXI GPIO Ch2 Input [6:0]
set xl_stat [create_ip_cell "xlconcat" "concat_status_7b"]
set_property -dict [list CONFIG.NUM_PORTS {6}] $xl_stat
connect_bd_net [get_bd_pins $u_flight/hcpd_obc_reset_pulse]  [get_bd_pins $xl_stat/In0]
connect_bd_net [get_bd_pins $u_flight/hcpd_safe_mode_force]  [get_bd_pins $xl_stat/In1]
connect_bd_net [get_bd_pins $u_flight/hcpd_rf_chain_select]  [get_bd_pins $xl_stat/In2]
connect_bd_net [get_bd_pins $u_flight/pn_ranging_locked_out] [get_bd_pins $xl_stat/In3]
connect_bd_net [get_bd_pins $u_flight/fault_irq_out]         [get_bd_pins $xl_stat/In4]
connect_bd_net [get_bd_pins $u_flight/edac_scrub_req_out]    [get_bd_pins $xl_stat/In5]
connect_bd_net [get_bd_pins $xl_stat/dout]                   [get_bd_pins axi_gpio_straps/gpio2_io_i]
connect_bd_net [get_bd_pins $u_flight/fault_irq_out]         [get_bd_pins processing_system7_0/IRQ_F2P]

# ------------------------------------------------------------------------------
# 6. Assign Deterministic AXI4-Lite Memory Map
# ------------------------------------------------------------------------------
set ps7_space [get_bd_addr_spaces processing_system7_0/Data]

assign_bd_address -target_address_space $ps7_space \
    -offset 0x41200000 -range 64K [get_bd_addr_segs axi_gpio_straps/S_AXI/Reg]
assign_bd_address -target_address_space $ps7_space \
    -offset 0x43C00000 -range 4K  [get_bd_addr_segs ccsds_gnd_egse/s_axi/reg0]
assign_bd_address -target_address_space $ps7_space \
    -offset 0x43C10000 -range 64K [get_bd_addr_segs ccsds_gnd_egse_pkt_fifo/S_AXI/Mem0]
assign_bd_address -target_address_space $ps7_space \
    -offset 0x43C20000 -range 4K  [get_bd_addr_segs ccsds_sc_flight/s_axi/reg0]
assign_bd_address -target_address_space $ps7_space \
    -offset 0x43C30000 -range 64K [get_bd_addr_segs ccsds_sc_flight_pkt_fifo/S_AXI/Mem0]
assign_bd_address -target_address_space $ps7_space \
    -offset 0x43C40000 -range 4K  [get_bd_addr_segs ad9361_lvds_if_bridge_0/s_axi/reg0]

# ------------------------------------------------------------------------------
# 7. Validate Block Design & Generate Top-Level HDL Wrapper
# ------------------------------------------------------------------------------
# Group internal CCSDS & AD9361 Bridge blocks into one clean hierarchical subsystem
catch {
    group_bd_cells ccsds_ttc_rf_subsys \
        [get_bd_cells {axi_gpio_straps sl_* ccsds_gnd_egse* ccsds_sc_flight* ad9361_lvds_if_bridge_0 concat_status_7b}]
}

regenerate_bd_layout
validate_bd_design
save_bd_design

set bd_file [get_files ${BD_NAME}.bd]
set_property synth_checkpoint_mode None $bd_file
generate_target all $bd_file
make_wrapper -files $bd_file -top
set wrapper_path [glob -nocomplain "${PROJ_DIR}/${PROJ_NAME}.gen/sources_1/bd/${BD_NAME}/hdl/${BD_NAME}_wrapper.v"]
if {[llength $wrapper_path] == 0} {
    set wrapper_path [glob -nocomplain "${PROJ_DIR}/${PROJ_NAME}.srcs/sources_1/bd/${BD_NAME}/hdl/${BD_NAME}_wrapper.v"]
}
add_files -norecurse -fileset sources_1 $wrapper_path
set_property top "${BD_NAME}_wrapper" [current_fileset]
update_compile_order -fileset sources_1

puts "======================================================================"
puts " \[SUCCESS\] Vivado 2026.1.1 Stage 2A Block Design '$BD_NAME' Created!"
puts "   - AXI GPIO Straps          : 0x4120_0000"
puts "   - Ground EGSE CSR (ROLE=1) : 0x43C0_0000 | Packet FIFO : 0x43C1_0000"
puts "   - Spacecraft CSR  (ROLE=0) : 0x43C2_0000 | Packet FIFO : 0x43C3_0000"
puts "   - AD9361 LVDS/SPI Bridge   : 0x43C4_0000"
puts "======================================================================"

if {$RUN_BITSTREAM == 1} {
    puts "  -> Launching Synthesis, Implementation & Bitstream Generation..."
    launch_runs synth_1 -jobs 8
    wait_on_run synth_1
    launch_runs impl_1 -to_step write_bitstream -jobs 8
    wait_on_run impl_1
}
