// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The crash dump: what the reset manager stores about the core at a reset.
//
// 1. After power-on: a load fails, and the exception handler asks for a
//    software reset, then stays in a loop.
// 2. After that reset the dump must have this exception, the loop, and the last
//    data access. Then a load fails again, and in the handler another one: a
//    double fault, which must stop the core. The watchdog resets the chip.
// 3. After that reset the dump must have both exceptions, and must not have the
//    loop: the core would be there if it had gone on.
//
// This is Pavona's rstmgr_cpu_info_test for any of Wren's cores.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdnoreturn.h>

#include "hw/top/dt/aon_timer.h"
#include "hw/top/dt/pwrmgr.h"
#include "hw/top/dt/rstmgr.h"
#include "sw/device/lib/arch/device.h"
#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/dif/dif_aon_timer.h"
#include "sw/device/lib/dif/dif_pwrmgr.h"
#include "sw/device/lib/dif/dif_rstmgr.h"
#include "sw/device/lib/runtime/ibex.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/aon_timer_testutils.h"
#include "sw/device/lib/testing/rstmgr_testutils.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

OTTF_DEFINE_TEST_CONFIG();

static const dt_rstmgr_t kRstmgrDt = 0;
static const dt_pwrmgr_t kPwrmgrDt = 0;
static const dt_aon_timer_t kAonTimerDt = 0;

enum {
  // No device has these addresses.
  kBadAddr0 = 0xf0000010,
  kBadAddr1 = 0xf0000024,
  kBadAddr2 = 0xf0000048,
  // The next PC may be this far behind the loop: a core can fetch ahead.
  kFetchAhead = 128,
  // Core cycles until the watchdog's reset: more than it takes to get from its
  // start through both exceptions to the loop.
  kWatchdogCycles = 50000,
};

// The words of the dump
typedef enum dump_word {
  kDumpWordExcAddr,
  kDumpWordExcPc,
  kDumpWordLastDataAddr,
  kDumpWordNextPc,
  kDumpWordCurrentPc,
  kDumpWordPrevExcAddr,
  kDumpWordPrevExcPc,
  kDumpWordPrevValid,
  kDumpWordCount,
} dump_word_t;

// Addresses of the two loads that fail, and of the loop
extern const char kFirstLoad[];
extern const char kSecondLoad[];
extern const char kLoop[];

static dif_rstmgr_t rstmgr;
static volatile uint32_t last_access;
static volatile bool double_fault;
static volatile uint32_t faults;

/**
 * A load that fails, outside of the exception handler.
 */
OT_NOINLINE static void first_load(uint32_t addr) {
  uint32_t value;
  asm volatile(
      ".global kFirstLoad\n"
      "kFirstLoad:\n"
      "  lw %0, 0(%1)\n"
      : "=r"(value)
      : "r"(addr));
  CHECK(false, "the load from %08x gave %08x", addr, value);
}

/**
 * Wait for the reset. The last data access is the one to last_access.
 */
OT_NOINLINE static noreturn void wait_for_reset(void) {
  asm volatile(
      "  sw zero, 0(%0)\n"
      "  .balign 8\n"
      ".global kLoop\n"
      "kLoop:\n"
      "  j kLoop\n"
      :
      : "r"(&last_access)
      : "memory");
  OT_UNREACHABLE();
}

void ottf_exception_handler(uint32_t *exc_info) {
  uint32_t cause = ibex_mcause_read();
  CHECK(cause == kIbexExcLoadAccessFault, "unexpected exception %x", cause);
  ++faults;
  if (!double_fault) {
    CHECK_DIF_OK(dif_rstmgr_software_device_reset(&rstmgr));
  } else if (faults == 1) {
    uint32_t value;
    asm volatile(
        ".global kSecondLoad\n"
        "kSecondLoad:\n"
        "  lw %0, 0(%1)\n"
        : "=r"(value)
        : "r"(kBadAddr2));
    CHECK(false, "the second load gave %08x", value);
  }
  wait_for_reset();
}

/**
 * Read the dump, and check that the reset has switched it off, so that the next
 * reset can't overwrite it.
 */
