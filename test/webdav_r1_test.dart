import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/task13/dav.dart';
import 'package:thewyj_ui_prototype/task13/panel.dart';
import 'package:thewyj_ui_prototype/task13/storage.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

void main() {
  for (final compact in [true, false]) {
    testWidgets(
      'WebDAV form / validation, session, target isolation and lock, compact $compact',
      (t) async {
        final dir = Directory.systemTemp.createTempSync('meridian-dav-ui-');
        final app = PrototypeState(
          preferencesStore: InMemoryUiPreferencesStore(),
        );
        final hub = SettingsHub(app, dir);
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(compact ? 360 : 1120, 820);
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          hub.dispose();
          app.dispose();
          t.view.reset();
          if (dir.parent.path == Directory.systemTemp.path &&
              dir.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('meridian-dav-ui-')) {
            dir.deleteSync(recursive: true);
          }
        });
        await t.runAsync(() async {
          hub.change({'language': 'zh'});
          await hub.unlock(token(), (_, _) async => false);
        });
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(
              compact ? MeridianColors.dark : MeridianColors.light,
            ),
            home: Scaffold(body: ControlPanel(hub)),
          ),
        );
        await t.pumpAndSettle();
        Future<void> press(Finder f) async {
          await t.ensureVisible(f);
          await t.tap(f);
          await t.pumpAndSettle();
        }

        Future<void> tap(String label) => press(find.text(label).last);
        Finder field(String id) => find.byKey(ValueKey('dav-$id'));
        Future<void> type(String id, String s) async {
          await t.ensureVisible(field(id));
          await t.enterText(field(id), s);
          await t.pumpAndSettle();
        }

        await tap('跨设备同步');
        await tap('WebDAV');
        expect(hub.cloud, isNull);
        expect(find.text('立即同步'), findsNothing);
        expect(t.widget<TextField>(field('phrase')).obscureText, isTrue);
        expect(t.widget<TextField>(field('password')).obscureText, isTrue);
        final help = find.byKey(const ValueKey('dav-help'));
        await t.ensureVisible(help);
        await t.tap(help);
        await t.pumpAndSettle();
        expect(find.textContaining('只检查服务器'), findsOneWidget);
        await t.tapAt(const Offset(2, 2));
        await t.pumpAndSettle();
        await type('url', 'http://example.invalid/');
        await tap('测试连接');
        expect(find.textContaining('请输入 HTTPS'), findsOneWidget);
        await type('url', 'https://example.invalid/');
        await type('folder', 'sync');
        await type('user', 'fixture');
        await type('password', token());
        await type('phrase', 'short');
        await tap('测试连接');
        expect(find.textContaining('至少需要 12'), findsOneWidget);
        await type('phrase', token());
        await type('folder', 'bad//path');
        await tap('测试连接');
        expect(hub.status, contains('同步目录格式'));
        expect(hub.cloud, isNull);
        expect(hub.history, isEmpty);
        await type('folder', 'sync');
        // Only the in-memory session state is seeded. No remote request in a widget test.
        final client = WebDav(
          hub.vault!,
          Uri.parse('https://example.invalid/'),
          'sync',
          'fixture',
          token(),
          token(),
        );
        for (final key in ['url', 'folder', 'user', 'password', 'phrase']) {
          hub.cloud = client;
          hub.target = compact ? 'dav' : 'peer';
          hub.schedule(5);
          await t.pumpAndSettle();
          expect(find.text('立即同步'), findsOneWidget);
          await type(key, 'edited-$key');
          expect(hub.cloud, isNull);
          expect(hub.target, compact ? isNull : equals('peer'));
          expect(hub.timer?.isActive ?? false, !compact);
          expect(find.text('立即同步'), findsNothing);
          hub.schedule(0);
        }
        final pwd = t.widget<TextField>(field('password')).controller!;
        final phrase = t.widget<TextField>(field('phrase')).controller!;
        expect(pwd.text, isNotEmpty);
        expect(phrase.text, isNotEmpty);
        await t.drag(find.byType(ListView).last, const Offset(0, 750));
        await t.pumpAndSettle();
        await press(find.byTooltip('锁定'));
        expect(pwd.text, isEmpty);
        expect(phrase.text, isEmpty);
        expect(hub.vault, isNull);
        expect(hub.cloud, isNull);
        expect(hub.target, isNull);
        expect(t.takeException(), isNull);
      },
    );
  }
}
