`ifndef RF_PROFILES_VH
`define RF_PROFILES_VH

// ============================================================================
// AMD/Xilinx 7-Series FPGA Resource-Scaling Profiles
// ============================================================================
// Selects strip parallelism, per-strip triangle cache capacity, and vertex
// cache depth to fit the LUT, BRAM36, and DSP48E1 budgets across the 7-Series
// family (Artix-7, Spartan-7, Kintex-7, Zynq-7000).
//
// Reference 7-Series Device Resources (approximate):
//   - xc7a15t / xc7s25 / xc7z010 :  10k-17k LUT,  25-60 BRAM36,  45-80  DSP48E1 -> PROFILE_MINIMAL
//   - xc7a35t / xc7a50t / xc7s50 :  20k-32k LUT,  50-75 BRAM36,  90-120 DSP48E1 -> PROFILE_COMPACT
//   - xc7a75t / xc7a100t/ xc7z020:  47k-63k LUT, 105-140 BRAM36, 180-240 DSP48E1 -> PROFILE_BALANCED
//   - xc7a200t/ xc7k70t / xc7k160: 100k-134k LUT, 135-365 BRAM36, 240-740 DSP48E1 -> PROFILE_HIGH_PERF

`define RF_PROFILE_MINIMAL    0
`define RF_PROFILE_COMPACT    1
`define RF_PROFILE_BALANCED   2
`define RF_PROFILE_HIGH_PERF  3

// Profile -> Default Strip Count (must divide RENDER_WIDTH evenly)
`define RF_PROFILE_STRIPS(p) \
    (((p) == `RF_PROFILE_MINIMAL)   ? 1 : \
     ((p) == `RF_PROFILE_COMPACT)   ? 2 : \
     ((p) == `RF_PROFILE_HIGH_PERF) ? 8 : 4)

// Profile -> Default Per-Strip Triangle Record Capacity (power of 2)
`define RF_PROFILE_TRI_CAP(p) \
    (((p) == `RF_PROFILE_MINIMAL)   ? 256  : \
     ((p) == `RF_PROFILE_COMPACT)   ? 256  : \
     ((p) == `RF_PROFILE_HIGH_PERF) ? 1024 : 512)

// Profile -> Default Vertex Buffer Address Bits (2^N vertices per bank)
`define RF_PROFILE_VTX_BITS(p) \
    (((p) == `RF_PROFILE_MINIMAL)   ? 8  : \
     ((p) == `RF_PROFILE_COMPACT)   ? 9  : \
     ((p) == `RF_PROFILE_HIGH_PERF) ? 11 : 10)

`endif
