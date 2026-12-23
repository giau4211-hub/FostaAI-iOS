import SwiftUI
import UniformTypeIdentifiers
import FostaCore

public struct CodingWorkspaceView: View {
    @Bindable var store: FostaAppStore
    @State private var selectedProject: WorkspaceProject?
    @State private var fileTree: [WorkspaceFileNode] = []
    @State private var selectedFilePath: String?
    @State private var originalFileContent: String = ""
    @State private var editorContent: String = ""
    @State private var activeTab: WorkspaceEditorTab = .editor
    @State private var showImportZIP = false
    @State private var showCreateProjectAlert = false
    @State private var newProjectName = ""
    @State private var showCreateFileAlert = false
    @State private var newFilePath = ""
    @State private var exportZipDocument: ZipFileDocument?
    @State private var showExportZIP = false

    // AI Code Review / Debugging / Remote Runner
    @State private var aiInstruction: String = ""
    @State private var aiReviewOutput: String = ""
    @State private var isAIWorking: Bool = false
    @State private var remoteCommandInput: String = "swift test"
    @State private var remoteOutput: String = ""
    @State private var showRemoteRunnerConfig = false

    public init(store: FostaAppStore) {
        self.store = store
    }

    enum WorkspaceEditorTab: String, CaseIterable {
        case editor = "Code Editor"
        case diff = "Diff Viewer"
        case aiAssist = "AI Review"
        case remoteExec = "Remote Runner"
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let project = selectedProject {
                projectWorkspaceHeader(project)
                Picker("Chế độ", selection: $activeTab) {
                    ForEach(WorkspaceEditorTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                switch activeTab {
                case .editor:
                    fileExplorerAndEditor(project)
                case .diff:
                    diffViewerPane
                case .aiAssist:
                    aiAssistantPane(project)
                case .remoteExec:
                    remoteExecutionPane(project)
                }
            } else {
                projectsListView
            }
        }
        .navigationTitle(selectedProject?.name ?? "Coding Workspace")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if selectedProject != nil {
                    Button {
                        showCreateFileAlert = true
                    } label: {
                        Image(systemName: "doc.badge.plus")
                    }
                    Button {
                        exportCurrentProjectZIP()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Button("Dự án") {
                        selectedProject = nil
                    }
                } else {
                    Button {
                        showImportZIP = true
                    } label: {
                        Label("Import ZIP", systemImage: "doc.zipper")
                    }
                    Button {
                        showCreateProjectAlert = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .fileImporter(isPresented: $showImportZIP, allowedContentTypes: [.zip, .archive]) { result in
            switch result {
            case .success(let url):
                Task {
                    do {
                        let (data, filename) = try FostaFileReaderHelper.readCoordinatedData(from: url)
                        let proj = try await store.container.codingWorkspace.importProjectFromZIP(
                            zipData: data,
                            projectName: (filename as NSString).deletingPathExtension
                        )
                        await store.refreshAllState()
                        await openProject(proj)
                        FostaHaptics.notification(.success)
                    } catch {
                        store.lastErrorMessage = "Không thể nhập dự án ZIP: \(error.localizedDescription)"
                    }
                }
            case .failure(let error):
                store.lastErrorMessage = "Lỗi mở trình chọn tệp ZIP: \(error.localizedDescription)"
            }
        }
        .fileExporter(
            isPresented: $showExportZIP,
            document: exportZipDocument,
            contentType: .zip,
            defaultFilename: "\(selectedProject?.name ?? "fosta-project").zip"
        ) { _ in }
        .alert("Tạo dự án mã nguồn mới", isPresented: $showCreateProjectAlert) {
            TextField("Tên dự án", text: $newProjectName)
            Button("Tạo") {
                let name = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
                newProjectName = ""
                guard !name.isEmpty else { return }
                Task {
                    if let proj = try? await store.container.codingWorkspace.createEmptyProject(name: name) {
                        await store.refreshAllState()
                        await openProject(proj)
                    }
                }
            }
            Button("Hủy", role: .cancel) {}
        }
        .alert("Tạo tệp mới", isPresented: $showCreateFileAlert) {
            TextField("Đường dẫn (VD: Sources/App.swift)", text: $newFilePath)
                .textInputAutocapitalization(.never)
            Button("Tạo") {
                guard let proj = selectedProject else { return }
                let path = newFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
                newFilePath = ""
                guard !path.isEmpty else { return }
                Task {
                    _ = try? await store.container.codingWorkspace.writeFile(projectID: proj.id, relativePath: path, content: "")
                    await reloadFileTree(proj.id)
                    await openFile(projectID: proj.id, relativePath: path)
                }
            }
            Button("Hủy", role: .cancel) {}
        }
        .sheet(isPresented: $showRemoteRunnerConfig) {
            RemoteRunnerConfigSheet(store: store)
        }
    }

    // MARK: - Projects List

    private var projectsListView: some View {
        List {
            Section {
                if store.workspaceProjects.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "folder.badge.gearshape")
                            .font(.largeTitle)
                            .foregroundStyle(FostaTheme.brandPrimary)
                        Text("Chưa có dự án mã nguồn nào")
                            .font(.headline)
                        Text("Nhập tệp .zip dự án từ ứng dụng Files hoặc tạo dự án mới để duyệt cây thư mục, sửa code, xem Diff và nhờ AI Review.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                } else {
                    ForEach(store.workspaceProjects) { project in
                        Button {
                            Task { await openProject(project) }
                        } label: {
                            HStack {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(FostaTheme.brandPrimary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(project.name).font(.headline).foregroundStyle(.primary)
                                    HStack(spacing: 8) {
                                        if let branch = project.gitBranch {
                                            Label(branch, systemImage: "arrow.triangle.branch")
                                        }
                                        Text(project.updatedAt, style: .relative)
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button(role: .destructive) {
                                Task {
                                    try? await store.container.codingWorkspace.deleteProject(id: project.id)
                                    await store.refreshAllState()
                                }
                            } label: { Label("Xóa", systemImage: "trash") }
                        }
                    }
                }
            } header: {
                Text("Dự án mã nguồn cục bộ")
            }
        }
    }

    private func projectWorkspaceHeader(_ project: WorkspaceProject) -> some View {
        HStack {
            if let path = selectedFilePath {
                Text(path)
                    .font(.caption.monospaced())
                    .lineLimit(1)
            } else {
                Text("Chọn tệp trong cây thư mục")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if editorContent != originalFileContent, let path = selectedFilePath {
                Button("Lưu tệp") {
                    Task {
                        _ = try? await store.container.codingWorkspace.writeFile(
                            projectID: project.id,
                            relativePath: path,
                            content: editorContent
                        )
                        originalFileContent = editorContent
                        FostaHaptics.notification(.success)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial)
    }

    // MARK: - Explorer + Code Editor

    private func fileExplorerAndEditor(_ project: WorkspaceProject) -> some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 8) {
                    ForEach(flattenedFiles(fileTree), id: \.relativePath) { node in
                        Button {
                            Task { await openFile(projectID: project.id, relativePath: node.relativePath) }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.text")
                                Text(node.relativePath)
                            }
                            .font(.caption.monospaced())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(selectedFilePath == node.relativePath ? FostaTheme.brandPrimary : Color.secondary.opacity(0.15))
                            .foregroundStyle(selectedFilePath == node.relativePath ? .white : .primary)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            Divider()

            if selectedFilePath != nil {
                TextEditor(text: $editorContent)
                    .font(.system(.footnote, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(8)
            } else {
                ContentUnavailableView("Chọn một tệp mã nguồn", systemImage: "doc.plaintext")
            }
        }
    }

    // MARK: - Visual Diff Viewer

    private var diffViewerPane: some View {
        let diffLines = UnifiedDiffGenerator.diff(oldText: originalFileContent, newText: editorContent)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if originalFileContent == editorContent {
                    Text("Không có thay đổi chưa lưu trong tệp hiện tại.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    ForEach(diffLines) { line in
                        HStack(alignment: .top, spacing: 8) {
                            Text(line.kind == .added ? "+" : (line.kind == .removed ? "-" : " "))
                                .font(.caption.monospaced().bold())
                                .frame(width: 14)
                            Text(line.text)
                                .font(.caption.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                        .background(
                            line.kind == .added ? FostaTheme.success.opacity(0.18) :
                                (line.kind == .removed ? FostaTheme.danger.opacity(0.18) : Color.clear)
                        )
                    }
                }
            }
            .padding(.vertical, 8)
        }
    }

    // MARK: - AI Code Review & Debugging Pane

    private func aiAssistantPane(_ project: WorkspaceProject) -> some View {
        VStack(spacing: 10) {
            HStack {
                TextField("Yêu cầu AI review, debug hoặc đề xuất refactor dự án…", text: $aiInstruction)
                    .textFieldStyle(.roundedBorder)
                Button {
                    Task { await runAICodeAnalysis(project: project) }
                } label: {
                    if isAIWorking { ProgressView().controlSize(.small) } else { Text("Phân tích") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isAIWorking || aiInstruction.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            ScrollView {
                if aiReviewOutput.isEmpty {
                    Text("AI sẽ đọc toàn bộ cấu trúc thư mục và các tệp trọng tâm của dự án '\(project.name)' để review mã nguồn hoặc tìm lỗi.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    RichMessageRendererView(content: aiReviewOutput)
                        .padding()
                }
            }
        }
    }

    // MARK: - Honest Remote Execution Runner Pane

    private func remoteExecutionPane(_ project: WorkspaceProject) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Thực thi từ xa (Remote Execution Runner)", systemImage: "terminal.fill")
                    .font(.subheadline.bold())
                Text("Do giới hạn bảo mật sandbox của iOS, ứng dụng không giả lập terminal cục bộ hay báo build thành công giả. Mọi lệnh build/test đều chạy thật trên Remote Runner do bạn cấu hình.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Cấu hình Remote Runner URL & Token") {
                    showRemoteRunnerConfig = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)
            .background(Color.secondary.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 12)

            HStack {
                TextField("Lệnh (VD: swift test, npm run build)", text: $remoteCommandInput)
                    .font(.footnote.monospaced())
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                Button("Chạy thật") {
                    Task {
                        do {
                            let res = try await store.container.codingWorkspace.executeRemoteCommand(remoteCommandInput, projectID: project.id)
                            remoteOutput = "Exit code: \(res.exitCode) (\(res.durationMs)ms)\n\nSTDOUT:\n\(res.stdout)\n\nSTDERR:\n\(res.stderr)"
                        } catch {
                            remoteOutput = "Không thể thực thi: \(error.localizedDescription)"
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 12)

            ScrollView {
                Text(remoteOutput.isEmpty ? "Chưa có kết quả thực thi." : remoteOutput)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .padding(.top, 8)
    }

    // MARK: - Helpers

    private func openProject(_ project: WorkspaceProject) async {
        selectedProject = project
        await reloadFileTree(project.id)
        if let first = flattenedFiles(fileTree).first {
            await openFile(projectID: project.id, relativePath: first.relativePath)
        }
    }

    private func reloadFileTree(_ projectID: UUID) async {
        fileTree = (try? await store.container.codingWorkspace.fileTree(for: projectID)) ?? []
    }

    private func openFile(projectID: UUID, relativePath: String) async {
        selectedFilePath = relativePath
        let content = (try? await store.container.codingWorkspace.readFile(projectID: projectID, relativePath: relativePath)) ?? ""
        originalFileContent = content
        editorContent = content
    }

    private func flattenedFiles(_ nodes: [WorkspaceFileNode]) -> [WorkspaceFileNode] {
        var result: [WorkspaceFileNode] = []
        for node in nodes {
            if node.isDirectory {
                result.append(contentsOf: flattenedFiles(node.children))
            } else {
                result.append(node)
            }
        }
        return result
    }

    private func exportCurrentProjectZIP() {
        guard let proj = selectedProject else { return }
        Task {
            if let data = try? await store.container.codingWorkspace.exportProjectZIP(projectID: proj.id) {
                exportZipDocument = ZipFileDocument(data: data)
                showExportZIP = true
            }
        }
    }

    private func runAICodeAnalysis(project: WorkspaceProject) async {
        isAIWorking = true
        defer { isAIWorking = false }
        guard let sel = await store.container.providerManager.currentSelection() else {
            aiReviewOutput = "Chưa chọn nhà cung cấp/model AI trong phần Cài đặt."
            return
        }
        do {
            let focused = selectedFilePath.map { [$0] } ?? []
            let ctx = try await store.container.codingWorkspace.buildProjectContext(projectID: project.id, focusedPaths: focused)
            var params = store.generationParameters
            params.stream = false
            params.systemPrompt = AgentRole.coding.defaultSystemPrompt
            let spec = InferenceRequestSpec(
                provider: sel.provider,
                model: sel.model,
                messages: [InferenceMessageInput(role: .user, content: "\(aiInstruction)\n\n\(ctx)")],
                parameters: params
            )
            let res = try await store.container.gateway.complete(spec: spec)
            aiReviewOutput = res.text
        } catch {
            aiReviewOutput = "Lỗi phân tích AI: \(error.localizedDescription)"
        }
    }
}

struct ZipFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.zip] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct RemoteRunnerConfigSheet: View {
    @Bindable var store: FostaAppStore
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var token = ""
    @State private var enabled = false

    var body: some View {
        NavigationStack {
            Form {
                Toggle("Bật Remote Execution Runner", isOn: $enabled)
                TextField("Runner Endpoint (https://runner.example.com/v1/exec)", text: $url)
                    .textInputAutocapitalization(.never)
                SecureField("Auth Token (Keychain)", text: $token)
            }
            .navigationTitle("Remote Runner")
            .task {
                let current = await store.container.codingWorkspace.currentRemoteRunnerConfig()
                url = current.endpointURL
                enabled = current.isEnabled
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        Task {
                            try? await store.container.codingWorkspace.configureRemoteRunner(
                                RemoteRunnerConfig(endpointURL: url, isEnabled: enabled),
                                authToken: token.isEmpty ? nil : token
                            )
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}
