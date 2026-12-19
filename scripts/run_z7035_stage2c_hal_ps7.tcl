# ==============================================================================
# File Name   : run_z7035_stage2c_hal_ps7.tcl
# Project     : CCSDS-SAT-TTC-IP (v2.41.0)
# Target      : Analog Devices ADRV9361-Z7035 SOM + ADRV1CRR-BOB (USB-JTAG)
# Description : Stage 2C Extended 21-Case Bare-Metal C11 HAL Runner via XSDB:
#                 1. Auto-compiles the latest C11 HAL ELF via `build_z7035_stage2b_hal_elf.py`.
#                 2. Programs the Stage 2 PL bitstream and runs ps7_init.
#                 3. Issues `rst -processor` on Cortex-A9 #0.
#                 4. Clears the DDR3 Telemetry Mailbox (0x01000000) on arm*#0.
#                 5. Downloads and executes the compiled PS7 ARM Cortex-A9 ELF.
#                 6. Polls the Telemetry Mailbox (0xCC5D2C18) and prints the
#                    complete 20-Case Extended Stage 2C verification summary.
#
# Usage (from Windows CMD / PowerShell at repo root):
#   xsdb scripts/run_z7035_stage2c_hal_ps7.tcl [optional/path/to/stage2_hal.elf]
# ==============================================================================

puts "======================================================================"
puts " CCSDS-SAT-TTC-IP (v2.41.0) -- Stage 2C Extended 21-Case C11 HAL Runner"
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
    [glob -nocomplain "./vivado_z7035_stage2/*.srcs/sources_1/bd/system_stage2_lvds_bist/ip/*processing_system7*/ps7_init.tcl"] \
]
if {[llength $ps7_candidates] == 0} {
    error "ERROR: Could not find ps7_init.tcl!"
}
set PS7_INIT_TCL [file normalize [lindex $ps7_candidates 0]]

if {[llength $argv] == 0 && [file exists "./scripts/build_z7035_stage2b_hal_elf.py"]} {
    puts "  -> Building latest C11 HAL ELF from sw/z7035_stage2b_rf_loopback_test.c..."
    set saved_pyhome [expr {[info exists ::env(PYTHONHOME)] ? $::env(PYTHONHOME) : ""}]
    set has_pyhome [info exists ::env(PYTHONHOME)]
    unset -nocomplain ::env(PYTHONHOME)
    set build_rc [catch {exec -ignorestderr python ./scripts/build_z7035_stage2b_hal_elf.py 2>@1} build_out]
    if {$has_pyhome} { set ::env(PYTHONHOME) $saved_pyhome }
    puts $build_out
    if {$build_rc != 0} {
        if {[lindex $::errorCode 0] eq "CHILDSTATUS"} {
            error "ERROR: C11 HAL ELF build failed (exit [lindex $::errorCode 2])! Aborting XSDB run instead of loading a stale ELF."
        } elseif {$::errorCode ne "NONE"} {
            error "ERROR: C11 HAL ELF build failed ($::errorCode)! Aborting XSDB run instead of loading a stale ELF."
        }
    }
}

set ELF_FILE ""
if {[llength $argv] >= 1} {
    set ELF_FILE [file normalize [lindex $argv 0]]
} else {
    set elf_candidates [concat \
        [glob -nocomplain "./build/stage2*_hal/*.elf"] \
        [glob -nocomplain "./vitis_z7035_stage2*/*/Debug/*.elf"] \
        [glob -nocomplain "./vitis_z7035_stage2*/*/Release/*.elf"] \
        [glob -nocomplain "./vitis_z7035_stage2*/*/build/*.elf"] \
    ]
    if {[llength $elf_candidates] > 0} {
        set ELF_FILE [file normalize [lindex $elf_candidates 0]]
    }
}

if {$ELF_FILE eq "" || ![file exists $ELF_FILE]} {
    puts "  -> No compiled Stage 2 HAL .elf found."
    puts "  -> Build in Vitis or run: python scripts/build_z7035_stage2b_hal_elf.py"
    error "Missing Stage 2 HAL .elf executable."
}

puts "  -> Bitstream : $BIT_FILE ([clock format [file mtime $BIT_FILE] -format {%Y-%m-%d %H:%M:%S}])"
puts "  -> PS7 Init  : $PS7_INIT_TCL"
puts "  -> HAL ELF   : $ELF_FILE ([clock format [file mtime $ELF_FILE] -format {%Y-%m-%d %H:%M:%S}])"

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
    set raw [string trim [mrd -value $addr]]
    return [expr {$raw}]
}

set MBX_BASE 0x01000000
for {set off 0} {$off <= 0x180} {incr off 4} {
    mwr [expr {$MBX_BASE + $off}] 0x00000000
}

dow $ELF_FILE
after 100
con
puts "  -> \[RUNNING\] Stage 2C Extended 21-Case C11 HAL ELF executing on Cortex-A9 #0..."

