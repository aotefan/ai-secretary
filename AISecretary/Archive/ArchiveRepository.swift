import Foundation
import SQLCipher

/// Shares one opened encrypted archive for normal App use, so each recognition or
/// sample operation does not ask Keychain for the same key again.
final class ArchiveRepositoryAccess {
    private let create: () throws -> ArchiveRepository
    private let lock = NSLock()
    private var cached: ArchiveRepository?

    init(create: @escaping () throws -> ArchiveRepository = {
        let key = try ArchiveKeyStore().loadOrCreate()
        return try ArchiveRepository(store: ArchiveStore(key: key))
    }) {
        self.create = create
    }

    func open() throws -> ArchiveRepository {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let repository = try create()
        cached = repository
        return repository
    }
}

enum ArchiveRepositoryError: Error {
    case sessionMismatch, invalidRow, mediaContentForbidden, invalidMediaSample, invalidMediaSuggestion
}

final class ArchiveRepository {
    private let store: ArchiveStore

    init(store: ArchiveStore) throws {
        self.store = store
        try store.execute("PRAGMA foreign_keys = ON")
        try store.migrate(toVersion: 1, schema: """
            CREATE TABLE session (id TEXT PRIMARY KEY NOT NULL);
            CREATE TABLE sync_run (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                UNIQUE(id, session_id)
            );
            CREATE TABLE message (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                order_index INTEGER NOT NULL, direction TEXT NOT NULL,
                sender_raw TEXT NOT NULL, sender_correction TEXT, time_raw TEXT NOT NULL,
                time_ocr_confirmed INTEGER NOT NULL CHECK(time_ocr_confirmed IN (0, 1)),
                time_correction TEXT, time_resolved_at REAL, captured_at REAL NOT NULL, content_raw TEXT NOT NULL,
                kind TEXT NOT NULL, source_page INTEGER NOT NULL, block_indexes TEXT NOT NULL,
                dedupe_state TEXT NOT NULL, first_seen_at REAL NOT NULL, last_seen_at REAL NOT NULL,
                sender_confidence TEXT NOT NULL, sender_source TEXT NOT NULL, time_source TEXT NOT NULL,
                UNIQUE(id, session_id)
            );
            CREATE UNIQUE INDEX message_session_order ON message(session_id, order_index);
            CREATE TABLE observation (
                id TEXT PRIMARY KEY NOT NULL, message_id TEXT NOT NULL,
                session_id TEXT NOT NULL, sync_id TEXT NOT NULL,
                source_page INTEGER NOT NULL, block_indexes TEXT NOT NULL, captured_at REAL NOT NULL,
                FOREIGN KEY(message_id, session_id) REFERENCES message(id, session_id) ON DELETE CASCADE,
                FOREIGN KEY(sync_id, session_id) REFERENCES sync_run(id, session_id) ON DELETE CASCADE
            );
            """)
        // Version 1 is unreleased. Reject an earlier development schema without changing its rows.
        try store.execute("""
            SELECT id, session_id, order_index, direction, sender_raw, sender_correction, time_raw,
                time_ocr_confirmed, time_correction, time_resolved_at, captured_at, content_raw, kind,
                source_page, block_indexes, dedupe_state, first_seen_at, last_seen_at,
                sender_confidence, sender_source, time_source FROM message LIMIT 0;
            SELECT id FROM session LIMIT 0;
            SELECT id, session_id FROM sync_run LIMIT 0;
            SELECT id, message_id, session_id, sync_id, source_page, block_indexes, captured_at FROM observation LIMIT 0;
            """)
        try store.migrate(toVersion: 2, schema: """
            CREATE TABLE analysis (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                target_round_id TEXT NOT NULL, fingerprint TEXT NOT NULL,
                source_message_ids TEXT NOT NULL, source_fingerprints TEXT NOT NULL,
                model_id TEXT NOT NULL, result TEXT NOT NULL, created_at REAL NOT NULL,
                is_stale INTEGER NOT NULL CHECK(is_stale IN (0, 1))
            );
            CREATE INDEX analysis_session ON analysis(session_id, created_at);
            """)
        try store.migrate(toVersion: 3, schema: """
            UPDATE message SET kind = CASE kind
                WHEN 'text' THEN 'text_message'
                WHEN 'link' THEN 'link_card'
                WHEN 'unknownMedia' THEN 'unknown'
                ELSE kind END;
            UPDATE message SET content_raw = '' WHERE kind <> 'text_message';
            """)
        try store.migrate(toVersion: 4, schema: """
            CREATE TABLE media_sample (
                id TEXT PRIMARY KEY NOT NULL,
                kind TEXT NOT NULL,
                png_data BLOB NOT NULL,
                crop_x REAL NOT NULL, crop_y REAL NOT NULL,
                crop_width REAL NOT NULL, crop_height REAL NOT NULL,
                captured_at REAL NOT NULL, confirmed_at REAL NOT NULL,
                suggestion_model TEXT, suggestion_kind TEXT, suggestion_confidence REAL
            );
            """)
        try store.migrate(toVersion: 5, schema: """
            ALTER TABLE media_sample ADD COLUMN label_source TEXT NOT NULL DEFAULT 'humanConfirmed';
            """)
        try store.withConnection { database in
            let query = try Statement(database, """
                SELECT kind FROM message WHERE kind NOT IN (
                    'text_message', 'image', 'video', 'file', 'link_card',
                    'mini_program', 'sticker', 'voice', 'system_message',
                    'merged_chat_record', 'quoted_message', 'unknown'
                ) LIMIT 1
                """, [])
            guard try !query.next() else { throw ArchiveRepositoryError.invalidRow }
        }
    }

