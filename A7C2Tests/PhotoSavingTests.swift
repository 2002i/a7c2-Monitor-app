import XCTest
import UIKit
import Photos
@testable import A7C2

@MainActor final class PhotoSavingTests: XCTestCase {
    private func imageData() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.orange.setFill(); context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
    }
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testPermissionFailureKeepsFileAndRetryCommitsOnlyOnce() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var calls = 0
        let library = PhotoLibrary(directory: dir, importer: { file, _, _ in
            calls += 1
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            if calls == 1 { throw PhotoError.permissionDenied }
            return "test-asset-id"
        })
        let photo = try library.add(imageData(), isDemo: false)
        do { try await library.saveToSystem(photo); XCTFail("Must report denied save") } catch { }
        XCTAssertFalse(try XCTUnwrap(library.photos.first).savedToPhotos)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: photo).path))
        try await library.saveToSystem(photo)
        try await library.saveToSystem(photo)
        XCTAssertEqual(calls, 2)
        let reloaded = PhotoLibrary(directory: dir)
        XCTAssertTrue(try XCTUnwrap(reloaded.photos.first).savedToPhotos)
        XCTAssertEqual(reloaded.photos.first?.systemAssetIdentifier, "test-asset-id")
    }

    func testSimultaneousSaveRequestsShareOneImport() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var calls = 0
        var completion: CheckedContinuation<String, Error>?
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in
            calls += 1
            return try await withCheckedThrowingContinuation { completion = $0 }
        })
        let photo = try library.add(imageData(), isDemo: false)
        let first = Task { try await library.saveToSystem(photo) }
        for _ in 0..<200 { if completion != nil { break }; try await Task.sleep(nanoseconds: 1_000_000) }
        guard let pending = completion else { first.cancel(); XCTFail("No import"); return }
        let second = Task { try await library.saveToSystem(photo) }
        await Task.yield()
        pending.resume(returning: "one-asset")
        try await first.value; try await second.value
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(library.savingIDs.isEmpty)
    }

    func testMissingAssetReceiptNeverMarksSavedAndBatchRetainsRemainingItems() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var calls = 0
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in
            calls += 1; return calls == 1 ? "committed-asset" : ""
        })
        _ = try library.add(imageData(), isDemo: false)
        _ = try library.add(imageData(), isDemo: false)
        do { _ = try await library.saveAllUnsaved(); XCTFail("Missing receipt must fail") } catch { }
        XCTAssertEqual(library.photos.filter(\.savedToPhotos).count, 1)
        XCTAssertEqual(library.unsavedCount, 1)
        XCTAssertEqual(library.photos.count, 2)
    }

    func testOldPhotoIndexWithoutAssetIdentifierStillLoads() throws {
        let id = UUID()
        let data = Data("{\"id\":\"\(id.uuidString)\",\"filename\":\"test.jpg\",\"createdAt\":0,\"isDemo\":false,\"savedToPhotos\":false}".utf8)
        let photo = try JSONDecoder().decode(CapturedPhoto.self, from: data)
        XCTAssertEqual(photo.id, id); XCTAssertNil(photo.systemAssetIdentifier)
    }

    func testStaleOriginalSnapshotSavesCurrentLUTVersion() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var importedFilename: String?
        let library = PhotoLibrary(directory: dir, importer: { url, _, _ in importedFilename = url.lastPathComponent; return "lut-asset" })
        let original = try library.add(imageData(), isDemo: false)
        let processed = try library.applyLUTResult(imageData(), to: original, name: "Warm", intensity: 0.5)
        try await library.saveToSystem(original)
        XCTAssertEqual(importedFilename, processed.filename)
        XCTAssertTrue(try XCTUnwrap(library.photos.first).savedToPhotos)
    }

    func testProcessingPreventsSaveAndDeleteUntilFinished() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var imports = 0
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in imports += 1; return "asset" })
        let photo = try library.add(imageData(), isDemo: false)
        try library.beginProcessing(photo.id)
        do { try await library.saveToSystem(photo); XCTFail("Rendering must finish first") } catch { }
        XCTAssertThrowsError(try library.deletePhotos(ids: [photo.id]))
        XCTAssertEqual(imports, 0)
        XCTAssertTrue(library.busyIDs.contains(photo.id))
        library.endProcessing(photo.id)
        try await library.saveToSystem(photo)
        XCTAssertEqual(imports, 1)
    }

    func testBatchDeleteRemovesDerivativeAndOriginalButKeepsOtherMedia() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let library = PhotoLibrary(directory: dir)
        let original = try library.add(imageData(), isDemo: false)
        let processed = try library.applyLUTResult(imageData(), to: original, name: "Warm", intensity: 1)
        let retained = try library.add(imageData(), isDemo: false)
        XCTAssertEqual(try library.deletePhotos(ids: [processed.id, UUID()]), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.url(for: original).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.url(for: processed).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: retained).path))
        XCTAssertEqual(PhotoLibrary(directory: dir).photos.map(\.id), [retained.id])
        do { try library.beginProcessing(processed.id); XCTFail("Deleted item must not be resurrected") } catch { }
    }

    func testDeleteRollsBackFilesWhenIndexCommitFails() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let library = PhotoLibrary(directory: dir)
        let original = try library.add(imageData(), isDemo: false)
        let processed = try library.applyLUTResult(imageData(), to: original, name: "Warm", intensity: 1)
        let index = dir.appendingPathComponent("index.json")
        try FileManager.default.removeItem(at: index)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        XCTAssertThrowsError(try library.deletePhotos(ids: [processed.id]))
        XCTAssertEqual(library.photos.map(\.id), [processed.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: original).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: processed).path))
    }

    func testCommittedPhotosReceiptSurvivesIndexFailureAndRelaunchWithoutDuplicateImport() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var imports = 0
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in imports += 1; return "already-committed" })
        let photo = try library.add(imageData(), isDemo: false)
        let index = dir.appendingPathComponent("index.json")
        let priorIndex = try Data(contentsOf: index)
        try FileManager.default.removeItem(at: index)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        do { try await library.saveToSystem(photo); XCTFail("Index failure must be reported") } catch { }
        XCTAssertTrue(try XCTUnwrap(library.photos.first).savedToPhotos)
        XCTAssertTrue(library.requiresSave(photo))
        XCTAssertEqual(library.unsavedCount, 1)
        try FileManager.default.removeItem(at: index)
        try priorIndex.write(to: index, options: .atomic)
        let restored = PhotoLibrary(directory: dir, importer: { _, _, _ in imports += 1; return "duplicate" })
        XCTAssertTrue(try XCTUnwrap(restored.photos.first).savedToPhotos)
        try await restored.saveToSystem(photo)
        XCTAssertEqual(imports, 1)
        XCTAssertEqual(PhotoLibrary(directory: dir).photos.first?.systemAssetIdentifier, "already-committed")
    }

    func testBatchSaveReservesQueuedMediaAgainstDeletion() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var completion: CheckedContinuation<String, Error>?
        var calls = 0
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in
            calls += 1
            if calls == 1 { return try await withCheckedThrowingContinuation { completion = $0 } }
            return "second"
        })
        let first = try library.add(imageData(), isDemo: false)
        let second = try library.add(imageData(), isDemo: false)
        let saving = Task { try await library.saveToSystem(ids: [first.id, second.id]) }
        for _ in 0..<200 { if completion != nil { break }; try await Task.sleep(nanoseconds: 1_000_000) }
        guard let pending = completion else { saving.cancel(); XCTFail("No import"); return }
        XCTAssertThrowsError(try library.deletePhotos(ids: [first.id]))
        pending.resume(returning: "first")
        let saved = try await saving.value
        XCTAssertEqual(saved, 2)
        XCTAssertTrue(library.busyIDs.isEmpty)
    }

    func testInterruptedDeletionRestoresFilesStillReferencedByIndex() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let library = PhotoLibrary(directory: dir)
        let photo = try library.add(imageData(), isDemo: false)
        let stage = dir.appendingPathComponent(".deleting-test", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: library.url(for: photo), to: stage.appendingPathComponent(photo.filename))
        let restored = PhotoLibrary(directory: dir)
        XCTAssertNil(restored.loadError)
        XCTAssertEqual(restored.photos.map(\.id), [photo.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: restored.url(for: photo).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    }

    #if targetEnvironment(simulator)
    func testSystemPhotosImportWithGrantedSimulatorPermission() async throws {
        let permission = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard permission == .authorized || permission == .limited else {
            throw XCTSkip("Grant photos-add to the simulator app to run the actual Photos import test")
        }
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let library = PhotoLibrary(directory: dir)
        let photo = try library.add(imageData(), isDemo: true)
        try await library.saveToSystem(photo)
        XCTAssertTrue(try XCTUnwrap(library.photos.first).savedToPhotos)
        XCTAssertFalse(try XCTUnwrap(library.photos.first?.systemAssetIdentifier).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: photo).path))
    }
    #endif
}
