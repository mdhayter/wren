// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Self-checking test of code that software enables before it runs it, as a boot ROM does with
// flash. Exit code 0 = pass, otherwise the failing check.
//
// Before the enable, a predicted fetch and the prefetcher may read that code already, and get bus
// errors. Those must not stay in the cache.
// After an enable the program waits a little: a call during a read that began before the enable
// would get that read's error. Without the wait it would need a FENCE.I, which would hide what this
// tests.
// - First run: a call goes to a function in the slow memory many times. Then the bench resets.
// - Second run: the slow memory is off. The same call goes to the fast memory now. After the enable
//   the function in the slow memory runs. Then the same without a reset, and with an error that
//   only the prefetcher got.
  .equ BENCH, 0x43800200         // +0x10 exit code, +0x40 run; write: slow memory on or off
  .equ SLOW,  0x20000040         // the part that can be off; 32 bytes before it a line that can't
  .section .text
  .global _start
  .option norvc
  .option norelax                // so that .org below holds
  .type _start, @function
_start:
  la   t0, trap
  csrw mtvec, t0
  li   s8, BENCH
  li   s6, 0                     // where an expected trap goes on
  lw   s7, 0x40(s8)              // 0: first run, 1: after the reset
  li   s2, SLOW
  li   s4, 1
  bnez s7, 2f
  la   t0, slow_code             // the memory keeps it over the reset
  la   t1, .L_slow_end
  mv   t2, s2
1:
  lw   t3, 0(t0)
  sw   t3, 0(t2)
  addi t0, t0, 4
  addi t2, t2, 4
  bltu t0, t1, 1b
  lw   t3, 0(s2)                 // and the same function in the line before
  sw   t3, -32(s2)
  lw   t3, 4(s2)
  sw   t3, -28(s2)
  lw   t3, -28(s2)
  fence.i
  mv   s3, s2
  j    3f
2:
  la   s3, slow_code             // the copy in the fast memory
3:
  li   s0, 0
  li   a0, 0
4:
  jalr s3                 // the call that the predictor learns
  addi s0, s0, 1
  li   t0, 50
  bne  s0, t0, 4b
  li   a7, 1
  bne  a0, s0, .L_fail
  li   a7, 0x100                 // asks the bench for the reset
  beqz s7, .L_fail

  sw   s4, 0x40(s8)              // enable, and wait until it is done
  lw   t0, 0x40(s8)
  call wait
  jalr s2
  li   a7, 2
  li   t0, 51
  bne  a0, t0, .L_fail

  // Without a reset: the predictor learns the slow memory again, then the call goes to the fast one
  // while the slow one is off. FENCE.I empties the cache.
  mv   s3, s2
  li   s5, 3                     // calls to the slow memory, the fast one, the slow one again
5:
  li   s0, 0
6:
  jalr s3
  addi s0, s0, 1
  li   t0, 50
  bne  s0, t0, 6b
  li   a7, 3
  addi s5, s5, -1
  li   t0, 2
  bne  s5, t0, 7f
  sw   zero, 0x40(s8)            // off
  lw   t0, 0x40(s8)
  fence.i
  la   s3, slow_code
  j    5b
7:
  beqz s5, 8f
  sw   s4, 0x40(s8)              // on
  lw   t0, 0x40(s8)
  call wait
  mv   s3, s2
  j    5b
8:
  li   t0, 201
  bne  a0, t0, .L_fail

  // The prefetcher alone: code in the line before, then that line's successor
  li   a7, 4
  sw   zero, 0x40(s8)
  lw   t0, 0x40(s8)
  fence.i
  jalr ra, -32(s2)
  li   t0, 100
9:
  addi t0, t0, -1
  bnez t0, 9b
  sw   s4, 0x40(s8)
  lw   t0, 0x40(s8)
  call wait
  jalr s2
  li   t0, 203
  bne  a0, t0, .L_fail

  // Off for real: the fetch still traps
  li   a7, 5
  sw   zero, 0x40(s8)
  lw   t0, 0x40(s8)
  fence.i
  la   s6, 1f
  jalr s2
  j    .L_fail
1:
  li   s6, 0
  li   a7, 0
.L_fail:
  sw   a7, 0x10(s8)
1:
  j    1b
  .size _start, .-_start

  /**
   * Wait until reads from before the enable are done. Clobbers t0.
   */
  .balign 4
  .type wait, @function
wait:
  li   t0, 200
1:
  addi t0, t0, -1
  bnez t0, 1b
  ret
  .size wait, .-wait

  /**
   * Trap handler. A fetch error goes on at s6. Any other ends the program with exit code 100 +
   * mcause.
   * @param[in] s6 where to go on, 0: no trap expected.
   * Clobbers t0, t1 and a7.
   */
  .balign 4
  .type trap, @function
trap:
  beqz s6, 1f
  csrr t0, mcause
  li   t1, 1
  bne  t0, t1, .L_fail
  csrw mepc, s6
  mret
1:
  csrr a7, mcause
  addi a7, a7, 100
  j    .L_fail
  .size trap, .-trap

  /**
   * Copied to the slow memory. @param[in,out] a0 goes up by 1.
   */
  .balign 32
  .type slow_code, @function
slow_code:
  addi a0, a0, 1
  ret
  .size slow_code, .-slow_code
.L_slow_end:

  .org 0x8080
  /**
   * The core's first instruction, at 0x8080.
   */
  .balign 4
  .global boot
  .type boot, @function
boot:
  lui  t0, %hi(_start)
  jr   %lo(_start)(t0)
  .size boot, .-boot
