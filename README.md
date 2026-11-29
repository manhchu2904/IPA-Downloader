# IPA Downloader

<p align="center">
  <img src="icon.png" width="110" alt="IPA Downloader Icon" style="border-radius: 24px;" />
</p>

<p align="center">
  <a href="https://github.com/manhchu2904/IPA-Downloader/actions/workflows/release-build.yml"><img src="https://github.com/manhchu2904/IPA-Downloader/actions/workflows/release-build.yml/badge.svg" alt="Release Build" /></a>
  <a href="https://github.com/manhchu2904/IPA-Downloader/actions/workflows/nightly-build.yml"><img src="https://github.com/manhchu2904/IPA-Downloader/actions/workflows/nightly-build.yml/badge.svg" alt="Nightly Build" /></a>
  <a href="https://github.com/manhchu2904/IPA-Downloader/releases"><img src="https://img.shields.io/github/v/release/manhchu2904/IPA-Downloader?include_prereleases&label=Release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/iOS-15.0%2B-blue" alt="iOS 15.0+" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--2.0--only-blue.svg" alt="License: GPL-2.0-only" /></a>
</p>

<p align="center">
  <b>Tiếng Việt</b> | <a href="README_EN.md">English</a>
</p>

Ứng dụng iOS viết bằng SwiftUI giúp tìm kiếm ứng dụng, xem lại các app đã mua, hạ cấp phiên bản cũ, tải file `.ipa` trực tiếp từ App Store và cài thẳng lên máy mà không cần máy tính.

Ứng dụng dùng lõi Go từ [`majd/ipatool`](https://github.com/majd/ipatool) qua `gomobile` cùng **Unicorn Engine 2.1.4** (chạy chế độ thông dịch TCI) để xử lý chữ ký FairPlay SAP ngay trên thiết bị.

---

## Tính năng chính

- **Kết nối trực tiếp tới Apple**: Đăng nhập Apple ID (có 2FA) và tải thẳng từ máy chủ Apple. Phiên đăng nhập được lưu cục bộ trên máy và tự làm mới khi hết hạn.
- **Tìm kiếm & Danh sách đã mua**: Tìm ứng dụng trên App Store, đổi vùng Storefront nhanh, và xem lại các app đã mua của tài khoản (kể cả app đã bị gỡ khỏi App Store).
- **Xem và tải phiên bản cũ**: Tra cứu nhanh danh sách bản cũ kèm số phiên bản hiển thị (vd: `v1.2.3`) hoặc nhập trực tiếp External Version ID để tải.
- **Tạm dừng / Tiếp tục & Tải nền**: Cho phép tạm dừng rồi tải tiếp phần còn dở mà không phải tải lại từ đầu, hiển thị tốc độ theo thời gian thực và vẫn chạy ổn định khi thoát ra ngoài hay khoá màn hình.
- **Nhiều Apple ID & Sao lưu**:
  - Hỗ trợ đăng nhập nhiều tài khoản; file `.ipa` tải về được chia riêng theo từng thư mục (`Documents/IPAs/<Apple_ID>/`) để tránh nhầm bản quyền khi cài.
  - Hỗ trợ duyệt/nhập file `.ipa` từ ứng dụng Tệp (Files) và xuất/nhập bản sao lưu tài khoản có mã hoá (`.ipadlbackup`).
- **Cài đặt trực tiếp vào máy (OTA)**:
  - Cài file `.ipa` ngay trong ứng dụng qua `itms-services://`, có 2 chế độ tuỳ chọn ở tab **Tài khoản**:
    1. **Trực tiếp (Khuyên dùng)**: Không cần cài chứng chỉ. Chỉ gửi thông tin cơ bản (`Bundle ID`, tên app, phiên bản, cổng cục bộ) để tạo manifest HTTPS, còn file `.ipa` truyền trực tiếp từ máy qua `http://127.0.0.1:<port>/payload.ipa`.
    2. **HTTPS Cục bộ (Thử nghiệm)**: Tự tạo chứng chỉ Root CA nội bộ (RSA-2048) trên máy để cấp manifest và `.ipa` qua HTTPS cục bộ (cần cài và bật tin cậy hồ sơ chứng chỉ trong *Cài đặt → Cài đặt chung → Giới thiệu → Cài đặt tin cậy chứng chỉ*).

---

## Yêu cầu & Lưu ý

- **Hệ điều hành**: iOS / iPadOS 15.0 trở lên.
- **Cài đặt**: Không cần bật JIT — chạy được bình thường khi cài qua TrollStore, SideStore, AltStore, Sideloadly hoặc chứng chỉ cá nhân/doanh nghiệp.
- **Build trên GitHub Actions**: Nightly Build có tuỳ chọn xuất `.ipa` (cho máy thật), `.app` (cho iOS Simulator `arm64`), hoặc cả hai.

---

## Tham khảo & Cảm ơn

- **[majd/ipatool](https://github.com/majd/ipatool)** bởi [Majd Alfhaily](https://github.com/majd) — lõi giao tiếp App Store API và tải IPA.
- **[Unicorn Engine](https://www.unicorn-engine.org/)** — trình giả lập CPU phục vụ ký FairPlay SAP.

---

## Giấy phép

Phát hành theo giấy phép **GNU General Public License v2.0 only (`GPL-2.0-only`)** — chỉ áp dụng phiên bản 2.0 (không kèm điều khoản "or any later version"), xem chi tiết tại [LICENSE](LICENSE). Dự án chọn `GPL-2.0-only` để tương thích khi liên kết tĩnh với **Unicorn Engine**.

**Thành phần bên thứ ba:**
- **[Unicorn Engine 2.1.4](https://github.com/unicorn-engine/unicorn)** (và bản vá trong [`scripts/patches/unicorn-ios.patch`](scripts/patches/unicorn-ios.patch)): `GPL-2.0-only`
- **[majd/ipatool](https://github.com/majd/ipatool)**: `MIT`

## Miễn trừ trách nhiệm

Dự án phục vụ mục đích học tập và sao lưu ứng dụng cá nhân. Ứng dụng không liên kết với Apple Inc.; người dùng tự chịu trách nhiệm khi sử dụng.
