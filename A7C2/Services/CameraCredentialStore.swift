import Foundation
import Security

/// A host is only a lookup key. The saved fingerprint must still be checked by
/// the transport before sending credentials, including on a reused IP address.
enum CameraCredentialStore {
    private static func query(_ host: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.dong.A7C2.camera-access",
         kSecAttrAccount as String: host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }
    static func load(host: String) -> CameraCredentials? {
        var request = query(host)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let credentials = try? JSONDecoder().decode(CameraCredentials.self, from: data), credentials.complete else { return nil }
        return credentials
    }
    static func save(_ credentials: CameraCredentials, host: String) throws {
        let data = try JSONEncoder().encode(credentials)
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let request = query(host)
        var result = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(request.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
    }
    static func remove(host: String) throws {
        let result = SecItemDelete(query(host) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
    }
}
