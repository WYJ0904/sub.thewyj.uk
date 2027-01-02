import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'app_update_models.dart';
import 'log_redactor.dart';

/// Platform information used by [AppUpdateService] to pick the exact official
/// release artifact.
@immutable
class UpdatePlatformInfo {
  const UpdatePlatformInfo({
    required this.platform,
    required this.arch,
    required this.variant,
    this.packageName = '',
    this.androidSdkInt,
    this.signingCertSha256 = '',
    this.supportedAbis = const [],
    this.noBackupUpdatesDir = '',
  });

  final String platform; // 'windows' | 'android' | 'unsupported'
  final String arch; // 'x64' | 'arm64-v8a' | 'x86_64'
  final String variant; // 'installer' | 'portable' | 'apk'
  final String packageName;
  final int? androidSdkInt;
  final String signingCertSha256;
  final List<String> supportedAbis;
  final String noBackupUpdatesDir;
}

/// Optional capability interface allowing verified Android installer handoff
/// with an explicit expected SHA-256 digest without breaking existing
/// `implements UpdatePlatformAdapter` test stubs.
abstract interface class VerifiedAndroidInstallerAdapter {
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
  launchAndroidInstallerVerified(
    String apkPath, {
    required String expectedSha256,
  });
}

/// Optional capability interface allowing verified Windows installer handoff
/// via the out-of-process helper executable (waits for PID exit + SingleInstance
/// mutex release before SHA-256 verification and Inno Setup launch).
abstract interface class VerifiedWindowsInstallerAdapter {
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
  launchWindowsInstallerVerified(
    String installerPath, {
    required String expectedSha256,
  });
}

/// Abstract native bridge so Windows & Android installers can be mocked cleanly
/// in automated unit tests without touching the host OS.
abstract interface class UpdatePlatformAdapter {
  Future<UpdatePlatformInfo> detectPlatform();
  Future<Directory> stagingDirectory();
  Future<bool> canInstallPackages();
  Future<void> openInstallPermissionSettings();
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
  verifyAndroidApk({
    required String apkPath,
    required String expectedPackageName,
    required int minVersionCode,
    required String expectedCertSha256,
    required String expectedArch,
  });
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
  launchAndroidInstaller(String apkPath);
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
  launchWindowsInstaller(String installerPath);
}

