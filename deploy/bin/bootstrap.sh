#!/bin/sh
# 一次性初始化任务（compose 的 bootstrap 服务）：
#   1. 建表 / 执行待跑迁移（migrate:run，幂等）
#   2. 给已安装的内置插件补跑迁移（plugin:migrate，失败不阻塞首次安装）
#   3. admin 表为空时创建首位超级管理员并打印随机口令（仅本次输出可见）
set -eu

cd /srv/cmsai

echo "[bootstrap] migrate:run"
php think migrate:run

echo "[bootstrap] plugin:migrate"
php think plugin:migrate || echo "[bootstrap] plugin:migrate 跳过或执行失败（首次安装可忽略，见上方输出）"

count=$(php <<'PHP'
<?php
$env = parse_ini_file('/srv/cmsai/.env', false, INI_SCANNER_RAW) ?: [];
$dsn = sprintf(
    'mysql:host=%s;port=%s;dbname=%s;charset=utf8mb4',
    $env['DB_HOST'] ?? 'mysql',
    $env['DB_PORT'] ?? '3306',
    $env['DB_NAME'] ?? 'cmsai'
);
$pdo = new PDO($dsn, $env['DB_USER'] ?? 'cmsai', $env['DB_PASS'] ?? '', [
    PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
]);
$prefix = $env['DB_PREFIX'] ?? '';
echo (int) $pdo->query('SELECT COUNT(*) FROM `' . $prefix . 'admin`')->fetchColumn();
PHP
)

if [ "$count" = "0" ]; then
    admin="${ADMIN_USER:-admin}"
    echo "[bootstrap] 创建后台超级管理员：$admin"
    php think admin:create "$admin" --generate
else
    echo "[bootstrap] 已有 $count 个管理员，跳过创建"
fi
