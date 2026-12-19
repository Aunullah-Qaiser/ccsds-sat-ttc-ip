# ==============================================================================
# File Name   : run_z7035_stage2c_matrix_xsdb_test.tcl
# Project     : CCSDS-SAT-TTC-IP (v2.41.0)
# Target      : Analog Devices ADRV9361-Z7035 SOM + ADRV1CRR-BOB (USB-JTAG)
# Description : Stage 2C Multi-Case S-Band (2200.00 MHz) 4-SPS SRRC + Gardner TED + 16B Preamble RF Matrix
#               Verification via XSDB over JTAG (BIST Reg 0x3F5 = 0x00).
#
#               Uses the proven {0xDC, 0xDC, 0x04} (24.00 MHz DATA_CLK,
#               6.00 MSPS 1:1) S-Band RF profile and adaptive 1D (BPSK) vs 2D
#               (QPSK/OQPSK) RF gain profiles to verify 9 CCSDS configurations
#               over the physical J2 (TX1A) -> J1 (RX1A) SMA coax jumper:
#                 1. BPSK  + NRZ-L   + TM + BCH(63,56) / RS(255,223) [Baseline]
#                 2. BPSK  + NRZ-M   + TM + BCH(63,56) / RS(255,223)
#                 3. BPSK  + BiPhi-L + TM + BCH(63,56) / RS(255,223)
#                 4. QPSK  + NRZ-L   + TM + BCH(63,56) / RS(255,223)
#                 5. OQPSK + NRZ-L   + TM + BCH(63,56) / RS(255,223)
#                 6. BPSK  + NRZ-L   + TM + Short-LDPC(128,64) + TM_RAND_EN=1
#                 7. BPSK  + NRZ-L   + TM + AES-128-CTR/MAC SDLS (Enc+Auth)
#                 8. BPSK  + NRZ-L   + AOS (FHEC=1, RS Q=191)
#                 9. BPSK  + NRZ-L   + USLP (RS Q=190)
#
# Usage (from Windows CMD / PowerShell at repo root):
#   xsdb scripts/run_z7035_stage2c_matrix_xsdb_test.tcl
# ==============================================================================

puts "======================================================================"
puts " CCSDS-SAT-TTC-IP (v2.41.0) -- Stage 2C S-Band (2.2 GHz) 4-SPS RF Matrix"
puts "======================================================================"

set bit_candidates [concat \
    [glob -nocomplain "./vivado_z7035_stage2/hw_export/*.bit"] \
    [glob -nocomplain "./vivado_z7035_stage2/*.runs/impl_1/*.bit"] \
]
if {[llength $bit_candidates] == 0} {
    error "ERROR: Could not find Stage 2 .bit file under ./vivado_z7035_stage2!"
}
set BIT_FILE [file normalize [lindex $bit_candidates 0]]

set ps7_candidates [concat \
    [glob -nocomplain "./vivado_z7035_stage2/hw_export/ps7_init.tcl"] \
    [glob -nocomplain "./vivado_z7035_stage2/*.gen/sources_1/bd/system_stage2_lvds_bist/ip/*processing_system7*/ps7_init.tcl"] \
    [glob -nocomplain "./vivado_z7035_stage2/*.srcs/sources_1/bd/system_stage2_lvds_bist/ip/*processing_system7*/ps7_init.tcl"] \
]
if {[llength $ps7_candidates] == 0} {
    error "ERROR: Could not find ps7_init.tcl!"
}
set PS7_INIT_TCL [file normalize [lindex $ps7_candidates 0]]

connect
targets -set -nocase -filter {name =~ "arm*#0"}
rst -system
after 200

puts "  -> Programming Zynq-7035 PL FPGA fabric (Stage 2C 4-SPS S-Band Matrix)..."
fpga -file $BIT_FILE
after 200

puts "  -> Initializing Zynq-7035 PS7 Clocks & M_AXI_GP0..."
source $PS7_INIT_TCL
ps7_init
ps7_post_config
after 200

proc reg_wr {addr val} { mwr -force $addr $val }
proc reg_rd {addr}     { return [lindex [mrd -force -value $addr] 0] }

set GPIO_BASE       0x41200000
set EGSE_CSR        0x43C00000
set EGSE_FIFO       0x43C10000
set FLIGHT_CSR      0x43C20000
set FLIGHT_FIFO     0x43C30000
set AD9361_BRIDGE   0x43C40000

proc ad9361_spi_wr {reg_addr reg_val} {
    global AD9361_BRIDGE
    set cmd [expr {(1 << 31) | (($reg_addr & 0x3FF) << 8) | ($reg_val & 0xFF)}]
    reg_wr [expr {$AD9361_BRIDGE + 0x10}] $cmd
    after 1
}

proc ad9361_spi_rd {reg_addr} {
    global AD9361_BRIDGE
    set cmd [expr {(($reg_addr & 0x3FF) << 8)}]
    reg_wr [expr {$AD9361_BRIDGE + 0x10}] $cmd
    after 1
    return [expr {[reg_rd [expr {$AD9361_BRIDGE + 0x10}]] & 0xFF}]
}

proc wait_spi_bit {reg_addr bit_idx exp_val timeout_ms} {
    for {set t 0} {$t < $timeout_ms} {incr t} {
        set v [ad9361_spi_rd $reg_addr]
        if {[expr {($v >> $bit_idx) & 1}] == $exp_val} { return 1 }
        after 1
    }
    return 0
}

proc unpack_iq_mag {raw_word} {
    set i_u12 [expr {$raw_word & 0xFFF}]
    set q_u12 [expr {($raw_word >> 16) & 0xFFF}]
    set i_s12 [expr {($i_u12 >= 2048) ? ($i_u12 - 4096) : $i_u12}]
    set q_s12 [expr {($q_u12 >= 2048) ? ($q_u12 - 4096) : $q_u12}]
    set abs_i [expr {abs($i_s12)}]
    set abs_q [expr {abs($q_s12)}]
    return [list $i_s12 $q_s12 [expr {($abs_i > $abs_q) ? $abs_i : $abs_q}]]
}

