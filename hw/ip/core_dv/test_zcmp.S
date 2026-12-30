// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Program for the cores' unit tests: the Zcmp instructions against a model in software, with every
// register list, stack size and pair of registers; with interrupts and access faults in the middle;
// and the reserved encodings. minstret has to count each as one instruction, also if it starts
// again. bench.S is the core's own. Exit code 0 is a pass, else the number of the step (a7). Needs
// an assembler that knows Zcmp (binutils 2.42).

#include "bench.S"

  .equ LEVELS, 0x20              // interrupt levels {external, timer, software}
  .equ LEVELS_LATER, 0x24        // the same, after bits 31:4 cycles

  .equ WORDS, 64                 // of the stack
  .equ SP_WORD, 32               // where the stack pointer starts
  .equ REGS, 15                  // ra, s0 to s11, a0, a1
  .equ LISTS, 12                 // register lists
  .equ PUSH, 0                   // cases: 48 of each, then 64 of each move
  .equ POP, 48
  .equ POPRETZ, 96
  .equ POPRET, 144
  .equ MVSA01, 192
  .equ MVA01S, 256
  .equ CASES, 320
  .equ RESTARTS, 50             // at least so many interrupts have to come in the middle

  // gp: the case, tp: its variables
  .equ V_SP, 0                   // the stack pointer afterwards
  .equ V_NUM, 4                  // registers in the list
  .equ V_ADDR, 8                 // address of the instruction
  .equ V_LATER, 12               // value for LEVELS_LATER, or 0
  .equ V_TAKEN, 16               // 1: the interrupt has come
  .equ V_RESTARTS, 20            // interrupts that came before the end of the instruction
  .equ V_FAULT, 24               // word of the stack that user mode may not use, or -1
  .equ V_CAUSE, 28               // of the fault, or -1
  .equ V_KEEP, 32                // the handler may change the stack below this word
  .equ V_SAVE, 36                // the handler's registers
  .equ V_INSTRET, 56             // minstret in the handler
  .equ V_COUNT, 60               // instructions that the case took

  .section .text
  .global _start
  .option norelax                // so that .org in boot.S holds
  .option arch, +c, +zcmp
  .type _start, @function
_start:
  la   t0, trap
  csrw mtvec, t0
  la   tp, vars
  csrw mscratch, tp
  li   t0, -1
  sw   t0, V_FAULT(tp)
  csrwi mie, 8                   // software interrupt

  // 1: every case
  li   a7, 1
  li   gp, 0
1:
  jal  t6, check_case
  addi gp, gp, 1
  li   t0, CASES
  bltu gp, t0, 1b

#ifndef SAIL                     // which can't take an interrupt at the same moment
  // 2: every seventh case, with an interrupt 1 to 30 cycles later: ten different times for each
  li   a7, 2
  li   gp, 0
1:
  li   t1, 3
  remu t0, gp, t1
  slli t0, t0, 4
  addi t0, t0, 1 << 4 | 1        // software interrupt
2:
  sw   t0, V_LATER(tp)
  jal  t6, check_case
  lw   t0, V_LATER(tp)
  addi t0, t0, 3 << 4
  li   t1, 31 << 4
  bltu t0, t1, 2b
  addi gp, gp, 7
  li   t0, CASES
  bltu gp, t0, 1b
  sw   zero, V_LATER(tp)
  lw   t0, V_RESTARTS(tp)        // enough of them came before the end
  li   t1, RESTARTS
  bltu t0, t1, .L_fail
#endif

  // 3: an access fault at each register of the list, for a fifth of the cm.push and cm.pop
  li   a7, 3
  li   gp, PUSH
1:
  li   t0, 0
2:
  sw   t0, V_FAULT(tp)
  jal  t6, check_case
  lw   t0, V_CAUSE(tp)           // it came
  bgez t0, .L_fail
  lw   t0, V_FAULT(tp)
  addi t0, t0, 1
  lw   t1, V_NUM(tp)
  bltu t0, t1, 2b
  addi gp, gp, 5
  li   t0, POPRETZ
  bltu gp, t0, 1b
  li   t0, -1
  sw   t0, V_FAULT(tp)

  // 4: functions that call each other
  li   a7, 4
  la   sp, stack_end
  li   a0, 10
  jal  fib
  li   t0, 55
  bne  a0, t0, .L_fail
  la   t0, stack_end
  bne  sp, t0, .L_fail

  // 5: reserved encodings: each is an illegal instruction
  li   a7, 5
  la   s2, reserved
  la   s3, reserved_end
