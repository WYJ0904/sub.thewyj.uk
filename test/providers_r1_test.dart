import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/screens/real_nodes_screen.dart';
import 'package:thewyj_ui_prototype/screens/providers_view.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/nodes_preview.dart' show ReviewState;
import '../tool/providers_preview.dart' show ProviderReviewBackend;

void main() {
  Future<ReviewState> mount(
    WidgetTester t,
    ProviderReviewBackend driver,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1120, 840);
    addTearDown(t.view.reset);
    final state = ReviewState(driver);
    addTearDown(state.dispose);
    await state.coreSession!.startCore();
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: RealNodesScreen(
            state: state,
            isDesktopLayout: true,
            openProviders: true,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return state;
  }

  testWidgets(
    'Provider search, filtering, details, back navigation and no raw errors',
    (t) async {
      final driver = ProviderReviewBackend(slow: false);
      await mount(t, driver);
      expect(find.text('提供器'), findsOneWidget);
      expect(find.text('健康检查'), findsNWidgets(3));
      await t.tap(find.text('亚洲线路'));
      await t.pumpAndSettle();
      expect(find.textContaining('剩余  132.00 GB'), findsOneWidget);
      await t.tap(find.text('规则'));
      await t.pumpAndSettle();
      expect(find.text('健康检查'), findsNothing);
      expect(find.text('常用网站'), findsOneWidget);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(
        t.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
      await t.enterText(find.byType(TextField), '未知内容');
      await t.pumpAndSettle();
      expect(find.text('没有匹配的提供器'), findsOneWidget);
      await t.enterText(find.byType(TextField), '广告');
      await t.pumpAndSettle();
      driver.failNext = true;
      await t.tap(find.text('更新'));
      await t.pumpAndSettle();
      expect(find.text('更新失败，请重试'), findsOneWidget);
      expect(find.textContaining('controlled failure'), findsNothing);
      await t.tap(find.text('重试'));
      await t.pumpAndSettle();
      expect(find.text('重试'), findsNothing);
      expect(driver.updates, ['广告过滤', '广告过滤']);
      await t.tap(find.byTooltip('返回节点与代理组'));
      await t.pumpAndSettle();
      expect(find.text('节点与代理组'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Provider checks, cancellation, single-flight update, member isolation',
    (t) async {
      final driver = ProviderReviewBackend()..seed = false;
      final state = await mount(t, driver);
      await t.tap(find.text('健康检查').first);
      await t.pump();
      final id =
          state.coreSession!.backendState.providersState.items.first.providerId;
      expect(state.coreSession!.latestProviderHealthCheck(id)?.totalCount, 8);
      await t.tap(find.text('取消检查'));
      await t.pumpAndSettle();
      expect(find.text('已取消检查'), findsOneWidget);
      await t.pump(const Duration(seconds: 1));
      await t.tap(find.text('健康检查').first);
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(find.text('可用 8 / 8'), findsOneWidget);
      expect(driver.selected, isEmpty);
      await t.tap(find.text('全部更新'));
      await t.pump();
      expect(find.text('更新中…'), findsOneWidget);
      await t.tap(find.text('更新中…'));
      await t.pump();
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      expect(driver.updates.length, 7);
      expect(driver.updates.toSet().length, 7);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Provider adapts to compact and landscape layouts, empty and stopped states',
    (t) async {
      final driver = ProviderReviewBackend();
      final state = await mount(t, driver);
      for (final size in [
        const Size(320, 580),
        const Size(360, 780),
        const Size(780, 340),
        const Size(800, 560),
      ]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        expect(find.text('提供器'), findsOneWidget);
        expect(t.takeException(), isNull);
      }
      driver.sources.clear();
      driver.rules.clear();
      await t.tap(find.byTooltip('刷新列表'));
      await t.pumpAndSettle();
      expect(find.text('当前配置没有外部提供器'), findsOneWidget);
      await state.coreSession!.stopCore(reprobeDirectAfterStop: false);
      await t.pumpAndSettle();
      expect(find.text('服务未启动'), findsOneWidget);
      expect(find.text('全部更新'), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('v1 load states, retained data, and shadowed ID protection', (
    t,
  ) async {
    final driver = ProviderReviewBackend(slow: false);
    final state = ReviewState(driver);
    addTearDown(state.dispose);
    await state.coreSession!.startCore();
    const hidden = BackendProviderSummary(
      providerId: 'proxy:shared',
      name: 'shared',
      type: 'Proxy',
      kind: 'proxy',
      vehicleType: 'HTTP',
      count: 2,
      hasNameCollision: true,
      isShadowedByCoreNameCollision: true,
    );
    const rule = BackendProviderSummary(
      providerId: 'rule:shared',
      name: 'shared',
      type: 'Rule',
      kind: 'rule',
      vehicleType: 'HTTP',
      count: 12,
      hasNameCollision: true,
    );
    Future<void> show(ProviderLoadStage stage, {bool rows = false}) async {
      await t.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.light),
          home: Scaffold(
            body: ProvidersView(
              core: state.coreSession!,
              running: true,
              onBack: () {},
              policyBuilder: (_) => const SizedBox(),
              state: BackendProvidersState(
                loadStage: stage,
                items: rows ? [hidden, rule] : [],
                collidingNames: rows ? ['shared'] : [],
              ),
            ),
          ),
        ),
      );
      await t.pump();
    }

    await show(ProviderLoadStage.idle);
    expect(find.text('读取列表'), findsOneWidget);
    await show(ProviderLoadStage.loading);
    expect(find.text('正在加载提供器…'), findsOneWidget);
    await show(ProviderLoadStage.failed);
    expect(find.text('加载提供器失败'), findsOneWidget);
    expect(find.text('当前配置没有外部提供器'), findsNothing);
    await show(ProviderLoadStage.empty);
    expect(find.text('当前配置没有外部提供器'), findsOneWidget);
    await show(ProviderLoadStage.failed, rows: true);
    expect(find.textContaining('仍显示上次'), findsOneWidget);
    expect(find.text('shared'), findsNWidgets(2));
    expect(find.textContaining('不能单独更新'), findsOneWidget);
    for (final action in ['全部更新', '更新', '健康检查']) {
      final target = find.ancestor(
        of: find.text(action).first,
        matching: find.byType(TextButton),
      );
      expect(t.widget<TextButton>(target.first).onPressed, isNull);
    }
    expect(driver.updates, isEmpty);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
