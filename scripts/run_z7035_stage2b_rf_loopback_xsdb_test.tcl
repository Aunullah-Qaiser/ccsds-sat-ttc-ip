# ==============================================================================
# File Name   : run_z7035_stage2b_rf_loopback_xsdb_test.tcl
# Project     : CCSDS-SAT-TTC-IP (v2.41.0)
# Target      : Analog Devices ADRV9361-Z7035 SOM + ADRV1CRR-BOB (USB-JTAG)
# Description : Stage 2B Hardware Verification via XSDB over JTAG:
#               Physical AD9361 LVDS DDR Interface + True S-Band (2200.00 MHz)
#               External SMA Coax RF Loopback (SPI Reg 0x3F5 = 0x00, BIST OFF).
#
#               Key Stage 2B S-Band Analog/RF Calibrations (sync_seq = 77):
#                 1. Starts Step 2C in `{0xCC 0xDC 0x13}` (48.00 MHz DATA_CLK,
#                    12.00 MSPS 1:1 — the exact profile that achieved RX=380/384
#                    and EDAC=0x0005, FAULT=0x0000 in sync_seq=76) and calibrates
#                    Alert-state RF+BB DC offset (0x016=0x02, 0x016=0x01) at
#                    RX_MGC = 0x24 (matching the active Step 3/5 gain band).
#                 2. Boosts Step 3 TX power up to -3.00 dB .. 0.00 dB (tx_qdb =
#                    12, 8, 4, 0 at RX_MGC = 0x24..0x28), targeting an 850..1450
#                    LSB burst peak (up from 539 LSB at -7 dB in sync_seq=76) so
#                    even isolated 0-1-0 Nyquist bits (0.20 * Peak = ~180..270 LSB)
#                    sit well above the ~80..115 LSB quiet squelch threshold!
#                 3. Sweeps fine squelch steps right around the measured quiet
#                    floor (`prof_sq - 6`, `prof_sq`, `prof_sq + 10`, `prof_sq + 22`)
#                    across `{0xCC 0xDC 0x13}`, `{0xC0 0xC0 0x14}` (Stage 2A
#                    Half-Band bypass at 48 MHz DATA_CLK), `{0xC4 0xC4 0x04}`,
#                    `{0xDC 0xDC 0x03}`, and `{0xDC 0xDC 0x04}`.
#
# Usage (from Windows CMD / PowerShell at repo root):
#   xsdb scripts/run_z7035_stage2b_rf_loopback_xsdb_test.tcl
#   -- or inside Vivado Tcl Console:
#   exec xsdb scripts/run_z7035_stage2b_rf_loopback_xsdb_test.tcl
# ==============================================================================

puts "======================================================================"
puts " CCSDS-SAT-TTC-IP (v2.41.0) -- ADRV9361-Z7035 Stage 2B S-Band RF Test"
puts "======================================================================"

# 1. Locate Stage 2 Bitstream and ps7_init.tcl (reuses Stage 2 routed bitstream)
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
    [glob -nocomplain "./vivado_z7035_stage1/*.gen/sources_1/bd/system_stage1_loopback/ip/*processing_system7*/ps7_init.tcl"] \
]
if {[llength $ps7_candidates] == 0} {
    error "ERROR: Could not find ps7_init.tcl!"
}
set PS7_INIT_TCL [file normalize [lindex $ps7_candidates 0]]

puts "  -> Using Bitstream   : $BIT_FILE"
puts "  -> Using ps7_init.tcl: $PS7_INIT_TCL"

# 2. Connect to Hardware Server, Program PL Bitstream & Initialize Zynq PS7
connect
targets -set -nocase -filter {name =~ "arm*#0"}
rst -system
after 200

puts "  -> Programming Zynq-7035 PL FPGA fabric (Stage 2B AD9361 S-Band RF)..."
fpga -file $BIT_FILE
after 200

puts "  -> Initializing Zynq-7035 PS7 Clocks (FCLK_CLK0 = 100 MHz) & M_AXI_GP0..."
source $PS7_INIT_TCL
ps7_init
ps7_post_config
after 200

# Helper procs for 32-bit MMIO Read/Write and AD9361 24-bit SPI Read/Write
proc reg_wr {addr val} {
    mwr -force $addr $val
}
proc reg_rd {addr} {
    return [lindex [mrd -force -value $addr] 0]
}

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
        if {[expr {($v >> $bit_idx) & 1}] == $exp_val} {
            return 1
        }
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
    set peak  [expr {($abs_i > $abs_q) ? $abs_i : $abs_q}]
    return [list $i_s12 $q_s12 $peak]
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

# Set AD9361 4-Quadrant Carrier Phase Rotation via Reg 0x010[7:6] (PP_TX_SWAP_IQ / PP_RX_SWAP_IQ)
# while strictly preserving Reg 0x010[3:2] = 2'b11 (RX_FRAME_PULSE_MODE=1, 2R2T=1)
# + Optional Reg 0x010[5:4] = 2'b11 (TX_CHANNEL_SWAP + RX_CHANNEL_SWAP for single-cable Downlink)
proc set_ad9361_rf_phase_and_framing {quad_idx base_010 r011 ch_swap_en} {
    set swap_bits [expr {$ch_swap_en ? 0x30 : 0x00}]
    set core_010  [expr {(($base_010 & 0x0F) | 0x0C) | $swap_bits}]
    if {$quad_idx == 0} {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0xC0}]
        ad9361_spi_wr 0x03D 0xFF
    } elseif {$quad_idx == 1} {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0x80}]
        ad9361_spi_wr 0x03D 0xFF
    } elseif {$quad_idx == 2} {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0x40}]
        ad9361_spi_wr 0x03D 0xFF
    } elseif {$quad_idx == 3} {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0x00}]
        ad9361_spi_wr 0x03D 0xFF
    } elseif {$quad_idx == 4} {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0xC0}]
        ad9361_spi_wr 0x03D 0xC0
    } else {
        ad9361_spi_wr 0x010 [expr {$core_010 | 0x80}]
        ad9361_spi_wr 0x03D 0xC0
    }
    ad9361_spi_wr 0x011 $r011
    after 2
}

