param(
    [string]$VivadoBin = 'D:\AMDDesignTools\2025.2\Vivado\bin',
    [string]$OutputDir = 'output/sim',
    [string[]]$Tests = @('tb_rf_geometry_pipeline', 'tb_rf_raster_core', 'tb_rf_scanout_bridge', 'tb_rf_system_e2e')
)

$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$FwDir     = Split-Path -Parent $ScriptDir

$OutFull   = if ([System.IO.Path]::IsPathRooted($OutputDir)) { $OutputDir } else { Join-Path $FwDir $OutputDir }
New-Item -ItemType Directory -Force -Path $OutFull | Out-Null

$xvlog = Join-Path $VivadoBin 'xvlog.bat'
$xelab = Join-Path $VivadoBin 'xelab.bat'
$xsim  = Join-Path $VivadoBin 'xsim.bat'

$IncDir = Join-Path $FwDir 'rtl/include'

$RtlFiles = @(
    'rtl/common/rf_reset_sync.v',
    'rtl/common/rf_clock_7series.v',
    'rtl/geometry/rf_mat3_mul.v',
    'rtl/geometry/rf_perspective_proj.v',
    'rtl/geometry/rf_face_cull.v',
    'rtl/geometry/rf_vertex_buffer.v',
    'rtl/geometry/rf_tri_stream.v',
    'rtl/geometry/rf_geometry_pipeline.v',
    'rtl/raster/rf_triangle_setup.v',
    'rtl/raster/rf_scanline_raster.v',
    'rtl/raster/rf_depth_test.v',
    'rtl/raster/rf_line_buffer.v',
    'rtl/raster/rf_raster_strip.v',
    'rtl/raster/rf_raster_engine.v',
    'rtl/shading/rf_shader_lut.v',
    'rtl/shading/rf_post_process.v',
    'rtl/shading/rf_compositor.v',
    'rtl/video/rf_video_timing.v',
    'rtl/video/rf_scanout_bridge.v',
    'rtl/video/rf_video_out.v',
    'rtl/rf_render_system.v',
    'examples/demo_cube_scene.v',
    'examples/demo_board_top.v',
    'examples/maze_adapter_example.v'
) | ForEach-Object { Join-Path $FwDir $_ }

Push-Location $OutFull
try {
    foreach ($tb in $Tests) {
        Write-Host "=== Running $tb ===" -ForegroundColor Cyan
        $tbPath = Join-Path $FwDir "sim/$tb.v"
        if (-not (Test-Path $tbPath)) { throw "Testbench not found: $tbPath" }

        & $xvlog -i $IncDir @RtlFiles $tbPath | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "xvlog failed for $tb" }

        & $xelab -debug off $tb -s "${tb}_sim" | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "xelab failed for $tb" }

        $logFile = Join-Path $OutFull "${tb}.log"
        & $xsim "${tb}_sim" -runall -log $logFile | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "xsim failed for $tb" }

        $logText = Get-Content -Raw $logFile
        if ($logText -notmatch "PASS:\s+$tb") {
            throw "$tb did not report PASS! Check $logFile"
        }
    }
    Write-Host "ALL RENDER FRAMEWORK SIMULATIONS PASSED!" -ForegroundColor Green
} finally {
    Pop-Location
}