proc make_bridge_ctrl {squelch_lsb mode_1r1t clr_fifo} {
    set sq [expr {($squelch_lsb < 1) ? 1 : (($squelch_lsb > 2047) ? 2047 : $squelch_lsb)}]
    set m1 [expr {$mode_1r1t ? (1 << 6) : 0}]
    set cf [expr {$clr_fifo  ? (1 << 11) : 0}]
    return [expr {($sq << 16) | (9 << 12) | $cf | $m1 | 0x0F}]
}

proc set_ad9361_tx_atten_quarter_db {qdb} {
    set lo [expr {$qdb & 0xFF}]
    set hi [expr {($qdb >> 8) & 0x01}]
    ad9361_spi_wr 0x073 $lo
    ad9361_spi_wr 0x074 $hi
    ad9361_spi_wr 0x075 $lo
    ad9361_spi_wr 0x076 $hi
    ad9361_spi_wr 0x077 0x40
}

proc apply_rf_gain_pair {tx_qdb rx_idx} {
    global cur_tx_qdb cur_rx_idx
    if {$tx_qdb == $cur_tx_qdb && $rx_idx == $cur_rx_idx} {
        return
    }
    set_ad9361_tx_atten_quarter_db $tx_qdb
    ad9361_spi_wr 0x109 $rx_idx
    ad9361_spi_wr 0x10C $rx_idx
    set cur_tx_qdb $tx_qdb
    set cur_rx_idx $rx_idx
    after 10
}

proc set_ad9361_rf_phase_and_framing {quad_idx base_010 r011 ch_swap_en} {
    set swap_bits [expr {$ch_swap_en ? 0x30 : 0x00}]
    set core_010  [expr {(($base_010 & 0x0F) | 0x0C) | $swap_bits}]
    if {$quad_idx == 0} {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0xC0}]; ad9361_spi_wr 0x03D 0xFF
    } elseif {$quad_idx == 1} {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0x80}]; ad9361_spi_wr 0x03D 0xFF
    } elseif {$quad_idx == 2} {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0x40}]; ad9361_spi_wr 0x03D 0xFF
    } elseif {$quad_idx == 3} {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0x00}]; ad9361_spi_wr 0x03D 0xFF
    } elseif {$quad_idx == 4} {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0xC0}]; ad9361_spi_wr 0x03D 0xC0
    } else {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0x80}]; ad9361_spi_wr 0x03D 0xC0
    }
    ad9361_spi_wr 0x011 $r011
    after 2
}

proc gate_phy_rx_fifos_during_spi {gpio_straps} {
    global GPIO_BASE AD9361_BRIDGE
    reg_wr $GPIO_BASE [expr {$gpio_straps | (1 << 6)}]
    reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl 2047 0 1]
    after 2
}

proc arm_phy_modem_for_packet {sq_val gpio_straps} {
    global GPIO_BASE AD9361_BRIDGE EGSE_FIFO FLIGHT_FIFO FLIGHT_CSR EGSE_CSR
    reg_wr $GPIO_BASE [expr {$gpio_straps | (1 << 6)}]
    reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl $sq_val 0 1]
    foreach fbase [list $EGSE_FIFO $FLIGHT_FIFO] {
        reg_wr [expr {$fbase + 0x08}] 0x000000A5
        reg_wr [expr {$fbase + 0x18}] 0x000000A5
        reg_wr [expr {$fbase + 0x00}] 0xFFFFFFFF
    }
    reg_wr [expr {$FLIGHT_CSR + 0x18}] 0x00010001
    reg_wr [expr {$FLIGHT_CSR + 0x1C}] 0x00010001
    reg_wr [expr {$EGSE_CSR   + 0x18}] 0x00010001
    reg_wr [expr {$EGSE_CSR   + 0x1C}] 0x00010001
    after 3
    reg_wr $GPIO_BASE $gpio_straps
    after 2
}

proc find_quiet_squelch_floor {start_sq} {
    global AD9361_BRIDGE
    set sq [expr {($start_sq < 24) ? 24 : $start_sq}]
    while {$sq <= 500} {
        reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl $sq 0 1]
        after 6
        set idle_rx1 [reg_rd [expr {$AD9361_BRIDGE + 0x18}]]
        set idle_rx2 [reg_rd [expr {$AD9361_BRIDGE + 0x20}]]
        if {$idle_rx1 == 0 && $idle_rx2 == 0} {
            return [expr {$sq + 4}]
        }
        set sq [expr {$sq + 6}]
    }
    return 96
}

# 1. Verify IDs
set egse_id   [reg_rd $EGSE_CSR]
set flight_id [reg_rd $FLIGHT_CSR]
set bridge_id [reg_rd $AD9361_BRIDGE]
if {$egse_id != 0xCC5D0230 || $flight_id != 0xCC5D0230 || $bridge_id != 0xAD936102} {
    error "FAIL: Unexpected core or bridge ID readback!"
}
puts [format "\[STEP 1\] IDs Verified: EGSE=0x%08X | Flight=0x%08X | Bridge=0x%08X \[PASS\]" \
    $egse_id $flight_id $bridge_id]

# Gate PHY RX FIFOs with pn_ranging_en_cfg=1 (bit 6) during all SPI/RF calibration
set calib_gpio [expr {(1 << 2) | (1 << 6) | (1 << 7) | (1 << 13)}]
gate_phy_rx_fifos_during_spi $calib_gpio

# 2. Configure AD9361 for 2200.00 MHz S-Band ({0xDC, 0xDC, 0x04}, BIST=0x00)
reg_wr [expr {$AD9361_BRIDGE + 0x04}] 0x07FF900A
after 20
reg_wr [expr {$AD9361_BRIDGE + 0x04}] 0x07FF900F
after 20