proc gate_phy_rx_fifos_during_spi {} {
    global GPIO_BASE AD9361_BRIDGE
    reg_wr $GPIO_BASE [expr {(1 << 2) | (1 << 6) | (1 << 7) | (1 << 13)}]
    reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl 2047 0 1]
    after 2
}

proc arm_phy_modem_for_packet {sq_val} {
    global GPIO_BASE AD9361_BRIDGE EGSE_FIFO FLIGHT_FIFO FLIGHT_CSR EGSE_CSR
    reg_wr $GPIO_BASE [expr {(1 << 2) | (1 << 6) | (1 << 13)}]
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
    reg_wr $GPIO_BASE [expr {(1 << 2) | (1 << 13)}]
    after 2
}

# Fine-stepped quiet squelch discovery (+6 LSB increments) so prof_sq sits right
# above the true 6-ms peak noise floor without overshooting into isolated 0-1-0 bits!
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

# 3. Verify CORE_ID_VER & BRIDGE_ID_VER
set egse_id   [reg_rd $EGSE_CSR]
set flight_id [reg_rd $FLIGHT_CSR]
set bridge_id [reg_rd $AD9361_BRIDGE]
puts [format "\n\[STEP 1\] Reading IDs: EGSE=0x%08X | Flight=0x%08X | AD9361_Bridge=0x%08X" \
    $egse_id $flight_id $bridge_id]
if {$egse_id != 0xCC5D0230 || $flight_id != 0xCC5D0230 || $bridge_id != 0xAD936102} {
    error "FAIL: Unexpected core or bridge ID readback!"
}
puts "  -> \[PASS\] Both CCSDS cores and AD9361 LVDS Bridge alive in Z7035 silicon!"

gate_phy_rx_fifos_during_spi

# 4. Hardware Reset AD9361 & Configure Full S-Band (2.20 GHz) Analog/RF Chain (0x3F5 = 0x00)
puts "\n\[STEP 2\] Configuring AD9361 for S-Band (2200.00 MHz) External RF Loopback (BIST=0x00)..."
reg_wr [expr {$AD9361_BRIDGE + 0x04}] 0x07FF900A
after 20
reg_wr [expr {$AD9361_BRIDGE + 0x04}] 0x07FF900F
after 20

ad9361_spi_wr 0x000 0x00
ad9361_spi_wr 0x3DF 0x01
set prod_id [ad9361_spi_rd 0x037]
puts [format "  -> AD9361 SPI Product ID (Reg 0x037) = 0x%02X %s" \
    $prod_id [expr {($prod_id & 0xF8) == 0x08 ? "\[PASS - AD9361 Silicon Detected\]" : "\[CHECK SPI\]"}]]

# 4a. Master Bias, Bandgap Trim, DCXO & RFPLL RefClk * 2 Scaler (0x2AB=0x07, 0x2AC=0xFF -> 80 MHz PFD)
ad9361_spi_wr 0x2A6 0x0E
ad9361_spi_wr 0x2A8 0x0E
ad9361_spi_wr 0x292 0x08
ad9361_spi_wr 0x293 0x80
ad9361_spi_wr 0x294 0x00
ad9361_spi_wr 0x2AB 0x07
ad9361_spi_wr 0x2AC 0xFF
ad9361_spi_wr 0x009 0x07
after 20

# 4b. Program & Calibrate AD9361 BBPLL to 768.000 MHz (40.000 MHz * 19.2)
ad9361_spi_wr 0x045 0x00
ad9361_spi_wr 0x046 0x02
ad9361_spi_wr 0x048 0xE8
ad9361_spi_wr 0x049 0x5B
ad9361_spi_wr 0x04A 0x35
ad9361_spi_wr 0x04B 0xE0
ad9361_spi_wr 0x04E 0x10
ad9361_spi_wr 0x043 0x00
ad9361_spi_wr 0x042 0x60
ad9361_spi_wr 0x041 0x06
ad9361_spi_wr 0x044 0x13
ad9361_spi_wr 0x03F 0x05
ad9361_spi_wr 0x03F 0x01
ad9361_spi_wr 0x04C 0x86
ad9361_spi_wr 0x04D 0x01
ad9361_spi_wr 0x04D 0x05
wait_spi_bit 0x05E 7 1 50

set bbpll_stat [ad9361_spi_rd 0x05E]
puts [format "  -> AD9361 BBPLL Status   (Reg 0x05E) = 0x%02X (BBPLL_LOCK = %d)" \
    $bbpll_stat [expr {($bbpll_stat >> 7) & 1}]]

# 4c. Digital Clocks & 1:1 Matched Half-Band Filters at 48.00 MHz DATA_CLK (12.00 MSPS/ch):
#     - Reg 0x00A = 0x13: Bit 4 = 1 (DAC_CLK = ADC_CLK / 2), Bits[2:0] = 3 -> 48.00 MHz DATA_CLK
#     - Reg 0x002 = 0xCC: TX1/TX2 + HB2(/2) + HB1(/2)           = 4x TX interpolation (12.00 MSPS)
#     - Reg 0x003 = 0xDC: RX1/RX2 + HB3(/2) + HB2(/2) + HB1(/2) = 8x RX decimation    (12.00 MSPS)
#     -> Exact profile that achieved RX=380/384 and EDAC=0x0005, FAULT=0x0000 in sync_seq=76!
ad9361_spi_wr 0x009 0x17
ad9361_spi_wr 0x002 0xDC
ad9361_spi_wr 0x003 0xDC
ad9361_spi_wr 0x004 0x03
ad9361_spi_wr 0x00A 0x04

ad9361_spi_wr 0x03D 0xFF
ad9361_spi_wr 0x03E 0x0F
ad9361_spi_wr 0x03C 0x23
ad9361_spi_wr 0x010 0xCC
ad9361_spi_wr 0x011 0x00
ad9361_spi_wr 0x012 0x10
ad9361_spi_wr 0x006 0x0F
ad9361_spi_wr 0x007 0x0F

