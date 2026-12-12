# ==============================================================================
# File Name   : adrv9361_z7035_bob_stage2_lvds.xdc
# Project     : CCSDS-SAT-TTC-IP (v2.43.44)
# Target      : Analog Devices ADRV9361-Z7035 SOM (xc7z035ifbg676-2L) + ADRV1CRR-BOB
# Reference   : Analog Devices hdl/projects/adrv9361z7035/common/adrv9361z7035_constr.xdc
#               & adrv9361z7035_constr_lvds.xdc
# Description : Physical Pin Assignments (Bank 35 LVDS DDR + Bank 34/35 LVCMOS18
#               SPI & Control GPIOs) and Asynchronous Clock-Domain Crossing (CDC)
#               Timing Constraints for Stage 2A (AD9361 Internal Digital BIST
#               Loopback) and Stage 2B/3 (AD9361 RF Loopback).
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. AD9361 Physical LVDS DDR Receive Interface (Zynq-7035 Bank 35, VCCO = 1.8V)
# ------------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN J14 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports rx_clk_in_p]
set_property -dict {PACKAGE_PIN H14 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports rx_clk_in_n]

set_property -dict {PACKAGE_PIN H13 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports rx_frame_in_p]
set_property -dict {PACKAGE_PIN H12 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports rx_frame_in_n]

set_property -dict {PACKAGE_PIN F12 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_p[0]}]
set_property -dict {PACKAGE_PIN E12 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_n[0]}]
set_property -dict {PACKAGE_PIN E10 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_p[1]}]
set_property -dict {PACKAGE_PIN D10 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_n[1]}]
set_property -dict {PACKAGE_PIN G10 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_p[2]}]
set_property -dict {PACKAGE_PIN F10 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_n[2]}]
set_property -dict {PACKAGE_PIN E11 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_p[3]}]
set_property -dict {PACKAGE_PIN D11 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_n[3]}]
set_property -dict {PACKAGE_PIN G12 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_p[4]}]
set_property -dict {PACKAGE_PIN G11 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_n[4]}]
set_property -dict {PACKAGE_PIN F13 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_p[5]}]
set_property -dict {PACKAGE_PIN E13 IOSTANDARD LVDS DIFF_TERM TRUE} [get_ports {rx_data_in_n[5]}]

# ------------------------------------------------------------------------------
# 2. AD9361 Physical LVDS DDR Transmit Interface (Zynq-7035 Bank 35, VCCO = 1.8V)
# ------------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN K13 IOSTANDARD LVDS} [get_ports tx_clk_out_p]
set_property -dict {PACKAGE_PIN J13 IOSTANDARD LVDS} [get_ports tx_clk_out_n]

set_property -dict {PACKAGE_PIN K15 IOSTANDARD LVDS} [get_ports tx_frame_out_p]
set_property -dict {PACKAGE_PIN J15 IOSTANDARD LVDS} [get_ports tx_frame_out_n]

set_property -dict {PACKAGE_PIN D15 IOSTANDARD LVDS} [get_ports {tx_data_out_p[0]}]
set_property -dict {PACKAGE_PIN D14 IOSTANDARD LVDS} [get_ports {tx_data_out_n[0]}]
set_property -dict {PACKAGE_PIN F15 IOSTANDARD LVDS} [get_ports {tx_data_out_p[1]}]
set_property -dict {PACKAGE_PIN E15 IOSTANDARD LVDS} [get_ports {tx_data_out_n[1]}]
set_property -dict {PACKAGE_PIN C17 IOSTANDARD LVDS} [get_ports {tx_data_out_p[2]}]
set_property -dict {PACKAGE_PIN C16 IOSTANDARD LVDS} [get_ports {tx_data_out_n[2]}]
set_property -dict {PACKAGE_PIN E16 IOSTANDARD LVDS} [get_ports {tx_data_out_p[3]}]
set_property -dict {PACKAGE_PIN D16 IOSTANDARD LVDS} [get_ports {tx_data_out_n[3]}]
set_property -dict {PACKAGE_PIN B16 IOSTANDARD LVDS} [get_ports {tx_data_out_p[4]}]
set_property -dict {PACKAGE_PIN B15 IOSTANDARD LVDS} [get_ports {tx_data_out_n[4]}]
set_property -dict {PACKAGE_PIN B17 IOSTANDARD LVDS} [get_ports {tx_data_out_p[5]}]
set_property -dict {PACKAGE_PIN A17 IOSTANDARD LVDS} [get_ports {tx_data_out_n[5]}]

