// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Program for the cores' unit tests: the PMP on fetches. A core that fetches 8 bytes at a time must
// see that an entry begins or ends in the middle of them. bench.S is the core's own. Exit code 0 is
// a pass, else the number of the step (a7).

#include "bench.S"

  // Kinds of forbidden regions, for step 1
  .equ KIND_NA4, 0
  .equ KIND_NAPOT8, 1
  .equ KIND_TOR_WORD, 2
  .equ KIND_TOR_REST, 3
  .equ KIND_END, 4
  .equ SLED_BYTES, 32
  .equ SLED_ENTRY, 32            // bytes of one entry in the table of the sleds

  .section .text
  .global _start
  .option norelax                // so that .org below holds
  .type _start, @function
_start:
  la   t0, trap
  csrw mtvec, t0
  li   t0, (MEM + MEM_BYTES / 2 - 1) / 4  // entry 3: NAPOT, the program's memory
  csrw pmpaddr3, t0
  li   t0, 0x18000000            // entry 15, from the boot code: machine mode only
  csrw pmpcfg3, t0

  // 1: user mode runs into a forbidden region. For each piece of code, each region and each
  //    instruction to start from: twice, first with an empty instruction cache.
  //    s0 table of the code, s1 kind of region, s2 its first word, s3 where to start, s4 pass,
  //    s5 and s6 the region's start and end as offsets
  li   a7, 1
  la   s0, sleds
.L_sled:
  li   s1, KIND_NA4
.L_kind:
  li   s2, 0
.L_region:
  jal  set_region
  li   s3, 0
.L_start_at:
  li   s4, 0
.L_pass:
  bnez s4, 1f
  fence.i
1:
  jal  run_sled
  addi s4, s4, 1
  li   t0, 2
  bltu s4, t0, .L_pass
  addi s3, s3, 1
  add  t0, s0, s3
  lbu  t0, 4(t0)
  li   t1, SLED_BYTES
  bltu t0, t1, .L_start_at
  addi s2, s2, 1
  li   t0, SLED_BYTES / 4
  bltu s2, t0, .L_region
  addi s1, s1, 1
  li   t0, KIND_END
  bltu s1, t0, .L_kind
  addi s0, s0, SLED_ENTRY
  la   t0, sleds_end
  bltu s0, t0, .L_sled

  // 2: the lower half of a word jumps away, and the upper half is forbidden. No trap when the jump
  //    is taken, whether it was predicted or not; a trap when it isn't. The pattern of the jumps
  //    is pseudo-random at first, then always taken.
  li   a7, 2
  la   t0, hop + 4
  srli t0, t0, 2
  csrw pmpaddr0, t0
  li   t0, 0x1f000010            // entry 0: NA4, nothing allowed; entry 3: RWX
  csrw pmpcfg0, t0
  li   s2, 200
  li   s3, 0x1234567
2:
  slli t0, s3, 13                // xorshift
  xor  s3, s3, t0
  srli t0, s3, 17
  xor  s3, s3, t0
  slli t0, s3, 5
  xor  s3, s3, t0
  andi a1, s3, 1
  sltiu t0, s2, 100
  or   a1, a1, t0
  la   a2, hop
  jal  run_user
  bnez a1, 1f
  li   t0, 1
  bne  a3, t0, .L_fail
  la   t0, hop + 4
  bne  a4, t0, .L_fail
  bne  a5, t0, .L_fail
  j    3f
1:
  li   t0, 8
  bne  a3, t0, .L_fail
3:
  addi s2, s2, -1
  bnez s2, 2b

  // 3: the same in a loop in user mode, which only ends if no trap comes
  li   a7, 3
  li   a1, 1
  la   a2, hop_loop
  li   a6, 200
  jal  run_user
  li   t0, 8
  bne  a3, t0, .L_fail
  bnez a6, .L_fail

  // 4: user mode, with one half of a word allowed and no entry that matches the other half: jumps
  //    to each. First the upper half is allowed, then the lower one. Twice with an empty
  //    instruction cache, and twice more with the word in it.
  li   a7, 4
  la   s3, one_half
  srli t0, s3, 2
  csrw pmpaddr4, zero
  csrw pmpaddr5, t0
  addi t0, t0, 2
  csrw pmpaddr6, t0
  li   t0, -1
  csrw pmpaddr7, t0
  li   t0, 0x08000800            // entries 5 and 7: TOR, all but this word, for machine mode only
  csrw pmpcfg1, t0
  csrw pmpcfg3, zero             // entry 15 would match the other half
  li   t0, 0x14                  // entry 0: NA4, X; entry 3 is off
  csrw pmpcfg0, t0
  li   s2, 2
