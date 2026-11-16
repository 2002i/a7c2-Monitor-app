import XCTest
import UIKit
import AVFoundation
@testable import A7C2

final class CameraFlowTests: XCTestCase {
    @MainActor func testWorkspaceSwitchStopsMovieAndKeepsCameraReadyForPhotos() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = UserDefaults.standard
        let oldAutoSave = defaults.object(forKey: "autoSave")
        defer {
            try? FileManager.default.removeItem(at: directory)
            if let oldAutoSave { defaults.set(oldAutoSave, forKey: "autoSave") }
            else { defaults.removeObject(forKey: "autoSave") }
        }
        let library = PhotoLibrary(directory: directory)
        let store = CameraStore(library: library)
        defer { store.disconnect(force: true) }
        store.autoSave = false
        await store.startDemo()
        await store.selectWorkspace(.video)
        await store.startPreviewRecording()
        XCTAssertTrue(store.recordingPreview)
        try await Task.sleep(nanoseconds: 750_000_000)
        store.monitorOptions.locked = true
        await store.selectWorkspace(.monitor)
        XCTAssertFalse(store.recordingPreview)
        XCTAssertFalse(store.finishingPreview)
        XCTAssertFalse(store.switchingWorkspace)
        XCTAssertFalse(store.monitorOptions.locked)
        XCTAssertTrue(store.fullscreen)
        XCTAssertEqual(store.workspace, .monitor)
        XCTAssertEqual(library.photos.filter(\.isVideo).count, 1)
        let video = try XCTUnwrap(library.photos.first)
        let tracks = try await AVURLAsset(url: library.url(for: video)).loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        await store.selectWorkspace(.photo)
        XCTAssertFalse(store.fullscreen)
        XCTAssertTrue(store.canShoot)
        await store.capture()
        XCTAssertEqual(library.photos.filter { !$0.isVideo }.count, 1)
        store.disconnect()
        XCTAssertEqual(store.workspace, .photo)
        XCTAssertNil(store.frame)
    }

    @MainActor func testMonitorStartStopPersistsVideoAndFailedAutoSaveCanRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = UserDefaults.standard
        let oldAutoSave = defaults.object(forKey: "autoSave")
        let oldBakeVideos = defaults.object(forKey: "bakeLUTIntoVideos")
        defer {
            try? FileManager.default.removeItem(at: directory)
            if let oldAutoSave { defaults.set(oldAutoSave, forKey: "autoSave") }
            else { defaults.removeObject(forKey: "autoSave") }
            if let oldBakeVideos { defaults.set(oldBakeVideos, forKey: "bakeLUTIntoVideos") }
            else { defaults.removeObject(forKey: "bakeLUTIntoVideos") }
        }
        var imports = 0
        let library = PhotoLibrary(directory: directory, importer: { url, isVideo, _ in
            imports += 1
            XCTAssertTrue(isVideo)
            let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
            XCTAssertEqual(tracks.count, 1)
            if imports == 1 { throw PhotoError.permissionDenied }
            return "monitor-video-test"
        })
        let store = CameraStore(library: library)
        defer { store.disconnect(force: true) }
        store.autoSave = true
        store.bakeLUTIntoVideos = false
        await store.startDemo()
        await store.startPreviewRecording()
        XCTAssertTrue(store.recordingPreview)
        await store.startPreviewRecording() // duplicate tap must not start a second writer
        try await Task.sleep(nanoseconds: 750_000_000)
        let simultaneousStop = Task { await store.stopPreviewRecording() }
        await store.stopPreviewRecording()
        await simultaneousStop.value
        XCTAssertFalse(store.recordingPreview)
        XCTAssertFalse(store.startingPreview)
        XCTAssertFalse(store.finishingPreview)
        XCTAssertEqual(library.photos.count, 1)
        XCTAssertEqual(imports, 1)
        let video = try XCTUnwrap(library.photos.first)
        XCTAssertTrue(video.isVideo)
        XCTAssertFalse(video.savedToPhotos)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: video).path))
        XCTAssertTrue(store.notice.contains("待补存"))
        try await library.saveToSystem(video)
        XCTAssertEqual(imports, 2)
        XCTAssertEqual(library.photos.first?.systemAssetIdentifier, "monitor-video-test")
        XCTAssertTrue(try XCTUnwrap(PhotoLibrary(directory: directory).photos.first).savedToPhotos)
    }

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
