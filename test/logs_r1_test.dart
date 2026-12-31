import 'package:thewyj_ui_prototype/models/ui_preferences.dart' show UiMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/traffic_telemetry.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/screens/real_logs_screen.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

void main() {
  CoreLogEntry entry(String level, String msg) =>
      CoreLogEntry(at: DateTime.now(), level: level, message: msg);
  Future<LogStore> mount(WidgetTester t, Size size) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    final store = LogStore();
    final backend = UnsupportedPlatformMihomoBackend(platformReason: 'test');
    final state = PrototypeState(
      runtimeMode: RuntimeMode.real,
      initialUiMode: UiMode.pro,
      mihomoBackend: backend,
      sessionStore: MemoryRuntimeSessionStore(),
    );
    state.coreSession!.dispose();
    state.coreSession = CoreSessionController(
      backend: backend,
      stateMachine: state.globeStateMachine,
      logStore: store,
      sessionStore: MemoryRuntimeSessionStore(),
      isolatedConfig: const IsolatedCoreConfig(homeDir: ''),
      maskIp: true,
    );
    addTearDown(state.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: RealLogsScreen(
            state: state,
            isDesktopLayout: size.width >= 760,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return store;
  }

  Future<void> tap(WidgetTester t, String label) async {
    await t.tap(find.text(label));
    await t.pumpAndSettle();
  }

  testWidgets(
    'Log pause buffers, filters combine and IP and credentials stay hidden',
    (t) async {
      final store = await mount(t, const Size(1160, 780));
      store.append(entry('INFO', 'matched config'));
      store.append(entry('WARN', 'configuration timeout'));
      store.append(
        entry(
          'WARN',
          'DNS timeout 192.0.2.118 https://example.invalid/sub?token=test-sensitive',
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('test-sensitive'), findsNothing);
      expect(find.textContaining('192.0.2.118'), findsNothing);
      expect(find.textContaining('DNS timeout'), findsOneWidget);
      await tap(t, '暂停');
      store.append(entry('ERROR', 'background message'));
      await t.pumpAndSettle();
      expect(find.text('background message'), findsNothing);
      expect(find.textContaining('缓冲 1 条'), findsOneWidget);
      await tap(t, '恢复');
      expect(find.text('background message'), findsOneWidget);
      await tap(t, '全部级别');
      await t.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '警告'));
      await t.pumpAndSettle();
      expect(find.text('background message'), findsNothing);
      expect(find.text('configuration timeout'), findsOneWidget);
      await tap(t, '全部分类');
      await t.tap(
        find.widgetWithText(CheckedPopupMenuItem<LogCategory>, 'DNS'),
      );
      await t.pumpAndSettle();
      expect(find.text('configuration timeout'), findsNothing);
      await t.enterText(find.byType(TextField), 'timeout');
      await t.pumpAndSettle();
      expect(find.textContaining('匹配 1 / 4'), findsOneWidget);
      await tap(t, '重置筛选');
      expect(find.text('background message'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('Narrow log list, cancel clear and short landscape', (t) async {
    final store = await mount(t, const Size(360, 780));
    expect(find.text('暂无日志'), findsOneWidget);
    store.append(entry('info', 'first'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('日志操作'));
    await t.pumpAndSettle();
    await tap(t, '清空日志');
    await tap(t, '取消');
    expect(store.entryCount, 1);
    t.view.physicalSize = const Size(690, 320);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Traffic / range changes, ranked dimensions and unreported allowance',
    (t) async {
      await mount(t, const Size(1160, 830));
      final core = t
          .widget<RealLogsScreen>(find.byType(RealLogsScreen))
          .state
          .coreSession!;
      core.telemetry.history.record(
        at: DateTime.now(),
        deltaUp: 32768,
        deltaDown: 98304,
        app: 'browser',
        domain: 'example.invalid',
        policy: 'direct',
        protocol: 'tcp',
        node: 'test-route',
      );
      await tap(t, '流量统计');
      expect(find.text('未知'), findsOneWidget);
      expect(find.text('browser'), findsOneWidget);
      expect(find.text('100.0%'), findsOneWidget);
      await tap(t, '本月');
      expect(find.text('本机用量 · 本月'), findsOneWidget);
      await t.tap(find.byTooltip('排行维度'));
      await t.pumpAndSettle();
      await t.tap(
        find.widgetWithText(CheckedPopupMenuItem<TrafficDimension>, '域名'),
      );
      await t.pumpAndSettle();
      expect(find.text('example.invalid'), findsOneWidget);
      await t.tap(find.byTooltip('历史记录设置'));
      await t.pumpAndSettle();
      await tap(t, '清理历史');
      await tap(t, '取消');
      expect(core.telemetry.history.bucketCount, 1);
      t.view.physicalSize = const Size(320, 650);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Logs / prepend preserves an unchanged row element and resets for filters',
    (t) async {
      final store = await mount(t, const Size(1180, 780));
      store.append(entry('info', 'first row'));
      await t.pump(const Duration(milliseconds: 100));
      await t.pumpAndSettle();
      final old = t.element(find.text('first row'));
      store.append(entry('warn', 'new line'));
      await t.pump(const Duration(milliseconds: 100));
      await t.pumpAndSettle();
      expect(t.element(find.text('first row')), same(old));
      expect(find.text('new line'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'nothing here');
      await t.pumpAndSettle();
      expect(find.text('没有匹配的日志'), findsOneWidget);
    },
  );
}
