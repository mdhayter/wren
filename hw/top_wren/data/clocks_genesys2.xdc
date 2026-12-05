## Copyright lowRISC contributors (OpenTitan project).
## Copyright Mark Hayter.
## Licensed under the Apache License, Version 2.0, see LICENSE for details.
## SPDX-License-Identifier: Apache-2.0

## Clocks of the Genesys 2 board beyond its clock input (in pins_genesys2.xdc).
## Read after clocks.xdc.

## TUSB1210 ULPI: the PHY's 60 MHz output clock (output clock mode). Interface
## timing at the PHY (TUSB1210 datasheet 6.14, output clock): its outputs change
## 1.2-5 ns after CLK; its inputs need 6 ns setup and 0 ns hold. Board traces
## are short and ignored. In 6-pin serial mode DATA carries usbdev's signals,
## which are asynchronous to ulpi_clk; those paths are between asynchronous
## groups and so not timed.
create_clock -add -name ulpi_clk -period 16.667 -waveform {0 8.333} [get_ports ULPI_CLK]
set ulpi_in  [get_ports {ULPI_DATA[*] ULPI_DIR ULPI_NXT}]
set ulpi_out [get_ports {ULPI_DATA[*] ULPI_STP}]
set_input_delay  -clock ulpi_clk -max 5.0 ${ulpi_in}
set_input_delay  -clock ulpi_clk -min 1.2 ${ulpi_in}
set_output_delay -clock ulpi_clk -max 6.0 ${ulpi_out}
set_output_delay -clock ulpi_clk -min 0.0 ${ulpi_out}

## ULPI_CLK is asynchronous to every other clock.
set_clock_groups -asynchronous -group ulpi_clk -group [get_clocks -filter {NAME != ulpi_clk}]
