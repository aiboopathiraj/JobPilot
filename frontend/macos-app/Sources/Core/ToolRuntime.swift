import Foundation

/// Thread-safe on/off switch for tools, shared between Settings and the live
/// service so toggling takes effect on the next run without a restart.
final class ToolsEnabledBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(enabled: Bool) {
        self.value = enabled
    }

    func snapshot() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func update(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// Everything Settings → Tools needs to render status, without any secrets.
struct ToolsRuntimeSnapshot: Equatable, Sendable {
    let enabled: Bool
    let builtInTools: [ToolDefinition]
    let skillNames: [String]
    let skillsDirectory: String
    let mcpSourcePath: String?
    let mcpConfigError: String?
    let mcpServers: [MCPServerStatus]
    let resume: ResumeStatus
    let submitEndpointLabel: String
    let submitIssue: String?
    let submitTokenConfigured: Bool
    let dataDirectory: String
    let applicationsDirectory: String
}

/// The production tool runtime: built-in job/application tools, skill
/// playbooks and MCP server tools behind one `AgentToolRuntime`.
final class ToolRuntime: AgentToolRuntime, @unchecked Sendable {
    let jobBoard: JobBoardClient
    let applicationStore: ApplicationStore
    let skillLibrary: SkillLibrary
    let mcpManager: MCPManager
    let toolsEnabledBox: ToolsEnabledBox
    let jobConfiguration: JobToolConfiguration
    let mcpConfiguration: MCPConfigurationLoadResult
    let skillsDirectoryPath: String
    let projectRoot: URL?

    private let builtInTools: [AgentTool]
    private let loadSkillTool: LoadSkillTool?

    init(
        jobBoard: JobBoardClient,
        applicationStore: ApplicationStore,
        configuration: JobToolConfiguration,
        skillLibrary: SkillLibrary,
        skillsDirectoryPath: String = "",
        toolsEnabledBox: ToolsEnabledBox,
        mcpConfiguration: MCPConfigurationLoadResult,
        projectRoot: URL? = nil,
        submitSession: URLSession? = nil,
        mcpSession: URLSession? = nil
    ) {
        self.jobBoard = jobBoard
        self.applicationStore = applicationStore
        self.jobConfiguration = configuration
        self.skillLibrary = skillLibrary
        self.skillsDirectoryPath = skillsDirectoryPath.isEmpty ? skillLibrary.directory : skillsDirectoryPath
        self.toolsEnabledBox = toolsEnabledBox
        self.mcpConfiguration = mcpConfiguration
        self.projectRoot = projectRoot
        self.builtInTools = BuiltInTools.all(
            jobBoard: jobBoard,
            store: applicationStore,
            configuration: configuration,
            submitSession: submitSession
        )
        self.loadSkillTool = skillLibrary.isEmpty ? nil : LoadSkillTool(library: skillLibrary)
        self.mcpManager = MCPManager(
            configurations: mcpConfiguration.servers,
            projectRoot: projectRoot,
            session: mcpSession,
            loadError: mcpConfiguration.error,
            sourcePath: mcpConfiguration.sourcePath
        )
    }

    // MARK: - AgentToolRuntime

    func toolsEnabled() -> Bool {
        toolsEnabledBox.snapshot()
    }

    func definitions() async -> [ToolDefinition] {
        guard toolsEnabled() else { return [] }
        var all = builtInTools.map(\.definition)
        if let loadSkillTool = loadSkillTool {
            all.append(loadSkillTool.definition)
        }
        all.append(contentsOf: await mcpManager.toolDefinitions())
        return all
    }

    func execute(name: String, argumentsJSON: String) async throws -> ToolExecutionResult {
        let arguments = try ToolArgumentParsing.parse(argumentsJSON)
        if let tool = builtInTools.first(where: { $0.definition.name == name }) {
            return try await tool.execute(arguments: arguments)
        }
        if let loadSkillTool = loadSkillTool, loadSkillTool.definition.name == name {
            return try await loadSkillTool.execute(arguments: arguments)
        }
        if name.hasPrefix("mcp__") {
            return try await mcpManager.callTool(exposedName: name, arguments: arguments)
        }
        throw ToolExecutionError.unknownTool(name)
    }

    func skillNames() -> [String] {
        skillLibrary.names
    }

    func systemPromptContext(for request: ChatRequest, forcedSkillName: String?) -> String {
        guard toolsEnabled() else { return "" }
        return skillLibrary.promptContext(for: request, forcedSkillName: forcedSkillName)
    }

    // MARK: - App plumbing

    /// Starts connecting to configured MCP servers in the background so the
    /// first message doesn't pay the handshake cost.
    func warmUp() async {
        guard !mcpConfiguration.enabledServers.isEmpty, toolsEnabled() else { return }
        _ = await mcpManager.toolDefinitions()
    }

    func refreshMCP() async {
        await mcpManager.refresh()
    }

    func snapshot() async -> ToolsRuntimeSnapshot {
        let submit = jobConfiguration.submitConfiguration()
        let resume = ResumeLoader.status(
            configuredPath: jobConfiguration.resumePath,
            dataDirectory: jobConfiguration.dataDirectory,
            projectRoot: jobConfiguration.projectRoot
        )
        return ToolsRuntimeSnapshot(
            enabled: toolsEnabled(),
            builtInTools: builtInTools.map(\.definition),
            skillNames: skillLibrary.names,
            skillsDirectory: skillsDirectoryPath,
            mcpSourcePath: mcpConfiguration.sourcePath,
            mcpConfigError: mcpConfiguration.error,
            mcpServers: await mcpManager.statuses(),
            resume: resume,
            submitEndpointLabel: submit.endpoint?.absoluteString ?? "Not configured",
            submitIssue: submit.issue,
            submitTokenConfigured: submit.token != nil,
            dataDirectory: jobConfiguration.dataDirectory.path,
            applicationsDirectory: applicationStore.root.path
        )
    }
}
