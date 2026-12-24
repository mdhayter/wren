// Copyright lowRISC contributors (OpenTitan project).
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Copied (and modified) from sw/device/lib/arch/device_fpga_cw305.c.

#include <stdbool.h>
#include <stdint.h>

#include "sw/device/lib/arch/device.h"
#include "sw/device/lib/base/macros.h"

/**
 * @file
 * @brief Device-specific symbol definitions for the Wren tops' FPGA boards.
 *
 * The build defines, from the board table in `util/wren_boards.py`:
 * - WREN_DEVICE_TYPE: the board;
 * - WREN_MAIN_HZ, WREN_IO_HZ: the main and IO clocks, which the chip template
 *   makes from the same table (`hw/wren/rtl/clkgen_xil7series.sv`: a 1200 MHz
 *   VCO and a divider for each).
 * The peripheral clock is IO / 4. USB is the VCO divided by 25, and AON by
 * 40 * 120.
 */

const device_type_t kDeviceType = WREN_DEVICE_TYPE;

// Rounded down: the main clock need not be a whole number of MHz.
const uint64_t kClockFreqCpuMhz = WREN_MAIN_HZ / (1000 * 1000);

const uint64_t kClockFreqCpuHz = WREN_MAIN_HZ;

// Cycles in a microsecond, in 1/1024ths. This and the result below are rounded
// up, so that a wait is never too short.
static const uint64_t kCpuCyclesPerUsecX1024 =
    (WREN_MAIN_HZ * UINT64_C(1024) + 999999) / 1000000;

uint64_t to_cpu_cycles(uint64_t usec) {
  return (usec * kCpuCyclesPerUsecX1024 + 1023) >> 10;
}

const uint64_t kClockFreqPeripheralHz = WREN_IO_HZ / 4;

const uint64_t kClockFreqHiSpeedPeripheralHz = WREN_IO_HZ;  // IO

const uint64_t kClockFreqUsbHz = 48 * 1000 * 1000;  // 48MHz

const uint64_t kClockFreqAonHz = 250 * 1000;  // 250kHz

const uint64_t kUartBaudrate = 115200;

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

uintptr_t device_test_status_address(void) { return 0; }

uintptr_t device_log_bypass_uart_address(void) { return 0; }
