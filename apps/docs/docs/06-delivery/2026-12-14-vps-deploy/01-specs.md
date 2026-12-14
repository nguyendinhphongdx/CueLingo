# vps-deploy — Chạy API và worker trên VPS dùng chung

| Trạng thái | Loại  | Nhánh / PR        | Ước lượng → thực tế |
| ---------- | ----- | ----------------- | ------------------- |
| Plan       | chore | `feat/vps-deploy` | chưa ước lượng      |

**Phạm vi:** trong: API, worker, database, sao lưu, deploy tự động từ GitHub · ngoài: web (vẫn ở Cloudflare Pages), site, app desktop, runner hộp cát.

## 1. Vấn đề

API và worker đang chạy trên Mac cá nhân: máy ngủ hay tắt là dịch vụ ngừng, cập nhật phải làm tay, bản sao lưu nằm cùng máy. Chủ sản phẩm đã có VPS dùng chung (một Caddy, một Postgres cho nhiều app) đang chạy `ai-video-studio`.

- **Spec liên quan:** [ADR 0011](../../08-adr/0011-deployment-containers-sg.md), [Vận hành API sau Cloudflare Tunnel](../../04-modules/03-api/deploy-tunnel.md)
- **Module chạm tới:** API (triển khai)

## 2. Tiêu chí chấp nhận (EARS)

| #   | AC                                                                                                    | Kiểm                               |
| --- | ----------------------------------------------------------------------------------------------------- | ---------------------------------- |
| AC1 | WHEN gọi `https://<địa-chỉ-API>/healthz` THE SYSTEM SHALL trả `{"ok":true}` từ VPS, chứng chỉ hợp lệ  | `curl` từ ngoài                    |
| AC2 | WHEN `main` đổi mã API/worker và CI xanh THE SYSTEM SHALL build image trên GitHub và cập nhật VPS     | chạy workflow thật                 |
| AC3 | IF migration lỗi THEN THE SYSTEM SHALL dừng deploy và giữ bản đang chạy                               | chạy thử migration lỗi ở máy       |
| AC4 | THE SYSTEM SHALL không công bố cổng nào của CueLingo ra Internet; chỉ Caddy giữ 80/443                | `docker ps` trên VPS               |
| AC5 | THE SYSTEM SHALL dùng database và tài khoản riêng, không đọc được dữ liệu app khác                    | thử kết nối chéo                   |
| AC6 | THE SYSTEM SHALL sao lưu database của CueLingo hằng ngày và khôi phục thử được                        | chạy backup rồi restore vào DB tạm |
| AC7 | WHEN chuyển sang VPS THE SYSTEM SHALL giữ nguyên địa chỉ API, web và app desktop không phải build lại | đăng nhập từ web và app            |
| AC8 | (bỏ: bắt đầu với database trắng)                                                                      | —                                  |

## 3. Câu hỏi mở

- [x] Dữ liệu người thử trên Mac: không mang sang, bắt đầu trắng.
- [x] Địa chỉ API giữ `api-cuelingo.tutorial-aws.com`.
- [x] pgvector: dùng Postgres chung của VPS, thêm extension vào đó (xem plan).

## Decision log

| Ngày       | Pha  | Quyết định / lý do bị từ chối                      |
| ---------- | ---- | -------------------------------------------------- |
| 2026-12-14 | Spec | Mở hồ sơ                                           |
| 2026-12-14 | Spec | Duyệt; bắt đầu với database trắng, giữ địa chỉ API |
| 2026-12-14 | Plan | Bác phương án Postgres riêng; dùng Postgres chung  |
