part of 'real_logs_screen.dart';

class _SmartDiagnostics extends StatefulWidget {
  const _SmartDiagnostics({
    required this.core,
    required this.sanitize,
    this.simple = false,
    this.state,
    this.onOpenTab,
  });
  final CoreSessionController core;
  final String Function(String) sanitize;
  final bool simple;
  final PrototypeState? state;
  final ValueChanged<NavTab>? onOpenTab;
  @override
  State<_SmartDiagnostics> createState() => _SmartDiagnosticsState();
}

class _SmartDiagnosticsState extends State<_SmartDiagnostics> {
  String? expanded;
  DiagnosticDomain? category;
  bool _busyAction = false;
  CoreSessionController get core => widget.core;

  @override
  Widget build(BuildContext context) => UiSlice(
    listenable: Listenable.merge([
      core,
      if (widget.state?.profileManager != null) widget.state!.profileManager!,
      if (widget.state?.appUpdateService != null)
        widget.state!.appUpdateService!,
    ]),
    select: () {
      final snap = core.backendState;
      final pm = widget.state?.profileManager;
      final upd = widget.state?.appUpdateService?.state;
      return (
        snap.contractVersion,
        snap.coreRunning,
        snap.coreLifecycle,
        snap.exit.verificationState,
        snap.androidVpnRunning,
        snap.androidVpnStateLabel,
        snap.tun.enabled,
        snap.tun.adapterUp,
        snap.systemProxy.enabled,
        snap.systemProxy.appliedByMeridian,
        snap.systemProxy.hasPendingRecovery,
        snap.selectedNodeName,
        snap.nodeDelays[snap.selectedNodeName]?.state,
        core.maskIp,
        core.lastError,
        core.lastConfigRollbackStatus,
        core.lastConfigRollbackDetail,
        core.androidVpnError,
        core.systemProxy.conflictReport?.hasConflict,
        core.systemProxy.conflictReport?.warnings.join('；'),
        pm?.profilesLoadFailed,
        pm?.profiles.length,
        pm?.profiles.where((p) => !p.lastUpdateSucceeded).length,
        upd?.status,
      );
    },
    builder: (ctx, _) => ListenableBuilder(
      listenable: core.logStore,
      builder: (ctx, _) {
        if (core.backendState.contractVersion != 1) {
          return const Center(child: Text('服务版本与诊断页不兼容。'));
        }
        if (widget.simple) {
          final pm = widget.state?.profileManager;
          final items = core.diagnoseSimpleState(
            profilesLoadFailed: pm?.profilesLoadFailed ?? false,
            profiles: pm?.profiles ?? const [],
            updateState: widget.state?.appUpdateService?.state,
          );
          return _simpleContent(items);
        }
        return _content(core.diagnoseCurrentState());
      },
    ),
  );

  Future<void> _runSimpleAction(SimpleDiagnosticAction action) async {
    if (_busyAction) return;
    final messenger = widget.state;
    switch (action) {
      case SimpleDiagnosticAction.pickNode:
        widget.onOpenTab?.call(NavTab.nodes);
      case SimpleDiagnosticAction.openSubscriptions:
        widget.onOpenTab?.call(NavTab.subscriptions);
      case SimpleDiagnosticAction.openNetwork:
        widget.onOpenTab?.call(NavTab.networkDns);
      case SimpleDiagnosticAction.retryUpdate:
        AppUpdateHost.check(context);
      case SimpleDiagnosticAction.reconnect:
        setState(() => _busyAction = true);
        try {
          if (core.backendState.coreRunning) {
            await core.verifyExit();
          } else {
            await core.startCore();
          }
          messenger?.notifyMockAction('已尝试重新连接，请核对当前状态。');
        } catch (_) {
          messenger?.notifyMockAction('重新连接失败，请查看详情日志。');
        } finally {
          if (mounted) setState(() => _busyAction = false);
        }
      case SimpleDiagnosticAction.restoreRecommended:
        setState(() => _busyAction = true);
        try {
          final res = await core.restoreRecommendedNetworkSettings();
          messenger?.notifyMockAction(res.message);
        } finally {
          if (mounted) setState(() => _busyAction = false);
        }
      case SimpleDiagnosticAction.none:
        break;
    }
  }

