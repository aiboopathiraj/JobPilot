import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite-backed store using the system `libsqlite3` (no third-party packages).
///
/// The actor serializes all access to the connection. Every write that touches
/// both messages and tool calls runs inside one transaction.
actor SQLiteConversationStore: ConversationStore {
    private var db: OpaquePointer?

    init(url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let openResult = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard openResult == SQLITE_OK, let opened = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open \(url.path)"
            if let handle = handle { sqlite3_close(handle) }
            throw ConversationStoreError.database(message)
        }

        do {
            try Self.configureAndMigrate(db: opened)
        } catch {
            sqlite3_close(opened)
            throw error
        }
        self.db = opened
    }

    deinit {
        if let db = db {
            sqlite3_close(db)
        }
    }

    // MARK: - ConversationStore

    func fetchAllConversations() async throws -> [Conversation] {
        let database = try databaseHandle()
        let statement = try Self.prepare(
            database,
            "SELECT id, title, manually_titled, created_at, updated_at FROM conversations ORDER BY updated_at DESC, created_at DESC;"
        )
        defer { sqlite3_finalize(statement) }

        var result: [Conversation] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW {
                guard let id = UUID(uuidString: Self.columnText(statement, 0)) else { continue }
                let conversation = Conversation(
                    id: id,
                    title: Self.columnText(statement, 1),
                    isManuallyTitled: sqlite3_column_int(statement, 2) != 0,
                    createdAt: Self.parseDate(Self.columnText(statement, 3)),
                    updatedAt: Self.parseDate(Self.columnText(statement, 4))
                )
                result.append(conversation)
            } else if step == SQLITE_DONE {
                break
            } else {
                throw ConversationStoreError.database(Self.lastError(database))
            }
        }
        return result
    }

    func upsert(_ conversation: Conversation) async throws {
        let database = try databaseHandle()
        let statement = try Self.prepare(
            database,
            """
            INSERT INTO conversations (id, title, manually_titled, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                manually_titled = excluded.manually_titled,
                updated_at = excluded.updated_at;
            """
        )
        defer { sqlite3_finalize(statement) }

        Self.bind(statement, 1, conversation.id.uuidString)
        Self.bind(statement, 2, conversation.title)
        sqlite3_bind_int(statement, 3, conversation.isManuallyTitled ? 1 : 0)
        Self.bind(statement, 4, Self.formatDate(conversation.createdAt))
        Self.bind(statement, 5, Self.formatDate(conversation.updatedAt))
        try Self.stepDone(database, statement)
    }

    func deleteConversation(id: UUID) async throws {
        let database = try databaseHandle()
        let statement = try Self.prepare(database, "DELETE FROM conversations WHERE id = ?;")
        defer { sqlite3_finalize(statement) }
        Self.bind(statement, 1, id.uuidString)
        try Self.stepDone(database, statement)
    }

    func fetchMessages(conversationID: UUID) async throws -> [ChatMessage] {
        let database = try databaseHandle()
        let statement = try Self.prepare(
            database,
            """
            SELECT id, conversation_id, role, text, status, error_message, sequence, created_at
            FROM messages
            WHERE conversation_id = ?
            ORDER BY sequence ASC, created_at ASC;
            """
        )
        defer { sqlite3_finalize(statement) }
        Self.bind(statement, 1, conversationID.uuidString)

        var rows: [(message: ChatMessage, id: UUID)] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW {
                guard let id = UUID(uuidString: Self.columnText(statement, 0)),
                      let storedConversationID = UUID(uuidString: Self.columnText(statement, 1)) else {
                    continue
                }
                let role = MessageRole(rawValue: Self.columnText(statement, 2)) ?? .assistant
                let status = MessageStatus(rawValue: Self.columnText(statement, 4)) ?? .complete
                let message = ChatMessage(
                    id: id,
                    conversationID: storedConversationID,
                    role: role,
                    text: Self.columnText(statement, 3),
                    status: status,
                    errorMessage: Self.columnOptionalText(statement, 5),
                    toolCalls: [],
                    createdAt: Self.parseDate(Self.columnText(statement, 7)),
                    sequence: Int(sqlite3_column_int(statement, 6))
                )
                rows.append((message, id))
            } else if step == SQLITE_DONE {
                break
            } else {
                throw ConversationStoreError.database(Self.lastError(database))
            }
        }

        var result: [ChatMessage] = []
        for row in rows {
            var message = row.message
            message.toolCalls = try fetchToolCalls(database: database, messageID: row.id)
            result.append(message)
        }
        return result
    }

    func upsert(_ message: ChatMessage) async throws {
        let database = try databaseHandle()
        try Self.inTransaction(database) {
            let statement = try Self.prepare(
                database,
                """
                INSERT INTO messages (id, conversation_id, role, text, status, error_message, sequence, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    text = excluded.text,
                    status = excluded.status,
                    error_message = excluded.error_message,
                    sequence = excluded.sequence;
                """
            )
            defer { sqlite3_finalize(statement) }
            Self.bind(statement, 1, message.id.uuidString)
            Self.bind(statement, 2, message.conversationID.uuidString)
            Self.bind(statement, 3, message.role.rawValue)
            Self.bind(statement, 4, message.text)
            Self.bind(statement, 5, message.status.rawValue)
            Self.bind(statement, 6, message.errorMessage)
            sqlite3_bind_int(statement, 7, Int32(message.sequence))
            Self.bind(statement, 8, Self.formatDate(message.createdAt))
            try Self.stepDone(database, statement)

            let deleteStatement = try Self.prepare(database, "DELETE FROM tool_calls WHERE message_id = ?;")
            defer { sqlite3_finalize(deleteStatement) }
            Self.bind(deleteStatement, 1, message.id.uuidString)
            try Self.stepDone(database, deleteStatement)

            for toolCall in message.toolCalls {
                let toolStatement = try Self.prepare(
                    database,
                    """
                    INSERT INTO tool_calls (id, message_id, tool_name, arguments_json, summary, risk, status, result_summary, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """
                )
                defer { sqlite3_finalize(toolStatement) }
                Self.bind(toolStatement, 1, toolCall.id.uuidString)
                Self.bind(toolStatement, 2, message.id.uuidString)
                Self.bind(toolStatement, 3, toolCall.toolName)
                Self.bind(toolStatement, 4, toolCall.argumentsJSON)
                Self.bind(toolStatement, 5, toolCall.summary)
                Self.bind(toolStatement, 6, toolCall.risk.rawValue)
                Self.bind(toolStatement, 7, toolCall.status.rawValue)
                Self.bind(toolStatement, 8, toolCall.resultSummary)
                Self.bind(toolStatement, 9, Self.formatDate(message.createdAt))
                try Self.stepDone(database, toolStatement)
            }
        }
    }

    func markStreamingMessagesInterrupted() async throws {
        let database = try databaseHandle()
        try Self.inTransaction(database) {
            let messages = try Self.prepare(
                database,
                "UPDATE messages SET status = 'interrupted' WHERE status IN ('sending', 'streaming');"
            )
            defer { sqlite3_finalize(messages) }
            try Self.stepDone(database, messages)

            let tools = try Self.prepare(
                database,
                """
                UPDATE tool_calls
                SET status = 'failed', result_summary = 'Interrupted before this tool finished.'
                WHERE status IN ('pendingApproval', 'approved', 'running');
                """
            )
            defer { sqlite3_finalize(tools) }
            try Self.stepDone(database, tools)
        }
    }

    // MARK: - Queries

    private func databaseHandle() throws -> OpaquePointer {
        guard let db = db else {
            throw ConversationStoreError.database("Connection is closed.")
        }
        return db
    }

    private func fetchToolCalls(database: OpaquePointer, messageID: UUID) throws -> [ToolCall] {
        let statement = try Self.prepare(
            database,
            """
            SELECT id, tool_name, arguments_json, risk, status, result_summary, summary
            FROM tool_calls
            WHERE message_id = ?
            ORDER BY rowid ASC;
            """
        )
        defer { sqlite3_finalize(statement) }
        Self.bind(statement, 1, messageID.uuidString)

        var result: [ToolCall] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW {
                guard let id = UUID(uuidString: Self.columnText(statement, 0)) else { continue }
                let risk = ToolRisk(rawValue: Self.columnText(statement, 3)) ?? .medium
                let status = ToolCallStatus(rawValue: Self.columnText(statement, 4)) ?? .failed
                result.append(
                    ToolCall(
                        id: id,
                        toolName: Self.columnText(statement, 1),
                        argumentsJSON: Self.columnText(statement, 2),
                        summary: Self.columnText(statement, 6),
                        risk: risk,
                        status: status,
                        resultSummary: Self.columnOptionalText(statement, 5)
                    )
                )
            } else if step == SQLITE_DONE {
                break
            } else {
                throw ConversationStoreError.database(Self.lastError(database))
            }
        }
        return result
    }

    // MARK: - Schema and migration

    private static func configureAndMigrate(db: OpaquePointer) throws {
        try exec(db, "PRAGMA foreign_keys = ON;")
        let version = try scalarInt(db, sql: "PRAGMA user_version;")
        if version < 1 {
            try inTransaction(db) {
                try exec(db, schemaV1)
                try exec(db, "PRAGMA user_version = 1;")
            }
        }
    }

    private static let schemaV1 = """
    CREATE TABLE IF NOT EXISTS conversations (
        id              TEXT PRIMARY KEY NOT NULL,
        title           TEXT NOT NULL,
        manually_titled INTEGER NOT NULL DEFAULT 0,
        created_at      TEXT NOT NULL,
        updated_at      TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS messages (
        id              TEXT PRIMARY KEY NOT NULL,
        conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
        role            TEXT NOT NULL CHECK (role IN ('user', 'assistant', 'system')),
        text            TEXT NOT NULL,
        status          TEXT NOT NULL,
        error_message   TEXT,
        sequence        INTEGER NOT NULL,
        created_at      TEXT NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_messages_conversation_sequence
        ON messages(conversation_id, sequence);

    CREATE TABLE IF NOT EXISTS tool_calls (
        id             TEXT PRIMARY KEY NOT NULL,
        message_id     TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        tool_name      TEXT NOT NULL,
        arguments_json TEXT NOT NULL,
        summary        TEXT NOT NULL DEFAULT '',
        risk           TEXT NOT NULL,
        status         TEXT NOT NULL,
        result_summary TEXT,
        created_at     TEXT NOT NULL
    );
    """

    // MARK: - SQLite helpers

    private static func inTransaction(_ db: OpaquePointer, _ body: () throws -> Void) throws {
        try exec(db, "BEGIN IMMEDIATE TRANSACTION;")
        do {
            try body()
            try exec(db, "COMMIT;")
        } catch {
            _ = try? exec(db, "ROLLBACK;")
            throw error
        }
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        if result != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? lastError(db)
            if let errorMessage = errorMessage {
                sqlite3_free(errorMessage)
            }
            throw ConversationStoreError.database(message)
        }
    }

    private static func scalarInt(_ db: OpaquePointer, sql: String) throws -> Int {
        let statement = try prepare(db, sql)
        defer { sqlite3_finalize(statement) }
        let step = sqlite3_step(statement)
        guard step == SQLITE_ROW || step == SQLITE_DONE else {
            throw ConversationStoreError.database(lastError(db))
        }
        return Int(sqlite3_column_int(statement, 0))
    }

    private static func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let prepared = statement else {
            throw ConversationStoreError.database(lastError(db))
        }
        return prepared
    }

    private static func stepDone(_ db: OpaquePointer, _ statement: OpaquePointer) throws {
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE else {
            throw ConversationStoreError.database(lastError(db))
        }
    }

    private static func bind(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value = value {
            value.withCString { pointer in
                _ = sqlite3_bind_text(statement, index, pointer, -1, sqliteTransient)
            }
        } else {
            _ = sqlite3_bind_null(statement, index)
        }
    }

    private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: pointer)
    }

    private static func columnOptionalText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: pointer)
    }

    private static func lastError(_ db: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(db))
    }

    // MARK: - Dates

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoFallbackFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func formatDate(_ date: Date) -> String {
        isoFormatter.string(from: date)
    }

    private static func parseDate(_ string: String) -> Date {
        isoFormatter.date(from: string) ?? isoFallbackFormatter.date(from: string) ?? Date(timeIntervalSince1970: 0)
    }
}
