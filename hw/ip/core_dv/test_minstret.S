// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Program for the cores' unit tests: minstret counts each instruction once, also with branches that
// go either way, exceptions, loads and stores that fail with other instructions behind them, and
// interrupts. bench.S is the core's own. Exit code 0 is a pass, else the number of the step (a7).

#include "bench.S"

  .equ LEVELS, 0x20              // interrupt levels {external, timer, software}
  .equ LEVELS_LATER, 0x24        // the same, after bits 31:4 cycles
  .equ NO_DEVICE, BENCH + 0x100000 // an access gets a bus error
  .equ TRAP_COUNT, 7             // instructions in the trap handler, for each kind of trap

  // s0: minstret at the start of the instructions to count, s11: BENCH, t3 and t4: trap handler

  .macro count_start
  csrr s0, minstret
  .endm

  // Go to .L_fail if the instructions since count_start are not as many as the value or register.
  .macro count_end number
  csrr t0, minstret
  sub  t0, t0, s0
  li   t1, \number + 1           // with one of the reads
  beq  t0, t1, .L_ok\@
  j    .L_fail
.L_ok\@:
  .endm

  .macro count_end_reg number
  csrr t0, minstret
  sub  t0, t0, s0
  addi t1, \number, 1
  beq  t0, t1, .L_ok\@
  j    .L_fail
.L_ok\@:
  .endm

  .section .text
  .global _start
  .option norelax                // so that .org in boot.S holds
  .type _start, @function
_start:
  la   t0, trap
  csrw mtvec, t0
  li   s11, BENCH
  lw   zero, LEVELS(s11)         // the bench wants an early use of the data port
  lw   zero, LEVELS(s11)         // the bench wants an early use of the data port

  // 1: written values, and the carry into the upper half
  li   a7, 1
  li   t0, 0x12345678
  li   t1, 0x9abcdef0
  csrw minstreth, t0
  csrw minstret, t1
  csrr t2, minstret
  csrr t4, minstreth
  bne  t2, t1, .L_fail
  bne  t4, t0, .L_fail
  csrwi minstreth, 5
  csrwi minstret, 0
  csrr t0, minstret
  bnez t0, .L_fail
  li   t0, -3
  csrw minstret, t0
  nop
  nop
  nop
  nop
  csrr t0, minstret
  csrr t1, minstreth
  li   t2, 1
  bne  t0, t2, .L_fail
  li   t2, 6
  bne  t1, t2, .L_fail

  // a write of one half, right after an instruction that counts
  csrwi minstret, 0
  nop
  csrwi minstreth, 5
  csrr t0, minstret
  li   t1, 1
  bne  t0, t1, .L_fail
  li   t0, -1
  csrwi minstreth, 5
  csrw minstret, t0
  nop                            // carries into the upper half
  csrwi minstret, 0
  csrr t1, minstreth
  li   t2, 6
  bne  t1, t2, .L_fail

  // a write to mcountinhibit takes effect after its instruction, which still counts or doesn't
#ifndef INSTRET_STOPS_AT_ONCE
  csrwi minstret, 0
  csrwi mcountinhibit, 4         // counts
  csrr t0, minstret
  li   t1, 1
  bne  t0, t1, .L_fail
  csrwi mcountinhibit, 0         // doesn't
  csrr t0, minstret
  bne  t0, t1, .L_fail
