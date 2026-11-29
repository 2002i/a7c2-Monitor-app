import Photos
import UIKit
import ImageIO

struct CapturedPhoto: Identifiable, Codable {
    let id: UUID
    let filename: String
    let createdAt: Date
    let isDemo: Bool
    var savedToPhotos: Bool
    var systemAssetIdentifier: String?
    var lutName: String?
    var lutIntensity: Double?
    var originalFilename: String?
    var systemStateUpdatedAt: Date?
    /// Camera-provided basename, retained even when this row is a LUT derivative.
    var rendition: String?
    var sourceFilename: String?
    /// Caller supplies a camera identity + source file key, not just a basename.
    var sourceCameraKey: String?
    var mediaKind: String?
    var developRecipe: PhotoDevelopRecipe?
    var isVideo: Bool { mediaKind == "video" || Self.videoExtensions.contains(fileExtension) }
    var isRAW: Bool { mediaKind == "raw" || Self.rawExtensions.contains(fileExtension) }
    var fileExtension: String { (filename as NSString).pathExtension.lowercased() }
    fileprivate static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "mxf", "mts", "m2ts", "avi"]
    static let rawExtensions: Set<String> = ["arw", "sr2", "srf", "dng", "raw", "cr2", "cr3", "nef", "nrw", "orf", "rw2", "raf", "pef", "rwl", "3fr", "fff", "iiq", "kdc", "mos", "mrw", "erf", "mef", "x3f"]
    fileprivate static func kind(for filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        if videoExtensions.contains(ext) { return "video" }
        if rawExtensions.contains(ext) { return "raw" }
        if ["jpg", "jpeg", "heic", "heif", "hif", "png", "tif", "tiff"].contains(ext) { return "photo" }
        return "file"
    }
}

enum MediaDeletionScope: String, CaseIterable, Identifiable {
    case appOnly, systemOnly, everywhere
    var id: String { rawValue }
    var title: String {
        switch self {
        case .appOnly: return "仅从 App 删除"
        case .systemOnly: return "仅从系统相册删除"
        case .everywhere: return "从两处删除"
        }
    }
}

/// Injectable Photos operations keep deletion tests away from the user's library.
struct SystemPhotoAccess {
    var authorization: () -> PHAuthorizationStatus
    var requestAuthorization: () async -> PHAuthorizationStatus
    var existingIdentifiers: (Set<String>) async throws -> Set<String>
    var delete: (Set<String>) async throws -> Void

    static let live = SystemPhotoAccess(
        authorization: { PHPhotoLibrary.authorizationStatus(for: .readWrite) },
        requestAuthorization: { await PHPhotoLibrary.requestAuthorization(for: .readWrite) },
        existingIdentifiers: { identifiers in
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(identifiers), options: nil)
            var found = Set<String>()
            assets.enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
            return found
        },
        delete: { identifiers in
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(identifiers), options: nil)
            guard assets.count == identifiers.count else { throw PhotoError.inaccessibleSystemAssets }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.deleteAssets(assets) }) { success, error in
                    if success { continuation.resume() }
                    else { continuation.resume(throwing: error ?? PhotoError.systemDeletionFailed) }
                }
            }
        }
    )
}

