part of 'real_network_screen.dart';

extension _NetworkSettings on _RealNetworkScreenState {
  Widget _networkSettings(BuildContext context) {
    final c = MeridianColors.of(context);
    if (_readingConfig) return const LinearProgressIndicator(minHeight: 2);
    if (_configFailed ||
        _configProfileId != widget.state.profileManager?.activeProfile?.id) {
      return Column(
        children: [
          _notice(c, _configFailed ? '无法读取网络配置，请检查订阅文件。' : '订阅已切换，需要重新读取配置。'),
          _action('重新读取', _loadActiveYamlConfig),
        ],
      );
    }
    if (_hasUnsynced) {
      return _notice(c, 'YAML 有未同步的编辑，请先在「YAML 联动」中解析。');
    }
    final n = _draftConfig.network;
    final s = _draftConfig.sniffer;
    final dirty = _savedConfig
        .diffApplyMode(_savedConfig.copyWith(network: n, sniffer: s))
        .isNotEmpty;
    final current = [...n.validate(), ...s.validate()];
    final invalid = current.where((i) => !i.isWarning).toList();
    final adapters = core.tunManager.adapters
        .where((a) => a.isUp && !a.isLikelyTunOrVpn)
        .map((a) => a.name)
        .toSet();
    void net(AdvancedNetworkConfigModel value) =>
        _onDraftConfigChanged(_draftConfig.copyWith(network: value));
    void sniff(SnifferConfigModel value) =>
        _onDraftConfigChanged(_draftConfig.copyWith(sniffer: value));

    Widget section(
      String title,
      IconData icon,
      String hint,
      List<Widget> Function() children,
    ) => _section(
      context,
      title,
      icon,
      () => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children(),
      ),
      hint: title == '监听端口' ? hint : null,
      help: title == '监听端口' ? '' : hint,
    );
    Widget toggle(
      String title,
      IconData icon,
      bool value,
      VoidCallback callback, {
      String hint = '',
    }) => AccessRow(
      label: title,
      icon: icon,
      value: value,
      onTap: callback,
      detail: title == '允许局域网连接' ? hint : '',
      help: title == '允许局域网连接' ? '' : hint,
    );
    Widget option(
      String title,
      List<String> items,
      String value,
      AdvancedNetworkConfigModel Function(String) update, {
      Map<String, String> labels = const {},
    }) => _select(
      context,
      title,
      items,
      value,
      (v) => labels[v] ?? v,
      (v) => net(update(v)),
    );
    Widget entry(
      String key,
      String title,
      String value,
      AdvancedNetworkConfigModel Function(String) update, {
      String? summary,
      String? hint,
      bool number = false,
      bool multiline = false,
      bool sensitive = false,
    }) => _draftField(
      context,
      'net-$key',
      title,
      value,
      (raw) => net(update(raw)),
      summary: summary,
      hint: hint,
      number: number,
      multiline: multiline,
      sensitive: sensitive,
      error: (raw) {
        if (number && (int.tryParse(raw) ?? -1) < 0) return '请输入非负整数。';
        if (key == 'hosts') {
          final seen = <String>{};
          for (final line in NetworkDraftText.lines(raw)) {
            final eq = line.indexOf('=');
            if (eq < 1 ||
                line.substring(0, eq).trim().isEmpty ||
                line
                    .substring(eq + 1)
                    .split(',')
                    .any((v) => v.trim().isEmpty)) {
              return '每行填写一个域名和对应地址，用等号分隔。';
            }
            if (!seen.add(line.substring(0, eq).trim())) return '同一域名的地址请写在一行。';
          }
        }
        for (final issue in update(raw).validate()) {
          if (issue.isWarning) continue;
          if (issue.field != key &&
              current.any(
                (e) => e.message == issue.message && e.field == issue.field,
              )) {
            continue;
          }
          if (issue.field == 'authentication') return '每行填写一个用户名和密码，用英文冒号分隔。';
          if (issue.field == 'bind-address') return '请填写 IPv4、IPv6 地址或 *。';
          if (issue.field.contains('port')) {
            return '请使用不重复的端口，范围为 0 到 65535。';
          }
          if (issue.field == 'tun.mtu') return 'MTU 应为 1280 到 65535 之间的整数。';
          return '请检查网段的地址和前缀长度。';
        }
        return null;
      },
    );
    Widget number(
      String key,
      String title,
      int value,
      AdvancedNetworkConfigModel Function(int) update, {
      bool port = false,
    }) => entry(
      key,
      title,
      '$value',
      (v) => update(int.parse(v)),
      number: true,
      summary: port && value == 0 ? '已关闭' : null,
      hint: port ? '填写 1 到 65535 之间的整数，填 0 关闭。' : null,
    );
    Widget lines(
      String key,
      String title,
      List<String> values,
      AdvancedNetworkConfigModel Function(List<String>) update, {
      bool sensitive = false,
    }) => entry(
      key,
      title,
      values.join('\n'),
      (v) => update(NetworkDraftText.lines(v)),
      multiline: true,
      sensitive: sensitive,
      summary: values.isEmpty ? '未设置' : '${values.length} 项',
      hint: sensitive ? '每行一组用户名和密码，用英文冒号分隔。请留意周围环境。' : '',
    );
    Widget sniffList(
      String key,
      String title,
      List<String> values,
      SnifferConfigModel Function(List<String>) update, {
      bool ports = false,
    }) {
      SnifferConfigModel next(String raw) => update(
        ports ? NetworkDraftText.csv(raw) : NetworkDraftText.lines(raw),
      );
      return _draftField(
        context,
        'sniff-$key',
        title,
        values.join(ports ? ', ' : '\n'),
        (v) => sniff(next(v)),
        summary: values.isEmpty
            ? '未设置'
            : ports
            ? null
            : '${values.length} 项',
        hint: ports ? '用逗号分隔，支持单个端口和范围，例如 80, 8080-8880。' : '',
        multiline: !ports,
        error: (raw) =>
            next(raw).validate().any((i) => !i.isWarning && i.field == key)
            ? ports
                  ? '请检查端口范围，端口应为 1 到 65535。'
                  : '请检查网段的地址和前缀长度。'
            : null,
      );
    }

