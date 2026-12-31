import 'dart:convert';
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

class _FakeApplyBackend implements MihomoBackend {
  bool _running = false;
  Object? nextApplyError;
  MihomoMode mode = MihomoMode.rule;
  final Map<String, CoreProxyItem> proxies = {
    'PROXY': const CoreProxyItem(
      name: 'PROXY',
      type: 'Selector',
      now: 'Node-A',
      all: ['Node-A', 'DIRECT'],
    ),
    'Node-A': const CoreProxyItem(name: 'Node-A', type: 'Trojan'),
    'DIRECT': const CoreProxyItem(name: 'DIRECT', type: 'Direct'),
  };

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => _running;
  @override
  int? get corePid => _running ? 7777 : null;
  @override
  String? get activeHomeDir => '';
  @override
  String? get activeConfigPath => '';
  @override
  int get activeMixedPort => 17912;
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
  }) async {
    final err = nextApplyError;
    if (err != null) throw err;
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
  Future<CoreProxiesSnapshot> listProxies() async => CoreProxiesSnapshot(
    groupNames: const ['PROXY'],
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
  }) async => const IpProbeOutcome(
    kind: IpProbeOutcomeKind.verified,
    info: IpLookupInfo(
      ip: '8.8.4.4',
      countryCode: 'US',
      sourceUrl: 'https://ipinfo.io/json',
      chains: ['Node-A', 'PROXY'],
    ),
    coreEpoch: 1,
    routeVersion: 1,
  );
  @override
  Future<void> resetConnections() async {}
  @override
  Future<bool> selectProxy({required String groupName, required String proxyName}) async => true;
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
  }) async => 40;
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

String _yaml(String nodeName, String server, int port) => '''
mixed-port: 7890
mode: rule
proxies:
  - name: "$nodeName"
    type: trojan
    server: $server
    port: $port
    password: dummy-password
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - "$nodeName"
      - DIRECT
rules:
  - MATCH,PROXY
''';

