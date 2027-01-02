// Copyright lowRISC contributors (OpenTitan project).
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
${gencmd}
## Copied (and modified) from hw/top_egret/templates/chiplevel.sv.tpl, which
## top_scafi_deprecated shares. Wren has its own, since the chip level is
## specific to the board: each target names a board in util/wren_boards.py
## (Digilent Genesys 2: genesys2; Digilent Nexys Video: nexysvideo). The longer
## text that depends on the board (USB, VADJ) is in sections of its own at the end
## of this file, called from the module.
<%
import re
import topgen.lib as lib
import wren_boards
from copy import deepcopy
from types import SimpleNamespace

# The boards are in util/wren_boards.py, which regen.sh puts on the Python path.
assert target["name"] in wren_boards.BOARDS, f"no board for target {target['name']} in wren_boards"
board = wren_boards.BOARDS[target["name"]]
assert board["clk_in_mhz"] * board["clk_fb_mult"] == wren_boards.VCO_MHZ

rv_core = lib.find_rv_core(top["module"])["name"]
main_divide = board["main_divide"][rv_core]

# The configuration, as the sections at the end of this file (<%def>) take it:
# they can't see this block's variables.
cfg = SimpleNamespace()

# The main clock, and the TUSB1210 bridge's counts on it (RESETB 1.6 us, watchdog 2 ms).
cfg.main_mhz = wren_boards.VCO_MHZ / main_divide
cfg.bridge_reset_cycles = round(1.6 * cfg.main_mhz)
cfg.bridge_timeout_cycles = round(2000 * cfg.main_mhz)

# VADJ: SET_VADJ's code for the voltage, and the sequence's counts on the main
# clock (VADJ_EN low for 1 ms, SET_VADJ changed halfway through it, then the
# chip held in reset for 30 ms more while the regulator's soft start brings VADJ
# up).
cfg.vadj_mv = board["vadj_mv"]
if cfg.vadj_mv is not None:
  cfg.set_vadj = {1200: 0, 1800: 1, 2500: 2, 3300: 3}[cfg.vadj_mv]
  cfg.vadj_set_cycles = round(500 * cfg.main_mhz)
  cfg.vadj_enable_cycles = round(1000 * cfg.main_mhz)
  cfg.vadj_ready_cycles = round(31000 * cfg.main_mhz)

# USB: the USB host's controller (usb_ohci or usb_ehci), its ports (the top's
# NumPorts) and who uses the TUSB1210.
cfg.ohci = wren_boards.USB_HOST == "usb_ohci"
host = next(m for m in top["module"] if m["type"] == wren_boards.USB_HOST)
host_phys = board["usb_host"][wren_boards.USB_HOST]
cfg.host_ports = int(host["param_decl"]["NumPorts"])
assert board["usbdev"] in (["pmod"], ["pmod", "tusb1210"]), "no such choice of PHYs for usbdev"
assert len(host_phys) == cfg.host_ports, \
  "usb_host needs an entry for each of the controller's ports"
assert set(host_phys) <= {"tusb1210", "pmod", None}, "no such PHY for a USB host port"
assert "tusb1210" not in host_phys[1:], "only the USB host's port 0 can be on the TUSB1210"
cfg.host_tusb = host_phys[0] == "tusb1210"
assert cfg.ohci or not cfg.host_tusb, "usb_ehci can't use the TUSB1210 yet"
# usbdev has a choice of PHY (the USB_PHY_SEL strap).
cfg.phy_sel = "tusb1210" in board["usbdev"]
assert not (cfg.host_tusb and cfg.phy_sel), "the TUSB1210 is the USB host's or usbdev's, not both"
cfg.tusb = cfg.host_tusb or cfg.phy_sel
assert cfg.tusb == wren_boards.uses_tusb1210(target["name"])
assert board["tusb1210"] or not cfg.tusb, "a USB role on the TUSB1210 needs one on the board"

# The USB host's ports of a kind, as a range of its port vectors.
def host_range(kind):
  ports = [i for i, k in enumerate(host_phys) if k == kind]
  if not ports:
    return None
  lo, hi = ports[0], ports[-1]
  assert ports == list(range(lo, hi + 1)), \
    "all USB host ports of the same kind must be on neighbouring ports"
  # sel: the part select on a vector of all the ports ("" for the whole of it)
  return SimpleNamespace(lo=lo, hi=hi, sel="" if len(ports) == cfg.host_ports else f"[{hi}:{lo}]")

cfg.host_pmod = host_range("pmod")
cfg.host_none = host_range(None)

# usb_ohci's PHY clock, one for all its ports, and its frequency (the block
# picks a netlist by it): the TUSB1210's 60 MHz ULPI_CLK if a port is on it,
# otherwise the 48 MHz usb clock from clkgen.
ohci_phy_clk = "clk_ulpi" if cfg.host_tusb else "clk_ohci_48mhz"
ohci_phy_mhz = 60 if cfg.host_tusb else 48

# Provide shortcuts for some commonly used variables
pinmux = top['pinmux']
pinout = top['pinout']

def get_dio_sig(pinmux: {}, pad: {}):
  '''Get DIO signal associated with this pad or return None'''
  for sig in pinmux["ios"]:
    if sig["connection"] == "direct" and pad["name"] == sig["pad"]:
      return sig
  else:
    return None

# Modify the pad lists on the fly, based on target config
muxed_pads = []
dedicated_pads = []
k = 0
for pad in pinout["pads"]:
  if pad["connection"] == "muxed":
    if pad["name"] not in target["pinout"]["remove_pads"]:
      muxed_pads.append(pad)
  else:
    k = pad["idx"]
    if pad["name"] not in target["pinout"]["remove_pads"]:
      dedicated_pads.append(pad)

for pad in target["pinout"]["add_pads"]:
  # Since these additional pads have not been elaborated in the merge phase,
  # we need to add their global index here.
  amended_pad = deepcopy(pad)
  amended_pad.update({"idx" : k})
  dedicated_pads.append(pad)
  k += 1

# The boot straps are active low at the board and inverted here, so that
# software and the test ROM see them as active high.
inverted_pads = ["IOC0", "IOC1", "IOC2"]

# IOC7 is usbdev's VBUS sense: the Pmod's pin, or the TUSB1210's VBUS state when
# USB_PHY_SEL selects that PHY.
usb_sense_pad = "IOC7" if cfg.phy_sel else None

# The TAP strap pads are removed; tie the strap to select the rv_dm TAP.
tap1_pad = [s["pad"] for s in target["pinmux"]["special_signals"] if s["name"] == "tap1"][0]
%>\

module chip_${top["name"]}_${target["name"]} #(
  // Path to a VMEM file containing the contents of the boot ROM, which will be
  // baked into the FPGA bitstream.
  parameter BootRomInitFile = ""
) (
% if board["clk_in_diff"]:
  // ${board["clk_in_mhz"]} MHz differential system clock. It goes straight to an IBUFDS, not
  // through the padring.
  input IO_CLK_P,
  input IO_CLK_N,
% else:
  // ${board["clk_in_mhz"]} MHz single-ended system clock. It goes straight to clkgen's MMCM,
  // not through the padring.
  input IO_CLK,
% endif
% if cfg.tusb:
${tusb1210_ports(cfg)}\
% endif
% if cfg.host_pmod:
${host_pmod_ports(cfg)}\
% endif
% if cfg.vadj_mv is not None:

  // The board's VADJ regulator, set to ${"%.1f" % (cfg.vadj_mv / 1000)} V here: it supplies banks
  // 15 and 16 (switches, buttons, Pmod JXADC). Not pads: the chip level owns them.
  output       VADJ_EN,
  output [1:0] SET_VADJ,
% endif

<%
  removed_port_names = []
%>\
  // Dedicated Pads
% for pad in dedicated_pads:
<%
  sig = get_dio_sig(pinmux, pad)
  if pad["name"] in target["pinout"]["remove_ports"]:
    port_comment = "// Removed port: "
    removed_port_names.append(pad["name"])
  else:
    port_comment = ""
  if sig is not None:
    comment = "// Dedicated Pad for {}".format(sig["name"])
  else:
    comment = "// Manual Pad"
%>\
  ${port_comment}${pad["port_type"]} ${pad["name"]}, ${comment}
% endfor

  // Muxed Pads
% for pad in muxed_pads:
<%
  if pad["name"] in target["pinout"]["remove_ports"]:
    port_comment = "// Removed port: "
    removed_port_names.append(pad["name"])
  else:
    port_comment = ""
%>\
  ${port_comment}${pad["port_type"]} ${pad["name"]}${" " if loop.last else ","} // MIO Pad ${pad["idx"]}
% endfor
);

  import top_${top["name"]}_pkg::*;
  import prim_pad_wrapper_pkg::*;

