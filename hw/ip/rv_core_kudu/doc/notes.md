# Notes on Kudu in Wren

What differs from Ibex, for the hardware around the core and for software, from reading the code of Kudu 0c3c82b.
The measurements of all three tops are in the [main README](../../../../README.md#measurements).
The block itself is described in the [README](../README.md).

## Kudu in short
- 32-bit, in order, dual issue, 5 stages in the configuration used here.
- RV32IMC with Zba, Zbb, Zbc and Zbs; M and U modes.
  Our patches add Zcb, Zcmp, Zbkb and Zbkx.
  It can also have the A extension and CHERIoT, both off here.
- PMP with Smepmp: the registers are in Kudu, unused there until our patch, and the block has a checker with Ibex's rules (`kudu_pmp`).
- No NMI.

## The core's signals, against `rv_core_ibex`
| Ibex | Kudu |
|---|---|
| 32-bit fetch port, cache inside the core | 64-bit fetch port; `kudu_icache` is between it and the bus |
| `fetch_enable_i` | none: it starts when reset is released. The block holds its first fetch back until pwrmgr enables the core |
| `boot_addr_i` | the same rule: the first fetch is at the boot address + 0x80 |
| `irq_nm_i` | none |
| `irq_software_i`, `irq_timer_i`, `irq_external_i` | the same. Each line must stay up until software acknowledges it |
| `core_sleep_o` | the same name, added by our patch. It doesn't cover fetches that are still in flight; the block does |
| `crash_dump_o` | the values are outputs, added by our patch; the block makes the crash dump from them |
| `double_fault_seen_o` | none; the block makes it from our patch's outputs |
| alerts | none |
| `debug_req_i` | the same kind of debug module, with its addresses as parameters |
| address translation on both buses | none |

The data port takes one access at a time, and `data_rvalid_i` must not depend combinationally on `data_req_o`.

## Configuration
The block starts from Kudu's `KuduCfg1` and changes:

| field | value | why |
|---|---|---|
| `RV32A` | 0 | TL-UL has no atomic accesses |
| `RV32Zcb` | 1 | as Ibex |
| `RV32Zbk` | 1 | Zbkb and Zbkx, as Ibex |
| `RV32Zcmp` | 1 | as Ibex |
| `DCacheEn` | 0 | the data cache doesn't see the USB host's DMA writes |
| `RALimitLo`, `RALimitHi` | from ROM to the end of flash | the range in which returns are predicted |

Kudu fetches ahead, so it reads past the end of ROM into the debug module's memory, and past SRAM and flash.
Bus errors on words that are never executed do no harm.
The debug module's memory is never cached: a debugger changes that code without a FENCE.I.

## Software
- **Traps:** every interrupt and exception enters at the `mtvec` base.
  Ibex has a vector table.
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
- **PMP:** as Ibex's, also after a reset, when it allows only the ROM's first 2 KiB and the peripherals.
  Without the parameter `PMPEnable`, access to its CSRs is an illegal instruction.
- **CRC32:** Ibex's `crc32.b` and `crc32.w` don't exist.
  The branch below computes it with Zbc on every core, as OpenTitan does.
- **Performance counters:** `mcycle` and `minstret` work, and there are no others.
  Kudu's documentation says that only the cycle counter works.

Pavona's branch `for-wren` handles these in the test ROM and the test framework.
Other start-up code (ROM, ROM_EXT, FreeRTOS) hasn't been checked.

## Sources
- [Kudu](https://github.com/microsoft/cheriot-kudu); `doc/integration/docs/` there is its integration guide.
- [cheriot-safe](https://github.com/microsoft/cheriot-safe), a system with Kudu for the Arty A7-100T.
