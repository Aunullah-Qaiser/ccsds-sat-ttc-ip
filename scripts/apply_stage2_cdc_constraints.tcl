# ==============================================================================
# File Name   : apply_stage2_cdc_constraints.tcl
# Project     : CCSDS-SAT-TTC-IP
# Description : Post-opt_design fail-fast CDC timing constraint hook for Stage 2
#               (STEPS.OPT_DESIGN.TCL.POST on impl_1). Runs after opt_design
#               when clk_wiz_ccsds MMCM auto-derived clocks are guaranteed to
#               exist in the timing database.
#               Uses pin/cell-scoped set_max_delay -datapath_only on verified
#               inter-MMCM CDC structures (synchronizers, async LUTRAM FIFOs,
#               and CLCW/PLCW toggle handshakes) instead of blanket clock-to-clock
#               exceptions, eliminating TIMING-47 while exposing accidental CDCs.
# ==============================================================================

set rx_clk  [get_clocks -quiet ad9361_rx_clk]
set clk_sys [get_clocks -quiet -of_objects [get_pins -quiet -hierarchical -filter {NAME =~ *clk_wiz_ccsds*mmcm_adv_inst/CLKOUT0}]]
set clk_tc  [get_clocks -quiet -of_objects [get_pins -quiet -hierarchical -filter {NAME =~ *clk_wiz_ccsds*mmcm_adv_inst/CLKOUT1}]]
set clk_tx  [get_clocks -quiet -of_objects [get_pins -quiet -hierarchical -filter {NAME =~ *clk_wiz_ccsds*mmcm_adv_inst/CLKOUT2}]]
set clk_adc [get_clocks -quiet -of_objects [get_pins -quiet -hierarchical -filter {NAME =~ *clk_wiz_ccsds*mmcm_adv_inst/CLKOUT3}]]

if {[llength $clk_sys] == 0} { set clk_sys [get_clocks -quiet *clk_out1*clk_wiz_ccsds*] }
if {[llength $clk_tc]  == 0} { set clk_tc  [get_clocks -quiet *clk_out2*clk_wiz_ccsds*] }
if {[llength $clk_tx]  == 0} { set clk_tx  [get_clocks -quiet *clk_out3*clk_wiz_ccsds*] }
if {[llength $clk_adc] == 0} { set clk_adc [get_clocks -quiet *clk_out4*clk_wiz_ccsds*] }

if {[llength $rx_clk] == 0 || [llength $clk_sys] == 0 || [llength $clk_tc] == 0 || [llength $clk_tx] == 0 || [llength $clk_adc] == 0} {
    error "ERROR (apply_stage2_cdc_constraints.tcl): Missing required Stage 2 clock(s): rx_clk=[llength $rx_clk] clk_sys=[llength $clk_sys] clk_tc=[llength $clk_tc] clk_tx=[llength $clk_tx] clk_adc=[llength $clk_adc]"
}

set mmcm_clks [concat $clk_sys $clk_tc $clk_tx $clk_adc]
puts "INFO (apply_stage2_cdc_constraints.tcl): Applying pin-scoped Stage 2 CDC constraints on rx_clk=$rx_clk, mmcm_clks=$mmcm_clks"

# 1. External AD9361 DATA_CLK is asynchronous to on-chip MMCM clock group
set_clock_groups -asynchronous \
    -group $rx_clk \
    -group [concat $clk_sys $clk_tc $clk_tx $clk_adc]

# 2. Ensure ASYNC_REG + SHREG_EXTRACT=NO on genuine 2-FF synchronizers & Gray-code FIFO pointers,
#    explicitly excluding non-synchronizer state FFs (*egse_dl_sync_q_reg*, *egse_vit_sync_q_reg*)
set async_cells [get_cells -quiet -hierarchical -filter {IS_SEQUENTIAL && (NAME =~ *_meta_q_reg* || NAME =~ *_sync_q_reg* || NAME =~ *_gray_sync1_*_q_reg* || NAME =~ *_gray_sync2_*_q_reg*) && NAME !~ *egse_dl_sync_q_reg* && NAME !~ *egse_vit_sync_q_reg*}]
if {[llength $async_cells] > 0} {
    set_property ASYNC_REG TRUE $async_cells
    set_property SHREG_EXTRACT NO $async_cells
}
set non_sync_cells [get_cells -quiet -hierarchical -filter {IS_SEQUENTIAL && (NAME =~ *egse_dl_sync_q_reg* || NAME =~ *egse_vit_sync_q_reg*)}]
if {[llength $non_sync_cells] > 0} {
    set_property ASYNC_REG FALSE $non_sync_cells
}

