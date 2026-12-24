import Foundation
import Combine

/// User preferences persisted in `UserDefaults`, plus provider API keys saved
/// in an injected `SecretStore` (the macOS Keychain in the app).
///
/// Non-secret fields (provider, model, base URLs, backend URLs) live in
/// `UserDefaults`. Keys saved from Settings → Providers never touch
/// `UserDefaults`; keys from `.env`/the environment are only held in memory.
final class SettingsStore: ObservableObject {
    // MARK: - General / backend settings

    @Published var backendURLString: String {
        didSet { defaults.set(backendURLString, forKey: Keys.backendURL) }
    }

    @Published var webSocketURLString: String {
        didSet { defaults.set(webSocketURLString, forKey: Keys.webSocketURL) }
    }

    @Published var confirmBeforeDelete: Bool {
        didSet { defaults.set(confirmBeforeDelete, forKey: Keys.confirmBeforeDelete) }
    }

    /// Master switch for live tool calling, skill playbooks and MCP tools.
    /// Persisted in UserDefaults and mirrored into a thread-safe box the
    /// runtime reads on every run.
    @Published var toolsEnabled: Bool {
        didSet {
            defaults.set(toolsEnabled, forKey: Keys.toolsEnabled)
            toolsEnabledBox.update(toolsEnabled)
        }
    }

    let toolsEnabledBox: ToolsEnabledBox

    // MARK: - Chat provider settings

    @Published private(set) var provider: LLMProvider {
        didSet { defaults.set(provider.rawValue, forKey: Keys.provider) }
    }

    @Published var modelString: String {
        didSet {
            defaults.set(modelString, forKey: Keys.model)
            syncConfigurationBox()
        }
    }

    @Published var customBaseURLString: String {
        didSet {
            defaults.set(customBaseURLString, forKey: Keys.customBaseURL)
            syncConfigurationBox()
        }
    }

    @Published var opencodeBaseURLString: String {
        didSet {
            defaults.set(opencodeBaseURLString, forKey: Keys.opencodeBaseURL)
            syncConfigurationBox()
        }
    }

    /// Keys saved from Settings. Keeping only a published flag-like copy in
    /// memory lets SwiftUI refresh status rows without ever showing the value.
    @Published private(set) var savedKeyProviders: Set<LLMProvider> = []

    let config: AppConfig
    let defaultBackendURLString: String
    let defaultWebSocketURLString: String

    /// Read by `RoutedChatService` from whichever task starts a chat run.
    let configurationBox: ProviderConfigurationBox

    private let defaults: UserDefaults
    private let secretStore: SecretStore
    private var keychainKeys: [LLMProvider: String] = [:]

    private enum Keys {
        static let backendURL = "jobpilot.backendURL"
        static let webSocketURL = "jobpilot.webSocketURL"
        static let confirmBeforeDelete = "jobpilot.confirmBeforeDelete"
        static let toolsEnabled = "jobpilot.tools.enabled"
        static let selectedConversationID = "jobpilot.selectedConversationID"
        static let provider = "jobpilot.llm.provider"
        static let model = "jobpilot.llm.model"
        static let customBaseURL = "jobpilot.llm.customBaseURL"
        static let opencodeBaseURL = "jobpilot.llm.opencodeBaseURL"
    }

    init(
        defaults: UserDefaults = .standard,
        config: AppConfig,
        secretStore: SecretStore = KeychainSecretStore()
    ) {
        self.defaults = defaults
        self.config = config
        self.secretStore = secretStore
        self.defaultBackendURLString = config.backendBaseURL
        self.defaultWebSocketURLString = config.webSocketURL
        self.backendURLString = defaults.string(forKey: Keys.backendURL) ?? config.backendBaseURL
        self.webSocketURLString = defaults.string(forKey: Keys.webSocketURL) ?? config.webSocketURL
        if let storedConfirm = defaults.object(forKey: Keys.confirmBeforeDelete) as? Bool {
            self.confirmBeforeDelete = storedConfirm
        } else {
            self.confirmBeforeDelete = true
        }
        let initialToolsEnabled = (defaults.object(forKey: Keys.toolsEnabled) as? Bool) ?? config.toolsEnabled
        self.toolsEnabledBox = ToolsEnabledBox(enabled: initialToolsEnabled)
        self.toolsEnabled = initialToolsEnabled

        let initialProvider = defaults.string(forKey: Keys.provider)
            .flatMap(LLMProvider.init(rawValue:)) ?? config.llmProvider
        self.provider = initialProvider
        self.modelString = defaults.string(forKey: Keys.model)
            ?? Self.defaultModel(for: initialProvider, config: config)
        self.customBaseURLString = defaults.string(forKey: Keys.customBaseURL)
            ?? Self.defaultBaseURL(for: .custom, config: config)
        self.opencodeBaseURLString = defaults.string(forKey: Keys.opencodeBaseURL)
            ?? Self.defaultBaseURL(for: .opencode, config: config)

        var loadedKeys: [LLMProvider: String] = [:]
        for provider in LLMProvider.allCases where provider.isLive {
            if let raw = try? secretStore.read(account: Self.keychainAccount(for: provider)),
               let key = Self.normalizedKey(raw) {
                loadedKeys[provider] = key
            }
        }
        self.keychainKeys = loadedKeys
        self.savedKeyProviders = Set(loadedKeys.keys)

        self.configurationBox = ProviderConfigurationBox(configuration: .mock)
        self.configurationBox.update(resolvedConfiguration)
    }

