#!/usr/bin/env bash
# MacCMS 11 Docker Compose 部署脚本（二次开发版）
#
# 用法（在仓库根目录执行）：
#   ./deploy.sh init       首次安装：生成 .env 与随机密钥 → 构建镜像 → 同步构建产物 → 启动 → 建表建管理员
#   ./deploy.sh up         修改 .env 后重新构建、同步产物并启动（幂等）
#   ./deploy.sh upgrade    升级：备份数据库 → 重建镜像与产物 → 迁移 → 清缓存 → 重启
#   ./deploy.sh stop       停止并移除容器（保留数据卷；数据在 Docker 命名卷里）
#   ./deploy.sh status     查看容器状态与健康检查
#   ./deploy.sh logs [服务名]  查看日志（默认全部服务，如 app / bootstrap / mysql）
#   ./deploy.sh backup     备份数据库到 .deploy/backups/（保留最近 7 份）
#   ./deploy.sh password   查看首次安装时生成的管理员账号与口令
#   ./deploy.sh env        只生成/刷新 .env（不启动容器，不依赖 Docker 守护进程）
#
# 设计要点：
#   - 只新增部署层文件（compose.yaml、deploy/、deploy.sh、DEPLOY.md），不修改 MacCMS 11 业务代码；
#   - MySQL 8.4 / Valkey / RustFS 只在 Docker 内部网络可达，不占用宿主机数据库端口，
#     可与宝塔等面板里其他版本的数据库站点共存；
#   - .env 同时是 compose 变量文件和 MacCMS 应用配置文件，由本脚本统一生成与同步派生项。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

ENV_FILE="$ROOT/.env"
EXAMPLE_ENV="$ROOT/.example.env"
STATE_DIR="$ROOT/.deploy"
BACKUP_DIR="$STATE_DIR/backups"
WORKERS=(queue queue-ai-member queue-db queue-data scheduler)

say() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m注意：\033[0m%s\n' "$*" >&2; }
die() {
  printf '\033[1;31m失败：\033[0m%s\n' "$*" >&2
  exit 1
}

dc() { docker compose "$@"; }

rand_hex() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \r\n'; }

# 读取 .env 中某个键的最后一次取值；不存在或为空时返回默认值。
env_get() {
  local key=$1 default=${2:-} line value
  [ -f "$ENV_FILE" ] || { printf '%s' "$default"; return 0; }
  line="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$ENV_FILE" | tail -n 1 || true)"
  if [ -z "$line" ]; then printf '%s' "$default"; return 0; fi
  value="${line#*=}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "${value:-$default}"
}

# 写入或替换 .env 中的键，统一成 KEY=VALUE 形式（compose 与 PHP parse_ini_file 都能解析）。
set_key() {
  local file=$1 key=$2 value=$3 esc
  case "$value" in
    *"|"*) die "配置值不能包含竖线字符：$key" ;;
  esac
  esc=${value//&/\\&}
  if grep -qE "^[[:space:]]*${key}[[:space:]]*=" "$file"; then
    sed -i -E "s|^[[:space:]]*${key}[[:space:]]*=.*$|${key}=${esc}|" "$file"
  else
    if [ -s "$file" ] && [ -n "$(tail -c 1 "$file" | tr -d '\n')" ]; then
      printf '\n' >>"$file"
    fi
    printf '%s=%s\n' "$key" "$value" >>"$file"
  fi
}

# 把 .example.env 规范化为 KEY=VALUE（去掉等号两侧空格），保留注释与顺序。
canonicalize_example() {
  awk '
    /^[[:space:]]*#/ { print; next }
    /^[[:space:]]*$/ { print ""; next }
    {
      line = $0
      sub(/[[:space:]]+$/, "", line)
      if (match(line, /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/)) {
        eq = index(line, "=")
        k = substr(line, 1, eq - 1)
        gsub(/[[:space:]]/, "", k)
        v = substr(line, eq + 1)
        sub(/^[[:space:]]+/, "", v)
        print k "=" v
      } else {
        print line
      }
    }
  ' "$EXAMPLE_ENV"
}

