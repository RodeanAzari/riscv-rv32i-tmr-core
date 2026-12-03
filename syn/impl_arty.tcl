# Board-level synthesis, implementation and bitstream for the Arty A7-100T.
#
#   vivado -mode batch -source syn/impl_arty.tcl -tclargs <part> <hex> [ila] [tmr] [m] [cdc] [llm] [ext] [ddr]
#
# Top: rtl/top/arty_a7_top.sv, pins in constr/arty_a7.xdc, the RAM loaded
# from <hex> (sw/build/hello.hex, from `make fw`). Unlike synth_ooc.tcl this
# is in-context: real pins, real clocking through the MMCM, and the paths
# between the core and the block RAM timed for the first time.
#
# With ila = 1, an Integrated Logic Analyzer is attached to the core's
# pipeline registers (marked for debug in arty_a7_top.sv) and the probes file
# Hardware Manager needs is written beside the bitstream. Its reports go to
# the build directory, not docs/reports/: the committed reports, and the
# trend tables transcribed from them, are of the design without debug logic.
#
# The bitstream is written only if every timing path meets: a board that
# fails timing behaves in ways no simulation predicts, and that is a worse
# afternoon than a refusal here.

set part [lindex $argv 0]
set hex  [lindex $argv 1]
set ila  [expr {[lindex $argv 2] eq "1"}]
# tmr = 1: three voted copies of the core (rtl/tmr/riscv_core_tmr.sv), with
# reports named *_board_tmr.* so the single core's stay beside them.
set tmr  [expr {[lindex $argv 3] eq "1"}]
set sfx  [expr {$tmr ? "_board_tmr" : "_board"}]
# m = 1: the core(s) built with M_EXT (RV32IM, Phase H), reports *_board[_tmr]_m.*
set m    [expr {[lindex $argv 4] eq "1"}]
if {$m} { set sfx "${sfx}_m" }
# cdc = 1: the systolic array on its own clock (ARRAY_CDC, Phase H), from a
# second MMCM; reports *_board[_tmr][_m]_cdc.*, with report_cdc, bus skew
# and clock interaction. Both MMCMs take the one oscillator, so Vivado
# derives related clocks and would time any crossing as if synchronous at
# 100/100 MHz, which DRP (box 4) will make untrue. So every timed path
# between the two clocks must carry an exception from constr/accel_cdc.xdc,
# or there is no bitstream.
set cdc  [expr {[lindex $argv 5] eq "1"}]
if {$cdc} { set sfx "${sfx}_cdc" }
# llm = 1: 384 KiB of RAM (RAM_WORDS 98304) for the tiny-LLM demo (Phase H,
# sw/llm/), reports *_board[_tmr][_m][_cdc]_llm.*
set llm  [expr {[lindex $argv 6] eq "1"}]
if {$llm} { set sfx "${sfx}_llm" }
set ram_words [expr {$llm ? 98304 : 8192}]
# ext = 1: the SoC's external window (EXT_EN, fpga-coord 0014) with a
# 16-word register file on it (rtl/periph/axil_regfile.sv), reports *_ext.*
set ext  [expr {[lindex $argv 7] eq "1"}]
if {$ext} { set sfx "${sfx}_ext" }
# ddr = 1: the Doom build, a top of its own (rtl/top/arty_a7_ddr_top.sv):
# RV32IM, DDR3L through MIG (the IP from make mig) behind the data cache,
# no accelerator, 384 KiB of RAM; reports *_board_ddr.*. The checks after
# routing then cover the crossings between the core clock and MIG's
# ui_clk, as cdc = 1 does for the array's. None of the other options apply.
set ddr  [expr {[lindex $argv 8] eq "1"}]
if {$ddr} {
    if {$ila || $tmr || $m || $cdc || $llm || $ext} {
        error "ddr = 1 is a build of its own: no ila, tmr, m, cdc, llm or ext (it is RV32IM already)"
    }
    set sfx _board_ddr
    set ram_words 98304
}
if {$part eq ""} { set part xc7a100tcsg324-1 }

set top     [expr {$ddr ? "arty_a7_ddr_top" : "arty_a7_top"}]
set repo    [file normalize [file join [file dirname [info script]] ..]]
set rundir  [file join $repo syn build board]
set reports [expr {$ila ? [file join $rundir ila_reports] : [file join $repo docs reports]}]
set ila_depth 1024

