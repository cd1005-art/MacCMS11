# MacCMS 11 Docker Compose 部署说明（二次开发版）

本仓库基于官方 MacCMS 11 `v2026.1201.001`，二次开发目标是**让安装变成标准的 Docker Compose 方式**：
镜像自带完整可运行代码，Compose 负责启动全部服务并自动建表，打开站点通过网页引导（`/install`）创建管理员。

## 两种等价安装方式

| 方式 | 适合场景 | 是否需要服务器上有源码 |
|---|---|---|
| A. 宝塔「添加容器编排」 | 习惯宝塔面板操作 | 不需要（拉取 GHCR 预构建镜像） |
| B. 克隆源码本地构建 | 想自己构建镜像 / 改代码 | 需要 `git clone` |

两种方式使用同一份 `compose.yaml`、同一组数据卷名与初始化逻辑，选一种即可，不要同时建两套。

### 方式 A：宝塔「添加容器编排」（零构建）

1. 打开 宝塔面板 → Docker → 容器编排 → 添加容器编排。
2. **compose 内容**：把本仓库 `compose.yaml` 的**完整内容**粘贴进去（不是安装命令，不是 README）。
3. **.env 内容**：把 `.env.example` 的完整内容粘贴进去；按需修改 `SITE_URL`、`HTTP_PORT`、密钥等（全部有默认值，可直接用）。
4. 点击确定。面板会执行 `docker compose up -d` 拉取镜像并启动，首次约 1–3 分钟（下载镜像 + 建表）。
   `.env.example` 里的**全部镜像地址**默认都是南京大学 GHCR 镜像 `ghcr.nju.edu.cn/cd1005-art/...`——
   包括应用镜像，以及在 GHCR 上保存的基础镜像副本（`maccms-base-mysql:8.4`、
   `maccms-base-valkey:8-alpine`、`maccms-base-rustfs:1.0.0-rc.5`、`maccms-base-meili:v1.10.0`，
   内容与官方镜像完全一致，只是换了仓库地址），因此**不再访问 Docker Hub / ghcr.io**，国内服务器也能一次拉齐。
   海外可把 `ghcr.nju.edu.cn` 换回 `ghcr.io`（基础镜像也可换回 `mysql:8.4`、`valkey/valkey:8-alpine` 等官方地址）。
   **注意：宝塔弹窗显示「添加容器编排完成」只代表脚本执行结束，不代表安装成功**——必须看日志里是否出现
   `Interrupted` / `unexpected EOF` / `Error`，日志无异常且编排列表出现项目才算成功。
5. 在服务器上验证：`curl -I http://127.0.0.1:8080/healthz` 返回 200。
6. 打开站点（或在宝塔新建站点把域名反向代理到 `http://127.0.0.1:8080` 后访问域名），
   首页会自动跳到 **`/install`**，按网页引导设置管理员账号与口令，完成后进入 `/admin/` 登录。

> 镜像包（`maccms11`、`maccms-base-mysql`、`maccms-base-valkey`、`maccms-base-rustfs`、
> `maccms-base-meili`）均为 Public，匿名可拉（已实测 `ghcr.nju.edu.cn` 全部 200）。若某次拉取失败：先确认可见性（GitHub → 头像 → Your packages →
> 对应包 → Package settings → Change visibility → Public），或在服务器 `docker login ghcr.io` 后重试；
> 仍然失败时改用方式 B 在本地构建。

### 方式 B：克隆源码，本地构建（一条 compose 命令）

```bash
git clone https://github.com/cd1005-art/MacCMS11.git maccms11
cd maccms11
cp .env.example .env          # 可选：不建 .env 也能用默认值启动
docker compose up -d --build  # 同目录的 compose.override.yaml 会自动合并，为 app 加上 build 配置
```

首次构建需要下载基础镜像并构建后台前端（约 5–15 分钟）。完成后同样打开 `http://127.0.0.1:8080/`，
自动进入 `/install` 完成安装。

### 安装后各做什么

`app` 容器每次启动（含升级后重建）都由启动脚本 `deploy/bin/entrypoint.sh` 自动执行以下步骤（全部幂等），
完成后再拉起 FrankenPHP。这些步骤以前放在一次性的 `s3-init` / `bootstrap` 容器里，它们跑完就退出，
宝塔编排会因此把整个项目标成「已停止」，现在全部并入 `app`，编排里每个容器都是常驻进程、显示「运行中」：