# 生成 .env（仅首次）并把与 compose 相关的派生项写回 .env。
# 例：改 SITE_URL 后执行 ./deploy.sh up，会自动刷新 FILESYSTEM_S3_URL。
sync_env() {
  set_key "$ENV_FILE" APP_DEBUG false
  set_key "$ENV_FILE" DB_TYPE mysql
  set_key "$ENV_FILE" DB_HOST mysql
  set_key "$ENV_FILE" DB_PORT 3306
  set_key "$ENV_FILE" DB_NAME "$(env_get MYSQL_DATABASE cmsai)"
  set_key "$ENV_FILE" DB_USER "$(env_get MYSQL_USER cmsai)"
  set_key "$ENV_FILE" DB_PASS "$(env_get MYSQL_PASSWORD)"
  set_key "$ENV_FILE" DB_CHARSET utf8mb4
  set_key "$ENV_FILE" DB_PREFIX ""
  set_key "$ENV_FILE" CACHE_TYPE redis
  set_key "$ENV_FILE" CACHE_HOST valkey
  set_key "$ENV_FILE" CACHE_PORT 6379
  set_key "$ENV_FILE" CACHE_PASSWORD ""
  set_key "$ENV_FILE" FILESYSTEM_DRIVER s3
  set_key "$ENV_FILE" FILESYSTEM_S3_BUCKET cmsai
  set_key "$ENV_FILE" FILESYSTEM_S3_ENDPOINT "http://rustfs:9000"
  set_key "$ENV_FILE" FILESYSTEM_S3_PATH_STYLE "true"
  set_key "$ENV_FILE" FILESYSTEM_S3_KEY "$(env_get RUSTFS_APP_KEY)"
  set_key "$ENV_FILE" FILESYSTEM_S3_SECRET "$(env_get RUSTFS_APP_SECRET)"

  local site s3url ver
  site="$(env_get SITE_URL)"
  if [ -n "$site" ]; then
    site="${site%/}"
    s3url="${site}/storage"
  else
    s3url="/storage"
  fi
  set_key "$ENV_FILE" FILESYSTEM_S3_URL "$s3url"

  ver="$(git -C "$ROOT" describe --tags --always 2>/dev/null || true)"
  [ -n "$ver" ] || ver="dev"
  set_key "$ENV_FILE" BUILD_VERSION "$ver"
}

ensure_env() {
  if [ ! -f "$ENV_FILE" ]; then
    [ -f "$EXAMPLE_ENV" ] || die "找不到 $EXAMPLE_ENV"
    say "生成 .env（首次安装，自动生成数据库与对象存储随机密钥）"
    local tmp
    tmp="$(mktemp "$ROOT/.env.XXXXXX")"
    canonicalize_example >"$tmp"
    set_key "$tmp" MYSQL_ROOT_PASSWORD "$(rand_hex 16)"
    set_key "$tmp" MYSQL_PASSWORD "$(rand_hex 16)"
    set_key "$tmp" RUSTFS_ROOT_KEY "cmsairoot$(rand_hex 4)"
    set_key "$tmp" RUSTFS_ROOT_SECRET "$(rand_hex 20)"
    set_key "$tmp" RUSTFS_APP_KEY "cmsaiapp$(rand_hex 4)"
    set_key "$tmp" RUSTFS_APP_SECRET "$(rand_hex 20)"
    set_key "$tmp" MEILI_MASTER_KEY "$(rand_hex 32)"
    chmod 600 "$tmp"
    mv "$tmp" "$ENV_FILE"
    say "已生成 $ENV_FILE（权限 600，已被 .gitignore 忽略，注意妥善备份）"
  elif grep -v '^[[:space:]]*#' "$ENV_FILE" | grep -q 'CHANGE_ME'; then
    die ".env 里还有未替换的 CHANGE_ME。请先修改这些值；或删除 .env 后重新执行 ./deploy.sh init 自动生成密钥"
  fi
  sync_env
}

# ---------------------------------------------------------------- 环境检查与等待

