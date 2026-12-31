'use strict';
'require view';
'require form';
'require fs';
'require ui';
'require uci';

return view.extend({
	load: function() {
		return Promise.all([
			L.resolveDefault(fs.exec('/etc/init.d/owrtmcp', ['status']), { stdout: '' }),
			L.resolveDefault(fs.read('/tmp/owrtmcp-audit.log'), ''),
			uci.load('owrtmcp')
		]);
	},

	render: function(data) {
		var status = (data[0].stdout || '').trim();
		var audit = (data[1] || '').trim().split('\n').slice(-30).join('\n');
		var enabled = uci.get('owrtmcp', 'main', 'enabled') === '1';
		var port = uci.get('owrtmcp', 'main', 'port') || '18089';

		var m = new form.Map('owrtmcp', _('Muse MCP'),
			_('让 Muse 通过 MCP 协议接管本机: 查状态/日志/代理、改配置、重启服务。') +
			_('默认禁用, 设置 Token 并启用后, Muse 经局域网 Bearer Token 连接。'));

		var s = m.section(form.NamedSection, 'main', 'owrtmcp', _('设置'));
		s.anonymous = true;

		var o;
		o = s.option(form.Flag, 'enabled', _('启用'));
		o.rmempty = false;

		o = s.option(form.Value, 'port', _('监听端口'));
		o.datatype = 'port';
		o.default = '18089';
		o.rmempty = false;

		o = s.option(form.Value, 'token', _('Token'),
			_('至少 12 位。Muse 连接时在 Authorization 头里带 Bearer Token, 不要泄露。'));
		o.password = true;
		o.rmempty = false;
		o.validate = function(section_id, value) {
			if (!value || value.length < 12)
				return _('Token 至少 12 位');
			return true;
		};

		o = s.option(form.Flag, 'allow_write', _('允许写操作'),
			_('关闭时只有只读工具。打开后 Muse 才能重启服务/改 UCI/重启本机, 且每次调用仍需 confirm。'));
		o.rmempty = false;

		o = s.option(form.Value, 'bind', _('监听地址'),
			_('0.0.0.0 为所有接口 (旁路由单网卡即 LAN)。'));
		o.datatype = 'ipaddr';
		o.default = '0.0.0.0';
		o.rmempty = false;

		var info = m.section(form.NamedSection, 'main', 'owrtmcp', _('状态'));
		info.anonymous = true;
		o = info.option(form.DummyValue, '_status', _('运行状态'));
		o.cfgvalue = function() {
			return enabled
				? _('已启用, 端口 %s。%s').format(port, status || '')
				: _('未启用');
		};
		o = info.option(form.DummyValue, '_audit', _('最近审计日志'));
		o.cfgvalue = function() {
			return audit || _('(暂无)');
		};
		o.rawhtml = false;

		return m.render();
	},

	handleSaveApply: function(ev, mode) {
		var self = this;
		return this.handleSave(ev).then(function() {
			return fs.exec('/etc/init.d/owrtmcp', ['restart']);
		}).then(function() {
			ui.addNotification(null, E('p', _('Muse MCP 已保存并重启服务')), 'info');
			window.setTimeout(function() { location.reload(); }, 1500);
		}).catch(function(err) {
			ui.addNotification(null, E('p', _('保存失败: %s').format(err.message || err)), 'error');
		});
	}
});
