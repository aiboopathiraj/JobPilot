import Foundation

@MainActor
func runAppConfigTests(_ runner: TestRunner) async {
    await runner.run("parseEnvText handles comments, export, quotes and trailing comments") {
        let text = """
        # full-line comment
        JOBPILOT_MODE=mock
        export JOBPILOT_BACKEND_URL=http://127.0.0.1:9000 # local backend
        JOBPILOT_WS_URL="ws://127.0.0.1:9000/ws"
        JOBPILOT_MOCK_CHUNK_DELAY_MS='42'
        JOBPILOT_DATA_DIR="~/JobPilotData"
        NOT A VALID LINE
        =missingKey
        """
        let parsed = AppConfig.parseEnvText(text)

        runner.expectEqual(parsed["JOBPILOT_MODE"], "mock")
        runner.expectEqual(parsed["JOBPILOT_BACKEND_URL"], "http://127.0.0.1:9000")
        runner.expectEqual(parsed["JOBPILOT_WS_URL"], "ws://127.0.0.1:9000/ws")
        runner.expectEqual(parsed["JOBPILOT_MOCK_CHUNK_DELAY_MS"], "42")
        runner.expectEqual(parsed["JOBPILOT_DATA_DIR"], "~/JobPilotData")
        runner.expectNil(parsed["NOT A VALID LINE"])
        runner.expectEqual(parsed.count, 5)
    }

    await runner.run("parseEnvText unescapes quoted newlines and keeps hashes inside quotes") {
        let text = "JOBPILOT_MODE=\"line1\\nline2\"\nJOBPILOT_WS_URL=ws://127.0.0.1:8000/ws#anchor\n"
        let parsed = AppConfig.parseEnvText(text)
        runner.expectEqual(parsed["JOBPILOT_MODE"], "line1\nline2")
        runner.expectEqual(parsed["JOBPILOT_WS_URL"], "ws://127.0.0.1:8000/ws#anchor")
    }

    await runner.run("parse maps env text into AppConfig") {
        let text = """
        JOBPILOT_MODE=mock
        JOBPILOT_BACKEND_URL=http://127.0.0.1:9000
        JOBPILOT_WS_URL=ws://127.0.0.1:9000/ws
        JOBPILOT_MOCK_CHUNK_DELAY_MS=42
        JOBPILOT_DATA_DIR=/tmp/jobpilot-data
        """
        let config = AppConfig.parse(envText: text)

        runner.expectEqual(config.mode, "mock")
        runner.expect(config.isMockMode, "mode mock should be reported as mock mode")
        runner.expectEqual(config.backendBaseURL, "http://127.0.0.1:9000")
        runner.expectEqual(config.webSocketURL, "ws://127.0.0.1:9000/ws")
        runner.expectEqual(config.mockChunkDelayMilliseconds, 42)
        runner.expectEqual(config.mockChunkDelayNanoseconds, 42_000_000)
        runner.expectEqual(config.dataDirectoryPath, "/tmp/jobpilot-data")
    }

    await runner.run("process overrides win over env text, blank overrides are ignored") {
        let text = "JOBPILOT_MODE=mock\nJOBPILOT_BACKEND_URL=http://127.0.0.1:7000\n"
        let config = AppConfig.parse(
            envText: text,
            overrides: [
                "JOBPILOT_MODE": "live",
                "JOBPILOT_BACKEND_URL": "   ",
                "JOBPILOT_WS_URL": " ws://127.0.0.1:7100/ws "
            ]
        )
        runner.expectEqual(config.mode, "live")
        runner.expect(!config.isMockMode, "live mode should not be reported as mock mode")
        runner.expectEqual(config.backendBaseURL, "http://127.0.0.1:7000")
        runner.expectEqual(config.webSocketURL, "ws://127.0.0.1:7100/ws")
    }

    await runner.run("empty env text falls back to built-in defaults") {
        let config = AppConfig.parse(envText: "")
        runner.expectEqual(config, AppConfig.fallback)
        runner.expectEqual(config.backendBaseURL, "http://127.0.0.1:8000")
        runner.expectEqual(config.webSocketURL, "ws://127.0.0.1:8000/ws")
        runner.expectEqual(config.mockChunkDelayMilliseconds, 28)
        runner.expectNil(config.dataDirectoryPath)
    }

    await runner.run("mock chunk delay is clamped and invalid values use the default") {
        let tooHigh = AppConfig.parse(envText: "JOBPILOT_MOCK_CHUNK_DELAY_MS=5000\n")
        runner.expectEqual(tooHigh.mockChunkDelayMilliseconds, 200)
        runner.expectEqual(tooHigh.mockChunkDelayNanoseconds, 200_000_000)

        let negative = AppConfig.parse(envText: "JOBPILOT_MOCK_CHUNK_DELAY_MS=-25\n")
        runner.expectEqual(negative.mockChunkDelayMilliseconds, 0)
        runner.expectEqual(negative.mockChunkDelayNanoseconds, 0)

        let garbage = AppConfig.parse(envText: "JOBPILOT_MOCK_CHUNK_DELAY_MS=fast\n")
        runner.expectEqual(garbage.mockChunkDelayMilliseconds, 28)

        let overrideClamp = AppConfig.parse(envText: "", overrides: ["JOBPILOT_MOCK_CHUNK_DELAY_MS": "999"])
        runner.expectEqual(overrideClamp.mockChunkDelayMilliseconds, 200)
    }

    await runner.run("resolvedDataDirectory prefers process env and expands tilde") {
        let config = AppConfig.parse(
            envText: "JOBPILOT_DATA_DIR=/from/env/file\n",
            overrides: ["JOBPILOT_DATA_DIR": "~/FromOverride"]
        )
        let fromOverride = config.resolvedDataDirectory(environment: [:])
        runner.expectEqual(fromOverride?.lastPathComponent, "FromOverride")
        runner.expect(fromOverride?.path.hasPrefix("~") == false, "tilde should be expanded")

        let fromProcess = config.resolvedDataDirectory(environment: ["JOBPILOT_DATA_DIR": "/tmp/jp-process"])
        runner.expectEqual(fromProcess?.lastPathComponent, "jp-process")

        let blankProcessEnv = config.resolvedDataDirectory(environment: ["JOBPILOT_DATA_DIR": "   "])
        runner.expectEqual(blankProcessEnv?.lastPathComponent, "FromOverride")

        let fileOnly = AppConfig.parse(envText: "JOBPILOT_DATA_DIR=/from/env/file\n")
        let fromFile = fileOnly.resolvedDataDirectory(environment: ["JOBPILOT_DATA_DIR": "   "])
        runner.expectEqual(fromFile?.lastPathComponent, "file")

        let none = AppConfig.parse(envText: "")
        runner.expectNil(none.resolvedDataDirectory(environment: [:]))
    }

    await runner.run("load honours JOBPILOT_ENV_FILE, then cwd .env, then process env") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jobpilot-config-tests-\(UUID().uuidString)", isDirectory: true)
        let cwdDir = root.appendingPathComponent("cwd", isDirectory: true)
        let envDir = root.appendingPathComponent("explicit", isDirectory: true)
        try FileManager.default.createDirectory(at: cwdDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: envDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let cwdEnv = cwdDir.appendingPathComponent(".env")
        try "JOBPILOT_BACKEND_URL=http://127.0.0.1:7001\nJOBPILOT_MODE=from-cwd\n"
            .write(to: cwdEnv, atomically: true, encoding: .utf8)
        let explicitEnv = envDir.appendingPathComponent("custom.env")
        try "JOBPILOT_BACKEND_URL=http://127.0.0.1:7002\nJOBPILOT_MODE=mock\nJOBPILOT_WS_URL=ws://127.0.0.1:7002/ws\n"
            .write(to: explicitEnv, atomically: true, encoding: .utf8)

        let fromCwd = AppConfig.load(environment: [:], bundle: .main, currentDirectory: cwdDir)
        runner.expectEqual(fromCwd.backendBaseURL, "http://127.0.0.1:7001")
        runner.expectEqual(fromCwd.mode, "from-cwd")

        let fromExplicit = AppConfig.load(
            environment: ["JOBPILOT_ENV_FILE": explicitEnv.path],
            bundle: .main,
            currentDirectory: cwdDir
        )
        runner.expectEqual(fromExplicit.backendBaseURL, "http://127.0.0.1:7002")
        runner.expectEqual(fromExplicit.webSocketURL, "ws://127.0.0.1:7002/ws")
        runner.expectEqual(fromExplicit.mode, "mock")

        let processWins = AppConfig.load(
            environment: [
                "JOBPILOT_ENV_FILE": explicitEnv.path,
                "JOBPILOT_BACKEND_URL": "http://127.0.0.1:7003"
            ],
            bundle: .main,
            currentDirectory: cwdDir
        )
        runner.expectEqual(processWins.backendBaseURL, "http://127.0.0.1:7003")
        runner.expectEqual(processWins.webSocketURL, "ws://127.0.0.1:7002/ws")

        let missingExplicitFallsBackToCwd = AppConfig.load(
            environment: ["JOBPILOT_ENV_FILE": envDir.appendingPathComponent("does-not-exist.env").path],
            bundle: .main,
            currentDirectory: cwdDir
        )
        runner.expectEqual(missingExplicitFallsBackToCwd.backendBaseURL, "http://127.0.0.1:7001")

        // A bundled JobPilot.env (as packaged inside JobPilot.app) takes
        // precedence over the working directory's .env, but process env and
        // JOBPILOT_ENV_FILE still win over the bundle.
        let fakeBundleURL = root.appendingPathComponent("Fake.app", isDirectory: true)
        let fakeResources = fakeBundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeResources, withIntermediateDirectories: true)
        try "JOBPILOT_MODE=mock\nJOBPILOT_BACKEND_URL=http://127.0.0.1:7004\nJOBPILOT_MOCK_CHUNK_DELAY_MS=7\n"
            .write(to: fakeResources.appendingPathComponent("JobPilot.env"), atomically: true, encoding: .utf8)
        guard let fakeBundle = Bundle(path: fakeBundleURL.path) else {
            runner.expect(false, "could not create a test bundle at \(fakeBundleURL.path)")
            return
        }

        let fromBundle = AppConfig.load(environment: [:], bundle: fakeBundle, currentDirectory: cwdDir)
        runner.expectEqual(fromBundle.backendBaseURL, "http://127.0.0.1:7004")
        runner.expectEqual(fromBundle.mockChunkDelayMilliseconds, 7)
        runner.expectEqual(fromBundle.mode, "mock")

        let explicitBeatsBundle = AppConfig.load(
            environment: ["JOBPILOT_ENV_FILE": explicitEnv.path],
            bundle: fakeBundle,
            currentDirectory: cwdDir
        )
        runner.expectEqual(explicitBeatsBundle.backendBaseURL, "http://127.0.0.1:7002")

        let processBeatsBundle = AppConfig.load(
            environment: ["JOBPILOT_BACKEND_URL": "http://127.0.0.1:7005"],
            bundle: fakeBundle,
            currentDirectory: cwdDir
        )
        runner.expectEqual(processBeatsBundle.backendBaseURL, "http://127.0.0.1:7005")
        runner.expectEqual(processBeatsBundle.mockChunkDelayMilliseconds, 7)
    }

    await runner.run("parse maps LLM provider, model, base URL and API keys") {
        let text = """
        JOBPILOT_LLM_PROVIDER=openrouter
        JOBPILOT_LLM_MODEL=z-ai/glm-5.3:free
        JOBPILOT_LLM_BASE_URL=https://openrouter.ai/api/v1
        GEMINI_API_KEY=gm-secret-123
        OPENROUTER_API_KEY="or-secret-456"
        OPENCODE_API_KEY=oc-secret-789
        JOBPILOT_LLM_API_KEY=custom-secret-000
        """
        let config = AppConfig.parse(envText: text)

        runner.expectEqual(config.llmProvider, .openrouter)
        runner.expectEqual(config.llmModel, "z-ai/glm-5.3:free")
        runner.expectEqual(config.llmBaseURL, "https://openrouter.ai/api/v1")
        runner.expectEqual(config.apiKey(for: .gemini), "gm-secret-123")
        runner.expectEqual(config.apiKey(for: .openrouter), "or-secret-456")
        runner.expectEqual(config.apiKey(for: .opencode), "oc-secret-789")
        runner.expectEqual(config.apiKey(for: .custom), "custom-secret-000")
        runner.expectNil(config.apiKey(for: .mock))
        runner.expectEqual(config.configuredAPIKeyProviders, [.gemini, .openrouter, .opencode, .custom])

        // Blank values behave as if the key were absent.
        let blank = AppConfig.parse(envText: """
        GEMINI_API_KEY=
        OPENROUTER_API_KEY=   
        JOBPILOT_LLM_MODEL=
        """)
        runner.expectNil(blank.apiKey(for: .gemini))
        runner.expectNil(blank.apiKey(for: .openrouter))
        runner.expectNil(blank.llmModel)
        runner.expect(blank.configuredAPIKeyProviders.isEmpty, "blank keys should not count as configured")
        runner.expectEqual(blank.llmProvider, .mock)
    }

    await runner.run("unknown LLM providers fall back to mock and aliases are recognized") {
        runner.expectEqual(LLMProvider(configValue: "gemini"), .gemini)
        runner.expectEqual(LLMProvider(configValue: "  Google "), .gemini)
        runner.expectEqual(LLMProvider(configValue: "OpenRouter"), .openrouter)
        runner.expectEqual(LLMProvider(configValue: "opencode-go"), .opencode)
        runner.expectEqual(LLMProvider(configValue: "opencode-zen"), .opencode)
        runner.expectEqual(LLMProvider(configValue: "byok"), .custom)
        runner.expectEqual(LLMProvider(configValue: "openai-compatible"), .custom)
        runner.expectEqual(LLMProvider(configValue: "anthropic"), .mock)
        runner.expectEqual(LLMProvider(configValue: ""), .mock)
        runner.expectNil(LLMProvider(rawValue: "not-a-provider"))
    }

    await runner.run("AppConfig descriptions never include provider API keys") {
        let secrets = [
            "super-secret-gemini-key",
            "super-secret-openrouter-key",
            "super-secret-opencode-key",
            "super-secret-custom-key"
        ]
        let config = AppConfig.parse(envText: """
        JOBPILOT_LLM_PROVIDER=gemini
        JOBPILOT_LLM_MODEL=gemini-helium
        GEMINI_API_KEY=\(secrets[0])
        OPENROUTER_API_KEY=\(secrets[1])
        OPENCODE_API_KEY=\(secrets[2])
        JOBPILOT_LLM_API_KEY=\(secrets[3])
        """)

        let representations = [
            config.description,
            config.debugDescription,
            String(describing: config),
            String(reflecting: config)
        ]
        for representation in representations {
            runner.expect(representation.contains("llmProvider: gemini"), "provider should be listed: \(representation)")
            runner.expect(representation.contains("llmModel: gemini-helium"), "model should be listed: \(representation)")
            runner.expect(
                representation.contains("apiKeys: configured(gemini,openrouter,opencode,custom)"),
                "configured key providers should be listed without values: \(representation)"
            )
            for secret in secrets {
                runner.expect(!representation.contains(secret), "secret leaked into AppConfig description")
            }
        }
    }

    await runner.run("process env overrides win for provider settings and keys") {
        let config = AppConfig.parse(
            envText: """
            JOBPILOT_LLM_PROVIDER=openrouter
            JOBPILOT_LLM_MODEL=model-from-file
            JOBPILOT_LLM_BASE_URL=https://file.example/v1
            OPENROUTER_API_KEY=file-openrouter-key
            GEMINI_API_KEY=file-gemini-key
            """,
            overrides: [
                "JOBPILOT_LLM_PROVIDER": "gemini",
                "JOBPILOT_LLM_MODEL": "   ",
                "GEMINI_API_KEY": "env-gemini-key"
            ]
        )

        runner.expectEqual(config.llmProvider, .gemini)
        runner.expectEqual(config.llmModel, "model-from-file")
        runner.expectEqual(config.llmBaseURL, "https://file.example/v1")
        runner.expectEqual(config.apiKey(for: .gemini), "env-gemini-key")
        runner.expectEqual(config.apiKey(for: .openrouter), "file-openrouter-key")

        // Memberwise construction keeps working for existing callers/tests.
        let direct = AppConfig(
            mode: "mock",
            backendBaseURL: "http://127.0.0.1:8000",
            webSocketURL: "ws://127.0.0.1:8000/ws",
            mockChunkDelayMilliseconds: 0,
            dataDirectoryPath: nil,
            llmProvider: .custom,
            llmModel: "llama3",
            llmBaseURL: "http://localhost:11434/v1",
            customAPIKey: "local-key"
        )
        runner.expectEqual(direct.llmProvider, .custom)
        runner.expectEqual(direct.apiKey(for: .custom), "local-key")
    }
}
