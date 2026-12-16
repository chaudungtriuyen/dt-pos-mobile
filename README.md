# DT-POS Mobile (iPhone & Android)

App WebView bọc trực tiếp WebApp **`https://dt-pos-demo.ai.studio/`**, tự động chặn kết nối WebSocket của `Local Print Relay` (`ws://127.0.0.1:9191/ws` hoặc IP LAN) và bắn lệnh **ESC/POS** (ZyWell ZY303) & **TSPL** (XPrinter XP-365B) thẳng qua **TCP cổng 9100** trên mạng Wi-Fi/LAN — **không cần PC chạy Relay**.

## Cấu trúc dự án
- `lib/src/bridge/websocket_hook_js.dart`: Hook `window.WebSocket` trong WebView để nhận `RAW_PRINT_BATCH` và `SCAN_PRINTERS` từ `src/lib/printBridge.ts`.
- `lib/src/services/lan_printer_service.dart`: Gửi lệnh raw qua TCP Socket (`9100`) và quét dải Wi-Fi `/24` tìm máy in mở cổng `9100`.
- `lib/src/ui/pos_webview_screen.dart`: Màn hình chính chạy WebApp, thanh trạng thái in LAN, nút tải lại và cài đặt IP Bill/Tem dự phòng + URL WebApp.
- `platform_configs/android/AndroidManifest.xml` & `platform_configs/ios/Info.plist`: Quyền mạng LAN cho Android và `NSLocalNetworkUsageDescription` + `NSAllowsLocalNetworking` cho iOS.
- `.github/workflows/build.yml`: Workflow GitHub Actions tự động test và build `app-release.apk` (Android) + `dt-pos-mobile-unsigned.ipa` (iOS).

## Cách build file cài cho Android (.apk) & iPhone (.ipa)

### Cách 1: Build tự động trên GitHub Actions (Không cần cài Flutter hay mua Mac)
1. Tạo 1 repo mới trên GitHub và đẩy toàn bộ thư mục `dt-pos-mobile` lên nhánh `main`.
2. Vào tab **Actions** trên GitHub -> chạy workflow **Build DT-POS Mobile (Android APK & iOS IPA)**.
3. Sau khi chạy xong (~5 phút), tải 2 file ở mục **Artifacts**:
   - `dt-pos-mobile-android-apk`: chứa `app-release.apk` (chép sang Android cài trực tiếp).
   - `dt-pos-mobile-ios-unsigned-ipa`: chứa `dt-pos-mobile-unsigned.ipa` (ký bằng chứng chỉ Apple Developer / AltStore / Sideloadly / TestFlight để cài lên iPhone).

### Cách 2: Build trên máy có cài Flutter SDK
```bash
flutter create --platforms=android,ios --project-name dt_pos_mobile --org com.dtpos.mobile .
cp platform_configs/android/AndroidManifest.xml android/app/src/main/AndroidManifest.xml
cp platform_configs/ios/Info.plist ios/Runner/Info.plist
flutter pub get
flutter test
flutter build apk --release
```

## Lưu ý khi sử dụng với XP-365B & ZY303
1. Chuyển cả **XP-365B** và **ZY303** sang IP động (DHCP) hoặc IP tĩnh cùng dải `192.168.0.x` với Wi-Fi điện thoại.
2. Nên gán IP cố định theo MAC trên Router (`192.168.0.1`) cho 2 máy in để IP không đổi khi mất điện.
3. Trên iPhone, lần đầu bấm in hoặc quét máy in, hãy chọn **Cho phép (Allow)** khi iOS hỏi quyền **Mạng cục bộ (Local Network)**.
4. Đăng nhập trên WebApp bằng **tài khoản/mật khẩu** (Google Sign-In popup bị chính sách bảo mật của Google chặn trong WebView nhúng).
