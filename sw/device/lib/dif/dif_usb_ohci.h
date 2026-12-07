// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#ifndef OPENTITAN_SW_DEVICE_LIB_DIF_DIF_USB_OHCI_H_
#define OPENTITAN_SW_DEVICE_LIB_DIF_DIF_USB_OHCI_H_

/**
 * @file
 * @brief <a href="/hw/top_wren/ip/usb_ohci/README.md">USB_OHCI</a> Device
 * Interface Functions
 *
 * usb_ohci's own registers (`STATUS`) and its window onto the OHCI controller's
 * operational registers, which `ohci_regs.h` describes (offsets from the
 * window). Bring-up operations only: an OHCI driver (TinyUSB's) uses the
 * window directly. The handle and `dif_usb_ohci_init()` or
 * `dif_usb_ohci_init_from_dt()`, which create it, are generated
 * (`dif_usb_ohci_autogen.h`).
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/dif/dif_base.h"

#include "sw/device/lib/dif/autogen/dif_usb_ohci_autogen.h"

#ifdef __cplusplus
extern "C" {
#endif  // __cplusplus

/**
 * The block's bring-up status (its `STATUS` register).
 */
typedef struct dif_usb_ohci_status {
  /** The PHY side is out of reset. */
  bool phy_active;
  /** Port power switches on, bit n for port n (0-based). */
  uint32_t power;
  /** Overcurrent inputs, bit n for port n (0-based). */
  uint32_t overcurrent;
} dif_usb_ohci_status_t;

/**
 * The block's build configuration (its `BUILD_CONFIG` register): parameters the
 * top or the chip level sets per instance and per board.
 */
typedef struct dif_usb_ohci_config {
  /** Root-hub ports (`NumPorts`). */
  uint32_t num_ports;
  /** The PHY side's clock in MHz (`PhyClkMhz`). */
  uint32_t phy_clk_mhz;
} dif_usb_ohci_config_t;

/**
 * The controller's functional state (`HcControl.HCFS`).
 */
typedef enum dif_usb_ohci_state {
  kDifUsbOhciStateReset = 0,
  kDifUsbOhciStateResume = 1,
  kDifUsbOhciStateOperational = 2,
  kDifUsbOhciStateSuspend = 3,
} dif_usb_ohci_state_t;

/**
 * Reads the block's bring-up status.
 *
 * @param ohci A handle.
 * @param[out] status Out param for the status.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_get_status(const dif_usb_ohci_t *ohci,
                                     dif_usb_ohci_status_t *status);

/**
 * Reads the block's build configuration.
 *
 * @param ohci A handle.
 * @param[out] config Out param for the configuration.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_get_config(const dif_usb_ohci_t *ohci,
                                     dif_usb_ohci_config_t *config);

/**
 * Reads one of the controller's operational registers.
 *
 * @param ohci A handle.
 * @param offset The register's offset (`OHCI_*_REG_OFFSET`).
 * @param[out] value Out param for the value read.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_hc_read32(const dif_usb_ohci_t *ohci,
                                    ptrdiff_t offset, uint32_t *value);

/**
 * Writes one of the controller's operational registers.
 *
 * @param ohci A handle.
 * @param offset The register's offset (`OHCI_*_REG_OFFSET`).
 * @param value The value to write.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_hc_write32(const dif_usb_ohci_t *ohci,
                                     ptrdiff_t offset, uint32_t value);

/**
 * Resets the controller (`HcCommandStatus.HCR`) and waits for the reset to end.
 * The controller is then in UsbSuspend.
 *
 * @param ohci A handle.
 * @return `kDifUnavailable` if the reset did not end in time.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_reset(const dif_usb_ohci_t *ohci);

/**
 * Reads the controller's functional state.
 *
 * @param ohci A handle.
 * @param[out] state Out param for the state.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_get_state(const dif_usb_ohci_t *ohci,
                                    dif_usb_ohci_state_t *state);

/**
 * Starts 1 ms frames: sets the frame interval, the largest packet and the
 * periodic start as OHCI 1.0a section 5.4 suggests, the HCCA address, and
 * UsbOperational. No list is enabled.
 *
 * @param ohci A handle.
 * @param hcca_addr The HCCA's address, 256-byte aligned, in memory the
 * controller's DMA reaches.
 * @return `kDifBadArg` if `hcca_addr` is not aligned.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_start(const dif_usb_ohci_t *ohci, uint32_t hcca_addr);

/**
 * Reads the frame number (`HcFmNumber`).
 *
 * @param ohci A handle.
 * @param[out] frame_number Out param for the frame number.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_get_frame_number(const dif_usb_ohci_t *ohci,
                                           uint16_t *frame_number);

/**
 * Reads the number of root-hub ports (`HcRhDescriptorA.NDP`).
 *
 * @param ohci A handle.
 * @param[out] num_ports Out param for the number of ports.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_get_num_ports(const dif_usb_ohci_t *ohci,
                                        uint32_t *num_ports);

/**
 * Switches a root-hub port's power on or off: the global power command (ganged
 * switching) and the port's own (per-port switching).
 *
 * @param ohci A handle.
 * @param port The port, 0-based.
 * @param enable On or off.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_set_port_power(const dif_usb_ohci_t *ohci,
                                         uint32_t port, dif_toggle_t enable);

/**
 * Reads a root-hub port's status (`HcRhPortStatus`; fields
 * `OHCI_RH_PORT_STATUS_*`).
 *
 * @param ohci A handle.
 * @param port The port, 0-based.
 * @param[out] status Out param for the register's value.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_get_port_status(const dif_usb_ohci_t *ohci,
                                          uint32_t port, uint32_t *status);

/**
 * Clears a root-hub port's change bits (connect, enable, suspend, overcurrent
 * and reset status changes).
 *
 * @param ohci A handle.
 * @param port The port, 0-based.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_clear_port_changes(const dif_usb_ohci_t *ohci,
                                             uint32_t port);

/**
 * Starts a port reset (SetPortReset). The controller ends it, then sets the
 * port's reset status change (PRSC) and, with a device connected, enables
 * the port.
 *
 * @param ohci A handle.
 * @param port The port, 0-based.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ohci_reset_port(const dif_usb_ohci_t *ohci, uint32_t port);

#ifdef __cplusplus
}  // extern "C"
#endif  // __cplusplus

#endif  // OPENTITAN_SW_DEVICE_LIB_DIF_DIF_USB_OHCI_H_
