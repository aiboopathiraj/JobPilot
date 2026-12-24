import SwiftUI

enum SettingsTab: Hashable {
    case general
    case providers
    case tools
    case connection
    case about
}

struct SettingsView: View {
    let config: AppConfig
    let toolRuntime: ToolRuntime?
    @State private var selectedTab: SettingsTab = .general

    init(config: AppConfig, toolRuntime: ToolRuntime? = nil) {
        self.config = config
        self.toolRuntime = toolRuntime
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsTab()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            ProvidersSettingsTab()
                .tabItem { Label("Providers", systemImage: "sparkles") }
                .tag(SettingsTab.providers)
            ToolsSettingsTab(runtime: toolRuntime)
                .tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }
                .tag(SettingsTab.tools)
            ConnectionSettingsTab(config: config)
                .tabItem { Label("Connection", systemImage: "network") }
                .tag(SettingsTab.connection)
            AboutSettingsTab(config: config)
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(SettingsTab.about)
        }
        .frame(width: 660, height: 560)
    }
}

// MARK: - General

struct GeneralSettingsTab: View {
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsHeader(
                    icon: "gearshape.fill",
                    title: "General",
                    subtitle: "How JobPilot behaves on this Mac."
                )

                SettingsCard {
                    Toggle(isOn: $settings.confirmBeforeDelete) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Confirm before deleting conversations")
                                .font(.system(size: 13, weight: .medium))
                            Text("Ask first before removing a conversation and its messages from this Mac.")
                                .font(.system(size: 11.5))
                                .foregroundColor(JPTheme.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                }

                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionLabel("KEYBOARD SHORTCUTS")
                        shortcutRow("New conversation", "⌘N")
                        Divider()
                        shortcutRow("Send message from the composer", "⌘↩")
                        Divider()
                        shortcutRow("Stop the active response", "⌘.")
                        Divider()
                        shortcutRow("Open Settings", "⌘,")
                        Divider()
                        shortcutRow("Insert a line break in the composer", "Return")
                    }
                }

                SettingsCard {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "internaldrive.fill")
                            .font(.system(size: 13))
                            .foregroundColor(JPTheme.accent)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Local storage & privacy")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("Conversations, messages and tool-call state are saved in SQLite on this Mac. The mock agent makes no network calls; live providers only receive prompts after you select one in Providers. Saved API keys live in the login Keychain.")
                                .font(.system(size: 11.5))
                                .foregroundColor(JPTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(24)
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.7)
            .foregroundColor(JPTheme.tertiaryText)
    }

    private func shortcutRow(_ title: String, _ keys: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12.5))
            Spacer(minLength: 8)
            Text(keys)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .foregroundColor(JPTheme.secondaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(JPTheme.hairline, lineWidth: 1)
                )
        }
    }
}

// MARK: - Providers

