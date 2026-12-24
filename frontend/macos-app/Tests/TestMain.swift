import Foundation

@main
struct TestMain {
    static func main() async {
        let exitCode = await runAllTests()
        exit(exitCode)
    }
}

@MainActor
func runAllTests() async -> Int32 {
    let runner = TestRunner()
    print("JobPilot Core tests (XCTest-free harness)")
    print("")

    print("AppConfig")
    await runAppConfigTests(runner)
    print("")

    print("ChatStreamParser")
    await runChatStreamParserTests(runner)
    print("")

    print("LiveChatService")
    await runLiveChatServiceTests(runner)
    print("")

    print("LiveToolLoop")
    await runLiveToolLoopTests(runner)
    print("")

    print("RoutedChatService")
    await runRoutedChatServiceTests(runner)
    print("")

    print("LLMProvider")
    await runLLMProviderTests(runner)
    print("")

    print("MockChatService")
    await runMockChatServiceTests(runner)
    print("")

    print("SQLiteConversationStore")
    await runSQLiteConversationStoreTests(runner)
    print("")

    print("SettingsStore")
    await runSettingsStoreTests(runner)
    print("")

    print("ProviderSettings")
    await runProviderSettingsTests(runner)
    print("")

    print("ChatSession")
    await runChatSessionTests(runner)
    print("")

    print("AppModel")
    await runAppModelTests(runner)
    print("")

    print("JobBoard")
    await runJobBoardTests(runner)
    print("")

    print("ResumeTools")
    await runResumeToolTests(runner)
    print("")

    print("ToolRuntime")
    await runToolRuntimeTests(runner)
    print("")

    print("Skills")
    await runSkillsTests(runner)
    print("")

    print("MCPConfigAndPolicy")
    await runMCPConfigAndPolicyTests(runner)
    print("")

    print("MCPClient")
    await runMCPClientTests(runner)
    print("")

    print("ToolsConfig")
    await runToolsConfigTests(runner)
    print("")

    print("DocumentText")
    await runDocumentTextTests(runner)
    print("")

    print("ToolArgumentParsing")
    await runToolArgumentParsingTests(runner)

    return runner.finish()
}
