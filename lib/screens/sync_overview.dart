import 'package:material_ui/material_ui.dart';

import '../core/log_redactor.dart';
import '../task13/bridge.dart';
import '../task13/records.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/library_labels.dart';
import '../widgets/preference_rows.dart';

class SyncOverview extends StatefulWidget {
  const SyncOverview({
    super.key,
    required this.hub,
    required this.vault,
    required this.english,
    required this.navigate,
    required this.lock,
  });
  final SettingsHub hub;
  final Vault vault;
  final bool english;
  final ValueChanged<int> navigate;
  final VoidCallback lock;
  @override
  State<SyncOverview> createState() => _SyncOverviewState();
}

class _SyncOverviewState extends State<SyncOverview> {
  SettingsHub get hub => widget.hub;
  Vault get vault => widget.vault;
  bool get valid => mounted && identical(hub.vault, vault);
  bool expanded = false;
  String t(String zh, String en) => widget.english ? en : zh;
  Future<void> review(RecordItem remote, RecordItem local) async {
    final result = await showMeridianModal<bool>(
      context: context,
      maxWidth: 530,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) =>
          _Compare(local: local, remote: remote, english: widget.english),
    );
    if (!valid || result == null || hub.working) return;
    await hub.perform(() async {
      if (!valid ||
          !identical(remote, vault.pending[remote.key]) ||
          !identical(local, vault.items[remote.key])) {
        return t('内容已更新，请重新核对。', 'The versions changed. Review them again.');
      }
      await vault.resolve(remote.key, accept: result);
      return t('已处理，请再次同步。', 'Resolved. Sync again to share the change.');
    });
  }

  Future<void> clearHistory() async {
    final yes = await showMeridianModal<bool>(
      context: context,
      maxWidth: 380,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              t('清除同步记录？', 'Clear sync history?'),
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Text(
              t(
                '只清除本机的同步记录，资料库内容不受影响。',
                'Library items will be kept. Only local sync history is removed.',
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t('取消', 'Cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(t('确认清除', 'Clear')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (yes == true && valid && !hub.working) {
      await hub.perform(() async {
        await vault.metadata({'history': []});
        return t('已清除同步记录。', 'Sync history cleared.');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context), busy = hub.working;
    final peers = hub.lan?.peers ?? const {};
    final hosting = hub.lan?.hosting == true;
    final cloud = hub.cloud != null;
    final authorized = peers.isNotEmpty || cloud;
    final target = hub.target;
    final ready =
        target != null && (target == 'dav' ? cloud : peers.containsKey(target));
    final archive = hub.history;
    final pending = vault.pending.values.toList();
    final items = vault.items;
    final total = vault.portable.where((x) => !x.deleted).length;
    final every = hub.timer == null ? 0 : hub.prefs['interval'] as int;
    final muted = TextStyle(fontSize: 13, color: c.inkMuted, height: 1.55);
    Widget link(int page, IconData icon, String title, String note) => InkWell(
      key: ValueKey('sync-link-$page'),
      borderRadius: BorderRadius.circular(6),
      onTap: busy ? null : () => widget.navigate(page),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Icon(icon, size: 20, color: c.inkMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(title, style: TextStyle(fontSize: 15, color: c.ink)),
                  const SizedBox(height: 2),
                  Text(note, style: muted),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Icon(Icons.chevron_right, color: c.inkMuted, size: 18),
            ),
          ],
        ),
      ),
    );
    Widget pendingRow(RecordItem peer) {
      final local = items[peer.key];
      return InkWell(
        key: ValueKey('sync-compare-${peer.key}'),
        borderRadius: BorderRadius.circular(6),
        onTap: busy || local == null ? null : () => review(peer, local),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              Icon(
                peer.deleted ? Icons.delete_outline : Icons.difference_outlined,
                size: 20,
                color: c.warn,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      LibraryLabels(widget.english).label(local ?? peer),
                      style: TextStyle(fontSize: 15, color: c.ink),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      local == null
                          ? t(
                              '本机记录已变化，请重新同步',
                              'Local item changed. Sync again.',
                            )
                          : peer.deleted
                          ? t('另一台设备请求删除', 'Deletion requested')
                          : t('两端内容不同', 'Versions differ'),
                      style: muted,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (local != null)
                Text(
                  t('对比与选择', 'Review'),
                  style: TextStyle(fontSize: 13, color: c.accent),
                ),
              const SizedBox(width: 10),
            ],
          ),
        ),
      );
    }

    String interval(int value) =>
        value == 0 ? t('仅手动', 'Manual') : t('每 $value 分钟', 'Every $value min');
    return PreferenceLayout(
      hub: hub,
      title: t('跨设备同步', 'Device sync'),
      page: 2,
      english: widget.english,
      back: () => widget.navigate(0),
      lock: widget.lock,
      children: [
        if (vault.local['recovered'] == true)
          Text(
            t(
              '已从快照恢复，旧配对已撤销。请重新核对设备。',
              'Restored from a snapshot. Pair your devices again.',
            ),
            style: TextStyle(color: c.warn),
          ),
        PreferenceSection(
          t('同步方式', 'Connections'),
          first: true,
          help: t('在「备份与恢复」收集本机数据。', 'Collect data in Backup & restore.'),
        ),
        link(
          3,
          Icons.qr_code_2,
          t('局域网配对', 'Pair over LAN'),
          hosting
              ? t('正在监听选定网卡', 'Listening on the selected adapter')
              : t(
                  '已配对 ${peers.length} 台设备',
                  'Paired devices · ${peers.length}',
                ),
        ),
        link(
          4,
          Icons.cloud_outlined,
          'WebDAV',
          cloud
              ? t('本次已验证连接', 'Verified for this session')
              : t('使用自己的 HTTPS 存储', 'Connect your own HTTPS storage'),
        ),
        link(
          8,
          Icons.folder_outlined,
          t('本机资料库', 'Local library'),
          t(
            '$total 项可共享 · ${pending.length} 项待确认',
            '$total shareable · ${pending.length} pending',
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 2, 8, 8),
          child: Text(
            t(
              '同步后，订阅和配置需要手动应用。',
              'Apply synced profiles and configurations manually.',
            ),
            style: muted,
          ),
        ),
        if (pending.isNotEmpty) ...[
          PreferenceSection(t('需要确认', 'Needs review')),
          for (final peer in pending) pendingRow(peer),
        ],
        PreferenceSection(t('同步计划', 'Schedule')),
        PreferenceRow(
          hub: hub,
          id: 'autoApplySafe',
          title: t('自动应用偏好与收藏', 'Apply preferences and favorites'),
          icon: Icons.tune,
          english: widget.english,
          enabled: authorized || hub.prefs['autoApplySafe'] == true,
          detail: !authorized
              ? t(
                  '配对设备或验证 WebDAV 后可开启',
                  'Pair a device or verify WebDAV first.',
                )
              : '',
          help: !authorized
              ? ''
              : t(
                  '仅应用允许同步的偏好和收藏，不会接管网络',
                  'Only approved preferences and favorites. Network access is unchanged.',
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 6, 8, 8),
          child: Text(
            ready
                ? t(
                    '本次目标 · ${target == 'dav' ? 'WebDAV' : target.substring(0, target.length.clamp(0, 8))}',
                    'Target · ${target == 'dav' ? 'WebDAV' : target.substring(0, target.length.clamp(0, 8))}',
                  )
                : t(
                    '尚未指定目标。请先在对应页面手动同步一次。',
                    'No target yet. Run a manual sync from the connection page first.',
                  ),
            style: muted,
          ),
        ),
        if (ready) ...[
          PopupMenuButton<int>(
            tooltip: t('同步间隔', 'Sync interval'),
            enabled: !busy,
            popUpAnimationStyle: MediaQuery.disableAnimationsOf(context)
                ? AnimationStyle.noAnimation
                : const AnimationStyle(
                    duration: MeridianMotion.layout,
                    reverseDuration: MeridianMotion.feedback,
                  ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(7),
            ),
            color: c.surface,
            onSelected: (value) {
              if (valid && target == hub.target && !hub.working) {
                hub.schedule(value);
              }
            },
            itemBuilder: (_) => [
              for (final minutes in [0, 5, 15, 60])
                CheckedPopupMenuItem(
                  value: minutes,
                  checked: every == minutes,
                  child: Text(interval(minutes)),
                ),
            ],
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 50),
              child: Row(
                children: [
                  Icon(Icons.schedule, size: 20, color: c.inkMuted),
                  const SizedBox(width: 12),
                  Expanded(child: Text(t('本次解锁期间', 'While unlocked'))),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(interval(every), textAlign: TextAlign.end),
                  ),
                  const SizedBox(width: 8),
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Icon(Icons.unfold_more, size: 17, color: c.inkMuted),
                  ),
                ],
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size(110, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(7),
                ),
              ),
              onPressed: busy ? null : () => hub.perform(hub.synchronize),
              icon: const Icon(Icons.sync, size: 18),
              label: Text(t('立即同步', 'Sync now')),
            ),
          ),
        ],
        PreferenceSection(t('同步记录', 'Sync history')),
        if (archive.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Text(t('暂无同步记录', 'No sync history yet'), style: muted),
          )
        else ...[
          for (final line in archive.take(expanded ? archive.length : 3))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(LogRedactor.sanitizeError(line), style: muted),
            ),
          Wrap(
            spacing: 8,
            children: [
              if (archive.length > 3)
                TextButton(
                  onPressed: () => setState(() => expanded = !expanded),
                  child: Text(
                    expanded ? t('收起', 'Show less') : t('查看全部', 'Show all'),
                  ),
                ),
              TextButton(
                onPressed: busy ? null : clearHistory,
                child: Text(t('清除记录', 'Clear history')),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _Compare extends StatefulWidget {
  const _Compare({
    required this.local,
    required this.remote,
    required this.english,
  });
  final RecordItem local, remote;
  final bool english;
  @override
  State<_Compare> createState() => _CompareState();
}

class _CompareState extends State<_Compare> with WidgetsBindingObserver {
  bool revealed = false;
  String t(String zh, String en) => widget.english ? en : zh;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (revealed && mounted && state != AppLifecycleState.resumed) {
      setState(() => revealed = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    Widget copy(String label, RecordItem item) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: TextStyle(fontWeight: FontWeight.w600, color: c.ink),
          ),
          const SizedBox(height: 6),
          SelectableText(
            LibraryLabels(widget.english).display(item),
            style: monoStyle(context, size: 13, color: c.inkBody),
          ),
        ],
      ),
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.all(22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            t('对比与选择', 'Review changes'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 14),
          if (!revealed)
            Text(
              t(
                '副本可能包含订阅凭据。请确保无人旁观后再查看。',
                'These versions may contain credentials. Check your surroundings before viewing.',
              ),
            )
          else ...[
            copy(t('本机', 'This device'), widget.local),
            const Divider(),
            copy(t('对端', 'Other device'), widget.remote),
            Text(
              t(
                '所选版本将在下一次同步时使用。',
                'Your selection will be used on the next sync.',
              ),
              style: TextStyle(color: c.inkMuted, fontSize: 13),
            ),
          ],
          const SizedBox(height: 18),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 6,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(t('取消', 'Cancel')),
              ),
              if (!revealed)
                FilledButton(
                  onPressed: () => setState(() => revealed = true),
                  child: Text(t('查看副本', 'Show versions')),
                )
              else ...[
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(t('保留本机', 'Keep local')),
                ),
                FilledButton(
                  style: widget.remote.deleted
                      ? FilledButton.styleFrom(backgroundColor: c.danger)
                      : null,
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(
                    widget.remote.deleted
                        ? t('接受删除', 'Accept deletion')
                        : t('采用对端', 'Use remote'),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
