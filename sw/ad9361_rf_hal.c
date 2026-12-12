/**
 * @file ad9361_rf_hal.c
 * @brief Zero-Dependency Bare-Metal C11 AD9361 S-Band RF Transceiver &
 *        LVDS DDR Bridge Hardware Abstraction Layer (HAL) Implementation.
 *
 * Synchronized 1:1 with the silicon-verified Stage 2B S-Band (2200.00 MHz)
 * initialization sequence in `scripts/run_z7035_stage2b_matrix_xsdb_test.tcl`.
 */

#include "ad9361_rf_hal.h"

typedef struct {
    uint16_t reg;
    uint8_t  val;
} ad9361_reg_pair_t;

typedef struct {
    uint8_t idx;
    uint8_t gain;
    uint8_t val;
} ad9361_gm_row_t;

/* Post-VCO-Cal S-Band Synthesizer & Loop Filter Table (8800 MHz / 4 = 2200.00 MHz, 80 MHz PFD -> N=110=0x6E) */
static const ad9361_reg_pair_t k_vco_post_cal_sband[] = {
    {0x23AU, 0x4AU}, {0x239U, 0xC0U}, {0x242U, 0x0DU}, {0x238U, 0x68U},
    {0x245U, 0x00U}, {0x251U, 0x09U}, {0x250U, 0x70U}, {0x23BU, 0x91U},
    {0x23EU, 0xD4U}, {0x23FU, 0xDFU}, {0x240U, 0x09U},
    {0x27AU, 0x4AU}, {0x279U, 0xC0U}, {0x282U, 0x0DU}, {0x278U, 0x70U},
    {0x285U, 0x00U}, {0x291U, 0x09U}, {0x290U, 0x70U}, {0x27BU, 0x8FU},
    {0x27EU, 0xD4U}, {0x27FU, 0xDFU}, {0x280U, 0x09U},
    {0x233U, 0x00U}, {0x234U, 0x00U}, {0x235U, 0x00U}, {0x232U, 0x00U},
    {0x231U, 0x6EU}, {0x005U, 0x11U},
    {0x273U, 0x00U}, {0x274U, 0x00U}, {0x275U, 0x00U}, {0x272U, 0x00U},
    {0x271U, 0x6EU}, {0x005U, 0x11U}
};

/* 16-Row Mixer Gm Sub-Table (0x138..0x13F) */
static const ad9361_gm_row_t k_gm_subtable[16] = {
    {0x0FU, 0x78U, 0x00U}, {0x0EU, 0x74U, 0x0DU}, {0x0DU, 0x70U, 0x15U}, {0x0CU, 0x6CU, 0x1BU},
    {0x0BU, 0x68U, 0x21U}, {0x0AU, 0x64U, 0x25U}, {0x09U, 0x60U, 0x29U}, {0x08U, 0x5CU, 0x2CU},
    {0x07U, 0x58U, 0x2FU}, {0x06U, 0x54U, 0x31U}, {0x05U, 0x50U, 0x33U}, {0x04U, 0x4CU, 0x34U},
    {0x03U, 0x48U, 0x35U}, {0x02U, 0x30U, 0x3AU}, {0x01U, 0x18U, 0x3DU}, {0x00U, 0x00U, 0x3EU}
};

/* 40-Register Continuous-Time Sigma-Delta ADC Table (0x200..0x227) */
static const uint8_t k_adc_sd_regs_192mhz[40] = {
    0x00U, 0x00U, 0x00U, 0x24U, 0x24U, 0x00U, 0x00U, 0x2AU,
    0x8FU, 0x20U, 0x29U, 0x91U, 0x2AU, 0x8DU, 0x15U, 0x2BU,
    0x2DU, 0x2BU, 0x28U, 0x29U, 0x28U, 0x29U, 0x2AU, 0x29U,
    0x2EU, 0x84U, 0x09U, 0x08U, 0x84U, 0x09U, 0x08U, 0x84U,
    0x09U, 0x11U, 0x11U, 0x40U, 0x40U, 0x2CU, 0x00U, 0x00U
};

static inline void bridge_wr(const ad9361_rf_dev_t *dev, uint32_t offset, uint32_t val)
{
    dev->bridge_base[offset >> 2U] = val;
}

