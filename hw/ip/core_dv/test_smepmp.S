// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Program for the cores' unit tests: Smepmp, and the PMP after a reset. bench.S is the core's own.
// The bench runs it twice, with a reset in between, because MML can't be cleared again. Exit code 0
// is a pass, 0x100 asks for the reset, any other is the number of the step (a7), and from step 20
// on also the rule and the access.

#include "bench.S"

  .equ MML, 1
  .equ MMWP, 2
  .equ RLB, 4
  .equ MSTATUS_MPP, 0x1800
  .equ MSTATUS_MPRV, 0x20000
  .equ PAGE_BYTES, 0x800
  // What the tables below have for each rule
  .equ M_R, 0x01
  .equ M_W, 0x02
  .equ M_X, 0x04
  .equ U_R, 0x08
  .equ U_W, 0x10
  .equ U_X, 0x20
  // The modes that the table is tried in; the last one only changes loads and stores
  .equ MODE_M, 0
  .equ MODE_U, 1
  .equ MODE_MPRV, 2
  .equ MODE_END, 3

  .section .text
  .global _start
  .option norvc
  .option norelax                // so that .org below holds
  .type _start, @function
_start:
  // Entry 0 is the rule under test, entry 1 is for this program, entry 15 for the peripherals.
  la   t0, trap
  csrw mtvec, t0
  li   s8, BENCH
  la   t0, target
  srli t0, t0, 2
  addi t0, t0, 1                 // NAPOT, 16 bytes
  csrw pmpaddr0, t0
  lw   s7, BENCH_RUN(s8)
  bnez s7, .L_mml

  // 10: with RLB, a locked entry can be changed and unlocked.
  li   a7, 10
  li   t0, 0x1f99
  csrw pmpcfg0, t0
  li   t0, 0x1f9b
  csrw pmpcfg0, t0
  csrr t1, pmpcfg0
  bne  t0, t1, .L_fail
  li   t0, 0x1f00
  csrw pmpcfg0, t0
  csrr t1, pmpcfg0
  bne  t0, t1, .L_fail

  // 20: all 16 rules, without MML. W without R isn't a rule then: W reads 0.
  li   a7, 20
  li   s9, 0x1f00                // entry 1: RWX, not locked
  la   s1, perms_no_mml
  jal  try_rules

  // 17: with RLB, a locked entry's address can be changed, and for TOR the one below it.
  li   a7, 17
  li   t0, 0x8b001f00            // entry 3: TOR, locked, so pmpaddr2 is too
  csrw pmpcfg0, t0
  li   t0, 0x2aaa                // the same for both: the entry matches nothing
  csrw pmpaddr2, t0
  csrw pmpaddr3, t0
  csrr t1, pmpaddr2
  bne  t1, t0, .L_fail
  csrr t1, pmpaddr3
  bne  t1, t0, .L_fail

  // 11: without RLB, a locked entry stays, and its address. The others can change.
  li   a7, 11
  csrw mseccfg, zero
  csrr t0, mseccfg
  li   t1, MMWP                  // sticky
  bne  t0, t1, .L_fail
  li   t0, 0x00001f18
  csrw pmpcfg0, t0
  csrr t0, pmpcfg0
  li   t1, 0x8b001f18
  bne  t0, t1, .L_fail
  csrr s2, pmpaddr2
  csrr s3, pmpaddr3
  li   t0, 0x5555
  csrw pmpaddr2, t0
  csrw pmpaddr3, t0
  csrw pmpaddr4, t0
  csrr t1, pmpaddr2
  bne  t1, s2, .L_fail
  csrr t1, pmpaddr3
  bne  t1, s3, .L_fail
  csrr t1, pmpaddr4
  bne  t1, t0, .L_fail

  // 12: RLB can't come back while an entry is locked.
  li   a7, 12
  li   t0, RLB
  csrw mseccfg, t0
  csrr t0, mseccfg
  li   t1, MMWP
  bne  t0, t1, .L_fail

  // 13: MMWP: machine mode can't reach what no entry matches.
  li   a7, 13
  li   a0, OTHER_MEM
  li   s2, MODE_M
  la   a2, do_load
  jal  try_access
  li   t0, 5
  bne  a3, t0, .L_fail
  bne  a5, a0, .L_fail
  li   a7, 0x100
  j    .L_fail

  // The second run
