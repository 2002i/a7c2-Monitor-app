# 调色效果与模板

## 实际处理后端

`PhotoDevelopRenderer` actor 复用 Metal Core Image 上下文和 `MetalDevelopEngine`。原有基础调色、HSL、`.cube` 后串联高级效果，按列表从上到下处理；输入及中间纹理使用 RGBA16Float，输入输出明确指定 sRGB。预览与完整尺寸导出重建同一配方。空间半径以短边百分比表示；通用 Core Image 的像素距离在预览时按源图比例缩放。

MetalPetal 使用用户提供的本地源码，作为无远程依赖的 Swift Package 嵌入工程。GPUImage3 的 512×512 查找 shader 已按 MetalPetal 的顶点 / 参数绑定适配；保留原算法与许可。表面模糊使用官方 SurfaceBlur Metal shader，补充透明度保留与除零保护。

## 效果覆盖

| 功能 | 后端与交互 |
| --- | --- |
| 颜色矩阵 | MTIColorMatrixFilter，4×5 RGBA / 偏置编辑，灰度、复古、重置 |
| 颜色查找 | 512×512 使用 GPUImage3 shader；其他受支持图表使用 MTIColorLookupFilter；`.cube` 从底部库应用 |
| 不透明度、曝光、饱和度、亮度、对比度、反转 | MetalPetal 对应原生滤镜，强度及参数可编辑 |
| 活力 | MTIVibranceFilter，包含肤色保护 |
| RGB 色调曲线 | MTIRGBToneCurveFilter，RGB 合成及 R / G / B 独立五点曲线可拖动 |
| 色轮与分级 | 三个色域的色相 / 饱和度 / 亮度及平衡生成 32³ sRGB LUT，参与保存和导出 |
| 混合模式 | 28 种：普通、正片叠底、叠加、滤色、强光、柔光、变暗、变亮、颜色减淡、添加、颜色加深、线性加深、浅色、深色、亮光、线性光、点光、实色混合、差值、排除、减去、划分、色相、饱和度、颜色、明度、ColorLookup512×512、自定义 |
| 多层合成 | 连续完整强度的普通图层批量使用 MTIMultilayerCompositingFilter；其他情况按相同顺序串联 MTIBlendFilter；每层独立图片、位置、缩放、旋转、透明度及蒙版 |
| 自定义混合 | 编辑 Metal `float4 blend(float4 backdrop, float4 source)`，点击应用后先编译检查，再注册 MTIBlendModes；错误显示在界面 |
| 与蒙版混合 | MTIBlendWithMaskFilter；导入图片或绘制灰度蒙版，支持反转、画笔大小、显示 / 隐藏笔、撤销、清空 |
| 变换、裁剪 | 固定画布的平移 / 缩放 / 旋转 / 翻转；自由 / 1:1 / 3:2 / 16:9 裁剪、拖动定位和右下角调整大小 |
| 像素化 | MTIPixellateFilter，可调像素块 |
| MPS 卷积 | 3×3 自定义核、偏置、锐化 / 边缘 / 归一化预设 |
| MPS 高斯、清晰度、Sobel、锐化蒙版、盒状模糊 | MetalPetal 对应 MPS 滤镜及参数 |
| 高通皮肤平滑、CLAHE、六边形散景 | MetalPetal 内置实现；散景可绘制 CoC 蒙版，白色模糊、黑色清晰 |
| 表面模糊 | SurfaceBlur 双边滤波 shader，半径和边缘阈值 |
| 凸起、色键、彩色半色调、点阵、圆角 | 对应原生滤镜；键色 RGB / 阈值 / 羽化；圆形与连续曲线圆角 |
| Core Image 全目录 | 运行时读取系统 CIFilter 名称与属性，搜索、分类并动态生成参数编辑器，通过 MTICoreImageKernel 串入处理图 |

除改变输出尺寸的效果外，可控制整体效果混合；多数效果可增加独立效果蒙版。图层 / 散景蒙版由相应原生滤镜处理。Core Image 参数包括数值、向量、颜色、图像、仿射变换、文字、富文本、原始数据、向量数组、色彩空间及专用对象。

## 模板与素材

`.a7look` 是目录文档包，包含 version 1 的 `manifest.json`、`assets/`、可选 `lookup.cube` 与 `preview.jpg`。保存时复制引用素材，加载时生成新的内部 UUID 路径，避免依赖文件提供器的临时权限。效果、图层、曲线、色轮、通用 CI 参数和自定义混合公式均被编码。内部素材位于 Documents/DevelopAssets，模板位于 Documents/DevelopTemplates。

导入失败、丢失素材、无效矩阵、无法编译的 Metal 公式或无效滤镜输出会显示原因，保留上一次有效预览并禁用成片导出。

## 系统滤镜所需资源

目录列出当前 iOS 提供的全部 Core Image 滤镜；可用数量随系统变化。通用面板保留原生滤镜的参数语义，专用资源需用户导入：

- 多输入合成滤镜需要额外图片；数据参数支持文件、UTF-8 和 `base64:`。
- 条码描述符从导入的有效条码图片中通过 Vision 提取。
- Core ML 滤镜需要兼容的 `.mlmodel`，导入后本地编译。
- 深度校正需要包含 AVDepthData 与相机标定的 HEIF；元数据滤镜需要带有效图像元数据的文件。
- ColorCube 原始数据必须与所选维度匹配；常规调色可使用专用 LUT 图表或 `.cube` 库。
- 部分滤镜改变尺寸、生成透明边缘或无限画布；无限输出限定为当前画布，有限输出使用实际尺寸。

目录及参数输入已接通，但并非每种机型与所有专用资源组合都已经验收。无 Metal、设备不支持的 MPS / 皮肤平滑、缺少专用输入时明确报错。RAW、Core ML、深度和高分辨率性能仍需相应实机素材验证。

## 源码依据

- 本地 GPUImage3 `LookupFilter.metal` 与 MetalPetal `Sources/`，依赖快照见 [说明](../Vendor/MetalPetal/SNAPSHOT.md)。
- [自定义混合模式原作者说明](https://github.com/MetalPetal/MetalPetal/issues/70#issuecomment-792430483)
- [SurfaceBlur](https://github.com/MetalPetal/SurfaceBlur)
- [高通皮肤平滑](https://github.com/YuAo/YUCIHighPassSkinSmoothing)、[CLAHE](https://github.com/YuAo/Accelerated-CLAHE)、[六边形散景](https://github.com/YuAo/HexagonalBokehBlur) 对应 MetalPetal 内置实现。

许可随 App 的 ThirdPartyNotices.txt 分发。

## 验证结果

88 项 iOS 测试通过，其中 16 项高级效果测试覆盖专用效果渲染与导出、所有混合模式、512 LUT、蒙版、矩阵与 RGB 通道、色轮、图层排序与旋转、透明度、裁剪、3200×1920 预览 / 全尺寸尺度、CI 默认参数单位与模板资源恢复。模拟器及 ARM64 iPhone 构建通过。实际截图与尚需实机验证的范围见 [验收记录](../design-qa.md)。
