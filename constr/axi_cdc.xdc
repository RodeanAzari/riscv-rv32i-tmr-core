# Board and out-of-context constraints for rtl/bus/axi_cdc.sv: its five
# FIFOs' crossings (rtl/cdc/cdc_async_fifo.sv), bounded as in cdc_ooc.xdc and
# accel_cdc.xdc, one block per FIFO written out: XDC takes no loops.
#
# Per FIFO, each gray pointer reaches its first synchronizer flop within one
# period of its source clock, its bits within half a period of the
# destination clock of each other; the distributed RAM is read on the other
# clock only after the write pointer has crossed, its path bounded by the
# writer's period. Clocks: the SoC side 10.000 ns (s_clk_i), MIG's ui_clk
# 12.308 ns (81.25 MHz, m_clk_i). AR, AW, W are written on the SoC side and
# read on MIG's, R and B the other way. syn/axi_cdc_check.tcl fails the run
# if any search below finds nothing.


# ---- u_ar: written every 10.000 ns, read every 12.308 ns
set u_ar_wsync [get_cells -hier -filter {NAME =~ *u_ar/u_wptr_sync/sync_q_reg[0]*}]
set u_ar_rsync [get_cells -hier -filter {NAME =~ *u_ar/u_rptr_sync/sync_q_reg[0]*}]
set u_ar_wsrc  [get_cells -of [all_fanin -startpoints_only -flat [get_pins -of $u_ar_wsync -filter {REF_PIN_NAME == D}]]]
set u_ar_rsrc  [get_cells -of [all_fanin -startpoints_only -flat [get_pins -of $u_ar_rsync -filter {REF_PIN_NAME == D}]]]
set u_ar_ram   [get_cells -hier -filter {NAME =~ *u_ar/mem_reg* && PRIMITIVE_GROUP == DMEM}]
set_max_delay -datapath_only -from $u_ar_wsrc -to $u_ar_wsync 10.000
set_max_delay -datapath_only -from $u_ar_rsrc -to $u_ar_rsync 12.308
set_bus_skew -from $u_ar_wsrc -to $u_ar_wsync 6.154
set_bus_skew -from $u_ar_rsrc -to $u_ar_rsync 5.000
set_max_delay -datapath_only -from $u_ar_ram -to [get_clocks -of_objects [get_pins -of $u_ar_wsync -filter {REF_PIN_NAME == C}]] 10.000
create_waiver -type CDC -id CDC-1 -user P1 -from [get_pins -of $u_ar_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_ar: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-13 -user P1 -from [get_pins -of $u_ar_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_ar: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-15 -user P1 -from [get_pins -of $u_ar_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_ar: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-26 -user P1 -from [get_pins -of $u_ar_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_ar: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-6 -user P1 \
    -from [get_pins -of $u_ar_wsrc -filter {REF_PIN_NAME == C}] -to [get_pins -of $u_ar_wsync -filter {REF_PIN_NAME == D}] \
    -description "u_ar: gray-coded write pointer; max delay and bus skew constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-6 -user P1 \
    -from [get_pins -of $u_ar_rsrc -filter {REF_PIN_NAME == C}] -to [get_pins -of $u_ar_rsync -filter {REF_PIN_NAME == D}] \
    -description "u_ar: gray-coded read pointer; max delay and bus skew constrained (rtl/cdc/cdc_async_fifo.sv)"

# ---- u_aw: written every 10.000 ns, read every 12.308 ns
set u_aw_wsync [get_cells -hier -filter {NAME =~ *u_aw/u_wptr_sync/sync_q_reg[0]*}]
set u_aw_rsync [get_cells -hier -filter {NAME =~ *u_aw/u_rptr_sync/sync_q_reg[0]*}]
set u_aw_wsrc  [get_cells -of [all_fanin -startpoints_only -flat [get_pins -of $u_aw_wsync -filter {REF_PIN_NAME == D}]]]
set u_aw_rsrc  [get_cells -of [all_fanin -startpoints_only -flat [get_pins -of $u_aw_rsync -filter {REF_PIN_NAME == D}]]]
set u_aw_ram   [get_cells -hier -filter {NAME =~ *u_aw/mem_reg* && PRIMITIVE_GROUP == DMEM}]
set_max_delay -datapath_only -from $u_aw_wsrc -to $u_aw_wsync 10.000
set_max_delay -datapath_only -from $u_aw_rsrc -to $u_aw_rsync 12.308
set_bus_skew -from $u_aw_wsrc -to $u_aw_wsync 6.154
set_bus_skew -from $u_aw_rsrc -to $u_aw_rsync 5.000
set_max_delay -datapath_only -from $u_aw_ram -to [get_clocks -of_objects [get_pins -of $u_aw_wsync -filter {REF_PIN_NAME == C}]] 10.000
create_waiver -type CDC -id CDC-1 -user P1 -from [get_pins -of $u_aw_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_aw: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-13 -user P1 -from [get_pins -of $u_aw_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_aw: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-15 -user P1 -from [get_pins -of $u_aw_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_aw: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-26 -user P1 -from [get_pins -of $u_aw_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_aw: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-6 -user P1 \
    -from [get_pins -of $u_aw_wsrc -filter {REF_PIN_NAME == C}] -to [get_pins -of $u_aw_wsync -filter {REF_PIN_NAME == D}] \
    -description "u_aw: gray-coded write pointer; max delay and bus skew constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-6 -user P1 \
    -from [get_pins -of $u_aw_rsrc -filter {REF_PIN_NAME == C}] -to [get_pins -of $u_aw_rsync -filter {REF_PIN_NAME == D}] \
    -description "u_aw: gray-coded read pointer; max delay and bus skew constrained (rtl/cdc/cdc_async_fifo.sv)"

# ---- u_w: written every 10.000 ns, read every 12.308 ns
set u_w_wsync [get_cells -hier -filter {NAME =~ *u_w/u_wptr_sync/sync_q_reg[0]*}]
set u_w_rsync [get_cells -hier -filter {NAME =~ *u_w/u_rptr_sync/sync_q_reg[0]*}]
set u_w_wsrc  [get_cells -of [all_fanin -startpoints_only -flat [get_pins -of $u_w_wsync -filter {REF_PIN_NAME == D}]]]
set u_w_rsrc  [get_cells -of [all_fanin -startpoints_only -flat [get_pins -of $u_w_rsync -filter {REF_PIN_NAME == D}]]]
set u_w_ram   [get_cells -hier -filter {NAME =~ *u_w/mem_reg* && PRIMITIVE_GROUP == DMEM}]
set_max_delay -datapath_only -from $u_w_wsrc -to $u_w_wsync 10.000
set_max_delay -datapath_only -from $u_w_rsrc -to $u_w_rsync 12.308
set_bus_skew -from $u_w_wsrc -to $u_w_wsync 6.154
set_bus_skew -from $u_w_rsrc -to $u_w_rsync 5.000
set_max_delay -datapath_only -from $u_w_ram -to [get_clocks -of_objects [get_pins -of $u_w_wsync -filter {REF_PIN_NAME == C}]] 10.000
create_waiver -type CDC -id CDC-1 -user P1 -from [get_pins -of $u_w_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_w: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-13 -user P1 -from [get_pins -of $u_w_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_w: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-15 -user P1 -from [get_pins -of $u_w_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_w: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-26 -user P1 -from [get_pins -of $u_w_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_w: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-6 -user P1 \
    -from [get_pins -of $u_w_wsrc -filter {REF_PIN_NAME == C}] -to [get_pins -of $u_w_wsync -filter {REF_PIN_NAME == D}] \
    -description "u_w: gray-coded write pointer; max delay and bus skew constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-6 -user P1 \
    -from [get_pins -of $u_w_rsrc -filter {REF_PIN_NAME == C}] -to [get_pins -of $u_w_rsync -filter {REF_PIN_NAME == D}] \
    -description "u_w: gray-coded read pointer; max delay and bus skew constrained (rtl/cdc/cdc_async_fifo.sv)"

# ---- u_r: written every 12.308 ns, read every 10.000 ns
set u_r_wsync [get_cells -hier -filter {NAME =~ *u_r/u_wptr_sync/sync_q_reg[0]*}]
set u_r_rsync [get_cells -hier -filter {NAME =~ *u_r/u_rptr_sync/sync_q_reg[0]*}]
set u_r_wsrc  [get_cells -of [all_fanin -startpoints_only -flat [get_pins -of $u_r_wsync -filter {REF_PIN_NAME == D}]]]
set u_r_rsrc  [get_cells -of [all_fanin -startpoints_only -flat [get_pins -of $u_r_rsync -filter {REF_PIN_NAME == D}]]]
set u_r_ram   [get_cells -hier -filter {NAME =~ *u_r/mem_reg* && PRIMITIVE_GROUP == DMEM}]
set_max_delay -datapath_only -from $u_r_wsrc -to $u_r_wsync 12.308
set_max_delay -datapath_only -from $u_r_rsrc -to $u_r_rsync 10.000
set_bus_skew -from $u_r_wsrc -to $u_r_wsync 5.000
set_bus_skew -from $u_r_rsrc -to $u_r_rsync 6.154
set_max_delay -datapath_only -from $u_r_ram -to [get_clocks -of_objects [get_pins -of $u_r_wsync -filter {REF_PIN_NAME == C}]] 12.308
create_waiver -type CDC -id CDC-1 -user P1 -from [get_pins -of $u_r_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_r: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-13 -user P1 -from [get_pins -of $u_r_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_r: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-15 -user P1 -from [get_pins -of $u_r_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_r: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-26 -user P1 -from [get_pins -of $u_r_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_r: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-6 -user P1 \
    -from [get_pins -of $u_r_wsrc -filter {REF_PIN_NAME == C}] -to [get_pins -of $u_r_wsync -filter {REF_PIN_NAME == D}] \
    -description "u_r: gray-coded write pointer; max delay and bus skew constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-6 -user P1 \
    -from [get_pins -of $u_r_rsrc -filter {REF_PIN_NAME == C}] -to [get_pins -of $u_r_rsync -filter {REF_PIN_NAME == D}] \
    -description "u_r: gray-coded read pointer; max delay and bus skew constrained (rtl/cdc/cdc_async_fifo.sv)"

# ---- u_b: written every 12.308 ns, read every 10.000 ns
set u_b_wsync [get_cells -hier -filter {NAME =~ *u_b/u_wptr_sync/sync_q_reg[0]*}]
set u_b_rsync [get_cells -hier -filter {NAME =~ *u_b/u_rptr_sync/sync_q_reg[0]*}]
set u_b_wsrc  [get_cells -of [all_fanin -startpoints_only -flat [get_pins -of $u_b_wsync -filter {REF_PIN_NAME == D}]]]
set u_b_rsrc  [get_cells -of [all_fanin -startpoints_only -flat [get_pins -of $u_b_rsync -filter {REF_PIN_NAME == D}]]]
set u_b_ram   [get_cells -hier -filter {NAME =~ *u_b/mem_reg* && PRIMITIVE_GROUP == DMEM}]
set_max_delay -datapath_only -from $u_b_wsrc -to $u_b_wsync 12.308
set_max_delay -datapath_only -from $u_b_rsrc -to $u_b_rsync 10.000
set_bus_skew -from $u_b_wsrc -to $u_b_wsync 5.000
set_bus_skew -from $u_b_rsrc -to $u_b_rsync 6.154
set_max_delay -datapath_only -from $u_b_ram -to [get_clocks -of_objects [get_pins -of $u_b_wsync -filter {REF_PIN_NAME == C}]] 12.308
create_waiver -type CDC -id CDC-1 -user P1 -from [get_pins -of $u_b_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_b: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-13 -user P1 -from [get_pins -of $u_b_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_b: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-15 -user P1 -from [get_pins -of $u_b_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_b: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-26 -user P1 -from [get_pins -of $u_b_ram -filter {REF_PIN_NAME == CLK}] \
    -description "u_b: async FIFO storage, read only after its write pointer has crossed; max delay constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-6 -user P1 \
    -from [get_pins -of $u_b_wsrc -filter {REF_PIN_NAME == C}] -to [get_pins -of $u_b_wsync -filter {REF_PIN_NAME == D}] \
    -description "u_b: gray-coded write pointer; max delay and bus skew constrained (rtl/cdc/cdc_async_fifo.sv)"
create_waiver -type CDC -id CDC-6 -user P1 \
    -from [get_pins -of $u_b_rsrc -filter {REF_PIN_NAME == C}] -to [get_pins -of $u_b_rsync -filter {REF_PIN_NAME == D}] \
    -description "u_b: gray-coded read pointer; max delay and bus skew constrained (rtl/cdc/cdc_async_fifo.sv)"
