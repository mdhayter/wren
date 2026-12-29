// Copyright lowRISC contributors (OpenTitan project).
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Copied (and modified) from Pavona's hw/ip_templates/rv_core_ibex/rtl/rv_core_ibex.sv.tpl: the
// ports, bus adapters, alerts, errors and simulation window. What connects Kudu and its cache is
// new.
//
// The CHERIoT-Kudu RISC-V core on TL-UL, as plain RV32 (CHERIoT off).
//
// - Fetch: Kudu's 64-bit port goes through kudu_icache, which reads the 32-bit bus. FENCE.I empties
//   the cache. The debug module's memory is never cached: a debugger changes it without FENCE.I.
// - Fetch is held back until pwrmgr enables the core, and stops for good after an integrity error
//   or a double fault.
// - pwrmgr sees the core asleep when it waits in WFI and has no fetch in flight.
// - The PMP is as Ibex's: Kudu has its registers, and kudu_pmp here checks each fetch and each data
//   access. A forbidden one doesn't reach the bus.
// - Kudu has no non-maskable interrupt, and no outputs for internal errors.
// - With RVFI defined, kudu_top writes an instruction trace, trace_kudu_core.log (core file
//   microsoft:ip:kudu_tracer).

`include "prim_assert.sv"

module rv_core_kudu
  import rv_core_kudu_reg_pkg::*;
#(
  parameter logic [NumAlerts-1:0] AlertAsyncOn = {NumAlerts{1'b1}},
  // Number of cycles a differential skew is tolerated on the alert signal
  parameter int unsigned AlertSkewCycles = 1,
  parameter int unsigned DmBaseAddr      = 32'h0001_0000,
  parameter int unsigned DmAddrMask      = 32'h0000_0FFF,
  parameter int unsigned DmHaltAddr      = 32'h0001_0800,
  parameter int unsigned DmExceptionAddr = 32'h0001_0808,
  parameter int unsigned RetPredictBase  = 32'h0000_0000,
  parameter int unsigned RetPredictLimit = 32'hFFFF_F000,
  parameter bit          PipeLine        = 1'b0,
  // Physical memory protection, with Smepmp. As rv_core_ibex's parameters.
  parameter bit          PMPEnable       = 1'b0,
  parameter int unsigned PMPGranularity  = 0,
  parameter int unsigned PMPNumRegions   = 16,
  parameter ibex_pkg::pmp_cfg_t PMPRstCfg[16] = ibex_pkg::PmpCfgRst,
  parameter logic [33:0] PMPRstAddr[16]  = ibex_pkg::PmpAddrRst,
  parameter ibex_pkg::pmp_mseccfg_t PMPRstMsecCfg = ibex_pkg::PmpMseccfgRst,
  // Give rstmgr the crash dump; without, zeros.
  parameter bit          CrashDump       = 1'b1,
  // Stop the core after a double fault, until a reset; without, it goes on.
  parameter bit          HaltDoubleFault = 1'b1
) (
  input  logic clk_i,
  input  logic rst_ni,

  input  logic [31:0] hart_id_i,
  input  logic [31:0] boot_addr_i,

  // Instruction memory interface
  output tlul_pkg::tl_h2d_t corei_tl_h_o,
  input  tlul_pkg::tl_d2h_t corei_tl_h_i,

  // Data memory interface
  output tlul_pkg::tl_h2d_t cored_tl_h_o,
  input  tlul_pkg::tl_d2h_t cored_tl_h_i,

  // Interrupt inputs
  input  logic irq_software_i,
  input  logic irq_timer_i,
  input  logic irq_external_i,

  // Debug interface
  input  logic debug_req_i,

  // Crash dump information
  output rv_core_ibex_pkg::cpu_crash_dump_t crash_dump_o,

  // CPU control signals
  input  lc_ctrl_pkg::lc_tx_t           pwrmgr_cpu_en_i,
  output rv_core_ibex_pkg::cpu_pwrmgr_t pwrmgr_o,

  // Registers
  input  tlul_pkg::tl_h2d_t cfg_tl_d_i,
  output tlul_pkg::tl_d2h_t cfg_tl_d_o,

  // FPGA build info
  input  logic [31:0] fpga_info_i,

  // Alerts
  input  prim_alert_pkg::alert_rx_t [NumAlerts-1:0] alert_rx_i,
  output prim_alert_pkg::alert_tx_t [NumAlerts-1:0] alert_tx_o
);

  // Fetches in flight on the bus, at most.
  localparam int unsigned MaxFetchReqs = 4;
  // With PipeLine, break every path through the bus FIFOs; without, pass straight through them.
  localparam bit FifoPass = PipeLine ? 1'b0 : 1'b1;
  localparam int unsigned FifoDepth = PipeLine ? 2 : 0;

  function automatic kudu_cfg_pkg::kudu_cfg_t core_cfg();
    kudu_cfg_pkg::kudu_cfg_t c = kudu_cfg_pkg::KuduCfg1;  // 5 stages
    c.RV32A      = 1'b0;                              // no atomics on TL-UL
    c.RV32Zcb    = 1'b1;
    c.RV32Zbk    = 1'b1;
    c.RV32Zcmp   = 1'b1;
    c.DCacheEn   = 1'b0;                              // it would miss other hosts' writes
    c.DmHaltAddr = DmHaltAddr;
    c.DmExcAddr  = DmExceptionAddr;
    c.RALimitLo  = {1'b0, RetPredictBase[31:12]};
    c.RALimitHi  = {1'b0, RetPredictLimit[31:12]};
    return c;
  endfunction

  // Kudu's package has the same types as Ibex's, under other names.
  function automatic logic [15:0][5:0] pmp_rst_cfg();
    for (int unsigned i = 0; i < 16; i++) pmp_rst_cfg[i] = PMPRstCfg[i];
  endfunction
  function automatic logic [15:0][33:0] pmp_rst_addr();
    for (int unsigned i = 0; i < 16; i++) pmp_rst_addr[i] = PMPRstAddr[i];
  endfunction

  ///////////////
  // Registers //
  ///////////////

  rv_core_kudu_cfg_reg2hw_t reg2hw;
  rv_core_kudu_cfg_hw2reg_t hw2reg;
  tlul_pkg::tl_h2d_t tl_win_h2d;
  tlul_pkg::tl_d2h_t tl_win_d2h;
  logic    reg_intg_err;

  // SEC_CM: BUS.INTEGRITY
  rv_core_kudu_cfg_reg_top u_reg_cfg (
    .clk_i,
    .rst_ni,
    .tl_i      (cfg_tl_d_i),
    .tl_o      (cfg_tl_d_o),
    .reg2hw,
    .hw2reg,
    .intg_err_o(reg_intg_err),
    .tl_win_o  (tl_win_h2d),
    .tl_win_i  (tl_win_d2h)
  );

  assign hw2reg.fpga_info.d = fpga_info_i;

  //////////////////
  // Fetch enable //
  //////////////////

  logic ibus_intg_err, dbus_intg_err, double_fault, double_fault_err, fatal_err_q;
  assign double_fault_err = HaltDoubleFault && double_fault;

  lc_ctrl_pkg::lc_tx_t [0:0] pwrmgr_cpu_en;

  prim_lc_sync u_pwrmgr_sync (
    .clk_i,
    .rst_ni,
    .lc_en_i(pwrmgr_cpu_en_i),
    .lc_en_o(pwrmgr_cpu_en)
  );

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fatal_err_q <= 1'b0;
    end else if (reg_intg_err || ibus_intg_err || dbus_intg_err || double_fault_err) begin
      fatal_err_q <= 1'b1;
    end
  end

  logic fetch_enable;
  assign fetch_enable = lc_ctrl_pkg::lc_tx_test_true_strict(pwrmgr_cpu_en[0]) && !fatal_err_q;

  //////////
  // Core //
  //////////

  // Timer interrupts do not come from rv_plic and may not be synchronous to the core.
  logic irq_timer;
  prim_flop_2sync #(
    .Width(1)
  ) u_intr_timer_sync (
    .clk_i,
    .rst_ni,
    .d_i(irq_timer_i),
    .q_o(irq_timer)
  );

  logic        instr_req, instr_gnt, instr_rvalid;
  logic [1:0]  instr_err;
  logic [31:0] instr_addr;
  logic [63:0] instr_rdata;
  logic        data_req, data_gnt, data_rvalid, data_we, data_err;
  logic        data_pmp_err;
  logic [1:0]  instr_pmp_err;
  logic [3:0]  data_be;
  logic [31:0] data_addr, data_wdata, data_rdata;
  logic        fencei, core_sleep;
  logic        debug_req, debug_mode;
  csr_pkg::pmp_cfg_t     pmp_cfg [PMPNumRegions];
  logic [33:0]           pmp_addr[PMPNumRegions];
  csr_pkg::pmp_mseccfg_t pmp_mseccfg;
  csr_pkg::priv_lvl_e    priv_mode_instr, priv_mode_data;
  logic        exc_taken, mret;
  ibex_pkg::crash_dump_t crash_dump;

  kudu_top #(
    .CHERIoTEn     (1'b0),
    .CFG           (core_cfg()),
    .PMPEnable     (PMPEnable),
    .PMPGranularity(PMPGranularity),
    .PMPNumRegions (PMPNumRegions),
    .PMPRstCfg     (pmp_rst_cfg()),
    .PMPRstAddr    (pmp_rst_addr()),
    .PMPRstMseccfg (PMPRstMsecCfg)
  ) u_core (
    .clk_i,
    .rst_ni,
    .cheri_pmode_i    (1'b0),
    .hart_id_i,
    .boot_addr_i,

    .instr_req_o      (instr_req),
    .instr_gnt_i      (instr_gnt),
    .instr_rvalid_i   (instr_rvalid),
    .instr_addr_o     (instr_addr),
    .instr_rdata_i    (instr_rdata),
    .instr_err_i      (instr_err),

    .data_req_o       (data_req),
    .data_is_cap_o    (),
    .data_amo_flag_o  (),
    .data_gnt_i       (data_gnt),
    .data_rvalid_i    (data_rvalid),
    .data_we_o        (data_we),
    .data_be_o        (data_be),
    .data_addr_o      (data_addr),
    .data_wdata_o     (data_wdata),
    .data_rdata_i     (data_rdata),
    .data_err_i       (data_err),
    .data_sc_fail_i   (1'b0),
    .data_pmp_err_i   (data_pmp_err),

    .pmp_cfg_o        (pmp_cfg),
    .pmp_addr_o       (pmp_addr),
    .pmp_mseccfg_o    (pmp_mseccfg),
    .priv_mode_instr_o(priv_mode_instr),
    .priv_mode_data_o (priv_mode_data),
    .debug_mode_o     (debug_mode),

    .tsmap_cs_o       (),
    .tsmap_addr_o     (),
    .tsmap_rdata_i    ('0),
    .cheri_fatal_err_o(),

    .fencei_o         (fencei),
    .core_sleep_o     (core_sleep),

    .crash_pc_o       (crash_dump.current_pc),
    .crash_pc_nxt_o   (crash_dump.next_pc),
    .crash_data_addr_o(crash_dump.last_data_addr),
    .crash_mepc_o     (crash_dump.exception_pc),
    .crash_mtval_o    (crash_dump.exception_addr),
    .crash_exc_o      (exc_taken),
    .crash_mret_o     (mret),

    .irq_software_i,
    .irq_timer_i      (irq_timer),
    .irq_external_i,
    .irq_fast_i       ('0),
    .debug_req_i      (debug_req && !fatal_err_q)
  );

  // The debug module makes its request in logic, and the core's next fetch address depends on it: a
  // register keeps the two apart.
  prim_flop u_debug_req (
    .clk_i,
    .rst_ni,
    .d_i (debug_req_i),
    .q_o (debug_req)
  );

  // Asleep: the core waits, and no fetch is in flight or about to be. (Its loads and stores are
  // done before it waits.) A register, because pwrmgr is on another clock: no glitches.
  logic icache_busy, core_sleeping_d, core_sleeping_q;
  assign core_sleeping_d = core_sleep && !icache_busy && !(instr_req && fetch_enable);
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      core_sleeping_q <= 1'b0;
    end else begin
      core_sleeping_q <= core_sleeping_d;
    end
  end
  assign pwrmgr_o.core_sleeping = core_sleeping_q;

  // As in rv_core_ibex, an exception before the MRET of an earlier one is a double fault.
  // Interrupts don't count.
  logic exc_seen_d, exc_seen_q;
  assign double_fault = exc_taken && exc_seen_q;
  assign exc_seen_d   = (exc_seen_q || exc_taken) && !mret;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      exc_seen_q <= 1'b0;
    end else begin
      exc_seen_q <= exc_seen_d;
    end
  end

  if (CrashDump) begin : gen_crash_dump
    // At a double fault, the program counter and address of the earlier exception are kept too.
    logic        prev_valid_d, prev_valid_q;
    logic [31:0] prev_exc_pc_d, prev_exc_pc_q, prev_exc_addr_d, prev_exc_addr_q;
    assign prev_valid_d    = prev_valid_q || double_fault;
    assign prev_exc_pc_d   = double_fault ? crash_dump.exception_pc : prev_exc_pc_q;
    assign prev_exc_addr_d = double_fault ? crash_dump.exception_addr : prev_exc_addr_q;
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        prev_valid_q    <= 1'b0;
        prev_exc_pc_q   <= '0;
        prev_exc_addr_q <= '0;
      end else begin
        prev_valid_q    <= prev_valid_d;
        prev_exc_pc_q   <= prev_exc_pc_d;
        prev_exc_addr_q <= prev_exc_addr_d;
      end
    end
    assign crash_dump_o.current             = crash_dump;
    assign crash_dump_o.prev_valid          = prev_valid_q;
    assign crash_dump_o.prev_exception_pc   = prev_exc_pc_q;
    assign crash_dump_o.prev_exception_addr = prev_exc_addr_q;
  end else begin : gen_no_crash_dump
    logic unused_crash_dump;
    assign unused_crash_dump = ^crash_dump;
    assign crash_dump_o      = '0;
  end

  /////////
  // PMP //
  /////////

  if (PMPEnable) begin : gen_pmp
    // A fetch is checked in the cycle after its grant, when its address is in a register, with the
    // privilege mode and the PMP registers of that cycle. If those change, the core throws away
    // what it has fetched. Each half of a fetch is checked by itself.
    logic [31:3]        fetch_addr_q;
    ibex_pkg::pmp_cfg_t csr_cfg[PMPNumRegions];

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        fetch_addr_q <= '0;
      end else if (instr_req && instr_gnt) begin
        fetch_addr_q <= instr_addr[31:3];
      end
    end

    for (genvar i = 0; i < PMPNumRegions; i++) begin : gen_cfg
      assign csr_cfg[i] = ibex_pkg::pmp_cfg_t'(pmp_cfg[i]);
    end

    kudu_pmp #(
      .DmBaseAddr    (DmBaseAddr),
      .DmAddrMask    (DmAddrMask),
      .PMPGranularity(PMPGranularity),
      .PMPNumRegions (PMPNumRegions)
    ) u_pmp (
      .csr_pmp_cfg_i    (csr_cfg),
      .csr_pmp_addr_i   (pmp_addr),
      .csr_pmp_mseccfg_i(ibex_pkg::pmp_mseccfg_t'(pmp_mseccfg)),
      .debug_mode_i     (debug_mode),
      .fetch_priv_mode_i(ibex_pkg::priv_lvl_e'(priv_mode_instr)),
      .fetch_addr_i     (fetch_addr_q),
      .fetch_err_o      (instr_pmp_err),
      .data_priv_mode_i (ibex_pkg::priv_lvl_e'(priv_mode_data)),
      .data_addr_i      (data_addr),
      .data_we_i        (data_we),
      .data_err_o       (data_pmp_err)
    );
  end else begin : gen_no_pmp
    logic unused_pmp;
    always_comb begin
      unused_pmp = ^{pmp_mseccfg, priv_mode_instr, priv_mode_data, debug_mode};
      for (int unsigned i = 0; i < PMPNumRegions; i++) unused_pmp ^= ^{pmp_cfg[i], pmp_addr[i]};
    end
    assign instr_pmp_err = '0;
    assign data_pmp_err  = 1'b0;
  end

  ///////////
  // Fetch //
  ///////////

  logic        cache_gnt;
  logic        ibus_req, ibus_gnt, ibus_rvalid, ibus_err;
  logic [31:0] ibus_addr, ibus_rdata;

  // While fetch is disabled a request from the core waits here. After an error that stops the core,
  // it doesn't get the responses of earlier requests either.
  logic cache_rvalid;
  assign instr_gnt    = cache_gnt && fetch_enable;
  assign instr_rvalid = cache_rvalid && !fatal_err_q;

  kudu_icache #(
    .MaxBusReqs  (MaxFetchReqs),
    .UncachedEn  (1'b1),
    .UncachedBase(DmBaseAddr),
    .UncachedMask(DmAddrMask)
  ) u_icache (
    .clk_i,
    .rst_ni,
    .enable_i     (reg2hw.icache_ctrl.q),
    .inval_i      (fencei),
    .core_req_i   (instr_req && fetch_enable),
    .core_gnt_o   (cache_gnt),
    .core_addr_i  (instr_addr),
    .core_deny_i  (instr_pmp_err),
    .core_rvalid_o(cache_rvalid),
    .core_rdata_o (instr_rdata),
    .core_err_o   (instr_err),
    .busy_o       (icache_busy),
    .bus_req_o    (ibus_req),
    .bus_gnt_i    (ibus_gnt),
    .bus_addr_o   (ibus_addr),
    .bus_rvalid_i (ibus_rvalid),
    .bus_rdata_i  (ibus_rdata),
    .bus_err_i    (ibus_err),
    .ev_hit_o     (),
    .ev_miss_o    ()
  );

  // The adapters check the integrity of each response's control bits, not of its data (as
  // rv_core_ibex does when Ibex has no lockstep): the core reads ahead, also in memory that was
  // never written and has no valid check bits.
  tlul_pkg::tl_h2d_t ibus_h2d, dbus_h2d;
  tlul_pkg::tl_d2h_t ibus_d2h, dbus_d2h;

  // SEC_CM: BUS.INTEGRITY
  tlul_adapter_host #(
    .MAX_REQS         (MaxFetchReqs),
    .EnableDataIntgGen(1)
  ) u_ibus_adapter (
    .clk_i,
    .rst_ni,
    .req_i       (ibus_req),
    .gnt_o       (ibus_gnt),
    .addr_i      (ibus_addr),
    .we_i        (1'b0),
    .wdata_i     ('0),
    .wdata_intg_i('0),
    .be_i        (4'hF),
    .instr_type_i(prim_mubi_pkg::MuBi4True),
    .user_rsvd_i ('0),
    .valid_o     (ibus_rvalid),
    .rdata_o     (ibus_rdata),
    .rdata_intg_o(),
    .err_o       (ibus_err),
    .intg_err_o  (ibus_intg_err),
    .tl_o        (ibus_h2d),
    .tl_i        (ibus_d2h)
  );

  tlul_fifo_sync #(
    .ReqPass (FifoPass),
    .RspPass (FifoPass),
    .ReqDepth(FifoDepth),
    .RspDepth(FifoDepth)
  ) u_ibus_fifo (
    .clk_i,
    .rst_ni,
    .tl_h_i     (ibus_h2d),
    .tl_h_o     (ibus_d2h),
    .tl_d_o     (corei_tl_h_o),
    .tl_d_i     (corei_tl_h_i),
    .spare_req_i(1'b0),
    .spare_req_o(),
    .spare_rsp_i(1'b0),
    .spare_rsp_o()
  );

  //////////
  // Data //
  //////////

  // SEC_CM: BUS.INTEGRITY
  tlul_adapter_host #(
    .MAX_REQS         (2),
    .EnableDataIntgGen(1)
  ) u_dbus_adapter (
    .clk_i,
    .rst_ni,
    .req_i       (data_req && !data_pmp_err),
    .gnt_o       (data_gnt),
    .addr_i      (data_addr),
    .we_i        (data_we),
    .wdata_i     (data_wdata),
    .wdata_intg_i('0),
    .be_i        (data_be),
    .instr_type_i(prim_mubi_pkg::MuBi4False),
    .user_rsvd_i ('0),
    .valid_o     (data_rvalid),
    .rdata_o     (data_rdata),
    .rdata_intg_o(),
    .err_o       (data_err),
    .intg_err_o  (dbus_intg_err),
    .tl_o        (dbus_h2d),
    .tl_i        (dbus_d2h)
  );

  tlul_fifo_sync #(
    .ReqPass (FifoPass),
    .RspPass (FifoPass),
    .ReqDepth(FifoDepth),
    .RspDepth(FifoDepth)
  ) u_dbus_fifo (
    .clk_i,
    .rst_ni,
    .tl_h_i     (dbus_h2d),
    .tl_h_o     (dbus_d2h),
    .tl_d_o     (cored_tl_h_o),
    .tl_d_i     (cored_tl_h_i),
    .spare_req_i(1'b0),
    .spare_req_o(),
    .spare_rsp_i(1'b0),
    .spare_rsp_o()
  );

  ///////////////////////
  // Errors and alerts //
  ///////////////////////

  assign hw2reg.err_status.reg_intg_err.d    = 1'b1;
  assign hw2reg.err_status.reg_intg_err.de   = reg_intg_err;
  assign hw2reg.err_status.fatal_intg_err.d  = 1'b1;
  assign hw2reg.err_status.fatal_intg_err.de = ibus_intg_err | dbus_intg_err;
  assign hw2reg.err_status.double_fault.d    = 1'b1;
  assign hw2reg.err_status.double_fault.de   = double_fault_err;

  logic [NumAlerts-1:0] alert_test, alert_events, alert_acks;

  assign alert_test[AlertFatalSwErrIdx] = reg2hw.alert_test.fatal_sw_err.q &
                                          reg2hw.alert_test.fatal_sw_err.qe;
  assign alert_test[AlertRecovSwErrIdx] = reg2hw.alert_test.recov_sw_err.q &
                                          reg2hw.alert_test.recov_sw_err.qe;
  assign alert_test[AlertFatalHwErrIdx] = reg2hw.alert_test.fatal_hw_err.q &
                                          reg2hw.alert_test.fatal_hw_err.qe;

  assign alert_events[AlertFatalSwErrIdx] =
      prim_mubi_pkg::mubi4_test_true_loose(prim_mubi_pkg::mubi4_t'(reg2hw.sw_fatal_err.q));
  assign alert_events[AlertRecovSwErrIdx] =
      prim_mubi_pkg::mubi4_test_true_loose(prim_mubi_pkg::mubi4_t'(reg2hw.sw_recov_err.q));
  assign alert_events[AlertFatalHwErrIdx] = reg_intg_err | fatal_err_q;

  // The recoverable alert is sent once and silenced until activated again.
  assign hw2reg.sw_recov_err.de = alert_acks[AlertRecovSwErrIdx];
  assign hw2reg.sw_recov_err.d  = prim_mubi_pkg::MuBi4False;

  logic unused_alert_acks;
  assign unused_alert_acks = ^alert_acks;

  for (genvar i = 0; i < NumAlerts; i++) begin : gen_alert_senders
    prim_alert_sender #(
      .AsyncOn   (AlertAsyncOn[i]),
      .SkewCycles(AlertSkewCycles),
      .IsFatal   (AlertIsFatal[i])
    ) u_alert_sender (
      .clk_i,
      .rst_ni,
      .alert_test_i (alert_test[i]),
      .alert_req_i  (alert_events[i]),
      .alert_ack_o  (alert_acks[i]),
      .alert_state_o(),
      .alert_rx_i   (alert_rx_i[i]),
      .alert_tx_o   (alert_tx_o[i])
    );
  end

  ///////////////////////
  // Simulation window //
  ///////////////////////

  // Buffers keep the names, so that a test bench can connect a simulation SRAM here.
  logic [$bits(tlul_pkg::tl_h2d_t)-1:0] tl_win_h2d_int;
  logic [$bits(tlul_pkg::tl_d2h_t)-1:0] tl_win_d2h_int;
  tlul_pkg::tl_d2h_t tl_win_d2h_err_rsp;

  prim_buf #(
    .Width($bits(tlul_pkg::tl_h2d_t))
  ) u_tlul_req_buf (
    .in_i (tl_win_h2d),
    .out_o(tl_win_h2d_int)
  );

  prim_buf #(
    .Width($bits(tlul_pkg::tl_d2h_t))
  ) u_tlul_rsp_buf (
    .in_i (tl_win_d2h_err_rsp),
    .out_o(tl_win_d2h_int)
  );

  // RV_CORE_KUDU_SIM_SRAM leaves the response undriven for the test bench: Verilator has no force.
`ifdef RV_CORE_KUDU_SIM_SRAM
`ifdef SYNTHESIS
  // Induce a compilation error by instantiating a non-existent module.
  illegal_preprocessor_branch_taken u_illegal_preprocessor_branch_taken();
`endif
  logic unused_tl_win_d2h;
  assign unused_tl_win_d2h = ^tl_win_d2h_int;
