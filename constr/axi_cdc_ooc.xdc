# Out-of-context clocks for rtl/bus/axi_cdc.sv on its own (syn/synth_ooc.tcl):
# the SoC side at 100 MHz, MIG's ui_clk at 81.25 MHz, unrelated. The
# crossings are bounded in constr/axi_cdc.xdc, read with this.
create_clock -name clk   -period 10.000 [get_ports s_clk_i]
create_clock -name m_clk -period 12.308 [get_ports m_clk_i]
