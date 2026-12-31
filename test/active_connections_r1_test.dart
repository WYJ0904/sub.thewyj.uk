import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/real_connections_screen.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/nodes_preview.dart' show ReviewState;
import '../tool/connections_preview.dart' show ConnectionFixture;

void main() {
  Future<(ReviewState, ConnectionFixture)> mount(WidgetTester t) async {
    t.view.physicalSize = const Size(1120, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final driver = ConnectionFixture(),
        state = ReviewState(driver, reviewTab: NavTab.connections);
    state.setUiMode(UiMode.pro, persist: false);
    addTearDown(state.dispose);
    await state.coreSession!.startCore();
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: RealConnectionsScreen(state: state, isDesktopLayout: true),
        ),
      ),
    );
    await t.pumpAndSettle();
    return (state, driver);
  }

  testWidgets(
    'Batch operations target only currently visible IDs and cancel is non-mutating',
    (t) async {
      final (_, driver) = await mount(t);
      expect(find.text('9 条连接'), findsOneWidget);
      await t.tap(find.byTooltip('全选当前'));
      await t.pumpAndSettle();
      expect(find.text('断开选中 (9)'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'mail.example');
      await t.pumpAndSettle();
      expect(find.text('断开选中 (1)'), findsOneWidget);
      await t.tap(find.text('断开选中 (1)'));
      await t.pumpAndSettle();
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(driver.closed, isEmpty);
      await t.tap(find.text('断开选中 (1)'));
      await t.pumpAndSettle();
      await t.tap(find.text('确认断开'));
      await t.pumpAndSettle();
      expect(driver.closed, {'row5'});
      expect(find.text('没有匹配的连接'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Search, individual action, clear-all confirmation and dynamic counts',
    (t) async {
      final (_, driver) = await mount(t);
      await t.enterText(find.byType(TextField), '视频播放器');
      await t.pumpAndSettle();
      expect(find.text('video.example.org:443'), findsOneWidget);
      await t.tap(find.byTooltip('断开连接'));
      await t.pumpAndSettle();
      expect(driver.closed, {'row0'});
      await t.tap(find.byTooltip('清空搜索'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('连接操作'));
      await t.pumpAndSettle();
      await t.tap(find.text('断开全部'));
      await t.pumpAndSettle();
      expect(driver.closed.length, 1);
      await t.tap(find.text('确认断开'));
      await t.pumpAndSettle();
      expect(driver.closed.length, 9);
      expect(find.text('暂无活跃连接'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Responsive traffic list keeps search and safely removes ended connections',
    (t) async {
      final (state, driver) = await mount(t);
      await t.enterText(find.byType(TextField), 'docs.example');
      await t.pumpAndSettle();
      for (final size in [
        const Size(320, 630),
        const Size(360, 780),
        const Size(780, 400),
      ]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        expect(find.text('docs.example.net:443'), findsOneWidget);
        expect(t.takeException(), isNull);
      }
      await t.tap(find.byTooltip('全选当前'));
      await t.pumpAndSettle();
      driver.closed.add('row1');
      await state.coreSession!.refreshTelemetry();
      await t.pumpAndSettle();
      expect(find.text('断开选中 (1)'), findsNothing);
      expect(find.text('没有匹配的连接'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
}