ad9361_spi_wr 0x000 0x00
ad9361_spi_wr 0x3DF 0x01
ad9361_spi_wr 0x2A6 0x0E; ad9361_spi_wr 0x2A8 0x0E
ad9361_spi_wr 0x292 0x08; ad9361_spi_wr 0x293 0x80; ad9361_spi_wr 0x294 0x00
ad9361_spi_wr 0x2AB 0x07; ad9361_spi_wr 0x2AC 0xFF; ad9361_spi_wr 0x009 0x07
after 20

ad9361_spi_wr 0x045 0x00; ad9361_spi_wr 0x046 0x02; ad9361_spi_wr 0x048 0xE8
ad9361_spi_wr 0x049 0x5B; ad9361_spi_wr 0x04A 0x35; ad9361_spi_wr 0x04B 0xE0
ad9361_spi_wr 0x04E 0x10; ad9361_spi_wr 0x043 0x00; ad9361_spi_wr 0x042 0x60
ad9361_spi_wr 0x041 0x06; ad9361_spi_wr 0x044 0x13
ad9361_spi_wr 0x03F 0x05; ad9361_spi_wr 0x03F 0x01
ad9361_spi_wr 0x04C 0x86; ad9361_spi_wr 0x04D 0x01; ad9361_spi_wr 0x04D 0x05
wait_spi_bit 0x05E 7 1 50

ad9361_spi_wr 0x009 0x17
ad9361_spi_wr 0x002 0xDC
ad9361_spi_wr 0x003 0xDC
ad9361_spi_wr 0x004 0x03
ad9361_spi_wr 0x00A 0x04

ad9361_spi_wr 0x03D 0xFF; ad9361_spi_wr 0x03E 0x0F; ad9361_spi_wr 0x03C 0x23
ad9361_spi_wr 0x010 0xCC; ad9361_spi_wr 0x011 0x00; ad9361_spi_wr 0x012 0x10
ad9361_spi_wr 0x006 0x0F; ad9361_spi_wr 0x007 0x0F
ad9361_spi_wr 0x018 0x00; ad9361_spi_wr 0x019 0x00; ad9361_spi_wr 0x01A 0x00; ad9361_spi_wr 0x01B 0x00
ad9361_spi_wr 0x023 0xFF; ad9361_spi_wr 0x026 0x00; ad9361_spi_wr 0x00B 0x00; ad9361_spi_wr 0x00C 0x00
ad9361_spi_wr 0x00D 0x03; ad9361_spi_wr 0x00F 0x04; ad9361_spi_wr 0x01C 0x10; ad9361_spi_wr 0x01D 0x01
ad9361_spi_wr 0x035 0x00; ad9361_spi_wr 0x036 0xFF; ad9361_spi_wr 0x03A 0x27; ad9361_spi_wr 0x020 0x00; ad9361_spi_wr 0x027 0x03

ad9361_spi_wr 0x261 0x00; ad9361_spi_wr 0x2A1 0x00
ad9361_spi_wr 0x248 0x0B; ad9361_spi_wr 0x288 0x0B
ad9361_spi_wr 0x246 0x02; ad9361_spi_wr 0x286 0x02
ad9361_spi_wr 0x249 0x8E; ad9361_spi_wr 0x289 0x8E
ad9361_spi_wr 0x23B 0x80; ad9361_spi_wr 0x27B 0x80
ad9361_spi_wr 0x243 0x0D; ad9361_spi_wr 0x283 0x0D
ad9361_spi_wr 0x23D 0x00; ad9361_spi_wr 0x27D 0x00
ad9361_spi_wr 0x015 0x04; ad9361_spi_wr 0x014 0x0D; ad9361_spi_wr 0x013 0x01
after 5
ad9361_spi_wr 0x23D 0x04; wait_spi_bit 0x244 7 1 50
ad9361_spi_wr 0x27D 0x04; wait_spi_bit 0x284 7 1 50
ad9361_spi_wr 0x23D 0x00; ad9361_spi_wr 0x27D 0x00

ad9361_spi_wr 0x23A 0x4A; ad9361_spi_wr 0x239 0xC0; ad9361_spi_wr 0x242 0x0D; ad9361_spi_wr 0x238 0x68
ad9361_spi_wr 0x245 0x00; ad9361_spi_wr 0x251 0x09; ad9361_spi_wr 0x250 0x70; ad9361_spi_wr 0x23B 0x91
ad9361_spi_wr 0x23E 0xD4; ad9361_spi_wr 0x23F 0xDF; ad9361_spi_wr 0x240 0x09

ad9361_spi_wr 0x27A 0x4A; ad9361_spi_wr 0x279 0xC0; ad9361_spi_wr 0x282 0x0D; ad9361_spi_wr 0x278 0x70
ad9361_spi_wr 0x285 0x00; ad9361_spi_wr 0x291 0x09; ad9361_spi_wr 0x290 0x70; ad9361_spi_wr 0x27B 0x8F
ad9361_spi_wr 0x27E 0xD4; ad9361_spi_wr 0x27F 0xDF; ad9361_spi_wr 0x280 0x09

ad9361_spi_wr 0x233 0x00; ad9361_spi_wr 0x234 0x00; ad9361_spi_wr 0x235 0x00; ad9361_spi_wr 0x232 0x00; ad9361_spi_wr 0x231 0x6E; ad9361_spi_wr 0x005 0x11
ad9361_spi_wr 0x273 0x00; ad9361_spi_wr 0x274 0x00; ad9361_spi_wr 0x275 0x00; ad9361_spi_wr 0x272 0x00; ad9361_spi_wr 0x271 0x6E; ad9361_spi_wr 0x005 0x11
wait_spi_bit 0x247 1 1 50; wait_spi_bit 0x287 1 1 50

