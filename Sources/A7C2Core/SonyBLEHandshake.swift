import Foundation

public struct SonyBLECharacteristic: Sendable {
    public let uuid: String
    public let writable: Bool
    public let notifiable: Bool
    public let notifying: Bool
    public init(uuid: String, writable: Bool = false, notifiable: Bool = false, notifying: Bool = false) {
        self.uuid = SonyBLEProtocol.canonicalUUID(uuid); self.writable = writable; self.notifiable = notifiable; self.notifying = notifying
    }
}

public enum SonyBLEOperation: Equatable, Sendable {
    case subscribe(String)
    case write(String, Data)
    public var uuid: String { switch self { case .subscribe(let uuid), .write(let uuid, _): return uuid } }
}

/// One outstanding GATT operation. Wi-Fi characteristics are deliberately not
/// prerequisites for registration/security negotiation.
public struct SonyBLEHandshake: Sendable {
    public enum Acknowledgement: Equatable { case ignored, advanced, rejected }
    public let operations: [SonyBLEOperation]
    private var index = 0
    public var pending: SonyBLEOperation? { index < operations.count ? operations[index] : nil }
    public var complete: Bool { pending == nil }

    public init(characteristics: [SonyBLECharacteristic], completedWrites: Set<String> = []) {
        var steps: [SonyBLEOperation] = []
        let completedWrites = Set(completedWrites.map(SonyBLEProtocol.canonicalUUID))
        func item(_ uuid: String) -> SonyBLECharacteristic? { characteristics.first { $0.uuid == uuid } }
        if let notify = item(SonyBLEProtocol.controlNotify), notify.notifiable, !notify.notifying {
            steps.append(.subscribe(notify.uuid))
        }
        if let register = item(SonyBLEProtocol.registration), register.writable, !completedWrites.contains(register.uuid) {
            steps.append(.write(register.uuid, SonyBLEProtocol.registrationRequest))
        }
        if let security = item(SonyBLEProtocol.secureAccess), security.writable, !completedWrites.contains(security.uuid) {
            steps.append(.write(security.uuid, SonyBLEProtocol.secureAccessRequest))
        }
        operations = steps
    }

    public mutating func acknowledge(uuid: String, isNotification: Bool, errorDomain: String? = nil, errorCode: Int? = nil) -> Acknowledgement {
        guard let pending, pending.uuid == SonyBLEProtocol.canonicalUUID(uuid) else { return .ignored }
        switch pending {
        case .subscribe: guard isNotification else { return .ignored }
        case .write: guard !isNotification else { return .ignored }
        }
        if let errorCode {
            // Observed registration-pending response; this only advances to
            // security negotiation, never declares a successful bond.
            guard !isNotification, pending.uuid == SonyBLEProtocol.registration,
                  errorDomain == "CBATTErrorDomain", errorCode == 0x90 else { return .rejected }
        }
        index += 1
        return .advanced
    }
}

public enum BLEFailureDescription {
    public static func describe(operation: String, domain: String, code: Int, detail: String) -> String {
        let reason: String
        if domain == "CBErrorDomain", code == 14 {
            reason = "机身与手机保存的配对信息不一致。请仅在出现此错误时，在 iPhone 蓝牙设置忽略该相机，并在机身删除对应手机记录后重新配对。"
        } else if domain == "CBErrorDomain", code == 15 {
            reason = "蓝牙加密协商超时，请确认手机和机身的配对提示后重新尝试。"
        } else if domain == "CBATTErrorDomain", [5, 8, 12, 15].contains(code) {
            reason = "受保护访问没有通过认证或授权，请确认两端配对提示；App 不会绕过认证或自动反复请求。"
        } else { reason = detail }
        return "\(operation)：\(reason) [\(domain), \(code)]"
    }
}
