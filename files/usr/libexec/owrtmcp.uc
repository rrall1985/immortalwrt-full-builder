#!/usr/bin/ucode
// owrtmcp — ImmortalWrt/OpenWrt MCP server (rrall 自研, 仿 ikuaimcp)
// 零新增依赖: ucode + socket/fs 模块 (固件自带 ucode-mod-socket/fs)
// 协议: MCP JSON-RPC over HTTP, POST /mcp, Bearer token 鉴权
// 配置: /etc/config/owrtmcp (LuCI: 服务 -> Muse MCP)
// 安全: 默认禁用; token 为空拒绝启动; 写工具需 allow_write=1 且 confirm=true; 全程审计
'use strict';

import * as socket from 'socket';
import * as fs from 'fs';

const VERSION = '1.0.0';
const AUDIT = '/tmp/owrtmcp-audit.log';

// ---------- 配置 ----------
function load_config() {
	let cfg = { enabled: '0', port: '18089', token: '', allow_write: '0', bind: '0.0.0.0' };
	let text = fs.readfile('/etc/config/owrtmcp');
	if (text) {
		for (let line in split(text, '\n')) {
			let m = match(line, /^\s*option\s+(\S+)\s+'([^']*)'/);
			if (m && cfg[m[1]] != null)
				cfg[m[1]] = m[2];
		}
	}
	// 环境变量覆盖 (本地测试 / 调试)
	if (getenv('OWRTMCP_PORT')) cfg.port = getenv('OWRTMCP_PORT');
	if (getenv('OWRTMCP_TOKEN')) cfg.token = getenv('OWRTMCP_TOKEN');
	if (getenv('OWRTMCP_BIND')) cfg.bind = getenv('OWRTMCP_BIND');
	if (getenv('OWRTMCP_ALLOW_WRITE')) cfg.allow_write = getenv('OWRTMCP_ALLOW_WRITE');
	if (getenv('OWRTMCP_ENABLED')) cfg.enabled = getenv('OWRTMCP_ENABLED');
	return cfg;
}

let CFG = load_config();

// ---------- 工具函数 ----------
function now_str() {
	let t = localtime(time());
	return sprintf('%04d-%02d-%02d %02d:%02d:%02d', t.year, t.mon, t.mday, t.hour, t.min, t.sec);
}

function audit(msg) {
	let line = now_str() + ' ' + msg + '\n';
	let f = fs.open(AUDIT, 'a');
	if (f) { f.write(line); f.close(); }
}

function sq(s) { // shell 单引号转义
	return "'" + replace('' + s, "'", "'\\''") + "'";
}

function run(cmd, cap) {
	let p = fs.popen(cmd + ' 2>&1');
	if (!p) return '';
	let out = p.read('all') || '';
	p.close();
	cap = cap || 60000;
	if (length(out) > cap)
		out = substr(out, 0, cap) + '\n...[truncated]';
	return trim(out);
}

function read_trim(path) {
	let t = fs.readfile(path);
	return t ? trim(t) : '';
}

function redact(text) {
	// 遮蔽 uci 输出里的敏感值
	text = replace(text, /(token|password|passwd|secret|private_key|psk|key)='[^']*'/gi, "$1='***'");
	return text;
}

// ---------- 只读工具 ----------
function tool_system_status() {
	return {
		version: VERSION,
		hostname: read_trim('/proc/sys/kernel/hostname'),
		board: run('ubus call system board 2>/dev/null || cat /etc/openwrt_release'),
		info: run('ubus call system info 2>/dev/null'),
		uptime: read_trim('/proc/uptime'),
		loadavg: read_trim('/proc/loadavg'),
		meminfo: run("grep -E 'MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapTotal|SwapFree' /proc/meminfo"),
		df: run('df -h / /overlay /tmp 2>/dev/null'),
		kernel: run('uname -a'),
	};
}

