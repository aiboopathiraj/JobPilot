import Foundation

/// Configuration read from the process environment and a `.env` file.
///
/// Precedence (highest first):
/// 1. Process environment variables (useful for tests and one-off overrides)
/// 2. `JOBPILOT_ENV_FILE` path (if set; `scripts/run.sh` points this at the project `.env`)
/// 3. `JobPilot.env` bundled inside the local development `.app`
/// 4. `.env` in the current working directory
/// 5. Built-in defaults (matching `.env.example`)
///
/// Only non-secret `JOBPILOT_*` keys are ever bundled into the app. Provider
/// API keys can come from the runtime environment/`.env` (through
/// `JOBPILOT_ENV_FILE`) or from Settings, which stores them in the macOS
/// Keychain. `description` and `debugDescription` never print key material.
struct AppConfig: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let mode: String
    let backendBaseURL: String
    let webSocketURL: String
    let mockChunkDelayMilliseconds: Int
    let dataDirectoryPath: String?

    // Chat provider defaults (settings changes on this Mac override them).
    let llmProvider: LLMProvider
    let llmModel: String?
    let llmBaseURL: String?

    // Keys loaded from the process environment or runtime `.env`. They are
    // never copied into the app bundle by `scripts/build.sh`.
    let geminiAPIKey: String?
    let openrouterAPIKey: String?
    let opencodeAPIKey: String?
    let customAPIKey: String?

    // Live tool runtime configuration (v0.3). `submitToken` is runtime-only
    // and never included in descriptions, defaults or the app bundle.
    let toolsEnabled: Bool
    let submitEndpoint: String?
    let submitToken: String?
    let mcpConfigPath: String?
    let skillsDirectoryPath: String?
    let resumePath: String?

    init(
        mode: String,
        backendBaseURL: String,
        webSocketURL: String,
        mockChunkDelayMilliseconds: Int,
        dataDirectoryPath: String?,
        llmProvider: LLMProvider = .mock,
        llmModel: String? = nil,
        llmBaseURL: String? = nil,
        geminiAPIKey: String? = nil,
        openrouterAPIKey: String? = nil,
        opencodeAPIKey: String? = nil,
        customAPIKey: String? = nil,
        toolsEnabled: Bool = true,
        submitEndpoint: String? = nil,
        submitToken: String? = nil,
        mcpConfigPath: String? = nil,
        skillsDirectoryPath: String? = nil,
        resumePath: String? = nil
    ) {
        self.mode = mode
        self.backendBaseURL = backendBaseURL
        self.webSocketURL = webSocketURL
        self.mockChunkDelayMilliseconds = mockChunkDelayMilliseconds
        self.dataDirectoryPath = dataDirectoryPath
        self.llmProvider = llmProvider
        self.llmModel = llmModel
        self.llmBaseURL = llmBaseURL
        self.geminiAPIKey = geminiAPIKey
        self.openrouterAPIKey = openrouterAPIKey
        self.opencodeAPIKey = opencodeAPIKey
        self.customAPIKey = customAPIKey
        self.toolsEnabled = toolsEnabled
        self.submitEndpoint = submitEndpoint
        self.submitToken = submitToken
        self.mcpConfigPath = mcpConfigPath
        self.skillsDirectoryPath = skillsDirectoryPath
        self.resumePath = resumePath
    }

    static let fallback = AppConfig(
        mode: "mock",
        backendBaseURL: "http://127.0.0.1:8000",
        webSocketURL: "ws://127.0.0.1:8000/ws",
        mockChunkDelayMilliseconds: 28,
        dataDirectoryPath: nil
    )

    /// `JOBPILOT_MODE` is reserved for the planned Python/LangGraph backend.
    /// A non-mock value is surfaced in Settings as a notice.
    var isMockMode: Bool {
        mode.lowercased() == "mock"
    }

    /// Clamped so a typo in `.env` cannot make replies take minutes.
    var mockChunkDelayNanoseconds: UInt64 {
        let clamped = max(0, min(mockChunkDelayMilliseconds, 200))
        return UInt64(clamped) * 1_000_000
    }

    /// Folder for local data. Empty/omitted uses Application Support/JobPilot.
    func resolvedDataDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        var raw = ""
        for candidate in [environment["JOBPILOT_DATA_DIR"], dataDirectoryPath] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                raw = value
                break
            }
        }
        guard !raw.isEmpty else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    func apiKey(for provider: LLMProvider) -> String? {
        switch provider {
        case .mock: return nil
        case .gemini: return geminiAPIKey
        case .openrouter: return openrouterAPIKey
        case .opencode: return opencodeAPIKey
        case .custom: return customAPIKey
        }
    }

    var configuredAPIKeyProviders: [LLMProvider] {
        LLMProvider.allCases.filter { apiKey(for: $0) != nil }
    }

    var description: String {
        let configured = configuredAPIKeyProviders.map(\.rawValue).joined(separator: ",")
        let keys = configured.isEmpty ? "none" : "configured(\(configured))"
        return "AppConfig(mode: \(mode), backendBaseURL: \(backendBaseURL), webSocketURL: \(webSocketURL), "
            + "mockChunkDelayMilliseconds: \(mockChunkDelayMilliseconds), "
            + "dataDirectoryPath: \(dataDirectoryPath ?? "nil"), "
            + "llmProvider: \(llmProvider.rawValue), llmModel: \(llmModel ?? "nil"), "
            + "llmBaseURL: \(llmBaseURL ?? "nil"), apiKeys: \(keys), "
            + "toolsEnabled: \(toolsEnabled), submitEndpoint: \(submitEndpoint == nil ? "nil" : "configured"))"
    }

    var debugDescription: String { description }

    static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) -> AppConfig {
        let envText = locateEnvText(
            environment: environment,
            bundle: bundle,
            currentDirectory: currentDirectory
        )
        return parse(envText: envText, overrides: environment)
    }

    static func parse(
        envText: String,
        overrides: [String: String] = [:],
        defaults: AppConfig = .fallback
    ) -> AppConfig {
        let parsed = parseEnvText(envText)

        func optionalValue(_ key: String, fallback: String?) -> String? {
            for candidate in [overrides[key], parsed[key]] {
                if let candidate = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !candidate.isEmpty {
                    return candidate
                }
            }
            return fallback
        }

        func value(_ key: String, fallback: String) -> String {
            optionalValue(key, fallback: fallback) ?? fallback
        }

        let rawDelay = value("JOBPILOT_MOCK_CHUNK_DELAY_MS", fallback: String(defaults.mockChunkDelayMilliseconds))
        let delay = Int(rawDelay) ?? defaults.mockChunkDelayMilliseconds

        let dataDir = optionalValue("JOBPILOT_DATA_DIR", fallback: defaults.dataDirectoryPath)
        let rawProvider = value("JOBPILOT_LLM_PROVIDER", fallback: defaults.llmProvider.rawValue)

        return AppConfig(
            mode: value("JOBPILOT_MODE", fallback: defaults.mode),
            backendBaseURL: value("JOBPILOT_BACKEND_URL", fallback: defaults.backendBaseURL),
            webSocketURL: value("JOBPILOT_WS_URL", fallback: defaults.webSocketURL),
            mockChunkDelayMilliseconds: max(0, min(delay, 200)),
            dataDirectoryPath: dataDir,
            llmProvider: LLMProvider(configValue: rawProvider),
            llmModel: optionalValue("JOBPILOT_LLM_MODEL", fallback: defaults.llmModel),
            llmBaseURL: optionalValue("JOBPILOT_LLM_BASE_URL", fallback: defaults.llmBaseURL),
            geminiAPIKey: optionalValue("GEMINI_API_KEY", fallback: defaults.geminiAPIKey),
            openrouterAPIKey: optionalValue("OPENROUTER_API_KEY", fallback: defaults.openrouterAPIKey),
            opencodeAPIKey: optionalValue("OPENCODE_API_KEY", fallback: defaults.opencodeAPIKey),
            customAPIKey: optionalValue("JOBPILOT_LLM_API_KEY", fallback: defaults.customAPIKey),
            toolsEnabled: parseBool(
                optionalValue("JOBPILOT_TOOLS_ENABLED", fallback: nil),
                fallback: defaults.toolsEnabled
            ),
            submitEndpoint: optionalValue("JOBPILOT_SUBMIT_ENDPOINT", fallback: defaults.submitEndpoint),
            submitToken: optionalValue("JOBPILOT_SUBMIT_TOKEN", fallback: defaults.submitToken),
            mcpConfigPath: optionalValue("JOBPILOT_MCP_CONFIG", fallback: defaults.mcpConfigPath),
            skillsDirectoryPath: optionalValue("JOBPILOT_SKILLS_DIR", fallback: defaults.skillsDirectoryPath),
            resumePath: optionalValue("JOBPILOT_RESUME_PATH", fallback: defaults.resumePath)
        )
    }

    /// Tolerant boolean parsing for `.env` toggles. Unknown values keep the
    /// fallback so a typo never silently disables a feature.
    static func parseBool(_ raw: String?, fallback: Bool) -> Bool {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty else {
            return fallback
        }
        switch value {
        case "1", "true", "yes", "on", "enabled":
            return true
        case "0", "false", "no", "off", "disabled":
            return false
        default:
            return fallback
        }
    }

    /// Minimal `.env` parser: KEY=VALUE, optional `export `, single/double quotes,
    /// `#` comments on their own line, and trailing ` # comment` for unquoted values.
    static func parseEnvText(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") {
                line = String(line.dropFirst("export ".count)).trimmingCharacters(in: .whitespaces)
            }
            guard let equalsIndex = line.firstIndex(of: "=") else { continue }

            let key = String(line[..<equalsIndex]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty,
                  key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }

            var rawValue = String(line[line.index(after: equalsIndex)...])
                .trimmingCharacters(in: .whitespaces)
            var value: String

            if rawValue.count >= 2, rawValue.hasPrefix("\""), rawValue.hasSuffix("\"") {
                value = String(rawValue.dropFirst().dropLast())
                    .replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\\"", with: "\"")
            } else if rawValue.count >= 2, rawValue.hasPrefix("'"), rawValue.hasSuffix("'") {
                value = String(rawValue.dropFirst().dropLast())
            } else {
                if let commentRange = rawValue.range(of: " #") {
                    rawValue = String(rawValue[..<commentRange.lowerBound])
                }
                value = rawValue.trimmingCharacters(in: .whitespaces)
            }
            result[key] = value
        }
        return result
    }

    private static func locateEnvText(
        environment: [String: String],
        bundle: Bundle,
        currentDirectory: URL
    ) -> String {
        var candidates: [URL] = []
        if let explicit = environment["JOBPILOT_ENV_FILE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            candidates.append(URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath))
        }
        if let bundled = bundle.url(forResource: "JobPilot", withExtension: "env") {
            candidates.append(bundled)
        }
        candidates.append(currentDirectory.appendingPathComponent(".env"))

        for url in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                return text
            }
        }
        return ""
    }
}
