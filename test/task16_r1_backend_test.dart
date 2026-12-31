import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/node_exit_store.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/core/windows_desktop_bridge.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';

class _FakeWinInetAdapter implements WinInetAdapter {
  WinInetSnapshot snapshot = const WinInetSnapshot();
  @override
  bool get isSupported => true;
  @override
  bool applyManualProxy({required String host, required int port, required String bypassList}) {
    snapshot = WinInetSnapshot(
      flags: WinInetSnapshot.proxyTypeProxy,
      proxyServer: '$host:$port',
      proxyOverride: bypassList,
    );
    return true;
  }
  @override
  bool applyPacProxy({required String pacUrl}) => true;
  @override
  bool applySnapshot(WinInetSnapshot s) {
    snapshot = s;
    return true;
  }
  @override
  List<String> detectOtherProxyProcesses({int? ownCorePid}) => const [];
  @override
  bool disableProxy() {
    snapshot = const WinInetSnapshot();
    return true;
  }
  @override
  bool isPidAlive(int pid) => false;
  @override
  List<ListeningPortOwner> listListeningPorts({int? filterPort}) => const [];
  @override
  WinInetSnapshot queryCurrentProxy() => snapshot;
}

class _FakeTunEnv implements WindowsTunEnvironment {
  bool elevated = false;
  List<WindowsNetworkAdapter> adapters = [];
  List<WindowsRouteEntry> routes = [];
  List<String> proxyProcs = [];
  ElevationLaunchResult nextLaunchResult = const ElevationLaunchResult(
    status: ElevationLaunchStatus.accepted,
  );
  List<String> lastExtraArgs = [];
  int launchCount = 0;

  @override
  bool get isSupported => true;
  @override
  WindowsTunPrivilegeStatus checkPrivilege() => WindowsTunPrivilegeStatus(
    isElevatedAdmin: elevated,
    helperServicePresent: false,
    helperServiceRunning: false,
  );
  @override
  List<WindowsNetworkAdapter> listAdapters() => adapters;
  @override
  List<WindowsRouteEntry> listDefaultRoutes() => routes;
  @override
  List<String> detectOtherProxyProcesses() => proxyProcs;
  @override
  bool isPidAlive(int pid) => false;
  @override
  bool requestElevationRelaunch() => requestElevationRelaunchWithStatus().accepted;
  @override
  ElevationLaunchResult requestElevationRelaunchWithStatus({
    List<String> extraArgs = const [],
  }) {
    launchCount++;
    lastExtraArgs = List<String>.from(extraArgs);
    return nextLaunchResult;
  }
}

