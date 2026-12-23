# VDH Snap — Windows nhẹ

Bản **0.4-test**. WinForms .NET Framework 4.8 (có sẵn Windows 10/11), exe kèm icon VDH, không cần cài runtime.

## Tính năng
- Chụp toàn màn hình / vùng chọn (Ctrl+Option+1/2), chỉnh ảnh: bút, mũi tên, khung, bút Highlight, Blur che, ghi chú chữ; chỉnh độ dày bút/mũi tên/highlight, mức blur, cỡ chữ, màu; hoàn tác.
- Zoom theo chuột khi chỉnh ảnh (Ctrl+cuộn), kính lúp theo chuột.
- **OCR local** (Windows.Media.Ocr, không gửi ảnh lên mạng): đề xuất vùng họ tên/ngày sinh/địa chỉ (theo nhãn, cả OCR không dấu, giá trị ở dòng dưới, địa chỉ xuống dòng) và SĐT/CCCD/email/mã BN-hồ sơ/thẻ BHYT, bật/tắt từng vùng trước khi blur; copy/lưu khi còn đề xuất chưa áp dụng sẽ hỏi trước.
- Quay MP4 H.264 bằng Media Foundation có sẵn của Windows (không kèm ffmpeg), 15 FPS, tối đa rộng 1920; zoom theo chuột 2x mượt, Highlight con trỏ + vòng click, thanh dừng nổi (loại khỏi khung quay bằng display affinity).
- Xuất GIF từ đoạn quay (tối đa 30 giây, giữ 75 giây gần nhất), chọn FPS 5/10/15, rộng 480/640/854, hiện ước lượng dung lượng.
- Nút Copy rõ: **COPY ẢNH** (PNG vào clipboard), **COPY FILE MP4**, **COPY FILE GIF** (file vào clipboard để dán gửi). Lưu PNG/MP4.

## Build
```sh
dotnet build src/VDHSnap.csproj -c Release
```
Build chéo từ Linux bằng Microsoft.NETFramework.ReferenceAssemblies + Microsoft.Windows.SDK.Contracts (tham chiếu WinRT OCR). Chạy thật cần Windows 10/11.

## Thay đổi 0.4-test
- Mỗi ô blur (OCR và blur tay) là lớp bật/tắt: icon mắt ở góc phải trên ô, mắt gạch chéo = đang che, bấm để xem lại/che lại; Copy/Lưu xuất theo trạng thái đang che/hiện (còn ô mở mắt sẽ hỏi trước), kính lúp cũng tôn trọng trạng thái che, Hoàn tác gỡ được ô blur vừa thêm.
- OCR tự mờ thêm **Họ tên, Ngày sinh, Địa chỉ**: nhận diện theo nhãn (Họ tên/Họ và tên/Tên bệnh nhân, Ngày sinh/Năm sinh, Địa chỉ/Nơi ở/Thường trú), khớp cả khi OCR mất dấu tiếng Việt; chỉ đề xuất phần giá trị sau nhãn, cắt tại nhãn kế tiếp trên cùng dòng (form 2 cột), lấy giá trị ở dòng dưới khi nhãn đứng riêng, nối dòng địa chỉ bị xuống dòng và dòng địa chỉ không nhãn có từ khóa đường/phường/quận. Ngày khám không bị coi là ngày sinh. Vẫn hiện khung đỏ + danh sách tích/bỏ từng vùng trước khi blur, OCR local không gửi ảnh lên mạng.

## Thay đổi 0.3-test (rà soát độc lập trước khi test Windows thật)
- **Sửa lỗi nghiêm trọng quay MP4**: IMFSample kế thừa IMFAttributes (30 method) nhưng bản 0.2 gọi AddBuffer/SetSampleTime/SetSampleDuration sai slot vtable COM (12/6/8 thay vì 42/36/38) — quay sẽ crash/lỗi ngay khung đầu. Đã sửa đúng slot; constructor Mp4Writer lỗi cũng tự giải phóng writer/Media Foundation/COM.
- Chụp vùng chọn cắt từ ảnh đóng băng lúc chọn vùng (bản cũ chụp lại sau khi hiện cửa sổ chính, dính cửa sổ VDH Snap vào ảnh); overlay chọn vùng vẽ khóa kích thước, không lệch khi Windows scale 125/150%.
- Quay: giới hạn khung 1920x1080 cả hai chiều, vùng rất nhỏ nâng tối thiểu 64x64 cho encoder; timestamp theo thời gian thật (máy yếu quay chậm hơn 15 FPS không bị tua nhanh); thoát app khi đang quay chờ finalize MP4; tên file kèm mili-giây tránh ghi đè.
- GIF: quay dài hơn 75 giây chọn được đúng đoạn giữ lại (giây bắt đầu theo khung còn giữ); vùng cao/hẹp giới hạn chiều cao GIF 854; chặn bấm xuất GIF hai lần.
- OCR/blur: ảnh vùng nhỏ phóng 2x trước OCR; mẫu thẻ BHYT nhận mọi cách chèn khoảng trắng; đang quét OCR không cho copy/lưu; chọn "áp dụng blur" mà không vùng nào được tích thì hủy xuất thay vì xuất nguyên trạng.
- Lưu PNG/MP4, mở thư mục, bắt đầu quay đều bắt lỗi hiện thông báo thay vì crash; phím tắt trùng app khác có cảnh báo; undo giới hạn ~256 MB RAM; đóng màn hình chỉnh ảnh giải phóng undo.

## Kiểm tra đã làm
- Build Release 0.4: 0 warning, 0 error; exe 225.792 byte. Logic nhãn Họ tên/Ngày sinh/Địa chỉ test giả bằng bản sao regex/normalize: 4/4 PASS (có dấu, không dấu, nhãn đứng riêng dòng, ngày khám/tên thuốc không bị mờ).
- Test giả trên Linux: GIF encoder 640x360 nhiễu ngẫu nhiên + gradient + màu đặc, 20 khung, Pillow đọc lại đúng số khung/kích thước/thời lượng/màu (kể cả đường LZW đầy bảng mã); GIF 63x47 lẻ đọc đúng; NV12 đỏ/xanh lá/xanh dương/trắng/đen đúng BT.601 limited range; 7 mẫu regex OCR trích từ source khớp SĐT (+84 và 0), CCCD liền/nhóm, email, thẻ BHYT nhiều cách khoảng trắng, mã BN, và không khớp ngày/giá tiền mẫu.
- **Chưa test trên Windows thật**: chụp/quay MP4 thật/OCR/hotkey/clipboard/DPI đa màn hình cần nghiệm thu trên máy Windows. Test giả không thay nghiệm thu thật.

## Chưa có
- Âm thanh mic/loa, quay cửa sổ riêng, lịch sử file, chữ ký số (SmartScreen sẽ cảnh báo lần đầu).
