// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Small kernels that show what limits a core: its own speed (registers and
// cached code only), the path to SRAM, to flash, or to a peripheral. Each
// prints
//   BENCH <name> cycles=<core cycles> items=<count>
// The checksums are the same on every core and at every clock, and are checked.
// First comes the core clock's frequency, measured against rv_timer, whose
// clock is a different one. Loops are written in assembly where the compiler's
// choices would otherwise be measured.

#include <stdbool.h>
#include <stdint.h>

#include "hw/top/dt/rv_timer.h"  // Generated.
#include "sw/device/lib/arch/device.h"
#include "sw/device/lib/base/csr.h"
#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

#include "hw/top/rv_timer_regs.h"  // Generated.

OTTF_DEFINE_TEST_CONFIG();

enum {
  kWords = 4096,       // 16 KiB, four times either core's instruction cache
  kFlashWords = 1024,  // the image must fit in one 32 KiB flash bank
  kSort = 256,
  kMat = 24,
};

static uint32_t ram[kWords];
static uint32_t ram2[kWords];
// In flash. Only the first words are not 0: the time doesn't depend on the
// data.
static const uint32_t flash_words[kFlashWords] = {0x12345678, 0x9abcdef0, 3, 5,
                                                  7};
static mmio_region_t timer;

static inline uint32_t cycles(void) {
  uint32_t c;
  CSR_READ(CSR_REG_MCYCLE, &c);
  return c;
}

static uint32_t timer_now(void) {
  return mmio_region_read32(timer, RV_TIMER_TIMER_V_LOWER0_REG_OFFSET);
}

static uint32_t xorshift(uint32_t x) {
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  return x;
}

// Straight-line code of `n` pairs of independent instructions, 4 bytes each.
#define STRAIGHT(name, n)                                             \
  __attribute__((naked, noinline, aligned(64))) static uint32_t name( \
      uint32_t a, uint32_t b, uint32_t c) {                           \
    asm(".option push; .option norvc; .rept " #n                      \
        "; add a0, a0, a2; xor a1, a1, a2; .endr;"                    \
        "add a0, a0, a1; ret; .option pop;");                         \
  }
STRAIGHT(code_hot, 256)  // 2 KiB: in the cache
STRAIGHT(code_cold,
         1024)  // 8 KiB, twice the cache: never in it when run in full

static uint32_t k_alu(void) {
  uint32_t s = 1;
  for (int i = 0; i < 64; ++i) {
    s = code_hot(s, (uint32_t)i, 0x01234567);
  }
  return s;
}

static uint32_t k_alu_dep(void) {
  uint32_t s = 1;
  for (int i = 0; i < 256; ++i) {
    asm volatile(".rept 64; add %0, %0, %1; xor %0, %0, %1; .endr"
                 : "+r"(s)
                 : "r"(0x1357));
  }
  return s;
}

static uint32_t k_mul(void) {
  uint32_t s = 3;
  for (int i = 0; i < 256; ++i) {
    asm volatile(".rept 32; mul %0, %0, %1; .endr" : "+r"(s) : "r"(0x10003));
  }
  return s;
}

static uint32_t k_div(void) {
  uint32_t s = 0xfedcba98, t = 0;
  for (uint32_t i = 0; i < 512; ++i) {
    uint32_t q;
    asm volatile("divu %0, %1, %2" : "=r"(q) : "r"(s), "r"(i + 3));
    t += q;
  }
  return t;
}

// Branches that depend on random data.
static uint32_t k_branch(void) {
  uint32_t x = 0x2545f491, s = 0;
  for (int i = 0; i < 8192; ++i) {
    x = xorshift(x);
    if (x & 1) {
      asm volatile("addi %0, %0, 3" : "+r"(s));
    }
    if (x & 0x100) {
      asm volatile("xori %0, %0, 0x55" : "+r"(s));
    }
  }
  return s;
}