set last_step 0
set done_flag 0
for {set poll 0} {$poll < 480} {incr poll} {
    after 250
    catch {stop}
    set magic [mbx_rd [expr {$MBX_BASE + 0x00}]]
    if {$magic == 0xCC5D2C18} {
        set cur_step  [mbx_rd [expr {$MBX_BASE + 0x0C}]]
        set tot_cases [mbx_rd [expr {$MBX_BASE + 0x34}]]
        if {$cur_step != $last_step} {
            puts "     ... Cortex-A9 executing Case $cur_step / $tot_cases ..."
            set last_step $cur_step
        }
        set done_flag [mbx_rd [expr {$MBX_BASE + 0x04}]]
        if {$done_flag == 1} {
            break
        }
    }
    con
}

catch {stop}
set egse_id   [mbx_rd [expr {$MBX_BASE + 0x10}]]
set flight_id [mbx_rd [expr {$MBX_BASE + 0x14}]]
set bridge_id [mbx_rd [expr {$MBX_BASE + 0x18}]]
set l_clk_hz  [mbx_rd [expr {$MBX_BASE + 0x1C}]]
set sq_lsb    [mbx_rd [expr {$MBX_BASE + 0x20}]]
set sc_swap   [mbx_rd [expr {$MBX_BASE + 0x24}]]
set pn_locked [mbx_rd [expr {$MBX_BASE + 0x28}]]
set pass_cnt  [mbx_rd [expr {$MBX_BASE + 0x30}]]
set tot_cases [mbx_rd [expr {$MBX_BASE + 0x34}]]
if {$tot_cases == 0 || $tot_cases > 21} {
    set tot_cases 21
}

set case_names [list \
    " 1. BPSK + NRZ-L + TM (4-SPS, 16B Pre)" \
    " 2. BPSK + NRZ-M + TM (4-SPS, 16B Pre)" \
    " 3. BPSK + Bi-Phi-L + TM (4-SPS, 16B Pre)" \
    " 4. QPSK + NRZ-L + TM (4-SPS, 16B Pre)" \
    " 5. OQPSK + NRZ-L + TM (4-SPS, 16B Pre)" \
    " 6. PCM/PM + NRZ-L + TM (4-SPS, 16B Pre)" \
    " 7. QPSK + NRZ-M + TM (4-SPS, 16B Pre)" \
    " 8. OQPSK + NRZ-M + TM (4-SPS, 16B Pre)" \
    " 9. BPSK + Short-LDPC(128,64) + TM_RAND" \
    "10. BPSK + AES-128-CTR/MAC SDLS" \
    "11. BPSK + AES-128-GCM (128b GHASH) SDLS" \
    "12. BPSK + AOS FHEC=1 (RS Q=191)" \
    "13. BPSK + USLP (PROTO=4, RS Q=190, RAND)" \
    "14. BPSK + TM + 48b CUC OBT SecHdr (Q=187)" \
    "15. BPSK + 8-Octet  0x55 Preamble (0x0808)" \
    "16. BPSK + 24-Octet 0x55 Preamble (0x1818)" \
    "17. BPSK + 32-Octet 0x55 Preamble (0x2020)" \
    "18. BPSK + 64-Octet 0x55 Preamble (0x4040)" \
    "19. BPSK + Proximity-1 (CRC-32, COP-P PLCW)" \
    "20. BPSK + COP-1 Go-Back-N Auto-Retransmit" \
    "21. BPSK + PL HIL Orbital Doppler/Rician/Fade" \
]

puts "\n======================================================================"
puts " STAGE 2C EXTENDED $tot_cases-CASE C11 HAL TELEMETRY MAILBOX (0x01000000)"
puts "======================================================================"
puts [format "  \[STEP 1\] IDs Verified : EGSE=0x%08X | Flight=0x%08X | Bridge=0x%08X" $egse_id $flight_id $bridge_id]
puts [format "  \[STEP 2/3\] S-Band RF  : DATA_CLK=%.2f MHz | Squelch=%d LSB | SingleCableSwap=%d" [expr {$l_clk_hz / 1.0e6}] $sq_lsb $sc_swap]
puts [format "  \[STEP 4\] T4B Ranging  : pn_All_Locked_out = %d\n" $pn_locked]

set ed_base [expr {$MBX_BASE + 0x38 + ($tot_cases * 4)}]
set cl_base [expr {$MBX_BASE + 0x38 + ($tot_cases * 8)}]

for {set i 0} {$i < $tot_cases} {incr i} {
    set st   [mbx_rd [expr {$MBX_BASE + 0x38 + ($i * 4)}]]
    set ed   [mbx_rd [expr {$ed_base + ($i * 4)}]]
    set cl   [mbx_rd [expr {$cl_base + ($i * 4)}]]
    set name [lindex $case_names $i]
    if {$st == 1} {
        puts [format "  \[PASS\] %-43s | EDAC=0x%08X | V(R)=%d" $name $ed [expr {$cl & 0xFF}]]
    } else {
        puts [format "  \[FAIL\] %-43s | Status=0x%04X | EDAC=0x%08X | CLCW=0x%08X" $name $st $ed $cl]
    }
}

puts "======================================================================"
puts [format " STAGE 2C EXTENDED C11 HAL SUMMARY: %d / %d CASES PASSED" $pass_cnt $tot_cases]
puts "======================================================================"
