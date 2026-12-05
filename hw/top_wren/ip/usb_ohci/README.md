# USB_OHCI: USB 1.1 OHCI host controller

A USB 1.1 (full and low speed) host controller with the Open Host Controller Interface (OHCI 1.0a),
so that a standard OHCI driver (TinyUSB's, Linux's) can drive it. The controller is SpinalHDL's
`UsbOhci`, generated outside this repository by github.com/mdhayter/spinal-usb-ohci and vendored as
`hw/vendor/spinal_usb_ohci` (one netlist per port count and PHY clock); this block wraps it for
TL-UL with Pavona's adapters.

## Interfaces

- **Registers** (TL-UL device): `INTR_STATE`/`INTR_ENABLE`/`INTR_TEST` for the controller's
  interrupt (a status interrupt: it follows the controller's, and is cleared there), `ALERT_TEST`,
  and `STATUS` (the PHY side out of reset, each port's power and overcurrent). At 0x1000 a 4 KiB
  window onto the controller's operational registers at their OHCI offsets (`HcRevision` at
  0x1000), through `tlul_adapter_sram`.
- **DMA** (TL-UL host `dma`): the controller's descriptor and buffer accesses, single 32-bit
  beats through `tlul_adapter_host`, up to two in flight. Their responses must come back in order,
  so connect it to one memory (Wren's main SRAM) only. Write data carries integrity; response
  integrity is checked.
- **Alert** `fatal_fault`: a TL-UL integrity error on the device port or the DMA port.
- **Root-hub ports** (`NumPorts`, 1 or 2), in the `clk_phy_i` domain: `usb_tx_dp`, `usb_tx_dn`,
  `usb_tx_oe` and `usb_rx_dp`, `usb_rx_dn` for a full/low-speed PHY or a serial-mode ULPI bridge
  (`usb_ulpi_fs_serial` in its host role), `usb_power` for the port's VBUS switch, and
  `usb_overcurrent` (asynchronous, synchronised here).

## Clocks

`clk_i` is the bus side. `clk_phy_i` is the controller's PHY side, an integer multiple of 12 MHz
(`PhyClkMhz`: 60 for the TUSB1210's ULPI_CLK, or 48 for Wren's `usb` clock on a board
without a PHY, one port only); it may stop while `rst_phy_ni` is asserted, as a
ULPI PHY's clock does while the PHY is in reset. The netlist crosses between the two.

## Parameters

`NumPorts` and `PhyClkMhz` pick the netlist (`UsbOhciWrenP<ports>F<MHz>`); a combination with no
netlist is an elaboration error. Add one by generating it in spinal-usb-ohci and re-vendoring.

## Test

`dv/run.sh` runs a unit test with Verilator at one and two ports: `STATUS`, registers through the
window, the frame number DMA'd into an HCCA in a TL-UL memory, the interrupt and `INTR_TEST`, and
`ALERT_TEST`. The controller itself is tested in spinal-usb-ohci (its random and power tests).
