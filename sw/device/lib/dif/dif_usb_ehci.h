// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#ifndef OPENTITAN_SW_DEVICE_LIB_DIF_DIF_USB_EHCI_H_
#define OPENTITAN_SW_DEVICE_LIB_DIF_DIF_USB_EHCI_H_

/**
 * @file
 * @brief <a href="/hw/vendor/usb_ehci/README.md">USB_EHCI</a> Device
 * Interface Functions
 *
 * Bring-up operations only: the block's status and configuration, the
 * controller's reset and run state, and the root ports. An EHCI driver
 * (TinyUSB's) does the transfers, and uses the EHCI registers directly:
 * `usb_ehci_regs.h` has them all, from `HCCAPBASE`. The handle and
 * `dif_usb_ehci_init()` or `dif_usb_ehci_init_from_dt()`, which create it, are
 * generated (`dif_usb_ehci_autogen.h`), with the interrupt functions.
 */

#include <stdbool.h>
#include <stdint.h>

#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/dif/dif_base.h"

#include "sw/device/lib/dif/autogen/dif_usb_ehci_autogen.h"

#ifdef __cplusplus
extern "C" {
#endif  // __cplusplus

/**
 * The block's bring-up status (its `STATUS` register).
 */
typedef struct dif_usb_ehci_status {
  /** The PHY side is out of reset and its clock runs. */
  bool usb_active;
  /** Port power switches on, bit n for port n (0-based). */
  uint32_t power;
  /** Overcurrent inputs, bit n for port n (0-based). */
  uint32_t overcurrent;
} dif_usb_ehci_status_t;

/**
 * The block's build configuration (its `BUILD_CONFIG` register).
 */
typedef struct dif_usb_ehci_config {
  /** Root-hub ports (`NumPorts`). */
  uint32_t num_ports;
  /** The packet buffer's slots (`NumSlots`). */
  uint32_t num_slots;
  /** Built with the companion controller's port interface (`Companion`). */
  bool companion;
  /** Built with the root-port transaction translator (`RootPortTt`). */
  bool root_port_tt;
} dif_usb_ehci_config_t;

/**
 * A device's speed, as `PORTSC.PSPD` has it.
 */
typedef enum dif_usb_ehci_speed {
  kDifUsbEhciSpeedFull = 0,
  kDifUsbEhciSpeedLow = 1,
  kDifUsbEhciSpeedHigh = 2,
} dif_usb_ehci_speed_t;

/**
 * A root port's state (its `PORTSC` register).
 */
typedef struct dif_usb_ehci_port_status {
  /** A device is connected. */
  bool connected;
  /** The port is enabled. */
  bool enabled;
  /** The port is in reset, or the controller has not ended the reset yet. */
  bool in_reset;
  /** The port's power switch is on. */
  bool powered;
  /** The port's overcurrent input is on. */
  bool overcurrent;
  /** `connected` has changed since `dif_usb_ehci_clear_port_changes()`. */
  bool connect_change;
  /** The port was disabled by an error since then. */
  bool enable_change;
  /** `overcurrent` has changed since then. */
  bool overcurrent_change;
  /** The device's speed, once a port reset has ended. */
  dif_usb_ehci_speed_t speed;
} dif_usb_ehci_port_status_t;

/**
 * Reads the block's bring-up status.
 *
 * @param ehci A handle.
 * @param[out] status Out param for the status.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ehci_get_status(const dif_usb_ehci_t *ehci,
                                     dif_usb_ehci_status_t *status);

/**
 * Reads the block's build configuration.
 *
 * @param ehci A handle.
 * @param[out] config Out param for the configuration.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ehci_get_config(const dif_usb_ehci_t *ehci,
                                     dif_usb_ehci_config_t *config);

/**
 * Reads the address of the DMA access whose error halted the controller
 * (`USBSTS.HSE`).
 *
 * @param ehci A handle.
 * @param[out] address Out param for the address.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ehci_get_dma_error_address(const dif_usb_ehci_t *ehci,
                                                uint32_t *address);

/**
 * Resets the controller (`USBCMD.HCRESET`), waits for the reset to end and
 * selects host mode (`USBMODE.CM`), which controllers with a root-port
 * transaction translator need after each reset. The controller is then halted
 * and its ports are not powered.
 *
 * @param ehci A handle.
 * @return `kDifUnavailable` if the reset did not end in time.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ehci_reset(const dif_usb_ehci_t *ehci);

/**
 * Starts or stops the controller (`USBCMD.RS`) and waits until it runs or has
 * halted (`USBSTS.HCHALTED`). The schedules' enables are left as they are.
 *
 * @param ehci A handle.
 * @param enable Run or stop.
 * @return `kDifUnavailable` if the controller did not follow in time.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ehci_set_running(const dif_usb_ehci_t *ehci,
                                      dif_toggle_t enable);

/**
 * Switches a root port's power on or off.
 *
 * @param ehci A handle.
 * @param port The port, 0-based.
 * @param enable On or off.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ehci_set_port_power(const dif_usb_ehci_t *ehci,
                                         uint32_t port, dif_toggle_t enable);

/**
 * Reads a root port's state.
 *
 * @param ehci A handle.
 * @param port The port, 0-based.
 * @param[out] status Out param for the state.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ehci_get_port_status(const dif_usb_ehci_t *ehci,
                                          uint32_t port,
                                          dif_usb_ehci_port_status_t *status);

/**
 * Clears a root port's change bits (connect, enable and overcurrent changes).
 *
 * @param ehci A handle.
 * @param port The port, 0-based.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ehci_clear_port_changes(const dif_usb_ehci_t *ehci,
                                             uint32_t port);

/**
 * Starts or ends a root port's reset. Software times the reset (at least 50 ms
 * on a root port, USB 2.0 section 7.1.7.5), with the controller running. After
 * the end, the controller takes up to 2 ms until `in_reset` reads false; the
 * port is then enabled, if a device is connected.
 *
 * @param ehci A handle.
 * @param port The port, 0-based.
 * @param enable Start or end the reset.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_usb_ehci_set_port_reset(const dif_usb_ehci_t *ehci,
                                         uint32_t port, dif_toggle_t enable);

#ifdef __cplusplus
}  // extern "C"
#endif  // __cplusplus

#endif  // OPENTITAN_SW_DEVICE_LIB_DIF_DIF_USB_EHCI_H_
