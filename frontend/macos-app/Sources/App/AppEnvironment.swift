import Foundation

/// Builds the app's concrete dependencies once at launch.
struct AppEnvironment {
    let config: AppConfig
    let settings: SettingsStore
    let store: ConversationStore
    let chatService: ChatService
    let toolRuntime: ToolRuntime
    let startupNotice: String?
    /// Data folder used for SQLite, resumes and application packages.
    let dataDirectory: URL

    static func make(
        processInfo: ProcessInfo = .processInfo,
        bundle: Bundle = .main
    ) -> AppEnvironment {
        let environment = processInfo.environment
        let config = AppConfig.load(environment: environment, bundle: bundle)
        let isUITesting = processInfo.arguments.contains("--ui-testing")
        let useMemory = isUITesting || environment["JOBPILOT_STORAGE"]?.lowercased() == "memory"

        // UI-testing launches use an in-memory secret store so scripted runs
        // never read or modify the real login Keychain.
        let secretStore: SecretStore = isUITesting ? InMemorySecretStore() : KeychainSecretStore()
        let settings = SettingsStore(config: config, secretStore: secretStore)

        // Resolve the data folder first; tools need it even when chat storage
        // is temporarily in memory.
        let dataDirectory: URL
        if let custom = config.resolvedDataDirectory(environment: environment) {
            dataDirectory = custom
        } else if let fallback = try? Self.defaultDataDirectory() {
            dataDirectory = fallback
        } else {
            dataDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("JobPilot", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)

        let store: ConversationStore
        var notice: String?

        if useMemory {
            store = InMemoryConversationStore()
            if !isUITesting {
                notice = "Temporary in-memory storage is enabled for this launch. Conversations will not be saved."
            }
        } else {
            do {
                let databaseURL = dataDirectory.appendingPathComponent("JobPilot.sqlite")
                store = try SQLiteConversationStore(url: databaseURL)
            } catch {
                store = InMemoryConversationStore()
                notice = "Local database unavailable; using temporary in-memory storage for this launch. \(error.localizedDescription)"
            }
        }

        let projectRoot = resolveProjectRoot(environment: environment)
        let currentDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let skillsDirectory = resolveSkillsDirectory(
            configured: config.skillsDirectoryPath,
            environment: environment,
            projectRoot: projectRoot,
            bundle: bundle,
            currentDirectory: currentDirectory
        )
        let mcpResult = resolveMCPConfiguration(
            configured: config.mcpConfigPath,
            environment: environment,
            projectRoot: projectRoot,
            currentDirectory: currentDirectory
        )
        let toolsConfiguration = JobToolConfiguration(
            dataDirectory: dataDirectory,
            projectRoot: projectRoot,
            resumePath: config.resumePath,
            submitEndpoint: config.submitEndpoint,
            submitToken: config.submitToken
        )
        let applicationStore = ApplicationStore(root: dataDirectory.appendingPathComponent("applications", isDirectory: true))
        let toolRuntime = ToolRuntime(
            jobBoard: JobBoardClient(),
            applicationStore: applicationStore,
            configuration: toolsConfiguration,
            skillLibrary: SkillLibrary.load(from: skillsDirectory),
            skillsDirectoryPath: skillsDirectory.path,
            toolsEnabledBox: settings.toolsEnabledBox,
            mcpConfiguration: mcpResult,
            projectRoot: projectRoot
        )

        let delay = isUITesting ? 0 : config.mockChunkDelayNanoseconds
        let mockService = MockChatService(chunkDelayNanoseconds: delay)
        let configurationBox = settings.configurationBox
        let chatService = RoutedChatService(
            mock: mockService,
            live: LiveChatService(runtime: toolRuntime),
            configuration: { configurationBox.snapshot() }
        )

        if config.toolsEnabled {
            // Warm up MCP connections without delaying launch.
            Task.detached(priority: .utility) {
                await toolRuntime.warmUp()
            }
        }

        return AppEnvironment(
            config: config,
            settings: settings,
            store: store,
            chatService: chatService,
            toolRuntime: toolRuntime,
            startupNotice: notice,
            dataDirectory: dataDirectory
        )
    }

    @MainActor
    func makeModel() -> AppModel {
        AppModel(
            store: store,
            chatService: chatService,
            settings: settings,
            config: config,
            startupNotice: startupNotice
        )
    }

    static func defaultDataDirectory() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base.appendingPathComponent("JobPilot", isDirectory: true)
    }

    // MARK: - Path resolution

    /// Project root used to resolve relative paths such as `skills/`, `mcp.json`
    /// and the resume. `scripts/run.sh` exports `JOBPILOT_PROJECT_ROOT`.
    static func resolveProjectRoot(environment: [String: String]) -> URL? {
        if let explicit = environment["JOBPILOT_PROJECT_ROOT"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            let url = MCPConfigurationLoader.resolvePath(explicit, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        if let envFile = environment["JOBPILOT_ENV_FILE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envFile.isEmpty {
            let url = URL(fileURLWithPath: (envFile as NSString).expandingTildeInPath).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// `JOBPILOT_SKILLS_DIR` → `<project>/skills` → bundled `Resources/skills` → cwd `skills`.
    static func resolveSkillsDirectory(
        configured: String?,
        environment: [String: String],
        projectRoot: URL?,
        bundle: Bundle,
        currentDirectory: URL
    ) -> URL {
        let fileManager = FileManager.default
        if let raw = configured?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return MCPConfigurationLoader.resolvePath(raw, relativeTo: projectRoot ?? currentDirectory)
        }
        var candidates: [URL] = []
        if let projectRoot = projectRoot {
            candidates.append(projectRoot.appendingPathComponent("skills", isDirectory: true))
        }
        if let bundled = bundle.resourceURL?.appendingPathComponent("skills", isDirectory: true) {
            candidates.append(bundled)
        }
        candidates.append(currentDirectory.appendingPathComponent("skills", isDirectory: true))
        return candidates.first { fileManager.fileExists(atPath: $0.path) } ?? candidates[0]
    }

    /// `JOBPILOT_MCP_CONFIG` → `<project>/mcp.json` → `<cwd>/mcp.json`. Never required.
    static func resolveMCPConfiguration(
        configured: String?,
        environment: [String: String],
        projectRoot: URL?,
        currentDirectory: URL
    ) -> MCPConfigurationLoadResult {
        let fileManager = FileManager.default
        var url: URL?
        if let raw = configured?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let resolved = MCPConfigurationLoader.resolvePath(raw, relativeTo: projectRoot ?? currentDirectory)
            if !fileManager.fileExists(atPath: resolved.path) {
                return MCPConfigurationLoadResult(
                    servers: [],
                    sourcePath: resolved.path,
                    error: "MCP config not found at \(resolved.path)."
                )
            }
            url = resolved
        } else {
            var candidates: [URL] = []
            if let projectRoot = projectRoot {
                candidates.append(projectRoot.appendingPathComponent("mcp.json"))
            }
            candidates.append(currentDirectory.appendingPathComponent("mcp.json"))
            url = candidates.first { fileManager.fileExists(atPath: $0.path) }
        }
        guard let configURL = url else { return .empty }
        do {
            let servers = try MCPConfigurationLoader.load(from: configURL, environment: environment)
            return MCPConfigurationLoadResult(servers: servers, sourcePath: configURL.path, error: nil)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return MCPConfigurationLoadResult(servers: [], sourcePath: configURL.path, error: message)
        }
    }
}
