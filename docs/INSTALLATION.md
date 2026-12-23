# Hướng dẫn cài đặt & Build IPA (Fosta AI v1.0)

## Lưu ý về môi trường biên dịch iOS

Môi trường phát triển hiện tại chạy **Ubuntu 24.04 Linux** — hệ điều hành Linux không chứa Apple Xcode và iOS SDK nên **không thể biên dịch trực tiếp binary ARM64 `.ipa` trên Linux**.
Toàn bộ mã nguồn Swift lõi (`FostaCore`) đã được biên dịch và kiểm thử tự động thành công bằng Swift 6.0.3 trên Linux, toàn bộ mã SwiftUI iOS đã được kiểm tra cú pháp (`swiftc -parse`), và dự án đi kèm **Xcode Project hoàn chỉnh + Script macOS + GitHub Actions macOS CI** để xuất `.ipa` tự động.

---

## Cách 1: Cài trực tiếp bằng Xcode trên macOS (Khuyên dùng)

Yêu cầu: **macOS 14+**, **Xcode 16+**, **iOS 17.0+** trên iPhone/iPad.

1. Giải nén `FostaAI-v1.0-source.zip` (hoặc clone repo).
2. Mở file `FostaAI.xcodeproj` bằng Xcode.
3. Trong mục **Signing & Capabilities** của cả 2 target `FostaAI` và `FostaShareExtension`:
   - Chọn **Team** Apple ID cá nhân (tài khoản Apple ID miễn phí vẫn build cài trực tiếp lên iPhone qua cáp USB được).
   - Nếu Bundle ID `ai.fosta.client` đã có người dùng trên tài khoản miễn phí, đổi thành `com.<ten-cua-ban>.fostaai` (và Share Extension thành `com.<ten-cua-ban>.fostaai.share`), đồng thời đồng bộ App Group trong 2 file `.entitlements` và `FostaPlatformCoordinator.appGroupIdentifier`.
4. Kết nối iPhone/iPad và nhấn **Run (⌘R)**.

*(Nếu muốn tái tạo lại `.xcodeproj` bằng XcodeGen: cài `brew install xcodegen` rồi chạy `xcodegen generate` tại thư mục gốc.)*

---

## Cách 2: Build Unsigned IPA trên macOS (dùng với AltStore / SideStore / TrollStore / Sideloadly)

Chạy duy nhất một lệnh trên máy Mac có Xcode:

```bash
chmod +x scripts/build_unsigned_ipa.sh
./scripts/build_unsigned_ipa.sh
```

File đầu ra: `build/FostaAI-v1.0-unsigned.ipa`.

---

## Cách 3: Không có máy Mac — Build Unsigned IPA tự động bằng GitHub Actions CI

1. Đẩy thư mục `FostaAI/` lên một repository GitHub (public hoặc private).
2. Vào tab **Actions** → chọn workflow **Fosta AI iOS Build & Unsigned IPA** (`.github/workflows/ios-build.yml`) → nhấn **Run workflow**.
3. Workflow chạy trên runner `macos-15` của GitHub:
   - Chạy toàn bộ `swift test` cho `FostaCore`.
   - Build bản Release không cần chứng chỉ Apple Developer (`CODE_SIGNING_ALLOWED=NO`).
   - Đóng gói và tải lên artifact **`FostaAI-v1.0-unsigned-ipa`** chứa file `FostaAI-v1.0-unsigned.ipa`.
4. Tải file `.ipa` về và cài lên iPhone bằng AltStore, SideStore, Sideloadly hoặc công cụ ký doanh nghiệp của bạn.