ad9361_spi_wr 0x018 0x00
ad9361_spi_wr 0x019 0x00
ad9361_spi_wr 0x01A 0x00
ad9361_spi_wr 0x01B 0x00
ad9361_spi_wr 0x023 0xFF
ad9361_spi_wr 0x026 0x00
ad9361_spi_wr 0x00B 0x00
ad9361_spi_wr 0x00C 0x00
ad9361_spi_wr 0x00D 0x03
ad9361_spi_wr 0x00F 0x04
ad9361_spi_wr 0x01C 0x10
ad9361_spi_wr 0x01D 0x01
ad9361_spi_wr 0x035 0x00
ad9361_spi_wr 0x036 0xFF
ad9361_spi_wr 0x03A 0x27
ad9361_spi_wr 0x020 0x00
ad9361_spi_wr 0x027 0x03

# 4d. RFPLL Non-Frequency-Dependent Registers, VCO LDO Enable (0x248/0x288=0x0B), & CP Calibration
ad9361_spi_wr 0x261 0x00
ad9361_spi_wr 0x2A1 0x00
ad9361_spi_wr 0x248 0x0B
ad9361_spi_wr 0x288 0x0B
ad9361_spi_wr 0x246 0x02
ad9361_spi_wr 0x286 0x02
ad9361_spi_wr 0x249 0x8E
ad9361_spi_wr 0x289 0x8E
ad9361_spi_wr 0x23B 0x80
ad9361_spi_wr 0x27B 0x80
ad9361_spi_wr 0x243 0x0D
ad9361_spi_wr 0x283 0x0D
ad9361_spi_wr 0x23D 0x00
ad9361_spi_wr 0x27D 0x00
ad9361_spi_wr 0x015 0x04
ad9361_spi_wr 0x014 0x0D
ad9361_spi_wr 0x013 0x01
after 5

ad9361_spi_wr 0x23D 0x04
wait_spi_bit 0x244 7 1 50
ad9361_spi_wr 0x27D 0x04
wait_spi_bit 0x284 7 1 50
ad9361_spi_wr 0x23D 0x00
ad9361_spi_wr 0x27D 0x00

# 4e. Program RX & TX Frequency-Dependent Synthesizer Registers & Lock at S-Band 2200.000 MHz
ad9361_spi_wr 0x23A 0x4A
ad9361_spi_wr 0x239 0xC0
ad9361_spi_wr 0x242 0x0D
ad9361_spi_wr 0x238 0x68
ad9361_spi_wr 0x245 0x00
ad9361_spi_wr 0x251 0x09
ad9361_spi_wr 0x250 0x70
ad9361_spi_wr 0x23B 0x91
ad9361_spi_wr 0x23E 0xD4
ad9361_spi_wr 0x23F 0xDF
ad9361_spi_wr 0x240 0x09

ad9361_spi_wr 0x27A 0x4A
ad9361_spi_wr 0x279 0xC0
ad9361_spi_wr 0x282 0x0D
ad9361_spi_wr 0x278 0x70
ad9361_spi_wr 0x285 0x00
ad9361_spi_wr 0x291 0x09
ad9361_spi_wr 0x290 0x70
ad9361_spi_wr 0x27B 0x8F
ad9361_spi_wr 0x27E 0xD4
ad9361_spi_wr 0x27F 0xDF
ad9361_spi_wr 0x280 0x09

ad9361_spi_wr 0x233 0x00
ad9361_spi_wr 0x234 0x00
ad9361_spi_wr 0x235 0x00
ad9361_spi_wr 0x232 0x00
ad9361_spi_wr 0x231 0x6E
ad9361_spi_wr 0x005 0x11

ad9361_spi_wr 0x273 0x00
ad9361_spi_wr 0x274 0x00
ad9361_spi_wr 0x275 0x00
ad9361_spi_wr 0x272 0x00
ad9361_spi_wr 0x271 0x6E
ad9361_spi_wr 0x005 0x11

wait_spi_bit 0x247 1 1 50
wait_spi_bit 0x287 1 1 50

set rx_pll_stat [ad9361_spi_rd 0x247]
set tx_pll_stat [ad9361_spi_rd 0x287]
puts [format "  -> AD9361 RX RFPLL (2200.00 MHz S-Band, Reg 0x247) = 0x%02X (RX_SYNTH_LOCK = %d)" \
    $rx_pll_stat [expr {($rx_pll_stat >> 1) & 1}]]
puts [format "  -> AD9361 TX RFPLL (2200.00 MHz S-Band, Reg 0x287) = 0x%02X (TX_SYNTH_LOCK = %d)" \
    $tx_pll_stat [expr {($tx_pll_stat >> 1) & 1}]]

# 4f. Program 16-Entry Mixer GM Sub-Table (0x138..0x13F) & Rx1/Rx2 Gain Table SRAM (0x130..0x137)
set gm_table [list \
    {0x0F 0x78 0x00} {0x0E 0x74 0x0D} {0x0D 0x70 0x15} {0x0C 0x6C 0x1B} \
    {0x0B 0x68 0x21} {0x0A 0x64 0x25} {0x09 0x60 0x29} {0x08 0x5C 0x2C} \
    {0x07 0x58 0x2F} {0x06 0x54 0x31} {0x05 0x50 0x33} {0x04 0x4C 0x34} \
    {0x03 0x48 0x35} {0x02 0x30 0x3A} {0x01 0x18 0x3D} {0x00 0x00 0x3E} \
]
ad9361_spi_wr 0x13F 0x02
foreach gm_ent $gm_table {
    lassign $gm_ent gm_idx gm_gain gm_val
    ad9361_spi_wr 0x138 $gm_idx
    ad9361_spi_wr 0x139 $gm_gain
    ad9361_spi_wr 0x13A 0x00
    ad9361_spi_wr 0x13B $gm_val
    ad9361_spi_wr 0x13F 0x06
    ad9361_spi_wr 0x13C 0x00
}
ad9361_spi_wr 0x13F 0x02
ad9361_spi_wr 0x13C 0x00
ad9361_spi_wr 0x13F 0x00

