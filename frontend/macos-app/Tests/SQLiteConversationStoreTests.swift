import Foundation
import SQLite3

private func makeDatabaseURL() -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("jobpilot-sqlite-tests-\(UUID().uuidString)", isDirectory: true)
    return directory.appendingPathComponent("JobPilot.sqlite")
}

private func rowCount(databasePath: String, table: String) -> Int32 {
    var db: OpaquePointer?
    guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = db else {
        return -1
    }
    defer { sqlite3_close(db) }

    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM \(table);", -1, &statement, nil) == SQLITE_OK,
          let statement = statement else {
        return -1
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { return -1 }
    return sqlite3_column_int(statement, 0)
}

private func schemaVersion(databasePath: String) -> Int32 {
    var db: OpaquePointer?
    guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = db else {
        return -1
    }
    defer { sqlite3_close(db) }

    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &statement, nil) == SQLITE_OK,
          let statement = statement else {
        return -1
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { return -1 }
    return sqlite3_column_int(statement, 0)
}

@MainActor
func runSQLiteConversationStoreTests(_ runner: TestRunner) async {
    await runner.run("creates schema at version 1 and stores conversations in updated order") {
        let url = makeDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = try SQLiteConversationStore(url: url)
        runner.expectEqual(schemaVersion(databasePath: url.path), 1)

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let first = Conversation(
            id: UUID(),
            title: "First role",
            isManuallyTitled: false,
            createdAt: base,
            updatedAt: base.addingTimeInterval(100)
        )
        let second = Conversation(
            id: UUID(),
            title: "Second role",
            isManuallyTitled: true,
            createdAt: base.addingTimeInterval(10),
            updatedAt: base.addingTimeInterval(200)
        )

        try await store.upsert(first)
        try await store.upsert(second)

        var all = try await store.fetchAllConversations()
        runner.expectEqual(all.map(\.id), [second.id, first.id])

        var updatedFirst = first
        updatedFirst.title = "Renamed first"
        updatedFirst.isManuallyTitled = true
        updatedFirst.updatedAt = base.addingTimeInterval(300)
        try await store.upsert(updatedFirst)

        all = try await store.fetchAllConversations()
        runner.expectEqual(all.map(\.id), [first.id, second.id])
        runner.expectEqual(all[0].title, "Renamed first")
        runner.expectEqual(all[0].isManuallyTitled, true)
        runner.expectEqual(all[1].isManuallyTitled, true)
        runner.expectEqual(all.count, 2)
        runner.expectClose(all[0].createdAt, base)
        runner.expectClose(all[0].updatedAt, base.addingTimeInterval(300))

        // A fresh store on the same file proves the data really hit disk.
        let reopened = try SQLiteConversationStore(url: url)
        let reloaded = try await reopened.fetchAllConversations()
        runner.expectEqual(reloaded.map(\.title), ["Renamed first", "Second role"])
        runner.expectEqual(reloaded.map(\.id), [first.id, second.id])
    }

    await runner.run("stores messages with ordered tool calls and replaces them on re-upsert") {
        let url = makeDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = try SQLiteConversationStore(url: url)
        let conversation = Conversation(id: UUID(), title: "Applications", createdAt: Date(), updatedAt: Date())
        try await store.upsert(conversation)

        let base = Date(timeIntervalSince1970: 1_700_100_000)
        let firstTool = ToolCall(
            id: UUID(),
            toolName: "filesystem.write",
            argumentsJSON: "{\"path\":\"~/Documents/JobPilot-demo.txt\",\"content\":\"Hello from JobPilot\"}",
            summary: "Create a demo file",
            risk: .high,
            status: .pendingApproval,
            resultSummary: nil
        )
        let secondTool = ToolCall(
            id: UUID(),
            toolName: "filesystem.read",
            argumentsJSON: "{\"path\":\"~/Documents/resume.txt\"}",
            summary: "Read the resume",
            risk: .low,
            status: .succeeded,
            resultSummary: "Simulated only."
        )

        // Insert out of sequence order to prove ORDER BY sequence wins.
        let assistant = ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            role: .assistant,
            text: "I can save a short demo note.",
            status: .streaming,
            errorMessage: nil,
            toolCalls: [firstTool, secondTool],
            createdAt: base.addingTimeInterval(1),
            sequence: 3
        )
        let user = ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            role: .user,
            text: "/tool write a demo file",
            status: .complete,
            createdAt: base,
            sequence: 2
        )
        let failed = ChatMessage(
            id: UUID(),
            conversationID: conversation.id,
            role: .assistant,
            text: "Partial reply",
            status: .failed,
            errorMessage: "Simulated failure",
            createdAt: base.addingTimeInterval(2),
            sequence: 4
        )

        try await store.upsert(assistant)
        try await store.upsert(user)
        try await store.upsert(failed)

        var messages = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(messages.map(\.id), [user.id, assistant.id, failed.id])
        runner.expectEqual(messages[1].role, .assistant)
        runner.expectEqual(messages[1].text, "I can save a short demo note.")
        runner.expectEqual(messages[1].status, .streaming)
        runner.expectEqual(messages[1].toolCalls, [firstTool, secondTool])
        runner.expectNil(messages[1].errorMessage)
        runner.expectClose(messages[1].createdAt, base.addingTimeInterval(1))
        runner.expectEqual(messages[2].status, .failed)
        runner.expectEqual(messages[2].errorMessage, "Simulated failure")
        runner.expectEqual(messages[2].text, "Partial reply")

        // Re-upsert the assistant message as finished with one resolved tool.
        var resolvedAssistant = assistant
        resolvedAssistant.text = "Approved and simulated."
        resolvedAssistant.status = .complete
        resolvedAssistant.toolCalls = [
            ToolCall(
                id: firstTool.id,
                toolName: firstTool.toolName,
                argumentsJSON: firstTool.argumentsJSON,
                summary: firstTool.summary,
                risk: .high,
                status: .succeeded,
                resultSummary: "Simulated only — no file was written."
            )
        ]
        try await store.upsert(resolvedAssistant)

        messages = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(messages.count, 3)
        runner.expectEqual(messages[1].text, "Approved and simulated.")
        runner.expectEqual(messages[1].status, .complete)
        runner.expectEqual(messages[1].toolCalls.count, 1)
        runner.expectEqual(messages[1].toolCalls[0].id, firstTool.id)
        runner.expectEqual(messages[1].toolCalls[0].status, .succeeded)
        runner.expectEqual(messages[1].toolCalls[0].resultSummary, "Simulated only — no file was written.")
        // The removed second tool call must be gone from the table, not orphaned.
        runner.expectEqual(rowCount(databasePath: url.path, table: "tool_calls"), 1)

        let unknownConversation = try await store.fetchMessages(conversationID: UUID())
        runner.expect(unknownConversation.isEmpty, "unknown conversation should have no messages")
    }

    await runner.run("marks streaming messages and open tools interrupted") {
        let url = makeDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = try SQLiteConversationStore(url: url)
        let first = Conversation(id: UUID(), title: "First", createdAt: Date(), updatedAt: Date())
        let second = Conversation(id: UUID(), title: "Second", createdAt: Date(), updatedAt: Date())
        try await store.upsert(first)
        try await store.upsert(second)

        let pendingTool = ToolCall(
            id: UUID(), toolName: "filesystem.write", argumentsJSON: "{}", summary: "Write",
            risk: .high, status: .pendingApproval, resultSummary: nil
        )
        let approvedTool = ToolCall(
            id: UUID(), toolName: "filesystem.write", argumentsJSON: "{}", summary: "Write again",
            risk: .high, status: .approved, resultSummary: nil
        )
        let succeededTool = ToolCall(
            id: UUID(), toolName: "filesystem.read", argumentsJSON: "{}", summary: "Read",
            risk: .low, status: .succeeded, resultSummary: "Done"
        )
        let deniedTool = ToolCall(
            id: UUID(), toolName: "filesystem.write", argumentsJSON: "{}", summary: "Denied write",
            risk: .high, status: .denied, resultSummary: nil
        )

        let streamingMessage = ChatMessage(
            conversationID: first.id, role: .assistant, text: "Halfway",
            status: .streaming, toolCalls: [pendingTool], sequence: 1
        )
        let approvedMessage = ChatMessage(
            conversationID: first.id, role: .assistant, text: "Working",
            status: .sending, toolCalls: [approvedTool], sequence: 1
        )
        let completeMessage = ChatMessage(
            conversationID: first.id, role: .assistant, text: "All done",
            status: .complete, toolCalls: [succeededTool, deniedTool], sequence: 2
        )
        let otherStreaming = ChatMessage(
            conversationID: second.id, role: .assistant, text: "Other half",
            status: .streaming, sequence: 0
        )

        try await store.upsert(streamingMessage)
        try await store.upsert(approvedMessage)
        try await store.upsert(completeMessage)
        try await store.upsert(otherStreaming)

        try await store.markStreamingMessagesInterrupted()

        var firstMessages = try await store.fetchMessages(conversationID: first.id)
        let byID = Dictionary(uniqueKeysWithValues: firstMessages.map { ($0.id, $0) })

        let interrupted = byID[streamingMessage.id]
        runner.expectEqual(interrupted?.status, .interrupted)
        runner.expectEqual(interrupted?.text, "Halfway")
        runner.expectEqual(interrupted?.toolCalls.first?.status, .failed)
        runner.expectEqual(interrupted?.toolCalls.first?.resultSummary, "Interrupted before this tool finished.")

        let sending = byID[approvedMessage.id]
        runner.expectEqual(sending?.status, .interrupted)
        runner.expectEqual(sending?.toolCalls.first?.status, .failed)

        let complete = byID[completeMessage.id]
        runner.expectEqual(complete?.status, .complete)
        runner.expectEqual(complete?.toolCalls.map(\.status), [.succeeded, .denied])
        runner.expectEqual(complete?.toolCalls[0].resultSummary, "Done")
        runner.expectNil(complete?.toolCalls[1].resultSummary)

        let secondMessages = try await store.fetchMessages(conversationID: second.id)
        runner.expectEqual(secondMessages.count, 1)
        runner.expectEqual(secondMessages.first?.status, .interrupted)

        // Running the sweep again is harmless.
        try await store.markStreamingMessagesInterrupted()
        firstMessages = try await store.fetchMessages(conversationID: first.id)
        runner.expectEqual(firstMessages.first(where: { $0.id == streamingMessage.id })?.status, .interrupted)
    }

    await runner.run("deleting a conversation cascades to messages and tool calls") {
        let url = makeDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = try SQLiteConversationStore(url: url)
        let doomed = Conversation(id: UUID(), title: "Doomed", createdAt: Date(), updatedAt: Date())
        let keeper = Conversation(id: UUID(), title: "Keeper", createdAt: Date(), updatedAt: Date())
        try await store.upsert(doomed)
        try await store.upsert(keeper)

        let doomedMessage = ChatMessage(
            conversationID: doomed.id, role: .assistant, text: "Bye", status: .complete,
            toolCalls: [
                ToolCall(id: UUID(), toolName: "filesystem.write", argumentsJSON: "{}", summary: "s",
                         risk: .high, status: .succeeded, resultSummary: "ok"),
                ToolCall(id: UUID(), toolName: "filesystem.read", argumentsJSON: "{}", summary: "s",
                         risk: .low, status: .denied, resultSummary: nil)
            ],
            sequence: 0
        )
        let keeperMessage = ChatMessage(
            conversationID: keeper.id, role: .assistant, text: "Stay", status: .complete,
            toolCalls: [
                ToolCall(id: UUID(), toolName: "filesystem.read", argumentsJSON: "{}", summary: "s",
                         risk: .low, status: .succeeded, resultSummary: "ok")
            ],
            sequence: 0
        )
        try await store.upsert(doomedMessage)
        try await store.upsert(keeperMessage)

        runner.expectEqual(rowCount(databasePath: url.path, table: "conversations"), 2)
        runner.expectEqual(rowCount(databasePath: url.path, table: "messages"), 2)
        runner.expectEqual(rowCount(databasePath: url.path, table: "tool_calls"), 3)

        try await store.deleteConversation(id: doomed.id)

        runner.expectEqual(rowCount(databasePath: url.path, table: "conversations"), 1)
        runner.expectEqual(rowCount(databasePath: url.path, table: "messages"), 1)
        runner.expectEqual(rowCount(databasePath: url.path, table: "tool_calls"), 1)

        let conversations = try await store.fetchAllConversations()
        runner.expectEqual(conversations.map(\.id), [keeper.id])
        let doomedMessages = try await store.fetchMessages(conversationID: doomed.id)
        runner.expect(doomedMessages.isEmpty, "deleted conversation messages must be gone")
        let keeperMessages = try await store.fetchMessages(conversationID: keeper.id)
        runner.expectEqual(keeperMessages.count, 1)
        runner.expectEqual(keeperMessages.first?.toolCalls.count, 1)
        runner.expectEqual(keeperMessages.first?.toolCalls.first?.resultSummary, "ok")

        // Deleting something that is already gone is a no-op.
        try await store.deleteConversation(id: doomed.id)
        runner.expectEqual(rowCount(databasePath: url.path, table: "conversations"), 1)
    }

    await runner.run("two stores on one file share committed data") {
        let url = makeDatabaseURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let writer = try SQLiteConversationStore(url: url)
        let conversation = Conversation(id: UUID(), title: "Shared", createdAt: Date(), updatedAt: Date())
        try await writer.upsert(conversation)
        let message = ChatMessage(
            conversationID: conversation.id, role: .user, text: "Hello disk",
            status: .complete, sequence: 0
        )
        try await writer.upsert(message)

        let reader = try SQLiteConversationStore(url: url)
        let conversations = try await reader.fetchAllConversations()
        runner.expectEqual(conversations.map(\.title), ["Shared"])
        let messages = try await reader.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(messages.map(\.text), ["Hello disk"])
    }
}
