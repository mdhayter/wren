// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Program for the cores' unit tests: the instructions of Zbkb and Zbkx that aren't in Zbb, each
// against the same worked out with shifts and logic, and the reserved encodings next to them.
// bench.S is the core's own. Exit code 0 is a pass, else the number of the step (a7).

#include "bench.S"

  .equ ROUNDS, 200               // pairs of values, the first FIXED ones from a table
  .equ FIXED, 6

  .section .text
  .global _start
  .option norelax                // so that .org in boot.S holds
  .option arch, +zbb, +zbkb, +zbkx
  .type _start, @function
_start:
  la   t0, trap
  csrw mtvec, t0
  li   s0, 0                     // round
  li   s1, 0x2f6b1d93            // pseudo-random values, xorshift
.L_round:
  li   t0, FIXED
  bgeu s0, t0, 1f
  la   t1, values
  slli t0, s0, 3
  add  t1, t1, t0
  lw   s2, 0(t1)
  lw   s3, 4(t1)
  j    2f
1:
  jal  random
  mv   s2, s1
  jal  random
  mv   s3, s1
  andi t0, s0, 1                 // every other time small indices for the permutations
  beqz t0, 2f
  li   t0, 0x03030303
  and  s3, s3, t0
2:

  li   a7, 1                     // pack, packh
  slli t0, s3, 16
  slli t1, s2, 16
  srli t1, t1, 16
  or   t0, t0, t1
  pack t2, s2, s3
  bne  t2, t0, .L_fail
  andi t0, s3, 0xff
  slli t0, t0, 8
  andi t1, s2, 0xff
  or   t0, t0, t1
  packh t2, s2, s3
  bne  t2, t0, .L_fail
  slli t0, s2, 16                // with x0 it is zext.h
  srli t0, t0, 16
  pack t2, s2, zero
  bne  t2, t0, .L_fail

  li   a7, 2                     // brev8, zip, unzip: bit by bit
  li   t3, 0                     // bit number
  li   a0, 0
  li   a1, 0
  li   a2, 0
1:
  srl  t0, s2, t3
  andi t0, t0, 1
  xori t1, t3, 7                 // in its byte the other way round
  sll  t2, t0, t1
  or   a0, a0, t2
  slli t1, t3, 1                 // zip: bit i goes to 2 i, or 2 (i - 16) + 1
  li   t4, 16
  bltu t3, t4, 2f
  addi t1, t1, -31
2:
  sll  t2, t0, t1
  or   a1, a1, t2
  srl  t0, s2, t1                // unzip: the other way
  andi t0, t0, 1
  sll  t2, t0, t3
  or   a2, a2, t2
  addi t3, t3, 1
  li   t4, 32
  bltu t3, t4, 1b
  brev8 t0, s2
  bne  t0, a0, .L_fail
  zip  t0, s2
  bne  t0, a1, .L_fail
  unzip t0, s2
  bne  t0, a2, .L_fail

  li   a7, 3                     // xperm4 and xperm8
  li   a0, 4
  jal  permute
  xperm4 t0, s2, s3
  bne  t0, a1, .L_fail
  li   a0, 8
  jal  permute
  xperm8 t0, s2, s3
  bne  t0, a1, .L_fail

  li   t0, 0x00010203            // the same as rev8, whose code differs little from brev8's
  xperm8 t0, s2, t0
  rev8 t1, s2
  bne  t0, t1, .L_fail

  li   a7, 4                     // results used at once, in pairs
  zip  t0, s2
  unzip t1, t0
  brev8 t2, t1
  brev8 t3, t2
  bne  t3, s2, .L_fail
  addi s0, s0, 1
  li   t0, ROUNDS
  bltu s0, t0, .L_round

#ifndef DRAFT_BITMANIP            // where some of them are instructions of the draft
  li   a7, 5                     // each reserved encoding is an illegal instruction
  la   s2, reserved
  la   s3, reserved_end
3:
  la   s10, 1f
  li   a3, -1
  jr   s2
1:
  li   t0, 2
  bne  a3, t0, .L_fail
  bne  a4, s2, .L_fail
  addi s2, s2, 4
  bltu s2, s3, 3b
#endif

  li   a7, 0
.L_fail:
  li   t0, BENCH
  sw   a7, 0x10(t0)
1:
  j    1b
  .size _start, .-_start

  /**
   * Next pseudo-random value.
   * @param[in,out] s1 the value. Clobbers t0.
   */
  .balign 4
  .type random, @function
random:
  slli t0, s1, 13
  xor  s1, s1, t0
  srli t0, s1, 17
  xor  s1, s1, t0
  slli t0, s1, 5
  xor  s1, s1, t0
  ret
  .size random, .-random

  /**
   * What xperm4 and xperm8 should give.
   * @param[in] a0 bits of a part: 4 or 8, s2 the parts, s3 their numbers
   * @param[out] a1 the result. Clobbers t0 to t4.
   */
  .balign 4
  .type permute, @function
permute:
  li   a1, 0
  li   t3, 0                     // first bit of the part
  li   t4, 1
  sll  t4, t4, a0
  addi t4, t4, -1                // mask of a part
1:
  srl  t0, s3, t3
  and  t0, t0, t4
  mul  t0, t0, a0                // the chosen part's first bit
  li   t1, 32
  bgeu t0, t1, 2f                // there is none: 0
  srl  t0, s2, t0
  and  t0, t0, t4
  sll  t0, t0, t3
  or   a1, a1, t0
2:
  add  t3, t3, a0
  li   t1, 32
  bltu t3, t1, 1b
  ret
  .size permute, .-permute

  /**
   * Trap handler: go on at s10.
   * @param[out] a3 mcause, a4 mepc
   */
  .balign MTVEC_ALIGN
  .type trap, @function
trap:
  csrr a3, mcause
  csrr a4, mepc
  csrw mepc, s10
  mret
  .size trap, .-trap

  .balign 4
values:
  .4byte 0x00000000, 0xffffffff, 0xffffffff, 0x00000000, 0x76543210, 0x01234567
  .4byte 0x76543210, 0x89abcdef, 0x03020100, 0x00010203, 0x80000001, 0x04030201

  // Next to zip, unzip and brev8: other numbers in the place of the second register
  .macro op_imm funct7, funct3, but, but2=-1
  .set i, 0
  .rept 32
  .if i != \but && i != \but2
  .4byte \funct7 << 25 | i << 20 | 10 << 15 | \funct3 << 12 | 10 << 7 | 0x13
  .endif
  .set i, i + 1
  .endr
  .endm
  .balign 4
reserved:
  op_imm 0x04, 1, 15
  op_imm 0x04, 5, 15
  op_imm 0x34, 5, 7, 24          // 24: rev8
  // The other functions of pack's and xperm's codes
  .irp funct3, 0, 1, 2, 3, 5, 6
  .4byte 0x04 << 25 | 11 << 20 | 10 << 15 | \funct3 << 12 | 10 << 7 | 0x33
  .endr
  .irp funct3, 0, 3, 5, 6, 7     // 1: bset
  .4byte 0x14 << 25 | 11 << 20 | 10 << 15 | \funct3 << 12 | 10 << 7 | 0x33
  .endr
reserved_end:

#include "boot.S"