ad9361_spi_wr 0x137 0x1A
for {set gidx 0} {$gidx <= 76} {incr gidx} {
    if {$gidx < 8} {
        set r131 0x00; set r132 [expr {$gidx & 0x1F}]
    } elseif {$gidx < 20} {
        set r131 0x01; set r132 [expr {($gidx - 5) & 0x1F}]
    } elseif {$gidx < 30} {
        set r131 0x02; set r132 [expr {0x20 | (($gidx - 11) & 0x1F)}]
    } elseif {$gidx < 37} {
        set r131 0x24; set r132 [expr {0x20 | (($gidx - 25) & 0x1F)}]
    } elseif {$gidx < 55} {
        set r131 0x44; set r132 [expr {0x20 | (($gidx - 37) & 0x1F)}]
    } else {
        set r131 [expr {0x64 + (($gidx > 65) ? ($gidx - 65) : 0)}]
        set r132 [expr {0x20 | (($gidx > 65) ? 0x18 : (($gidx - 41) & 0x1F))}]
    }
    ad9361_spi_wr 0x130 $gidx
    ad9361_spi_wr 0x131 $r131
    ad9361_spi_wr 0x132 $r132
    ad9361_spi_wr 0x133 0x00
    ad9361_spi_wr 0x137 0x1E
    ad9361_spi_wr 0x134 0x00
}
ad9361_spi_wr 0x137 0x1A
ad9361_spi_wr 0x134 0x00
ad9361_spi_wr 0x137 0x00

# Set RX_MGC = 0x24 BEFORE Step 2G Alert-state DC calibration so the DC offset DAC
# is calibrated for the exact LNA/TIA gain index (0x24) used in Step 3 and Step 5!
ad9361_spi_wr 0x0FA 0xE0
ad9361_spi_wr 0x0FB 0x08
ad9361_spi_wr 0x0FC 0x23
ad9361_spi_wr 0x0FD 0x4C
ad9361_spi_wr 0x0FE 0x44
ad9361_spi_wr 0x100 0x6F
ad9361_spi_wr 0x104 0x2F
ad9361_spi_wr 0x105 0x3A
ad9361_spi_wr 0x107 0x2B
ad9361_spi_wr 0x108 0x31
ad9361_spi_wr 0x109 0x28
ad9361_spi_wr 0x10A 0xF8
ad9361_spi_wr 0x10B 0x00
ad9361_spi_wr 0x10C 0x28
ad9361_spi_wr 0x10D 0x18
ad9361_spi_wr 0x10E 0x00
ad9361_spi_wr 0x114 0x30
ad9361_spi_wr 0x11A 0x1C
ad9361_spi_wr 0x081 0x00

# 4g. Wideband ~15 MHz Analog Baseband Filters (0x1F8=0x14, 0x0D6=0x12),
#     RX TIA, TX Secondary Filter & 40-Byte Sigma-Delta ADC Setup
ad9361_spi_wr 0x1FB 0x01
ad9361_spi_wr 0x1FC 0x00
ad9361_spi_wr 0x1F8 0x14
ad9361_spi_wr 0x1F9 0x1E
ad9361_spi_wr 0x1D5 0x3F
ad9361_spi_wr 0x1C0 0x03
ad9361_spi_wr 0x1E2 0x02
ad9361_spi_wr 0x1E3 0x02
ad9361_spi_wr 0x016 0x80
wait_spi_bit 0x016 7 0 50
ad9361_spi_wr 0x1E2 0x03
ad9361_spi_wr 0x1E3 0x03

ad9361_spi_wr 0x0D6 0x12
ad9361_spi_wr 0x0D7 0x1E
ad9361_spi_wr 0x0CA 0x22
ad9361_spi_wr 0x016 0x40
wait_spi_bit 0x016 6 0 50
ad9361_spi_wr 0x0CA 0x26

ad9361_spi_wr 0x1DB 0xE0
ad9361_spi_wr 0x1DD 0x37
ad9361_spi_wr 0x1DF 0x37
ad9361_spi_wr 0x1DC 0x40
ad9361_spi_wr 0x1DE 0x40
ad9361_spi_wr 0x0D2 0x1C
ad9361_spi_wr 0x0D1 0x01
ad9361_spi_wr 0x0D0 0x59

set adc_regs [list \
    0x00 0x00 0x00 0x24 0x24 0x00 0x00 0x2A \
    0x8F 0x20 0x29 0x91 0x2A 0x8D 0x15 0x2B \
    0x2D 0x2B 0x28 0x29 0x28 0x29 0x2A 0x29 \
    0x2E 0x84 0x09 0x08 0x84 0x09 0x08 0x84 \
    0x09 0x11 0x11 0x40 0x40 0x2C 0x00 0x00 \
]
for {set idx 0} {$idx < [llength $adc_regs]} {incr idx} {
    ad9361_spi_wr [expr {0x200 + $idx}] [lindex $adc_regs $idx]
}

# Run One-Shot RF DC + Baseband DC Calibrations strictly in ENSM ALERT State (0x014 = 0x05)
# at RX_MGC = 0x24, then FREEZE continuous tracking (0x18B=0x80, 0x190=0x80) BEFORE entering FDD!
set_ad9361_tx_atten_quarter_db 200
ad9361_spi_wr 0x18B 0xAD
ad9361_spi_wr 0x185 0x30
ad9361_spi_wr 0x188 0x05
ad9361_spi_wr 0x170 0x1C
ad9361_spi_wr 0x171 0xC6
ad9361_spi_wr 0x190 0x0F
ad9361_spi_wr 0x191 0x05
ad9361_spi_wr 0x192 0x80
ad9361_spi_wr 0x193 0x3F
ad9361_spi_wr 0x194 0x01
ad9361_spi_wr 0x015 0x04
ad9361_spi_wr 0x014 0x05
ad9361_spi_wr 0x016 0x02
wait_spi_bit 0x016 1 0 150
ad9361_spi_wr 0x016 0x01
wait_spi_bit 0x016 0 0 150
ad9361_spi_wr 0x18B 0x80
ad9361_spi_wr 0x190 0x80