% if target["pinmux"]["special_signals"]:
  ////////////////////////////
  // Special Signal Indices //
  ////////////////////////////

  % for entry in target["pinmux"]["special_signals"]:
<% param_name = (lib.Name.from_snake_case(entry["name"]) +
                 lib.Name(["pad", "idx"])).as_camel_case()
%>\
  localparam int ${param_name} = ${entry["idx"]};
  % endfor
% endif

  // DFT and Debug signal positions in the pinout.
  localparam pinmux_pkg::target_cfg_t PinmuxTargetCfg = '{
    tck_idx:           TckPadIdx,
    tms_idx:           TmsPadIdx,
    trst_idx:          TrstNPadIdx,
    tdi_idx:           TdiPadIdx,
    tdo_idx:           TdoPadIdx,
    tap_strap0_idx:    Tap0PadIdx,
    tap_strap1_idx:    Tap1PadIdx,
    dft_strap0_idx:    Dft0PadIdx,
    dft_strap1_idx:    Dft1PadIdx,
    // TODO: check whether there is a better way to pass these USB-specific params
    usb_dp_idx:        DioUsbdevUsbDp,
    usb_dn_idx:        DioUsbdevUsbDn,
    usb_sense_idx:     MioInUsbdevSense,
    // Pad types for attribute WARL behavior
    dio_pad_type: {
<%
  pad_attr = []
  for sig in list(reversed(top["pinmux"]["ios"])):
    if sig["connection"] != "muxed":
      pad_attr.append((sig['name'], sig["attr"]))
%>\
% for name, attr in pad_attr:
      ${attr}${" " if loop.last else ","} // DIO ${name}
% endfor
    },
    mio_pad_type: {
<%
  pad_attr = []
  for pad in list(reversed(pinout["pads"])):
    if pad["connection"] == "muxed":
      pad_attr.append(pad["type"])
%>\
% for attr in pad_attr:
      ${attr}${" " if loop.last else ","} // MIO Pad ${len(pad_attr) - loop.index - 1}
% endfor
    },
    // Pad scan roles: there is no scan on the FPGA.
    dio_scan_role: {pinmux_reg_pkg::NDioPads{NoScan}},
    mio_scan_role: {pinmux_reg_pkg::NMioPads{NoScan}}
  };

  ////////////////////////
  // Signal definitions //
  ////////////////////////

  % if removed_port_names:
  // Net definitions for removed ports
  % endif
  % for port in removed_port_names:
  wire ${port};
  % endfor

  logic [3:0] mux_iob_sel;

  pad_attr_t [pinmux_reg_pkg::NMioPads-1:0] mio_attr;
  pad_attr_t [pinmux_reg_pkg::NDioPads-1:0] dio_attr;
  logic [pinmux_reg_pkg::NMioPads-1:0] mio_out;
  logic [pinmux_reg_pkg::NMioPads-1:0] mio_oe;
  logic [pinmux_reg_pkg::NMioPads-1:0] mio_in;
  logic [pinmux_reg_pkg::NMioPads-1:0] mio_in_raw;
  // mio_out and mio_oe as the padring gets them (the OLED's pins, the LED debug view)
  logic [pinmux_reg_pkg::NMioPads-1:0] mio_out_board;
  logic [pinmux_reg_pkg::NMioPads-1:0] mio_oe_board;
% if cfg.phy_sel:
  // The USB PHY usbdev uses (1: the TUSB1210), and the TUSB1210's VBUS state
  logic usb_phy_sel;
  logic usb_phy_sense;
% endif
  logic [${len(dedicated_pads)}-1:0]                       dio_in_raw;
  logic [pinmux_reg_pkg::NDioPads-1:0] dio_out;
  logic [pinmux_reg_pkg::NDioPads-1:0] dio_oe;
  logic [pinmux_reg_pkg::NDioPads-1:0] dio_in;

  // Inputs from the padring's muxed pads, in padring order.
  logic [${len(muxed_pads)}-1:0] mio_in_pad;
  logic [${len(muxed_pads)}-1:0] mio_in_raw_pad;

  logic unused_mio_in_raw;
  logic unused_dio_in_raw;
  assign unused_mio_in_raw = ^mio_in_raw;
  assign unused_dio_in_raw = ^dio_in_raw;

  // Manual pads
% for pad in dedicated_pads:
<%
  pad_prefix = pad["name"].lower()
%>\
% if not get_dio_sig(pinmux, pad):
  logic manual_in_${pad_prefix}, manual_out_${pad_prefix}, manual_oe_${pad_prefix};
% endif
% endfor

% for pad in dedicated_pads:
<%
  pad_prefix = pad["name"].lower()
%>\
% if not get_dio_sig(pinmux, pad):
  pad_attr_t manual_attr_${pad_prefix};
% endif
% endfor

  ////////////////////////////////
  // Muxed pad inputs and straps //
  ////////////////////////////////

% for pad in muxed_pads:
  % if pad["name"] in inverted_pads:
  // ${pad["name"]} is a boot strap, active low at the board.
  assign mio_in[${pad["idx"]}] = ~mio_in_pad[${loop.index}];
  assign mio_in_raw[${pad["idx"]}] = ~mio_in_raw_pad[${loop.index}];
  % elif pad["name"] == usb_sense_pad:
  // ${pad["name"]} is usbdev's VBUS sense, from the selected USB PHY.
  assign mio_in[${pad["idx"]}] = usb_phy_sel ? usb_phy_sense : mio_in_pad[${loop.index}];
  assign mio_in_raw[${pad["idx"]}] = usb_phy_sel ? usb_phy_sense : mio_in_raw_pad[${loop.index}];
  % else:
  assign mio_in[${pad["idx"]}] = mio_in_pad[${loop.index}];
  assign mio_in_raw[${pad["idx"]}] = mio_in_raw_pad[${loop.index}];
  % endif
% endfor

% if target["pinout"]["remove_pads"]:
  /////////////////////////
  // Stubbed pad tie-off //
  /////////////////////////

  // Only signals going to non-custom pads need to be tied off.
  logic [${len(pinout["pads"])-1}:0] unused_sig;
% for pad in pinout["pads"]:
  % if pad["connection"] == 'muxed':
    % if pad["name"] in target["pinout"]["remove_pads"]:
      % if pad["name"] == tap1_pad:
  // TAP strap 1 reads 1 and TAP strap 0 reads 0, which selects the rv_dm TAP.
  assign mio_in[${pad["idx"]}] = 1'b1;
      % else:
  assign mio_in[${pad["idx"]}] = 1'b0;
      % endif
  assign mio_in_raw[${pad["idx"]}] = 1'b0;
  assign unused_sig[${loop.index}] = mio_out_board[${pad["idx"]}] ^ mio_oe_board[${pad["idx"]}] ^
                                    (^mio_attr[${pad["idx"]}]);
    % endif
  % else:
    % if pad["name"] in target["pinout"]["remove_pads"]:
<%
    ## Only need to tie off if this is not a custom pad.
    sig = get_dio_sig(pinmux, pad)
    if sig is not None:
      sig_index = lib.get_io_enum_literal(sig, 'dio')
%>\
      % if sig is not None:
  assign dio_in[${lib.get_io_enum_literal(sig, 'dio')}] = 1'b0;
  assign unused_sig[${loop.index}] = dio_out[${sig_index}] ^ dio_oe[${sig_index}] ^
                                    (^dio_attr[${sig_index}]);
      % endif
    % endif
  % endif
