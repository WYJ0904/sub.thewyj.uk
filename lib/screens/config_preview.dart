import 'dart:isolate';

import 'package:material_ui/material_ui.dart';

import '../core/profile_manager.dart';
import '../core/subscription_models.dart';
import '../core/yaml_config_engine.dart';
import '../core/yaml_redaction_preview.dart';
import '../theme/meridian_theme.dart';
import 'aux_form.dart';
import 'config_write_contract.dart';
import 'subscriptions_list.dart';

typedef _Change = ({bool added, int line, String text});

List<_Change>? _maskedChanges(
  String before,
  String after,
  ConfigDiffSummary diff,
) {
  if (!diff.hasChanges) return [];
  final old = buildRedactedYamlPreview(before);
  final next = buildRedactedYamlPreview(after);
  if (!old.canPreview || !next.canPreview) return null;
  final rows = <_Change>[];
  for (final row in diff.lines) {
    if (row.kind != DiffLineKind.added && row.kind != DiffLineKind.removed) {
      continue;
    }
    final added = row.kind == DiffLineKind.added;
    final number = added ? row.newLine : row.oldLine;
    final lines = added ? next.lines : old.lines;
    if (number == null || number < 1 || number > lines.length) return null;
    rows.add((added: added, line: number, text: lines[number - 1].text));
  }
  return rows;
}

Future<bool?> previewChanges(
  BuildContext context, {
  required String title,
  required String action,
  required String before,
  required String after,
  required ConfigDiffSummary diff,
  CompiledProfileResult? compiled,
  required Future<bool> Function() confirm,
}) async {
  // The v1 redacted preview has a lower size limit than profile validation.
  const limit = 2 * 1024 * 1024;
  final summaryOnly =
      diff.hasChanges && (before.length > limit || after.length > limit);
  final changes = summaryOnly
      ? null
      : before.length + after.length < 16384
      ? _maskedChanges(before, after, diff)
      : await Isolate.run(() => _maskedChanges(before, after, diff));
  if (!context.mounted) return null;
  final c = MeridianColors.of(context);
  return openForm<bool>(
    context,
    title: title,
    width: 700,
    action: action,
    submit: (!summaryOnly && changes == null) || compiled?.canApply == false
        ? null
        : (_) => confirm(),
    fields: (f) => [
      if (compiled != null) ...[
        if (compiled.appliedOverrides.isNotEmpty)
          Text('已合并 · ${compiled.appliedOverrides.join("、")}'),
        if (compiled.skippedUntrustedScripts.isNotEmpty)
          f.note(
            '已拦截未信任脚本 · ${compiled.skippedUntrustedScripts.join("、")}',
            warning: true,
          ),
        if (!compiled.canApply)
          Text(
            '编译或校验失败（${compiled.errors.length + compiled.validation.errorCount} 项），已阻止应用。请检查覆写内容和执行日志。',
            style: TextStyle(color: c.danger),
          ),
      ],
      Wrap(
        spacing: 16,
        runSpacing: 6,
        children: [
          Text('新增 ${diff.addedCount} 行', style: TextStyle(color: c.ok)),
          Text('移除 ${diff.removedCount} 行', style: TextStyle(color: c.danger)),
          Text(
            '节点 Δ${diff.proxyDelta}   组 Δ${diff.groupDelta}   规则 Δ${diff.ruleDelta}',
          ),
        ],
      ),
      if (diff.preservedUnknownKeys.isNotEmpty)
        f.note('保留 ${diff.preservedUnknownKeys.length} 个其他字段'),
      if (diff.droppedUnknownKeys.isNotEmpty)
        f.note(
          '将移除 ${diff.droppedUnknownKeys.length} 个其他字段，请核对变更。',
          warning: true,
        ),
      if (summaryOnly)
        f.note('配置超过脱敏预览上限，仅显示变更统计。请核对来源后再确认。', warning: true)
      else if (changes == null)
        f.note('无法生成脱敏预览，请检查配置格式。', warning: true)
      else if (changes.isEmpty)
        f.note('配置内容没有变化。')
      else ...[
        f.note('变更行 · 敏感字段已隐藏'),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(f.context).height * .44,
          ),
          child: ListView.builder(
            primary: false,
            shrinkWrap: true,
            itemCount: changes.length,
            itemBuilder: (ctx, i) {
              final row = changes[i];
              final color = row.added ? c.ok : c.danger;
              return Container(
                color: color.withValues(alpha: .07),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Text(
                  '${row.added ? "+" : "−"} ${row.line}  ${row.text}',
                  style: monoStyle(ctx, size: 13, color: color),
                ),
              );
            },
          ),
        ),
      ],
    ],
  );
}

Future<void> previewCompiled(
  BuildContext context,
  ProfileManager pm,
  SubscriptionProfile profile,
  ValueChanged<String> feedback, {
  bool overrides = false,
}) async {
  final selection = pm.activeProfileId;
  try {
    final result = await pm.compileProfile(profile.id);
    if (!context.mounted) return;
    final applied = await previewChanges(
      context,
      title: '${overrides ? "覆写预览" : "应用前预览"} · ${profileDisplayName(profile)}',
      action: overrides ? '应用至内核' : '确认应用',
      before: result.baseYaml,
      after: result.compiledYaml,
      diff: result.diff,
      compiled: result,
      confirm: () async {
        final expected = result.versionToken;
        final latest = await pm.captureConfigVersion(profile.id);
        if (!context.mounted ||
            pm.activeProfileId != selection ||
            pm.getProfileById(profile.id) == null ||
            expected == null ||
            expected.profileId != profile.id ||
            result.sourceSha256.isEmpty ||
            result.sourceSha256 != expected.sourceSha256 ||
            result.overrideSetSha256 != expected.overrideSetSha256 ||
            expected.overrideSetSha256.isEmpty ||
            !sameVersion(latest, expected)) {
          throw const FormIssue('配置或覆写已变化，请重新预览。');
        }
        if (pm.coreSession?.backendState.coreRunning != true) {
          throw const FormIssue('内核未启动，请先启动内核。');
        }
        final status = await pm.applyCompiledToCoreDetailed(
          result,
          enforceVersionCheck: true,
          requireBackup: true,
        );
        if (!status.success ||
            status.applyStatus != ApplyStageStatus.succeeded) {
          throw FormIssue(configOutcome(status));
        }
        return true;
      },
    );
    if (context.mounted && applied == true) feedback('已应用配置。');
  } catch (_) {
    if (context.mounted) feedback('预览未完成，请检查配置。');
  }
}