    return AbsorbPointer(
      absorbing: _applying,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_template) _notice(c, '暂无本地配置，以下为默认草稿。'),
          if (invalid.isNotEmpty)
            _notice(
              c,
              '请检查以下配置：${invalid.map((i) => i.field).toSet().join('、')}。',
            ),
          MeridianReveal(
            open: dirty,
            builder: () => Row(
              children: [
                Expanded(
                  child: Text(
                    _applying ? '正在应用网络更改…' : '网络更改尚未应用',
                    style: TextStyle(color: c.accent, fontSize: 13),
                  ),
                ),
                _action(
                  '撤销本页更改',
                  () => _onDraftConfigChanged(
                    _draftConfig.copyWith(
                      network: _savedConfig.network,
                      sniffer: _savedConfig.sniffer,
                    ),
                  ),
                ),
              ],
            ),
          ),
          toggle(
            '域名嗅探',
            Icons.travel_explore,
            s.enable,
            () => sniff(s.copyWith(enable: !s.enable)),
            hint: '从连接中识别域名，用于匹配分流规则',
          ),
          section(
            '嗅探规则',
            Icons.filter_list,
            'HTTP、TLS、QUIC 端口与例外',
            () => [
              toggle(
                '覆盖目标地址',
                Icons.swap_horiz,
                s.overrideDestination,
                () => sniff(
                  s.copyWith(overrideDestination: !s.overrideDestination),
                ),
              ),
              toggle(
                '强制 DNS 映射',
                Icons.dns_outlined,
                s.forceDnsMapping,
                () => sniff(s.copyWith(forceDnsMapping: !s.forceDnsMapping)),
              ),
              toggle(
                '解析纯 IP 连接',
                Icons.public,
                s.parsePureIp,
                () => sniff(s.copyWith(parsePureIp: !s.parsePureIp)),
              ),
              sniffList(
                'sniff.HTTP.ports',
                'HTTP 嗅探端口',
                s.http.ports,
                (v) => s.copyWith(http: s.http.copyWith(ports: v)),
                ports: true,
              ),
              sniffList(
                'sniff.TLS.ports',
                'TLS 嗅探端口',
                s.tls.ports,
                (v) => s.copyWith(tls: s.tls.copyWith(ports: v)),
                ports: true,
              ),
              sniffList(
                'sniff.QUIC.ports',
                'QUIC 嗅探端口',
                s.quic.ports,
                (v) => s.copyWith(quic: s.quic.copyWith(ports: v)),
                ports: true,
              ),
              sniffList(
                'force-domain',
                '强制嗅探域名',
                s.forceDomain,
                (v) => s.copyWith(forceDomain: v),
              ),
              sniffList(
                'skip-domain',
                '跳过的域名',
                s.skipDomain,
                (v) => s.copyWith(skipDomain: v),
              ),
              sniffList(
                'skip-src-address',
                '跳过的源网段',
                s.skipSrcAddress,
                (v) => s.copyWith(skipSrcAddress: v),
              ),
              sniffList(
                'skip-dst-address',
                '跳过的目标网段',
                s.skipDstAddress,
                (v) => s.copyWith(skipDstAddress: v),
              ),
            ],
          ),
          const Divider(),
          toggle(
            'IPv6',
            Icons.public,
            n.ipv6,
            () => net(n.copyWith(ipv6: !n.ipv6)),
          ),
          toggle(
            '允许局域网连接',
            Icons.lan_outlined,
            n.allowLan,
            () => net(n.copyWith(allowLan: !n.allowLan)),
            hint: '让同一网络内的其他设备使用本机代理',
          ),
          MeridianReveal(
            open: current.any((i) => i.field == 'allow-lan' && i.isWarning),
            builder: () => _notice(c, '局域网访问未设置身份认证，建议在「访问控制」中添加账号。'),
          ),
          section(
            '监听端口',
            Icons.settings_ethernet,
            '${n.mixedPort == 0 ? '混合端口已关闭' : '混合端口 ${n.mixedPort}'} · HTTP、SOCKS 与转发',
            () => [
              number(
                'mixed-port',
                '混合端口',
                n.mixedPort,
                (v) => n.copyWith(mixedPort: v),
                port: true,
              ),
              number(
                'port',
                'HTTP 端口',
                n.httpPort,
                (v) => n.copyWith(httpPort: v),
                port: true,
              ),
              number(
                'socks-port',
                'SOCKS 端口',
                n.socksPort,
                (v) => n.copyWith(socksPort: v),
                port: true,
              ),
              number(
                'redir-port',
                'Redir 端口',
                n.redirPort,
                (v) => n.copyWith(redirPort: v),
                port: true,
              ),
              number(
                'tproxy-port',
                'TProxy 端口',
                n.tproxyPort,
                (v) => n.copyWith(tproxyPort: v),
                port: true,
              ),
              entry(
                'bind-address',
                '绑定地址',
                n.bindAddress,
                (v) => n.copyWith(bindAddress: v),
                summary: n.bindAddress == '*'
                    ? '全部地址'
                    : core.maskIp
                    ? '已隐藏'
                    : null,
              ),
            ],
          ),
          section(
            '访问控制',
            Icons.lock_outline,
            '身份认证与允许访问的网段',
            () => [
              lines(
                'authentication',
                '身份认证',
                n.authentication,
                (v) => n.copyWith(authentication: v),
                sensitive: true,
              ),
              lines(
                'skip-auth-prefixes',
                '跳过认证的网段',
                n.skipAuthPrefixes,
                (v) => n.copyWith(skipAuthPrefixes: v),
              ),
              lines(
                'lan-allowed-ips',
                '允许访问的网段',
                n.lanAllowedIps,
                (v) => n.copyWith(lanAllowedIps: v),
              ),
              lines(
                'lan-disallowed-ips',
                '禁止访问的网段',
                n.lanDisallowedIps,
                (v) => n.copyWith(lanDisallowedIps: v),
              ),
            ],
          ),
          const Divider(),

