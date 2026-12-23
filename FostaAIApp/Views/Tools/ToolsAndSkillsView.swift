import SwiftUI
import UniformTypeIdentifiers
import FostaCore

public struct ToolsAndSkillsView: View {
    @Bindable var store: FostaAppStore
    @State private var showSkillCreator = false
    @State private var showMarkdownImporter = false
    @State private var showWebSearchConfig = false
    @State private var showGitHubConfig = false
    @State private var showAddMCPServer = false
    @State private var showAddCustomREST = false
    @State private var mcpStatusMessage: String?

    public init(store: FostaAppStore) {
        self.store = store
    }

    public var body: some View {
        List {
            Section("Skills & Custom Instructions") {
                ForEach(store.skills) { skill in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(skill.name).font(.subheadline.weight(.semibold))
                            Text(skill.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { skill.isEnabled },
                            set: { val in
                                Task {
                                    try? await store.container.skillsManager.setEnabled(val, id: skill.id)
                                    await store.refreshAllState()
                                }
                            }
                        ))
                        .labelsHidden()
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            Task {
                                try? await store.container.skillsManager.deleteSkill(id: skill.id)
                                await store.refreshAllState()
                            }
                        } label: { Label("Xóa", systemImage: "trash") }
                    }
                }

                Button {
                    showSkillCreator = true
                } label: {
                    Label("Tạo Skill mới", systemImage: "plus.circle")
                }

