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

# The SPI flash (Digilent's master XDC: qspi_cs, qspi_dq[0-3]); its clock is
# the configuration clock pin, driven through STARTUPE2 (no pin here). The
# SPI master (rtl/periph/spi_flash.sv) runs SCK at clk / 4 from registers:
# CS# and MOSI change half an SCK period (20 ns) before the rising edge the
# flash samples on, and MISO is sampled at the end of SCK's high phase, 40 ns
# after the falling edge that launched it, against ~20 ns of STARTUPE2's
# clock-out delay plus the flash's clock-to-output. The protocol sets those
# margins, not single-cycle timing, so the pins are false paths, as the
# UART's are.
set_property -dict { PACKAGE_PIN L13 IOSTANDARD LVCMOS33 } [get_ports { qspi_cs }]
set_property -dict { PACKAGE_PIN K17 IOSTANDARD LVCMOS33 } [get_ports { qspi_dq0 }]
set_property -dict { PACKAGE_PIN K18 IOSTANDARD LVCMOS33 } [get_ports { qspi_dq1 }]
set_property -dict { PACKAGE_PIN L14 IOSTANDARD LVCMOS33 } [get_ports { qspi_dq2 }]
set_property -dict { PACKAGE_PIN M14 IOSTANDARD LVCMOS33 } [get_ports { qspi_dq3 }]
set_false_path -to   [get_ports {qspi_cs qspi_dq0 qspi_dq2 qspi_dq3}]
set_false_path -from [get_ports qspi_dq1]