static inline uint32_t bridge_rd(const ad9361_rf_dev_t *dev, uint32_t offset)
{
    return dev->bridge_base[offset >> 2U];
}

/* Deterministic AXI4-Lite PL read-paced microsecond delay (~8 PL reads per us on Zynq-7035 M_AXI_GP0) */
void ad9361_rf_hal_delay_us(const ad9361_rf_dev_t *dev, uint32_t us)
{
    if (dev != NULL && dev->bridge_base != NULL) {
        uint32_t total_reads = us * 8U;
        for (volatile uint32_t i = 0U; i < total_reads; ++i) {
            (void)dev->bridge_base[AD9361_BRIDGE_REG_ID_VER >> 2U];
        }
    } else {
        for (volatile uint32_t i = 0U; i < (us * 350U); ++i) {
            /* Fallback CPU busy-wait */
        }
    }
}

uint32_t ad9361_rf_hal_make_bridge_ctrl(uint16_t squelch_lsb, bool mode_1r1t, bool clr_fifo)
{
    uint32_t sq = (squelch_lsb < 1U) ? 1U : ((squelch_lsb > 2047U) ? 2047U : (uint32_t)squelch_lsb);
    uint32_t m1 = mode_1r1t ? (1UL << 6U) : 0UL;
    uint32_t cf = clr_fifo  ? (1UL << 11U) : 0UL;
    return (sq << 16U) | (9UL << 12U) | cf | m1 | 0x0FUL;
}

void ad9361_rf_hal_unpack_iq(uint32_t raw_word, ad9361_iq_sample_t *out)
{
    if (out == NULL) {
        return;
    }
    int16_t i_u12 = (int16_t)(raw_word & 0x0FFFUL);
    int16_t q_u12 = (int16_t)((raw_word >> 16U) & 0x0FFFUL);
    int16_t i_s12 = (i_u12 >= 2048) ? (int16_t)(i_u12 - 4096) : i_u12;
    int16_t q_s12 = (q_u12 >= 2048) ? (int16_t)(q_u12 - 4096) : q_u12;
    uint16_t abs_i = (uint16_t)((i_s12 < 0) ? -i_s12 : i_s12);
    uint16_t abs_q = (uint16_t)((q_s12 < 0) ? -q_s12 : q_s12);

    out->i_lsb    = i_s12;
    out->q_lsb    = q_s12;
    out->peak_lsb = (abs_i > abs_q) ? abs_i : abs_q;
}

void ad9361_rf_hal_spi_write(const ad9361_rf_dev_t *dev, uint16_t reg_addr, uint8_t val)
{
    uint32_t cmd = (1UL << 31U) | (((uint32_t)reg_addr & 0x03FFUL) << 8U) | (uint32_t)val;
    bridge_wr(dev, AD9361_BRIDGE_REG_SPI_CMD, cmd);
    for (uint32_t poll = 0U; poll < 500U; ++poll) {
        if ((bridge_rd(dev, AD9361_BRIDGE_REG_SPI_CMD) & (1UL << 31U)) == 0UL) {
            break;
        }
    }
    ad9361_rf_hal_delay_us(dev, 5U);
}

uint8_t ad9361_rf_hal_spi_read(const ad9361_rf_dev_t *dev, uint16_t reg_addr)
{
    uint32_t cmd = (((uint32_t)reg_addr & 0x03FFUL) << 8U);
    bridge_wr(dev, AD9361_BRIDGE_REG_SPI_CMD, cmd);
    for (uint32_t poll = 0U; poll < 500U; ++poll) {
        uint32_t st = bridge_rd(dev, AD9361_BRIDGE_REG_SPI_CMD);
        if ((st & (1UL << 31U)) == 0UL) {
            return (uint8_t)(st & 0xFFUL);
        }
    }
    return (uint8_t)(bridge_rd(dev, AD9361_BRIDGE_REG_SPI_CMD) & 0xFFUL);
}

