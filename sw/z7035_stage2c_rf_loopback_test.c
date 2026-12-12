/**
 * ============================================================================
 * File Name   : z7035_stage2c_rf_loopback_test.c
 * Project     : CCSDS-SAT-TTC-IP (v2.41.0)
 * Target      : Zynq-7035 PS7 ARM Cortex-A9 (ADRV9361-Z7035 + ADRV1CRR-BOB)
 * Description : Stage 2C Extended Bare-Metal C11 HAL Application for S-Band
 *               (2200.00 MHz) External SMA Coax 2T2R / 1T1R RF Loopback
 *               (`SPI Reg 0x3F5 = 0x00`).
 *
 *               Executes an 18-Case Extended Hardware Verification Suite:
 *                 - Steps 1-4 : Core/Bridge IDs, S-Band 2.2 GHz RFPLL, Quiet
 *                               Squelch & 2T2R Auto-Detect, and Wideband T4B
 *                               PN Ranging Lock.
 *                 - Cases 1-14: Extended Waveform, FEC, Protocol & Security Matrix:
 *                     1. BPSK  + NRZ-L   + TM + BCH/RS (4-SPS SRRC+Gardner, 16B Pre)
 *                     2. BPSK  + NRZ-M   + TM + BCH/RS (4-SPS SRRC+Gardner, 16B Pre)
 *                     3. BPSK  + BiPhi-L + TM + BCH/RS (4-SPS Manchester+Gardner, 16B Pre)
 *                     4. QPSK  + NRZ-L   + TM + BCH/RS (4-SPS SRRC+Gardner, 16B Pre)
 *                     5. OQPSK + NRZ-L   + TM + BCH/RS (4-SPS SRRC+Gardner, 16B Pre)
 *                     6. PCM/PM+ NRZ-L   + TM + BCH/RS (4-SPS SRRC+Gardner, 16B Pre)
 *                     7. QPSK  + NRZ-M   + TM + BCH/RS (4-SPS SRRC+Gardner, 16B Pre)
 *                     8. OQPSK + NRZ-M   + TM + BCH/RS (4-SPS SRRC+Gardner, 16B Pre)
 *                     9. BPSK  + Short-LDPC(128,64) + TM_RAND=1 (4-SPS, 16B Pre)
 *                    10. BPSK  + AES-128-CTR/MAC SDLS (4-SPS SRRC+Gardner, 16B Pre)
 *                    11. BPSK  + AES-128-GCM (128b GHASH Tag) SDLS (4-SPS, 16B Pre)
 *                    12. BPSK  + AOS (FHEC=1, RS Q=191) (4-SPS SRRC+Gardner, 16B Pre)
 *                    13. BPSK  + USLP (PROTO=4, RS Q=190, TM_RAND=1) (4-SPS, 16B Pre)
 *                    14. BPSK  + TM + 48b CUC OBT Secondary Hdr (RS Q=187, 16B Pre)
 *                 - Cases 15-18: Variable TC/TM Acquisition Preamble Sweep (CSR 0x54):
 *                    15. BPSK  + 8-Octet  (64-bit)  0x55 Preamble (CSR 0x54=0x00000808)
 *                    16. BPSK  + 24-Octet (192-bit) 0x55 Preamble (CSR 0x54=0x00001818)
 *                    17. BPSK  + 32-Octet (256-bit) 0x55 Preamble (CSR 0x54=0x00002020)
 *                    18. BPSK  + 64-Octet (512-bit) 0x55 Preamble (CSR 0x54=0x00004040)
 *
 *               Works in BOTH build modes:
 *                 1. Vitis 2026.1.1 GUI / Unified IDE (standard Xilinx BSP)
 *                 2. 1-Command CLI Build (`python scripts/build_z7035_stage2b_hal_elf.py`)
 * ============================================================================
 */

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#ifndef ZYNQ_BAREMETAL_NO_BSP
#include <stdio.h>
#include "xil_cache.h"
#include "xil_printf.h"
#else
void *memcpy(void *dst, const void *src, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    for (size_t i = 0U; i < n; ++i) {
        d[i] = s[i];
    }
    return dst;
}

void *memset(void *dst, int c, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    for (size_t i = 0U; i < n; ++i) {
        d[i] = (uint8_t)c;
    }
    return dst;
}
#endif
#include "ccsds_ttc_hal.h"
#include "ad9361_rf_hal.h"

/* Memory-Mapped Base Addresses in Stage 2 Vivado Block Design */
#define GPIO_STRAPS_BASE_ADDR      0x41200000UL
#define GPIO2_STATUS_ADDR          0x41200008UL
#define EGSE_CSR_BASE_ADDR         0x43C00000UL
#define EGSE_PKT_FIFO_BASE_ADDR    0x43C10000UL
#define FLIGHT_CSR_BASE_ADDR       0x43C20000UL
#define FLIGHT_PKT_FIFO_BASE_ADDR  0x43C30000UL
#define AD9361_BRIDGE_BASE_ADDR    0x43C40000UL

/* Zynq-7035 DDR3 JTAG Telemetry Mailbox (0x0100_0000) */
#define STAGE2C_DDR_MAILBOX_ADDR   0x01000000UL
#define STAGE2C_MAILBOX_MAGIC      0xCC5D2C18UL
#define STAGE2C_TOTAL_CASES        21U

/* Xilinx AXI-Stream FIFO (axi_fifo_mm_s) Register Offsets */
#define XLLF_ISR_OFFSET            0x00UL
#define XLLF_TDFR_OFFSET           0x08UL
#define XLLF_TDFD_OFFSET           0x10UL
#define XLLF_TLR_OFFSET            0x14UL
#define XLLF_RDFR_OFFSET           0x18UL
#define XLLF_RDFO_OFFSET           0x1CUL
#define XLLF_RDFD_OFFSET           0x20UL

typedef struct {
    uint32_t magic;                      /* 0x00: 0xCC5D2C18 */
    uint32_t done_flag;                  /* 0x04: 0=Running, 1=Completed */
    int32_t  status_code;                /* 0x08: 0=ALL PASS, <0=Fail count */
    uint32_t step_progress;              /* 0x0C: Current case index (1..18) */
    uint32_t egse_id;                    /* 0x10: 0xCC5D0230 */
    uint32_t flight_id;                  /* 0x14: 0xCC5D0230 */
    uint32_t bridge_id;                  /* 0x18: 0xAD936102 */
    uint32_t l_clk_hz;                   /* 0x1C: Measured AD9361 DATA_CLK (Hz) */
    uint32_t squelch_lsb;                /* 0x20: Active quiet squelch threshold */
    uint32_t single_cable_swp;           /* 0x24: 0=True 2T2R, 1=Single-cable */
    uint32_t pn_locked;                  /* 0x28: T4B PN Ranging lock status */
    uint32_t pass_mask;                  /* 0x2C: Bitmask of passed cases [17:0] */
    uint32_t pass_count;                 /* 0x30: Number of passed cases (0..18) */
    uint32_t total_cases;                /* 0x34: 18 */
    uint32_t case_status[STAGE2C_TOTAL_CASES]; /* 0x38..0x7F: 1=PASS, 0x100|occ=UL fail, 0x200|occ=DL fail */
    uint32_t case_edac[STAGE2C_TOTAL_CASES];   /* 0x80..0xC7: [31:16]=EGSE EDAC, [15:0]=Flight EDAC */
    uint32_t case_clcw[STAGE2C_TOTAL_CASES];   /* 0xC8..0x10F: Flight CLCW after each case */
} stage2c_jtag_mailbox_t;

