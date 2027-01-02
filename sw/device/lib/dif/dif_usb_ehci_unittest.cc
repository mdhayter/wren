// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "sw/device/lib/dif/dif_usb_ehci.h"

#include "gtest/gtest.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/base/mock_mmio.h"
#include "sw/device/lib/dif/dif_test_base.h"

extern "C" {
#include "hw/top/usb_ehci_regs.h"  // Generated.
}  // extern "C"

namespace dif_usb_ehci_unittest {
namespace {
using ::mock_mmio::MmioTest;
using ::testing::Return;
using ::testing::Test;

// The polls of a register before the DIF gives up.
constexpr int kPolls = 100000;

class UsbEhciTest : public Test, public MmioTest {
 protected:
  UsbEhciTest() { EXPECT_DIF_OK(dif_usb_ehci_init(dev().region(), &ehci_)); }

  static constexpr ptrdiff_t Port(uint32_t port) {
    return USB_EHCI_PORTSC_0_REG_OFFSET + 4 * port;
  }

  // The DIF reads the number of ports before it uses one.
  void ExpectNumPorts(uint32_t num_ports) {
    // The fields beside NUM_PORTS are set, and must not count.
    EXPECT_READ32(USB_EHCI_BUILD_CONFIG_REG_OFFSET,
                  {{USB_EHCI_BUILD_CONFIG_NUM_PORTS_OFFSET, num_ports},
                   {USB_EHCI_BUILD_CONFIG_NUM_SLOTS_OFFSET, 3},
                   {USB_EHCI_BUILD_CONFIG_ROOT_PORT_TT_BIT, true}});
  }

