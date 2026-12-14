# Review — vps-deploy

## Đã chạy thật (máy Mac, 2026-12-14)

| Kiểm                                                                                             | Kết quả                                     |
| ------------------------------------------------------------------------------------------------ | ------------------------------------------- |
| Volume tạo bằng `postgres:17-alpine`, mở bằng image có pgvector                                  | Dữ liệu còn nguyên, `vector` 0.8.1          |
| Mọi migration trên Postgres 17 bằng tài khoản app                                                | Đạt                                         |
| Stack `compose.vps.yml`: `/healthz` qua mạng `edge`, workers đăng ký job, không cổng nào công bố | Đạt (AC4)                                   |
| Migration lỗi khi stack đang chạy                                                                | `migrate` thoát mã 2, API vẫn healthy (AC3) |
| `pg_dump` rồi `pg_restore` với `--role`                                                          | Bảng thuộc tài khoản app (AC6, phần máy)    |

**Lỗi tìm được và đã sửa:** thư mục cache TTS thuộc root nên API không ghi được (cả stack tunnel cũ cũng bị).

## Thay đổi so với plan

- Deploy bỏ qua khi commit không đổi phần máy chủ chạy; `VPS_HOST_KEY` bắt buộc.
- ADR 0028 để Proposed đến khi có nhà cung cấp và region.

## Chưa kiểm

- `test:int` trên Postgres 17 (Node ở máy là 22.14, cần 22.19).
- Workflow deploy chưa chạy lần nào; AC1, AC2, AC5, AC7 chỉ kiểm được trên VPS.
- Streaming/WebSocket qua Caddy.

## Thứ tự đọc

`infra/compose.vps.yml` → `.github/workflows/deploy-api.yml` → `deploy-vps.md` → thay đổi ở repo `ai-video-studio`.
