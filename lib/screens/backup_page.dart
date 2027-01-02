import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../widgets/context_help.dart';
import '../core/local_file_picker.dart';
import '../core/log_redactor.dart';
import '../task13/bridge.dart';
import '../task13/records.dart';
import '../task13/storage.dart' show bounded;
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/home_controls.dart';
import '../widgets/preference_rows.dart';

class BackupPage extends StatefulWidget {
  const BackupPage({
    super.key,
    required this.hub,
    required this.vault,
    required this.selected,
    required this.back,
    required this.lock,
    required this.library,
    required this.saveNew,
    required this.english,
  });
  final SettingsHub hub;
  final Vault vault;
  final Set<Kind> selected;
  final VoidCallback back, lock, library;
  final Future<void> Function(File, List<int>) saveNew;
  final bool english;
  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> with WidgetsBindingObserver {
  final file = TextEditingController(),
      password = TextEditingController(),
      resource = TextEditingController();
  bool expanded = false;
  bool showPassword = false;
  List<RecordItem> preview = const [];
  final chosen = <String>{};
  bool snapshot = false;
  bool hasSnapshot = false;
  SettingsHub get hub => widget.hub;
  Vault get vault => widget.vault;
  Set<Kind> get selected => widget.selected;
  bool get valid => mounted && identical(hub.vault, vault);
  String t(String zh, String en) => widget.english ? en : zh;
  String name(Kind kind) => widget.english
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
  void clearPreview() {
    preview = const [];
    chosen.clear();
    snapshot = false;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    checkSnapshot();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) {
      password.clear();
      if (showPassword) setState(() => showPassword = false);
    }
  }

  Future<void> checkSnapshot() async {
    final available = await vault.snapshot.exists();
    if (valid && available != hasSnapshot) {
      setState(() => hasSnapshot = available);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    file.dispose();
    password.dispose();
    resource.dispose();
    super.dispose();
  }

  Future<bool> confirm(String title, String detail, String ok) async {
    return await showMeridianModal<bool>(
          context: context,
          maxWidth: 430,
          reducedMotion: MediaQuery.disableAnimationsOf(context),
          builder: (ctx) => SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 10),
                Text(detail),
                const SizedBox(height: 20),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(t('取消', 'Cancel')),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(ok),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ) ??
        false;
  }

  void run(Future<String> Function() action) {
    if (!valid || hub.working) return;
    FocusScope.of(context).unfocus();
    hub.perform(() async {
      final status = await action();
      if (valid) await checkSnapshot();
      return status;
    });
  }

  Future<String> pick(bool asset) async {
    final target = await LocalFilePicker.pickFile(
      title: asset
          ? t('选择自定义资源', 'Choose a resource')
          : t('选择加密备份', 'Choose a backup'),
      filters: [
        if (asset)
          (
            label: t('资源文件', 'Resource files'),
            pattern: '*.txt;*.mrs;*.dat;*.png;*.yaml',
          )
        else
          (label: 'Meridian (*.wyj)', pattern: '*.wyj'),
        (label: t('所有文件', 'All files'), pattern: '*.*'),
      ],
    );
    if (target == null || !valid) return '';
    if (asset) {
      resource.text = target;
    } else {
      file.text = target;
      setState(clearPreview);
    }
    return '';
  }

