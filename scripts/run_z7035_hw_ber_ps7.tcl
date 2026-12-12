# ==============================================================================
# File Name   : run_z7035_hw_ber_ps7.tcl
# Project     : CCSDS-SAT-TTC-IP (v2.43.16)
# Description : Automated Zynq-7035 + AD9361 Hardware Waterfall Benchmark Runner
#               Reuses existing Stage 2/3 bitstream (zero FPGA recompile).
# Usage       : xsdb scripts/run_z7035_hw_ber_ps7.tcl [smoke]
# ==============================================================================

set is_smoke 0
if {[llength $argv] > 0 && [lindex $argv 0] eq "smoke"} {
    set is_smoke 1
}

puts "======================================================================"
puts " CCSDS-SAT-TTC-IP (v2.43.16) -- Zynq-7035 + AD9361 HW Waterfall Suite"
puts " Mode: [expr {$is_smoke ? {SMOKE (20 HIL / 10 RF frames/pt)} : {FULL (400 HIL / 100 RF frames/pt)}}]"
puts "======================================================================"

set bit_candidates [concat \
    [glob -nocomplain "./vivado_z7035_stage2/*.runs/impl_1/*.bit"] \
    [glob -nocomplain "./vivado_z7035_stage2/hw_export/*.bit"] \
]
if {[llength $bit_candidates] == 0} {
    error "ERROR: Could not find Stage 2/3 .bit file under ./vivado_z7035_stage2!"
}
set BIT_FILE [file normalize [lindex $bit_candidates 0]]
set best_mtime [file mtime $BIT_FILE]
foreach cand $bit_candidates {
    set mt [file mtime $cand]
    if {$mt > $best_mtime} {
        set best_mtime $mt
        set BIT_FILE [file normalize $cand]
    }
}

set ps7_candidates [concat \
    [glob -nocomplain "./vivado_z7035_stage2/hw_export/ps7_init.tcl"] \
    [glob -nocomplain "./vivado_z7035_stage2/*.gen/sources_1/bd/system_stage2_lvds_bist/ip/*processing_system7*/ps7_init.tcl"] \
]
if {[llength $ps7_candidates] == 0} {
    error "ERROR: Could not find ps7_init.tcl!"
}
set PS7_INIT_TCL [file normalize [lindex $ps7_candidates 0]]

set saved_pyhome [expr {[info exists ::env(PYTHONHOME)] ? $::env(PYTHONHOME) : ""}]
set has_pyhome [info exists ::env(PYTHONHOME)]
unset -nocomplain ::env(PYTHONHOME)
if {$is_smoke} {
    set build_rc [catch {exec -ignorestderr python ./scripts/build_z7035_hw_ber_elf.py --smoke 2>@1} build_out]
} else {
    set build_rc [catch {exec -ignorestderr python ./scripts/build_z7035_hw_ber_elf.py 2>@1} build_out]
}
if {$has_pyhome} { set ::env(PYTHONHOME) $saved_pyhome }
puts $build_out
if {$build_rc != 0} {
    if {[lindex $::errorCode 0] eq "CHILDSTATUS"} {
        error "ERROR: HW Benchmark ELF build failed (exit [lindex $::errorCode 2])!"
    } elseif {$::errorCode ne "NONE"} {
        error "ERROR: HW Benchmark ELF build failed ($::errorCode)!"
    }
}

set ELF_FILE [file normalize [expr {$is_smoke ? "./build/hw_ber/hw_ber_bench_smoke.elf" : "./build/hw_ber/hw_ber_bench.elf"}]]
puts "  -> Bitstream : $BIT_FILE ([clock format $best_mtime -format {%Y-%m-%d %H:%M:%S}])"
puts "  -> HAL ELF   : $ELF_FILE"

connect
targets -set -nocase -filter {name =~ "arm*#0"}
rst -system
after 500

fpga -file $BIT_FILE
after 200

source $PS7_INIT_TCL
ps7_init
ps7_post_config
after 200

targets -set -nocase -filter {name =~ "arm*#0"}
rst -processor
after 50

proc mbx_rd {addr} {
    return [expr {[string trim [mrd -value $addr]]}]
}

set MBX_BASE 0x01000000
for {set off 0} {$off <= 0x960} {incr off 4} {
    mwr [expr {$MBX_BASE + $off}] 0x00000000
}

dow $ELF_FILE
after 100
con
puts "  -> \[RUNNING\] Zynq-7035 + AD9361 Hardware Waterfall Benchmark on Cortex-A9 #0..."

set last_key ""
set done_flag 0
for {set poll 0} {$poll < 3600} {incr poll} {
    after 1000
    catch {stop}
    if {[mbx_rd $MBX_BASE] == 0xCC5DB001} {
        set ph [mbx_rd [expr {$MBX_BASE + 0x008}]]
        set pr [mbx_rd [expr {$MBX_BASE + 0x00C}]]
        set tot [mbx_rd [expr {$MBX_BASE + 0x010}]]
        set k "${ph}_${pr}"
        if {$k ne $last_key} {
            puts [format "     ... Phase %d | Step %3d / %3d ..." $ph $pr $tot]
            set last_key $k
        }
        set done_flag [mbx_rd [expr {$MBX_BASE + 0x004}]]
        if {$done_flag != 0} { break }
    }
    con
}

catch {stop}
if {$done_flag == 2} {
    error "ERROR: Board firmware reported HAL/AD9361 initialization failure (done=2)!"
}
if {$done_flag == 0} {
    puts "  -> \[WARN\] Poll timeout reached before done_flag=1! Dumping partial mailbox..."
}

