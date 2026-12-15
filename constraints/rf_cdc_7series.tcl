# ============================================================================
# Generic Vivado CDC & Reset Constraints for rf_render_system (7-Series FPGA)
# ============================================================================
# Matches any hierarchical instance of rf_scanout_bridge, rf_clock_7series,
# and rf_reset_sync regardless of top-level module naming.

proc rf_constrain_cdc {src_pattern dst_pattern max_ns {skew_ns 0}} {
    set src [get_cells -quiet -hier -filter "NAME =~ *u_bridge/${src_pattern}"]
    set dst [get_cells -quiet -hier -filter "NAME =~ *u_bridge/${dst_pattern}"]
    if {![llength $src] || ![llength $dst]} { return }
    set_max_delay -datapath_only $max_ns -from $src -to $dst
    if {$skew_ns > 0} {
        set_bus_skew $skew_ns -from $src -to $dst
    }
}

# Gray-coded FIFO pointers & frame request toggle crossing render_clk <-> pixel_clk
rf_constrain_cdc write_gray_reg*    write_meta_reg*    8.0 5.0
rf_constrain_cdc read_gray_reg*     read_meta_reg*     8.0 5.0
rf_constrain_cdc frame_request_reg* {request_sync_reg[0]*} 8.0

# Distributed row_tags RAM: written in render_clk before write_gray advances,
# read in pixel_clk only after synchronized write_gray exposes the slot.
set rf_tag_rams [get_cells -quiet -hier -filter {
    NAME =~ *u_bridge/row_tags_reg* && REF_NAME =~ RAM*
}]
if {[llength $rf_tag_rams]} {
    set rf_tag_readers [get_cells -quiet -hier -filter {
        NAME =~ *u_bridge/read_ptr_reg* ||
        NAME =~ *u_bridge/read_gray_reg* ||
        NAME =~ *u_bridge/row_latched_reg* ||
        NAME =~ *u_bridge/mailbox_ready_reg*
    }]
    set rf_tag_clks [get_clocks -quiet -of_objects [get_pins -of_objects $rf_tag_rams -filter {IS_CLOCK}]]
    set rf_tag_outs [get_pins -of_objects $rf_tag_rams -filter {DIRECTION == OUT}]
    if {[llength $rf_tag_clks] && [llength $rf_tag_readers] && [llength $rf_tag_outs]} {
        set_max_delay -datapath_only 10.0 -from $rf_tag_clks -through $rf_tag_outs -to $rf_tag_readers
    }
}

# Async test_pattern_en switch synchronizer (render_clk -> pixel_clk)
set pat_dst [get_cells -quiet -hier -filter {NAME =~ *pat_sync_reg[0]*}]
if {[llength $pat_dst]} {
    set_false_path -to $pat_dst
}

# Async-assert, sync-release reset synchronizers (rf_reset_sync)
set rf_rst_pre [get_pins -quiet -hier -filter {NAME =~ *sync_pipe_reg*/PRE}]
if {[llength $rf_rst_pre]} {
    set_false_path -to $rf_rst_pre
}
