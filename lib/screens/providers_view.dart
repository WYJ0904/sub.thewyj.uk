import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/backend_state.dart';
import '../core/core_session_controller.dart';
import '../core/mihomo_models.dart';
import '../core/traffic_telemetry.dart' show formatBytes;
import '../emoji/emoji.dart';
import '../theme/meridian_theme.dart';

enum _Kind {
  all('全部'),
  proxy('代理'),
  rule('规则');

  const _Kind(this.label);
  final String label;
  bool accepts(BackendProviderSummary item) => switch (this) {
    _Kind.all => true,
    _Kind.proxy => item.kind == 'proxy',
    _Kind.rule => item.kind == 'rule',
  };
}

/// The parent listens to the session. Only view state and local requests live here.
class ProvidersView extends StatefulWidget {
  const ProvidersView({
    super.key,
    required this.core,
    required this.state,
    required this.running,
    required this.onBack,
    required this.policyBuilder,
  });
  final CoreSessionController core;
  final BackendProvidersState state;
  final bool running;
  final VoidCallback onBack;
  final Widget Function(bool wide) policyBuilder;
  @override
  State<ProvidersView> createState() => _ProvidersViewState();
}

class _ProvidersViewState extends State<ProvidersView> {
  final search = TextEditingController();
  final focus = FocusNode();
  _Kind kind = _Kind.all;
  bool policy = false;
  bool updatingAll = false;
  String? expanded;
  CoreSessionController get core => widget.core;
  bool get running => widget.running;
  bool get busy =>
      updatingAll ||
      widget.state.loadStage == ProviderLoadStage.loading ||
      widget.state.updatingProviderIds.isNotEmpty;
  bool get healthRunning => widget.state.items.any(
    (item) => item.healthCheck?.status == ProviderHealthCheckStatus.running,
  );
  bool protected(BackendProviderSummary p) =>
      p.isShadowedByCoreNameCollision ||
      (p.kind == 'proxy' &&
          (p.hasNameCollision || widget.state.collidingNames.contains(p.name)));

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(shortcut);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(shortcut);
    search.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ProvidersView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!running || oldWidget.core != core) {
      expanded = null;
    }
  }

  KeyEventResult shortcut(KeyEvent event) {
    if (!mounted ||
        event is! KeyDownEvent ||
        ModalRoute.of(context)?.isCurrent != true ||
        focus.context == null) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.keyF &&
        keys.isControlPressed &&
        !keys.isAltPressed &&
        !keys.isShiftPressed) {
      focus.requestFocus();
      search.selection = TextSelection(
        baseOffset: 0,
        extentOffset: search.text.length,
      );
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (focus.hasFocus) {
        if (search.text.isNotEmpty) {
          clear();
        } else {
          focus.unfocus();
        }
        return KeyEventResult.handled;
      }
      widget.onBack();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void clear() => setState(search.clear);

  Future<void> refresh() async {
    if (!busy && running) await core.refreshProviders();
  }

  Future<void> update(BackendProviderSummary? item) async {
    if (!running || busy || healthRunning) return;
    if (item != null) {
      if (!protected(item) && !item.isUpdating) {
        await core.updateProviderById(item.providerId);
      }
      return;
    }
    if (widget.state.items.any(protected)) return;
    setState(() => updatingAll = true);
    try {
      await core.updateAllProviders();
    } finally {
      if (mounted) setState(() => updatingAll = false);
    }
  }

  String? status(BackendProviderHealthCheckResult? task) =>
      switch (task?.status) {
        null || ProviderHealthCheckStatus.idle => null,
        ProviderHealthCheckStatus.running =>
          '检查中  ${task!.completedCount} / ${task.totalCount}',
        ProviderHealthCheckStatus.completed =>
          '可用 ${task!.availableCount} / ${task.totalCount}',
        ProviderHealthCheckStatus.empty => '暂无可检测的节点',
        ProviderHealthCheckStatus.cancelled => '已取消检查',
        ProviderHealthCheckStatus.failed => '检查失败，请重试',
      };

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final state = widget.state;
    final providers = state.items;
    final refreshing = state.loadStage == ProviderLoadStage.loading;
    final loadFailed = state.loadStage == ProviderLoadStage.failed;
    // v1 keeps subscription usage only on the legacy item. Match strictly by
    // the backend-supplied stable ID, never by a shared display name.
    final quotas = {
      for (final item in core.providers) item.providerId: item.subscriptionInfo,
    };
    final query = search.text.trim().toLowerCase();
    final visible = providers
        .where(
          (p) =>
              kind.accepts(p) &&
              (query.isEmpty ||
                  p.name.toLowerCase().contains(query) ||
                  p.vehicleType.toLowerCase().contains(query)),
        )
        .toList();

    final progress = core.batchProgress;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) widget.onBack();
      },
      child: LayoutBuilder(
        builder: (context, box) {
          final wide =
              box.maxWidth >= 700 &&
              MediaQuery.textScalerOf(context).scale(14) <= 18;
          final pad = wide ? 32.0 : 16.0;
          final actionStyle = TextButton.styleFrom(
            foregroundColor: c.inkBody,
            minimumSize: const Size(44, 44),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
            ),
          );
          final canUpdate =
              running &&
              !busy &&
              !healthRunning &&
              providers.isNotEmpty &&
              !providers.any(protected);
          return CustomScrollView(
            key: const PageStorageKey('providers'),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(pad, wide ? 20 : 8, pad, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          IconButton(
                            tooltip: '返回节点与代理组',
                            onPressed: widget.onBack,
                            icon: const Icon(
                              Icons.arrow_back_rounded,
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              '提供器',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: wide ? 20 : 18,
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                              ),
                            ),
                          ),
                          if (wide)
                            TextButton.icon(
                              onPressed: running
                                  ? () => setState(() => policy = !policy)
                                  : null,
                              style: actionStyle,
                              icon: const Icon(Icons.tune, size: 18),
                              label: const Text('策略与测速'),
                            )
                          else
                            IconButton(
                              tooltip: '策略与测速',
                              onPressed: running
                                  ? () => setState(() => policy = !policy)
                                  : null,
                              icon: const Icon(Icons.tune, size: 20),
                            ),
                          IconButton(
                            tooltip: '刷新列表',
                            onPressed: running && !busy ? refresh : null,
                            icon: refreshing
                                ? const _Spinner()
                                : const Icon(Icons.refresh, size: 20),
                          ),
                          if (running && providers.isNotEmpty)
                            TextButton(
                              onPressed: canUpdate ? () => update(null) : null,
                              style: actionStyle.copyWith(
                                foregroundColor:
                                    WidgetStateProperty.resolveWith(
                                      (s) => s.contains(WidgetState.disabled)
                                          ? c.inkMuted
                                          : c.accent,
                                    ),
                              ),
                              child: Text(updatingAll ? '更新中…' : '全部更新'),
                            ),
                        ],
                      ),
                      if (running && policy) widget.policyBuilder(wide),
                      if (running && providers.isNotEmpty) ...[
                        SizedBox(height: wide ? 24 : 12),
                        if (wide && box.maxWidth > 750)
                          Row(
                            children: [
                              filters(c, providers),
                              const Spacer(),
                              SizedBox(width: 276, child: searchBox(c, wide)),
                            ],
                          )
                        else ...[
                          searchBox(c, wide),
                          const SizedBox(height: 8),
                          filters(c, providers),
                        ],
                        const SizedBox(height: 12),
                      ],
                      if (running && refreshing)
                        const LinearProgressIndicator(minHeight: 2),
                      if (running && loadFailed && providers.isNotEmpty)
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '刷新失败，仍显示上次成功加载的列表',
                                style: TextStyle(color: c.warn),
                              ),
                            ),
                            TextButton(
                              onPressed: busy ? null : refresh,
                              child: const Text('重新加载'),
                            ),
                          ],
                        ),
                      if (progress.running && !healthRunning) ...[
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '正在测速  ${progress.completed} / ${progress.total}',
                                style: TextStyle(
                                  color: c.inkBody,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: core.cancelDelayTests,
                              child: const Text('取消测速'),
                            ),
                          ],
                        ),
                        LinearProgressIndicator(
                          value: progress.fraction,
                          minHeight: 2,
                          color: c.accent,
                          backgroundColor: c.surfaceRaised,
                        ),
                      ],
                      const Divider(),
                    ],
                  ),
                ),
              ),
              if (!running || visible.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            !running
                                ? Icons.power_settings_new
                                : providers.isEmpty
                                ? Icons.layers_outlined
                                : Icons.search_off_outlined,
                            color: c.inkMuted,
                            size: 30,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            !running
                                ? core.isPlatformUnimplemented
                                      ? '此设备暂不支持提供器'
                                      : '服务未启动'
                                : providers.isEmpty
                                ? switch (state.loadStage) {
                                    ProviderLoadStage.idle => '尚未读取提供器',
                                    ProviderLoadStage.loading => '正在加载提供器…',
                                    ProviderLoadStage.failed => '加载提供器失败',
                                    ProviderLoadStage.loaded ||
                                    ProviderLoadStage.empty => '当前配置没有外部提供器',
                                  }
                                : '没有匹配的提供器',
                            style: Theme.of(context).textTheme.titleMedium,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 8),
                          if (running &&
                              providers.isEmpty &&
                              (loadFailed ||
                                  state.loadStage == ProviderLoadStage.idle))
                            TextButton(
                              onPressed: busy ? null : refresh,
                              child: Text(loadFailed ? '重新加载' : '读取列表'),
                            )
                          else if (!running || providers.isEmpty)
                            Text(
                              !running
                                  ? '返回首页查看代理服务状态。'
                                  : loadFailed
                                  ? '请检查连接后重试。'
                                  : refreshing
                                  ? ''
                                  : '请检查配置中的外部来源。',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: c.inkMuted),
                            )
                          else
                            TextButton(
                              onPressed: () {
                                setState(() => kind = _Kind.all);
                                clear();
                              },
                              child: const Text('清除筛选'),
                            ),
                        ],
                      ),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(pad, 0, pad, 24),
                  sliver: SliverList.builder(
                    itemCount: visible.length,
                    itemBuilder: (context, i) {
                      final p = visible[i];
                      final id = p.providerId;
                      final task =
                          core.latestProviderHealthCheck(id) ?? p.healthCheck;
                      final checking =
                          task?.status == ProviderHealthCheckStatus.running;
                      final locked = protected(p);
                      return _ProviderLine(
                        key: ValueKey(id),
                        item: p,
                        wide: wide,
                        open: expanded == id,
                        quota: quotas[id],
                        shadowed: locked,
                        failed:
                            p.lastError.isNotEmpty ||
                            state.providerErrorsById.containsKey(id),
                        updating:
                            p.isUpdating ||
                            state.updatingProviderIds.contains(id),
                        checking: checking,
                        result: status(task),
                        onToggle: () => setState(
                          () => expanded = expanded == id ? null : id,
                        ),
                        onCheck: locked
                            ? null
                            : checking
                            ? () => core.cancelProviderHealthCheck(id)
                            : busy || p.isUpdating
                            ? null
                            : () => core.runProviderHealthCheck(id),
                        onUpdate:
                            busy || healthRunning || locked || p.isUpdating
                            ? null
                            : () => update(p),
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget filters(MeridianColors c, List<BackendProviderSummary> items) => Wrap(
    spacing: 4,
    children: [
      for (final k in _Kind.values)
        Semantics(
          selected: k == kind,
          button: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => setState(() => kind = k),
            child: AnimatedContainer(
              duration: MeridianMotion.duration(context),
              curve: MeridianMotion.curve,
              decoration: BoxDecoration(
                color: kind == k ? c.surfaceRaised : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    k.label,
                    style: TextStyle(
                      fontWeight: k == kind ? FontWeight.w600 : FontWeight.w400,
                      color: k == kind ? c.ink : c.inkBody,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${items.where(k.accepts).length}',
                    style: TextStyle(fontSize: 12, color: c.inkMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
    ],
  );
  Widget searchBox(MeridianColors c, bool wide) => TextField(
    controller: search,
    focusNode: focus,
    onChanged: (_) => setState(() {}),
    style: TextStyle(fontSize: 14, color: c.ink),
    decoration: InputDecoration(
      hintText: '搜索提供器',
      hintStyle: TextStyle(color: c.inkMuted, fontSize: 14),
      prefixIcon: Icon(Icons.search, size: 19, color: c.inkMuted),
      suffixIcon: search.text.isNotEmpty
          ? IconButton(
              tooltip: '清空搜索',
              onPressed: clear,
              icon: const Icon(Icons.close, size: 17),
            )
          : wide
          ? Center(
              widthFactor: 1,
              child: Text(
                'Ctrl F',
                style: TextStyle(color: c.inkMuted, fontSize: 12),
              ),
            )
          : null,
      isDense: true,
      filled: true,
      fillColor: c.surfaceSubtle,
      contentPadding: const EdgeInsets.symmetric(vertical: 13, horizontal: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(
          color: c.accent.withValues(alpha: .55),
          width: 1.5,
        ),
      ),
    ),
  );
}

class _Spinner extends StatelessWidget {
  const _Spinner();
  @override
  Widget build(BuildContext context) => MediaQuery.disableAnimationsOf(context)
      ? const Icon(Icons.hourglass_top, size: 16)
      : const SizedBox.square(
          dimension: 16,
          child: CircularProgressIndicator(strokeWidth: 1.7),
        );
}

class _ProviderLine extends StatelessWidget {
  const _ProviderLine({
    super.key,
    required this.item,
    required this.quota,
    required this.shadowed,
    required this.wide,
    required this.open,
    required this.failed,
    required this.updating,
    required this.checking,
    required this.result,
    required this.onToggle,
    required this.onCheck,
    required this.onUpdate,
  });
  final BackendProviderSummary item;
  final CoreSubscriptionInfo? quota;
  final bool shadowed;
  final bool wide, open, failed, updating, checking;
  final String? result;
  final VoidCallback onToggle;
  final VoidCallback? onCheck, onUpdate;
  static String date(DateTime? d) {
    if (d == null) return '暂无记录';
    final t = d.toLocal();
    String pair(int v) => v.toString().padLeft(2, '0');
    return '${t.year}/${pair(t.month)}/${pair(t.day)}  ${pair(t.hour)}:${pair(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final sub = quota;
    final proxy = item.kind == 'proxy';
    final label = proxy
        ? '代理'
        : item.kind == 'rule'
        ? '规则'
        : item.type;
    final count = proxy
        ? '${item.count} 个节点'
        : item.kind == 'rule'
        ? '${item.count} 条规则'
        : '${item.count} 项';
    final meta = TextStyle(
      fontSize: 13,
      color: c.inkMuted,
      height: 1.5,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final action = TextButton.styleFrom(
      minimumSize: const Size(44, 44),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      foregroundColor: c.inkBody,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    );
    final controls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (proxy)
          TextButton(
            style: action,
            onPressed: onCheck,
            child: Text(checking ? '取消检查' : '健康检查'),
          ),
        TextButton(
          style: action,
          onPressed: onUpdate,
          child: updating
              ? const _Spinner()
              : Text(
                  failed ? '重试' : '更新',
                  style: TextStyle(color: failed ? c.danger : null),
                ),
        ),
      ],
    );
    final volume = sub != null && sub.total > 0
        ? '${formatBytes(sub.used)} / ${formatBytes(sub.total)}'
        : null;
    final summary = Semantics(
      button: true,
      expanded: open,
      child: InkWell(
        onTap: onToggle,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: EdgeInsets.symmetric(
            vertical: wide ? 18 : 12,
            horizontal: wide ? 8 : 0,
          ),
          child: Row(
            children: [
              Icon(
                proxy
                    ? Icons.hub_outlined
                    : item.kind == 'rule'
                    ? Icons.rule_folder_outlined
                    : Icons.layers_outlined,
                size: 20,
                color: open ? c.accent : c.inkMuted,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    EmojiText(
                      item.name,
                      maxLines: open ? null : 1,
                      overflow: open
                          ? TextOverflow.clip
                          : TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text('$label  ·  $count', style: meta),
                    if (!wide)
                      Text('上次更新  ${date(item.updateAt)}', style: meta),
                    if (volume != null) Text('已用 $volume', style: meta),
                    if (shadowed)
                      Text(
                        '与规则来源同名，不能单独更新或检查',
                        style: meta.copyWith(color: c.warn),
                      )
                    else if (item.hasNameCollision)
                      Text(
                        '与代理来源同名，操作仅作用于此规则来源',
                        style: meta.copyWith(color: c.warn),
                      ),
                    if (failed)
                      Text('更新失败，请重试', style: meta.copyWith(color: c.danger)),
                    if (result != null)
                      Text(result!, style: meta.copyWith(color: c.inkBody)),
                  ],
                ),
              ),
              if (wide) ...[
                const SizedBox(width: 12),
                SizedBox(
                  width: 150,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('上次更新', style: meta.copyWith(fontSize: 12)),
                      const SizedBox(height: 4),
                      Text(
                        date(item.updateAt),
                        style: meta.copyWith(color: c.inkBody),
                      ),
                    ],
                  ),
                ),
              ],
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: MeridianMotion.duration(context),
                curve: MeridianMotion.curve,
                child: Icon(Icons.expand_more, size: 18, color: c.inkMuted),
              ),
            ],
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wide)
          Row(
            children: [
              Expanded(child: summary),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 164),
                child: Align(alignment: Alignment.centerRight, child: controls),
              ),
            ],
          )
        else ...[
          summary,
          Align(alignment: Alignment.centerRight, child: controls),
        ],
        MeridianReveal(
          open: open,
          builder: () => Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.fromLTRB(wide ? 40 : 32, 0, 8, 16),
              child: Wrap(
                spacing: 24,
                runSpacing: 8,
                children: [
                  Text('类型  ${item.type}', style: meta),
                  Text('来源  ${item.vehicleType}', style: meta),
                  if (sub != null && sub.total > 0)
                    Text('剩余  ${formatBytes(sub.remaining)}', style: meta),
                  if (sub != null &&
                      sub.expire > 0 &&
                      sub.expire < 8640000000000)
                    Text(
                      '到期  ${date(DateTime.fromMillisecondsSinceEpoch(sub.expire * 1000))}',
                      style: meta,
                    ),
                ],
              ),
            ),
          ),
        ),
        const Divider(),
      ],
    );
  }
}