static uint32_t k_sort(void) {
  uint32_t x = 1, s = 0;
  for (int i = 0; i < kSort; ++i) {
    x = xorshift(x);
    ram[i] = x;
  }
  for (int i = 1; i < kSort; ++i) {
    uint32_t v = ram[i];
    int j = i;
    for (; j > 0 && ram[j - 1] > v; --j) {
      ram[j] = ram[j - 1];
    }
    ram[j] = v;
  }
  for (int i = 0; i < kSort; ++i) {
    s = s * 31 + ram[i];
  }
  return s;
}

static uint32_t k_matmul(void) {
  uint32_t *a = ram, *b = ram + kMat * kMat, *c = ram2, s = 0;
  for (uint32_t i = 0; i < 2 * kMat * kMat; ++i) {
    ram[i] = i * 7 + 1;
  }
  for (int i = 0; i < kMat; ++i) {
    for (int j = 0; j < kMat; ++j) {
      uint32_t t = 0;
      for (int k = 0; k < kMat; ++k) {
        t += a[i * kMat + k] * b[k * kMat + j];
      }
      c[i * kMat + j] = t;
      s = s * 31 + t;
    }
  }
  return s;
}

// Loads one after another that don't depend on each other.
static uint32_t load_seq(const uint32_t *p, size_t words) {
  const uint32_t *end = p + words;
  uint32_t last;
  asm volatile(
      "1: lw t0, 0(%0); lw t1, 4(%0); lw t2, 8(%0); lw t3, 12(%0);"
      "lw t4, 16(%0); lw t5, 20(%0); lw t6, 24(%0); lw %1, 28(%0);"
      "addi %0, %0, 32; bne %0, %2, 1b;"
      : "+r"(p), "=&r"(last)
      : "r"(end)
      : "t0", "t1", "t2", "t3", "t4", "t5", "t6", "memory");
  return last;
}

static uint32_t k_ram_load(void) {
  ram[kWords - 1] = 0xa5a5;
  return load_seq(ram, kWords);
}

static uint32_t k_ram_store(void) {
  uint32_t *p = ram, *end = ram + kWords;
  asm volatile(
      "1: sw %1, 0(%0); sw %1, 4(%0); sw %1, 8(%0); sw %1, 12(%0);"
      "sw %1, 16(%0); sw %1, 20(%0); sw %1, 24(%0); sw %1, 28(%0);"
      "addi %0, %0, 32; bne %0, %2, 1b;"
      : "+r"(p)
      : "r"(0x77), "r"(end)
      : "memory");
  return ram[kWords - 1];
}

static uint32_t k_ram_copy(void) {
  uint32_t *p = ram, *q = ram2, *end = ram + kWords;
  ram[kWords - 1] = 0x1234;
  asm volatile(
      "1: lw t0, 0(%0); lw t1, 4(%0); lw t2, 8(%0); lw t3, 12(%0);"
      "sw t0, 0(%1); sw t1, 4(%1); sw t2, 8(%1); sw t3, 12(%1);"
      "addi %0, %0, 16; addi %1, %1, 16; bne %0, %2, 1b;"
      : "+r"(p), "+r"(q)
      : "r"(end)
      : "t0", "t1", "t2", "t3", "memory");
  return ram2[kWords - 1];
}

// Each load's address comes from the load before it.
static uint32_t k_ram_chase(void) {
  uint32_t *p = ram;
  for (int i = 0; i < kWords / 16; ++i) {
    asm volatile(".rept 16; lw %0, 0(%0); .endr" : "+r"(p) : : "memory");
  }
  return (uint32_t)(p - ram);
}
static void chase_setup(void) {
  // A full cycle through all the words: a linear congruential generator.
  for (uint32_t i = 0; i < kWords; ++i) {
    ram[i] = (uint32_t)&ram[(i * 1029 + 555) % kWords];
  }
}

static uint32_t k_flash_load(void) {
  uint32_t s = 0;
  for (int i = 0; i < 4; ++i) {
    s += load_seq(flash_words, kFlashWords);
  }
  return s;
}

static uint32_t k_flash_random(void) {
  uint32_t i = 1, s = 0;
  for (int n = 0; n < 2048; ++n) {
    i = (i * 1029 + 555) % kFlashWords;
    s += *(const volatile uint32_t *)&flash_words[i];
  }
  return s;
}

