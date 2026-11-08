import Foundation

public struct CameraMediaFile: Decodable, Identifiable, Sendable {
    public let key: String
    public let name: String
    public let size: UInt64
    public let format: Int
    public let created: String
    public var id: String { key }
    public var filename: String { (name as NSString).lastPathComponent }
    public var downloadable: Bool { (format == 0x3801 || format == 0xB110) && size <= 80 * 1024 * 1024 }
}
public struct CameraContentsPage: Decodable, Sendable {
    public let files: [CameraMediaFile]
    public let next: Int64
}
