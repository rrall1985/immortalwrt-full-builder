#!/bin/bash
# ==============================================================================
# patch-config.sh — 在 make defconfig 之前修改 .config：
#   1) 打开 luci-app-passwall 主包（full.config 里默认是 not set，子项已预留）
#   2) 关闭 Docker 相关 7 个包（保留 FUSE 3 项，按用户选择）
#   3) 处理 v2ray-geodata 双源冲突
#   4) 扩容 overlay：CONFIG_TARGET_ROOTFS_PARTSIZE 1024 -> 2048（2GB）
#   7) 启用 ccache：CONFIG_CCACHE=y（配合 workflow 的 actions/cache 缓存加速二次编译）
#   8) [方式 A] 让 passwall 的 xray-core 单包使用 golang1.27 工具链：
#      xray-core 新版 go.mod 要求 Go 1.27，本 builder 默认 Go 1.26 会编译失败；
#      只把该包 PKG_BUILD_DEPENDS 改为 golang1.27/host，底座不动、其他包缓存不失效，
#      版本不写死、仍跟随 feed 最新（当前 26.11.9）。
#
# 调用位置: workflow 的 "Load & Validate full.config" 步骤中，
#           cp -f "$GITHUB_WORKSPACE/$CONFIG_FILE" .config 之后、
#           make defconfig 之前。
#
# 为什么在此处改：CONFIG 改动必须在 defconfig 之前落地，否则会被 defconfig
# 依据 Kconfig 重新归一；Docker 依赖链也必须让 defconfig 自动重新收敛。
# ==============================================================================
set -e

echo "=================================================="
echo "--> 修改 .config：启用 Passwall / 关闭 Docker"
echo "=================================================="

# ---------- 1. 打开 Passwall 主包 ----------
# 新版 full.config(nimo7735 同步后)已彻底删除 passwall 主包行与全部 INCLUDE_* 子项，
# 故无论"注释行/不存在"都要兜底写入 =y。
# 只要 feed 已接入(见 diy-passwall-pre.sh)、make defconfig 时符号存在，
# x86_64 下 xray/sing-box/geoview/smartdns 等核心子项由 Makefile 的 default y 自动收敛。
if grep -q '^CONFIG_PACKAGE_luci-app-passwall=' .config; then
    sed -i 's|^CONFIG_PACKAGE_luci-app-passwall=.*|CONFIG_PACKAGE_luci-app-passwall=y|' .config
    echo "--> 已将 luci-app-passwall 置为 =y"
elif grep -q '^# CONFIG_PACKAGE_luci-app-passwall is not set' .config; then
    sed -i 's|^# CONFIG_PACKAGE_luci-app-passwall is not set|CONFIG_PACKAGE_luci-app-passwall=y|' .config
    echo "--> 已启用 luci-app-passwall（原为 not set）"
else
    echo 'CONFIG_PACKAGE_luci-app-passwall=y' >> .config
    echo "--> 主包行不存在，已追加 CONFIG_PACKAGE_luci-app-passwall=y"
fi

# 显式打开核心子项（新版 full.config 把这些符号全删了，不写则靠 Makefile default y 兜底；
# 显式写入可确保联网所需核心与旧版功能一致）。符号名取自当前 passwall Makefile。
# 透明代理选用 nftables 版（本 builder 用 firewall4）。
for sub in \
    Nftables_Transparent_Proxy \
    INCLUDE_Geoview INCLUDE_SmartDNS INCLUDE_Haproxy \
    INCLUDE_Shadowsocks_Rust_Client INCLUDE_ShadowsocksR_Libev_Client \
    INCLUDE_Simple_Obfs INCLUDE_SingBox INCLUDE_V2ray_Plugin INCLUDE_Xray; do
    key="CONFIG_PACKAGE_luci-app-passwall_${sub}"
    if grep -q "^# ${key} is not set" .config; then
        sed -i "s|^# ${key} is not set|${key}=y|" .config
    elif ! grep -q "^${key}=" .config; then
        echo "${key}=y" >> .config
    fi
    echo "--> 子项 ${sub}=y"
done

