# USB_OHCI: USB 1.1 OHCI host controller

A USB 1.1 (full and low speed) host controller with the Open Host Controller Interface (OHCI 1.0a), so that a standard OHCI driver (TinyUSB's, Linux's) can drive it.
The controller is SpinalHDL's `UsbOhci`, generated outside this repository by github.com/mdhayter/spinal-usb-ohci and vendored as `hw/vendor/spinal_usb_ohci` (one netlist per port count and PHY clock); this block wraps it for TL-UL with Pavona's adapters.

## Interfaces

- **Registers** (TL-UL device): `INTR_STATE`/`INTR_ENABLE`/`INTR_TEST` for the controller's interrupt (a status interrupt: it follows the controller's, and is cleared there), `ALERT_TEST`, `STATUS` (the PHY side out of reset, each port's power and overcurrent, room for OHCI's 15 ports laid out as in `HcRhDescriptorB`) and `BUILD_CONFIG` (the parameters `NumPorts` and `PhyClkMhz`, for software).
  At 0x1000 a 4 KiB window onto the controller's operational registers at their OHCI offsets (`HcRevision` at 0x1000), through `tlul_adapter_sram`.
- **DMA** (TL-UL host `dma`): the controller's descriptor and buffer accesses, single 32-bit beats through `tlul_adapter_host`, up to two in flight.
  Their responses must come back in order, which Pavona's crossbar gives a host whatever it reaches (a socket holds a request to another device until the earlier responses are back).
  Write data carries integrity; response integrity is checked.
- **Alert** `fatal_fault`: a TL-UL integrity error on the device port or the DMA port.
- **Root-hub ports** (`NumPorts`, 1 or 2), in the `clk_phy_i` domain: `usb_tx_dp`, `usb_tx_dn`, `usb_tx_oe` and `usb_rx_dp`, `usb_rx_dn` for a full/low-speed PHY or a serial-mode ULPI bridge (`usb_ulpi_fs_serial` in its host role), `usb_power` for the port's VBUS switch, and `usb_overcurrent` (asynchronous, synchronised here).

## Software

`data/ohci.hjson` describes the operational registers of any OHCI 1.0a controller, from the specification's section 7: offsets (from the window), fields, access and the specification's reset values.
It is a description only: the controller implements the registers, answering a cycle after a request and stalling while it changes state, which reggen's own registers can't do.
It generates `ohci_regs.h` (`//hw/ip/usb_ohci/data:ohci_c_regs`) and the documentation.

This controller's configuration, the values the specification leaves to the implementation: `HcRhDescriptorA` NDP = `NumPorts` (in `BUILD_CONFIG`), ganged power switching (PSM 0, NPS 0), global overcurrent protection (OCPM 0, NOCP 0), POTPGT 10 (20 ms), so 0x0a000000 + NumPorts; `HcRhDescriptorB` every port removable with its port power control mask bit set, so DR 0 and PPCM one bit per port.
Known difference from the specification: software can write `HcDoneHead`.

## Clocks

`clk_i` is the bus side.
`clk_phy_i` is the controller's PHY side, an integer multiple of 12 MHz (`PhyClkMhz`: 60 for the TUSB1210's ULPI_CLK, or 48 for Wren's `usb` clock on a board without a PHY); it may stop while `rst_phy_ni` is asserted, as a ULPI PHY's clock does while the PHY is in reset.
The netlist crosses between the two.
`STATUS.phy_active` is set two `clk_phy_i` cycles after `rst_phy_ni` is released, so it also shows the PHY clock running.

## Parameters

`NumPorts` and `PhyClkMhz` pick the netlist (`UsbOhciWrenP<ports>F<MHz>`); a combination with no netlist is an elaboration error.
Add one by generating it in spinal-usb-ohci and re-vendoring.

## Test

`dv/run.sh` runs a unit test with Verilator on each netlist (one and two ports, at 60 and 48 MHz): `STATUS`, registers through the window, the frame number DMA'd into an HCCA in a TL-UL memory, the interrupt and `INTR_TEST`, and `ALERT_TEST`.
Pavona's assertions are on (`util/verilator-assert`).
`sw/device/lib/dif/dif_usb_ohci_unittest.cc` tests the DIF on a register model, on the host.
The controller itself is tested in spinal-usb-ohci (its random and power tests).
