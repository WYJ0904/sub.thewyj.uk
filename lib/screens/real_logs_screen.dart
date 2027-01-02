import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_session_controller.dart';
import '../core/smart_diagnostics_engine.dart';
import '../core/ui_terminology.dart';
import '../widgets/app_update_prompt.dart';
import '../core/mihomo_models.dart' show CoreLogEntry, maskIpAddress;
import '../widgets/home_controls.dart';
import '../widgets/ui_slice.dart';
import '../core/log_redactor.dart';
import '../core/subscription_models.dart';
import '../core/traffic_telemetry.dart';
import '../models/app_state.dart';
import '../models/mock_data.dart' show NavTab;
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import 'log_actions.dart';
import 'subscriptions_list.dart' show profileDisplayName;

part 'traffic_stats.dart';
part 'smart_diagnostics.dart';

/// Full Task 12 Logs, Historical Traffic Analytics, and Diagnostics screen.
class RealLogsScreen extends StatefulWidget {
  const RealLogsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
    this.initialTab = 0,
  });

  final PrototypeState state;
  final bool isDesktopLayout;
  final int initialTab; // 0: 实时日志, 1: 历史流量统计, 2: 智能诊断

  @override
  State<RealLogsScreen> createState() => _RealLogsScreenState();
}

class _RealLogsScreenState extends State<RealLogsScreen> {
  late int _tab = widget.initialTab;
  String _level = 'ALL';
  LogCategory _category = LogCategory.all;
  String _logQuery = '';

  TrafficRangeKind _rangeKind = TrafficRangeKind.today;
  DateTime? _customStart;
  DateTime? _customEnd;
  TrafficDimension _dimension = TrafficDimension.app;
  TrafficStatsSummary? _trafficSummaryCache;
  (TrafficRangeKind, DateTime?, DateTime?, int, int, bool, int)? _trafficCacheKey;
  DateTime? _trafficCacheAt;

  TrafficStatsSummary _cachedTrafficSummary(TrafficHistoryStore history) {
    final now = DateTime.now();
    final key = (
      _rangeKind,
      _customStart,
      _customEnd,
      history.bucketCount,
      history.retentionDays,
      history.isLoaded,
      now.day,
    );
    final cached = _trafficSummaryCache;
    if (cached != null &&
        _trafficCacheKey == key &&
        _trafficCacheAt != null &&
        now.difference(_trafficCacheAt!) < const Duration(seconds: 5)) {
      return cached;
    }
    final next = history.query(
      kind: _rangeKind,
      customStart: _customStart,
      customEnd: _customEnd,
    );
    _trafficCacheKey = key;
    _trafficCacheAt = now;
    _trafficSummaryCache = next;
    return next;
  }

  void _updateView(VoidCallback action) => setState(action);

  CoreSessionController get core => widget.state.coreSession!;

