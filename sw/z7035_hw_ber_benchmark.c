/**
 * ============================================================================
 * File Name   : z7035_hw_ber_benchmark.c
 * Project     : CCSDS-SAT-TTC-IP (v2.43.16)
 * Target      : Zynq-7035 PS7 ARM Cortex-A9 (ADRV9361-Z7035 + ADRV1CRR-BOB)
 * Description : Automated Zynq-7035 + AD9361 Hardware Waterfall Benchmark Suite
 *               Reuses the existing Stage 2/3 bitstream (zero FPGA recompile):
 *                 Part 1: Calibrated PL HIL Silicon FER Waterfalls (9 Modes x 12 Eb/N0 pts)
 *                   0. HW_UL_BPSK_NRZL_BCH      (UL BPSK  + NRZ-L   + BCH(63,56))
 *                   1. HW_UL_BPSK_NRZL_LDPC     (UL BPSK  + NRZ-L   + Short-LDPC(128,64))
 *                   2. HW_UL_BPSK_NRZM_LDPC     (UL BPSK  + NRZ-M   + Short-LDPC(128,64))
 *                   3. HW_UL_BPSK_BIPHIL_BCH    (UL BPSK  + Bi-Phi-L+ BCH(63,56))
 *                   4. HW_UL_QPSK_NRZL_BCH      (UL QPSK  + NRZ-L   + BCH(63,56))
 *                   5. HW_UL_OQPSK_NRZL_BCH     (UL OQPSK + NRZ-L   + BCH(63,56))
 *                   6. HW_UL_PCMPM_NRZL_BCH     (UL PCM/PM+ NRZ-L   + BCH(63,56))
 *                   7. HW_DL_BPSK_NRZL_RS_CONV  (DL BPSK  + NRZ-L   + RS(255,223)+Conv)
 *                   8. HW_UL_BPSK_CFO4PCT_BCH   (UL BPSK  + NRZ-L   + BCH + Static +3.91% CFO)
 *                 Part 2: Real 2.2 GHz Cabled AD9361 RF Loopback Waterfalls (3 Modes x 12 TX Atten pts)
 *                   0. HW_RF_AD9361_BPSK_BCH
 *                   1. HW_RF_AD9361_BPSK_LDPC
 *                   2. HW_RF_AD9361_QPSK_BCH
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

#define HW_BENCH_MAILBOX_ADDR      0x01000000UL
#define HW_BENCH_MAILBOX_MAGIC     0xCC5DB001UL

#define HIL_MODES                  9U
#define HIL_PTS                    12U
#define RF_MODES                   3U
#define RF_PTS                     12U

#ifdef HW_BENCH_SMOKE
#define HIL_FRAMES_PER_PT          20UL
#define RF_FRAMES_PER_PT           10UL
#define IS_SMOKE_BUILD             1UL
#else
#define HIL_FRAMES_PER_PT          400UL
#define RF_FRAMES_PER_PT           100UL
#define IS_SMOKE_BUILD             0UL
#endif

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

/* Exact 32-bit word-aligned DDR mailbox layout read by run_z7035_hw_ber_ps7.tcl */
typedef struct {
    uint32_t magic;                             /* 0x000: 0xCC5DB001 */
    uint32_t done;                              /* 0x004: 0=running, 1=done, 2=init_err */
    uint32_t phase;                             /* 0x008: 1=HIL, 2=AD9361_RF */
    uint32_t progress;                          /* 0x00C: completed points */
    uint32_t total_steps;                       /* 0x010: total points (144) */
    uint32_t is_smoke;                          /* 0x014: 1 if compiled with -DHW_BENCH_SMOKE */
    uint32_t squelch_lsb;                       /* 0x018: quiet squelch threshold */
    uint32_t rf_best_ul_q;                      /* 0x01C: calibrated UL quadrant */
    uint32_t rf_best_dl_q;                      /* 0x020: calibrated DL quadrant */
    uint32_t hil_modes_cnt;                     /* 0x024: 9 */
    uint32_t hil_pts_cnt;                       /* 0x028: 12 */
    uint32_t rf_modes_cnt;                      /* 0x02C: 3 */
    uint32_t rf_pts_cnt;                        /* 0x030: 12 */
    uint32_t reserved0;                         /* 0x034 */
    /* Part 1: PL HIL Calibrated Silicon Waterfalls */
    uint32_t hil_gain_q8[HIL_PTS];              /* 0x038 (12 words = 48 B) */
    uint32_t hil_pwr_sum[HIL_MODES];            /* 0x068 (9 words  = 36 B) */
    uint32_t hil_pwr_cnt[HIL_MODES];            /* 0x08C (9 words  = 36 B) */
    uint32_t hil_pass[HIL_MODES][HIL_PTS];      /* 0x0B0 (108 words = 432 B) */
    uint32_t hil_sent[HIL_MODES][HIL_PTS];      /* 0x260 (108 words = 432 B) */
    uint32_t hil_edac[HIL_MODES][HIL_PTS];      /* 0x410 (108 words = 432 B) */
    uint32_t hil_bit_errs[HIL_MODES][HIL_PTS];  /* 0x5C0 (108 words = 432 B) */
    /* Part 2: Real 2.2 GHz Cabled AD9361 RF Loopback Waterfalls */
    uint32_t rf_qdb[RF_PTS];                    /* 0x770 (12 words = 48 B) */
    uint32_t rf_pass[RF_MODES][RF_PTS];         /* 0x7A0 (36 words = 144 B) */
    uint32_t rf_sent[RF_MODES][RF_PTS];         /* 0x830 (36 words = 144 B) */
    uint32_t rf_edac[RF_MODES][RF_PTS];         /* 0x8C0 (36 words = 144 B) */
} hw_bench_mailbox_t;                           /* Total: 0x950 bytes (2384 B) */

