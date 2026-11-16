import XCTest
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import A7C2

final class PhotoDevelopTests: XCTestCase {
    private func source(in root: URL, orientation: Int = 1) throws -> (URL, Data) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 120), format: format).image { c in
            UIColor(red: 0.35, green: 0.52, blue: 0.22, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: 0, width: 180, height: 120))
        }
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifExposureTime: 0.008]
        ]
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let file = root.appendingPathComponent("DSC01234.JPG")
        try (bytes as Data).write(to: file)
        return (file, bytes as Data)
    }

    private func pixel(_ image: UIImage) throws -> [Double] {
        let bitmap = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes.prefix(3).map { Double($0) / 255 }
    }

    func testAllFormatsKeepFullDimensionsOrientationAndMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, originalBytes) = try source(in: root, orientation: 6)
        let renderer = PhotoDevelopRenderer()
        let loaded = try await renderer.load(url, isRAW: false)
        XCTAssertEqual(loaded.width, 120); XCTAssertEqual(loaded.height, 180)
        for format in PhotoExportFormat.allCases {
            let bytes = try await renderer.export(recipe: PhotoDevelopRecipe(), cube: nil, format: format)
            let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(imageSource) as String?, format.type.identifier)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
            XCTAssertEqual(image.width, 120); XCTAssertEqual(image.height, 180)
            if format == .tiff { XCTAssertEqual(image.bitsPerComponent, 16) }
            let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [String: Any])
            XCTAssertEqual(properties[kCGImagePropertyOrientation as String] as? Int ?? 1, 1)
            if format != .png {
                let exif = try XCTUnwrap(properties[kCGImagePropertyExifDictionary as String] as? [String: Any])
                XCTAssertEqual(try XCTUnwrap(exif[kCGImagePropertyExifFNumber as String] as? Double), 2.8, accuracy: 0.01)
            }
        }
        XCTAssertEqual(try Data(contentsOf: url), originalBytes)
    }

    func testExposureHSLAndLUTAffectPixelsAndPreviewMatchesExport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, _) = try source(in: root)
        let renderer = PhotoDevelopRenderer()
        let loaded = try await renderer.load(url, isRAW: false)
        let baseline = try pixel(loaded.preview)
        var recipe = PhotoDevelopRecipe(); recipe.adjustments.exposure = 1
        let brighter = try pixel(await renderer.preview(recipe: recipe, cube: nil))
        XCTAssertGreaterThan(brighter[0], baseline[0] + 0.08)
        recipe = PhotoDevelopRecipe(); recipe.adjustments.hsl[3].saturation = -100
        let changed = try pixel(await renderer.preview(recipe: recipe, cube: nil))
        XCTAssertLessThan(changed[1] - changed[2], baseline[1] - baseline[2])
        recipe.adjustments.exposure = 0.4; recipe.adjustments.contrast = 15
        recipe.adjustments.temperature = 5600; recipe.adjustments.curveMidtones = 0.56
        let preview = try pixel(await renderer.preview(recipe: recipe, cube: nil))
        let output = try await renderer.export(recipe: recipe, cube: nil, format: .jpeg)
        let exported = try pixel(XCTUnwrap(UIImage(data: output)))
        for channel in 0..<3 { XCTAssertEqual(preview[channel], exported[channel], accuracy: 0.025) }
        var cubeText = "LUT_3D_SIZE 2\n"
        for _ in 0..<8 { cubeText += "1 0 0\n" }
        let cube = try CubeLUT(text: cubeText)
        recipe = PhotoDevelopRecipe(); recipe.lutFilename = "red.cube"
        let red = try pixel(await renderer.preview(recipe: recipe, cube: cube))
        XCTAssertGreaterThan(red[0], 0.95); XCTAssertLessThan(red[1], 0.03)
        recipe.lutIntensity = 0
        let zero = try pixel(await renderer.preview(recipe: recipe, cube: cube))
        for channel in 0..<3 { XCTAssertEqual(zero[channel], baseline[channel], accuracy: 0.02) }
    }

    @MainActor func testDerivativeRecipePersistsAndOriginalExportsByteForByte() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (file, bytes) = try source(in: root)
        let library = PhotoLibrary(directory: root.appendingPathComponent("Captures"))
        let original = try library.addOriginalFile(file, filename: "DSC01234.JPG")
        let renderer = PhotoDevelopRenderer()
        _ = try await renderer.load(library.url(for: original), isRAW: false)
        var recipe = PhotoDevelopRecipe(); recipe.adjustments.exposure = 0.7
        let rendered = try await renderer.export(recipe: recipe, cube: nil, format: .tiff)
        let derivative = try library.addLUTDerivative(rendered, original: original, name: "自定义调色", intensity: 1, format: .tiff, recipe: recipe)
        XCTAssertEqual(library.photos.count, 2)
        XCTAssertEqual(derivative.fileExtension, "tif")
        let exported = try library.exportURL(for: derivative, original: true)
        defer { PhotoLibrary.removeExportCopy(at: exported) }
        XCTAssertEqual(exported.lastPathComponent, "DSC01234.JPG")
        XCTAssertEqual(try Data(contentsOf: exported), bytes)
        let reloaded = PhotoLibrary(directory: library.directory)
        XCTAssertEqual(reloaded.photos.first(where: { $0.id == derivative.id })?.developRecipe, recipe)
        XCTAssertEqual(try Data(contentsOf: library.url(for: original)), bytes)
    }

    func testInvalidImageAndMissingLUTFailExplicitly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (file, _) = try source(in: root)
        let renderer = PhotoDevelopRenderer()
        _ = try await renderer.load(file, isRAW: false)
        var recipe = PhotoDevelopRecipe(); recipe.lutFilename = "missing.cube"
        do { _ = try await renderer.export(recipe: recipe, cube: nil, format: .jpeg); XCTFail("Missing LUT must fail") } catch { }
        let invalid = root.appendingPathComponent("invalid.arw"); try Data("bad raw".utf8).write(to: invalid)
        do { _ = try await renderer.load(invalid, isRAW: true); XCTFail("Invalid RAW must fail") } catch { }
        do { _ = try await renderer.export(recipe: PhotoDevelopRecipe(), cube: nil, format: .jpeg); XCTFail("Failed load must clear previous source") } catch { }
    }

    @MainActor func testNewBundledLooksInstallForExistingUsersAndStayDeleted() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("LUT")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: directory.appendingPathComponent(".bundled-examples-installed"))
        let sample = root.appendingPathComponent("电影暖.cube")
        try Data("LUT_3D_SIZE 2\n".utf8).write(to: sample)
        let library = LUTLibrary(directory: directory, bundledExamples: [sample])
        let installed = try XCTUnwrap(library.files.first)
        XCTAssertEqual(installed.displayName, "电影暖")
        try library.remove(installed)
        let reopened = LUTLibrary(directory: directory, bundledExamples: [sample])
        XCTAssertTrue(reopened.files.isEmpty)
    }

    func testEveryBundledCreativeLookParsesAndRecipeRejectsCorruptValues() throws {
        for name in ["电影暖", "电影冷", "日系清新", "暖金", "经典黑白"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "cube"))
            let cube = try CubeLUT(text: String(contentsOf: url, encoding: .utf8))
            XCTAssertEqual(cube.dimension, 17)
            XCTAssertTrue(cube.rgba.allSatisfy { $0.isFinite && (0...1).contains($0) })
        }
        var recipe = PhotoDevelopRecipe(); recipe.adjustments.hsl = []
        XCTAssertThrowsError(try recipe.validate())
        recipe = PhotoDevelopRecipe(); recipe.adjustments.exposure = .infinity
        XCTAssertThrowsError(try recipe.validate())
    }

}