function tool_network_status() {
	return {
		interfaces: run('ubus call network.interface dump 2>/dev/null', 30000),
		ip_addr: run('ip -brief addr'),
		ip_route: run('ip route'),
		ip6_route: run('ip -6 route 2>/dev/null | head -n 30'),
		dns: read_trim('/etc/resolv.conf'),
	};
}

function tool_clients() {
	return {
		dhcp_leases: read_trim('/tmp/dhcp.leases'),
		arp: run('ip neigh'),
	};
}

function tool_routes() {
	return {
		ipv4: run('ip route'),
		ipv6: run('ip -6 route 2>/dev/null | head -n 50'),
		rules: run('ip rule'),
	};
}

function tool_logs(args) {
	let lines = int(args?.lines || 200);
	if (lines < 10) lines = 10;
	if (lines > 2000) lines = 2000;
	let filter = args?.filter || '';
	let cmd = 'logread | tail -n ' + lines;
	if (filter)
		cmd = 'logread | grep -i ' + sq(filter) + ' | tail -n ' + lines;
	return { log: run(cmd, 80000) };
}

const KNOWN_SERVICES = [
	'network', 'dnsmasq', 'odhcpd', 'firewall', 'dropbear', 'uhttpd', 'rpcd',
	'passwall', 'passwall_server', 'openclash', 'lucky', 'openbox-panel',
	'owrtmcp', 'ttyd', 'cron', 'sysntpd', 'vmtoolsd', 'lan-br-guard',
];

function service_state(name) {
	let exists = fs.access('/etc/init.d/' + name, 'x') || fs.stat('/etc/init.d/' + name);
	if (!exists) return null;
	let enabled = run('/etc/init.d/' + name + ' enabled 2>/dev/null; echo $?');
	let procs = run('pidof ' + sq(name) + ' 2>/dev/null');
	return {
		name: name,
		enabled: (enabled == '0'),
		pids: procs || null,
	};
}

function tool_services() {
	let out = [];
	for (let name in KNOWN_SERVICES) {
		let s = service_state(name);
		if (s) push(out, s);
	}
	return { services: out, ubus_services: run('ubus call service list 2>/dev/null | head -c 4000') };
}

function tool_proxy_status() {
	return {
		processes: run("ps w | grep -iE 'sing-box|mihomo|clash|xray|v2ray|hysteria|tuic|open-box|lucky|passwall' | grep -v grep"),
		listen_ports: run("(ss -tlnp 2>/dev/null || netstat -tlnp 2>/dev/null) | head -n 60"),
		passwall: service_state('passwall'),
		openclash: service_state('openclash'),
		lucky: service_state('lucky'),
		openbox_panel: service_state('openbox-panel'),
		openbox_data: run('ls -la /opt/open-box/data 2>/dev/null | head -n 20'),
	};
}

function tool_uci_get(args) {
	let target = args?.target || '';
	if (!match(target, /^[A-Za-z0-9_@.\[\]-]+$/))
		return { error: 'target 格式不合法, 例: network / network.lan / passwall.@global[0]' };
	return { target: target, value: redact(run('uci show ' + sq(target))) };
}

function tool_firmware_info() {
	return {
		release: read_trim('/etc/openwrt_release'),
		board: run('ubus call system board 2>/dev/null'),
		owrtmcp_version: VERSION,
		allow_write: CFG.allow_write == '1',
		port: int(CFG.port),
	};
}

// ---------- 写工具 (allow_write + confirm 双门) ----------
const WRITABLE_SERVICES = [
	'dnsmasq', 'odhcpd', 'firewall', 'uhttpd', 'rpcd', 'passwall',
	'openclash', 'lucky', 'openbox-panel', 'ttyd', 'cron', 'network',
];
const WRITABLE_CONFIGS = [
	'network', 'dhcp', 'firewall', 'system', 'passwall', 'openclash',
	'lucky', 'wireless', 'luci', 'uhttpd', 'dropbear',
];