.L_mml:
  // 21: all 16 rules with MML. This program's rule is code for both modes, which machine mode
  //     reads.
  li   a7, 21
  li   t0, 0x9e00
  csrw pmpcfg0, t0
  li   t0, MML | RLB
  csrw mseccfg, t0
  csrr t0, mseccfg
  li   t1, MML | MMWP | RLB
  bne  t0, t1, .L_fail
  li   s9, 0x9e00
  la   s1, perms_mml
  jal  try_rules

  // 14: MML and MMWP are sticky. RLB is 1 while it can be, although entries are locked.
  li   a7, 14
  csrw mseccfg, zero
  csrr t0, mseccfg
  li   t1, MML | MMWP
  bne  t0, t1, .L_fail

  // 15: with MML and without RLB, a new locked rule can't let machine mode execute. Each of the 8
  //     goes into an entry of its own, 4 to 11: it is taken, or nothing changes.
  li   a7, 15
  li   s2, 0
.L_new_rule:
  andi t0, s2, 3
  slli t0, t0, 3
  ori  t1, s2, 0x80
  sll  t1, t1, t0
  li   t2, 4
  bgeu s2, t2, 1f
  csrw pmpcfg1, t1
  csrr t1, pmpcfg1
  j    2f
1:
  csrw pmpcfg2, t1
  csrr t1, pmpcfg2
2:
  srl  t1, t1, t0
  andi t1, t1, 0xff
  li   t2, 0x74                  // the rules with X but not R and W, and W without R
  srl  t2, t2, s2
  andi t2, t2, 1
  addi t2, t2, -1                // refused: 0, else all bits
  ori  t3, s2, 0x80
  and  t2, t2, t3
  bne  t1, t2, .L_fail
  addi s2, s2, 1
  li   t0, 8
  bltu s2, t0, .L_new_rule

  // 16: without L they are all taken, also when the same write has a refused one next to it.
  li   a7, 16
  li   s2, 0
1:
  li   t0, 0x8400                // entry 13: locked, X
  or   t0, t0, s2
  csrw pmpcfg3, t0
  csrr t1, pmpcfg3
  li   t0, 0x9b000000            // entry 15 is locked
  or   t0, t0, s2
  bne  t0, t1, .L_fail
  addi s2, s2, 1
  li   t0, 8
  bltu s2, t0, 1b

  li   a7, 0
.L_fail:
  sw   a7, 0x10(s8)
1:
  j    1b
  .size _start, .-_start

  /**
   * Try all 16 rules on the target, in each mode, with each access.
   * @param[in] a7 step, s1 the table of what each rule allows, s9 pmpcfg0 without entry 0
   */
  .balign 4
  .type try_rules, @function
try_rules:
  mv   s11, ra
  mv   s7, a7
  li   s3, 0
.L_rule:
#ifdef SAIL                      // W without R isn't a rule without MML: Sail then clears X too
  csrr t0, mseccfg
  andi t0, t0, MML
  bnez t0, 1f
  andi t0, s3, 3
  li   t1, 2
  beq  t0, t1, .L_next_rule
1:
#endif
  andi t0, s3, 7
  andi t1, s3, 8
  slli t1, t1, 4                 // L
  or   t0, t0, t1
  ori  t0, t0, 0x18              // NAPOT
  or   t0, t0, s9
  csrw pmpcfg0, t0
  csrr t1, pmpcfg0
  xor  t1, t0, t1
  andi t1, t1, ~2                // W is checked with the accesses
  bnez t1, .L_fail
  add  t0, s1, s3
  lbu  s5, 0(t0)
  li   s2, MODE_M
.L_mode:
  li   s4, 0
