#!/bin/bash
# ==============================================================================
# diy-lucky.sh — 接入 Lucky (gdy666) 官方 OpenWrt feed
# 适配仓库: rrall1985/immortalwrt-full-builter (ImmortalWrt 25.12 x86_64, apk)
# 调用位置: workflow 中 "接入 Passwall 源 (Pre)" 之后、
#           "更新并安装 Feeds 扩展包 (Update & Install Feeds)" 之前
# 说明: Lucky 核心闭源，官方 Makefile 从 GitHub Releases 下载预编译二进制
#       (PKG_HASH:=skip)，这里只接 feed，二进制由 make download 阶段自动拉取。
# ==============================================================================
set -e

echo "=================================================="
echo "--> [PRE] 接入 Lucky 官方 feed"
echo "=================================================="

LUCKY_LINE="src-git lucky https://github.com/gdy666/luci-app-lucky.git;main"

# feeds.conf.default 里没有 lucky 源则头插（幂等）
if ! grep -q 'src-git lucky ' feeds.conf.default 2>/dev/null; then
    sed -i "1i ${LUCKY_LINE}" feeds.conf.default
    echo "--> 已加入 ${LUCKY_LINE}"
else
    echo "--> lucky feed 已存在，跳过"
fi

echo "--> feeds.conf.default 头部："
head -n 5 feeds.conf.default
