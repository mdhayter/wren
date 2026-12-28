// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "sw/device/lib/dif/dif_usb_ohci.h"

#include "gtest/gtest.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/base/mock_mmio.h"
#include "sw/device/lib/dif/dif_test_base.h"

extern "C" {
#include "hw/ip/usb_ohci/data/ohci_regs.h"  // Generated.
#include "hw/top/usb_ohci_regs.h"           // Generated.
}  // extern "C"

namespace dif_usb_ohci_unittest {
namespace {
using ::mock_mmio::MmioTest;
using ::testing::Return;
using ::testing::Test;

class UsbOhciTest : public Test, public MmioTest {
 protected:
  UsbOhciTest() { EXPECT_DIF_OK(dif_usb_ohci_init(dev().region(), &ohci_)); }

  // An operational register's offset in the block.
  static constexpr ptrdiff_t Hc(ptrdiff_t offset) {
    return USB_OHCI_OHCI_REG_OFFSET + offset;
  }

  static constexpr ptrdiff_t Port(uint32_t port) {
    return Hc(OHCI_RH_PORT_STATUS_0_REG_OFFSET) + 4 * port;
  }

  // The DIF reads the number of ports before it uses one.
  void ExpectNumPorts(uint32_t num_ports) {
    // The fields beside NDP are set, and must not count.
    EXPECT_READ32(Hc(OHCI_RH_DESCRIPTOR_A_REG_OFFSET), 0x0a00'0000 | num_ports);
  }

  dif_usb_ohci_t ohci_;
};

class StatusTest : public UsbOhciTest {};

TEST_F(StatusTest, Read) {
  dif_usb_ohci_status_t status;
  EXPECT_READ32(USB_OHCI_STATUS_REG_OFFSET,
                {{USB_OHCI_STATUS_PHY_ACTIVE_BIT, true},
                 {USB_OHCI_STATUS_POWER_OFFSET, 0x2},
                 {USB_OHCI_STATUS_OVERCURRENT_OFFSET, 0x1}});
  EXPECT_DIF_OK(dif_usb_ohci_get_status(&ohci_, &status));
  EXPECT_TRUE(status.phy_active);
  EXPECT_EQ(status.power, 0x2);
  EXPECT_EQ(status.overcurrent, 0x1);

  EXPECT_READ32(USB_OHCI_STATUS_REG_OFFSET, 0);
  EXPECT_DIF_OK(dif_usb_ohci_get_status(&ohci_, &status));
  EXPECT_FALSE(status.phy_active);
  EXPECT_EQ(status.power, 0);
  EXPECT_EQ(status.overcurrent, 0);
}

TEST_F(StatusTest, BadArgs) {
  dif_usb_ohci_status_t status;
  EXPECT_DIF_BADARG(dif_usb_ohci_get_status(nullptr, &status));
  EXPECT_DIF_BADARG(dif_usb_ohci_get_status(&ohci_, nullptr));
}

class ConfigTest : public UsbOhciTest {};

TEST_F(ConfigTest, Read) {
  dif_usb_ohci_config_t config;
  EXPECT_READ32(USB_OHCI_BUILD_CONFIG_REG_OFFSET,
                {{USB_OHCI_BUILD_CONFIG_NUM_PORTS_OFFSET, 2},
                 {USB_OHCI_BUILD_CONFIG_PHY_CLK_MHZ_OFFSET, 48}});
  EXPECT_DIF_OK(dif_usb_ohci_get_config(&ohci_, &config));
  EXPECT_EQ(config.num_ports, 2);
  EXPECT_EQ(config.phy_clk_mhz, 48);
}

TEST_F(ConfigTest, BadArgs) {
  dif_usb_ohci_config_t config;
  EXPECT_DIF_BADARG(dif_usb_ohci_get_config(nullptr, &config));
  EXPECT_DIF_BADARG(dif_usb_ohci_get_config(&ohci_, nullptr));
}

class HcAccessTest : public UsbOhciTest {};

TEST_F(HcAccessTest, Read) {
  uint32_t value = 0;
  EXPECT_READ32(USB_OHCI_OHCI_REG_OFFSET, 0x10);
  EXPECT_DIF_OK(dif_usb_ohci_hc_read32(&ohci_, 0, &value));
  EXPECT_EQ(value, 0x10);

  constexpr ptrdiff_t kLast = USB_OHCI_OHCI_SIZE_BYTES - 4;
  EXPECT_READ32(USB_OHCI_OHCI_REG_OFFSET + kLast, 0x1234'5678);
  EXPECT_DIF_OK(dif_usb_ohci_hc_read32(&ohci_, kLast, &value));
  EXPECT_EQ(value, 0x1234'5678);
}

TEST_F(HcAccessTest, Write) {
  EXPECT_WRITE32(Hc(OHCI_HCCA_REG_OFFSET), 0x1000'0100);
  EXPECT_DIF_OK(
      dif_usb_ohci_hc_write32(&ohci_, OHCI_HCCA_REG_OFFSET, 0x1000'0100));
}

TEST_F(HcAccessTest, BadArgs) {
  uint32_t value;
  EXPECT_DIF_BADARG(dif_usb_ohci_hc_read32(nullptr, 0, &value));
  EXPECT_DIF_BADARG(dif_usb_ohci_hc_read32(&ohci_, 0, nullptr));
  EXPECT_DIF_BADARG(dif_usb_ohci_hc_write32(nullptr, 0, 0));
  for (ptrdiff_t offset :
       {ptrdiff_t{-4}, ptrdiff_t{2}, ptrdiff_t{USB_OHCI_OHCI_SIZE_BYTES}}) {
    EXPECT_DIF_BADARG(dif_usb_ohci_hc_read32(&ohci_, offset, &value));
    EXPECT_DIF_BADARG(dif_usb_ohci_hc_write32(&ohci_, offset, 0));
  }
}

class ResetTest : public UsbOhciTest {};

TEST_F(ResetTest, WaitsForTheEnd) {
  EXPECT_WRITE32(Hc(OHCI_COMMAND_STATUS_REG_OFFSET),
                 {{OHCI_COMMAND_STATUS_HCR_BIT, true}});
  EXPECT_READ32(Hc(OHCI_COMMAND_STATUS_REG_OFFSET),
                {{OHCI_COMMAND_STATUS_HCR_BIT, true}});
  EXPECT_READ32(Hc(OHCI_COMMAND_STATUS_REG_OFFSET), 0);
  EXPECT_DIF_OK(dif_usb_ohci_reset(&ohci_));
}

TEST_F(ResetTest, GivesUp) {
  EXPECT_WRITE32(Hc(OHCI_COMMAND_STATUS_REG_OFFSET),
                 {{OHCI_COMMAND_STATUS_HCR_BIT, true}});
  EXPECT_CALL(dev(), Read32(Hc(OHCI_COMMAND_STATUS_REG_OFFSET)))
      .Times(10000)
      .WillRepeatedly(Return(1u << OHCI_COMMAND_STATUS_HCR_BIT));
  EXPECT_EQ(dif_usb_ohci_reset(&ohci_), kDifUnavailable);
}

TEST_F(ResetTest, BadArgs) { EXPECT_DIF_BADARG(dif_usb_ohci_reset(nullptr)); }

class StateTest : public UsbOhciTest {};

TEST_F(StateTest, Read) {
  for (dif_usb_ohci_state_t expected :
       {kDifUsbOhciStateReset, kDifUsbOhciStateResume,
        kDifUsbOhciStateOperational, kDifUsbOhciStateSuspend}) {
    dif_usb_ohci_state_t state;
    EXPECT_READ32(Hc(OHCI_CONTROL_REG_OFFSET),
                  {{OHCI_CONTROL_HCFS_OFFSET, expected}});
    EXPECT_DIF_OK(dif_usb_ohci_get_state(&ohci_, &state));
    EXPECT_EQ(state, expected);
  }
}

TEST_F(StateTest, BadArgs) {
  dif_usb_ohci_state_t state;
  EXPECT_DIF_BADARG(dif_usb_ohci_get_state(nullptr, &state));
  EXPECT_DIF_BADARG(dif_usb_ohci_get_state(&ohci_, nullptr));
}

class StartTest : public UsbOhciTest,
                  public testing::WithParamInterface<bool> {};

TEST_P(StartTest, Start) {
  constexpr uint32_t kHcca = 0x1000'0100;
  bool fit = GetParam();
  EXPECT_READ32(
      Hc(OHCI_FM_INTERVAL_REG_OFFSET),
      {{OHCI_FM_INTERVAL_FI_OFFSET, 0x2edf}, {OHCI_FM_INTERVAL_FIT_BIT, fit}});
  // The frame interval toggle changes. (11999 - 210) * 6 / 7 = 10104.
  EXPECT_WRITE32(Hc(OHCI_FM_INTERVAL_REG_OFFSET),
                 {{OHCI_FM_INTERVAL_FI_OFFSET, 11999},
                  {OHCI_FM_INTERVAL_FSMPS_OFFSET, 10104},
                  {OHCI_FM_INTERVAL_FIT_BIT, !fit}});
  // 90% of the frame.
  EXPECT_WRITE32(Hc(OHCI_PERIODIC_START_REG_OFFSET), 10799);
  EXPECT_WRITE32(Hc(OHCI_HCCA_REG_OFFSET), kHcca);
  // The other fields of HcControl stay.
  EXPECT_READ32(Hc(OHCI_CONTROL_REG_OFFSET),
                {{OHCI_CONTROL_CBSR_OFFSET, 3},
                 {OHCI_CONTROL_HCFS_OFFSET, kDifUsbOhciStateSuspend}});
  EXPECT_WRITE32(Hc(OHCI_CONTROL_REG_OFFSET),
                 {{OHCI_CONTROL_CBSR_OFFSET, 3},
                  {OHCI_CONTROL_HCFS_OFFSET, kDifUsbOhciStateOperational}});
  EXPECT_DIF_OK(dif_usb_ohci_start(&ohci_, kHcca));
}

INSTANTIATE_TEST_SUITE_P(FrameIntervalToggle, StartTest, testing::Bool());

TEST_F(StartTest, BadArgs) {
  EXPECT_DIF_BADARG(dif_usb_ohci_start(nullptr, 0x1000'0100));
  EXPECT_DIF_BADARG(dif_usb_ohci_start(&ohci_, 0x1000'0080));
}

class FrameNumberTest : public UsbOhciTest {};

TEST_F(FrameNumberTest, Read) {
  uint16_t frame_number = 0;
  EXPECT_READ32(Hc(OHCI_FM_NUMBER_REG_OFFSET), 0xabcd);
  EXPECT_DIF_OK(dif_usb_ohci_get_frame_number(&ohci_, &frame_number));
  EXPECT_EQ(frame_number, 0xabcd);
}

TEST_F(FrameNumberTest, BadArgs) {
  uint16_t frame_number;
  EXPECT_DIF_BADARG(dif_usb_ohci_get_frame_number(nullptr, &frame_number));
  EXPECT_DIF_BADARG(dif_usb_ohci_get_frame_number(&ohci_, nullptr));
}

class PortTest : public UsbOhciTest {};

TEST_F(PortTest, NumPorts) {
  uint32_t num_ports = 0;
  ExpectNumPorts(2);
  EXPECT_DIF_OK(dif_usb_ohci_get_num_ports(&ohci_, &num_ports));
  EXPECT_EQ(num_ports, 2);
}

TEST_F(PortTest, PowerOn) {
  ExpectNumPorts(2);
  EXPECT_WRITE32(Hc(OHCI_RH_STATUS_REG_OFFSET),
                 {{OHCI_RH_STATUS_LPSC_BIT, true}});
  EXPECT_WRITE32(Port(1), {{OHCI_RH_PORT_STATUS_0_PPS_0_BIT, true}});
  EXPECT_DIF_OK(dif_usb_ohci_set_port_power(&ohci_, 1, kDifToggleEnabled));
}

TEST_F(PortTest, PowerOff) {
  ExpectNumPorts(2);
  EXPECT_WRITE32(Port(0), {{OHCI_RH_PORT_STATUS_0_LSDA_0_BIT, true}});
  EXPECT_WRITE32(Hc(OHCI_RH_STATUS_REG_OFFSET),
                 {{OHCI_RH_STATUS_LPS_BIT, true}});
  EXPECT_DIF_OK(dif_usb_ohci_set_port_power(&ohci_, 0, kDifToggleDisabled));
}

TEST_F(PortTest, Status) {
  uint32_t status = 0;
  ExpectNumPorts(2);
  EXPECT_READ32(Port(1), 0x0001'0101);
  EXPECT_DIF_OK(dif_usb_ohci_get_port_status(&ohci_, 1, &status));
  EXPECT_EQ(status, 0x0001'0101);
}

TEST_F(PortTest, ClearChanges) {
  ExpectNumPorts(1);
  EXPECT_WRITE32(Port(0), {{OHCI_RH_PORT_STATUS_0_CSC_0_BIT, true},
                           {OHCI_RH_PORT_STATUS_0_PESC_0_BIT, true},
                           {OHCI_RH_PORT_STATUS_0_PSSC_0_BIT, true},
                           {OHCI_RH_PORT_STATUS_0_OCIC_0_BIT, true},
                           {OHCI_RH_PORT_STATUS_0_PRSC_0_BIT, true}});
  EXPECT_DIF_OK(dif_usb_ohci_clear_port_changes(&ohci_, 0));
}

TEST_F(PortTest, Reset) {
  ExpectNumPorts(2);
  EXPECT_WRITE32(Port(1), {{OHCI_RH_PORT_STATUS_0_PRS_0_BIT, true}});
  EXPECT_DIF_OK(dif_usb_ohci_reset_port(&ohci_, 1));
}

// A port that the controller doesn't have.
TEST_F(PortTest, NoSuchPort) {
  uint32_t status;
  ExpectNumPorts(1);
  EXPECT_DIF_BADARG(dif_usb_ohci_set_port_power(&ohci_, 1, kDifToggleEnabled));
  ExpectNumPorts(1);
  EXPECT_DIF_BADARG(dif_usb_ohci_get_port_status(&ohci_, 1, &status));
  ExpectNumPorts(1);
  EXPECT_DIF_BADARG(dif_usb_ohci_clear_port_changes(&ohci_, 1));
  ExpectNumPorts(1);
  EXPECT_DIF_BADARG(dif_usb_ohci_reset_port(&ohci_, 1));
  // More than OHCI allows: not even a read.
  EXPECT_DIF_BADARG(dif_usb_ohci_reset_port(&ohci_, OHCI_PARAM_MAX_PORTS));
}

TEST_F(PortTest, BadArgs) {
  uint32_t value;
  EXPECT_DIF_BADARG(dif_usb_ohci_get_num_ports(nullptr, &value));
  EXPECT_DIF_BADARG(dif_usb_ohci_get_num_ports(&ohci_, nullptr));
  EXPECT_DIF_BADARG(dif_usb_ohci_set_port_power(nullptr, 0, kDifToggleEnabled));
  EXPECT_DIF_BADARG(
      dif_usb_ohci_set_port_power(&ohci_, 0, static_cast<dif_toggle_t>(2)));
  EXPECT_DIF_BADARG(dif_usb_ohci_get_port_status(nullptr, 0, &value));
  EXPECT_DIF_BADARG(dif_usb_ohci_get_port_status(&ohci_, 0, nullptr));
  EXPECT_DIF_BADARG(dif_usb_ohci_clear_port_changes(nullptr, 0));
  EXPECT_DIF_BADARG(dif_usb_ohci_reset_port(nullptr, 0));
}

}  // namespace
}  // namespace dif_usb_ohci_unittest