need_docker() {
  command -v docker >/dev/null 2>&1 || die "找不到 docker 命令，请先安装 Docker Engine 与 docker compose 插件（见 DEPLOY.md）"
  docker compose version >/dev/null 2>&1 || die "找不到 docker compose 插件（docker-compose-plugin）"
  docker info >/dev/null 2>&1 || die "Docker 没有运行，或当前用户没有权限。CentOS 上执行 systemctl enable --now docker；非 root 用户需加入 docker 组后重新登录"
}

check_memory() {
  local mem_kb=0
  if [ -r /proc/meminfo ]; then
    mem_kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
  fi
  if [ "$mem_kb" -gt 0 ] && [ $((mem_kb / 1024)) -lt 3400 ]; then
    warn "本机内存约 $((mem_kb / 1024)) MB，低于建议的 4 GB（MySQL + PHP 常驻进程可能触发 OOM）"
  fi
}

wait_healthy_service() {
  local svc=$1 limit=${2:-60} i cid status
  status=""
  for ((i = 0; i < limit; i++)); do
    cid="$(dc ps -q "$svc" 2>/dev/null || true)"
    if [ -n "$cid" ]; then
      status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$cid" 2>/dev/null || true)"
      case "$status" in
        healthy) return 0 ;;
        exited | dead)
          dc logs --no-color --tail 40 "$svc" >&2 || true
          die "$svc 启动失败（状态：$status），上面是最后 40 行日志"
          ;;
      esac
    fi
    sleep 5
  done
  dc logs --no-color --tail 40 "$svc" >&2 || true
  die "$svc 在 $((limit * 5)) 秒内没有就绪（最后状态：${status:-未知}），上面是最后 40 行日志"
}

check_health() {
  local code
  code="$(dc exec -T app curl -fsS -o /dev/null -w '%{http_code}' http://127.0.0.1/healthz 2>/dev/null || true)"
  [ "$code" = "200" ] || die "/healthz 返回 ${code:-无响应}，请查看日志：./deploy.sh logs app"
  say "/healthz 200"
  code="$(dc exec -T app curl -fsS -o /dev/null -w '%{http_code}' http://127.0.0.1/admin/ 2>/dev/null || true)"
  [ "$code" = "200" ] || die "/admin/ 返回 ${code:-无响应}（后台前端未构建或 public/admin 未同步，请重新执行 ./deploy.sh up）"
  say "/admin/ 200"
}

print_admin() {
  local name out pass
  name="$(env_get ADMIN_USER admin)"
  out="$(dc logs --no-color --no-log-prefix bootstrap 2>/dev/null || true)"
  pass="$(printf '%s\n' "$out" | sed -n '/自动生成的口令/,$p' | sed -n '2p' | tr -d '\r' | sed -E $'s/\x1b\\[[0-9;]*m//g')"
  if [ -n "$pass" ]; then
    mkdir -p "$STATE_DIR"
    (
      umask 077
      {
        printf '账号：%s\n' "$name"
        printf '初始口令：%s\n' "$pass"
        printf '首次安装时生成，登录后请到后台修改密码\n'
      } >"$STATE_DIR/initial-admin.txt"
    )
    say "后台管理员已创建：账号 $name，初始口令 $pass（仅本次显示，已保存到 .deploy/initial-admin.txt）"
  else
    say "后台管理员账号：$name（已有管理员，未重新生成口令；忘记口令见 DEPLOY.md）"
  fi
}

print_summary() {
  local site
  site="$(env_get SITE_URL)"
  cat <<EOF

完成。
  访问地址：${site}/
  后台地址：${site}/admin/
  后台账号：$(env_get ADMIN_USER admin)（初始口令见上方提示与 .deploy/initial-admin.txt）
  源码目录：$ROOT
  备份目录：$BACKUP_DIR
  数据库、缓存、对象存储、搜索只在容器网络内，不占用宿主机 3306 / 6379 / 7700 / 9000 端口。
EOF
}

