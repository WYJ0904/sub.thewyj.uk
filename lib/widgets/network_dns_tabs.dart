import 'dart:io' show InternetAddress;

import 'package:material_ui/material_ui.dart';

import '../core/core_session_controller.dart';
import '../core/mihomo_models.dart' show maskIpAddress;
import '../core/log_redactor.dart';
import 'home_controls.dart';
import '../core/dns_diagnostics.dart';
import '../core/network_dns_models.dart';
import '../theme/meridian_theme.dart';
import 'yaml_editor_view.dart';

part 'dns_diagnostics_tab.dart';

List<String> _splitLines(String raw) => raw
    .split(RegExp(r'[\r\n]+'))
    .map((e) => e.trim())
    .where((e) => e.isNotEmpty)
    .toList();

List<String> _splitCsv(String raw) => raw
    .split(RegExp(r'[,，\s]+'))
    .map((e) => e.trim())
    .where((e) => e.isNotEmpty)
    .toList();

Map<String, List<String>> _parsePolicyLines(String raw) {
  final out = <String, List<String>>{};
  for (final line in _splitLines(raw)) {
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = line.substring(0, eq).trim();
    final rhs = line.substring(eq + 1).trim();
    final vals = rhs
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (key.isNotEmpty && vals.isNotEmpty) {
      out[key] = vals;
    }
  }
  return out;
}

String _formatPolicyLines(Map<String, List<String>> map) =>
    [for (final e in map.entries) '${e.key} = ${e.value.join(', ')}']
        .join('\n');

/// Shared input formats used by DNS and host mappings.
abstract final class NetworkDraftText {
  static List<String> lines(String raw) => _splitLines(raw);
  static List<String> csv(String raw) => _splitCsv(raw);
  static Map<String, List<String>> policy(String raw) => _parsePolicyLines(raw);
  static String format(Map<String, List<String>> policy) =>
      _formatPolicyLines(policy);
}

class YamlSyncTab extends StatefulWidget {
  const YamlSyncTab({
    super.key,
    required this.yamlController,
    required this.changes,
    required this.unknownKeys,
    required this.maskSecrets,
    required this.onToggleMaskSecrets,
    required this.coreValidationResult,
    required this.onValidateWithCore,
    required this.onParseYamlToForm,
    required this.onApply,
    required this.onRollback,
    required this.canRollback,
    required this.template,
    required this.checking,
    required this.applying,
    required this.unsynced,
    required this.dirty,
  });
  final YamlHighlightController yamlController;
  final List<ConfigChangeItem> changes;
  final List<String> unknownKeys;
  final bool maskSecrets,
      canRollback,
      template,
      checking,
      applying,
      unsynced,
      dirty;
  final VoidCallback onToggleMaskSecrets,
      onValidateWithCore,
      onParseYamlToForm,
      onApply,
      onRollback;
  final String coreValidationResult;
  @override
  State<YamlSyncTab> createState() => _YamlSyncTabState();
}

class _YamlSyncTabState extends State<YamlSyncTab> {
  bool showChanges = false;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context), w = widget;
    final busy = w.applying || w.checking;
    final hot = w.changes
        .where((e) => e.applyMode == ConfigApplyMode.hotReload)
        .length;
    final reload = w.changes.length - hot;
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final summary = w.unsynced
        ? '原文有未同步的编辑'
        : w.changes.isNotEmpty
        ? [
            if (hot > 0) '$hot 项可热更新',
            if (reload > 0) '$reload 项需重载',
          ].join(' · ')
        : w.dirty
        ? '原文更改待应用'
        : '没有待应用的更改';
    Widget action(String text, VoidCallback? tap) => TextButton(
      onPressed: busy ? null : tap,
      style: TextButton.styleFrom(
        minimumSize: const Size(44, 44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
      child: Text(text),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    w.maskSecrets ? '脱敏 YAML' : '完整 YAML',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    w.maskSecrets
                        ? (w.template
                              ? '默认草稿 · 只读预览'
                              : '只读预览 · 原文单独保存')
                        : '原文可能包含密钥，请留意周围环境。',
                    style: TextStyle(
                      color: w.maskSecrets ? c.inkMuted : c.warn,
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
            action(w.maskSecrets ? '查看原文' : '隐藏原文', w.onToggleMaskSecrets),
          ],
        ),
        const SizedBox(height: 8),
        InkWell(
          key: const ValueKey('network-变更摘要'),
          onTap: () => setState(() => showChanges = !showChanges),
          borderRadius: BorderRadius.circular(6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: [
                Icon(Icons.difference_outlined, size: 18, color: c.inkMuted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    summary,
                    style: TextStyle(
                      fontSize: 14,
                      color: w.unsynced ? c.warn : c.inkBody,
                    ),
                  ),
                ),
                AnimatedRotation(
                  turns: showChanges ? 0.5 : 0,
                  duration: MeridianMotion.duration(context),
                  curve: MeridianMotion.curve,
                  child: Icon(Icons.expand_more, size: 19, color: c.inkMuted),
                ),
                const SizedBox(width: 10),
              ],
            ),
          ),
        ),
        MeridianReveal(
          open: showChanges,
          builder: () => Padding(
            padding: const EdgeInsets.fromLTRB(28, 4, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (w.unsynced)
                  Text(
                    '同步后核对变更。',
                    style: TextStyle(color: c.inkMuted, fontSize: 13),
                  )
                else ...[
                  for (final change in w.changes)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              change.label,
                              style: TextStyle(fontSize: 13, color: c.inkBody),
                            ),
                          ),
                          Text(
                            change.applyMode.label,
                            style: TextStyle(fontSize: 12, color: c.inkMuted),
                          ),
                        ],
                      ),
                    ),
                  Text(
                    '保留 ${w.unknownKeys.length} 个扩展字段 · 变更分类仅涵盖表单支持的设置',
                    style: TextStyle(
                      color: c.inkMuted,
                      height: 1.6,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const Divider(),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!w.maskSecrets)
              action('同步到表单', w.unsynced ? w.onParseYamlToForm : null),
            action(w.checking ? '校验中…' : '校验配置', w.onValidateWithCore),
            FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size(72, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(7),
                ),
              ),
              onPressed: busy || !w.dirty || w.unsynced ? null : w.onApply,
              child: Text(w.applying ? '应用中…' : '保存并应用'),
            ),
            action('回滚上次配置', w.canRollback ? w.onRollback : null),
          ],
        ),
        if (w.coreValidationResult.isNotEmpty)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                w.coreValidationResult,
                style: TextStyle(fontSize: 13, color: c.inkBody),
              ),
            ),
          ),
        if (w.unsynced && w.maskSecrets)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              '原文有未同步的更改，请打开原文继续编辑或同步。',
              style: TextStyle(color: c.warn, fontSize: 13),
            ),
          ),
        AbsorbPointer(
          absorbing: w.applying,
          child: YamlEditorPanel(
            key: ValueKey(w.maskSecrets),
            controller: w.yamlController,
            readOnly: w.maskSecrets,
            linkedHeight:
                (MediaQuery.sizeOf(context).height - (wide ? 366 : 463))
                    .clamp(255.0, 680.0)
                    .toDouble(),
          ),
        ),
      ],
    );
  }
}