# ---------- 2. 关闭 Docker（保留 FUSE）----------
# 需要关闭的 7 项；kmod-fuse / libfuse3 / fuse3-utils 保留不动。
for p in containerd docker docker-compose dockerd runc luci-app-dockerman luci-i18n-dockerman-zh-cn; do
    if grep -q "^CONFIG_PACKAGE_${p}=y" .config; then
        sed -i "s|^CONFIG_PACKAGE_${p}=y|# CONFIG_PACKAGE_${p} is not set|" .config
        echo "--> 已关闭 CONFIG_PACKAGE_${p}"
    fi
done

# ---------- 3. v2ray-geodata 双源冲突 ----------
# diy-part1.sh 在 package/custom-apps/v2ray-geodata 放了带时间戳补丁的 custom 版，
# passwall_packages feed 也提供同名包。feeds install 后会出现两个软链，
# 编译期 menuconfig/scan 会报 duplicate。保留 custom 版（作者特意打的补丁），
# 删除 passwall feed 下 installed 的软链。
PW_GEO_LINK="package/feeds/passwall_packages/v2ray-geodata"
if [ -L "$PW_GEO_LINK" ] || [ -d "$PW_GEO_LINK" ]; then
    rm -rf "$PW_GEO_LINK"
    echo "--> 已移除 ${PW_GEO_LINK}，保留 custom-apps 的补丁版 geodata"
fi

# ---------- 4. 扩容 overlay 到 2GB ----------
# full.config 中该行为: CONFIG_TARGET_ROOTFS_PARTSIZE=1024
# 改成 2048 后 rootfs 分区约 2GB，overlay 可用约 1.9GB；镜像文件涨到约 2.1GB。
if grep -q '^CONFIG_TARGET_ROOTFS_PARTSIZE=' .config; then
    sed -i -E 's|^CONFIG_TARGET_ROOTFS_PARTSIZE=.*|CONFIG_TARGET_ROOTFS_PARTSIZE=2048|' .config
    echo "--> 已扩容 rootfs 分区到 2048 MiB（overlay 约 1.9GB）"
else
    echo "--> [WARN] 未找到 CONFIG_TARGET_ROOTFS_PARTSIZE，跳过扩容（请手动确认 full.config）"
fi

# ---------- 5. 附加实用插件（旁路由场景）----------
# Lucky 全家桶 + OpenClash + 6 个未被 Lucky 覆盖的实用插件。
# 说明：lucky/luci-app-lucky/luci-app-openclash 的符号来自外部 feed
#       (diy-lucky.sh / diy-openclash.sh)，make defconfig 时才进入 Kconfig 树；
#       此处先写好 =y 即可。i18n 由各自构建系统自动生成，无需单独写。
for p in \
    lucky luci-app-lucky luci-app-openclash \
    luci-app-nlbwmon luci-app-watchcat luci-app-arpbind \
    luci-app-vnstat2 luci-app-filebrowser luci-app-banip; do
    key="CONFIG_PACKAGE_${p}"
    if grep -q "^# ${key} is not set" .config; then
        sed -i "s|^# ${key} is not set|${key}=y|" .config
        echo "--> 已启用 ${p}"
    elif grep -q "^${key}=" .config; then
        echo "--> ${p} 已是 $(grep -m1 "^${key}=" .config)"
    else
        # lucky 符号来自外部 feed，full.config 里没有；直接追加
        echo "${key}=y" >> .config
        echo "--> 已追加 ${key}=y（外部 feed 包）"
    fi
done

# ---------- 6. OpenClash 运行依赖 ----------
# OpenClash 的 ruby/bash/ruby-yaml 在 full.config 里是 not set 或缺失；
# 虽然 Makefile DEPENDS 会让 defconfig 自动收敛，这里显式打开以防遗漏。
for p in bash ruby ruby-yaml; do
    key="CONFIG_PACKAGE_${p}"
    if grep -q "^# ${key} is not set" .config; then
        sed -i "s|^# ${key} is not set|${key}=y|" .config
        echo "--> 已启用 OpenClash 依赖 ${p}"
    elif grep -q "^${key}=" .config; then
        echo "--> 依赖 ${p} 已是 $(grep -m1 "^${key}=" .config)"
    else
        echo "${key}=y" >> .config
        echo "--> 已追加依赖 ${key}=y"
    fi
