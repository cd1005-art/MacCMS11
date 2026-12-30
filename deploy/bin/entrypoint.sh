#!/bin/sh
# app 容器启动脚本（compose 的 app 服务，每次启动/升级都会执行）：
#   1. 初始化对象存储：建 bucket 并设置匿名只读策略（幂等）
#   2. 建表 / 执行待跑迁移（migrate:run，幂等）
#   3. 给已安装的内置插件补跑迁移（plugin:migrate）
#   4. 清理缓存并刷新配置版本（等价于官方 upgrade 流程）
#   5. 按 INSTALL_MODE 决定是否自动创建首位管理员：
#      - web（默认）：不创建，由站点 /install 页面引导创建（InstallGate 会把未安装的访问导向 /install）
#      - auto      ：使用 ADMIN_USER + ADMIN_PASSWORD 创建；ADMIN_PASSWORD 为空则自动生成并打印一次
#   6. 启动每分钟一次的资源采样循环，再 exec FrankenPHP（classic 模式，Caddy + PHP 同一进程）
set -eu

cd /srv/cmsai

echo "[startup] 初始化对象存储（bucket + 匿名只读策略）"
i=0
until php /usr/local/bin/s3-init.php; do
    i=$((i + 1))
    if [ "$i" -ge 5 ]; then
        echo "[startup] 对象存储初始化失败，退出等待容器重启重试"
        exit 1
    fi
    echo "[startup] 对象存储初始化第 $i 次失败，3 秒后重试"
    sleep 3
done

echo "[startup] migrate:run"
php think migrate:run

echo "[startup] plugin:migrate"
php think plugin:migrate || echo "[startup] plugin:migrate 跳过或执行失败（首次安装可忽略，见上方输出）"

echo "[startup] clear + config:cache-bump + cache:bump-shapes"
php think clear || echo "[startup] think clear 跳过或失败"
php think config:cache-bump || echo "[startup] config:cache-bump 跳过或失败"
php think cache:bump-shapes || echo "[startup] cache:bump-shapes 跳过或失败"

count=$(php <<'PHP'
<?php
$dsn = sprintf(
    'mysql:host=%s;port=%s;dbname=%s;charset=utf8mb4',
    getenv('DB_HOST') ?: 'mysql',
    getenv('DB_PORT') ?: '3306',
    getenv('DB_NAME') ?: 'cmsai'
);
$pdo = new PDO($dsn, getenv('DB_USER') ?: 'cmsai', getenv('DB_PASS') ?: '', [
    PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
]);
$prefix = getenv('DB_PREFIX') ?: '';
echo (int) $pdo->query('SELECT COUNT(*) FROM `' . $prefix . 'admin`')->fetchColumn();
PHP
)

if [ "$count" != "0" ]; then
    echo "[startup] 已有 $count 个管理员，跳过创建"
else
    mode="${INSTALL_MODE:-web}"
    if [ "$mode" = "auto" ]; then
        admin="${ADMIN_USER:-admin}"
        echo "[startup] INSTALL_MODE=auto，创建后台超级管理员：$admin"
        if [ -n "${ADMIN_PASSWORD:-}" ]; then
            if printf '%s\n' "$ADMIN_PASSWORD" | php think admin:create "$admin"; then
                echo "[startup] 管理员已创建（使用环境变量 ADMIN_PASSWORD）"
            else
                echo "[startup] 管理员创建失败：口令需 8-72 位且同时包含字母和数字；站点将退回网页安装方式，请访问 /install"
            fi
        else
            if php think admin:create "$admin" --generate; then
                echo "[startup] 管理员已创建，初始口令见上方「自动生成的口令」一行"
            else
                echo "[startup] 管理员创建失败；站点将退回网页安装方式，请访问 /install"
            fi
        fi
    else
        echo "[startup] INSTALL_MODE=web：请打开站点地址，按网页引导在 /install 页面完成管理员初始化"
    fi
fi

( while true; do php /srv/cmsai/think metric:sample-resources || true; sleep 60; done ) &

exec frankenphp run --config /etc/frankenphp/Caddyfile --adapter caddyfile
