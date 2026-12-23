import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Workspace Models

public struct WorkspaceProject: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var relativeFolderName: String
    public var gitBranch: String?
    public var remoteRepoSlug: String? // e.g. "owner/repo"
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        relativeFolderName: String,
        gitBranch: String? = nil,
        remoteRepoSlug: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.relativeFolderName = relativeFolderName
        self.gitBranch = gitBranch
        self.remoteRepoSlug = remoteRepoSlug
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct WorkspaceFileNode: Hashable, Sendable, Identifiable {
    public var id: String { relativePath }
    public var name: String
    public var relativePath: String
    public var isDirectory: Bool
    public var sizeBytes: Int64
    public var children: [WorkspaceFileNode]

    public init(name: String, relativePath: String, isDirectory: Bool, sizeBytes: Int64 = 0, children: [WorkspaceFileNode] = []) {
        self.name = name
        self.relativePath = relativePath
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.children = children
    }
}

public struct DiffLine: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case context
        case added
        case removed
    }

    public var id: String { "\(kind.rawValue)-\(oldLineNumber ?? -1)-\(newLineNumber ?? -1)-\(text.hashValue)" }
    public var kind: Kind
    public var oldLineNumber: Int?
    public var newLineNumber: Int?
    public var text: String

    public init(kind: Kind, oldLineNumber: Int?, newLineNumber: Int?, text: String) {
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.text = text
    }
}

public struct FileEditOperation: Codable, Hashable, Sendable {
    public var relativePath: String
    public var newContent: String

    public init(relativePath: String, newContent: String) {
        self.relativePath = relativePath
        self.newContent = newContent
    }
}

// MARK: - Unified Diff Engine (LCS)

public enum UnifiedDiffGenerator {
    public static func diff(oldText: String, newText: String) -> [DiffLine] {
        let oldLines = oldText.isEmpty ? [] : oldText.components(separatedBy: "\n")
        let newLines = newText.isEmpty ? [] : newText.components(separatedBy: "\n")
        let m = oldLines.count
        let n = newLines.count

        // Guard against huge O(m*n) matrices for very large files
        if m * n > 400_000 {
            var fallback: [DiffLine] = []
            for (i, line) in oldLines.enumerated() {
                fallback.append(DiffLine(kind: .removed, oldLineNumber: i + 1, newLineNumber: nil, text: line))
            }
            for (j, line) in newLines.enumerated() {
                fallback.append(DiffLine(kind: .added, oldLineNumber: nil, newLineNumber: j + 1, text: line))
            }
            return fallback
        }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if oldLines[i] == newLines[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var result: [DiffLine] = []
        var i = 0
        var j = 0
        while i < m && j < n {
            if oldLines[i] == newLines[j] {
                result.append(DiffLine(kind: .context, oldLineNumber: i + 1, newLineNumber: j + 1, text: oldLines[i]))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                result.append(DiffLine(kind: .removed, oldLineNumber: i + 1, newLineNumber: nil, text: oldLines[i]))
                i += 1
            } else {
                result.append(DiffLine(kind: .added, oldLineNumber: nil, newLineNumber: j + 1, text: newLines[j]))
                j += 1
            }
        }
        while i < m {
            result.append(DiffLine(kind: .removed, oldLineNumber: i + 1, newLineNumber: nil, text: oldLines[i]))
            i += 1
        }
        while j < n {
            result.append(DiffLine(kind: .added, oldLineNumber: nil, newLineNumber: j + 1, text: newLines[j]))
            j += 1
        }
        return result
    }

    public static func unifiedText(path: String, oldText: String, newText: String) -> String {
        let lines = diff(oldText: oldText, newText: newText)
        var out = ["--- a/\(path)", "+++ b/\(path)"]
        for line in lines {
            switch line.kind {
            case .context: out.append(" \(line.text)")
            case .removed: out.append("-\(line.text)")
            case .added: out.append("+\(line.text)")
            }
        }
        return out.joined(separator: "\n")
    }
}

// MARK: - Remote Execution Runner (Honest iOS Sandbox Companion)

public struct RemoteRunnerConfig: Codable, Hashable, Sendable {
    public var endpointURL: String // e.g. https://runner.mydomain.com/v1/exec
    public var isEnabled: Bool

