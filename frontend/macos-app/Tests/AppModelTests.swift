import Foundation

@MainActor
private func makeModel(
    store: ConversationStore,
    settings: SettingsStore,
    chatService: ChatService,
    startupNotice: String? = nil
) -> AppModel {
    AppModel(
        store: store,
        chatService: chatService,
        settings: settings,
        config: .fallback,
        startupNotice: startupNotice
    )
}

@MainActor
func runAppModelTests(_ runner: TestRunner) async {
    await runner.run("bootstrap on an empty store and createConversation reuses an untouched New Chat") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        let store = InMemoryConversationStore()
        let notice = "Temporary in-memory storage is enabled for this launch."
        let model = makeModel(
            store: store,
            settings: settings,
            chatService: MockChatService(chunkDelayNanoseconds: 0),
            startupNotice: notice
        )

        runner.expect(!model.isBootstrapped)
        runner.expectEqual(model.bannerMessage, notice)

        await model.bootstrap()
        await model.bootstrap() // idempotent

        runner.expect(model.isBootstrapped)
        runner.expect(model.conversations.isEmpty)
        runner.expectNil(model.selectedConversationID)
        runner.expect(model.selectedSession == nil)
        runner.expectEqual(model.bannerMessage, notice)
        model.dismissBanner()
        runner.expectNil(model.bannerMessage)

        await model.createConversation()
        runner.expectEqual(model.conversations.count, 1)
        let firstID = model.conversations[0].id
        runner.expectEqual(model.conversations[0].title, "New Chat")
        runner.expectEqual(model.selectedConversationID, firstID)
        runner.expect(model.selectedSession?.conversationID == firstID)
        runner.expectEqual(model.selectedSession?.messages.count, 0)
        runner.expectEqual(settings.selectedConversationID, firstID)

        // Pressing New again on an untouched "New Chat" should focus it, not
        // pile up empty conversations.
        let tokenBefore = model.composerFocusRequest
        await model.createConversation()
        runner.expectEqual(model.conversations.count, 1)
        runner.expectEqual(model.selectedConversationID, firstID)
        runner.expect(model.composerFocusRequest != tokenBefore, "reuse should request composer focus")

        let stored = try await store.fetchAllConversations()
        runner.expectEqual(stored.count, 1)
        runner.expectEqual(stored[0].id, firstID)
    }

    await runner.run("sending auto-titles the conversation and persists the update") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        let store = InMemoryConversationStore()
        let model = makeModel(store: store, settings: settings, chatService: MockChatService(chunkDelayNanoseconds: 0))
        await model.bootstrap()
        await model.createConversation()

        guard let session = model.selectedSession else {
            runner.expect(false, "expected a selected session after createConversation")
            return
        }
        let conversationID = session.conversationID
        session.draft = "Help me plan my job search for senior roles"
        session.send()
        await session.waitForCurrentRun()

        runner.expectEqual(model.conversations.count, 1)
        runner.expectEqual(model.conversations[0].title, "Help me plan my job search")
        runner.expectEqual(model.title(for: conversationID), "Help me plan my job search")
        runner.expect(!model.conversations[0].isManuallyTitled)
        runner.expectEqual(session.messages.count, 2)

        let stored = try await store.fetchAllConversations()
        runner.expectEqual(stored.count, 1)
        runner.expectEqual(stored[0].title, "Help me plan my job search")

        // A second turn keeps the auto title rather than retitling.
        session.draft = "Now draft a cover letter"
        session.send()
        await session.waitForCurrentRun()
        runner.expectEqual(model.conversations[0].title, "Help me plan my job search")
        runner.expectEqual(session.messages.count, 4)

        let storedMessages = try await store.fetchMessages(conversationID: conversationID)
        runner.expectEqual(storedMessages.count, 4)
        runner.expectEqual(storedMessages.map(\.sequence), [0, 1, 2, 3])
    }

    await runner.run("autoTitle shortens long prompts to 48 characters") {
        runner.expectEqual(AppModel.autoTitle(from: "Help me plan my job search"), "Help me plan my job search")
        runner.expectEqual(AppModel.autoTitle(from: "   \n  "), "New Chat")
        runner.expectEqual(AppModel.autoTitle(from: "One two three four five six seven eight"), "One two three four five six")

        let long = AppModel.autoTitle(from: "supercalifragilisticexpialidocious extraordinarily complicated prompt text")
        runner.expect(long.count <= 48, "auto title should be at most 48 characters, got \(long.count)")
        runner.expect(long.hasSuffix("…"), "truncated auto title should end with an ellipsis")
        runner.expect(!long.hasSuffix(" …"), "truncation should not leave a space before the ellipsis")
    }

    await runner.run("a run keeps streaming after switching conversations and updates the sidebar") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        let store = InMemoryConversationStore()
        let model = makeModel(
            store: store,
            settings: settings,
            chatService: MockChatService(chunkDelayNanoseconds: 2_000_000)
        )
        await model.bootstrap()
        await model.createConversation()

        guard let sessionA = model.selectedSession else {
            runner.expect(false, "expected a session")
            return
        }
        let idA = sessionA.conversationID
        sessionA.draft = "First conversation prompt"
        sessionA.send()
        let sawPartial = await waitUntil { !(sessionA.messages.last?.text.isEmpty ?? true) }
        runner.expect(sawPartial, "expected streaming to start in conversation A")

        // Creating a new conversation switches away while A is still running.
        await model.createConversation()
        guard let sessionB = model.selectedSession else {
            runner.expect(false, "expected a second session")
            return
        }
        let idB = sessionB.conversationID
        runner.expect(idA != idB, "new conversation should have a new id")
        runner.expectEqual(model.conversations.count, 2)
        runner.expectEqual(sessionA.runState, .streaming)
        runner.expectEqual(sessionB.messages.count, 0)

        // A finishes in the background even though it is no longer selected.
        await sessionA.waitForCurrentRun()
        runner.expectEqual(sessionA.runState, .completed)
        runner.expectEqual(sessionA.messages.count, 2)
        runner.expectEqual(model.title(for: idA), "First conversation prompt")
        let storedA = try await store.fetchMessages(conversationID: idA)
        runner.expectEqual(storedA.count, 2)
        runner.expectEqual(storedA[1].status, .complete)

        // The finished conversation was bumped by its terminal activity, so it
        // sorts ahead of the empty one created afterwards.
        let storedConversations = try await store.fetchAllConversations()
        runner.expectEqual(storedConversations.count, 2)
        let storedAConversation = storedConversations.first(where: { $0.id == idA })
        runner.expectEqual(storedAConversation?.title, "First conversation prompt")

        // Switching back reuses the cached session without reloading.
        let conversationsBefore = model.conversations
        model.selectConversation(idA)
        runner.expectEqual(model.selectedConversationID, idA)
        runner.expect(model.selectedSession === sessionA)
        runner.expectEqual(sessionA.messages.count, 2)
        runner.expectEqual(model.conversations, conversationsBefore)
        runner.expectEqual(settings.selectedConversationID, idA)

        model.selectConversation(idB)
        runner.expect(model.selectedSession === sessionB)
        runner.expectEqual(sessionB.messages.count, 0)
        runner.expectEqual(model.conversations.first?.id, idA)
    }

    await runner.run("rename, search and delete manage the sidebar list") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        let store = InMemoryConversationStore()
        let model = makeModel(store: store, settings: settings, chatService: MockChatService(chunkDelayNanoseconds: 0))
        await model.bootstrap()

        await model.createConversation()
        let idA = model.selectedSession!.conversationID
        model.selectedSession!.draft = "Alpha prompt"
        model.selectedSession!.send()
        await model.selectedSession!.waitForCurrentRun()

        await model.createConversation()
        let idB = model.selectedSession!.conversationID
        model.selectedSession!.draft = "Beta prompt"
        model.selectedSession!.send()
        await model.selectedSession!.waitForCurrentRun()

        await model.createConversation()
        let idC = model.selectedSession!.conversationID
        runner.expectEqual(model.conversations.map(\.id), [idC, idB, idA])
        runner.expectEqual(model.conversations.map(\.title), ["New Chat", "Beta prompt", "Alpha prompt"])

        // Search is case-insensitive and matches titles only.
        runner.expectEqual(model.filteredConversations(matching: "alp").map(\.id), [idA])
        runner.expectEqual(model.filteredConversations(matching: "PROMPT").map(\.id), [idB, idA])
        runner.expect(model.filteredConversations(matching: "zzz").isEmpty, "unexpected search match")
        runner.expectEqual(model.filteredConversations(matching: "   ").map(\.id), [idC, idB, idA])
        runner.expectEqual(model.title(for: UUID()), "Conversation")

        // Rename marks the title manual and persists it.
        await model.renameConversation(id: idA, title: "  Senior iOS roles  ")
        let renamed = model.conversations.first(where: { $0.id == idA })
        runner.expectEqual(renamed?.title, "Senior iOS roles")
        runner.expectEqual(renamed?.isManuallyTitled, true)
        let storedAfterRename = try await store.fetchAllConversations()
        runner.expectEqual(storedAfterRename.first(where: { $0.id == idA })?.title, "Senior iOS roles")
        runner.expectEqual(storedAfterRename.first(where: { $0.id == idA })?.isManuallyTitled, true)

        // A blank rename is ignored.
        await model.renameConversation(id: idA, title: "   ")
        runner.expectEqual(model.conversations.first(where: { $0.id == idA })?.title, "Senior iOS roles")
        runner.expectEqual(model.filteredConversations(matching: "senior").map(\.id), [idA])

        // Delete the selected conversation: the next row in the list is selected.
        runner.expectEqual(model.selectedConversationID, idC)
        await model.deleteConversation(id: idC)
        runner.expectEqual(model.conversations.map(\.id), [idB, idA])
        runner.expectEqual(model.selectedConversationID, idB)
        runner.expect(model.selectedSession?.conversationID == idB)
        runner.expectEqual(model.selectedSession?.messages.count, 2)
        runner.expectEqual(settings.selectedConversationID, idB)

        await model.deleteConversation(id: idB)
        runner.expectEqual(model.conversations.map(\.id), [idA])
        runner.expectEqual(model.selectedConversationID, idA)
        runner.expect(model.selectedSession?.conversationID == idA)
        runner.expectEqual(model.selectedSession?.messages.count, 2)
        runner.expectEqual(settings.selectedConversationID, idA)

        // Deleting the last conversation leaves an empty workspace.
        await model.deleteConversation(id: idA)
        runner.expect(model.conversations.isEmpty)
        runner.expectNil(model.selectedConversationID)
        runner.expect(model.selectedSession == nil)
        runner.expectNil(settings.selectedConversationID)

        let remaining = try await store.fetchAllConversations()
        runner.expect(remaining.isEmpty, "all conversations should be deleted from the store")
    }

    await runner.run("deleting a selected conversation mid-run discards its run without stray writes") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        let store = InMemoryConversationStore()
        let model = makeModel(
            store: store,
            settings: settings,
            chatService: MockChatService(chunkDelayNanoseconds: 2_000_000)
        )
        await model.bootstrap()
        await model.createConversation()

        guard let session = model.selectedSession else {
            runner.expect(false, "expected a session")
            return
        }
        let id = session.conversationID
        session.draft = "Long running answer about interviewing"
        session.send()
        let sawPartial = await waitUntil { !(session.messages.last?.text.isEmpty ?? true) }
        runner.expect(sawPartial, "expected partial text before deletion")

        await model.deleteConversation(id: id)
        runner.expect(model.conversations.isEmpty)
        runner.expectNil(model.selectedConversationID)
        runner.expect(model.selectedSession == nil)

        // Give the cancelled run time to unwind; it must not write anything
        // back for the deleted conversation.
        try? await Task.sleep(nanoseconds: 90_000_000)
        let leftoverMessages = try await store.fetchMessages(conversationID: id)
        runner.expect(leftoverMessages.isEmpty, "deleted conversation must not receive late message writes")
        let leftoverConversations = try await store.fetchAllConversations()
        runner.expect(leftoverConversations.isEmpty, "deleted conversation must not be recreated by activity")
    }

    await runner.run("bootstrap restores the saved selection and fails over when it is stale") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        let store = InMemoryConversationStore()

        let base = Date(timeIntervalSince1970: 1_700_200_000)
        let older = Conversation(title: "Older", createdAt: base, updatedAt: base)
        let newer = Conversation(title: "Newer", createdAt: base.addingTimeInterval(10), updatedAt: base.addingTimeInterval(20))

        let olderUser = ChatMessage(conversationID: older.id, role: .user, text: "Hello older", status: .complete, createdAt: base, sequence: 0)
        let olderAssistant = ChatMessage(conversationID: older.id, role: .assistant, text: "Older reply", status: .complete, createdAt: base, sequence: 1)
        let newerUser = ChatMessage(conversationID: newer.id, role: .user, text: "Hello newer", status: .complete, createdAt: base, sequence: 0)
        let newerTool = ToolCall(
            id: UUID(), toolName: "filesystem.write", argumentsJSON: "{}", summary: "Write",
            risk: .high, status: .pendingApproval, resultSummary: nil
        )
        let newerAssistant = ChatMessage(
            conversationID: newer.id, role: .assistant, text: "Partial newer", status: .streaming,
            toolCalls: [newerTool], createdAt: base, sequence: 1
        )

        try await store.upsert(older)
        try await store.upsert(newer)
        try await store.upsert(olderUser)
        try await store.upsert(olderAssistant)
        try await store.upsert(newerUser)
        try await store.upsert(newerAssistant)

        // Saved selection points at the older conversation.
        settings.selectedConversationID = older.id
        let firstModel = makeModel(store: store, settings: settings, chatService: MockChatService(chunkDelayNanoseconds: 0))
        await firstModel.bootstrap()

        runner.expectEqual(firstModel.conversations.map(\.id), [newer.id, older.id])
        runner.expectEqual(firstModel.selectedConversationID, older.id)
        runner.expectEqual(firstModel.selectedSession?.messages.count, 2)
        runner.expectEqual(firstModel.selectedSession?.runState, .completed)
        runner.expectEqual(firstModel.title(for: older.id), "Older")

        // The interrupted message in the other conversation was swept at startup.
        let sweptNewer = try await store.fetchMessages(conversationID: newer.id)
        runner.expectEqual(sweptNewer[1].status, .interrupted)
        runner.expectEqual(sweptNewer[1].toolCalls[0].status, .failed)
        let sweptOlder = try await store.fetchMessages(conversationID: older.id)
        runner.expectEqual(sweptOlder[1].status, .complete, "completed messages must not be touched by the sweep")

        // A stale saved selection falls back to the most recently updated one.
        settings.selectedConversationID = UUID()
        let secondModel = makeModel(store: store, settings: settings, chatService: MockChatService(chunkDelayNanoseconds: 0))
        await secondModel.bootstrap()

        runner.expectEqual(secondModel.selectedConversationID, newer.id)
        guard let recoverySession = secondModel.selectedSession else {
            runner.expect(false, "expected the newer session to be selected")
            return
        }
        runner.expectEqual(recoverySession.runState, .failed)
        runner.expect(recoverySession.canRetryLast, "interrupted reply should be retryable")
        let newerID = newer.id
        let newerAssistantID = newerAssistant.id

        recoverySession.retryLast()
        await recoverySession.waitForCurrentRun()

        runner.expectEqual(recoverySession.runState, .completed)
        runner.expectEqual(recoverySession.messages.count, 2)
        runner.expectEqual(recoverySession.messages[1].id, newerAssistantID)
        runner.expectEqual(recoverySession.messages[1].status, .complete)
        runner.expect(recoverySession.messages[1].text.contains("Hello newer"))
        runner.expectEqual(secondModel.title(for: newerID), "Newer")
        let recovered = try await store.fetchMessages(conversationID: newerID)
        runner.expectEqual(recovered.count, 2)
        runner.expectEqual(recovered[1].status, .complete)
    }

    await runner.run("startup failures surface as a dismissible banner") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        let store = FailingConversationStore()
        let model = makeModel(store: store, settings: settings, chatService: MockChatService(chunkDelayNanoseconds: 0))

        await model.bootstrap()
        runner.expect(model.isBootstrapped)
        runner.expect(model.conversations.isEmpty)
        runner.expect((model.bannerMessage ?? "").contains("Could not load local conversations"))
        model.dismissBanner()
        runner.expectNil(model.bannerMessage)

        // Creating a conversation also fails gracefully with a banner.
        await model.createConversation()
        runner.expect(model.conversations.isEmpty)
        runner.expect((model.bannerMessage ?? "").contains("Could not create a conversation"))
    }
}

/// Store double whose every operation fails, used to check error paths.
private actor FailingConversationStore: ConversationStore {
    struct Offline: LocalizedError {
        var errorDescription: String? { "The disk is offline." }
    }

    func fetchAllConversations() async throws -> [Conversation] { throw Offline() }
    func upsert(_ conversation: Conversation) async throws { throw Offline() }
    func deleteConversation(id: UUID) async throws { throw Offline() }
    func fetchMessages(conversationID: UUID) async throws -> [ChatMessage] { throw Offline() }
    func upsert(_ message: ChatMessage) async throws { throw Offline() }
    func markStreamingMessagesInterrupted() async throws { throw Offline() }
}
