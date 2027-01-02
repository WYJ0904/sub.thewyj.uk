part of 'real_network_screen.dart';

extension _AccessLayout on _RealNetworkScreenState {
  Widget _networkHeader(
    BuildContext context,
    BackendStateSnapshot snap,
    int changes,
    bool restart,
  ) {
    final c = MeridianColors.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            UiTerminology.networkTitle(simple: widget.state.isSimpleMode),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: widget.isDesktopLayout ? 20 : 18,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
        ),
        MeridianReveal(
          open: changes > 0 && _tab != _NetworkTab.yaml,
          builder: () => TextButton(
            onPressed: _applying ? null : _applyDraft,
            child: Text(
              _applying
                  ? '应用中…'
                  : restart
                  ? '校验重载 ($changes)'
                  : '热更新 ($changes)',
            ),
          ),
        ),
        HomeAction(
          '刷新状态',
          Icons.refresh,
          accessBusy(snap)
              ? null
              : () => perform('refresh', () async {
                  final result = await core.refreshSystemNetworkState();
                  message(result.success ? '网络状态已刷新' : '无法刷新网络状态，请稍后重试。');
                }),
        ),
      ],
    );
  }

  Widget _networkTabs(BuildContext context) {
    final c = MeridianColors.of(context);
    return Wrap(
      children: [
        for (final t in _NetworkTab.values)
          Semantics(
            selected: _tab == t,
            button: true,
            child: InkWell(
              key: ValueKey('network-tab-${t.name}'),
              onTap: () {
                if (_tab == t) return;
                if (_tab == _NetworkTab.yaml) _hideYaml();
                if (t == _NetworkTab.yaml && !_configFailed) {
                  if (_draftNeedsSync) {
                    if (!_syncPendingDraft()) return;
                  } else {
                    _refreshYamlEditorText();
                  }
                }
                renderChange(() => _tab = t);
              },
              borderRadius: BorderRadius.circular(6),
              child: AnimatedContainer(
                duration: MeridianMotion.duration(context),
                curve: MeridianMotion.curve,
                constraints: const BoxConstraints(minHeight: 44),
                padding: EdgeInsets.symmetric(
                  horizontal: widget.isDesktopLayout ? 14 : 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: _tab == t ? c.surfaceRaised : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Center(
                  widthFactor: 1,
                  child: Text(
                    t.label,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: _tab == t ? FontWeight.w600 : FontWeight.w400,
                      color: _tab == t ? c.ink : c.inkMuted,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _simpleNetworkOverview(
    BuildContext context,
    BackendStateSnapshot s,
  ) {
    final c = MeridianColors.of(context);
    final sp = core.systemProxy;
    final proxy = s.systemProxy;
    final own = proxy.enabled && proxy.appliedByMeridian;
    final t = s.tun;
    final busy = accessBusy(s);
    final isAndroid = Platform.isAndroid || core.androidBackend != null;
    final muted = TextStyle(fontSize: 13, color: c.inkMuted, height: 1.45);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isAndroid)
          AccessRow(
            label: '接管设备网络',
            icon: Icons.vpn_key_outlined,
            value: s.androidVpnRunning,
            help: UiTerminology.androidVpnHelp,
            detail: core.androidBackend == null
                ? '当前设备不可用'
                : s.androidVpnRunning
                ? '已开启 · 正在保护本机联网'
                : '开启后自动接管设备联网',
            pending:
                pending == 'vpn' ||
                const {'starting', 'stopping'}.contains(s.androidVpnStateLabel),
            onTap: busy || core.androidBackend == null ? null : vpn,
          )
        else ...[
          AccessRow(
            label: UiTerminology.systemProxy(simple: true),
            icon: Icons.language,
            value: own,
            help: UiTerminology.systemProxyHelp,
            detail: !proxy.supported
                ? '当前平台不可用'
                : proxy.enabled && !own
                ? '已开启，由其他应用管理'
                : own
                ? '正在管理浏览器及常用应用联网'
                : '接管浏览器与多数常用应用',
            pending: pending == 'proxy',
            onTap: busy || !proxy.supported ? null : systemProxy,
          ),
          const Divider(),
          AccessRow(
            label: UiTerminology.tun(simple: true),
            icon: Icons.router_outlined,
            value: t.enabled,
            help: UiTerminology.tunHelp,
            detail: t.elevationPending
                ? '正在等待管理员授权'
                : !t.supported
                ? '当前平台不可用'
                : t.enabled
                ? (t.adapterUp ? '已开启 · 正在接管设备网络' : '正在确认状态')
                : t.requiresElevation
                ? '开启时将请求管理员权限'
                : '让所有应用按规则联网',
            pending: t.busy || (pending == 'tun' && !needsTunConsent(s)),
            onTap: busy || !t.supported ? null : tun,
          ),
          if (own && t.enabled) ...[
            const SizedBox(height: 4),
            _notice(c, '应用网络管理和接管设备网络可独立控制，关闭其中一项不会关闭另一项。'),
          ],
          if (proxy.hasPendingRecovery) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                _action(
                  '恢复系统原有网络设置',
                  busy
                      ? null
                      : () => perform('recover', () async {
                          await sp.recoverFromAbnormalExit();
                        }),
                ),
              ],
            ),
          ],
        ],
        const SizedBox(height: 8),
        const Divider(),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Row(
            children: [
              Icon(Icons.dns_outlined, size: 20, color: c.inkMuted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    HelpLabel(
                      '域名解析（DNS）',
                      '简洁模式下由软件采用安全、兼容的推荐配置自动处理，如需自定义可切换到专业模式。',
                      style: TextStyle(fontSize: 15, color: c.ink),
                    ),
                    const SizedBox(height: 2),
                    Text('已由软件自动配置', style: muted),
                  ],
                ),
              ),
              TextButton(
                onPressed: () =>
                    widget.state.setUiMode(UiMode.pro),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 40),
                  foregroundColor: c.inkBody,
                ),
                child: const Text('专业模式'),
              ),
            ],
          ),
        ),
        const Divider(),
        InkWell(
          key: const ValueKey('simple-restore-recommended'),
          borderRadius: BorderRadius.circular(6),
          onTap: () => _previewRestoreRecommended(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Row(
              children: [
                Icon(Icons.settings_backup_restore, size: 20, color: c.accent),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        UiTerminology.restoreRecommendedTitle,
                        style: TextStyle(
                          fontSize: 15,
                          color: c.ink,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '保留全部订阅、节点、收藏与历史记录',
                        style: muted,
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, size: 18, color: c.inkMuted),
              ],
            ),
          ),
        ),
        const Divider(),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => widget.state.setUiMode(UiMode.pro),
            style: TextButton.styleFrom(foregroundColor: c.inkMuted),
            child: const Text('需要自定义端口、协议栈或 YAML？切换到专业模式'),
          ),
        ),
      ],
    );
  }

  Future<void> _previewRestoreRecommended(BuildContext context) async {
    final c = MeridianColors.of(context);
    final confirmed = await showMeridianModal<bool>(
      context: context,
      maxWidth: 440,
      reducedMotion: accessReduced(context),
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              UiTerminology.restoreRecommendedTitle,
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Text(
              '将会恢复以下设置：',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '• 推荐的网络接管方式与路由参数\n• 默认自动 DNS 设置\n• 默认局域网兼容与排除列表',
              style: TextStyle(fontSize: 13.5, color: c.inkBody, height: 1.55),
            ),
            const SizedBox(height: 12),
            Text(
              '执行前会先保存当前设置，失败时可回滚。订阅、节点、收藏、同步记录、历史数据与账户配置不会被清空。',
              style: TextStyle(fontSize: 13, color: c.inkMuted, height: 1.5),
            ),
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('确认恢复'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (confirmed == true && mounted) {
      await perform('restore-recommended', () async {
        final result = await core.restoreRecommendedNetworkSettings();
        message(result.message);
      });
    }
  }

  Widget _access(BuildContext context, BackendStateSnapshot s) {
    final c = MeridianColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (Platform.isAndroid || core.androidBackend != null)
          ..._android(context, c, s)
        else
          ..._windows(context, c, s),
        const Divider(),
        _section(
          context,
          '维护工具',
          Icons.build_outlined,
          () => Wrap(
            spacing: 10,
            runSpacing: 6,
            children: [
              _action(
                '清除 DNS 缓存',
                !s.coreRunning
                    ? null
                    : () => perform('cache', () async {
                        await core.clearDnsCache();
                        message('已提交清理 DNS 缓存请求');
                      }),
              ),
              _action(
                '重置活跃连接',
                !s.coreRunning
                    ? null
                    : () async {
                        if (!await confirm(
                              '重置活跃连接？',
                              '现有连接将中断，应用可能自动重连。',
                              accept: '重置连接',
                            ) ||
                            !mounted) {
                          return;
                        }
                        await perform('reset', () async {
                          await core.backend.resetConnections();
                          message('已提交重置连接请求');
                        });
                      },
              ),
            ],
          ),
        ),
        if (!s.coreRunning && _openSections.contains('维护工具'))
          Text(
            '启动服务后可使用维护工具。',
            style: TextStyle(color: c.inkMuted, fontSize: 13),
          ),
      ],
    );
  }

  Widget _section(
    BuildContext context,
    String title,
    IconData icon,
    Widget Function() content, {
    String? hint,
    String help = '',
  }) {
    final c = MeridianColors.of(context);
    final open = _openSections.contains(title);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: InkWell(
            key: ValueKey('network-$title'),
            borderRadius: BorderRadius.circular(6),
            onTap: () => renderChange(() {
              if (!_openSections.add(title)) _openSections.remove(title);
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: c.inkMuted),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        HelpLabel(
                          title,
                          help,
                          style: TextStyle(fontSize: 15, color: c.ink),
                        ),
                        if (hint != null)
                          Text(
                            hint,
                            style: TextStyle(
                              fontSize: 12,
                              color: c.inkMuted,
                              height: 1.5,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: AnimatedRotation(
                      turns: open ? 0.5 : 0,
                      duration: MeridianMotion.duration(context),
                      curve: MeridianMotion.curve,
                      child: Icon(
                        Icons.expand_more,
                        size: 19,
                        color: c.inkMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        MeridianReveal(
          open: open,
          builder: () => Padding(
            padding: EdgeInsets.fromLTRB(
              widget.isDesktopLayout ? 32 : 0,
              0,
              0,
              16,
            ),
            child: Align(alignment: Alignment.centerLeft, child: content()),
          ),
        ),
      ],
    );
  }

  Widget _action(String label, VoidCallback? onPressed) => TextButton(
    onPressed: pending == null ? onPressed : null,
    style: TextButton.styleFrom(
      minimumSize: const Size(44, 44),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
    child: Text(label),
  );

  Widget _select<T>(
    BuildContext context,
    String title,
    List<T> options,
    T value,
    String Function(T) label,
    ValueChanged<T> change,
  ) {
    final c = MeridianColors.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          const SizedBox(width: 32),
          Expanded(
            child: Text(
              title,
              style: TextStyle(fontSize: 14, color: c.inkBody),
            ),
          ),
          Flexible(
            flex: 2,
            child: Align(
              alignment: Alignment.centerRight,
              child: PopupMenuButton<T>(
                tooltip: title,
                enabled: !accessBusy(core.backendState),
                onSelected: change,
                popUpAnimationStyle: accessReduced(context)
                    ? AnimationStyle.noAnimation
                    : const AnimationStyle(
                        duration: MeridianMotion.layout,
                        reverseDuration: MeridianMotion.feedback,
                      ),
                itemBuilder: (_) => [
                  for (final v in options)
                    CheckedPopupMenuItem(
                      value: v,
                      checked: v == value,
                      child: Text(label(v)),
                    ),
                ],
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          label(value),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, color: c.ink),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(Icons.unfold_more, size: 17, color: c.inkMuted),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _editor(
    BuildContext context,
    TextEditingController controller,
    String label, {
    int lines = 4,
  }) {
    final c = MeridianColors.of(context);
    return TextField(
      controller: controller,
      maxLines: lines,
      style: monoStyle(context, size: 13),
      decoration: InputDecoration(
        filled: true,
        fillColor: c.surfaceSubtle,
        hintText: label,
        contentPadding: const EdgeInsets.all(12),
        border: OutlineInputBorder(
          borderSide: BorderSide.none,
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }

  Widget _notice(MeridianColors c, String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline, color: c.warn, size: 18),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: c.inkBody, fontSize: 13, height: 1.5),
          ),
        ),
      ],
    ),
  );

  List<Widget> _windows(
    BuildContext context,
    MeridianColors c,
    BackendStateSnapshot s,
  ) {
    final sp = core.systemProxy,
        tm = core.tunManager,
        proxy = s.systemProxy,
        t = s.tun;
    final own = proxy.enabled && proxy.appliedByMeridian;
    final busy = accessBusy(s);
    final port = s.coreRunning
        ? core.backend.activeMixedPort
        : core.isolatedConfig.mixedPort;
    final cfg = tm.config;
    return [
      if (proxy.hasPendingRecovery) ...[
        _notice(c, '上次关闭时未能恢复系统代理。可以恢复接管前的设置，或忽略这条记录。'),
        Wrap(
          spacing: 10,
          children: [
            _action(
              '立即恢复',
              busy
                  ? null
                  : () => perform('restore', () async {
                      final r = await sp.recoverFromAbnormalExit();
                      message(r.success ? '已恢复系统代理' : '恢复未完成，请核对系统代理设置。');
                    }),
            ),
            _action(
              '忽略',
              busy ? null : () => perform('ignore', sp.dismissRecoveryRecord),
            ),
          ],
        ),
      ],
      MeridianReveal(
        open: own && t.enabled,
        builder: () => _notice(c, '系统代理和 TUN 已同时开启，关闭其中一项不会关闭另一项。'),
      ),
      AccessRow(
        label: '系统代理',
        icon: Icons.language,
        value: own,
        detail: !proxy.supported
            ? '当前平台不可用'
            : proxy.enabled && !own
            ? '已开启，由其他应用管理。接管前会请求确认。'
            : own
            ? 'Meridian 正在管理系统代理'
            : '让遵循系统代理设置的应用使用 Meridian',
        pending: pending == 'proxy',
        onTap: busy || !proxy.supported ? null : systemProxy,
      ),
      _select(
        context,
        '代理方式',
        SystemProxyMode.values,
        proxy.mode,
        (v) => v.label,
        sp.setProxyMode,
      ),
      _section(
        context,
        '代理排除列表',
        Icons.call_split_outlined,
        () => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _editor(context, _bypassCtrl, '每行一个域名或地址'),
            Wrap(
              spacing: 8,
              children: [
                _action('保存排除列表', () {
                  sp.setBypassDomains(
                    WinInetBypassHelper.parseLines(_bypassCtrl.text),
                  );
                  message('已保存，下次启用系统代理时生效。');
                }),
                _action('恢复默认', () {
                  sp.resetDefaultBypassDomains();
                  _bypassCtrl.text = sp.bypassDomains.join('\n');
                  message('已恢复默认排除列表');
                }),
              ],
            ),
          ],
        ),
        help: '这些地址不经过系统代理',
      ),
      if (proxy.mode == SystemProxyMode.pac)
        _section(
          context,
          'PAC 脚本',
          Icons.code,
          () => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _editor(context, _pacCtrl, '代理自动配置脚本', lines: 6),
              _action('应用脚本', () {
                sp.setCustomPacScript(_pacCtrl.text);
                message('PAC 脚本已更新');
              }),
            ],
          ),
        ),
      const Divider(),
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: AccessRow(
          label: '虚拟网卡 TUN',
          icon: Icons.router_outlined,
          value: t.enabled,
          detail: t.elevationPending
              ? '正在等待管理员授权'
              : !t.supported
              ? '当前平台不可用'
              : t.enabled
              ? t.adapterUp
                    ? '虚拟网卡已启用'
                    : '正在确认网卡状态'
              : t.requiresElevation
              ? '接管设备流量，开启时请求管理员权限'
              : '使用虚拟网卡接管设备流量',
          pending: t.busy || (pending == 'tun' && !needsTunConsent(s)),
          onTap: busy || !t.supported ? null : tun,
        ),
      ),
      MeridianReveal(
        open: t.requiresTakeoverConfirmation && !t.enabled,
        builder: () => _notice(c, '其他代理或 VPN 正在使用网络路由。切换前需要确认。'),
      ),
      _select(
        context,
        '协议栈',
        WindowsTunConfig.supportedStacks,
        cfg.stack,
        (v) => v,
        (v) => tm.updateConfig(cfg.copyWith(stack: v)),
      ),
      _section(
        context,
        '路由设置',
        Icons.alt_route,
        () => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AccessRow(
              label: '自动路由',
              icon: Icons.route_outlined,
              value: cfg.autoRoute,
              onTap: busy
                  ? null
                  : () => tm.updateConfig(
                      cfg.copyWith(autoRoute: !cfg.autoRoute),
                    ),
            ),
            AccessRow(
              label: '严格路由',
              icon: Icons.shield_outlined,
              value: cfg.strictRoute,
              onTap: busy
                  ? null
                  : () => tm.updateConfig(
                      cfg.copyWith(strictRoute: !cfg.strictRoute),
                    ),
            ),
            AccessRow(
              label: '自动识别出口网卡',
              icon: Icons.settings_ethernet,
              value: cfg.autoDetectInterface,
              onTap: busy
                  ? null
                  : () => tm.updateConfig(
                      cfg.copyWith(
                        autoDetectInterface: !cfg.autoDetectInterface,
                      ),
                    ),
            ),
            AccessRow(
              label: 'IPv6 路由',
              icon: Icons.public,
              value: cfg.enableIpv6,
              onTap: busy
                  ? null
                  : () => tm.updateConfig(
                      cfg.copyWith(enableIpv6: !cfg.enableIpv6),
                    ),
            ),
            const SizedBox(height: 12),
            Text(
              '排除网段 · 每行一个 CIDR',
              style: TextStyle(color: c.inkMuted, fontSize: 13),
            ),
            const SizedBox(height: 8),
            _editor(context, _excludeCidrCtrl, '例如 192.168.0.0/16', lines: 3),
            Align(
              alignment: Alignment.centerLeft,
              child: _action(
                '保存 TUN 配置',
                busy
                    ? null
                    : () {
                        final entries = _excludeCidrCtrl.text
                            .split(RegExp(r'[\r\n,;]+'))
                            .map((e) => e.trim())
                            .where((e) => e.isNotEmpty)
                            .toList();
                        final next = cfg.copyWith(routeExcludeAddress: entries);
                        final error = next.validate();
                        if (error != null) {
                          message(error);
                          return;
                        }
                        tm.updateConfig(next);
                        message('已更新 TUN 配置');
                      },
              ),
            ),
          ],
        ),
        help: '自动路由、IPv6 与排除网段',
      ),
      const Divider(),
      _section(
        context,
        '网络适配器',
        Icons.settings_ethernet,
        () => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (tm.adapters.isEmpty) const Text('暂无网卡信息，请刷新状态。'),
            for (final adapter in tm.adapters)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  [
                    '${adapter.name}  ·  ${adapter.isUp ? "已连接" : "已断开"}',
                    adapter.isLikelyTunOrVpn ? 'TUN / VPN' : '物理或其他',
                    if (!core.maskIp) adapter.displayAddresses,
                  ].join('  ·  '),
                  style: TextStyle(fontSize: 13, color: c.inkBody),
                ),
              ),
            if (core.maskIp)
              Text(
                'IP 地址已隐藏',
                style: TextStyle(fontSize: 12, color: c.inkMuted),
              ),
          ],
        ),
      ),
      _section(
        context,
        '桌面与命令行',
        Icons.desktop_windows_outlined,
        () => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AccessRow(
              label: '关闭窗口时最小化到托盘',
              icon: Icons.minimize_outlined,
              value: core.closeToTray,
              onTap: () => core.setCloseToTray(!core.closeToTray),
            ),
            if (proxy.hasConflict) _notice(c, '系统代理或端口存在冲突。请先核对当前管理应用和监听端口。'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final shell in ['powershell', 'cmd'])
                  _action(
                    '复制 ${shell == 'cmd' ? 'CMD' : 'PowerShell'} 命令',
                    () => perform('copy', () async {
                      await Clipboard.setData(
                        ClipboardData(
                          text: WinInetBypassHelper.envCommand(
                            port,
                            shell: shell,
                          ),
                        ),
                      );
                      message('代理环境变量命令已复制');
                    }),
                  ),
                _action(
                  '检查 UWP 回环豁免',
                  () => perform('uwp', () async {
                    final r =
                        await WindowsSystemProxyManager.listUwpLoopbackExemptions();
                    if (mounted) {
                      renderChange(
                        () => _uwpExemptText = r.success ? r.output : '读取失败',
                      );
                    }
                  }),
                ),
                if (t.requiresElevation)
                  _action(
                    '以管理员身份重启',
                    busy
                        ? null
                        : () async {
                            if (await confirm(
                                  '以管理员身份重启？',
                                  'Windows 将请求管理员权限。仅需启用 TUN 时，可以直接使用上方开关。',
                                  accept: '请求重启',
                                ) &&
                                mounted) {
                              final sent = tm.requestElevationRelaunch();
                              message(sent ? '已发出重启请求' : '重启请求未完成');
                            }
                          },
                  ),
              ],
            ),
            if (_uwpExemptText.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _uwpExemptText,
                    style: monoStyle(context, size: 12),
                  ),
                ),
              ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _android(
    BuildContext context,
    MeridianColors c,
    BackendStateSnapshot s,
  ) {
    final cfg = core.androidVpnConfig;
    final available = core.androidBackend != null;
    final busy = accessBusy(s) || !available;
    final query = _appSearchCtrl.text.trim().toLowerCase();
    final apps = [
      for (final a in _installedApps)
        if (query.isEmpty ||
            a.label.toLowerCase().contains(query) ||
            a.packageName.toLowerCase().contains(query))
          a,
    ];
    return [
      AccessRow(
        label: 'Android VPN',
        icon: Icons.vpn_key_outlined,
        value: s.androidVpnRunning,
        detail: !available
            ? '当前设备不可用'
            : switch (s.androidVpnStateLabel) {
                'starting' => '正在建立 VPN 连接',
                'stopping' => '正在断开 VPN',
                'error' =>
                  core.androidVpnError.isNotEmpty
                      ? core.androidVpnError
                      : 'VPN 未能启动，请检查系统授权。',
                _ =>
                  s.androidVpnRunning
                      ? '已连接 · ${core.androidNetworkLabel}'
                      : '开启后通过 VPN 接入设备流量',
              },
        pending:
            pending == 'vpn' ||
            const {'starting', 'stopping'}.contains(s.androidVpnStateLabel),
        onTap: busy ? null : vpn,
      ),
      const SizedBox(height: 6),
      const Divider(),
      const SizedBox(height: 6),
      AccessRow(
        label: '绕过私有局域网',
        icon: Icons.lan_outlined,
        value: cfg.bypassPrivateRoutes,
        onTap: busy
            ? null
            : () => core.setAndroidVpnConfig(
                cfg.copyWith(bypassPrivateRoutes: !cfg.bypassPrivateRoutes),
              ),
      ),
      AccessRow(
        label: '接管 DNS 请求',
        icon: Icons.dns_outlined,
        value: cfg.dnsHijacking,
        onTap: busy
            ? null
            : () => core.setAndroidVpnConfig(
                cfg.copyWith(dnsHijacking: !cfg.dnsHijacking),
              ),
      ),
      AccessRow(
        label: 'IPv6 路由',
        icon: Icons.public,
        value: cfg.ipv6,
        onTap: busy
            ? null
            : () => core.setAndroidVpnConfig(cfg.copyWith(ipv6: !cfg.ipv6)),
      ),
      AccessRow(
        label: '允许其他应用绕过 VPN',
        icon: Icons.call_split_outlined,
        value: cfg.allowBypass,
        onTap: busy
            ? null
            : () => core.setAndroidVpnConfig(
                cfg.copyWith(allowBypass: !cfg.allowBypass),
              ),
      ),
      const Divider(),
      _section(
        context,
        '分应用代理',
        Icons.apps_outlined,
        () => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _select(
              context,
              '范围',
              AndroidAccessControlMode.values,
              cfg.accessControlMode,
              (v) => switch (v) {
                AndroidAccessControlMode.all => '全部应用',
                AndroidAccessControlMode.accept => '仅选定应用',
                AndroidAccessControlMode.reject => '排除选定应用',
              },
              (v) =>
                  core.setAndroidVpnConfig(cfg.copyWith(accessControlMode: v)),
            ),
            if (cfg.accessControlMode != AndroidAccessControlMode.all) ...[
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _appSearchCtrl,
                      onChanged: (_) => renderChange(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search, size: 18),
                        hintText: '搜索应用或包名',
                        filled: true,
                        fillColor: c.surfaceSubtle,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  _action(
                    _includeSystemApps ? '含系统' : '仅用户',
                    _loadingApps
                        ? null
                        : () {
                            renderChange(
                              () => _includeSystemApps = !_includeSystemApps,
                            );
                            unawaited(_loadApps());
                          },
                  ),
                ],
              ),
              if (_loadingApps)
                const LinearProgressIndicator(minHeight: 2)
              else if (_appLoadFailed)
                _action('重新读取应用列表', _loadApps)
              else if (apps.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('未找到匹配应用'),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: apps.length,
                    itemBuilder: (ctx, i) {
                      final app = apps[i];
                      return CheckboxListTile(
                        value: cfg.accessControlPackages.contains(
                          app.packageName,
                        ),
                        title: Text(
                          app.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          app.packageName,
                          style: TextStyle(color: c.inkMuted, fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onChanged: busy
                            ? null
                            : (v) {
                                final next = Set<String>.from(
                                  cfg.accessControlPackages,
                                );
                                if (v == true) {
                                  next.add(app.packageName);
                                } else {
                                  next.remove(app.packageName);
                                }
                                core.setAndroidVpnConfig(
                                  cfg.copyWith(accessControlPackages: next),
                                );
                              },
                      );
                    },
                  ),
                ),
            ],
          ],
        ),
        hint: cfg.accessControlMode.label,
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        minLeadingWidth: 20,
        horizontalTitleGap: 12,
        leading: Icon(
          Icons.battery_saver_outlined,
          size: 20,
          color: c.inkMuted,
        ),
        title: const Text('电池优化设置', style: TextStyle(fontSize: 15)),
        trailing: Icon(Icons.open_in_new, size: 17, color: c.inkMuted),
        onTap: busy
            ? null
            : () => perform('battery', core.openAndroidBatterySettings),
      ),
    ];
  }
}
