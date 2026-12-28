// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Copied (and modified) from Mocha's sw/device/lib/tinyusb/tusb_config.h.

#ifndef OPENTITAN_SW_DEVICE_LIB_TINYUSB_TUSB_CONFIG_H_
#define OPENTITAN_SW_DEVICE_LIB_TINYUSB_TUSB_CONFIG_H_

// TinyUSB configuration for usb_ohci in a Pavona top: a USB host (full and low
// speed), bare metal, polled, no RTOS.

#include <stdint.h>

#include "hw/top/dt/usb_ohci.h"

#include "hw/top/usb_ohci_regs.h"  // Generated.

#define CFG_TUSB_MCU OPT_MCU_NONE
#define CFG_TUSB_OS OPT_OS_NONE
#define CFG_TUSB_DEBUG 0

// The controller: TUP_USBIP_OHCI_GENERIC (Mocha's patch), its registers in
// usb_ohci's window, the top's first usb_ohci from the devicetree.
#define TUP_USBIP_OHCI
#define TUP_USBIP_OHCI_GENERIC
// The root-hub ports: usb_ohci's NumPorts in the top, which TinyUSB needs when
// it is built (2 by default); a top with another count defines it for its
// build.
// TinyUSB numbers each root port as a host port (rhport) of its own, all
// serviced by tuh_int_handler(BOARD_TUH_RHPORT).
#ifndef TUP_OHCI_RHPORTS
#define TUP_OHCI_RHPORTS 2
#endif
#define OHCI_REG                                                  \
  ((ohci_registers_t *)((uintptr_t)dt_usb_ohci_primary_reg_block( \
                            kDtUsbOhciFirst) +                    \
                        USB_OHCI_OHCI_REG_OFFSET))

#define BOARD_TUH_RHPORT 0
#define CFG_TUH_ENABLED 1
#define CFG_TUH_MAX_SPEED OPT_MODE_FULL_SPEED
#define CFG_TUSB_RHPORT0_MODE (OPT_MODE_HOST | OPT_MODE_FULL_SPEED)

// The controller reaches main SRAM only, where all data is. The cores have no
// data cache, so nothing needs a section of its own.
#define CFG_TUH_MEM_SECTION
#define CFG_TUH_MEM_ALIGN __attribute__((aligned(4)))

#define CFG_TUH_ENUMERATION_BUFSIZE 256
#ifndef CFG_TUH_HUB
#define CFG_TUH_HUB 0
#endif
#ifndef CFG_TUH_DEVICE_MAX
#define CFG_TUH_DEVICE_MAX (CFG_TUH_HUB ? 4 : 1)
#endif
#define CFG_TUH_CDC 0
#ifndef CFG_TUH_HID
#define CFG_TUH_HID 0
#endif
#ifndef CFG_TUH_MSC
#define CFG_TUH_MSC 0
#endif
// One logical unit: a flash drive has one.
#define CFG_TUH_MSC_MAXLUN 1
#define CFG_TUH_VENDOR 0

#endif  // OPENTITAN_SW_DEVICE_LIB_TINYUSB_TUSB_CONFIG_H_
