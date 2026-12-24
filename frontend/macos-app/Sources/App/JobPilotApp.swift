import SwiftUI

@main
struct JobPilotApp: App {
    @StateObject private var model: AppModel
    @StateObject private var settings: SettingsStore
    private let config: AppConfig
    private let toolRuntime: ToolRuntime

    init() {
        let environment = AppEnvironment.make()
        self.config = environment.config
        self.toolRuntime = environment.toolRuntime
        _settings = StateObject(wrappedValue: environment.settings)
        _model = StateObject(wrappedValue: environment.makeModel())
    }

    var body: some Scene {
        WindowGroup("JobPilot") {
            RootView()
                .environmentObject(model)
                .environmentObject(settings)
                .frame(minWidth: 900, minHeight: 600)
        }
        .commands {
            JobPilotCommands(model: model)
        }

        Settings {
            SettingsView(config: config, toolRuntime: toolRuntime)
                .environmentObject(settings)
                .environmentObject(model)
        }
    }
}

struct JobPilotCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Conversation") {
                Task { await model.createConversation() }
            }
            .keyboardShortcut("n", modifiers: .command)
        }
    }
}
