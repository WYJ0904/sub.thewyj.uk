import 'dart:io';

import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/real_rules_screen.dart';
import 'package:thewyj_ui_prototype/screens/real_subscriptions_screen.dart';
import 'package:thewyj_ui_prototype/screens/real_logs_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/screens/tools_screen.dart';
import 'package:thewyj_ui_prototype/shell/app_shell.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/nodes_preview.dart' show ReviewBackend, ReviewState;

void main() {
  testWidgets(
    'Advanced tools / existing destinations open at their chosen tab',
    (t) async {
      final dir = Directory.systemTemp.createTempSync('meridian-tools-ui-');
      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        mihomoBackend: ReviewBackend(),
        preferencesStore: InMemoryUiPreferencesStore(),
        profileManager: ProfileManager(
          storageDir: dir.path,
          enableAutoUpdateTimer: false,
        ),
        isolatedCoreConfig: IsolatedCoreConfig(homeDir: dir.path),
        sessionStore: MemoryRuntimeSessionStore(),
      )..setTab(NavTab.tools);
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1280, 940);
      addTearDown(() async {
        await t.pumpWidget(const SizedBox());
        state.dispose();
        t.view.reset();
        if (dir.parent.path == Directory.systemTemp.path &&
            dir.path
                .split(Platform.pathSeparator)
                .last
                .startsWith('meridian-tools-ui-')) {
          dir.deleteSync(recursive: true);
        }
      });
      await t.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.light),
          home: AppShell(state: state),
        ),
      );
      await t.pumpAndSettle();
      for (final tool in [
        ToolDestination.diagnostics,
        ToolDestination.workshop,
        ToolDestination.geo,
      ]) {
        final target = find.byKey(ValueKey('tools-${tool.name}'));
        await t.ensureVisible(target);
        await t.tap(target);
        await t.pumpAndSettle();
        expect(state.currentTab, tool.tab);
        if (tool == ToolDestination.diagnostics) {
          expect(
            t.widget<RealLogsScreen>(find.byType(RealLogsScreen)).initialTab,
            2,
          );
        }
        if (tool == ToolDestination.workshop) {
          expect(
            t
                .widget<RealSubscriptionsScreen>(
                  find.byType(RealSubscriptionsScreen),
                )
                .openWorkshop,
            isTrue,
          );
        }
        if (tool == ToolDestination.geo) {
          expect(
            t.widget<RealRulesScreen>(find.byType(RealRulesScreen)).openGeo,
            isTrue,
          );
        }
        state.setTab(NavTab.tools);
        await t.pumpAndSettle();
      }
      state.setTab(NavTab.logs);
      await t.pumpAndSettle();
      expect(
        t.widget<RealLogsScreen>(find.byType(RealLogsScreen)).initialTab,
        0,
      );
      expect(t.takeException(), isNull);
    },
  );
  for (final compact in [true, false]) {
    testWidgets(
      'Advanced tools / five shortcuts and isolated diagnostics, compact $compact',
      (t) async {
        final backend = ReviewBackend();
        final state = ReviewState(backend, reviewTab: NavTab.tools);
        final core = state.coreSession!;
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(compact ? 360 : 1180, 860);
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          state.dispose();
          t.view.reset();
        });
        final opened = <ToolDestination>[];
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(
              compact ? MeridianColors.dark : MeridianColors.light,
            ),
            home: Scaffold(
              body: ToolsScreen(
                state: state,
                isDesktopLayout: !compact,
                openTool: opened.add,
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.tap(f);
          await t.pumpAndSettle();
        }

        Finder row(String name) => find.byKey(ValueKey('tools-$name'));
        await tap(row('kernel'));
        expect(find.textContaining('Smart Core'), findsOneWidget);
        expect(find.text('仅模拟选择'), findsNothing);
        await tap(row('kernel'));
        expect(state.selectedCore, 'mihomo-stable');
        await tap(row('runtime'));
        expect(find.text('运行诊断面板'), findsOneWidget);
        expect(find.text('开发调试面板'), findsNothing);
        expect(find.text('进程 ID'), findsNothing);
        final masked = core.maskIp;
        await tap(find.text('脱敏显示公网 IP'));
        expect(core.maskIp, !masked);
        await tap(find.byKey(const ValueKey('runtime-details')));
        expect(find.text('进程 ID'), findsOneWidget);
        expect(find.textContaining('系统代理=未接管'), findsNothing);
        await tap(find.byTooltip('关闭'));
        for (final item in ToolDestination.values) {
          await tap(row(item.name));
          expect(opened.last, item);
        }
        expect(opened, orderedEquals(ToolDestination.values));
        expect(t.widget<InkWell>(row('plugins')).onTap, isNull);
        expect(backend.running, isFalse);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets('Advanced tools / Ctrl Shift D opens the same panel', (t) async {
    final state = ReviewState(ReviewBackend(), reviewTab: NavTab.tools);
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      state.dispose();
      t.view.reset();
    });
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1180, 840);
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: AppShell(state: state),
      ),
    );
    await t.pumpAndSettle();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyD);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(find.text('运行诊断面板'), findsOneWidget);
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    expect(find.text('运行诊断面板'), findsNothing);
    expect(t.takeException(), isNull);
  });
}
