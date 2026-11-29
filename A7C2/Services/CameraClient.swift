import UIKit

struct CameraCapabilities {
    let exposure: Bool
    let capture: Bool
    let liveView: Bool
}

/// Real adapters must authenticate, query supported values and read back settings
/// before advertising any capability. A TCP connection alone is not a session.
@MainActor protocol CameraClient: AnyObject {
    var capabilities: CameraCapabilities { get }
    func connect() async throws
    func disconnect()
    func apply(_ settings: CameraSettings) async throws -> CameraSettings
    func capture() async throws -> Data
    func liveFrame() async throws -> UIImage
}

@MainActor protocol RemoteCameraClient: CameraClient {
    var information: CameraSessionInfo? { get }
    var properties: [RemoteProperty] { get }
    var liveViewError: String? { get }
    func readProperties() async throws -> [RemoteProperty]
    func setProperty(_ code: Int, value: Int64) async throws
    func restartLiveView() async throws
}

enum CameraError: LocalizedError {
    case disconnected, invalidImage, frameUnavailable, unsupported(String)
    var errorDescription: String? {
        switch self {
        case .disconnected: return "请先连接相机或进入演示模式。"
        case .invalidImage: return "未能获取有效的 JPEG 照片。"
        case .frameUnavailable: return "正在等待实时画面。"
        case .unsupported(let reason): return reason
        }
    }
}

@MainActor final class DemoCameraClient: CameraClient {
    let capabilities = CameraCapabilities(exposure: true, capture: true, liveView: true)
    private var connected = false
    private let image = DemoScene.make()
    func connect() async throws { try await Task.sleep(nanoseconds: 250_000_000); connected = true }
    func disconnect() { connected = false }
    func apply(_ settings: CameraSettings) async throws -> CameraSettings {
        guard connected else { throw CameraError.disconnected }
        try settings.validate()
        try await Task.sleep(nanoseconds: 120_000_000)
        return settings
    }
    func liveFrame() async throws -> UIImage {
        guard connected else { throw CameraError.disconnected }
        return image
    }
    func capture() async throws -> Data {
        guard connected else { throw CameraError.disconnected }
        try await Task.sleep(nanoseconds: 180_000_000)
        guard let data = image.jpegData(compressionQuality: 0.95) else { throw CameraError.invalidImage }
        return data
    }
}

enum DemoScene {
    /// Procedural sample scene: never represents a camera feed.
    static func make() -> UIImage {
        let size = CGSize(width: 1800, height: 1200)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let c = renderer.cgContext
            let colors = [UIColor(red: 0.25, green: 0.38, blue: 0.47, alpha: 1).cgColor,
                          UIColor(red: 0.86, green: 0.74, blue: 0.56, alpha: 1).cgColor,
                          UIColor(red: 0.20, green: 0.32, blue: 0.34, alpha: 1).cgColor]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.55, 1])!
            c.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 1200), options: [])
            c.setFillColor(UIColor(red: 1, green: 0.87, blue: 0.63, alpha: 0.8).cgColor)
            c.fillEllipse(in: CGRect(x: 1230, y: 260, width: 110, height: 110))
            func mountain(_ points: [CGPoint], _ color: UIColor) {
                c.setFillColor(color.cgColor); c.beginPath(); c.move(to: CGPoint(x: 0, y: 900))
                points.forEach { c.addLine(to: $0) }; c.addLine(to: CGPoint(x: 1800, y: 1200))
                c.addLine(to: CGPoint(x: 0, y: 1200)); c.closePath(); c.fillPath()
            }
            mountain([.init(x: 0, y: 650), .init(x: 220, y: 520), .init(x: 410, y: 570), .init(x: 720, y: 300), .init(x: 980, y: 590), .init(x: 1220, y: 470), .init(x: 1500, y: 610), .init(x: 1800, y: 390)], UIColor(red: 0.35, green: 0.43, blue: 0.45, alpha: 1))
            mountain([.init(x: 0, y: 690), .init(x: 280, y: 700), .init(x: 620, y: 490), .init(x: 840, y: 670), .init(x: 1200, y: 590), .init(x: 1560, y: 750), .init(x: 1800, y: 610)], UIColor(red: 0.20, green: 0.31, blue: 0.33, alpha: 1))
            c.setFillColor(UIColor(red: 0.44, green: 0.55, blue: 0.52, alpha: 1).cgColor)
            c.fill(CGRect(x: 0, y: 830, width: 1800, height: 370))
            c.setStrokeColor(UIColor(white: 0.90, alpha: 0.12).cgColor)
            for i in 0..<35 {
                let y = CGFloat(850 + i * 10)
                c.move(to: CGPoint(x: CGFloat((i * 131) % 400), y: y)); c.addLine(to: CGPoint(x: CGFloat(1100 + (i * 71) % 700), y: y)); c.strokePath()
            }
            mountain([.init(x: 0, y: 950), .init(x: 230, y: 930), .init(x: 490, y: 1030), .init(x: 750, y: 1100), .init(x: 1190, y: 1170), .init(x: 1800, y: 1160)], UIColor(red: 0.07, green: 0.15, blue: 0.16, alpha: 1))
        }
    }
}

