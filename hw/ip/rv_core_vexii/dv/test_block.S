// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Self-checking test of rv_core_vexii, in rv_core_vexii_tb (memory map there). Exit code 0 = pass,
// otherwise the failing check.
  .equ BENCH, 0x43800200         // +0x10 exit code, +0x20 levels, +0x30.. alert counts
  .equ CFG,   0x411f0000         // the block's registers
  .equ SLOW,  0x20000000
  .section .text
  .global _start
  .option norvc
  .option norelax                // so that .org below holds
  .type _start, @function
_start:
  la   t0, trap
  csrw mtvec, t0
  li   s8, BENCH
  li   s9, CFG
  li   s11, 0                    // interrupts taken
  li   s6, 0                     // expected exception, 0: none
  li   sp, 0x10014000

  // 1: hart_id and FPGA_INFO
  li   a7, 1
  csrr t0, mhartid
  li   t1, 5
  bne  t0, t1, .L_fail
  lw   t0, 0x10(s9)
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

  // 2b: the same with vectored interrupts (mtvec mode 1, base aligned to 256 bytes): each arrives
  //     at its own vector, which adds a number of its own to s2, then goes to the common handler
  li   a7, 20
  la   t0, vectors
  addi t0, t0, 0x7d              // mode 1; the low bits of the base are ignored
  csrw mtvec, t0
  csrr t1, mtvec
  la   t0, vectors + 1
  bne  t0, t1, .L_fail
  li   s0, 20
  li   s2, 0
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
  li   a7, 21
  li   t0, 20 * 0x10101
  bne  s2, t0, .L_fail
  li   a7, 22                    // an exception still goes to the base
  li   s6, 11
  la   s10, 2f
  ecall
  j    .L_fail
2:
  li   s6, 0
  la   t0, trap
  csrw mtvec, t0
  li   s11, 60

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

  // 3b: sleep. The wake-up comes 1 to 200 cycles after a store to the slow memory and a load from
  //    it, every other time also after a FENCE.I, so that the fetches after the WFI go to the bus.
  li   a7, 40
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

  // 3c: with time enough, it sleeps exactly once; also with interrupts on, and then it takes the
  //     trap
  li   a7, 41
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

  // 3d: the same in user mode, where machine mode's interrupts are always on
  li   a7, 42
  lw   s1, 0x28(s8)
  la   t0, 2f
  csrw mepc, t0
  li   t0, 0x1800
  csrc mstatus, t0
  mret
2:
  li   t0, 0x2004
  sw   t0, 0x24(s8)
  wfi
  li   s6, 8                     // back to machine mode
  la   s10, 2f
  ecall
  j    .L_fail
2:
  li   s6, 0
  csrci mstatus, 8
  li   t0, 62
  bne  s11, t0, .L_fail
  lw   t0, 0x28(s8)
  sub  t0, t0, s1
  li   t1, 1
  bne  t0, t1, .L_fail

  // 3e: WFI in each place of a cache line, with the lines after it in the cache or not. Reading
  //     ahead has gaps, which must not look like sleep.
  li   a7, 43
  li   s0, 0
2:
  la   t0, wfi_places
  slli t1, s0, 6
  andi t1, t1, 0x3c0             // the place
  add  t0, t0, t1
  andi t1, s0, 0x10
  bnez t1, 1f
  fence.i
1:
  lw   s1, 0x28(s8)
  li   t1, 0x2004
  sw   t1, 0x24(s8)
  jalr t0
  sw   zero, 0x20(s8)
  lw   t0, 0x28(s8)
  sub  t0, t0, s1
  li   t1, 1
  bne  t0, t1, .L_fail
  addi s0, s0, 1
  li   t0, 64
  bne  s0, t0, 2b

  // 4: bus errors: load, store, fetch from an address with no device; the simulation window
  li   a7, 4
  li   s5, 0x30000000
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
  // Load A gets a bus error while the request of load B behind it waits. The bench checks that B's
  // request isn't withdrawn. A's trap cancels B and C, and the loads after it get their own data.
  li   s0, 0
  addi s2, sp, 16
  li   s3, SLOW + 0xfffc         // loads fail, after 5 cycles
  la   s10, 8f
