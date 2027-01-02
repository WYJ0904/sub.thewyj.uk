import 'dart:io';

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
  testWidgets(
    'Backup / export isolated file, preview, cancel and selectively restore',
    (t) async {
      final dir = Directory.systemTemp.createTempSync('meridian-backup-ui-');
      final app = PrototypeState(
        preferencesStore: InMemoryUiPreferencesStore(),
      );
      final hub = SettingsHub(app, dir);
      final out = File('${dir.path}/fixture.wyj');
      final pass = token();
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1120, 970);
      addTearDown(() async {
        await t.pumpWidget(const SizedBox());
        hub.dispose();
        app.dispose();
        t.view.reset();
        if (dir.parent.path == Directory.systemTemp.path &&
            dir.path
                .split(Platform.pathSeparator)
                .last
                .startsWith('meridian-backup-ui-')) {
          dir.deleteSync(recursive: true);
        }
      });
      await t.runAsync(() async {
        hub.change({'language': 'zh'});
        await hub.unlock(token(), (_, _) async => false);
        await hub.vault!.put(Kind.favorite, 'sample', {'name': '测试收藏'});
      });
      await t.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.light),
          home: Scaffold(body: ControlPanel(hub)),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(String label) async {
        final f = find.text(label).last;
        await t.ensureVisible(f);
        await t.tap(f);
        await t.pump();
        await t.pump(const Duration(milliseconds: 320));
      }

      Future<void> start(String action) async {
        final f = find
            .ancestor(
              of: find.text(action),
              matching: find.bySubtype<ButtonStyleButton>(),
            )
            .first;
        final button = t.widget<ButtonStyleButton>(f);
        expect(button.onPressed, isNotNull);
        await t.runAsync(() async {
          button.onPressed!();
        });
        await t.pump();
        await t.pump(const Duration(milliseconds: 280));
      }

      Future<void> waitForTask() async {
        await t.runAsync(() async {
          final stopwatch = Stopwatch()..start();
          while (hub.working && stopwatch.elapsed.inSeconds < 15) {
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
        });
        expect(hub.working, isFalse);
        await t.pumpAndSettle();
      }

      await tap('备份与恢复');
      await t.pumpAndSettle();
      await tap('取消全选');
      await tap('收藏节点');
      await t.enterText(find.byKey(const ValueKey('backup-path')), out.path);
      final input = find.byKey(const ValueKey('backup-passphrase'));
      await t.enterText(input, pass);
      expect(t.widget<TextField>(input).obscureText, isTrue);
      await start('加密导出');
      await tap('确认导出');
      await waitForTask();
      expect(out.existsSync(), isTrue);
      expect(t.widget<TextField>(input).controller!.text, isEmpty);
      await t.runAsync(() async {
        final list = await Vault.preview(await out.readAsBytes(), pass);
        expect(list.single.kind, Kind.favorite);
        await hub.vault!.put(Kind.favorite, 'sample', {'name': '本机修改'});
      });
      await t.enterText(input, token());
      await start('预览恢复');
      await waitForTask();
      expect(find.textContaining('无法打开备份'), findsOneWidget);
      // UI-P2-12 / R1-UX-03: retain entered passphrase on preview/restore failure.
      expect(t.widget<TextField>(input).controller!.text, isNotEmpty);
      await t.enterText(input, pass);
      await start('预览恢复');
      await waitForTask();
      expect(find.textContaining('尚未恢复'), findsOneWidget);
      await tap('收藏节点 · 测试收藏');
      await start('恢复已选 (1)');
      await tap('取消');
      await waitForTask();
      expect(hub.vault!.items.values.single.value!['name'], '本机修改');
      await start('恢复已选 (1)');
      await tap('确认恢复');
      await waitForTask();
      expect(hub.vault!.items.values.single.value!['name'], '测试收藏');
      expect(find.text('上次快照'), findsOneWidget);
      await start('上次快照');
      await waitForTask();
      expect(find.text('收藏节点 · 本机修改'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Backup / create, lock and reopen a temporary vault on a narrow screen',
    (t) async {
      final dir = Directory.systemTemp.createTempSync('meridian-backup-lock-');
      final app = PrototypeState(
        preferencesStore: InMemoryUiPreferencesStore(),
      );
      final hub = SettingsHub(app, dir, android: true);
      hub.change({'language': 'zh'});
      final pass = token();
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 800);
      addTearDown(() async {
        await t.pumpWidget(const SizedBox());
        hub.dispose();
        app.dispose();
        t.view.reset();
        if (dir.parent.path == Directory.systemTemp.path &&
            dir.path
                .split(Platform.pathSeparator)
                .last
                .startsWith('meridian-backup-lock-')) {
          dir.deleteSync(recursive: true);
        }
      });
      await t.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.dark),
          home: Scaffold(body: ControlPanel(hub)),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('备份与恢复'));
      await t.pumpAndSettle();
      expect(find.text('创建本机加密资料库'), findsOneWidget);
      for (final field in t.widgetList<TextField>(find.byType(TextField))) {
        expect(field.obscureText, isTrue);
      }
      Future<void> action(VoidCallback callback) async {
        await t.runAsync(() async {
          callback();
          final watch = Stopwatch()..start();
          while (hub.working && watch.elapsed.inSeconds < 15) {
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
        });
        await t.pumpAndSettle();
        expect(hub.working, isFalse);
      }

      await t.enterText(find.byType(TextField).first, pass);
      await t.enterText(find.byType(TextField).last, 'mismatch');
      await action(
        t.widget<FilledButton>(find.bySubtype<FilledButton>().first).onPressed!,
      );
      expect(hub.vault, isNull);
      expect(find.text('两次口令不一致。'), findsOneWidget);
      await t.enterText(find.byType(TextField).last, pass);
      await action(
        t.widget<FilledButton>(find.bySubtype<FilledButton>().first).onPressed!,
      );
      expect(find.text('备份范围'), findsOneWidget);
      await action(
        t
            .widget<IconButton>(
              find.byWidgetPredicate(
                (w) => w is IconButton && w.tooltip == '锁定',
              ),
            )
            .onPressed!,
      );
      expect(hub.vault, isNull);
      expect(find.text('解锁本机资料库'), findsOneWidget);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await t.enterText(find.byType(TextField), pass);
      await action(
        t.widget<FilledButton>(find.bySubtype<FilledButton>().first).onPressed!,
      );
      expect(hub.vault, isNotNull);
      expect(find.text('备份范围'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
