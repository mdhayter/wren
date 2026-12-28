# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Take off the margin that vivado_hook_place_design_pre.tcl put on the main clock, so that the last
# repair, the timing report and the timing check are about the real clock.
set_clock_uncertainty -setup 0 [get_clocks clk_main]
