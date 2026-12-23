# Hướng dẫn cấu hình Fosta API & Custom API

## 1. Thiết lập nhanh Fosta API (Khuyên dùng)

1. Mở ứng dụng **Fosta AI** trên iPhone hoặc iPad.
2. Mở Thanh bên (**Sidebar**) → chọn **API & Cài đặt** (hoặc nhấn nút **Thiết lập Fosta API ngay** trên màn hình chào mừng).
3. Chọn mục **Fosta API (Ưu tiên)** đã tạo sẵn.
4. Nhập thông tin:
   - **Base URL**: ví dụ `https://api.fosta.ai/v1` (hoặc URL proxy/gateway Fosta của riêng bạn).
   - **API Key**: dán Fosta API Key của bạn (ứng dụng lưu trực tiếp trong **iOS Keychain**, không ghi vào log hay SQLite).
   - **Giao thức API**: chọn `OpenAI Chat Completions` (hoặc `OpenAI Responses API` / `Anthropic Messages API` tùy endpoint).
   - **Custom Headers** *(tùy chọn)*: thêm header đặc thù nếu gateway của bạn yêu cầu (ví dụ `X-Tenant-ID`, `HTTP-Referer`,...).
5. Nhấn **Lưu & Kiểm tra kết nối API**:
   - Ứng dụng đo độ trễ thực tế và phân biệt rõ lỗi **API Key (401/403)**, **Endpoint (404)**, **Model**, **Hạn mức (429)** hay **Kết nối mạng (-1005 / Timeout)**.
6. Nhấn **Tự động lấy danh sách Model (/models)** để đồng bộ các model nhà cung cấp hỗ trợ, hoặc dùng mục **Thêm Model thủ công** nếu endpoint không mở `/models`.
7. Nhấn **Chọn** bên cạnh model mong muốn và quay lại tab **Trò chuyện** để bắt đầu chat & streaming ngay lập tức.

---

## 2. Quy tắc chuẩn hóa Base URL

Fosta AI sử dụng `URLNormalizer` với quy tắc an toàn:
- Nếu Base URL là `https://api.fosta.ai/v1` → gọi `https://api.fosta.ai/v1/chat/completions` (**không bao giờ** sinh ra `/v1/v1/...`).
- Nếu Base URL có tiền tố phiên bản tùy chỉnh như `https://gateway.company.com/proxy/v2` → giữ nguyên `/proxy/v2/chat/completions`.
- Nếu bạn dán trực tiếp full endpoint `https://api.fosta.ai/v1/responses` → ứng dụng giữ nguyên URL đó.

---

## 3. Thêm nhiều nhà cung cấp cùng lúc

Bạn có thể thêm song song **Fosta API**, **OpenAI-compatible**, **Anthropic-compatible**, **OpenRouter**, **DeepSeek**, **Ollama/vLLM LAN**,...
- Mỗi nhà cung cấp có mục Keychain riêng theo UUID.
- Trước mỗi request, `SecurityManager.validatedAPIKey` xác minh **host của URL đích phải khớp tuyệt đối với host trong Base URL của nhà cung cấp đó**, đảm bảo không bao giờ rò rỉ API Key sang endpoint khác.

---

## 4. Tùy chỉnh Reasoning Effort & Tham số sinh

Nhấn biểu tượng **Tuning Fork** trên góc phải màn hình Chat để điều chỉnh:
- **System Prompt**
- **Reasoning Effort**: `Minimal`, `Low`, `Medium`, `High`, `Extra High`
- **Temperature**, **Top P**, **Max Tokens** (để trống nếu muốn dùng hạn mức tối đa của nhà cung cấp)
- **Streaming SSE**, **Memory**, **Tool Calling**

Ứng dụng chỉ truyền các tham số mà model & giao thức hỗ trợ (ví dụ tự động bỏ `temperature`/`top_p` trên dòng `o1`/`o3`/`o4` hoặc Anthropic Extended Thinking).
