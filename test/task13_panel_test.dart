import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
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
  for (final small in [false, true]) {
    testWidgets(
      'settings, backup, LAN and DAV · ${small ? "compact" : "desktop"}',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('task13-widget');
        final app = PrototypeState(
          initialUiMode: small ? UiMode.simple : UiMode.pro,
          preferencesStore: InMemoryUiPreferencesStore(),
        );
        final hub = SettingsHub(app, dir, android: small);
        final key = GlobalKey();
        addTearDown(() {
          hub.dispose();
          app.dispose();
          dir.deleteSync(recursive: true);
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = small
            ? const Size(360, 800)
            : const Size(890, 820);
        final font = File('C:/Windows/Fonts/msyh.ttc');
        await tester.runAsync(() async {
          if (font.existsSync()) {
            final loader = FontLoader('TestUI')
              ..addFont(
                Future.value(ByteData.sublistView(font.readAsBytesSync())),
              );
            await loader.load();
          }
          final icons = FontLoader('MaterialIcons')
            ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
          await icons.load();
          hub.change({'language': 'zh'});
          await hub.unlock(token(), (_, _) async => false);
          await hub.collect({Kind.setting});
          expect(hub.vault!.items.containsKey('setting:mode'), isFalse);
          expect(hub.vault!.items.containsKey('setting:theme'), isTrue);
        });
        final theme = buildMeridianTheme(
          small ? MeridianColors.dark : MeridianColors.light,
        );
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'TestUI'),
            ),
            home: RepaintBoundary(
              key: key,
              child: Scaffold(body: ControlPanel(hub)),
            ),
          ),
        );
        Future<void> snap(String screen) async {
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          if (Platform.environment['CAPTURE_UI'] != '1') return;
          await tester.runAsync(() async {
            final image =
                await (key.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage(pixelRatio: 1.5);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            Directory('evidence').createSync();
            File('evidence/${small ? "compact" : "desktop"}-$screen.png')
                .writeAsBytesSync(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        Future<void> tap(String label) async {
          await tester.ensureVisible(find.text(label));
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }

        Future<void> back() async {
          await tester.tap(find.byTooltip('返回'));
          await tester.pumpAndSettle();
        }

        await snap('settings');
        await tap('备份与恢复');
        await snap('backup');
        await back();
        await tap('跨设备同步');
        await snap('sync');
        await tap('局域网配对');
        await snap('pair');
        await back();
        await tap('WebDAV');
        await snap('dav');
        await back();
        await back();
        await tap('节点与流量');
        await back();
        await tap('本机与启动');
        await back();
        await tap('版本与开源许可');
        await back();
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
