// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Connects VexiiRiscv's debug port to a debug module such as Pavona's rv_dm.
//
// The debug module (hw/vendor/pulp_riscv_dbg in Pavona) expects a core which, when halted, runs the
// program in the debug module's ROM: it reports with stores to the debug module's memory, polls a
// flag there, and runs the instructions that the debug module and the debugger leave in that
// memory. VexiiRiscv stops fetching instead, and executes what it gets through its debug port, one
// instruction at a time. This does the ROM program's work and hands over the instructions.
//
// - Reads (the flag and the instructions) go to the bus from here, past the instruction cache: the
//   debug module changes its memory without telling the core.
// - Reports are stores, which the core executes: it gets them as instructions. They use s0, kept in
//   dscratch0 as the ROM program does.
// - The debug module has one hart, so the reports' data (the hart's number there) is 0.
// - AUIPC gives the address that it would give in the debug module's memory.
// - Jumps, branches, MRET and compressed instructions count as exceptions, except the debug
//   module's own jump to the start of the command. So does running past the end of the program
//   buffer.

`include "prim_assert.sv"

module vexii_debug #(
  // The debug module's memory, 4 KiB
  parameter logic [31:0] DmBaseAddr = 32'h0001_0000
) (
  input  logic clk_i,
  input  logic rst_ni,

  // Off: no halt request, and no new read.
  input  logic        enable_i,
  input  logic        debug_req_i,
  // Stop the core for good: halt it, without telling the debug module. enable_i is off then, so a
  // debugger can't resume it.
  input  logic        stop_i,

  // The core's debug port
  output logic        halt_req_o,
  input  logic        halted_i,
  output logic        resume_o,
  output logic        insn_valid_o,
  output logic [31:0] insn_o,
  // Commit or exception ends each instruction. After redo, which the current netlist never asks
  // for (it has no MMU and no data cache), it has to be given again.
  input  logic        commit_i,
  input  logic        exception_i,
  input  logic        redo_i,

  // To the bus. bus_own_o: from before the request to the response. The request waits for
  // bus_idle_i, which must then stay until bus_own_o goes low.
  output logic        bus_own_o,
  input  logic        bus_idle_i,
  output logic        bus_req_o,
  input  logic        bus_gnt_i,
  output logic [31:0] bus_addr_o,
  input  logic        bus_rvalid_i,
  input  logic [31:0] bus_rdata_i,
  input  logic        bus_err_i
);

  // Addresses in the debug module's memory, as in dm_mem.sv
  localparam logic [11:0] HaltedAddr    = 12'h100;
  localparam logic [11:0] GoingAddr     = 12'h108;
  localparam logic [11:0] ResumingAddr  = 12'h110;
  localparam logic [11:0] ExceptionAddr = 12'h118;
  localparam logic [11:0] WhereToAddr   = 12'h300;
  localparam logic [11:0] ProgBufEnd    = 12'h380;
  localparam logic [11:0] FlagsAddr     = 12'h400;
  localparam int unsigned FlagGo        = 0;
  localparam int unsigned FlagResume    = 1;

  localparam logic [4:0]  S0        = 5'd8;
  localparam logic [11:0] Dscratch0 = 12'h7b2;

  localparam logic [6:0] OpImm    = 7'h13;
  localparam logic [6:0] OpAuipc  = 7'h17;
  localparam logic [6:0] OpStore  = 7'h23;
  localparam logic [6:0] OpLui    = 7'h37;
  localparam logic [6:0] OpBranch = 7'h63;
  localparam logic [6:0] OpJalr   = 7'h67;
  localparam logic [6:0] OpJal    = 7'h6f;
  localparam logic [6:0] OpSystem = 7'h73;
  localparam logic [31:0] InsnEbreak = 32'h0010_0073;
  localparam logic [31:0] InsnMret   = 32'h3020_0073;

  typedef enum logic [3:0] {
    StRunning,     // the core runs
    StReport,      // give the core one of the four instructions of a report
    StReportWait,
    StRead,        // read the flag or an instruction
    StReadWait,
    StDecode,      // look at the instruction
    StExec,        // give it to the core
    StExecWait,
    StResume,
    StResumeWait
  } state_e;

  state_e      state_d, state_q;
  logic [11:0] report_d, report_q;  // the address that a report goes to
  logic [1:0]  step_d, step_q;      // the instruction of a report, or of the two for AUIPC
  logic [11:0] pc_d, pc_q;          // the read's address
  logic [31:0] insn_d, insn_q;
  logic        err_d, err_q;
  logic        req_waiting_d, req_waiting_q;
  logic        halt_req_d, halt_req_q;

  logic insn_end;
  assign insn_end = commit_i || exception_i;

  // Decode
  logic [31:0] auipc_value;
  logic [11:0] jal_target;
  logic        is_jump_off, is_illegal;
  assign auipc_value = {DmBaseAddr[31:12], pc_q} + {insn_q[31:12], 12'h0};
  assign jal_target  = pc_q + {insn_q[20], insn_q[30:21], 1'b0};
  assign is_jump_off = pc_q == WhereToAddr && insn_q[11:0] == {5'd0, OpJal};
  assign is_illegal  = err_q || insn_q[1:0] != 2'b11 ||
                       insn_q[6:0] inside {OpBranch, OpJalr, OpJal} ||
                       insn_q == InsnMret || pc_q >= ProgBufEnd;

  always_comb begin
    state_d      = state_q;
    report_d     = report_q;
    step_d       = step_q;
    pc_d         = pc_q;
    insn_d       = insn_q;
    err_d        = err_q;
    insn_valid_o = 1'b0;
    insn_o       = insn_q;
    resume_o     = 1'b0;

    unique case (state_q)
      StRunning: begin
        report_d = HaltedAddr;
        step_d   = '0;
        if (halted_i && !stop_i) state_d = StReport;
      end

      StReport: begin
        insn_valid_o = 1'b1;
        unique case (step_q)
          // csrw dscratch0, s0
          2'd0:    insn_o = {Dscratch0, S0, 3'b001, 5'd0, OpSystem};
          // lui s0, DmBaseAddr
          2'd1:    insn_o = {DmBaseAddr[31:12], S0, OpLui};
          // sw zero, report(s0)
          2'd2:    insn_o = {report_q[11:5], 5'd0, S0, 3'b010, report_q[4:0], OpStore};
          // csrr s0, dscratch0
          default: insn_o = {Dscratch0, 5'd0, 3'b010, S0, OpSystem};
        endcase
        state_d = StReportWait;
      end

      StReportWait: begin
        if (redo_i) begin
          state_d = StReport;
        end else if (insn_end) begin
          // A bus error changes nothing: s0 has to be restored, and the halt is reported again.
          step_d  = step_q + 1'b1;
          state_d = StReport;
          if (step_q == 2'd3) begin
            unique case (report_q)
              GoingAddr: begin
                pc_d    = WhereToAddr;
                state_d = StRead;
              end
              ResumingAddr: state_d = StResume;
              default: begin  // a halt or an exception; the next report is a halt
                pc_d    = FlagsAddr;
                state_d = StRead;
              end
            endcase
          end
        end
      end

      StRead: if (bus_req_o && bus_gnt_i) state_d = StReadWait;

      StReadWait: begin
        if (bus_rvalid_i) begin
          insn_d  = bus_rdata_i;
          err_d   = bus_err_i;
          state_d = StDecode;
        end
      end

      StDecode: begin
        step_d = '0;
        if (pc_q == FlagsAddr) begin
          state_d  = StReport;
          report_d = HaltedAddr;
          if (!err_q && insn_q[FlagGo]) report_d = GoingAddr;
          else if (!err_q && insn_q[FlagResume]) report_d = ResumingAddr;
        end else if (!err_q && is_jump_off) begin
          pc_d    = jal_target;
          state_d = StRead;
        end else if (is_illegal) begin
          report_d = ExceptionAddr;
          state_d  = StReport;
        end else if (insn_q == InsnEbreak) begin
          report_d = HaltedAddr;
          state_d  = StReport;
        end else begin
          state_d = StExec;
        end
      end

      StExec: begin
        insn_valid_o = 1'b1;
        if (insn_q[6:0] == OpAuipc) begin
          // The low 12 bits are pc_q, less than 0x800, so ADDI does not sign-extend them to a
          // borrow.
          insn_o = !step_q[0] ? {auipc_value[31:12], insn_q[11:7], OpLui} :
                                {auipc_value[11:0], insn_q[11:7], 3'b000, insn_q[11:7], OpImm};
        end
        state_d = StExecWait;
      end

      StExecWait: begin
        if (redo_i) begin
          state_d = StExec;
        end else if (exception_i) begin
          step_d   = '0;
          report_d = ExceptionAddr;
          state_d  = StReport;
        end else if (commit_i) begin
          if (insn_q[6:0] == OpAuipc && !step_q[0]) begin
            step_d  = 2'd1;
            state_d = StExec;
          end else begin
            pc_d    = pc_q + 12'd4;
            state_d = StRead;
          end
        end
      end

      StResume: begin
        resume_o = 1'b1;
        state_d  = StResumeWait;
      end

      StResumeWait: if (!halted_i) state_d = StRunning;

      default: state_d = StRunning;
    endcase
  end

  assign req_waiting_d = bus_req_o && !bus_gnt_i;
  assign halt_req_d    = (debug_req_i && enable_i) || stop_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q       <= StRunning;
      report_q      <= '0;
      step_q        <= '0;
      pc_q          <= '0;
      insn_q        <= '0;
      err_q         <= 1'b0;
      req_waiting_q <= 1'b0;
      halt_req_q    <= 1'b0;
    end else begin
      state_q       <= state_d;
      report_q      <= report_d;
      step_q        <= step_d;
      pc_q          <= pc_d;
      insn_q        <= insn_d;
      err_q         <= err_d;
      req_waiting_q <= req_waiting_d;
      halt_req_q    <= halt_req_d;
    end
  end

  assign halt_req_o = halt_req_q;
  assign bus_own_o  = state_q inside {StRead, StReadWait};
  assign bus_req_o  = state_q == StRead && bus_idle_i && (enable_i || req_waiting_q);
  assign bus_addr_o = {DmBaseAddr[31:12], pc_q};

  `ASSERT_INIT(DmBaseAligned_A, DmBaseAddr[11:0] == '0)
  `ASSERT(CoreHalted_A, insn_valid_o |-> halted_i)
endmodule
