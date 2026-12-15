# FPGA_Render

FPGA_Render 是面向 AMD/Xilinx 7 系列 FPGA 的轻量级 3D 渲染框架，使用 Verilog 实现。它把画面分成多个并行条带，显示当前行的同时绘制下一行。颜色和深度按行缓存，无需外部 DDR 存放整帧图像。

![Vivado 行为仿真输出的彩色立方体与棋盘格底板](docs/cube.png)

上图来自 [端到端仿真](sim/tb_rf_system_e2e.v)，将 320×240 场景以 2 倍整数缩放输出到 640×480。

## 接入场景

[渲染顶层](rtl/rf_render_system.v) 提供两种输入方式。内置几何前端读取顶点和索引，完成定点变换、投影及背面剔除，可参考 [立方体示例](examples/demo_cube_scene.v)。已有几何引擎时，可按 [外部三角形流示例](examples/maze_adapter_example.v) 接入投影后的顶点，复用光栅化、深度测试和显示链路。

[板级示例](examples/demo_board_top.v) 默认面向 Nexys A7-100T，使用 100 MHz 渲染时钟和四个并行条带，将 640×480 场景放大到 1280×960，居中输出到 1280×1024 VGA。拨码开关 SW0 至 SW3 分别控制测试图、暂停旋转、暗角和增亮。

## 快速运行

在 Windows PowerShell 中进入仓库根目录，将 `$bin` 改为本机 Vivado 的 `bin` 目录。以下命令依次运行四项 xsim 回归和 Nexys A7-100T 示例综合。

```powershell
$bin = 'D:\AMDDesignTools\2025.2\Vivado\bin'
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\run_sim.ps1 -VivadoBin $bin
& "$bin\vivado.bat" -mode batch -source scripts/build_framework.tcl -tclargs nexys_a7_100t output/nexys synth_only
```

仿真帧保存在 `output/sim/rf_e2e_frame.ppm`。安装 Pillow 后，可运行 `python tools/ppm_to_png.py output/sim/rf_e2e_frame.ppm` 导出 PNG。

**使用限制**　实时显示取决于逐行渲染耗时和输出速率。当前默认扫描速度下，原生 800×600 等配置会缺行。更换分辨率或场景前，请查看 [配置与行周期预算](docs/configuration.md)。