2:
  fence.i
  li   s4, 2
3:
  srli t0, s3, 2
  addi t0, t0, 1
  csrw pmpaddr0, t0
  addi a2, s3, 4
  jal  run_user
  bnez a0, .L_fail
  li   t0, 8                     // it runs: its ECALL
  bne  a3, t0, .L_fail
  bne  a4, a2, .L_fail
  mv   a2, s3
  jal  run_user
  bnez a0, .L_fail
  li   t0, 1
  bne  a3, t0, .L_fail
  bne  a4, a2, .L_fail
  bne  a5, a2, .L_fail
  srli t0, s3, 2
  csrw pmpaddr0, t0
  addi a2, s3, 4
  jal  run_user
  bnez a0, .L_fail
  li   t0, 1
  bne  a3, t0, .L_fail
  bne  a4, a2, .L_fail
  bne  a5, a2, .L_fail
  mv   a2, s3                    // runs into the upper half
  jal  run_user
  li   t0, 1
  bne  a0, t0, .L_fail
  bne  a3, t0, .L_fail
  addi t0, s3, 4
  bne  a4, t0, .L_fail
  bne  a5, t0, .L_fail
  addi s4, s4, -1
  bnez s4, 3b
  addi s2, s2, -1
  bnez s2, 2b
  li   t0, 0x18000000
  csrw pmpcfg3, t0
  csrw pmpcfg1, zero

  // 5: machine mode, locked entries: an upper half, and a lower half
  li   a7, 5
  la   t0, locked_upper + 4
  srli t0, t0, 2
  csrw pmpaddr0, t0
  la   t0, locked_lower
  srli t0, t0, 2
  csrw pmpaddr1, t0
  li   t0, 0x1f009090
  csrw pmpcfg0, t0
  li   s2, 4
2:
  li   a0, 0
  la   s10, 1f
  la   ra, .L_fail
  la   t0, locked_upper
  jr   t0
1:
  li   t0, 1
  bne  a0, t0, .L_fail
  bne  a3, t0, .L_fail
  la   t0, locked_upper + 4
  bne  a4, t0, .L_fail
  bne  a5, t0, .L_fail
  li   a0, 0
  la   s10, 1f
  la   ra, .L_fail
  jr   t0                        // straight to it
1:
  bnez a0, .L_fail
  li   t0, 1
  bne  a3, t0, .L_fail
  la   t0, locked_upper + 4
  bne  a4, t0, .L_fail
  bne  a5, t0, .L_fail
  li   a0, 0
  la   s10, .L_fail
  la   t0, locked_lower + 4
  jalr t0
  li   t0, 2
  bne  a0, t0, .L_fail
  li   a0, 0
  la   s10, 1f
  la   ra, .L_fail
  la   t0, locked_lower
  jr   t0
1:
  bnez a0, .L_fail
  la   t0, locked_lower
  bne  a4, t0, .L_fail
  bne  a5, t0, .L_fail
  addi s2, s2, -1
  bnez s2, 2b

  // 6: user mode can't change the PMP
  li   a7, 6
  csrw pmpaddr5, zero
  la   a2, user_change
  jal  run_user
  bnez a0, .L_fail
  li   t0, 2
  bne  a3, t0, .L_fail
  bne  a4, a2, .L_fail
  csrr t0, pmpaddr5
  bnez t0, .L_fail

  // 7: a change counts from the next instruction on, although the core has fetched it by then: a
  //    new locked entry on it (entries 4 to 7, in both halves of a word), an entry that goes away
  //    from it, so that a locked one behind matches (8 and 9), and MML.
  li   a7, 7
  csrw pmpcfg0, zero             // entry 3 would come before the new ones
  la   a2, new_rule
  srli t0, a2, 2
  addi t0, t0, 1                 // the word after each CSRW
  csrw pmpaddr4, t0
  addi t0, t0, 3
  csrw pmpaddr5, t0
  addi t0, t0, 3
  csrw pmpaddr6, t0
  addi t0, t0, 3
  csrw pmpaddr7, t0
  li   t1, 0x90
  li   s2, 4
