// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Self-checking test of fetch through the cache. Exit code 0 = pass, otherwise the failing check.
  .equ CODE, 0x43800210
  .section .text
  .global _start
  .option norvc
  .option norelax                // so that .org below holds
  .type _start, @function
_start:
  la   t0, trap
  csrw mtvec, t0
  li   s11, 0                  // traps taken

  // 1: rewrite a function 300 times, FENCE.I each time, and move it through 16 cache sets
  li   s0, 0
  li   s1, 300
1:
  la   a0, buf
  andi t0, s0, 15
  slli t0, t0, 3
  add  a0, a0, t0
  slli t1, s0, 20              // addi a0, x0, s0
  li   t2, 0x00000513
  or   t1, t1, t2
  sw   t1, 0(a0)
  li   t2, 0x00008067          // ret
  sw   t2, 4(a0)
  fence.i
  jalr a0
  li   a7, 1
  bne  a0, s0, .L_fail
  addi s0, s0, 1
  bne  s0, s1, 1b

  // 2: the same, with the function run often first, so that it is surely cached
  li   s0, 0
2:
  la   s2, buf2
  slli t1, s0, 20
  li   t2, 0x00000513
  or   t1, t1, t2
  sw   t1, 0(s2)
  li   t2, 0x00008067
  sw   t2, 4(s2)
  fence.i
  li   s3, 200
3:
  jalr s2
  li   a7, 2
  bne  a0, s0, .L_fail
  addi s3, s3, -1
  bnez s3, 3b
  addi s0, s0, 1
  li   t0, 12
  bne  s0, t0, 2b

  // 3: a fetch error traps with mcause 1, twice (an error must not be cached as good data). In the
  //    fast memory the lower word of a 64-bit beat fails, in the slow memory the upper word.
  li   s4, 0x10018000
  la   s10, 6f
  li   s0, 2
5:
  jalr s4
  li   a7, 4
  j    .L_fail
6:
  addi s0, s0, -1
  bnez s0, 5b
  li   s4, 0x2000f004
  la   s10, 6f
  li   s0, 2
5:
  jalr s4
  li   a7, 8
  j    .L_fail
6:
  addi s0, s0, -1
  bnez s0, 5b
  // The same for an instruction of which only the second half is in a line that fails
  li   s4, 0x10017ffe
  li   t0, 0x00130000            // the upper halfword: the first half of "addi zero, t1, 1"
  sw   t0, -2(s4)
  fence.i
  la   s10, 6f
  li   s0, 2
5:
  jalr s4
  li   a7, 9
  j    .L_fail
6:
  addi s0, s0, -1
  bnez s0, 5b
  li   t0, 6
  li   a7, 5
  bne  s11, t0, .L_fail

  li   a7, 0
.L_fail:
  li   t0, CODE
  sw   a7, 0(t0)
7:
  j    7b
  .size _start, .-_start

  /**
   * Trap handler. Expects only a fetch error at the address in s4, and goes on at s10.
   * @param[in] s4 the address that fails.
   * @param[in] s10 where to go on.
   * @param[in,out] s11 traps taken.
   * Clobbers t0, t1 and a7.
   */
  .balign 4
  .type trap, @function
trap:
  csrr t0, mcause
  li   t1, 1
  li   a7, 6
  bne  t0, t1, .L_fail
  csrr t0, mepc
  li   a7, 7
  bne  t0, s4, .L_fail
  addi s11, s11, 1
  csrw mepc, s10
  mret
  .size trap, .-trap

  .balign 256
  .type buf, @object
buf:
  .zero 256
  .size buf, .-buf
  .type buf2, @object
buf2:
  .zero 16
  .size buf2, .-buf2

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
