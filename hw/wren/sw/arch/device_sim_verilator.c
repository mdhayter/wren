// Copyright lowRISC contributors (OpenTitan project).
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Copied (and modified) from Pavona's
// sw/device/lib/arch/device_sim_verilator.c: for a core that isn't
// Ibex (WREN_RV_CORE_*).

#include <assert.h>
#include <stdbool.h>

#include "sw/device/lib/arch/device.h"

#if defined(WREN_RV_CORE_KUDU)
#include "hw/top/dt/rv_core_kudu.h"

#include "hw/top/rv_core_kudu_regs.h"
#elif defined(WREN_RV_CORE_VEXII)
#include "hw/top/dt/rv_core_vexii.h"

#include "hw/top/rv_core_vexii_regs.h"
#else
#error "Define the core: WREN_RV_CORE_KUDU or WREN_RV_CORE_VEXII"
#endif

/**
 * @file
 * @brief Device-specific symbol definitions for the Verilator device.
 */

const device_type_t kDeviceType = kDeviceSimVerilator;

#define CPU_FREQ_HZ (500 * 1000)
const uint64_t kClockFreqCpuHz = CPU_FREQ_HZ;  // 500kHz

// This function is specific for the frequency above. Notice since the cycle
// time is 2 us we round up.
uint64_t to_cpu_cycles(uint64_t usec) {
  static_assert(CPU_FREQ_HZ == 500 * 1000,
                "The verilator to_cpu_cycles function needs refactoring.");
  return (usec + 1) / 2;
}

const uint64_t kClockFreqHiSpeedPeripheralHz = 500 * 1000;  // 500kHz

// The Verilator model runs the IO clock at the high-speed peripheral frequency
// above. The peripheral (UART) clock keeps the top's ratio to it. This assumes
// the UART is on the IO clock or a divided IO clock.
static_assert(OPENTITAN_UART0_CLOCK_FREQ_HZ <= OPENTITAN_CLOCK_IO_FREQ_HZ &&
                  OPENTITAN_CLOCK_IO_FREQ_HZ % OPENTITAN_UART0_CLOCK_FREQ_HZ ==
                      0,
              "The UART clock must be the IO clock or a divided IO clock");
const uint64_t kClockFreqPeripheralHz =
    kClockFreqHiSpeedPeripheralHz /
    (OPENTITAN_CLOCK_IO_FREQ_HZ / OPENTITAN_UART0_CLOCK_FREQ_HZ);

const uint64_t kClockFreqUsbHz = 500 * 1000;  // 500kHz

const uint64_t kClockFreqAonHz = 125 * 1000;  // 125kHz

const uint64_t kUartBaudrate = 7200;

const uint32_t kUartNCOValue =
    CALCULATE_UART_NCO(kUartBaudrate, kClockFreqPeripheralHz);

const uint32_t kUartBaud115K =
    CALCULATE_UART_NCO(115200, kClockFreqPeripheralHz);
const uint32_t kUartBaud230K =
    CALCULATE_UART_NCO(115200 * 2, kClockFreqPeripheralHz);
const uint32_t kUartBaud460K =
    CALCULATE_UART_NCO(115200 * 4, kClockFreqPeripheralHz);
const uint32_t kUartBaud921K =
    CALCULATE_UART_NCO(115200 * 8, kClockFreqPeripheralHz);
const uint32_t kUartBaud1M33 =
    CALCULATE_UART_NCO(1333333, kClockFreqPeripheralHz);
const uint32_t kUartBaud1M50 =
    CALCULATE_UART_NCO(1500000, kClockFreqPeripheralHz);

const uint32_t kAstCheckPollCpuCycles =
    CALCULATE_AST_CHECK_POLL_CPU_CYCLES(kClockFreqCpuHz);

uintptr_t device_test_status_address(void) {
#if defined(WREN_RV_CORE_KUDU)
  return (uintptr_t)dt_rv_core_kudu_primary_reg_block(kDtRvCoreKudu) +
         RV_CORE_KUDU_DV_SIM_WINDOW_REG_OFFSET;
#else
  return (uintptr_t)dt_rv_core_vexii_primary_reg_block(kDtRvCoreVexii) +
         RV_CORE_VEXII_DV_SIM_WINDOW_REG_OFFSET;
#endif
}

uintptr_t device_log_bypass_uart_address(void) { return 0; }
