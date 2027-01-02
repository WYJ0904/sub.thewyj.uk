import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/screens/geo_resources.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';
import 'package:thewyj_ui_prototype/widgets/context_help.dart';

class _Resources extends ProfileManager {
  _Resources() : super(storageDir: '', enableAutoUpdateTimer: false);
  bool failed = true;
  final live = <String, GeoResourceUpdateState>{};
  @override
  BackendGeoState get geoUpdateState => BackendGeoState(
    settings: geoSettings,
    resourcesByType: Map.unmodifiable(live),
  );
  void publish(GeoUpdatePhase phase) {
    live['GEOIP'] = GeoResourceUpdateState(
      geoType: 'GEOIP',
      phase: phase,
      requestId: 'sample',
      fileExists: true,
      fileSha256: phase == GeoUpdatePhase.succeeded
          ? 'new-checksum'
          : 'test-checksum',
      fileByteLength: 45,
    );
    notifyListeners();
  }

  int requests = 0, imports = 0, changes = 0;
  @override
  GeoXSettings geoSettings = const GeoXSettings(
    urls: {'extra': 'https://example.invalid/original'},
  );
  @override
  Future<List<GeoResourceInfo>> inspectGeoResources() async {
    if (failed) throw StateError('hidden-detail');
    return [
      for (final (type, name) in ProfileManager.geoAssetSpecs)
        GeoResourceInfo(
          geoType: type,
          filename: name,
          path: 'hidden-path',
          exists: type == 'GEOIP',
          byteLength: 45,
          sha256: type == 'GEOIP' ? 'test-checksum' : '',
        ),
    ];
  }

  @override
  Future<GeoSettingsUpdateResult> updateGeoSettings(GeoXSettings next) async {
    changes++;
    geoSettings = next;
    return GeoSettingsUpdateResult(
      localSaved: true,
      coreApplyStatus: GeoCoreApplyStatus.skipped,
      autoUpdateRequested: next.autoUpdate,
      autoUpdateActive: false,
      intervalHours: next.intervalHours,
      updatedAt: DateTime.now().toUtc(),
    );
  }

  @override
  Future<({bool success, String message})> triggerGeoUpdate(
    String geoType,
  ) async {
    requests++;
    publish(GeoUpdatePhase.requested);
    return (success: true, message: 'internal-response');
  }

  @override
  Future<({bool success, String message})> importLocalGeoFile({
    required String geoType,
    required String sourcePath,
  }) async {
    expect(geoType, 'GEOIP');
    expect(sourcePath, 'test.dat');
    imports++;
    return (success: true, message: 'private-path');
  }
}

void main() {
  for (final compact in [true, false]) {
    testWidgets(
      'GeoX UI / local, failed, reload, help and request-only status $compact',
      (t) async {
        final pm = _Resources();
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(compact ? 360 : 1180, 820);
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          pm.dispose();
          t.view.reset();
        });
        bool left = false;
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(
              compact ? MeridianColors.dark : MeridianColors.light,
            ),
            home: Scaffold(
              body: GeoResources(
                manager: pm,
                running: !compact,
                back: () => left = true,
                navigate: (_) {},
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.tap(f);
          await t.pumpAndSettle();
        }

        Finder key(String text) => find.byKey(ValueKey(text));
        expect(find.textContaining('点击重试'), findsOneWidget);
        expect(find.textContaining('hidden-detail'), findsNothing);
        pm.failed = false;
        await tap(find.byTooltip('刷新状态'));
        expect(find.text('未安装'), findsNWidgets(3));
        expect(find.textContaining('test-checksum'), findsNothing);
        final tip = find.descendant(
          of: key('geo-details-GEOIP'),
          matching: find.byType(ContextHelp),
        );
        expect(t.getSize(tip), const Size(40, 40));
        await tap(tip);
        expect(find.textContaining('国家或地区匹配'), findsOneWidget);
        expect(find.textContaining('test-checksum'), findsNothing);
        await t.tapAt(const Offset(3, 3));
        await t.pumpAndSettle();
        await tap(find.text('GeoIP'));
        expect(find.textContaining('test-checksum'), findsOneWidget);
        expect(find.textContaining('hidden-path'), findsNothing);
        await tap(key('geo-settings'));
        await t.enterText(key('geo-field-更新间隔（小时）'), '0');
        await tap(key('geo-submit'));
        expect(pm.changes, 0);
        expect(find.textContaining('720'), findsOneWidget);
        await t.enterText(key('geo-field-更新间隔（小时）'), '48');
        await t.enterText(
          key('geo-field-GeoIP URL'),
          'https://example.invalid/new',
        );
        await tap(key('geo-submit'));
        expect(pm.geoSettings.intervalHours, 48);
        expect(
          pm.geoSettings.urls['extra'],
          'https://example.invalid/original',
        );
        expect(pm.geoSettings.urls['geoip'], 'https://example.invalid/new');
        expect(find.textContaining('内核尚未应用'), findsOneWidget);
        await tap(find.text('自动更新'));
        expect(pm.geoSettings.autoUpdate, isTrue);
        expect(pm.requests, 0);
        if (compact) {
          await tap(key('geo-menu-GEOIP'));
          expect(
            t
                .widget<PopupMenuItem<String>>(
                  find.widgetWithText(PopupMenuItem<String>, '在线更新'),
                )
                .enabled,
            isFalse,
          );
          await tap(find.text('本地导入'));
        } else {
          await t.tap(key('geo-update-GEOIP'));
          await t.pump(const Duration(milliseconds: 300));
          expect(pm.requests, 1);
          expect(find.textContaining('已提交 GEOIP 更新请求'), findsOneWidget);
          expect(find.textContaining('更新完成'), findsNothing);
          pm.publish(GeoUpdatePhase.updating);
          await t.pump();
          expect(find.text('正在更新…'), findsOneWidget);
          pm.publish(GeoUpdatePhase.succeeded);
          await t.pumpAndSettle();
          expect(find.text('更新完成'), findsOneWidget);
          expect(find.textContaining('new-checksum'), findsOneWidget);
          pm.publish(GeoUpdatePhase.skipped);
          await t.pumpAndSettle();
          expect(find.textContaining('跳过此次更新'), findsOneWidget);
          pm.publish(GeoUpdatePhase.failed);
          await t.pumpAndSettle();
          expect(find.textContaining('更新失败'), findsOneWidget);
          await tap(key('geo-import-GEOIP'));
        }
        expect(find.textContaining('替换现有文件'), findsOneWidget);
        await tap(key('geo-submit'));
        expect(pm.imports, 0);
        await t.enterText(key('geo-field-本地文件路径'), 'test.dat');
        await tap(key('geo-submit'));
        expect(pm.imports, 1);
        expect(find.textContaining('private-path'), findsNothing);
        expect(find.textContaining('已导入 GEOIP.dat'), findsOneWidget);
        await tap(find.byTooltip('返回'));
        expect(left, isTrue);
        expect(t.takeException(), isNull);
      },
    );
  }
}
