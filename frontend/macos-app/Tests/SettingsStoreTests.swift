import Foundation

@MainActor
func runSettingsStoreTests(_ runner: TestRunner) async {
    await runner.run("defaults come from AppConfig on a clean install") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let config = AppConfig(
            mode: "mock",
            backendBaseURL: "http://127.0.0.1:8111",
            webSocketURL: "ws://127.0.0.1:8111/ws",
            mockChunkDelayMilliseconds: 10,
            dataDirectoryPath: nil
        )
        let settings = SettingsStore(defaults: defaults, config: config, secretStore: InMemorySecretStore())

        runner.expectEqual(settings.backendURLString, "http://127.0.0.1:8111")
        runner.expectEqual(settings.webSocketURLString, "ws://127.0.0.1:8111/ws")
        runner.expectEqual(settings.defaultBackendURLString, "http://127.0.0.1:8111")
        runner.expectEqual(settings.defaultWebSocketURLString, "ws://127.0.0.1:8111/ws")
        runner.expectEqual(settings.confirmBeforeDelete, true)
        runner.expectNil(settings.selectedConversationID)
        runner.expect(settings.hasValidBackendURL)
        runner.expect(settings.hasValidWebSocketURL)
    }

    await runner.run("edits persist across instances and reset restores .env defaults") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let config = AppConfig(
            mode: "mock",
            backendBaseURL: "http://127.0.0.1:8111",
            webSocketURL: "ws://127.0.0.1:8111/ws",
            mockChunkDelayMilliseconds: 10,
            dataDirectoryPath: nil
        )
        let settings = SettingsStore(defaults: defaults, config: config, secretStore: InMemorySecretStore())
        let selected = UUID()
        settings.backendURLString = "https://jobpilot.local:9000"
        settings.webSocketURLString = "wss://jobpilot.local:9000/ws"
        settings.confirmBeforeDelete = false
        settings.selectedConversationID = selected

        let reloaded = SettingsStore(defaults: defaults, config: config, secretStore: InMemorySecretStore())
        runner.expectEqual(reloaded.backendURLString, "https://jobpilot.local:9000")
        runner.expectEqual(reloaded.webSocketURLString, "wss://jobpilot.local:9000/ws")
        runner.expectEqual(reloaded.confirmBeforeDelete, false)
        runner.expectEqual(reloaded.selectedConversationID, selected)

        reloaded.resetConnectionDefaults()
        runner.expectEqual(reloaded.backendURLString, "http://127.0.0.1:8111")
        runner.expectEqual(reloaded.webSocketURLString, "ws://127.0.0.1:8111/ws")

        let afterReset = SettingsStore(defaults: defaults, config: config, secretStore: InMemorySecretStore())
        runner.expectEqual(afterReset.backendURLString, "http://127.0.0.1:8111")
        runner.expectEqual(afterReset.webSocketURLString, "ws://127.0.0.1:8111/ws")

        afterReset.selectedConversationID = nil
        runner.expectNil(SettingsStore(defaults: defaults, config: config, secretStore: InMemorySecretStore()).selectedConversationID)
    }

    await runner.run("URL validation accepts only http(s) and ws(s) with a host") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())

        let validBackends = [
            "http://127.0.0.1:8000",
            "https://api.example.com",
            "  http://localhost:8000/api  ",
            "http://[::1]:8000"
        ]
        for value in validBackends {
            settings.backendURLString = value
            runner.expect(settings.hasValidBackendURL, "expected valid backend URL: \(value)")
        }

        let invalidBackends = [
            "",
            "   ",
            "127.0.0.1:8000",
            "ftp://127.0.0.1:8000",
            "ws://127.0.0.1:8000/ws",
            "http://",
            "http:///path-only",
            "not a url"
        ]
        for value in invalidBackends {
            settings.backendURLString = value
            runner.expect(!settings.hasValidBackendURL, "expected invalid backend URL: \(value)")
        }

        let validSockets = [
            "ws://127.0.0.1:8000/ws",
            "wss://api.example.com/ws",
            "  ws://localhost:8000/ws  "
        ]
        for value in validSockets {
            settings.webSocketURLString = value
            runner.expect(settings.hasValidWebSocketURL, "expected valid WebSocket URL: \(value)")
        }

        let invalidSockets = [
            "",
            "http://127.0.0.1:8000",
            "wss://",
            "127.0.0.1:8000/ws",
            "ftp://127.0.0.1:8000/ws"
        ]
        for value in invalidSockets {
            settings.webSocketURLString = value
            runner.expect(!settings.hasValidWebSocketURL, "expected invalid WebSocket URL: \(value)")
        }
    }
}
