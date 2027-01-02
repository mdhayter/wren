// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "sw/device/lib/dif/dif_usb_ehci.h"

#include "sw/device/lib/base/bitfield.h"

#include "hw/top/usb_ehci_regs.h"  // Generated.

// Polls of a register for the end of a reset or a stop. A stop may take 16
// microframes (EHCI 1.0 section 2.3.1): 2 ms, which is under 100,000 reads of a
// block on a 100 MHz bus.
static const uint32_t kPolls = 100000;
// USBMODE.CM's value for a host.
static const uint32_t kModeHost = 3;

// PORTSC's write-1-to-clear bits: writing back what was read would clear them.
static const uint32_t kPortChanges = (1u << USB_EHCI_PORTSC_0_CSC_0_BIT) |
                                     (1u << USB_EHCI_PORTSC_0_PEDC_0_BIT) |
                                     (1u << USB_EHCI_PORTSC_0_OCC_0_BIT);

static ptrdiff_t port_offset(uint32_t port) {
  return USB_EHCI_PORTSC_0_REG_OFFSET + (ptrdiff_t)(port * sizeof(uint32_t));
}

static bool port_valid(const dif_usb_ehci_t *ehci, uint32_t port) {
  uint32_t reg =
      mmio_region_read32(ehci->base_addr, USB_EHCI_BUILD_CONFIG_REG_OFFSET);
  return port <
         bitfield_field32_read(reg, USB_EHCI_BUILD_CONFIG_NUM_PORTS_FIELD);
}

// Waits until a register's bit has a value.
static dif_result_t wait_bit(const dif_usb_ehci_t *ehci, ptrdiff_t offset,
                             bitfield_bit32_index_t bit, bool value) {
  for (uint32_t i = 0; i < kPolls; ++i) {
    uint32_t reg = mmio_region_read32(ehci->base_addr, offset);
    if (bitfield_bit32_read(reg, bit) == value) {
      return kDifOk;
    }
  }
  return kDifUnavailable;
}

dif_result_t dif_usb_ehci_get_status(const dif_usb_ehci_t *ehci,
                                     dif_usb_ehci_status_t *status) {
  if (ehci == NULL || status == NULL) {
    return kDifBadArg;
  }
  uint32_t reg =
      mmio_region_read32(ehci->base_addr, USB_EHCI_STATUS_REG_OFFSET);
  status->usb_active = bitfield_bit32_read(reg, USB_EHCI_STATUS_USB_ACTIVE_BIT);
  status->power = bitfield_field32_read(reg, USB_EHCI_STATUS_POWER_FIELD);
  status->overcurrent =
      bitfield_field32_read(reg, USB_EHCI_STATUS_OVERCURRENT_FIELD);
  return kDifOk;
}

dif_result_t dif_usb_ehci_get_config(const dif_usb_ehci_t *ehci,
                                     dif_usb_ehci_config_t *config) {
  if (ehci == NULL || config == NULL) {
    return kDifBadArg;
  }
  uint32_t reg =
      mmio_region_read32(ehci->base_addr, USB_EHCI_BUILD_CONFIG_REG_OFFSET);
  config->num_ports =
      bitfield_field32_read(reg, USB_EHCI_BUILD_CONFIG_NUM_PORTS_FIELD);
  config->num_slots =
      bitfield_field32_read(reg, USB_EHCI_BUILD_CONFIG_NUM_SLOTS_FIELD);
  config->companion =
      bitfield_bit32_read(reg, USB_EHCI_BUILD_CONFIG_COMPANION_BIT);
  config->root_port_tt =
      bitfield_bit32_read(reg, USB_EHCI_BUILD_CONFIG_ROOT_PORT_TT_BIT);
  return kDifOk;
}

dif_result_t dif_usb_ehci_get_dma_error_address(const dif_usb_ehci_t *ehci,
                                                uint32_t *address) {
  if (ehci == NULL || address == NULL) {
    return kDifBadArg;
  }
  *address =
      mmio_region_read32(ehci->base_addr, USB_EHCI_DMA_ERR_ADDR_REG_OFFSET);
  return kDifOk;
}

dif_result_t dif_usb_ehci_reset(const dif_usb_ehci_t *ehci) {
  if (ehci == NULL) {
    return kDifBadArg;
  }
  mmio_region_write32(
      ehci->base_addr, USB_EHCI_USBCMD_REG_OFFSET,
      bitfield_bit32_write(0, USB_EHCI_USBCMD_HCRESET_BIT, true));
  dif_result_t result = wait_bit(ehci, USB_EHCI_USBCMD_REG_OFFSET,
                                 USB_EHCI_USBCMD_HCRESET_BIT, false);
  if (result != kDifOk) {
    return result;
  }
  // Without the translator USBMODE ignores the write.
  mmio_region_write32(
      ehci->base_addr, USB_EHCI_USBMODE_REG_OFFSET,
      bitfield_field32_write(0, USB_EHCI_USBMODE_CM_FIELD, kModeHost));
  return kDifOk;
}

