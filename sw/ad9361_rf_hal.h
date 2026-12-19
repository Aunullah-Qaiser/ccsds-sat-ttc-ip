/**
 * @file ad9361_rf_hal.h
 * @brief Zero-Dependency Bare-Metal C11 AD9361 S-Band RF Transceiver &
 *        LVDS DDR Bridge Hardware Abstraction Layer (HAL) for Stage 2B/2C/3.
 *
 * Interfaces directly with `board_support/adrv9361_z7035/ad9361_lvds_if_bridge.v`
 * at `0x43C4_0000` (and AXI GPIO Straps at `0x4120_0000`) while keeping `rtl/`
 * 100% vendor-neutral. Implements the complete Analog Devices AD9361 (UG-570 /
 * UG-672) bare-metal SPI initialization, 2200.00 MHz S-Band RFPLL synthesizer
 * programming, 192 MHz Sigma-Delta ADC loop filter table, RX/TX BBF tuning,
 * post-gain-sweep one-shot RF/BB DC offset calibration, dynamic quiet squelch
 * floor discovery, 4-quadrant phase rotation, and single-cable (TX1A -> RX1A)
 * channel swap (`Reg 0x010[5:4]`).
 */

#ifndef AD9361_RF_HAL_H
#define AD9361_RF_HAL_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ========================================================================== */
/* 1. AD9361 LVDS Bridge AXI4-Lite Register Offsets (Base: 0x43C4_0000)       */
/* ========================================================================== */
#define AD9361_BRIDGE_REG_ID_VER      0x00U /**< RO: Bridge ID (0xAD936102) */
#define AD9361_BRIDGE_REG_CTRL        0x04U /**< RW: [31:16]=Squelch, [11]=FIFO_Clr, [6]=1R1T, [3:0]=GPIO */
#define AD9361_BRIDGE_REG_STATUS      0x08U /**< RO: [0]=l_clk_alive, [1]=rx_frame_lock */
#define AD9361_BRIDGE_REG_CLK_HZ      0x0CU /**< RO: Measured AD9361 DATA_CLK in Hz */
#define AD9361_BRIDGE_REG_SPI_CMD     0x10U /**< RW: [31]=Wr/Busy, [17:8]=RegAddr, [7:0]=Data */
#define AD9361_BRIDGE_REG_CH1_TX_CNT  0x14U /**< RO: Uplink Ch1 TX sample count */
#define AD9361_BRIDGE_REG_CH1_RX_CNT  0x18U /**< RO: Uplink Ch1 RX sample count */
#define AD9361_BRIDGE_REG_CH2_TX_CNT  0x1CU /**< RO: Downlink Ch2 TX sample count */
#define AD9361_BRIDGE_REG_CH2_RX_CNT  0x20U /**< RO: Downlink Ch2 RX sample count */
#define AD9361_BRIDGE_REG_CH1_LAST_IQ 0x24U /**< RO: [27:16]=RX1_Q (s12), [11:0]=RX1_I (s12) */
#define AD9361_BRIDGE_REG_CH2_LAST_IQ 0x28U /**< RO: [27:16]=RX2_Q (s12), [11:0]=RX2_I (s12) */
#define AD9361_BRIDGE_REG_SQUELCH_CFG 0x2CU /**< RW: [15:8]=Hangover, [7:4]=Shift, [1]=Bypass, [0]=Adapt */
#define AD9361_BRIDGE_REG_SQUELCH_DBG 0x30U /**< RO: [27:16]=Ch2_Eff_Thr, [11:0]=Ch1_Eff_Thr */
#define AD9361_BRIDGE_REG_HIL_CTRL    0x34U /**< RW: [0]=En, [1]=RF_Byp, [2]=DL_En, [4:3]=Mode, [5]=DoppRamp, [6]=Rician, [7]=Fade, [8]=PN, [9]=PA, [10]=IQImb, [11]=Inv180, [19:12]=Sigma, [23:20]=Delay, [26:24]=MP_Att, [30:27]=MP_Tap, [31]=SoftRst */
#define AD9361_BRIDGE_REG_HIL_DOPPLER 0x38U /**< RW: [11:0]=InitStep(s12), [19:12]=Rate(s8), [31:20]=MP_DoppStep(s12) */
#define AD9361_BRIDGE_REG_HIL_RAMPDIV 0x3CU /**< RW: [19:0]=Doppler_Ramp_Div (0..1,048,575) */
#define AD9361_BRIDGE_REG_HIL_FADE    0x40U /**< RW: [8:0]=Fade_Gain_Q8 (0..256), [16:9]=RampRate, [19:17]=PreDAC_TX_Shift(0..4), [20]=BypassFlush */
#define AD9361_BRIDGE_REG_HIL_STATUS  0x44U /**< RO: [11:0]=Inst_Dopp(s12), [20:12]=Inst_Fade_Q8, [21]=Fade_Active */
#define AD9361_BRIDGE_REG_HIL_IQ_CNT     0x48U /**< RO: [31:0]=UL_HIL_Total_IQ_Samples */
#define AD9361_BRIDGE_REG_HIL_UL_PWR_SUM 0x4CU /**< RO: [31:0]=sum((I^2+Q^2)>>8) over UL HIL samples */
#define AD9361_BRIDGE_REG_HIL_UL_PWR_CNT 0x50U /**< RO: [31:0]=Active UL HIL sample count */
#define AD9361_BRIDGE_REG_HIL_DL_PWR_SUM 0x54U /**< RO: [31:0]=sum((I^2+Q^2)>>8) over DL HIL samples */
#define AD9361_BRIDGE_REG_HIL_DL_PWR_CNT 0x58U /**< RO: [31:0]=Active DL HIL sample count */

