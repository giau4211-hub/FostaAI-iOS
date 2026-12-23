import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import FostaCore
#if canImport(UIKit)
import UIKit
#endif

public struct ChatWorkspaceView: View {
    @Bindable var store: FostaAppStore
    @Environment(\.colorScheme) private var colorScheme

    private enum ActiveChatSheet: Identifiable {
        case documentPicker
        case parameters
        case editMessage(ChatMessage)

        var id: String {
            switch self {
            case .documentPicker: return "documentPicker"
            case .parameters: return "parameters"
            case .editMessage(let msg): return "edit-\(msg.id.uuidString)"
            }
        }
    }

    @State private var composerText: String = ""
    @State private var activeSheet: ActiveChatSheet?
    @State private var showPhotosPicker = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []

    public init(store: FostaAppStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let errorMsg = store.lastErrorMessage {
                errorBanner(errorMsg)
            }
            if store.resumableRunsCount > 0 {
                resumableAgentsBanner
            }

            if store.messages.isEmpty && !store.isStreaming {
                emptyChatWelcomeView
            } else {
                messagesScrollView
            }

            composerSection
        }
        .background(FostaTheme.surfaceBackground(colorScheme))
        .navigationTitle(currentConversationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                modelSelectorMenu
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    activeSheet = .parameters
                } label: {
                    Image(systemName: "tuningfork")
                }
                .accessibilityLabel("Thông số sinh phản hồi")