class _FakeMihomoBackend implements MihomoBackend {
  bool _running = false;
  String? startedConfigPath;
  String? appliedConfigPath;
  Map<String, String> lastStartSelectedMap = {};
  Map<String, String> lastApplySelectedMap = {};
  MihomoMode currentMode = MihomoMode.rule;
  List<Map<String, dynamic>> tunPatches = [];
  bool failTunEnable = false;
  final Map<String, String> groupNow = {'PROXY': 'Node-A'};
  Map<String, CoreProxyItem> proxies = {
    'PROXY': const CoreProxyItem(
      name: 'PROXY',
      type: 'Selector',
      now: 'Node-A',
      all: ['Node-A', 'Node-B', 'DIRECT'],
    ),
    'Node-A': const CoreProxyItem(name: 'Node-A', type: 'Trojan'),
    'Node-B': const CoreProxyItem(name: 'Node-B', type: 'VLESS'),
    'DIRECT': const CoreProxyItem(name: 'DIRECT', type: 'Direct'),
  };

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => _running;
  @override
  int? get corePid => _running ? 4242 : null;
  @override
  String? get activeHomeDir => 'C:\\temp\\fake-home';
  @override
  String? get activeConfigPath => appliedConfigPath ?? startedConfigPath;
  @override
  int get activeMixedPort => 17890;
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
    startedConfigPath = config.configYamlPath;
    lastStartSelectedMap = Map<String, String>.from(selectedMap);
    currentMode = initialMode;
    for (final e in selectedMap.entries) {
      if (proxies[e.key]?.isGroup == true) {
        groupNow[e.key] = e.value;
        proxies[e.key] = proxies[e.key]!.copyWith(now: e.value);
      }
    }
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
  }) async {
    appliedConfigPath = configYamlPath;
    lastApplySelectedMap = Map<String, String>.from(selectedMap);
    if (configYamlPath.contains('sub_b')) {
      proxies = {
        'ALT': const CoreProxyItem(
          name: 'ALT',
          type: 'Selector',
          now: 'Alt-Node-1',
          all: ['Alt-Node-1', 'DIRECT'],
        ),
        'Alt-Node-1': const CoreProxyItem(name: 'Alt-Node-1', type: 'Shadowsocks'),
        'DIRECT': const CoreProxyItem(name: 'DIRECT', type: 'Direct'),
      };
    }
  }

  @override
  Future<void> applyConfigExact({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) => applyConfig(configYamlPath: configYamlPath, selectedMap: selectedMap);

  @override
  Future<void> clearDnsCache() async {}
  @override
  Future<void> closeAllConnections() async {}
  @override
  Future<void> closeConnection(String id) async {}
  @override
  Future<CoreTraffic> currentTraffic({bool onlyProxy = false}) async =>
      const CoreTraffic(up: 1024, down: 2048);
  @override
  Future<List<List<Map<String, dynamic>>>> decodeShareLinks(List<String> lines) async => const [];
  @override
  Future<List<String>> encodeShareLinks(List<Map<String, dynamic>> proxies) async => const [];
  @override
  Future<CoreProviderItem?> getProvider(String name) async => null;
  @override
  Future<Map<String, dynamic>?> getProxyDefinition(String name) async => null;
  @override
  Future<List<CoreConnectionItem>> listConnections() async => const [];
  @override
  Future<List<CoreProviderItem>> listProviders() async => const [];
  @override
  Future<CoreProxiesSnapshot> listProxies() async => CoreProxiesSnapshot(
    groupNames: proxies.values.where((p) => p.isGroup).map((p) => p.name).toList(),
    items: Map<String, CoreProxyItem>.from(proxies),
  );
  @override
  Future<List<CoreRuleItem>> listRules() async => const [
    CoreRuleItem(index: 0, type: 'MATCH', payload: '', proxy: 'PROXY'),
  ];
  @override
  Future<CoreMemoryStats> memoryStats() async => CoreMemoryStats.zero;
  @override
  Future<void> patchLiveConfig(Map<String, dynamic> patch) async {}
  @override
  Future<IpProbeOutcome> probeOutboundIp({
    String proxyName = '',
    Duration timeout = const Duration(seconds: 6),
  }) async => const IpProbeOutcome(
    kind: IpProbeOutcomeKind.verified,
    info: IpLookupInfo(
      ip: '203.0.113.10',
      countryCode: 'US',
      sourceUrl: 'https://ipinfo.io/json',
      delayMs: 88,
      chains: ['Node-A', 'PROXY'],
    ),
  );
  @override
  Future<void> resetConnections() async {}
  @override
  Future<bool> selectProxy({required String groupName, required String proxyName}) async {
    groupNow[groupName] = proxyName;
    if (proxies[groupName] != null) {
      proxies[groupName] = proxies[groupName]!.copyWith(now: proxyName);
    }
    return true;
  }
  @override
  Future<void> setMode(MihomoMode mode) async {
    currentMode = mode;
  }
  @override
  Future<void> sideLoadProvider(String name, String data) async {}
  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  }) async => 92;
  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async =>
      const CoreTraffic(up: 10000, down: 50000);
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
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {
    tunPatches.add(Map<String, dynamic>.from(tunConfig));
    if (failTunEnable && tunConfig['enable'] == true) {
      throw const MihomoCoreException('tun_failed', 'simulated error');
    }
  }
  @override
  Future<String?> validateConfigFile(String path) async => null;
  @override
  Future<String?> validateYamlContent(String yaml) async => null;
}

class _FakeDesktopBridge extends WindowsDesktopBridge {
  int quitCount = 0;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> updateTray(WindowsTraySnapshot snapshot) async {}
  @override
  Future<void> quitApplication() async {
    quitCount++;
  }
  @override
  Future<void> dispose() async {}
}

