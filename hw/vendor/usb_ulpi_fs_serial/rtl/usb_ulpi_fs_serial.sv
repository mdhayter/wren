// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Connect usbdev's full-speed signals to a ULPI PHY (TI TUSB1210) through the PHY's 6-pin FS/LS
// serial mode (ULPI 1.1 section 3.10). With Host set, the same for a USB host controller's root
// port (an OHCI's D+/D- in place of usbdev's).
//
// A small ULPI link in the PHY's 60 MHz clock domain sets the PHY up for a full-speed device
// (no D+/D- pulldowns, VBUS interrupts on SessValid only), follows VBUS, and enters serial mode
// while VBUS is present. In serial mode DATA0-2 carry usbdev's TX_ENABLE, TX_DAT and TX_SE0 to
// the PHY and DATA3-6 bring INT, RX_DP, RX_DM and RX_RCV back. These pass straight through, with
// no clock, as on a plain transceiver.
//
// Serial mode is left (STP) only when nothing should be on the bus: when usbdev changes its D+
// pull-up (a FUNC_CTRL write) and when INT reports a VBUS change. Outside serial mode usbdev
// sees SE0 on its receive inputs. While VBUS is absent the link stays in synchronous mode and
// follows VBUS from the PHY's RX CMD bytes, with a status read every PollCycles as a backstop.
//
// In the host role (Host = 1) the PHY is set up with the host's D+/D- pulldowns and no D+
// pull-up, and the link enters serial mode as soon as it is set up: a device's connect and
// disconnect show on RX_DP/RX_DM, which the host controller reads. usb_vbus_power_i (the host's
// port power) takes the place of the pull-up: a change leaves serial mode to write OTG_CTRL
// DrvVbus and DrvVbusExternal, which switch the board's VBUS supply through CPEN. INT is enabled
// only for SessValid falling, and is not a reason to leave serial mode: with VBUS on, it means
// VBUS was lost (an overload), shown on usb_vbus_fault_o until the port power is switched off.
//
// A host also follows the speed of the device on its port. The TUSB1210 doesn't change
// transceiver itself, so a low-speed device would otherwise get full-speed edges. Once the line
// has been SE0 (no device) for SpeedSe0Cycles, the next idle state held for SpeedIdleCycles
// gives the speed: J with D- high is a low-speed device, with D+ high a full-speed one (or a
// hub, whose low-speed traffic stays on the full-speed transceiver with PRE). A change leaves
// serial mode to write FUNC_CTRL XcvrSelect, with the host controller shown the device's idle
// line meanwhile, not SE0, so it doesn't see a disconnect. Only a disconnect re-arms the
// detection, so a low-speed device's resume K, which looks like full-speed idle, is not taken
// for a new device.
//
// With DropTxEcho set, the receive outputs hide the echo of the controller's own transmit, for a
// controller that would otherwise hear it (see the echo section below).
//
// RESETB and a watchdog run on a free-running reference clock, since the PHY's clock only starts
// after reset: if the link isn't set up within TimeoutRefCycles, or the PHY's clock stops for
// that long once it is, the PHY is reset again, as often as it takes.
//
// TODO: report PHY resets and lost clocks to software. This block has no registers of its own;
// they probably become additions to usbdev's PHY registers.

