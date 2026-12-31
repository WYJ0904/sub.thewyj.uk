part of 'network_dns_tabs.dart';

class DnsDiagnosticsTab extends StatefulWidget {
  const DnsDiagnosticsTab({
    super.key,
    required this.core,
    required this.config,
    this.template = false,
  });
  final CoreSessionController core;
  final FullNetworkDnsConfig config;
  final bool template;
  @override
  State<DnsDiagnosticsTab> createState() => _DnsDiagnosticsTabState();
}

class _DnsDiagnosticsTabState extends State<DnsDiagnosticsTab> {
  final _domain = TextEditingController(text: 'example.com');
  final _manual = TextEditingController(text: '223.5.5.5');
  DnsQueryType _type = DnsQueryType.a;
  String? _selection;
  bool _running = false, _picker = false;
  DnsDiagnosticResult? _result;
  String _issue = '';
  String get _target => _selection ?? _manual.text.trim();
  @override
  void dispose() {
    _domain.dispose();
    _manual.dispose();
    super.dispose();
  }

  String _display(String value) {
    final address = InternetAddress.tryParse(value);
    return widget.core.maskIp && address != null
        ? maskIpAddress(value)
        : LogRedactor.redact(value);
  }

  String _serverName(String server) {
    final kind = classifyDnsServerProtocol(server).label;
    final base = server.split('#').first;
    final uri = Uri.tryParse(base.contains('://') ? base : 'udp://$base');
    final host = uri?.host ?? '';
    return host.isEmpty ? kind : '$kind · ${_display(host)}';
  }

  void _edited() {
    if (_issue.isNotEmpty || _result != null) {
      setState(() {
        _issue = '';
        _result = null;
      });
    }
  }