% endfor
%endif

  //////////////////////
  // Padring Instance //
  //////////////////////

  ast_pkg::ast_clks_t ast_base_clks;

  padring #(
    // Padring specific counts may differ from pinmux config due
    // to custom, stubbed or added pads.
    .NDioPads(${len(dedicated_pads)}),
    .NMioPads(${len(muxed_pads)}),
    .DioPadType ({
% for pad in list(reversed(dedicated_pads)):
      ${pad["type"]}${" " if loop.last else ","} // ${pad['name']}
% endfor
    }),
    .MioPadType ({
% for pad in list(reversed(muxed_pads)):
      ${pad["type"]}${" " if loop.last else ","} // ${pad['name']}
% endfor
    })
  ) u_padring (
  // This is only used for scan and DFT purposes
    .clk_scan_i   ( 1'b0                  ),
    .scanmode_i   ( prim_mubi_pkg::MuBi4False ),
    .mux_iob_sel_i ( mux_iob_sel ),
    .dio_in_raw_o ( dio_in_raw ),
    // Chip IOs
    .dio_pad_io ({
% for pad in list(reversed(dedicated_pads)):
      ${pad["name"]}${"" if loop.last else ","}
% endfor
    }),

    .mio_pad_io ({
% for pad in list(reversed(muxed_pads)):
      ${pad["name"]}${"" if loop.last else ","}
% endfor
    }),

    // Core-facing
% for port in ["in_o", "out_i", "oe_i", "attr_i"]:
    .dio_${port} ({
  % for pad in list(reversed(dedicated_pads)):
  <%
    sig = get_dio_sig(pinmux, pad)
  %>\
    % if sig is None:
      manual_${port[:-2]}_${pad["name"].lower()}${"" if loop.last else ","}
    % else:
      dio_${port[:-2]}[${lib.get_io_enum_literal(sig, 'dio')}]${"" if loop.last else ","}
    % endif
  % endfor
      }),
% endfor

    .mio_in_o (mio_in_pad),
    .mio_in_raw_o (mio_in_raw_pad),
% for port in ["out_i", "oe_i", "attr_i"]:
<%
    sig_name = 'mio_' + port[:-2] + ('_board' if port in ["out_i", "oe_i"] else '')
    indices = list(reversed(list(pad['idx'] for pad in muxed_pads)))
%>\
    .mio_${port} (${lib.make_bit_concatenation(sig_name, indices, 6)})${"" if loop.last else ","}
% endfor
  );

% if cfg.tusb:
  /////////////////////////////////////////////////
  // USB: Dual USB PMOD (JB 7-10) or the TUSB1210 //
  /////////////////////////////////////////////////
% else:
  ///////////////////////////////////
  // USB: Dual USB PMOD (JB 7-10) //
  ///////////////////////////////////
% endif

  logic usb_dp_pullup_en;
  logic usb_dn_pullup_en;
  logic usb_rx_d;
  logic usb_tx_d;
  logic usb_tx_se0;
  logic usb_tx_use_d_se0;
  logic usb_rx_enable;

% if cfg.tusb:
${tusb1210_straps(cfg)}\
% endif
% if cfg.phy_sel:
${tusb1210_usbdev(cfg)}\
% endif
% if cfg.ohci:
% if cfg.host_tusb:
${tusb1210_host(cfg)}\
% else:
${ohci_clk(cfg)}\
% endif
% if cfg.host_pmod:
${ohci_pmod(cfg)}\
% endif
% if cfg.host_none:
${ohci_none(cfg)}\
% endif
% else:
${ehci_clk(cfg)}\
% if cfg.host_pmod:
${ehci_pmod(cfg)}\
% endif
% if cfg.host_none:
${ehci_none(cfg)}\
% endif
% endif
% if cfg.tusb:
  // ULPI DATA: each bit driven by the bridge or the PHY, as the bridge says.
  for (genvar i = 0; i < 8; i++) begin : gen_ulpi_data
    assign ULPI_DATA[i] = ulpi_data_oe[i] ? ulpi_data_out[i] : 1'bz;
  end

% endif
% if cfg.phy_sel:
${usbdev_pmod_or_tusb1210(cfg)}\
% else:
${usbdev_pmod(cfg)}\
% endif
  // The OLED stays on over a chip reset: its supplies and its reset keep their
  // levels (RES#, VDD#, VBAT#).
  localparam int unsigned OledKeptPads[3] = '{MioPadIoa1, MioPadIoa2, MioPadIoa4};
  logic [2:0] oled_kept_out, oled_kept_oe;
  pin_keeper #(
    .Width(3)
  ) u_oled_keeper (
    .clk_i(clk_aon),
    .out_i({mio_out[MioPadIoa4], mio_out[MioPadIoa2], mio_out[MioPadIoa1]}),
    .oe_i ({mio_oe[MioPadIoa4], mio_oe[MioPadIoa2], mio_oe[MioPadIoa1]}),
    .out_o(oled_kept_out),
    .oe_o (oled_kept_oe)
  );

% if cfg.tusb:
  // LED debug view (SW6 on at reset): LED0-7 show the bridge's debug_o instead
  // of GPIO 0-7. Off for automated tests, since they drive the LEDs.
  localparam int unsigned LedPads[8] = '{
    MioPadIob0, MioPadIob1, MioPadIob2, MioPadIob3,
    MioPadIob6, MioPadIob7, MioPadIob8, MioPadIoc9
  };
% else:
  // No LED debug view without the TUSB1210 bridge.
% endif
  always_comb begin
    mio_out_board = mio_out;
    mio_oe_board  = mio_oe;
    for (int i = 0; i < 3; i++) begin
      mio_out_board[OledKeptPads[i]] = oled_kept_out[i];
      mio_oe_board[OledKeptPads[i]]  = oled_kept_oe[i];
    end
    // The OLED is always selected, so its SCLK must not float.
    mio_out_board[MioPadIoa3] = mio_out[MioPadIoa3] & mio_oe[MioPadIoa3];
    mio_oe_board[MioPadIoa3]  = 1'b1;
% if cfg.tusb:
    if (led_dbg) begin
      for (int i = 0; i < 8; i++) begin
        mio_out_board[LedPads[i]] = usb_phy_debug[i];
        mio_oe_board[LedPads[i]]  = 1'b1;
      end
    end
% endif
  end

  ////////////////////////////
  // Other board connections //
  ////////////////////////////

  // spi_host0's SCK to the configuration flash: CCLK is a dedicated pin, so
  // its pad is removed and the clock goes through STARTUPE2.
  startup_xil7series u_startup (
    .usrcclk_i    (dio_out[DioSpiHost0Sck]),
    .usrcclk_en_i (dio_oe[DioSpiHost0Sck])
  );

  // FT2232H channel A SPI enable (PROG_SPIEN): drive high, as Mocha does.
  assign manual_out_io_spien = 1'b1;
  assign manual_oe_io_spien = 1'b1;
  assign manual_attr_io_spien = '0;

  // PmodUSBUART CTS#: driven low so the host may always send.
  assign manual_out_io_uart1_cts_n = 1'b0;
  assign manual_oe_io_uart1_cts_n = 1'b1;
  assign manual_attr_io_uart1_cts_n = '0;

  // Reset inputs
  assign manual_out_por_n = 1'b0;
  assign manual_oe_por_n = 1'b0;
  assign manual_attr_por_n = '0;
  assign manual_out_io_ftdi_rst_n = 1'b0;
  assign manual_oe_io_ftdi_rst_n = 1'b0;
  assign manual_attr_io_ftdi_rst_n = '0;

  logic unused_manual_in;
  assign unused_manual_in = ^{
    manual_in_io_spien,
    manual_in_io_uart1_cts_n
  };

  //////////////////////////////////
  // AST - Common for all targets //
  //////////////////////////////////

  // pwrmgr interface
  pwrmgr_pkg::pwr_ast_req_t base_ast_pwr;
  pwrmgr_pkg::pwr_ast_rsp_t ast_base_pwr;

  // assorted ast status
  ast_pkg::ast_pwst_t ast_pwst;
  ast_pkg::ast_pwst_t ast_pwst_h;
  prim_mubi_pkg::mubi4_t ast_init_done;

  // TLUL interface
  tlul_pkg::tl_h2d_t base_ast_bus;
  tlul_pkg::tl_d2h_t ast_base_bus;

  // synchronization clocks / rests
  clkmgr_pkg::clkmgr_out_t clkmgr_aon_clocks;
  rstmgr_pkg::rstmgr_out_t rstmgr_aon_resets;

  // external clock
  logic ext_clk;

  // monitored clock
  logic sck_monitor;

  // observe interface
  logic [7:0] fla_obs;
  ast_pkg::ast_obs_ctrl_t obs_ctrl;

  logic usb_ref_pulse;
  logic usb_ref_val;

  // entropy distribution network
  edn_pkg::edn_req_t ast_edn_edn_req;
  edn_pkg::edn_rsp_t ast_edn_edn_rsp;

  // Flash connections
  prim_mubi_pkg::mubi4_t flash_bist_enable;
  logic flash_power_down_h;
  logic flash_power_ready_h;

  // clock bypass req/ack
  prim_mubi_pkg::mubi4_t io_clk_byp_req;
  prim_mubi_pkg::mubi4_t io_clk_byp_ack;
  prim_mubi_pkg::mubi4_t all_clk_byp_req;
  prim_mubi_pkg::mubi4_t all_clk_byp_ack;
  prim_mubi_pkg::mubi4_t hi_speed_sel;
  prim_mubi_pkg::mubi4_t div_step_down_req;

  // DFT connections
  logic scan_en;
  logic scan_rst_n;
  prim_mubi_pkg::mubi4_t scanmode;
  lc_ctrl_pkg::lc_tx_t dft_en;
  pinmux_pkg::dft_strap_test_req_t dft_strap_test;

  // Debug connections
  logic [ast_pkg::Ast2PadOutWidth-1:0] ast2pinmux;
  logic [ast_pkg::Pad2AstInWidth-1:0] pad2ast;

  // Jitter enable
  prim_mubi_pkg::mubi4_t jen;

  // Memory configuration connections
  ast_pkg::spm_rm_t ast_ram_1p_cfg;
  ast_pkg::spm_rm_t ast_rf_cfg;
  ast_pkg::spm_rm_t ast_rom_cfg;
  ast_pkg::dpm_rm_t ast_ram_2p_fcfg;
  ast_pkg::dpm_rm_t ast_ram_2p_lcfg;

  // The FPGA memories take no configuration, there is no flash macro to power,
  // and only the AON and main power-good signals are used.
  logic unused_ast_sigs;
  assign unused_ast_sigs = ^{
    base_ast_pwr,
    ast_pwst,
    ast_init_done,
    flash_power_down_h,
    flash_power_ready_h,
    ast_ram_1p_cfg,
    ast_rf_cfg,
    ast_rom_cfg,
    ast_ram_2p_fcfg,
    ast_ram_2p_lcfg,
    ast_pwst_h,
    ast2pinmux,
    scan_en,
    scan_rst_n,
    scanmode
  };

  //////////////////////////////////
  // AST - Custom for targets     //
  //////////////////////////////////