# A missing $readmemh file is only a warning in Vivado, and the result is a
# bitstream whose RAM holds nothing -- a board that does nothing, for no
# visible reason. Refuse instead.
if {$hex eq "" || ![file exists $hex]} {
    error "RAM image '$hex' not found -- run make fw first"
}
set hex [file normalize $hex]

file mkdir $rundir $reports
cd $rundir

# rtl/ only, walked recursively (as in synth_ooc.tcl). Never tb/models/:
# those are lint stand-ins for the primitives Vivado has for real.
proc find_sv {dir} {
    set out [glob -nocomplain -directory $dir -types f *.sv]
    foreach sub [glob -nocomplain -directory $dir -types d *] {
        set out [concat $out [find_sv $sub]]
    }
    return [lsort $out]
}

set sv [find_sv [file join $repo rtl]]
if {[llength $sv] == 0} {
    error "no .sv files found under rtl/ -- refusing to synthesize nothing"
}
# DMA-Engine's register package (submodule, generated from its
# spec/dmaeng.yaml) first: packages compile before what imports them.
set sv [concat [list [file join $repo sw dma-engine rtl dmaeng_pkg.sv]] $sv]
read_verilog -sv $sv
read_xdc [file join $repo constr arty_a7.xdc]

if {$ddr} {
    # MIG as make mig generated and synthesized it: its netlist, and its
    # constraints, which place the DDR3L's pins
    set xci [file join $repo syn build mig proj mig.srcs sources_1 ip mig_ddr mig_ddr.xci]
    if {![file exists $xci]} { error "no MIG IP at $xci -- run make mig first" }
    read_ip $xci
    synth_design -top $top -part $part -generic "INIT_FILE=\"$hex\"" \
        -generic "RAM_WORDS=$ram_words"
    # name synthesized cells, so after synthesis
    read_xdc [file join $repo constr axi_cdc.xdc]
    read_xdc [file join $repo constr arty_a7_ddr.xdc]
    source [file join $repo syn axi_cdc_check.tcl]
    foreach {pat n} {*g_ddr.u_rst_m/sync_q_reg*/PRE 2 *g_ddr.u_rst_s/sync_q_reg*/PRE 2} {
        if {[llength [get_pins -hier -filter "NAME =~ $pat"]] != $n} {
            error "arty_a7_ddr.xdc: expected $n pins matching $pat"
        }
    }
    if {[llength [get_pins -quiet {rst_req_q_reg[0]/D}]] != 1} {
        error "arty_a7_ddr.xdc: no rst_req_q_reg\[0\]/D"
    }
} else {
synth_design -top $top -part $part -generic "INIT_FILE=\"$hex\"" -generic "ILA=$ila" \
    -generic "TMR=$tmr" -generic "M_EXT=$m" -generic "ARRAY_CDC=$cdc" \
    -generic "RAM_WORDS=$ram_words" -generic "EXT_EN=$ext"
}
if {$cdc} {
    # names synthesized cells, so after synthesis (implementation uses it)
    read_xdc [file join $repo constr accel_cdc.xdc]
    source [file join $repo syn accel_cdc_check.tcl]
}

set bb [get_cells -hier -quiet -filter {IS_BLACKBOX == 1}]
if {[llength $bb] > 0} {
    error "black boxes in the synthesized netlist: $bb"
}

# --- ILA ---------------------------------------------------------------------
# One probe per marked bus, in the order the nets sort, bit 0 first; sampled
# on the core clock. Probe names in Hardware Manager are the net names.
if {$ila} {
    set marked [get_nets -hier -filter {MARK_DEBUG == 1}]
    if {[llength $marked] == 0} { error "ILA=1 but no nets are marked for debug" }
    set buses [dict create]
    foreach n [lsort -dictionary $marked] {
        regsub {\[[0-9]+\]$} $n "" base
        dict lappend buses $base $n
    }
    create_debug_core u_ila ila
    set_property C_DATA_DEPTH        $ila_depth [get_debug_cores u_ila]
    set_property C_INPUT_PIPE_STAGES 0          [get_debug_cores u_ila]
    set_property C_TRIGIN_EN         false      [get_debug_cores u_ila]
    set_property C_TRIGOUT_EN        false      [get_debug_cores u_ila]
    set_property port_width 1 [get_debug_ports u_ila/clk]
    connect_debug_port u_ila/clk [get_nets -of_objects [get_pins u_bufg/O]]
    set i 0
    dict for {base nets} $buses {
        if {$i > 0} { create_debug_port u_ila probe }
        set port [get_debug_ports u_ila/probe$i]
        set_property port_width [llength $nets] $port
        set_property PROBE_TYPE DATA_AND_TRIGGER $port
        connect_debug_port $port $nets
        puts [format "ILA probe%-2d %3d bits  %s" $i [llength $nets] $base]
        incr i
    }
    implement_debug_core
}

