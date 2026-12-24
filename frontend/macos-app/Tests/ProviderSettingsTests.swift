import Foundation

@MainActor
func runProviderSettingsTests(_ runner: TestRunner) async {
    await runner.run("clean install adopts the .env provider, model and keys") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let config = AppConfig(
            mode: "mock",
            backendBaseURL: "http://127.0.0.1:8000",
            webSocketURL: "ws://127.0.0.1:8000/ws",
            mockChunkDelayMilliseconds: 0,
            dataDirectoryPath: nil,
            llmProvider: .gemini,
            llmModel: "gemini-3.8-flash",
            llmBaseURL: nil,
            geminiAPIKey: "env-gemini-key"
        )
        let settings = SettingsStore(defaults: defaults, config: config, secretStore: InMemorySecretStore())

        runner.expectEqual(settings.provider, .gemini)
        runner.expectEqual(settings.modelString, "gemini-3.8-flash")
        runner.expectEqual(settings.activeModelDisplay, "gemini-3.8-flash")
        runner.expectEqual(
            settings.activeBaseURLString,
            "https://generativelanguage.googleapis.com/v1beta/openai"
        )
        runner.expectEqual(settings.apiKey(for: .gemini), "env-gemini-key")
        runner.expectEqual(settings.apiKeySource(for: .gemini), .environment(variable: "GEMINI_API_KEY"))
        runner.expectEqual(settings.apiKeySource(for: .openrouter), .missing)
        runner.expectEqual(settings.apiKeySource(for: .mock), .missing)
        runner.expectNil(settings.apiKey(for: .mock))
        runner.expectNil(settings.apiKey(for: .openrouter))
        runner.expect(settings.isActiveProviderReady)
        runner.expectNil(settings.activeProviderReadinessIssue)

        let snapshot = settings.configurationBox.snapshot()
        runner.expectEqual(snapshot.provider, .gemini)
        runner.expectEqual(snapshot.model, "gemini-3.8-flash")
        runner.expectEqual(snapshot.baseURL, "https://generativelanguage.googleapis.com/v1beta/openai")
        runner.expectEqual(snapshot.apiKey, "env-gemini-key")
    }

    await runner.run("switching providers picks per-provider defaults and tracks readiness") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        runner.expectEqual(settings.provider, .mock)
        runner.expectEqual(settings.modelString, "")
        runner.expectEqual(settings.activeBaseURLString, "")
        runner.expect(settings.isActiveProviderReady)
        runner.expectEqual(settings.configurationBox.snapshot(), .mock)

        settings.setProvider(.gemini)
        runner.expectEqual(settings.provider, .gemini)
        runner.expectEqual(settings.modelString, "gemini-helium")
        runner.expectEqual(settings.activeBaseURLString, "https://generativelanguage.googleapis.com/v1beta/openai")
        runner.expect(!settings.isActiveProviderReady)
        runner.expect(settings.activeProviderReadinessIssue?.contains("No Google Gemini API key") == true)
        runner.expectEqual(settings.configurationBox.snapshot().provider, .gemini)

        settings.setProvider(.openrouter)
        runner.expectEqual(settings.modelString, "openrouter/free")
        runner.expectEqual(settings.activeBaseURLString, "https://openrouter.ai/api/v1")
        runner.expect(settings.activeProviderReadinessIssue?.contains("No OpenRouter API key") == true)

        settings.setProvider(.opencode)
        runner.expectEqual(settings.modelString, "deepseek-v4.1-flash")
        runner.expectEqual(settings.activeBaseURLString, "https://opencode.ai/inference/go/openai/v1")
        runner.expect(settings.activeProviderReadinessIssue?.contains("No OpenCode API key") == true)
        runner.expect(settings.activeProviderReadinessIssue?.contains("OPENCODE_API_KEY") == true)

        // OpenCode allows switching between the Go and Console base URLs.
        settings.opencodeBaseURLString = "https://opencode.ai/inference/openai/v1"
        runner.expectEqual(settings.activeBaseURLString, "https://opencode.ai/inference/openai/v1")
        runner.expectEqual(settings.configurationBox.snapshot().baseURL, "https://opencode.ai/inference/openai/v1")

        // Re-selecting the active provider keeps the model the user typed.
        settings.modelString = "kimi-k3"
        settings.setProvider(.opencode)
        runner.expectEqual(settings.modelString, "kimi-k3")

        settings.setProvider(.custom)
        runner.expectEqual(settings.modelString, "")
        runner.expectEqual(settings.activeBaseURLString, "")
        runner.expect(!settings.isActiveProviderReady)
        runner.expect(settings.activeProviderReadinessIssue?.contains("model name") == true)

        // Custom BYOK: model + base URL are enough for a local endpoint without a key.
        settings.modelString = "llama3"
        runner.expect(settings.activeProviderReadinessIssue?.contains("base URL") == true)
        settings.customBaseURLString = "http://localhost:11434/v1"
        runner.expect(settings.isActiveProviderReady)
        let customSnapshot = settings.configurationBox.snapshot()
        runner.expectEqual(customSnapshot.provider, .custom)
        runner.expectEqual(customSnapshot.model, "llama3")
        runner.expectEqual(customSnapshot.baseURL, "http://localhost:11434/v1")
        runner.expectNil(customSnapshot.apiKey)

        settings.setProvider(.mock)
        runner.expectEqual(settings.modelString, "")
        runner.expectEqual(settings.configurationBox.snapshot(), .mock)
        runner.expect(settings.isActiveProviderReady)

        // Base URL and model configured via .env for OpenCode are honoured.
        let (otherDefaults, otherSuite) = makeIsolatedDefaults()
        defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
        let opencodeConfig = AppConfig(
            mode: "mock",
            backendBaseURL: "http://127.0.0.1:8000",
            webSocketURL: "ws://127.0.0.1:8000/ws",
            mockChunkDelayMilliseconds: 0,
            dataDirectoryPath: nil,
            llmProvider: .opencode,
            llmModel: nil,
            llmBaseURL: "https://opencode.ai/inference/openai/v1"
        )
        let fromEnv = SettingsStore(defaults: otherDefaults, config: opencodeConfig, secretStore: InMemorySecretStore())
        runner.expectEqual(fromEnv.provider, .opencode)
        runner.expectEqual(fromEnv.modelString, "deepseek-v4.1-flash")
        runner.expectEqual(fromEnv.activeBaseURLString, "https://opencode.ai/inference/openai/v1")
        runner.expectEqual(fromEnv.defaultModel(for: .gemini), "gemini-helium")
        runner.expectEqual(fromEnv.defaultBaseURL(for: .custom), "")
    }

    await runner.run("provider, model and base URL edits persist and sync the runtime snapshot") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        settings.setProvider(.opencode)
        settings.modelString = "kimi-k3"
        settings.opencodeBaseURLString = "https://opencode.ai/inference/openai/v1"
        runner.expectEqual(settings.configurationBox.snapshot().model, "kimi-k3")
        runner.expectEqual(settings.configurationBox.snapshot().baseURL, "https://opencode.ai/inference/openai/v1")

        let reloaded = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        runner.expectEqual(reloaded.provider, .opencode)
        runner.expectEqual(reloaded.modelString, "kimi-k3")
        runner.expectEqual(reloaded.opencodeBaseURLString, "https://opencode.ai/inference/openai/v1")
        runner.expectEqual(reloaded.configurationBox.snapshot().provider, .opencode)
        runner.expectEqual(reloaded.configurationBox.snapshot().model, "kimi-k3")

        reloaded.setProvider(.custom)
        reloaded.modelString = "llama3.2"
        reloaded.customBaseURLString = "http://localhost:11434/v1"
        runner.expectEqual(reloaded.configurationBox.snapshot().baseURL, "http://localhost:11434/v1")

        let third = SettingsStore(defaults: defaults, config: .fallback, secretStore: InMemorySecretStore())
        runner.expectEqual(third.provider, .custom)
        runner.expectEqual(third.modelString, "llama3.2")
        runner.expectEqual(third.activeModelDisplay, "llama3.2")
        runner.expectEqual(third.customBaseURLString, "http://localhost:11434/v1")
        runner.expectEqual(third.opencodeBaseURLString, "https://opencode.ai/inference/openai/v1")
        runner.expect(third.isActiveProviderReady)
    }

    await runner.run("saved keys override .env keys, never touch UserDefaults, and can be removed") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let config = AppConfig(
            mode: "mock",
            backendBaseURL: "http://127.0.0.1:8000",
            webSocketURL: "ws://127.0.0.1:8000/ws",
            mockChunkDelayMilliseconds: 0,
            dataDirectoryPath: nil,
            llmProvider: .gemini,
            geminiAPIKey: "env-gemini-key",
            openrouterAPIKey: "env-openrouter-key"
        )
        let secretStore = InMemorySecretStore()
        let settings = SettingsStore(defaults: defaults, config: config, secretStore: secretStore)

        runner.expectEqual(settings.apiKey(for: .gemini), "env-gemini-key")
        runner.expectEqual(settings.apiKeySource(for: .gemini), .environment(variable: "GEMINI_API_KEY"))
        runner.expectEqual(settings.apiKey(for: .openrouter), "env-openrouter-key")
        runner.expectEqual(settings.apiKeySource(for: .openrouter), .environment(variable: "OPENROUTER_API_KEY"))
        runner.expectNil(settings.apiKey(for: .opencode))

        // Saving from Settings trims the key, stores it in the secret store and
        // immediately updates the snapshot used by the next chat run.
        try settings.saveAPIKey("  keychain-gemini-key  \n", for: .gemini)
        runner.expectEqual(settings.apiKey(for: .gemini), "keychain-gemini-key")
        runner.expectEqual(settings.apiKeySource(for: .gemini), .savedInKeychain)
        runner.expect(settings.savedKeyProviders.contains(.gemini))
        runner.expectEqual(settings.configurationBox.snapshot().apiKey, "keychain-gemini-key")
        runner.expectEqual(try secretStore.read(account: "provider.gemini"), "keychain-gemini-key")
        runner.expect(settings.isActiveProviderReady)

        // Saving a blank value behaves like removal (falls back to .env).
        try settings.saveAPIKey("   ", for: .gemini)
        runner.expectEqual(settings.apiKey(for: .gemini), "env-gemini-key")
        runner.expectEqual(settings.apiKeySource(for: .gemini), .environment(variable: "GEMINI_API_KEY"))
        runner.expect(!settings.savedKeyProviders.contains(.gemini))
        runner.expectEqual(settings.configurationBox.snapshot().apiKey, "env-gemini-key")

        try settings.saveAPIKey("kc-gemini-two", for: .gemini)
        try settings.removeAPIKey(for: .gemini)
        runner.expectEqual(settings.apiKey(for: .gemini), "env-gemini-key")
        runner.expectEqual(settings.apiKeySource(for: .gemini), .environment(variable: "GEMINI_API_KEY"))
        try settings.removeAPIKey(for: .gemini) // removing a missing key is harmless
        try settings.saveAPIKey("ignored", for: .mock)
        runner.expectNil(settings.apiKey(for: .mock))

        // Keys saved for other providers are kept independently and reload.
        try settings.saveAPIKey("kc-openrouter-key", for: .openrouter)
        runner.expectEqual(settings.apiKey(for: .gemini), "env-gemini-key")
        runner.expectEqual(settings.apiKey(for: .openrouter), "kc-openrouter-key")

        let reloaded = SettingsStore(defaults: defaults, config: config, secretStore: secretStore)
        runner.expectEqual(reloaded.apiKey(for: .openrouter), "kc-openrouter-key")
        runner.expectEqual(reloaded.apiKeySource(for: .openrouter), .savedInKeychain)
        runner.expectEqual(reloaded.apiKey(for: .gemini), "env-gemini-key")
        runner.expectEqual(reloaded.apiKeySource(for: .gemini), .environment(variable: "GEMINI_API_KEY"))
        // The active provider is still Gemini (from .env), so the runtime
        // snapshot carries the Gemini key until the user switches providers.
        runner.expectEqual(reloaded.configurationBox.snapshot().apiKey, "env-gemini-key")

        reloaded.setProvider(.openrouter)
        runner.expectEqual(reloaded.apiKey(for: .openrouter), "kc-openrouter-key")
        runner.expectEqual(reloaded.apiKeySource(for: .openrouter), .savedInKeychain)
        runner.expectEqual(reloaded.configurationBox.snapshot().apiKey, "kc-openrouter-key")
        runner.expectEqual(reloaded.configurationBox.snapshot().provider, .openrouter)
        runner.expect(reloaded.isActiveProviderReady)

        // Neither saved keys nor .env keys are ever written to UserDefaults.
        let domain = defaults.persistentDomain(forName: suite) ?? [:]
        let persisted = domain.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        for secret in ["keychain-gemini-key", "kc-openrouter-key", "env-gemini-key", "env-openrouter-key"] {
            runner.expect(!persisted.contains(secret), "secret leaked into UserDefaults: \(secret)")
        }
    }

    await runner.run("reset provider restores .env defaults but keeps saved keys") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let config = AppConfig(
            mode: "mock",
            backendBaseURL: "http://127.0.0.1:8000",
            webSocketURL: "ws://127.0.0.1:8000/ws",
            mockChunkDelayMilliseconds: 0,
            dataDirectoryPath: nil,
            llmProvider: .gemini,
            llmModel: "gemini-model-from-env",
            geminiAPIKey: "env-gemini-key"
        )
        let secretStore = InMemorySecretStore()
        let settings = SettingsStore(defaults: defaults, config: config, secretStore: secretStore)
        runner.expectEqual(settings.provider, .gemini)
        runner.expectEqual(settings.modelString, "gemini-model-from-env")

        try settings.saveAPIKey("saved-gemini-key", for: .gemini)
        settings.setProvider(.openrouter)
        settings.modelString = "custom/or-model"
        settings.opencodeBaseURLString = "https://opencode.ai/inference/openai/v1"
        settings.customBaseURLString = "http://localhost:1234/v1"

        settings.resetProviderDefaults()
        runner.expectEqual(settings.provider, .gemini)
        runner.expectEqual(settings.modelString, "gemini-model-from-env")
        runner.expectEqual(settings.customBaseURLString, "")
        runner.expectEqual(settings.opencodeBaseURLString, LLMProvider.opencode.defaultBaseURL ?? "")
        runner.expectEqual(settings.apiKey(for: .gemini), "saved-gemini-key")
        runner.expectEqual(settings.apiKeySource(for: .gemini), .savedInKeychain)
        runner.expectEqual(settings.configurationBox.snapshot().provider, .gemini)
        runner.expectEqual(settings.configurationBox.snapshot().model, "gemini-model-from-env")
        runner.expect(settings.isActiveProviderReady)

        // Reset is persisted too.
        let reloaded = SettingsStore(defaults: defaults, config: config, secretStore: secretStore)
        runner.expectEqual(reloaded.provider, .gemini)
        runner.expectEqual(reloaded.modelString, "gemini-model-from-env")

        // A custom provider configured through .env keeps its base URL as the default.
        let (customDefaults, customSuite) = makeIsolatedDefaults()
        defer { customDefaults.removePersistentDomain(forName: customSuite) }
        let customConfig = AppConfig(
            mode: "mock",
            backendBaseURL: "http://127.0.0.1:8000",
            webSocketURL: "ws://127.0.0.1:8000/ws",
            mockChunkDelayMilliseconds: 0,
            dataDirectoryPath: nil,
            llmProvider: .custom,
            llmModel: "llama3",
            llmBaseURL: "http://localhost:11434/v1"
        )
        let customSettings = SettingsStore(defaults: customDefaults, config: customConfig, secretStore: InMemorySecretStore())
        runner.expectEqual(customSettings.provider, .custom)
        runner.expectEqual(customSettings.modelString, "llama3")
        runner.expectEqual(customSettings.customBaseURLString, "http://localhost:11434/v1")
        runner.expectEqual(customSettings.activeBaseURLString, "http://localhost:11434/v1")
        runner.expect(customSettings.isActiveProviderReady)
    }

    await runner.run("secret store failures surface without corrupting state") {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = FailingSecretStore()
        store.saveError = FailingSecretStore.Failure.locked
        let config = AppConfig(
            mode: "mock",
            backendBaseURL: "http://127.0.0.1:8000",
            webSocketURL: "ws://127.0.0.1:8000/ws",
            mockChunkDelayMilliseconds: 0,
            dataDirectoryPath: nil,
            llmProvider: .openrouter,
            openrouterAPIKey: "env-or-key"
        )
        let settings = SettingsStore(defaults: defaults, config: config, secretStore: store)

        do {
            try settings.saveAPIKey("new-key", for: .openrouter)
            runner.expect(false, "a failing save should throw")
        } catch {
            runner.expect(error.localizedDescription.contains("locked"), "unexpected error: \(error)")
        }
        runner.expectEqual(settings.apiKey(for: .openrouter), "env-or-key")
        runner.expectEqual(settings.apiKeySource(for: .openrouter), .environment(variable: "OPENROUTER_API_KEY"))
        runner.expectEqual(settings.configurationBox.snapshot().apiKey, "env-or-key")
        runner.expect(!settings.savedKeyProviders.contains(.openrouter))

        store.saveError = nil
        try settings.saveAPIKey("saved-or-key", for: .openrouter)
        runner.expectEqual(settings.apiKeySource(for: .openrouter), .savedInKeychain)

        store.deleteError = FailingSecretStore.Failure.locked
        do {
            try settings.removeAPIKey(for: .openrouter)
            runner.expect(false, "a failing delete should throw")
        } catch {
            runner.expect(error.localizedDescription.contains("locked"), "unexpected error: \(error)")
        }
        runner.expectEqual(settings.apiKeySource(for: .openrouter), .savedInKeychain)
        runner.expectEqual(settings.apiKey(for: .openrouter), "saved-or-key")
        runner.expectEqual(settings.configurationBox.snapshot().apiKey, "saved-or-key")

        // An unreadable store at startup behaves as if no keys were saved.
        let (freshDefaults, freshSuite) = makeIsolatedDefaults()
        defer { freshDefaults.removePersistentDomain(forName: freshSuite) }
        let unreadable = FailingSecretStore()
        unreadable.readError = FailingSecretStore.Failure.locked
        let fallbackSettings = SettingsStore(defaults: freshDefaults, config: config, secretStore: unreadable)
        runner.expectEqual(fallbackSettings.apiKey(for: .openrouter), "env-or-key")
        runner.expectEqual(fallbackSettings.apiKeySource(for: .openrouter), .environment(variable: "OPENROUTER_API_KEY"))
        runner.expect(fallbackSettings.isActiveProviderReady)
    }

    await runner.run("KeychainSecretStore wraps the security CLI and tolerates missing items") {
        // Defaults target the real login Keychain through /usr/bin/security;
        // this assertion never launches the process.
        let production = KeychainSecretStore()
        runner.expectEqual(production.service, "com.jobpilot.macos.provider-keys")
        runner.expectEqual(production.securityPath, "/usr/bin/security")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jobpilot-keychain-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let backing = root.appendingPathComponent("item.txt")
        let log = root.appendingPathComponent("calls.log")
        let script = root.appendingPathComponent("fake-security.sh")
        let scriptText = """
        #!/bin/sh
        LOG="\(log.path)"
        STORE="\(backing.path)"
        printf '%s\\n' "$*" >> "$LOG"
        cmd="$1"
        case "$cmd" in
          find-generic-password)
            if [ -f "$STORE" ]; then
              cat "$STORE"
              exit 0
            fi
            exit 44
            ;;
          add-generic-password)
            prev=""
            for arg in "$@"; do
              if [ "$prev" = "-w" ]; then
                printf '%s' "$arg" > "$STORE"
              fi
              prev="$arg"
            done
            exit 0
            ;;
          delete-generic-password)
            if [ -f "$STORE" ]; then
              rm -f "$STORE"
              exit 0
            fi
            exit 44
            ;;
          *)
            exit 1
            ;;
        esac
        """
        try scriptText.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let store = KeychainSecretStore(service: "com.jobpilot.tests.provider-keys", securityPath: script.path)

        // Missing item (security exits 44) reads as nil rather than an error.
        runner.expectNil(try store.read(account: "provider.gemini"))

        try store.save("secret-value", account: "provider.gemini")
        runner.expectEqual(try store.read(account: "provider.gemini"), "secret-value")

        // Saving again replaces the existing item.
        try store.save("second-value", account: "provider.gemini")
        runner.expectEqual(try store.read(account: "provider.gemini"), "second-value")

        try store.delete(account: "provider.gemini")
        runner.expectNil(try store.read(account: "provider.gemini"))
        try store.delete(account: "provider.gemini") // already gone: exit 44 is fine

        let logged = try String(contentsOf: log, encoding: .utf8)
            .split(whereSeparator: { $0.isNewline })
            .map(String.init)
        runner.expect(logged.contains("find-generic-password -s com.jobpilot.tests.provider-keys -a provider.gemini -w"), "read call: \(logged)")
        runner.expect(
            logged.contains("add-generic-password -a provider.gemini -s com.jobpilot.tests.provider-keys -T \(script.path) -w secret-value"),
            "add call should trust the injected security path: \(logged)"
        )
        runner.expect(
            logged.contains("add-generic-password -a provider.gemini -s com.jobpilot.tests.provider-keys -T \(script.path) -w second-value"),
            "replacement add call: \(logged)"
        )
        // Each save deletes first so the item is re-created with the right ACL;
        // the explicit deletes add two more calls.
        runner.expectEqual(logged.filter { $0.hasPrefix("add-generic-password ") }.count, 2)
        runner.expectEqual(logged.filter { $0.hasPrefix("delete-generic-password ") }.count, 4)
        runner.expect(logged.contains("delete-generic-password -s com.jobpilot.tests.provider-keys -a provider.gemini"), "delete call: \(logged)")

        // Non-44 failures throw a typed error that never echoes stderr.
        let failingScript = root.appendingPathComponent("failing-security.sh")
        try "#!/bin/sh\necho \"sensitive stderr detail\" >&2\nexit 51\n"
            .write(to: failingScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failingScript.path)
        let failing = KeychainSecretStore(service: "com.jobpilot.tests.provider-keys", securityPath: failingScript.path)

        let operations: [() throws -> Void] = [
            { _ = try failing.read(account: "provider.gemini") },
            { try failing.save("value", account: "provider.gemini") },
            { try failing.delete(account: "provider.gemini") }
        ]
        for operation in operations {
            do {
                try operation()
                runner.expect(false, "non-44 exit codes should throw")
            } catch let error as SecretStoreError {
                if case .keychainUnavailable(let detail) = error {
                    runner.expect(detail.contains("security exited with 51"), "got \(detail)")
                } else {
                    runner.expect(false, "unexpected SecretStoreError: \(error)")
                }
                runner.expect(error.localizedDescription.contains("51"), error.localizedDescription)
                runner.expect(!error.localizedDescription.contains("sensitive stderr detail"), "stderr must not be surfaced")
                runner.expect(!error.localizedDescription.contains("value"), "key material must not be surfaced")
            } catch {
                runner.expect(false, "unexpected error type: \(error)")
            }
        }
    }
}

private final class FailingSecretStore: SecretStore {
    enum Failure: LocalizedError {
        case locked
        var errorDescription: String? { "The login Keychain is locked." }
    }

    var readError: Error?
    var saveError: Error?
    var deleteError: Error?
    private var values: [String: String] = [:]

    func read(account: String) throws -> String? {
        if let readError = readError { throw readError }
        return values[account]
    }

    func save(_ value: String, account: String) throws {
        if let saveError = saveError { throw saveError }
        values[account] = value
    }

    func delete(account: String) throws {
        if let deleteError = deleteError { throw deleteError }
        values.removeValue(forKey: account)
    }
}
