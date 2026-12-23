# Danh sách giới hạn còn tồn tại — Fosta AI v1.0

Tài liệu này báo cáo trung thực các giới hạn kỹ thuật của phiên bản v1.0 và các ràng buộc vốn có của hệ điều hành iOS:

1. **Chưa có file `.ipa` biên dịch sẵn trong môi trường Linux hiện tại**:
   - Môi trường chạy build hiện tại là Linux (`Ubuntu 24.04 x86_64`), không có macOS Xcode / iOS SDK.
   - Do đó chưa thể xuất trực tiếp binary `.ipa` tại đây. Dự án đã cung cấp sẵn `FostaAI.xcodeproj`, `scripts/build_unsigned_ipa.sh`, và workflow GitHub Actions `.github/workflows/ios-build.yml` trên `macos-15` để tạo `FostaAI-v1.0-unsigned.ipa` hoàn toàn tự động.

2. **Giới hạn thực thi nền của hệ điều hành iOS**:
   - iOS không cho phép bất kỳ ứng dụng App Store/sideload nào chạy tiến trình nền cục bộ vô thời hạn 24/7.
   - Fosta AI xử lý trung thực bằng **SQLite Checkpoint tự động** + **`BGProcessingTask`** + **Resume ngay khi mở lại app**. Để chạy Agent 24/7 khi đóng app, người dùng cần cấu hình **Remote Worker** (backend riêng).

3. **Giới hạn chạy Terminal / Compiler cục bộ trên iOS**:
   - Do cơ chế bảo mật sandbox & W^X của iOS, ứng dụng không thể chạy trình biên dịch (Swift/GCC/Node/Python) cục bộ.
   - Tab **Remote Runner** trong Coding Workspace yêu cầu người dùng cấu hình URL & Auth Token của máy chủ thực thi từ xa (không giả lập terminal hay báo build thành công giả).

4. **Âm thanh / Video (Audio/Video Transcription)**:
   - Ứng dụng đọc được metadata thật (`AVFoundation`: thời lượng, danh sách track) nhưng **chưa tích hợp sẵn dịch vụ Speech-to-Text/Whisper API riêng** để phiên âm nội dung lời nói thành văn bản; ứng dụng thông báo rõ điều này thay vì bịa nội dung.

5. **PDF dạng ảnh scan**:
   - PDF có lớp văn bản được trích xuất trực tiếp từng trang bằng Apple `PDFKit` kèm số trang.
   - PDF chỉ chứa ảnh scan (không có text layer) sẽ được báo trạng thái `.partialMetadataOnly` (chưa tự render từng trang PDF thành ảnh để chạy Vision OCR hàng loạt trong v1.0).

6. **Hiển thị LaTeX phức tạp**:
   - Bộ hiển thị LaTeX hiện chuyển đổi ký hiệu toán học phổ biến sang chữ Unicode toán học offline để không phụ thuộc CDN ngoài; các ma trận/phân số nhiều tầng phức tạp sẽ hiển thị dạng mã biểu thức đọc được thay vì bố cục typesetting KaTeX đầy đủ (có thể nâng cấp bằng bundle KaTeX offline trong v1.1).

7. **Git cục bộ trong Coding Workspace**:
   - Hỗ trợ đọc nhánh hiện tại từ `.git/HEAD` và đồng bộ thao tác qua GitHub REST API (khi có PAT); chưa nhúng thư viện `libgit2` C để thực hiện `git commit`/`git push` trực tiếp qua SSH trên iOS.

8. **Kiểm thử giao diện trực tiếp trên iOS Simulator / thiết bị thật**:
   - Toàn bộ logic lõi (`FostaCore`) đã vượt qua kiểm thử tự động trên Linux và toàn bộ mã SwiftUI đã vượt qua kiểm tra cú pháp `swiftc -parse`, nhưng cần chạy `xcodebuild` trên macOS/Simulator để xác minh cuối cùng về giao diện và tích hợp framework Apple (`PDFKit`, `Vision`, `PhotosUI`, `Charts`, `WKWebView`, `Keychain`).
