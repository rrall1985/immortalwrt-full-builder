#!/bin/bash
# ==============================================================================
# diy-vmtools.sh — 让 VMware Tools (open-vm-tools) 仅在 ESXi 虚拟机内自启
# 适配仓库: rrall1985/immortalwrt-full-builder (ImmortalWrt 25.12 x86_64)
# 原理: open-vm-tools 包自带 /etc/init.d/vmtoolsd (START=10, procd)，
#       但不含 uci-defaults，默认不会 enable。本脚本注入首启脚本，
#       用 /bin/vmware-checkvm 判断当前是否运行在 VMware guest 内：
#         - 是 → enable + start vmtoolsd（ESXi 识别到 VMware Tools，消除告警）
#         - 否（物理机 / PVE / 其他虚拟化）→ 不启用，避免 procd respawn 空转
#       uci-defaults 在首启/sysupgrade 后执行，执行成功自删，不残留。
# 依赖: patch-config.sh 已勾选 CONFIG_PACKAGE_open-vm-tools=y
# 调用位置: 在 diy-lan-bridge.sh 之后、make download 之前执行（见 workflow）。
# ==============================================================================
set -e

mkdir -p files/etc/uci-defaults

cat > files/etc/uci-defaults/97-vmtools <<'EOF'
#!/bin/sh
# 仅在 VMware 虚拟机内启用 open-vm-tools；物理机 / PVE 下跳过。
if [ -x /bin/vmware-checkvm ] && /bin/vmware-checkvm >/dev/null 2>&1; then
    /etc/init.d/vmtoolsd enable >/dev/null 2>&1
    /etc/init.d/vmtoolsd start  >/dev/null 2>&1
fi
exit 0
EOF

chmod 755 files/etc/uci-defaults/97-vmtools

echo "--> 已注入 files/etc/uci-defaults/97-vmtools：VMware 环境自动启用 vmtoolsd"
