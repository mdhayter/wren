// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Program for the debugger tests in rv_core_vexii_tb.sv (+debug). Exit code 0 = pass, otherwise the
// failing check. The bench halts it, changes things and lets it go on. It says where it is by writing
// a phase number, and stays in a phase until the bench asks for the next one.
  .equ BENCH, 0x43800200         // +0x10 exit code, +0x20 interrupts, +0x50 phase, +0x54 the bench's
  .equ DM,    0x00010000         // the debug module's memory
  .equ SLOW,  0x20000000
  .section .text
  .option norelax                // so that .org below holds
  // What the bench has to know; it reads the first words of the memory.
  .word trap                     // 0
  .word patch                    // 1
  .word break_here               // 2
  .word break_a                  // 3: four addresses in work, the last two in user mode
  .word break_b                  // 4
  .word break_c                  // 5
  .word break_d                  // 6
  .word step_seq                 // 7
  .word step_ecall               // 8
  .word step_end                 // 9
  .word data                     // 10
  .word 0, 0, 0, 0, 0
  // 16: where single steps from step_seq go; from the ECALL on after the bench skips it
  .word step_1, step_3, step_5, step_6, step_7, step_8, step_ecall, trap, step_11, step_end, 0

  .global _start
  .type _start, @function
_start:
  .option push
  .option norvc
  la   t0, trap
  csrw mtvec, t0
  la   sp, stack
  li   s8, BENCH

  // 1: debug registers are illegal outside debug mode, to read and to write
  li   a7, 1
  sw   zero, illegal_count, t0
  .irp csr, 0x7b0, 0x7b1, 0x7b2, 0x7b3, 0x7b4
  csrr t1, \csr
  csrw \csr, zero
  .endr
  lw   t0, illegal_count
  li   t1, 10
  bne  t0, t1, fail

  // 2: without a debugger EBREAK is an exception
  li   a7, 2
  sw   zero, break_count, t0
  ebreak
  lw   t0, break_count
  li   t1, 1
  bne  t0, t1, fail

  // 3: the same work gives the same result, however often the program is halted
  li   a7, 3
  la   t0, slow_code             // five copies which don't fit into the cache together
  li   t2, SLOW
  li   t1, 5
1:lw   t3, 0(t0)
  sw   t3, 0(t2)
  lw   t3, 4(t0)
  sw   t3, 4(t2)
  li   t3, 0x800
  add  t2, t2, t3
  addi t1, t1, -1
  bnez t1, 1b
  li   t3, SLOW
  lw   t3, 0(t3)
  fence.i
  csrwi mie, 8                   // software interrupt
  csrsi mstatus, 8
  li   a0, 1234
  call work
  mv   s2, a0
  li   t0, 1
  sw   t0, 0x50(s8)
1:li   a0, 1234
  call work
  bne  a0, s2, fail
  lw   t0, 0x54(s8)
  beqz t0, 1b

  // 4: waiting for an interrupt
  li   a7, 4
  li   t0, 2
  sw   t0, 0x50(s8)
1:wfi
  li   s8, BENCH
  lw   t0, 0x54(s8)
  li   t1, 2
  bltu t0, t1, 1b

  // 5: the debugger changes the code of patch
  li   a7, 5
  call patch
  li   t0, 1
  bne  a0, t0, fail
  li   t0, 3
  sw   t0, 0x50(s8)
1:call patch
  li   t1, 3
  lw   t0, 0x54(s8)
  bltu t0, t1, 1b
  li   t0, 2
  bne  a0, t0, fail

  // 6: EBREAK halts, the debugger goes on after it
  li   a7, 6
  sw   zero, break_count, t0
  li   t0, 4
  sw   t0, 0x50(s8)
1:li   t0, 77
break_here:
  ebreak
  li   t1, 78                    // the debugger adds 1
  bne  t0, t1, fail
  li   t1, 4
  lw   t0, 0x54(s8)
  bltu t0, t1, 1b
  lw   t0, break_count
  bnez t0, fail

  // 7: PMP entries that keep even machine mode from the debug module, and loads with user mode's rights
  li   a7, 7
  li   t0, -1
  csrw pmpaddr1, t0
  li   t0, (DM + 0x7ff) >> 2     // 4 KiB
  csrw pmpaddr0, t0
  li   t0, 0x1f98                // all allowed; locked, nothing allowed
  csrw pmpcfg0, t0
  sw   zero, fault_count, t0
  li   t1, DM + 0x400
  lw   t0, 0(t1)
  sw   zero, 0(t1)
  lw   t0, fault_count
  li   t1, 2
  bne  t0, t1, fail
  csrci mstatus, 8
  li   t0, 0x1800                // MPP: user
  csrc mstatus, t0
  li   t0, 0x20000               // MPRV
  csrs mstatus, t0
  li   t0, 5
  sw   t0, 0x50(s8)
1:lw   t0, 0x54(s8)
  li   t1, 5
  bltu t0, t1, 1b
  li   t0, 0x20000
  csrr t1, mstatus
  and  t1, t1, t0
  beqz t1, fail

  li   a7, 0
fail:
  li   s8, BENCH
  sw   a7, 0x10(s8)