static uint32_t k_code_cold(void) {
  uint32_t s = 1;
  for (uint32_t i = 0; i < 4; ++i) {
    s = code_cold(s, i, 0x01234567);
  }
  return s;
}

static uint32_t k_mmio(void) {
  uint32_t s = 0;
  for (int i = 0; i < 512; ++i) {
    s += mmio_region_read32(timer, RV_TIMER_CTRL_REG_OFFSET);
  }
  return s;
}

typedef struct kernel {
  const char *name;
  uint32_t (*run)(void);
  uint32_t items;
  uint32_t sum;
  void (*setup)(void);
} kernel_t;

static const kernel_t kernels[] = {
    {"alu", k_alu, 64 * 512, 0xd159c7e1, NULL},
    {"alu_dep", k_alu_dep, 256 * 128, 0x04d60001, NULL},
    {"mul_dep", k_mul, 256 * 32, 0x975b8003, NULL},
    {"div", k_div, 512, 0x4bf8cb4a, NULL},
    {"branch", k_branch, 8192, 0x00002fd6, NULL},
    {"sort", k_sort, kSort, 0x95955f71, NULL},
    {"matmul", k_matmul, kMat * kMat * kMat, 0x37a45780, NULL},
    {"ram_load", k_ram_load, kWords, 0x0000a5a5, NULL},
    {"ram_store", k_ram_store, kWords, 0x00000077, NULL},
    {"ram_copy", k_ram_copy, kWords, 0x00001234, NULL},
    {"ram_chase", k_ram_chase, kWords, 0x00000000, chase_setup},
    {"flash_load", k_flash_load, 4 * kFlashWords, 0x00000000, NULL},
    {"flash_random", k_flash_random, 2048, 0x59e26aee, NULL},
    {"code_cold", k_code_cold, 4 * 2048, 0x34567007, NULL},
    {"mmio", k_mmio, 512, 0x00000200, NULL},
};

bool test_main(void) {
  timer =
      mmio_region_from_addr(dt_rv_timer_primary_reg_block((dt_rv_timer_t)0));
  mmio_region_write32(timer, RV_TIMER_CFG0_REG_OFFSET, 1u << 16);  // step 1
  mmio_region_write32(timer, RV_TIMER_CTRL_REG_OFFSET, 1);

  // The core clock, over about 0.1 s of the timer's clock.
  uint32_t ticks = (uint32_t)kClockFreqPeripheralHz / 10;
  if (kDeviceType == kDeviceSimVerilator) {
    ticks = 2000;
  }
  uint32_t t0 = timer_now(), c0 = cycles(), t1;
  do {
    t1 = timer_now();
  } while (t1 - t0 < ticks);
  uint32_t c1 = cycles();
  uint32_t per_1000 = (c1 - c0) / ((t1 - t0) / 1000);
  LOG_INFO("CLOCK core=%u kHz (timer %u kHz), built for %u kHz",
           per_1000 * ((uint32_t)kClockFreqPeripheralHz / 1000) / 1000,
           (uint32_t)kClockFreqPeripheralHz / 1000,
           (uint32_t)kClockFreqCpuHz / 1000);

  for (size_t i = 0; i < ARRAYSIZE(kernels); ++i) {
    const kernel_t *k = &kernels[i];
    uint32_t sum[2], best = UINT32_MAX;
    // Twice, for the caches; the faster one counts.
    for (int run = 0; run < 2; ++run) {
      if (k->setup != NULL) {
        k->setup();
      }
      uint32_t start = cycles();
      sum[run] = k->run();
      uint32_t time = cycles() - start;
      best = time < best ? time : best;
    }
    CHECK(sum[0] == k->sum && sum[1] == k->sum,
          "%s: checksums %08x and %08x, expected %08x", k->name, sum[0], sum[1],
          k->sum);
    LOG_INFO("BENCH %s cycles=%u items=%u", k->name, best, k->items);
  }
  return true;
}
