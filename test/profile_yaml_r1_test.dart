import 'package:thewyj_ui_prototype/core/log_redactor.dart'
    show ConfigRollbackStatus;
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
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

import '../tool/yaml_editor_preview.dart' show yamlSample;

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
      id: '$yamlSample# $id\nsecret: fixture-only\n',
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
  Future<_Profiles> open(WidgetTester t, double width) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 800);
    addTearDown(t.view.reset);
    final pm = _Profiles();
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
    t
        .widget<SubscriptionsList>(find.byType(SubscriptionsList))
        .onAction(ProfileAction.yaml, pm.entries.last);
    await t.pumpAndSettle();
    return pm;
  }

  YamlHighlightController ctrl(WidgetTester t) =>
      t.widget<YamlEditorPanel>(find.byType(YamlEditorPanel)).controller;
  Future<void> tap(WidgetTester t, String title) async {
    await t.tap(find.text(title));
    await t.pumpAndSettle();
  }

  testWidgets(
    'Editor / isolated target, validation never writes, explicit save skips apply',
    (t) async {
      final pm = await open(t, 1180);
      expect(ctrl(t).text, isNot(contains('fixture-only')));
      await tap(t, '显示并编辑');
      expect(ctrl(t).text, contains('# second'));
      ctrl(t).text += '\n# unsaved\n';
      await t.pumpAndSettle();
      await tap(t, '校验配置');
      expect(pm.saves, isEmpty);
      expect(find.textContaining('本地校验通过'), findsOneWidget);
      await tap(t, '保存');
      expect(pm.saves, ['second-false']);
      expect(pm.texts['second'], contains('# unsaved'));
      expect(pm.texts['first'], isNot(contains('# unsaved')));
      expect(find.textContaining('private-output'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Editor / background masks, route re-entry restores draft and conflict blocks stale save',
    (t) async {
      final pm = await open(t, 360);
      await tap(t, '显示并编辑');
      ctrl(t).text += '\n# unsaved\n';
      await t.pumpAndSettle();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pumpAndSettle();
      expect(ctrl(t).text, isNot(contains('fixture-only')));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.tap(find.byTooltip('返回订阅'));
      await t.pumpAndSettle();
      t
          .widget<SubscriptionsList>(find.byType(SubscriptionsList))
          .onAction(ProfileAction.yaml, pm.entries.last);
      await t.pumpAndSettle();
      await tap(t, '显示并编辑');
      expect(ctrl(t).text, contains('# unsaved'));
      pm.texts['second'] = yamlSample;
      await t.tap(find.byTooltip('保存'));
      await t.pumpAndSettle();
      expect(pm.saves, isEmpty);
      expect(find.textContaining('本地文件已更改'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Editor / keyboard find and replace stay in draft', (t) async {
    final pm = await open(t, 1060);
    await tap(t, '显示并编辑');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(find.text('全部替换'), findsOneWidget);
    await t.enterText(find.byType(TextField).at(0), 'example.invalid');
    await t.enterText(find.byType(TextField).at(1), 'edited.invalid');
    await tap(t, '全部替换');
    expect(ctrl(t).text, contains('edited.invalid'));
    expect(pm.saves, isEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'P14-1 uses masked line mapping, refuses unsafe previews and resets failed content',
    (t) async {
      final c = RedactedYamlController();
      addTearDown(c.dispose);
      c.load(
        'mode: rule\nproxies: [{name: x, password: dont-display}]\n# private-comment\n',
      );
      expect(c.available, isTrue);
      expect(c.text, isNot(contains('dont-display')));
      expect(c.text, isNot(contains('private-comment')));
      expect(c.sourceLine(2), 2);
      expect(c.redactions, greaterThan(0));
      Widget panel(int key) => MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: YamlEditorPanel(
            key: ValueKey(key),
            controller: c,
            linkedHeight: 260,
            readOnly: true,
          ),
        ),
      );
      await t.pumpWidget(panel(0));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
      for (final (i, input) in [
        'secret: [unsafe-value',
        'secret: unsafe-value\u0000',
        's: ${'x' * (2 * 1024 * 1024)}',
        '',
      ].indexed) {
        c.load(input);
        await t.pumpWidget(panel(i + 1));
        await t.pumpAndSettle();
        expect(c.available, isFalse);
        expect(c.text, isEmpty);
        expect(c.sourceLine(2), isNull);
        expect(find.text(c.issue), findsOneWidget);
        expect(find.textContaining('unsafe-value'), findsNothing);
        expect(find.byType(TextField), findsNothing);
      }
      expect(t.takeException(), isNull);
    },
  );
}
