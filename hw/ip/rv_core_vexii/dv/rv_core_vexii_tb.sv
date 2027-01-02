// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Unit test of rv_core_vexii (run.sh, Verilator --binary --timing). The core runs a program
// (+prog=<hex>) from TL-UL memories; the bench, a second host on the block's registers, checks what
// software can't:
// - no fetch leaves the block before pwrmgr enables it;
// - the core is never reported asleep with an access on a bus, or for long after something wakes
//   it;
// - a loop in the cache doesn't read the bus;
// - an integrity error in a fetch response, a data response or a register access: alert,
//   ERR_STATUS and no more fetches.
// Memory map, which has to fit the one in the core's netlist:
//   0x1000_0000  128 KiB memory, 1 cycle. From 0x1001_8000 (4 KiB) fetches of the first word of
//                each 32 bytes fail: the lower half of a beat
//   0x0000_8000  32 KiB, the same memory from 0x1000_8000: the core starts at 0x8080
//   0x2000_0000  64 KiB memory, 5 cycles. From 0x2000_f000 (4 KiB) fetches of the second word of
//                each 32 bytes fail: the upper half of a beat. Loads of the last word fail.
//   0x4380_0200  bench registers: 200 character out, 210 exit code, 220 interrupt request levels
//                {external, timer, software}, 224 the same levels, but after bits 31:4 cycles,
//                228 how often the core fell asleep, 230/234/238 alerts seen, 240 the program's run
//                (0, or 1 after exit code 0x100, which asks for a reset). In run 1, fetches from
//                the slow memory fail from 0x2000_0040, until a 1 is written to 240.
//                250 the program's phase, 254 the bench's
//                23c store the crash dump after so many cycles, 260 to 27c its words, in rstmgr's
//                order; reading 23c: is there a crash dump (CrashDump).
//                280 after 100 cycles, hold the data port's responses back for 300, and store the
//                crash dump meanwhile
//                284 does a double fault stop the core (HaltDoubleFault). For test_halt.S: 288
//                which scenario, 28c counts writes, 290 to 29c address and PC of the first and the
//                second exception
//   0x411f_0000  the block's registers
//   0x0001_0000  4 KiB, the memory of a debug module as in Pavona's rv_dm
// Options: +stall=<percent>. +debug=1: the program is test_debug.S, and the bench is a debugger,
// which uses the debug module's registers as OpenOCD does (see "Debugger tests").
// +halt=1: the program is test_halt.S.

