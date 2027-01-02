import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/app_update_models.dart';
import 'package:thewyj_ui_prototype/core/app_update_service.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/screens/more_screen.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/widgets/app_update_prompt.dart';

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
      errorMessage: '下载中断',
      errorCode: AppUpdateErrorCode.networkError,
    );
    api.emit(AppUpdateStatus.failed);
    await t.pumpAndSettle();
    expect(find.text('下载中断'), findsOneWidget);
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
}
