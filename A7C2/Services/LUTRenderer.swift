import CoreImage
import UIKit
import ImageIO
import UniformTypeIdentifiers

actor LUTRenderer {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    func render(_ image: UIImage, cube: CubeLUT, intensity: Double) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        guard let input = CIImage(image: image), let output = Self.filtered(input, cube: cube, intensity: intensity),
              let cg = context.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: colorSpace) else { return nil }
        return UIImage(cgImage: cg)
    }
    nonisolated static func filtered(_ input: CIImage, cube: CubeLUT, intensity: Double) -> CIImage? {
        guard intensity.isFinite, let filter = CIFilter(name: "CIColorCubeWithColorSpace") else { return nil }
        filter.setValue(cube.dimension, forKey: "inputCubeDimension")
        filter.setValue(cube.data, forKey: "inputCubeData")
        filter.setValue(CGColorSpace(name: CGColorSpace.sRGB), forKey: "inputColorSpace")
        filter.setValue(input, forKey: kCIInputImageKey)
        guard var output = filter.outputImage else { return nil }
        if intensity < 1, let dissolve = CIFilter(name: "CIDissolveTransition") {
            dissolve.setValue(input, forKey: kCIInputImageKey)
            dissolve.setValue(output, forKey: kCIInputTargetImageKey)
            dissolve.setValue(max(0, min(1, intensity)), forKey: kCIInputTimeKey)
            if let blended = dissolve.outputImage { output = blended }
        }
        return output
    }

    /// Render the downloaded full-resolution photo, never the monitor frame.
    /// Bake EXIF orientation into pixels once and preserve capture metadata.
    func renderPhoto(_ data: Data, cube: CubeLUT, intensity: Double) throws -> Data {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let input = CIImage(data: data, options: [.applyOrientationProperty: true]),
              input.extent.width > 0, input.extent.height > 0,
              input.extent.width * input.extent.height <= 120_000_000,
              let output = Self.filtered(input, cube: cube, intensity: intensity),
              let cg = context.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: colorSpace) else {
            throw CubeError.invalid("无法处理这张照片，原片已保留。")
        }
        try Task.checkCancellation()
        var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        properties[kCGImagePropertyOrientation as String] = 1
        properties[kCGImagePropertyPixelWidth as String] = cg.width
        properties[kCGImagePropertyPixelHeight as String] = cg.height
        properties[kCGImageDestinationLossyCompressionQuality as String] = 0.96
        var exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension as String] = cg.width
        exif[kCGImagePropertyExifPixelYDimension as String] = cg.height
        properties[kCGImagePropertyExifDictionary as String] = exif
        var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation as String] = 1
        properties[kCGImagePropertyTIFFDictionary as String] = tiff
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CubeError.invalid("无法创建 LUT 照片文件。")
        }
        CGImageDestinationAddImage(destination, cg, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CubeError.invalid("LUT 照片编码失败，原片已保留。") }
        return encoded as Data
    }
}
