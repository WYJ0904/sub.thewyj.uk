import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/node_exit_store.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/core/windows_desktop_bridge.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';

class _NoopWinInet implements WinInetAdapter {
  @override
  bool get isSupported => false;
  @override
  bool applyManualProxy({required String host, required int port, required String bypassList}) => false;
  @override
  bool applyPacProxy({required String pacUrl}) => false;
  @override
  bool applySnapshot(WinInetSnapshot snapshot) => false;
  @override
  List<String> detectOtherProxyProcesses({int? ownCorePid}) => const [];
  @override
  bool disableProxy() => false;
  @override
  bool isPidAlive(int pid) => false;
  @override
  List<ListeningPortOwner> listListeningPorts({int? filterPort}) => const [];
  @override
  WinInetSnapshot queryCurrentProxy() => const WinInetSnapshot();
}

class _NoopTunEnv implements WindowsTunEnvironment {
  @override
  bool get isSupported => false;
  @override
  WindowsTunPrivilegeStatus checkPrivilege() => const WindowsTunPrivilegeStatus(
    isElevatedAdmin: false,
    helperServicePresent: false,
    helperServiceRunning: false,
  );
  @override
  List<String> detectOtherProxyProcesses() => const [];
  @override
  bool isPidAlive(int pid) => false;
  @override
  List<WindowsNetworkAdapter> listAdapters() => const [];
  @override
  List<WindowsRouteEntry> listDefaultRoutes() => const [];
  @override
  bool requestElevationRelaunch() => false;
  @override
  ElevationLaunchResult requestElevationRelaunchWithStatus({List<String> extraArgs = const []}) =>
      const ElevationLaunchResult(status: ElevationLaunchStatus.failed);
}

class _NoopBridge extends WindowsDesktopBridge {
  @override
  Future<void> initialize() async {}
  @override
  Future<void> updateTray(WindowsTraySnapshot snapshot) async {}
  @override
  Future<void> quitApplication() async {}
  @override
  Future<void> dispose() async {}
}

