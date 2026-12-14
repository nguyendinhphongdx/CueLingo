# Plan — vps-deploy

## 1. Bối cảnh code

- `services/api/Dockerfile`, `services/workers/Dockerfile` đã build được trong CI; không cần sửa.
- `infra/compose.tunnel.yml` có sẵn migrate, api, workers, backup: chép cấu trúc, bỏ `cloudflared`.
- Migration đầu tiên cần extension `vector`.
- Máy chủ (repo `ai-video-studio`, thư mục `vps/`): Caddy chung ở mạng `edge`, Postgres 17 alpine chung ở mạng `db`, mỗi app ở `/opt/<app>`, image build trên GitHub và đẩy lên ghcr.io.

## 2. Phương án (database)

| #   | Phương án                                                                                              | Ưu                                                    | Nhược                                                                 |
| --- | ------------------------------------------------------------------------------------------------------ | ----------------------------------------------------- | --------------------------------------------------------------------- |
| A   | Postgres pgvector riêng cho CueLingo                                                                   | Không đụng app đang chạy                              | Trái quy tắc "một Postgres"; tốn thêm RAM; tự sao lưu                 |
| B1  | Postgres chung, đổi image sang `pgvector/pgvector:pg17` (Debian)                                       | Image có sẵn                                          | Đổi nền Alpine → Debian đổi collation: phải dump/restore mọi database |
| B2  | Postgres chung, image tự build: `postgres:17-alpine` + pgvector biên dịch từ mã nguồn (ghim phiên bản) | Giữ nguyên volume dữ liệu, chỉ khởi động lại Postgres | Máy chủ tự build một image; nâng Postgres phải build lại              |

**Chọn: B2** — chủ sản phẩm chọn dùng Postgres chung (2026-12-14); B2 không phải chuyển dữ liệu của `ai-video-studio`. Nếu thử ở máy không đạt thì quay lại trình B1.

| Tác động                            | Có?   | Chi tiết                                               |
| ----------------------------------- | ----- | ------------------------------------------------------ |
| DB migration                        | Không | Chạy các migration hiện có trên database trắng         |
| Contract                            | Không |                                                        |
| Event / Learner Model               | Không |                                                        |
| Prompt / model AI                   | Không |                                                        |
| Quyền riêng tư / dữ liệu người dùng | Có    | Dữ liệu chuyển sang máy của nhà cung cấp VPS → ADR mới |

## 3. Các bước

| #   | Bước                                                                                                                                                         | File                                                 |
| --- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------- |
| 1   | **Repo ai-video-studio:** thêm pgvector vào Postgres chung; thử ở máy trên một volume tạo bằng image cũ (dữ liệu còn nguyên, `CREATE EXTENSION vector` chạy) | `vps/data/Dockerfile`, `vps/data/docker-compose.yml` |
| 2   | **Repo ai-video-studio:** site Caddy cho API                                                                                                                 | `vps/edge/sites.d/cuelingo.caddy`                    |
| 3   | ADR: API, worker, database chạy trên VPS dùng chung                                                                                                          | `apps/docs/docs/08-adr/`                             |
| 4   | Compose cho VPS: migrate, api (mạng `edge` + `db`, alias `cuelingo-api`), workers; giới hạn RAM/CPU và log; mẫu env có `DATABASE_URL`                        | `infra/compose.vps.yml`, `infra/.env.vps.example`    |
| 5   | Workflow: sau khi CI xanh trên `main`, build và đẩy 2 image, gửi compose + migrations, chạy `migrate` trước rồi mới `up`, chờ `/healthz`                     | `.github/workflows/deploy-api.yml`                   |
| 6   | Kiểm API lấy đúng IP khách khi đứng sau Caddy; sửa nếu cần (kèm test)                                                                                        | `services/api`                                       |
| 7   | Trang vận hành VPS; cập nhật trang tunnel và ADR 0011                                                                                                        | `apps/docs/docs/04-modules/03-api/`                  |

**Trên VPS (mỗi việc mình hỏi trước, hoặc bạn tự làm):**

1. Sao lưu mọi database bằng `vps/scripts/backup-all.sh`.
2. Merge thay đổi của `ai-video-studio`: Postgres build lại và khởi động lại, app đó gián đoạn ngắn. Kiểm `deploy-vps.yml` có build image không, thiếu thì thêm `--build`.
3. `bash scripts/new-app-db.sh cuelingo`, rồi superuser chạy `CREATE EXTENSION vector` trong database `cuelingo` (tài khoản app không tạo được; migration `IF NOT EXISTS` sẽ bỏ qua).
4. Kiểm cron chạy `backup-all.sh` hằng ngày.

**Việc của bạn:** điền `/opt/cuelingo/.env`; thêm secrets `VPS_HOST`, `VPS_USER`, `VPS_SSH_KEY` cho repo CueLingo (khoá deploy riêng); đổi DNS của API từ tunnel sang IP VPS. Xong mới tắt stack tunnel trên Mac.

## 4. Rủi ro

| Rủi ro                                                               | Giảm thiểu                                                    |
| -------------------------------------------------------------------- | ------------------------------------------------------------- |
| Postgres chung không lên sau khi đổi image → `ai-video-studio` ngừng | Sao lưu trước; thử ở máy; quay lại bằng cách trả `image:` cũ  |
| VPS chạy Postgres 17, CI và máy dev chạy 16                          | Chạy migration và `test:int` trên 17 một lần trước khi deploy |
| VPS hết RAM khi đang render video                                    | `mem_limit` từng dịch vụ; xem `free -h`, `docker stats` trước |
| Database trắng nhưng PayOS đã từng tạo đơn → trùng `orderCode`       | `setval` sequence theo trang tunnel; đăng ký lại webhook      |
| Sao lưu cùng ổ đĩa với database                                      | Ghi trong trang vận hành; chép ra ngoài là việc làm sau       |