    func insertPage(_ page: [ArchivedMessage], sessionID: UUID, syncID: UUID) throws -> [UUID] {
        try insertSyncCandidates(page, archivedSeenAt: [:], sessionID: sessionID, syncID: syncID)
    }

    /// Final stitch candidates and confirmed archive observations commit together.
    func insertSyncCandidates(_ candidates: [ArchivedMessage], archivedSeenAt: [UUID: Date],
                              sessionID: UUID, syncID: UUID,
                              idempotentIfRunExists: Bool = false,
                              insertBeforeExisting: Bool = false) throws -> [UUID] {
        guard candidates.allSatisfy({ $0.sessionID == sessionID }) else { throw ArchiveRepositoryError.sessionMismatch }
        guard candidates.allSatisfy({ $0.kind.allowsTextBody || $0.contentRaw.isEmpty }) else {
            throw ArchiveRepositoryError.mediaContentForbidden
        }
        return try store.withConnection { database in
            try transaction(database) {
                try execute(database, "INSERT INTO session(id) VALUES (?) ON CONFLICT(id) DO NOTHING", [.text(sessionID.uuidString)])
                if idempotentIfRunExists {
                    let existing = try Statement(database, "SELECT session_id FROM sync_run WHERE id = ?", [.text(syncID.uuidString)])
                    if try existing.next() {
                        guard existing.text(0) == sessionID.uuidString else { throw ArchiveRepositoryError.sessionMismatch }
                        return []
                    }
                }
                try execute(database, "INSERT INTO sync_run(id, session_id) VALUES (?, ?) ON CONFLICT(id) DO NOTHING", [.text(syncID.uuidString), .text(sessionID.uuidString)])
                let sync = try Statement(database, "SELECT session_id FROM sync_run WHERE id = ?", [.text(syncID.uuidString)])
                guard try sync.next(), sync.text(0) == sessionID.uuidString else { throw ArchiveRepositoryError.sessionMismatch }
                let order = try Statement(database,
                    insertBeforeExisting
                        ? "SELECT COALESCE(MIN(order_index), 0) FROM message WHERE session_id = ?"
                        : "SELECT COALESCE(MAX(order_index) + 1, 0) FROM message WHERE session_id = ?",
                    [.text(sessionID.uuidString)])
                guard try order.next() else { throw ArchiveRepositoryError.invalidRow }
                let start = sqlite3_column_int64(order.pointer, 0)
                    - (insertBeforeExisting ? Int64(candidates.count) : 0)
                for (index, message) in candidates.enumerated() {
                    let blocks = String(decoding: try JSONEncoder().encode(message.sourceBlockIndexes), as: UTF8.self)
                    try execute(database, "INSERT INTO message VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", [
                        .text(message.id.uuidString), .text(sessionID.uuidString), .integer(start + Int64(index)),
                        .text(message.direction.rawValue), .text(message.senderRaw), .optionalText(message.senderCorrection),
                        .text(message.timeRaw), .integer(message.timeOCRConfirmed ? 1 : 0), .optionalText(message.timeCorrection),
                        .date(message.timeResolvedAt), .date(message.capturedAt), .text(message.contentRaw),
                        .text(message.kind.rawValue), .integer(Int64(message.sourcePage)), .text(blocks),
                        .text(message.dedupeState.rawValue), .date(message.firstSeenAt), .date(message.lastSeenAt),
                        .text(message.senderConfidence.rawValue), .text(message.senderSource.rawValue), .text(message.timeSource.rawValue)
                    ])
                    try execute(database, "INSERT INTO observation VALUES (?, ?, ?, ?, ?, ?, ?)", [
                        .text(UUID().uuidString), .text(message.id.uuidString), .text(sessionID.uuidString), .text(syncID.uuidString),
                        .integer(Int64(message.sourcePage)), .text(blocks), .date(message.capturedAt)
                    ])
                }
                for (id, seenAt) in archivedSeenAt {
                    try execute(database, "UPDATE message SET last_seen_at = MAX(last_seen_at, ?) WHERE id = ? AND session_id = ?", [
                        .date(seenAt), .text(id.uuidString), .text(sessionID.uuidString)
                    ])
                    guard sqlite3_changes(database) == 1 else { throw ArchiveRepositoryError.invalidRow }
                }
                return candidates.map(\.id)
            }
        }
    }

