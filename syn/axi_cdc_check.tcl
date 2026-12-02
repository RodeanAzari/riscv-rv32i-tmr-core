# Checks that constr/axi_cdc.xdc found what it constrains, for any flow that
# read it (syn/synth_ooc.tcl; the board build once the bridge is in the SoC).
# XDC has no error command: a constraint whose cell search found nothing
# applies to nothing, silently.
foreach f {u_ar u_aw u_w u_r u_b} {
    foreach sync {u_wptr_sync u_rptr_sync} {
        set pat "*$f/$sync/sync_q_reg*"
        if {[llength [get_cells -hier -filter "NAME =~ $pat"]] == 0} {
            error "axi_cdc.xdc: nothing matches $pat"
        }
    }
    if {[llength [get_cells -hier -filter "NAME =~ *$f/mem_reg* && PRIMITIVE_GROUP == DMEM"]] == 0} {
        error "axi_cdc.xdc: no distributed RAM in $f"
    }
}