/// Default production adapter talking to Android's `sub.thewyj.uk.meridian/app_update`
/// MethodChannel and Windows Inno Setup shell execution (no silent elevation bypass).
class DefaultUpdatePlatformAdapter
    implements
        UpdatePlatformAdapter,
        VerifiedAndroidInstallerAdapter,
        VerifiedWindowsInstallerAdapter {
  DefaultUpdatePlatformAdapter({
    this.channel = const MethodChannel('sub.thewyj.uk.meridian/app_update'),
  });

  final MethodChannel channel;
  String? _androidNoBackupUpdatesDir;

  static final RegExp _uninstallerPattern = RegExp(
    r'^unins\d{3}\.exe$',
    caseSensitive: false,
  );

  @override
  Future<UpdatePlatformInfo> detectPlatform() async {
    if (Platform.isAndroid) {
      try {
        final info = await channel.invokeMapMethod<String, dynamic>('getAppInfo');
        if (info == null) {
          return const UpdatePlatformInfo(
            platform: 'unsupported',
            arch: 'unknown',
            variant: 'apk',
          );
        }
        final noBackupDir = (info['noBackupUpdatesDir'] as String?)?.trim() ?? '';
        if (noBackupDir.isNotEmpty) {
          _androidNoBackupUpdatesDir = noBackupDir;
        }
        final abis = (info['abis'] as List?)
                ?.map((e) => e.toString().trim().toLowerCase())
                .where((e) => e.isNotEmpty)
                .toList(growable: false) ??
            const <String>[];
        if (abis.isEmpty) {
          return const UpdatePlatformInfo(
            platform: 'unsupported',
            arch: 'unknown',
            variant: 'apk',
          );
        }
        final primaryAbi = abis.firstWhere(
          (a) => a == 'arm64-v8a' || a == 'x86_64',
          orElse: () => abis.first,
        );
        return UpdatePlatformInfo(
          platform: 'android',
          arch: primaryAbi,
          variant: 'apk',
          packageName: (info['packageName'] as String?) ?? 'sub.thewyj.uk.meridian',
          androidSdkInt: (info['sdkInt'] as num?)?.toInt(),
          signingCertSha256:
              ((info['signingCertSha256'] as String?) ?? '').toLowerCase(),
          supportedAbis: abis,
          noBackupUpdatesDir: noBackupDir,
        );
      } catch (_) {
        // Fail closed when native Android info cannot be queried.
        return const UpdatePlatformInfo(
          platform: 'unsupported',
          arch: 'unknown',
          variant: 'apk',
        );
      }
    }
    if (Platform.isWindows) {
      final exeDir = File(Platform.resolvedExecutable).parent;
      var isInstaller = false;
      try {
        for (final entity in exeDir.listSync(followLinks: false)) {
          if (entity is! File) continue;
          final base = entity.uri.pathSegments.last;
          if (_uninstallerPattern.hasMatch(base)) {
            isInstaller = true;
            break;
          }
        }
      } catch (_) {
        isInstaller = File('${exeDir.path}\\unins000.exe').existsSync();
      }
      return UpdatePlatformInfo(
        platform: 'windows',
        arch: 'x64',
        variant: isInstaller ? 'installer' : 'portable',
      );
    }
    return const UpdatePlatformInfo(
      platform: 'unsupported',
      arch: 'unknown',
      variant: 'unknown',
    );
  }

  @override
  Future<Directory> stagingDirectory() async {
    if (Platform.isAndroid) {
      final sep = Platform.pathSeparator;
      final dirPath = (_androidNoBackupUpdatesDir != null &&
              _androidNoBackupUpdatesDir!.isNotEmpty)
          ? _androidNoBackupUpdatesDir!
          : '${Directory.systemTemp.parent.path}${sep}no_backup${sep}updates';
      final dir = Directory(dirPath);
      await dir.create(recursive: true);
      return dir;
    }
    if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData == null || localAppData.trim().isEmpty) {
        throw StateError('LOCALAPPDATA 未设置，拒绝使用不安全的共享临时目录暂存安装包');
      }
      final dir = Directory('$localAppData\\Meridian\\updates');
      await dir.create(recursive: true);
      return dir;
    }
    final dir = Directory('${Directory.systemTemp.path}/meridian-updates');
    await dir.create(recursive: true);
    return dir;
  }

  @override
  Future<bool> canInstallPackages() async {
    if (!Platform.isAndroid) return true;
    try {
      return await channel.invokeMethod<bool>('canRequestPackageInstalls') == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> openInstallPermissionSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await channel.invokeMethod<bool>('openUnknownSourcesSettings');
    } catch (_) {}
  }

  @override
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
  verifyAndroidApk({
    required String apkPath,
    required String expectedPackageName,
    required int minVersionCode,
    required String expectedCertSha256,
    required String expectedArch,
  }) async {
    try {
      final res = await channel.invokeMapMethod<String, dynamic>('verifyApk', {
        'apkPath': apkPath,
        'expectedPackageName': expectedPackageName,
        'minVersionCode': minVersionCode,
        'expectedCertSha256': expectedCertSha256,
        'expectedArch': expectedArch,
      });
      if (res == null) {
        return (
          ok: false,
          errorCode: AppUpdateErrorCode.invalidResponse,
          message: 'Android 原生 APK 校验未返回结果',
        );
      }
      final ok = res['ok'] == true;
      final codeStr = (res['errorCode'] as String?) ?? 'none';
      final msg = (res['message'] as String?) ?? '';
      return (
        ok: ok,
        errorCode: _parseErrorCode(codeStr),
        message: msg,
      );
    } catch (e) {
      return (
        ok: false,
        errorCode: AppUpdateErrorCode.installLaunchFailed,
        message: 'Android APK 校验失败：${LogRedactor.sanitizeError(e)}',
      );
    }
  }

  @override
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
  launchAndroidInstaller(String apkPath) =>
      launchAndroidInstallerVerified(apkPath, expectedSha256: '');

  @override
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
  launchAndroidInstallerVerified(
    String apkPath, {
    required String expectedSha256,
  }) async {
    try {
      final res = await channel.invokeMapMethod<String, dynamic>('installApk', {
        'apkPath': apkPath,
        if (expectedSha256.isNotEmpty)
          'expectedSha256': expectedSha256.toLowerCase(),
      });
      if (res == null) {
        return (
          ok: false,
          errorCode: AppUpdateErrorCode.installLaunchFailed,
          message: '启动系统安装器失败（空响应）',
        );
      }
      return (
        ok: res['ok'] == true,
        errorCode: _parseErrorCode((res['errorCode'] as String?) ?? 'none'),
        message: (res['message'] as String?) ?? '',
      );
    } catch (e) {
      return (
        ok: false,
        errorCode: AppUpdateErrorCode.installLaunchFailed,
        message: '启动系统安装器失败：${LogRedactor.sanitizeError(e)}',
      );
    }
  }

  @override
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
  launchWindowsInstaller(String installerPath) =>
      launchWindowsInstallerVerified(installerPath, expectedSha256: '');

  @override
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
  launchWindowsInstallerVerified(
    String installerPath, {
    required String expectedSha256,
  }) async {
    try {
      final f = File(installerPath);
      if (!await f.exists()) {
        return (
          ok: false,
          errorCode: AppUpdateErrorCode.assetNotFound,
          message: '安装包文件不存在',
        );
      }
      final exeFile = File(Platform.resolvedExecutable);
      final helperSrc = File(
        '${exeFile.parent.path}${Platform.pathSeparator}MeridianUpdateHelper.exe',
      );
      if (!await helperSrc.exists()) {
        return (
          ok: false,
          errorCode: AppUpdateErrorCode.installLaunchFailed,
          message: '未找到安装交接组件 MeridianUpdateHelper.exe，无法安全完成自动升级',
        );
      }

      // Copy the helper into the updates staging dir so it never holds locks
      // inside the installation directory while Inno Setup overwrites files.
      final updatesDir = await stagingDirectory();
      final stagedHelper = File(
        '${updatesDir.path}${Platform.pathSeparator}MeridianUpdateHelper.exe',
      );
      File targetHelper = stagedHelper;
      try {
        if (await stagedHelper.exists()) {
          await stagedHelper.delete();
        }
        await helperSrc.copy(stagedHelper.path);
      } catch (_) {
        targetHelper = File(
          '${updatesDir.path}${Platform.pathSeparator}MeridianUpdateHelper-$pid.exe',
        );
        await helperSrc.copy(targetHelper.path);
      }

      final args = <String>[
        '--wait-pid=$pid',
        '--installer=${f.path}',
        '--app-exe=${exeFile.path}',
        if (expectedSha256.trim().isNotEmpty)
          '--expected-sha256=${expectedSha256.trim().toLowerCase()}',
        '--mutex=Local\\sub.thewyj.uk.meridian.SingleInstance',
      ];
      // Helper waits for Meridian.exe to exit and release SingleInstance mutex
      // before verifying SHA-256 and calling ShellExecuteExW (no UAC bypass).
      await Process.start(
        targetHelper.path,
        args,
        mode: ProcessStartMode.detached,
      );
      return (
        ok: true,
        errorCode: AppUpdateErrorCode.none,
        message: '正在退出当前版本并启动官方安装向导，请按系统提示完成升级',
      );
    } catch (e) {
      return (
        ok: false,
        errorCode: AppUpdateErrorCode.installLaunchFailed,
        message: '无法启动 Windows 安装交接程序：${LogRedactor.sanitizeError(e)}',
      );
    }
  }

  static AppUpdateErrorCode _parseErrorCode(String raw) {
    for (final v in AppUpdateErrorCode.values) {
      if (v.name == raw) return v;
    }
    return AppUpdateErrorCode.installLaunchFailed;
  }
}