#endif

  // the carry comes from instructions that wait for a slow one
  csrwi minstreth, 5
  li   t0, -3
  csrw minstret, t0
  div  t1, t0, t0
  nop
  nop
  nop
  csrr t1, minstreth
  li   t2, 6
  bne  t1, t2, .L_fail

  // 2: mcountinhibit stops it from the next instruction on, and starts it again
  li   a7, 2
  .irp n, 0, 1, 2, 3, 4, 5
  .balign 8
  count_start
  .rept \n
  addi t0, t0, 1
  .endr
  csrwi mcountinhibit, 4         // counts itself or not, but always the same
  .rept \n
  addi t0, t0, 1
  .endr
  csrr s1, minstret
  csrwi mcountinhibit, 0
  .rept \n
  addi t0, t0, 1
  .endr
  csrr t0, minstret
  sub  t0, t0, s1
  sub  s1, s1, s0
  .if \n == 0
  mv   s2, s1
  mv   s3, t0
  li   t1, 2
  bgtu s1, t1, .L_fail
  bgeu t0, t1, .L_fail
  .endif
  addi t0, t0, -\n
  addi s1, s1, -\n
  bne  s1, s2, .L_fail
  bne  t0, s3, .L_fail
  .endr
  csrwi mcountinhibit, 4
  csrr s0, minstret
  nop
  nop
  j    1f
1:
  csrr t0, minstret
  bne  t0, s0, .L_fail
  csrwi mcountinhibit, 0

  // 3: up to 11 instructions that can go in pairs, from each half of a fetch word
  li   a7, 3
  .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
  .balign 8
  count_start
  .rept \n
  addi t0, t0, 1
  .endr
  count_end \n
  .balign 8
  nop
  count_start
  .rept \n
  addi t0, t0, 1
  .endr
  count_end \n
  .endr

  // 4: instructions that the core runs in other ways
  li   a7, 4
  la   s2, buffer
  li   s3, 12345
  count_start
  lw   t0, 0(s2)
  add  t0, t0, s3
  sw   t0, 4(s2)
  mul  t1, t0, s3
  div  t1, t0, s3
  add  t1, t1, t0
  fence
  fence.i
  csrr t0, mscratch
  csrw mscratch, t0
  csrsi mie, 8
  csrci mie, 8
  lbu  t0, 1(s2)
  count_end 13

  // 5: branches and calls. The program counts by itself, in s4. The bits of a pseudo-random number
  // decide where it goes, so many branches are predicted wrongly.
  li   a7, 5
  li   s1, 0xace1
  li   s5, 400
  li   s4, 0
  count_start
.L_round:
  addi s4, s4, 6                 // to the first branch, and the two at the end of the round
  andi t0, s1, 1
  srli s1, s1, 1
  beqz t0, 1f
  li   t1, 0xb400
  xor  s1, s1, t1
  addi s4, s4, 4
1:
  addi s4, s4, 3
  andi t1, s1, 2
  beqz t1, 2f
  addi s4, s4, 3
  jal  callee                    // three more
  j    3f
2:
  addi s4, s4, 3
  lw   t1, 0(s2)
  bnez t1, 3f                    // never
3:
  addi s5, s5, -1
  bnez s5, .L_round
  count_end_reg s4

  // 6: an exception isn't counted, but what its handler does is
  li   a7, 6
  count_start
  nop
  ecall
  nop
  nop
  .4byte 0                       // illegal
  nop
  ebreak
  nop
  csrr t0, 0x123                 // no such register
  count_end (5+4*TRAP_COUNT)

#ifndef SAIL                     // which can't take the interrupt at the same moment
  // 7: an interrupt 1 to 40 cycles later, among instructions of all kinds
  li   a7, 7
  csrwi mie, 8                   // software interrupt
  li   s5, 1
1:
  li   t4, 0
  slli s6, s5, 4
  ori  s6, s6, 1
  sw   s6, LEVELS_LATER(s11)
  lw   zero, LEVELS(s11)         // go on when that is done
  count_start
  csrsi mstatus, 8
  .rept 30
  lw   t0, 0(s2)
  addi t1, t0, 1
  beq  t1, t0, 1b                // never
  j    2f
  nop
2:
  mul  t0, t0, t1
  sw   zero, 0(s2)
  .endr
  csrci mstatus, 8
  beqz t4, .L_fail
  count_end (30*6+3+TRAP_COUNT)
  addi s5, s5, 1
  li   t0, 40
  bleu s5, t0, 1b
  // WFI with an interrupt that has come but isn't taken
  li   t0, 1
  sw   t0, LEVELS(s11)
  lw   zero, LEVELS(s11)
  count_start
  nop
  wfi
  nop
  count_end 3
  sw   zero, LEVELS(s11)
  lw   zero, LEVELS(s11)
  csrwi mie, 0
