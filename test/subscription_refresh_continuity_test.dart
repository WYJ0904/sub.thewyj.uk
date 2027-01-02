import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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
import 'package:yaml/yaml.dart';

class _FakeWinInet implements WinInetAdapter {
  WinInetSnapshot current = const WinInetSnapshot();
  int disableCalls = 0;

  @override
  bool get isSupported => true;
  @override
  bool applyManualProxy({
    required String host,
    required int port,
    required String bypassList,
  }) {
    current = WinInetSnapshot(
      flags: WinInetSnapshot.proxyTypeProxy,
      proxyServer: '$host:$port',
      proxyOverride: bypassList,
    );
    return true;
  }
  @override
  bool applyPacProxy({required String pacUrl}) => false;
  @override
  bool applySnapshot(WinInetSnapshot snapshot) {
    current = snapshot;
    return true;
  }
  @override
  List<String> detectOtherProxyProcesses({int? ownCorePid}) => const [];
  @override
  bool disableProxy() {
    disableCalls++;
    current = const WinInetSnapshot();
    return true;
  }
  @override
  bool isPidAlive(int pid) => false;
  @override
  List<ListeningPortOwner> listListeningPorts({int? filterPort}) => const [];
  @override
  WinInetSnapshot queryCurrentProxy() => current;
}

class _FakeTunEnv implements WindowsTunEnvironment {
  bool adapterUp = true;

  @override
  bool get isSupported => true;
  @override
  WindowsTunPrivilegeStatus checkPrivilege() => const WindowsTunPrivilegeStatus(
    isElevatedAdmin: true,
    helperServicePresent: false,
    helperServiceRunning: false,
  );
  @override
  List<String> detectOtherProxyProcesses() => const [];
  @override
  bool isPidAlive(int pid) => false;
  @override
  List<WindowsNetworkAdapter> listAdapters() => [
    if (adapterUp)
      const WindowsNetworkAdapter(
        index: 42,
        name: 'Meridian-TUN',
        description: 'Meridian Tunnel',
        ifType: 131,
        isUp: true,
        ipv4Addresses: ['198.18.0.1'],
      ),
  ];
  @override
  List<WindowsRouteEntry> listDefaultRoutes() => const [];
  @override
  bool requestElevationRelaunch() => false;
  @override
  ElevationLaunchResult requestElevationRelaunchWithStatus({
    List<String> extraArgs = const [],
  }) => const ElevationLaunchResult(status: ElevationLaunchStatus.failed);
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

class _TrackingBackend implements MihomoBackend {
  bool running = false;
  int applyCalls = 0;
  int startCalls = 0;
  int stopCalls = 0;
  int tunDisableCalls = 0;
  Map<String, String> lastSelectedMap = const {};
  Object? nextApplyError;
  CoreProxiesSnapshot proxies = const CoreProxiesSnapshot(
    groupNames: ['PROXY'],
    items: {
      'PROXY': CoreProxyItem(
        name: 'PROXY',
        type: 'Selector',
        now: 'Node-B',
        all: ['Node-A', 'Node-B'],
      ),
      'Node-A': CoreProxyItem(name: 'Node-A', type: 'Shadowsocks'),
      'Node-B': CoreProxyItem(name: 'Node-B', type: 'Shadowsocks'),
    },
  );

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => running;
  @override
  int? get corePid => running ? 7777 : null;
  @override
  String? get activeHomeDir => '';
  @override
  String? get activeConfigPath => '';
  @override
  int get activeMixedPort => 17930;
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
  Future<void> applyConfig({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {
    applyCalls++;
    lastSelectedMap = Map<String, String>.from(selectedMap);
    if (nextApplyError != null) throw nextApplyError!;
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
  Future<CoreTraffic> currentTraffic({bool onlyProxy = false}) async => CoreTraffic.zero;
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
  Future<CoreProxiesSnapshot> listProxies() async => proxies;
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
  }) async => const IpProbeOutcome(kind: IpProbeOutcomeKind.failed, errorDetail: 'stub');
  @override
  Future<void> resetConnections() async {}
  @override
  Future<bool> selectProxy({required String groupName, required String proxyName}) async => true;
  @override
  Future<void> setMode(MihomoMode mode) async {}
  @override
  Future<void> sideLoadProvider(String name, String data) async {}
  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    startCalls++;
    running = true;
  }
  @override
  Future<void> stop() async {
    stopCalls++;
    running = false;
  }
  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = '',
    Duration timeout = const Duration(seconds: 5),
  }) async => 55;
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
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {
    if (tunConfig['enable'] == false) tunDisableCalls++;
  }
  @override
  Future<String?> validateConfigFile(String path) async => null;
  @override
  Future<String?> validateYamlContent(String yaml) async => null;
}

