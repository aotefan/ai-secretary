import Foundation
import SQLCipher

enum ArchiveStoreError: Error, Equatable {
    case invalidKey, closed, cipherUnavailable, integrityFailed
    case database(Int32)
}

final class ArchiveStore {
    private let queue = DispatchQueue(label: "AISecretary.ArchiveStore")
    private var database: OpaquePointer?
    private let url: URL
    private let key: Data

    init(url: URL = ArchiveStore.defaultURL(), key: Data) throws {
        self.url = url
        self.key = key
        guard key.count == 32 else { throw ArchiveStoreError.invalidKey }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let exists = FileManager.default.fileExists(atPath: url.path)
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | (exists ? 0 : SQLITE_OPEN_CREATE)
        let result = sqlite3_open_v2(url.path, &database, flags, nil)
        guard result == SQLITE_OK else {
            if let database { sqlite3_close(database) }
            database = nil
            throw ArchiveStoreError.database(result)
        }
        do {
            let result = key.withUnsafeBytes { sqlite3_key(database, $0.baseAddress, Int32($0.count)) }
            guard result == SQLITE_OK else { throw ArchiveStoreError.database(result) }
            try verify()
            try execute("PRAGMA temp_store = MEMORY")
            try execute("PRAGMA secure_delete = ON")
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    func verify() throws {
        try queue.sync {
            guard let database else { throw ArchiveStoreError.closed }
            var version: OpaquePointer?
            let result = sqlite3_prepare_v2(database, "PRAGMA cipher_version", -1, &version, nil)
            defer { sqlite3_finalize(version) }
            guard result == SQLITE_OK, sqlite3_step(version) == SQLITE_ROW,
                  let text = sqlite3_column_text(version, 0), !String(cString: text).isEmpty else {
                throw ArchiveStoreError.cipherUnavailable
            }
            try run("SELECT count(*) FROM sqlite_master", database: database)
            var check: OpaquePointer?
            let prepared = sqlite3_prepare_v2(database, "PRAGMA cipher_integrity_check", -1, &check, nil)
            defer { sqlite3_finalize(check) }
            guard prepared == SQLITE_OK else { throw ArchiveStoreError.database(prepared) }
            // SQLCipher returns no rows on success; any row describes an integrity error.
            guard sqlite3_step(check) == SQLITE_DONE else { throw ArchiveStoreError.integrityFailed }
        }
    }

    // Schema and fixed test fixtures only. Message values must use prepared bindings.
    func execute(_ sql: String) throws {
        try queue.sync {
            guard let database else { throw ArchiveStoreError.closed }
            try run(sql, database: database)
        }
    }

    func close() {
        queue.sync {
            if let database { sqlite3_close(database) }
            database = nil
        }
    }

    // The connection is borrowed only for this synchronous scope. Do not escape it
    // or call another store method from the scope (the queue is non-reentrant).
    func withConnection<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        try queue.sync {
            guard let database else { throw ArchiveStoreError.closed }
            return try body(database)
        }
    }

    func migrate(toVersion target: Int32, schema: String) throws {
        try withConnection { database in
            var statement: OpaquePointer?
            let prepared = sqlite3_prepare_v2(database, "PRAGMA user_version", -1, &statement, nil)
            defer { sqlite3_finalize(statement) }
            guard prepared == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW else {
                throw ArchiveStoreError.database(sqlite3_errcode(database))
            }
            let version = sqlite3_column_int(statement, 0)
            guard version <= 5, (1...5).contains(target) else { throw ArchiveStoreError.database(SQLITE_SCHEMA) }
            guard version < target else { return }
            guard version == target - 1 else { throw ArchiveStoreError.database(SQLITE_SCHEMA) }
            sqlite3_finalize(statement)
            statement = nil
            // The backup API includes committed WAL pages and keeps the copy encrypted.
            // A unique filename never replaces an earlier migration backup.
            let backupURL = url.appendingPathExtension("v\(version)-\(UUID().uuidString).backup")
            let backup = try ArchiveStore(url: backupURL, key: key)
            defer { backup.close() }
            try backup.withConnection { destination in
                guard let copy = sqlite3_backup_init(destination, "main", database, "main") else {
                    throw ArchiveStoreError.database(sqlite3_errcode(destination))
                }
                let result = sqlite3_backup_step(copy, -1)
                let finished = sqlite3_backup_finish(copy)
                guard result == SQLITE_DONE, finished == SQLITE_OK else {
                    throw ArchiveStoreError.database(result == SQLITE_DONE ? finished : result)
                }
            }
            try backup.verify()
            try run("BEGIN IMMEDIATE", database: database)
            do {
                try run(schema, database: database)
                try run("PRAGMA user_version = \(target)", database: database)
                try run("COMMIT", database: database)
            } catch {
                try? run("ROLLBACK", database: database)
                throw error
            }
        }
    }

    private func run(_ sql: String, database: OpaquePointer) throws {
        let result = sqlite3_exec(database, sql, nil, nil, nil)
        // Do not include SQL or sqlite3_errmsg: they may contain private values.
        guard result == SQLITE_OK else { throw ArchiveStoreError.database(result) }
    }

    static func defaultURL() -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return root.appendingPathComponent("AI秘书", isDirectory: true).appendingPathComponent("archive.sqlite")
    }
}
