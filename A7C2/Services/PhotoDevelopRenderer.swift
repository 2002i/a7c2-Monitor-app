import CoreImage
import ImageIO
import Metal
import UIKit
import UniformTypeIdentifiers

struct HSLAdjustment: Codable, Equatable {
    var hue = 0.0
    var saturation = 0.0
    var luminance = 0.0
}

/// Values describe a recipe; the source file is never mutated by the renderer.
struct PhotoAdjustments: Codable, Equatable {
    var exposure = 0.0
    var contrast = 0.0
    var highlights = 0.0
    var shadows = 0.0
    var whites = 0.0
    var blacks = 0.0
    var saturation = 0.0
    var vibrance = 0.0
    var temperature = 6500.0
    var tint = 0.0
    var sharpness = 0.0
    var vignette = 0.0
    var curveShadows = 0.25
    var curveMidtones = 0.5
    var curveHighlights = 0.75
    var hsl = Array(repeating: HSLAdjustment(), count: 8)
}

struct PhotoDevelopRecipe: Codable, Equatable {
    var version = 1
    var adjustments = PhotoAdjustments()
    var lutFilename: String?
    var lutIntensity = 1.0
    var effects: [DevelopEffect]?

    func validate() throws {
        let a = adjustments
        guard (effects?.count ?? 0) <= 128 else { throw CubeError.invalid("最多支持 128 个效果。") }
        for effect in effects ?? [] where effect.enabled { try effect.validate() }
        let finite = [a.exposure, a.contrast, a.highlights, a.shadows, a.whites, a.blacks,
                      a.saturation, a.vibrance, a.temperature, a.tint, a.sharpness, a.vignette,
                      a.curveShadows, a.curveMidtones, a.curveHighlights, lutIntensity]
        guard version == 1, a.hsl.count == 8, finite.allSatisfy(\.isFinite),
              a.hsl.allSatisfy({ $0.hue.isFinite && $0.saturation.isFinite && $0.luminance.isFinite }),
              (0...1).contains(lutIntensity), (2500...10000).contains(a.temperature),
              (-4...4).contains(a.exposure), (0...1).contains(a.curveShadows),
              (0...1).contains(a.curveMidtones), (0...1).contains(a.curveHighlights) else {
            throw CubeError.invalid("调色参数无效，无法恢复这份配方。")
        }
    }
}

enum PhotoExportFormat: String, CaseIterable, Identifiable, Codable {
    case jpeg, png, tiff
    var id: String { rawValue }
    var title: String {
        switch self { case .jpeg: return "JPEG"; case .png: return "PNG"; case .tiff: return "TIFF 16-bit" }
    }
    var fileExtension: String { self == .jpeg ? "jpg" : (self == .tiff ? "tif" : "png") }
    var type: UTType { self == .jpeg ? .jpeg : (self == .tiff ? .tiff : .png) }
}

struct DevelopSource {
    let preview: UIImage
    let width: Int
    let height: Int
}

