import Foundation
import Security
import LocalAuthentication

enum ArchiveKeyStoreError: Error, Equatable {
    case missingKeyForExistingArchive, invalidKey
    case keychain(OSStatus)
}

final class ArchiveKeyStore {
    private let databaseURL: URL
    private let service: String

    init(databaseURL: URL = ArchiveStore.defaultURL(), service: String = "AISecretary.Archive") {
        self.databaseURL = databaseURL
        self.service = service
    }

    func loadOrCreate() throws -> Data {
        if let key = try load() { return key }
        guard !FileManager.default.fileExists(atPath: databaseURL.path) else {
            throw ArchiveKeyStoreError.missingKeyForExistingArchive
        }
        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw ArchiveKeyStoreError.keychain(status) }
        var attributes = query()
        attributes[kSecValueData as String] = key
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let result = SecItemAdd(attributes as CFDictionary, nil)
        if result == errSecDuplicateItem, let existing = try load() { return existing }
        guard result == errSecSuccess else { throw ArchiveKeyStoreError.keychain(result) }
        return key
    }

    private func load() throws -> Data? {
        var attributes = query()
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw ArchiveKeyStoreError.keychain(status) }
        guard let key = result as? Data, key.count == 32 else { throw ArchiveKeyStoreError.invalidKey }
        return key
    }

    private func query() -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: "archive-key", kSecUseAuthenticationContext as String: context]
    }
}