`timescale 1ns / 1ps

module rv_core_vexii_tb;
  import tlul_pkg::*;
  import rv_core_vexii_reg_pkg::*;

  localparam logic [31:0] MemBase  = 32'h1000_0000;
  localparam logic [31:0] BootBase = 32'h0000_8000;
  localparam logic [31:0] SlowBase = 32'h2000_0000;
  localparam logic [31:0] RegBase  = 32'h4380_0000;
  localparam logic [31:0] CfgBase  = 32'h411f_0000;
  localparam logic [31:0] DmBase   = 32'h0001_0000;
  localparam logic [31:0] FpgaInfo = 32'hcafe_1234;

  logic clk = 1'b0, rst_n = 1'b0;
  always #10 clk = !clk;

  int unsigned errors = 0, stall = 0, slow_stall = 0;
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

  tl_h2d_t corei_h2d, corei_h2d_xbar, cored_h2d, cored_h2d_xbar, cfg_h2d, cfg_h2d_raw;
  tl_d2h_t corei_d2h, corei_d2h_raw, cored_d2h, cored_d2h_xbar, cfg_d2h;
  prim_alert_pkg::alert_rx_t [NumAlerts-1:0] alert_rx;
  prim_alert_pkg::alert_tx_t [NumAlerts-1:0] alert_tx;
  logic [2:0]          levels = '0;
  logic [3:0]          poke = '0;  // also raised, by the bench: a debug request and interrupts
  rv_core_ibex_pkg::cpu_pwrmgr_t pwrmgr;
  rv_core_ibex_pkg::cpu_crash_dump_t crash_dump;
  logic                debug_irq = 1'b0, raise_irq = 1'b0, debug_req;
  lc_ctrl_pkg::lc_tx_t cpu_en = lc_ctrl_pkg::Off;
  logic                run = 1'b0, slow_enabled = 1'b1;
  logic                corrupt_fetch = 1'b0, corrupt_data = 1'b0, corrupt_reg = 1'b0;

  rv_core_vexii #(
    .PipeLine  (`PIPELINE),
    .DmBaseAddr(DmBase),
    .CrashDump (`CRASH_DUMP),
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
    .irq_software_i (levels[0] || debug_irq || poke[0]),
    .irq_timer_i    (levels[1] || poke[1]),
    .irq_external_i (levels[2] || poke[2]),
    .debug_req_i    (debug_req || poke[3]),
    .pwrmgr_cpu_en_i(cpu_en),
    .crash_dump_o   (crash_dump),
    .pwrmgr_o       (pwrmgr),
    .cfg_tl_d_i     (cfg_h2d),
    .cfg_tl_d_o     (cfg_d2h),
    .fpga_info_i    (FpgaInfo),
    .alert_rx_i     (alert_rx),
    .alert_tx_o     (alert_tx)
  );

  logic d_go = 1'b1, i_go = 1'b1;  // off: that port waits
  logic [8:0] hold_cnt = '0;       // for the last 300 cycles, no data response gets through
  logic hold;
  assign hold = hold_cnt inside {[9'd1:9'd300]};

  // Break the integrity of fetch responses, data responses or register accesses, on request.
  always_comb begin
    corei_h2d_xbar         = corei_h2d;
    corei_h2d_xbar.a_valid = corei_h2d.a_valid && i_go;
    corei_d2h              = corei_d2h_raw;
    corei_d2h.a_ready      = corei_d2h_raw.a_ready && i_go;
    if (corrupt_fetch) corei_d2h.d_user.rsp_intg[0] = !corei_d2h_raw.d_user.rsp_intg[0];
  end

  // Stall the ports here: the crossbar's FIFOs nearly always have room for their requests.
  always_ff @(posedge clk) begin
    d_go <= ($urandom() % 100) >= stall;
    i_go <= ($urandom() % 100) >= slow_stall;
  end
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

  tl_h2d_t i_h2d [3], d_h2d [5], dms_h2d [2], fast_h2d [2], slow_h2d [2], cfgs_h2d [2], bench_h2d;
  tl_d2h_t i_d2h [3], d_d2h [5], dms_d2h [2], fast_d2h [2], slow_d2h [2], cfgs_d2h [2], bench_d2h;
  tl_h2d_t fast_m_h2d, slow_m_h2d, dm_h2d;
  tl_d2h_t fast_m_d2h, slow_m_d2h, dm_d2h;
  logic [1:0] i_sel;
  logic [2:0] d_sel;

  always_comb begin
    i_sel = 2'd3;  // no such device: error response
    if (corei_h2d.a_address[31:17] == MemBase[31:17])  i_sel = 2'd0;
    if (corei_h2d.a_address[31:15] == BootBase[31:15]) i_sel = 2'd0;
    if (corei_h2d.a_address[31:16] == SlowBase[31:16] &&
        (slow_enabled || corei_h2d.a_address[15:6] == '0)) i_sel = 2'd1;
    if (corei_h2d.a_address[31:12] == DmBase[31:12])   i_sel = 2'd2;
    d_sel = 3'd5;
    if (cored_h2d.a_address[31:17] == MemBase[31:17])  d_sel = 3'd0;
    if (cored_h2d.a_address[31:15] == BootBase[31:15]) d_sel = 3'd0;
    if (cored_h2d.a_address[31:16] == SlowBase[31:16]) d_sel = 3'd1;
    if (cored_h2d.a_address[31:12] == RegBase[31:12])  d_sel = 3'd2;
    if (cored_h2d.a_address[31:8]  == CfgBase[31:8])   d_sel = 3'd3;
    if (cored_h2d.a_address[31:12] == DmBase[31:12])   d_sel = 3'd4;
  end

  tlul_socket_1n #(.N(3)) u_i_1n (
    .clk_i(clk), .rst_ni(rst_n), .tl_h_i(corei_h2d_xbar), .tl_h_o(corei_d2h_raw),
    .tl_d_o(i_h2d), .tl_d_i(i_d2h), .dev_select_i(i_sel)
  );
  tlul_socket_1n #(.N(5)) u_d_1n (
    .clk_i(clk), .rst_ni(rst_n), .tl_h_i(cored_h2d_xbar), .tl_h_o(cored_d2h_xbar),
    .tl_d_o(d_h2d), .tl_d_i(d_d2h), .dev_select_i(d_sel)
  );

  assign fast_h2d[0] = i_h2d[0];
  assign fast_h2d[1] = d_h2d[0];
  assign slow_h2d[0] = i_h2d[1];
  assign slow_h2d[1] = d_h2d[1];
  assign cfgs_h2d[0] = d_h2d[3];
  assign dms_h2d[0]  = i_h2d[2];
  assign dms_h2d[1]  = d_h2d[4];
  assign cfgs_h2d[1] = bench_h2d;
  assign i_d2h[0]    = fast_d2h[0];
  assign i_d2h[1]    = slow_d2h[0];
  assign d_d2h[0]    = fast_d2h[1];
  assign d_d2h[1]    = slow_d2h[1];
  assign d_d2h[3]    = cfgs_d2h[0];
  assign i_d2h[2]    = dms_d2h[0];
  assign d_d2h[4]    = dms_d2h[1];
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

  tl_mem #(.Aw(15), .Lat(1), .FetchErrBase(32'h1001_8000), .FetchErrMask(32'hfe0)) u_fast (
    .clk_i(clk), .rst_ni(rst_n), .stall_i(stall), .tl_i(fast_m_h2d), .tl_o(fast_m_d2h)
  );
  tl_mem #(
    .Aw(14), .Lat(5), .FetchErrBase(32'h2000_f004), .FetchErrMask(32'hfe0),
    .LoadErrWord(32'h2000_fffc)
  ) u_slow (
    .clk_i(clk), .rst_ni(rst_n), .stall_i(slow_stall), .tl_i(slow_m_h2d), .tl_o(slow_m_d2h)
  );

  //////////////////
  // Debug module //
  //////////////////

  // The debug module inside Pavona's rv_dm and its connection to TL-UL, without JTAG, life cycle
  // gating and its own access to the bus. The core's reset doesn't reach it. dm_deny: accesses
  // fail, as they do when the life cycle state turns rv_dm off.
  logic        dm_rst_n = 1'b0, dm_deny = 1'b0, dm_deny_q = 1'b0, dm_re, dm_we, dm_err;
  logic [11:0] dm_addr;
  logic [3:0]  dm_be;
  logic [31:0] dm_wdata, dm_rdata;

  logic             dmi_req_valid = 1'b0, dmi_req_ready, dmi_resp_valid;
  dm::dmi_req_t     dmi_req = '0;
  dm::dmi_resp_t    dmi_resp;
  dm::hartinfo_t    hartinfo;
  assign hartinfo = '{zero1: '0, nscratch: 2, zero0: 0, dataaccess: 1'b1, datasize: dm::DataCount,
                      dataaddr: dm::DataAddr};

  always_ff @(posedge clk) dm_deny_q <= dm_deny;  // the error comes a cycle after the request

  tlul_socket_m1 #(.M(2)) u_dm_m1 (
    .clk_i(clk), .rst_ni(rst_n), .tl_h_i(dms_h2d), .tl_h_o(dms_d2h),
    .tl_d_o(dm_h2d), .tl_d_i(dm_d2h)
  );
  tlul_adapter_reg #(
    .CmdIntgCheck(1), .EnableRspIntgGen(1), .EnableDataIntgGen(1), .RegAw(12), .RegDw(32),
    .AccessLatency(1)
  ) u_dm_adapter (
    .clk_i(clk), .rst_ni(rst_n), .tl_i(dm_h2d), .tl_o(dm_d2h),
    .en_ifetch_i(prim_mubi_pkg::MuBi4True), .intg_error_o(), .re_o(dm_re), .we_o(dm_we),
    .addr_o(dm_addr), .wdata_o(dm_wdata), .be_o(dm_be), .busy_i(1'b0), .rdata_i(dm_rdata),
    .error_i(dm_err || dm_deny_q)
  );
  dm_top #(.NrHarts(1), .BusWidth(32), .DmBaseAddress(1)) u_dm (
    .clk_i(clk), .rst_ni(dm_rst_n), .next_dm_addr_i('0), .testmode_i(1'b0), .ndmreset_o(),
    .ndmreset_ack_i(1'b0), .dmactive_o(), .debug_req_o(debug_req), .unavailable_i(1'b0),
    .hartinfo_i(hartinfo), .slave_req_i((dm_re || dm_we) && !dm_deny), .slave_we_i(dm_we),
    .slave_addr_i(32'(dm_addr)), .slave_be_i(dm_be), .slave_wdata_i(dm_wdata),
    .slave_rdata_o(dm_rdata), .slave_err_o(dm_err),
    .master_req_o(), .master_add_o(), .master_we_o(), .master_wdata_o(), .master_be_o(),
    .master_gnt_i(1'b0), .master_r_valid_i(1'b0), .master_r_err_i(1'b0),
    .master_r_other_err_i(1'b0), .master_r_rdata_i('0),
    .dmi_rst_ni(dm_rst_n), .dmi_req_valid_i(dmi_req_valid), .dmi_req_ready_o(dmi_req_ready),
    .dmi_req_i(dmi_req), .dmi_resp_valid_o(dmi_resp_valid), .dmi_resp_ready_i(1'b1),
    .dmi_resp_o(dmi_resp)
  );

  /////////////////////
  // Bench registers //
  /////////////////////

  int unsigned alerts [NumAlerts];
  int unsigned sleeps = 0;
  logic [2:0]  later_levels = '0;
  logic [31:0] dump_later = '0;
  logic [7:0][31:0] dump = '0;
  logic [3:0][31:0] expected = '0;
  int unsigned scenario = 0, marks = 0;
  logic [27:0] later = '0;
  logic        r_req, r_we, r_rvalid = 1'b0, done = 1'b0;
  logic [9:0]  r_addr;
  logic [31:0] r_wdata, r_rdata = '0, code = '1, phase = '0, bench_phase = '0;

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
      12'h240: r_rdata <= 32'(run);
      12'h254: r_rdata <= bench_phase;
      12'h23c: r_rdata <= 32'(`CRASH_DUMP);
      12'h260, 12'h264, 12'h268, 12'h26c, 12'h270, 12'h274, 12'h278, 12'h27c: begin
        r_rdata <= dump[r_addr[2:0]];
      end
      12'h284: r_rdata <= 32'(`HALT);
      12'h288: r_rdata <= scenario;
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
        12'h220: begin
          levels    <= r_wdata[2:0];
          debug_irq <= debug_irq && r_wdata[0];
        end
        12'h224: begin
          later        <= r_wdata[31:4];
          later_levels <= r_wdata[2:0];
        end
        12'h240: slow_enabled <= r_wdata[0];
        12'h250: phase <= r_wdata;
        12'h23c: dump_later <= r_wdata;
        12'h280: hold_cnt <= 9'd400;
        12'h28c: marks <= marks + 1;
        12'h290, 12'h294, 12'h298, 12'h29c: expected[r_addr[1:0]] <= r_wdata;
        default: ;
      endcase
    end
    if (raise_irq) debug_irq <= 1'b1;
    if (!rst_n) begin
      done         <= 1'b0;
      phase        <= '0;
      levels       <= '0;
      debug_irq    <= 1'b0;
      slow_enabled <= !run;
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
  logic [4:0]  wake, wake_q = '0;
  assign wake = {debug_req, debug_irq, levels};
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
    wake_q   <= wake;
    wake_for <= (wake == '0) ? 0 : (wake == wake_q) ? wake_for + 1 : 1;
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

  // The core clears its predictors before it starts: 4096 cycles.
  localparam int unsigned StartCycles = 5000;

  // Reset, then start the program again, up to its first fetch.
  task automatic restart();
    int unsigned n;
    @(negedge clk);
    rst_n  = 1'b0;
    cpu_en = lc_ctrl_pkg::Off;
    repeat (5) @(negedge clk);
    rst_n  = 1'b1;
    cpu_en = lc_ctrl_pkg::On;
    n = fetches;
    for (int i = 0; i < StartCycles && fetches == n; i++) @(posedge clk);
    check(fetches != n, "the core starts after a reset");
  endtask

  // After an integrity error, with the corruption off again
  task automatic check_stopped(input string what, input logic [31:0] err_status);
    logic [31:0] v;
    int unsigned n;
    check(alerts[AlertFatalHwErrIdx] > 0, {"fatal_hw_err after a corrupted ", what});
    access(1'b0, RV_CORE_VEXII_ERR_STATUS_OFFSET, '0, v);
    check(v == err_status, $sformatf("ERR_STATUS %08x", v));
    n = fetches;
    repeat (500) @(posedge clk);
    check(fetches == n, {"no fetch after a corrupted ", what});
  endtask

`include "rv_core_vexii_tb_debug.svh"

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
  task automatic halt_tests();
    logic [31:0] v;
    int unsigned n;
    for (int unsigned i = 0; i < 4; i++) begin
      string what;
      what     = $sformatf("double fault %0d", i);
      scenario = i;
      marks    = 0;
      expected = '0;
      restart();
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
        check(crash_dump.current.last_data_addr[31:12] != DmBase[31:12],
              {"the debug module isn't told of ", what});
      end
      access(1'b0, RV_CORE_VEXII_ERR_STATUS_OFFSET, '0, v);
      check(v == 32'h4, $sformatf("ERR_STATUS %08x after %s", v, what));
    end

    // Not a double fault but an integrity error, during a loop of loads.
    scenario = 4;
    restart();
    repeat (500) @(posedge clk);
    n = accesses;
    repeat (200) @(posedge clk);
    check(accesses > n, "the loop runs");
    corrupt_reg = 1'b1;
    access(1'b0, RV_CORE_VEXII_FPGA_INFO_OFFSET, '0, v, 1'b1);
    corrupt_reg = 1'b0;
    repeat (50) @(posedge clk);
    check_halted("an integrity error");

    // The same when a debugger has halted the core already, and then wants it to go on.
    restart();
    repeat (500) @(posedge clk);
    dm_write(dm::DMControl, 32'h0000_0001);
    halt();
    corrupt_reg = 1'b1;
    access(1'b0, RV_CORE_VEXII_FPGA_INFO_OFFSET, '0, v, 1'b1);
    corrupt_reg = 1'b0;
    repeat (50) @(posedge clk);
    dm_write(dm::DMControl, 32'h4000_0001);
    check_halted("an integrity error in debug mode");
  endtask

  initial begin
    string prog;
    logic [31:0] v;
    int unsigned n, cycles = 0, limit = 4_000_000;
    bit debug = 1'b0, halt = 1'b0;

    void'($value$plusargs("stall=%d", stall));
    slow_stall = stall;
    for (int i = 0; i < 2**15; i++) u_fast.mem[i] = '0;
    if (!$value$plusargs("prog=%s", prog)) $fatal(1, "no +prog");
    $readmemh(prog, u_fast.mem);

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    dm_rst_n = 1'b1;

    // Not enabled: registers work, nothing is fetched.
    access(1'b0, RV_CORE_VEXII_FPGA_INFO_OFFSET, '0, v);
    check(v == FpgaInfo, "FPGA_INFO");
    repeat (StartCycles) @(posedge clk);
    check(fetches == 0 && !corei_h2d.a_valid, "no fetch before pwrmgr enables the core");
    cpu_en = lc_ctrl_pkg::On;

    void'($value$plusargs("debug=%d", debug));
    if (debug) begin
      debugger_tests();
      if (errors == 0) $display("PASS");
      else $display("FAIL: %0d errors", errors);
      $finish;
    end

    void'($value$plusargs("halt=%d", halt));
    if (halt) begin
      halt_tests();
      if (errors == 0) $display("PASS");
      else $display("FAIL: %0d errors", errors);
      $finish;
    end

    repeat (2) begin
      while (!done && cycles < limit) begin
        @(posedge clk);
        cycles++;
      end
      if (code != 32'h100 || run) break;
      run = 1'b1;
      restart();
    end
    check(done && code == 0, $sformatf("program exit code %0d after %0d cycles, %0d bus fetches",
                                       $signed(code), cycles, fetches));

    access(1'b0, RV_CORE_VEXII_ERR_STATUS_OFFSET, '0, v);
    check(v == 0, "no hardware error during the program");
    check(alerts[AlertFatalHwErrIdx] <= 1, "no hardware alert but the program's ALERT_TEST");

    // The program is in an endless loop.
    repeat (400) @(posedge clk);
    n = fetches;
    repeat (200) @(posedge clk);
    check(fetches == n, "the loop doesn't read the bus");

    // Integrity errors, each after a restart. The programs use the data port from the start.
    corrupt_fetch = 1'b1;
    restart();
    repeat (400) @(posedge clk);
    @(negedge clk) corrupt_fetch = 1'b0;
    check_stopped("fetch response", 32'h2);

    // The same at random times: the error may come while a read waits, which then has to stay (the
    // check for waiting requests above).
    repeat (20) begin
      restart();
      repeat ($urandom() % 60) @(negedge clk);
      corrupt_fetch = 1'b1;
      repeat (400) @(negedge clk);
      corrupt_fetch = 1'b0;
    end

    restart();
    corrupt_data = 1'b1;
    repeat (2000) @(posedge clk);
    @(negedge clk) corrupt_data = 1'b0;
    check_stopped("data response", 32'h2);

    restart();
    repeat (100) @(posedge clk);
    corrupt_reg = 1'b1;
    access(1'b0, RV_CORE_VEXII_FPGA_INFO_OFFSET, '0, v, 1'b1);
    corrupt_reg = 1'b0;
    repeat (100) @(posedge clk);
    check_stopped("register access", 32'h1);

    $display("requests that waited: %0d fetch, %0d data cycles", waits[0], waits[1]);
    if (errors == 0) $display("PASS");
    else $display("FAIL: %0d errors", errors);
    $finish;
  end

`ifdef TRACE
  vexii_tracer u_tracer (.clk_i(clk));
`endif
endmodule