done

# ---------- 7. 启用 ccache（配合 workflow 缓存实现二次编译加速）----------
# ImmortalWrt 25.12: config CCACHE 定义在 Config-devel.in，bool "Use ccache" if DEVEL，
# 直接写 =y 会被 defconfig 保留。缓存目录默认 $TOPDIR/.ccache = /workdir/openwrt/.ccache，
# CCACHE_BASEDIR=$(TOPDIR) 且 COMPILERCHECK 不含时间戳 → 跨构建命中稳定。
# 必须在这里(defconfig 之前)开启；缓存持久化由 workflow 的 actions/cache 步骤负责。
if grep -q '^# CONFIG_CCACHE is not set' .config; then
    sed -i 's|^# CONFIG_CCACHE is not set|CONFIG_CCACHE=y|' .config
    echo "--> 已启用 CONFIG_CCACHE（加速二次编译）"
elif grep -q '^CONFIG_CCACHE=' .config; then
    sed -i -E 's|^CONFIG_CCACHE=.*|CONFIG_CCACHE=y|' .config
    echo "--> 已确认 CONFIG_CCACHE=y"
else
    echo 'CONFIG_CCACHE=y' >> .config
    echo "--> 已追加 CONFIG_CCACHE=y（加速二次编译）"
fi

# ---------- 8. [方式 A] 让 xray-core 单包使用 Go 1.27 工具链 ----------
# 现象：make 编译 passwall_packages/xray-core 时报错
#   "go: ../../go.mod requires go >= 1.27 (running go 1.26.12; GOTOOLCHAIN=local)"
#   → make[3] Error 1 → 整个 world 编译 exit 2 失败。
# 根因：xray-core 从 26.9.9 起 go.mod 要求 Go 1.27，而本 builder 默认 Go 1.26
#   且 GOTOOLCHAIN=local（不允许临时下载 1.27 工具链）。
# 原理（feeds/packages/lang/golang/golang-values.mk）：
#   GO_HOST_VERSION := $(patsubst golang%/host,%,$(filter golang%/host,$(PKG_BUILD_DEPENDS)))
#   即每个 Go 包的工具链版本由它自己 PKG_BUILD_DEPENDS 里的 golangX/host 决定，
#   golang-package.mk 据此把 PATH 指向 lib/go-$(GO_HOST_VERSION)/bin。
# 做法：把 xray-core 的 golang/host 改为 golang1.27/host。于是只有 xray-core
#   触发 golang1.27/host 工具链并用 1.27 编译；其他 Go 包仍用默认 1.26，
#   底座不动，已缓存的其他包 ccache 命中不受影响。
# 版本/哈希不写死：保留 feed 自带的最新 xray-core（当前 26.11.9），随 feed 升级。
# golang1.27（1.27.5）已在 ImmortalWrt 25.12 的 packages feed 中，无需额外加源。
XRAY_MK="feeds/passwall_packages/xray-core/Makefile"
if [ -f "$XRAY_MK" ]; then
    if grep -q 'golang1.27/host' "$XRAY_MK"; then
        echo "--> xray-core 已使用 golang1.27/host，无需改动"
    elif grep -q 'golang/host' "$XRAY_MK"; then
        sed -i 's|golang/host|golang1.27/host|' "$XRAY_MK"
        echo "--> 已将 xray-core 切换为 golang1.27/host（单包用 Go 1.27；版本随 feed 最新）"
    else
        echo "--> [WARN] xray-core Makefile 中未找到 golang/host，请人工检查 PKG_BUILD_DEPENDS 行"
    fi
else
    echo "--> [WARN] 未找到 ${XRAY_MK}（passwall feed 可能未安装），跳过 Go 工具链切换"
    echo "-->       若编译时报 go>=1.27 错误，请确认 diy-passwall-pre.sh 已接入 feed"
fi

echo "--> patch-config.sh 完成"
