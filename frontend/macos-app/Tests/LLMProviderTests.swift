import Foundation

@MainActor
func runLLMProviderTests(_ runner: TestRunner) async {
    await runner.run("provider presets define defaults, base URLs and key variables") {
        runner.expectEqual(LLMProvider.allCases, [.mock, .gemini, .openrouter, .opencode, .custom])

        runner.expect(!LLMProvider.mock.isLive)
        runner.expectEqual(LLMProvider.mock.defaultModel, "")
        runner.expectNil(LLMProvider.mock.defaultBaseURL)
        runner.expect(!LLMProvider.mock.requiresAPIKey)
        runner.expectEqual(LLMProvider.mock.keyEnvironmentName, "")
        runner.expect(LLMProvider.mock.suggestedModels.isEmpty)
        runner.expect(!LLMProvider.mock.allowsBaseURLEditing)

        for provider in [LLMProvider.gemini, .openrouter, .opencode, .custom] {
            runner.expect(provider.isLive, "\(provider.rawValue) should be live")
            runner.expect(!provider.displayName.isEmpty)
            runner.expect(!provider.shortName.isEmpty)
            runner.expect(!provider.badge.isEmpty)
            runner.expect(!provider.subtitle.isEmpty)
            runner.expect(!provider.description.isEmpty)
            runner.expect(!provider.modelHint.isEmpty)
            runner.expect(!provider.iconName.isEmpty)
            runner.expect(!provider.keyEnvironmentName.isEmpty)
        }

        runner.expectEqual(LLMProvider.gemini.displayName, "Google Gemini")
        runner.expectEqual(LLMProvider.gemini.defaultModel, "gemini-helium")
        runner.expectEqual(LLMProvider.gemini.defaultBaseURL, "https://generativelanguage.googleapis.com/v1beta/openai")
        runner.expectEqual(LLMProvider.gemini.keyEnvironmentName, "GEMINI_API_KEY")
        runner.expect(LLMProvider.gemini.requiresAPIKey)
        runner.expect(!LLMProvider.gemini.allowsBaseURLEditing)
        runner.expect(LLMProvider.gemini.suggestedModels.contains("gemini-helium"))
        runner.expect(LLMProvider.gemini.suggestedModels.contains("gemini-3.8-flash"))
        runner.expect(LLMProvider.gemini.keyHelpURL != nil)

        runner.expectEqual(LLMProvider.openrouter.defaultModel, "openrouter/free")
        runner.expectEqual(LLMProvider.openrouter.defaultBaseURL, "https://openrouter.ai/api/v1")
        runner.expectEqual(LLMProvider.openrouter.keyEnvironmentName, "OPENROUTER_API_KEY")
        runner.expect(LLMProvider.openrouter.requiresAPIKey)
        runner.expect(!LLMProvider.openrouter.allowsBaseURLEditing)
        runner.expect(LLMProvider.openrouter.suggestedModels.contains("openrouter/free"))
        runner.expect(LLMProvider.openrouter.keyHelpURL != nil)

        runner.expectEqual(LLMProvider.opencode.defaultModel, "deepseek-v4.1-flash")
        runner.expectEqual(LLMProvider.opencode.defaultBaseURL, "https://opencode.ai/inference/go/openai/v1")
        runner.expectEqual(LLMProvider.opencode.keyEnvironmentName, "OPENCODE_API_KEY")
        runner.expect(LLMProvider.opencode.requiresAPIKey)
        runner.expect(LLMProvider.opencode.allowsBaseURLEditing)
        runner.expect(LLMProvider.opencode.suggestedModels.contains("deepseek-v4.1-flash"))
        runner.expect(LLMProvider.opencode.suggestedModels.contains("kimi-k3"))
        runner.expect(LLMProvider.opencode.keyHelpURL != nil)

        runner.expectEqual(LLMProvider.custom.defaultModel, "")
        runner.expectNil(LLMProvider.custom.defaultBaseURL)
        runner.expectEqual(LLMProvider.custom.keyEnvironmentName, "JOBPILOT_LLM_API_KEY")
        runner.expect(!LLMProvider.custom.requiresAPIKey)
        runner.expect(LLMProvider.custom.allowsBaseURLEditing)
        runner.expect(LLMProvider.custom.suggestedModels.isEmpty)
        runner.expectNil(LLMProvider.custom.keyHelpURL)
    }

    await runner.run("chatCompletionsURL normalizes base URLs and rejects invalid ones") {
        let valid: [(String, String)] = [
            (
                "https://generativelanguage.googleapis.com/v1beta/openai",
                "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
            ),
            ("https://openrouter.ai/api/v1", "https://openrouter.ai/api/v1/chat/completions"),
            (
                "https://opencode.ai/inference/go/openai/v1/",
                "https://opencode.ai/inference/go/openai/v1/chat/completions"
            ),
            ("  https://example.com/v1///  ", "https://example.com/v1/chat/completions"),
            ("https://example.com", "https://example.com/chat/completions"),
            ("https://example.com/v1/chat/completions", "https://example.com/v1/chat/completions"),
            ("https://example.com/v1/chat/completions/", "https://example.com/v1/chat/completions"),
            (
                "https://example.com/openai/v1/chat/completions?api-version=2024-06-01",
                "https://example.com/openai/v1/chat/completions?api-version=2024-06-01"
            ),
            ("https://example.com/v1?key=abc", "https://example.com/v1/chat/completions?key=abc"),
            ("http://localhost:11434/v1", "http://localhost:11434/v1/chat/completions"),
            ("https://example.com/v1#frag", "https://example.com/v1/chat/completions")
        ]
        for (raw, expected) in valid {
            let url = LLMConfigurationValidator.chatCompletionsURL(baseURL: raw)
            runner.expectEqual(url?.absoluteString, expected, "base URL \(raw)")
            runner.expect(LLMConfigurationValidator.isValidBaseURL(raw), "expected valid: \(raw)")
        }

        let invalid = [
            "",
            "   ",
            "openrouter.ai/api/v1",
            "ftp://example.com/v1",
            "ws://localhost:11434/v1",
            "http://",
            "https:///only-path",
            "not a url"
        ]
        for raw in invalid {
            runner.expectNil(LLMConfigurationValidator.chatCompletionsURL(baseURL: raw), "expected invalid: \(raw)")
            runner.expect(!LLMConfigurationValidator.isValidBaseURL(raw), "expected invalid: \(raw)")
        }
    }

    await runner.run("validator reports missing model, key and base URL") {
        runner.expectNil(LLMConfigurationValidator.issue(for: .mock))

        let noKey = ProviderConfiguration(
            provider: .gemini,
            model: "gemini-helium",
            baseURL: LLMProvider.gemini.defaultBaseURL ?? "",
            apiKey: nil
        )
        let missingKeyIssue = LLMConfigurationValidator.issue(for: noKey)
        runner.expect(missingKeyIssue?.contains("No Google Gemini API key") == true, "got \(missingKeyIssue ?? "nil")")
        runner.expect(missingKeyIssue?.contains("GEMINI_API_KEY") == true, "should mention the env variable")
        runner.expect(missingKeyIssue?.contains("Settings → Providers") == true, "should point to Settings")

        let blankKey = ProviderConfiguration(
            provider: .openrouter,
            model: "openrouter/free",
            baseURL: LLMProvider.openrouter.defaultBaseURL ?? "",
            apiKey: "   "
        )
        runner.expect(LLMConfigurationValidator.issue(for: blankKey)?.contains("No OpenRouter API key") == true)

        let ready = ProviderConfiguration(
            provider: .gemini,
            model: "gemini-helium",
            baseURL: LLMProvider.gemini.defaultBaseURL ?? "",
            apiKey: "test-key"
        )
        runner.expectNil(LLMConfigurationValidator.issue(for: ready))

        let noModel = ProviderConfiguration(
            provider: .gemini,
            model: "  ",
            baseURL: LLMProvider.gemini.defaultBaseURL ?? "",
            apiKey: "test-key"
        )
        runner.expect(LLMConfigurationValidator.issue(for: noModel)?.contains("model name") == true)

        // Custom endpoints are BYOK: the key is optional (Ollama, LM Studio).
        let localCustom = ProviderConfiguration(
            provider: .custom,
            model: "llama3",
            baseURL: "http://localhost:11434/v1",
            apiKey: nil
        )
        runner.expectNil(LLMConfigurationValidator.issue(for: localCustom))

        let customNoModel = ProviderConfiguration(
            provider: .custom,
            model: "",
            baseURL: "http://localhost:11434/v1",
            apiKey: nil
        )
        runner.expect(LLMConfigurationValidator.issue(for: customNoModel)?.contains("model name") == true)

        let customBadURL = ProviderConfiguration(
            provider: .custom,
            model: "llama3",
            baseURL: "not a url",
            apiKey: nil
        )
        runner.expect(LLMConfigurationValidator.issue(for: customBadURL)?.contains("base URL") == true)

        let opencodeBadURL = ProviderConfiguration(
            provider: .opencode,
            model: "deepseek-v4.1-flash",
            baseURL: "ftp://opencode.ai/v1",
            apiKey: "oc-key"
        )
        runner.expect(LLMConfigurationValidator.issue(for: opencodeBadURL)?.contains("base URL") == true)
    }

    await runner.run("makeURLRequest builds provider-specific OpenAI-compatible requests") {
        let conversationID = UUID()
        let history = [
            ChatMessage(conversationID: conversationID, role: .user, text: "My background is Rust.", status: .complete, sequence: 0),
            ChatMessage(conversationID: conversationID, role: .assistant, text: "Nice — let's plan.", status: .complete, sequence: 1),
            ChatMessage(conversationID: conversationID, role: .assistant, text: "   \n", status: .complete, sequence: 2),
            ChatMessage(conversationID: conversationID, role: .system, text: "Be brief.", status: .complete, sequence: 3)
        ]
        let request = ChatRequest(conversationID: conversationID, prompt: "What next?", history: history)

        // Google Gemini
        let geminiConfig = ProviderConfiguration(
            provider: .gemini,
            model: "gemini-helium",
            baseURL: LLMProvider.gemini.defaultBaseURL ?? "",
            apiKey: "gem-key"
        )
        let gemini = try LiveChatService.makeURLRequest(for: request, configuration: geminiConfig)
        runner.expectEqual(
            gemini.url?.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        )
        runner.expectEqual(gemini.httpMethod, "POST")
        runner.expectEqual(gemini.value(forHTTPHeaderField: "Content-Type"), "application/json")
        runner.expectEqual(gemini.value(forHTTPHeaderField: "Accept"), "text/event-stream, application/json")
        runner.expectEqual(gemini.value(forHTTPHeaderField: "User-Agent"), LiveChatService.userAgent)
        runner.expectEqual(gemini.value(forHTTPHeaderField: "Authorization"), "Bearer gem-key")
        runner.expectNil(gemini.value(forHTTPHeaderField: "X-Title"))
        runner.expectNil(gemini.value(forHTTPHeaderField: "x-opencode-session"))

        // OpenRouter
        let openRouterConfig = ProviderConfiguration(
            provider: .openrouter,
            model: "openrouter/free",
            baseURL: LLMProvider.openrouter.defaultBaseURL ?? "",
            apiKey: "  or-key  "
        )
        let openRouter = try LiveChatService.makeURLRequest(for: request, configuration: openRouterConfig)
        runner.expectEqual(openRouter.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        runner.expectEqual(openRouter.value(forHTTPHeaderField: "Authorization"), "Bearer or-key")
        runner.expectEqual(openRouter.value(forHTTPHeaderField: "X-Title"), "JobPilot")
        runner.expectNil(openRouter.value(forHTTPHeaderField: "x-opencode-session"))

        // OpenCode Go: stable x-opencode-session per conversation.
        let openCodeConfig = ProviderConfiguration(
            provider: .opencode,
            model: "deepseek-v4.1-flash",
            baseURL: LLMProvider.opencode.defaultBaseURL ?? "",
            apiKey: "oc-key"
        )
        let openCode = try LiveChatService.makeURLRequest(for: request, configuration: openCodeConfig)
        runner.expectEqual(
            openCode.url?.absoluteString,
            "https://opencode.ai/inference/go/openai/v1/chat/completions"
        )
        runner.expectEqual(openCode.value(forHTTPHeaderField: "Authorization"), "Bearer oc-key")
        runner.expectEqual(openCode.value(forHTTPHeaderField: "x-opencode-session"), conversationID.uuidString)
        runner.expectNil(openCode.value(forHTTPHeaderField: "X-Title"))

        // Custom BYOK without a key (for example a local Ollama server).
        let localConfig = ProviderConfiguration(
            provider: .custom,
            model: "llama3",
            baseURL: "http://localhost:11434/v1",
            apiKey: nil
        )
        let local = try LiveChatService.makeURLRequest(for: request, configuration: localConfig)
        runner.expectEqual(local.url?.absoluteString, "http://localhost:11434/v1/chat/completions")
        runner.expectNil(local.value(forHTTPHeaderField: "Authorization"))
        runner.expectNil(local.value(forHTTPHeaderField: "X-Title"))
        runner.expectNil(local.value(forHTTPHeaderField: "x-opencode-session"))

        // Custom BYOK with a key.
        let keyedCustomConfig = ProviderConfiguration(
            provider: .custom,
            model: "llama3",
            baseURL: "http://localhost:11434/v1",
            apiKey: "local-secret"
        )
        let keyedCustom = try LiveChatService.makeURLRequest(for: request, configuration: keyedCustomConfig)
        runner.expectEqual(keyedCustom.value(forHTTPHeaderField: "Authorization"), "Bearer local-secret")

        // Request body: model, stream flag and mapped messages.
        guard let bodyData = gemini.httpBody,
              let body = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any] else {
            runner.expect(false, "request should carry a JSON body")
            return
        }
        runner.expectEqual(body["model"] as? String, "gemini-helium")
        runner.expectEqual(body["stream"] as? Bool, true)
        guard let messages = body["messages"] as? [[String: String]] else {
            runner.expect(false, "body should include messages")
            return
        }
        runner.expectEqual(messages.count, 5)
        runner.expectEqual(messages[0]["role"], "system")
        runner.expectEqual(messages[0]["content"], LiveChatService.systemPrompt)
        runner.expectEqual(messages[1]["role"], "user")
        runner.expectEqual(messages[1]["content"], "My background is Rust.")
        runner.expectEqual(messages[2]["role"], "assistant")
        runner.expectEqual(messages[2]["content"], "Nice — let's plan.")
        runner.expectEqual(messages[3]["role"], "system")
        runner.expectEqual(messages[3]["content"], "Be brief.")
        runner.expectEqual(messages[4]["role"], "user")
        runner.expectEqual(messages[4]["content"], "What next?")

        // Invalid base URL is rejected before any network call.
        let brokenConfig = ProviderConfiguration(
            provider: .custom,
            model: "llama3",
            baseURL: "ftp://example.com/v1",
            apiKey: nil
        )
        do {
            _ = try LiveChatService.makeURLRequest(for: request, configuration: brokenConfig)
            runner.expect(false, "an invalid base URL should throw")
        } catch let error as LLMClientError {
            runner.expectEqual(error, .invalidResponse)
        } catch {
            runner.expect(false, "unexpected error: \(error)")
        }
    }

    await runner.run("messages map history with a system prompt and skip blank turns") {
        let conversationID = UUID()
        let history = [
            ChatMessage(conversationID: conversationID, role: .user, text: "  padded question  ", status: .complete, sequence: 0),
            ChatMessage(conversationID: conversationID, role: .assistant, text: "", status: .complete, sequence: 1),
            ChatMessage(conversationID: conversationID, role: .assistant, text: "answer", status: .complete, sequence: 2)
        ]
        let request = ChatRequest(conversationID: conversationID, prompt: "next prompt", history: history)
        let messages = LiveChatService.messages(for: request)

        runner.expectEqual(messages.count, 4)
        runner.expectEqual(messages[0], ChatCompletionMessage(role: "system", content: LiveChatService.systemPrompt))
        runner.expectEqual(messages[1], ChatCompletionMessage(role: "user", content: "  padded question  "))
        runner.expectEqual(messages[2], ChatCompletionMessage(role: "assistant", content: "answer"))
        runner.expectEqual(messages[3], ChatCompletionMessage(role: "user", content: "next prompt"))
    }

    await runner.run("userMessage maps HTTP, stream, URL and unknown errors with redaction") {
        let config = ProviderConfiguration(
            provider: .openrouter,
            model: "openrouter/free",
            baseURL: LLMProvider.openrouter.defaultBaseURL ?? "",
            apiKey: "sk-or-secret-key"
        )

        let unauthorized = LiveChatService.userMessage(
            for: LLMClientError.http(status: 401, detail: "Incorrect API key provided: sk-or-secret-key"),
            configuration: config
        )
        runner.expect(unauthorized.contains("OpenRouter rejected the API key (401)"), unauthorized)
        runner.expect(unauthorized.contains(": Incorrect API key provided: [redacted]"), unauthorized)
        runner.expect(unauthorized.contains("Check the key in Settings → Providers."), unauthorized)
        runner.expect(!unauthorized.contains("sk-or-secret-key"), "key must be redacted")

        let dotted = LiveChatService.userMessage(
            for: LLMClientError.http(status: 401, detail: "User not found."),
            configuration: config
        )
        runner.expectEqual(
            dotted,
            "OpenRouter rejected the API key (401): User not found. Check the key in Settings → Providers."
        )

        let forbidden = LiveChatService.userMessage(
            for: LLMClientError.http(status: 403, detail: "Invalid credential"),
            configuration: config
        )
        runner.expectEqual(
            forbidden,
            "OpenRouter denied access (403): Invalid credential. Check your key, plan or model access in Settings → Providers."
        )

        let notFound = LiveChatService.userMessage(
            for: LLMClientError.http(status: 404, detail: "model not found"),
            configuration: config
        )
        runner.expect(notFound.contains("returned 404: model not found"), notFound)
        runner.expect(notFound.contains("Check the model name and base URL in Settings → Providers."), notFound)

        let rateLimited = LiveChatService.userMessage(
            for: LLMClientError.http(status: 429, detail: "Rate limit exceeded"),
            configuration: config
        )
        runner.expect(rateLimited.contains("OpenRouter rate-limited this request (429): Rate limit exceeded."), rateLimited)
        runner.expect(rateLimited.contains("Retry"), rateLimited)

        let badRequest = LiveChatService.userMessage(
            for: LLMClientError.http(status: 422, detail: nil),
            configuration: config
        )
        runner.expectEqual(badRequest, "OpenRouter rejected the request (422).")

        let serverError = LiveChatService.userMessage(
            for: LLMClientError.http(status: 503, detail: "upstream overloaded"),
            configuration: config
        )
        runner.expectEqual(serverError, "OpenRouter is having trouble (HTTP 503): upstream overloaded. Try again shortly.")

        let teapot = LiveChatService.userMessage(
            for: LLMClientError.http(status: 418, detail: "teapot"),
            configuration: config
        )
        runner.expectEqual(teapot, "OpenRouter returned HTTP 418: teapot.")

        let streamFailure = LiveChatService.userMessage(
            for: LLMClientError.streamError("provider said sk-or-secret-key is bad"),
            configuration: config
        )
        runner.expectEqual(streamFailure, "OpenRouter reported an error: provider said [redacted] is bad")

        let invalid = LiveChatService.userMessage(for: LLMClientError.invalidResponse, configuration: config)
        runner.expect(invalid.contains("OpenRouter returned an unexpected response."), invalid)

        let offline = LiveChatService.userMessage(
            for: URLError(.notConnectedToInternet),
            configuration: config
        )
        runner.expectEqual(offline, "Couldn't reach OpenRouter. Check your internet connection and Retry.")

        let dns = LiveChatService.userMessage(for: URLError(.cannotFindHost), configuration: config)
        runner.expectEqual(dns, "Couldn't reach OpenRouter. Check your internet connection and Retry.")

        let timedOut = LiveChatService.userMessage(for: URLError(.timedOut), configuration: config)
        runner.expectEqual(timedOut, "OpenRouter took too long to respond. Check your connection, then Retry.")

        let unknown = LiveChatService.userMessage(
            for: NSError(domain: "JobPilotTests", code: 7),
            configuration: config
        )
        runner.expect(unknown.hasPrefix("Couldn't reach OpenRouter: "), unknown)
        runner.expect(unknown.contains("JobPilotTests"), unknown)

        let custom = ProviderConfiguration(
            provider: .custom,
            model: "llama3",
            baseURL: "http://localhost:11434/v1",
            apiKey: nil
        )
        runner.expectEqual(
            LiveChatService.redact("nothing to hide", secret: nil),
            "nothing to hide"
        )
        runner.expectEqual(
            LiveChatService.redact("token abc123 here", secret: "  abc123  "),
            "token [redacted] here"
        )
        runner.expect(
            LiveChatService.userMessage(for: LLMClientError.invalidResponse, configuration: custom)
                .hasPrefix("Custom (BYOK) returned an unexpected response."),
            "error text should use the provider display name"
        )
    }

    await runner.run("APIErrorParser extracts friendly messages from common error shapes") {
        func message(_ json: String) -> String? {
            APIErrorParser.message(from: Data(json.utf8))
        }

        runner.expectEqual(message(#"{"error":{"message":"Invalid credential"}}"#), "Invalid credential")
        runner.expectEqual(message(#"{"error":{"type":"authentication_error"}}"#), "authentication_error")
        runner.expectEqual(message(#"{"error":{"code":429,"message":"  Too   many\nrequests  "}}"#), "Too many requests")
        runner.expectEqual(message(#"{"error":{"code":"rate_limited"}}"#), "rate_limited")
        runner.expectEqual(message(#"{"error":"plain failure"}"#), "plain failure")
        runner.expectEqual(message(#"{"message":"nested message"}"#), "nested message")
        runner.expectEqual(message(#"{"detail":"detail text"}"#), "detail text")
        runner.expectEqual(message(#"{"error_description":"description text"}"#), "description text")
        runner.expectNil(message(#"{"error":{}}"#))
        runner.expectNil(message(#"{"error":{"code":null}}"#))
        runner.expectNil(message("not json"))
        runner.expectNil(message("{}"))
        runner.expectNil(APIErrorParser.message(from: Data()))

        let html = APIErrorParser.plainText(from: Data("<html><body><h1>403 Forbidden</h1></body></html>".utf8))
        runner.expectEqual(html, "403 Forbidden")

        runner.expectEqual(
            APIErrorParser.sanitize("line one\n   line two\tline three"),
            "line one line two line three"
        )
        let long = APIErrorParser.sanitize(String(repeating: "a", count: 400), limit: 50)
        runner.expectEqual(long.count, 51)
        runner.expect(long.hasSuffix("…"), "long messages should be truncated with an ellipsis")
    }
}
