import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/secure_credential_store.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/task13/dav.dart';
import 'package:thewyj_ui_prototype/task13/lan.dart';
import 'package:thewyj_ui_prototype/task13/records.dart';
import 'package:thewyj_ui_prototype/task13/storage.dart';

void main() {
  test('constantTimeEquals compares accurately without early short-circuit', () {
    expect(constantTimeEquals('abcdef1234', 'abcdef1234'), isTrue);
    expect(constantTimeEquals('abcdef1234', 'abcdef1235'), isFalse);
    expect(constantTimeEquals('abc', 'abcd'), isFalse);
    expect(constantTimeEquals('', ''), isTrue);
  });

  test('LogRedactor.sanitizeError scrubs user paths, tokens, and URLs', () {
    const subUrl = 'https://sub.example.invalid/api/v1/client/subscribe?token=SECRET_XYZ_99';
    LogRedactor.registerSensitiveValue(subUrl);
    try {
      final raw =
          r'FileSystemException: C:\Users\Alice\AppData\Roaming\sub.yaml failed for '
          '$subUrl with Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig and /data/user/0/sub.thewyj.uk.meridian/files';
      final clean = LogRedactor.sanitizeError(raw);
      expect(clean, isNot(contains('SECRET_XYZ_99')));
      expect(clean, isNot(contains('Alice')));
      expect(clean, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
      expect(clean, isNot(contains('/data/user/0/')));
      expect(clean, contains('<USER_DIR>'));
      expect(clean, contains('<APP_DIR>'));
    } finally {
      LogRedactor.unregisterSensitiveValue(subUrl);
    }
  });

  test('safeLoadYamlNode blocks alias bomb, deep nesting, multi-doc, and NUL', () {
    expect(
      () => safeLoadYamlNode('a: &a [*a]'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => safeLoadYamlNode('x: ${"[" * 40}1${"]" * 40}'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => safeLoadYamlNode('a: 1\n---\nb: 2'),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => safeLoadYamlNode('a: "hello\u0000world"'),
      throwsA(isA<FormatException>()),
    );
    final ok = safeLoadYamlNode('mixed-port: 17890\nproxies: []\n');
    expect(ok, isNotNull);
  });

  test('PlatformCredentialStore protects subscription URLs at rest (Windows DPAPI)', () async {
    if (!Platform.isWindows) return;
    final store = PlatformCredentialStore();
    expect(store.isHardwareOrOsProtected, isTrue);
    const secretUrl = 'https://example.invalid/private?token=dpapi_test_12345';
    final sealed = await store.protect(secretUrl);
    expect(sealed, isNotNull);
    expect(sealed, startsWith(PlatformCredentialStore.dpapiPrefix));
    expect(sealed, isNot(contains('dpapi_test_12345')));
    final plain = await store.unprotect(sealed!);
    expect(plain, secretUrl);

    final dir = await Directory.systemTemp.createTemp('t15-pm-dpapi-');
    try {
      final pm = ProfileManager(
        storageDir: dir.path,
        enableAutoUpdateTimer: false,
      );
      await pm.initialize();
      final p = await pm.importFromText(
        text: 'proxies: []\nproxy-groups: []\nrules:\n  - MATCH,DIRECT\n',
        name: 'TestSub',
        forceSourceType: SubscriptionSourceType.remoteUrl,
      );
      await pm.editProfileMetadata(id: p.id, url: secretUrl);
      await pm.waitForIdle();
      final indexText = File('${dir.path}/profiles.json').readAsStringSync();
      expect(indexText, isNot(contains('dpapi_test_12345')));
      expect(indexText, contains('urlEnc'));

      // Reload verifies decryption roundtrip!
      final pm2 = ProfileManager(
        storageDir: dir.path,
        enableAutoUpdateTimer: false,
      );
      await pm2.initialize();
      expect(pm2.profiles.single.url, secretUrl);
      pm.dispose();
      pm2.dispose();
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('ProfileManager rejects path traversal entries inside profiles.json', () async {
    final dir = await Directory.systemTemp.createTemp('t15-pm-path-');
    try {
      final evilIndex = File('${dir.path}/profiles.json');
      evilIndex.writeAsStringSync(jsonEncode({
        'activeProfileId': 'evil',
        'profiles': [
          {
            'id': 'evil',
            'name': 'Evil',
            'sourceType': 'localFile',
            'cachedYamlPath': '${dir.path}/../../etc/passwd',
            'url': '',
          },
        ],
      }));
      final pm = ProfileManager(
        storageDir: dir.path,
        enableAutoUpdateTimer: false,
        credentialStore: InMemoryCredentialStore(),
      );
      await pm.initialize();
      expect(pm.profiles, isEmpty);
      pm.dispose();
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('LAN interface listing + loopback UDP discovery work cleanly', () async {
    final nics = await listPrivateInterfaces();
    // Each returned IP must strictly be private IPv4 (non-loopback).
    for (final nic in nics) {
      expect(privateAddress(nic.address), isTrue);
      expect(nic.address.isLoopback, isFalse);
      expect(nic.name, isNotEmpty);
    }

    final dir = await Directory.systemTemp.createTemp('t13-udp-');
    try {
      final v = await Vault.unlock(File('${dir.path}/v'), token());
      final lan = Lan(v, (_, _) async => false);
      addTearDown(lan.close);
      await lan.listen(InternetAddress.loopbackIPv4);
      lan.invite();
      const testUdpPort = 47919;
      await lan.advertise(discoveryPort: testUdpPort);
      final found = await Lan.discover(
        discoveryPort: testUdpPort,
        targetAddress: InternetAddress.loopbackIPv4,
        timeout: const Duration(milliseconds: 350),
      );
      expect(found, contains('127.0.0.1:${lan.port}'));
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('SettingsHub CLI overrides win on startup & safe auto-apply isolates platform state', () async {
    final dir = await Directory.systemTemp.createTemp('t13-hub-');
    try {
      // Seed persisted light + simple.
      final seedState = PrototypeState(
        runtimeMode: RuntimeMode.simulation,
        preferencesStore: InMemoryUiPreferencesStore(initialMode: UiMode.simple),
      );
      final seedHub = SettingsHub(seedState, dir, android: false);
      seedHub.change({'theme': 'light', 'mode': 'simple', 'motion': 'full'});
      seedHub.dispose();
      seedState.dispose();

      // Reopen with CLI overrides (dark + pro + reducedMotion).
      final state = PrototypeState(
        runtimeMode: RuntimeMode.simulation,
        preferencesStore: InMemoryUiPreferencesStore(initialMode: UiMode.simple),
      );
      final hub = SettingsHub(
        state,
        dir,
        android: false,
        cliThemeOverride: ThemeMode.dark,
        cliModeOverride: UiMode.pro,
        cliReducedMotionOverride: true,
      );
      expect(state.themeMode, ThemeMode.dark);
      expect(state.uiMode, UiMode.pro);
      expect(state.reducedMotionOverride, isTrue);
      // Persisted store was NOT clobbered by CLI overrides.
      expect(hub.prefs['theme'], 'light');
      expect(hub.prefs['mode'], 'simple');

      // Test safe auto-apply only runs when authorized + opted in.
      final pass = token();
      await hub.unlock(pass, (_, _) async => true);
      hub.change({'autoApplySafe': true});
      hub.target = 'mock-peer-id';
      final before = Map<String, RecordItem>.from(hub.vault!.items);
      await hub.vault!.edit([
        (Kind.setting, 'theme', {'value': 'dark'}),
        (Kind.yaml, 'y1', {'name': 'cfg', 'yaml': 'proxies: []\nrules: [MATCH]'}),
      ]);
      final appliedCount = hub.applySafeChangesFromSync(before);
      expect(appliedCount, 1); // Only safe setting applied, NOT YAML!
      expect(state.themeMode, ThemeMode.dark);
      await hub.lock();
      hub.dispose();
      state.dispose();
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('WebDAV anti-rollback rejects replayed older valid ciphertext', () async {
    final dir = await Directory.systemTemp.createTemp('t15-dav-rev-');
    final server = await Process.start(
      'py',
      ['tool/task13_dav.py'],
      environment: Directory(r'C:\dev\wyj-ref13-dav').existsSync()
          ? {'PYTHONPATH': r'C:\dev\wyj-ref13-dav'}
          : null,
    );
    final lines = server.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    final it = StreamIterator(lines);
    addTearDown(() async {
      server.stdin.writeln('exit');
      await server.stdin.close();
      await server.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          server.kill();
          return -1;
        },
      );
      await dir.delete(recursive: true);
    });
    expect(await it.moveNext(), isTrue);
    final fixture = jsonDecode(it.current) as Map<String, dynamic>;
    final uri = Uri.parse('https://127.0.0.1:${fixture['port']}/');
    final trust = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificates(fixture['cert'] as String);
    final pass = token();
    final a = await Vault.unlock(File('${dir.path}/a'), pass);
    final b = await Vault.unlock(File('${dir.path}/b'), pass);
    final davA = WebDav(a, uri, 'revtest', 'fixture', fixture['password'] as String, pass, trust: trust);
    final davB = WebDav(b, uri, 'revtest', 'fixture', fixture['password'] as String, pass, trust: trust);

    await a.put(Kind.favorite, 'n1', {'name': 'node-1'});
    expect(await davA.sync(), '已上传');
    final blob = File('${fixture['root']}/revtest/data-v1.wyj');
    final oldCiphertext = blob.readAsBytesSync(); // rev = 1

    await a.put(Kind.favorite, 'n2', {'name': 'node-2'});
    expect(await davA.sync(), '已上传'); // rev = 2
    expect(await davB.sync(), '已核对'); // b learns rev = 2

    // Simulate malicious server rolling back the file to old valid rev = 1 ciphertext.
    blob.writeAsBytesSync(oldCiphertext);
    final davBFresh = WebDav(b, uri, 'revtest', 'fixture', fixture['password'] as String, pass, trust: trust);
    await expectLater(davBFresh.sync(), throwsA(isA<DavFailure>()));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
