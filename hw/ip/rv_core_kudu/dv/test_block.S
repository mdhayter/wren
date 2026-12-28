// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Self-checking test of rv_core_kudu, in rv_core_kudu_tb (memory map there). Exit code 0 = pass,
// otherwise the failing check.
  .equ BENCH, 0x83800200         // +0x10 exit code, +0x20 levels, +0x30.. alert counts
  .equ CFG,   0x411f0000         // the block's registers
  .equ SLOW,  0xa0000000
  .section .text
  .global _start
  .option norvc
  j trap                         // 0x80000000: direct-mode trap entry
  .org 0x80
  .type _start, @function
_start:
  la   t0, trap
  csrw mtvec, t0
  li   s8, BENCH
  li   s9, CFG
  li   s11, 0                    // interrupts taken
  li   s6, 0                     // expected exception, 0: none
  li   sp, 0x80020000

  // 1: hart_id and FPGA_INFO
  li   a7, 1
  csrr t0, mhartid
  li   t1, 5
  bne  t0, t1, .L_fail
  lw   t0, 0x14(s9)
  li   t1, 0xcafe1234
  bne  t0, t1, .L_fail

  // 2: each interrupt, 20 times: one vector, the right cause
  li   a7, 2
  li   t0, 0x888                 // MEIE, MTIE, MSIE
  csrw mie, t0
  csrsi mstatus, 8
  li   s0, 20
2:
  li   t0, 1
  li   s7, 0x80000003
  jal  one_irq
  li   t0, 2
  li   s7, 0x80000007
  jal  one_irq
  li   t0, 4
  li   s7, 0x8000000b
  jal  one_irq
  addi s0, s0, -1
  bnez s0, 2b
  li   t0, 60
  bne  s11, t0, .L_fail

  // 3: WFI wakes for an enabled interrupt, also with interrupts off in mstatus. It is there
  //    already, so this isn't a sleep.
  li   a7, 3
  csrci mstatus, 8
  li   t0, 2
  sw   t0, 0x20(s8)
1:
  csrr t0, mip                   // through the synchronizer
  beqz t0, 1b
  wfi
  lw   t0, 0x28(s8)
  bnez t0, .L_fail
  sw   zero, 0x20(s8)
  lw   t0, 0x20(s8)
  li   t0, 60
  bne  s11, t0, .L_fail             // no trap

  // 8: sleep. The wake-up comes 1 to 200 cycles after a store to the slow memory and a load from
  //    it, every other time also after a FENCE.I, so that the fetches after the WFI go to the bus.
  li   a7, 8
  li   s0, 1
  li   s1, 200
  li   s2, SLOW
2:
  slli s3, s0, 4
  ori  s3, s3, 2                 // timer interrupt
  andi t0, s0, 1
  beqz t0, 1f
  fence.i
1:
  lw   s4, 0x28(s8)
  sw   s0, 0(s2)
  lw   t1, 0(s2)
  sw   s3, 0x24(s8)
  sw   s0, 4(s2)                 // still on its way at the WFI?
  wfi
  lw   t0, 0x20(s8)              // not before the wake-up
  li   t2, 2
  bne  t0, t2, .L_fail
  sw   zero, 0x20(s8)
  lw   t0, 0x28(s8)              // one sleep at most: not a second one between two fetches
  sub  t0, t0, s4
  bgeu t0, t2, .L_fail
  bne  t1, s0, .L_fail
1:
  csrr t0, mip                   // through the synchronizer
  bnez t0, 1b
  addi s0, s0, 1
  bleu s0, s1, 2b
  li   t0, 60
  bne  s11, t0, .L_fail             // no trap

  // 9: with time enough, it sleeps exactly once; also with interrupts on, and then it takes the
  //    trap
  li   a7, 9
  li   s0, 3
