# mic-echo-dedupe — Một câu không hiện hai lần khi dùng loa ngoài

| Trạng thái        | Loại | Nhánh / PR                   | Ước lượng → thực tế |
| ----------------- | ---- | ---------------------------- | ------------------- |
| Xong (chưa mở PR) | bug  | `fix/mic-echo-dedupe` / _PR_ | _? → ?_             |

**Phạm vi:** trong: câu của luồng `mic` trùng với câu của luồng `system` do loa phát ra rồi mic thu lại (macOS và Windows, cùng hành vi); thu âm đúng khi thiết bị đổi, ví dụ tai nghe Bluetooth (macOS) · ngoài: tách từng người nói trong âm thanh hệ thống (diarization), khử tiếng vọng cho cuộc gọi hai chiều (người kia nghe lại giọng mình), ghi âm, đổi nhà cung cấp nhận dạng.

## 1. Vấn đề

CueLingo thu hai luồng riêng: `system` (âm thanh máy phát ra, gắn "người khác") và `mic` (gắn "Tôi"). Hai luồng được nhận dạng độc lập, không so với nhau. Khi người dùng không đeo tai nghe, loa phát tiếng người kia (hoặc video YouTube) và mic thu lại đúng tiếng đó.

| Ai                    | Hiện tại thấy gì                                                                                                                     |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| Người họp (loa ngoài) | Một câu của người kia hiện hai lần: một lần "người khác", một lần "Tôi" (nội dung gần giống, chữ có thể lệch vì tiếng qua không khí) |
| Người họp             | Câu "Tôi" giả đó cũng được dịch, đưa vào gợi ý của trợ lý và vào debrief như lời của chính mình                                      |
| Người dùng gói Free   | Phần mic giả vẫn trừ giờ nhận dạng đám mây (`cloud_stt_ms`) với ngôn ngữ nhận dạng đám mây                                           |

- **Spec liên quan:** [audio-capture](../../04-modules/01-desktop/audio-capture.md), [local-stt](../../04-modules/01-desktop/local-stt.md), [session-controller](../../04-modules/01-desktop/session-controller.md)
- **Module chạm tới:** các trang trên; phần tách câu và nhận dạng của sidecar Swift và Rust (cùng giao thức, vector kiểm chung `native/fixtures`)

Tái hiện (chưa chạy, suy ra từ code và tài liệu): tắt tai nghe, mở một video YouTube có người nói tiếng Anh, bấm Bắt đầu, để loa ở âm lượng vừa phải. Hiện tại: mỗi câu hiện ở cả hai nhãn. Mong đợi: một lần, nhãn "người khác". Nguyên nhân gốc: không có khử tiếng vọng ở mic và không có bước đối chiếu giữa hai luồng.

## 2. Tiêu chí chấp nhận (EARS)

"Tiếng vọng" ở đây là câu của luồng `mic` mà nội dung là tiếng loa phát ra, không phải giọng người dùng. "Trùng" cần định nghĩa đo được; ngưỡng cụ thể chốt ở pha Plan (xem câu hỏi mở 2).

