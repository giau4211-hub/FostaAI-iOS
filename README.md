# Fosta AI v1.0 — Native iOS Custom API AI Client

**Fosta AI** là ứng dụng AI Client gốc trên iOS (Swift 5.10 / SwiftUI / Swift Concurrency / SQLite3 FTS5 / iOS Keychain) được thiết kế theo kiến trúc modular độc lập, hỗ trợ đa nhà cung cấp Custom API với **Fosta API** làm nhà cung cấp ưu tiên nhưng không khóa cứng vào bất kỳ nhà cung cấp nào.

Người dùng chỉ cần nhập **API Key**, **Base URL**, và chọn hoặc thêm **Model** để sử dụng trực tiếp toàn bộ năng lực thực tế của nhà cung cấp AI ngay trên iPhone và iPad — không cần Codex CLI, không cần máy tính trung gian, không đặt giới hạn token nhân tạo từ ứng dụng.

---

## Tính năng chính đã triển khai (v1.0.0)

### 1. Hệ thống Custom API Engine (`FostaCore/API`)
- Hỗ trợ **Custom Base URL**, **Custom API Key**, **Custom Headers**, **Custom Model ID**.
- Hỗ trợ 3 giao thức chính: **OpenAI Chat Completions**, **OpenAI Responses API**, **Anthropic Messages API**.
- Quản lý nhiều nhà cung cấp đồng thời; Fosta API được cấu hình sẵn làm mẫu ưu tiên.
- **Chuẩn hóa URL thông minh (`URLNormalizer`)**: không bao giờ tự ý lặp `/v1` khi đường dẫn đã có `/v1`, `/v2`, `/custom/...` hoặc endpoint đầy đủ.
- **Cô lập API Key theo Host (`SecurityManager`)**: kiểm tra khớp host của Base URL trước khi đính kèm Key từ iOS Keychain; tuyệt đối không gửi nhầm Key sang nhà cung cấp khác, tự động ẩn Key khỏi nhật ký.
- Tự động lấy danh sách model (`/models`), thêm model thủ công, kiểm tra kết nối & độ trễ thực tế, lọc tham số theo `ModelCapabilities`.
- Phân loại lỗi chi tiết: HTTP `400`, `401`, `403`, `404`, `429` (có `Retry-After`), `500–599`, `URLError -1005`, Timeout (`-1001`), mất mạng, Invalid Model, Streaming Interrupted, Context Length Exceeded.
- Retry Engine với exponential backoff + jitter và chống gửi trùng lặp request.

### 2. AI Generation & SSE Streaming Engine (`FostaCore/Streaming`, `FostaCore/Generation`)
- Bộ phân tích SSE thực sự (`SSEParser`) an toàn biên chunk UTF-8 cho cả 3 giao thức.
- Streaming thời gian thực tối ưu coalescing (~25fps) không giật lag UI; hỗ trợ **Stop Generation**, **Edit & Resend**, **Regenerate**, **Copy**, **Share**, **Branch Conversation**.
- Tùy chỉnh đầy đủ: System Prompt, Temperature, Top P, Max Tokens, **Reasoning Effort** (`Minimal`, `Low`, `Medium`, `High`, `Extra High`), Structured Output JSON Schema, và **Tool Calling** đa vòng thực thi thật.
- Thống kê Token Usage (prompt / completion / reasoning / cached) và ước tính chi phí khi model có metadata giá.

### 3. Giao diện Native iOS SwiftUI (`FostaAIApp`)
- Thiết kế thương hiệu Fosta AI độc lập, hỗ trợ **Dark Mode / Light Mode**, **Haptic Feedback**, thích ứng **iPhone** (`NavigationStack` + Sidebar) và **iPad** (`NavigationSplitView`).
- Hiển thị **Markdown**, **Syntax Highlighting**, **LaTeX**, **Bảng biểu**, **Biểu đồ Swift Charts** (`fosta-chart`), và **Preview HTML** trong `WKWebView` không lưu trạng thái.

### 4. Advanced Memory System (`FostaCore/Memory`)
- 5 tầng bộ nhớ: Ngắn hạn, Dài hạn, Sở thích người dùng, Tóm tắt hội thoại, Bộ nhớ dự án.
- Truy xuất lai **Hybrid Semantic + SQLite FTS5** chỉ nạp các mục liên quan nhất thay vì gửi toàn bộ lịch sử.
- Tự động nén ngữ cảnh (**Context Compression**) khi hội thoại tiến sát cửa sổ ngữ cảnh.
- Người dùng có toàn quyền xem, thêm, sửa, xóa, bật/tắt từng mục hoặc tắt toàn bộ bộ nhớ.

