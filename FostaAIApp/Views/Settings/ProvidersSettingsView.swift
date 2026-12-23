import SwiftUI
import FostaCore

public struct ProvidersSettingsView: View {
    @Bindable var store: FostaAppStore
    @State private var editingProvider: APIProviderConfig?
    @State private var isCreatingProvider = false
    @State private var showWipeConfirmation = false
    @State private var showDiagnosticsSheet = false

    public init(store: FostaAppStore) {
        self.store = store
    }

    public var body: some View {
        List {
            Section {
                ForEach(store.providers) { provider in
                    ProviderSummaryRow(
                        provider: provider,
                        hasKey: store.providerHasKey[provider.id] ?? false,
                        modelCount: (store.modelsByProvider[provider.id] ?? []).count
                    ) {
                        editingProvider = provider
                    }
                }
                .onDelete { indexSet in
                    for idx in indexSet {
                        let p = store.providers[idx]
                        Task { await store.deleteProvider(id: p.id) }
                    }
                }

                Button {
                    isCreatingProvider = true
                } label: {
                    Label("Thêm nhà cung cấp Custom API", systemImage: "plus.circle.fill")
                        .foregroundStyle(FostaTheme.brandPrimary)
                }
            } header: {
                Text("Nhà cung cấp API (Fosta API ưu tiên)")
            } footer: {
                Text("API Key được lưu an toàn trong iOS Keychain và chỉ gửi đúng tới máy chủ (host) của nhà cung cấp đã cấu hình.")
            }

            Section("Giao diện") {
                Picker("Chế độ màu", selection: Binding(
                    get: {
                        switch store.preferredColorScheme {
                        case .light: return 1
                        case .dark: return 2
                        default: return 0
                        }
                    },
                    set: { val in
                        switch val {
                        case 1: store.preferredColorScheme = .light
                        case 2: store.preferredColorScheme = .dark
                        default: store.preferredColorScheme = nil
                        }
                    }
                )) {
                    Text("Theo hệ thống").tag(0)
                    Text("Sáng (Light)").tag(1)
                    Text("Tối (Dark)").tag(2)
                }
            }

            Section("Bảo mật & Chẩn đoán") {
                Button {
                    showDiagnosticsSheet = true
                } label: {
                    Label("Nhật ký chẩn đoán (đã ẩn API Key)", systemImage: "shield.lefthalf.filled")
                }

                Button(role: .destructive) {
                    showWipeConfirmation = true
                } label: {
                    Label("Xóa toàn bộ dữ liệu cá nhân & Keychain", systemImage: "trash.fill")
                }
            }
        }
        .navigationTitle("API & Cài đặt")
        .sheet(item: $editingProvider) { provider in
            ProviderDetailEditorSheet(store: store, existing: provider)
        }
        .sheet(isPresented: $isCreatingProvider) {
            ProviderDetailEditorSheet(store: store, existing: nil)
        }
        .sheet(isPresented: $showDiagnosticsSheet) {
            DiagnosticsLogSheet(store: store)
        }
        .alert("Xóa toàn bộ dữ liệu?", isPresented: $showWipeConfirmation) {
            Button("Xóa vĩnh viễn", role: .destructive) {
                Task { await store.wipeAllData() }
            }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text("Toàn bộ lịch sử trò chuyện, bộ nhớ, tài liệu, dự án mã nguồn và API Key trong Keychain sẽ bị xóa vĩnh viễn.")
        }
    }
}

struct ProviderSummaryRow: View {
    let provider: APIProviderConfig
    let hasKey: Bool
    let modelCount: Int
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: provider.isFostaPrimary ? "sparkles.rectangle.stack.fill" : "server.rack")
                    .font(.title3)
                    .foregroundStyle(provider.isFostaPrimary ? FostaTheme.brandPrimary : .secondary)

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(provider.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        if provider.isFostaPrimary {
                            Text("Ưu tiên")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(FostaTheme.brandPrimary.opacity(0.18))
                                .foregroundStyle(FostaTheme.brandPrimary)
                                .clipShape(Capsule())
                        }
                    }
                    Text(provider.baseURL)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text(provider.protocolType.displayName)
                        Text("•")
                        Text(hasKey ? "Đã có Keychain Key" : "Chưa nhập API Key")
                            .foregroundStyle(hasKey ? FostaTheme.success : FostaTheme.warning)
                        Text("•")
                        Text("\(modelCount) model")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Provider Editor, Connection Test, Model Fetch & Manual Model Registration