| #    | AC                                                                                                                                                                                                       | Test                                                                  |
| ---- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| AC1  | WHEN loa phát một câu và mic thu lại câu đó, THE SYSTEM SHALL hiện đúng một dòng phụ đề cho câu, gắn "người khác"                                                                                        | bản ghi mẫu loa+mic cho `session-controller.test.ts`                  |
| AC2  | WHEN người dùng nói trong lúc luồng `system` đang có tiếng khác nội dung, THE SYSTEM SHALL giữ cả hai dòng                                                                                               | như trên, với hai câu khác nhau                                       |
| AC3  | WHEN người dùng nói đúng một câu giống lời người kia nhưng cách xa quá ngưỡng thời gian, THE SYSTEM SHALL giữ câu của người dùng                                                                         | như trên                                                              |
| AC4  | WHILE người dùng đeo tai nghe (mic không thu lại tiếng loa), THE SYSTEM SHALL không bỏ câu "Tôi" nào so với hành vi hiện nay                                                                             | bản ghi chỉ có mic, so từng câu                                       |
| AC5  | IF một câu `mic` bị coi là tiếng vọng THEN THE SYSTEM SHALL NOT dịch nó, đưa nó vào gợi ý trợ lý, debrief hay thuật ngữ, và THE SYSTEM SHALL NOT lưu nó vào phiên                                        | `session-controller.test.ts`, test trợ lý/debrief                     |
| AC6  | THE SYSTEM SHALL NOT thêm bất kỳ dữ liệu nào (âm thanh, văn bản) rời máy vì việc đối chiếu này; việc quyết định "tiếng vọng" chỉ dùng dữ liệu đã có ở máy                                                | test: không có lời gọi mạng mới                                       |
| AC7  | WHEN tắt mic giữa cuộc họp rồi bật lại, THE SYSTEM SHALL tiếp tục lọc tiếng vọng đúng, không để câu trùng lọt qua và không mất câu của người dùng                                                        | `session-controller.test.ts` kèm trạng thái mic tắt/bật               |
| AC8  | THE SYSTEM SHALL cho cùng kết quả trên macOS và Windows với cùng bản ghi mẫu                                                                                                                             | vector kiểm chung `native/fixtures` hoặc test TS chung                |
| AC9  | Độ trễ hiện câu "Tôi" thật (không phải tiếng vọng) không tăng quá giá trị chốt ở Plan so với hiện nay                                                                                                    | test thời gian trong `session-controller.test.ts`                     |
| AC10 | WHEN tần số của thiết bị âm thanh đổi hoặc người dùng đổi sang/khỏi tai nghe giữa cuộc họp (macOS), THE SYSTEM SHALL tiếp tục thu luồng `system` đúng tốc độ và đủ thời lượng, không cần bấm Bắt đầu lại | `cuelingo-audio-spike` với tai nghe Bluetooth: 16 giây ghi ra 16 giây |
| AC11 | WHEN thiết bị mic mặc định hoặc định dạng của nó đổi khi mic đang bật (macOS), THE SYSTEM SHALL thu tiếp từ thiết bị mới; mic đang tắt thì SHALL NOT tự bật lại                                          | như trên, cắm/rút tai nghe                                            |

## 3. Câu hỏi mở

Mỗi câu có đề xuất; đồng ý cổng SPEC không kèm ý khác nghĩa là chọn đề xuất.

- [ ] **1. Cách phát hiện:** đề xuất để Plan trình ≥ 2 phương án và chọn: (a) khử tiếng vọng bằng phần cứng/hệ điều hành ở mic (macOS voice processing của `AVAudioEngine`, Windows tương đương), (b) đối chiếu nội dung và thời gian giữa hai luồng ở phía app, (c) kết hợp. Spec chỉ cam kết kết quả, chưa chọn cách.
- [ ] **2. Ngưỡng "trùng":** đề xuất độ lệch thời gian tối đa và độ giống chữ tối thiểu chốt ở Plan, sau khi đo bằng bản ghi thật (loa laptop, loa ngoài, tai nghe).
- [ ] **3. Câu bị coi là vọng nhưng thật ra người dùng nói cùng lúc:** đề xuất ưu tiên giữ câu người dùng khi có nghi ngờ (thà thừa một dòng hơn mất lời mình), nên AC2 và AC3 thắng AC1 ở vùng lưng chừng.
- [ ] **4. Hạn mức đám mây:** phần mic bị loại sau khi đã gửi nhận dạng vẫn bị trừ `cloud_stt_ms`. Đề xuất chấp nhận ở bản đầu (hoàn hạn mức là việc riêng, xem `2026-11-26-ai-provider-failures`); phương án khác: chặn trước khi gửi (cần khử vọng ở mức tín hiệu, tức hướng (a)).
- [ ] **5. Phạm vi nền tảng:** đề xuất cả macOS và Windows cùng một task, theo ADR 0020 (hai bản cùng giao thức). Phương án khác: macOS trước, Windows sau.
- [ ] **6. Có công tắc không:** đề xuất không thêm cài đặt; hành vi tự động. Phương án khác: một tuỳ chọn "Tôi đeo tai nghe" để tắt lọc.
- [ ] **7. Nhánh:** `fix/mic-echo-dedupe` đã tạo từ `main`; thư mục `2026-11-26-ai-provider-failures` chưa commit là của task khác, mình không đụng.

## Decision log

