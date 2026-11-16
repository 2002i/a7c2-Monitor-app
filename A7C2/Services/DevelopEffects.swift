import Foundation
import CoreImage
import ImageIO

struct EffectControl: Identifiable {
    let key: String
    let title: String
    let range: ClosedRange<Double>
    let initial: Double
    var id: String { key }
    init(_ key: String, _ title: String, _ range: ClosedRange<Double>, _ initial: Double) {
        self.key = key; self.title = title; self.range = range; self.initial = initial
    }
}

enum DevelopEffectKind: String, Codable, CaseIterable, Identifiable {
    case colorMatrix, colorLookup, opacity, exposure, saturation, brightness, contrast, invert, vibrance, rgbCurves, colorGrading
    case layer, maskBlend, transform, crop, pixelate, convolution, gaussian, definition, sobel, unsharp, boxBlur
    case skinSmoothing, clahe, lensBlur, surfaceBlur, bulge, chromaKey, colorHalftone, dotScreen, roundCorners, coreImage
    var id: String { rawValue }
    var title: String {
        switch self {
        case .colorMatrix: return "颜色矩阵"; case .colorLookup: return "颜色查找 / 512×512 LUT"
        case .opacity: return "不透明度"; case .exposure: return "曝光"; case .saturation: return "饱和度"
        case .brightness: return "亮度"; case .contrast: return "对比度"; case .invert: return "颜色反转"
        case .vibrance: return "活力 / 自然饱和度"; case .rgbCurves: return "RGB 色调曲线"; case .colorGrading: return "色轮与分级"
        case .layer: return "图层与多层合成"; case .maskBlend: return "与蒙版混合"; case .transform: return "变换"
        case .crop: return "裁剪"; case .pixelate: return "像素化"; case .convolution: return "MPS 卷积"
        case .gaussian: return "MPS 高斯模糊"; case .definition: return "MPS 清晰度"; case .sobel: return "MPS Sobel"
        case .unsharp: return "MPS 锐化蒙版"; case .boxBlur: return "MPS 盒状模糊"; case .skinSmoothing: return "高通皮肤平滑"
        case .clahe: return "CLAHE 局部对比度"; case .lensBlur: return "六边形散景模糊"; case .surfaceBlur: return "表面模糊"
        case .bulge: return "凸起畸变"; case .chromaKey: return "色键混合"; case .colorHalftone: return "彩色半色调"
        case .dotScreen: return "点阵屏幕"; case .roundCorners: return "圆角"; case .coreImage: return "Core Image 滤镜"
        }
    }
    var category: String {
        switch self {
        case .layer, .maskBlend, .chromaKey: return "图层与合成"
        case .transform, .crop, .bulge, .roundCorners: return "几何与画幅"
        case .convolution, .gaussian, .definition, .sobel, .unsharp, .boxBlur, .skinSmoothing, .clahe, .lensBlur, .surfaceBlur, .pixelate, .colorHalftone, .dotScreen: return "细节与效果"
        case .coreImage: return "Core Image"
        default: return "颜色与曲线"
        }
    }
    /// Spatial controls use a percentage of the shorter image edge, so previews
    /// and full-resolution exports have the same apparent radius.
    var controls: [EffectControl] {
        switch self {
        case .opacity: return [.init("amount", "不透明度", 0...1, 1)]
        case .exposure: return [.init("amount", "曝光 EV", -4...4, 0)]
        case .saturation: return [.init("amount", "饱和度", 0...2, 1)]
        case .brightness: return [.init("amount", "亮度", -1...1, 0)]
        case .contrast: return [.init("amount", "对比度", 0...2, 1)]
        case .vibrance: return [.init("amount", "活力", -1...1, 0), .init("skin", "保护肤色", 0...1, 1)]
        case .colorLookup: return [.init("amount", "强度", 0...1, 1)]
        case .layer, .maskBlend: return [.init("opacity", "图层不透明度", 0...1, 1), .init("x", "水平位置", -1...1, 0), .init("y", "垂直位置", -1...1, 0), .init("scale", "缩放", 0.05...3, 1), .init("rotation", "旋转 °", -180...180, 0)]
        case .transform: return [.init("rotation", "旋转 °", -180...180, 0), .init("scale", "缩放", 0.05...3, 1), .init("x", "水平位移", -1...1, 0), .init("y", "垂直位移", -1...1, 0), .init("flipX", "水平翻转", 0...1, 0), .init("flipY", "垂直翻转", 0...1, 0)]
        case .crop: return [.init("x", "左边距", 0...0.95, 0), .init("y", "上边距", 0...0.95, 0), .init("width", "保留宽度", 0.05...1, 1), .init("height", "保留高度", 0.05...1, 1)]
        case .pixelate: return [.init("radius", "像素块 %", 0.05...8, 1)]
        case .convolution: return [.init("bias", "偏置", -1...1, 0)]
        case .gaussian, .boxBlur: return [.init("radius", "半径 %", 0...6, 0.5)]
        case .definition: return [.init("amount", "清晰度", 0...2, 0.5)]
        case .sobel: return [.init("mode", "模式 0 原色 / 1 灰度 / 2 反相", 0...2, 0)]
        case .unsharp: return [.init("radius", "半径 %", 0.01...4, 0.3), .init("amount", "锐化强度", 0...1, 0.5), .init("threshold", "阈值", 0...0.99, 0)]
        case .skinSmoothing: return [.init("amount", "平滑强度", 0...1, 0.5), .init("radius", "半径 %", 0.05...4, 0.7)]
        case .clahe: return [.init("clip", "对比度限制", 1...8, 2), .init("tiles", "网格数量", 2...16, 8)]
        case .lensBlur: return [.init("radius", "散景半径 %", 0...6, 1), .init("brightness", "高光亮度", 0...1, 0.2), .init("angle", "角度 °", 0...180, 0)]
        case .surfaceBlur: return [.init("radius", "半径 %", 0.05...2, 0.4), .init("threshold", "边缘阈值", 1...100, 10)]
        case .bulge: return [.init("radius", "半径 %", 1...100, 40), .init("amount", "凸起强度", -0.9...1, 0.5), .init("x", "中心 X", 0...1, 0.5), .init("y", "中心 Y", 0...1, 0.5)]
        case .chromaKey: return [.init("red", "键色 R", 0...1, 0), .init("green", "键色 G", 0...1, 1), .init("blue", "键色 B", 0...1, 0), .init("threshold", "阈值", 0...1, 0.4), .init("smoothing", "羽化", 0.001...1, 0.1)]
        case .colorHalftone, .dotScreen: return [.init("radius", "网点大小 %", 0.1...5, 1), .init("angle", "角度 °", 0...180, 45)]
        case .roundCorners: return [.init("radius", "圆角 %", 0...50, 8), .init("continuous", "连续曲线", 0...1, 0)]
        default: return []
        }
    }
}

