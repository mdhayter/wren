// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The program that hw/wren/sw/host/rv_dm_debug_test.rs debugs over JTAG. It
// repeats a calculation with a known result, so that a halt which changes a
// register, memory or the program's path shows up as a wrong result. The
// debugger ends it by setting `debug_stop`. The host finds the symbols below in
// the ELF file.

#include <stdbool.h>
#include <stdint.h>

#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

OTTF_DEFINE_TEST_CONFIG();

enum {
  kWords = 64,
  kPasses = 8,
  // What work() returns, worked out apart from this program.
  kExpected = 0xc8a97861,
};

// Set by the debugger.
volatile uint32_t debug_stop;
// For the debugger's own reads and writes; the program ignores it.
volatile uint32_t debug_scratch[16];
// Read by the debugger.
volatile uint32_t debug_rounds;
volatile uint32_t debug_wrong;

static uint32_t buffer[kWords];

// Loads, stores, multiplications, divisions, shifts and branches that depend on
// the data. Every value is used by the next step.
static OT_NOINLINE uint32_t work(void) {
  uint32_t x = 0x12345678;
  for (uint32_t i = 0; i < kWords; ++i) {
    x = x * 1664525 + 1013904223;
    buffer[i] = x;
  }
  uint32_t sum = 0;
  for (uint32_t pass = 0; pass < kPasses; ++pass) {
    for (uint32_t i = 0; i < kWords; ++i) {
      uint32_t v = buffer[(i + sum) % kWords];
      if (v & 1) {
        sum += v / ((i + pass) | 1);
      } else {
        sum ^= (v << 5) | (v >> 27);
      }
      buffer[i] = sum + v;
    }
  }
  return sum;
}

// A breakpoint goes on each of these. The first gets the number of rounds in
// a0.
OT_NOINLINE void debug_round(uint32_t round) {
  asm volatile("" : : "r"(round) : "memory");
}

// For single steps: the address after each one is known.
OT_NAKED OT_NOINLINE void debug_steps(void) {
  asm volatile(
      ".option push\n"
      ".option norvc\n"
      "li   t0, 1\n"         // +0
      "addi t0, t0, 2\n"     // +4
      "bnez t0, 1f\n"        // +8, taken
      "li   t0, 100\n"       // +12
      "1: addi t0, t0, 4\n"  // +16
      "beqz t0, 1b\n"        // +20, not taken
      "ret\n"                // +24
      ".option pop\n");
}

bool test_main(void) {
  // Otherwise the linker drops it.
  (void)debug_scratch[0];
  LOG_INFO("rv_dm test: working");
  while (debug_stop == 0) {
    debug_round(debug_rounds);
    debug_steps();
    if (work() != kExpected) {
      ++debug_wrong;
    }
    ++debug_rounds;
  }
  LOG_INFO("rv_dm test: %d rounds, %d wrong", debug_rounds, debug_wrong);
  return debug_rounds > 0 && debug_wrong == 0;
}
