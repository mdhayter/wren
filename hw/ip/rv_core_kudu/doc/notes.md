# Notes on Kudu in Wren

What differs from Ibex, for the hardware around the core and for software, and what was measured.
From reading the code of Kudu 0c3c82b, except the measurements.
The block itself is described in the [README](../README.md).

## Kudu in short
- 32-bit, in order, dual issue, 5 stages in the configuration used here.
- RV32IMC with Zba, Zbb, Zbc and Zbs, M and U modes. It can also have the A extension and CHERIoT, both off here.
- No PMP, no NMI, no output that says it sleeps, no crash dump.

## The core's signals, against `rv_core_ibex`
| Ibex | Kudu |
|---|---|
| 32-bit fetch port, cache inside the core | 64-bit fetch port; `kudu_icache` is between it and the bus |
| `fetch_enable_i` | none: it starts when reset is released. The block holds its first fetch back until pwrmgr enables the core |
| `boot_addr_i` | the same rule: the first fetch is at the boot address + 0x80 |
| `irq_nm_i` | none |
| `irq_software_i`, `irq_timer_i`, `irq_external_i` | the same. Each line must stay up until software acknowledges it |
| `core_sleep_o` | none. The core has a sleep state inside (`CSM_SLEEP` in `issuer.sv`) |
| `crash_dump_o`, `double_fault_seen_o`, alerts | none |
| `debug_req_i` | the same kind of debug module, with its addresses as parameters |
| address translation on both buses | none |

The data port takes one access at a time, and `data_rvalid_i` must not depend combinationally on `data_req_o`.

## Configuration
The block starts from Kudu's `KuduCfg1` and changes:

| field | value | why |
|---|---|---|
| `RV32A` | 0 | TL-UL has no atomic accesses |
| `DCacheEn` | 0 | the data cache doesn't see the USB host's DMA writes |
| `RALimitLo`, `RALimitHi` | from ROM to the end of flash | the range in which returns are predicted |

Kudu fetches ahead, so it reads past the end of ROM into the debug module's memory, and past SRAM and flash.
Bus errors on words that are never executed do no harm.
The debug module's memory is never cached: a debugger changes that code without a FENCE.I, and Kudu doesn't say when it is in debug mode.

## Software
- **Traps:** every interrupt and exception enters at the `mtvec` base. Ibex has a vector table.
- **`cpuctrl` (CSR 0x7C0)** has the same address as Ibex's and other bits.
  Code for Ibex that sets only bit 0, for the cache, would switch Kudu's branch prediction off.
  Leave it at its reset value.

  | bit | Ibex | Kudu |
  |---|---|---|
  | 0 | instruction cache | return prediction |
  | 1 | data-independent timing | fall-through buffer |
  | 2 | dummy instructions | branch prediction |
  | 3 | dummy instructions | data cache |
  | 4 | dummy instructions | constant-time fetch |
  | 5 | dummy instructions | data-independent timing |

- **The cache** is switched on by the block's `ICACHE_CTRL` register.
- **PMP:** access to its CSRs is an illegal instruction.
- **CRC32:** Ibex's `crc32.b` and `crc32.w` don't exist.
- **Performance counters:** Kudu's documentation says only the cycle counter works.

Pavona's branch `kudu-core` handles these in the test ROM and the test framework.
Other start-up code (ROM, ROM_EXT, FreeRTOS) hasn't been checked.

## Measurements
Whole chip on the Nexys Video, compiled with `-O3` (`util/test-nexysvideo.sh -m`). CoreMark validated both runs:

| | `cactuswren` (Kudu) | `wren` (Ibex) |
|---|---|---|
| main clock | 40 MHz | 35.3 MHz |
| CoreMark | 125.2 | 90.5 |
| CoreMark/MHz | 3.13 | 2.56 |
| LUTs, whole chip | 70,686 (53%) | 65,476 (49%) |
| LUTs, core and its cache | 17,102 | 10,728 |
| registers, core and its cache | 6,424 | 2,149 |
| block RAM tiles, whole chip | 125.5 (34%) | 125.5 (34%) |
| block RAM tiles, the cache | 3 | 3 |
| DSP blocks | 0 | 6 |

The sizes are from one Vivado 2026.2 build of each top on 2026-12-24.
They change with every build and with the design, so read them as a direction: Kudu gives 38% more CoreMark, 22% more per MHz, for about 6,400 more LUTs in the core.
Ibex's LUTs include its PMP, which Kudu doesn't have.
Kudu uses no DSP blocks: its multiplier is built from LUTs.

Core cycles for some of `perf_test`'s kernels, from the same runs:

| kernel | Kudu | Ibex |
|---|---|---|
| independent ALU instructions, 32768 | 17,001 | 34,666 |
| multiplications that depend on each other, 8192 | 16,417 | 8,972 |
| SRAM loads that don't depend on each other, 4096 | 8,204 | 9,742 |
| SRAM loads that depend on each other, 4096 | 16,393 | 12,812 |
| flash loads in sequence, 4096 | 40,975 | 39,725 |
| code that is never in the cache, 8192 instructions | 19,872 | 18,242 |

So Kudu gains from issuing two instructions at a time, and is slower than Ibex where each step waits for a multiplication or a load.

Core and cache alone, Vivado 2026.2, placed and routed, one run each (`kudu_icache/fpga/run.sh`):

| FPGA | LUTs | clock |
|---|---|---|
| xc7k325t-2 (Genesys 2) | 17,105 | 100 MHz |
| xc7a200t-1 (Nexys Video) | 17,512 | 55 MHz |

A whole chip is slower.
On the Nexys Video the longest path is outside the core: from the main crossbar into the SRAM controller, with 0.6 ns to spare at 40 MHz. 80% of its delay is routing.

## Sources
- [Kudu](https://github.com/microsoft/cheriot-kudu); `doc/integration/docs/` there is its integration guide.
- [cheriot-safe](https://github.com/microsoft/cheriot-safe), a system with Kudu for the Arty A7-100T.