    func updateRecognizedMessage(id: UUID, sessionID: UUID, field: EditableMessageField,
                                 value: String) throws {
        let column: String
        switch field {
        case .sender: column = "sender_correction"
        case .time: column = "time_correction"
        case .content: column = "content_raw"
        }
        try store.withConnection { database in
            try transaction(database) {
                try execute(database,
                    "UPDATE message SET \(column) = ? WHERE id = ? AND session_id = ? AND kind = 'text_message'",
                    [.text(value), .text(id.uuidString), .text(sessionID.uuidString)])
                guard sqlite3_changes(database) == 1 else { throw ArchiveRepositoryError.invalidRow }
            }
        }
    }

    @discardableResult
    func replaceInferredSenderWithOCR(id: UUID, sessionID: UUID, value: String) throws -> Bool {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return try store.withConnection { database in
            try transaction(database) {
                try execute(database, """
                    UPDATE message SET sender_raw = ?, sender_confidence = 'confirmed', sender_source = 'ocr'
                    WHERE id = ? AND session_id = ? AND sender_source = 'session'
                      AND sender_correction IS NULL AND kind = 'text_message'
                    """, [.text(value), .text(id.uuidString), .text(sessionID.uuidString)])
                return sqlite3_changes(database) == 1
            }
        }
    }

    func messages(sessionID: UUID) throws -> [ArchivedMessage] {
        try read("SELECT * FROM message WHERE session_id = ? ORDER BY order_index", value: sessionID)
    }