7:
  sw   s0, 0(s2)
  not  t1, s0
  sw   t1, 4(s2)
  li   t2, -1
  li   t3, -1
  lw   t0, 0(s3)                 // A
  lw   t2, 0(s2)                 // B
  lw   t3, 4(s2)                 // C
  j    .L_fail
8:
  lw   t4, 4(s2)
  lw   t0, 0(s2)
  bne  t0, s0, .L_fail
  not  t1, s0
  bne  t4, t1, .L_fail
  li   t0, -1                    // B and C did nothing
  bne  t2, t0, .L_fail
  bne  t3, t0, .L_fail
  addi s0, s0, 1
  li   t0, 100
  bne  s0, t0, 7b
  li   s6, 0

  // 5: code in the slow memory, calling back into the fast one; responses must stay in order.
  li   a7, 5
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
  li   t0, SLOW
  jalr t0
  addi s0, s0, 1
  bne  s0, s1, 3b
  li   t0, 1100
  bne  a0, t0, .L_fail

  // 5b: stores of bytes and halfwords leave the rest of the word alone, in both memories
  li   a7, 37
  addi s2, sp, 16
  li   s0, 2
2:
  li   t0, 0x11223344
  sw   t0, 0(s2)
  li   t1, 0xaa
  sb   t1, 1(s2)
  lw   t2, 0(s2)
  li   t0, 0x1122aa44
  bne  t2, t0, .L_fail
  li   t1, 0xbbcc
  sh   t1, 2(s2)
  lw   t2, 0(s2)
  li   t0, 0xbbccaa44
  bne  t2, t0, .L_fail
  lbu  t2, 3(s2)
  li   t0, 0xbb
  bne  t2, t0, .L_fail
  li   s2, SLOW + 0x1000
  addi s0, s0, -1
  bnez s0, 2b

  // 6: bit manipulation: Zbkb and Zbkx
  li   a7, 30
  li   t0, 0x12345678
  brev8 t1, t0
  li   t2, 0x482c6a1e
  bne  t1, t2, .L_fail
  zip  t1, t0
  unzip t1, t1
  bne  t1, t0, .L_fail
  li   t1, 0x00010203            // byte 3 to 0, 2 to 1, 1 to 2, 0 to 3
  xperm8 t1, t0, t1
  rev8 t2, t0
  bne  t1, t2, .L_fail

  // 6b: PMP. Entry 0: one word of 4 bytes, locked, no access, so for machine mode too. Entry 1: all
  //     memory for user mode. User mode may not read the rest.
  li   a7, 31
  li   t0, 0x18000000            // entry 15, from the boot code: machine mode only
  csrw pmpcfg3, t0
  la   s2, pmp_words
  srli t0, s2, 2
  addi t0, t0, 1                 // the second word
  csrw pmpaddr0, t0
  li   t1, 0x05ffffff            // NAPOT, 0x10000000 to 0x1fffffff
  csrw pmpaddr1, t1
  li   t0, 0x1f90                // entry 0: L, NA4; entry 1: NAPOT, RWX
  csrw pmpcfg0, t0
  csrr t1, pmpcfg0
  bne  t0, t1, .L_fail
  lw   t0, 0(s2)
  lw   t1, 8(s2)
  li   t2, 0x11
  bne  t0, t2, .L_fail
  li   t2, 0x33
  bne  t1, t2, .L_fail
  li   a7, 32                    // machine mode: load, store, load of a byte in the word
  li   s6, 5
  la   s10, 2f
  lw   t0, 4(s2)
  j    .L_fail
2:
  la   s10, 2f
  lbu  t0, 7(s2)
  j    .L_fail
2:
  li   s6, 7
  la   s10, 2f
  sw   zero, 4(s2)
  nop
  nop
  j    .L_fail
2:
  li   s6, 0
  csrw pmpcfg0, zero             // locked: entry 0 stays, entry 1 goes
  csrr t0, pmpcfg0
  li   t1, 0x90
  bne  t0, t1, .L_fail
  li   t0, 0x1f90
  csrw pmpcfg0, t0
  li   a7, 33                    // user mode: loads in entry 1, then a load and a fetch outside
  la   t0, 2f
  csrw mepc, t0
  li   t0, 0x1800
  csrc mstatus, t0
  mret
2:
  lw   t0, 0(s2)
  li   t1, 0x11
  bne  t0, t1, .L_fail
  li   s6, 5
  la   s10, 2f
  li   t0, SLOW
  lw   t0, 0(t0)
  j    .L_fail
2:
  li   a7, 34                    // (the trap handler returns to the mode that trapped)
  li   s6, 1
  la   s10, 2f
  li   t0, SLOW
  jr   t0
2:
  li   a7, 35                    // a CSR of machine mode, from user mode
  li   s6, 2
  la   s10, 2f
  csrr t0, mscratch
  j    .L_fail
2:
  li   a7, 36                    // back to machine mode: ecall, whose handler sets MPP
  li   s6, 8
  la   s10, 2f
  ecall
  j    .L_fail
2:
  li   s6, 0
  csrr t0, mscratch
  j    .L_pmp_done
  .balign 4
pmp_words: .4byte 0x11, 0x22, 0x33
.L_pmp_done:

  // 6c: the crash dump. So far no exception came before the MRET of an earlier one.
  li   a7, 50
  lw   t0, 0x3c(s8)              // built without it?
  beqz t0, .L_no_crash_dump
  li   s5, 0x30000000
  la   t0, crash_trap
  csrw mtvec, t0
  la   s0, .L_crash1             // one exception
  la   s1, .L_crash1_next
  li   s2, 0                     // the handler just returns
.L_crash1:
  lw   t0, 0x14(s5)
.L_crash1_next:
  jal  dump_words
  li   t0, 0x30000014
  bne  a0, t0, .L_fail
  bne  a1, s0, .L_fail
  bnez a5, .L_fail
  bnez a6, .L_fail
  bnez s4, .L_fail

  la   s0, .L_crash2             // another one after the MRET of the first: an illegal
  la   s1, .L_crash2_next        // instruction, whose value is the instruction itself
.L_crash2:
  .4byte 0xffffffff
.L_crash2_next:
  jal  dump_words
  li   t0, 0xffffffff
  bne  a0, t0, .L_fail
  bne  a1, s0, .L_fail
  bnez s4, .L_fail

  li   a7, 51                    // asleep: at the WFI, and the last access before it
  li   t1, 400 << 4 | 2
  li   t2, 300
  sw   t2, 0x3c(s8)
  sw   t1, 0x24(s8)
  j    .L_sleep
  .balign 4
.L_sleep:
  wfi
  nop
  nop
  sw   zero, 0x20(s8)
1:
  csrr t0, mip
  bnez t0, 1b
  jal  dump_words
  la   t0, .L_sleep
  bne  a4, t0, .L_fail
  sub  a3, a3, t0                // the next fetch: it reads ahead
  li   t1, 128
  bgeu a3, t1, .L_fail
  addi t0, s8, 0x24
  bne  a2, t0, .L_fail

  li   a7, 52                    // while it runs, also while it waits for instructions
  li   s0, 1
2:
  fence.i
.L_run:
  sw   s0, 0x3c(s8)
  .rept 8
  nop
  .endr
  li   t0, 60
1:
  addi t0, t0, -1
  bnez t0, 1b
  jal  dump_words
.L_run_end:
  la   t0, .L_run
  sub  a4, a4, t0
  sub  a3, a3, t0
  la   t1, .L_run_end
  sub  t1, t1, t0
  bgeu a4, t1, .L_fail
  addi t1, t1, 128               // it reads ahead, also at the call that comes next
  bltu a3, t1, 1f
  add  a3, a3, t0
  la   t0, dump_words
  sub  a3, a3, t0
  li   t1, 128
  bgeu a3, t1, .L_fail
1:
  addi s0, s0, 1
  li   t1, 60
  bleu s0, t1, 2b

  li   a7, 56                    // stuck in a load whose response doesn't come
  li   s2, SLOW
  li   t0, 400
  sw   t0, 0x80(s8)
