// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Program for rv_core_kudu's unit test: debug mode among Zcmp instructions, which the core splits
// into several. A single step has to go over each as a whole and count one instruction. A debug
// request has to find the core before or after one, never with only the stack pointer or one
// register of a double move changed. The instructions are in core_dv's zcmp_seq.S. Exit code 0 is a
// pass, else the number of the step (a7).

#include "bench.S"

  .equ LEVELS, 0x20              // {debug, external, timer, software}
  .equ LEVELS_LATER, 0x24        // the same, after bits 31:4 cycles
  .equ DM_HALT, 0x80030800       // where the core starts in debug mode
  .equ LAST_DELAY, 150
  .equ stack_top, 0xa0001000     // in the slow memory, so that instructions wait for each other

  // tp: variables
  .equ V_STEP, 0                 // 1: go through seq in single steps, 2: they have started
  .equ V_COUNT, 4                // debug entries
  .equ V_INSIDE, 8               // of these, in seq
  .equ V_SAVE, 12                // the debug code's registers
  .equ V_INSTRET, 20             // minstret in the debug code

  .section .text
  .global _start
  .option norelax                // so that .org in boot.S holds
  .option arch, +c, +zcmp

#include "zcmp_seq.S"

  .balign 4
  .type _start, @function
_start:
  la   t0, trap
  csrw mtvec, t0
  la   tp, vars
  la   sp, stack_top
  li   gp, BENCH
  la   t0, dbg_code
  la   t1, dbg_code_end
  li   t2, DM_HALT
1:
  lw   t3, 0(t0)
  sw   t3, 0(t2)
  addi t0, t0, 4
  addi t2, t2, 4
  bltu t0, t1, 1b
  lw   zero, -4(t2)

  // 1: single steps
  li   a7, 1
  li   t0, 1
  sw   t0, V_STEP(tp)
  jal  set_regs
  la   ra, seq + 0xa
  la   t6, seq_end
  li   t0, 8
  sw   t0, LEVELS(gp)            // the debug code goes to seq
1:
  j    1b
seq_end:
  li   t0, 2
  beq  a7, t0, .L_seq_back
  jal  check_regs
  la   t0, log                   // eight steps, each one instruction
  la   t1, seq_steps
  la   t2, seq_steps_end
1:
  lw   t3, 0(t0)
  lw   t4, 0(t1)
  bne  t3, t4, .L_fail
  addi t0, t0, 4
  addi t1, t1, 4
  bltu t1, t2, 1b
  lw   t0, V_COUNT(tp)
  li   t1, 9
  bne  t0, t1, .L_fail

  // 2: debug requests after 1 to LAST_DELAY cycles
  li   a7, 2
  sw   zero, V_STEP(tp)
  sw   zero, V_COUNT(tp)
  sw   zero, V_INSIDE(tp)
  li   a6, 1
.L_request:
  jal  set_regs
  slli t0, a6, 4
  ori  t0, t0, 8
  sw   t0, LEVELS_LATER(gp)
  la   ra, seq + 0xa
  la   t6, seq_end
  j    seq
.L_seq_back:
  jal  check_regs
1:
  lw   t0, V_COUNT(tp)           // it has come
  bne  t0, a6, 1b
  addi a6, a6, 1
  li   t0, LAST_DELAY
  bgeu t0, a6, .L_request
  lw   t0, V_INSIDE(tp)          // often enough in seq
  li   t1, 30
  bltu t0, t1, .L_fail

  li   a7, 0
.L_fail:
  li   t0, BENCH
  sw   a7, 0x10(t0)
1:
  j    1b
  .size _start, .-_start

  // No exception or interrupt is expected.
  .balign 4
  .type trap, @function
trap:
  j    .L_fail
  .size trap, .-trap

  /**
   * Copied to DM_HALT, so only absolute addresses. In seq, the stack pointer, a0 and s2 have to fit
   * the instruction that comes next; then use the stack below it.
   */
  .balign 4
  .type dbg_code, @function
dbg_code:
  j    1f
  nop
  ebreak                         // for exceptions: stay here
1:
  csrw dscratch0, t0
  csrr t0, minstret
  csrw dscratch1, t1
  sw   t0, V_INSTRET(tp)
  sw   t2, V_SAVE(tp)
  sw   t3, V_SAVE + 4(tp)
  sw   zero, LEVELS(gp)
  lw   zero, LEVELS(gp)
  lw   t0, V_COUNT(tp)
  addi t1, t0, 1
  sw   t1, V_COUNT(tp)

  lw   t1, V_STEP(tp)
  beqz t1, 3f
  li   t2, 1
  bne  t1, t2, 2f
  li   t1, 2                     // the first time: start at seq, with single steps
  sw   t1, V_STEP(tp)
  lui  t1, %hi(seq)
  addi t1, t1, %lo(seq)
  csrw dpc, t1
  csrsi dcsr, 4
  j    5f
2:
  lw   t1, V_INSTRET(tp)         // the step, j and csrw
  li   t2, 3
  bne  t1, t2, 6f
  slli t0, t0, 2                 // entry 1 is the first of the log
  lui  t1, %hi(log - 4)
  add  t1, t1, t0
  csrr t2, dpc
  sw   t2, %lo(log - 4)(t1)
  lui  t1, %hi(seq_end)
  addi t1, t1, %lo(seq_end)
  bne  t2, t1, 3f
  csrci dcsr, 4                  // the end
3:
  csrr t0, dpc
  lui  t1, %hi(seq)
  addi t1, t1, %lo(seq)
  sub  t0, t0, t1
  li   t1, SEQ_LEN
  bgeu t0, t1, 5f
  lw   t1, V_INSIDE(tp)
  addi t1, t1, 1
  sw   t1, V_INSIDE(tp)
  slli t0, t0, 1                 // the stack pointer that belongs to this instruction
  lui  t1, %hi(seq_sp)
  add  t1, t1, t0
  lw   t1, %lo(seq_sp)(t1)
  bne  t1, sp, 6f
  lui  t1, %hi(seq_a0)
  add  t1, t1, t0
  lw   t1, %lo(seq_a0)(t1)
  bne  t1, a0, 6f
  li   t1, 2 * 0x6               // cm.mvsa01: neither register has changed
  bne  t0, t1, 4f
  li   t1, S0 + 2
  beq  t1, s2, 4f
6:
  li   t1, 50
  sw   t1, 0x10(gp)
4:
  .irp n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13
  sw   t1, -4 * \n(sp)
  .endr
5:
  lw   t2, V_SAVE(tp)
  lw   t3, V_SAVE + 4(tp)
  li   t0, -3                    // 0 after dret
  csrw minstret, t0
  csrr t0, dscratch0
  csrr t1, dscratch1
  dret
  .size dbg_code, .-dbg_code
  .balign 4
dbg_code_end:

log:
  .zero 64
vars:
  .zero 24

#include "boot.S"
