import Foundation

/// Records stages and service outcomes, never credential values or HTTP/GATT bodies.
@MainActor enum ConnectionDiagnostics {
    private(set) static var lines = Array((UserDefaults.standard.stringArray(forKey: "connectionDiagnostics") ?? []).suffix(160))
    static func log(_ message: String) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        lines.append(ISO8601DateFormatter().string(from: Date()) + " " + message)
        lines = Array(lines.suffix(160))
        UserDefaults.standard.set(lines, forKey: "connectionDiagnostics")
        #if DEBUG
        NSLog("[A7C2.Connection] %@", message)
        #endif
    }
}