    public init(endpointURL: String = "", isEnabled: Bool = false) {
        self.endpointURL = endpointURL
        self.isEnabled = isEnabled
    }
}

public struct RemoteCommandResult: Codable, Hashable, Sendable {
    public var exitCode: Int
    public var stdout: String
    public var stderr: String
    public var durationMs: Int

    public init(exitCode: Int, stdout: String, stderr: String, durationMs: Int) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.durationMs = durationMs
    }
}

// MARK: - Coding Workspace Engine

/// Manages real local code projects inside the iOS app sandbox:
/// Import ZIP/folder, File Explorer, Code Editor, Multi-file edits, Diff Viewer,
/// Project Context extraction, Export ZIP, Git metadata inspection, and Remote Runner execution.
public actor CodingWorkspaceEngine {
    private let workspaceRoot: URL
    private let security: SecurityManager
    private let transport: HTTPTransporting
    private var projects: [WorkspaceProject] = []
    private var remoteRunnerConfig = RemoteRunnerConfig()
    private let manifestURL: URL

    public init(
        workspaceRoot: URL,
        security: SecurityManager,
        transport: HTTPTransporting = URLSessionHTTPTransport()
    ) throws {
        self.workspaceRoot = workspaceRoot
        self.security = security
        self.transport = transport
        self.manifestURL = workspaceRoot.appendingPathComponent("projects_manifest.json")
        try FileManager.default.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)
    }

    public func bootstrap() throws {
        if FileManager.default.fileExists(atPath: manifestURL.path),
           let data = try? Data(contentsOf: manifestURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            self.projects = (try? decoder.decode([WorkspaceProject].self, from: data)) ?? []
        }
    }

    public func allProjects() -> [WorkspaceProject] {
        projects.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func createEmptyProject(name: String) throws -> WorkspaceProject {
        let id = UUID()
        let folder = "proj_\(id.uuidString.prefix(8))"
        let projURL = workspaceRoot.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: projURL, withIntermediateDirectories: true)

        let readme = "# \(name)\n\nCreated with Fosta AI Coding Workspace.\n"
        try readme.write(to: projURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let project = WorkspaceProject(id: id, name: name, relativeFolderName: folder)
        projects.append(project)
        try saveManifest()
        return project
    }

    public func importProjectFromZIP(zipData: Data, projectName: String) throws -> WorkspaceProject {
        let id = UUID()
        let folder = "proj_\(id.uuidString.prefix(8))"
        let projURL = workspaceRoot.appendingPathComponent(folder)
        _ = try ZipArchiveEngine.extractSafely(zipData: zipData, to: projURL)

        let branch = detectGitBranch(at: projURL)
        let project = WorkspaceProject(id: id, name: projectName, relativeFolderName: folder, gitBranch: branch)
        projects.append(project)
        try saveManifest()
        return project
    }

    public func deleteProject(id: UUID) throws {
        guard let proj = projects.first(where: { $0.id == id }) else { return }
        let dir = workspaceRoot.appendingPathComponent(proj.relativeFolderName)
        try? FileManager.default.removeItem(at: dir)
        projects.removeAll { $0.id == id }
        try saveManifest()
    }

    public func projectDirectory(for projectID: UUID) throws -> URL {
        guard let proj = projects.first(where: { $0.id == projectID }) else {
            throw FostaAPIError.invalidConfiguration(message: "Không tìm thấy dự án mã nguồn.")
        }
        return workspaceRoot.appendingPathComponent(proj.relativeFolderName)
    }

    // MARK: - File Explorer & Editor Operations

    public func fileTree(for projectID: UUID) throws -> [WorkspaceFileNode] {
        let root = try projectDirectory(for: projectID)
        return buildTree(at: root, relativePrefix: "")
    }

    public func readFile(projectID: UUID, relativePath: String) throws -> String {
        let root = try projectDirectory(for: projectID)
        let url = try PromptInjectionGuard.validateSandboxedPath(relativePath: relativePath, rootDirectory: root)
        return try String(contentsOf: url, encoding: .utf8)
    }

    public func writeFile(projectID: UUID, relativePath: String, content: String) throws -> [DiffLine] {
        let root = try projectDirectory(for: projectID)
        let url = try PromptInjectionGuard.validateSandboxedPath(relativePath: relativePath, rootDirectory: root)
        let oldContent = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        touchProject(projectID)
        return UnifiedDiffGenerator.diff(oldText: oldContent, newText: content)
    }

    public func applyMultiFileEdits(projectID: UUID, edits: [FileEditOperation]) throws -> [String: [DiffLine]] {
        var diffs: [String: [DiffLine]] = [:]
        for edit in edits {
            diffs[edit.relativePath] = try writeFile(projectID: projectID, relativePath: edit.relativePath, content: edit.newContent)
        }
        return diffs
    }

    public func deleteFile(projectID: UUID, relativePath: String) throws {
        let root = try projectDirectory(for: projectID)
        let url = try PromptInjectionGuard.validateSandboxedPath(relativePath: relativePath, rootDirectory: root)
        try FileManager.default.removeItem(at: url)
        touchProject(projectID)
    }

    /// Exports the entire project as a standard ZIP archive using `ZipArchiveEngine`.
    public func exportProjectZIP(projectID: UUID) throws -> Data {
        let root = try projectDirectory(for: projectID)
        var entries: [ZipEntry] = []
        collectZipEntries(from: root, relativePrefix: "", into: &entries)
        return try ZipArchiveEngine.createArchive(entries: entries)
    }

    /// Builds a structured AI context summary of the entire project tree + key files.
    public func buildProjectContext(projectID: UUID, focusedPaths: [String] = [], maxChars: Int = 24_000) throws -> String {
        let tree = try fileTree(for: projectID)
        var lines = ["### Project File Structure"]
        renderTreeOutline(tree, indent: "", into: &lines)

        var total = lines.joined(separator: "\n").count
        let pathsToRead = focusedPaths.isEmpty ? flattenFilePaths(tree).prefix(12).map { $0 } : focusedPaths

        for relPath in pathsToRead {
            guard total < maxChars else { break }
            guard let text = try? readFile(projectID: projectID, relativePath: relPath) else { continue }
            let snippet = String(text.prefix(min(3500, maxChars - total)))
            lines.append("\n### File: \(relPath)\n```\n\(snippet)\n```")
            total += snippet.count + relPath.count + 20
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Remote Execution Runner (Compile / Test / Terminal)

    public func configureRemoteRunner(_ config: RemoteRunnerConfig, authToken: String?) async throws {
        self.remoteRunnerConfig = config
        if let authToken {
            try await security.setToolSecret(authToken, key: "remote_runner_token")
        }
    }

    public func currentRemoteRunnerConfig() -> RemoteRunnerConfig {
        remoteRunnerConfig
    }

    /// Executes a build/test/terminal command on the user's configured remote execution server.
    /// Explicitly fails with a clear message if no Remote Runner is configured (NEVER simulates terminal output!).
    public func executeRemoteCommand(_ command: String, projectID: UUID) async throws -> RemoteCommandResult {
        guard remoteRunnerConfig.isEnabled, let url = URL(string: remoteRunnerConfig.endpointURL) else {
            throw FostaAPIError.invalidConfiguration(
                message: "iOS không cho phép chạy trình biên dịch/terminal cục bộ trong app sandbox. Vui lòng cấu hình Remote Execution Runner (URL + Auth Token) trong cài đặt Workspace để biên dịch và chạy lệnh thực tế."
            )
        }
        let token = try await security.toolSecret(forKey: "remote_runner_token") ?? ""
        let proj = projects.first(where: { $0.id == projectID })
        let start = Date()

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "project": proj?.name ?? projectID.uuidString,
            "command": command
        ])

        let resp = try await transport.data(for: request)
        let elapsed = Int(Date().timeIntervalSince(start) * 1000)
        guard (200...299).contains(resp.statusCode) else {
            let errText = String(data: resp.data, encoding: .utf8) ?? ""
            throw FostaAPIError.serverError(statusCode: resp.statusCode, message: "Remote Runner lỗi: \(String(errText.prefix(400)))")
        }

        if let json = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any] {
            return RemoteCommandResult(
                exitCode: json["exit_code"] as? Int ?? 0,
                stdout: json["stdout"] as? String ?? "",
                stderr: json["stderr"] as? String ?? "",
                durationMs: json["duration_ms"] as? Int ?? elapsed
            )
        }
        return RemoteCommandResult(
            exitCode: 0,
            stdout: String(data: resp.data, encoding: .utf8) ?? "",
            stderr: "",
            durationMs: elapsed
        )
    }

    // MARK: - Private Helpers

    private func buildTree(at dir: URL, relativePrefix: String) -> [WorkspaceFileNode] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return items.compactMap { url -> WorkspaceFileNode? in
            let name = url.lastPathComponent
            if name == ".DS_Store" || name == ".git" { return nil }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = values?.isDirectory ?? false
            let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            let children = isDir ? buildTree(at: url, relativePrefix: relPath) : []
            return WorkspaceFileNode(
                name: name,
                relativePath: relPath,
                isDirectory: isDir,
                sizeBytes: Int64(values?.fileSize ?? 0),
                children: children
            )
        }.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func collectZipEntries(from dir: URL, relativePrefix: String, into entries: inout [ZipEntry]) {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return }

        for url in items {
            let name = url.lastPathComponent
            if name == ".DS_Store" { continue }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            if isDir {
                entries.append(ZipEntry(path: relPath + "/", data: Data(), isDirectory: true))
                collectZipEntries(from: url, relativePrefix: relPath, into: &entries)
            } else if let data = try? Data(contentsOf: url) {
                entries.append(ZipEntry(path: relPath, data: data, isDirectory: false))
            }
        }
    }

    private func renderTreeOutline(_ nodes: [WorkspaceFileNode], indent: String, into lines: inout [String]) {
        for node in nodes {
            lines.append("\(indent)\(node.isDirectory ? "📁 " : "📄 ")\(node.name)")
            if node.isDirectory {
                renderTreeOutline(node.children, indent: indent + "  ", into: &lines)
            }
        }
    }

    private func flattenFilePaths(_ nodes: [WorkspaceFileNode]) -> [String] {
        var paths: [String] = []
        for node in nodes {
            if node.isDirectory {
                paths.append(contentsOf: flattenFilePaths(node.children))
            } else {
                paths.append(node.relativePath)
            }
        }
        return paths
    }

    private func detectGitBranch(at dir: URL) -> String? {
        let headFile = dir.appendingPathComponent(".git/HEAD")
        guard let text = try? String(contentsOf: headFile, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("ref: refs/heads/") {
            return String(trimmed.dropFirst("ref: refs/heads/".count))
        }
        return String(trimmed.prefix(8))
    }

    private func touchProject(_ id: UUID) {
        if let idx = projects.firstIndex(where: { $0.id == id }) {
            projects[idx].updatedAt = Date()
            try? saveManifest()
        }
    }

    private func saveManifest() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        let data = try encoder.encode(projects)
        try data.write(to: manifestURL, options: .atomic)
    }
}
