// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Writes what VexiiRiscv commits to trace_vexii_core.log, one instruction on each line, for the
// comparison with Sail (hw/ip/core_dv/sail/compare.py):
//   I <pc> <instruction> [x<register>=<data>] [load <address>] [store <address> <bytes> <data>]
//   T <pc> <instruction> <cause>    an exception; the instruction is not valid if its fetch failed
//   N <pending> <cause> <pc>        an interrupt: mip when the core chose it, where it returns to
// It follows the signals of the netlist's WhiteboxerPlugin, which are there for VexiiRiscv's own
// simulator, in the same way (VexiiRiscvProbe.scala): what happens to a micro-operation is noted
// under its number, and written when all older ones are finished.

module vexii_tracer (
  input logic clk_i
);

  localparam int unsigned IdBits = 8;  // many more than can be in flight
  localparam int unsigned DecodeIds = 1024;

  typedef logic [IdBits-1:0] id_t;
  typedef struct packed {
    logic        spawned, done, committed, trapped, flushed;
    logic [31:0] pc, insn;
    logic        rd_we;
    logic [4:0]  rd_num;
    logic [31:0] rd_data;
    logic        load, store;
    logic [31:0] addr, data;
    logic [2:0]  bytes;
  } uop_t;

  uop_t        uops[2**IdBits];
  logic [31:0] decode_pc[DecodeIds];
  id_t         alloc = '0, retire = '0;
  // The last instruction that didn't commit, for the trap that follows
  logic [31:0] trap_pc = '0, trap_insn = '0;
  logic        trap_seen = 1'b0;
  logic        trap_pending = 1'b0, trap_interrupt = 1'b0;
  logic [4:0]  trap_cause = '0;
  id_t         trap_at = '0;
  logic [31:0] trap_return = '0;
  logic [31:0] mip = '0;  // when the core chose the interrupt
  logic [31:0] last_mip = '0;
  // An interrupt that is enabled is taken soon. Not compared with a model, which can't know when.
  localparam int unsigned IrqLimit = 16;  // instructions that finish before it
  int unsigned irq_waits = 0, irq_waited = 0;
  logic [31:0] last_pc = '1;
  int          file;

  initial file = $fopen("trace_vexii_core.log", "w");
  final begin
    $fclose(file);
    $display("interrupts waited for up to %0d instructions", irq_waited);
  end

