# 配置与行周期预算

[返回项目首页](../README.md)

## 数据流

| 阶段 | 主要模块 | 工作内容 |
| --- | --- | --- |
| 几何 | [rf_geometry_pipeline](../rtl/geometry/rf_geometry_pipeline.v) | 按帧采样模型与相机变换，投影顶点并按索引组装三角形 |
| 光栅 | [rf_raster_engine](../rtl/raster/rf_raster_engine.v) | 共享三角形预处理结果，各条带独立筛选包围盒并计算扫描线跨度 |
| 着色与深度 | [rf_shader_lut](../rtl/shading/rf_shader_lut.v)、[rf_line_buffer](../rtl/raster/rf_line_buffer.v) | 查表着色，按深度更新颜色和深度双行缓存 |
| 合成与输出 | [rf_render_system](../rtl/rf_render_system.v)、[rf_scanout_bridge](../rtl/video/rf_scanout_bridge.v) | 叠加图层、调光，经过双时钟行 FIFO 后缩放并输出 |

外部前端需设置 `USE_EXTERNAL_TRI_STREAM=1`。顶点采用有符号 Q10.10，屏幕坐标以视口中心为原点，向右和向下为正。输入三角形按屏幕逆时针排列。仅在 `valid && ready` 时传输，反压时保持数据，末个三角形传输完成后下一拍拉高 `ext_tri_frame_done` 一个周期。详见 [接口定义](../rtl/include/rf_defs.vh)。

## 资源档位

| `FPGA_PROFILE` | 并行条带 | 可缓存三角形数 | 顶点容量 |
| --- | ---: | ---: | ---: |
| MINIMAL | 1 | 256 | 256 |
| COMPACT | 2 | 256 | 512 |
| BALANCED | 4 | 512 | 1024 |
| HIGH_PERF | 8 | 1024 | 2048 |

各条带保存同一份三角形记录。表中的容量是存储上限，实际帧率还取决于同一行内图元的重叠程度和最忙条带的处理时间。渲染宽度应能被条带数整除。

[板卡配置表](../scripts/rf_profiles.tcl) 中的 `nexys_a7_100t`、`nexys_a7_50t` 和 `basys3_35t` 附有引脚约束。[构建脚本](../scripts/build_framework.tcl) 支持 `synth_only`、`impl` 和 `bitstream` 三个阶段。更换器件后请单独核对资源和布线时序。

## 实时显示限制

当前逻辑扫描每四个渲染时钟推进一个像素位置。每个源行至少花费 `4 × (RENDER_WIDTH + SOURCE_H_BLANK)` 拍。显示端平均为每个源行提供 `水平总像素 × SCALE_Y × 渲染频率 / 像素频率` 拍。行 FIFO 能缓冲短时波动，持续供给不足时仍会缺行。

下表来自 100 MHz 渲染时钟、默认 128 个水平空白位置、上游始终就绪的桥接行为仿真。测试逐行检查一帧内视口的首个像素。渲染复杂场景时还需检查首行准备时间和后续各行的耗时。

| 逻辑场景 | 物理输出 | 缩放 X × Y | 最少周期 / 可用周期（约） | 桥接结果 |
| --- | --- | --- | ---: | --- |
| 640×480 | 1280×1024 | 2 × 2 | 3072 / 3126 | 无缺行 |
| 400×300 | 800×600 | 2 × 2 | 2112 / 5280 | 无缺行 |
| 640×360 | 1280×720 | 2 × 2 | 3072 / 4444 | 无缺行 |
| 800×600 | 800×600 | 1 × 1 | 3712 / 2640 | 缺行 |
| 640×480 | 1024×768 | 1 × 1 | 3072 / 2068 | 缺行 |
| 640×480 | 1280×720 | 2 × 1 | 3072 / 2222 | 缺行 |

桥接器使用 10 位源坐标，需满足 `RENDER_WIDTH + SOURCE_H_BLANK <= 1024` 和 `RENDER_HEIGHT < 1024`。切换显示模式时请同时确认视口在显示有效区内。`display_ready` 表示首行元数据就绪，整帧完整性需要另行检查。
