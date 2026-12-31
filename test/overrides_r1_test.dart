import 'dart:io';
import 'dart:async';

import 'package:thewyj_ui_prototype/core/profile_manager.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/screens/real_overrides_screen.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/overrides_preview.dart' as preview;

void main() {
  Future<PrototypeState> mount(WidgetTester t, double width) async {
    t.view.physicalSize = Size(width, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    late Directory dir;
    late PrototypeState state;
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('meridian_overrides_test_');
      state = await preview.reviewState(dir);
    });
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() async {
        await state.profileManager!.waitForIdle();
        state.dispose();
        if (dir.parent.path == Directory.systemTemp.path &&
            dir.path
                .split(Platform.pathSeparator)
                .last
                .startsWith('meridian_overrides_test_')) {
          await dir.delete(recursive: true);
        }
      });
    });
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: RealOverridesScreen(
            state: state,
            isDesktopLayout: width >= 760,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return state;
  }

  testWidgets(
    'Scopes, script trust, search, fingerprint disclosure and cancel delete',
    (t) async {
      final state = await mount(t, 360);
      expect(find.textContaining('未信任'), findsOneWidget);
      expect(find.textContaining('SHA-256'), findsNothing);
      expect(find.textContaining('Preview only'), findsNothing);
      await t.enterText(find.byType(TextField), '自定义');
      await t.pumpAndSettle();
      expect(find.text('办公网络规则'), findsNothing);
      await t.tap(find.text('自定义配置处理'));
      await t.pumpAndSettle();
      expect(find.text('审计并信任'), findsOneWidget);
      expect(find.textContaining('SHA-256'), findsOneWidget);
      await t.tap(find.byTooltip('覆写操作'));
      await t.pumpAndSettle();
      expect(
        t
            .widget<PopupMenuItem<String>>(
              find.widgetWithText(PopupMenuItem<String>, '上移'),
            )
            .enabled,
        isFalse,
      );
      await t.tap(find.text('删除'));
      await t.pumpAndSettle();
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(state.profileManager!.overrides.length, 5);
      expect(
        state.profileManager!.overrides.every((e) => e.lastExecAt == null),
        isTrue,
      );
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Create menu and guide open without compiling or trusting scripts',
    (t) async {
      final state = await mount(t, 1200);
      await t.tap(find.text('使用说明'));
      await t.pumpAndSettle();
      expect(find.textContaining('按列表顺序'), findsOneWidget);
      await t.tap(find.text('新建'));
      await t.pumpAndSettle();
      expect(find.text('新建 YAML 覆写'), findsOneWidget);
      expect(find.text('新建 JS 脚本'), findsOneWidget);
      expect(
        state.profileManager!.overrides
            .where((e) => e.isScript)
            .single
            .isTrusted,
        isFalse,
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('List updates enabled state and order by stable entry identity', (
    t,
  ) async {
    final state = await mount(t, 1040);
    final pm = state.profileManager!;
    final original = pm.overrides.first;
    final control = t.widget<Switch>(find.byType(Switch).first);
    await t.runAsync(() async {
      final done = Completer<void>();
      void changed() {
        if (!done.isCompleted) done.complete();
      }

      pm.addListener(changed);
      control.onChanged!(!original.enabled);
      await done.future.timeout(const Duration(seconds: 4));
      pm.removeListener(changed);
      await pm.waitForIdle();
    });
    await t.pumpAndSettle();
    expect(pm.overrides.first.enabled, !original.enabled);
    final menu = t.widget<PopupMenuButton<String>>(
      find.byType(PopupMenuButton<String>).first,
    );
    await t.runAsync(() async {
      final done = Completer<void>();
      void changed() {
        if (!done.isCompleted) done.complete();
      }

      pm.addListener(changed);
      menu.onSelected!('down');
      await done.future.timeout(const Duration(seconds: 4));
      pm.removeListener(changed);
      await pm.waitForIdle();
      final reopened = ProfileManager(
        storageDir: pm.storageDir,
        enableAutoUpdateTimer: false,
      );
      await reopened.initialize();
      expect(reopened.overrides[1].id, original.id);
      expect(reopened.overrides[1].enabled, !original.enabled);
      reopened.dispose();
    });
    await t.pumpAndSettle();
    expect(pm.overrides[1].id, original.id);
    expect(pm.overrides[1].order, 1);
    expect(find.text('顺序已更新，请预览合并结果。'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(pm.overrides.every((e) => e.lastExecAt == null), isTrue);
    expect(t.takeException(), isNull);
  });
}
