import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/log_redactor.dart';
import '../core/profile_manager.dart';
import '../core/script_sandbox.dart';
import '../core/substore_engine.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/context_help.dart';
import '../widgets/home_controls.dart';
import '../widgets/qr_code_widget.dart';
import 'subscriptions_list.dart' show profileDisplayName;

part 'substore_forms.dart';

AnimationStyle _motion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
    ? AnimationStyle.noAnimation
    : const AnimationStyle(
        duration: MeridianMotion.layout,
        reverseDuration: MeridianMotion.feedback,
        curve: MeridianMotion.curve,
      );
String _safe(String label) =>
    label.contains('://') || label.contains('\\') || label.startsWith('/')
    ? '已隐藏地址'
    : LogRedactor.sanitizeError(label);

class SubStoreWorkshop extends StatefulWidget {
  const SubStoreWorkshop({
    super.key,
    required this.manager,
    required this.selected,
    required this.onSelect,
    required this.onOpen,
  });
  final ProfileManager manager;
  final String? selected;
  final ValueChanged<String?> onSelect;
  final ValueChanged<int> onOpen;
  @override
  State<SubStoreWorkshop> createState() => _WorkshopState();
}

class _WorkshopState extends State<SubStoreWorkshop>
    with WidgetsBindingObserver {
  ProfileManager get pm => widget.manager;
  late String? id = widget.selected;
  SubStoreRecipe? get recipe =>
      pm.recipes.where((r) => r.id == id).firstOrNull ?? pm.recipes.firstOrNull;
  SubStorePipelineResult? preview;
  SubStoreRecipe? previewRecipe;
  bool busy = false, visible = false;
  final scroll = ScrollController();
  String message = '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    scroll.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && visible && mounted) {
      setState(() => visible = false);
    }
  }

  void select(String? key) {
    id = key;
    widget.onSelect(key);
    preview = null;
    previewRecipe = null;
    visible = false;
    message = '';
  }

  String? persistenceIssue(WorkshopPersistenceEntry entry, String name) {
    if (entry.secretProtection == SecretProtectionStatus.migrationFailed ||
        (entry.migrationAttempted && !entry.migrationSucceeded)) {
      return '$name保护迁移失败，请检查系统安全存储。';
    }
    if (entry.secretProtection == SecretProtectionStatus.unavailable) {
      return '$name暂时无法从系统安全存储读取。';
    }
    if (entry.status == WorkshopPersistenceStatus.failed) {
      final reason = entry.errorCode == 'secure_storage_unavailable'
          ? '系统安全存储不可用'
          : '写入失败';
      return '$name未保存，$reason。${entry.retainedPreviousState ? "已保留上次设置。" : ""}';
    }
    return null;
  }

  Future<void> perform(Future<String> Function() action) async {
    if (busy || !mounted) return;
    setState(() {
      busy = true;
      message = '';
      visible = false;
    });
    final prior = pm.workshopPersistenceState;
    String result;
    try {
      result = await action();
    } catch (_) {
      final latest = pm.workshopPersistenceState;
      result = latest.lastWriteFailed && !identical(prior, latest)
          ? ''
          : '操作未完成，请检查来源和本机存储。';
    }
    if (mounted) {
      setState(() {
        busy = false;
        message = result;
      });
    }
  }

  Future<void> save(SubStoreRecipe next, {String note = ''}) =>
      perform(() async {
        final saved = await pm.saveRecipe(next);
        if (mounted) select(saved.id);
        return note;
      });
  Future<void> form(_Mode mode) async {
    final previous = recipe;
    final value = await showMeridianModal<Object>(
      context: context,
      maxWidth: 500,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => AnimatedPadding(
        duration: MeridianMotion.duration(ctx),
        curve: MeridianMotion.curve,
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: _WorkshopForm(manager: pm, mode: mode),
      ),
    );
    if (!mounted || value == null || busy) return;
    if (value is RemoteSubStoreSettings) {
      await perform(() async {
        await pm.updateRemoteSubStoreSettings(value);
        final entry = pm.workshopPersistenceState.remoteSubStore;
        return entry.hasSecret &&
                entry.secretProtection == SecretProtectionStatus.protected
            ? '令牌已由系统保护，未测试连接。'
            : '远端设置已保存，未测试连接。';
      });
    } else if (value is String) {
      await save(pm.createEmptyRecipe(name: value));
    } else if (previous != null && identical(previous, recipe)) {
      if (value is SubStoreSource) {
        await save(previous.copyWith(sources: [...previous.sources, value]));
      }
      if (value is SubStoreOperatorConfig) {
        final risks = value.type == SubStoreOperatorType.script
            ? ScriptSandbox.scanRisks(value.params['script'])
            : const [];
        await save(
          previous.copyWith(operators: [...previous.operators, value]),
          note: risks.isEmpty ? '' : '脚本含 ${risks.length} 项风险标记，未授予信任。',
        );
      }
    } else {
      setState(() => message = '组合已变化，请重新添加。');
    }
  }

  Future<void> remove(SubStoreRecipe r, {int? source, int? step}) async {
    final deleting = source == null && step == null;
    final yes = await showMeridianModal<bool>(
      context: context,
      maxWidth: 410,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              deleting
                  ? '删除组合？'
                  : source != null
                  ? '移除此来源？'
                  : '移除此处理步骤？',
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Text('此操作会修改“${_safe(r.name)}”，不影响已导入的订阅。'),
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: MeridianColors.of(ctx).danger,
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(deleting ? '确认删除' : '确认移除'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (yes != true || !mounted || !identical(r, recipe)) return;
    if (source != null) {
      await save(r.copyWith(sources: [...r.sources]..removeAt(source)));
    } else if (step != null) {
      await save(r.copyWith(operators: [...r.operators]..removeAt(step)));
    } else {
      await perform(() async {
        await pm.deleteRecipe(r.id);
        if (mounted) select(pm.recipes.firstOrNull?.id);
        return '组合已删除。';
      });
    }
  }

  void run(SubStoreRecipe r) => perform(() async {
    preview = null;
    final result = await pm.runRecipe(r);
    if (!mounted || !identical(r, recipe)) return '组合已变化，请重新预览。';
    preview = result;
    previewRecipe = r;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients || !identical(result, preview)) return;
      final bottom = scroll.position.maxScrollExtent;
      final duration = MeridianMotion.duration(context);
      if (duration == Duration.zero) {
        scroll.jumpTo(bottom);
      } else {
        scroll.animateTo(
          bottom,
          duration: duration,
          curve: MeridianMotion.curve,
        );
      }
    });
    return '';
  });
  void generate(SubStoreRecipe r) => perform(() async {
    final profile = await pm.materializeRecipeAsProfile(r);
    return '已生成订阅“${profileDisplayName(profile)}” · ${profile.proxyCount} 个节点';
  });
  void reorder(SubStoreRecipe r, int i, int offset) {
    final steps = [...r.operators];
    final op = steps.removeAt(i);
    steps.insert(i + offset, op);
    save(r.copyWith(operators: steps));
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context), r = recipe;
    final result = identical(r, previewRecipe) ? preview : null;
    final muted = TextStyle(fontSize: 13, height: 1.5, color: c.inkMuted);
    final body = TextStyle(
      fontSize: 15,
      color: c.ink,
      fontWeight: FontWeight.w500,
    );
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final persistence = pm.workshopPersistenceState;
    final issues = [
      persistenceIssue(persistence.recipes, '组合来源'),
      persistenceIssue(persistence.remoteSubStore, '远端设置'),
    ].whereType<String>();
    final ready = r != null && !busy && r.sources.any((s) => s.enabled);
    void back() {
      if (!busy) widget.onOpen(0);
    }

    Widget header(String text, String action, _Mode mode) => Row(
      children: [
        Expanded(child: Text(text, style: body)),
        TextButton.icon(
          key: ValueKey('workshop-${mode.name}'),
          onPressed: busy ? null : () => form(mode),
          icon: const Icon(Icons.add, size: 17),
          label: Text(action),
        ),
      ],
    );
    Widget entry({
      required String label,
      required String note,
      required String keyId,
      required bool enabled,
      required ValueChanged<bool> toggle,
      required VoidCallback delete,
      VoidCallback? up,
      VoidCallback? down,
    }) => Padding(
      key: ValueKey(keyId),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: HelpLabel(
                label,
                note,
                style: body,
                helpKey: ValueKey('help-$keyId'),
              ),
            ),
          ),
          Semantics(
            label: '${enabled ? "停用" : "启用"} $label',
            child: MeridianSwitchMotion(
              control: Switch(value: enabled, onChanged: busy ? null : toggle),
            ),
          ),
          PopupMenuButton<String>(
            key: ValueKey('actions-$keyId'),
            enabled: !busy,
            tooltip: '更多操作',
            color: c.surface,
            icon: const Icon(Icons.more_horiz, size: 19),
            popUpAnimationStyle: _motion(context),
            onSelected: (key) {
              if (key == 'up') {
                up?.call();
              } else if (key == 'down') {
                down?.call();
              } else {
                delete();
              }
            },
            itemBuilder: (_) => [
              if (up != null)
                const PopupMenuItem(value: 'up', child: Text('上移')),
              if (down != null)
                const PopupMenuItem(value: 'down', child: Text('下移')),
              PopupMenuItem(
                value: 'delete',
                child: Text('移除', style: TextStyle(color: c.danger)),
              ),
            ],
          ),
        ],
      ),
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(7),
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) back();
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): back},
        child: Focus(
          autofocus: true,
          child: ListView(
            key: const PageStorageKey('substore-workshop'),
            controller: scroll,
            padding: EdgeInsets.fromLTRB(
              wide ? 32 : 16,
              wide ? 20 : 8,
              wide ? 32 : 16,
              24,
            ),
            children: [
              Row(
                children: [
                  HomeAction('返回订阅', Icons.arrow_back, busy ? null : back),
                  Expanded(
                    child: Text(
                      'Sub-Store 工坊',
                      style: TextStyle(
                        color: c.ink,
                        fontSize: wide ? 20 : 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  HomeAction(
                    '新建组合',
                    Icons.add,
                    busy ? null : () => form(_Mode.create),
                  ),
                  PopupMenuButton<String>(
                    tooltip: '组合操作',
                    enabled: !busy,
                    color: c.surface,
                    popUpAnimationStyle: _motion(context),
                    onSelected: (value) {
                      switch (value) {
                        case 'remote':
                          form(_Mode.remote);
                        case 'yaml':
                          widget.onOpen(1);
                        case 'visual':
                          widget.onOpen(2);
                        case 'delete':
                          if (r != null) remove(r);
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'remote',
                        child: Text('远端 API 设置'),
                      ),
                      const PopupMenuItem(
                        value: 'yaml',
                        child: Text('YAML 编辑器'),
                      ),
                      const PopupMenuItem(
                        value: 'visual',
                        child: Text('节点与代理组编辑'),
                      ),
                      if (r != null)
                        PopupMenuItem(
                          value: 'delete',
                          child: Text(
                            '删除组合',
                            style: TextStyle(color: c.danger),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              if (busy) const LinearProgressIndicator(minHeight: 2),
              for (final warning in issues)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      warning,
                      style: muted.copyWith(color: c.danger),
                    ),
                  ),
                ),
              if (message.isNotEmpty)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(message, style: muted),
                  ),
                ),
              if (r == null) ...[
                const SizedBox(height: 60),
                Text('将多个来源整理成一份订阅', style: body, textAlign: TextAlign.center),

                const SizedBox(height: 18),
                Center(
                  child: FilledButton(
                    onPressed: busy ? null : () => form(_Mode.create),
                    child: const Text('新建组合'),
                  ),
                ),
              ] else ...[
                const SizedBox(height: 8),
                _Choice<String>(
                  title: '当前组合',
                  value: r.id,
                  values: {
                    for (final recipe in pm.recipes)
                      recipe.id: _safe(recipe.name),
                  },
                  onChanged: busy ? null : (key) => setState(() => select(key)),
                ),
                const Divider(),
                header('订阅来源  ${r.sources.length}', '添加来源', _Mode.source),
                if (r.sources.isEmpty) Text('从已有订阅、文本或本地文件添加节点。', style: muted),
                for (final (i, source) in r.sources.indexed)
                  entry(
                    label: _safe(source.label),
                    note: '${source.kind.label}。关闭后，组合将跳过此来源。',
                    keyId: 'source-${source.id}',
                    enabled: source.enabled,
                    toggle: (v) => save(
                      r.copyWith(
                        sources: [...r.sources]
                          ..[i] = source.copyWith(enabled: v),
                      ),
                    ),
                    delete: () => remove(r, source: i),
                  ),
                const SizedBox(height: 6),
                const Divider(),
                header('处理步骤  ${r.operators.length}', '添加步骤', _Mode.step),
                if (r.operators.isEmpty) Text('按来源合并，不进行额外处理。', style: muted),
                for (final (i, op) in r.operators.indexed)
                  entry(
                    label:
                        '${i + 1}.  ${op.type == SubStoreOperatorType.filterUseless ? '过滤无效节点' : op.type.label}',
                    note:
                        op.type == SubStoreOperatorType.dedup &&
                            op.params.isEmpty
                        ? '按服务器、端口和协议去重，保留第一项'
                        : op.type == SubStoreOperatorType.setProperty
                        ? '批量修改指定字段'
                        : _safe(op.summary),
                    keyId: 'step-${op.id}',
                    enabled: op.enabled,
                    toggle: (v) => save(
                      r.copyWith(
                        operators: [...r.operators]
                          ..[i] = op.copyWith(enabled: v),
                      ),
                    ),
                    up: i > 0 ? () => reorder(r, i, -1) : null,
                    down: i + 1 < r.operators.length
                        ? () => reorder(r, i, 1)
                        : null,
                    delete: () => remove(r, step: i),
                  ),
                const SizedBox(height: 6),
                const Divider(),
                _Choice<SubStoreConflictPolicy>(
                  title: '重名节点',
                  value: r.conflictPolicy,
                  values: {
                    for (final p in SubStoreConflictPolicy.values) p: p.label,
                  },
                  onChanged: busy
                      ? null
                      : (v) => save(r.copyWith(conflictPolicy: v)),
                ),
                _Choice<SubStoreOutputFormat>(
                  title: '预览格式',
                  help: '仅影响本地预览和导出。生成订阅时始终使用完整的 Mihomo YAML。',
                  value: r.outputFormat,
                  values: {
                    for (final f in SubStoreOutputFormat.values) f: f.label,
                  },
                  onChanged: busy
                      ? null
                      : (v) => save(r.copyWith(outputFormat: v)),
                ),

                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  children: [
                    FilledButton(
                      key: const ValueKey('workshop-run'),
                      style: FilledButton.styleFrom(
                        shape: shape,
                        minimumSize: const Size(92, 44),
                      ),
                      onPressed: ready ? () => run(r) : null,
                      child: const Text('运行预览'),
                    ),
                    TextButton(
                      key: const ValueKey('workshop-generate'),
                      style: TextButton.styleFrom(
                        shape: shape,
                        minimumSize: const Size(92, 44),
                      ),
                      onPressed: ready ? () => generate(r) : null,
                      child: const Text('生成订阅'),
                    ),
                  ],
                ),
                if (result != null) ...[
                  const SizedBox(height: 12),
                  const Divider(),
                  Text(
                    '上次预览  ·  ${result.rawInputCount} → ${result.proxies.length} 个节点',
                    style: body,
                  ),
                  for (final trace in result.traces)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        '${_safe(trace.label)}   ${trace.inputCount} → ${trace.outputCount}   ${!trace.enabled
                            ? "已跳过"
                            : trace.error.isNotEmpty
                            ? _safe(trace.error)
                            : _safe(trace.note)}',
                        style: muted.copyWith(
                          color: trace.error.isEmpty ? c.inkMuted : c.danger,
                        ),
                      ),
                    ),
                  for (final warning in result.warnings)
                    Text(_safe(warning), style: muted.copyWith(color: c.warn)),
                  Text('输出可能含有节点凭据，请勿向他人展示。', style: muted),
                  Wrap(
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() => visible = !visible),
                        child: Text(visible ? '隐藏原文' : '查看原文'),
                      ),
                      if (visible && result.outputText.isNotEmpty) ...[
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => perform(() async {
                                  await Clipboard.setData(
                                    ClipboardData(text: result.outputText),
                                  );
                                  return '已复制结果。';
                                }),
                          child: const Text('复制结果'),
                        ),
                        if (result.outputFormat == SubStoreOutputFormat.uriList)
                          TextButton(
                            onPressed: () => showQrShareDialog(
                              context,
                              title: 'Sub-Store 输出二维码',
                              data: result.outputText,
                              sensitive: true,
                            ),
                            child: const Text('二维码'),
                          ),
                      ],
                    ],
                  ),
                  if (visible)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 220),
                      child: SingleChildScrollView(
                        primary: false,
                        child: SelectableText(
                          result.outputText,
                          style: monoStyle(context, size: 12),
                        ),
                      ),
                    ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
