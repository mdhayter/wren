// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Random test of kudu_icache against a memory whose contents change at each
// invalidation.
//
// Memory word = hash32(address, version). The version goes up in the cycle of
// inval_i. A fetch granted in that cycle or later must return the new version.
// An older fetch still in flight may return either (the core throws it away),
// but always the right address.
#include <cctype>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <random>

#include "Vkudu_icache.h"
#include "verilated.h"

// Mixes the bits of a word, so that a change of any input bit changes about
// half of the output. This is prospector32 from Chris Wellons' hash-prospector
// (https://github.com/skeeto/hash-prospector, public domain). Its shifts and
// multipliers were found by a search for low bias.
static uint32_t prospector32(uint32_t x) {
  x ^= x >> 15;
  x *= 0x2c1b3c6du;
  x ^= x >> 12;
  x *= 0x297a2d39u;
  x ^= x >> 15;
  return x;
}

// The memory word at an address in a version of the memory.
//
// Both inputs are spread over 32 bits before the mixing, by multiplying with
// odd numbers close to 2^32 divided by the golden ratio, as in Knuth's
// multiplicative hashing. The two differ, and the offset is not zero, so that
// address and version don't cancel out and address 0 of version 0 isn't 0.
//
// Every step can be undone. So two versions of one word always differ, and so
// do two addresses in one version: a stale or misplaced word is never missed.
static uint32_t hash32(uint32_t addr, uint32_t ver) {
  constexpr uint32_t kAddrMul = 0x9e3779b1u;  // a prime
  constexpr uint32_t kVerMul = 0x9e3779b9u;
  constexpr uint32_t kOffset = 0x7f4a7c15u;  // arbitrary
  return prospector32((addr * kAddrMul) ^ (ver * kVerMul + kOffset));
}

struct Fetch {
  uint32_t addr;
  uint32_t ver;
  uint64_t cyc;
  int deny;  // a bit for each word that the core may not have
};
struct Beat {
  uint32_t data;
  bool err;
  uint64_t due;
};

[[noreturn]] static void usage() {
  fprintf(stderr, "Usage: Vkudu_icache [SEED [CYCLES]]\n");
  exit(2);
}