set gm_table [list \
    {0x0F 0x78 0x00} {0x0E 0x74 0x0D} {0x0D 0x70 0x15} {0x0C 0x6C 0x1B} \
    {0x0B 0x68 0x21} {0x0A 0x64 0x25} {0x09 0x60 0x29} {0x08 0x5C 0x2C} \
    {0x07 0x58 0x2F} {0x06 0x54 0x31} {0x05 0x50 0x33} {0x04 0x4C 0x34} \
    {0x03 0x48 0x35} {0x02 0x30 0x3A} {0x01 0x18 0x3D} {0x00 0x00 0x3E} \
]
ad9361_spi_wr 0x13F 0x02
foreach gm_ent $gm_table {
    lassign $gm_ent gm_idx gm_gain gm_val
    ad9361_spi_wr 0x138 $gm_idx; ad9361_spi_wr 0x139 $gm_gain; ad9361_spi_wr 0x13A 0x00
    ad9361_spi_wr 0x13B $gm_val; ad9361_spi_wr 0x13F 0x06; ad9361_spi_wr 0x13C 0x00
}
ad9361_spi_wr 0x13F 0x02; ad9361_spi_wr 0x13C 0x00; ad9361_spi_wr 0x13F 0x00

ad9361_spi_wr 0x137 0x1A
for {set gidx 0} {$gidx <= 76} {incr gidx} {
    if {$gidx < 8} { set r131 0x00; set r132 [expr {$gidx & 0x1F}]
    } elseif {$gidx < 20} { set r131 0x01; set r132 [expr {($gidx - 5) & 0x1F}]
    } elseif {$gidx < 30} { set r131 0x02; set r132 [expr {0x20 | (($gidx - 11) & 0x1F)}]
    } elseif {$gidx < 37} { set r131 0x24; set r132 [expr {0x20 | (($gidx - 25) & 0x1F)}]
    } elseif {$gidx < 55} { set r131 0x44; set r132 [expr {0x20 | (($gidx - 37) & 0x1F)}]
    } else {
        set r131 [expr {0x64 + (($gidx > 65) ? ($gidx - 65) : 0)}]
        set r132 [expr {0x20 | (($gidx > 65) ? 0x18 : (($gidx - 41) & 0x1F))}]
    }
    ad9361_spi_wr 0x130 $gidx; ad9361_spi_wr 0x131 $r131; ad9361_spi_wr 0x132 $r132
    ad9361_spi_wr 0x133 0x00; ad9361_spi_wr 0x137 0x1E; ad9361_spi_wr 0x134 0x00
}
ad9361_spi_wr 0x137 0x1A; ad9361_spi_wr 0x134 0x00; ad9361_spi_wr 0x137 0x00

ad9361_spi_wr 0x0FA 0xE0; ad9361_spi_wr 0x0FB 0x08; ad9361_spi_wr 0x0FC 0x23
ad9361_spi_wr 0x0FD 0x4C; ad9361_spi_wr 0x0FE 0x44; ad9361_spi_wr 0x100 0x6F
ad9361_spi_wr 0x104 0x2F; ad9361_spi_wr 0x105 0x3A; ad9361_spi_wr 0x107 0x2B; ad9361_spi_wr 0x108 0x31
ad9361_spi_wr 0x109 0x24; ad9361_spi_wr 0x10A 0xF8; ad9361_spi_wr 0x10B 0x00; ad9361_spi_wr 0x10C 0x24
ad9361_spi_wr 0x10D 0x18; ad9361_spi_wr 0x10E 0x00; ad9361_spi_wr 0x114 0x30; ad9361_spi_wr 0x11A 0x1C; ad9361_spi_wr 0x081 0x00

ad9361_spi_wr 0x1FB 0x01; ad9361_spi_wr 0x1FC 0x00; ad9361_spi_wr 0x1F8 0x14; ad9361_spi_wr 0x1F9 0x1E
ad9361_spi_wr 0x1D5 0x3F; ad9361_spi_wr 0x1C0 0x03; ad9361_spi_wr 0x1E2 0x02; ad9361_spi_wr 0x1E3 0x02
ad9361_spi_wr 0x016 0x80; wait_spi_bit 0x016 7 0 50; ad9361_spi_wr 0x1E2 0x03; ad9361_spi_wr 0x1E3 0x03

ad9361_spi_wr 0x0D6 0x12; ad9361_spi_wr 0x0D7 0x1E; ad9361_spi_wr 0x0CA 0x22
ad9361_spi_wr 0x016 0x40; wait_spi_bit 0x016 6 0 50; ad9361_spi_wr 0x0CA 0x26

ad9361_spi_wr 0x1DB 0xE0; ad9361_spi_wr 0x1DD 0x37; ad9361_spi_wr 0x1DF 0x37
ad9361_spi_wr 0x1DC 0x40; ad9361_spi_wr 0x1DE 0x40; ad9361_spi_wr 0x0D2 0x1C; ad9361_spi_wr 0x0D1 0x01; ad9361_spi_wr 0x0D0 0x59

set adc_regs [list \
    0x00 0x00 0x00 0x24 0x24 0x00 0x00 0x2A 0x8F 0x20 0x29 0x91 0x2A 0x8D 0x15 0x2B \
    0x2D 0x2B 0x28 0x29 0x28 0x29 0x2A 0x29 0x2E 0x84 0x09 0x08 0x84 0x09 0x08 0x84 \
    0x09 0x11 0x11 0x40 0x40 0x2C 0x00 0x00 \
]
for {set idx 0} {$idx < [llength $adc_regs]} {incr idx} {
    ad9361_spi_wr [expr {0x200 + $idx}] [lindex $adc_regs $idx]
}

set_ad9361_tx_atten_quarter_db 200
ad9361_spi_wr 0x18B 0xAD; ad9361_spi_wr 0x185 0x30; ad9361_spi_wr 0x188 0x05
ad9361_spi_wr 0x170 0x1C; ad9361_spi_wr 0x171 0xC6; ad9361_spi_wr 0x190 0x0F
ad9361_spi_wr 0x191 0x05; ad9361_spi_wr 0x192 0x80; ad9361_spi_wr 0x193 0x3F; ad9361_spi_wr 0x194 0x01
ad9361_spi_wr 0x015 0x04; ad9361_spi_wr 0x014 0x05
ad9361_spi_wr 0x016 0x02; wait_spi_bit 0x016 1 0 150
ad9361_spi_wr 0x016 0x01; wait_spi_bit 0x016 0 0 150
ad9361_spi_wr 0x18B 0x80; ad9361_spi_wr 0x190 0x80