<%
  ast = [m for m in top["module"] if m["name"] == "ast"]
  assert(len(ast) == 1)
  ast = ast[0]
%>\

  assign ast_base_pwr.main_pok = ast_pwst.main_pok;

  logic [rstmgr_pkg::PowerDomains-1:0] por_n;
  assign por_n = {ast_pwst.main_pok, ast_pwst.aon_pok};

  assign ext_clk = '0;
  assign pad2ast = '0;

% if board["clk_in_diff"]:
  // ${board["clk_in_mhz"]} MHz differential board clock.
  logic clk_200m;
  IBUFDS u_ibufds_clk (
    .I  (IO_CLK_P),
    .IB (IO_CLK_N),
    .O  (clk_200m)
  );
% endif

  // The reset button (POR_N) and the FT2232H reset (IO_FTDI_RST_N) both reset
  // the chip.
% if cfg.vadj_mv is not None:
  // The reset also waits for VADJ (below).
% endif
% if not cfg.ohci:
  logic clk_usb_60mhz_unbuf;
% endif
  logic clk_main, clk_io, clk_usb_48mhz, clk_aon, rst_n;
% if cfg.vadj_mv is not None:
  logic rst_clkgen_n, mmcm_locked;
% endif
  clkgen_xil7series # (
    .AddClkBuf(0),
    .ClkInPeriodNs(${"%.3f" % (1000 / board["clk_in_mhz"])}),
    .ClkFbMult(${"%.1f" % board["clk_fb_mult"]}),
    .MainDivide(${"%.1f" % main_divide}),
    .IoDivide(${board["io_divide"]})
  ) clkgen (
    .clk_i(${"clk_200m" if board["clk_in_diff"] else "IO_CLK"}),
    .rst_ni(manual_in_por_n),
    .srst_ni(manual_in_io_ftdi_rst_n),
    .clk_main_o(clk_main),
    .clk_io_o(clk_io),
    .clk_48MHz_o(clk_usb_48mhz),
    .clk_60MHz_unbuf_o(${"" if cfg.ohci else "clk_usb_60mhz_unbuf"}),
    .clk_aon_o(clk_aon),
    .rst_no(${"rst_clkgen_n" if cfg.vadj_mv else "rst_n"}),
    .locked_o(${"mmcm_locked" if cfg.vadj_mv else ""})
  );
