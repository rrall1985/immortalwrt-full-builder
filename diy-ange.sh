#!/bin/bash
# ==============================================================================
# diy-ange.sh — 把 AnGe-Panel (liandu2024/AnGe-Panel 导航/收藏面板) 预装进固件
# 原理: 官方为 Go 静态单二进制, 编译期从官方 Release 拉取 linux_amd64 包,
#       铺进构建树 files/usr/bin/, LuCI/init/UCI 配置在仓库 files/ 覆盖层。
# 调用位置: diy-part2.sh 合并 files/ 覆盖层之后调用 (cwd = openwrt 构建树)。
# 锁版: ANGE_VERSION=3.16 (不带 v) 可锁定; 默认自动跟随官方最新版。
# ==============================================================================
set -e

REPO="liandu2024/AnGe-Panel"
ARCH="amd64"    # 本 builder 固定 x86_64

if [ -n "${ANGE_VERSION:-}" ] && [ "${ANGE_VERSION}" != "latest" ]; then
    VER="${ANGE_VERSION#v}"
else
    VER="$(curl -fsSI -m 20 "https://github.com/${REPO}/releases/latest" \
            | grep -i '^location:' | tail -1 | tr -d '\r' \
            | sed -n 's|.*/tag/v\{0,1\}||p')"
    if [ -z "$VER" ]; then
        echo "[ERROR] 解析 AnGe-Panel 最新版本号失败" >&2
        exit 1
    fi
fi

PKG="ange-panel_${VER}_linux_${ARCH}.tar.gz"
BASE="https://github.com/${REPO}/releases/download/v${VER}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "=================================================="
echo "--> 注入 AnGe-Panel v${VER} (${ARCH}) 到固件"
echo "=================================================="

curl -fL --connect-timeout 20 --retry 3 --retry-delay 2 -o "$TMP/$PKG" "$BASE/$PKG"
# 官方 SHA256SUMS.txt 校验 (拉不到校验文件则中止, 避免坏二进制固化进固件)
curl -fL --connect-timeout 20 --retry 3 --retry-delay 2 -o "$TMP/SHA256SUMS.txt" "$BASE/SHA256SUMS.txt"
( cd "$TMP" && grep " ${PKG}\$" SHA256SUMS.txt | sha256sum -c - )

tar -xzf "$TMP/$PKG" -C "$TMP"
if [ ! -f "$TMP/ange-panel" ]; then
    echo "[ERROR] 压缩包中未找到 ange-panel 可执行文件" >&2
    exit 1
fi

mkdir -p files/usr/bin
install -m 0755 "$TMP/ange-panel" files/usr/bin/ange-panel
echo "--> AnGe-Panel v${VER} 已铺入 files/usr/bin/ange-panel ($(du -h files/usr/bin/ange-panel | cut -f1))"