function require_write(args) {
	if (CFG.allow_write != '1')
		return '写操作未启用: LuCI 服务->Muse MCP 里打开「允许写操作」';
	if (args?.confirm != true)
		return '写操作需要 confirm=true';
	return null;
}

function tool_service_action(args) {
	let err = require_write(args);
	if (err) return { error: err };
	let name = args?.name || '';
	let action = args?.action || '';
	if (index(WRITABLE_SERVICES, name) < 0)
		return { error: '服务不在可操作白名单: ' + name };
	if (index(['start', 'stop', 'restart', 'reload', 'enable', 'disable'], action) < 0)
		return { error: 'action 不合法: ' + action };
	audit('WRITE service_action ' + name + ' ' + action);
	let out = run('/etc/init.d/' + name + ' ' + action + '; echo exit=$?');
	return { name: name, action: action, result: out, state: service_state(name) };
}

function tool_uci_set(args) {
	let err = require_write(args);
	if (err) return { error: err };
	let target = args?.target || '';
	let value = args?.value;
	if (value == null) return { error: '缺少 value' };
	let config = split(target, '.')[0];
	if (index(WRITABLE_CONFIGS, config) < 0)
		return { error: '配置不在可写白名单: ' + config + ' (owrtmcp 自身配置不允许远程改)' };
	if (!match(target, /^[A-Za-z0-9_@.\[\]-]+$/))
		return { error: 'target 格式不合法' };
	// 改前备份该配置
	let stamp = time();
	run('cp /etc/config/' + sq(config) + ' /tmp/owrtmcp-backup-' + config + '-' + stamp + ' 2>/dev/null');
	audit('WRITE uci_set ' + target + ' (backup /tmp/owrtmcp-backup-' + config + '-' + stamp + ')');
	let out = run('uci set ' + sq(target + '=' + value) + ' && uci commit ' + sq(config) + '; echo exit=$?');
	return {
		target: target,
		result: out,
		backup: '/tmp/owrtmcp-backup-' + config + '-' + stamp,
		note: '已 commit, 相关服务可能需要 service_action restart 才生效',
	};
}

function tool_reboot(args) {
	let err = require_write(args);
	if (err) return { error: err };
	audit('WRITE reboot');
	run('(sleep 2; reboot) >/dev/null 2>&1 &');
	return { result: '2 秒后重启' };
}

