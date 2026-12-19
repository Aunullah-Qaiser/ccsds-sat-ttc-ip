/**
 * ============================================================================
 * File Name   : z7035_stage3_char_test.c
 * Project     : CCSDS-SAT-TTC-IP (v2.43.1)
 * Target      : Zynq-7035 PS7 ARM Cortex-A9 (ADRV9361-Z7035 + ADRV1CRR-BOB)
 * Description : Stage 3 Single-Board Calibrated Multi-Mode Implementation Loss
 *               & Async RFPLL Characterization Suite:
 *                 Part A: True Asynchronous TX-RX RFPLL Offset Sweep
 *                 Part B: Calibrated Pre-AWGN Signal Power (HIL_PWR_SUM/CNT) +
 *                         Fixed-AWGN (sigma=255) FER Waterfall across 6 modes:
 *                           0. UL BPSK  + NRZ-L + BCH(63,56)
 *                           1. UL BPSK  + NRZ-L + Short-LDPC(128,64)
 *                           2. UL BPSK  + NRZ-M + BCH(63,56)
 *                           3. UL QPSK  + NRZ-L + BCH(63,56)
 *                           4. UL OQPSK + NRZ-L + BCH(63,56)
 *                           5. DL BPSK  + NRZ-L + RS(255,223)
 *                 Part C: Analog AD9361 TX Attenuation Sensitivity Sweep
 * ============================================================================
 */

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include "ccsds_ttc_hal.h"
#include "ad9361_rf_hal.h"

#define GPIO_STRAPS_BASE_ADDR      0x41200000UL
#define EGSE_CSR_BASE_ADDR         0x43C00000UL
#define EGSE_PKT_FIFO_BASE_ADDR    0x43C10000UL
#define FLIGHT_CSR_BASE_ADDR       0x43C20000UL
#define FLIGHT_PKT_FIFO_BASE_ADDR  0x43C30000UL
#define AD9361_BRIDGE_BASE_ADDR    0x43C40000UL

#define XLLF_ISR_OFFSET            0x00000000UL
#define XLLF_TDFR_OFFSET           0x00000008UL
#define XLLF_TDFD_OFFSET           0x00000010UL
#define XLLF_TLR_OFFSET            0x00000014UL
#define XLLF_RDFR_OFFSET           0x00000018UL
#define XLLF_RDFO_OFFSET           0x0000001CUL
#define XLLF_RDFD_OFFSET           0x00000020UL

#define STAGE3_MAILBOX_ADDR        0x01000000UL
#define STAGE3_MAILBOX_MAGIC       0xCC5D3005UL

#define CFO_POINTS                 5U
#define CFO_AB_POINTS              11U
#define CFO_PREAMBLES              3U
#define WATERFALL_MODES            6U
#define WATERFALL_PTS              8U
#define SENS_POINTS                8U

#ifdef ZYNQ_BAREMETAL_NO_BSP
void *memcpy(void *dst, const void *src, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    for (size_t i = 0U; i < n; ++i) { d[i] = s[i]; }
    return dst;
}
void *memset(void *dst, int c, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    for (size_t i = 0U; i < n; ++i) { d[i] = (uint8_t)c; }
    return dst;
}
#endif

typedef struct {
    uint32_t magic;                                    /* 0x000 */
    uint32_t done;                                     /* 0x004 */
    uint32_t phase;                                    /* 0x008 */
    uint32_t progress;                                 /* 0x00C */
    uint32_t squelch_lsb;                              /* 0x010 */
    uint32_t reserved0;                                /* 0x014 */
    uint32_t cfo_hz[CFO_POINTS];                       /* 0x018 */
    uint32_t cfo_pass[CFO_POINTS];                     /* 0x02C */
    uint32_t cfo_sent[CFO_POINTS];                     /* 0x040 */
    uint32_t wf_gain_q8[WATERFALL_PTS];                /* 0x054 */
    uint32_t wf_pwr_sum[WATERFALL_MODES];              /* 0x074 */
    uint32_t wf_pwr_cnt[WATERFALL_MODES];              /* 0x08C */
    uint32_t wf_pass[WATERFALL_MODES][WATERFALL_PTS];  /* 0x0A4 */
    uint32_t wf_sent[WATERFALL_MODES][WATERFALL_PTS];  /* 0x164 */
    uint32_t wf_edac[WATERFALL_MODES][WATERFALL_PTS];  /* 0x224 */
    uint32_t sens_qdb[SENS_POINTS];                    /* 0x2E4 */
    uint32_t sens_pass[SENS_POINTS];                   /* 0x304 */
    uint32_t sens_sent[SENS_POINTS];                   /* 0x324 */
    int32_t  cfo_ab_hz[CFO_AB_POINTS];                 /* 0x344 */
    uint32_t cfo_pre_octets[CFO_PREAMBLES];            /* 0x368 */
    uint32_t cfo_ab_pass[2][CFO_PREAMBLES][CFO_AB_POINTS]; /* 0x374 */
    uint32_t cfo_ab_sent[2][CFO_PREAMBLES][CFO_AB_POINTS]; /* 0x44C */
    uint32_t lock_noise_pass;                          /* 0x524 */
    uint32_t lock_noise_total;                         /* 0x528 */
    uint32_t lock_los_pass;                            /* 0x52C */
    uint32_t lock_los_clcw_on;                         /* 0x530 */
    uint32_t lock_los_clcw_off;                        /* 0x534 */
    uint32_t dopp_scurve_pass;                         /* 0x538 -> shifted */
    uint32_t dopp_scurve_sent;
    uint32_t lock_mon_on;
    uint32_t lock_mon_off;
    uint32_t dl_rs_corr_accum;
    int32_t  cfo_ab_est_q16[CFO_PREAMBLES][CFO_AB_POINTS]; /* 0x5B4: Avg tracked Q16 NCO est (FLL=1) */
} stage3_mailbox_t;