  dif_usb_ehci_t ehci_;
};

class StatusTest : public UsbEhciTest {};

TEST_F(StatusTest, Read) {
  dif_usb_ehci_status_t status;
  EXPECT_READ32(USB_EHCI_STATUS_REG_OFFSET,
                {{USB_EHCI_STATUS_USB_ACTIVE_BIT, true},
                 {USB_EHCI_STATUS_POWER_OFFSET, 0x2},
                 {USB_EHCI_STATUS_OVERCURRENT_OFFSET, 0x1}});
  EXPECT_DIF_OK(dif_usb_ehci_get_status(&ehci_, &status));
  EXPECT_TRUE(status.usb_active);
  EXPECT_EQ(status.power, 0x2);
  EXPECT_EQ(status.overcurrent, 0x1);

  EXPECT_READ32(USB_EHCI_STATUS_REG_OFFSET, 0);
  EXPECT_DIF_OK(dif_usb_ehci_get_status(&ehci_, &status));
  EXPECT_FALSE(status.usb_active);
  EXPECT_EQ(status.power, 0);
  EXPECT_EQ(status.overcurrent, 0);
}

TEST_F(StatusTest, BadArgs) {
  dif_usb_ehci_status_t status;
  EXPECT_DIF_BADARG(dif_usb_ehci_get_status(nullptr, &status));
  EXPECT_DIF_BADARG(dif_usb_ehci_get_status(&ehci_, nullptr));
}

class ConfigTest : public UsbEhciTest {};

TEST_F(ConfigTest, Read) {
  dif_usb_ehci_config_t config;
  EXPECT_READ32(USB_EHCI_BUILD_CONFIG_REG_OFFSET,
                {{USB_EHCI_BUILD_CONFIG_NUM_PORTS_OFFSET, 2},
                 {USB_EHCI_BUILD_CONFIG_NUM_SLOTS_OFFSET, 3},
                 {USB_EHCI_BUILD_CONFIG_COMPANION_BIT, false},
                 {USB_EHCI_BUILD_CONFIG_ROOT_PORT_TT_BIT, true}});
  EXPECT_DIF_OK(dif_usb_ehci_get_config(&ehci_, &config));
  EXPECT_EQ(config.num_ports, 2);
  EXPECT_EQ(config.num_slots, 3);
  EXPECT_FALSE(config.companion);
  EXPECT_TRUE(config.root_port_tt);
}

TEST_F(ConfigTest, BadArgs) {
  dif_usb_ehci_config_t config;
  EXPECT_DIF_BADARG(dif_usb_ehci_get_config(nullptr, &config));
  EXPECT_DIF_BADARG(dif_usb_ehci_get_config(&ehci_, nullptr));
}

class DmaErrorTest : public UsbEhciTest {};

TEST_F(DmaErrorTest, Read) {
  uint32_t address = 0;
  EXPECT_READ32(USB_EHCI_DMA_ERR_ADDR_REG_OFFSET, 0x2000'0040);
  EXPECT_DIF_OK(dif_usb_ehci_get_dma_error_address(&ehci_, &address));
  EXPECT_EQ(address, 0x2000'0040);
}

TEST_F(DmaErrorTest, BadArgs) {
  uint32_t address;
  EXPECT_DIF_BADARG(dif_usb_ehci_get_dma_error_address(nullptr, &address));
  EXPECT_DIF_BADARG(dif_usb_ehci_get_dma_error_address(&ehci_, nullptr));
}

class ResetTest : public UsbEhciTest {};

TEST_F(ResetTest, WaitsForTheEndAndSetsHostMode) {
  EXPECT_WRITE32(USB_EHCI_USBCMD_REG_OFFSET,
                 {{USB_EHCI_USBCMD_HCRESET_BIT, true}});
  EXPECT_READ32(USB_EHCI_USBCMD_REG_OFFSET,
                {{USB_EHCI_USBCMD_HCRESET_BIT, true}});
  EXPECT_READ32(USB_EHCI_USBCMD_REG_OFFSET, 0);
  EXPECT_WRITE32(USB_EHCI_USBMODE_REG_OFFSET,
                 {{USB_EHCI_USBMODE_CM_OFFSET, 3}});
  EXPECT_DIF_OK(dif_usb_ehci_reset(&ehci_));
}

TEST_F(ResetTest, GivesUp) {
  EXPECT_WRITE32(USB_EHCI_USBCMD_REG_OFFSET,
                 {{USB_EHCI_USBCMD_HCRESET_BIT, true}});
  EXPECT_CALL(dev(), Read32(USB_EHCI_USBCMD_REG_OFFSET))
      .Times(kPolls)
      .WillRepeatedly(Return(1u << USB_EHCI_USBCMD_HCRESET_BIT));
  EXPECT_EQ(dif_usb_ehci_reset(&ehci_), kDifUnavailable);
}

TEST_F(ResetTest, BadArgs) { EXPECT_DIF_BADARG(dif_usb_ehci_reset(nullptr)); }

class RunTest : public UsbEhciTest {};

// The other fields of USBCMD stay.
TEST_F(RunTest, Start) {
  EXPECT_READ32(USB_EHCI_USBCMD_REG_OFFSET, {{USB_EHCI_USBCMD_ITC_OFFSET, 8}});
  EXPECT_WRITE32(USB_EHCI_USBCMD_REG_OFFSET, {{USB_EHCI_USBCMD_ITC_OFFSET, 8},
                                              {USB_EHCI_USBCMD_RS_BIT, true}});
  EXPECT_READ32(USB_EHCI_USBSTS_REG_OFFSET,
                {{USB_EHCI_USBSTS_HCHALTED_BIT, true}});
  EXPECT_READ32(USB_EHCI_USBSTS_REG_OFFSET, 0);
  EXPECT_DIF_OK(dif_usb_ehci_set_running(&ehci_, kDifToggleEnabled));
}

TEST_F(RunTest, Stop) {
  EXPECT_READ32(USB_EHCI_USBCMD_REG_OFFSET, {{USB_EHCI_USBCMD_ITC_OFFSET, 8},
                                             {USB_EHCI_USBCMD_RS_BIT, true}});
  EXPECT_WRITE32(USB_EHCI_USBCMD_REG_OFFSET, {{USB_EHCI_USBCMD_ITC_OFFSET, 8}});
  EXPECT_READ32(USB_EHCI_USBSTS_REG_OFFSET, 0);
  EXPECT_READ32(USB_EHCI_USBSTS_REG_OFFSET,
                {{USB_EHCI_USBSTS_HCHALTED_BIT, true}});
  EXPECT_DIF_OK(dif_usb_ehci_set_running(&ehci_, kDifToggleDisabled));
}

TEST_F(RunTest, BadArgs) {
  EXPECT_DIF_BADARG(dif_usb_ehci_set_running(nullptr, kDifToggleEnabled));
  EXPECT_DIF_BADARG(
      dif_usb_ehci_set_running(&ehci_, static_cast<dif_toggle_t>(2)));
}

class PortTest : public UsbEhciTest {
 protected:
  // An enabled, powered port with every change bit set: a write must not clear
  // those by accident.
  static constexpr uint32_t kChanges = (1u << USB_EHCI_PORTSC_0_CSC_0_BIT) |
                                       (1u << USB_EHCI_PORTSC_0_PEDC_0_BIT) |
                                       (1u << USB_EHCI_PORTSC_0_OCC_0_BIT);
  static constexpr uint32_t kConnected = 1u << USB_EHCI_PORTSC_0_CCS_0_BIT;
  static constexpr uint32_t kEnabled = 1u << USB_EHCI_PORTSC_0_PED_0_BIT;
  static constexpr uint32_t kReset = 1u << USB_EHCI_PORTSC_0_PR_0_BIT;
  static constexpr uint32_t kPower = 1u << USB_EHCI_PORTSC_0_PP_0_BIT;
};

TEST_F(PortTest, PowerOn) {
  ExpectNumPorts(2);
  EXPECT_READ32(Port(1), kChanges);
  EXPECT_WRITE32(Port(1), kPower);
  EXPECT_DIF_OK(dif_usb_ehci_set_port_power(&ehci_, 1, kDifToggleEnabled));
}

TEST_F(PortTest, PowerOff) {
  ExpectNumPorts(1);
  EXPECT_READ32(Port(0), kPower | kConnected | kChanges);
  EXPECT_WRITE32(Port(0), kConnected);
  EXPECT_DIF_OK(dif_usb_ehci_set_port_power(&ehci_, 0, kDifToggleDisabled));
}

TEST_F(PortTest, Status) {
  dif_usb_ehci_port_status_t status;
  ExpectNumPorts(2);
  EXPECT_READ32(Port(1), {{USB_EHCI_PORTSC_0_CCS_0_BIT, true},
                          {USB_EHCI_PORTSC_0_PED_0_BIT, true},
                          {USB_EHCI_PORTSC_0_PP_0_BIT, true},
                          {USB_EHCI_PORTSC_0_PEDC_0_BIT, true},
                          {USB_EHCI_PORTSC_0_PSPD_0_OFFSET, 1}});
  EXPECT_DIF_OK(dif_usb_ehci_get_port_status(&ehci_, 1, &status));
  EXPECT_TRUE(status.connected);
  EXPECT_TRUE(status.enabled);
  EXPECT_FALSE(status.in_reset);
  EXPECT_TRUE(status.powered);
  EXPECT_FALSE(status.overcurrent);
  EXPECT_FALSE(status.connect_change);
  EXPECT_TRUE(status.enable_change);
  EXPECT_FALSE(status.overcurrent_change);
  EXPECT_EQ(status.speed, kDifUsbEhciSpeedLow);

  ExpectNumPorts(2);
  EXPECT_READ32(Port(0), {{USB_EHCI_PORTSC_0_PR_0_BIT, true},
                          {USB_EHCI_PORTSC_0_OCA_0_BIT, true},
                          {USB_EHCI_PORTSC_0_CSC_0_BIT, true},
                          {USB_EHCI_PORTSC_0_OCC_0_BIT, true},
                          {USB_EHCI_PORTSC_0_PSPD_0_OFFSET, 2}});
  EXPECT_DIF_OK(dif_usb_ehci_get_port_status(&ehci_, 0, &status));
  EXPECT_FALSE(status.connected);
  EXPECT_FALSE(status.enabled);
  EXPECT_TRUE(status.in_reset);
  EXPECT_FALSE(status.powered);
  EXPECT_TRUE(status.overcurrent);
  EXPECT_TRUE(status.connect_change);
  EXPECT_FALSE(status.enable_change);
  EXPECT_TRUE(status.overcurrent_change);
  EXPECT_EQ(status.speed, kDifUsbEhciSpeedHigh);
}

TEST_F(PortTest, ClearChanges) {
  ExpectNumPorts(1);
  EXPECT_READ32(Port(0), kPower | kConnected | kEnabled);
  EXPECT_WRITE32(Port(0), kPower | kConnected | kEnabled | kChanges);
  EXPECT_DIF_OK(dif_usb_ehci_clear_port_changes(&ehci_, 0));
}

// The enable bit must be written 0 with the reset bit.
TEST_F(PortTest, ResetStart) {
  ExpectNumPorts(2);
  EXPECT_READ32(Port(1), kPower | kConnected | kEnabled | kChanges);
  EXPECT_WRITE32(Port(1), kPower | kConnected | kReset);
  EXPECT_DIF_OK(dif_usb_ehci_set_port_reset(&ehci_, 1, kDifToggleEnabled));
}

TEST_F(PortTest, ResetEnd) {
  ExpectNumPorts(1);
  EXPECT_READ32(Port(0), kPower | kConnected | kReset | kChanges);
  EXPECT_WRITE32(Port(0), kPower | kConnected);
  EXPECT_DIF_OK(dif_usb_ehci_set_port_reset(&ehci_, 0, kDifToggleDisabled));
}

// A port that the controller doesn't have.
TEST_F(PortTest, NoSuchPort) {
  dif_usb_ehci_port_status_t status;
  ExpectNumPorts(1);
  EXPECT_DIF_BADARG(dif_usb_ehci_set_port_power(&ehci_, 1, kDifToggleEnabled));
  ExpectNumPorts(1);
  EXPECT_DIF_BADARG(dif_usb_ehci_get_port_status(&ehci_, 1, &status));
  ExpectNumPorts(1);
  EXPECT_DIF_BADARG(dif_usb_ehci_clear_port_changes(&ehci_, 1));
  ExpectNumPorts(1);
  EXPECT_DIF_BADARG(dif_usb_ehci_set_port_reset(&ehci_, 1, kDifToggleEnabled));
}

TEST_F(PortTest, BadArgs) {
  const auto kBadToggle = static_cast<dif_toggle_t>(2);
  dif_usb_ehci_port_status_t status;
  EXPECT_DIF_BADARG(dif_usb_ehci_set_port_power(nullptr, 0, kDifToggleEnabled));
  EXPECT_DIF_BADARG(dif_usb_ehci_set_port_power(&ehci_, 0, kBadToggle));
  EXPECT_DIF_BADARG(dif_usb_ehci_get_port_status(nullptr, 0, &status));
  EXPECT_DIF_BADARG(dif_usb_ehci_get_port_status(&ehci_, 0, nullptr));
  EXPECT_DIF_BADARG(dif_usb_ehci_clear_port_changes(nullptr, 0));
  EXPECT_DIF_BADARG(dif_usb_ehci_set_port_reset(nullptr, 0, kDifToggleEnabled));
  EXPECT_DIF_BADARG(dif_usb_ehci_set_port_reset(&ehci_, 0, kBadToggle));
}

}  // namespace
}  // namespace dif_usb_ehci_unittest