    /// Reorder only verified message identities; their text, corrections, and observations remain intact.
    func reorderMessages(sessionID: UUID, orderedIDs: [UUID]) throws {
        try store.withConnection { database in
            try transaction(database) {
                let query = try Statement(database,
                    "SELECT id, order_index FROM message WHERE session_id = ? ORDER BY order_index",
                    [.text(sessionID.uuidString)])
                var current: [(UUID, Int64)] = []
                while try query.next() {
                    guard let id = UUID(uuidString: query.text(0)) else { throw ArchiveRepositoryError.invalidRow }
                    current.append((id, sqlite3_column_int64(query.pointer, 1)))
                }
                guard orderedIDs.count == current.count,
                      Set(orderedIDs).count == orderedIDs.count,
                      Set(orderedIDs) == Set(current.map(\.0)) else { throw ArchiveRepositoryError.invalidRow }
                guard current.map(\.0) != orderedIDs else { return }
                let temporaryStart = (current.map(\.1).min() ?? 0) - Int64(current.count) - 1
                for (offset, row) in current.enumerated() {
                    try execute(database, "UPDATE message SET order_index = ? WHERE id = ? AND session_id = ?", [
                        .integer(temporaryStart + Int64(offset)), .text(row.0.uuidString), .text(sessionID.uuidString)
                    ])
                }
                for (index, id) in orderedIDs.enumerated() {
                    try execute(database, "UPDATE message SET order_index = ? WHERE id = ? AND session_id = ?", [
                        .integer(Int64(index)), .text(id.uuidString), .text(sessionID.uuidString)
                    ])
                }
            }
        }
    }

    func hasSyncRun(id: UUID, sessionID: UUID) throws -> Bool {
        try store.withConnection { database in
            let query = try Statement(database,
                "SELECT 1 FROM sync_run WHERE id = ? AND session_id = ? LIMIT 1",
                [.text(id.uuidString), .text(sessionID.uuidString)])
            return try query.next()
        }
    }

    func messageIDsForSyncRun(id: UUID, sessionID: UUID) throws -> [UUID] {
        try store.withConnection { database in
            let query = try Statement(database,
                "SELECT message_id FROM observation WHERE sync_id = ? AND session_id = ? ORDER BY rowid",
                [.text(id.uuidString), .text(sessionID.uuidString)])
            var ids: [UUID] = []
            while try query.next() {
                guard let value = UUID(uuidString: query.text(0)) else { throw ArchiveRepositoryError.invalidRow }
                ids.append(value)
            }
            return ids
        }
    }

    func saveMediaSample(_ sample: ConfirmedMediaSample) throws {
        let bounds = sample.cropBounds
        guard sample.source == .humanConfirmed || sample.source == .gptTeacher, !sample.pngData.isEmpty,
              sample.pngData.count <= 8 * 1024 * 1024,
              [bounds.minX, bounds.minY, bounds.width, bounds.height, bounds.maxX, bounds.maxY].allSatisfy(\.isFinite),
              bounds.minX >= 0, bounds.minY >= 0, bounds.width > 0, bounds.height > 0,
              bounds.maxX <= 1, bounds.maxY <= 1,
              sample.capturedAt.timeIntervalSince1970.isFinite, sample.confirmedAt.timeIntervalSince1970.isFinite,
              (sample.source == .humanConfirmed
                ? sample.suggestionModel == nil && sample.suggestionKind == nil && sample.suggestionConfidence == nil
                : sample.suggestionModel?.isEmpty == false && sample.suggestionKind == sample.kind
                    && sample.suggestionConfidence == nil) else {
            throw ArchiveRepositoryError.invalidMediaSample
        }
        try store.withConnection { database in
            try transaction(database) {
                try execute(database, """
                    INSERT INTO media_sample (id, kind, png_data, crop_x, crop_y, crop_width, crop_height,
                        captured_at, confirmed_at, suggestion_model, suggestion_kind, suggestion_confidence, label_source)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?)
                    """, [
                        .text(sample.id.uuidString), .text(sample.kind.rawValue), .blob(sample.pngData),
                        .real(Double(bounds.minX)), .real(Double(bounds.minY)),
                        .real(Double(bounds.width)), .real(Double(bounds.height)),
                        .date(sample.capturedAt), .date(sample.confirmedAt),
                        .optionalText(sample.suggestionModel), .optionalText(sample.suggestionKind?.rawValue),
                        .text(sample.source.rawValue)
                    ])
            }
        }
    }