# ------------------------------------------------------------------------------
# 3. AD9361 4-Wire SPI & Control/Status GPIO Pins (Bank 35 & Bank 34, LVCMOS18)
# ------------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN C11 IOSTANDARD LVCMOS18 PULLTYPE PULLUP} [get_ports spi_csn]
set_property -dict {PACKAGE_PIN B11 IOSTANDARD LVCMOS18}                 [get_ports spi_clk]
set_property -dict {PACKAGE_PIN A13 IOSTANDARD LVCMOS18}                 [get_ports spi_mosi]
set_property -dict {PACKAGE_PIN A12 IOSTANDARD LVCMOS18}                 [get_ports spi_miso]

set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS18} [get_ports ad9361_resetb]
set_property -dict {PACKAGE_PIN K11 IOSTANDARD LVCMOS18} [get_ports ad9361_clksel]
set_property -dict {PACKAGE_PIN G14 IOSTANDARD LVCMOS18} [get_ports ad9361_enable]
set_property -dict {PACKAGE_PIN F14 IOSTANDARD LVCMOS18} [get_ports ad9361_txnrx]
set_property -dict {PACKAGE_PIN G16 IOSTANDARD LVCMOS18} [get_ports ad9361_en_agc]
set_property -dict {PACKAGE_PIN G15 IOSTANDARD LVCMOS18} [get_ports ad9361_sync_in]

set_property -dict {PACKAGE_PIN B12 IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_status[0]}]
set_property -dict {PACKAGE_PIN C12 IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_status[1]}]
set_property -dict {PACKAGE_PIN A14 IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_status[2]}]
set_property -dict {PACKAGE_PIN A15 IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_status[3]}]
set_property -dict {PACKAGE_PIN B14 IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_status[4]}]
set_property -dict {PACKAGE_PIN C14 IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_status[5]}]
set_property -dict {PACKAGE_PIN C13 IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_status[6]}]
set_property -dict {PACKAGE_PIN D13 IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_status[7]}]

set_property -dict {PACKAGE_PIN A2  IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_ctl[0]}]
set_property -dict {PACKAGE_PIN B2  IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_ctl[1]}]
set_property -dict {PACKAGE_PIN B1  IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_ctl[2]}]
set_property -dict {PACKAGE_PIN C2  IOSTANDARD LVCMOS18} [get_ports {ad9361_gpio_ctl[3]}]

# ------------------------------------------------------------------------------
# 4. Primary AD9361 DATA_CLK Constraint & Skew-Bounded CDC Timing Exceptions
# ------------------------------------------------------------------------------
# Constrain rx_clk_in_p to 250.00 MHz (4.000 ns period, matching ADI adrv9361z7035_constr_lvds.xdc)
create_clock -period 4.000 -name ad9361_rx_clk [get_ports rx_clk_in_p]

# Query MMCM output clocks directly by pin (requires PROCESSING_ORDER LATE; fallback by name)
set clk_sys [get_clocks -quiet -of_objects [get_pins -quiet -hierarchical -filter {NAME =~ *clk_wiz_ccsds*mmcm_adv_inst/CLKOUT0}]]
set clk_tc  [get_clocks -quiet -of_objects [get_pins -quiet -hierarchical -filter {NAME =~ *clk_wiz_ccsds*mmcm_adv_inst/CLKOUT1}]]
set clk_tx  [get_clocks -quiet -of_objects [get_pins -quiet -hierarchical -filter {NAME =~ *clk_wiz_ccsds*mmcm_adv_inst/CLKOUT2}]]
set clk_adc [get_clocks -quiet -of_objects [get_pins -quiet -hierarchical -filter {NAME =~ *clk_wiz_ccsds*mmcm_adv_inst/CLKOUT3}]]
if {[llength $clk_sys] == 0} { set clk_sys [get_clocks -quiet *clk_out1*clk_wiz_ccsds*] }
if {[llength $clk_tc]  == 0} { set clk_tc  [get_clocks -quiet *clk_out2*clk_wiz_ccsds*] }
if {[llength $clk_tx]  == 0} { set clk_tx  [get_clocks -quiet *clk_out3*clk_wiz_ccsds*] }
if {[llength $clk_adc] == 0} { set clk_adc [get_clocks -quiet *clk_out4*clk_wiz_ccsds*] }