#define AD9361_BRIDGE_EXPECTED_ID     0xAD936102UL
#define AD9361_PRODUCT_ID_EXPECTED    0x0AU

/* ========================================================================== */
/* 2. Status Codes & Data Structures                                          */
/* ========================================================================== */
#define AD9361_HAL_OK                  0
#define AD9361_HAL_ERR_NULL_PTR       -1
#define AD9361_HAL_ERR_BRIDGE_ID      -2
#define AD9361_HAL_ERR_SPI_PROD_ID    -3
#define AD9361_HAL_ERR_BBPLL_LOCK     -4
#define AD9361_HAL_ERR_RX_RFPLL_LOCK  -5
#define AD9361_HAL_ERR_TX_RFPLL_LOCK  -6

typedef struct {
    int16_t  i_lsb;
    int16_t  q_lsb;
    uint16_t peak_lsb;
} ad9361_iq_sample_t;

typedef struct {
    volatile uint32_t *bridge_base;
    volatile uint32_t *gpio_base;
    uint8_t            reg_002_tx;
    uint8_t            reg_003_rx;
    uint8_t            reg_00a_clk;
    uint8_t            best_port_004;
    uint16_t           best_tx_qdb;
    uint8_t            best_rx_mgc_idx;
    uint16_t           active_squelch_lsb;
    uint16_t           ch1_burst_peak_lsb;
    uint16_t           ch2_burst_peak_lsb;
    bool               single_cable_ch_swap;
} ad9361_rf_dev_t;

/* ========================================================================== */
/* 3. Public AD9361 RF & Bridge HAL Prototypes                                */
/* ========================================================================== */
int      ad9361_rf_hal_init(ad9361_rf_dev_t *dev,
                            volatile uint32_t *bridge_base,
                            volatile uint32_t *gpio_base);

void     ad9361_rf_hal_delay_us(const ad9361_rf_dev_t *dev, uint32_t us);
void     ad9361_rf_hal_spi_write(const ad9361_rf_dev_t *dev, uint16_t reg_addr, uint8_t val);
uint8_t  ad9361_rf_hal_spi_read(const ad9361_rf_dev_t *dev, uint16_t reg_addr);
bool     ad9361_rf_hal_wait_spi_bit(const ad9361_rf_dev_t *dev,
                                    uint16_t reg_addr,
                                    uint8_t bit_idx,
                                    uint8_t exp_val,
                                    uint32_t timeout_polls);

uint32_t ad9361_rf_hal_make_bridge_ctrl(uint16_t squelch_lsb, bool mode_1r1t, bool clr_fifo);
void     ad9361_rf_hal_unpack_iq(uint32_t raw_word, ad9361_iq_sample_t *out);

void     ad9361_rf_hal_gate_phy_fifos(const ad9361_rf_dev_t *dev);
void     ad9361_rf_hal_set_tx_atten_qdb(const ad9361_rf_dev_t *dev, uint16_t qdb);
void     ad9361_rf_hal_set_rx_mgc_gain(const ad9361_rf_dev_t *dev, uint8_t rx_idx);
void     ad9361_rf_hal_set_phase_and_framing(const ad9361_rf_dev_t *dev,
                                             uint8_t quad_idx,
                                             uint8_t base_010,
                                             uint8_t r011,
                                             bool ch_swap_en);

int      ad9361_rf_hal_configure_sband_2200mhz(ad9361_rf_dev_t *dev);
void     ad9361_rf_hal_recalibrate_dc_at_gain(const ad9361_rf_dev_t *dev, uint16_t saved_tx_qdb);
uint16_t ad9361_rf_hal_find_quiet_squelch(const ad9361_rf_dev_t *dev, uint16_t start_sq);

#ifdef __cplusplus
}
#endif

#endif /* AD9361_RF_HAL_H */