// ---------- 工具注册表 ----------
const TOOLS = [
	{ name: 'system_status', desc: '系统状态: 主机名/版本/运行时间/负载/内存/磁盘', fn: tool_system_status, write: false,
	  schema: { type: 'object', properties: {} } },
	{ name: 'network_status', desc: '网络状态: 接口 dump/IP/路由/DNS', fn: tool_network_status, write: false,
	  schema: { type: 'object', properties: {} } },
	{ name: 'clients', desc: '在线客户端: DHCP 租约 + ARP/邻居表', fn: tool_clients, write: false,
	  schema: { type: 'object', properties: {} } },
	{ name: 'routes', desc: '路由表与策略规则 (IPv4/IPv6)', fn: tool_routes, write: false,
	  schema: { type: 'object', properties: {} } },
	{ name: 'logs', desc: '系统日志 logread, 可按关键字过滤', fn: tool_logs, write: false,
	  schema: { type: 'object', properties: {
		lines: { type: 'integer', description: '行数, 默认200, 最大2000' },
		filter: { type: 'string', description: '关键字过滤 (不区分大小写)' } } } },
	{ name: 'services', desc: '关键服务状态 (启用/进程)', fn: tool_services, write: false,
	  schema: { type: 'object', properties: {} } },
	{ name: 'proxy_status', desc: '代理状态: Passwall/OpenClash/Lucky/Open-Box 进程与监听端口', fn: tool_proxy_status, write: false,
	  schema: { type: 'object', properties: {} } },
	{ name: 'uci_get', desc: '读取 UCI 配置 (敏感值自动遮蔽), target 例 network.lan', fn: tool_uci_get, write: false,
	  schema: { type: 'object', properties: {
		target: { type: 'string', description: 'UCI 目标, 例 network / dhcp.@host[0]' } },
		required: ['target'] } },
	{ name: 'firmware_info', desc: '固件版本与 MCP 自身状态', fn: tool_firmware_info, write: false,
	  schema: { type: 'object', properties: {} } },
	{ name: 'service_action', desc: '[写] 启停/重启白名单服务, 需 allow_write 且 confirm=true', fn: tool_service_action, write: true,
	  schema: { type: 'object', properties: {
		name: { type: 'string' }, action: { type: 'string', enum: ['start','stop','restart','reload','enable','disable'] },
		confirm: { type: 'boolean' } }, required: ['name', 'action', 'confirm'] } },
	{ name: 'uci_set', desc: '[写] 修改 UCI 并 commit (自动备份原配置), 需 allow_write 且 confirm=true', fn: tool_uci_set, write: true,
	  schema: { type: 'object', properties: {
		target: { type: 'string' }, value: { type: 'string' }, confirm: { type: 'boolean' } },
		required: ['target', 'value', 'confirm'] } },
	{ name: 'reboot', desc: '[写] 重启路由器, 需 allow_write 且 confirm=true', fn: tool_reboot, write: true,
	  schema: { type: 'object', properties: { confirm: { type: 'boolean' } }, required: ['confirm'] } },
];

function find_tool(name) {
	for (let t in TOOLS)
		if (t.name == name) return t;
	return null;
}

// ---------- MCP JSON-RPC ----------
function rpc_result(id, result) {
	return { jsonrpc: '2.0', id: id, result: result };
}
function rpc_error(id, code, message) {
	return { jsonrpc: '2.0', id: id, error: { code: code, message: message } };
}

function handle_rpc(req) {
	let method = req?.method || '';
	let id = req?.id;
	if (method == 'initialize') {
		return rpc_result(id, {
			protocolVersion: req?.params?.protocolVersion || '2025-03-26',
			capabilities: { tools: {} },
			serverInfo: { name: 'owrtmcp', version: VERSION },
		});
	}
	if (method == 'ping')
		return rpc_result(id, {});
	if (method == 'tools/list') {
		let list = [];
		for (let t in TOOLS)
			push(list, { name: t.name, description: t.desc, inputSchema: t.schema });
		return rpc_result(id, { tools: list });
	}
	if (method == 'tools/call') {
		let name = req?.params?.name || '';
		let args = req?.params?.arguments || {};
		let tool = find_tool(name);
		if (!tool)
			return rpc_error(id, -32602, '未知工具: ' + name);
		audit('CALL ' + name + (tool.write ? ' (write)' : ''));
		let out;
		try {
			out = tool.fn(args);
		} catch (e) {
			out = { error: '工具异常: ' + e };
		}
		let is_err = (type(out) == 'object' && out.error != null);
		return rpc_result(id, {
			content: [ { type: 'text', text: sprintf('%J', out) } ],
			isError: is_err,
		});
	}
	if (substr(method, 0, 14) == 'notifications/')
		return null; // 通知无响应
	return rpc_error(id, -32601, '未知方法: ' + method);
}

// ---------- HTTP 服务 ----------
function send_response(client, code, body, ctype) {
	let reason = { '200': 'OK', '202': 'Accepted', '400': 'Bad Request',
		'401': 'Unauthorized', '404': 'Not Found', '405': 'Method Not Allowed' }['' + code] || 'OK';
	let head = 'HTTP/1.1 ' + code + ' ' + reason + '\r\n' +
		'Content-Type: ' + (ctype || 'application/json') + '\r\n' +
		'Content-Length: ' + length(body) + '\r\n' +
		'Connection: close\r\n\r\n';
	client.send(head + body);
}