static void read_dump(uint32_t dump[kDumpWordCount]) {
  dif_toggle_t enabled;
  CHECK_DIF_OK(dif_rstmgr_cpu_info_get_enabled(&rstmgr, &enabled));
  CHECK(enabled == kDifToggleDisabled);

  dif_rstmgr_cpu_info_dump_segment_t words[DIF_RSTMGR_CPU_INFO_MAX_SIZE];
  size_t size;
  CHECK_DIF_OK(dif_rstmgr_cpu_info_dump_read(
      &rstmgr, words, DIF_RSTMGR_CPU_INFO_MAX_SIZE, &size));
  CHECK(size == kDumpWordCount, "%d words", size);
  for (size_t i = 0; i < kDumpWordCount; ++i) {
    dump[i] = words[i];
  }
  LOG_INFO("PC %08x, next %08x, last data address %08x",
           dump[kDumpWordCurrentPc], dump[kDumpWordNextPc],
           dump[kDumpWordLastDataAddr]);
  LOG_INFO("exception at %08x, address %08x", dump[kDumpWordExcPc],
           dump[kDumpWordExcAddr]);
  LOG_INFO("previous: valid %d, at %08x, address %08x",
           dump[kDumpWordPrevValid], dump[kDumpWordPrevExcPc],
           dump[kDumpWordPrevExcAddr]);
}

static void check_word(const uint32_t *dump, dump_word_t word,
                       uint32_t expected) {
  CHECK(dump[word] == expected, "word %d: %08x instead of %08x", word,
        dump[word], expected);
}

/**
 * Let the watchdog reset the chip soon.
 */
static void start_watchdog(void) {
  dif_pwrmgr_t pwrmgr;
  dif_aon_timer_t aon_timer;
  CHECK_DIF_OK(dif_pwrmgr_init_from_dt(kPwrmgrDt, &pwrmgr));
  CHECK_DIF_OK(dif_aon_timer_init_from_dt(kAonTimerDt, &aon_timer));

  dif_pwrmgr_request_sources_t source;
  CHECK_DIF_OK(dif_pwrmgr_find_request_source(
      &pwrmgr, kDifPwrmgrReqTypeReset, dt_aon_timer_instance_id(kAonTimerDt),
      kDtAonTimerResetReqAonTimer, &source));
  CHECK_DIF_OK(dif_pwrmgr_set_request_sources(&pwrmgr, kDifPwrmgrReqTypeReset,
                                              source, kDifToggleEnabled));
  uint32_t bite_cycles =
      (uint32_t)(kWatchdogCycles * kClockFreqAonHz / kClockFreqCpuHz);
  // No bark: its interrupt would be a trap too.
  CHECK_STATUS_OK(aon_timer_testutils_watchdog_config(&aon_timer, UINT32_MAX,
                                                      bite_cycles, false));
}

bool test_main(void) {
  CHECK_DIF_OK(dif_rstmgr_init_from_dt(kRstmgrDt, &rstmgr));
  uint32_t dump[kDumpWordCount];

  dif_rstmgr_reset_info_bitfield_t reason = rstmgr_testutils_reason_get();
  if (reason & kDifRstmgrResetInfoPor) {
    LOG_INFO("one fault, then a software reset");
    CHECK_STATUS_OK(rstmgr_testutils_pre_reset(&rstmgr));
    first_load(kBadAddr0);
  } else if (reason == kDifRstmgrResetInfoSw) {
    read_dump(dump);
    check_word(dump, kDumpWordExcAddr, kBadAddr0);
    check_word(dump, kDumpWordExcPc, (uint32_t)kFirstLoad);
    check_word(dump, kDumpWordLastDataAddr, (uint32_t)&last_access);
    check_word(dump, kDumpWordCurrentPc, (uint32_t)kLoop);
    CHECK(dump[kDumpWordNextPc] - (uint32_t)kLoop <= kFetchAhead,
          "next PC %08x", dump[kDumpWordNextPc]);
    check_word(dump, kDumpWordPrevValid, 0);

    LOG_INFO("double fault, then a watchdog reset");
    CHECK_STATUS_OK(rstmgr_testutils_pre_reset(&rstmgr));
    double_fault = true;
    start_watchdog();
    first_load(kBadAddr1);
  } else if (reason == kDifRstmgrResetInfoWatchdog) {
    read_dump(dump);
    check_word(dump, kDumpWordExcAddr, kBadAddr2);
    check_word(dump, kDumpWordExcPc, (uint32_t)kSecondLoad);
    check_word(dump, kDumpWordPrevExcAddr, kBadAddr1);
    check_word(dump, kDumpWordPrevExcPc, (uint32_t)kFirstLoad);
    check_word(dump, kDumpWordPrevValid, 1);
    CHECK(dump[kDumpWordCurrentPc] != (uint32_t)kLoop,
          "the core went on after the double fault");
    return true;
  }
  LOG_ERROR("unexpected reset reason %x", reason);
  return false;
}