set sq_lsb    [mbx_rd [expr {$MBX_BASE + 0x018}]]
set best_ul_q [mbx_rd [expr {$MBX_BASE + 0x01C}]]
set best_dl_q [mbx_rd [expr {$MBX_BASE + 0x020}]]
set smoke_rd  [mbx_rd [expr {$MBX_BASE + 0x014}]]

puts [format "HW_BENCH_META: smoke=%d sq_lsb=%d best_ul_q=%d best_dl_q=%d done=%d" $smoke_rd $sq_lsb $best_ul_q $best_dl_q $done_flag]

set hil_keys [list \
    "HW_UL_BPSK_NRZL_BCH" \
    "HW_UL_BPSK_NRZL_LDPC" \
    "HW_UL_BPSK_NRZM_LDPC" \
    "HW_UL_BPSK_BIPHIL_BCH" \
    "HW_UL_QPSK_NRZL_BCH" \
    "HW_UL_OQPSK_NRZL_BCH" \
    "HW_UL_PCMPM_NRZL_BCH" \
    "HW_DL_BPSK_NRZL_RS_CONV" \
    "HW_UL_BPSK_CFO4PCT_BCH" \
]
# Effective bits per symbol (k_mod * R_fec) for Eb/N0 calibration
set hil_bps [list 0.8889 0.5000 0.5000 0.8889 1.7778 1.7778 0.8889 0.2333 0.8889]
set n_samp  [expr {170.0 * (255.0 / 16.0) * (255.0 / 16.0)}]

puts "\n\[PART 1\] Calibrated 9-Mode PL HIL Silicon FER Waterfalls (sigma=255, 4-SPS):"
for {set m 0} {$m < 9} {incr m} {
    set mkey [lindex $hil_keys $m]
    set bps  [lindex $hil_bps $m]
    set psum [mbx_rd [expr {$MBX_BASE + 0x068 + $m*4}]]
    set pcnt [mbx_rd [expr {$MBX_BASE + 0x08C + $m*4}]]
    set ps_in [expr {$pcnt > 0 ? (double($psum) * 256.0) / double($pcnt) : 0.0}]
    set rms_lsb [expr {sqrt($ps_in)}]
    puts [format "  -- %s (Active-Burst RMS=%.1f LSB, P_s=%.0f, N=%d, bps=%.4f) --" $mkey $rms_lsb $ps_in $pcnt $bps]
    for {set s 0} {$s < 12} {incr s} {
        set gq8  [mbx_rd [expr {$MBX_BASE + 0x038 + $s*4}]]
        set pass [mbx_rd [expr {$MBX_BASE + 0x0B0 + ($m*12 + $s)*4}]]
        set sent [mbx_rd [expr {$MBX_BASE + 0x260 + ($m*12 + $s)*4}]]
        set edac [mbx_rd [expr {$MBX_BASE + 0x410 + ($m*12 + $s)*4}]]
        set berr [mbx_rd [expr {$MBX_BASE + 0x5C0 + ($m*12 + $s)*4}]]
        set fer  [expr {$sent > 0 ? double($sent - $pass) / double($sent) : 1.0}]
        set ber  [expr {$sent > 0 ? double($berr) / double($sent * 128) : 0.5}]
        set g_lin [expr {double($gq8) / 256.0}]
        set ps_eff [expr {$ps_in * $g_lin * $g_lin}]
        set esn0_db [expr {$ps_eff > 1.0 ? 10.0 * log10((4.0 * $ps_eff) / $n_samp) : -99.0}]
        set ebn0_db [expr {$esn0_db - 10.0 * log10($bps)}]
        puts [format "    gain=%3d | Es/N0=%5.2f dB | Eb/N0=%5.2f dB | %3d/%3d | FER=%.4f | EDAC=%d" $gq8 $esn0_db $ebn0_db $pass $sent $fer $edac]
        puts [format "HW_BENCH_HIL: mode=%s gain_q8=%d rms_lsb=%.2f esn0_db=%.4f ebn0_db=%.4f pass=%d sent=%d fer=%.6f ber_est=%.6e edac=%d bit_errs=%d" \
            $mkey $gq8 $rms_lsb $esn0_db $ebn0_db $pass $sent $fer $ber $edac $berr]
    }
}

set rf_keys [list \
    "HW_RF_AD9361_BPSK_BCH" \
    "HW_RF_AD9361_BPSK_LDPC" \
    "HW_RF_AD9361_QPSK_BCH" \
]
puts "\n\[PART 2\] Real 2.2 GHz Cabled AD9361 RF Loopback Sensitivity Waterfalls (SQ=$sq_lsb, UL_Q=$best_ul_q, DL_Q=$best_dl_q):"
for {set m 0} {$m < 3} {incr m} {
    set mkey [lindex $rf_keys $m]
    puts "  -- $mkey --"
    for {set s 0} {$s < 12} {incr s} {
        set qdb  [mbx_rd [expr {$MBX_BASE + 0x770 + $s*4}]]
        set pass [mbx_rd [expr {$MBX_BASE + 0x7A0 + ($m*12 + $s)*4}]]
        set sent [mbx_rd [expr {$MBX_BASE + 0x830 + ($m*12 + $s)*4}]]
        set edac [mbx_rd [expr {$MBX_BASE + 0x8C0 + ($m*12 + $s)*4}]]
        set fer  [expr {$sent > 0 ? double($sent - $pass) / double($sent) : 1.0}]
        set atten_db [expr {double($qdb) / 4.0}]
        puts [format "    TX_Atten=%5.2f dB | %3d/%3d | FER=%.4f | EDAC=%d" $atten_db $pass $sent $fer $edac]
        puts [format "HW_BENCH_RF: mode=%s qdb=%d atten_db=%.2f pass=%d sent=%d fer=%.6f edac=%d" \
            $mkey $qdb $atten_db $pass $sent $fer $edac]
    }
}
puts "======================================================================"