                Button {
                    Task { await store.createNewConversation() }
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("Cuộc trò chuyện mới")
            }
        }
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $selectedPhotoItems,
            maxSelectionCount: 5,
            matching: .images
        )
        .onChange(of: selectedPhotoItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            let picked = newItems
            selectedPhotoItems = []
            Task {
                for (index, item) in picked.enumerated() {
                    do {
                        if let data = try await item.loadTransferable(type: Data.self) {
                            await store.importImageData(data, filename: "photo_\(Int(Date().timeIntervalSince1970))_\(index + 1).jpg")
                        }
                    } catch {
                        store.lastErrorMessage = "Không thể tải ảnh từ thư viện: \(error.localizedDescription)"
                    }
                }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .documentPicker:
                #if canImport(UIKit)
                FostaDocumentPicker(
                    contentTypes: FostaFileReaderHelper.supportedChatContentTypes,
                    allowsMultipleSelection: true,
                    onPick: { urls in
                        activeSheet = nil
                        Task {
                            await store.importFilesFromPicker(urls: urls)
                        }
                    },
                    onCancel: {
                        activeSheet = nil
                    }
                )
                .ignoresSafeArea()
                #else
                Text("Chọn tệp chỉ khả dụng trên iOS.")
                    .padding()
                #endif
            case .parameters:
                GenerationParametersSheet(parameters: $store.generationParameters, activeModel: store.activeModel)
            case .editMessage(let msg):
                EditMessageSheet(initialText: msg.content) { updated in
                    activeSheet = nil
                    store.editAndResend(messageID: msg.id, newContent: updated)
                }
            }
        }
        .alert(
            "Xác nhận thực thi công cụ",
            isPresented: Binding(
                get: { store.pendingToolConfirmation != nil },
                set: { if !$0 { store.pendingToolConfirmation?.resolve(false); store.pendingToolConfirmation = nil } }
            )
        ) {
            Button("Cho phép", role: .destructive) {
                store.pendingToolConfirmation?.resolve(true)
                store.pendingToolConfirmation = nil
            }
            Button("Từ chối", role: .cancel) {
                store.pendingToolConfirmation?.resolve(false)
                store.pendingToolConfirmation = nil
            }
        } message: {
            if let req = store.pendingToolConfirmation {
                Text("AI muốn gọi công cụ '\(req.toolName)' với tham số:\n\(req.argumentsJSON)")
            }
        }
    }

    private var currentConversationTitle: String {
        store.conversations.first(where: { $0.id == store.selectedConversationID })?.title ?? "Fosta AI"
    }

    // MARK: - Model Selector Menu

    private var modelSelectorMenu: some View {
        Menu {
            ForEach(store.providers) { provider in
                let models = store.modelsByProvider[provider.id] ?? []
                Section(provider.name) {
                    if models.isEmpty {
                        Text("Chưa có model — vào Cài đặt API để tải hoặc thêm")
                    } else {
                        ForEach(models) { model in
                            Button {
                                Task { await store.selectModel(providerID: provider.id, modelID: model.id) }
                            } label: {
                                HStack {
                                    Text(model.displayName)
                                    if store.activeProviderID == provider.id && store.activeModelID == model.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Divider()
            Button {
                store.selectedSection = .settings
            } label: {
                Label("Cấu hình Fosta API & Nhà cung cấp", systemImage: "key.fill")
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(isConfiguredReady ? FostaTheme.success : FostaTheme.warning)
                    .frame(width: 8, height: 8)
                Text(store.activeModel?.displayName ?? "Chọn Model")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(FostaTheme.elevatedBackground(colorScheme))
            .clipShape(Capsule())
        }
    }

    private var isConfiguredReady: Bool {
        guard let pid = store.activeProviderID else { return false }
        return (store.providerHasKey[pid] ?? false) && store.activeModel != nil
    }

    // MARK: - Empty Welcome

    private var emptyChatWelcomeView: some View {
        ScrollView {
            VStack(spacing: 20) {
                Spacer(minLength: 40)
                ZStack {
                    Circle()
                        .fill(FostaTheme.brandGradient)
                        .frame(width: 68, height: 68)
                        .shadow(color: FostaTheme.brandPrimary.opacity(0.35), radius: 14, y: 6)
                    Image(systemName: "sparkles")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 6) {
                    Text("Fosta AI")
                        .font(.title.bold())
                    Text("AI Client gốc trên iOS hỗ trợ Custom API, File Intelligence, Memory, MCP & Multi-Agent.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }

                if !isConfiguredReady {
                    VStack(spacing: 10) {
                        Label("Chưa hoàn tất cấu hình API", systemImage: "key.radiowaves.forward")
                            .font(.subheadline.bold())
                            .foregroundStyle(FostaTheme.warning)
                        Text("Nhập Fosta API Key (hoặc OpenAI / Anthropic-compatible API), Base URL và chọn model để bắt đầu.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            store.selectedSection = .settings
                        } label: {
                            Text("Thiết lập Fosta API ngay")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(FostaTheme.brandGradient)
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                    }
                    .padding(16)
                    .background(FostaTheme.cardBackground(colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(FostaTheme.warning.opacity(0.35), lineWidth: 1))
                    .padding(.horizontal, 24)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        quickStarterCard(icon: "doc.text.magnifyingglass", title: "Phân tích tài liệu", prompt: "Hãy tóm tắt các điểm chính và trích dẫn số trang từ tài liệu tôi đính kèm.")
                        quickStarterCard(icon: "chevron.left.forwardslash.chevron.right", title: "Review kiến trúc", prompt: "Phân tích ưu nhược điểm giữa MVVM và TCA cho ứng dụng iOS SwiftUI quy mô lớn.")
                        quickStarterCard(icon: "chart.bar.xaxis", title: "Vẽ biểu đồ dữ liệu", prompt: "Tạo một bảng so sánh và một khối biểu đồ fosta-chart thể hiện độ trễ trung bình của 4 khu vực máy chủ.")
                        quickStarterCard(icon: "cpu", title: "Chạy Multi-Agent", prompt: "") {
                            store.selectedSection = .agents
                        }
                    }
                    .padding(.horizontal, 16)
                }
                Spacer(minLength: 30)
            }
        }
    }

    private func quickStarterCard(icon: String, title: String, prompt: String, customAction: (() -> Void)? = nil) -> some View {
        Button {
            if let customAction {
                customAction()
            } else {
                composerText = prompt
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(FostaTheme.brandPrimary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(FostaTheme.cardBackground(colorScheme))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(FostaTheme.subtleBorder(colorScheme), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Messages List

    private var messagesScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(store.messages) { msg in
                        if msg.role == .tool {
                            toolMessagePill(msg)
                        } else if msg.id == store.streamingMessageID && store.isStreaming {
                            streamingBubble
                        } else {
                            messageRow(msg)
                        }
                    }

                    if store.isStreaming && store.streamingMessageID == nil {
                        streamingBubble
                    }
                    Color.clear.frame(height: 1).id("BOTTOM_ANCHOR")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .onChange(of: store.streamingContent) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("BOTTOM_ANCHOR", anchor: .bottom)
                }
            }
            .onChange(of: store.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("BOTTOM_ANCHOR", anchor: .bottom)
                }
            }
        }
    }

    private func messageRow(_ msg: ChatMessage) -> some View {
        VStack(alignment: msg.role == .user ? .trailing : .leading, spacing: 6) {
            if !msg.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(msg.attachments) { att in
                            HStack(spacing: 6) {
                                Image(systemName: att.isImage ? "photo" : "doc.fill")
                                    .foregroundStyle(FostaTheme.brandPrimary)
                                Text(att.filename)
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(FostaTheme.elevatedBackground(colorScheme))
                            .clipShape(Capsule())
                        }
                    }
                }
            }

            if msg.role == .user {
                Text(msg.content)
                    .font(.body)
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(FostaTheme.brandGradient)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .frame(maxWidth: 620, alignment: .trailing)

                HStack(spacing: 14) {
                    Button {
                        activeSheet = .editMessage(msg)
                    } label: {
                        Label("Sửa & gửi lại", systemImage: "pencil")
                    }
                    Button {
                        Task { await store.branchConversation(atMessageID: msg.id) }
                    } label: {
                        Label("Tách nhánh", systemImage: "arrow.triangle.branch")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let reasoning = msg.reasoningContent, !reasoning.isEmpty {
                        DisclosureGroup("Quá trình suy luận") {
                            Text(reasoning)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 4)
                        }
                        .font(.caption.bold())
                        .padding(10)
                        .background(FostaTheme.elevatedBackground(colorScheme))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    if !msg.content.isEmpty {
                        RichMessageRendererView(content: msg.content)
                    } else if let err = msg.errorSummary {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(FostaTheme.danger)
                    }

                    if msg.isInterrupted {
                        Label("Phản hồi bị gián đoạn — nội dung đã lưu phần nhận được.", systemImage: "exclamationmark.triangle")
                            .font(.caption2)
                            .foregroundStyle(FostaTheme.warning)
                    }

                    // Action bar + Token usage badge
                    HStack(spacing: 14) {
                        Button {
                            #if canImport(UIKit)
                            UIPasteboard.general.string = msg.content
                            #endif
                            FostaHaptics.impact(.light)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }

                        ShareLink(item: msg.content) {
                            Image(systemName: "square.and.arrow.up")
                        }

                        Button {
                            store.regenerateResponse(messageID: msg.id)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(store.isStreaming)

                        Button {
                            Task { await store.branchConversation(atMessageID: msg.id) }
                        } label: {
                            Image(systemName: "arrow.triangle.branch")
                        }

                        Spacer()

                        if let usage = msg.usage {
                            Text(usageBadgeText(usage))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                }
                .padding(14)
                .background(FostaTheme.cardBackground(colorScheme))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(FostaTheme.subtleBorder(colorScheme), lineWidth: 1))
            }
        }
        .frame(maxWidth: .infinity, alignment: msg.role == .user ? .trailing : .leading)
    }

    private var streamingBubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                if let toolName = store.activeToolBanner {
                    Text("Đang thực thi công cụ: \(toolName)…")
                        .font(.caption.bold())
                        .foregroundStyle(FostaTheme.brandPrimary)
                } else {
                    Text("Đang phản hồi…")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }
            }

            if !store.streamingReasoning.isEmpty {
                DisclosureGroup("Suy luận trực tiếp") {
                    Text(store.streamingReasoning)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption.bold())
            }

            if !store.streamingContent.isEmpty {
                RichMessageRendererView(content: store.streamingContent)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FostaTheme.cardBackground(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(FostaTheme.brandPrimary.opacity(0.35), lineWidth: 1))
    }

    private func toolMessagePill(_ msg: ChatMessage) -> some View {
        DisclosureGroup {
            Text(msg.content)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } label: {
            Label("Kết quả công cụ: \(msg.toolName ?? "tool")", systemImage: "wrench.and.screwdriver.fill")
                .font(.caption.bold())
                .foregroundStyle(FostaTheme.brandSecondary)
        }
        .padding(10)
        .background(FostaTheme.elevatedBackground(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Composer

    private var composerSection: some View {
        VStack(spacing: 8) {
            if store.isImportingFiles || !store.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if store.isImportingFiles {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("Đang đọc tệp…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(FostaTheme.elevatedBackground(colorScheme))
                            .clipShape(Capsule())
                        }

                        ForEach(store.pendingAttachments) { att in
                            HStack(spacing: 6) {
                                Image(systemName: att.isImage ? "photo" : (att.extractionStatus == .unsupported || att.extractionStatus == .failed ? "exclamationmark.triangle.fill" : "doc.text.fill"))
                                    .foregroundStyle(att.extractionStatus == .unsupported || att.extractionStatus == .failed ? FostaTheme.warning : FostaTheme.brandPrimary)
                                Text(att.filename)
                                    .font(.caption)
                                    .lineLimit(1)
                                Button {
                                    store.pendingAttachments.removeAll { $0.id == att.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(FostaTheme.elevatedBackground(colorScheme))
                            .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            activeSheet = .documentPicker
                        }
                    } label: {
                        Label("Chọn tệp từ Files (PDF, DOCX, XLSX, ZIP, Code...)", systemImage: "folder")
                    }
                    Button {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            showPhotosPicker = true
                        }
                    } label: {
                        Label("Chọn ảnh (Vision + OCR)", systemImage: "photo.on.rectangle")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(FostaTheme.brandPrimary)
                }
                .padding(.bottom, 4)

                TextField("Nhập tin nhắn cho Fosta AI…", text: $composerText, axis: .vertical)
                    .lineLimit(1...6)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(FostaTheme.cardBackground(colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .overlay(RoundedRectangle(cornerRadius: 20).stroke(FostaTheme.subtleBorder(colorScheme), lineWidth: 1))

                if store.isStreaming {
                    Button {
                        store.stopGeneration()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(FostaTheme.danger)
                    }
                    .padding(.bottom, 3)
                } else {
                    Button {
                        let text = composerText
                        composerText = ""
                        store.sendUserMessage(text)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(canSend ? FostaTheme.brandPrimary : Color.secondary.opacity(0.4))
                    }
                    .disabled(!canSend)
                    .padding(.bottom, 3)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .background(.ultraThinMaterial)
    }

    private var canSend: Bool {
        !store.isImportingFiles &&
        (!composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.pendingAttachments.isEmpty)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(FostaTheme.danger)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                store.lastErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.bold())
            }
        }
        .padding(10)
        .background(FostaTheme.danger.opacity(0.14))
    }

    private var resumableAgentsBanner: some View {
        HStack {
            Label("Có \(store.resumableRunsCount) tác vụ Agent có checkpoint chờ khôi phục", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption.bold())
            Spacer()
            Button("Mở Agents") {
                store.selectedSection = .agents
            }
            .font(.caption.bold())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(FostaTheme.brandPrimary.opacity(0.15))
    }

    private func usageBadgeText(_ usage: TokenUsage) -> String {
        var parts = ["\(usage.totalTokens) tok"]
        if usage.reasoningTokens > 0 {
            parts.append("(\(usage.reasoningTokens) suy luận)")
        }
        if let cost = usage.estimatedCostUSD {
            parts.append(String(format: "$%.4f", cost))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Generation Parameters Sheet

struct GenerationParametersSheet: View {
    @Binding var parameters: GenerationParameters
    let activeModel: AIModelDescriptor?
    @Environment(\.dismiss) private var dismiss

    @State private var maxTokensText: String = ""
    @State private var useCustomTemperature: Bool = true
    @State private var useCustomTopP: Bool = false
    @State private var tempValue: Double = 0.7
    @State private var topPValue: Double = 0.95

    var body: some View {
        NavigationStack {
            Form {
                Section("System Prompt") {
                    TextEditor(text: $parameters.systemPrompt)
                        .frame(minHeight: 100)
                }

                Section("Mức độ suy luận (Reasoning Effort)") {
                    if activeModel?.capabilities.supportsReasoningEffort == false {
                        Text("Model hiện tại được đánh dấu không hỗ trợ Reasoning Effort — tham số này sẽ không được gửi lên API.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Picker("Reasoning Effort", selection: Binding(
                        get: { parameters.reasoningEffort },
                        set: { parameters.reasoningEffort = $0 }
                    )) {
                        Text("Mặc định của Model").tag(ReasoningEffort?.none)
                        ForEach(ReasoningEffort.allCases) { effort in
                            Text(effort.displayName).tag(Optional(effort))
                        }
                    }
                }

                Section("Tham số sinh (chỉ gửi khi Model hỗ trợ)") {
                    Toggle("Bật Streaming SSE", isOn: $parameters.stream)
                    Toggle("Sử dụng Bộ nhớ (Memory)", isOn: $parameters.enableMemory)
                    Toggle("Cho phép Tool Calling", isOn: $parameters.enableTools)

                    Toggle("Tùy chỉnh Temperature", isOn: $useCustomTemperature)
                    if useCustomTemperature {
                        VStack(alignment: .leading) {
                            Text(String(format: "Temperature: %.2f", tempValue))
                            Slider(value: $tempValue, in: 0...2, step: 0.05)
                        }
                    }

                    Toggle("Tùy chỉnh Top P", isOn: $useCustomTopP)
                    if useCustomTopP {
                        VStack(alignment: .leading) {
                            Text(String(format: "Top P: %.2f", topPValue))
                            Slider(value: $topPValue, in: 0.05...1.0, step: 0.05)
                        }
                    }

                    TextField("Max Tokens (để trống = không giới hạn từ app)", text: $maxTokensText)
                        .keyboardType(.numberPad)
                }
            }
            .navigationTitle("Tham số AI")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                useCustomTemperature = parameters.temperature != nil
                tempValue = parameters.temperature ?? 0.7
                useCustomTopP = parameters.topP != nil
                topPValue = parameters.topP ?? 0.95
                maxTokensText = parameters.maxTokens.map(String.init) ?? ""
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") {
                        parameters.temperature = useCustomTemperature ? tempValue : nil
                        parameters.topP = useCustomTopP ? topPValue : nil
                        parameters.maxTokens = Int(maxTokensText.trimmingCharacters(in: .whitespaces))
                        dismiss()
                    }
                    .bold()
                }
            }
        }
    }
}

struct EditMessageSheet: View {
    @State var draft: String
    let onSubmit: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    init(initialText: String, onSubmit: @escaping (String) -> Void) {
        _draft = State(initialValue: initialText)
        self.onSubmit = onSubmit
    }

    var body: some View {
        NavigationStack {
            VStack {
                TextEditor(text: $draft)
                    .padding()
            }
            .navigationTitle("Chỉnh sửa & Gửi lại")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Gửi lại") {
                        onSubmit(draft)
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
