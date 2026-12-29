// Copyright lowRISC contributors.
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Copied (and modified) from Pavona's hw/vendor/lowrisc_ibex/rtl/ibex_pmp.sv: the rules are the
// same, the comparisons of addresses are new.
//
// PMP checks, with Smepmp, of an aligned fetch of 64 bits and of a data access. Each 32-bit word of
// the fetch gets its own answer. It gives the same answers as three channels of ibex_pmp
// (dv/kudu_pmp_tb.sv compares them), with fewer comparators:
//
// - The words of a fetch differ only in address bit 2. The bits above it are compared once.
// - A TOR region starts at the address of the entry before it. An access is at or above that if it
//   isn't below it, which that entry's own comparator says.

module kudu_pmp
  import ibex_pkg::*;
#(
  parameter int unsigned DmBaseAddr     = 32'h0001_0000,
  parameter int unsigned DmAddrMask     = 32'h0000_0FFF,
  // 0 = 4 bytes, 1 = 8 bytes, 2 = 16 bytes, etc.
  parameter int unsigned PMPGranularity = 0,
  parameter int unsigned PMPNumRegions  = 16
) (
  input  pmp_cfg_t              csr_pmp_cfg_i [PMPNumRegions],
  input  logic [PMP_ADDR_MSB:0] csr_pmp_addr_i[PMPNumRegions],
  input  pmp_mseccfg_t          csr_pmp_mseccfg_i,
  input  logic                  debug_mode_i,

  input  priv_lvl_e             fetch_priv_mode_i,
  input  logic [31:3]           fetch_addr_i,
  output logic [1:0]            fetch_err_o,

  input  priv_lvl_e             data_priv_mode_i,
  input  logic [31:0]           data_addr_i,
  input  logic                  data_we_i,
  output logic                  data_err_o
);

  // The lowest address bit that counts, and the lowest one that is the same for a fetch's two words
  localparam int unsigned AddrLsb  = PMPGranularity + PMP_ADDR_LSB;
  localparam int unsigned FetchLsb = (AddrLsb > 3) ? AddrLsb : 3;

  ///////////
  // Rules //
  ///////////

  // With MSECCFG.MML
  function automatic logic mml_perm_check(pmp_cfg_t cfg, pmp_req_e req_type, priv_lvl_e priv_mode,
                                          logic permission_check);
    logic result = 1'b0;
    logic unused_cfg = |cfg.mode;

    if (!cfg.read && cfg.write) begin
      // Special-case shared regions where R = 0, W = 1
      unique case ({cfg.lock, cfg.exec})
        // Read/write in M, read only in S/U
        2'b00: result = (req_type == PMP_ACC_READ) |
                        ((req_type == PMP_ACC_WRITE) & (priv_mode == PRIV_LVL_M));
        // Read/write in M/S/U
        2'b01: result = (req_type == PMP_ACC_READ) | (req_type == PMP_ACC_WRITE);
        // Execute only in M/S/U
        2'b10: result = (req_type == PMP_ACC_EXEC);
        // Read/execute in M, execute only in S/U
        2'b11: result = (req_type == PMP_ACC_EXEC) |
                        ((req_type == PMP_ACC_READ) & (priv_mode == PRIV_LVL_M));
        default: ;
      endcase
    end else if (cfg.read & cfg.write & cfg.exec & cfg.lock) begin
      // Special-case shared read only region when R = 1, W = 1, X = 1, L = 1
      result = (req_type == PMP_ACC_READ);
    end else begin
      // Otherwise use the basic permission check. Permission is always denied if in S/U mode and L
      // is set or if in M mode and L is unset.
      result = permission_check & ((priv_mode == PRIV_LVL_M) ? cfg.lock : ~cfg.lock);
    end
    return result;
  endfunction

  function automatic logic perm_check(logic mml, pmp_cfg_t cfg, pmp_req_e req_type,
                                      priv_lvl_e priv_mode);
    logic permission_check = ((req_type == PMP_ACC_EXEC)  & cfg.exec) |
                             ((req_type == PMP_ACC_WRITE) & cfg.write) |
                             ((req_type == PMP_ACC_READ)  & cfg.read);
    if (mml) return mml_perm_check(cfg, req_type, priv_mode, permission_check);
    // Without MSECCFG.MML: in M-mode, a region with the L-bit clear allows everything.
    return permission_check | ((priv_mode == PRIV_LVL_M) & ~cfg.lock);
  endfunction

  function automatic logic access_fault_check(pmp_mseccfg_t mseccfg, pmp_req_e req_type,
                                              priv_lvl_e priv_mode,
                                              logic [PMPNumRegions-1:0] match,
                                              logic [PMPNumRegions-1:0] perm);
    // When MSECCFG.MMWP is set default deny always, otherwise allow for M-mode, deny for other
    // modes. Also deny unmatched for M-mode when MSECCFG.MML is set and request type is EXEC.
    logic access_fail = mseccfg.mmwp | (priv_mode != PRIV_LVL_M) |
                        (mseccfg.mml & (req_type == PMP_ACC_EXEC));
    logic matched = 1'b0;
    logic unused_rlb = mseccfg.rlb;  // Only for writes to the CSRs

    // The lowest-numbered PMP entry which matches an address determines accessibility
    for (int unsigned r = 0; r < PMPNumRegions; r++) begin
      if (!matched && match[r]) begin
        access_fail = ~perm[r];
        matched = 1'b1;
      end
    end
    return access_fail;
  endfunction

  // According to Section A.2 of the RISC-V Debug Specification, the PMP must not disallow fetches,
  // loads, or stores in the address range associated with the Debug Module when the hart is in
  // debug mode.
  function automatic logic debug_mode_allowed(logic debug_mode, logic [31:0] addr);
    return debug_mode & ((addr & ~DmAddrMask) == DmBaseAddr);
  endfunction

  ///////////////
  // Addresses //
  ///////////////

  logic [PMP_ADDR_MSB:0]         fetch_addr, data_addr;
  pmp_req_e                      data_type;
  // For the two words of the fetch, and for the data access: below the entry's address, equal to it
  // under the mask of its mode, and in the region
  logic [PMPNumRegions-1:0]      fetch_lt[2], fetch_eq[2], fetch_match[2];
  logic [PMPNumRegions-1:0]      data_lt, data_eq, data_match;
  logic [PMPNumRegions-1:0]      fetch_perm, data_perm;

  assign fetch_addr = {2'b00, fetch_addr_i, 3'b000};
  assign data_addr  = {2'b00, data_addr_i};
  assign data_type  = data_we_i ? PMP_ACC_WRITE : PMP_ACC_READ;

  for (genvar r = 0; r < PMPNumRegions; r++) begin : gen_regions
    logic [PMP_ADDR_MSB:AddrLsb]  mask;
    logic [PMP_ADDR_MSB:FetchLsb] pair_diff;
    logic [PMP_ADDR_MSB:AddrLsb]  data_diff;
    logic                         pair_lt, pair_eq;
    logic                         tor, na;

    assign tor = (csr_pmp_cfg_i[r].mode == PMP_MODE_TOR);
    assign na  = (csr_pmp_cfg_i[r].mode == PMP_MODE_NA4) |
                 (csr_pmp_cfg_i[r].mode == PMP_MODE_NAPOT);

    // NAPOT leaves out the entry's trailing ones and the zero above them: addr = yyyy 0111 gives
    // mask = 1111 0000.
    for (genvar b = AddrLsb; b <= PMP_ADDR_MSB; b++) begin : gen_mask
      if (b == AddrLsb && PMPGranularity == 0) begin : gen_bit2
        assign mask[b] = (csr_pmp_cfg_i[r].mode != PMP_MODE_NAPOT);
      end else begin : gen_others
        // With a granularity over 4 bytes, the entry's bits below it count here too.
        localparam int unsigned OnesLsb = (PMPGranularity == 0) ? PMP_ADDR_LSB : PMPGranularity + 1;
        assign mask[b] = (csr_pmp_cfg_i[r].mode != PMP_MODE_NAPOT) |
                         ~&csr_pmp_addr_i[r][b-1:OnesLsb];
      end
    end

    assign pair_lt   = fetch_addr[PMP_ADDR_MSB:FetchLsb] < csr_pmp_addr_i[r][PMP_ADDR_MSB:FetchLsb];
    assign pair_diff = fetch_addr[PMP_ADDR_MSB:FetchLsb] ^ csr_pmp_addr_i[r][PMP_ADDR_MSB:FetchLsb];
    assign pair_eq   = ((pair_diff & mask[PMP_ADDR_MSB:FetchLsb]) == '0);
    if (PMPGranularity == 0) begin : gen_words
      // The entry's bit 2 says which word it begins or ends at.
      assign fetch_lt[0][r] = pair_lt | ((pair_diff == '0) & csr_pmp_addr_i[r][2]);
      assign fetch_lt[1][r] = pair_lt;
      assign fetch_eq[0][r] = pair_eq & (~mask[2] | ~csr_pmp_addr_i[r][2]);
      assign fetch_eq[1][r] = pair_eq & (~mask[2] | csr_pmp_addr_i[r][2]);
    end else begin : gen_pairs
      assign fetch_lt[0][r] = pair_lt;
      assign fetch_lt[1][r] = pair_lt;
      assign fetch_eq[0][r] = pair_eq;
      assign fetch_eq[1][r] = pair_eq;
    end
    assign data_lt[r] = data_addr[PMP_ADDR_MSB:AddrLsb] < csr_pmp_addr_i[r][PMP_ADDR_MSB:AddrLsb];
    assign data_diff  = data_addr[PMP_ADDR_MSB:AddrLsb] ^ csr_pmp_addr_i[r][PMP_ADDR_MSB:AddrLsb];
    assign data_eq[r] = ((data_diff & mask) == '0);

    // The first entry's TOR region starts at 0.
    if (r == 0) begin : gen_first
      assign fetch_match[0][r] = (na & fetch_eq[0][r]) | (tor & fetch_lt[0][r]);
      assign fetch_match[1][r] = (na & fetch_eq[1][r]) | (tor & fetch_lt[1][r]);
      assign data_match[r]     = (na & data_eq[r])     | (tor & data_lt[r]);
    end else begin : gen_others
      assign fetch_match[0][r] = (na & fetch_eq[0][r]) | (tor & fetch_lt[0][r] & ~fetch_lt[0][r-1]);
      assign fetch_match[1][r] = (na & fetch_eq[1][r]) | (tor & fetch_lt[1][r] & ~fetch_lt[1][r-1]);
      assign data_match[r]     = (na & data_eq[r])     | (tor & data_lt[r] & ~data_lt[r-1]);
    end

    assign fetch_perm[r] = perm_check(csr_pmp_mseccfg_i.mml, csr_pmp_cfg_i[r], PMP_ACC_EXEC,
                                      fetch_priv_mode_i);
    assign data_perm[r]  = perm_check(csr_pmp_mseccfg_i.mml, csr_pmp_cfg_i[r], data_type,
                                      data_priv_mode_i);

    // Address bits below the granularity don't count.
    logic unused_addr;
    assign unused_addr = ^csr_pmp_addr_i[r][AddrLsb-1:0];
  end

  /////////////
  // Answers //
  /////////////

  for (genvar w = 0; w < 2; w++) begin : gen_fetch_err
    assign fetch_err_o[w] = ~debug_mode_allowed(debug_mode_i, fetch_addr[31:0]) &
                            access_fault_check(csr_pmp_mseccfg_i, PMP_ACC_EXEC, fetch_priv_mode_i,
                                               fetch_match[w], fetch_perm);
  end
  assign data_err_o = ~debug_mode_allowed(debug_mode_i, data_addr[31:0]) &
                      access_fault_check(csr_pmp_mseccfg_i, data_type, data_priv_mode_i,
                                         data_match, data_perm);

endmodule
