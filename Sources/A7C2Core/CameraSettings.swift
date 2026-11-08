import Foundation

public struct CameraSettings: Codable, Equatable {
    public var shutter: String
    public var aperture: String
    public var iso: String
    public var compensation: String
    public var whiteBalance: String

    public init(shutter: String = "1/250", aperture: String = "F5.6", iso: String = "400", compensation: String = "0.0", whiteBalance: String = "自动") {
        self.shutter = shutter; self.aperture = aperture; self.iso = iso
        self.compensation = compensation; self.whiteBalance = whiteBalance
    }

    public static let shutters = ["1/4000", "1/2000", "1/1000", "1/500", "1/250", "1/125", "1/60", "1/30", "1/15", "1/8", "1/4", "1/2", "1s", "2s", "5s", "10s", "30s"]
    public static let apertures = ["F4", "F4.5", "F5", "F5.6", "F6.3", "F8", "F11", "F16", "F22"]
    public static let isos = ["AUTO", "100", "200", "400", "800", "1600", "3200", "6400", "12800"]
    public static let compensations = ["-3.0", "-2.0", "-1.0", "-0.7", "-0.3", "0.0", "+0.3", "+0.7", "+1.0", "+2.0", "+3.0"]
    public static let whiteBalances = ["自动", "日光", "阴天", "钨丝灯", "3200K", "4300K", "5600K", "6500K"]

    public func validate() throws {
        guard Self.shutters.contains(shutter), Self.apertures.contains(aperture), Self.isos.contains(iso),
              Self.compensations.contains(compensation), Self.whiteBalances.contains(whiteBalance) else {
            throw PresetError.invalidSettings
        }
    }
}

public enum PresetError: LocalizedError {
    case invalidSettings, invalidDocument
    public var errorDescription: String? {
        switch self {
        case .invalidSettings: return "预设包含第一版不支持的参数值。"
        case .invalidDocument: return "预设格式无效，请导入 A7C2 version 1 或 2 的 JSON 预设。"
        }
    }
}

public struct ShootingPreset: Identifiable, Codable, Equatable {
    public var id: UUID
    public var version: Int
    public var name: String
    public var category: String
    public var settings: CameraSettings
    public var remoteValues: [RemotePresetValue]?
    public var cameraModel: String?

    public init(id: UUID = UUID(), name: String, category: String, settings: CameraSettings) {
        self.id = id; self.version = 1; self.name = name; self.category = category; self.settings = settings
    }

    public static func decode(_ data: Data) throws -> ShootingPreset {
        guard data.count <= 1_048_576,
              let preset = try? JSONDecoder().decode(Self.self, from: data), (1...2).contains(preset.version),
              !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              preset.name.count <= 40, preset.category.count <= 20 else { throw PresetError.invalidDocument }
        if preset.version == 1 { try preset.settings.validate() }
        else {
            guard let values = preset.remoteValues, !values.isEmpty, values.count <= 100,
                  Set(values.map(\.code)).count == values.count,
                  values.allSatisfy({ (0x5000...0xffff).contains($0.code) }),
                  (preset.cameraModel?.count ?? 0) <= 80 else { throw PresetError.invalidDocument }
        }
        return preset
    }

    public static let defaults: [ShootingPreset] = [
        .init(name: "旅行风景", category: "LANDSCAPE", settings: .init(shutter: "1/250", aperture: "F8", iso: "100", whiteBalance: "日光")),
        .init(name: "日常街拍", category: "STREET", settings: .init(shutter: "1/500", aperture: "F5.6", iso: "AUTO")),
        .init(name: "柔光人像", category: "PORTRAIT", settings: .init(shutter: "1/250", aperture: "F4", iso: "200", whiteBalance: "5600K")),
        .init(name: "城市夜色", category: "NIGHT", settings: .init(shutter: "1/60", aperture: "F4", iso: "3200", whiteBalance: "4300K"))
    ]
}

public struct RemotePresetValue: Codable, Equatable, Sendable {
    public var code: Int
    public var value: Int64
    public init(code: Int, value: Int64) { self.code = code; self.value = value }
}
