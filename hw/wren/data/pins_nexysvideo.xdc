## Copyright lowRISC and contributors (COSMIC project).
## Copyright Mark Hayter.
## Licensed under the Apache License, Version 2.0, see LICENSE for details.
## SPDX-License-Identifier: Apache-2.0
## Pins for chip_wren_nexysvideo on the Digilent Nexys Video.
## Copied (and modified) from pins_genesys2.xdc: the same pads and jobs, with
## the pins and I/O standards from Digilent's Nexys Video master XDC and
## reference manual.
##
## Pad pulls set by software do nothing on the FPGA: the pulls here are fixed.
##
## Banks: 14 (FT2232H, FT232R, OLED, flash, JA) and 34 (clock, JB, JC) are
## 3.3 V; 13 (LEDs, VADJ control) is 2.5 V; 35 (reset button) is 1.5 V; 15 and
## 16 (switches, buttons, JXADC) are on VADJ, which the chip level sets to
## 3.3 V through VADJ_EN and SET_VADJ (reference manual, Power Supplies; the
## board's pulls give 1.2 V until it does, and under any other bitstream).

## Configuration bank voltage (master XDC)
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CFGBVS VCCO [current_design]

## Clock: 100 MHz, single-ended
set_property -dict { PACKAGE_PIN R4    IOSTANDARD LVCMOS33 } [get_ports { IO_CLK }];
create_clock -add -name sys_clk_pin -period 10.00 -waveform {0 5} [get_ports IO_CLK]

## Resets
# CPU reset button, active low.
set_property -dict { PACKAGE_PIN G4    IOSTANDARD LVCMOS15 } [get_ports { POR_N }];
# FT2232H channel A ACBUS6 (prog_oen; the FPGA's dual-purpose CSI_B pin, user
# I/O after configuration). Not driven in FTDI bit-bang modes (pulled up there,
# as here), so bit-banging ADBUS never resets the chip.
set_property -dict { PACKAGE_PIN V17   IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IO_FTDI_RST_N }];

## VADJ control, bank 13 at 2.5 V
set_property -dict { PACKAGE_PIN V14   IOSTANDARD LVCMOS25 } [get_ports { VADJ_EN }];
set_property -dict { PACKAGE_PIN AA13  IOSTANDARD LVCMOS25 } [get_ports { SET_VADJ[0] }];
set_property -dict { PACKAGE_PIN AB17  IOSTANDARD LVCMOS25 } [get_ports { SET_VADJ[1] }];

## LEDs (GPIO 0-7), bank 13 at 2.5 V
set_property -dict { PACKAGE_PIN T14   IOSTANDARD LVCMOS25 } [get_ports { IOB0 }]; # LD0
set_property -dict { PACKAGE_PIN T15   IOSTANDARD LVCMOS25 } [get_ports { IOB1 }]; # LD1
set_property -dict { PACKAGE_PIN T16   IOSTANDARD LVCMOS25 } [get_ports { IOB2 }]; # LD2
set_property -dict { PACKAGE_PIN U16   IOSTANDARD LVCMOS25 } [get_ports { IOB3 }]; # LD3
set_property -dict { PACKAGE_PIN V15   IOSTANDARD LVCMOS25 } [get_ports { IOB6 }]; # LD4
set_property -dict { PACKAGE_PIN W16   IOSTANDARD LVCMOS25 } [get_ports { IOB7 }]; # LD5
set_property -dict { PACKAGE_PIN W15   IOSTANDARD LVCMOS25 } [get_ports { IOB8 }]; # LD6
set_property -dict { PACKAGE_PIN Y13   IOSTANDARD LVCMOS25 } [get_ports { IOC9 }]; # LD7

## Switches (GPIO 8-15), on VADJ (3.3 V)
set_property -dict { PACKAGE_PIN E22   IOSTANDARD LVCMOS33 } [get_ports { IOR10 }]; # SW0
set_property -dict { PACKAGE_PIN F21   IOSTANDARD LVCMOS33 } [get_ports { IOR11 }]; # SW1
set_property -dict { PACKAGE_PIN G21   IOSTANDARD LVCMOS33 } [get_ports { IOR12 }]; # SW2
set_property -dict { PACKAGE_PIN G22   IOSTANDARD LVCMOS33 } [get_ports { IOR13 }]; # SW3
set_property -dict { PACKAGE_PIN H17   IOSTANDARD LVCMOS33 } [get_ports { IOC10 }]; # SW4
set_property -dict { PACKAGE_PIN J16   IOSTANDARD LVCMOS33 } [get_ports { IOC11 }]; # SW5
set_property -dict { PACKAGE_PIN K13   IOSTANDARD LVCMOS33 } [get_ports { IOC12 }]; # SW6
set_property -dict { PACKAGE_PIN M17   IOSTANDARD LVCMOS33 } [get_ports { IOA6 }];  # SW7

