import 'package:thewyj_ui_prototype/core/log_redactor.dart'
    show ConfigRollbackStatus;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:thewyj_ui_prototype/screens/profile_yaml_editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/real_subscriptions_screen.dart';
import 'package:thewyj_ui_prototype/screens/subscriptions_list.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';
import 'package:thewyj_ui_prototype/widgets/yaml_editor_view.dart';

import '../tool/visual_preview.dart' show visualSample;

class _Profiles extends ProfileManager {
  _Profiles() : super(storageDir: '', enableAutoUpdateTimer: false);
  final entries = [
    for (final id in ['first', 'second'])
      SubscriptionProfile(
        id: id,
        name: id,
        sourceType: SubscriptionSourceType.pastedText,
        cachedYamlPath: 'hidden-path',
      ),
  ];
  final texts = {
    for (final id in ['first', 'second'])
      id: '$visualSample# $id\nsecret: fixture-only\n',
  };
  final saves = <String>[];
  @override
  List<SubscriptionProfile> get profiles => entries;
  @override
  SubscriptionProfile get activeProfile => entries.first;
  @override
  String get activeProfileId => activeProfile.id;
  @override
  SubscriptionProfile? getProfileById(String id) =>
      entries.where((e) => e.id == id).firstOrNull;
  @override
  Future<String> readProfileYaml(
    String profileId, {
    bool bypassCache = false,
  }) async => texts[profileId]!;
  @override
  Future<String> computeProfileDiskSha256(String id) async =>
      sha256Hex(texts[id]!);
  @override
  Future<ConfigApplyDetailedResult> saveProfileYamlDetailed({
    required String profileId,
    required String newYaml,
    String reason = 'pre-save',
    bool applyToCore = false,
    int? expectedSourceRevision,
    String? expectedSourceSha256,
    int? expectedOverrideRevision,
    String? expectedOverrideSetSha256,
    bool requireBackup = false,
  }) async {
    expect(requireBackup, isTrue);
    expect(expectedSourceSha256, sha256Hex(texts[profileId]!));
    expect(expectedSourceRevision, profileRevisionOf(profileId));
    expect(expectedOverrideRevision, overrideRevision);
    expect(expectedOverrideSetSha256, overrideSetSha256ForProfile(profileId));
    saves.add('$profileId-$applyToCore');
    texts[profileId] = newYaml;
    return ConfigApplyDetailedResult(
      success: true,
      profileId: profileId,
      isFirstApply: false,
      backupStatus: BackupStageStatus.succeeded,
      validationStatus: ValidationStageStatus.passed,
      applyStatus: ApplyStageStatus.notAttempted,
      rollbackStatus: ConfigRollbackStatus.notNeeded,
      message: 'private-output',
      completedAt: DateTime.now().toUtc(),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    EmojiAssetStore.instance.initializeFromMemory(
      twemojiPackBytes: File('assets/emoji/twemoji_72x72.pack')
          .readAsBytesSync(),
      flagsPackBytes: File('assets/emoji/flags_4x3_svg.pack').readAsBytesSync(),
      regionsJson: File('assets/emoji/regions.json').readAsStringSync(),
      manifestJson: File('assets/emoji/manifest.json').readAsStringSync(),
    );
  });
  Future<_Profiles> open(WidgetTester t, double width, {String? yaml}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 800);
    addTearDown(t.view.reset);
    final pm = _Profiles();
    if (yaml != null) pm.texts['first'] = yaml;
    final state = PrototypeState(
      runtimeMode: RuntimeMode.real,
      profileManager: pm,
      preferencesStore: InMemoryUiPreferencesStore(),
      isolatedCoreConfig: const IsolatedCoreConfig(homeDir: ''),
      sessionStore: MemoryRuntimeSessionStore(),
      mihomoBackend: UnsupportedPlatformMihomoBackend(platformReason: 'test'),
    );
    addTearDown(state.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: RealSubscriptionsScreen(
            state: state,
            isDesktopLayout: width > 720,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    t.widget<SubscriptionsList>(find.byType(SubscriptionsList)).onTool(2);
    await t.pumpAndSettle();
    return pm;
  }

  testWidgets('Regional flags in subscription nodes and group members', (
    t,
  ) async {
    final pm = await open(
      t,
      1160,
      yaml: visualSample
          .replaceAll('香港 01', '🇭🇰 Alpha')
          .replaceAll('日本 01', '🇹🇼 Beta')
          .replaceAll('新加坡 01', '🇲🇴 Gamma'),
    );
    void checkFlags(String prefix) {
      for (final (i, code) in ['HK', 'TW', 'MO'].indexed) {
        final icon = find.descendant(
          of: find.byKey(ValueKey('$prefix-$i')),
          matching: find.byType(FlagIconWidget),
        );
        expect(t.widget<FlagIconWidget>(icon).code, code);
      }
    }

    checkFlags('visual-node');
    await t.tap(find.byKey(const ValueKey('visual-group-0')));
    await t.pumpAndSettle();
    checkFlags('member');
    expect(pm.saves, isEmpty);
    expect(t.takeException(), isNull);
  });

  for (final compact in [false, true]) {
    testWidgets(
      'Visual / draft fidelity, group members, handoff and guarded save $compact',
      (t) async {
        final pm = await open(t, compact ? 360 : 1160);
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.tap(f);
          await t.pumpAndSettle();
        }

        Finder key(String k) => find.byKey(ValueKey(k));
        expect(key('visual-node-0'), findsOneWidget);
        expect(find.textContaining('hk.example.invalid'), findsNothing);
        await tap(key('visual-node-0'));
        expect(t.widget<TextField>(key('draft-password')).obscureText, isTrue);
        await t.enterText(key('draft-port'), '65536');
        await tap(find.text('更新草稿'));
        expect(find.textContaining('65535'), findsOneWidget);
        expect(profileYamlDrafts(pm), isEmpty);
        await t.enterText(key('draft-port'), '9191');
        await tap(find.text('更新草稿'));
        expect(pm.saves, isEmpty);
        final draft = profileYamlDrafts(pm)['first']!;
        expect(draft.base, pm.texts['first']);
        expect(draft.text, contains('fixture-only'));
        expect(
          LosslessYamlConfigEditor.readProxies(draft.text).first['x-extra'],
          'keep',
        );
        expect(
          LosslessYamlConfigEditor.readProxies(draft.text).first['port'],
          9191,
        );
        if (compact) await tap(key('visual-tab-true'));
        await tap(key('visual-group-0'));
        await tap(key('member-0'));
        await tap(find.text('更新草稿'));
        final next = profileYamlDrafts(pm)['first']!;
        final group = LosslessYamlConfigEditor.readProxyGroups(next.text).first;
        expect(group['x-meta'], 'keep');
        expect(group['proxies'], isNot(contains('香港 01')));
        expect(next.text, contains('9191'));
        expect(pm.saves, isEmpty);
        await tap(key('visual-menu-true-0'));
        await tap(find.text('移除'));
        await tap(find.text('取消'));
        expect(profileYamlDrafts(pm)['first'], next);
        await tap(find.text(compact ? 'YAML' : '核对 YAML'));
        final editor = t
            .widget<YamlEditorPanel>(find.byType(YamlEditorPanel))
            .controller;
        expect(editor.text, isNot(contains('fixture-only')));
        await tap(find.text('显示并编辑'));
        expect(
          t
              .widget<YamlEditorPanel>(find.byType(YamlEditorPanel))
              .controller
              .text,
          next.text,
        );
        expect(pm.saves, isEmpty);
        await tap(compact ? find.byTooltip('保存') : find.text('保存'));
        expect(pm.saves, ['first-false']);
        expect(pm.texts['first'], next.text);
        expect(pm.texts['second'], isNot(contains('9191')));
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'Visual / stale underlying file never replaces an unsaved draft',
    (t) async {
      final pm = await open(t, 1160);
      await t.tap(find.byKey(const ValueKey('visual-node-0')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('draft-port')), '9091');
      await t.tap(find.text('更新草稿'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('返回'));
      await t.pumpAndSettle();
      pm.texts['first'] = visualSample;
      t.widget<SubscriptionsList>(find.byType(SubscriptionsList)).onTool(2);
      await t.pumpAndSettle();
      expect(find.text('打开 YAML 草稿'), findsOneWidget);
      expect(profileYamlDrafts(pm)['first']!.text, contains('9091'));
      expect(pm.saves, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
}