.L_access:
  slli a7, s3, 8
  or   a7, a7, s7
  slli t0, s2, 12
  or   a7, a7, t0
  slli t0, s4, 16
  or   a7, a7, t0
  la   a0, target
  slli t0, s4, 2
  la   a2, accesses
  add  a2, a2, t0
  lw   a2, 0(a2)
  jal  try_access
  // Which column of the table: user mode's for loads and stores with MPRV too.
  mv   t0, s4
  beqz s2, 1f
  li   t1, MODE_U
  beq  s2, t1, 2f
  li   t1, 2
  beq  s4, t1, 1f
2:
  addi t0, t0, 3
1:
  srl  t0, s5, t0
  andi t0, t0, 1
  bnez t0, 3f
  la   t0, causes                // not allowed: the access's exception, at the target
  add  t0, t0, s4
  lbu  t0, 0(t0)
  bne  a3, t0, .L_fail
  bne  a5, a0, .L_fail
  j    4f
3:                               // allowed: the ECALL after it
  li   t0, 11
  li   t1, MODE_U
  bne  s2, t1, 1f
  li   t0, 8
1:
  bne  a3, t0, .L_fail
4:
  addi s4, s4, 1
  li   t0, 3
  bltu s4, t0, .L_access
  addi s2, s2, 1
  li   t0, MODE_END
  bltu s2, t0, .L_mode
.L_next_rule:
  addi s3, s3, 1
  li   t0, 16
  bltu s3, t0, .L_rule
  mv   a7, s7
  jr   s11
  .size try_rules, .-try_rules

  /**
   * Do one access.
   * @param[in] a0 where, a2 which: do_load, do_store or do_execute, s2 the mode
   * @param[out] a3 mcause, a5 mtval
   */
  .balign 4
  .type try_access, @function
try_access:
  mv   s6, ra
  la   s10, 1f
  li   a1, 0x00008067            // what the target has: RET
  beqz s2, 2f
  li   t0, MSTATUS_MPP
  csrc mstatus, t0
  li   t0, MODE_U
  bne  s2, t0, 3f
  csrw mepc, a2
  mret
3:
  li   t0, MSTATUS_MPRV
  csrs mstatus, t0
2:
  jr   a2
1:
  jr   s6
  .size try_access, .-try_access

  .balign 4
do_load:
  lw   t0, 0(a0)
  ecall
do_store:
  sw   a1, 0(a0)
  nop
  nop
  nop
  ecall
do_execute:
  jalr a0
  ecall

  /**
   * Trap handler: go on at s10, in machine mode.
   */
  .balign MTVEC_ALIGN
  .type trap, @function
trap:
  csrr a3, mcause
  csrr a5, mtval
  li   t5, MSTATUS_MPRV
  csrc mstatus, t5
  li   t5, MSTATUS_MPP
  csrs mstatus, t5
  csrw mepc, s10
  mret
  .size trap, .-trap

  .balign 16
target:
  ret
  .4byte 0, 0, 0

accesses:
  .4byte do_load, do_store, do_execute
causes:
  .byte 5, 7, 1

  // What each rule allows, in the order of the bits L, X, W, R: first without MML, then with it
  // (the table in the Smepmp specification).
perms_no_mml:
  .equ M_ALL, M_R | M_W | M_X
  .byte M_ALL
  .byte M_ALL | U_R
  .byte M_ALL
  .byte M_ALL | U_R | U_W
  .byte M_ALL | U_X
  .byte M_ALL | U_R | U_X
  .byte M_ALL | U_X
  .byte M_ALL | U_R | U_W | U_X
  .byte 0
  .byte M_R | U_R
  .byte 0
  .byte M_R | M_W | U_R | U_W
  .byte M_X | U_X
  .byte M_R | M_X | U_R | U_X
  .byte M_X | U_X
  .byte M_ALL | U_R | U_W | U_X
perms_mml:
  .byte 0
  .byte U_R
  .byte M_R | M_W | U_R
  .byte U_R | U_W
  .byte U_X
  .byte U_R | U_X
  .byte M_R | M_W | U_R | U_W
  .byte U_R | U_W | U_X
  .byte 0
  .byte M_R
  .byte M_X | U_X
  .byte M_R | M_W
  .byte M_X
  .byte M_R | M_X
  .byte M_R | M_X | U_X
  .byte M_R | U_R

  .org 0x8080
  /**
   * The core's first instruction, 0x8080 bytes into its memory. After a reset the PMP allows only
   * this page and the peripherals.
   */
  .balign 4
  .global boot
  .type boot, @function