2:
  jal  run_change
  slli t1, t1, 8
  addi a2, a2, 12
  addi s2, s2, -1
  bnez s2, 2b
  la   a2, new_address
  srli t0, a2, 2
  addi t0, t0, 1
  csrw pmpaddr8, t0
  csrw pmpaddr9, t0
  li   t0, 0x9010
  csrw pmpcfg2, t0
  li   t1, 0
  jal  run_change
#ifndef SAIL                     // which has no Smepmp
  // Entry 3 allows RWX in the last piece of code, which isn't for machine mode with MML. Entry 10
  // allows the rest of the program, and entry 15 the bench's registers.
  la   a2, new_mml
  srli t0, a2, 2
  addi t0, t0, 1                 // NAPOT, 16 bytes
  csrw pmpaddr3, t0
  li   t0, 0x1f000000
  csrw pmpcfg0, t0
  li   t0, (MEM + MEM_BYTES / 2 - 1) / 4
  csrw pmpaddr10, t0
  li   t0, 0x9d0000
  csrs pmpcfg2, t0
  li   t0, 0x9b000000
  csrw pmpcfg3, t0
  li   t1, 1
  jal  run_change
#endif

  li   a7, 0
.L_fail:
  li   t0, BENCH
  sw   a7, 0x10(t0)
1:
  j    1b
  .size _start, .-_start

  /**
   * Make a region of a sled forbidden in user mode, and everything else allowed.
   * @param[in] s0 the sled's table, s1 kind of region, s2 its first word
   * @param[out] s5 start of the region in the sled, s6 its end
   */
  .balign 4
  .type set_region, @function
set_region:
  csrw pmpcfg0, zero
  slli s5, s2, 2
  addi s6, s5, 4
  lw   t0, 0(s0)
  add  t0, t0, s5
  srli t0, t0, 2
  li   t1, KIND_NA4
  li   t2, 0x1f000010
  beq  s1, t1, 1f
  li   t1, KIND_NAPOT8
  bne  s1, t1, 2f
  andi t0, t0, ~1                // two words, for an odd first word the same as for the one before
  andi s5, s5, ~7
  addi s6, s5, 8
  li   t2, 0x1f000018
1:
  csrw pmpaddr0, t0
  csrw pmpcfg0, t2
  ret
2:
  csrw pmpaddr0, t0              // entry 0 is off, entry 1 is TOR
  addi t0, t0, 1
  li   t1, KIND_TOR_WORD
  beq  s1, t1, 1f
  li   s6, SLED_BYTES
  sub  t1, s6, s5
  srli t1, t1, 2
  addi t0, t0, -1
  add  t0, t0, t1
1:
  csrw pmpaddr1, t0
  li   t2, 0x1f000800
  csrw pmpcfg0, t2
  ret
  .size set_region, .-set_region

  /**
   * Run a sled in user mode and compare with what should happen.
   * @param[in] s0 the sled's table, s3 number of the instruction to start from, s5 start of the
   *               forbidden region, s6 its end
   */
  .balign 4
  .type run_sled, @function
run_sled:
  mv   s11, ra
  add  t3, s0, s3
  addi t3, t3, 4                 // the instructions' offsets, from the first one to run
  lw   s7, 0(s0)
  lbu  a2, 0(t3)
  add  a2, a2, s7
  jal  run_user
  li   t4, 0                     // instructions before the trap
  li   t6, SLED_BYTES
1:
  lbu  t0, 0(t3)
  beq  t0, t6, 3f
  lbu  t1, 1(t3)
  bleu t1, s5, 2f                // ends before the region
  bltu t0, s6, 4f                // starts before its end: this one traps
2:
  addi t4, t4, 1
  addi t3, t3, 1
  j    1b
3:                               // none traps: the ECALL after the return
  bne  a0, t4, .L_fail
  li   t0, 8
  bne  a3, t0, .L_fail
  jr   s11