/// A reusable Metal-backed Core Image graph, following GPUImage3's chained
/// operations and MetalPetal's reusable context / lazy image evaluation model.
actor PhotoDevelopRenderer {
    private let context: CIContext
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var sourceURL: URL?
    private var sourceImage: CIImage?
    private var previewInput: CIImage?
    private var properties: [String: Any] = [:]
    private var hslKey: [HSLAdjustment] = []
    private var hslData: Data?
    private var advanced: MetalDevelopEngine?

    init() {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh]
        if let device = MTLCreateSystemDefaultDevice() { context = CIContext(mtlDevice: device, options: options); advanced = try? MetalDevelopEngine(device: device) }
        else { context = CIContext(options: options) }
    }

    func load(_ url: URL, isRAW: Bool) throws -> DevelopSource {
        try Task.checkCancellation()
        sourceURL = nil; sourceImage = nil; previewInput = nil
        let image: CIImage?
        if isRAW {
            // Decode the sensor data, never an embedded JPEG thumbnail.
            image = CIFilter(imageURL: url, options: [.allowDraftMode: false])?.outputImage
        } else {
            image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
        }
        guard let input = image, input.extent.width.isFinite, input.extent.height.isFinite,
              input.extent.width > 0, input.extent.height > 0,
              input.extent.width * input.extent.height <= 120_000_000 else {
            throw CubeError.invalid(isRAW ? "此设备不能解码这份 RAW 原片，可以直接导出原文件。" : "无法解码此图片，支持 JPEG、HEIF、PNG、TIFF 和设备支持的 RAW。")
        }
        let normalized = input.transformed(by: CGAffineTransform(translationX: -input.extent.minX, y: -input.extent.minY))
        let scale = min(1, 1600 / max(input.extent.width, input.extent.height))
        let small = normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let bitmap = context.createCGImage(small, from: small.extent, format: .RGBA8, colorSpace: colorSpace) else {
            throw CubeError.invalid("无法创建调色预览。")
        }
        try Task.checkCancellation()
        sourceURL = url; sourceImage = normalized
        // Both preview and export enter the same graph in sRGB with orientation baked once.
        previewInput = CIImage(cgImage: bitmap)
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        } else { properties = [:] }
        return DevelopSource(preview: UIImage(cgImage: bitmap), width: Int(normalized.extent.width), height: Int(normalized.extent.height))
    }

    func loadSample(_ image: UIImage) throws -> DevelopSource {
        guard let cg = image.cgImage else { throw CameraError.invalidImage }
        let input = CIImage(cgImage: cg)
        sourceURL = nil; sourceImage = input; properties = [:]
        let ratio = min(1, 1600 / max(input.extent.width, input.extent.height))
        previewInput = input.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
        guard let bitmap = context.createCGImage(previewInput!, from: previewInput!.extent, format: .RGBA8, colorSpace: colorSpace) else { throw CameraError.invalidImage }
        return DevelopSource(preview: UIImage(cgImage: bitmap), width: cg.width, height: cg.height)
    }

    func preview(recipe: PhotoDevelopRecipe, cube: CubeLUT?) throws -> UIImage {
        try Task.checkCancellation()
        guard let input = previewInput else { throw PhotoError.missingFile }
        let output = try graph(input, recipe: recipe, cube: cube)
        guard let cg = context.createCGImage(output,from: output.extent,format: .RGBA8,colorSpace: colorSpace,deferred: false) else {
            throw CubeError.invalid("调色预览失败。")
        }
        try Task.checkCancellation()
        return UIImage(cgImage: cg)
    }

    func thumbnail(cube: CubeLUT?) throws -> UIImage {
        try Task.checkCancellation()
        guard let input = previewInput else { throw PhotoError.missingFile }
        let scale = min(1, 240 / max(input.extent.width, input.extent.height))
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        var recipe = PhotoDevelopRecipe()
        recipe.lutFilename = cube == nil ? nil : "thumbnail"
        let output = try graph(small, recipe: recipe, cube: cube)
        guard let cg = context.createCGImage(output, from: small.extent, format: .RGBA8, colorSpace: colorSpace) else {
            throw CameraError.invalidImage
        }
        return UIImage(cgImage: cg)
    }

    func export(recipe: PhotoDevelopRecipe, cube: CubeLUT?, format: PhotoExportFormat) throws -> Data {
        try Task.checkCancellation()
        guard let input = sourceImage else { throw PhotoError.missingFile }
        var output = try graph(input, recipe: recipe, cube: cube)
        if format == .jpeg { output = output.composited(over: CIImage(color: .white).cropped(to: output.extent)) }
        guard let cg = context.createCGImage(output, from: output.extent,
                                            format: format == .tiff ? .RGBA16 : .RGBA8, colorSpace: colorSpace, deferred: false) else {
            throw CubeError.invalid("全分辨率渲染失败，请释放设备空间后重试。")
        }
        try Task.checkCancellation()
        var metadata = properties
        metadata[kCGImagePropertyOrientation as String] = 1
        metadata[kCGImagePropertyPixelWidth as String] = cg.width
        metadata[kCGImagePropertyPixelHeight as String] = cg.height
        metadata[kCGImagePropertyDepth as String] = format == .tiff ? 16 : 8
        metadata[kCGImagePropertyThumbnailImages as String] = nil
        metadata[kCGImageDestinationLossyCompressionQuality as String] = 0.98
        var exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension as String] = cg.width
        exif[kCGImagePropertyExifPixelYDimension as String] = cg.height
        metadata[kCGImagePropertyExifDictionary as String] = exif
        var tiff = metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation as String] = 1
        metadata[kCGImagePropertyTIFFDictionary as String] = tiff
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, format.type.identifier as CFString, 1, nil) else {
            throw CubeError.invalid("无法创建导出文件。")
        }
        CGImageDestinationAddImage(destination, cg, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CubeError.invalid("图片编码失败。") }
        try Task.checkCancellation()
        return bytes as Data
    }

    private func graph(_ input: CIImage, recipe: PhotoDevelopRecipe, cube: CubeLUT?) throws -> CIImage {
        try recipe.validate()
        let a = recipe.adjustments
        var image = input
        // White balance → exposure → tonal controls → HSL → curve → LUT → detail.
        if a.temperature != 6500 || a.tint != 0 {
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: a.temperature, y: a.tint)])
        }
        if a.exposure != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: a.exposure]) }
        if a.highlights != 0 || a.shadows != 0 {
            image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 1 + a.highlights / 100, "inputShadowAmount": a.shadows / 100])
        }
        if a.whites != 0 || a.blacks != 0 {
            let offset = a.blacks / 500, slope = 1 + (a.whites - a.blacks) / 500
            image = image.applyingFilter("CIColorPolynomial", parameters: Dictionary(uniqueKeysWithValues:
                ["inputRedCoefficients", "inputGreenCoefficients", "inputBlueCoefficients"].map { ($0, CIVector(x: offset, y: slope, z: 0, w: 0)) }))
        }
        if a.contrast != 0 || a.saturation != 0 {
            image = image.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1 + a.contrast / 100, kCIInputSaturationKey: 1 + a.saturation / 100])
        }
        if a.vibrance != 0 { image = image.applyingFilter("CIVibrance", parameters: [kCIInputAmountKey: a.vibrance / 100]) }
        if a.hsl.contains(where: { $0 != HSLAdjustment() }) {
            guard a.hsl.count == 8 else { throw CubeError.invalid("HSL 参数无效。") }
            if hslKey != a.hsl { hslData = Self.makeHSLCube(a.hsl); hslKey = a.hsl }
            image = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": 32, "inputCubeData": hslData!, "inputColorSpace": colorSpace])
        }
        if a.curveShadows != 0.25 || a.curveMidtones != 0.5 || a.curveHighlights != 0.75 {
            image = image.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: a.curveShadows),
                "inputPoint2": CIVector(x: 0.5, y: a.curveMidtones), "inputPoint3": CIVector(x: 0.75, y: a.curveHighlights),
                "inputPoint4": CIVector(x: 1, y: 1)])
        }
        if let cube {
            guard let filtered = LUTRenderer.filtered(image, cube: cube, intensity: recipe.lutIntensity) else {
                throw CubeError.invalid("LUT 渲染失败。")
            }
            image = filtered
        } else if recipe.lutFilename != nil { throw CubeError.invalid("所选 LUT 不可用，请重新选择。") }
        if a.sharpness > 0 { image = image.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: a.sharpness / 100]) }
        if a.vignette > 0 {
            image = image.applyingFilter("CIVignette", parameters: [kCIInputIntensityKey: a.vignette / 50, kCIInputRadiusKey: min(input.extent.width, input.extent.height) * 0.45])
        }
        image = image.cropped(to: input.extent)
        if let effects = recipe.effects, effects.contains(where: { $0.enabled }) {
            guard let advanced else { throw CubeError.invalid("当前设备无法创建 Metal 效果上下文。") }
            return try advanced.apply(image, effects: effects, spatialScale: input.extent.width / max(1, sourceImage?.extent.width ?? input.extent.width))
        }
        return image
    }

    /// A 3D LUT evaluates eight overlapping HSL bands in encoded sRGB. Red varies fastest.
    private static func makeHSLCube(_ bands: [HSLAdjustment]) -> Data {
        let centers = [0.0, 30.0, 60.0, 120.0, 180.0, 240.0, 270.0, 300.0]
        var values = [Float](); values.reserveCapacity(32 * 32 * 32 * 4)
        for b in 0..<32 { for g in 0..<32 { for r in 0..<32 {
            let red = Double(r) / 31, green = Double(g) / 31, blue = Double(b) / 31
            let high = max(red, green, blue), low = min(red, green, blue), delta = high - low
            var hue = 0.0
            if delta > 0 {
                if high == red { hue = (green - blue) / delta }
                else if high == green { hue = (blue - red) / delta + 2 }
                else { hue = (red - green) / delta + 4 }
                hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
            }
            var light = (high + low) / 2
            var sat = delta == 0 ? 0 : delta / (1 - abs(2 * light - 1))
            var dh = 0.0, ds = 0.0, dl = 0.0
            for i in 0..<8 {
                let distance = abs(hue - centers[i]), circular = min(distance, 360 - distance)
                let weight = max(0, 1 - circular / 45) * min(1, sat * 4)
                dh += bands[i].hue * weight; ds += bands[i].saturation * weight; dl += bands[i].luminance * weight
            }
            hue = (hue + dh + 360).truncatingRemainder(dividingBy: 360)
            sat = max(0, min(1, sat * (1 + ds / 100))); light = max(0, min(1, light + dl / 200))
            let chroma = (1 - abs(2 * light - 1)) * sat
            let x = chroma * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1)), m = light - chroma / 2
            let rgb: (Double, Double, Double)
            switch hue {
            case ..<60: rgb = (chroma, x, 0); case ..<120: rgb = (x, chroma, 0)
            case ..<180: rgb = (0, chroma, x); case ..<240: rgb = (0, x, chroma)
            case ..<300: rgb = (x, 0, chroma); default: rgb = (chroma, 0, x)
            }
            values.append(contentsOf: [Float(rgb.0 + m), Float(rgb.1 + m), Float(rgb.2 + m), 1])
        } } }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