#endif

  // 8: a load or store that fails. The core may have started what comes behind it, but that is
  // counted only when it runs again. One word of the buffer is closed to machine mode too.
  li   a7, 8
  la   t0, buffer + 8
  srli t0, t0, 2
  csrw pmpaddr0, t0
  li   t0, 0x90                  // L, NA4, nothing allowed
  csrw pmpcfg0, t0
  .irp n, 0, 1, 2, 3, 4
  count_start
  .rept \n
  addi t2, t2, 1
  .endr
  lw   t0, 8(s2)                 // fails
  nop
  j    1f
  nop
1:
  bnez zero, .L_fail
  addi t2, t2, 1
  addi t2, t2, 1
  lw   t0, 0(s2)
  count_end (\n+6+TRAP_COUNT)
  count_start
  .rept \n
  addi t2, t2, 1
  .endr
  lw   t0, 0(s2)
  sw   t0, 8(s2)                 // fails
  sw   t0, 8(s2)                 // fails
  j    1f
  nop
1:
  mul  t2, t2, t2
  lw   t0, 8(s2)                 // fails
  addi t2, t2, 1
  count_end (\n+4+3*TRAP_COUNT)
  // Behind a branch, in the same fetch word and not, and two loads that fail. Four times, so that
  // the core learns where the branch goes.
  li   s5, 4
  .balign 8
3:
  count_start
  .rept \n
  addi t2, t2, 1
  .endr
  beqz s2, 2f                    // never
  lw   t0, 8(s2)                 // fails
  lw   t0, 8(s2)                 // fails
2:
  addi t2, t2, 1
  count_end (\n+2+2*TRAP_COUNT)
  addi s5, s5, -1
  bnez s5, 3b
  .endr

  // 9: branches that aren't taken, more and more of them, among instructions that wait for a slow
  // one, so that many of them are done together
  li   a7, 9
  li   s3, 12345
  .irp n, 1, 2, 3, 4, 7, 8, 13, 14, 15, 16, 20
  .balign 8
  count_start
  div  t0, s3, s2
  .rept \n
  bnez zero, .L_fail
  .endr
  addi t1, t1, 1
  bnez zero, .L_fail
  addi t2, t2, 1
  mul  t0, t0, s3
  .rept \n
  bnez zero, .L_fail
  addi t1, t1, 1
  .endr
  count_end (3*\n+5)
  .endr

  // 10: a load that gets a bus error, with only branches behind it
  li   a7, 10
  li   s6, NO_DEVICE
  .irp n, 0, 1, 2, 3
  .balign 8
  count_start
  .rept \n
  addi t2, t2, 1
  .endr
  lw   t0, 0(s6)                 // fails
  .rept 6
  bnez zero, .L_fail
  .endr
  count_end (\n+6+TRAP_COUNT)
  .endr

  li   a7, 0
.L_fail:
  sw   a7, 0x10(s11)
1:
  j    1b
  .size _start, .-_start

  /**
   * Three instructions with the return. Clobbers t0.
   */
  .balign 4
  .type callee, @function
callee:
  addi t0, t0, 1
  addi s4, s4, 3
  ret
  .size callee, .-callee

  /**
   * Trap handler, TRAP_COUNT instructions: turns off an interrupt, and sets t4; goes on after the
   * instruction of an exception. Clobbers t3.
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
  csrr t3, mcause
  bltz t3, 1f
  csrr t3, mepc
  addi t3, t3, 4
  csrw mepc, t3
  mret
1:
  sw   zero, LEVELS(s11)
  lw   zero, LEVELS(s11)
  addi t4, t4, 1
  mret
  .size trap, .-trap

  .balign 4
buffer:
  .4byte 0, 0, 0, 0

#include "boot.S"