dif_result_t dif_usb_ehci_set_running(const dif_usb_ehci_t *ehci,
                                      dif_toggle_t enable) {
  if (ehci == NULL || !dif_is_valid_toggle(enable)) {
    return kDifBadArg;
  }
  bool run = dif_toggle_to_bool(enable);
  uint32_t reg =
      mmio_region_read32(ehci->base_addr, USB_EHCI_USBCMD_REG_OFFSET);
  mmio_region_write32(ehci->base_addr, USB_EHCI_USBCMD_REG_OFFSET,
                      bitfield_bit32_write(reg, USB_EHCI_USBCMD_RS_BIT, run));
  return wait_bit(ehci, USB_EHCI_USBSTS_REG_OFFSET,
                  USB_EHCI_USBSTS_HCHALTED_BIT, !run);
}

dif_result_t dif_usb_ehci_set_port_power(const dif_usb_ehci_t *ehci,
                                         uint32_t port, dif_toggle_t enable) {
  if (ehci == NULL || !dif_is_valid_toggle(enable) || !port_valid(ehci, port)) {
    return kDifBadArg;
  }
  uint32_t reg = mmio_region_read32(ehci->base_addr, port_offset(port));
  reg = bitfield_bit32_write(reg & ~kPortChanges, USB_EHCI_PORTSC_0_PP_0_BIT,
                             dif_toggle_to_bool(enable));
  mmio_region_write32(ehci->base_addr, port_offset(port), reg);
  return kDifOk;
}

dif_result_t dif_usb_ehci_get_port_status(const dif_usb_ehci_t *ehci,
                                          uint32_t port,
                                          dif_usb_ehci_port_status_t *status) {
  if (ehci == NULL || status == NULL || !port_valid(ehci, port)) {
    return kDifBadArg;
  }
  uint32_t reg = mmio_region_read32(ehci->base_addr, port_offset(port));
  *status = (dif_usb_ehci_port_status_t){
      .connected = bitfield_bit32_read(reg, USB_EHCI_PORTSC_0_CCS_0_BIT),
      .enabled = bitfield_bit32_read(reg, USB_EHCI_PORTSC_0_PED_0_BIT),
      .in_reset = bitfield_bit32_read(reg, USB_EHCI_PORTSC_0_PR_0_BIT),
      .powered = bitfield_bit32_read(reg, USB_EHCI_PORTSC_0_PP_0_BIT),
      .overcurrent = bitfield_bit32_read(reg, USB_EHCI_PORTSC_0_OCA_0_BIT),
      .connect_change = bitfield_bit32_read(reg, USB_EHCI_PORTSC_0_CSC_0_BIT),
      .enable_change = bitfield_bit32_read(reg, USB_EHCI_PORTSC_0_PEDC_0_BIT),
      .overcurrent_change =
          bitfield_bit32_read(reg, USB_EHCI_PORTSC_0_OCC_0_BIT),
      .speed = (dif_usb_ehci_speed_t)bitfield_field32_read(
          reg, USB_EHCI_PORTSC_0_PSPD_0_FIELD),
  };
  return kDifOk;
}

dif_result_t dif_usb_ehci_clear_port_changes(const dif_usb_ehci_t *ehci,
                                             uint32_t port) {
  if (ehci == NULL || !port_valid(ehci, port)) {
    return kDifBadArg;
  }
  uint32_t reg = mmio_region_read32(ehci->base_addr, port_offset(port));
  mmio_region_write32(ehci->base_addr, port_offset(port), reg | kPortChanges);
  return kDifOk;
}

dif_result_t dif_usb_ehci_set_port_reset(const dif_usb_ehci_t *ehci,
                                         uint32_t port, dif_toggle_t enable) {
  if (ehci == NULL || !dif_is_valid_toggle(enable) || !port_valid(ehci, port)) {
    return kDifBadArg;
  }
  uint32_t reg = mmio_region_read32(ehci->base_addr, port_offset(port));
  reg &= ~kPortChanges;
  reg = bitfield_bit32_write(reg, USB_EHCI_PORTSC_0_PR_0_BIT,
                             dif_toggle_to_bool(enable));
  // Table 2-16: PED must be written 0 with PR = 1.
  reg = bitfield_bit32_write(reg, USB_EHCI_PORTSC_0_PED_0_BIT, false);
  mmio_region_write32(ehci->base_addr, port_offset(port), reg);
  return kDifOk;
}