    func mediaSample(id: UUID) throws -> ConfirmedMediaSample? {
        try store.withConnection { database in
            let query = try Statement(database, "SELECT * FROM media_sample WHERE id = ?", [.text(id.uuidString)])
            guard try query.next() else { return nil }
            let suggestionKindValue = query.optionalText(10)
            let suggestionKind = suggestionKindValue.flatMap(MessageKind.init(rawValue:))
            guard let sampleID = UUID(uuidString: query.text(0)),
                  let kind = MessageKind(rawValue: query.text(1)),
                  let capturedAt = query.date(7), let confirmedAt = query.date(8),
                  suggestionKindValue == nil || suggestionKind != nil,
                  let source = ClassificationSource(rawValue: query.text(12)) else {
                throw ArchiveRepositoryError.invalidRow
            }
            return ConfirmedMediaSample(id: sampleID, kind: kind, pngData: query.blob(2),
                cropBounds: CGRect(x: query.real(3), y: query.real(4), width: query.real(5), height: query.real(6)),
                capturedAt: capturedAt, confirmedAt: confirmedAt, source: source,
                suggestionModel: query.optionalText(9), suggestionKind: suggestionKind,
                suggestionConfidence: query.optionalReal(11).map(Float.init))
        }
    }

    func confirmMediaSample(id: UUID, kind: MessageKind) throws {
        try store.withConnection { database in
            try transaction(database) {
                try execute(database, "UPDATE media_sample SET kind = ?, label_source = 'humanConfirmed', confirmed_at = ? WHERE id = ? AND label_source = 'gptTeacher'",
                    [.text(kind.rawValue), .date(Date()), .text(id.uuidString)])
                guard sqlite3_changes(database) == 1 else { throw ArchiveRepositoryError.invalidMediaSample }
            }
        }
    }

    func mediaSamples() throws -> [ConfirmedMediaSample] {
        try store.withConnection { database in
            let query = try Statement(database, "SELECT * FROM media_sample ORDER BY rowid", [])
            var samples: [ConfirmedMediaSample] = []
            while try query.next() {
                let suggestionKindValue = query.optionalText(10)
                let suggestionKind = suggestionKindValue.flatMap(MessageKind.init(rawValue:))
                guard let id = UUID(uuidString: query.text(0)),
                      let kind = MessageKind(rawValue: query.text(1)),
                      let capturedAt = query.date(7), let confirmedAt = query.date(8),
                      suggestionKindValue == nil || suggestionKind != nil,
                      let labelSource = ClassificationSource(rawValue: query.text(12)) else {
                    throw ArchiveRepositoryError.invalidRow
                }
                samples.append(ConfirmedMediaSample(id: id, kind: kind, pngData: query.blob(2),
                    cropBounds: CGRect(x: query.real(3), y: query.real(4), width: query.real(5), height: query.real(6)),
                    capturedAt: capturedAt, confirmedAt: confirmedAt, source: labelSource,
                    suggestionModel: query.optionalText(9), suggestionKind: suggestionKind,
                    suggestionConfidence: query.optionalReal(11).map(Float.init)))
            }
            return samples
        }
    }

    func mediaSampleSummaries() throws -> [MediaSampleSummary] {
        try store.withConnection { database in
            let query = try Statement(database,
                "SELECT id, kind, confirmed_at, label_source, suggestion_kind FROM media_sample ORDER BY rowid", [])
            var summaries: [MediaSampleSummary] = []
            while try query.next() {
                guard let id = UUID(uuidString: query.text(0)),
                      let kind = MessageKind(rawValue: query.text(1)),
                      let confirmedAt = query.date(2),
                      let source = ClassificationSource(rawValue: query.text(3)) else { throw ArchiveRepositoryError.invalidRow }
                let suggestionRaw = query.optionalText(4)
                let suggestion = suggestionRaw.flatMap(MessageKind.init(rawValue:))
                guard suggestionRaw == nil || suggestion != nil else { throw ArchiveRepositoryError.invalidRow }
                summaries.append(MediaSampleSummary(id: id, kind: kind, confirmedAt: confirmedAt,
                    labelSource: source, modelPrediction: suggestion))
            }
            return summaries
        }
    }