set cur_tx_qdb 4
set cur_rx_idx 0x24
set_ad9361_tx_atten_quarter_db $cur_tx_qdb
ad9361_spi_wr 0x109 $cur_rx_idx
ad9361_spi_wr 0x10C $cur_rx_idx
ad9361_spi_wr 0x015 0x07; ad9361_spi_wr 0x013 0x01; ad9361_spi_wr 0x014 0x05; after 5
ad9361_spi_wr 0x014 0x23; after 25
ad9361_spi_wr 0x3F4 0x00; ad9361_spi_wr 0x3F5 0x00

# 3. Detect Single-Cable Mode strictly with pn_ranging_en_cfg=1 so u_farm1 V(R) stays 0!
foreach base [list $EGSE_CSR $FLIGHT_CSR] {
    reg_wr [expr {$base + 0x04}] 0x31300155
    reg_wr [expr {$base + 0x08}] 0x2C314255
    reg_wr [expr {$base + 0x0C}] 0x01001010
    reg_wr [expr {$base + 0x54}] 0x00001010
    reg_wr [expr {$base + 0x18}] 0x00010001
    reg_wr [expr {$base + 0x1C}] 0x00010001
}
foreach fbase [list $EGSE_FIFO $FLIGHT_FIFO] {
    reg_wr [expr {$fbase + 0x08}] 0x000000A5
    reg_wr [expr {$fbase + 0x18}] 0x000000A5
    reg_wr [expr {$fbase + 0x00}] 0xFFFFFFFF
}

reg_wr $GPIO_BASE $calib_gpio
ad9361_spi_wr 0x010 0xCC
ad9361_spi_wr 0x011 0x00
reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl 1 0 1]
after 20

set l_clk_hz [reg_rd [expr {$AD9361_BRIDGE + 0x0C}]]
lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]] idle_i1 idle_q1 idle_mag1
lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]] idle_i2 idle_q2 idle_mag2
set sq1 [find_quiet_squelch_floor [expr {(($idle_mag1 > $idle_mag2) ? $idle_mag1 : $idle_mag2) + 6}]]

reg_wr $GPIO_BASE $calib_gpio
reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl $sq1 0 1]
after 5
foreach w [list 0x55555555 0x55555555 0x55555555 0x55555555] {
    reg_wr [expr {$EGSE_FIFO + 0x10}] $w
    reg_wr [expr {$FLIGHT_FIFO + 0x10}] $w
}
reg_wr [expr {$EGSE_FIFO + 0x14}] 16
reg_wr [expr {$FLIGHT_FIFO + 0x14}] 16
after 25

set rx1_probe [reg_rd [expr {$AD9361_BRIDGE + 0x18}]]
set rx2_probe [reg_rd [expr {$AD9361_BRIDGE + 0x20}]]
set use_single_cable_ch_swap [expr {($rx2_probe < 50 && $rx1_probe > 0) ? 1 : 0}]

puts [format "\[STEP 2/3\] S-Band 2200.00 MHz Ready: DATA_CLK=%.2f MHz | TX_Atten=-%.2f dB | RX_MGC=0x%02X | Squelch=%d LSB | SingleCableSwap=%d" \
    [expr {$l_clk_hz / 1.0e6}] [expr {$cur_tx_qdb * 0.25}] $cur_rx_idx $sq1 $use_single_cable_ch_swap]

# Track locked Uplink and Downlink RF quadrants and winning gain pairs across cases
set locked_quad_ul      0
set locked_quad_dl      4
set locked_bpsk_dl_g    [list 4 0x24]
set locked_qpsk_dl_g    [list 12 0x28]