% if cfg.vadj_mv is not None:
${vadj(cfg)}\
% endif

  logic [31:0] fpga_info;
  usr_access_xil7series u_info (
    .info_o(fpga_info)
  );

  ast_pkg::clks_osc_byp_t clks_osc_byp;
  assign clks_osc_byp = '{
    usb: clk_usb_48mhz,
    sys: clk_main,
    io:  clk_io,
    aon: clk_aon
  };

  ast u_ast (
    // external POR
    .por_ni                ( rst_n ),

    // USB IO Pull-up Calibration Setting
    .usb_io_pu_cal_o       ( ),

    // clocks' oscillator bypass for FPGA
    .clk_osc_byp_i         ( clks_osc_byp ),

    // adc
    .adc_a0_ai             ( '0 ),
    .adc_a1_ai             ( '0 ),

    // Direct short to PAD
    .ast2pad_t0_ao         (  ),
    .ast2pad_t1_ao         (  ),

    // clocks and resets supplied for detection
    .sns_clks_i            ( clkmgr_aon_clocks    ),
    .sns_rsts_i            ( rstmgr_aon_resets    ),
    .sns_spi_ext_clk_i     ( sck_monitor          ),
    // tlul
    .tl_i                  ( base_ast_bus ),
    .tl_o                  ( ast_base_bus ),
    // init done indication
    .ast_init_done_o       ( ast_init_done ),
    // buffered clocks & resets
    % for port, clk in ast["clock_connections"].items():
    .${port} (${clk}),
    % endfor
    % for port, reset in ast["reset_connections"].items():
    .${port} (${lib.get_reset_path(top, reset)}),
    % endfor
    .clk_ast_ext_i         ( ext_clk ),

    // pok test for FPGA
    .vcc_supp_i            ( 1'b1 ),
    .vcaon_supp_i          ( 1'b1 ),
    .vcmain_supp_i         ( 1'b1 ),
    .vioa_supp_i           ( 1'b1 ),
    .viob_supp_i           ( 1'b1 ),
    // pok
    .ast_pwst_o            ( ast_pwst ),
    .ast_pwst_h_o          ( ast_pwst_h ),
    // main regulator
    .main_env_iso_en_i     ( base_ast_pwr.pwr_clamp_env ),
    .main_pd_ni            ( base_ast_pwr.main_pd_n ),
    // pdm control (flash)/otp
    .flash_power_down_h_o  ( flash_power_down_h ),
    .flash_power_ready_h_o ( flash_power_ready_h ),
    .otp_power_seq_i       ( '0 ),
    .otp_power_seq_h_o     ( ),
    // system source clock
    .clk_src_sys_en_i      ( base_ast_pwr.core_clk_en ),
    // need to add function in clkmgr
    .clk_src_sys_jen_i     ( jen ),
    .clk_src_sys_o         ( ast_base_clks.clk_sys  ),
    .clk_src_sys_val_o     ( ast_base_pwr.core_clk_val ),
    // aon source clock
    .clk_src_aon_o         ( ast_base_clks.clk_aon ),
    .clk_src_aon_val_o     ( ast_base_pwr.slow_clk_val ),
    // io source clock
    .clk_src_io_en_i       ( base_ast_pwr.io_clk_en ),
    .clk_src_io_o          ( ast_base_clks.clk_io ),
    .clk_src_io_val_o      ( ast_base_pwr.io_clk_val ),
    .clk_src_io_48m_o      ( div_step_down_req ),
    // usb source clock
    .usb_ref_pulse_i       ( usb_ref_pulse ),
    .usb_ref_val_i         ( usb_ref_val ),
    .clk_src_usb_en_i      ( base_ast_pwr.usb_clk_en ),
    .clk_src_usb_o         ( ast_base_clks.clk_usb ),
    .clk_src_usb_val_o     ( ast_base_pwr.usb_clk_val ),
    // adc: Wren has no adc_ctrl
    .adc_pd_i              ( 1'b1 ),
    .adc_chnsel_i          ( '0 ),
    .adc_d_o               ( ),
    .adc_d_val_o           ( ),
    // rng: Wren has no entropy_src
    .rng_en_i              ( 1'b0 ),
    .rng_fips_i            ( 1'b0 ),
    .rng_val_o             ( ),
    .rng_b_o               ( ),
    // entropy
    .entropy_rsp_i         ( ast_edn_edn_rsp ),
    .entropy_req_o         ( ast_edn_edn_req ),
    // alerts: Wren has no sensor_ctrl
    .alert_rsp_i           ( '0 ),
    .alert_req_o           ( ),
    // dft
    .dft_strap_test_i      ( dft_strap_test   ),
    .lc_dft_en_i           ( dft_en           ),
    .fla_obs_i             ( fla_obs ),
    .otp_obs_i             ( '0 ),
    .otm_obs_i             ( '0 ),
    .usb_obs_i             ( 1'b0 ),
    .obs_ctrl_o            ( obs_ctrl ),
    // pinmux related
    .padmux2ast_i          ( pad2ast    ),
    .ast2padmux_o          ( ast2pinmux ),
    .mux_iob_sel_o         ( mux_iob_sel ),
    .ext_freq_is_96m_i     ( hi_speed_sel ),
    .all_clk_byp_req_i     ( all_clk_byp_req  ),
    .all_clk_byp_ack_o     ( all_clk_byp_ack  ),
    .io_clk_byp_req_i      ( io_clk_byp_req   ),
    .io_clk_byp_ack_o      ( io_clk_byp_ack   ),
    .flash_bist_en_o       ( flash_bist_enable ),
    // Memory configuration connections
    .dpram_rmf_o           ( ast_ram_2p_fcfg ),
    .dpram_rml_o           ( ast_ram_2p_lcfg ),
    .spram_rm_o            ( ast_ram_1p_cfg  ),
    .sprgf_rm_o            ( ast_rf_cfg      ),
    .sprom_rm_o            ( ast_rom_cfg     ),
    // scan
    .dft_scan_md_o         ( scanmode ),
    .scan_shift_en_o       ( scan_en ),
    .scan_reset_no         ( scan_rst_n )
  );

  //////////////////////
  // Top-level design //
  //////////////////////

  // Wren has no alert handler: its alerts go out of the top, and nothing
  // receives them here.
  prim_alert_pkg::alert_tx_t [NOutgoingAlertsWren-1:0] outgoing_alert_tx;
  prim_mubi_pkg::mubi4_t [NOutgoingLpgsWren-1:0] outgoing_lpg_cg_en, outgoing_lpg_rst_en;
  logic unused_outgoing_alerts;
  assign unused_outgoing_alerts = ^{outgoing_alert_tx, outgoing_lpg_cg_en, outgoing_lpg_rst_en};

  top_${top["name"]} #(
    .RomCtrlBootRomInitFile(BootRomInitFile),
% if rv_core == "rv_core_ibex":
    .RvCoreIbexRegFile(ibex_pkg::RegFileFPGA),
% endif
    .SramCtrlMainInstrExec(1),
% if cfg.ohci:
    .UsbOhciPhyClkMhz(${ohci_phy_mhz}),
% endif
    .PinmuxAonTargetCfg(PinmuxTargetCfg)
  ) top_${top["name"]} (
    .por_n_i                      ( por_n                 ),
    .clk_main_i                   ( ast_base_clks.clk_sys ),
    .clk_io_i                     ( ast_base_clks.clk_io  ),
    .clk_usb_i                    ( ast_base_clks.clk_usb ),
    .clk_aon_i                    ( ast_base_clks.clk_aon ),
    .clks_ast_o                   ( clkmgr_aon_clocks     ),
    .clk_main_jitter_en_o         ( jen                   ),
    .rsts_ast_o                   ( rstmgr_aon_resets     ),
    .sck_monitor_o                ( sck_monitor           ),
    .pwrmgr_ast_req_o             ( base_ast_pwr          ),
    .pwrmgr_ast_rsp_i             ( ast_base_pwr          ),
    .usb_dp_pullup_en_o           ( usb_dp_pullup_en      ),
    .usb_dn_pullup_en_o           ( usb_dn_pullup_en      ),
    .usbdev_usb_rx_d_i            ( usb_rx_d              ),
    .usbdev_usb_tx_d_o            ( usb_tx_d              ),
    .usbdev_usb_tx_se0_o          ( usb_tx_se0            ),
    .usbdev_usb_tx_use_d_se0_o    ( usb_tx_use_d_se0      ),
    .usbdev_usb_rx_enable_o       ( usb_rx_enable         ),
    .usbdev_usb_ref_val_o         ( usb_ref_val           ),
    .usbdev_usb_ref_pulse_o       ( usb_ref_pulse         ),
    .ast_tl_req_o                 ( base_ast_bus          ),
    .ast_tl_rsp_i                 ( ast_base_bus          ),
    .ast_edn_req_i                ( ast_edn_edn_req       ),
    .ast_edn_rsp_o                ( ast_edn_edn_rsp       ),
    .ast_lc_dft_en_o              ( dft_en                ),
    .obs_ctrl_i                   ( obs_ctrl              ),
    .flash_bist_enable_i          ( flash_bist_enable     ),
    .flash_power_down_h_i         ( 1'b0                  ),
    .flash_power_ready_h_i        ( 1'b1                  ),
    .flash_obs_o                  ( fla_obs               ),
    .io_clk_byp_req_o             ( io_clk_byp_req        ),
    .io_clk_byp_ack_i             ( io_clk_byp_ack        ),
    .all_clk_byp_req_o            ( all_clk_byp_req       ),
    .all_clk_byp_ack_i            ( all_clk_byp_ack       ),
    .hi_speed_sel_o               ( hi_speed_sel          ),
    .div_step_down_req_i          ( div_step_down_req     ),
    .fpga_info_i                  ( fpga_info             ),
% if cfg.ohci:
% if cfg.host_tusb:
    // USB host: port 0 on the TUSB1210 bridge; its PHY side on ULPI_CLK.
% else:
    // USB host: no port on a PHY; its PHY side on clkgen's 48 MHz.
% endif
    .usb_ohci_usb_tx_dp_o         ( ohci_tx_dp            ),
    .usb_ohci_usb_tx_dn_o         ( ohci_tx_dn            ),
    .usb_ohci_usb_tx_oe_o         ( ohci_tx_oe            ),
    .usb_ohci_usb_rx_dp_i         ( ohci_rx_dp            ),
    .usb_ohci_usb_rx_dn_i         ( ohci_rx_dn            ),
    .usb_ohci_usb_power_o         ( ohci_power            ),
    .usb_ohci_usb_overcurrent_i   ( ohci_overcurrent      ),
    .clk_ohci_phy_i               ( ${ohci_phy_clk.ljust(22)}),
    // Active low, though topgen names an unmanaged reset rst_<name>_i. The
    // enables are for an alert handler's low-power groups (Wren has none): the
    // clock is never gated; the reset is on while the PHY side is held.
    .cg_en_ohci_phy_i             ( prim_mubi_pkg::MuBi4False ),
    .rst_ohci_phy_i               ( rst_ohci_phy_n        ),
    .rst_en_ohci_phy_i            ( prim_mubi_pkg::mubi4_bool_to_mubi(!rst_ohci_phy_n) ),
% else:
    // USB host: its PHY side on clkgen's 60 MHz.
    .usb_ehci_utmi_req_o          ( ehci_utmi_req         ),
    .usb_ehci_utmi_rsp_i          ( ehci_utmi_rsp         ),
    .usb_ehci_utmi_rst_n_o        ( ehci_utmi_rst_n       ),
    .usb_ehci_phy_reg_req_o       ( ehci_phy_reg_req      ),
    .usb_ehci_phy_reg_rsp_i       ( ehci_phy_reg_rsp      ),
    .usb_ehci_usb_overcurrent_i   ( ehci_overcurrent      ),
    .clk_ehci_phy_i               ( clk_ehci_60mhz        ),
    // Active low, though topgen names an unmanaged reset rst_<name>_i. The
    // enables are for an alert handler's low-power groups (Wren has none): the
    // clock is never gated; the reset is on while the PHY side is held.
    .cg_en_ehci_phy_i             ( prim_mubi_pkg::MuBi4False ),
    .rst_ehci_phy_i               ( rst_ehci_phy_n        ),
    .rst_en_ehci_phy_i            ( prim_mubi_pkg::mubi4_bool_to_mubi(!rst_ehci_phy_n) ),
% endif
    .dft_strap_test_o             ( dft_strap_test        ),

    // Outgoing alerts
    .outgoing_alert_wren_tx_o     ( outgoing_alert_tx     ),
    .outgoing_alert_wren_rx_i     ( {NOutgoingAlertsWren{prim_alert_pkg::ALERT_RX_DEFAULT}} ),
    .outgoing_lpg_cg_en_wren_o    ( outgoing_lpg_cg_en    ),
    .outgoing_lpg_rst_en_wren_o   ( outgoing_lpg_rst_en   ),

    // Multiplexed I/O
    .mio_in_i        ( mio_in   ),
    .mio_out_o       ( mio_out  ),
    .mio_oe_o        ( mio_oe   ),

    // Dedicated I/O
    .dio_in_i        ( dio_in   ),
    .dio_out_o       ( dio_out  ),
    .dio_oe_o        ( dio_oe   ),

    // Pad attributes
    .mio_attr_o      ( mio_attr      ),
    .dio_attr_o      ( dio_attr      ),

    // Memory attributes
    .ram_1p_cfg_i    ( '0 ),
    .spi_ram_2p_cfg_i( '0 ),
    .usb_ram_1p_cfg_i( '0 ),
    .rom_cfg_i       ( '0 ),

    // DFT signals
    .dft_hold_tap_sel_i ( '0               ),
    .scan_rst_ni        ( 1'b1             ),
    .scan_en_i          ( 1'b0             ),
    .scanmode_i         ( prim_mubi_pkg::MuBi4False )
  );

endmodule : chip_${top["name"]}_${target["name"]}
##
## The sections for USB and VADJ, in the order of their use above. Each
## takes the configuration (cfg, made at the top of this file).
##
## The TUSB1210's ports, whichever role uses it.
<%def name="tusb1210_ports(cfg)">\

% if cfg.host_tusb:
  // TI TUSB1210 ULPI PHY, the USB host's port 0 (usb_ohci), used through its
  // 6-pin serial mode by usb_ulpi_fs_serial in its host role. The device goes in
  // the USB-A connector J7 (JP1 and JP2 closed: the board's VBUS switch on
  // CPEN; nothing in the USB OTG connector J6, which shares D+ and D-). Not
  // pads: the chip level owns them.
% else:
  // TI TUSB1210 ULPI PHY on the USB OTG connector (J6), used through its 6-pin
  // serial mode by usb_ulpi_fs_serial. Not pads: the chip level owns them.
% endif
  input        ULPI_CLK,
  inout  [7:0] ULPI_DATA,
  input        ULPI_DIR,
  input        ULPI_NXT,
  output       ULPI_STP,
  output       ULPI_RESET_N,
  // FT2232H channel A ADBUS6: which USB PHY usbdev uses, latched at reset
  // (low, or not driven: the Dual USB PMOD; high: the TUSB1210). Unused when
  // the TUSB1210 is the USB host's.
  input        USB_PHY_SEL,
  // The board's USB-A VBUS switch's overcurrent flag (VBUSOC, active low).
  // Unused unless the TUSB1210 is the USB host's.
  input        USB_VBUSOC_N,
</%def>\
## The ports for the USB host on a USB-A Pmod, numbered as the controller's.
<%def name="host_pmod_ports(cfg)">\

  // The USB host's ports on a USB-A Pmod (the PMOD-USBHOST: port 0 its upper
  // USB-A, port 1, if there is one, its lower): D+ and D- on the FPGA's own pins, no PHY. Not
  // pads: the chip level owns them.
  inout  [${cfg.host_pmod.hi}:${cfg.host_pmod.lo}] USB_HOST_DP,
  inout  [${cfg.host_pmod.hi}:${cfg.host_pmod.lo}] USB_HOST_DN,
</%def>\
## The straps, sampled at reset: the LED debug view and usbdev's PHY.
<%def name="tusb1210_straps(cfg)">\
% if cfg.phy_sel:
  // USB_PHY_SEL and SW6 (IOC12, the LED debug view) are sampled while the chip is
  // in reset and held until the next reset, so they can't change under a test.
  // clk_main runs during reset (rst_n includes the PLL's lock).
% else:
  // SW6 (IOC12, the LED debug view) is sampled while the chip is in reset and
  // held until the next reset, so it can't change under a test. clk_main runs
  // during reset (rst_n includes the PLL's lock).
% endif
  logic rst_main_n;
  prim_rst_sync #(
    .ActiveHigh (1'b0),
    .SkipScan   (1'b1)
  ) u_rst_main_sync (
    .clk_i       (clk_main),
    .d_i         (rst_n),
    .q_o         (rst_main_n),
    .scan_rst_ni (1'b1),
    .scanmode_i  (prim_mubi_pkg::MuBi4False)
  );

% if cfg.phy_sel:
  logic usb_phy_sel_sync, led_dbg_sync, led_dbg;
  prim_flop_2sync #(
    .Width (2)
  ) u_strap_sync (
    .clk_i  (clk_main),
    .rst_ni (1'b1),
    .d_i    ({USB_PHY_SEL, mio_in[MioPadIoc12]}),
    .q_o    ({usb_phy_sel_sync, led_dbg_sync})
  );
  // No reset: FPGA flops start at 0 (the Pmod, no LED debug) at configuration.
  always_ff @(posedge clk_main) begin
    if (!rst_main_n) begin
      usb_phy_sel <= usb_phy_sel_sync;
      led_dbg     <= led_dbg_sync;
    end
  end
% else:
  logic led_dbg_sync, led_dbg;
  prim_flop_2sync #(
    .Width (1)
  ) u_strap_sync (
    .clk_i  (clk_main),
    .rst_ni (1'b1),
    .d_i    (mio_in[MioPadIoc12]),
    .q_o    (led_dbg_sync)
  );
  // No reset: FPGA flops start at 0 (no LED debug) at configuration.
  always_ff @(posedge clk_main) begin
    if (!rst_main_n) begin
      led_dbg <= led_dbg_sync;
    end
  end
% endif

</%def>\
## The TUSB1210 bridge for the USB host's port 0, with the OHCI's signals and its
## PHY clock's reset.
<%def name="tusb1210_host(cfg)">\
  // The TUSB1210 bridge in its host role, for usb_ohci's port 0: RESETB and the
  // watchdog on clk_main (${"%g" % cfg.main_mhz} MHz; ResetRefCycles: 1.6 us,
  // TimeoutRefCycles: 2 ms). DropTxEcho: the OHCI would decode its own
  // transmission's echo.
${tusb1210_clk(cfg)}\
  logic [${cfg.host_ports - 1}:0] ohci_tx_dp, ohci_tx_dn, ohci_tx_oe, ohci_rx_dp, ohci_rx_dn;
  logic [${cfg.host_ports - 1}:0] ohci_power, ohci_overcurrent;
  logic       usb_vbus_fault;
  usb_ulpi_fs_serial #(
    .Host             (1'b1),
    .DropTxEcho       (1'b1),
    .ResetRefCycles   (${cfg.bridge_reset_cycles}),
    .TimeoutRefCycles (${cfg.bridge_timeout_cycles})
  ) u_usb_ulpi_fs_serial (
    .clk_ref_i          (clk_main),
    .rst_ref_ni         (rst_main_n),
    .en_i               (1'b1),
    .ulpi_clk_i         (clk_ulpi),
    .ulpi_rst_no        (ULPI_RESET_N),
    .ulpi_data_i        (ULPI_DATA),
    .ulpi_data_o        (ulpi_data_out),
    .ulpi_data_oe_o     (ulpi_data_oe),
    .ulpi_dir_i         (ULPI_DIR),
    .ulpi_nxt_i         (ULPI_NXT),
    .ulpi_stp_o         (ULPI_STP),
    .usb_dp_pullup_en_i (1'b0),
    .usb_vbus_power_i   (ohci_power[0]),
    .usb_tx_use_d_se0_i (1'b0),
    .usb_tx_d_i         (1'b0),
    .usb_tx_se0_i       (1'b0),
    .usb_dp_i           (ohci_tx_dp[0]),
    .usb_dn_i           (ohci_tx_dn[0]),
    .usb_tx_oe_i        (ohci_tx_oe[0]),
    .usb_rx_dp_o        (ohci_rx_dp[0]),
    .usb_rx_dn_o        (ohci_rx_dn[0]),
    .usb_rx_d_o         ( ),
    .usb_sense_o        ( ),
    .usb_vbus_fault_o   (usb_vbus_fault),
    .debug_o            (usb_phy_debug)
  );

  // The OHCI's PHY side runs on ULPI_CLK, which only runs once the PHY is out
  // of reset: hold it in reset until the bridge has set the PHY up
  // (debug_o[6]), and put it back if the bridge loses the PHY. Asserted
  // asynchronously with the chip's reset.
  logic rst_ohci_phy_n;
  prim_flop_2sync #(
    .Width      (1),
    .ResetValue (1'b0)
  ) u_rst_ohci_phy_sync (
    .clk_i  (clk_ulpi),
    .rst_ni (rst_main_n),
    .d_i    (usb_phy_debug[6]),
    .q_o    (rst_ohci_phy_n)
  );

  // Overcurrent: the VBUS switch's flag, or VBUS lost while the port is
  // powered (the bridge). usb_ohci synchronises it.
  assign ohci_overcurrent[0] = !USB_VBUSOC_N || usb_vbus_fault;

</%def>\
## The TUSB1210 bridge for usbdev.
<%def name="tusb1210_usbdev(cfg)">\
  // The TUSB1210 bridge: RESETB and the watchdog on clk_main
  // (${"%g" % cfg.main_mhz} MHz); the PHY stays in reset while the Pmod is
  // selected. ResetRefCycles: 1.6 us, TimeoutRefCycles: 2 ms.
${tusb1210_clk(cfg)}\
  logic       usb_phy_rx_dp, usb_phy_rx_dn, usb_phy_rx_d;
  usb_ulpi_fs_serial #(
    .ResetRefCycles   (${cfg.bridge_reset_cycles}),
    .TimeoutRefCycles (${cfg.bridge_timeout_cycles})
  ) u_usb_ulpi_fs_serial (
    .clk_ref_i          (clk_main),
    .rst_ref_ni         (rst_main_n),
    .en_i               (usb_phy_sel),
    .ulpi_clk_i         (clk_ulpi),
    .ulpi_rst_no        (ULPI_RESET_N),
    .ulpi_data_i        (ULPI_DATA),
    .ulpi_data_o        (ulpi_data_out),
    .ulpi_data_oe_o     (ulpi_data_oe),
    .ulpi_dir_i         (ULPI_DIR),
    .ulpi_nxt_i         (ULPI_NXT),
    .ulpi_stp_o         (ULPI_STP),
    .usb_dp_pullup_en_i (usb_dp_pullup_en),
    .usb_vbus_power_i   (1'b0),
    .usb_tx_use_d_se0_i (usb_tx_use_d_se0),
    .usb_tx_d_i         (usb_tx_d),
    .usb_tx_se0_i       (usb_tx_se0),
    .usb_dp_i           (dio_out[DioUsbdevUsbDp]),
    .usb_dn_i           (dio_out[DioUsbdevUsbDn]),
    .usb_tx_oe_i        (dio_oe[DioUsbdevUsbDp]),
    .usb_rx_dp_o        (usb_phy_rx_dp),
    .usb_rx_dn_o        (usb_phy_rx_dn),
    .usb_rx_d_o         (usb_phy_rx_d),
    .usb_sense_o        (usb_phy_sense),
    .usb_vbus_fault_o   (),
    .debug_o            (usb_phy_debug)
  );

</%def>\
## The PHY's clock, and the bridge's signals common to both roles.
<%def name="tusb1210_clk(cfg)">\
  // The PHY's 60 MHz clock on a global buffer (Vivado doesn't add one for a
  // clock pin driving a few flops, and warns: CKLD-2).
  logic clk_ulpi;
  BUFG u_ulpi_clk_bufg (
    .I (ULPI_CLK),
    .O (clk_ulpi)
  );

  logic [7:0] ulpi_data_out, ulpi_data_oe, usb_phy_debug;
</%def>\
## The USB host's PHY clock and reset when no port is on the TUSB1210, with the
## OHCI's signals.
<%def name="ohci_clk(cfg)">\
% if cfg.host_pmod:
  // The USB host's ports are on a USB-A Pmod on the FPGA's own pins, with no
  // PHY, at full or low speed. Its PHY side runs on clkgen's 48 MHz usb clock,
  // on a global buffer of its own (the AST buffers its copy), and comes out of
  // reset with the chip.
% else:
  // None of the USB host's ports has pins. Its PHY side runs on clkgen's 48 MHz
  // usb clock, on a global buffer of its own (the AST buffers its copy), and
  // comes out of reset with the chip.
% endif
  logic clk_ohci_48mhz, rst_ohci_phy_n;
  BUFG u_ohci_clk_bufg (
    .I (clk_usb_48mhz),
    .O (clk_ohci_48mhz)
  );

  prim_rst_sync #(
    .ActiveHigh (1'b0),
    .SkipScan   (1'b1)
  ) u_rst_ohci_phy_sync (
    .clk_i       (clk_ohci_48mhz),
    .d_i         (rst_n),
    .q_o         (rst_ohci_phy_n),
    .scan_rst_ni (1'b1),
    .scanmode_i  (prim_mubi_pkg::MuBi4False)
  );

  logic [${cfg.host_ports - 1}:0] ohci_tx_dp, ohci_tx_dn, ohci_tx_oe, ohci_power;
  logic [${cfg.host_ports - 1}:0] ohci_rx_dp, ohci_rx_dn, ohci_overcurrent;
</%def>\
## usb_ohci's ports on a USB-A Pmod.
<%def name="ohci_pmod(cfg)">\
  // Each port's D+ and D-, driven while the OHCI transmits on it (its outputs
  // come from flops on clk_ohci_48mhz; the XDC's pull-downs stand in for the
  // host's 15 kohm).
  for (genvar i = ${cfg.host_pmod.lo}; i < ${cfg.host_pmod.hi + 1}; i++) begin : gen_usb_host_port
    assign USB_HOST_DP[i] = ohci_tx_oe[i] ? ohci_tx_dp[i] : 1'bz;
    assign USB_HOST_DN[i] = ohci_tx_oe[i] ? ohci_tx_dn[i] : 1'bz;
  end

  // The OHCI receives straight from the pins, its own transmission included:
  // its receiver ignores the line while its encoder sends, and the round trip
  // through the IOBs is under a clock cycle, as for any simple driver on the
  // pins.
  assign ohci_rx_dp${cfg.host_pmod.sel} = USB_HOST_DP;
  assign ohci_rx_dn${cfg.host_pmod.sel} = USB_HOST_DN;

  // The module switches VBUS on by itself: no power switch, no overcurrent flag.
  assign ohci_overcurrent${cfg.host_pmod.sel} = '0;

  logic unused_ohci_power;
  assign unused_ohci_power = ^ohci_power${cfg.host_pmod.sel};

</%def>\
## usb_ohci's ports without pins.
<%def name="ohci_none(cfg)">\
  // Ports without pins on this board: each sees an empty port (both lines low,
  // SE0) and no overcurrent.
  assign ohci_rx_dp${cfg.host_none.sel} = '0;
  assign ohci_rx_dn${cfg.host_none.sel} = '0;
  assign ohci_overcurrent${cfg.host_none.sel} = '0;

  logic unused_ohci_sigs;
  assign unused_ohci_sigs = ^{ohci_tx_dp${cfg.host_none.sel}, ohci_tx_dn${cfg.host_none.sel},
                              ohci_tx_oe${cfg.host_none.sel}, ohci_power${cfg.host_none.sel}};

</%def>\
## usb_ehci's PHY clock and reset, with its UTMI+ signals.
<%def name="ehci_clk(cfg)">\
  // The USB host's PHY side runs on clkgen's 60 MHz, and comes out of reset with
  // the chip.
  logic clk_ehci_60mhz, rst_ehci_phy_n;
  BUFG u_ehci_clk_bufg (
    .I (clk_usb_60mhz_unbuf),
    .O (clk_ehci_60mhz)
  );

  prim_rst_sync #(
    .ActiveHigh (1'b0),
    .SkipScan   (1'b1)
  ) u_rst_ehci_phy_sync (
    .clk_i       (clk_ehci_60mhz),
    .d_i         (rst_n),
    .q_o         (rst_ehci_phy_n),
    .scan_rst_ni (1'b1),
    .scanmode_i  (prim_mubi_pkg::MuBi4False)
  );

  usb_ehci_pkg::utmi_req_t    [${cfg.host_ports - 1}:0] ehci_utmi_req;
  usb_ehci_pkg::utmi_rsp_t    [${cfg.host_ports - 1}:0] ehci_utmi_rsp;
  usb_ehci_pkg::phy_reg_req_t [${cfg.host_ports - 1}:0] ehci_phy_reg_req;
  usb_ehci_pkg::phy_reg_rsp_t [${cfg.host_ports - 1}:0] ehci_phy_reg_rsp;
  logic [${cfg.host_ports - 1}:0] ehci_utmi_rst_n, ehci_overcurrent;

</%def>\
## usb_ehci's ports on a USB-A Pmod.
<%def name="ehci_pmod(cfg)">\
  // The USB host's ports on a USB-A Pmod, on the FPGA's own pins: the PHY for
  // full and low speed is here. The XDC's pull-downs stand in for the host's
  // 15 kohm.
  for (genvar i = ${cfg.host_pmod.lo}; i < ${cfg.host_pmod.hi + 1}; i++) begin : gen_usb_host_port
    logic tx_oe, tx_dp, tx_dn;
    usb_ehci_fsls_phy u_phy (
      .clk_i         (clk_ehci_60mhz),
      .rst_ni        (ehci_utmi_rst_n[i]),
      .utmi_req_i    (ehci_utmi_req[i]),
      .utmi_rsp_o    (ehci_utmi_rsp[i]),
      .phy_reg_req_i (ehci_phy_reg_req[i]),
      .phy_reg_rsp_o (ehci_phy_reg_rsp[i]),
      .usb_tx_oe_o   (tx_oe),
      .usb_tx_dp_o   (tx_dp),
      .usb_tx_dn_o   (tx_dn),
      .usb_rx_dp_i   (USB_HOST_DP[i]),
      .usb_rx_dn_i   (USB_HOST_DN[i])
    );
    assign USB_HOST_DP[i] = tx_oe ? tx_dp : 1'bz;
    assign USB_HOST_DN[i] = tx_oe ? tx_dn : 1'bz;
  end

  // The module switches VBUS on by itself, and has no overcurrent flag.
  assign ehci_overcurrent${cfg.host_pmod.sel} = '0;

</%def>\
## usb_ehci's ports without pins.
<%def name="ehci_none(cfg)">\
  // Ports without pins on this board: each sees an empty port (SE0) and no
  // overcurrent.
  assign ehci_utmi_rsp${cfg.host_none.sel} = '0;
  assign ehci_phy_reg_rsp${cfg.host_none.sel} = '0;
  assign ehci_overcurrent${cfg.host_none.sel} = '0;

  logic unused_ehci_sigs;
  assign unused_ehci_sigs = ^{ehci_utmi_req${cfg.host_none.sel},
                              ehci_utmi_rst_n${cfg.host_none.sel},
                              ehci_phy_reg_req${cfg.host_none.sel}};

</%def>\
## usbdev on a Pmod alone.
<%def name="usbdev_pmod(cfg)">\
  // usbdev: D+ and D- on the Dual USB PMOD's pads.
  assign dio_in[DioUsbdevUsbDp] = manual_in_usb_p;
  assign manual_out_usb_p = dio_out[DioUsbdevUsbDp];
  assign manual_oe_usb_p = dio_oe[DioUsbdevUsbDp];
  assign manual_attr_usb_p = dio_attr[DioUsbdevUsbDp];

  assign dio_in[DioUsbdevUsbDn] = manual_in_usb_n;
  assign manual_out_usb_n = dio_out[DioUsbdevUsbDn];
  assign manual_oe_usb_n = dio_oe[DioUsbdevUsbDn];
  assign manual_attr_usb_n = dio_attr[DioUsbdevUsbDn];

  // The DP pull-up: a pin on the Pmod (which has no DN pull-up).
  assign manual_out_io_usb_dppullup0 = usb_dp_pullup_en;
  assign manual_oe_io_usb_dppullup0 = 1'b1;
  assign manual_attr_io_usb_dppullup0 = '0;

  // The differential receiver: the Pmod has none.
  assign usb_rx_d = 1'b0;

  logic unused_usb_sigs;
  assign unused_usb_sigs = ^{
    usb_dn_pullup_en,
    usb_rx_enable,
    usb_tx_d,
    usb_tx_se0,
    usb_tx_use_d_se0,
% if cfg.tusb:
    manual_in_io_usb_dppullup0,
    USB_PHY_SEL
% else:
    manual_in_io_usb_dppullup0
% endif
  };

</%def>\
## usbdev on a Pmod or the TUSB1210, by USB_PHY_SEL.
<%def name="usbdev_pmod_or_tusb1210(cfg)">\
  // D+ and D-: the Pmod's pads, or the bridge. On the TUSB1210 path the Pmod's
  // pads are inputs and its pull-up pin drives 0.
  assign dio_in[DioUsbdevUsbDp] = usb_phy_sel ? usb_phy_rx_dp : manual_in_usb_p;
  assign manual_out_usb_p = dio_out[DioUsbdevUsbDp];
  assign manual_oe_usb_p = dio_oe[DioUsbdevUsbDp] && !usb_phy_sel;
  assign manual_attr_usb_p = dio_attr[DioUsbdevUsbDp];

  assign dio_in[DioUsbdevUsbDn] = usb_phy_sel ? usb_phy_rx_dn : manual_in_usb_n;
  assign manual_out_usb_n = dio_out[DioUsbdevUsbDn];
  assign manual_oe_usb_n = dio_oe[DioUsbdevUsbDn] && !usb_phy_sel;
  assign manual_attr_usb_n = dio_attr[DioUsbdevUsbDn];

  // The DP pull-up: a pin on the Pmod (which has no DN pull-up), a register in
  // the TUSB1210 that the bridge writes.
  assign manual_out_io_usb_dppullup0 = usb_dp_pullup_en && !usb_phy_sel;
  assign manual_oe_io_usb_dppullup0 = 1'b1;
  assign manual_attr_io_usb_dppullup0 = '0;

  // The differential receiver: the TUSB1210's RX_RCV; the Pmod has none.
  assign usb_rx_d = usb_phy_sel ? usb_phy_rx_d : 1'b0;

  logic unused_usb_sigs;
  assign unused_usb_sigs = ^{
    usb_dn_pullup_en,
    usb_rx_enable,
    manual_in_io_usb_dppullup0,
    USB_VBUSOC_N
  };

</%def>\
## The VADJ sequence, and the chip's reset held through it.
<%def name="vadj(cfg)">\

  // VADJ: the board's pulls enable it at 1.2 V until the design drives
  // VADJ_EN and SET_VADJ. The reference manual's sequence to change it:
  // disable the regulator (VADJ_EN low), set SET_VADJ, enable it again. A
  // counter on clk_main keeps VADJ_EN low for 1 ms, sets SET_VADJ halfway
  // through, then enables VADJ and holds the chip in reset for 30 ms more,
  // past the regulator's soft start (ADP2384: about 10.5 ms with the board's
  // 56 nF on SS), so software and the straps never see the change. The
  // counter's reset is the MMCM's lock alone, low from configuration until
  // clk_main is stable: the reset button and the FT2232H's reset don't
  // restart it, so VADJ changes once per configuration (or again if the board
  // clock is lost). The I/O standards of banks 15 and 16 (the XDC) are for
  // ${"%.1f" % (cfg.vadj_mv / 1000)} V.
  localparam int unsigned VadjSetCycles    = ${cfg.vadj_set_cycles};
  localparam int unsigned VadjEnableCycles = ${cfg.vadj_enable_cycles};
  localparam int unsigned VadjReadyCycles  = ${cfg.vadj_ready_cycles};
  localparam int unsigned VadjCountW       = $clog2(VadjReadyCycles + 1);

  logic rst_vadj_n;
  prim_rst_sync #(
    .ActiveHigh (1'b0),
    .SkipScan   (1'b1)
  ) u_rst_vadj_sync (
    .clk_i       (clk_main),
    .d_i         (mmcm_locked),
    .q_o         (rst_vadj_n),
    .scan_rst_ni (1'b1),
    .scanmode_i  (prim_mubi_pkg::MuBi4False)
  );

  logic [VadjCountW-1:0] vadj_count_d, vadj_count_q;
  logic vadj_set_d, vadj_set_q, vadj_en_d, vadj_en_q, vadj_ready_d, vadj_ready_q;

  assign vadj_set_d   = vadj_count_q >= VadjCountW'(VadjSetCycles);
  assign vadj_en_d    = vadj_count_q >= VadjCountW'(VadjEnableCycles);
  assign vadj_ready_d = vadj_count_q == VadjCountW'(VadjReadyCycles);
  assign vadj_count_d = vadj_ready_d ? vadj_count_q : vadj_count_q + 1'b1;

  always_ff @(posedge clk_main or negedge rst_vadj_n) begin
    if (!rst_vadj_n) begin
      vadj_count_q <= '0;
      vadj_set_q   <= 1'b0;
      vadj_en_q    <= 1'b0;
      vadj_ready_q <= 1'b0;
    end else begin
      vadj_count_q <= vadj_count_d;
      vadj_set_q   <= vadj_set_d;
      vadj_en_q    <= vadj_en_d;
      vadj_ready_q <= vadj_ready_d;
    end
  end

  assign SET_VADJ = vadj_set_q ? 2'd${cfg.set_vadj} : 2'd0;
  assign VADJ_EN  = vadj_en_q;
  assign rst_n    = rst_clkgen_n & vadj_ready_q;
</%def>\
