import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:yaml/yaml.dart' show YamlMap;

import '../core/log_redactor.dart';
import '../core/mihomo_models.dart' show maskIpAddress;
import '../core/profile_manager.dart';
import '../core/script_sandbox.dart';
import '../core/subscription_models.dart';
import '../core/yaml_config_engine.dart';
import '../theme/meridian_theme.dart';
import 'aux_form.dart';
import 'subscriptions_list.dart';

void _requireCurrent(ProfileManager pm, ConfigOverrideEntry entry) {
  if (!pm.overrides.any((r) => identical(r, entry))) {
    throw const FormIssue('覆写已变化，请关闭后重新打开。');
  }
}

Future<bool?> auditScript(
  BuildContext context,
  ProfileManager pm,
  ConfigOverrideEntry entry,
  String name,
) {
  final auditedHash = sha256Hex(entry.content);
  final risks = ScriptSandbox.scanRisks(entry.content);
  final blocked = risks.any((r) => r.blocking);
  final trusted = entry.isTrusted;
  var review = false;
  return openForm<bool>(
    context,
    title: '脚本审计 · $name',
    width: 600,
    danger: trusted,
    action: trusted
        ? '撤销信任'
        : blocked
        ? '禁止信任'
        : '信任此版本',
    fields: (f) => [
      f.note('SHA-256'),
      SelectableText(entry.sha256, style: monoStyle(f.context, size: 13)),
      if (risks.isEmpty)
        f.note('静态检查未发现已知风险，仍需确认来源和内容。')
      else
        for (final r in risks)
          Text(
            '第 ${r.line} 行 · ${r.description}',
            style: TextStyle(
              color: r.blocking
                  ? MeridianColors.of(f.context).danger
                  : MeridianColors.of(f.context).warn,
            ),
          ),
      if (blocked) f.note('包含高风险调用，无法授予信任。', warning: true),
      if (!trusted && !blocked) f.note('信任仅适用于当前内容。编辑脚本后需要重新审计。'),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          icon: Icon(
            review ? Icons.visibility_off_outlined : Icons.code,
            size: 18,
          ),
          onPressed: () => f.change(() => review = !review),
          label: Text(review ? '收起源码' : '查看脚本源码'),
        ),
      ),
      if (review)
        SelectableText(entry.content, style: monoStyle(f.context, size: 13)),
    ],
    submit: blocked && !trusted
        ? null
        : (f) async {
            if (!trusted && !review) throw const FormIssue('请先展开并核对脚本源码。');
            _requireCurrent(pm, entry);
            if (auditedHash != entry.sha256) {
              throw const FormIssue('脚本指纹不一致，请重新加载。');
            }
            final result = await pm.setScriptTrustVerified(
              entry.id,
              trusted: !trusted,
              expectedSha256: auditedHash,
            );
            if (!result.success) {
              throw FormIssue(switch (result.errorCode) {
                'sha256_mismatch' ||
                'missing_expected_sha256' => '脚本指纹已变化，请重新审计。',
                'persist_failed' => '信任状态保存失败，旧设置已保留。',
                _ => '未能确认脚本版本，请重新审计。',
              });
            }
            if (result.overrideId != entry.id ||
                result.actualSha256 != auditedHash ||
                result.trusted == trusted ||
                result.trustedSha256 != (trusted ? '' : auditedHash)) {
              throw const FormIssue('信任状态未确认，请重新检查。');
            }
            if (!pm.overrides.any(
              (r) =>
                  r.id == entry.id &&
                  r.isTrusted != trusted &&
                  r.sha256 == entry.sha256,
            )) {
              throw const FormIssue('信任状态未确认，请重新检查。');
            }
            return true;
          },
  );
}

const _yamlExample = 'prepend-rules:\n  - DOMAIN-SUFFIX,example.com,DIRECT\n';
const _scriptExample =
    'function main(config) {\n  config.rules.unshift("DOMAIN-SUFFIX,example.com,DIRECT");\n  return config;\n}\n';

