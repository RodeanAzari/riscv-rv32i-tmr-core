# The DDR build's crossings between the core clock (100 MHz) and MIG's user
# clock (ui_clk, 81.25 MHz) other than the AXI crossing's FIFOs, which are
# in constr/axi_cdc.xdc (rtl/top/arty_a7_ddr_top.sv, make impl DDR=1). Both
# clocks come from the one oscillator, so Vivado derives them as related and
# would time every path between them at their closest edges; each path below
# is asynchronous by design. Read after synthesis (it names synthesized
# cells); syn/impl_arty.tcl fails the run if a search finds nothing, and if
# any timed path between the two clocks is left without an exception.

# The SoC's DDR reset round trip (soc.sv g_ddr): rst_i asserts the
# ui_clk side's synchronizer at once, and that reset asserts the core side's.
# Asynchronous assertion into a reset synchronizer has no timing to meet;
# the release is synchronous in each domain (as constr/accel_cdc.xdc).
set_false_path -to [get_pins -hier -filter {NAME =~ *g_ddr.u_rst_m/sync_q_reg*/PRE}]
set_false_path -to [get_pins -hier -filter {NAME =~ *g_ddr.u_rst_s/sync_q_reg*/PRE}]

# MIG's calibration-complete flag (ui_clk) joins the button and the MMCM's
# lock, both asynchronous already, into the core's reset synchronizer.
set_false_path -to [get_pins {rst_req_q_reg[0]/D}]