1:
  la   t0, 2f
  sw   t0, resume, t1
  li   a3, -1
  jr   s2
2:
  li   t0, 2
  bne  a3, t0, .L_fail
  bne  a4, s2, .L_fail
  addi s2, s2, 2
  bltu s2, s3, 1b

  // 6: behind a branch that waits for a slow instruction, in both halves of a word: minstret
  li   a7, 6
  la   sp, stack_end
  .irp n, 0, 1
  .balign 4
  .rept \n
  c.nop
  .endr
  csrr t2, minstret
  div  t0, sp, sp
  beqz t0, .L_fail               // never
  cm.push {ra, s0-s1}, -16
  div  t0, sp, sp
  beqz t0, .L_fail               // never
  cm.pop {ra, s0-s1}, 16
  csrr t4, minstret
  sub  t4, t4, t2
  li   t0, 7
  bne  t4, t0, .L_fail
  .endr

  li   a7, 0
.L_fail:
  li   t0, BENCH
  sw   a7, 0x10(t0)
1:
  j    1b
  .size _start, .-_start

  /**
   * Run one case and compare all registers and the stack with what they should be. Returns to t6;
   * changes all other registers but gp, tp and a7. Goes to .L_fail if something is wrong.
   * @param[in] gp the case
   */
  .balign 4
  .type check_case, @function
check_case:
  // Different values everywhere, and a copy of them
  la   t0, stack
  la   t1, want_stack
  mv   t2, t1                    // want_stack follows stack
  li   t3, 0x01030507
  mul  t4, gp, t3
1:
  .irp n, 0, 4, 8, 12
  add  t4, t4, t3
  sw   t4, \n(t0)
  sw   t4, \n(t1)
  .endr
  addi t0, t0, 16
  addi t1, t1, 16
  bltu t0, t2, 1b
  la   t0, regs
  la   t1, want_regs
  li   t2, REGS
  li   t3, 0x11223345
1:
  add  t4, t4, t3
  sw   t4, 0(t0)
  sw   t4, 0(t1)
  addi t0, t0, 4
  addi t1, t1, 4
  addi t2, t2, -1
  bnez t2, 1b
  la   sp, stack + 4 * SP_WORD
  sw   sp, V_SP(tp)
  li   t0, SP_WORD
  sw   t0, V_KEEP(tp)
  li   t0, MVSA01
  bgeu gp, t0, .L_moves

  // The stack: t0 the list, t1 the number of registers, t2 the bytes
  srli t0, gp, 2
  li   t3, LISTS
  remu t0, t0, t3
  addi t1, t0, 1
  li   t3, LISTS - 1
  bne  t0, t3, 1f
  addi t1, t1, 1                 // the last one has s10 and s11
1:
  sw   t1, V_NUM(tp)
  slli t2, t1, 2
  addi t2, t2, 15                // to a multiple of 16
  andi t2, t2, -16
  andi t3, gp, 3
  slli t3, t3, 4
  add  t2, t2, t3
  la   t3, want_regs             // t3 the register, t4 its place in the model's stack
  la   t4, want_stack + 4 * SP_WORD
  slli t5, t1, 2
  sub  t4, t4, t5
  li   t5, POP
  bgeu gp, t5, .L_pops
  sub  t5, sp, t2
  sw   t5, V_SP(tp)
  li   t5, SP_WORD
  sub  t5, t5, t1
  sw   t5, V_KEEP(tp)
1:
  lw   t5, 0(t3)
  sw   t5, 0(t4)
  addi t3, t3, 4
  addi t4, t4, 4
  addi t1, t1, -1
  bnez t1, 1b
  j    .L_run

.L_pops:
  add  t5, sp, t2
  sw   t5, V_SP(tp)
  add  t4, t4, t2
  li   t5, POPRETZ
  bltu gp, t5, 1f
  la   t5, .L_back               // the return address
  sw   t5, 0(t4)
  sw   t5, -4 * WORDS(t4)        // in the real stack too
  li   t5, POPRET
  bgeu gp, t5, 1f
  sw   zero, want_regs + 4 * 13, t5
