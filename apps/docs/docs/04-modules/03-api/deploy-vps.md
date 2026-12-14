# Vận hành API trên VPS dùng chung

> Phần: [API](./README.md) · Code: `infra/compose.vps.yml`, `infra/.env.vps.example`, `.github/workflows/deploy-api.yml` · Hồ sơ: [vps-deploy](../../06-delivery/2026-12-14-vps-deploy/02-plan.md) · Quyết định: [ADR 0028](../../08-adr/0028-shared-vps.md)

Máy chủ chạy một Caddy (80/443) và một Postgres cho nhiều app; cấu hình chung nằm ở repo `ai-video-studio`, thư mục `vps/`. CueLingo chỉ có `api`, `workers` và `migrate`, không mở cổng nào.

**Nhà cung cấp VPS, region:** _chưa ghi — điền trước khi mời người thử._

## Dựng lần đầu

1. Sao lưu mọi database: `cd /opt/platform && bash scripts/backup-all.sh`.
2. Merge thay đổi của `ai-video-studio` (image Postgres có pgvector, site Caddy). Postgres khởi động lại, app đó gián đoạn ngắn: làm lúc không có render đang chạy. Site Caddy chỉ xin được chứng chỉ sau bước 6, nên merge sát lúc đổi DNS.
3. Tạo database, rồi bật pgvector bằng superuser:

   ```bash
   bash scripts/new-app-db.sh cuelingo
   docker compose -f data/docker-compose.yml exec postgres psql -U postgres -d cuelingo -c 'create extension vector'
   ```

4. Tạo `/opt/cuelingo/.env` theo `infra/.env.vps.example` (`chmod 600`), dùng dòng `DATABASE_URL` vừa in.
5. GitHub repo CueLingo: secrets `VPS_HOST`, `VPS_USER`, `VPS_SSH_KEY` (khoá chỉ dùng để deploy), `VPS_HOST_KEY` (bắt buộc, kết quả `ssh-keyscan -t ed25519 <host>`); variable `CUELINGO_VPS_DEPLOY=true`. Chạy workflow **Deploy API** một lần.
6. DNS: đổi bản ghi của API từ tunnel sang bản ghi `A` trỏ IP của VPS, **DNS only**.
7. Kiểm `https://<địa-chỉ-API>/healthz` trả `{"ok":true}`, đăng nhập từ web và app.
8. Tắt stack cũ trên Mac: `infra/tunnel/tunnel.sh down`.

PayOS: database trắng dùng lại khoá cũ thì làm mục [Dựng lại hoặc khôi phục DB](./deploy-tunnel.md#dựng-lại-hoặc-khôi-phục-db-với-cùng-khoá-payos), rồi đăng ký lại webhook.

## Hằng ngày

| Việc               | Cách làm                                                                                        |
| ------------------ | ----------------------------------------------------------------------------------------------- |
| Cập nhật           | Tự động sau khi CI xanh trên `main`; migration lỗi thì deploy dừng, bản cũ vẫn chạy             |
| Quay lại bản trước | Actions → Deploy API → `tag` = SHA cũ (không lùi migration)                                     |
| Đổi `.env`         | `cd /opt/cuelingo && docker compose -f compose.vps.yml up -d`                                   |
| Log                | `docker compose -f compose.vps.yml logs -f api workers`                                         |
| Sao lưu            | `scripts/backup-all.sh` của máy chủ (cron 03:00); bản sao nằm cùng ổ đĩa, chép ra ngoài định kỳ |
| Khôi phục          | Lệnh bên dưới (`--role` để bảng thuộc đúng tài khoản app)                                       |

```bash
docker compose -f /opt/platform/data/docker-compose.yml exec -T postgres pg_restore -U postgres -d cuelingo --clean --if-exists --no-owner --role=cuelingo < cuelingo.dump
```

`pg_restore` báo hai lỗi `must be owner of extension vector` và vẫn khôi phục đủ: extension thuộc superuser, không cần tạo lại.