static inline void mmio_wr32(uintptr_t addr, uint32_t val) { *((volatile uint32_t *)addr) = val; }
static inline uint32_t mmio_rd32(uintptr_t addr) { return *((volatile uint32_t *)addr); }

static void flush_mbx(void)
{
    __asm__ volatile ("dsb sy" ::: "memory");
    for (uintptr_t a = STAGE3_MAILBOX_ADDR; a < (STAGE3_MAILBOX_ADDR + sizeof(stage3_mailbox_t) + 64UL); a += 32UL) {
        __asm__ volatile ("mcr p15, 0, %0, c7, c14, 1" :: "r"(a) : "memory");
    }
    __asm__ volatile ("dsb sy" ::: "memory");
}

static void zynq_uart1_init(void)
{
    mmio_wr32(0xF8000008UL, 0x0000DF0DUL);
    mmio_wr32(0xF800012CUL, mmio_rd32(0xF800012CUL) | (3UL << 20U));
    mmio_wr32(0xF8000154UL, 0x00001203UL);
    mmio_wr32(0xF80007C0UL, 0x000012E0UL);
    mmio_wr32(0xF80007C4UL, 0x000012E1UL);
    mmio_wr32(0xE0001000UL, 0x00000114UL);
    mmio_wr32(0xE0001004UL, 0x00000020UL);
    mmio_wr32(0xE0001018UL, 0x0000007CUL);
    mmio_wr32(0xE0001034UL, 0x00000006UL);
}

static void uart_puts(const char *s)
{
    while (*s != '\0') {
        while ((mmio_rd32(0xE000102CUL) & 0x10UL) != 0UL) {}
        mmio_wr32(0xE0001030UL, (uint32_t)(uint8_t)(*s++));
    }
}

static void ad9361_set_tx_lo_offset_hz(const ad9361_rf_dev_t *rf_dev, int32_t offset_hz)
{
    uint64_t abs_hz = (offset_hz < 0) ? (uint64_t)(-(int64_t)offset_hz) : (uint64_t)offset_hz;
    uint32_t abs_frac = (uint32_t)((abs_hz * 10000ULL + 11921ULL) / 23842ULL);
    if (abs_frac > 0x7FFFFFUL) { abs_frac = 0x7FFFFFUL; }
    uint8_t  int_word = (offset_hz < 0 && abs_frac > 0UL) ? 0x6DU : 0x6EU;
    uint32_t frac     = (offset_hz < 0 && abs_frac > 0UL) ? (0x800000UL - abs_frac) : abs_frac;
    ad9361_rf_hal_spi_write(rf_dev, 0x273U, (uint8_t)(frac & 0xFFUL));
    ad9361_rf_hal_spi_write(rf_dev, 0x274U, (uint8_t)((frac >> 8U) & 0xFFUL));
    ad9361_rf_hal_spi_write(rf_dev, 0x275U, (uint8_t)((frac >> 16U) & 0x7FUL));
    ad9361_rf_hal_spi_write(rf_dev, 0x272U, 0x00U);
    ad9361_rf_hal_spi_write(rf_dev, 0x271U, int_word);
    ad9361_rf_hal_delay_us(rf_dev, 1000U);
}

static void arm_burst(const ad9361_rf_dev_t *rf_dev,
                      const ccsds_ttc_dev_t *egse_dev,
                      const ccsds_ttc_dev_t *flight_dev,
                      uint16_t sq_val,
                      uint32_t gpio_straps)
{
    mmio_wr32(GPIO_STRAPS_BASE_ADDR, gpio_straps | (1UL << 6U));
    rf_dev->bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
        ad9361_rf_hal_make_bridge_ctrl(1U, false, true);
    ad9361_rf_hal_delay_us(rf_dev, 2000U);

    rf_dev->bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
        ad9361_rf_hal_make_bridge_ctrl(sq_val, false, true);

    mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR   + XLLF_TDFR_OFFSET, 0x000000A5UL);
    mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR   + XLLF_RDFR_OFFSET, 0x000000A5UL);
    mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR   + XLLF_ISR_OFFSET,  0xFFFFFFFFUL);
    mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TDFR_OFFSET, 0x000000A5UL);
    mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFR_OFFSET, 0x000000A5UL);
    mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_ISR_OFFSET,  0xFFFFFFFFUL);

    ccsds_ttc_hal_clear_error_telemetry(flight_dev, true, true, true, true);
    ccsds_ttc_hal_clear_error_telemetry(egse_dev,   true, true, true, true);
    ad9361_rf_hal_delay_us(rf_dev, 3000U);
    mmio_wr32(GPIO_STRAPS_BASE_ADDR, gpio_straps);
    ad9361_rf_hal_delay_us(rf_dev, 2000U);
}