bool ad9361_rf_hal_wait_spi_bit(const ad9361_rf_dev_t *dev,
                                uint16_t reg_addr,
                                uint8_t bit_idx,
                                uint8_t exp_val,
                                uint32_t timeout_polls)
{
    for (uint32_t t = 0U; t < timeout_polls; ++t) {
        uint8_t v = ad9361_rf_hal_spi_read(dev, reg_addr);
        if (((v >> bit_idx) & 1U) == (exp_val & 1U)) {
            return true;
        }
        ad9361_rf_hal_delay_us(dev, 200U);
    }
    return false;
}

void ad9361_rf_hal_gate_phy_fifos(const ad9361_rf_dev_t *dev)
{
    if (dev->gpio_base != NULL) {
        /* Set bit 6 (pn_ranging_en_cfg=1) + bit 7 (direct_loopback_en=1) + squelch=2047 */
        dev->gpio_base[0] = (1UL << 2U) | (1UL << 6U) | (1UL << 7U) | (1UL << 13U);
    }
    bridge_wr(dev, AD9361_BRIDGE_REG_CTRL, ad9361_rf_hal_make_bridge_ctrl(2047U, false, true));
    ad9361_rf_hal_delay_us(dev, 500U);
}

void ad9361_rf_hal_set_tx_atten_qdb(const ad9361_rf_dev_t *dev, uint16_t qdb)
{
    uint8_t lo = (uint8_t)(qdb & 0xFFU);
    uint8_t hi = (uint8_t)((qdb >> 8U) & 0x01U);
    ad9361_rf_hal_spi_write(dev, 0x073U, lo);
    ad9361_rf_hal_spi_write(dev, 0x074U, hi);
    ad9361_rf_hal_spi_write(dev, 0x075U, lo);
    ad9361_rf_hal_spi_write(dev, 0x076U, hi);
    ad9361_rf_hal_spi_write(dev, 0x077U, 0x40U);
}

void ad9361_rf_hal_set_rx_mgc_gain(const ad9361_rf_dev_t *dev, uint8_t rx_idx)
{
    ad9361_rf_hal_spi_write(dev, 0x109U, rx_idx);
    ad9361_rf_hal_spi_write(dev, 0x10CU, rx_idx);
}

void ad9361_rf_hal_set_phase_and_framing(const ad9361_rf_dev_t *dev,
                                         uint8_t quad_idx,
                                         uint8_t base_010,
                                         uint8_t r011,
                                         bool ch_swap_en)
{
    uint8_t swap_bits = ch_swap_en ? 0x30U : 0x00U;
    uint8_t core_010  = (uint8_t)(((base_010 & 0x0FU) | 0x0CU) | swap_bits);

    switch (quad_idx) {
    case 0U:
        ad9361_rf_hal_spi_write(dev, 0x010U, (uint8_t)(core_010 | 0xC0U));
        ad9361_rf_hal_spi_write(dev, 0x03DU, 0xFFU);
        break;
    case 1U:
        ad9361_rf_hal_spi_write(dev, 0x010U, (uint8_t)(core_010 | 0x80U));
        ad9361_rf_hal_spi_write(dev, 0x03DU, 0xFFU);
        break;
    case 2U:
        ad9361_rf_hal_spi_write(dev, 0x010U, (uint8_t)(core_010 | 0x40U));
        ad9361_rf_hal_spi_write(dev, 0x03DU, 0xFFU);
        break;
    case 3U:
        ad9361_rf_hal_spi_write(dev, 0x010U, (uint8_t)(core_010 | 0x00U));
        ad9361_rf_hal_spi_write(dev, 0x03DU, 0xFFU);
        break;
    case 4U:
        ad9361_rf_hal_spi_write(dev, 0x010U, (uint8_t)(core_010 | 0xC0U));
        ad9361_rf_hal_spi_write(dev, 0x03DU, 0xC0U);
        break;
    default:
        ad9361_rf_hal_spi_write(dev, 0x010U, (uint8_t)(core_010 | 0x80U));
        ad9361_rf_hal_spi_write(dev, 0x03DU, 0xC0U);
        break;
    }
    ad9361_rf_hal_spi_write(dev, 0x011U, r011);
    ad9361_rf_hal_delay_us(dev, 1000U);
}

