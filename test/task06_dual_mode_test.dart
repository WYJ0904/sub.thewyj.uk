import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';

void main() {
  setUpAll(() {
    final twBytes = File('assets/emoji/twemoji_72x72.pack').readAsBytesSync();
    final fiBytes = File('assets/emoji/flags_4x3_svg.pack').readAsBytesSync();
    final regionsJson = File('assets/emoji/regions.json').readAsStringSync();
    final manifestJson = File('assets/emoji/manifest.json').readAsStringSync();
    EmojiAssetStore.instance.initializeFromMemory(
      twemojiPackBytes: twBytes,
      flagsPackBytes: fiBytes,
      regionsJson: regionsJson,
      manifestJson: manifestJson,
    );
  });

  group('Task 06 UI mode defaults & independent persistence', () {
    test('Platform defaults: Windows/desktop -> pro, Android/mobile -> simple', () {
      expect(defaultUiModeForPlatform(TargetPlatform.windows), UiMode.pro);
      expect(defaultUiModeForPlatform(TargetPlatform.linux), UiMode.pro);
      expect(defaultUiModeForPlatform(TargetPlatform.macOS), UiMode.pro);
      expect(defaultUiModeForPlatform(TargetPlatform.android), UiMode.simple);
      expect(defaultUiModeForPlatform(TargetPlatform.iOS), UiMode.simple);
    });

    test('DeviceUiPreferencesStore persists and recovers independently in JSON file', () async {
      final dir = await Directory.systemTemp.createTemp('thewyj_t06_prefs_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final prefsFile = File('${dir.path}${Platform.pathSeparator}ui_prefs.json');
      final store = DeviceUiPreferencesStore(fileOverride: prefsFile);

      expect(await store.loadUiMode(), isNull);
      await store.saveUiMode(UiMode.simple);
      expect(await store.loadUiMode(), UiMode.simple);

      // Re-open with a fresh store instance simulating app restart.
      final restartedStore = DeviceUiPreferencesStore(fileOverride: prefsFile);
      expect(await restartedStore.loadUiMode(), UiMode.simple);

      await restartedStore.saveUiMode(UiMode.pro);
      expect(await store.loadUiMode(), UiMode.pro);

      // Corrupt JSON degrades gracefully without crashing.
      await prefsFile.writeAsString('{broken-json');
      expect(await restartedStore.loadUiMode(), isNull);
      await restartedStore.saveUiMode(UiMode.simple);
      expect(await restartedStore.loadUiMode(), UiMode.simple);
    });

    test('Switching UI mode persists without altering connection, node, mode, or traffic', () async {
      final memStore = InMemoryUiPreferencesStore(initialMode: UiMode.pro);
      final state = PrototypeState(
        initialState: ProxyDemoState.connected,
        initialRegionCode: 'TW',
        initialSysProxy: true,
        initialTun: true,
        initialAndroidVpn: true,
        initialUiMode: UiMode.pro,
        preferencesStore: memStore,
      );
      addTearDown(state.dispose);

      state.setOutboundMode(OutboundMode.global);
      final beforeConn = state.connectionState;
      final beforeSys = state.systemProxyEnabled;
      final beforeTun = state.tunEnabled;
      final beforeVpn = state.androidVpnEnabled;
      final beforeMode = state.outboundMode;
      final beforeRegion = state.regionCode;
      final beforeNode = state.nodeName;
      final beforeDown = state.sessionDownMb;
      final beforeUp = state.sessionUpMb;
      final beforeGlobeRegion = state.globeStateMachine.displayedRegionCode;
      final beforeTx = state.globeStateMachine.lastCommittedTxId;

      state.setUiMode(UiMode.simple);
      await Future<void>.delayed(Duration.zero);

      expect(state.uiMode, UiMode.simple);
      expect(memStore.initialMode, UiMode.simple);
      expect(memStore.saveCount, 1);

      expect(state.connectionState, beforeConn);
      expect(state.systemProxyEnabled, beforeSys);
      expect(state.tunEnabled, beforeTun);
      expect(state.androidVpnEnabled, beforeVpn);
      expect(state.outboundMode, beforeMode);
      expect(state.regionCode, beforeRegion);
      expect(state.nodeName, beforeNode);
      expect(state.sessionDownMb, beforeDown);
      expect(state.sessionUpMb, beforeUp);
      expect(state.globeStateMachine.displayedRegionCode, beforeGlobeRegion);
      expect(state.globeStateMachine.lastCommittedTxId, beforeTx);

      state.toggleUiMode();
      await Future<void>.delayed(Duration.zero);
      expect(state.uiMode, UiMode.pro);
      expect(memStore.initialMode, UiMode.pro);
      expect(memStore.saveCount, 2);
    });
  });

  group('Task 06 Dual mode UI & zero feature deletion', () {
    testWidgets('Windows Pro shows 10-page rail and core controls; Simple streamlines to 5 with full More access', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final store = InMemoryUiPreferencesStore(initialMode: UiMode.pro);
      final state = PrototypeState(
        initialThemeMode: ThemeMode.dark,
        initialUiMode: UiMode.pro,
        preferencesStore: store,
      );

      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      await tester.pump();

      // Pro mode exposes full 10-tab desktop rail & core controls
      expect(find.text('专业模式 · 模拟'), findsOneWidget);
      expect(find.text('系统代理'), findsOneWidget);
      expect(find.text('虚拟网卡 TUN'), findsOneWidget);
      expect(find.text('规则及规则集'), findsWidgets);
      expect(find.text('高级工具'), findsWidgets);

      // Switch to Simple mode via Ctrl+Shift+M
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(state.uiMode, UiMode.simple);
      expect(find.text('简洁模式 · 模拟'), findsOneWidget);
      // Core proxy controls remain directly accessible in Simple mode
      expect(find.text('系统代理'), findsOneWidget);
      expect(find.text('虚拟网卡 TUN'), findsOneWidget);
      expect(find.text('更多功能'), findsOneWidget);
      expect(find.text('高级统计与入口'), findsOneWidget);

      // Expanding inline details brings back quick modules
      await tester.tap(find.text('高级统计与入口'));
      await tester.pumpAndSettle();
      expect(find.text('规则及规则集'), findsWidgets);
      expect(find.text('收起高级统计与快捷入口'), findsOneWidget);

      // Opening "更多功能" provides full access to ALL remaining modules
      await tester.tap(find.text('更多功能'));
      await tester.pumpAndSettle();
      expect(find.text('规则及规则集'), findsOneWidget);
      expect(find.text('网络与 DNS'), findsOneWidget);
      expect(find.text('配置覆写'), findsOneWidget);
      expect(find.text('日志与诊断'), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('高级工具'), findsOneWidget);
      expect(find.text('开发调试面板'), findsOneWidget);
    });

    testWidgets('Narrow Android 360x780 Simple mode displays full untruncated traffic totals', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final store = InMemoryUiPreferencesStore(initialMode: UiMode.simple);
      final state = PrototypeState(
        initialThemeMode: ThemeMode.dark,
        initialRegionCode: 'HK',
        initialUiMode: UiMode.simple,
        preferencesStore: store,
      );

      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('累计下载'), findsOneWidget);
      expect(find.text('累计上传'), findsOneWidget);
      expect(find.text('↓ 428.6 MB'), findsOneWidget);
      expect(find.text('↑ 64.2 MB'), findsOneWidget);
      expect(find.text('Android VPN 服务'), findsOneWidget);

      // Switch to Pro mode on mobile via compact toggle
      await tester.tap(find.text('专业').first);
      await tester.pumpAndSettle();
      expect(state.uiMode, UiMode.pro);
      expect(tester.takeException(), isNull);
      expect(find.text('Fake-IP'), findsOneWidget);
      expect(find.text('Sniffer'), findsOneWidget);
      expect(find.text('活跃连接'), findsOneWidget);
      expect(find.text('↓ 428.6 MB'), findsOneWidget);
      expect(find.text('↑ 64.2 MB'), findsOneWidget);
    });

    testWidgets('Responsive matrix: zero overflow across sizes, DPI text scales, themes, and modes', (
      tester,
    ) async {
      final scenarios = <({Size size, double textScale, ThemeMode theme, UiMode mode})>[
        (size: const Size(1280, 800), textScale: 1.0, theme: ThemeMode.light, mode: UiMode.pro),
        (size: const Size(960, 640), textScale: 1.0, theme: ThemeMode.dark, mode: UiMode.simple),
        (size: const Size(820, 680), textScale: 1.15, theme: ThemeMode.dark, mode: UiMode.pro),
        (size: const Size(412, 892), textScale: 1.0, theme: ThemeMode.light, mode: UiMode.simple),
        (size: const Size(412, 892), textScale: 1.0, theme: ThemeMode.dark, mode: UiMode.pro),
        (size: const Size(360, 780), textScale: 1.3, theme: ThemeMode.light, mode: UiMode.simple),
        (size: const Size(360, 780), textScale: 1.3, theme: ThemeMode.dark, mode: UiMode.pro),
      ];

      for (final s in scenarios) {
        tester.view.physicalSize = s.size;
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = s.textScale;

        final state = PrototypeState(
          initialThemeMode: s.theme,
          initialUiMode: s.mode,
          preferencesStore: InMemoryUiPreferencesStore(initialMode: s.mode),
        );
        await tester.pumpWidget(
          TheWyjPrototypeApp(
            key: ValueKey('${s.size}_${s.textScale}_${s.theme}_${s.mode}'),
            state: state,
          ),
        );
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Overflow on ${s.size} scale=${s.textScale} ${s.theme} ${s.mode}',
        );

        // Smoke-check key pages for zero overflow too
        for (final tab in [
          NavTab.nodes,
          NavTab.subscriptions,
          NavTab.rules,
          NavTab.connections,
          NavTab.networkDns,
          NavTab.overrides,
          NavTab.logs,
          NavTab.settings,
          NavTab.tools,
        ]) {
          state.setTab(tab);
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Overflow on tab=$tab ${s.size} scale=${s.textScale} ${s.mode}',
          );
        }
      }

      tester.platformDispatcher.clearTextScaleFactorTestValue();
      tester.view.reset();
    });

    testWidgets(
      'Android phone in landscape (892x412) keeps native VPN Service layout instead of Windows SysProxy',
      (tester) async {
        tester.view.physicalSize = const Size(892, 412);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        final state = PrototypeState(
          initialThemeMode: ThemeMode.light,
          initialUiMode: UiMode.simple,
          preferencesStore: InMemoryUiPreferencesStore(initialMode: UiMode.simple),
        );
        await tester.pumpWidget(TheWyjPrototypeApp(state: state));
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('Android VPN 服务'), findsOneWidget);
        expect(find.text('系统代理'), findsNothing);
        expect(find.text('虚拟网卡 TUN'), findsNothing);
        expect(find.text('累计下载'), findsOneWidget);
        expect(find.text('累计上传'), findsOneWidget);
      },
      variant: const TargetPlatformVariant({TargetPlatform.android}),
    );
  });
}
