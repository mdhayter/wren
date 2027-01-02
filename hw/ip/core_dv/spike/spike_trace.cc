// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Runs a program on Spike's model of one RV32 core, and writes what each
// instruction did, in the format of our cores' tracers
// (rv_core_vexii/dv/vexii_tracer.sv):
//   I <pc> <instruction> [x<register>=<data>]... [load <address>]...
//       [store <address> <bytes> <data>]...
//   T <pc> <instruction> <cause>    an exception
//   F <address>                     a fetch that failed
//   N <pending> <cause>             an interrupt; pending is mip then
//   D <cause>                       debug mode starts; the cause is dcsr's
// All addresses and data are in hex. Spike's own program can't be told to do
// something at a chosen instruction, and this one can. It has no devices, only
// memory, and the PMP is off after a reset, as in the comparison with Sail.
//
// A model can't know when a core takes an interrupt, so the core's trace says
// when and what was pending, and Spike does what has to happen then. If it
// takes none, because they aren't enabled, it goes on with the program. Debug
// requests are the same. Debug mode runs code, as the cores do.
//
// build.sh builds it. Options, all but the last five needed:
//   --isa=<string>        as for Spike
//   --pc=<address>        of the first instruction
//   --hartid=<n> --marchid=<n>
//   --misaligned-granule=<bytes>
//                         misaligned accesses are split at multiples of this
//   --mem=<base>:<size>   memory for program and data, any number of these
//   --load=<base>:<file>  what is in it, any number of these
//   --exit=<address>      a store there ends the program
//   --limit=<n>           the most instructions to run
//   --data=<base>:<size>  memory that can't be executed
//   --interrupts=<file>   lines with the number of instructions before an
//                         interrupt, and what is pending then (mip, in hex),
//                         or "debug" for a debug request
//   --debug-memory=<address>
//                         4 KiB that only debug mode can use, and always. It
//                         starts at 0x800 there, and after an exception goes on
//                         at 0x808
//   --ebreak-tval=0       mtval is 0 after an ebreak, not its address
//   --fiom=1              bit FIOM of menvcfg can be written

#include <bit>
#include <cinttypes>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "cfg.h"
#include "debug_rom_defines.h"
#include "mmu.h"
#include "processor.h"
#include "simif.h"

namespace {

[[noreturn]] void Fail(const std::string &what) {
  std::cerr << "ERROR: " << what << std::endl;
  std::exit(1);
}

uint32_t Number(const std::string &text) {
  size_t used = 0;
  unsigned long value = 0;
  try {
    value = std::stoul(text, &used, 0);
  } catch (const std::exception &) {
  }
  if (text.empty() || used != text.size() || value > UINT32_MAX) {
    Fail("not a 32-bit number: " + text);
  }
  return static_cast<uint32_t>(value);
}

struct Region {
  uint32_t base;
  bool executable;
  std::vector<char> bytes;
};

// The memory, as Spike's processor wants to see it.
class Memory : public simif_t {
 public:
  void Add(uint32_t base, uint32_t size, bool executable) {
    regions_.push_back({base, executable, std::vector<char>(size)});
  }

  // Returns null if it isn't all within one region.
  char *Find(reg_t addr, size_t len, bool execute) {
    uint32_t low = static_cast<uint32_t>(addr);
    for (Region &region : regions_) {
      uint32_t offset = low - region.base;
      if (low >= region.base && offset < region.bytes.size() &&
          len <= region.bytes.size() - offset &&
          (region.executable || !execute)) {
        return &region.bytes[offset];
      }
    }
    return nullptr;
  }

  // Spike keeps the result for a whole page, so memory that can't be executed
  // has to go through mmio_*.
  char *addr_to_mem(reg_t addr) override { return Find(addr, 1, true); }
  bool mmio_fetch(reg_t, size_t, uint8_t *) override { return false; }
  bool mmio_load(reg_t addr, size_t len, uint8_t *bytes) override {
    const char *from = Find(addr, len, false);
    if (from) {
      std::memcpy(bytes, from, len);
    }
    return from != nullptr;
  }
  bool mmio_store(reg_t addr, size_t len, const uint8_t *bytes) override {
    char *to = Find(addr, len, false);
    if (to) {
      std::memcpy(to, bytes, len);
    }
    return to != nullptr;
  }

