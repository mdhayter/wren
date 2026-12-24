// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// USB 1.1 OHCI host controller on TL-UL: SpinalHDL's UsbOhci, generated as UsbOhciWren by
// github.com/mdhayter/spinal-usb-ohci (vendored as hw/vendor/spinal_usb_ohci, one netlist per
// port count and PHY clock), behind Pavona's TL-UL adapters.
//
// - Registers (usb_ohci_reg_top): interrupt, alert test and STATUS, and a 4 KiB window onto the
//   controller's operational registers through tlul_adapter_sram. The controller answers writes
//   as well as reads; the adapter acknowledges writes itself and expects rvalid only for reads,
//   so its write responses are dropped here.
// - DMA: the controller's single-beat accesses through tlul_adapter_host, MaxDmaReqs (the
//   netlist's limit) in flight. The responses must come back in order, which the crossbar gives a
//   host whatever it reaches (a socket holds a request to another device until the earlier
//   responses are back).
// - Clocks: the controller's bus side on clk_i, its PHY side (line timing, root-hub ports) on
//   clk_phy_i. The netlist crosses between them. clk_phy_i may stop while rst_phy_ni is
//   asserted.

`include "prim_assert.sv"

module usb_ohci
  import usb_ohci_reg_pkg::*;
#(
  parameter int NumPorts = 1,
  parameter int PhyClkMhz = 60,
  parameter logic [NumAlerts-1:0] AlertAsyncOn = {NumAlerts{1'b1}},
  // Number of cycles a differential skew is tolerated on the alert signal
  parameter int unsigned AlertSkewCycles = 1
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic clk_phy_i,
  input  logic rst_phy_ni,

  // Registers and the window (named tl_d_*, as in any block that also has a host port)
  input  tlul_pkg::tl_h2d_t tl_d_i,
  output tlul_pkg::tl_d2h_t tl_d_o,

  // DMA
  output tlul_pkg::tl_h2d_t dma_tl_h_o,
  input  tlul_pkg::tl_d2h_t dma_tl_h_i,

  // Alerts
  input  prim_alert_pkg::alert_rx_t [NumAlerts-1:0] alert_rx_i,
  output prim_alert_pkg::alert_tx_t [NumAlerts-1:0] alert_tx_o,

  // Interrupt
  output logic intr_ohci_o,

  // Root-hub ports, in the clk_phy_i domain (usb_overcurrent_i is asynchronous)
  output logic [NumPorts-1:0] usb_tx_dp_o,
  output logic [NumPorts-1:0] usb_tx_dn_o,
  output logic [NumPorts-1:0] usb_tx_oe_o,
  input  logic [NumPorts-1:0] usb_rx_dp_i,
  input  logic [NumPorts-1:0] usb_rx_dn_i,
  output logic [NumPorts-1:0] usb_power_o,
  input  logic [NumPorts-1:0] usb_overcurrent_i
);

  // The netlist's limit on DMA accesses in flight (spinal-usb-ohci --dma-outstanding).
  localparam int unsigned MaxDmaReqs = 2;
  // The controller's register space: 4 KiB of 32-bit words.
  localparam int unsigned CtrlAw = 10;

  `ASSERT_INIT(NumPortsValid_A, NumPorts >= 1 && NumPorts <= MaxPorts)

  ///////////////
  // Registers //
  ///////////////

  usb_ohci_reg2hw_t reg2hw;
  usb_ohci_hw2reg_t hw2reg;
  tlul_pkg::tl_h2d_t tl_win_h2d;
  tlul_pkg::tl_d2h_t tl_win_d2h;
  logic reg_intg_err;

  usb_ohci_reg_top u_reg (
    .clk_i,
    .rst_ni,
    .tl_i      (tl_d_i),
    .tl_o      (tl_d_o),
    .tl_win_o  (tl_win_h2d),
    .tl_win_i  (tl_win_d2h),
    .reg2hw,
    .hw2reg,
    .intg_err_o(reg_intg_err)
  );

  /////////////////////////////////
  // Window: the controller's    //
  // operational registers       //
  /////////////////////////////////

  logic              win_req, win_gnt, win_we, win_rvalid, win_intg_err;
  logic [CtrlAw-1:0] win_addr;
  logic [31:0]       win_wdata, win_wmask, win_rdata;
  logic [1:0]        win_rerror;

  tlul_adapter_sram #(
    .SramAw          (CtrlAw),
    .SramDw          (32),
    .Outstanding     (1),
    .ByteAccess      (1),
    .CmdIntgCheck    (1),
    .EnableRspIntgGen(1),
    .EnableDataIntgGen(1)
  ) u_win_adapter (
    .clk_i,
    .rst_ni,
    .tl_i                      (tl_win_h2d),
    .tl_o                      (tl_win_d2h),
    .en_ifetch_i               (prim_mubi_pkg::MuBi4False),
    .req_o                     (win_req),
    .req_type_o                (),
    .gnt_i                     (win_gnt),
    .we_o                      (win_we),
    .addr_o                    (win_addr),
    .wdata_o                   (win_wdata),
    .wmask_o                   (win_wmask),
    .intg_error_o              (win_intg_err),
    .user_rsvd_o               (),
    .rdata_i                   (win_rdata),
    .rvalid_i                  (win_rvalid),
    .rerror_i                  (win_rerror),
    .compound_txn_in_progress_o(),
    .readback_en_i             (prim_mubi_pkg::MuBi4False),
    .readback_error_o          (),
    .wr_collision_i            (1'b0),
    .write_pending_i           (1'b0)
  );

  // The controller's control port answers every access, in order. Remember which of those in
  // flight are writes, so that their responses can be dropped; hold requests while it is full.
  logic       ctrl_req, ctrl_gnt, ctrl_rvalid, ctrl_err;
  logic [3:0] ctrl_be;
  logic [31:0] ctrl_rdata;
  logic       pend_wready, pend_rvalid, pend_we;

  prim_fifo_sync #(
    .Width(1),
    .Pass (1'b0),
    .Depth(2)
  ) u_ctrl_pending (
    .clk_i,
    .rst_ni,
    .clr_i   (1'b0),
    .wvalid_i(ctrl_req && ctrl_gnt),
    .wready_o(pend_wready),
    .wdata_i (win_we),
    .rvalid_o(pend_rvalid),
    .rready_i(ctrl_rvalid),
    .rdata_o (pend_we),
    .full_o  (),
    .depth_o (),
    .err_o   ()
  );

  assign ctrl_req = win_req && pend_wready;
  assign win_gnt  = ctrl_gnt && pend_wready;
  for (genvar i = 0; i < 4; i++) begin : gen_ctrl_be
    assign ctrl_be[i] = win_wmask[8*i];
  end

  assign win_rvalid = ctrl_rvalid && !pend_we;
  assign win_rdata  = ctrl_rdata;
  // A failed read becomes a TL-UL error response; a failed write was acknowledged already.
  assign win_rerror = {ctrl_err, 1'b0};

  `ASSERT(CtrlRspExpected_A, ctrl_rvalid |-> pend_rvalid)

  // The adapter's mask is per bit, but with ByteAccess it is all ones or all zeros in each byte;
  // pend_rvalid is only checked.
  logic unused_ctrl;
  assign unused_ctrl = ^{win_wmask, pend_rvalid};

  /////////
  // DMA //
  /////////

  logic        dma_req, dma_gnt, dma_we, dma_rvalid, dma_err, dma_intg_err;
  logic [31:0] dma_addr, dma_wdata, dma_rdata;
  logic [3:0]  dma_be;

  tlul_adapter_host #(
    .MAX_REQS              (MaxDmaReqs),
    .EnableDataIntgGen     (1),
    .EnableRspDataIntgCheck(1)
  ) u_dma_adapter (
    .clk_i,
    .rst_ni,
    .req_i       (dma_req),
    .gnt_o       (dma_gnt),
    .addr_i      (dma_addr),
    .we_i        (dma_we),
    .wdata_i     (dma_wdata),
    .wdata_intg_i('0),
    .be_i        (dma_be),
    .instr_type_i(prim_mubi_pkg::MuBi4False),
    .user_rsvd_i ('0),
    .valid_o     (dma_rvalid),
    .rdata_o     (dma_rdata),
    .rdata_intg_o(),
    .err_o       (dma_err),
    .intg_err_o  (dma_intg_err),
    .tl_o        (dma_tl_h_o),
    .tl_i        (dma_tl_h_i)
  );

  ////////////////
  // Controller //
  ////////////////

  logic                ohci_irq;
  logic [NumPorts-1:0] phy_tx_dp, phy_tx_dn, phy_tx_oe_dp, phy_tx_oe_dn, phy_power;
  logic [NumPorts-1:0] overcurrent_phy;

  // Overcurrent into the PHY side.
  prim_flop_2sync #(
    .Width(NumPorts)
  ) u_overcurrent_phy_sync (
    .clk_i (clk_phy_i),
    .rst_ni(rst_phy_ni),
    .d_i   (usb_overcurrent_i),
    .q_o   (overcurrent_phy)
  );

  // The netlist for this port count and PHY clock; spinal-usb-ohci generates one per
  // configuration (gen-wren/UsbOhciWrenP<ports>F<MHz>.v).
  if (NumPorts == 1 && PhyClkMhz == 60) begin : gen_p1f60
    UsbOhciWrenP1F60 u_ohci (
      .io_dma_req                 (dma_req),
      .io_dma_gnt                 (dma_gnt),
      .io_dma_we                  (dma_we),
      .io_dma_addr                (dma_addr),
      .io_dma_wdata               (dma_wdata),
      .io_dma_be                  (dma_be),
      .io_dma_rvalid              (dma_rvalid),
      .io_dma_rdata               (dma_rdata),
      .io_dma_err                 (dma_err),
      .io_ctrl_req                (ctrl_req),
      .io_ctrl_gnt                (ctrl_gnt),
      .io_ctrl_we                 (win_we),
      .io_ctrl_addr               ({win_addr, 2'b00}),
      .io_ctrl_wdata              (win_wdata),
      .io_ctrl_be                 (ctrl_be),
      .io_ctrl_rvalid             (ctrl_rvalid),
      .io_ctrl_rdata              (ctrl_rdata),
      .io_ctrl_err                (ctrl_err),
      .io_interrupt               (ohci_irq),
      .io_usb_0_dp_read           (usb_rx_dp_i[0]),
      .io_usb_0_dp_write          (phy_tx_dp[0]),
      .io_usb_0_dp_writeEnable    (phy_tx_oe_dp[0]),
      .io_usb_0_dm_read           (usb_rx_dn_i[0]),
      .io_usb_0_dm_write          (phy_tx_dn[0]),
      .io_usb_0_dm_writeEnable    (phy_tx_oe_dn[0]),
      .io_management_0_overcurrent(overcurrent_phy[0]),
      .io_management_0_power      (phy_power[0]),
      .phy_clk                    (clk_phy_i),
      .phy_resetn                 (rst_phy_ni),
      .ctrl_clk                   (clk_i),
      .ctrl_resetn                (rst_ni)
    );
  end else if (NumPorts == 2 && PhyClkMhz == 60) begin : gen_p2f60
    UsbOhciWrenP2F60 u_ohci (
      .io_dma_req                 (dma_req),
      .io_dma_gnt                 (dma_gnt),
      .io_dma_we                  (dma_we),
      .io_dma_addr                (dma_addr),
      .io_dma_wdata               (dma_wdata),
      .io_dma_be                  (dma_be),
      .io_dma_rvalid              (dma_rvalid),
      .io_dma_rdata               (dma_rdata),
      .io_dma_err                 (dma_err),
      .io_ctrl_req                (ctrl_req),
      .io_ctrl_gnt                (ctrl_gnt),
      .io_ctrl_we                 (win_we),
      .io_ctrl_addr               ({win_addr, 2'b00}),
      .io_ctrl_wdata              (win_wdata),
      .io_ctrl_be                 (ctrl_be),
      .io_ctrl_rvalid             (ctrl_rvalid),
      .io_ctrl_rdata              (ctrl_rdata),
      .io_ctrl_err                (ctrl_err),
      .io_interrupt               (ohci_irq),
      .io_usb_0_dp_read           (usb_rx_dp_i[0]),
      .io_usb_0_dp_write          (phy_tx_dp[0]),
      .io_usb_0_dp_writeEnable    (phy_tx_oe_dp[0]),
      .io_usb_0_dm_read           (usb_rx_dn_i[0]),
      .io_usb_0_dm_write          (phy_tx_dn[0]),
      .io_usb_0_dm_writeEnable    (phy_tx_oe_dn[0]),
      .io_usb_1_dp_read           (usb_rx_dp_i[1]),
      .io_usb_1_dp_write          (phy_tx_dp[1]),
      .io_usb_1_dp_writeEnable    (phy_tx_oe_dp[1]),
      .io_usb_1_dm_read           (usb_rx_dn_i[1]),
      .io_usb_1_dm_write          (phy_tx_dn[1]),
      .io_usb_1_dm_writeEnable    (phy_tx_oe_dn[1]),
      .io_management_0_overcurrent(overcurrent_phy[0]),
      .io_management_0_power      (phy_power[0]),
      .io_management_1_overcurrent(overcurrent_phy[1]),
      .io_management_1_power      (phy_power[1]),
      .phy_clk                    (clk_phy_i),
      .phy_resetn                 (rst_phy_ni),
      .ctrl_clk                   (clk_i),
      .ctrl_resetn                (rst_ni)
    );
  end else if (NumPorts == 1 && PhyClkMhz == 48) begin : gen_p1f48
    UsbOhciWrenP1F48 u_ohci (
      .io_dma_req                 (dma_req),
      .io_dma_gnt                 (dma_gnt),
      .io_dma_we                  (dma_we),
      .io_dma_addr                (dma_addr),
      .io_dma_wdata               (dma_wdata),
      .io_dma_be                  (dma_be),
      .io_dma_rvalid              (dma_rvalid),
      .io_dma_rdata               (dma_rdata),
      .io_dma_err                 (dma_err),
      .io_ctrl_req                (ctrl_req),
      .io_ctrl_gnt                (ctrl_gnt),
      .io_ctrl_we                 (win_we),
      .io_ctrl_addr               ({win_addr, 2'b00}),
      .io_ctrl_wdata              (win_wdata),
      .io_ctrl_be                 (ctrl_be),
      .io_ctrl_rvalid             (ctrl_rvalid),
      .io_ctrl_rdata              (ctrl_rdata),
      .io_ctrl_err                (ctrl_err),
      .io_interrupt               (ohci_irq),
      .io_usb_0_dp_read           (usb_rx_dp_i[0]),
      .io_usb_0_dp_write          (phy_tx_dp[0]),
      .io_usb_0_dp_writeEnable    (phy_tx_oe_dp[0]),
      .io_usb_0_dm_read           (usb_rx_dn_i[0]),
      .io_usb_0_dm_write          (phy_tx_dn[0]),
      .io_usb_0_dm_writeEnable    (phy_tx_oe_dn[0]),
      .io_management_0_overcurrent(overcurrent_phy[0]),
      .io_management_0_power      (phy_power[0]),
      .phy_clk                    (clk_phy_i),
      .phy_resetn                 (rst_phy_ni),
      .ctrl_clk                   (clk_i),
      .ctrl_resetn                (rst_ni)
    );
  end else if (NumPorts == 2 && PhyClkMhz == 48) begin : gen_p2f48
    UsbOhciWrenP2F48 u_ohci (
      .io_dma_req                 (dma_req),
      .io_dma_gnt                 (dma_gnt),
      .io_dma_we                  (dma_we),
      .io_dma_addr                (dma_addr),
      .io_dma_wdata               (dma_wdata),
      .io_dma_be                  (dma_be),
      .io_dma_rvalid              (dma_rvalid),
      .io_dma_rdata               (dma_rdata),
      .io_dma_err                 (dma_err),
      .io_ctrl_req                (ctrl_req),
      .io_ctrl_gnt                (ctrl_gnt),
      .io_ctrl_we                 (win_we),
      .io_ctrl_addr               ({win_addr, 2'b00}),
      .io_ctrl_wdata              (win_wdata),
      .io_ctrl_be                 (ctrl_be),
      .io_ctrl_rvalid             (ctrl_rvalid),
      .io_ctrl_rdata              (ctrl_rdata),
      .io_ctrl_err                (ctrl_err),
      .io_interrupt               (ohci_irq),
      .io_usb_0_dp_read           (usb_rx_dp_i[0]),
      .io_usb_0_dp_write          (phy_tx_dp[0]),
      .io_usb_0_dp_writeEnable    (phy_tx_oe_dp[0]),
      .io_usb_0_dm_read           (usb_rx_dn_i[0]),
      .io_usb_0_dm_write          (phy_tx_dn[0]),
      .io_usb_0_dm_writeEnable    (phy_tx_oe_dn[0]),
      .io_usb_1_dp_read           (usb_rx_dp_i[1]),
      .io_usb_1_dp_write          (phy_tx_dp[1]),
      .io_usb_1_dp_writeEnable    (phy_tx_oe_dp[1]),
      .io_usb_1_dm_read           (usb_rx_dn_i[1]),
      .io_usb_1_dm_write          (phy_tx_dn[1]),
      .io_usb_1_dm_writeEnable    (phy_tx_oe_dn[1]),
      .io_management_0_overcurrent(overcurrent_phy[0]),
      .io_management_0_power      (phy_power[0]),
      .io_management_1_overcurrent(overcurrent_phy[1]),
      .io_management_1_power      (phy_power[1]),
      .phy_clk                    (clk_phy_i),
      .phy_resetn                 (rst_phy_ni),
      .ctrl_clk                   (clk_i),
      .ctrl_resetn                (rst_ni)
    );
  end else begin : gen_no_netlist
    $error("usb_ohci: no netlist for NumPorts %0d at PhyClkMhz %0d", NumPorts, PhyClkMhz);
  end

  assign usb_tx_dp_o = phy_tx_dp;
  assign usb_tx_dn_o = phy_tx_dn;
  // The netlist drives D+ and D- together.
  assign usb_tx_oe_o = phy_tx_oe_dp;
  assign usb_power_o = phy_power;

  `ASSERT(TxOeMatch_A, phy_tx_oe_dp == phy_tx_oe_dn, clk_phy_i, !rst_phy_ni)
  logic unused_tx_oe_dn;
  assign unused_tx_oe_dn = ^phy_tx_oe_dn;

  ///////////////
  // Interrupt //
  ///////////////

  prim_intr_hw #(
    .Width(1),
    .IntrT("Status")
  ) u_intr_ohci (
    .clk_i,
    .rst_ni,
    .event_intr_i          (ohci_irq),
    .reg2hw_intr_enable_q_i(reg2hw.intr_enable.q),
    .reg2hw_intr_test_q_i  (reg2hw.intr_test.q),
    .reg2hw_intr_test_qe_i (reg2hw.intr_test.qe),
    .reg2hw_intr_state_q_i (reg2hw.intr_state.q),
    .hw2reg_intr_state_de_o(hw2reg.intr_state.de),
    .hw2reg_intr_state_d_o (hw2reg.intr_state.d),
    .intr_o                (intr_ohci_o)
  );

  ////////////
  // STATUS //
  ////////////

  // The PHY side's reset, power and overcurrent, into clk_i.
  logic                phy_active_phy, phy_active;
  logic [NumPorts-1:0] power_sync, overcurrent_sync;

  // phy_active_phy: the PHY side is out of reset and its clock runs. Not a data synchroniser (its
  // input is constant): a reset-release flag in the clk_phy_i domain, cleared at once by
  // rst_phy_ni and set two clk_phy_i edges after its release, so it rises only once clk_phy_i
  // runs (a ULPI PHY's clock stops while the PHY is in reset). Two flops, the reset-release
  // synchroniser's form, so an asynchronous release of rst_phy_ni is safe too; and the reset net
  // itself is not fed as data into u_status_sync below.
  prim_flop_2sync #(
    .Width(1)
  ) u_phy_active_phy (
    .clk_i (clk_phy_i),
    .rst_ni(rst_phy_ni),
    .d_i   (1'b1),
    .q_o   (phy_active_phy)
  );

  prim_flop_2sync #(
    .Width(1 + 2 * NumPorts)
  ) u_status_sync (
    .clk_i,
    .rst_ni,
    .d_i   ({phy_active_phy, phy_power, usb_overcurrent_i}),
    .q_o   ({phy_active, power_sync, overcurrent_sync})
  );

  assign hw2reg.status.phy_active.d  = phy_active;
  assign hw2reg.status.power.d       = MaxPorts'(power_sync);
  assign hw2reg.status.overcurrent.d = MaxPorts'(overcurrent_sync);

  //////////////////
  // BUILD_CONFIG //
  //////////////////

  assign hw2reg.build_config.num_ports.d   = 4'(NumPorts);
  assign hw2reg.build_config.phy_clk_mhz.d = 8'(PhyClkMhz);

  ////////////
  // Alerts //
  ////////////

  logic [NumAlerts-1:0] alert_test, alerts;

  assign alert_test = {reg2hw.alert_test.q & reg2hw.alert_test.qe};
  assign alerts[0]  = reg_intg_err | win_intg_err | dma_intg_err;

  for (genvar i = 0; i < NumAlerts; i++) begin : gen_alert_tx
    prim_alert_sender #(
      .AsyncOn   (AlertAsyncOn[i]),
      .SkewCycles(AlertSkewCycles),
      .IsFatal   (1'b1)
    ) u_prim_alert_sender (
      .clk_i,
      .rst_ni,
      .alert_test_i (alert_test[i]),
      .alert_req_i  (alerts[i]),
      .alert_ack_o  (),
      .alert_state_o(),
      .alert_rx_i   (alert_rx_i[i]),
      .alert_tx_o   (alert_tx_o[i])
    );
  end

  ////////////////
  // Assertions //
  ////////////////

  `ASSERT_KNOWN(TlDValidKnown_A, tl_d_o.d_valid)
  `ASSERT_KNOWN(TlAReadyKnown_A, tl_d_o.a_ready)
  `ASSERT_KNOWN(DmaAValidKnown_A, dma_tl_h_o.a_valid)
  `ASSERT_KNOWN(DmaDReadyKnown_A, dma_tl_h_o.d_ready)
  `ASSERT_KNOWN(AlertTxKnown_A, alert_tx_o)
  `ASSERT_KNOWN(IntrOhciKnown_A, intr_ohci_o)
  `ASSERT_KNOWN(UsbTxOeKnown_A, usb_tx_oe_o, clk_phy_i, !rst_phy_ni)
  `ASSERT_KNOWN(UsbPowerKnown_A, usb_power_o, clk_phy_i, !rst_phy_ni)

  // The register file's write-enable check raises the fatal alert.
  `ASSERT_PRIM_REG_WE_ONEHOT_ERROR_TRIGGER_ALERT(RegWeOnehotCheck_A, u_reg, alert_tx_o[0])

endmodule
