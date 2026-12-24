import Foundation

/// Chat backends offered in Settings → Providers.
///
/// `.mock` is the built-in offline agent. Every other provider speaks the
/// OpenAI-compatible `/chat/completions` protocol, so one streaming client can
/// serve Gemini, OpenRouter, OpenCode and any custom BYOK endpoint.
enum LLMProvider: String, CaseIterable, Codable, Sendable {
    case mock
    case gemini
    case openrouter
    case opencode
    case custom

    init(configValue: String) {
        switch configValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "gemini", "google", "google-gemini":
            self = .gemini
        case "openrouter":
            self = .openrouter
        case "opencode", "opencode-go", "opencode-zen":
            self = .opencode
        case "custom", "byok", "openai-compatible", "openai_compatible":
            self = .custom
        default:
            self = .mock
        }
    }

    var isLive: Bool { self != .mock }

    var displayName: String {
        switch self {
        case .mock: return "Mock agent"
        case .gemini: return "Google Gemini"
        case .openrouter: return "OpenRouter"
        case .opencode: return "OpenCode"
        case .custom: return "Custom (BYOK)"
        }
    }

    var shortName: String {
        switch self {
        case .mock: return "Mock"
        case .gemini: return "Gemini"
        case .openrouter: return "OpenRouter"
        case .opencode: return "OpenCode"
        case .custom: return "Custom"
        }
    }

    var badge: String {
        switch self {
        case .mock: return "Offline"
        case .gemini: return "Free tier"
        case .openrouter: return "Free models"
        case .opencode: return "Go / Console"
        case .custom: return "BYOK"
        }
    }

    var subtitle: String {
        switch self {
        case .mock:
            return "Built-in demo agent with simulated streaming, /tool approvals and /fail."
        case .gemini:
            return "Free tier via Google AI Studio on Gemini's OpenAI-compatible endpoint."
        case .openrouter:
            return "Free models through openrouter/free, or any OpenRouter model slug."
        case .opencode:
            return "Your OpenCode Go or Console API key for DeepSeek, GLM, Kimi and more."
        case .custom:
            return "Any OpenAI-compatible endpoint with your own key, model and base URL."
        }
    }

    var description: String {
        switch self {
        case .mock:
            return "Replies are generated on this Mac. No API key, account or network call is needed. Try /tool to preview an approval card or /fail to preview error recovery."
        case .gemini:
            return "Create a key in Google AI Studio and paste it below. JobPilot calls Gemini's OpenAI-compatible endpoint directly from this Mac."
        case .openrouter:
            return "Create a key at openrouter.ai/keys. openrouter/free automatically routes to an available free text model; you can also enter a specific slug."
        case .opencode:
            return "Use an OpenCode Go (or Console pay-as-you-go) API key. JobPilot sends its own User-Agent and a stable x-opencode-session header for each conversation."
        case .custom:
            return "Point JobPilot at any OpenAI-compatible /chat/completions server. Great for Groq, Together, Mistral, Ollama, LM Studio or vLLM."
        }
    }

    var iconName: String {
        switch self {
        case .mock: return "sparkles"
        case .gemini: return "wand.and.stars"
        case .openrouter: return "arrow.triangle.branch"
        case .opencode: return "terminal.fill"
        case .custom: return "key.fill"
        }
    }

    /// Used when no model override is configured.
    var defaultModel: String {
        switch self {
        case .mock: return ""
        case .gemini: return "gemini-helium"
        case .openrouter: return "openrouter/free"
        case .opencode: return "deepseek-v4.1-flash"
        case .custom: return ""
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .mock, .custom:
            return []
        case .gemini:
            return [
                "gemini-helium",
                "gemini-3.8-flash",
                "gemini-3.6-flash",
                "gemini-3.5-flash-lite",
                "gemini-3.1-flash-lite"
            ]
        case .openrouter:
            return [
                "openrouter/free",
                "recursive/flint-v1.1:free",
                "z-ai/glm-5.3:free",
                "nvidia/nemotron-3.5-super-vl:free",
                "google/gemma-4-31b-it:free"
            ]
        case .opencode:
            return [
                "deepseek-v4.1-flash",
                "glm-5.3",
                "glm-5.3-flash",
                "kimi-k3",
                "minimax-m4",
                "gpt-5.6-luna",
                "claude-haiku-5-5",
                "qwen3.8-max"
            ]
        }
    }

    var defaultBaseURL: String? {
        switch self {
        case .mock, .custom:
            return nil
        case .gemini:
            return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .openrouter:
            return "https://openrouter.ai/api/v1"
        case .opencode:
            return "https://opencode.ai/inference/go/openai/v1"
        }
    }

    /// OpenCode accepts a Go endpoint (default) or a Console endpoint; custom
    /// BYOK endpoints are defined by the user.
    var allowsBaseURLEditing: Bool {
        self == .opencode || self == .custom
    }

    /// Custom endpoints (for example Ollama on localhost) may not need a key.
    var requiresAPIKey: Bool {
        switch self {
        case .gemini, .openrouter, .opencode:
            return true
        case .mock, .custom:
            return false
        }
    }

    var keyEnvironmentName: String {
        switch self {
        case .mock: return ""
        case .gemini: return "GEMINI_API_KEY"
        case .openrouter: return "OPENROUTER_API_KEY"
        case .opencode: return "OPENCODE_API_KEY"
        case .custom: return "JOBPILOT_LLM_API_KEY"
        }
    }

    var keyHelpURL: URL? {
        switch self {
        case .mock, .custom:
            return nil
        case .gemini:
            return URL(string: "https://aistudio.google.com/apikey")
        case .openrouter:
            return URL(string: "https://openrouter.ai/keys")
        case .opencode:
            return URL(string: "https://opencode.ai/console")
        }
    }

    var modelHint: String {
        switch self {
        case .mock:
            return ""
        case .gemini:
            return "Free-tier access varies by model. gemini-helium is free, and gemini-3.8-flash is free through Dec 31, 2026. Any Gemini model ID works."
        case .openrouter:
            return "openrouter/free auto-routes across free models. Any OpenRouter slug works; free models usually end with :free."
        case .opencode:
            return "A model ID from the OpenCode catalog (shown for the Go endpoint). The list changes as OpenCode adds models."
        case .custom:
            return "The model ID your endpoint expects (for example a Groq, Together, Ollama or LM Studio model)."
        }
    }
}

