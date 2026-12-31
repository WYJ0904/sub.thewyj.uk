import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart' show CachingAssetBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/screens/config_write_contract.dart';

class _RestartBundle extends CachingAssetBundle {
  int failures = 0, requests = 0;
  @override
  Future<ByteData> load(String key) async {
    if (key == EmojiAssetStore.twemojiPackAsset) {
      requests++;
      if (failures-- > 0) throw FlutterError('Unable to load asset: $key');
    }
    // Vary completion order and exercise nonzero offsets, without system fonts.
    if (key.endsWith('.json')) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final data = await File(key).readAsBytes();
    final padded = Uint8List(data.length + 8)
      ..setRange(5, data.length + 5, data);
    return ByteData.sublistView(padded, 5, 5 + data.length);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Emoji / restart retry, single flight, independent bundled regional flags',
    () async {
      final bundle = _RestartBundle()..failures = 1;
      final assets = EmojiAssetStore();
      await Future.wait([assets.initialize(bundle), assets.initialize(bundle)]);
      expect(bundle.requests, 2);
      expect(assets.twemojiPack!.length, 4009);
      expect(assets.flagsPack!.length, 280);
      final keys = <String>{};
      for (final code in ['TW', 'HK', 'MO']) {
        final region = assets.regions.lookup(code)!;
        keys.add(assets.resolveFlagKey(code)!);
        expect(assets.getFlagSvgBytes(code), isNotEmpty);
        expect(assets.twemojiPack!.getBytes(region.twemojiKey!), isNotEmpty);
      }
      expect(keys.length, 3);
    },
  );
  test(
    'Emoji / permanent failure stays observable and later retry succeeds',
    () async {
      final bundle = _RestartBundle()..failures = 4;
      final assets = EmojiAssetStore();
      await expectLater(assets.initialize(bundle), throwsA(anything));
      expect(bundle.requests, 4);
      expect(assets.isInitialized, isFalse);
      await assets.initialize(bundle);
      expect(assets.isInitialized, isTrue);
    },
  );
  test('Editor / bound version rejects a stale source and a changed override; a write requires backup', () async {
    final dir = Directory.systemTemp.createTempSync('meridian-ui-guard-');
    final pm = ProfileManager(
      storageDir: dir.path,
      enableAutoUpdateTimer: false,
    );
    addTearDown(() async {
      await pm.waitForIdle();
      pm.dispose();
      if (dir.parent.path == Directory.systemTemp.path &&
          dir.path
              .split(Platform.pathSeparator)
              .last
              .startsWith('meridian-ui-guard-')) {
        dir.deleteSync(recursive: true);
      }
    });
    await pm.initialize();
    const yaml =
        'mode: rule\nproxies: []\nproxy-groups: []\nrules: ["MATCH,DIRECT"]';
    final p = await pm.importFromText(
      text: yaml,
      forceSourceType: SubscriptionSourceType.pastedText,
      name: 'test',
    );
    final first = await readProfileDocument(pm, p.id);
    final saved = await saveProtectedProfile(
      pm,
      first.version,
      '${first.text}\n# draft',
      'pre-save',
    );
    expect(saved.success, isTrue);
    expect(saved.backupStatus, BackupStageStatus.succeeded);
    expect(saved.backupId, isNotEmpty);
    final stale = await saveProtectedProfile(
      pm,
      first.version,
      yaml,
      'pre-save',
    );
    expect(stale.conflictDetected, isTrue);
    expect(configOutcome(stale), contains('未覆盖'));
    final second = await readProfileDocument(pm, p.id);
    await pm.addOverride(
      name: 'test',
      type: ConfigOverrideType.yamlMerge,
      scope: ConfigOverrideScope.global,
      content: 'allow-lan: false',
      enabled: false,
    );
    final changed = await saveProtectedProfile(
      pm,
      second.version,
      yaml,
      'pre-save',
    );
    expect(changed.conflictDetected, isTrue);
    expect(await pm.readProfileYaml(p.id, bypassCache: true), second.text);
  });
  test('UI distinguishes failed backup, rejection, first attempt and actual rollback', () {
    String message(
      ApplyStageStatus stage,
      ConfigRollbackStatus rollback, {
      bool first = false,
    }) => configOutcome(
      ConfigApplyDetailedResult(
        success: false,
        profileId: 'test',
        isFirstApply: first,
        backupStatus: BackupStageStatus.skipped,
        validationStatus: ValidationStageStatus.failed,
        applyStatus: stage,
        rollbackStatus: rollback,
        message: 'sensitive internal detail',
        completedAt: DateTime.utc(2026),
      ),
    );
    expect(
      message(ApplyStageStatus.blockedByBackup, ConfigRollbackStatus.notNeeded),
      contains('备份失败'),
    );
    expect(
      message(
        ApplyStageStatus.blockedByValidation,
        ConfigRollbackStatus.notNeeded,
      ),
      contains('校验失败'),
    );
    expect(
      message(ApplyStageStatus.failed, ConfigRollbackStatus.succeeded),
      contains('已回滚'),
    );
    expect(
      message(ApplyStageStatus.failed, ConfigRollbackStatus.failed),
      contains('回滚失败'),
    );
    expect(
      message(
        ApplyStageStatus.failed,
        ConfigRollbackStatus.notAttempted,
        first: true,
      ),
      contains('首次应用'),
    );
    expect(
      message(ApplyStageStatus.failed, ConfigRollbackStatus.unknown),
      contains('内核校验拒绝'),
    );
  });
}
