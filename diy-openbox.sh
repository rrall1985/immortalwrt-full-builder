#!/bin/bash
# ==============================================================================
# diy-openbox.sh — 把 Open-Box 预装进 ImmortalWrt 25.12 (x86_64) 固件
# 适配仓库: rrall1985/immortalwrt-full-builder
# 原理: Open-Box 自有程序为闭源二进制，无法从源码编译；
#       本脚本在编译期从官方 Release 拉取 x64 完整包，按 install.sh 的布局
#       铺进构建树 files/ 覆盖层，编译后随 rootfs 一起固化进固件。
# 调用位置: 在 diy-part2.sh 之后、make download 之前执行（见 workflow 片段）。
# ==============================================================================
set -e

# ---------- 可配置 ----------
# 默认走 GitHub 的 releases/latest/download 固定端点，自动跟随官方最新版，
# 不再写死版本号（官方会清理旧版资产，写死版本迟早 404）。
# 如需锁定某个版本，可给 workflow 传环境变量 OPENBOX_VERSION=v0.1.526 覆盖。
OPENBOX_VERSION="${OPENBOX_VERSION:-latest}"
REPO="liandu2024/Open-Box"
ARCH="x64"                       # 本 builder 固定 x86_64；arm64 机器改成 arm64
PANEL_PORT="${PANEL_PORT:-3036}"
# -----------------------------

PKG="open-box-linux-${ARCH}.tar.gz"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 1. 确定下载基址：
#    - 未指定版本 / latest → releases/latest/download（github 自动重定向到最新 tag，
#      不依赖 API、不受限流影响、无需解析版本号，最稳）
#    - 指定了具体版本 → releases/download/<版本>（便于锁版/回滚）
if [ -n "${OPENBOX_VERSION}" ] && [ "${OPENBOX_VERSION}" != "latest" ]; then
    BASE="https://github.com/${REPO}/releases/download/${OPENBOX_VERSION}"
    DISPLAY_VER="${OPENBOX_VERSION}"
else
    BASE="https://github.com/${REPO}/releases/latest/download"
    # 仅用于日志显示实际版本号；解析失败也不影响下载（容错，不作为失败点）
    DETECTED_VER="$(curl -fsSI -m 20 "https://github.com/${REPO}/releases/latest" \
                    | grep -i '^location:' | tail -1 | tr -d '\r' \
                    | sed -n 's|.*/tag/||p' || true)"
    DISPLAY_VER="${DETECTED_VER:-latest}"
fi

echo "=================================================="
echo "--> 注入 Open-Box ${DISPLAY_VER} (${ARCH}) 到固件"
echo "=================================================="

# 2. 下载官方完整包 + 校验（失败即中止，避免把坏二进制固化进固件）
echo "--> 下载 ${PKG} (~57MB) 来自 ${BASE} ..."
curl -fL --connect-timeout 20 --retry 3 --retry-delay 2 -o "$TMP/$PKG" "$BASE/$PKG"
curl -fL --connect-timeout 20 --retry 3 --retry-delay 2 -o "$TMP/$PKG.sha256" "$BASE/$PKG.sha256"
( cd "$TMP" && sha256sum -c "$PKG.sha256" )

# 3. 解包并铺到 /opt/open-box（与官方 install.sh 的 INSTALL_ROOT 一致）
ROOT="files/opt/open-box"
mkdir -p "$ROOT"
tar -xzf "$TMP/$PKG" -C "$ROOT"

# 4. 校验包内关键路径（新版若改目录结构，这里给出清晰报错，避免 install 静默失败）
for p in \
    "openwrt/initd/openbox" \
    "openwrt/initd/openbox-panel" \
    "openwrt/luci/root/usr/share/luci/menu.d/luci-app-openbox.json" \
    "openwrt/luci/root/usr/share/rpcd/acl.d/luci-app-openbox.json" \
    "openwrt/luci/htdocs/luci-static/resources/view/openbox/main.js" \
    "openwrt/luci/root/usr/lib/lua/luci/controller/openbox_compat.lua" \
    "openwrt/bin/open-box"; do
    if [ ! -f "$ROOT/$p" ]; then
        echo "--> [ERROR] 新版包内缺少必需文件: $p（官方可能调整了目录结构，请检查 ${DISPLAY_VER}）"
        exit 1
    fi