### 5. File Intelligence (`FostaCore/Files` + `FostaShareExtension`)
- Nhập file trực tiếp từ iOS **Files** (security-scoped resources), **Photos**, và **Share Sheet Extension**.
- Trích xuất thật: **PDF** (Apple PDFKit kèm số trang), **DOCX / XLSX / PPTX** (pure-Swift ZIP + XML), **ZIP** (chống Zip Slip & Zip Bomb), **CSV / JSON / HTML / XML / TXT / Markdown / Source Code**, **OCR ảnh** (Apple Vision `VNRecognizeTextRequest`), và kiểm tra metadata **Audio/Video** (`AVFoundation`).
- Lập chỉ mục FTS5, chia đoạn kèm trích dẫn nguồn/trang/dòng; báo trung thực `.unsupported` hoặc `.partialMetadataOnly` thay vì giả vờ đã đọc.

### 6. Multi-Agent, Tools, MCP & Skills (`FostaCore/Agents`, `Tools`, `Skills`)
- **8 vai trò Agent**: Lead, Research, Coding, Analysis, Planning, Review, Testing, Custom Agent.
- Thực thi song song qua Swift `TaskGroup`, chia sẻ ngữ cảnh (Shared Blackboard), tự đánh giá (**Self-Review**), tự lưu **SQLite Checkpoint** sau mỗi bước, hỗ trợ **Resume** khi mở lại app, cùng giới hạn an toàn (số vòng lặp, thời gian, ngân sách token, chi phí).
- **Công cụ thực thi thật**: Calculator (recursive-descent), Data Analysis (CSV stats), File Reader, File Generator, Knowledge Base, Web Page Reader, Web Search (Tavily / Brave / Serper / SearXNG), GitHub REST API, Custom REST API, và **MCP Client** (JSON-RPC 2.0 Streamable HTTP).
- **Skills Manager**: tạo Skill mới, import từ tệp `.md` (YAML frontmatter), bật/tắt, và ma trận phân quyền công cụ (`Cho phép` / `Hỏi xác nhận` / `Chặn`).

### 7. AI Coding Workspace & Background Manager (`FostaCore/CodingWorkspace`, `Background`)
- Nhập/xuất dự án `.zip`, duyệt cây thư mục, chỉnh sửa mã nguồn, **Diff Viewer** trực quan (thuật toán LCS), AI Code Review toàn dự án.
- Tích hợp **Remote Execution Runner** (chạy lệnh build/test thật trên máy chủ từ xa của người dùng; không giả lập terminal cục bộ trên iOS).
- **Background Task Manager**: đăng ký `BGTaskScheduler`, tự khôi phục checkpoint khi mở lại app, và tùy chọn **Remote Worker 24/7**.

---

## Cấu trúc thư mục

```text
FostaAI/
├── FostaAI.xcodeproj/           # Xcode Project sẵn sàng mở trên macOS
├── project.yml                  # Đặc tả XcodeGen tương đương
├── Packages/FostaCore/          # Swift Package lõi đa nền tảng (iOS + Linux test)
│   ├── Sources/FostaCore/       # API, Streaming, Storage, Memory, Files, Tools, Skills, Agents, Workspace, Background, Security
│   └── Tests/FostaCoreTests/    # Bộ kiểm thử tự động XCTest
├── FostaAIApp/                  # Ứng dụng Native iOS SwiftUI
├── FostaShareExtension/         # iOS Share Sheet Extension
├── scripts/build_unsigned_ipa.sh# Script build Unsigned IPA trên macOS
├── .github/workflows/           # CI tự động build & đóng gói Unsigned IPA trên macOS
└── docs/                        # Tài liệu cài đặt, Fosta API, Test Report, Giới hạn
```

Xem thêm:
- [Hướng dẫn cấu hình Fosta API](docs/FOSTA_API_SETUP.md)
- [Hướng dẫn cài đặt & Build IPA](docs/INSTALLATION.md)
- [Báo cáo kiểm thử (Test Report)](docs/TEST_REPORT.md)
- [Danh sách giới hạn còn tồn tại](docs/KNOWN_LIMITATIONS.md)
- [Changelog](CHANGELOG.md)