struct ProvidersSettingsTab: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var keyDraft = ""
    @State private var keyMessage: String?
    @State private var keyError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsHeader(
                    icon: "sparkles",
                    title: "AI Provider",
                    subtitle: "Use free models, bring your own key, or stay offline with the mock agent."
                )

                SettingsCard {
                    VStack(alignment: .leading, spacing: 6) {
                        sectionLabel("PROVIDER")
                        ForEach(LLMProvider.allCases, id: \.self) { provider in
                            providerRow(provider)
                            if provider != LLMProvider.allCases.last {
                                Divider().padding(.leading, 38)
                            }
                        }
                    }
                }

                if settings.provider == .mock {
                    mockCard
                } else {
                    activeProviderCard
                }

                HStack(alignment: .center, spacing: 10) {
                    Text(envDefaultsSummary)
                        .font(.system(size: 10.5))
                        .foregroundColor(JPTheme.tertiaryText)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button("Reset provider to .env defaults") {
                        settings.resetProviderDefaults()
                        resetKeyEntry()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 2)
            }
            .padding(24)
        }
        .onChange(of: settings.provider) { _ in
            resetKeyEntry()
        }
    }

    // MARK: Provider picker

    private func providerRow(_ provider: LLMProvider) -> some View {
        let selected = settings.provider == provider
        return Button {
            settings.setProvider(provider)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill((selected ? JPTheme.accent : JPTheme.secondaryText).opacity(0.12))
                        .frame(width: 28, height: 28)
                    Image(systemName: provider.iconName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(selected ? JPTheme.accent : JPTheme.secondaryText)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(provider.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.primary)
                        Text(provider.badge)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(selected ? JPTheme.accent : JPTheme.secondaryText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule().fill((selected ? JPTheme.accent : JPTheme.secondaryText).opacity(0.10))
                            )
                    }
                    Text(provider.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(selected ? JPTheme.accent : JPTheme.tertiaryText)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(provider.displayName) provider")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Cards

    private var mockCard: some View {
        SettingsCard {
            HStack(alignment: .top, spacing: 11) {
                ZStack {
                    Circle()
                        .fill(JPTheme.success.opacity(0.14))
                        .frame(width: 32, height: 32)
                    Image(systemName: "bolt.horizontal.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(JPTheme.success)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Mock agent is active")
                            .font(.system(size: 13, weight: .semibold))
                        StatusPill(text: "Offline", icon: "checkmark.circle.fill", tint: JPTheme.success)
                    }
                    Text("No API key or network call is needed. The mock agent streams scripted replies and demonstrates /tool approvals, /fail recovery, Stop and Retry.")
                        .font(.system(size: 11.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Choose another provider above whenever you want to chat with a real model.")
                        .font(.system(size: 11.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var activeProviderCard: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    Text(settings.provider.displayName)
                        .font(.system(size: 14, weight: .semibold))
                    readinessPill
                    Spacer(minLength: 8)
                }
                Text(settings.provider.description)
                    .font(.system(size: 11.5))
                    .foregroundColor(JPTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if let issue = settings.activeProviderReadinessIssue {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(JPTheme.warning)
                            .padding(.top, 1)
                        Text(issue)
                            .font(.system(size: 11.5))
                            .foregroundColor(JPTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(JPTheme.warning.opacity(0.10))
                    )
                }

                Divider()
                modelSection
                if settings.provider.allowsBaseURLEditing {
                    baseURLSection
                }
                Divider()
                apiKeySection
            }
        }
    }

    private var readinessPill: some View {
        let ready = settings.isActiveProviderReady
        return StatusPill(
            text: ready ? "Ready to chat" : "Setup needed",
            icon: ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            tint: ready ? JPTheme.success : JPTheme.warning
        )
    }

    // MARK: Model and base URL

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                Text("Model")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 8)
                if !settings.provider.suggestedModels.isEmpty {
                    Menu {
                        ForEach(settings.provider.suggestedModels, id: \.self) { suggestion in
                            Button(suggestion) {
                                settings.modelString = suggestion
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Suggested models")
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(JPTheme.accent)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            TextField(modelPlaceholder, text: $settings.modelString)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12.5, design: .monospaced))
            Text(settings.provider.modelHint)
                .font(.system(size: 10.5))
                .foregroundColor(JPTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var modelPlaceholder: String {
        settings.provider.defaultModel.isEmpty ? "model-id" : settings.provider.defaultModel
    }

    private var baseURLBinding: Binding<String> {
        Binding(
            get: {
                settings.provider == .opencode
                    ? settings.opencodeBaseURLString
                    : settings.customBaseURLString
            },
            set: { newValue in
                if settings.provider == .opencode {
                    settings.opencodeBaseURLString = newValue
                } else {
                    settings.customBaseURLString = newValue
                }
            }
        )
    }

    private var baseURLSection: some View {
        let binding = baseURLBinding
        let valid = LLMConfigurationValidator.isValidBaseURL(binding.wrappedValue)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                Text("Base URL")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Image(systemName: valid ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(valid ? JPTheme.success : JPTheme.warning)
                    Text(valid ? "Endpoint looks valid" : "Check URL")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(valid ? JPTheme.secondaryText : JPTheme.warning)
                }
            }
            TextField(baseURLPlaceholder, text: binding)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
            Text(baseURLHint)
                .font(.system(size: 10.5))
                .foregroundColor(JPTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var baseURLPlaceholder: String {
        switch settings.provider {
        case .opencode: return "https://opencode.ai/inference/go/openai/v1"
        case .custom: return "https://api.groq.com/openai/v1"
        default: return ""
        }
    }

    private var baseURLHint: String {
        switch settings.provider {
        case .opencode:
            return "Go plan (default): https://opencode.ai/inference/go/openai/v1 · Console pay-as-you-go: https://opencode.ai/inference/openai/v1"
        case .custom:
            return "Any OpenAI-compatible base URL. /chat/completions is appended automatically if it isn't already included."
        default:
            return ""
        }
    }

    // MARK: API key

    @ViewBuilder
    private var apiKeySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(settings.provider.requiresAPIKey ? "API key" : "API key (optional)")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 8)
                Text("BYOK")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.4)
                    .foregroundColor(JPTheme.tertiaryText)
            }

            keySourceRow

            HStack(spacing: 8) {
                SecureField(keyFieldPlaceholder, text: $keyDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, design: .monospaced))
                    .onSubmit { saveKey() }
                Button("Save key") {
                    saveKey()
                }
                .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Save this key in the macOS login Keychain")
            }

            if let keyMessage = keyMessage {
                Label(keyMessage, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(JPTheme.success)
            }
            if let keyError = keyError {
                Label(keyError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(JPTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .center, spacing: 8) {
                if let url = settings.provider.keyHelpURL {
                    Link("Get a \(settings.provider.shortName) key ↗", destination: url)
                        .font(.system(size: 11, weight: .medium))
                }
                Spacer(minLength: 8)
                Label("Login Keychain · never bundled", systemImage: "lock.fill")
                    .font(.system(size: 10.5))
                    .foregroundColor(JPTheme.tertiaryText)
            }
            .padding(.top, 1)
        }
    }

    private var keyFieldPlaceholder: String {
        settings.provider.requiresAPIKey
            ? "Paste \(settings.provider.shortName) API key"
            : "Paste API key (optional)"
    }

    @ViewBuilder
    private var keySourceRow: some View {
        switch settings.apiKeySource(for: settings.provider) {
        case .savedInKeychain:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 12))
                    .foregroundColor(JPTheme.success)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("API key saved in the macOS Keychain")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Overrides \(settings.provider.keyEnvironmentName) from .env or the environment. The key is never shown again.")
                        .font(.system(size: 10.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Remove") {
                    removeKey()
                }
                .controlSize(.small)
                .help("Remove the saved key and fall back to .env / environment")
            }
        case .environment(let variable):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(JPTheme.success)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Using \(variable) from .env / environment")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Paste a key below to save an override in the Keychain for this Mac.")
                        .font(.system(size: 10.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .missing:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: settings.provider.requiresAPIKey ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(settings.provider.requiresAPIKey ? JPTheme.warning : JPTheme.secondaryText)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(missingKeyTitle)
                        .font(.system(size: 12, weight: .semibold))
                    Text(missingKeyHint)
                        .font(.system(size: 10.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var missingKeyTitle: String {
        if settings.provider.requiresAPIKey {
            return "No API key set — required for \(settings.provider.shortName)"
        }
        return "No API key set — optional for this provider"
    }

    private var missingKeyHint: String {
        if settings.provider.requiresAPIKey {
            return "Paste a key below, or add \(settings.provider.keyEnvironmentName)=… to .env and launch with ./scripts/run.sh."
        }
        return "Local endpoints such as Ollama or LM Studio often need no key. Add one below if your server requires it."
    }

    private var envDefaultsSummary: String {
        let provider = settings.config.llmProvider
        let model = settings.defaultModel(for: provider)
        let suffix = model.isEmpty ? "" : " · \(model)"
        return "Defaults from .env: \(provider.displayName)\(suffix). Saved keys are kept when you reset."
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.7)
            .foregroundColor(JPTheme.tertiaryText)
    }

    private func resetKeyEntry() {
        keyDraft = ""
        keyMessage = nil
        keyError = nil
    }

    private func saveKey() {
        let provider = settings.provider
        let draft = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return }
        do {
            try settings.saveAPIKey(draft, for: provider)
            keyDraft = ""
            keyError = nil
            keyMessage = "Key saved to the macOS Keychain."
        } catch {
            keyMessage = nil
            keyError = error.localizedDescription
        }
    }

    private func removeKey() {
        let provider = settings.provider
        do {
            try settings.removeAPIKey(for: provider)
            keyDraft = ""
            keyError = nil
            keyMessage = "Saved key removed."
        } catch {
            keyMessage = nil
            keyError = error.localizedDescription
        }
    }
}

// MARK: - Connection

struct ConnectionSettingsTab: View {
    let config: AppConfig
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsHeader(
                    icon: "network",
                    title: "Connection",
                    subtitle: "Chat providers are configured under Providers; these addresses are for the planned backend."
                )

                providerStatusCard

                if !config.isMockMode {
                    SettingsCard(border: JPTheme.warning.opacity(0.45)) {
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundColor(JPTheme.warning)
                                .padding(.top, 1)
                            Text("JOBPILOT_MODE is set to \"\(config.mode)\" in .env. The Python/LangGraph backend is planned for Phase 2; chat uses the provider selected in Providers, and the addresses below are never contacted.")
                                .font(.system(size: 11.5))
                                .foregroundColor(JPTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        fieldLabel(
                            "Backend base URL (future orchestrator)",
                            isValid: settings.hasValidBackendURL,
                            hint: "Stored for the planned Python/LangGraph service. Live chat providers do not use this URL. Example: http://127.0.0.1:8000"
                        )
                        TextField("http://127.0.0.1:8000", text: $settings.backendURLString)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))

                        fieldLabel(
                            "WebSocket URL (future orchestrator)",
                            isValid: settings.hasValidWebSocketURL,
                            hint: "Stored for planned streaming run events. Live chat providers do not use this URL. Example: ws://127.0.0.1:8000/ws"
                        )
                        .padding(.top, 4)
                        TextField("ws://127.0.0.1:8000/ws", text: $settings.webSocketURLString)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                    }
                }

                HStack(alignment: .center, spacing: 10) {
                    Text("Defaults from .env: \(config.backendBaseURL) · \(config.webSocketURL)")
                        .font(.system(size: 10.5))
                        .foregroundColor(JPTheme.tertiaryText)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button("Reset to .env defaults") {
                        settings.resetConnectionDefaults()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 2)
            }
            .padding(24)
        }
    }

    private var providerStatusCard: some View {
        let isMock = settings.provider == .mock
        let ready = settings.isActiveProviderReady
        let tint: Color = isMock ? JPTheme.success : (ready ? JPTheme.success : JPTheme.warning)
        return SettingsCard {
            HStack(alignment: .top, spacing: 11) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.14))
                        .frame(width: 32, height: 32)
                    Image(systemName: isMock ? "bolt.horizontal.circle.fill" : settings.provider.iconName)
                        .font(.system(size: 15))
                        .foregroundColor(tint)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(isMock ? "Mock agent is active" : "\(settings.provider.displayName) is selected")
                            .font(.system(size: 13, weight: .semibold))
                        StatusPill(
                            text: isMock ? "No network calls" : (ready ? "Live chat" : "Setup needed"),
                            tint: tint
                        )
                    }
                    Text(providerStatusCopy(isMock: isMock, ready: ready))
                        .font(.system(size: 11.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func providerStatusCopy(isMock: Bool, ready: Bool) -> String {
        if isMock {
            return "Replies are generated locally by the mock agent. Switch to Gemini, OpenRouter, OpenCode or a custom endpoint in Providers whenever you want a real model."
        }
        if ready {
            return "Chat requests go directly from this Mac to \(settings.provider.displayName) using \(settings.activeModelDisplay). The backend URLs below are not involved."
        }
        let issue = settings.activeProviderReadinessIssue ?? "Finish provider setup in Providers."
        return "The selected provider needs attention: \(issue) You can fix it in the Providers tab."
    }

    private func fieldLabel(_ title: String, isValid: Bool, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 8)
                Image(systemName: isValid ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(isValid ? JPTheme.success : JPTheme.warning)
                Text(isValid ? "Looks valid" : "Check URL")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(isValid ? JPTheme.secondaryText : JPTheme.warning)
            }
            Text(hint)
                .font(.system(size: 10.5))
                .foregroundColor(JPTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Tools

struct ToolsSettingsTab: View {
    let runtime: ToolRuntime?
    @EnvironmentObject private var settings: SettingsStore
    @State private var snapshot: ToolsRuntimeSnapshot?
    @State private var refreshing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsHeader(
                    icon: "wrench.and.screwdriver.fill",
                    title: "Tools & Skills",
                    subtitle: "Live tool calling for chat providers, with approval cards before anything writes or submits."
                )

                SettingsCard {
                    Toggle(isOn: $settings.toolsEnabled) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Enable tools for live providers")
                                .font(.system(size: 13, weight: .medium))
                            Text("Read-only tools (search_jobs, get_job, tailor_resume, load_skill, read-only MCP) run automatically. prepare_application, submit_application and non-read-only MCP tools always ask for Approve once. The mock agent keeps its /tool demo and makes no network calls.")
                                .font(.system(size: 11.5))
                                .foregroundColor(JPTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch)
                }

                if let snapshot = snapshot {
                    builtInSection(snapshot)
                    skillsSection(snapshot)
                    mcpSection(snapshot)
                    filesSection(snapshot)
                } else {
                    SettingsCard {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Checking tools…")
                                .font(.system(size: 12))
                                .foregroundColor(JPTheme.secondaryText)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await refresh(forceMCP: false) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(refreshing)
                    Button {
                        Task { await refresh(forceMCP: true) }
                    } label: {
                        Label("Reconnect MCP", systemImage: "network")
                    }
                    .controlSize(.small)
                    .disabled(refreshing || runtime == nil)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 2)
            }
            .padding(24)
        }
        .onAppear {
            Task { await refresh(forceMCP: false) }
        }
    }

    // MARK: Sections

    private func builtInSection(_ snapshot: ToolsRuntimeSnapshot) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    sectionLabel("BUILT-IN TOOLS")
                    Spacer(minLength: 8)
                    StatusPill(
                        text: settings.toolsEnabled ? "Enabled" : "Off",
                        icon: settings.toolsEnabled ? "checkmark.circle.fill" : "pause.circle.fill",
                        tint: settings.toolsEnabled ? JPTheme.success : JPTheme.secondaryText
                    )
                }
                ForEach(snapshot.builtInTools, id: \.name) { tool in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: toolIcon(tool.name))
                            .font(.system(size: 11.5))
                            .foregroundColor(JPTheme.accent)
                            .frame(width: 18)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(tool.name)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                approvalBadge(tool)
                            }
                            Text(tool.description)
                                .font(.system(size: 10.5))
                                .foregroundColor(JPTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if tool.name != snapshot.builtInTools.last?.name { Divider() }
                }
            }
        }
    }

    private func skillsSection(_ snapshot: ToolsRuntimeSnapshot) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                sectionLabel("SKILLS")
                if snapshot.skillNames.isEmpty {
                    Text("No skills loaded. Expected skills/job-search/SKILL.md under \(snapshot.skillsDirectory).")
                        .font(.system(size: 11.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(snapshot.skillNames, id: \.self) { name in
                        HStack(spacing: 8) {
                            Image(systemName: "book.closed.fill")
                                .font(.system(size: 11))
                                .foregroundColor(JPTheme.accentSecondary)
                            Text(name)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            Spacer(minLength: 8)
                            Text("type /skill \(name)")
                                .font(.system(size: 10.5))
                                .foregroundColor(JPTheme.tertiaryText)
                        }
                    }
                }
                Text("Folder: \(snapshot.skillsDirectory)")
                    .font(.system(size: 10))
                    .foregroundColor(JPTheme.tertiaryText)
                    .textSelection(.enabled)
            }
        }
    }

    private func mcpSection(_ snapshot: ToolsRuntimeSnapshot) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    sectionLabel("MCP SERVERS")
                    Spacer(minLength: 8)
                    Text(snapshot.mcpSourcePath ?? "No mcp.json configured")
                        .font(.system(size: 10))
                        .foregroundColor(JPTheme.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let error = snapshot.mcpConfigError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(JPTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if snapshot.mcpServers.isEmpty {
                    Text("Optional. Copy mcp.example.json to mcp.json (or set JOBPILOT_MCP_CONFIG) to add stdio or HTTP MCP servers. Write or destructive MCP tools always ask for Approve once.")
                        .font(.system(size: 11.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(snapshot.mcpServers) { server in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(server.name)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                serverPill(server)
                                Spacer(minLength: 8)
                                Text(server.transportLabel)
                                    .font(.system(size: 10))
                                    .foregroundColor(JPTheme.tertiaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            if case .failed(let message) = server.state {
                                Text(message)
                                    .font(.system(size: 10.5))
                                    .foregroundColor(JPTheme.warning)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(server.tools, id: \.exposedName) { tool in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(tool.exposedName)
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .foregroundColor(JPTheme.secondaryText)
                                    Text(tool.readOnly ? "auto · read-only" : (tool.risk == .high ? "Approve once · high risk" : "Approve once"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundColor(tool.readOnly ? JPTheme.success : JPTheme.warning)
                                }
                            }
                        }
                        if server.id != snapshot.mcpServers.last?.id { Divider() }
                    }
                }
            }
        }
    }

    private func filesSection(_ snapshot: ToolsRuntimeSnapshot) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 7) {
                sectionLabel("RESUME, PACKAGES & SUBMIT")
                statusRow(
                    "Resume",
                    snapshot.resume.found ? snapshot.resume.label : "Not found",
                    ok: snapshot.resume.found
                )
                if !snapshot.resume.found {
                    Text(snapshot.resume.label)
                        .font(.system(size: 10.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Divider()
                statusRow("Application packages", snapshot.applicationsDirectory, ok: true, caption: true)
                Divider()
                statusRow(
                    "Submit endpoint",
                    snapshot.submitEndpointLabel,
                    ok: snapshot.submitIssue == nil
                )
                if let issue = snapshot.submitIssue {
                    Text("\(issue). Packages stay local; add JOBPILOT_SUBMIT_ENDPOINT=https://… to .env and relaunch to enable submit_application.")
                        .font(.system(size: 10.5))
                        .foregroundColor(JPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if snapshot.submitTokenConfigured {
                    Text("Submit token is configured (runtime only, never shown or bundled).")
                        .font(.system(size: 10.5))
                        .foregroundColor(JPTheme.secondaryText)
                }
            }
        }
    }

    // MARK: Small pieces

    private func statusRow(_ label: String, _ value: String, ok: Bool, caption: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundColor(ok ? JPTheme.success : JPTheme.warning)
                .padding(.top, 1)
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .frame(width: 128, alignment: .leading)
            Text(value)
                .font(.system(size: caption ? 10 : 11, design: .monospaced))
                .foregroundColor(JPTheme.secondaryText)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func approvalBadge(_ tool: ToolDefinition) -> some View {
        let needs = tool.requiresApproval
        return Text(needs ? "Approve once · \(tool.risk.rawValue) risk" : "Auto · read-only")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundColor(needs ? (tool.risk == .high ? JPTheme.danger : JPTheme.warning) : JPTheme.success)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                Capsule().fill((needs ? (tool.risk == .high ? JPTheme.danger : JPTheme.warning) : JPTheme.success).opacity(0.12))
            )
    }

    private func serverPill(_ server: MCPServerStatus) -> some View {
        switch server.state {
        case .connected:
            return StatusPill(text: "Connected · \(server.toolCount) tool\(server.toolCount == 1 ? "" : "s")", icon: "checkmark.circle.fill", tint: JPTheme.success)
        case .failed:
            return StatusPill(text: "Failed", icon: "exclamationmark.triangle.fill", tint: JPTheme.warning)
        case .disabled:
            return StatusPill(text: "Disabled", icon: "pause.circle.fill", tint: JPTheme.secondaryText)
        case .notConnected:
            return StatusPill(text: "Not connected", icon: "circle.dashed", tint: JPTheme.secondaryText)
        }
    }

    private func toolIcon(_ name: String) -> String {
        switch name {
        case "search_jobs": return "magnifyingglass"
        case "get_job": return "doc.text.magnifyingglass"
        case "tailor_resume": return "doc.text"
        case "prepare_application": return "folder.badge.plus"
        case "submit_application": return "paperplane.fill"
        default: return "wrench"
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.7)
            .foregroundColor(JPTheme.tertiaryText)
    }

    private func refresh(forceMCP: Bool) async {
        guard let runtime = runtime else { return }
        await MainActor.run { refreshing = true }
        if forceMCP {
            await runtime.refreshMCP()
        }
        let updated = await runtime.snapshot()
        await MainActor.run {
            snapshot = updated
            refreshing = false
        }
    }
}

// MARK: - About

struct AboutSettingsTab: View {
    let config: AppConfig

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                BrandMark(size: 56)
                    .padding(.top, 8)
                VStack(spacing: 4) {
                    Text("JobPilot")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("Phase 1 · Version 0.3.0 (3)")
                        .font(.system(size: 11.5))
                        .foregroundColor(JPTheme.secondaryText)
                }
                Text("A local-first macOS workspace for job search and applications, with streaming chat from free or bring-your-own-key providers, live job-search tools, MCP and explicit approval before anything sensitive runs.")
                    .font(.system(size: 12.5))
                    .foregroundColor(JPTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .frame(maxWidth: 450)

                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        aboutRow("Frontend", "SwiftUI · Swift 5.7 · macOS 12+")
                        Divider()
                        aboutRow("Chat", "Mock, Google Gemini, OpenRouter, OpenCode, custom BYOK")
                        Divider()
                        aboutRow("Agent", "Offline mock agent · live tool calling with Gemini, OpenRouter, OpenCode, custom BYOK")
                        Divider()
                        aboutRow("Tools", "Job search (Remotive + Arbeitnow), resume tailoring, application packages, MCP (stdio + HTTP), skills")
                        Divider()
                        aboutRow("Storage", "SQLite locally · API keys in the macOS Keychain")
                    }
                }
                .padding(.top, 4)

                Text("Configured .env default: \(config.llmProvider.displayName) · mode: \(config.mode) · mock chunk delay: \(config.mockChunkDelayMilliseconds) ms")
                    .font(.system(size: 10.5))
                    .foregroundColor(JPTheme.tertiaryText)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private func aboutRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(JPTheme.secondaryText)
                .frame(width: 70, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Shared building blocks

struct SettingsHeader: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(JPTheme.accent.opacity(0.11))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(JPTheme.accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(JPTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

struct SettingsCard<Content: View>: View {
    let border: Color
    let content: Content

    init(border: Color = JPTheme.hairline, @ViewBuilder content: () -> Content) {
        self.border = border
        self.content = content()
    }

    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground(radius: 12, fill: Color(nsColor: .controlBackgroundColor), stroke: border)
    }
}
