import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/node_exit_store.dart';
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

class _ModeFakeBackend implements MihomoBackend {
  bool _running = false;
  MihomoMode mode = MihomoMode.rule;
  String globalNow = 'DIRECT';
  String proxyNow = 'Oregon';
  final List<String> probedTargets = [];
  final StreamController<CoreLogEntry> _logs = StreamController.broadcast();
  final StreamController<CoreLifecycleStatus> _status = StreamController.broadcast();
  final StreamController<CoreDnsQueryEntry> _dns = StreamController.broadcast();

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => _running;
  @override
  int? get corePid => null;
  @override
  String? get activeHomeDir => null;
  @override
  String? get activeConfigPath => null;
  @override
  int get activeMixedPort => 17890;
  @override
  Stream<CoreLogEntry> get logs => _logs.stream;
  @override
  Stream<CoreLifecycleStatus> get statusStream => _status.stream;
  @override
  Stream<CoreDnsQueryEntry> get dnsQueries => _dns.stream;
  @override
  SystemCapabilityStatus get systemProxyCapability => const SystemCapabilityStatus(available: false, enabled: false, statusText: '');
  @override
  SystemCapabilityStatus get tunCapability => const SystemCapabilityStatus(available: false, enabled: false, statusText: '');
  @override
  SystemCapabilityStatus get vpnServiceCapability => const SystemCapabilityStatus(available: false, enabled: false, statusText: '');
  @override
  SystemCapabilityStatus get networkPermissionCapability => const SystemCapabilityStatus(available: true, enabled: true, statusText: '');

  @override
  Future<void> start({required IsolatedCoreConfig config, MihomoMode initialMode = MihomoMode.rule, Map<String, String> selectedMap = const {}}) async {
    _running = true;
    mode = initialMode;
    if (selectedMap['GLOBAL'] != null) globalNow = selectedMap['GLOBAL']!;
    if (selectedMap['PROXY'] != null) proxyNow = selectedMap['PROXY']!;
  }

  @override
  Future<void> stop() async {
    _running = false;
  }

  @override
  Future<void> setMode(MihomoMode m) async {
    mode = m;
  }

  @override
  Future<CoreProxiesSnapshot> listProxies() async {
    return CoreProxiesSnapshot(
      groupNames: const ['GLOBAL', 'PROXY'],
      items: {
        'GLOBAL': CoreProxyItem(
          name: 'GLOBAL',
          type: 'Selector',
          all: const ['DIRECT', 'REJECT', 'Oregon', 'Tokyo'],
          now: globalNow,
        ),
        'PROXY': CoreProxyItem(
          name: 'PROXY',
          type: 'Selector',
          all: const ['Oregon', 'Tokyo', 'DIRECT'],
          now: proxyNow,
        ),
        'Oregon': const CoreProxyItem(name: 'Oregon', type: 'Shadowsocks'),
        'Tokyo': const CoreProxyItem(name: 'Tokyo', type: 'Shadowsocks'),
        'DIRECT': const CoreProxyItem(name: 'DIRECT', type: 'Direct'),
      },
    );
  }

  @override
  Future<bool> selectProxy({required String groupName, required String proxyName}) async {
    if (groupName == 'GLOBAL') globalNow = proxyName;
    if (groupName == 'PROXY') proxyNow = proxyName;
    return true;
  }

  @override
  Future<IpProbeOutcome> probeOutboundIp({String proxyName = '', Duration timeout = const Duration(seconds: 6)}) async {
    probedTargets.add(proxyName);
    return IpProbeOutcome(
      kind: IpProbeOutcomeKind.verified,
      info: IpLookupInfo(
        ip: '198.51.100.1',
        countryCode: proxyName == 'GLOBAL' && globalNow == 'Tokyo' ? 'JP' : 'US',
        sourceUrl: 'https://api.ip.sb/geoip',
        city: '',
      ),
      coreEpoch: 1,
      routeVersion: 1,
    );
  }

