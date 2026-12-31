import 'dart:io';

import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/screens/rule_sets_view.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

void main() {
  const profile = SubscriptionProfile(
    id: 'selected',
    name: '测试列表',
    sourceType: SubscriptionSourceType.localFile,
    cachedYamlPath: '',
  );
  const entries = [
    RuleProviderDraft(name: '站点', type: 'inline', payload: ['example.org']),
    RuleProviderDraft(
      name: '域名组',
      url: 'https://example.invalid/private',
      path: 'private-file',
    ),
  ];
  const runtime = BackendProvidersState(
    loadStage: ProviderLoadStage.loaded,
    items: [
      BackendProviderSummary(
        providerId: 'rule:站点',
        name: '站点',
        type: 'Rule',
        kind: 'rule',
        vehicleType: 'HTTP',
        count: 123,
        hasNameCollision: true,
      ),
      BackendProviderSummary(
        providerId: 'proxy:站点',
        name: '站点',
        type: 'Proxy',
        kind: 'proxy',
        vehicleType: 'HTTP',
        count: 3,
        isShadowedByCoreNameCollision: true,
      ),
      BackendProviderSummary(
        providerId: 'rule:blocked',
        name: 'blocked',
        type: 'Rule',
        kind: 'rule',
        vehicleType: 'HTTP',
        count: 10,
        isShadowedByCoreNameCollision: true,
      ),
    ],
  );
  final actions = <String>[];
  Future<void> mount(
    WidgetTester t, {
    bool running = true,
    bool empty = false,
    bool mobile = false,
    bool failed = false,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(mobile ? 360 : 1140, 850);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(
          mobile ? MeridianColors.dark : MeridianColors.light,
        ),
        home: Scaffold(
          body: RuleSetsView(
            profile: profile,
            defined: empty ? [] : entries,
            live: runtime,
            apply: const BackendProfileApplyState(
              selectedProfileId: 'selected',
              appliedProfileId: 'old',
            ),
            running: running,
            loading: false,
            failed: failed,
            back: () => actions.add('back'),
            geo: () => actions.add('geo'),
            add: () => actions.add('add'),
            reload: () => actions.add('retry'),
            edit: (i) => actions.add('edit$i'),
            delete: (name) => actions.add('delete:$name'),
            refresh: () async {
              actions.add('refresh');
            },
            update: (id) async {
              actions.add(id);
              return true;
            },
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  setUp(actions.clear);
  testWidgets(
    'Same-name sources stay separate, only permitted rule IDs get updated',
    (t) async {
      await mount(t);
      expect(find.textContaining('此前生效的配置'), findsOneWidget);
      expect(find.text('站点'), findsNWidgets(2));
      expect(find.textContaining('private'), findsNothing);
      await t.tap(find.text('更新全部'));
      await t.pumpAndSettle();
      expect(actions, ['rule:站点']);
      await t.tap(find.byTooltip('刷新列表'));
      await t.pumpAndSettle();
      expect(actions.last, 'refresh');
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Filter keeps original draft edits and narrow actions, no runtime when stopped',
    (t) async {
      await mount(t, running: false, mobile: true);
      expect(find.textContaining('服务已加载'), findsNothing);
      await t.enterText(find.byType(TextField), '域名组');
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('编辑 域名组'));
      await t.tap(find.byTooltip('删除 域名组'));
      expect(actions, ['edit1', 'delete:域名组']);
      await t.tap(find.byTooltip('新增规则集'));
      expect(actions.last, 'add');
      await t.tap(find.byTooltip('返回规则管理'));
      expect(actions.last, 'back');
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('Empty and failed states stay distinct', (t) async {
    await mount(t, running: false, empty: true);
    expect(find.text('当前配置没有规则集'), findsOneWidget);
    await mount(t, running: false, empty: true, failed: true);
    expect(find.text('当前配置没有规则集'), findsNothing);
    await t.tap(find.text('重试'));
    expect(actions, ['retry']);
  });

  testWidgets(
    'Changing width keeps rule set search and the unsaved rules in the real shell',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 820);
      addTearDown(t.view.reset);
      late Directory dir;
      late ProfileManager pm;
      await t.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('meridian-07-');
        pm = ProfileManager(storageDir: dir.path, enableAutoUpdateTimer: false);
        await pm.initialize();
        await pm.importFromText(
          name: '规则测试',
          text: '''mode: rule
proxies: []
proxy-groups: []
rule-providers:
  test-list:
    type: inline
    behavior: domain
    payload: [example.org]
rules:
  - MATCH,DIRECT
''',
        );
      });
      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        profileManager: pm,
        sessionStore: MemoryRuntimeSessionStore(),
        isolatedCoreConfig: IsolatedCoreConfig(homeDir: dir.path),
      )..setTab(NavTab.rules);
      addTearDown(() async {
        await t.pumpWidget(const SizedBox());
        await t.runAsync(() async {
          await pm.waitForIdle();
          if (dir.existsSync() &&
              dir.parent.path == Directory.systemTemp.path &&
              dir.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('meridian-07-')) {
            await dir.delete(recursive: true);
          }
        });
      });
      await t.pumpWidget(TheWyjPrototypeApp(state: state));
      for (
        var i = 0;
        i < 15 && find.byType(Checkbox).evaluate().isEmpty;
        i++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await t.pump();
      }
      await t.pumpAndSettle();
      await t.tap(find.byType(Checkbox));
      await t.pumpAndSettle();
      expect(find.text('有未保存的修改'), findsOneWidget);
      await t.tap(find.text('规则集管理'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'test-list');
      await t.pumpAndSettle();
      for (final size in [const Size(406, 820), const Size(1160, 820)]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        expect(find.byType(RuleSetsView), findsOneWidget);
        expect(
          t.widget<TextField>(find.byType(TextField)).controller!.text,
          'test-list',
        );
        expect(t.takeException(), isNull);
      }
      await t.tap(find.byTooltip('返回规则管理'));
      await t.pumpAndSettle();
      expect(t.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
      expect(find.text('有未保存的修改'), findsOneWidget);
    },
  );
}
