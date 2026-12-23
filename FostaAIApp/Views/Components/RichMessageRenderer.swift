import SwiftUI
import Charts
#if canImport(WebKit)
import WebKit
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Block AST for Rich Message Rendering

public enum RichContentBlock: Identifiable {
    case markdownText(id: Int, text: String)
    case codeBlock(id: Int, language: String, code: String)
    case latexBlock(id: Int, expression: String)
    case tableBlock(id: Int, headers: [String], rows: [[String]])
    case chartBlock(id: Int, spec: FostaChartSpec)

    public var id: Int {
        switch self {
        case .markdownText(let id, _),
             .codeBlock(let id, _, _),
             .latexBlock(let id, _),
             .tableBlock(let id, _, _),
             .chartBlock(let id, _):
            return id
        }
    }
}

public struct FostaChartPoint: Codable, Identifiable {
    public var id: String { "\(label)-\(value)" }
    public let label: String
    public let value: Double
    public let series: String?
}

public struct FostaChartSpec: Codable {
    public let title: String?
    public let type: String // "bar", "line", "area"
    public let data: [FostaChartPoint]
}

public enum RichMarkdownParser {
    public static func parse(_ raw: String) -> [RichContentBlock] {
        let lines = raw.components(separatedBy: "\n")
        var blocks: [RichContentBlock] = []
        var textBuffer: [String] = []
        var i = 0
        var nextID = 0

        func flushText() {
            let joined = textBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.markdownText(id: nextID, text: joined))
                nextID += 1
            }
            textBuffer.removeAll(keepingCapacity: true)
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced Code Block / Chart Block
            if trimmed.hasPrefix("```") {
                flushText()
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                i += 1
                var codeLines: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                let code = codeLines.joined(separator: "\n")

                if language == "fosta-chart" || language == "chart",
                   let data = code.data(using: .utf8),
                   let spec = try? JSONDecoder().decode(FostaChartSpec.self, from: data) {
                    blocks.append(.chartBlock(id: nextID, spec: spec))
                } else {
                    blocks.append(.codeBlock(id: nextID, language: language.isEmpty ? "text" : language, code: code))
                }
                nextID += 1
                continue
            }

            // Display LaTeX Block ($$ ... $$)
            if trimmed.hasPrefix("$$") {
                flushText()
                if trimmed.count > 4 && trimmed.hasSuffix("$$") {
                    let expr = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                    blocks.append(.latexBlock(id: nextID, expression: expr))
                    nextID += 1
                    i += 1
                } else {
                    i += 1
                    var mathLines: [String] = []
                    while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("$$") {
                        mathLines.append(lines[i])
                        i += 1
                    }
                    if i < lines.count { i += 1 }
                    blocks.append(.latexBlock(id: nextID, expression: mathLines.joined(separator: "\n")))
                    nextID += 1
                }
                continue
            }

            // Markdown Table
            if trimmed.contains("|") && i + 1 < lines.count && isTableSeparator(lines[i + 1]) {
                flushText()
                let headers = splitTableRow(line)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rLine = lines[i].trimmingCharacters(in: .whitespaces)
                    if rLine.isEmpty || !rLine.contains("|") { break }
                    rows.append(splitTableRow(rLine))
                    i += 1
                }
                blocks.append(.tableBlock(id: nextID, headers: headers, rows: rows))
                nextID += 1
                continue
            }

            textBuffer.append(line)
            i += 1
        }
        flushText()
        return blocks
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") && trimmed.contains("-") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

// MARK: - Rich Message View

public struct RichMessageRendererView: View {
    public let content: String
    @Environment(\.colorScheme) private var colorScheme
    @State private var htmlPreviewContent: String?

    public init(content: String) {
        self.content = content
    }