  // The PMP doesn't apply there.
  bool is_debug_module_access(reg_t addr, size_t) override {
    return debug_memory &&
           static_cast<uint32_t>(addr) >> 12 == debug_memory >> 12;
  }

  void proc_reset(unsigned) override {}
  const cfg_t &get_cfg() const override { return cfg; }
  const std::map<size_t, processor_t *> &get_harts() const override {
    return harts;
  }
  const char *get_symbol(uint64_t) override { return nullptr; }

  cfg_t cfg;
  std::map<size_t, processor_t *> harts;
  uint32_t debug_memory = 0;  // 0 if there is none

 private:
  std::vector<Region> regions_;
};

// What the core took after so many instructions
struct Event {
  uint32_t count;
  bool debug;
  uint32_t pending;  // mip, for an interrupt
};

struct Options {
  std::string isa;
  uint32_t pc = 0, hartid = 0, marchid = 0, exit_addr = 0, limit = 0;
  uint32_t misaligned_granule = 0;
  bool ebreak_tval = true, fiom = false;
  std::vector<Event> interrupts;
};

std::vector<Event> ReadInterrupts(const std::string &name) {
  std::ifstream file(name);
  std::vector<Event> interrupts;
  uint32_t count;
  std::string what;
  while (file >> count >> what) {
    bool debug = what == "debug";
    interrupts.push_back({count, debug, debug ? 0 : Number("0x" + what)});
  }
  if (!file.eof()) {
    Fail("can't read " + name);
  }
  return interrupts;
}

void LoadFile(Memory &memory, uint32_t base, const std::string &name) {
  std::unique_ptr<FILE, int (*)(FILE *)> file(std::fopen(name.c_str(), "rb"),
                                              std::fclose);
  if (!file) {
    Fail("can't open " + name);
  }
  int byte;
  for (uint32_t addr = base; (byte = std::fgetc(file.get())) != EOF; addr++) {
    char *to = memory.Find(addr, 1, false);
    if (!to) {
      Fail(name + " doesn't fit in the memory");
    }
    *to = static_cast<char>(byte);
  }
  if (std::ferror(file.get())) {
    Fail("can't read " + name);
  }
}

Options Parse(int argc, char **argv, Memory &memory) {
  Options options;
  std::map<std::string, bool> seen;
  std::vector<std::pair<uint32_t, std::string>> files;
  for (int i = 1; i < argc; i++) {
    std::string arg = argv[i];
    size_t equals = arg.find('=');
    if (equals == std::string::npos) {
      Fail("unknown argument: " + arg);
    }
    std::string name = arg.substr(0, equals), text = arg.substr(equals + 1);
    seen[name] = true;
    if (name == "--isa") {
      options.isa = text;
    } else if (name == "--pc") {
      options.pc = Number(text);
    } else if (name == "--hartid") {
      options.hartid = Number(text);
    } else if (name == "--marchid") {
      options.marchid = Number(text);
    } else if (name == "--misaligned-granule") {
      options.misaligned_granule = Number(text);
      if (options.misaligned_granule < 4 ||
          options.misaligned_granule > PGSIZE ||
          !std::has_single_bit(options.misaligned_granule)) {
        Fail("not a power of two from 4 to a page: " + arg);
      }
    } else if (name == "--exit") {
      options.exit_addr = Number(text);
    } else if (name == "--limit") {
      options.limit = Number(text);
    } else if (arg == "--ebreak-tval=0") {
      options.ebreak_tval = false;
    } else if (arg == "--fiom=1") {
      options.fiom = true;
    } else if (name == "--debug-memory") {
      memory.debug_memory = Number(text);
      if (memory.debug_memory == 0 || memory.debug_memory % 0x1000 != 0) {
        Fail("not the address of 4 KiB: " + arg);
      }
    } else if (name == "--interrupts") {
      options.interrupts = ReadInterrupts(text);
    } else if (name == "--mem" || name == "--data" || name == "--load") {
      size_t colon = text.find(':');
      if (colon == std::string::npos) {
        Fail("no ':' in " + arg);
      }
      uint32_t base = Number(text.substr(0, colon));
      std::string rest = text.substr(colon + 1);
      if (name == "--load") {
        files.emplace_back(base, rest);
      } else {
        memory.Add(base, Number(rest), name == "--mem");
      }
    } else {
      Fail("unknown argument: " + arg);
    }
  }
  for (const char *name :
       {"--isa", "--pc", "--hartid", "--marchid", "--misaligned-granule",
        "--mem", "--load", "--exit", "--limit"}) {
    if (!seen[name]) {
      Fail(std::string("no ") + name);
    }
  }
  for (const auto &[base, name] : files) {
    LoadFile(memory, base, name);
  }
  return options;
}

// Takes one of the interrupts in pending, if it is enabled.
void Interrupt(processor_t &core, uint32_t pending) {
  state_t &state = *core.get_state();
  const reg_t kAll = MIP_MSIP | MIP_MTIP | MIP_MEIP;
  state.mip->backdoor_write_with_mask(kAll, pending);
  bool enabled = !state.debug_mode &&
                 (state.mip->read() & state.mie->read()) != 0 &&
                 (state.prv != PRV_M || (state.mstatus->read() & MSTATUS_MIE));
  if (enabled) {
    core.step(1);  // only enters the handler
    std::printf("N %08" PRIx32 " %" PRIu32 "\n", pending,
                static_cast<uint32_t>(state.mcause->read()) & 0x7fffffff);
  }
  // Until the next one in the list
  state.mip->backdoor_write_with_mask(kAll, 0);
}

// Starts debug mode, unless the core is already in it.
void DebugRequest(processor_t &core, const Memory &memory) {
  state_t &state = *core.get_state();
  if (state.debug_mode) {
    return;
  }
  core.halt_request = processor_t::HR_REGULAR;
  core.step(0);
  core.halt_request = processor_t::HR_NONE;
  // Not where Spike has its own debug module
  state.pc = static_cast<int32_t>(memory.debug_memory + 0x800);
  std::printf("D %" PRIu32 "\n", static_cast<uint32_t>(state.dcsr->cause));
}

// Runs one instruction and writes its line. Returns false after the store that
// ends the program.
bool Step(processor_t &core, Memory &memory, const Options &options) {
  state_t &state = *core.get_state();
  uint32_t pc = static_cast<uint32_t>(state.pc);
  // Before it runs, as it may change itself
  uint32_t insn = 0;
  for (int i = 0; i < 4; i += 2) {
    const char *from = memory.Find(pc + i, 2, true);
    uint16_t half = 0;
    if (from) {
      std::memcpy(&half, from, sizeof(half));
    }
    insn |= static_cast<uint32_t>(half) << 8 * i;
    if ((insn & 3) != 3) {
      break;
    }
  }

  state.trapped = false;
  core.step(1);
  if (state.trapped && state.debug_mode) {
    // No register changes, so the cause isn't known.
    std::printf("T %08" PRIx32 " %08" PRIx32 " 0\n", pc, insn);
    bool again = state.pc == DEBUG_ROM_ENTRY;  // an ebreak
    state.pc =
        static_cast<int32_t>(memory.debug_memory + (again ? 0x800 : 0x808));
    return true;
  }
  if (state.trapped) {
    uint32_t cause = static_cast<uint32_t>(state.mcause->read());
    if (cause == CAUSE_FETCH_ACCESS) {
      std::printf("F %08" PRIx32 "\n",
                  static_cast<uint32_t>(state.mtval->read()));
    } else {
      std::printf("T %08" PRIx32 " %08" PRIx32 " %" PRIu32 "\n", pc, insn,
                  cause);
    }
    if (cause == CAUSE_BREAKPOINT && !options.ebreak_tval) {
      state.mtval->write(0);
    }
    return true;
  }

  std::printf("I %08" PRIx32 " %08" PRIx32, pc, insn);
  for (const auto &[key, data] : state.log_reg_write) {
    // The low four bits say which kind of register: 0 for x0 to x31
    if (key != 0 && (key & 15) == 0) {
      std::printf(" x%d=%08" PRIx32, static_cast<int>(key >> 4),
                  static_cast<uint32_t>(data.v[0]));
    }
  }
  for (const auto &[addr, data, bytes] : state.log_mem_read) {
    std::printf(" load %08" PRIx32, static_cast<uint32_t>(addr));
  }
  bool running = true;
  for (const auto &[addr, data, bytes] : state.log_mem_write) {
    uint32_t mask = UINT32_MAX >> (32 - 8 * bytes);
    std::printf(" store %08" PRIx32 " %d %08" PRIx32,
                static_cast<uint32_t>(addr), bytes,
                static_cast<uint32_t>(data) & mask);
    running &= static_cast<uint32_t>(addr) != options.exit_addr;
  }
  std::printf("\n");
  return running;
}

}  // namespace