# Helper to execute 1 bidirectional (Uplink + Downlink) RF case
proc run_rf_case {case_name csr04 csr08 csr0c ul_fec sdls_en mod_mode line_code vcid ch_swap} {
    global EGSE_CSR FLIGHT_CSR EGSE_FIFO FLIGHT_FIFO AD9361_BRIDGE
    global locked_quad_ul locked_quad_dl locked_bpsk_dl_g locked_qpsk_dl_g

    set gpio_val [expr {(($ul_fec & 0x3) << 2) | (($sdls_en & 0x1) << 4) | (($mod_mode & 0x3) << 9) | (($line_code & 0x3) << 11) | (($vcid & 0x3F) << 13)}]
    gate_phy_rx_fifos_during_spi $gpio_val

    foreach base [list $EGSE_CSR $FLIGHT_CSR] {
        reg_wr [expr {$base + 0x04}] $csr04
        reg_wr [expr {$base + 0x08}] $csr08
        reg_wr [expr {$base + 0x0C}] $csr0c
        reg_wr [expr {$base + 0x54}] 0x00001010
    }

    # Candidate RF gain pairs {tx_qdb rx_idx}:
    #   - BPSK (mod_mode==0) outputs 1D (I=+-1024, Q=0), so it prefers higher TX/RX gain ({4 0x24}, {0 0x28}, {0 0x24}, {12 0x28})
    #   - QPSK/OQPSK (mod_mode==1,2) outputs 2D (I=+-1024, Q=+-1024, +3..6 dB L_inf), so it prefers ({12 0x28}, {4 0x24}, {0 0x28})
    if {$mod_mode == 0} {
        set gain_list [list $locked_bpsk_dl_g [list 4 0x24] [list 0 0x28] [list 0 0x24] [list 12 0x28]]
    } else {
        set gain_list [list $locked_qpsk_dl_g [list 12 0x28] [list 4 0x24] [list 0 0x28]]
    }
    set uniq_gains [list]
    foreach gp $gain_list {
        if {[lsearch -exact $uniq_gains $gp] < 0} { lappend uniq_gains $gp }
    }

    set ul_words [list 0x11C0451A 0x4F540900 0x4D435F50 0x21213144]
    set dl_words [list 0x01C0450A 0x41530900 0x4C545F54 0x2121314D]

    set ul_quad_order [list $locked_quad_ul]
    foreach qcand [list 0 1 2 3 4 5] {
        if {$qcand != $locked_quad_ul} { lappend ul_quad_order $qcand }
    }

    # 1. Uplink
    set flt_rx_occ 0
    foreach gp $uniq_gains {
        lassign $gp tx_qdb rx_idx
        gate_phy_rx_fifos_during_spi $gpio_val
        apply_rf_gain_pair $tx_qdb $rx_idx

        reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl 1 0 1]
        after 4
        lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]] pf_i1 pf_q1 pf_id1
        lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]] pf_i2 pf_q2 pf_id2
        set pf_peak    [expr {($pf_id1 > $pf_id2) ? $pf_id1 : $pf_id2}]
        set prof_sq    [find_quiet_squelch_floor [expr {$pf_peak + 4}]]
        set sq_minus   [expr {($prof_sq > 30) ? ($prof_sq - 6) : $prof_sq}]
        set ul_sq_list [list $sq_minus $prof_sq [expr {$prof_sq + 10}] [expr {$prof_sq + 22}]]

        foreach sq_try $ul_sq_list {
            foreach q $ul_quad_order {
                gate_phy_rx_fifos_during_spi $gpio_val
                set_ad9361_rf_phase_and_framing $q 0xCC 0x00 0
                arm_phy_modem_for_packet $sq_try $gpio_val
                foreach w $ul_words { reg_wr [expr {$EGSE_FIFO + 0x10}] $w }
                reg_wr [expr {$EGSE_FIFO + 0x14}] 16
                after 22
                set flt_rx_occ [reg_rd [expr {$FLIGHT_FIFO + 0x1C}]]
                set cur_rx     [reg_rd [expr {$AD9361_BRIDGE + 0x18}]]
                if {$flt_rx_occ < 4 && $cur_rx >= 120 && $cur_rx <= 1500} {
                    arm_phy_modem_for_packet $sq_try $gpio_val
                    foreach w $ul_words { reg_wr [expr {$EGSE_FIFO + 0x10}] $w }
                    reg_wr [expr {$EGSE_FIFO + 0x14}] 16
                    after 22
                    set flt_rx_occ [reg_rd [expr {$FLIGHT_FIFO + 0x1C}]]
                }
                if {$flt_rx_occ >= 4} {
                    set locked_quad_ul $q
                    break
                }
            }
            if {$flt_rx_occ >= 4} { break }
        }
        if {$flt_rx_occ >= 4} { break }
    }

    if {$flt_rx_occ < 4} {
        set ul_tx_d [reg_rd [expr {$AD9361_BRIDGE + 0x14}]]
        set ul_rx_d [reg_rd [expr {$AD9361_BRIDGE + 0x18}]]
        set ul_iq_d [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]
        set f04 [reg_rd [expr {$FLIGHT_CSR + 0x04}]]
        set f18 [reg_rd [expr {$FLIGHT_CSR + 0x18}]]
        set f1c [reg_rd [expr {$FLIGHT_CSR + 0x1C}]]
        set f20 [reg_rd [expr {$FLIGHT_CSR + 0x20}]]
        set e1c [reg_rd [expr {$EGSE_CSR + 0x1C}]]
        set e20 [reg_rd [expr {$EGSE_CSR + 0x20}]]
        puts [format "  \[FAIL\] %-42s | Uplink RX FIFO RDFO=%d (TX=%d RX=%d IQ=0x%08X)" $case_name $flt_rx_occ $ul_tx_d $ul_rx_d $ul_iq_d]
        puts [format "         Flight CSR: 04=0x%08X EDAC=0x%08X FAULT=0x%08X CLCW=0x%08X | EGSE FAULT=0x%08X CLCW=0x%08X" $f04 $f18 $f1c $f20 $e1c $e20]
        return 0
    }
    for {set i 0} {$i < 4} {incr i} {
        set rw [reg_rd [expr {$FLIGHT_FIFO + 0x20}]]
        if {$rw != [lindex $ul_words $i]} {
            set ul_tx_d [reg_rd [expr {$AD9361_BRIDGE + 0x14}]]
            set ul_rx_d [reg_rd [expr {$AD9361_BRIDGE + 0x18}]]
            set f18 [reg_rd [expr {$FLIGHT_CSR + 0x18}]]
            set f1c [reg_rd [expr {$FLIGHT_CSR + 0x1C}]]
            set f20 [reg_rd [expr {$FLIGHT_CSR + 0x20}]]
            puts [format "  \[FAIL\] %-42s | Uplink Word\[%d\] Mismatch (0x%08X != 0x%08X) (TX=%d RX=%d EDAC=0x%08X FAULT=0x%08X CLCW=0x%08X)" \
                $case_name $i $rw [lindex $ul_words $i] $ul_tx_d $ul_rx_d $f18 $f1c $f20]
            return 0
        }
    }

    set flt_clcw [reg_rd [expr {$FLIGHT_CSR + 0x20}]]
    set flt_edac [expr {[reg_rd [expr {$FLIGHT_CSR + 0x18}]] & 0xFFFF}]

    set dl_quad_order [list $locked_quad_dl]
    foreach qcand [list 4 2 0 1 3 5] {
        if {$qcand != $locked_quad_dl} { lappend dl_quad_order $qcand }
    }

    # 2. Downlink (sweeps proven gain pairs + fine squelch steps + dec_try so byte-aligned 0x1ACFFC1D locks reliably)
    set egse_rx_occ 0
    foreach gp $uniq_gains {
        lassign $gp tx_qdb rx_idx
        gate_phy_rx_fifos_during_spi $gpio_val
        apply_rf_gain_pair $tx_qdb $rx_idx

        reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl 1 0 1]
        after 4
        lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]] pf_i1 pf_q1 pf_id1
        lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]] pf_i2 pf_q2 pf_id2
        set pf_peak    [expr {($pf_id1 > $pf_id2) ? $pf_id1 : $pf_id2}]
        set prof_sq    [find_quiet_squelch_floor [expr {$pf_peak + 4}]]
        set sq_m6      [expr {($prof_sq > 30) ? ($prof_sq - 6)  : $prof_sq}]
        set sq_m12     [expr {($prof_sq > 36) ? ($prof_sq - 12) : $sq_m6}]
        set dl_sq_list [list $sq_m6 $prof_sq $sq_m12 [expr {$prof_sq + 8}] [expr {$prof_sq + 18}]]

        for {set dec_try 0} {$dec_try < 2} {incr dec_try} {
            if {$dec_try > 0} {
                gate_phy_rx_fifos_during_spi $gpio_val
                ad9361_spi_wr 0x00A 0x0C
                after 2
                ad9361_spi_wr 0x00A 0x04
                after 4
            }
            foreach sq_try $dl_sq_list {
                foreach q $dl_quad_order {
                    gate_phy_rx_fifos_during_spi $gpio_val
                    set_ad9361_rf_phase_and_framing $q 0xCC 0x00 $ch_swap
                    arm_phy_modem_for_packet $sq_try $gpio_val
                    foreach w $dl_words { reg_wr [expr {$FLIGHT_FIFO + 0x10}] $w }
                    reg_wr [expr {$FLIGHT_FIFO + 0x14}] 16
                    after 25
                    set egse_rx_occ [reg_rd [expr {$EGSE_FIFO + 0x1C}]]
                    set cur_dl_rx   [reg_rd [expr {$AD9361_BRIDGE + 0x20}]]
                    if {$egse_rx_occ < 4 && $cur_dl_rx >= 150 && $cur_dl_rx <= 1600} {
                        arm_phy_modem_for_packet $sq_try $gpio_val
                        foreach w $dl_words { reg_wr [expr {$FLIGHT_FIFO + 0x10}] $w }
                        reg_wr [expr {$FLIGHT_FIFO + 0x14}] 16
                        after 25
                        set egse_rx_occ [reg_rd [expr {$EGSE_FIFO + 0x1C}]]
                    }
                    if {$egse_rx_occ >= 4} {
                        set locked_quad_dl $q
                        if {$mod_mode == 0} {
                            set locked_bpsk_dl_g $gp
                        } else {
                            set locked_qpsk_dl_g $gp
                        }
                        break
                    }
                }
                if {$egse_rx_occ >= 4} { break }
            }
            if {$egse_rx_occ >= 4} { break }
        }
        if {$egse_rx_occ >= 4} { break }
    }

    if {$egse_rx_occ < 4} {
        set dl_tx_d [reg_rd [expr {$AD9361_BRIDGE + 0x1C}]]
        set dl_rx_d [reg_rd [expr {$AD9361_BRIDGE + 0x20}]]
        set dl_iq_d [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]
        set f04 [reg_rd [expr {$FLIGHT_CSR + 0x04}]]
        set f08 [reg_rd [expr {$FLIGHT_CSR + 0x08}]]
        set f0c [reg_rd [expr {$FLIGHT_CSR + 0x0C}]]
        set f18 [reg_rd [expr {$FLIGHT_CSR + 0x18}]]
        set f1c [reg_rd [expr {$FLIGHT_CSR + 0x1C}]]
        set e04 [reg_rd [expr {$EGSE_CSR + 0x04}]]
        set e08 [reg_rd [expr {$EGSE_CSR + 0x08}]]
        set e1c [reg_rd [expr {$EGSE_CSR + 0x1C}]]
        set e20 [reg_rd [expr {$EGSE_CSR + 0x20}]]
        puts [format "  \[FAIL\] %-42s | Downlink RX FIFO RDFO=%d (TX=%d RX=%d IQ=0x%08X)" $case_name $egse_rx_occ $dl_tx_d $dl_rx_d $dl_iq_d]
        puts [format "         Flight CSR: 04=0x%08X 08=0x%08X 0C=0x%08X EDAC=0x%08X FAULT=0x%08X" $f04 $f08 $f0c $f18 $f1c]
        puts [format "         EGSE   CSR: 04=0x%08X 08=0x%08X FAULT=0x%08X CLCW=0x%08X" $e04 $e08 $e1c $e20]
        return 0
    }
    for {set i 0} {$i < 4} {incr i} {
        set rw [reg_rd [expr {$EGSE_FIFO + 0x20}]]
        if {$rw != [lindex $dl_words $i]} {
            set dl_tx_d [reg_rd [expr {$AD9361_BRIDGE + 0x1C}]]
            set dl_rx_d [reg_rd [expr {$AD9361_BRIDGE + 0x20}]]
            set e18 [reg_rd [expr {$EGSE_CSR + 0x18}]]
            set e1c [reg_rd [expr {$EGSE_CSR + 0x1C}]]
            set e20 [reg_rd [expr {$EGSE_CSR + 0x20}]]
            puts [format "  \[FAIL\] %-42s | Downlink Word\[%d\] Mismatch (0x%08X != 0x%08X)" $case_name $i $rw [lindex $dl_words $i]]
            puts [format "         DL Bridge: TX=%d RX=%d Quad=%d Gain=(%d,0x%02X) | EGSE EDAC=0x%08X FAULT=0x%08X CLCW=0x%08X" \
                $dl_tx_d $dl_rx_d $locked_quad_dl $tx_qdb $rx_idx $e18 $e1c $e20]
            return 0
        }
    }

    puts [format "  \[PASS\] %-42s | UL 4/4 & DL 4/4 MATCH | VCID=%d | EDAC=0x%04X | V(R)=%d" \
        $case_name $vcid $flt_edac [expr {$flt_clcw & 0xFF}]]
    return 1
}

