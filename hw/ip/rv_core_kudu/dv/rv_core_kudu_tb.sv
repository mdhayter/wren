// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Unit test of rv_core_kudu (run.sh, Verilator --binary --timing). The core runs a program
// (+prog=<hex>) from TL-UL memories; the bench, a second host on the block's registers, checks what
// software can't:
// - no fetch leaves the block before pwrmgr enables it;
// - a loop in the cache doesn't read the bus;
// - the core is never reported asleep with an access on a bus, or for long after something wakes
//   it;
// - an integrity error in a fetch response, a data response or a register access: alert,
//   ERR_STATUS and no more fetches.
// Memory map:
//   0x8000_0000  256 KiB memory, 1 cycle; 0x8003_0000 is the debug module's page; fetches from
//                0x8003_8000 (4 KiB) fail, and of the word 0x8003_0304, as in rv_dm: its jump at
//                0x300 has nothing after it
//   0xa000_0000  64 KiB memory, 5 cycles
//   0x8380_0200  bench registers: 200 character out, 210 exit code, 220 interrupt and debug
//                request levels {debug, external, timer, software}, 224 the same levels, but after
//                bits 31:4 cycles, 228 how often the core fell asleep, 230/234/238 alerts seen,
//                23c store the crash dump after so many cycles, 240 to 25c its words, in rstmgr's
//                order; reading 23c: is there a crash dump (CrashDump).
//                260 after 100 cycles, hold the data port's responses back for 300, and store the
//                crash dump meanwhile
//                264 does a double fault stop the core (HaltDoubleFault). For test_halt.S: 268
//                which scenario (test_smepmp.S: 1 after its reset), 26c counts writes,
//                270 to 27c address and PC of the first and the second exception
//   0x411f_0000  the block's registers
// Options: +icache=0/1 (ICACHE_CTRL before the start), +stall=<percent>. +halt=1: the program is
// test_halt.S.