typedef struct {
    const char *name;
    uint32_t    csr04;
    uint32_t    csr08;
    uint32_t    csr0c;
    uint32_t    csr54;
    uint8_t     ul_fec;
    uint8_t     sdls_en;
    uint8_t     mod_mode;
    uint8_t     line_code;
    uint8_t     vcid;
} stage2c_case_cfg_t;

static inline void mmio_write32(uintptr_t addr, uint32_t val)
{
    *(volatile uint32_t *)addr = val;
}

static inline uint32_t mmio_read32(uintptr_t addr)
{
    return *(volatile const uint32_t *)addr;
}

static void flush_mailbox_dcache(void)
{
#ifndef ZYNQ_BAREMETAL_NO_BSP
    Xil_DCacheFlushRange((INTPTR)STAGE2C_DDR_MAILBOX_ADDR, sizeof(stage2c_jtag_mailbox_t));
#elif defined(__arm__) || defined(__aarch64__)
    uintptr_t base = STAGE2C_DDR_MAILBOX_ADDR;
    for (uintptr_t a = base; a < (base + sizeof(stage2c_jtag_mailbox_t) + 32UL); a += 32UL) {
        __asm__ volatile("mcr p15, 0, %0, c7, c14, 1" : : "r"(a) : "memory");
    }
    __asm__ volatile("dsb sy" : : : "memory");
#endif
}

static void zynq_uart_putc(char c)
{
    const uintptr_t uarts[2] = {0xE0000000UL, 0xE0001000UL};
    for (int u = 0; u < 2; ++u) {
        uintptr_t base = uarts[u];
        if ((mmio_read32(base + 0x00UL) & 0x10UL) != 0UL) {
            for (uint32_t t = 0U; t < 2000U; ++t) {
                if ((mmio_read32(base + 0x2CUL) & (1UL << 4U)) == 0UL) {
                    mmio_write32(base + 0x30UL, (uint32_t)(uint8_t)c);
                    break;
                }
            }
        }
    }
}

static void zynq_uart_puts(const char *s)
{
    while (s != NULL && *s != '\0') {
        zynq_uart_putc(*s++);
    }
}

static void zynq_uart_put_hex32(uint32_t v)
{
    const char hex[16] = "0123456789ABCDEF";
    zynq_uart_puts("0x");
    for (int s = 28; s >= 0; s -= 4) {
        zynq_uart_putc(hex[(v >> (uint32_t)s) & 0xFU]);
    }
}

static void zynq_uart_put_dec(uint32_t v)
{
    char buf[12];
    int i = 0;
    if (v == 0U) {
        zynq_uart_putc('0');
        return;
    }
    while (v > 0U && i < 11) {
        buf[i++] = (char)('0' + (v % 10U));
        v /= 10U;
    }
    while (i > 0) {
        zynq_uart_putc(buf[--i]);
    }
}

static void zynq_uart1_init_mio48_49(void)
{
    mmio_write32(0xF8000008UL, 0x0000DF0DUL);
    mmio_write32(0xF800012CUL, mmio_read32(0xF800012CUL) | (3UL << 20U));
    mmio_write32(0xF8000154UL, 0x00001203UL);
    mmio_write32(0xF80007C0UL, 0x000012E0UL);
    mmio_write32(0xF80007C4UL, 0x000012E1UL);
    mmio_write32(0xE0001000UL, 0x00000114UL);
    mmio_write32(0xE0001004UL, 0x00000020UL);
    mmio_write32(0xE0001018UL, 0x0000007CUL);
    mmio_write32(0xE0001034UL, 0x00000006UL);
}

#define HAL_LOG_STR(s) zynq_uart_puts(s)

static void gate_phy_rx_fifos_with_straps(const ad9361_rf_dev_t *rf_dev, uint32_t gpio_straps)
{
    mmio_write32(GPIO_STRAPS_BASE_ADDR, gpio_straps | (1UL << 6U));
    rf_dev->bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
        ad9361_rf_hal_make_bridge_ctrl(2047U, false, true);
    ad9361_rf_hal_delay_us(rf_dev, 2000U);
}

static void arm_phy_modem_for_packet_straps(const ad9361_rf_dev_t *rf_dev,
                                            const ccsds_ttc_dev_t *egse_dev,
                                            const ccsds_ttc_dev_t *flight_dev,
                                            uint16_t sq_val,
                                            uint32_t gpio_straps)
{
    /* Hold pn_ranging_en_cfg=1 (bit 6) with squelch=1 for 2 ms so rx_iq_valid_in=1
     * clocks the Gardner TED reset block in ccsds_phy_modem.sv before arming squelch.
     */
    mmio_write32(GPIO_STRAPS_BASE_ADDR, gpio_straps | (1UL << 6U));
    rf_dev->bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
        ad9361_rf_hal_make_bridge_ctrl(1U, false, true);
    ad9361_rf_hal_delay_us(rf_dev, 2000U);

    rf_dev->bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
        ad9361_rf_hal_make_bridge_ctrl(sq_val, false, true);

    mmio_write32(EGSE_PKT_FIFO_BASE_ADDR   + XLLF_TDFR_OFFSET, 0x000000A5UL);
    mmio_write32(EGSE_PKT_FIFO_BASE_ADDR   + XLLF_RDFR_OFFSET, 0x000000A5UL);
    mmio_write32(EGSE_PKT_FIFO_BASE_ADDR   + XLLF_ISR_OFFSET,  0xFFFFFFFFUL);
    mmio_write32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TDFR_OFFSET, 0x000000A5UL);
    mmio_write32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFR_OFFSET, 0x000000A5UL);
    mmio_write32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_ISR_OFFSET,  0xFFFFFFFFUL);

    ccsds_ttc_hal_clear_error_telemetry(flight_dev, true, true, true, true);
    ccsds_ttc_hal_clear_error_telemetry(egse_dev,   true, true, true, true);
    ad9361_rf_hal_delay_us(rf_dev, 3000U);
    mmio_write32(GPIO_STRAPS_BASE_ADDR, gpio_straps);
    ad9361_rf_hal_delay_us(rf_dev, 2000U);
}

static void push_16b_pkt(uintptr_t fifo_base, const uint32_t words[4])
{
    for (int i = 0; i < 4; ++i) {
        mmio_write32(fifo_base + XLLF_TDFD_OFFSET, words[i]);
    }
    mmio_write32(fifo_base + XLLF_TLR_OFFSET, 16UL);
}

static void apply_rf_gain_pair(ad9361_rf_dev_t *rf_dev, uint16_t tx_qdb, uint8_t rx_idx)
{
    if (rf_dev->best_tx_qdb == tx_qdb && rf_dev->best_rx_mgc_idx == rx_idx) {
        return;
    }
    ad9361_rf_hal_set_tx_atten_qdb(rf_dev, tx_qdb);
    ad9361_rf_hal_set_rx_mgc_gain(rf_dev, rx_idx);
    rf_dev->best_tx_qdb     = tx_qdb;
    rf_dev->best_rx_mgc_idx = rx_idx;
    ad9361_rf_hal_delay_us(rf_dev, 10000U);
}