`else
  assign tl_win_d2h = tlul_pkg::tl_d2h_t'(tl_win_d2h_int);
`endif

  tlul_err_resp u_sim_win_rsp (
    .clk_i,
    .rst_ni,
    .tl_h_i(tlul_pkg::tl_h2d_t'(tl_win_h2d_int)),
    .tl_h_o(tl_win_d2h_err_rsp)
  );

  ////////////////
  // Assertions //
  ////////////////

  `ASSERT_KNOWN(CfgTlODValidKnown_A, cfg_tl_d_o.d_valid)
  `ASSERT_KNOWN(CfgTlOAReadyKnown_A, cfg_tl_d_o.a_ready)
  `ASSERT_KNOWN(CoreiTlOAValidKnown_A, corei_tl_h_o.a_valid)
  `ASSERT_KNOWN(CoredTlOAValidKnown_A, cored_tl_h_o.a_valid)
  `ASSERT_KNOWN(AlertsKnown_A, alert_tx_o)

  // TL-UL does not allow a request to be withdrawn or changed while it waits. One that the PMP
  // forbids doesn't get there.
  `ASSERT(DataReqHeld_A, data_req && !data_pmp_err && !data_gnt |=>
          data_req && $stable({data_we, data_be, data_addr, data_wdata}))
  `ASSERT(FetchReqHeld_A, ibus_req && !ibus_gnt |=> ibus_req && $stable(ibus_addr))

  // Alert assertions for reg_we onehot check
  `ASSERT_PRIM_REG_WE_ONEHOT_ERROR_TRIGGER_ALERT(RegWeOnehotCheck_A, u_reg_cfg,
                                                 alert_tx_o[AlertFatalHwErrIdx])
endmodule
