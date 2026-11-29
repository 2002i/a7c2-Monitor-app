import Foundation

public struct RemoteProperty: Codable, Identifiable, Equatable, Sendable {
    public var code: Int
    public var name: String
    public var group: String
    public var current: Int64
    public var writable: Bool
    public var values: [Int64]
    public var displayLabels: [Int64: String]? = nil
    public var id: Int { code }
    public func label(_ value: Int64) -> String {
        if let text = displayLabels?[value] { return text }
        switch code {
        case 0xD0DF: return [1: "自动", 2: "机械快门", 3: "电子快门"][value] ?? String(format: "0x%04llX", value)
        case 0x500E: return [1: "M 手动", 2: "P 程序自动", 3: "A 光圈优先", 4: "S 快门优先"][value] ?? String(format: "机身模式 0x%04llX", value)
        case 0x5013: return [1: "单张拍摄", 2: "连续拍摄", 3: "延时拍摄"][value] ?? String(format: "机身档位 0x%04llX", value)
        case 0xD22C: return [1: "广域", 2: "区", 3: "中央", 0x101: "点 S", 0x102: "点 M", 0x103: "点 L", 0x104: "扩展点",
                             0x201: "跟踪 广域", 0x202: "跟踪 区", 0x203: "跟踪 中央", 0x204: "跟踪 点 S",
                             0x205: "跟踪 点 M", 0x206: "跟踪 点 L", 0x207: "跟踪 扩展点"][value] ?? String(format: "机身区域 0x%04llX", value)
        case 0x5007: return value > 0 ? String(format: "F%g", Double(value) / 100) : "—"
        case 0x5008: return value > 0 ? String(format: "%g mm", Double(value) / 100) : "未报告"
        case 0x500A: return [1: "MF 手动", 2: "AF-S 单次", 3: "AF 微距", 0x8004: "AF-C 连续", 0x8005: "AF-A 自动", 0x8006: "DMF 直接手动"][value] ?? String(format: "机身模式 0x%04llX", value)
        case 0x5010: return String(format: "%+.1f EV", Double(value) / 1000)
        case 0xD20D:
            let numerator = (value >> 16) & 0xffff, denominator = value & 0xffff
            guard denominator > 0 else { return "BULB" }
            if numerator == 1 && denominator > 1 { return "1/\(denominator)" }
            return String(format: "%gs", Double(numerator) / Double(denominator))
        case 0xD21E: return value & 0xffffff == 0xffffff ? "AUTO" : "\(value & 0xffffff)"
        case 0x500F: return value == 0xffff ? "AUTO" : "\(value)"
        case 0xD20F: return "\(value)K"
        case 0xD222: return [1: "手机", 16: "相机存储卡", 17: "相机与手机"][value] ?? "\(value)"
        case 0xD269: return [0: "依机身设置", 1: "RAW 与 JPEG", 2: "仅 JPEG", 3: "仅 RAW", 4: "RAW 与 HEIF", 5: "仅 HEIF"][value] ?? "\(value)"
        case 0xD268: return [1: "原尺寸", 2: "小尺寸"][value] ?? "\(value)"
        case 0x5005: return [1: "手动", 2: "自动", 4: "日光", 5: "荧光灯", 6: "钨丝灯", 7: "闪光灯", 0x8001: "荧光灯 暖白", 0x8002: "荧光灯 冷白", 0x8003: "荧光灯 昼白", 0x8004: "荧光灯 日光", 0x8010: "阴天", 0x8011: "阴影", 0x8012: "色温", 0x8020: "自定义 1", 0x8021: "自定义 2", 0x8022: "自定义 3", 0x8030: "水下自动"][value] ?? String(format: "0x%04llX", value)
        default: return "\(value)"
        }
    }
    public var localizedName: String {
        [0x5007: "光圈", 0x5008: "当前焦距", 0x5009: "对焦距离（机身值）", 0x5010: "曝光补偿", 0x5005: "白平衡", 0x500F: "ISO", 0x500A: "对焦模式", 0x500E: "曝光模式", 0x5013: "驱动模式", 0xD0DF: "快门类型", 0xD22C: "对焦区域", 0xD222: "照片保存位置", 0xD268: "传输图像尺寸"][code] ?? name
    }
}

/// Uses the camera's current descriptor, so a variable-aperture lens never
/// keeps wide-end choices after zooming. Focal length is telemetry only here;
/// observing it does not establish support for motorized optical zoom.
public struct LensParameters: Sendable {
    public let aperture: RemoteProperty?
    public let focalLength: RemoteProperty?
    public let focus: [RemoteProperty]
    public init(properties: [RemoteProperty]) {
        aperture = properties.first { $0.code == 0x5007 }
        focalLength = properties.first { $0.code == 0x5008 }
        focus = properties.filter { [0x5009, 0x500A, 0x501C, 0xD22C].contains($0.code) }
    }
    public var apertureChoices: [Int64] {
        guard let aperture, aperture.writable else { return [] }
        return Set(aperture.values.filter { $0 > 0 }).sorted()
    }
    public var propertyCodes: Set<Int> { Set(([aperture, focalLength].compactMap { $0 } + focus).map(\.code)) }
    public var apertureRange: String? {
        guard let aperture, let first = apertureChoices.first, let last = apertureChoices.last else { return nil }
        return first == last ? aperture.label(first) : "\(aperture.label(first)) – \(aperture.label(last))"
    }
}

public struct CameraSessionInfo: Codable, Sendable {
    public let model: String
    public let firmware: String
    public let capture: Bool
    public let movie: Bool
    public let touch: Bool
    public let liveView: Bool
}
