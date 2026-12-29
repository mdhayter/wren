// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Zcmp instructions for the tests of debug mode, and what a debugger has to find at each. How a core
// gets into debug mode differs, so the rest of the test is with each core. To be included by a
// program that defines:
// - stack_top: the stack pointer at the start of seq
// - seq_end: where seq returns to, the value for t6
// - .L_fail: where to go if something is wrong
  .equ SEQ_LEN, 0x10             // bytes of seq
  .equ S0, 0x11223344            // s0 at the start of seq; each register after it has one more

  .option push
  .option arch, +c, +zcmp
  /**
   * The instructions to go through.
   * @param[in] ra seq + 0xa, for cm.popret
   * @param[in] t6 where to return to
   */
  .balign 4
  .type seq, @function
seq:
  cm.push {ra, s0-s3}, -48       // 0x0
  c.addi s0, 1                   // 0x2
  cm.mva01s s0, s1               // 0x4
  cm.mvsa01 s2, s3               // 0x6
  cm.popret {ra, s0-s3}, 48      // 0x8
  c.mv ra, t6                    // 0xa
  cm.push {ra, s0-s11}, -64      // 0xc
  cm.popretz {ra, s0-s11}, 64    // 0xe
  j    .L_fail
  .size seq, .-seq

  /**
   * Different values in s0 to s11, a0 and a1. Clobbers t0.
   */
  .balign 4
  .type set_regs, @function
set_regs:
  li   t0, S0
  .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
  addi s\n, t0, \n
  .endr
  addi a0, t0, 12
  addi a1, t0, 13
  ret
  .size set_regs, .-set_regs

  /**
   * After seq: s0 to s11 and the stack pointer as before, a0 is 0, a1 is s1. Goes to .L_fail if not.
   * Clobbers t0 and t1.
   */
  .balign 4
  .type check_regs, @function
check_regs:
  li   t0, S0
  .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
  addi t1, t0, \n
  bne  s\n, t1, .L_fail
  .endr
  bnez a0, .L_fail
  bne  a1, s1, .L_fail
  la   t0, stack_top
  bne  sp, t0, .L_fail
  ret
  .size check_regs, .-check_regs
  .option pop

  .balign 4
// The registers before the instruction at each two bytes of seq: five tables of SEQ_LEN / 2 words,
// in this order. 0: not known. cm.popret starts again after a halt, with some registers loaded.
seq_sp:
  .4byte stack_top, stack_top - 48, stack_top - 48, stack_top - 48, stack_top - 48, stack_top
  .4byte stack_top, stack_top - 64
seq_a0:
  .4byte S0 + 12, S0 + 12, S0 + 12, S0 + 1, S0 + 1, S0 + 1, S0 + 1, S0 + 1
seq_a1:
  .4byte S0 + 13, S0 + 13, S0 + 13, S0 + 1, S0 + 1, S0 + 1, S0 + 1, S0 + 1
seq_s2:
  .4byte S0 + 2, S0 + 2, S0 + 2, S0 + 2, 0, S0 + 2, S0 + 2, S0 + 2
seq_s3:
  .4byte S0 + 3, S0 + 3, S0 + 3, S0 + 3, 0, S0 + 3, S0 + 3, S0 + 3
seq_steps:                       // where single steps from seq go
  .4byte seq + 0x2, seq + 0x4, seq + 0x6, seq + 0x8, seq + 0xa, seq + 0xc, seq + 0xe
  .4byte seq_end
seq_steps_end:
