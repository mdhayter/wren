// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// First test of the core in the whole top: runs from ROM with no other software (run.sh). It
// reports through the simulation window: pass, or the number of the failing check in s0 (see the
// trace).
  .equ CORE,  0x411f0000         // rv_core_kudu
  .equ TIMER, 0x40100000
  .equ PLIC,  0x48000000
  .equ MSIP,  0x4c000000
  .equ UART,  0x40000000
  .equ SRAM,  0x10000000
  .section .text
  .option norvc
  .global _start
  .fill 32, 4, 0x0000006f        // ROM header area: the first fetch is at 0x80
  .type _start, @function
_start:
  li   s10, CORE
  li   t0, 0x4354                // in test
  sw   t0, 0x80(s10)
  la   t0, trap
  csrw mtvec, t0
  li   sp, SRAM + 0x10000
  li   s11, 0                    // traps taken

  // 1: data in SRAM, all access sizes
  li   s0, 1
  li   t0, 0x12345678
  sw   t0, 0(sp)
  sb   t0, 1(sp)
  sh   t0, 2(sp)
  lw   t1, 0(sp)
  li   t2, 0x56787878
  bne  t1, t2, .L_fail

  // 2: fetch past the end of ROM: the core reads ahead into rv_dm's memory
  li   s0, 2
  li   s2, 50
1:
  jal  rom_end
  addi s2, s2, -1
  bnez s2, 1b
  lw   t0, 0xc(s10)              // ERR_STATUS
  bnez t0, .L_fail

  // 3: a loop of calls with the cache off, then on; it must be faster with it
  li   s0, 3
  li   s3, 0                     // cache off, on
2:
  sw   s3, 0x10(s10)
  li   s2, 100
  li   a0, 0
  csrr s4, mcycle
3:
  jal  plus100
  addi s2, s2, -1
  bnez s2, 3b
  csrr s5, mcycle
  li   t1, 10000
  bne  a0, t1, .L_fail
  sub  s5, s5, s4
  bnez s3, 4f
  mv   s6, s5
  li   s3, 1
  j    2b
4:
  bgeu s5, s6, .L_fail

  // 4: timer interrupt
  li   s0, 4
  li   t0, 0x888
  csrw mie, t0
  li   s9, 0x80000007
  li   s8, 1
  li   t0, TIMER
  sw   zero, 0x11c(t0)
  li   t1, 20
  sw   t1, 0x118(t0)             // compare
  li   t1, 1
  sw   t1, 0x100(t0)             // interrupt enable
  sw   t1, 4(t0)                 // start
  csrsi mstatus, 8
  jal  wait_trap

  // 5: software interrupt, from rv_plic
  li   s0, 5
  li   s9, 0x80000003
  li   s8, 2
  li   t0, MSIP
  li   t1, 1
  sw   t1, 0(t0)
  jal  wait_trap

  // 6: external interrupt: uart0's rx_overflow, by INTR_TEST, through rv_plic (id 4)
  li   s0, 6
  li   s9, 0x8000000b
  li   s8, 3
  li   t0, PLIC
  li   t1, 1
  sw   t1, 16(t0)                // priority
  li   t2, 0x2000
  add  t2, t2, t0
  li   t1, 1 << 4
  sw   t1, 0(t2)                 // enable
  li   t0, UART
  li   t1, 1 << 3
  sw   t1, 4(t0)                 // INTR_ENABLE
  sw   t1, 8(t0)                 // INTR_TEST
  jal  wait_trap

  // 7: errors from the bus: load and fetch where nothing is, and fetch from SRAM, which the top
  //    refuses
  li   s0, 7
  li   s9, 5
  li   s8, 4
  la   s7, 5f
  li   t0, 0x50000000
  lw   t1, 0(t0)
  j    .L_fail
5:
  li   s9, 1
  li   s8, 5
  la   s7, 6f
  jr   t0
6:
  li   s8, 6
  la   s7, 7f
  li   t0, SRAM
  jr   t0
7:
  li   t0, 6
  bne  s11, t0, .L_fail

  // 8: no hardware error was seen
  li   s0, 8
  lw   t0, 0xc(s10)
  bnez t0, .L_fail

  li   t0, 0x900d
  sw   t0, 0x80(s10)
7:
  j    7b
.L_fail:
  li   t0, 0xbaad
  sw   t0, 0x80(s10)
8:
  j    8b
  .size _start, .-_start

  /**
   * Wait for a trap.
   * @param[in] s8 the number of traps to wait for.
   * @param[in] s11 traps taken.
   * Clobbers t0.
   */
  .balign 4
  .type wait_trap, @function
wait_trap:
  li   t0, 10000
1:
  beq  s11, s8, 2f
  addi t0, t0, -1
  bnez t0, 1b
  j    .L_fail
2:
  ret
  .size wait_trap, .-wait_trap

  /**
   * @param[in,out] a0 goes up by 100.
   */
  .balign 4
  .type plus100, @function
plus100:
  addi a0, a0, 100
  ret
  .size plus100, .-plus100

  /**
   * Trap handler. Clears an interrupt at its source.
   * @param[in] s9 the expected cause.
   * @param[in] s7 where to go on after an exception.
   * @param[in,out] s11 traps taken.
   * Clobbers t5 and t6.
   */
  .balign 4
  .type trap, @function
trap:
  csrr t5, mcause
  bne  t5, s9, .L_fail
  addi s11, s11, 1
  bltz t5, 1f
  csrw mepc, s7
  mret
1:
  andi t5, t5, 0xf
  li   t6, 7
  beq  t5, t6, 2f
  li   t6, 3
  beq  t5, t6, 3f
  li   t5, UART                  // external: clear at the UART, claim and complete
  li   t6, PLIC + 0x200004
  sw   zero, 4(t5)
  lw   t5, 0(t6)
  sw   t5, 0(t6)
  addi t5, t5, -4
  bnez t5, .L_fail
  j    4f
2:
  li   t5, TIMER                 // timer: stop it and clear the interrupt
  sw   zero, 4(t5)
  sw   zero, 0x100(t5)
  li   t6, 1
  sw   t6, 0x104(t5)
  j    4f
3:
  li   t5, MSIP
  sw   zero, 0(t5)
4:
  csrr t5, mip                   // the core wants the line low before the handler ends
  bnez t5, 4b
  mret
  .size trap, .-trap

  .org 0x7ff4                    // the last words of ROM
  /**
   * The last words of ROM. Clobbers t0.
   */
  .balign 4
  .type rom_end, @function
rom_end:
  addi t0, t0, 1
  addi t0, t0, 1
  ret
  .size rom_end, .-rom_end