  @override
  Future<void> applyConfig({required String configYamlPath, Map<String, String> selectedMap = const {}}) async {}
  @override
  Future<void> applyConfigExact({required String configYamlPath, Map<String, String> selectedMap = const {}}) async {}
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
  Future<List<CoreRuleItem>> listRules() async => const [];
  @override
  Future<CoreMemoryStats> memoryStats() async => CoreMemoryStats.zero;
  @override
  Future<void> patchLiveConfig(Map<String, dynamic> patch) async {}
  @override
  Future<void> resetConnections() async {}
  @override
  Future<void> sideLoadProvider(String name, String data) async {}
  @override
  Future<int> testDelay({required String proxyName, String testUrl = 'https://www.gstatic.com/generate_204', Duration timeout = const Duration(seconds: 5)}) async => 80;
  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async => CoreTraffic.zero;
  @override
  Future<void> updateGeoData(String geoType) async {}
  @override
  Future<void> updateGeoSettings({bool? autoUpdate, int? intervalHours, Map<String, String>? geoxUrls}) async {}
  @override
  Future<void> updateProvider(String name) async {}
  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {}
  @override
  Future<String?> validateConfigFile(String path) async => null;
  @override
  Future<String?> validateYamlContent(String yaml) async => null;
}

void main() {
  test('global uses GLOBAL, rule uses PROXY, DIRECT stays honest, selections persist separately', () async {
    final tmp = await Directory.systemTemp.createTemp('meridian_mode_sync_');
    addTearDown(() async {
      if (tmp.existsSync()) await tmp.delete(recursive: true);
    });
    final backend = _ModeFakeBackend();
    final sessionStore = MemoryRuntimeSessionStore();
    final controller = CoreSessionController(
      backend: backend,
      stateMachine: FlagGlobeStateMachine(
        initialCoreStatus: GlobeCoreStatus.stopped,
        initialExitState: GlobeExitVerificationState.idle,
        initialMode: GlobeOutboundMode.rule,
      ),
      isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
      sessionStore: sessionStore,
      nodeExitStore: NodeExitStore(persistence: MemoryNodeExitPersistence()),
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
    addTearDown(controller.dispose);

    expect(await controller.startCore(), isTrue);
    // Rule mode MUST bind to PROXY (not GLOBAL).
    expect(controller.selectedGroupName, 'PROXY');
    expect(controller.selectedNodeName, 'Oregon');

    // Switch to global: MUST bind to GLOBAL and truthfully show DIRECT (not Oregon!).
    expect(await controller.setOutboundMode(MihomoMode.global), isTrue);
    expect(controller.selectedGroupName, 'GLOBAL');
    expect(controller.selectedNodeName, 'DIRECT');

    // Select Tokyo in GLOBAL -> GLOBAL = Tokyo, PROXY stays Oregon.
    await controller.selectNode(groupName: 'GLOBAL', proxyName: 'Tokyo');
    expect(controller.selectedGroupName, 'GLOBAL');
    expect(controller.selectedNodeName, 'Tokyo');
    expect(backend.globalNow, 'Tokyo');
    expect(backend.proxyNow, 'Oregon');

    // Editing PROXY while in global must NOT hijack Home away from GLOBAL.
    await controller.selectNode(groupName: 'PROXY', proxyName: 'Oregon');
    expect(controller.selectedGroupName, 'GLOBAL');
    expect(controller.selectedNodeName, 'Tokyo');

    // Switch back to rule -> restores PROXY / Oregon.
    expect(await controller.setOutboundMode(MihomoMode.rule), isTrue);
    expect(controller.selectedGroupName, 'PROXY');
    expect(controller.selectedNodeName, 'Oregon');

    // Switch to direct -> displays DIRECT honestly.
    expect(await controller.setOutboundMode(MihomoMode.direct), isTrue);
    expect(controller.selectedNodeName, 'DIRECT');

    // Switch back to global -> restores GLOBAL / Tokyo.
    expect(await controller.setOutboundMode(MihomoMode.global), isTrue);
    expect(controller.selectedGroupName, 'GLOBAL');
    expect(controller.selectedNodeName, 'Tokyo');

    // Both group selections are saved separately.
    final savedMap = controller.persistedSession.selectedMapFor('_default');
    expect(savedMap['GLOBAL'], 'Tokyo');
    expect(savedMap['PROXY'], 'Oregon');
  });
}