/* Runs one-shot RF + BB DC calibration strictly in ENSM ALERT state (0x014=0x05)
 * with TX disabled (0x015=0x04), freezes tracking (0x18B=0x80, 0x190=0x80), and
 * then transitions cleanly into active FDD state (0x014=0x23).
 */
void ad9361_rf_hal_recalibrate_dc_at_gain(const ad9361_rf_dev_t *dev, uint16_t saved_tx_qdb)
{
    ad9361_rf_hal_gate_phy_fifos(dev);
    ad9361_rf_hal_set_tx_atten_qdb(dev, 200U);
    ad9361_rf_hal_spi_write(dev, 0x18BU, 0xADU);
    ad9361_rf_hal_spi_write(dev, 0x185U, 0x30U);
    ad9361_rf_hal_spi_write(dev, 0x188U, 0x05U);
    ad9361_rf_hal_spi_write(dev, 0x170U, 0x1CU);
    ad9361_rf_hal_spi_write(dev, 0x171U, 0xC6U);
    ad9361_rf_hal_spi_write(dev, 0x190U, 0x0FU);
    ad9361_rf_hal_spi_write(dev, 0x191U, 0x05U);
    ad9361_rf_hal_spi_write(dev, 0x192U, 0x80U);
    ad9361_rf_hal_spi_write(dev, 0x193U, 0x3FU);
    ad9361_rf_hal_spi_write(dev, 0x194U, 0x01U);
    ad9361_rf_hal_spi_write(dev, 0x015U, 0x04U);
    ad9361_rf_hal_spi_write(dev, 0x014U, 0x05U);
    ad9361_rf_hal_delay_us(dev, 1000U);
    ad9361_rf_hal_spi_write(dev, 0x016U, 0x02U);
    (void)ad9361_rf_hal_wait_spi_bit(dev, 0x016U, 1U, 0U, 500U);
    ad9361_rf_hal_spi_write(dev, 0x016U, 0x01U);
    (void)ad9361_rf_hal_wait_spi_bit(dev, 0x016U, 0U, 0U, 500U);
    ad9361_rf_hal_spi_write(dev, 0x18BU, 0x80U);
    ad9361_rf_hal_spi_write(dev, 0x190U, 0x80U);
    ad9361_rf_hal_set_tx_atten_qdb(dev, saved_tx_qdb);
    ad9361_rf_hal_spi_write(dev, 0x015U, 0x07U);
    ad9361_rf_hal_spi_write(dev, 0x013U, 0x01U);
    ad9361_rf_hal_spi_write(dev, 0x014U, 0x05U);
    ad9361_rf_hal_delay_us(dev, 3000U);
    ad9361_rf_hal_spi_write(dev, 0x014U, 0x23U);
    ad9361_rf_hal_delay_us(dev, 15000U);
    ad9361_rf_hal_spi_write(dev, 0x3F4U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x3F5U, 0x00U);
}

uint16_t ad9361_rf_hal_find_quiet_squelch(const ad9361_rf_dev_t *dev, uint16_t start_sq)
{
    uint16_t sq = (start_sq < 24U) ? 24U : start_sq;
    while (sq <= 500U) {
        bridge_wr(dev, AD9361_BRIDGE_REG_CTRL, ad9361_rf_hal_make_bridge_ctrl(sq, false, true));
        ad9361_rf_hal_delay_us(dev, 6000U);
        uint32_t idle_rx1 = bridge_rd(dev, AD9361_BRIDGE_REG_CH1_RX_CNT);
        uint32_t idle_rx2 = bridge_rd(dev, AD9361_BRIDGE_REG_CH2_RX_CNT);
        if (idle_rx1 == 0UL && idle_rx2 == 0UL) {
            return (uint16_t)(sq + 4U);
        }
        sq = (uint16_t)(sq + 6U);
    }
    return 96U;
}

