import Foundation
import Security
import LocalAuthentication

enum ProviderCredentialError: Error {
    case emptyKey, invalidData
    case keychain(OSStatus)
}

protocol ProviderCredentialStoring {
    func read(_ provider: AIProviderKind) throws -> String?
    func save(_ key: String, for provider: AIProviderKind) throws
    func delete(_ provider: AIProviderKind) throws
}

final class ProviderCredentialStore: ProviderCredentialStoring {
    private let service: String
    init(service: String = "AISecretary.AIProvider") { self.service = service }

    func read(_ provider: AIProviderKind) throws -> String? {
        var attributes = query(provider)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw ProviderCredentialError.keychain(status) }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw ProviderCredentialError.invalidData
        }
        return key
    }

    func save(_ key: String, for provider: AIProviderKind) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ProviderCredentialError.emptyKey }
        let value = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(query(provider) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query(provider)
            attributes[kSecValueData as String] = Data(key.utf8)
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let result = SecItemAdd(attributes as CFDictionary, nil)
            guard result == errSecSuccess else { throw ProviderCredentialError.keychain(result) }
        } else if status != errSecSuccess {
            throw ProviderCredentialError.keychain(status)
        }
    }

    func delete(_ provider: AIProviderKind) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ProviderCredentialError.keychain(status)
        }
    }

    private func query(_ provider: AIProviderKind) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: provider.rawValue, kSecUseAuthenticationContext as String: context]
    }
}
