// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Self-checking test of fetch through the cache. Exit code 0 = pass, otherwise the failing check.
  .equ CODE, 0x83800210
  .section .text
  .global _start
  .option norvc
  j trap                       // 0x80000000: trap vector (Kudu uses one vector)
  .org 0x80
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

  // 3: uncached region: new code without FENCE.I, as a debugger does it. Reading the code back
  //    makes sure the stores are done.
  li   s0, 0
  li   s2, 0x80030000
4:
  slli t1, s0, 20
  li   t2, 0x00000513
  or   t1, t1, t2
  sw   t1, 0(s2)
  li   t2, 0x00008067
  sw   t2, 4(s2)
  lw   t0, 0(s2)
  lw   t3, 4(s2)
  li   a7, 3
  bne  t0, t1, .L_fail
  bne  t3, t2, .L_fail
  jalr s2
  bne  a0, s0, .L_fail
  addi s0, s0, 1
  li   t0, 20
  bne  s0, t0, 4b

  // 4: a fetch error traps with mcause 1, twice (an error must not be cached as good data)
  li   s0, 2
5:
  li   t0, 0x80038010
  la   s10, 6f
  jalr t0
  li   a7, 4
  j    .L_fail
6:
  addi s0, s0, -1
  bnez s0, 5b
  li   t0, 2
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
   * Trap handler. Expects only the fetch error of check 4, and goes on at s10.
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
  li   t1, 0x80038010
  li   a7, 7
  bne  t0, t1, .L_fail
  addi s11, s11, 1
  csrw mepc, s10
  mret
  .size trap, .-trap

  .balign 256
  .type buf, @object
buf:  .zero 256
  .size buf, .-buf
  .type buf2, @object
buf2: .zero 16
  .size buf2, .-buf2

// For rv_core_kudu, which starts there and must open its PMP. kudu_icache's own bench has no PMP.
#ifdef BOOT_PAGE_ONLY
#include "boot.S"
#endif
