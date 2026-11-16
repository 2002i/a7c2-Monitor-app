import XCTest
import UIKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
@testable import A7C2

final class LUTPhotoTests: XCTestCase {
    @MainActor func testCameraCaptureSavesOriginalAndLUTAsSeparateAssets() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let oldAutoSave = UserDefaults.standard.object(forKey: "autoSave")
        defer {
            try? FileManager.default.removeItem(at: root)
            if let oldAutoSave { UserDefaults.standard.set(oldAutoSave, forKey: "autoSave") }
            else { UserDefaults.standard.removeObject(forKey: "autoSave") }
        }
        var imported: [Data] = []
        let library = PhotoLibrary(directory: root.appendingPathComponent("Captures"), importer: { file, video, _ in
            XCTAssertFalse(video)
            imported.append(try Data(contentsOf: file))
            return "asset-\(imported.count)"
        })
        let store = CameraStore(library: library)
        store.autoSave = true
        let data = try XCTUnwrap(sample().jpegData(compressionQuality: 0.93))
        let incoming = root.appendingPathComponent("incoming.download")
        try data.write(to: incoming)
        let json: [String: Any] = ["name": "DSC01234.JPG", "format": 0x3801, "size": data.count]
        let metadata = try JSONDecoder().decode(CameraOriginalMetadata.self, from: JSONSerialization.data(withJSONObject: json))
        let saved = await store.saveCameraOriginal(incoming, metadata: metadata, look: (try cube(red: true), 1))
        XCTAssertTrue(saved)
        XCTAssertEqual(library.photos.count, 2)
        XCTAssertEqual(imported.count, 2)
        XCTAssertEqual(imported.first, data, "The camera original must be saved before the rendered derivative")
        let original = try XCTUnwrap(library.photos.first { $0.lutName == nil })
        let rendered = try XCTUnwrap(library.photos.first { $0.lutName != nil })
        XCTAssertNotEqual(original.id, rendered.id)
        XCTAssertNotEqual(original.systemAssetIdentifier, rendered.systemAssetIdentifier)
        XCTAssertEqual(try Data(contentsOf: library.url(for: original)), data)
        XCTAssertEqual(try library.exportURL(for: original).lastPathComponent, "DSC01234.JPG")
        XCTAssertTrue(original.savedToPhotos && rendered.savedToPhotos)
    }

    private func cube(red: Bool = false) throws -> CubeLUT {
        var text = "TITLE \"Test Look\"\nLUT_3D_SIZE 2\n"
        for b in 0...1 { for g in 0...1 { for r in 0...1 { text += red ? "1 0 0\n" : "\(r) \(g) \(b)\n" } } }
        return try CubeLUT(text: text)
    }
    private func sample() -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80), format: format).image { context in
            UIColor(red: 0.2, green: 0.65, blue: 0.35, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        }
    }
    private func pixel(_ image: UIImage) throws -> [Double] {
        let cg = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes.prefix(3).map { Double($0) / 255 }
    }
    func testFullResolutionIntensityAndPreviewMatch() async throws {
        let image = sample(), data = try XCTUnwrap(image.pngData()), renderer = LUTRenderer()
        let look = try cube(red: true)
        var reds: [Double] = []
        for strength in [0.0, 0.5, 1.0] {
            let exported = try await renderer.renderPhoto(data, cube: look, intensity: strength)
            let result = try XCTUnwrap(UIImage(data: exported))
            XCTAssertEqual(result.cgImage?.width, 120); XCTAssertEqual(result.cgImage?.height, 80)
            let previewImage = await renderer.render(image, cube: look, intensity: strength)
            let preview = try pixel(XCTUnwrap(previewImage))
            let output = try pixel(result)
            for channel in 0..<3 { XCTAssertEqual(output[channel], preview[channel], accuracy: 0.035) }
            reds.append(output[0])
        }
        XCTAssertLessThan(reds[0], reds[1]); XCTAssertLessThan(reds[1], reds[2])
        XCTAssertGreaterThan(reds[2], 0.95)
    }
    func testIdentityLUTPreservesColorsAndInvalidInputFails() async throws {
        let image = sample(), renderer = LUTRenderer(), look = try cube()
        let outputData = try await renderer.renderPhoto(XCTUnwrap(image.pngData()), cube: look, intensity: 1)
        let output = try pixel(XCTUnwrap(UIImage(data: outputData))), input = try pixel(image)
        for channel in 0..<3 { XCTAssertEqual(output[channel], input[channel], accuracy: 0.035) }
        do { _ = try await renderer.renderPhoto(Data("bad".utf8), cube: look, intensity: 1); XCTFail("Must fail") } catch { }
    }
    func testOrientationIsBakedOnceAndExposureMetadataSurvives() async throws {
        let encoded = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [String: Any] = [kCGImagePropertyOrientation as String: 6,
            kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifExposureTime as String: 0.008, kCGImagePropertyExifFNumber as String: 2.8]]
        CGImageDestinationAddImage(destination, try XCTUnwrap(sample().cgImage), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let result = try await LUTRenderer().renderPhoto(encoded as Data, cube: cube(), intensity: 1)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(result as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        XCTAssertEqual(decoded[kCGImagePropertyOrientation as String] as? Int, 1)
        XCTAssertEqual(decoded[kCGImagePropertyPixelWidth as String] as? Int, 80)
        XCTAssertEqual(decoded[kCGImagePropertyPixelHeight as String] as? Int, 120)
        let exif = try XCTUnwrap(decoded[kCGImagePropertyExifDictionary as String] as? [String: Any])
        XCTAssertEqual(try XCTUnwrap(exif[kCGImagePropertyExifFNumber as String] as? Double), 2.8, accuracy: 0.01)
    }
    @MainActor func testFilteredFileIsSavedAndOriginalRemainsRecoverable() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var received: Data?
        let library = PhotoLibrary(directory: dir, importer: { file, _, _ in received = try Data(contentsOf: file); return "filtered-asset" })
        let data = try XCTUnwrap(sample().pngData())
        let original = try library.add(data, isDemo: true)
        let look = try cube(red: true)
        let processed = try await LUTRenderer().renderPhoto(data, cube: look, intensity: 1)
        let photo = try library.applyLUTResult(processed, to: original, name: look.title, intensity: 1)
        XCTAssertEqual(library.photos.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(library.originalURL(for: photo))), data)
        try await library.saveToSystem(photo)
        XCTAssertEqual(received, processed)
        let reloaded = PhotoLibrary(directory: dir)
        XCTAssertEqual(reloaded.photos.first?.lutName, "Test Look")
        XCTAssertTrue(try XCTUnwrap(reloaded.photos.first).savedToPhotos)
        XCTAssertNotNil(reloaded.originalURL(for: photo))
    }
    @MainActor func testDeletedBundledLUTStaysDeletedAfterReopening() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Sample.cube")
        try Data("LUT_3D_SIZE 2\n".utf8).write(to: source)
        let directory = root.appendingPathComponent("Library", isDirectory: true)
        let library = LUTLibrary(directory: directory, bundledExamples: [source])
        let sample = try XCTUnwrap(library.files.first)
        try library.remove(sample)
        XCTAssertTrue(library.files.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        let reopened = LUTLibrary(directory: directory, bundledExamples: [source])
        XCTAssertTrue(reopened.files.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sample.url.path))
    }

    @MainActor func testFailedLUTRemovalKeepsSnapshotAndRejectsOutsideFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Sample.cube")
        try Data("LUT_3D_SIZE 2\n".utf8).write(to: source)
        let library = LUTLibrary(directory: root.appendingPathComponent("Library"), bundledExamples: [source])
        let sample = try XCTUnwrap(library.files.first)
        try FileManager.default.removeItem(at: sample.url)
        XCTAssertThrowsError(try library.remove(sample))
        XCTAssertEqual(library.files, [sample])
        let outside = StoredLUT(filename: source.lastPathComponent, url: source, byteCount: 14)
        XCTAssertThrowsError(try library.remove(outside))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        try library.reload()
        XCTAssertTrue(library.files.isEmpty)
    }

}
