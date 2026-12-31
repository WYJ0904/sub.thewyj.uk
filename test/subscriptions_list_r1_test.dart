import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/screens/subscriptions_list.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

void main() {
  const remote = SubscriptionProfile(
    id: 'a',
    name: '工作线路',
    sourceType: SubscriptionSourceType.remoteUrl,
    cachedYamlPath: 'private-path',
    url: 'https://example.invalid/private-url',
    userinfo: SubscriptionUserinfo(
      uploadBytes: 1 << 30,
      downloadBytes: 2 << 30,
      totalBytes: 10 << 30,
      expireEpochSeconds: 1640995200,
    ),
  );
  const local = SubscriptionProfile(
    id: 'b',
    name: '本地线路',
    sourceType: SubscriptionSourceType.localFile,
    cachedYamlPath: 'private-path',
    lastUpdateSucceeded: false,
    lastError: 'private-error',
    userinfo: SubscriptionUserinfo(uploadBytes: 1200, totalBytes: 4000),
  );
  final requests = <String>[];
  Future<void> show(
    WidgetTester t,
    List<SubscriptionProfile> items, {
    bool dark = false,
    bool busy = false,
    BackendProfileApplyState? apply,
    bool running = false,
    double scale = 1,
  }) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(
          dark ? MeridianColors.dark : MeridianColors.light,
        ),
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: SubscriptionsList(
              profiles: items,
              applyState:
                  apply ??
                  BackendProfileApplyState(
                    selectedProfileId: items.firstOrNull?.id ?? '',
                  ),
              running: running,
              updating: const {},
              pending: null,
              busy: busy,

              onImport: () => requests.add('import'),
              onUpdateAll: () => requests.add('refresh'),
              onTool: (i) => requests.add('tool$i'),
              onAction: (action, p) => requests.add('${action.name}:${p.id}'),
              recipeCount: 0,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  setUp(requests.clear);
  testWidgets(
    'Empty state, exact quota, unknown partial quota, expiry, errors, and safe names',
    (t) async {
      await show(t, []);
      await t.tap(find.text('导入订阅'));
      expect(requests, ['import']);
      await show(t, [remote, local]);
      expect(find.text('7.00 GB'), findsOneWidget);
      expect(find.textContaining('已到期'), findsOneWidget);
      expect(find.textContaining('更新失败'), findsOneWidget);
      expect(find.textContaining('private-'), findsNothing);
      await t.tap(find.byTooltip('展开用量'));
      await t.pumpAndSettle();
      expect(find.textContaining('部分已知'), findsOneWidget);
      expect(find.text('未知'), findsWidgets);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(profileDisplayName(remote.copyWith(name: remote.url)), '远程订阅');
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Row activation and menu are independent, busy state suppresses repeats',
    (t) async {
      t.view.physicalSize = const Size(1240, 840);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await show(t, [remote, local]);
      await t.tap(find.byTooltip('更多操作 · 工作线路'));
      await t.pumpAndSettle();
      for (final name in [
        '编辑信息',
        '预览并应用',
        '编辑 YAML',
        '订阅二维码',
        '备份与恢复',
        '删除订阅',
        '创建副本',
      ]) {
        expect(find.text(name), findsOneWidget);
      }
      await t.tap(find.text('备份与恢复'));
      await t.pumpAndSettle();
      expect(requests, ['backups:a']);
      await t.tap(find.text('本地线路'));
      await t.pumpAndSettle();
      expect(requests.last, 'activate:b');
      await t.tap(find.text('更新全部'));
      expect(requests.last, 'refresh');
      await show(t, [remote, local], busy: true);
      await t.tap(find.text('本地线路'));
      await t.tap(find.text('更新全部'));
      expect(requests, ['backups:a', 'activate:b', 'refresh']);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Narrow and dark-mode lists preserve access to other profiles and tools',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      for (final w in [320.0, 360.0, 480.0, 960.0]) {
        t.view.physicalSize = Size(w, 820);
        await show(t, [remote, local], dark: w < 400, scale: 1.2);
        expect(t.takeException(), isNull);
      }
      await show(t, [
        remote,
        local,
        for (int n = 0; n < 5; n++)
          SubscriptionProfile(
            id: '$n',
            name: '测试 $n',
            sourceType: SubscriptionSourceType.pastedText,
            cachedYamlPath: '',
          ),
      ]);
      await t.enterText(find.byType(TextField), '测试 4');
      await t.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('4')),
          matching: find.text('测试 4'),
        ),
        findsOneWidget,
      );
      expect(find.text('本地线路'), findsNothing);
      expect(find.text('工作线路'), findsOneWidget);
      expect(find.byTooltip('配置工具'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'P04 selected, live, download, failure and retry are independent',
    (t) async {
      t.view.physicalSize = const Size(1240, 920);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      Future<void> render(
        ProfileApplyStatus status,
        String? live, {
        bool running = true,
        bool cached = false,
      }) => show(
        t,
        [remote, local],
        running: running,
        apply: BackendProfileApplyState(
          selectedProfileId: 'a',
          appliedProfileId: live,
          lastAttemptProfileId: cached ? 'b' : 'a',
          status: cached ? ProfileApplyStatus.idle : status,
          resultsByProfile: {
            'a': BackendProfileApplyResult(
              profileId: 'a',
              status: status,
              updatedAt: DateTime.utc(2026),
            ),
          },
        ),
      );
      await render(ProfileApplyStatus.idle, null, running: false);
      expect(find.text('服务未启动，配置尚未生效'), findsOneWidget);
      expect(find.textContaining('正在使用'), findsNothing);
      await render(ProfileApplyStatus.applying, 'b');
      expect(find.textContaining('正在应用'), findsOneWidget);
      expect(find.text('重试应用'), findsNothing);
      await render(ProfileApplyStatus.failed, 'b');
      expect(find.textContaining('仍在使用「本地线路」'), findsOneWidget);
      expect(find.text('已选中 · 正在使用'), findsNothing);
      expect(find.text('正在使用'), findsOneWidget);
      await t.tap(find.text('重试应用'));
      expect(requests, ['retryApply:a']);
      await render(ProfileApplyStatus.failed, 'a', cached: true);
      expect(find.textContaining('上一版'), findsOneWidget);
      expect(find.text('已选中 · 正在使用'), findsNothing);
      await render(ProfileApplyStatus.applied, 'a');
      expect(find.text('已选中 · 正在使用'), findsOneWidget);
      expect(find.text('重试应用'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
}
