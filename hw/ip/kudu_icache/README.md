# kudu_icache

Used in `rv_core_kudu`.
Instruction cache for Kudu's 64-bit fetch port, on a 32-bit bus. 4 KiB, 2 ways, 64-bit lines, single-port RAMs.

```sh
dv/run.sh      # lint and all tests; about 20 s
fpga/run.sh    # Vivado, core only; about 8 minutes
```

The scripts say what they need.
Both take their file lists from `dv/kudu_icache_tb.core`, so they build the vendored Kudu and Pavona's RAMs, as a top does.

## Design
- **To the core it is memory:** one response per grant, in order, a hit in the next cycle.
  Prefetching and branch prediction stay in Kudu.
- **To the bus** it is a 32-bit read-only host with Kudu's request/grant/valid protocol, which is also what `tlul_adapter_host` takes.
  Responses must come back in order.
- **From Ibex's cache** it keeps the organisation, the way choice and the tag-walk invalidation.
  The RTL is newly written.
  Ibex's prefetcher and 32-bit output are left out: they would limit Kudu to one instruction per cycle.
- **Misses** queue: up to 4 fetches in flight and `MaxBusReqs` words on the bus.
  Later hits wait behind an earlier miss, because responses are in order.
- **Invalidate:** a fetch granted in the cycle of `inval_i` or later never sees old code.
  The walk takes 256 cycles, and fetches during it go to the bus.
  Lines being read at the time are delivered but not stored.
- **Never cached:** the `Uncached*` address range, and lines with a bus error.
- **Errors:** for each 32-bit word, so the core can still run a good one next to it.
  In `rv_dm`'s memory the word at `0x300` is the jump to each debug command, and reading the next one is an error.
- **Denied words:** in the cycle after a grant the core can say, for each word, that it may not have it (`core_deny_i`, for the PMP).
  The cache doesn't read that word from the bus, and answers with an error.
- **`enable_i` low** gives a plain 64-to-32-bit adapter.
- **Kudu patch** (`hw/vendor/patches/microsoft_kudu/`): `fencei_o`, one cycle long, in the same cycle as Kudu's own refetch.

## Files
| file | what |
|---|---|
| `rtl/kudu_icache.sv` | the cache, on Pavona's `prim_ram_1p` |
| `kudu_icache.core` | FuseSoC core, with a lint target |
| `dv/tb_icache.cc` | random test of the cache alone |
| `dv/kudu_sys.sv`, `dv/tb_sys.cc` | Kudu, the cache and memories |
| `dv/test_icache.S` | rewritten code, uncached region, fetch errors |
| `fpga/` | size and speed of the core and cache alone |

## Tests
Lint first (Verilator, all warnings), then:
1. **Random, cache alone**, 6 seeds of 1.5 million cycles.
   Memory contents change at every invalidation, so stale data shows.
   Random grants, latencies up to 700 cycles, bus errors in either word of a line (in the uncached range also in both), enable changes.
   Fails if any of these cases was never reached.
2. **Twelve deliberate bugs**, each of which test 1 must catch.
3. **Real Kudu core** running `test_icache.S` with ideal memory, the adapter and the cache, at several latencies and with random stalls.
   With the FENCE.I signal cut it must find stale code.
4. **CoreMark**, CRC-checked, with and without the cache at several memory latencies.

Not covered: formal proof, real TL-UL, debug through rv_dm, interrupts with the cache on, CHERIoT mode.

## Possible improvements
- A miss is answered one cycle after its last word arrives.
  Passing the word straight through would save that cycle.
- Two fetches of one line can both miss and fill both ways.
  This costs a little capacity and nothing else.
- No ECC or scrambling.
  Ibex's cache has both as options; Wren has them off.

## Size and speed
Kudu's core and this cache alone, Vivado 2026.2, placed and routed, one run each (`fpga/run.sh`):

| FPGA | LUTs | clock |
|---|---|---|
| xc7k325t-2 (Genesys 2) | 17,105 | 100 MHz |
| xc7a200t-1 (Nexys Video) | 17,512 | 55 MHz |

A whole chip is slower.
