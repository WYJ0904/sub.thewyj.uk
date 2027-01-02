import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'node_actions.dart';
import '../core/backend_state.dart';
import '../core/core_session_controller.dart';
import '../core/mihomo_models.dart';
import '../core/node_preferences.dart';
import '../emoji/emoji.dart';
import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/ui_slice.dart';
import '../widgets/node_country_codes.dart';
import '../widgets/node_flag.dart';
import 'providers_view.dart';

/// Task 08 真实「节点与代理组 + Provider」管理页。
///
/// 对齐 Clash Party 2.0.6 与 Clash Meta for Android v2.11.39：
/// - 全部代理组（含嵌套代理组与当前实际选择链，带环路检测）
/// - 搜索、排序（默认/名称/延迟）、筛选（收藏/隐藏超时/仅可用/隐藏不可选/显示隐藏组）
/// - 收藏节点持久化（设备独立）
/// - 真实单节点 / 组 / 批量测速（并发上限、超时、URL、随时取消，直连/规则/全局均直测）
/// - 独立可开关：自动选优 / 故障切换（默认全关，手动优先，尊重配置内自动组）
/// - 节点切换连接处理策略（默认断开旧连接，对齐 Clash Party / FlClash）
/// - Provider（代理/规则提供器）查看、更新与健康检查
/// - 严禁虚构节点与模拟延迟；Android 尚未接入原生内核时诚实标注「尚未实现」
class RealNodesScreen extends StatefulWidget {
  const RealNodesScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
    this.openProviders = false,
  });

  final bool openProviders;
  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<RealNodesScreen> createState() => _RealNodesScreenState();
}

class _RealNodesScreenState extends State<RealNodesScreen> {
  late int _sectionIndex = widget.openProviders
      ? 1
      : 0; // 0 = 代理组与节点, 1 = Provider 提供器
  String _selectedGroup = '';
  String _query = '';
  bool _policyExpanded = false;

  CoreSessionController get core => widget.state.coreSession!;

  List<BackendProxyGroupSummary> _visibleGroupsForUi(
    BackendStateSnapshot snap,
    NodeManagementPrefs prefs,
  ) {
    final base =
        (prefs.showHiddenGroups || snap.outboundMode == MihomoMode.global)
        ? snap.groups
        : snap.groups.where((g) => !g.hidden).toList(growable: false);
    if (!prefs.hideNotSelectable) return base;
    return base.where((g) => g.isSelectable).toList(growable: false);
  }

