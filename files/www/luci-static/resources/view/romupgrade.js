'use strict';
'require view';
'require form';
'require fs';
'require ui';
'require uci';

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('romupgrade'),
			fs.exec('/usr/libexec/romupgrade.sh', [ 'check' ]).catch(function() { return { stdout: '' }; })
		]);
	},

	render: function(data) {
		var check = {};
		(data[1].stdout || '').split('\n').forEach(function(line) {
			var i = line.indexOf('=');
			if (i > 0) check[line.substring(0, i)] = line.substring(i + 1);
		});
		var hasUpdate = check.has_update === '1';

		var m, s, o;
		m = new form.Map('romupgrade', _('ROM 在线升级'),
			_('从 GitHub Release 检查并升级固件。下载后 SHA256 校验通过才刷机，默认保留全部配置（Open-Box、AnGe-Panel 数据都在保留清单里）。'));

		s = m.section(form.NamedSection, 'main', 'romupgrade', _('状态'));
		o = s.option(form.DummyValue, '_current', _('当前版本'));
		o.cfgvalue = function() { return check.current || _('未知'); };
		o = s.option(form.DummyValue, '_latest', _('云端最新版'));
		o.cfgvalue = function() {
			if (!check.latest) return _('获取失败，请检查网络后刷新');
			return check.latest + (hasUpdate ? _('（有新版可升级）') : _('（已是最新）'));
		};
		o = s.option(form.Button, '_upgrade', _('立即升级'));
		o.inputtitle = hasUpdate ? _('升级到最新版') : _('强制重刷最新版');
		o.inputstyle = hasUpdate ? 'positive' : 'action';
		o.onclick = function() {
			ui.showModal(_('确认升级'), [
				E('p', _('将下载云端最新固件，SHA256 校验通过后自动刷机并重启。升级期间不要断电，旁路由会中断几分钟。')),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn', 'click': ui.hideModal }, _('取消')),
					' ',
					E('button', { 'class': 'btn cbi-button-positive', 'click': function() {
						ui.hideModal();
						ui.showModal(_('升级中'), [ E('p', { 'class': 'spinning' }, _('正在下载并校验固件，完成后自动重启，请耐心等待…')) ]);
						fs.exec('/usr/libexec/romupgrade.sh', [ 'upgrade', '--force' ]).catch(function() {});
					} }, _('开始升级'))
				])
			]);
		};

		s = m.section(form.NamedSection, 'main', 'romupgrade', _('定时自动升级'));
		o = s.option(form.Flag, 'enabled', _('启用定时自动升级'),
			_('开启后每天在设定时间检查，有新版自动下载校验并保留配置升级。默认关闭。'));
		o.rmempty = false;
		o = s.option(form.Value, 'hour', _('小时'));
		o.datatype = 'range(0,23)';
		o.rmempty = false;
		o = s.option(form.Value, 'minute', _('分钟'));
		o.datatype = 'range(0,59)';
		o.rmempty = false;
		o = s.option(form.Flag, 'keep_config', _('保留配置升级'),
			_('关闭则不保留配置（sysupgrade -n），所有设置恢复默认。'));
		o.default = '1';
		o.rmempty = false;

		return m.render();
	},

	handleSaveApply: function(ev, mode) {
		return this.super('handleSaveApply', [ ev, mode ]).then(function() {
			return fs.exec('/etc/init.d/romupgrade', [ 'restart' ]);
		});
	}
});
