import XCTest
import Security
import LocalAuthentication
@testable import CopilotRuntime

final class ArchiveStoreTests: XCTestCase {
    func testNormalReadsReuseOneArchiveAccessAcrossFeatures() throws {
        let url = try temporaryArchiveURL()
        let key = Data(repeating: 0x2a, count: 32)
        var opens = 0
        let access = ArchiveRepositoryAccess(create: {
            opens += 1
            return try ArchiveRepository(store: ArchiveStore(url: url, key: key))
        })

        let recognition = try access.open()
        let history = try access.open()
        let samples = try access.open()
        XCTAssertTrue(recognition === history)
        XCTAssertTrue(recognition === samples)
        XCTAssertEqual(opens, 1)
    }

    func testEncryptedArchiveReopensAndRejectsWrongKeyWithoutChangingBytes() throws {
        let url = try temporaryArchiveURL()
        let key = Data(repeating: 0x2a, count: 32)
        let store = try ArchiveStore(url: url, key: key)
        try store.verify()
        try store.execute("CREATE TABLE probe (value TEXT NOT NULL)")
        try store.execute("INSERT INTO probe VALUES ('private-fixture-text')")
        store.close()
        let bytes = try Data(contentsOf: url)
        XCTAssertFalse(bytes.isEmpty)
        XCTAssertNil(bytes.range(of: Data("private-fixture-text".utf8)))
        XCTAssertFalse(bytes.starts(with: Data("SQLite format 3".utf8)))
        XCTAssertThrowsError(try ArchiveStore(url: url, key: Data(repeating: 0x7b, count: 32)))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let reopened = try ArchiveStore(url: url, key: key)
        defer { reopened.close() }
        try reopened.verify()
        try reopened.execute("INSERT INTO probe SELECT value FROM probe")
    }

    func testMissingKeyForExistingDatabaseDoesNotCreateReplacementKey() throws {
        let url = try temporaryArchiveURL()
        let store = try ArchiveStore(url: url, key: Data(repeating: 0x2a, count: 32))
        try store.execute("CREATE TABLE probe (value TEXT)")
        store.close()
        let bytes = try Data(contentsOf: url)
        let service = "AISecretary.ArchiveTests.\(UUID().uuidString)"
        let keyStore = ArchiveKeyStore(databaseURL: url, service: service)
        XCTAssertThrowsError(try keyStore.loadOrCreate()) {
            XCTAssertEqual($0 as? ArchiveKeyStoreError, .missingKeyForExistingArchive)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(SecItemCopyMatching(keyQuery(service) as CFDictionary, nil), errSecItemNotFound)
    }

    func testKeychainPersistsOneRandom32ByteKey() throws {
        let url = try temporaryArchiveURL()
        let service = "AISecretary.ArchiveTests.\(UUID().uuidString)"
        defer { SecItemDelete(keyQuery(service) as CFDictionary) }
        let first = try ArchiveKeyStore(databaseURL: url, service: service).loadOrCreate()
        XCTAssertEqual(first.count, 32)
        XCTAssertEqual(try ArchiveKeyStore(databaseURL: url, service: service).loadOrCreate(), first)
    }

    func testInvalidKeyDoesNotCreateFileAndClosedStoreRejectsOperations() throws {
        let url = try temporaryArchiveURL()
        XCTAssertThrowsError(try ArchiveStore(url: url, key: Data()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let store = try ArchiveStore(url: url, key: Data(repeating: 1, count: 32))
        store.close()
        store.close()
        XCTAssertThrowsError(try store.verify())
        XCTAssertThrowsError(try store.execute("CREATE TABLE probe (value TEXT)"))
    }

    private func temporaryArchiveURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("archive.sqlite")
    }

    private func keyQuery(_ service: String) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: "archive-key", kSecUseAuthenticationContext as String: context]
    }
}