done

# 5. 系统级入口文件（照搬 install.sh 的复制动作）
mkdir -p files/etc/init.d \
         files/usr/share/luci/menu.d \
         files/usr/share/rpcd/acl.d \
         files/www/luci-static/resources/view/openbox \
         files/usr/lib/lua/luci/controller

install -m 755 "$ROOT/openwrt/initd/openbox"        files/etc/init.d/openbox
install -m 755 "$ROOT/openwrt/initd/openbox-panel"  files/etc/init.d/openbox-panel
install -m 644 "$ROOT/openwrt/luci/root/usr/share/luci/menu.d/luci-app-openbox.json" \
               files/usr/share/luci/menu.d/luci-app-openbox.json
install -m 644 "$ROOT/openwrt/luci/root/usr/share/rpcd/acl.d/luci-app-openbox.json" \
               files/usr/share/rpcd/acl.d/luci-app-openbox.json
install -m 644 "$ROOT/openwrt/luci/htdocs/luci-static/resources/view/openbox/main.js" \
               files/www/luci-static/resources/view/openbox/main.js
install -m 644 "$ROOT/openwrt/luci/root/usr/lib/lua/luci/controller/openbox_compat.lua" \
               files/usr/lib/lua/luci/controller/openbox_compat.lua

# 6. 命令行工具软链：/usr/bin/open-box -> /opt/open-box/openwrt/bin/open-box
mkdir -p files/usr/bin
ln -sf /opt/open-box/openwrt/bin/open-box files/usr/bin/open-box

# 7. 面板端口：写入 data/panel-port（init 脚本读取它；老版本无文件时默认 2026）
mkdir -p "$ROOT/data" files/etc/uci-defaults
echo "$PANEL_PORT" > "$ROOT/data/panel-port"

# 8. 首次开机自启:enable 面板服务即可。
#    内核服务 openbox 故意不 enable —— 需在面板里填好订阅/节点后再由面板启动，
#    这与官方 install.sh 的行为一致（只 enable/start openbox-panel）。
#    files/ 覆盖层里的 init 脚本默认不会自动 enable，用 uci-defaults 在首启时 enable。
cat > files/etc/uci-defaults/98-openbox <<'EOF'
#!/bin/sh
/etc/init.d/openbox-panel enable >/dev/null 2>&1
/etc/init.d/openbox-panel start  >/dev/null 2>&1
# 自愈双保险：确保 /etc/sysupgrade.conf 含 /opt/open-box/data。
# /etc/sysupgrade.conf 位于 /etc 下，会随 sysupgrade 默认保留；
# 一旦写入，后续每次升级都多一层纯路径保留兜底，即便 keep.d 异常也不丢配置。
grep -qxF '/opt/open-box/data' /etc/sysupgrade.conf 2>/dev/null || \
    echo '/opt/open-box/data' >> /etc/sysupgrade.conf
exit 0
EOF
chmod 755 files/etc/uci-defaults/98-openbox

# 9. sysupgrade 保留：升级固件时自动保留 /opt/open-box/data 配置，
#    避免每次更新固件后 Open-Box 的订阅、节点、面板设置都丢失。
#    注意：/lib/upgrade/keep.d/* 是【纯文本路径列表】（每行一个路径），
#    由 /sbin/sysupgrade 的 list_static_conffiles 用 sed 读取后传给 find，
#    ★不是可执行脚本★。写成 #!/bin/sh + echo 会导致路径不被识别、升级必丢配置。
mkdir -p files/lib/upgrade/keep.d
cat > files/lib/upgrade/keep.d/openbox <<'EOF'
/opt/open-box/data
EOF
chmod 644 files/lib/upgrade/keep.d/openbox

echo "--> Open-Box ${DISPLAY_VER} 已铺入 files/ 覆盖层，将随固件固化。"
echo "--> 面板端口: ${PANEL_PORT}；首次进面板设置密码与订阅。"
echo "--> 已注入 sysupgrade 保留规则：/opt/open-box/data 将在升级时保留。"
