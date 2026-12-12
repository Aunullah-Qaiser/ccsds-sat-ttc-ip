# ==============================================================================
# File Name   : run_z7035_stage3_char_ps7.tcl
# Project     : CCSDS-SAT-TTC-IP (v2.43.1)
# Description : Stage 3 Calibrated 6-Mode Implementation Loss, Async RFPLL CFO,
#               & Analog TX Attenuation Sensitivity Runner via XSDB.
# Usage       : xsdb scripts/run_z7035_stage3_char_ps7.tcl
# ==============================================================================

puts "======================================================================"
puts " CCSDS-SAT-TTC-IP (v2.43.1) -- Stage 3 Calibrated Implementation Loss"
puts "======================================================================"

set bit_candidates [concat \
    [glob -nocomplain "./vivado_z7035_stage2/*.runs/impl_1/*.bit"] \
    [glob -nocomplain "./vivado_z7035_stage2/hw_export/*.bit"] \
]
if {[llength $bit_candidates] == 0} {
    error "ERROR: Could not find Stage 2 .bit file under ./vivado_z7035_stage2!"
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
set build_rc [catch {exec -ignorestderr python ./scripts/build_z7035_stage3_hal_elf.py 2>@1} build_out]
if {$has_pyhome} { set ::env(PYTHONHOME) $saved_pyhome }
puts $build_out
if {$build_rc != 0} {
    if {[lindex $::errorCode 0] eq "CHILDSTATUS"} {
        error "ERROR: Stage 3 ELF build failed (exit [lindex $::errorCode 2])!"
    } elseif {$::errorCode ne "NONE"} {
        error "ERROR: Stage 3 ELF build failed ($::errorCode)!"
    }
}

set ELF_FILE [file normalize "./build/stage3_hal/stage3_hal.elf"]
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
for {set off 0} {$off <= 0x640} {incr off 4} {
    mwr [expr {$MBX_BASE + $off}] 0x00000000
}

dow $ELF_FILE
after 100
con
puts "  -> \[RUNNING\] Stage 3 Calibrated 6-Mode Characterization on Cortex-A9 #0..."

set last_key ""
set done_flag 0
for {set poll 0} {$poll < 2400} {incr poll} {
    after 1000
    catch {stop}
    if {[mbx_rd $MBX_BASE] == 0xCC5D3005} {
        set ph [mbx_rd [expr {$MBX_BASE + 0x08}]]
        set pr [mbx_rd [expr {$MBX_BASE + 0x0C}]]
        set k "${ph}_${pr}"
        if {$k ne $last_key} {
            puts "     ... Phase $ph | Step $pr ..."
            set last_key $k
        }
        set done_flag [mbx_rd [expr {$MBX_BASE + 0x04}]]
        if {$done_flag != 0} { break }
    }
    con
}

catch {stop}
if {$done_flag == 0} {
    puts "  -> \[WARN\] Poll timeout reached before done_flag=1! Printing partial mailbox..."
}
set sq_lsb [mbx_rd [expr {$MBX_BASE + 0x10}]]

puts "\n======================================================================"
puts " STAGE 3 CALIBRATED CHARACTERIZATION RESULTS (SQ=$sq_lsb LSB)"
puts "======================================================================"

puts "\n\[PART A\] Async TX-RX RFPLL Symmetric +-150 kHz CFO A/B Sweep (FLL=0 vs FLL=1, 16/32/64B Preambles):"
for {set p 0} {$p < 3} {incr p} {
    set pre_oct [mbx_rd [expr {$MBX_BASE + 0x370 + $p*4}]]
    puts [format "  -- Preamble = %2d octets --" $pre_oct]
    for {set i 0} {$i < 11} {incr i} {
        set raw_hz [mbx_rd [expr {$MBX_BASE + 0x344 + $i*4}]]
        set hz [expr {$raw_hz >= 0x80000000 ? $raw_hz - 0x100000000 : $raw_hz}]
        set p0 [mbx_rd [expr {$MBX_BASE + 0x37C + ((0*3 + $p)*11 + $i)*4}]]
        set s0 [mbx_rd [expr {$MBX_BASE + 0x484 + ((0*3 + $p)*11 + $i)*4}]]
        set p1 [mbx_rd [expr {$MBX_BASE + 0x37C + ((1*3 + $p)*11 + $i)*4}]]
        set s1 [mbx_rd [expr {$MBX_BASE + 0x484 + ((1*3 + $p)*11 + $i)*4}]]
        set raw_est [mbx_rd [expr {$MBX_BASE + 0x5B4 + ($p*11 + $i)*4}]]
        set est_q16 [expr {$raw_est >= 0x80000000 ? $raw_est - 0x100000000 : $raw_est}]
        set est_hz  [expr {round(double($est_q16) * 1500000.0 / 65536.0)}]
        puts [format "    CFO=%+7d Hz | FLL=0: %2d/%2d | FLL=1: %2d/%2d | Tracked=%+7d Hz (q16=%+6d)" $hz $p0 $s0 $p1 $s1 $est_hz $est_q16]
    }
}

# Exact CLT Gaussian complex noise power per sample at sigma=255:
# N_samp = 170.0 * (255/16)^2 = 43182.65625 LSB^2; 4-SPS processing gain = 4x
set mnames [list \
    "UL BPSK  + NRZ-L + BCH(63,56)" \
    "UL BPSK  + NRZ-L + Short-LDPC(128,64)" \
    "UL BPSK  + NRZ-M + BCH(63,56)" \
    "UL QPSK  + NRZ-L + BCH(63,56)" \
    "UL OQPSK + NRZ-L + BCH(63,56)" \
    "DL BPSK  + NRZ-L + RS(255,223)+Viterbi" \
]
# Effective bits per symbol (k_mod * R_fec) for Eb/N0 calibration:
set mbps   [list 0.8889 0.5000 0.8889 1.7778 1.7778 0.2333]
set msig   [list 255.0  255.0  255.0  255.0  255.0  255.0]
set qgains [list 256 200 160 130 105 85 68 52]

puts "\n\[PART B\] Calibrated 6-Mode Unclipped PL HIL (BypassFlush + 200 frames/pt) FER Waterfalls:"
for {set m 0} {$m < 6} {incr m} {
    set psum [mbx_rd [expr {$MBX_BASE + 0x074 + $m*4}]]
    set pcnt [mbx_rd [expr {$MBX_BASE + 0x08C + $m*4}]]
    set ps_in [expr {$pcnt > 0 ? (double($psum) * 256.0) / double($pcnt) : 0.0}]
    set rms_lsb [expr {sqrt($ps_in)}]
    set bps [lindex $mbps $m]
    set sig [lindex $msig $m]
    set n_samp [expr {170.0 * ($sig / 16.0) * ($sig / 16.0)}]
    puts [format "  -- %s (Active-Burst RMS=%.1f LSB, P_s=%.0f, N=%d, sigma=%.0f) --" [lindex $mnames $m] $rms_lsb $ps_in $pcnt $sig]
    for {set s 0} {$s < 8} {incr s} {
        set gq8 [mbx_rd [expr {$MBX_BASE + 0x054 + $s*4}]]
        set pass [mbx_rd [expr {$MBX_BASE + 0x0A4 + ($m*8 + $s)*4}]]
        set sent [mbx_rd [expr {$MBX_BASE + 0x164 + ($m*8 + $s)*4}]]
        set edac [mbx_rd [expr {$MBX_BASE + 0x224 + ($m*8 + $s)*4}]]
        set fer  [expr {$sent > 0 ? double($sent - $pass) / double($sent) : 1.0}]
        set g_lin [expr {double($gq8) / 256.0}]
        set ps_eff [expr {$ps_in * $g_lin * $g_lin}]
        set esn0_db [expr {$ps_eff > 1.0 ? 10.0 * log10((4.0 * $ps_eff) / $n_samp) : -99.0}]
        set ebn0_db [expr {$esn0_db - 10.0 * log10($bps)}]
        puts [format "    gain=%3d | Es/N0=%5.2f dB | Eb/N0=%5.2f dB | %2d/%2d | FER=%.3f | EDAC=%d" $gq8 $esn0_db $ebn0_db $pass $sent $fer $edac]
    }
}

puts "\n\[PART C\] Analog AD9361 TX Attenuation Sensitivity:"
for {set i 0} {$i < 8} {incr i} {
    set qdb  [mbx_rd [expr {$MBX_BASE + 0x2E4 + $i*4}]]
    set pass [mbx_rd [expr {$MBX_BASE + 0x304 + $i*4}]]
    set sent [mbx_rd [expr {$MBX_BASE + 0x324 + $i*4}]]
    puts [format "  TX_Atten=%2d.%.2d dB | %2d / %2d passed" [expr {$qdb/4}] [expr {($qdb%4)*25}] $pass $sent]
}
puts "\n\[PART D\] Lock Detector Negative/LOS, RS EDAC CSR & Continuous S-Curve Orbital Doppler:"
set ln_pass  [mbx_rd [expr {$MBX_BASE + 0x58C}]]
set ln_tot   [mbx_rd [expr {$MBX_BASE + 0x590}]]
set los_pass [mbx_rd [expr {$MBX_BASE + 0x594}]]
set clcw_on  [mbx_rd [expr {$MBX_BASE + 0x598}]]
set clcw_off [mbx_rd [expr {$MBX_BASE + 0x59C}]]
set dp_pass  [mbx_rd [expr {$MBX_BASE + 0x5A0}]]
set dp_sent  [mbx_rd [expr {$MBX_BASE + 0x5A4}]]
set lmon_on  [mbx_rd [expr {$MBX_BASE + 0x5A8}]]
set lmon_off [mbx_rd [expr {$MBX_BASE + 0x5AC}]]
set dl_rs    [mbx_rd [expr {$MBX_BASE + 0x5B0}]]
puts [format "  D1 Noise-Only Rejection : %2d / %2d (no false lock)" $ln_pass $ln_tot]
puts [format "  D2 Loss-of-Signal (LOS) : %s (CLCW 0x%08X->0x%08X | MON 0x%08X->0x%08X)" [expr {$los_pass ? "PASS" : "FAIL"}] $clcw_on $clcw_off $lmon_on $lmon_off]
puts [format "  D3 S-Curve Doppler Ramp : %2d / %2d passed" $dp_pass $dp_sent]
puts [format "  D4 EGSE RS_EDAC_MON     : %d corrected symbols (CSR 0x60)" $dl_rs]
puts "======================================================================"
