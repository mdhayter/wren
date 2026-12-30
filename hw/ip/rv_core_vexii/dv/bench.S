// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Where things are in rv_core_vexii_tb, for the programs in core_dv.
#define INSTRET_STOPS_AT_ONCE     // the instruction that stops minstret isn't counted
  .equ MTVEC_ALIGN, 4            // what mtvec needs in direct mode
  .equ BENCH, 0x43800200         // +0x10 exit code
  .equ BENCH_RUN, 0x40           // offset: 1 after the reset that exit code 0x100 asks for
  .equ MEM, 0x10000000           // the program's memory
  .equ MEM_BYTES, 0x20000
  .equ OTHER_MEM, 0x00010000     // the debug module's
  // What the PMP allows after a reset: the page with the first instruction, and the peripherals
  .equ BOOT_PAGE, 0x00008000
  .equ MMIO_BASE, 0x40000000
  .equ MMIO_BYTES, 0x10000000