static bool send_ul_frame(const ad9361_rf_dev_t *rf_dev,
                          const ccsds_ttc_dev_t *egse_dev,
                          const ccsds_ttc_dev_t *flight_dev,
                          uint16_t sq_val,
                          uint32_t gpio_straps,
                          uint32_t *edac_accum)
{
    const uint32_t ul_words[4] = {0x11C0451AUL, 0x4F540900UL, 0x4D435F50UL, 0x21213144UL};
    arm_burst(rf_dev, egse_dev, flight_dev, sq_val, gpio_straps);
    for (int i = 0; i < 4; ++i) { mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_TDFD_OFFSET, ul_words[i]); }
    mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_TLR_OFFSET, 16UL);

    bool ok = false;
    for (uint32_t t = 0U; t < 96U; ++t) {
        ad9361_rf_hal_delay_us(rf_dev, 250U);
        if (mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET) >= 4UL) {
            uint32_t w0 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w1 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w2 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w3 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            if (w0 == ul_words[0] && w1 == ul_words[1] && w2 == ul_words[2] && w3 == ul_words[3]) {
                ok = true;
            }
            break;
        }
    }
    if (edac_accum != NULL) {
        uint32_t ed = ccsds_ttc_hal_reg_read(flight_dev, CCSDS_REG_EDAC_CORR_CNTS);
        *edac_accum += (ed & 0xFFFFUL) + ((ed >> 16U) & 0xFFFFUL);
    }
    return ok;
}

static bool send_dl_frame(const ad9361_rf_dev_t *rf_dev,
                          const ccsds_ttc_dev_t *egse_dev,
                          const ccsds_ttc_dev_t *flight_dev,
                          uint16_t sq_val,
                          uint32_t gpio_straps,
                          uint32_t *edac_accum)
{
    const uint32_t dl_words[4] = {0x01C0450AUL, 0x41530900UL, 0x4C545F54UL, 0x2121314DUL};
    arm_burst(rf_dev, egse_dev, flight_dev, sq_val, gpio_straps);
    for (int i = 0; i < 4; ++i) { mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TDFD_OFFSET, dl_words[i]); }
    mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TLR_OFFSET, 16UL);

    bool ok = false;
    for (uint32_t t = 0U; t < 108U; ++t) {
        ad9361_rf_hal_delay_us(rf_dev, 250U);
        if (mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET) >= 4UL) {
            uint32_t w0 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w1 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w2 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w3 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            if (w0 == dl_words[0] && w1 == dl_words[1] && w2 == dl_words[2] && w3 == dl_words[3]) {
                ok = true;
            }
            break;
        }
    }
    if (edac_accum != NULL) {
        uint32_t ed = ccsds_ttc_hal_reg_read(egse_dev, CCSDS_REG_EDAC_CORR_CNTS);
        *edac_accum += (ed & 0xFFFFUL) + ((ed >> 16U) & 0xFFFFUL);
    }
    return ok;
}

static void resync_vs_via_dl(const ad9361_rf_dev_t *rf_dev,
                             const ccsds_ttc_dev_t *egse_dev,
                             const ccsds_ttc_dev_t *flight_dev,
                             uint16_t sq_val,
                             uint32_t bpsk_gpio,
                             uint8_t dl_quad,
                             uint16_t saved_tx_qdb,
                             uint8_t saved_rx_idx)
{
    uint32_t saved_hil = rf_dev->bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U];
    rf_dev->bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U] = 0x00000000UL;
    ad9361_rf_hal_set_tx_atten_qdb(rf_dev, 40U);
    ad9361_rf_hal_set_rx_mgc_gain(rf_dev, saved_rx_idx);
    ad9361_rf_hal_set_phase_and_framing(rf_dev, dl_quad, 0xCCU, 0x00U, rf_dev->single_cable_ch_swap);
    for (uint8_t r = 0U; r < 3U; ++r) {
        if (send_dl_frame(rf_dev, egse_dev, flight_dev, sq_val, bpsk_gpio, NULL)) { break; }
    }
    ad9361_rf_hal_set_tx_atten_qdb(rf_dev, saved_tx_qdb);
    ad9361_rf_hal_set_rx_mgc_gain(rf_dev, saved_rx_idx);
    rf_dev->bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U] = saved_hil;
}


