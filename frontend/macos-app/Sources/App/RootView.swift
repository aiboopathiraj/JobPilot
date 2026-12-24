import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationView {
            SidebarView()
            ChatContainerView()
        }
        .navigationViewStyle(.columns)
        .task {
            await model.bootstrap()
        }
    }
}

struct ChatContainerView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if let session = model.selectedSession {
                ChatView(session: session)
                    .id(session.conversationID)
            } else {
                ChatEmptyStateView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(JPTheme.chatBackground)
    }
}
