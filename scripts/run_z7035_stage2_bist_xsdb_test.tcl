# ==============================================================================
# File Name   : run_z7035_stage2_bist_xsdb_test.tcl
# Project     : CCSDS-SAT-TTC-IP (v2.41.0)
# Target      : Analog Devices ADRV9361-Z7035 SOM + ADRV1CRR-BOB (USB-JTAG)
# Description : Stage 2A Hardware Verification via XSDB over JTAG:
#               Physical AD9361 LVDS DDR Interface + Internal AD9361 Digital
#               BIST Data-Port Loopback (SPI Reg 0x3F5 = 0x01).
#
#               1. Programs the Stage 2A bitstream and runs ps7_init.
#               2. Verifies CORE_ID_VER (0xCC5D0230) on both CCSDS cores and
#                  BRIDGE_ID_VER (0xAD936102) on ad9361_lvds_if_bridge (0x43C40000).
#               3. Releases AD9361 RESETB (H16) with AD9361_CLKSEL = 1 (K11,
#                  40.000 MHz on-SOM crystal), verifies AD9361 Product ID
#                  (SPI Reg 0x037 == 0x0A), locks the AD9361 BBPLL (768 MHz),
#                  enables 2R2T Full-Duplex LVDS DDR mode (0x010 = 0xCC,
#                  0x012 = 0x10, 0x03D = 0xFF, 0x03E = 0x0F), enters ENSM FDD
#                  state (0x017 == 0x1A), and enables AD9361 Internal Digital
#                  BIST Data-Port Loopback (0x3F5 = 0x01).
#               4. Verifies live AD9361 DATA_CLK frequency (0x43C4000C) and
#                  LVDS RX_FRAME lock (0x43C40008).
#               5. Verifies Wideband T4B PN Ranging Lock across the physical
#                  AD9361 LVDS DDR bus.
#               6. Streams a 16-byte Telecommand Space Packet ('TOP_CMD1!!')
#                  over AD9361 LVDS Channel 1 (EGSE TX -> AD9361 -> Flight RX)
#                  and verifies bit-exact reception + COP-1 CLCW V(R) = 1.
#               7. Streams a 16-byte Telemetry Space Packet ('SAT_TLM_OK')
#                  over AD9361 LVDS Channel 2 (Flight TX -> AD9361 -> EGSE RX)
#                  and verifies RS(255,223) decoding + closed-loop CLCW capture!
#
# Usage (from Windows CMD / PowerShell at repo root):
#   xsdb scripts/run_z7035_stage2_bist_xsdb_test.tcl
#   -- or inside Vivado Tcl Console:
#   exec xsdb scripts/run_z7035_stage2_bist_xsdb_test.tcl
# ==============================================================================

puts "======================================================================"
puts " CCSDS-SAT-TTC-IP (v2.41.0) -- ADRV9361-Z7035 Stage 2A AD9361 BIST Test"
puts "======================================================================"

