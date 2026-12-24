# Review — windows-caption-clock

## Thay đổi so với plan

| Dấu         | File / hành vi                       | Chi tiết                                                                                                                 |
| ----------- | ------------------------------------ | ------------------------------------------------------------------------------------------------------------------------ |
| 🟢 ADDED    | `src/timeline.rs`                    | Bù giờ theo đồng hồ chung                                                                                                |
| 🟡 MODIFIED | `capture.rs`, `pump.rs`, `wasapi.rs` | `SampleSink` nhận `Captured`; việc nhận ra 800 ms không có mẫu nằm ở `pump.rs` thay vì `wasapi.rs` để test được trên Mac |
| 🟡 MODIFIED | `pipeline.rs`, `session.rs`          | `close()` thay cho `flush` + `skip_ms`                                                                                   |

## AC

| AC            | Kiểm bằng                           | Kết quả                                         |
| ------------- | ----------------------------------- | ----------------------------------------------- |
| AC1, AC4, AC5 | `tests/echo.rs`, `tests/session.rs` | Đạt                                             |
| AC2           | `pump.rs`, `tests/echo.rs`          | Đạt trên mẫu; chưa thấy hành vi thật của WASAPI |
| AC3           | `timeline.rs`                       | Đạt                                             |

Bỏ phần bù giờ thì 3 test ở `tests/echo.rs` đỏ. Clippy qua với target `x86_64-pc-windows-msvc`.

## Chưa xong

- Chưa chạy trên máy Windows thật: cắm/rút tai nghe, và để máy im 30 giây rồi phát tiếng.
- `wasapi.rs::run` gửi `Closed` khi stream hỏng: mới kiểm bằng đọc code và biên dịch, chưa có test.