// Reads a whole decimal number; anything else is a usage error.
static uint64_t number(const char *arg) {
  char *end;
  errno = 0;
  uint64_t n = strtoull(arg, &end, 10);
  if (!isdigit(static_cast<unsigned char>(arg[0])) || *end != '\0' || errno) {
    fprintf(stderr, "Not a number: %s\n", arg);
    usage();
  }
  return n;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  if (argc > 3) {
    usage();
  }
  // The kinds of traffic
  constexpr int kGntPct[] = {100, 100, 50, 10};
  // 700: slower than the 256-cycle walk, as when flash is busy; a read may
  // start before an invalidation and end after its walk
  constexpr int kLatency[] = {1, 1, 3, 12, 700};
  constexpr int kReqPct[] = {100, 100, 60};
  constexpr int kJumpPct[] = {2, 10, 40};
  constexpr int kInvalRate[] = {0, 1, 3, 30};

  uint32_t seed = argc > 1 ? number(argv[1]) : 1;
  uint64_t cycles = argc > 2 ? number(argv[2]) : 2000000;
  std::mt19937 rng(seed);
  auto pct = [&](int p) { return static_cast<int>(rng() % 100) < p; };

  Vkudu_icache d;
  uint32_t ver = 0;
  std::deque<Fetch> q;
  std::deque<Beat> bus;
  uint64_t n_rsp = 0, n_hit = 0, n_miss = 0, n_inval = 0, n_inval_busy = 0,
           n_err_first = 0, n_err_second = 0, n_unc = 0, n_direct = 0,
           n_full = 0, n_off = 0, n_b2b = 0, n_slow = 0, n_deny_direct = 0;
  bool last_rv = false;
  auto fail = [&](const char *m, uint64_t c) {
    printf("FAIL seed %u cycle %lu: %s\n", seed, c, m);
    exit(1);
  };
  // 0x3000-0x3fff is uncached. In the page at 0x50000, bus errors come from the
  // second word of some lines and from the first word of others. In the
  // uncached page also from both. At random, one or both words of a fetch are
  // denied, whatever their address: also in lines that are in the cache.
  auto is_unc = [](uint32_t a) { return (a & ~0xfffu) == 0x3000; };
  auto is_err = [](uint32_t a) {
    uint32_t word = a & 0xffff0f3cu;
    uint32_t unc = a & 0xfffff03cu;
    return word == 0x00050014u || word == 0x00050020u || unc == 0x3014u ||
           unc == 0x3020u || unc == 0x3028u || unc == 0x302cu;
  };

  d.clk_i = 0;
  d.rst_ni = 0;
  d.enable_i = 1;
  d.inval_i = 0;
  d.core_req_i = 0;
  d.core_deny_i = 0;
  d.bus_gnt_i = 0;
  d.bus_rvalid_i = 0;
  d.bus_err_i = 0;
  d.eval();
  for (int i = 0; i < 4; i++) {
    d.clk_i ^= 1;
    d.eval();
  }
  d.clk_i = 0;
  d.rst_ni = 1;
  d.eval();

  bool req = false;
  uint32_t addr = 0, pc = 0;
  int gnt_p = 100, lat = 1, req_p = 100, inv_pm = 0, jump_p = 10;
  uint64_t last_due = 0, stuck = 0;
  int deny = 0;  // of the fetch granted in the last cycle
  for (uint64_t c = 0; c < cycles; c++) {
    if (c % 5000 == 0) {  // a new kind of traffic
      gnt_p = kGntPct[rng() % 4];
      lat = kLatency[rng() % 5];
      req_p = kReqPct[rng() % 3];
      jump_p = kJumpPct[rng() % 3];
      inv_pm = kInvalRate[rng() % 4];
    }
    if (c % 1000 == 0) {
      d.enable_i = !pct(15);
    }
    // Invalidate at random, more often while bus reads or a walk are in
    // progress
    d.inval_i =
        static_cast<int>(rng() % 10000) < inv_pm * (bus.empty() ? 1 : 4);
    if (d.inval_i) {
      ver++;
      n_inval++;
      if (!bus.empty()) {
        n_inval_busy++;
      }
    }

    if (!req && pct(req_p)) {
      if (pct(jump_p)) {
        switch (rng() % 8) {  // few tags in few sets, so lines fight for ways
          case 0:
            pc = 0x3000 + (rng() % 64) * 8;
            break;
          case 1:
            pc = 0x50000 + (rng() % 512) * 8;
            break;
          case 2:
            pc = 0xfffffff8u - (rng() % 4) * 8;
            break;
          default:
            pc = (rng() % 5) * 0x800 + 0x10000 + (rng() % 40) * 8;
        }
      }
      req = true;
      addr = pc | (rng() & 7);
      pc += 8;
    }
    d.core_req_i = req;
    d.core_addr_i = addr;
    // Only looked at in the cycle after a grant
    d.core_deny_i = !q.empty() && q.back().cyc + 1 == c ? deny : rng() & 3;

    // Bus answers in order, at most one word per cycle, never in the cycle of
    // its grant
    d.bus_rvalid_i = !bus.empty() && bus.front().due <= c;
    d.bus_rdata_i = d.bus_rvalid_i ? bus.front().data : rng();
    d.bus_err_i = d.bus_rvalid_i && bus.front().err;
    d.eval();
    d.bus_gnt_i = d.bus_req_o && pct(gnt_p);
    d.eval();

    if (d.busy_o != !q.empty()) {  // before this cycle's response and grant
      fail("wrong busy_o", c);
    }
    if (d.core_gnt_o && !d.core_req_i) {
      fail("grant without request", c);
    }
    if (d.core_rvalid_o) {  // check before adding this cycle's grant
      if (q.empty()) {
        fail("response without a fetch", c);
      }
      Fetch f = q.front();
      q.pop_front();
      uint32_t a = f.addr & ~7u;
      bool err_first = is_err(a), err_second = is_err(a + 4);
      int err = f.deny | err_first | err_second << 1;
      if (d.core_err_o != err) {
        fail("wrong error flags", c);
      }
      for (int w = 0; w < 2; w++) {
        uint32_t got = d.core_rdata_o >> (32 * w);
        bool ok = err >> w & 1;
        for (uint32_t v = f.ver; v <= ver && !ok; v++) {
          ok = got == hash32(a + 4 * w, v);
        }
        // f.ver is the version at the grant: older data is a stale hit or a
        // stale fill
        if (!ok) {
          fail("wrong or stale data", c);
        }
      }
      n_rsp++;
      n_err_first += err_first;
      n_err_second += err_second;
      if (f.cyc + 1 == c) {
        n_direct++;
        n_deny_direct += f.deny != 0;
      }
      if (last_rv && f.cyc + 1 == c) {
        n_b2b++;
      }
      if (is_unc(a) && f.cyc + 1 == c) {
        fail("uncached address hit", c);
      }
      stuck = 0;
    } else if (d.core_err_o) {
      fail("error without valid", c);
    }
    last_rv = d.core_rvalid_o;
    if (!q.empty() && ++stuck > 5000) {
      fail("no response", c);
    }

    if (d.core_req_i && !d.core_gnt_o && q.size() >= 4) {
      n_full++;
    }
    if (d.core_gnt_o) {
      deny = pct(8) ? 1 + static_cast<int>(rng() % 3) : 0;
      q.push_back({addr, ver, c, deny});
      req = false;
      n_unc += is_unc(addr);
      n_off += !d.enable_i;
      if (q.size() > 4) {
        fail("too many in flight", c);
      }
    }
    if (d.bus_rvalid_i) {
      bus.pop_front();
    }
    if (d.bus_gnt_i) {
      if (d.bus_addr_o & 3) {
        fail("bus address not aligned", c);
      }
      bool wanted = false;
      for (const Fetch &f : q) {
        int bit = d.bus_addr_o >> 2 & 1;
        wanted |= f.addr >> 3 == d.bus_addr_o >> 3 && !(f.deny >> bit & 1);
      }
      if (!wanted) {
        fail("a bus read for no fetch, or for a denied word", c);
      }
      uint64_t due = c + 1 + (lat > 1 ? rng() % lat : 0);
      if (due <= last_due) {
        due = last_due + 1;
      }
      last_due = due;
      if (due > c + 300) {
        n_slow++;
      }
      bus.push_back({hash32(d.bus_addr_o, ver), is_err(d.bus_addr_o), due});
      if (bus.size() > 4) {
        fail("too many bus reads", c);
      }
    }
    n_hit += d.ev_hit_o;
    n_miss += d.ev_miss_o;
    d.clk_i = 1;
    d.eval();
    d.clk_i = 0;
    d.eval();
  }
  printf(
      "seed %u: %lu responses, hits %lu, misses %lu, 1-cycle %lu (back to back "
      "%lu), errors in the first word %lu, in the second %lu, "
      "uncached %lu, cache off %lu, invalidations %lu (%lu with reads in "
      "flight), full %lu, slow reads %lu, denied in the cache %lu\n",
      seed, n_rsp, n_hit, n_miss, n_direct, n_b2b, n_err_first, n_err_second,
      n_unc, n_off, n_inval, n_inval_busy, n_full, n_slow, n_deny_direct);
  // The test means nothing if it did not reach these
  if (!n_hit || !n_miss || !n_b2b || !n_err_first || !n_err_second || !n_unc ||
      !n_off || !n_inval_busy || !n_full || !n_slow || !n_deny_direct) {
    fail("a case was never reached", cycles);
  }
  printf("PASS\n");
  return 0;
}
