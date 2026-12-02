// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Test of usb_ulpi_fs_serial against ulpi_phy_model: PHY reset and watchdog retry, setup
// writes, VBUS by RX CMD and by polling, serial mode data paths in both TX encodings, pull-up
// changes (and their wait for the end of a transmit), a register write interrupted by an RX
// CMD, VBUS loss by INT, and a spurious or stuck INT. Throughout, the link must never drive the
// bus with the PHY, and usbdev must see either the PHY's receivers or SE0.
//
// With Host set, the host role instead: setup with the pulldowns and straight into serial mode,
// a device's connect, the host's transmit, port power on and off (CPEN, waiting for the end of a
// transmit), a VBUS fault (INT with the port powered, also as a short pulse) reported without
// leaving serial mode and cleared by switching the power off, INT after the power is off not
// taken as a fault, and the PHY reset by the watchdog with the port power restored after it.
// The host role runs with DropTxEcho and the PHY's receivers RxDelay cycles late, and checks
// that the controller doesn't see the echo of its own transmit but does see a reply straight
// after it, and that an echo with no end of packet is released after EchoMaxCycles. It then
// follows the device's speed: the host's own long K is ignored, a low-speed device switches
// XcvrSelect to LS (the controller seeing its idle J throughout), its resume K doesn't switch
// back, its echo is blanked as low-speed idle, a full-speed device after a disconnect switches
// back, the same speed again changes nothing, and a low-speed device is found again after a PHY
// reset.

