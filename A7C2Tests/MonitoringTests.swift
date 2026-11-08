import XCTest
import UIKit
import AVFoundation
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
    @MainActor func testFailedConnectionNeverAdvertisesCameraCapabilities() async {
        let camera = SonyCameraClient(host: "127.0.0.1", user: "", password: "", fingerprint: "")
        do { try await camera.connect(); XCTFail("No PTP responder is running on loopback") } catch { }
        XCTAssertFalse(camera.capabilities.capture)
        XCTAssertFalse(camera.capabilities.exposure)
        camera.disconnect()
    }
}