# ---------------------------------------------------------------- 数据库备份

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
  # 只保留最近 7 份
  ls -1t "$BACKUP_DIR"/maccms11-db-*.sql.gz 2>/dev/null | tail -n +8 | xargs -r rm -f
}

# ---------------------------------------------------------------- 子命令

do_init() {
  need_docker
  check_memory
  ensure_env
  mkdir -p "$STATE_DIR"
  say "构建镜像（首次需下载基础镜像并构建后台前端，约 5-15 分钟）"
  dc build
  say "同步构建产物到源码目录（vendor、public/admin、twig 预编译缓存等）"
  dc --profile tools run --rm builder
  say "启动全部服务"
  dc up -d
  wait_healthy_service app 60
  check_health
  print_admin
  print_summary
}

do_up() {
  need_docker
  ensure_env
  mkdir -p "$STATE_DIR"
  dc build
  dc --profile tools run --rm builder
  dc up -d
  wait_healthy_service app 60
  check_health
  if [ -f "$STATE_DIR/initial-admin.txt" ]; then
    say "后台管理员账号：$(env_get ADMIN_USER admin)（口令保存在 .deploy/initial-admin.txt）"
  else
    print_admin
  fi
  print_summary
}

do_upgrade() {
  need_docker
  ensure_env
  mkdir -p "$BACKUP_DIR"
  say "确保基础服务运行"
  dc up -d mysql valkey rustfs
  wait_healthy_service mysql 60
  wait_healthy_service valkey 60
  wait_healthy_service rustfs 60
  backup_database
  say "重建镜像并同步构建产物"
  dc build
  dc --profile tools run --rm builder
  say "执行数据库迁移与插件迁移（bootstrap）"
  dc run --rm --no-deps bootstrap
  say "重建应用与后台进程容器"
  dc up -d --no-deps --force-recreate app "${WORKERS[@]}"
  wait_healthy_service app 60
  say "清理缓存并刷新配置版本"
  dc exec -T app php /srv/cmsai/think clear
  dc exec -T app php /srv/cmsai/think config:cache-bump
  dc exec -T app php /srv/cmsai/think cache:bump-shapes
  check_health
  say "升级完成"
}

do_stop() {
  need_docker
  dc down
  say "已停止并移除容器；数据卷（MySQL、Valkey、RustFS 等）已保留，重新 ./deploy.sh up 即可恢复"
}

do_status() {
  need_docker
  [ -f "$ENV_FILE" ] || die "还没有 .env，请先执行 ./deploy.sh init"
  dc ps
  local code
  code="$(dc exec -T app curl -fsS -o /dev/null -w '%{http_code}' http://127.0.0.1/healthz 2>/dev/null || true)"
  if [ "$code" = "200" ]; then
    say "/healthz 200（正常）"
  else
    warn "/healthz 未返回 200（当前：${code:-无响应}），可查看 ./deploy.sh logs app"
  fi
  if [ -f "$STATE_DIR/initial-admin.txt" ]; then
    sed -n '1,2p' "$STATE_DIR/initial-admin.txt"
  fi
}

do_logs() {
  local svc=${1:-}
  if [ -n "$svc" ]; then
    dc logs --tail 100 -f "$svc"
  else
    dc logs --tail 100 -f
  fi
}

do_backup() {
  need_docker
  [ -f "$ENV_FILE" ] || die "还没有 .env，请先执行 ./deploy.sh init"
  dc up -d mysql
  wait_healthy_service mysql 60
  backup_database
}

do_password() {
  if [ -f "$STATE_DIR/initial-admin.txt" ]; then
    cat "$STATE_DIR/initial-admin.txt"
  else
    warn "没有找到 .deploy/initial-admin.txt（可能不是首次安装，或初始口令已删除）"
    echo "可查看 bootstrap 日志：./deploy.sh logs bootstrap | grep -A2 '自动生成的口令'"
  fi
}

usage() {
  sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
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
  password) do_password ;;
  env)
    ensure_env
    say ".env 已就绪：$ENV_FILE"
    ;;
  help | -h | --help) usage ;;
  *) usage >&2; die "不认识的命令：$CMD" ;;
esac