  Widget _simpleContent(List<SimpleDiagnosticItem> items) {
    final c = MeridianColors.of(context);
    final muted = TextStyle(color: c.inkMuted, fontSize: 13, height: 1.5);
    final store = core.logStore;
    final hasData = store.entryCount > 0 || items.isNotEmpty;
    return ListView(
      key: const PageStorageKey('smart-diagnostics-simple'),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          children: [
            Text(
              items.isEmpty ? '暂未发现异常' : '发现 ${items.length} 个需要关注的问题',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 15,
                color: c.ink,
              ),
            ),
            TextButton(
              onPressed: _busyAction
                  ? null
                  : () => _runSimpleAction(
                      SimpleDiagnosticAction.restoreRecommended,
                    ),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 36),
                foregroundColor: c.inkBody,
              ),
              child: const Text(UiTerminology.restoreRecommendedTitle),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '诊断结果仅依据本机真实状态与检查生成；无法确认时会明确提示。',
          style: muted,
        ),
        const SizedBox(height: 10),
        const Divider(height: 1),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 56),
            child: Column(
              children: [
                Icon(
                  hasData
                      ? Icons.fact_check_outlined
                      : Icons.manage_search_outlined,
                  size: 29,
                  color: c.inkMuted,
                ),
                const SizedBox(height: 14),
                Text(
                  hasData ? '当前记录未发现异常' : '暂无诊断数据',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    color: c.ink,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '如果遇到连接问题，请先尝试重新连接后再查看此处。',
                  textAlign: TextAlign.center,
                  style: muted,
                ),
              ],
            ),
          ),
        for (final item in items)
          _SimpleFindingRow(
            key: ValueKey('simple-finding-${item.id}'),
            item: item,
            open: expanded == item.id,
            busy: _busyAction,
            toggle: () =>
                setState(() => expanded = expanded == item.id ? null : item.id),
            sample: expanded == item.id
                ? widget.sanitize(item.technicalDetail)
                : '',
            onAction: _runSimpleAction,
          ),
      ],
    );
  }

  Widget _content(List<DiagnosticFinding> findings) {
    final c = MeridianColors.of(context);
    final muted = TextStyle(color: c.inkMuted, fontSize: 13, height: 1.5);
    final store = core.logStore;
    final counts = {for (final d in DiagnosticDomain.values) d: 0};
    for (final f in findings) {
      counts[f.domain] = counts[f.domain]! + f.occurrenceCount;
    }
    final filtered = findings
        .where((f) => category == null || f.domain == category)
        .toList();
    final hasData = store.entryCount > 0 || findings.isNotEmpty;
    final idle = !core.backendState.coreRunning;
    final mode = category;
    final filter = PopupMenuButton<int>(
      key: const ValueKey('diagnostics-filter'),
      tooltip: '诊断类别',
      color: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
      popUpAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: MeridianMotion.layout,
              reverseDuration: MeridianMotion.feedback,
              curve: MeridianMotion.curve,
            ),
      onSelected: (i) => setState(() {
        category = i < 0 ? null : DiagnosticDomain.values[i];
        expanded = null;
      }),
      itemBuilder: (_) => [
        CheckedPopupMenuItem(
          value: -1,
          checked: mode == null,
          child: const Text('全部类别'),
        ),
        for (final d in DiagnosticDomain.values)
          CheckedPopupMenuItem(
            value: d.index,
            checked: d == mode,
            child: Text('${d.label}  ·  ${counts[d]} 次'),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              mode?.label ?? '全部类别',
              style: TextStyle(
                fontSize: 14,
                color: mode == null ? c.inkBody : c.accent,
              ),
            ),
            Icon(Icons.expand_more, size: 18, color: c.inkMuted),
          ],
        ),
      ),
    );
    return ListView(
      key: const PageStorageKey('smart-diagnostics'),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          children: [
            Text(
              '${filtered.length} 项诊断发现',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 15,
                color: c.ink,
              ),
            ),
            filter,
          ],
        ),
        if (store.isPaused || idle || store.droppedCount > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              [
                if (idle) '服务未启动',
                if (store.isPaused) '日志已暂停，缓冲 ${store.pausedBufferedCount} 条',
                if (store.droppedCount > 0) '已移出 ${store.droppedCount} 条旧日志',
              ].join('  ·  '),
              style: muted,
            ),
          ),
        const Divider(height: 1),
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 56),
            child: Column(
              children: [
                Icon(
                  hasData
                      ? Icons.fact_check_outlined
                      : Icons.manage_search_outlined,
                  size: 29,
                  color: c.inkMuted,
                ),
                const SizedBox(height: 14),
                Text(
                  !hasData
                      ? '暂无诊断数据'
                      : mode == null
                      ? '当前记录未发现匹配的问题'
                      : '此类别暂无匹配记录',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    color: c.ink,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (mode != null)
                  TextButton(
                    onPressed: () => setState(() => category = null),
                    child: const Text('查看全部'),
                  ),
              ],
            ),
          ),
        for (final f in filtered)
          _FindingRow(
            key: ValueKey(f.id),
            item: f,
            open: expanded == f.id,
            toggle: () =>
                setState(() => expanded = expanded == f.id ? null : f.id),
            sample: expanded == f.id ? widget.sanitize(f.sampleLine) : '',
          ),
      ],
    );
  }
}

