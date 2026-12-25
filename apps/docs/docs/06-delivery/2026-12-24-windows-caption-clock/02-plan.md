# Plan — windows-caption-clock

## 1. Bối cảnh code

`pipeline.rs` đếm mẫu; chỉ `session.rs` gọi `skip_ms` khi tắt/bật mic. `wasapi.rs` mở lại thiết bị mà không báo cho pipeline. Mẫu để copy: `CaptureTimeline.swift` cùng test của nó.

## 2. Phương án

| #   | Phương án                                                                 | Ưu                                                                 | Nhược                                                            |
| --- | ------------------------------------------------------------------------- | ------------------------------------------------------------------ | ---------------------------------------------------------------- |
| A   | Bộ thu báo "đã ngừng", `CaptureTimeline` bù giờ ở mẫu kế tiếp (như macOS) | Hai bản cùng cách tính; buffer trễ không bị hiểu nhầm là mất tiếng | Đổi kiểu `SampleSink` trong crate                                |
| B   | Chèn mẫu im lặng vào khoảng trống                                         | Không đổi pipeline                                                 | Chạy VAD trên tiếng giả; phải đoán độ dài theo đồng hồ luồng thu |
| C   | Lấy giờ theo đồng hồ cho từng câu                                         | Ít code                                                            | Buffer trễ làm giờ nhảy; đã gặp lỗi này ở macOS                  |

**Chọn: A.**

| Tác động                         | Có?   | Chi tiết                                                             |
| -------------------------------- | ----- | -------------------------------------------------------------------- |
| DB, contract, AI, quyền riêng tư | Không | Giao thức sidecar giữ nguyên, chỉ giá trị `startMs`/`endMs` đúng hơn |

## 3. Các bước

| #   | Bước                                                                                                         | File                                                     |
| --- | ------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------- |
| 1   | `CaptureTimeline` bản Rust và test; mốc 0 là lúc cuộc họp bắt đầu, chung cho hai luồng                       | `timeline.rs`                                            |
| 2   | Pipeline dùng timeline, có `close()`; bỏ `skip_ms`                                                           | `pipeline.rs`, `session.rs`, `tests/echo.rs`             |
| 3   | WASAPI báo ngừng khi stream hỏng và khi 800 ms không có mẫu (dài hơn khoảng im dùng để chốt câu, 600–700 ms) | `capture.rs`, `pump.rs`, `wasapi.rs`, `tests/session.rs` |
| 4   | Cập nhật tài liệu                                                                                            | `audio-capture.md`                                       |

## 4. Rủi ro

| Rủi ro                                          | Giảm thiểu                                                                                                       |
| ----------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| Không có máy Windows để thử                     | Logic nằm ngoài phần `cfg(windows)` để test trên Mac; CI Windows biên dịch và chạy test; ghi rõ là chưa thử thật |
| Khoảng ngừng dưới 800 ms không được bù ngay     | Được sửa ở lần ngừng dài hơn kế tiếp; luồng không bao giờ ngừng (thường là mic) thì vẫn giữ phần lệch đó         |
| Thiết bị khựng từ 800 ms trở lên rồi dồn mẫu về | Câu bị cắt làm hai, phần đầu ngắn hơn 250–300 ms thì mất; giờ vẫn đúng                                           |