void main() {
  test('P04-1 distinguishes selectedProfileId vs appliedProfileId across failed switch, unrelated ops, update failure, recovery, and stop', () async {
    final tmp = await Directory.systemTemp.createTemp('meridian_p04_');
    addTearDown(() async {
      try {
        if (tmp.existsSync()) await tmp.delete(recursive: true);
      } catch (_) {}
    });

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var reqCount = 0;
    server.listen((req) {
      reqCount++;
      req.response
        ..statusCode = HttpStatus.ok
        ..write(
          reqCount <= 1
              ? _yaml('Node-A', '198.51.100.1', 8443)
              : _yaml('Node-A-Updated', '198.51.100.9', 8443),
        )
        ..close();
    });

    var now = DateTime.utc(2026, 12, 30, 14, 0, 0);
    final backend = _FakeApplyBackend();
    final store = NodeExitStore(persistence: MemoryNodeExitPersistence());
    final session = CoreSessionController(
      backend: backend,
      stateMachine: FlagGlobeStateMachine(),
      isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
      sessionStore: MemoryRuntimeSessionStore(),
      nodeExitStore: store,
      clock: () => now,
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
    addTearDown(() async {
      await pm.waitForIdle();
      await session.logStore.flushDisk();
      pm.dispose();
      session.dispose();
      store.dispose();
    });

    await pm.initialize();
    final subA = await pm.importFromUrl(
      name: 'Sub A',
      url: 'http://127.0.0.1:${server.port}/sub.yaml',
    );
    final subB = await pm.importFromText(
      name: 'Sub B',
      text: _yaml('Node-B', '198.51.100.2', 443),
    );

    // 1. Start core -> Sub A is both selected and applied.
    expect(await session.startCore(), isTrue);
    final st1 = session.backendState.profileApplyState;
    expect(st1.selectedProfileId, subA.id);
    expect(st1.appliedProfileId, subA.id);
    expect(st1.appliedRevision, 1);
    expect(st1.status, ProfileApplyStatus.applied);
    expect(st1.hasPendingMismatch, isFalse);
    expect(st1.toJson()['updatedAt'].toString(), endsWith('Z'));

    // 2. Switch to Sub B while core rejects apply -> selected=B, applied=A!
    now = DateTime.utc(2026, 12, 30, 14, 1, 0);
    backend.nextApplyError = const MihomoCoreException(
      'config_invalid',
      r'invalid proxy at C:\Users\alice\sub.yaml',
    );
    await pm.setActiveProfile(subB.id);

    final st2 = session.backendState.profileApplyState;
    expect(st2.selectedProfileId, subB.id);
    expect(st2.appliedProfileId, subA.id);
    expect(st2.appliedRevision, 1); // Unchanged!
    expect(st2.status, ProfileApplyStatus.failed);
    expect(st2.lastAttemptProfileId, subB.id);
    expect(st2.hasPendingMismatch, isTrue);
    expect(st2.lastError, isNotEmpty);
    expect(st2.lastError, isNot(contains(r'\Users\alice')));
    expect(st2.resultsByProfile[subB.id]?.status, ProfileApplyStatus.failed);
    expect(st2.resultsByProfile[subB.id]?.appliedProfileId, subA.id);

    // 3. Unrelated subsequent operation overwrites `operation`, NOT `profileApplyState`!
    expect(await session.setOutboundMode(MihomoMode.global), isTrue);
    expect(session.backendState.operation.kind, BackendOperationKind.switchMode);
    expect(session.backendState.operation.status, BackendOperationStatus.succeeded);
    final st3 = session.backendState.profileApplyState;
    expect(st3.selectedProfileId, subB.id);
    expect(st3.appliedProfileId, subA.id);
    expect(st3.status, ProfileApplyStatus.failed);
    expect(st3.hasPendingMismatch, isTrue);
    expect(st3.resultsByProfile[subB.id]?.status, ProfileApplyStatus.failed);

    // 4. Recovery: switch back to Sub A and apply succeeds -> mismatch cleared!
    now = DateTime.utc(2026, 12, 30, 14, 2, 0);
    backend.nextApplyError = null;
    await pm.setActiveProfile(subA.id);
    final st4 = session.backendState.profileApplyState;
    expect(st4.selectedProfileId, subA.id);
    expect(st4.appliedProfileId, subA.id);
    // Unchanged already-applied profile skips reload and keeps revision 1 intact.
    expect(st4.appliedRevision, 1);
    expect(st4.status, ProfileApplyStatus.applied);
    expect(st4.hasPendingMismatch, isFalse);
    expect(st4.lastError, isEmpty);

    // 5. Update active subscription with changed YAML: HTTP save succeeds, core apply fails!
    now = DateTime.utc(2026, 12, 30, 14, 3, 0);
    backend.nextApplyError = const MihomoCoreException('apply_boom', 'core busy');
    final updRes = await pm.updateSubscription(subA.id);
    expect(updRes.success, isTrue);
    expect(updRes.message, contains('应用到运行中内核失败'));
    expect(pm.getProfileById(subA.id)!.lastUpdateSucceeded, isTrue);
    final st5 = session.backendState.profileApplyState;
    expect(st5.selectedProfileId, subA.id);
    expect(st5.appliedProfileId, subA.id);
    expect(st5.appliedRevision, 1); // Old revision stays active!
    expect(st5.status, ProfileApplyStatus.failed);
    expect(st5.resultsByProfile[subA.id]?.status, ProfileApplyStatus.failed);

    // Snapshot JSON round-trip check under contractVersion = 1.
    final snapJson = jsonDecode(jsonEncode(session.backendState.toJson())) as Map<String, dynamic>;
    expect(snapJson['contractVersion'], 1);
    expect(snapJson['profileApplyState']['status'], 'failed');

    // 6. Stop core clears appliedProfileId to null while keeping selectedProfileId.
    await session.stopCore(reprobeDirectAfterStop: false);
    final st6 = session.backendState.profileApplyState;
    expect(st6.selectedProfileId, subA.id);
    expect(st6.appliedProfileId, isNull);
    expect(st6.status, ProfileApplyStatus.idle);
    expect(st6.hasPendingMismatch, isFalse);
  });
}
