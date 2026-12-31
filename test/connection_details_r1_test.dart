import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/screens/connection_details.dart';
import 'package:thewyj_ui_prototype/screens/real_connections_screen.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/connections_preview.dart' show ConnectionFixture;
import '../tool/nodes_preview.dart' show ReviewState;

void main() {
  Future<(ReviewState, ConnectionFixture)> mount(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1160, 900);
    addTearDown(t.view.reset);
    final fixture = ConnectionFixture();
    final state = ReviewState(fixture, reviewTab: NavTab.connections);
    final core = state.coreSession!;
    addTearDown(state.dispose);
    await core.startCore();
    core.setMaskIp(true);
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: RealConnectionsScreen(state: state, isDesktopLayout: true),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('video.example.org:443'));
    await t.pumpAndSettle();
    expect(find.byType(ConnectionDetails), findsOneWidget);
    return (state, fixture);
  }

  Finder inside(Finder f) =>
      find.descendant(of: find.byType(ConnectionDetails), matching: f);
  testWidgets(
    'A live update changes counters and the dialog follows only its original connection',
    (t) async {
      final (state, driver) = await mount(t);
      final totals = inside(find.textContaining('累计  '));
      final initial = t.widget<Text>(totals.first).data;
      await state.coreSession!.refreshTelemetry();
      await t.pumpAndSettle();
      expect(t.widget<Text>(totals.first).data, isNot(initial));
      await t.tap(inside(find.text('断开连接')));
      await t.pumpAndSettle();
      expect(driver.closed, {'row0'});
      expect(inside(find.textContaining('已关闭')), findsOneWidget);
      expect(inside(find.text('断开连接')), findsNothing);
      await t.tap(inside(find.text('技术信息')));
      await t.pumpAndSettle();
      expect(inside(find.text('关闭时间')), findsOneWidget);
      state.coreSession!.telemetry.clearClosedConnections();
      await t.pumpAndSettle();
      expect(inside(find.text('video.example.org')), findsWidgets);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'masked sources and IPv4 rule text never leak into copy or the technical section',
    (t) async {
      final (state, _) = await mount(t);
      final core = state.coreSession!;
      final original = core.telemetry.activeConnections.firstWhere(
        (x) => x.id == 'row0',
      );
      final time = original.lastSeen.add(const Duration(seconds: 1));
      core.telemetry.ingestSnapshot(
        current: CoreTraffic.zero,
        total: CoreTraffic.zero,
        memory: CoreMemoryStats.zero,
        connections: [
          CoreConnectionItem(
            id: 'row0',
            host: '198.51.100.53:443',
            sourceIP: '192.0.2.9',
            sourcePort: '1234',
            destinationIP: '198.51.100.53',
            destinationPort: '443',
            network: 'tcp',
            type: 'HTTPS',
            chains: const ['Test'],
            rule: 'IP-CIDR',
            rulePayload: '198.51.100.53/32',
            processPath: r'C:\private\test.exe',
            upload: 100,
            download: 10,
            start: original.item.start,
          ),
        ],
        now: time,
      );
      await t.pump();
      await t.tap(inside(find.text('技术信息')));
      await t.pump(const Duration(milliseconds: 220));
      await t.pump();
      expect(inside(find.textContaining('198.51.100.53')), findsNothing);
      expect(inside(find.textContaining('192.0.2.9')), findsNothing);
      expect(inside(find.textContaining('private')), findsNothing);
      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await t.tap(inside(find.text('复制详情')));
      await t.pump();
      expect(copied, contains('198.51.100.***'));
      expect(copied, isNot(contains('198.51.100.53')));
      expect(copied, isNot(contains('private')));
      expect(driverHasNoSelection(state), isTrue);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Compact screens, rotation and reused IDs cannot retarget a stale action',
    (t) async {
      final (state, driver) = await mount(t);
      for (final size in [
        const Size(360, 780),
        const Size(320, 568),
        const Size(740, 340),
      ]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        expect(inside(find.text('复制详情')).hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
      }
      driver.closed.add('row0');
      await state.coreSession!.refreshTelemetry();
      await t.pump();
      driver.closed.remove('row0');
      await state.coreSession!.refreshTelemetry();
      await t.pumpAndSettle();
      expect(inside(find.text('断开连接')), findsNothing);
      expect(inside(find.textContaining('已关闭')), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
}

bool driverHasNoSelection(ReviewState state) =>
    (state.coreSession!.backend as ConnectionFixture).selected.isEmpty;
