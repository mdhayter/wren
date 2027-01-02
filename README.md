# Wren: a Pavona top kept outside Pavona

Wren is a small [Pavona](https://pavona.org) top (64 KiB flash, no OTP or lc_ctrl) for Verilator and two FPGA boards, the Digilent Genesys 2 and Nexys Video.
It comes with a choice of three cores: `wren` has Ibex, `cactuswren` has Microsoft's CHERIoT-Kudu and `giantwren` has VexiiRiscv (see "Three tops").
This repository holds only these tops.
It is a Bazel module (`pavona_wren`) that uses a Pavona checkout as a dependency, so Pavona needs no line naming Wren.
It is also meant as the model for keeping any top out of tree: see "Making your own out-of-tree top" below.

![Block diagram of Wren: the core, one of three, and the other blocks on the main and peripheral crossbars, coloured by clock](doc/wren-chip.svg)

An arrow points from the block that starts an access; a line without an arrow goes to pins.
The board sections below have the same diagram with what is attached to the pins.

Only sources are committed.
Everything Pavona's generators make from them is listed in `.gitignore` and is made by `util/regen.sh`.

## Layout and prerequisites

The Pavona checkout must be next to this one, as `../pavona`:
```
<dir>/pavona   Pavona, with the out-of-tree fixes until they are upstream: branch for-wren of
               github.com/mdhayter/pavona. PAVONA_COMMIT has the commit the tops were last
               tested with, and util/regen.sh warns if the checkout is at another one
<dir>/wren     this repository
```
`MODULE.bazel` points at it (`local_path_override(path = "../pavona")`), `.bazelrc` imports its `.bazelrc`, and a few files here are symlinks into it (below).
Set Pavona up as its `doc/getting_started` says, including its Python venv.

## Build

```sh
source ../pavona/.venv/bin/activate
util/regen.sh                      # once after a clone, and after any change to the sources
../pavona/.bin/bazelisk test @pavona_pavona//sw/device/examples/hello_world:hello_world_sim_verilator
../pavona/.bin/bazelisk build //hw/top_wren/bitstream:fpga_genesys2    # needs Vivado
../pavona/.bin/bazelisk build //hw/top_wren/bitstream:fpga_genesys2_test_rom
../pavona/.bin/bazelisk test @pavona_pavona//sw/device/examples/hello_world:hello_world_fpga_genesys2_test_rom   # Genesys 2 attached (see "Genesys 2 setup")
```
Wren maps Pavona's test roles to its environments (`test_envs` in `hw/top_wren/defs.bzl`), so Pavona's tests that ask for a role, and whose IPs Wren has, get Wren targets: `fpga_test_rom` gives `..._fpga_genesys2_test_rom` and `..._fpga_nexysvideo_test_rom` (one per board; see "Nexys Video setup"), `sim_verilator` gives `..._sim_verilator`.
The first `bazel test` on the board synthesizes once more, for the test's configuration (the universal splice, as Egret's tests use).

