part of 'real_logs_screen.dart';

class _SmartDiagnostics extends StatefulWidget {
  const _SmartDiagnostics({required this.core, required this.sanitize});
  final CoreSessionController core;
  final String Function(String) sanitize;
  @override
  State<_SmartDiagnostics> createState() => _SmartDiagnosticsState();
}

class _SmartDiagnosticsState extends State<_SmartDiagnostics> {
  String? expanded;
  DiagnosticDomain? category;
  CoreSessionController get core => widget.core;
  @override
  Widget build(BuildContext context) => UiSlice(
    listenable: core,
    select: () {
      final snap = core.backendState;
      return (
        snap.contractVersion,
        snap.coreRunning,
        core.maskIp,
        core.lastError,
        core.lastConfigRollbackStatus,
        core.lastConfigRollbackDetail,
        core.androidVpnError,
        core.systemProxy.conflictReport?.hasConflict,
        core.systemProxy.conflictReport?.warnings.join('；'),
      );
    },
    builder: (ctx, _) => ListenableBuilder(
      listenable: core.logStore,
      builder: (ctx, _) {
        if (core.backendState.contractVersion != 1) {
          return const Center(child: Text('服务版本与诊断页不兼容。'));
        }
        return _content(core.diagnoseCurrentState());
      },
    ),
  );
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