- 初始化对象存储（`deploy/bin/s3-init.php`）：建 bucket `cmsai`、设置匿名只读策略（只放行 `s3:GetObject`）；
  应用用 `.env` 的 `RUSTFS_ROOT_KEY` / `RUSTFS_ROOT_SECRET` 读写对象，不再创建单独的应用账号；
- `php think migrate:run`：建表 / 执行待跑迁移；
- `php think plugin:migrate`：内置插件补迁移；
- `php think clear`、`config:cache-bump`、`cache:bump-shapes`：清缓存并刷新配置版本；
- 按 `INSTALL_MODE` 处理管理员：
  - `web`（默认）：不创建，浏览器访问站点时由 `InstallGate` 中间件导向 `/install` 网页安装向导；
  - `auto`：用 `ADMIN_USER` + `ADMIN_PASSWORD` 自动创建（`ADMIN_PASSWORD` 留空则随机生成并打印在
    `docker compose logs app` 的「自动生成的口令」一行）；若创建失败会退回 `web` 模式。

## 配合宝塔站点使用（HTTPS）

容器默认只发布 `127.0.0.1:8080`，不申请证书；TLS 交给宝塔站点：

1. 宝塔新建站点（纯静态或任意 PHP 站点均可），绑定域名并申请 SSL 证书。
2. 站点设置 → 反向代理 → 目标 URL 填 `http://127.0.0.1:8080`，发送域名填 `$host`。等价 Nginx 片段：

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

3. 修改 `.env` 的 `SITE_URL=https://movie.example.com`（不要以 `/` 结尾），重新应用编排
   （宝塔里保存/重建，或 `docker compose up -d`）。
   应用会用它自动生成上传文件地址 `<SITE_URL>/storage`（`config/filesystem.php` 已做派生，无需再配 `FILESYSTEM_S3_URL`）。

`TRUSTED_PROXIES` 默认 `127.0.0.1,172.16.0.0/12`，覆盖宝塔 Nginx 回源到容器的 Docker 网桥网关地址，
保证访客真实 IP 传递；前面还有 CDN 时把 CDN 回源网段追加进去（逗号分隔）。

## 不经过宝塔直接暴露 HTTP 端口

修改 `.env`：

```ini
BIND_ADDR=0.0.0.0
HTTP_PORT=8080
SITE_URL=http://服务器公网IP:8080
```

重新应用编排，并在 firewalld / 云安全组放行 `8080/tcp`。正式站点仍建议域名 + HTTPS。

## 启用可选搜索 Meilisearch

在 `.env` 中取消 `# COMPOSE_PROFILES=search` 的注释并重新应用编排（`docker compose up -d`）。
不启用时应用自动降级为 MySQL 搜索。

## 配置、数据与备份

| 内容 | 位置 |
|---|---|
| Compose 与初始化参数 | 根目录 `.env`（参考 `.env.example`，已被 gitignore） |
| 数据库、Valkey、RustFS、Meili、runtime | 命名卷 `maccms11_mysql_data`、`maccms11_valkey_data`、`maccms11_rustfs_data`、`maccms11_meili_data`、`maccms11_app_runtime` |
| 数据库备份 | `.deploy/backups/`（`./deploy.sh backup`，保留最近 7 份） |

```bash
# 备份 / 恢复
./deploy.sh backup
docker compose stop app queue queue-ai-member queue-db queue-data scheduler
gunzip -c .deploy/backups/maccms11-db-XXXX.sql.gz | docker compose exec -T mysql \
  sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot "$MYSQL_DATABASE"'
docker compose start app queue queue-ai-member queue-db queue-data scheduler

# 备份对象存储卷
docker run --rm -v maccms11_rustfs_data:/data -v "$PWD/.deploy/backups:/backup" alpine \
  tar czf /backup/rustfs-$(date +%Y%m%d).tgz -C /data .
```

修改 `.env` 中的数据库/对象存储密钥只对首次初始化有效（已有数据卷不会再按新 .env 改密码）；
需要更换请先备份并清空对应数据卷重装。

## 维护脚本（可选）

不装脚本也能用原生 compose 命令；`deploy.sh` 只是常用操作封装：