void main() {
  group('Task 16-R1 TUN conflict classification (no Teredo false positives)', () {
    test('ignores Teredo, IP-HTTPS, 6to4, WSL Hyper-V, WAN Miniports, and disconnected TAP', () async {
      final env = _FakeTunEnv()
        ..elevated = true
        ..adapters = const [
          WindowsNetworkAdapter(
            index: 18,
            name: 'Teredo Tunneling Pseudo-Interface',
            description: '',
            isUp: true, // Even when UP, must NOT be flagged!
            ifType: 131,
          ),
          WindowsNetworkAdapter(
            index: 9,
            name: 'Microsoft IP-HTTPS Platform Interface',
            description: '',
            isUp: true,
            ifType: 131,
          ),
          WindowsNetworkAdapter(
            index: 3,
            name: '6to4 Adapter',
            description: '',
            isUp: true,
            ifType: 131,
          ),
          WindowsNetworkAdapter(
            index: 70,
            name: 'vEthernet (WSL (Hyper-V firewall))',
            description: 'Hyper-V Virtual Ethernet Adapter',
            isUp: true,
            ifType: 53,
            ipv4Addresses: ['172.24.144.1'],
          ),
          WindowsNetworkAdapter(
            index: 25,
            name: '本地连接* 8',
            description: 'WAN Miniport (IP)',
            isUp: true,
            ifType: 131,
          ),
          WindowsNetworkAdapter(
            index: 6,
            name: '本地连接',
            description: 'QMTAP Adapter V9',
            isUp: false,
          ),
          WindowsNetworkAdapter(
            index: 12,
            name: 'Radmin VPN',
            description: 'Famatech Radmin VPN Ethernet Adapter',
            isUp: true,
            ipv4Addresses: ['26.1.2.3'],
          ),
          WindowsNetworkAdapter(
            index: 4,
            name: 'WLAN',
            description: 'MediaTek Wi-Fi 6E',
            isUp: true,
            ipv4Addresses: ['192.168.1.20'],
          ),
        ]
        ..routes = const [
          WindowsRouteEntry(
            interfaceIndex: 12,
            interfaceAlias: 'Radmin VPN',
            destinationPrefix: '0.0.0.0/0',
            nextHop: '26.0.0.1',
            routeMetric: 9256,
            interfaceMetric: 1,
          ),
          WindowsRouteEntry(
            interfaceIndex: 4,
            interfaceAlias: 'WLAN',
            destinationPrefix: '0.0.0.0/0',
            nextHop: '192.168.1.1',
            routeMetric: 0,
            interfaceMetric: 30,
          ),
        ];

      final manager = WindowsTunManager(
        environment: env,
        intentStore: PendingTunIntentStore(
          fileOverride: File('${Directory.systemTemp.path}/t16r1_ign_intent.json'),
        ),
        journalFileOverride: File('${Directory.systemTemp.path}/t16r1_ign_journal.json'),
      );
      addTearDown(manager.dispose);

      final assessment = await manager.assessEnvironment();
      expect(assessment.takeoverConflicts, isEmpty);
      expect(assessment.canEnableDirectly, isTrue);
      expect(assessment.ignoredAdapters.length, greaterThanOrEqualTo(6));
      expect(assessment.informationalItems.any((i) => i.adapterOrResource == 'Radmin VPN'), isTrue);

      final res = await manager.enableDetailed(
        coreRunning: true,
        applyToCore: (cfg) async {
          env.adapters = [
            ...env.adapters,
            const WindowsNetworkAdapter(
              index: 99,
              name: 'Meridian-TUN',
              description: 'Wintun Userspace Tunnel',
              isUp: true,
              ipv4Addresses: ['172.19.0.1'],
            ),
          ];
          return (success: true, error: '');
        },
      );
      expect(res.success, isTrue);
      expect(manager.isEnabled, isTrue);
      await manager.disable(applyToCore: (_) async => (success: true, error: ''));
    });

    test('flags active Clash Party Mihomo TUN default route as confirmTakeover', () async {
      final env = _FakeTunEnv()
        ..elevated = true
        ..adapters = const [
          WindowsNetworkAdapter(
            index: 2,
            name: 'Mihomo',
            description: 'Meta Tunnel',
            isUp: true,
            ipv4Addresses: ['198.18.0.1'],
          ),
        ]
        ..routes = const [
          WindowsRouteEntry(
            interfaceIndex: 2,
            interfaceAlias: 'Mihomo',
            destinationPrefix: '0.0.0.0/0',
            nextHop: '198.18.0.2',
            routeMetric: 0,
          ),
        ];

      final manager = WindowsTunManager(
        environment: env,
        intentStore: PendingTunIntentStore(
          fileOverride: File('${Directory.systemTemp.path}/t16r1_conf_intent.json'),
        ),
        journalFileOverride: File('${Directory.systemTemp.path}/t16r1_conf_journal.json'),
      );
      addTearDown(manager.dispose);

      final res = await manager.enableDetailed(
        coreRunning: true,
        applyToCore: (_) async => (success: true, error: ''),
      );
      expect(res.outcome, TunEnableOutcome.needsTakeoverConfirmation);
      expect(manager.isEnabled, isFalse);
      expect(res.assessment!.takeoverConflicts.single.adapterOrResource, 'Mihomo');
    });

    test('detects IPv4 CIDR overlap accurately', () {
      expect(ipv4AddressOverlapsCidr('172.19.0.2', '172.19.0.1/30'), isTrue);
      expect(ipv4AddressOverlapsCidr('172.19.0.5', '172.19.0.1/30'), isFalse);
      expect(ipv4AddressOverlapsCidr('192.168.1.1', '172.19.0.1/30'), isFalse);
    });

    test('rolls back cleanly when adapter fails to come UP', () async {
      final env = _FakeTunEnv()..elevated = true;
      final calls = <Map<String, dynamic>>[];
      final manager = WindowsTunManager(
        environment: env,
        intentStore: PendingTunIntentStore(
          fileOverride: File('${Directory.systemTemp.path}/t16r1_rb_intent.json'),
        ),
        journalFileOverride: File('${Directory.systemTemp.path}/t16r1_rb_journal.json'),
      );
      addTearDown(manager.dispose);

      final res = await manager.enableDetailed(
        coreRunning: true,
        applyToCore: (cfg) async {
          calls.add(cfg);
          return (success: true, error: '');
        },
      );
      expect(res.success, isFalse);
      expect(calls.length, 2);
      expect(calls.first['enable'], isTrue);
      expect(calls.last['enable'], isFalse);
      expect(manager.isEnabled, isFalse);
    });
  });

  group('Task 16-R1 TUN UAC auto-elevation & intent recovery', () {
    test('non-admin persists intent, launches UAC, and restores TUN after elevated restart', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_elev_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final intentFile = File('${tmp.path}/pending_tun_intent.json');
      final sessionStore = MemoryRuntimeSessionStore();
      final env = _FakeTunEnv()
        ..elevated = false
        ..nextLaunchResult = const ElevationLaunchResult(
          status: ElevationLaunchStatus.accepted,
        );
      final backend = _FakeMihomoBackend();
      final bridge = _FakeDesktopBridge();
      final tun = WindowsTunManager(
        environment: env,
        intentStore: PendingTunIntentStore(fileOverride: intentFile),
        journalFileOverride: File('${tmp.path}/tun_journal.json'),
      );
      final session = CoreSessionController(
        backend: backend,
        stateMachine: FlagGlobeStateMachine(),
        isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
        sessionStore: sessionStore,
        nodeExitStore: NodeExitStore(persistence: MemoryNodeExitPersistence()),
        systemProxyManager: WindowsSystemProxyManager(
          adapter: _FakeWinInetAdapter(),
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp.json')),
        ),
        tunManager: tun,
        desktopBridge: bridge,
      );
      session.setActiveProfileContext(
        profileId: 'sub_real_1',
        profileName: 'wyj',
        configYamlPath: '${tmp.path}/sub_a.yaml',
        userinfo: null,
      );
      await session.setOutboundMode(MihomoMode.global);
      await session.startCore();
      await session.selectNode(groupName: 'PROXY', proxyName: 'Node-B');

      final res = await session.toggleTun();
      expect(res.success, isTrue);
      expect(env.launchCount, 1);
      expect(bridge.quitCount, 1);
      expect(intentFile.existsSync(), isTrue);
      expect(env.lastExtraArgs, contains('--admin-restart-for-tun'));
      final tokenArg = env.lastExtraArgs.firstWhere((a) => a.startsWith('--tun-intent-token='));

      // Simulate elevated restart consuming the one-shot intent.
      final envElevated = _FakeTunEnv()..elevated = true;
      final backend2 = _FakeMihomoBackend();
      final tun2 = WindowsTunManager(
        environment: envElevated,
        intentStore: PendingTunIntentStore(fileOverride: intentFile),
        journalFileOverride: File('${tmp.path}/tun_journal.json'),
      );
      final session2 = CoreSessionController(
        backend: backend2,
        stateMachine: FlagGlobeStateMachine(),
        isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
        sessionStore: sessionStore,
        nodeExitStore: NodeExitStore(persistence: MemoryNodeExitPersistence()),
        systemProxyManager: WindowsSystemProxyManager(
          adapter: _FakeWinInetAdapter(),
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp.json')),
        ),
        tunManager: tun2,
        desktopBridge: _FakeDesktopBridge(),
      );
      session2.setActiveProfileContext(
        profileId: 'sub_real_1',
        profileName: 'wyj',
        configYamlPath: '${tmp.path}/sub_a.yaml',
        userinfo: null,
      );
      // Make adapter appear UP once core receives tun enable patch.
      envElevated.adapters = const [
        WindowsNetworkAdapter(
          index: 88,
          name: 'Meridian-TUN',
          description: 'Wintun Userspace Tunnel',
          isUp: true,
          ipv4Addresses: ['172.19.0.1'],
        ),
      ];

      await session2.initializeTask10Services(
        launchArgs: ['--admin-restart-for-tun', tokenArg],
      );
      expect(intentFile.existsSync(), isFalse); // One-shot consumed!
      expect(backend2.isRunning, isTrue);
      expect(backend2.currentMode, MihomoMode.global);
      expect(backend2.lastStartSelectedMap['PROXY'], 'Node-B');
      expect(backend2.startedConfigPath, '${tmp.path}/sub_a.yaml');
      expect(tun2.isEnabled, isTrue);

      await session.logStore.flushDisk();
      await session2.logStore.flushDisk();
      session.dispose();
      session2.dispose();
    });

    test('UAC cancellation clears pending intent and rolls back safely', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_cancel_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final intentFile = File('${tmp.path}/pending_tun_intent.json');
      final env = _FakeTunEnv()
        ..elevated = false
        ..nextLaunchResult = const ElevationLaunchResult(
          status: ElevationLaunchStatus.userCancelled,
          errorCode: 1223,
        );
      final bridge = _FakeDesktopBridge();
      final session = CoreSessionController(
        backend: _FakeMihomoBackend(),
        stateMachine: FlagGlobeStateMachine(),
        isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
        sessionStore: MemoryRuntimeSessionStore(),
        systemProxyManager: WindowsSystemProxyManager(
          adapter: _FakeWinInetAdapter(),
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp.json')),
        ),
        tunManager: WindowsTunManager(
          environment: env,
          intentStore: PendingTunIntentStore(fileOverride: intentFile),
          journalFileOverride: File('${tmp.path}/tun_journal.json'),
        ),
        desktopBridge: bridge,
      );
      addTearDown(session.dispose);

      final res = await session.toggleTun();
      expect(res.success, isFalse);
      expect(intentFile.existsSync(), isFalse);
      expect(bridge.quitCount, 0);
      expect(session.operation.status, BackendOperationStatus.cancelled);
    });
  });

  group('Task 16-R1 real subscription wiring & unified backend contract', () {
    test('ProfileManager pushes active YAML to coreSession and reloads on switch', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_sub_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final backend = _FakeMihomoBackend();
      final session = CoreSessionController(
        backend: backend,
        stateMachine: FlagGlobeStateMachine(),
        isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
        sessionStore: MemoryRuntimeSessionStore(),
        nodeExitStore: NodeExitStore(persistence: MemoryNodeExitPersistence()),
        systemProxyManager: WindowsSystemProxyManager(
          adapter: _FakeWinInetAdapter(),
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp.json')),
        ),
        tunManager: WindowsTunManager(
          environment: _FakeTunEnv()..elevated = true,
          intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi.json')),
          journalFileOverride: File('${tmp.path}/tj.json'),
        ),
        desktopBridge: _FakeDesktopBridge(),
      );
      final pm = ProfileManager(
        storageDir: '${tmp.path}/profiles',
        coreSession: session,
        enableAutoUpdateTimer: false,
      );
      addTearDown(() async {
        await pm.waitForIdle();
        await session.logStore.flushDisk();
        pm.dispose();
        session.dispose();
      });

      await pm.initialize();
      final subA = await pm.importFromText(
        name: 'Sub A',
        text: '''
mixed-port: 7890
mode: rule
proxies:
  - name: Node-A
    type: ss
    server: 198.51.100.1
    port: 8388
    cipher: aes-256-gcm
    password: dummy-password-1
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - Node-A
      - DIRECT
rules:
  - MATCH,PROXY
''',
      );
      final subB = await pm.importFromText(
        name: 'Sub B',
        text: '''
mixed-port: 7890
mode: rule
proxies:
  - name: Alt-Node-1
    type: ss
    server: 198.51.100.2
    port: 8388
    cipher: aes-256-gcm
    password: dummy-password-2
proxy-groups:
  - name: ALT
    type: select
    proxies:
      - Alt-Node-1
      - DIRECT
rules:
  - MATCH,ALT
''',
      );

      expect(session.defaultConfigYamlPath, subA.cachedYamlPath);
      final ok = await session.startCore();
      expect(ok, isTrue);
      expect(backend.startedConfigPath, subA.cachedYamlPath);

      final snap = session.backendState;
      expect(snap.hasLoadedRealNodes, isTrue);
      expect(snap.coreRunning, isTrue);
      expect(snap.exit.isVerified, isTrue);
      expect(snap.groups.single.name, 'PROXY');
      expect(snap.groups.single.realNodeCount, 2);

      // Switching active profile must reload running core!
      await pm.setActiveProfile(subB.id);
      expect(backend.appliedConfigPath, subB.cachedYamlPath);
      expect(session.activeProfileId, subB.id);
    });
  });
}