@MainActor final class PhotoLibrary: ObservableObject {
    @Published private(set) var photos: [CapturedPhoto] = []
    @Published private(set) var savingIDs = Set<UUID>()
    @Published private(set) var processingIDs = Set<UUID>()
    @Published private(set) var queuedSavingIDs = Set<UUID>()
    @Published private(set) var deletingIDs = Set<UUID>()
    @Published private(set) var refreshing = false
    @Published private(set) var needsLibraryPermission = false
    var busyIDs: Set<UUID> { savingIDs.union(processingIDs).union(queuedSavingIDs).union(deletingIDs) }
    private var unpersistedSaves = Set<UUID>()
    @Published private(set) var saveStatus = ""
    @Published private(set) var needsPhotoPermission = false
    private var saveTasks: [UUID: Task<Void, Error>] = [:]
    private let importToPhotos: (URL, Bool, Date, String?) async throws -> String
    private let systemAccess: SystemPhotoAccess
    var unsavedCount: Int { photos.filter { !$0.savedToPhotos || unpersistedSaves.contains($0.id) }.count }
    func requiresSave(_ photo: CapturedPhoto) -> Bool {
        guard let current = photos.first(where: { $0.id == photo.id }) else { return false }
        return !current.savedToPhotos || unpersistedSaves.contains(current.id)
    }
    let directory: URL
    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    init(directory: URL? = nil, importer: ((URL, Bool, Date) async throws -> String)? = nil, systemAccess: SystemPhotoAccess? = nil) {
        if let importer {
            importToPhotos = { file, isVideo, createdAt, _ in try await importer(file, isVideo, createdAt) }
        } else { importToPhotos = Self.importResource }
        self.systemAccess = systemAccess ?? .live
        self.directory = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Captures", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: indexURL.path) {
                photos = try JSONDecoder().decode([CapturedPhoto].self, from: Data(contentsOf: indexURL))
            }
            try recoverInterruptedDeletions()
            photos = photos.filter { Self.validFilename($0.filename) && FileManager.default.fileExists(atPath: self.directory.appendingPathComponent($0.filename).path) }
            var seen = Set<UUID>()
            photos = photos.filter { seen.insert($0.id).inserted }
            restoreSystemReceipts()
        } catch { loadError = error.localizedDescription }
        if loadError == nil, !unpersistedSaves.isEmpty {
            do {
                try persist()
                for id in unpersistedSaves { try? FileManager.default.removeItem(at: receiptURL(for: id)) }
                unpersistedSaves.removeAll()
            } catch { saveStatus = PhotoError.savedButIndexFailed(error.localizedDescription).localizedDescription }
        }
        refreshAuthorizationState()
    }
    private(set) var loadError: String?
    private struct SaveReceipt: Codable {
        let identifier: String?
        var updatedAt: Date? = nil
    }
    private func restoreSystemReceipts() {
        for i in photos.indices {
            guard let data = try? Data(contentsOf: receiptURL(for: photos[i].id)),
                  let receipt = try? JSONDecoder().decode(SaveReceipt.self, from: data) else { continue }
            let receiptDate = receipt.updatedAt ?? .distantPast
            let recordDate = photos[i].systemStateUpdatedAt ?? .distantPast
            // A failed removal of an older receipt must never resurrect a deleted asset.
            guard receiptDate >= recordDate else {
                try? FileManager.default.removeItem(at: receiptURL(for: photos[i].id))
                continue
            }
            photos[i].systemAssetIdentifier = receipt.identifier
            photos[i].savedToPhotos = receipt.identifier?.isEmpty == false
            photos[i].systemStateUpdatedAt = receipt.updatedAt
            unpersistedSaves.insert(photos[i].id)
        }
    }
    private static func validFilename(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".."
    }
    private func receiptURL(for id: UUID) -> URL { directory.appendingPathComponent(".saved-\(id.uuidString).json") }
    private func requireWritableIndex() throws {
        if let loadError { throw PhotoError.indexUnavailable(loadError) }
    }
    func beginProcessing(_ id: UUID) throws {
        guard photos.contains(where: { $0.id == id }) else { throw PhotoError.missingFile }
        guard !busyIDs.contains(id) else { throw PhotoError.operationInProgress }
        processingIDs.insert(id)
    }
    func endProcessing(_ id: UUID) { processingIDs.remove(id) }

    func url(for photo: CapturedPhoto) -> URL { directory.appendingPathComponent(photo.filename) }
    func add(_ data: Data, isDemo: Bool) throws -> CapturedPhoto {
        try requireWritableIndex()
        guard UIImage(data: data) != nil else { throw CameraError.invalidImage }
        let id = UUID()
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let type = source.flatMap { CGImageSourceGetType($0) as String? } ?? "public.jpeg"
        let ext = type.contains("heic") || type.contains("heif") ? "heic" : "jpg"
        let photo = CapturedPhoto(id: id, filename: "A7C2_\(id.uuidString).\(ext)", createdAt: Date(), isDemo: isDemo, savedToPhotos: false)
        try data.write(to: url(for: photo), options: .atomic)
        photos.insert(photo, at: 0)
        do { try persist() } catch { photos.removeAll { $0.id == photo.id }; try? FileManager.default.removeItem(at: url(for: photo)); throw error }
        return photo
    }
    /// Ingest a camera download without decoding, transcoding, or loading its full contents.
    /// The downloaded temporary input is consumed only after the index commits.
    func addOriginalFile(_ file: URL, filename: String, isDemo: Bool = false,
                         sourceCameraKey: String? = nil, createdAt: Date? = nil, rendition: String? = nil) throws -> CapturedPhoto {
        try requireWritableIndex()
        let sourceName = try Self.sourceBasename(filename)
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true, (attributes.fileSize ?? 0) > 0 else { throw PhotoError.invalidSourceFile }
        let id = UUID()
        let ext = (sourceName as NSString).pathExtension
        let storedName = "A7C2_\(id.uuidString)" + (ext.isEmpty ? "" : "." + ext)
        let photo = CapturedPhoto(id: id, filename: storedName, createdAt: createdAt ?? Date(), isDemo: isDemo,
                                  savedToPhotos: false, rendition: rendition, sourceFilename: sourceName, sourceCameraKey: sourceCameraKey,
                                  mediaKind: CapturedPhoto.kind(for: sourceName))
        let destination = url(for: photo)
        let sourcePath = file.resolvingSymlinksInPath().standardizedFileURL.path
        let temporaryPath = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let libraryPath = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let consumeTemporary = sourcePath.hasPrefix(temporaryPath + "/") && !sourcePath.hasPrefix(libraryPath + "/")
        // App downloads are already durable files on this volume. Move them into
        // the index instead of allocating a second multi-GB video copy.
        do {
            if consumeTemporary { try FileManager.default.moveItem(at: file, to: destination) }
            else { try FileManager.default.copyItem(at: file, to: destination) }
        }
        catch { try? FileManager.default.removeItem(at: destination); throw error }
        photos.insert(photo, at: 0)
        do { try persist() }
        catch {
            photos.removeAll { $0.id == id }
            if consumeTemporary {
                // If restoring fails, leave the completed file in place; never
                // discard the last copy after a failed local-index write.
                try? FileManager.default.moveItem(at: destination, to: file)
            } else { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
        return photo
    }

    /// Prefer the independent original row over an associated LUT derivative.
    func importedPhoto(sourceCameraKey: String) -> CapturedPhoto? {
        let matches = photos.filter { photo in
            photo.sourceCameraKey == sourceCameraKey && FileManager.default.isReadableFile(atPath: url(for: photo).path)
        }
        return matches.first(where: { $0.lutName == nil }) ?? matches.first
    }

    /// An independent LUT output keeps its own Photos receipt while sharing the durable source file.
    func addLUTDerivative(_ data: Data, original: CapturedPhoto, name: String, intensity: Double,
                          format: PhotoExportFormat = .jpeg, recipe: PhotoDevelopRecipe? = nil) throws -> CapturedPhoto {
        try requireWritableIndex()
        guard !deletingIDs.contains(original.id) else { throw PhotoError.operationInProgress }
        guard CGImageSourceCreateWithData(data as CFData, nil) != nil, let source = photos.first(where: { $0.id == original.id }) else {
            throw CameraError.invalidImage
        }
        let originalName = source.originalFilename ?? source.filename
        guard Self.validFilename(originalName), FileManager.default.isReadableFile(atPath: directory.appendingPathComponent(originalName).path) else {
            throw PhotoError.missingFile
        }
        let id = UUID()
        let photo = CapturedPhoto(id: id, filename: "A7C2_\(id.uuidString)_LUT.\(format.fileExtension)", createdAt: source.createdAt,
                                  isDemo: source.isDemo, savedToPhotos: false, lutName: name, lutIntensity: intensity,
                                  originalFilename: originalName, sourceFilename: source.sourceFilename ?? originalName,
                                  sourceCameraKey: source.sourceCameraKey, mediaKind: "photo", developRecipe: recipe)
        try data.write(to: url(for: photo), options: .atomic)
        photos.insert(photo, at: 0)
        do { try persist() }
        catch {
            photos.removeAll { $0.id == photo.id }
            try? FileManager.default.removeItem(at: url(for: photo))
            throw error
        }
        return photo
    }

    /// A separate export copy preserves bytes and the source basename without exposing the live
    /// library file to modifications by another app. FileManager copies without a full Data buffer.
    func exportURL(for photo: CapturedPhoto, original: Bool = false) throws -> URL {
        guard let current = photos.first(where: { $0.id == photo.id }) else { throw PhotoError.missingFile }
        guard !processingIDs.contains(current.id), !deletingIDs.contains(current.id) else { throw PhotoError.operationInProgress }
        let storedName = original ? (current.originalFilename ?? current.filename) : current.filename
        guard Self.validFilename(storedName) else { throw PhotoError.missingFile }
        let source = directory.appendingPathComponent(storedName)
        guard FileManager.default.isReadableFile(atPath: source.path) else { throw PhotoError.missingFile }
        let exportName = try exportFilename(for: current, original: original)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("A7C2Exports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let exported = folder.appendingPathComponent(exportName)
        do { try FileManager.default.copyItem(at: source, to: exported) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
        return exported
    }

    /// Only remove a disposable export directory, never a live library/source URL.
    nonisolated static func removeExportCopy(at url: URL) {
        guard url.isFileURL else { return }
        let file = url.resolvingSymlinksInPath().standardizedFileURL
        let folder = file.deletingLastPathComponent()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("A7C2Exports", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        guard UUID(uuidString: folder.lastPathComponent) != nil,
              folder.deletingLastPathComponent().path == root.path else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    private func exportFilename(for photo: CapturedPhoto, original: Bool) throws -> String {
        let storedName = original ? (photo.originalFilename ?? photo.filename) : photo.filename
        let sourceName = try Self.sourceBasename(photo.sourceFilename ?? storedName)
        if !original, photo.lutName != nil {
            // A rendered derivative must never inherit its source's RAW/HEIF extension.
            return (sourceName as NSString).deletingPathExtension + "_LUT." + (photo.filename as NSString).pathExtension
        }
        return sourceName
    }

    private static func sourceBasename(_ name: String) throws -> String {
        let basename = (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        guard validFilename(basename), basename.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw PhotoError.invalidSourceFile
        }
        return basename
    }

    /// Replace the new gallery entry with a JPEG derivative; retain its source
    /// file for recovery/sharing. The original is already durable before render.
    func applyLUTResult(_ data: Data, to original: CapturedPhoto, name: String, intensity: Double) throws -> CapturedPhoto {
        try requireWritableIndex()
        guard !savingIDs.contains(original.id), !queuedSavingIDs.contains(original.id), !deletingIDs.contains(original.id) else { throw PhotoError.operationInProgress }
        guard UIImage(data: data) != nil,
              let index = photos.firstIndex(where: { $0.id == original.id }),
              !photos[index].savedToPhotos, photos[index].lutName == nil else { throw CameraError.invalidImage }
        let updated = CapturedPhoto(id: original.id, filename: "A7C2_\(original.id.uuidString)_LUT.jpg", createdAt: original.createdAt,
                                    isDemo: original.isDemo, savedToPhotos: false, lutName: name,
                                    lutIntensity: intensity, originalFilename: photos[index].filename,
                                    sourceFilename: photos[index].sourceFilename ?? photos[index].filename,
                                    sourceCameraKey: photos[index].sourceCameraKey, mediaKind: "photo")
        try data.write(to: url(for: updated), options: .atomic)
        let prior = photos[index]; photos[index] = updated
        do { try persist() } catch { photos[index] = prior; try? FileManager.default.removeItem(at: url(for: updated)); throw error }
        return updated
    }
    func originalURL(for photo: CapturedPhoto) -> URL? {
        guard let name = photo.originalFilename, Self.validFilename(name) else { return nil }
        let url = directory.appendingPathComponent(name)
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }
    func saveToSystem(_ photo: CapturedPhoto) async throws {
        try requireWritableIndex()
        // A view may hold an original snapshot while LUT rendering replaces its entry.
        // Always export the current indexed version, never the caller's stale filename.
        guard let current = photos.first(where: { $0.id == photo.id }) else { throw PhotoError.missingFile }
        guard !processingIDs.contains(current.id), !deletingIDs.contains(current.id) else { throw PhotoError.operationInProgress }
        if let task = saveTasks[current.id] { return try await task.value }
        if current.savedToPhotos {
            if unpersistedSaves.contains(current.id) {
                try commitSaveReceipt(for: current.id)
                saveStatus = "系统相册保存记录已更新"
            }
            return
        }
        let file = url(for: current)
        guard FileManager.default.isReadableFile(atPath: file.path) else { throw PhotoError.missingFile }
        let systemFilename = try exportFilename(for: current, original: false)
        let task = Task { @MainActor in
            self.saveStatus = "正在保存到系统相册…"
            do {
                let identifier = try await self.importToPhotos(file, current.isVideo, current.createdAt, systemFilename)
                guard !identifier.isEmpty else { throw PhotoError.noCreatedAsset }
                guard let i = self.photos.firstIndex(where: { $0.id == current.id }) else { throw PhotoError.missingFile }
                // Photos has already committed. Keep that fact even if index writing fails,
                // and leave a small receipt so a relaunch can avoid importing it again.
                self.photos[i].savedToPhotos = true
                self.photos[i].systemAssetIdentifier = identifier
                self.photos[i].systemStateUpdatedAt = Date()
                self.unpersistedSaves.insert(current.id)
                try? JSONEncoder().encode(SaveReceipt(identifier: identifier, updatedAt: self.photos[i].systemStateUpdatedAt)).write(to: self.receiptURL(for: current.id), options: .atomic)
                try self.commitSaveReceipt(for: current.id)
                self.needsPhotoPermission = false
                self.saveStatus = "已存入系统“照片”，可在“最近项目”查看"
                ConnectionDiagnostics.log("Photos import committed; video=\(current.isVideo)")
            } catch {
                self.refreshAuthorizationState()
                self.saveStatus = error.localizedDescription
                let ns = error as NSError
                ConnectionDiagnostics.log("Photos import failed; domain=\(ns.domain); code=\(ns.code)")
                throw error
            }
        }
        saveTasks[current.id] = task; savingIDs.insert(current.id)
        defer { saveTasks[current.id] = nil; savingIDs.remove(current.id) }
        try await task.value
    }
    private func commitSaveReceipt(for id: UUID) throws {
        do { try persist() }
        catch { throw PhotoError.savedButIndexFailed(error.localizedDescription) }
        unpersistedSaves.remove(id)
        try? FileManager.default.removeItem(at: receiptURL(for: id))
    }
    @discardableResult func saveToSystem(ids: Set<UUID>) async throws -> Int {
        guard queuedSavingIDs.isEmpty, processingIDs.isDisjoint(with: ids), deletingIDs.isDisjoint(with: ids) else { throw PhotoError.operationInProgress }
        let selected = photos.filter { ids.contains($0.id) && (!$0.savedToPhotos || unpersistedSaves.contains($0.id)) }
        // Save durable camera originals before optional LUT outputs, regardless of gallery order.
        let pending = selected.filter { $0.lutName == nil } + selected.filter { $0.lutName != nil }
        queuedSavingIDs = Set(pending.map(\.id))
        defer { queuedSavingIDs.removeAll() }
        var count = 0
        for photo in pending {
            try Task.checkCancellation()
            try await saveToSystem(photo)
            queuedSavingIDs.remove(photo.id)
            count += 1
        }
        saveStatus = count == 0 ? "没有待保存的照片或视频" : "已将 \(count) 个项目存入系统“照片”"
        return count
    }
    @discardableResult func saveAllUnsaved() async throws -> Int {
        try await saveToSystem(ids: Set(photos.map(\.id)).subtracting(processingIDs))
    }

    static func isDeletionCancellation(_ error: Error) -> Bool {
        let ns = error as NSError
        return error is CancellationError || (ns.domain == PHPhotosErrorDomain && ns.code == PHPhotosError.Code.userCancelled.rawValue)
    }

    /// Only known asset identifiers created by this App are ever passed to Photos.
    /// When both copies are selected, a cancelled system confirmation leaves local files intact.
    @discardableResult func deleteMedia(ids: Set<UUID>, scope: MediaDeletionScope) async throws -> Int {
        try Task.checkCancellation()
        try requireWritableIndex()
        guard busyIDs.isDisjoint(with: ids) else { throw PhotoError.operationInProgress }
        if scope == .appOnly { return try deletePhotos(ids: ids) }
        let selected = photos.filter { ids.contains($0.id) }
        guard !selected.isEmpty else { return 0 }
        guard !selected.contains(where: { $0.savedToPhotos && ($0.systemAssetIdentifier?.isEmpty ?? true) }) else {
            throw PhotoError.untrackedSystemAsset
        }
        deletingIDs.formUnion(ids)
        defer { deletingIDs.subtract(ids) }
        let identifiers = Set(selected.compactMap(\.systemAssetIdentifier).filter { !$0.isEmpty })
        var systemCount = 0
        if !identifiers.isEmpty {
            let permission = await systemAccess.requestAuthorization()
            guard permission == .authorized || permission == .limited else {
                needsLibraryPermission = true
                throw PhotoError.systemPermissionDenied
            }
            let existing = try await systemAccess.existingIdentifiers(identifiers)
            let latestPermission = systemAccess.authorization()
            guard latestPermission == .authorized || (latestPermission == .limited && identifiers.isSubset(of: existing)) else {
                needsLibraryPermission = true
                throw PhotoError.inaccessibleSystemAssets
            }
            try Task.checkCancellation()
            let targets = existing.intersection(identifiers)
            if !targets.isEmpty {
                do { try await systemAccess.delete(targets) }
                catch {
                    if Self.isDeletionCancellation(error) { saveStatus = "已取消删除，文件保持不变。" }
                    throw error
                }
            }
            // Full access confirms missing assets are already gone; limited access never does.
            let removed = Set(selected.filter { $0.systemAssetIdentifier.map(identifiers.contains) == true }.map(\.id))
            try recordSystemRemoval(ids: removed)
            systemCount = removed.count
            needsLibraryPermission = false
        }
        if scope == .everywhere {
            // No suspension between releasing this lock and the synchronous local transaction.
            deletingIDs.subtract(ids)
            do {
                let count = try deletePhotos(ids: ids)
                saveStatus = "已从 App 和系统相册移除所选项目"
                return count
            } catch {
                if systemCount > 0 { throw PhotoError.localDeletionAfterSystemFailure(error.localizedDescription) }
                throw error
            }
        }
        saveStatus = systemCount == 0 ? "所选项目没有可删除的系统相册副本" : "已移除系统相册副本，App 内文件保留"
        return systemCount
    }

    private func recordSystemRemoval(ids: Set<UUID>) throws {
        guard !ids.isEmpty else { return }
        for i in photos.indices where ids.contains(photos[i].id) {
            photos[i].savedToPhotos = false
            photos[i].systemAssetIdentifier = nil
            photos[i].systemStateUpdatedAt = Date()
            unpersistedSaves.insert(photos[i].id)
            // A nil identifier is a deletion receipt, overriding any previous save receipt.
            try? JSONEncoder().encode(SaveReceipt(identifier: nil, updatedAt: photos[i].systemStateUpdatedAt))
                .write(to: receiptURL(for: photos[i].id), options: .atomic)
        }
        do { try persist() }
        catch {
            let failure = PhotoError.systemRemovalIndexFailed(error.localizedDescription)
            saveStatus = failure.localizedDescription
            throw failure
        }
        for id in ids {
            unpersistedSaves.remove(id)
            try? FileManager.default.removeItem(at: receiptURL(for: id))
        }
    }

    /// Refresh local files and known Photos receipts without requesting broader access.
    /// Never replace an in-flight save with an older disk snapshot or limited-library absence.
    func refresh() async throws {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        refreshAuthorizationState()
        if loadError != nil, busyIDs.isEmpty {
            do {
                let restored = try JSONDecoder().decode([CapturedPhoto].self, from: Data(contentsOf: indexURL))
                photos = restored.filter { Self.validFilename($0.filename) }
                loadError = nil
                restoreSystemReceipts()
            } catch { loadError = error.localizedDescription }
        }
        try requireWritableIndex()
        try recoverInterruptedDeletions()
        let prior = photos
        photos = photos.filter { busyIDs.contains($0.id) || FileManager.default.isReadableFile(atPath: url(for: $0).path) }
        do { try persist() } catch { photos = prior; throw error }
        for id in unpersistedSaves { try? FileManager.default.removeItem(at: receiptURL(for: id)) }
        unpersistedSaves.removeAll()
        guard systemAccess.authorization() == .authorized else { return }
        let checking = photos.filter { !busyIDs.contains($0.id) && $0.systemAssetIdentifier != nil }
        let identifiers = Set(checking.compactMap(\.systemAssetIdentifier))
        guard !identifiers.isEmpty else { return }
        let existing = try await systemAccess.existingIdentifiers(identifiers)
        guard systemAccess.authorization() == .authorized else { return }
        let missing = Set(checking.compactMap { snapshot -> UUID? in
            guard !busyIDs.contains(snapshot.id), let identifier = snapshot.systemAssetIdentifier,
                  !existing.contains(identifier),
                  photos.first(where: { $0.id == snapshot.id })?.systemAssetIdentifier == identifier else { return nil }
            return snapshot.id
        })
        try recordSystemRemoval(ids: missing)
    }

    /// Only removes App-owned media. Photos assets and camera storage are untouched.
    /// Stage files first, commit the index, then dispose of the staging directory.
    @discardableResult func deletePhotos(ids: Set<UUID>) throws -> Int {
        try requireWritableIndex()
        guard busyIDs.isDisjoint(with: ids) else { throw PhotoError.operationInProgress }
        let removing = photos.filter { ids.contains($0.id) }
        guard !removing.isEmpty else { return 0 }
        let remaining = photos.filter { !ids.contains($0.id) }
        let retainedNames = Set(remaining.flatMap { [$0.filename, $0.originalFilename].compactMap { $0 } })
        let names = Set(removing.flatMap { [$0.filename, $0.originalFilename].compactMap { $0 } })
            .subtracting(retainedNames).filter(Self.validFilename)
        let stage = directory.appendingPathComponent(".deleting-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        do {
            for name in names {
                let source = directory.appendingPathComponent(name)
                if fm.fileExists(atPath: source.path) { try fm.moveItem(at: source, to: stage.appendingPathComponent(name)) }
            }
            try JSONEncoder().encode(remaining).write(to: indexURL, options: .atomic)
        } catch {
            // Roll back all moved files. A retained staging folder is recovered at launch.
            if let files = try? fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil) {
                for file in files { try? fm.moveItem(at: file, to: directory.appendingPathComponent(file.lastPathComponent)) }
            }
            if (try? fm.contentsOfDirectory(atPath: stage.path).isEmpty) == true { try? fm.removeItem(at: stage) }
            throw error
        }
        photos = remaining
        for item in removing {
            unpersistedSaves.remove(item.id)
            try? fm.removeItem(at: receiptURL(for: item.id))
        }
        try? fm.removeItem(at: stage)
        return removing.count
    }
    private func recoverInterruptedDeletions() throws {
        let fm = FileManager.default
        let retained = Set(photos.flatMap { [$0.filename, $0.originalFilename].compactMap { $0 } })
        for stage in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) where stage.lastPathComponent.hasPrefix(".deleting-") {
            guard (try stage.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else { continue }
            for file in try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil) where retained.contains(file.lastPathComponent) {
                let target = directory.appendingPathComponent(file.lastPathComponent)
                if !fm.fileExists(atPath: target.path) { try fm.moveItem(at: file, to: target) }
            }
            try fm.removeItem(at: stage)
        }
    }
    func refreshAuthorizationState() {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        needsPhotoPermission = status == .denied || status == .restricted
        let reading = systemAccess.authorization()
        if reading == .authorized { needsLibraryPermission = false }
        else if reading == .denied || reading == .restricted { needsLibraryPermission = true }
    }
    private static func importResource(file: URL, isVideo: Bool, createdAt: Date, originalFilename: String?) async throws -> String {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw PhotoError.permissionDenied }
        let receipt = PhotoImportReceipt()
        let changes: @Sendable () -> Void = {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            options.originalFilename = originalFilename ?? file.lastPathComponent
            request.addResource(with: isVideo ? .video : .photo, fileURL: file, options: options)
            request.creationDate = createdAt
            receipt.set(request.placeholderForCreatedAsset?.localIdentifier)
        }
        return try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges(changes) { success, error in
                if success, let identifier = receipt.get(), !identifier.isEmpty { continuation.resume(returning: identifier) }
                else { continuation.resume(throwing: error ?? PhotoError.noCreatedAsset) }
            }
        }
    }
    func addVideo(_ file: URL, isDemo: Bool, lutName: String? = nil, lutIntensity: Double? = nil) throws -> CapturedPhoto {
        try requireWritableIndex()
        let id = UUID()
        let photo = CapturedPhoto(id: id, filename: "A7C2_\(id.uuidString).mov", createdAt: Date(), isDemo: isDemo, savedToPhotos: false, lutName: lutName, lutIntensity: lutIntensity)
        try FileManager.default.copyItem(at: file, to: url(for: photo))
        photos.insert(photo, at: 0)
        do { try persist() } catch { photos.removeAll { $0.id == id }; try? FileManager.default.removeItem(at: url(for: photo)); throw error }
        try? FileManager.default.removeItem(at: file)
        return photo
    }
    private func persist() throws { try JSONEncoder().encode(photos).write(to: indexURL, options: .atomic) }
}

enum PhotoError: LocalizedError {
    case permissionDenied, missingFile, noCreatedAsset, operationInProgress, invalidSourceFile
    case systemPermissionDenied, inaccessibleSystemAssets, systemDeletionFailed, untrackedSystemAsset
    case systemRemovalIndexFailed(String), localDeletionAfterSystemFailure(String)
    case indexUnavailable(String), savedButIndexFailed(String)
    var errorDescription: String? {
        switch self {
        case .invalidSourceFile: return "相机源文件为空、名称无效或不可读取，尚未导入 App。"
        case .systemPermissionDenied: return "删除系统相册副本需要“照片”读写权限。App 文件已保留，请在设置中允许访问照片后重试。"
        case .inaccessibleSystemAssets: return "当前照片访问范围未包含全部所选副本。未执行删除，请在系统设置允许完整照片访问后重试。"
        case .systemDeletionFailed: return "系统未确认删除，App 内文件已保留。"
        case .untrackedSystemAsset: return "部分旧照片没有系统相册标识，无法确认对应副本。请在系统“照片”中删除这些副本，或选择仅从 App 删除。"
        case .systemRemovalIndexFailed(let reason): return "系统相册副本已移除，App 文件仍保留，但本地记录更新失败。刷新后可重试：\(reason)"
        case .localDeletionAfterSystemFailure(let reason): return "系统相册副本已移除，但 App 内文件删除未完成，请重试仅从 App 删除：\(reason)"
        case .operationInProgress: return "所选项目正在处理或保存，请完成后重试。"
        case .indexUnavailable(let reason): return "本地照片列表无法读取，暂时无法更改照片：\(reason)"
        case .savedButIndexFailed(let reason): return "照片已存入系统相册，但本地保存记录未能更新。请重试以更新记录：\(reason)"
        case .permissionDenied: return "照片已保留在 App 中。请在系统设置允许 A7C2 添加照片，再点击“补存未同步照片”。"
        case .missingFile: return "App 中的照片文件已不可读取，尚未写入系统相册。"
        case .noCreatedAsset: return "系统未确认创建照片，原文件仍在 App 中，请重试保存。"
        }
    }
}

/// Photos executes its change block and completion away from the UI actor.
private final class PhotoImportReceipt: @unchecked Sendable {
    private let lock = NSLock()
    private var identifier: String?
    func set(_ value: String?) { lock.lock(); defer { lock.unlock() }; identifier = value }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return identifier }
}