const _subV1 = '''
mixed-port: 17930
mode: rule
log-level: info
proxies:
  - name: Node-A
    type: socks5
    server: 198.51.100.1
    port: 1080
  - name: Node-B
    type: socks5
    server: 198.51.100.2
    port: 1080
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - Node-A
      - Node-B
rules:
  - MATCH,PROXY
''';

const _subV2 = '''
mixed-port: 17930
mode: rule
log-level: info
proxies:
  - name: Node-A
    type: socks5
    server: 198.51.100.1
    port: 1080
  - name: Node-B
    type: socks5
    server: 198.51.100.2
    port: 1080
  - name: Node-C
    type: socks5
    server: 198.51.100.3
    port: 1080
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - Node-A
      - Node-B
      - Node-C
rules:
  - MATCH,PROXY
''';

void main() {
  group('Subscription refresh continuity (System Proxy + TUN preservation)', () {
    test('enforceIsolatedSafetyOverrides preserves active Meridian TUN and blocks untrusted TUN when inactive', () {
      const yamlWithTun = '''
mixed-port: 7890
mode: rule
tun:
  enable: true
  stack: system
  device: Untrusted-TUN
proxies: []
rules:
  - MATCH,DIRECT
''';
      final disabledOut = FlClashCoreDesktopBackend.enforceIsolatedSafetyOverridesForTest(
        yamlWithTun,
        mixedPort: 17930,
        mode: MihomoMode.rule,
      );
      final disabledDoc = loadYaml(disabledOut) as YamlMap;
      expect((disabledDoc['tun'] as YamlMap)['enable'], isFalse);

      final preservedOut = FlClashCoreDesktopBackend.enforceIsolatedSafetyOverridesForTest(
        yamlWithTun,
        mixedPort: 17930,
        mode: MihomoMode.global,
        activeTunConfig: const {
          'enable': true,
          'stack': 'mixed',
          'device': 'Meridian-TUN',
          'auto-route': true,
        },
      );
      final preservedDoc = loadYaml(preservedOut) as YamlMap;
      final tun = preservedDoc['tun'] as YamlMap;
      expect(tun['enable'], isTrue);
      expect(tun['device'], 'Meridian-TUN');
      expect(tun['stack'], 'mixed');
      expect(preservedDoc['mode'], 'global');
      expect(preservedDoc['mixed-port'], 17930);
    });

    test('computeHotReloadPatchIfOnlyGeneralChanged picks config.update for general keys and null for proxy/rule edits', () {
      final onlyLogLevel = FlClashCoreDesktopBackend.computeHotReloadPatchIfOnlyGeneralChanged(
        _subV1,
        _subV1.replaceFirst('log-level: info', 'log-level: debug'),
      );
      expect(onlyLogLevel, isNotNull);
      expect(onlyLogLevel, {'log-level': 'debug'});

      final proxyChanged = FlClashCoreDesktopBackend.computeHotReloadPatchIfOnlyGeneralChanged(
        _subV1,
        _subV2,
      );
      expect(proxyChanged, isNull);
    });

    test('Refreshing unchanged active subscription skips reload and preserves mode, node, proxy, and TUN', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_sub_noop_');
      addTearDown(() => tmp.delete(recursive: true));

      final srcFile = File('${tmp.path}${Platform.pathSeparator}sub.yaml');
      await srcFile.writeAsString(_subV1, flush: true);

      final winInet = _FakeWinInet();
      final tunEnv = _FakeTunEnv();
      final backend = _TrackingBackend();
      final session = CoreSessionController(
        backend: backend,
        stateMachine: FlagGlobeStateMachine(),
        isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path, mixedPort: 17930),
        systemProxyManager: WindowsSystemProxyManager(
          adapter: winInet,
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp.json')),
        ),
        tunManager: WindowsTunManager(
          environment: tunEnv,
          intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi.json')),
          journalFileOverride: File('${tmp.path}/tj.json'),
        ),
        desktopBridge: _NoopBridge(),
        sessionStore: MemoryRuntimeSessionStore(),
        nodeExitStore: NodeExitStore(persistence: MemoryNodeExitPersistence()),
      );
      final pm = ProfileManager(storageDir: tmp.path, enableAutoUpdateTimer: false);
      pm.coreSession = session;
      addTearDown(() async {
        await pm.waitForIdle();
        await session.logStore.flushDisk();
        pm.dispose();
        session.dispose();
      });

      await pm.initialize();
      final profile = await pm.importFromLocalFile(filePath: srcFile.path, name: 'Local-Sub');
      expect(await session.startCore(), isTrue);
      expect(await session.setOutboundMode(MihomoMode.global), isTrue);

      // Enable both System Proxy and TUN.
      final spRes = await session.toggleSystemProxy();
      expect(spRes.success, isTrue);
      final tunRes = await session.toggleTun(autoElevate: false);
      expect(tunRes.success, isTrue);
      expect(session.systemProxy.appliedByUs, isTrue);
      expect(session.tunManager.isEnabled, isTrue);

      // 1. Refresh identical content -> zero reload, zero stop, zero proxy/TUN drop!
      final sameRes = await pm.updateSubscription(profile.id);
      expect(sameRes.success, isTrue);
      expect(sameRes.message, contains('无变化'));
      expect(backend.applyCalls, 0);
      expect(backend.stopCalls, 0);
      expect(backend.tunDisableCalls, 0);
      expect(winInet.disableCalls, 0);
      expect(session.mode, MihomoMode.global);
      expect(session.selectedNodeName, 'Node-B');
      expect(session.systemProxy.appliedByUs, isTrue);
      expect(session.tunManager.isEnabled, isTrue);

      // 2. Transient adapter dip during intentional reload does NOT falsely clear TUN.
      session.tunManager.setReloading(true);
      tunEnv.adapterUp = false;
      await session.tunManager.refreshEnvironment(checkJournal: false);
      expect(session.tunManager.isEnabled, isTrue, reason: 'Reload guard prevents premature disconnect flip.');
      session.tunManager.setReloading(false);

      // 3. Real disconnect AFTER reload clears IS truthfully detected.
      await session.tunManager.refreshEnvironment(checkJournal: false);
      expect(session.tunManager.isEnabled, isFalse);

      // Restore adapter and re-enable TUN for changed-config test.
      // (Note: real disconnect in step 3 properly triggered onExternalTunLost
      // to clear backend _activeTunConfig, fixing OPEN-P1-03.)
      final tunDisableAfterExternalDrop = backend.tunDisableCalls;
      tunEnv.adapterUp = true;
      expect((await session.toggleTun(autoElevate: false)).success, isTrue);

      // 4. Refresh with actual new node -> reloads WITH merged live selection, keeps proxy & TUN!
      await srcFile.writeAsString(_subV2, flush: true);
      final changedRes = await pm.updateSubscription(profile.id);
      expect(changedRes.success, isTrue);
      expect(backend.applyCalls, 1);
      expect(backend.lastSelectedMap['PROXY'], 'Node-B');
      expect(backend.stopCalls, 0);
      expect(backend.tunDisableCalls, tunDisableAfterExternalDrop);
      expect(winInet.disableCalls, 0);
      expect(session.mode, MihomoMode.global);
      expect(session.selectedGroupName, 'PROXY');
      expect(session.selectedNodeName, 'Node-B');
      expect(session.systemProxy.appliedByUs, isTrue);
      expect(session.tunManager.isEnabled, isTrue);

      // 5. Refresh with apply failure preserves previous hash, mode, node, proxy & TUN!
      backend.nextApplyError = StateError('simulated core reject');
      await srcFile.writeAsString(
        _subV2.replaceFirst('198.51.100.3', '198.51.100.9'),
        flush: true,
      );
      final failRes = await pm.updateSubscription(profile.id);
      expect(failRes.success, isTrue); // saved
      expect(session.mode, MihomoMode.global);
      expect(session.selectedNodeName, 'Node-B');
      expect(session.systemProxy.appliedByUs, isTrue);
      expect(session.tunManager.isEnabled, isTrue);
      expect(backend.tunDisableCalls, tunDisableAfterExternalDrop);
      expect(winInet.disableCalls, 0);
    });
  });
}
