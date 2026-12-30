# maccms v11

> **二次开发说明（本仓库为非官方二次开发版）**
>
> - **基线**：官方 [magicblack/maccms11](https://github.com/magicblack/maccms11) `v2026.1201.001`（导入提交 `05dae08`）。
> - **开发目标**：把安装改成标准的 **Docker Compose 方式**——镜像自带完整可运行代码，`docker compose up -d` 即可启动全部服务并自动建表，打开站点按网页引导在 `/install` 创建管理员；宝塔「添加容器编排」可直接粘贴 `compose.yaml` + `.env.example` 安装。
> - **开发范围**：部署层文件（Compose 编排、Dockerfile、镜像发布工作流、初始化脚本、文档）＋为网页安装与容器环境变量直读所做的最小源码改动（见下表 D6、D7）；不修改 MacCMS 11 的业务功能、数据表结构、主题插件。
> - **后续更新约定**：以后每次二次开发修改（包括合并上游新版本后的适配改动），都必须在本节「二次开发修改内容」表中追加或修订对应行，并同步 `DEPLOY.md`；本表始终等于本仓库相对上游的全部差异。
>
> **二次开发修改内容（当前全部差异）**
>
> | 编号 | 类型 | 修改内容 | 涉及文件 |
> |---|---|---|---|
> | D1 | 新增 | Compose 编排：独立 bridge 网络，MySQL 8.4 / Valkey 8 / RustFS / 可选 Meilisearch 仅容器网络内可达，不占用宿主机 3306 / 6379 / 7700 / 9000 端口；配置改为容器启动参数，不挂载任何宿主机配置文件；只持久化命名卷（含 `app_runtime`），网站只发布 `${BIND_ADDR}:${HTTP_PORT}`（默认 `127.0.0.1:8080`） | `compose.yaml` |
> | D2 | 新增 | 应用镜像多阶段构建：Node 22 构建 admin-ui、Composer 安装生产依赖、FrankenPHP 运行时把完整应用（vendor / public/admin / Twig 预编译缓存 / 契约 / VERSION / 完整性清单）、纯 HTTP Caddy 配置、php.ini、启动脚本全部打入镜像；`compose.override.yaml` 让克隆源码后 `docker compose up -d --build` 自动合并 build 配置；`publish-image` 工作流在推送 main/tag 时发布 `ghcr.io/cd1005-art/maccms11` 预构建镜像 | `Dockerfile`、`compose.override.yaml`、`.dockerignore`、`.github/workflows/publish-image.yml` |
> | D3 | 新增 | 纯 HTTP 的 Caddy 配置（站点地址 `:80`、关闭自动 HTTPS、对象存储上游改为 `rustfs:9000`、访问日志输出到 stdout），TLS 由宝塔站点或宿主机 Nginx 反向代理终止 | `deploy/frankenphp/Caddyfile`、`deploy/frankenphp/sites/cmsai.caddy` |
> | D4 | 修改 | 容器环境变量直读：`variables_order = "EGPCS"` 让 ThinkPHP `Env` 构造时读取的 `$_ENV` 包含容器环境变量，配置全部由 compose `environment` 注入，容器内不再需要 `.env` 文件 | `deploy/php/zz-env.ini`、`compose.yaml` |
> | D5 | 修改 | 启动初始化任务（现已并入 app 容器，见 D13）：`migrate:run`、`plugin:migrate`、`clear`、`config:cache-bump`、`cache:bump-shapes`；`INSTALL_MODE=web`（默认）不建管理员、由 `/install` 网页引导创建，`INSTALL_MODE=auto` 用 `ADMIN_USER` + `ADMIN_PASSWORD` 自动创建（口令为空则随机生成并打印一次） | `deploy/bin/entrypoint.sh`、`compose.yaml` |
> | D6 | 修改（源码） | 新增首次安装网页向导与安装门卫：`GET/POST /install` 表单创建超级管理员（复用官方 `AdminBootstrapService::createSuperAdmin` 的校验与审计），成功后写 `runtime/install.lock`；未安装时前台与后台入口 302 到 `/install`、后台接口返回 503；`XssInputFilter` 对 `/install` 精确路径免清洗（同 `database/sql`、支付回调的既有豁免做法） | `app/web/controller/Install.php`（新增）、`app/web/route/route.php`、`app/common/middleware/InstallGate.php`（新增）、`app/admin/middleware/InstallGate.php`（新增）、`app/web/middleware.php`、`app/admin/middleware.php`、`app/common/middleware/XssInputFilter.php` |
> | D7 | 修改（源码） | 上传地址派生：`FILESYSTEM_S3_URL` 未显式配置时用 `SITE_URL` 自动拼出 `<SITE_URL>/storage`，compose 只需配置一个 `SITE_URL` | `config/filesystem.php` |
> | D8 | 新增 | Compose 参数模板与维护脚本：`.env.example`（全部参数带默认值，不建 `.env` 也能启动；预构建镜像默认使用南京大学 GHCR 镜像 `ghcr.nju.edu.cn/cd1005-art/...` 规避国内直连 ghcr.io 下载中断，可改回官方地址或固定版本标签）；`deploy.sh`（`init / up / upgrade / stop / status / logs / backup` 常用操作封装，安装本身不依赖它）；`.gitignore` 追加 `/.deploy/` | `.env.example`、`deploy.sh`、`.gitignore` |
> | D9 | 新增 | 部署文档：宝塔「添加容器编排」与克隆源码构建两种安装方式、反代、备份恢复、升级、管理员与排障 | `DEPLOY.md` |
> | D10 | 新增 | GitHub Actions 冒烟测试：每次推送校验 compose 配置（有/无 `.env`）、本地构建启动、`/install` 网页安装流程（重定向、弱口令拒绝、建号成功、`/admin/`、锁文件）、端口隔离、`./deploy.sh upgrade`、`INSTALL_MODE=auto` | `.github/workflows/compose-smoke.yml` |
> | D11 | 修改 | README 头部：二次开发说明、全部修改内容与后续更新约定（即本节） | `README.md` |
> | D12 | 新增 | 基础镜像副本：`.github/workflows/publish-base.yml` 把官方 MySQL 8.4 / Valkey 8 / RustFS / Alpine / Meilisearch 镜像原样复制一份到 GHCR（`maccms-base-mysql:8.4`、`maccms-base-valkey:8-alpine`、`maccms-base-rustfs:1.0.0-rc.5`、`maccms-base-alpine:3.20`、`maccms-base-meili:v1.10.0`）；`compose.yaml` 各基础镜像改为可被 `MYSQL_IMAGE` / `VALKEY_IMAGE` / `RUSTFS_IMAGE` / `MEILI_IMAGE` 覆盖，`.env.example` 默认全部指向 `ghcr.nju.edu.cn`，宝塔编排不再访问 Docker Hub / ghcr.io，一次拉齐 | `.github/workflows/publish-base.yml`、`compose.yaml`、`.env.example` |
> | D13 | 修改 | 消除「已停止」误判：删除三个一次性容器服务 `rustfs-perms` / `s3-init` / `bootstrap`，编排里只剩常驻进程 —— RustFS 改为直接以 root 运行（`user: "0:0"`）省掉 chown 容器；bucket 与匿名只读策略改由 app 容器启动脚本里的 `s3-init.php`（PHP + 已随 vendor 安装的 AWS SDK）初始化；迁移/插件迁移/清缓存/自动建管理员全部并入 `deploy/bin/entrypoint.sh`，完成后 exec FrankenPHP。应用改用 `RUSTFS_ROOT_KEY` / `RUSTFS_ROOT_SECRET` 读写对象存储（不再建应用专用账号），workers 的依赖由 bootstrap/s3-init 改为 `app: service_healthy`；移除 `maccms11-s3-init` 镜像与相关构建、`ALPINE_IMAGE` / `MACCMS_S3_INIT_IMAGE` / `RUSTFS_APP_*` 变量；CI 冒烟测试新增「所有容器均为 running」断言 | `compose.yaml`、`compose.override.yaml`、`Dockerfile`、`deploy/bin/entrypoint.sh`（新增）、`deploy/bin/s3-init.php`（新增）、`.env.example`、`deploy.sh`、`DEPLOY.md`、`.github/workflows/compose-smoke.yml`、`.github/workflows/publish-image.yml` |
>
> **安装方式（摘要，完整步骤见 [DEPLOY.md](DEPLOY.md)）**
>
> **方式 A：宝塔「添加容器编排」（免构建，直接用 GHCR 镜像）**
>
> 1. 宝塔 → Docker → 容器编排 → 添加容器编排；
> 2. 「compose 内容」粘贴本仓库 `compose.yaml` 全文；「.env 内容」粘贴 `.env.example` 全文（默认值可直接用）；
> 3. 确定后等待拉取镜像并初始化，打开站点地址会自动进入 `/install`，按网页引导创建管理员；
> 4. 宝塔新建站点并把域名反向代理到 `http://127.0.0.1:8080` 后，把 `.env` 的 `SITE_URL` 改为实际域名并重新应用。
>
> **方式 B：克隆源码本地构建（SSH 终端执行，不是 compose 内容）**
>
> ```bash
> git clone https://github.com/cd1005-art/MacCMS11.git maccms11
> cd maccms11
> cp .env.example .env
> docker compose up -d --build
> ```
>
> 完成后打开 `http://127.0.0.1:8080/`（自动跳 `/install`）按网页引导完成安装；后台入口 `/admin/`。
> 维护：`./deploy.sh upgrade`（备份数据库 + 重建镜像 + 自动迁移）、`./deploy.sh backup`、`./deploy.sh logs app`、`./deploy.sh status`。
>
> **二次开发更新记录**
>
> | 版本 / 日期 | 对应提交 | 变更摘要 |
> |---|---|---|
> | `v2026.1201.001-deploy.1` / 2026-12-30 | `4ad434f` | 首版脚本式 Compose 部署（`deploy.sh init` 生成 `.env`、宿主机挂载源码、builder 同步构建产物），已被 deploy.2 取代 |
> | `v2026.1201.001-deploy.2` / 2026-12-30 | 见 main 最新提交 | 纯 Compose 安装：镜像内置完整应用、GHCR 自动发布、容器环境变量直读、bootstrap 自动迁移、`/install` 网页安装向导、宝塔编排可直接粘贴 `compose.yaml` + `.env.example`；新增修改 D1–D11（源码改动 D6、D7） |
> | 2026-12-30 | main 后续提交 | `.env.example` 预构建镜像默认切换到南大 GHCR 镜像；补充「宝塔提示完成但编排未创建」的排障说明（镜像层下载中断时宝塔仍报完成） |
> | 2026-12-30 | main 后续提交 | D12：基础镜像复制到 GHCR，编排默认全部走 `ghcr.nju.edu.cn`（不再拉 Docker Hub，解决宝塔编排卡住不动）；DEPLOY.md 排障同步更新 |
> | 2026-12-31 | main 后续提交 | D13：删除 `rustfs-perms` / `s3-init` / `bootstrap` 三个一次性容器，初始化并入 app 容器启动流程，宝塔编排不再显示「已停止」；RustFS 以 root 运行，应用改用根凭据访问对象存储 |
>
> 以下为官方原始 README。

苹果 CMS 的下一代。基于 ThinkPHP 8 重写，后台是 JSON 接口，前台用 Twig 主题。

| 层 | 选型 |
|---|---|
| 框架 | ThinkPHP 8、think-orm 4 |
| 运行时 | PHP 8.3。默认 FrankenPHP；也可以换 nginx + php-fpm |
| 数据库 | MySQL 8.4（不要用 MariaDB） |
| 缓存 / 会话 / 队列 | Valkey 8（Redis 协议） |
| 模板 | Twig 3 |
| 搜索 | Meilisearch，未启用时搜索走 MySQL |
| 上传 | S3 兼容对象存储。单机可以改成本地磁盘，多节点不要这样做 |
| 协议 | Apache-2.0 |

随包主题有 `default`、`kanju`、`lulu`，在后台切换。克隆地址：

```bash
git clone https://github.com/magicblack/maccms11.git
```

zip：`https://github.com/magicblack/maccms11/archive/refs/heads/main.zip`

服务器建议 Ubuntu 24.04 或 Debian 12，64 位，至少 4 GB 内存、2 核、20 GB 空闲磁盘。安装前把域名 A 记录指到这台机器，并在安全组放行 **80** 和 **443**。其它端口不要对公网开放。

## 安装

先装 Docker：

```bash
curl -fsSL https://get.docker.com | sudo sh
sudo docker version
sudo docker compose version
```

国内机器下载慢时：

```bash
curl -fsSL https://get.docker.com | sudo sh -s -- --mirror Aliyun
```

下载代码到 `/opt/cmsai`（二选一）：

```bash
sudo git clone https://github.com/magicblack/maccms11.git /opt/cmsai
```

```bash
sudo apt-get update && sudo apt-get install -y unzip
cd /tmp && wget -O cmsai.zip https://github.com/magicblack/maccms11/archive/refs/heads/main.zip
sudo rm -rf /opt/cmsai-unpack && sudo unzip -q cmsai.zip -d /opt/cmsai-unpack
sudo mv /opt/cmsai-unpack/maccms11-main /opt/cmsai
```

一条命令安装。把域名、邮箱、后台账号换成你的。邮箱只用来申请 HTTPS 证书。

```bash
cd /opt/cmsai && sudo bash docker/install.sh --domain "www.example.com" --email "me@example.com" --admin admin
```

第一次大约 5–15 分钟。脚本会检查内存和端口，生成数据库、对象存储、搜索的口令（写在 `/etc/cmsai/`，只有 root 能读），建表，创建管理员，申请证书。屏幕上「自动生成的口令」下面那一行是后台密码，只显示一次，马上抄下来。

中途失败时，看红字提示，处理后**再执行同一条命令**。已经生成的口令和数据不会被覆盖。

装完核对：

1. 打开 `https://你的域名/`，能看到首页。
2. 打开 `https://你的域名/admin/`，用上面的账号和口令登录。
3. 在服务器上执行 `cd /opt/cmsai && sudo bash docker/install.sh status`，应看到端口只监听 `127.0.0.1`，以及 `/healthz 200`。

数据库 3306、缓存 6379、搜索 7700、对象存储 9000 只能本机访问。`sudo ss -ltn` 里，只有 80 和 443 可以是 `0.0.0.0`。

还没有域名、想先用 IP 体验时，`--domain` 填服务器 IP。证书不会被浏览器信任，点「高级 → 继续访问」即可。正式使用前再换成域名。

源码仓库不含 `vendor/`。`docker/install.sh` 会在镜像里装依赖。若你不走这条安装脚本、只在本机跑 PHP，需要 PHP 8.3 和 `composer install`。

## 使用

网站目录是 `/opt/cmsai`。数据在 `/var/lib/cmsai/`，口令在 `/etc/cmsai/`。这三个目录一起备份；丢了 `/etc/cmsai/`，数据就打不开。

| 要做什么 | 命令 |
|---|---|
| 看状态 | `cd /opt/cmsai && sudo bash docker/install.sh status` |
| 停站 | `sudo docker compose --env-file docker/.env -f docker/frankenphp/compose.yml stop` |
| 启动 | `sudo docker compose --env-file docker/.env -f docker/frankenphp/compose.yml start` |
| 重启 | `sudo docker compose --env-file docker/.env -f docker/frankenphp/compose.yml restart` |
| 看网站日志 | `sudo docker compose --env-file docker/.env -f docker/frankenphp/compose.yml logs --tail 100 app` |

服务器重启后容器会自己起来。

登录后台之后：

- 「系统 → 网站参数」填网站名称和关键词。
- 主题在后台切换。默认是 `default`。
- 影片、文章、漫画、会员、采集、订单都在后台对应菜单里。
- 配置模板是仓库根目录的 `.example.env`（数据库、缓存、对象存储、搜索、`TRUSTED_PROXIES`）和 `docker/env.example`（域名、证书邮箱）。真实 `.env` 不进仓库，安装脚本会生成。前面有反向代理或 CDN 时，把那些回源地址填进 `TRUSTED_PROXIES`，否则访客 IP 会变成网关地址。

升级本仓库的新版本：

```bash
cd /opt/cmsai && sudo git pull && sudo bash docker/install.sh upgrade
```

用 zip 安装的，下载新 zip 后：

```bash
cd /tmp && wget -O cmsai-new.zip https://github.com/magicblack/maccms11/archive/refs/heads/main.zip
sudo rm -rf /tmp/cmsai-new && sudo unzip -q cmsai-new.zip -d /tmp/cmsai-new
sudo rsync -a --delete --exclude=/.env --exclude=/runtime/ --exclude=/docker/.env /tmp/cmsai-new/maccms11-main/ /opt/cmsai/
cd /opt/cmsai && sudo bash docker/install.sh upgrade
```

`upgrade` 会先备份数据库到 `/var/lib/cmsai/backups/`，再迁移表结构并重启。

自己改编排、不用 `install.sh` 时，看 `docker/README.md`。对公网只开网站端口；MySQL、Valkey、Meilisearch、对象存储必须绑 `127.0.0.1`。

### docker 命令找不到

第三节的 Docker 没装成功。重新执行上面的 `curl` 安装命令。国内机器加上 `--mirror Aliyun`。

### 内存不够

安装提示内存不足：机器至少要 4 GB。数据库缓冲池大约占 2 GB，2 GB 的机器装不下。

### 80/443 被占用

最常见的是宝塔自带的 Nginx 和 MySQL。若这台机器只跑本程序，停掉它们（宝塔面板本身还在）：

```bash
for s in nginx httpd mysqld; do [ -x /etc/init.d/$s ] && sudo /etc/init.d/$s stop || true; done
sudo systemctl disable nginx httpd mysqld 2>/dev/null || true
```

然后重新执行安装命令。这台机器上还有别的网站要继续用原来的 Nginx 时，改用 `docker/fpm/` 那一套，让现有 Nginx 反代过来，见 `docker/README.md`。

### 证书签不下来

1. `getent hosts 你的域名` 打出来的 IP 必须是这台服务器。
2. 安全组放行 80 和 443。证书申请要走 80 端口。
3. 国内服务器的域名需要备案，否则 80/443 会被云厂商拦住。
4. 等几分钟再执行 `sudo bash docker/install.sh status`。仍不行：

```bash
sudo docker compose --env-file docker/.env -f docker/frankenphp/compose.yml logs app | grep -i acme | tail -20
```

### 国内服务器下载很慢

在云厂商控制台复制镜像加速地址，然后：

```bash
echo '{"registry-mirrors": ["https://你的加速地址"]}' | sudo tee /etc/docker/daemon.json
sudo systemctl restart docker
```

安装对象存储那一步要下 Python 包。慢的话：

```bash
cd /opt/cmsai && sudo env PIP_INDEX_URL=https://mirrors.aliyun.com/pypi/simple/ bash docker/install.sh --domain "www.example.com" --email "me@example.com" --admin admin
```

### 忘记后台密码

再建一个管理员，登录后在「系统 → 管理员」里改原账号密码：

```bash
cd /opt/cmsai && sudo docker compose --env-file docker/.env -f docker/frankenphp/compose.yml exec -T app php think admin:create admin2 --generate
```

最后一行是新口令。

### 怎么看日志

用上面「使用」一节里的 `logs --tail 100 app`。

## 从 maccms v10 升级

做法是**另装一套 v11，只读迁移 v10 的库和文件，验收后再把域名切过来**。迁移连接会被设成只读，也不会改 v10 站点目录。域名切过去之前，v10 一直能用。

支持的 v10 版本是 `2026.1000.4056`（后台首页，或 `application/extra/version.php` 里的 `code`）。更低的版本先在 v10「系统 → 在线升级」升到最新，并执行全部数据库升级。更高的版本可以继续，以预检没有缺表、缺列为准。

下面命令都在 v11 代码目录执行。

```bash
DC="docker compose --env-file docker/.env -f docker/frankenphp/compose.yml"
```

### 备份

```bash
mysqldump --single-transaction --routines --triggers -u用户 -p v10库名 | gzip > v10-db-$(date +%Y%m%d%H%M).sql.gz
tar czf v10-site-$(date +%Y%m%d%H%M).tar.gz -C /v10站点根目录 upload application/extra application/data addons template
```

### 告诉 v11 去哪里读 v10

在 v11 的 `.env` 里填写（安装脚本生成的文件上追加，不要提交这个文件）：

| 键 | 填什么 |
|---|---|
| `V10_DB_HOST` `V10_DB_PORT` `V10_DB_NAME` | v10 数据库 |
| `V10_DB_USER` `V10_DB_PASS` | 只有 `SELECT` 权限的账号 |
| `V10_DB_PREFIX` | 默认 `mac_` |
| `V10_DB_CHARSET` | 保持 `utf8mb4` |
| `FILESYSTEM_S3_URL` | 对外图片地址，例如 `https://你的域名/storage`。留空则旧图指向 `/upload/`，v11 上没有这个目录，图片会裂 |

v10 站点目录用一次性容器只读挂进去，不用改正式编排：

```bash
V10=/v10站点根目录
REPORTS=/root/v10-migrate-reports
mkdir -p "$REPORTS"
MIGRATE="$DC run --rm --no-deps -v $V10:/srv/v10:ro -v $REPORTS:/reports app"
```

挂载的必须是完整站点根目录，里面要有 `application/extra/version.php`。

### 预检和迁移

先停掉会写库的后台进程，web 可以继续跑：

```bash
$DC stop scheduler queue queue-ai-member queue-db queue-data
```

```bash
$MIGRATE php /srv/cmsai/think v10:precheck --v10-root=/srv/v10 --report=/reports/precheck.json
```

退出码要是 0，`$REPORTS/precheck.md` 里不能有 error。warn 逐条看。

```bash
$MIGRATE php /srv/cmsai/think v10:migrate --v10-root=/srv/v10 --report=/reports/migrate.json
```

命令会按固定顺序迁完分类、管理员、会员、内容、订单、配置和上传文件。可以重跑，已迁过的不会重复插入。内存不够时改成 `php -d memory_limit=1024M`，或加 `--chunk=200`（默认 500，范围 1–2000）。

全量迁移成功后会自动刷新配置缓存、重算计数、重建搜索索引。退出码不是 0 时，看报告里的重试命令。报告在 `$REPORTS/migrate.md`。

某一步拒绝写入时，先备份 `config` 表和对应目标表。迁移账本在 `config` 表，`scope` 为 `migration`，`name` 为 `v10.` 加步骤名。被站长删掉的行，从账本摘掉该 id 后重跑，会按 v10 写回；目标表多出来的行，确认不需要后删掉再重跑；被站长改过的行，删掉该行及关联数据，并从账本摘掉该 id，再重跑。不需要覆盖的就保持现状，不要重跑这一步。

迁完再启动后台进程：

```bash
$DC up -d scheduler queue queue-ai-member queue-db queue-data
```

管理员用原来的口令登录 `/admin/`。会员第一次登录后口令会升级成新格式。v10 当时是关站的，v11 迁完也会停在维护模式，验收后再在后台关掉。

### 模板和插件

v11 主题是 Twig，不能直接用 v10 的 `.html`。没改过的默认模板，v11 自带主题已经覆盖。改过或用了第三方模板的，转成 v11 模板包后再在后台启用：

```bash
$DC run --rm --no-deps -v $V10/template/模板名:/srv/v10tpl:ro -v $REPORTS:/reports app \
  php /srv/cmsai/think template:convert-v10 /srv/v10tpl /reports/模板名 --report=/reports/模板名.report.md
```

报告里标成「未转换」的 `{php}` 块要手改。

v10 自带的 adminloginbg、aicontent、socialws 会迁配置和启用状态。v10 的 mpt（AI 短视频）迁到 v11 插件 `aivideo`；v11 里的 `mpt` 是会员付费点播，不是同一个功能。`addons/` 里其它插件不迁移，需要的话按 v11 插件方式重写。

### 切换和回滚

先在不停 v10 的情况下完整演练一遍，记下耗时。正式切换时：

1. 把 DNS 的 TTL 提前调短。
2. v10 后台把站点状态设为关闭，停掉 v10 的采集和计划任务。
3. 演练库里已经有人改过数据时，清空 v11 库，执行 `migrate:run` 建表，再重新预检和迁移。对象存储里已经传过的文件会跳过。
4. 按下面清单验收，再把域名指到 v11，并关闭维护模式。

| 检查 | 通过标准 |
|---|---|
| 行数 | `mac_vod`/`vod`、`mac_art`/`art`、`mac_user`/`user`、`mac_comment`/`comment` 的 `COUNT(*)` 一致，或差值等于报告里被拒绝的行数 |
| 内容 | 抽几部影片、几篇文章，标题和播放列表与 v10 相同 id 一致 |
| 图片 | 封面和正文图能打开 |
| 登录 | 一个会员、一个管理员用原口令能登录 |
| 搜索 | 三个已知片名能搜到 |
| 旧链接 | v10 的详情、分类、`index.php?m=...` 地址返回 200 或 301 |
| 报告 | `migrate.md` 没有 error |

切换前随时可以放弃：把 v10 站点状态改回开启即可。切换之后，v11 上新注册的会员、新订单、新评论**不能自动回到 v10**。要回滚就把域名切回 v10，并先把 v11 数据库导出留档，已付款的订单在 v10 后台手工补。

这些数据不迁：会员画像（v11 会重算）、联合搜索缓存、质量分（迁完会重算）、监控运行状态、第三方插件的表、v10 的 `runtime/` 缓存。