4:
  bne  a0, t4, .L_fail
  li   t1, 1
  bne  a3, t1, .L_fail
  add  t1, s7, t0                // mepc: the instruction
  bne  a4, t1, .L_fail
  bgeu t0, s5, 5f                // mtval: its part in the region
  add  t1, s7, s5
5:
  bne  a5, t1, .L_fail
  jr   s11
  .size run_sled, .-run_sled

  /**
   * Call code in user mode, until it returns or traps.
   * @param[in] a1, a6 for the code, a2 its address
   * @param[out] a0 what the code counted, a3 mcause, a4 mepc, a5 mtval
   */
  .balign 4
  .type run_user, @function
run_user:
  mv   s9, ra
  la   s10, 1f
  li   a0, 0
  li   t0, 0x1800
  csrc mstatus, t0
  csrw mepc, a2
  la   ra, user_done
  mret
1:
  jr   s9
  .size run_user, .-run_user

  /**
   * Run code that changes the PMP in its first instruction, so that the next one traps.
   * @param[in] a2 its address, t1 the new value
   */
  .balign 4
  .type run_change, @function
run_change:
  mv   s9, ra
  la   s10, 1f
  la   ra, .L_fail
  li   a0, 0
  jr   a2
1:
  bnez a0, .L_fail
  li   t0, 1
  bne  a3, t0, .L_fail
  addi t0, a2, 4
  bne  a4, t0, .L_fail
  bne  a5, t0, .L_fail
  jr   s9
  .size run_change, .-run_change

  /**
   * Trap handler: go on at s10 in machine mode.
   */
  .balign MTVEC_ALIGN
  .type trap, @function
trap:
  csrr a3, mcause
  csrr a4, mepc
  csrr a5, mtval
  li   t5, 0x1800
  csrs mstatus, t5
  csrw mepc, s10
  mret
  .size trap, .-trap

  .balign 4
user_done:
  ecall
user_change:
  csrw pmpaddr5, ra
  addi a0, a0, 1
  ret

  // Code that counts its instructions in a0, SLED_BYTES long: instructions of 4 bytes, the same
  // across the boundaries of 4 bytes, and instructions of 2 bytes.
  .balign 64
sled_words:
  .rept SLED_BYTES / 4
  addi a0, a0, 1
  .endr
  ret
  .option push
  .option arch, +c
  .balign 64
sled_across:
  c.addi a0, 1
  .rept SLED_BYTES / 4 - 1
  .option push
  .option norvc
  addi a0, a0, 1
  .option pop
  .endr
  c.addi a0, 1
  c.jr ra
  .balign 64
sled_halves:
  .rept SLED_BYTES / 2
  c.addi a0, 1
  .endr
  c.jr ra
  .option pop

  // For each: its address, the offsets of its instructions, then SLED_BYTES
  .balign SLED_ENTRY
sleds:
  .4byte sled_words
  .byte 0, 4, 8, 12, 16, 20, 24, 28, 32
  .balign SLED_ENTRY
  .4byte sled_across
  .byte 0, 2, 6, 10, 14, 18, 22, 26, 30, 32
  .balign SLED_ENTRY
  .4byte sled_halves
  .byte 0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 32
  .balign SLED_ENTRY
sleds_end:

  .balign 32
hop:
  bnez a1, 1f
  addi a0, a0, 1                 // forbidden
1:
  ret
  .balign 32
hop_loop:
2:
  jal  hop
  addi a6, a6, -1
  bnez a6, 2b
  la   ra, user_done
  ret

  .balign 32
one_half:
  addi a0, a0, 1
  ecall
  .balign 32
locked_upper:
  ori  a0, a0, 1
  ori  a0, a0, 2                 // forbidden
  ret
  .balign 32
locked_lower:
  ori  a0, a0, 1                 // forbidden
  ori  a0, a0, 2
  ret

  // For step 7
  .balign 32
new_rule:
  .rept 4
  csrs pmpcfg1, t1
  addi a0, a0, 1                 // forbidden
  ret
  .endr
  .balign 32
new_address:
  csrw pmpaddr8, t1
  addi a0, a0, 1                 // forbidden
  ret
  .balign 32
new_mml:
  csrw mseccfg, t1
  addi a0, a0, 1                 // forbidden
  ret
  nop

#include "boot.S"
