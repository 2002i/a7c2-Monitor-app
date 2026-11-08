import XCTest
import UIKit
@testable import A7C2

final class CameraFlowTests: XCTestCase {
    @MainActor func testDemoCapturePersistsAndReloadsJPEG() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let camera = DemoCameraClient()
        try await camera.connect()
        let data = try await camera.capture()
        XCTAssertNotNil(UIImage(data: data))
        let library = PhotoLibrary(directory: directory)
        let photo = try library.add(data, isDemo: true)
        XCTAssertEqual(try Data(contentsOf: library.url(for: photo)), data)
        let reloaded = PhotoLibrary(directory: directory)
        XCTAssertEqual(reloaded.photos.count, 1)
        XCTAssertEqual(reloaded.photos.first?.id, photo.id)
        XCTAssertEqual(reloaded.photos.first?.isDemo, true)
        XCTAssertEqual(reloaded.photos.first?.savedToPhotos, false)
        camera.disconnect()
        do { _ = try await camera.capture(); XCTFail("Disconnected camera must reject capture") }
        catch { XCTAssertTrue(error is CameraError) }
    }

    @MainActor func testInvalidImageDoesNotCreatePhoto() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = PhotoLibrary(directory: directory)
        XCTAssertThrowsError(try library.add(Data("corrupt".utf8), isDemo: false))
        XCTAssertTrue(library.photos.isEmpty)
    }

    @MainActor func testDemoAppliesValidatedSettings() async throws {
        let camera = DemoCameraClient()
        try await camera.connect()
        let result = try await camera.apply(ShootingPreset.defaults[0].settings)
        XCTAssertEqual(result, ShootingPreset.defaults[0].settings)
        var invalid = result; invalid.iso = "invalid"
        do { _ = try await camera.apply(invalid); XCTFail("Invalid settings must be rejected") }
        catch { XCTAssertTrue(error is PresetError) }
    }
}