  Future<void> _query() async {
    if (_running) return;
    final domain = _domain.text.trim(), server = _target;
    if (domain.isEmpty ||
        domain.contains(RegExp(r'\s|://|/')) ||
        server.isEmpty) {
      setState(() {
        _result = null;
        _issue = server.isEmpty ? '请填写或选择 DNS 服务器。' : '请填写域名，不含协议和路径。';
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _running = true;
      _issue = '';
      _result = null;
      _picker = false;
    });
    try {
      final listen = widget.config.dns.listen.trim();
      final response = await widget.core.runDnsDiagnostic(
        domain: domain,
        server: server,
        type: _type,
        localMihomoDnsListen: listen.isEmpty ? null : listen,
      );
      if (mounted) setState(() => _result = response);
    } catch (_) {
      if (mounted) setState(() => _issue = '未能完成查询，请检查服务器地址和网络。');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Widget _input(
    String label,
    TextEditingController ctrl,
    MeridianColors c, {
    bool server = false,
  }) {
    final selected = server ? _selection : null;
    final masked = selected != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 13, color: c.inkMuted)),
        const SizedBox(height: 7),
        Container(
          decoration: BoxDecoration(
            color: c.surfaceSubtle,
            borderRadius: BorderRadius.circular(7),
          ),
          constraints: const BoxConstraints(minHeight: 46),
          child: Row(
            children: [
              const SizedBox(width: 12),
              Icon(
                server ? Icons.dns_outlined : Icons.language,
                size: 18,
                color: c.inkMuted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: masked
                    ? Text(
                        _serverName(selected),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.ink, fontSize: 14),
                      )
                    : TextField(
                        enabled: !_running,
                        controller: ctrl,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        onChanged: (_) => _edited(),
                        onSubmitted: (_) => _query(),
                        style: monoStyle(context, size: 14),
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          hintText: server ? '服务器地址' : 'example.com',
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 12,
                          ),
                        ),
                      ),
              ),
              if (masked)
                HomeAction(
                  '改为手动输入',
                  Icons.edit_outlined,
                  _running
                      ? null
                      : () => setState(() {
                          _selection = null;
                          _result = null;
                          _issue = '';
                        }),
                ),
              const SizedBox(width: 8),
            ],
          ),
        ),
      ],
    );
  }

  Widget _details(MeridianColors c, DnsDiagnosticResult result) {
    String text(String raw) => LogRedactor.sanitizeError(
      raw,
      extraSecrets: [result.server, _target],
    ).split('\n').first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              result.success ? '查询完成' : '查询失败',
              style: TextStyle(
                fontSize: 15,
                color: result.success ? c.ok : c.danger,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              '${_display(result.domain)} · ${result.queryType.label}',
              style: TextStyle(color: c.inkBody, fontSize: 14),
            ),
            Text(
              [
                result.protocol.label,
                if (result.rcodeName.isNotEmpty &&
                    (result.success || result.rcode != 0))
                  result.rcodeName,
                '${result.elapsedMs} ms',
              ].join(' · '),
              style: TextStyle(color: c.inkMuted, fontSize: 13),
            ),
          ],
        ),
        if (result.error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              text(result.error),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: c.danger, fontSize: 13),
            ),
          ),
        if (result.note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              text(result.note),
              style: TextStyle(color: c.inkMuted, fontSize: 13),
            ),
          ),
        if (result.success && result.answers.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text('服务器已响应，没有返回这类记录。'),
          ),
        for (final a in result.answers)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_display(a.name)} · ${a.type} · TTL ${a.ttl} 秒',
                  style: TextStyle(color: c.inkMuted, fontSize: 12),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  _display(a.data),
                  style: monoStyle(context, size: 14),
                ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context),
        core = widget.core,
        d = widget.config.dns;
    final sources = <String>{
      if (d.listen.trim().isNotEmpty) 'udp://${d.listen.trim()}',
      ...d.allConfiguredServers,
    }.toList();
    final history = core.dnsQueryHistory;
    final running = core.backendState.coreRunning;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (ctx, box) {
            final domain = _input('查询域名', _domain, c),
                server = _input('DNS 服务器', _manual, c, server: true);
            return box.maxWidth >= 600
                ? Row(
                    children: [
                      Expanded(child: domain),
                      const SizedBox(width: 18),
                      Expanded(child: server),
                    ],
                  )
                : Column(
                    children: [domain, const SizedBox(height: 14), server],
                  );
          },
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (ctx, box) {
            final types = Wrap(
              spacing: 2,
              runSpacing: 4,
              children: [
                for (final type in DnsQueryType.values)
                  Semantics(
                    button: true,
                    selected: type == _type,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: _running
                          ? null
                          : () {
                              if (type != _type) {
                                setState(() {
                                  _type = type;
                                  _issue = '';
                                  _result = null;
                                });
                              }
                            },
                      child: AnimatedContainer(
                        duration: MeridianMotion.duration(context),
                        curve: MeridianMotion.curve,
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: type == _type
                              ? c.surfaceRaised
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Center(
                          widthFactor: 1,
                          heightFactor: 1,
                          child: Text(
                            type.label,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: type == _type
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: type == _type ? c.ink : c.inkMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
            final submit = FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size(112, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(7),
                ),
              ),
              onPressed: _running ? null : _query,
              icon: Icon(_running ? Icons.schedule : Icons.search, size: 18),
              label: Text(_running ? '查询中…' : '查询'),
            );
            return box.maxWidth >= 510
                ? Row(
                    children: [
                      Expanded(child: types),
                      submit,
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [types, const SizedBox(height: 12), submit],
                  );
          },
        ),
        const SizedBox(height: 8),
        InkWell(
          key: const ValueKey('network-可选服务器'),
          onTap: sources.isEmpty || _running
              ? null
              : () => setState(() => _picker = !_picker),
          borderRadius: BorderRadius.circular(6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                Icon(Icons.storage_outlined, color: c.inkMuted, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.template ? '默认草稿中的服务器' : '从配置选择服务器',
                    style: TextStyle(fontSize: 14, color: c.inkBody),
                  ),
                ),
                Text(
                  '${sources.length} 项',
                  style: TextStyle(color: c.inkMuted, fontSize: 13),
                ),
                const SizedBox(width: 8),
                AnimatedRotation(
                  turns: _picker ? 0.5 : 0,
                  duration: MeridianMotion.duration(context),
                  curve: MeridianMotion.curve,
                  child: Icon(Icons.expand_more, size: 18, color: c.inkMuted),
                ),
                const SizedBox(width: 10),
              ],
            ),
          ),
        ),
        MeridianReveal(
          open: _picker,
          builder: () => Column(
            children: [
              for (final (i, server) in sources.indexed)
                ListTile(
                  contentPadding: const EdgeInsets.only(left: 28, right: 12),
                  title: Text(
                    '${i + 1}  ${_serverName(server)}',
                    style: TextStyle(fontSize: 14, color: c.ink),
                  ),
                  trailing: _selection == server
                      ? Icon(Icons.check, color: c.accent, size: 18)
                      : null,
                  onTap: _running
                      ? null
                      : () => setState(() {
                          _selection = server;
                          _picker = false;
                          _issue = '';
                          _result = null;
                        }),
                ),
            ],
          ),
        ),
        MeridianReveal(
          open: _running,
          builder: () => const LinearProgressIndicator(minHeight: 2),
        ),
        if (_issue.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              _issue,
              style: TextStyle(color: c.danger, fontSize: 14),
            ),
          ),
        if (_result case final result?)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: _details(c, result),
          ),
        const SizedBox(height: 12),
        const Divider(),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '实时 DNS 记录',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                onPressed: history.isEmpty ? null : core.clearDnsQueryHistory,
                child: const Text('清空记录'),
              ),
            ],
          ),
        ),
        if (history.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              running ? '暂无 DNS 记录。' : '服务未启动，仍可手动查询。',
              style: TextStyle(color: c.inkMuted, fontSize: 14, height: 1.6),
            ),
          )
        else
          for (final e in history.take(30))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_display(e.domain)} · ${e.qtype}',
                          style: TextStyle(color: c.ink, fontSize: 14),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          e.answers.isEmpty
                              ? e.rcode
                              : e.answers.map(_display).join(', '),
                          style: monoStyle(
                            context,
                            size: 12,
                            color: c.inkMuted,
                          ),
                        ),
                        if (e.initiator.isNotEmpty)
                          Text(
                            LogRedactor.sanitizeError(e.initiator)
                                .split(RegExp(r'[/\\]'))
                                .last,
                            style: TextStyle(color: c.inkMuted, fontSize: 12),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '${e.elapsedMs} ms',
                    style: monoStyle(context, size: 12, color: c.inkBody),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}