Future<bool?> editOverride(
  BuildContext context,
  ProfileManager pm,
  ConfigOverrideType type,
  ConfigOverrideEntry? current,
) {
  final script = type == ConfigOverrideType.jsScript;
  var scope = current?.scope ?? ConfigOverrideScope.global;
  var profile = current?.profileId ?? pm.activeProfileId;
  return openForm<bool>(
    context,
    title: '${current == null ? "新建" : "编辑"}${type.label}',
    action: '保存',
    width: 640,
    fields: (f) {
      final profiles = pm.profiles;
      return [
        f.field('name', '名称', initial: current?.name ?? ''),
        f.choices(
          {for (final s in ConfigOverrideScope.values) s: s.label},
          scope,
          (v) => scope = v,
        ),
        if (scope == ConfigOverrideScope.profile)
          if (profiles.isEmpty)
            f.note('尚未导入订阅。', warning: true)
          else
            DropdownButton<String>(
              isExpanded: true,
              hint: const Text('选择订阅'),
              value: profiles.any((p) => p.id == profile) ? profile : null,
              items: [
                for (final p in profiles)
                  DropdownMenuItem(
                    value: p.id,
                    child: Text(
                      profileDisplayName(p),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) => f.change(() => profile = v ?? ''),
            ),
        if (script)
          f.note(
            current == null ? '新脚本默认停用且未获信任。' : '修改脚本内容会撤销已有信任。',
            warning: true,
          ),
        f.field(
          'content',
          script ? '脚本内容' : 'YAML 内容',
          lines: 14,
          code: true,
          initial: current?.content ?? (script ? _scriptExample : _yamlExample),
        ),
      ];
    },
    submit: (f) async {
      final name = f.input('name').text.trim();
      final content = f.input('content').text;
      if (name.isEmpty) throw const FormIssue('请填写名称。');
      if (content.trim().isEmpty) throw const FormIssue('请填写覆写内容。');
      if (!script) {
        try {
          if (safeLoadYamlNode(content, maxChars: 2 * 1024 * 1024)
              is! YamlMap) {
            throw const FormatException();
          }
        } catch (_) {
          throw const FormIssue('请输入有效的 YAML 映射。');
        }
      }
      final id = scope == ConfigOverrideScope.profile ? profile : '';
      if (scope == ConfigOverrideScope.profile &&
          (id.isEmpty || pm.getProfileById(id) == null)) {
        throw const FormIssue('请选择可用订阅。');
      }
      if (current == null) {
        await pm.addOverride(
          name: name,
          type: type,
          scope: scope,
          profileId: id,
          content: content,
          enabled: !script,
        );
      } else {
        _requireCurrent(pm, current);
        await pm.updateOverride(
          current.copyWith(
            name: name,
            scope: scope,
            profileId: id,
            content: content,
          ),
        );
      }
      return true;
    },
  );
}

final _addresses = RegExp(
  r'(?<![a-fA-F0-9])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9])|(?<![a-fA-F0-9:])(?:[a-fA-F0-9]{0,4}:){2,7}[a-fA-F0-9]{0,4}(?![a-fA-F0-9:])',
);

Future<void> executionLog(
  BuildContext context,
  ConfigOverrideEntry entry,
  String name, {
  required bool maskIp,
}) async {
  var text = LogRedactor.sanitizeError(entry.lastExecLog);
  if (maskIp) {
    text = text.replaceAllMapped(_addresses, (m) {
      final value = m.group(0)!;
      return InternetAddress.tryParse(value) == null
          ? value
          : maskIpAddress(value);
    });
  }
  await openForm<bool>(
    context,
    title: '执行日志 · $name',
    width: 600,
    fields: (f) => [
      if (entry.lastExecAt != null)
        f.note(
          '${entry.lastExecOk == true ? "执行成功" : "未成功"} · ${entry.lastExecAt!.toLocal().toString().split(".").first}',
          warning: entry.lastExecOk != true,
        ),
      if (text.trim().isEmpty)
        f.note(entry.lastExecAt == null ? '尚未执行。' : '本次没有日志输出。')
      else
        SelectableText(text, style: monoStyle(f.context, size: 13)),
    ],
  );
}