boot:
#ifdef SAIL                      // without rules after a reset
  csrwi mseccfg, RLB             // not possible after a locked rule
  li   t0, (BOOT_PAGE + PAGE_BYTES / 2 - 1) / 4
  csrw pmpaddr2, t0
  li   t0, MMIO_BASE / 4
  csrw pmpaddr10, t0
  li   t0, (MMIO_BASE + MMIO_BYTES) / 4
  csrw pmpaddr11, t0
  li   t0, 0x009d0000
  csrw pmpcfg0, t0
  li   t0, 0x8b000000
  csrw pmpcfg2, t0
  li   t0, RLB | MMWP
  csrw mseccfg, t0
#endif
  // 1: the registers
  li   s8, BENCH
  li   a7, 1
  csrr t0, pmpcfg0
  li   t1, 0x009d0000
  bne  t0, t1, .L_boot_fail
  csrr t0, pmpcfg1
  bnez t0, .L_boot_fail
  csrr t0, pmpcfg2
  li   t1, 0x8b000000
  bne  t0, t1, .L_boot_fail
  csrr t0, pmpcfg3
  bnez t0, .L_boot_fail
  csrr t0, pmpaddr0
  bnez t0, .L_boot_fail
  csrr t0, pmpaddr2
  li   t1, (BOOT_PAGE + PAGE_BYTES / 2 - 1) / 4
  bne  t0, t1, .L_boot_fail
  csrr t0, pmpaddr10
  li   t1, MMIO_BASE / 4
  bne  t0, t1, .L_boot_fail
  csrr t0, pmpaddr11
  li   t1, (MMIO_BASE + MMIO_BYTES) / 4
  bne  t0, t1, .L_boot_fail
  csrr t0, mseccfg
  li   t1, RLB | MMWP
  bne  t0, t1, .L_boot_fail
  csrr t0, mseccfgh
  bnez t0, .L_boot_fail

  // 2: a load from outside the page, and a store to it
  la   t0, boot_trap
  csrw mtvec, t0
  li   a7, 2
  li   a0, MEM
  la   s10, 1f
  lw   t0, 0(a0)
  j    .L_boot_fail
1:
  li   t0, 5
  bne  a3, t0, .L_boot_fail
  bne  a5, a0, .L_boot_fail
  la   a0, boot_page_end - 4
  la   s10, 1f
  sw   zero, 0(a0)
  nop
  nop
  nop
  j    .L_boot_fail
1:
  li   t0, 7
  bne  a3, t0, .L_boot_fail
  bne  a5, a0, .L_boot_fail

  // 3: run over the end of the page
  li   a7, 3
  la   s10, 1f
  la   a0, boot_page_end
  j    boot_page_end - 4
1:
  li   t0, 1
  bne  a3, t0, .L_boot_fail
  bne  a5, a0, .L_boot_fail

  // Rules for the program and the peripherals, then leave the page, which loses its rule there.
  li   t0, (MEM + MEM_BYTES / 2 - 1) / 4
  csrw pmpaddr1, t0
  li   t0, 0x1f00
  csrs pmpcfg0, t0
  li   t0, (MMIO_BASE + MMIO_BYTES / 2 - 1) / 4
  csrw pmpaddr15, t0
  li   t0, 0x9b000000            // NAPOT, RW, locked
  csrw pmpcfg3, t0
  csrw pmpcfg2, zero
  lui  t0, %hi(_start)
  jr   %lo(_start)(t0)
.L_boot_fail:
  sw   a7, 0x10(s8)
1:
  j    1b
  .balign MTVEC_ALIGN
boot_trap:
  csrr a3, mcause
  csrr a5, mtval
  csrw mepc, s10
  mret
  .size boot, .-boot

  .org 0x87fc
  nop
boot_page_end:
  nop
  nop