## Buttons (GPIO 16-20), active high with board pull-downs, on VADJ (3.3 V)
set_property -dict { PACKAGE_PIN B22   IOSTANDARD LVCMOS33 } [get_ports { IOA7 }];  # BTNC
set_property -dict { PACKAGE_PIN F15   IOSTANDARD LVCMOS33 } [get_ports { IOA8 }];  # BTNU
set_property -dict { PACKAGE_PIN D22   IOSTANDARD LVCMOS33 } [get_ports { IOB9 }];  # BTND
set_property -dict { PACKAGE_PIN C22   IOSTANDARD LVCMOS33 } [get_ports { IOB10 }]; # BTNL
set_property -dict { PACKAGE_PIN D14   IOSTANDARD LVCMOS33 } [get_ports { IOC6 }];  # BTNR

## Spare GPIO 21 on Pmod JXADC7, on VADJ (3.3 V)
set_property -dict { PACKAGE_PIN H14   IOSTANDARD LVCMOS33 } [get_ports { IOR6 }];  # JXADC7

## Boot straps (GPIO 22-24) on FT2232H channel A ACBUS0, ACBUS3 and ACBUS5
## (prog_rxen, prog_wrn, prog_clko: the FT245 FIFO pins RXF#, WR# and CLKOUT).
## Active low at the board and inverted in the chip level. These ACBUS pins are
## not driven in FTDI bit-bang modes and float high on its pull-ups, the
## inactive level; pulled up here too.
set_property -dict { PACKAGE_PIN N17   IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOC0 }]; # ACBUS0
set_property -dict { PACKAGE_PIN R19   IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOC1 }]; # ACBUS3
set_property -dict { PACKAGE_PIN Y18   IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOC2 }]; # ACBUS5

## GPIO 29-30 on FT2232H channel A ADBUS4-5 (prog_d4-d5), which the host can
## sample with FTDI synchronous bit-bang. Pulled up for a defined level while
## neither side drives them.
set_property -dict { PACKAGE_PIN R17   IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOR5 }]; # ADBUS4
set_property -dict { PACKAGE_PIN P16   IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOR7 }]; # ADBUS5

## OLED (SSD1306): control lines on GPIO 25-28, SPI on spi_host1, all 3.3 V.
## No pulls: the board's pull-ups keep VDD and VBAT off while the pads float.
set_property -dict { PACKAGE_PIN W22   IOSTANDARD LVCMOS33 } [get_ports { IOA0 }]; # OLED_DC
set_property -dict { PACKAGE_PIN U21   IOSTANDARD LVCMOS33 } [get_ports { IOA1 }]; # OLED_RES
set_property -dict { PACKAGE_PIN V22   IOSTANDARD LVCMOS33 } [get_ports { IOA2 }]; # OLED_VDD
set_property -dict { PACKAGE_PIN P20   IOSTANDARD LVCMOS33 } [get_ports { IOA4 }]; # OLED_VBAT
set_property -dict { PACKAGE_PIN W21   IOSTANDARD LVCMOS33 } [get_ports { IOA3 }]; # OLED_SCLK
set_property -dict { PACKAGE_PIN Y22   IOSTANDARD LVCMOS33 } [get_ports { IOA5 }]; # OLED_SDIN

## spi_host0: on-board Quad-SPI flash (Spansion S25FL256S), the FPGA's
## configuration flash. SCK is CCLK, driven through STARTUPE2 (no pin here).
set_property -dict { PACKAGE_PIN T19   IOSTANDARD LVCMOS33 } [get_ports { SPI_HOST_CS_L }];
set_property -dict { PACKAGE_PIN P22   IOSTANDARD LVCMOS33 } [get_ports { SPI_HOST_D0 }];
set_property -dict { PACKAGE_PIN R22   IOSTANDARD LVCMOS33 } [get_ports { SPI_HOST_D1 }];
set_property -dict { PACKAGE_PIN P21   IOSTANDARD LVCMOS33 } [get_ports { SPI_HOST_D2 }];
set_property -dict { PACKAGE_PIN R21   IOSTANDARD LVCMOS33 } [get_ports { SPI_HOST_D3 }];

## uart0: on-board USB UART (FT232R)
set_property -dict { PACKAGE_PIN V18   IOSTANDARD LVCMOS33 } [get_ports { IOC3 }]; # RX (uart_tx_in)
set_property -dict { PACKAGE_PIN AA19  IOSTANDARD LVCMOS33 } [get_ports { IOC4 }]; # TX (uart_rx_out)

