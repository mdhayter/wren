# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# vivado -mode batch -source ooc.tcl -tclargs FILE_LIST PART PERIOD_NS   (see run.sh)
# FILE_LIST: a FuseSoC Verilator file list; paths in it are relative to its folder.
lassign $argv list part period
set root [file dirname $list]
set incs {}
set f [open $list]
while {[gets $f line] >= 0} {
  if {[regexp {^\+incdir\+(.*)} $line -> d]} { lappend incs $root/$d
  } elseif {[regexp {^src/.*\.sv$} $line]} { read_verilog -sv $root/$line }
}
close $f
auto_detect_xpm
synth_design -top kudu_fetch_ooc -part $part -mode out_of_context -include_dirs $incs -verilog_define SYNTHESIS -verilog_define FPGA_XILINX
create_clock -name clk -period $period [get_ports clk_i]
set_input_delay -clock clk 2.5 [filter [all_inputs] {NAME != clk_i}]
set_output_delay -clock clk 1.0 [all_outputs]
set_false_path -from [get_ports rst_ni]
opt_design; place_design; phys_opt_design; route_design
report_utilization -file util.rpt
report_utilization -hierarchical -hierarchical_depth 4 -file hier.rpt
report_timing -max_paths 5 -file timing.rpt
puts "DONE $part period $period WNS [get_property SLACK [get_timing_paths]]"