static void arm_burst_digital_hil(const ad9361_rf_dev_t *rf_dev,
                                  const ccsds_ttc_dev_t *egse_dev,
                                  const ccsds_ttc_dev_t *flight_dev,
                                  uint32_t gpio_straps,
                                  uint32_t restore_fade,
                                  uint32_t restore_ctrl)
{
    mmio_wr32(GPIO_STRAPS_BASE_ADDR, gpio_straps | (1UL << 6U));
    /* Assert BypassFlush (bit 20) with hil_en=1, hil_rf_bypass=1, hil_dl_en=1 so rx_iq_valid_out=1 clocks modem reset */
    rf_dev->bridge_base[AD9361_BRIDGE_REG_HIL_FADE >> 2U] = (1UL << 20U) | 0x00000100UL;
    rf_dev->bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U] = 0x00000007UL;
    ad9361_rf_hal_delay_us(rf_dev, 1000U);

    mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR   + XLLF_TDFR_OFFSET, 0x000000A5UL);
    mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR   + XLLF_RDFR_OFFSET, 0x000000A5UL);
    mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR   + XLLF_ISR_OFFSET,  0xFFFFFFFFUL);
    mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TDFR_OFFSET, 0x000000A5UL);
    mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFR_OFFSET, 0x000000A5UL);
    mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_ISR_OFFSET,  0xFFFFFFFFUL);

    ccsds_ttc_hal_clear_error_telemetry(flight_dev, true, true, true, true);
    ccsds_ttc_hal_clear_error_telemetry(egse_dev,   true, true, true, true);
    /* Deassert BypassFlush and pn_ranging_en_cfg cleanly, then restore active HIL channel */
    rf_dev->bridge_base[AD9361_BRIDGE_REG_HIL_FADE >> 2U] = restore_fade;
    rf_dev->bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U] = restore_ctrl;
    ad9361_rf_hal_delay_us(rf_dev, 200U);
    mmio_wr32(GPIO_STRAPS_BASE_ADDR, gpio_straps);
    ad9361_rf_hal_delay_us(rf_dev, 200U);
}

static bool send_ul_frame_hil(const ad9361_rf_dev_t *rf_dev,
                              const ccsds_ttc_dev_t *egse_dev,
                              const ccsds_ttc_dev_t *flight_dev,
                              uint32_t gpio_straps,
                              uint32_t hil_fade,
                              uint32_t hil_ctrl,
                              uint32_t *edac_accum)
{
    const uint32_t ul_words[4] = {0x11C0451AUL, 0x4F540900UL, 0x4D435F50UL, 0x21213144UL};
    arm_burst_digital_hil(rf_dev, egse_dev, flight_dev, gpio_straps, hil_fade, hil_ctrl);
    for (int i = 0; i < 4; ++i) { mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_TDFD_OFFSET, ul_words[i]); }
    mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_TLR_OFFSET, 16UL);

    bool ok = false;
    for (uint32_t t = 0U; t < 40U; ++t) {
        ad9361_rf_hal_delay_us(rf_dev, 250U);
        if (mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET) >= 4UL) {
            uint32_t w0 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w1 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w2 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w3 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            if (w0 == ul_words[0] && w1 == ul_words[1] && w2 == ul_words[2] && w3 == ul_words[3]) { ok = true; }
            break;
        }
    }
    if (edac_accum != NULL) {
        uint32_t ed = ccsds_ttc_hal_reg_read(flight_dev, CCSDS_REG_EDAC_CORR_CNTS);
        *edac_accum += (ed & 0xFFFFUL) + ((ed >> 16U) & 0xFFFFUL);
    }
    return ok;
}

static bool send_dl_frame_hil(const ad9361_rf_dev_t *rf_dev,
                              const ccsds_ttc_dev_t *egse_dev,
                              const ccsds_ttc_dev_t *flight_dev,
                              uint32_t gpio_straps,
                              uint32_t hil_fade,
                              uint32_t hil_ctrl,
                              uint32_t *edac_accum)
{
    const uint32_t dl_words[4] = {0x01C0450AUL, 0x41530900UL, 0x4C545F54UL, 0x2121314DUL};
    arm_burst_digital_hil(rf_dev, egse_dev, flight_dev, gpio_straps, hil_fade, hil_ctrl);
    for (int i = 0; i < 4; ++i) { mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TDFD_OFFSET, dl_words[i]); }
    mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TLR_OFFSET, 16UL);

    bool ok = false;
    for (uint32_t t = 0U; t < 48U; ++t) {
        ad9361_rf_hal_delay_us(rf_dev, 250U);
        if (mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET) >= 4UL) {
            uint32_t w0 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w1 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w2 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w3 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            if (w0 == dl_words[0] && w1 == dl_words[1] && w2 == dl_words[2] && w3 == dl_words[3]) { ok = true; }
            break;
        }
    }
    if (edac_accum != NULL) {
        uint32_t ed = ccsds_ttc_hal_reg_read(egse_dev, CCSDS_REG_EDAC_CORR_CNTS);
        *edac_accum += (ed & 0xFFFFUL) + ((ed >> 16U) & 0xFFFFUL);
    }
    return ok;
}

static void pulse_hil_soft_rst(const ad9361_rf_dev_t *rf_dev)
{
    rf_dev->bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U] = (1UL << 31U);
    ad9361_rf_hal_delay_us(rf_dev, 200U);
    rf_dev->bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U] = 0x00000000UL;
    ad9361_rf_hal_delay_us(rf_dev, 200U);
}

