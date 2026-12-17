// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Stand-ins for the two Xilinx XPM memory macros prim_xilinx uses (prim_ram_1p, prim_xilinx_rom),
// for the openXC7 flow only (Yosys has no XPM library). Plain synchronous memories that Yosys
// infers as block RAM. Only what prim_xilinx uses is modelled: one port, read latency 1,
// read-first, a whole-word write enable, no ECC, no sleep. The Vivado flow never reads this file.

module xpm_memory_spram #(
  parameter int    ADDR_WIDTH_A        = 6,
  parameter int    AUTO_SLEEP_TIME     = 0,
  parameter int    BYTE_WRITE_WIDTH_A  = 32,
  parameter int    CASCADE_HEIGHT      = 0,
  parameter string ECC_MODE            = "no_ecc",
  parameter string MEMORY_INIT_FILE    = "none",
  parameter string MEMORY_INIT_PARAM   = "0",
  parameter string MEMORY_OPTIMIZATION = "true",
  parameter string MEMORY_PRIMITIVE    = "auto",
  parameter int    MEMORY_SIZE         = 2048,
  parameter int    MESSAGE_CONTROL     = 0,
  parameter int    READ_DATA_WIDTH_A   = 32,
  parameter int    READ_LATENCY_A      = 2,
  parameter string READ_RESET_VALUE_A  = "0",
  parameter string RST_MODE_A          = "SYNC",
  parameter int    SIM_ASSERT_CHK      = 0,
  parameter int    USE_MEM_INIT        = 1,
  parameter int    USE_MEM_INIT_MMI    = 0,
  parameter string WAKEUP_TIME         = "disable_sleep",
  parameter int    WRITE_DATA_WIDTH_A  = 32,
  parameter string WRITE_MODE_A        = "read_first",
  parameter string WRITE_PROTECT       = "1"
) (
  input  logic                          clka,
  input  logic                          rsta,
  input  logic                          ena,
  input  logic                          regcea,
  input  logic [0:0]                    wea,
  input  logic [ADDR_WIDTH_A-1:0]       addra,
  input  logic [WRITE_DATA_WIDTH_A-1:0] dina,
  input  logic                          injectsbiterra,
  input  logic                          injectdbiterra,
  output logic [READ_DATA_WIDTH_A-1:0]  douta,
  output logic                          sbiterra,
  output logic                          dbiterra,
  input  logic                          sleep
);
  localparam int Depth = MEMORY_SIZE / WRITE_DATA_WIDTH_A;

  if (READ_LATENCY_A != 1 || READ_DATA_WIDTH_A != WRITE_DATA_WIDTH_A ||
      BYTE_WRITE_WIDTH_A != WRITE_DATA_WIDTH_A) begin : gen_unsupported
    $error("xpm_memory_spram stand-in: only read latency 1 and whole-word writes are modelled");
  end

  logic [WRITE_DATA_WIDTH_A-1:0] mem [Depth];

  if (MEMORY_INIT_FILE != "none") begin : gen_init
    initial $readmemh(MEMORY_INIT_FILE, mem);
  end

  always_ff @(posedge clka) begin
    if (ena) begin
      if (wea[0]) begin
        mem[addra] <= dina;
      end
      douta <= mem[addra];
    end
  end

  assign sbiterra = 1'b0;
  assign dbiterra = 1'b0;

  logic unused_signals;
  assign unused_signals = ^{rsta, regcea, injectsbiterra, injectdbiterra, sleep};
endmodule

module xpm_memory_sprom #(
  parameter int    ADDR_WIDTH_A        = 6,
  parameter int    AUTO_SLEEP_TIME     = 0,
  parameter int    CASCADE_HEIGHT      = 0,
  parameter string ECC_MODE            = "no_ecc",
  parameter string MEMORY_INIT_FILE    = "none",
  parameter string MEMORY_INIT_PARAM   = "0",
  parameter string MEMORY_OPTIMIZATION = "true",
  parameter string MEMORY_PRIMITIVE    = "auto",
  parameter int    MEMORY_SIZE         = 2048,
  parameter int    MESSAGE_CONTROL     = 0,
  parameter int    READ_DATA_WIDTH_A   = 32,
  parameter int    READ_LATENCY_A      = 2,
  parameter string READ_RESET_VALUE_A  = "0",
  parameter string RST_MODE_A          = "SYNC",
  parameter int    SIM_ASSERT_CHK      = 0,
  parameter int    USE_MEM_INIT        = 1,
  parameter int    USE_MEM_INIT_MMI    = 0,
  parameter string WAKEUP_TIME         = "disable_sleep"
) (
  input  logic                         clka,
  input  logic                         rsta,
  input  logic                         ena,
  input  logic                         regcea,
  input  logic [ADDR_WIDTH_A-1:0]      addra,
  input  logic                         injectsbiterra,
  input  logic                         injectdbiterra,
  output logic [READ_DATA_WIDTH_A-1:0] douta,
  output logic                         sbiterra,
  output logic                         dbiterra,
  input  logic                         sleep
);
  localparam int Depth = MEMORY_SIZE / READ_DATA_WIDTH_A;

  if (READ_LATENCY_A != 1) begin : gen_unsupported
    $error("xpm_memory_sprom stand-in: only read latency 1 is modelled");
  end

  // With no init file the ROM is left uninitialised, which block RAM configures as zeros, as Vivado
  // builds it before an MMI splice. The openXC7 flow sets BootRomInitFile instead, which makes
  // prim_xilinx_rom infer its own memory.
  logic [READ_DATA_WIDTH_A-1:0] mem [Depth];

  if (MEMORY_INIT_FILE != "none") begin : gen_init
    initial $readmemh(MEMORY_INIT_FILE, mem);
  end

  always_ff @(posedge clka) begin
    if (ena) begin
      douta <= mem[addra];
    end
  end

  assign sbiterra = 1'b0;
  assign dbiterra = 1'b0;

  logic unused_signals;
  assign unused_signals = ^{rsta, regcea, injectsbiterra, injectdbiterra, sleep};
endmodule
