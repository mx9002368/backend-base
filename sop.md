# SOP：日誌從「寫入檔案」切換回「輸出到 console（stdout/stderr）」

## 目的

`base-image/` 下的兩套映像目前設定為**各服務寫自己的日誌檔**，`docker logs` 幾乎為空。
本 SOP 記錄如何反向操作，讓日誌重新輸出到容器 stdout/stderr，交由平台（Docker json-file / K8s / 日誌收集器）統一收集。

適用檔案：

- [base-image/nginx.conf](file:///c:/Users/Jie/Documents/backend-base/base-image/nginx.conf)
- [base-image/supervisord.conf](file:///c:/Users/Jie/Documents/backend-base/base-image/supervisord.conf)
- [base-image/Dockerfile.base](file:///c:/Users/Jie/Documents/backend-base/base-image/Dockerfile.base)
- [base-image/Caddyfile](file:///c:/Users/Jie/Documents/backend-base/base-image/Caddyfile)
- [base-image/Dockerfile.Caddy](file:///c:/Users/Jie/Documents/backend-base/base-image/Dockerfile.Caddy)

## 現況對照（檔案模式 → console 模式）

| 服務 | 檔案模式（現況） | console 模式（目標） |
|---|---|---|
| nginx access | `/var/log/nginx/access.log` | `/dev/stdout` |
| nginx error | `/var/log/nginx/error.log` | `/dev/stderr` |
| php-fpm error | `/var/log/php83/error.log` | `/proc/self/fd/2` |
| supervisor 自身 | `/var/log/supervisor/supervisord.log` | `/dev/null` |
| supervisor 轉發子行程 | `/var/log/supervisor/*.std{out,err}.log` | `/dev/stdout`、`/dev/stderr` |
| Caddy 執行日誌 | `/var/log/caddy/caddy.log` | `stdout` |
| Caddy access | `/var/log/caddy/access.log` | `stdout` |

---

## A. base-image（nginx + php-fpm + supervisor）

### A1. `nginx.conf`

改回三處：

```
# L4（全域）
error_log /dev/stderr warn;

# L49（http 區塊）
access_log /dev/stdout main;

# L54-55（server 區塊）
access_log /dev/stdout main;
error_log /dev/stderr;
```

> server 區塊的 `access_log` / `error_log` 是冗餘的（會自動繼承 http 層設定），可保留原樣或整組刪除；刪除時只留 http 層的兩行即可。
>
> 注意：`error_log /dev/stderr;` 未指定 level 時會用預設 `error`，比全域的 `warn` 更嚴格；若要沿用 warn 可寫成 `error_log /dev/stderr warn;`。

### A2. `supervisord.conf`

```
[supervisord]
nodaemon=true
logfile=/dev/null
logfile_maxbytes=0

[program:php-fpm]
...
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0

[program:nginx]
...
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0
```

> `*_maxbytes=0` 在 console 模式下是必要的（無檔案可輪替）；回到檔案模式時應移除以套用 supervisord 預設輪替（50MB × 10）。

### A3. `Dockerfile.base`

1. php-fpm error log 目標改回 stderr（L48）：

```dockerfile
    sed -i -E 's|^;?[[:space:]]*error_log[[:space:]]*=.*|error_log = /proc/self/fd/2|' /etc/php83/php-fpm.conf
```

2. 日誌目錄（L57-62）改回不需要預建檔案：

```dockerfile
# --- php-fpm log 目錄 ---
RUN mkdir -p /var/log/php83
```

> 此目錄僅為相容而保留，可整段刪除。
> `catch_workers_output = yes` 不用改：worker 的 stdout/stderr（`echo`、`var_dump`、PHP warning）會併入 fpm error log，console 模式下即為 stderr。

### A4. 重建與驗證

```powershell
cd c:\Users\Jie\Documents\backend-base\base-image
docker build -f Dockerfile.base -t backend-base:latest .
docker run --rm -p 8080:80 --name base-test backend-base:latest
# 另一視窗
docker logs -f base-test
curl http://localhost:8080/healthz      # 預期 204，且不產生 access log
curl http://localhost:8080/             # 預期 stdout 出現 main 格式 access log
```

驗證重點：

- `docker logs base-test` 有內容（access log 走 stdout、nginx/php-fpm 錯誤走 stderr）
- `/healthz` 不出現 access log
- 容器內 `/var/log/nginx/*.log`、`/var/log/php83/error.log` 不再成長

---

## B. Caddy 映像（Dockerfile.Caddy + Caddyfile）

### B1. `Caddyfile`

1. 移除全域 log 檔案輸出（L1-4），讓 Caddy 執行日誌回到 stderr：

```
{
	servers {
		trusted_proxies static {$TRUSTED_PROXIES:127.0.0.1/32}
	}

	frankenphp {
		num_threads 64
		max_requests 500
	}
}
```

> 也可保留區塊但改為 `output stdout`，效果等同。

2. 存取日誌（L22-26）：

```
	# 存取日誌（對應舊 nginx.conf 的 access_log /dev/stdout main）
	log {
		output stdout
		format console
	}
```

### B2. `Dockerfile.Caddy`

移除日誌目錄建立（L38-40）：

```dockerfile
COPY Caddyfile /etc/frankenphp/Caddyfile
```

### B3. 重建與驗證

```powershell
cd c:\Users\Jie\Documents\backend-base\base-image
docker build -f Dockerfile.Caddy -t backend-caddy:latest .
docker run --rm -p 8080:80 --name caddy-test backend-caddy:latest
docker logs -f caddy-test
curl http://localhost:8080/healthz
```

驗證重點：access log 與 Caddy/PHP 錯誤訊息都出現在 `docker logs`。

---

## 注意事項

- **檔案模式**：容器內檔案不隨映像更新保留，容器重建即遺失；且 nginx / php-fpm **無內建輪替**，長期運行會無限成長（Caddy 的 file output 有內建輪替，預設 100MiB × 10 份）。
- **console 模式**：`docker logs` 才有內容；若採 `--log-driver=none` 或不加收集器，日誌同樣不落地，建議在 runtime 層設定輪替：

```json
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "50m", "max-file": "5" }
}
```

- 若只想暫時讓某個服務改回 console，可只改該服務對應的段落（A1 僅動 nginx、A3 僅動 php-fpm），其餘維持檔案輸出。
- 修改 `nginx.conf` / `Caddyfile` / `supervisord.conf` 後必須重建映像，容器內檔案不會自動同步（若以 volume 掛載則重啟即可）。
