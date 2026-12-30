// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Found in Ibex before the fixes that rv_core_ibex/README.md names: a store fails when the cm.push
// behind it has begun, and after the trap cm.push left out its first store.
//
// Cores: ibex kudu
// Made by gen.py and shortened by run.py: seed 10, 1000 chunks
#include "bench.S"
  .equ USER_DONE, 0x55
  .equ DATA, MEM + 0x18000
  .equ SLOW, 0xa0000000
  .section .text
  .global _start
_start:
  la   x30, trap
  csrw mtvec, x30
  li   x30, 0x1800
  csrw mstatus, x30
  csrwi mscratch, 0
  csrwi mcause, 0
  csrwi mepc, 0
  csrwi mtval, 0
  li   x9, SLOW
  li   x30, SLOW + 512
  li   x31, 0xe9828e75
1:
  sw   x31, 0(x9)
  slli x31, x31, 1
  xori x31, x31, 0x35
  addi x9, x9, 4
  bne  x9, x30, 1b
  li   x2, DATA + 2048
  li   x8, DATA + 2048
  li   x9, SLOW + 512 / 2
  li   x1, 0
  li   x3, 0
  li   x4, 0
  li   x31, 0
  j    main
#include "boot.S"
main:
  li x5, 0x1627b28b
  li x6, 0x80000000
  li x7, 0x1f
  li x10, 0x8000
  li x11, 0xffffff80
  li x12, 0x1000000
  li x13, 0xa421cc1a
  li x14, 0x2000000
  li x15, 0x200
  li x16, 0x3259d94d
  li x17, 0xffffffcb
  li x18, 0x7204dcc9
  li x19, 0x2a4789fe
  li x20, 0xffffffe0
  li x21, 0x23
  li x22, 0x26
  li x23, 0x1
  li x24, 0xffffffd7
  li x25, 0xfee1f286
  li x26, 0xd90d7b0a
  li x27, 0x40000000
  li x28, 0xba94e91f
  li x29, 0xe49e5902
  csrwi mseccfg, 6
  li x30, 0x20006000
  csrw pmpaddr0, x30
  csrw pmpaddr1, x30
  csrw pmpaddr2, x30
  csrw pmpaddr3, x30
  li x30, 0x28000000
  csrw pmpaddr8, x30
  csrw pmpaddr9, x30
  csrw pmpaddr10, x30
  csrw pmpaddr11, x30
  li x30, 0x28001fff
  csrw pmpaddr12, x30
  li x30, 0x20006fff
  csrw pmpaddr13, x30
  li x30, 0x20003fff
  csrw pmpaddr14, x30
  li x30, 0x9b9d1f00
  csrw pmpcfg3, x30
  li x30, 0x20e001ff
  csrw pmpaddr15, x30
  csrwi mseccfg, 7
  li x30, 0x9b9e1e00
  csrw pmpcfg3, x30
  csrwi mseccfg, 7
  // 58: pmp_data
  c.sb x15, 1(x9)
  cm.push {ra, s0-s5}, -80
  li x2, DATA + 2048
  jal x1, mend
  mv x8, x2
  li x9, SLOW + 256

finish:
  li   x30, BENCH
  sw   zero, 0x10(x30)
1:
  j    1b

// Sets the words below x2 and the registers that cm.push and cm.pop can use.
mend:
  .set n, -112
  .rept 28
  sw   zero, n(x2)
  .set n, n + 4
  .endr
  .irp n, 8, 9, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27
  li   x\n, 0x01020304 * \n
  .endr
  ret

  .balign 256
trap:
  csrr x30, mtval
  csrr x30, mstatus
  csrr x30, mcause
  addi x30, x30, -1
  beqz x30, 0f
  andi x30, x4, 1
  beqz x30, 1f
0:
  csrw mepc, x4
  li   x30, 0x1800
  csrs mstatus, x30
  li   x31, 0
  mret
1:
  csrr x30, mcause
  addi x30, x30, -8
  bnez x30, 2f
  addi x31, x31, -USER_DONE
  bnez x31, 2f
  li   x30, 0x1800
  csrs mstatus, x30
2:
  csrr x30, mepc
  lhu  x31, 0(x30)
  not  x31, x31
  andi x31, x31, 3
  addi x30, x30, 2
  bnez x31, 3f
  addi x30, x30, 2
3:
  csrw mepc, x30
  li   x31, 0
  mret
  .org 0x18000
  .fill 1024, 4, 0x01020304
