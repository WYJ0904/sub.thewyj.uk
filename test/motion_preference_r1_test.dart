import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';
import 'package:thewyj_ui_prototype/widgets/home_controls.dart';

void main() {
  for (final tier in MotionPreference.values) {
    test(
      'Settings reload restores ${tier.name}, preserving stricter off preference',
      () {
        final dir = Directory.systemTemp.createTempSync('meridian-p20-motion-');
        PrototypeState create() =>
            PrototypeState(preferencesStore: InMemoryUiPreferencesStore());
        final a = create(), first = SettingsHub(a, dir);
        first.change({'motion': tier.storageValue});
        expect(a.motionPreference, tier);
        expect(a.globeStateMachine.inAppReducedMotion, tier.isReducedOrOff);
        first.dispose();
        a.dispose();
        final b = create(), second = SettingsHub(b, dir);
        expect(b.motionPreference, tier);
        if (tier.isOff) {
          b.setReducedMotion(true);
          expect(b.motionPreference, MotionPreference.off);
          b.setReducedMotion(false);
          expect(second.prefs['motion'], 'full');
          b.setMotionPreference(MotionPreference.off);
          expect(second.prefs['motion'], 'off');
        }
        second.dispose();
        b.dispose();
        final c = create(),
            third = SettingsHub(c, dir, cliReducedMotionOverride: true);
        expect(
          c.motionPreference,
          tier.isOff ? MotionPreference.off : MotionPreference.reduced,
        );
        expect(third.prefs['motion'], tier.storageValue);
        third.dispose();
        c.dispose();
        if (dir.parent.path == Directory.systemTemp.path &&
            dir.path
                .split(Platform.pathSeparator)
                .last
                .startsWith('meridian-p20-motion-')) {
          dir.deleteSync(recursive: true);
        }
      },
    );
  }
  testWidgets(
    'Full moves, reduced fades without moving, off settles immediately with feedback visible',
    (t) async {
      Future<void> show(MotionPreference level, int index) async {
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(MeridianColors.light),
            home: Scaffold(
              body: MeridianMotionScope(
                level: level,
                child: MediaQuery(
                  data: MediaQueryData(disableAnimations: level.isReducedOrOff),
                  child: MeridianPanelMotion(
                    view: index,
                    child: Column(
                      children: [
                        const Text('正在处理'),
                        AccessRow(
                          label: '载入',
                          icon: Icons.sync,
                          value: false,
                          pending: true,
                          onTap: null,
                        ),
                        TextButton(onPressed: () {}, child: const Text('重试')),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      final panel = find.byType(MeridianPanelMotion);
      double opacity() => t
          .widget<FadeTransition>(
            find
                .descendant(of: panel, matching: find.byType(FadeTransition))
                .first,
          )
          .opacity
          .value;
      for (final level in MotionPreference.values) {
        await show(level, 0);
        await t.pump(const Duration(milliseconds: 220));
        final start = t.getTopLeft(find.text('正在处理')).dy;
        await show(level, 1);
        await t.pump(const Duration(milliseconds: 50));
        if (level == MotionPreference.full) {
          expect(t.getTopLeft(find.text('正在处理')).dy, greaterThan(start));
        } else {
          expect(t.getTopLeft(find.text('正在处理')).dy, start);
        }
        if (level.isOff) {
          expect(opacity(), 1);
        } else {
          expect(opacity(), lessThan(1));
        }
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);
        await t.pump(const Duration(milliseconds: 200));
        expect(opacity(), 1);
      }
      expect(t.takeException(), isNull);
    },
  );
}
