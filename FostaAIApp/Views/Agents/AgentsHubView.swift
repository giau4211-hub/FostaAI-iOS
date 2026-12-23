import SwiftUI
import FostaCore

public struct AgentsHubView: View {
    @Bindable var store: FostaAppStore
    @State private var goalInput: String = ""
    @State private var maxIterations: Double = 8
    @State private var maxDurationSec: Double = 180
    @State private var maxTokens: Double = 80_000
    @State private var showRemoteWorkerSheet = false
    @State private var selectedRun: AgentRunState?

    public init(store: FostaAppStore) {
        self.store = store
    }

    public var body: some View {
        List {
            Section {
                TextField("Mô tả mục tiêu nhiều bước cho đội ngũ AI Agent…", text: $goalInput, axis: .vertical)
                    .lineLimit(2...5)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Giới hạn vòng lặp: \(Int(maxIterations)) bước").font(.caption)
                    Slider(value: $maxIterations, in: 2...20, step: 1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Giới hạn thời gian: \(Int(maxDurationSec)) giây").font(.caption)
                    Slider(value: $maxDurationSec, in: 30...600, step: 30)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Giới hạn Token: \(Int(maxTokens))").font(.caption)
                    Slider(value: $maxTokens, in: 10_000...250_000, step: 10_000)
                }

                Button {
                    let guardrails = AgentGuardrails(
                        maxIterations: Int(maxIterations),
                        maxDurationSeconds: maxDurationSec,
                        maxTotalTokens: Int(maxTokens)
                    )
                    let goal = goalInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    goalInput = ""
                    store.startAgentRun(goal: goal, guardrails: guardrails)
                    FostaHaptics.impact(.medium)
                } label: {
                    Label("Khởi chạy Multi-Agent Workflow", systemImage: "play.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .disabled(goalInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("Lead + Specialist Agents")
            } footer: {
                Text("Lead Agent sẽ lập kế hoạch, chia việc song song cho Research / Coding / Analysis / Planning / Testing / Review Agents, tự lưu checkpoint SQLite sau mỗi bước và tuân thủ giới hạn chi phí.")
            }

            Section {
                Button {
                    showRemoteWorkerSheet = true
                } label: {
                    Label("Cấu hình Remote Worker (Chạy nền 24/7)", systemImage: "cloud.bolt.fill")
                }
            } footer: {
                Text("Lưu ý trung thực về iOS: Hệ điều hành iOS giới hạn thời gian chạy tiến trình nền cục bộ. Khi quay lại app, các tác vụ sẽ tiếp tục từ checkpoint; nếu cần chạy 24/7 khi đóng app, hãy dùng Remote Worker.")
            }

            Section("Lịch sử & Trạng thái Agent (\(store.agentRuns.count))") {
                if store.agentRuns.isEmpty {
                    Text("Chưa có phiên chạy Agent nào.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.agentRuns) { run in
                        Button {
                            selectedRun = run
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    statusBadge(run.status)
                                    Spacer()
                                    Text("v\(run.checkpointVersion) · \(run.totalTokensUsed) tok")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Text(run.goal)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)

                                let doneCount = run.subtasks.filter { $0.status == .completed }.count
                                if !run.subtasks.isEmpty {
                                    ProgressView(value: Double(doneCount), total: Double(run.subtasks.count))
                                        .tint(FostaTheme.brandPrimary)
                                }

                                if run.status == .pausedByGuardrail || run.status == .running || run.status == .failed {
                                    HStack {
                                        Button("Tiếp tục từ Checkpoint") {
                                            store.resumeAgentRun(id: run.id)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    }
                                    .padding(.top, 2)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button(role: .destructive) {
                                Task {
                                    try? await store.container.agentOrchestrator.deleteRun(id: run.id)
                                    await store.refreshAllState()
                                }
                            } label: { Label("Xóa", systemImage: "trash") }
                        }
                    }
                }
            }
        }
        .navigationTitle("AI Agents")
        .sheet(item: $selectedRun) { run in
            AgentRunDetailSheet(store: store, runID: run.id)
        }
        .sheet(isPresented: $showRemoteWorkerSheet) {
            RemoteWorkerSettingsSheet(store: store)
        }
    }

    private func statusBadge(_ status: AgentTaskStatus) -> some View {
        let color: Color
        let label: String
        switch status {
        case .pending: color = .secondary; label = "Đang chờ"
        case .running: color = FostaTheme.brandPrimary; label = "Đang chạy"
        case .completed: color = FostaTheme.success; label = "Hoàn tất"
        case .failed: color = FostaTheme.danger; label = "Lỗi"
        case .pausedByGuardrail: color = FostaTheme.warning; label = "Tạm dừng (Guardrail)"
        case .cancelled: color = .secondary; label = "Đã hủy"
        }
        return Text(label)
            .font(.caption2.bold())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

struct AgentRunDetailSheet: View {
    @Bindable var store: FostaAppStore
    let runID: UUID
    @Environment(\.dismiss) private var dismiss

    private var run: AgentRunState? {
        store.agentRuns.first(where: { $0.id == runID })
    }

    var body: some View {
        NavigationStack {
            if let run {
                List {
                    Section("Mục tiêu & Thống kê") {
                        Text(run.goal).font(.subheadline)
                        LabeledContent("Trạng thái", value: run.status.rawValue)
                        LabeledContent("Vòng lặp", value: "\(run.iterationsExecuted) / \(run.guardrails.maxIterations)")
                        LabeledContent("Token đã dùng", value: "\(run.totalTokensUsed) / \(run.guardrails.maxTotalTokens)")
                        LabeledContent("Checkpoint", value: "#\(run.checkpointVersion)")
                        if let reason = run.failureReason {
                            Text(reason).font(.caption).foregroundStyle(FostaTheme.warning)
                        }
                    }

                    Section("Tiến độ từng Agent (\(run.subtasks.count))") {
                        ForEach(run.subtasks) { task in
                            DisclosureGroup {
                                if let output = task.output {
                                    RichMessageRendererView(content: output)
                                        .padding(.top, 6)
                                } else if let err = task.errorMessage {
                                    Text(err).font(.caption).foregroundStyle(FostaTheme.danger)
                                } else {
                                    Text(task.instructions).font(.caption).foregroundStyle(.secondary)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("[\(task.assignedRole.displayName)] \(task.title)")
                                        .font(.subheadline.weight(.semibold))
                                    Text("Trạng thái: \(task.status.rawValue) · \(task.tokensUsed) tok")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    if let review = run.reviewNotes, !review.isEmpty {
                        Section("Self-Review (Review Agent)") {
                            RichMessageRendererView(content: review)
                        }
                    }

                    if let finalReport = run.finalReport, !finalReport.isEmpty {
                        Section("Báo cáo tổng hợp (Lead Agent)") {
                            RichMessageRendererView(content: finalReport)
                        }
                    }
                }
                .navigationTitle("Chi tiết Agent Run")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if run.status == .running {
                            Button("Dừng", role: .destructive) {
                                Task {
                                    try? await store.container.agentOrchestrator.cancelRun(id: run.id)
                                    await store.refreshAllState()
                                }
                            }
                        } else if run.status != .completed {
                            Button("Resume") {
                                store.resumeAgentRun(id: run.id)
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Đóng") { dismiss() }
                    }
                }
            } else {
                Text("Không tìm thấy dữ liệu Agent Run.")
            }
        }
    }
}

struct RemoteWorkerSettingsSheet: View {
    @Bindable var store: FostaAppStore
    @Environment(\.dismiss) private var dismiss

    @State private var endpointURL: String = ""
    @State private var bearerToken: String = ""
    @State private var isEnabled: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Bật Remote Worker 24/7", isOn: $isEnabled)
                    TextField("Worker Endpoint URL (HTTPS)", text: $endpointURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Bearer Token (lưu trong Keychain)", text: $bearerToken)
                } footer: {
                    Text("Khi bật, các tác vụ dài hạn có thể được ủy thác sang backend worker của riêng bạn để chạy liên tục 24/7 ngay cả khi đóng app iOS.")
                }
            }
            .navigationTitle("Remote Worker")
            .task {
                let current = await store.container.backgroundManager.currentRemoteWorkerConfig()
                endpointURL = current.endpointURL
                isEnabled = current.isEnabled
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        Task {
                            let cfg = RemoteWorkerConfig(endpointURL: endpointURL, isEnabled: isEnabled)
                            try? await store.container.backgroundManager.configureRemoteWorker(
                                cfg,
                                bearerToken: bearerToken.isEmpty ? nil : bearerToken
                            )
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}
