// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "sw/device/lib/dif/dif_rv_core_kudu.h"

#include "gtest/gtest.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/base/mock_mmio.h"
#include "sw/device/lib/dif/dif_test_base.h"

extern "C" {
#include "hw/top/rv_core_kudu_regs.h"  // Generated.
}  // extern "C"

namespace dif_rv_core_kudu_unittest {
namespace {
using ::mock_mmio::MmioTest;
using ::testing::Test;

class RvCoreKuduTest : public Test, public MmioTest {
 protected:
  RvCoreKuduTest() {
    EXPECT_DIF_OK(dif_rv_core_kudu_init(dev().region(), &kudu_));
  }

  dif_rv_core_kudu_t kudu_;
};

class IcacheTest : public RvCoreKuduTest {};

TEST_F(IcacheTest, SetEnabled) {
  EXPECT_WRITE32(RV_CORE_KUDU_ICACHE_CTRL_REG_OFFSET,
                 {{RV_CORE_KUDU_ICACHE_CTRL_ENABLE_BIT, true}});
  EXPECT_DIF_OK(dif_rv_core_kudu_icache_set_enabled(&kudu_, kDifToggleEnabled));

  EXPECT_WRITE32(RV_CORE_KUDU_ICACHE_CTRL_REG_OFFSET, 0);
  EXPECT_DIF_OK(
      dif_rv_core_kudu_icache_set_enabled(&kudu_, kDifToggleDisabled));
}

TEST_F(IcacheTest, GetEnabled) {
  dif_toggle_t enabled = kDifToggleDisabled;
  EXPECT_READ32(RV_CORE_KUDU_ICACHE_CTRL_REG_OFFSET,
                {{RV_CORE_KUDU_ICACHE_CTRL_ENABLE_BIT, true}});
  EXPECT_DIF_OK(dif_rv_core_kudu_icache_get_enabled(&kudu_, &enabled));
  EXPECT_EQ(enabled, kDifToggleEnabled);

  // Only that bit counts.
  EXPECT_READ32(RV_CORE_KUDU_ICACHE_CTRL_REG_OFFSET,
                ~(1u << RV_CORE_KUDU_ICACHE_CTRL_ENABLE_BIT));
  EXPECT_DIF_OK(dif_rv_core_kudu_icache_get_enabled(&kudu_, &enabled));
  EXPECT_EQ(enabled, kDifToggleDisabled);
}

TEST_F(IcacheTest, BadArgs) {
  dif_toggle_t enabled;
  EXPECT_DIF_BADARG(
      dif_rv_core_kudu_icache_set_enabled(nullptr, kDifToggleEnabled));
  EXPECT_DIF_BADARG(dif_rv_core_kudu_icache_set_enabled(
      &kudu_, static_cast<dif_toggle_t>(2)));
  EXPECT_DIF_BADARG(dif_rv_core_kudu_icache_get_enabled(nullptr, &enabled));
  EXPECT_DIF_BADARG(dif_rv_core_kudu_icache_get_enabled(&kudu_, nullptr));
}

class FpgaInfoTest : public RvCoreKuduTest {};

TEST_F(FpgaInfoTest, Read) {
  uint32_t info = 0;
  EXPECT_READ32(RV_CORE_KUDU_FPGA_INFO_REG_OFFSET, 0xf55a'a55f);
  EXPECT_DIF_OK(dif_rv_core_kudu_read_fpga_info(&kudu_, &info));
  EXPECT_EQ(info, 0xf55a'a55f);
}

TEST_F(FpgaInfoTest, BadArgs) {
  uint32_t info;
  EXPECT_DIF_BADARG(dif_rv_core_kudu_read_fpga_info(nullptr, &info));
  EXPECT_DIF_BADARG(dif_rv_core_kudu_read_fpga_info(&kudu_, nullptr));
}

class ErrorStatusTest : public RvCoreKuduTest {};

TEST_F(ErrorStatusTest, Read) {
  uint32_t status = 0;
  EXPECT_READ32(RV_CORE_KUDU_ERR_STATUS_REG_OFFSET,
                {{RV_CORE_KUDU_ERR_STATUS_REG_INTG_ERR_BIT, true}});
  EXPECT_DIF_OK(dif_rv_core_kudu_get_error_status(&kudu_, &status));
  EXPECT_EQ(status, kDifRvCoreKuduErrorStatusRegisterTransmissionIntegrity);

  EXPECT_READ32(RV_CORE_KUDU_ERR_STATUS_REG_OFFSET,
                {{RV_CORE_KUDU_ERR_STATUS_FATAL_INTG_ERR_BIT, true}});
  EXPECT_DIF_OK(dif_rv_core_kudu_get_error_status(&kudu_, &status));
  EXPECT_EQ(status, kDifRvCoreKuduErrorStatusFatalResponseIntegrity);

  EXPECT_READ32(RV_CORE_KUDU_ERR_STATUS_REG_OFFSET,
                {{RV_CORE_KUDU_ERR_STATUS_DOUBLE_FAULT_BIT, true}});
  EXPECT_DIF_OK(dif_rv_core_kudu_get_error_status(&kudu_, &status));
  EXPECT_EQ(status, kDifRvCoreKuduErrorStatusDoubleFault);
}

TEST_F(ErrorStatusTest, BadArgs) {
  uint32_t status;
  EXPECT_DIF_BADARG(dif_rv_core_kudu_get_error_status(nullptr, &status));
  EXPECT_DIF_BADARG(dif_rv_core_kudu_get_error_status(&kudu_, nullptr));
}

}  // namespace
}  // namespace dif_rv_core_kudu_unittest