1:
  lw   t5, 0(t4)
  sw   t5, 0(t3)
  addi t3, t3, 4
  addi t4, t4, 4
  addi t1, t1, -1
  bnez t1, 1b
  j    .L_run

.L_moves:
  // t1 and t2: places of the two registers
  srli t1, gp, 3
  andi t1, t1, 7
  andi t2, gp, 7
  la   t3, want_regs
  li   t0, MVA01S
  slli t1, t1, 2                 // s0 is the second in the list
  add  t1, t1, t3
  slli t2, t2, 2
  add  t2, t2, t3
  bgeu gp, t0, 1f
  beq  t1, t2, .L_case_done      // reserved
  lw   t4, 4 * 13(t3)
  lw   t5, 4 * 14(t3)
  sw   t4, 4(t1)
  sw   t5, 4(t2)
  j    .L_run
1:
  lw   t4, 4(t1)
  lw   t5, 4(t2)
  sw   t4, 4 * 13(t3)
  sw   t5, 4 * 14(t3)

.L_run:
  // The code of the case is c.nop, the instruction, c.jr t1. Every other one starts after c.nop.
  la   t3, code
  slli t0, gp, 3
  add  t3, t3, t0
  addi t0, t3, 2
  sw   t0, V_ADDR(tp)
  andi t0, gp, 1
  slli t0, t0, 1
  add  t3, t3, t0
  la   t1, .L_back
  li   t0, POPRETZ
  bltu gp, t0, 1f
  li   t0, MVSA01
  bgeu gp, t0, 1f
  la   t1, .L_fail               // these two return by themselves
1:
  // A word of the stack that user mode may not use, and loads and stores as user mode
  li   t0, -1
  sw   t0, V_CAUSE(tp)
  lw   t0, V_FAULT(tp)
  bltz t0, 1f
  sw   zero, V_CAUSE(tp)
  jal  t4, fault_addr
  srli t0, t0, 2
  csrw pmpaddr0, t0
  li   t0, 0x10                  // NA4, nothing allowed
  csrw pmpcfg0, t0
  li   t0, 0x1800
  csrc mstatus, t0               // MPP: user mode
  li   t0, 0x20000
  csrs mstatus, t0               // MPRV
1:
  la   t0, regs
  lw   ra, 0(t0)
  lw   s0, 4(t0)
  lw   s1, 8(t0)
  .irp n, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
  lw   s\n, 4 * (\n + 1)(t0)
  .endr
  lw   a0, 4 * 13(t0)
  lw   a1, 4 * 14(t0)
  li   t5, BENCH
  sw   zero, V_TAKEN(tp)
  lw   t0, V_LATER(tp)
  csrsi mstatus, 8
  beqz t0, 1f
  sw   t0, LEVELS_LATER(t5)
  lw   t0, LEVELS(t5)            // go on when that is done
  and  t0, t0, zero
  add  t3, t3, t0
1:
  csrr t2, minstret
  jr   t3
.L_back:
  csrr t4, minstret
  sub  t4, t4, t2
  sw   t4, V_COUNT(tp)
  la   t0, got_regs
  sw   ra, 0(t0)
  sw   s0, 4(t0)
  sw   s1, 8(t0)
  .irp n, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
  sw   s\n, 4 * (\n + 1)(t0)
  .endr
  sw   a0, 4 * 13(t0)
  sw   a1, 4 * 14(t0)
  li   t0, 0x20000
  csrc mstatus, t0
  lw   t0, V_LATER(tp)
  beqz t0, 2f
1:
  lw   t0, V_TAKEN(tp)
  beqz t0, 1b
2:
  csrci mstatus, 8

  lw   t0, V_SP(tp)
  bne  t0, sp, .L_case_bad
  andi t0, gp, 1                 // csrr, jr, the instruction, and c.nop in every other case
  xori t0, t0, 1
  addi t0, t0, 3
  li   t1, POPRETZ
  bltu gp, t1, 1f
  li   t1, MVSA01
  bltu gp, t1, 2f
1:
  addi t0, t0, 1                 // c.jr t1
