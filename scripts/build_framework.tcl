# ============================================================================
# Vivado Non-Project Batch Build Script for Render Framework (7-Series Family)
# ============================================================================
# Usage:
#   vivado -mode batch -source scripts/build_framework.tcl \
#       -tclargs <target_name> <output_dir> ?synth_only|impl|bitstream?
#
# Examples:
#   vivado -mode batch -source scripts/build_framework.tcl \
#       -tclargs nexys_a7_100t output/rf_nexys100t synth_only
#   vivado -mode batch -source scripts/build_framework.tcl \
#       -tclargs basys3_35t output/rf_basys3 bitstream

if {$argc < 2 || $argc > 3} {
    error "Usage: build_framework.tcl <target_name> <output_dir> ?synth_only|impl|bitstream?"
}

set target_name [lindex $argv 0]
set out_dir     [file normalize [lindex $argv 1]]
set build_stage [expr {$argc >= 3 ? [lindex $argv 2] : "synth_only"}]

set script_dir [file dirname [file normalize [info script]]]
set fw_dir     [file normalize "$script_dir/.."]
source [file join $script_dir rf_profiles.tcl]

if {![dict exists $RF_TARGETS $target_name]} {
    error "Unknown target '$target_name'. Available: [dict keys $RF_TARGETS]"
}

set cfg            [dict get $RF_TARGETS $target_name]
set fpga_part      [dict get $cfg part]
set fpga_profile   [dict get $cfg fpga_profile]
set video_mode     [dict get $cfg video_mode]
set rst_active_low [dict get $cfg rst_active_low]
set board_xdc_rel  [dict get $cfg board_xdc]

puts "============================================================"
puts "Render Framework Build: $target_name"
puts "  Desc         : [dict get $cfg desc]"
puts "  Part         : $fpga_part"
puts "  FPGA_PROFILE : $fpga_profile"
puts "  VIDEO_MODE   : $video_mode"
puts "  Stage        : $build_stage"
puts "  Output Dir   : $out_dir"
puts "============================================================"

file mkdir $out_dir
set_param general.maxThreads 4

# Gather all framework RTL sources + demo board top
set rtl_files [list \
    "$fw_dir/rtl/common/rf_reset_sync.v" \
    "$fw_dir/rtl/common/rf_clock_7series.v" \
    "$fw_dir/rtl/geometry/rf_mat3_mul.v" \
    "$fw_dir/rtl/geometry/rf_perspective_proj.v" \
    "$fw_dir/rtl/geometry/rf_face_cull.v" \
    "$fw_dir/rtl/geometry/rf_vertex_buffer.v" \
    "$fw_dir/rtl/geometry/rf_tri_stream.v" \
    "$fw_dir/rtl/geometry/rf_geometry_pipeline.v" \
    "$fw_dir/rtl/raster/rf_triangle_setup.v" \
    "$fw_dir/rtl/raster/rf_scanline_raster.v" \
    "$fw_dir/rtl/raster/rf_depth_test.v" \
    "$fw_dir/rtl/raster/rf_line_buffer.v" \
    "$fw_dir/rtl/raster/rf_raster_strip.v" \
    "$fw_dir/rtl/raster/rf_raster_engine.v" \
    "$fw_dir/rtl/shading/rf_shader_lut.v" \
    "$fw_dir/rtl/shading/rf_post_process.v" \
    "$fw_dir/rtl/shading/rf_compositor.v" \
    "$fw_dir/rtl/video/rf_video_timing.v" \
    "$fw_dir/rtl/video/rf_scanout_bridge.v" \
    "$fw_dir/rtl/video/rf_video_out.v" \
    "$fw_dir/rtl/rf_render_system.v" \
    "$fw_dir/examples/demo_cube_scene.v" \
    "$fw_dir/examples/demo_board_top.v" \
]

read_verilog $rtl_files

if {$board_xdc_rel ne ""} {
    read_xdc [file join $fw_dir $board_xdc_rel]
}

synth_design \
    -top demo_board_top \
    -part $fpga_part \
    -include_dirs [list "$fw_dir/rtl/include"] \
    -generic FPGA_PROFILE=$fpga_profile \
    -generic VIDEO_MODE=$video_mode \
    -generic RST_ACTIVE_LOW=$rst_active_low

# If no board XDC was supplied (generic part check), create default 100 MHz clock
if {$board_xdc_rel eq ""} {
    create_clock -name sys_clk -period 10.000 [get_ports sys_clk]
}

source [file join $fw_dir constraints rf_cdc_7series.tcl]

write_checkpoint -force [file join $out_dir post_synth.dcp]
report_utilization -file [file join $out_dir utilization_synth.rpt]
report_timing_summary -delay_type min_max -max_paths 10 -file [file join $out_dir timing_synth.rpt]

if {$build_stage eq "synth_only"} {
    puts "RF_BUILD_RESULT target=$target_name stage=synth_only status=PASS"
    exit 0
}

opt_design
place_design -directive RuntimeOptimized
phys_opt_design -directive AggressiveExplore
route_design -directive Explore

report_timing_summary -delay_type min_max -report_unconstrained -max_paths 20 -file [file join $out_dir timing_routed.rpt]
report_utilization -file [file join $out_dir utilization_routed.rpt]
report_cdc -details -file [file join $out_dir cdc.rpt]
report_drc -file [file join $out_dir drc.rpt]
write_checkpoint -force [file join $out_dir post_route.dcp]

set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts "RF_BUILD_RESULT target=$target_name stage=$build_stage setup=$wns hold=$whs"

if {$build_stage eq "bitstream"} {
    if {$board_xdc_rel eq ""} {
        error "Cannot generate bitstream without a board XDC pinout."
    }
    if {$wns < 0 || $whs < 0} {
        error "Timing failed (WNS=$wns, WHS=$whs). Bitstream aborted."
    }
    write_bitstream -force [file join $out_dir "${target_name}_demo.bit"]
}
