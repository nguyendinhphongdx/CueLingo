# Review — mic-echo-dedupe

## Thay đổi so với plan

| Dấu         | File / hành vi                                                             | Chi tiết (lý do nếu khác plan)                                      |
| ----------- | -------------------------------------------------------------------------- | ------------------------------------------------------------------- |
| 🟢 ADDED    | `macos-audio/Sources/LocalSTT/EchoGate.swift`, `windows-audio/src/echo.rs` | Bộ lọc tiếng vọng. FFT tự viết thay cho Accelerate/`rustfft`        |
| 🟢 ADDED    | `native/fixtures/echo.json`, `windows-audio/tests/echo.rs`                 | 16 mẫu kiểm chung; test hai luồng cùng chạy                         |
| 🟢 ADDED    | `AudioCapture/CoreAudioProperty.swift`, `SystemAudioTapStreamTests.swift`  | Dùng chung cho hai bộ thu; test tần số tai nghe                     |
| 🟡 MODIFIED | `SystemAudioTap.swift`                                                     | _Rủi ro:_ lấy tần số từ thiết bị gộp, tự mở lại khi đổi thiết bị ra |
| 🟡 MODIFIED | `MicCapture.swift`                                                         | _Rủi ro:_ tự mở lại khi đổi thiết bị vào; engine mới mỗi lần mở     |
| 🟡 MODIFIED | `Sidecar/main.swift`, `pipeline.rs`, `session.rs`                          | Đồng hồ chung, mic bỏ câu vọng trước nhận dạng                      |

**Docs đã cập nhật:** `04-modules/01-desktop/audio-capture.md`

## AC

| AC            | Kiểm bằng                              | Kết quả                                                                                                                |
| ------------- | -------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| AC1, AC5, AC6 | `tests/echo.rs`, bản ghi thật trên loa | Câu vọng không được phát ra khỏi sidecar                                                                               |
| AC2, AC3, AC7 | `tests/echo.rs`, `echo.json`           | Đạt                                                                                                                    |
| AC4           | `echo.json` (tín hiệu tổng hợp)        | Đạt trên mẫu; người dùng thử với AirPods, báo chạy tốt                                                                 |
| AC8           | `echo.json` ở cả hai bộ test           | Đạt                                                                                                                    |
| AC9           | Đo thời gian xét trên bản ghi thật     | Khoảng 10 ms cho mỗi giây tiếng (Rust release, tín hiệu tổng hợp); partial của mic chờ tới 1 giây khi bên kia đang nói |
| AC10, AC11    | Công cụ đo với AirPods Pro             | Đúng tốc độ; AirPods → MacBook → AirPods tự chạy lại. Mic đang tắt mà đổi thiết bị: chưa thử                           |

## Chưa xong

- Mic AirPods gần như im trong công cụ đo, chưa rõ nguyên nhân. Người dùng báo app chạy tốt sau khi thử cả bước đeo AirPods; không đo lại mức âm.
- Chưa thử với một cuộc gọi thật, và chưa thử đổi thiết bị khi mic đang tắt.
- Windows: WASAPI mở lại thiết bị thì giờ các caption sau vẫn bị sớm (có từ trước; AC10, AC11 chỉ cho macOS). Nên làm ở task riêng.
- Bản Windows chỉ build và test trên Mac, chưa chạy trên máy Windows.

## Chạy thật

2026-12-24, macOS, `tauri dev`: người dùng tự thử YouTube trên loa (im lặng, nói đè) và đeo AirPods giữa chừng, báo "Chạy tốt". Review độc lập lần 4: APPROVE.

## Lỗi tìm thấy khi review/test

| Lỗi                                                                                          | Tìm ở        | Sửa                                                           |
| -------------------------------------------------------------------------------------------- | ------------ | ------------------------------------------------------------- |
| 🔴 Từ ngắn nói đè lên tiếng loa bị mất                                                       | Review       | Xét thêm từng bước 50 ms; mẫu 200 và 400 ms trong `echo.json` |
| 🟡 Giọng mình vọng về từ phía kia bị coi là vọng loa                                         | Review       | Chỉ nhận mic sớm hơn loa tối đa 50 ms                         |
| 🟡 `EchoReference` chạy trước đồng hồ thì không tự chỉnh                                     | Review       | Neo lại khi lệch quá 50 ms; test dồn buffer                   |
| 🟡 `installTap` có thể làm sập sidecar khi định dạng đổi đúng lúc đó                         | Review       | Không truyền định dạng, đọc từ buffer                         |
| 🟡 Mở lại có thể lặp vô hạn; hỏng rồi thì không thử nữa; cảnh báo không tắt                  | Review       | `Reopener` + `ReopenerTests`; thông báo khôi phục             |
| 🟡 Giờ caption trôi sau mỗi lần mở lại                                                       | Review       | `CaptureTimeline` bù thời gian bộ thu đóng                    |
| 🟡 Gỡ listener không có tác dụng                                                             | Review       | Đăng ký một lần cho cả đời đối tượng                          |
| 🟡 Mic mở dù đã tắt lúc hộp thoại quyền đang hiện (có từ trước)                              | Review       | Kiểm `micMuted` trước khi mở                                  |
| 🟢 Tần số đổi đúng lúc gắn listener                                                          | Review       | Đọc lại một lần sau khi gắn                                   |
| 🔴 Máy khựng rồi buffer dồn về bị tính là mất tiếng: câu bị cắt, giờ trôi (do bản sửa lần 1) | Review lần 2 | Chỉ tính khi bộ thu báo đã đóng; `CaptureTimelineTests`       |
| 🟡 Đang chờ thử lại 8 s thì bỏ qua thiết bị vừa cắm                                          | Review lần 2 | Sự kiện mới kéo lần thử về 0,5 s; thêm test                   |
| 🟡 Cảnh báo mic còn nguyên dù tắt/bật mic đã chạy lại                                        | Review lần 2 | Phát `microphone: authorized` khi bật mic                     |
| 🔴 Mic tự chạy lại nhưng nút tắt mic trên overlay vẫn khoá                                   | Review lần 3 | `use-mic-muted.ts` nhận `microphone: authorized`; thêm test   |
| 🟡 Buffer mic đến muộn sau khi đóng làm mất phần bù giờ                                      | Review lần 3 | `Valve` chặn mọi buffer sau khi đóng; thêm test               |
| 🟢 Lần thử cũ làm chậm sự kiện mới sau khi tắt/bật mic                                       | Review lần 3 | `Reopener.reset()` huỷ lần thử cũ; thêm test                  |
