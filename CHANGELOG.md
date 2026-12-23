# Changelog — Fosta AI for iOS

## [1.0.0] - 2026-12-23

### Added
- **Custom API Engine (`FostaCore/API`)**:
  - Multi-provider architecture prioritizing Fosta API with zero vendor lock-in.
  - Full support for OpenAI Chat Completions, OpenAI Responses API, and Anthropic Messages API.
  - Smart `URLNormalizer` preventing duplicate `/v1` segments and respecting custom paths.
  - Complete `FostaAPIError` taxonomy (400, 401, 403, 404, 429 + `Retry-After`, 500–599, `URLError -1005`, timeout, offline, invalid model, context length exceeded, streaming interrupted).
  - Exponential backoff retry engine + request deduplication + model discovery (`/models`) + manual model registration + connection test.
- **Real-time Streaming & Conversation Engine**:
  - Chunk-safe UTF-8 `SSEParser` & multi-protocol `ProtocolStreamDecoder`.
  - Coalesced streaming updates, Stop Generation, Edit & Resend, Regenerate, Copy, Share, Branch Conversation.
  - Support for `ReasoningEffort` (`minimal`, `low`, `medium`, `high`, `xhigh`), capability-filtered parameters, Token Usage & optional cost tracking, and multi-turn Tool Calling loops.
- **Persistence & Security**:
  - Zero-dependency WAL-mode SQLite3 database with FTS5 full-text search across messages, memories, and documents.
  - iOS Keychain `SecurityManager` with strict per-provider host isolation, automatic secret log redaction, Prompt Injection Guard, and atomic Wipe All Data.
- **Advanced Memory System**:
  - 5 memory scopes (Short-term, Long-term, User Preferences, Conversation Summary, Project Memory), hybrid semantic + FTS5 retrieval, heuristic preference detection, context compression, and full user CRUD/toggle controls.
- **File Intelligence & Share Extension**:
  - Pure-Swift + zlib ZIP archive engine with Zip Slip & Zip Bomb protections.
  - Real extractors for PDF (PDFKit), DOCX, XLSX, PPTX, ZIP, CSV, JSON, HTML, XML, TXT, Markdown, Source Code, Images (Vision OCR + Vision API base64), and Audio/Video metadata (AVFoundation).
  - `FostaShareExtension` for importing files directly from the iOS Share Sheet.
  - Reliable `FostaDocumentPicker` (`UIDocumentPickerViewController` with `asCopy: true`), `NSFileCoordinator` + security-scoped coordinated file reader, unified sheet presentation (fixing iOS Menu/PhotosPicker/sheet conflicts & error 257), inline import progress indicator, and OCR text context inclusion.
- **Tools, Skills, MCP & Multi-Agent System**:
  - Real executable built-in tools: `calculator`, `data_analysis`, `file_reader`, `file_generator`, `knowledge_base`, `web_page_reader`, `web_search`, `github_integration`, custom REST API endpoints, and `MCPClient` (JSON-RPC 2.0 Streamable HTTP).
  - `SkillsManager` with Markdown/YAML frontmatter importer and per-tool permission matrix (`allow`, `ask`, `deny`).
  - `AgentOrchestrator` supporting Lead + Specialist agents, parallel execution (`TaskGroup`), shared blackboard, self-review, automatic SQLite checkpointing, resume capability, and hard guardrails (iterations, time, tokens, cost).
- **AI Coding Workspace & Background Manager**:
  - ZIP project import/export, file tree explorer, code editor, LCS Diff Viewer, AI Code Review, honest Remote Execution Runner integration, `BGTaskScheduler` registration, and optional 24/7 Remote Worker client.
- **Xcode Project & macOS CI**:
  - Complete `FostaAI.xcodeproj`, `project.yml`, `scripts/build_unsigned_ipa.sh`, and `.github/workflows/ios-build.yml`.
