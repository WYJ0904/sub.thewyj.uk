import 'package:material_ui/material_ui.dart';

import '../core/local_file_picker.dart';
import '../core/profile_manager.dart';
import '../core/subscription_models.dart';
import 'config_write_contract.dart';
import '../theme/meridian_theme.dart';
import 'aux_form.dart';
import 'subscriptions_list.dart';

Future<SubscriptionProfile?> importSubscription(
  BuildContext context,
  ProfileManager pm,
) {
  var mode = 'url';
  return openForm<SubscriptionProfile>(
    context,
    title: '导入订阅',
    action: '确认导入',
    fields: (f) => [
      f.choices(
        const {'url': '订阅链接', 'path': '本地文件', 'text': '粘贴内容'},
        mode,
        (v) => mode = v,
      ),
      f.field('name', '名称（可选）'),
      if (mode == 'url')
        f.field(
          'url',
          '订阅地址',
          secret: true,
          keyboard: TextInputType.url,
          hint: 'https://',
        )
      else if (mode == 'path')
        yamlPathField(f)
      else ...[
        f.field('text', 'YAML 或分享链接', lines: 8, code: true),
        f.note('支持 Base64 节点列表和二维码解码文本。'),
      ],
      if (LocalFilePicker.isQrScannerSupported)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.qr_code_scanner, size: 18),
            label: const Text('扫描二维码'),
            onPressed: () async {
              final value = await LocalFilePicker.scanQrCode();
              if (value == null || value.trim().isEmpty || !f.mounted) return;
              f.change(() {
                mode = validWebUrl(value.trim()) ? 'url' : 'text';
                f.input(mode).text = value.trim();
              });
            },
          ),
        ),
    ],
    submit: (f) async {
      final name = f.input('name').text.trim();
      final value = f.input(mode).text.trim();
      if (value.isEmpty) throw const FormIssue('请填写订阅来源。');
      if (mode == 'url' && !validWebUrl(value)) {
        throw const FormIssue('请输入有效的 HTTP 或 HTTPS 地址。');
      }
      try {
        return await switch (mode) {
          'url' => pm.importFromUrl(url: value, name: name),
          'path' => pm.importFromLocalFile(filePath: value, name: name),
          _ => pm.importFromText(text: value, name: name),
        };
      } catch (_) {
        throw FormIssue(switch (mode) {
          'url' => '导入失败，请检查网络、订阅地址和返回内容。',
          'path' => '无法导入，请检查文件权限和 YAML 格式。',
          _ => '无法识别配置，请检查 YAML 或分享链接。',
        });
      }
    },
  );
}

String _stamp(ConfigBackupEntry b) =>
    b.createdAt.toLocal().toString().split('.').first;

String _reason(String reason) => switch (reason) {
  'manual' => '手动备份',
  'pre-update' => '更新前',
  'pre-restore' => '恢复前',
  'pre-apply' => '应用前',
  'pre-rule-save' => '规则保存前',
  'pre-provider-save' || 'pre-provider-del' => '规则集变更前',
  _ => '配置变更前',
};

Future<String?> subscriptionBackups(
  BuildContext context,
  ProfileManager pm,
  SubscriptionProfile profile,
) {
  ConfigBackupEntry? selected;
  final list = pm.backupsForProfile(profile.id);
  return openForm<String>(
    context,
    title: '备份与恢复 · ${profileDisplayName(profile)}',
    width: 560,
    action: '继续',
    fields: (f) => [
      RadioGroup<String>(
        groupValue: selected?.id ?? '',
        onChanged: (id) => f.change(() {
          selected = list.where((b) => b.id == id).firstOrNull;
        }),
        child: Column(
          children: [
            const RadioListTile<String>(
              value: '',
              title: Text('创建手动备份'),
              contentPadding: EdgeInsets.zero,
            ),
            if (list.isEmpty)
              f.note('暂无历史备份')
            else
              for (final item in list) ...[
                Divider(
                  height: 1,
                  color: MeridianColors.of(f.context).hairline,
                ),
                RadioListTile<String>(
                  value: item.id,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${_reason(item.reason)} · ${_stamp(item)}'),
                  subtitle: Text(
                    '${item.proxyCount} 节点 · ${item.ruleCount} 规则 · ${formatTrafficBytes(item.byteLength)}',
                  ),
                ),
              ],
          ],
        ),
      ),
      if (selected != null)
        f.note('恢复将替换本地配置，并先备份当前版本。运行中的配置保持不变。', warning: true),
    ],
    submit: (f) async {
      final backup = selected;
      if (backup == null) {
        final created = await pm.createBackupDetailed(
          profileId: profile.id,
          reason: 'manual',
        );
        if (!created.succeeded) {
          throw FormIssue(
            created.status == BackupStageStatus.sourceMissing
                ? '配置不可用，未创建备份。'
                : '备份失败，请检查存储权限。',
          );
        }
        return '已创建手动备份。';
      }
      final expected = await pm.captureConfigVersion(profile.id);
      if (!f.mounted ||
          backup.profileId != profile.id ||
          expected.profileId != profile.id ||
          expected.sourceSha256.isEmpty ||
          expected.overrideSetSha256.isEmpty) {
        throw const FormIssue('无法确认原配置版本，已阻止恢复。');
      }
      final confirmed = await openForm<bool>(
        f.context,
        title: '恢复此备份？',
        danger: true,
        action: '确认恢复',
        fields: (form) => [
          Text(profileDisplayName(profile)),
          Text(_stamp(backup)),
          form.note('将替换当前配置文件，尚未保存的草稿不会写入。', warning: true),
        ],
        submit: (_) => true,
      );
      if (confirmed != true || !f.mounted) {
        throw const FormIssue('已取消恢复，配置未改变。');
      }
      final res = await pm.restoreBackupVerified(
        backup.id,
        applyToCore: false,
        expectedSourceRevision: expected.profileRevision,
        expectedSourceSha256: expected.sourceSha256,
        expectedOverrideSetSha256: expected.overrideSetSha256,
        requireBackup: true,
      );
      if (!res.success ||
          res.status != BackupRestoreStatus.restored ||
          !res.integrityVerified) {
        throw FormIssue(restoreOutcome(res));
      }
      if (res.profileId != profile.id ||
          res.backupId != backup.id ||
          res.preRestoreBackupId.isEmpty) {
        throw const FormIssue('未能确认恢复前备份，请检查本机配置。');
      }
      return restoreOutcome(res);
    },
  );
}