| Ngày       | Pha    | Quyết định / lý do bị từ chối                                                                                                                                                                                                                                                            |
| ---------- | ------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 2026-12-21 | Spec   | Mở hồ sơ                                                                                                                                                                                                                                                                                 |
| 2026-12-21 | Spec   | Người dùng duyệt spec, chưa nêu ý khác về 7 câu hỏi mở: chọn đề xuất                                                                                                                                                                                                                     |
| 2026-12-21 | Plan   | Trình plan: chọn C (cổng tiếng vọng mức câu), bước 1 là đo thử làm cổng quyết định                                                                                                                                                                                                       |
| 2026-12-21 | Plan   | Người dùng duyệt plan (phương án C), bắt đầu bước 1: đo thử                                                                                                                                                                                                                              |
| 2026-12-21 | Plan   | Bước 1 (đo 1 bản ghi, loa MacBook): so đường bao và so phổ KHÔNG tách được tiếng vọng; GCC-PHAT trên dạng sóng tách rất rõ (454× so với ≤16×). Đổi thuật toán C sang GCC-PHAT, cần trình lại cổng PLAN; chưa đo nói chồng và tai nghe                                                    |
| 2026-12-24 | Plan   | Người dùng đồng ý đổi sang so dạng sóng                                                                                                                                                                                                                                                  |
| 2026-12-24 | Plan   | Bước 1, cảnh nói chồng trên loa: GCC-PHAT một mình không đủ; thêm bước đo phần mic mà vọng không giải thích được (chỉ vọng 3–9%, nói chồng 66–83%). Vẫn là phương án C                                                                                                                   |
| 2026-12-24 | Plan   | Bước 1, cảnh tai nghe: luồng `system` bị nhanh gấp 3 và mic gần như im, nên chưa đo được AC4. Phát hiện lỗi thu âm có sẵn với tai nghe, chờ người dùng quyết phạm vi                                                                                                                     |
| 2026-12-24 | Spec   | Người dùng quyết sửa lỗi thu âm khi đeo tai nghe trước, ngay trong hồ sơ này: thêm AC10, AC11 (macOS). Windows chưa thử với tai nghe Bluetooth, chưa biết có lỗi tương tự không                                                                                                          |
| 2026-12-24 | Làm    | Xác nhận nguyên nhân trên AirPods Pro: thiết bị tụt 48 → 16 kHz khi mic mở, tap vẫn khai 48 kHz. Sửa: lấy tần số từ thiết bị gộp, tự mở lại khi thiết bị mặc định đổi                                                                                                                    |
| 2026-12-24 | Làm    | Đo lại sau khi sửa: 24 giây ghi ra 24,2 giây, đường bao khớp bản ghi trên loa 0,98. AirPods → loa/mic MacBook → AirPods giữa chừng: cả hai luồng tự chạy lại, hụt khoảng 1 giây mỗi lần. Đóng nắp hộp mà macOS vẫn giữ kết nối thì không có gì để chuyển                                 |
| 2026-12-24 | Làm    | **Còn mở:** mic AirPods gần như im (rms ≤ 0,001) kể cả khi không mở tap, âm lượng vào 100%, không bị tắt tiếng. Chưa biết do AirPods/macOS hay do `MicCapture`; cần so với thước đo của macOS                                                                                            |
| 2026-12-24 | Làm    | Bước 2–5 xong. Không dùng `rustfft`/Accelerate: FFT viết tay ~40 dòng ở cả hai bản để cho cùng kết quả và không thêm phụ thuộc. Chạy trên bản ghi thật: đoạn chỉ vọng bị loại hết (cả partial), đoạn nói đè được giữ                                                                     |
| 2026-12-24 | Làm    | AC2, AC3, AC7 kiểm ở `windows-audio/tests/echo.rs` thay vì `session-controller.test.ts`: bộ lọc nằm trong sidecar nên controller không đổi và test ở đó không chứng minh được gì                                                                                                         |
| 2026-12-24 | Review | Review độc lập: REQUEST_CHANGES, 1 lỗi 🔴 (từ ngắn nói đè bị mất vì chỉ xét năng lượng cả giây) và 8 lỗi 🟡. Thêm xét từng 50 ms. Đo trên bản ghi vọng thật (script thử): 0/56 đoạn vọng bị nhận nhầm; chèn giọng thật thì giữ 27/30 từ 200 ms khi to gấp 2 vọng, 20/30 khi to bằng vọng |
| 2026-12-24 | Review | Bản ghi thử nằm trong thư mục tạm đã mất trước khi chạy lại code cuối trên chúng; bản cuối mới kiểm bằng tín hiệu tổng hợp                                                                                                                                                               |
| 2026-12-24 | Result | Người dùng thử bản dev trên macOS theo ba bước (YouTube trên loa khi im lặng, nói đè, đeo AirPods giữa chừng) và báo "Chạy tốt": qua cổng RESULT                                                                                                                                         |
