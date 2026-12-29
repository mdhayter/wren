// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Part of rv_core_vexii_tb.sv: a debugger, and the tests with test_debug.S.

  ////////////////////
  // Debugger tests //
  ////////////////////

  // General purpose registers as the debug module numbers them, and CSRs
  localparam logic [15:0] Gpr      = 16'h1000;
  localparam logic [15:0] A0       = Gpr + 16'd10;
  localparam logic [15:0] A1       = Gpr + 16'd11;
  localparam logic [15:0] Sp       = Gpr + 16'd2;
  localparam logic [15:0] S2       = Gpr + 16'd18;
  localparam logic [15:0] S3       = Gpr + 16'd19;
  localparam logic [15:0] S0       = Gpr + 16'd8;
  localparam logic [15:0] T0       = Gpr + 16'd5;
  localparam logic [15:0] Dcsr     = 16'h07b0;
  localparam logic [15:0] Dpc      = 16'h07b1;
  localparam logic [15:0] Tselect  = 16'h07a0;
  localparam logic [15:0] Tdata1   = 16'h07a1;
  localparam logic [15:0] Tdata2   = 16'h07a2;
  localparam logic [15:0] Mscratch = 16'h0340;
  localparam logic [15:0] Minstret = 16'h0b02;

  localparam logic [2:0] CauseEbreak = 3'd1, CauseTrigger = 3'd2;
  localparam logic [2:0] CauseHaltReq = 3'd3, CauseStep = 3'd4;
  localparam logic [2:0] CmderrNone = 3'd0, CmderrException = 3'd3;

  localparam logic [31:0] Ebreak = 32'h0010_0073;
  localparam logic [31:0] Nop    = 32'h0000_0013;

  logic [31:0] saved [32];  // the registers, while the core is halted

  // Exceptions in the program buffer
  logic [31:0] bad_insns [10] = '{
    32'h0000_2403,   // lw   s0, 0(zero): nothing there
    32'h0000_2023,   // sw   zero, 0(zero)
    32'h0000_0000,
    32'h0405_0405,   // c.addi s0, 1, twice
    32'h0080_006f,   // jal  zero, 8
    32'h0000_0463,   // beq  zero, zero, 8
    32'h0000_8067,   // ret
    32'h3020_0073,   // mret
    32'h7b20_0073,   // dret
    32'h0000_0073};  // ecall

  // Only report failures: there are thousands of checks.
  int unsigned debug_checks = 0;
  task automatic expect_eq(input logic [31:0] got, input logic [31:0] want, input string what);
    debug_checks++;
    if (got !== want) begin
      $display("ERROR: %s: %08x, expected %08x, at %0t", what, got, want, $time);
      errors++;
      if (errors > 20) $fatal(1, "too many errors");
    end
  endtask

  function automatic logic [31:0] symbol(int unsigned i);
    return u_fast.mem[i];
  endfunction

  task automatic dmi(input dm::dtm_op_e op, input logic [6:0] addr, input logic [31:0] wdata,
                     output logic [31:0] rdata);
    @(negedge clk);
    dmi_req       = '{addr: addr, op: op, data: wdata};
    dmi_req_valid = 1'b1;
    do @(posedge clk); while (!dmi_req_ready);
    @(negedge clk) dmi_req_valid = 1'b0;
    while (!dmi_resp_valid) @(negedge clk);
    rdata = dmi_resp.data;
  endtask

  task automatic dm_write(input dm::dm_csr_e addr, input logic [31:0] wdata);
    logic [31:0] unused;
    dmi(dm::DTM_WRITE, 7'(addr), wdata, unused);
  endtask

  task automatic dm_read(input dm::dm_csr_e addr, output logic [31:0] rdata);
    dmi(dm::DTM_READ, 7'(addr), '0, rdata);
  endtask

  // Wait for a bit of dmstatus.
  task automatic wait_status(input int unsigned b, input string what);
    logic [31:0] v;
    for (int i = 0; i < 20000; i++) begin
      dm_read(dm::DMStatus, v);
      if (v[b]) return;
    end
    $fatal(1, "ERROR: no %s; phase %0d, exit code %0d", what, phase, $signed(code));
  endtask

  task automatic wait_halted();
    wait_status(9, "halt");
  endtask

  task automatic halt();
    dm_write(dm::DMControl, 32'h8000_0001);
    wait_halted();
    dm_write(dm::DMControl, 32'h0000_0001);
  endtask

  task automatic resume();
    dm_write(dm::DMControl, 32'h4000_0001);
    wait_status(17, "resume");
    dm_write(dm::DMControl, 32'h0000_0001);
  endtask

  // An abstract command: a register and/or the program buffer.
  task automatic command(input logic [15:0] regno, input bit transfer, input bit write,
                         input bit postexec, input logic [2:0] cmderr, input string what);
    logic [31:0] v;
    dm_write(dm::Command, {8'h0, 1'b0, 3'd2, 1'b0, postexec, transfer, write, regno});
    for (int i = 0; i < 20000; i++) begin
      dm_read(dm::AbstractCS, v);
      if (!v[12]) break;
    end
    if (v[12]) $fatal(1, "ERROR: %s: the command doesn't end", what);
    expect_eq(32'(v[10:8]), 32'(cmderr), {what, ": cmderr"});
    if (v[10:8] != '0) dm_write(dm::AbstractCS, 32'h700);
  endtask

  task automatic read_reg(input logic [15:0] regno, output logic [31:0] v);
    command(regno, 1'b1, 1'b0, 1'b0, CmderrNone, $sformatf("read of register %04x", regno));
    dm_read(dm::Data0, v);
  endtask

  task automatic write_reg(input logic [15:0] regno, input logic [31:0] v);
    dm_write(dm::Data0, v);
    command(regno, 1'b1, 1'b1, 1'b0, CmderrNone, $sformatf("write of register %04x", regno));
  endtask

  task automatic check_reg(input logic [15:0] regno, input logic [31:0] want, input string what);
    logic [31:0] v;
    read_reg(regno, v);
    expect_eq(v, want, what);
  endtask

  task automatic progbuf(input logic [31:0] p [8]);
    foreach (p[i]) dm_write(dm::dm_csr_e'(8'(dm::ProgBuf0) + 8'(i)), p[i]);
  endtask

  // Memory through s0 and a0, as a debugger does without access to the bus of its own
  task automatic write_mem(input logic [31:0] addr, input logic [31:0] v);
    logic [31:0] s0, a0;
    read_reg(S0, s0);
    read_reg(A0, a0);
    // sw a0, 0(s0); fence.i
    progbuf('{32'h00a4_2023, 32'h0000_100f, Ebreak, Nop, Nop, Nop, Nop, Nop});
    write_reg(S0, addr);
    dm_write(dm::Data0, v);
    command(A0, 1'b1, 1'b1, 1'b1, CmderrNone, "store");
    write_reg(S0, s0);
    write_reg(A0, a0);
  endtask

  task automatic read_mem(input logic [31:0] addr, output logic [31:0] v);
    logic [31:0] s0;
    read_reg(S0, s0);
    progbuf('{32'h0004_2403, Ebreak, Nop, Nop, Nop, Nop, Nop, Nop});  // lw s0, 0(s0)
    dm_write(dm::Data0, addr);
    command(S0, 1'b1, 1'b1, 1'b1, CmderrNone, "load");
    read_reg(S0, v);
    write_reg(S0, s0);
  endtask

  task automatic check_halt(input logic [2:0] cause, input string what);
    logic [31:0] v;
    read_reg(Dcsr, v);
    expect_eq(32'(v[8:6]), 32'(cause), {what, ": cause"});
    expect_eq(32'(v[31:28]), 32'd4, "dcsr version");
  endtask

  task automatic set_step(input bit on);
    logic [31:0] v;
    read_reg(Dcsr, v);
    v[2] = on;
    write_reg(Dcsr, v);
  endtask

  // One step; the core is halted before and after.
  task automatic step(input string what);
    resume();
    wait_halted();
    check_halt(CauseStep, what);
  endtask

  task automatic wait_phase(input logic [31:0] n);
    for (int i = 0; i < 200000 && phase != n && !done; i++) @(posedge clk);
    if (phase != n) $fatal(1, "ERROR: phase %0d not reached, exit code %0d", n, $signed(code));
  endtask

  task automatic wait_random(input int unsigned limit);
    repeat ($urandom() % limit) @(posedge clk);
  endtask

  // Halts at random times. The registers have to come out as they went in: the program checks that.
  task automatic test_random_halts(input int unsigned n);
    logic [31:0] v, w;
    logic [15:0] r;
    int unsigned user = 0, handler = 0, busy = 0;
    // At least n, and until every kind has come up
    for (int unsigned i = 0; i < n || (i < 10 * n && (user == 0 || handler == 0)); i++) begin
      // Every other time the slow memory and the fetch port are so slow that the cache still reads
      // a line after the halt.
      slow_stall = i % 2 == 0 ? 97 : stall;
      wait_random(i % 2 == 0 ? 6000 : 1500);
      dm_write(dm::DMControl, 32'h8000_0001);
      for (int j = 0; j < 20000 && !dut.dbg_own; j++) @(negedge clk);
      if (!dut.line_idle) busy++;
      wait_halted();
      dm_write(dm::DMControl, 32'h0000_0001);
      check_halt(CauseHaltReq, "random halt");
      read_reg(Dcsr, v);
      if (v[1:0] == 2'd0) user++;
      read_reg(Dpc, v);
      if (v >= symbol(0) && v < symbol(10)) handler++;
      // Any register, and those that the debug module uses itself
      foreach (saved[i]) read_reg(Gpr + 16'(i), saved[i]);
      expect_eq(saved[0], '0, "x0");
      repeat (6) begin
        r = Gpr + 16'(1 + $urandom() % 31);
        w = $urandom();
        write_reg(r, w);
        check_reg(r, w, "written register");
        write_reg(r, saved[r[4:0]]);
      end
      write_reg(S0, 32'h1234_5678);
      write_reg(A0, 32'h9abc_def0);
      check_reg(S0, 32'h1234_5678, "s0");
      check_reg(A0, 32'h9abc_def0, "a0");
      write_reg(S0, saved[8]);
      write_reg(A0, saved[10]);
      foreach (saved[i]) check_reg(Gpr + 16'(i), saved[i], "register at the end");
      if ($urandom() % 2 == 0) begin
        set_step(1'b1);
        repeat (1 + $urandom() % 12) begin
          step("random step");
          wait_random(20);
        end
        set_step(1'b0);
      end
      resume();
    end
    slow_stall = stall;
    $display({"%0d or more random halts, %0d in user mode, %0d in the trap handler, ",
              "%0d during a cache read"}, n, user, handler, busy);
    check(user > 0 && handler > 0 && busy > 0,
          "halts in user mode, in the trap handler and during a cache read");
  endtask

  task automatic test_program_buffer();
    logic [31:0] v, w, s0, data;
    data = symbol(10);
    halt();
    read_reg(S0, s0);

    // All eight words, and what follows a transfer
    write_reg(S0, 32'd100);
    progbuf('{8{32'h0014_0413}});                                            // addi s0, s0, 1
    dm_write(dm::ProgBuf7, Ebreak);
    command('0, 1'b0, 1'b0, 1'b1, CmderrNone, "seven instructions");
    check_reg(S0, 32'd107, "seven instructions");
    dm_write(dm::ProgBuf7, 32'h0014_0413);
    dm_write(dm::Data0, 32'h0014_0413);  // what follows would be valid too
    dm_write(dm::Data1, Ebreak);
    command('0, 1'b0, 1'b0, 1'b1, CmderrException, "no EBREAK at the end");
    check_reg(S0, 32'd115, "eight instructions");

    // The address of the program buffer
    progbuf('{Nop, 32'h0000_2417, Ebreak, Nop, Nop, Nop, Nop, Nop});         // auipc s0, 2
    command('0, 1'b0, 1'b0, 1'b1, CmderrNone, "AUIPC");
    check_reg(S0, DmBase + 32'h2364, "AUIPC");

    // Exceptions: s0 is 1 before, and 2 if the program went on
    foreach (bad_insns[i]) begin
      progbuf('{32'h0010_0413, bad_insns[i], 32'h0020_0413, Ebreak, Nop, Nop, Nop, Nop});
      command('0, 1'b0, 1'b0, 1'b1, CmderrException, $sformatf("instruction %08x", bad_insns[i]));
      check_reg(S0, 32'd1, $sformatf("after instruction %08x", bad_insns[i]));
    end

    // Memory, CSRs, WFI
    w = $urandom();
    write_mem(data + 32'd64, w);
    read_mem(data + 32'd64, v);
    expect_eq(v, w, "memory");
    expect_eq(u_fast.mem[(data + 32'd64 - MemBase) >> 2], w, "memory, seen from the bench");
    write_reg(Mscratch, ~w);
    check_reg(Mscratch, ~w, "mscratch");
    progbuf('{32'h1050_0073, 32'h0030_0413, Ebreak, Nop, Nop, Nop, Nop, Nop});
    command('0, 1'b0, 1'b0, 1'b1, CmderrNone, "WFI");
    check_reg(S0, 32'd3, "after WFI");

    // The debug module's memory fails for a while: the core stays halted, and s0 as it is.
    write_reg(S0, 32'h7654_3210);
    repeat (20) begin
      @(negedge clk) dm_deny = 1'b1;
      repeat (200) @(posedge clk);
      wait_random(200);
      @(negedge clk) dm_deny = 1'b0;
      wait_random(200);
      dm_read(dm::AbstractCS, v);
      expect_eq(32'(v[10:8]), 32'(CmderrNone), "cmderr after bus errors");
      check_reg(S0, 32'h7654_3210, "s0 after bus errors");
    end

    write_reg(S0, s0);
    resume();
  endtask

  // A word of one of the program's tables
  function automatic logic [31:0] table_word(int unsigned sym, int unsigned i);
    return u_fast.mem[((symbol(sym) - MemBase) >> 2) + i];
  endfunction

  // If the halted core is in seq (core_dv/zcmp_seq.S), are the registers right for the instruction
  // that comes next? n: the instruction's place in seq, SeqWords if elsewhere.
  localparam int unsigned SeqWords = 8;
  task automatic check_seq(output int unsigned n);
    logic [15:0] regs [5] = '{Sp, A0, A1, S2, S3};
    logic [31:0] pc, want;
    read_reg(Dpc, pc);
    n = SeqWords;
    if (pc < symbol(11) || pc >= symbol(11) + 2 * SeqWords) return;
    n = (pc - symbol(11)) >> 1;
    foreach (regs[i]) begin
      want = table_word(12, i * SeqWords + n);
      if (want == '0) continue;
      check_reg(regs[i], want,
                $sformatf("register %04x before instruction %0d of seq", regs[i], n));
    end
  endtask

  // Halts and single steps among Zcmp instructions
  task automatic test_zcmp();
    logic [31:0] v, pc;
    int unsigned n, in_seq = 0;
    int unsigned hits [SeqWords] = '{default: 0};
    for (int i = 0; i < 1000 && in_seq < 100; i++) begin
      wait_random(200);
      halt();
      check_halt(CauseHaltReq, "halt among Zcmp instructions");
      check_seq(n);
      if (n < SeqWords) begin
        hits[n]++;
        in_seq++;
      end
      resume();
    end
    $display("halts before each instruction of seq: %p", hits);
    check(in_seq == 100, "halts in seq");

    halt();
    read_reg(Dcsr, v);
    write_reg(Dcsr, v | 32'h404);  // single steps; don't count instructions in debug mode
    pc = '0;
    for (int i = 0; i < 200 && pc != symbol(11); i++) begin
      step("step to seq");
      read_reg(Dpc, pc);
    end
    expect_eq(pc, symbol(11), "start of seq");
    for (int unsigned i = 0; i < SeqWords; i++) begin
      check_seq(n);
      expect_eq(n, i, "place in seq");
      write_reg(Minstret, '0);
      step("step in seq");
      check_reg(Minstret, 32'd1, $sformatf("minstret after instruction %0d of seq", i));
      check_reg(Dpc, table_word(13, i), $sformatf("step %0d in seq", i));
    end
    write_reg(Dcsr, v);
    resume();
  endtask

  task automatic debugger_tests();
    logic [31:0] v, w, pc;
    int unsigned n;

    dm_write(dm::DMControl, 32'h0000_0001);
    wait_phase(1);
    test_random_halts(60);
    test_program_buffer();

    // Breakpoints. Each time: off, a step, on again, as OpenOCD does
    halt();
    for (int unsigned i = 0; i < 4; i++) begin
      write_reg(Tselect, i);
      check_reg(Tselect, i, "tselect");
      write_reg(Tdata2, symbol(3 + i));
      write_reg(Tdata1, 32'h2800_104c);  // the debugger's; halt on execution, machine and user mode
    end
    begin
      int unsigned hits [4] = '{default: 0};
      repeat (40) begin
        resume();
        wait_halted();
        check_halt(CauseTrigger, "breakpoint");
        read_reg(Dpc, pc);
        w = '1;
        for (int unsigned i = 0; i < 4; i++) if (pc == symbol(3 + i)) w = i;
        if (w == '1) begin
          expect_eq(pc, symbol(3), "breakpoint's address");
          break;
        end
        hits[w[1:0]]++;
        read_reg(Dcsr, v);
        expect_eq(32'(v[1:0]), w < 2 ? 32'd3 : 32'd0, "privilege at the breakpoint");
        write_reg(Tselect, w);
        write_reg(Tdata1, 32'h2800_0000);
        set_step(1'b1);
        step("step from a breakpoint");
        set_step(1'b0);
        write_reg(Tdata1, 32'h2800_104c);
      end
      $display("breakpoints hit: %p", hits);
      check(hits[0] > 0 && hits[1] > 0 && hits[2] > 0 && hits[3] > 0, "all breakpoints");
    end
    for (int unsigned i = 0; i < 4; i++) begin
      write_reg(Tselect, i);
      write_reg(Tdata1, 32'h2800_0000);
    end
    resume();
    bench_phase = 1;

    // The core waits in WFI
    wait_phase(2);
    repeat (5) begin
      wait_random(200);
      halt();
      check_halt(CauseHaltReq, "halt in WFI");
      resume();
    end
    // Steps over every kind of instruction, with an interrupt waiting
    halt();
    read_reg(Dpc, pc);
    @(negedge clk) raise_irq = 1'b1;
    @(negedge clk) raise_irq = 1'b0;
    write_reg(Dpc, symbol(7));
    set_step(1'b1);
    for (int unsigned i = 16; symbol(i) != 0; i++) begin
      step("step");
      check_reg(Dpc, symbol(i), $sformatf("step %0d", i - 16));
      if (symbol(i) == symbol(0)) write_reg(Dpc, symbol(8) + 32'd4);
    end
    check_reg(Gpr + 16'd6, 32'd6, "t1 after the steps");
    check_reg(Gpr + 16'd28, 32'd5, "t3 after the steps");
    check_reg(Gpr + 16'd10, 32'd0, "a0 after the steps");
    // The trap turned interrupts off.
    read_reg(16'h0300, v);
    write_reg(16'h0300, v | 32'h8);
    write_reg(Dpc, pc);
    set_step(1'b0);
    resume();
    for (int i = 0; i < 20000 && debug_irq; i++) @(posedge clk);
    check(!debug_irq, "the interrupt after the steps");
    bench_phase = 2;
    // More than one: an interrupt just before the WFI doesn't end it. Far apart: the trap handler
    // waits until the interrupt is low.
    for (int i = 0; i < 10 && phase != 3; i++) begin
      repeat (2000) @(posedge clk);
      @(negedge clk) raise_irq = 1'b1;
      @(negedge clk) raise_irq = 1'b0;
    end

    // Changed code
    wait_phase(3);
    wait_random(500);
    halt();
    write_mem(symbol(1), 32'h0020_0513);  // li a0, 2
    read_reg(Dcsr, v);
    write_reg(Dcsr, v | 32'h8000);        // ebreakm, for the next phase
    resume();
    repeat (200) @(posedge clk);
    bench_phase = 3;

    // EBREAK
    wait_halted();
    expect_eq(phase, 32'd4, "phase");
    check_halt(CauseEbreak, "EBREAK");
    repeat (5) begin
      check_reg(Dpc, symbol(2), "EBREAK's address");
      write_reg(Dpc, symbol(2) + 32'd4);
      write_reg(T0, 32'd78);
      resume();
      wait_halted();
      check_halt(CauseEbreak, "EBREAK");
    end
    bench_phase = 4;
    write_reg(Dpc, symbol(2) + 32'd4);
    write_reg(T0, 32'd78);
    resume();

    // PMP and MPRV against the debugger
    wait_phase(5);
    repeat (3) begin
      wait_random(200);
      halt();
      write_mem(symbol(10), 32'h55aa_1234);
      read_mem(symbol(10), v);
      expect_eq(v, 32'h55aa_1234, "memory with a locked PMP");
      resume();
    end
    bench_phase = 5;
    wait_phase(6);
    test_zcmp();
    bench_phase = 6;
    for (int i = 0; i < 20000 && !done; i++) @(posedge clk);
    check(done && code == 0, $sformatf("program exit code %0d", $signed(code)));

    // A reset while halted, and a halt request from before the core is enabled: nothing happens on
    // the bus until then, and the first instruction is still to come.
    halt();
    @(negedge clk);
    rst_n  = 1'b0;
    cpu_en = lc_ctrl_pkg::Off;
    dm_write(dm::DMControl, 32'h8000_0003);  // rv_dm forgets the halt because of its ndmreset
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    dm_write(dm::DMControl, 32'h8000_0001);
    n = fetches;
    for (int i = 0; i < StartCycles; i++) begin
      @(posedge clk);
      if (cored_h2d.a_valid || corei_h2d.a_valid) n++;
    end
    check(n == fetches, "no bus access before pwrmgr enables the core");
    cpu_en = lc_ctrl_pkg::On;
    wait_halted();
    check_reg(Dpc, 32'h0000_8080, "halt after a reset");
    dm_write(dm::DMControl, 32'h0000_0001);
    bench_phase = 0;
    resume();
    wait_phase(1);
    check(alerts[AlertFatalHwErrIdx] == 0, "no hardware alert");

    // An integrity error in a read for the debugger: the core is halted, so there are no others.
    halt();
    @(negedge clk) corrupt_fetch = 1'b1;
    repeat (400) @(negedge clk);
    corrupt_fetch = 1'b0;
    check_stopped("read for the debugger", 32'h2);

    // An error from elsewhere at random times: a read for the debugger that waits has to stay (the
    // check for waiting requests in the bench).
    repeat (15) begin
      dm_write(dm::DMControl, 32'h8000_0001);
      restart();
      wait_halted();
      wait_random(60);
      corrupt_reg = 1'b1;
      access(1'b0, RV_CORE_VEXII_FPGA_INFO_OFFSET, '0, v, 1'b1);
      corrupt_reg = 1'b0;
      repeat (300) @(negedge clk);
    end
    $display("%0d debugger checks", debug_checks);
  endtask
