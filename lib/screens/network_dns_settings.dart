part of 'real_network_screen.dart';

extension _DnsLayout on _RealNetworkScreenState {
  Widget _dnsSettings(BuildContext context, BackendStateSnapshot snapshot) {
    final c = MeridianColors.of(context);
    if (_readingConfig) return const LinearProgressIndicator(minHeight: 2);
    if (_configFailed ||
        _configProfileId != widget.state.profileManager?.activeProfile?.id) {
      return Column(
        children: [
          _notice(
            c,
            _configFailed ? '无法读取 DNS 配置，请检查订阅文件。' : '订阅已切换，需要重新读取配置。',
          ),
          _action('重新读取', _loadActiveYamlConfig),
        ],
      );
    }
    if (_hasUnsynced) {
      return _notice(c, 'YAML 有未同步的编辑，请先在「YAML 联动」中解析。');
    }
    final d = _draftConfig.dns;
    final filter = d.fallbackFilter;
    final dirty = _savedConfig
        .diffApplyMode(_savedConfig.copyWith(dns: d))
        .isNotEmpty;
    final issues = d.validate();
    void change(DnsConfigModel next) =>
        _onDraftConfigChanged(_draftConfig.copyWith(dns: next));
    Widget toggle(
      String name,
      IconData icon,
      bool value,
      DnsConfigModel Function(bool) update, {
      String hint = '',
    }) => AccessRow(
      label: name,
      icon: icon,
      help: hint,
      value: value,
      onTap: () => change(update(!value)),
    );
    Widget group(
      String name,
      IconData icon,
      String hint,
      List<Widget> Function() items,
    ) => _section(
      context,
      name,
      icon,
      () => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: items(),
      ),
      hint: name == '其他服务器' ? hint : null,
      help: name == '其他服务器' ? '' : hint,
    );
    Widget field(
      String key,
      String title,
      String raw,
      DnsConfigModel Function(String) update, {
      String? summary,
      String? hint,
      bool multiline = false,
      bool number = false,
      bool policy = false,
    }) {
      String? error(String text) {
        if (number && (int.tryParse(text) == null || int.parse(text) < 0)) {
          return '请输入非负整数';
        }
        if (policy) {
          final keys = <String>{};
          for (final line in NetworkDraftText.lines(text)) {
            final i = line.indexOf('=');
            if (i < 1 ||
                line.substring(0, i).trim().isEmpty ||
                line.substring(i + 1).split(',').any((v) => v.trim().isEmpty)) {
              return '每行填写一个域名或规则和对应服务器，用等号分隔。';
            }
            if (!keys.add(line.substring(0, i).trim())) return '同一规则的服务器请写在一行。';
          }
        }
        for (final issue in update(text).validate()) {
          if (!issue.isWarning &&
              (issue.field == key || issue.field.startsWith('$key['))) {
            if (number) return issue.message;
            if (key == 'listen') return '请输入地址与端口，例如 127.0.0.1:1053';
            if (key.contains('range') || key.contains('cidr')) {
              return '请检查网段的地址和前缀长度。';
            }
            return '请检查服务器地址或协议。';
          }
        }
        return null;
      }

      return _draftField(
        context,
        'dns-$key',
        title,
        raw,
        (result) => change(update(result)),
        error: error,
        summary: summary,
        hint: hint,
        number: number,
        multiline: multiline,
      );
    }

    Widget number(
      String key,
      String title,
      int value,
      DnsConfigModel Function(int) fn,
    ) => field(key, title, '$value', (v) => fn(int.parse(v)), number: true);
    Widget list(
      String key,
      String title,
      List<String> values,
      DnsConfigModel Function(List<String>) fn, {
      bool server = false,
      bool csv = false,
      String? help,
    }) {
      final protocols = server
          ? values
                .map((s) => classifyDnsServerProtocol(s).label)
                .toSet()
                .join(' / ')
          : '';
      return field(
        key,
        title,
        values.join(csv ? ', ' : '\n'),
        (v) => fn(csv ? NetworkDraftText.csv(v) : NetworkDraftText.lines(v)),
        multiline: true,
        summary: values.isEmpty
            ? '未设置'
            : '${values.length} 项${protocols.isEmpty ? '' : ' · $protocols'}',
        hint:
            help ??
            (csv
                ? '多项之间使用逗号分隔。'
                : server
                ? '每行一个服务器地址，支持 UDP、TCP、DoH、DoH3、DoT、DoQ、DHCP 和系统 DNS。'
                : '每行填写一项。'),
      );
    }

