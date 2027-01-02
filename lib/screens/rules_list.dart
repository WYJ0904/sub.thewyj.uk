import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/context_help.dart';
import '../core/backend_state.dart';
import '../core/mihomo_models.dart' show maskIpAddress;
import '../core/subscription_models.dart';
import '../emoji/emoji.dart';
import '../theme/meridian_theme.dart';
import 'subscriptions_list.dart' show profileDisplayName;

enum RuleAction { toggle, up, down, delete }

enum _Sort {
  priority('匹配顺序'),
  type('类型'),
  target('策略'),
  payload('内容'),
  hits('命中次数');

  const _Sort(this.label);
  final String label;
}

class RulesList extends StatefulWidget {
  const RulesList({
    super.key,
    required this.rules,
    this.stats = BackendRuleStatsState.empty,
    required this.maskIp,
    required this.profile,
    required this.applyState,
    required this.running,
    required this.runtime,
    required this.loading,
    required this.failed,
    required this.dirty,
    required this.saving,
    required this.reload,
    required this.add,
    required this.save,
    required this.edit,
    required this.target,
    required this.change,
    required this.resources,
  });
  final List<RuleDraftEntry> rules;
  final BackendRuleStatsState stats;
  final bool maskIp;
  final SubscriptionProfile? profile;
  final BackendProfileApplyState applyState;
  final bool running, runtime, loading, failed, dirty, saving;
  final VoidCallback add, save, reload;
  final ValueChanged<int> edit, target, resources;
  final void Function(int index, RuleAction action) change;
  @override
  State<RulesList> createState() => _RulesListState();
}

