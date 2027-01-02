import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../core/backend_state.dart';
import '../core/subscription_models.dart';
import '../emoji/emoji.dart';
import '../theme/meridian_theme.dart';
import 'subscriptions_list.dart' show profileDisplayName;

class RuleSetsView extends StatefulWidget {
  const RuleSetsView({
    super.key,
    required this.profile,
    required this.defined,
    required this.live,
    required this.apply,
    required this.running,
    required this.loading,
    required this.failed,
    required this.back,
    required this.geo,
    required this.add,
    required this.edit,
    required this.delete,
    required this.update,
    required this.reload,
    required this.refresh,
  });
  final SubscriptionProfile? profile;
  final List<RuleProviderDraft> defined;
  final BackendProvidersState live;
  final BackendProfileApplyState apply;
  final bool running, loading, failed;
  final VoidCallback back, geo, add, reload;
  final Future<void> Function() refresh;
  final ValueChanged<int> edit;
  final ValueChanged<String> delete;
  final Future<bool> Function(String) update;
  @override
  State<RuleSetsView> createState() => _RuleSetsViewState();
}

class _RuleSetsViewState extends State<RuleSetsView> {
  final search = TextEditingController();
  bool updating = false;
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  bool get canEdit =>
      widget.profile != null && !widget.loading && !widget.failed && !updating;
  List<BackendProviderSummary> get rules =>
      widget.live.items.where((p) => p.kind == 'rule').toList(growable: false);
  bool locked(BackendProviderSummary p) =>
      p.isShadowedByCoreNameCollision ||
      p.isUpdating ||
      widget.live.updatingProviderIds.contains(p.providerId);
  bool get busy =>
      updating ||
      widget.live.loadStage == ProviderLoadStage.loading ||
      widget.live.updatingProviderIds.isNotEmpty;
  Future<void> update(List<BackendProviderSummary> items) async {
    if (!widget.running || busy) return;
    final profile = widget.apply.appliedProfileId;
    final revision = widget.apply.appliedRevision;
    setState(() => updating = true);
    try {
      for (final item in items) {
        if (!mounted ||
            !widget.running ||
            profile != widget.apply.appliedProfileId ||
            revision != widget.apply.appliedRevision) {
          break;
        }
        final current = widget.live.items
            .where((p) => p.providerId == item.providerId && p.kind == 'rule')
            .firstOrNull;
        if (current != null && !locked(current)) {
          await widget.update(current.providerId);
        }
      }
    } finally {
      if (mounted) setState(() => updating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final q = search.text.trim().toLowerCase();
    final all = rules;
    final saved = widget.defined.indexed
        .where((e) => e.$2.name.toLowerCase().contains(q))
        .toList();
    final live = all.where((p) => p.name.toLowerCase().contains(q)).toList();
    final isLoading = widget.live.loadStage == ProviderLoadStage.loading;
    final isFailed =
        widget.running && widget.live.loadStage == ProviderLoadStage.failed;
    final hasRows =
        widget.defined.isNotEmpty || widget.running && all.isNotEmpty;
    final wide =
        MediaQuery.sizeOf(context).width >= 880 &&
        MediaQuery.textScalerOf(context).scale(14) < 19;
    final pad = wide ? 32.0 : 16.0;
    final titleStyle = TextStyle(
      color: c.ink,
      fontSize: wide ? 20 : 18,
      fontWeight: FontWeight.w600,
    );
    final meta = TextStyle(color: c.inkMuted, fontSize: 13, height: 1.5);
    final button = TextButton.styleFrom(
      foregroundColor: c.inkBody,
      minimumSize: const Size(44, 44),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    );
    final canUpdate = widget.running && !busy && all.any((p) => !locked(p));
    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 10),
      child: Text(
        text,
        style: TextStyle(
          color: c.inkBody,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    Widget heading(
      String name,
      String detail,
      IconData icon, {
      String? warning,
    }) => Row(
      children: [
        Icon(icon, size: 20, color: c.inkMuted),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Tooltip(
                message: name,
                child: EmojiText(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.ink,
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(detail, style: meta),
              if (warning != null)
                Text(warning, style: meta.copyWith(color: c.warn)),
            ],
          ),
        ),
      ],
    );
    Widget listRow(Widget content, List<Widget> actions) => Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Row(
            children: [
              Expanded(child: content),
              const SizedBox(width: 8),
              ...actions,
            ],
          ),
        ),
        const Divider(),
      ],
    );
    final current = widget.profile;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (done, _) {
        if (!done) widget.back();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): widget.back,
        },
        child: CustomScrollView(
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
                        tooltip: '返回规则管理',
                        icon: const Icon(Icons.arrow_back_rounded, size: 20),
                        onPressed: widget.back,
                      ),
                      Expanded(
                        child: Text(
                          '规则集管理',
                          style: titleStyle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (wide) ...[
                        TextButton(
                          onPressed: widget.geo,
                          style: button,
                          child: const Text('GeoX 资源'),
                        ),
                        if (widget.running)
                          TextButton.icon(
                            onPressed: canUpdate ? () => update(all) : null,
                            style: button,
                            icon: const Icon(Icons.sync, size: 18),
                            label: Text(updating ? '更新中…' : '更新全部'),
                          ),
                        if (widget.running)
                          IconButton(
                            tooltip: '刷新列表',
                            onPressed: busy ? null : widget.refresh,
                            icon: const Icon(Icons.refresh, size: 19),
                          ),
                        const SizedBox(width: 10),
                        FilledButton.icon(
                          onPressed: canEdit ? widget.add : null,
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('新增规则集'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(44, 44),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                      ] else ...[
                        IconButton(
                          tooltip: '新增规则集',
                          onPressed: canEdit ? widget.add : null,
                          icon: const Icon(Icons.add),
                        ),
                        PopupMenuButton<int>(
                          tooltip: '更多操作',
                          icon: const Icon(Icons.more_horiz),
                          popUpAnimationStyle:
                              MediaQuery.disableAnimationsOf(context)
                              ? AnimationStyle.noAnimation
                              : const AnimationStyle(
                                  duration: MeridianMotion.layout,
                                  reverseDuration: MeridianMotion.feedback,
                                ),
                          onSelected: (v) {
                            switch (v) {
                              case 0:
                                widget.geo();
                              case 1:
                                widget.refresh();
                              case 2:
                                update(all);
                            }
                          },
                          itemBuilder: (_) => [
                            const PopupMenuItem(
                              value: 0,
                              child: Text('GeoX 资源'),
                            ),
                            PopupMenuItem(
                              value: 1,
                              enabled: widget.running && !busy,
                              child: const Text('刷新列表'),
                            ),
                            PopupMenuItem(
                              value: 2,
                              enabled: canUpdate,
                              child: const Text('更新全部规则集'),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 18),
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        current == null ? '未选择配置' : profileDisplayName(current),
                        style: titleStyle.copyWith(fontSize: 16),
                      ),
                      Text(
                        !widget.running
                            ? '服务未启动'
                            : widget.apply.hasPendingMismatch
                            ? '所选配置尚未生效'
                            : '服务已启动',
                        style: meta,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (hasRows || q.isNotEmpty) ...[
                    TextField(
                      controller: search,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        hintText: '搜索规则集',
                        hintStyle: meta,
                        filled: true,
                        fillColor: c.surfaceSubtle,
                        isDense: true,
                        prefixIcon: const Icon(Icons.search, size: 19),
                        suffixIcon: search.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清空搜索',
                                icon: const Icon(Icons.close, size: 17),
                                onPressed: () => setState(search.clear),
                              ),
                        border: OutlineInputBorder(
                          borderSide: BorderSide.none,
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ],
                  if (widget.loading || widget.running && isLoading)
                    const LinearProgressIndicator(minHeight: 2),
                  if (widget.failed || isFailed)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.failed ? '读取配置失败' : '刷新失败，保留上次读取的列表',
                            style: meta.copyWith(color: c.warn),
                          ),
                        ),
                        TextButton(
                          onPressed: widget.failed
                              ? widget.reload
                              : widget.refresh,
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  if (widget.running && widget.apply.hasPendingMismatch)
                    Text(
                      '已加载的规则集来自此前生效的配置。',
                      style: meta.copyWith(color: c.warn),
                    ),
                  if (!hasRows) const Divider(),
                  if (saved.isNotEmpty) label('所选配置  ${saved.length}'),
                ],
              ),
            ),
          ),
          if (saved.isNotEmpty)
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: pad),
              sliver: SliverList.builder(
                itemCount: saved.length,
                itemBuilder: (context, idx) {
                  final (index, p) = saved[idx];
                  final source = switch (p.type) {
                    'http' => '远程',
                    'file' => '本地文件',
                    'inline' => '内联',
                    _ => p.type,
                  };
                  final how = switch (p.behavior) {
                    'domain' => '域名',
                    'ipcidr' => 'IP 网段',
                    'classical' => '混合规则',
                    _ => p.behavior,
                  };
                  final detail = [
                    source,
                    how,
                    p.format.toUpperCase(),
                    if (p.type == 'inline') '${p.payload.length} 条',
                  ].join('  ·  ');
                  return listRow(
                    heading(p.name, detail, Icons.rule_folder_outlined),
                    [
                      IconButton(
                        tooltip: '编辑 ${p.name}',
                        onPressed: canEdit ? () => widget.edit(index) : null,
                        icon: const Icon(Icons.edit_outlined, size: 18),
                      ),
                      IconButton(
                        tooltip: '删除 ${p.name}',
                        onPressed: canEdit ? () => widget.delete(p.name) : null,
                        icon: Icon(
                          Icons.delete_outline,
                          size: 19,
                          color: c.inkMuted,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          if (widget.running && live.isNotEmpty) ...[
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: pad),
              sliver: SliverToBoxAdapter(child: label('服务已加载  ${live.length}')),
            ),
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: pad),
              sliver: SliverList.builder(
                itemCount: live.length,
                itemBuilder: (context, i) {
                  final p = live[i];
                  final failed =
                      p.lastError.isNotEmpty ||
                      widget.live.providerErrorsById.containsKey(p.providerId);
                  return listRow(
                    heading(
                      p.name,
                      '${p.vehicleType}  ·  ${p.count} 条规则',
                      Icons.layers_outlined,
                      warning: p.isShadowedByCoreNameCollision
                          ? '同名冲突，无法操作'
                          : failed
                          ? '更新失败，请重试'
                          : p.hasNameCollision
                          ? '与代理来源同名，仅更新规则集'
                          : null,
                    ),
                    [
                      TextButton(
                        onPressed: busy || locked(p) ? null : () => update([p]),
                        style: button,
                        child: Text(
                          p.isUpdating
                              ? '更新中…'
                              : failed
                              ? '重试'
                              : '更新',
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
          if (saved.isEmpty &&
              (!widget.running || live.isEmpty) &&
              !widget.failed &&
              !widget.loading &&
              !isFailed)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.rule_folder_outlined,
                        size: 34,
                        color: c.inkMuted,
                      ),
                      const SizedBox(height: 14),
                      Text(
                        isLoading
                            ? '正在读取规则集…'
                            : q.isNotEmpty
                            ? '没有匹配的规则集'
                            : current == null
                            ? '请先选择订阅或配置'
                            : '当前配置没有规则集',
                        style: Theme.of(context).textTheme.titleLarge,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      if (q.isNotEmpty)
                        TextButton(
                          onPressed: () => setState(search.clear),
                          child: const Text('清空搜索'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
      ),
    );
  }
}
