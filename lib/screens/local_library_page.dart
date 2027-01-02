import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../core/local_file_picker.dart';
import '../core/log_redactor.dart';
import '../emoji/emoji.dart';
import '../task13/bridge.dart';
import '../task13/records.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/home_controls.dart';
import '../widgets/library_labels.dart';
import '../widgets/preference_rows.dart';

enum _Action { apply, remove, save }

class LocalLibraryPage extends StatelessWidget {
  const LocalLibraryPage({
    super.key,
    required this.hub,
    required this.vault,
    required this.english,
    required this.back,
    required this.lock,
    required this.saveNew,
  });
  final SettingsHub hub;
  final Vault vault;
  final bool english;
  final VoidCallback back, lock;
  final Future<void> Function(File, List<int>) saveNew;
  String t(String zh, String en) => english ? en : zh;
  String category(Kind kind) => english
      ? const [
          'Subscriptions',
          'Local YAML',
          'Rules and sets',
          'YAML overrides',
          'Favorites',
          'Group preferences',
          'General settings',
          'Resources',
        ][kind.index]
      : kind.title;

  Future<void> open(BuildContext context, RecordItem item) async {
    final result = await showMeridianModal<(_Action, String)>(
      context: context,
      maxWidth: 540,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => _ItemSheet(item: item, english: english),
    );
    if (result == null ||
        !context.mounted ||
        hub.working ||
        !identical(hub.vault, vault)) {
      return;
    }
    await hub.perform(() async {
      if (!identical(vault.items[item.key], item)) {
        return t('资料已更改，请重新核对。', 'This item changed. Review it again.');
      }
      switch (result.$1) {
        case _Action.apply:
          return hub.apply(item);
        case _Action.remove:
          await vault.put(item.kind, item.id, null);
          return t('已从资料库移除。', 'Removed from the library.');
        case _Action.save:
          final data = base64Decode(item.value!['bytes']);
          final path = result.$2;
          if (path.isEmpty && LocalFilePicker.isNativeDialogSupported) {
            final saved = await LocalFilePicker.saveFileBytes(
              bytes: data,
              suggestedName: item.value!['name'],
              title: t('另存资源文件', 'Save resource'),
              defaultExt: '',
              filters: [
                (
                  label: t('所有文件 (*.*)', 'All files (*.*)'),
                  pattern: '*.*',
                ),
              ],
            );
            if (saved == null) return t('已取消保存。', 'Save cancelled.');
          } else {
            if (path.isEmpty) return t('请填写另存路径。', 'Enter a destination.');
            await saveNew(File(path), data);
          }
          return t('已保存资源。', 'Resource saved.');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final labels = LibraryLabels(english);
    final groups = <Kind, List<RecordItem>>{};
    int total = 0, shared = 0;
    for (final item in vault.items.values) {
      if (item.deleted) continue;
      (groups[item.kind] ??= []).add(item);
      total++;
      if (item.shareable) shared++;
    }
    final muted = TextStyle(fontSize: 13, color: c.inkMuted, height: 1.5);
    final uniform = <Kind, String>{
      for (final entry in groups.entries)
        if (entry.value.length > 1 &&
            entry.value.every(
              (item) => item.shareable == entry.value.first.shareable,
            ))
          entry.key: entry.value.first.shareable
              ? t('可同步', 'Shareable')
              : t('仅本机', 'Local only'),
    };
    Widget row(RecordItem item) {
      final scope = item.shareable
          ? t('可同步', 'Shareable')
          : t('仅本机', 'Local only');
      final detail = switch (item.kind) {
        Kind.setting => labels.display(item),
        Kind.selection => LogRedactor.sanitizeError(item.value!['node']),
        _ => '',
      };
      return InkWell(
        key: ValueKey('library-${item.key}'),
        borderRadius: BorderRadius.circular(6),
        onTap: hub.working ? null : () => open(context, item),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      EmojiText(
                        labels.label(item),
                        style: TextStyle(fontSize: 15, color: c.ink),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (item.kind == Kind.selection)
                        EmojiText(
                          detail,
                          style: muted,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (item.kind == Kind.setting ||
                    !uniform.containsKey(item.kind))
                  Expanded(
                    child: Text(
                      uniform.containsKey(item.kind)
                          ? detail
                          : item.kind == Kind.setting
                          ? '$detail  ·  $scope'
                          : scope,
                      style: muted,
                      textAlign: TextAlign.end,
                    ),
                  ),
                const SizedBox(width: 10),
                Icon(Icons.chevron_right, size: 18, color: c.inkMuted),
              ],
            ),
          ),
        ),
      );
    }

    final entries = <Object>[];
    Kind? firstKind;
    for (final kind in Kind.values) {
      final list = groups[kind];
      if (list == null) continue;
      firstKind ??= kind;
      entries.add(kind);
      entries.addAll(list);
    }
    final wide = MediaQuery.sizeOf(context).width >= 760;
    void leave() {
      if (!hub.working) back();
    }

    return PopScope(
      canPop: !Platform.isAndroid,
      onPopInvokedWithResult: (popped, result) {
        if (!popped) leave();
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): leave},
        child: Focus(
          autofocus: true,
          child: CustomScrollView(
            key: const PageStorageKey('preference-8'),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  wide ? 32 : 16,
                  wide ? 20 : 8,
                  wide ? 32 : 16,
                  0,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          HomeAction(
                            english ? 'Back' : '返回',
                            Icons.arrow_back,
                            hub.working ? null : back,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              t('本机资料库', 'Local library'),
                              style: TextStyle(
                                fontSize: wide ? 20 : 18,
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                              ),
                            ),
                          ),
                          if (hub.vault != null)
                            HomeAction(
                              english ? 'Lock' : '锁定',
                              Icons.lock_outline,
                              hub.working ? null : lock,
                            ),
                        ],
                      ),
                      if (hub.status.isNotEmpty)
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            hub.status,
                            style: TextStyle(fontSize: 13, color: c.inkMuted),
                          ),
                        ),
                      if (hub.working) const LinearProgressIndicator(minHeight: 2),
                      Padding(
                        padding: const EdgeInsets.only(top: 14, bottom: 4),
                        child: Text(
                          total == 0
                              ? t(
                                  '资料库中暂无内容。请先在「备份与恢复」中收集本机数据。',
                                  'Collect local data in Backup & restore to fill this library.',
                                )
                              : t(
                                  '共 $total 项，$shared 项可同步。移除后会保留删除记录。',
                                  '$total items, $shared shareable. Deletion records are retained.',
                                ),
                          style: muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  wide ? 32 : 16,
                  0,
                  wide ? 32 : 16,
                  24,
                ),
                sliver: SliverList.builder(
                  itemCount: entries.length,
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    if (entry is Kind) {
                      return PreferenceSection(
                        [
                          category(entry),
                          if (uniform[entry] != null) uniform[entry]!,
                        ].join('  ·  '),
                        first: entry == firstKind,
                        help: entry == Kind.selection
                            ? t(
                                '仅供手动参考，不会切换节点。',
                                'For reference only. Your current node stays unchanged.',
                              )
                            : '',
                      );
                    }
                    return row(entry as RecordItem);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ItemSheet extends StatefulWidget {
  const _ItemSheet({required this.item, required this.english});
  final RecordItem item;
  final bool english;
  @override
  State<_ItemSheet> createState() => _ItemSheetState();
}

class _ItemSheetState extends State<_ItemSheet> with WidgetsBindingObserver {
  final path = TextEditingController();
  bool revealed = false, removing = false;
  String t(String zh, String en) => widget.english ? en : zh;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    path.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted && state != AppLifecycleState.resumed && revealed) {
      setState(() => revealed = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item,
        labels = LibraryLabels(widget.english),
        c = MeridianColors.of(context);
    final resource = item.kind == Kind.resource;
    final sensitive = item.value!.containsKey('yaml');
    final explanation = switch (item.kind) {
      Kind.selection => t(
        '请手动选择节点，资料库不会替你切换。',
        'Select this node manually. It will not switch automatically.',
      ),
      Kind.favorite => t('将此节点加入本机收藏。', 'Add this node to local favorites.'),
      Kind.setting => t(
        '确认后会更新本机的对应偏好。',
        'Apply this preference to this device.',
      ),
      Kind.subscription || Kind.yaml => t(
        '将另存为配置副本，不会启动代理。',
        'Save a profile copy without starting the proxy.',
      ),
      Kind.override ||
      Kind.rules => t('将另存为停用的覆写。', 'Save as a disabled override.'),
      Kind.resource => t(
        '仅用于本机备份。手动填写完整路径时不会覆盖已有文件。',
        'Local backup only. A manual destination must be a new file.',
      ),
    };
    void done(_Action action) =>
        Navigator.pop(context, (action, path.text.trim()));
    final title = labels.label(item);
    final muted = TextStyle(fontSize: 13, height: 1.55, color: c.inkMuted);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EmojiText(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 14),
          if (!removing) ...[
            if (item.kind == Kind.setting || item.kind == Kind.selection) ...[
              Text(
                item.kind == Kind.setting
                    ? labels.display(item)
                    : LogRedactor.sanitizeError(item.value!['node']),
                style: TextStyle(fontSize: 16, color: c.ink),
              ),
              const SizedBox(height: 8),
            ],
            Text(explanation, style: muted),
            if (resource) ...[
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('library-save-path'),
                controller: path,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: t('另存完整路径', 'Full destination path'),
                  helperText: LocalFilePicker.isNativeDialogSupported
                      ? t(
                          '留空时使用系统文件选择器。',
                          'Leave blank to use the system picker.',
                        )
                      : null,
                  helperMaxLines: 2,
                  filled: true,
                  fillColor: c.surfaceSubtle,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(7),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ],
            if (sensitive) ...[
              const SizedBox(height: 10),
              Text(
                t(
                  '原文可能包含订阅凭据。请核对来源并确保无人旁观。',
                  'The original may contain credentials. Check the source and your surroundings.',
                ),
                style: muted,
              ),
              if (revealed) ...[
                const SizedBox(height: 12),
                if (item.value!['url'] != null)
                  SelectableText(
                    item.value!['url'],
                    style: monoStyle(context, size: 13),
                  ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: SingleChildScrollView(
                    primary: false,
                    child: SelectableText(
                      item.value!['yaml'],
                      style: monoStyle(context, size: 13),
                    ),
                  ),
                ),
              ],
            ],
          ],
          MeridianReveal(
            open: removing,
            builder: () => Align(
              alignment: Alignment.centerLeft,
              child: Text(
                item.shareable
                    ? t(
                        '从资料库移除这项资料？本机原文件不受影响。同步后，其他设备需要确认删除。',
                        'Remove this item? Original files stay intact. Other devices must confirm removal after sync.',
                      )
                    : t(
                        '从资料库移除这项资料？本机原文件不受影响。',
                        'Remove this item? Original files stay intact.',
                      ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.end,
            children: [
              if (!removing)
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: c.danger),
                  onPressed: () => setState(() {
                    removing = true;
                    revealed = false;
                  }),
                  child: Text(t('移除', 'Remove')),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(t('取消', 'Cancel')),
              ),
              if (removing)
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: c.danger),
                  onPressed: () => done(_Action.remove),
                  child: Text(t('确认移除', 'Confirm removal')),
                )
              else if (resource)
                FilledButton(
                  onPressed: () => done(_Action.save),
                  child: Text(t('另存资源', 'Save resource')),
                )
              else if (sensitive && !revealed)
                FilledButton(
                  onPressed: () => setState(() => revealed = true),
                  child: Text(t('查看原文', 'View original')),
                )
              else if (item.kind != Kind.selection)
                FilledButton(
                  onPressed: () => done(_Action.apply),
                  child: Text(t('应用到本机', 'Apply locally')),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