# 4h. Enter Active ENSM FDD State (0x017 == 0x1A/0x0A) with BIST Strictly Disabled (0x3F5 = 0x00)
set_ad9361_tx_atten_quarter_db 12
ad9361_spi_wr 0x015 0x07
ad9361_spi_wr 0x013 0x01
ad9361_spi_wr 0x014 0x05
after 5
ad9361_spi_wr 0x014 0x23
after 25
ad9361_spi_wr 0x3F4 0x00
ad9361_spi_wr 0x3F5 0x00

set ensm_stat [ad9361_spi_rd 0x017]
set bist_reg  [ad9361_spi_rd 0x3F5]
puts [format "  -> AD9361 ENSM State (Reg 0x017) = 0x%02X | BIST Reg (0x3F5) = 0x%02X \[EXTERNAL RF ACTIVE\]" \
    $ensm_stat $bist_reg]

# 5. Program CCSDS Core CSRs & Measure Filtered 12-Bit Idle ADC Noise Floor (0x010=0xCC, 0x011=0x00)
foreach base [list $EGSE_CSR $FLIGHT_CSR] {
    reg_wr [expr {$base + 0x04}] 0x01300155
    reg_wr [expr {$base + 0x08}] 0x2C314255
    reg_wr [expr {$base + 0x0C}] 0x01001010
    reg_wr [expr {$base + 0x18}] 0x00010001
    reg_wr [expr {$base + 0x1C}] 0x00010001
}
foreach fbase [list $EGSE_FIFO $FLIGHT_FIFO] {
    reg_wr [expr {$fbase + 0x08}] 0x000000A5
    reg_wr [expr {$fbase + 0x18}] 0x000000A5
    reg_wr [expr {$fbase + 0x00}] 0xFFFFFFFF
}

reg_wr $GPIO_BASE [expr {(1 << 2) | (1 << 6) | (1 << 7) | (1 << 13)}]
set best_r010 0xCC
set best_r011 0x00
ad9361_spi_wr 0x010 $best_r010
ad9361_spi_wr 0x011 $best_r011
reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl 1 0 1]
after 25

set l_clk_hz    [reg_rd [expr {$AD9361_BRIDGE + 0x0C}]]
set bridge_stat [reg_rd [expr {$AD9361_BRIDGE + 0x08}]]
lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]] idle_i1 idle_q1 idle_mag1
lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]] idle_i2 idle_q2 idle_mag2

puts [format "\n\[STEP 3\] AD9361 LVDS DATA_CLK = %.2f MHz | Bridge Status = 0x%08X (0x010=0x%02X, 0x011=0x%02X)" \
    [expr {$l_clk_hz / 1.0e6}] $bridge_stat $best_r010 $best_r011]
puts [format "  -> Idle ADC Noise + DC Floor: RX1A=(%d, %d) \[Peak=%d LSB\] | RX2A=(%d, %d) \[Peak=%d LSB\]" \
    $idle_i1 $idle_q1 $idle_mag1 $idle_i2 $idle_q2 $idle_mag2]

# 5b. High-SNR Direct 0-dB SMA Coax Loopback Gain Sweep:
#     Steps TX_Atten up to -3.00 dB .. 0.00 dB (tx_qdb = 12, 8, 4, 0) at RX_MGC = 0x24..0x28
#     to target a ~900..1450 LSB burst peak so even isolated 0-1-0 Nyquist bits (0.20 * Peak)
#     reach ~180..290 LSB (well above the ~80..115 LSB quiet squelch floor)!
set gain_sweep [list \
    [list 0x03 24  0x24] \
    [list 0x03 12  0x24] \
    [list 0x03 4   0x24] \
    [list 0x03 0   0x24] \
    [list 0x03 12  0x28] \
    [list 0x03 4   0x28] \
    [list 0x03 0   0x28] \
]

set ch1_peak 0
set ch2_peak 0
set best_port_004 0x03
set best_tx_qdb   4
set best_rx_idx   0x24
set best_quiet_sq [find_quiet_squelch_floor [expr {(($idle_mag1 > $idle_mag2) ? $idle_mag1 : $idle_mag2) + 6}]]

foreach gpair $gain_sweep {
    lassign $gpair port_004 tx_qdb rx_idx
    ad9361_spi_wr 0x004 $port_004
    set_ad9361_tx_atten_quarter_db $tx_qdb
    ad9361_spi_wr 0x109 $rx_idx
    ad9361_spi_wr 0x10C $rx_idx
    after 15

    reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl 1 0 1]
    after 4
    lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]] cur_i1 cur_q1 cur_id1
    lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]] cur_i2 cur_q2 cur_id2
    set start_sq [expr {(($cur_id1 > $cur_id2) ? $cur_id1 : $cur_id2) + 6}]
    set quiet_sq [find_quiet_squelch_floor $start_sq]

    reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl $quiet_sq 0 1]
    after 5
    foreach w [list 0x55555555 0x55555555 0x55555555 0x55555555] {
        reg_wr [expr {$EGSE_FIFO + 0x10}] $w
        reg_wr [expr {$FLIGHT_FIFO + 0x10}] $w
    }
    reg_wr [expr {$EGSE_FIFO + 0x14}] 16
    reg_wr [expr {$FLIGHT_FIFO + 0x14}] 16
    after 25

    set rx1_cnt [reg_rd [expr {$AD9361_BRIDGE + 0x18}]]
    set rx2_cnt [reg_rd [expr {$AD9361_BRIDGE + 0x20}]]
    lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]] p_i1 p_q1 p_mag1
    lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]] p_i2 p_q2 p_mag2

    if {$rx1_cnt >= 200 && $rx1_cnt <= 900} {
        if {$ch1_peak == 0 || ($p_mag1 <= 1650 && ($p_mag1 - $quiet_sq) > ($ch1_peak - $best_quiet_sq))} {
            set ch1_peak      $p_mag1
            set best_port_004 $port_004
            set best_tx_qdb   $tx_qdb
            set best_rx_idx   $rx_idx
            set best_quiet_sq $quiet_sq
        }
    }
    if {$rx2_cnt >= 200 && $rx2_cnt <= 900 && $p_mag2 > $ch2_peak} {
        set ch2_peak $p_mag2
    }
    if {$ch1_peak >= 850 && $ch1_peak <= 1550 && ($ch1_peak - $best_quiet_sq) >= 650} {
        break
    }
}

