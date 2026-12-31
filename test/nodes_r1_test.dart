import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/widgets/node_flag.dart';
import 'package:thewyj_ui_prototype/widgets/node_country_codes.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';

import '../tool/nodes_preview.dart' as review;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    EmojiAssetStore.instance.initializeFromMemory(
      twemojiPackBytes: File('assets/emoji/twemoji_72x72.pack')
          .readAsBytesSync(),
      flagsPackBytes: File('assets/emoji/flags_4x3_svg.pack').readAsBytesSync(),
      regionsJson: File('assets/emoji/regions.json').readAsStringSync(),
      manifestJson: File('assets/emoji/manifest.json').readAsStringSync(),
    );
  });
  test(
    'Node labels separate Cloudflare and transport tags from country codes',
    () {
      final regions = EmojiAssetStore.instance.regions;
      for (final entry in <String, String?>{
        'US-Las-Trojan-CF': 'US',
        'US-Las-VLESS-CF': 'US',
        'us_las_ws_cf': 'US',
        'JP-Osaka-CF': 'JP',
        'CF-香港': 'HK',
        '🇹🇼 US-CF': 'TW',
        'MO CF 中转': 'MO',
        'DE-Frankfurt-Cloudflare': 'DE',
        'LAS-Trojan-CF': null,
        'LAS': null,
        'LAX-01': null,
        'SFO 02': null,
        'JFK-VLESS': null,
        'LAS 美国 01': 'US',
        '[US] LAS01': 'US',
        'USA-LAS-WS': 'US',
        'FRA-CF': 'FR',
        'CAN-01': 'CA',
        'DEU-FRA': 'DE',
        'CLASS-CF': null,
        'unknown-VPN-TLS': null,
        'CF': 'CF',
        'CF-Bangui': 'CF',
        '中非共和国-CF': 'CF',
        '🇨🇫 US-CF': 'CF',
        'CF中转': null,
        'Anycast-CF': null,
        'CF-Relay': null,
        'Cloudflare CF': null,
        'Oregon SS IPv6': null,
        'US-Las-SS': 'US',
        'JP-WS': 'JP',
        'SS-Juba': 'SS',
        'WS-Apia': 'WS',
      }.entries) {
        expect(
          nodeDisplayRegion(entry.key, regions)?.code,
          entry.value,
          reason: entry.key,
        );
      }
      expect(regions.lookup('CF')?.code, 'CF');
    },
  );
  test(
    'Every ISO country code has the same meaning with arbitrary route suffixes',
    () {
      final registry = EmojiAssetStore.instance.regions;
      final iso = registry.all.where((r) => r.iso).map((r) => r.code).toSet();
      expect(nodeCountryCodes.values.toSet(), iso);
      expect(nodeCountryCodes.length, 249);
      for (final e in nodeCountryCodes.entries) {
        for (final code in [e.key, e.value]) {
          for (final suffix in [
            '-LAS-Trojan-CF',
            '-01-WS-SS',
            '-CAN-FRA',
            '_zone_SG_04',
          ]) {
            final name = '$code$suffix';
            expect(
              nodeDisplayRegion(name, registry)?.code,
              e.value,
              reason: name,
            );
          }
        }
      }
    },
  );
  testWidgets('The displayed flag and country filter share v1 node names', (
    t,
  ) async {
    t.view.physicalSize = const Size(360, 780);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final driver = review.ReviewBackend();
    const names = [
      'US-Las-Trojan-CF',
      'US-Las-VLESS-CF',
      'CF-Bangui',
      'Oregon SS IPv6',
    ];
    driver.groups['手动选择'] = names;
    final state = review.ReviewState(driver);
    await state.coreSession!.startCore();
    await t.pumpWidget(TheWyjPrototypeApp(state: state));
    await t.pumpAndSettle();
    final input = find.byType(TextField);
    for (final q in ['美国', '中非共和国', 'CF']) {
      await t.enterText(input, q);
      await t.pumpAndSettle();
      final flags = t
          .widgetList<FlagIconWidget>(find.byType(FlagIconWidget))
          .map((f) => f.code)
          .toList();
      expect(flags, switch (q) {
        '美国' => ['US', 'US'],
        '中非共和国' => ['CF'],
        _ => ['US', 'US', 'CF'],
      });
    }
    expect(driver.selected, isEmpty);
    expect(
      state.coreSession!.backendState.groups.first.nodes.map((n) => n.name),
      names,
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'Page 02 search, group, favorite, latency and selection use controller data',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1160, 800);
      addTearDown(tester.view.reset);
      final backend = review.ReviewBackend();
      final state = review.ReviewState(backend);
      final core = state.coreSession!;
      await core.startCore();
      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      await tester.pumpAndSettle();
      expect(find.text('真实内核'), findsNothing);
      expect(find.text('全部测速'), findsOneWidget);
      expect(find.text('Provider 提供器 (0)'), findsOneWidget);
      expect(find.text('策略与测速'), findsOneWidget);
      expect(find.text('组测速'), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
      await tester.enterText(find.byType(TextField), 'JP');
      await tester.pumpAndSettle();
      expect(find.text('东京 01'), findsOneWidget);
      expect(find.text('香港 02'), findsNothing);
      await tester.tap(find.byTooltip('单节点测速').first);
      await tester.pumpAndSettle();
      expect(find.text('56 ms'), findsOneWidget);
      expect(backend.selected, isEmpty);
      await tester.tap(find.text('东京 01'));
      await tester.pumpAndSettle();
      expect(backend.selected['手动选择'], '🇯🇵 东京 01');
      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('仅收藏'));
      await tester.pumpAndSettle();
      expect(find.text('大阪 02'), findsNothing);
      expect(find.text('东京 01'), findsOneWidget);
      await tester.tap(find.byTooltip('取消收藏').last);
      await tester.pumpAndSettle();
      expect(core.isFavoriteNode('🇯🇵 东京 01'), isFalse);
      await tester.tap(find.byTooltip('显示全部节点'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自动选择'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('大阪 02'));
      await tester.pumpAndSettle();
      expect(backend.selected.containsKey('自动选择'), isFalse);
      expect(state.currentTab, NavTab.nodes);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('Page 02 narrow, landscape and reduced motion', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = review.ReviewState(review.ReviewBackend())
      ..setReducedMotion(true);
    await state.coreSession!.startCore();
    await tester.pumpWidget(TheWyjPrototypeApp(state: state));
    for (final size in [
      const Size(360, 780),
      const Size(320, 568),
      const Size(892, 412),
      const Size(1280, 800),
    ]) {
      tester.view.physicalSize = size;
      state.setThemeMode(size.width < 600 ? ThemeMode.dark : ThemeMode.light);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byTooltip('排序与筛选'), findsOneWidget);
      if (size.width < 600) expect(find.byTooltip('选择代理组'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Unrelated updates preserve MaterialApp, sidebar and untouched node rows',
    (t) async {
      t.view.physicalSize = const Size(1240, 820);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final driver = review.ReviewBackend(), state = review.ReviewState(driver);
      final core = state.coreSession!;
      await core.startCore();
      await t.pumpWidget(TheWyjPrototypeApp(state: state));
      await t.pumpAndSettle();
      final material = t.widget<MaterialApp>(find.byType(MaterialApp));
      final side = t.widget(find.text('首页').first);
      final untouched = t.widget(find.text('东京 01').first);
      await core.testSingleDelay(
        review.samples.keys.first,
        evaluateAutoFailover: false,
      );
      await t.pumpAndSettle();
      expect(find.text('34 ms'), findsOneWidget);
      expect(t.widget(find.text('东京 01').first), same(untouched));
      expect(t.widget<MaterialApp>(find.byType(MaterialApp)), same(material));
      expect(t.widget(find.text('首页').first), same(side));
      state.notifyMockAction('test-only');
      await t.pump();
      expect(find.text('test-only'), findsOneWidget);
      expect(t.widget(find.text('首页').first), same(side));
      state.setThemeMode(ThemeMode.dark);
      await t.pumpAndSettle();
      expect(
        t.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.dark,
      );
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Desktop rail / reopening from 64 pixels retains room for its logo',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 850);
      addTearDown(t.view.reset);
      final state = review.ReviewState(review.ReviewBackend());
      await t.pumpWidget(TheWyjPrototypeApp(state: state));
      await t.pumpAndSettle();
      state.toggleSidebar();
      await t.pumpAndSettle();
      state.toggleSidebar();
      await t.pump();
      for (var i = 0; i < 14; i++) {
        await t.pump(const Duration(milliseconds: 15));
        expect(t.takeException(), isNull);
      }
      await t.pumpWidget(const SizedBox());
    },
  );
}