enum DevelopBlendMode: String, CaseIterable, Codable, Identifiable {
    case normal = "Normal", multiply = "Multiply", overlay = "Overlay", screen = "Screen", hardLight = "HardLight", softLight = "SoftLight"
    case darken = "Darken", lighten = "Lighten", colorDodge = "ColorDodge", add = "Add", colorBurn = "ColorBurn", linearBurn = "LinearBurn"
    case lighterColor = "LighterColor", darkerColor = "DarkerColor", vividLight = "VividLight", linearLight = "LinearLight", pinLight = "PinLight", hardMix = "HardMix"
    case difference = "Difference", exclusion = "Exclusion", subtract = "Subtract", divide = "Divide", hue = "Hue", saturation = "Saturation", color = "Color", luminosity = "Luminosity"
    case colorLookup = "ColorLookup512x512", custom = "A7C2Custom"
    var id: String { rawValue }
    var title: String {
        let names = ["普通", "正片叠底", "叠加", "滤色", "强光", "柔光", "变暗", "变亮", "颜色减淡", "添加（线性减淡）", "颜色加深", "线性加深", "浅色", "深色", "亮光", "线性光", "点光", "实色混合", "差值", "排除", "减去", "划分", "色相", "饱和度", "颜色", "明度", "ColorLookup512×512", "自定义混合"]
        return names[Self.allCases.firstIndex(of: self)!]
    }
}

struct DevelopParameter: Codable, Equatable {
    enum Kind: String, Codable { case number, vector, color, text, attributedText, data, image, transform, vectorArray, colorSpace, barcode, model, calibration, metadata }
    var kind: Kind
    var values: [Double] = []
    var text = ""
    var asset: String?
}