int main(void)
{
    volatile stage3_mailbox_t *mbx = (volatile stage3_mailbox_t *)STAGE3_MAILBOX_ADDR;
    memset((void *)mbx, 0, sizeof(stage3_mailbox_t));
    mbx->magic = STAGE3_MAILBOX_MAGIC;
    flush_mbx();

    zynq_uart1_init();
    uart_puts("\r\n[STAGE3] Calibrated Multi-Mode Implementation Loss & Async CFO Suite\r\n");

    ccsds_ttc_dev_t egse_dev, flight_dev;
    ad9361_rf_dev_t rf_dev;
    if (ccsds_ttc_hal_init(&egse_dev,   (volatile uint32_t *)EGSE_CSR_BASE_ADDR)   != CCSDS_HAL_OK ||
        ccsds_ttc_hal_init(&flight_dev, (volatile uint32_t *)FLIGHT_CSR_BASE_ADDR) != CCSDS_HAL_OK ||
        ad9361_rf_hal_init(&rf_dev,     (volatile uint32_t *)AD9361_BRIDGE_BASE_ADDR,
                                        (volatile uint32_t *)GPIO_STRAPS_BASE_ADDR) != AD9361_HAL_OK ||
        ad9361_rf_hal_configure_sband_2200mhz(&rf_dev) != AD9361_HAL_OK) {
        mbx->done = 2UL;
        flush_mbx();
        while (1) {}
    }

    ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_CTRL_SCID_PROTO,    0x31300155UL);
    ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_CTRL_SCID_PROTO,    0x31300155UL);
    ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_CTRL_USLP_RS_CFG,   0x2C314255UL);
    ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_CTRL_USLP_RS_CFG,   0x2C314255UL);
    ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_CTRL_COP1_TFDF_CFG, 0x01001010UL);
    ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_CTRL_COP1_TFDF_CFG, 0x01001010UL);
    ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_PREAMBLE_CFG,       0x00001010UL);
    ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_PREAMBLE_CFG,       0x00001010UL);
    ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_RX_FREQ_INIT_CFG,   0x00000000UL);
    ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_RX_FREQ_INIT_CFG,   0x00000000UL);

    uint8_t  lin_rx = 0x24U;
    ad9361_rf_hal_set_tx_atten_qdb(&rf_dev, 40U);
    ad9361_rf_hal_set_rx_mgc_gain(&rf_dev, lin_rx);
    uint16_t sq     = ad9361_rf_hal_find_quiet_squelch(&rf_dev, 60U);
    rf_dev.active_squelch_lsb = sq;
    mbx->squelch_lsb = sq;
    uint32_t bpsk_gpio = (1UL << 2U) | (2UL << 13U);

    /* Auto-detect single-cable mode (J2 TX1A -> J1 RX1A) with pn_ranging_en=1 so V(R) stays 0 */
    {
        const uint32_t calib_gpio = (1UL << 2U) | (1UL << 6U) | (1UL << 7U) | (1UL << 13U);
        const uint32_t probe_w[4] = {0x55555555UL, 0x55555555UL, 0x55555555UL, 0x55555555UL};
        mmio_wr32(GPIO_STRAPS_BASE_ADDR, calib_gpio);
        ad9361_rf_hal_spi_write(&rf_dev, 0x010U, 0xCCU);
        ad9361_rf_hal_spi_write(&rf_dev, 0x011U, 0x00U);
        rf_dev.bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
            ad9361_rf_hal_make_bridge_ctrl(sq, false, true);
        ad9361_rf_hal_delay_us(&rf_dev, 5000U);
        for (int i = 0; i < 4; ++i) {
            mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR   + 0x10UL, probe_w[i]);
            mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + 0x10UL, probe_w[i]);
        }
        mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR   + 0x14UL, 16UL);
        mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + 0x14UL, 16UL);
        ad9361_rf_hal_delay_us(&rf_dev, 25000U);
        uint32_t ch1_rx = rf_dev.bridge_base[AD9361_BRIDGE_REG_CH1_RX_CNT >> 2U];
        uint32_t ch2_rx = rf_dev.bridge_base[AD9361_BRIDGE_REG_CH2_RX_CNT >> 2U];
        rf_dev.single_cable_ch_swap = (ch2_rx < 50UL && ch1_rx > 0UL);
        mmio_wr32(GPIO_STRAPS_BASE_ADDR, bpsk_gpio);
    }

    /* Find working DL and UL BPSK quadrants */
    uint8_t best_dl_q = 0U, best_ul_q = 0U;
    for (uint8_t q = 0U; q < 4U; ++q) {
        ad9361_rf_hal_set_phase_and_framing(&rf_dev, q, 0xCCU, 0x00U, rf_dev.single_cable_ch_swap);
        if (send_dl_frame(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, NULL)) { best_dl_q = q; break; }
    }
    for (uint8_t q = 0U; q < 4U; ++q) {
        ad9361_rf_hal_set_phase_and_framing(&rf_dev, q, 0xCCU, 0x00U, false);
        bool ok = send_ul_frame(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, NULL);
        resync_vs_via_dl(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, best_dl_q, 40U, lin_rx);
        if (ok) { best_ul_q = q; break; }
    }
    ad9361_rf_hal_set_phase_and_framing(&rf_dev, best_ul_q, 0xCCU, 0x00U, false);

    /* PART A: Async TX-RX RFPLL Symmetric +-CFO A/B Sweep (FLL=0 vs FLL=1, 16/32/64B preambles) */
    mbx->phase = 1UL;
    const int32_t  cfo_ab_list[CFO_AB_POINTS] = {-150000, -120000, -90000, -60000, -40000, 0, 40000, 60000, 90000, 120000, 150000};
    const uint32_t pre_list[CFO_PREAMBLES]    = {16UL, 32UL, 64UL};
    for (uint32_t i = 0U; i < CFO_AB_POINTS; ++i) { mbx->cfo_ab_hz[i] = cfo_ab_list[i]; }
    for (uint32_t p = 0U; p < CFO_PREAMBLES; ++p) { mbx->cfo_pre_octets[p] = pre_list[p]; }
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U] = 0x00000000UL;
    uint32_t a_step = 0UL;
    for (uint32_t fll_en = 0U; fll_en < 2U; ++fll_en) {
        uint32_t uslp_cfg = fll_en ? 0x2C314255UL : 0x0C314255UL;
        ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_CTRL_USLP_RS_CFG, uslp_cfg);
        ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_CTRL_USLP_RS_CFG, uslp_cfg);
        for (uint32_t p = 0U; p < CFO_PREAMBLES; ++p) {
            uint32_t pre_cfg = (pre_list[p] << 8U) | pre_list[p];
            ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_PREAMBLE_CFG, pre_cfg);
            ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_PREAMBLE_CFG, pre_cfg);
            for (uint32_t i = 0U; i < CFO_AB_POINTS; ++i) {
                mbx->progress = ++a_step;
                flush_mbx();
                ad9361_set_tx_lo_offset_hz(&rf_dev, cfo_ab_list[i]);
                uint32_t pass = 0UL;
                int32_t  est_sum = 0;
                for (uint32_t f = 0U; f < 20U; ++f) {
                    if (send_ul_frame(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, NULL)) {
                        pass++;
                        if (fll_en == 1U) {
                            int16_t fq16 = (int16_t)(ccsds_ttc_hal_reg_read(&flight_dev, CCSDS_REG_RX_FREQ_EST_MON) & 0xFFFFUL);
                            est_sum += (int32_t)fq16;
                        }
                    }
                    ad9361_set_tx_lo_offset_hz(&rf_dev, 0);
                    resync_vs_via_dl(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, best_dl_q, 40U, lin_rx);
                    ad9361_rf_hal_set_phase_and_framing(&rf_dev, best_ul_q, 0xCCU, 0x00U, false);
                    ad9361_set_tx_lo_offset_hz(&rf_dev, cfo_ab_list[i]);
                }
                mbx->cfo_ab_pass[fll_en][p][i] = pass;
                mbx->cfo_ab_sent[fll_en][p][i] = 20UL;
                if (fll_en == 1U) {
                    mbx->cfo_ab_est_q16[p][i] = (pass > 0UL) ? (est_sum / (int32_t)pass) : 0;
                }
                if (fll_en == 1U && p == 0U && i >= 5U && (i - 5U) < CFO_POINTS) {
                    uint32_t li = i - 5U;
                    mbx->cfo_hz[li]   = (uint32_t)cfo_ab_list[i];
                    mbx->cfo_pass[li] = pass;
                    mbx->cfo_sent[li] = 20UL;
                }
            }
        }
    }
    ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_CTRL_USLP_RS_CFG, 0x2C314255UL);
    ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_CTRL_USLP_RS_CFG, 0x2C314255UL);
    ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_PREAMBLE_CFG,     0x00001010UL);
    ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_PREAMBLE_CFG,     0x00001010UL);
    ad9361_set_tx_lo_offset_hz(&rf_dev, 0);

    /* PART B: Calibrated 6-Mode Pure-Digital PL HIL (Unclipped 12b Baseband + BypassFlush) FER Waterfalls */
    mbx->phase = 2UL;
    /* At unclipped BPSK RMS=1008 LSB (Es/N0=19.7 dB @ gain=256, sigma=255), gains 110..24 sweep 12.4 dB down to -0.8 dB! */
    const uint32_t b_gains[WATERFALL_PTS] = {110UL, 88UL, 72UL, 58UL, 48UL, 38UL, 30UL, 24UL};
    /* At unclipped QPSK RMS=1423 LSB (Eb/N0=20.2 dB @ gain=256, sigma=255), gains 110..24 sweep 12.8 dB down to -0.4 dB! */
    const uint32_t wf_frames = 200UL;
    const uint32_t mode_gpio[WATERFALL_MODES] = {
        (1UL << 2U) | (2UL << 13U),                               /* 0: UL BPSK  + NRZ-L + BCH(63,56) */
        (3UL << 2U) | (2UL << 13U),                               /* 1: UL BPSK  + NRZ-L + Short-LDPC(128,64) */
        (1UL << 2U) | (1UL << 11U) | (2UL << 13U),                /* 2: UL BPSK  + NRZ-M + BCH(63,56) */
        (1UL << 2U) | (1UL << 9U)  | (2UL << 13U),                /* 3: UL QPSK  + NRZ-L + BCH(63,56) */
        (1UL << 2U) | (2UL << 9U)  | (2UL << 13U),                /* 4: UL OQPSK + NRZ-L + BCH(63,56) */
        (1UL << 2U) | (2UL << 13U)                                /* 5: DL BPSK  + NRZ-L + RS(255,223)+Viterbi */
    };
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_DOPPLER >> 2U] = 0x00000000UL;

    for (uint32_t m = 0U; m < WATERFALL_MODES; ++m) {
        bool is_dl = (m == 5U);
        uint32_t ideal_ctrl = is_dl ? 0x00000007UL : 0x00000003UL;
        uint32_t awgn_ctrl  = (255UL << 12U) | (2UL << 3U) | ideal_ctrl;

        /* Step 1: Measure exact unclipped active-burst RMS signal power over 3 clean bursts */
        pulse_hil_soft_rst(&rf_dev);
        for (uint32_t k = 0U; k < 3U; ++k) {
            if (is_dl) {
                (void)send_dl_frame_hil(&rf_dev, &egse_dev, &flight_dev, mode_gpio[m], 0x00000100UL, ideal_ctrl, NULL);
            } else {
                (void)send_ul_frame_hil(&rf_dev, &egse_dev, &flight_dev, mode_gpio[m], 0x00000100UL, ideal_ctrl, NULL);
                (void)send_dl_frame_hil(&rf_dev, &egse_dev, &flight_dev, bpsk_gpio, 0x00000100UL, 0x00000007UL, NULL);
            }
        }
        mbx->wf_pwr_sum[m] = rf_dev.bridge_base[(is_dl ? AD9361_BRIDGE_REG_HIL_DL_PWR_SUM : AD9361_BRIDGE_REG_HIL_UL_PWR_SUM) >> 2U];
        mbx->wf_pwr_cnt[m] = rf_dev.bridge_base[(is_dl ? AD9361_BRIDGE_REG_HIL_DL_PWR_CNT : AD9361_BRIDGE_REG_HIL_UL_PWR_CNT) >> 2U];

        /* Step 2: Sweep Q1.8 gain (110..24) at fixed AWGN sigma=255 (50 frames/pt -> resolves FER to 0.02) */
        for (uint32_t si = 0U; si < WATERFALL_PTS; ++si) {
            uint32_t g_val = b_gains[si];
            mbx->progress = m * WATERFALL_PTS + si + 1UL;
            flush_mbx();
            uint32_t pass = 0UL, edac = 0UL;
            for (uint32_t f = 0U; f < wf_frames; ++f) {
                if (is_dl) {
                    if (send_dl_frame_hil(&rf_dev, &egse_dev, &flight_dev, mode_gpio[m], g_val, awgn_ctrl, &edac)) { pass++; }
                } else {
                    if (send_ul_frame_hil(&rf_dev, &egse_dev, &flight_dev, mode_gpio[m], g_val, awgn_ctrl, &edac)) { pass++; }
                    (void)send_dl_frame_hil(&rf_dev, &egse_dev, &flight_dev, bpsk_gpio, 0x00000100UL, 0x00000007UL, NULL);
                }
            }
            mbx->wf_gain_q8[si] = g_val;
            mbx->wf_pass[m][si] = pass;
            mbx->wf_sent[m][si] = wf_frames;
            mbx->wf_edac[m][si] = edac;
        }
        if (is_dl) {
            mbx->dl_rs_corr_accum = ccsds_ttc_hal_reg_read(&egse_dev, CCSDS_REG_RS_EDAC_MON) & 0xFFFFUL;
        }
    }
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U] = 0x00000000UL;
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_FADE >> 2U] = 0x00000100UL;

    /* PART C: Analog AD9361 TX Attenuation Sensitivity Sweep */
    mbx->phase = 3UL;
    ad9361_rf_hal_set_rx_mgc_gain(&rf_dev, lin_rx);
    ad9361_rf_hal_set_phase_and_framing(&rf_dev, best_ul_q, 0xCCU, 0x00U, false);
    const uint32_t qdb_list[SENS_POINTS] = {120UL, 180UL, 220UL, 260UL, 288UL, 312UL, 336UL, 356UL};
    for (uint32_t i = 0U; i < SENS_POINTS; ++i) {
        mbx->progress = i + 1UL;
        flush_mbx();
        ad9361_rf_hal_set_tx_atten_qdb(&rf_dev, (uint16_t)qdb_list[i]);
        ad9361_rf_hal_delay_us(&rf_dev, 2000U);
        uint32_t pass = 0UL;
        for (uint32_t f = 0U; f < 20U; ++f) {
            if (send_ul_frame(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, NULL)) { pass++; }
            resync_vs_via_dl(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, best_dl_q, (uint16_t)qdb_list[i], lin_rx);
            ad9361_rf_hal_set_phase_and_framing(&rf_dev, best_ul_q, 0xCCU, 0x00U, false);
        }
        mbx->sens_qdb[i] = qdb_list[i]; mbx->sens_pass[i] = pass; mbx->sens_sent[i] = 20UL;
    }

    /* PART D: Lock Detector Negative/LOS Rejection & Continuous S-Curve Doppler */
    mbx->phase = 4UL;
    mbx->progress = 1UL;
    flush_mbx();
    pulse_hil_soft_rst(&rf_dev);
    /* D1: Noise-only AWGN rejection (Fade_Gain_Q8 = 0, sigma = 255) */
    uint32_t awgn_only_ctrl = (255UL << 12U) | (2UL << 3U) | 0x00000003UL;
    uint32_t noise_ok = 0UL;
    for (uint32_t k = 0U; k < 20U; ++k) {
        mbx->progress = 10UL + k;
        flush_mbx();
        arm_burst_digital_hil(&rf_dev, &egse_dev, &flight_dev, bpsk_gpio, (1UL << 20U), awgn_only_ctrl);
        ad9361_rf_hal_delay_us(&rf_dev, 2000U);
        uint32_t clcw_raw = ccsds_ttc_hal_reg_read(&flight_dev, CCSDS_REG_LATEST_CLCW_MON);
        uint32_t mon_raw  = ccsds_ttc_hal_reg_read(&flight_dev, CCSDS_REG_RS_EDAC_MON);
        bool clcw_unlocked = ((clcw_raw & (3UL << 14U)) == (3UL << 14U));
        bool mon_unlocked  = ((mon_raw  & (3UL << 16U)) == 0UL);
        if (clcw_unlocked && mon_unlocked) { noise_ok++; }
    }
    mbx->lock_noise_pass  = noise_ok;
    mbx->lock_noise_total = 20UL;

    /* D2: Clean Lock -> Loss-of-Signal (LOS) De-Assert */
    mbx->progress = 2UL;
    flush_mbx();
    resync_vs_via_dl(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, best_dl_q, 40U, lin_rx);
    ad9361_rf_hal_set_phase_and_framing(&rf_dev, best_ul_q, 0xCCU, 0x00U, false);
    bool clean_ok = send_ul_frame_hil(&rf_dev, &egse_dev, &flight_dev, bpsk_gpio, 0x00000100UL, 0x00000003UL, NULL);
    uint32_t clcw_on = ccsds_ttc_hal_reg_read(&flight_dev, CCSDS_REG_LATEST_CLCW_MON);
    mbx->lock_mon_on = ccsds_ttc_hal_reg_read(&flight_dev, CCSDS_REG_RS_EDAC_MON);
    /* True live LOS without resetting modem: stream Fade_Gain_Q8=0 + AWGN (BypassFlush=1) */
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_FADE >> 2U] = (1UL << 20U);
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_CTRL >> 2U] = awgn_only_ctrl;
    ad9361_rf_hal_delay_us(&rf_dev, 3000U);
    uint32_t clcw_off = ccsds_ttc_hal_reg_read(&flight_dev, CCSDS_REG_LATEST_CLCW_MON);
    mbx->lock_mon_off = ccsds_ttc_hal_reg_read(&flight_dev, CCSDS_REG_RS_EDAC_MON);
    bool on_locked   = ((clcw_on  & (3UL << 14U)) == 0UL);
    bool off_cleared = ((clcw_off & (3UL << 14U)) == (3UL << 14U));
    mbx->lock_los_clcw_on  = clcw_on;
    mbx->lock_los_clcw_off = clcw_off;
    mbx->lock_los_pass     = (clean_ok && on_locked && off_cleared) ? 1UL : 0UL;

    /* D3: Continuous S-Curve Orbital Doppler Ramp (InitStep=-400, Rate=+8, RampDiv=64, FLL=1) */
    mbx->progress = 3UL;
    flush_mbx();
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_DOPPLER >> 2U] = ((8UL & 0xFFUL) << 12U) | ((uint32_t)(-400) & 0xFFFUL);
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_RAMPDIV >> 2U] = 64UL;
    uint32_t dopp_ctrl = (1UL << 5U) | 0x00000003UL;
    uint32_t dopp_pass = 0UL;
    for (uint32_t f = 0U; f < 20U; ++f) {
        if (send_ul_frame_hil(&rf_dev, &egse_dev, &flight_dev, bpsk_gpio, 0x00000100UL, dopp_ctrl, NULL)) { dopp_pass++; }
        (void)send_dl_frame_hil(&rf_dev, &egse_dev, &flight_dev, bpsk_gpio, 0x00000100UL, 0x00000007UL, NULL);
    }
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_DOPPLER >> 2U] = 0x00000000UL;
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_CTRL    >> 2U] = 0x00000000UL;
    mbx->dopp_scurve_pass = dopp_pass;
    mbx->dopp_scurve_sent = 20UL;
    flush_mbx();

    mbx->done = 1UL;
    flush_mbx();
    uart_puts("[STAGE3] Complete!\r\n");
    while (1) { __asm__ volatile ("wfi"); }
    return 0;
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
