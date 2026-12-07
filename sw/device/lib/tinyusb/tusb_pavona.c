// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Copied (and modified) from Mocha's sw/device/lib/tinyusb/tusb_mocha.c.

// TinyUSB's platform hooks for a Pavona top's Ibex: bare metal, no MMU, polled.

#include <stdint.h>

#include "sw/device/lib/arch/device.h"
#include "sw/device/lib/base/math.h"
#include "sw/device/lib/runtime/ibex.h"
#include "tusb.h"

// Milliseconds from Ibex's cycle counter.
uint32_t tusb_time_millis_api(void) {
  return (uint32_t)udiv64_slow(ibex_mcycle_read(), kClockFreqCpuHz / 1000,
                               NULL);
}

// No MMU: physical and virtual addresses are the same.
void *tusb_app_virt_to_phys(void *virt_addr) { return virt_addr; }

void *tusb_app_phys_to_virt(void *phys_addr) { return phys_addr; }

// Polled: the application calls tuh_int_handler() from its loop, so there is no
// interrupt to switch.
void hcd_int_enable(uint8_t rhport) { (void)rhport; }

void hcd_int_disable(uint8_t rhport) { (void)rhport; }