          section(
            '连接与出站',
            Icons.swap_calls,
            '出站网卡、Hosts、TCP 与连接保活',
            () => [
              _select(
                context,
                '出站网卡',
                ['', ...adapters.where((v) => v.isNotEmpty)],
                n.interfaceName,
                (v) => v.isEmpty ? '自动' : v,
                (v) => net(n.copyWith(interfaceName: v)),
              ),
              entry(
                'interface-name',
                '手动指定网卡',
                n.interfaceName,
                (v) => n.copyWith(interfaceName: v),
                hint: '清空后恢复自动选择。',
              ),
              entry(
                'hosts',
                'Hosts 映射',
                NetworkDraftText.format(n.hosts),
                (v) => n.copyWith(hosts: NetworkDraftText.policy(v)),
                summary: n.hosts.isEmpty ? '未设置' : '${n.hosts.length} 条',
                multiline: true,
                hint: '每行一条，例如 example.com = 192.0.2.1, 192.0.2.2',
              ),
              number(
                'routing-mark',
                '路由标记',
                n.routingMark,
                (v) => n.copyWith(routingMark: v),
              ),

              toggle(
                'TCP 并发',
                Icons.call_split_outlined,
                n.tcpConcurrent,
                () => net(n.copyWith(tcpConcurrent: !n.tcpConcurrent)),
              ),

              toggle(
                '统一延迟计算',
                Icons.speed_outlined,
                n.unifiedDelay,
                () => net(n.copyWith(unifiedDelay: !n.unifiedDelay)),
              ),

              toggle(
                '入站 TCP 快速打开',
                Icons.bolt_outlined,
                n.inboundTfo,
                () => net(n.copyWith(inboundTfo: !n.inboundTfo)),
              ),

              toggle(
                '入站多路径 TCP',
                Icons.alt_route,
                n.inboundMptcp,
                () => net(n.copyWith(inboundMptcp: !n.inboundMptcp)),
              ),

              toggle(
                '连接保活',
                Icons.timer_outlined,
                !n.disableKeepAlive,
                () => net(n.copyWith(disableKeepAlive: !n.disableKeepAlive)),
              ),
              number(
                'keep-alive-idle',
                '空闲时间（秒）',
                n.keepAliveIdle,
                (v) => n.copyWith(keepAliveIdle: v),
              ),

              number(
                'keep-alive-interval',
                '探测间隔（秒）',
                n.keepAliveInterval,
                (v) => n.copyWith(keepAliveInterval: v),
              ),
            ],
          ),
          section(
            'TUN 高级路由',
            Icons.router_outlined,
            '路由范围、网络接口与超时',
            () => [
              number(
                'tun.mtu',
                '最大传输单元 MTU',
                n.tunMtu,
                (v) => n.copyWith(tunMtu: v),
              ),

              number(
                'tun.udp-timeout',
                'UDP 超时（秒）',
                n.tunUdpTimeout,
                (v) => n.copyWith(tunUdpTimeout: v),
              ),

              number(
                'tun.icmp-timeout',
                'ICMP 超时（秒）',
                n.tunIcmpTimeout,
                (v) => n.copyWith(tunIcmpTimeout: v),
              ),

              entry(
                'tun.congestion-controller',
                '拥塞控制',
                n.tunCongestionController,
                (v) => n.copyWith(tunCongestionController: v),
              ),
              lines(
                'tun.dns-hijack',
                '接管 DNS 请求',
                n.tunDnsHijack,
                (v) => n.copyWith(tunDnsHijack: v),
              ),

              lines(
                'tun.route-address',
                '包含的路由',
                n.tunRouteAddress,
                (v) => n.copyWith(tunRouteAddress: v),
              ),

              lines(
                'tun.route-exclude-address',
                '排除的路由',
                n.tunRouteExcludeAddress,
                (v) => n.copyWith(tunRouteExcludeAddress: v),
              ),

              lines(
                'tun.include-interface',
                '包含的接口',
                n.tunIncludeInterface,
                (v) => n.copyWith(tunIncludeInterface: v),
              ),

              lines(
                'tun.exclude-interface',
                '排除的接口',
                n.tunExcludeInterface,
                (v) => n.copyWith(tunExcludeInterface: v),
              ),

              toggle(
                '独立 NAT',
                Icons.hub_outlined,
                n.tunEndpointIndependentNat,
                () => net(
                  n.copyWith(
                    tunEndpointIndependentNat: !n.tunEndpointIndependentNat,
                  ),
                ),
              ),

              toggle(
                '禁用 ICMP 转发',
                Icons.block,
                n.tunDisableIcmpForwarding,
                () => net(
                  n.copyWith(
                    tunDisableIcmpForwarding: !n.tunDisableIcmpForwarding,
                  ),
                ),
              ),
            ],
          ),
          section(
            '高级选项',
            Icons.tune,
            '进程匹配、地理数据、客户端与日志',
            () => [
              option(
                '进程匹配',
                AdvancedNetworkConfigModel.findProcessModes,
                n.findProcessMode,
                (v) => n.copyWith(findProcessMode: v),
                labels: const {'always': '始终', 'strict': '严格', 'off': '关闭'},
              ),
              option(
                '日志级别',
                AdvancedNetworkConfigModel.logLevels,
                n.logLevel,
                (v) => n.copyWith(logLevel: v),
                labels: const {
                  'debug': '调试',
                  'info': '信息',
                  'warning': '警告',
                  'error': '错误',
                  'silent': '静默',
                },
              ),
              toggle(
                '记住选中的节点',
                Icons.star_border,
                n.storeSelected,
                () => net(n.copyWith(storeSelected: !n.storeSelected)),
              ),

              toggle(
                'GeoData 模式',
                Icons.public,
                n.geodataMode,
                () => net(n.copyWith(geodataMode: !n.geodataMode)),
              ),

              option(
                '数据加载器',
                AdvancedNetworkConfigModel.geodataLoaders,
                n.geodataLoader,
                (v) => n.copyWith(geodataLoader: v),
                labels: const {'memconservative': '节省内存', 'standard': '标准'},
              ),
              option(
                'GeoSite 匹配器',
                AdvancedNetworkConfigModel.geositeMatchers,
                n.geositeMatcher,
                (v) => n.copyWith(geositeMatcher: v),
              ),
              toggle(
                '支持 ETag',
                Icons.cached,
                n.etagSupport,
                () => net(n.copyWith(etagSupport: !n.etagSupport)),
              ),

              entry(
                'global-ua',
                '全局 User-Agent',
                n.globalUa,
                (v) => n.copyWith(globalUa: v),
                summary: n.globalUa.isNotEmpty ? '已设置' : null,
              ),
              entry(
                'global-client-fingerprint',
                'TLS 指纹',
                n.globalClientFingerprint,
                (v) => n.copyWith(globalClientFingerprint: v),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