2:
  lw   t1, V_COUNT(tp)
  bne  t0, t1, .L_case_bad
  la   t0, got_regs
  la   t1, want_regs
  li   t2, REGS
1:
  lw   t3, 0(t0)
  lw   t4, 0(t1)
  bne  t3, t4, .L_case_bad
  addi t0, t0, 4
  addi t1, t1, 4
  addi t2, t2, -1
  bnez t2, 1b
  la   t0, stack
  la   t1, want_stack
  mv   t2, t1
1:
  .irp n, 0, 4, 8, 12
  lw   t3, \n(t0)
  lw   t4, \n(t1)
  bne  t3, t4, .L_case_bad
  .endr
  addi t0, t0, 16
  addi t1, t1, 16
  bltu t0, t2, 1b
.L_case_done:
  jr   t6
.L_case_bad:
  j    .L_fail
  .size check_case, .-check_case

  /**
   * Address of the register that V_FAULT chooses, in cm.push's or cm.pop's place on the stack.
   * Returns to t4.
   * @param[out] t0 the address. Clobbers t2.
   */
  .balign 4
  .type fault_addr, @function
fault_addr:
  lw   t0, V_FAULT(tp)
  lw   t2, V_NUM(tp)
  sub  t0, t0, t2
  slli t0, t0, 2
  li   t2, POP
  bltu gp, t2, 1f
  lw   t2, V_SP(tp)
  add  t0, t0, t2
  jr   t4
1:
  la   t2, stack + 4 * SP_WORD
  add  t0, t0, t2
  jr   t4
  .size fault_addr, .-fault_addr

  /**
   * Trap handler. If the instruction of the case has to start again, the stack pointer must not
   * have changed.
   * - Interrupt: a0 and a1 must not have changed, and for the moves s0 to s7 neither: they are
   *   atomic, and so is the last part of cm.popretz. Then use the stack below the stack pointer,
   *   as a handler may.
   * - Access fault: check it, allow the access, and try again.
   * - Any other: go on at resume.
   * minstret is afterwards as if the handler hadn't run.
   * @param[out] a3 mcause, a4 mepc, only for the others
   */
  .balign MTVEC_ALIGN
  .type trap, @function
trap:
  .option push
  .option norvc
  .rept 12                       // if mtvec is always vectored: 4 bytes for each cause
  j    1f
  .endr
  .option pop
1:
  csrrw t0, mscratch, t0         // t0: vars
  sw   t1, V_SAVE + 4(t0)
  csrr t1, minstret
  addi t1, t1, -3 - 7            // three instructions before, and seven to come after csrw
  sw   t1, V_INSTRET(t0)
  sw   t2, V_SAVE + 8(t0)
  sw   t3, V_SAVE + 12(t0)
  sw   t4, V_SAVE + 16(t0)
  csrr t1, mscratch
  sw   t1, V_SAVE(t0)
  csrr t1, mcause
  bgez t1, .L_exception
  li   t1, BENCH
  sw   zero, LEVELS(t1)
  lw   zero, LEVELS(t1)
  li   t1, 1
  sw   t1, V_TAKEN(t0)
  csrr t1, mepc
  lw   t2, V_ADDR(t0)
  bne  t1, t2, .L_trap_done
  la   t1, stack + 4 * SP_WORD
  bne  t1, sp, .L_trap_bad
  la   t1, regs
  lw   t2, 4 * 13(t1)
  bne  t2, a0, .L_trap_bad
  lw   t2, 4 * 14(t1)
  bne  t2, a1, .L_trap_bad
  li   t2, MVSA01
  bltu gp, t2, 1f
  .irp n, 0, 1, 2, 3, 4, 5, 6, 7
  lw   t2, 4 * (\n + 1)(t1)
  bne  t2, s\n, .L_trap_bad
  .endr
1:
  lw   t1, V_RESTARTS(t0)
  addi t1, t1, 1
  sw   t1, V_RESTARTS(t0)
  li   t1, SP_WORD - 13
1:
  la   t2, stack
  slli t3, t1, 2
  add  t2, t2, t3
  li   t4, 0xdeadbeef
  sw   t4, 0(t2)
  lw   t3, V_KEEP(t0)
  bgeu t1, t3, 2f
  sw   t4, 4 * WORDS(t2)         // in want_stack
