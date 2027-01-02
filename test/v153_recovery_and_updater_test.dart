import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/app_update_models.dart';
import 'package:thewyj_ui_prototype/core/app_update_service.dart';
import 'package:thewyj_ui_prototype/core/app_version.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/secure_credential_store.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/screens/subscriptions_list.dart';

class _FakeProtectedCredentialStore implements SecureCredentialStore {
  _FakeProtectedCredentialStore({this.failDecrypt = false});
  bool failDecrypt;

  @override
  bool get isHardwareOrOsProtected => true;

  @override
  String get backendLabel => 'FakeOSProtected';

  @override
  Future<String?> protect(String plaintext) async =>
      'dpapi1:${base64Encode(utf8.encode(plaintext))}';

  @override
  Future<String?> unprotect(String sealedValue) async {
    if (failDecrypt) return null;
    if (!sealedValue.startsWith('dpapi1:')) return null;
    return utf8.decode(base64Decode(sealedValue.substring(7)));
  }
}

class _FakeVerifiedWindowsAdapter
    implements UpdatePlatformAdapter, VerifiedWindowsInstallerAdapter {
  _FakeVerifiedWindowsAdapter({
    required this.tempDir,
    this.launchOk = true,
  });

  final Directory tempDir;
  final bool launchOk;
  String? lastInstallerPath;
  String? lastExpectedSha256;
  int launchCalls = 0;

  @override
  Future<UpdatePlatformInfo> detectPlatform() async => const UpdatePlatformInfo(
        platform: 'windows',
        arch: 'x64',
        variant: 'installer',
      );

  @override
  Future<Directory> stagingDirectory() async => tempDir;

  @override
  Future<bool> canInstallPackages() async => true;

  @override
  Future<void> openInstallPermissionSettings() async {}

  @override
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
      verifyAndroidApk({
    required String apkPath,
    required String expectedPackageName,
    required int minVersionCode,
    required String expectedCertSha256,
    required String expectedArch,
  }) async =>
          (ok: false, errorCode: AppUpdateErrorCode.unsupportedPlatform, message: '');

  @override
  Future<({bool ok, AppUpdateErrorCode errorCode, String message})>
      launchAndroidInstaller(String apkPath) async =>
          (ok: false, errorCode: AppUpdateErrorCode.unsupportedPlatform, message: '');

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
    launchCalls++;
    lastInstallerPath = installerPath;
    lastExpectedSha256 = expectedSha256;
    if (!launchOk) {
      return (
        ok: false,
        errorCode: AppUpdateErrorCode.installLaunchFailed,
        message: '模拟安装交接启动失败',
      );
    }
    return (
      ok: true,
      errorCode: AppUpdateErrorCode.none,
      message: '已启动交接助手',
    );
  }
}

