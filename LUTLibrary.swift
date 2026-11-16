import Foundation
import SwiftUI

/// A .cube file that belongs to the app's Documents/LUT directory.
struct StoredLUT: Identifiable, Hashable {
    let filename: String
    let url: URL
    let byteCount: Int64

    var id: String { filename }
    var displayName: String { url.deletingPathExtension().lastPathComponent }
}

/// Keeps imported LUT files independently of CameraStore's in-memory selection.
/// Existing CameraStore.importLUT(_:) remains the single place that parses LUT data.
@MainActor
final class LUTLibrary: ObservableObject {
    @Published private(set) var files: [StoredLUT] = []

    static let maxBytes: Int64 = 16 * 1024 * 1024
    let directory: URL
    private let fileManager = FileManager.default
    private let bundledExamples: [URL]
    private var installationMarker: URL { directory.appendingPathComponent(".bundled-examples-installed") }

    init(directory: URL? = nil, bundledExamples: [URL]? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LUT", isDirectory: true)
        self.bundledExamples = bundledExamples ??
            ((Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil) ?? [])
             + (Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: "LUT") ?? []))
        do {
            try fileManager.createDirectory(at: self.directory, withIntermediateDirectories: true)
            try installBundledExamplesIfNeeded()
            try installStudioLooksIfNeeded()
            try reload()
        } catch {
            // The view will display the concrete error on a subsequent reload/import.
            files = []
        }
    }

    func reload() throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let urls = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )
        files = urls.compactMap { url -> StoredLUT? in
            guard url.pathExtension.lowercased() == "cube" else { return nil }
            guard let props = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  props.isRegularFile == true, props.isSymbolicLink != true else { return nil }
            return StoredLUT(filename: url.lastPathComponent, url: url,
                             byteCount: Int64(props.fileSize ?? 0))
        }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// A separate one-time marker adds the new looks to existing installations,
    /// without resurrecting a look the user subsequently deletes.
    private func installStudioLooksIfNeeded() throws {
        let marker = directory.appendingPathComponent(".studio-looks-v1-installed")
        guard !fileManager.fileExists(atPath: marker.path) else { return }
        let names: Set<String> = ["电影暖", "电影冷", "日系清新", "暖金", "经典黑白"]
        for source in bundledExamples where names.contains(source.deletingPathExtension().lastPathComponent) {
            let target = directory.appendingPathComponent(source.lastPathComponent)
            if !fileManager.fileExists(atPath: target.path) { try fileManager.copyItem(at: source, to: target) }
        }
        try Data("1".utf8).write(to: marker, options: .atomic)
    }

    /// Copies the picked file into the sandbox: the original provider URL need not stay valid.
    @discardableResult
    func importFile(_ source: URL) throws -> StoredLUT {
        guard source.pathExtension.lowercased() == "cube" else {
            throw LUTLibraryError.invalidType
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let attributes = try fileManager.attributesOfItem(atPath: source.path)
        let bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard bytes > 0, bytes <= Self.maxBytes else { throw LUTLibraryError.invalidSize }
        guard (attributes[.type] as? FileAttributeType) == .typeRegular else {
            throw LUTLibraryError.invalidType
        }
        try verifyCubeHeader(at: source)

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if source.standardizedFileURL.deletingLastPathComponent() == directory.standardizedFileURL {
            try reload()
            guard let result = files.first(where: { $0.filename == source.lastPathComponent }) else {
                throw LUTLibraryError.invalidType
            }
            return result
        }

        // Don't overwrite an existing LUT when another file has the same display name.
        let rawName = source.deletingPathExtension().lastPathComponent
        let stem = String(rawName.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        let base = stem.isEmpty ? "Imported_LUT" : stem
        var candidate = directory.appendingPathComponent(base).appendingPathExtension("cube")
        var number = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base)_\(number)").appendingPathExtension("cube")
            number += 1
        }
        try fileManager.copyItem(at: source, to: candidate)
        try reload()
        guard let result = files.first(where: { $0.filename == candidate.lastPathComponent }) else {
            throw LUTLibraryError.invalidType
        }
        return result
    }

    func remove(_ item: StoredLUT) throws {
        // Only remove files inside this app-owned directory.
        guard item.url.standardizedFileURL.deletingLastPathComponent() == directory.standardizedFileURL,
              item.url.pathExtension.lowercased() == "cube" else {
            throw LUTLibraryError.invalidType
        }
        // Persist the first-run marker before deleting, including after an interrupted
        // initial install. A successfully removed sample must not reappear on reopening.
        if !fileManager.fileExists(atPath: installationMarker.path) {
            try Data("1".utf8).write(to: installationMarker, options: .atomic)
        }
        try fileManager.removeItem(at: item.url)
        // There is no separate LUT index: files is a directory snapshot. Update only
        // after successful removal rather than turning a later reload failure into
        // an ambiguous deletion failure with a stale row still visible.
        files.removeAll { $0.url.standardizedFileURL == item.url.standardizedFileURL }
    }

    func verifyUsable(_ item: StoredLUT) throws {
        guard item.url.standardizedFileURL.deletingLastPathComponent() == directory.standardizedFileURL,
              item.byteCount > 0, item.byteCount <= Self.maxBytes else {
            throw LUTLibraryError.invalidSize
        }
        try verifyCubeHeader(at: item.url)
    }

    /// A cheap preflight only; CameraStore.importLUT performs full LUT parsing.
    private func verifyCubeHeader(at file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: 16_384) ?? Data()
        let text = String(decoding: prefix, as: UTF8.self)
        let dimensions = text.components(separatedBy: .newlines).compactMap { line -> Int? in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.hasPrefix("#") else { return nil }
            let words = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard words.count == 2, words[0].uppercased() == "LUT_3D_SIZE" else { return nil }
            return Int(words[1])
        }
        guard dimensions.contains(where: { (2...64).contains($0) }) else {
            throw LUTLibraryError.invalidHeader
        }
    }

    /// Seeds samples once for this library; deleting a sample is a persistent choice.
    private func installBundledExamplesIfNeeded() throws {
        guard !fileManager.fileExists(atPath: installationMarker.path) else { return }
        for source in bundledExamples {
            let target = directory.appendingPathComponent(source.lastPathComponent)
            if !fileManager.fileExists(atPath: target.path) {
                try fileManager.copyItem(at: source, to: target)
            }
        }
        try Data("1".utf8).write(to: installationMarker, options: .atomic)
    }
}

enum LUTLibraryError: LocalizedError {
    case invalidType, invalidSize, invalidHeader

    var errorDescription: String? {
        switch self {
        case .invalidType:
            return "只支持普通 .cube 文件。请在文件 App 中选择有效的 3D LUT。"
        case .invalidSize:
            return "LUT 文件必须大于 0 字节且不超过 16 MB。"
        case .invalidHeader:
            return "未识别到有效的 LUT_3D_SIZE（2–64）。请确认这是 3D .cube 滤镜。"
        }
    }
}
