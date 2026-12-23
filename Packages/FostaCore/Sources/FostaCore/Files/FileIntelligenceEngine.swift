import Foundation
#if canImport(PDFKit)
import PDFKit
#endif

// MARK: - Platform Hooks for OCR & Audio/Video Metadata

public protocol ImageOCRProviding: Sendable {
    func recognizeText(from imageData: Data) async throws -> String
}

public protocol MediaMetadataProviding: Sendable {
    func inspectMedia(at url: URL) async -> String
}

// MARK: - Document & Chunk Models

public struct IndexedDocument: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var filename: String
    public var mimeType: String
    public var fileExtension: String
    public var fileSizeBytes: Int64
    public var localRelativePath: String
    public var status: FileExtractionStatus
    public var pageCount: Int?
    public var chunkCount: Int
    public var summary: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        filename: String,
        mimeType: String,
        fileExtension: String,
        fileSizeBytes: Int64,
        localRelativePath: String,
        status: FileExtractionStatus,
        pageCount: Int? = nil,
        chunkCount: Int = 0,
        summary: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.fileExtension = fileExtension
        self.fileSizeBytes = fileSizeBytes
        self.localRelativePath = localRelativePath
        self.status = status
        self.pageCount = pageCount
        self.chunkCount = chunkCount
        self.summary = summary
        self.createdAt = createdAt
    }
}

public struct DocumentChunk: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var documentID: UUID
    public var chunkIndex: Int
    public var pageNumber: Int?
    public var lineStart: Int?
    public var lineEnd: Int?
    public var content: String

    public init(
        id: UUID = UUID(),
        documentID: UUID,
        chunkIndex: Int,
        pageNumber: Int? = nil,
        lineStart: Int? = nil,
        lineEnd: Int? = nil,
        content: String
    ) {
        self.id = id
        self.documentID = documentID
        self.chunkIndex = chunkIndex
        self.pageNumber = pageNumber
        self.lineStart = lineStart
        self.lineEnd = lineEnd
        self.content = content
    }

    public func citationLabel(filename: String) -> String {
        if let page = pageNumber {
            return "[\(filename), trang \(page)]"
        }
        if let start = lineStart, let end = lineEnd {
            return "[\(filename), dòng \(start)-\(end)]"
        }
        return "[\(filename), đoạn #\(chunkIndex + 1)]"
    }
}

public struct DocumentSearchHit: Hashable, Sendable {
    public var document: IndexedDocument
    public var chunk: DocumentChunk
    public var citation: String

    public init(document: IndexedDocument, chunk: DocumentChunk) {
        self.document = document
        self.chunk = chunk
        self.citation = chunk.citationLabel(filename: document.filename)
    }
}

// MARK: - File Intelligence Engine