class _SimpleFindingRow extends StatelessWidget {
  const _SimpleFindingRow({
    super.key,
    required this.item,
    required this.open,
    required this.busy,
    required this.toggle,
    required this.sample,
    required this.onAction,
  });

  final SimpleDiagnosticItem item;
  final bool open, busy;
  final VoidCallback toggle;
  final String sample;
  final ValueChanged<SimpleDiagnosticAction> onAction;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final (tone, icon) = switch (item.severity) {
      DiagnosticSeverity.critical => (c.danger, Icons.error_outline),
      DiagnosticSeverity.warning => (c.warn, Icons.warning_amber_rounded),
      DiagnosticSeverity.info => (c.accent, Icons.info_outline),
    };
    final muted = TextStyle(fontSize: 13, color: c.inkMuted, height: 1.5);
    final at = item.lastSeen?.toLocal().toString().split('.').first ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: InkWell(
            key: ValueKey('finding-${item.id}'),
            onTap: toggle,
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: tone, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.title,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                            height: 1.4,
                            color: c.ink,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          item.causeConfirmed
                              ? '可能原因：${item.cause}'
                              : '原因：暂未确定原因',
                          style: muted,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '推荐操作：${item.recommendation}',
                          style: TextStyle(
                            color: c.inkBody,
                            fontSize: 14,
                            height: 1.55,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            if (item.primaryAction !=
                                SimpleDiagnosticAction.none)
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => onAction(item.primaryAction),
                                style: TextButton.styleFrom(
                                  minimumSize: const Size(0, 36),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                ),
                                child: Text(item.primaryAction.label),
                              ),
                            TextButton(
                              onPressed: toggle,
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 36),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                foregroundColor: c.inkMuted,
                              ),
                              child: Text(open ? '收起详情' : '查看详情'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    curve: MeridianMotion.curve,
                    duration: MeridianMotion.duration(context),
                    child: Icon(Icons.expand_more, color: c.inkMuted, size: 19),
                  ),
                ],
              ),
            ),
          ),
        ),
        MeridianReveal(
          open: open,
          builder: () => Padding(
            padding: const EdgeInsets.fromLTRB(34, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (at.isNotEmpty) Text('最近发现  $at', style: muted),
                if (sample.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  SelectableText(
                    sample,
                    style: monoStyle(context, size: 13, color: c.inkBody),
                  ),
                ] else ...[
                  const SizedBox(height: 4),
                  Text('暂无更多脱敏技术信息。', style: muted),
                ],
              ],
            ),
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class _FindingRow extends StatelessWidget {
  const _FindingRow({
    super.key,
    required this.item,
    required this.open,
    required this.toggle,
    required this.sample,
  });
  final DiagnosticFinding item;
  final bool open;
  final VoidCallback toggle;
  final String sample;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final (tone, icon) = switch (item.severity) {
      DiagnosticSeverity.critical => (c.danger, Icons.error_outline),
      DiagnosticSeverity.warning => (c.warn, Icons.warning_amber_rounded),
      DiagnosticSeverity.info => (c.accent, Icons.info_outline),
    };
    final muted = TextStyle(fontSize: 13, color: c.inkMuted, height: 1.5);
    final at = item.lastSeen.toLocal().toString().split('.').first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: InkWell(
            key: ValueKey('finding-${item.id}'),
            onTap: toggle,
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: tone, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.title,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                            height: 1.4,
                            color: c.ink,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 10,
                          runSpacing: 4,
                          children: [
                            Text(
                              item.severity.label,
                              style: muted.copyWith(color: tone),
                            ),
                            Text(item.domain.label, style: muted),
                            Text('${item.occurrenceCount} 次', style: muted),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          item.suggestion,
                          style: TextStyle(
                            color: c.inkBody,
                            fontSize: 14,
                            height: 1.55,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    curve: MeridianMotion.curve,
                    duration: MeridianMotion.duration(context),
                    child: Icon(Icons.expand_more, color: c.inkMuted, size: 19),
                  ),
                ],
              ),
            ),
          ),
        ),
        MeridianReveal(
          open: open,
          builder: () => Padding(
            padding: const EdgeInsets.fromLTRB(34, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(item.summary, style: muted),
                if (item.rollbackStatus != ConfigRollbackStatus.unknown)
                  Text(
                    '回滚状态 · ${item.rollbackStatus.label}',
                    style: muted.copyWith(
                      color: item.rollbackStatus == ConfigRollbackStatus.failed
                          ? c.danger
                          : c.inkMuted,
                    ),
                  ),
                const SizedBox(height: 10),
                Text('最近发现  $at', style: muted),
                if (sample.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  SelectableText(
                    sample,
                    style: monoStyle(context, size: 13, color: c.inkBody),
                  ),
                ],
              ],
            ),
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}
