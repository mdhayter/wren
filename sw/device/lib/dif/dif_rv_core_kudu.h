// Copyright lowRISC contributors (OpenTitan project).
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#ifndef OPENTITAN_SW_DEVICE_LIB_DIF_DIF_RV_CORE_KUDU_H_
#define OPENTITAN_SW_DEVICE_LIB_DIF_DIF_RV_CORE_KUDU_H_

// Partly copied (and modified) from Pavona's
// sw/device/lib/dif/dif_rv_core_ibex.h: the error status bits, and the
// functions that read them and the FPGA information.

/**
 * @file
 * @brief <a href="/hw/ip/rv_core_kudu/README.md">RV_CORE_KUDU</a>
 * Device Interface Functions
 *
 * The handle and `dif_rv_core_kudu_init()` or
 * `dif_rv_core_kudu_init_from_dt()`, which create it, are generated
 * (`dif_rv_core_kudu_autogen.h`).
 */

#include <stdint.h>

#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/dif/dif_base.h"

#include "sw/device/lib/dif/autogen/dif_rv_core_kudu_autogen.h"

#ifdef __cplusplus
extern "C" {
#endif  // __cplusplus

/**
 * Hardware errors the block has seen (its `ERR_STATUS` register), as bits.
 */
typedef enum dif_rv_core_kudu_error_status {
  /** Integrity error on a write to the block's registers. */
  kDifRvCoreKuduErrorStatusRegisterTransmissionIntegrity = 1 << 0,
  /** Integrity error in a response on the instruction or data bus. */
  kDifRvCoreKuduErrorStatusFatalResponseIntegrity = 1 << 1,
  /**
   * A double fault: an exception in the handler of another one. The core stops
   * then, so only another bus host such as a debugger can read this.
   */
  kDifRvCoreKuduErrorStatusDoubleFault = 1 << 2,
} dif_rv_core_kudu_error_status_t;

/**
 * Switches the instruction cache on or off.
 *
 * It is off after reset. Memory whose contents changed while it was on needs a
 * `fence.i`, as with any cache.
 *
 * @param kudu An rv_core_kudu handle.
 * @param enabled Whether to use the cache.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_rv_core_kudu_icache_set_enabled(const dif_rv_core_kudu_t *kudu,
                                                 dif_toggle_t enabled);

/**
 * Reads whether the instruction cache is on.
 *
 * @param kudu An rv_core_kudu handle.
 * @param[out] enabled Whether the cache is on.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_rv_core_kudu_icache_get_enabled(const dif_rv_core_kudu_t *kudu,
                                                 dif_toggle_t *enabled);

/**
 * Reads the FPGA bitstream's ID (the USR_ACCESS value).
 *
 * @param kudu An rv_core_kudu handle.
 * @param[out] info The ID; 0 if this isn't an FPGA.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_rv_core_kudu_read_fpga_info(const dif_rv_core_kudu_t *kudu,
                                             uint32_t *info);

/**
 * Reads the hardware errors seen since reset.
 *
 * @param kudu An rv_core_kudu handle.
 * @param[out] status Bits of `dif_rv_core_kudu_error_status_t`; 0 for none.
 * @return The result of the operation.
 */
OT_WARN_UNUSED_RESULT
dif_result_t dif_rv_core_kudu_get_error_status(const dif_rv_core_kudu_t *kudu,
                                               uint32_t *status);

#ifdef __cplusplus
}  // extern "C"
#endif  // __cplusplus

#endif  // OPENTITAN_SW_DEVICE_LIB_DIF_DIF_RV_CORE_KUDU_H_
