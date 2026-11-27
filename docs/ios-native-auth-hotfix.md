# SoundShare — Hotfix đăng nhập iOS

## Tiến độ

- Bản trước hotfix đã build trên Codemagic, ký bằng Sideloadly và chạy trên iPhone iOS 26.5 theo xác nhận của người dùng. Clerk Native API và ứng dụng iOS đã được cấu hình trên Dashboard. Xcode lấy bundle ID từ `PRODUCT_BUNDLE_IDENTIFIER`. Bundle ID sau khi ký theo xác nhận trên thiết bị là `com.example.musicapp.K3QPKWL9M8`.
- Form email iOS đã chuyển sang giao diện SoundShare. Clerk vẫn tạo lượt đăng nhập, gửi và xác minh mã, rồi cấp phiên. Express xác minh Bearer token tại `GET /api/v1/auth/me` trước khi mở thư viện.
- Kiểm tra trên Windows đã đạt gồm `flutter pub get --enforce-lockfile`, `flutter analyze`, 345 Flutter test (8 ca hồi quy iOS), 25 Web test và kiểm tra YAML/Bash của Codemagic. Preflight được thử với cấu hình hợp lệ, từng biến bị thiếu, sai loại key và API URL dùng HTTP.
- Hotfix còn chờ nghiệm thu trên iPhone với IPA mới. Flutter test mô phỏng phản hồi HTTP qua SDK.
- Lượt thử tiếp theo trên iPhone đã qua form đăng nhập. Log thiết bị ghi yêu cầu lấy Clerk token trả HTTP 200 và bắt đầu xác minh Express. Bộ kiểm thử backend tái hiện HTTP 401 khi token Bearer hợp lệ thiếu `azp` và server bật danh sách origin. Express nay xét `azp` sau khi xác minh chữ ký, chấp nhận trường hợp thiếu claim trong request Bearer không mang header trình duyệt và giữ kiểm tra issuer, audience, thời hạn và trạng thái phiên. Cần triển khai backend trên Render và thử lại bằng IPA hiện tại.

## Phân tích nguyên nhân

| Vị trí | Phát hiện |
| --- | --- |
| `ClerkAuthentication` → `ClerkSignInPanel` → `ClerkIdentifierInput` | Ô mặc định thiếu validator và cấu hình bàn phím/autocorrect cho email. Panel chỉ có phản hồi nếu nhận được lỗi SDK. `Openable` có thể hủy ô nhập khi đổi bước. Panel còn gọi reset trong lúc build nếu trạng thái không có bước hiển thị. Đây là đường có thể quay lại bước đầu. Lần xóa email trên iPhone vẫn cần log để xác định chính xác. |
| `clerk_auth 0.0.18-beta` | `attemptSignIn` so sánh identifier phân biệt hoa/thường. Panel mặc định gửi identifier mỗi lần gọi, gồm lúc xác minh mã. Khi Clerk trả identifier đã chuẩn hóa, SDK có thể tạo lượt khác, làm mã cũ mất hiệu lực. Một số lỗi cũng làm panel xóa strategy và mã, khiến người dùng mất bước đang nhập. |
| `ClerkAuth`, `ClerkAuthBuilder`, `AuthenticationScaffold`, Riverpod | `ClerkAuth` tạo SDK trong `initState`; builder rebuild theo client/environment. Form signed-out giữ vị trí trong cây và scaffold có GlobalKey khi đổi breakpoint. `SessionScope` chỉ được tạo sau khi xác thực, khóa theo tài khoản và session ID. Chưa thấy Riverpod hoặc rebuild thông thường tự hủy form. Builder SDK kiểm tra user, còn cổng iOS kiểm tra session active và thời hạn. |
| `ClerkErrorListener` và `clerk_vi.dart` | Listener mặc định hiển thị SnackBar qua ScaffoldMessenger. Một số nhánh lỗi đi vào callback riêng và chỉ reset UI. Adapter tiếng Việt trả chuỗi tĩnh cho lỗi external và JWT, chưa thấy exception từ việc tra bản dịch. Adapter cũ chèn lời nhắn server vào mẫu dịch. Hotfix ánh xạ mã đã biết sang thông báo tiếng Việt nội tuyến và dùng thông báo chung cho mã khác. |
| `Info.plist`, Codemagic | Đăng nhập email dùng HTTPS của Clerk qua Dart SDK. Hướng này dùng xác minh bằng mật khẩu hoặc mã trong ứng dụng. Có key ở build time chỉ xác nhận cấu hình có mặt. Kết nối instance đúng và claim hợp lệ cần kết quả thực tế. |

## Audit SDK

