#!/bin/sh
# 容器啟動流程（nginx + php-fpm + supervisor 映像）：
#   1. 依環境變數 TRUSTED_PROXIES 產生 nginx 的 real_ip 設定片段
#   2. 交給 supervisord 管理 nginx / php-fpm
#
# TRUSTED_PROXIES：空白分隔的 CIDR 清單（由 compose / .env 注入），例如
#   "172.64.0.0/10 172.23.0.0/16"
# 未設定時僅信任 127.0.0.1/32（安全預設）。
#
# nginx 設定檔無法直接引用環境變數，故於啟動時產生 /etc/nginx/conf.d/realip.conf。
set -e

REALIP_CONF=/etc/nginx/conf.d/realip.conf

: > "$REALIP_CONF"
for net in ${TRUSTED_PROXIES:-127.0.0.1/32}; do
    echo "set_real_ip_from ${net};" >> "$REALIP_CONF"
done

exec /usr/bin/supervisord -c /etc/supervisord.conf
