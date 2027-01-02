// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Runs programs (+prog=<hex>) on Ibex with the parameters that Wren gives it, without the block
// around it (rv_core_ibex), which Pavona tests. For core_dv's programs and its comparison with
// Sail. The memory map is rv_core_kudu_tb's:
//   0x8000_0000  256 KiB memory, 1 cycle; 0x8003_0000 is the debug module's page; fetches from
//                0x8003_8000 (4 KiB) fail
//   0xa000_0000  64 KiB memory, 5 cycles
//   0x8380_0200  bench registers: 210 exit code (0x100: reset, and start again), 220 interrupt
//                and debug request levels {debug, external, timer, software}, 224 the same
//                levels, but after bits 31:4 cycles, 268: 1 after that reset
// Options: +icache=0/1, +stall=<percent>. Writes trace_ibex_core.log, in the format that
// core_dv/spike/spike_trace.cc describes, with the cause of an exception always 0.

`timescale 1ns / 1ps

module rv_core_ibex_tb;
  import ibex_pkg::*;

  localparam logic [31:0] MemBase  = 32'h8000_0000;
  localparam logic [31:0] SlowBase = 32'ha000_0000;
  localparam logic [31:0] RegBase  = 32'h8380_0000;
  localparam logic [31:0] BootBase = MemBase + 32'h8000;
  localparam logic [31:0] DmBase   = MemBase + 32'h3_0000;

  // The clock inside is off during a reset, so only an edge of rst_n resets the core.
  logic clk = 1'b0, rst_n = 1'b1;
  always #10 clk = !clk;

  int unsigned errors = 0, stall = 0;
  task automatic fail(input string what);
    $display("ERROR: %s", what);
    errors++;
  endtask

  /////////
  // DUT //
  /////////

  // After a reset the PMP allows the 2 KiB with the first instruction, and the bench's registers:
  // entries 2 and 11, as in Wren (ibex_pmp_reset_pkg).
  typedef pmp_cfg_t    pmp_cfgs_t[16];
  typedef logic [33:0] pmp_addrs_t[16];
  function automatic pmp_cfgs_t pmp_cfg_rst();
    pmp_cfgs_t cfgs = '{default: '0};
    cfgs[2]  = '{lock: 1'b1, mode: PMP_MODE_NAPOT, exec: 1'b1, write: 1'b0, read: 1'b1};
    cfgs[11] = '{lock: 1'b1, mode: PMP_MODE_TOR, exec: 1'b0, write: 1'b1, read: 1'b1};
    return cfgs;
  endfunction
  function automatic pmp_addrs_t pmp_addr_rst();
    pmp_addrs_t addrs = '{default: '0};
    addrs[2]  = {2'b00, BootBase + 32'h3fc};
    addrs[10] = {2'b00, RegBase};
    addrs[11] = {2'b00, RegBase + 32'h1000};
    return addrs;
  endfunction

  logic        instr_req, instr_gnt, instr_rvalid, instr_rerr;
  logic [31:0] instr_addr, instr_rdata;
  logic        data_req, data_gnt, data_rvalid, data_rerr, data_we;
  logic [3:0]  data_be;
  logic [31:0] data_addr, data_wdata, data_rdata;
  logic [3:0]  levels = '0;
  logic        alert_minor, alert_major_internal, alert_major_bus;

  logic        rvfi_valid, rvfi_trap, rvfi_intr, rvfi_expanded, rvfi_expanded_last;
  logic [31:0] rvfi_insn, rvfi_rd_wdata, rvfi_pc, rvfi_mem_addr, rvfi_mem_wdata;
  logic [15:0] rvfi_expanded_insn;
  logic [4:0]  rvfi_rd;
  logic [3:0]  rvfi_wmask;

  ibex_top #(
    .DmBaseAddr      (DmBase),
    .DmAddrMask      (32'h0000_0fff),
    .DmHaltAddr      (DmBase + 32'h800),
    .DmExceptionAddr (DmBase + 32'h808),
    .PMPEnable       (1'b1),
    .PMPGranularity  (0),
    .PMPNumRegions   (16),
    .MHPMCounterNum  (2),
    .MHPMCounterWidth(32),
    .PMPRstCfg       (pmp_cfg_rst()),
    .PMPRstAddr      (pmp_addr_rst()),
    .PMPRstMsecCfg   ('{rlb: 1'b1, mmwp: 1'b1, mml: 1'b0}),
    .RV32M           (RV32MSingleCycle),
    .RV32B           (RV32BOTEarlGrey),
    .RV32ZC          (RV32ZcaZcbZcmp),
    .RegFile         (RegFileFF),
    .BranchTargetALU (1'b1),
    .WritebackStage  (1'b1),
    .ICache          (1'b1),
    .DbgTriggerEn    (1'b1),
    .DbgHwBreakNum   (4)
  ) dut (
    .clk_i                       (clk),
    .rst_ni                      (rst_n),
    .test_en_i                   (1'b0),
    .ram_cfg_icache_tag_i        ('0),
    .ram_cfg_rsp_icache_tag_o    (),
    .ram_cfg_icache_data_i       ('0),
    .ram_cfg_rsp_icache_data_o   (),
    .hart_id_i                   (32'd5),
    .boot_addr_i                 (BootBase),
    .instr_req_o                 (instr_req),
    .instr_gnt_i                 (instr_gnt),
    .instr_rvalid_i              (instr_rvalid),
    .instr_addr_o                (instr_addr),
    .instr_rdata_i               (instr_rdata),
    .instr_rdata_intg_i          ('0),
    .instr_err_i                 (instr_rerr),
    .data_req_o                  (data_req),
    .data_gnt_i                  (data_gnt),
    .data_rvalid_i               (data_rvalid),
    .data_we_o                   (data_we),
    .data_be_o                   (data_be),
    .data_addr_o                 (data_addr),
    .data_wdata_o                (data_wdata),
    .data_wdata_intg_o           (),
    .data_rdata_i                (data_rdata),
    .data_rdata_intg_i           ('0),
    .data_err_i                  (data_rerr),
    .irq_software_i              (levels[0]),
    .irq_timer_i                 (levels[1]),
    .irq_external_i              (levels[2]),
    .irq_fast_i                  ('0),
    .irq_nm_i                    (1'b0),
    .scramble_key_valid_i        (1'b1),
    .scramble_key_i              ('0),
    .scramble_nonce_i            ('0),
    .scramble_req_o              (),
    .debug_req_i                 (levels[3]),
    .crash_dump_o                (),
    .double_fault_seen_o         (),
    .rvfi_valid                  (rvfi_valid),
    .rvfi_order                  (),
    .rvfi_insn                   (rvfi_insn),
    .rvfi_trap                   (rvfi_trap),
    .rvfi_halt                   (),
    .rvfi_intr                   (rvfi_intr),
    .rvfi_mode                   (),
    .rvfi_ixl                    (),
    .rvfi_rs1_addr               (),
    .rvfi_rs2_addr               (),
    .rvfi_rs3_addr               (),
    .rvfi_rs1_rdata              (),
    .rvfi_rs2_rdata              (),
    .rvfi_rs3_rdata              (),
    .rvfi_rd_addr                (rvfi_rd),
    .rvfi_rd_wdata               (rvfi_rd_wdata),
    .rvfi_pc_rdata               (rvfi_pc),
    .rvfi_pc_wdata               (),
    .rvfi_mem_addr               (rvfi_mem_addr),
    .rvfi_mem_rmask              (),
    .rvfi_mem_wmask              (rvfi_wmask),
    .rvfi_mem_rdata              (),
    .rvfi_mem_wdata              (rvfi_mem_wdata),
    .rvfi_ext_pre_mip            (),
    .rvfi_ext_post_mip           (),
    .rvfi_ext_nmi                (),
    .rvfi_ext_nmi_int            (),
    .rvfi_ext_debug_req          (),
    .rvfi_ext_debug_mode         (),
    .rvfi_ext_rf_wr_suppress     (),
    .rvfi_ext_mcycle             (),
    .rvfi_ext_mhpmcounters       (),
    .rvfi_ext_mhpmcountersh      (),
    .rvfi_ext_ic_scr_key_valid   (),
    .rvfi_ext_irq_valid          (),
    .rvfi_ext_expanded_insn_valid(rvfi_expanded),
    .rvfi_ext_expanded_insn      (rvfi_expanded_insn),
    .rvfi_ext_expanded_insn_last (rvfi_expanded_last),
    .fetch_enable_i              (IbexMuBiOn),
    .alert_minor_o               (alert_minor),
    .alert_major_internal_o      (alert_major_internal),
    .alert_major_bus_o           (alert_major_bus),
    .core_sleep_o                (),
    .scan_rst_ni                 (1'b1),
    .lockstep_cmp_en_o           (),
    .data_req_shadow_o           (),
    .data_we_shadow_o            (),
    .data_be_shadow_o            (),
    .data_addr_shadow_o          (),
    .data_wdata_shadow_o         (),
    .data_wdata_intg_shadow_o    (),
    .instr_req_shadow_o          (),
    .instr_addr_shadow_o         ()
  );

  //////////////////////////////
  // Memories, bench registers //
  //////////////////////////////

  logic [31:0] fast [2**16], slow [2**14];
  logic [31:0] i_data, d_data;
  logic        i_err, d_err, i_slow, d_slow, d_reg;
  logic [31:0] code = '1, again = '0;
  logic [3:0]  later_levels = '0;
  logic [3:0]  levels_now, levels_later;
  logic [27:0] later = '0;
  logic        done = 1'b0;

  // A debug request stays until debug mode starts. If it went away earlier, dcsr's cause could be
  // 0: a known fault, which a comment in ibex_controller.sv describes.
  always_comb begin
    levels_now   = data_wdata[3:0];
    levels_later = later_levels;
    if (levels[3] && !dut.u_ibex_core.debug_mode) begin
      levels_now[3]   = 1'b1;
      levels_later[3] = 1'b1;
    end
  end

  always_comb begin
    i_slow = instr_addr[31:16] == SlowBase[31:16];
    i_data = i_slow ? slow[instr_addr[15:2]] : fast[instr_addr[17:2]];
    i_err  = !i_slow &&
        (instr_addr[31:18] != MemBase[31:18] || instr_addr[17:12] == 6'h38);
    d_slow = data_addr[31:16] == SlowBase[31:16];
    d_reg  = data_addr[31:12] == RegBase[31:12];
    d_err  = !d_slow && !d_reg && data_addr[31:18] != MemBase[31:18];
    d_data = d_slow ? slow[data_addr[15:2]] : fast[data_addr[17:2]];
    if (d_reg) begin
      unique case ({data_addr[11:2], 2'b00})
        12'h220: d_data = 32'(levels);
        12'h268: d_data = again;
        default: d_data = '0;
      endcase
    end
  end

  ibex_mem_port u_instr (
    .clk_i(clk), .rst_ni(rst_n), .stall_i(stall),
    .req_i(instr_req), .gnt_o(instr_gnt), .rvalid_o(instr_rvalid), .rdata_o(instr_rdata),
    .err_o(instr_rerr), .data_i(i_data), .err_i(i_err), .latency_i(i_slow ? 5 : 1)
  );
  ibex_mem_port u_data (
    .clk_i(clk), .rst_ni(rst_n), .stall_i(stall),
    .req_i(data_req), .gnt_o(data_gnt), .rvalid_o(data_rvalid), .rdata_o(data_rdata),
    .err_o(data_rerr), .data_i(d_data), .err_i(d_err), .latency_i(d_slow ? 5 : 1)
  );

  always_ff @(posedge clk) begin
    if (later != '0) later <= later - 1'b1;
    if (later == 28'd1) levels <= levels_later;
    if (rst_n && data_req && data_gnt && data_we && !d_err) begin
      for (int i = 0; i < 4; i++) begin
        if (data_be[i] && d_slow) slow[data_addr[15:2]][8*i+:8] <= data_wdata[8*i+:8];
        if (data_be[i] && !d_slow && !d_reg) begin
          fast[data_addr[17:2]][8*i+:8] <= data_wdata[8*i+:8];
        end
      end
      if (d_reg) begin
        unique case ({data_addr[11:2], 2'b00})
          12'h210: begin
            code <= data_wdata;
            done <= 1'b1;
          end
          12'h220: levels <= levels_now;
          12'h224: {later, later_levels} <= data_wdata;
          default: ;
        endcase
      end
    end
    if (rst_n && (alert_minor || alert_major_internal || alert_major_bus)) begin
      fail($sformatf("alert at %0t", $time));
    end
  end

  ///////////
  // Trace //
  ///////////

  int file;
  initial file = $fopen("trace_ibex_core.log", "w");
  final $fclose(file);

  // rvfi_mem_rmask is also set for instructions that don't load.
  logic is_load;
  always_comb begin
    unique casez (rvfi_insn)
      32'b???????_?????_?????_???_?????_0000011: is_load = 1'b1;
      32'b????????_????????_010_???_???_??_???_00: is_load = 1'b1;    // c.lw
      32'b????????_????????_100_00?_???_??_???_00: is_load = 1'b1;    // c.lbu, c.lhu, c.lh
      32'b????????_????????_010_?_?????_?????_10: is_load = 1'b1;     // c.lwsp
      default: is_load = 1'b0;
    endcase
  end

  // An interrupt goes into the trace before its handler's first instruction, so after all that the
  // core finished before it. What was pending is noted when the core chooses one of them:
  // rvfi_ext_pre_mip can be a cycle older.
  logic        irq_taken, irq_noted = 1'b0;
  logic [31:0] irq_mip = '0;
  logic [4:0]  irq_cause = '0;
  assign irq_taken = dut.u_ibex_core.csr_save_cause && dut.u_ibex_core.exc_cause.irq_ext;

  // The same for the start of debug mode. An interrupt noted before is also earlier.
  logic        debug_taken, debug_noted = 1'b0, debug_first;
  logic [2:0]  debug_cause = '0;
  assign debug_taken = dut.u_ibex_core.debug_csr_save;
  assign debug_first = debug_noted && rvfi_valid && rvfi_pc == DmBase + 32'h800;

  always @(posedge clk) begin
    if (rst_n && debug_taken) begin
      debug_noted <= 1'b1;
      debug_cause <= dut.u_ibex_core.debug_cause;
    end
    if (rst_n && irq_taken) begin
      irq_noted <= 1'b1;
      irq_mip   <= {20'b0, levels[2], 3'b0, levels[1], 3'b0, levels[0], 3'b0};
      irq_cause <= dut.u_ibex_core.exc_cause.lower_cause;
    end
    if (rst_n && rvfi_valid && (rvfi_intr || debug_first) && irq_noted) begin
      $fwrite(file, "N %h %0d\n", irq_mip, irq_cause);
      irq_noted <= 1'b0;
    end
    if (rst_n && debug_first) begin
      $fwrite(file, "D %0d\n", debug_cause);
      debug_noted <= 1'b0;
    end
    if (rst_n && rvfi_valid) begin
      // The steps of a Zcmp instruction all have its address. Each but the last ends in "...".
      $fwrite(file, "%s %h %h", rvfi_trap ? "T" : "I", rvfi_pc,
              rvfi_expanded ? 32'(rvfi_expanded_insn) : rvfi_insn);
      if (rvfi_trap) begin
        $fwrite(file, " 0");
      end else begin
        if (rvfi_rd != '0) $fwrite(file, " x%0d=%h", rvfi_rd, rvfi_rd_wdata);
        if (is_load) $fwrite(file, " load %h", rvfi_mem_addr);
        if (rvfi_wmask != '0) begin
          $fwrite(file, " store %h %0d %h", rvfi_mem_addr, $countones(rvfi_wmask),
                  rvfi_mem_wdata & (32'hffff_ffff >> (32 - 8 * $countones(rvfi_wmask))));
        end
        if (rvfi_expanded && !rvfi_expanded_last) $fwrite(file, " ...");
      end
      $fwrite(file, "\n");
    end
  end

  // An interrupt that is enabled is taken soon. Not compared with a model, which can't know when.
  localparam int unsigned IrqLimit = 4;  // instructions that finish before it
  int unsigned irq_waits = 0, irq_waited = 0;
  always @(posedge clk) begin
    if (!rst_n || irq_taken || !dut.u_ibex_core.irq_pending_o || dut.u_ibex_core.debug_mode ||
        !(dut.u_ibex_core.csr_mstatus_mie || dut.u_ibex_core.priv_mode_id == PRIV_LVL_U)) begin
      irq_waits <= 0;
    end else if (rvfi_valid && !(rvfi_expanded && !rvfi_expanded_last)) begin
      irq_waits <= irq_waits + 1;
      if (irq_waits + 1 > irq_waited) irq_waited <= irq_waits + 1;
      if (irq_waits == IrqLimit) fail($sformatf("an interrupt isn't taken at %0t", $time));
    end
  end

  // The same for debug requests, which also go before interrupts.
  localparam int unsigned DebugLimit = 4;
  int unsigned debug_waits = 0, debug_waited = 0;
  logic [1:0]  debug_req_q = '0;  // the core decides one cycle before it takes an interrupt
  always @(posedge clk) begin
    // In the middle of a Zcmp instruction Ibex takes only interrupts.
    debug_req_q <= {debug_req_q[0], levels[3] && !dut.u_ibex_core.debug_mode &&
                    !(dut.u_ibex_core.instr_gets_expanded_id inside
                      {INSTR_EXPANDED, INSTR_EXPANDED_COMMIT})};
    if (rst_n && irq_taken && debug_req_q == 2'b11) begin
      fail($sformatf("an interrupt goes before a debug request at %0t", $time));
    end
    if (!rst_n || debug_taken || !levels[3] || dut.u_ibex_core.debug_mode) begin
      debug_waits <= 0;
    end else if (rvfi_valid && !(rvfi_expanded && !rvfi_expanded_last)) begin
      debug_waits <= debug_waits + 1;
      if (debug_waits + 1 > debug_waited) debug_waited <= debug_waits + 1;
      if (debug_waits == DebugLimit) fail($sformatf("a debug request isn't taken at %0t", $time));
    end
  end

  //////////
  // Test //
  //////////

  int unsigned icache = 1;

  task automatic start();
    @(negedge clk) rst_n = 1'b0;
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    // As if the first instruction had written cpuctrlsts: Sail doesn't have that register.
    @(negedge clk) dut.u_ibex_core.cs_registers_i.u_cpuctrlsts_part_csr.rdata_q[0] = icache[0];
  endtask

  initial begin
    string prog;
    int unsigned cycles = 0;
    int unsigned limit = 8_000_000;

    void'($value$plusargs("stall=%d", stall));
    void'($value$plusargs("icache=%d", icache));
    for (int i = 0; i < 2**16; i++) fast[i] = '0;
    for (int i = 0; i < 2**14; i++) slow[i] = '0;
    if (!$value$plusargs("prog=%s", prog)) $fatal(1, "no +prog");
    $readmemh(prog, fast);
    start();
    forever begin
      while (!done && cycles < limit) begin
        @(posedge clk);
        cycles++;
      end
      if (code != 32'h100 || again != '0) break;
      again = 32'd1;
      done  = 1'b0;
      start();
    end
    repeat (20) @(posedge clk);
    if (!done || code != '0) fail("the program fails");
    $display("program exit code %0d after %0d cycles", $signed(code), cycles);
    $display("interrupts waited for up to %0d instructions", irq_waited);
    $display("debug requests waited for up to %0d instructions", debug_waited);
    if (errors == 0) $display("PASS");
    else $display("FAIL: %0d errors", errors);
    $finish;
  end
endmodule
