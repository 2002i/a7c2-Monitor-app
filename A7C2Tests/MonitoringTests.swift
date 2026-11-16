import XCTest
import UIKit
import AVFoundation
import Photos
@testable import A7C2

final class MonitoringTests: XCTestCase {
    private func sample() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100)).image { context in
            UIColor.black.setFill(); context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            UIColor.white.setFill(); context.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        }
    }
    func testHistogramPreservesDarkAndBrightPopulations() async {
        var options = MonitorOptions(); options.histogram = true
        let result = await MonitorProcessor().process(sample(), options: options)
        XCTAssertEqual(result.histogram.count, 64)
        XCTAssertGreaterThan(result.histogram.first ?? 0, 0.8)
        XCTAssertGreaterThan(result.histogram.last ?? 0, 0.8)
        XCTAssertNil(result.overlay)
    }
    func testScopesDoNotEnableHistogramAndFalseColorHasOverlay() async {
        var options = MonitorOptions(); options.waveform = true; options.vectorscope = true; options.falseColor = true
        let result = await MonitorProcessor().process(sample(), options: options)
        XCTAssertTrue(result.histogram.isEmpty)
        XCTAssertNotNil(result.waveform); XCTAssertNotNil(result.vectorscope); XCTAssertNotNil(result.overlay)
    }
    func testPreviewRecordingProducesPlayableVideo() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = PreviewRecorder()
        let image = sample()
        try await recorder.begin(url: url, size: image.size)
        for _ in 0..<8 { try await Task.sleep(nanoseconds: 50_000_000); try await recorder.append(image) }
        _ = try await recorder.finish()
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        let duration = try await asset.load(.duration)
        XCTAssertGreaterThan(duration.seconds, 0.1)
    }
    private func solidImage(_ color: UIColor, size: CGSize = CGSize(width: 200, height: 100)) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill(); context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func constantCube(_ value: String, title: String) throws -> CubeLUT {
        try CubeLUT(text: "TITLE \"\(title)\"\nLUT_3D_SIZE 2\n" + Array(repeating: value + "\n", count: 8).joined())
    }

    private func decodedColor(_ url: URL) throws -> [Double] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        let image = try generator.copyCGImage(at: .zero, actualTime: nil)
        var bytes = [UInt8](repeating: 0, count: 4)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: colorSpace,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes.prefix(3).map { Double($0) / 255 }
    }

    func testVideoBakesFixedLUTAndHonorsIntensity() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = solidImage(.green)
        var results: [[Double]] = []
        for strength in [0.0, 0.5, 1.0] {
            let recorder = PreviewRecorder()
            let url = directory.appendingPathComponent("\(strength).mov")
            var selectedLook = try constantCube("1 0 0", title: "Red")
            let session = try await recorder.begin(url: url, size: image.size, cube: selectedLook, intensity: strength)
            // Changing the app's selection after begin must not change the recorded look.
            selectedLook = try constantCube("0 0 1", title: "Blue")
            XCTAssertEqual(selectedLook.title, "Blue")
            for _ in 0..<6 {
                try await Task.sleep(nanoseconds: 50_000_000)
                try await recorder.append(image, sessionID: session)
            }
            _ = try await recorder.finish(sessionID: session)
            results.append(try decodedColor(url))
            let audio = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
            XCTAssertTrue(audio.isEmpty)
        }
        XCTAssertLessThan(results[0][0], 0.08)
        XCTAssertGreaterThan(results[0][1], 0.9)
        XCTAssertGreaterThan(results[1][0], results[0][0] + 0.15)
        XCTAssertLessThan(results[1][0], results[2][0] - 0.15)
        XCTAssertGreaterThan(results[2][0], 0.9)
        XCTAssertLessThan(results[2][1], 0.1)
        XCTAssertLessThan(results[2][2], 0.1)
    }

    func testVideoWithoutLUTPreservesOriginalAndCapsResolution() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = solidImage(.green, size: CGSize(width: 1600, height: 900))
        let recorder = PreviewRecorder()
        try await recorder.begin(url: url, size: image.size)
        for _ in 0..<4 {
            try await Task.sleep(nanoseconds: 50_000_000)
            try await recorder.append(image)
        }
        _ = try await recorder.finish()
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 1280, height: 720))
        let color = try decodedColor(url)
        XCTAssertGreaterThan(color[1], 0.9)
        XCTAssertLessThan(color[0], 0.1)
    }

    func testRecordingRejectsOverlappingStartsAndCleansInsufficientFrames() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        let second = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: second) }
        let recorder = PreviewRecorder(), image = sample()
        let session = try await recorder.begin(url: url, size: image.size)
        do { try await recorder.begin(url: second, size: image.size); XCTFail("Second start must fail") } catch { }
        try await recorder.append(image, sessionID: session)
        do { _ = try await recorder.finish(sessionID: session); XCTFail("One frame must not produce a saved video") } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let next = try await recorder.begin(url: second, size: image.size)
        let lateFrame = try await recorder.append(image, sessionID: session)
        XCTAssertFalse(lateFrame, "A frame from the old session must be ignored")
        await recorder.cancel(sessionID: next)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }

    func testInvalidFrameFailureSurvivesFinishAndCleansTemporaryVideo() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = PreviewRecorder(), image = sample()
        try await recorder.begin(url: url, size: image.size)
        for _ in 0..<3 {
            try await Task.sleep(nanoseconds: 50_000_000)
            try await recorder.append(image)
        }
        do { try await recorder.append(UIImage()); XCTFail("An invalid frame must fail explicitly") } catch { }
        do { _ = try await recorder.finish(); XCTFail("An encoding error must not be reported as a successful recording") } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    #if targetEnvironment(simulator)
    @MainActor func testLUTVideoSavesToSystemPhotosWithGrantedSimulatorPermission() async throws {
        let permission = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard permission == .authorized || permission == .limited else {
            throw XCTSkip("Grant photos-add to the simulator app to verify real LUT video saving without a permission prompt")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recordingURL = directory.appendingPathComponent("LUT-Monitor.mov")
        let recorder = PreviewRecorder(), image = solidImage(.green)
        let look = try constantCube("1 0 0", title: "Video Save Test")
        try await recorder.begin(url: recordingURL, size: image.size, cube: look, intensity: 1)
        for _ in 0..<5 {
            try await Task.sleep(nanoseconds: 50_000_000)
            try await recorder.append(image)
        }
        let finished = try await recorder.finish()
        let library = PhotoLibrary(directory: directory.appendingPathComponent("Captures", isDirectory: true))
        let video = try library.addVideo(finished, isDemo: true, lutName: look.title, lutIntensity: 1)
        XCTAssertTrue(video.isVideo)
        XCTAssertEqual(video.lutName, "Video Save Test")
        XCTAssertEqual(video.lutIntensity, 1)
        XCTAssertFalse(video.savedToPhotos)
        let localURL = library.url(for: video)
        XCTAssertGreaterThan(try decodedColor(localURL)[0], 0.9)
        try await library.saveToSystem(video)
        let saved = try XCTUnwrap(library.photos.first)
        XCTAssertTrue(saved.isVideo)
        XCTAssertTrue(saved.savedToPhotos)
        let identifier = try XCTUnwrap(saved.systemAssetIdentifier)
        XCTAssertFalse(identifier.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: localURL.path))
        // Saving again must reuse the receipt, not create another system video.
        try await library.saveToSystem(video)
        XCTAssertEqual(library.photos.first?.systemAssetIdentifier, identifier)
        let reopened = PhotoLibrary(directory: library.directory)
        XCTAssertEqual(reopened.photos.first?.lutName, look.title)
        XCTAssertEqual(reopened.photos.first?.lutIntensity, 1)
        XCTAssertEqual(reopened.photos.first?.systemAssetIdentifier, identifier)
        XCTAssertTrue(try XCTUnwrap(reopened.photos.first).savedToPhotos)
    }
    #endif

    @MainActor func testFailedConnectionNeverAdvertisesCameraCapabilities() async {
        let camera = SonyCameraClient(host: "127.0.0.1", user: "", password: "", fingerprint: "")
        do { try await camera.connect(); XCTFail("No PTP responder is running on loopback") } catch { }
        XCTAssertFalse(camera.capabilities.capture)
        XCTAssertFalse(camera.capabilities.exposure)
        camera.disconnect()
    }
}
