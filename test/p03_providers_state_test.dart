import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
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

class _FakeProviderBackend implements MihomoBackend {
  bool _running = false;
  List<CoreProviderItem> providers = const [];
  Map<String, CoreProxyItem> proxies = const {};
  Object? listProvidersError;
  int listProvidersCalls = 0;
  List<String> updatedProviderNames = [];
  Future<int> Function(String proxyName)? onDelay;

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => _running;
  @override
  int? get corePid => _running ? 5555 : null;
  @override
  String? get activeHomeDir => '';
  @override
  String? get activeConfigPath => '';
  @override
  int get activeMixedPort => 17911;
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
  Future<CoreProviderItem?> getProvider(String name) async =>
      providers.where((p) => p.name == name).firstOrNull;
  @override
  Future<Map<String, dynamic>?> getProxyDefinition(String name) async => null;
  @override
  Future<List<CoreConnectionItem>> listConnections() async => const [];

  @override
  Future<List<CoreProviderItem>> listProviders() async {
    listProvidersCalls++;
    final err = listProvidersError;
    if (err != null) throw err;
    return List<CoreProviderItem>.from(providers);
  }

  @override
  Future<CoreProxiesSnapshot> listProxies() async => CoreProxiesSnapshot(
    groupNames: proxies.values.where((p) => p.isGroup).map((p) => p.name).toList(),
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
  }) async => const IpProbeOutcome(kind: IpProbeOutcomeKind.failed, errorDetail: 'n/a');
  @override
  Future<void> resetConnections() async {}
  @override
  Future<bool> selectProxy({required String groupName, required String proxyName}) async => true;
  @override
  Future<void> setMode(MihomoMode mode) async {}
  @override
  Future<void> sideLoadProvider(String name, String data) async {}

  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (onDelay != null) return onDelay!(proxyName);
    return 50;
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
  Future<void> updateProvider(String name) async {
    updatedProviderNames.add(name);
  }

  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {}
  @override
  Future<String?> validateConfigFile(String path) async => null;
  @override
  Future<String?> validateYamlContent(String yaml) async => null;
}

