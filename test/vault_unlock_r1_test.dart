import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/task13/panel.dart';
import 'package:thewyj_ui_prototype/task13/records.dart';
import 'package:thewyj_ui_prototype/task13/storage.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

void main() {
  for (final exists in [false, true]) {
    testWidgets(
      'Library gate / entered text, background, cancel and retry, existing $exists',
      (t) async {
        final dir = Directory.systemTemp.createTempSync(
          'meridian-unlock-test-',
        );
        final app = PrototypeState(
          preferencesStore: InMemoryUiPreferencesStore(),
        );
        final hub = SettingsHub(app, dir);
        final pass = token();
        hub.change({'language': 'zh', 'theme': 'light'});
        if (exists) {
          await t.runAsync(() async {
            await Vault.unlock(hub.file, pass);
          });
        }
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(1120, 820);
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          hub.dispose();
          app.dispose();
          t.view.reset();
          if (dir.parent.path == Directory.systemTemp.path &&
              dir.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('meridian-unlock-test-')) {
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
        Finder key(String id) => find.byKey(ValueKey(id));
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap(key('settings-go-2'));
        expect(find.byType(TextField), findsNWidgets(exists ? 1 : 2));
        for (final field in t.widgetList<TextField>(find.byType(TextField))) {
          expect(field.obscureText, isTrue);
          expect(field.enableIMEPersonalizedLearning, isFalse);
          expect(field.autocorrect, isFalse);
        }
        final input = key('vault-pass');
        String current() => t.widget<TextField>(input).controller!.text;
        await t.enterText(input, '😀' * 6);
        await tap(key('vault-submit'));
        expect(find.textContaining('请输入至少 12'), findsOneWidget);
        expect(hub.vault, isNull);
        await t.enterText(input, pass);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await t.pumpAndSettle();
        expect(current(), isEmpty);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await t.enterText(input, pass);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        expect(find.byType(TextField), findsNothing);
        await tap(key('settings-go-1'));
        expect(current(), isEmpty);
        await t.enterText(input, pass);
        t.view.physicalSize = const Size(340, 370);
        await t.pumpAndSettle();
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        t.view.physicalSize = const Size(390, 850);
        await t.pumpAndSettle();
        await tap(key('settings-go-2'));
        expect(current(), isEmpty);
        Future<void> submit() async {
          final action = t.widget<FilledButton>(key('vault-submit')).onPressed!;
          await t.runAsync(() async {
            action();
            expect(hub.working, isTrue);
            action();
            final timer = Stopwatch()..start();
            while (hub.working && timer.elapsed.inSeconds < 15) {
              await Future<void>.delayed(const Duration(milliseconds: 25));
            }
          });
          await t.pumpAndSettle();
          expect(hub.working, isFalse);
        }

        if (exists) {
          final bytes = hub.file.readAsBytesSync();
          await t.enterText(input, token());
          await submit();
          // UI-P2-12 / R1-UX-03: retain entered passphrase on unlock failure.
          expect(current(), isNotEmpty);
          expect(hub.vault, isNull);
          expect(hub.file.readAsBytesSync(), orderedEquals(bytes));
          expect(find.textContaining('无法解锁'), findsOneWidget);
        } else {
          await t.enterText(input, pass);
          await t.enterText(key('vault-repeat'), 'different');
          await tap(key('vault-submit'));
          expect(find.text('两次口令不一致。'), findsOneWidget);
          expect(hub.file.existsSync(), isFalse);
          await t.enterText(key('vault-repeat'), pass);
        }
        await t.enterText(input, pass);
        await submit();
        expect(hub.vault, isNotNull);
        expect(find.text('同步方式'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
}