2:
  lw   s1, 0x28(s8)
  li   t0, 0x2004                // external interrupt in 512 cycles
  sw   t0, 0x24(s8)
  wfi
  lw   t0, 0x28(s8)
  sub  t0, t0, s1
  li   t1, 1
  bne  t0, t1, .L_fail
  sw   zero, 0x20(s8)
  lw   t0, 0x20(s8)
  addi s0, s0, -1
  bnez s0, 2b
  csrsi mstatus, 8
  li   s7, 0x8000000b
  li   t0, 0x2004
  sw   t0, 0x24(s8)
  wfi
  li   t0, 61
  bne  s11, t0, .L_fail
  lw   t0, 0x28(s8)
  sub  t0, t0, s1
  li   t1, 2
  bne  t0, t1, .L_fail
  csrci mstatus, 8

  // 4: bus errors: load, store, fetch from an address with no device; the simulation window
  li   a7, 4
  li   s5, 0x90000000
  li   s6, 5
  la   s10, 4f
  lw   t0, 0(s5)
  j    .L_fail
4:
  li   s6, 7
  la   s10, 5f
  sw   t0, 0(s5)
  lw   t0, 0(sp)
  nop
  nop
  j    .L_fail
5:
  li   s6, 1
  la   s10, 6f
  jr   s5
6:
  li   s6, 5
  la   s10, 7f
  lw   t0, 0x80(s9)
  j    .L_fail
7:
  li   s6, 0

  // 5: debug request: halts at DmHaltAddr; an exception there goes to DmExceptionAddr, which
  //    returns with dret; 10 times. On the way it goes through the jump at 0x300, whose next word
  //    can't be fetched, as rv_dm's commands do.
  li   a7, 5
  la   t0, dbg_code
  la   t1, .L_dbg_end
  li   t2, 0x80030800
8:
  lw   t3, 0(t0)
  sw   t3, 0(t2)
  addi t0, t0, 4
  addi t2, t2, 4
  bltu t0, t1, 8b
  li   t2, 0x80030300
  li   t3, 0x5140006f            // j to dbg_back, from 0x300 to 0x814
  sw   t3, 0(t2)
  lw   t3, 0(t2)
  li   s4, 0                     // debug entries
  li   s3, 0                     // jumps at 0x300
  li   s2, 0                     // exceptions in debug mode
  li   s0, 0
9:
  li   t0, 8
  sw   t0, 0x20(s8)
  addi s0, s0, 1
1:
  bne  s4, s0, 1b
  li   t0, 10
  bne  s0, t0, 9b
  bne  s2, t0, .L_fail
  bne  s3, t0, .L_fail
  lw   s1, 0x28(s8)              // and once out of its sleep
  li   t0, 0x2008
  sw   t0, 0x24(s8)
  wfi
  li   t0, 11
  bne  s4, t0, .L_fail
  lw   t0, 0x28(s8)
  sub  t0, t0, s1
  li   t1, 1
  bne  t0, t1, .L_fail

  // 6: code in the slow memory, calling back into the fast one; responses must stay in order.
  //    Cache on and off in turn.
  li   a7, 6
  la   t0, slow_code
  la   t1, .L_slow_end
  li   t2, SLOW
2:
  lw   t3, 0(t0)
  sw   t3, 0(t2)
  addi t0, t0, 4
  addi t2, t2, 4
  bltu t0, t1, 2b
  lw   t3, -4(t2)
  fence.i
  li   s0, 0
  li   s1, 100
  li   a0, 0
  la   a1, back
3:
  andi t0, s0, 1
  sw   t0, 0x10(s9)
  lw   t1, 0x10(s9)
  bne  t0, t1, .L_fail
  li   t0, SLOW
  jalr t0
  addi s0, s0, 1
  bne  s0, s1, 3b
  li   t0, 1100
  bne  a0, t0, .L_fail

  // 7: software alerts and ALERT_TEST; the fatal one last, since it is sent again and again
  li   a7, 7
  li   t0, 6                     // kMultiBitBool4True
  sw   t0, 4(s9)
  jal  settle
  lw   t0, 0x34(s8)
  li   t1, 1
  bne  t0, t1, .L_fail
  lw   t0, 4(s9)                 // cleared itself
  li   t1, 9
  bne  t0, t1, .L_fail
  li   t0, 7
  sw   t0, 0(s9)
  jal  settle
  li   t1, 1
  lw   t0, 0x30(s8)
  bne  t0, t1, .L_fail
  lw   t0, 0x38(s8)
  bne  t0, t1, .L_fail
  lw   t0, 0x34(s8)
  li   t1, 2
  bne  t0, t1, .L_fail
  li   t0, 6
  sw   t0, 8(s9)
  jal  settle
  li   t1, 1
  lw   t0, 0x30(s8)
  bleu t0, t1, .L_fail
  lw   t0, 0xc(s9)               // and no hardware error
  bnez t0, .L_fail

  li   a7, 0
