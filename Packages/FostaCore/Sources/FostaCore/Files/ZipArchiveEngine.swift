import Foundation
#if canImport(zlib)
import zlib
#elseif canImport(CZLib)
import CZLib
#endif

public enum ZipError: Error, LocalizedError, Sendable {
    case invalidArchive(String)
    case unsafePath(String)
    case zipBombDetected(String)
    case unsupportedCompression(UInt16)
    case zlibFailure(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive(let msg): return "Tệp ZIP không hợp lệ: \(msg)"
        case .unsafePath(let path): return "Chặn đường dẫn nguy hiểm trong ZIP (Zip Slip): \(path)"
        case .zipBombDetected(let msg): return "Chặn tệp ZIP vượt giới hạn an toàn: \(msg)"
        case .unsupportedCompression(let method): return "Phương thức nén ZIP không được hỗ trợ (\(method))."
        case .zlibFailure(let code): return "Lỗi giải nén/nén zlib (mã \(code))."
        }
    }
}

public struct ZipEntry: Sendable {
    public let path: String
    public let data: Data
    public let isDirectory: Bool

    public init(path: String, data: Data, isDirectory: Bool = false) {
        self.path = path
        self.data = data
        self.isDirectory = isDirectory
    }
}

/// Pure-Swift + system zlib ZIP reader and writer with Zip Slip & Zip Bomb protection.
/// Powers safe ZIP extraction, DOCX/XLSX/PPTX inspection, and Coding Workspace ZIP export.
public enum ZipArchiveEngine {
    public static let maxTotalUncompressedBytes: Int = 100 * 1024 * 1024 // 100 MB
    public static let maxEntryCount: Int = 2_000

    // MARK: - Reading / Extracting

