import SwiftUI
import FostaCore

public struct ConversationSidebarView: View {
    @Bindable var store: FostaAppStore
    @State private var renamingConversation: Conversation?
    @State private var renameDraft: String = ""

    public init(store: FostaAppStore) {
        self.store = store
    }

    public var body: some View {
        List {
            Section("Không gian làm việc") {
                ForEach(FostaAppSection.allCases) { section in
                    Button {
                        store.selectedSection = section
                        store.isSidebarPresented = false
                    } label: {
                        HStack {
                            Label(section.title, systemImage: section.systemImage)
                                .foregroundStyle(store.selectedSection == section ? FostaTheme.brandPrimary : .primary)
                            Spacer()
                            if section == .agents && store.resumableRunsCount > 0 {
                                Text("\(store.resumableRunsCount)")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(FostaTheme.brandPrimary)
                                    .foregroundStyle(.white)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                }
            }

            let pinned = store.conversations.filter { $0.isPinned }
            if !pinned.isEmpty {
                Section("Đã ghim") {
                    ForEach(pinned) { conv in
                        conversationRow(conv)
                    }
                }
            }

            Section("Lịch sử trò chuyện") {
                let recents = store.conversations.filter { !$0.isPinned }
                if recents.isEmpty && pinned.isEmpty {
                    Text("Chưa có cuộc trò chuyện nào.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(recents) { conv in
                        conversationRow(conv)
                    }
                }
            }
        }
        .searchable(text: $store.searchQuery, prompt: "Tìm cuộc trò chuyện & nội dung")
        .onChange(of: store.searchQuery) { _, _ in
            Task { await store.refreshAllState() }
        }
        .navigationTitle("Fosta AI")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await store.createNewConversation()
                        store.isSidebarPresented = false
                    }
                } label: {
                    Image(systemName: "plus.bubble.fill")
                }
            }
        }
        .alert("Đổi tên cuộc trò chuyện", isPresented: Binding(
            get: { renamingConversation != nil },
            set: { if !$0 { renamingConversation = nil } }
        )) {
            TextField("Tên mới", text: $renameDraft)
            Button("Lưu") {
                if let conv = renamingConversation {
                    Task { await store.renameConversation(id: conv.id, title: renameDraft) }
                }
                renamingConversation = nil
            }
            Button("Hủy", role: .cancel) { renamingConversation = nil }
        }
    }

    private func conversationRow(_ conv: Conversation) -> some View {
        Button {
            Task {
                await store.selectConversation(conv)
                store.isSidebarPresented = false
            }
        } label: {
            HStack(spacing: 8) {
                if conv.branchedFromConversationID != nil {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.caption)
                        .foregroundStyle(FostaTheme.brandSecondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(conv.title)
                        .font(.subheadline.weight(store.selectedConversationID == conv.id ? .semibold : .regular))
                        .lineLimit(1)
                    if let modelID = conv.modelID {
                        Text(modelID)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if conv.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(FostaTheme.brandPrimary)
                }
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                Task { await store.togglePinConversation(conv) }
            } label: {
                Label(conv.isPinned ? "Bỏ ghim" : "Ghim", systemImage: conv.isPinned ? "pin.slash" : "pin")
            }
            .tint(FostaTheme.brandPrimary)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                Task { await store.deleteConversation(id: conv.id) }
            } label: {
                Label("Xóa", systemImage: "trash")
            }
            Button {
                renameDraft = conv.title
                renamingConversation = conv
            } label: {
                Label("Đổi tên", systemImage: "pencil")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button {
                Task { await store.togglePinConversation(conv) }
            } label: {
                Label(conv.isPinned ? "Bỏ ghim" : "Ghim", systemImage: conv.isPinned ? "pin.slash" : "pin")
            }
            Button {
                renameDraft = conv.title
                renamingConversation = conv
            } label: {
                Label("Đổi tên", systemImage: "pencil")
            }
            Button(role: .destructive) {
                Task { await store.deleteConversation(id: conv.id) }
            } label: {
                Label("Xóa", systemImage: "trash")
            }
        }
    }
}