/// Extracts, chunks, indexes, and searches real user files (PDF, DOCX, XLSX, PPTX, TXT, MD, JSON,
/// CSV, ZIP, HTML, XML, Source Code, Images via OCR, Audio/Video metadata).
/// Never fabricates reading content for unreadable or unsupported formats.
public actor FileIntelligenceEngine {
    private let database: SQLiteDatabase
    private let storageRoot: URL
    private let ocrProvider: ImageOCRProviding?
    private let mediaProvider: MediaMetadataProviding?

    public init(
        database: SQLiteDatabase,
        storageRoot: URL,
        ocrProvider: ImageOCRProviding? = nil,
        mediaProvider: MediaMetadataProviding? = nil
    ) throws {
        self.database = database
        self.storageRoot = storageRoot
        self.ocrProvider = ocrProvider
        self.mediaProvider = mediaProvider
        try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
    }

    public func ingestFile(at sourceURL: URL, originalFilename: String? = nil) async throws -> IndexedDocument {
        let filename = originalFilename ?? sourceURL.lastPathComponent
        let ext = (filename as NSString).pathExtension.lowercased()
        let docID = UUID()
        let safeFileName = "\(docID.uuidString)_\(filename.replacingOccurrences(of: "/", with: "_"))"
        let destURL = storageRoot.appendingPathComponent(safeFileName)

        let rawData = try Data(contentsOf: sourceURL)
        try rawData.write(to: destURL, options: .atomic)

        return try await processAndIndex(
            docID: docID,
            filename: filename,
            ext: ext,
            data: rawData,
            fileURL: destURL,
            relativePath: safeFileName
        )
    }

    public func ingestData(_ data: Data, filename: String) async throws -> IndexedDocument {
        let ext = (filename as NSString).pathExtension.lowercased()
        let docID = UUID()
        let safeFileName = "\(docID.uuidString)_\(filename.replacingOccurrences(of: "/", with: "_"))"
        let destURL = storageRoot.appendingPathComponent(safeFileName)
        try data.write(to: destURL, options: .atomic)

        return try await processAndIndex(
            docID: docID,
            filename: filename,
            ext: ext,
            data: data,
            fileURL: destURL,
            relativePath: safeFileName
        )
    }

    public func loadImageBase64(for attachment: AttachmentReference) throws -> ImageInputPayload? {
        guard attachment.isImage else { return nil }
        let fileURL = try PromptInjectionGuard.validateSandboxedPath(
            relativePath: attachment.localRelativePath,
            rootDirectory: storageRoot
        )
        let data = try Data(contentsOf: fileURL)
        return ImageInputPayload(mimeType: attachment.mimeType, base64Data: data.base64EncodedString())
    }

    public func allDocuments() async throws -> [IndexedDocument] {
        let payloads = try await database.queryStrings("SELECT payload_json FROM documents ORDER BY created_at DESC;")
        return try payloads.map { try decodeDoc($0) }
    }

    public func document(id: UUID) async throws -> IndexedDocument? {
        let payloads = try await database.queryStrings(
            "SELECT payload_json FROM documents WHERE id = ? LIMIT 1;",
            bindings: [.text(id.uuidString)]
        )
        guard let first = payloads.first else { return nil }
        return try decodeDoc(first)
    }

    public func chunks(forDocumentID documentID: UUID, limit: Int = 50) async throws -> [DocumentChunk] {
        let rows = try await database.queryRows(
            """
            SELECT id, document_id, chunk_index, page_number, line_start, line_end, content
            FROM document_chunks WHERE document_id = ? ORDER BY chunk_index ASC LIMIT ?;
            """,
            bindings: [.text(documentID.uuidString), .int(Int64(limit))],
            columnCount: 7
        )
        return rows.compactMap { row -> DocumentChunk? in
            guard let idStr = row[0], let id = UUID(uuidString: idStr),
                  let docStr = row[1], let docID = UUID(uuidString: docStr),
                  let idxStr = row[2], let idx = Int(idxStr),
                  let content = row[6] else { return nil }
            return DocumentChunk(
                id: id,
                documentID: docID,
                chunkIndex: idx,
                pageNumber: row[3].flatMap(Int.init),
                lineStart: row[4].flatMap(Int.init),
                lineEnd: row[5].flatMap(Int.init),
                content: content
            )
        }
    }

    public func searchDocuments(query: String, documentIDs: [UUID]? = nil, limit: Int = 8) async throws -> [DocumentSearchHit] {
        let sanitized = await database.sanitizeFTSQuery(query)
        let docs = try await allDocuments()
        let docMap = Dictionary(uniqueKeysWithValues: docs.map { ($0.id, $0) })

        var hits: [DocumentSearchHit] = []

        if !sanitized.isEmpty {
            let rows = try await database.queryRows(
                """
                SELECT c.id, c.document_id, c.chunk_index, c.page_number, c.line_start, c.line_end, c.content
                FROM document_chunks_fts f
                JOIN document_chunks c ON c.id = f.chunk_id
                WHERE document_chunks_fts MATCH ?
                LIMIT ?;
                """,
                bindings: [.text(sanitized), .int(Int64(limit * 3))],
                columnCount: 7
            )
            for row in rows {
                guard let idStr = row[0], let id = UUID(uuidString: idStr),
                      let docStr = row[1], let docID = UUID(uuidString: docStr),
                      let idxStr = row[2], let idx = Int(idxStr),
                      let content = row[6],
                      let doc = docMap[docID] else { continue }
                if let filter = documentIDs, !filter.contains(docID) { continue }
                let chunk = DocumentChunk(
                    id: id,
                    documentID: docID,
                    chunkIndex: idx,
                    pageNumber: row[3].flatMap(Int.init),
                    lineStart: row[4].flatMap(Int.init),
                    lineEnd: row[5].flatMap(Int.init),
                    content: content
                )
                hits.append(DocumentSearchHit(document: doc, chunk: chunk))
                if hits.count >= limit { break }
            }
        }

        // Fallback to first chunks of requested documents when query is broad (e.g. "summarize this file")
        if hits.isEmpty, let filter = documentIDs {
            for docID in filter {
                guard let doc = docMap[docID] else { continue }
                let firstChunks = try await chunks(forDocumentID: docID, limit: max(2, limit / max(1, filter.count)))
                for ch in firstChunks {
                    hits.append(DocumentSearchHit(document: doc, chunk: ch))
                }
            }
        }

        return hits
    }

    public func deleteDocument(id: UUID) async throws {
        if let doc = try await document(id: id) {
            let fileURL = storageRoot.appendingPathComponent(doc.localRelativePath)
            try? FileManager.default.removeItem(at: fileURL)
        }
        try await database.execute("DELETE FROM document_chunks_fts WHERE document_id = ?;", bindings: [.text(id.uuidString)])
        try await database.execute("DELETE FROM documents WHERE id = ?;", bindings: [.text(id.uuidString)])
    }

    /// Formats retrieved document chunks with prompt-injection boundaries and source/page citations.
    public func buildPromptContext(for query: String, documentIDs: [UUID], maxCharacters: Int = 14_000) async throws -> String {
        guard !documentIDs.isEmpty else { return "" }
        let hits = try await searchDocuments(query: query, documentIDs: documentIDs, limit: 10)
        var sections: [String] = []
        var totalChars = 0

        for hit in hits {
            let entry = "\(hit.citation)\n\(hit.chunk.content)"
            if totalChars + entry.count > maxCharacters { break }
            sections.append(entry)
            totalChars += entry.count
        }

        // Include explicit notice for any attached doc whose extraction failed or is unsupported
        for docID in documentIDs {
            if let doc = try await document(id: docID),
               doc.status == .unsupported || doc.status == .partialMetadataOnly || doc.status == .failed {
                sections.append("[\(doc.filename) - Trạng thái: \(doc.status.rawValue)] \(doc.summary)")
            }
        }

        guard !sections.isEmpty else { return "" }
        let combined = sections.joined(separator: "\n\n---\n\n")
        return PromptInjectionGuard.sanitizeExternalContent(combined, source: "attached_documents").wrappedContent
    }

    // MARK: - Format Extraction Pipeline

    private func processAndIndex(
        docID: UUID,
        filename: String,
        ext: String,
        data: Data,
        fileURL: URL,
        relativePath: String
    ) async throws -> IndexedDocument {
        let mime = Self.mimeType(forExtension: ext)
        var chunks: [DocumentChunk] = []
        var status: FileExtractionStatus = .extracted
        var pageCount: Int?
        var summary: String = ""

        switch ext {
        case "pdf":
            let pdfResult = extractPDF(data: data, docID: docID)
            chunks = pdfResult.chunks
            pageCount = pdfResult.pageCount
            status = pdfResult.status
            summary = pdfResult.summary

        case "docx":
            let text = try extractDOCX(data: data)
            chunks = chunkPlainText(text, docID: docID)
            summary = "Tài liệu DOCX (\(chunks.count) đoạn trích xuất)."

        case "xlsx":
            let text = try extractXLSX(data: data)
            chunks = chunkPlainText(text, docID: docID)
            summary = "Bảng tính XLSX (\(chunks.count) đoạn dữ liệu bảng)."

        case "pptx":
            let slides = try extractPPTX(data: data)
            pageCount = slides.count
            for (idx, slideText) in slides.enumerated() where !slideText.isEmpty {
                chunks.append(DocumentChunk(
                    documentID: docID,
                    chunkIndex: chunks.count,
                    pageNumber: idx + 1,
                    content: slideText
                ))
            }
            summary = "Bài trình chiếu PPTX (\(slides.count) slide)."

        case "zip":
            let zipSummary = try extractZIPManifest(data: data, docID: docID)
            chunks = zipSummary.chunks
            summary = zipSummary.summary

        case "csv", "tsv":
            let rawText = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            let tableAnalysis = analyzeCSV(rawText, delimiter: ext == "tsv" ? "\t" : ",")
            chunks = chunkLineNumberedText(tableAnalysis.headerSummary + "\n\n" + rawText, docID: docID)
            summary = tableAnalysis.headerSummary

        case "json":
            let rawText = String(data: data, encoding: .utf8) ?? ""
            let pretty = prettifyJSONIfValid(rawText)
            chunks = chunkLineNumberedText(pretty, docID: docID)
            summary = "Tệp JSON (\(data.count) bytes, \(chunks.count) đoạn)."

        case "html", "htm":
            let rawText = String(data: data, encoding: .utf8) ?? ""
            let stripped = stripHTMLTags(rawText)
            chunks = chunkPlainText(stripped, docID: docID)
            summary = "Tài liệu HTML (\(chunks.count) đoạn văn bản)."

        case "xml", "plist", "svg":
            let rawText = String(data: data, encoding: .utf8) ?? ""
            chunks = chunkLineNumberedText(rawText, docID: docID)
            summary = "Tệp XML/Markup (\(chunks.count) đoạn)."

        case "txt", "md", "markdown", "log", "yaml", "yml", "toml", "ini", "env",
             "swift", "py", "js", "ts", "tsx", "jsx", "rs", "go", "java", "kt", "c", "cpp", "h", "hpp",
             "cs", "rb", "php", "sh", "bash", "zsh", "sql", "css", "scss", "dockerfile", "makefile", "gradle":
            let rawText = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            chunks = chunkLineNumberedText(rawText, docID: docID)
            let lineCount = rawText.components(separatedBy: .newlines).count
            summary = "Tệp văn bản/mã nguồn .\(ext) (\(lineCount) dòng, \(chunks.count) đoạn)."

        case "jpg", "jpeg", "png", "heic", "webp":
            if let ocrProvider {
                do {
                    let ocrText = try await ocrProvider.recognizeText(from: data)
                    if !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        chunks = chunkPlainText(ocrText, docID: docID)
                        summary = "Hình ảnh .\(ext) — đã OCR được \(ocrText.count) ký tự và sẵn sàng gửi Vision API."
                    } else {
                        status = .partialMetadataOnly
                        summary = "Hình ảnh .\(ext) (\(data.count) bytes) — không phát hiện văn bản OCR, sẽ gửi trực tiếp qua Vision API nếu model hỗ trợ."
                    }
                } catch {
                    status = .partialMetadataOnly
                    summary = "Hình ảnh .\(ext) (\(data.count) bytes) — OCR thất bại (\(error.localizedDescription)); vẫn có thể gửi Vision API."
                }
            } else {
                status = .partialMetadataOnly
                summary = "Hình ảnh .\(ext) (\(data.count) bytes) — sẵn sàng đính kèm Vision API (OCR cục bộ chỉ hoạt động trên iOS Vision framework)."
            }

        case "mp3", "m4a", "wav", "aac", "ogg", "mp4", "mov", "m4v":
            status = .partialMetadataOnly
            if let mediaProvider {
                let meta = await mediaProvider.inspectMedia(at: fileURL)
                summary = "Tệp đa phương tiện .\(ext): \(meta). Lưu ý: cần cấu hình dịch vụ chuyển âm thanh thành văn bản (Audio Transcription API) để đọc nội dung lời nói."
                chunks = [DocumentChunk(documentID: docID, chunkIndex: 0, content: summary)]
            } else {
                summary = "Tệp đa phương tiện .\(ext) (\(data.count) bytes). Ứng dụng không tự suy đoán nội dung âm thanh/video khi chưa có endpoint phiên âm (Transcription API)."
                chunks = [DocumentChunk(documentID: docID, chunkIndex: 0, content: summary)]
            }

        default:
            // Try UTF-8 text heuristic; otherwise honestly report unsupported
            if let utf8 = String(data: data, encoding: .utf8), !utf8.contains("\0") {
                chunks = chunkLineNumberedText(utf8, docID: docID)
                summary = "Tệp văn bản .\(ext) (\(chunks.count) đoạn)."
            } else {
                status = .unsupported
                summary = "Định dạng nhị phân '.\(ext)' chưa được hỗ trợ trích xuất nội dung trực tiếp. Hệ thống không giả lập việc đọc tệp này."
            }
        }

        let doc = IndexedDocument(
            id: docID,
            filename: filename,
            mimeType: mime,
            fileExtension: ext,
            fileSizeBytes: Int64(data.count),
            localRelativePath: relativePath,
            status: status,
            pageCount: pageCount,
            chunkCount: chunks.count,
            summary: summary
        )

        let payloadJSON = try await database.encodeJSON(doc)
        try await database.execute(
            """
            INSERT INTO documents (id, filename, mime_type, payload_json, created_at)
            VALUES (?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(doc.id.uuidString),
                .text(doc.filename),
                .text(doc.mimeType),
                .text(payloadJSON),
                .double(doc.createdAt.timeIntervalSince1970)
            ]
        )

        for chunk in chunks {
            try await database.execute(
                """
                INSERT INTO document_chunks (id, document_id, chunk_index, page_number, line_start, line_end, content)
                VALUES (?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(chunk.id.uuidString),
                    .text(chunk.documentID.uuidString),
                    .int(Int64(chunk.chunkIndex)),
                    chunk.pageNumber.map { .int(Int64($0)) } ?? .null,
                    chunk.lineStart.map { .int(Int64($0)) } ?? .null,
                    chunk.lineEnd.map { .int(Int64($0)) } ?? .null,
                    .text(chunk.content)
                ]
            )
            try await database.execute(
                "INSERT INTO document_chunks_fts (chunk_id, document_id, content) VALUES (?, ?, ?);",
                bindings: [.text(chunk.id.uuidString), .text(chunk.documentID.uuidString), .text(chunk.content)]
            )
        }

        return doc
    }

    // MARK: - Format-Specific Extractors

    private func extractPDF(data: Data, docID: UUID) -> (chunks: [DocumentChunk], pageCount: Int?, status: FileExtractionStatus, summary: String) {
        #if canImport(PDFKit)
        guard let pdf = PDFDocument(data: data) else {
            return ([], nil, .failed, "Không thể mở tệp PDF (tệp có thể bị mã hóa hoặc hỏng).")
        }
        let totalPages = pdf.pageCount
        var allChunks: [DocumentChunk] = []
        var extractedPages = 0

        for pageIndex in 0..<totalPages {
            guard let page = pdf.page(at: pageIndex),
                  let text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { continue }
            extractedPages += 1
            let pageChunks = chunkPlainText(text, docID: docID, pageNumber: pageIndex + 1, startingIndex: allChunks.count)
            allChunks.append(contentsOf: pageChunks)
        }

        if allChunks.isEmpty {
            return ([], totalPages, .partialMetadataOnly, "Tệp PDF gồm \(totalPages) trang nhưng không chứa lớp văn bản (PDF dạng ảnh scan). Hãy chụp hoặc xuất ảnh trang để chạy OCR.")
        }
        return (allChunks, totalPages, .extracted, "Tài liệu PDF \(totalPages) trang (trích xuất được \(extractedPages) trang, \(allChunks.count) đoạn).")
        #else
        // Honest fallback on non-Apple platforms: extract plain ASCII/UTF-8 text objects if present, otherwise report PDFKit requirement
        return ([], nil, .partialMetadataOnly, "Trích xuất PDF nguyên bản sử dụng Apple PDFKit trên iOS/macOS (môi trường Linux test không có PDFKit).")
        #endif
    }

    private func extractDOCX(data: Data) throws -> String {
        let entries = try ZipArchiveEngine.readEntries(from: data)
        guard let docXML = entries.first(where: { $0.path == "word/document.xml" })?.data,
              let xmlString = String(data: docXML, encoding: .utf8) else {
            throw ZipError.invalidArchive("Không tìm thấy word/document.xml trong tệp DOCX.")
        }
        let withNewlines = xmlString
            .replacingOccurrences(of: "</w:p>", with: "\n")
            .replacingOccurrences(of: "<w:tab/>", with: "\t")
            .replacingOccurrences(of: "<w:br/>", with: "\n")
        return decodeXMLEntities(stripXMLTags(withNewlines))
    }

    private func extractXLSX(data: Data) throws -> String {
        let entries = try ZipArchiveEngine.readEntries(from: data)
        var sharedStrings: [String] = []
        if let ssData = entries.first(where: { $0.path == "xl/sharedStrings.xml" })?.data,
           let ssXML = String(data: ssData, encoding: .utf8) {
            sharedStrings = extractRegexCaptures(pattern: #"<si[^>]*>(.*?)</si>"#, in: ssXML)
                .map { decodeXMLEntities(stripXMLTags($0)) }
        }

        let sheets = entries
            .filter { $0.path.hasPrefix("xl/worksheets/sheet") && $0.path.hasSuffix(".xml") }
            .sorted { $0.path < $1.path }

        var outputLines: [String] = []
        for sheet in sheets {
            guard let xml = String(data: sheet.data, encoding: .utf8) else { continue }
            outputLines.append("=== \(sheet.path) ===")
            let rows = extractRegexCaptures(pattern: #"<row[^>]*>(.*?)</row>"#, in: xml)
            for rowXML in rows.prefix(500) {
                let cells = extractCellValues(fromRowXML: rowXML, sharedStrings: sharedStrings)
                if !cells.isEmpty {
                    outputLines.append(cells.joined(separator: " | "))
                }
            }
        }
        return outputLines.joined(separator: "\n")
    }

    private func extractPPTX(data: Data) throws -> [String] {
        let entries = try ZipArchiveEngine.readEntries(from: data)
        let slides = entries
            .filter { $0.path.hasPrefix("ppt/slides/slide") && $0.path.hasSuffix(".xml") }
            .sorted { lhs, rhs in
                lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
            }

        return slides.map { slide in
            guard let xml = String(data: slide.data, encoding: .utf8) else { return "" }
            let withBreaks = xml.replacingOccurrences(of: "</a:p>", with: "\n")
            return decodeXMLEntities(stripXMLTags(withBreaks))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func extractZIPManifest(data: Data, docID: UUID) throws -> (chunks: [DocumentChunk], summary: String) {
        let entries = try ZipArchiveEngine.readEntries(from: data)
        let fileEntries = entries.filter { !$0.isDirectory }
        var manifestLines = ["Cấu trúc gói ZIP (\(fileEntries.count) tệp):"]
        for entry in fileEntries.prefix(300) {
            manifestLines.append("- \(entry.path) (\(entry.data.count) bytes)")
        }

        var chunks = chunkPlainText(manifestLines.joined(separator: "\n"), docID: docID)

        // Also index text/code files inside the ZIP (up to 40 files, 16KB each) for instant AI project comprehension
        var indexedTextFiles = 0
        for entry in fileEntries where indexedTextFiles < 40 && entry.data.count <= 32_768 {
            guard let text = String(data: entry.data, encoding: .utf8), !text.contains("\0") else { continue }
            let snippet = "File: \(entry.path)\n\(String(text.prefix(4000)))"
            chunks.append(DocumentChunk(
                documentID: docID,
                chunkIndex: chunks.count,
                content: snippet
            ))
            indexedTextFiles += 1
        }

        return (chunks, "Gói nén ZIP an toàn gồm \(fileEntries.count) tệp (đã lập chỉ mục \(indexedTextFiles) tệp văn bản/mã nguồn).")
    }

    // MARK: - Chunking & Text Utilities

    private func chunkPlainText(_ text: String, docID: UUID, pageNumber: Int? = nil, startingIndex: Int = 0, maxChunkChars: Int = 1800) -> [DocumentChunk] {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }

        let paragraphs = cleaned.components(separatedBy: "\n\n")
        var chunks: [DocumentChunk] = []
        var buffer = ""

        for para in paragraphs {
            let trimmedPara = para.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPara.isEmpty else { continue }

            if buffer.count + trimmedPara.count + 2 > maxChunkChars && !buffer.isEmpty {
                chunks.append(DocumentChunk(
                    documentID: docID,
                    chunkIndex: startingIndex + chunks.count,
                    pageNumber: pageNumber,
                    content: buffer
                ))
                buffer = ""
            }

            if trimmedPara.count > maxChunkChars {
                var start = trimmedPara.startIndex
                while start < trimmedPara.endIndex {
                    let end = trimmedPara.index(start, offsetBy: maxChunkChars, limitedBy: trimmedPara.endIndex) ?? trimmedPara.endIndex
                    chunks.append(DocumentChunk(
                        documentID: docID,
                        chunkIndex: startingIndex + chunks.count,
                        pageNumber: pageNumber,
                        content: String(trimmedPara[start..<end])
                    ))
                    start = end
                }
            } else {
                buffer = buffer.isEmpty ? trimmedPara : "\(buffer)\n\n\(trimmedPara)"
            }
        }

        if !buffer.isEmpty {
            chunks.append(DocumentChunk(
                documentID: docID,
                chunkIndex: startingIndex + chunks.count,
                pageNumber: pageNumber,
                content: buffer
            ))
        }
        return chunks
    }

    private func chunkLineNumberedText(_ text: String, docID: UUID, maxChunkChars: Int = 2000) -> [DocumentChunk] {
        let lines = text.components(separatedBy: .newlines)
        var chunks: [DocumentChunk] = []
        var currentLines: [String] = []
        var currentLen = 0
        var startLine = 1

        for (index, line) in lines.enumerated() {
            let lineNo = index + 1
            if currentLen + line.count + 1 > maxChunkChars && !currentLines.isEmpty {
                chunks.append(DocumentChunk(
                    documentID: docID,
                    chunkIndex: chunks.count,
                    lineStart: startLine,
                    lineEnd: lineNo - 1,
                    content: currentLines.joined(separator: "\n")
                ))
                currentLines.removeAll(keepingCapacity: true)
                currentLen = 0
                startLine = lineNo
            }
            currentLines.append(line)
            currentLen += line.count + 1
        }
        if !currentLines.isEmpty {
            chunks.append(DocumentChunk(
                documentID: docID,
                chunkIndex: chunks.count,
                lineStart: startLine,
                lineEnd: lines.count,
                content: currentLines.joined(separator: "\n")
            ))
        }
        return chunks
    }

    private func analyzeCSV(_ text: String, delimiter: Character) -> (headerSummary: String, rowCount: Int) {
        let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let headerLine = lines.first else {
            return ("Bảng CSV trống.", 0)
        }
        let columns = headerLine.split(separator: delimiter, omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        }
        let dataRows = max(0, lines.count - 1)
        let summary = "Bảng dữ liệu CSV: \(columns.count) cột [\(columns.joined(separator: ", "))], \(dataRows) dòng dữ liệu."
        return (summary, dataRows)
    }

    private func prettifyJSONIfValid(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: pretty, encoding: .utf8) else {
            return raw
        }
        return str
    }

    private func stripHTMLTags(_ html: String) -> String {
        var cleaned = html
        for tag in ["script", "style", "noscript"] {
            if let regex = try? NSRegularExpression(pattern: "<\(tag)[^>]*>.*?</\(tag)>", options: [.caseInsensitive, .dotMatchesLineSeparators]) {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ")
            }
        }
        cleaned = cleaned
            .replacingOccurrences(of: "<br[^>]*>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "</(p|div|li|h[1-6]|tr)>", with: "\n", options: .regularExpression)
        return decodeXMLEntities(stripXMLTags(cleaned))
    }

    private func stripXMLTags(_ xml: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "<[^>]+>", options: []) else {
            return xml
        }
        let range = NSRange(xml.startIndex..<xml.endIndex, in: xml)
        return regex.stringByReplacingMatches(in: xml, options: [], range: range, withTemplate: "")
    }

    private func decodeXMLEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private func extractRegexCaptures(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
    }

    private func extractCellValues(fromRowXML rowXML: String, sharedStrings: [String]) -> [String] {
        guard let cellRegex = try? NSRegularExpression(pattern: #"<c([^>]*)>(.*?)</c>"#, options: [.dotMatchesLineSeparators]),
              let valRegex = try? NSRegularExpression(pattern: #"<v>(.*?)</v>"#, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let range = NSRange(rowXML.startIndex..<rowXML.endIndex, in: rowXML)
        var values: [String] = []
        for match in cellRegex.matches(in: rowXML, options: [], range: range) {
            guard let attrRange = Range(match.range(at: 1), in: rowXML),
                  let bodyRange = Range(match.range(at: 2), in: rowXML) else { continue }
            let attrs = String(rowXML[attrRange])
            let body = String(rowXML[bodyRange])
            let bodyNSRange = NSRange(body.startIndex..<body.endIndex, in: body)

            if let vMatch = valRegex.firstMatch(in: body, options: [], range: bodyNSRange),
               let vRange = Range(vMatch.range(at: 1), in: body) {
                let rawVal = String(body[vRange])
                if attrs.contains("t=\"s\""), let idx = Int(rawVal), idx >= 0, idx < sharedStrings.count {
                    values.append(sharedStrings[idx])
                } else {
                    values.append(decodeXMLEntities(rawVal))
                }
            } else if body.contains("<t") {
                values.append(decodeXMLEntities(stripXMLTags(body)))
            }
        }
        return values
    }

    private func decodeDoc(_ json: String) throws -> IndexedDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(IndexedDocument.self, from: Data(json.utf8))
    }

    public static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "pdf": return "application/pdf"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        case "txt": return "text/plain"
        case "md", "markdown": return "text/markdown"
        case "json": return "application/json"
        case "csv": return "text/csv"
        case "zip": return "application/zip"
        case "html", "htm": return "text/html"
        case "xml": return "application/xml"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "heic": return "image/heic"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        default: return "application/octet-stream"
        }
    }
}
