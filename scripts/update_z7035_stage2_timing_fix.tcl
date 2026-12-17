# ==============================================================================
# File Name   : update_z7035_stage2_timing_fix.tcl
# Description : Refreshes RTL module references in the Vivado Stage 2 Block
#               Design, validates cleanly (fail-fast on any BD/pin error before
#               launching runs), switches to Global Synthesis
#               (`synth_checkpoint_mode None`), runs synth_1 + impl_1 ->
#               write_bitstream, verifies completion status, exports XSA, and
#               syncs the new .bit into hw_export/ if present.
#
# Usage       : vivado -mode batch -source scripts/update_z7035_stage2_timing_fix.tcl
# ==============================================================================

set BD_NAME "system_stage2_lvds_bist"

# 1. Preserve Vivado's native drive-letter case (c:/ vs C:/) on Windows
if {[llength [get_projects -quiet]] > 0} {
    set proj_dir [get_property DIRECTORY [current_project]]
    set repo_dir [file dirname $proj_dir]
    cd $repo_dir
    puts "1. Aligned working directory to project drive-letter case: [pwd]"
} else {
    open_project "./vivado_z7035_stage2/ccsds_z7035_stage2_lvds_bist.xpr"
}

set bd_file [get_files ${BD_NAME}.bd]
if {[llength $bd_file] == 0} {
    error "ERROR: Could not locate Block Design ${BD_NAME}.bd in project!"
}
open_bd_design $bd_file

puts "2. Ensuring all Phase 1-8 & PL HIL RTL sources are in sources_1 & refreshing module references..."
set added_new_rtl 0
foreach req_rtl {
    rtl/ccsds_space_flight_channel_model.sv
    rtl/ccsds_ul_short_ldpc_enc.sv
    rtl/ccsds_dl_ar4ja_ldpc.sv
    rtl/ccsds_dl_turbo_codec.sv
    rtl/ccsds_prox1_session_copp.sv
} {
    set base_name [file tail $req_rtl]
    if {[llength [get_files -quiet "*${base_name}"]] == 0} {
        set norm_sv [file normalize "./${req_rtl}"]
        if {![file exists $norm_sv]} {
            error "ERROR: Required RTL file not found: $norm_sv"
        }
        add_files -norecurse -fileset sources_1 $norm_sv
        set_property file_type SystemVerilog [get_files $norm_sv]
        puts "   -> Added $norm_sv to sources_1"
        set added_new_rtl 1
    }
}
update_compile_order -fileset sources_1

set ref_cells [get_bd_cells -quiet -hierarchical {ad9361_lvds_if_bridge_0 ccsds_gnd_egse ccsds_sc_flight}]
if {[llength $ref_cells] != 3} {
    error "ERROR: Expected 3 BD module-reference cells (ad9361_lvds_if_bridge_0, ccsds_gnd_egse, ccsds_sc_flight), found [llength $ref_cells]!"
}
foreach cell $ref_cells {
    set comp_name [get_property CONFIG.Component_Name $cell]
    set ip_obj [get_ips -quiet $comp_name]
    if {[llength $ip_obj] == 0} {
        error "ERROR: Could not find IP object for BD module-reference cell $cell ($comp_name)!"
    }
    set is_locked [get_property IS_LOCKED $ip_obj]
    puts "   -> Module ref $comp_name (IS_LOCKED=$is_locked)"
    if {$is_locked || $added_new_rtl} {
        update_module_reference $comp_name
    }
}

set u_ad9361 [get_bd_cells -hierarchical ad9361_lvds_if_bridge_0]
set u_egse   [get_bd_cells -hierarchical ccsds_gnd_egse]
set u_flight [get_bd_cells -hierarchical ccsds_sc_flight]

proc ensure_bd_pin_connected {src_path dst_path} {
    set p_src [get_bd_pins -quiet $src_path]
    set p_dst [get_bd_pins -quiet $dst_path]
    if {[llength $p_src] == 0 || [llength $p_dst] == 0} {
        error "ERROR: Missing BD pin(s): src='$src_path' ([llength $p_src]), dst='$dst_path' ([llength $p_dst])"
    }
    set net_src [get_bd_nets -quiet -of_objects $p_src]
    set net_dst [get_bd_nets -quiet -of_objects $p_dst]
    if {[llength $net_src] > 0 && $net_src eq $net_dst} {
        puts "   -> Already connected: $src_path -> $dst_path ($net_src)"
        return
    }
    if {[llength $net_dst] > 0} {
        disconnect_bd_net $net_dst $p_dst
    }
    connect_bd_net $p_src $p_dst
    puts "   -> Connected: $src_path -> $dst_path"
}