# Safeguard: ensure u_egse_fop1 N(S) == 1 after VCID=1 case before Cases 8..9 (VCID=2..3 where V(R)==1)
# Uses OQPSK (mod_mode=2) on VCID=1 if needed, since OQPSK passed 100% on first burst in sync_seq=80!
proc ensure_egse_nnr_eq_1 {ch_swap} {
    global EGSE_CSR FLIGHT_CSR EGSE_FIFO FLIGHT_FIFO AD9361_BRIDGE
    global locked_quad_ul locked_quad_dl locked_qpsk_dl_g
    set egse_clcw [reg_rd [expr {$EGSE_CSR + 0x20}]]
    if {[expr {(($egse_clcw >> 18) & 0x3F) == 1 && ($egse_clcw & 0xFF) == 1}]} {
        return
    }
    set gpio_vc1_oqpsk [expr {(1 << 2) | (2 << 9) | (1 << 13)}]
    foreach base [list $EGSE_CSR $FLIGHT_CSR] {
        reg_wr [expr {$base + 0x04}] 0x31300155
        reg_wr [expr {$base + 0x08}] 0x2C314255
        reg_wr [expr {$base + 0x0C}] 0x01001010
        reg_wr [expr {$base + 0x54}] 0x00001010
    }
    lassign $locked_qpsk_dl_g tx_qdb rx_idx
    gate_phy_rx_fifos_during_spi $gpio_vc1_oqpsk
    apply_rf_gain_pair $tx_qdb $rx_idx

    reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl 1 0 1]
    after 4
    lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]] pf_i1 pf_q1 pf_id1
    lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]] pf_i2 pf_q2 pf_id2
    set pf_peak [expr {($pf_id1 > $pf_id2) ? $pf_id1 : $pf_id2}]
    set prof_sq [find_quiet_squelch_floor [expr {$pf_peak + 4}]]

    gate_phy_rx_fifos_during_spi $gpio_vc1_oqpsk
    set_ad9361_rf_phase_and_framing $locked_quad_ul 0xCC 0x00 0
    arm_phy_modem_for_packet $prof_sq $gpio_vc1_oqpsk
    foreach w [list 0x11C0451A 0x4F540900 0x4D435F50 0x21213144] { reg_wr [expr {$EGSE_FIFO + 0x10}] $w }
    reg_wr [expr {$EGSE_FIFO + 0x14}] 16
    after 22
    while {[reg_rd [expr {$FLIGHT_FIFO + 0x1C}]] > 0} { reg_rd [expr {$FLIGHT_FIFO + 0x20}] }

    gate_phy_rx_fifos_during_spi $gpio_vc1_oqpsk
    set_ad9361_rf_phase_and_framing $locked_quad_dl 0xCC 0x00 $ch_swap
    arm_phy_modem_for_packet $prof_sq $gpio_vc1_oqpsk
    foreach w [list 0x01C0450A 0x41530900 0x4C545F54 0x2121314D] { reg_wr [expr {$FLIGHT_FIFO + 0x10}] $w }
    reg_wr [expr {$FLIGHT_FIFO + 0x14}] 16
    after 25
    while {[reg_rd [expr {$EGSE_FIFO + 0x1C}]] > 0} { reg_rd [expr {$EGSE_FIFO + 0x20}] }
}