class _RulesListState extends State<RulesList> {
  final search = TextEditingController();
  final focus = FocusNode();
  _Sort sort = _Sort.priority;
  bool sampling = false;
  bool get readOnly => widget.runtime || sampling;
  @override
  void didUpdateWidget(RulesList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.running) sampling = false;
    if (oldWidget.stats.configRevision != widget.stats.configRevision &&
            readOnly ||
        !widget.running && sort == _Sort.hits) {
      type = null;
      target = null;
      sort = _Sort.priority;
    }
  }

  void _setSample(bool show, {bool byCount = false}) {
    setState(() {
      sampling = show;
      type = null;
      target = null;
      search.clear();
      sort = byCount ? _Sort.hits : _Sort.priority;
    });
  }

  String get _sampleCaption {
    final stats = widget.stats;
    if (!stats.statsAvailable) return '本次配置暂无采样数据';
    String local(DateTime? at) {
      if (at == null) return '—';
      return at
          .toLocal()
          .toIso8601String()
          .substring(0, 19)
          .replaceFirst('T', ' ');
    }

    return [
      '采样时间 ${local(stats.statsPeriodStart)} 至 ${local(stats.statsPeriodEnd)}',
      '去重连接 ${stats.uniqueConnectionCount}',
      if (stats.unattributedConnectionCount > 0)
        '未归因 ${stats.unattributedConnectionCount}',
      if (stats.truncated) '采样已截断，计数不完整',
    ].join(' · ');
  }

  String? type, target;
  Object? _cacheKey;
  ({
    List<BackendRuleSummary> samples,
    bool hasHits,
    List<RuleDraftEntry> rules,
    Set<String> types,
    Set<String> targets,
    List<(int, RuleDraftEntry)> rows,
  })? _cachedData;
  @override
  void dispose() {
    search.dispose();
    focus.dispose();
    super.dispose();
  }

  void reset() => setState(() {
    type = null;
    target = null;
    search.clear();
    sort = _Sort.priority;
  });
  bool get editable =>
      !readOnly &&
      widget.profile != null &&
      !widget.loading &&
      !widget.failed &&
      !widget.saving;
  String get profileStatus {
    if (readOnly) return '运行规则 · 只读';
    final p = widget.profile;
    if (p == null) return '未选择配置';
    if (widget.dirty) return '有未保存的修改';
    final apply = widget.applyState;
    if (apply.lastAttemptProfileId == p.id &&
        apply.status == ProfileApplyStatus.applying) {
      return '正在应用';
    }
    if (apply.resultsByProfile[p.id]?.status == ProfileApplyStatus.failed ||
        apply.lastAttemptProfileId == p.id &&
            apply.status == ProfileApplyStatus.failed) {
      return '应用失败，请到订阅管理重试';
    }
    if (!widget.running) return '已选中，服务未启动';
    if (apply.appliedProfileId != p.id) return '已选中，尚未生效';
    return '已选配置';
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final q = search.text.trim().toLowerCase();
    final stats = widget.stats;
    int? count(BackendRuleSummary sample) =>
        stats.statsAvailable && !sample.isShadowedDuplicate
        ? sample.hitCount
        : null;
    final key = (
      readOnly,
      widget.running,
      widget.rules,
      stats.configRevision,
      stats.items.length,
      stats.uniqueConnectionCount,
      stats.statsAvailable,
      q,
      type,
      target,
      sort,
    );
    if (_cacheKey != key || _cachedData == null) {
      final samples = widget.running
          ? stats.items
                .where((e) => e.configRevision == stats.configRevision)
                .toList()
          : <BackendRuleSummary>[];
      final hasHits = samples.any((e) => count(e) != null);
      final rules = readOnly
          ? [
              for (final item in samples)
                RuleDraftEntry(
                  type: item.type,
                  payload: item.payload,
                  target: item.proxy,
                  origin: 'runtime',
                ),
            ]
          : widget.rules;
      final types = <String>{}, targets = <String>{};
      final rows = <(int, RuleDraftEntry)>[];
      for (final (index, r) in rules.indexed) {
        types.add(r.type);
        targets.add(r.target);
        if (type != null && type != r.type ||
            target != null && target != r.target) {
          continue;
        }
        if (q.isNotEmpty &&
            ![
              r.type,
              r.payload,
              r.target,
              _targetName(r.target),
              if (r.isMatchRule) '其余所有流量',
            ].any((x) => x.toLowerCase().contains(q))) {
          continue;
        }
        rows.add((index, r));
      }
      if (sort != _Sort.priority) {
        rows.sort((a, b) {
          final comp = switch (sort) {
            _Sort.type => a.$2.type.compareTo(b.$2.type),
            _Sort.target => a.$2.target.compareTo(b.$2.target),
            _Sort.payload => a.$2.payload.compareTo(b.$2.payload),
            _Sort.hits =>
              readOnly
                  ? (count(samples[b.$1]) ?? -1).compareTo(
                      count(samples[a.$1]) ?? -1,
                    )
                  : 0,
            _Sort.priority => 0,
          };
          return comp == 0 ? a.$1.compareTo(b.$1) : comp;
        });
      }
      _cacheKey = key;
      _cachedData = (
        samples: samples,
        hasHits: hasHits,
        rules: rules,
        types: types,
        targets: targets,
        rows: rows,
      );
    }
    final data = _cachedData!;
    final samples = data.samples;
    final hasHits = data.hasHits;
    final rules = data.rules;
    final types = data.types;
    final targets = data.targets;
    final rows = data.rows;
    final style = TextButton.styleFrom(
      foregroundColor: c.inkBody,
      minimumSize: const Size(44, 44),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    );
    final motion = MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: MeridianMotion.layout,
            reverseDuration: MeridianMotion.feedback,
            curve: MeridianMotion.curve,
          );
    final resources = PopupMenuButton<int>(
      tooltip: '规则资源',
      popUpAnimationStyle: motion,
      onSelected: widget.resources,
      icon: const Icon(Icons.more_horiz, size: 20),
      itemBuilder: (_) => const [
        PopupMenuItem(value: 1, child: Text('规则集管理')),
        PopupMenuItem(value: 2, child: Text('GeoX 资源')),
      ],
    );
    Widget filter(
      String title,
      String? current,
      Set<String> options,
      ValueChanged<String?> onChanged,
    ) {
      return PopupMenuButton<String>(
        tooltip: title,
        popUpAnimationStyle: motion,
        enabled: options.isNotEmpty || current != null,
        itemBuilder: (_) => [
          CheckedPopupMenuItem(
            value: '',
            checked: current == null,
            child: Text(title),
          ),
          for (final o in options)
            if (o.isNotEmpty)
              CheckedPopupMenuItem(
                value: o,
                checked: o == current,
                child: EmojiText(
                  o,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
        ],
        onSelected: (value) =>
            setState(() => onChanged(value.isEmpty ? null : value)),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44, maxWidth: 144),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: EmojiText(
                  current ?? title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: current == null ? c.inkBody : c.accent,
                    fontSize: 13,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.expand_more, size: 16, color: c.inkMuted),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (ctx, box) {
        final wide =
            box.maxWidth >= 760 &&
            MediaQuery.textScalerOf(context).scale(14) <= 18;
        final margin = wide ? 32.0 : 16.0;
        final toolbar = Row(
          children: [
            Expanded(
              child: Text(
                '规则管理',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: wide ? 20 : 18,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
            ),
            if (wide) ...[
              TextButton(
                onPressed: () => widget.resources(1),
                style: style,
                child: const Text('规则集管理'),
              ),
              TextButton(
                onPressed: () => widget.resources(2),
                style: style,
                child: const Text('GeoX 资源'),
              ),
              const SizedBox(width: 12),
            ],
            if (!readOnly && widget.profile != null) ...[
              if (wide)
                TextButton.icon(
                  onPressed: editable ? widget.save : null,
                  style: style,
                  icon: const Icon(Icons.save_outlined, size: 18),
                  label: Text(widget.saving ? '保存中…' : '保存规则'),
                )
              else
                IconButton(
                  onPressed: editable ? widget.save : null,
                  tooltip: '保存规则',
                  icon: const Icon(Icons.save_outlined, size: 19),
                ),
              const SizedBox(width: 6),
              if (wide)
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: editable ? widget.add : null,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('新增规则'),
                )
              else
                IconButton(
                  tooltip: '新增规则',
                  onPressed: editable ? widget.add : null,
                  icon: Icon(Icons.add, color: c.accent),
                ),
            ],
            if (!wide) resources,
          ],
        );
        final searchField = TextField(
          focusNode: focus,
          controller: search,
          onChanged: (_) => setState(() {}),
          style: TextStyle(color: c.ink, fontSize: 14),
          decoration: InputDecoration(
            hintText: '搜索规则、内容或策略',
            isDense: true,
            filled: true,
            fillColor: c.surfaceSubtle,
            hintStyle: TextStyle(color: c.inkMuted, fontSize: 14),
            prefixIcon: Icon(Icons.search, size: 19, color: c.inkMuted),
            suffixIcon: search.text.isEmpty
                ? null
                : IconButton(
                    tooltip: '清空搜索',
                    onPressed: () => setState(search.clear),
                    icon: const Icon(Icons.close, size: 17),
                  ),
            contentPadding: const EdgeInsets.symmetric(
              vertical: 14,
              horizontal: 12,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(
                color: c.accent.withValues(alpha: .5),
                width: 1.5,
              ),
            ),
          ),
        );
        final filters = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: filter('全部类型', type, types, (v) => type = v)),
            Flexible(child: filter('全部策略', target, targets, (v) => target = v)),
            PopupMenuButton<_Sort>(
              tooltip: '显示排序',
              popUpAnimationStyle: motion,
              onSelected: (s) {
                if (s == _Sort.hits && !readOnly) {
                  _setSample(true, byCount: true);
                } else {
                  setState(() => sort = s);
                }
              },
              icon: Icon(
                Icons.sort,
                size: 20,
                color: sort == _Sort.priority ? c.inkMuted : c.accent,
              ),
              itemBuilder: (_) => [
                for (final s in _Sort.values)
                  CheckedPopupMenuItem(
                    value: s,
                    checked: sort == s,
                    enabled: s != _Sort.hits || hasHits,
                    child: Text(
                      s == _Sort.hits && !hasHits
                          ? '命中次数（暂无数据）'
                          : s == _Sort.hits
                          ? '采样命中次数'
                          : s.label,
                    ),
                  ),
              ],
            ),
            if (q.isNotEmpty ||
                type != null ||
                target != null ||
                sort != _Sort.priority)
              IconButton(
                tooltip: '重置筛选',
                onPressed: reset,
                icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
              ),
          ],
        );
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (focus.hasFocus) {
                if (search.text.isNotEmpty) {
                  setState(search.clear);
                } else {
                  focus.unfocus();
                }
              } else if (search.text.isNotEmpty) {
                setState(search.clear);
              }
            },
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                focus.requestFocus,
            if (editable)
              const SingleActivator(LogicalKeyboardKey.keyS, control: true):
                  widget.save,
          },
          child: Focus(
            autofocus: true,
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    margin,
                    wide ? 20 : 8,
                    margin,
                    0,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        toolbar,
                        SizedBox(height: wide ? 22 : 12),
                        Wrap(
                          spacing: 12,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (!readOnly && widget.profile != null)
                              EmojiText(
                                profileDisplayName(widget.profile!),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: c.ink,
                                ),
                              ),
                            if (widget.running && !widget.runtime)
                              TextButton(
                                onPressed: () => _setSample(!sampling),
                                child: Text(sampling ? '返回草稿' : '采样命中'),
                              ),
                            Text(
                              profileStatus,
                              style: TextStyle(
                                fontSize: 13,
                                color: widget.dirty ? c.accent : c.inkMuted,
                              ),
                            ),
                            if (readOnly || (!widget.loading && !widget.failed))
                              Text(
                                rows.length == rules.length
                                    ? '${rows.length} 条规则'
                                    : '${rows.length} / ${rules.length} 条规则',
                                style: TextStyle(
                                  color: c.inkMuted,
                                  fontSize: 13,
                                ),
                              ),
                          ],
                        ),
                        if (readOnly)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              _sampleCaption,
                              style: TextStyle(
                                fontSize: 12,
                                color: stats.truncated ? c.warn : c.inkMuted,
                              ),
                            ),
                          ),
                        if (rules.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          if (wide)
                            Row(
                              children: [
                                Expanded(child: searchField),
                                const SizedBox(width: 20),
                                filters,
                              ],
                            )
                          else ...[
                            searchField,
                            const SizedBox(height: 4),
                            Align(
                              alignment: Alignment.centerRight,
                              child: filters,
                            ),
                          ],
                          SizedBox(height: wide ? 18 : 4),
                          if (sort != _Sort.priority)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: HelpLabel(
                                '按${sort.label}显示',
                                '这里只调整列表顺序，规则仍按序号匹配。',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.inkMuted,
                                ),
                              ),
                            ),
                          if (wide)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: DefaultTextStyle(
                                style: TextStyle(
                                  color: c.inkMuted,
                                  fontSize: 12,
                                ),
                                child: Row(
                                  children: [
                                    const SizedBox(
                                      width: 40,
                                      child: Text('顺序'),
                                    ),
                                    if (!readOnly)
                                      const SizedBox(
                                        width: 48,
                                        child: Text(
                                          '启用',
                                          textAlign: TextAlign.center,
                                        ),
                                      ),
                                    const SizedBox(
                                      width: 158,
                                      child: Text('规则类型'),
                                    ),
                                    const Expanded(child: Text('匹配内容')),
                                    const SizedBox(
                                      width: 164,
                                      child: Text('目标策略'),
                                    ),
                                    if (readOnly)
                                      const SizedBox(
                                        width: 108,
                                        child: Text(
                                          '采样命中',
                                          textAlign: TextAlign.end,
                                        ),
                                      ),
                                    if (!readOnly) const SizedBox(width: 88),
                                  ],
                                ),
                              ),
                            ),
                        ] else
                          const SizedBox(height: 14),
                        const Divider(),
                      ],
                    ),
                  ),
                ),
                if (rows.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              (!readOnly && widget.failed)
                                  ? Icons.error_outline
                                  : Icons.rule_outlined,
                              size: 32,
                              color: c.inkMuted,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              (!readOnly && widget.loading)
                                  ? '正在读取规则…'
                                  : (!readOnly && widget.failed)
                                  ? '规则读取失败'
                                  : rules.isNotEmpty
                                  ? '没有匹配的规则'
                                  : widget.profile == null && !readOnly
                                  ? '选择订阅或启动服务后即可查看规则'
                                  : readOnly
                                  ? '暂无本修订的运行规则'
                                  : '此配置暂无规则',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: c.inkBody),
                            ),
                            if (!readOnly && widget.failed)
                              TextButton(
                                onPressed: widget.reload,
                                child: const Text('重试'),
                              ),
                            if (rules.isNotEmpty)
                              TextButton(
                                onPressed: reset,
                                child: const Text('清除筛选'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(margin, 0, margin, 20),
                    sliver: SliverList.builder(
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final (i, r) = rows[index];
                        return _RuleLine(
                          key: readOnly
                              ? ValueKey((
                                  stats.configRevision,
                                  samples[i].ruleId,
                                ))
                              : ValueKey(i),
                          hits: readOnly ? count(samples[i]) : null,
                          duplicate: readOnly && samples[i].isShadowedDuplicate,
                          row: r,
                          maskIp: widget.maskIp,
                          index: readOnly ? samples[i].index : i,
                          wide: wide,
                          runtime: readOnly,
                          canEdit: editable,
                          canMove:
                              sort == _Sort.priority &&
                              q.isEmpty &&
                              type == null &&
                              target == null,
                          last: i == rules.length - 1,
                          motion: motion,
                          change: (action) => widget.change(i, action),
                          target: () => widget.target(i),
                          edit: () => widget.edit(i),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

String _targetName(String raw) => switch (raw) {
  'DIRECT' => '直连',
  'REJECT' => '拒绝',
  'REJECT-DROP' => '丢弃',
  'PASS' => '跳过',
  _ => raw,
};

class _RuleLine extends StatelessWidget {
  const _RuleLine({
    super.key,
    required this.row,
    required this.hits,
    required this.duplicate,
    required this.maskIp,
    required this.index,
    required this.wide,
    required this.runtime,
    required this.canEdit,
    required this.canMove,
    required this.last,
    required this.motion,
    required this.change,
    required this.target,
    required this.edit,
  });
  final RuleDraftEntry row;
  final int? hits;
  final bool duplicate;
  final int index;
  final bool wide, runtime, canEdit, canMove, last, maskIp;
  final AnimationStyle motion;
  final ValueChanged<RuleAction> change;
  final VoidCallback target, edit;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final r = row;
    final content = r.isMatchRule
        ? '其余所有流量'
        : r.payload.isEmpty
        ? '—'
        : maskIp && r.type.toUpperCase().contains('IP-CIDR')
        ? [
            maskIpAddress(r.payload.split('/').first),
            ...r.payload.split('/').skip(1),
          ].join('/')
        : r.payload;
    final valueStyle = TextStyle(
      fontSize: 14,
      color: r.enabled ? c.ink : c.inkMuted,
      decoration: r.enabled ? null : TextDecoration.lineThrough,
    );
    final number = SizedBox(
      width: wide ? 40 : 30,
      child: FittedBox(
        alignment: Alignment.centerLeft,
        fit: BoxFit.scaleDown,
        child: Text(
          '${index + 1}',
          style: TextStyle(
            color: c.inkMuted,
            fontSize: 13,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
    final hitText = Text(
      duplicate
          ? '重复 · 暂无数据'
          : hits == null
          ? '暂无数据'
          : '$hits 次',
      textAlign: TextAlign.end,
      style: TextStyle(
        color: hits == null ? c.inkMuted : c.inkBody,
        fontSize: 12,
      ),
    );
    final toggle = Tooltip(
      message: r.enabled ? '停用此规则' : '启用此规则',
      child: Checkbox(
        value: r.enabled,
        side: BorderSide(color: c.hairlineStrong),
        onChanged: canEdit ? (_) => change(RuleAction.toggle) : null,
      ),
    );
    final type = Tooltip(
      message: r.type,
      child: Text(
        r.type,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: c.inkMuted,
          fontSize: wide ? 13 : 12,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
    final payload = Tooltip(
      message: content,
      child: Text(
        content,
        maxLines: wide ? 1 : 2,
        overflow: TextOverflow.ellipsis,
        style: valueStyle,
      ),
    );
    final destination = Tooltip(
      message: r.target,
      child: InkWell(
        onTap: canEdit ? target : null,
        borderRadius: BorderRadius.circular(6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: EmojiText(
                  _targetName(r.target),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: r.enabled ? c.inkBody : c.inkMuted,
                  ),
                ),
              ),
              if (!runtime) ...[
                const SizedBox(width: 6),
                Icon(Icons.expand_more, size: 17, color: c.inkMuted),
              ],
            ],
          ),
        ),
      ),
    );
    final more = PopupMenuButton<RuleAction>(
      tooltip: '规则 ${index + 1} 的操作',
      enabled: canEdit,
      icon: const Icon(Icons.more_horiz, size: 19),
      popUpAnimationStyle: motion,
      onSelected: change,
      itemBuilder: (_) => [
        PopupMenuItem(
          value: RuleAction.up,
          enabled: canMove && index > 0,
          child: const Text('上移'),
        ),
        PopupMenuItem(
          value: RuleAction.down,
          enabled: canMove && !last,
          child: const Text('下移'),
        ),
        PopupMenuItem(
          value: RuleAction.delete,
          child: Text('从草稿删除', style: TextStyle(color: c.danger)),
        ),
      ],
    );
    final pencil = IconButton(
      tooltip: '编辑规则 ${index + 1}',
      onPressed: canEdit ? edit : null,
      icon: Icon(Icons.edit_outlined, size: 18, color: c.inkMuted),
    );
    return Column(
      children: [
        AnimatedContainer(
          duration: MeridianMotion.duration(context),
          curve: MeridianMotion.curve,
          color: r.enabled ? Colors.transparent : c.surfaceSubtle,
          padding: EdgeInsets.symmetric(vertical: wide ? 6 : 8),
          child: wide
              ? Row(
                  children: [
                    number,
                    if (!runtime) SizedBox(width: 48, child: toggle),
                    SizedBox(width: 158, child: type),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 16),
                        child: payload,
                      ),
                    ),
                    SizedBox(width: 164, child: destination),
                    if (runtime) SizedBox(width: 108, child: hitText),
                    if (!runtime) ...[
                      SizedBox(width: 44, child: pencil),
                      SizedBox(width: 44, child: more),
                    ],
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        number,
                        if (!runtime) toggle,
                        Expanded(child: type),
                        if (runtime) hitText,
                        if (!runtime) ...[pencil, more],
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 30),
                      child: Row(
                        children: [
                          Expanded(flex: 3, child: payload),
                          const SizedBox(width: 12),
                          Flexible(flex: 2, child: destination),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
        const Divider(),
      ],
    );
  }
}
