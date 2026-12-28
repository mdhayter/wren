// Copyright lowRISC contributors.
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Instruction cache for the fetch port of CHERIoT-Kudu.
//
// To the core this looks like instruction memory: 64-bit, one response per grant, in order, at
// least one cycle after the grant. To the system it is a 32-bit read-only host with the same
// request/grant/valid protocol, ready for tlul_adapter_host. Prefetching stays in the core.
//
// The organisation (4 KiB, 2 ways, 64-bit lines, single-port RAMs, allocate in an invalid way and
// otherwise round robin, invalidate by walking the tags) follows Ibex's cache, Pavona's
// hw/vendor/lowrisc_ibex/rtl/ibex_icache.sv. The code is not copied from it: the RTL is new.
//
// A lookup that is not cacheable (enable_i low, invalidation in progress, or an address in the
// uncached region) reads the bus and is not stored, so with enable_i low this is a plain
// 64-to-32-bit fetch adapter.

module kudu_icache #(
  parameter int unsigned SizeBytes    = 4096,          // both ways together, a power of two
  parameter int unsigned MaxBusReqs   = 4,             // 32-bit reads in flight
  // Never cached: contents change without a FENCE.I (the debug module's memory). An address A is
  // uncached if (A & ~UncachedMask) == UncachedBase. UncachedEn = 0 turns the check off.
  parameter bit          UncachedEn   = 1'b0,
  parameter logic [31:0] UncachedBase = 32'h0000_0000,
  parameter logic [31:0] UncachedMask = 32'h0000_0fff
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        enable_i,
  // One-cycle pulse. A fetch granted in the same cycle or later never sees older contents.
  input  logic        inval_i,

  // Core side
  input  logic        core_req_i,
  output logic        core_gnt_o,
  input  logic [31:0] core_addr_i,
  output logic        core_rvalid_o,
  output logic [63:0] core_rdata_o,
  output logic        core_err_o,
  // Fetches were granted that have no answer yet; without them nothing is in flight on the bus.
  output logic        busy_o,

  // Bus side
  output logic        bus_req_o,
  input  logic        bus_gnt_i,
  output logic [31:0] bus_addr_o,
  input  logic        bus_rvalid_i,
  input  logic [31:0] bus_rdata_i,
  input  logic        bus_err_i,

  // Events, for counters and tests
  output logic        ev_hit_o,
  output logic        ev_miss_o
);

  localparam int unsigned NumWays  = 2;
  localparam int unsigned LineW    = 3;                                  // 8-byte lines
  localparam int unsigned NumLines = SizeBytes / NumWays / 8;
  localparam int unsigned IndexW   = $clog2(NumLines);
  localparam int unsigned TagW     = 32 - LineW - IndexW;
  // Fetches in flight. Kudu has at most three (PrefetchDepth).
  localparam int unsigned Depth    = 4;
  localparam int unsigned PtrW     = $clog2(Depth);
  localparam int unsigned BusCntW  = $clog2(MaxBusReqs + 1);

  typedef logic [31:LineW] line_addr_t;

  typedef struct packed {
    line_addr_t  addr;
    logic        alloc;     // store the line in the cache when it is complete
    logic        way;
    logic [1:0]  req_cnt;   // words requested, 2 = all
    logic [1:0]  rsp_cnt;   // words received, 2 = complete
    logic [1:0]  err;       // for each word
    logic [63:0] data;
  } entry_t;

  entry_t [Depth-1:0]  entry_q, entry_d;
  logic   [PtrW-1:0]   head_q, head_d;
  logic   [PtrW:0]     count_q, count_d;     // entries in use
  logic   [BusCntW-1:0] bus_cnt_q, bus_cnt_d;

  //////////////////
  // Invalidation //
  //////////////////

  // Walks the tags out of reset and after inval_i. Starts again if inval_i comes meanwhile.
  logic              inval_busy_d, inval_busy_q;
  logic [IndexW-1:0] inval_index_d, inval_index_q;

  always_comb begin
    inval_busy_d  = inval_busy_q;
    inval_index_d = inval_index_q;
    if (inval_i) begin
      inval_busy_d  = 1'b1;
      inval_index_d = '0;
    end else if (inval_busy_q) begin
      inval_busy_d  = ~&inval_index_q;
      inval_index_d = inval_index_q + 1'b1;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      inval_busy_q  <= 1'b1;
      inval_index_q <= '0;
    end else begin
      inval_busy_q  <= inval_busy_d;
      inval_index_q <= inval_index_d;
    end
  end

  ////////////////////////
  // Lookup, first cycle //
  ////////////////////////

  logic       lookup_gnt;
  logic       lookup_cacheable;
  logic       uncached_addr;
  logic       lookup_valid_q;
  logic       lookup_cacheable_q;
  line_addr_t lookup_addr_q;

  // Each word of the uncached region is a device of its own: rv_dm has a jump at 0x300, and nothing
  // at 0x304. There a line is an error only if both words are; a single one reads as 0, an illegal
  // instruction. Elsewhere one bad word makes the line an error.
  function automatic logic uncached_line(line_addr_t addr);
    return UncachedEn & (({addr, LineW'(0)} & ~UncachedMask) == UncachedBase);
  endfunction

  logic       fill_valid_q, fill_valid_d;    // a complete line waits for the RAM port
  logic       fill_write;
  line_addr_t fill_addr_q, fill_addr_d;
  logic       fill_way_q, fill_way_d;
  logic [63:0] fill_data_q, fill_data_d;

  // The grant depends only on registers (and req), so the late request address does not reach it.
  // Each fetch in flight owns an entry from its grant on, so its response always has a place.
  logic [PtrW:0] in_flight;
  assign in_flight  = count_q + {{PtrW{1'b0}}, lookup_valid_q};
  assign lookup_gnt = core_req_i & (in_flight < (PtrW+1)'(Depth)) & ~fill_valid_q;
  assign core_gnt_o = lookup_gnt;
  assign busy_o     = in_flight != '0;

  assign uncached_addr    = UncachedEn & ((core_addr_i & ~UncachedMask) == UncachedBase);
  assign lookup_cacheable = enable_i & ~inval_busy_q & ~inval_i & ~uncached_addr;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      lookup_valid_q     <= 1'b0;
      lookup_cacheable_q <= 1'b0;
      lookup_addr_q      <= '0;
    end else begin
      lookup_valid_q <= lookup_gnt;
      if (lookup_gnt) begin
        lookup_cacheable_q <= lookup_cacheable;
        lookup_addr_q      <= core_addr_i[31:LineW];
      end
    end
  end

  //////////
  // RAMs //
  //////////

  // The invalidation walk has the port first, then a fill, then a lookup. Lookups made during a
  // walk are not cacheable and do not need the RAM.
  // A fill is dropped if the cache is being invalidated, since its line may be old.
  assign fill_write = fill_valid_q & ~inval_busy_q & ~inval_i;

  logic [NumWays-1:0]             tag_req, data_req;
  logic                           tag_we, data_we;
  logic [IndexW-1:0]              ram_index;
  logic [TagW:0]                  tag_wdata;                             // {valid, tag}
  logic [NumWays-1:0][TagW:0]     tag_rdata;
  logic [NumWays-1:0][63:0]       data_rdata;

  always_comb begin
    tag_we    = inval_busy_q | fill_write;
    data_we   = fill_write;
    tag_wdata = inval_busy_q ? '0 : {1'b1, fill_addr_q[31:LineW+IndexW]};
    ram_index = inval_busy_q ? inval_index_q :
                fill_valid_q ? fill_addr_q[LineW+:IndexW] :
                               core_addr_i[LineW+:IndexW];
    for (int unsigned w = 0; w < NumWays; w++) begin
      tag_req[w]  = inval_busy_q | (fill_valid_q ? (fill_write & (fill_way_q == w[0])) :
                                                   lookup_gnt);
      data_req[w] = ~inval_busy_q & (fill_valid_q ? (fill_write & (fill_way_q == w[0])) :
                                                    lookup_gnt);
    end
  end

  for (genvar w = 0; w < NumWays; w++) begin : gen_ways
    // Whole words are written, so one mask bit covers each.
    prim_ram_1p #(.Width(TagW + 1), .Depth(NumLines), .DataBitsPerMask(TagW + 1)) u_tag (
      .clk_i,
      .rst_ni,
      .req_i     (tag_req[w]),
      .write_i   (tag_we),
      .addr_i    (ram_index),
      .wdata_i   (tag_wdata),
      .wmask_i   ('1),
      .rdata_o   (tag_rdata[w]),
      .cfg_i     (prim_ram_1p_pkg::RAM_1P_CFG_DEFAULT),
      .cfg_rsp_o ()
    );
    prim_ram_1p #(.Width(64), .Depth(NumLines), .DataBitsPerMask(64)) u_data (
      .clk_i,
      .rst_ni,
      .req_i     (data_req[w]),
      .write_i   (data_we),
      .addr_i    (ram_index),
      .wdata_i   (fill_data_q),
      .wmask_i   ('1),
      .rdata_o   (data_rdata[w]),
      .cfg_i     (prim_ram_1p_pkg::RAM_1P_CFG_DEFAULT),
      .cfg_rsp_o ()
    );
  end

  /////////////////////////
  // Lookup, second cycle //
  /////////////////////////

  logic [NumWays-1:0] way_valid, way_match;
  logic               hit;
  logic [63:0]        hit_data;
  logic               victim_way;
  logic               rr_way_d, rr_way_q;

  for (genvar w = 0; w < NumWays; w++) begin : gen_match
    assign way_valid[w] = tag_rdata[w][TagW];
    assign way_match[w] = tag_rdata[w] == {1'b1, lookup_addr_q[31:LineW+IndexW]};
  end

  // Two fetches of one line can both miss and fill both ways. The copies are equal, so either
  // will do.
  assign hit      = lookup_valid_q & lookup_cacheable_q & (|way_match);
  assign hit_data = way_match[0] ? data_rdata[0] : data_rdata[1];

  assign victim_way = ~way_valid[0] ? 1'b0 :
                      ~way_valid[1] ? 1'b1 : rr_way_q;

  assign rr_way_d = lookup_valid_q ? ~rr_way_q : rr_way_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rr_way_q <= 1'b0;
    end else begin
      rr_way_q <= rr_way_d;
    end
  end

  assign ev_hit_o  = hit;
  assign ev_miss_o = lookup_valid_q & ~hit;

  ///////////////
  // Responses //
  ///////////////

  // From the oldest entry, or straight from the lookup if nothing older is waiting.
  logic head_done, direct_rsp, push, pop;
  assign head_done     = (count_q != '0) & entry_q[head_q].rsp_cnt[1];
  assign direct_rsp    = hit & (count_q == '0);
  assign pop           = head_done;
  assign push          = lookup_valid_q & ~direct_rsp;

  assign core_rvalid_o = head_done | direct_rsp;
  assign core_rdata_o  = (count_q != '0) ? entry_q[head_q].data : hit_data;
  assign core_err_o    = head_done & (uncached_line(entry_q[head_q].addr) ? &entry_q[head_q].err :
                                                                            |entry_q[head_q].err);

  /////////
  // Bus //
  /////////

  // Words are requested and received oldest entry first, so the oldest entry that still wants one
  // is found by searching from the head. Hits that had to queue are complete from the start.
  logic            req_found, rsp_found;
  logic [PtrW-1:0] req_idx, rsp_idx;

  always_comb begin
    req_found = 1'b0;
    rsp_found = 1'b0;
    req_idx   = head_q;
    rsp_idx   = head_q;
    for (int unsigned i = 0; i < Depth; i++) begin
      automatic logic [PtrW-1:0] idx = head_q + i[PtrW-1:0];
      if (i[PtrW:0] < count_q) begin
        if (!req_found && !entry_q[idx].req_cnt[1]) begin
          req_found = 1'b1;
          req_idx   = idx;
        end
        if (!rsp_found && !entry_q[idx].rsp_cnt[1]) begin
          rsp_found = 1'b1;
          rsp_idx   = idx;
        end
      end
    end
  end

  assign bus_req_o  = req_found & (bus_cnt_q < BusCntW'(MaxBusReqs));
  assign bus_addr_o = {entry_q[req_idx].addr, entry_q[req_idx].req_cnt[0], 2'b00};

  always_comb begin
    bus_cnt_d = bus_cnt_q;
    if (bus_req_o & bus_gnt_i) bus_cnt_d = bus_cnt_d + 1'b1;
    if (bus_rvalid_i)          bus_cnt_d = bus_cnt_d - 1'b1;
  end

  /////////////
  // Entries //
  /////////////

  logic [PtrW-1:0] tail;
  assign tail = head_q + count_q[PtrW-1:0];

  logic [31:0] rsp_data;
  assign rsp_data = (bus_err_i & uncached_line(entry_q[rsp_idx].addr)) ? '0 : bus_rdata_i;

  always_comb begin
    entry_d      = entry_q;
    head_d       = head_q;
    count_d      = count_q;
    fill_valid_d = 1'b0;                     // the RAM takes a waiting fill at once, or drops it
    fill_addr_d  = fill_addr_q;
    fill_way_d   = fill_way_q;
    fill_data_d  = fill_data_q;

    if (bus_req_o & bus_gnt_i) begin
      entry_d[req_idx].req_cnt = entry_q[req_idx].req_cnt + 1'b1;
    end

    if (bus_rvalid_i & rsp_found) begin
      entry_d[rsp_idx].rsp_cnt = entry_q[rsp_idx].rsp_cnt + 1'b1;
      if (entry_q[rsp_idx].rsp_cnt[0]) begin
        entry_d[rsp_idx].err[1]      = bus_err_i;
        entry_d[rsp_idx].data[63:32] = rsp_data;
      end else begin
        entry_d[rsp_idx].err[0]      = bus_err_i;
        entry_d[rsp_idx].data[31:0]  = rsp_data;
      end

      // Last word: store the line unless it had an error
      if (entry_q[rsp_idx].rsp_cnt[0]) begin
        fill_valid_d = entry_q[rsp_idx].alloc & ~(|entry_d[rsp_idx].err) & ~inval_i;
        fill_addr_d  = entry_q[rsp_idx].addr;
        fill_way_d   = entry_q[rsp_idx].way;
        fill_data_d  = entry_d[rsp_idx].data;
      end
    end

    if (push) begin
      entry_d[tail].addr    = lookup_addr_q;
      entry_d[tail].alloc   = lookup_cacheable_q & ~hit;
      entry_d[tail].way     = victim_way;
      entry_d[tail].req_cnt = hit ? 2'd2 : 2'd0;
      entry_d[tail].rsp_cnt = hit ? 2'd2 : 2'd0;
      entry_d[tail].err     = '0;
      entry_d[tail].data    = hit_data;
    end

    // Lines read before an invalidation must not be stored after it
    if (inval_i) begin
      for (int unsigned i = 0; i < Depth; i++) entry_d[i].alloc = 1'b0;
    end

    if (pop) head_d = head_q + 1'b1;
    count_d = count_q + {{PtrW{1'b0}}, push} - {{PtrW{1'b0}}, pop};
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      entry_q      <= '0;
      head_q       <= '0;
      count_q      <= '0;
      bus_cnt_q    <= '0;
      fill_valid_q <= 1'b0;
      fill_addr_q  <= '0;
      fill_way_q   <= 1'b0;
      fill_data_q  <= '0;
    end else begin
      entry_q      <= entry_d;
      head_q       <= head_d;
      count_q      <= count_d;
      bus_cnt_q    <= bus_cnt_d;
      fill_valid_q <= fill_valid_d;
      fill_addr_q  <= fill_addr_d;
      fill_way_q   <= fill_way_d;
      fill_data_q  <= fill_data_d;
    end
  end

  // Not Pavona's assertion macros: outside the block tests they are empty in Verilator.
`ifndef SYNTHESIS
  // The index and tag widths assume it
  initial begin
    SizePowerOfTwo_A: assert (SizeBytes == 2 ** $clog2(SizeBytes) && NumLines >= 2);
  end
  // The bus may only answer what was asked
  RspExpected_A: assert property (@(posedge clk_i) disable iff (!rst_ni)
    bus_rvalid_i |-> (rsp_found && bus_cnt_q != '0));
  // A request holds until it is granted
  ReqHold_A: assert property (@(posedge clk_i) disable iff (!rst_ni)
    (bus_req_o && !bus_gnt_i) |=> (bus_req_o && $stable(bus_addr_o)));
  NoOverflow_A: assert property (@(posedge clk_i) disable iff (!rst_ni)
    in_flight <= (PtrW+1)'(Depth));
  // At most one source of a response, and the direct path only when nothing is queued
  OneRsp_A: assert property (@(posedge clk_i) disable iff (!rst_ni) !(head_done && direct_rsp));
`endif

endmodule
