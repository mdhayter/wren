// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Normal sleep: after WFI the power manager stops the clocks, the always-on
// timer wakes the chip, and the program goes on where it was.
// (pwrmgr_smoketest covers deep sleep, which ends in a reset.)
//
// Every sleep checks registers and memory afterwards. There are three kinds:
// - with interrupts off in mstatus, so that WFI just ends;
// - with interrupts on, so that the wake-up is an interrupt;
// - with a second timer, on a clock that stops too, which goes off a little
//   later in each round: before the WFI, while the power manager is about to
//   stop the clocks (then it can give up, a "fall through"), or not at all,
//   because its clock has stopped. The program must always go on.
//
// The power manager's interrupt comes only after a sleep. So if the core never
// reports that it sleeps, the test hangs in the first WFI until its timeout.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hw/top/dt/aon_timer.h"
#include "hw/top/dt/pwrmgr.h"
#include "hw/top/dt/rv_plic.h"
#include "hw/top/dt/rv_timer.h"
#include "sw/device/lib/arch/device.h"
#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/dif/dif_aon_timer.h"
#include "sw/device/lib/dif/dif_pwrmgr.h"
#include "sw/device/lib/dif/dif_rv_plic.h"
#include "sw/device/lib/dif/dif_rv_timer.h"
#include "sw/device/lib/runtime/ibex.h"
#include "sw/device/lib/runtime/irq.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/aon_timer_testutils.h"
#include "sw/device/lib/testing/pwrmgr_testutils.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

OTTF_DEFINE_TEST_CONFIG();

static const dt_pwrmgr_t kPwrmgrDt = 0;
static const dt_aon_timer_t kAonTimerDt = 0;
static const dt_rv_timer_t kRvTimerDt = 0;
static const dt_rv_plic_t kRvPlicDt = 0;

enum {
  kPlicTarget = 0,
  kHart = 0,
  kComparator = 0,
  // Far more than it takes to stop and start the clocks.
  kPolls = 100000,
};

typedef enum sleep_kind {
  kSleepKindIrqOff,
  kSleepKindIrqOn,
  kSleepKindSecondTimer,
} sleep_kind_t;

static dif_pwrmgr_t pwrmgr;
static dif_aon_timer_t aon_timer;
static dif_rv_timer_t rv_timer;
static dif_rv_plic_t plic;
static dif_rv_plic_irq_id_t wakeup_irq;
static dif_pwrmgr_request_sources_t aon_wakeup;

static volatile uint32_t irqs_taken;
static volatile uint32_t memory[64];

bool ottf_handle_irq(uint32_t *exc_info, dt_instance_id_t inst_id,
                     dif_rv_plic_irq_id_t irq_id) {
  if (irq_id != wakeup_irq) {
    return false;
  }
  CHECK_DIF_OK(dif_pwrmgr_irq_acknowledge(&pwrmgr, kDifPwrmgrIrqWakeup));
  ++irqs_taken;
  return true;
}

/**
 * WFI with known values in ten registers.
 *
 * @return 0 if they are the same afterwards.
 */
