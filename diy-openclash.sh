#!/bin/bash
# ==============================================================================
# diy-openclash.sh — 接入 OpenClash (vernesong) 官方仓库为 feed
# 适配仓库: rrall1985/immortalwrt-full-builder (ImmortalWrt 25.12 x86_64, apk)
# 调用位置: workflow 中 "接入 Lucky 源 (Pre)" 之后、
#           "更新并安装 Feeds 扩展包 (Update & Install Feeds)" 之前
# 说明:
#   - OpenClash 是 Mihomo(Clash Meta) 的 LuCI 客户端，源码编译；
#     仓库根下的 luci-app-openclash/ 子目录含 Makefile，可被 feeds 扫描。
#   - 默认分支 master；Makefile 里 PKGARCH:=all。
#   - 内核 Mihomo 不在固件里，首次在 OpenClash 界面内在线下载（需联网）。
#   - 依赖 ruby/ruby-yaml/bash 等：由 Makefile DEPENDS 声明，make defconfig
#     会自动把缺失依赖收敛为 =y（patch-config.sh 里也显式兜底打开）。
#   - 兼容 firewall4 + nftables：Makefile 里 kmod-nft-tproxy 会随 firewall4 自动选。
# ==============================================================================
set -e

echo "=================================================="
echo "--> [PRE] 接入 OpenClash 官方 feed"
echo "=================================================="

OC_LINE="src-git openclash https://github.com/vernesong/OpenClash.git;master"

# feeds.conf.default 里没有 openclash 源则头插（幂等）
if ! grep -q 'src-git openclash ' feeds.conf.default 2>/dev/null; then
    sed -i "1i ${OC_LINE}" feeds.conf.default
    echo "--> 已加入 ${OC_LINE}"
else
    echo "--> openclash feed 已存在，跳过"
fi

echo "--> feeds.conf.default 头部："
head -n 6 feeds.conf.default
