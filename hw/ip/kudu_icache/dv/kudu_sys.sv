// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Kudu (RV32) with its fetch port on 64-bit memory (ideal_i) or on 32-bit memory through
// kudu_icache. The memories are in tb_sys.cc.

module kudu_sys import kudu_cfg_pkg::*; #(
  parameter bit DCacheEn = 1'b1
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        ideal_i,
  input  logic        cache_en_i,
  input  logic        inval_en_i,       // 0 cuts the FENCE.I signal, to show the test needs it

  output logic        i64_req_o,        // 64-bit fetch, used when ideal_i
  output logic [31:0] i64_addr_o,
  input  logic        i64_rvalid_i,
  input  logic [63:0] i64_rdata_i,
  input  logic        i64_err_i,

  output logic        i32_req_o,        // 32-bit fetch from the cache
  input  logic        i32_gnt_i,
  output logic [31:0] i32_addr_o,
  input  logic        i32_rvalid_i,
  input  logic [31:0] i32_rdata_i,
  input  logic        i32_err_i,

  output logic        d_req_o,
  input  logic        d_gnt_i,
  output logic        d_we_o,
  output logic [3:0]  d_be_o,
  output logic [31:0] d_addr_o,
  output logic [31:0] d_wdata_o,
  input  logic        d_rvalid_i,
  input  logic [31:0] d_rdata_i,
  input  logic        d_err_i,

  output logic        ev_hit_o,
  output logic        ev_miss_o,
  output logic        fencei_o
);
  function automatic kudu_cfg_t sys_cfg();
    kudu_cfg_t c = KuduCfg1;            // 5 stages
    c.RV32A    = 1'b0;                  // no atomics on TL-UL
    c.DCacheEn = DCacheEn;
    return c;
  endfunction

  logic        req, gnt, rvalid, c_gnt, c_rvalid;
  logic [1:0]  err, c_err;
  logic [31:0] addr;
  logic [63:0] rdata, c_rdata;

  assign i64_req_o  = req & ideal_i;
  assign i64_addr_o = addr;
  assign gnt        = ideal_i ? req          : c_gnt;
  assign rvalid     = ideal_i ? i64_rvalid_i : c_rvalid;
  assign rdata      = ideal_i ? i64_rdata_i  : c_rdata;
  assign err        = ideal_i ? {2{i64_err_i}} : c_err;

  kudu_icache #(
    .UncachedEn   (1'b1),
    .UncachedBase (32'h8003_0000)
  ) u_icache (
    .clk_i, .rst_ni,
    .enable_i      (cache_en_i),
    .inval_i       (fencei_o & inval_en_i),
    .core_req_i    (req & ~ideal_i),
    .core_gnt_o    (c_gnt),
    .core_addr_i   (addr),
    .core_deny_i   ('0),
    .core_rvalid_o (c_rvalid),
    .core_rdata_o  (c_rdata),
    .core_err_o    (c_err),
    .busy_o        (),
    .bus_req_o     (i32_req_o),
    .bus_gnt_i     (i32_gnt_i),
    .bus_addr_o    (i32_addr_o),
    .bus_rvalid_i  (i32_rvalid_i),
    .bus_rdata_i   (i32_rdata_i),
    .bus_err_i     (i32_err_i),
    .ev_hit_o, .ev_miss_o
  );

  kudu_top #(
    .CHERIoTEn (1'b0),
    .CFG       (sys_cfg())
  ) u_kudu (
    .clk_i, .rst_ni,
    .cheri_pmode_i     (1'b0),
    .hart_id_i         ('0),
    .data_pmp_err_i    (1'b0),
    .pmp_cfg_o         (),
    .pmp_addr_o        (),
    .pmp_mseccfg_o     (),
    .priv_mode_instr_o (),
    .priv_mode_data_o  (),
    .debug_mode_o      (),
    .core_sleep_o      (),
    .crash_pc_o        (),
    .crash_pc_nxt_o    (),
    .crash_data_addr_o (),
    .crash_mepc_o      (),
    .crash_mtval_o     (),
    .crash_exc_o       (),
    .crash_mret_o      (),
    .boot_addr_i       (32'h8000_0000),
    .instr_req_o       (req),
    .instr_gnt_i       (gnt),
    .instr_rvalid_i    (rvalid),
    .instr_addr_o      (addr),
    .instr_rdata_i     (rdata),
    .instr_err_i       (err),
    .data_req_o        (d_req_o),
    .data_is_cap_o     (),
    .data_amo_flag_o   (),
    .data_gnt_i        (d_gnt_i),
    .data_rvalid_i     (d_rvalid_i),
    .data_we_o         (d_we_o),
    .data_be_o         (d_be_o),
    .data_addr_o       (d_addr_o),
    .data_wdata_o      (d_wdata_o),
    .data_rdata_i      (d_rdata_i),
    .data_err_i        (d_err_i),
    .data_sc_fail_i    (1'b0),
    .tsmap_cs_o        (),
    .tsmap_addr_o      (),
    .tsmap_rdata_i     ('0),
    .cheri_fatal_err_o (),
    .fencei_o,
    .irq_software_i    (1'b0),
    .irq_timer_i       (1'b0),
    .irq_external_i    (1'b0),
    .irq_fast_i        ('0),
    .debug_req_i       (1'b0)
  );
endmodule
