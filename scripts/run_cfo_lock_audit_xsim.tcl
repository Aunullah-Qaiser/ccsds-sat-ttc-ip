# ==============================================================================
# File Name   : run_cfo_lock_audit_xsim.tcl
# Project     : CCSDS-SAT-TTC-IP (Audit Step 1: Red -> Fix -> Green)
# Usage       : vivado -mode batch -source scripts/run_cfo_lock_audit_xsim.tcl
# ==============================================================================
set proj_dir "./build/xsim_cfo_audit"
file mkdir $proj_dir

set sim_cmd "xvlog -sv rtl/ccsds_pkg.sv rtl/ccsds_channel_impairment_model.sv rtl/ccsds_phy_modem.sv tb/tb_cfo_fll_lock_audit.sv && xelab -debug typical tb_cfo_fll_lock_audit -s sim_cfo_audit && xsim sim_cfo_audit -runall"

puts "Running CFO/FLL & Lock Detector Audit in xsim..."
set rc [catch {exec -ignorestderr cmd /c $sim_cmd 2>@1} out]
puts $out
if {$rc != 0 || [regexp {(AUDIT FAIL|Fatal:)} $out]} {
    puts "AUDIT SIMULATION REPORTED FAILURES."
    exit 1
}
puts "AUDIT SIMULATION PASSED."
