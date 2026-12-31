import 'package:thewyj_ui_prototype/widgets/context_help.dart';

import 'dart:io';

import 'package:flutter/services.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/node_preferences.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/task13/panel.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/nodes_preview.dart';

void main() {
  Future<SettingsHub> mount(WidgetTester t, double width) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 900);
    addTearDown(t.view.reset);
    final state = ReviewState(ReviewBackend(), reviewTab: NavTab.settings);
    final dir = Directory.systemTemp.createTempSync('meridian-prefs-test-');
    final hub = SettingsHub(state, dir, android: width < 500);
    hub.change({'language': 'zh'});
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      hub.dispose();
      state.dispose();
      if (dir.parent.path == Directory.systemTemp.path &&
          dir.path
              .split(Platform.pathSeparator)
              .last
              .startsWith('meridian-prefs-test-')) {
        dir.deleteSync(recursive: true);
      }
    });
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(body: ControlPanel(hub)),
      ),
    );
    await t.pumpAndSettle();
    return hub;
  }

  Future<void> choose(WidgetTester t, String id, String value) async {
    final key = find.byKey(ValueKey('pref-$id'));
    await t.ensureVisible(key);
    await t.tap(key);
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(CheckedPopupMenuItem<Object>, value));
    await t.pumpAndSettle();
  }

  for (final width in [360.0, 1150.0]) {
    testWidgets(
      'Node preferences $width / target, timeouts, independent toggles, units and return',
      (t) async {
        final h = await mount(t, width);
        final core = h.state.coreSession!;
        final before = core.backendState.outboundMode;
        await t.tap(find.text('节点与流量'));
        await t.pumpAndSettle();
        await choose(t, 'testTarget', 'Cloudflare');
        expect(
          core.nodePrefs.delayTestUrl,
          NodeManagementPrefs.presetTestUrls[1],
        );
        await choose(t, 'testTimeout', '8 秒');
        await choose(t, 'concurrency', '16');
        expect(core.nodePrefs.delayTimeoutMs, 8000);
        expect(core.nodePrefs.delayConcurrency, 16);
        final tip = find.descendant(
          of: find.byKey(const ValueKey('pref-autoBest')),
          matching: find.byType(ContextHelp),
        );
        await t.tap(tip);
        await t.pumpAndSettle();
        expect(find.textContaining('测速后选择组内'), findsOneWidget);
        expect(core.nodePrefs.autoSelectBest, isFalse);
        await t.tapAt(const Offset(1, 1));
        await t.pumpAndSettle();
        await t.tap(find.text('自动选优'));
        await t.pumpAndSettle();
        expect(core.nodePrefs.autoSelectBest, isTrue);
        expect(core.nodePrefs.autoFailover, isFalse);
        await t.tap(find.text('故障切换'));
        await t.pumpAndSettle();
        expect(core.nodePrefs.autoFailover, isTrue);
        await choose(t, 'oldConnections', '保留连接');
        expect(
          core.nodePrefs.connectionSwitchPolicy,
          ConnectionSwitchPolicy.keep,
        );
        await choose(t, 'defaultMode', '直连');
        expect(h.prefs['defaultMode'], 'direct');
        expect(core.backendState.outboundMode, before);
        await choose(t, 'unit', 'bit/s');
        expect(h.prefs['unit'], 'bit/s');
        core.updateNodePreferences(
          (p) => p.copyWith(delayTestUrl: 'https://test.invalid/check'),
          persist: false,
        );
        await t.pumpAndSettle();
        expect(find.text('自定义地址'), findsOneWidget);
        await t.tap(find.byTooltip('返回'));
        await t.pumpAndSettle();
        expect(find.text('跨设备同步'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final width in [360.0, 1140.0]) {
    testWidgets(
      'Device preferences $width / platform choices and local history policy',
      (t) async {
        const channel = MethodChannel('sub.thewyj.uk.meridian/win_desktop');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getDevicePrefState') {
            return {
              'trayCreated': true,
              'launchEnabled': false,
              'closePolicy': 'ask',
              'closeToTray': false,
            };
          }
          if (call.method == 'setClosePolicy') {
            final policy = (call.arguments as Map)['policy'];
            return {
              'ok': true,
              'policy': policy,
              'closeToTray': policy == 'tray',
            };
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final hub = await mount(t, width);
        final core = hub.state.coreSession!;
        final previous = core.backendState.outboundMode;
        await t.tap(find.text('本机与启动'));
        await t.pumpAndSettle();
        final android = width < 500;
        expect(find.text('开机启动'), android ? findsNothing : findsOneWidget);
        expect(find.text('通知栏显示速率'), android ? findsOneWidget : findsNothing);
        final notification = hub.prefs['notify'];
        await t.tap(find.text('允许通知'));
        await t.pumpAndSettle();
        expect(hub.prefs['notify'], notification);
        expect(find.text('当前平台不支持'), findsWidgets);
        if (!android) {
          await choose(t, 'onClose', '最小化到托盘');
          expect(core.closeToTray, isTrue);
          await choose(t, 'onClose', '询问');
          expect(core.closeToTray, isFalse);
          expect(
            core.backendState.devicePreferencesState.closePolicy,
            ClosePolicy.ask,
          );
          expect(find.textContaining('实际状态 · 询问'), findsOneWidget);
          await choose(t, 'onClose', '退出');
          expect(core.closeToTray, isFalse);
          t.view.physicalSize = const Size(344, 820);
          await t.pumpAndSettle();
          expect(find.text('开机启动'), findsOneWidget);
          expect(find.text('通知栏显示速率'), findsNothing);
        }
        await choose(t, 'historyLimit', '不记录');
        expect(hub.prefs['historyLimit'], 0);
        expect(find.textContaining('不再记录'), findsOneWidget);
        expect(core.backendState.outboundMode, previous);
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final force in [false, true]) {
    testWidgets(
      'P21-1 / startup selection remains stable after changing preference, launch override $force',
      (t) async {
        final hub = await mount(t, 1090);
        final core = hub.state.coreSession!;
        await core.loadPersistedSession(
          defaultModePreference: MihomoMode.rule,
          launchModeOverride: force ? MihomoMode.direct : null,
        );
        await t.tap(find.text('节点与流量'));
        await t.pumpAndSettle();
        final before = core.backendState.defaultModeState;
        expect(
          before.startupSource,
          force
              ? StartupModeSource.launchArg
              : StartupModeSource.defaultPreference,
        );
        expect(before.adoptedOnStartup, !force);
        await choose(t, 'defaultMode', '全局');
        final now = core.backendState.defaultModeState;
        expect(now.configuredDefaultMode, MihomoMode.global);
        expect(now.startupAppliedMode, before.startupAppliedMode);
        expect(now.startupSource, before.startupSource);
        expect(now.evaluatedAt, before.evaluatedAt);
        expect(
          core.backendState.outboundMode,
          force ? MihomoMode.direct : MihomoMode.rule,
        );
        expect(find.text('全局'), findsOneWidget);
        expect(
          find.textContaining(force ? '本次启动  直连' : '本次启动  规则'),
          findsOneWidget,
        );
        expect(
          find.textContaining(force ? '当前会话  直连' : '当前会话  规则'),
          findsOneWidget,
        );
        await t.tap(find.byKey(const ValueKey('mode-origin')));
        await t.pumpAndSettle();
        expect(
          find.textContaining('提权重启、启动参数、最近会话、默认偏好、内置规则模式'),
          findsOneWidget,
        );
        expect(find.text(now.reason), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
}