`timescale 1ns / 1ps

module rv_core_kudu_tb;
  import tlul_pkg::*;
  import rv_core_kudu_reg_pkg::*;

  localparam logic [31:0] MemBase  = 32'h8000_0000;
  localparam logic [31:0] SlowBase = 32'ha000_0000;
  localparam logic [31:0] RegBase  = 32'h8380_0000;
  localparam logic [31:0] CfgBase  = 32'h411f_0000;
  localparam logic [31:0] FpgaInfo = 32'hcafe_1234;

  logic clk = 1'b0, rst_n = 1'b0;
  always #10 clk = !clk;

  int unsigned errors = 0, stall = 0;
  task automatic fail(input string what);
    $display("ERROR: %s", what);
    errors++;
  endtask

  task automatic check(input bit ok, input string what);
    if (ok) begin
      $display("ok: %s", what);
    end else begin
      fail(what);
    end
  endtask

  /////////
  // DUT //
  /////////

  tl_h2d_t corei_h2d, cored_h2d, cored_h2d_xbar, cfg_h2d, cfg_h2d_raw;
  tl_d2h_t corei_d2h, corei_d2h_raw, cored_d2h, cored_d2h_xbar, cfg_d2h;
  prim_alert_pkg::alert_rx_t [NumAlerts-1:0] alert_rx;
  prim_alert_pkg::alert_tx_t [NumAlerts-1:0] alert_tx;
  logic [3:0]          levels = '0, poke = '0;  // poke: also raised, by the bench
  rv_core_ibex_pkg::cpu_pwrmgr_t pwrmgr;
  rv_core_ibex_pkg::cpu_crash_dump_t crash_dump;
  lc_ctrl_pkg::lc_tx_t cpu_en = lc_ctrl_pkg::Off;
  logic                corrupt_fetch = 1'b0, corrupt_data = 1'b0, corrupt_reg = 1'b0;

  // After a reset the PMP allows the 2 KiB with the first instruction, and the bench's registers:
  // entries 2 and 11, as in Wren (ibex_pmp_reset_pkg).
  localparam logic [31:0] BootBase = MemBase + 32'h8000;
  typedef ibex_pkg::pmp_cfg_t pmp_cfgs_t[16];
  typedef logic [33:0]        pmp_addrs_t[16];
  function automatic pmp_cfgs_t pmp_cfg_rst();
    pmp_cfgs_t cfgs = '{default: '0};
    cfgs[2]  = '{lock: 1'b1, mode: ibex_pkg::PMP_MODE_NAPOT, exec: 1'b1, write: 1'b0, read: 1'b1};
    cfgs[11] = '{lock: 1'b1, mode: ibex_pkg::PMP_MODE_TOR, exec: 1'b0, write: 1'b1, read: 1'b1};
    return cfgs;
  endfunction
  function automatic pmp_addrs_t pmp_addr_rst();
    pmp_addrs_t addrs = '{default: '0};
    addrs[2]  = {2'b00, BootBase + 32'h3fc};
    addrs[10] = {2'b00, RegBase};
    addrs[11] = {2'b00, RegBase + 32'h1000};
    return addrs;
  endfunction

  rv_core_kudu #(
    .DmBaseAddr     (32'h8003_0000),
    .DmAddrMask     (32'h0000_0fff),
    .DmHaltAddr     (32'h8003_0800),
    .DmExceptionAddr(32'h8003_0808),
    .RetPredictBase (MemBase),
    .RetPredictLimit(32'ha001_0000),
    .PipeLine       (`PIPELINE),
    .PMPEnable      (1'b1),
    .PMPRstCfg      (pmp_cfg_rst()),
    .PMPRstAddr     (pmp_addr_rst()),
    .PMPRstMsecCfg  ('{rlb: 1'b1, mmwp: 1'b1, mml: 1'b0}),
    .CrashDump      (`CRASH_DUMP),
    .HaltDoubleFault(`HALT)
  ) dut (
    .clk_i          (clk),
    .rst_ni         (rst_n),
    .hart_id_i      (32'd5),
    .boot_addr_i    (BootBase),
    .corei_tl_h_o   (corei_h2d),
    .corei_tl_h_i   (corei_d2h),
    .cored_tl_h_o   (cored_h2d),
    .cored_tl_h_i   (cored_d2h),
    .irq_software_i (levels[0] || poke[0]),
    .irq_timer_i    (levels[1] || poke[1]),
    .irq_external_i (levels[2] || poke[2]),
    .debug_req_i    (levels[3] || poke[3]),
    .pwrmgr_cpu_en_i(cpu_en),
    .crash_dump_o   (crash_dump),
    .pwrmgr_o       (pwrmgr),
    .cfg_tl_d_i     (cfg_h2d),
    .cfg_tl_d_o     (cfg_d2h),
    .fpga_info_i    (FpgaInfo),
    .alert_rx_i     (alert_rx),
    .alert_tx_o     (alert_tx)
  );

  // Break the integrity of fetch responses, data responses or register accesses, on request.
  always_comb begin
    corei_d2h = corei_d2h_raw;
    if (corrupt_fetch) corei_d2h.d_user.rsp_intg[0] = !corei_d2h_raw.d_user.rsp_intg[0];
  end

  // Stall the data port here: the crossbar's FIFOs always have room for its one request.
  logic d_go = 1'b1;
  logic [8:0] hold_cnt = '0;  // for the last 300 cycles, no response gets through
  logic hold;
  assign hold = hold_cnt inside {[9'd1:9'd300]};
  always_ff @(posedge clk) d_go <= ($urandom() % 100) >= stall;
  always_comb begin
    cored_h2d_xbar         = cored_h2d;
    cored_h2d_xbar.a_valid = cored_h2d.a_valid && d_go;
    cored_d2h              = cored_d2h_xbar;
    cored_d2h.a_ready      = cored_d2h_xbar.a_ready && d_go;
    if (hold) begin
      cored_h2d_xbar.d_ready = 1'b0;
      cored_d2h.d_valid      = 1'b0;
    end
    if (corrupt_data) cored_d2h.d_user.rsp_intg[0] = !cored_d2h_xbar.d_user.rsp_intg[0];
    cfg_h2d                = cfg_h2d_raw;
    if (corrupt_reg) cfg_h2d.a_user.cmd_intg[0] = !cfg_h2d_raw.a_user.cmd_intg[0];
  end

  //////////////
  // Crossbar //
  //////////////

  tl_h2d_t i_h2d [2], d_h2d [4], fast_h2d [2], slow_h2d [2], cfgs_h2d [2], bench_h2d;
  tl_d2h_t i_d2h [2], d_d2h [4], fast_d2h [2], slow_d2h [2], cfgs_d2h [2], bench_d2h;
  tl_h2d_t fast_m_h2d, slow_m_h2d;
  tl_d2h_t fast_m_d2h, slow_m_d2h;
  logic [1:0] i_sel;
  logic [2:0] d_sel;

  always_comb begin
    i_sel = 2'd2;  // no such device: error response
    if (corei_h2d.a_address[31:18] == MemBase[31:18])  i_sel = 2'd0;
    if (corei_h2d.a_address[31:16] == SlowBase[31:16]) i_sel = 2'd1;
    d_sel = 3'd4;
    if (cored_h2d.a_address[31:18] == MemBase[31:18])  d_sel = 3'd0;
    if (cored_h2d.a_address[31:16] == SlowBase[31:16]) d_sel = 3'd1;
    if (cored_h2d.a_address[31:12] == RegBase[31:12])  d_sel = 3'd2;
    if (cored_h2d.a_address[31:8]  == CfgBase[31:8])   d_sel = 3'd3;
  end

  tlul_socket_1n #(.N(2)) u_i_1n (
    .clk_i(clk), .rst_ni(rst_n), .tl_h_i(corei_h2d), .tl_h_o(corei_d2h_raw),
    .tl_d_o(i_h2d), .tl_d_i(i_d2h), .dev_select_i(i_sel)
  );
  tlul_socket_1n #(.N(4)) u_d_1n (
    .clk_i(clk), .rst_ni(rst_n), .tl_h_i(cored_h2d_xbar), .tl_h_o(cored_d2h_xbar),
    .tl_d_o(d_h2d), .tl_d_i(d_d2h), .dev_select_i(d_sel)
  );

  assign fast_h2d[0] = i_h2d[0];
  assign fast_h2d[1] = d_h2d[0];
  assign slow_h2d[0] = i_h2d[1];
  assign slow_h2d[1] = d_h2d[1];
  assign cfgs_h2d[0] = d_h2d[3];
  assign cfgs_h2d[1] = bench_h2d;
  assign i_d2h[0]    = fast_d2h[0];
  assign i_d2h[1]    = slow_d2h[0];
  assign d_d2h[0]    = fast_d2h[1];
  assign d_d2h[1]    = slow_d2h[1];
  assign d_d2h[3]    = cfgs_d2h[0];
  assign bench_d2h   = cfgs_d2h[1];

  tlul_socket_m1 #(.M(2)) u_fast_m1 (
    .clk_i(clk), .rst_ni(rst_n), .tl_h_i(fast_h2d), .tl_h_o(fast_d2h),
    .tl_d_o(fast_m_h2d), .tl_d_i(fast_m_d2h)
  );
  tlul_socket_m1 #(.M(2)) u_slow_m1 (
    .clk_i(clk), .rst_ni(rst_n), .tl_h_i(slow_h2d), .tl_h_o(slow_d2h),
    .tl_d_o(slow_m_h2d), .tl_d_i(slow_m_d2h)
  );
  tlul_socket_m1 #(.M(2)) u_cfg_m1 (
    .clk_i(clk), .rst_ni(rst_n), .tl_h_i(cfgs_h2d), .tl_h_o(cfgs_d2h),
    .tl_d_o(cfg_h2d_raw), .tl_d_i(cfg_d2h)
  );

  tl_mem #(.Aw(16), .Lat(1), .FetchErrBase(32'h8003_8000), .FetchErrWord(32'h8003_0304)) u_fast (
    .clk_i(clk), .rst_ni(rst_n), .stall_i(stall), .tl_i(fast_m_h2d), .tl_o(fast_m_d2h)
  );
  tl_mem #(.Aw(14), .Lat(5)) u_slow (
    .clk_i(clk), .rst_ni(rst_n), .stall_i(stall), .tl_i(slow_m_h2d), .tl_o(slow_m_d2h)
  );

  /////////////////////
  // Bench registers //
  /////////////////////

  int unsigned alerts [NumAlerts];
  int unsigned sleeps = 0;
  logic [3:0]  later_levels = '0;
  logic [27:0] later = '0;
  logic [31:0] dump_later = '0;
  logic [7:0][31:0] dump = '0;
  logic [3:0][31:0] expected = '0;
  int unsigned scenario = 0, marks = 0;
  logic        r_req, r_we, r_rvalid = 1'b0, done = 1'b0;
  logic [9:0]  r_addr;
  logic [31:0] r_wdata, r_rdata = '0, code = '1;

  tlul_adapter_sram #(
    .SramAw(10), .SramDw(32), .Outstanding(1), .ByteAccess(1), .CmdIntgCheck(1),
    .EnableRspIntgGen(1), .EnableDataIntgGen(1)
  ) u_regs (
    .clk_i(clk), .rst_ni(rst_n), .tl_i(d_h2d[2]), .tl_o(d_d2h[2]),
    .en_ifetch_i(prim_mubi_pkg::MuBi4False), .req_o(r_req), .req_type_o(), .gnt_i(1'b1),
    .we_o(r_we), .addr_o(r_addr), .wdata_o(r_wdata), .wmask_o(), .intg_error_o(), .user_rsvd_o(),
    .rdata_i(r_rdata), .rvalid_i(r_rvalid), .rerror_i(2'b00), .compound_txn_in_progress_o(),
    .readback_en_i(prim_mubi_pkg::MuBi4False), .readback_error_o(), .wr_collision_i(1'b0),
    .write_pending_i(1'b0)
  );

  always_ff @(posedge clk) begin
    r_rvalid <= r_req && !r_we;
    unique case ({r_addr, 2'b00})
      12'h220: r_rdata <= 32'(levels);
      12'h228: r_rdata <= sleeps;
      12'h230: r_rdata <= alerts[AlertFatalSwErrIdx];
      12'h234: r_rdata <= alerts[AlertRecovSwErrIdx];
      12'h238: r_rdata <= alerts[AlertFatalHwErrIdx];
      12'h23c: r_rdata <= 32'(`CRASH_DUMP);
      12'h240, 12'h244, 12'h248, 12'h24c, 12'h250, 12'h254, 12'h258, 12'h25c: begin
        r_rdata <= dump[r_addr[2:0]];
      end
      12'h264: r_rdata <= 32'(`HALT);
      12'h268: r_rdata <= scenario;
      default: r_rdata <= '0;
    endcase
    if (dump_later != '0) dump_later <= dump_later - 1'b1;
    if (hold_cnt != '0) hold_cnt <= hold_cnt - 1'b1;
    if (dump_later == 32'd1 || hold_cnt == 9'd100) dump <= 256'(crash_dump);
    if (later != '0) later <= later - 1'b1;
    if (later == 28'd1) levels <= later_levels;
    if (r_req && r_we) begin
      unique case ({r_addr, 2'b00})
        12'h200: $write("%c", r_wdata[7:0]);
        12'h210: begin
          code <= r_wdata;
          done <= 1'b1;
        end
        12'h220: levels <= r_wdata[3:0];
        12'h224: {later, later_levels} <= r_wdata;
        12'h23c: dump_later <= r_wdata;
        12'h260: hold_cnt <= 9'd400;
        12'h26c: marks <= marks + 1;
        12'h270, 12'h274, 12'h278, 12'h27c: expected[r_addr[1:0]] <= r_wdata;
        default: ;
      endcase
    end
  end

  ////////////
  // Alerts //
  ////////////

  for (genvar i = 0; i < NumAlerts; i++) begin : gen_alert_rx
    logic alert, integ_fail;
    prim_alert_receiver #(.AsyncOn(1'b1)) u_rx (
      .clk_i(clk), .rst_ni(rst_n), .init_trig_i(prim_mubi_pkg::MuBi4False), .ping_req_i(1'b0),
      .ping_ok_o(), .integ_fail_o(integ_fail), .alert_o(alert),
      .alert_rx_o(alert_rx[i]), .alert_tx_i(alert_tx[i])
    );
    always_ff @(posedge clk) begin
      if (!rst_n) alerts[i] <= 0;
      else if (alert) alerts[i] <= alerts[i] + 1;
      if (rst_n && integ_fail) begin
        fail($sformatf("alert %0d integrity", i));
      end
    end
  end

  /////////////////////////////////////////
  // The bench as a host on the registers //
  /////////////////////////////////////////

  logic        h_req = 1'b0, h_we = 1'b0, h_gnt, h_valid, h_err;
  logic [31:0] h_addr = '0, h_wdata = '0, h_rdata;

  tlul_adapter_host #(.MAX_REQS(1), .EnableDataIntgGen(1), .EnableRspDataIntgCheck(1)) u_host (
    .clk_i(clk), .rst_ni(rst_n), .req_i(h_req), .gnt_o(h_gnt), .addr_i(h_addr), .we_i(h_we),
    .wdata_i(h_wdata), .wdata_intg_i('0), .be_i(4'hf), .instr_type_i(prim_mubi_pkg::MuBi4False),
    .user_rsvd_i('0), .valid_o(h_valid), .rdata_o(h_rdata), .rdata_intg_o(), .err_o(h_err),
    .intg_err_o(), .tl_o(bench_h2d), .tl_i(bench_d2h)
  );

  task automatic access(input bit we, input logic [CfgAw-1:0] offset, input logic [31:0] wdata,
                        output logic [31:0] rdata, input bit err = 1'b0);
    @(negedge clk);
    h_req   = 1'b1;
    h_we    = we;
    h_addr  = CfgBase + 32'(offset);
    h_wdata = wdata;
    do @(posedge clk); while (!h_gnt);
    @(negedge clk);
    h_req = 1'b0;
    while (!h_valid) @(negedge clk);
    rdata = h_rdata;
    check(h_err == err, $sformatf("bench access to register %02x%s", offset, err ? " fails" : ""));
  endtask

  // TL-UL does not allow a request to be withdrawn or changed while it waits. This looks at
  // the block's outputs, after the bus FIFOs; its assertions look before them.
  tl_h2d_t [1:0] host_q;
  logic    [1:0] wait_d, wait_q = '0;
  int unsigned   waits [2] = '{0, 0};
  assign wait_d = {cored_h2d.a_valid && !cored_d2h.a_ready,
                   corei_h2d.a_valid && !corei_d2h.a_ready} & {2{rst_n}};
  always_ff @(posedge clk) begin
    host_q <= {cored_h2d, corei_h2d};
    wait_q <= wait_d;
    if (wait_q[0]) waits[0] <= waits[0] + 1;
    if (wait_q[1]) waits[1] <= waits[1] + 1;
    if (rst_n && ((wait_q[0] && {corei_h2d.a_valid, corei_h2d.a_address} !=
                      {host_q[0].a_valid, host_q[0].a_address}) ||
        (wait_q[1] && {cored_h2d.a_valid, cored_h2d.a_opcode, cored_h2d.a_mask,
                       cored_h2d.a_address, cored_h2d.a_data} !=
                      {host_q[1].a_valid, host_q[1].a_opcode, host_q[1].a_mask,
                       host_q[1].a_address, host_q[1].a_data}))) begin
      fail($sformatf("a waiting request changed at %0t", $time));
    end
  end

  ///////////
  // Sleep //
  ///////////

  // Counted on the block's buses, whatever the block believes. core_sleeping is a register, so it
  // is about the cycle before. The programs enable all interrupts before they use WFI, and a
  // wake-up has up to WakeCycles to get through the synchronizer. That starts again when the levels
  // change: for a moment there may be none, as only the timer's has a synchronizer.
  localparam int unsigned WakeCycles = 4;
  int          open_acc = 0;
  int unsigned wake_for = 0;
  logic [3:0]  levels_q = '0;
  logic        idle_d, idle_q = 1'b0, sleeping_q = 1'b0;
  assign idle_d = open_acc == 0 && !corei_h2d.a_valid && !cored_h2d.a_valid;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      open_acc   <= 0;
      idle_q     <= 1'b0;
      sleeping_q <= 1'b0;
    end else begin
      open_acc   <= open_acc + int'(corei_h2d.a_valid && corei_d2h.a_ready)
                             + int'(cored_h2d.a_valid && cored_d2h.a_ready)
                             - int'(corei_d2h.d_valid && corei_h2d.d_ready)
                             - int'(cored_d2h.d_valid && cored_h2d.d_ready);
      idle_q     <= idle_d;
      sleeping_q <= pwrmgr.core_sleeping;
      if (pwrmgr.core_sleeping && !sleeping_q) sleeps <= sleeps + 1;
      if (pwrmgr.core_sleeping && !idle_q) begin
        fail($sformatf("asleep with an access on a bus at %0t", $time));
      end
      if (sleeping_q && (corei_h2d.a_valid || cored_h2d.a_valid) && wake_for == 0) begin
        fail($sformatf("an access out of sleep, without a wake-up, at %0t", $time));
      end
      if (pwrmgr.core_sleeping && wake_for > WakeCycles) begin
        fail($sformatf("asleep with a wake-up pending at %0t", $time));
      end
    end
    levels_q <= levels;
    wake_for <= (levels == '0) ? 0 : (levels == levels_q) ? wake_for + 1 : 1;
  end

  ////////////////
  // Interrupts //
  ////////////////

  // Into Kudu's trace, for core_dv/sail/compare.py: what is pending, which interrupt the core
  // chooses, and the address to return to. The line comes before some of the instructions that
  // finished earlier. The tracer's own line for the interrupt is in the right place, but is empty.
`ifdef RVFI
  logic [31:0] mip_q;  // the core decides in one cycle and takes the interrupt in the next
  always @(posedge clk) begin
    mip_q <= {20'b0, dut.u_core.irq_external_i, 3'b0, dut.u_core.irq_timer_i, 3'b0,
              dut.u_core.irq_software_i, 3'b0};
    if (rst_n && dut.u_core.issuer_i.intr_event) begin
      $fwrite(dut.u_core.tracer_i.trace_file_handle, "N %h %0d %h\n", mip_q,
              dut.u_core.issuer_i.csr_exc_info_o.mcause[4:0],
              dut.u_core.issuer_i.csr_exc_info_o.pc);
    end
    // The start of debug mode, for which the tracer has no line
    if (rst_n && dut.u_core.issuer_i.debug_csr_save_o) begin
      $fwrite(dut.u_core.tracer_i.trace_file_handle, "D %0d %h\n",
              dut.u_core.issuer_i.debug_cause_o, dut.u_core.issuer_i.csr_exc_info_o.pc);
    end
  end
`endif

  // An interrupt that is enabled is taken soon. Not compared with a model, which can't know when.
  localparam int unsigned IrqLimit = 3;  // instructions that are issued before it
  int unsigned irq_waits = 0, irq_waited = 0, irq_issued;
  assign irq_issued =
      int'(dut.u_core.issuer_i.ir0_issued && !dut.u_core.issuer_i.ir0_dec.cm.more) +
      int'(dut.u_core.issuer_i.ir1_issued && !dut.u_core.issuer_i.ir1_dec.cm.more);
  always @(posedge clk) begin
    if (!rst_n || !dut.u_core.issuer_i.irq_pending_i || dut.u_core.issuer_i.debug_mode_q ||
        dut.u_core.issuer_i.debug_step_i || !(dut.u_core.issuer_i.csr_mstatus_mie_i ||
        dut.u_core.issuer_i.priv_mode_i == csr_pkg::PRIV_LVL_U)) begin
      irq_waits <= 0;
    end else begin
      irq_waits <= irq_waits + irq_issued;
      if (irq_waits + irq_issued > irq_waited) irq_waited <= irq_waits + irq_issued;
      if (irq_waits <= IrqLimit && irq_waits + irq_issued > IrqLimit) begin
        fail($sformatf("an interrupt isn't taken at %0t", $time));
      end
    end
  end

  // The same for debug requests, which also go before interrupts.
  localparam int unsigned DebugLimit = 3;
  int unsigned debug_waits = 0, debug_waited = 0;
  logic [1:0]  debug_req_q = '0;  // the core decides one cycle before it takes an interrupt
  always @(posedge clk) begin
    debug_req_q <= {debug_req_q[0],
                    dut.u_core.debug_req_i && !dut.u_core.issuer_i.debug_mode_q};
    if (rst_n && debug_req_q == 2'b11 && dut.u_core.issuer_i.csr_save_cause_o &&
        dut.u_core.issuer_i.special_case_q == dut.u_core.issuer_i.IRQ) begin
      fail($sformatf("an interrupt goes before a debug request at %0t", $time));
    end
    if (!rst_n || !dut.u_core.debug_req_i || dut.u_core.issuer_i.debug_mode_q) begin
      debug_waits <= 0;
    end else begin
      debug_waits <= debug_waits + irq_issued;
      if (debug_waits + irq_issued > debug_waited) debug_waited <= debug_waits + irq_issued;
      if (debug_waits <= DebugLimit && debug_waits + irq_issued > DebugLimit) begin
        fail($sformatf("a debug request isn't taken at %0t", $time));
      end
    end
  end

  // Without CrashDump there is nothing in it.
  always_ff @(posedge clk) begin
    if (rst_n && !`CRASH_DUMP && crash_dump != '0) begin
      fail($sformatf("a crash dump at %0t", $time));
    end
  end

  //////////
  // Test //
  //////////

  int unsigned fetches = 0, accesses = 0;
  always_ff @(posedge clk) begin
    if (rst_n && corei_h2d.a_valid && corei_d2h.a_ready) fetches <= fetches + 1;
    if (rst_n && cored_h2d.a_valid && cored_d2h.a_ready) accesses <= accesses + 1;
  end

  // Reset, then start the program again, with the cache off.
  task automatic restart();
    @(negedge clk);
    rst_n  = 1'b0;
    cpu_en = lc_ctrl_pkg::Off;
    repeat (5) @(negedge clk);
    rst_n  = 1'b1;
    cpu_en = lc_ctrl_pkg::On;
  endtask

  // After an integrity error, with the corruption off again
  task automatic check_stopped(input string what, input logic [31:0] err_status);
    logic [31:0] v;
    int unsigned n;
    check(alerts[AlertFatalHwErrIdx] > 0, {"fatal_hw_err after a corrupted ", what});
    access(1'b0, RV_CORE_KUDU_ERR_STATUS_OFFSET, '0, v);
    check(v == err_status, $sformatf("ERR_STATUS %08x", v));
    n = fetches;
    repeat (500) @(posedge clk);
    check(fetches == n, {"no fetch after a corrupted ", what});
  endtask

  // The core must not do anything any more: no bus accesses, and no instruction that gets as far as
  // the crash dump's PC. An interrupt or a debug request doesn't change that.
  task automatic check_halted(input string what);
    int unsigned n, m;
    ibex_pkg::crash_dump_t state;
    n     = fetches;
    m     = accesses;
    state = dut.crash_dump;
    for (int i = 0; i < 8; i++) begin
      @(negedge clk) poke = 4'(1 << (i / 2)) & {4{!i[0]}};
      repeat (200) @(posedge clk);
    end
    check(fetches == n && accesses == m, {"no bus access after ", what});
    check(dut.crash_dump == state, {"no instruction after ", what});
    check(!pwrmgr.core_sleeping, {"not asleep after ", what});
  endtask

  // Each scenario of test_halt.S. 4 has no double fault.
  task automatic halt_tests(input int unsigned icache);
    logic [31:0] v;
    int unsigned n;
    for (int unsigned i = 0; i < 4; i++) begin
      string what;
      what     = $sformatf("double fault %0d", i);
      scenario = i;
      marks    = 0;
      expected = '0;
      restart();
      access(1'b1, RV_CORE_KUDU_ICACHE_CTRL_OFFSET, icache, v);
      for (int j = 0; j < 5000 && alerts[AlertFatalHwErrIdx] == 0; j++) @(posedge clk);
      check(alerts[AlertFatalHwErrIdx] > 0, {"fatal_hw_err after ", what});
      repeat (50) @(posedge clk);
      check_halted(what);
      check(marks == (i == 1 ? 1 : 0), $sformatf("%0d marks after %s", marks, what));
      if (`CRASH_DUMP) begin
        check(crash_dump.prev_valid &&
              {crash_dump.current.exception_pc, crash_dump.current.exception_addr,
               crash_dump.prev_exception_pc, crash_dump.prev_exception_addr} == expected,
              $sformatf("crash dump after %s: %h, expected %h", what, crash_dump, expected));
      end
      access(1'b0, RV_CORE_KUDU_ERR_STATUS_OFFSET, '0, v);
      check(v == 32'h4, $sformatf("ERR_STATUS %08x after %s", v, what));
    end

    // Not a double fault but an integrity error, during a loop of loads.
    scenario = 4;
    restart();
    access(1'b1, RV_CORE_KUDU_ICACHE_CTRL_OFFSET, icache, v);
    repeat (500) @(posedge clk);
    n = accesses;
    repeat (200) @(posedge clk);
    check(accesses > n, "the loop runs");
    corrupt_reg = 1'b1;
    access(1'b0, RV_CORE_KUDU_ICACHE_CTRL_OFFSET, '0, v, 1'b1);
    corrupt_reg = 1'b0;
    repeat (50) @(posedge clk);
    check_halted("an integrity error");
  endtask

  initial begin
    string prog;
    logic [31:0] v;
    int unsigned n, icache = 1, cycles = 0, limit = 4_000_000;
    bit halt = 1'b0;

    void'($value$plusargs("stall=%d", stall));
    void'($value$plusargs("icache=%d", icache));
    for (int i = 0; i < 2**16; i++) u_fast.mem[i] = '0;
    if (!$value$plusargs("prog=%s", prog)) $fatal(1, "no +prog");
    $readmemh(prog, u_fast.mem);

    repeat (5) @(posedge clk);
    rst_n = 1'b1;

    // Not enabled: registers work, nothing is fetched.
    access(1'b0, RV_CORE_KUDU_ICACHE_CTRL_OFFSET, '0, v);
    check(v == 0, "cache off out of reset");
    access(1'b1, RV_CORE_KUDU_ICACHE_CTRL_OFFSET, icache, v);
    repeat (300) @(posedge clk);
    check(fetches == 0 && !corei_h2d.a_valid, "no fetch before pwrmgr enables the core");
    cpu_en = lc_ctrl_pkg::On;

    void'($value$plusargs("halt=%d", halt));
    if (halt) begin
      halt_tests(icache);
      if (errors == 0) $display("PASS");
      else $display("FAIL: %0d errors", errors);
      $finish;
    end

    forever begin
      while (!done && cycles < limit) begin
        @(posedge clk);
        cycles++;
      end
      // A program can ask for a reset, once, and then sees it in scenario.
      if (code != 32'h100 || scenario != 0) break;
      scenario = 1;
      done     = 1'b0;
      restart();
      access(1'b1, RV_CORE_KUDU_ICACHE_CTRL_OFFSET, icache, v);
    end
    check(done && code == 0, $sformatf("program exit code %0d after %0d cycles, %0d bus fetches",
                                       $signed(code), cycles, fetches));

    access(1'b0, RV_CORE_KUDU_ERR_STATUS_OFFSET, '0, v);
    check(v == 0, "no hardware error during the program");
    check(alerts[AlertFatalHwErrIdx] <= 1, "no hardware alert but the program's ALERT_TEST");

    // The program is in an endless loop, which reads the bus only while the cache is off.
    access(1'b1, RV_CORE_KUDU_ICACHE_CTRL_OFFSET, 1, v);
    repeat (400) @(posedge clk);
    n = fetches;
    repeat (200) @(posedge clk);
    check(fetches == n, "cache on: the loop doesn't read the bus");
    access(1'b1, RV_CORE_KUDU_ICACHE_CTRL_OFFSET, 0, v);
    n = fetches;
    repeat (200) @(posedge clk);
    check(fetches > n, "cache off: the loop reads the bus");

    // Integrity errors, each after a restart. Both programs use the data port from the start.
    restart();
    repeat (100) @(posedge clk);
    @(negedge clk) corrupt_fetch = 1'b1;
    repeat (200) @(posedge clk);
    @(negedge clk) corrupt_fetch = 1'b0;
    check_stopped("fetch response", 32'h2);

    restart();
    corrupt_data = 1'b1;
    repeat (2000) @(posedge clk);
    @(negedge clk) corrupt_data = 1'b0;
    check_stopped("data response", 32'h2);

    restart();
    repeat (100) @(posedge clk);
    corrupt_reg = 1'b1;
    access(1'b0, RV_CORE_KUDU_ICACHE_CTRL_OFFSET, '0, v, 1'b1);
    corrupt_reg = 1'b0;
    repeat (100) @(posedge clk);
    check_stopped("register access", 32'h1);

    $display("requests that waited: %0d fetch, %0d data cycles", waits[0], waits[1]);
    $display("interrupts waited for up to %0d instructions", irq_waited);
    $display("debug requests waited for up to %0d instructions", debug_waited);
    if (errors == 0) $display("PASS");
    else $display("FAIL: %0d errors", errors);
    $finish;
  end
endmodule