CoreSessionController _makeCtrl(
  Directory tmp,
  _FakeProviderBackend backend, {
  DateTime Function()? clock,
}) {
  return CoreSessionController(
    backend: backend,
    stateMachine: FlagGlobeStateMachine(),
    isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
    sessionStore: MemoryRuntimeSessionStore(),
    nodeExitStore: NodeExitStore(persistence: MemoryNodeExitPersistence()),
    clock: clock,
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
}

void main() {
  group('P03-1 provider load stage, failure retention, and redaction', () {
    test('distinguishes idle, failed first load, empty, loaded, and preserves last list on refresh failure', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_p03_1_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      var now = DateTime.utc(2026, 12, 30, 12, 0, 0);
      final backend = _FakeProviderBackend();
      final ctrl = _makeCtrl(tmp, backend, clock: () => now);
      addTearDown(() async {
        await ctrl.logStore.flushDisk();
        ctrl.dispose();
      });

      // Idle before start.
      expect(ctrl.backendState.contractVersion, 1);
      expect(ctrl.backendState.providersState.loadStage, ProviderLoadStage.idle);
      expect(ctrl.backendState.providersState.lastRefreshSucceeded, isNull);
      expect(ctrl.backendState.providersState.lastLoadedAt, isNull);

      // Initial load failure with sensitive URL/token & local path -> sanitized!
      backend.listProvidersError = StateError(
        r'fetch https://sub.example.test/api/v1/client/subscribe?token=SUPERSECRET '
        r'failed at C:\Users\alice\secret.yaml',
      );
      await ctrl.startCore();
      final failedFirst = ctrl.backendState.providersState;
      expect(failedFirst.loadStage, ProviderLoadStage.failed);
      expect(failedFirst.lastRefreshSucceeded, isFalse);
      expect(failedFirst.lastLoadedAt, isNull);
      expect(failedFirst.items, isEmpty);
      expect(failedFirst.lastError, isNotEmpty);
      expect(failedFirst.lastError, isNot(contains('SUPERSECRET')));
      expect(failedFirst.lastError, isNot(contains(r'\Users\alice')));

      // Retry succeeds with 0 providers -> empty (NOT failed).
      backend.listProvidersError = null;
      backend.providers = const [];
      await ctrl.refreshProviders();
      final emptyState = ctrl.backendState.providersState;
      expect(emptyState.loadStage, ProviderLoadStage.empty);
      expect(emptyState.lastRefreshSucceeded, isTrue);
      expect(emptyState.lastError, isEmpty);
      expect(emptyState.lastLoadedAt, now);
      expect(emptyState.toJson()['lastLoadedAt'], '2026-12-30T12:00:00.000Z');

      // Load real items -> loaded.
      now = DateTime.utc(2026, 12, 30, 12, 1, 0);
      backend.providers = const [
        CoreProviderItem(
          name: 'prov-alpha',
          type: 'Proxy',
          vehicleType: 'HTTP',
          count: 3,
          path: '/tmp/a.yaml',
        ),
      ];
      await ctrl.refreshProviders();
      final loadedState = ctrl.backendState.providersState;
      expect(loadedState.loadStage, ProviderLoadStage.loaded);
      expect(loadedState.lastRefreshSucceeded, isTrue);
      expect(loadedState.items.length, 1);
      expect(loadedState.items.single.providerId, 'proxy:prov-alpha');
      expect(backend.updatedProviderNames, isEmpty); // refresh NEVER downloads!

      // Subsequent refresh fails -> preserves last successful list & lastLoadedAt!
      now = DateTime.utc(2026, 12, 30, 12, 2, 0);
      backend.listProvidersError = const MihomoCoreException('ipc_timeout', 'timeout');
      await ctrl.refreshProviders();
      final failedLater = ctrl.backendState.providersState;
      expect(failedLater.loadStage, ProviderLoadStage.failed);
      expect(failedLater.lastRefreshSucceeded, isFalse);
      expect(failedLater.items.length, 1);
      expect(failedLater.items.single.providerId, 'proxy:prov-alpha');
      expect(failedLater.lastLoadedAt, DateTime.utc(2026, 12, 30, 12, 1, 0));
      expect(failedLater.lastError, isNotEmpty);

      // Snapshot JSON includes providersState cleanly.
      final snapJson = jsonDecode(jsonEncode(ctrl.backendState.toJson())) as Map<String, dynamic>;
      expect(snapJson['providersState']['loadStage'], 'failed');
    });
  });

  group('P03-2 cross-type name collisions and isolated health checks', () {
    test('detects same-name proxy & rule providers and blocks ambiguous core updates', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_p03_2_col_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final backend = _FakeProviderBackend()
        ..providers = const [
          CoreProviderItem(
            name: 'shared-src',
            type: 'Proxy',
            vehicleType: 'HTTP',
            count: 2,
            path: '/p.yaml',
          ),
          CoreProviderItem(
            name: 'shared-src',
            type: 'Rule',
            vehicleType: 'HTTP',
            count: 100,
            path: '/r.yaml',
          ),
        ];
      final ctrl = _makeCtrl(tmp, backend);
      addTearDown(() async {
        await ctrl.logStore.flushDisk();
        ctrl.dispose();
      });
      await ctrl.startCore();

      final ps = ctrl.backendState.providersState;
      expect(ps.items.length, 2);
      expect(ps.collidingNames, ['shared-src']);
      expect(ps.coreNote, isNotEmpty);

      final proxyItem = ps.items.firstWhere((i) => i.providerId == 'proxy:shared-src');
      final ruleItem = ps.items.firstWhere((i) => i.providerId == 'rule:shared-src');
      expect(proxyItem.hasNameCollision, isTrue);
      expect(proxyItem.isShadowedByCoreNameCollision, isTrue);
      expect(ruleItem.hasNameCollision, isTrue);
      expect(ruleItem.isShadowedByCoreNameCollision, isFalse);

      // Shadowed proxy-provider update MUST be refused rather than updating rule-provider!
      expect(await ctrl.updateProviderById('proxy:shared-src'), isFalse);
      expect(backend.updatedProviderNames, isEmpty);
      expect(ctrl.providerErrorsById['proxy:shared-src'], isNotEmpty);

      // Ambiguous updateProvider(name) MUST also refuse on collision.
      expect(await ctrl.updateProvider('shared-src'), isFalse);
      expect(backend.updatedProviderNames, isEmpty);

      // Unshadowed rule-provider update by explicit ID still works.
      expect(await ctrl.updateProviderById('rule:shared-src'), isTrue);
      expect(backend.updatedProviderNames, ['shared-src']);

      // Health check on shadowed proxy-provider & rule-provider both fail explicitly.
      final proxyHc = await ctrl.runProviderHealthCheck('proxy:shared-src');
      expect(proxyHc.status, ProviderHealthCheckStatus.failed);
      final ruleHc = await ctrl.runProviderHealthCheck('rule:shared-src');
      expect(ruleHc.status, ProviderHealthCheckStatus.failed);
    });

    test('empty members, cancel + immediate retry, and concurrent providers stay isolated by taskId', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_p03_2_hc_');
      addTearDown(() async {
        try {
          if (tmp.existsSync()) await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final backend = _FakeProviderBackend()
        ..providers = const [
          CoreProviderItem(
            name: 'prov-a',
            type: 'Proxy',
            vehicleType: 'HTTP',
            count: 2,
            path: '/a.yaml',
          ),
          CoreProviderItem(
            name: 'prov-b',
            type: 'Proxy',
            vehicleType: 'HTTP',
            count: 1,
            path: '/b.yaml',
          ),
          CoreProviderItem(
            name: 'prov-empty',
            type: 'Proxy',
            vehicleType: 'File',
            count: 0,
            path: '/e.yaml',
          ),
        ]
        ..proxies = const {
          'A1': CoreProxyItem(name: 'A1', type: 'Trojan', providerName: 'prov-a'),
          'A2': CoreProxyItem(name: 'A2', type: 'Trojan', providerName: 'prov-a'),
          'B1': CoreProxyItem(name: 'B1', type: 'VLESS', providerName: 'prov-b'),
        };
      final ctrl = _makeCtrl(tmp, backend);
      addTearDown(() async {
        await ctrl.logStore.flushDisk();
        ctrl.dispose();
      });
      await ctrl.startCore();

      // Empty provider returns explicit empty status.
      final emptyRes = await ctrl.runProviderHealthCheck('proxy:prov-empty');
      expect(emptyRes.status, ProviderHealthCheckStatus.empty);
      expect(emptyRes.totalCount, 0);
      expect(emptyRes.availableCount, 0);

      // Start health check #1 on prov-a (hangs on A1/A2), cancel, and immediately retry (#2).
      final slowA1 = Completer<int>();
      final slowA2 = Completer<int>();
      var runNumber = 1;
      backend.onDelay = (node) {
        if (node == 'B1') return Future.value(65);
        if (runNumber == 1) {
          return node == 'A1' ? slowA1.future : slowA2.future;
        }
        return Future.value(node == 'A1' ? 35 : -1); // 1 available, 1 timeout
      };

      final firstRunFuture = ctrl.runProviderHealthCheck('proxy:prov-a', concurrency: 2);
      final runningTask1 = ctrl.latestProviderHealthCheck('proxy:prov-a')!;
      expect(runningTask1.status, ProviderHealthCheckStatus.running);

      ctrl.cancelProviderHealthCheck('proxy:prov-a');
      expect(
        ctrl.latestProviderHealthCheck('proxy:prov-a')!.status,
        ProviderHealthCheckStatus.cancelled,
      );

      // Immediately start retry (#2) on prov-a AND concurrent health check on prov-b!
      runNumber = 2;
      final results = await Future.wait([
        ctrl.runProviderHealthCheck('proxy:prov-a', concurrency: 2),
        ctrl.runProviderHealthCheck('proxy:prov-b', concurrency: 1),
      ]);
      final resA2 = results[0];
      final resB = results[1];

      expect(resA2.taskId, isNot(runningTask1.taskId));
      expect(resA2.providerId, 'proxy:prov-a');
      expect(resA2.status, ProviderHealthCheckStatus.completed);
      expect(resA2.availableCount, 1);
      expect(resA2.failedCount, 1);
      expect(resA2.totalCount, 2);
      expect(resA2.toJson()['updatedAt'].toString(), endsWith('Z'));

      expect(resB.providerId, 'proxy:prov-b');
      expect(resB.taskId, isNot(resA2.taskId));
      expect(resB.status, ProviderHealthCheckStatus.completed);
      expect(resB.availableCount, 1);
      expect(resB.totalCount, 1);

      // Late completion of cancelled task #1 MUST NOT overwrite task #2!
      slowA1.complete(-2);
      slowA2.complete(999);
      await firstRunFuture;

      final finalA = ctrl.latestProviderHealthCheck('proxy:prov-a')!;
      expect(finalA.taskId, resA2.taskId);
      expect(finalA.status, ProviderHealthCheckStatus.completed);
      expect(finalA.availableCount, 1);
      expect(ctrl.delayResults['A1']?.delayMs, 35);
      expect(ctrl.latestProviderHealthCheck('proxy:prov-b')!.taskId, resB.taskId);

      // Also visible inside backendState.providersState.items.
      final summaryA = ctrl.backendState.providersState.items
          .firstWhere((i) => i.providerId == 'proxy:prov-a');
      expect(summaryA.healthCheck?.taskId, resA2.taskId);
      expect(summaryA.healthCheck?.availableCount, 1);
      expect(summaryA.healthCheck?.totalCount, 2);
    });
  });
}
