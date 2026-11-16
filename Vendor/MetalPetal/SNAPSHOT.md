# MetalPetal 本地快照

来源：用户提供的 `/Users/dong/Downloads/MetalPetal-master/Sources`，保留 MetalPetal / MetalPetalObjectiveC 原始代码与 MIT 许可。通过解引用源码符号链接复制完整文件，保证工程可独立构建。

Package.swift 仅声明 Swift 与 Objective-C 两个源码目标，不包含原仓库示例、测试或外部依赖。工程保留导航器 folder reference 并显式声明 XCLocalSwiftPackageReference 与 product.package，兼容当前 Xcode 14.3.1。源码未改动。

SurfaceBlur shader 位于 `A7C2/Resources/Shaders/SurfaceBlur.metal`，来自 https://github.com/MetalPetal/SurfaceBlur ，MIT 许可保留为 SurfaceBlur-LICENSE。App 适配仅保留输入透明度及保护权重分母。

GPUImage3 原始 LookupFilter shader 与 BSD 许可位于相邻 `Vendor/GPUImage3/`；适配版在 `A7C2/Resources/Shaders/GPUImageLookup.metal`。

2026-11-10 修复：工作区缺失 `Sources/MetalPetal` Swift 目标，已重新从同一本地原始库解引用复制 24 个 Swift 文件。没有增加远程依赖，Swift 与 Objective-C 两个目标均包含完整文件。
