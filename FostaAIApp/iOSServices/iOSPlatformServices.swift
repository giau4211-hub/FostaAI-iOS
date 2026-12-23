import Foundation
import SwiftUI
import UniformTypeIdentifiers
import FostaCore
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Vision)
import Vision
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

// MARK: - Reliable iOS Document Picker & Coordinated File Reader

public enum FostaFileImportError: Error, LocalizedError {
    case directoryNotSupported(String)
    case unreadableFile(String)
    case fileTooLarge(String, maxMB: Int)

    public var errorDescription: String? {
        switch self {
        case .directoryNotSupported(let name):
            return "'\(name)' là thư mục/gói tài liệu, vui lòng nén thành .zip hoặc chọn từng tệp cụ thể."
        case .unreadableFile(let msg):
            return "Không thể đọc dữ liệu tệp: \(msg)"
        case .fileTooLarge(let name, let maxMB):
            return "Tệp '\(name)' vượt quá giới hạn dung lượng \(maxMB) MB cho một lần đính kèm."
        }
    }
}

public enum FostaFileReaderHelper {
    public static let maxAttachmentBytes: Int64 = 100 * 1024 * 1024 // 100 MB

    /// Broad, iOS-safe UTType list covering PDF, Office (DOCX/XLSX/PPTX), text, code, JSON, CSV, HTML, XML, ZIP, images, audio, video.
    /// Avoids `.folder` so users cannot accidentally select raw directories that fail `Data(contentsOf:)`.
    public static var supportedChatContentTypes: [UTType] {
        var types: [UTType] = [
            .data,
            .content,
            .pdf,
            .plainText,
            .text,
            .sourceCode,
            .json,
            .commaSeparatedText,
            .html,
            .xml,
            .zip,
            .archive,
            .image,
            .audio,
            .movie
        ]
        let extraIdentifiers = [
            "org.openxmlformats.wordprocessingml.document",
            "org.openxmlformats.spreadsheetml.sheet",
            "org.openxmlformats.presentationml.presentation",
            "com.microsoft.word.doc",
            "com.microsoft.excel.xls",
            "com.microsoft.powerpoint.ppt",
            "net.daringfireball.markdown"
        ]
        for ident in extraIdentifiers {
            if let ut = UTType(ident) {
                types.append(ut)
            }
        }
        return types
    }

    /// Safely reads any iOS file URL (local, Files app security-scoped, or iCloud Drive) using
    /// `startAccessingSecurityScopedResource` + `NSFileCoordinator` before crossing actor boundaries.
    public static func readCoordinatedData(from url: URL) throws -> (data: Data, filename: String) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let filename = url.lastPathComponent
        var coordinatorError: NSError?
        var readResult: Result<Data, Error>?

        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinatorError) { coordinatedURL in
            do {
                let resourceValues = try? coordinatedURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                if resourceValues?.isDirectory == true {
                    readResult = .failure(FostaFileImportError.directoryNotSupported(filename))
                    return
                }
                if let size = resourceValues?.fileSize, Int64(size) > maxAttachmentBytes {
                    readResult = .failure(FostaFileImportError.fileTooLarge(filename, maxMB: 100))
                    return
                }
                let data = try Data(contentsOf: coordinatedURL, options: [.mappedIfSafe])
                readResult = .success(data)
            } catch {
                readResult = .failure(error)
            }
        }

        if let coordinatorError {
            throw FostaFileImportError.unreadableFile(coordinatorError.localizedDescription)
        }
        switch readResult {
        case .success(let data):
            return (data, filename)
        case .failure(let error):
            throw error
        case .none:
            throw FostaFileImportError.unreadableFile("Hệ thống iOS không trả về dữ liệu cho '\(filename)'.")
        }
    }
}

#if canImport(UIKit)
/// Native `UIDocumentPickerViewController` wrapper using `asCopy: true`.
/// Using `asCopy: true` guarantees iOS downloads iCloud/File Provider files and copies them
/// into the app sandbox with full read permissions, eliminating NSCocoaErrorDomain 257 errors.
public struct FostaDocumentPicker: UIViewControllerRepresentable {
    public let contentTypes: [UTType]
    public let allowsMultipleSelection: Bool
    public let onPick: ([URL]) -> Void
    public let onCancel: () -> Void

    public init(
        contentTypes: [UTType],
        allowsMultipleSelection: Bool = true,
        onPick: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        self.contentTypes = contentTypes
        self.allowsMultipleSelection = allowsMultipleSelection
        self.onPick = onPick
        self.onCancel = onCancel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
#endif

/// Real on-device OCR using Apple Vision (`VNRecognizeTextRequest`) supporting Vietnamese & English.
public final class VisionImageOCRProvider: ImageOCRProviding, @unchecked Sendable {
    public init() {}

    public func recognizeText(from imageData: Data) async throws -> String {
        #if canImport(Vision)
        return try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { req, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
                let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                continuation.resume(returning: lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["vi-VN", "en-US"]

            let handler = VNImageRequestHandler(data: imageData, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
        #else
        return ""
        #endif
    }
}

/// Real audio/video metadata inspector using AVFoundation.
public final class AVMediaMetadataProvider: MediaMetadataProviding, @unchecked Sendable {
    public init() {}

    public func inspectMedia(at url: URL) async -> String {
        #if canImport(AVFoundation)
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            let tracks = try await asset.load(.tracks)
            let seconds = CMTimeGetSeconds(duration)
            let durationStr = seconds.isFinite ? String(format: "%.1f giây", seconds) : "không rõ thời lượng"
            let mediaTypes = tracks.map { $0.mediaType.rawValue }.joined(separator: ", ")
            return "Thời lượng: \(durationStr); Track: \(mediaTypes)"
        } catch {
            return "Không đọc được siêu dữ liệu đa phương tiện (\(error.localizedDescription))"
        }
        #else
        return "Tệp media cục bộ"
        #endif
    }
}

/// Coordinates iOS `BGTaskScheduler` registration, local notifications, and Share Extension inbox handoff.
public final class FostaPlatformCoordinator: @unchecked Sendable {
    public static let appGroupIdentifier = "group.ai.fosta.client"

    public init() {}

    public func registerBackgroundTasks(onResumeAgents: @escaping @Sendable () async -> Void) {
        #if canImport(BackgroundTasks) && os(iOS)
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: BackgroundTaskManager.processingTaskIdentifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task {
                await onResumeAgents()
                processingTask.setTaskCompleted(success: true)
            }
            processingTask.expirationHandler = {
                work.cancel()
            }
        }
        #endif
    }

    public func scheduleBackgroundProcessingIfNeeded() {
        #if canImport(BackgroundTasks) && os(iOS)
        let request = BGProcessingTaskRequest(identifier: BackgroundTaskManager.processingTaskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    public func requestNotificationPermission() async {
        #if canImport(UserNotifications)
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        #endif
    }

    public func postLocalNotification(title: String, body: String) {
        #if canImport(UserNotifications)
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
        #endif
    }

    /// Reads files handed off from `FostaShareExtension` via shared App Group inbox folder.
    public func consumeSharedInboxFiles() -> [URL] {
        guard let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier) else {
            return []
        }
        let inbox = groupURL.appendingPathComponent("SharedInbox")
        guard let items = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else {
            return []
        }
        return items
    }
}