.L_stuck:
  lw   t1, 0x24(s2)
  add  t2, t1, t1
  addi t0, t0, -1
  bnez t0, .L_stuck
  jal  dump_words
  addi t0, s2, 0x24
  bne  a2, t0, .L_fail
  la   t0, .L_stuck
  sub  a4, a4, t0
  bnez a4, .L_fail

  li   a7, 53                    // an interrupt in an exception handler, and then an exception in
  la   s0, .L_crash3             // an interrupt handler: neither is a double fault
  la   s1, .L_crash3_next
  li   s2, 1
.L_crash3:
  lw   t0, 0x20(s5)
.L_crash3_next:
  bnez s2, .L_fail
  jal  read_dump
  bnez s4, .L_fail
  li   s2, 4
  la   s1, .L_crash_irq_back
  li   t0, 4
  sw   t0, 0x20(s8)
  csrsi mstatus, 8
1:
  bnez s2, 1b
  csrci mstatus, 8
  jal  dump_words
  li   t0, 0x30000024
  bne  a0, t0, .L_fail
  bnez s4, .L_fail

  lw   t0, 0x84(s8)              // the core would stop: test_halt.S
  bnez t0, .L_no_double_fault
  li   a7, 54                    // a double fault: a store in the handler of a load
  la   s0, .L_crash4
  la   s1, .L_crash4_next
  li   s2, 2
.L_crash4:
  lw   t0, 0x30(s5)
.L_crash4_next:
  bnez s2, .L_fail
  jal  dump_words
  li   t0, 0x30000044
  bne  a0, t0, .L_fail
  la   t0, .L_crash_in_trap
  bne  a1, t0, .L_fail
  li   t0, 0x30000030
  bne  a5, t0, .L_fail
  bne  a6, s0, .L_fail
  li   t0, 1
  bne  s4, t0, .L_fail

  li   a7, 55                    // a single one after it leaves the pair of the double fault
  la   s0, .L_crash5
  la   s1, .L_crash5_next
.L_crash5:
  lw   t0, 0x50(s5)
.L_crash5_next:
  jal  dump_words
  li   t0, 0x30000050
  bne  a0, t0, .L_fail
  bne  a1, s0, .L_fail
  li   t0, 0x30000030
  bne  a5, t0, .L_fail
  la   t0, .L_crash4
  bne  a6, t0, .L_fail
.L_no_double_fault:
  la   t0, trap
  csrw mtvec, t0
.L_no_crash_dump:

  // 7: software alerts and ALERT_TEST. Any value but kMultiBitBool4False sends an alert.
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
  li   a7, 8
  li   t0, 5
  sw   t0, 4(s9)
  jal  settle
  lw   t0, 0x34(s8)
  li   t1, 3
  bne  t0, t1, .L_fail
  li   t0, 2                     // the field is set-only: this makes it 0xb
  sw   t0, 8(s9)
  jal  settle
  lw   t0, 0x30(s8)              // sent again and again
  li   t1, 2
  bltu t0, t1, .L_fail
  li   a7, 9
  lw   t0, 0xc(s9)               // and no hardware error
  bnez t0, .L_fail

  li   a7, 0
.L_fail:
  sw   a7, 0x10(s8)
1:
  j    1b
  .size _start, .-_start

  /**
   * The vector table: the low bits of its address would be ignored.
   */
  .balign 256
  .type vectors, @function
vectors:
  j    trap                      // exceptions
  .rept 2
  j    bad_vector
  .endr
  j    vector_software
  .rept 3
  j    bad_vector
  .endr
  j    vector_timer
  .rept 3
  j    bad_vector
  .endr
  j    vector_external
  .rept 20
  j    bad_vector
  .endr
  .size vectors, .-vectors

  /**
   * Software interrupt. @param[in,out] s2 goes up by 1.
   */
  .balign 4
  .type vector_software, @function
vector_software:
  addi s2, s2, 1
  j    trap
  .size vector_software, .-vector_software

  /**
   * Timer interrupt. @param[in,out] s2 goes up by 0x100.
   */
  .balign 4
  .type vector_timer, @function
vector_timer:
  addi s2, s2, 0x100
  j    trap
  .size vector_timer, .-vector_timer

  /**
   * External interrupt. @param[in,out] s2 goes up by 0x10000. Clobbers t5.
   */
  .balign 4
  .type vector_external, @function
