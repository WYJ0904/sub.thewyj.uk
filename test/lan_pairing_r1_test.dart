import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/lan_pairing_page.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/task13/lan.dart';
import 'package:thewyj_ui_prototype/task13/storage.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

void main() {
  for (final compact in [false, true]) {
    testWidgets(
      'Pairing UI / adapters, verification and revocation, compact $compact',
      (t) async {
        final dir = Directory.systemTemp.createTempSync('meridian-pair-ui-');
        final state = PrototypeState(
          preferencesStore: InMemoryUiPreferencesStore(),
        );
        final hub = SettingsHub(state, dir);
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(compact ? 360 : 1120, 860);
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          hub.dispose();
          state.dispose();
          t.view.reset();
          if (dir.parent.path == Directory.systemTemp.path &&
              dir.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('meridian-pair-ui-')) {
            dir.deleteSync(recursive: true);
          }
        });
        await t.runAsync(() async {
          hub.change({'language': 'zh'});
          await hub.unlock(token(), (id, code) => verifyLanPeer(hub, id, code));
        });
        final lan = hub.lan!;
        const sample = 'Z1a_b-98';
        Future<bool> request() => verifyLanPeer(hub, 'test-peer', sample);
        expect(await request(), isFalse);
        final options = <LanInterface>[];
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(
              compact ? MeridianColors.dark : MeridianColors.light,
            ),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: hub,
                builder: (_, _) => LanPairingPage(
                  hub: hub,
                  lan: lan,
                  english: false,
                  back: () {},
                  lock: () {},
                  interfaces: () async => options,
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        Future<void> tap(String text, {bool settle = true}) async {
          final f = find.text(text).last;
          await t.ensureVisible(f);
          await t.tap(f);
          if (settle) {
            await t.pumpAndSettle();
          } else {
            await t.pump();
            await t.pump(const Duration(milliseconds: 350));
          }
        }

        expect(
          t
              .widget<TextField>(find.byKey(const ValueKey('lan-pair')))
              .obscureText,
          isTrue,
        );
        await tap('生成配对码');
        expect(hub.status, contains('请先选择'));
        await tap('配对');
        expect(hub.status, contains('请先填写'));
        await tap('选择网卡');
        expect(hub.status, contains('未找到'));
        options.add(
          LanInterface(
            name: 'Test adapter',
            address: InternetAddress('192.168.1.10'),
            isVirtual: true,
          ),
        );
        await tap('选择网卡', settle: false);
        expect(find.textContaining('虚拟网卡'), findsOneWidget);
        await tap('Test adapter');
        expect(
          t
              .widget<TextField>(find.byKey(const ValueKey('lan-address')))
              .controller!
              .text,
          '192.168.1.10',
        );
        expect(lan.hosting, isFalse);
        final help = find.byKey(const ValueKey('lan-help'));
        await t.ensureVisible(help);
        await t.tap(help);
        await t.pumpAndSettle();
        expect(find.textContaining('指纹'), findsOneWidget);
        await t.tapAt(const Offset(2, 2));
        await t.pumpAndSettle();
        final first = request();
        await t.pumpAndSettle();
        expect(find.text(sample), findsOneWidget);
        expect(await request(), isFalse);
        await tap('取消');
        expect(await first, isFalse);
        final second = request();
        await t.pumpAndSettle();
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pumpAndSettle();
        expect(await second, isFalse);
        expect(find.text(sample), findsNothing);
        expect(await request(), isFalse);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await t.pumpAndSettle();
        final third = request();
        await t.pumpAndSettle();
        await t.pump(const Duration(seconds: 76));
        await t.pumpAndSettle();
        expect(await third, isFalse);
        final fourth = request();
        await t.pumpAndSettle();
        await tap('一致并授权');
        expect(await fourth, isTrue);
        expect(lan.peers, isEmpty);
        await t.runAsync(() async {
          await hub.vault!.metadata({
            'peers': {
              'test-peer': {'secret': token()},
            },
          });
        });
        hub.changed();
        await t.pumpAndSettle();
        expect(find.text('由对方发起同步'), findsOneWidget);
        await tap('解除绑定');
        await tap('取消');
        expect(lan.peers, contains('test-peer'));
        // Open in the real I/O zone so the subsequent vault write can finish.
        final remove = t.widget<TextButton>(
          find.widgetWithText(TextButton, '解除绑定'),
        );
        await t.runAsync(() async {
          remove.onPressed!();
        });
        await t.pumpAndSettle();
        await tap('解除绑定', settle: false);
        await t.runAsync(() async {
          final watch = Stopwatch()..start();
          while ((hub.working || hub.status != '授权已撤销。') &&
              watch.elapsed.inSeconds < 6) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
        });
        expect(hub.status, '授权已撤销。');
        expect(hub.working, isFalse);
        await t.pumpAndSettle();
        expect(lan.peers, isEmpty);
        expect(lan.hosting, isFalse);
        expect(hub.target, isNull);
        await t.pumpWidget(const SizedBox());
        expect(await request(), isFalse);
        expect(t.takeException(), isNull);
      },
    );
  }
}
