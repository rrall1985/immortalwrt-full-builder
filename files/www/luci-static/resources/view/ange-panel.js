'use strict';
'require view';
'require form';
'require fs';
'require poll';
'require rpc';
'require uci';
'require ui';

var UNINSTALL_HELPER = '/usr/libexec/ange-panel-uninstall';

var callServiceList = rpc.declare({
	object: 'service',
	method: 'list',
	params: ['name'],
	expect: { '': {} }
});

function getServiceRunning() {
	return L.resolveDefault(callServiceList('ange-panel'), {}).then(function (res) {
		try {
			var instances = res['ange-panel']['instances'];
			for (var key in instances) {
				if (instances[key] && instances[key].running) {
					return true;
				}
			}
		} catch (e) {}
		return false;
	});
}

function buildPanelUrl(port) {
	var host = window.location.hostname;
	if (host.indexOf(':') !== -1 && host.charAt(0) !== '[') {
		host = '[' + host + ']';
	}
	return 'http://' + host + ':' + (port || '3005');
}

function renderStatus(isRunning, port) {
	var badgeStyle = isRunning
		? 'display:inline-flex;align-items:center;padding:4px 10px;border-radius:999px;font-size:12px;line-height:1.2;font-weight:600;color:#0f766e;background:#ccfbf1;white-space:nowrap;'
		: 'display:inline-flex;align-items:center;padding:4px 10px;border-radius:999px;font-size:12px;line-height:1.2;font-weight:600;color:#64748b;background:#e2e8f0;white-space:nowrap;';

	var statusLabel = isRunning ? _('运行中 (端口 %s)').format(port) : _('未运行');
	var items = [
		E('span', { 'style': badgeStyle }, statusLabel)
	];

	if (isRunning) {
		items.push(E('a', {
			'class': 'btn cbi-button cbi-button-apply',
			'href': buildPanelUrl(port),
			'target': '_blank',
			'rel': 'noopener noreferrer',
			'style': 'margin:0;'
		}, _('打开 AnGe-Panel 面板')));
	}

	return items;
}