  Future<String> exportBackup() async {
    final path = file.text.trim();
    final kinds = Set<Kind>.of(selected);
    if (password.text.runes.length < 12) {
      return t(
        '请填写至少 12 个字符的文件口令。',
        'Use a file passphrase of at least 12 characters.',
      );
    }
    if (path.isEmpty && !LocalFilePicker.isNativeDialogSupported) {
      return t('请填写导出路径。', 'Enter an output path.');
    }
    if (!await confirm(
          t('导出加密备份？', 'Export encrypted backup?'),
          t(
            '仅导出资料库内已勾选的内容。文件可能包含订阅凭据，请与口令分开保管。',
            'Only checked categories in the library are exported. The file may contain credentials. Keep its passphrase separate.',
          ),
          t('确认导出', 'Export'),
        ) ||
        !valid) {
      return '';
    }
    var succeeded = false;
    try {
      final bytes = await vault.backup(kinds, password.text);
      if (!valid) return '';
      if (path.isEmpty) {
        final saved = await LocalFilePicker.saveFileBytes(
          bytes: bytes,
          suggestedName: 'Meridian-backup.wyj',
          title: t('保存加密备份', 'Save encrypted backup'),
        );
        if (saved == null) return t('已取消保存。', 'Save cancelled.');
      } else {
        if (await File(path).exists()) {
          return t('文件已存在，请使用新文件名。', 'File exists. Choose another name.');
        }
        await widget.saveNew(File(path), bytes);
      }
      succeeded = true;
      return t('已导出加密备份。', 'Encrypted backup exported.');
    } finally {
      if (succeeded && mounted) password.clear();
    }
  }

  Future<String> loadPreview(bool fromSnapshot) async {
    final path = file.text.trim();
    setState(clearPreview);
    if (!fromSnapshot && (path.isEmpty || password.text.isEmpty)) {
      return t('请选择文件并填写文件口令。', 'Choose a file and enter its passphrase.');
    }
    var succeeded = false;
    try {
      final items = fromSnapshot
          ? await vault.previewSnapshot()
          : await Vault.preview(
              await bounded(File(path).openRead()),
              password.text,
            );
      if (!valid) return '';
      setState(() {
        preview = items.where((item) => !item.deleted).toList();
        snapshot = fromSnapshot;
      });
      succeeded = true;
      return t(
        '已校验 ${preview.length} 项，尚未恢复。',
        'Checked ${preview.length} items. Nothing restored yet.',
      );
    } catch (_) {
      return fromSnapshot
          ? t('无法读取上次快照。', 'Cannot read the previous snapshot.')
          : t(
              '无法打开备份，请检查文件和口令。',
              'Cannot open the backup. Check the file and passphrase.',
            );
    } finally {
      if (succeeded && mounted) password.clear();
    }
  }