| 命令 | 作用 |
|---|---|
| `./deploy.sh init` | 准备 `.env` → `docker compose up -d --build` → 等待就绪并输出访问信息 |
| `./deploy.sh up` | `docker compose up -d`（不重建镜像） |
| `./deploy.sh upgrade` | 备份数据库 → `docker compose up -d --build`（app 启动时自动迁移）→ 健康检查 |
| `./deploy.sh status` | 容器状态 + `/healthz` |
| `./deploy.sh logs app` | 查看某个服务日志（`app`、`mysql`、`rustfs` 等） |
| `./deploy.sh backup` | 备份数据库到 `.deploy/backups/` |
| `./deploy.sh stop` | `docker compose down`（保留数据卷） |

## 升级

- **方式 B（克隆源码）**：`git pull` 后执行 `docker compose up -d --build`（或 `./deploy.sh upgrade`）。
  app 容器随新镜像重建并在启动时自动迁移，管理员与数据保留。
- **方式 A（宝塔编排，GHCR 镜像）**：每次推送 main 时 `publish-image` 工作流会自动发布新的 `:latest` 镜像；
  升级时在服务器/面板重新拉取并重建：`docker compose pull && docker compose up -d`（宝塔里点「重建/更新」）。
  需要固定版本时把 `.env` 的 `MACCMS_IMAGE` 改为带短提交号的标签，例如 `ghcr.io/cd1005-art/maccms11:6e5635f`。
- 同步上游新版本：合并 `upstream`（magicblack/maccms11）后按上面方式重新构建/发布即可；
  本仓库与上游的差异清单维护在 `README.md` 头部。

## 首次安装与管理员相关

- **网页安装向导**：`/install`（GET 表单 / POST 提交）。仅在 `admin` 表为空时可用；创建成功后写
  `runtime/install.lock`，同时写入官方审计记录（复用 `AdminBootstrapService::createSuperAdmin`，
  账号规则 3-32 位字母数字下划线，口令 8-72 位且同时包含字母和数字）。
- **忘记口令 / 新增管理员**：`docker compose exec app php /srv/cmsai/think admin:create admin2 --generate`
  （随机口令只输出一次）。
- **重置安装**：`docker compose down -v` 会删除全部数据卷（含数据库与 `runtime/install.lock`），
  再次 `up` 后重新进入 `/install`。若只重置了数据库而没删 runtime 卷，可执行
  `docker compose exec app rm -f /srv/cmsai/runtime/install.lock` 后访问 `/install`。

## 源码层改动说明

除部署文件外，为了让「纯 Compose + 网页引导」成立，对源码做了以下最小改动（均已在 README 修改清单登记）：

| 文件 | 改动 |
|---|---|
| `config/filesystem.php` | `FILESYSTEM_S3_URL` 未显式设置时由 `SITE_URL` 派生 `<SITE_URL>/storage` |
| `app/web/controller/Install.php`（新增） | 首次安装网页引导：表单渲染、校验、调用 `AdminBootstrapService` 创建超级管理员、写锁文件 |
| `app/web/route/route.php` | 注册 `GET/POST /install` |
| `app/common/middleware/InstallGate.php`（新增） | 未安装时前台请求 302 到 `/install`（锁文件快路径 + admin 表兜底） |
| `app/admin/middleware/InstallGate.php`（新增） | 未安装时后台入口 302 到 `/install`，后台接口返回 503 |
| `app/web/middleware.php`、`app/admin/middleware.php` | 挂载上述两个门卫中间件 |
| `app/common/middleware/XssInputFilter.php` | `/install` 精确路径免清洗，口令按原样校验（同 `database/sql`、支付回调的既有豁免做法） |
| `deploy/php/zz-env.ini` | `variables_order = "EGPCS"`：让 ThinkPHP `Env` 直接读取容器环境变量，不再依赖容器内 `.env` 文件 |
| `deploy/bin/entrypoint.sh`（新增）、`deploy/bin/s3-init.php`（新增） | app 容器启动脚本：建 bucket 与匿名只读策略、迁移、插件迁移、清缓存、按 `INSTALL_MODE` 自动创建管理员，再拉起 FrankenPHP |

## 常见问题

- **宝塔粘贴 compose 报 YAML 解析错误**：确认粘贴的是 `compose.yaml` 的完整 YAML，不是 `git clone` 等命令；
  `.env 内容`粘贴 `.env.example` 的内容（标准 `KEY=VALUE` 格式）。
