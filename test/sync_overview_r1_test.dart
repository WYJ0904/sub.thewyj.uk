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
  for (final keep in [true, false]) {
    testWidgets(
      'Sync overview / disclosure, cancel, resolve, no automatic transfer, keep local $keep',
      (t) async {
        final dir = Directory.systemTemp.createTempSync('meridian-sync-ui-');
        final state = PrototypeState(
          preferencesStore: InMemoryUiPreferencesStore(),
        );
        final hub = SettingsHub(state, dir);
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(keep ? 360 : 1120, 860);
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          hub.dispose();
          state.dispose();
          t.view.reset();
          if (dir.parent.path == Directory.systemTemp.path &&
              dir.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('meridian-sync-ui-')) {
            dir.deleteSync(recursive: true);
          }
        });
        await t.runAsync(() async {
          hub.change({'language': 'zh'});
          await hub.unlock(token(), (_, _) async => false);
          final other = await Vault.unlock(
            File('${dir.path}/peer.wyj'),
            token(),
          );
          await other.put(Kind.setting, 'theme', {'value': 'dark'});
          await hub.vault!.put(Kind.setting, 'theme', {'value': 'light'});
          await hub.vault!.merge(other.delta(hub.vault!.summary));
        });
        final local = hub.vault!;
        final initial = state.themeMode;
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(MeridianColors.light),
            home: Scaffold(body: ControlPanel(hub)),
          ),
        );
        await t.pumpAndSettle();
        Future<void> press(String title) async {
          final target = find.text(title).last;
          await t.ensureVisible(target);
          await t.tap(target);
          await t.pumpAndSettle();
        }

        await press('跨设备同步');
        expect(find.text('立即同步'), findsNothing);
        expect(find.text('两端内容不同'), findsOneWidget);
        expect(hub.target, isNull);
        expect(hub.timer, isNull);
        await press('对比与选择');
        expect(find.text('采用对端'), findsNothing);
        await press('查看副本');
        expect(find.text('浅色'), findsOneWidget);
        expect(find.text('深色'), findsOneWidget);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pumpAndSettle();
        expect(find.text('浅色'), findsNothing);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await press('取消');
        expect(local.pending.length, 1);
        final view = t.widget<InkWell>(
          find.byKey(const ValueKey('sync-compare-setting:theme')),
        );
        await t.runAsync(() async {
          view.onTap!();
        });
        await t.pumpAndSettle();
        await press('查看副本');
        await press(keep ? '保留本机' : '采用对端');
        await t.runAsync(() async {
          final watch = Stopwatch()..start();
          while ((hub.status.isEmpty || hub.working) &&
              watch.elapsed.inSeconds < 6) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
        });
        await t.pumpAndSettle();
        expect(hub.status, '已处理，请再次同步。');
        expect(local.pending, isEmpty);
        expect(
          local.items['setting:theme']!.value!['value'],
          keep ? 'light' : 'dark',
        );
        expect(state.themeMode, initial);
        expect(hub.history, isEmpty);
        expect(t.takeException(), isNull);
      },
    );
  }
}
