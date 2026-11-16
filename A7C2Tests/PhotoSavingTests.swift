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

    func testSystemOnlyDeletionUsesTrackedIdentifierAndKeepsLocalMedia() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var deleted = Set<String>()
        let access = SystemPhotoAccess(authorization: { .authorized }, requestAuthorization: { .authorized },
            existingIdentifiers: { $0 }, delete: { deleted = $0 })
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in "app-created-asset" }, systemAccess: access)
        let photo = try library.add(imageData(), isDemo: false)
        try await library.saveToSystem(photo)
        let count = try await library.deleteMedia(ids: [photo.id], scope: .systemOnly)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(deleted, ["app-created-asset"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: photo).path))
        XCTAssertFalse(try XCTUnwrap(library.photos.first).savedToPhotos)
        XCTAssertNil(library.photos.first?.systemAssetIdentifier)
        XCTAssertFalse(try XCTUnwrap(PhotoLibrary(directory: dir).photos.first).savedToPhotos)
    }

    func testEverywhereCancellationKeepsBothLocalIndexAndFiles() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let cancelled = NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.Code.userCancelled.rawValue)
        let access = SystemPhotoAccess(authorization: { .authorized }, requestAuthorization: { .authorized },
            existingIdentifiers: { $0 }, delete: { _ in throw cancelled })
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in "asset" }, systemAccess: access)
        let photo = try library.add(imageData(), isDemo: false)
        try await library.saveToSystem(photo)
        do { _ = try await library.deleteMedia(ids: [photo.id], scope: .everywhere); XCTFail("Must honor cancellation") }
        catch { XCTAssertTrue(PhotoLibrary.isDeletionCancellation(error)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: photo).path))
        XCTAssertTrue(try XCTUnwrap(library.photos.first).savedToPhotos)
        XCTAssertTrue(library.deletingIDs.isEmpty)
    }

    func testEverywhereDeletionRemovesSystemFirstThenLocalCopies() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var localURL: URL?
        var deleted = false
        let access = SystemPhotoAccess(authorization: { .authorized }, requestAuthorization: { .authorized },
            existingIdentifiers: { $0 }, delete: { _ in
                XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(localURL).path))
                deleted = true
            })
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in "asset" }, systemAccess: access)
        let original = try library.add(imageData(), isDemo: false)
        let photo = try library.applyLUTResult(imageData(), to: original, name: "Warm", intensity: 0.5)
        localURL = library.url(for: photo)
        try await library.saveToSystem(photo)
        let count = try await library.deleteMedia(ids: [photo.id], scope: .everywhere)
        XCTAssertEqual(count, 1)
        XCTAssertTrue(deleted)
        XCTAssertTrue(library.photos.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.url(for: original).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.url(for: photo).path))
    }

    func testLimitedOrDeniedAccessNeverTreatsInvisibleAssetAsDeleted() async throws {
        for status in [PHAuthorizationStatus.limited, .denied] {
            let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
            var deletions = 0
            let access = SystemPhotoAccess(authorization: { status }, requestAuthorization: { status },
                existingIdentifiers: { _ in [] }, delete: { _ in deletions += 1 })
            let library = PhotoLibrary(directory: dir, importer: { _, _, _ in "hidden-asset" }, systemAccess: access)
            let photo = try library.add(imageData(), isDemo: false)
            try await library.saveToSystem(photo)
            do { _ = try await library.deleteMedia(ids: [photo.id], scope: .everywhere); XCTFail("Cannot confirm asset is absent") } catch { }
            XCTAssertEqual(deletions, 0)
            XCTAssertTrue(try XCTUnwrap(library.photos.first).savedToPhotos)
            XCTAssertTrue(library.needsLibraryPermission)
            XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: photo).path))
        }
    }

    func testAppOnlyDeletionDoesNotRequestPhotosPermissionOrDeleteSystemAsset() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let access = SystemPhotoAccess(authorization: { .notDetermined },
            requestAuthorization: { XCTFail("App-only deletion needs no permission"); return .denied },
            existingIdentifiers: { _ in XCTFail("Must not read system assets"); return [] },
            delete: { _ in XCTFail("Must not delete system assets") })
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in "asset" }, systemAccess: access)
        let photo = try library.add(imageData(), isDemo: false)
        try await library.saveToSystem(photo)
        _ = try await library.deleteMedia(ids: [photo.id], scope: .appOnly)
        XCTAssertTrue(library.photos.isEmpty)
    }

    func testRefreshOnlyFullAccessCanConfirmMissingSystemCopy() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var status = PHAuthorizationStatus.limited
        var reads = 0
        let access = SystemPhotoAccess(authorization: { status },
            requestAuthorization: { XCTFail("Refresh must not request permission"); return .denied },
            existingIdentifiers: { _ in reads += 1; return [] }, delete: { _ in XCTFail("Refresh must not delete") })
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in "asset" }, systemAccess: access)
        let photo = try library.add(imageData(), isDemo: false)
        try await library.saveToSystem(photo)
        try await library.refresh()
        XCTAssertTrue(try XCTUnwrap(library.photos.first).savedToPhotos)
        XCTAssertEqual(reads, 0)
        status = .authorized
        try await library.refresh()
        XCTAssertEqual(reads, 1)
        XCTAssertFalse(try XCTUnwrap(library.photos.first).savedToPhotos)
        XCTAssertNil(library.photos.first?.systemAssetIdentifier)
    }

    func testSystemDeletionReceiptSurvivesIndexFailureWithoutResurrectingSavedFlag() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var deletes = 0
        let access = SystemPhotoAccess(authorization: { .authorized }, requestAuthorization: { .authorized },
            existingIdentifiers: { $0 }, delete: { _ in deletes += 1 })
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in "asset" }, systemAccess: access)
        let photo = try library.add(imageData(), isDemo: false)
        try await library.saveToSystem(photo)
        let index = dir.appendingPathComponent("index.json")
        let oldIndex = try Data(contentsOf: index)
        try FileManager.default.removeItem(at: index)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        do { _ = try await library.deleteMedia(ids: [photo.id], scope: .everywhere); XCTFail("Index failure must be reported") } catch { }
        XCTAssertEqual(deletes, 1)
        XCTAssertFalse(try XCTUnwrap(library.photos.first).savedToPhotos)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: photo).path))
        try FileManager.default.removeItem(at: index)
        try oldIndex.write(to: index, options: .atomic)
        let restored = PhotoLibrary(directory: dir)
        XCTAssertFalse(try XCTUnwrap(restored.photos.first).savedToPhotos)
        XCTAssertNil(restored.photos.first?.systemAssetIdentifier)
    }

    func testOlderSaveReceiptCannotOverrideNewerSystemDeletion() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let access = SystemPhotoAccess(authorization: { .authorized }, requestAuthorization: { .authorized },
            existingIdentifiers: { $0 }, delete: { _ in })
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in "old-asset" }, systemAccess: access)
        let photo = try library.add(imageData(), isDemo: false)
        try await library.saveToSystem(photo)
        _ = try await library.deleteMedia(ids: [photo.id], scope: .systemOnly)
        let stale = Data("{\"identifier\":\"old-asset\",\"updatedAt\":0}".utf8)
        try stale.write(to: dir.appendingPathComponent(".saved-\(photo.id.uuidString).json"))
        let restored = PhotoLibrary(directory: dir)
        XCTAssertFalse(try XCTUnwrap(restored.photos.first).savedToPhotos)
        XCTAssertNil(restored.photos.first?.systemAssetIdentifier)
    }

    func testRefreshPreservesInFlightSaveAndDeletionLocksExport() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var completion: CheckedContinuation<String, Error>?
        let access = SystemPhotoAccess(authorization: { .authorized }, requestAuthorization: { .authorized },
            existingIdentifiers: { _ in [] }, delete: { _ in })
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in
            try await withCheckedThrowingContinuation { completion = $0 }
        }, systemAccess: access)
        let photo = try library.add(imageData(), isDemo: false)
        let saving = Task { try await library.saveToSystem(photo) }
        for _ in 0..<200 { if completion != nil { break }; try await Task.sleep(nanoseconds: 1_000_000) }
        guard let pending = completion else { saving.cancel(); XCTFail("No import"); return }
        try await library.refresh()
        do { _ = try await library.deleteMedia(ids: [photo.id], scope: .everywhere); XCTFail("In-flight save must be protected") } catch { }
        pending.resume(returning: "new-asset")
        try await saving.value
        XCTAssertEqual(library.photos.first?.systemAssetIdentifier, "new-asset")
        XCTAssertTrue(try XCTUnwrap(library.photos.first).savedToPhotos)
    }

    func testAuthorizationBecomingLimitedDuringLookupKeepsLocalCopy() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var permission = PHAuthorizationStatus.authorized
        var deletions = 0
        let access = SystemPhotoAccess(authorization: { permission }, requestAuthorization: { .authorized },
            existingIdentifiers: { _ in permission = .limited; return [] }, delete: { _ in deletions += 1 })
        let library = PhotoLibrary(directory: dir, importer: { _, _, _ in "asset" }, systemAccess: access)
        let photo = try library.add(imageData(), isDemo: false)
        try await library.saveToSystem(photo)
        do { _ = try await library.deleteMedia(ids: [photo.id], scope: .everywhere); XCTFail("Permission changed during lookup") } catch { }
        XCTAssertEqual(deletions, 0)
        XCTAssertTrue(try XCTUnwrap(library.photos.first).savedToPhotos)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: photo).path))
    }

    func testOriginalRAWImportExportPreservesBytesCameraNameAndMetadata() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: input) }
        let bytes = Data([0x49, 0x49, 0x2A, 0x00, 0xFF, 0x02, 0x04, 0x7F])
        try bytes.write(to: input)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let library = PhotoLibrary(directory: dir)
        let photo = try library.addOriginalFile(input, filename: "DSC01234.ARW", sourceCameraKey: "camera-A:100/1234", createdAt: date)
        XCTAssertEqual(photo.sourceFilename, "DSC01234.ARW")
        XCTAssertTrue(photo.isRAW); XCTAssertFalse(photo.isVideo)
        XCTAssertEqual(photo.createdAt, date)
        XCTAssertEqual(library.url(for: photo).pathExtension, "ARW")
        XCTAssertEqual(try Data(contentsOf: library.url(for: photo)), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.path))
        let exported = try library.exportURL(for: photo, original: true)
        defer { try? FileManager.default.removeItem(at: exported.deletingLastPathComponent()) }
        XCTAssertEqual(exported.lastPathComponent, "DSC01234.ARW")
        XCTAssertEqual(try Data(contentsOf: exported), bytes)
        let restored = PhotoLibrary(directory: dir)
        XCTAssertEqual(restored.importedPhoto(sourceCameraKey: "camera-A:100/1234")?.id, photo.id)
        XCTAssertEqual(restored.photos.first?.sourceFilename, "DSC01234.ARW")
        XCTAssertTrue(try XCTUnwrap(restored.photos.first).isRAW)
    }

    func testExportCleanupRemovesOnlyDisposableCopyAndKeepsOriginal() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let library = PhotoLibrary(directory: dir)
        let photo = try library.add(imageData(), isDemo: false)
        let original = library.url(for: photo)
        let bytes = try Data(contentsOf: original)
        let first = try library.exportURL(for: photo)
        let second = try library.exportURL(for: photo)
        defer { PhotoLibrary.removeExportCopy(at: second) }
        PhotoLibrary.removeExportCopy(at: original)
        PhotoLibrary.removeExportCopy(at: first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try Data(contentsOf: second), bytes)
        PhotoLibrary.removeExportCopy(at: first) // Repeated dismissal is harmless.
    }

    func testOriginalVideoFormatsRemainUndecodedAndPhotosFailureKeepsExportableFile() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        var importedVideoFlags: [Bool] = []
        let library = PhotoLibrary(directory: dir, importer: { _, video, _ in
            importedVideoFlags.append(video)
            throw PhotoError.noCreatedAsset
        })
        for ext in ["MOV", "mp4", "M4V", "mxf"] {
            let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: input) }
            let bytes = Data("opaque original video \(ext)".utf8)
            try bytes.write(to: input)
            let photo = try library.addOriginalFile(input, filename: "C0001.\(ext)")
            XCTAssertTrue(photo.isVideo); XCTAssertFalse(photo.isRAW)
            do { try await library.saveToSystem(photo); XCTFail("Unsupported original must not be marked saved") } catch { }
            XCTAssertFalse(try XCTUnwrap(library.photos.first(where: { $0.id == photo.id })).savedToPhotos)
            let exported = try library.exportURL(for: photo)
            defer { try? FileManager.default.removeItem(at: exported.deletingLastPathComponent()) }
            XCTAssertEqual(exported.lastPathComponent, "C0001.\(ext)")
            XCTAssertEqual(try Data(contentsOf: exported), bytes)
        }
        XCTAssertEqual(importedVideoFlags, [true, true, true, true])
    }

    func testOriginalFileCommitFailureKeepsDownloadedInputAndRollsBackCopy() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: input) }
        let bytes = Data("camera original".utf8)
        try bytes.write(to: input)
        let library = PhotoLibrary(directory: dir)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("index.json"), withIntermediateDirectories: false)
        XCTAssertThrowsError(try library.addOriginalFile(input, filename: "C0001.MP4"))
        XCTAssertTrue(library.photos.isEmpty)
        XCTAssertEqual(try Data(contentsOf: input), bytes)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(files.contains(where: { $0.hasPrefix("A7C2_") }))
    }

    func testIndependentLUTDerivativeHasOwnReceiptAndSharesProtectedOriginal() async throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: input) }
        let originalBytes = imageData()
        try originalBytes.write(to: input)
        var importedNames: [String] = []
        let library = PhotoLibrary(directory: dir, importer: { file, _, _ in importedNames.append(file.lastPathComponent); return "asset-\(importedNames.count)" })
        let original = try library.addOriginalFile(input, filename: "DSC01000.JPG", sourceCameraKey: "camera:1000")
        let processed = try library.addLUTDerivative(imageData(), original: original, name: "Warm", intensity: 0.6)
        XCTAssertNotEqual(processed.id, original.id)
        XCTAssertEqual(processed.originalFilename, original.filename)
        XCTAssertEqual(processed.sourceFilename, "DSC01000.JPG")
        XCTAssertEqual(library.importedPhoto(sourceCameraKey: "camera:1000")?.id, original.id)
        try await library.saveToSystem(original)
        try await library.saveToSystem(processed)
        XCTAssertEqual(importedNames.count, 2)
        XCTAssertEqual(library.photos.filter(\.savedToPhotos).count, 2)
        let output = try library.exportURL(for: processed)
        let sourceExport = try library.exportURL(for: processed, original: true)
        defer {
            try? FileManager.default.removeItem(at: output.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: sourceExport.deletingLastPathComponent())
        }
        XCTAssertEqual(output.lastPathComponent, "DSC01000_LUT.jpg")
        XCTAssertEqual(sourceExport.lastPathComponent, "DSC01000.JPG")
        XCTAssertEqual(try Data(contentsOf: sourceExport), originalBytes)
        _ = try library.deletePhotos(ids: [original.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(for: original).path))
        XCTAssertNotNil(library.originalURL(for: processed))
        _ = try library.deletePhotos(ids: [processed.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.url(for: original).path))
    }

    func testSourceNameCollisionsExportIndependentlyAndDoNotModifyLiveOriginals() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let library = PhotoLibrary(directory: dir)
        var exported: [URL] = []
        defer { for url in exported { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
        for value in ["first", "second"] {
            let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: input) }
            let bytes = Data(value.utf8)
            try bytes.write(to: input)
            let photo = try library.addOriginalFile(input, filename: "DCIM/100MSDCF/DSC00001.ARW")
            let output = try library.exportURL(for: photo, original: true)
            exported.append(output)
            XCTAssertEqual(output.lastPathComponent, "DSC00001.ARW")
            XCTAssertEqual(try Data(contentsOf: output), bytes)
            try Data("edited by recipient".utf8).write(to: output)
            XCTAssertEqual(try Data(contentsOf: library.url(for: photo)), bytes)
        }
        XCTAssertNotEqual(exported[0], exported[1])
    }

    func testLegacyLUTReplacementRetainsCameraSourceIdentityAndOriginalExportName() throws {
        let dir = directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: input) }
        let bytes = imageData()
        try bytes.write(to: input)
        let library = PhotoLibrary(directory: dir)
        let original = try library.addOriginalFile(input, filename: "DSC10001.JPG", sourceCameraKey: "camera:10001")
        let updated = try library.applyLUTResult(imageData(), to: original, name: "Warm", intensity: 1)
        XCTAssertEqual(updated.sourceCameraKey, original.sourceCameraKey)
        XCTAssertEqual(updated.sourceFilename, original.sourceFilename)
        let output = try library.exportURL(for: updated, original: true)
        defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
        XCTAssertEqual(output.lastPathComponent, "DSC10001.JPG")
        XCTAssertEqual(try Data(contentsOf: output), bytes)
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