    public static func readEntries(from zipData: Data) throws -> [ZipEntry] {
        guard zipData.count >= 22 else {
            throw ZipError.invalidArchive("Dữ liệu quá ngắn.")
        }

        // Locate End of Central Directory (EOCD) signature 0x06054b50 from end
        let searchLimit = max(0, zipData.count - 65557)
        var eocdOffset: Int?
        var pos = zipData.count - 22
        while pos >= searchLimit {
            if readUInt32LE(zipData, at: pos) == 0x06054b50 {
                eocdOffset = pos
                break
            }
            pos -= 1
        }
        guard let eocd = eocdOffset else {
            throw ZipError.invalidArchive("Không tìm thấy End of Central Directory.")
        }

        let totalEntries = Int(readUInt16LE(zipData, at: eocd + 10))
        let cdOffset = Int(readUInt32LE(zipData, at: eocd + 16))

        guard totalEntries <= maxEntryCount else {
            throw ZipError.zipBombDetected("Số lượng tệp (\(totalEntries)) vượt quá giới hạn \(maxEntryCount).")
        }
        guard cdOffset >= 0 && cdOffset < zipData.count else {
            throw ZipError.invalidArchive("Central Directory offset không hợp lệ.")
        }

        var entries: [ZipEntry] = []
        var cursor = cdOffset
        var totalUncompressed = 0

        for _ in 0..<totalEntries {
            guard cursor + 46 <= zipData.count, readUInt32LE(zipData, at: cursor) == 0x02014b50 else {
                throw ZipError.invalidArchive("Central Directory entry bị hỏng.")
            }

            let compressionMethod = readUInt16LE(zipData, at: cursor + 10)
            let compressedSize = Int(readUInt32LE(zipData, at: cursor + 20))
            let uncompressedSize = Int(readUInt32LE(zipData, at: cursor + 24))
            let nameLen = Int(readUInt16LE(zipData, at: cursor + 28))
            let extraLen = Int(readUInt16LE(zipData, at: cursor + 30))
            let commentLen = Int(readUInt16LE(zipData, at: cursor + 32))
            let localHeaderOffset = Int(readUInt32LE(zipData, at: cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLen <= zipData.count else {
                throw ZipError.invalidArchive("Tên tệp vượt biên dữ liệu.")
            }
            let nameData = zipData.subdata(in: nameStart..<(nameStart + nameLen))
            let rawPath = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? ""

            try validateSafeRelativePath(rawPath)

            totalUncompressed += uncompressedSize
            guard totalUncompressed <= maxTotalUncompressedBytes else {
                throw ZipError.zipBombDetected("Tổng dung lượng giải nén vượt quá \(maxTotalUncompressedBytes / (1024 * 1024)) MB.")
            }

            let isDir = rawPath.hasSuffix("/")
            if isDir {
                entries.append(ZipEntry(path: rawPath, data: Data(), isDirectory: true))
            } else {
                guard localHeaderOffset + 30 <= zipData.count,
                      readUInt32LE(zipData, at: localHeaderOffset) == 0x04034b50 else {
                    throw ZipError.invalidArchive("Local File Header bị hỏng cho \(rawPath).")
                }
                let localNameLen = Int(readUInt16LE(zipData, at: localHeaderOffset + 26))
                let localExtraLen = Int(readUInt16LE(zipData, at: localHeaderOffset + 28))
                let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
                guard dataStart + compressedSize <= zipData.count else {
                    throw ZipError.invalidArchive("Dữ liệu nén vượt biên cho \(rawPath).")
                }
                let payload = zipData.subdata(in: dataStart..<(dataStart + compressedSize))
                let extracted: Data
                switch compressionMethod {
                case 0:
                    extracted = payload
                case 8:
                    extracted = try inflateRaw(payload, expectedMaxSize: max(uncompressedSize, 64 * 1024))
                default:
                    throw ZipError.unsupportedCompression(compressionMethod)
                }
                if extracted.count + totalUncompressed - uncompressedSize > maxTotalUncompressedBytes {
                    throw ZipError.zipBombDetected("Dung lượng thực tế giải nén vượt quá giới hạn an toàn.")
                }
                entries.append(ZipEntry(path: rawPath, data: extracted, isDirectory: false))
            }

            cursor = nameStart + nameLen + extraLen + commentLen
        }

        return entries
    }

    public static func extractSafely(zipData: Data, to destinationDirectory: URL) throws -> [URL] {
        let entries = try readEntries(from: zipData)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        var createdFiles: [URL] = []
        for entry in entries {
            let safeURL = try PromptInjectionGuard.validateSandboxedPath(
                relativePath: entry.path,
                rootDirectory: destinationDirectory
            )
            if entry.isDirectory {
                try FileManager.default.createDirectory(at: safeURL, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: safeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try entry.data.write(to: safeURL, options: .atomic)
                createdFiles.append(safeURL)
            }
        }
        return createdFiles
    }

    // MARK: - Writing / Archiving

    public static func createArchive(entries: [ZipEntry]) throws -> Data {
        var archive = Data()
        var centralDirectory = Data()
        var count: UInt16 = 0

        for entry in entries {
            try validateSafeRelativePath(entry.path)
            let nameData = Data(entry.path.utf8)
            let rawData = entry.isDirectory ? Data() : entry.data
            let crc = computeCRC32(rawData)
            let compressed: Data
            let method: UInt16
            if entry.isDirectory || rawData.count < 32 {
                compressed = rawData
                method = 0
            } else {
                let deflated = try deflateRaw(rawData)
                if deflated.count < rawData.count {
                    compressed = deflated
                    method = 8
                } else {
                    compressed = rawData
                    method = 0
                }
            }

            let localOffset = UInt32(archive.count)

            // Local file header
            appendUInt32LE(&archive, 0x04034b50)
            appendUInt16LE(&archive, 20) // version needed
            appendUInt16LE(&archive, 0x0800) // UTF-8 flag
            appendUInt16LE(&archive, method)
            appendUInt16LE(&archive, 0) // mod time
            appendUInt16LE(&archive, 0) // mod date
            appendUInt32LE(&archive, crc)
            appendUInt32LE(&archive, UInt32(compressed.count))
            appendUInt32LE(&archive, UInt32(rawData.count))
            appendUInt16LE(&archive, UInt16(nameData.count))
            appendUInt16LE(&archive, 0) // extra len
            archive.append(nameData)
            archive.append(compressed)

            // Central directory header
            appendUInt32LE(&centralDirectory, 0x02014b50)
            appendUInt16LE(&centralDirectory, 20) // version made by
            appendUInt16LE(&centralDirectory, 20) // version needed
            appendUInt16LE(&centralDirectory, 0x0800) // UTF-8
            appendUInt16LE(&centralDirectory, method)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt32LE(&centralDirectory, crc)
            appendUInt32LE(&centralDirectory, UInt32(compressed.count))
            appendUInt32LE(&centralDirectory, UInt32(rawData.count))
            appendUInt16LE(&centralDirectory, UInt16(nameData.count))
            appendUInt16LE(&centralDirectory, 0) // extra
            appendUInt16LE(&centralDirectory, 0) // comment
            appendUInt16LE(&centralDirectory, 0) // disk start
            appendUInt16LE(&centralDirectory, 0) // internal attr
            appendUInt32LE(&centralDirectory, entry.isDirectory ? 0x10 : 0) // external attr
            appendUInt32LE(&centralDirectory, localOffset)
            centralDirectory.append(nameData)

            count += 1
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // End of central directory
        appendUInt32LE(&archive, 0x06054b50)
        appendUInt16LE(&archive, 0)
        appendUInt16LE(&archive, 0)
        appendUInt16LE(&archive, count)
        appendUInt16LE(&archive, count)
        appendUInt32LE(&archive, cdSize)
        appendUInt32LE(&archive, cdOffset)
        appendUInt16LE(&archive, 0)

        return archive
    }

    // MARK: - Path Safety & zlib Primitives

    private static func validateSafeRelativePath(_ path: String) throws {
        if path.isEmpty { return }
        if path.hasPrefix("/") || path.hasPrefix("\\") || path.contains("\0") {
            throw ZipError.unsafePath(path)
        }
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/")
        if components.contains("..") {
            throw ZipError.unsafePath(path)
        }
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        let initial = crc32(0, nil, 0)
        guard !data.isEmpty else { return UInt32(initial) }
        return data.withUnsafeBytes { rawBuf -> UInt32 in
            guard let ptr = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return UInt32(initial) }
            return UInt32(crc32(initial, ptr, uInt(data.count)))
        }
    }

    private static func inflateRaw(_ compressed: Data, expectedMaxSize: Int) throws -> Data {
        guard !compressed.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw ZipError.zlibFailure(initStatus)
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(min(expectedMaxSize, 1024 * 1024))
        let chunkSize = 32_768
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)

        let result: Int32 = compressed.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBase)
            stream.avail_in = uInt(compressed.count)

            while true {
                let status: Int32 = outBuffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: outBuffer[0..<produced])
                    if output.count > maxTotalUncompressedBytes {
                        return Z_BUF_ERROR
                    }
                }

                if status == Z_STREAM_END {
                    return Z_OK
                }
                if status != Z_OK {
                    return status
                }
            }
        }

        if result == Z_BUF_ERROR && output.count > maxTotalUncompressedBytes {
            throw ZipError.zipBombDetected("Tệp giải nén vượt giới hạn an toàn.")
        }
        guard result == Z_OK else {
            throw ZipError.zlibFailure(result)
        }
        return output
    }

    private static func deflateRaw(_ input: Data) throws -> Data {
        guard !input.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ZipError.zlibFailure(initStatus)
        }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 32_768
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)

        let result: Int32 = input.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBase)
            stream.avail_in = uInt(input.count)

            while true {
                let status: Int32 = outBuffer.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: outBuffer[0..<produced])
                }
                if status == Z_STREAM_END {
                    return Z_OK
                }
                if status != Z_OK && status != Z_BUF_ERROR {
                    return status
                }
            }
        }

        guard result == Z_OK else {
            throw ZipError.zlibFailure(result)
        }
        return output
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) |
        (UInt32(data[offset + 1]) << 8) |
        (UInt32(data[offset + 2]) << 16) |
        (UInt32(data[offset + 3]) << 24)
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
