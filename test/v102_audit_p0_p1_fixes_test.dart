import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/ip_lookup.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/secure_credential_store.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';

class _FakeWinInetAdapter implements WinInetAdapter {
  WinInetSnapshot current = const WinInetSnapshot(
    flags: WinInetSnapshot.proxyTypeDirect,
  );
  int applyCount = 0;

  @override
  bool get isSupported => true;

  @override
  WinInetSnapshot queryCurrentProxy() => current;

  @override
  bool applyManualProxy({
    required String host,
    required int port,
    required String bypassList,
  }) {
    applyCount++;
    current = WinInetSnapshot(
      flags: WinInetSnapshot.proxyTypeDirect | WinInetSnapshot.proxyTypeProxy,
      proxyServer: '$host:$port',
      proxyOverride: bypassList,
    );
    return true;
  }

  @override
  bool applyPacProxy({required String pacUrl}) {
    applyCount++;
    current = WinInetSnapshot(
      flags:
          WinInetSnapshot.proxyTypeDirect |
          WinInetSnapshot.proxyTypeAutoProxyUrl,
      autoConfigUrl: pacUrl,
    );
    return true;
  }

  @override
  bool applySnapshot(WinInetSnapshot snapshot) {
    applyCount++;
    current = snapshot;
    return true;
  }

  @override
  bool disableProxy() {
    applyCount++;
    current = const WinInetSnapshot(flags: WinInetSnapshot.proxyTypeDirect);
    return true;
  }

  @override
  List<ListeningPortOwner> listListeningPorts({int? filterPort}) => const [];

  @override
  List<String> detectOtherProxyProcesses({int? ownCorePid}) => const [];

  @override
  bool isPidAlive(int pid) => false;
}

class _FakeTunEnv implements WindowsTunEnvironment {
  bool adapterUp = false;

  @override
  bool get isSupported => true;

  @override
  WindowsTunPrivilegeStatus checkPrivilege() =>
      const WindowsTunPrivilegeStatus(
        isElevatedAdmin: true,
        helperServicePresent: false,
        helperServiceRunning: false,
      );

  @override
  List<WindowsNetworkAdapter> listAdapters() => [
    if (adapterUp)
      const WindowsNetworkAdapter(
        index: 50,
        name: 'Meridian-TUN',
        description: 'Wintun Userspace Tunnel',
        isUp: true,
        ipv4Addresses: ['172.19.0.1'],
        ifType: 53,
      ),
  ];

  @override
  List<WindowsRouteEntry> listDefaultRoutes() => const [];

  @override
  List<String> detectOtherProxyProcesses() => const [];

  @override
  ElevationLaunchResult requestElevationRelaunchWithStatus({
    List<String> extraArgs = const [],
  }) => const ElevationLaunchResult(status: ElevationLaunchStatus.accepted);

  @override
  bool requestElevationRelaunch() => true;

  @override
  bool isPidAlive(int pid) => false;
}

class _FailingProtectedStore implements SecureCredentialStore {
  bool failProtect = false;
  bool failUnprotect = false;
  final Map<String, String> _vault = {};
  int _seq = 0;

  @override
  bool get isHardwareOrOsProtected => true;

  @override
  String get backendLabel => 'FakeProtected (test-only)';

  @override
  Future<String?> protect(String plaintext) async {
    if (failProtect) return null;
    final k = 'enc:${++_seq}';
    _vault[k] = plaintext;
    return k;
  }

  @override
  Future<String?> unprotect(String sealed) async {
    if (failUnprotect) return null;
    return _vault[sealed];
  }
}

