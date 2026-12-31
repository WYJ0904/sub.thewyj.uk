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
  for (final mobile in [true, false]) {
    testWidgets(
      'Local library / scope, confirmations, safe save and back, compact $mobile',
      (t) async {
        final dir = Directory.systemTemp.createTempSync('meridian-library-ui-');
        final state = PrototypeState(
          preferencesStore: InMemoryUiPreferencesStore(),
        );
        final hub = SettingsHub(state, dir);
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(mobile ? 360 : 1160, 880);
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          hub.dispose();
          state.dispose();
          t.view.reset();
          if (dir.parent.path == Directory.systemTemp.path &&
              dir.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('meridian-library-ui-')) {
            dir.deleteSync(recursive: true);
          }
        });
        const url = 'https://demo.invalid/controlled';
        await t.runAsync(() async {
          hub.change({'language': 'zh', 'theme': 'light'});
          await hub.unlock(token(), (_, _) async => false);
          await hub.vault!.edit([
            (Kind.selection, 'group', {'name': 'Manual', 'node': 'Sample'}),
            (Kind.resource, 'text', {'name': 'demo.txt', 'bytes': 'YWJj'}),
            (
              Kind.subscription,
              'remote',
              {
                'name': 'Remote',
                'url': url,
                'yaml': 'proxies: []\nrules: [MATCH]',
              },
            ),
            (Kind.setting, 'theme', {'value': 'dark'}),
          ]);
        });
        final vault = hub.vault!;
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(
              mobile ? MeridianColors.dark : MeridianColors.light,
            ),
            home: Scaffold(body: ControlPanel(hub)),
          ),
        );
        await t.pumpAndSettle();
        Future<void> press(Finder target) async {
          await t.ensureVisible(target);
          await t.tap(target);
          await t.pumpAndSettle();
        }

        Future<void> tap(String name) => press(find.text(name).last);
        Future<void> open(String key) async {
          final f = find.byKey(ValueKey('library-$key'));
          await t.ensureVisible(f);
          final w = t.widget<InkWell>(f);
          await t.runAsync(() async {
            w.onTap!();
          });
          await t.pumpAndSettle();
        }

        Future<void> commit(String name, String expected) async {
          hub.status = '';
          final f = find.text(name).last;
          await t.ensureVisible(f);
          await t.tap(f);
          await t.pump();
          await t.runAsync(() async {
            final timer = Stopwatch()..start();
            while ((hub.status.isEmpty || hub.working) &&
                timer.elapsed.inSeconds < 6) {
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
          });
          expect(hub.status, contains(expected));
          await t.pumpAndSettle();
        }

        await tap(mobile ? '跨设备同步' : '备份与恢复');
        await press(
          mobile
              ? find.byKey(const ValueKey('sync-link-8'))
              : find.textContaining('查看资料库'),
        );
        expect(find.textContaining('共 4 项'), findsOneWidget);
        expect(find.text('仅本机'), findsOneWidget);
        await open('subscription:remote');
        expect(find.text(url), findsNothing);
        expect(find.text('应用到本机'), findsNothing);
        await tap('查看原文');
        expect(find.text(url), findsOneWidget);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pumpAndSettle();
        expect(find.text(url), findsNothing);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tap('取消');
        await open('selection:group');
        expect(find.text('应用到本机'), findsNothing);
        await tap('移除');
        await tap('取消');
        expect(vault.items['selection:group']!.deleted, isFalse);
        await open('setting:theme');
        await t.runAsync(() async {
          await vault.put(Kind.setting, 'theme', {'value': 'system'});
        });
        await commit('应用到本机', '请重新核对');
        expect(hub.prefs['theme'], 'light');
        await open('setting:theme');
        await commit('应用到本机', '已应用');
        expect(hub.prefs['theme'], 'system');
        final target = File('${dir.path}/copy.txt');
        for (final exists in [false, true]) {
          await open('resource:text');
          await t.enterText(
            find.byKey(const ValueKey('library-save-path')),
            target.path,
          );
          await commit('另存资源', exists ? '无法读写' : '已保存资源');
          expect(target.readAsStringSync(), exists ? 'keep' : 'abc');
          target.writeAsStringSync('keep');
        }
        await open('resource:text');
        await tap('移除');
        await commit('确认移除', '已从资料库移除');
        expect(vault.items['resource:text']!.deleted, isTrue);
        expect(target.readAsStringSync(), 'keep');
        expect(
          find.byKey(const ValueKey('library-resource:text')),
          findsNothing,
        );
        await press(find.byTooltip('返回'));
        expect(find.text(mobile ? '跨设备同步' : '备份与恢复'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
}