# 3. Pin/cell-scoped skew-bounded inter-MMCM CDC constraints (8.0 ns < T_120MHz = 8.333 ns)
#    (a) Stage-1 synchronizer D pins clocked by MMCM domains only (excludes ad9361_rx_clk FFs
#        already covered by set_clock_groups -asynchronous, eliminating TIMING-24 overrides)
set mmcm_regs [all_registers -clock $mmcm_clks]
set stage1_sync_cells [filter $mmcm_regs {IS_SEQUENTIAL && (NAME =~ *_meta_q_reg* || NAME =~ *_gray_sync1_*_q_reg* || NAME =~ *axi_gpio_straps*syncstages_ff_reg[0]*) && NAME !~ *rst*_meta_q_reg*}]
set stage1_sync_d_pins [get_pins -quiet -of_objects $stage1_sync_cells -filter {REF_PIN_NAME == D}]
if {[llength $stage1_sync_d_pins] > 0} {
    set_max_delay -datapath_only -from $mmcm_clks -to $stage1_sync_d_pins 8.000
    puts "INFO (apply_stage2_cdc_constraints.tcl): Constrained [llength $stage1_sync_d_pins] stage-1 synchronizer D pins (8.0 ns -datapath_only)"
}

#    (b) Async reset synchronizer PRE/CLR pins
set rst_sync_pins [get_pins -quiet -of_objects [get_cells -quiet -hierarchical -filter {IS_SEQUENTIAL && NAME =~ *rst*_meta_q_reg*}] -filter {REF_PIN_NAME == PRE || REF_PIN_NAME == CLR}]
if {[llength $rst_sync_pins] > 0} {
    set_false_path -to $rst_sync_pins
}

#    (c) Async distributed-RAM FIFO read data/ECC memory cells -> read-domain capture logic
set fifo_mem_cells [get_cells -quiet -hierarchical -filter {NAME =~ *cdc_fifo*/mem_*_reg* || NAME =~ *commit_fifo*/mem_*_reg*}]
if {[llength $fifo_mem_cells] > 0} {
    set_max_delay -datapath_only -from $fifo_mem_cells -to $mmcm_clks 8.000
    puts "INFO (apply_stage2_cdc_constraints.tcl): Constrained [llength $fifo_mem_cells] async FIFO memory cells (8.0 ns -datapath_only)"
}

#    (d) CLCW / PLCW / SA-readback toggle-handshake payload hold registers -> clk_sys capture registers
set clcw_hold_cells [get_cells -quiet -hierarchical -filter {IS_SEQUENTIAL && (NAME =~ *clcw_hold_tc_q_reg* || NAME =~ *plcw_hold_tc_q_reg* || NAME =~ *sa_rd_seq_hold_tc_q_reg*)}]
set clcw_cap_cells  [get_cells -quiet -hierarchical -filter {IS_SEQUENTIAL && (NAME =~ *clcw_scheduled_sys_q_reg* || NAME =~ *plcw_scheduled_sys_q_reg* || NAME =~ *sa_rd_seq_snap_sys_q_reg*)}]
if {[llength $clcw_hold_cells] > 0 && [llength $clcw_cap_cells] > 0} {
    set_max_delay -datapath_only -from $clcw_hold_cells -to $clcw_cap_cells 10.000
    puts "INFO (apply_stage2_cdc_constraints.tcl): Constrained [llength $clcw_hold_cells] CLCW/PLCW/SA-rd toggle-handshake hold cells -> [llength $clcw_cap_cells] clk_sys capture cells (10.0 ns -datapath_only)"
}

#    (e) HIL telemetry 4-phase toggle-handshake payload hold registers (clk_adc 120 MHz) -> clk_sys capture registers (100 MHz)
#        (LVDS l_clk -> clk_sys *_hold_l_q -> *_snap_sys_q is already covered by set_clock_groups -asynchronous)
set hil_hold_cells [get_cells -quiet -hierarchical -filter {IS_SEQUENTIAL && NAME =~ *hil_*_hold_adc_q_reg*}]
set hil_cap_cells  [get_cells -quiet -hierarchical -filter {IS_SEQUENTIAL && NAME =~ *hil_*_snap_sys_q_reg*}]
if {[llength $hil_hold_cells] > 0 && [llength $hil_cap_cells] > 0} {
    set_max_delay -datapath_only -from $hil_hold_cells -to $hil_cap_cells 10.000
    puts "INFO (apply_stage2_cdc_constraints.tcl): Constrained [llength $hil_hold_cells] HIL toggle-handshake hold cells -> [llength $hil_cap_cells] clk_sys capture cells (10.0 ns -datapath_only)"
}
