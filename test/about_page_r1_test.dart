import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:flutter/services.dart' show rootBundle, CachingAssetBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/about_page.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/task13/panel.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';
import 'package:thewyj_ui_prototype/widgets/meridian_logo.dart';

class _RetryBundle extends CachingAssetBundle {
  bool missing = true;
  late final ByteData notices;
  @override
  Future<ByteData> load(String key) async {
    if (key == 'NOTICES.Z' && missing) {
      throw StateError('Test asset unavailable');
    }
    if (key == 'NOTICES.Z') return notices;
    return rootBundle.load(key);
  }
}

void main() {
  test(
    'About / identifiers match the checked-in manifest and Android application',
    () {
      expect(
        File('pubspec.yaml').readAsLinesSync(),
        contains('version: $meridianVersion'),
      );
      expect(
        File('android/app/build.gradle.kts').readAsStringSync(),
        contains('applicationId = "sub.thewyj.uk.meridian"'),
      );
    },
  );
  for (final mobile in [true, false]) {
    testWidgets(
      'About / credits, registry, original documents and back, compact $mobile',
      (t) async {
        final dir = Directory.systemTemp.createTempSync('meridian-about-ui-');
        final app = PrototypeState(
          preferencesStore: InMemoryUiPreferencesStore(),
        );
        final hub = SettingsHub(app, dir);
        hub.change({'language': 'zh'});
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(mobile ? 360 : 1120, 880);
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          hub.dispose();
          app.dispose();
          t.view.reset();
          LicenseRegistry.reset();
          if (dir.parent.path == Directory.systemTemp.path &&
              dir.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('meridian-about-ui-')) {
            dir.deleteSync(recursive: true);
          }
        });
        LicenseRegistry.reset();
        LicenseRegistry.addLicense(() async* {
          yield const LicenseEntryWithLineBreaks([
            'sample-library',
          ], 'first notice');
          yield const LicenseEntryWithLineBreaks([
            'sample-library',
            'sample-two',
          ], 'shared notice');
        });
        const files = {
          '第三方资源署名原文': 'ATTRIBUTION.txt',
          'Twemoji · CC BY 4.0': 'TWEMOJI-LICENSE-GRAPHICS-CC-BY-4.0.txt',
          'Twemoji · MIT': 'TWEMOJI-LICENSE-MIT.txt',
          'flag-icons · MIT': 'FLAG-ICONS-LICENSE-MIT.txt',
          'JetBrains Mono · SIL OFL 1.1': 'JETBRAINS-MONO-OFL-1.1.txt',
          'GeoNames · CC BY 4.0': 'NODE_COUNTRY_CODES.txt',
        };
        final texts = <String, String>{};
        await t.runAsync(() async {
          for (final entry in files.entries) {
            texts[entry.key] = await rootBundle.loadString(
              'assets/emoji/licenses/${entry.value}',
            );
          }
        });
        final bundle = _RetryBundle();
        await t.runAsync(() async {
          bundle.notices = await rootBundle.load('NOTICES.Z');
        });
        await t.pumpWidget(
          MaterialApp(
            builder: (_, child) =>
                DefaultAssetBundle(bundle: bundle, child: child!),
            theme: buildMeridianTheme(
              mobile ? MeridianColors.dark : MeridianColors.light,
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

        await press(find.byKey(const ValueKey('settings-go-7')));
        expect(find.byType(MeridianLogo), findsOneWidget);
        expect(find.text(meridianVersion), findsOneWidget);
        expect(find.text('sub.thewyj.uk.meridian'), findsOneWidget);
        expect(hub.vault, isNull);
        await press(find.byKey(const ValueKey('about-assets')));
        for (final entry in texts.entries) {
          await press(find.byKey(ValueKey('notice-${entry.key}')));
          expect(find.text(entry.value), findsOneWidget);
          await press(find.byTooltip('返回列表'));
        }
        await press(find.byTooltip('关闭'));
        await press(find.byKey(const ValueKey('about-packages')));
        expect(find.text('加载失败，点击重试'), findsOneWidget);
        bundle.missing = false;
        await t.tap(find.text('加载失败，点击重试'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 350));
        await t.pumpAndSettle(
          const Duration(milliseconds: 50),
          EnginePhase.sendSemanticsUpdate,
          const Duration(seconds: 3),
        );
        expect(find.text('加载失败，点击重试'), findsNothing);
        expect(find.text('sample-library'), findsOneWidget);
        await press(find.byKey(const ValueKey('notice-sample-library')));
        expect(find.textContaining('first notice'), findsOneWidget);
        expect(find.textContaining('shared notice'), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('sample-two'), findsOneWidget);
        await press(find.byTooltip('关闭'));
        await press(find.byTooltip('返回'));
        expect(find.byKey(const ValueKey('settings-go-7')), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
}
