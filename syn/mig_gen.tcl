# Xilinx's DDR3 controller (MIG 7-series) for the Arty A7-100's DDR3L, the
# Doom build's DDR (docs/buildplan.md section 7, step 3), generated in batch.
#
#   vivado -mode batch -source syn/mig_gen.tcl     (make mig)
#
# The configuration is Digilent's (syn/mig/arty_a7_100_mig.prj, from
# github.com/Digilent/vivado-boards, board arty-a7-100 E.0/1.1, MIT licence
# in syn/mig/LICENSE-digilent.txt): MT41K128M16 at 3,077 ps (325 MHz, 650
# MT/s), 4:1, so the controller's user clock is 81.25 MHz; a 100 MHz input.
# Kept as fetched; three changes are made here, on a copy:
#   - the module is mig_ddr;
#   - the AXI data width is 32 (Digilent: 128), the width of the SoC's
#     crossbar, with MIG's own width converter inside;
#   - the system clock has no input buffer (Digilent: single-ended, a pin):
#     the SoC's MMCM already buffers the oscillator, and feeds MIG.
#
# Out: the IP in syn/build/mig/, its out-of-context synthesis, and
# docs/reports/mig_ooc_util.rpt, mig_clocks.txt.

set part xc7a100tcsg324-1
set root [file normalize [file dirname [info script]]/..]
set out  $root/syn/build/mig

file delete -force $out
file mkdir $out

set f [open $root/syn/mig/arty_a7_100_mig.prj r]
set prj [read $f]
close $f
foreach {from to} {
    {<ModuleName>design_1_mig_7series_0_0</ModuleName>} {<ModuleName>mig_ddr</ModuleName>}
    {<C0_S_AXI_DATA_WIDTH>128</C0_S_AXI_DATA_WIDTH>}  {<C0_S_AXI_DATA_WIDTH>32</C0_S_AXI_DATA_WIDTH>}
    {<SystemClock>Single-Ended</SystemClock>}         {<SystemClock>No Buffer</SystemClock>}
} {
    if {[string first $from $prj] < 0} { error "mig_gen: \"$from\" not in the .prj" }
    set prj [string map [list $from $to] $prj]
}

create_project -force mig $out/proj -part $part
set_property target_language Verilog [current_project]
create_ip -name mig_7series -vendor xilinx.com -library ip -module_name mig_ddr
set ipdir [get_property IP_DIR [get_ips mig_ddr]]
set f [open $ipdir/mig_ddr.prj w]
puts -nonewline $f $prj
close $f
set_property CONFIG.XML_INPUT_FILE mig_ddr.prj [get_ips mig_ddr]
generate_target all [get_ips mig_ddr]

create_ip_run [get_ips mig_ddr]
launch_runs mig_ddr_synth_1
wait_on_run mig_ddr_synth_1
if {[get_property PROGRESS [get_runs mig_ddr_synth_1]] ne "100%"} {
    error "mig_gen: out-of-context synthesis of mig_ddr failed"
}
open_run mig_ddr_synth_1
report_utilization -file $root/docs/reports/mig_ooc_util.rpt

# The clocks MIG makes, from its generated top: what the SoC must cross to.
set v ""
set names {}
foreach top [get_files -of_objects [get_ips mig_ddr] -filter {NAME =~ "*/user_design/rtl/mig_ddr*.v" && NAME !~ "*_sim.v"}] {
    set f [open $top r]
    append v [read $f]
    close $f
    lappend names [file tail $top]
}
if {$v eq ""} { error "mig_gen: no generated mig_ddr top found" }
set rpt [open $root/docs/reports/mig_clocks.txt w]
puts $rpt "make mig: mig_ddr's clock and AXI parameters, from [join $names {, }]"
foreach p {CLKIN_PERIOD CLKFBOUT_MULT DIVCLK_DIVIDE CLKOUT0_DIVIDE CLKOUT1_DIVIDE
           CLKOUT2_DIVIDE CLKOUT3_DIVIDE CLKOUT4_DIVIDE tCK nCK_PER_CLK
           C_S_AXI_DATA_WIDTH C_S_AXI_ADDR_WIDTH C_S_AXI_ID_WIDTH SYSCLK_TYPE REFCLK_TYPE} {
    if {[regexp "parameter\\s+$p\\s*=\\s*(\[^,;\\n\]+)" $v -> val]} {
        puts $rpt [format "%-20s %s" $p [string trim $val]]
    }
}
close $rpt
