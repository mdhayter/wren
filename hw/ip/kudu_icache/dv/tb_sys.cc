// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Runs a program on Kudu; usage() has the arguments.
//
// Memory: 256 KiB at 0x8000_0000 (fetches of the last 32 KiB fail).
// Console: byte write to 0x8380_0200, 0xff ends the run.
// Exit code: word write to 0x8380_0210.
#include <cctype>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <random>
#include <string>
#include <vector>

#include "Vkudu_sys.h"
#include "verilated.h"

constexpr uint32_t kBase = 0x80000000u;
constexpr uint32_t kSize = 0x40000;
static std::vector<uint8_t> mem(kSize);

static bool in(uint32_t a) { return a >= kBase && a - kBase < kSize; }

// The aligned word at an address, 0 outside the memory.
static uint32_t rd(uint32_t a) {
  uint32_t v = 0;
  a &= ~3u;
  if (in(a)) {
    memcpy(&v, &mem[a - kBase], 4);
  }
  return v;
}

// Does a fetch of this address fail?
static bool ferr(uint32_t a) { return !in(a) || a - kBase >= 0x38000; }

// A response on its way, and the cycle it is due.
struct R {
  uint64_t data;
  bool err;
  uint64_t due;
};

[[noreturn]] static void usage() {
  fputs(
      "Usage: Vkudu_sys PROG.BIN MODE [ILAT [DLAT [STALL [noinval]]]]\n"
      "  MODE     ideal, adapter or cache: what Kudu fetches through\n"
      "  ILAT     latency of a fetch in cycles, from 1 (default 1)\n"
      "  DLAT     latency of a data access in cycles, from 1 (default 1)\n"
      "  STALL    percentage of cycles without a grant, to 99 (default 0)\n"
      "  noinval  cut the FENCE.I signal: a test of the test\n"
      "Environment: MAXCYC, cycles before a timeout; TRACE, print the buses\n",
      stderr);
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
  if (argc < 3 || argc > 7 || (argc == 7 && strcmp(argv[6], "noinval"))) {
    usage();
  }
  std::string mode = argv[2];
  if (mode != "ideal" && mode != "adapter" && mode != "cache") {
    fprintf(stderr, "Unknown mode: %s\n", argv[2]);
    usage();
  }
  unsigned ilat = argc > 3 ? number(argv[3]) : 1;
  unsigned dlat = argc > 4 ? number(argv[4]) : 1;
  unsigned stall = argc > 5 ? number(argv[5]) : 0;
  if (ilat < 1 || dlat < 1 || stall > 99) {
    usage();
  }
  const char *me = getenv("MAXCYC");
  uint64_t maxc = me ? number(me) : 20000000;

  FILE *f = fopen(argv[1], "rb");
  if (!f || !fread(mem.data(), 1, kSize, f)) {
    fprintf(stderr, "Can't read a program from %s\n", argv[1]);
    return 2;
  }
  fclose(f);

  std::mt19937 rng(ilat * 7 + dlat * 13 + stall);
  auto go = [&] { return stall == 0 || rng() % 100 >= stall; };
  Verilated::commandArgs(argc, argv);  // prim_ram_1p reads a plusarg

  Vkudu_sys d;
  d.ideal_i = mode == "ideal";
  d.cache_en_i = mode == "cache";
  d.inval_en_i = !(argc > 6);
  std::deque<R> q64, q32, qd;
  uint64_t hit = 0, miss = 0, words = 0, fences = 0;
  int code = -1;
  bool stop = false;
  d.rst_ni = 0;
  for (int i = 0; i < 6; i++) {
    d.clk_i = i & 1;
    d.eval();
  }
  d.clk_i = 0;
  d.rst_ni = 1;
  d.eval();

  uint64_t c = 0;
  bool tr = getenv("TRACE");

  for (; c < maxc && !stop; c++) {
    auto drive = [&](std::deque<R> &q, auto &v, auto &dat, auto &e) {
      bool r = !q.empty() && q.front().due <= c;
      v = r;
      e = r && q.front().err;
      dat = r ? q.front().data : 0;
      if (r) {
        q.pop_front();
      }
    };
    drive(q64, d.i64_rvalid_i, d.i64_rdata_i, d.i64_err_i);
    drive(q32, d.i32_rvalid_i, d.i32_rdata_i, d.i32_err_i);
    drive(qd, d.d_rvalid_i, d.d_rdata_i, d.d_err_i);

    // Requests may depend on the responses, and grants on the requests.
    d.i32_gnt_i = 0;
    d.d_gnt_i = 0;
    d.eval();
    d.i32_gnt_i = d.i32_req_o && go();
    d.d_gnt_i = d.d_req_o && go();
    d.eval();

    auto push = [&](std::deque<R> &q, uint64_t dat, bool e, unsigned lat) {
      uint64_t due = c + lat + (stall ? rng() % 3 : 0);
      if (!q.empty() && due <= q.back().due) {
        due = q.back().due + 1;
      }
      q.push_back({dat, e, due});
    };
    if (d.i64_req_o) {
      uint32_t a = d.i64_addr_o;
      push(q64, rd(a) | static_cast<uint64_t>(rd(a + 4)) << 32, ferr(a), ilat);
    }
    if (d.i32_gnt_i) {
      words++;
      push(q32, rd(d.i32_addr_o), ferr(d.i32_addr_o), ilat);
    }
    if (d.d_gnt_i) {  // data: the memory, or one of the two console registers
      uint32_t a = d.d_addr_o;
      bool e = false;
      uint32_t v = 0;
      if (in(a)) {
        v = rd(a);
        if (d.d_we_o) {
          for (int b = 0; b < 4; b++) {
            if (d.d_be_o >> b & 1) {
              mem[a - kBase + b] = d.d_wdata_o >> (8 * b);
            }
          }
        }
      } else if (d.d_we_o && a == 0x83800200u) {
        if ((d.d_wdata_o & 0xff) == 0xff) {
          stop = true;
        } else {
          putchar(d.d_wdata_o & 0xff);
        }
      } else if (d.d_we_o && a == 0x83800210u) {
        code = d.d_wdata_o;
        stop = true;
      } else {
        e = true;
      }
      push(qd, v, e, dlat);
    }

    if (tr && (d.i64_req_o || d.i32_gnt_i || d.d_gnt_i || d.fencei_o)) {
      printf("%lu f64 %d %08x f32 %d %08x d %d we %d %08x %08x fencei %d\n", c,
             d.i64_req_o, d.i64_addr_o, d.i32_gnt_i, d.i32_addr_o, d.d_gnt_i,
             d.d_we_o, d.d_addr_o, d.d_wdata_o, d.fencei_o);
    }
    hit += d.ev_hit_o;
    miss += d.ev_miss_o;
    fences += d.fencei_o;
    d.clk_i = 1;
    d.eval();
    d.clk_i = 0;
    d.eval();
  }

  printf(
      "\n[%s ilat %u dlat %u stall %u] cycles %lu, hits %lu, misses %lu, bus "
      "words %lu, fence.i %lu, code %d%s\n",
      mode.c_str(), ilat, dlat, stall, c, hit, miss, words, fences, code,
      stop ? "" : " TIMEOUT");
  return !stop ? 3 : code > 0 ? 1 : 0;
}
