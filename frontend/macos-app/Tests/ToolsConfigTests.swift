import Foundation

@MainActor
func runToolsConfigTests(_ runner: TestRunner) async {
    await runner.run("AppConfig parses tool, submit, MCP, skills and resume settings") {
        let config = AppConfig.parse(envText: """
        JOBPILOT_TOOLS_ENABLED=false
        JOBPILOT_RESUME_PATH=~/Documents/resume.md
        JOBPILOT_SUBMIT_ENDPOINT=https://submit.example/apply
        JOBPILOT_SUBMIT_TOKEN=super-secret-submit-token
        JOBPILOT_MCP_CONFIG=/tmp/mcp.json
        JOBPILOT_SKILLS_DIR=/tmp/skills
        """)
        runner.expectEqual(config.toolsEnabled, false)
        runner.expectEqual(config.resumePath, "~/Documents/resume.md")
        runner.expectEqual(config.submitEndpoint, "https://submit.example/apply")
        runner.expectEqual(config.mcpConfigPath, "/tmp/mcp.json")
        runner.expectEqual(config.skillsDirectoryPath, "/tmp/skills")
        runner.expectEqual(config.submitToken, "super-secret-submit-token")

        // Defaults keep tools on and optional features unset.
        let defaults = AppConfig.parse(envText: "")
        runner.expectEqual(defaults, AppConfig.fallback)
        runner.expectEqual(defaults.toolsEnabled, true)
        runner.expectNil(defaults.submitEndpoint)
        runner.expectNil(defaults.submitToken)
        runner.expectNil(defaults.mcpConfigPath)
        runner.expectNil(defaults.skillsDirectoryPath)
        runner.expectNil(defaults.resumePath)

        // Blank values behave as unset.
        let blank = AppConfig.parse(envText: """
        JOBPILOT_TOOLS_ENABLED=
        JOBPILOT_SUBMIT_ENDPOINT=
        JOBPILOT_SUBMIT_TOKEN=   
        JOBPILOT_MCP_CONFIG=
        JOBPILOT_SKILLS_DIR=
        JOBPILOT_RESUME_PATH=
        """)
        runner.expectEqual(blank.toolsEnabled, true)
        runner.expectNil(blank.submitEndpoint)
        runner.expectNil(blank.submitToken)
        runner.expectNil(blank.mcpConfigPath)
        runner.expectNil(blank.skillsDirectoryPath)
        runner.expectNil(blank.resumePath)

        // Process overrides win for the new fields too.
        let overridden = AppConfig.parse(
            envText: "JOBPILOT_TOOLS_ENABLED=false\nJOBPILOT_SUBMIT_ENDPOINT=https://file.example/apply\nJOBPILOT_SUBMIT_TOKEN=file-token\n",
            overrides: [
                "JOBPILOT_TOOLS_ENABLED": "true",
                "JOBPILOT_SUBMIT_ENDPOINT": "https://env.example/apply",
                "JOBPILOT_RESUME_PATH": "/env/resume.txt"
            ]
        )
        runner.expectEqual(overridden.toolsEnabled, true)
        runner.expectEqual(overridden.submitEndpoint, "https://env.example/apply")
        runner.expectEqual(overridden.submitToken, "file-token")
        runner.expectEqual(overridden.resumePath, "/env/resume.txt")
    }

    await runner.run("parseBool accepts common spellings and keeps the fallback for garbage") {
        for raw in ["1", "true", "TRUE", "yes", "on", "enabled", " true "] {
            runner.expectEqual(AppConfig.parseBool(raw, fallback: false), true, raw)
        }
        for raw in ["0", "false", "FALSE", "no", "off", "disabled", " false "] {
            runner.expectEqual(AppConfig.parseBool(raw, fallback: true), false, raw)
        }
        for raw in [nil, "", "   ", "maybe"] {
            runner.expectEqual(AppConfig.parseBool(raw, fallback: true), true, String(describing: raw))
            runner.expectEqual(AppConfig.parseBool(raw, fallback: false), false, String(describing: raw))
        }
    }

    await runner.run("AppConfig descriptions never leak the submit token or provider keys") {
        let token = "submit-token-very-secret-987"
        let config = AppConfig.parse(envText: """
        JOBPILOT_TOOLS_ENABLED=true
        OPENROUTER_API_KEY=or-key-secret
        JOBPILOT_SUBMIT_ENDPOINT=https://submit.example/apply?key=hidden-query
        JOBPILOT_SUBMIT_TOKEN=\(token)
        """)
        let representations = [
            config.description,
            config.debugDescription,
            String(describing: config),
            String(reflecting: config)
        ]
        for representation in representations {
            runner.expect(!representation.contains(token), "submit token leaked into AppConfig description")
            runner.expect(!representation.contains("or-key-secret"), "provider key leaked into AppConfig description")
            runner.expect(!representation.contains("hidden-query"), "submit endpoint query leaked into AppConfig description")
            runner.expect(representation.contains("toolsEnabled: true"), "tools flag should be listed: \(representation)")
            runner.expect(representation.contains("submitEndpoint: configured"), "submit endpoint state should be listed without URL: \(representation)")
        }
    }

    await runner.run("SettingsStore persists the tools toggle and keeps the runtime box in sync") {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let config = AppConfig.parse(envText: "JOBPILOT_TOOLS_ENABLED=false\n")
        let store = SettingsStore(defaults: defaults, config: config, secretStore: InMemorySecretStore())
        runner.expectEqual(store.toolsEnabled, false)
        runner.expectEqual(store.toolsEnabledBox.snapshot(), false)

        store.toolsEnabled = true
        runner.expectEqual(store.toolsEnabledBox.snapshot(), true)
        runner.expectEqual(defaults.object(forKey: "jobpilot.tools.enabled") as? Bool, true)

        let reloaded = SettingsStore(defaults: defaults, config: config, secretStore: InMemorySecretStore())
        runner.expectEqual(reloaded.toolsEnabled, true, "saved toggle should win over the .env default")
        runner.expectEqual(reloaded.toolsEnabledBox.snapshot(), true)

        reloaded.toolsEnabled = false
        runner.expectEqual(reloaded.toolsEnabledBox.snapshot(), false)
        runner.expectEqual(defaults.object(forKey: "jobpilot.tools.enabled") as? Bool, false)

        // Fresh defaults follow the .env config value (tools on by default).
        let (defaults2, suite2) = makeIsolatedDefaults()
        defer { defaults2.removePersistentDomain(forName: suite2) }
        let enabledStore = SettingsStore(defaults: defaults2, config: AppConfig.parse(envText: ""), secretStore: InMemorySecretStore())
        runner.expectEqual(enabledStore.toolsEnabled, true)
        runner.expectEqual(enabledStore.toolsEnabledBox.snapshot(), true)
    }

    await runner.run("MCP discovery locates project mcp.json and reports broken configs without throwing") {
        let root = makeTempDirectory("mcp-discover")
        defer { try? FileManager.default.removeItem(at: root) }
        let cwd = root.appendingPathComponent("cwd", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        // Nothing configured.
        let none = MCPConfigurationLoader.discover(environment: [:], projectRoot: project, currentDirectory: cwd)
        runner.expect(none.servers.isEmpty)
        runner.expectNil(none.sourcePath)
        runner.expectNil(none.error)

        // Project root mcp.json.
        let projectConfig = project.appendingPathComponent("mcp.json")
        try "{\"mcpServers\":{\"local\":{\"command\":\"echo\",\"args\":[\"hi\"]}}}".write(to: projectConfig, atomically: true, encoding: .utf8)
        let fromProject = MCPConfigurationLoader.discover(environment: [:], projectRoot: project, currentDirectory: cwd)
        runner.expectEqual(fromProject.sourcePath, projectConfig.path)
        runner.expectEqual(fromProject.servers.map(\.name), ["local"])
        runner.expectNil(fromProject.error)

        // Current directory fallback when no project root.
        let cwdConfig = cwd.appendingPathComponent("mcp.json")
        try "{\"mcpServers\":{\"cwdserver\":{\"url\":\"https://example.com/mcp\"}}}".write(to: cwdConfig, atomically: true, encoding: .utf8)
        let fromCwd = MCPConfigurationLoader.discover(environment: [:], projectRoot: nil, currentDirectory: cwd)
        runner.expectEqual(fromCwd.servers.map(\.name), ["cwdserver"])
        runner.expectEqual(fromCwd.sourcePath, cwdConfig.path)

        // Explicit JOBPILOT_MCP_CONFIG wins over both.
        let explicit = root.appendingPathComponent("explicit.json")
        try "{\"mcpServers\":{\"explicit\":{\"command\":\"echo\"}}}".write(to: explicit, atomically: true, encoding: .utf8)
        let fromExplicit = MCPConfigurationLoader.discover(
            environment: ["JOBPILOT_MCP_CONFIG": explicit.path],
            projectRoot: project,
            currentDirectory: cwd
        )
        runner.expectEqual(fromExplicit.servers.map(\.name), ["explicit"])

        // Broken JSON becomes a displayable error instead of a crash.
        try "{ not json".write(to: projectConfig, atomically: true, encoding: .utf8)
        let broken = MCPConfigurationLoader.discover(environment: [:], projectRoot: project, currentDirectory: cwd)
        runner.expect(broken.servers.isEmpty)
        runner.expectEqual(broken.sourcePath, projectConfig.path)
        runner.expect(broken.error?.contains("isn't valid JSON") == true, "error: \(broken.error ?? "nil")")

        // Missing ${VAR} is reported by variable name only.
        try "{\"mcpServers\":{\"remote\":{\"url\":\"https://example.com/mcp\",\"headers\":{\"Authorization\":\"Bearer ${MCP_DISCOVERY_SECRET}\"}}}}".write(to: projectConfig, atomically: true, encoding: .utf8)
        let missingEnv = MCPConfigurationLoader.discover(environment: [:], projectRoot: project, currentDirectory: cwd)
        runner.expect(missingEnv.error?.contains("MCP_DISCOVERY_SECRET") == true, "error should name the missing variable: \(missingEnv.error ?? "nil")")

        // Example config shipped in the repo parses cleanly (both servers disabled).
        let example = projectRootFromSourceFile().appendingPathComponent("mcp.example.json")
        if FileManager.default.fileExists(atPath: example.path) {
            let servers = try MCPConfigurationLoader.load(from: example, environment: ["EXAMPLE_MCP_TOKEN": "placeholder"])
            runner.expectEqual(servers.count, 2)
            runner.expect(servers.allSatisfy { !$0.enabled }, "example servers should be disabled by default")
        } else {
            runner.expect(false, "mcp.example.json should exist at the repository root")
        }
    }
}