ensure_bd_pin_connected "${u_ad9361}/egse_tx_iq_ready_out"   "${u_egse}/tx_iq_ready_in"
ensure_bd_pin_connected "${u_ad9361}/flight_tx_iq_ready_out" "${u_flight}/tx_iq_ready_in"

puts "3. Validating Block Design & setting Global Synthesis (synth_checkpoint_mode = None)..."
validate_bd_design -force
save_bd_design
set_property synth_checkpoint_mode None $bd_file
generate_target all $bd_file

# Delete any stale/failed Out-of-Context (*_synth_1) child runs
foreach ooc_run [get_runs -quiet "${BD_NAME}_*_synth_1"] {
    delete_runs $ooc_run
}

set stage2_xdc [get_files -quiet "*adrv9361_z7035_bob_stage2_lvds.xdc"]
if {[llength $stage2_xdc] == 0} {
    error "ERROR: adrv9361_z7035_bob_stage2_lvds.xdc not found in project constrs_1!"
}
set_property PROCESSING_ORDER LATE $stage2_xdc
puts "   -> Set PROCESSING_ORDER LATE on $stage2_xdc"

set cdc_hook [file normalize "./scripts/apply_stage2_cdc_constraints.tcl"]
if {![file exists $cdc_hook]} {
    error "ERROR: Missing CDC constraint hook $cdc_hook!"
}
set_property STEPS.OPT_DESIGN.TCL.POST $cdc_hook [get_runs impl_1]
set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE Explore [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE Explore [get_runs impl_1]
puts "   -> Set impl_1 STEPS.OPT_DESIGN.TCL.POST = $cdc_hook (PLACE/PHYS_OPT = Explore)"

puts "4. Disabling Incremental Synthesis/Impl Checkpoints & launching clean Global Build..."
set_property AUTO_INCREMENTAL_CHECKPOINT 0 [get_runs synth_1]
set_property INCREMENTAL_CHECKPOINT "" [get_runs synth_1]
set_property AUTO_INCREMENTAL_CHECKPOINT 0 [get_runs impl_1]
set_property INCREMENTAL_CHECKPOINT "" [get_runs impl_1]
foreach stale_dcp [concat     [glob -nocomplain "./vivado_z7035_stage2/*.srcs/utils_1/imports/synth_1/*.dcp"]     [glob -nocomplain "./vivado_z7035_stage2/*.srcs/utils_1/imports/impl_1/*.dcp"]] {
    puts "   -> Removing stale incremental checkpoint: $stale_dcp"
    file delete -force $stale_dcp
}
reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1

set synth_status [get_property STATUS [get_runs synth_1]]
set impl_status  [get_property STATUS [get_runs impl_1]]
puts "   -> synth_1 status : $synth_status"
puts "   -> impl_1  status : $impl_status"

if {$synth_status ne "synth_design Complete!"} {
    error "ERROR: Synthesis failed! Status = $synth_status"
}
if {![string match "*write_bitstream Complete*" $impl_status]} {
    error "ERROR: Implementation / write_bitstream failed! Status = $impl_status"
}

open_run impl_1
report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose -max_paths 10 -input_pins -routable_nets -name timing_1 -file "./vivado_z7035_stage2/timing_report.txt"
report_utilization -hierarchical_min_primitive_count 50 -file "./vivado_z7035_stage2/utilization_report.txt" -name utilization_1
report_cdc -details -file "./vivado_z7035_stage2/cdc_report.txt" -name cdc_1
report_methodology -file "./vivado_z7035_stage2/methodology_report.txt" -name methodology_1
write_hw_platform -fixed -include_bit -force -file "./vivado_z7035_stage2/ccsds_z7035_stage2_lvds_bist.xsa"

set new_bits [glob -nocomplain "./vivado_z7035_stage2/*.runs/impl_1/*.bit"]
if {[llength $new_bits] == 0} {
    error "ERROR: write_bitstream completed but no .bit file was found under impl_1!"
}
set src_bit [file normalize [lindex $new_bits 0]]
puts "5. Generated Bitstream: $src_bit ([clock format [file mtime $src_bit] -format {%Y-%m-%d %H:%M:%S}])"

if {[file isdirectory "./vivado_z7035_stage2/hw_export"]} {
    file copy -force $src_bit "./vivado_z7035_stage2/hw_export/[file tail $src_bit]"
    puts "   -> Synced latest impl_1 bitstream into ./vivado_z7035_stage2/hw_export/"
}

puts "======================================================================"
puts " \[SUCCESS\] Updated Stage 2 Bitstream, XSA & Timing Reports Generated!"
puts "======================================================================"