struct ProviderDetailEditorSheet: View {
    @Bindable var store: FostaAppStore
    let existing: APIProviderConfig?
    @Environment(\.dismiss) private var dismiss

    @State private var providerID: UUID = UUID()
    @State private var name: String = ""
    @State private var baseURL: String = ""
    @State private var apiKeyInput: String = ""
    @State private var protocolType: APIProtocolType = .openAIChatCompletions
    @State private var anthropicVersion: String = "2023-06-01"
    @State private var isDefault: Bool = false
    @State private var isFostaPrimary: Bool = false
    @State private var customHeaders: [(key: String, value: String)] = []
    @State private var newHeaderKey: String = ""
    @State private var newHeaderVal: String = ""

    @State private var manualModelID: String = ""
    @State private var manualModelName: String = ""
    @State private var testStatus: ConnectionTestResult?
    @State private var fetchStatusText: String?
    @State private var isBusy: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Thông tin kết nối") {
                    TextField("Tên nhà cung cấp (VD: Fosta API)", text: $name)
                    TextField("Base URL (VD: https://api.fosta.ai/v1)", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField(
                        (store.providerHasKey[providerID] ?? false) ? "API Key đã lưu trong Keychain (nhập mới để thay đổi)" : "Nhập API Key",
                        text: $apiKeyInput
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                    Picker("Giao thức API", selection: $protocolType) {
                        ForEach(APIProtocolType.allCases) { proto in
                            Text(proto.displayName).tag(proto)
                        }
                    }

                    if protocolType == .anthropicMessages {
                        TextField("anthropic-version", text: $anthropicVersion)
                            .textInputAutocapitalization(.never)
                    }

                    Toggle("Đặt làm nhà cung cấp mặc định", isOn: $isDefault)
                }

                Section("Custom Headers") {
                    ForEach(Array(customHeaders.enumerated()), id: \.offset) { idx, pair in
                        HStack {
                            Text(pair.key).font(.caption.bold())
                            Spacer()
                            Text(pair.value).font(.caption).foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                customHeaders.remove(at: idx)
                            } label: { Label("Xóa", systemImage: "trash") }
                        }
                    }
                    HStack {
                        TextField("Header Name", text: $newHeaderKey)
                            .textInputAutocapitalization(.never)
                        TextField("Value", text: $newHeaderVal)
                            .textInputAutocapitalization(.never)
                        Button("Thêm") {
                            let k = newHeaderKey.trimmingCharacters(in: .whitespaces)
                            let v = newHeaderVal.trimmingCharacters(in: .whitespaces)
                            guard !k.isEmpty else { return }
                            customHeaders.append((k, v))
                            newHeaderKey = ""
                            newHeaderVal = ""
                        }
                        .disabled(newHeaderKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                Section("Kiểm tra kết nối & Tải Model") {
                    Button {
                        Task { await saveAndTestConnection() }
                    } label: {
                        HStack {
                            Label("Lưu & Kiểm tra kết nối API", systemImage: "network")
                            Spacer()
                            if isBusy { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isBusy)

                    Button {
                        Task { await saveAndFetchModels() }
                    } label: {
                        Label("Tự động lấy danh sách Model (/models)", systemImage: "arrow.down.circle")
                    }
                    .disabled(isBusy)

                    if let res = testStatus {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(res.isSuccess ? "Kết nối thành công" : "Kết nối thất bại", systemImage: res.isSuccess ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(res.isSuccess ? FostaTheme.success : FostaTheme.danger)
                                .font(.subheadline.bold())
                            Text(res.summaryMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let fetchStatusText {
                        Text(fetchStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Thêm Model thủ công") {
                    TextField("Model ID (VD: gpt-5, claude-sonnet-4-5...)", text: $manualModelID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Tên hiển thị (tùy chọn)", text: $manualModelName)
                    Button("Thêm Model này") {
                        Task {
                            await persistDraft()
                            await store.addManualModel(providerID: providerID, modelID: manualModelID, displayName: manualModelName)
                            manualModelID = ""
                            manualModelName = ""
                        }
                    }
                    .disabled(manualModelID.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                let existingModels = store.modelsByProvider[providerID] ?? []
                if !existingModels.isEmpty {
                    Section("Danh sách Model (\(existingModels.count))") {
                        ForEach(existingModels) { model in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.displayName).font(.subheadline.weight(.medium))
                                    HStack(spacing: 6) {
                                        if model.capabilities.supportsReasoningEffort { Text("Reasoning") }
                                        if model.capabilities.supportsVision { Text("Vision") }
                                        if model.capabilities.supportsToolCalling { Text("Tools") }
                                        Text("\(model.capabilities.contextWindow / 1000)k ctx")
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Chọn") {
                                    Task { await store.selectModel(providerID: providerID, modelID: model.id) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    Task {
                                        try? await store.container.providerManager.deleteModel(providerID: providerID, modelID: model.id)
                                        await store.refreshAllState()
                                    }
                                } label: { Label("Xóa", systemImage: "trash") }
                            }
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "Thêm Nhà cung cấp" : existing!.name)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let existing {
                    providerID = existing.id
                    name = existing.name
                    baseURL = existing.baseURL
                    protocolType = existing.protocolType
                    anthropicVersion = existing.anthropicVersion
                    isDefault = existing.isDefault
                    isFostaPrimary = existing.isFostaPrimary
                    customHeaders = existing.customHeaders.map { ($0.key, $0.value) }.sorted { $0.key < $1.key }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        Task {
                            await persistDraft()
                            dismiss()
                        }
                    }
                    .bold()
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || baseURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func persistDraft() async {
        var headerDict: [String: String] = [:]
        for pair in customHeaders {
            headerDict[pair.key] = pair.value
        }
        let config = APIProviderConfig(
            id: providerID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            protocolType: protocolType,
            customHeaders: headerDict,
            isDefault: isDefault,
            isFostaPrimary: isFostaPrimary,
            anthropicVersion: anthropicVersion
        )
        let keyToSave: String? = apiKeyInput.isEmpty ? nil : apiKeyInput
        await store.saveProvider(config, apiKey: keyToSave)
        apiKeyInput = ""
    }

    private func saveAndTestConnection() async {
        isBusy = true
        defer { isBusy = false }
        await persistDraft()
        let hint = manualModelID.isEmpty ? nil : manualModelID
        testStatus = await store.testConnection(forProviderID: providerID, sampleModelID: hint)
    }

    private func saveAndFetchModels() async {
        isBusy = true
        defer { isBusy = false }
        await persistDraft()
        let result = await store.fetchModels(forProviderID: providerID)
        switch result {
        case .success(let count):
            fetchStatusText = "Đã đồng bộ thành công \(count) model từ endpoint."
        case .failure(let error):
            fetchStatusText = "Không lấy được danh sách model: \(error.localizedDescription)"
        }
    }
}

struct DiagnosticsLogSheet: View {
    @Bindable var store: FostaAppStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(store.diagnosticLogs.reversed()) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("[\(entry.category)]")
                            .font(.caption.bold())
                            .foregroundStyle(entry.level == .error ? FostaTheme.danger : (entry.level == .warning ? FostaTheme.warning : FostaTheme.brandPrimary))
                        Spacer()
                        Text(entry.timestamp, style: .time)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(entry.message)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("Chẩn đoán bảo mật")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Xóa log") {
                        Task {
                            await store.container.security.clearLogs()
                            await store.refreshAllState()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}
