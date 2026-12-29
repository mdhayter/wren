# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# More effort for timing than Vivado's default, in optimization, placement and routing. The main clock
# is close to what the part can do, and most of the longest paths' delay is routing.
set_property STEPS.OPT_DESIGN.ARGS.DIRECTIVE Explore [get_runs impl_1]
# cactuswren needs its logic spread out: with ExtraPostPlacementOpt it missed its clock by 0.5 ns, or
# just met it. The project's name has the chip's name in it (the top isn't set yet when this runs).
if {[string match "*cactuswren*" [current_project]]} {
  set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE AltSpreadLogic_medium [get_runs impl_1]
} else {
  set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE ExtraPostPlacementOpt [get_runs impl_1]
}
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]
set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]

# The router's result varies by up to 1 ns for the same placement. This step repairs the paths that it
# leaves too long, so the hook that checks the timing has to come after it, not after the router
# (vivado_setup_hooks.tcl, which must come before this file).
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.TCL.POST \
  [get_property STEPS.ROUTE_DESIGN.TCL.POST [get_runs impl_1]] [get_runs impl_1]
set_property STEPS.ROUTE_DESIGN.TCL.POST "" [get_runs impl_1]

# A margin on the main clock during placement and routing; see the first of these two hooks.
set_property STEPS.PLACE_DESIGN.TCL.PRE "[pwd]/vivado_hook_place_design_pre.tcl" [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.TCL.PRE \
  "[pwd]/vivado_hook_post_route_phys_opt_design_pre.tcl" [get_runs impl_1]
