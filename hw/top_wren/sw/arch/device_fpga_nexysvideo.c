// Copyright lowRISC contributors (OpenTitan project).
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Copied (and modified) from device_fpga_genesys2.c (itself from Pavona's
// sw/device/lib/arch/device_fpga_cw305.c).

#include <stdbool.h>

#include "sw/device/lib/arch/device.h"
#include "sw/device/lib/base/macros.h"
#include "sw/device/silicon_creator/lib/drivers/ibex.h"

/**
 * @file
 * @brief Device-specific symbol definitions for the Digilent Nexys Video.
 *
 * The clock frequencies are those of top_wren's Nexys Video build
 * (`hw/top_wren/rtl/clkgen_xil7series.sv`: the 100 MHz board clock times 12
 * for the same 1200 MHz VCO as the Genesys 2), divided by 48 for main and IO
 * (`main_divide` in the chip template's board table: the Artix-7 doesn't meet
 * timing at the Genesys 2's 50 MHz), 25 for USB and 40 * 120 for AON. The
 * peripheral clock is IO / 4. Keep these, `hw/top_wren/sw/dt/fpga_nexysvideo.c`
 * and the board table in step.
 */

const device_type_t kDeviceType = kDeviceFpgaNexysVideo;

const uint64_t kClockFreqCpuMhz = 25;

const uint64_t kClockFreqCpuHz = kClockFreqCpuMhz * 1000 * 1000;

uint64_t to_cpu_cycles(uint64_t usec) { return usec * kClockFreqCpuMhz; }

const uint64_t kClockFreqPeripheralHz = 625 * 10 * 1000;  // 6.25MHz

const uint64_t kClockFreqHiSpeedPeripheralHz = 25 * 1000 * 1000;  // 25MHz (IO)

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