if {$ddr} {
    # The UART's TX FIFO (32 KiB) must be block RAM, and the flash's clock
    # must reach STARTUPE2: a FIFO built from LUTs, or a trimmed SPI master,
    # would still route and meet timing.
    set fifo_bram [get_cells -hier -quiet -filter {PRIMITIVE_GROUP == BMEM && NAME =~ *g_uart_tx_fifo.u_uart_tx/u_fifo/*}]
    if {[llength $fifo_bram] != 8} { error "the UART TX FIFO is in [llength $fifo_bram] block RAM tiles, not 8 (32K x 8)" }
    puts "UART TX FIFO: [llength $fifo_bram] block RAM cells"
    set sck_net [get_nets -of_objects [get_pins u_startup/USRCCLKO]]
    if {[llength [get_cells -quiet -of_objects [get_pins -quiet -leaf -of_objects $sck_net -filter {DIRECTION == OUT}] -filter {IS_SEQUENTIAL}]] == 0} {
        error "STARTUPE2's USRCCLKO is not driven by the SPI master's SCK register"
    }
}

write_checkpoint -force [file join $rundir post_synth.dcp]

opt_design
if {$ddr} {
    # The DDR build's core clock misses with the default directives: the
    # core's data address into 96 block RAM tiles (as the LLM build, which
    # met by 0.062 ns), with MIG and the cache beside it. It alone takes the
    # timing-driven directives; every other build runs as it always has.
    place_design -directive ExtraTimingOpt
    phys_opt_design -directive AggressiveExplore
    route_design -directive AggressiveExplore
} else {
place_design
route_design
}
# Only when routing leaves setup slack negative (first needed by the LLM
# build: -0.005 ns in the DMA engine's burst arithmetic with 89% of the BRAM
# used). A build that meets timing runs exactly the steps it always did.
set post_route_phys_opt [expr {[get_property SLACK [get_timing_paths -max_paths 1 -setup]] < 0}]
if {$post_route_phys_opt} {
    if {$ddr} { phys_opt_design -directive AggressiveExplore } else { phys_opt_design }
}
write_checkpoint -force [file join $rundir post_route.dcp]

report_utilization    -file [file join $reports utilization$sfx.rpt]
report_timing_summary -file [file join $reports timing$sfx.rpt]

set unexcepted 0
if {$cdc || $ddr} {
    report_cdc -details           -file [file join $reports cdc$sfx.rpt]
    report_bus_skew               -file [file join $reports bus_skew$sfx.rpt]
    report_clock_interaction      -file [file join $reports clock_interaction$sfx.rpt]
    set cclk [get_clocks -of_objects [get_pins u_mmcm/CLKOUT0]]
    # the other side: the array's clock, or MIG's user clock
    set aclk [get_clocks -of_objects [get_pins [expr {$ddr ? "u_mig/ui_clk" : "g_array_clk.u_mmcm_array/CLKOUT0"}]]]
    set crossing 0
    foreach {from to} [list $cclk $aclk $aclk $cclk] {
        foreach p [get_timing_paths -from $from -to $to -delay_type max \
                       -max_paths 100000 -nworst 1 -unique_pins] {
            incr crossing
            if {[get_property EXCEPTION $p] eq ""} {
                incr unexcepted
                if {$unexcepted <= 20} {
                    puts "UNCONSTRAINED CROSSING: [get_property STARTPOINT_PIN $p] -> [get_property ENDPOINT_PIN $p]"
                }
            }
        }
    }
    puts "crossing paths: $crossing, without an exception: $unexcepted"
}

# --- headline numbers -------------------------------------------------------
# The core runs on the MMCM's CLKOUT0. Its slack against that clock's period
# gives the board-level Fmax: 1000 / (period - WNS). Worst setup slack over
# all clocks gates the bitstream.

set clk    [get_clocks -of_objects [get_pins u_mmcm/CLKOUT0]]
set period [get_property PERIOD $clk]
set paths  [get_timing_paths -delay_type max -max_paths 1 -nworst 1 -group $clk]
if {[llength $paths] == 0} { error "no timing paths on the core clock" }
set wns      [get_property SLACK $paths]
set achieved [expr {$period - $wns}]
set fmax     [expr {1000.0 / $achieved}]

set worst [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -nworst 1]]
set hold  [get_property SLACK [get_timing_paths -delay_type min -max_paths 1 -nworst 1]]

set dev [get_parts $part]
foreach {label group total} [list \
        LUT   LUT         [get_property LUT_ELEMENTS $dev] \
        FF    FLOP_LATCH  [get_property FLIPFLOPS    $dev] \
        BRAM  BMEM        [get_property BLOCK_RAMS   $dev] \
        DSP   MULT        [get_property DSP          $dev] \
        CARRY CARRY       0] {
    set used [llength [get_cells -hier -filter "PRIMITIVE_GROUP == $group"]]
    dict set util $label [list $used $total]
}

set fh [open [file join $reports summary$sfx.txt] w]
foreach out [list stdout $fh] {
    puts $out ""
    if {$ddr} {
        puts $out "=== arty_a7_ddr_top (RV32IM core + [expr {$ram_words * 4 / 1024}] KiB RAM + data cache + DDR3L via MIG + DMA + LED + UART 4 Mbaud with FIFOs + SPI flash, no accelerator), board-level, post-route ==="
    } else {
    puts $out "=== arty_a7_top ([expr {$tmr ? "TMR core" : "core"}] + [expr {$ram_words * 4 / 1024}] KiB RAM + LED + UART[expr {$ila ? " + ILA" : ""}][expr {$ext ? " + external window (16-word regfile)" : ""}]), board-level, post-route ==="
    }
    puts $out [format "part            %s" $part]
    puts $out [format "core clock      %s, %.3f ns (%.1f MHz), MMCM from 100 MHz" \
               [get_property NAME $clk] $period [expr {1000.0/$period}]]
    puts $out [format "WNS (core clk)  %.3f ns" $wns]
    puts $out [format "achieved period %.3f ns" $achieved]
    puts $out [format "Fmax (core clk) %.1f MHz" $fmax]
    puts $out [format "worst setup     %.3f ns (all clocks)" $worst]
    puts $out [format "worst hold      %.3f ns (all clocks)" $hold]
    if {$post_route_phys_opt} {
        puts $out "post-route      phys_opt_design (route alone left setup slack negative)"
    }
    if {$ddr} {
        puts $out [format "DDR user clock  %s, %.3f ns, MIG's ui_clk (its PLL from the core clock)" \
                   [get_property NAME $aclk] [get_property PERIOD $aclk]]
        puts $out [format "crossings       %d timed paths between the clocks, %d without an exception" \
                   $crossing $unexcepted]
    }
    if {$cdc} {
        puts $out [format "array clock     %s, %.3f ns, its own MMCM from 100 MHz" \
                   [get_property NAME $aclk] [get_property PERIOD $aclk]]
        puts $out [format "crossings       %d timed paths between the clocks, %d without an exception" \
                   $crossing $unexcepted]
    }
    puts $out ""
    puts $out "In-context: real pins, clock tree and BRAM paths. LED, UART and"
    puts $out "button I/O are false-pathed (constr/arty_a7.xdc). Fmax is what the"
    puts $out "core clock could be at this placement, not a measured run there."
    puts $out ""
    dict for {label pair} $util {
        lassign $pair used total
        if {$total > 0} {
            puts $out [format "%-5s %8d / %8d  (%5.2f%%)" \
                       $label $used $total [expr {100.0*$used/$total}]]
        } else {
            puts $out [format "%-5s %8d %19s" $label $used "(no device total)"]
        }
    }
    puts $out ""
}
close $fh

if {$unexcepted > 0} {
    error "$unexcepted paths cross between the core clock and [get_property NAME $aclk] without an exception ([expr {$ddr ? "constr/axi_cdc.xdc, arty_a7_ddr.xdc" : "constr/accel_cdc.xdc"}]) -- no bitstream written"
}
if {$worst < 0 || $hold < 0} {
    error "timing not met (setup $worst ns, hold $hold ns) -- no bitstream written"
}

set bit [file join $rundir $top.bit]
write_bitstream -force $bit
puts "bitstream: $bit"

# Without ILA, remove a stale probes file so Hardware Manager never pairs
# this bitstream with probes from an earlier ILA build.
set ltx [file join $rundir $top.ltx]
if {$ila} {
    write_debug_probes -force $ltx
    puts "probes:    $ltx"
} else {
    file delete -force $ltx
}
