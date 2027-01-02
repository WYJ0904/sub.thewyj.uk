import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/app_update_models.dart';
import 'package:thewyj_ui_prototype/core/app_update_service.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/screens/more_screen.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';
import 'package:thewyj_ui_prototype/widgets/app_update_prompt.dart';
import 'package:thewyj_ui_prototype/widgets/home_controls.dart';

const current = SemanticAppVersion(
  major: 1,
  minor: 0,
  patch: 1,
  buildNumber: 20001,
);

class _Service extends AppUpdateService {
  _Service() : super(currentVersion: current);
  int checks = 0,
      downloads = 0,
      installs = 0,
      settings = 0,
      retries = 0,
      cancels = 0;
  @override
  AppUpdateState state = const AppUpdateState(
    currentVersion: current,
    platform: 'windows',
    arch: 'x64',
    variant: 'installer',
    status: AppUpdateStatus.checking,
    selectedAsset: ReleaseManifestAsset(
      name: 'test',
      platform: 'windows',
      arch: 'x64',
      variant: 'installer',
      size: 1048576,
      sha256: '',
      downloadUrl: '',
    ),
    releaseNotes: '更新日志',
    manifestVerified: true,
    latestVersion: SemanticAppVersion(major: 1, minor: 0, patch: 2),
    progress: AppUpdateProgress(
      receivedBytes: 524288,
      totalBytes: 1048576,
      bytesPerSecond: 2048,
    ),
  );
  AppUpdateState emit(AppUpdateStatus status) {
    state = state.copyWith(status: status);
    notifyListeners();
    return state;
  }

  @override
  Future<AppUpdateState> checkForUpdates({bool manual = true}) async {
    checks++;
    return emit(AppUpdateStatus.checking);
  }

  @override
  Future<AppUpdateState> downloadSelectedAsset() async {
    downloads++;
    return emit(AppUpdateStatus.downloading);
  }

  @override
  void cancel() {
    cancels++;
    emit(AppUpdateStatus.cancelled);
  }

  @override
  Future<AppUpdateState> retry() async {
    retries++;
    return emit(AppUpdateStatus.downloading);
  }

  @override
  Future<void> openInstallPermissionSettings() async {
    settings++;
  }

  @override
  Future<AppUpdateState> installUpdate() async {
    installs++;
    return emit(
      state.platform == 'android' && settings == 0
          ? AppUpdateStatus.permissionRequired
          : AppUpdateStatus.installing,
    );
  }
}