    // Metadata first; benchmark callers decrypt only the current crop, never the whole collection.
    func mediaSampleIDs() throws -> [UUID] {
        try store.withConnection { database in
            let query = try Statement(database, "SELECT id FROM media_sample ORDER BY rowid", [])
            var ids: [UUID] = []
            while try query.next() {
                guard let id = UUID(uuidString: query.text(0)) else { throw ArchiveRepositoryError.invalidRow }
                ids.append(id)
            }
            return ids
        }
    }

    func mediaSampleCrop(id: UUID) throws -> (kind: MessageKind, png: Data) {
        try store.withConnection { database in
            let query = try Statement(database, "SELECT kind, png_data FROM media_sample WHERE id = ?", [.text(id.uuidString)])
            guard try query.next(), let kind = MessageKind(rawValue: query.text(0)),
                  kind.rawValue == query.text(0) else { throw ArchiveRepositoryError.invalidRow }
            return (kind, query.blob(1))
        }
    }

    func recordMediaSampleSuggestion(id: UUID, model: String, kind: MessageKind,
                                     confidence: Float?, source: ClassificationSource) throws {
        guard source == .offlineVLM, !model.isEmpty,
              confidence.map({ $0.isFinite && (0...1).contains($0) }) ?? true else {
            throw ArchiveRepositoryError.invalidMediaSuggestion
        }
        try store.withConnection { database in
            try execute(database, """
                UPDATE media_sample SET suggestion_model = ?, suggestion_kind = ?, suggestion_confidence = ? WHERE id = ?
                """, [.text(model), .text(kind.rawValue), .optionalReal(confidence.map(Double.init)), .text(id.uuidString)])
            guard sqlite3_changes(database) == 1 else { throw ArchiveRepositoryError.invalidRow }
        }
    }

    func deleteMediaSample(_ id: UUID) throws {
        try store.withConnection { database in
            try execute(database, "DELETE FROM media_sample WHERE id = ?", [.text(id.uuidString)])
        }
    }

    func deleteAllMediaSamples() throws {
        try store.withConnection { database in
            try transaction(database) {
                try execute(database, "DELETE FROM media_sample")
            }
            try execute(database, "VACUUM")
        }
    }

    func saveAnalysis(_ result: AIResult) throws {
        try store.withConnection { database in
            try transaction(database) {
                let archived = try read(database, "SELECT * FROM message WHERE session_id = ? ORDER BY order_index", value: result.sessionID)
                let ids = Set(result.sourceMessageIDs)
                let sources = archived.filter { ids.contains($0.id) }
                let rounds = SpeakingRoundBuilder.build(archived)
                guard !sources.isEmpty, sources.map(\.id) == result.sourceMessageIDs,
                      let target = rounds.first(where: { $0.id == result.targetRoundID }),
                      ids.isSuperset(of: target.messageIDs), !result.modelID.isEmpty, !result.result.isEmpty else {
                    throw ArchiveRepositoryError.invalidRow
                }
                let sourceIDs = String(decoding: try JSONEncoder().encode(result.sourceMessageIDs), as: UTF8.self)
                let fingerprints = String(decoding: try JSONEncoder().encode(result.sourceFingerprints), as: UTF8.self)
                let stale = result.isStale || target.fingerprint != result.fingerprint
                    || sourceFingerprints(rounds, messageIDs: ids) != result.sourceFingerprints
                try execute(database, "INSERT INTO analysis VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", [
                    .text(result.id.uuidString), .text(result.sessionID.uuidString), .text(result.targetRoundID.uuidString),
                    .text(result.fingerprint), .text(sourceIDs), .text(fingerprints),
                    .text(result.modelID), .text(result.result), .date(result.createdAt),
                    .integer(stale ? 1 : 0)
                ])
            }
        }
    }