2:
  addi t1, t1, 1
  li   t3, SP_WORD
  bltu t1, t3, 1b
  j    .L_trap_done

.L_exception:
  lw   t2, V_CAUSE(t0)
  bnez t2, .L_other              // no access fault expected
  li   t2, 7                     // store access fault
  li   t3, POP
  bltu gp, t3, 1f
  li   t2, 5                     // load access fault
1:
  bne  t1, t2, .L_trap_bad
  csrr t1, mepc
  lw   t2, V_ADDR(t0)
  bne  t1, t2, .L_trap_bad
  la   t1, stack + 4 * SP_WORD
  bne  t1, sp, .L_trap_bad
  mv   t3, t0
  jal  t4, fault_addr
  csrr t1, mtval
  bne  t1, t0, .L_trap_bad
  mv   t0, t3
  li   t1, -1
  sw   t1, V_CAUSE(t0)
  csrw pmpcfg0, zero
  j    .L_trap_done

.L_other:
  csrr a3, mcause
  csrr a4, mepc
  lw   t1, resume
  beqz t1, .L_trap_bad           // no exception expected
  csrw mepc, t1
.L_trap_done:
  lw   t1, V_INSTRET(t0)
  csrw minstret, t1
  lw   t1, V_SAVE + 4(t0)
  lw   t2, V_SAVE + 8(t0)
  lw   t3, V_SAVE + 12(t0)
  lw   t4, V_SAVE + 16(t0)
  csrw mscratch, t0
  lw   t0, V_SAVE(t0)
  mret
.L_trap_bad:
  li   t0, BENCH
  sw   a7, 0x10(t0)
1:
  j    1b
  .size trap, .-trap

  /**
   * Fibonacci numbers, the slow way.
   * @param[in] a0 which
   * @param[out] a0 the number. Clobbers t0.
   */
  .balign 4
  .type fib, @function
fib:
  li   t0, 2
  bltu a0, t0, 1f
  cm.push {ra, s0-s1}, -32
  mv   s0, a0
  addi a0, a0, -1
  jal  fib
  mv   s1, a0
  addi a0, s0, -2
  jal  fib
  add  a0, a0, s1
  cm.popret {ra, s0-s1}, 32
  j    .L_fail
1:
  ret
  .size fib, .-fib

  // c.nop, the instruction, c.jr t1, for each case
  .balign 8
code:
  .macro stub insn
  .2byte 0x0001, \insn, 0x8302, 0x0001
  .endm
  .irp op, 0xb8, 0xba, 0xbc, 0xbe // cm.push, cm.pop, cm.popretz, cm.popret
  .set i, 0
  .rept LISTS * 4
  stub \op << 8 | (i + 16) << 2 | 2
  .set i, i + 1
  .endr
  .endr
  .irp op, 0xac22, 0xac62        // cm.mvsa01, cm.mva01s
  .set i, 0
  .rept 64
  stub \op | (i >> 3) << 7 | (i & 7) << 2
  .set i, i + 1
  .endr
  .endr

  // Everything else in this quarter of the 16-bit codes: 101 in bits 15:13, 10 in bits 1:0
  .balign 4
reserved:
  .set i, 0
  .rept 1 << 11
  .set ok, 0
  .if (i >> 9) == 3 && ((i >> 6) & 1) == 0 && ((i >> 2) & 15) >= 4
  .set ok, 1                     // push and pop
  .endif
  .if (i >> 8) == 3 && ((i >> 3) & 3) == 3
  .set ok, 1                     // cm.mva01s
  .endif
  .if (i >> 8) == 3 && ((i >> 3) & 3) == 1 && ((i >> 5) & 7) != (i & 7)
  .set ok, 1                     // cm.mvsa01
  .endif
  .if !ok
  .2byte 0xa002 | i << 2
  .endif
  .set i, i + 1
  .endr
reserved_end:

  .balign 4
resume:
  .4byte 0
vars:
  .zero 64
regs:                            // what the registers are before
  .zero 4 * REGS
want_regs:                       // what they should be afterwards
  .zero 4 * REGS
got_regs:                        // what they are
  .zero 4 * REGS
stack:
  .zero 4 * WORDS
want_stack:                      // must follow stack
  .zero 4 * WORDS
  .zero 1024
stack_end:

#include "boot.S"