static inline void mmio_wr32(uintptr_t addr, uint32_t val) { *((volatile uint32_t *)addr) = val; }
static inline uint32_t mmio_rd32(uintptr_t addr) { return *((volatile uint32_t *)addr); }

static uint32_t popcount32(uint32_t v)
{
    uint32_t c = 0UL;
    while (v != 0UL) {
        v &= (v - 1UL);
        c++;
    }
    return c;
}

static void flush_mbx(void)
{
    __asm__ volatile ("dsb sy" ::: "memory");
    for (uintptr_t a = HW_BENCH_MAILBOX_ADDR; a < (HW_BENCH_MAILBOX_ADDR + sizeof(hw_bench_mailbox_t) + 64UL); a += 32UL) {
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

static void arm_burst_rf(const ad9361_rf_dev_t *rf_dev,
                         const ccsds_ttc_dev_t *egse_dev,
                         const ccsds_ttc_dev_t *flight_dev,
                         uint16_t sq_val,
                         uint32_t gpio_straps)
{
    mmio_wr32(GPIO_STRAPS_BASE_ADDR, gpio_straps | (1UL << 6U));
    rf_dev->bridge_base[AD9361_BRIDGE_REG_CTRL >> 2U] =
        ad9361_rf_hal_make_bridge_ctrl(1U, false, true);
    ad9361_rf_hal_delay_us(rf_dev, 1500U);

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
    ad9361_rf_hal_delay_us(rf_dev, 2000U);
    mmio_wr32(GPIO_STRAPS_BASE_ADDR, gpio_straps);
    ad9361_rf_hal_delay_us(rf_dev, 1500U);
}

static bool send_ul_frame_rf(const ad9361_rf_dev_t *rf_dev,
                             const ccsds_ttc_dev_t *egse_dev,
                             const ccsds_ttc_dev_t *flight_dev,
                             uint16_t sq_val,
                             uint32_t gpio_straps,
                             uint32_t *edac_accum)
{
    const uint32_t ul_words[4] = {0x11C0451AUL, 0x4F540900UL, 0x4D435F50UL, 0x21213144UL};
    arm_burst_rf(rf_dev, egse_dev, flight_dev, sq_val, gpio_straps);
    for (int i = 0; i < 4; ++i) { mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_TDFD_OFFSET, ul_words[i]); }
    mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_TLR_OFFSET, 16UL);

    bool ok = false;
    for (uint32_t t = 0U; t < 80U; ++t) {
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

static bool send_dl_frame_rf(const ad9361_rf_dev_t *rf_dev,
                             const ccsds_ttc_dev_t *egse_dev,
                             const ccsds_ttc_dev_t *flight_dev,
                             uint16_t sq_val,
                             uint32_t gpio_straps)
{
    const uint32_t dl_words[4] = {0x01C0450AUL, 0x41530900UL, 0x4C545F54UL, 0x2121314DUL};
    arm_burst_rf(rf_dev, egse_dev, flight_dev, sq_val, gpio_straps);
    for (int i = 0; i < 4; ++i) { mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TDFD_OFFSET, dl_words[i]); }
    mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TLR_OFFSET, 16UL);

    bool ok = false;
    for (uint32_t t = 0U; t < 96U; ++t) {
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
    ad9361_rf_hal_set_tx_atten_qdb(rf_dev, 120U);
    ad9361_rf_hal_set_rx_mgc_gain(rf_dev, saved_rx_idx);
    ad9361_rf_hal_set_phase_and_framing(rf_dev, dl_quad, 0xCCU, 0x00U, rf_dev->single_cable_ch_swap);
    for (uint8_t r = 0U; r < 3U; ++r) {
        if (send_dl_frame_rf(rf_dev, egse_dev, flight_dev, sq_val, bpsk_gpio)) { break; }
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
                              uint32_t *edac_accum,
                              uint32_t *bit_err_accum)
{
    const uint32_t ul_words[4] = {0x11C0451AUL, 0x4F540900UL, 0x4D435F50UL, 0x21213144UL};
    arm_burst_digital_hil(rf_dev, egse_dev, flight_dev, gpio_straps, hil_fade, hil_ctrl);
    for (int i = 0; i < 4; ++i) { mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_TDFD_OFFSET, ul_words[i]); }
    mmio_wr32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_TLR_OFFSET, 16UL);

    bool ok = false;
    bool got_frame = false;
    for (uint32_t t = 0U; t < 40U; ++t) {
        ad9361_rf_hal_delay_us(rf_dev, 250U);
        if (mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET) >= 4UL) {
            got_frame = true;
            uint32_t w0 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w1 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w2 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w3 = mmio_rd32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t berr = popcount32(w0 ^ ul_words[0]) + popcount32(w1 ^ ul_words[1]) +
                            popcount32(w2 ^ ul_words[2]) + popcount32(w3 ^ ul_words[3]);
            if (berr == 0UL) { ok = true; }
            if (bit_err_accum != NULL) { *bit_err_accum += berr; }
            break;
        }
    }
    if (!got_frame && bit_err_accum != NULL) {
        /* Frame dropped by ASM/FEC/CRC: count half payload bits (64 of 128) as worst-case burst */
        *bit_err_accum += 64UL;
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
                              uint32_t *edac_accum,
                              uint32_t *bit_err_accum)
{
    const uint32_t dl_words[4] = {0x01C0450AUL, 0x41530900UL, 0x4C545F54UL, 0x2121314DUL};
    arm_burst_digital_hil(rf_dev, egse_dev, flight_dev, gpio_straps, hil_fade, hil_ctrl);
    uint32_t rs_before = (edac_accum != NULL) ? (ccsds_ttc_hal_reg_read(egse_dev, CCSDS_REG_RS_EDAC_MON) & 0xFFFFUL) : 0UL;
    for (int i = 0; i < 4; ++i) { mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TDFD_OFFSET, dl_words[i]); }
    mmio_wr32(FLIGHT_PKT_FIFO_BASE_ADDR + XLLF_TLR_OFFSET, 16UL);

    bool ok = false;
    bool got_frame = false;
    for (uint32_t t = 0U; t < 48U; ++t) {
        ad9361_rf_hal_delay_us(rf_dev, 250U);
        if (mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFO_OFFSET) >= 4UL) {
            got_frame = true;
            uint32_t w0 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w1 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w2 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t w3 = mmio_rd32(EGSE_PKT_FIFO_BASE_ADDR + XLLF_RDFD_OFFSET);
            uint32_t berr = popcount32(w0 ^ dl_words[0]) + popcount32(w1 ^ dl_words[1]) +
                            popcount32(w2 ^ dl_words[2]) + popcount32(w3 ^ dl_words[3]);
            if (berr == 0UL) { ok = true; }
            if (bit_err_accum != NULL) { *bit_err_accum += berr; }
            break;
        }
    }
    if (!got_frame && bit_err_accum != NULL) {
        *bit_err_accum += 64UL;
    }
    if (edac_accum != NULL) {
        uint32_t rs_after = ccsds_ttc_hal_reg_read(egse_dev, CCSDS_REG_RS_EDAC_MON) & 0xFFFFUL;
        *edac_accum += (rs_after - rs_before) & 0xFFFFUL;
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
    volatile hw_bench_mailbox_t *mbx = (volatile hw_bench_mailbox_t *)HW_BENCH_MAILBOX_ADDR;
    memset((void *)mbx, 0, sizeof(hw_bench_mailbox_t));
    mbx->magic         = HW_BENCH_MAILBOX_MAGIC;
    mbx->is_smoke      = IS_SMOKE_BUILD;
    mbx->hil_modes_cnt = HIL_MODES;
    mbx->hil_pts_cnt   = HIL_PTS;
    mbx->rf_modes_cnt  = RF_MODES;
    mbx->rf_pts_cnt    = RF_PTS;
    mbx->total_steps   = (HIL_MODES * HIL_PTS) + (RF_MODES * RF_PTS);
    flush_mbx();

    zynq_uart1_init();
    uart_puts("\r\n[HW_BENCH] Zynq-7035 + AD9361 Hardware Waterfall Benchmark Suite\r\n");

    ccsds_ttc_dev_t egse_dev, flight_dev;
    ad9361_rf_dev_t rf_dev;
    if (ccsds_ttc_hal_init(&egse_dev,   (volatile uint32_t *)EGSE_CSR_BASE_ADDR)   != CCSDS_HAL_OK ||
        ccsds_ttc_hal_init(&flight_dev, (volatile uint32_t *)FLIGHT_CSR_BASE_ADDR) != CCSDS_HAL_OK ||
        ad9361_rf_hal_init(&rf_dev,     (volatile uint32_t *)AD9361_BRIDGE_BASE_ADDR,
                                        (volatile uint32_t *)GPIO_STRAPS_BASE_ADDR) != AD9361_HAL_OK ||
        ad9361_rf_hal_configure_sband_2200mhz(&rf_dev) != AD9361_HAL_OK) {
        mbx->done = 2UL;
        flush_mbx();
        while (1) { __asm__ volatile ("wfi"); }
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

    const uint32_t bpsk_gpio = (1UL << 2U) | (2UL << 13U);

    /* ======================================================================
     * PART 1: Calibrated 9-Mode PL HIL Silicon FER Waterfalls
     * ====================================================================== */
    mbx->phase = 1UL;
    const uint32_t hil_gains[HIL_PTS] = {
        128UL, 106UL, 88UL, 74UL, 62UL, 52UL, 43UL, 36UL, 30UL, 24UL, 19UL, 15UL
    };
    for (uint32_t i = 0U; i < HIL_PTS; ++i) { mbx->hil_gain_q8[i] = hil_gains[i]; }

    const uint32_t mode_gpio[HIL_MODES] = {
        (1UL << 2U) | (2UL << 13U),                  /* 0: UL BPSK   + NRZ-L    + BCH(63,56) */
        (3UL << 2U) | (2UL << 13U),                  /* 1: UL BPSK   + NRZ-L    + Short-LDPC(128,64) */
        (3UL << 2U) | (1UL << 11U) | (2UL << 13U),   /* 2: UL BPSK   + NRZ-M    + Short-LDPC(128,64) */
        (1UL << 2U) | (2UL << 11U) | (2UL << 13U),   /* 3: UL BPSK   + Bi-Phi-L + BCH(63,56) */
        (1UL << 2U) | (1UL << 9U)  | (2UL << 13U),   /* 4: UL QPSK   + NRZ-L    + BCH(63,56) */
        (1UL << 2U) | (2UL << 9U)  | (2UL << 13U),   /* 5: UL OQPSK  + NRZ-L    + BCH(63,56) */
        (1UL << 2U) | (3UL << 9U)  | (2UL << 13U),   /* 6: UL PCM/PM + NRZ-L    + BCH(63,56) */
        (1UL << 2U) | (2UL << 13U),                  /* 7: DL BPSK   + NRZ-L    + RS(255,223)+Conv */
        (1UL << 2U) | (2UL << 13U)                   /* 8: UL BPSK   + NRZ-L    + BCH + +3.91% CFO */
    };

    uint32_t step_idx = 0UL;
    for (uint32_t m = 0U; m < HIL_MODES; ++m) {
        bool is_dl  = (m == 7U);
        bool is_cfo = (m == 8U);
        uint32_t ideal_ctrl = is_dl ? 0x00000007UL : 0x00000003UL;
        uint32_t awgn_ctrl  = (255UL << 12U) | (2UL << 3U) | ideal_ctrl;

        /* Enable live RS(255,223)+Conv(K=7,r=1/2) Soft-Viterbi (fec_mode=7) for DL Mode 7 */
        uint32_t scid_proto_cfg = is_dl ? 0x31370155UL : 0x31300155UL;
        ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_CTRL_SCID_PROTO, scid_proto_cfg);
        ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_CTRL_SCID_PROTO, scid_proto_cfg);

        /* Use 64-octet preamble for +3.91% CFO mode so FLL converges cleanly before ASM under AWGN */
        uint32_t pre_cfg = is_cfo ? 0x00004040UL : 0x00001010UL;
        ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_PREAMBLE_CFG, pre_cfg);
        ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_PREAMBLE_CFG, pre_cfg);

        /* Step 1: Measure exact pre-AWGN active-burst RMS signal power over 3 clean bursts */
        rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_DOPPLER >> 2U] = 0x00000000UL;
        pulse_hil_soft_rst(&rf_dev);
        for (uint32_t k = 0U; k < 3U; ++k) {
            if (is_dl) {
                (void)send_dl_frame_hil(&rf_dev, &egse_dev, &flight_dev, mode_gpio[m], 0x00000100UL, ideal_ctrl, NULL, NULL);
            } else {
                (void)send_ul_frame_hil(&rf_dev, &egse_dev, &flight_dev, mode_gpio[m], 0x00000100UL, ideal_ctrl, NULL, NULL);
                (void)send_dl_frame_hil(&rf_dev, &egse_dev, &flight_dev, bpsk_gpio, 0x00000100UL, 0x00000007UL, NULL, NULL);
            }
        }
        mbx->hil_pwr_sum[m] = rf_dev.bridge_base[(is_dl ? AD9361_BRIDGE_REG_HIL_DL_PWR_SUM : AD9361_BRIDGE_REG_HIL_UL_PWR_SUM) >> 2U];
        mbx->hil_pwr_cnt[m] = rf_dev.bridge_base[(is_dl ? AD9361_BRIDGE_REG_HIL_DL_PWR_CNT : AD9361_BRIDGE_REG_HIL_UL_PWR_CNT) >> 2U];

        /* Step 2: Program static CFO step (+3.91% Rsym = 640 in 16-bit NCO) for mode 8 */
        rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_DOPPLER >> 2U] = is_cfo ? 640UL : 0x00000000UL;

        /* Step 3: Sweep 12 Q1.8 gain points at fixed CLT AWGN sigma = 255 */
        for (uint32_t si = 0U; si < HIL_PTS; ++si) {
            uint32_t g_val = hil_gains[si];
            mbx->progress = ++step_idx;
            flush_mbx();

            uint32_t pass = 0UL, edac = 0UL, berr = 0UL;
            for (uint32_t f = 0U; f < HIL_FRAMES_PER_PT; ++f) {
                if (is_dl) {
                    if (send_dl_frame_hil(&rf_dev, &egse_dev, &flight_dev, mode_gpio[m], g_val, awgn_ctrl, &edac, &berr)) {
                        pass++;
                    }
                } else {
                    if (send_ul_frame_hil(&rf_dev, &egse_dev, &flight_dev, mode_gpio[m], g_val, awgn_ctrl, &edac, &berr)) {
                        pass++;
                    }
                    /* Clean DL resync to reset COP-1 V(S)/V(R) sequence state */
                    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_DOPPLER >> 2U] = 0x00000000UL;
                    (void)send_dl_frame_hil(&rf_dev, &egse_dev, &flight_dev, bpsk_gpio, 0x00000100UL, 0x00000007UL, NULL, NULL);
                    if (is_cfo) {
                        rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_DOPPLER >> 2U] = 640UL;
                    }
                }
            }
            mbx->hil_pass[m][si]     = pass;
            mbx->hil_sent[m][si]     = HIL_FRAMES_PER_PT;
            mbx->hil_edac[m][si]     = edac;
            mbx->hil_bit_errs[m][si] = berr;
        }
    }

    /* Restore default FEC mode, preamble, and disable PL HIL bypass before RF testing */
    ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_CTRL_SCID_PROTO, 0x31300155UL);
    ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_CTRL_SCID_PROTO, 0x31300155UL);
    ccsds_ttc_hal_reg_write(&egse_dev,   CCSDS_REG_PREAMBLE_CFG,    0x00001010UL);
    ccsds_ttc_hal_reg_write(&flight_dev, CCSDS_REG_PREAMBLE_CFG,    0x00001010UL);
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_DOPPLER >> 2U] = 0x00000000UL;
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_CTRL    >> 2U] = 0x00000000UL;
    rf_dev.bridge_base[AD9361_BRIDGE_REG_HIL_FADE    >> 2U] = 0x00000100UL;

    /* ======================================================================
     * PART 2: Real 2.2 GHz Cabled AD9361 RF Loopback Sensitivity Waterfalls
     * ====================================================================== */
    mbx->phase = 2UL;
    uint8_t  lin_rx = 0x24U;
    uint16_t sq     = ad9361_rf_hal_find_quiet_squelch(&rf_dev, 280U);
    ad9361_rf_hal_set_tx_atten_qdb(&rf_dev, 120U);
    ad9361_rf_hal_set_rx_mgc_gain(&rf_dev, lin_rx);
    rf_dev.active_squelch_lsb = sq;
    mbx->squelch_lsb = sq;

    /* Calibrate DL and UL RF quadrants */
    uint8_t best_dl_q = 0U, best_ul_q = 0U;
    for (uint8_t q = 0U; q < 4U; ++q) {
        ad9361_rf_hal_set_phase_and_framing(&rf_dev, q, 0xCCU, 0x00U, rf_dev.single_cable_ch_swap);
        if (send_dl_frame_rf(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio)) { best_dl_q = q; break; }
    }
    for (uint8_t q = 0U; q < 4U; ++q) {
        ad9361_rf_hal_set_phase_and_framing(&rf_dev, q, 0xCCU, 0x00U, false);
        bool ok = send_ul_frame_rf(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, NULL);
        resync_vs_via_dl(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, best_dl_q, 120U, lin_rx);
        if (ok) { best_ul_q = q; break; }
    }
    mbx->rf_best_dl_q = best_dl_q;
    mbx->rf_best_ul_q = best_ul_q;
    ad9361_rf_hal_set_phase_and_framing(&rf_dev, best_ul_q, 0xCCU, 0x00U, false);

    const uint32_t rf_qdb_list[RF_PTS] = {
        200UL, 240UL, 272UL, 288UL, 300UL, 312UL, 320UL, 328UL, 336UL, 344UL, 352UL, 359UL
    };
    for (uint32_t i = 0U; i < RF_PTS; ++i) { mbx->rf_qdb[i] = rf_qdb_list[i]; }

    const uint32_t rf_mode_gpio[RF_MODES] = {
        (1UL << 2U) | (2UL << 13U),                 /* 0: RF UL BPSK + BCH(63,56) */
        (3UL << 2U) | (2UL << 13U),                 /* 1: RF UL BPSK + Short-LDPC(128,64) */
        (1UL << 2U) | (1UL << 9U) | (2UL << 13U)    /* 2: RF UL QPSK + BCH(63,56) */
    };

    for (uint32_t m = 0U; m < RF_MODES; ++m) {
        for (uint32_t si = 0U; si < RF_PTS; ++si) {
            mbx->progress = ++step_idx;
            flush_mbx();

            uint16_t qdb = (uint16_t)rf_qdb_list[si];
            ad9361_rf_hal_set_tx_atten_qdb(&rf_dev, qdb);
            ad9361_rf_hal_delay_us(&rf_dev, 2000U);

            uint32_t pass = 0UL, edac = 0UL;
            for (uint32_t f = 0U; f < RF_FRAMES_PER_PT; ++f) {
                if (send_ul_frame_rf(&rf_dev, &egse_dev, &flight_dev, sq, rf_mode_gpio[m], &edac)) {
                    pass++;
                }
                resync_vs_via_dl(&rf_dev, &egse_dev, &flight_dev, sq, bpsk_gpio, best_dl_q, qdb, lin_rx);
                ad9361_rf_hal_set_phase_and_framing(&rf_dev, best_ul_q, 0xCCU, 0x00U, false);
            }
            mbx->rf_pass[m][si] = pass;
            mbx->rf_sent[m][si] = RF_FRAMES_PER_PT;
            mbx->rf_edac[m][si] = edac;
        }
    }

    mbx->done = 1UL;
    flush_mbx();
    uart_puts("[HW_BENCH] Complete!\r\n");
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
