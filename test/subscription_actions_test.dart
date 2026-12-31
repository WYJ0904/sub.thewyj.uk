import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:thewyj_ui_prototype/screens/config_preview.dart';
import 'package:thewyj_ui_prototype/screens/subscription_actions.dart';

import 'aux_host.dart';

const raw = 'mode: rule\nsecret: secret-value\nrules: ["MATCH,DIRECT"]\n';
const changed = 'mode: direct\nsecret: new-value\nrules: ["MATCH,DIRECT"]\n';

class _Manager extends ProfileManager {
  _Manager() : super(storageDir: 'unused', enableAutoUpdateTimer: false);
  final profile = const SubscriptionProfile(
    id: 'one',
    name: '预览',
    sourceType: SubscriptionSourceType.pastedText,
    cachedYamlPath: 'unused',
  );
  String content = raw;
  int restores = 0;
  @override
  SubscriptionProfile? getProfileById(String id) => profile;
  @override
  Future<String> readProfileYaml(
    String profileId, {
    bool bypassCache = false,
  }) async => content;
  @override
  Future<String> computeProfileDiskSha256(String profileId) async =>
      sha256Hex(content);
  @override
  Future<SubscriptionProfile> importFromText({
    required String text,
    String name = '',
    SubscriptionSourceType? forceSourceType,
  }) async {
    content = text;
    return profile;
  }

  @override
  List<ConfigBackupEntry> backupsForProfile(String profileId) => [
    ConfigBackupEntry(
      id: 'b',
      profileId: profileId,
      createdAt: DateTime(2026, 12, 1),
      reason: 'manual',
      sha256: sha256Hex(raw),
      byteLength: raw.length,
      backupPath: 'unused',
      proxyCount: 0,
      groupCount: 0,
      ruleCount: 1,
    ),
  ];
  @override
  Future<BackupRestoreResult> restoreBackupVerified(
    String backupId, {
    bool applyToCore = false,
    int? expectedSourceRevision,
    String? expectedSourceSha256,
    String? expectedOverrideSetSha256,
    bool requireBackup = false,
  }) async {
    expect(requireBackup, isTrue);
    expect(expectedSourceRevision, profileRevisionOf(profile.id));
    expect(expectedSourceSha256, sha256Hex(content));
    expect(expectedOverrideSetSha256, overrideSetSha256ForProfile(profile.id));
    final ok = sha256Hex(content) == backupsForProfile(profile.id).first.sha256;
    if (ok) restores++;
    return BackupRestoreResult(
      success: ok,
      status: ok
          ? BackupRestoreStatus.restored
          : BackupRestoreStatus.hashMismatch,
      backupId: backupId,
      profileId: profile.id,
      integrityVerified: ok,
      preRestoreBackupId: ok ? 'new' : '',
      message: '',
    );
  }
}

void main() {
  testWidgets(
    '41 · link validation, masked input and independent paste draft',
    (t) async {
      final pm = _Manager();
      await launch(t, (ctx) => importSubscription(ctx, pm));
      expect(t.widget<TextField>(field('url')).obscureText, isTrue);
      await t.tap(find.byTooltip('显示内容'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field('url')).obscureText, isFalse);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field('url')).obscureText, isTrue);
      await t.enterText(field('url'), 'wrong');
      await press(t, '确认导入');
      expect(find.textContaining('请输入有效'), findsOneWidget);
      await press(t, '粘贴内容');
      await t.enterText(field('text'), changed);
      await press(t, '本地文件');
      await press(t, '粘贴内容');
      await press(t, '确认导入');
      expect(pm.content, changed.trim());
    },
  );
  testWidgets('42 · cancel, integrity failure and confirmed restore', (
    t,
  ) async {
    final pm = _Manager();
    await launch(t, (ctx) => subscriptionBackups(ctx, pm, pm.profile));
    await t.tap(find.textContaining('手动备份 ·'));
    await t.pumpAndSettle();
    await press(t, '继续');
    await press(t, '取消');
    expect(pm.restores, 0);
    pm.content = changed;
    await press(t, '继续');
    await press(t, '确认恢复');
    expect(pm.restores, 0);
    expect(find.textContaining('校验失败'), findsOneWidget);
    pm.content = raw;
    await press(t, '继续');
    await press(t, '确认恢复');
    expect(pm.restores, 1);
  });
  testWidgets('43 · invalid compilation cannot be applied', (t) async {
    final pm = _Manager()..content = 'rules: [MATCH,DIRECT]';
    await launch(t, (ctx) => previewCompiled(ctx, pm, pm.profile, (_) {}));
    expect(find.textContaining('已阻止应用'), findsOneWidget);
    expect(
      t
          .widget<FilledButton>(find.byKey(const ValueKey('form-submit')))
          .onPressed,
      isNull,
    );
    await press(t, '取消');
  });
  testWidgets(
    '51 · oversized valid YAML keeps summary and explicit confirmation',
    (t) async {
      final large = '#${'x' * (2 * 1024 * 1024)}\n$changed';
      var accepted = false;
      final diff = computeConfigDiff(raw, large);
      await launch(
        t,
        (ctx) => previewChanges(
          ctx,
          title: '预览',
          action: '保存',
          before: raw,
          after: large,
          diff: diff,
          confirm: () async => accepted = true,
        ),
      );
      expect(find.textContaining('仅显示变更统计'), findsOneWidget);
      expect(find.textContaining('new-value'), findsNothing);
      expect(accepted, isFalse);
      await press(t, '保存');
      expect(accepted, isTrue);
    },
  );
  for (final overrides in [false, true]) {
    testWidgets('${overrides ? 58 : 43} · changed source blocks apply', (
      t,
    ) async {
      final pm = _Manager();
      await launch(
        t,
        (ctx) =>
            previewCompiled(ctx, pm, pm.profile, (_) {}, overrides: overrides),
        wide: overrides,
      );
      pm.content = changed;
      await press(t, overrides ? '应用至内核' : '确认应用');
      expect(find.textContaining('重新预览'), findsOneWidget);
    });
  }
  testWidgets(
    '51 · confidential lines masked in both revisions, cancel never saves',
    (t) async {
      var saved = false;
      await launch(
        t,
        (ctx) => previewChanges(
          ctx,
          title: '预览',
          action: '保存',
          before: raw,
          after: changed,
          diff: computeConfigDiff(raw, changed),
          confirm: () async => saved = true,
        ),
      );
      expect(find.textContaining('secret-value'), findsNothing);
      expect(find.textContaining('new-value'), findsNothing);
      expect(find.textContaining('mode: direct'), findsOneWidget);
      await press(t, '取消');
      expect(saved, isFalse);
    },
  );
}
