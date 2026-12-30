# MacCMS 11 Docker Compose 部署说明（二次开发版）

本仓库基于官方 MacCMS 11 `v2026.1201.001`（[magicblack/maccms11](https://github.com/magicblack/maccms11)），
**只新增部署层文件，不修改 MacCMS 11 的业务代码与原有目录结构**：

| 新增文件 | 作用 |
|---|---|
| `compose.yaml` | 根目录 Compose 编排：MySQL 8.4、Valkey 8、RustFS、可选 Meilisearch、一次性初始化任务、FrankenPHP 网站与 5 个后台进程 |
| `deploy.sh` | 安装 / 启动 / 升级 / 备份 / 状态脚本 |
| `deploy/Dockerfile` | 多阶段构建：后台前端（admin-ui）、Composer 依赖、FrankenPHP 运行时 |
| `deploy/frankenphp/` | 纯 HTTP 的 Caddy 配置（TLS 交给宿主机 Nginx / 宝塔） |
| `deploy/mysql/`、`deploy/valkey/` | 仅容器网络内监听的数据库与缓存配置 |
| `deploy/s3-init/Dockerfile`、`deploy/bin/` | 对象存储初始化镜像、bootstrap 与构建产物同步脚本 |
| `.github/workflows/compose-smoke.yml` | 每次推送自动执行构建 + 启动 + 健康检查的冒烟测试 |

## 与官方安装方式的区别

| 项目 | 官方方案 | 本方案 |
|---|---|---|
| 网络 | 全部容器 `network_mode: host`，依赖宿主机端口空闲 | 独立 bridge 网络，**不占用宿主机 3306 / 6379 / 7700 / 9000**，可与宝塔里其他版本的数据库站点共存 |
| 端口 | 占用 80 / 443 并自动申请 HTTPS 证书 | 只发布网站端口，默认 `127.0.0.1:8080`；TLS 由宝塔站点或宿主机 Nginx 反向代理终止 |
| 入口 | `docker/install.sh --domain ... --email ...`，要求域名、邮箱、80 端口可达 | `./deploy.sh init`，无需域名与邮箱；有域名后在宝塔站点里配置反向代理即可 |
| 首次管理员 | 安装脚本末尾输出一次随机口令 | 容器 `bootstrap` 自动建表并创建管理员，口令输出在 `bootstrap` 日志并由 `deploy.sh` 保存到 `.deploy/initial-admin.txt` |
| 系统 | README 以 Ubuntu / Debian 为例 | 适配 CentOS Stream 9 x86_64（Docker Engine + compose 插件） |

> 说明：MacCMS 11 上游本身没有网页安装向导，安装动作是 `php think migrate:run` + `php think admin:create`。
> 本方案把这两步交给 `bootstrap` 容器自动完成，避免手工敲命令；业务代码与数据表结构保持原样。

## 前提条件

- CentOS Stream 9 x86_64，建议 **4 GB 内存 / 2 核 / 20 GB 可用磁盘**（内存低于 4 GB 时脚本会告警）。
- 已安装 Docker Engine 与 `docker compose` 插件（v2）。未安装时：

```bash
sudo dnf install -y dnf-plugins-core
sudo dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
# 国内服务器若访问慢，可把上面地址换成阿里云镜像：
#   https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo
sudo dnf install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
sudo systemctl enable --now docker
```

- 国内服务器拉取 Docker Hub 镜像慢时，配置 `/etc/docker/daemon.json` 的 `registry-mirrors` 后执行 `systemctl restart docker`。
- 首次构建会下载基础镜像并执行 `pnpm install`、`composer install`，耗时约 5–15 分钟，取决于网络。
  构建源默认走国内镜像，可在 `.env` 或命令行覆盖：`NPM_REGISTRY`、`COMPOSER_MIRROR`、`PIP_INDEX_URL`。

## 快速开始

> **注意**：下面这些是服务器 SSH 终端里执行的命令，不是 compose 内容。不要粘贴到宝塔「添加容器编排」的 compose 内容框里，
> 那个输入框只接受 `compose.yaml` 的 YAML 内容，粘贴 `git clone` 等命令会报 YAML 解析错误；
> 本方案还依赖同目录的 `deploy/` 文件、镜像构建流程以及 `deploy.sh` 生成的 `.env`，仅靠宝塔 UI 粘贴 YAML 无法完成安装。

```bash
git clone git@github.com:cd1005-art/MacCMS11.git maccms11
cd maccms11
sudo ./deploy.sh init
```

脚本依次完成：

1. 首次生成 `.env`（权限 600，含随机数据库密码、对象存储密钥、Meilisearch 密钥）；
2. `docker compose build` 构建应用镜像（后台前端 + Composer 依赖 + PHP 扩展）；
3. `builder` 把 `vendor/`、`public/admin/`、Twig 预编译缓存、契约文件、`VERSION`、`integrity-manifest.json` 同步回源码目录；
4. `docker compose up -d` 启动 MySQL、Valkey、RustFS、初始化对象存储（建 bucket 与应用账号）、建表建管理员、启动网站与后台进程；
5. 等待健康检查通过，并输出后台账号与初始口令（同时写入 `.deploy/initial-admin.txt`）。

完成后默认访问 `http://127.0.0.1:8080/`（仅本机可访问），后台 `http://127.0.0.1:8080/admin/`。
服务器上可用 `curl -I http://127.0.0.1:8080/healthz` 验证。

日常命令：

| 命令 | 作用 |
|---|---|
| `./deploy.sh up` | 修改 `.env` 后重新构建、同步产物并启动（幂等） |
| `./deploy.sh upgrade` | 升级：备份数据库 → 重建镜像与产物 → 迁移 → 清缓存 → 重启 |
| `./deploy.sh status` | 查看容器状态与 `/healthz` |
| `./deploy.sh logs app` | 查看某个服务日志（`app`、`bootstrap`、`mysql` 等） |
| `./deploy.sh backup` | 备份数据库到 `.deploy/backups/`（保留最近 7 份） |
| `./deploy.sh password` | 再次查看初始管理员账号与口令 |
| `./deploy.sh stop` | 停止并移除容器（保留数据卷） |

## 配合宝塔站点使用（推荐）

容器默认只监听 `127.0.0.1:8080`，由宝塔里的 Nginx 站点对外提供 80 / 443：

1. 宝塔新建站点（纯静态或任意 PHP 站点均可，PHP 版本随意），绑定你的域名并申请 SSL 证书。
2. 站点设置 → 反向代理 → 添加反向代理，目标 URL 填 `http://127.0.0.1:8080`，发送域名填 `$host`。
   对应的 Nginx 片段等价于：

```nginx
location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_read_timeout 330s;
    proxy_buffering off;
}
```

3. 修改 `.env` 里的 `SITE_URL` 为实际访问地址（例如 `https://movie.example.com`），再执行：

```bash
./deploy.sh up
```

`FILESYSTEM_S3_URL` 会随 `SITE_URL` 自动刷新为 `<站点地址>/storage`。
`TRUSTED_PROXIES` 默认是 `127.0.0.1,172.16.0.0/12`，覆盖宝塔 Nginx 回源到容器时 Docker 网桥网关的地址，
用于正确获取访客真实 IP；如果前面还有 CDN，请把 CDN 回源网段追加进去（逗号分隔）。

## 不经过宝塔直接暴露 HTTP 端口

```bash
# .env
BIND_ADDR=0.0.0.0
HTTP_PORT=8080
SITE_URL=http://服务器公网IP:8080
TRUSTED_PROXIES=          # 直连无反向代理时可留空，但建议保留回环与 Docker 网段
```

然后执行 `./deploy.sh up`，并在 firewalld / 云安全组放行 `8080/tcp`。正式站点仍建议使用域名 + HTTPS。

## 配置与数据位置

| 内容 | 位置 |
|---|---|
| 应用配置 + Compose 变量 | 根目录 `.env`（`deploy.sh` 生成，已被 gitignore，需与备份一起保存） |
| 数据库、Valkey、RustFS、Meili 数据 | Docker 命名卷：`maccms11_mysql_data`、`maccms11_valkey_data`、`maccms11_rustfs_data`、`maccms11_meili_data` |
| 数据库备份、初始管理员口令 | `.deploy/backups/`、`.deploy/initial-admin.txt`（已被 gitignore） |
| 源码目录内的构建产物 | `vendor/`、`public/admin/`、`app/common/resource/twig-cache/`、`app/common/resource/contracts/`、`VERSION`、`integrity-manifest.json`（均已 gitignore，由 `deploy.sh` 同步） |

`.env` 只应该通过 `deploy.sh env/up` 刷新派生项（`DB_*`、`CACHE_HOST`、`FILESYSTEM_S3_*` 等）；
只修改自己关心的项（`SITE_URL`、`ADMIN_USER`、密码、`COMPOSE_PROFILES` 等）即可。

启用可选搜索 Meilisearch：在 `.env` 中取消 `# COMPOSE_PROFILES=search` 的注释，执行 `./deploy.sh up`。
未启用时应用自动降级为 MySQL 搜索，不影响前台使用。

## 备份与恢复

```bash
# 备份数据库（写入 .deploy/backups/maccms11-db-时间.sql.gz）
./deploy.sh backup

# 恢复数据库：先停掉写流量的进程，再导入
docker compose stop app queue queue-ai-member queue-db queue-data scheduler
gunzip -c .deploy/backups/maccms11-db-XXXX.sql.gz | docker compose exec -T mysql \
  sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot "$MYSQL_DATABASE"'
docker compose start app queue queue-ai-member queue-db queue-data scheduler

# 备份对象存储卷（上传的图片、视频等）
docker run --rm -v maccms11_rustfs_data:/data -v "$PWD/.deploy/backups:/backup" alpine \
  tar czf /backup/rustfs-$(date +%Y%m%d).tgz -C /data .
```

## 升级

```bash
./deploy.sh upgrade
```

升级会：备份数据库 → 重建镜像并同步构建产物 → `bootstrap` 执行 `migrate:run` / `plugin:migrate` →
重建网站与后台进程容器 → `think clear`、`config:cache-bump`、`cache:bump-shapes` → 健康检查。

同步上游新版本时，把上游代码合并进本仓库后再执行 `upgrade`：

```bash
git remote add upstream https://github.com/magicblack/maccms11.git   # 仅首次
git fetch upstream --tags
git merge --allow-unrelated-histories <上游 tag 或 commit>
./deploy.sh upgrade
```

本仓库只新增部署层文件，正常情况下与上游只有 `.example.env` 末尾追加段、`README.md` 顶部说明、`.gitignore` 末尾一行可能冲突。
如果上游新增了 `.example.env` 的配置项，`sync_env` 不会覆盖你手写的值，但请检查 `DEPLOY.md` 是否需要同步调整。

## 常见问题

- **后台口令丢失**：`./deploy.sh password` 查看 `.deploy/initial-admin.txt`；仍找不到时新建一个管理员：
  `docker compose exec app php /srv/cmsai/think admin:create admin2 --generate`。
- **端口 8080 被占用**：修改 `.env` 的 `HTTP_PORT` 后 `./deploy.sh up`；若走宝塔反代，同步修改反代目标端口。
- **拉取镜像超时**：配置 Docker 镜像加速源后重试；构建依赖慢可设置 `NPM_REGISTRY` / `COMPOSER_MIRROR`。
- **首次构建失败**：`docker compose logs` 查看具体阶段；构建上下文排除了 `.env`、`.git`、`.deploy`、`runtime`、`vendor` 等目录。
- **SELinux**：挂载已带 `:z` 标签；如仍有权限报错，可执行 `getenforce` 确认策略，或在宝塔环境中保持默认的 permissive 状态。
- **只有部分容器启动**：`./deploy.sh status` 与 `./deploy.sh logs <服务名>`；`bootstrap`、`s3-init`、`rustfs-perms` 是一次性任务，退出码 0 属正常。
- **主题与插件**：`kanju`、`lulu` 主题必须同时启用配套插件（`kanjutheme`、`lulutheme`）；v10 的模板与插件不能直接用于 v11。
- **不占用宿主机数据库**：容器只发布网站端口；MySQL 8.4 / Valkey / RustFS / Meili 仅在本项目 Docker 网络内可达，不会与宝塔里的其他版本数据库冲突。