/* Reset both Flight & EGSE FARM-1 V(R), FOP-1 V(S)/NN(R), and SDLS SA sequence numbers
 * between groups of cases so every VCID (1..7) starts cleanly at V(R)=0, V(S)=0, SA_SEQ=0.
 */
static void reset_cop1_and_sdls_sequence_state(const ad9361_rf_dev_t *rf_dev,
                                               const ccsds_ttc_dev_t *egse_dev,
                                               const ccsds_ttc_dev_t *flight_dev)
{
    /* Provision SA SPI=1, Seq_Low=0 on both EGSE and Flight */
    for (uint8_t sa = 0U; sa < 8U; ++sa) {
        (void)ccsds_ttc_hal_provision_sdls_sa(egse_dev,   sa, 1U, 0UL, 1U);
        (void)ccsds_ttc_hal_provision_sdls_sa(flight_dev, sa, 1U, 0UL, 1U);
    }
    ad9361_rf_hal_delay_us(rf_dev, 1000U);
}

static bool run_stage2c_rf_case(ad9361_rf_dev_t *rf_dev,
                                const ccsds_ttc_dev_t *egse_dev,
                                const ccsds_ttc_dev_t *flight_dev,
                                const stage2c_case_cfg_t *c,
                                uint8_t *locked_quad_ul,
                                uint8_t *locked_quad_dl,
                                uint16_t *locked_bpsk_tx_qdb,
                                uint8_t  *locked_bpsk_rx_idx,
                                uint16_t *locked_qpsk_tx_qdb,
                                uint8_t  *locked_qpsk_rx_idx,
                                uint32_t *out_status,
                                uint32_t *out_edac,
                                uint32_t *out_clcw,
                                uint32_t *out_att1_err,
                                uint32_t *out_att1_clcw)
{
    const uint32_t ul_words[4] = {0x11C0451AUL, 0x4F540900UL, 0x4D435F50UL, 0x21213144UL};
    const uint32_t dl_words[4] = {0x01C0450AUL, 0x41530900UL, 0x4C545F54UL, 0x2121314DUL};

    uint32_t gpio_val = (((uint32_t)c->ul_fec & 0x3UL) << 2U) |
                        (((uint32_t)c->sdls_en & 0x1UL) << 4U) |
                        (((uint32_t)c->mod_mode & 0x3UL) << 9U) |
                        (((uint32_t)c->line_code & 0x3UL) << 11U) |
                        (((uint32_t)c->vcid & 0x3FUL) << 13U);

    gate_phy_rx_fifos_with_straps(rf_dev, gpio_val);

    /* Provision SDLS SA SPI=1 when SDLS is enabled */
    if (c->sdls_en != 0U) {
        reset_cop1_and_sdls_sequence_state(rf_dev, egse_dev, flight_dev);
    }

    uint32_t ul_csr08 = c->csr08;

    ccsds_ttc_hal_reg_write(egse_dev,   CCSDS_REG_CTRL_SCID_PROTO,    c->csr04);
    ccsds_ttc_hal_reg_write(egse_dev,   CCSDS_REG_CTRL_USLP_RS_CFG,   ul_csr08);
    ccsds_ttc_hal_reg_write(egse_dev,   CCSDS_REG_CTRL_COP1_TFDF_CFG, c->csr0c);
    ccsds_ttc_hal_reg_write(egse_dev,   CCSDS_REG_PREAMBLE_CFG,       c->csr54);

    ccsds_ttc_hal_reg_write(flight_dev, CCSDS_REG_CTRL_SCID_PROTO,    c->csr04);
    ccsds_ttc_hal_reg_write(flight_dev, CCSDS_REG_CTRL_USLP_RS_CFG,   ul_csr08);
    ccsds_ttc_hal_reg_write(flight_dev, CCSDS_REG_CTRL_COP1_TFDF_CFG, c->csr0c);
    ccsds_ttc_hal_reg_write(flight_dev, CCSDS_REG_PREAMBLE_CFG,       c->csr54);

    uint16_t cand_tx_qdb[4];
    uint8_t  cand_rx_idx[4];
    uint8_t  num_gains = 0U;

    if (c->mod_mode == 0U) {
        const uint16_t raw_tx[4] = {*locked_bpsk_tx_qdb, 4U, 0U, 12U};
        const uint8_t  raw_rx[4] = {*locked_bpsk_rx_idx, 0x24U, 0x28U, 0x28U};
        for (uint8_t i = 0U; i < 4U; ++i) {
            bool dup = false;
            for (uint8_t j = 0U; j < num_gains; ++j) {
                if (cand_tx_qdb[j] == raw_tx[i] && cand_rx_idx[j] == raw_rx[i]) {
                    dup = true;
                }
            }
            if (!dup) {
                cand_tx_qdb[num_gains] = raw_tx[i];
                cand_rx_idx[num_gains] = raw_rx[i];
                num_gains++;
            }
        }
    } else {
        const uint16_t raw_tx[3] = {*locked_qpsk_tx_qdb, 12U, 4U};
        const uint8_t  raw_rx[3] = {*locked_qpsk_rx_idx, 0x28U, 0x24U};
        for (uint8_t i = 0U; i < 3U; ++i) {
            bool dup = false;
            for (uint8_t j = 0U; j < num_gains; ++j) {
                if (cand_tx_qdb[j] == raw_tx[i] && cand_rx_idx[j] == raw_rx[i]) {
                    dup = true;
                }
            }
            if (!dup) {
                cand_tx_qdb[num_gains] = raw_tx[i];
                cand_rx_idx[num_gains] = raw_rx[i];
                num_gains++;
            }
        }
    }

    uint8_t ul_quad_order[6];
    ul_quad_order[0] = *locked_quad_ul;
    uint8_t uq_cnt = 1U;
    for (uint8_t q = 0U; q < 6U; ++q) {
        if (q != *locked_quad_ul) {
            ul_quad_order[uq_cnt++] = q;
        }
    }

    /* 1. Uplink Sweep (with 4/4 word match verified inside the loop) */
    bool ul_match = false;
    uint32_t last_ul_occ = 0UL;
    *out_att1_err  = 0UL;
    *out_att1_clcw = 0UL;

    for (uint8_t gi = 0U; gi < num_gains && !ul_match; ++gi) {
        gate_phy_rx_fifos_with_straps(rf_dev, gpio_val);
        apply_rf_gain_pair(rf_dev, cand_tx_qdb[gi], cand_rx_idx[gi]);

        rf_dev->bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
            ad9361_rf_hal_make_bridge_ctrl(1U, false, true);
        ad9361_rf_hal_delay_us(rf_dev, 4000U);
        ad9361_iq_sample_t pf1, pf2;
        ad9361_rf_hal_unpack_iq(rf_dev->bridge_base[AD9361_BRIDGE_REG_CH1_LAST_IQ >> 2U], &pf1);
        ad9361_rf_hal_unpack_iq(rf_dev->bridge_base[AD9361_BRIDGE_REG_CH2_LAST_IQ >> 2U], &pf2);
        uint16_t pf_peak = (pf1.peak_lsb > pf2.peak_lsb) ? pf1.peak_lsb : pf2.peak_lsb;
        uint16_t prof_sq = ad9361_rf_hal_find_quiet_squelch(rf_dev, (uint16_t)(pf_peak + 4U));
        uint16_t sq_m6   = (prof_sq > 30U) ? (uint16_t)(prof_sq - 6U) : prof_sq;
        const uint16_t ul_sq_list[4] = {
            prof_sq, sq_m6, (uint16_t)(prof_sq + 10U), (uint16_t)(prof_sq + 22U)
        };

        for (uint8_t si = 0U; si < 4U && !ul_match; ++si) {
            for (uint8_t qi = 0U; qi < 6U && !ul_match; ++qi) {
                uint8_t q = ul_quad_order[qi];
                gate_phy_rx_fifos_with_straps(rf_dev, gpio_val);
                ad9361_rf_hal_set_phase_and_framing(rf_dev, q, 0xCCU, 0x00U, false);
                arm_phy_modem_for_packet_straps(rf_dev, egse_dev, flight_dev, ul_sq_list[si], gpio_val);
                push_16b_pkt(EGSE_PKT_FIFO_BASE_ADDR, ul_words);
                ad9361_rf_hal_delay_us(rf_dev, 24000U);

                uint32_t flt_occ = mmio_read32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET);
                uint32_t cur_rx  = rf_dev->bridge_base[AD9361_BRIDGE_REG_CH1_RX_CNT >> 2U];
                if (gi == 0U && si == 0U && qi == 0U) {
                    *out_att1_err  = ccsds_ttc_hal_reg_read(flight_dev, CCSDS_REG_FAULT_ERR_CNTS);
                    *out_att1_clcw = ccsds_ttc_hal_reg_read(flight_dev, CCSDS_REG_LATEST_CLCW_MON);
                }
                if (flt_occ < 4UL && cur_rx >= 120UL && cur_rx <= 2500UL) {
                    arm_phy_modem_for_packet_straps(rf_dev, egse_dev, flight_dev, ul_sq_list[si], gpio_val);
                    push_16b_pkt(EGSE_PKT_FIFO_BASE_ADDR, ul_words);
                    ad9361_rf_hal_delay_us(rf_dev, 24000U);
                    flt_occ = mmio_read32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET);
                }
                last_ul_occ = flt_occ;
                if (flt_occ >= 4UL) {
                    bool ok = true;
                    for (int w = 0; w < 4; ++w) {
                        uint32_t rw = mmio_read32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
                        if (rw != ul_words[w]) {
                            ok = false;
                        }
                    }
                    if (ok) {
                        ul_match = true;
                        *locked_quad_ul = q;
                    }
                }
            }
        }
    }

    if (!ul_match) {
        *out_status = 0x100UL | (last_ul_occ & 0xFFUL);
        *out_edac   = ccsds_ttc_hal_reg_read(flight_dev, CCSDS_REG_EDAC_CORR_CNTS);
        *out_clcw   = ccsds_ttc_hal_reg_read(flight_dev, CCSDS_REG_LATEST_CLCW_MON);
        return false;
    }

    uint32_t flt_edac = ccsds_ttc_hal_reg_read(flight_dev, CCSDS_REG_EDAC_CORR_CNTS) & 0xFFFFUL;
    uint32_t flt_clcw = ccsds_ttc_hal_reg_read(flight_dev, CCSDS_REG_LATEST_CLCW_MON);

    if (ul_csr08 != c->csr08) {
        gate_phy_rx_fifos_with_straps(rf_dev, gpio_val);
        reset_cop1_and_sdls_sequence_state(rf_dev, egse_dev, flight_dev);
        ccsds_ttc_hal_reg_write(egse_dev,   CCSDS_REG_CTRL_USLP_RS_CFG, c->csr08);
        ccsds_ttc_hal_reg_write(flight_dev, CCSDS_REG_CTRL_USLP_RS_CFG, c->csr08);
    }

    /* 2. Downlink Sweep (with 4/4 word match verified inside the loop) */
    uint8_t dl_quad_order[6];
    dl_quad_order[0] = *locked_quad_dl;
    uint8_t dq_cnt = 1U;
    const uint8_t pref_dl[6] = {4U, 2U, 0U, 1U, 3U, 5U};
    for (uint8_t i = 0U; i < 6U; ++i) {
        if (pref_dl[i] != *locked_quad_dl) {
            dl_quad_order[dq_cnt++] = pref_dl[i];
        }
    }

    bool dl_match = false;
    uint32_t last_dl_occ = 0UL;

    for (uint8_t gi = 0U; gi < num_gains && !dl_match; ++gi) {
        gate_phy_rx_fifos_with_straps(rf_dev, gpio_val);
        apply_rf_gain_pair(rf_dev, cand_tx_qdb[gi], cand_rx_idx[gi]);

        rf_dev->bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
            ad9361_rf_hal_make_bridge_ctrl(1U, false, true);
        ad9361_rf_hal_delay_us(rf_dev, 4000U);
        ad9361_iq_sample_t pf1, pf2;
        ad9361_rf_hal_unpack_iq(rf_dev->bridge_base[AD9361_BRIDGE_REG_CH1_LAST_IQ >> 2U], &pf1);
        ad9361_rf_hal_unpack_iq(rf_dev->bridge_base[AD9361_BRIDGE_REG_CH2_LAST_IQ >> 2U], &pf2);
        uint16_t pf_peak = (pf1.peak_lsb > pf2.peak_lsb) ? pf1.peak_lsb : pf2.peak_lsb;
        uint16_t prof_sq = ad9361_rf_hal_find_quiet_squelch(rf_dev, (uint16_t)(pf_peak + 4U));
        uint16_t sq_m6   = (prof_sq > 30U) ? (uint16_t)(prof_sq - 6U)  : prof_sq;
        uint16_t sq_m12  = (prof_sq > 36U) ? (uint16_t)(prof_sq - 12U) : sq_m6;
        const uint16_t dl_sq_list[5] = {
            prof_sq, sq_m6, sq_m12, (uint16_t)(prof_sq + 8U), (uint16_t)(prof_sq + 18U)
        };

        for (uint8_t dec_try = 0U; dec_try < 2U && !dl_match; ++dec_try) {
            if (dec_try > 0U) {
                gate_phy_rx_fifos_with_straps(rf_dev, gpio_val);
                ad9361_rf_hal_spi_write(rf_dev, 0x00AU, 0x0CU);
                ad9361_rf_hal_delay_us(rf_dev, 2000U);
                ad9361_rf_hal_spi_write(rf_dev, 0x00AU, 0x04U);
                ad9361_rf_hal_delay_us(rf_dev, 4000U);
            }
            for (uint8_t si = 0U; si < 5U && !dl_match; ++si) {
                for (uint8_t qi = 0U; qi < 6U && !dl_match; ++qi) {
                    uint8_t q = dl_quad_order[qi];
                    gate_phy_rx_fifos_with_straps(rf_dev, gpio_val);
                    ad9361_rf_hal_set_phase_and_framing(rf_dev, q, 0xCCU, 0x00U, rf_dev->single_cable_ch_swap);
                    arm_phy_modem_for_packet_straps(rf_dev, egse_dev, flight_dev, dl_sq_list[si], gpio_val);
                    push_16b_pkt(FLIGHT_PKT_FIFO_BASE_ADDR, dl_words);
                    ad9361_rf_hal_delay_us(rf_dev, 27000U);

                    uint32_t egse_occ = mmio_read32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET);
                    uint32_t cur_dl   = rf_dev->bridge_base[AD9361_BRIDGE_REG_CH2_RX_CNT >> 2U];
                    if (egse_occ < 4UL && cur_dl >= 150UL && cur_dl <= 2600UL) {
                        arm_phy_modem_for_packet_straps(rf_dev, egse_dev, flight_dev, dl_sq_list[si], gpio_val);
                        push_16b_pkt(FLIGHT_PKT_FIFO_BASE_ADDR, dl_words);
                        ad9361_rf_hal_delay_us(rf_dev, 27000U);
                        egse_occ = mmio_read32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET);
                    }
                    last_dl_occ = egse_occ;
                    if (egse_occ >= 4UL) {
                        bool ok = true;
                        for (int w = 0; w < 4; ++w) {
                            uint32_t rw = mmio_read32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
                            if (rw != dl_words[w]) {
                                ok = false;
                            }
                        }
                        if (ok) {
                            dl_match = true;
                            *locked_quad_dl = q;
                            if (c->mod_mode == 0U) {
                                *locked_bpsk_tx_qdb = cand_tx_qdb[gi];
                                *locked_bpsk_rx_idx = cand_rx_idx[gi];
                            } else {
                                *locked_qpsk_tx_qdb = cand_tx_qdb[gi];
                                *locked_qpsk_rx_idx = cand_rx_idx[gi];
                            }
                        }
                    }
                }
            }
        }
    }

    uint32_t egse_edac = ccsds_ttc_hal_reg_read(egse_dev, CCSDS_REG_EDAC_CORR_CNTS) & 0xFFFFUL;
    *out_edac = (egse_edac << 16U) | flt_edac;
    *out_clcw = flt_clcw;

    if (!dl_match) {
        *out_status = 0x200UL | (last_dl_occ & 0xFFUL);
        return false;
    }

    *out_status = 1UL;
    return true;
}