  final _queryController = TextEditingController();
  final _queryFocus = FocusNode();
  bool _exporting = false;
  final _logRows=Expando<({bool wide,bool masked,MeridianColors colors,Widget row})>();
  @override
  void dispose() {
    _queryController.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final wide = widget.isDesktopLayout;
    final simple = widget.state.isSimpleMode;
    if (core.backendState.contractVersion != 1) {
      return const Center(child: Text('当前服务版本与日志页不兼容。'));
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
        wide ? 32 : 16,
        wide ? 20 : 8,
        wide ? 32 : 16,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                UiTerminology.logsTitle(simple: simple),
                style: TextStyle(
                  fontSize: wide ? 20 : 18,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              if (_tab != 1)
                TextButton.icon(
                  onPressed: _exporting
                      ? null
                      : () => _tab == 0
                            ? _exportLogs(context)
                            : _exportDiagnostics(context),
                  icon: const Icon(Icons.download_outlined, size: 18),
                  label: Text(
                    _exporting
                        ? '导出中…'
                        : _tab == 2
                        ? '导出诊断报告'
                        : '导出脱敏日志',
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: c.inkBody,
                    minimumSize: const Size(44, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            children: [
              for (final tab in simple
                  ? const [(2, '智能诊断'), (1, '流量统计'), (0, '详情与日志')]
                  : const [(0, '实时日志'), (1, '流量统计'), (2, '智能诊断')])
                Semantics(
                  button: true,
                  selected: _tab == tab.$1,
                  child: InkWell(
                    key: ValueKey('logs-tab-${tab.$1}'),
                    borderRadius: BorderRadius.circular(6),
                    onTap: () {
                      if (_tab != tab.$1) setState(() => _tab = tab.$1);
                    },
                    child: AnimatedContainer(
                      constraints: const BoxConstraints(minHeight: 44),
                      duration: MeridianMotion.duration(context),
                      curve: MeridianMotion.curve,
                      padding: EdgeInsets.symmetric(
                        horizontal: wide ? 14 : 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: tab.$1 == _tab
                            ? c.surfaceRaised
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Center(
                        widthFactor: 1,
                        child: Text(
                          tab.$2,
                          style: TextStyle(
                            color: _tab == tab.$1 ? c.ink : c.inkMuted,
                            fontSize: 14,
                            fontWeight: _tab == tab.$1
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: MeridianPanelMotion(
              view: _tab,
              child: switch (_tab) {
                1 => _buildTrafficStatsTab(context),
                2 => _buildDiagnosticsTab(context),
                _ => _buildLogsTab(context),
              },
            ),
          ),
        ],
      ),
    );
  }

  void _reset() {
    setState(() {
      _queryController.clear();
      _logQuery = '';
      _category = LogCategory.all;
      _level = 'ALL';
    });
  }

  static const _levels = {
    'ALL': '全部级别',
    'DEBUG': '调试',
    'INFO': '信息',
    'WARNING': '警告',
    'ERROR': '错误',
  };
  static final _ips = RegExp(
    r'(?<![a-fA-F0-9])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9])|(?<![a-fA-F0-9:])(?:[a-fA-F0-9]{0,4}:){2,7}[a-fA-F0-9]{0,4}(?![a-fA-F0-9:])',
  );
  String _text(CoreLogEntry entry) {
    return _sanitize(entry.message);
  }

  String _sanitize(String text) {
    final clean = LogRedactor.sanitizeError(text);
    if (!core.maskIp) return clean;
    return clean.replaceAllMapped(_ips, (match) {
      final value = match.group(0)!;
      return InternetAddress.tryParse(value) == null
          ? value
          : maskIpAddress(value);
    });
  }

  void _feedback(String text, {String? path}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          action: path == null
              ? null
              : SnackBarAction(
                  label: '复制路径',
                  onPressed: () => Clipboard.setData(ClipboardData(text: path)),
                ),
        ),
      );
  }

  Future<void> _copy(CoreLogEntry e) async {
    try {
      await Clipboard.setData(
        ClipboardData(
          text:
              '[${e.at.toIso8601String()}] [${e.level.toUpperCase()}] ${_text(e)}',
        ),
      );
      _feedback('已复制脱敏日志。');
    } catch (_) {
      _feedback('未能复制日志。');
    }
  }

  Widget _buildLogsTab(BuildContext context) {
    final store = core.logStore;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final c = MeridianColors.of(context);
        final pro = widget.state.isProMode;
        final category = pro ? _category : LogCategory.all;
        final filtering =
            category != LogCategory.all ||
            _level != 'ALL' ||
            _logQuery.isNotEmpty;
        final filtered = !filtering ? store.entries : store.filter(
          level: _level,
          category: category,
          query: _logQuery,
        );
        final style = MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : const AnimationStyle(
                duration: MeridianMotion.layout,
                reverseDuration: MeridianMotion.feedback,
                curve: MeridianMotion.curve,
              );
        final shape = RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(7),
        );
        Widget choice<T>(
          String tooltip,
          T selected,
          Map<T, String> options,
          ValueChanged<T> select,
        ) {
          return PopupMenuButton<T>(
            tooltip: tooltip,
            color: c.surface,
            shape: shape,
            popUpAnimationStyle: style,
            onSelected: select,
            itemBuilder: (_) => [
              for (final entry in options.entries)
                CheckedPopupMenuItem(
                  value: entry.key,
                  checked: entry.key == selected,
                  child: Text(entry.value),
                ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      options[selected]!,
                      style: TextStyle(
                        color: selected == options.keys.first
                            ? c.inkBody
                            : c.accent,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(Icons.expand_more, size: 16, color: c.inkMuted),
                  ],
                ),
              ),
            ),
          );
        }

        final search = TextField(
          controller: _queryController,
          focusNode: _queryFocus,
          onChanged: (v) => setState(() => _logQuery = v),
          autocorrect: false,
          enableSuggestions: false,
          style: TextStyle(fontSize: 14, color: c.ink),
          decoration: InputDecoration(
            prefixIcon: Icon(Icons.search, size: 18, color: c.inkMuted),
            hintText: '搜索日志',
            suffixIcon: _logQuery.isEmpty
                ? null
                : HomeAction(
                    '清除搜索',
                    Icons.close,
                    () => setState(() {
                      _logQuery = '';
                      _queryController.clear();
                    }),
                  ),
            contentPadding: const EdgeInsets.symmetric(vertical: 13),
            isDense: true,
            filled: true,
            fillColor: c.surfaceSubtle,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(7),
              borderSide: BorderSide.none,
            ),
          ),
        );
        final controls = Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            choice('日志级别', _level, _levels, (v) => setState(() => _level = v)),
            if (pro)
              choice('日志分类', _category, {
                for (final cat in LogCategory.values)
                  cat: cat == LogCategory.all ? '全部分类' : cat.label,
              }, (v) => setState(() => _category = v)),
            TextButton.icon(
              key: const ValueKey('logs-pause'),
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 44),
                foregroundColor: store.isPaused ? c.accent : c.inkBody,
                shape: shape,
              ),
              onPressed: () => store.setPaused(!store.isPaused),
              icon: Icon(
                store.isPaused ? Icons.play_arrow : Icons.pause,
                size: 18,
              ),
              label: Text(store.isPaused ? '恢复' : '暂停'),
            ),
            PopupMenuButton<String>(
              tooltip: '日志操作',
              icon: const Icon(Icons.more_horiz, size: 20),
              color: c.surface,
              shape: shape,
              popUpAnimationStyle: style,
              onSelected: (id) {
                if (id == 'clear') {
                  _showClearLogsDialog(context);
                } else {
                  _showLogLimitsDialog(context);
                }
              },
              itemBuilder: (_) => [
                if (pro)
                  const PopupMenuItem(value: 'limits', child: Text('容量上限')),
                PopupMenuItem(
                  value: 'clear',
                  child: Text('清空日志', style: TextStyle(color: c.danger)),
                ),
              ],
            ),
          ],
        );
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                _queryFocus.requestFocus,
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (_queryFocus.hasFocus) {
                if (_queryController.text.isNotEmpty) {
                  setState(() {
                    _queryController.clear();
                    _logQuery = '';
                  });
                } else {
                  _queryFocus.unfocus();
                }
              } else if (_queryController.text.isNotEmpty) {
                setState(() {
                  _queryController.clear();
                  _logQuery = '';
                });
              }
            },
          },
          child: Focus(
            autofocus: true,
            child: LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth >= 670;
                final compact =
                    box.maxHeight < 300 ||
                    MediaQuery.textScalerOf(context).scale(14) > 18;
                final tools = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (wide)
                      Row(
                        children: [
                          Expanded(child: search),
                          const SizedBox(width: 12),
                          controls,
                        ],
                      )
                    else ...[
                      search,
                      const SizedBox(height: 4),
                      controls,
                    ],
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            [
                              filtering
                                  ? '匹配 ${filtered.length} / ${store.entryCount} 条'
                                  : '${filtered.length} 条记录',
                              if (store.isPaused)
                                '已暂停 · 缓冲 ${store.pausedBufferedCount} 条',
                              if (store.droppedCount > 0)
                                '已淘汰 ${store.droppedCount} 条',
                            ].join('   '),
                            style: TextStyle(
                              color: store.isPaused ? c.accent : c.inkMuted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        if (filtering)
                          TextButton(
                            onPressed: _reset,
                            child: const Text('重置筛选'),
                          ),
                      ],
                    ),
                    const Divider(),
                  ],
                );
                // Reuse visible log rows across prepend batches. Receipts are
                // immutable, and reference identity distinguishes equal messages.
                final positions=Map<CoreLogEntry,int>.identity();
                int? indexFor(Key key){
                  if(key is! ObjectKey||key.value is! CoreLogEntry)return null;
                  final entry=key.value! as CoreLogEntry;
                  if(positions.isEmpty){
                    for(int i=0;i<filtered.length;i++){positions[filtered[i]]=i;}
                  }
                  return positions[entry];
                }
                final list = CustomScrollView(
                  key: const PageStorageKey('log-list'),
                  slivers: [
                    if (compact) SliverToBoxAdapter(child: tools),
                    if (filtered.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  filtering
                                      ? Icons.search_off
                                      : Icons.article_outlined,
                                  size: 30,
                                  color: c.inkMuted,
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  filtering ? '没有匹配的日志' : '暂无日志',
                                  style: TextStyle(
                                    color: c.ink,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  filtering
                                      ? '尝试其他关键词或重置筛选。'
                                      : store.isPaused
                                      ? '恢复后显示缓冲的记录。'
                                      : '服务和应用产生的日志会显示在这里。',
                                  style: TextStyle(
                                    color: c.inkMuted,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    else
                      SliverList.builder(
                        findChildIndexCallback:indexFor,
                        itemCount: filtered.length,
                        itemBuilder: (ctx, i) {
                          final e = filtered[i], t = e.at.toLocal();
                          final cached=_logRows[e];
                          if(cached!=null&&cached.wide==wide&&cached.masked==core.maskIp&&identical(cached.colors,c)){
                            return cached.row;
                          }
                          final level = e.level.toUpperCase();
                          final color = switch (level) {
                            'ERROR' => c.danger,
                            'WARN' || 'WARNING' => c.warn,
                            'DEBUG' => c.inkMuted,
                            _ => c.accent,
                          };
                          String two(int v) => v.toString().padLeft(2, '0');
                          final time = Text(
                            '${two(t.hour)}:${two(t.minute)}:${two(t.second)}',
                            style: monoStyle(ctx, size: 12, color: c.inkMuted),
                          );
                          final severity = Text(
                            _levels[level == 'WARN' ? 'WARNING' : level] ??
                                level,
                            style: TextStyle(
                              color: color,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          );
                          final message = Text(
                            _text(e),
                            style: monoStyle(
                              ctx,
                              size: 13,
                              height: 1.55,
                              color: c.inkBody,
                            ),
                          );
                          final copy = HomeAction(
                            '复制此条日志',
                            Icons.copy_outlined,
                            () => _copy(e),
                          );
                          final child=RepaintBoundary(key:ObjectKey(e),child:InkWell(
                            onLongPress: () => _copy(e),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (wide)
                                  Row(
                                    children: [
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(minWidth: 88),
                                        child: time,
                                      ),
                                      const SizedBox(width: 6),
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(minWidth: 70),
                                        child: severity,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 12,
                                          ),
                                          child: message,
                                        ),
                                      ),
                                      copy,
                                    ],
                                  )
                                else ...[
                                  Row(
                                    children: [
                                      time,
                                      const SizedBox(width: 14),
                                      severity,
                                      const Spacer(),
                                      copy,
                                    ],
                                  ),
                                  message,
                                  const SizedBox(height: 12),
                                ],
                                const Divider(),
                              ],
                            ),
                          ));
                          _logRows[e]=(wide:wide,masked:core.maskIp,colors:c,row:child);
                          return child;
                        },
                      ),
                  ],
                );
                final selectable=SelectionArea(child:list);
                return compact
                    ? selectable
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          tools,
                          Expanded(child: selectable),
                        ],
                      );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildDiagnosticsTab(BuildContext context) => _SmartDiagnostics(
    core: core,
    sanitize: _sanitize,
    simple: widget.state.isSimpleMode,
    state: widget.state,
    onOpenTab: widget.state.setTab,
  );

  String _fmtDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, "0")}-${d.day.toString().padLeft(2, "0")}';

  Future<void> _pickCustomRange(BuildContext context) async {
    final picked = await chooseTrafficRange(
      context,
      start: _customStart,
      end: _customEnd,
    );
    if (picked != null && mounted) {
      setState(() {
        _rangeKind = TrafficRangeKind.custom;
        _customStart = picked.start;
        _customEnd = picked.end;
      });
    }
  }

  Future<void> _exportLogs(BuildContext context) async {
    if (_exporting) return;
    final list = core.logStore.filter(
      level: _level,
      category: widget.state.isProMode ? _category : LogCategory.all,
      query: _logQuery,
    );
    if (list.isEmpty) {
      _feedback('当前没有可导出的记录。');
      return;
    }
    final dir = core.isolatedConfig.homeDir;
    final name = 'logs-redacted-${DateTime.now().millisecondsSinceEpoch}.txt';
    setState(() => _exporting = true);
    try {
      final file = await core.logStore.exportToFile(
        [dir, 'exports', name].join(Platform.pathSeparator),
        subset: [
          for (final e in list)
            CoreLogEntry(at: e.at, level: e.level, message: _text(e)),
        ],
      );
      _feedback('已导出 ${list.length} 条脱敏日志。', path: file.path);
    } catch (_) {
      _feedback('未能导出日志，请检查存储权限。');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportDiagnostics(BuildContext context) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final dir = core.isolatedConfig.homeDir;
      final ts = DateTime.now().millisecondsSinceEpoch;
      final outPath =
          '$dir${Platform.pathSeparator}exports${Platform.pathSeparator}diagnostic-report-$ts.txt';
      final findings = core.diagnoseCurrentState();
      final file = await core.logStore.exportToFile(
        outPath,
        subset: [
          for (final entry in core.logStore.entries)
            CoreLogEntry(
              at: entry.at,
              level: entry.level,
              message: _text(entry),
            ),
        ],
        findings: [
          for (final item in findings)
            DiagnosticFinding(
              id: item.id,
              domain: item.domain,
              severity: item.severity,
              title: item.title,
              summary: item.summary,
              suggestion: item.suggestion,
              rollbackStatus: item.rollbackStatus,
              rollbackDetail: _sanitize(item.rollbackDetail),
              occurrenceCount: item.occurrenceCount,
              lastSeen: item.lastSeen,
              sampleLine: _sanitize(item.sampleLine),
            ),
        ],
      );
      _feedback('已导出脱敏诊断报告。', path: file.path);
    } catch (_) {
      _feedback('导出失败，请检查本机存储权限。');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _showClearLogsDialog(BuildContext context) async {
    final disk = await showMeridianModal<bool>(
      context: context,
      maxWidth: 440,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('清空日志？', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 12),
            const Text('此操作影响全部记录，不受筛选条件限制。删除本地归档后无法恢复。'),
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('仅清空内存'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(
                    '同时删除归档',
                    style: TextStyle(color: MeridianColors.of(ctx).danger),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (!mounted || disk == null) return;
    try {
      await core.logStore.clear(clearDisk: disk);
      _feedback(disk ? '已清空日志和归档。' : '已清空内存中的日志。');
    } catch (_) {
      _feedback('清空未完成，请稍后重试。');
    }
  }

  Future<void> _confirmClearHistory(BuildContext context) async {
    final ok = await showMeridianModal<bool>(
      context: context,
      maxWidth: 420,
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('清理历史流量记录', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 10),
            const Text('确认删除全部本地持久化的历史流量统计数据？此操作不可撤销（不影响订阅剩余流量）。'),
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text('确认清空'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) {
      await core.telemetry.history.clearAll();
      _trafficSummaryCache = null;
      if (mounted) setState(() {});
    }
  }

  Future<void> _showLogLimitsDialog(BuildContext context) =>
      editLogLimits(context, core.logStore);
}
