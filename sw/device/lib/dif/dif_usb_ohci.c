// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "sw/device/lib/dif/dif_usb_ohci.h"

#include "sw/device/lib/base/bitfield.h"

#include "hw/top/usb_ohci_regs.h"                    // Generated.
#include "hw/top_wren/ip/usb_ohci/data/ohci_regs.h"  // Generated.

// 1 ms frames: 12000 full-speed bit times, minus 1.
static const uint32_t kFrameInterval = 11999;
// OHCI 1.0a 5.4: FSMPS = (FI - MAXIMUM_OVERHEAD) * 6 / 7, with an overhead of
// 210 bit times; periodic lists start at 90% of the frame.
static const uint32_t kMaxOverhead = 210;
// Polls of HCR: the specification allows the reset 10 us, a few hundred reads.
static const uint32_t kResetPolls = 10000;
// Root-hub port registers: one word per port from HcRhPortStatus[1].
static const uint32_t kMaxPorts = OHCI_PARAM_MAX_PORTS;

// The controller's operational registers: the block's `ohci` window.
static mmio_region_t hc_regs(const dif_usb_ohci_t *ohci) {
  return mmio_region_from_addr((uintptr_t)ohci->base_addr.base +
                               USB_OHCI_OHCI_REG_OFFSET);
}

static ptrdiff_t port_offset(uint32_t port) {
  return OHCI_RH_PORT_STATUS_0_REG_OFFSET +
         (ptrdiff_t)(port * sizeof(uint32_t));
}

static bool port_valid(const dif_usb_ohci_t *ohci, uint32_t port) {
  if (port >= kMaxPorts) {
    return false;
  }
  uint32_t desc_a =
      mmio_region_read32(hc_regs(ohci), OHCI_RH_DESCRIPTOR_A_REG_OFFSET);
  return port < bitfield_field32_read(desc_a, OHCI_RH_DESCRIPTOR_A_NDP_FIELD);
}

dif_result_t dif_usb_ohci_get_status(const dif_usb_ohci_t *ohci,
                                     dif_usb_ohci_status_t *status) {
  if (ohci == NULL || status == NULL) {
    return kDifBadArg;
  }
  uint32_t reg =
      mmio_region_read32(ohci->base_addr, USB_OHCI_STATUS_REG_OFFSET);
  status->phy_active = bitfield_bit32_read(reg, USB_OHCI_STATUS_PHY_ACTIVE_BIT);
  status->power = bitfield_field32_read(reg, USB_OHCI_STATUS_POWER_FIELD);
  status->overcurrent =
      bitfield_field32_read(reg, USB_OHCI_STATUS_OVERCURRENT_FIELD);
  return kDifOk;
}

dif_result_t dif_usb_ohci_get_config(const dif_usb_ohci_t *ohci,
                                     dif_usb_ohci_config_t *config) {
  if (ohci == NULL || config == NULL) {
    return kDifBadArg;
  }
  uint32_t reg =
      mmio_region_read32(ohci->base_addr, USB_OHCI_BUILD_CONFIG_REG_OFFSET);
  config->num_ports =
      bitfield_field32_read(reg, USB_OHCI_BUILD_CONFIG_NUM_PORTS_FIELD);
  config->phy_clk_mhz =
      bitfield_field32_read(reg, USB_OHCI_BUILD_CONFIG_PHY_CLK_MHZ_FIELD);
  return kDifOk;
}

dif_result_t dif_usb_ohci_hc_read32(const dif_usb_ohci_t *ohci,
                                    ptrdiff_t offset, uint32_t *value) {
  if (ohci == NULL || value == NULL || offset < 0 ||
      offset >= USB_OHCI_OHCI_SIZE_BYTES || (offset & 0x3) != 0) {
    return kDifBadArg;
  }
  *value = mmio_region_read32(hc_regs(ohci), offset);
  return kDifOk;
}