/// Production-grade, fail-closed in-app update backend for Windows & Android.
///
/// Security invariants:
/// - Formal GitHub Releases only (`draft == false && prerelease == false`).
/// - Strict HTTPS allowlist (`github.com` / `api.github.com` / `*.githubusercontent.com`),
///   including manual redirect validation so a redirect can never downgrade to
///   HTTP or bounce to an unexpected host.
/// - Independent **Ed25519 signed release manifest** verification against
///   embedded public keys ([AppUpdateConfig.trustedKeys]) — plain SHA-256 sums
///   are never accepted as publisher identity.
/// - Rejects downgrades, same-version reinstalls, architecture mismatches,
///   corrupt files, size mismatches, and tampered Android signer certificates.
/// - Never blocks app startup or proxy connectivity on check failures.
enum _ActiveUpdateOp {
  none,
  checking,
  downloading,
  verifying,
  installing,
}

class AppUpdateService extends ChangeNotifier {
  AppUpdateService({
    required SemanticAppVersion currentVersion,
    this.config = const AppUpdateConfig(),
    UpdatePlatformAdapter? platformAdapter,
    http.Client Function()? httpClientFactory,
    this.beforeInstallReleaseTakeover,
    this.afterWindowsInstallerLaunched,
    this.onDiagnosticLog,
    DateTime Function()? clock,
  })  : _adapter = platformAdapter ?? DefaultUpdatePlatformAdapter(),
        _httpClientFactory = httpClientFactory ?? http.Client.new,
        _clock = clock ?? DateTime.now,
        _state = AppUpdateState(
          status: AppUpdateStatus.idle,
          currentVersion: currentVersion,
          platform: Platform.isAndroid
              ? 'android'
              : (Platform.isWindows ? 'windows' : 'unsupported'),
          arch: Platform.isWindows ? 'x64' : 'arm64-v8a',
          variant: Platform.isAndroid ? 'apk' : 'installer',
        );

  static const Duration _chunkInactivityTimeout = Duration(seconds: 30);

  final AppUpdateConfig config;
  final UpdatePlatformAdapter _adapter;
  final http.Client Function() _httpClientFactory;
  final Future<void> Function()? beforeInstallReleaseTakeover;
  final Future<void> Function()? afterWindowsInstallerLaunched;
  final void Function(String level, String message)? onDiagnosticLog;
  final DateTime Function() _clock;

  final Ed25519 _ed25519 = Ed25519();

  AppUpdateState _state;
  AppUpdateState get state => _state;

  UpdatePlatformInfo? _platformInfo;
  SignedReleaseManifest? _verifiedManifest;
  http.Client? _activeClient;
  _ActiveUpdateOp _activeOp = _ActiveUpdateOp.none;
  int _requestGen = 0;
  bool _cancelRequested = false;
  bool _coldStartChecked = false;
  bool _disposed = false;

  /// Records a sanitized diagnostic event into the host log store without
  /// exposing raw technical details in user-facing modal copy.
  void recordDiagnostic(String level, String message) {
    final safe = LogRedactor.sanitizeError(message);
    onDiagnosticLog?.call(level, '[Updater] $safe');
  }

  /// Fire-and-forget cold-start update check. Never throws and never blocks
  /// startup or proxy operations.
  Future<void> checkOnColdStart() async {
    if (_coldStartChecked || _disposed) return;
    _coldStartChecked = true;
    try {
      await checkForUpdates(manual: false);
    } catch (_) {
      // Cold-start failure must remain completely non-blocking.
    }
  }

