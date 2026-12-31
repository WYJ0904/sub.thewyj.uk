import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/settings_overview.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

void main() {
  for (final width in [320.0, 1140.0]) {
    testWidgets(
      'Settings $width / mode, theme, language, motion and independent storage',
      (t) async {
        final dir = Directory.systemTemp.createTempSync('meridian-p20-test-');
        t.view.physicalSize = Size(width, 850);
        t.view.devicePixelRatio = 1;
        final app = PrototypeState(
          preferencesStore: InMemoryUiPreferencesStore(),
          initialUiMode: UiMode.pro,
        );
        final hub = SettingsHub(app, dir, android: width < 500);
        hub.change({'language': 'zh', 'mode': 'pro', 'theme': 'light'});
        final pages = <int>[];
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          hub.dispose();
          app.dispose();
          t.view.reset();
          if (dir.parent.path == Directory.systemTemp.path &&
              dir.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('meridian-p20-test-')) {
            dir.deleteSync(recursive: true);
          }
        });
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(MeridianColors.light),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: hub,
                builder: (context, _) => SettingsOverview(
                  hub: hub,
                  english: hub.prefs['language'] == 'en',
                  navigate: pages.add,
                  lock: () {},
                ),
              ),
            ),
          ),
        );
        Future<void> choose(String id, String label) async {
          await t.tap(find.byKey(ValueKey('setting-$id')));
          await t.pumpAndSettle();
          await t.tap(find.widgetWithText(CheckedPopupMenuItem<String>, label));
          await t.pumpAndSettle();
        }

        await t.tap(find.byKey(const ValueKey('setting-simple')));
        await t.pumpAndSettle();
        expect(app.uiMode, UiMode.simple);
        await choose('theme', '深色');
        expect(app.themeMode, ThemeMode.dark);
        await choose('motion', '减少');
        expect(app.reducedMotionOverride, isTrue);
        await choose('language', 'English');
        expect(find.text('Settings'), findsOneWidget);
        for (final page in [5, 6, 1, 2, 7]) {
          final target = find.byKey(ValueKey('settings-go-$page'));
          await t.ensureVisible(target);
          await t.tap(target);
          await t.pumpAndSettle();
        }
        expect(pages, [5, 6, 1, 2, 7]);
        expect(t.takeException(), isNull);
        final other = PrototypeState(
          preferencesStore: InMemoryUiPreferencesStore(),
        );
        final restored = SettingsHub(other, dir, android: width < 500);
        expect(other.themeMode, ThemeMode.dark);
        expect(other.uiMode, UiMode.simple);
        expect(restored.prefs['language'], 'en');
        expect(other.reducedMotionOverride, isTrue);
        restored.dispose();
        other.dispose();
      },
    );
  }
}