    func analyses(sessionID: UUID) throws -> [AIResult] {
        try store.withConnection { database in
            try transaction(database) {
                let archived = try read(database, "SELECT * FROM message WHERE session_id = ? ORDER BY order_index", value: sessionID)
                let rounds = SpeakingRoundBuilder.build(archived)
                let query = try Statement(database, "SELECT * FROM analysis WHERE session_id = ? ORDER BY created_at, rowid", [.text(sessionID.uuidString)])
                var results: [AIResult] = []
                while try query.next() {
                    guard let id = UUID(uuidString: query.text(0)), let targetID = UUID(uuidString: query.text(2)),
                          let createdAt = query.date(8) else { throw ArchiveRepositoryError.invalidRow }
                    let sourceIDs = try JSONDecoder().decode([UUID].self, from: Data(query.text(4).utf8))
                    let fingerprints = try JSONDecoder().decode([UUID: String].self, from: Data(query.text(5).utf8))
                    let ids = Set(sourceIDs)
                    let sources = archived.filter { ids.contains($0.id) }
                    let stale = sqlite3_column_int(query.pointer, 9) == 1
                        || sources.map(\.id) != sourceIDs || sourceFingerprints(rounds, messageIDs: ids) != fingerprints
                        || rounds.first(where: { $0.id == targetID })?.fingerprint != query.text(3)
                    results.append(AIResult(id: id, sessionID: sessionID, targetRoundID: targetID,
                        fingerprint: query.text(3), sourceMessageIDs: sourceIDs, sourceFingerprints: fingerprints, modelID: query.text(6),
                        result: query.text(7), createdAt: createdAt, isStale: stale))
                }
                for result in results where result.isStale {
                    try execute(database, "UPDATE analysis SET is_stale = 1 WHERE id = ? AND is_stale = 0", [.text(result.id.uuidString)])
                }
                return results
            }
        }
    }

    private func sourceFingerprints(_ rounds: [SpeakingRound], messageIDs: Set<UUID>) -> [UUID: String] {
        Dictionary(uniqueKeysWithValues: rounds.filter { !messageIDs.isDisjoint(with: $0.messageIDs) }.map { ($0.id, $0.fingerprint) })
    }

    func message(id: UUID) throws -> ArchivedMessage? {
        try read("SELECT * FROM message WHERE id = ?", value: id).first
    }

    func deleteSession(_ sessionID: UUID) throws {
        try store.withConnection { database in
            try execute(database, "DELETE FROM session WHERE id = ?", [.text(sessionID.uuidString)])
        }
    }

    private func read(_ sql: String, value: UUID) throws -> [ArchivedMessage] {
        try store.withConnection { database in
            try read(database, sql, value: value)
        }
    }

    private func read(_ database: OpaquePointer, _ sql: String, value: UUID) throws -> [ArchivedMessage] {
            let query = try Statement(database, sql, [.text(value.uuidString)])
            var messages: [ArchivedMessage] = []
            while try query.next() {
                guard let id = UUID(uuidString: query.text(0)), let session = UUID(uuidString: query.text(1)),
                      let direction = MessageDirection(rawValue: query.text(3)),
                      let kind = MessageKind(rawValue: query.text(12)),
                      let dedupe = MessageDedupeState(rawValue: query.text(15)),
                      let senderConfidence = MessageFieldConfidence(rawValue: query.text(18)),
                      let senderSource = MessageFieldSource(rawValue: query.text(19)),
                      let timeSource = MessageFieldSource(rawValue: query.text(20)) else { throw ArchiveRepositoryError.invalidRow }
                messages.append(ArchivedMessage(id: id, sessionID: session, direction: direction,
                    senderRaw: query.text(4), senderCorrection: query.optionalText(5), timeRaw: query.text(6),
                    timeOCRConfirmed: sqlite3_column_int(query.pointer, 7) == 1, timeCorrection: query.optionalText(8),
                    timeResolvedAt: query.date(9), capturedAt: Date(timeIntervalSince1970: sqlite3_column_double(query.pointer, 10)),
                    contentRaw: query.text(11), kind: kind, sourcePage: Int(sqlite3_column_int64(query.pointer, 13)),
                    sourceBlockIndexes: try JSONDecoder().decode([Int].self, from: Data(query.text(14).utf8)),
                    dedupeState: dedupe, firstSeenAt: Date(timeIntervalSince1970: sqlite3_column_double(query.pointer, 16)),
                    lastSeenAt: Date(timeIntervalSince1970: sqlite3_column_double(query.pointer, 17)),
                    senderConfidence: senderConfidence, senderSource: senderSource, timeSource: timeSource))
            }
            return messages
    }

