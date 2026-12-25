// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "hw/top/dt/rv_core_vexii.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/testing/test_rom/test_rom_core.h"

#include "hw/top/rv_core_vexii_regs.h"

void test_rom_core_init(void) {}

uint32_t test_rom_core_fpga_info(void) {
  mmio_region_t core =
      mmio_region_from_addr(dt_rv_core_vexii_primary_reg_block(kDtRvCoreVexii));
  return mmio_region_read32(core, RV_CORE_VEXII_FPGA_INFO_REG_OFFSET);
}