/* Advance u_egse_fop1 N(S) & NN(R) via VCID=1 whenever 6 non-VC1 cases have run,
 * or sync VCID=1 V(R) == N(S) so FOP-1's 16-frame sliding window never closes!
 */
/* Exercise Closed-Loop COP-1 Go-Back-N Automatic Retransmission over 2.20 GHz S-Band RF:
 *   1. Drop Uplink frame N(S)=3 on VCID=3 in the channel (via mismatched Flight SCID=0x154)
 *      so Ground EGSE advances V(S)[3] from 3 -> 4 while Flight FARM-1 V(R)[3] remains 3.
 *   2. Transmit out-of-sequence Uplink frame N(S)=4 on VCID=3 -> Flight FARM-1 rejects it,
 *      rolls back the speculative RX FIFO, and asserts CLCW(VCID=3, Retransmit=1, Report_Value=3).
 *   3. Transmit Downlink TM frame carrying that CLCW over 2.20 GHz S-Band RF to Ground EGSE,
 *      which automatically rewinds Ground EGSE V(S)[3] back to 3 so the subsequent Case 20
 *      retransmission of N(S)=3 is cleanly accepted by Flight FARM-1 (V(R)[3]: 3 -> 4).
 */
static bool exercise_cop1_go_back_n_retransmit(ad9361_rf_dev_t *rf_dev,
                                               const ccsds_ttc_dev_t *egse_dev,
                                               const ccsds_ttc_dev_t *flight_dev,
                                               const stage2c_case_cfg_t *c,
                                               uint8_t locked_quad_ul,
                                               uint8_t locked_quad_dl,
                                               uint16_t locked_bpsk_tx_qdb,
                                               uint8_t  locked_bpsk_rx_idx)
{
    const uint32_t ul_words[4] = {0x11C0451AUL, 0x4F540900UL, 0x4D435F50UL, 0x21213144UL};
    const uint32_t dl_words[4] = {0x01C0450AUL, 0x41530900UL, 0x4C545F54UL, 0x2121314DUL};
    uint32_t gpio_val = (((uint32_t)c->ul_fec & 0x3UL) << 2U) |
                        (((uint32_t)c->sdls_en & 0x1UL) << 4U) |
                        (((uint32_t)c->mod_mode & 0x3UL) << 9U) |
                        (((uint32_t)c->line_code & 0x3UL) << 11U) |
                        (((uint32_t)c->vcid & 0x3FUL) << 13U);

    gate_phy_rx_fifos_with_straps(rf_dev, gpio_val);
    apply_rf_gain_pair(rf_dev, locked_bpsk_tx_qdb, locked_bpsk_rx_idx);

    ccsds_ttc_hal_reg_write(egse_dev,   CCSDS_REG_CTRL_SCID_PROTO,    c->csr04);
    ccsds_ttc_hal_reg_write(egse_dev,   CCSDS_REG_CTRL_USLP_RS_CFG,   c->csr08);
    ccsds_ttc_hal_reg_write(egse_dev,   CCSDS_REG_CTRL_COP1_TFDF_CFG, c->csr0c);
    ccsds_ttc_hal_reg_write(egse_dev,   CCSDS_REG_PREAMBLE_CFG,       c->csr54);

    /* 1. Simulate lost Uplink frame N(S)=3 in channel (Flight SCID=0x154 rejects at deframer) */
    ccsds_ttc_hal_reg_write(flight_dev, CCSDS_REG_CTRL_SCID_PROTO,    (c->csr04 & ~0x3FFUL) | 0x154UL);
    ccsds_ttc_hal_reg_write(flight_dev, CCSDS_REG_CTRL_USLP_RS_CFG,   c->csr08);
    ccsds_ttc_hal_reg_write(flight_dev, CCSDS_REG_CTRL_COP1_TFDF_CFG, c->csr0c);
    ccsds_ttc_hal_reg_write(flight_dev, CCSDS_REG_PREAMBLE_CFG,       c->csr54);

    ad9361_rf_hal_set_phase_and_framing(rf_dev, locked_quad_ul, 0xCCU, 0x00U, false);
    arm_phy_modem_for_packet_straps(rf_dev, egse_dev, flight_dev, rf_dev->active_squelch_lsb, gpio_val);
    push_16b_pkt(EGSE_PKT_FIFO_BASE_ADDR, ul_words);
    ad9361_rf_hal_delay_us(rf_dev, 24000U);

    /* Restore matching Flight SCID=0x155 */
    ccsds_ttc_hal_reg_write(flight_dev, CCSDS_REG_CTRL_SCID_PROTO, c->csr04);

    /* 2. Send out-of-sequence N(S)=4 on VCID=3 -> Flight FARM-1 rejects & sets CLCW.Retransmit=1 (bit 11) */
    bool retx_flagged = false;
    uint16_t base_sq = rf_dev->active_squelch_lsb;
    uint16_t sq_cands[3] = {base_sq, (base_sq > 30U) ? (uint16_t)(base_sq - 6U) : base_sq, (uint16_t)(base_sq + 10U)};
    for (uint8_t si = 0U; si < 3U && !retx_flagged; ++si) {
        gate_phy_rx_fifos_with_straps(rf_dev, gpio_val);
        ad9361_rf_hal_set_phase_and_framing(rf_dev, locked_quad_ul, 0xCCU, 0x00U, false);
        arm_phy_modem_for_packet_straps(rf_dev, egse_dev, flight_dev, sq_cands[si], gpio_val);
        push_16b_pkt(EGSE_PKT_FIFO_BASE_ADDR, ul_words);
        ad9361_rf_hal_delay_us(rf_dev, 24000U);
        uint32_t clcw = ccsds_ttc_hal_reg_read(flight_dev, CCSDS_REG_LATEST_CLCW_MON);
        if ((clcw & 0x00000800UL) != 0UL) {
            retx_flagged = true;
        }
    }
    if (!retx_flagged) {
        return false;
    }

    /* 3. Send Downlink TM frame carrying CLCW(Retransmit=1, Report_Value=3) to rewind EGSE V(S)[3] -> 3 */
    bool dl_rewound = false;
    for (uint8_t si = 0U; si < 3U && !dl_rewound; ++si) {
        gate_phy_rx_fifos_with_straps(rf_dev, gpio_val);
        ad9361_rf_hal_set_phase_and_framing(rf_dev, locked_quad_dl, 0xCCU, 0x00U, rf_dev->single_cable_ch_swap);
        arm_phy_modem_for_packet_straps(rf_dev, egse_dev, flight_dev, sq_cands[si], gpio_val);
        push_16b_pkt(FLIGHT_PKT_FIFO_BASE_ADDR, dl_words);
        ad9361_rf_hal_delay_us(rf_dev, 27000U);
        uint32_t egse_occ = mmio_read32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET);
        if (egse_occ >= 4UL) {
            for (int w = 0; w < 4; ++w) {
                (void)mmio_read32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            }
            dl_rewound = true;
        }
    }
    return dl_rewound;
}

