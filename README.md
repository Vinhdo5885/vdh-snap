# VDH Snap

App chụp/quay màn hình nhẹ: chụp toàn màn/vùng, ghi chú, blur, mũi tên/khung/Highlight,
tự mờ OCR thông tin nhạy cảm (chạy local), quay MP4, xuất GIF, Copy PNG/MP4/GIF.
Ảnh có ghi chú bước 1-2-3-4-5. Bản Mac có thêm dấu chìm VDH Snap (bật/tắt, độ mờ 25–30%, rộng 5–8% chiều rộng ảnh,
góc dưới phải, xuất PNG nền trong suốt).

Được phát triển bởi VINHDH - VNPT HCM

## Tải bản build
GitHub Actions tự build cả Windows và Mac, phát hành ở Release:
- Windows: `VDH-Snap-Windows.zip`
- Mac: `VDH-Snap-Mac.zip`

## Cấu trúc
- `windows/` — WinForms .NET Framework 4.8 (0.5-test)
- `mac/` — Swift/AppKit native, macOS 13+, universal arm64 + x86_64 (0.2-test), chỉnh sửa video timeline/blur/ghi chú/mũi tên
