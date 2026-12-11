import Foundation
import Security
import NexioDomain

/// Secrets live in the iOS Keychain, readable only on this device after first unlock and excluded from
/// iCloud and device backups (`ThisDeviceOnly`). That is why secrets never move with a data transfer.
///
/// This protects data at rest. It does not make a client-side API key impossible to extract from a
/// compromised device; commercial multi-user use must move these keys to a trusted backend.
public struct KeychainCredentialStore: CredentialStore {
    private let service: String
    public init(service: String = "com.nexiolab.socialai.credentials") { self.service = service }

    private func query(_ alias: String) throws -> [String: Any] {
        guard !alias.isEmpty, alias.unicodeScalars.allSatisfy({ ($0.isASCII && $0.properties.isAlphabetic) || ("0"..."9").contains(Character($0)) || "._-".unicodeScalars.contains($0) }) else {
            throw CredentialError.invalidAlias
        }
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: alias]
    }

    public func put(_ alias: String, _ secret: String) async throws {
        var q = try query(alias)
        SecItemDelete(q as CFDictionary)
        q[kSecValueData as String] = Data(secret.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw CredentialError.keychain(status) }
    }

    public func get(_ alias: String) async throws -> String? {
        var q = try query(alias)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw CredentialError.keychain(status) }
        return String(data: data, encoding: .utf8)
    }

    public func has(_ alias: String) async throws -> Bool { try await get(alias) != nil }

    public func delete(_ alias: String) async throws {
        let status = SecItemDelete(try query(alias) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CredentialError.keychain(status) }
    }

    public func masked(_ alias: String) async throws -> String? { try await get(alias).map(Self.mask) }

    public static func mask(_ secret: String) -> String { secret.count <= 8 ? "••••••••" : "••••••••" + secret.suffix(4) }
}

public enum CredentialError: Error, LocalizedError {
    case invalidAlias, keychain(OSStatus)
    public var errorDescription: String? {
        switch self { case .invalidAlias: "Invalid credential alias"; case .keychain(let s): "Keychain error \(s)" }
    }
}
