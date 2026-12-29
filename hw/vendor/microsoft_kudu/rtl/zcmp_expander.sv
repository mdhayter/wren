// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

//
// Zcmp: turns each push, pop and double move into 32-bit instructions, one a cycle. All others go
// through unchanged. The Zcmp instruction must be in slot 0: one in slot 1 waits until it is there.
//
// The two halves of a double move could leave together, one in each slot, as they don't depend on
// each other. The gain is small, so that is thought not to be worth the added complexity.
//
// All generated instructions have the PC of the Zcmp instruction. Until the stack pointer changes,
// an interrupt or a fault can come between two of them; the Zcmp instruction is then re-run from
// the start. After the stack pointer is changed the instruction can't restart so cm.lock is used to
// tell the issue unit to block interrupts until the ret instruction is issued. It also makes the
// double moves atomic, and the li a0, 0 of cm.popretz with what follows it, as the specification
// asks.
//
module zcmp_expander import super_pkg::*; (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        flush_i,

  input  logic [1:0]  us_valid_i,
  input  ir_reg_t     us_instr0_i,   // the first of the two
  input  ir_reg_t     us_instr1_i,
  output logic [1:0]  us_rdy_o,

  output logic [1:0]  ds_valid_o,
  output ir_reg_t     ds_instr0_o,
  output ir_reg_t     ds_instr1_o,
  input  logic [1:0]  ds_rdy_i
);

  function automatic logic is_zcmp(ir_reg_t instr);
    logic [15:0] insn = instr.insn[15:0];
    logic        stack, move;
    // cm.push, cm.pop, cm.popretz and cm.popret, with a register list that isn't reserved
    stack = (insn[15:11] == 5'b10111) & ~insn[8] & (insn[7:4] >= 4'd4);
    // cm.mvsa01 (not twice the same register) and cm.mva01s
    move  = (insn[15:10] == 6'b101011) & insn[5] & (insn[6] | (insn[9:7] != insn[4:2]));
    return (insn[1:0] == 2'b10) & (stack | move);
  endfunction

  // Registers in the order of the list: ra, s0, s1, s2 to s11
  function automatic logic [4:0] list_reg(logic [3:0] idx);
    unique case (idx)
      4'd0:    return 5'd1;
      4'd1:    return 5'd8;
      4'd2:    return 5'd9;
      default: return 5'd15 + 5'(idx);
    endcase
  endfunction

  // Expand s register 0-7 to their physical x register number
  function automatic logic [4:0] s_reg(logic [2:0] idx);
    return {|idx[2:1], ~|idx[2:1], idx};
  endfunction

  function automatic logic [31:0] addi(logic [4:0] rd, logic [4:0] rs1, logic [11:0] imm);
    return {imm, rs1, 3'b000, rd, OPCODE_OP_IMM};
  endfunction

  logic [15:0] insn;
  logic [1:0]  zcmp;
  logic [3:0]  step_d, step_q;
  logic [3:0]  num_regs;
  logic [6:0]  stack_adj;
  logic [11:0] offset;
  logic        push, ret, ret_zero;
  logic        last, lock;
  logic [31:0] part;

  assign insn = us_instr0_i.insn[15:0];
  assign zcmp = {is_zcmp(us_instr1_i), is_zcmp(us_instr0_i)};

  assign push     = insn[10:9] == 2'b00;
  assign ret_zero = insn[10:9] == 2'b10;
  assign ret      = insn[10];

  // Encoding quirk: all ones includes s10 (as expected) and s11 (extra)
  assign num_regs = (insn[7:4] == 4'd15) ? 4'd13 : (insn[7:4] - 4'd3);

  // Stack space for the registers, in steps of 16 bytes, and up to 48 bytes more
  always_comb begin
    unique case (insn[7:4])
      4'd4, 4'd5, 4'd6, 4'd7:   stack_adj = 7'd16;
      4'd8, 4'd9, 4'd10, 4'd11: stack_adj = 7'd32;
      4'd12, 4'd13, 4'd14:      stack_adj = 7'd48;
      default:                  stack_adj = 7'd64;
    endcase
    stack_adj += {1'b0, insn[3:2], 4'b0000};
  end

  // The registers are at the top end of the stack space, ra lowest.
  assign offset = (push ? 12'd0 : 12'(stack_adj)) - {6'b0, num_regs - step_q, 2'b00};

  always_comb begin
    last = 1'b0;
    lock = 1'b0;
    part = '0;

    if (!insn[12]) begin
      // cm.mva01s, cm.mvsa01
      last = step_q[0];
      lock = ~last;
      if (insn[6]) begin
        part = addi({4'b0101, step_q[0]}, s_reg(step_q[0] ? insn[4:2] : insn[9:7]), '0);
      end else begin
        part = addi(s_reg(step_q[0] ? insn[4:2] : insn[9:7]), {4'b0101, step_q[0]}, '0);
      end
    end else if (step_q < num_regs) begin
      if (push) begin
        part = {offset[11:5], list_reg(step_q), 5'd2, 3'b010, offset[4:0], OPCODE_STORE};
      end else begin
        part = {offset, 5'd2, 3'b010, list_reg(step_q), OPCODE_LOAD};
      end
    end else if (ret_zero && (step_q == num_regs)) begin
      part = addi(5'd10, 5'd0, '0);
      lock = 1'b1;
    end else if (step_q == (num_regs + 4'(ret_zero))) begin
      part = addi(5'd2, 5'd2, push ? -12'(stack_adj) : 12'(stack_adj));
      last = ~ret;
      lock = ret;
    end else begin
      part = {12'd0, 5'd1, 3'b000, 5'd0, OPCODE_JALR};
      last = 1'b1;
    end
  end

  always_comb begin
    us_rdy_o    = ds_rdy_i;
    ds_valid_o  = us_valid_i;
    ds_instr0_o = us_instr0_i;
    ds_instr1_o = us_instr1_i;
    step_d      = step_q;

    if (zcmp[0]) begin
      ds_valid_o[1]       = 1'b0;
      ds_instr0_o.insn    = part;
      ds_instr0_o.cm.part = 1'b1;
      ds_instr0_o.cm.more = ~last;
      ds_instr0_o.cm.lock = lock;
      us_rdy_o            = {1'b0, ds_rdy_i[0] & last};
      if (us_valid_i[0] && ds_rdy_i[0]) step_d = last ? '0 : (step_q + 4'd1);
    end else if (zcmp[1]) begin
      // Next time it is the first.
      ds_valid_o[1] = 1'b0;
      us_rdy_o[1]   = 1'b0;
    end

    if (flush_i) step_d = '0;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      step_q <= '0;
    end else begin
      step_q <= step_d;
    end
  end

endmodule