    Widget policy(
      String key,
      String title,
      Map<String, List<String>> value,
      DnsConfigModel Function(Map<String, List<String>>) fn,
    ) => field(
      key,
      title,
      NetworkDraftText.format(value),
      (v) => fn(NetworkDraftText.policy(v)),
      multiline: true,
      policy: true,
      summary: value.isEmpty ? '未设置' : '${value.length} 条',
      hint: '每行一条，例如 +.example.com = 1.1.1.1, 8.8.8.8',
    );
    String count(List<String> items) =>
        items.isEmpty ? '未设置' : '${items.length} 个';
    final invalid = issues
        .where((i) => !i.isWarning)
        .map((i) => i.field.split('[').first)
        .toSet();
    return AbsorbPointer(
      absorbing: _applying,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_template) _notice(c, '暂无本地配置，以下为默认草稿。'),
          if (invalid.isNotEmpty)
            _notice(c, '请检查 ${invalid.length} 项 DNS 参数：${invalid.join('、')}。'),
          MeridianReveal(
            open: issues.any((i) => i.isWarning),
            builder: () => _notice(c, '查询遵循分流规则时，建议单独设置节点域名服务器，避免循环解析。'),
          ),
          MeridianReveal(
            open: dirty,
            builder: () => Row(
              children: [
                Expanded(
                  child: Text(
                    _applying ? '正在应用 DNS 更改…' : 'DNS 更改尚未应用',
                    style: TextStyle(fontSize: 13, color: c.accent),
                  ),
                ),
                _action('撤销 DNS 更改', () => change(_savedConfig.dns)),
              ],
            ),
          ),
          toggle(
            '内置 DNS',
            Icons.dns_outlined,
            d.enable,
            (v) => d.copyWith(enable: v),
            hint: '由 Meridian 解析域名，修改后需应用配置。',
          ),
          _select(
            context,
            '解析模式',
            DnsConfigModel.enhancedModes,
            d.enhancedMode,
            (v) => switch (v) {
              'fake-ip' => 'Fake-IP',
              'redir-host' => 'Redir-Host',
              'normal' => '普通',
              _ => v,
            },
            (v) => change(d.copyWith(enhancedMode: v)),
          ),
          list(
            'nameserver',
            '主服务器',
            d.nameserver,
            (v) => d.copyWith(nameserver: v),
            server: true,
          ),
          const Divider(),
          group(
            '其他服务器',
            Icons.storage_outlined,
            '备用 ${count(d.fallback)} · 直连 ${count(d.directNameserver)} · 节点 ${count(d.proxyServerNameserver)}',
            () => [
              list(
                'default-nameserver',
                '引导服务器',
                d.defaultNameserver,
                (v) => d.copyWith(defaultNameserver: v),
                server: true,
                help: '用于解析 DNS 服务器自身的域名，每行一个地址。',
              ),
              list(
                'fallback',
                '备用服务器',
                d.fallback,
                (v) => d.copyWith(fallback: v),
                server: true,
              ),
              list(
                'direct-nameserver',
                '直连域名服务器',
                d.directNameserver,
                (v) => d.copyWith(directNameserver: v),
                server: true,
              ),
              list(
                'proxy-server-nameserver',
                '节点域名服务器',
                d.proxyServerNameserver,
                (v) => d.copyWith(proxyServerNameserver: v),
                server: true,
              ),
              toggle(
                '按需查询备用服务器',
                Icons.schedule_outlined,
                d.fallbackLazyQuery,
                (v) => d.copyWith(fallbackLazyQuery: v),
              ),
              toggle(
                '直连查询遵循域名策略',
                Icons.route_outlined,
                d.directNameserverFollowPolicy,
                (v) => d.copyWith(directNameserverFollowPolicy: v),
              ),
              toggle(
                '附加 Android 系统 DNS',
                Icons.android,
                d.appendSystemDns,
                (v) => d.copyWith(appendSystemDns: v),
              ),
            ],
          ),
          group(
            '查询偏好',
            Icons.tune,
            'IPv6、分流规则、HTTP/3 与 Hosts',
            () => [
              toggle(
                '查询 IPv6 地址',
                Icons.public,
                d.ipv6,
                (v) => d.copyWith(ipv6: v),
              ),
              number(
                'ipv6-timeout',
                'IPv6 超时（毫秒）',
                d.ipv6Timeout,
                (v) => d.copyWith(ipv6Timeout: v),
              ),
              toggle(
                '遵循分流规则',
                Icons.alt_route,
                d.respectRules,
                (v) => d.copyWith(respectRules: v),
              ),
              toggle(
                '优先使用 HTTP/3',
                Icons.speed_outlined,
                d.preferH3,
                (v) => d.copyWith(preferH3: v),
              ),
              toggle(
                '使用配置中的 Hosts',
                Icons.list_alt,
                d.useHosts,
                (v) => d.copyWith(useHosts: v),
              ),
              toggle(
                '使用系统 Hosts',
                Icons.computer_outlined,
                d.useSystemHosts,
                (v) => d.copyWith(useSystemHosts: v),
              ),
            ],
          ),
          group(
            'Fake-IP',
            Icons.hub_outlined,
            '地址范围、映射保留与过滤列表',
            () => [
              toggle(
                '重启后保留地址映射',
                Icons.save_outlined,
                d.storeFakeIp,
                (v) => d.copyWith(storeFakeIp: v),
              ),
              field(
                'fake-ip-range',
                'IPv4 网段',
                d.fakeIpRange,
                (v) => d.copyWith(fakeIpRange: v),
              ),
              field(
                'fake-ip-range6',
                'IPv6 网段',
                d.fakeIpRange6,
                (v) => d.copyWith(fakeIpRange6: v),
              ),
              number(
                'fake-ip-ttl',
                '生存时间（秒）',
                d.fakeIpTtl,
                (v) => d.copyWith(fakeIpTtl: v),
              ),
              _select(
                context,
                '过滤模式',
                DnsConfigModel.fakeIpFilterModes,
                d.fakeIpFilterMode,
                (v) => switch (v) {
                  'blacklist' => '黑名单',
                  'whitelist' => '白名单',
                  'rule' => '规则',
                  _ => v,
                },
                (v) => change(d.copyWith(fakeIpFilterMode: v)),
              ),
              list(
                'fake-ip-filter',
                '过滤列表',
                d.fakeIpFilter,
                (v) => d.copyWith(fakeIpFilter: v),
              ),
            ],
          ),
          group(
            '域名策略与回退条件',
            Icons.call_split_outlined,
            '按域名、地区或网段指定解析方式',
            () => [
              policy(
                'nameserver-policy',
                '域名策略',
                d.nameserverPolicy,
                (v) => d.copyWith(nameserverPolicy: v),
              ),
              policy(
                'proxy-server-nameserver-policy',
                '节点域名策略',
                d.proxyServerNameserverPolicy,
                (v) => d.copyWith(proxyServerNameserverPolicy: v),
              ),
              const Divider(),
              toggle(
                '按 IP 所在地区过滤',
                Icons.public,
                filter.geoip,
                (v) => d.copyWith(fallbackFilter: filter.copyWith(geoip: v)),
              ),
              field(
                'geoip-code',
                '地区代码',
                filter.geoipCode,
                (v) =>
                    d.copyWith(fallbackFilter: filter.copyWith(geoipCode: v)),
              ),
              list(
                'geosite',
                '站点分类',
                filter.geosite,
                (v) => d.copyWith(fallbackFilter: filter.copyWith(geosite: v)),
                csv: true,
              ),
              list(
                'fallback-filter.ipcidr',
                '回退网段',
                filter.ipcidr,
                (v) => d.copyWith(fallbackFilter: filter.copyWith(ipcidr: v)),
              ),
              list(
                'domain',
                '回退域名',
                filter.domain,
                (v) => d.copyWith(fallbackFilter: filter.copyWith(domain: v)),
              ),
            ],
          ),
          const Divider(),
          group(
            '监听与缓存',
            Icons.memory_outlined,
            '监听地址、路由标记与缓存管理',
            () => [
              field(
                'listen',
                '监听地址',
                d.listen,
                (v) => d.copyWith(listen: v),
                summary: d.listen.isEmpty
                    ? '未设置'
                    : core.maskIp
                    ? '已隐藏'
                    : null,
                hint: '例如 127.0.0.1:1053，留空则不额外监听端口。',
              ),
              number(
                'listen-routing-mark',
                '路由标记',
                d.listenRoutingMark,
                (v) => d.copyWith(listenRoutingMark: v),
              ),
              _select(
                context,
                '缓存算法',
                DnsConfigModel.cacheAlgorithms,
                d.cacheAlgorithm,
                (v) => v.toUpperCase(),
                (v) => change(d.copyWith(cacheAlgorithm: v)),
              ),
              number(
                'cache-max-size',
                '缓存上限',
                d.cacheMaxSize,
                (v) => d.copyWith(cacheMaxSize: v),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: _action(
                  '清除 DNS 缓存',
                  !snapshot.coreRunning || accessBusy(snapshot)
                      ? null
                      : () => perform('cache', () async {
                          await core.clearDnsCache();
                          message('已提交清理 DNS 缓存请求');
                        }),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
