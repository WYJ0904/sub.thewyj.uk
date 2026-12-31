import 'package:thewyj_ui_prototype/widgets/context_help.dart';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/more_screen.dart';
import 'package:thewyj_ui_prototype/screens/settings_overview.dart';
import 'package:thewyj_ui_prototype/shell/app_shell.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/nodes_preview.dart' show ReviewState, ReviewBackend;

void main() {
  testWidgets(
    'More / same-tab return, system back, Escape and layout changes',
    (t) async {
      final state = ReviewState(ReviewBackend(), reviewTab: NavTab.settings);
      final dir = Directory.systemTemp.createTempSync('meridian-more-test-');
      final hub = SettingsHub(state, dir);
      hub.change({'language': 'zh', 'mode': 'simple'});
      state.clearToast();
      addTearDown(() async {
        await t.pumpWidget(const SizedBox());
        hub.dispose();
        state.dispose();
        t.view.reset();
        if (dir.parent.path == Directory.systemTemp.path &&
            dir.path
                .split(Platform.pathSeparator)
                .last
                .startsWith('meridian-more-test-')) {
          dir.deleteSync(recursive: true);
        }
      });
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1150, 900);
      await t.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.light),
          home: AppShell(state: state),
        ),
      );
      await t.pumpAndSettle();
      Future<void> press(Finder f) async {
        await t.ensureVisible(f);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await press(find.text('更多功能'));
      expect(find.byType(MoreScreen), findsOneWidget);
      await press(find.byKey(const ValueKey('more-settings')));
      expect(find.byType(SettingsOverview), findsOneWidget);
      await press(find.text('更多功能'));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byType(SettingsOverview), findsOneWidget);
      await press(find.text('更多功能'));
      final original = t.element(find.byType(MoreScreen));
      t.view.physicalSize = const Size(360, 820);
      await t.pumpAndSettle();
      expect(t.element(find.byType(MoreScreen)), same(original));
      await press(find.byKey(const ValueKey('more-mode-pro')));
      expect(state.uiMode, UiMode.pro);
      expect(find.byType(MoreScreen), findsOneWidget);
      expect(state.coreSession!.backend.isRunning, isFalse);
      await press(find.byKey(const ValueKey('more-mode-simple')));
      expect(hub.prefs['mode'], 'simple');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byType(SettingsOverview), findsOneWidget);
      await press(find.text('更多'));
      expect(find.byType(MoreScreen), findsOneWidget);
      await press(find.byKey(const ValueKey('more-debug')));
      expect(find.text('运行诊断面板'), findsOneWidget);
      await press(find.byTooltip('关闭'));
      expect(find.byType(MoreScreen), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('More / every destination is reachable with enlarged text', (
    t,
  ) async {
    final state = ReviewState(ReviewBackend(), reviewTab: NavTab.settings);
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      state.dispose();
      t.view.reset();
    });
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(340, 950);
    final opened = <NavTab>[];
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.dark),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(340, 950),
            textScaler: TextScaler.linear(1.35),
          ),
          child: Scaffold(
            body: MoreScreen(state: state, onOpen: opened.add),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    const targets = [
      NavTab.rules,
      NavTab.networkDns,
      NavTab.overrides,
      NavTab.logs,
      NavTab.settings,
      NavTab.tools,
    ];
    for (final tab in targets) {
      final item = find.byKey(ValueKey('more-${tab.name}'));
      await t.ensureVisible(item);
      final icon = find.descendant(
        of: item,
        matching: find.byType(ContextHelp),
      );
      final before = opened.length;
      if (tab == NavTab.overrides) {
        expect(icon, findsOneWidget);
        expect(t.getSize(icon), const Size(22, 22));
        await t.tap(icon);
        await t.pumpAndSettle();
        expect(opened.length, before);
        expect(find.text(t.widget<ContextHelp>(icon).message), findsOneWidget);
        await t.tapAt(const Offset(2, 2));
        await t.pumpAndSettle();
      } else {
        expect(icon, findsNothing);
      }
      final label = find
          .descendant(of: item, matching: find.byType(Text))
          .first;
      await t.tap(label);
      await t.pumpAndSettle();
      expect(opened.last, tab);
      await t.tap(
        find.descendant(of: item, matching: find.byIcon(Icons.chevron_right)),
      );
      await t.pumpAndSettle();
      expect(opened.last, tab);
    }
    expect(
      opened,
      orderedEquals([
        for (final tab in targets) ...[tab, tab],
      ]),
    );
    expect(find.textContaining('1,482'), findsNothing);
    expect(t.takeException(), isNull);
  });
}