    private func transaction<T>(_ database: OpaquePointer, _ body: () throws -> T) throws -> T {
        try execute(database, "BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute(database, "COMMIT")
            return result
        } catch {
            try? execute(database, "ROLLBACK")
            throw error
        }
    }

    private func execute(_ database: OpaquePointer, _ sql: String, _ values: [Value] = []) throws {
        let statement = try Statement(database, sql, values)
        while try statement.next() {}
    }

    private enum Value {
        case text(String), optionalText(String?), integer(Int64), date(Date?), real(Double), optionalReal(Double?), blob(Data)
    }

    private final class Statement {
        let pointer: OpaquePointer

        init(_ database: OpaquePointer, _ sql: String, _ values: [Value]) throws {
            pointer = try Self.prepare(database, sql, values)
        }

        private static func prepare(_ database: OpaquePointer, _ sql: String, _ values: [Value]) throws -> OpaquePointer {
            var prepared: OpaquePointer?
            let result = sqlite3_prepare_v2(database, sql, -1, &prepared, nil)
            guard result == SQLITE_OK, let prepared else {
                sqlite3_finalize(prepared)
                throw ArchiveStoreError.database(result)
            }
            let pointer = prepared
            do {
                for (offset, value) in values.enumerated() {
                    let index = Int32(offset + 1)
                    let result: Int32
                    switch value {
                    case .text(let text), .optionalText(.some(let text)):
                        // Explicit UTF-8 byte length also preserves embedded NULs.
                        result = text.withCString { sqlite3_bind_text(pointer, index, $0, Int32(text.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
                    case .optionalText(.none), .date(.none): result = sqlite3_bind_null(pointer, index)
                    case .integer(let number): result = sqlite3_bind_int64(pointer, index, number)
                    case .date(.some(let date)): result = sqlite3_bind_double(pointer, index, date.timeIntervalSince1970)
                    case .real(let number), .optionalReal(.some(let number)):
                        result = sqlite3_bind_double(pointer, index, number)
                    case .optionalReal(.none): result = sqlite3_bind_null(pointer, index)
                    case .blob(let data):
                        result = data.withUnsafeBytes { sqlite3_bind_blob(pointer, index, $0.baseAddress, Int32($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
                    }
                    guard result == SQLITE_OK else { throw ArchiveStoreError.database(result) }
                }
                return pointer
            } catch {
                sqlite3_finalize(pointer)
                throw error
            }
        }

        deinit { sqlite3_finalize(pointer) }

        func next() throws -> Bool {
            let result = sqlite3_step(pointer)
            guard result == SQLITE_ROW || result == SQLITE_DONE else { throw ArchiveStoreError.database(result) }
            return result == SQLITE_ROW
        }

        func text(_ column: Int32) -> String {
            guard let bytes = sqlite3_column_text(pointer, column) else { return "" }
            return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(pointer, column))), as: UTF8.self)
        }

        func optionalText(_ column: Int32) -> String? {
            sqlite3_column_type(pointer, column) == SQLITE_NULL ? nil : text(column)
        }

        func date(_ column: Int32) -> Date? {
            sqlite3_column_type(pointer, column) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(pointer, column))
        }

        func real(_ column: Int32) -> Double { sqlite3_column_double(pointer, column) }

        func optionalReal(_ column: Int32) -> Double? {
            sqlite3_column_type(pointer, column) == SQLITE_NULL ? nil : real(column)
        }

        func blob(_ column: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(pointer, column) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(pointer, column)))
        }
    }
}