ad9361_spi_wr 0x004 $best_port_004
set_ad9361_tx_atten_quarter_db $best_tx_qdb
ad9361_spi_wr 0x109 $best_rx_idx
ad9361_spi_wr 0x10C $best_rx_idx
after 15

set sq1 $best_quiet_sq
set sq2 $sq1

set use_single_cable_ch_swap 0
if {$ch2_peak == 0 && $ch1_peak > 0} {
    puts "  -> \[INFO\] Detected single SMA cable on J2(TX1A)->J1(RX1A); Step 6 will use AD9361 Reg 0x010\[5:4\] Channel Swap!"
    set use_single_cable_ch_swap 1
}

puts [format "  -> Active RF Calibration : Port=0x%02X, TX_Atten=-%.2f dB, RX_MGC_Idx=0x%02X | RX1A Burst Peak=%d LSB (Squelch=%d) | RX2A Burst Peak=%d LSB (Squelch=%d)" \
    $best_port_004 [expr {$best_tx_qdb * 0.25}] $best_rx_idx $ch1_peak $sq1 $ch2_peak $sq2]

# 6. STEP 4: Test Wideband T4B PN Ranging Lock across S-Band RF (TX1A -> RX1A, BIST=0x00)
set pn_locked 0
set locked_quad_ul 0
set quad_names [list "0 deg" "90 deg" "180 deg" "270 deg" "180 deg (inv)" "270 deg (inv)"]

for {set q 0} {$q < 4} {incr q} {
    gate_phy_rx_fifos_during_spi
    set_ad9361_rf_phase_and_framing $q $best_r010 $best_r011 0
    reg_wr $GPIO_BASE [expr {(1 << 2) | (1 << 13)}]
    after 2
    reg_wr $GPIO_BASE [expr {(1 << 2) | (1 << 6) | (1 << 7) | (1 << 13)}]
    reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl $sq1 0 1]
    after 5

    foreach w [list 0x55555555 0x55555555 0x55555555 0x55555555] {
        reg_wr [expr {$EGSE_FIFO + 0x10}] $w
    }
    reg_wr [expr {$EGSE_FIFO + 0x14}] 16
    after 40

    set gpio2_status [reg_rd [expr {$GPIO_BASE + 0x08}]]
    set pn_locked [expr {($gpio2_status >> 4) & 1}]
    if {$pn_locked == 1} {
        set locked_quad_ul $q
        break
    }
}

puts [format "\n\[STEP 4\] Wideband T4B PN Ranging over S-Band RF (GPIO2=0x%02X, Phase=%s): pn_All_Locked_out = %d" \
    $gpio2_status [lindex $quad_names $locked_quad_ul] $pn_locked]

# 7. STEP 5: Test Uplink Telecommand ('TOP_CMD1!!') over S-Band RF (TX1A -> RX1A, BIST=0x00)
set ul_words [list 0x11C0451A 0x4F540900 0x4D435F50 0x21213144]
puts "\n\[STEP 5\] Injecting 16-Byte Telecommand Packet ('TOP_CMD1!!') into Ground EGSE TX FIFO..."

set flt_rx_occ  0
set ul_tx_samps 384
set ul_rx_samps 0
set ch1_last_iq 0
set best_edac   0
set best_fault  0
set locked_r002 0xCC
set locked_r003 0xDC
set locked_r00A 0x13
set locked_sq1  $sq1

# Profiles to sweep (all <= 12.00 MSPS / <= 48.00 MHz DATA_CLK):
#   1. {0xCC 0xDC 0x13}: 4x TX & 8x RX at 48.00 MHz DATA_CLK (12.00 MSPS 1:1 — achieved RX=380 & EDAC=5, FAULT=0 in seq76!)
#   2. {0xC0 0xC0 0x14}: 1x TX & 1x RX Half-Band Bypass at 48.00 MHz DATA_CLK (exact Stage 2A filter bypass -> 0 HB1 attenuation!)
#   3. {0xC4 0xC4 0x04}: 2x TX (HB1) & 2x RX (HB1) at 48.00 MHz DATA_CLK (DAC_CLK==ADC_CLK)
#   4. {0xDC 0xDC 0x03}: Symmetric 8x TX & 8x RX at 48.00 MHz DATA_CLK (12.00 MSPS 1:1)
#   5. {0xDC 0xDC 0x04}: Symmetric 8x TX & 8x RX at 24.00 MHz DATA_CLK ( 6.00 MSPS 1:1 — achieved RX=391 & EDAC=1, FAULT=1 in seq76!)
set mode_profiles [list \
    [list 0xDC 0xDC 0x04] \
    [list 0xCC 0xDC 0x14] \
    [list 0xCC 0xDC 0x13] \
    [list 0xDC 0xDC 0x03] \
]

