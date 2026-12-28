// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Double faults, which must stop the core. rv_core_vexii_tb runs this once for each scenario, and
// checks that the core stops, and that the crash dump has the two exceptions which the program
// expects. The program ends in the second one. In the last scenario it has none, but an integrity
// error stops the core.
  .equ BENCH, 0x43800200         // +0x20 levels, 0x88 scenario, 0x8c mark, 0x90.. expected
  .equ BAD,   0x30000000         // no device
  .section .text
  .global _start
  .option norvc
  .option norelax                // so that .org below holds
  .type _start, @function
_start:
  li   s8, BENCH
  li   s5, BAD
  lw   s0, 0x88(s8)

  // 4: no exception, only a loop of loads.
  li   t0, 4
1:
  lw   t1, 0x20(s8)
  beq  s0, t0, 1b

  // The others: the first exception is always this load.
  la   t0, .L_load
  addi t1, s5, 0x14
  sw   t1, 0x90(s8)
  sw   t0, 0x94(s8)

  // 0: the handler's first instruction has a bus error. If the core went on, it would take this
  //    exception again and again, without any fetch from the bus once the handler is in the cache.
  la   t2, bad_handler
  mv   t0, t2
  addi t1, s5, 0x24
  beqz s0, .L_go
  // 1: the handler does something first, and then has an illegal instruction.
  la   t2, handler
  la   t0, .L_illegal
  li   t1, 0xffffffff
  addi s0, s0, -1
  beqz s0, .L_go
  // 2: there is nothing at the handler's address, so the fetch fails, again and again.
  mv   t2, s5
  mv   t0, s5
  mv   t1, s5
  addi s0, s0, -1
  beqz s0, .L_go
  // 3: an interrupt comes in the handler, and its handler has a bus error. The interrupt has
  //    replaced the PC and address of the first exception.
  la   t2, irq_handler
  la   t0, .L_wait
  sw   zero, 0x90(s8)
  sw   t0, 0x94(s8)
  la   t0, .L_irq_load
  addi t1, s5, 0x34
  li   t3, 8
  csrw mie, t3
.L_go:
  sw   t1, 0x98(s8)
  sw   t0, 0x9c(s8)
  csrw mtvec, t2
  lw   zero, 0x20(s8)            // the stores have arrived
.L_load:
  lw   t0, 0x14(s5)
  // Not reached
  sw   zero, 0x8c(s8)
1:
  j    1b
  .size _start, .-_start

  /**
   * Trap handler whose first instruction has a bus error.
   * @param[in] s5 an address with no device.
   */
  .balign 4
  .type bad_handler, @function
bad_handler:
  lw   t0, 0x24(s5)
  sw   zero, 0x8c(s8)
  j    bad_handler
  .size bad_handler, .-bad_handler

  /**
   * Trap handler that counts its calls in the bench, and then has an illegal instruction.
   */
  .balign 4
  .type handler, @function
handler:
  sw   zero, 0x8c(s8)
.L_illegal:
  .4byte 0xffffffff
  sw   zero, 0x8c(s8)
  j    handler
  .size handler, .-handler

  /**
   * Trap handler that lets a software interrupt in, and for that one has a bus error.
   * @param[in] s5 an address with no device.
   */
  .balign 4
  .type irq_handler, @function
irq_handler:
  csrr t0, mcause
  bltz t0, .L_irq_load
  li   t0, 1
  sw   t0, 0x20(s8)
  csrsi mstatus, 8
.L_wait:
  j    .L_wait
.L_irq_load:
  lw   t0, 0x34(s5)
  sw   zero, 0x8c(s8)
  j    .L_irq_load
  .size irq_handler, .-irq_handler

  .org 0x8080
  /**
   * The core's first instruction, at 0x8080.
   */
  .balign 4
  .global boot
  .type boot, @function
boot:
  lui  t0, %hi(_start)
  jr   %lo(_start)(t0)
  .size boot, .-boot