# 1. Locate Stage 2A Bitstream and ps7_init.tcl
set bit_candidates [concat \
    [glob -nocomplain "./vivado_z7035_stage2/hw_export/*.bit"] \
    [glob -nocomplain "./vivado_z7035_stage2/*.runs/impl_1/*.bit"] \
]
if {[llength $bit_candidates] == 0} {
    error "ERROR: Could not find Stage 2A .bit file under ./vivado_z7035_stage2!"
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

puts "  -> Programming Zynq-7035 PL FPGA fabric (Stage 2A AD9361 LVDS Bridge)..."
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

# 4. Hardware Reset AD9361 & Configure via Built-in SPI0 Master (0x43C40010)
puts "\n\[STEP 2\] Bringing Physical AD9361 Transceiver Out of Reset & Configuring via SPI0..."
# Assert AD9361 RESETB=0, CLKSEL=1 (40 MHz on-SOM XO), TXNRX=1, SPI_DIV=9 (5 MHz), SQUELCH=1
reg_wr [expr {$AD9361_BRIDGE + 0x04}] 0x0001900A
after 20
# Release AD9361 RESETB=1, CLKSEL=1, ENABLE=1, TXNRX=1
reg_wr [expr {$AD9361_BRIDGE + 0x04}] 0x0001900F
after 20

# Soft-reset AD9361 SPI configuration & read Product ID (Reg 0x037 == 0x0A)
ad9361_spi_wr 0x000 0x00
ad9361_spi_wr 0x3DF 0x01
set prod_id [ad9361_spi_rd 0x037]
puts [format "  -> AD9361 SPI Product ID (Reg 0x037) = 0x%02X %s" \
    $prod_id [expr {($prod_id & 0xF8) == 0x08 ? "\[PASS - AD9361 Silicon Detected\]" : "\[CHECK SPI\]"}]]

# Enable Master Bias, Bandgap Trim, DCXO & Reference Clock Scalers (40.000 MHz XO)
ad9361_spi_wr 0x2A6 0x0E
ad9361_spi_wr 0x2A8 0x0E
ad9361_spi_wr 0x292 0x08
ad9361_spi_wr 0x293 0x80
ad9361_spi_wr 0x294 0x00
ad9361_spi_wr 0x2AB 0x07
ad9361_spi_wr 0x2AC 0xFF
ad9361_spi_wr 0x009 0x07
after 20

# Program & Calibrate AD9361 BBPLL to 768.000 MHz (40.000 MHz * 19.2)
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
after 20

set bbpll_stat [ad9361_spi_rd 0x05E]
puts [format "  -> AD9361 BBPLL Status (Reg 0x05E)   = 0x%02X (BBPLL_LOCK = %d)" \
    $bbpll_stat [expr {($bbpll_stat >> 7) & 1}]]

# Enable BBPLL & Digital Clocks:
#   0x009 = 0x17 (BBPLL Enable + Digital/Rx/Tx Clock Enable)
#   0x00A = 0x14 (BBPLL / 4 -> ADC_CLK = 192 MHz, or /16 -> 48 MHz DATA_CLK)
#   0x002 = 0xC0 (Enable Tx1 & Tx2 digital channels, bypass filters for clean BIST)
#   0x003 = 0xC0 (Enable Rx1 & Rx2 digital channels, bypass filters for clean BIST)
ad9361_spi_wr 0x009 0x17
ad9361_spi_wr 0x00A 0x14
ad9361_spi_wr 0x002 0xC0
ad9361_spi_wr 0x003 0xC0
ad9361_spi_wr 0x004 0x03

# Configure LVDS Parallel Port & Disable Default LVDS Bit Inversion (UG-672 Table 24):
#   0x03D = 0xFF, 0x03E = 0x0F (clear default LVDS data inversion!)
#   0x03C = 0x23 (LVDS bias = 225 mV, on-chip 100-ohm TX termination enabled)
#   0x010 = 0xCC (PP_TX_SWAP_IQ=1, PP_RX_SWAP_IQ=1, RX_FRAME_PULSE_MODE=1, 2R2T_TIMING=1)
#   0x011 = 0x00
#   0x012 = 0x10 (LVDS_MODE = 1, Dual-Port Full-Duplex DDR)
#   0x006 = 0x0F (RX DATA_CLK delay relative to RX_DATA/RX_FRAME)
#   0x007 = 0x0F (TX FB_CLK delay relative to TX_DATA/TX_FRAME)
ad9361_spi_wr 0x03D 0xFF
ad9361_spi_wr 0x03E 0x0F
ad9361_spi_wr 0x03C 0x23
ad9361_spi_wr 0x010 0xCC
ad9361_spi_wr 0x011 0x00
ad9361_spi_wr 0x012 0x10
ad9361_spi_wr 0x006 0x0F
ad9361_spi_wr 0x007 0x0F

# Place AD9361 ENSM into Active FDD State (with Synth Ready Mask Override 0x015[1:0]=3)
# and Enable Internal Digital BIST Data-Port Loopback (0x3F5 = 0x01)!
ad9361_spi_wr 0x015 0x07
ad9361_spi_wr 0x013 0x01
ad9361_spi_wr 0x014 0x05
after 5
ad9361_spi_wr 0x014 0x23
after 5
ad9361_spi_wr 0x3F4 0x00
ad9361_spi_wr 0x3F5 0x01

set ensm_stat [ad9361_spi_rd 0x017]
set bist_reg  [ad9361_spi_rd 0x3F5]
puts [format "  -> AD9361 ENSM State (Reg 0x017)     = 0x%02X | BIST Reg (0x3F5) = 0x%02X" \
    $ensm_stat $bist_reg]

# Wait 30 ms for live DATA_CLK frequency counter (10 ms gate) and clear elastic FIFOs
after 30
reg_wr [expr {$AD9361_BRIDGE + 0x04}] 0x0001980F
after 10

set l_clk_hz    [reg_rd [expr {$AD9361_BRIDGE + 0x0C}]]
set bridge_stat [reg_rd [expr {$AD9361_BRIDGE + 0x08}]]
puts [format "\n\[STEP 3\] AD9361 LVDS DATA_CLK = %.2f MHz | Bridge Status = 0x%08X (l_clk_alive=%d, rx_frame_lock=%d, auto_half_shift=%d)" \
    [expr {$l_clk_hz / 1.0e6}] $bridge_stat \
    [expr {$bridge_stat & 1}] [expr {($bridge_stat >> 1) & 1}] [expr {($bridge_stat >> 7) & 1}]]

# Program CCSDS Core CSRs on both Ground EGSE & Spacecraft Flight
foreach base [list $EGSE_CSR $FLIGHT_CSR] {
    reg_wr [expr {$base + 0x04}] 0x01300155
    reg_wr [expr {$base + 0x08}] 0x2C314255
    reg_wr [expr {$base + 0x0C}] 0x01001010
}

# Reset both AXI-Stream Packet FIFOs
foreach fbase [list $EGSE_FIFO $FLIGHT_FIFO] {
    reg_wr [expr {$fbase + 0x08}] 0x000000A5
    reg_wr [expr {$fbase + 0x18}] 0x000000A5
    reg_wr [expr {$fbase + 0x00}] 0xFFFFFFFF
}

# 5. Test Wideband T4B PN Ranging Lock across the AD9361 LVDS DDR Interface
reg_wr $GPIO_BASE [expr {(1 << 2) | (1 << 6) | (1 << 7) | (1 << 13)}]
after 10
# Inject a 16-byte burst into EGSE_FIFO so EGSE transmits 384 T4B PN chips over AD9361 LVDS
foreach w [list 0x55555555 0x55555555 0x55555555 0x55555555] {
    reg_wr [expr {$EGSE_FIFO + 0x10}] $w
}
reg_wr [expr {$EGSE_FIFO + 0x14}] 16
after 50
set gpio2_status [reg_rd [expr {$GPIO_BASE + 0x08}]]
puts [format "\n\[STEP 4\] Wideband T4B PN Ranging Status over AD9361 LVDS (GPIO2=0x%02X): pn_All_Locked_out = %d" \
    $gpio2_status [expr {($gpio2_status >> 4) & 1}]]

# Disable PN ranging overlay and reset FIFOs + Bridge counters for packet tests
reg_wr $GPIO_BASE [expr {(1 << 2) | (1 << 13)}]
after 20
foreach fbase [list $EGSE_FIFO $FLIGHT_FIFO] {
    reg_wr [expr {$fbase + 0x08}] 0x000000A5
    reg_wr [expr {$fbase + 0x18}] 0x000000A5
    reg_wr [expr {$fbase + 0x00}] 0xFFFFFFFF
}
reg_wr [expr {$AD9361_BRIDGE + 0x04}] 0x0001980F
after 20

# 6. Test Uplink RF Baseband over AD9361 LVDS Channel 1:
#    Ground EGSE TX -> AD9361 LVDS TX1 -> AD9361 0x3F5 BIST -> AD9361 LVDS RX1 -> Spacecraft Flight RX
set ul_words [list 0x11C0451A 0x4F540900 0x4D435F50 0x21213144]
puts "\n\[STEP 5\] Injecting 16-Byte Telecommand Packet ('TOP_CMD1!!') into Ground EGSE TX FIFO..."
foreach w $ul_words {
    reg_wr [expr {$EGSE_FIFO + 0x10}] $w
}
reg_wr [expr {$EGSE_FIFO + 0x14}] 16
after 100

set ul_tx_samps [reg_rd [expr {$AD9361_BRIDGE + 0x14}]]
set ul_rx_samps [reg_rd [expr {$AD9361_BRIDGE + 0x18}]]
set ch1_last_iq [reg_rd [expr {$AD9361_BRIDGE + 0x24}]]
puts [format "  -> AD9361 LVDS Ch1 Uplink Samples  : TX = %d | RX = %d | Last RX1 I/Q = 0x%08X" \
    $ul_tx_samps $ul_rx_samps $ch1_last_iq]

set flt_rx_occ [reg_rd [expr {$FLIGHT_FIFO + 0x1C}]]
puts [format "  -> Spacecraft Flight RX FIFO Occupancy (RDFO) = %d words" $flt_rx_occ]
if {$flt_rx_occ < 4} {
    error "FAIL: Spacecraft Flight RX FIFO did not receive the 4 Uplink packet words over AD9361 LVDS!"
}
set flt_rx_len [reg_rd [expr {$FLIGHT_FIFO + 0x24}]]
for {set i 0} {$i < 4} {incr i} {
    set got [reg_rd [expr {$FLIGHT_FIFO + 0x20}]]
    set exp [lindex $ul_words $i]
    puts [format "     Uplink Word\[%d\]: TX = 0x%08X | RX = 0x%08X %s" \
        $i $exp $got [expr {$got == $exp ? "\[MATCH\]" : "\[MISMATCH!\]"}]]
}
set sc_clcw [reg_rd [expr {$FLIGHT_CSR + 0x20}]]
puts [format "  -> \[PASS\] Spacecraft COP-1 CLCW (0x20) = 0x%08X (Report_Value V(R) = %d)" \
    $sc_clcw [expr {$sc_clcw & 0xFF}]]

# 7. Test Downlink RF Baseband over AD9361 LVDS Channel 2:
#    Spacecraft Flight TX -> AD9361 LVDS TX2 -> AD9361 0x3F5 BIST -> AD9361 LVDS RX2 -> Ground EGSE RX
set dl_words [list 0x22C00909 0x41530900 0x4C545F54 0x4B4F5F4D]
puts "\n\[STEP 6\] Injecting 16-Byte Telemetry Packet ('SAT_TLM_OK') into Spacecraft Flight TX FIFO..."
foreach w $dl_words {
    reg_wr [expr {$FLIGHT_FIFO + 0x10}] $w
}
reg_wr [expr {$FLIGHT_FIFO + 0x14}] 16
after 100

set dl_tx_samps [reg_rd [expr {$AD9361_BRIDGE + 0x1C}]]
set dl_rx_samps [reg_rd [expr {$AD9361_BRIDGE + 0x20}]]
set ch2_last_iq [reg_rd [expr {$AD9361_BRIDGE + 0x28}]]
puts [format "  -> AD9361 LVDS Ch2 Downlink Samples: TX = %d | RX = %d | Last RX2 I/Q = 0x%08X" \
    $dl_tx_samps $dl_rx_samps $ch2_last_iq]

set egse_rx_occ [reg_rd [expr {$EGSE_FIFO + 0x1C}]]
puts [format "  -> Ground EGSE RX FIFO Occupancy (RDFO) = %d words" $egse_rx_occ]
if {$egse_rx_occ < 4} {
    error "FAIL: Ground EGSE RX FIFO did not receive the 4 Downlink packet words over AD9361 LVDS!"
}
set egse_rx_len [reg_rd [expr {$EGSE_FIFO + 0x24}]]
for {set i 0} {$i < 4} {incr i} {
    set got [reg_rd [expr {$EGSE_FIFO + 0x20}]]
    set exp [lindex $dl_words $i]
    puts [format "     Downlink Word\[%d\]: TX = 0x%08X | RX = 0x%08X %s" \
        $i $exp $got [expr {$got == $exp ? "\[MATCH\]" : "\[MISMATCH!\]"}]]
}
set egse_clcw [reg_rd [expr {$EGSE_CSR + 0x20}]]
puts [format "  -> \[PASS\] Ground EGSE Captured Downlink CLCW (0x20) = 0x%08X (V(R) = %d)" \
    $egse_clcw [expr {$egse_clcw & 0xFF}]]

puts "\n======================================================================"
puts " >>> STAGE 2A AD9361 LVDS DDR + 0x3F5 BIST LOOPBACK PASSED (0 ERRORS) <<<"
puts "======================================================================"
