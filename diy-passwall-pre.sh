#!/bin/bash
# ==============================================================================
# diy-passwall-pre.sh — 接入 Passwall 源码（必须在 feeds update 之前执行）
# 适配仓库: rrall1985/immortalwrt-full-builder
# 调用位置: workflow 的 "Run DIY Part 1" 之后、"Update & Install Feeds" 之前
# ==============================================================================
set -e

echo "=================================================="
echo "--> [PRE] 接入 Passwall 官方 feed"
echo "=================================================="

# 官方 README 方法1：在 feeds.conf.default 顶部插入两个 src-git。
# 用 sed 头插，幂等（已有则不重复）。
if ! grep -q 'passwall_packages' feeds.conf.default 2>/dev/null; then
    sed -i '1i src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git;main' feeds.conf.default
    sed -i '2i src-git passwall_luci https://github.com/Openwrt-Passwall/openwrt-passwall.git;main' feeds.conf.default
    echo "--> 已加入 passwall_packages / passwall_luci"
else
    echo "--> passwall feed 已存在，跳过"
fi

echo "--> feeds.conf.default 头部："
head -n 4 feeds.conf.default