puts "\n\[STEP 4\] Executing 9-Case Stage 2C S-Band (2.2 GHz) 4-SPS SRRC + Gardner TED RF Matrix..."
set pass_cnt 0
set total_cnt 9

# Cases 1..6 run on fresh VCIDs 2..7 (where u_farm1 V(R)[2..7] == 0 and u_egse_fop1 N(S) == 0).
# Case 7 runs on VCID 1 (V(R)[1] == 0 -> 1, and Downlink CLCW on VCID 1 advances u_egse_fop1 N(S) -> 1).
# Cases 8..9 then run on VCID 2 and VCID 3 (where V(R)[2..3] == 1 == N(S))!
# Case list: {Name, CSR04, CSR08, CSR0C, UL_FEC, SDLS_EN, MOD_MODE, LINE_CODE, VCID}
set matrix_cases [list \
    [list "1. BPSK + NRZ-L + TM (4-SPS SRRC+Gardner)"  0x31300155 0x2C314255 0x01001010 1 0 0 0 2] \
    [list "2. BPSK + NRZ-M (4-SPS SRRC+Gardner)"       0x31300155 0x2C314255 0x01001010 1 0 0 1 3] \
    [list "3. BPSK + Bi-Phi-L (1-SPS, SRRC incompat)"  0x01300155 0x2C314255 0x01001010 1 0 0 2 4] \
    [list "4. QPSK + NRZ-L + TM (4-SPS SRRC+Gardner)"  0x31300155 0x2C314255 0x01001010 1 0 1 0 5] \
    [list "5. OQPSK + NRZ-L + TM (4-SPS SRRC+Gardner)" 0x31300155 0x2C314255 0x01001010 1 0 2 0 6] \
    [list "6. BPSK + Short-LDPC (4-SPS SRRC+Gardner)"  0x31300155 0x6C314255 0x01001010 3 0 0 0 7] \
    [list "7. BPSK + AES-128 SDLS (4-SPS SRRC+Gard)"   0x35300155 0x2BC14255 0x01001010 1 1 0 0 1] \
    [list "8. BPSK + AOS FHEC=1 (4-SPS SRRC+Gardner)"  0x31B02155 0x2BF14255 0x01001010 1 0 0 0 2] \
    [list "9. BPSK + USLP RS Q=190 (4-SPS SRRC+Gard)"  0x31304155 0x6BE14255 0x01001010 1 0 0 0 3] \
]

set case_idx 0
foreach mc $matrix_cases {
    incr case_idx
    lassign $mc cname c04 c08 c0c ufec sdls mmod lcode vcid
    incr pass_cnt [run_rf_case $cname $c04 $c08 $c0c $ufec $sdls $mmod $lcode $vcid $use_single_cable_ch_swap]
    if {$case_idx == 7} {
        ensure_egse_nnr_eq_1 $use_single_cable_ch_swap
    }
}

if {$use_single_cable_ch_swap} {
    gate_phy_rx_fifos_during_spi [expr {(1 << 2) | (1 << 13)}]
    set_ad9361_rf_phase_and_framing $locked_quad_ul 0xCC 0x00 0
}

puts [format "\n======================================================================"]
puts [format " STAGE 2C S-BAND 4-SPS RF MATRIX SUMMARY: %d / %d CASES PASSED" $pass_cnt $total_cnt]
puts [format "======================================================================"]
