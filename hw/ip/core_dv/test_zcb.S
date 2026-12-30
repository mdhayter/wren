// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Program for the cores' unit tests: the Zcb instructions, each against the 32-bit instruction that
// it stands for, with every choice of registers and offsets, and the reserved encodings next to
// them. bench.S is the core's own. Exit code 0 is a pass, else the number of the step (a7).
// Needs an assembler that knows Zcb (binutils 2.42).

#include "bench.S"

  .equ ROUNDS, 16                // sets of values

  // Go to .L_fail if two registers differ. It can be too far away for a branch.
  .macro expect reg, value
  beq  \reg, \value, .L_ok\@
  j    .L_fail
.L_ok\@:
  .endm

  // rd' = rd' op rs2'. Values: s2 and s3.
  .macro check_op name, long, rd, rs
  mv   \rd, s2
  mv   \rs, s3
  \long t0, \rd, \rs
  c.\name \rd, \rs
  expect \rd, t0
  .endm

  // rd' = op rd'. Value: s2.
  .macro check_unary name, rd
  mv   \rd, s2
  \name t0, \rd
  c.\name \rd
  expect \rd, t0
  .endm

  // rd' = memory. s4 is the buffer's address.
  .macro check_load name, rd, rs, offset
  mv   \rs, s4
  \name t0, \offset(s4)
  c.\name \rd, \offset(\rs)
  expect \rd, t0
  .endm

  // Memory = rs2'. s4 is the buffer's address; its second word is for the 32-bit instruction.
  // Values: s2, and s3 for what was there before.
  .macro check_store name, rs2, rs, offset
  sw   s3, 0(s4)
  sw   s3, 4(s4)
  mv   \rs2, s2
  mv   \rs, s4
  \name \rs2, \offset + 4(s4)
  c.\name \rs2, \offset(\rs)
  lw   t0, 0(s4)
  lw   t1, 4(s4)
  expect t0, t1
  .endm

  .section .text
  .global _start
  .option norelax                // so that .org in boot.S holds
  .type _start, @function
_start:
  la   t0, trap
  csrw mtvec, t0

  // 1: the instructions
  li   a7, 1
  li   s5, 0
.L_round:
  la   t0, values
  slli t1, s5, 3
  add  t0, t0, t1
  lw   s2, 0(t0)
  lw   s3, 4(t0)
  la   s4, buffer
  jal  all_ops
  addi s5, s5, 1
  li   t0, ROUNDS
  bltu s5, t0, .L_round

  // 2: reserved encodings: each is an illegal instruction, by itself
  li   a7, 2
  la   s2, reserved
  la   s3, reserved_end
.L_reserved:
  la   s10, 1f
  li   a3, -1
  jr   s2
1:
  li   t0, 2
  expect a3, t0
  expect a4, s2
  lhu  t0, 0(s2)
  expect a5, t0
  addi s2, s2, 2
  bltu s2, s3, .L_reserved

  li   a7, 0
.L_fail:
  li   t0, BENCH
  sw   a7, 0x10(t0)
1:
  j    1b
  .size _start, .-_start

  /**
   * Trap handler: go on at s10.
   * @param[out] a3 mcause, a4 mepc, a5 mtval
   */
  .balign MTVEC_ALIGN
  .type trap, @function
trap:
  csrr a3, mcause
  csrr a4, mepc
  csrr a5, mtval
  csrw mepc, s10
  mret
  .size trap, .-trap

  .option push
  .option arch, +zcb, +zbb
  // Reserved encodings
  .balign 4
reserved:
  .set i, 0
  .rept 1 << 10                  // 100 1xx in the loads and stores
  .2byte 0x9000 | (i >> 8 & 3) << 10 | (i & 0xff) << 2
  .set i, i + 1
  .endr
  .set i, 0
  .rept 1 << 7                   // c.sh with bit 6
  .2byte 0x8c40 | (i >> 4) << 7 | (i >> 3 & 1) << 5 | (i & 7) << 2
  .set i, i + 1
  .endr
  .set i, 0
  .rept 1 << 7                   // c.subw and c.addw, only in RV64
  .2byte 0x9c01 | (i >> 4) << 7 | (i & 0xf) << 2
  .set i, i + 1
  .endr
  .irp op, 4, 6, 7               // c.zext.w, only in RV64, and two that nothing uses
  .set i, 0
  .rept 1 << 3
  .2byte 0x9c61 | i << 7 | \op << 2
  .set i, i + 1
  .endr
  .endr
reserved_end:
  .option pop

  .balign 4
values:
  // Around the signs first
  .4byte 0x00000000, 0xffffffff, 0xffffffff, 0x00000000, 0x0000007f, 0x00000080
  .4byte 0x00000080, 0x0000007f, 0x00007fff, 0x00008000, 0x00008000, 0x00007fff
  .4byte 0x7fffff7f, 0x80000080, 0x80008000, 0x7fff7fff, 0xffffff80, 0x00000001
  .4byte 0x12345678, 0x9abcdef0, 0xdeadbeef, 0x01020304, 0x8badf00d, 0xf1e2d3c4
  .4byte 0x5a5aa5a5, 0x0ff0f00f, 0xc3d2e1f0, 0x67452301, 0x00ff00ff, 0xff00ff00
  .4byte 0x1b873593, 0xcc9e2d51

buffer:
  .4byte 0, 0

#include "boot.S"

  /**
   * Every Zcb instruction with all registers and offsets.
   * @param[in] s2, s3 values, s4 address of the buffer
   * Clobbers a0 to a5, s0, s1, t0 and t1.
   */
  .balign 4
  .type all_ops, @function
all_ops:
  .option push
  .option arch, +zcb, +zbb
  .irp rd, s0, s1, a0, a1, a2, a3, a4, a5
  .irp name, zext.b, sext.b, zext.h, sext.h, not
  check_unary \name, \rd
  .endr
  .irp rs, s0, s1, a0, a1, a2, a3, a4, a5
  check_op mul, mul, \rd, \rs
  .endr
  .endr
  .irp rd, s0, s1, a0, a1, a2, a3, a4, a5
  .irp rs, s0, s1, a0, a1, a2, a3, a4, a5
  .irp offset, 0, 1, 2, 3
  check_store sb, \rd, \rs, \offset
  check_load lbu, \rd, \rs, \offset
  .endr
  .irp offset, 0, 2
  check_store sh, \rd, \rs, \offset
  check_load lhu, \rd, \rs, \offset
  check_load lh, \rd, \rs, \offset
  .endr
  .endr
  .endr
  .option pop
  ret
  .size all_ops, .-all_ops
