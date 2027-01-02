import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:thewyj_ui_prototype/core/app_update_models.dart';
import 'package:thewyj_ui_prototype/core/app_update_service.dart';

class _FakePlatformAdapter implements UpdatePlatformAdapter {
  _FakePlatformAdapter({
    required this.info,
    required this.stageDir,
    this.canInstall = true,
    this.verifyResult = (
      ok: true,
      errorCode: AppUpdateErrorCode.none,
      message: 'ok',
    ),
    this.androidInstallResult = (
      ok: true,
      errorCode: AppUpdateErrorCode.none,
      message: 'launched',
    ),
    this.windowsInstallResult = (
      ok: true,
      errorCode: AppUpdateErrorCode.none,
      message: 'launched',
    ),
  });

  final UpdatePlatformInfo info;
  final Directory stageDir;
  bool canInstall;
  ({bool ok, AppUpdateErrorCode errorCode, String message}) verifyResult;
  ({bool ok, AppUpdateErrorCode errorCode, String message}) androidInstallResult;
  ({bool ok, AppUpdateErrorCode errorCode, String message}) windowsInstallResult;
  int androidInstallCalls = 0;
  int windowsInstallCalls = 0;

  @override
  Future<UpdatePlatformInfo> detectPlatform() async => info;

  @override
  Future<Directory> stagingDirectory() async => stageDir;

  @override
  Future<bool> canInstallPackages() async => canInstall;

  @override
  Future<void> openInstallPermissionSettings() async {}

  @override
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})> verifyAndroidApk({
    required String apkPath,
    required String expectedPackageName,
    required int minVersionCode,
    required String expectedCertSha256,
    required String expectedArch,
  }) async => verifyResult;

  @override
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})> launchAndroidInstaller(
    String apkPath,
  ) async {
    androidInstallCalls++;
    return androidInstallResult;
  }

  @override
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})> launchWindowsInstaller(
    String installerPath,
  ) async {
    windowsInstallCalls++;
    return windowsInstallResult;
  }
}

class _RoutingHttpClient extends http.BaseClient {
  _RoutingHttpClient(this.handler);
  final Future<http.StreamedResponse> Function(http.BaseRequest req) handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => handler(request);
}

http.StreamedResponse _bytesResp(
  List<int> bytes, {
  int status = 200,
  Map<String, String> headers = const {},
}) {
  return http.StreamedResponse(
    Stream.value(bytes),
    status,
    headers: headers,
  );
}

Future<({SignedReleaseManifest manifest, List<int> manifestBytes, List<int> sigBytes, TrustedReleaseKey trustedKey})>
_buildSignedFixture({
  required String tag,
  required String version,
  required int buildNumber,
  required List<ReleaseManifestAsset> assets,
  String keyId = 'meridian-ed25519-test',
}) async {
  final algo = Ed25519();
  final kp = await algo.newKeyPair();
  final pub = await kp.extractPublicKey();
  final manifest = SignedReleaseManifest(
    schemaVersion: 1,
    product: 'Meridian',
    channel: 'stable',
    tag: tag,
    version: version,
    buildNumber: buildNumber,
    publishedAt: '2027-01-01T00:00:00Z',
    notes: 'Bug fixes and performance improvements.',
    assets: assets,
  );
  final manifestBytes = utf8.encode(jsonEncode(manifest.toJson()));
  final sig = await algo.sign(manifest.canonicalBytesForSigning(), keyPair: kp);
  final env = ReleaseManifestSignatureEnvelope(
    algorithm: 'ed25519',
    keyId: keyId,
    signatureBase64: base64Encode(sig.bytes),
    manifestSha256: sha256.convert(manifestBytes).toString().toLowerCase(),
  );
  return (
    manifest: manifest,
    manifestBytes: manifestBytes,
    sigBytes: utf8.encode(jsonEncode(env.toJson())),
    trustedKey: TrustedReleaseKey(
      keyId: keyId,
      publicKeyBase64: base64Encode(pub.bytes),
    ),
  );
}

