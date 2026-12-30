#!/bin/sh
# 构建产物同步（compose --profile tools 的 builder 服务）：
# 镜像里已完成 composer install、admin-ui 构建、theme:compile、integrity:manifest，
# 这里把宿主机源码目录缺少/过期的产物复制回去，保持「源码目录即站点目录」。
set -eu

SRC=/srv/cmsai
DST=/dst

for p in vendor public/admin app/common/resource/twig-cache app/common/resource/contracts; do
    if [ -d "$SRC/$p" ]; then
        mkdir -p "$DST/$(dirname "$p")"
        rm -rf "${DST:?}/$p"
        cp -a "$SRC/$p" "$DST/$p"
    fi
done

for f in VERSION integrity-manifest.json; do
    if [ -f "$SRC/$f" ]; then
        cp -a "$SRC/$f" "$DST/$f"
    fi
done

echo "[builder] 构建产物已同步到源码目录：vendor、public/admin、twig-cache、contracts、VERSION、integrity-manifest.json"