dif_result_t dif_usb_ohci_hc_write32(const dif_usb_ohci_t *ohci,
                                     ptrdiff_t offset, uint32_t value) {
  if (ohci == NULL || offset < 0 || offset >= USB_OHCI_OHCI_SIZE_BYTES ||
      (offset & 0x3) != 0) {
    return kDifBadArg;
  }
  mmio_region_write32(hc_regs(ohci), offset, value);
  return kDifOk;
}

dif_result_t dif_usb_ohci_reset(const dif_usb_ohci_t *ohci) {
  if (ohci == NULL) {
    return kDifBadArg;
  }
  mmio_region_write32(
      hc_regs(ohci), OHCI_COMMAND_STATUS_REG_OFFSET,
      bitfield_bit32_write(0, OHCI_COMMAND_STATUS_HCR_BIT, true));
  for (uint32_t i = 0; i < kResetPolls; ++i) {
    uint32_t reg =
        mmio_region_read32(hc_regs(ohci), OHCI_COMMAND_STATUS_REG_OFFSET);
    if (!bitfield_bit32_read(reg, OHCI_COMMAND_STATUS_HCR_BIT)) {
      return kDifOk;
    }
  }
  return kDifUnavailable;
}

dif_result_t dif_usb_ohci_get_state(const dif_usb_ohci_t *ohci,
                                    dif_usb_ohci_state_t *state) {
  if (ohci == NULL || state == NULL) {
    return kDifBadArg;
  }
  uint32_t reg = mmio_region_read32(hc_regs(ohci), OHCI_CONTROL_REG_OFFSET);
  *state =
      (dif_usb_ohci_state_t)bitfield_field32_read(reg, OHCI_CONTROL_HCFS_FIELD);
  return kDifOk;
}

dif_result_t dif_usb_ohci_start(const dif_usb_ohci_t *ohci,
                                uint32_t hcca_addr) {
  if (ohci == NULL || (hcca_addr & 0xff) != 0) {
    return kDifBadArg;
  }
  // FIT toggles with each change to FI.
  uint32_t fm = mmio_region_read32(hc_regs(ohci), OHCI_FM_INTERVAL_REG_OFFSET);
  bool fit = !bitfield_bit32_read(fm, OHCI_FM_INTERVAL_FIT_BIT);
  fm = bitfield_field32_write(0, OHCI_FM_INTERVAL_FI_FIELD, kFrameInterval);
  fm = bitfield_field32_write(fm, OHCI_FM_INTERVAL_FSMPS_FIELD,
                              (kFrameInterval - kMaxOverhead) * 6 / 7);
  fm = bitfield_bit32_write(fm, OHCI_FM_INTERVAL_FIT_BIT, fit);
  mmio_region_write32(hc_regs(ohci), OHCI_FM_INTERVAL_REG_OFFSET, fm);
  mmio_region_write32(hc_regs(ohci), OHCI_PERIODIC_START_REG_OFFSET,
                      bitfield_field32_write(0, OHCI_PERIODIC_START_PS_FIELD,
                                             kFrameInterval * 9 / 10));
  mmio_region_write32(hc_regs(ohci), OHCI_HCCA_REG_OFFSET, hcca_addr);

  uint32_t ctrl = mmio_region_read32(hc_regs(ohci), OHCI_CONTROL_REG_OFFSET);
  ctrl = bitfield_field32_write(ctrl, OHCI_CONTROL_HCFS_FIELD,
                                kDifUsbOhciStateOperational);
  mmio_region_write32(hc_regs(ohci), OHCI_CONTROL_REG_OFFSET, ctrl);
  return kDifOk;
}

dif_result_t dif_usb_ohci_get_frame_number(const dif_usb_ohci_t *ohci,
                                           uint16_t *frame_number) {
  if (ohci == NULL || frame_number == NULL) {
    return kDifBadArg;
  }
  uint32_t reg = mmio_region_read32(hc_regs(ohci), OHCI_FM_NUMBER_REG_OFFSET);
  *frame_number = (uint16_t)bitfield_field32_read(reg, OHCI_FM_NUMBER_FN_FIELD);
  return kDifOk;
}