- `pubspec.lock` khóa `clerk_flutter` và `clerk_auth` tại `0.0.18-beta`. Mã cache xác nhận phiên bản này có bản vá nút Continue do guard timestamp loại nhầm phản hồi và đã hỗ trợ `needs_client_trust`. [Changelog Flutter](https://pub.dev/packages/clerk_flutter/versions/0.0.18-beta/changelog) · [Issue #436](https://github.com/clerk-community/clerk-sdk-flutter/issues/436) · [PR #437](https://github.com/clerk-community/clerk-sdk-flutter/pull/437) · [Device Trust #419](https://github.com/clerk-community/clerk-sdk-flutter/pull/419)
- Form iOS gửi identifier ở bước đầu, giữ strategy khi mã bị từ chối và chỉ xác minh mã khi người dùng chủ động gửi. Các bước sau dùng cùng lượt Clerk. [Identifier #443](https://github.com/clerk-community/clerk-sdk-flutter/issues/443) · [Mã sai #448](https://github.com/clerk-community/clerk-sdk-flutter/issues/448) · [Gửi lặp #447](https://github.com/clerk-community/clerk-sdk-flutter/issues/447)
- SDK có guard cho background refresh. Một refresh đã bắt đầu vẫn có thể chồng với thao tác đăng nhập. iOS refresh khi trở lại foreground với phiên đang tồn tại hoặc khi API trả 401. SDK lấy token khi API cần. Khởi tạo client/environment có timeout nội bộ 1 giây mỗi request trong SDK, nên mạng chậm lúc khởi tạo có thể cần thử lại. [Race khi refresh #425](https://github.com/clerk-community/clerk-sdk-flutter/issues/425) · [Changelog Auth](https://pub.dev/packages/clerk_auth/versions/0.0.18-beta/changelog)
- Giữ phiên bản SDK đã khóa. Đăng ký, khôi phục mật khẩu và các lựa chọn bổ sung tiếp tục dùng giao diện Clerk. OAuth, callback và passkey cần kiểm tra thiết bị nếu dùng trên instance.

## Chẩn đoán trong bản testing

Workflow `soundshare-ios-unsigned` bật `IOS_AUTH_DIAGNOSTICS=true`. Lọc console iOS theo `[SoundShare iOS auth]`. Đặt cờ thành `false` cho bản phân phối. Thông báo lỗi tiếng Việt hoạt động trong cả hai chế độ.

Codemagic dùng Flutter `3.47.4` và Dart `3.13.3` như môi trường đã kiểm thử. Kênh `stable` từng chọn SDK mới hơn, yêu cầu thay bốn dependency và làm `flutter pub get --enforce-lockfile` dừng trước bước build iOS. Workflow ghim phiên bản Flutter và tiếp tục dùng lockfile hiện tại.

Log gồm khởi tạo, sự hiện diện của publishable key, gửi và kiểm tra định dạng identifier, giai đoạn FAPI và mã HTTP, mã lỗi đã biết, stage của lượt đăng nhập, loại factor, trạng thái phiên, kết quả `/auth/me` và loại lỗi lưu trữ. SDK dạng Dart này dùng cache file trong sandbox ứng dụng. Nếu lớp lưu trữ phát lỗi Keychain, chẩn đoán ghi loại lỗi. Log chỉ chứa nhãn cố định, mã đã biết và số trạng thái.

## Nghiệm thu trên thiết bị

1. Build IPA mới trên Codemagic và ký bằng Sideloadly. Nhập email sai định dạng, xác nhận form giữ nội dung và báo lỗi ngay. Console chỉ có kết quả validation cho thao tác này.
2. Đăng nhập bằng mật khẩu hoặc OTP theo cấu hình instance. Thử mã sai rồi nhập lại mã vừa nhận. Trên thiết bị chưa tin cậy, hoàn thành Device Trust và thử MFA nếu được yêu cầu.
3. Tắt mạng trước khi gửi, kiểm tra lỗi và khả năng thử lại. Đổi sáng/tối hoặc xoay màn hình giữa các bước.
4. Xác nhận console ghi phiên active rồi backend verified. Nếu backend trả 401, đối chiếu instance Clerk và audience. [Tài khoản và thư viện riêng](auth-real-data.md)
5. Đóng và mở lại ứng dụng để kiểm tra khôi phục phiên. Thử đăng xuất, đăng nhập lại và các lựa chọn đăng ký/khôi phục/OAuth nếu instance cung cấp.

## File thay đổi

- `lib/main.dart`, `lib/app/app.dart`, `lib/core/config/clerk_config.dart` chọn nhánh iOS, gắn SDK và chuyển phiên hợp lệ vào gate.
- `lib/features/auth/presentation/ios_clerk_scope.dart`, `ios_sign_in_form.dart`, `native_auth_screen.dart` quản lý khởi tạo và các bước form.
- `lib/features/auth/application/ios_auth_diagnostics.dart` ghi chẩn đoán đã lọc và áp dụng timeout cho HTTP Clerk.
- `lib/features/auth/presentation/session_scope.dart`, `session_gate.dart` ghi kết quả xác minh backend cho iOS.
- `lib/l10n/app_vi.arb`, `clerk_vi.dart` và hai bản dịch Dart sinh tự động cập nhật nội dung lỗi.
- `codemagic.yaml` kiểm tra biến cấu hình, giữ dependency theo lockfile và bật chẩn đoán khi build IPA testing.
- `test/ios_native_auth_test.dart` kiểm thử hồi quy qua SDK đã khóa. `DESIGN.md` và `docs/auth-real-data.md` liên kết báo cáo.