int ad9361_rf_hal_init(ad9361_rf_dev_t *dev,
                       volatile uint32_t *bridge_base,
                       volatile uint32_t *gpio_base)
{
    if (dev == NULL || bridge_base == NULL) {
        return AD9361_HAL_ERR_NULL_PTR;
    }
    dev->bridge_base          = bridge_base;
    dev->gpio_base            = gpio_base;
    dev->reg_002_tx           = 0xDCU; /* 8x TX (HB3+HB2+HB1): 6.00 MSPS */
    dev->reg_003_rx           = 0xDCU; /* 8x RX (HB3+HB2+HB1): 6.00 MSPS */
    dev->reg_00a_clk          = 0x04U; /* DAC_CLK == ADC_CLK = 48.00 MHz -> 24.00 MHz DATA_CLK */
    dev->best_port_004        = 0x03U;
    dev->best_tx_qdb          = 4U;    /* -1.00 dB TX attenuation (verified in sync_seq=81..84) */
    dev->best_rx_mgc_idx      = 0x24U; /* RX_MGC = 0x24 (verified in sync_seq=81..84) */
    dev->active_squelch_lsb   = 280U;
    dev->ch1_burst_peak_lsb   = 0U;
    dev->ch2_burst_peak_lsb   = 0U;
    dev->single_cable_ch_swap = false;

    if (bridge_rd(dev, AD9361_BRIDGE_REG_ID_VER) != AD9361_BRIDGE_EXPECTED_ID) {
        return AD9361_HAL_ERR_BRIDGE_ID;
    }
    return AD9361_HAL_OK;
}

