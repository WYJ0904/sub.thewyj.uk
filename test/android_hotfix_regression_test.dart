import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/android_mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/node_exit_store.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/windows_desktop_bridge.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';
import 'package:thewyj_ui_prototype/widgets/node_flag.dart';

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

class _OregonFakeBackend implements MihomoBackend {
  bool _running = false;
  MihomoMode mode = MihomoMode.rule;
  Map<String, CoreProxyItem> proxies = {};
  Map<String, Map<String, dynamic>> proxyDefs = {};
  int getProxyDefCalls = 0;
  Future<IpProbeOutcome> Function(String proxyName)? onProbe;

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => _running;
  @override
  int? get corePid => _running ? 4242 : null;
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
      const SystemCapabilityStatus(available: false, enabled: false, statusText: 'n/a');
  @override
  SystemCapabilityStatus get tunCapability =>
      const SystemCapabilityStatus(available: false, enabled: false, statusText: 'n/a');
  @override
  SystemCapabilityStatus get vpnServiceCapability =>
      const SystemCapabilityStatus(available: true, enabled: true, statusText: 'ok');
  @override
  SystemCapabilityStatus get networkPermissionCapability =>
      const SystemCapabilityStatus(available: true, enabled: true, statusText: 'ok');

  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    _running = true;
    mode = initialMode;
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
  Future<void> setMode(MihomoMode nextMode) async {
    mode = nextMode;
  }

  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {}
  @override
  Future<void> patchLiveConfig(Map<String, dynamic> patch) async {}
  @override
  Future<String?> validateYamlContent(String yaml) async => null;
  @override
  Future<String?> validateConfigFile(String path) async => null;

  @override
  Future<CoreProxiesSnapshot> listProxies() async => CoreProxiesSnapshot(
    groupNames: [
      for (final e in proxies.values)
        if (e.isGroup) e.name,
    ],
    items: Map.unmodifiable(proxies),
  );

