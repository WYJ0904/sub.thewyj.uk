import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/subscription_models.dart';
import '../core/backend_state.dart';
import '../core/ui_terminology.dart';
import '../emoji/emoji.dart';
import '../theme/meridian_theme.dart';

enum ProfileAction {
  activate('选择此配置', Icons.check_circle_outline),
  retryApply('重试应用', Icons.replay),
  update('更新', Icons.refresh),
  edit('编辑信息', Icons.edit_outlined),
  yaml('编辑 YAML', Icons.code),
  apply('预览并应用', Icons.play_arrow_outlined),
  copy('创建副本', Icons.copy_outlined),
  qr('订阅二维码', Icons.qr_code),
  backups('备份与恢复', Icons.history),
  delete('删除订阅', Icons.delete_outline);

  const ProfileAction(this.label, this.icon);
  final String label;
  final IconData icon;
}

String profileDisplayName(SubscriptionProfile profile) {
  final name = profile.name.trim();
  if (name.isEmpty ||
      name.contains('://') ||
      name.contains(r'\') ||
      name.startsWith('/')) {
    return profile.isRemote ? '远程订阅' : '本地配置';
  }
  return name;
}

class SubscriptionsList extends StatefulWidget {
  const SubscriptionsList({
    super.key,
    required this.profiles,
    required this.applyState,
    required this.running,
    required this.updating,
    required this.pending,
    required this.busy,

    required this.onImport,
    required this.onUpdateAll,
    required this.onTool,
    required this.onAction,
    required this.recipeCount,
    this.profilesLoadFailed = false,
    this.onRetryLoadIndex,
    this.simple = false,
  });
  final List<SubscriptionProfile> profiles;
  final BackendProfileApplyState applyState;
  final bool running;
  final String? pending;
  final Set<String> updating;
  final bool busy;
  final VoidCallback onImport, onUpdateAll;
  final VoidCallback? onRetryLoadIndex;
  final ValueChanged<int> onTool;
  final void Function(ProfileAction, SubscriptionProfile) onAction;
  final int recipeCount;
  final bool profilesLoadFailed;
  final bool simple;

  @override
  State<SubscriptionsList> createState() => _SubscriptionsListState();
}

class _SubscriptionsListState extends State<SubscriptionsList> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  final _expanded = <String>{};
  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _clear() => setState(_search.clear);
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final profiles = widget.profiles;
    final apply = widget.applyState;
    final blocked =
        widget.busy ||
        widget.updating.isNotEmpty ||
        apply.status == ProfileApplyStatus.applying;
    final appliedId = widget.running ? apply.appliedProfileId : null;
    final applied = profiles.where((p) => p.id == appliedId).firstOrNull;
    ProfileApplyStatus statusOf(String id) => apply.lastAttemptProfileId == id
        ? apply.status
        : apply.resultsByProfile[id]?.status ?? ProfileApplyStatus.idle;
    final canRefresh = !blocked && profiles.any((p) => p.isRemote);
    final query = _search.text.trim().toLowerCase();
    final current = profiles
        .where((p) => p.id == apply.selectedProfileId)
        .firstOrNull;
    final others = profiles
        .where(
          (p) =>
              p.id != apply.selectedProfileId &&
              profileDisplayName(p).toLowerCase().contains(query),
        )
        .toList();
    final searchEnabled = profiles.length >= 5 || query.isNotEmpty;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final menuMotion = reduced
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: MeridianMotion.layout,
            reverseDuration: MeridianMotion.feedback,
            curve: MeridianMotion.curve,
          );
    final menuShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
    );
    final textStyle = TextButton.styleFrom(
      foregroundColor: c.inkBody,
      minimumSize: const Size(44, 44),
      shape: menuShape,
    );
    final add = FilledButton.icon(
      onPressed: blocked ? null : widget.onImport,
      style: FilledButton.styleFrom(
        minimumSize: const Size(44, 44),
        shape: menuShape,
        padding: const EdgeInsets.symmetric(horizontal: 14),
      ),
      icon: const Icon(Icons.add, size: 18),
      label: Text(UiTerminology.addSubscription(simple: widget.simple)),
    );
    final tools = PopupMenuButton<int>(
      tooltip: '配置工具',
      enabled: !blocked,
      icon: const Icon(Icons.more_horiz, size: 21),
      color: c.surface,
      shape: menuShape,
      popUpAnimationStyle: menuMotion,
      onSelected: widget.onTool,
      itemBuilder: (_) => [
        const PopupMenuItem(value: 1, child: Text('YAML 编辑器')),
        const PopupMenuItem(value: 2, child: Text('节点与代理组编辑')),
        PopupMenuItem(
          value: 3,
          child: Text('Sub-Store 工坊 (${widget.recipeCount})'),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final wide =
            box.maxWidth >= 700 &&
            MediaQuery.textScalerOf(context).scale(14) <= 18;
        final margin = wide ? 32.0 : 16.0;
        Widget row(SubscriptionProfile p, bool active) => _ProfileRow(
          key: ValueKey(p.id),
          profile: p,
          active: active,
          wide: wide,
          simple: widget.simple,
          expanded: active || _expanded.contains(p.id),
          busy: blocked,
          progress: widget.pending == p.id || widget.updating.contains(p.id),
          status: statusOf(p.id),
          applied: p.id == appliedId,
          mismatch: active && widget.running && apply.hasPendingMismatch,
          liveName: applied == null ? null : profileDisplayName(applied),
          running: widget.running,
          toggle: () => setState(() {
            if (!_expanded.add(p.id)) _expanded.remove(p.id);
          }),
          onAction: (action) => widget.onAction(action, p),
          menuMotion: menuMotion,
        );
        return CallbackShortcuts(
          bindings: {
            if (searchEnabled)
              const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                  _focus.requestFocus,
            const SingleActivator(LogicalKeyboardKey.escape): () {
              _clear();
              _focus.unfocus();
            },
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
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '订阅管理',
                                style: TextStyle(
                                  color: c.ink,
                                  fontSize: wide ? 20 : 18,
                                  fontWeight: FontWeight.w600,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (profiles.isNotEmpty) ...[
                              if (wide)
                                TextButton.icon(
                                  onPressed: canRefresh
                                      ? widget.onUpdateAll
                                      : null,
                                  style: textStyle,
                                  icon: const Icon(Icons.sync, size: 18),
                                  label: const Text('更新全部'),
                                )
                              else
                                IconButton(
                                  tooltip: '更新全部',
                                  icon: const Icon(Icons.sync, size: 20),
                                  onPressed: canRefresh
                                      ? widget.onUpdateAll
                                      : null,
                                ),
                              const SizedBox(width: 8),
                              add,
                              const SizedBox(width: 4),
                            ],
                            if (profiles.isEmpty || profiles.length > 3) tools,
                          ],
                        ),
                        if (profiles.isNotEmpty) ...[
                          SizedBox(height: wide ? 32 : 20),
                          if (current != null) ...[
                            Text(
                              appliedId == current.id &&
                                      statusOf(current.id) ==
                                          ProfileApplyStatus.applied
                                  ? '已选中 · 正在使用'
                                  : '已选中',
                              style: TextStyle(fontSize: 13, color: c.inkMuted),
                            ),
                            const SizedBox(height: 4),
                            row(current, true),
                          ],
                          if (profiles.length > (current == null ? 0 : 1)) ...[
                            const SizedBox(height: 20),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    current == null ? '全部配置' : '其他配置',
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: c.inkBody,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (searchEnabled)
                                  Flexible(
                                    flex: wide ? 1 : 2,
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 300,
                                      ),
                                      child: TextField(
                                        focusNode: _focus,
                                        controller: _search,
                                        onChanged: (_) => setState(() {}),
                                        decoration: InputDecoration(
                                          hintText: '搜索配置',
                                          isDense: true,
                                          filled: true,
                                          fillColor: c.surfaceSubtle,
                                          prefixIcon: const Icon(
                                            Icons.search,
                                            size: 18,
                                          ),
                                          suffixIcon: _search.text.isNotEmpty
                                              ? IconButton(
                                                  tooltip: '清空搜索',
                                                  onPressed: _clear,
                                                  icon: const Icon(
                                                    Icons.close,
                                                    size: 16,
                                                  ),
                                                )
                                              : null,
                                          border: OutlineInputBorder(
                                            borderSide: BorderSide.none,
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            if (others.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 24,
                                ),
                                child: Center(
                                  child: Text(
                                    '没有匹配的配置',
                                    style: TextStyle(color: c.inkMuted),
                                  ),
                                ),
                              ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
                if (profiles.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              widget.profilesLoadFailed
                                  ? Icons.warning_amber_rounded
                                  : Icons.layers_outlined,
                              color: widget.profilesLoadFailed
                                  ? c.danger
                                  : c.inkMuted,
                              size: 36,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              widget.profilesLoadFailed
                                  ? '订阅索引读取失败'
                                  : '还没有订阅',
                              style: TextStyle(
                                fontSize: 20,
                                color: c.ink,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              widget.profilesLoadFailed
                                  ? '原始数据已保留并开启写保护，未覆盖为空列表。请核对或从备份恢复 profiles.json。'
                                  : widget.simple
                                  ? '粘贴订阅链接即可自动解析并加载节点，无需手动配置参数。'
                                  : '使用订阅链接、配置文件、文本或二维码添加线路。',
                              style: TextStyle(color: c.inkMuted),
                              textAlign: TextAlign.center,
                            ),
                            if (!widget.profilesLoadFailed) ...[
                              const SizedBox(height: 24),
                              add,
                            ] else if (widget.onRetryLoadIndex != null) ...[
                              const SizedBox(height: 20),
                              FilledButton.icon(
                                key: const ValueKey('retry-load-profiles-index'),
                                onPressed: blocked
                                    ? null
                                    : widget.onRetryLoadIndex,
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, 44),
                                  shape: menuShape,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                  ),
                                ),
                                icon: const Icon(Icons.refresh, size: 18),
                                label: const Text('重新读取索引'),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(margin, 4, margin, 12),
                    sliver: SliverList.builder(
                      itemCount: others.length,
                      itemBuilder: (context, i) => row(others[i], false),
                    ),
                  ),
                if (profiles.isNotEmpty && profiles.length <= 3)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      margin,
                      wide ? 20 : 8,
                      margin,
                      32,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '配置工具',
                            style: TextStyle(fontSize: 13, color: c.inkMuted),
                          ),
                          const SizedBox(height: 8),
                          for (final (tab, icon, title, detail) in [
                            (1, Icons.code, 'YAML 编辑器', '查看、校验和编辑当前配置'),
                            (2, Icons.hub_outlined, '节点与代理组编辑', '管理配置中的线路和分组'),
                            (
                              3,
                              Icons.layers_outlined,
                              'Sub-Store 工坊',
                              '合并和筛选多个订阅来源',
                            ),
                          ])
                            InkWell(
                              onTap: blocked ? null : () => widget.onTool(tab),
                              borderRadius: BorderRadius.circular(6),
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: wide ? 8 : 0,
                                  vertical: 12,
                                ),
                                child: Row(
                                  children: [
                                    Icon(icon, size: 20, color: c.inkMuted),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            title,
                                            style: TextStyle(
                                              fontSize: 15,
                                              color: blocked
                                                  ? c.inkMuted
                                                  : c.ink,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            detail,
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              color: c.inkMuted,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (tab == 3 && widget.recipeCount > 0)
                                      Text(
                                        '${widget.recipeCount}',
                                        style: TextStyle(color: c.inkMuted),
                                      ),
                                    const SizedBox(width: 8),
                                    Icon(
                                      Icons.chevron_right,
                                      size: 18,
                                      color: c.inkMuted,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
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

class _ProfileRow extends StatelessWidget {
  const _ProfileRow({
    super.key,
    required this.profile,
    required this.wide,
    required this.active,
    this.simple = false,
    required this.expanded,
    required this.busy,
    required this.progress,
    required this.status,
    required this.applied,
    required this.mismatch,
    required this.liveName,
    required this.running,
    required this.onAction,
    required this.toggle,
    required this.menuMotion,
  });
  final SubscriptionProfile profile;
  final bool wide, active, simple, expanded, busy, progress, applied, mismatch, running;
  final String? liveName;
  final ProfileApplyStatus status;
  final ValueChanged<ProfileAction> onAction;
  final VoidCallback toggle;
  final AnimationStyle menuMotion;
  String lastUpdated() {
    final time = profile.updatedAt?.toLocal();
    if (time == null) return '未知';
    String pair(int n) => n.toString().padLeft(2, '0');
    return '${time.year}/${pair(time.month)}/${pair(time.day)}  ${pair(time.hour)}:${pair(time.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final p = profile, ui = p.userinfo;
    final failed = status == ProfileApplyStatus.failed;
    final applying = running && status == ProfileApplyStatus.applying;
    final live = liveName == null ? '原配置' : '「$liveName」';
    final String? message = switch ((failed, applying, active, applied)) {
      (true, _, _, true) => '本次应用失败，仍在使用此订阅的上一版。',
      (true, _, true, false) when mismatch => '应用失败，仍在使用$live。',
      (true, _, _, _) => '上次应用失败，此配置尚未生效。',
      (_, true, _, _) => mismatch ? '正在应用，当前仍使用$live。' : '正在应用配置…',
      (_, _, false, true) => '正在使用',
      (_, _, true, false) when mismatch => '尚未生效，正在使用$live。',
      (_, _, true, false) => running ? '尚未应用到服务' : '服务未启动，配置尚未生效',
      (_, _, true, true) when status != ProfileApplyStatus.applied => '正在使用',
      _ => null,
    };
    final canUpdate =
        p.isRemote || p.sourceType == SubscriptionSourceType.localFile;
    final name = profileDisplayName(p);
    final muted = TextStyle(
      fontSize: 13,
      height: 1.55,
      color: c.inkMuted,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final actions = <ProfileAction>[
      if (!active) ProfileAction.activate,
      ProfileAction.edit,
      ProfileAction.yaml,
      ProfileAction.apply,
      ProfileAction.copy,
      if (p.isRemote && p.url.isNotEmpty) ProfileAction.qr,
      ProfileAction.backups,
      ProfileAction.delete,
    ];
    final menu = PopupMenuButton<ProfileAction>(
      tooltip: '更多操作 · $name',
      enabled: !busy,
      icon: const Icon(Icons.more_horiz, size: 20),
      color: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      popUpAnimationStyle: menuMotion,
      onSelected: onAction,
      itemBuilder: (_) => [
        for (final action in actions) ...[
          if (action == ProfileAction.delete) const PopupMenuDivider(),
          PopupMenuItem(
            value: action,
            child: Row(
              children: [
                Icon(
                  action.icon,
                  size: 18,
                  color: action == ProfileAction.delete ? c.danger : c.inkMuted,
                ),
                const SizedBox(width: 12),
                Text(
                  action.label,
                  style: TextStyle(
                    color: action == ProfileAction.delete ? c.danger : c.ink,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
    final meta =
        '${p.proxyCount} 个节点  ·  ${p.groupCount} 个代理组  ·  ${p.ruleCount} 条规则';
    final ratio = ui.usageRatio;
    Widget metric(String caption, String value, {Color? color}) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(caption, style: muted),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: TextStyle(
              fontSize: wide && active ? 22 : 16,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: color ?? c.ink,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
    final figures = [
      metric('剩余流量', ui.remainingDisplay),
      metric('已用', ui.usedDisplay),
      metric('总量', ui.totalDisplay),
      metric(
        '到期日期',
        ui.expireDisplayWithStatus,
        color: ui.isExpired == true ? c.danger : null,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(vertical: active ? 12 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      selected: active,
                      button: !active,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: busy || active
                            ? null
                            : () => onAction(ProfileAction.activate),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: Row(
                            children: [
                              Icon(
                                active
                                    ? Icons.check_circle
                                    : Icons.radio_button_unchecked,
                                size: 20,
                                color: active ? c.accent : c.inkMuted,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Tooltip(
                                      message: name,
                                      child: EmojiText(
                                        name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: active ? 21 : 16,
                                          fontWeight: FontWeight.w600,
                                          color: c.ink,
                                        ),
                                      ),
                                    ),
                                    if (wide) ...[
                                      const SizedBox(height: 4),
                                      Text(
                                        meta,
                                        style: muted,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (progress)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: MediaQuery.disableAnimationsOf(context)
                          ? const Icon(Icons.hourglass_top, size: 18)
                          : const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                    )
                  else if (canUpdate)
                    IconButton(
                      tooltip: p.lastUpdateSucceeded
                          ? '更新 · $name'
                          : '重试 · $name',
                      onPressed: busy
                          ? null
                          : () => onAction(ProfileAction.update),
                      icon: Icon(
                        Icons.refresh,
                        size: 20,
                        color: p.lastUpdateSucceeded ? c.inkBody : c.danger,
                      ),
                    ),
                  if (wide)
                    IconButton(
                      tooltip: '编辑信息 · $name',
                      onPressed: busy
                          ? null
                          : () => onAction(ProfileAction.edit),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                    ),
                  if (!active)
                    IconButton(
                      tooltip: expanded ? '收起用量' : '展开用量',
                      onPressed: toggle,
                      icon: AnimatedRotation(
                        turns: expanded ? 0.5 : 0,
                        duration: MeridianMotion.duration(context),
                        curve: MeridianMotion.curve,
                        child: const Icon(Icons.expand_more, size: 19),
                      ),
                    ),
                  menu,
                ],
              ),
              if (!wide) ...[
                const SizedBox(height: 4),
                Text(meta, style: muted),
              ],
              if (!p.lastUpdateSucceeded) ...[
                const SizedBox(height: 6),
                Text(
                  '上次更新失败，请检查来源后重试。',
                  style: muted.copyWith(color: c.danger),
                ),
              ],
              if (message != null) ...[
                const SizedBox(height: 6),
                Padding(
                  padding: EdgeInsets.only(left: wide ? 32 : 0),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          message,
                          style: muted.copyWith(
                            color: failed
                                ? c.danger
                                : applied && !applying
                                ? c.accent
                                : c.inkMuted,
                          ),
                        ),
                      ),
                      if (failed || mismatch && !applying)
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => onAction(ProfileAction.retryApply),
                          child: Text(
                            !active
                                ? '选择并重试'
                                : !running
                                ? '启动并重试'
                                : '重试应用',
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (!active && !expanded)
                Padding(
                  padding: EdgeInsets.only(top: 8, left: wide ? 32 : 0),
                  child: Text(
                    '剩余 ${ui.remainingDisplay}  ·  到期 ${ui.expireDisplayWithStatus}',
                    style: muted.copyWith(
                      color: ui.isExpired == true ? c.danger : c.inkMuted,
                    ),
                  ),
                ),
              MeridianReveal(
                open: expanded,
                builder: () => Padding(
                  padding: EdgeInsets.fromLTRB(
                    wide ? 32 : 0,
                    wide ? 24 : 16,
                    0,
                    8,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (wide)
                        Row(
                          children: [
                            for (final fig in figures)
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 12),
                                  child: fig,
                                ),
                              ),
                          ],
                        )
                      else ...[
                        for (int i = 0; i < 4; i += 2) ...[
                          if (i > 0) const SizedBox(height: 14),
                          Row(
                            children: [
                              Expanded(child: figures[i]),
                              const SizedBox(width: 16),
                              Expanded(child: figures[i + 1]),
                            ],
                          ),
                        ],
                      ],
                      if (ratio != null) ...[
                        const SizedBox(height: 14),
                        LinearProgressIndicator(
                          value: ratio,
                          minHeight: 4,
                          color: ratio > .9 ? c.danger : c.accent,
                          backgroundColor: c.surfaceRaised,
                          semanticsLabel: '流量使用比例',
                        ),
                      ],
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 20,
                        runSpacing: 6,
                        children: [
                          Text(
                            UiTerminology.profileSourceLabel(
                              isRemote: p.isRemote,
                              simple: simple,
                            ),
                            style: muted,
                          ),
                          Text(
                            '${p.isRemote ? '上次下载' : '上次更新'}  ${lastUpdated()}',
                            style: muted,
                          ),
                          if (p.autoUpdate)
                            Text(
                              '每 ${p.updateIntervalMinutes} 分钟更新',
                              style: muted,
                            ),
                          if (p.unknownTopLevelKeys.isNotEmpty)
                            Text(
                              '保留 ${p.unknownTopLevelKeys.length} 个扩展字段',
                              style: muted,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (!expanded)
                Padding(
                  padding: EdgeInsets.only(left: wide ? 32 : 0, top: 4),
                  child: Text(
                    '${UiTerminology.profileSourceLabel(isRemote: p.isRemote, simple: simple)}  ·  上次更新  ${lastUpdated()}',
                    style: muted,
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