void main() {
  const sampleFlowYaml = '''
mixed-port: 17890
mode: rule
proxies:
  - {"name": "SYNTH-Node-A", "type": "ss", "server": "198.51.100.1", "port": 8388, "cipher": "aes-256-gcm", "password": "synthetic-test-password"}
  - {"name": "SYNTH-Node-B", "type": "trojan", "server": "198.51.100.2", "port": 443, "password": "synthetic-test-password"}
proxy-groups:
  - name: "PROXY"
    type: select
    proxies:
      - "SYNTH-Node-A"
      - "SYNTH-Node-B"
      - DIRECT
rules:
  - MATCH,PROXY
''';

  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('meridian_v153_test_');
  });

  tearDown(() async {
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  group('Meridian version consistency', () {
    test('kMeridianSemanticVersion matches pubspec version metadata', () {
      expect(kMeridianVersionName, '2.0.0');
      expect(kMeridianBuildNumber, 20600);
      expect(kMeridianVersion, '2.0.0+20600');
      expect(kMeridianSemanticVersion.major, 2);
      expect(kMeridianSemanticVersion.minor, 0);
      expect(kMeridianSemanticVersion.patch, 0);
      expect(kMeridianSemanticVersion.buildNumber, 20600);
    });
  });

  group('Task 01: Profile recovery & persistence hardening', () {
    test('normal read and overwrite upgrade preserve url, name, and metadata',
        () async {
      final storage = '${tmp.path}\\profiles_root';
      final profilesDir = Directory('$storage\\profiles')
        ..createSync(recursive: true);
      final cachedYaml = File('${profilesDir.path}\\sub_syn_001.yaml')
        ..writeAsStringSync(sampleFlowYaml);
      final creds = _FakeProtectedCredentialStore();
      final indexFile = File('$storage\\profiles.json');
      indexFile.writeAsStringSync(jsonEncode({
        'activeProfileId': 'sub_syn_001',
        'profiles': [
          {
            'id': 'sub_syn_001',
            'name': 'Synthetic Remote',
            'sourceType': 'remoteUrl',
            'url': 'https://example.invalid/sub/token-placeholder',
            'cachedYamlPath': cachedYaml.path,
            'autoUpdate': true,
            'updateIntervalMinutes': 360,
            'proxyCount': 2,
          },
        ],
      }));

      final pm = ProfileManager(
        storageDir: storage,
        enableAutoUpdateTimer: false,
        credentialStore: creds,
        runtimeConfigPath: '',
      );
      await pm.initialize();
      await pm.waitForIdle();

      expect(pm.profilesLoadFailed, isFalse);
      expect(pm.profiles.length, 1);
      expect(pm.profiles.first.name, 'Synthetic Remote');
      expect(pm.profiles.first.url, 'https://example.invalid/sub/token-placeholder');
      expect(pm.profiles.first.autoUpdate, isTrue);
      expect(pm.profiles.first.updateIntervalMinutes, 360);

      // Plaintext URL should have been sealed on upgrade migration.
      final rawAfter = jsonDecode(indexFile.readAsStringSync()) as Map<String, dynamic>;
      final savedList = rawAfter['profiles'] as List;
      final savedItem = savedList.first as Map<String, dynamic>;
      expect(savedItem['url'], '');
      expect((savedItem['urlEnc'] as String).startsWith('dpapi1:'), isTrue);

      pm.dispose();
    });

    test('DPAPI decrypt failure retains urlEnc and surfaces honest error',
        () async {
      final storage = '${tmp.path}\\profiles_dpapi';
      final profilesDir = Directory('$storage\\profiles')
        ..createSync(recursive: true);
      final cachedYaml = File('${profilesDir.path}\\sub_syn_002.yaml')
        ..writeAsStringSync(sampleFlowYaml);
      final sealed =
          'dpapi1:${base64Encode(utf8.encode('https://example.invalid/secret'))}';
      final indexFile = File('$storage\\profiles.json');
      indexFile.writeAsStringSync(jsonEncode({
        'activeProfileId': 'sub_syn_002',
        'profiles': [
          {
            'id': 'sub_syn_002',
            'name': 'Encrypted Sub',
            'sourceType': 'remoteUrl',
            'url': '',
            'urlEnc': sealed,
            'cachedYamlPath': cachedYaml.path,
          },
        ],
      }));

      final pm = ProfileManager(
        storageDir: storage,
        enableAutoUpdateTimer: false,
        credentialStore: _FakeProtectedCredentialStore(failDecrypt: true),
        runtimeConfigPath: '',
      );
      await pm.initialize();

      expect(pm.profiles.length, 1);
      expect(pm.profiles.first.url, isEmpty);
      expect(pm.profiles.first.lastError, contains('解密'));
      expect(pm.profiles.first.lastError, contains('原加密数据已保留'));
      final onDisk = indexFile.readAsStringSync();
      expect(onDisk, contains(sealed));

      pm.dispose();
    });

    test('corrupt primary recovers from .previous and quarantines corrupt file',
        () async {
      final storage = '${tmp.path}\\profiles_prev';
      final profilesDir = Directory('$storage\\profiles')
        ..createSync(recursive: true);
      final cachedYaml = File('${profilesDir.path}\\sub_syn_003.yaml')
        ..writeAsStringSync(sampleFlowYaml);
      final validJson = jsonEncode({
        'activeProfileId': 'sub_syn_003',
        'profiles': [
          {
            'id': 'sub_syn_003',
            'name': 'Backup Healthy',
            'sourceType': 'localFile',
            'cachedYamlPath': cachedYaml.path,
          },
        ],
      });
      File('$storage\\profiles.json').writeAsStringSync('{corrupt-json!!!');
      File('$storage\\profiles.json.previous').writeAsStringSync(validJson);

      final pm = ProfileManager(
        storageDir: storage,
        enableAutoUpdateTimer: false,
        credentialStore: InMemoryCredentialStore(),
        runtimeConfigPath: '',
      );
      await pm.initialize();
      await pm.waitForIdle();

      expect(pm.profilesLoadFailed, isFalse);
      expect(pm.profiles.length, 1);
      expect(pm.profiles.first.name, 'Backup Healthy');
      final quarantined = Directory(storage)
          .listSync()
          .where((e) => e.path.contains('profiles.json.corrupt.'))
          .toList();
      expect(quarantined, isNotEmpty);

      pm.dispose();
    });

    test('both primary and .previous corrupt enables write protection', () async {
      final storage = '${tmp.path}\\profiles_corrupt';
      Directory(storage).createSync(recursive: true);
      File('$storage\\profiles.json').writeAsStringSync('not-json');
      File('$storage\\profiles.json.previous').writeAsStringSync('also-bad');
      final runtimeFile = File('${tmp.path}\\runtime_config.yaml')
        ..writeAsStringSync(sampleFlowYaml);

      final pm = ProfileManager(
        storageDir: storage,
        enableAutoUpdateTimer: false,
        credentialStore: InMemoryCredentialStore(),
        runtimeConfigPath: runtimeFile.path,
      );
      await pm.initialize();

      expect(pm.profilesLoadFailed, isTrue);
      expect(pm.profiles, isEmpty);
      // Must NOT reconcile over corrupt state or erase .previous.
      expect(File('$storage\\profiles.json.previous').readAsStringSync(), 'also-bad');
      pm.dispose();
    });

    test('orphan runtime config reconciles as localFile without fake URL',
        () async {
      final storage = '${tmp.path}\\profiles_orphan';
      final runtimeFile = File('${tmp.path}\\runtime_config.yaml')
        ..writeAsStringSync(sampleFlowYaml);

      final pm = ProfileManager(
        storageDir: storage,
        enableAutoUpdateTimer: false,
        credentialStore: InMemoryCredentialStore(),
        runtimeConfigPath: runtimeFile.path,
      );
      await pm.initialize();
      await pm.waitForIdle();

      expect(pm.profilesLoadFailed, isFalse);
      expect(pm.profiles.length, 1);
      final recovered = pm.profiles.first;
      expect(recovered.sourceType, SubscriptionSourceType.localFile);
      expect(recovered.url, isEmpty);
      expect(recovered.proxyCount, 2);
      expect(recovered.localSourcePath, runtimeFile.path);
      expect(File(recovered.cachedYamlPath).existsSync(), isTrue);

      pm.dispose();
    });

    test('explicit empty profiles.json does NOT resurrect runtime config',
        () async {
      final storage = '${tmp.path}\\profiles_empty_explicit';
      Directory(storage).createSync(recursive: true);
      File('$storage\\profiles.json').writeAsStringSync(jsonEncode({
        'activeProfileId': '',
        'profiles': [],
      }));
      final runtimeFile = File('${tmp.path}\\runtime_config.yaml')
        ..writeAsStringSync(sampleFlowYaml);

      final pm = ProfileManager(
        storageDir: storage,
        enableAutoUpdateTimer: false,
        credentialStore: InMemoryCredentialStore(),
        runtimeConfigPath: runtimeFile.path,
      );
      await pm.initialize();

      expect(pm.profilesLoadFailed, isFalse);
      expect(pm.profiles, isEmpty);
      pm.dispose();
    });

    testWidgets('SubscriptionsList warns on profilesLoadFailed instead of empty',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SubscriptionsList(
              profiles: const [],
              applyState: const BackendProfileApplyState(),
              running: false,
              updating: const {},
              pending: null,
              busy: false,
              onImport: () {},
              onUpdateAll: () {},
              onTool: (_) {},
              onAction: (_, _) {},
              recipeCount: 0,
              profilesLoadFailed: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('订阅索引读取失败'), findsOneWidget);
      expect(find.text('还没有订阅'), findsNothing);
      expect(find.textContaining('写保护'), findsOneWidget);
    });
  });

  group('Task 02: Verified Windows update handoff sequencing', () {
    Future<AppUpdateService> createReadyService({
      required _FakeVerifiedWindowsAdapter adapter,
      required Future<void> Function() beforeTakeover,
      required Future<void> Function() afterLaunch,
    }) async {
      final ed = Ed25519();
      final kp = await ed.newKeyPair();
      final pub = await kp.extractPublicKey();
      final installerBytes = utf8.encode('synthetic-verified-installer-payload');
      final installerSha = sha256.convert(installerBytes).toString();
      final nextPatch = kMeridianSemanticVersion.patch + 1;
      final nextBuild = kMeridianSemanticVersion.buildNumber + 1;
      final nextVer =
          '${kMeridianSemanticVersion.major}.${kMeridianSemanticVersion.minor}.$nextPatch';
      final tag = 'v$nextVer';
      final assetName = 'Meridian-$nextVer-windows-x64-setup.exe';
      final dlUrl =
          'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/$tag/$assetName';

      final manifest = SignedReleaseManifest(
        schemaVersion: 1,
        product: 'Meridian',
        channel: 'stable',
        tag: tag,
        version: nextVer,
        buildNumber: nextBuild,
        publishedAt: '2027-01-02T00:00:00Z',
        notes: 'Test release',
        assets: [
          ReleaseManifestAsset(
            name: assetName,
            platform: 'windows',
            arch: 'x64',
            variant: 'installer',
            size: installerBytes.length,
            sha256: installerSha,
            downloadUrl: dlUrl,
          ),
        ],
      );
      final manifestBytes =
          utf8.encode(jsonEncode(manifest.toJson()));
      final sig = await ed.sign(
        manifest.canonicalBytesForSigning(),
        keyPair: kp,
      );
      final sigEnvelope = jsonEncode({
        'algorithm': 'Ed25519',
        'keyId': 'test-key-1',
        'manifestSha256': sha256.convert(manifestBytes).toString(),
        'signatureBase64': base64Encode(sig.bytes),
      });

      final client = MockClient((req) async {
        final u = req.url.toString();
        if (u.endsWith('/releases/latest')) {
          return http.Response(
            jsonEncode({
              'tag_name': tag,
              'draft': false,
              'prerelease': false,
              'body': 'Test notes',
              'assets': [
                {
                  'name': 'meridian-release-manifest.json',
                  'browser_download_url':
                      'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/$tag/meridian-release-manifest.json',
                },
                {
                  'name': 'meridian-release-manifest.sig.json',
                  'browser_download_url':
                      'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/$tag/meridian-release-manifest.sig.json',
                },
                {
                  'name': assetName,
                  'browser_download_url': dlUrl,
                },
              ],
            }),
            200,
          );
        }
        if (u.endsWith('meridian-release-manifest.json')) {
          return http.Response.bytes(manifestBytes, 200);
        }
        if (u.endsWith('meridian-release-manifest.sig.json')) {
          return http.Response(sigEnvelope, 200);
        }
        if (u == dlUrl) {
          return http.Response.bytes(installerBytes, 200);
        }
        return http.Response('not found', 404);
      });

      final svc = AppUpdateService(
        currentVersion: kMeridianSemanticVersion,
        config: AppUpdateConfig(
          trustedKeys: [
            TrustedReleaseKey(
              keyId: 'test-key-1',
              publicKeyBase64: base64Encode(pub.bytes),
            ),
          ],
        ),
        platformAdapter: adapter,
        httpClientFactory: () => client,
        beforeInstallReleaseTakeover: beforeTakeover,
        afterWindowsInstallerLaunched: afterLaunch,
      );
      await svc.checkForUpdates(manual: true);
      expect(svc.state.status, AppUpdateStatus.available);
      await svc.downloadSelectedAsset();
      expect(svc.state.status, AppUpdateStatus.readyToInstall);
      return svc;
    }

    test('passes expected SHA-256 and sequences takeover -> handoff -> quit',
        () async {
      final order = <String>[];
      final adapter = _FakeVerifiedWindowsAdapter(tempDir: tmp, launchOk: true);
      final svc = await createReadyService(
        adapter: adapter,
        beforeTakeover: () async => order.add('takeover'),
        afterLaunch: () async => order.add('quit'),
      );

      final res = await svc.installUpdate();
      expect(res.status, AppUpdateStatus.readyToInstall);
      expect(adapter.launchCalls, 1);
      expect(adapter.lastExpectedSha256, hasLength(64));
      expect(
        adapter.lastExpectedSha256,
        sha256
            .convert(utf8.encode('synthetic-verified-installer-payload'))
            .toString(),
      );
      expect(order, ['takeover', 'quit']);
      svc.dispose();
    });

    test('failed handoff does NOT quit app and exposes recovery hint', () async {
      var quitCalled = false;
      final adapter = _FakeVerifiedWindowsAdapter(tempDir: tmp, launchOk: false);
      final svc = await createReadyService(
        adapter: adapter,
        beforeTakeover: () async {},
        afterLaunch: () async => quitCalled = true,
      );

      final res = await svc.installUpdate();
      expect(res.status, AppUpdateStatus.failed);
      expect(res.errorCode, AppUpdateErrorCode.installLaunchFailed);
      expect(res.recoveryHint, contains('订阅与设置均已保留'));
      expect(quitCalled, isFalse);
      svc.dispose();
    });
  });
}