The second build is the bitstream with the test ROM spliced in (Vivado's `updatemem`, seconds once the bitstream is built).
Set the same environment for Vivado (its `bin` folder in `PATH`, `XILINXD_LICENSE_FILE`) for every Bazel command, also those that need no Vivado: it is part of the bitstream actions' keys, so a run without it rebuilds them.
Use the checkout's bazelisk (its `bazelisk.sh` changes to its own directory).
`.bazelrc` makes Wren the top (`--@pavona_pavona//hw/top:top=wren`).
Pavona's labels are `@pavona_pavona//...` from here; Wren's are `//hw/top_wren/...` (the top), `//hw/wren/...` (boards, clocks and software) and `//hw/ip/...` (its own blocks).
For host options, see `.bazelrc`.

## Three tops

| top | core | select it with |
|---|---|---|
| `wren` | Ibex | nothing, it is the default |
| `cactuswren` | [CHERIoT-Kudu](hw/top_cactuswren/README.md), without CHERIoT | `--config=kudu` |
| `giantwren` | [VexiiRiscv](hw/top_giantwren/README.md), 32-bit | `--config=vexii` |

All are written from the same templates, for the same boards.
Only the core and, on the Nexys Video, the main clock differ.

| | `wren` (Ibex) | `cactuswren` (Kudu) | `giantwren` (VexiiRiscv) |
|---|---|---|---|
| **Build** | | | |
| Genesys 2: clock; CoreMark | 50 MHz; not measured | 50 MHz; not measured | 50 MHz; not measured |
| Nexys Video: clock; CoreMark | 38.7 MHz; 99.2 | 46.2 MHz; 144.5 | 50 MHz; 161.3 |
| **Instruction set** | | | |
| base | RV32IMC | RV32IMC | RV32IMC |
| bit manipulation, ratified | Zba, Zbb, Zbc, Zbs, Zbkb, Zbkx | Zba, Zbb, Zbc, Zbs, Zbkb, Zbkx | Zba, Zbb, Zbc, Zbs, Zbkb, Zbkx |
| bit manipulation, never ratified | most of the old draft (`OTEarlGrey`: all but Zbe) | none | none |
| compressed | Zca, Zcb, Zcmp | Zca, Zcb, Zcmp | Zca, Zcb, Zcmp |
| switched off or left out | | atomics, CHERIoT mode | |
| privilege modes | machine, user | machine, user | machine, user |
| **Pipeline** | | | |
| instructions per cycle, at most | 1 | 2 | 2 |
| stages | 3, with the writeback stage | 5 | 3 fetch, 2 decode, 6 execute |
| ALUs | 1, and an adder for branch targets | 2, one per pipeline | 4: an early and a late one in each lane |
| multiply pipeline | 1 cycle | 2 cycles | 3 cycles |
| **Branch prediction** | none | | |
| direction | | 32 two-bit counters | GShare: 4 KiB of two-bit counters, 12 bits of history |
| target | | worked out from the instruction | branch target buffer, 512 entries |
| returns | | current value of `ra` | return stack, 4 deep |
| other | | keeps the instructions after a branch predicted taken, in case it isn't | |
| **Memory** | | | |
| instruction cache | 4 KiB, 2 ways | 4 KiB, 2 ways (our `kudu_icache`, after Ibex's) | 4 KiB, 2 ways |
| its lines | 8 bytes, 256 sets | 8 bytes, 256 sets | 32 bytes, 64 sets; reads the next line ahead |
| its replacement | invalid way, then round robin | invalid way, then round robin | pseudo-LRU |
| data cache | none, not an option | none: Kudu's own is switched off | none: left out of the netlist (`--with-lsu-l1` adds one) |
| misaligned loads and stores | done, in two accesses if needed | done, in two accesses if needed | an exception |
| start of a load | | early loads don't apply to our addresses | one stage after the address |
| **Protection, interrupts, debug** | | | |
| PMP | 16 entries, 4 bytes and up, Smepmp | as Ibex: its registers and rules | 16 entries, 4 bytes and up, Smepmp |
| PMP after reset | only the ROM's first 2 KiB and the peripherals | as Ibex | as Ibex |
| interrupts | vectored only | direct only | direct or vectored |
| non-maskable interrupt | yes | no | no |
| debug through `rv_dm` | 4 hardware breakpoints | 2 hardware breakpoints | 4 hardware breakpoints |
| crash dump for `rstmgr` | yes | yes | yes |
| performance counters, besides cycles and instructions | 2 | none | 2 |
| counters in user mode | no | no | if `mcounteren` allows it |
| lockstep, cache ECC and scrambling | off | don't exist | don't exist |

Software is compiled for RV32IMC with Zba, Zbb, Zbc and Zbs, as Pavona's toolchain sets it, and so is CoreMark.
Zcb, Zcmp, Zbkb and Zbkx are used only by code that asks for them, such as the cores' own tests.

All three are in order, and reach memory over 32-bit TL-UL buses, one for instructions and one for data.
The late ALUs of VexiiRiscv are two stages after the early ones: an instruction that needs a load's result can use them instead of waiting.
On the Genesys 2 only earlier versions of `wren` have run, before flash ran on the IO clock.
[Kudu](hw/ip/rv_core_kudu/doc/notes.md) and [VexiiRiscv](hw/ip/rv_core_vexii/README.md) have notes on what differs from Ibex.

Which clock each block is on:

| block | clock of its registers | Genesys 2 | Nexys Video |
|---|---|---|---|
| core, main crossbar, SRAM, ROM, `rv_plic`, `rv_dm` | main | 50 MHz | 38.7, 46.2 or 50 MHz, as above |
| `usb_ehci` or `usb_ohci` (USB host), registers and memory access | main | 50 MHz | as the core |
| flash | IO | 50 MHz | 25 MHz |
| `usbdev` (USB device), with its packet buffer | USB | 48 MHz | 48 MHz |
| peripheral crossbar | IO / 4 | 12.5 MHz | 6.25 MHz |
| UARTs, `spi_device`, `i2c0`, GPIO, timers, `pwm_aon`, chip management (`pwrmgr`, `rstmgr`, `clkmgr`, `pinmux`) | IO / 4 | 12.5 MHz | 6.25 MHz |
| `spi_host0` | IO | 50 MHz | 25 MHz |
| `spi_host1` | IO / 2 | 25 MHz | 12.5 MHz |

The main crossbar reaches flash, `usbdev` and the peripheral crossbar through asynchronous FIFOs.
`spi_host0` and `spi_host1` cross again from the peripheral crossbar to their own clocks, so the core still reaches them through IO / 4.
The USB side of `usb_ehci` is on a 60 MHz clock from the chip level's clock generator.
That of `usb_ohci` is on the 60 MHz clock of the TUSB1210 on the Genesys 2, and on 48 MHz on the Nexys Video.
The diagrams here show `usb_ohci`, with its two ports.

The clocks are set in `util/wren_boards.py`.
On the Genesys 2 the main clocks are expected to go up, once they can be tested on a board: its FPGA is faster than the Nexys Video's.

### Measurements

Whole chips on the Nexys Video (`util/test-nexysvideo.sh -m`).
CoreMark and `perf_test` are compiled with `-O3`, and `usbdev`'s streaming test for size, as Pavona's tests are.
CoreMark validated every run.

| | `wren` | `cactuswren` | `giantwren` |
|---|---|---|---|
| main clock | 38.7 MHz | 46.2 MHz | 50 MHz |
| CoreMark | 99.2 | 144.5 | 161.3 |
| CoreMark/MHz | 2.56 | 3.13 | 3.23 |
| `usbdev` streaming, both directions together | 528 kB/s | 654 kB/s | 722 kB/s |
| LUTs, whole chip | 65,616 (49%) | 74,720 (56%) | 67,953 (51%) |
| block RAM tiles, whole chip | 125.5 (34%) | 125.5 (34%) | 132.5 (36%) |
| DSP blocks, whole chip | 6 (1%) | 0 | 4 (1%) |
| LUTs, core, cache and wrapper | 11,915 | 20,817 | 14,063 |
| registers, core, cache and wrapper | 2,811 | 7,386 | 6,587 |
| block RAM tiles, core, cache and wrapper | 3 | 3 | 10 |
| DSP blocks, core, cache and wrapper | 6 | 0 | 4 |

- The sizes are from one Vivado 2026.2 build of each top, on 2026-12-30.
  They change with every build and with the design, so read them as a direction.
  The wrapper (`rv_core_*`) connects the core to the crossbar and to `rv_dm`, so these rows have all that differs between the tops.
- The Genesys 2 hasn't been measured.
  CoreMark follows the main clock, so it should score higher there on `wren` and `cactuswren`, whose clocks are higher.
- `usbdev`'s streaming is `usbdev_stream_test`: 1 MiB each way over 11 bulk streams, with packets of random size, and the core makes and checks every byte.
  The figures are the mean of three runs.
  The software is the limit, not the USB: the host asks 79,000 (`giantwren`) to 126,000 (`wren`) times per run for a packet that isn't ready yet.
- Where the linker puts the code changes the streaming speed too.
  A version of the test that also reads `usbdev`'s error counters, moved by 0 to 16 bytes, gave 519 to 531 kB/s on `wren` (Ibex), 622 to 636 kB/s on `cactuswren` and 650 to 705 kB/s on `giantwren`.
  That is a range of 2.3%, 2.3% and 8.4%, while repeats of one program agree within 0.3%.
  So a smaller difference between two builds says nothing by itself.
- The LUTs include the PMP.
  Kudu's multiplier is built from LUTs.
  VexiiRiscv's block RAM is also for the branch prediction and the registers.
- The clocks have little to spare: 0.58 ns on `wren`, 0.33 ns on `cactuswren` and 0.36 ns on `giantwren`.
  A change to the design can still make a build miss its clock.
  The next lower ones are 37.5, 44.4 and 48 MHz.
- About 80% of the longest path's delay is routing.
  On `wren` it runs from the SRAM and its scrambling to the core's registers, and on `cactuswren` and `giantwren` from the crossbar to the SRAM's controller.
- So the Nexys Video builds use more of Vivado's effort (`hw/wren/util/vivado_effort.tcl`), with a step after routing that repairs paths that are too long.
  `giantwren` has needed it: in an earlier build its router missed the clock by 0.7 ns.
  `cactuswren` has a placement setting of its own: with the other tops' setting it has missed its clock by 0.5 ns.
- Vivado stops improving the timing once it is met, so these builds place and route for a main clock period that is 0.3 ns shorter.
  The last repair and the timing check use the real clock.
  Without this margin `giantwren` had only 0.03 ns to spare.

Core cycles for some of `perf_test`'s kernels.
They are from the same builds:

| kernel | `wren` | `cactuswren` | `giantwren` |
|---|---|---|---|
| independent ALU instructions, 32768 | 33,531 or 34,732 | 16,994 | 17,012 |
| multiplications that depend on each other, 8192 | 8,972 | 16,393 | 24,663 |
| SRAM loads that don't depend on each other, 4096 | 9,742 | 8,204 | 9,273 |
| SRAM loads that depend on each other, 4096 | 12,812 | 16,393 | 16,432 |
| flash loads in sequence, 4096 | 43,005 | 49,164 | 29,117 |
| code that is never in the cache, 8192 instructions | 19,388 | 21,333 | 24,977 |

On `wren` the first row changes between those two figures from run to run, with the same bitstream.
On `cactuswren` it was the same in four runs, but earlier builds also gave about 20,650.
Kudu and VexiiRiscv gain from issuing two instructions at a time but suffer from the 2 and 3 cycle multiplier.
Ibex needs fewer cycles where each step waits for a multiplication or an SRAM load.
Flash runs on the IO clock, so the last two rows also depend on the ratio of the clocks.

### Using them

What this file says about Wren holds for all three, with `top_cactuswren` or `top_giantwren` for `top_wren`:
```sh
../pavona/.bin/bazelisk test --config=kudu @pavona_pavona//sw/device/examples/hello_world:hello_world_sim_verilator
../pavona/.bin/bazelisk build --config=kudu //hw/top_cactuswren/bitstream:fpga_nexysvideo
```
`cactuswren` and `giantwren` need Pavona's test ROM and test framework to run on another core than Ibex, which is what the branch `for-wren` adds.

## Genesys 2 setup

![Block diagram of Wren on the Genesys 2, with the board's parts and the Pmods](doc/wren-genesys2.svg)

Lines that meet at a dot are a choice: a solid line is the default build, a dashed one needs another build.
- **Works with a change to `util/wren_boards.py`:** usbdev on the TUSB1210 (see "USB: two PHYs").
- **Only planned, not in this repository:** the USB host on a PMOD-USBHOST in JA, the PmodHYGRO in JD, and usbdev on the USB PHY PMOD.
- **Not tried on this board yet:** the USB-C PMOD, which uses the same pins as the Dual USB PMOD, and the JTAG adapter on JD.

Board tests use the FT2232H on the board's USB PROG port (JTAG for the bitstream; SPI, reset and straps for bootstrap) and two FT232R UARTs: the board's USB UART port (the console, uart0) and a [PmodUSBUART](https://digilent.com/reference/pmod/pmodusbuart/start) on Pmod JC (uart1, the `dut` UART of the UART tests).
The two FT232Rs report the same USB strings and their `/dev/ttyUSBn` numbers follow enumeration order, so `hw/wren/sw/ftdi_genesys2.json5` opens them as `/dev/genesys2-console` and `/dev/genesys2-dut`.
Once per board and host, give them those names with a udev rule keyed by their serial numbers:
```sh
udevadm info -q property -n /dev/ttyUSB0 | grep SERIAL_SHORT    # for each FT232R's ttyUSBn
sudo tee /etc/udev/rules.d/99-genesys2.rules <<'EOF'
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="<board UART serial>", SYMLINK+="genesys2-console"
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", ATTRS{idProduct}=="6001", ATTRS{serial}=="<PmodUSBUART serial>", SYMLINK+="genesys2-dut"
EOF
sudo udevadm control --reload-rules && sudo udevadm trigger --subsystem-match=tty
```
The rule is needed even without the PmodUSBUART (the console is always opened by name).
The user running the tests needs access to the FTDI devices (on Ubuntu, the `plugdev` group).

### USB host: EHCI or OHCI

`USB_HOST` in `util/wren_boards.py` selects the USB host's controller for all the tops.
After a change, run `util/regen.sh` and build a new bitstream.
For one build, `WREN_USB_HOST=usb_ohci util/regen.sh` does the same without a change to the file.

| | `usb_ehci` (the default) | `usb_ohci` |
|---|---|---|
| ports | 1 | 2 |
| Nexys Video | port 0 on the PMOD-USBHOST's upper USB-A | both on the PMOD-USBHOST |
| Genesys 2 | no pins yet | port 0 on the TUSB1210 |
| LUTs on the Nexys Video, with its PHY logic | about 5,600 | about 2,100 |

Both run at full and low speed here: no board has a high-speed PHY connected to `usb_ehci`.
Only the tests of the selected controller are built.

### USB: two PHYs

The board has one USB PHY for the FPGA, a TI TUSB1210, which Wren uses in its 6-pin serial mode (`hw/vendor/usb_ulpi_fs_serial/rtl/usb_ulpi_fs_serial.sv`).
Either the USB host or usbdev can have it, but the host only as `usb_ohci`: `usb_ehci` isn't connected to it yet.
The Dual USB PMOD on Pmod JB 7-10 is a second PHY for usbdev.
`BOARDS` in `util/wren_boards.py` says who uses what.

In both cases usbdev is on the Pmod (`"usbdev": ["pmod"]`).

**With `usb_ehci`**, nothing uses the TUSB1210, and the USB host has no connector.
`USB_PHY_SEL` has no effect.

**With `usb_ohci`, the USB host has the TUSB1210** (`["tusb1210", None]` in `usb_host`).
The host's port 0 is the USB-A connector J7A; J6 stays empty.
Jumpers JP1 and JP2 are closed (host role, VBUS drive).
`USB_PHY_SEL` has no effect.

**With usbdev on the TUSB1210** (`"usbdev": ["pmod", "tusb1210"]`, and with `usb_ohci` also `[None, None]` in `usb_host`, then `util/regen.sh` and a new bitstream), usbdev can use either PHY.
`USB_PHY_SEL` (the FT2232H's ADBUS6) chooses at reset:
- **low** (the default; the FPGA pulls it down): the Pmod;
- **high**: the TUSB1210, on the USB OTG connector J6.
  Jumpers JP1 and JP2 are open (device role, no VBUS drive).
  A micro-USB cable goes from J6 to the host, and J7A stays empty.

Change the jumpers and cables before loading a bitstream with the other choice.

In such a build, tests use the Pmod unless they add the second transport configuration.
It sets the pin high before bootstrap, whose reset latches it:
```sh
../pavona/.bin/bazelisk test <test> --test_arg=--conf=hw/wren/sw/ftdi_genesys2_tusb1210.json5 \
    --//hw/wren/sw:usbdev_diff_rcvr
```
The flag tells the test software that the PHY has a differential receiver (the TUSB1210's RX_RCV; the Pmod has none, so leave it off there).
It rebuilds the test software, not the bitstream.
By hand: `opentitantool ... gpio write USB_PHY_SEL true`, then reset the chip.

Switch SW6 on at reset shows the TUSB1210 bridge on LED0-7 instead of GPIO 0-7: LED7 blinks while the PHY's 60 MHz clock runs, LED6 set up, LED5 VBUS, LED4 D+ pull-up, LED3 serial mode, LED2-0 the link state (0 PHY reset, 1 setup, 2 status read, 3 synchronous, 4 entering serial mode, 5 serial mode, 6 leaving it, 7 error).
Leave it off for tests: some drive the LEDs.

## Nexys Video setup

![Block diagram of Wren on the Nexys Video, with the board's parts and the Pmods](doc/wren-nexysvideo.svg)

The dashed line is usbdev on the USB PHY PMOD, which works but needs a patch and a bitstream of its own (see JB below).

Wren also builds for the Digilent Nexys Video (Artix-7 XC7A200T; `nexysvideo` target, `hw/wren/data/pins_nexysvideo.xdc`), with the same pads and GPIOs as on the Genesys 2, but slower clocks, because the Artix-7 is slower: IO (with flash) at 25 MHz, and main at 38.7 MHz (`wren`), 46.2 MHz (`cactuswren`) or 50 MHz (`giantwren`):
```sh
../pavona/.bin/bazelisk build //hw/top_wren/bitstream:fpga_nexysvideo    # needs Vivado
../pavona/.bin/bazelisk test @pavona_pavona//sw/device/examples/hello_world:hello_world_fpga_nexysvideo_test_rom
```
Its FT2232H is wired as the Genesys 2's (interface `ftdi_nexysvideo`, Wren's pins in `hw/wren/sw/ftdi_nexysvideo.json5`); the board's USB UART is the console.
The board has no USB PHY for the FPGA, so usbdev is on a Pmod only (no `USB_PHY_SEL`, no LED debug view) and the USB host drives its ports from the FPGA's own pins, on a USB-A Pmod.
The Pmods:
- JA: JTAG adapter wires on 1-4 (TCK, TMS, TDI, TRST_N) and 7 (TDO), and the [PmodHYGRO](https://digilent.com/reference/pmod/pmodhygro/start) in the bottom row (i2c0 on 9-10);
- JB: usbdev's Pmod, on 7-10.
  The usbdev tests pass with the Dual USB PMOD and with a USB-C PMOD, connected through a SuzyQable.
  With the patch on the branch [`wren-nexys-usb-phy-pmod`](https://github.com/mdhayter/wren/tree/wren-nexys-usb-phy-pmod) they also pass with the USB PHY PMOD (TUSB1106), which uses all eight signals and needs a bitstream of its own;
- JC: a [PMOD-USBHOST](https://github.com/wuxx/icesugar/blob/master/schematic/pmod-usbhost-v1.0.pdf) (two USB-A ports, VBUS from a boost on the module), the USB host's port 0 on its upper USB-A (D+ on JC2, D- on JC8) and port 1, which only `usb_ohci` has, on its lower (D+ on JC1, D- on JC7).
  Its boost gives about 300 mA for both ports together: no hub that draws its power from VBUS, no 500 mA device;
- JXADC: the PmodUSBUART in the top row, its JP1 on LCL (uart1, the `dut` UART); GPIO 21 on 7.

JXADC, the switches and the buttons are on the board's VADJ supply, which Wren's chip level sets to 3.3 V: it turns VADJ off, changes it and turns it on again, holding the chip in reset until it has settled (about 30 ms after configuration).
Under any other bitstream, and before configuration, VADJ is 1.2 V.
On a new setup, check that JXADC pin 6 reads 3.3 V under Wren's bitstream before plugging in the PmodUSBUART; with JP1 on SYS, the module would drive its own 3.3 V onto that pin, the VADJ rail.
As on the Genesys 2, give the two FT232Rs names with a udev rule (`/dev/nexysvideo-console` and `/dev/nexysvideo-dut`, a file such as `/etc/udev/rules.d/99-nexysvideo.rules`).
Only one Digilent FT2232H board may be attached at a time.

With the board set up, `util/test-nexysvideo.sh` runs all of a top's board tests:
```sh
util/test-nexysvideo.sh wren             # build the bitstream (15 minutes or more) and test (2 minutes)
util/test-nexysvideo.sh -m cactuswren    # and measure: CoreMark, perf_test and USB streaming
```
First comes `//hw/wren/sw/tests:oled_test`, which draws on the board's OLED through `spi_host1`: a wren, the top's name, its core, the test's name, and the core's clock in MHz as measured.
The display can't be read back, so look at it, or compare with the picture that the test prints on the console (`#` for a lit pixel).
It also builds for the Genesys 2, which has the same display, but hasn't been run there.

From then on the display shows the name of each test that runs.
- `hw/wren/rtl/pin_keeper.sv`, on both boards, keeps the display's supplies on over a reset of the chip, until a program turns them off or the bitstream is loaded again.
  `hw/wren/dv/run.sh` tests it.
- `hw/wren/fpga_env.bzl` adds a picture to each program's file, after the 64 KiB of the flash: the top, its core and clock, and the program's name.
  The program itself doesn't change, and loading takes a few hundredths of a second more.
- The test ROM sends that picture to the display if the display is on (`hw/wren/sw/rom_display.c`).

After the tests the script leaves the demo below running, which turns the display off after 10 minutes.

`//hw/wren/sw/tests:oled_demo_fpga_nexysvideo_test_rom` is a demo that keeps running after its PASS, until the next reset.
It shows the same picture with the time since the start, and every minute the wren hops to the other side.
With a PmodHYGRO on the board it also shows the temperature.
That is the temperature at the Pmod, which can be a few degrees above the room's, probably from the board's heat.
After 10 minutes the display goes off; any of the five push buttons turns it on again.
While the display is on, a button makes the wren hop across.

The USB host's tests need:
- with `usb_ohci`, a flash drive directly on port 0, and on port 1 a hub with a flash drive and a low-speed keyboard;
- with `usb_ehci`, that hub on its port, or with `-d` a flash drive directly on it, for `usb_ehci_tinyusb_enum_test`.

`util/coremark-sim.sh` runs CoreMark in Verilator.

`util/test-nexysvideo.sh` leaves out `usb_ehci_tinyusb_keyboard_emu_test` and `usb_ohci_tinyusb_keyboard_emu_test` (in `//hw/wren/sw/tests`), which need a [digikbd](https://github.com/mdhayter/digikbd) on a port or behind the hub.
That is a small device that types when the host asks it to with the keyboard LEDs.
The test checks the text.

## JTAG debug through rv_dm

rv_dm's JTAG pads are on the Genesys 2's Pmod JD and the Nexys Video's Pmod JA, at the same pin positions: 1 TCK, 2 TMS, 3 TDI, 4 TRST_N, 5 ground, 7 TDO (6 is the Pmod's 3.3 V: leave it unconnected).
The test environments name a bare FT232H module as the adapter (`hw/wren/util/openocd/ft232h.cfg`): AD0 TCK, AD1 TDI, AD2 TDO, AD3 TMS, AD4 TRST_N, at 1 MHz (the Nexys Video's JA has 200 ohm series resistors).
Wren's chip level ties the TAP strap to rv_dm, so the adapter needs no strap or reset wires.
For a session by hand, with the bitstream loaded (any test loads it):
```sh
../pavona/.bin/bazelisk build @pavona_pavona//third_party/openocd:openocd_bin
"$(../pavona/.bin/bazelisk info bazel-bin)"/external/pavona_pavona+/third_party/openocd/build_openocd/bin/openocd \
    -f hw/wren/util/openocd/ft232h.cfg -f hw/wren/util/openocd/lowrisc-wren.cfg
gdb-multiarch <elf> -ex 'target extended-remote :3333'    # in another shell
```
After `monitor reset halt`, GDB shows the registers from before the reset until `maintenance flush register-cache`.
With more than one FT232H attached, add `-c "adapter serial <serial>"` before the target file.

`//hw/wren/sw/tests:rv_dm_debug_test` tests all this without GDB, and `util/test-nexysvideo.sh` runs it.

## Sources and generated files

Committed (the sources):
- `hw/wren/`, what the Wren tops share:
  - `top/`: templates of the top's own files, in the layout of the top's directory: its description and crossbars (`data/`), `BUILD` files, `defs.bzl`, `.core` files, the PMP's reset values, lint waivers and the Verilator testbench.
    The core's block is in `data/<core>.hjson.inc`;
  - `templates/`: the chip level (`chiplevel.sv.tpl`) and the top level;
  - `data/*.xdc`, `rtl/`, `util/`: the boards' pins and clocks, the clock generator, Vivado hooks and OpenOCD configurations, with the `.core` files that give them to FuseSoC;
  - `sw/`: device libraries, test pinout, the boards' FTDI pins, the test ROM's part for the OLED, and the tests of Wren's own blocks;
  - `fpga_env.bzl`: the boards' test environments, from Pavona's;
- `hw/ip/`: Wren's own blocks: the USB host, the core blocks of Kudu and VexiiRiscv, tests of Ibex, and Kudu's instruction cache; `core_dv/` has the test programs that all three cores run, and `core_dv/sail/` compares the cores with the official RISC-V model on them and on random programs.
  After a change to a core, `core_dv/check.sh` runs all of these tests;
- `hw/top_wren/`, `hw/top_cactuswren/` and `hw/top_giantwren/`: what only one top has: its seed or Kudu's ROM test, and links to shared files that its cores and topgen look for there;
- `hw/vendor/`: other projects' hardware; `util/gen-vexiiriscv.sh` makes VexiiRiscv's netlist there;
- `util/wren_boards.py`: the tops with their cores, and the boards with their clocks and USB connections.
  The chip level and the software both take their clocks from it;
- `util/regen.sh`, `util/render-top.py` and `util/fix-labels.py`;
- `util/verilator-assert/`: turns Pavona's assertions on in the block tests (`hw/ip/*/dv/run.sh`);
- `sw/device/lib/dif/`: the DIFs of Wren's own blocks, with unit tests that run on the host: `bazelisk test //sw/device/lib/dif:all`, with `--config=kudu` for `rv_core_kudu`'s;
- `util/test-nexysvideo.sh` and `util/coremark-sim.sh`: board tests and measurements;
- `util/draw-diagrams.py`: draws the diagrams of this README, `doc/*.svg`.
  Run it after a change to a block, a clock or a pin that they show; it doesn't read them from the tops.

After a change to any of these except software and the diagrams, run `util/regen.sh`: Bazel builds from its output.

Not committed (listed in `.gitignore`), because `util/regen.sh` generates them from the sources:
- in each `hw/top_<name>/`:
  - the files from the templates in `hw/wren/top` (by render-top.py; each names its template);
  - `ip_autogen/` (by ipgen) and `ip/xbar_*/` (by tlgen);
  - every `autogen/` directory (by topgen and the top generators): RTL, DV, software, Bazel, the complete configuration and host description;
  - `doc/memory_map.md` (by gen_top_docs);
- in `hw/ip/*/rtl/`: the register files of Wren's own IP blocks, `*_reg_*.sv` (by regtool).

Symlinks into `../pavona`, for files Wren shares unchanged with Egret: the AST and sensor_ctrl IP descriptions and RTL (`hw/wren/ip/ast`, `hw/top_wren/ip/sensor_ctrl`), `hw/wren/templates/toplevel.sv.tpl`, some Vivado hooks and lint files, and `third_party/*/patches` (below).

## Where build output goes

| what | made by | where |
|---|---|---|
| Generated sources (above) | `util/regen.sh`, run by hand | in this tree, under `hw/top_wren/` and `hw/ip/` (git ignored) |
| Everything Bazel builds | `bazelisk build`/`test` here | this repository's own Bazel output base, reached through the `bazel-bin`, `bazel-out` and `bazel-testlogs` links here; not the Pavona checkout's |
| Wren's own targets (device software, the bitstream) | Bazel | `bazel-bin/hw/wren/sw/...`, `bazel-bin/hw/top_wren/...`; the bitstream's Vivado run in `bazel-bin/hw/top_wren/bitstream/build.fpga_genesys2/` |
| Pavona's targets built for Wren (the test ROM, tests, hello_world) | Bazel | `bazel-bin/external/pavona_pavona+/...`, still in this output base |
| The Verilator model | Bazel (FuseSoC), as a tool | `bazel-out/k8-opt-exec-*/bin/external/pavona_pavona+/hw/build.verilator_real/` |
| Host tools (opentitantool and the other tools the tests run) | Bazel, for the host | `bazel-out/k8-*/bin/external/pavona_pavona+/sw/host/...` |
| Downloaded repositories | Bazel | shared with the Pavona checkout (`--repo_contents_cache` in Pavona's `.bazelrc`) |

The Pavona checkout's own `bazel-*` links point at a different output base.
Nothing built here goes into the Pavona checkout, and `util/regen.sh` doesn't write there either.

**Host tools are built twice.**
Pavona's host tools don't depend on the top: they take it at run time with `--top`.
But a build here compiles them again under `external/pavona_pavona+/`, in this repository's output base, rather than reusing the Pavona checkout's.
The cost is small, measured on a 16-core host, building opentitantool and a Rust test harness (`usb_harness`) from an empty output base with the remote cache off:
- about a minute in all: 742 actions, about 60 s wall time;
- 649 of the actions are third-party crates (about 220 s of summed run time).
  They are built once per output base, so only again after a clean or on a new machine;
- 93 are Pavona's own host code (about 55 s summed).
  These are rebuilt here after a Pavona change that touches them, as they are in the checkout.

Sharing a Bazel disk cache with the checkout (`--disk_cache`) saves nothing today: 0 hits.
Each C and Rust action takes the LLVM toolchain as an input.
That toolchain's repository has a different name depending on which module is the root (`+pavona_llvm+llvm_toolchain` in Pavona, `pavona_pavona++pavona_llvm+llvm_toolchain` here), so every action key differs.
Pavona's own code could not hit in any case, since its paths differ.
Using the checkout's built tools instead, through a toolchain registered here, would avoid only opentitantool's part of the 93 actions.
Tests with their own Rust harness still build opentitanlib, and builds here would then depend on the checkout's build being present and up to date.
Neither is worth doing for now.

## Making your own out-of-tree top

1. **Module.**
   Copy `MODULE.bazel`, `.bazelrc` (set your top as `hw/top:top`), `.bazelversion`, `BUILD.bazel` and `third_party/`.
   `MODULE.bazel` repeats what Bazel takes only from the root module, so keep it in step with `../pavona/MODULE.bazel`: Pavona's `single_version_override`s (their patches must be in the root repository, hence the `third_party/*/patches` symlinks), Python 3.12 as the default, the whole `rust` extension block, and direct deps on the repositories that `.bazelrc` flags or your BUILD files name (`rules_rust`, `rules_fuzzing`, `platforms`, `rules_pkg`).
2. **Register the top** at the end of `MODULE.bazel`: `top.register(bazel_file = "//hw/top_<name>:defs.bzl", top_var = "<NAME>")` on Pavona's `top` extension.
3. **Start the top** from the in-tree top closest to yours (Wren started from Egret): copy `hw/top_<that>/` without its generated files, rename, and edit `data/top_<name>.hjson`.
   Symlink, rather than copy, files you keep unchanged.
4. **Generate.**
   Copy `util/regen.sh` and `util/fix-labels.py`.
   In `regen.sh`, put in your top's name, your own IPs and your crossbars.
   Here the names come from `util/wren_boards.py`, and `util/render-top.py` writes the files that several tops share: one top needs neither.
   `regen.sh` runs the `%_gen` steps of Pavona's `hw/Makefile` with the top directory here.
   `fix-labels.py` then makes the generated labels work from this repository: Pavona's as `@pavona_pavona//...`, and yours in `.bzl` strings as `str(Label("//hw/top_<name>/..."))`, since Pavona's rules resolve those strings in Pavona.
   Labels inside argument strings (`$(rootpath ...)`) are fixed by hand in the BUILD files.
5. **Top attributes** in `defs.bzl` (`pavona_top()`), as in Wren's: `instances`, `test_pinout`, `test_envs`, `test_rom_envs`, `top_cores` (a core file in the top's directory, so FuseSoC searches it), `ottf_no_nv_storage` for a small flash, and `bitstream_splice` to splice ROM and OTP images into a bitstream.
6. **Board.**
   Board-specific device libraries stay with the top (`sw/arch/`); Pavona has the exec env rule and device type for the board.
   The bitstream's `fusesoc_build` lists `@pavona_pavona//hw:cores` and your top's `cores`.
   Keep the top's `rtl_files` to what FuseSoC and Verilator read (cores, RTL, lint waivers, Vivado hooks, data), not `glob(["**"])`: with BUILD files, `defs.bzl` or documentation in it, every edit to those resynthesizes.
7. **Ignore the generated files** as `.gitignore` does here, then check that a fresh clone regenerates exactly the files you had: `git clone`, `util/regen.sh`, `diff -r`.

## Licence

Apache 2.0, as Pavona; see `LICENSE`.
