// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Unit test of usb_ohci (dv/run.sh, Verilator --binary --timing), with NumPorts root-hub ports, a
// PhyClkMhz PHY clock and nothing attached to the ports:
// - STATUS: the PHY side's reset, port power and overcurrent;
// - the window: HcRevision, HcRhDescriptorA's port count, HcFmInterval and HcHCCA written and
//   read back, through TL-UL with integrity;
// - DMA: in the operational state the controller writes its frame number into the HCCA, in a
//   TL-UL memory (tlul_adapter_sram, integrity checked both ways);
// - the interrupt: the controller's start-of-frame interrupt through INTR_STATE and INTR_ENABLE,
//   cleared in the controller; INTR_TEST (held until written 0, as for any status interrupt);
// - the alert: ALERT_TEST, seen by an alert receiver; and no other alert during the test.
// Prints PASS or FAIL.

`timescale 1ns / 1ps

module usb_ohci_tb #(
  parameter int NumPorts = 1,
  parameter int PhyClkMhz = 60  // 60: the TUSB1210's ULPI_CLK; 48: Wren's usb clock
);
  import tlul_pkg::*;

  // usb_ohci's registers, and the controller's at their OHCI offsets in the window.
  localparam logic [31:0] IntrState   = 32'h0;
  localparam logic [31:0] IntrEnable  = 32'h4;
  localparam logic [31:0] IntrTest    = 32'h8;
  localparam logic [31:0] AlertTest   = 32'hc;
  localparam logic [31:0] Status      = 32'h10;
  localparam logic [31:0] BuildConfig = 32'h14;
  localparam logic [31:0] Window      = 32'h1000;
  localparam logic [31:0] HcRevision  = Window + 32'h00;
  localparam logic [31:0] HcControl   = Window + 32'h04;
  localparam logic [31:0] HcIntStatus = Window + 32'h0c;
  localparam logic [31:0] HcIntEnable = Window + 32'h10;
  localparam logic [31:0] HcIntDisable = Window + 32'h14;
  localparam logic [31:0] HcHCCA      = Window + 32'h18;
  localparam logic [31:0] HcFmInterval = Window + 32'h34;
  localparam logic [31:0] HcFmNumber  = Window + 32'h3c;
  localparam logic [31:0] HcRhDescA   = Window + 32'h48;
  localparam logic [31:0] HcRhStatus  = Window + 32'h50;

  localparam logic [31:0] OhciMie = 32'h8000_0000;
  localparam logic [31:0] OhciSf  = 32'h0000_0004;  // start of frame
  localparam logic [31:0] OhciOperational = 32'h0000_0080;  // HcControl.HCFS = USBOPERATIONAL

  // The memory the DMA reaches: 16 KiB at MemBase, the HCCA in it.
  localparam int unsigned MemAw   = 12;  // words
  localparam logic [31:0] MemBase = 32'h1000_0000;
  localparam logic [31:0] Hcca    = MemBase + 32'h100;

  /////////////////////
  // Clocks, resets  //
  /////////////////////

  logic clk = 1'b0, clk_phy = 1'b0, rst_n = 1'b0, rst_phy_n = 1'b0;
  always #10 clk = !clk;        // 50 MHz, as Wren's main clock on the Genesys 2
  always #(500.0 / PhyClkMhz) clk_phy = !clk_phy;

  int unsigned errors = 0;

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

  tl_h2d_t tl_h2d, dma_h2d;
  tl_d2h_t tl_d2h, dma_d2h;
  prim_alert_pkg::alert_rx_t [0:0] alert_rx;
  prim_alert_pkg::alert_tx_t [0:0] alert_tx;
  logic                intr_ohci;
  logic [NumPorts-1:0] tx_dp, tx_dn, tx_oe, power;
  logic [NumPorts-1:0] overcurrent = '0;

  usb_ohci #(
    .NumPorts (NumPorts),
    .PhyClkMhz(PhyClkMhz)
  ) dut (
    .clk_i            (clk),
    .rst_ni           (rst_n),
    .clk_phy_i        (clk_phy),
    .rst_phy_ni       (rst_phy_n),
    .tl_d_i           (tl_h2d),
    .tl_d_o           (tl_d2h),
    .dma_tl_h_o       (dma_h2d),
    .dma_tl_h_i       (dma_d2h),
    .alert_rx_i       (alert_rx),
    .alert_tx_o       (alert_tx),
    .intr_ohci_o      (intr_ohci),
    .usb_tx_dp_o      (tx_dp),
    .usb_tx_dn_o      (tx_dn),
    .usb_tx_oe_o      (tx_oe),
    // Nothing attached: the host's pull-downs hold both lines low (SE0).
    .usb_rx_dp_i      ('0),
    .usb_rx_dn_i      ('0),
    .usb_power_o      (power),
    .usb_overcurrent_i(overcurrent)
  );

  ////////////////////////////////////////
  // Register accesses: a TL-UL host    //
  ////////////////////////////////////////

  logic        h_req = 1'b0, h_we = 1'b0, h_gnt, h_valid, h_err, h_intg_err;
  logic [31:0] h_addr = '0, h_wdata = '0, h_rdata;

  tlul_adapter_host #(
    .MAX_REQS              (1),
    .EnableDataIntgGen     (1),
    .EnableRspDataIntgCheck(1)
  ) u_host (
    .clk_i       (clk),
    .rst_ni      (rst_n),
    .req_i       (h_req),
    .gnt_o       (h_gnt),
    .addr_i      (h_addr),
    .we_i        (h_we),
    .wdata_i     (h_wdata),
    .wdata_intg_i('0),
    .be_i        (4'hf),
    .instr_type_i(prim_mubi_pkg::MuBi4False),
    .user_rsvd_i ('0),
    .valid_o     (h_valid),
    .rdata_o     (h_rdata),
    .rdata_intg_o(),
    .err_o       (h_err),
    .intg_err_o  (h_intg_err),
    .tl_o        (tl_h2d),
    .tl_i        (tl_d2h)
  );

  task automatic access(input bit we, input logic [31:0] addr, input logic [31:0] wdata,
                        output logic [31:0] rdata);
    @(negedge clk);
    h_req = 1'b1;
    h_we = we;
    h_addr = addr;
    h_wdata = wdata;
    do @(posedge clk); while (!h_gnt);
    @(negedge clk);
    h_req = 1'b0;
    while (!h_valid) @(negedge clk);
    rdata = h_rdata;
    if (h_err || h_intg_err) begin
      fail($sformatf("%s %08x: TL-UL error", we ? "write" : "read", addr));
    end
  endtask

  task automatic wr(input logic [31:0] addr, input logic [31:0] data);
    logic [31:0] unused;
    access(1'b1, addr, data, unused);
  endtask

  task automatic rd(input logic [31:0] addr, output logic [31:0] data);
    access(1'b0, addr, '0, data);
  endtask

  ///////////////////////////////////
  // DMA: a TL-UL memory           //
  ///////////////////////////////////

  logic             m_req, m_we, m_rvalid = 1'b0;
  logic [MemAw-1:0] m_addr;
  logic [31:0]      m_wdata, m_wmask, m_rdata = '0;
  logic             m_intg_err;
  logic [31:0]      mem [2**MemAw];
  int unsigned      dma_reads = 0, dma_writes = 0, dma_outside = 0;

  tlul_adapter_sram #(
    .SramAw          (MemAw),
    .SramDw          (32),
    .Outstanding     (2),
    .ByteAccess      (1),
    .CmdIntgCheck    (1),
    .EnableRspIntgGen(1),
    .EnableDataIntgGen(1)
  ) u_mem (
    .clk_i                     (clk),
    .rst_ni                    (rst_n),
    .tl_i                      (dma_h2d),
    .tl_o                      (dma_d2h),
    .en_ifetch_i               (prim_mubi_pkg::MuBi4False),
    .req_o                     (m_req),
    .req_type_o                (),
    .gnt_i                     (1'b1),
    .we_o                      (m_we),
    .addr_o                    (m_addr),
    .wdata_o                   (m_wdata),
    .wmask_o                   (m_wmask),
    .intg_error_o              (m_intg_err),
    .user_rsvd_o               (),
    .rdata_i                   (m_rdata),
    .rvalid_i                  (m_rvalid),
    .rerror_i                  (2'b00),
    .compound_txn_in_progress_o(),
    .readback_en_i             (prim_mubi_pkg::MuBi4False),
    .readback_error_o          (),
    .wr_collision_i            (1'b0),
    .write_pending_i           (1'b0)
  );

  // One cycle to answer a read; writes are acknowledged by the adapter. The adapter keeps only the
  // low address bits, so check that each access is inside the memory.
  always_ff @(posedge clk) begin
    m_rvalid <= m_req && !m_we;
    if (m_req) begin
      if (dma_h2d.a_address[31:MemAw+2] != MemBase[31:MemAw+2]) dma_outside <= dma_outside + 1;
      if (m_we) begin
        mem[m_addr] <= (mem[m_addr] & ~m_wmask) | (m_wdata & m_wmask);
        dma_writes <= dma_writes + 1;
      end else begin
        m_rdata <= mem[m_addr];
        dma_reads <= dma_reads + 1;
      end
    end
  end

  ////////////
  // Alerts //
  ////////////

  logic alert, alert_integ_fail;
  int unsigned alerts = 0;

  prim_alert_receiver #(
    .AsyncOn(1'b1)
  ) u_alert_rx (
    .clk_i       (clk),
    .rst_ni      (rst_n),
    .init_trig_i (prim_mubi_pkg::MuBi4False),
    .ping_req_i  (1'b0),
    .ping_ok_o   (),
    .integ_fail_o(alert_integ_fail),
    .alert_o     (alert),
    .alert_rx_o  (alert_rx[0]),
    .alert_tx_i  (alert_tx[0])
  );

  always_ff @(posedge clk) if (rst_n && alert) alerts <= alerts + 1;

  //////////
  // Test //
  //////////

  task automatic wait_clk(input int unsigned n);
    repeat (n) @(posedge clk);
  endtask

  // Wait for intr_ohci, up to max_cycles of clk; returns whether it came.
  task automatic wait_intr(input int unsigned max_cycles, output bit seen);
    seen = 1'b0;
    for (int unsigned i = 0; i < max_cycles && !seen; i++) begin
      @(posedge clk);
      seen = intr_ohci;
    end
  endtask

  initial begin
    logic [31:0] v, fn0, fn1;
    bit seen;
    logic [NumPorts-1:0] all_ports = '1;

    for (int i = 0; i < 2**MemAw; i++) mem[i] = '0;

    wait_clk(5);
    rst_n = 1'b1;
    wait_clk(5);

    // The PHY side is held in reset first (its clock may not run yet).
    rd(Status, v);
    check(v[0] == 1'b0,
          $sformatf("STATUS.phy_active clear while rst_phy_ni is asserted (%08x)", v));
    rst_phy_n = 1'b1;
    wait_clk(10);
    rd(Status, v);
    check(v[0] == 1'b1, $sformatf("STATUS.phy_active set after rst_phy_ni (%08x)", v));
    check(v[15:1] == 15'h0 && v[31:17] == 15'h0, "STATUS: no port power, no overcurrent");
    rd(BuildConfig, v);
    check(v == {16'h0, 8'(PhyClkMhz), 4'h0, 4'(NumPorts)},
          $sformatf("BUILD_CONFIG = %08x: NumPorts %0d, PhyClkMhz %0d", v, NumPorts, PhyClkMhz));

    // The controller's registers.
    rd(HcRevision, v);
    check(v[7:0] == 8'h10, $sformatf("HcRevision = %08x (OHCI 1.0)", v));
    rd(HcRhDescA, v);
    check(v[7:0] == NumPorts, $sformatf("HcRhDescriptorA = %08x: NDP %0d", v, v[7:0]));
    wr(HcFmInterval, 32'ha778_2edf);
    rd(HcFmInterval, v);
    check(v == 32'ha778_2edf, $sformatf("HcFmInterval written and read back (%08x)", v));
    wr(HcHCCA, Hcca);
    rd(HcHCCA, v);
    check(v == Hcca, $sformatf("HcHCCA written and read back (%08x)", v));

    // Port power (ganged: HcRhStatus.LPSC sets all ports) out, and into STATUS.
    wr(HcRhStatus, 32'h0001_0000);
    wait_clk(20);
    check(power == all_ports, $sformatf("usb_power_o on (%b)", power));
    rd(Status, v);
    check(v[15:1] == 15'(all_ports), $sformatf("STATUS.power (%08x)", v));
    overcurrent[0] = 1'b1;
    wait_clk(10);
    rd(Status, v);
    check(v[31:17] == 15'h1, $sformatf("STATUS.overcurrent follows usb_overcurrent_i (%08x)", v));
    overcurrent[0] = 1'b0;
    wr(HcRhStatus, 32'h0000_0001);  // LPS: power off
    wait_clk(20);
    check(power == '0, $sformatf("usb_power_o off (%b)", power));

    // Operational: frames start, the controller writes its frame number into the HCCA (DMA) and
    // raises the start-of-frame interrupt.
    check(!intr_ohci, "no interrupt before the controller's is enabled");
    wr(IntrEnable, 32'h1);
    wr(HcIntEnable, OhciMie | OhciSf);
    wr(HcControl, OhciOperational);
    wait_intr(200_000, seen);  // 4 ms
    check(seen, "start-of-frame interrupt on intr_ohci_o");
    rd(IntrState, v);
    check(v[0], "INTR_STATE.ohci set");
    rd(HcIntStatus, v);
    check((v & OhciSf) != 0, $sformatf("HcInterruptStatus.SF (%08x)", v));
    wait_clk(60_000);  // more than a frame
    fn0 = mem[(Hcca + 32'h80 - MemBase) >> 2];
    wait_clk(60_000);
    fn1 = mem[(Hcca + 32'h80 - MemBase) >> 2];
    check(dma_writes > 0 && fn1[15:0] != fn0[15:0],
          $sformatf("frame number DMA'd into the HCCA: %0d then %0d (%0d DMA writes, %0d reads)",
                    fn0[15:0], fn1[15:0], dma_writes, dma_reads));
    rd(HcFmNumber, v);
    check(v[15:0] - fn1[15:0] <= 2, $sformatf("HcFmNumber %0d near the HCCA's", v[15:0]));
    check(dma_outside == 0, "DMA only inside the memory");

    // Cleared in the controller (with SF off, so it stays cleared).
    wr(HcIntDisable, OhciSf);
    wr(HcIntStatus, OhciSf);
    wait_clk(5);
    check(!intr_ohci, "interrupt clears when SF is cleared in the controller");
    rd(IntrState, v);
    check(!v[0], "INTR_STATE.ohci clear");

    // INTR_TEST raises the interrupt; for a status interrupt it holds until written 0.
    fork
      wr(IntrTest, 32'h1);
      wait_intr(20, seen);
    join
    check(seen, "INTR_TEST raises intr_ohci_o");
    wait_clk(5);
    check(intr_ohci, "and holds it");
    wr(IntrTest, 32'h0);
    wait_clk(5);
    check(!intr_ohci, "until INTR_TEST is written 0");

    // ALERT_TEST sends the fatal alert; nothing else did.
    check(alerts == 0 && !alert_integ_fail, $sformatf("no alert so far (%0d)", alerts));
    wr(AlertTest, 32'h1);
    wait_clk(50);
    check(alerts > 0, "ALERT_TEST sends fatal_fault");

    if (errors == 0) $display("PASS (NumPorts %0d)", NumPorts);
    else $display("FAIL (NumPorts %0d): %0d errors", NumPorts, errors);
    $finish;
  end

  // A time limit.
  initial begin
    #20ms;
    $display("FAIL: timeout");
    $finish;
  end

endmodule
