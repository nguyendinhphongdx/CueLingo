# windows-caption-clock — Giờ caption đúng trên Windows

| Trạng thái           | Loại | Nhánh / PR                         | Ước lượng → thực tế |
| -------------------- | ---- | ---------------------------------- | ------------------- |
| Chờ thử trên Windows | bug  | `fix/windows-caption-clock` / _PR_ | _? → ?_             |

**Phạm vi:** trong: `startMs`/`endMs` của hai luồng trong sidecar Windows · ngoài: macOS (đã sửa ở [mic-echo-dedupe](../2026-12-21-mic-echo-dedupe/01-specs.md)), chính sách mở lại thiết bị, giao thức với app.

## 1. Vấn đề

Sidecar Windows tính giờ caption bằng cách đếm số mẫu đã nhận. Khoảng nào không nhận được mẫu thì không được đếm, nên mọi caption sau đó của luồng ấy hiện **sớm hơn thật**, cộng dồn tới hết cuộc họp. Câu của "người khác" và của "Tôi" vì vậy có thể xếp sai thứ tự trong biên bản và debrief.

| Khi nào                                               | Lệch bao nhiêu                                            | Độ chắc                                                                                                                                           |
| ----------------------------------------------------- | --------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| Cắm/rút tai nghe, thiết bị lỗi rồi mở lại             | Bằng thời gian mở lại: từ 0,3 giây, tối đa khoảng 44 giây | Chắc, đọc từ code                                                                                                                                 |
| Máy không phát tiếng gì (video dừng, chưa ai vào họp) | Bằng cả khoảng im đó                                      | Cần xác nhận trên máy Windows: `cpal` 0.18.2 không gọi callback khi WASAPI không đưa gói nào; tài liệu Microsoft không nói loopback làm gì lúc im |

Trường hợp thứ hai còn làm câu cuối trước khi dừng tiếng bị treo ở bản tạm, vì câu chỉ chốt khi nhận được đoạn im lặng.

- **Module chạm tới:** [audio-capture](../../04-modules/01-desktop/audio-capture.md)

## 2. Tiêu chí chấp nhận (EARS)

| #   | AC                                                                                                             | Test                                |
| --- | -------------------------------------------------------------------------------------------------------------- | ----------------------------------- |
| AC1 | WHEN thiết bị được mở lại giữa cuộc họp THE SYSTEM SHALL giữ câu sau đó đúng giờ (lệch ≤ 100 ms)               | `tests/echo.rs`, `timeline.rs`      |
| AC2 | WHEN một luồng ngừng đưa mẫu rồi đưa lại THE SYSTEM SHALL tính khoảng ngừng vào giờ, và chốt câu đang nói dở   | `pump.rs`, `tests/echo.rs`          |
| AC3 | WHEN mẫu đến trễ dưới 800 ms rồi dồn về một lúc THE SYSTEM SHALL không cắt câu và không tính khoảng đó hai lần | `timeline.rs`                       |
| AC4 | WHEN mic được tắt rồi bật THE SYSTEM SHALL tính khoảng tắt đúng một lần                                        | `tests/session.rs`, `tests/echo.rs` |
| AC5 | WHEN một luồng bắt đầu có tiếng muộn hơn luồng kia THE SYSTEM SHALL dùng chung một mốc 0 cho cả hai            | `tests/echo.rs`                     |

## 3. Câu hỏi mở

- [ ] Xác nhận hành vi lúc im tiếng trên máy Windows thật. Cách sửa đúng cả khi WASAPI có đưa gói im lặng.

## Decision log

| Ngày       | Pha    | Quyết định / lý do bị từ chối                                                                                                     |
| ---------- | ------ | --------------------------------------------------------------------------------------------------------------------------------- |
| 2026-12-24 | Spec   | Mở hồ sơ, tách từ `mic-echo-dedupe` theo yêu cầu của người dùng. Thêm trường hợp máy im tiếng vì cùng triệu chứng và cùng chỗ sửa |
| 2026-12-24 | Plan   | Người dùng duyệt SPEC và PLAN ("Duyệt, làm đi"), sửa cả hai trường hợp                                                            |
| 2026-12-24 | Làm    | Phần nhận ra "800 ms không có mẫu" đặt ở `pump.rs` thay vì `wasapi.rs`, để test được trên mọi nền tảng (AC2)                      |
| 2026-12-24 | Review | Review độc lập: APPROVE. Theo góp ý: mỗi lần bù cũng sửa phần lệch đã tích lại; AC3 ghi rõ giới hạn 800 ms                        |
| 2026-12-24 | Result | Người dùng đồng ý commit và mở PR; chưa thử trên máy Windows thật                                                                 |