## uart1: PmodUSBUART (JP1 on LCL) in the top row of Pmod JXADC, on VADJ
## (3.3 V), through the board's 100 ohm series resistors (pin names from the
## FT232RQ's side)
set_property -dict { PACKAGE_PIN G15   IOSTANDARD LVCMOS33 } [get_ports { IOB4 }];           # RX, JXADC3 (Pmod TXD)
set_property -dict { PACKAGE_PIN H13   IOSTANDARD LVCMOS33 } [get_ports { IOB5 }];           # TX, JXADC2 (Pmod RXD)
set_property -dict { PACKAGE_PIN J15   IOSTANDARD LVCMOS33 } [get_ports { IO_UART1_CTS_N }]; # JXADC4 (Pmod CTS#)

## i2c0: PmodHYGRO in the bottom row of Pmod JA (its pins 3 and 4 on JA9 and
## JA10; its NC pins 1 and 2 on JA7 and JA8). JA's 200 ohm series resistors are
## fine at 400 kHz; the FPGA pull-ups sit beside the PmodHYGRO's.
set_property -dict { PACKAGE_PIN AA20  IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOB11 }]; # SCL, JA9
set_property -dict { PACKAGE_PIN AA18  IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOB12 }]; # SDA, JA10

## spi_device on FT2232H channel A (Digilent DSPI): the FT2232H is the SPI host.
set_property -dict { PACKAGE_PIN U20   IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { SPI_DEV_CLK  }]; # prog_d0
set_property -dict { PACKAGE_PIN U17   IOSTANDARD LVCMOS33 PULLTYPE PULLUP   } [get_ports { SPI_DEV_CS_L }]; # prog_d3
set_property -dict { PACKAGE_PIN P14   IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { SPI_DEV_D0   }]; # prog_d1, host MOSI
set_property -dict { PACKAGE_PIN P15   IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { SPI_DEV_D1   }]; # prog_d2, host MISO
set_property -dict { PACKAGE_PIN R14   IOSTANDARD LVCMOS33                   } [get_ports { IO_SPIEN     }]; # prog_spien

## usbdev on the USB PHY PMOD (a TI TUSB1106 transceiver) in Pmod JB: all eight
## signals, each in one direction, through JB's 0 ohm shunts. Not for the Dual USB
## PMOD, whose D+, D-, pull-up and VBUS sense are on 7-10.
set_property -dict { PACKAGE_PIN V9    IOSTANDARD LVCMOS33 } [get_ports { USB_PHY_TX_DP }];    # JB1, VPO
set_property -dict { PACKAGE_PIN V8    IOSTANDARD LVCMOS33 } [get_ports { USB_PHY_TX_DN }];    # JB2, VMO
set_property -dict { PACKAGE_PIN V7    IOSTANDARD LVCMOS33 } [get_ports { USB_P }];            # JB3, VP
set_property -dict { PACKAGE_PIN W7    IOSTANDARD LVCMOS33 } [get_ports { USB_N }];            # JB4, VM
set_property -dict { PACKAGE_PIN W9    IOSTANDARD LVCMOS33 } [get_ports { IO_USB_DPPULLUP0 }]; # JB7, SOFTCON: D+ pull-up
set_property -dict { PACKAGE_PIN Y9    IOSTANDARD LVCMOS33 } [get_ports { IOC7 }];             # JB8, VBUS sense (VBUS / 2)
set_property -dict { PACKAGE_PIN Y8    IOSTANDARD LVCMOS33 } [get_ports { USB_PHY_OE_N }];     # JB9, OE
set_property -dict { PACKAGE_PIN Y7    IOSTANDARD LVCMOS33 } [get_ports { USB_PHY_RX_D }];     # JB10, RCV

## usb_ohci's ports on the PMOD-USBHOST in Pmod JC: port 0 its upper USB-A
## port, port 1 its lower, each with D+ in the top row and D- below it (a meter
## check: the module's schematic numbers its connector the other way round). No
## series resistors on the module or on JC; the FPGA's pull-downs stand in for
## the host's 15 kohm. Drive and slew as the Dual USB PMOD's.
set_property -dict { PACKAGE_PIN AA6   IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_HOST_DP[0] }]; # JC2
set_property -dict { PACKAGE_PIN T6    IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_HOST_DN[0] }]; # JC8
set_property -dict { PACKAGE_PIN Y6    IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_HOST_DP[1] }]; # JC1
set_property -dict { PACKAGE_PIN R6    IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_HOST_DN[1] }]; # JC7

## rv_dm JTAG on Pmod JA, the same pin positions as the Genesys 2's JD (wires
## from the adapter: top row and JA7, which sits under the PmodHYGRO's NC pin 1)
set_property -dict { PACKAGE_PIN AB22  IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOR3 }]; # JA1, TCK
set_property -dict { PACKAGE_PIN AB21  IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOR0 }]; # JA2, TMS
set_property -dict { PACKAGE_PIN AB20  IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOR2 }]; # JA3, TDI
set_property -dict { PACKAGE_PIN AB18  IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOR4 }]; # JA4, TRST_N
set_property -dict { PACKAGE_PIN Y21   IOSTANDARD LVCMOS33                 } [get_ports { IOR1 }]; # JA7, TDO
