#!/bin/bash
# ==============================================================================
# patch-config-modeB.sh — 在 make defconfig 之前修改 .config：
# 【方式 B：全局把默认 Go 从 1.26 升到 1.27，与方式 A 二选一，不要同时用】
#   1) 打开 luci-app-passwall 主包（full.config 里默认是 not set，子项已预留）
#   2) 关闭 Docker 相关 7 个包（保留 FUSE 3 项，按用户选择）
#   3) 处理 v2ray-geodata 双源冲突
#   4) 扩容 overlay：CONFIG_TARGET_ROOTFS_PARTSIZE 1024 -> 2048（2GB）
#   7) 启用 ccache：CONFIG_CCACHE=y（配合 workflow 的 actions/cache 缓存加速二次编译）
#   8) [方式 B] 全局把默认 Go 工具链从 1.26 升到 1.27：
#      xray-core 新版 go.mod 要求 Go 1.27，本 builder 默认 Go 1.26 会编译失败；
#      改 feeds/packages/lang/golang/golang-values.mk 的 GO_DEFAULT_VERSION:=1.27，
#      所有写 golang/host 的包（含 xray-core）自动切到 1.27。
#      影响面大：全部 Go 包重编、ccache 失效一轮；优势是一次到位、以后不需逐包处理。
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

# ---------- 5b. VMware Tools（ESXi 虚拟机 guest 用）----------
# open-vm-tools 来自官方 packages feed (utils/open-vm-tools)，@TARGET_x86，
# 纯用户态(--without-kernel-modules)，提供 ESXi 心跳/时间同步/优雅关机，
# 装后 ESXi 不再提示"未安装 VMware Tools"。
# 服务 vmtoolsd 是否开机自启由 diy-vmtools.sh 注入的 uci-defaults 按环境决定
# （仅检测在 VMware guest 内才 enable，避免物理机/PVE 下空转）。
if grep -q '^# CONFIG_PACKAGE_open-vm-tools is not set' .config; then
    sed -i 's|^# CONFIG_PACKAGE_open-vm-tools is not set|CONFIG_PACKAGE_open-vm-tools=y|' .config
    echo "--> 已启用 open-vm-tools（VMware Tools）"
elif grep -q '^CONFIG_PACKAGE_open-vm-tools=' .config; then
    sed -i -E 's|^CONFIG_PACKAGE_open-vm-tools=.*|CONFIG_PACKAGE_open-vm-tools=y|' .config
    echo "--> 已确认 CONFIG_PACKAGE_open-vm-tools=y"
else
    echo 'CONFIG_PACKAGE_open-vm-tools=y' >> .config
    echo "--> 已追加 CONFIG_PACKAGE_open-vm-tools=y"
fi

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

# ---------- 8. [方式 B] 全局把默认 Go 工具链升到 1.27 ----------
# 现象：make 编译 passwall_packages/xray-core 时报错
#   "go: ../../go.mod requires go >= 1.27 (running go 1.26.12; GOTOOLCHAIN=local)"
#   → make[3] Error 1 → 整个 world 编译 exit 2 失败。
# 根因：xray-core 从 26.9.9 起 go.mod 要求 Go 1.27，而 ImmortalWrt 25.12 的
#   packages feed 里 GO_DEFAULT_VERSION:=1.26，且 GOTOOLCHAIN=local（不临时下载新工具链）。
# 原理（已核实 25.12 分支源码）：
#   - feeds/packages/lang/golang/golang-values.mk: GO_DEFAULT_VERSION:=1.26
#   - 默认 golang 包是 dummy：PKG_VERSION:=$(GO_DEFAULT_VERSION)，
#     HOST_BUILD_DEPENDS:=golang$(PKG_VERSION)/host
#   所有写 PKG_BUILD_DEPENDS:=golang/host 的包都走这个默认版本。
# 做法：把 GO_DEFAULT_VERSION 改为 1.27。于是全部 Go 包（含 xray-core）
#   都通过 golang/host → golang1.27/host 用 1.27 编译，一次到位。
# golang1.27（1.27.5）已在 25.12 的 packages feed 中，无需额外加源。
# 代价：所有 Go 包工具链变了 → 首次全量重编、之前的编译缓存会失效一轮。
# 注意：直接改 feeds 源目录 Makefile（不是 package/feeds 软链），编译读的是源目录；
#   每次 feeds update 会重新拉取，但本脚本在 defconfig 前、download 前执行，幂等。
GO_VALUES="feeds/packages/lang/golang/golang-values.mk"
if [ -f "$GO_VALUES" ]; then
    if grep -q '^GO_DEFAULT_VERSION:=1.27' "$GO_VALUES"; then
        echo "--> GO_DEFAULT_VERSION 已是 1.27，无需改动"
    elif grep -q '^GO_DEFAULT_VERSION:=' "$GO_VALUES"; then
        cur_go=$(grep -m1 '^GO_DEFAULT_VERSION:=' "$GO_VALUES" | sed 's/.*:=//')
        sed -i 's|^GO_DEFAULT_VERSION:=.*|GO_DEFAULT_VERSION:=1.27|' "$GO_VALUES"
        echo "--> 已将 GO_DEFAULT_VERSION ${cur_go} 全局升到 1.27（所有 golang/host 包生效）"
    else
        echo "--> [WARN] ${GO_VALUES} 中未找到 GO_DEFAULT_VERSION 行，请人工检查"
    fi
else
    echo "--> [WARN] 未找到 ${GO_VALUES}（packages feed 可能未安装），跳过 Go 版本升级"
    echo "-->       若编译时报 go>=1.27 错误，请确认 packages feed 已正常 update/install"
fi

echo "--> patch-config.sh 完成"