function openUninstallModal() {
	var dataDir = uci.get('ange-panel', 'main', 'data_dir');
	if (typeof dataDir !== 'string' || !/^\//.test(dataDir) || /[\x00-\x1f\x7f]/.test(dataDir))
		dataDir = '';
	var countdown = 10;
	var timerId = null;
	var busy = false;

	function clearCountdown() {
		if (timerId !== null) {
			window.clearInterval(timerId);
			timerId = null;
		}
	}

	var purgeCheckbox = E('input', {
		'type': 'checkbox',
		'id': 'ange_panel_purge_data',
		'style': 'margin:0 8px 0 0;vertical-align:middle;'
	});

	var statusBox = E('div', {
		'style': 'position:fixed;top:16px;left:50%;transform:translateX(-50%);max-width:calc(100vw - 32px);z-index:2147483647;padding:8px 14px;border-radius:6px;color:white;font-size:14px;line-height:1.5;cursor:pointer;transition:opacity .2s;'
	});
	var dismissTimer, removeTimer;
	function dismissStatus() {
		window.clearTimeout(dismissTimer);
		statusBox.style.opacity = '0';
		removeTimer = window.setTimeout(function () { statusBox.remove(); }, 200);
	}
	function showStatus(message, failed) {
		window.clearTimeout(dismissTimer);
		window.clearTimeout(removeTimer);
		statusBox.style.background = failed ? '#b91c1c' : '#15803d';
		statusBox.setAttribute('role', failed ? 'alert' : 'status');
		statusBox.textContent = message;
		document.body.appendChild(statusBox);
		statusBox.style.opacity = '1';
		dismissTimer = window.setTimeout(dismissStatus, 3000);
	}
	statusBox.addEventListener('click', dismissStatus);
	purgeCheckbox.addEventListener('change', function () {
		if (purgeCheckbox.checked && !dataDir) {
			purgeCheckbox.checked = false;
			showStatus(_('无法读取有效数据目录，请刷新后重试。'), true);
			return;
		}
		if (purgeCheckbox.checked)
			showStatus(_('将永久删除数据目录与配置，无法恢复。'), true);
		else
			dismissStatus();
	});

	var cancelBtn = E('button', {
		'type': 'button',
		'class': 'btn cbi-button',
		'click': function () {
			if (busy) {
				return;
			}
			clearCountdown();
			ui.hideModal();
		}
	}, _('取消'));

	var confirmBtn = E('button', {
		'type': 'button',
		'class': 'btn cbi-button cbi-button-negative',
		'disabled': true,
		'style': 'margin-left:8px;'
	}, _('确认卸载 (%ds)').format(countdown));

	function updateConfirmLabel() {
		if (busy) {
			confirmBtn.disabled = true;
			confirmBtn.textContent = _('正在卸载...');
			return;
		}
		if (countdown > 0) {
			confirmBtn.disabled = true;
			confirmBtn.textContent = _('确认卸载 (%ds)').format(countdown);
		} else {
			confirmBtn.disabled = false;
			confirmBtn.textContent = _('确认卸载');
		}
	}

	confirmBtn.addEventListener('click', function () {
		if (busy || countdown > 0) {
			return;
		}
		if (purgeCheckbox.checked && !dataDir) {
			showStatus(_('无法读取有效数据目录，请刷新后重试。'), true);
			return;
		}
		busy = true;
		clearCountdown();
		cancelBtn.disabled = true;
		purgeCheckbox.disabled = true;
		updateConfirmLabel();

		showStatus(_('正在停止服务并卸载 AnGe-Panel，请稍候...'), false);

		var args = purgeCheckbox.checked ? ['--purge', dataDir] : ['--keep-data'];
		fs.exec(UNINSTALL_HELPER, args).then(function (res) {
			var result = String((res && res.stdout) || '').trim().split(/\s+/);
			if (result[1] === 'skipped_unsafe_dir') {
				throw new Error(_('数据目录已变更、不可用或受保护，未清除数据。请刷新核对或改选保留数据。'));
			}
			if (result[1] === 'stop_failed') {
				throw new Error(_('未能确认服务已停止并禁用，已中止卸载并保留文件。'));
			}
			if (result[1] === 'purge_failed') {
				throw new Error(_('未能完全清除配置与数据，请检查目录和文件权限。'));
			}
			if (!res || res.code !== 0) {
				throw new Error((res && (res.stderr || res.stdout)) || _('卸载脚本返回异常状态码'));
			}
			if (result[0] !== 'OK' || result[1] !== (args[0] === '--purge' ? 'purged' : 'kept')) {
				throw new Error(_('未收到预期的卸载结果，请核对服务与数据目录。'));
			}
			poll.stop();
			showStatus(result[1] === 'purged'
				? _('AnGe-Panel 及配置数据已彻底卸载，正在返回 OpenWrt 概览页...')
				: _('AnGe-Panel 已卸载完成（已保留数据），正在返回 OpenWrt 概览页...'), false);

			window.setTimeout(function () {
				window.location.href = L.url('admin/status/overview');
			}, 3200);
		}).catch(function (err) {
			busy = false;
			cancelBtn.disabled = false;
			purgeCheckbox.disabled = false;
			updateConfirmLabel();

			showStatus(_('卸载失败：%s').format(err && err.message ? err.message : String(err)), true);
		});
	});

	timerId = window.setInterval(function () {
		if (!document.body.contains(confirmBtn)) {
			clearCountdown();
			return;
		}
		countdown -= 1;
		if (countdown <= 0) {
			countdown = 0;
			clearCountdown();
		}
		updateConfirmLabel();
	}, 1000);

	ui.showModal(_('确认卸载 AnGe-Panel'), [
		E('div', { 'style': 'padding:10px 12px;border-radius:6px;border:1px solid rgba(128,128,128,0.22);' }, [
			E('label', { 'for': 'ange_panel_purge_data', 'style': 'display:flex;align-items:center;cursor:pointer;font-weight:500;margin:0;' }, [
				purgeCheckbox,
				E('span', {}, document.createTextNode(_('同时清除配置与数据目录（%s）').format(dataDir || _('无法读取'))))
			])
		]),
		E('div', { 'class': 'right', 'style': 'margin-top:14px;' }, [
			cancelBtn,
			confirmBtn
		])
	]);
}

return view.extend({
	load: function () {
		return Promise.all([
			uci.load('ange-panel'),
			getServiceRunning()
		]);
	},

	render: function (data) {
		var currentRunning = !!data[1];
		var currentPort = uci.get('ange-panel', 'main', 'port') || '3005';
		var m, s, o;

		m = new form.Map(
			'ange-panel',
			_('AnGe-Panel'),
			_('轻量级个人网站导航与网页收藏面板。修改端口或路径后点击「保存并应用」自动重载生效。')
		);

		var origRenderContents = m.renderContents;
		m.renderContents = function () {
			return origRenderContents.apply(this, arguments).then(function (mapEl) {
				var heading = mapEl.querySelector('h2[name="content"]');
				if (heading) {
					var latestPort = uci.get('ange-panel', 'main', 'port') || currentPort || '3005';
					heading.style.display = 'flex';
					heading.style.alignItems = 'center';
					heading.style.justifyContent = 'space-between';
					heading.style.flexWrap = 'wrap';
					heading.style.gap = '12px';

					L.dom.content(heading, [
						E('div', {
							'style': 'display:inline-flex;align-items:center;flex-wrap:wrap;gap:12px;'
						}, [
							E('span', {}, _('AnGe-Panel')),
							E('span', {
								'id': 'ange_panel_status',
								'style': 'display:inline-flex;align-items:center;flex-wrap:wrap;gap:8px;font-size:13px;font-weight:normal;letter-spacing:normal;line-height:normal;'
							}, renderStatus(currentRunning, latestPort))
						]),
						E('div', {
							'style': 'display:inline-flex;align-items:center;letter-spacing:normal;font-weight:normal;line-height:normal;'
						}, [
							E('button', {
								'type': 'button',
								'class': 'btn cbi-button cbi-button-negative',
								'style': 'margin:0;',
								'click': openUninstallModal
							}, _('卸载 AnGe-Panel'))
						])
					]);
				}
				return mapEl;
			});
		};

		poll.add(function () {
			return Promise.all([
				uci.load('ange-panel'),
				getServiceRunning()
			]).then(function (res) {
				currentRunning = !!res[1];
				currentPort = uci.get('ange-panel', 'main', 'port') || '3005';
				var viewEl = document.getElementById('ange_panel_status');
				if (viewEl) {
					L.dom.content(viewEl, renderStatus(currentRunning, currentPort));
				}
			});
		});

		s = m.section(form.NamedSection, 'main', 'ange_panel', _('基本设置'));
		s.addremove = false;
		s.anonymous = false;

		o = s.option(form.Flag, 'enabled', _('启用服务'));
		o.rmempty = false;
		o.default = '1';

		o = s.option(form.Value, 'port', _('监听端口'),
			_('自定义 Web 访问端口（1–65535），默认 3005。'));
		o.datatype = 'port';
		o.placeholder = '3005';
		o.default = '3005';
		o.rmempty = false;

		o = s.option(form.Value, 'host', _('绑定地址'),
			_('留空表示监听所有网卡（默认）；如需仅限内网某个地址访问可填写对应 IP，如 192.168.1.1。'));
		o.datatype = 'ipaddr';
		o.placeholder = '0.0.0.0';
		o.rmempty = true;

		o = s.option(form.Value, 'data_dir', _('数据目录'),
			_('存放配置、SQLite 数据库与上传图标的路径。路由器内置闪存较小时建议指定外挂存储路径（如 /mnt/sda1/ange-panel）。'));
		o.placeholder = '/etc/ange-panel';
		o.default = '/etc/ange-panel';
		o.rmempty = false;

		o = s.option(form.Flag, 'log_file', _('写入本地日志文件'),
			_('默认关闭：日志仅输出至系统内存日志（logread -e ange-panel），可避免频繁写入损耗路由器闪存。'));
		o.rmempty = false;
		o.default = '0';

		return m.render();
	}
});