dif_result_t dif_usb_ohci_get_num_ports(const dif_usb_ohci_t *ohci,
                                        uint32_t *num_ports) {
  if (ohci == NULL || num_ports == NULL) {
    return kDifBadArg;
  }
  uint32_t reg =
      mmio_region_read32(hc_regs(ohci), OHCI_RH_DESCRIPTOR_A_REG_OFFSET);
  *num_ports = bitfield_field32_read(reg, OHCI_RH_DESCRIPTOR_A_NDP_FIELD);
  return kDifOk;
}

dif_result_t dif_usb_ohci_set_port_power(const dif_usb_ohci_t *ohci,
                                         uint32_t port, dif_toggle_t enable) {
  if (ohci == NULL || !dif_is_valid_toggle(enable) || !port_valid(ohci, port)) {
    return kDifBadArg;
  }
  if (enable == kDifToggleEnabled) {
    // SetGlobalPower (LPSC), then SetPortPower (PPS).
    mmio_region_write32(hc_regs(ohci), OHCI_RH_STATUS_REG_OFFSET,
                        bitfield_bit32_write(0, OHCI_RH_STATUS_LPSC_BIT, true));
    mmio_region_write32(
        hc_regs(ohci), port_offset(port),
        bitfield_bit32_write(0, OHCI_RH_PORT_STATUS_0_PPS_0_BIT, true));
  } else {
    // ClearPortPower (LSDA), then ClearGlobalPower (LPS).
    mmio_region_write32(
        hc_regs(ohci), port_offset(port),
        bitfield_bit32_write(0, OHCI_RH_PORT_STATUS_0_LSDA_0_BIT, true));
    mmio_region_write32(hc_regs(ohci), OHCI_RH_STATUS_REG_OFFSET,
                        bitfield_bit32_write(0, OHCI_RH_STATUS_LPS_BIT, true));
  }
  return kDifOk;
}

dif_result_t dif_usb_ohci_get_port_status(const dif_usb_ohci_t *ohci,
                                          uint32_t port, uint32_t *status) {
  if (ohci == NULL || status == NULL || !port_valid(ohci, port)) {
    return kDifBadArg;
  }
  *status = mmio_region_read32(hc_regs(ohci), port_offset(port));
  return kDifOk;
}

dif_result_t dif_usb_ohci_clear_port_changes(const dif_usb_ohci_t *ohci,
                                             uint32_t port) {
  if (ohci == NULL || !port_valid(ohci, port)) {
    return kDifBadArg;
  }
  uint32_t changes = 0;
  changes =
      bitfield_bit32_write(changes, OHCI_RH_PORT_STATUS_0_CSC_0_BIT, true);
  changes =
      bitfield_bit32_write(changes, OHCI_RH_PORT_STATUS_0_PESC_0_BIT, true);
  changes =
      bitfield_bit32_write(changes, OHCI_RH_PORT_STATUS_0_PSSC_0_BIT, true);
  changes =
      bitfield_bit32_write(changes, OHCI_RH_PORT_STATUS_0_OCIC_0_BIT, true);
  changes =
      bitfield_bit32_write(changes, OHCI_RH_PORT_STATUS_0_PRSC_0_BIT, true);
  mmio_region_write32(hc_regs(ohci), port_offset(port), changes);
  return kDifOk;
}

dif_result_t dif_usb_ohci_reset_port(const dif_usb_ohci_t *ohci,
                                     uint32_t port) {
  if (ohci == NULL || !port_valid(ohci, port)) {
    return kDifBadArg;
  }
  mmio_region_write32(
      hc_regs(ohci), port_offset(port),
      bitfield_bit32_write(0, OHCI_RH_PORT_STATUS_0_PRS_0_BIT, true));
  return kDifOk;
}