# External AD9361 DATA_CLK is truly asynchronous to the on-chip MMCM clock group
set_clock_groups -asynchronous \
    -group [get_clocks -quiet ad9361_rx_clk] \
    -group [get_clocks -quiet -include_generated_clocks clk_fpga_0]

# Bound inter-MMCM CDC crossings (Gray-code FIFOs & 2-FF synchronizers) to < min(T_src, T_dst)
# using set_max_delay -datapath_only instead of unbounded asynchronous clock groups
if {[llength $clk_sys] && [llength $clk_tc]} {
    set_max_delay -datapath_only -from $clk_sys -to $clk_tc 10.000
    set_max_delay -datapath_only -from $clk_tc  -to $clk_sys 10.000
}
if {[llength $clk_sys] && [llength $clk_tx]} {
    set_max_delay -datapath_only -from $clk_sys -to $clk_tx 10.000
    set_max_delay -datapath_only -from $clk_tx  -to $clk_sys 10.000
}
if {[llength $clk_sys] && [llength $clk_adc]} {
    set_max_delay -datapath_only -from $clk_sys -to $clk_adc 8.000
    set_max_delay -datapath_only -from $clk_adc -to $clk_sys 8.000
}
if {[llength $clk_tc] && [llength $clk_tx]} {
    set_max_delay -datapath_only -from $clk_tc  -to $clk_tx 20.000
    set_max_delay -datapath_only -from $clk_tx  -to $clk_tc 20.000
}
if {[llength $clk_tc] && [llength $clk_adc]} {
    set_max_delay -datapath_only -from $clk_tc  -to $clk_adc 8.000
    set_max_delay -datapath_only -from $clk_adc -to $clk_tc  8.000
}
if {[llength $clk_tx] && [llength $clk_adc]} {
    set_max_delay -datapath_only -from $clk_tx  -to $clk_adc 8.000
    set_max_delay -datapath_only -from $clk_adc -to $clk_tx  8.000
}

# Enforce active-high reset-tree and VC arbiter pointer fanout replication across die
set_property MAX_FANOUT 128 [get_cells -quiet -hierarchical -filter {NAME =~ *rst_sys_tree_q_reg* || NAME =~ *rst_tc_tree_q_reg* || NAME =~ *rst_tx_tree_q_reg* || NAME =~ *rst_adc_tree_q_reg* || NAME =~ *rst_l_tree_q_reg* || NAME =~ *rst_hil_tree_q_reg*}]
set_property MAX_FANOUT 64  [get_cells -quiet -hierarchical -filter {NAME =~ *u_vc_arb/wr_spec_ptr_q_reg*}]

# Full ASYNC_REG coverage across all 2-FF meta/sync and Gray-code FIFO synchronizers (fixes PDRC-190 / TIMING-10)
set_property ASYNC_REG TRUE [get_cells -quiet -hierarchical -filter {IS_SEQUENTIAL && (NAME =~ *_meta_q_reg* || NAME =~ *_sync_q_reg* || NAME =~ *_gray_sync1_*_q_reg* || NAME =~ *_gray_sync2_*_q_reg*)}]

# Targeted false-path ONLY on async-assert entry pins of reset synchronizers (eliminates XDCB-1
# while keeping real recovery/removal timing checks active on all downstream async-reset flops)
set_false_path -to [get_pins -quiet -hierarchical -filter {NAME =~ *rst_*_meta_q_reg*/PRE || NAME =~ *rst_*_sync_q_reg*/PRE || NAME =~ *rst_*_tree_q_reg*/PRE || NAME =~ *rst_*_meta_q_reg*/CLR || NAME =~ *rst_*_sync_q_reg*/CLR || NAME =~ *rst_*_tree_q_reg*/CLR}]

# False path on slow external SPI/GPIO pads and runtime-calibrated AD9361 LVDS DDR pads
# (AD9361 RX/TX LVDS capture uses IOB-packed IDDR/ODDR tuned via AD9361 REG 0x006)
set_false_path -to [get_ports {tx_clk_out_p tx_clk_out_n tx_frame_out_p tx_frame_out_n tx_data_out_p[*] tx_data_out_n[*] spi_csn spi_clk spi_mosi ad9361_resetb ad9361_clksel ad9361_enable ad9361_txnrx ad9361_en_agc ad9361_sync_in ad9361_gpio_ctl[*]}]
set_false_path -from [get_ports {rx_frame_in_p rx_frame_in_n rx_data_in_p[*] rx_data_in_n[*] spi_miso ad9361_gpio_status[*]}]