extension RemoteCameraClient {
    func currentSettings() -> CameraSettings {
        var result = CameraSettings(shutter: "—", aperture: "—", iso: "—", compensation: "—", whiteBalance: "—")
        func property(_ codes: [Int]) -> RemoteProperty? { codes.compactMap { code in properties.first { $0.code == code } }.first }
        if let p = property([0xD20D]) { result.shutter = p.label(p.current) }
        if let p = property([0x5007]) { result.aperture = p.label(p.current) }
        if let p = property([0xD21E, 0x500F]) { result.iso = p.label(p.current) }
        if let p = property([0x5010]) { result.compensation = String(format: "%+.1f", Double(p.current) / 1000); if p.current == 0 { result.compensation = "0.0" } }
        if let balance = property([0x5005]) {
            result.whiteBalance = balance.label(balance.current)
            if result.whiteBalance == "色温", let temperature = property([0xD20F]) {
                result.whiteBalance = temperature.label(temperature.current)
            }
        }
        return result
    }
    func apply(_ settings: CameraSettings) async throws -> CameraSettings {
        _ = try await readProperties()
        var changes: [(RemoteProperty, Int64)] = []
        func choose(_ codes: [Int], _ text: String, match: (RemoteProperty, Int64) -> String = { $0.label($1) }) throws {
            guard let p = codes.compactMap({ code in properties.first { $0.code == code } }).first else { throw CameraError.unsupported("相机未报告预设所需参数") }
            if match(p, p.current) == text { return }
            guard p.writable, let value = p.values.first(where: { match(p, $0) == text }) else { throw CameraError.unsupported("当前模式不允许设置 \(p.localizedName) 为 \(text)") }
            changes.append((p, value))
        }
        try choose([0xD20D], settings.shutter)
        try choose([0x5007], settings.aperture)
        try choose([0xD21E, 0x500F], settings.iso)
        try choose([0x5010], settings.compensation) { _, value in value == 0 ? "0.0" : String(format: "%+.1f", Double(value) / 1000) }
        if settings.whiteBalance.hasSuffix("K") {
            try choose([0x5005], "色温"); try choose([0xD20F], settings.whiteBalance)
        } else { try choose([0x5005], settings.whiteBalance) }
        // Preflight all values before the first write. Dependent constraints may
        // still change after a write; each bridge call rechecks and reads back.
        do { for (p, value) in changes { try await setProperty(p.code, value: value) } }
        catch { _ = try? await readProperties(); throw CameraError.unsupported("预设应用未完成，部分参数可能已改变。\(error.localizedDescription)") }
        return currentSettings()
    }
}

@MainActor protocol CameraFileCapture: RemoteCameraClient {
    func captureOriginal(to destination: URL) async throws -> CameraOriginalMetadata
}

@MainActor protocol OriginalTransferCamera: CameraFileCapture {
    var pendingImageCount: Int { get }
    var transferProgress: Int64 { get }
    func cancelTransfer()
    func downloadPendingOriginal(to destination: URL) async throws -> CameraOriginalMetadata
}
