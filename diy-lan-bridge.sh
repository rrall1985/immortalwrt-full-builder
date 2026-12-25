#!/bin/bash
# ==============================================================================
# diy-lan-bridge.sh — 让固件 LAN 接口默认且强制使用网桥 br-lan（桥接 eth0）
# 适配仓库: rrall1985/immortalwrt-full-builder (ImmortalWrt 25.12 x86_64)
#
# 双保险机制（sysupgrade 保留配置后也能强制纠正 LAN = br-lan）：
#   1) files/usr/bin/lan-br-ensure  —— 幂等纠正逻辑，集中在一处
#   2) files/etc/init.d/lan-br-guard —— 开机自检服务，START=19 早于 network(20)，
#      每次开机在 network 启动前强制纠正（即使 uci-defaults 未跑或用户手动改回 eth0）
#   3) files/etc/uci-defaults/99-lan-bridge —— 首启/sysupgrade 后立即纠正 + enable 自检服务
#      （OpenWrt sysupgrade 保留配置后，新镜像自带的 uci-defaults 会在配置恢复后重跑，
#        故此处可再次确保服务处于 enabled 状态，形成闭环）
#
# 调用位置: 在 diy-openbox.sh 之后、make download 之前执行（见 workflow）。
# ==============================================================================
set -e

mkdir -p files/usr/bin files/etc/init.d files/etc/uci-defaults

# ---------- 1. 核心纠正逻辑（幂等，可重复调用）----------
cat > files/usr/bin/lan-br-ensure <<'EOF'
#!/bin/sh
# 确保 LAN 默认使用 br-lan 网桥（桥接 eth0），保留 IP / IPv6 / 网关等其余配置。
# 已是 br-lan 且网桥含 eth0 时不做任何改动（幂等、零开销）。

# 0. 没有 lan 接口则跳过（异常配置保护）
[ -n "$(uci -q get network.lan)" ] || exit 0

# 1. 查找是否已存在 name=br-lan 且 type=bridge 的 device 段
br_sect=""
for s in $(uci -q show network | sed -n 's/^network\.\([^.]*\)\.name=br-lan$/\1/p'); do
    if [ "$(uci -q get "network.$s.type")" = "bridge" ]; then
        br_sect="$s"
        break
    fi
done

if [ -n "$br_sect" ]; then
    # 已有 br-lan 网桥，确保 eth0 在 ports 中（去重）
    has_eth0=0
    for p in $(uci -q get "network.$br_sect.ports"); do
        [ "$p" = "eth0" ] && has_eth0=1 && break
    done
    [ "$has_eth0" -eq 0 ] && uci -q add_list "network.$br_sect.ports=eth0"
else
    # 无 br-lan 网桥则新建一个匿名 device 段
    br_sect="$(uci add network device)"
    uci set "network.$br_sect.name=br-lan"
    uci set "network.$br_sect.type=bridge"
    uci add_list "network.$br_sect.ports=eth0"
fi

# 2. LAN 接口指向 br-lan（仅当与当前值不同才 commit，避免无谓写入）
if [ "$(uci -q get network.lan.device)" != "br-lan" ]; then
    uci set network.lan.device='br-lan'
    uci commit network
fi
exit 0
EOF
chmod 755 files/usr/bin/lan-br-ensure

# ---------- 2. 每次开机自检服务（早于 network 启动）----------
cat > files/etc/init.d/lan-br-guard <<'EOF'
#!/bin/sh /etc/rc.common
# 开机自检：在 network 启动前强制保证 LAN = br-lan（桥接 eth0）。
# 若需临时改用 eth0 直连，可先 `/etc/init.d/lan-br-guard disable`。
START=19
STOP=99

boot() {
    /usr/bin/lan-br-ensure
}

start() {
    /usr/bin/lan-br-ensure
}
EOF
chmod 755 files/etc/init.d/lan-br-guard

# ---------- 3. 首启 / sysupgrade 后纠正并 enable 自检服务 ----------
cat > files/etc/uci-defaults/99-lan-bridge <<'EOF'
#!/bin/sh
/usr/bin/lan-br-ensure
/etc/init.d/lan-br-guard enable >/dev/null 2>&1
exit 0
EOF
chmod 755 files/etc/uci-defaults/99-lan-bridge

echo "--> 已注入 LAN br-lan 双保险："
echo "    files/usr/bin/lan-br-ensure（幂等纠正逻辑）"
echo "    files/etc/init.d/lan-br-guard（开机自检，START=19）"
echo "    files/etc/uci-defaults/99-lan-bridge（首启/sysupgrade 纠正 + enable）"