                Button {
                    showMarkdownImporter = true
                } label: {
                    Label("Import Skill từ tệp Markdown (.md)", systemImage: "doc.badge.plus")
                }
            }

            Section("Công cụ & Phân quyền Tool Calling") {
                ForEach(store.registeredTools, id: \.name) { tool in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tool.displayName).font(.subheadline.weight(.medium))
                                Text(tool.name).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { tool.enabled },
                                set: { enabled in
                                    Task {
                                        await store.container.toolRuntime.setEnabled(enabled, forTool: tool.name)
                                        await store.refreshAllState()
                                    }
                                }
                            ))
                            .labelsHidden()
                        }

                        Picker("Quyền", selection: Binding(
                            get: { tool.permission },
                            set: { policy in
                                Task {
                                    await store.container.toolRuntime.setPermission(policy, forTool: tool.name)
                                    await store.refreshAllState()
                                }
                            }
                        )) {
                            ForEach(ToolPermissionPolicy.allCases, id: \.self) { p in
                                Text(p.displayName).tag(p)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("Kết nối dịch vụ ngoài") {
                Button {
                    showWebSearchConfig = true
                } label: {
                    Label("Cấu hình Web Search (Tavily / Brave / Serper / SearXNG)", systemImage: "magnifyingglass.circle")
                }

                Button {
                    showGitHubConfig = true
                } label: {
                    Label("Cấu hình GitHub Integration (PAT)", systemImage: "chevron.left.forwardslash.chevron.right")
                }

                Button {
                    showAddCustomREST = true
                } label: {
                    Label("Thêm Custom REST API Tool (\(store.customRESTTools.count))", systemImage: "network")
                }
            }

            Section("MCP Client (Model Context Protocol)") {
                ForEach(store.mcpServers) { server in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(server.name).font(.subheadline.weight(.semibold))
                        Text(server.endpointURL).font(.caption).foregroundStyle(.secondary)
                        Button("Kết nối & Đồng bộ MCP Tools") {
                            Task {
                                do {
                                    let discovered = try await store.container.mcpClient.initializeAndDiscoverTools(server: server)
                                    await store.container.mcpClient.registerDiscoveredTools(discovered, server: server, into: store.container.toolRuntime)
                                    mcpStatusMessage = "Đã kết nối '\(server.name)' và nạp \(discovered.count) MCP tool."
                                    await store.refreshAllState()
                                } catch {
                                    mcpStatusMessage = "Lỗi MCP '\(server.name)': \(error.localizedDescription)"
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .onDelete { offsets in
                    var list = store.mcpServers
                    list.remove(atOffsets: offsets)
                    Task { await store.saveMCPServers(list) }
                }

                if let mcpStatusMessage {
                    Text(mcpStatusMessage).font(.caption).foregroundStyle(.secondary)
                }

                Button {
                    showAddMCPServer = true
                } label: {
                    Label("Thêm MCP Server (HTTP/SSE)", systemImage: "plus.circle.fill")
                }
            }
        }
        .navigationTitle("Tools & Skills")
        .fileImporter(isPresented: $showMarkdownImporter, allowedContentTypes: [.plainText, .text, .data]) { result in
            switch result {
            case .success(let url):
                Task {
                    do {
                        let (data, filename) = try FostaFileReaderHelper.readCoordinatedData(from: url)
                        guard let text = String(data: data, encoding: .utf8) else {
                            store.lastErrorMessage = "Tệp '\(filename)' không phải văn bản UTF-8 hợp lệ."
                            return
                        }
                        _ = try await store.container.skillsManager.importFromMarkdown(
                            text,
                            fallbackName: (filename as NSString).deletingPathExtension
                        )
                        await store.refreshAllState()
                        FostaHaptics.notification(.success)
                    } catch {
                        store.lastErrorMessage = "Không thể import Skill: \(error.localizedDescription)"
                    }
                }
            case .failure(let error):
                store.lastErrorMessage = "Lỗi mở trình chọn tệp: \(error.localizedDescription)"
            }
        }
        .sheet(isPresented: $showSkillCreator) {
            SkillEditorSheet { skill in
                Task {
                    try? await store.container.skillsManager.upsert(skill)
                    await store.refreshAllState()
                }
            }
        }
        .sheet(isPresented: $showWebSearchConfig) {
            WebSearchConfigSheet(store: store)
        }
        .sheet(isPresented: $showGitHubConfig) {
            GitHubConfigSheet(store: store)
        }
        .sheet(isPresented: $showAddMCPServer) {
            AddMCPServerSheet(store: store)
        }
        .sheet(isPresented: $showAddCustomREST) {
            AddCustomRESTToolSheet(store: store)
        }
    }
}

struct SkillEditorSheet: View {
    let onSave: (SkillDefinition) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var description = ""
    @State private var systemPrompt = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Tên Skill", text: $name)
                TextField("Mô tả ngắn", text: $description)
                Section("System Prompt / Hướng dẫn") {
                    TextEditor(text: $systemPrompt).frame(minHeight: 140)
                }
            }
            .navigationTitle("Tạo Skill mới")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        onSave(SkillDefinition(name: name, description: description, systemPrompt: systemPrompt))
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || systemPrompt.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct WebSearchConfigSheet: View {
    @Bindable var store: FostaAppStore
    @Environment(\.dismiss) private var dismiss

    @State private var provider: WebSearchProviderType = .tavily
    @State private var endpointURL = "https://api.tavily.com/search"
    @State private var apiKey = ""
    @State private var isEnabled = false

    var body: some View {
        NavigationStack {
            Form {
                Toggle("Kích hoạt Web Search", isOn: $isEnabled)
                Picker("Nhà cung cấp", selection: $provider) {
                    ForEach(WebSearchProviderType.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .onChange(of: provider) { _, newProv in
                    switch newProv {
                    case .tavily: endpointURL = "https://api.tavily.com/search"
                    case .brave: endpointURL = "https://api.search.brave.com/res/v1/web/search"
                    case .serper: endpointURL = "https://google.serper.dev/search"
                    case .searxng: endpointURL = "https://searx.example.com/search"
                    }
                }
                TextField("Endpoint URL", text: $endpointURL)
                    .textInputAutocapitalization(.never)
                if provider != .searxng {
                    SecureField("API Key (lưu Keychain)", text: $apiKey)
                }
            }
            .navigationTitle("Cấu hình Web Search")
            .onAppear {
                let current = store.container.currentWebSearchConfig()
                provider = current.provider
                endpointURL = current.endpointURL
                isEnabled = current.isEnabled
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        Task {
                            let cfg = WebSearchConfig(provider: provider, endpointURL: endpointURL, isEnabled: isEnabled)
                            try? await store.container.updateWebSearchConfig(cfg, apiKey: apiKey.isEmpty ? nil : apiKey)
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}

struct GitHubConfigSheet: View {
    @Bindable var store: FostaAppStore
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("GitHub Personal Access Token (ghp_...)", text: $token)
                        .textInputAutocapitalization(.never)
                } footer: {
                    Text("Token được lưu trong iOS Keychain và dùng cho công cụ GitHub Integration (đọc repo, file, issue).")
                }
            }
            .navigationTitle("GitHub Integration")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        Task {
                            try? await store.container.security.setToolSecret(token, key: "github_pat")
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}

struct AddMCPServerSheet: View {
    @Bindable var store: FostaAppStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var endpointURL = ""
    @State private var bearerToken = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Tên MCP Server", text: $name)
                TextField("Streamable HTTP URL (https://.../mcp)", text: $endpointURL)
                    .textInputAutocapitalization(.never)
                SecureField("Bearer Token (tùy chọn)", text: $bearerToken)
            }
            .navigationTitle("Thêm MCP Server")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Thêm") {
                        Task {
                            let server = MCPServerConfig(name: name, endpointURL: endpointURL)
                            if !bearerToken.isEmpty {
                                try? await store.container.security.setToolSecret(bearerToken, key: "mcp_\(server.id.uuidString)")
                            }
                            var updated = store.mcpServers
                            updated.append(server)
                            await store.saveMCPServers(updated)
                            dismiss()
                        }
                    }
                    .disabled(name.isEmpty || endpointURL.isEmpty)
                }
            }
        }
    }
}

struct AddCustomRESTToolSheet: View {
    @Bindable var store: FostaAppStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var urlTemplate = ""
    @State private var method = "GET"
    @State private var isWriteAction = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Tên công cụ (VD: weather_lookup)", text: $name)
                TextField("Mô tả cho AI hiểu khi nào nên gọi", text: $description)
                TextField("Endpoint URL (https://...)", text: $urlTemplate)
                    .textInputAutocapitalization(.never)
                Picker("HTTP Method", selection: $method) {
                    Text("GET").tag("GET")
                    Text("POST").tag("POST")
                    Text("PUT").tag("PUT")
                    Text("DELETE").tag("DELETE")
                }
                Toggle("Hành động ghi dữ liệu (yêu cầu xác nhận)", isOn: $isWriteAction)
            }
            .navigationTitle("Custom REST API Tool")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Thêm") {
                        Task {
                            let cfg = CustomRESTToolConfig(
                                name: name,
                                description: description,
                                urlTemplate: urlTemplate,
                                httpMethod: method,
                                isWriteAction: isWriteAction
                            )
                            var updated = store.customRESTTools
                            updated.append(cfg)
                            await store.saveCustomRESTTools(updated)
                            dismiss()
                        }
                    }
                    .disabled(name.isEmpty || urlTemplate.isEmpty)
                }
            }
        }
    }
}