  @override
  Future<bool> selectProxy({
    required String groupName,
    required String proxyName,
  }) async {
    final g = proxies[groupName];
    if (g == null) return false;
    proxies[groupName] = g.copyWith(now: proxyName);
    return true;
  }

  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_24',
    Duration timeout = const Duration(seconds: 5),
  }) async => 120;

  @override
  Future<List<CoreProviderItem>> listProviders() async => const [];
  @override
  Future<CoreProviderItem?> getProvider(String name) async => null;
  @override
  Future<void> updateProvider(String name) async {}
  @override
  Future<List<CoreRuleItem>> listRules() async => const [];
  @override
  Future<List<CoreConnectionItem>> listConnections() async => const [];
  @override
  Future<void> closeConnection(String id) async {}
  @override
  Future<void> closeAllConnections() async {}
  @override
  Future<void> resetConnections() async {}
  @override
  Future<CoreTraffic> currentTraffic({bool onlyProxy = false}) async => CoreTraffic.zero;
  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async => CoreTraffic.zero;
  @override
  Future<CoreMemoryStats> memoryStats() async => CoreMemoryStats.zero;
  @override
  Future<void> clearDnsCache() async {}
  @override
  Future<List<List<Map<String, dynamic>>>> decodeShareLinks(List<String> lines) async => const [];
  @override
  Future<List<String>> encodeShareLinks(List<Map<String, dynamic>> proxies) async => const [];
  @override
  Future<Map<String, dynamic>?> getProxyDefinition(String name) async {
    getProxyDefCalls++;
    return proxyDefs[name];
  }

  @override
  Future<void> sideLoadProvider(String name, String data) async {}
  @override
  Future<void> updateGeoData(String geoType) async {}
  @override
  Future<void> updateGeoSettings({
    bool? autoUpdate,
    int? intervalHours,
    Map<String, String>? geoxUrls,
  }) async {}

  @override
  Future<IpProbeOutcome> probeOutboundIp({
    String proxyName = '',
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (onProbe != null) return onProbe!(proxyName);
    return const IpProbeOutcome(kind: IpProbeOutcomeKind.failed);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await EmojiRenderer.initialize();
  });

  group('ensureAndroidRuntimeDns', () {
    test('leaves config with dns.enable true untouched', () {
      const yaml = '''
mixed-port: 17890
dns:
  enable: true
  nameserver:
    - https://custom.dns.example/dns-query
proxies: []
''';
      expect(ensureAndroidRuntimeDns(yaml), equals(yaml));
    });

    test('injects safe runtime dns when missing', () {
      const yaml = '''
mixed-port: 17890
mode: rule
proxies: []
''';
      final out = ensureAndroidRuntimeDns(yaml);
      expect(out, contains('dns:'));
      expect(out, contains('enable: true'));
      expect(out, contains('fake-ip'));
      expect(out, contains('system'));
      expect(out, contains('mixed-port: 17890'));
    });

    test('enables safe runtime dns when explicitly disabled', () {
      const yaml = '''
mixed-port: 17890
dns:
  enable: false
proxies: []
''';
      final out = ensureAndroidRuntimeDns(yaml);
      expect(out, contains('enable: true'));
      expect(out, isNot(contains('enable: false')));
    });

    test('enables ipv6 when runtime YAML contains an IPv6 proxy server literal', () {
      const yaml = '''
mixed-port: 17890
ipv6: false
dns:
  enable: true
  nameserver:
    - 223.5.5.5
proxies:
  - name: Oregon SS2022 ShadowTLS IPv6
    type: ss
    server: 2600:1902:290:4c7::
    port: 9443
''';
      final out = ensureAndroidRuntimeDns(yaml);
      expect(out, contains('ipv6: true'));
      expect(out, contains('223.5.5.5'));
    });

    test('ensureAndroidRuntimeDns injects fake-ip-filter and fallback-filter', () {
      const yaml = '''
mixed-port: 17890
mode: rule
''';
      final out = ensureAndroidRuntimeDns(yaml);
      expect(out, contains('fake-ip-filter:'));
      expect(out, contains('connectivitycheck.gstatic.com'));
      expect(out, contains('fallback-filter:'));
      expect(out, contains('geoip-code: CN'));
    });

    test('AndroidVpnConfig defaults to mips (mipstack) stack matching CMFA/FlClash', () {
      const cfg = AndroidVpnConfig();
      expect(cfg.stack, equals('mips'));
      expect(cfg.congestionController, equals('cubic'));
    });
  });

  group('Oregon node exit flag hotfix', () {
    test('does not guess US from Oregon label alone and keeps TW/HK/MO distinct', () {
      expect(NodeFlagInfo.fromName('Oregon').source, NodeFlagSource.unknown);
      expect(NodeFlagInfo.fromName('Oregon').region, isNull);
      expect(NodeFlagInfo.fromName('台湾节点').region?.code, 'TW');
      expect(NodeFlagInfo.fromName('香港节点').region?.code, 'HK');
      expect(NodeFlagInfo.fromName('澳门节点').region?.code, 'MO');
    });

    test('caches fallback getProxyDefinition nodeId so inline node updates immediately', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_oregon_inline_');
      addTearDown(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        try {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final exitFile = File('${tmp.path}/node_exit_records.json');
      final store = NodeExitStore(
        persistence: FileNodeExitPersistence(fileOverride: exitFile),
      );

      final oregonDef = <String, dynamic>{
        'name': 'Oregon',
        'type': 'vless',
        'server': '198.51.100.10',
        'port': 443,
        'uuid': '00000000-0000-0000-0000-000000000001',
      };
      final otherDef = <String, dynamic>{
        'name': 'Alpha',
        'type': 'vless',
        'server': '198.51.100.11',
        'port': 443,
        'uuid': '00000000-0000-0000-0000-000000000002',
      };

      final backend = _OregonFakeBackend()
        ..proxies = {
          'PROXY': const CoreProxyItem(
            name: 'PROXY',
            type: 'Selector',
            now: 'Oregon',
            all: ['Oregon', 'Alpha'],
          ),
          'Oregon': const CoreProxyItem(name: 'Oregon', type: 'Vless'),
          'Alpha': const CoreProxyItem(name: 'Alpha', type: 'Vless'),
        }
        ..proxyDefs = {
          'Oregon': oregonDef,
          'Alpha': otherDef,
        }
        ..onProbe = (target) async => IpProbeOutcome(
          kind: IpProbeOutcomeKind.verified,
          coreEpoch: 1,
          routeVersion: 1,
          info: IpLookupInfo(
            ip: '93.184.216.34',
            countryCode: 'US',
            sourceUrl: 'https://www.cloudflare.com/cdn-cgi/trace',
            city: 'PDX',
            isp: 'TestNet',
            delayMs: 80,
            chains: const ['Oregon', 'PROXY'],
          ),
        );

      final session = CoreSessionController(
        backend: backend,
        stateMachine: FlagGlobeStateMachine(
          initialCoreStatus: GlobeCoreStatus.stopped,
          initialExitState: GlobeExitVerificationState.idle,
          initialMode: GlobeOutboundMode.rule,
        ),
        isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
        sessionStore: MemoryRuntimeSessionStore(),
        nodeExitStore: store,
        systemProxyManager: WindowsSystemProxyManager(
          adapter: _NoopWinInet(),
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp1.json')),
        ),
        tunManager: WindowsTunManager(
          environment: _NoopTunEnv(),
          intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi1.json')),
          journalFileOverride: File('${tmp.path}/tj1.json'),
        ),
        desktopBridge: _NoopBridge(),
      );
      addTearDown(session.dispose);

      // Intentionally simulate missing initial YAML index entry for Oregon.
      session.setActiveProfileContext(
        profileId: 'sub_1',
        profileName: 'Test Sub',
        configYamlPath: null,
        userinfo: null,
        sourceKey: 'src_key_1',
        nodeIdByName: const {},
      );

      final started = await session.startCore();
      expect(started, isTrue);

      final group = session.backendState.groups.firstWhere((g) => g.name == 'PROXY');
      final oregonNode = group.nodes.firstWhere((n) => n.name == 'Oregon');
      final alphaNode = group.nodes.firstWhere((n) => n.name == 'Alpha');

      expect(oregonNode.verifiedExit?.countryCode, 'US');
      expect(NodeFlagInfo.fromNode(oregonNode).source, NodeFlagSource.verified);
      expect(NodeFlagInfo.fromNode(oregonNode).region?.code, 'US');
      expect(alphaNode.verifiedExit, isNull);
      expect(NodeFlagInfo.fromNode(alphaNode).source, NodeFlagSource.unknown);
      expect(backend.getProxyDefCalls, greaterThanOrEqualTo(1));

      // Persisted raw file must exist locally in no-backup path override.
      expect(exitFile.existsSync(), isTrue);
      await store.flush();
    });

    test('restores persisted provider-backed Oregon flag on restart via selected leaf warm-up', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_oregon_provider_');
      addTearDown(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        try {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final exitFile = File('${tmp.path}/node_exit_records.json');

      final oregonDef = <String, dynamic>{
        'name': 'Oregon',
        'type': 'ss',
        'server': '198.51.100.20',
        'port': 8388,
        'cipher': 'aes-256-gcm',
        'password': 'secret-value',
      };
      const sourceKey = 'src_provider_test';
      final expectedNodeId = NodeExitIdentity.computeNodeId(
        sourceKey: sourceKey,
        proxy: oregonDef,
        providerName: 'airport-a',
      )!;

      // Seed persisted record as if verified before restart.
      final seedStore = NodeExitStore(
        persistence: FileNodeExitPersistence(fileOverride: exitFile),
      );
      final saved = await seedStore.recordVerifiedExit(
        nodeId: expectedNodeId,
        exitIp: '93.184.216.35',
        countryCode: 'US',
        verifiedAt: DateTime.utc(2026, 12, 31, 10, 0),
      );
      expect(saved, isTrue);
      seedStore.dispose();

      // Simulate cold restart with a fresh NodeExitStore & empty _providerLeafNodeIds.
      final restartedStore = NodeExitStore(
        persistence: FileNodeExitPersistence(fileOverride: exitFile),
      );
      await restartedStore.load();

      final backend = _OregonFakeBackend()
        ..proxies = {
          'PROXY': const CoreProxyItem(
            name: 'PROXY',
            type: 'Selector',
            now: 'Oregon',
            all: ['Oregon', 'Unused'],
          ),
          'Oregon': const CoreProxyItem(
            name: 'Oregon',
            type: 'Shadowsocks',
            providerName: 'airport-a',
          ),
          'Unused': const CoreProxyItem(
            name: 'Unused',
            type: 'Shadowsocks',
            providerName: 'airport-a',
          ),
        }
        ..proxyDefs = {
          'Oregon': oregonDef,
        };

      final session = CoreSessionController(
        backend: backend,
        stateMachine: FlagGlobeStateMachine(
          initialCoreStatus: GlobeCoreStatus.stopped,
          initialExitState: GlobeExitVerificationState.idle,
          initialMode: GlobeOutboundMode.rule,
        ),
        isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
        sessionStore: MemoryRuntimeSessionStore(),
        nodeExitStore: restartedStore,
        systemProxyManager: WindowsSystemProxyManager(
          adapter: _NoopWinInet(),
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp2.json')),
        ),
        tunManager: WindowsTunManager(
          environment: _NoopTunEnv(),
          intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi2.json')),
          journalFileOverride: File('${tmp.path}/tj2.json'),
        ),
        desktopBridge: _NoopBridge(),
      );
      addTearDown(session.dispose);

      session.setActiveProfileContext(
        profileId: 'sub_p',
        profileName: 'Provider Sub',
        configYamlPath: null,
        userinfo: null,
        sourceKey: sourceKey,
        nodeIdByName: const {},
      );

      // Start core with failing probe so flag MUST come from persisted store warm-up!
      await session.startCore();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final group = session.backendState.groups.firstWhere((g) => g.name == 'PROXY');
      final oregonNode = group.nodes.firstWhere((n) => n.name == 'Oregon');
      final unusedNode = group.nodes.firstWhere((n) => n.name == 'Unused');

      expect(oregonNode.verifiedExit?.countryCode, 'US');
      expect(NodeFlagInfo.fromNode(oregonNode).source, NodeFlagSource.verified);
      expect(unusedNode.verifiedExit, isNull);
      // Only the selected leaf node was looked up locally — never unused nodes!
      expect(backend.getProxyDefCalls, equals(1));
    });

    test('ProfileManager nodeExitStore notifies immediately on recordVerifiedExit', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_pm_notify_');
      addTearDown(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        try {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final store = NodeExitStore(persistence: MemoryNodeExitPersistence());
      final pm = ProfileManager(
        storageDir: tmp.path,
        nodeExitStore: store,
        enableAutoUpdateTimer: false,
      );
      addTearDown(pm.dispose);
      addTearDown(store.dispose);

      var notifications = 0;
      pm.addListener(() => notifications++);

      final ok = await store.recordVerifiedExit(
        nodeId: 'nd_0123456789abcdef0123456789abcdef',
        exitIp: '93.184.216.36',
        countryCode: 'US',
        verifiedAt: DateTime.utc(2026, 12, 31, 12, 0),
      );
      expect(ok, isTrue);
      expect(notifications, equals(1));
    });

    test('standalone runtime config without ProfileManager still records Oregon US exit safely', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_standalone_oregon_');
      addTearDown(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        try {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final exitFile = File('${tmp.path}/node_exit_records.json');
      final cfgFile = File('${tmp.path}/config.yaml');
      await cfgFile.writeAsString('mixed-port: 17890\n');
      final store = NodeExitStore(
        persistence: FileNodeExitPersistence(fileOverride: exitFile),
      );
      final backend = _OregonFakeBackend()
        ..proxies = {
          'PROXY': const CoreProxyItem(
            name: 'PROXY',
            type: 'Selector',
            now: 'Oregon SS2022 ShadowTLS IPv6',
            all: ['Oregon SS2022 ShadowTLS IPv6', 'Other'],
          ),
          'Oregon SS2022 ShadowTLS IPv6': const CoreProxyItem(
            name: 'Oregon SS2022 ShadowTLS IPv6',
            type: 'Shadowsocks',
          ),
          'Other': const CoreProxyItem(name: 'Other', type: 'Vless'),
        }
        ..proxyDefs = {
          'Oregon SS2022 ShadowTLS IPv6': <String, dynamic>{
            'name': 'Oregon SS2022 ShadowTLS IPv6',
            'type': 'ss',
            'server': '2600:1902:290:4c7::',
            'port': 9443,
            'cipher': '2022-blake3-aes-128-gcm',
            'password': 'fake-password',
          },
        }
        ..onProbe = (target) async => IpProbeOutcome(
          kind: IpProbeOutcomeKind.verified,
          coreEpoch: 1,
          routeVersion: 1,
          info: IpLookupInfo(
            ip: '66.187.4.123',
            countryCode: 'US',
            sourceUrl: 'https://api.ip.sb/geoip',
            city: 'PDX',
            isp: 'Test',
            delayMs: 300,
            chains: const ['Oregon SS2022 ShadowTLS IPv6', 'PROXY'],
          ),
        );

      final session = CoreSessionController(
        backend: backend,
        stateMachine: FlagGlobeStateMachine(
          initialCoreStatus: GlobeCoreStatus.stopped,
          initialExitState: GlobeExitVerificationState.idle,
          initialMode: GlobeOutboundMode.rule,
        ),
        isolatedConfig: IsolatedCoreConfig(
          homeDir: tmp.path,
          configYamlPath: cfgFile.path,
        ),
        sessionStore: MemoryRuntimeSessionStore(),
        nodeExitStore: store,
        systemProxyManager: WindowsSystemProxyManager(
          adapter: _NoopWinInet(),
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp3.json')),
        ),
        tunManager: WindowsTunManager(
          environment: _NoopTunEnv(),
          intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi3.json')),
          journalFileOverride: File('${tmp.path}/tj3.json'),
        ),
        desktopBridge: _NoopBridge(),
      );
      addTearDown(session.dispose);

      // No activeProfileId set (mirrors S25+ standalone config.yaml runtime).
      expect(await session.startCore(configYamlPath: cfgFile.path), isTrue);
      final group = session.backendState.groups.firstWhere((g) => g.name == 'PROXY');
      final oregon = group.nodes.firstWhere((n) => n.name == 'Oregon SS2022 ShadowTLS IPv6');
      final other = group.nodes.firstWhere((n) => n.name == 'Other');

      expect(oregon.verifiedExit?.countryCode, 'US');
      expect(NodeFlagInfo.fromNode(oregon).source, NodeFlagSource.verified);
      expect(other.verifiedExit, isNull);
      await store.flush();

      // Simulate cold restart with DIRECT currently selected & unquoted IPv6 YAML.
      await cfgFile.writeAsString(
        'mixed-port: 17890\nproxies:\n  - name: Oregon SS2022 ShadowTLS IPv6\n    type: ss\n    server: 2600:1902:290:4c7::\n    port: 9443\n',
      );
      final store2 = NodeExitStore(
        persistence: FileNodeExitPersistence(fileOverride: exitFile),
      );
      final backend2 = _OregonFakeBackend()
        ..proxies = {
          'PROXY': const CoreProxyItem(
            name: 'PROXY',
            type: 'Selector',
            now: 'DIRECT',
            all: ['Oregon SS2022 ShadowTLS IPv6', 'Other', 'DIRECT'],
          ),
          'Oregon SS2022 ShadowTLS IPv6': const CoreProxyItem(
            name: 'Oregon SS2022 ShadowTLS IPv6',
            type: 'Shadowsocks',
          ),
          'Other': const CoreProxyItem(name: 'Other', type: 'Vless'),
          'DIRECT': const CoreProxyItem(name: 'DIRECT', type: 'Direct'),
        }
        ..proxyDefs = backend.proxyDefs;
      final session2 = CoreSessionController(
        backend: backend2,
        stateMachine: FlagGlobeStateMachine(
          initialCoreStatus: GlobeCoreStatus.stopped,
          initialExitState: GlobeExitVerificationState.idle,
          initialMode: GlobeOutboundMode.rule,
        ),
        isolatedConfig: IsolatedCoreConfig(
          homeDir: tmp.path,
          configYamlPath: cfgFile.path,
        ),
        sessionStore: MemoryRuntimeSessionStore(),
        nodeExitStore: store2,
        systemProxyManager: WindowsSystemProxyManager(
          adapter: _NoopWinInet(),
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp4.json')),
        ),
        tunManager: WindowsTunManager(
          environment: _NoopTunEnv(),
          intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi4.json')),
          journalFileOverride: File('${tmp.path}/tj4.json'),
        ),
        desktopBridge: _NoopBridge(),
      );
      addTearDown(session2.dispose);
      expect(await session2.startCore(configYamlPath: cfgFile.path), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final g2 = session2.backendState.groups.firstWhere((g) => g.name == 'PROXY');
      final o2 = g2.nodes.firstWhere((n) => n.name == 'Oregon SS2022 ShadowTLS IPv6');
      expect(o2.verifiedExit?.countryCode, 'US');
      expect(NodeFlagInfo.fromNode(o2).source, NodeFlagSource.verified);
      expect(g2.nodes.firstWhere((n) => n.name == 'Other').verifiedExit, isNull);
    });
  });

  group('Subscription persistence migration and runtime reconciliation', () {
    test('migrates legacy cache profiles into no_backup even when target profiles.json is empty', () async {
      final root = await Directory.systemTemp.createTemp('meridian_sub_migrate_');
      addTearDown(() async {
        if (root.existsSync()) await root.delete(recursive: true);
      });
      final legacyDir = Directory('${root.path}/cache/thewyj-task09-data');
      final legacyProfilesDir = Directory('${legacyDir.path}/profiles');
      await legacyProfilesDir.create(recursive: true);
      final targetDir = Directory('${root.path}/no_backup/thewyj-task09-data');
      await targetDir.create(recursive: true);

      final legacyYaml = File('${legacyProfilesDir.path}/sub_legacy1.yaml');
      await legacyYaml.writeAsString(
        'mixed-port: 17890\nproxies:\n  - name: NodeA\n    type: ss\n    server: 1.2.3.4\n    port: 443\n    cipher: aes-128-gcm\n    password: pass\n',
        flush: true,
      );
      await File('${legacyDir.path}/profiles.json').writeAsString(
        jsonEncode({
          'activeProfileId': 'sub_legacy1',
          'profiles': [
            {
              'id': 'sub_legacy1',
              'name': 'Legacy Sub',
              'sourceType': 'remoteUrl',
              'url': 'https://example.com/sub.yaml',
              'cachedYamlPath': legacyYaml.path,
            },
          ],
        }),
        flush: true,
      );
      // Simulate an empty target profiles.json created before migration.
      await File('${targetDir.path}/profiles.json').writeAsString(
        jsonEncode({'activeProfileId': '', 'profiles': []}),
        flush: true,
      );

      final pm = ProfileManager(
        storageDir: targetDir.path,
        legacyStorageDir: legacyDir.path,
        runtimeConfigPath: '',
        enableAutoUpdateTimer: false,
      );
      addTearDown(pm.dispose);
      await pm.initialize();

      expect(pm.profiles.length, 1);
      expect(pm.profiles.first.id, 'sub_legacy1');
      expect(pm.profiles.first.name, 'Legacy Sub');
      expect(pm.activeProfileId, 'sub_legacy1');
      expect(pm.profiles.first.cachedYamlPath, contains('no_backup'));
      expect(File(pm.profiles.first.cachedYamlPath).existsSync(), isTrue);
      // Legacy directory must remain untouched (non-destructive migration).
      expect(legacyYaml.existsSync(), isTrue);
    });

    test('keeps remote subscription entry when cached YAML file is missing', () async {
      final root = await Directory.systemTemp.createTemp('meridian_sub_keep_');
      addTearDown(() async {
        if (root.existsSync()) await root.delete(recursive: true);
      });
      final targetDir = Directory('${root.path}/no_backup/thewyj-task09-data');
      await targetDir.create(recursive: true);
      await File('${targetDir.path}/profiles.json').writeAsString(
        jsonEncode({
          'activeProfileId': '',
          'profiles': [
            {
              'id': 'sub_missing_yaml',
              'name': 'Cloud Sub',
              'sourceType': 'remoteUrl',
              'url': 'https://example.com/cloud.yaml',
              'cachedYamlPath': '/old/cache/profiles/sub_missing_yaml.yaml',
            },
          ],
        }),
        flush: true,
      );

      final pm = ProfileManager(
        storageDir: targetDir.path,
        legacyStorageDir: '',
        runtimeConfigPath: '',
        enableAutoUpdateTimer: false,
      );
      addTearDown(pm.dispose);
      await pm.initialize();

      expect(pm.profiles.length, 1);
      expect(pm.profiles.first.id, 'sub_missing_yaml');
      expect(pm.activeProfileId, 'sub_missing_yaml');
      expect(pm.profiles.first.isRemote, isTrue);
      expect(pm.profiles.first.lastError, isNotEmpty);
    });

    test('reconciles orphan mihomo_home/config.yaml as localFile without fabricating URL', () async {
      final root = await Directory.systemTemp.createTemp('meridian_sub_reconcile_');
      addTearDown(() async {
        if (root.existsSync()) await root.delete(recursive: true);
      });
      final targetDir = Directory('${root.path}/no_backup/thewyj-task09-data');
      final runtimeFile = File('${root.path}/files/mihomo_home/config.yaml');
      await runtimeFile.parent.create(recursive: true);
      await runtimeFile.writeAsString(
        'mixed-port: 17890\nproxies:\n  - name: Oregon\n    type: ss\n    server: 198.51.100.10\n    port: 443\n    cipher: aes-128-gcm\n    password: pass\nproxy-groups:\n  - name: PROXY\n    type: select\n    proxies:\n      - Oregon\n',
        flush: true,
      );

      final pm = ProfileManager(
        storageDir: targetDir.path,
        legacyStorageDir: '',
        runtimeConfigPath: runtimeFile.path,
        enableAutoUpdateTimer: false,
      );
      addTearDown(pm.dispose);
      await pm.initialize();

      expect(pm.profiles.length, 1);
      final p = pm.profiles.first;
      expect(p.sourceType, SubscriptionSourceType.localFile);
      expect(p.url, isEmpty);
      expect(p.proxyCount, 1);
      expect(pm.activeProfileId, p.id);
      expect(File(p.cachedYamlPath).existsSync(), isTrue);
    });

    test('does not reconcile empty placeholder config.yaml', () async {
      final root = await Directory.systemTemp.createTemp('meridian_sub_skip_empty_');
      addTearDown(() async {
        if (root.existsSync()) await root.delete(recursive: true);
      });
      final targetDir = Directory('${root.path}/no_backup/thewyj-task09-data');
      final runtimeFile = File('${root.path}/files/mihomo_home/config.yaml');
      await runtimeFile.parent.create(recursive: true);
      await runtimeFile.writeAsString('mixed-port: 17890\nmode: rule\n', flush: true);

      final pm = ProfileManager(
        storageDir: targetDir.path,
        legacyStorageDir: '',
        runtimeConfigPath: runtimeFile.path,
        enableAutoUpdateTimer: false,
      );
      addTearDown(pm.dispose);
      await pm.initialize();

      expect(pm.profiles, isEmpty);
      expect(pm.activeProfileId, isEmpty);
    });
  });
}