- **宝塔提示「添加容器编排完成」但列表里没有项目 / 日志出现 `Interrupted`、`unexpected EOF`、一直卡着不动**：
  镜像层下载中断导致 `docker compose up` 失败，宝塔不会把它标成失败。确认   `.env 内容`是当前版
  `.env.example`（全部镜像都在 `ghcr.nju.edu.cn`，含基础镜像副本 `MYSQL_IMAGE` / `VALKEY_IMAGE` /
  `RUSTFS_IMAGE` / `MEILI_IMAGE`；旧版 `.env` 里的 `ALPINE_IMAGE`、`MACCMS_S3_INIT_IMAGE`、
  `RUSTFS_APP_KEY` / `RUSTFS_APP_SECRET` 已不再使用，留着无妨），旧版 `.env` 里缺这些变量时会回退到 Docker Hub 拉取，卡住就是这里；
  删掉旧编排后重新粘贴 compose 与 `.env` 重试。仍失败时 SSH 执行 `docker compose ls -a` 找到失败项目目录，
  在该目录 `docker compose pull && docker compose up -d`，或直接改用方式 B 本地构建。
  全部镜像均为 Public，可用 `docker pull` 单独验证网络。
- **打开首页一直跳 /install**：这是未安装的正常表现；提交表单提示错误时按提示修正（口令需 8-72 位且含字母和数字）；
  若启动初始化失败，看 `docker compose logs app`（`./deploy.sh logs app`）开头的 `[startup]` 与 `[s3-init]` 日志。
- **想零访问自动安装**：`.env` 设 `INSTALL_MODE=auto`、`ADMIN_USER=admin`、`ADMIN_PASSWORD=你的强口令`，
  清空数据卷后重新 `up`（或首次启动前设置）。
- **宝塔编排列表显示「已停止」**：那是编排里的一次性初始化容器（`maccms11-s3-init-1`、`maccms11-bootstrap-1`、
  `maccms11-rustfs-perms-1`）执行完即退出造成的误判，网站本身在正常运行。现在已删除这三个服务，
  初始化（建 bucket、迁移、清缓存、按 `INSTALL_MODE` 建管理员）全部并入 `app` 容器启动流程，
  编排里每个容器都是常驻进程。已有部署要改用新版：宝塔里删掉旧编排（**不要勾选删除数据卷**），
  重新粘贴新版 `compose.yaml` 与 `.env.example` 内容创建编排即可，数据卷 `maccms11_*` 里的数据库、
  对象存储与管理员账号全部保留。
- **app 容器报 `entrypoint.sh: no such file or directory` / 启动即退出**：宿主机缓存了旧版 `maccms11` 镜像
  （旧镜像里还是 `bootstrap.sh`，没有 `entrypoint.sh`），`docker compose up` 复用了它而不是拉新镜像。
  处理：SSH 执行 `docker compose pull && docker compose up -d`（宝塔里点「更新镜像」再「重建」），
  或 `docker rmi ghcr.nju.edu.cn/cd1005-art/maccms11:latest` 后重新 `up`。
  预防：`.env` 里把 `MACCMS_IMAGE` 固定到短提交号标签（如 `:5604e0d`）而不是可变的 `:latest`。
- **端口 8080 被占用**：改 `.env` 的 `HTTP_PORT` 后重新应用编排；宝塔反代目标端口同步修改。
- **Docker Hub 拉基础镜像慢**：编排默认已改用 GHCR 上的基础镜像副本（经 `ghcr.nju.edu.cn` 拉取），不依赖 Docker Hub；
  方式 B 构建镜像时需要拉 `dunglas/frankenphp`、`node:22-bookworm`、`composer:2`，这些来自 Docker Hub，
  请配置 `/etc/docker/daemon.json` 的 `registry-mirrors` 后 `systemctl restart docker`；
  方式 B 构建依赖默认走国内镜像，可在 `.env` 覆盖 `NPM_REGISTRY` / `COMPOSER_MIRROR`。
- **SELinux**：方式 B 使用命名卷无宿主机目录挂载，不涉及 `:z` 标签；如仍异常可检查 `getenforce`。
- **主题与插件**：`kanju`、`lulu` 主题需同时启用 `kanjutheme`、`lulutheme` 插件；v10 的模板与插件不能直接用于 v11。
- **不占用宿主机数据库**：容器只发布网站端口；MySQL 8.4 / Valkey / RustFS / Meili 仅在本项目 Docker 网络内可达。
