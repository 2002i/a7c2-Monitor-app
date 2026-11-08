import Foundation

/// Manufacturer data, rather than the user-editable name, identifies a camera.
/// The observed Sony camera header is 2D 01 03 00 vv 00 mm mm.
public struct SonyBLEAdvertisement: Equatable, Sendable {
    public let protocolVersion: UInt8?
    public let modelCode: String?
    public let pairingEnabled: Bool?

    public static func parse(manufacturerData: Data?, serviceUUIDs: [String]) -> Self? {
        if let manufacturerData {
            let bytes = Array(manufacturerData)
            if bytes.count >= 8, Array(bytes.prefix(4)) == [0x2d, 0x01, 0x03, 0x00] {
                let modelBytes = Array(bytes[6..<8])
                let model = modelBytes.allSatisfy { (0x20...0x7e).contains($0) } ? String(bytes: modelBytes, encoding: .ascii) : nil
                var pairing: Bool?
                var index = 8
                // Observed status tags: tag, value, zero terminator. Do not
                // guess offsets when a newer advertising layout differs.
                while index + 2 < bytes.count, bytes[index + 2] == 0 {
                    if bytes[index] == 0x22 { pairing = bytes[index + 1] & 0x40 != 0 }
                    index += 3
                }
                return .init(protocolVersion: bytes[4], modelCode: model, pairingEnabled: pairing)
            }
        }
        let known = [SonyBLEProtocol.controlService, SonyBLEProtocol.pairingService]
        if serviceUUIDs.contains(where: { known.contains($0.uppercased()) }) {
            return .init(protocolVersion: nil, modelCode: nil, pairingEnabled: nil)
        }
        return nil
    }
}

public enum SonyBLEProtocol {
    public static let controlService = "8000CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF"
    public static let pairingService = "8000EE00-EE00-FFFF-FFFF-FFFFFFFFFFFF"
    // The camera's service UUIDs are vendor-specific 128-bit values, but its
    // characteristic UUIDs are 16-bit values. Do not derive one from the other.
    // Confirmed by the user's ILCE-7CM2 GATT discovery on 2026-11-07.
    public static let registration = "EE01"
    public static let controlNotify = "CC01"
    public static let wifiStatus = "CC05"
    public static let wifiSSID = "CC06"
    public static let wifiPassword = "CC07"
    public static let secureAccess = "CC08"

    /// CBUUID may use the short form or the standard Bluetooth base UUID.
    /// Only collapse the standard base, never an unrelated vendor UUID.
    public static func canonicalUUID(_ value: String) -> String {
        let uuid = value.uppercased()
        let base = "-0000-1000-8000-00805F9B34FB"
        if uuid.count == 36, uuid.hasPrefix("0000"), uuid.hasSuffix(base) {
            let short = String(uuid.dropFirst(4).prefix(4))
            if short.allSatisfy({ $0.isHexDigit }) { return short }
        }
        return uuid
    }
    // Observed in independent Sony BLE research, not copied app code. These
    // requests are only sent after explicit selection of a discovered camera.
    public static let registrationRequest = Data([0x06, 0x08, 0x01, 0, 0, 0])
    public static let secureAccessRequest = Data([0x01])

    public static func decodeNetworkText(_ data: Data, maximumBytes: Int, allowEmpty: Bool = false) -> String? {
        var bytes = Array(data)
        // Observed on the user's A7C II 2.01: CC06 has 19 bytes with
        // [12 00 00], CC07 has 11 bytes with [0A 00 00]. The first byte
        // counts the remainder, followed by two zero header bytes. Accept
        // this exact envelope only; do not strip arbitrary control bytes.
        if bytes.count >= 3, Int(bytes[0]) == bytes.count - 1, bytes[1] == 0, bytes[2] == 0 {
            bytes.removeFirst(3)
        }
        while bytes.last == 0 { bytes.removeLast() }
        guard bytes.count <= maximumBytes, allowEmpty || !bytes.isEmpty,
              !bytes.contains(where: { $0 < 0x20 || $0 == 0x7f }),
              let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        return text
    }

    /// Structural metadata only. Printable bytes (including all password
    /// characters) and non-ASCII bytes are redacted; no payload is exported.
    public static func networkFieldShape(_ data: Data) -> String {
        let prefix = data.prefix(3).map { $0 < 0x20 ? String(format: "%02X", $0) : "redacted" }.joined(separator: ",")
        let zeros = data.reversed().prefix(while: { $0 == 0 }).count
        return "bytes=\(data.count); prefix=[\(prefix)]; trailingZeros=\(zeros)"
    }
}

/// No CoreBluetooth API reports "bonded". This state deliberately describes
/// completed GATT operations instead of claiming the system dialog appeared.
public enum BLEConnectionStage: Equatable, Sendable {
    case idle, connecting, discovering, subscribing, registering, requestingSecurity, bluetoothReady, readingNetwork, networkReady, failed
    public var inProgress: Bool {
        switch self { case .connecting, .discovering, .subscribing, .registering, .requestingSecurity, .readingNetwork: return true; default: return false }
    }
}
