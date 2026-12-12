# ==============================================================================
# File Name   : update_z7035_stage1_timing_fix.tcl
# Description : Applies the Stage 1 Timing Closure & Clocking Wizard Fix to an
#               already-open Vivado 2026.1.1 Stage 1 Block Design project, then
#               re-runs synthesis, implementation, bitstream, and timing report.
# Usage       : source scripts/update_z7035_stage1_timing_fix.tcl
# ==============================================================================

set BD_NAME "system_stage1_loopback"
open_bd_design [get_files ${BD_NAME}.bd]

puts "1. Setting clk_wiz_ccsds PRIM_SOURCE to No_buffer (fixes TIMING-2 & TIMING-4)..."
set_property -dict [list CONFIG.PRIM_SOURCE {No_buffer}] [get_bd_cells clk_wiz_ccsds]

puts "2. Refreshing RTL module references..."
update_compile_order -fileset sources_1
catch {update_module_reference [get_bd_cells {ccsds_gnd_egse ccsds_sc_flight ccsds_ttc_univ}]}

puts "3. Validating and saving Block Design..."
validate_bd_design
save_bd_design

puts "4. Resetting and launching Synthesis + Implementation -> Bitstream..."
reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1

open_run impl_1
report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose -max_paths 10 -input_pins -routable_nets -name timing_1 -file "./vivado_z7035_stage1/timing_report.txt"
report_utilization -hierarchical_min_primitive_count 50 -file "./vivado_z7035_stage1/utilization_report.txt" -name utilization_1
write_hw_platform -fixed -include_bit -force -file "./vivado_z7035_stage1/ccsds_z7035_stage1_loopback_stage1.xsa"
puts "======================================================================"
puts " SUCCESS: Updated Bitstream, XSA & Timing/Utilization Reports Generated!"
puts "======================================================================"