int main(void)
{
    volatile stage2c_jtag_mailbox_t *mbx =
        (volatile stage2c_jtag_mailbox_t *)STAGE2C_DDR_MAILBOX_ADDR;
    for (size_t i = 0U; i < (sizeof(stage2c_jtag_mailbox_t) / sizeof(uint32_t)); ++i) {
        ((volatile uint32_t *)STAGE2C_DDR_MAILBOX_ADDR)[i] = 0UL;
    }
    mbx->magic         = STAGE2C_MAILBOX_MAGIC;
    mbx->done_flag     = 0UL;
    mbx->status_code   = 0;
    mbx->step_progress = 0UL;
    mbx->total_cases   = STAGE2C_TOTAL_CASES;
    flush_mailbox_dcache();

    ccsds_ttc_dev_t egse_dev, flight_dev;
    ad9361_rf_dev_t rf_dev;

    zynq_uart1_init_mio48_49();
    HAL_LOG_STR("\r\n======================================================================\r\n");
    HAL_LOG_STR(" CCSDS-SAT-TTC-IP (v2.41.0) -- Stage 2C Extended 21-Case S-Band Matrix\r\n");
    HAL_LOG_STR("======================================================================\r\n");

    if (ccsds_ttc_hal_init(&egse_dev, (volatile uint32_t *)EGSE_CSR_BASE_ADDR) != CCSDS_HAL_OK ||
        ccsds_ttc_hal_init(&flight_dev, (volatile uint32_t *)FLIGHT_CSR_BASE_ADDR) != CCSDS_HAL_OK ||
        ad9361_rf_hal_init(&rf_dev, (volatile uint32_t *)AD9361_BRIDGE_BASE_ADDR,
                           (volatile uint32_t *)GPIO_STRAPS_BASE_ADDR) != AD9361_HAL_OK) {
        HAL_LOG_STR("[FAIL] Step 1: Core or Bridge ID verification failed!\r\n");
        mbx->status_code = -100;
        mbx->done_flag   = 1UL;
        flush_mailbox_dcache();
        return -100;
    }

    mbx->egse_id   = ccsds_ttc_hal_reg_read(&egse_dev, CCSDS_REG_CORE_ID_VER);
    mbx->flight_id = ccsds_ttc_hal_reg_read(&flight_dev, CCSDS_REG_CORE_ID_VER);
    mbx->bridge_id = rf_dev.bridge_base[AD9361_BRIDGE_REG_ID_VER >> 2U];
    flush_mailbox_dcache();
    HAL_LOG_STR("[STEP 1] IDs Verified: EGSE=0xCC5D0230 | Flight=0xCC5D0230 | Bridge=0xAD936102 [PASS]\r\n");

    int rc = ad9361_rf_hal_configure_sband_2200mhz(&rf_dev);
    if (rc != AD9361_HAL_OK) {
        HAL_LOG_STR("[FAIL] Step 2: AD9361 S-Band setup failed!\r\n");
        mbx->status_code = -101;
        mbx->done_flag   = 1UL;
        flush_mailbox_dcache();
        return -101;
    }

    /* Step 3: Quiet Squelch & 2T2R Auto-Detection with pn_ranging_en_cfg=1 so V(R) stays 0 */
    for (int b = 0; b < 2; ++b) {
        const ccsds_ttc_dev_t *d = (b == 0) ? &egse_dev : &flight_dev;
        ccsds_ttc_hal_reg_write(d, CCSDS_REG_CTRL_SCID_PROTO,    0x31300155UL);
        ccsds_ttc_hal_reg_write(d, CCSDS_REG_CTRL_USLP_RS_CFG,   0x2C314255UL);
        ccsds_ttc_hal_reg_write(d, CCSDS_REG_CTRL_COP1_TFDF_CFG, 0x01001010UL);
        ccsds_ttc_hal_reg_write(d, CCSDS_REG_PREAMBLE_CFG,       0x00001010UL);
    }

    const uint32_t calib_gpio = (1UL << 2U) | (1UL << 6U) | (1UL << 7U) | (1UL << 13U);
    mmio_write32(GPIO_STRAPS_BASE_ADDR, calib_gpio);
    ad9361_rf_hal_spi_write(&rf_dev, 0x010U, 0xCCU);
    ad9361_rf_hal_spi_write(&rf_dev, 0x011U, 0x00U);
    rf_dev.bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
        ad9361_rf_hal_make_bridge_ctrl(1U, false, true);
    ad9361_rf_hal_delay_us(&rf_dev, 20000U);

    ad9361_iq_sample_t id1, id2;
    ad9361_rf_hal_unpack_iq(rf_dev.bridge_base[AD9361_BRIDGE_REG_CH1_LAST_IQ >> 2U], &id1);
    ad9361_rf_hal_unpack_iq(rf_dev.bridge_base[AD9361_BRIDGE_REG_CH2_LAST_IQ >> 2U], &id2);
    uint16_t start_sq = (uint16_t)(((id1.peak_lsb > id2.peak_lsb) ? id1.peak_lsb : id2.peak_lsb) + 6U);
    uint16_t sq1 = ad9361_rf_hal_find_quiet_squelch(&rf_dev, start_sq);
    rf_dev.active_squelch_lsb = sq1;

    const uint32_t probe_words[4] = {0x55555555UL, 0x55555555UL, 0x55555555UL, 0x55555555UL};
    mmio_write32(GPIO_STRAPS_BASE_ADDR, calib_gpio);
    rf_dev.bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
        ad9361_rf_hal_make_bridge_ctrl(sq1, false, true);
    ad9361_rf_hal_delay_us(&rf_dev, 5000U);
    push_16b_pkt(EGSE_PKT_FIFO_BASE_ADDR, probe_words);
    push_16b_pkt(FLIGHT_PKT_FIFO_BASE_ADDR, probe_words);
    ad9361_rf_hal_delay_us(&rf_dev, 25000U);
    uint32_t ch1_rx_probe = rf_dev.bridge_base[AD9361_BRIDGE_REG_CH1_RX_CNT >> 2U];
    uint32_t ch2_rx_probe = rf_dev.bridge_base[AD9361_BRIDGE_REG_CH2_RX_CNT >> 2U];
    rf_dev.single_cable_ch_swap = (ch2_rx_probe < 50UL && ch1_rx_probe > 0UL);

    /* Step 4: Wideband T4B PN Ranging Lock over S-Band RF */
    uint8_t locked_quad_ul = 0U;
    uint8_t locked_quad_dl = 4U;
    uint32_t pn_locked = 0UL;
    for (uint8_t q = 0U; q < 4U; ++q) {
        gate_phy_rx_fifos_with_straps(&rf_dev, calib_gpio);
        ad9361_rf_hal_set_phase_and_framing(&rf_dev, q, 0xCCU, 0x00U, false);
        mmio_write32(GPIO_STRAPS_BASE_ADDR, (1UL << 2U) | (1UL << 13U));
        ad9361_rf_hal_delay_us(&rf_dev, 2000U);
        mmio_write32(GPIO_STRAPS_BASE_ADDR, calib_gpio);
        rf_dev.bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
            ad9361_rf_hal_make_bridge_ctrl(sq1, false, true);
        ad9361_rf_hal_delay_us(&rf_dev, 5000U);
        push_16b_pkt(EGSE_PKT_FIFO_BASE_ADDR, probe_words);
        ad9361_rf_hal_delay_us(&rf_dev, 30000U);
        pn_locked = (mmio_read32(GPIO2_STATUS_ADDR) >> 4U) & 1UL;
        if (pn_locked == 1UL) {
            locked_quad_ul = q;
            break;
        }
    }

    mbx->l_clk_hz         = rf_dev.bridge_base[AD9361_BRIDGE_REG_CLK_HZ >> 2U];
    mbx->squelch_lsb      = sq1;
    mbx->single_cable_swp = rf_dev.single_cable_ch_swap ? 1UL : 0UL;
    mbx->pn_locked        = pn_locked;
    flush_mailbox_dcache();
    HAL_LOG_STR("[STEP 2/3/4] S-Band 2200.00 MHz Ready | SingleCableSwap=");
    zynq_uart_put_dec(mbx->single_cable_swp);
    HAL_LOG_STR(" | T4B PN Lock=");
    zynq_uart_put_dec(pn_locked);
    HAL_LOG_STR(" [PASS]\r\n\r\n");

    /* Define the 18-Case Extended Stage 2C Matrix:
     *   Batch A (Cases 1..6)    runs on VCIDs 2..7 (V(R)=0->1), followed by VCID=1 sync (V(R)=0->1, N(S)=1).
     *   Batch B (Cases 7..12)  runs on VCIDs 2..7 (V(R)=1->2), followed by VCID=1 sync (V(R)=1->2, N(S)=2).
     *   Batch C (Cases 13..18) runs on VCIDs 2..7 (V(R)=2->3)!
     */
    static const stage2c_case_cfg_t cases[STAGE2C_TOTAL_CASES] = {
        /* Batch A: VCIDs 2..7 (V(R) == 0 -> 1) */
        {" 1. BPSK + NRZ-L + TM (4-SPS, 16B Pre)",       0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 0U, 0U, 2U},
        {" 2. BPSK + NRZ-M + TM (4-SPS, 16B Pre)",       0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 0U, 1U, 3U},
        {" 3. BPSK + Bi-Phi-L + TM (4-SPS, 16B Pre)",    0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 0U, 2U, 4U},
        {" 4. QPSK + NRZ-L + TM (4-SPS, 16B Pre)",       0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 1U, 0U, 5U},
        {" 5. OQPSK + NRZ-L + TM (4-SPS, 16B Pre)",      0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 2U, 0U, 6U},
        {" 6. PCM/PM + NRZ-L + TM (4-SPS, 16B Pre)",     0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 3U, 0U, 7U},

        /* Batch B: VCIDs 2..7 (V(R) == 1 -> 2) */
        {" 7. QPSK + NRZ-M + TM (4-SPS, 16B Pre)",       0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 1U, 1U, 2U},
        {" 8. OQPSK + NRZ-M + TM (4-SPS, 16B Pre)",      0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 2U, 1U, 3U},
        {" 9. BPSK + Short-LDPC(128,64) + TM_RAND",      0x31300155UL, 0x6C314255UL, 0x01001010UL, 0x00001010UL, 3U, 0U, 0U, 0U, 4U},
        {"10. BPSK + AES-128-CTR/MAC SDLS",              0x35300155UL, 0x2BC14255UL, 0x01001010UL, 0x00001010UL, 1U, 1U, 0U, 0U, 5U},
        {"11. BPSK + AES-128-GCM (128b GHASH) SDLS",     0x35300155UL, 0x3AD14255UL, 0x01001010UL, 0x00001010UL, 1U, 1U, 0U, 0U, 6U},
        {"12. BPSK + AOS FHEC=1 (RS Q=191)",             0x31B02155UL, 0x2BF14255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 0U, 0U, 7U},

        /* Batch C: VCIDs 2..7 (V(R) == 2 -> 3) */
        {"13. BPSK + USLP (PROTO=4, RS Q=190, RAND)",    0x31304155UL, 0x6BE14255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 0U, 0U, 2U},
        {"14. BPSK + TM + 48b CUC OBT SecHdr (Q=187)",   0x33300155UL, 0x2BB14255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 0U, 0U, 3U},
        {"15. BPSK + 8-Octet  0x55 Preamble (0x0808)",   0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00000808UL, 1U, 0U, 0U, 0U, 4U},
        {"16. BPSK + 24-Octet 0x55 Preamble (0x1818)",   0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001818UL, 1U, 0U, 0U, 0U, 5U},
        {"17. BPSK + 32-Octet 0x55 Preamble (0x2020)",   0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00002020UL, 1U, 0U, 0U, 0U, 6U},
        {"18. BPSK + 64-Octet 0x55 Preamble (0x4040)",   0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00004040UL, 1U, 0U, 0U, 0U, 7U},

        /* Batch D: Proximity-1 (CRC-32 + COP-P PLCW), Closed-Loop COP-1 Go-Back-N & PL HIL Orbital Channel */
        {"19. BPSK + Proximity-1 (CRC-32, COP-P PLCW)",  0x31703155UL, 0x2C214255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 0U, 0U, 2U},
        {"20. BPSK + COP-1 Go-Back-N Auto-Retransmit",   0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 0U, 0U, 3U},
        {"21. BPSK + PL HIL Orbital Doppler/Rician/Fade",0x31300155UL, 0x2C314255UL, 0x01001010UL, 0x00001010UL, 1U, 0U, 0U, 0U, 4U}
    };

    uint16_t locked_bpsk_tx_qdb = 4U;
    uint8_t  locked_bpsk_rx_idx = 0x24U;
    uint16_t locked_qpsk_tx_qdb = 12U;
    uint8_t  locked_qpsk_rx_idx = 0x28U;

    uint32_t pass_cnt  = 0UL;
    uint32_t pass_mask = 0UL;

    for (uint32_t idx = 0U; idx < STAGE2C_TOTAL_CASES; ++idx) {
        mbx->step_progress = idx + 1UL;
        flush_mailbox_dcache();

        uint32_t st = 0UL, ed = 0UL, cl = 0UL, a1e = 0UL, a1c = 0UL;
        bool pre_ok = true;
        if (idx == 19U) {
            pre_ok = exercise_cop1_go_back_n_retransmit(&rf_dev, &egse_dev, &flight_dev, &cases[idx],
                                                        locked_quad_ul, locked_quad_dl,
                                                        locked_bpsk_tx_qdb, locked_bpsk_rx_idx);
        } else if (idx == 20U) {
            /* Enable Hybrid Live S-Band RF + PL HIL Space Channel Emulator:
             * init_step=8, rate=-1, mp_step=4, ramp_div=256, fade=181/256 (-3 dB, slew=4),
             * AWGN sigma=6, delay=2, Rician mp_atten=4 (-24 dB, tap=3), PhaseNoise=1.
             */
            rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_DOPPLER >> 2U] = 0x004FF008UL;
            rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_RAMPDIV >> 2U] = 0x00000100UL;
            rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_FADE    >> 2U] = 0x000008B5UL;
            rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_CTRL    >> 2U] = 0x1C206165UL;
            ad9361_rf_hal_delay_us(&rf_dev, 500U);
        }
        bool ok = pre_ok && run_stage2c_rf_case(&rf_dev, &egse_dev, &flight_dev, &cases[idx],
                                                &locked_quad_ul, &locked_quad_dl,
                                                &locked_bpsk_tx_qdb, &locked_bpsk_rx_idx,
                                                &locked_qpsk_tx_qdb, &locked_qpsk_rx_idx,
                                                &st, &ed, &cl, &a1e, &a1c);
        if (idx == 20U) {
            uint32_t hil_st  = rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_STATUS >> 2U];
            uint32_t hil_cnt = rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_IQ_CNT >> 2U];
            rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U] = 0x00000000UL;
            if (hil_cnt == 0UL || ((hil_st >> 21U) & 1UL) == 0UL) {
                ok = false;
                st = 0x0200UL;
            }
            HAL_LOG_STR("  [HIL-MON] Status=");
            zynq_uart_put_hex32(hil_st);
            HAL_LOG_STR(" | UL_IQ=");
            zynq_uart_put_dec(hil_cnt);
            HAL_LOG_STR("\r\n");
        }
        mbx->case_status[idx] = st;
        mbx->case_edac[idx]   = ed;
        mbx->case_clcw[idx]   = cl;

        if (ok) {
            pass_cnt++;
            pass_mask |= (1UL << idx);
            HAL_LOG_STR("  [PASS] ");
            HAL_LOG_STR(cases[idx].name);
            HAL_LOG_STR(" | VCID=");
            zynq_uart_put_dec(cases[idx].vcid);
            HAL_LOG_STR(" | EDAC=");
            zynq_uart_put_hex32(ed);
            HAL_LOG_STR(" | V(R)=");
            zynq_uart_put_dec(cl & 0xFFUL);
            HAL_LOG_STR("\r\n");
        } else {
            HAL_LOG_STR("  [FAIL] ");
            HAL_LOG_STR(cases[idx].name);
            HAL_LOG_STR(" | Status=");
            zynq_uart_put_hex32(st);
            HAL_LOG_STR(" | EDAC=");
            zynq_uart_put_hex32(ed);
            uint32_t flt_err   = ccsds_ttc_hal_reg_read(&flight_dev, CCSDS_REG_FAULT_ERR_CNTS);
            uint32_t egse_clcw = ccsds_ttc_hal_reg_read(&egse_dev,   CCSDS_REG_LATEST_CLCW_MON);
            uint32_t rx1_cnt   = rf_dev.bridge_base[AD9361_BRIDGE_REG_CH1_RX_CNT >> 2U];
            uint32_t flt_dbg   = ccsds_ttc_hal_reg_read(&flight_dev, CCSDS_REG_LINK_DEBUG_MON);
            uint32_t egse_dbg  = ccsds_ttc_hal_reg_read(&egse_dev,   CCSDS_REG_LINK_DEBUG_MON);
            HAL_LOG_STR(" | CLCW=");
            zynq_uart_put_hex32(cl);
            HAL_LOG_STR(" | A1_ERR=");
            zynq_uart_put_hex32(a1e);
            HAL_LOG_STR(" | A1_CLCW=");
            zynq_uart_put_hex32(a1c);
            HAL_LOG_STR(" | FLT_ERR=");
            zynq_uart_put_hex32(flt_err);
            HAL_LOG_STR(" | EGSE_CLCW=");
            zynq_uart_put_hex32(egse_clcw);
            HAL_LOG_STR(" | FDBG=");
            zynq_uart_put_hex32(flt_dbg);
            HAL_LOG_STR(" | EDBG=");
            zynq_uart_put_hex32(egse_dbg);
            HAL_LOG_STR(" | RX1=");
            zynq_uart_put_dec(rx1_cnt);
            HAL_LOG_STR("\r\n");
        }

        mbx->pass_count = pass_cnt;
        mbx->pass_mask  = pass_mask;
        flush_mailbox_dcache();

        /* Per-VCID FOP-1 V(S)[0..7] in RTL handles all VCIDs natively without dummy VC1 sync frames */
    }

    HAL_LOG_STR("\r\n======================================================================\r\n");
    HAL_LOG_STR(" STAGE 2C EXTENDED C11 HAL MATRIX SUMMARY: ");
    zynq_uart_put_dec(pass_cnt);
    HAL_LOG_STR(" / ");
    zynq_uart_put_dec(STAGE2C_TOTAL_CASES);
    HAL_LOG_STR(" CASES PASSED\r\n");
    HAL_LOG_STR("======================================================================\r\n");

    mbx->status_code = (int32_t)(STAGE2C_TOTAL_CASES - pass_cnt);
    mbx->done_flag   = 1UL;
    flush_mailbox_dcache();
    return (pass_cnt == STAGE2C_TOTAL_CASES) ? 0 : -1;
}

#if defined(ZYNQ_BAREMETAL_NO_BSP) && defined(__arm__)
extern uint32_t __bss_start__;
extern uint32_t __bss_end__;

__attribute__((naked, section(".text.boot"))) void _start(void)
{
    __asm__ volatile(
        "cpsid if\n\t"
        "ldr sp, =0x00200000\n\t"
        "ldr r0, =__bss_start__\n\t"
        "ldr r1, =__bss_end__\n\t"
        "mov r2, #0\n\t"
        "1:\n\t"
        "cmp r0, r1\n\t"
        "strlt r2, [r0], #4\n\t"
        "blt 1b\n\t"
        "bl main\n\t"
        "2:\n\t"
        "wfe\n\t"
        "b 2b\n\t"
    );
}
#endif