int main(int argc, char **argv) {
  Memory memory;
  Options options = Parse(argc, argv, memory);
  memory.cfg.hartids = {options.hartid};
  memory.cfg.pmpregions = 16;
  memory.cfg.pmpgranularity = 4;
  memory.cfg.misaligned_granule = options.misaligned_granule;
  memory.cfg.trigger_count = 0;
  memory.cfg.wfi_as_nop = true;  // the core has waited for its interrupt

  // Spike notes what an instruction did only when it also logs it.
  FILE *nowhere = std::fopen("/dev/null", "w");
  processor_t core(options.isa.c_str(), "mu", &memory.cfg, &memory,
                   options.hartid, false, nowhere, std::cerr);
  memory.harts[options.hartid] = &core;
  core.reset();
  core.enable_log_commits();
  core.put_csr(CSR_PMPCFG0, 0);
  core.put_csr(CSR_PMPADDR0, 0);
  state_t &state = *core.get_state();
  for (auto [csr, value] : {std::pair<int, reg_t>{CSR_MARCHID, options.marchid},
                            {CSR_MISA, state.misa->read()}}) {
    // Only what programs see: they can't change misa on our cores.
    state.csrmap[csr] = std::make_shared<const_csr_t>(&core, csr, value);
  }
  // Spike lets it be written only with the counters for user mode.
  state.mcountinhibit = std::make_shared<masked_csr_t>(
      &core, CSR_MCOUNTINHIBIT, MCOUNTINHIBIT_CY | MCOUNTINHIBIT_IR, 0);
  state.csrmap[CSR_MCOUNTINHIBIT] = state.mcountinhibit;
  if (options.fiom) {
    state.csrmap[CSR_MENVCFG] =
        std::make_shared<masked_csr_t>(&core, CSR_MENVCFG, MENVCFG_FIOM, 0);
  }
  // Our cores have no registers for the PMP's entries 16 to 63.
  for (int i = 16; i < 64; i++) {
    state.csrmap.erase(CSR_PMPADDR0 + i);
    state.csrmap.erase(CSR_PMPCFG0 + i / 4);
  }
  // Spike extends addresses by their sign.
  state.pc = static_cast<reg_t>(static_cast<int32_t>(options.pc));
  for (const Event &event : options.interrupts) {
    if (event.debug && memory.debug_memory == 0) {
      Fail("a debug request needs --debug-memory");
    }
  }

  auto interrupt = options.interrupts.begin();
  for (uint32_t n = 0; n < options.limit; n++) {
    for (; interrupt != options.interrupts.end() && interrupt->count == n;
         interrupt++) {
      if (interrupt->debug) {
        DebugRequest(core, memory);
      } else {
        Interrupt(core, interrupt->pending);
      }
    }
    if (!Step(core, memory, options)) {
      return 0;
    }
  }
  return 0;
}
