# Audio capture

> Phần: [Desktop app](./README.md) · Code: `apps/desktop/native/macos-audio/Sources/AudioCapture/`

Thu audio hệ thống (người khác) và mic (người dùng) thành hai luồng tách biệt, kèm VAD local.

## Trách nhiệm

- Thu audio hệ thống bằng Core Audio Process Tap (macOS 14.4+), dự phòng ScreenCaptureKit (macOS 13+)
- Thu mic bằng AVAudioEngine
- Chuẩn hoá về PCM 16 kHz mono float32, frame 20 ms, gắn timestamp đơn điệu
- VAD bằng Silero VAD (ONNX) để cắt đoạn có tiếng nói, giảm dữ liệu gửi đi
- Loại trừ audio do chính app phát ra (TTS)
- Báo trạng thái quyền (Screen & System Audio Recording, Microphone)

## Phạm vi MVP

- US-01, US-03 (F1, F2)
- Không làm virtual mic (Đợt 4 cùng voice mode, dùng libASPL)

## Interface

- `start(sources: [.system, .mic])` / `stop()`
- Callback `onFrame(stream, pcm, tsMs)` và `onSpeech(stream, .start|.end, tsMs)`
- `permissionStatus() -> {system, mic}`
- **Đổi thiết bị giữa cuộc họp (macOS):** mở mic của tai nghe Bluetooth làm tai nghe tụt từ 48 kHz xuống 16 kHz, nhưng Process Tap vẫn khai 48 kHz (đo trên AirPods Pro). Vì vậy `SystemAudioTap` lấy tần số từ thiết bị gộp và theo dõi nó; đọc `kAudioTapPropertyFormat` thôi thì âm thanh bị nhanh gấp 3. Đổi thiết bị ra hoặc vào mặc định thì luồng tương ứng tự mở lại (`Reopener`); mic đang tắt không tự bật. Mở lại liên tiếp thì giãn dần tới 8 s, vì mở mic Bluetooth tự nó cũng làm thiết bị đổi. Hỏng 6 lần thì báo `system audio:` / `microphone:` một lần rồi vẫn thử mỗi 8 s; chạy lại được thì phát `status ready "system audio: recording"` hoặc `"microphone: authorized"` để app bỏ cảnh báo. Khoảng không thu được (thường khoảng 1 s) được cộng vào thời gian của câu sau (`CaptureTimeline`); chỉ cộng khi bộ thu báo đã đóng, vì buffer đến trễ không phải là tiếng bị mất. Windows tính cùng cách, xem `timeline.rs` ở bảng dưới.
- **Quyền micro:** sidecar có `--permissions` (đọc), `--request-microphone` (hiện hộp thoại lần đầu rồi in kết quả). Khi họp, trước khi mở `AVAudioEngine` sidecar đọc quyền: `authorized` thì thu; `denied` thì phát `status error "microphone: not authorized (denied)"`; `notDetermined` thì phát `…(undetermined)` rồi xin quyền tại chỗ, được cấp thì phát `status ready "microphone: authorized"` và thu. Ba chuỗi này cố định (app so khớp, xem `micPermissionOf`). Âm thanh hệ thống không phụ thuộc micro.
- **Quyền âm thanh hệ thống:** không có API đọc, nên `--check-system-audio` bật tap, phát `Ping.aiff` mỗi 2 s tối đa 12 s (đủ để người dùng bấm Cho phép lần đầu) và trả `granted` ngay khi nghe được, hết giờ thì `silent`.
- **Entitlements:** hardened runtime cần `com.apple.security.device.audio-input`, nếu thiếu macOS từ chối micro mà không hỏi (ADR [0026](../../08-adr/0026-macos-fixed-signing-certificate.md))
- Được gọi từ `tauri-core` qua FFI (swift-rs) hoặc Tauri plugin

## Lọc tiếng vọng (loa ngoài)

Dùng loa ngoài thì mic thu lại tiếng người kia. Sidecar bỏ câu `mic` nào chỉ là tiếng loa, **trước khi** nhận dạng hoặc gửi đám mây, nên câu đó không được dịch, không vào trợ lý hay debrief, không trừ hạn mức. Giao thức không đổi.

| Phần            | Code                                              | Việc                                                                                                                                                                                                                                                                                                    |
| --------------- | ------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `EchoReference` | `Sources/LocalSTT/EchoGate.swift` · `src/echo.rs` | Giữ 30 giây âm thanh hệ thống gần nhất, chỉ trong bộ nhớ, đặt trên **đồng hồ chung** của hai luồng (hai luồng bắt đầu lệch nhau 0,2 giây trở lên nên không so được bằng `startMs`)                                                                                                                      |
| `EchoGate`      | cùng file                                         | Xét từng giây của câu mic: tìm độ trễ (GCC-PHAT, mic trễ hơn loa tối đa 500 ms, sớm hơn tối đa 50 ms), ước lượng đường loa → mic, đo phần năng lượng mic mà loa không giải thích được. Trên 30% ở bất kỳ giây nào, hoặc hai bước 50 ms liền nhau còn lại trên một nửa, thì **cả câu** là của người dùng |

- **Nghi ngờ thì giữ.** Người dùng nói đè lên tiếng loa thì câu được giữ, có thể kèm vài chữ của người kia. **Giới hạn:** từ rất ngắn mà không to hơn tiếng vọng vẫn có thể mất (số đo trong hồ sơ `2026-12-21-mic-echo-dedupe`).
- **Giọng mình vọng về** từ máy người kia hoặc từ chế độ nghe lại mic đến **sau** mic nên không bị coi là vọng của loa; chế độ nghe lại trễ dưới 50 ms thì không phân biệt được.
- **Bản tạm (`partial`) của mic** chờ đủ 1 giây tiếng mới hiện khi bên kia đang phát; bên kia im lặng thì hiện ngay. Câu chốt không chậm thêm (khoảng 10 ms cho mỗi giây tiếng ở bản Rust release).
- **Ngưỡng** đo trên một máy MacBook, một giọng: chỉ vọng 3–9%, nói đè 66–83%. Loa rè hoặc phòng vang có thể làm lọt câu vọng.
- Thanh mức âm của mic vẫn nhảy theo tiếng loa.