1:j    1b
  .option pop
  .size _start, .-_start

  // a0 = a function of a0: arithmetic, loads and stores of all sizes, branches, calls, an interrupt, user mode
  .type work, @function
work:
  addi sp, sp, -16
  sw   ra, 0(sp)
  sw   s0, 4(sp)
  sw   s1, 8(sp)
  li   s0, 12
  la   s1, data
1:slli t0, a0, 13
  xor  a0, a0, t0
break_a:
  srli t0, a0, 17
  xor  a0, a0, t0
  slli t0, a0, 5
  xor  a0, a0, t0
  andi t1, a0, 60
  add  t1, t1, s1
  sw   a0, 0(t1)
  sb   s0, 1(t1)
  lh   t2, 0(t1)
  lbu  t3, 3(t1)
  mul  t2, t2, t3
  add  a0, a0, t2
  andi t4, a0, 1
  beqz t4, 2f
  ori  t5, a0, 3
  divu t6, t2, t5
  xor  a0, a0, t6
  call leaf
2:addi s0, s0, -1
  bnez s0, 1b

  li   s0, SLOW                  // code from the slow memory, never in the cache
  li   s1, SLOW + 5 * 0x800
5:jalr ra, 0(s0)
  li   t0, 0x800
  add  s0, s0, t0
  bne  s0, s1, 5b

  lw   s1, soft_count            // a software interrupt
  li   t0, BENCH
  li   t1, 1
break_b:
  sw   t1, 0x20(t0)
3:lw   t2, soft_count
  beq  t2, s1, 3b

  la   t0, user                  // user mode, until its ECALL
  csrw mepc, t0
  li   t0, 0x1800
  csrc mstatus, t0
  mret
user:
  li   t0, 10
4:addi a0, a0, 7
break_c:
  rol  a0, a0, t0
  addi t0, t0, -1
  bnez t0, 4b
break_d:
  .option push
  .option norvc
  ecall                          // back in machine mode
  .option pop
  lw   ra, 0(sp)
  lw   s0, 4(sp)
  lw   s1, 8(sp)
  addi sp, sp, 16
  ret
  .size work, .-work

  .type leaf, @function
leaf:
  not  a0, a0
  ret
  .size leaf, .-leaf

  .option norvc
  .balign 4
  .type slow_code, @function
slow_code:
  addi a0, a0, 3
  ret
  .size slow_code, .-slow_code

  .type patch, @function
patch:
  li   a0, 1
  ret
  .size patch, .-patch

  .type step_seq, @function
step_seq:                        // only runs in single steps
  li   t1, 5
step_1:
  beqz zero, step_3
  ebreak
step_3:
  jal  t2, step_5
step_4:
  ebreak
step_5:
  jalr zero, 8(t2)
step_6:
  mul  t3, t1, t1
step_7:
  .option rvc
  c.addi t1, 1
step_8:
  c.j  step_ecall
  c.ebreak
  .option norvc
  .balign 4
step_ecall:
  ecall
step_10:
  fence.i
step_11:
  csrr t3, mhartid
step_end:
  j    step_end
  .size step_seq, .-step_seq

  .balign 4
  .type trap, @function
trap:
  addi sp, sp, -16
  sw   t0, 0(sp)
  sw   t1, 4(sp)
  sw   t2, 8(sp)
  csrr t0, mcause
  la   t2, soft_count
  bltz t0, 3f
  la   t2, illegal_count
  li   t1, 2                     // illegal instruction
  beq  t0, t1, 2f
  la   t2, break_count
  li   t1, 3                     // breakpoint
  beq  t0, t1, 2f
  la   t2, fault_count
  li   t1, 5                     // load and store access faults
  beq  t0, t1, 2f
  li   t1, 7
  beq  t0, t1, 2f
  la   t2, call_count
  li   t1, 8                     // ECALL from user mode: back to machine mode
  bne  t0, t1, 4f
  li   t1, 0x1800
  csrs mstatus, t1
2:csrr t1, mepc
  addi t1, t1, 4
  csrw mepc, t1
  j    5f
3:li   t1, BENCH                 // lower the interrupt, and wait until it is low
  sw   zero, 0x20(t1)
  lw   t0, 0x20(t1)
6:csrr t0, mip
  andi t0, t0, 8
  bnez t0, 6b
5:lw   t0, 0(t2)
  addi t0, t0, 1
  sw   t0, 0(t2)
  lw   t0, 0(sp)
  lw   t1, 4(sp)
  lw   t2, 8(sp)
  addi sp, sp, 16
  mret
4:addi a7, t0, 100               // unexpected: exit code 100 + mcause
  j    fail
  .size trap, .-trap

  .balign 4
illegal_count: .word 0
break_count:   .word 0
fault_count:   .word 0
soft_count:    .word 0
call_count:    .word 0
data:          .fill 17, 4, 0
  .fill 64, 4, 0
stack:

  .org 0x8080
  .global boot
  .type boot, @function
boot:                            // the core's first instruction, at 0x8080
  lui  t0, %hi(_start)
  jr   %lo(_start)(t0)
  .size boot, .-boot