`timescale 1ns / 1ps

module usb_ulpi_fs_serial_tb #(
  parameter bit Host       = 1'b0,
  // The host role's checks of the echo blanking need it
  parameter bit DropTxEcho = Host
);
  import usb_ulpi_pkg::*;

  localparam realtime RefPeriod = 100ns; // 10 MHz reference clock
  localparam int unsigned PollCycles = 300;
  localparam string       TbName     = Host ? "usb_ulpi_fs_serial_tb (host)" :
                                              "usb_ulpi_fs_serial_tb";
  // The receivers' lag (pads and PHY) in the host role; the device role keeps none.
  localparam int unsigned RxDelay    = Host ? 3 : 0;
  // DropTxEcho: the longest wait for an echo's end of packet (the bridge's default)
  localparam int unsigned EchoMaxCycles = 40;
  // Host: the speed detection's times, shortened
  localparam int unsigned SpeedSe0Cycles  = 30;
  localparam int unsigned SpeedIdleCycles = 120;

  logic clk_ref = 1'b0, rst_ref_n = 1'b0, en = 1'b0;
  always #(RefPeriod / 2) clk_ref = !clk_ref;

  logic       ulpi_clk, ulpi_rst_n, ulpi_dir, ulpi_nxt, ulpi_stp;
  logic [7:0] link_data, link_oe, phy_data, phy_oe, bus;

  // usbdev side
  logic pullup_req = 1'b0, use_d_se0 = 1'b0, tx_d = 1'b0, tx_se0 = 1'b0;
  logic usb_dp = 1'b0, usb_dn = 1'b0, tx_oe = 1'b0;
  logic rx_dp, rx_dn, rx_d, sense;
  logic vbus_power = 1'b0, vbus_fault;
  logic [7:0] debug;

  // PHY controls
  logic sess_valid = 1'b0, host_en = 1'b0, host_dp = 1'b0, host_dm = 1'b0, dev_attach = 1'b0;
  logic dev_ls_attach = 1'b0, xcvr_ls;
  logic echo_watch = 1'b0, ls_watch = 1'b0;
  logic [1:0] echo_idle = 2'b10;   // the idle J the controller sees during an echo
  logic suppress_rxcmd = 1'b0, no_clock = 1'b0, clock_stop = 1'b0, force_int = 1'b0;
  logic line_dp, line_dm, phy_serial, cpen;
  // Host role: VBUS follows CPEN, unless shorted (an overload) or held up (decaying after the
  // supply is switched off).
  logic vbus_short = 1'b0, vbus_hold = 1'b0, phy_sess_valid;
  assign phy_sess_valid = Host ? ((cpen && !vbus_short) || vbus_hold) : sess_valid;
  int   abort_req = 0;
  int   phy_errors, phy_entries, phy_aborts, phy_rx_aborts, phy_rxcmds;

  int errors = 0;

  // The host sending: packet-length bursts (32 bit times, the line changing every bit, SE0 every
  // fifth) with idle J between them. With no gaps, LineState RX CMDs would never let the link
  // in; a real PHY would be busy with the receive data during a packet anyway.
  logic host_busy = 1'b0;
  always begin
    if (host_busy) begin
      for (int i = 0; i < 32; i++) begin
        {host_dp, host_dm} = (i % 5 == 4) ? 2'b00 : ((i % 2 == 1) ? 2'b10 : 2'b01);
        #83ns;
      end
      {host_dp, host_dm} = 2'b10;
      #1us;
    end else begin
      @(host_busy);
    end
  end

  // The bus: each bit driven by the link or the PHY, pulled down otherwise (as the TUSB1210's
  // pulldowns do before IORST is released).
  for (genvar i = 0; i < 8; i++) begin : gen_bus
    assign bus[i] = link_oe[i] ? link_data[i] : (phy_oe[i] ? phy_data[i] : 1'b0);
  end

  usb_ulpi_fs_serial #(
    .Host             (Host),
    .DropTxEcho       (DropTxEcho),
    .ResetRefCycles   (4),
    .TimeoutRefCycles (200),
    .DirTimeoutCycles (64),
    .PollCycles       (PollCycles),
    .AliveBit         (4),
    .EchoMaxCycles    (EchoMaxCycles),
    .SpeedSe0Cycles   (SpeedSe0Cycles),
    .SpeedIdleCycles  (SpeedIdleCycles)
  ) u_dut (
    .clk_ref_i          (clk_ref),
    .rst_ref_ni         (rst_ref_n),
    .en_i               (en),
    .ulpi_clk_i         (ulpi_clk),
    .ulpi_rst_no        (ulpi_rst_n),
    .ulpi_data_i        (bus),
    .ulpi_data_o        (link_data),
    .ulpi_data_oe_o     (link_oe),
    .ulpi_dir_i         (ulpi_dir),
    .ulpi_nxt_i         (ulpi_nxt),
    .ulpi_stp_o         (ulpi_stp),
    .usb_dp_pullup_en_i (pullup_req),
    .usb_vbus_power_i   (vbus_power),
    .usb_tx_use_d_se0_i (use_d_se0),
    .usb_tx_d_i         (tx_d),
    .usb_tx_se0_i       (tx_se0),
    .usb_dp_i           (usb_dp),
    .usb_dn_i           (usb_dn),
    .usb_tx_oe_i        (tx_oe),
    .usb_rx_dp_o        (rx_dp),
    .usb_rx_dn_o        (rx_dn),
    .usb_rx_d_o         (rx_d),
    .usb_sense_o        (sense),
    .usb_vbus_fault_o   (vbus_fault),
    .debug_o            (debug)
  );

  ulpi_phy_model #(
    .LockCycles (100),
    .RxDelay    (RxDelay)
  ) u_phy (
    .resetb_i         (ulpi_rst_n),
    .clk_o            (ulpi_clk),
    .data_i           (bus),
    .data_o           (phy_data),
    .data_oe_o        (phy_oe),
    .dir_o            (ulpi_dir),
    .nxt_o            (ulpi_nxt),
    .stp_i            (ulpi_stp),
    .sess_valid_i     (phy_sess_valid),
    .host_en_i        (host_en),
    .host_dp_i        (host_dp),
    .host_dm_i        (host_dm),
    .dev_attach_i     (dev_attach),
    .dev_ls_attach_i  (dev_ls_attach),
    .suppress_rxcmd_i (suppress_rxcmd),
    .no_clock_i       (no_clock),
    .clock_stop_i     (clock_stop),
    .force_int_i      (force_int),
    .abort_req_i      (abort_req),
    .line_dp_o        (line_dp),
    .line_dm_o        (line_dm),
    .serial_o         (phy_serial),
    .cpen_o           (cpen),
    .xcvr_ls_o        (xcvr_ls),
    .aborts_o         (phy_aborts),
    .rx_aborts_o      (phy_rx_aborts),
    .rxcmds_o         (phy_rxcmds),
    .errors_o         (phy_errors),
    .entries_o        (phy_entries)
  );

  // Link states, as debug_o[2:0] shows them
  localparam logic [2:0] CodeSync   = 3'd3;
  localparam logic [2:0] CodeSerial = 3'd5;

  // Checks that hold throughout, sampled mid-cycle. Contention is also checked on the reference
  // clock, which runs while the PHY's clock doesn't (before its PLL locks).
  task automatic check_contention();
    if ((link_oe & phy_oe) != 8'h00) begin
      $display("%t ERROR: link and PHY drive the bus together: link 0x%0h phy 0x%0h", $time,
               link_oe, phy_oe);
      errors++;
    end
  endtask
  always @(negedge clk_ref) check_contention();
  always @(negedge ulpi_clk) begin
    check_contention();
    // In serial mode: the PHY's receivers, or (host) the line before a transmit while its echo
    // is blanked.
    if ({rx_dp, rx_dn, rx_d} != 3'b000 &&
        !(phy_serial && {rx_dp, rx_dn, rx_d} ==
          {phy_data[SERIAL_RX_DP], phy_data[SERIAL_RX_DM], phy_data[SERIAL_RX_RCV]}) &&
        !(DropTxEcho && u_dut.echo_blank &&
          {rx_dp, rx_dn, rx_d} == {u_dut.rx_idle[1], u_dut.rx_idle[0], u_dut.rx_idle[1]}) &&
        !(Host && u_dut.hold_q &&
          {rx_dp, rx_dn, rx_d} == {u_dut.hold_line[1], u_dut.hold_line[0], u_dut.hold_line[1]}))
    begin
      $display("%t ERROR: usbdev sees %b%b%b, neither SE0 nor the receivers (%b%b, serial %b)",
               $time, rx_dp, rx_dn, rx_d, phy_data[SERIAL_RX_DP], phy_data[SERIAL_RX_DM],
               phy_serial);
      errors++;
    end
    if (echo_watch && {rx_dp, rx_dn} != echo_idle) begin
      $display("%t ERROR: host: the controller sees %b%b during its echo, not idle J", $time,
               rx_dp, rx_dn);
      errors++;
    end
    if (ls_watch && {rx_dp, rx_dn, rx_d} != 3'b010) begin
      $display("%t ERROR: host: the controller sees %b%b%b, not low-speed idle J", $time,
               rx_dp, rx_dn, rx_d);
      errors++;
    end
  end

  task automatic check(input bit cond, input string what);
    if (!cond) begin
      $display("%t ERROR: ", $time, "check failed: %s", what);
      errors++;
    end
  endtask

  task automatic cycles(input int n);
    repeat (n) @(posedge ulpi_clk);
  endtask

  task automatic wait_code(input logic [2:0] code, input int max_cycles, input string what);
    int n = 0;
    while (debug[2:0] != code && n < max_cycles) begin
      @(posedge ulpi_clk);
      n++;
    end
    check(debug[2:0] == code, what);
  endtask

  task automatic wait_reg(input logic [5:0] addr, input logic [7:0] val, input int max_cycles,
                          input string what);
    int n = 0;
    while (u_phy.regs_q[addr] != val && n < max_cycles) begin
      @(posedge ulpi_clk);
      n++;
    end
    check(u_phy.regs_q[addr] == val, what);
  endtask

  // Wait for the bridge to leave serial mode and come back to it.
  task automatic wait_reentry(input int max_cycles, input string what);
    int entries = phy_entries;
    int n = 0;
    while (!(phy_entries > entries && debug[2:0] == CodeSerial) && n < max_cycles) begin
      @(posedge ulpi_clk);
      n++;
    end
    check(phy_entries > entries && debug[2:0] == CodeSerial, what);
  endtask

  int resets = 0;
  always @(posedge ulpi_rst_n) resets++;

  initial begin
    // RESETB stays low while the PHY isn't selected.
    #(RefPeriod * 5);
    rst_ref_n = 1'b1;
    #(RefPeriod * 20);
    check(!ulpi_rst_n, "RESETB low while en is low");

    // The first time, the PHY's clock never starts: the watchdog resets it again.
    no_clock = 1'b1;
    en       = 1'b1;
    wait (resets == 1);
    wait (!ulpi_rst_n);
    no_clock = 1'b0;
    wait (ulpi_rst_n);
    #1ns;
    check(resets == 2, "PHY reset again by the watchdog");

    if (Host) begin
      host_test();
    end else begin
      device_test();
    end

    cycles(10);
    errors += phy_errors;
    if (errors == 0) begin
      $display("PASS: %s (%0d resets, %0d entries, %0d RX CMDs, %0d+%0d aborts)", TbName, resets,
               phy_entries, phy_rxcmds, phy_aborts, phy_rx_aborts);
    end else begin
      $display("FAIL: %s, %0d errors", TbName, errors);
    end
    $finish;
  end

  task automatic device_test();
    // Setup
    wait_code(CodeSync, 2000, "link set up");
    check(debug[6], "debug: set up");
    check(u_phy.regs_q[OTG_CTRL] == 8'h00, "OTG_CTRL pulldowns off");
    check(u_phy.regs_q[USB_INT_EN_RISE] == 8'h04, "USB_INT_EN_RISE SessValid");
    check(u_phy.regs_q[USB_INT_EN_FALL] == 8'h04, "USB_INT_EN_FALL SessValid");
    check(u_phy.regs_q[IFC_CTRL] == 8'h08, "IFC_CTRL ClockSuspendM");
    check(u_phy.regs_q[FUNC_CTRL] == 8'h41, "FUNC_CTRL pull-up off");
    check(!sense, "no VBUS yet");
    cycles(100);
    check(debug[2:0] == CodeSync && !phy_serial, "stays in synchronous mode without VBUS");

    // VBUS by RX CMD: serial mode.
    sess_valid = 1'b1;
    wait_code(CodeSerial, 200, "serial mode on VBUS (RX CMD)");
    check(phy_serial && sense, "PHY in serial mode, sense high");
    check(u_phy.regs_q[IFC_CTRL] == 8'h09, "IFC_CTRL 6-pin serial");

    // Pull-up on: out of serial mode, FUNC_CTRL, back in.
    pullup_req = 1'b1;
    wait_reg(FUNC_CTRL, 8'h45, 200, "FUNC_CTRL pull-up on");
    wait_code(CodeSerial, 200, "serial again after the pull-up");
    cycles(5);
    check(line_dp && !line_dm, "line J with the pull-up");
    check(rx_dp && !rx_dn && rx_d, "usbdev sees J");

    // Host drives the line: usbdev follows it (the monitor checks every cycle).
    host_en = 1'b1;
    for (int i = 0; i < 32; i++) begin
      {host_dp, host_dm} = (i % 5 == 4) ? 2'b00 : ((i % 2 == 1) ? 2'b10 : 2'b01);
      #83ns;
      check({rx_dp, rx_dn} == {host_dp, host_dm}, "usbdev follows the host");
    end
    host_en = 1'b0;

    // Device transmit, D/SE0 encoding.
    use_d_se0 = 1'b1;
    tx_oe     = 1'b1;
    {tx_d, tx_se0} = 2'b10; #20ns check({line_dp, line_dm} == 2'b10, "tx_d 1: J");
    {tx_d, tx_se0} = 2'b00; #20ns check({line_dp, line_dm} == 2'b01, "tx_d 0: K");
    {tx_d, tx_se0} = 2'b01; #20ns check({line_dp, line_dm} == 2'b00, "tx_se0: SE0");
    // D+/D- encoding.
    use_d_se0 = 1'b0;
    {usb_dp, usb_dn} = 2'b10; #20ns check({line_dp, line_dm} == 2'b10, "dp/dn: J");
    {usb_dp, usb_dn} = 2'b01; #20ns check({line_dp, line_dm} == 2'b01, "dp/dn: K");
    {usb_dp, usb_dn} = 2'b00; #20ns check({line_dp, line_dm} == 2'b00, "dp/dn: SE0");

    // A pull-up change waits for the end of the transmit.
    pullup_req = 1'b0;
    cycles(100);
    check(debug[2:0] == CodeSerial && !ulpi_stp, "no exit while transmitting");
    tx_oe = 1'b0;
    wait_reg(FUNC_CTRL, 8'h41, 200, "FUNC_CTRL pull-up off after the transmit");
    wait_code(CodeSerial, 200, "serial again");

    // A register write interrupted by an RX CMD is retried.
    abort_req  = 1;
    pullup_req = 1'b1;
    wait_reg(FUNC_CTRL, 8'h45, 400, "FUNC_CTRL written after an RX CMD abort");
    check(phy_aborts == 1, "one abort injected");
    wait_code(CodeSerial, 200, "serial again after the abort");

    // VBUS lost in serial mode, straight after the re-entry above (while INT is still settling):
    // INT, out, and stay in synchronous mode.
    sess_valid = 1'b0;
    wait_code(CodeSync, 200, "synchronous mode on VBUS loss (INT)");
    cycles(20);
    check(!sense && !phy_serial, "sense low, PHY out of serial mode");
    cycles(2 * PollCycles);
    check(debug[2:0] != CodeSerial && !phy_serial && !sense,
          "stays out of serial mode without VBUS");

    // VBUS back with no RX CMD: found by polling.
    suppress_rxcmd = 1'b1;
    sess_valid     = 1'b1;
    cycles(20);
    check(debug[2:0] == CodeSync, "no RX CMD: still synchronous");
    wait_code(CodeSerial, PollCycles + 200, "serial mode on VBUS (poll)");
    suppress_rxcmd = 1'b0;

    // A spurious INT (VBUS still present): out and straight back in.
    force_int = 1'b1;
    cycles(3);
    force_int = 1'b0;
    wait_reentry(200, "back in serial mode after a spurious INT");
    check(sense, "sense still high");

    // A stuck INT: at most one more exit, no loop.
    begin
      int entries;
      force_int = 1'b1;
      cycles(10);
      entries = phy_entries;
      cycles(1000);
      check(phy_entries - entries <= 1, "a stuck INT doesn't loop");
      check(debug[2:0] == CodeSerial, "serial mode with INT stuck high");
      force_int = 1'b0;
    end

    // A pull-up change while the host is sending: RX CMDs for LineState arrive every few cycles
    // in synchronous mode, back to back and across the register writes.
    begin
      int rxcmds;
      rxcmds    = phy_rxcmds;
      host_en   = 1'b1;
      host_busy = 1'b1;
      for (int i = 0; i < 8; i++) begin
        cycles(37 + 23 * i);  // spread across the bursts
        pullup_req = !pullup_req;
        wait_reg(FUNC_CTRL, pullup_req ? 8'h45 : 8'h41, 2000,
                 "FUNC_CTRL pull-up change with the host sending");
        wait_code(CodeSerial, 2000, "serial again with the host sending");
      end
      check(phy_rxcmds - rxcmds >= 8, "LineState RX CMDs while out of serial mode");
      host_busy = 1'b0;
      wait (host_dp && !host_dm);
      host_en   = 1'b0;
    end

    // VBUS lost just as the link leaves serial mode for a pull-up change: the PHY is still in
    // serial mode, so it raises INT, not an RX CMD. The link must still see VBUS gone.
    // The host holds the line in J, so the pull-up write doesn't change LineState and no RX CMD
    // for it tells the link about VBUS.
    {host_dp, host_dm} = 2'b10;
    host_en    = 1'b1;
    cycles(20);
    pullup_req = !pullup_req;
    wait (ulpi_stp);
    sess_valid = 1'b0;
    wait_reg(FUNC_CTRL, pullup_req ? 8'h45 : 8'h41, 400,
             "FUNC_CTRL written, VBUS lost at the exit");
    cycles(100);
    check(!sense && !phy_serial, "VBUS loss at the exit seen");
    cycles(2 * PollCycles);
    check(debug[2:0] != CodeSerial && !phy_serial, "stays out of serial mode");
    host_en    = 1'b0;
    sess_valid = 1'b1;
    wait_code(CodeSerial, 400, "serial mode on VBUS again");

    // The PHY's clock stops once set up: the watchdog resets the PHY, and the link sets it up and
    // goes back to serial mode.
    begin
      int r;
      r          = resets;
      clock_stop = 1'b1;
      wait (!ulpi_rst_n);
      clock_stop = 1'b0;
      wait (ulpi_rst_n);
      wait_code(CodeSerial, 2000, "serial mode again after the clock stopped");
      check(resets == r + 1, "one PHY reset for the stopped clock");
    end
  endtask

  task automatic host_test();
    int entries, r;

    // Setup: the host's pulldowns, VBUS off, INT on SessValid falling only, and serial mode
    // without waiting for VBUS.
    wait_code(CodeSerial, 2000, "host: serial mode once set up");
    check(debug[6], "host: debug: set up");
    check(u_phy.regs_q[OTG_CTRL] == 8'h06, "host: OTG_CTRL pulldowns, VBUS off");
    check(u_phy.regs_q[USB_INT_EN_RISE] == 8'h00, "host: USB_INT_EN_RISE none");
    check(u_phy.regs_q[USB_INT_EN_FALL] == 8'h04, "host: USB_INT_EN_FALL SessValid");
    check(u_phy.regs_q[IFC_CTRL] == 8'h09, "host: IFC_CTRL 6-pin serial");
    check(u_phy.regs_q[FUNC_CTRL] == 8'h45, "host: FUNC_CTRL FS, TermSelect (no pull-up)");
    check(!cpen && !vbus_fault, "host: CPEN low, no fault");
    cycles(5);
    check({rx_dp, rx_dn} == 2'b00, "host: nothing attached: SE0");

    // The D+ pull-up input does nothing for a host.
    entries    = phy_entries;
    pullup_req = 1'b1;
    cycles(100);
    check(phy_entries == entries && u_phy.regs_q[FUNC_CTRL] == 8'h45,
          "host: the pull-up request is ignored");
    pullup_req = 1'b0;

    // Port power on: out of serial mode, OTG_CTRL with DrvVbus and DrvVbusExternal, back in.
    vbus_power = 1'b1;
    wait_reg(OTG_CTRL, 8'h66, 200, "host: OTG_CTRL VBUS on");
    wait_code(CodeSerial, 200, "host: serial again after power on");
    check(cpen, "host: CPEN high");
    cycles(20);
    check(!vbus_fault, "host: no fault with VBUS up");

    // A full-speed device attaches: J from its pull-up, which the host controller sees.
    {host_dp, host_dm} = 2'b10;
    host_en = 1'b1;
    cycles(5);
    check(rx_dp && !rx_dn && rx_d, "host: device attached: J");
    for (int i = 0; i < 32; i++) begin
      {host_dp, host_dm} = (i % 5 == 4) ? 2'b00 : ((i % 2 == 1) ? 2'b10 : 2'b01);
      #83ns;
      check({rx_dp, rx_dn} == {host_dp, host_dm}, "host: the controller follows the device");
    end
    {host_dp, host_dm} = 2'b10;
    host_en = 1'b0;

    // A transmit's echo, RxDelay cycles late: the controller sees idle J from the start of the
    // transmit until the echoed end of packet has passed, then the line again. The transmit
    // releases the line one cycle into the J after its SE0, so the echoed SE0 arrives after it.
    dev_attach = 1'b1;
    cycles(5);
    check(rx_dp && !rx_dn, "host: idle J with a device attached");
    use_d_se0  = 1'b0;
    tx_oe      = 1'b1;
    for (int i = 0; i < 12; i++) begin
      if (i < 9) begin
        {usb_dp, usb_dn} = (i % 2 == 0) ? 2'b01 : 2'b10;
      end else begin
        {usb_dp, usb_dn} = (i == 11) ? 2'b10 : 2'b00;
      end
      if (i == 11) cycles(1);
      else #83ns;
    end
    tx_oe      = 1'b0;
    echo_watch = 1'b1;
    cycles(RxDelay + 2); // the echo's tail
    for (int n = 0; n < 8 && u_dut.echo_blank; n++) cycles(1);
    check(!u_dut.echo_blank, "host: echo blanking released after the echoed end of packet");
    echo_watch = 1'b0;
    // The device's reply, straight after: seen.
    {host_dp, host_dm} = 2'b01;
    host_en = 1'b1;
    cycles(RxDelay + 2);
    check(!rx_dp && rx_dn, "host: the device's reply after the echo is seen");
    {host_dp, host_dm} = 2'b10;
    cycles(5);
    host_en    = 1'b0;

    // A transmit whose echo shows activity but no end of packet (the controller stops driving
    // on J, without SE0): nothing in the echo releases the blanking, so EchoMaxCycles does,
    // counted from the transmit's end (through tx_active's synchroniser). The controller sees
    // idle J throughout.
    tx_oe = 1'b1;
    for (int i = 0; i < 8; i++) begin
      {usb_dp, usb_dn} = (i % 2 == 0) ? 2'b01 : 2'b10;
      #83ns;
    end
    tx_oe      = 1'b0;
    echo_watch = 1'b1;
    cycles(EchoMaxCycles - 8);
    check(u_dut.echo_blank, "host: no end of packet: still blanked before EchoMaxCycles");
    for (int n = 0; n < 16 && u_dut.echo_blank; n++) cycles(1);
    check(!u_dut.echo_blank, "host: no end of packet: released after EchoMaxCycles");
    echo_watch = 1'b0;
    cycles(5);
    dev_attach = 1'b0;

    // Host transmit, D+/D- encoding.
    use_d_se0 = 1'b0;
    tx_oe     = 1'b1;
    {usb_dp, usb_dn} = 2'b10; #20ns check({line_dp, line_dm} == 2'b10, "host: dp/dn: J");
    {usb_dp, usb_dn} = 2'b01; #20ns check({line_dp, line_dm} == 2'b01, "host: dp/dn: K");
    {usb_dp, usb_dn} = 2'b00; #20ns check({line_dp, line_dm} == 2'b00, "host: dp/dn: SE0");

    // A power change waits for the end of the transmit.
    vbus_power = 1'b0;
    cycles(100);
    check(debug[2:0] == CodeSerial && !ulpi_stp, "host: no exit while transmitting");
    tx_oe = 1'b0;
    wait_reg(OTG_CTRL, 8'h06, 200, "host: OTG_CTRL VBUS off after the transmit");
    wait_code(CodeSerial, 200, "host: serial again after power off");
    check(!cpen, "host: CPEN low");

    // VBUS lost with the port powered (an overload): INT, a fault, and serial mode kept.
    vbus_power = 1'b1;
    wait_reg(OTG_CTRL, 8'h66, 200, "host: OTG_CTRL VBUS on again");
    wait_code(CodeSerial, 200, "host: serial again");
    cycles(20);
    entries    = phy_entries;
    vbus_short = 1'b1;
    cycles(20);
    check(vbus_fault, "host: VBUS fault reported");
    cycles(200);
    check(vbus_fault && phy_entries == entries && debug[2:0] == CodeSerial,
          "host: fault held, still in serial mode");

    // Software switches the port power off: the fault clears.
    vbus_power = 1'b0;
    wait_reg(OTG_CTRL, 8'h06, 200, "host: OTG_CTRL VBUS off after the fault");
    wait_code(CodeSerial, 200, "host: serial again after the fault");
    cycles(20);
    check(!vbus_fault, "host: fault cleared with the power off");
    vbus_short = 1'b0;

    // A PHY whose INT is only a pulse: the fault is still held until the power is switched off.
    vbus_power = 1'b1;
    wait_reg(OTG_CTRL, 8'h66, 200, "host: OTG_CTRL VBUS on (INT pulse)");
    wait_code(CodeSerial, 200, "host: serial (INT pulse)");
    cycles(20);
    entries   = phy_entries;
    force_int = 1'b1;
    cycles(10);
    force_int = 1'b0;
    cycles(200);
    check(vbus_fault && phy_entries == entries && debug[2:0] == CodeSerial,
          "host: fault held after INT drops");
    vbus_power = 1'b0;
    wait_reg(OTG_CTRL, 8'h06, 200, "host: OTG_CTRL VBUS off (INT pulse)");
    wait_code(CodeSerial, 200, "host: serial after the INT pulse");
    cycles(20);
    check(!vbus_fault, "host: INT-pulse fault cleared with the power off");

    // VBUS decays only after the link is back in serial mode with the power off: that INT is
    // not a fault, and switching the power on again clears it.
    vbus_power = 1'b1;
    wait_reg(OTG_CTRL, 8'h66, 200, "host: OTG_CTRL VBUS on (decay test)");
    wait_code(CodeSerial, 200, "host: serial (decay test)");
    cycles(20);
    vbus_hold  = 1'b1;
    vbus_power = 1'b0;
    wait_reg(OTG_CTRL, 8'h06, 200, "host: OTG_CTRL VBUS off (decay test)");
    wait_code(CodeSerial, 200, "host: serial with VBUS still up");
    cycles(20);
    entries   = phy_entries;
    vbus_hold = 1'b0;
    cycles(50);
    check(!vbus_fault && phy_entries == entries && debug[2:0] == CodeSerial,
          "host: VBUS falling with the power off is not a fault");
    vbus_power = 1'b1;
    wait_reg(OTG_CTRL, 8'h66, 200, "host: OTG_CTRL VBUS on after the decay");
    wait_code(CodeSerial, 200, "host: serial after the decay");
    cycles(50);
    check(!vbus_fault, "host: no fault after powering on again");

    host_speed_test();

    // The PHY's clock stops: the watchdog resets the PHY, and the link sets it up with the port
    // power on again. The low-speed device left attached is found again.
    r          = resets;
    clock_stop = 1'b1;
    wait (!ulpi_rst_n);
    clock_stop = 1'b0;
    wait (ulpi_rst_n);
    wait_reg(OTG_CTRL, 8'h66, 4000, "host: port power restored after the PHY reset");
    wait_code(CodeSerial, 400, "host: serial mode again after the clock stopped");
    check(resets == r + 1, "host: one PHY reset for the stopped clock");
    cycles(50);
    check(!vbus_fault && cpen, "host: no fault, CPEN high after the PHY reset");
    wait_reg(FUNC_CTRL, 8'h46, SpeedIdleCycles + 400, "host: LS again after the PHY reset");
    wait_code(CodeSerial, 200, "host: serial after LS again");
    dev_ls_attach = 1'b0;
  endtask

  // Host: following the device's speed (port power on, nothing attached on entry). Leaves a
  // low-speed device attached.
  task automatic host_speed_test();
    int entries;

    // With nothing attached, the host's own long K (as in resume signalling; D- high, like
    // low-speed idle) is not a device: the line is only looked at between transmits.
    cycles(SpeedSe0Cycles + 10);
    entries          = phy_entries;
    use_d_se0        = 1'b0;
    {usb_dp, usb_dn} = 2'b01;
    tx_oe            = 1'b1;
    cycles(2 * SpeedIdleCycles);
    {usb_dp, usb_dn} = 2'b00;
    cycles(2);
    tx_oe            = 1'b0;
    cycles(SpeedIdleCycles);
    check(phy_entries == entries && u_phy.regs_q[FUNC_CTRL] == 8'h45,
          "host: the host's own K is not a low-speed device");

    // A low-speed device attaches: after SE0 (no device) and then its idle J (D- high) for
    // SpeedIdleCycles, the bridge leaves serial mode, writes XcvrSelect LS and comes back. The
    // controller sees the device's idle J throughout, never the SE0 of a disconnect.
    cycles(SpeedSe0Cycles + 10);
    entries       = phy_entries;
    dev_ls_attach = 1'b1;
    cycles(RxDelay + 4);
    ls_watch = 1'b1;
    cycles(SpeedIdleCycles - 20);
    check(u_phy.regs_q[FUNC_CTRL] == 8'h45, "host: no speed change before SpeedIdleCycles");
    wait_reg(FUNC_CTRL, 8'h46, 400, "host: FUNC_CTRL XcvrSelect LS for a low-speed device");
    wait_code(CodeSerial, 200, "host: serial again after the switch to LS");
    check(phy_entries == entries + 1 && xcvr_ls, "host: one exit to switch to LS");
    cycles(20);
    ls_watch = 1'b0;

    // Its resume K (D+ high) for longer than SpeedIdleCycles looks like full-speed idle: no
    // change, since there was no disconnect.
    entries            = phy_entries;
    {host_dp, host_dm} = 2'b10;
    host_en            = 1'b1;
    cycles(2 * SpeedIdleCycles);
    host_en            = 1'b0;
    cycles(SpeedIdleCycles);
    check(phy_entries == entries && u_phy.regs_q[FUNC_CTRL] == 8'h46,
          "host: a low-speed device's resume K changes nothing");

    // A transmit to it: the controller sees low-speed idle J during the echo.
    tx_oe = 1'b1;
    for (int i = 0; i < 12; i++) begin
      if (i < 9) begin
        {usb_dp, usb_dn} = (i % 2 == 0) ? 2'b10 : 2'b01;
      end else begin
        {usb_dp, usb_dn} = (i == 11) ? 2'b01 : 2'b00;
      end
      if (i == 11) cycles(1);
      else #83ns;
    end
    tx_oe      = 1'b0;
    echo_idle  = 2'b01;
    echo_watch = 1'b1;
    cycles(RxDelay + 2);
    for (int n = 0; n < 8 && u_dut.echo_blank; n++) cycles(1);
    check(!u_dut.echo_blank, "host: LS echo blanking released after the echoed end of packet");
    echo_watch = 1'b0;
    echo_idle  = 2'b10;
    check(phy_entries == entries && u_phy.regs_q[FUNC_CTRL] == 8'h46,
          "host: a transmit to a low-speed device changes nothing");

    // Disconnect, then a full-speed device: back to FS, the controller seeing its idle J during
    // the change.
    dev_ls_attach = 1'b0;
    cycles(SpeedSe0Cycles + 10);
    entries    = phy_entries;
    dev_attach = 1'b1;
    wait_reg(FUNC_CTRL, 8'h45, SpeedIdleCycles + 400, "host: FUNC_CTRL back to FS");
    check(!u_dut.hold_q || {rx_dp, rx_dn} == 2'b10, "host: FS idle J while switching back");
    wait_code(CodeSerial, 200, "host: serial again after the switch to FS");
    check(phy_entries == entries + 1 && !xcvr_ls, "host: one exit to switch to FS");

    // Disconnect and the same speed again: nothing to change.
    dev_attach = 1'b0;
    cycles(SpeedSe0Cycles + 10);
    entries    = phy_entries;
    dev_attach = 1'b1;
    cycles(SpeedIdleCycles + 200);
    check(phy_entries == entries && u_phy.regs_q[FUNC_CTRL] == 8'h45,
          "host: a full-speed device again changes nothing");

    // A short SE0 (a device's end of packet) is not a disconnect: a low-speed J after it
    // doesn't switch. Then a real disconnect and the low-speed device, left attached.
    dev_attach = 1'b0;
    {host_dp, host_dm} = 2'b00;
    host_en            = 1'b1;
    cycles(SpeedSe0Cycles - 10);
    {host_dp, host_dm} = 2'b01;
    cycles(SpeedIdleCycles + 50);
    host_en            = 1'b0;
    check(phy_entries == entries && u_phy.regs_q[FUNC_CTRL] == 8'h45,
          "host: a short SE0 is not a disconnect");
    cycles(SpeedSe0Cycles + 10);
    dev_ls_attach = 1'b1;
    wait_reg(FUNC_CTRL, 8'h46, SpeedIdleCycles + 400, "host: LS again");
    wait_code(CodeSerial, 200, "host: serial after LS again");
  endtask

  // Overall timeout
  initial begin
    #5ms;
    $display("FAIL: %s timed out", TbName);
    $finish;
  end

endmodule : usb_ulpi_fs_serial_tb