vector_external:
  li   t5, 0x10000
  add  s2, s2, t5
  j    trap
  .size vector_external, .-vector_external

  /**
   * Every other vector ends the program, with exit code 23.
   */
  .balign 4
  .type bad_vector, @function
bad_vector:
  li   a7, 23
  j    .L_fail
  .size bad_vector, .-bad_vector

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
   * @param[in] s10 where to go on after the exception; after an ECALL from user mode, in machine
   * mode.
   * @param[in,out] s11 interrupts taken.
   * Clobbers t5, and a7 if it ends the program.
   */
  .balign 4
  .type trap, @function
trap:
  csrr t5, mcause
  bltz t5, 1f
  beqz s6, 2f
  bne  t5, s6, 2f                // an exception that the test expects
  csrw mepc, s10
  addi t5, t5, -8
  bnez t5, 3f                    // ecall from user mode: return to machine mode
  li   t5, 0x1800
  csrs mstatus, t5
3:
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
   * Store the crash dump now, and read it. Results as dump_words.
   */
  .balign 4
  .type read_dump, @function
read_dump:
  li   t0, 1
  sw   t0, 0x3c(s8)
  lw   t0, 0x20(s8)
  j    dump_words
  .size read_dump, .-read_dump

  /**
   * Read the crash dump that the bench stored.
   * @param[out] a0 exception address, a1 exception PC, a2 last data address, a3 next PC, a4 current
   *                PC, a5 previous exception address, a6 previous exception PC, s4 whether these
   *                two are valid.
   */
  .balign 4
  .type dump_words, @function
dump_words:
  lw   a0, 0x60(s8)
  lw   a1, 0x64(s8)
  lw   a2, 0x68(s8)
  lw   a3, 0x6c(s8)
  lw   a4, 0x70(s8)
  lw   a5, 0x74(s8)
  lw   a6, 0x78(s8)
  lw   s4, 0x7c(s8)
  ret
  .size dump_words, .-dump_words

  /**
   * Trap handler of the crash dump's tests. If it returns from an exception, it stores the dump.
   * @param[in] s1 where to go on after an exception.
   * @param[in,out] s2 0: return. 1: take an interrupt in the exception's handler. 2: have an
   *                   exception in the exception's handler. 4: have one in the interrupt's handler.
   *                   0 afterwards.
   * @param[in] s5 an address with no device.
   * Clobbers t3 to t6.
   */
  .balign 4
  .type crash_trap, @function
crash_trap:
  csrr t5, mcause
  bltz t5, .L_crash_irq
  li   t6, 1
  beq  s2, t6, 1f
  li   t6, 2
  beq  s2, t6, 2f
  li   s2, 0
  li   t6, 1                     // before mepc changes
  sw   t6, 0x3c(s8)
  lw   t6, 0x20(s8)
  csrw mepc, s1
  mret
1:
  li   s2, 0
  csrr t4, mstatus
  li   t6, 4
  sw   t6, 0x20(s8)
  csrsi mstatus, 8
3:
  lw   t6, 0x20(s8)              // until the interrupt's handler has lowered it
  bnez t6, 3b
  csrw mstatus, t4
  csrw mepc, s1
  mret
2:
  li   s2, 3
.L_crash_in_trap:
  sw   t5, 0x44(s5)
  nop
  nop
  j    .L_fail
.L_crash_irq:
  sw   zero, 0x20(s8)
3:
  csrr t5, mip
  bnez t5, 3b
  li   t6, 4
  bne  s2, t6, 4f
  csrr t3, mepc
  csrr t4, mstatus
  lw   t5, 0x24(s5)
.L_crash_irq_back:
  csrw mstatus, t4
  csrw mepc, t3
4:
  mret
  .size crash_trap, .-crash_trap

  /**
   * 16 functions of 64 bytes, one for each place of a WFI in a cache line: 0 to 15 instructions,
   * WFI, return. They change only t2.
   */
  .balign 64
  .type wfi_places, @function
wfi_places:
  .set n, 0
  .rept 16
  .rept n
  addi t2, t2, 1
  .endr
  wfi
  ret
  .balign 64
  .set n, n + 1
  .endr
  .size wfi_places, .-wfi_places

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

#include "boot.S"