static uint32_t wfi_keeps_registers(uint32_t seed) {
  uint32_t diff;
  asm volatile(
      "  mv   s2, %[seed]\n"
      "  addi s3, s2, 0x101\n"
      "  addi s4, s3, 0x101\n"
      "  addi s5, s4, 0x101\n"
      "  addi s6, s5, 0x101\n"
      "  addi s7, s6, 0x101\n"
      "  addi s8, s7, 0x101\n"
      "  addi s9, s8, 0x101\n"
      "  addi s10, s9, 0x101\n"
      "  addi s11, s10, 0x101\n"
      "  wfi\n"
      "  xor  %[diff], s2, %[seed]\n"
      "  .irp reg, s3, s4, s5, s6, s7, s8, s9, s10, s11\n"
      "  addi s2, s2, 0x101\n"
      "  xor  \\reg, \\reg, s2\n"
      "  or   %[diff], %[diff], \\reg\n"
      "  .endr\n"
      : [diff] "=&r"(diff)
      : [seed] "r"(seed)
      : "memory", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11");
  return diff;
}

/**
 * Waits until the power manager is done with a sleep, whether it slept or not,
 * and takes back the request for low power if it is still there.
 */
static void end_low_power(void) {
  for (int i = 0; i < kPolls; ++i) {
    dif_result_t result = dif_pwrmgr_low_power_set_enabled(
        &pwrmgr, kDifToggleDisabled, kDifToggleEnabled);
    if (result == kDifOk) {
      return;
    }
    CHECK(result == kDifLocked);
  }
  CHECK(false, "the power manager doesn't come out of low power");
}

/**
 * Handles the wake-up interrupts that weren't taken.
 *
 * @return How many there were.
 */
static uint32_t claim_irqs(void) {
  uint32_t count = 0;
  while (true) {
    dif_rv_plic_irq_id_t irq_id;
    CHECK_DIF_OK(dif_rv_plic_irq_claim(&plic, kPlicTarget, &irq_id));
    if (irq_id == kDtPlicIrqIdNone) {
      return count;
    }
    CHECK(irq_id == wakeup_irq, "unexpected interrupt %d", irq_id);
    CHECK_DIF_OK(dif_pwrmgr_irq_acknowledge(&pwrmgr, kDifPwrmgrIrqWakeup));
    CHECK_DIF_OK(dif_rv_plic_irq_complete(&plic, kPlicTarget, irq_id));
    ++count;
  }
}

/**
 * One sleep.
 *
 * @param kind The kind, see above.
 * @param aon_ticks When the always-on timer wakes the chip.
 * @param delay When the second timer goes off, in its ticks.
 * @param[out] cycles Core cycles from before the WFI to after it.
 * @return What the power manager says about the wake-up.
 */
static dif_pwrmgr_wakeup_reason_t sleep_once(sleep_kind_t kind,
                                             uint32_t aon_ticks, uint32_t delay,
                                             uint32_t *cycles) {
  uint32_t seed = (uint32_t)ibex_mcycle_read();
  for (size_t i = 0; i < ARRAYSIZE(memory); ++i) {
    memory[i] = seed ^ (i * 0x01010101u);
  }
  irqs_taken = 0;

  // Recording starts with a sleep, and goes on until it is disabled. Without
  // that, a wake-up would be recorded even if this round doesn't sleep.
  CHECK_DIF_OK(dif_pwrmgr_wakeup_request_recording_set_enabled(
      &pwrmgr, kDifToggleDisabled));
  CHECK_DIF_OK(dif_pwrmgr_wakeup_reason_clear(&pwrmgr));
  CHECK_DIF_OK(dif_pwrmgr_wakeup_request_recording_set_enabled(
      &pwrmgr, kDifToggleEnabled));
  CHECK_STATUS_OK(aon_timer_testutils_wakeup_config(&aon_timer, aon_ticks));
  // Keep the power, stop all clocks.
  CHECK_STATUS_OK(pwrmgr_testutils_enable_low_power(
      &pwrmgr, aon_wakeup, kDifPwrmgrDomainOptionMainPowerInLowPower));

  if (kind == kSleepKindSecondTimer) {
    uint64_t now;
    CHECK_DIF_OK(dif_rv_timer_counter_read(&rv_timer, kHart, &now));
    CHECK_DIF_OK(dif_rv_timer_arm(&rv_timer, kHart, kComparator, now + delay));
    irq_timer_ctrl(true);
  } else if (kind == kSleepKindIrqOn) {
    irq_global_ctrl(true);
  }
  uint32_t start = (uint32_t)ibex_mcycle_read();
  uint32_t diff = wfi_keeps_registers(seed);
  *cycles = (uint32_t)ibex_mcycle_read() - start;
  irq_global_ctrl(false);
  irq_timer_ctrl(false);

  CHECK(diff == 0, "registers changed: %08x", diff);
  for (size_t i = 0; i < ARRAYSIZE(memory); ++i) {
    CHECK(memory[i] == (seed ^ (i * 0x01010101u)), "memory changed");
  }

  end_low_power();
  dif_pwrmgr_wakeup_reason_t reason;
  CHECK_DIF_OK(dif_pwrmgr_wakeup_reason_get(&pwrmgr, &reason));
  uint32_t claimed = claim_irqs();
  if (kind != kSleepKindSecondTimer) {
    CHECK(irqs_taken == (kind == kSleepKindIrqOn) &&
              claimed == (kind == kSleepKindIrqOff),
          "%d interrupts taken, %d waiting", irqs_taken, claimed);
  }

  CHECK_DIF_OK(dif_aon_timer_wakeup_stop(&aon_timer));
  CHECK_DIF_OK(dif_aon_timer_clear_wakeup_cause(&aon_timer));
  CHECK_DIF_OK(dif_rv_timer_arm(&rv_timer, kHart, kComparator, UINT64_MAX));
  CHECK_DIF_OK(dif_rv_timer_irq_acknowledge_all(&rv_timer, kHart));
  return reason;
}

static void init(void) {
  CHECK_DIF_OK(dif_pwrmgr_init_from_dt(kPwrmgrDt, &pwrmgr));
  CHECK_DIF_OK(dif_aon_timer_init_from_dt(kAonTimerDt, &aon_timer));
  CHECK_DIF_OK(dif_rv_timer_init_from_dt(kRvTimerDt, &rv_timer));
  CHECK_DIF_OK(dif_rv_plic_init_from_dt(kRvPlicDt, &plic));

  CHECK_DIF_OK(dif_pwrmgr_find_request_source(
      &pwrmgr, kDifPwrmgrReqTypeWakeup, dt_aon_timer_instance_id(kAonTimerDt),
      kDtAonTimerWakeupWkupReq, &aon_wakeup));
  wakeup_irq = dt_pwrmgr_irq_to_plic_id(kPwrmgrDt, kDtPwrmgrIrqWakeup);
  // Not with rv_plic_testutils: that takes a random priority, and this chip has
  // no entropy source.
  CHECK_DIF_OK(
      dif_rv_plic_irq_set_priority(&plic, wakeup_irq, kDifRvPlicMaxPriority));
  CHECK_DIF_OK(dif_rv_plic_irq_set_enabled(&plic, wakeup_irq, kPlicTarget,
                                           kDifToggleEnabled));
  CHECK_DIF_OK(dif_rv_plic_target_set_threshold(&plic, kPlicTarget, 0));
  CHECK_DIF_OK(dif_pwrmgr_irq_set_enabled(&pwrmgr, kDifPwrmgrIrqWakeup,
                                          kDifToggleEnabled));

  // One tick for each cycle of its clock
  CHECK_DIF_OK(dif_rv_timer_reset(&rv_timer));
  CHECK_DIF_OK(dif_rv_timer_set_tick_params(
      &rv_timer, kHart,
      (dif_rv_timer_tick_params_t){.prescale = 0, .tick_step = 1}));
  CHECK_DIF_OK(dif_rv_timer_irq_set_enabled(
      &rv_timer, kDifRvTimerIrqTimerExpiredHart0Timer0, kDifToggleEnabled));
  CHECK_DIF_OK(
      dif_rv_timer_counter_set_enabled(&rv_timer, kHart, kDifToggleEnabled));

  irq_global_ctrl(false);
  irq_timer_ctrl(false);
  irq_external_ctrl(true);
}

bool test_main(void) {
  bool sim = kDeviceType == kDeviceSimVerilator;
  uint32_t aon_ticks = sim ? 1000 : 30;
  int plain_rounds = sim ? 2 : 20;
  uint32_t timer_rounds = sim ? 80 : 300;

  init();

  // The core's clock stands still during the sleep, so the core counts fewer
  // cycles than would fit into the time.
  uint32_t awake_cycles =
      (uint32_t)(kClockFreqCpuHz / 1000 * aon_ticks / (kClockFreqAonHz / 1000));
  uint32_t most_cycles = 0;
  for (int i = 0; i < 2 * plain_rounds; ++i) {
    sleep_kind_t kind = i % 2 == 0 ? kSleepKindIrqOff : kSleepKindIrqOn;
    uint32_t cycles;
    dif_pwrmgr_wakeup_reason_t reason = sleep_once(kind, aon_ticks, 0, &cycles);
    CHECK(reason.types == kDifPwrmgrWakeupTypeRequest &&
              reason.request_sources == aon_wakeup,
          "round %d: wake-up types %x, sources %x", i, reason.types,
          reason.request_sources);
    most_cycles = cycles > most_cycles ? cycles : most_cycles;
  }
  LOG_INFO("%d sleeps, at most %d cycles each; awake it would be %d",
           2 * plain_rounds, most_cycles, awake_cycles);
  CHECK(most_cycles < awake_cycles / 2, "the core's clock didn't stop");

  uint32_t slept = 0, fell_through = 0, aborted = 0, not_started = 0;
  for (uint32_t delay = 0; delay < timer_rounds; ++delay) {
    uint32_t cycles;
    dif_pwrmgr_wakeup_reason_t reason =
        sleep_once(kSleepKindSecondTimer, aon_ticks, delay, &cycles);
    if (reason.types & kDifPwrmgrWakeupTypeFallThrough) {
      ++fell_through;
    } else if (reason.types & kDifPwrmgrWakeupTypeAbort) {
      ++aborted;
    } else if (reason.types & kDifPwrmgrWakeupTypeRequest) {
      ++slept;
    } else {
      ++not_started;
    }
    // So the delays in between cover the time around the WFI.
    CHECK(delay != 0 || not_started == 1, "slept with an interrupt waiting");
    CHECK(delay != timer_rounds - 1 ||
              reason.types == kDifPwrmgrWakeupTypeRequest,
          "the longest delay is too short to sleep");
  }
  LOG_INFO(
      "second timer: %d slept, %d fell through, %d aborted, %d didn't start",
      slept, fell_through, aborted, not_started);
  return true;
}