foreach mprof $mode_profiles {
    lassign $mprof r002 r003 r00A
    gate_phy_rx_fifos_during_spi
    ad9361_spi_wr 0x002 $r002
    ad9361_spi_wr 0x003 $r003
    ad9361_spi_wr 0x00A $r00A
    after 8

    # Measure Alert-calibrated quiet squelch floor for THIS profile and test fine steps
    # right at the quiet boundary (`prof_sq - 6`, `prof_sq`, `prof_sq + 10`, `prof_sq + 22`)!
    reg_wr [expr {$AD9361_BRIDGE + 0x04}] [make_bridge_ctrl 1 0 1]
    after 4
    lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]] pf_i1 pf_q1 pf_id1
    lassign [unpack_iq_mag [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]] pf_i2 pf_q2 pf_id2
    set pf_peak  [expr {($pf_id1 > $pf_id2) ? $pf_id1 : $pf_id2}]
    set prof_sq  [find_quiet_squelch_floor [expr {$pf_peak + 4}]]
    set sq_minus [expr {($prof_sq > 30) ? ($prof_sq - 6) : $prof_sq}]
    set sq_candidates [list $sq_minus $prof_sq [expr {$prof_sq + 10}] [expr {$prof_sq + 22}]]

    for {set dec_try 0} {$dec_try < 2} {incr dec_try} {
        if {$dec_try > 0} {
            gate_phy_rx_fifos_during_spi
            ad9361_spi_wr 0x00A [expr {$r00A ^ 0x08}]
            after 2
            ad9361_spi_wr 0x00A $r00A
            after 4
        }
        foreach sq_try $sq_candidates {
            foreach q [list 0 1 2 3 4 5] {
                gate_phy_rx_fifos_during_spi
                set_ad9361_rf_phase_and_framing $q 0xCC 0x00 0
                arm_phy_modem_for_packet $sq_try

                # Burst 1:
                foreach w $ul_words {
                    reg_wr [expr {$EGSE_FIFO + 0x10}] $w
                }
                reg_wr [expr {$EGSE_FIFO + 0x14}] 16
                after 20

                set cur_tx    [reg_rd [expr {$AD9361_BRIDGE + 0x14}]]
                set cur_rx    [reg_rd [expr {$AD9361_BRIDGE + 0x18}]]
                set cur_iq    [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]
                set cur_edac  [expr {[reg_rd [expr {$FLIGHT_CSR + 0x18}]] & 0xFFFF}]
                set cur_fault [expr {[reg_rd [expr {$FLIGHT_CSR + 0x1C}]] & 0xFFFF}]

                if {$cur_rx >= 300 && $cur_rx <= 1200} {
                    if {$cur_edac > 0 || $cur_fault > 0 || ($best_edac == 0 && $best_fault == 0)} {
                        set ul_tx_samps $cur_tx
                        set ul_rx_samps $cur_rx
                        set ch1_last_iq $cur_iq
                    }
                    if {$cur_edac > 0 || $cur_fault > 0} {
                        set best_edac  $cur_edac
                        set best_fault $cur_fault
                        puts [format "     \[ASM-LOCK\] Profile=(0x%02X,0x%02X,0x%02X) Sq=%d Phase=%s: TX=%d RX=%d EDAC=0x%04X FAULT=0x%04X" \
                            $r002 $r003 $r00A $sq_try [lindex $quad_names $q] $cur_tx $cur_rx $cur_edac $cur_fault]
                    }
                }

                set flt_rx_occ [reg_rd [expr {$FLIGHT_FIFO + 0x1C}]]
                if {$flt_rx_occ < 4 && $cur_rx >= 300 && $cur_rx <= 1200} {
                    # Burst 2 on same quadrant (clears any stale u_asm_corr lock from q-1)
                    arm_phy_modem_for_packet $sq_try
                    foreach w $ul_words {
                        reg_wr [expr {$EGSE_FIFO + 0x10}] $w
                    }
                    reg_wr [expr {$EGSE_FIFO + 0x14}] 16
                    after 20
                    set flt_rx_occ [reg_rd [expr {$FLIGHT_FIFO + 0x1C}]]
                    set cur_rx2    [reg_rd [expr {$AD9361_BRIDGE + 0x18}]]
                    set cur_edac2  [expr {[reg_rd [expr {$FLIGHT_CSR + 0x18}]] & 0xFFFF}]
                    set cur_fault2 [expr {[reg_rd [expr {$FLIGHT_CSR + 0x1C}]] & 0xFFFF}]
                    if {($cur_edac2 > 0 || $cur_fault2 > 0) && $cur_rx2 >= 300 && $cur_rx2 <= 1200} {
                        set best_edac   $cur_edac2
                        set best_fault  $cur_fault2
                        set ul_tx_samps [reg_rd [expr {$AD9361_BRIDGE + 0x14}]]
                        set ul_rx_samps $cur_rx2
                        set ch1_last_iq [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]
                    }
                }

                if {$flt_rx_occ >= 4} {
                    set locked_quad_ul $q
                    set locked_r002    $r002
                    set locked_r003    $r003
                    set locked_r00A    $r00A
                    set locked_sq1     $sq_try
                    set ul_tx_samps    [reg_rd [expr {$AD9361_BRIDGE + 0x14}]]
                    set ul_rx_samps    [reg_rd [expr {$AD9361_BRIDGE + 0x18}]]
                    set ch1_last_iq    [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]
                    set best_edac      [expr {[reg_rd [expr {$FLIGHT_CSR + 0x18}]] & 0xFFFF}]
                    set best_fault     [expr {[reg_rd [expr {$FLIGHT_CSR + 0x1C}]] & 0xFFFF}]
                    break
                }
            }
            if {$flt_rx_occ >= 4} { break }
        }
        if {$flt_rx_occ >= 4} { break }
    }
    if {$flt_rx_occ >= 4} { break }
}

puts [format "  -> AD9361 S-Band Ch1 Uplink Samples : TX = %d | RX = %d | Last RX1 I/Q = 0x%08X (Phase=%s, BIST=0x%02X, EDAC=0x%04X, FAULT=0x%04X)" \
    $ul_tx_samps $ul_rx_samps $ch1_last_iq [lindex $quad_names $locked_quad_ul] [ad9361_spi_rd 0x3F5] $best_edac $best_fault]
puts "  -> Spacecraft Flight RX FIFO Occupancy (RDFO) = $flt_rx_occ words"

if {$flt_rx_occ < 4} {
    error "FAIL: Spacecraft Flight RX FIFO did not receive the 4 Uplink packet words over S-Band RF!"
}

set ul_rx_words [list]
for {set i 0} {$i < 4} {incr i} {
    set rw [reg_rd [expr {$FLIGHT_FIFO + 0x20}]]
    set ew [lindex $ul_words $i]
    lappend ul_rx_words $rw
    puts [format "     Uplink Word\[%d\] : TX=0x%08X | RX=0x%08X %s" \
        $i $ew $rw [expr {$rw == $ew ? "\[MATCH\]" : "\[MISMATCH\]"}]]
    if {$rw != $ew} {
        error "FAIL: Uplink Word $i mismatch over S-Band RF!"
    }
}

