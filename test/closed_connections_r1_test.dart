import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/real_connections_screen.dart';
import 'package:thewyj_ui_prototype/screens/connection_details.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/connections_preview.dart' show ConnectionFixture;
import '../tool/closed_preview.dart' show historyFixture;
import '../tool/nodes_preview.dart' show ReviewState;

void main() {
  Future<ReviewState> open(WidgetTester t, bool compact) async {
    final state = await historyFixture(ConnectionFixture());
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(compact ? 360 : 1150, 860);
    state.setUiMode(compact ? UiMode.simple : UiMode.pro, persist: false);
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      state.dispose();
      t.view.reset();
    });
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(
          compact ? MeridianColors.dark : MeridianColors.light,
        ),
        home: Scaffold(
          body: RealConnectionsScreen(state: state, isDesktopLayout: !compact),
        ),
      ),
    );
    await t.pumpAndSettle();
    if (compact) {
      await t.tap(find.byTooltip('连接操作'));
      await t.pumpAndSettle();
    }
    await t.tap(find.text('已关闭 (8)'));
    await t.pumpAndSettle();
    return state;
  }

  for (final compact in [false, true]) {
    testWidgets(
      'Closed / filter, inspect, cancel, clear all without disconnect, compact $compact',
      (t) async {
        final state = await open(t, compact);
        final tm = state.coreSession!.telemetry;
        final driver = state.coreSession!.backend as ConnectionFixture;
        final active = tm.activeConnections.single;
        expect(find.text('已关闭连接'), findsOneWidget);
        expect(find.byTooltip('断开连接'), findsNothing);
        expect(find.byType(Checkbox), findsNothing);
        expect(find.textContaining('/s'), findsNothing);
        await t.enterText(find.byType(TextField), 'docs.example');
        await t.pumpAndSettle();
        expect(find.text('显示 1 / 8 条'), findsOneWidget);
        await t.tap(find.text('docs.example.net:443'));
        await t.pumpAndSettle();
        await t.tap(find.text('技术信息'));
        await t.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ConnectionDetails),
            matching: find.text('关闭时间'),
          ),
          findsOneWidget,
        );
        expect(find.text('断开连接'), findsNothing);
        await t.tap(find.byTooltip('关闭详情'));
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('清空记录'));
        await t.pumpAndSettle();
        expect(find.textContaining('筛选外'), findsOneWidget);
        await t.tap(find.text('取消'));
        await t.pumpAndSettle();
        expect(tm.closedConnectionCount, 8);
        expect(find.text('显示 1 / 8 条'), findsOneWidget);
        await t.tap(find.byTooltip('清空记录'));
        await t.pumpAndSettle();
        await t.tap(find.text('确认清空'));
        await t.pumpAndSettle();
        expect(tm.closedConnectionCount, 0);
        expect(tm.activeConnections.single, same(active));
        expect(find.text('暂无已关闭连接记录'), findsOneWidget);
        expect(driver.closed, isEmpty);
        await t.tap(find.byTooltip('返回活跃连接'));
        await t.pumpAndSettle();
        expect(find.text('活跃连接'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'Closed / telemetry isolation, sorting, masking and late arrivals',
    (t) async {
      final state = await open(t, false);
      t.view.physicalSize = const Size(1150, 1550);
      await t.pumpAndSettle();
      final core = state.coreSession!, tm = core.telemetry;
      final first = find.text('docs.example.net:443');
      expect(first, findsOneWidget);
      final before = t.widget<Text>(first);
      void inject(List<CoreConnectionItem> rows) => tm.ingestSnapshot(
        current: CoreTraffic.zero,
        total: CoreTraffic.zero,
        memory: CoreMemoryStats.zero,
        connections: rows,
      );
      inject(tm.rawConnections);
      await t.pumpAndSettle();
      expect(t.widget<Text>(first), same(before));
      await t.tap(find.byTooltip('连接排序'));
      await t.pumpAndSettle();
      await t.tap(
        find.widgetWithText(CheckedPopupMenuItem<ConnectionSortMode>, '最早优先'),
      );
      await t.pumpAndSettle();
      expect(
        t.getTopLeft(find.text('store.example.org:443')).dy,
        lessThan(t.getTopLeft(first).dy),
      );
      const raw = '198.51.100.123';
      core.setMaskIp(true);
      inject([
        const CoreConnectionItem(
          id: 'row1',
          host: '198.51.100.123:443',
          rawHost: raw,
          destinationPort: '443',
          network: 'tcp',
          type: 'https',
          chains: ['DIRECT'],
          rule: 'MATCH',
          rulePayload: '',
          upload: 10,
          download: 45,
        ),
      ]);
      inject([]);
      await t.pumpAndSettle();
      expect(find.text('10 条连接'), findsOneWidget);
      await t.enterText(find.byType(TextField), raw);
      await t.pumpAndSettle();
      expect(find.textContaining('$raw:443'), findsNothing);
      expect(find.text('${maskIpAddress(raw)}:443'), findsOneWidget);
      t.view.physicalSize = const Size(340, 650);
      await t.pumpAndSettle();
      expect(find.text('显示 1 / 10 条'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('活跃连接'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
