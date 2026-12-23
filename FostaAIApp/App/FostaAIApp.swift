import SwiftUI
import FostaCore

@main
public struct FostaAIApp: App {
    @State private var store = FostaAppStore()
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some Scene {
        WindowGroup {
            FostaRootView(store: store)
                .preferredColorScheme(store.preferredColorScheme)
                .task {
                    await store.bootstrap()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        store.platformCoordinator.scheduleBackgroundProcessingIfNeeded()
                    } else if phase == .active {
                        Task { await store.refreshAllState() }
                    }
                }
        }
    }
}

/// Adaptive iPhone (NavigationStack + slide-over Sidebar sheet) and iPad (NavigationSplitView) shell.
struct FostaRootView: View {
    @Bindable var store: FostaAppStore
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular {
            NavigationSplitView {
                ConversationSidebarView(store: store)
            } detail: {
                NavigationStack {
                    detailContent
                }
            }
        } else {
            NavigationStack {
                detailContent
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                store.isSidebarPresented = true
                            } label: {
                                Image(systemName: "sidebar.left")
                            }
                            .accessibilityLabel("Mở thanh bên")
                        }
                    }
            }
            .sheet(isPresented: $store.isSidebarPresented) {
                NavigationStack {
                    ConversationSidebarView(store: store)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Đóng") { store.isSidebarPresented = false }
                            }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch store.selectedSection {
        case .chat:
            ChatWorkspaceView(store: store)
        case .agents:
            AgentsHubView(store: store)
        case .workspace:
            CodingWorkspaceView(store: store)
        case .memory:
            MemoryCenterView(store: store)
        case .toolsAndSkills:
            ToolsAndSkillsView(store: store)
        case .settings:
            ProvidersSettingsView(store: store)
        }
    }
}
