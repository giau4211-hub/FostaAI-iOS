import UIKit
import UniformTypeIdentifiers

/// Real iOS Share Sheet Extension allowing users to send files (PDF, DOCX, images, code, ZIP, text)
/// from any iOS app directly into Fosta AI's shared App Group inbox.
final class ShareViewController: UIViewController {
    private let appGroupID = "group.ai.fosta.client"
    private let statusLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        statusLabel.text = "Đang chuyển tệp vào Fosta AI…"
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])

        Task {
            await handleSharedItems()
        }
    }

    private func handleSharedItems() async {
        guard let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            finish(message: "Chưa cấu hình App Group \(appGroupID).")
            return
        }
        let inbox = groupURL.appendingPathComponent("SharedInbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)

        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            finish(message: "Không có dữ liệu chia sẻ.")
            return
        }

        var importedCount = 0
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if let url = try? await loadItemURL(provider, typeIdentifier: UTType.fileURL.identifier) {
                        let dest = inbox.appendingPathComponent("\(UUID().uuidString)_\(url.lastPathComponent)")
                        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                            importedCount += 1
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = try? await loadPlainText(provider) {
                        let dest = inbox.appendingPathComponent("shared_\(Int(Date().timeIntervalSince1970)).txt")
                        if (try? text.write(to: dest, atomically: true, encoding: .utf8)) != nil {
                            importedCount += 1
                        }
                    }
                }
            }
        }

        finish(message: importedCount > 0 ? "Đã gửi \(importedCount) mục tới Fosta AI." : "Không tìm thấy tệp tương thích.")
    }

    private func loadItemURL(_ provider: NSItemProvider, typeIdentifier: String) async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: item as? URL)
                }
            }
        }
    }

    private func loadPlainText(_ provider: NSItemProvider) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: item as? String)
                }
            }
        }
    }

    @MainActor
    private func finish(message: String) {
        statusLabel.text = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
    }
}
