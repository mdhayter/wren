// Copyright lowRISC contributors (OpenTitan project).
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Partly copied (and modified) from Pavona's
// sw/device/lib/dif/dif_rv_core_ibex.c: the FPGA information and error status
// functions.

#include "sw/device/lib/dif/dif_rv_core_kudu.h"

#include "sw/device/lib/base/bitfield.h"

#include "hw/top/rv_core_kudu_regs.h"  // Generated.

static_assert((int)kDifRvCoreKuduErrorStatusRegisterTransmissionIntegrity ==
                      1 << RV_CORE_KUDU_ERR_STATUS_REG_INTG_ERR_BIT &&
                  (int)kDifRvCoreKuduErrorStatusFatalResponseIntegrity ==
                      1 << RV_CORE_KUDU_ERR_STATUS_FATAL_INTG_ERR_BIT &&
                  (int)kDifRvCoreKuduErrorStatusDoubleFault ==
                      1 << RV_CORE_KUDU_ERR_STATUS_DOUBLE_FAULT_BIT,
              "ERR_STATUS changed");

dif_result_t dif_rv_core_kudu_icache_set_enabled(const dif_rv_core_kudu_t *kudu,
                                                 dif_toggle_t enabled) {
  if (kudu == NULL || !dif_is_valid_toggle(enabled)) {
    return kDifBadArg;
  }
  uint32_t reg = bitfield_bit32_write(0, RV_CORE_KUDU_ICACHE_CTRL_ENABLE_BIT,
                                      dif_toggle_to_bool(enabled));
  mmio_region_write32(kudu->base_addr, RV_CORE_KUDU_ICACHE_CTRL_REG_OFFSET,
                      reg);
  return kDifOk;
}

dif_result_t dif_rv_core_kudu_icache_get_enabled(const dif_rv_core_kudu_t *kudu,
                                                 dif_toggle_t *enabled) {
  if (kudu == NULL || enabled == NULL) {
    return kDifBadArg;
  }
  uint32_t reg =
      mmio_region_read32(kudu->base_addr, RV_CORE_KUDU_ICACHE_CTRL_REG_OFFSET);
  *enabled = dif_bool_to_toggle(
      bitfield_bit32_read(reg, RV_CORE_KUDU_ICACHE_CTRL_ENABLE_BIT));
  return kDifOk;
}

dif_result_t dif_rv_core_kudu_read_fpga_info(const dif_rv_core_kudu_t *kudu,
                                             uint32_t *info) {
  if (kudu == NULL || info == NULL) {
    return kDifBadArg;
  }
  *info =
      mmio_region_read32(kudu->base_addr, RV_CORE_KUDU_FPGA_INFO_REG_OFFSET);
  return kDifOk;
}

dif_result_t dif_rv_core_kudu_get_error_status(const dif_rv_core_kudu_t *kudu,
                                               uint32_t *status) {
  if (kudu == NULL || status == NULL) {
    return kDifBadArg;
  }
  *status =
      mmio_region_read32(kudu->base_addr, RV_CORE_KUDU_ERR_STATUS_REG_OFFSET);
  return kDifOk;
}
