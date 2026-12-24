// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "hw/top/dt/rv_core_kudu.h"
#include "sw/device/lib/dif/dif_rv_core_kudu.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_rom/test_rom_core.h"

static dif_rv_core_kudu_t kudu;

void test_rom_core_init(void) {
  CHECK_DIF_OK(dif_rv_core_kudu_init_from_dt(kDtRvCoreKudu, &kudu));
  CHECK_DIF_OK(dif_rv_core_kudu_icache_set_enabled(
      &kudu, WREN_KUDU_ICACHE ? kDifToggleEnabled : kDifToggleDisabled));
}

uint32_t test_rom_core_fpga_info(void) {
  uint32_t info;
  CHECK_DIF_OK(dif_rv_core_kudu_read_fpga_info(&kudu, &info));
  return info;
}