function handle_client(client) {
	// 读请求头
	let data = '';
	let tries = 0;
	while (index(data, '\r\n\r\n') < 0 && length(data) < 65536 && tries < 50) {
		let chunk = client.recv(8192);
		if (!chunk) break;
		data += chunk;
		tries++;
	}
	let sep = index(data, '\r\n\r\n');
	if (sep < 0) { send_response(client, 400, '{"error":"bad request"}'); return; }
	let head = substr(data, 0, sep);
	let body = substr(data, sep + 4);
	let lines = split(head, '\r\n');
	let parts = split(lines[0], ' ');
	let method = parts[0] || '';
	let path = parts[1] || '';
	let headers = {};
	for (let i = 1; i < length(lines); i++) {
		let c = index(lines[i], ':');
		if (c > 0)
			headers[lc(trim(substr(lines[i], 0, c)))] = trim(substr(lines[i], c + 1));
	}
	// 读完 body
	let clen = int(headers['content-length'] || 0);
	while (length(body) < clen && length(body) < 1048576) {
		let chunk = client.recv(8192);
		if (!chunk) break;
		body += chunk;
	}

	if (path == '/healthz') {
		send_response(client, 200, sprintf('%J', { ok: true, name: 'owrtmcp', version: VERSION }));
		return;
	}
	// 鉴权
	let auth = headers['authorization'] || '';
	if (auth != 'Bearer ' + CFG.token) {
		audit('AUTH FAIL ' + method + ' ' + path);
		send_response(client, 401, '{"error":"unauthorized"}');
		return;
	}
	if (path == '/status' && method == 'GET') {
		send_response(client, 200, sprintf('%J', {
			ok: true, name: 'owrtmcp', version: VERSION,
			allow_write: CFG.allow_write == '1',
			tools: length(TOOLS),
			hostname: read_trim('/proc/sys/kernel/hostname'),
		}));
		return;
	}
	if (path != '/mcp') { send_response(client, 404, '{"error":"not found"}'); return; }
	if (method != 'POST') { send_response(client, 405, '{"error":"POST only"}'); return; }

	let req = null;
	try { req = json(body); } catch (e) { req = null; }
	if (!req) { send_response(client, 400, '{"error":"invalid json"}'); return; }

	let resp = handle_rpc(req);
	if (resp == null) {
		send_response(client, 202, '');
		return;
	}
	send_response(client, 200, sprintf('%J', resp));
}

function main() {
	CFG = load_config();
	if (CFG.enabled != '1') {
		printf('owrtmcp: disabled in config, exit\n');
		return;
	}
	if (length(CFG.token) < 12) {
		printf('owrtmcp: token 未设置或太短 (<12), 拒绝启动\n');
		audit('START REFUSED token too short');
		return;
	}
	let port = int(CFG.port);
	if (port < 1 || port > 65535) port = 18089;
	let server = socket.listen(CFG.bind, port, { family: socket.AF_INET, socktype: socket.SOCK_STREAM }, 16, true);
	if (!server) {
		printf('owrtmcp: listen %s:%d 失败: %s\n', CFG.bind, port, socket.error());
		return;
	}
	printf('owrtmcp %s listening on %s:%d allow_write=%s\n', VERSION, CFG.bind, port, CFG.allow_write);
	audit('START port=' + port + ' allow_write=' + CFG.allow_write);
	while (true) {
		let client = server.accept();
		if (!client) continue;
		try {
			handle_client(client);
		} catch (e) {
			audit('ERROR ' + e);
		}
		client.close();
		// 配置热更新: 每请求后重读 (LuCI 改 token/开关后重启服务更可靠, 这里兜底)
		CFG = load_config();
		if (CFG.enabled != '1') {
			audit('STOP disabled via config');
			break;
		}
	}
	server.close();
}

main();