  /// Checks GitHub latest formal release, validates the Ed25519 signed manifest,
  /// rejects downgrades/prereleases/mismatched origins, and selects the exact
  /// installer/APK for the current platform and CPU architecture.
  Future<AppUpdateState> checkForUpdates({bool manual = true}) async {
    if (_disposed) return _state;
    if (_activeOp != _ActiveUpdateOp.none) return _state;
    final gen = ++_requestGen;
    _activeOp = _ActiveUpdateOp.checking;

    _cancelRequested = false;
    UpdatePlatformInfo info;
    try {
      info = await _adapter.detectPlatform();
    } catch (e) {
      if (gen != _requestGen || _cancelRequested) return _state;
      _activeOp = _ActiveUpdateOp.none;
      return _fail(
        AppUpdateErrorCode.unsupportedPlatform,
        '检测平台信息失败：${LogRedactor.sanitizeError(e)}',
      );
    }
    if (gen != _requestGen || _cancelRequested) return _state;
    _platformInfo = info;
    if (info.platform == 'unsupported') {
      _activeOp = _ActiveUpdateOp.none;
      _updateState(
        _state.copyWith(
          status: AppUpdateStatus.failed,
          platform: info.platform,
          arch: info.arch,
          variant: info.variant,
          errorCode: AppUpdateErrorCode.unsupportedPlatform,
          errorMessage: '当前平台暂不支持应用内自动更新',
          checkedAt: _clock().toUtc(),
        ),
      );
      return _state;
    }

    _updateState(
      _state.copyWith(
        status: AppUpdateStatus.checking,
        platform: info.platform,
        arch: info.arch,
        variant: info.variant,
        errorCode: AppUpdateErrorCode.none,
        errorMessage: '',
        recoveryHint: '',
        progress: const AppUpdateProgress(),
        manifestVerified: false,
        manifestKeyId: '',
      ),
    );

    final client = _httpClientFactory();
    _activeClient = client;
    try {
      final releaseBytes = await _getBytesWithSafeRedirects(
        client: client,
        initialUri: config.latestReleaseApiUri,
        maxBytes: 2 * 1024 * 1024,
        accept: 'application/vnd.github+json',
        gen: gen,
      );
      if (gen != _requestGen || _cancelRequested) return _state;

      final decoded = jsonDecode(utf8.decode(releaseBytes));
      if (decoded is! Map<String, dynamic>) {
        return _fail(
          AppUpdateErrorCode.invalidResponse,
          '官方发行响应格式无效',
        );
      }
      if (decoded['draft'] == true || decoded['prerelease'] == true) {
        _updateState(
          _state.copyWith(
            status: AppUpdateStatus.upToDate,
            errorCode: AppUpdateErrorCode.none,
            errorMessage: '',
            checkedAt: _clock().toUtc(),
          ),
        );
        return _state;
      }

      final tag = (decoded['tag_name'] as String?)?.trim() ?? '';
      final releaseVer = SemanticAppVersion.tryParseFormal(tag);
      if (releaseVer == null) {
        return _fail(
          AppUpdateErrorCode.manifestVersionMismatch,
          '官方发行标签不是有效的正式版本号：$tag',
        );
      }
      final notes = (decoded['body'] as String?) ?? '';
      final publishedAt = (decoded['published_at'] as String?) ?? '';

      // Quick version check before downloading manifests: only short-circuit
      // strictly older tags; equal tags still check manifest buildNumber!
      if (releaseVer.compareTo(_state.currentVersion) < 0) {
        _verifiedManifest = null;
        _updateState(
          _state.copyWith(
            status: AppUpdateStatus.upToDate,
            latestVersion: releaseVer,
            releaseTag: tag,
            releaseNotes: notes,
            publishedAt: publishedAt,
            clearSelectedAsset: true,
            manifestVerified: false,
            errorCode: AppUpdateErrorCode.none,
            errorMessage: '',
            checkedAt: _clock().toUtc(),
          ),
        );
        return _state;
      }

      final rawAssets = decoded['assets'];
      if (rawAssets is! List) {
        return _fail(AppUpdateErrorCode.manifestMissing, '发行版缺少签名清单资产');
      }

      Uri? manifestUri;
      Uri? sigUri;
      for (final item in rawAssets) {
        if (item is! Map) continue;
        final name = (item['name'] as String?)?.trim() ?? '';
        final urlStr = (item['browser_download_url'] as String?)?.trim() ?? '';
        final uri = Uri.tryParse(urlStr);
        if (uri == null || !config.isAllowedUri(uri)) continue;
        if (name == config.manifestAssetName) manifestUri = uri;
        if (name == config.manifestSignatureAssetName) sigUri = uri;
      }
      if (manifestUri == null || sigUri == null) {
        return _fail(
          AppUpdateErrorCode.manifestMissing,
          '该发行版未附带独立签名更新清单（拒绝仅凭普通哈希安装）',
          recoveryHint: '请确认官方 Release 同时包含签名清单与签名文件，或稍后重试。',
        );
      }

      final manifestBytes = await _getBytesWithSafeRedirects(
        client: client,
        initialUri: manifestUri,
        maxBytes: config.maxManifestBytes,
        gen: gen,
      );
      if (gen != _requestGen || _cancelRequested) return _state;
      final sigBytes = await _getBytesWithSafeRedirects(
        client: client,
        initialUri: sigUri,
        maxBytes: 64 * 1024,
        gen: gen,
      );
      if (gen != _requestGen || _cancelRequested) return _state;

      final verification = await _verifySignedManifest(
        manifestBytes: manifestBytes,
        signatureBytes: sigBytes,
        expectedTag: tag,
      );
      if (gen != _requestGen || _cancelRequested) return _state;
      if (!verification.ok || verification.manifest == null) {
        return _fail(
          verification.errorCode,
          verification.message,
          recoveryHint: '请勿安装未经发行者公钥验证的安装包。',
        );
      }

      final manifest = verification.manifest!;
      final manifestVersion = manifest.parsedVersion;
      if (manifestVersion == null) {
        return _fail(
          AppUpdateErrorCode.manifestVersionMismatch,
          '签名清单版本号无效',
        );
      }
      if (!manifestVersion.isStrictlyNewerThan(_state.currentVersion)) {
        if (manifestVersion == _state.currentVersion) {
          _verifiedManifest = null;
          _updateState(
            _state.copyWith(
              status: AppUpdateStatus.upToDate,
              latestVersion: manifestVersion,
              releaseTag: manifest.tag,
              releaseNotes: manifest.notes.isNotEmpty ? manifest.notes : notes,
              publishedAt: manifest.publishedAt.isNotEmpty
                  ? manifest.publishedAt
                  : publishedAt,
              clearSelectedAsset: true,
              manifestVerified: false,
              errorCode: AppUpdateErrorCode.none,
              errorMessage: '',
              checkedAt: _clock().toUtc(),
            ),
          );
          return _state;
        }
        return _fail(
          AppUpdateErrorCode.downgradeRejected,
          '签名清单版本 (${manifestVersion.displayVersion}) 不高于当前版本 (${_state.currentVersion.displayVersion})，已拒绝降级',
        );
      }

      final selected = _selectAsset(manifest.assets, info);
      if (selected == null) {
        return _fail(
          AppUpdateErrorCode.archMismatch,
          '未找到匹配当前平台 (${info.platform} / ${info.arch} / ${info.variant}) 的官方安装包',
        );
      }
      if (info.platform == 'android') {
        if (selected.minAndroidSdk != null &&
            info.androidSdkInt != null &&
            info.androidSdkInt! < selected.minAndroidSdk!) {
          return _fail(
            AppUpdateErrorCode.apkVersionRejected,
            '该更新要求 Android API ${selected.minAndroidSdk} 及以上，当前设备 API ${info.androidSdkInt}',
          );
        }
        if (selected.versionCode != null &&
            _state.currentVersion.buildNumber > 0 &&
            selected.versionCode! <= _state.currentVersion.buildNumber) {
          return _fail(
            AppUpdateErrorCode.downgradeRejected,
            'APK versionCode (${selected.versionCode}) 不高于当前构建号 (${_state.currentVersion.buildNumber})，已拒绝降级',
          );
        }
      }
      final assetUri = Uri.tryParse(selected.downloadUrl);
      if (assetUri == null || !config.isAllowedUri(assetUri) || !selected.isSafeFileName) {
        return _fail(
          AppUpdateErrorCode.untrustedOrigin,
          '更新包下载地址不在官方允许域名范围内',
        );
      }

      _verifiedManifest = manifest;
      _updateState(
        _state.copyWith(
          status: AppUpdateStatus.available,
          latestVersion: manifestVersion,
          releaseTag: manifest.tag,
          releaseNotes: manifest.notes.isNotEmpty ? manifest.notes : notes,
          publishedAt: manifest.publishedAt.isNotEmpty ? manifest.publishedAt : publishedAt,
          selectedAsset: selected,
          downloadedFilePath: '',
          manifestVerified: true,
          manifestKeyId: verification.keyId,
          errorCode: AppUpdateErrorCode.none,
          errorMessage: '',
          recoveryHint: '',
          checkedAt: _clock().toUtc(),
        ),
      );
      return _state;
    } on _UpdateCancelledException {
      if (gen != _requestGen) return _state;
      return _markCancelled();
    } on _UpdateHttpException catch (e) {
      if (gen != _requestGen || _cancelRequested) return _state;
      return _fail(
        e.code,
        e.message,
        recoveryHint: manual ? '请检查网络后点击重试。' : '',
      );
    } catch (e) {
      if (gen != _requestGen || _cancelRequested) return _state;
      return _fail(
        AppUpdateErrorCode.networkError,
        '检查更新失败：${LogRedactor.sanitizeError(e)}',
        recoveryHint: manual ? '请检查网络连接后重试；此错误不影响当前代理使用。' : '',
      );
    } finally {
      if (gen == _requestGen) {
        _activeOp = _ActiveUpdateOp.none;
      }
      if (identical(_activeClient, client)) _activeClient = null;
      client.close();
    }
  }