int ad9361_rf_hal_configure_sband_2200mhz(ad9361_rf_dev_t *dev)
{
    if (dev == NULL || dev->bridge_base == NULL) {
        return AD9361_HAL_ERR_NULL_PTR;
    }

    ad9361_rf_hal_gate_phy_fifos(dev);

    /* 1. Hardware reset AD9361 & verify SPI Product ID (0x037 == 0x0A) */
    bridge_wr(dev, AD9361_BRIDGE_REG_CTRL, 0x07FF900AUL);
    ad9361_rf_hal_delay_us(dev, 20000U);
    bridge_wr(dev, AD9361_BRIDGE_REG_CTRL, 0x07FF900FUL);
    ad9361_rf_hal_delay_us(dev, 20000U);

    ad9361_rf_hal_spi_write(dev, 0x000U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x3DFU, 0x01U);
    ad9361_rf_hal_spi_write(dev, 0x2A6U, 0x0EU);
    ad9361_rf_hal_spi_write(dev, 0x2A8U, 0x0EU);
    ad9361_rf_hal_spi_write(dev, 0x292U, 0x08U);
    ad9361_rf_hal_spi_write(dev, 0x293U, 0x80U);
    ad9361_rf_hal_spi_write(dev, 0x294U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x2ABU, 0x07U);
    ad9361_rf_hal_spi_write(dev, 0x2ACU, 0xFFU);
    ad9361_rf_hal_spi_write(dev, 0x009U, 0x07U);
    ad9361_rf_hal_delay_us(dev, 20000U);

    if ((ad9361_rf_hal_spi_read(dev, 0x037U) & 0xF8U) != 0x08U) {
        return AD9361_HAL_ERR_SPI_PROD_ID;
    }

    /* 2. Reference Clock (40 MHz XTAL) & BBPLL = 768.00 MHz */
    ad9361_rf_hal_spi_write(dev, 0x045U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x046U, 0x02U);
    ad9361_rf_hal_spi_write(dev, 0x048U, 0xE8U);
    ad9361_rf_hal_spi_write(dev, 0x049U, 0x5BU);
    ad9361_rf_hal_spi_write(dev, 0x04AU, 0x35U);
    ad9361_rf_hal_spi_write(dev, 0x04BU, 0xE0U);
    ad9361_rf_hal_spi_write(dev, 0x04EU, 0x10U);
    ad9361_rf_hal_spi_write(dev, 0x043U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x042U, 0x60U);
    ad9361_rf_hal_spi_write(dev, 0x041U, 0x06U);
    ad9361_rf_hal_spi_write(dev, 0x044U, 0x13U);
    ad9361_rf_hal_spi_write(dev, 0x03FU, 0x05U);
    ad9361_rf_hal_spi_write(dev, 0x03FU, 0x01U);
    ad9361_rf_hal_spi_write(dev, 0x04CU, 0x86U);
    ad9361_rf_hal_spi_write(dev, 0x04DU, 0x01U);
    ad9361_rf_hal_spi_write(dev, 0x04DU, 0x05U);
    if (!ad9361_rf_hal_wait_spi_bit(dev, 0x05EU, 7U, 1U, 200U)) {
        return AD9361_HAL_ERR_BBPLL_LOCK;
    }

    /* 3. Digital Clocks: {0xDC, 0xDC, 0x04} -> 24.00 MHz DATA_CLK, 6.00 MSPS 1:1 */
    ad9361_rf_hal_spi_write(dev, 0x009U, 0x17U);
    ad9361_rf_hal_spi_write(dev, 0x002U, dev->reg_002_tx);
    ad9361_rf_hal_spi_write(dev, 0x003U, dev->reg_003_rx);
    ad9361_rf_hal_spi_write(dev, 0x004U, 0x03U);
    ad9361_rf_hal_spi_write(dev, 0x00AU, dev->reg_00a_clk);

    /* 4. Parallel Port LVDS DDR Configuration & ENSM Timers */
    ad9361_rf_hal_spi_write(dev, 0x03DU, 0xFFU);
    ad9361_rf_hal_spi_write(dev, 0x03EU, 0x0FU);
    ad9361_rf_hal_spi_write(dev, 0x03CU, 0x23U);
    ad9361_rf_hal_spi_write(dev, 0x010U, 0xCCU);
    ad9361_rf_hal_spi_write(dev, 0x011U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x012U, 0x10U);
    ad9361_rf_hal_spi_write(dev, 0x006U, 0x0FU);
    ad9361_rf_hal_spi_write(dev, 0x007U, 0x0FU);
    ad9361_rf_hal_spi_write(dev, 0x018U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x019U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x01AU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x01BU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x023U, 0xFFU);
    ad9361_rf_hal_spi_write(dev, 0x026U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x00BU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x00CU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x00DU, 0x03U);
    ad9361_rf_hal_spi_write(dev, 0x00FU, 0x04U);
    ad9361_rf_hal_spi_write(dev, 0x01CU, 0x10U);
    ad9361_rf_hal_spi_write(dev, 0x01DU, 0x01U);
    ad9361_rf_hal_spi_write(dev, 0x035U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x036U, 0xFFU);
    ad9361_rf_hal_spi_write(dev, 0x03AU, 0x27U);
    ad9361_rf_hal_spi_write(dev, 0x020U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x027U, 0x03U);

    /* 5. S-Band (2200.00 MHz) VCO Calibration & RX/TX RFPLL Synthesizers */
    ad9361_rf_hal_spi_write(dev, 0x261U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x2A1U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x248U, 0x0BU);
    ad9361_rf_hal_spi_write(dev, 0x288U, 0x0BU);
    ad9361_rf_hal_spi_write(dev, 0x246U, 0x02U);
    ad9361_rf_hal_spi_write(dev, 0x286U, 0x02U);
    ad9361_rf_hal_spi_write(dev, 0x249U, 0x8EU);
    ad9361_rf_hal_spi_write(dev, 0x289U, 0x8EU);
    ad9361_rf_hal_spi_write(dev, 0x23BU, 0x80U);
    ad9361_rf_hal_spi_write(dev, 0x27BU, 0x80U);
    ad9361_rf_hal_spi_write(dev, 0x243U, 0x0DU);
    ad9361_rf_hal_spi_write(dev, 0x283U, 0x0DU);
    ad9361_rf_hal_spi_write(dev, 0x23DU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x27DU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x015U, 0x04U);
    ad9361_rf_hal_spi_write(dev, 0x014U, 0x0DU);
    ad9361_rf_hal_spi_write(dev, 0x013U, 0x01U);
    ad9361_rf_hal_delay_us(dev, 5000U);

    ad9361_rf_hal_spi_write(dev, 0x23DU, 0x04U);
    (void)ad9361_rf_hal_wait_spi_bit(dev, 0x244U, 7U, 1U, 200U);
    ad9361_rf_hal_spi_write(dev, 0x27DU, 0x04U);
    (void)ad9361_rf_hal_wait_spi_bit(dev, 0x284U, 7U, 1U, 200U);
    ad9361_rf_hal_spi_write(dev, 0x23DU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x27DU, 0x00U);

    for (size_t i = 0U; i < (sizeof(k_vco_post_cal_sband) / sizeof(k_vco_post_cal_sband[0])); ++i) {
        ad9361_rf_hal_spi_write(dev, k_vco_post_cal_sband[i].reg, k_vco_post_cal_sband[i].val);
    }
    if (!ad9361_rf_hal_wait_spi_bit(dev, 0x247U, 1U, 1U, 200U)) {
        return AD9361_HAL_ERR_RX_RFPLL_LOCK;
    }
    if (!ad9361_rf_hal_wait_spi_bit(dev, 0x287U, 1U, 1U, 200U)) {
        return AD9361_HAL_ERR_TX_RFPLL_LOCK;
    }

    /* 6. Program Mixer Gm Sub-Table & 77-Row S-Band RX Gain Table SRAM (0x130..0x13F) */
    ad9361_rf_hal_spi_write(dev, 0x13FU, 0x02U);
    for (size_t i = 0U; i < 16U; ++i) {
        ad9361_rf_hal_spi_write(dev, 0x138U, k_gm_subtable[i].idx);
        ad9361_rf_hal_spi_write(dev, 0x139U, k_gm_subtable[i].gain);
        ad9361_rf_hal_spi_write(dev, 0x13AU, 0x00U);
        ad9361_rf_hal_spi_write(dev, 0x13BU, k_gm_subtable[i].val);
        ad9361_rf_hal_spi_write(dev, 0x13FU, 0x06U);
        ad9361_rf_hal_spi_write(dev, 0x13CU, 0x00U);
    }
    ad9361_rf_hal_spi_write(dev, 0x13FU, 0x02U);
    ad9361_rf_hal_spi_write(dev, 0x13CU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x13FU, 0x00U);

    ad9361_rf_hal_spi_write(dev, 0x137U, 0x1AU);
    for (uint8_t gidx = 0U; gidx <= 76U; ++gidx) {
        uint8_t r131, r132;
        if (gidx < 8U) {
            r131 = 0x00U;
            r132 = (uint8_t)(gidx & 0x1FU);
        } else if (gidx < 20U) {
            r131 = 0x01U;
            r132 = (uint8_t)((gidx - 5U) & 0x1FU);
        } else if (gidx < 30U) {
            r131 = 0x02U;
            r132 = (uint8_t)(0x20U | ((gidx - 11U) & 0x1FU));
        } else if (gidx < 37U) {
            r131 = 0x24U;
            r132 = (uint8_t)(0x20U | ((gidx - 25U) & 0x1FU));
        } else if (gidx < 55U) {
            r131 = 0x44U;
            r132 = (uint8_t)(0x20U | ((gidx - 37U) & 0x1FU));
        } else {
            r131 = (uint8_t)(0x64U + ((gidx > 65U) ? (gidx - 65U) : 0U));
            r132 = (uint8_t)(0x20U | ((gidx > 65U) ? 0x18U : ((gidx - 41U) & 0x1FU)));
        }
        ad9361_rf_hal_spi_write(dev, 0x130U, gidx);
        ad9361_rf_hal_spi_write(dev, 0x131U, r131);
        ad9361_rf_hal_spi_write(dev, 0x132U, r132);
        ad9361_rf_hal_spi_write(dev, 0x133U, 0x00U);
        ad9361_rf_hal_spi_write(dev, 0x137U, 0x1EU);
        ad9361_rf_hal_spi_write(dev, 0x134U, 0x00U);
    }
    ad9361_rf_hal_spi_write(dev, 0x137U, 0x1AU);
    ad9361_rf_hal_spi_write(dev, 0x134U, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x137U, 0x00U);

    ad9361_rf_hal_spi_write(dev, 0x0FAU, 0xE0U);
    ad9361_rf_hal_spi_write(dev, 0x0FBU, 0x08U);
    ad9361_rf_hal_spi_write(dev, 0x0FCU, 0x23U);
    ad9361_rf_hal_spi_write(dev, 0x0FDU, 0x4CU);
    ad9361_rf_hal_spi_write(dev, 0x0FEU, 0x44U);
    ad9361_rf_hal_spi_write(dev, 0x100U, 0x6FU);
    ad9361_rf_hal_spi_write(dev, 0x104U, 0x2FU);
    ad9361_rf_hal_spi_write(dev, 0x105U, 0x3AU);
    ad9361_rf_hal_spi_write(dev, 0x107U, 0x2BU);
    ad9361_rf_hal_spi_write(dev, 0x108U, 0x31U);
    ad9361_rf_hal_spi_write(dev, 0x109U, dev->best_rx_mgc_idx);
    ad9361_rf_hal_spi_write(dev, 0x10AU, 0xF8U);
    ad9361_rf_hal_spi_write(dev, 0x10BU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x10CU, dev->best_rx_mgc_idx);
    ad9361_rf_hal_spi_write(dev, 0x10DU, 0x18U);
    ad9361_rf_hal_spi_write(dev, 0x10EU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x114U, 0x30U);
    ad9361_rf_hal_spi_write(dev, 0x11AU, 0x1CU);
    ad9361_rf_hal_spi_write(dev, 0x081U, 0x00U);

    /* 7. Wideband ~15 MHz Analog Baseband Filters (0x1F8=0x14, 0x0D6=0x12),
     *    RX TIA, TX Sec Filter & Sigma-Delta ADC
     */
    ad9361_rf_hal_spi_write(dev, 0x1FBU, 0x01U);
    ad9361_rf_hal_spi_write(dev, 0x1FCU, 0x00U);
    ad9361_rf_hal_spi_write(dev, 0x1F8U, 0x14U);
    ad9361_rf_hal_spi_write(dev, 0x1F9U, 0x1EU);
    ad9361_rf_hal_spi_write(dev, 0x1D5U, 0x3FU);
    ad9361_rf_hal_spi_write(dev, 0x1C0U, 0x03U);
    ad9361_rf_hal_spi_write(dev, 0x1E2U, 0x02U);
    ad9361_rf_hal_spi_write(dev, 0x1E3U, 0x02U);
    ad9361_rf_hal_spi_write(dev, 0x016U, 0x80U);
    (void)ad9361_rf_hal_wait_spi_bit(dev, 0x016U, 7U, 0U, 200U);
    ad9361_rf_hal_spi_write(dev, 0x1E2U, 0x03U);
    ad9361_rf_hal_spi_write(dev, 0x1E3U, 0x03U);

    ad9361_rf_hal_spi_write(dev, 0x0D6U, 0x12U);
    ad9361_rf_hal_spi_write(dev, 0x0D7U, 0x1EU);
    ad9361_rf_hal_spi_write(dev, 0x0CAU, 0x22U);
    ad9361_rf_hal_spi_write(dev, 0x016U, 0x40U);
    (void)ad9361_rf_hal_wait_spi_bit(dev, 0x016U, 6U, 0U, 200U);
    ad9361_rf_hal_spi_write(dev, 0x0CAU, 0x26U);

    ad9361_rf_hal_spi_write(dev, 0x1DBU, 0xE0U);
    ad9361_rf_hal_spi_write(dev, 0x1DDU, 0x37U);
    ad9361_rf_hal_spi_write(dev, 0x1DFU, 0x37U);
    ad9361_rf_hal_spi_write(dev, 0x1DCU, 0x40U);
    ad9361_rf_hal_spi_write(dev, 0x1DEU, 0x40U);
    ad9361_rf_hal_spi_write(dev, 0x0D2U, 0x1CU);
    ad9361_rf_hal_spi_write(dev, 0x0D1U, 0x01U);
    ad9361_rf_hal_spi_write(dev, 0x0D0U, 0x59U);

    for (uint16_t idx = 0U; idx < 40U; ++idx) {
        ad9361_rf_hal_spi_write(dev, (uint16_t)(0x200U + idx), k_adc_sd_regs_192mhz[idx]);
    }

    /* 8. One-Shot RF + Baseband DC Calibration strictly in ENSM ALERT state (0x014=0x05)
     *    at active RX_MGC (0x24), then enter FDD with BIST=0x00!
     */
    ad9361_rf_hal_recalibrate_dc_at_gain(dev, dev->best_tx_qdb);

    return AD9361_HAL_OK;
}
