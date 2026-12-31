import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/home_controls.dart';
import 'subscriptions_list.dart' show profileDisplayName;

import '../core/profile_manager.dart';
import '../core/log_redactor.dart';
import '../core/script_sandbox.dart';
import '../core/subscription_models.dart';
import '../models/app_state.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import 'override_actions.dart';
import 'config_preview.dart';

/// Task 09 真实「配置覆写、合并与安全脚本增强」页面。
///
/// 安全约束：**不可信脚本禁止静默执行**；任何内容修改都会自动吊销旧信任哈希，
/// 必须经用户查看静态风险扫描报告并显式确认后才允许在沙盒中运行。
class RealOverridesScreen extends StatefulWidget {
  const RealOverridesScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<RealOverridesScreen> createState() => _RealOverridesScreenState();
}

class _RealOverridesScreenState extends State<RealOverridesScreen> {
  ProfileManager get pm => widget.state.profileManager!;

  void _flash(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(LogRedactor.sanitizeError(msg))));
  }

  String? _busy;
  bool _guide = false;
  final _expanded = <String>{};
  final _search = TextEditingController();
  final _focus = FocusNode();
  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _run(String id, Future<void> Function() job) async {
    if (_busy != null) return;
    setState(() => _busy = id);
    try {
      await job();
    } catch (_) {
      if (mounted) _flash('操作未完成，请检查配置后重试。');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  String _name(ConfigOverrideEntry row) {
    final raw = row.name.trim();
    if (raw.isEmpty ||
        raw.contains('://') ||
        raw.contains('\\') ||
        raw.startsWith('/')) {
      return row.isScript ? '未命名脚本' : '未命名覆写';
    }
    return raw;
  }

  String _scope(ConfigOverrideEntry row) {
    if (row.scope == ConfigOverrideScope.global) return '全部订阅';
    final profile = pm.getProfileById(row.profileId);
    return profile == null ? '原订阅已移除' : profileDisplayName(profile);
  }

  bool _fresh(ConfigOverrideEntry row) {
    if (!mounted) return false;
    if (!pm.overrides.any((o) => identical(row, o))) {
      _flash('这项覆写已变化，请重新操作。');
      return false;
    }
    return true;
  }

  Future<void> _delete(ConfigOverrideEntry row) async {
    final ok = await showMeridianModal<bool>(
      context: context,
      maxWidth: 405,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('删除这项覆写？', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 12),
            Text('将移除「${_name(row)}」，保留原订阅。此操作无法撤销。'),
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: MeridianColors.of(ctx).danger,
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('确认删除'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (ok == true && _fresh(row)) {
      await pm.deleteOverride(row.id);
      _expanded.remove(row.id);
      _flash('已删除覆写。');
    }
  }

  Future<void> _action(String action, ConfigOverrideEntry entry) async {
    if (!_fresh(entry)) return;
    switch (action) {
      case 'edit':
        await _showOverrideEditor(context, entry.type, entry);
      case 'log':
        await executionLog(context, entry, _name(entry),
            maskIp: widget.state.coreSession?.maskIp ?? true);
      case 'audit':
        final changed = await auditScript(context, pm, entry, _name(entry));
        if (changed == true) {
          _flash(entry.isTrusted ? '已撤销信任。' : '已信任脚本当前版本。');
        }
      case 'delete':
        await _delete(entry);
      case 'up':
      case 'down':
        final index = pm.overrides.indexWhere((o) => o.id == entry.id);
        final delta = action == 'up' ? -1 : 1;
        if (index < 0 ||
            index + delta < 0 ||
            index + delta >= pm.overrides.length) {
          return;
        }
        await pm.reorderOverrides(index, index + (delta == 1 ? 2 : -1));
        _flash('顺序已更新，请预览合并结果。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final core = widget.state.coreSession!;
    return ListenableBuilder(
      listenable: Listenable.merge([pm, core]),
      builder: (ctx, _) {
        final c = MeridianColors.of(ctx);
        final snap = core.backendState;
        if (snap.contractVersion != 1) {
          return const Center(child: Text('当前服务版本与覆写页不兼容。'));
        }
        final active = pm.activeProfile;
        final rows = pm.overrides;
        final query = _search.text.trim().toLowerCase();
        final filtered = rows
            .where(
              (o) =>
                  _name(o).toLowerCase().contains(query) ||
                  _scope(o).toLowerCase().contains(query),
            )
            .toList();
        final pending = _busy != null;
        final narrow =
            !widget.isDesktopLayout || MediaQuery.sizeOf(ctx).width < 860;
        final reduced = MediaQuery.disableAnimationsOf(context);
        final style = reduced
            ? AnimationStyle.noAnimation
            : const AnimationStyle(
                duration: MeridianMotion.layout,
                reverseDuration: MeridianMotion.feedback,
                curve: MeridianMotion.curve,
              );
        final shape = RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(7),
        );
        final canPreview = active != null && !pending && !snap.operation.isBusy;
        void create(ConfigOverrideType type) => unawaited(
          _run('create', () => _showOverrideEditor(context, type, null)),
        );
        final add = PopupMenuButton<ConfigOverrideType>(
          tooltip: '新建覆写',
          enabled: !pending,
          shape: shape,
          color: c.surface,
          popUpAnimationStyle: style,
          onSelected: create,
          itemBuilder: (_) => const [
            PopupMenuItem(
              value: ConfigOverrideType.yamlMerge,
              child: Text('新建 YAML 覆写'),
            ),
            PopupMenuItem(
              value: ConfigOverrideType.jsScript,
              child: Text('新建 JS 脚本'),
            ),
          ],
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: pending ? c.surfaceRaised : c.accent,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.add,
                  size: 18,
                  color: pending ? c.inkMuted : c.onAccent,
                ),
                const SizedBox(width: 5),
                Text(
                  '新建',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: pending ? c.inkMuted : c.onAccent,
                  ),
                ),
              ],
            ),
          ),
        );
        final preview = TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: c.inkBody,
            minimumSize: const Size(44, 44),
            shape: shape,
          ),
          onPressed: canPreview
              ? () => _run('preview', () => _previewCompiled(context))
              : null,
          icon: const Icon(Icons.difference_outlined, size: 18),
          label: Text(_busy == 'preview' ? '预览中…' : '预览并应用'),
        );
        final guide = InkWell(
          key: const ValueKey('override-guide'),
          borderRadius: BorderRadius.circular(6),
          onTap: () => setState(() => _guide = !_guide),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 13),
                child: Text(
                  '使用说明',
                  style: TextStyle(fontSize: 13, color: c.inkMuted),
                ),
              ),
              AnimatedRotation(
                turns: _guide ? 0.5 : 0,
                duration: MeridianMotion.duration(context),
                curve: MeridianMotion.curve,
                child: Icon(Icons.expand_more, size: 18, color: c.inkMuted),
              ),
            ],
          ),
        );
        Widget quickStart(
          ConfigOverrideType type,
          IconData icon,
          String title,
          String detail,
        ) => InkWell(
          onTap: pending ? null : () => create(type),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Row(
              children: [
                Icon(icon, color: c.inkMuted, size: 21),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: c.ink,
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        detail,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.5,
                          color: c.inkMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Icons.chevron_right, color: c.inkMuted, size: 18),
              ],
            ),
          ),
        );
        final search = rows.length >= 5 || _search.text.isNotEmpty;
        return CallbackShortcuts(
          bindings: {
            if (search)
              const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                  _focus.requestFocus,
            const SingleActivator(LogicalKeyboardKey.escape): () {
              _focus.unfocus();
              setState(_search.clear);
            },
          },
          child: Focus(
            autofocus: true,
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    narrow ? 16 : 32,
                    narrow ? 8 : 20,
                    narrow ? 16 : 32,
                    0,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '配置覆写',
                                style: TextStyle(
                                  fontSize: narrow ? 18 : 20,
                                  color: c.ink,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (!narrow) ...[
                              preview,
                              const SizedBox(width: 10),
                            ],
                            add,
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (narrow)
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [preview, guide],
                          ),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                active == null
                                    ? '尚未选择订阅。可以先创建全局覆写。'
                                    : '预览目标 · ${profileDisplayName(active)}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: c.inkMuted,
                                ),
                              ),
                            ),
                            if (!narrow) guide,
                          ],
                        ),
                        MeridianReveal(
                          open: _guide,
                          builder: () => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Text(
                              '按列表顺序合并已启用且适用于目标订阅的覆写。开关只改变启用状态，应用前可以预览差异。\nYAML 可合并字段、前置或追加规则、删除键。JS 脚本需先审计并信任，修改内容后需重新确认。',
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.65,
                                color: c.inkBody,
                              ),
                            ),
                          ),
                        ),
                        if (search)
                          Padding(
                            padding: const EdgeInsets.only(top: 12, bottom: 4),
                            child: TextField(
                              controller: _search,
                              focusNode: _focus,
                              onChanged: (_) => setState(() {}),
                              decoration: InputDecoration(
                                hintText: '搜索覆写或订阅',
                                prefixIcon: const Icon(Icons.search, size: 18),
                                filled: true,
                                fillColor: c.surfaceSubtle,
                                suffixIcon: _search.text.isEmpty
                                    ? null
                                    : HomeAction(
                                        '清空搜索',
                                        Icons.close,
                                        () => setState(_search.clear),
                                      ),
                                isDense: true,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(7),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        const Divider(),
                        if (rows.isEmpty) ...[
                          const SizedBox(height: 24),
                          Text(
                            '还没有覆写',
                            style: TextStyle(
                              fontSize: 16,
                              color: c.ink,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '选择一种方式调整配置，原订阅保持不变。',
                            style: TextStyle(fontSize: 13, color: c.inkMuted),
                          ),
                          const SizedBox(height: 14),
                          quickStart(
                            ConfigOverrideType.yamlMerge,
                            Icons.description_outlined,
                            'YAML 覆写',
                            '添加规则、合并参数或移除不需要的字段',
                          ),
                          const Divider(),
                          quickStart(
                            ConfigOverrideType.jsScript,
                            Icons.code,
                            'JS 脚本',
                            '用脚本处理配置，审计并信任后才能运行',
                          ),
                        ] else if (filtered.isEmpty)
                          const Padding(
                            padding: EdgeInsets.only(top: 32),
                            child: Center(child: Text('没有匹配的覆写')),
                          ),
                      ],
                    ),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    narrow ? 16 : 32,
                    0,
                    narrow ? 16 : 32,
                    28,
                  ),
                  sliver: SliverList.builder(
                    itemCount: filtered.length,
                    itemBuilder: (context, i) {
                      final row = filtered[i],
                          index = rows.indexWhere(
                            (e) => e.id == filtered[i].id,
                          );
                      final risks = row.isScript
                          ? ScriptSandbox.scanRisks(row.content)
                          : const <ScriptRiskFinding>[];
                      final open = _expanded.contains(row.id);
                      void act(String action) =>
                          unawaited(_run(row.id, () => _action(action, row)));
                      final toggle = MeridianSwitchMotion(
                        control: Switch(
                          value: row.enabled,
                          activeThumbColor: Colors.white,
                          inactiveThumbColor: Colors.white,
                          activeTrackColor: c.accent,
                          inactiveTrackColor: c.isDark
                              ? c.hairlineStrong
                              : const Color(0xffbbbcc2),
                          trackOutlineColor: const WidgetStatePropertyAll(
                            Colors.transparent,
                          ),
                          onChanged: pending
                              ? null
                              : (v) => _run(row.id, () async {
                                  if (!_fresh(row)) return;
                                  await pm.updateOverride(
                                    row.copyWith(enabled: v),
                                  );
                                  _flash(
                                    v && row.isScript && !row.isTrusted
                                        ? '已启用，审计并信任前不会执行。'
                                        : '已更新启用状态，应用前请预览差异。',
                                  );
                                }),
                        ),
                      );
                      final menu = PopupMenuButton<String>(
                        tooltip: '覆写操作',
                        enabled: !pending,
                        color: c.surface,
                        shape: shape,
                        icon: const Icon(Icons.more_horiz, size: 20),
                        popUpAnimationStyle: style,
                        onSelected: act,
                        itemBuilder: (_) => [
                          const PopupMenuItem(value: 'edit', child: Text('编辑')),
                          if (row.isScript)
                            PopupMenuItem(
                              value: 'audit',
                              child: Text(row.isTrusted ? '撤销信任' : '审计并信任'),
                            ),
                          const PopupMenuItem(
                            value: 'log',
                            child: Text('执行日志'),
                          ),
                          PopupMenuItem(
                            value: 'up',
                            enabled: query.isEmpty && index > 0,
                            child: const Text('上移'),
                          ),
                          PopupMenuItem(
                            value: 'down',
                            enabled: query.isEmpty && index < rows.length - 1,
                            child: const Text('下移'),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Text(
                              '删除',
                              style: TextStyle(color: c.danger),
                            ),
                          ),
                        ],
                      );
                      return Column(
                        key: ValueKey(row.id),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: InkWell(
                                  onTap: () => setState(() {
                                    if (!_expanded.add(row.id)) {
                                      _expanded.remove(row.id);
                                    }
                                  }),
                                  borderRadius: BorderRadius.circular(6),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 16,
                                    ),
                                    child: Row(
                                      children: [
                                        SizedBox(
                                          width: narrow ? 26 : 36,
                                          child: Text(
                                            '${index + 1}',
                                            style: monoStyle(
                                              context,
                                              size: 13,
                                              color: c.inkMuted,
                                            ),
                                          ),
                                        ),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                _name(row),
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 15,
                                                  fontWeight: FontWeight.w500,
                                                  color: c.ink,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                [
                                                  row.isScript ? 'JS' : 'YAML',
                                                  _scope(row),
                                                  if (row.isScript)
                                                    row.isTrusted
                                                        ? '已信任'
                                                        : '未信任',
                                                  if (risks.isNotEmpty)
                                                    '${risks.length} 项风险',
                                                ].join(' · '),
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  height: 1.5,
                                                  color:
                                                      row.isScript &&
                                                          !row.isTrusted
                                                      ? c.warn
                                                      : c.inkMuted,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        AnimatedRotation(
                                          turns: open ? 0.5 : 0,
                                          duration: MeridianMotion.duration(
                                            context,
                                          ),
                                          curve: MeridianMotion.curve,
                                          child: Icon(
                                            Icons.expand_more,
                                            color: c.inkMuted,
                                            size: 17,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              if (!narrow)
                                HomeAction(
                                  '编辑',
                                  Icons.edit_outlined,
                                  pending ? null : () => act('edit'),
                                ),
                              toggle,
                              menu,
                            ],
                          ),
                          MeridianReveal(
                            open: open,
                            builder: () => Padding(
                              padding: EdgeInsets.fromLTRB(
                                narrow ? 26 : 36,
                                0,
                                8,
                                14,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SelectableText(
                                    'SHA-256  ${row.sha256}',
                                    style: monoStyle(
                                      context,
                                      size: 12,
                                      color: c.inkMuted,
                                    ),
                                  ),
                                  Wrap(
                                    spacing: 8,
                                    children: [
                                      if (row.isScript)
                                        TextButton(
                                          onPressed: pending
                                              ? null
                                              : () => act('audit'),
                                          child: Text(
                                            row.isTrusted ? '撤销信任' : '审计并信任',
                                          ),
                                        ),
                                      TextButton(
                                        onPressed: pending
                                            ? null
                                            : () => act('log'),
                                        child: const Text('执行日志'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const Divider(),
                        ],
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

  Future<void> _showOverrideEditor(
    BuildContext context,
    ConfigOverrideType type,
    ConfigOverrideEntry? existing,
  ) async {
    final saved = await editOverride(context, pm, type, existing);
    if (saved == true) _flash('已保存覆写，应用前请预览差异。');
  }

  Future<void> _previewCompiled(BuildContext context) async {
    final active = pm.activeProfile;
    if (active == null) return;
    await previewCompiled(context, pm, active, _flash, overrides: true);
  }
}