.L_fail:
  sw   a7, 0x10(s8)
1:
  j    1b
  .size _start, .-_start

  /**
   * Raise an interrupt and wait until it has been taken.
   * @param[in] t0 levels to raise.
   * @param[in] s7 the expected cause.
   * Clobbers s3.
   */
  .balign 4
  .type one_irq, @function
one_irq:
  addi s3, s11, 1
  sw   t0, 0x20(s8)
1:
  bne  s11, s3, 1b
  ret
  .size one_irq, .-one_irq

  /**
   * Wait until alerts have arrived at the bench. Clobbers t0.
   */
  .balign 4
  .type settle, @function
settle:
  li   t0, 100
1:
  addi t0, t0, -1
  bnez t0, 1b
  ret
  .size settle, .-settle

  /**
   * Called from slow_code. @param[in,out] a0 goes up by 1.
   */
  .balign 4
  .type back, @function
back:
  addi a0, a0, 1
  ret
  .size back, .-back

  /**
   * Trap handler: the interrupt in s7, or the exception in s6. Any other ends the program with exit
   * code 100 + mcause.
   * @param[in] s6 the expected exception, 0: none.
   * @param[in] s7 the expected interrupt.
   * @param[in] s10 where to go on after the exception.
   * @param[in,out] s11 interrupts taken.
   * Clobbers t5, and a7 if it ends the program.
   */
  .balign 4
  .type trap, @function
trap:
  csrr t5, mcause
  bltz t5, 1f
  beqz s6, 2f
  bne  t5, s6, 2f                // an exception that test 4 expects
  csrw mepc, s10
  mret
2:
  li   a7, 100                   // unexpected: exit code 100 + mcause
  add  a7, a7, t5
  j    .L_fail
1:
  bne  t5, s7, 2b
  sw   zero, 0x20(s8)            // lower the level, wait until it is done
  lw   t5, 0x20(s8)
3:
  csrr t5, mip                   // the timer interrupt has a synchroniser
  bnez t5, 3b
  addi s11, s11, 1
  mret
  .size trap, .-trap

  /**
   * Copied to DmHaltAddr, where the core starts in debug mode. DmExceptionAddr is 8 bytes on.
   * @param[in,out] s2 exceptions, s3 jumps at 0x300, s4 debug entries.
   */
  .balign 4
  .type dbg_code, @function
dbg_code:
  j    .L_dbg_main
  nop
  addi s2, s2, 1                 // DmExceptionAddr, 8 bytes on
  csrr t0, dscratch0
  dret
.L_dbg_back:                        // 0x14
  addi s3, s3, 1
  ecall
.L_dbg_main:
  csrw dscratch0, t0
  sw   zero, 0x20(s8)
  lw   t0, 0x20(s8)
  addi s4, s4, 1
  j    dbg_code - 0x500          // 0x300
  .size dbg_code, .-dbg_code
.L_dbg_end:

  /**
   * Copied to the slow memory. Ten of the 11 are added here, one in the fast memory.
   * @param[in,out] a0 goes up by 11.
   * @param[in] a1 the function to call.
   * Clobbers s2.
   */
  .balign 4
  .type slow_code, @function
slow_code:
  mv   s2, ra
  addi a0, a0, 1
  addi a0, a0, 2
  jalr a1
  addi a0, a0, 3
  addi a0, a0, 4
  mv   ra, s2
  ret
  .size slow_code, .-slow_code
.L_slow_end:
