# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Place and route for a main clock period that is 0.3 ns shorter than the real one. Vivado stops
# improving the timing once it is met, so without this a build can end with almost nothing to spare.
# vivado_hook_post_route_phys_opt_design_pre.tcl takes the margin off again.
set_clock_uncertainty -setup 0.3 [get_clocks clk_main]
