// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Turns Pavona's assertions on in the block tests. For Verilator, prim_assert.sv includes a file of
// this name, whose macros are empty. The block tests put this directory first on the include path.

`include "prim_assert_standard_macros.svh"
`define INC_ASSERT
