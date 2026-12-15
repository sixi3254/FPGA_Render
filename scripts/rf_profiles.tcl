# ============================================================================
# AMD/Xilinx 7-Series FPGA Target Profile Database for Render Framework
# ============================================================================
# Maps friendly board/device target names to Vivado part numbers, automatic
# FPGA_PROFILE enum (0=MINIMAL, 1=COMPACT, 2=BALANCED, 3=HIGH_PERF),
# default VIDEO_MODE (0=VGA 640x480, 4=SXGA 1280x1024), reset polarity, and XDC.

set RF_TARGETS [dict create \
    nexys_a7_100t [dict create \
        part           "xc7a100tcsg324-1" \
        fpga_profile   2 \
        video_mode     4 \
        rst_active_low 1 \
        board_xdc      "constraints/boards/nexys_a7_100t.xdc" \
        desc           "Digilent Nexys A7-100T (Artix-7 100T, 4 strips, 512 tris, SXGA 1280x1024)" \
    ] \
    nexys_a7_50t [dict create \
        part           "xc7a50tcsg324-1" \
        fpga_profile   1 \
        video_mode     4 \
        rst_active_low 1 \
        board_xdc      "constraints/boards/nexys_a7_50t.xdc" \
        desc           "Digilent Nexys A7-50T (Artix-7 50T, 2 strips, 256 tris, SXGA 1280x1024)" \
    ] \
    basys3_35t [dict create \
        part           "xc7a35tcpg236-1" \
        fpga_profile   1 \
        video_mode     0 \
        rst_active_low 0 \
        board_xdc      "constraints/boards/basys3_35t.xdc" \
        desc           "Digilent Basys 3 (Artix-7 35T, 2 strips, 256 tris, VGA 640x480)" \
    ] \
    artix7_15t [dict create \
        part           "xc7a15tcpg236-1" \
        fpga_profile   0 \
        video_mode     0 \
        rst_active_low 1 \
        board_xdc      "" \
        desc           "Generic Artix-7 15T (Minimal: 1 strip, 256 tris, VGA 640x480)" \
    ] \
    artix7_75t [dict create \
        part           "xc7a75tfgg484-1" \
        fpga_profile   2 \
        video_mode     4 \
        rst_active_low 1 \
        board_xdc      "" \
        desc           "Generic Artix-7 75T (Balanced: 4 strips, 512 tris, SXGA 1280x1024)" \
    ] \
    artix7_200t [dict create \
        part           "xc7a200tsbg484-1" \
        fpga_profile   3 \
        video_mode     4 \
        rst_active_low 1 \
        board_xdc      "" \
        desc           "Generic Artix-7 200T (High-Perf: 8 strips, 1024 tris, SXGA 1280x1024)" \
    ] \
    spartan7_50 [dict create \
        part           "xc7s50csga324-1" \
        fpga_profile   1 \
        video_mode     0 \
        rst_active_low 1 \
        board_xdc      "" \
        desc           "Generic Spartan-7 S50 (Compact: 2 strips, 256 tris, VGA 640x480)" \
    ] \
    kintex7_70t [dict create \
        part           "xc7k70tfbg676-1" \
        fpga_profile   3 \
        video_mode     4 \
        rst_active_low 1 \
        board_xdc      "" \
        desc           "Generic Kintex-7 70T (High-Perf: 8 strips, 1024 tris, SXGA 1280x1024)" \
    ] \
    zynq7_020 [dict create \
        part           "xc7z020clg400-1" \
        fpga_profile   2 \
        video_mode     3 \
        rst_active_low 1 \
        board_xdc      "" \
        desc           "Generic Zynq-7020 PL (Balanced: 4 strips, 512 tris, HD 1280x720)" \
    ] \
]