## Bản Windows (`native/windows-audio`)

Cùng giao thức và cùng hợp đồng 16 kHz mono Int16 với bản macOS ([ADR 0020](../../08-adr/0020-windows-capture-stt.md)); lõi Tauri và TypeScript không biết đang nói chuyện với bản nào. Phần thu âm viết bằng Rust, đứng sau trait `Capture` (`src/capture.rs`):

| Phần                                                                            | Trạng thái                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| ------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Capture` (`start(sink)`, `stop()`, `available()`)                              | Có. `sink` nhận `Captured`: từng khối 16 kHz mono Int16 từ luồng thu âm, hoặc `Closed` khi ngừng thu; **không được cấp phát, chặn I/O hay log mỗi khối**: bản thật chép vào vòng đệm cấp sẵn, luồng khác lo tách câu và nhận dạng                                                                                                                                                                                                                                                                                                                                                                          |
| Bản thật: loopback hệ thống + micro bằng WASAPI (`src/wasapi.rs`, crate `cpal`) | Có (chỉ `cfg(windows)`). Loopback là input stream dựng trên thiết bị **output** mặc định, micro là thiết bị input mặc định; mỗi luồng một thread vì `Stream` của cpal không `Send`. Callback âm thanh chỉ chép vào hàng đợi cấp sẵn, thread đó mỗi 20 ms lấy ra, resample rồi gọi `sink`. Lỗi mang tiền tố `system audio:` hoặc `microphone:`; micro bị chặn trong Windows (`ConsentStore`) thì `start` báo ngay mà luồng kia vẫn chạy. `--check-system-audio` trả `granted` nếu mở được loopback (Windows không có quyền "ghi âm hệ thống"). **Chưa thử** cuộc họp 10 phút, cắm/rút tai nghe và Bluetooth |
| Mở lại (`src/reopen.rs`)                                                        | Có. Stream lỗi nặng hoặc thiết bị mặc định đổi thì mở lại: chờ 0,3 s, gấp đôi mỗi lần, trần 5 s, bỏ cuộc sau 12 lần (khoảng 44 s) và báo lỗi. `Xrun`, `DeviceChanged`, `RealtimeDenied` của cpal **không** làm hỏng stream nên không mở lại. Loopback không phát gói nào khi hệ thống im lặng, nên "không có dữ liệu" không phải lỗi                                                                                                                                                                                                                                                                       |
| Giờ caption (`src/timeline.rs`)                                                 | Có. Bộ thu báo `Captured::Closed` khi thiết bị hỏng hoặc khi 800 ms không có mẫu (WASAPI có thể không đưa gói nào lúc máy im tiếng); câu đang nói được chốt và khoảng ngừng được cộng vào giờ của câu sau. Hai luồng cùng tính từ lúc cuộc họp bắt đầu. Khoảng ngừng ngắn hơn chỉ được bù ở lần ngừng dài kế tiếp. **Chưa thử** trên máy Windows thật                                                                                                                                                                                                                                                      |
| `Pump` (`src/pump.rs`)                                                          | Có. Đẩy f32 xen kẽ qua `Resampler` rồi tới `sink`; tách khỏi WASAPI để test trên mọi nền tảng                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| `Resampler` (`src/resample.rs`)                                                 | Có. Rate bất kỳ, 1..n kênh xen kẽ → 16 kHz mono Int16; lọc sinc cửa sổ Hann (có low-pass trước khi giảm tần số) nên 48 kHz không bị răng cưa; cho ra cùng kết quả với mọi cỡ khối; không cấp phát khi `out` đủ chỗ. Thay `AVAudioConverter` của bản Swift                                                                                                                                                                                                                                                                                                                                                  |
| `Segmenter`, `LevelMeter`, `UtterancePCM`                                       | Có, port 1-1 từ `UtteranceSegmenter`, `LevelMeter`, `UtterancePCM` (Swift); mỗi luồng một `Pipeline`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |

Chạy được và kiểm được trên Mac (không cần Windows): `cargo test` trong `native/windows-audio`, và `cuelingo-audio --file a.wav` (WAV 16-bit PCM, rate và số kênh bất kỳ; lặp `--file` để chạy nhiều file trong một phiên).

## Vector kiểm chung Swift và Rust

Hai bản cài đặt, một hành vi: `apps/desktop/native/fixtures/{segmenter,level,pcm,vocabulary,echo}.json` do **cả hai** bộ test đọc (`SharedFixturesTests.swift` cho `swift test`, `tests/fixtures.rs` cho `cargo test`). Đổi hành vi tách câu, đo mức, đóng gói PCM hay sửa thuật ngữ ở một bên mà không đổi bên kia thì một trong hai bộ test đỏ. Muốn đổi hành vi: sửa vector trước, rồi sửa cả hai bên.

## Phụ thuộc

- [AudioCap](https://github.com/insidegui/AudioCap) (mẫu, BSD-2)
- [Silero VAD](https://github.com/snakers4/silero-vad) (MIT)

## Dữ liệu & sự kiện

- Không ghi audio ra đĩa trừ khi người dùng bật lưu audio

## Câu hỏi mở

- Hỗ trợ tối thiểu macOS 13 hay 14.4? (ảnh hưởng lựa chọn Process Tap)
