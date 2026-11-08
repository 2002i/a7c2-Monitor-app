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
    var isVideo: Bool { filename.hasSuffix(".mov") }
}

@MainActor final class PhotoLibrary: ObservableObject {
    @Published private(set) var photos: [CapturedPhoto] = []
    @Published private(set) var savingIDs = Set<UUID>()
    @Published private(set) var processingIDs = Set<UUID>()
    @Published private(set) var queuedSavingIDs = Set<UUID>()
    var busyIDs: Set<UUID> { savingIDs.union(processingIDs).union(queuedSavingIDs) }
    private var unpersistedSaves = Set<UUID>()
    @Published private(set) var saveStatus = ""
    @Published private(set) var needsPhotoPermission = false
    private var saveTasks: [UUID: Task<Void, Error>] = [:]
    private let importToPhotos: (URL, Bool, Date) async throws -> String
    var unsavedCount: Int { photos.filter { !$0.savedToPhotos || unpersistedSaves.contains($0.id) }.count }
    func requiresSave(_ photo: CapturedPhoto) -> Bool {
        guard let current = photos.first(where: { $0.id == photo.id }) else { return false }
        return !current.savedToPhotos || unpersistedSaves.contains(current.id)
    }
    let directory: URL
    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    init(directory: URL? = nil, importer: ((URL, Bool, Date) async throws -> String)? = nil) {
        importToPhotos = importer ?? Self.importResource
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
            for i in photos.indices {
                if let data = try? Data(contentsOf: receiptURL(for: photos[i].id)),
                   let receipt = try? JSONDecoder().decode(SaveReceipt.self, from: data), !receipt.identifier.isEmpty {
                    photos[i].savedToPhotos = true
                    photos[i].systemAssetIdentifier = receipt.identifier
                    unpersistedSaves.insert(photos[i].id)
                }
            }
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
    private struct SaveReceipt: Codable { let identifier: String }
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
    /// Replace the new gallery entry with a JPEG derivative; retain its source
    /// file for recovery/sharing. The original is already durable before render.
    func applyLUTResult(_ data: Data, to original: CapturedPhoto, name: String, intensity: Double) throws -> CapturedPhoto {
        try requireWritableIndex()
        guard !savingIDs.contains(original.id), !queuedSavingIDs.contains(original.id) else { throw PhotoError.operationInProgress }
        guard UIImage(data: data) != nil,
              let index = photos.firstIndex(where: { $0.id == original.id }),
              !photos[index].savedToPhotos, photos[index].lutName == nil else { throw CameraError.invalidImage }
        let updated = CapturedPhoto(id: original.id, filename: "A7C2_\(original.id.uuidString)_LUT.jpg", createdAt: original.createdAt,
                                    isDemo: original.isDemo, savedToPhotos: false, lutName: name,
                                    lutIntensity: intensity, originalFilename: photos[index].filename)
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
        guard !processingIDs.contains(current.id) else { throw PhotoError.operationInProgress }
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
        let task = Task { @MainActor in
            self.saveStatus = "正在保存到系统相册…"
            do {
                let identifier = try await self.importToPhotos(file, current.isVideo, current.createdAt)
                guard !identifier.isEmpty else { throw PhotoError.noCreatedAsset }
                guard let i = self.photos.firstIndex(where: { $0.id == current.id }) else { throw PhotoError.missingFile }
                // Photos has already committed. Keep that fact even if index writing fails,
                // and leave a small receipt so a relaunch can avoid importing it again.
                self.photos[i].savedToPhotos = true
                self.photos[i].systemAssetIdentifier = identifier
                self.unpersistedSaves.insert(current.id)
                try? JSONEncoder().encode(SaveReceipt(identifier: identifier)).write(to: self.receiptURL(for: current.id), options: .atomic)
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
        guard queuedSavingIDs.isEmpty, processingIDs.isDisjoint(with: ids) else { throw PhotoError.operationInProgress }
        let pending = photos.filter { ids.contains($0.id) && (!$0.savedToPhotos || unpersistedSaves.contains($0.id)) }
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
    }
    private static func importResource(file: URL, isVideo: Bool, createdAt: Date) async throws -> String {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw PhotoError.permissionDenied }
        let receipt = PhotoImportReceipt()
        let changes: @Sendable () -> Void = {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            options.originalFilename = file.lastPathComponent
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
    func addVideo(_ file: URL, isDemo: Bool) throws -> CapturedPhoto {
        try requireWritableIndex()
        let id = UUID()
        let photo = CapturedPhoto(id: id, filename: "A7C2_\(id.uuidString).mov", createdAt: Date(), isDemo: isDemo, savedToPhotos: false)
        try FileManager.default.copyItem(at: file, to: url(for: photo))
        photos.insert(photo, at: 0)
        do { try persist() } catch { photos.removeAll { $0.id == id }; try? FileManager.default.removeItem(at: url(for: photo)); throw error }
        try? FileManager.default.removeItem(at: file)
        return photo
    }
    private func persist() throws { try JSONEncoder().encode(photos).write(to: indexURL, options: .atomic) }
}

enum PhotoError: LocalizedError {
    case permissionDenied, missingFile, noCreatedAsset, operationInProgress
    case indexUnavailable(String), savedButIndexFailed(String)
    var errorDescription: String? {
        switch self {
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
