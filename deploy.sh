#!/usr/bin/env bash
# MacCMS 11 Docker Compose 维护脚本（可选，二次开发版）。
#
# 安装本身只需要 Docker Compose：
#   cp .env.example .env && docker compose up -d --build
# 本脚本只是把常用操作包一层，方便在服务器上执行 init / upgrade / backup / logs：
#   ./deploy.sh init       首次安装：准备 .env → 构建并启动 → 等待就绪（之后打开站点按 /install 引导创建管理员）
#   ./deploy.sh up         启动（不重新构建镜像）：docker compose up -d
#   ./deploy.sh upgrade    升级：备份数据库 → 重新构建镜像并启动（bootstrap 自动迁移）→ 健康检查
#   ./deploy.sh stop       停止并移除容器（保留数据卷）
#   ./deploy.sh status     查看容器状态与 /healthz
#   ./deploy.sh logs [服务名]  查看日志（app / bootstrap / mysql 等）
#   ./deploy.sh backup     备份数据库到 .deploy/backups/（保留最近 7 份）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

ENV_FILE="$ROOT/.env"
EXAMPLE_ENV="$ROOT/.env.example"
BACKUP_DIR="$ROOT/.deploy/backups"

say() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m注意：\033[0m%s\n' "$*" >&2; }
die() {
  printf '\033[1;31m失败：\033[0m%s\n' "$*" >&2
  exit 1
}

dc() { docker compose "$@"; }

need_docker() {
  command -v docker >/dev/null 2>&1 || die "找不到 docker 命令，请先安装 Docker Engine 与 docker compose 插件（见 DEPLOY.md）"
  docker compose version >/dev/null 2>&1 || die "找不到 docker compose 插件（docker-compose-plugin）"
  docker info >/dev/null 2>&1 || die "Docker 没有运行，或当前用户没有权限。CentOS 上执行 systemctl enable --now docker；非 root 用户需加入 docker 组后重新登录"
}

ensure_env() {
  if [ ! -f "$ENV_FILE" ] && [ -f "$EXAMPLE_ENV" ]; then
    cp "$EXAMPLE_ENV" "$ENV_FILE"
    chmod 600 "$ENV_FILE"
    say "已从 .env.example 生成 .env（如需修改端口、域名、密钥，请编辑 .env 后重新执行）"
  fi
}

env_get() {
  local key=$1 default=${2:-} line value
  [ -f "$ENV_FILE" ] || { printf '%s' "$default"; return 0; }
  line="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$ENV_FILE" | tail -n 1 || true)"
  if [ -z "$line" ]; then printf '%s' "$default"; return 0; fi
  value="${line#*=}"
  printf '%s' "${value:-$default}"
}

wait_app_healthy() {
  local i cid status
  status=""
  for ((i = 0; i < 60; i++)); do
    cid="$(dc ps -q app 2>/dev/null || true)"
    if [ -n "$cid" ]; then
      status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$cid" 2>/dev/null || true)"
      if [ "$status" = "healthy" ]; then
        return 0
      fi
    fi
    sleep 3
  done
  dc logs --no-color --tail 60 app >&2 || true
  dc logs --no-color --tail 40 bootstrap >&2 || true
  die "app 在 180 秒内没有就绪（最后状态：${status:-未知}），上面是最后的日志"
}

check_health() {
  local code
  code="$(dc exec -T app curl -fsS -o /dev/null -w '%{http_code}' http://127.0.0.1/healthz 2>/dev/null || true)"
  [ "$code" = "200" ] || die "/healthz 返回 ${code:-无响应}，请查看日志：./deploy.sh logs app"
  say "/healthz 200"
}

print_summary() {
  local site
  site="$(env_get SITE_URL http://127.0.0.1:8080)"
  cat <<EOF

完成。
  访问地址：${site}/
  后台地址：${site}/admin/
  首次安装：打开 ${site}/，按网页引导在 /install 页面创建后台管理员
  源码目录：$ROOT
  备份目录：$BACKUP_DIR
  数据库、缓存、对象存储、搜索只在容器网络内，不占用宿主机 3306 / 6379 / 7700 / 9000 端口。
EOF
}

backup_database() {
  local f
  mkdir -p "$BACKUP_DIR"
  f="$BACKUP_DIR/maccms11-db-$(date +%Y%m%d%H%M%S).sql.gz"
  say "备份数据库 -> $f"
  if ! (
    umask 077
    dc exec -T mysql sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump -uroot --single-transaction --routines --triggers "$MYSQL_DATABASE"' </dev/null | gzip >"$f"
  ); then
    rm -f "$f"
    die "数据库备份失败，已中止"
  fi
  gzip -t "$f" || {
    rm -f "$f"
    die "备份文件校验失败，已中止"
  }
  ls -1t "$BACKUP_DIR"/maccms11-db-*.sql.gz 2>/dev/null | tail -n +8 | xargs -r rm -f
}

wait_service_healthy() {
  local svc=$1 i cid status
  status=""
  for ((i = 0; i < 60; i++)); do
    cid="$(dc ps -q "$svc" 2>/dev/null || true)"
    if [ -n "$cid" ]; then
      status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$cid" 2>/dev/null || true)"
      [ "$status" = "healthy" ] && return 0
    fi
    sleep 3
  done
  dc logs --no-color --tail 40 "$svc" >&2 || true
  die "$svc 在 180 秒内没有就绪（最后状态：${status:-未知}）"
}

do_init() {
  need_docker
  ensure_env
  say "构建并启动（首次需下载基础镜像并构建后台前端，约 5-15 分钟）"
  dc up -d --build
  wait_app_healthy
  check_health
  print_summary
}

do_up() {
  need_docker
  ensure_env
  dc up -d
  wait_app_healthy
  check_health
  print_summary
}

do_upgrade() {
  need_docker
  ensure_env
  say "确保基础服务运行"
  dc up -d mysql valkey rustfs
  wait_service_healthy mysql
  wait_service_healthy rustfs
  backup_database
  say "重新构建镜像并启动（bootstrap 自动执行迁移与清理缓存）"
  dc up -d --build
  wait_app_healthy
  check_health
  say "升级完成"
}

do_stop() {
  need_docker
  dc down
  say "已停止并移除容器；数据卷（MySQL、Valkey、RustFS、runtime 等）已保留，重新 ./deploy.sh up 即可恢复"
}

do_status() {
  need_docker
  dc ps
  local code
  code="$(dc exec -T app curl -fsS -o /dev/null -w '%{http_code}' http://127.0.0.1/healthz 2>/dev/null || true)"
  if [ "$code" = "200" ]; then
    say "/healthz 200（正常）"
  else
    warn "/healthz 未返回 200（当前：${code:-无响应}），可查看 ./deploy.sh logs app"
  fi
}

do_logs() {
  local svc=${1:-}
  if [ -n "$svc" ]; then
    dc logs --tail 120 -f "$svc"
  else
    dc logs --tail 120 -f
  fi
}

do_backup() {
  need_docker
  ensure_env
  dc up -d mysql
  wait_service_healthy mysql
  backup_database
}

usage() {
  sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
}

CMD=${1:-help}
[ $# -gt 0 ] && shift
case "$CMD" in
  init) do_init ;;
  up) do_up ;;
  upgrade) do_upgrade ;;
  stop) do_stop ;;
  status) do_status ;;
  logs) do_logs "${1:-}" ;;
  backup) do_backup ;;
  help | -h | --help) usage ;;
  *) usage >&2; die "不认识的命令：$CMD" ;;
esac
