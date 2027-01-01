#!/bin/sh
# romupgrade — ImmortalWrt ROM 在线升级 (rrall 自研, 移植自 lenyu Check_Update 思路)
# 用法: romupgrade.sh check | upgrade [--force]
# check: 输出 current/latest/has_update; upgrade: 下载最新 Release 固件,
#        SHA256 校验通过后 sysupgrade (默认保留配置, UCI keep_config=0 则不保留)
REPO="rrall1985/immortalwrt-full-builder"
LOG="/tmp/romupgrade.log"
LOCK="/tmp/romupgrade.lock"

log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; logger -t romupgrade "$*"; }

current_version() {
	if [ -f /etc/rrall_version ]; then cat /etc/rrall_version; else echo "unknown"; fi
}

latest_tag() {
	# 走 releases/latest 重定向, 不用 GitHub API (免限流)
	curl -fsSI -m 20 "https://github.com/${REPO}/releases/latest" 2>/dev/null \
		| grep -i '^location:' | tail -1 | tr -d '\r' | sed -n 's|.*/tag/||p'
}

# tag 形如 ImmortalWrt-Full-25.12-20270102-1145, 取日期段比较
tag_date() { echo "$1" | sed -n 's/.*-\([0-9]\{8\}\)-[0-9]\{4\}$/\1/p'; }

do_check() {
	cur="$(current_version)"
	latest="$(latest_tag)"
	if [ -z "$latest" ]; then
		echo "current=$cur"
		echo "latest="
		echo "has_update=unknown"
		echo "error=无法获取云端版本, 请检查网络"
		return 1
	fi
	cur_date="$(tag_date "$cur")"
	[ -n "$cur_date" ] || cur_date="$(echo "$cur" | cut -c1-8)"
	latest_date="$(tag_date "$latest")"
	has=0
	if [ -n "$latest_date" ] && [ -n "$cur_date" ] && [ "$latest_date" -gt "$cur_date" ] 2>/dev/null; then
		has=1
	fi
	echo "current=$cur"
	echo "latest=$latest"
	echo "has_update=$has"
}

do_upgrade() {
	force=0
	[ "$1" = "--force" ] && force=1
	if [ -e "$LOCK" ]; then log "已有升级进程在运行, 退出"; return 1; fi
	touch "$LOCK"
	trap 'rm -f "$LOCK"' EXIT INT TERM

	latest="$(latest_tag)"
	if [ -z "$latest" ]; then log "获取云端版本失败, 中止"; return 1; fi
	cur="$(current_version)"
	cur_date="$(tag_date "$cur")"; [ -n "$cur_date" ] || cur_date="$(echo "$cur" | cut -c1-8)"
	latest_date="$(tag_date "$latest")"
	if [ "$force" -eq 0 ] && [ -n "$latest_date" ] && [ -n "$cur_date" ] && [ "$latest_date" -le "$cur_date" ] 2>/dev/null; then
		log "当前已是最新 ($cur), 云端 $latest, 不升级"
		return 0
	fi

	if [ -d /sys/firmware/efi ]; then
		asset="immortalwrt-x86-64-generic-squashfs-combined-efi.img.gz"
	else
		asset="immortalwrt-x86-64-generic-squashfs-combined.img.gz"
	fi
	base="https://github.com/${REPO}/releases/download/${latest}"
	log "开始升级: $cur -> $latest ($asset)"

	# /tmp 空间检查 (固件约 150MB 量级, 预留 400MB)
	avail_kb="$(df -k /tmp | awk 'NR==2{print $4}')"
	if [ -n "$avail_kb" ] && [ "$avail_kb" -lt 409600 ]; then
		log "/tmp 空间不足 (${avail_kb}KB), 中止"; return 1
	fi

	rm -f "/tmp/$asset" /tmp/sha256sums.txt
	if ! curl -fL --connect-timeout 20 --retry 3 --retry-delay 2 -o "/tmp/$asset" "$base/$asset"; then
		log "固件下载失败, 中止"; return 1
	fi
	if ! curl -fL --connect-timeout 20 --retry 3 --retry-delay 2 -o /tmp/sha256sums.txt "$base/sha256sums.txt"; then
		log "校验文件下载失败, 中止"; return 1
	fi
	if ! ( cd /tmp && grep " ${asset}\$" sha256sums.txt | sha256sum -c - ); then
		log "SHA256 校验失败, 中止升级 (绝不刷坏包)"; return 1
	fi
	log "SHA256 校验通过"

	keep="$(uci -q get romupgrade.main.keep_config)"
	if [ "$keep" = "0" ]; then
		log "不保留配置升级, 系统即将重启..."
		sysupgrade -n "/tmp/$asset"
	else
		log "保留配置升级, 系统即将重启..."
		sysupgrade "/tmp/$asset"
	fi
}

case "$1" in
	check) do_check ;;
	upgrade) shift; do_upgrade "$@" ;;
	*) echo "usage: $0 check|upgrade [--force]"; exit 1 ;;
esac