  /// Downloads the verified manifest's selected asset into an isolated staging
  /// directory with streaming SHA-256 verification and live progress updates.
  Future<AppUpdateState> downloadSelectedAsset() async {
    if (_disposed) return _state;
    if (_activeOp != _ActiveUpdateOp.none) return _state;
    final asset = _state.selectedAsset;
    final manifest = _verifiedManifest;
    if (asset == null || manifest == null || !_state.manifestVerified) {
      return _fail(
        AppUpdateErrorCode.manifestMissing,
        '请先完成更新检查与签名清单验证',
      );
    }

    final startUri = Uri.tryParse(asset.downloadUrl);
    if (startUri == null || !config.isAllowedUri(startUri) || !asset.isSafeFileName) {
      return _fail(
        AppUpdateErrorCode.untrustedOrigin,
        '更新包下载地址非法或不在官方白名单内',
      );
    }
    if (asset.size <= 0 || asset.size > config.maxDownloadBytes) {
      return _fail(
        AppUpdateErrorCode.sizeMismatch,
        '安装包体积超出安全限制',
      );
    }

    final gen = ++_requestGen;
    _activeOp = _ActiveUpdateOp.downloading;
    _cancelRequested = false;
    Directory dir;
    try {
      dir = await _adapter.stagingDirectory();
      await _pruneOldStagingFiles(dir, keepName: asset.name);
    } catch (e) {
      if (gen != _requestGen || _cancelRequested) return _state;
      _activeOp = _ActiveUpdateOp.none;
      return _fail(
        AppUpdateErrorCode.unsupportedPlatform,
        '创建更新暂存目录失败：${LogRedactor.sanitizeError(e)}',
      );
    }
    if (gen != _requestGen || _cancelRequested) return _state;
    final finalFile = File('${dir.path}${Platform.pathSeparator}${asset.name}');
    final partFile = File('${finalFile.path}.part');
    final bakFile = File('${finalFile.path}.bak');

    _updateState(
      _state.copyWith(
        status: AppUpdateStatus.downloading,
        progress: AppUpdateProgress(receivedBytes: 0, totalBytes: asset.size),
        errorCode: AppUpdateErrorCode.none,
        errorMessage: '',
        recoveryHint: '',
      ),
    );

    final client = _httpClientFactory();
    _activeClient = client;
    IOSink? sink;
    try {
      final response = await _sendWithSafeRedirects(client, startUri);
      final digestSink = _DigestCollector();
      final shaConverter = sha256.startChunkedConversion(digestSink);
      sink = partFile.openWrite();

      var received = 0;
      final startedAt = _clock();
      final deadline = startedAt.add(config.downloadTimeout);
      var lastEmit = startedAt;

      await for (final chunk
          in response.stream.timeout(_chunkInactivityTimeout)) {
        if (gen != _requestGen || _cancelRequested) {
          throw const _UpdateCancelledException();
        }
        final now = _clock();
        if (now.isAfter(deadline)) {
          throw const _UpdateHttpException(
            AppUpdateErrorCode.networkError,
            '下载总耗时超过安全期限，已中止',
          );
        }
        received += chunk.length;
        if (received > asset.size || received > config.maxDownloadBytes) {
          throw const _UpdateHttpException(
            AppUpdateErrorCode.sizeMismatch,
            '下载数据超过签名清单声明大小，已中止',
          );
        }
        sink.add(chunk);
        shaConverter.add(chunk);
        if (now.difference(lastEmit).inMilliseconds >= 100 || received == asset.size) {
          final elapsedSec = now.difference(startedAt).inMilliseconds / 1000.0;
          final bps = elapsedSec > 0 ? received / elapsedSec : 0.0;
          _updateState(
            _state.copyWith(
              progress: AppUpdateProgress(
                receivedBytes: received,
                totalBytes: asset.size,
                bytesPerSecond: bps,
              ),
            ),
          );
          lastEmit = now;
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;
      shaConverter.close();

      if (gen != _requestGen || _cancelRequested) {
        throw const _UpdateCancelledException();
      }

      if (received != asset.size) {
        await _safeDelete(partFile);
        return _fail(
          AppUpdateErrorCode.sizeMismatch,
          '下载文件不完整（预期 ${asset.size} 字节，实际 $received 字节）',
          recoveryHint: '请点击重试重新下载。',
        );
      }

      _activeOp = _ActiveUpdateOp.verifying;
      _updateState(
        _state.copyWith(
          status: AppUpdateStatus.verifying,
          progress: AppUpdateProgress(
            receivedBytes: received,
            totalBytes: asset.size,
          ),
        ),
      );

      final actualSha = digestSink.digest.toString().toLowerCase();
      if (actualSha != asset.sha256.toLowerCase()) {
        await _safeDelete(partFile);
        return _fail(
          AppUpdateErrorCode.hashMismatch,
          '安装包 SHA-256 校验失败，已删除损坏文件',
          recoveryHint: '请重新下载；如持续出现请暂停更新并核查官方发行公告。',
        );
      }

      // Non-destructive atomic swap: preserve previous file in `.bak` until rename succeeds.
      var movedOldToBak = false;
      try {
        if (await finalFile.exists()) {
          await _safeDelete(bakFile);
          await finalFile.rename(bakFile.path);
          movedOldToBak = true;
        }
        await partFile.rename(finalFile.path);
        if (movedOldToBak) {
          await _safeDelete(bakFile);
        }
      } catch (e) {
        if (movedOldToBak && !await finalFile.exists() && await bakFile.exists()) {
          try {
            await bakFile.rename(finalFile.path);
          } catch (_) {}
        }
        rethrow;
      }

      // On Android, verify package name, versionCode, signer cert, and ABI right away.
      if (_state.platform == 'android') {
        final info = _platformInfo ?? await _adapter.detectPlatform();
        _platformInfo = info;
        final expectedCert = asset.signingCertSha256.isNotEmpty
            ? asset.signingCertSha256
            : info.signingCertSha256;
        final minVersionCode = asset.versionCode != null &&
                asset.versionCode! > _state.currentVersion.buildNumber
            ? asset.versionCode!
            : _state.currentVersion.buildNumber + 1;
        final apkCheck = await _adapter.verifyAndroidApk(
          apkPath: finalFile.path,
          expectedPackageName: asset.packageName.isNotEmpty
              ? asset.packageName
              : info.packageName,
          minVersionCode: minVersionCode,
          expectedCertSha256: expectedCert,
          expectedArch: info.arch,
        );
        if (gen != _requestGen || _cancelRequested) {
          await _safeDelete(finalFile);
          return gen == _requestGen ? _markCancelled() : _state;
        }
        if (!apkCheck.ok) {
          await _safeDelete(finalFile);
          return _fail(
            apkCheck.errorCode,
            apkCheck.message,
            recoveryHint: '已拒绝安装该 APK；请确认使用官方同签名正式版本。',
          );
        }
      }

      if (gen != _requestGen || _cancelRequested) {
        await _safeDelete(finalFile);
        return gen == _requestGen ? _markCancelled() : _state;
      }

      _updateState(
        _state.copyWith(
          status: AppUpdateStatus.readyToInstall,
          downloadedFilePath: finalFile.path,
          errorCode: AppUpdateErrorCode.none,
          errorMessage: '',
          recoveryHint: '',
        ),
      );
      return _state;
    } on _UpdateCancelledException {
      await sink?.close();
      sink = null;
      await _safeDelete(partFile);
      return gen == _requestGen ? _markCancelled() : _state;
    } on _UpdateHttpException catch (e) {
      await sink?.close();
      sink = null;
      await _safeDelete(partFile);
      if (gen != _requestGen || _cancelRequested) return _state;
      return _fail(e.code, e.message, recoveryHint: '请点击重试重新下载。');
    } catch (e) {
      await sink?.close();
      sink = null;
      await _safeDelete(partFile);
      if (gen != _requestGen || _cancelRequested) return _state;
      return _fail(
        AppUpdateErrorCode.networkError,
        '下载更新失败：${LogRedactor.sanitizeError(e)}',
        recoveryHint: '请检查网络后点击重试。',
      );
    } finally {
      if (gen == _requestGen) {
        _activeOp = _ActiveUpdateOp.none;
      }
      await sink?.close();
      if (identical(_activeClient, client)) _activeClient = null;
      client.close();
    }
  }

  /// Cancels an active update check or download immediately, isolates any late
  /// response from the cancelled request via generation bump, and lets the user
  /// start a fresh check right away.
  void cancel() {
    _requestGen++;
    _cancelRequested = true;
    _activeOp = _ActiveUpdateOp.none;
    final client = _activeClient;
    _activeClient = null;
    try {
      client?.close();
    } catch (_) {}
    recordDiagnostic('info', 'update operation cancelled by user');
    _markCancelled();
  }

  /// Retries checking or downloading from the last failure/cancellation state.
  Future<AppUpdateState> retry() async {
    if (_state.manifestVerified && _state.selectedAsset != null) {
      return downloadSelectedAsset();
    }
    return checkForUpdates(manual: true);
  }

  /// Opens Android's "Install unknown apps" permission page for this app.
  Future<void> openInstallPermissionSettings() =>
      _adapter.openInstallPermissionSettings();

  /// Re-verifies the downloaded file on disk, safely releases network takeover
  /// (VPN / Windows system proxy / core), and hands off installation to the
  /// OS installer (no silent elevation or permission bypass).
  Future<AppUpdateState> installUpdate() async {
    if (_disposed) return _state;
    if (_activeOp != _ActiveUpdateOp.none) return _state;
    final asset = _state.selectedAsset;
    final path = _state.downloadedFilePath;
    if (!_state.canInstall || asset == null || path.isEmpty) {
      return _fail(
        AppUpdateErrorCode.assetNotFound,
        '尚未准备好经过验证的安装包',
      );
    }

    _activeOp = _ActiveUpdateOp.installing;
    try {
      final file = File(path);
      if (!await file.exists()) {
        return _fail(
          AppUpdateErrorCode.assetNotFound,
          '已下载的安装包已丢失，请重新下载',
          recoveryHint: '点击重试重新下载官方安装包。',
        );
      }

      // Re-verify SHA-256 right before install (defense against TOCTOU modification).
      final rehash = await _hashFileSha256(file);
      if (rehash != asset.sha256.toLowerCase()) {
        await _safeDelete(file);
        return _fail(
          AppUpdateErrorCode.hashMismatch,
          '安装前复核 SHA-256 失败，已移除文件',
          recoveryHint: '请重新下载官方安装包。',
        );
      }

      if (_state.platform == 'windows' && _state.variant == 'portable') {
        return _fail(
          AppUpdateErrorCode.portableManualRequired,
          '便携版已完成校验，请在退出 Meridian 后解压覆盖程序目录（用户数据目录不会被覆盖）',
          recoveryHint: '已验证文件：$path',
        );
      }

      if (_state.platform == 'android') {
        final allowed = await _adapter.canInstallPackages();
        if (!allowed) {
          _updateState(
            _state.copyWith(
              status: AppUpdateStatus.permissionRequired,
              errorCode: AppUpdateErrorCode.permissionDenied,
              errorMessage: '需要授予“安装未知应用”权限以启动系统安装器',
              recoveryHint: '请前往系统设置允许 Meridian 安装更新后再次点击安装。',
            ),
          );
          return _state;
        }
      }

      // Safely release active network takeover before installing.
      var takeoverReleased = false;
      if (beforeInstallReleaseTakeover != null) {
        try {
          await beforeInstallReleaseTakeover!();
          takeoverReleased = true;
        } catch (e) {
          return _fail(
            AppUpdateErrorCode.takeoverReleaseFailed,
            '安装前安全释放网络接管失败：${LogRedactor.sanitizeError(e)}',
            recoveryHint: '请先手动断开 VPN / 系统代理后再尝试安装更新。',
          );
        }
      }

      _updateState(
        _state.copyWith(
          status: AppUpdateStatus.installing,
          takeoverReleasedBeforeInstall: takeoverReleased,
          errorCode: AppUpdateErrorCode.none,
          errorMessage: '',
        ),
      );

      final adapter = _adapter;
      final launch = _state.platform == 'android'
          ? (adapter is VerifiedAndroidInstallerAdapter
              ? await (adapter as VerifiedAndroidInstallerAdapter)
                  .launchAndroidInstallerVerified(
                    path,
                    expectedSha256: asset.sha256,
                  )
              : await adapter.launchAndroidInstaller(path))
          : (adapter is VerifiedWindowsInstallerAdapter
              ? await (adapter as VerifiedWindowsInstallerAdapter)
                  .launchWindowsInstallerVerified(
                    path,
                    expectedSha256: asset.sha256,
                  )
              : await adapter.launchWindowsInstaller(path));

      if (!launch.ok) {
        recordDiagnostic(
          'warning',
          'installer launch failed code=${launch.errorCode.name} detail=${launch.message}',
        );
        _updateState(
          _state.copyWith(
            status: AppUpdateStatus.failed,
            errorCode: launch.errorCode,
            errorMessage: launch.message,
            recoveryHint: takeoverReleased
                ? '安装未完成，您的订阅与设置均已保留。请重新连接代理或重试安装。'
                : '安装未完成，请重试。',
          ),
        );
        return _state;
      }

      // Return to `readyToInstall` after OS installer handoff so cancelling
      // UAC / PackageInstaller never wedges the UI in `installing`.
      _updateState(
        _state.copyWith(
          status: AppUpdateStatus.readyToInstall,
          errorCode: AppUpdateErrorCode.none,
          errorMessage: '',
          recoveryHint: launch.message.isNotEmpty
              ? launch.message
              : '已交由系统安装器处理；若取消安装，可再次点击安装。',
        ),
      );

      if (_state.platform == 'windows' && afterWindowsInstallerLaunched != null) {
        await afterWindowsInstallerLaunched!();
      }
      return _state;
    } finally {
      _activeOp = _ActiveUpdateOp.none;
    }
  }

  Future<({bool ok, SignedReleaseManifest? manifest, String keyId, AppUpdateErrorCode errorCode, String message})>
  _verifySignedManifest({
    required List<int> manifestBytes,
    required List<int> signatureBytes,
    required String expectedTag,
  }) async {
    if (config.trustedKeys.isEmpty) {
      return (
        ok: false,
        manifest: null,
        keyId: '',
        errorCode: AppUpdateErrorCode.manifestUntrustedKey,
        message: '客户端尚未内置发行签名公钥，已拒绝自动安装未验证更新',
      );
    }

    SignedReleaseManifest? manifest;
    ReleaseManifestSignatureEnvelope? envelope;
    try {
      final mj = jsonDecode(utf8.decode(manifestBytes));
      final sj = jsonDecode(utf8.decode(signatureBytes));
      if (mj is Map<String, dynamic>) manifest = SignedReleaseManifest.fromJson(mj);
      if (sj is Map<String, dynamic>) {
        envelope = ReleaseManifestSignatureEnvelope.fromJson(sj);
      }
    } catch (_) {
      return (
        ok: false,
        manifest: null,
        keyId: '',
        errorCode: AppUpdateErrorCode.invalidResponse,
        message: '签名清单或签名文件 JSON 解析失败',
      );
    }

    if (manifest == null || envelope == null) {
      return (
        ok: false,
        manifest: null,
        keyId: '',
        errorCode: AppUpdateErrorCode.manifestSignatureInvalid,
        message: '签名清单结构或算法不合法',
      );
    }
    if (manifest.product != 'Meridian' || manifest.channel != 'stable') {
      return (
        ok: false,
        manifest: null,
        keyId: '',
        errorCode: AppUpdateErrorCode.manifestVersionMismatch,
        message: '签名清单产品标识或发布通道不匹配',
      );
    }
    if (manifest.tag != expectedTag) {
      return (
        ok: false,
        manifest: null,
        keyId: '',
        errorCode: AppUpdateErrorCode.manifestVersionMismatch,
        message: '签名清单标签与 GitHub 正式发行标签不一致',
      );
    }

    final key = config.trustedKeys
        .where((k) => k.keyId == envelope!.keyId)
        .firstOrNull;
    if (key == null) {
      return (
        ok: false,
        manifest: null,
        keyId: '',
        errorCode: AppUpdateErrorCode.manifestUntrustedKey,
        message: '更新清单使用了不受信任的签名密钥 ID：${envelope.keyId}',
      );
    }

    final actualRawSha = sha256.convert(manifestBytes).toString().toLowerCase();
    if (envelope.manifestSha256.isEmpty ||
        actualRawSha != envelope.manifestSha256.toLowerCase()) {
      return (
        ok: false,
        manifest: null,
        keyId: '',
        errorCode: AppUpdateErrorCode.manifestSignatureInvalid,
        message: '签名清单原始字节摘要缺失或不匹配',
      );
    }

    try {
      final pubBytes = base64Decode(key.publicKeyBase64);
      final sigRaw = base64Decode(envelope.signatureBase64);
      final pubKey = SimplePublicKey(pubBytes, type: KeyPairType.ed25519);
      final signature = Signature(sigRaw, publicKey: pubKey);
      final canonical = manifest.canonicalBytesForSigning();
      final valid = await _ed25519.verify(canonical, signature: signature);
      if (!valid) {
        return (
          ok: false,
          manifest: null,
          keyId: '',
          errorCode: AppUpdateErrorCode.manifestSignatureInvalid,
          message: '发行清单 Ed25519 签名验证失败',
        );
      }
      return (
        ok: true,
        manifest: manifest,
        keyId: key.keyId,
        errorCode: AppUpdateErrorCode.none,
        message: '',
      );
    } catch (_) {
      return (
        ok: false,
        manifest: null,
        keyId: '',
        errorCode: AppUpdateErrorCode.manifestSignatureInvalid,
        message: '发行清单签名验证异常',
      );
    }
  }

  ReleaseManifestAsset? _selectAsset(
    List<ReleaseManifestAsset> assets,
    UpdatePlatformInfo info,
  ) {
    final exact = assets
        .where(
          (a) =>
              a.platform == info.platform &&
              a.arch == info.arch &&
              a.variant == info.variant,
        )
        .firstOrNull;
    if (exact != null) return exact;
    return null;
  }

  Future<http.StreamedResponse> _sendWithSafeRedirects(
    http.Client client,
    Uri initialUri, {
    String accept = '*/*',
    int maxRedirects = 5,
  }) async {
    var current = initialUri;
    for (var hop = 0; hop <= maxRedirects; hop++) {
      if (!config.isAllowedUri(current)) {
        throw const _UpdateHttpException(
          AppUpdateErrorCode.untrustedOrigin,
          '拒绝访问非官方 HTTPS 更新源',
        );
      }
      final req = http.Request('GET', current)
        ..followRedirects = false
        ..headers['Accept'] = accept
        ..headers['User-Agent'] = 'Meridian/${_state.currentVersion.tagName}';
      final res = await client.send(req).timeout(config.requestTimeout);
      if (res.statusCode == 301 ||
          res.statusCode == 302 ||
          res.statusCode == 303 ||
          res.statusCode == 307 ||
          res.statusCode == 308) {
        final loc = res.headers['location'];
        if (loc == null || loc.isEmpty) {
          throw const _UpdateHttpException(
            AppUpdateErrorCode.invalidResponse,
            '更新源返回空重定向地址',
          );
        }
        await res.stream.drain<void>();
        current = current.resolve(loc);
        continue;
      }
      if (res.statusCode == 403 || res.statusCode == 429) {
        await res.stream.drain<void>();
        throw const _UpdateHttpException(
          AppUpdateErrorCode.rateLimited,
          'GitHub 更新接口请求过于频繁，请稍后重试',
        );
      }
      if (res.statusCode != 200) {
        await res.stream.drain<void>();
        throw _UpdateHttpException(
          AppUpdateErrorCode.networkError,
          '更新服务器返回异常状态码：HTTP ${res.statusCode}',
        );
      }
      return res;
    }
    throw const _UpdateHttpException(
      AppUpdateErrorCode.untrustedOrigin,
      '更新重定向次数超过安全上限',
    );
  }

  Future<List<int>> _getBytesWithSafeRedirects({
    required http.Client client,
    required Uri initialUri,
    required int maxBytes,
    String accept = '*/*',
    int? gen,
  }) async {
    final res = await _sendWithSafeRedirects(client, initialUri, accept: accept);
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.stream.timeout(config.requestTimeout)) {
      if ((gen != null && gen != _requestGen) || _cancelRequested) {
        throw const _UpdateCancelledException();
      }
      if (builder.length + chunk.length > maxBytes) {
        throw const _UpdateHttpException(
          AppUpdateErrorCode.sizeMismatch,
          '更新元数据超过允许大小上限',
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<String> _hashFileSha256(File file) async {
    final collector = _DigestCollector();
    final conv = sha256.startChunkedConversion(collector);
    await for (final chunk in file.openRead()) {
      conv.add(chunk);
    }
    conv.close();
    return collector.digest.toString().toLowerCase();
  }

  Future<void> _pruneOldStagingFiles(Directory dir, {String keepName = ''}) async {
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : '';
        if (keepName.isNotEmpty && name == keepName) continue;
        if (name.endsWith('.part') ||
            name.endsWith('.bak') ||
            name.endsWith('.exe') ||
            name.endsWith('.zip') ||
            name.endsWith('.apk')) {
          await _safeDelete(entity);
        }
      }
    } catch (_) {}
  }

  Future<void> _safeDelete(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  AppUpdateState _markCancelled() {
    _updateState(
      _state.copyWith(
        status: AppUpdateStatus.cancelled,
        errorCode: AppUpdateErrorCode.cancelled,
        errorMessage: '已取消更新',
        recoveryHint: '可随时重新检查或下载更新。',
      ),
    );
    return _state;
  }

  AppUpdateState _fail(
    AppUpdateErrorCode code,
    String message, {
    String recoveryHint = '',
  }) {
    recordDiagnostic(
      'warning',
      'update failed code=${code.name} detail=$message',
    );
    _updateState(
      _state.copyWith(
        status: AppUpdateStatus.failed,
        errorCode: code,
        errorMessage: message,
        recoveryHint: recoveryHint,
        checkedAt: _clock().toUtc(),
      ),
    );
    return _state;
  }

  void _updateState(AppUpdateState next) {
    _state = next;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _requestGen++;
    _cancelRequested = true;
    _activeOp = _ActiveUpdateOp.none;
    final client = _activeClient;
    _activeClient = null;
    try {
      client?.close();
    } catch (_) {}
    super.dispose();
  }
}

class _DigestCollector implements Sink<Digest> {
  Digest? _digest;
  Digest get digest => _digest!;

  @override
  void add(Digest data) {
    _digest = data;
  }

  @override
  void close() {}
}

class _UpdateCancelledException implements Exception {
  const _UpdateCancelledException();
}

class _UpdateHttpException implements Exception {
  const _UpdateHttpException(this.code, this.message);
  final AppUpdateErrorCode code;
  final String message;
}