void main() {
  group('SemanticAppVersion', () {
    test('compares formal versions and rejects prereleases', () {
      final v101 = SemanticAppVersion.tryParseFormal('v1.0.1+20001')!;
      final v102 = SemanticAppVersion.tryParseFormal('v1.0.2+20002')!;
      final v101b = SemanticAppVersion.tryParseFormal('1.0.1+20002')!;
      expect(v102.isStrictlyNewerThan(v101), isTrue);
      expect(v101b.isStrictlyNewerThan(v101), isTrue);
      expect(v101.isStrictlyNewerThan(v102), isFalse);
      expect(v101.isStrictlyNewerThan(v101), isFalse);
      expect(SemanticAppVersion.tryParseFormal('v1.0.2-beta.1'), isNull);
    });
  });

  group('AppUpdateService security and flow', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('meridian_update_test_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    test('fails closed with manifestUntrustedKey when trust ring is empty', () async {
      final payload = utf8.encode('fake-installer-bytes');
      final sha = sha256.convert(payload).toString();
      final fixture = await _buildSignedFixture(
        tag: 'v1.0.2',
        version: '1.0.2',
        buildNumber: 20002,
        assets: [
          ReleaseManifestAsset(
            name: 'Meridian-1.0.2-windows-x64-setup.exe',
            platform: 'windows',
            arch: 'x64',
            variant: 'installer',
            size: payload.length,
            sha256: sha,
            downloadUrl: 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/Meridian-1.0.2-windows-x64-setup.exe',
          ),
        ],
      );
      final svc = AppUpdateService(
        currentVersion: const SemanticAppVersion(major: 1, minor: 0, patch: 1, buildNumber: 20001),
        config: const AppUpdateConfig(trustedKeys: []),
        platformAdapter: _FakePlatformAdapter(
          info: const UpdatePlatformInfo(platform: 'windows', arch: 'x64', variant: 'installer'),
          stageDir: tempDir,
        ),
        httpClientFactory: () => _RoutingHttpClient((req) async {
          if (req.url.host == 'api.github.com') {
            return _bytesResp(utf8.encode(jsonEncode({
              'tag_name': 'v1.0.2',
              'draft': false,
              'prerelease': false,
              'body': 'Release 1.0.2',
              'assets': [
                {
                  'name': 'meridian-release-manifest.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.json',
                },
                {
                  'name': 'meridian-release-manifest.sig.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.sig.json',
                },
              ],
            })));
          }
          if (req.url.path.endsWith('meridian-release-manifest.json')) {
            return _bytesResp(fixture.manifestBytes);
          }
          return _bytesResp(fixture.sigBytes);
        }),
      );
      addTearDown(svc.dispose);

      final st = await svc.checkForUpdates();
      expect(st.status, AppUpdateStatus.failed);
      expect(st.errorCode, AppUpdateErrorCode.manifestUntrustedKey);
      expect(st.manifestVerified, isFalse);
    });

    test('happy path Windows installer: verify signature, download, SHA-256, release takeover, launch', () async {
      final payload = utf8.encode('meridian-windows-installer-content-123456');
      final sha = sha256.convert(payload).toString();
      const assetUrl = 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/Meridian-1.0.2-windows-x64-setup.exe';
      final fixture = await _buildSignedFixture(
        tag: 'v1.0.2',
        version: '1.0.2',
        buildNumber: 20002,
        assets: [
          ReleaseManifestAsset(
            name: 'Meridian-1.0.2-windows-x64-setup.exe',
            platform: 'windows',
            arch: 'x64',
            variant: 'installer',
            size: payload.length,
            sha256: sha,
            downloadUrl: assetUrl,
          ),
        ],
      );
      final adapter = _FakePlatformAdapter(
        info: const UpdatePlatformInfo(platform: 'windows', arch: 'x64', variant: 'installer'),
        stageDir: tempDir,
      );
      var takeoverReleased = false;
      final svc = AppUpdateService(
        currentVersion: const SemanticAppVersion(major: 1, minor: 0, patch: 1, buildNumber: 20001),
        config: AppUpdateConfig(trustedKeys: [fixture.trustedKey]),
        platformAdapter: adapter,
        beforeInstallReleaseTakeover: () async {
          takeoverReleased = true;
        },
        httpClientFactory: () => _RoutingHttpClient((req) async {
          if (req.url.host == 'api.github.com') {
            return _bytesResp(utf8.encode(jsonEncode({
              'tag_name': 'v1.0.2',
              'draft': false,
              'prerelease': false,
              'body': 'Notes',
              'assets': [
                {
                  'name': 'meridian-release-manifest.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.json',
                },
                {
                  'name': 'meridian-release-manifest.sig.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.sig.json',
                },
              ],
            })));
          }
          if (req.url.path.endsWith('meridian-release-manifest.json')) {
            return _bytesResp(fixture.manifestBytes);
          }
          if (req.url.path.endsWith('meridian-release-manifest.sig.json')) {
            return _bytesResp(fixture.sigBytes);
          }
          return _bytesResp(payload);
        }),
      );
      addTearDown(svc.dispose);

      final checked = await svc.checkForUpdates();
      expect(checked.status, AppUpdateStatus.available);
      expect(checked.manifestVerified, isTrue);
      expect(checked.selectedAsset?.variant, 'installer');

      final downloaded = await svc.downloadSelectedAsset();
      expect(downloaded.status, AppUpdateStatus.readyToInstall);
      expect(File(downloaded.downloadedFilePath).existsSync(), isTrue);

      final installed = await svc.installUpdate();
      // T4-P2-01: After handing off to OS installer, stay readyToInstall so
      // cancelling UAC/PackageInstaller never wedges the UI in installing.
      expect(installed.status, AppUpdateStatus.readyToInstall);
      expect(takeoverReleased, isTrue);
      expect(adapter.windowsInstallCalls, 1);
    });

    test('rejects tampered SHA-256 download and deletes partial file', () async {
      final goodBytes = utf8.encode('good-installer');
      final badBytes = utf8.encode('evil-installer');
      final fixture = await _buildSignedFixture(
        tag: 'v1.0.2',
        version: '1.0.2',
        buildNumber: 20002,
        assets: [
          ReleaseManifestAsset(
            name: 'Meridian-1.0.2-windows-x64-setup.exe',
            platform: 'windows',
            arch: 'x64',
            variant: 'installer',
            size: goodBytes.length,
            sha256: sha256.convert(goodBytes).toString(),
            downloadUrl: 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/Meridian-1.0.2-windows-x64-setup.exe',
          ),
        ],
      );
      final svc = AppUpdateService(
        currentVersion: const SemanticAppVersion(major: 1, minor: 0, patch: 1, buildNumber: 20001),
        config: AppUpdateConfig(trustedKeys: [fixture.trustedKey]),
        platformAdapter: _FakePlatformAdapter(
          info: const UpdatePlatformInfo(platform: 'windows', arch: 'x64', variant: 'installer'),
          stageDir: tempDir,
        ),
        httpClientFactory: () => _RoutingHttpClient((req) async {
          if (req.url.host == 'api.github.com') {
            return _bytesResp(utf8.encode(jsonEncode({
              'tag_name': 'v1.0.2',
              'draft': false,
              'prerelease': false,
              'assets': [
                {
                  'name': 'meridian-release-manifest.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.json',
                },
                {
                  'name': 'meridian-release-manifest.sig.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.sig.json',
                },
              ],
            })));
          }
          if (req.url.path.endsWith('meridian-release-manifest.json')) {
            return _bytesResp(fixture.manifestBytes);
          }
          if (req.url.path.endsWith('meridian-release-manifest.sig.json')) {
            return _bytesResp(fixture.sigBytes);
          }
          return _bytesResp(badBytes);
        }),
      );
      addTearDown(svc.dispose);

      expect((await svc.checkForUpdates()).status, AppUpdateStatus.available);
      final res = await svc.downloadSelectedAsset();
      expect(res.status, AppUpdateStatus.failed);
      expect(res.errorCode, AppUpdateErrorCode.hashMismatch);
      expect(tempDir.listSync(), isEmpty);
    });

    test('rejects untrusted redirect host and Android signer mismatch', () async {
      final apkBytes = utf8.encode('fake-apk-payload');
      final fixture = await _buildSignedFixture(
        tag: 'v1.0.2',
        version: '1.0.2',
        buildNumber: 20002,
        assets: [
          ReleaseManifestAsset(
            name: 'Meridian-1.0.2-android-arm64-v8a.apk',
            platform: 'android',
            arch: 'arm64-v8a',
            variant: 'apk',
            size: apkBytes.length,
            sha256: sha256.convert(apkBytes).toString(),
            downloadUrl: 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/Meridian-1.0.2-android-arm64-v8a.apk',
            packageName: 'sub.thewyj.uk.meridian',
            versionCode: 20002,
          ),
        ],
      );
      final svc = AppUpdateService(
        currentVersion: const SemanticAppVersion(major: 1, minor: 0, patch: 1, buildNumber: 20001),
        config: AppUpdateConfig(trustedKeys: [fixture.trustedKey]),
        platformAdapter: _FakePlatformAdapter(
          info: const UpdatePlatformInfo(
            platform: 'android',
            arch: 'arm64-v8a',
            variant: 'apk',
            packageName: 'sub.thewyj.uk.meridian',
            signingCertSha256: '79e5aa2bb331be421ffde5b8be7407275be4b71d7115dbbde0c008e73942322e',
          ),
          stageDir: tempDir,
          verifyResult: (
            ok: false,
            errorCode: AppUpdateErrorCode.apkSignatureMismatch,
            message: 'signer mismatch',
          ),
        ),
        httpClientFactory: () => _RoutingHttpClient((req) async {
          if (req.url.host == 'api.github.com') {
            return _bytesResp(utf8.encode(jsonEncode({
              'tag_name': 'v1.0.2',
              'draft': false,
              'prerelease': false,
              'assets': [
                {
                  'name': 'meridian-release-manifest.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.json',
                },
                {
                  'name': 'meridian-release-manifest.sig.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.sig.json',
                },
              ],
            })));
          }
          if (req.url.path.endsWith('meridian-release-manifest.json')) {
            return _bytesResp(fixture.manifestBytes);
          }
          if (req.url.path.endsWith('meridian-release-manifest.sig.json')) {
            return _bytesResp(fixture.sigBytes);
          }
          return _bytesResp(apkBytes);
        }),
      );
      addTearDown(svc.dispose);

      expect((await svc.checkForUpdates()).status, AppUpdateStatus.available);
      final dl = await svc.downloadSelectedAsset();
      expect(dl.status, AppUpdateStatus.failed);
      expect(dl.errorCode, AppUpdateErrorCode.apkSignatureMismatch);
      expect(tempDir.listSync(), isEmpty);
    });

    test('cold-start network failure never throws', () async {
      final svc = AppUpdateService(
        currentVersion: const SemanticAppVersion(major: 1, minor: 0, patch: 1, buildNumber: 20001),
        platformAdapter: _FakePlatformAdapter(
          info: const UpdatePlatformInfo(platform: 'windows', arch: 'x64', variant: 'installer'),
          stageDir: tempDir,
        ),
        httpClientFactory: () => _RoutingHttpClient((_) async {
          throw const SocketException('offline');
        }),
      );
      addTearDown(svc.dispose);

      await svc.checkOnColdStart();
      expect(svc.state.status, AppUpdateStatus.failed);
      expect(svc.state.errorCode, AppUpdateErrorCode.networkError);
    });

    test('rejects untrusted redirect host during download', () async {
      final payload = utf8.encode('good-bytes');
      final fixture = await _buildSignedFixture(
        tag: 'v1.0.2',
        version: '1.0.2',
        buildNumber: 20002,
        assets: [
          ReleaseManifestAsset(
            name: 'Meridian-1.0.2-windows-x64-setup.exe',
            platform: 'windows',
            arch: 'x64',
            variant: 'installer',
            size: payload.length,
            sha256: sha256.convert(payload).toString(),
            downloadUrl: 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/Meridian-1.0.2-windows-x64-setup.exe',
          ),
        ],
      );
      final svc = AppUpdateService(
        currentVersion: const SemanticAppVersion(major: 1, minor: 0, patch: 1, buildNumber: 20001),
        config: AppUpdateConfig(trustedKeys: [fixture.trustedKey]),
        platformAdapter: _FakePlatformAdapter(
          info: const UpdatePlatformInfo(platform: 'windows', arch: 'x64', variant: 'installer'),
          stageDir: tempDir,
          windowsInstallResult: (ok: true, errorCode: AppUpdateErrorCode.none, message: 'ok'),
        ),
        httpClientFactory: () => _RoutingHttpClient((req) async {
          if (req.url.host == 'api.github.com') {
            return _bytesResp(utf8.encode(jsonEncode({
              'tag_name': 'v1.0.2',
              'draft': false,
              'prerelease': false,
              'assets': [
                {
                  'name': 'meridian-release-manifest.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.json',
                },
                {
                  'name': 'meridian-release-manifest.sig.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.sig.json',
                },
              ],
            })));
          }
          if (req.url.path.endsWith('meridian-release-manifest.json')) {
            return _bytesResp(fixture.manifestBytes);
          }
          if (req.url.path.endsWith('meridian-release-manifest.sig.json')) {
            return _bytesResp(fixture.sigBytes);
          }
          return _bytesResp(
            const [],
            status: 302,
            headers: {'location': 'https://evil.example.invalid/setup.exe'},
          );
        }),
      );
      addTearDown(svc.dispose);

      expect((await svc.checkForUpdates()).status, AppUpdateStatus.available);
      final dl = await svc.downloadSelectedAsset();
      expect(dl.status, AppUpdateStatus.failed);
      expect(dl.errorCode, AppUpdateErrorCode.untrustedOrigin);
    });

    test('Android requires install permission before launching system installer', () async {
      final apkBytes = utf8.encode('valid-apk-bytes');
      final fixture = await _buildSignedFixture(
        tag: 'v1.0.2',
        version: '1.0.2',
        buildNumber: 20002,
        assets: [
          ReleaseManifestAsset(
            name: 'Meridian-1.0.2-android-arm64-v8a.apk',
            platform: 'android',
            arch: 'arm64-v8a',
            variant: 'apk',
            size: apkBytes.length,
            sha256: sha256.convert(apkBytes).toString(),
            downloadUrl: 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/Meridian-1.0.2-android-arm64-v8a.apk',
            packageName: 'sub.thewyj.uk.meridian',
            versionCode: 20002,
          ),
        ],
      );
      final adapter = _FakePlatformAdapter(
        info: const UpdatePlatformInfo(
          platform: 'android',
          arch: 'arm64-v8a',
          variant: 'apk',
          packageName: 'sub.thewyj.uk.meridian',
        ),
        stageDir: tempDir,
        canInstall: false,
        androidInstallResult: (ok: true, errorCode: AppUpdateErrorCode.none, message: 'launched'),
      );
      final svc = AppUpdateService(
        currentVersion: const SemanticAppVersion(major: 1, minor: 0, patch: 1, buildNumber: 20001),
        config: AppUpdateConfig(trustedKeys: [fixture.trustedKey]),
        platformAdapter: adapter,
        httpClientFactory: () => _RoutingHttpClient((req) async {
          if (req.url.host == 'api.github.com') {
            return _bytesResp(utf8.encode(jsonEncode({
              'tag_name': 'v1.0.2',
              'draft': false,
              'prerelease': false,
              'assets': [
                {
                  'name': 'meridian-release-manifest.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.json',
                },
                {
                  'name': 'meridian-release-manifest.sig.json',
                  'browser_download_url': 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.0.2/meridian-release-manifest.sig.json',
                },
              ],
            })));
          }
          if (req.url.path.endsWith('meridian-release-manifest.json')) {
            return _bytesResp(fixture.manifestBytes);
          }
          if (req.url.path.endsWith('meridian-release-manifest.sig.json')) {
            return _bytesResp(fixture.sigBytes);
          }
          return _bytesResp(apkBytes);
        }),
      );
      addTearDown(svc.dispose);

      expect((await svc.checkForUpdates()).status, AppUpdateStatus.available);
      expect((await svc.downloadSelectedAsset()).status, AppUpdateStatus.readyToInstall);

      final blocked = await svc.installUpdate();
      expect(blocked.status, AppUpdateStatus.permissionRequired);
      expect(adapter.androidInstallCalls, 0);

      adapter.canInstall = true;
      final launched = await svc.installUpdate();
      expect(launched.status, AppUpdateStatus.readyToInstall);
      expect(adapter.androidInstallCalls, 1);
    });
  });
}