    // MARK: - Existing settings

    var selectedConversationID: UUID? {
        get {
            guard let raw = defaults.string(forKey: Keys.selectedConversationID) else { return nil }
            return UUID(uuidString: raw)
        }
        set {
            if let newValue = newValue {
                defaults.set(newValue.uuidString, forKey: Keys.selectedConversationID)
            } else {
                defaults.removeObject(forKey: Keys.selectedConversationID)
            }
        }
    }

    var hasValidBackendURL: Bool {
        guard let url = URL(string: trimmedBackendURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    var hasValidWebSocketURL: Bool {
        guard let url = URL(string: trimmedWebSocketURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    var trimmedBackendURL: String {
        backendURLString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedWebSocketURL: String {
        webSocketURLString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func resetConnectionDefaults() {
        backendURLString = defaultBackendURLString
        webSocketURLString = defaultWebSocketURLString
    }

    // MARK: - Provider settings

    var activeBaseURLString: String {
        switch provider {
        case .opencode:
            return opencodeBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        case .custom:
            return customBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        case .mock, .gemini, .openrouter:
            return provider.defaultBaseURL ?? ""
        }
    }

    var activeModelDisplay: String {
        let model = modelString.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? "No model selected" : model
    }

    var resolvedConfiguration: ProviderConfiguration {
        let model = modelString.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProviderConfiguration(
            provider: provider,
            model: model,
            baseURL: activeBaseURLString,
            apiKey: apiKey(for: provider)
        )
    }

    var activeProviderReadinessIssue: String? {
        LLMConfigurationValidator.issue(for: resolvedConfiguration)
    }

    var isActiveProviderReady: Bool {
        activeProviderReadinessIssue == nil
    }

    func setProvider(_ newProvider: LLMProvider) {
        guard newProvider != provider else { return }
        provider = newProvider
        modelString = Self.defaultModel(for: newProvider, config: config)
        syncConfigurationBox()
    }

    func resetProviderDefaults() {
        let target = config.llmProvider
        provider = target
        modelString = Self.defaultModel(for: target, config: config)
        customBaseURLString = Self.defaultBaseURL(for: .custom, config: config)
        opencodeBaseURLString = Self.defaultBaseURL(for: .opencode, config: config)
        syncConfigurationBox()
    }

    func defaultModel(for provider: LLMProvider) -> String {
        Self.defaultModel(for: provider, config: config)
    }

    func defaultBaseURL(for provider: LLMProvider) -> String {
        Self.defaultBaseURL(for: provider, config: config)
    }

    // MARK: - API keys

    func apiKey(for provider: LLMProvider) -> String? {
        guard provider.isLive else { return nil }
        if let saved = Self.normalizedKey(keychainKeys[provider] ?? "") {
            return saved
        }
        if let configured = config.apiKey(for: provider), let normalized = Self.normalizedKey(configured) {
            return normalized
        }
        return nil
    }

    func apiKeySource(for provider: LLMProvider) -> APIKeySource {
        guard provider.isLive else { return .missing }
        if keychainKeys[provider] != nil {
            return .savedInKeychain
        }
        if let configured = config.apiKey(for: provider), Self.normalizedKey(configured) != nil {
            return .environment(variable: provider.keyEnvironmentName)
        }
        return .missing
    }

    /// Saves a key for `provider` in the secret store. Passing blank removes
    /// the saved key, falling back to any `.env`/environment key.
    func saveAPIKey(_ raw: String, for provider: LLMProvider) throws {
        guard provider.isLive else { return }
        guard let value = Self.normalizedKey(raw) else {
            try removeAPIKey(for: provider)
            return
        }
        try secretStore.save(value, account: Self.keychainAccount(for: provider))
        keychainKeys[provider] = value
        savedKeyProviders = Set(keychainKeys.keys)
        syncConfigurationBox()
    }

    func removeAPIKey(for provider: LLMProvider) throws {
        guard provider.isLive else { return }
        try secretStore.delete(account: Self.keychainAccount(for: provider))
        keychainKeys.removeValue(forKey: provider)
        savedKeyProviders = Set(keychainKeys.keys)
        syncConfigurationBox()
    }

    // MARK: - Helpers

    private func syncConfigurationBox() {
        configurationBox.update(resolvedConfiguration)
    }

    private static func keychainAccount(for provider: LLMProvider) -> String {
        "provider.\(provider.rawValue)"
    }

    private static func normalizedKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func defaultModel(for provider: LLMProvider, config: AppConfig) -> String {
        guard provider != .mock else { return "" }
        if provider == config.llmProvider, let configured = config.llmModel, !configured.isEmpty {
            return configured
        }
        return provider.defaultModel
    }

    private static func defaultBaseURL(for provider: LLMProvider, config: AppConfig) -> String {
        switch provider {
        case .opencode:
            if config.llmProvider == .opencode, let configured = config.llmBaseURL, !configured.isEmpty {
                return configured
            }
            return provider.defaultBaseURL ?? ""
        case .custom:
            if config.llmProvider == .custom, let configured = config.llmBaseURL, !configured.isEmpty {
                return configured
            }
            return ""
        case .mock:
            return ""
        case .gemini, .openrouter:
            return provider.defaultBaseURL ?? ""
        }
    }
}
