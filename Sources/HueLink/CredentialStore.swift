import Foundation
import Security

public struct BridgeCredentials: Codable, Equatable, Sendable {
    public var bridgeID, name, host, appKey, clientKey, certSHA256: String
    public init(bridgeID: String, name: String, host: String, appKey: String, clientKey: String, certSHA256: String) {
        self.bridgeID = bridgeID; self.name = name; self.host = host
        self.appKey = appKey; self.clientKey = clientKey; self.certSHA256 = certSHA256
    }
}

/// Der Bridge-Schlüssel liegt nur im Schlüsselbund.
public enum CredentialStore {
    private static let service = "de.kautz.taktlicht"
    private static func query(_ service: String = service) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "bridge"]
    }

    public static func load() -> BridgeCredentials? { load(service: service) }
    static func load(service: String) -> BridgeCredentials? {
        var q = query(service)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(BridgeCredentials.self, from: data)
    }

    public static func save(_ c: BridgeCredentials) throws {
        let value = [kSecValueData as String: try JSONEncoder().encode(c)]
        var status = SecItemUpdate(query() as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query().merging(value) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw HueError("Der Zugang zur Bridge ließ sich nicht im Schlüsselbund speichern (Code \(status)).")
        }
    }

    public static func delete() { SecItemDelete(query() as CFDictionary) }
}
