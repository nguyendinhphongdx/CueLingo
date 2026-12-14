# 0028 · Beta: API, worker và database trên VPS dùng chung

**Trạng thái:** Proposed · 2026-12-14 (chờ ghi nhà cung cấp và region)

## Bối cảnh

Stack beta chạy trên Mac cá nhân ([ADR 0011](0011-deployment-containers-sg.md)): máy ngủ là dịch vụ ngừng, cập nhật làm tay. Chủ sản phẩm đã có một VPS chạy nhiều app sau một Caddy và một Postgres (quản lý trong repo `ai-video-studio`, thư mục `vps/`).

## Quyết định

- API và worker chạy bằng `infra/compose.vps.yml` ở `/opt/cuelingo`, image build trên GitHub và lưu ở ghcr.io.
- Database là một database riêng trong Postgres 17 chung; pgvector được biên dịch thêm vào image Alpine của máy chủ.
- Caddy của máy chủ nhận HTTPS, thay Cloudflare Tunnel.
- Database bắt đầu trắng.

## Hệ quả

- Nhà cung cấp VPS giữ dữ liệu người dùng (tài khoản, transcript đã lưu, bản sao lưu). Tên nhà cung cấp và region phải ghi vào [trang vận hành](../04-modules/03-api/deploy-vps.md) trước khi mời người thử.
- Khoá deploy của CueLingo dùng được Docker, tức ngang quyền root trên máy đang chạy cả app khác.
- Một máy, một Postgres cho mọi app: nâng cấp hay sự cố ảnh hưởng tất cả.
- Vẫn là giải pháp beta; đích ở ADR 0011 (Postgres managed, Singapore) không đổi.
