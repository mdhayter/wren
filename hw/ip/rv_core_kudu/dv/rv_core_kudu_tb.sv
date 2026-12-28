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
//                bits 31:4 cycles, 228 how often the core fell asleep, 230/234/238 alerts seen
//   0x411f_0000  the block's registers
// Options: +icache=0/1 (ICACHE_CTRL before the start), +stall=<percent>.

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
  logic [3:0]          levels = '0;
  rv_core_ibex_pkg::cpu_pwrmgr_t pwrmgr;
  lc_ctrl_pkg::lc_tx_t cpu_en = lc_ctrl_pkg::Off;
  logic                corrupt_fetch = 1'b0, corrupt_data = 1'b0, corrupt_reg = 1'b0;

  rv_core_kudu #(
    .DmBaseAddr     (32'h8003_0000),
    .DmAddrMask     (32'h0000_0fff),
    .DmHaltAddr     (32'h8003_0800),
    .DmExceptionAddr(32'h8003_0808),
    .RetPredictBase (MemBase),
    .RetPredictLimit(32'ha001_0000),
    .PipeLine       (`PIPELINE)
  ) dut (
    .clk_i          (clk),
    .rst_ni         (rst_n),
    .hart_id_i      (32'd5),
    .boot_addr_i    (MemBase),
    .corei_tl_h_o   (corei_h2d),
    .corei_tl_h_i   (corei_d2h),
    .cored_tl_h_o   (cored_h2d),
    .cored_tl_h_i   (cored_d2h),
    .irq_software_i (levels[0]),
    .irq_timer_i    (levels[1]),
    .irq_external_i (levels[2]),
    .debug_req_i    (levels[3]),
    .pwrmgr_cpu_en_i(cpu_en),
    .crash_dump_o   (),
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
  always_ff @(posedge clk) d_go <= ($urandom() % 100) >= stall;
  always_comb begin
    cored_h2d_xbar         = cored_h2d;
    cored_h2d_xbar.a_valid = cored_h2d.a_valid && d_go;
    cored_d2h              = cored_d2h_xbar;
    cored_d2h.a_ready      = cored_d2h_xbar.a_ready && d_go;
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
      default: r_rdata <= '0;
    endcase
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
  // wake-up has up to WakeCycles to get through the synchronizer.
  localparam int unsigned WakeCycles = 4;
  int          open_acc = 0;
  int unsigned wake_for = 0;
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
    wake_for <= (levels != '0) ? wake_for + 1 : 0;
  end

  //////////
  // Test //
  //////////

  int unsigned fetches = 0;
  always_ff @(posedge clk) begin
    if (rst_n && corei_h2d.a_valid && corei_d2h.a_ready) fetches <= fetches + 1;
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

  initial begin
    string prog;
    logic [31:0] v;
    int unsigned n, icache = 1, cycles = 0, limit = 2_000_000;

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

    while (!done && cycles < limit) begin
      @(posedge clk);
      cycles++;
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
    if (errors == 0) $display("PASS");
    else $display("FAIL: %0d errors", errors);
    $finish;
  end
endmodule