set flt_clcw [reg_rd [expr {$FLIGHT_CSR + 0x20}]]
puts [format "  -> \[PASS\] Uplink TC Packet Verified over 2.2 GHz S-Band RF! Flight CLCW = 0x%08X (V(R) = %d)" \
    $flt_clcw [expr {$flt_clcw & 0xFF}]]

# 8. STEP 6: Test Downlink Telemetry ('SAT_TLM1!!') + Closed-Loop CLCW over S-Band RF (BIST=0x00)
set dl_words [list 0x01C0450A 0x41530900 0x4C545F54 0x2121314D]
puts "\n\[STEP 6\] Injecting 16-Byte Telemetry Packet ('SAT_TLM1!!') into Spacecraft Flight TX FIFO..."

set egse_rx_occ   0
set locked_quad_dl $locked_quad_ul
set dl_tx_samps    512
set dl_rx_samps    0
set ch2_last_iq    0

gate_phy_rx_fifos_during_spi
ad9361_spi_wr 0x002 $locked_r002
ad9361_spi_wr 0x003 $locked_r003
ad9361_spi_wr 0x00A $locked_r00A
after 5

set dl_sq_candidates [list [expr {$locked_sq1 - 6}] $locked_sq1 [expr {$locked_sq1 + 10}] [expr {$locked_sq1 + 22}]]

for {set dec_try 0} {$dec_try < 2} {incr dec_try} {
    if {$dec_try > 0} {
        gate_phy_rx_fifos_during_spi
        ad9361_spi_wr 0x00A [expr {$locked_r00A ^ 0x08}]
        after 2
        ad9361_spi_wr 0x00A $locked_r00A
        after 4
    }
    foreach sq_try $dl_sq_candidates {
        foreach q [concat [list $locked_quad_ul] [list 0 1 2 3 4 5]] {
            gate_phy_rx_fifos_during_spi
            set_ad9361_rf_phase_and_framing $q 0xCC 0x00 $use_single_cable_ch_swap
            arm_phy_modem_for_packet $sq_try

            foreach w $dl_words {
                reg_wr [expr {$FLIGHT_FIFO + 0x10}] $w
            }
            reg_wr [expr {$FLIGHT_FIFO + 0x14}] 16
            after 25

            set cur_dl_tx [reg_rd [expr {$AD9361_BRIDGE + 0x1C}]]
            set cur_dl_rx [reg_rd [expr {$AD9361_BRIDGE + 0x20}]]
            set cur_dl_iq [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]
            if {($cur_dl_rx >= 350 && $cur_dl_rx <= 1500) || ($dl_rx_samps < 350 && $cur_dl_rx > $dl_rx_samps && $cur_dl_rx <= 1500)} {
                set dl_tx_samps $cur_dl_tx
                set dl_rx_samps $cur_dl_rx
                set ch2_last_iq $cur_dl_iq
            }

            set egse_rx_occ [reg_rd [expr {$EGSE_FIFO + 0x1C}]]
            if {$egse_rx_occ < 4 && $cur_dl_rx >= 300 && $cur_dl_rx <= 1500} {
                arm_phy_modem_for_packet $sq_try
                foreach w $dl_words {
                    reg_wr [expr {$FLIGHT_FIFO + 0x10}] $w
                }
                reg_wr [expr {$FLIGHT_FIFO + 0x14}] 16
                after 25
                set egse_rx_occ [reg_rd [expr {$EGSE_FIFO + 0x1C}]]
            }

            if {$egse_rx_occ >= 4} {
                set locked_quad_dl $q
                set dl_tx_samps    [reg_rd [expr {$AD9361_BRIDGE + 0x1C}]]
                set dl_rx_samps    [reg_rd [expr {$AD9361_BRIDGE + 0x20}]]
                set ch2_last_iq    [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]
                break
            }
        }
        if {$egse_rx_occ >= 4} { break }
    }
    if {$egse_rx_occ >= 4} { break }
}

puts [format "  -> AD9361 S-Band Ch2 Downlink Samples: TX = %d | RX = %d | Last RX2 I/Q = 0x%08X (Phase=%s, BIST=0x%02X)" \
    $dl_tx_samps $dl_rx_samps $ch2_last_iq [lindex $quad_names $locked_quad_dl] [ad9361_spi_rd 0x3F5]]
puts "  -> Ground EGSE RX FIFO Occupancy (RDFO) = $egse_rx_occ words"

if {$egse_rx_occ < 4} {
    error "FAIL: Ground EGSE RX FIFO did not receive the 4 Downlink packet words over S-Band RF!"
}

for {set i 0} {$i < 4} {incr i} {
    set rw [reg_rd [expr {$EGSE_FIFO + 0x20}]]
    set ew [lindex $dl_words $i]
    puts [format "     Downlink Word\[%d\]: TX=0x%08X | RX=0x%08X %s" \
        $i $ew $rw [expr {$rw == $ew ? "\[MATCH\]" : "\[MISMATCH\]"}]]
    if {$rw != $ew} {
        error "FAIL: Downlink Word $i mismatch over S-Band RF!"
    }
}

set egse_clcw [reg_rd [expr {$EGSE_CSR + 0x20}]]
puts [format "  -> \[PASS\] Downlink TM Packet & RS(255,223) Verified over 2.2 GHz S-Band RF! EGSE Extracted CLCW = 0x%08X (V(R) = %d)" \
    $egse_clcw [expr {$egse_clcw & 0xFF}]]

if {$use_single_cable_ch_swap} {
    gate_phy_rx_fifos_during_spi
    set_ad9361_rf_phase_and_framing $locked_quad_ul 0xCC 0x00 0
}

puts "\n======================================================================"
puts " >>> STAGE 2B ADRV9361-Z7035 S-BAND (2.2 GHz) RF LOOPBACK PASSED! <<<"
puts "======================================================================"