`include "prim_assert.sv"

module usb_ulpi_fs_serial
  import usb_ulpi_pkg::*;
#(
  // Role: 0 device (usbdev), 1 host (a host controller's root port); static
  parameter bit          Host             = 1'b0,
  // Hide the echo of the controller's own transmit from its receive inputs: for a controller
  // that listens as soon as it stops driving, such as SpinalHDL's UsbOhci (usbdev doesn't need
  // it). A property of the controller, not of the role; static
  parameter bit          DropTxEcho       = 1'b0,
  // RESETB low time, in clk_ref_i cycles (the TUSB1210 needs at least 200 ns)
  parameter int unsigned ResetRefCycles   = 16,
  // Time from RESETB high (or from an error) to a PHY reset, in clk_ref_i cycles, unless the
  // link is set up by then; also the time the PHY's clock may stop for once set up. Must be well
  // over 0.65 ms, the TUSB1210's worst case from RESETB to its PLL locked (the default suits a
  // clock of up to about 4 MHz), and over 2 * 2^CLK_CHK_BIT ulpi_clk_i cycles (8.5 us).
  parameter int unsigned TimeoutRefCycles = 4096,
  // Wait for DIR to rise on entry to, or fall on exit from, serial mode, in ulpi_clk_i cycles
  parameter int unsigned DirTimeoutCycles = 1024,
  // Status read interval while VBUS is absent, in ulpi_clk_i cycles (60000: 1 ms)
  parameter int unsigned PollCycles       = 60000,
  // Bit of a free-running ulpi_clk_i counter shown on debug_o[7] (24: about 1.8 Hz at 60 MHz)
  parameter int unsigned AliveBit         = 24,
  // DropTxEcho: the longest the receive outputs stay idle after a transmit while its echo shows
  // activity but no end of packet, in ulpi_clk_i cycles (40: 8 full-speed bit times). Only a
  // guard against staying blanked: with no end of packet on the line the device has no packet
  // to answer, so no reply is hidden and the value hardly matters.
  parameter int unsigned EchoMaxCycles    = 40,
  // Host: SE0 for this long, outside a transmit, is a disconnect, in ulpi_clk_i cycles (150:
  // 2.5 us, USB 2.0 TDDIS)
  parameter int unsigned SpeedSe0Cycles   = 150,
  // Host: after a disconnect, an idle J held for this long gives the new device's speed, in
  // ulpi_clk_i cycles (6000: 100 us; more than a low-speed packet's longest K, 7 bit times)
  parameter int unsigned SpeedIdleCycles  = 6000
) (
  // Free-running reference clock, for RESETB and the watchdog
  input  logic       clk_ref_i,
  input  logic       rst_ref_ni,
  // Use the PHY; static after reset. When low, the PHY is held in reset.
  input  logic       en_i,

  // ULPI, clocked by the PHY
  input  logic       ulpi_clk_i,
  output logic       ulpi_rst_no,
  input  logic [7:0] ulpi_data_i,
  output logic [7:0] ulpi_data_o,
  output logic [7:0] ulpi_data_oe_o,
  input  logic       ulpi_dir_i,
  input  logic       ulpi_nxt_i,
  output logic       ulpi_stp_o,

  // usbdev (or, with Host, the host controller), asynchronous to both clocks
  input  logic       usb_dp_pullup_en_i, // D+ pull-up request (device only)
  input  logic       usb_vbus_power_i,   // port power, VBUS on (host only)
  input  logic       usb_tx_use_d_se0_i, // usbdev's phy_config.tx_use_d_se0
  input  logic       usb_tx_d_i,         // usbdev usb_tx_d_o
  input  logic       usb_tx_se0_i,       // usbdev usb_tx_se0_o
  input  logic       usb_dp_i,           // usbdev cio_usb_dp_o
  input  logic       usb_dn_i,           // usbdev cio_usb_dn_o
  input  logic       usb_tx_oe_i,        // usbdev cio_usb_dp_en_o
  output logic       usb_rx_dp_o,        // to usbdev cio_usb_dp_i
  output logic       usb_rx_dn_o,        // to usbdev cio_usb_dn_i
  output logic       usb_rx_d_o,         // to usbdev usb_rx_d_i
  output logic       usb_sense_o,        // VBUS present (SessValid)
  output logic       usb_vbus_fault_o,   // VBUS lost with the port powered (host only)

  // Status for LEDs, in the ulpi_clk_i domain: [7] clock alive, [6] set up, [5] VBUS,
  // [4] pull-up on (host: port power on), [3] serial mode, [2:0] link state
  output logic [7:0] debug_o
);

  // Values written to the PHY's registers
  // FUNC_CTRL: SuspendM, OpMode normal, XcvrSelect FS; TermSelect is the D+ pull-up
  localparam logic [7:0] FUNC_CTRL_PULLUP_OFF =
      8'(1 << FUNC_CTRL_SUSPENDM) | (8'(XCVRSELECT_FS) << FUNC_CTRL_XCVRSELECT);
  localparam logic [7:0] FUNC_CTRL_PULLUP_ON  =
      FUNC_CTRL_PULLUP_OFF | 8'(1 << FUNC_CTRL_TERMSELECT);
  // FUNC_CTRL, host: SuspendM, OpMode normal, TermSelect (no 45 ohm terminations; with the
  // pulldowns, no pull-up: ULPI Table 41, Host Full Speed and Host Low Speed), XcvrSelect FS or LS
  localparam logic [7:0] FUNC_CTRL_HOST_FS    =
      8'(1 << FUNC_CTRL_SUSPENDM) | 8'(1 << FUNC_CTRL_TERMSELECT) |
      (8'(XCVRSELECT_FS) << FUNC_CTRL_XCVRSELECT);
  localparam logic [7:0] FUNC_CTRL_HOST_LS    =
      8'(1 << FUNC_CTRL_SUSPENDM) | 8'(1 << FUNC_CTRL_TERMSELECT) |
      (8'(XCVRSELECT_LS) << FUNC_CTRL_XCVRSELECT);
  // OTG_CTRL: D+/D- pulldowns off, no VBUS drive, charge or discharge, no ID sampling
  localparam logic [7:0] OTG_CTRL_DEVICE      = 8'h00;
  // OTG_CTRL, host: D+/D- pulldowns; with port power, the external VBUS supply on (CPEN)
  localparam logic [7:0] OTG_CTRL_HOST_OFF    =
      8'(1 << OTG_CTRL_DPPULLDOWN) | 8'(1 << OTG_CTRL_DMPULLDOWN);
  localparam logic [7:0] OTG_CTRL_HOST_ON     =
      OTG_CTRL_HOST_OFF | 8'(1 << OTG_CTRL_DRVVBUS) | 8'(1 << OTG_CTRL_DRVVBUSEXTERNAL);
  // USB_INT_EN_RISE/FALL: SessValid only; a host only for SessValid falling
  localparam logic [7:0] INT_EN_SESS_VALID    = 8'(1 << USB_INT_SESSVALID);
  localparam logic [7:0] INT_EN_RISE          = Host ? 8'h00 : INT_EN_SESS_VALID;
  // The register a pull-up (device) or port power (host) change is written to, and its values
  localparam logic [5:0] CTL_REG              = Host ? OTG_CTRL : FUNC_CTRL;
  // IFC_CTRL: ClockSuspendM (keep the clock in serial mode), then also FsLsSerialMode_6pin.
  // AutoResume is cleared: only a host uses it.
  localparam logic [7:0] IFC_CTRL_CLOCK       = 8'(1 << IFC_CTRL_CLOCKSUSPENDM);
  localparam logic [7:0] IFC_CTRL_SERIAL      =
      IFC_CTRL_CLOCK | 8'(1 << IFC_CTRL_FSLSSERIALMODE_6PIN);
  // Bit of a ulpi_clk_i counter that the watchdog watches, once set up, for the clock running.
  // It changes every 2^CLK_CHK_BIT cycles (4.3 us), so clk_ref_i must be faster than 235 kHz.
  localparam int unsigned CLK_CHK_BIT         = 8;
  // Cycles after entering serial mode before INT is looked at (int_level's synchroniser)
  localparam int unsigned SETTLE_CYCLES       = 3;

  localparam int unsigned RST_CNT_W  = $clog2(ResetRefCycles + 1);
  localparam int unsigned WD_CNT_W   = $clog2(TimeoutRefCycles + 1);
  localparam int unsigned DIR_CNT_W  = $clog2(DirTimeoutCycles + SETTLE_CYCLES + 1);
  localparam int unsigned POLL_CNT_W = $clog2(PollCycles + 1);
  localparam int unsigned ECHO_CNT_W = $clog2(EchoMaxCycles + 1);
  localparam int unsigned SPD_CNT_W  = $clog2(SpeedIdleCycles + SpeedSe0Cycles + 1);

  // Reference clock: RESETB and watchdog

  logic                 ready_ref, clk_chk_ref, clk_chk_ref_q, clk_seen;
  logic                 resetb_q;
  logic [RST_CNT_W-1:0] rst_cnt_q;
  logic [WD_CNT_W-1:0]  wd_cnt_q;

  always_ff @(posedge clk_ref_i or negedge rst_ref_ni) begin
    if (!rst_ref_ni) begin
      resetb_q  <= 1'b0;
      rst_cnt_q <= '0;
      wd_cnt_q  <= '0;
    end else if (!en_i) begin
      resetb_q  <= 1'b0;
      rst_cnt_q <= '0;
      wd_cnt_q  <= '0;
    end else if (!resetb_q) begin
      wd_cnt_q <= '0;
      if (rst_cnt_q == RST_CNT_W'(ResetRefCycles - 1)) begin
        resetb_q  <= 1'b1;
        rst_cnt_q <= '0;
      end else begin
        rst_cnt_q <= rst_cnt_q + 1'b1;
      end
    end else if (ready_ref && clk_seen) begin
      // Set up and the PHY's clock running
      wd_cnt_q <= '0;
    end else if (wd_cnt_q == WD_CNT_W'(TimeoutRefCycles - 1)) begin
      resetb_q <= 1'b0;
      wd_cnt_q <= '0;
    end else begin
      wd_cnt_q <= wd_cnt_q + 1'b1;
    end
  end

  assign ulpi_rst_no = resetb_q;

  // The PHY's clock is running if the counter bit from its domain keeps changing.
  always_ff @(posedge clk_ref_i or negedge rst_ref_ni) begin
    if (!rst_ref_ni) begin
      clk_chk_ref_q <= 1'b0;
    end else begin
      clk_chk_ref_q <= clk_chk_ref;
    end
  end
  assign clk_seen = clk_chk_ref != clk_chk_ref_q;

  // ULPI clock: reset and inputs

  // The link is held in reset while RESETB is low.
  logic rst_ulpi_n;
  prim_rst_sync #(
    .ActiveHigh (1'b0),
    .SkipScan   (1'b1)
  ) u_rst_ulpi_sync (
    .clk_i       (ulpi_clk_i),
    .d_i         (resetb_q && rst_ref_ni),
    .q_o         (rst_ulpi_n),
    .scan_rst_ni (1'b1),
    .scanmode_i  (prim_mubi_pkg::MuBi4False)
  );

  // pullup_req: the D+ pull-up for a device, the port power for a host
  logic pullup_req, tx_active, int_level;
  prim_flop_2sync #(
    .Width (3)
  ) u_async_sync (
    .clk_i  (ulpi_clk_i),
    .rst_ni (rst_ulpi_n),
    .d_i    ({Host ? usb_vbus_power_i : usb_dp_pullup_en_i, usb_tx_oe_i,
              ulpi_data_i[SERIAL_INT]}),
    .q_o    ({pullup_req, tx_active, int_level})
  );

  // DIR in the previous cycle: the cycle after DIR changes is a turnaround cycle.
  logic dir_q;
  always_ff @(posedge ulpi_clk_i or negedge rst_ulpi_n) begin
    if (!rst_ulpi_n) begin
      dir_q <= 1'b1;
    end else begin
      dir_q <= ulpi_dir_i;
    end
  end

  // The link may start a command when the bus has been the link's for a full cycle.
  logic bus_free;
  assign bus_free = !ulpi_dir_i && !dir_q;

  // Register access (ULPI 3.8.3.1)

  typedef enum logic [2:0] {
    AccIdle,
    AccWrCmd,
    AccWrData,
    AccWrStp,
    AccRdCmd,
    AccRdTurn,
    AccRdData,
    AccRdEnd
  } acc_state_e;

  acc_state_e acc_state_d, acc_state_q;
  logic       acc_req, acc_we, acc_done;
  logic [5:0] acc_addr;
  logic [7:0] acc_wdata;
  logic [7:0] acc_rdata_d, acc_rdata_q;
  logic [7:0] bus_data_d, bus_data_q;
  logic       acc_stp;

  // A command that the PHY interrupts by raising DIR (an RX CMD or a USB receive) is retried
  // once the bus is free again: acc_req stays high until acc_done.
  always_comb begin
    acc_state_d = acc_state_q;
    acc_rdata_d = acc_rdata_q;
    bus_data_d  = 8'h00;
    acc_stp     = 1'b0;
    acc_done    = 1'b0;
    unique case (acc_state_q)
      AccIdle: begin
        if (acc_req && bus_free) begin
          bus_data_d  = acc_we ? {TXCMD_REGWRITE, acc_addr} : {TXCMD_REGREAD, acc_addr};
          acc_state_d = acc_we ? AccWrCmd : AccRdCmd;
        end
      end
      AccWrCmd: begin
        if (ulpi_dir_i) begin
          acc_state_d = AccIdle;
        end else if (ulpi_nxt_i) begin
          bus_data_d  = acc_wdata;
          acc_state_d = AccWrData;
        end else begin
          bus_data_d  = bus_data_q;
        end
      end
      AccWrData: begin
        if (ulpi_dir_i) begin
          acc_state_d = AccIdle;
        end else if (ulpi_nxt_i) begin
          acc_stp     = 1'b1;
          acc_state_d = AccWrStp;
        end else begin
          bus_data_d  = bus_data_q;
        end
      end
      AccWrStp: begin
        // STP is high in this cycle; the PHY commits the write when it sees it.
        acc_done    = 1'b1;
        acc_state_d = AccIdle;
      end
      AccRdCmd: begin
        if (ulpi_dir_i) begin
          acc_state_d = AccIdle;
        end else if (ulpi_nxt_i) begin
          acc_state_d = AccRdTurn;
        end else begin
          bus_data_d  = bus_data_q;
        end
      end
      AccRdTurn: begin
        // The PHY raises DIR in the cycle after NXT; that cycle is the turnaround.
        acc_state_d = ulpi_dir_i ? AccRdData : AccIdle;
      end
      AccRdData: begin
        if (ulpi_dir_i && !ulpi_nxt_i) begin
          acc_rdata_d = ulpi_data_i;
          acc_state_d = AccRdEnd;
        end else begin
          // NXT with DIR is a USB receive overriding the read; without DIR, a lost read.
          acc_state_d = AccIdle;
        end
      end
      AccRdEnd: begin
        acc_done    = 1'b1;
        acc_state_d = AccIdle;
      end
      default: acc_state_d = AccIdle;
    endcase
  end

  // Link FSM

  typedef enum logic [3:0] {
    StWaitPhy,   // wait for the PHY to give up the bus after reset
    StRelease,   // release STP
    StWrOtg,     // device role: pulldowns off; host: pulldowns on, VBUS off
    StWrIntRise, // interrupts: SessValid only
    StWrIntFall,
    StWrIfcClk,  // keep the clock running in serial mode
    StRdSts,     // read SessValid
    StRdLatch,   // read (and so clear) the interrupt latch
    StSync,      // synchronous mode: pull-up changes, VBUS from RX CMDs, polling
    StWrCtl,     // CTL_REG: the D+ pull-up (device) or the port power (host)
    StWrFunc,    // host: FUNC_CTRL, the transceiver for the device's speed
    StWrIfcSer,  // enter serial mode
    StEnter,     // wait for DIR to rise
    StSerial,    // serial mode
    StExit,      // STP high until DIR falls
    StError      // wait for the watchdog to reset the PHY
  } state_e;

  state_e                state_d, state_q;
  logic                  stp_d, stp_q;
  // drive_en: the link may drive the bus in synchronous mode; serial_drive: the link drives
  // DATA0-2 (serial mode); serial_live: DATA0-2 and DATA4-6 are usbdev's
  logic                  drive_en_d, drive_en_q;
  logic                  serial_drive_d, serial_drive_q;
  logic                  serial_live_d, serial_live_q;
  logic                  sess_d, sess_q;
  logic                  pullup_d, pullup_q;         // pull-up as written to the PHY
  logic                  ctl_val_d, ctl_val_q;       // pull-up (host: port power) being written
  logic                  exit_int_d, exit_int_q;     // last exit was for INT
  logic                  int_armed_d, int_armed_q;
  logic                  ready_d, ready_q;
  logic                  fault_d, fault_q;           // host: VBUS lost with power on
  logic                  ls_req;                     // host: the device is low speed
  logic                  func_ok_d, func_ok_q;       // host: FUNC_CTRL written since reset
  logic                  ls_d, ls_q;                 // host: XcvrSelect LS as written
  logic                  ls_val_d, ls_val_q;         // host: XcvrSelect LS being written
  logic                  hold_d, hold_q;             // host: show the idle line, not SE0
  logic [DIR_CNT_W-1:0]  dir_cnt_d, dir_cnt_q;
  logic [POLL_CNT_W-1:0] poll_cnt_d, poll_cnt_q;
  logic                  rxcmd_valid;

  // An RX CMD: the PHY drives the bus in synchronous mode, past the turnaround, without NXT,
  // and it isn't the data of a register read.
  assign rxcmd_valid = ulpi_dir_i && dir_q && !ulpi_nxt_i && (acc_state_q != AccRdData) &&
                       !serial_drive_q && (state_q != StEnter) && (state_q != StWaitPhy);

  always_comb begin
    state_d        = state_q;
    stp_d          = 1'b0;
    drive_en_d     = drive_en_q;
    serial_drive_d = serial_drive_q;
    serial_live_d  = serial_live_q;
    sess_d         = sess_q;
    pullup_d       = pullup_q;
    ctl_val_d      = ctl_val_q;
    exit_int_d     = exit_int_q;
    int_armed_d    = int_armed_q;
    ready_d        = ready_q;
    fault_d        = fault_q;
    func_ok_d      = func_ok_q;
    ls_d           = ls_q;
    ls_val_d       = ls_val_q;
    hold_d         = hold_q;
    dir_cnt_d      = '0;
    poll_cnt_d     = poll_cnt_q;
    acc_req        = 1'b0;
    acc_we         = 1'b1;
    acc_addr       = FUNC_CTRL;
    acc_wdata      = 8'h00;

    if (rxcmd_valid) begin
      sess_d = ulpi_data_i[RXCMD_SESSVALID];
    end

    unique case (state_q)
      StWaitPhy: begin
        // STP stays high until the PHY has finished starting up and released the bus.
        stp_d = 1'b1;
        if (bus_free) begin
          state_d = StRelease;
        end
      end
      StRelease: begin
        drive_en_d = 1'b1;
        state_d    = StWrOtg;
      end
      StWrOtg: begin
        acc_req   = 1'b1;
        acc_addr  = OTG_CTRL;
        acc_wdata = Host ? OTG_CTRL_HOST_OFF : OTG_CTRL_DEVICE;
        if (acc_done) state_d = StWrIntRise;
      end
      StWrIntRise: begin
        acc_req   = 1'b1;
        acc_addr  = USB_INT_EN_RISE;
        acc_wdata = INT_EN_RISE;
        if (acc_done) state_d = StWrIntFall;
      end
      StWrIntFall: begin
        acc_req   = 1'b1;
        acc_addr  = USB_INT_EN_FALL;
        acc_wdata = INT_EN_SESS_VALID;
        if (acc_done) state_d = StWrIfcClk;
      end
      StWrIfcClk: begin
        acc_req   = 1'b1;
        acc_addr  = IFC_CTRL;
        acc_wdata = IFC_CTRL_CLOCK;
        if (acc_done) state_d = StRdSts;
      end
      StRdSts: begin
        acc_req  = 1'b1;
        acc_we   = 1'b0;
        acc_addr = USB_INT_STS;
        if (acc_done) begin
          sess_d  = acc_rdata_q[USB_INT_SESSVALID];
          state_d = StRdLatch;
        end
      end
      StRdLatch: begin
        acc_req  = 1'b1;
        acc_we   = 1'b0;
        acc_addr = USB_INT_LATCH;
        if (acc_done) begin
          // An INT with VBUS still present was spurious: on the next entry, wait for INT to
          // be seen low before taking it again, so a stuck INT can't loop.
          int_armed_d = !(exit_int_q && sess_q);
          exit_int_d  = 1'b0;
          poll_cnt_d  = '0;
          ready_d     = 1'b1;
          state_d     = StSync;
        end
      end
      StSync: begin
        if (pullup_req != pullup_q) begin
          ctl_val_d = pullup_req;
          // Host: a power change while the speed changes; the power wins, so show SE0.
          hold_d    = 1'b0;
          state_d   = StWrCtl;
        end else if (Host && (!func_ok_q || ls_req != ls_q)) begin
          ls_val_d = ls_req;
          state_d  = StWrFunc;
        end else if (Host || sess_q) begin
          // A device waits for VBUS; a host goes to serial mode, where connects show.
          state_d = StWrIfcSer;
        end else if (poll_cnt_q == POLL_CNT_W'(PollCycles - 1)) begin
          state_d = StRdSts;
        end else begin
          poll_cnt_d = poll_cnt_q + 1'b1;
        end
      end
      StWrCtl: begin
        acc_req  = 1'b1;
        acc_addr = CTL_REG;
        if (Host) begin
          acc_wdata = ctl_val_q ? OTG_CTRL_HOST_ON : OTG_CTRL_HOST_OFF;
        end else begin
          acc_wdata = ctl_val_q ? FUNC_CTRL_PULLUP_ON : FUNC_CTRL_PULLUP_OFF;
        end
        if (acc_done) begin
          pullup_d = ctl_val_q;
          // Host: the port power is off, so the fault is over.
          if (!ctl_val_q) begin
            fault_d = 1'b0;
          end
          state_d = StSync;
        end
      end
      StWrFunc: begin
        acc_req   = 1'b1;
        acc_addr  = FUNC_CTRL;
        acc_wdata = ls_val_q ? FUNC_CTRL_HOST_LS : FUNC_CTRL_HOST_FS;
        if (acc_done) begin
          func_ok_d = 1'b1;
          ls_d      = ls_val_q;
          state_d   = StSync;
        end
      end
      StWrIfcSer: begin
        if (!Host && !sess_q && acc_state_q == AccIdle) begin
          // VBUS went away (by RX CMD) before the write started.
          state_d = StSync;
        end else begin
          acc_req   = 1'b1;
          acc_addr  = IFC_CTRL;
          acc_wdata = IFC_CTRL_SERIAL;
          if (acc_done) state_d = StEnter;
        end
      end
      StEnter: begin
        // DIR rises after the write; the cycle with DIR first high is the turnaround, and the
        // PHY drives the serial signals from the next one.
        if (ulpi_dir_i) begin
          drive_en_d     = 1'b0;
          serial_drive_d = 1'b1;
          serial_live_d  = 1'b1;
          hold_d         = 1'b0;
          state_d        = StSerial;
        end else if (dir_cnt_q == DIR_CNT_W'(DirTimeoutCycles - 1)) begin
          state_d = StError;
        end else begin
          dir_cnt_d = dir_cnt_q + 1'b1;
        end
      end
      StSerial: begin
        if (dir_cnt_q != DIR_CNT_W'(SETTLE_CYCLES)) begin
          // INT reaches int_level through a synchroniser, which still holds the bus bit from
          // synchronous mode for the first cycles: wait for it to see the PHY's INT.
          dir_cnt_d = dir_cnt_q + 1'b1;
        end else begin
          dir_cnt_d = dir_cnt_q;
          if (!int_level) begin
            int_armed_d = 1'b1;
          end
          // A host stays in serial mode on INT: with the port powered it is a VBUS fault, held
          // here until the power is switched off. Neither the TUSB1210 datasheet nor ULPI 1.1
          // (3.6, 3.10) says INT stays high until the latch is cleared, so don't rely on it.
          if (Host) begin
            fault_d = pullup_q && (fault_q || int_level);
          end
        end
        // Leave only between transmissions.
        if (dir_cnt_q == DIR_CNT_W'(SETTLE_CYCLES) && !tx_active &&
            ((!Host && int_level && int_armed_q) || (pullup_req != pullup_q) ||
             (Host && ls_req != ls_q))) begin
          // Only an exit for INT disarms it (StRdLatch re-arms it unless the INT was spurious);
          // after a pull-up change INT stays armed, so a VBUS loss straight after re-entry
          // isn't missed.
          exit_int_d    = !Host && int_level && int_armed_q;
          int_armed_d   = int_armed_q && !exit_int_d;
          serial_live_d = 1'b0;
          // Host: a speed change alone keeps the device's idle line in front of the controller.
          hold_d        = Host && (pullup_req == pullup_q);
          stp_d         = 1'b1;
          state_d       = StExit;
        end
      end
      StExit: begin
        // STP stays high until the PHY drops DIR (ULPI 3.10.3).
        if (!ulpi_dir_i) begin
          drive_en_d     = 1'b1;
          serial_drive_d = 1'b0;
          poll_cnt_d     = '0;
          // Read the status after every exit, not only one for INT: a VBUS change while the
          // PHY was still in serial mode (up to DIR falling) gave only INT, and the latch is
          // cleared again on the next entry.
          state_d        = StRdSts;
        end else if (dir_cnt_q == DIR_CNT_W'(DirTimeoutCycles - 1)) begin
          state_d = StError;
        end else begin
          stp_d     = 1'b1;
          dir_cnt_d = dir_cnt_q + 1'b1;
        end
      end
      StError: begin
        drive_en_d     = 1'b0;
        serial_drive_d = 1'b0;
        serial_live_d  = 1'b0;
        sess_d         = 1'b0;
        ready_d        = 1'b0;
        fault_d        = 1'b0;
        hold_d         = 1'b0;
      end
      default: state_d = StError;
    endcase

    if (acc_stp) begin
      stp_d = 1'b1;
    end
  end

  always_ff @(posedge ulpi_clk_i or negedge rst_ulpi_n) begin
    if (!rst_ulpi_n) begin
      state_q        <= StWaitPhy;
      acc_state_q    <= AccIdle;
      acc_rdata_q    <= 8'h00;
      bus_data_q     <= 8'h00;
      stp_q          <= 1'b1;
      drive_en_q     <= 1'b0;
      serial_drive_q <= 1'b0;
      serial_live_q  <= 1'b0;
      sess_q         <= 1'b0;
      pullup_q       <= 1'b0;
      ctl_val_q      <= 1'b0;
      exit_int_q     <= 1'b0;
      int_armed_q    <= 1'b0;
      ready_q        <= 1'b0;
      fault_q        <= 1'b0;
      func_ok_q      <= 1'b0;
      ls_q           <= 1'b0;
      ls_val_q       <= 1'b0;
      hold_q         <= 1'b0;
      dir_cnt_q      <= '0;
      poll_cnt_q     <= '0;
    end else begin
      state_q        <= state_d;
      acc_state_q    <= acc_state_d;
      acc_rdata_q    <= acc_rdata_d;
      bus_data_q     <= bus_data_d;
      stp_q          <= stp_d;
      drive_en_q     <= drive_en_d;
      serial_drive_q <= serial_drive_d;
      serial_live_q  <= serial_live_d;
      sess_q         <= sess_d;
      pullup_q       <= pullup_d;
      ctl_val_q      <= ctl_val_d;
      exit_int_q     <= exit_int_d;
      int_armed_q    <= int_armed_d;
      ready_q        <= ready_d;
      fault_q        <= fault_d;
      func_ok_q      <= func_ok_d;
      ls_q           <= ls_d;
      ls_val_q       <= ls_val_d;
      hold_q         <= hold_d;
      dir_cnt_q      <= dir_cnt_d;
      poll_cnt_q     <= poll_cnt_d;
    end
  end

  // Free-running counter, for the watchdog's clock check
  logic [CLK_CHK_BIT:0] clk_chk_cnt_q;
  always_ff @(posedge ulpi_clk_i or negedge rst_ulpi_n) begin
    if (!rst_ulpi_n) begin
      clk_chk_cnt_q <= '0;
    end else begin
      clk_chk_cnt_q <= clk_chk_cnt_q + 1'b1;
    end
  end

  prim_flop_2sync #(
    .Width (2)
  ) u_ready_sync (
    .clk_i  (clk_ref_i),
    .rst_ni (rst_ref_ni),
    .d_i    ({ready_q, clk_chk_cnt_q[CLK_CHK_BIT]}),
    .q_o    ({ready_ref, clk_chk_ref})
  );

  // Pins and usbdev

  // Serial mode TX: either usbdev's D/SE0 outputs or its D+/D- outputs, as usbdev's
  // tx_use_d_se0 says. While leaving serial mode TX_ENABLE is held low.
  logic       tx_dat, tx_se0;
  logic [2:0] serial_tx;
  assign tx_dat    = usb_tx_use_d_se0_i ? usb_tx_d_i : usb_dp_i;
  assign tx_se0    = usb_tx_use_d_se0_i ? usb_tx_se0_i : (!usb_dp_i && !usb_dn_i);
  // DATA2 TX_SE0, DATA1 TX_DAT, DATA0 TX_ENABLE
  assign serial_tx = serial_live_q ? {tx_se0, tx_dat, usb_tx_oe_i} : 3'b000;

  // In synchronous mode the link drives the bus whenever DIR is low past the turnaround; DIR
  // takes it back at once. In serial mode it drives DATA0-2 only.
  logic sync_oe;
  assign sync_oe        = drive_en_q && bus_free;
  assign ulpi_data_o    = serial_drive_q ? {5'b00000, serial_tx} : bus_data_q;
  assign ulpi_data_oe_o = serial_drive_q ? 8'b0000_0111 : {8{sync_oe}};
  assign ulpi_stp_o     = stp_q;

  // The PHY's D+/D- receivers in the ulpi_clk_i domain, for the echo blanking and the speed
  // detection.
  logic rx_dp_sync, rx_dm_sync, rx_se0;
  prim_flop_2sync #(
    .Width (2)
  ) u_rx_sync (
    .clk_i  (ulpi_clk_i),
    .rst_ni (rst_ulpi_n),
    .d_i    ({ulpi_data_i[SERIAL_RX_DP], ulpi_data_i[SERIAL_RX_DM]}),
    .q_o    ({rx_dp_sync, rx_dm_sync})
  );
  assign rx_se0 = !rx_dp_sync && !rx_dm_sync;

  // DropTxEcho: the echo of a transmit. In serial mode the PHY's receivers see the line while the
  // link drives it, and the round trip through the pads and the PHY delays that echo. usbdev
  // copes, but a controller that listens for the reply as soon as it stops driving, such as
  // SpinalHDL's UsbOhci, decodes the tail of its own packet. So the receive outputs show the line
  // as it was before the transmit, from the start of the transmit until its echoed end of packet
  // (SE0, then idle) has passed. If the transmit showed no echo at all they are released at once.
  // A reply can't arrive before the echoed end of packet: the echo comes from the near end of the
  // cable, and the device answers only after the end of packet has reached it. EchoMaxCycles ends
  // the wait for an echo with no end of packet (a garbled echo, or a line that settles to another
  // idle), when no reply is coming.
  logic       echo_blank;  // the receive outputs show rx_idle
  logic       echo_busy;   // a transmit or its echo is on the line (registered)
  logic [1:0] rx_idle;     // {D+, D-} before the transmit
  if (DropTxEcho) begin : gen_droptxecho
    logic                  rx_is_idle;
    logic                  echo_d, echo_q, act_d, act_q, se0_d, se0_q;
    logic [1:0]            idle_d, idle_q;
    logic [ECHO_CNT_W-1:0] echo_cnt_d, echo_cnt_q;

    assign rx_is_idle = ({rx_dp_sync, rx_dm_sync} == idle_q);

    always_comb begin
      echo_d     = echo_q;
      act_d      = act_q;
      se0_d      = se0_q;
      idle_d     = idle_q;
      echo_cnt_d = echo_cnt_q;
      if (tx_active || echo_q) begin
        act_d = act_q || !rx_is_idle;
        se0_d = se0_q || rx_se0;
      end
      if (tx_active) begin
        echo_d     = 1'b1;
        echo_cnt_d = '0;
      end else if (echo_q) begin
        if (!act_q || (se0_q && rx_is_idle) ||
            (echo_cnt_q == ECHO_CNT_W'(EchoMaxCycles))) begin
          echo_d = 1'b0;
          act_d  = 1'b0;
          se0_d  = 1'b0;
        end else begin
          echo_cnt_d = echo_cnt_q + 1'b1;
        end
      end else begin
        idle_d = {rx_dp_sync, rx_dm_sync};
      end
      if (!serial_live_q) begin
        echo_d = 1'b0;
        act_d  = 1'b0;
        se0_d  = 1'b0;
      end
    end

    always_ff @(posedge ulpi_clk_i or negedge rst_ulpi_n) begin
      if (!rst_ulpi_n) begin
        echo_q     <= 1'b0;
        act_q      <= 1'b0;
        se0_q      <= 1'b0;
        idle_q     <= 2'b00;
        echo_cnt_q <= '0;
      end else begin
        echo_q     <= echo_d;
        act_q      <= act_d;
        se0_q      <= se0_d;
        idle_q     <= idle_d;
        echo_cnt_q <= echo_cnt_d;
      end
    end

    // usb_tx_oe_i directly as well, as tx_active lags it by the synchroniser.
    assign echo_blank = usb_tx_oe_i || echo_q;
    assign echo_busy  = echo_q;
    assign rx_idle    = idle_q;
  end else begin : gen_no_droptxecho
    assign echo_blank = 1'b0;
    assign echo_busy  = 1'b0;
    assign rx_idle    = 2'b00;
  end : gen_no_droptxecho

  // Host: the device's speed (see the top), from the line between transmits and their echoes.
  // Without DropTxEcho the first cycles of an echo can be looked at too, which is harmless: an
  // echoed end of packet is far shorter than SpeedSe0Cycles, and the idle after it is the line's.
  // Before the first disconnect after reset the detection is armed, as nothing is known yet.
  if (Host) begin : gen_speed
    logic                 spd_look, spd_armed_d, spd_armed_q, spd_ls_d, spd_ls_q;
    logic [1:0]           spd_line_q;
    logic [SPD_CNT_W-1:0] spd_cnt_d, spd_cnt_q;

    assign spd_look = serial_live_q && !tx_active && !echo_busy;

    always_comb begin
      spd_armed_d = spd_armed_q;
      spd_ls_d    = spd_ls_q;
      spd_cnt_d   = spd_cnt_q;
      if (!spd_look || ({rx_dp_sync, rx_dm_sync} != spd_line_q)) begin
        spd_cnt_d = '0;
      end else if (spd_cnt_q != SPD_CNT_W'(SpeedIdleCycles + SpeedSe0Cycles)) begin
        spd_cnt_d = spd_cnt_q + 1'b1;
      end
      if (spd_look && ({rx_dp_sync, rx_dm_sync} == spd_line_q)) begin
        if (rx_se0 && (spd_cnt_q == SPD_CNT_W'(SpeedSe0Cycles))) begin
          spd_armed_d = 1'b1;
        end else if (!rx_se0 && spd_armed_q && (spd_cnt_q == SPD_CNT_W'(SpeedIdleCycles))) begin
          // 01 ({D+, D-}): low-speed idle; 10: full-speed idle; 11 (SE1) isn't an idle state.
          if (spd_line_q != 2'b11) begin
            spd_ls_d    = !rx_dp_sync;
            spd_armed_d = 1'b0;
          end
        end
      end
    end

    always_ff @(posedge ulpi_clk_i or negedge rst_ulpi_n) begin
      if (!rst_ulpi_n) begin
        spd_armed_q <= 1'b1;
        spd_ls_q    <= 1'b0;
        spd_line_q  <= 2'b00;
        spd_cnt_q   <= '0;
      end else begin
        spd_armed_q <= spd_armed_d;
        spd_ls_q    <= spd_ls_d;
        spd_line_q  <= {rx_dp_sync, rx_dm_sync};
        spd_cnt_q   <= spd_cnt_d;
      end
    end

    assign ls_req = spd_ls_q;
  end else begin : gen_no_speed
    // The receivers may be unused too (without DropTxEcho).
    logic unused_speed_in;
    assign unused_speed_in = ^{rx_dp_sync, rx_dm_sync, rx_se0, echo_busy};
    assign ls_req          = 1'b0;
  end : gen_no_speed

  // Host, while the transceiver changes: the idle line of a device of the new speed (ls_req,
  // which holds until the next device's speed is decided). The differential receiver
  // (RX_RCV) shows D+ then.
  logic [1:0] hold_line;
  assign hold_line = ls_req ? 2'b01 : 2'b10;

  // usbdev (or the host controller) sees the PHY's receivers in serial mode, SE0 otherwise; with
  // DropTxEcho, the line before the transmit while its echo is blanked (RX_RCV follows D+ then);
  // for a host, the device's idle line while the transceiver changes.
  assign usb_rx_dp_o      = hold_q ? hold_line[1] :
                            serial_live_q && (echo_blank ? rx_idle[1] : ulpi_data_i[SERIAL_RX_DP]);
  assign usb_rx_dn_o      = hold_q ? hold_line[0] :
                            serial_live_q && (echo_blank ? rx_idle[0] : ulpi_data_i[SERIAL_RX_DM]);
  assign usb_rx_d_o       = hold_q ? hold_line[1] :
                            serial_live_q &&
                            (echo_blank ? rx_idle[1] : ulpi_data_i[SERIAL_RX_RCV]);
  assign usb_sense_o      = sess_q;
  assign usb_vbus_fault_o = fault_q;

  // Status
  logic [AliveBit:0] alive_cnt_q;
  always_ff @(posedge ulpi_clk_i or negedge rst_ulpi_n) begin
    if (!rst_ulpi_n) begin
      alive_cnt_q <= '0;
    end else begin
      alive_cnt_q <= alive_cnt_q + 1'b1;
    end
  end

  logic [2:0] state_code;
  always_comb begin
    unique case (state_q)
      StWaitPhy, StRelease:                          state_code = 3'd0;
      StWrOtg, StWrIntRise, StWrIntFall, StWrIfcClk: state_code = 3'd1;
      StRdSts, StRdLatch:                            state_code = 3'd2;
      StSync, StWrCtl, StWrFunc:                     state_code = 3'd3;
      StWrIfcSer, StEnter:                           state_code = 3'd4;
      StSerial:                                      state_code = 3'd5;
      StExit:                                        state_code = 3'd6;
      default:                                       state_code = 3'd7;
    endcase
  end

  assign debug_o = {alive_cnt_q[AliveBit], ready_q, sess_q, pullup_q, serial_drive_q, state_code};

  // The link never drives the bus while DIR is high outside serial mode.
  `ASSERT(NoDriveWhileDir_A, ulpi_dir_i && !serial_drive_q |-> (ulpi_data_oe_o == 8'h00),
          ulpi_clk_i, !rst_ulpi_n)
  `ASSERT_KNOWN(StpKnown_A, ulpi_stp_o, ulpi_clk_i, !rst_ulpi_n)
  `ASSERT_KNOWN(DataOeKnown_A, ulpi_data_oe_o, ulpi_clk_i, !rst_ulpi_n)
  `ASSERT_KNOWN(SenseKnown_A, usb_sense_o, ulpi_clk_i, !rst_ulpi_n)
  `ASSERT_KNOWN(VbusFaultKnown_A, usb_vbus_fault_o, ulpi_clk_i, !rst_ulpi_n)
  `ASSERT_KNOWN(RxKnown_A, {usb_rx_dp_o, usb_rx_dn_o, usb_rx_d_o}, ulpi_clk_i, !rst_ulpi_n)
  `ASSERT_KNOWN(RstKnown_A, ulpi_rst_no, clk_ref_i, !rst_ref_ni)
  // A host leaves serial mode only to change the port power or the transceiver (or by a PHY
  // reset).
  `ASSERT(HostExitOnlyForPowerOrSpeed_A,
          Host && (state_q == StSerial) && (state_d == StExit) |->
          (pullup_req != pullup_q) || (ls_req != ls_q), ulpi_clk_i, !rst_ulpi_n)
  // The device role never writes the host's FUNC_CTRL values.
  `ASSERT(DeviceNoSpeed_A, !Host |-> (state_q != StWrFunc) && !hold_q, ulpi_clk_i, !rst_ulpi_n)

endmodule : usb_ulpi_fs_serial