`define CORE rv_core_vexii_tb.dut.u_core

  function automatic void spawn(logic [15:0] id, logic [9:0] decode_id, logic [31:0] insn,
                                  logic [4:0] rd_num);
    uop_t u = '0;
    u.spawned = 1'b1;
    u.rd_num  = rd_num;
    u.pc      = decode_pc[decode_id];
    u.insn    = insn[1:0] == 2'b11 ? insn : {16'b0, insn[15:0]};
    uops[id_t'(id)] = u;
    alloc = id_t'(id) + 1'b1;
  endfunction

  function automatic void rd(logic [15:0] id, logic [31:0] data);
    uops[id_t'(id)].rd_we   = 1'b1;
    uops[id_t'(id)].rd_data = data;
  endfunction

  function automatic void complete(logic [15:0] id, logic trap, logic commit);
    if (uops[id_t'(id)].spawned) begin
      uops[id_t'(id)].done      = 1'b1;
      uops[id_t'(id)].trapped   = trap;
      uops[id_t'(id)].committed = commit;
    end
  endfunction

  // Everything younger than this one is cancelled, and with own also this one.
  function automatic void flush(logic [15:0] id, logic own);
    id_t i = id_t'(id);
    if (own) uops[i].committed = 1'b0;
    if (own) uops[i].done = 1'b1;
    i++;
    while (i != alloc) begin
      uops[i].flushed = 1'b1;
      i++;
    end
  endfunction

  function automatic void write_line(uop_t u);
    $fwrite(file, "I %h %h", u.pc, u.insn);
    if (u.rd_we && u.rd_num != '0) $fwrite(file, " x%0d=%h", u.rd_num, u.rd_data);
    if (u.load) $fwrite(file, " load %h", u.addr);
    if (u.store) $fwrite(file, " store %h %0d %h", u.addr, u.bytes, u.data);
    $fwrite(file, "\n");
    // All parts of a Zcmp instruction have the same address.
    if (u.pc != last_pc) irq_waits++;
    last_pc = u.pc;
  endfunction

  function automatic void trap_line();
    if (trap_interrupt) begin
      $fwrite(file, "N %h %0d %h\n", mip, trap_cause, trap_return);
    end else if (trap_seen) begin
      $fwrite(file, "T %h %h %0d\n", trap_pc, trap_insn, trap_cause);
    end else begin
      $fwrite(file, "ERROR: trap %0d without an instruction\n", trap_cause);
    end
    trap_seen    = 1'b0;
    trap_pending = 1'b0;
  endfunction

`define DECODE(i) \
    if (`CORE.WhiteboxerPlugin_logic_decodes_``i``_spawn) begin \
      decode_pc[`CORE.WhiteboxerPlugin_logic_decodes_``i``_decodeId] = \
          `CORE.WhiteboxerPlugin_logic_decodes_``i``_pc[31:0]; \
    end
`define SPAWN(i) \
    if (`CORE.WhiteboxerPlugin_logic_serializeds_``i``_fire) begin \
      spawn(`CORE.WhiteboxerPlugin_logic_serializeds_``i``_microOpId, \
            `CORE.WhiteboxerPlugin_logic_serializeds_``i``_decodeId, \
            `CORE.WhiteboxerPlugin_logic_serializeds_``i``_instruction, \
            `CORE.decode_ctrls_1_down_RD_PHYS_``i``); \
    end
`define RD(i) \
    if (`CORE.WhiteboxerPlugin_logic_rfWrites_ports_``i``_valid) begin \
      rd(`CORE.WhiteboxerPlugin_logic_rfWrites_ports_``i``_payload_uopId, \
         `CORE.WhiteboxerPlugin_logic_rfWrites_ports_``i``_payload_data); \
    end
`define COMPLETE(i) \
    if (`CORE.WhiteboxerPlugin_logic_completions_ports_``i``_valid) begin \
      complete(`CORE.WhiteboxerPlugin_logic_completions_ports_``i``_payload_uopId, \
               `CORE.WhiteboxerPlugin_logic_completions_ports_``i``_payload_trap, \
               `CORE.WhiteboxerPlugin_logic_completions_ports_``i``_payload_commit); \
    end
`define FLUSH(i) \
    if (`CORE.WhiteboxerPlugin_logic_reschedules_flushes_``i``_valid) begin \
      flush(`CORE.WhiteboxerPlugin_logic_reschedules_flushes_``i``_payload_uopId, \
            `CORE.WhiteboxerPlugin_logic_reschedules_flushes_``i``_payload_self); \
    end

  // Sampled before the clock edge's updates, all in one process
  // verilog_lint: waive-start always-ff-non-blocking
  always @(posedge clk_i) begin
    id_t         id;
    logic        write;
    logic [1:0]  size;
    logic [31:0] addr, data;
    `DECODE(0)
    `DECODE(1)
    `DECODE(2)
    `DECODE(3)
    `SPAWN(0)
    `SPAWN(1)
    if (`CORE.LsuCachelessPlugin_logic_bus_cmd_valid &&
        `CORE.LsuCachelessPlugin_logic_bus_cmd_ready) begin
      id    = id_t'(`CORE.LsuCachelessPlugin_logic_bus_cmd_payload_uopId);
      size  = `CORE.LsuCachelessPlugin_logic_bus_cmd_payload_size;
      write = `CORE.LsuCachelessPlugin_logic_bus_cmd_payload_write;
      addr  = `CORE.LsuCachelessPlugin_logic_bus_cmd_payload_address;
      data  = `CORE.LsuCachelessPlugin_logic_bus_cmd_payload_data;
      uops[id].load  = !write;
      uops[id].store = write;
      uops[id].addr  = addr;
      uops[id].bytes = 3'd1 << size;
      uops[id].data  = (data >> (8 * addr[1:0])) & (32'hffff_ffff >> (32 - 8 * (1 << size)));
    end
    `RD(0)
    `RD(1)
    `RD(2)
    `RD(3)
    `RD(4)
    `COMPLETE(0)
    `COMPLETE(1)
    `COMPLETE(2)
    `COMPLETE(3)
    `COMPLETE(4)
    `COMPLETE(5)
    `COMPLETE(6)
    `FLUSH(1)
    `FLUSH(2)
    `FLUSH(3)
    `FLUSH(4)
    `FLUSH(5)
    `FLUSH(6)
    `FLUSH(7)
    `FLUSH(8)
    `FLUSH(9)
    `FLUSH(10)
    `FLUSH(11)

    if (trap_pending && trap_at == retire) trap_line();
    while (retire != alloc &&
           (!uops[retire].spawned || uops[retire].done || uops[retire].flushed)) begin
      if (uops[retire].spawned && !uops[retire].flushed) begin
        if (uops[retire].committed) begin
          write_line(uops[retire]);
        end else if (uops[retire].trapped) begin
          trap_seen = 1'b1;
          trap_pc   = uops[retire].pc;
          trap_insn = uops[retire].insn;
        end
      end
      uops[retire].spawned = 1'b0;
      retire++;
      if (trap_pending && trap_at == retire) trap_line();
    end
    if (`CORE.WhiteboxerPlugin_logic_trap_ports_0_valid) begin
      trap_pending   = 1'b1;
      trap_interrupt = `CORE.WhiteboxerPlugin_logic_trap_ports_0_interrupt;
      trap_cause     = `CORE.WhiteboxerPlugin_logic_trap_ports_0_cause;
      trap_at        = alloc;
      trap_return    = `CORE.TrapPlugin_logic_harts_0_trap_pending_pc;
      if (retire == alloc) trap_line();
    end
    // The choice goes through a register, so it is from the cycle before.
    if (`CORE.TrapPlugin_logic_harts_0_trap_fsm_buffer_sampleIt) mip = last_mip;
    last_mip = {20'b0, `CORE.PrivilegedPlugin_logic_harts_0_m_ip_meip, 3'b0,
                `CORE.PrivilegedPlugin_logic_harts_0_m_ip_mtip, 3'b0,
                `CORE.PrivilegedPlugin_logic_harts_0_m_ip_msip, 3'b0};
    if ((last_mip & {20'b0, `CORE.PrivilegedPlugin_logic_harts_0_m_ie_meie, 3'b0,
                     `CORE.PrivilegedPlugin_logic_harts_0_m_ie_mtie, 3'b0,
                     `CORE.PrivilegedPlugin_logic_harts_0_m_ie_msie, 3'b0}) == '0 ||
        !(`CORE.PrivilegedPlugin_logic_harts_0_m_status_mie ||
          `CORE.PrivilegedPlugin_logic_harts_0_privilege == 3'b000)) begin
      irq_waits = 0;
    end else begin
      if (irq_waits > irq_waited) irq_waited = irq_waits;
      if (irq_waits == IrqLimit + 1) $display("ERROR: an interrupt isn't taken at %0t", $time);
    end
  end
  // verilog_lint: waive-stop always-ff-non-blocking

`undef DECODE
`undef SPAWN
`undef RD
`undef COMPLETE
`undef FLUSH
`undef CORE

endmodule