void main() {
  late _Service api;
  setUp(() {
    api = _Service();
  });
  Future<void> mount(
    WidgetTester tester, {
    bool mobile = false,
    bool english = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = mobile
        ? const Size(340, 610)
        : const Size(1060, 720);
    final dir = Directory.systemTemp.createTempSync('meridian-prompt-');
    final state = PrototypeState()..appUpdateService = api;
    final hub = SettingsHub(state, dir);
    hub.prefs.update({'language': english ? 'en' : 'zh'});
    addTearDown(() {
      hub.dispose();
      state.dispose();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      dir.deleteSync(recursive: true);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: mobile ? ThemeData.dark() : ThemeData.light(),
        home: AppUpdateHost(
          state: state,
          child: Scaffold(
            body: MoreScreen(state: state, isDesktopLayout: !mobile),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text));
    await tester.tap(find.text(text));
    // UI-P2-13 shows an indeterminate LinearProgressIndicator while checking/
    // verifying/installing, so use bounded pumps instead of pumpAndSettle().
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  testWidgets('early cold result, defer, manual check, no duplicate dialog', (
    t,
  ) async {
    api.emit(AppUpdateStatus.available);
    await mount(t);
    expect(find.text('→ 1.0.2'), findsOneWidget);
    expect(find.text('1.00 MB'), findsOneWidget);
    expect(find.text('更新日志'), findsOneWidget);
    expect(api.checks, 0);
    await tap(t, '稍后更新');
    api.emit(AppUpdateStatus.available);
    await t.pumpAndSettle();
    expect(find.text('立即更新'), findsNothing);
    await tap(t, '检查更新');
    expect(api.checks, 1);
    api.emit(AppUpdateStatus.available);
    await t.pumpAndSettle();
    await tap(t, '立即更新');
    expect(api.downloads, 1);
    expect(find.text('2.0 KB/s'), findsOneWidget);
    expect(find.textContaining('50%'), findsOneWidget);
    await tap(t, '取消');
    expect(api.cancels, 1);
    await tap(t, '重试');
    expect(api.retries, 1);
    api.state = api.state.copyWith(
      errorMessage: 'TimeoutException after 0:00:20.000000: Future not completed',
      errorCode: AppUpdateErrorCode.networkError,
    );
    api.emit(AppUpdateStatus.failed);
    await t.pumpAndSettle();
    expect(find.text('更新失败'), findsOneWidget);
    expect(find.textContaining('TimeoutException'), findsNothing);
    expect(find.textContaining('Future not completed'), findsNothing);
    expect(find.text('关闭'), findsOneWidget);
    await tap(t, '重试');
    expect(api.retries, 2);
    api.emit(AppUpdateStatus.verifying);
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('正在校验安装包'), findsOneWidget);
    expect(find.text('立即安装'), findsNothing);
    api.state = api.state.copyWith(downloadedFilePath: 'test.exe');
    api.emit(AppUpdateStatus.readyToInstall);
    await t.pumpAndSettle();
    await tap(t, '立即安装');
    expect(api.installs, 1);
    expect(find.text('已调起系统安装程序'), findsOneWidget);
    await tap(t, '关闭');
    expect(find.text('发现新版本'), findsNothing);
    await tap(t, '检查更新');
    expect(api.checks, 2);
    api.emit(AppUpdateStatus.upToDate);
    await t.pumpAndSettle();
    await tap(t, '关闭');
  });
  testWidgets(
    'late Android result, long notes, settings and explicit install',
    (t) async {
      api.state = api.state.copyWith(
        platform: 'android',
        variant: 'apk',
        releaseNotes: '更新说明\n' * 100,
      );
      await mount(t, mobile: true);
      api.emit(AppUpdateStatus.available);
      await t.pumpAndSettle();
      await tap(t, '立即更新');
      api.state = api.state.copyWith(downloadedFilePath: 'test.apk');
      api.emit(AppUpdateStatus.readyToInstall);
      await t.pumpAndSettle();
      await tap(t, '立即安装');
      await tap(t, '去设置');
      expect(api.settings, 1);
      expect(api.installs, 1);
      await tap(t, '立即安装');
      expect(api.installs, 2);
      expect(find.text('已调起系统安装程序'), findsOneWidget);
      await tap(t, '关闭');
    },
  );
  testWidgets(
    'silent startup failure, manual English result, no prompt for current version',
    (t) async {
      api.state = api.state.copyWith(manifestVerified: false);
      api.emit(AppUpdateStatus.failed);
      await mount(t, english: true);
      expect(find.text('更新失败'), findsNothing);
      await tap(t, '检查更新');
      api.emit(AppUpdateStatus.upToDate);
      await t.pumpAndSettle();
      expect(find.text('Up to date'), findsOneWidget);
      await tap(t, 'Close');
    },
  );
  testWidgets(
    'manual request joins cold check and portable handoff stays manual',
    (t) async {
      await mount(t);
      await tap(t, '检查更新');
      expect(api.checks, 0);
      api.state = api.state.copyWith(
        variant: 'portable',
        errorCode: AppUpdateErrorCode.portableManualRequired,
        downloadedFilePath: 'verified.zip',
      );
      api.emit(AppUpdateStatus.failed);
      await t.pumpAndSettle();
      expect(find.text('verified.zip'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      expect(api.installs, 0);
      await tap(t, '关闭');
    },
  );
  testWidgets(
    'check failure is concise, cancel closes modal immediately, and recheck works',
    (t) async {
      api.emit(AppUpdateStatus.idle);
      await mount(t);
      await tap(t, '检查更新');
      expect(api.checks, 1);
      expect(find.text('正在检查更新'), findsOneWidget);
      await tap(t, '取消');
      expect(api.cancels, 1);
      expect(find.text('正在检查更新'), findsNothing);

      // Immediately re-check and verify concise failure copy without raw exceptions.
      await tap(t, '检查更新');
      expect(api.checks, 2);
      api.state = api.state.copyWith(
        manifestVerified: false,
        errorCode: AppUpdateErrorCode.networkError,
        errorMessage: 'TimeoutException after 0:00:20.000000: Future not completed',
      );
      api.emit(AppUpdateStatus.failed);
      await t.pumpAndSettle();
      expect(find.text('检查更新失败'), findsOneWidget);
      expect(find.textContaining('TimeoutException'), findsNothing);
      expect(find.text('关闭'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      await tap(t, '关闭');
    },
  );
  testWidgets('RouteModeControl centers labels vertically and horizontally', (
    t,
  ) async {
    for (final scale in [1.0, 1.6]) {
      await t.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.light),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 360,
                  child: RouteModeControl(
                    value: MihomoMode.rule,
                    onChange: (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final box = t.getRect(find.byType(RouteModeControl));
      for (final mode in MihomoMode.values) {
        final labelRect = t.getRect(find.text(mode.label));
        expect(
          (labelRect.center.dy - box.center.dy).abs(),
          lessThanOrEqualTo(2.0),
          reason: '${mode.label} should be vertically centered at scale=$scale',
        );
      }
      expect(box.height, greaterThanOrEqualTo(46));
    }
  });
  test('cancelled check isolates late result and emits diagnostic log', () async {
    final logs = <String>[];
    final pendingResponse = Completer<http.StreamedResponse>();
    final svc = AppUpdateService(
      currentVersion: current,
      platformAdapter: _WinAdapter(),
      httpClientFactory: () => _DelayedClient(pendingResponse.future),
      onDiagnosticLog: (level, msg) => logs.add('$level:$msg'),
    );
    final first = svc.checkForUpdates(manual: true);
    await Future<void>.delayed(Duration.zero);
    expect(svc.state.status, AppUpdateStatus.checking);
    svc.cancel();
    expect(svc.state.status, AppUpdateStatus.cancelled);

    // Late error from cancelled request must NOT overwrite state.
    pendingResponse.completeError(
      TimeoutException('Future not completed', const Duration(seconds: 20)),
    );
    await first;
    expect(svc.state.status, AppUpdateStatus.cancelled);
    expect(logs.any((l) => l.contains('cancelled')), isTrue);
    svc.dispose();
  });
}

class _WinAdapter implements UpdatePlatformAdapter {
  @override
  Future<UpdatePlatformInfo> detectPlatform() async => const UpdatePlatformInfo(
    platform: 'windows',
    arch: 'x64',
    variant: 'installer',
  );
  @override
  Future<bool> canInstallPackages() async => true;
  @override
  Future<({AppUpdateErrorCode errorCode, String message, bool ok})>
  launchAndroidInstaller(String apkPath) async =>
      (ok: false, errorCode: AppUpdateErrorCode.unsupportedPlatform, message: '');
  @override
  Future<({AppUpdateErrorCode errorCode, String message, bool ok})>
  launchWindowsInstaller(String installerPath) async =>
      (ok: true, errorCode: AppUpdateErrorCode.none, message: '');
  @override
  Future<void> openInstallPermissionSettings() async {}
  @override
  Future<Directory> stagingDirectory() async => Directory.systemTemp;
  @override
  Future<({AppUpdateErrorCode errorCode, String message, bool ok})>
  verifyAndroidApk({
    required String apkPath,
    required String expectedArch,
    required String expectedCertSha256,
    required String expectedPackageName,
    required int minVersionCode,
  }) async =>
      (ok: false, errorCode: AppUpdateErrorCode.unsupportedPlatform, message: '');
}

class _DelayedClient extends http.BaseClient {
  _DelayedClient(this._future);
  final Future<http.StreamedResponse> _future;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _future;
}
