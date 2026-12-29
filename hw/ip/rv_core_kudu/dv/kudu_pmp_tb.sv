// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Compares kudu_pmp with Ibex's ibex_pmp on random rules and accesses. Addresses are near each
// other, so that accesses are often at a region's boundary.

module kudu_pmp_tb
  import ibex_pkg::*;
#(
  parameter int unsigned Granularity = 0
);
  localparam int unsigned NumVectors = 1_000_000;
  localparam int unsigned NumRegions = 16;
  localparam int unsigned DmBaseAddr = 32'h0001_0000;
  localparam int unsigned DmAddrMask = 32'h0000_0FFF;
  localparam int unsigned MinCount   = NumVectors / 100;

  pmp_cfg_t     cfg [NumRegions];
  logic [33:0]  addr[NumRegions];
  pmp_mseccfg_t mseccfg;
  logic         debug_mode, data_we;
  priv_lvl_e    fetch_priv, data_priv;
  logic [31:3]  fetch_addr;
  logic [31:0]  data_addr;
  logic [1:0]   fetch_err;
  logic         data_err;

  priv_lvl_e    ibex_priv[3];
  logic [33:0]  ibex_addr[3];
  pmp_req_e     ibex_type[3];
  logic         ibex_err [3];

  assign ibex_priv = '{fetch_priv, fetch_priv, data_priv};
  assign ibex_addr = '{
    {2'b00, fetch_addr, 3'b000}, {2'b00, fetch_addr, 3'b100}, {2'b00, data_addr}
  };
  assign ibex_type = '{PMP_ACC_EXEC, PMP_ACC_EXEC, data_we ? PMP_ACC_WRITE : PMP_ACC_READ};

  ibex_pmp #(
    .DmBaseAddr    (DmBaseAddr),
    .DmAddrMask    (DmAddrMask),
    .PMPGranularity(Granularity),
    .PMPNumChan    (3),
    .PMPNumRegions (NumRegions)
  ) u_ibex_pmp (
    .csr_pmp_cfg_i    (cfg),
    .csr_pmp_addr_i   (addr),
    .csr_pmp_mseccfg_i(mseccfg),
    .debug_mode_i     (debug_mode),
    .priv_mode_i      (ibex_priv),
    .pmp_req_addr_i   (ibex_addr),
    .pmp_req_type_i   (ibex_type),
    .pmp_req_err_o    (ibex_err)
  );

  kudu_pmp #(
    .DmBaseAddr    (DmBaseAddr),
    .DmAddrMask    (DmAddrMask),
    .PMPGranularity(Granularity),
    .PMPNumRegions (NumRegions)
  ) u_dut (
    .csr_pmp_cfg_i    (cfg),
    .csr_pmp_addr_i   (addr),
    .csr_pmp_mseccfg_i(mseccfg),
    .debug_mode_i     (debug_mode),
    .fetch_priv_mode_i(fetch_priv),
    .fetch_addr_i     (fetch_addr),
    .fetch_err_o      (fetch_err),
    .data_priv_mode_i (data_priv),
    .data_addr_i      (data_addr),
    .data_we_i        (data_we),
    .data_err_o       (data_err)
  );

  function automatic bit one_in(int unsigned n);
    return ($urandom % n) == 0;
  endfunction

  // An address close to base, some with trailing ones as for NAPOT, and a few anywhere
  function automatic logic [33:0] near(logic [33:0] base);
    if (one_in(16)) return {$urandom, 2'b00};
    near = base + 34'(($urandom % 16) << (2 + Granularity));
    if (one_in(4)) near |= (34'd1 << (2 + $urandom % 32)) - 34'd4;
  endfunction

  int unsigned num_diff = 0;
  int unsigned num_err[3], num_ok[3];
  int unsigned num_lower = 0, num_upper = 0;  // only this word of the fetch is forbidden
  int unsigned num_debug = 0;                 // fetches in the debug module's memory, in debug mode
  bit          enough;

  initial begin
    logic [33:0] base;
    $display("kudu_pmp_tb: granularity %0d", Granularity);
    for (int unsigned n = 0; n < NumVectors; n++) begin
      base = one_in(8) ? 34'(DmBaseAddr) : 34'($urandom & 32'hFFFF_FF00);
      for (int unsigned r = 0; r < NumRegions; r++) begin
        cfg[r]  = pmp_cfg_t'($urandom);
        // Most entries are off, so that all of the others get their turn.
        if (!one_in(3)) cfg[r].mode = PMP_MODE_OFF;
        addr[r] = near(base);
      end
      mseccfg    = pmp_mseccfg_t'($urandom);
      debug_mode = one_in(4);
      fetch_priv = one_in(2) ? PRIV_LVL_M : PRIV_LVL_U;
      data_priv  = one_in(2) ? PRIV_LVL_M : PRIV_LVL_U;
      data_we    = one_in(2);
      fetch_addr = 29'(near(base) >> 3);
      data_addr  = 32'(near(base)) | ($urandom & 32'h3);
      #1;
      if ({data_err, fetch_err} !== {ibex_err[2], ibex_err[1], ibex_err[0]}) begin
        num_diff++;
        if (num_diff <= 5) begin
          $display("ERROR: fetch %h: %b, data %h: %b, Ibex %b%b, %b", {fetch_addr, 3'b000},
                   fetch_err, data_addr, data_err, ibex_err[1], ibex_err[0], ibex_err[2]);
        end
      end
      for (int unsigned i = 0; i < 3; i++) begin
        if (ibex_err[i]) num_err[i]++;
        else num_ok[i]++;
      end
      if (ibex_err[0] && !ibex_err[1]) num_lower++;
      if (!ibex_err[0] && ibex_err[1]) num_upper++;
      if (debug_mode && {fetch_addr[31:12], 12'h000} == DmBaseAddr) num_debug++;
    end

    // The comparison is worth something only if all of these came up often.
    enough = num_debug >= MinCount;
    for (int unsigned i = 0; i < 3; i++) begin
      enough &= num_err[i] >= MinCount && num_ok[i] >= MinCount;
    end
    if (Granularity == 0) enough &= num_lower >= MinCount && num_upper >= MinCount;
    $display("%0d vectors, %0d differ; one word of a fetch forbidden: lower %0d, upper %0d",
             NumVectors, num_diff, num_lower, num_upper);
    if (!enough) $display("ERROR: some kinds of access came up too seldom");
    if (num_diff == 0 && enough) $display("PASS");
    else $display("FAIL");
    $finish;
  end
endmodule