void main() {
  test('isPublicIpAddress rejects fake-IP, reserved, docs, and mapped non-public IPv6', () {
    for (final ip in [
      '198.18.0.1',
      '198.19.255.254',
      '240.0.0.1',
      '255.255.255.255',
      '192.0.0.1',
      '100::1',
      '2001:db8::1',
      '::ffff:127.0.0.1',
      '::ffff:10.0.0.1',
      '::ffff:198.18.0.5',
    ]) {
      expect(isPublicIpAddress(ip), isFalse, reason: ip);
    }
    for (final ip in [
      '1.1.1.1',
      '8.8.8.8',
      '2606:4700:4700::1111',
      '::ffff:1.1.1.1',
    ]) {
      expect(isPublicIpAddress(ip), isTrue, reason: ip);
    }
  });

  test('PendingTunIntentStore.consume keeps valid intent on token mismatch', () async {
    final dir = await Directory.systemTemp.createTemp('v102-intent-');
    addTearDown(() async => dir.delete(recursive: true));
    final store = PendingTunIntentStore(
      fileOverride: File('${dir.path}/pending.json'),
    );
    await store.write(
      PendingTunIntent(
        intentToken: 'good-token-123',
        sourcePid: pid,
        requestedAtIso: DateTime.now().toIso8601String(),
        tunConfig: const WindowsTunConfig(),
      ),
    );
    expect(await store.consume(expectedToken: 'wrong-token'), isNull);
    final consumed = await store.consume(expectedToken: 'good-token-123');
    expect(consumed, isNotNull);
    expect(consumed!.intentToken, 'good-token-123');
    expect(await store.read(), isNull);
  });

  test('WindowsTunManager.disable keeps enabled & journal when core fails and adapter remains UP', () async {
    final dir = await Directory.systemTemp.createTemp('v102-tun-');
    addTearDown(() async => dir.delete(recursive: true));
    final journal = File('${dir.path}/tun_journal.json');
    final env = _FakeTunEnv();
    final mgr = WindowsTunManager(
      environment: env,
      journalFileOverride: journal,
    );
    addTearDown(mgr.dispose);

    final en = await mgr.enable(
      coreRunning: true,
      applyToCore: (_) async {
        env.adapterUp = true;
        return (success: true, error: '');
      },
    );
    expect(en.success, isTrue);
    expect(mgr.isEnabled, isTrue);
    expect(journal.existsSync(), isTrue);

    final disFail = await mgr.disable(
      applyToCore: (_) async => (success: false, error: 'ipc timeout'),
    );
    expect(disFail.success, isFalse);
    expect(mgr.isEnabled, isTrue);
    expect(journal.existsSync(), isTrue);

    final disOk = await mgr.disable(
      applyToCore: (_) async {
        env.adapterUp = false;
        return (success: true, error: '');
      },
    );
    expect(disOk.success, isTrue);
    expect(mgr.isEnabled, isFalse);
    expect(journal.existsSync(), isFalse);
  });

  test('WindowsSystemProxyManager.disableAndRestore does not overwrite third-party proxy', () async {
    final dir = await Directory.systemTemp.createTemp('v102-proxy-');
    addTearDown(() async => dir.delete(recursive: true));
    final adapter = _FakeWinInetAdapter();
    final mgr = WindowsSystemProxyManager(
      adapter: adapter,
      journal: ProxyRecoveryJournal(
        fileOverride: File('${dir.path}/sysproxy_journal.json'),
      ),
    );
    addTearDown(mgr.dispose);

    final en = await mgr.enable(port: 17890, coreRunning: true);
    expect(en.success, isTrue);
    expect(mgr.appliedByUs, isTrue);

    // Third-party proxy (e.g. Clash Party) takes over WinINet externally.
    adapter.current = const WinInetSnapshot(
      flags: WinInetSnapshot.proxyTypeDirect | WinInetSnapshot.proxyTypeProxy,
      proxyServer: '127.0.0.1:7890',
    );
    final beforeCount = adapter.applyCount;
    final res = await mgr.disableAndRestore();
    expect(res.success, isTrue);
    expect(adapter.applyCount, beforeCount);
    expect(adapter.current.proxyServer, '127.0.0.1:7890');
    expect(mgr.appliedByUs, isFalse);
  });

  test('ProfileManager retains urlEnc on transient decrypt failure and fails closed on protect failure', () async {
    final dir = await Directory.systemTemp.createTemp('v102-pm-');
    addTearDown(() async => dir.delete(recursive: true));
    final store = _FailingProtectedStore();
    const secretUrl = 'https://example.invalid/sub?token=KEEP_ME_SAFE';

    final pm1 = ProfileManager(
      storageDir: dir.path,
      enableAutoUpdateTimer: false,
      credentialStore: store,
    );
    await pm1.initialize();
    final p = await pm1.importFromText(
      text: 'proxies: []\nproxy-groups: []\nrules:\n  - MATCH,DIRECT\n',
      name: 'Sub1',
      forceSourceType: SubscriptionSourceType.remoteUrl,
    );
    await pm1.editProfileMetadata(id: p.id, url: secretUrl);
    await pm1.waitForIdle();
    final raw1 = jsonDecode(File('${dir.path}/profiles.json').readAsStringSync());
    final firstEnc = raw1['profiles'][0]['urlEnc'] as String;
    expect(firstEnc, isNotEmpty);
    pm1.dispose();

    // Simulate transient OS keystore decrypt failure on load, then trigger save.
    store.failUnprotect = true;
    final pm2 = ProfileManager(
      storageDir: dir.path,
      enableAutoUpdateTimer: false,
      credentialStore: store,
    );
    await pm2.initialize();
    await pm2.editProfileMetadata(id: p.id, name: 'Sub1-Renamed');
    await pm2.waitForIdle();
    final raw2 = jsonDecode(File('${dir.path}/profiles.json').readAsStringSync());
    expect(raw2['profiles'][0]['urlEnc'], firstEnc);
    pm2.dispose();

    // Simulate protect() failure -> must NOT silently write plaintext URL to disk.
    store
      ..failUnprotect = false
      ..failProtect = true;
    final pm3 = ProfileManager(
      storageDir: dir.path,
      enableAutoUpdateTimer: false,
      credentialStore: store,
    );
    await pm3.initialize();
    await expectLater(
      pm3.editProfileMetadata(
        id: p.id,
        url: 'https://example.invalid/sub?token=PLAINTEXT_MUST_NOT_LEAK',
      ),
      throwsA(isA<StateError>()),
    );
    final diskText = File('${dir.path}/profiles.json').readAsStringSync();
    expect(diskText, isNot(contains('PLAINTEXT_MUST_NOT_LEAK')));
    pm3.dispose();
  });

  test('DnsDiagnosticsService rejects spoofed UDP response with mismatched txId', () async {
    final sock = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(sock.close);
    sock.listen((event) {
      if (event != RawSocketEvent.read) return;
      final dg = sock.receive();
      if (dg == null || dg.data.length < 12) return;
      final forged = List<int>.from(dg.data);
      // Corrupt transaction ID and mark as standard response (QR=1, NOERROR).
      forged[0] ^= 0xFF;
      forged[1] ^= 0xFF;
      forged[2] = 0x81;
      forged[3] = 0x80;
      sock.send(forged, dg.address, dg.port);
    });

    final result = await DnsDiagnosticsService.query(
      domain: 'example.com',
      type: DnsQueryType.a,
      server: 'udp://127.0.0.1:${sock.port}',
      timeout: const Duration(milliseconds: 400),
    );
    expect(result.success, isFalse);
  });
}
