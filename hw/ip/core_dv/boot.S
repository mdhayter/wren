// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Included at the end of each core's test programs: what the core runs first, 0x8080 bytes into the
// program's memory.

  .org 0x8080
  /**
   * After a reset the PMP allows only this page and the peripherals. Allow everything, in both
   * modes, with the last entry, and turn off RLB, so that locked entries stay locked.
   */
  .balign 4
  .global boot
  .type boot, @function
boot:
  li   t0, -1                    // all addresses
  csrw pmpaddr15, t0
  li   t0, 0x1f000000            // NAPOT, RWX, not locked
  csrw pmpcfg3, t0
  csrw pmpcfg0, zero
  csrw pmpcfg1, zero
  csrw pmpcfg2, zero
  csrw mseccfg, zero               // its MMWP bit stays 1
  lui  t0, %hi(_start)
  jr   %lo(_start)(t0)
  .size boot, .-boot