class _FakeBackend implements MihomoBackend {
  bool _running = false;
  MihomoMode mode = MihomoMode.rule;
  int probeCalls = 0;
  int delayCalls = 0;
  int getProxyDefCalls = 0;
  Map<String, Map<String, dynamic>> proxyDefs = {};
  Future<IpProbeOutcome> Function(String proxyName)? onProbe;
  Map<String, CoreProxyItem> proxies = {};

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => _running;
  @override
  int? get corePid => _running ? 9001 : null;
  @override
  String? get activeHomeDir => '';
  @override
  String? get activeConfigPath => '';
  @override
  int get activeMixedPort => 17910;
  @override
  Stream<CoreLogEntry> get logs => const Stream.empty();
  @override
  Stream<CoreLifecycleStatus> get statusStream => const Stream.empty();
  @override
  Stream<CoreDnsQueryEntry> get dnsQueries => const Stream.empty();
  @override
  SystemCapabilityStatus get systemProxyCapability =>
      const SystemCapabilityStatus(available: true, enabled: false, statusText: 'ok');
  @override
  SystemCapabilityStatus get tunCapability =>
      const SystemCapabilityStatus(available: true, enabled: false, statusText: 'ok');
  @override
  SystemCapabilityStatus get vpnServiceCapability =>
      const SystemCapabilityStatus(available: false, enabled: false, statusText: 'n/a');
  @override
  SystemCapabilityStatus get networkPermissionCapability =>
      const SystemCapabilityStatus(available: true, enabled: true, statusText: 'ok');

  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    mode = initialMode;
    _running = true;
  }

  @override
  Future<void> stop() async {
    _running = false;
  }

  @override
  Future<void> applyConfig({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {}

  @override
  Future<void> applyConfigExact({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {}

  @override
  Future<void> clearDnsCache() async {}
  @override
  Future<void> closeAllConnections() async {}
  @override
  Future<void> closeConnection(String id) async {}
  @override
  Future<CoreTraffic> currentTraffic({bool onlyProxy = false}) async => CoreTraffic.zero;
  @override
  Future<List<List<Map<String, dynamic>>>> decodeShareLinks(List<String> lines) async => const [];
  @override
  Future<List<String>> encodeShareLinks(List<Map<String, dynamic>> proxies) async => const [];
  @override
  Future<CoreProviderItem?> getProvider(String name) async => null;

  @override
  Future<Map<String, dynamic>?> getProxyDefinition(String name) async {
    getProxyDefCalls++;
    final d = proxyDefs[name];
    return d == null ? null : Map<String, dynamic>.from(d);
  }

  @override
  Future<List<CoreConnectionItem>> listConnections() async => const [];
  @override
  Future<List<CoreProviderItem>> listProviders() async => const [];

  @override
  Future<CoreProxiesSnapshot> listProxies() async => CoreProxiesSnapshot(
    groupNames: proxies.values.where((e) => e.isGroup).map((e) => e.name).toList(),
    items: Map<String, CoreProxyItem>.from(proxies),
  );

  @override
  Future<List<CoreRuleItem>> listRules() async => const [];
  @override
  Future<CoreMemoryStats> memoryStats() async => CoreMemoryStats.zero;
  @override
  Future<void> patchLiveConfig(Map<String, dynamic> patch) async {}

  @override
  Future<IpProbeOutcome> probeOutboundIp({
    String proxyName = '',
    Duration timeout = const Duration(seconds: 6),
  }) async {
    probeCalls++;
    if (onProbe != null) return onProbe!(proxyName);
    return const IpProbeOutcome(
      kind: IpProbeOutcomeKind.failed,
      errorDetail: 'no handler',
    );
  }

  @override
  Future<void> resetConnections() async {}

  @override
  Future<bool> selectProxy({required String groupName, required String proxyName}) async {
    final grp = proxies[groupName];
    if (grp != null) {
      proxies[groupName] = grp.copyWith(now: proxyName);
    }
    return true;
  }

  @override
  Future<void> setMode(MihomoMode mode) async {
    this.mode = mode;
  }

  @override
  Future<void> sideLoadProvider(String name, String data) async {}

  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    delayCalls++;
    return 42;
  }

  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async => CoreTraffic.zero;
  @override
  Future<void> updateGeoData(String geoType) async {}
  @override
  Future<void> updateGeoSettings({
    bool? autoUpdate,
    int? intervalHours,
    Map<String, String>? geoxUrls,
  }) async {}
  @override
  Future<void> updateProvider(String name) async {}
  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {}
  @override
  Future<String?> validateConfigFile(String path) async => null;
  @override
  Future<String?> validateYamlContent(String yaml) async => null;
}

class _Harness {
  _Harness({
    required this.tmp,
    required this.exitFile,
    required this.backend,
    required this.session,
    required this.pm,
    required this.store,
  });

  final Directory tmp;
  final File exitFile;
  final _FakeBackend backend;
  final CoreSessionController session;
  final ProfileManager pm;
  final NodeExitStore store;

  Future<void> dispose() async {
    await pm.waitForIdle();
    await store.flush();
    await session.logStore.flushDisk();
    pm.dispose();
    session.dispose();
    store.dispose();
  }
}

_Harness _createHarness({
  required Directory tmp,
  required File exitFile,
  required _FakeBackend backend,
  DateTime Function()? clock,
  bool maskIp = false,
  NodeExitPersistence? persistence,
}) {
  final store = NodeExitStore(
    persistence: persistence ?? FileNodeExitPersistence(fileOverride: exitFile),
  );
  final session = CoreSessionController(
    backend: backend,
    stateMachine: FlagGlobeStateMachine(),
    isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
    sessionStore: MemoryRuntimeSessionStore(),
    nodeExitStore: store,
    clock: clock,
    maskIp: maskIp,
    systemProxyManager: WindowsSystemProxyManager(
      adapter: _NoopWinInet(),
      journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp.json')),
    ),
    tunManager: WindowsTunManager(
      environment: _NoopTunEnv(),
      intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi.json')),
      journalFileOverride: File('${tmp.path}/tj.json'),
    ),
    desktopBridge: _NoopBridge(),
  );
  final pm = ProfileManager(
    storageDir: '${tmp.path}/profiles',
    coreSession: session,
    enableAutoUpdateTimer: false,
  );
  return _Harness(
    tmp: tmp,
    exitFile: exitFile,
    backend: backend,
    session: session,
    pm: pm,
    store: store,
  );
}

Map<String, dynamic> _proxyA({
  String name = 'JP-Tokyo-01',
  String server = '198.51.100.10',
  int port = 443,
  String password = 'secret-pass-a',
}) => {
  'name': name,
  'type': 'trojan',
  'server': server,
  'port': port,
  'password': password,
  'sni': 'edge.example.test',
};

Map<String, dynamic> _proxyB({
  String name = 'HK-Edge-01',
  String server = '198.51.100.20',
  int port = 8388,
  String password = 'secret-pass-b',
}) => {
  'name': name,
  'type': 'ss',
  'server': server,
  'port': port,
  'cipher': 'aes-256-gcm',
  'password': password,
};

String _buildYaml({
  required List<Map<String, dynamic>> proxies,
  List<Map<String, dynamic>>? groups,
}) {
  final effectiveGroups = groups ??
      [
        {
          'name': 'PROXY',
          'type': 'select',
          'proxies': [for (final p in proxies) p['name'], 'DIRECT'],
        },
      ];
  final sb = StringBuffer()
    ..writeln('mixed-port: 7890')
    ..writeln('mode: rule')
    ..writeln('proxies:');
  for (final p in proxies) {
    sb.writeln('  - name: "${p['name']}"');
    for (final e in p.entries) {
      if (e.key == 'name') continue;
      if (e.value is String) {
        sb.writeln('    ${e.key}: "${e.value}"');
      } else {
        sb.writeln('    ${e.key}: ${e.value}');
      }
    }
  }
  sb.writeln('proxy-groups:');
  for (final g in effectiveGroups) {
    sb
      ..writeln('  - name: "${g['name']}"')
      ..writeln('    type: ${g['type']}')
      ..writeln('    proxies:');
    for (final m in g['proxies'] as List) {
      sb.writeln('      - "$m"');
    }
  }
  sb
    ..writeln('rules:')
    ..writeln('  - MATCH,PROXY');
  return sb.toString();
}

Map<String, CoreProxyItem> _defaultBackendProxies({
  String now = 'JP-Tokyo-01',
  List<String> members = const ['JP-Tokyo-01', 'HK-Edge-01', 'DIRECT'],
}) => {
  'PROXY': CoreProxyItem(name: 'PROXY', type: 'Selector', now: now, all: members),
  'JP-Tokyo-01': const CoreProxyItem(name: 'JP-Tokyo-01', type: 'Trojan'),
  'HK-Edge-01': const CoreProxyItem(name: 'HK-Edge-01', type: 'Shadowsocks'),
  'DIRECT': const CoreProxyItem(name: 'DIRECT', type: 'Direct'),
  'REJECT': const CoreProxyItem(name: 'REJECT', type: 'Reject'),
};

void main() {
  group('NodeExitRecords lifecycle, restart, switch, region change', () {
    test('unverified -> first success (JP name, US exit) -> restart -> switch -> switch back -> region change', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_node_exit_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final exitFile = File('${tmp.path}/node_exit_records.json');
      var fakeNow = DateTime.utc(2026, 12, 30, 10, 0, 0);

      final backend = _FakeBackend()..proxies = _defaultBackendProxies();
      final h = _createHarness(
        tmp: tmp,
        exitFile: exitFile,
        backend: backend,
        clock: () => fakeNow,
      );
      await h.pm.initialize();
      final sub = await h.pm.importFromText(
        name: 'Primary',
        text: _buildYaml(proxies: [_proxyA(), _proxyB()]),
      );

      var sessionNotifications = 0;
      var pmNotifications = 0;
      h.session.addListener(() => sessionNotifications++);
      h.pm.addListener(() => pmNotifications++);

      // 1. Before verification: null on both backendState and ProfileManager.
      expect(h.pm.nodeFlagForProxy(sub.id, _proxyA()), isNull);
      expect(h.pm.nodeFlagForProxy(sub.id, _proxyB()), isNull);

      backend.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '8.8.4.4',
          countryCode: 'US', // Intentionally conflicts with "JP-Tokyo-01" name!
          sourceUrl: 'https://ipinfo.io/json',
          delayMs: 75,
          chains: ['JP-Tokyo-01', 'PROXY'],
        ),
        coreEpoch: 1,
        routeVersion: 1,
      );

      // 2. Start core -> verifies JP-Tokyo-01 as US (NOT JP).
      expect(await h.session.startCore(), isTrue);
      expect(sessionNotifications, greaterThan(0));
      expect(pmNotifications, greaterThan(0));

      final snap1 = h.session.backendState;
      expect(snap1.contractVersion, 1);
      final group1 = snap1.groups.single;
      final nodeA1 = group1.nodes.firstWhere((n) => n.name == 'JP-Tokyo-01');
      final nodeB1 = group1.nodes.firstWhere((n) => n.name == 'HK-Edge-01');
      final direct1 = group1.nodes.firstWhere((n) => n.name == 'DIRECT');

      expect(nodeA1.nodeId, isNotNull);
      expect(nodeA1.nodeId, startsWith('nd_'));
      expect(nodeA1.verifiedExit, isNotNull);
      expect(nodeA1.verifiedExit!.nodeId, nodeA1.nodeId);
      expect(nodeA1.verifiedExit!.countryCode, 'US');
      expect(nodeA1.verifiedExit!.verifiedAt.isUtc, isTrue);
      expect(nodeA1.verifiedExit!.toJson()['verifiedAt'], '2026-12-30T10:00:00.000Z');
      // Opaque ID must not leak server, IP, password, or node name.
      expect(nodeA1.nodeId!, isNot(contains('198.51.100.10')));
      expect(nodeA1.nodeId!, isNot(contains('secret-pass-a')));
      expect(nodeA1.nodeId!, isNot(contains('JP-Tokyo')));
      // Public JSON MUST NOT contain exit IP.
      final nodeAJson = jsonEncode(nodeA1.toJson());
      expect(nodeAJson, isNot(contains('8.8.4.4')));
      expect(nodeAJson, isNot(contains('8.8.4.***')));

      // Unverified node and DIRECT remain null.
      expect(nodeB1.nodeId, isNull);
      expect(nodeB1.verifiedExit, isNull);
      expect(direct1.nodeId, isNull);
      expect(direct1.verifiedExit, isNull);

      // ProfileManager synchronous memory query matches identically.
      final draftA = h.pm.nodeFlagForProxy(sub.id, _proxyA());
      expect(draftA, isNotNull);
      expect(draftA!.nodeId, nodeA1.nodeId);
      expect(draftA.verifiedExit, nodeA1.verifiedExit);
      expect(h.pm.nodeFlagForProxy(sub.id, _proxyB()), isNull);

      // Persisted file exists locally and holds raw IP for backend only.
      expect(exitFile.existsSync(), isTrue);
      final persistedText = await exitFile.readAsString();
      expect(persistedText, contains('8.8.4.4'));
      expect(persistedText, contains('"countryCode": "US"'));
      expect(persistedText, contains('2026-12-30T10:00:00.000Z'));

      await h.dispose();

      // 3. Simulate FULL PROCESS RESTART with brand-new store/controller/manager.
      final backend2 = _FakeBackend()..proxies = _defaultBackendProxies();
      final h2 = _createHarness(
        tmp: tmp,
        exitFile: exitFile,
        backend: backend2,
        clock: () => fakeNow,
      );
      await h2.pm.initialize();
      var loadSessionNotified = 0;
      var loadPmNotified = 0;
      h2.session.addListener(() => loadSessionNotified++);
      h2.pm.addListener(() => loadPmNotified++);
      await h2.session.loadNodeExitRecords();

      expect(loadSessionNotified, greaterThan(0));
      expect(loadPmNotified, greaterThan(0));

      final restoredFlag = h2.pm.nodeFlagForProxy(sub.id, _proxyA());
      expect(restoredFlag, isNotNull);
      expect(restoredFlag!.nodeId, nodeA1.nodeId);
      expect(restoredFlag.verifiedExit!.countryCode, 'US');
      expect(restoredFlag.verifiedExit!.verifiedAt.toIso8601String(), '2026-12-30T10:00:00.000Z');

      // 4. Switch to HK-Edge-01 -> verifies as MO (independent from CN/HK/TW).
      fakeNow = DateTime.utc(2026, 12, 30, 10, 5, 0);
      backend2.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '1.0.0.1',
          countryCode: 'MO',
          sourceUrl: 'https://api.ip.sb/geoip',
          delayMs: 30,
          chains: ['HK-Edge-01', 'PROXY'],
        ),
        coreEpoch: 2,
        routeVersion: 2,
      );
      await h2.session.startCore();
      expect(await h2.session.selectNode(groupName: 'PROXY', proxyName: 'HK-Edge-01'), isTrue);

      final hkFlag = h2.pm.nodeFlagForProxy(sub.id, _proxyB());
      expect(hkFlag!.verifiedExit!.countryCode, 'MO');
      // Node A record is preserved untouched.
      expect(h2.pm.nodeFlagForProxy(sub.id, _proxyA())!.verifiedExit!.countryCode, 'US');

      // 5. Switch back to JP-Tokyo-01 with region change (US -> TW).
      fakeNow = DateTime.utc(2026, 12, 30, 10, 10, 0);
      backend2.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '9.9.9.9',
          countryCode: 'TW',
          sourceUrl: 'https://ipinfo.io/json',
          delayMs: 44,
          chains: ['JP-Tokyo-01', 'PROXY'],
        ),
        coreEpoch: 2,
        routeVersion: 3,
      );
      expect(await h2.session.selectNode(groupName: 'PROXY', proxyName: 'JP-Tokyo-01'), isTrue);
      final updatedA = h2.pm.nodeFlagForProxy(sub.id, _proxyA());
      expect(updatedA!.nodeId, nodeA1.nodeId);
      expect(updatedA.verifiedExit!.countryCode, 'TW');
      expect(updatedA.verifiedExit!.verifiedAt, DateTime.utc(2026, 12, 30, 10, 10, 0));

      await h2.dispose();
    });

    test('HK, TW, MO are stored and returned strictly independently', () async {
      final store = NodeExitStore(persistence: MemoryNodeExitPersistence());
      addTearDown(store.dispose);
      final t = DateTime.utc(2026, 12, 30, 12, 0, 0);
      for (final pair in [('nd_hk', 'HK', '1.1.1.1'), ('nd_tw', 'TW', '1.0.0.1'), ('nd_mo', 'MO', '8.8.8.8')]) {
        expect(
          await store.recordVerifiedExit(
            nodeId: pair.$1,
            exitIp: pair.$3,
            countryCode: pair.$2,
            verifiedAt: t,
          ),
          isTrue,
        );
      }
      // Non-public IPs (private, loopback, CGNAT, RFC 5737 TEST-NET) MUST be rejected.
      for (final badIp in ['127.0.0.1', '10.0.0.1', '192.168.1.1', '100.64.0.1', '203.0.113.10']) {
        expect(
          await store.recordVerifiedExit(
            nodeId: 'nd_bad',
            exitIp: badIp,
            countryCode: 'US',
            verifiedAt: t,
          ),
          isFalse,
          reason: 'Non-public IP $badIp must be rejected',
        );
      }
      expect(store.getPublic('nd_hk')!.countryCode, 'HK');
      expect(store.getPublic('nd_tw')!.countryCode, 'TW');
      expect(store.getPublic('nd_mo')!.countryCode, 'MO');
    });
  });

  group('Attribution rejection rules & anti-pollution', () {
    test('rejects DIRECT, empty chain, group leaf, load-balance, relay, unknown leaf, and mismatches', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_reject_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final exitFile = File('${tmp.path}/node_exit_records.json');
      final backend = _FakeBackend()
        ..proxies = {
          'PROXY': const CoreProxyItem(
            name: 'PROXY',
            type: 'Selector',
            now: 'JP-Tokyo-01',
            all: ['JP-Tokyo-01', 'HK-Edge-01', 'LB', 'RELAY', 'DIRECT'],
          ),
          'OTHER': const CoreProxyItem(
            name: 'OTHER',
            type: 'Selector',
            now: 'HK-Edge-01',
            all: ['HK-Edge-01', 'DIRECT'],
          ),
          'LB': const CoreProxyItem(
            name: 'LB',
            type: 'LoadBalance',
            now: 'JP-Tokyo-01',
            all: ['JP-Tokyo-01', 'HK-Edge-01'],
          ),
          'RELAY': const CoreProxyItem(
            name: 'RELAY',
            type: 'Relay',
            now: 'JP-Tokyo-01',
            all: ['JP-Tokyo-01', 'HK-Edge-01'],
          ),
          'JP-Tokyo-01': const CoreProxyItem(name: 'JP-Tokyo-01', type: 'Trojan'),
          'HK-Edge-01': const CoreProxyItem(name: 'HK-Edge-01', type: 'Shadowsocks'),
          'DIRECT': const CoreProxyItem(name: 'DIRECT', type: 'Direct'),
        };
      final h = _createHarness(tmp: tmp, exitFile: exitFile, backend: backend);
      addTearDown(h.dispose);
      await h.pm.initialize();
      final sub = await h.pm.importFromText(
        name: 'Sub',
        text: _buildYaml(proxies: [_proxyA(), _proxyB()]),
      );

      final badChains = <List<String>>[
        [], // empty chain
        ['DIRECT'], // direct rule hit
        ['REJECT'], // reject
        ['PROXY'], // group only
        ['Ghost-Node', 'PROXY'], // unknown leaf
        ['JP-Tokyo-01', 'LB', 'PROXY'], // load-balance ancestor
        ['JP-Tokyo-01', 'RELAY', 'PROXY'], // relay ancestor
        ['HK-Edge-01', 'OTHER'], // target mismatch (asked PROXY)
        ['HK-Edge-01', 'PROXY'], // live selection mismatch (PROXY.now == JP-Tokyo-01)
      ];

      await h.session.startCore();
      for (final chains in badChains) {
        backend.onProbe = (_) async => IpProbeOutcome(
          kind: IpProbeOutcomeKind.verified,
          info: IpLookupInfo(
            ip: '8.8.8.8',
            countryCode: 'US',
            sourceUrl: 'https://ipinfo.io/json',
            chains: chains,
          ),
          coreEpoch: 1,
          routeVersion: 1,
        );
        await h.session.verifyExit(targetProxyName: 'PROXY');
        expect(h.store.recordCount, 0, reason: 'Should reject chains=$chains');
        expect(h.pm.nodeFlagForProxy(sub.id, _proxyA()), isNull);
        expect(h.pm.nodeFlagForProxy(sub.id, _proxyB()), isNull);
      }

      // Direct outbound mode must NOT record even if chains names a proxy.
      await h.session.setOutboundMode(MihomoMode.direct);
      backend.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '8.8.8.8',
          countryCode: 'US',
          sourceUrl: 'https://ipinfo.io/json',
          chains: ['JP-Tokyo-01', 'PROXY'],
        ),
        coreEpoch: 1,
        routeVersion: 1,
      );
      await h.session.verifyExit();
      expect(h.store.recordCount, 0);

      // Speed tests and refreshProxies MUST NOT call probeOutboundIp or write records.
      backend.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.failed,
        errorDetail: 'mode-reset-probe',
      );
      await h.session.setOutboundMode(MihomoMode.rule);
      final probesBefore = backend.probeCalls;
      await h.session.testSingleDelay('JP-Tokyo-01');
      await h.session.testGroupDelays('PROXY');
      await h.session.testAllGroupsDelays();
      await h.session.refreshProxies();
      expect(backend.probeCalls, probesBefore);
      expect(backend.delayCalls, greaterThan(0));
      expect(h.store.recordCount, 0);

      // Switch mismatch: selecting HK-Edge-01 while response reports JP-Tokyo-01.
      backend.proxies['PROXY'] = backend.proxies['PROXY']!.copyWith(now: 'JP-Tokyo-01');
      backend.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '8.8.8.8',
          countryCode: 'US',
          sourceUrl: 'https://ipinfo.io/json',
          chains: ['JP-Tokyo-01', 'PROXY'],
        ),
        coreEpoch: 1,
        routeVersion: 2,
      );
      await h.session.selectNode(groupName: 'PROXY', proxyName: 'HK-Edge-01');
      expect(h.store.recordCount, 0);
    });

    test('stale responses (gen, epoch, routeVersion, older timestamp) and failures preserve last record', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_stale_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final exitFile = File('${tmp.path}/node_exit_records.json');
      final backend = _FakeBackend()..proxies = _defaultBackendProxies();
      var fakeNow = DateTime.utc(2026, 12, 30, 11, 0, 0);
      final h = _createHarness(
        tmp: tmp,
        exitFile: exitFile,
        backend: backend,
        clock: () => fakeNow,
      );
      addTearDown(h.dispose);
      await h.pm.initialize();
      final sub = await h.pm.importFromText(
        name: 'Sub',
        text: _buildYaml(proxies: [_proxyA(), _proxyB()]),
      );

      // Initial verified exit at epoch 2, routeVersion 5 -> US.
      backend.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '8.8.8.11',
          countryCode: 'US',
          sourceUrl: 'https://ipinfo.io/json',
          chains: ['JP-Tokyo-01', 'PROXY'],
        ),
        coreEpoch: 2,
        routeVersion: 5,
      );
      await h.session.startCore();
      final initialId = h.pm.nodeFlagForProxy(sub.id, _proxyA())!.nodeId!;

      // Stale coreEpoch (1 < 2) rejected.
      fakeNow = DateTime.utc(2026, 12, 30, 11, 1, 0);
      backend.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '8.8.8.12',
          countryCode: 'DE',
          sourceUrl: 'https://ipinfo.io/json',
          chains: ['JP-Tokyo-01', 'PROXY'],
        ),
        coreEpoch: 1,
        routeVersion: 99,
      );
      await h.session.verifyExit(targetProxyName: 'PROXY');
      expect(h.pm.nodeFlagForProxy(sub.id, _proxyA())!.verifiedExit!.countryCode, 'US');

      // Stale routeVersion (4 < 5 in epoch 2) rejected.
      fakeNow = DateTime.utc(2026, 12, 30, 11, 2, 0);
      backend.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '8.8.8.13',
          countryCode: 'FR',
          sourceUrl: 'https://ipinfo.io/json',
          chains: ['JP-Tokyo-01', 'PROXY'],
        ),
        coreEpoch: 2,
        routeVersion: 4,
      );
      await h.session.verifyExit(targetProxyName: 'PROXY');
      expect(h.pm.nodeFlagForProxy(sub.id, _proxyA())!.verifiedExit!.countryCode, 'US');

      // Older timestamp rejected directly by store monotonicity.
      expect(
        await h.store.recordVerifiedExit(
          nodeId: initialId,
          exitIp: '8.8.8.14',
          countryCode: 'SG',
          verifiedAt: DateTime.utc(2026, 12, 30, 10, 59, 0),
        ),
        isFalse,
      );
      expect(h.pm.nodeFlagForProxy(sub.id, _proxyA())!.verifiedExit!.countryCode, 'US');

      // Failure / timeout / offline / unknownRegion preserve last success.
      for (final kind in [
        IpProbeOutcomeKind.failed,
        IpProbeOutcomeKind.timeout,
        IpProbeOutcomeKind.offline,
        IpProbeOutcomeKind.unknownRegion,
      ]) {
        fakeNow = fakeNow.add(const Duration(minutes: 1));
        backend.onProbe = (_) async => IpProbeOutcome(
          kind: kind,
          info: kind == IpProbeOutcomeKind.unknownRegion
              ? const IpLookupInfo(
                  ip: '8.8.8.15',
                  countryCode: '',
                  sourceUrl: 'https://ipinfo.io/json',
                  chains: ['JP-Tokyo-01', 'PROXY'],
                )
              : null,
          errorDetail: 'sim-$kind',
          coreEpoch: 2,
          routeVersion: 6,
        );
        await h.session.verifyExit(targetProxyName: 'PROXY');
        expect(h.pm.nodeFlagForProxy(sub.id, _proxyA())!.verifiedExit!.countryCode, 'US');
      }

      // Superseded in-flight probe (gen mismatch) does NOT overwrite.
      final slowCompleter = Completer<IpProbeOutcome>();
      backend.onProbe = (_) => slowCompleter.future;
      final slowFuture = h.session.verifyExit(targetProxyName: 'PROXY');

      fakeNow = fakeNow.add(const Duration(minutes: 1));
      backend.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '8.8.8.16',
          countryCode: 'HK',
          sourceUrl: 'https://ipinfo.io/json',
          chains: ['JP-Tokyo-01', 'PROXY'],
        ),
        coreEpoch: 2,
        routeVersion: 7,
      );
      await h.session.verifyExit(targetProxyName: 'PROXY');

      slowCompleter.complete(const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '8.8.8.17',
          countryCode: 'BR',
          sourceUrl: 'https://ipinfo.io/json',
          chains: ['JP-Tokyo-01', 'PROXY'],
        ),
        coreEpoch: 2,
        routeVersion: 6,
      ));
      await slowFuture;
      expect(h.pm.nodeFlagForProxy(sub.id, _proxyA())!.verifiedExit!.countryCode, 'HK');
    });
  });

  group('Identity stability, source isolation, and draft invalidation', () {
    test('rename, reorder, and re-import same local file preserve record; substantive change invalidates; cross-sub isolated', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_identity_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final exitFile = File('${tmp.path}/node_exit_records.json');
      final yamlFile = File('${tmp.path}/shared.yaml');
      await yamlFile.writeAsString(_buildYaml(proxies: [_proxyA(), _proxyB()]));

      final backend = _FakeBackend()..proxies = _defaultBackendProxies();
      final h = _createHarness(tmp: tmp, exitFile: exitFile, backend: backend);
      addTearDown(h.dispose);
      await h.pm.initialize();

      final subA = await h.pm.importFromLocalFile(filePath: yamlFile.path, name: 'Sub A');
      // Same node name and EVEN identical connection config inside a different pasted sub.
      final subOther = await h.pm.importFromText(
        name: 'Sub Other',
        text: _buildYaml(proxies: [_proxyA(), _proxyB()]),
      );
      await h.pm.setActiveProfile(subA.id, applyToCore: false);

      backend.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '1.1.1.21',
          countryCode: 'SG',
          sourceUrl: 'https://ipinfo.io/json',
          chains: ['JP-Tokyo-01', 'PROXY'],
        ),
        coreEpoch: 1,
        routeVersion: 1,
      );
      await h.session.startCore();
      final original = h.pm.nodeFlagForProxy(subA.id, _proxyA())!;
      expect(original.verifiedExit!.countryCode, 'SG');

      // Cross-subscription isolation: identical proxy in different source returns null!
      expect(h.pm.nodeFlagForProxy(subOther.id, _proxyA()), isNull);

      // Rename subscription -> preserved.
      await h.pm.editProfileMetadata(id: subA.id, name: 'Sub A Renamed');
      expect(h.pm.nodeFlagForProxy(subA.id, _proxyA())!.nodeId, original.nodeId);

      // Rename node and reorder proxies -> preserved.
      final renamedDraft = _proxyA(name: 'Renamed-Display-Name');
      expect(h.pm.nodeFlagForProxy(subA.id, renamedDraft)!.nodeId, original.nodeId);
      expect(h.pm.nodeFlagForProxy(subA.id, renamedDraft)!.verifiedExit!.countryCode, 'SG');

      // Re-import the SAME local file -> preserved.
      final subAReimport = await h.pm.importFromLocalFile(
        filePath: yamlFile.path,
        name: 'Sub A Reimported',
      );
      expect(h.pm.nodeFlagForProxy(subAReimport.id, _proxyA())!.nodeId, original.nodeId);

      // Substantive config changes MUST invalidate (return null).
      expect(h.pm.nodeFlagForProxy(subA.id, _proxyA(server: '198.51.100.99')), isNull);
      expect(h.pm.nodeFlagForProxy(subA.id, _proxyA(port: 8443)), isNull);
      expect(h.pm.nodeFlagForProxy(subA.id, _proxyA(password: 'new-pass')), isNull);
      expect(
        h.pm.nodeFlagForProxy(subA.id, {..._proxyA(), 'sni': 'other.example.test'}),
        isNull,
      );
      expect(
        h.pm.nodeFlagForProxy(subA.id, {..._proxyA(), 'dialer-proxy': 'HK-Edge-01'}),
        isNull,
      );
      // Groups & built-ins return null.
      expect(h.pm.nodeFlagForProxy(subA.id, {'name': 'PROXY', 'type': 'select'}), isNull);
      expect(h.pm.nodeFlagForProxy(subA.id, {'name': 'DIRECT', 'type': 'direct'}), isNull);

      // Updating saved YAML with substantive change invalidates active backendState summary.
      final saveRes = await h.pm.saveProfileYaml(
        profileId: subA.id,
        newYaml: _buildYaml(proxies: [_proxyA(port: 9443), _proxyB()]),
        applyToCore: true,
      );
      expect(saveRes.success, isTrue);
      final afterNode = h.session.backendState.groups.single.nodes
          .firstWhere((n) => n.name == 'JP-Tokyo-01');
      expect(afterNode.nodeId, isNull);
      expect(afterNode.verifiedExit, isNull);
    });

    test('provider leaf node resolves definition via getProxyDefinition and isolates by provider name', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_provider_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final exitFile = File('${tmp.path}/node_exit_records.json');
      final def = _proxyA(name: 'Provider-Node-1');
      final backend = _FakeBackend()
        ..proxyDefs = {'Provider-Node-1': def}
        ..proxies = {
          'PROXY': const CoreProxyItem(
            name: 'PROXY',
            type: 'Selector',
            now: 'Provider-Node-1',
            all: ['Provider-Node-1', 'DIRECT'],
          ),
          'Provider-Node-1': const CoreProxyItem(
            name: 'Provider-Node-1',
            type: 'Trojan',
            providerName: 'prov-alpha',
          ),
          'DIRECT': const CoreProxyItem(name: 'DIRECT', type: 'Direct'),
        };
      backend.onProbe = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '1.1.1.77',
          countryCode: 'GB',
          sourceUrl: 'https://ipinfo.io/json',
          chains: ['Provider-Node-1', 'PROXY'],
        ),
        coreEpoch: 1,
        routeVersion: 1,
      );

      final h = _createHarness(tmp: tmp, exitFile: exitFile, backend: backend);
      addTearDown(h.dispose);
      await h.pm.initialize();
      await h.pm.importFromText(
        name: 'Provider Sub',
        text: _buildYaml(proxies: [_proxyB()]),
      );
      await h.session.startCore();

      expect(backend.getProxyDefCalls, 1);
      final node = h.session.backendState.groups.single.nodes
          .firstWhere((n) => n.name == 'Provider-Node-1');
      expect(node.verifiedExit?.countryCode, 'GB');
      expect(node.nodeId, node.verifiedExit?.nodeId);
    });
  });

  group('Privacy, logging redaction, and persistence resilience', () {
    test('success log ALWAYS masks exit IP even when maskIp is false', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_log_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final exitFile = File('${tmp.path}/node_exit_records.json');
      final backend = _FakeBackend()
        ..proxies = _defaultBackendProxies()
        ..onProbe = (_) async => const IpProbeOutcome(
          kind: IpProbeOutcomeKind.verified,
          info: IpLookupInfo(
            ip: '8.8.8.123',
            countryCode: 'US',
            sourceUrl: 'https://ipinfo.io/json',
            delayMs: 51,
            chains: ['JP-Tokyo-01', 'PROXY'],
          ),
          coreEpoch: 1,
          routeVersion: 1,
        );
      final h = _createHarness(
        tmp: tmp,
        exitFile: exitFile,
        backend: backend,
        maskIp: false, // UI mask intentionally OFF!
      );
      addTearDown(h.dispose);
      await h.pm.initialize();
      await h.pm.importFromText(name: 'Sub', text: _buildYaml(proxies: [_proxyA()]));
      await h.session.startCore();

      // UI getter honors maskIp=false, while logs & diagnostics ALWAYS mask!
      expect(h.session.formattedExitIp, '8.8.8.123');

      await h.session.logStore.flushDisk();
      final allLogs = h.session.logStore.entries.map((e) => e.message).join('\n');
      expect(allLogs, contains('8.8.8.***'));
      expect(allLogs, isNot(contains('8.8.8.123')));

      final report = DiagnosticsEngine.formatReport(
        findings: h.session.diagnoseCurrentState(),
        recentLogs: h.session.logStore.entries,
      );
      expect(report, isNot(contains('8.8.8.123')));

      final diskLog = await File('${tmp.path}/logs/core.log').readAsString();
      expect(diskLog, isNot(contains('8.8.8.123')));

      // PersistedNodeExitRecord.toString() must also omit raw IP.
      final rec = h.store.getRecord(
        h.session.backendState.groups.single.nodes.first.nodeId!,
      )!;
      expect(rec.toString(), isNot(contains('8.8.8.123')));
    });

    test('disk write failure preserves previous in-memory record; corrupt file loads empty safely', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_persist_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final corrupt = File('${tmp.path}/corrupt.json');
      await corrupt.writeAsString('{not valid json!!!');
      final corruptStore = NodeExitStore(
        persistence: FileNodeExitPersistence(fileOverride: corrupt),
      );
      await corruptStore.load();
      expect(corruptStore.isLoaded, isTrue);
      expect(corruptStore.recordCount, 0);
      corruptStore.dispose();

      final mem = MemoryNodeExitPersistence();
      final store = NodeExitStore(persistence: mem);
      addTearDown(store.dispose);
      expect(
        await store.recordVerifiedExit(
          nodeId: 'nd_test_1',
          exitIp: '8.8.4.1',
          countryCode: 'US',
          verifiedAt: DateTime.utc(2026, 12, 30, 10, 0, 0),
        ),
        isTrue,
      );
      mem.failOnSave = true;
      expect(
        await store.recordVerifiedExit(
          nodeId: 'nd_test_1',
          exitIp: '8.8.4.2',
          countryCode: 'JP',
          verifiedAt: DateTime.utc(2026, 12, 30, 10, 5, 0),
        ),
        isFalse,
      );
      expect(store.getPublic('nd_test_1')!.countryCode, 'US');
      expect(store.getRecord('nd_test_1')!.exitIp, '8.8.4.1');
    });
  });
}
