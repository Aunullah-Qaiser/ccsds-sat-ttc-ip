# ==============================================================================
# File Name   : run_dl_concat_verify_xsim.tcl
# Project     : CCSDS-SAT-TTC-IP (Tier 2A Live DL RS+Conv Viterbi Verification)
# Usage       : vivado -mode batch -source scripts/run_dl_concat_verify_xsim.tcl
# ==============================================================================
set proj_dir "./build/xsim_dl_concat_verify"
file mkdir $proj_dir

set rtl_files [list \
    rtl/ccsds_pkg.sv \
    rtl/ccsds_crc_universal.sv \
    rtl/ccsds_lfsr_scrambler.sv \
    rtl/ccsds_cdc_fifo_ecc.sv \
    rtl/ccsds_gf256_math.sv \
    rtl/ccsds_asm_correlator.sv \
    rtl/ccsds_bch6356_dec.sv \
    rtl/ccsds_farm1_tmr.sv \
    rtl/ccsds_vc_arbiter_mux.sv \
    rtl/ccsds_dl_rs255_223_enc.sv \
    rtl/ccsds_tc_uslp_deframer.sv \
    rtl/ccsds_tm_aos_uslp_framer.sv \
    rtl/ccsds_pkt_reassembler.sv \
    rtl/ccsds_prox1_plcw_ctrl.sv \
    rtl/ccsds_axi_lite_csr.sv \
    rtl/ccsds_conv_viterbi_codec.sv \
    rtl/ccsds_ul_short_ldpc_dec.sv \
    rtl/ccsds_dl_turbo_ldpc_enc.sv \
    rtl/ccsds_hcpd_ctrl.sv \
    rtl/ccsds_sdls_engine.sv \
    rtl/ccsds_pn_ranging.sv \
    rtl/ccsds_phy_modem.sv \
    rtl/ccsds_bch6356_enc.sv \
    rtl/ccsds_tc_cltu_framer.sv \
    rtl/ccsds_fop1_engine.sv \
    rtl/ccsds_tm_aos_deframer.sv \
    rtl/ccsds_dl_rs255_223_dec.sv \
    rtl/ccsds_channel_impairment_model.sv \
    rtl/ccsds_space_flight_channel_model.sv \
    rtl/ccsds_sat_ttc_top.sv \
    tb/tb_dl_concat_rs_conv_verify.sv \
]

puts "\[1/3\] Compiling RTL + TB with xvlog..."
set rc1 [catch {exec -ignorestderr cmd /c "xvlog -sv [join $rtl_files { }]" 2>@1} out1]
puts $out1
if {$rc1 != 0 || [regexp {ERROR:} $out1]} {
    puts "XVLOG FAILED."
    exit 1
}

puts "\[2/3\] Elaborating tb_dl_concat_rs_conv_verify with xelab..."
set rc2 [catch {exec -ignorestderr cmd /c "xelab -debug off tb_dl_concat_rs_conv_verify -s sim_dl_concat_verify" 2>@1} out2]
puts $out2
if {$rc2 != 0 || [regexp {ERROR:} $out2]} {
    puts "XELAB FAILED."
    exit 1
}

puts "\[3/3\] Running Tier 2A Live DL RS(255,223)+Conv(K=7,r=1/2) Verification in xsim..."
set rc3 [catch {exec -ignorestderr cmd /c "xsim sim_dl_concat_verify -runall" 2>@1} out3]
puts $out3
if {$rc3 != 0 || [regexp {(VERIFY FAIL|Fatal:|ERROR:)} $out3]} {
    puts "TIER 2A VERIFICATION REPORTED FAILURES."
    exit 1
}
puts "TIER 2A VERIFICATION PASSED."