    public var body: some View {
        let blocks = RichMarkdownParser.parse(content)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case .markdownText(_, let text):
                    markdownParagraph(text)
                case .codeBlock(_, let language, let code):
                    CodeBlockCard(language: language, code: code) { html in
                        htmlPreviewContent = html
                    }
                case .latexBlock(_, let expr):
                    LatexMathCard(expression: expr)
                case .tableBlock(_, let headers, let rows):
                    MarkdownTableCard(headers: headers, rows: rows)
                case .chartBlock(_, let spec):
                    FostaChartCard(spec: spec)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { htmlPreviewContent != nil },
            set: { if !$0 { htmlPreviewContent = nil } }
        )) {
            if let html = htmlPreviewContent {
                HTMLPreviewSheet(html: html)
            }
        }
    }

    @ViewBuilder
    private func markdownParagraph(_ text: String) -> some View {
        if let attributed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            Text(attributed)
                .font(.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(text)
                .font(.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Syntax Highlighting Code Block with Copy & HTML Preview

struct CodeBlockCard: View {
    let language: String
    let code: String
    let onPreviewHTML: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false

    private var isHTMLPreviewable: Bool {
        language == "html" || language == "svg" || (language == "xml" && code.contains("<svg"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.uppercased())
                    .font(.caption.monospaced().bold())
                    .foregroundStyle(.secondary)
                Spacer()
                if isHTMLPreviewable {
                    Button {
                        onPreviewHTML(code)
                    } label: {
                        Label("Preview", systemImage: "safari")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.borderless)
                    .padding(.trailing, 8)
                }
                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = code
                    #endif
                    FostaHaptics.impact(.light)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Label(copied ? "Đã chép" : "Chép", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(FostaTheme.elevatedBackground(colorScheme))

            ScrollView(.horizontal, showsIndicators: true) {
                Text(SyntaxHighlighter.highlight(code, language: language, colorScheme: colorScheme))
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(FostaTheme.cardBackground(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(FostaTheme.subtleBorder(colorScheme), lineWidth: 1)
        )
    }
}

public enum SyntaxHighlighter {
    private static let keywords: Set<String> = [
        "import", "struct", "class", "actor", "enum", "protocol", "extension", "func", "let", "var",
        "return", "if", "else", "guard", "switch", "case", "default", "for", "while", "in", "async",
        "await", "try", "catch", "throw", "throws", "public", "private", "internal", "static", "init",
        "def", "from", "as", "with", "yield", "lambda", "const", "function", "export", "interface",
        "type", "select", "where", "insert", "update", "delete", "create", "table", "true", "false", "nil", "null"
    ]

    public static func highlight(_ code: String, language: String, colorScheme: ColorScheme) -> AttributedString {
        var result = AttributedString(code)
        let keywordColor: Color = colorScheme == .dark ? Color(red: 0.78, green: 0.56, blue: 0.99) : Color(red: 0.55, green: 0.15, blue: 0.75)
        let stringColor: Color = colorScheme == .dark ? Color(red: 0.98, green: 0.55, blue: 0.45) : Color(red: 0.75, green: 0.18, blue: 0.12)
        let commentColor: Color = .secondary
        let numberColor: Color = colorScheme == .dark ? Color(red: 0.48, green: 0.82, blue: 0.98) : Color(red: 0.08, green: 0.42, blue: 0.78)

        applyRegex(#"\b\d+(\.\d+)?\b"#, color: numberColor, to: &result, raw: code)
        applyRegex(#"\b[A-Za-z_][A-Za-z0-9_]*\b"#, color: keywordColor, to: &result, raw: code) { match in
            keywords.contains(match)
        }
        applyRegex(#""([^"\\]|\\.)*""#, color: stringColor, to: &result, raw: code)
        applyRegex(#"(//[^\n]*|#[^\n]*)"#, color: commentColor, to: &result, raw: code)
        return result
    }

    private static func applyRegex(
        _ pattern: String,
        color: Color,
        to attributed: inout AttributedString,
        raw: String,
        filter: ((String) -> Bool)? = nil
    ) {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return }
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        for match in regex.matches(in: raw, options: [], range: range) {
            guard let swiftRange = Range(match.range, in: raw) else { continue }
            if let filter, !filter(String(raw[swiftRange])) { continue }
            if let attrRange = Range(swiftRange, in: attributed) {
                attributed[attrRange].foregroundColor = color
            }
        }
    }
}

// MARK: - LaTeX Math Block Renderer

struct LatexMathCard: View {
    let expression: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("LaTeX", systemImage: "function")
                    .font(.caption2.bold())
                    .foregroundStyle(FostaTheme.brandPrimary)
                Spacer()
            }
            Text(Self.prettyUnicodeMath(expression))
                .font(.system(.body, design: .serif))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 6)
        }
        .padding(12)
        .background(FostaTheme.cardBackground(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(FostaTheme.brandPrimary.opacity(0.25), lineWidth: 1)
        )
    }

    /// Converts common LaTeX tokens into crisp readable Unicode math typography offline (zero CDN requirement).
    static func prettyUnicodeMath(_ raw: String) -> String {
        let map: [(String, String)] = [
            (#"\alpha"#, "α"), (#"\beta"#, "β"), (#"\gamma"#, "γ"), (#"\delta"#, "δ"),
            (#"\theta"#, "θ"), (#"\lambda"#, "λ"), (#"\pi"#, "π"), (#"\sigma"#, "σ"),
            (#"\omega"#, "ω"), (#"\Sigma"#, "Σ"), (#"\Delta"#, "Δ"), (#"\Omega"#, "Ω"),
            (#"\sum"#, "∑"), (#"\prod"#, "∏"), (#"\int"#, "∫"), (#"\infty"#, "∞"),
            (#"\sqrt"#, "√"), (#"\pm"#, "±"), (#"\times"#, "×"), (#"\cdot"#, "·"),
            (#"\div"#, "÷"), (#"\leq"#, "≤"), (#"\geq"#, "≥"), (#"\neq"#, "≠"),
            (#"\approx"#, "≈"), (#"\rightarrow"#, "→"), (#"\Rightarrow"#, "⇒"),
            (#"\in"#, "∈"), (#"\forall"#, "∀"), (#"\exists"#, "∃"), (#"\partial"#, "∂")
        ]
        var s = raw
        for (k, v) in map {
            s = s.replacingOccurrences(of: k, with: v)
        }
        return s
    }
}

// MARK: - Markdown Table Card

struct MarkdownTableCard: View {
    let headers: [String]
    let rows: [[String]]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                        Text(header)
                            .font(.caption.bold())
                            .frame(minWidth: 100, alignment: .leading)
                            .padding(8)
                    }
                }
                .background(FostaTheme.elevatedBackground(colorScheme))

                Divider()

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    HStack(spacing: 0) {
                        ForEach(0..<headers.count, id: \.self) { colIdx in
                            let val = colIdx < row.count ? row[colIdx] : ""
                            Text(val)
                                .font(.caption)
                                .frame(minWidth: 100, alignment: .leading)
                                .padding(8)
                        }
                    }
                    .background(rowIdx.isMultiple(of: 2) ? Color.clear : FostaTheme.elevatedBackground(colorScheme).opacity(0.4))
                }
            }
        }
        .background(FostaTheme.cardBackground(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(FostaTheme.subtleBorder(colorScheme), lineWidth: 1)
        )
    }
}

// MARK: - Native Swift Charts Card

struct FostaChartCard: View {
    let spec: FostaChartSpec
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = spec.title {
                Text(title)
                    .font(.subheadline.bold())
            }
            Chart(spec.data) { point in
                if spec.type.lowercased() == "line" {
                    LineMark(x: .value("Label", point.label), y: .value("Value", point.value))
                        .foregroundStyle(FostaTheme.brandPrimary)
                        .symbol(Circle())
                } else if spec.type.lowercased() == "area" {
                    AreaMark(x: .value("Label", point.label), y: .value("Value", point.value))
                        .foregroundStyle(FostaTheme.brandGradient.opacity(0.6))
                } else {
                    BarMark(x: .value("Label", point.label), y: .value("Value", point.value))
                        .foregroundStyle(FostaTheme.brandGradient)
                        .cornerRadius(4)
                }
            }
            .frame(height: 200)
        }
        .padding(12)
        .background(FostaTheme.cardBackground(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(FostaTheme.subtleBorder(colorScheme), lineWidth: 1)
        )
    }
}

// MARK: - Sandboxed HTML Live Preview Sheet

struct HTMLPreviewSheet: View {
    let html: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            #if canImport(WebKit) && canImport(UIKit)
            SandboxedHTMLWebView(html: html)
                .navigationTitle("HTML Preview")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Đóng") { dismiss() }
                    }
                }
            #else
            ScrollView {
                Text(html).font(.footnote.monospaced()).padding()
            }
            #endif
        }
    }
}

#if canImport(WebKit) && canImport(UIKit)
struct SandboxedHTMLWebView: UIViewRepresentable {
    let html: String

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif
