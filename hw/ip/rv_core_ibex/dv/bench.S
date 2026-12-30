// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Where things are in rv_core_ibex_tb, for the programs in core_dv.
#define DRAFT_BITMANIP            // RV32BOTEarlGrey
  .equ MTVEC_ALIGN, 256          // what mtvec needs. It has only vectored mode
  .equ BENCH, 0x83800200         // +0x10 exit code
  .equ BENCH_RUN, 0x68           // offset: 1 after the reset that exit code 0x100 asks for
  .equ MEM, 0x80000000           // the program's memory
  .equ MEM_BYTES, 0x40000
  .equ OTHER_MEM, 0xa0000000     // the slow one
  // What the PMP allows after a reset: the page with the first instruction, and the peripherals
  .equ BOOT_PAGE, 0x80008000
  .equ MMIO_BASE, 0x83800000
  .equ MMIO_BYTES, 0x00001000
