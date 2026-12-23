# Test Report — Fosta AI v1.0

**Ngày kiểm thử:** 2026-12-23  
**Môi trường chạy kiểm thử:** Ubuntu 24.04.5 LTS (`x86_64`), Swift 6.0.3 (`swift-6.0.3-RELEASE`), SQLite3 + FTS5, zlib.

---

## 1. Kết quả kiểm thử tự động `FostaCore` (`swift test`)

- **Lệnh thực thi:** `swift test --package-path Packages/FostaCore`
- **Biên dịch:** Thành công (`Build complete!`, **0 lỗi**, **0 cảnh báo**)
- **Tổng số test:** **11 / 11 PASSED** (`0 failures`, `0 unexpected`, thời gian `0.501s`)

| # | Test Case | Phạm vi kiểm thử | Kết quả | Thời gian |
|---|---|---|---|---|
| 1 | `testURLNormalizerNeverDuplicatesV1` | Chuẩn hóa Base URL, không lặp `/v1`, giữ nguyên path `/v2` & full endpoint, suy diễn `/models` | **PASS** | 0.101s |
| 2 | `testErrorClassificationMatrix` | Phân loại chính xác HTTP 400, 401, 403, 404, 429 (`Retry-After`), 503, `URLError -1005`, Timeout, Invalid Model, Context Length Exceeded | **PASS** | 0.001s |
| 3 | `testSecurityIsolationAndPromptInjectionGuard` | Cô lập API Key theo host, chặn gửi nhầm host, ẩn API Key trong log, phát hiện & bọc Prompt Injection | **PASS** | 0.002s |
| 4 | `testCapabilityFilteredPayloadBuilder` | Lọc tham số theo `ModelCapabilities` (bỏ `temperature`/`top_p` trên model suy luận), map 5 mức `ReasoningEffort`, hỗ trợ Anthropic `thinking` | **PASS** | 0.004s |
| 5 | `testSSEParserAndMultiProtocolDecoding` | Parse SSE cắt biên chunk UTF-8 cho cả 3 giao thức: OpenAI Chat Completions, OpenAI Responses API, Anthropic Messages API | **PASS** | 0.001s |
| 6 | `testRetryRecoveryAndModelDiscovery` | Retry Engine khôi phục sau `URLError -1005` và đồng bộ danh sách model `/models` | **PASS** | 0.047s |
| 7 | `testEndToEndConversationStreamingToolCallBranchAndPersistence` | Luồng Chat SSE + thực thi thật công cụ `calculator` (`(25 * 4) + sqrt(144) = 112`) + tách nhánh (Branch) + trích xuất Memory + mở lại SQLite sau restart + FTS5 Search | **PASS** | 0.069s |
| 8 | `testFileIntelligenceZIPDOCXAndSecurity` | Đọc/ghi ZIP pure-Swift, trích xuất DOCX XML + tìm kiếm trích dẫn, thống kê CSV (`DataAnalysisTool`), báo trung thực `.unsupported` cho binary lạ, chặn Zip Slip `../../` | **PASS** | 0.077s |
| 9 | `testSkillsImportAndMCPClient` | Import Skill từ Markdown + YAML frontmatter, giao thức MCP JSON-RPC 2.0 (`initialize`, `tools/list`, `tools/call`) và nạp tool vào `ToolRuntime` | **PASS** | 0.048s |
| 10 | `testMultiAgentOrchestratorAndCheckpointing` | Lead Agent lập kế hoạch + chạy song song Specialist Agents + Review Agent Self-Review + lưu Checkpoint SQLite + thống kê token | **PASS** | 0.053s |
| 11 | `testCodingWorkspaceDiffZipAndWipeAllData` | Import ZIP dự án, chỉnh sửa file, sinh Diff LCS, Export ZIP, kiểm tra Remote Runner không giả lập terminal, Wipe All Data | **PASS** | 0.098s |

---

## 2. Kiểm tra cú pháp toàn bộ mã iOS SwiftUI & Xcode Project

- **Lệnh kiểm tra cú pháp:** `swiftc -parse` trên toàn bộ **13 / 13** tệp `.swift` trong `FostaAIApp/` và `FostaShareExtension/`.
  - **Kết quả:** **13 / 13 PASS** (0 lỗi cú pháp).
- **Kiểm tra tham chiếu `FostaAI.xcodeproj/project.pbxproj`:**
  - Xác minh toàn bộ **17 / 17** đường dẫn nguồn và tài nguyên trong `project.pbxproj` đều tồn tại thực tế trên đĩa.

---

## 3. Báo cáo trung thực trạng thái Build iOS (.ipa)

- **Trạng thái build `.ipa` tại môi trường hiện tại:** **Chưa build trực tiếp** vì máy chủ hiện tại chạy Linux (`Ubuntu 24.04`), không có Apple Xcode và iOS SDK.
- **Giải pháp build đã bàn giao sẵn:**
  1. `FostaAI.xcodeproj` hoàn chỉnh (mở trực tiếp bằng Xcode 16+ trên macOS).
  2. `scripts/build_unsigned_ipa.sh` để build và đóng gói `FostaAI-v1.0-unsigned.ipa` chỉ bằng 1 lệnh trên macOS.
  3. `.github/workflows/ios-build.yml` tự động chạy `swift test`, biên dịch iOS Release không cần chứng chỉ Apple, và xuất artifact `FostaAI-v1.0-unsigned.ipa` trên runner `macos-15`.
