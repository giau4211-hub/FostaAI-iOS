import SwiftUI
import FostaCore

public struct MemoryCenterView: View {
    @Bindable var store: FostaAppStore
    @State private var selectedScope: MemoryScope? = nil
    @State private var searchText: String = ""
    @State private var editingItem: MemoryItem?
    @State private var isAddingMemory = false

    public init(store: FostaAppStore) {
        self.store = store
    }

    private var filteredMemories: [MemoryItem] {
        store.memories.filter { item in
            let matchesScope = selectedScope == nil || item.scope == selectedScope
            let matchesSearch = searchText.isEmpty ||
                item.title.localizedCaseInsensitiveContains(searchText) ||
                item.content.localizedCaseInsensitiveContains(searchText)
            return matchesScope && matchesSearch
        }
    }

    public var body: some View {
        List {
            Section {
                Toggle("Kích hoạt Hệ thống Bộ nhớ dài hạn", isOn: Binding(
                    get: { store.isMemoryEnabled },
                    set: { newVal in
                        Task {
                            try? await store.container.memoryEngine.setGlobalEnabled(newVal)
                            await store.refreshAllState()
                        }
                    }
                ))
            } footer: {
                Text("AI chỉ truy xuất các mục bộ nhớ liên quan nhất (Hybrid Semantic + FTS5) thay vì gửi toàn bộ lịch sử trò chuyện.")
            }

            Section("Lọc theo loại bộ nhớ") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        scopeChip(title: "Tất cả", scope: nil)
                        ForEach(MemoryScope.allCases) { scope in
                            scopeChip(title: scope.displayName, scope: scope)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("Các mục bộ nhớ (\(filteredMemories.count))") {
                if filteredMemories.isEmpty {
                    Text("Chưa có mục bộ nhớ nào phù hợp.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredMemories) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { item.isEnabled },
                                set: { enabled in
                                    Task {
                                        try? await store.container.memoryEngine.toggleMemory(id: item.id, isEnabled: enabled)
                                        await store.refreshAllState()
                                    }
                                }
                            ))
                            .labelsHidden()

                            Button {
                                editingItem = item
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(item.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text(item.scope.displayName)
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(FostaTheme.brandPrimary.opacity(0.15))
                                            .foregroundStyle(FostaTheme.brandPrimary)
                                            .clipShape(Capsule())
                                    }
                                    Text(item.content)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                Task {
                                    try? await store.container.memoryEngine.deleteMemory(id: item.id)
                                    await store.refreshAllState()
                                }
                            } label: { Label("Xóa", systemImage: "trash") }
                        }
                    }
                }
            }

            Section("Tài liệu đã lập chỉ mục (\(store.documents.count))") {
                if store.documents.isEmpty {
                    Text("Chưa nhập tài liệu nào. Đính kèm tệp trong Chat để lập chỉ mục tìm kiếm.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.documents) { doc in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(doc.filename).font(.subheadline.weight(.medium))
                                Spacer()
                                Text("\(doc.chunkCount) đoạn")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(doc.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                Task {
                                    try? await store.container.fileEngine.deleteDocument(id: doc.id)
                                    await store.refreshAllState()
                                }
                            } label: { Label("Xóa", systemImage: "trash") }
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Tìm trong bộ nhớ")
        .navigationTitle("Bộ nhớ & Tri thức")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isAddingMemory = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $isAddingMemory) {
            MemoryEditorSheet(existing: nil) { item in
                Task {
                    try? await store.container.memoryEngine.upsert(item)
                    await store.refreshAllState()
                }
            }
        }
        .sheet(item: $editingItem) { existing in
            MemoryEditorSheet(existing: existing) { item in
                Task {
                    try? await store.container.memoryEngine.upsert(item)
                    await store.refreshAllState()
                }
            }
        }
    }

    private func scopeChip(title: String, scope: MemoryScope?) -> some View {
        let isSelected = selectedScope == scope
        return Button {
            selectedScope = scope
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? FostaTheme.brandPrimary : Color.secondary.opacity(0.15))
                .foregroundStyle(isSelected ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct MemoryEditorSheet: View {
    let existing: MemoryItem?
    let onSave: (MemoryItem) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var scope: MemoryScope = .longTerm
    @State private var title: String = ""
    @State private var content: String = ""
    @State private var importance: Double = 0.8

    var body: some View {
        NavigationStack {
            Form {
                Picker("Loại bộ nhớ", selection: $scope) {
                    ForEach(MemoryScope.allCases) { s in
                        Text(s.displayName).tag(s)
                    }
                }
                TextField("Tiêu đề ngắn", text: $title)
                Section("Nội dung ghi nhớ") {
                    TextEditor(text: $content)
                        .frame(minHeight: 120)
                }
                VStack(alignment: .leading) {
                    Text("Độ ưu tiên: \(Int(importance * 100))%")
                    Slider(value: $importance, in: 0.1...1.0, step: 0.1)
                }
            }
            .navigationTitle(existing == nil ? "Thêm Bộ nhớ" : "Sửa Bộ nhớ")
            .onAppear {
                if let existing {
                    scope = existing.scope
                    title = existing.title
                    content = existing.content
                    importance = existing.importance
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        let item = MemoryItem(
                            id: existing?.id ?? UUID(),
                            scope: scope,
                            title: title.isEmpty ? "Ghi chú bộ nhớ" : title,
                            content: content,
                            importance: importance,
                            isEnabled: existing?.isEnabled ?? true,
                            projectID: existing?.projectID,
                            conversationID: existing?.conversationID
                        )
                        onSave(item)
                        dismiss()
                    }
                    .disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