  List<BackendProxyNodeSummary> _filteredAndSortedMembers(
    BackendProxyGroupSummary group,
    BackendStateSnapshot snap,
    NodeManagementPrefs prefs,
  ) {
    final q = _query.trim().toLowerCase();
    final delays = snap.nodeDelays;
    final list = <BackendProxyNodeSummary>[];
    for (final item in group.nodes) {
      final name = item.name;
      if (q.isNotEmpty) {
        final matchName = name.toLowerCase().contains(q);
        final region = NodeFlagInfo.fromNode(item).region;
        final matchRegion =
            region != null &&
            (region.code.toLowerCase() == q ||
                nodeCountryCodes[q.toUpperCase()] == region.code ||
                region.zhCn.contains(q) ||
                region.en.toLowerCase().contains(q));
        final matchType = item.type.toLowerCase().contains(q);
        final matchProvider = item.providerName.toLowerCase().contains(q);
        if (!matchName && !matchType && !matchProvider && !matchRegion) {
          continue;
        }
      }
      if (prefs.onlyFavorites && !prefs.favorites.contains(name)) continue;
      final res = delays[name];
      if (prefs.onlyAvailable && (res == null || !res.isAvailable)) continue;
      if (prefs.hideTimeout &&
          res != null &&
          (res.state == ProxyDelayState.timeout ||
              res.state == ProxyDelayState.failed)) {
        continue;
      }
      list.add(item);
    }

    switch (prefs.sortMode) {
      case NodeSortMode.defaultOrder:
        break;
      case NodeSortMode.nameAsc:
        list.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
      case NodeSortMode.delayAsc:
        int rankOf(String n) {
          final r = delays[n];
          if (r == null || r.state == ProxyDelayState.untested) return 1000000;
          if (r.state == ProxyDelayState.testing) return 999999;
          if (r.isAvailable) return r.delayMs!;
          return switch (r.state) {
            ProxyDelayState.slotBusy => 1500000,
            ProxyDelayState.cancelled => 1600000,
            ProxyDelayState.timeout => 2000000,
            ProxyDelayState.failed => 2100000,
            ProxyDelayState.cycle => 2200000,
            _ => 1000000,
          };
        }
        list.sort((a, b) {
          final diff = rankOf(a.name).compareTo(rankOf(b.name));
          return diff != 0 ? diff : a.name.compareTo(b.name);
        });
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    return MeridianPanelMotion(
      view: _sectionIndex,
      child: UiSlice(
        listenable: core,
        select: () {
          final s = core.backendState;
          final p = core.nodePrefs;
          final delayOrder =
              p.sortMode == NodeSortMode.delayAsc ||
              p.onlyAvailable ||
              p.hideTimeout;
          return (
            s.contractVersion,
            s.coreRunning,
            s.coreLifecycle,
            s.outboundMode,
            s.selectedGroupName,
            s.selectedNodeName,
            p,
            core.batchProgress.running,
            s.providersState.items.length,
            _sectionIndex == 0 ? _GroupLayout(s.groups, delayOrder) : null,
            _sectionIndex == 1 ? s.providersState : null,
          );
        },
        builder: (context, _) {
          final c = MeridianColors.of(context);
          final snap = core.backendState;
          if (snap.contractVersion != 1) {
            return const Center(child: Text('当前服务版本与节点页不兼容，请更新 Meridian。'));
          }
          if (_sectionIndex == 0) {
            return Focus(
              autofocus: true,
              child: LayoutBuilder(
                builder: (context, box) {
                  final view = nodesBody(context, c, snap);
                  final minHeight =
                      (_policyExpanded ? 530.0 : 360.0) *
                      MediaQuery.textScalerOf(context).scale(14) /
                      14;
                  return box.maxHeight < minHeight
                      ? SingleChildScrollView(
                          child: SizedBox(height: minHeight, child: view),
                        )
                      : view;
                },
              ),
            );
          }
          return ProvidersView(
            state: snap.providersState,
            core: core,
            running:
                snap.coreRunning &&
                snap.coreLifecycle == CoreLifecycleStatus.running,
            onBack: () => setState(() => _sectionIndex = 0),
            policyBuilder: (wide) => NodePolicyPanel(core: core),
          );
        },
      ),
    );
  }

  final search = TextEditingController();
  final focus = FocusNode();
  bool refreshing = false;
  String? switching;
  int sequence = 0;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_searchShortcut);
  }

  KeyEventResult _searchShortcut(KeyEvent event) {
    if (event is! KeyDownEvent ||
        !mounted ||
        widget.state.currentTab != NavTab.nodes ||
        _sectionIndex != 0 ||
        focus.context == null ||
        ModalRoute.of(context)?.isCurrent != true ||
        event.logicalKey != LogicalKeyboardKey.keyF ||
        !HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    focus.requestFocus();
    search.selection = TextSelection(
      baseOffset: 0,
      extentOffset: search.text.length,
    );
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_searchShortcut);
    search.dispose();
    focus.dispose();
    super.dispose();
  }

  void clearSearch() {
    search.clear();
    setState(() => _query = '');
  }

  Future<void> select(BackendProxyGroupSummary group, String name) async {
    if (!group.isSelectable) {
      widget.state.notifyMockAction('此组按订阅策略自动选择节点。');
      return;
    }
    final tx = ++sequence;
    setState(() => switching = name);
    try {
      final verified = await core.selectNode(
        groupName: group.name,
        proxyName: name,
      );
      if (!mounted || tx != sequence) return;
      if (!verified) {
        widget.state.notifyMockAction(
          core.backendState.groups.any(
                (g) => g.name == group.name && g.currentNode == name,
              )
              ? '已切换节点，出口尚未验证。'
              : '切换未完成，请检查连接。',
        );
      }
    } finally {
      if (mounted && tx == sequence) setState(() => switching = null);
    }
  }

  Widget nodesBody(
    BuildContext context,
    MeridianColors c,
    BackendStateSnapshot snap,
  ) {
    final running =
        snap.coreRunning && snap.coreLifecycle == CoreLifecycleStatus.running;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          clearSearch();
          focus.unfocus();
        },
      },
      child: LayoutBuilder(
        builder: (ctx, box) {
          final wide =
              box.maxWidth >= 700 &&
              MediaQuery.textScalerOf(context).scale(14) <= 18;
          final pad = wide ? 32.0 : 16.0;
          final batch = core.batchProgress;
          return Padding(
            padding: EdgeInsets.fromLTRB(pad, wide ? 20 : 8, pad, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '节点与代理组',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: wide ? 20 : 18,
                          fontWeight: FontWeight.w600,
                          color: c.ink,
                        ),
                      ),
                    ),
                    if (running && wide && !batch.running)
                      TextButton.icon(
                        style: TextButton.styleFrom(foregroundColor: c.inkBody),
                        onPressed: () => core.testAllGroupsDelays(),
                        icon: const Icon(Icons.speed, size: 18),
                        label: const Text('全部测速'),
                      ),
                    if (batch.running)
                      TextButton(
                        onPressed: core.cancelDelayTests,
                        child: const Text('取消测速'),
                      ),
                    if (wide)
                      TextButton.icon(
                        style: TextButton.styleFrom(foregroundColor: c.inkBody),
                        onPressed: running
                            ? () => setState(
                                () => _policyExpanded = !_policyExpanded,
                              )
                            : null,
                        icon: const Icon(Icons.tune, size: 18),
                        label: const Text('策略与测速'),
                      ),
                    IconButton(
                      tooltip: '刷新节点',
                      onPressed: !running || refreshing
                          ? null
                          : () async {
                              setState(() => refreshing = true);
                              try {
                                await core.refreshProxies();
                              } finally {
                                if (mounted) setState(() => refreshing = false);
                              }
                            },
                      icon: refreshing
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh, size: 20),
                    ),
                    if (wide)
                      TextButton(
                        onPressed: () => setState(() => _sectionIndex = 1),
                        child: Text(
                          'Provider 提供器 (${snap.providersState.items.length})',
                          style: TextStyle(color: c.inkMuted),
                        ),
                      )
                    else
                      PopupMenuButton<int>(
                        tooltip: '节点选项',
                        color: c.surface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        popUpAnimationStyle:
                            MeridianMotionScope.of(context).isReducedOrOff
                            ? AnimationStyle.noAnimation
                            : const AnimationStyle(
                                duration: MeridianMotion.layout,
                                reverseDuration: MeridianMotion.feedback,
                                curve: MeridianMotion.curve,
                              ),
                        icon: const Icon(Icons.more_horiz),
                        onSelected: (id) {
                          switch (id) {
                            case 0:
                              core.testAllGroupsDelays();
                            case 1:
                              setState(
                                () => _policyExpanded = !_policyExpanded,
                              );
                            case 2:
                              setState(() => _sectionIndex = 1);
                          }
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 0,
                            enabled: running && !batch.running,
                            child: const Text('全部测速'),
                          ),
                          PopupMenuItem(
                            value: 1,
                            enabled: running,
                            child: const Text('策略与测速'),
                          ),
                          PopupMenuItem(
                            value: 2,
                            child: Text(
                              'Provider 提供器 (${snap.providersState.items.length})',
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                if (batch.running)
                  UiSlice(
                    listenable: core,
                    select: () => core.batchProgress,
                    builder: (context, _) =>
                        _BatchProgressBar(progress: core.batchProgress),
                  ),
                MeridianReveal(
                  open: running && _policyExpanded,
                  builder: () => ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: box.maxHeight * .32),
                    child: SingleChildScrollView(
                      child: NodePolicyPanel(core: core),
                    ),
                  ),
                ),
                SizedBox(height: wide ? 20 : 8),
                Expanded(
                  child: !running
                      ? Center(
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.hub_outlined,
                                  size: 32,
                                  color: c.inkMuted,
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  core.isPlatformUnimplemented
                                      ? '节点与测速引擎尚未实现'
                                      : '服务未启动',
                                  style: Theme.of(context).textTheme.titleLarge,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  core.isPlatformUnimplemented
                                      ? '当前设备尚不支持此功能，非网络故障。'
                                      : '请先启动代理服务，再查看订阅中的节点。',
                                  style: TextStyle(color: c.inkMuted),
                                ),
                                const SizedBox(height: 12),
                                TextButton(
                                  onPressed: () =>
                                      widget.state.setTab(NavTab.home),
                                  child: const Text('返回首页'),
                                ),
                              ],
                            ),
                          ),
                        )
                      : _buildGroupsAndNodes(context, c, wide, snap),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget filters(MeridianColors c) {
    final p = core.nodePrefs;
    final active =
        p.onlyAvailable ||
        p.hideTimeout ||
        p.showHiddenGroups ||
        p.hideNotSelectable ||
        p.sortMode != NodeSortMode.defaultOrder;
    return PopupMenuButton<String>(
      tooltip: '排序与筛选',
      icon: Icon(
        Icons.filter_list,
        color: active ? c.accent : c.inkMuted,
        size: 21,
      ),
      popUpAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: MeridianMotion.layout,
              reverseDuration: MeridianMotion.feedback,
              curve: MeridianMotion.curve,
            ),
      onSelected: (key) => core.updateNodePreferences(
        (v) => switch (key) {
          'available' => v.copyWith(onlyAvailable: !v.onlyAvailable),
          'timeout' => v.copyWith(hideTimeout: !v.hideTimeout),
          'selectable' => v.copyWith(hideNotSelectable: !v.hideNotSelectable),
          'hidden' => v.copyWith(showHiddenGroups: !v.showHiddenGroups),
          'reset' => v.copyWith(
            onlyFavorites: false,
            onlyAvailable: false,
            hideTimeout: false,
            hideNotSelectable: false,
            showHiddenGroups: false,
            sortMode: NodeSortMode.defaultOrder,
          ),
          _ => v.copyWith(sortMode: NodeSortMode.values.byName(key)),
        },
      ),
      itemBuilder: (_) => [
        for (final m in NodeSortMode.values)
          CheckedPopupMenuItem(
            value: m.name,
            checked: m == p.sortMode,
            child: Text('按${m.label}排序'),
          ),
        const PopupMenuDivider(),
        CheckedPopupMenuItem(
          value: 'available',
          checked: p.onlyAvailable,
          child: const Text('仅显示可用节点'),
        ),
        CheckedPopupMenuItem(
          value: 'timeout',
          checked: p.hideTimeout,
          child: const Text('隐藏超时和失败'),
        ),
        CheckedPopupMenuItem(
          value: 'selectable',
          checked: p.hideNotSelectable,
          child: const Text('仅手动选择组'),
        ),
        CheckedPopupMenuItem(
          value: 'hidden',
          checked: p.showHiddenGroups,
          child: const Text('显示隐藏组'),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'reset', child: Text('重置排序与筛选')),
      ],
    );
  }

  Widget _buildGroupsAndNodes(
    BuildContext context,
    MeridianColors c,
    bool wide,
    BackendStateSnapshot snap,
  ) {
    final prefs = core.nodePrefs;
    final groups = _visibleGroupsForUi(snap, prefs);
    if (groups.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(snap.groups.isEmpty ? '当前配置没有代理组' : '当前筛选下没有代理组'),
              if (snap.groups.isNotEmpty)
                filters(c)
              else
                TextButton(
                  onPressed: () => widget.state.setTab(NavTab.subscriptions),
                  child: const Text('管理订阅'),
                ),
            ],
          ),
        ),
      );
    }
    final group =
        groups.where((e) => e.name == _selectedGroup).firstOrNull ??
        groups.where((e) => e.name == snap.selectedGroupName).firstOrNull ??
        groups.first;
    _selectedGroup = group.name;
    final chain = core.resolveChain(group.name);
    final chainLabel = withoutInlineFlags(chain.formattedChain);
    final nodes = _filteredAndSortedMembers(group, snap, prefs);

    void changeGroup(String name) {
      setState(() => _selectedGroup = name);
    }

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: wide
                  ? EmojiText(
                      group.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.ink,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  : PopupMenuButton<String>(
                      tooltip: '选择代理组',
                      color: c.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      popUpAnimationStyle:
                          MeridianMotionScope.of(context).isReducedOrOff
                          ? AnimationStyle.noAnimation
                          : const AnimationStyle(
                              duration: MeridianMotion.layout,
                              reverseDuration: MeridianMotion.feedback,
                              curve: MeridianMotion.curve,
                            ),
                      onSelected: changeGroup,
                      initialValue: group.name,
                      itemBuilder: (_) => [
                        for (final g in groups)
                          PopupMenuItem(
                            value: g.name,
                            child: EmojiText(g.name),
                          ),
                      ],
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Row(
                          children: [
                            Flexible(
                              child: EmojiText(
                                group.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 16,
                                  color: c.ink,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const Icon(Icons.expand_more, size: 18),
                          ],
                        ),
                      ),
                    ),
            ),
            if (snap.outboundMode == MihomoMode.rule)
              IconButton(
                tooltip: snap.selectedGroupName == group.name
                    ? '首页正在跟踪此组'
                    : '在首页跟踪此组出口',
                icon: Icon(
                  snap.selectedGroupName == group.name
                      ? Icons.my_location
                      : Icons.location_searching,
                  size: 18,
                  color: snap.selectedGroupName == group.name
                      ? c.accent
                      : c.inkMuted,
                ),
                onPressed: snap.selectedGroupName == group.name
                    ? null
                    : () => core.focusGroup(group.name),
              ),
            TextButton.icon(
              onPressed: core.batchProgress.running
                  ? null
                  : () => core.testGroupDelays(group.name),
              icon: const Icon(Icons.speed_outlined, size: 18),
              label: const Text('组测速'),
            ),
          ],
        ),
        Tooltip(
          message: chainLabel,
          child: EmojiText(
            '当前选择链：${chainLabel.isEmpty ? "未选择" : chainLabel}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: chain.hasCycle ? c.danger : c.inkMuted,
              fontSize: 13,
            ),
          ),
        ),
        if (!group.isSelectable || group.hidden || chain.hasCycle)
          Text(
            [
              if (!group.isSelectable) '${group.typeLabel} · 按订阅策略自动选择',
              if (group.hidden) '隐藏组',
              if (chain.hasCycle) '检测到环路',
            ].join('  '),
            style: TextStyle(
              fontSize: 12,
              color: chain.hasCycle ? c.danger : c.inkMuted,
            ),
          ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: search,
                focusNode: focus,
                onChanged: (q) => setState(() => _query = q),
                style: TextStyle(fontSize: 14, color: c.ink),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: wide ? '搜索节点、类型或提供器' : '搜索节点',
                  hintStyle: TextStyle(color: c.inkMuted, fontSize: 14),
                  prefixIcon: Icon(Icons.search, color: c.inkMuted, size: 19),
                  suffixIcon: _query.isNotEmpty
                      ? IconButton(
                          tooltip: '清空搜索',
                          onPressed: clearSearch,
                          icon: const Icon(Icons.close, size: 17),
                        )
                      : wide
                      ? Center(
                          widthFactor: 1,
                          child: Text(
                            'Ctrl F',
                            style: TextStyle(fontSize: 12, color: c.inkMuted),
                          ),
                        )
                      : null,
                  filled: true,
                  fillColor: c.surfaceSubtle,
                  contentPadding: const EdgeInsets.symmetric(
                    vertical: 13,
                    horizontal: 12,
                  ),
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
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: prefs.onlyFavorites ? '显示全部节点' : '仅收藏',
              isSelected: prefs.onlyFavorites,
              icon: Icon(
                prefs.onlyFavorites ? Icons.star : Icons.star_outline,
                size: 21,
                color: prefs.onlyFavorites ? c.accent : c.inkMuted,
              ),
              onPressed: () => core.updateNodePreferences(
                (v) => v.copyWith(onlyFavorites: !v.onlyFavorites),
              ),
            ),
            filters(c),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: nodes.isEmpty
              ? Center(
                  child: Text('没有匹配的节点', style: TextStyle(color: c.inkMuted)),
                )
              : ListView.builder(
                  key: PageStorageKey(group.name),
                  itemCount: nodes.length,
                  itemBuilder: (ctx, i) {
                    final item = nodes[i];
                    final name = item.name;
                    return UiSlice(
                      key: ValueKey((group.name, item.nodeId ?? name, name)),
                      listenable: core,
                      select: () {
                        final delay = core.backendState.nodeDelays[name];
                        return (
                          delay?.state,
                          delay?.delayMs,
                          delay?.detail,
                          delay?.testedAt,
                        );
                      },
                      builder: (ctx, _) => RepaintBoundary(
                        child: _NodeLine(
                          key: ValueKey(name),
                          name: name,
                          item: item,
                          selected: item.isSelected,
                          pending:
                              switching == name &&
                              snap.selectedGroupName == group.name,
                          automatic: !group.isSelectable,
                          favorite: core.isFavoriteNode(name),
                          delay:
                              core.backendState.nodeDelays[name] ??
                              ProxyDelayResult.untested,
                          nested: item.isGroup
                              ? withoutInlineFlags(
                                  core.resolveChain(name).formattedChain,
                                )
                              : '',
                          onSelect: () => select(group, name),
                          onFavorite: () => core.toggleFavoriteNode(name),
                          onMeasure: () => core.testSingleDelay(
                            name,
                            evaluateAutoFailover: true,
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
    if (!wide) return body;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 200,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 0, 14),
                child: Text(
                  '代理组  ${groups.length}',
                  style: TextStyle(fontSize: 13, color: c.inkMuted),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: groups.length,
                  itemBuilder: (ctx, i) {
                    final g = groups[i], active = g.name == group.name;
                    return Semantics(
                      selected: active,
                      button: true,
                      child: InkWell(
                        onTap: () => changeGroup(g.name),
                        borderRadius: BorderRadius.circular(6),
                        child: AnimatedContainer(
                          duration: MeridianMotion.duration(context),
                          curve: MeridianMotion.curve,
                          decoration: BoxDecoration(
                            color: active
                                ? c.surfaceRaised
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 13,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                g.isSelectable
                                    ? Icons.layers_outlined
                                    : Icons.auto_awesome_outlined,
                                size: 17,
                                color: active ? c.accent : c.inkMuted,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Tooltip(
                                  message: g.name,
                                  child: EmojiText(
                                    g.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: c.ink,
                                      fontSize: 14,
                                      fontWeight: active
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ),
                              ),
                              Text(
                                '${g.nodes.length}',
                                style: TextStyle(
                                  color: c.inkMuted,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        VerticalDivider(width: 48, color: c.hairline, thickness: 1),
        Expanded(child: body),
      ],
    );
  }

}

class _BatchProgressBar extends StatelessWidget {
  const _BatchProgressBar({required this.progress});
  final BatchDelayProgress progress;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                progress.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: c.inkBody),
              ),
            ),
            Text(
              '${progress.completed} / ${progress.total}',
              style: monoStyle(context, size: 11, color: c.accent),
            ),
          ],
        ),
        const SizedBox(height: 4),
        LinearProgressIndicator(
          value: progress.fraction,
          minHeight: 3,
          backgroundColor: c.surfaceSubtle,
          color: c.accent,
        ),
      ],
    );
  }
}

class _NodeLine extends StatelessWidget {
  const _NodeLine({
    super.key,
    required this.name,
    required this.item,
    required this.nested,
    required this.selected,
    required this.pending,
    required this.favorite,
    required this.automatic,
    required this.delay,
    required this.onSelect,
    required this.onFavorite,
    required this.onMeasure,
  });
  final String name, nested;
  final BackendProxyNodeSummary item;
  final bool selected, pending, favorite, automatic;
  final ProxyDelayResult delay;
  final VoidCallback onSelect, onFavorite, onMeasure;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final flag = NodeFlagInfo.fromNode(item);
    final label = flag.displayName(name);
    final details = [
      label,
      item.type,
      if (item.providerName.isNotEmpty) item.providerName,
      if (nested.isNotEmpty) nested,
    ].join('\n');
    return AnimatedContainer(
      duration: MeridianMotion.duration(context),
      curve: MeridianMotion.curve,
      decoration: BoxDecoration(
        color: selected ? c.surfaceRaised : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: pending ? null : onSelect,
          borderRadius: BorderRadius.circular(6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Row(
              children: [
                const SizedBox(width: 10),
                NodeFlag(info: flag),
                const SizedBox(width: 12),
                Expanded(
                  child: Semantics(
                    selected: selected,
                    button: true,
                    child: Tooltip(
                      message: details,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          EmojiText(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              color: selected ? c.accent : c.ink,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                          if (nested.isNotEmpty)
                            EmojiText(
                              nested,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: c.inkMuted),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (pending)
                  const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.5),
                  )
                else if (selected || automatic)
                  Icon(
                    selected ? Icons.check_rounded : Icons.lock_outline,
                    size: 18,
                    color: selected ? c.accent : c.inkMuted,
                  ),
                const SizedBox(width: 8),
                Tooltip(
                  message: '单节点测速',
                  child: TextButton(
                    onPressed: delay.state == ProxyDelayState.testing
                        ? null
                        : onMeasure,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      minimumSize: const Size(80, 44),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (delay.state == ProxyDelayState.ok)
                          DelayBadge(latencyMs: delay.delayMs ?? 0)
                        else
                          _DelayStatusBadge(result: delay),
                        const SizedBox(width: 6),
                        Icon(Icons.speed_outlined, size: 16, color: c.inkMuted),
                      ],
                    ),
                  ),
                ),
                IconButton(
                  tooltip: favorite ? '取消收藏' : '收藏节点',
                  onPressed: onFavorite,
                  icon: Icon(
                    favorite ? Icons.star_rounded : Icons.star_border_rounded,
                    size: 21,
                    color: favorite ? c.accent : c.inkMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DelayStatusBadge extends StatelessWidget {
  const _DelayStatusBadge({required this.result});
  final ProxyDelayResult result;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return switch (result.state) {
      ProxyDelayState.untested => Text(
        '—',
        style: monoStyle(context, size: 11.5, color: c.inkMuted),
      ),
      ProxyDelayState.testing => SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
      ),
      ProxyDelayState.ok => DelayBadge(latencyMs: result.delayMs ?? 0),
      ProxyDelayState.timeout => Text(
        '超时',
        style: monoStyle(
          context,
          size: 11.5,
          weight: FontWeight.w600,
          color: c.danger,
        ),
      ),
      ProxyDelayState.failed => Text(
        '失败',
        style: monoStyle(
          context,
          size: 11.5,
          weight: FontWeight.w600,
          color: c.danger,
        ),
      ),
      ProxyDelayState.cancelled => Text(
        '已取消',
        style: monoStyle(context, size: 11, color: c.inkMuted),
      ),
      ProxyDelayState.slotBusy => Text(
        '排队中',
        style: monoStyle(
          context,
          size: 11,
          weight: FontWeight.w600,
          color: c.warn,
        ),
      ),
      ProxyDelayState.cycle => Text(
        '环路',
        style: monoStyle(
          context,
          size: 11,
          weight: FontWeight.w600,
          color: c.danger,
        ),
      ),
    };
  }
}

/// Compare immutable group structure, ignoring latency-only changes unless
/// the chosen filter/sort can change membership or order.
class _GroupLayout {
  const _GroupLayout(this.groups, this.delayOrder);
  final List<BackendProxyGroupSummary> groups;
  final bool delayOrder;
  @override
  int get hashCode => Object.hash(groups.length, delayOrder);
  @override
  bool operator ==(Object other) {
    if (other is! _GroupLayout ||
        delayOrder != other.delayOrder ||
        groups.length != other.groups.length) {
      return false;
    }
    if (identical(groups, other.groups)) return true;
    for (var i = 0; i < groups.length; i++) {
      final a = groups[i], b = other.groups[i];
      if (identical(a, b)) continue;
      if (a.name != b.name ||
          a.type != b.type ||
          a.typeLabel != b.typeLabel ||
          a.isSelectable != b.isSelectable ||
          a.isAutoGroup != b.isAutoGroup ||
          a.hidden != b.hidden ||
          a.currentNode != b.currentNode ||
          a.nodes.length != b.nodes.length) {
        return false;
      }
      for (var j = 0; j < a.nodes.length; j++) {
        final x = a.nodes[j], y = b.nodes[j];
        if (identical(x, y)) continue;
        if (x.name != y.name ||
            x.nodeId != y.nodeId ||
            x.isSelected != y.isSelected ||
            x.isGroup != y.isGroup ||
            x.type != y.type ||
            x.providerName != y.providerName ||
            x.verifiedExit?.nodeId != y.verifiedExit?.nodeId ||
            x.verifiedExit?.countryCode != y.verifiedExit?.countryCode ||
            delayOrder &&
                (x.delayState != y.delayState || x.delayMs != y.delayMs)) {
          return false;
        }
      }
    }
    return true;
  }
}
