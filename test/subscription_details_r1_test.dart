import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/screens/subscription_details.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

void main() {
  const testUrl = 'https://example.invalid/review';
  Future<ProfileManager> open(
    WidgetTester t, {
    bool remote = true,
    bool narrow = false,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = narrow ? const Size(360, 780) : const Size(1120, 860);
    addTearDown(t.view.reset);
    late ProfileManager pm;
    late Directory directory;
    await t.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('meridian_details_r1_');
      pm = ProfileManager(
        storageDir: directory.path,
        enableAutoUpdateTimer: false,
      );
      await pm.initialize();
      final profile = await pm.importFromText(
        text: 'mode: rule\nproxies: []\nproxy-groups: []\nrules:\n  - MATCH,DIRECT\n',
        name: '测试配置',
        forceSourceType: remote
            ? SubscriptionSourceType.remoteUrl
            : SubscriptionSourceType.pastedText,
      );
      if (remote) {
        await pm.editProfileMetadata(
          id: profile.id,
          url: testUrl,
          autoUpdate: true,
          updateIntervalMinutes: 30,
        );
      }
    });
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() async {
        await pm.waitForIdle();
        pm.dispose();
        if (directory.existsSync() &&
            directory.parent.path == Directory.systemTemp.path &&
            directory.path
                .split(Platform.pathSeparator)
                .last
                .startsWith('meridian_details_r1_')) {
          await directory.delete(recursive: true);
        }
      });
    });
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(
          narrow ? MeridianColors.dark : MeridianColors.light,
        ),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  showSubscriptionDetails(ctx, pm, pm.activeProfile!),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开'));
    await t.pumpAndSettle();
    return pm;
  }

  testWidgets(
    'Bundled flags preserve name, selection, IME and screen reader text',
    (t) async {
      await t.runAsync(() async {
        await EmojiRenderer.initialize();
      });
      final pm = await open(t, remote: false);
      final field = find.byKey(const ValueKey('名称'));
      final edit = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      const name = '🇹🇼🇭🇰🇲🇴名称';
      await t.enterText(field, name);
      await t.pumpAndSettle();
      final controller = t.widget<EditableText>(edit).controller;
      final icons = find.descendant(
        of: field,
        matching: find.byType(FlagIconWidget),
      );
      expect(t.widgetList<FlagIconWidget>(icons).map((icon) => icon.code), [
        'TW',
        'HK',
        'MO',
      ]);
      expect(find.semantics.byValue(name), findsOne);
      controller.selection = const TextSelection.collapsed(offset: 8);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      expect(controller.selection.extentOffset, 12);
      await t.sendKeyEvent(LogicalKeyboardKey.backspace);
      await t.pump();
      expect(controller.text, '🇹🇼🇭🇰名称');
      expect(controller.selection.extentOffset, 8);
      controller.value = const TextEditingValue(
        text: name,
        selection: TextSelection.collapsed(offset: 14),
        composing: TextRange(start: 12, end: 14),
      );
      await t.pump();
      expect(icons, findsNWidgets(3));
      expect(controller.value.composing.textInside(controller.text), '名称');
      expect(find.semantics.byValue(name), findsOne);
      expect(pm.activeProfile!.name, '测试配置');
      controller.clearComposing();
      await t.pump();
      await t.runAsync(() async {
        final save =
            t
                    .widget<FilledButton>(
                      find.widgetWithText(FilledButton, '保存'),
                    )
                    .onPressed!
                as Future<void> Function();
        await save();
      });
      await t.pumpAndSettle();
      expect(pm.activeProfile!.name, name);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Masked by default, hiding on background and cancel restores the saved profile',
    (t) async {
      final pm = await open(t);
      final address = find.descendant(
        of: find.byKey(const ValueKey('订阅地址')),
        matching: find.byType(EditableText),
      );
      expect(t.widget<EditableText>(address).obscureText, isTrue);
      await t.tap(find.byTooltip('显示订阅地址'));
      await t.pumpAndSettle();
      expect(t.widget<EditableText>(address).obscureText, isFalse);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(t.widget<EditableText>(address).obscureText, isTrue);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.enterText(find.byKey(const ValueKey('名称')), '草稿');
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(find.text('放弃修改'), findsOneWidget);
      await t.tap(find.text('继续编辑'));
      await t.pumpAndSettle();
      expect(find.text('草稿'), findsOneWidget);
      await t.tap(find.byTooltip('关闭'));
      await t.pumpAndSettle();
      await t.tap(find.text('放弃修改'));
      await t.pumpAndSettle();
      expect(pm.activeProfile!.name, '测试配置');
      expect(pm.activeProfile!.url, testUrl);
    },
  );
  testWidgets(
    'Invalid input cannot be committed, successful changes use real isolated manager',
    (t) async {
      final pm = await open(t);
      await t.enterText(find.byKey(const ValueKey('订阅地址')), 'not-a-url');
      await t.tap(find.text('保存'));
      await t.pumpAndSettle();
      expect(find.textContaining('HTTPS'), findsOneWidget);
      expect(pm.activeProfile!.url, testUrl);
      await t.enterText(find.byKey(const ValueKey('订阅地址')), testUrl);
      await t.enterText(find.byKey(const ValueKey('更新间隔')), '0');
      await t.tap(find.text('保存'));
      await t.pumpAndSettle();
      expect(find.textContaining('大于 0'), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('更新间隔')), '60');
      await t.tap(find.text('高级设置'));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('请求超时')), '2');
      await t.tap(find.text('保存'));
      await t.pumpAndSettle();
      expect(find.textContaining('120 秒'), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('请求超时')), '20');
      await t.enterText(find.byKey(const ValueKey('名称')), '新名称');
      await t.runAsync(() async {
        final save =
            t
                    .widget<FilledButton>(
                      find.widgetWithText(FilledButton, '保存'),
                    )
                    .onPressed!
                as Future<void> Function();
        await save();
      });
      await t.pumpAndSettle();
      expect(pm.activeProfile!.name, '新名称');
      expect(pm.activeProfile!.timeoutSeconds, 20);
      expect(pm.activeProfile!.updateIntervalMinutes, 60);
      expect(find.text('订阅详情'), findsNothing);
    },
  );
  testWidgets('Compact keyboard, remote-only options and local metadata', (
    t,
  ) async {
    await open(t, narrow: true, remote: false);
    expect(find.text('配置详情'), findsOneWidget);
    expect(find.text('订阅地址'), findsNothing);
    expect(find.text('定时自动更新'), findsNothing);
    t.view.viewInsets = const FakeViewPadding(bottom: 300);
    await t.pumpAndSettle();
    expect(find.text('保存').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