  Future<String> restore() async {
    final items = preview.where((x) => chosen.contains(x.key)).toList();
    if (items.isEmpty) return '';
    if (!await confirm(
          t(
            '恢复 ${items.length} 项到资料库？',
            'Restore ${items.length} items to the library?',
          ),
          t(
            '将先保存快照，再替换同 ID 的资料。恢复后需要在资料库中逐项应用，不会启动代理。',
            'A snapshot is saved before replacing matching entries. Apply restored items separately in the library. The proxy will not start.',
          ),
          t('确认恢复', 'Restore'),
        ) ||
        !valid) {
      return '';
    }
    await vault.restore(items);
    if (valid) setState(clearPreview);
    return t(
      '已恢复 ${items.length} 项到本机资料库。',
      'Restored ${items.length} items to the local library.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context), busy = hub.working;
    final counts = <Kind, int>{};
    for (final item in vault.items.values) {
      if (!item.deleted) {
        counts.update(item.kind, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final available = selected.fold<int>(0, (n, k) => n + (counts[k] ?? 0));
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(7),
    );
    Widget note(String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Text(
        text,
        style: TextStyle(fontSize: 13, color: c.inkMuted, height: 1.55),
      ),
    );
    Widget button(String title, VoidCallback? tap, {bool primary = false}) =>
        primary
        ? FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size(80, 44),
              shape: shape,
            ),
            onPressed: busy ? null : tap,
            child: Text(title),
          )
        : TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(44, 44),
              shape: shape,
            ),
            onPressed: busy ? null : tap,
            child: Text(title),
          );
    Widget input(
      String key,
      String title,
      TextEditingController ctrl, {
      bool secret = false,
      bool asset = false,
    }) => TextField(
      key: ValueKey('backup-$key'),
      controller: ctrl,
      obscureText: secret && !showPassword,
      enabled: !busy,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      onChanged: (_) {
        if (!asset && preview.isNotEmpty && !snapshot) setState(clearPreview);
      },
      style: TextStyle(fontSize: 14, color: c.ink),
      decoration: InputDecoration(
        hintText: title,
        filled: true,
        fillColor: c.surfaceSubtle,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          vertical: 15,
          horizontal: 12,
        ),
        prefixIcon: Icon(
          secret ? Icons.key_outlined : Icons.folder_outlined,
          size: 18,
        ),
        suffixIcon: secret
            ? IconButton(
                tooltip: showPassword
                    ? t('隐藏口令', 'Hide passphrase')
                    : t('显示口令', 'Show passphrase'),
                onPressed: busy
                    ? null
                    : () => setState(() => showPassword = !showPassword),
                icon: Icon(
                  showPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 18,
                ),
              )
            : LocalFilePicker.isNativeDialogSupported
            ? HomeAction(
                t('选择文件', 'Browse'),
                Icons.folder_open_outlined,
                busy ? null : () => run(() => pick(asset)),
              )
            : null,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(7),
          borderSide: BorderSide.none,
        ),
      ),
    );
    Widget checkRow(
      String title,
      bool value,
      ValueChanged<bool> select, {
      int? count,
    }) => InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: busy ? null : () => select(!value),
      child: Row(
        children: [
          Checkbox(
            value: value,
            side: BorderSide(color: c.hairlineStrong),
            onChanged: busy ? null : (v) => select(v == true),
          ),
          Expanded(
            child: Text(
              title,
              style: TextStyle(color: c.inkBody, fontSize: 14),
            ),
          ),
          if (count != null && count > 0)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Text(
                '$count',
                style: TextStyle(fontSize: 12, color: c.inkMuted),
              ),
            ),
        ],
      ),
    );
    final all = selected.length == Kind.values.length;
    final resourceInput = input(
      'resource',
      t('自定义资源文件路径', 'Resource file path'),
      resource,
      asset: true,
    );
    return PreferenceLayout(
      hub: hub,
      back: widget.back,
      lock: widget.lock,
      english: widget.english,
      page: 1,
      title: t('备份与恢复', 'Backup & restore'),
      children: [
        Row(
          children: [
            Expanded(
              child: HelpLabel(
                t('备份范围', 'Backup scope'),
                t(
                  '先收集本机数据，再导出资料库中已勾选的类别。',
                  'Collect local data before exporting checked categories.',
                ),
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 16,
                  color: c.ink,
                ),
              ),
            ),
            button(
              all ? t('取消全选', 'Select none') : t('全选', 'Select all'),
              () => setState(() {
                if (all) {
                  selected.clear();
                } else {
                  selected.addAll(Kind.values);
                }
              }),
            ),
          ],
        ),
        LayoutBuilder(
          builder: (ctx, box) {
            final columns = box.maxWidth >= 830
                ? 4
                : box.maxWidth >= 580
                ? 3
                : box.maxWidth >= 320 && !widget.english
                ? 2
                : 1;
            return Wrap(
              children: [
                for (final kind in Kind.values)
                  SizedBox(
                    width: box.maxWidth / columns,
                    child: checkRow(
                      name(kind),
                      selected.contains(kind),
                      (v) => setState(() {
                        if (v) {
                          selected.add(kind);
                        } else {
                          selected.remove(kind);
                        }
                      }),
                      count: counts[kind],
                    ),
                  ),
              ],
            );
          },
        ),
        note(
          t(
            '订阅和 YAML 可能包含凭据。',
            'Subscriptions and YAML may contain credentials.',
          ),
        ),
        Wrap(
          spacing: 10,
          children: [
            button(
              t('收集本机数据', 'Collect local data'),
              selected.isEmpty
                  ? null
                  : () => run(() => hub.collect(Set<Kind>.of(selected))),
            ),
            button(
              t(
                '查看资料库 (${vault.items.length})',
                'Library (${vault.items.length})',
              ),
              widget.library,
            ),
          ],
        ),
        Semantics(
          button: true,
          expanded: expanded,
          child: InkWell(
            key: const ValueKey('backup-resources'),
            onTap: busy ? null : () => setState(() => expanded = !expanded),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  Icon(Icons.attach_file, size: 19, color: c.inkMuted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t('自定义资源文件', 'Resource files'),
                      style: TextStyle(color: c.inkBody, fontSize: 14),
                    ),
                  ),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0,
                    duration: MeridianMotion.duration(context),
                    curve: MeridianMotion.curve,
                    child: Icon(Icons.expand_more, size: 19, color: c.inkMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
        MeridianReveal(
          open: expanded,
          builder: () => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              resourceInput,
              button(
                t('加入资源', 'Add resource'),
                () => run(() async {
                  if (resource.text.trim().isEmpty) {
                    return t('请先选择文件。', 'Select a file first.');
                  }
                  return hub.resource(File(resource.text.trim()));
                }),
              ),
            ],
          ),
        ),

        PreferenceSection(
          t('加密文件', 'Encrypted file'),
          help: t(
            '路径留空时可选择保存位置。手动路径不会覆盖已有文件。',
            'Choose a destination when exporting or enter an unused path.',
          ),
        ),
        note(
          available == 0
              ? t(
                  '资料库暂无已选数据，请先点击上方「收集本机数据」。',
                  'No collected items yet. Click "Collect local data" above first.',
                )
              : t(
                  '已选 $available 项可导出。',
                  '$available items available for export.',
                ),
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, box) {
            final pathField = input(
              'path',
              t('备份文件路径（.wyj）', 'Backup file path (.wyj)'),
              file,
            );
            final passField = input(
              'passphrase',
              t('文件口令 · 至少 12 个字符', 'File passphrase · 12 characters minimum'),
              password,
              secret: true,
            );
            if (box.maxWidth >= 660) {
              return Row(
                children: [
                  Expanded(flex: 3, child: pathField),
                  const SizedBox(width: 14),
                  Expanded(flex: 2, child: passField),
                ],
              );
            }
            return Column(
              children: [pathField, const SizedBox(height: 10), passField],
            );
          },
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            button(
              t('加密导出', 'Export encrypted'),
              available == 0 ? null : () => run(exportBackup),
              primary: true,
            ),
            button(
              t('预览恢复', 'Preview restore'),
              () => run(() => loadPreview(false)),
            ),
            if (hasSnapshot)
              button(
                t('上次快照', 'Previous snapshot'),
                () => run(() => loadPreview(true)),
              ),
          ],
        ),
        if (busy)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        if (preview.isNotEmpty) ...[
          PreferenceSection(
            snapshot
                ? t('上次快照', 'Previous snapshot')
                : t('恢复预览', 'Restore preview'),
          ),
          note(
            t(
              '请选择恢复到本机资料库的内容。恢复不会自动应用到当前订阅。',
              'Choose items to restore to the library. Restoring does not change the active subscription.',
            ),
          ),
          for (final row in preview)
            checkRow(
              '${name(row.kind)} · ${LogRedactor.sanitizeError(row.value?['name']?.toString() ?? row.id)}',
              chosen.contains(row.key),
              (v) => setState(() {
                if (v) {
                  chosen.add(row.key);
                } else {
                  chosen.remove(row.key);
                }
              }),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              button(
                t(
                  '恢复已选 (${chosen.length})',
                  'Restore selected (${chosen.length})',
                ),
                chosen.isEmpty ? null : () => run(restore),
                primary: true,
              ),
              button(t('取消预览', 'Close preview'), () => setState(clearPreview)),
            ],
          ),
        ],
      ],
    );
  }
}