/// A fully resolved snapshot of what the live client should call.
struct ProviderConfiguration: Equatable, Sendable {
    let provider: LLMProvider
    let model: String
    let baseURL: String
    let apiKey: String?

    static let mock = ProviderConfiguration(provider: .mock, model: "", baseURL: "", apiKey: nil)
}

/// Small thread-safe box so the chat service can read the latest provider
/// settings from a background task without touching `SettingsStore` off the
/// main actor.
final class ProviderConfigurationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var configuration: ProviderConfiguration

    init(configuration: ProviderConfiguration) {
        self.configuration = configuration
    }

    func snapshot() -> ProviderConfiguration {
        lock.lock()
        defer { lock.unlock() }
        return configuration
    }

    func update(_ newValue: ProviderConfiguration) {
        lock.lock()
        configuration = newValue
        lock.unlock()
    }
}

enum APIKeySource: Equatable {
    case savedInKeychain
    case environment(variable: String)
    case missing
}

/// Shared validation used by the settings UI and the live client so the two can
/// never disagree about whether a request is ready to send.
enum LLMConfigurationValidator {
    static func issue(for configuration: ProviderConfiguration) -> String? {
        guard configuration.provider.isLive else { return nil }
        let provider = configuration.provider

        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty {
            return "Enter a \(provider.displayName) model name in Settings → Providers."
        }

        let key = (configuration.apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if provider.requiresAPIKey, key.isEmpty {
            return "No \(provider.displayName) API key is set. Add one in Settings → Providers, or set \(provider.keyEnvironmentName) in .env and launch with ./scripts/run.sh."
        }

        if chatCompletionsURL(baseURL: configuration.baseURL) == nil {
            return "The \(provider.displayName) base URL isn't a valid http(s) URL. Check it in Settings → Providers."
        }
        return nil
    }

    static func isValidBaseURL(_ raw: String) -> Bool {
        chatCompletionsURL(baseURL: raw) != nil
    }

    /// Accepts a base URL such as `https://openrouter.ai/api/v1` or an already
    /// complete `.../chat/completions` endpoint, and preserves any query string.
    static func chatCompletionsURL(baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed) else { return nil }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let host = components.host, !host.isEmpty else { return nil }

        var path = components.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path == "/" { path = "" }
        if !path.hasSuffix("/chat/completions") {
            path += "/chat/completions"
        }
        components.path = path
        components.fragment = nil
        return components.url
    }
}
