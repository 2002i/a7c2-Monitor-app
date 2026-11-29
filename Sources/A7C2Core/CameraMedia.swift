import Foundation

public struct CameraMediaFile: Decodable, Identifiable, Sendable {
    public let key: String
    public let name: String
    public let size: UInt64
    public let format: Int
    public let created: String
    public let hasVideo: Bool?
    public let hasAudio: Bool?
    public var id: String { key }
    public var filename: String { (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent }
    private var fileExtension: String { (filename as NSString).pathExtension.lowercased() }
    public var isVideo: Bool { hasVideo == true || ["mp4", "mov", "m4v", "mxf", "mts", "m2ts", "avi"].contains(fileExtension) }
    public var isRAW: Bool { ["arw", "srf", "sr2", "dng"].contains(fileExtension) }
    public var isPhoto: Bool { !isVideo && (isRAW || format == 0x3801 || format == 0xB110 || ["jpg", "jpeg", "heic", "heif", "hif", "tif", "tiff"].contains(fileExtension)) }
    public var downloadable: Bool { size > 0 && size <= UInt64(Int64.max) && (isPhoto || isVideo) }
    public var typeLabel: String { isVideo ? "视频原文件" : isRAW ? "RAW 原文件" : isPhoto ? "照片原文件" : "其他文件" }
}

/// Metadata comes from the camera's object descriptor, not from re-encoding.
public struct CameraOriginalMetadata: Decodable, Sendable {
    public let name: String
    public let format: Int
    public let size: UInt64
    public let created: String?
    public var rendition: String? = nil
    public var filename: String { (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent }
    public var creationDate: Date? {
        guard let text = created?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        iso.formatOptions.insert(.withFractionalSeconds)
        if let date = iso.date(from: text) { return date }
        // PTP ObjectInfo uses a basic date, optionally with fractions and a zone.
        // No zone means the camera's local time; do not replace it with import time.
        guard text.range(of: #"^\d{8}T\d{6}(\.\d+)?(Z|[+-]\d{4})?$"#, options: .regularExpression) != nil else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.isLenient = false
        let zoneStart = text.range(of: #"(Z|[+-]\d{4})$"#, options: .regularExpression)?.lowerBound ?? text.endIndex
        var format = "yyyyMMdd'T'HHmmss"
        if let dot = text.firstIndex(of: ".") {
            format += "." + String(repeating: "S", count: text.distance(from: text.index(after: dot), to: zoneStart))
        }
        if zoneStart < text.endIndex { format += "Z" }
        formatter.dateFormat = format
        return formatter.date(from: text)
    }
}
public struct CameraContentsPage: Decodable, Sendable {
    public let files: [CameraMediaFile]
    public let next: Int64
}
