# syntax=docker/dockerfile:1
# MacCMS 11 应用镜像（二次开发版 Compose 部署专用）。
#
# 多阶段构建：
#   admin-ui  node:22 构建后台单页应用到 public/admin
#   vendor    php-base + composer 安装生产依赖（无 dev 依赖）
#   app       FrankenPHP + 完整可运行代码（vendor / public/admin / Twig 预编译缓存 /
#             契约文件 / 版本号 / 完整性清单全部在镜像内），外加 Caddyfile、php.ini、启动与对象存储初始化脚本
#
# 运行时不再挂载宿主机源码目录：代码在镜像里，只有 /srv/cmsai/runtime 用命名卷持久化，
# 上传文件存对象存储（RustFS），与官方「无状态节点」设计一致。
ARG PHP_IMAGE=dunglas/frankenphp:php8.3
ARG NODE_IMAGE=node:22-bookworm

# ------------------------------------------------------------------ PHP 基础层
FROM ${PHP_IMAGE} AS php-base

# 与官方 docker/frankenphp/Dockerfile、docker/fpm/Dockerfile 的扩展清单保持一致
RUN install-php-extensions pdo_mysql redis gd zip intl bcmath pcntl

# ------------------------------------------------------------------ 后台前端
FROM ${NODE_IMAGE} AS admin-ui
ARG NPM_REGISTRY=https://registry.npmmirror.com
ENV npm_config_registry=${NPM_REGISTRY} \
    CI=1
# 直接用 npm 安装固定版本 pnpm，避免 corepack 下载签名校验受镜像/版本变动影响
RUN npm install -g pnpm@10.32.1 --no-audit --no-fund
WORKDIR /src/admin-ui
# .npmrc 必须在 pnpm install 之前就位：其中的 public-hoist-pattern 会把 core-js 提升到根
# node_modules，源码里 import 'core-js/actual/promise/with-resolvers' 依赖它。
COPY admin-ui/package.json admin-ui/pnpm-lock.yaml admin-ui/.npmrc ./
RUN pnpm install --frozen-lockfile
COPY admin-ui/ ./
# 构建产物路径由 vite.config.ts 固定为 ../public/admin，即 /src/public/admin
RUN pnpm build && node postbuild-check.mjs

# ------------------------------------------------------------------ Composer 生产依赖
FROM php-base AS vendor
ARG COMPOSER_MIRROR=https://mirrors.aliyun.com/composer/
ENV COMPOSER_ALLOW_SUPERUSER=1
COPY --from=composer:2 /usr/bin/composer /usr/local/bin/composer
WORKDIR /app
COPY . /app
# 国内服务器默认走阿里云 Composer 镜像；传空字符串可改用官方源。
RUN if [ -n "$COMPOSER_MIRROR" ]; then composer config -g repo.packagist composer "$COMPOSER_MIRROR"; fi \
 && composer install --no-dev --optimize-autoloader --no-interaction --no-progress

# ------------------------------------------------------------------ 运行时
FROM php-base AS app
ARG BUILD_VERSION=dev
ENV APP_VERSION=${BUILD_VERSION}
WORKDIR /srv/cmsai
COPY . /srv/cmsai
COPY --from=vendor /app/vendor /srv/cmsai/vendor
COPY --from=admin-ui /src/public/admin /srv/cmsai/public/admin
# 与官方发布构建（docker/release/build.inc.sh）保持一致：
#   契约文件随包 → 删除开发物 → 写 VERSION → Twig 预编译 → 生成文件完整性清单
RUN mkdir -p app/common/resource/contracts \
 && cp docs/contracts/openapi.yaml docs/contracts/legacy-entrypoints.md app/common/resource/contracts/ \
 && rm -rf tests docs admin-ui docker deploy .github .git .deploy runtime \
 && rm -f compose.yaml compose.override.yaml deploy.sh DEPLOY.md Dockerfile .dockerignore .env.example \
 && printf '%s\n' "$BUILD_VERSION" > VERSION \
 && mkdir -p runtime \
 && php think theme:compile \
 && php think integrity:manifest --bundle

COPY deploy/frankenphp/Caddyfile /etc/frankenphp/Caddyfile
COPY deploy/frankenphp/sites/ /etc/frankenphp/sites/
COPY docker/common/php/php.ini /usr/local/etc/php/conf.d/zz-app.ini
# 让 ThinkPHP 的 Env 直接读取容器环境变量（Env::__construct 读取 $_ENV），
# 容器内不再需要 .env 文件，配置全部由 compose 的 environment 注入。
COPY deploy/php/zz-env.ini /usr/local/etc/php/conf.d/zz-env.ini
COPY deploy/bin/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY deploy/bin/s3-init.php /usr/local/bin/s3-init.php
RUN chmod +x /usr/local/bin/entrypoint.sh

WORKDIR /srv/cmsai