struct DevelopEffect: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: DevelopEffectKind
    var enabled = true
    var mix = 1.0
    var values: [String: Double] = [:]
    var matrix = [1.0,0,0,0,0, 0,1,0,0,0, 0,0,1,0,0, 0,0,0,1,0]
    var curves = Array(repeating: [0.0,0.25,0.5,0.75,1], count: 4)
    var grading = Array(repeating: [0.0,0,0], count: 3)
    var asset: String?
    var mask: String?
    var invertMask = false
    var blendMode = DevelopBlendMode.normal
    var formula = "float4 blend(float4 backdrop, float4 source) { return float4(mix(backdrop.rgb, source.rgb, 0.5), source.a); }"
    var filterName: String?
    var inputs: [String: DevelopParameter] = [:]
    var title: String { filterName.map { CIFilter.localizedName(forFilterName: $0) ?? $0 } ?? kind.title }
    init(_ kind: DevelopEffectKind) {
        self.kind = kind
        for control in kind.controls { values[control.key] = control.initial }
        if kind == .convolution { matrix = [0,0,0,0,1,0,0,0,0] }
    }
    func value(_ key: String) -> Double { values[key] ?? kind.controls.first { $0.key == key }?.initial ?? 0 }
    func validate() throws {
        for p in inputs.values {
            switch p.kind {
            case .number: guard p.values.count == 1 else { throw CubeError.invalid("数值参数无效。") }
            case .vector: guard !p.values.isEmpty && p.values.count <= 64 else { throw CubeError.invalid("向量参数无效。") }
            case .color: guard p.values.count == 4 else { throw CubeError.invalid("RGBA 参数无效。") }
            case .transform: guard p.values.count == 6 else { throw CubeError.invalid("仿射变换参数无效。") }
            default: break
            }
        }
        guard mix.isFinite, (0...1).contains(mix), values.values.allSatisfy(\.isFinite), matrix.allSatisfy(\.isFinite),
              curves.count == 4, curves.allSatisfy({ $0.count == 5 && $0.allSatisfy { $0.isFinite && (0...1).contains($0) } }),
              grading.count == 3, grading.allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isFinite) }),
              inputs.values.allSatisfy({ $0.values.allSatisfy(\.isFinite) }), formula.utf8.count <= 16_384 else { throw CubeError.invalid("效果参数无效：\(title)") }
        for control in kind.controls { guard control.range.contains(value(control.key)) else { throw CubeError.invalid("参数超出范围：\(control.title)") } }
        if kind == .colorMatrix && matrix.count != 20 { throw CubeError.invalid("颜色矩阵必须是 4×5。") }
        if kind == .convolution && matrix.count != 9 { throw CubeError.invalid("卷积核必须是 3×3。") }
        for name in [asset, mask].compactMap({ $0 }) + inputs.values.compactMap(\.asset) { _ = try DevelopAssets.url(for: name) }
    }
}

/// Asset references in recipes are basenames, never external paths. The imported
/// immutable copy survives file-provider access and app relaunches.
enum DevelopAssets {
    static var directory: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("DevelopAssets", isDirectory: true) }
    static func url(for name: String) throws -> URL {
        guard !name.isEmpty, name == (name as NSString).lastPathComponent, !name.contains("\\"), name != ".", name != ".." else { throw PhotoError.invalidSourceFile }
        let file = directory.appendingPathComponent(name)
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw PhotoError.invalidSourceFile }
        return file
    }
    static func storePNG(_ data: Data) throws -> String {
        guard data.count <= 64*1024*1024, CGImageSourceCreateWithData(data as CFData, nil) != nil else { throw CameraError.invalidImage }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".png"; try data.write(to: directory.appendingPathComponent(name), options: .atomic); return name
    }
    static func importFile(_ source: URL, requireImage: Bool = true) throws -> String {
        let scoped = source.startAccessingSecurityScopedResource(); defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let props = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard props.isRegularFile == true, let size = props.fileSize, size > 0, size <= 256*1024*1024 else { throw CubeError.invalid("素材需为不超过 256 MB 的有效文件。") }
        if requireImage {
            guard let image = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(image) > 0,
                  let p = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                  let width = p[kCGImagePropertyPixelWidth] as? NSNumber, let height = p[kCGImagePropertyPixelHeight] as? NSNumber,
                  width.doubleValue*height.doubleValue <= 120_000_000 else { throw CubeError.invalid("无法读取素材图片或图片超过 1.2 亿像素。") }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = source.pathExtension.filter { $0.isLetter || $0.isNumber }.prefix(12)
        let name = UUID().uuidString + (ext.isEmpty ? "" : "." + ext)
        try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent(name))
        return name
    }
}
