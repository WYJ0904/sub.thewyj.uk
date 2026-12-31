import 'dart:async';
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

class _FakeRuleBackend implements MihomoBackend {
  bool _running = false;
  List<CoreRuleItem> rules = const [];
  List<CoreConnectionItem> connections = const [];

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
  int get activeMixedPort => 17916;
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
  Future<List<CoreConnectionItem>> listConnections() async =>
      List<CoreConnectionItem>.from(connections);
  @override
  Future<List<CoreProviderItem>> listProviders() async => const [];
  @override
  Future<CoreProxiesSnapshot> listProxies() async => CoreProxiesSnapshot.empty;
  @override
  Future<List<CoreRuleItem>> listRules() async => List<CoreRuleItem>.from(rules);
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
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  }) async => 50;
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

CoreConnectionItem _conn(String id, {int? ruleIndex, String rule = '', String payload = ''}) =>
    CoreConnectionItem(
      id: id,
      host: 'example.invalid:443',
      network: 'tcp',
      type: 'HTTPS',
      chains: const ['NodeA', 'PROXY'],
      rule: rule,
      rulePayload: payload,
      upload: 10,
      download: 20,
      ruleIndex: ruleIndex,
    );

void main() {
  test('CoreConnectionItem.fromJson parses nullable ruleIndex accurately', () {
    final withIdx = CoreConnectionItem.fromJson({
      'id': 'c1',
      'metadata': {'host': 'a.invalid', 'destinationPort': '443', 'network': 'tcp', 'type': 'HTTPS'},
      'chains': ['NodeA', 'PROXY'],
      'rule': 'DOMAIN-SUFFIX',
      'rulePayload': 'a.invalid',
      'upload': 100,
      'download': 200,
      'ruleIndex': 3,
    });
    expect(withIdx.ruleIndex, 3);

    final withoutIdx = CoreConnectionItem.fromJson({
      'id': 'c2',
      'metadata': {'host': 'b.invalid', 'destinationPort': '443', 'network': 'tcp', 'type': 'HTTPS'},
      'chains': ['NodeA', 'PROXY'],
      'rule': 'DOMAIN-SUFFIX',
      'rulePayload': 'b.invalid',
      'upload': 100,
      'download': 200,
    });
    expect(withoutIdx.ruleIndex, isNull);
  });

  test('P06-1 distinguishes unsampled null vs real zero, dedups conn IDs, isolates duplicates and revisions', () async {
    final tmp = await Directory.systemTemp.createTemp('meridian_p06_');
    addTearDown(() async {
      try {
        if (tmp.existsSync()) await tmp.delete(recursive: true);
      } catch (_) {}
    });

    var now = DateTime.utc(2026, 12, 31, 4, 0, 0);
    final backend = _FakeRuleBackend();
    backend.rules = const [
      CoreRuleItem(index: 0, type: 'DOMAIN-SUFFIX', payload: 'alpha.invalid', proxy: 'PROXY'),
      CoreRuleItem(index: 1, type: 'DOMAIN-SUFFIX', payload: 'beta.invalid', proxy: 'DIRECT'),
      CoreRuleItem(index: 2, type: 'DOMAIN-SUFFIX', payload: 'dup.invalid', proxy: 'PROXY'),
      CoreRuleItem(index: 3, type: 'DOMAIN-SUFFIX', payload: 'dup.invalid', proxy: 'PROXY'),
      CoreRuleItem(index: 4, type: 'MATCH', payload: '', proxy: 'PROXY'),
    ];

    final ctrl = CoreSessionController(
      backend: backend,
      stateMachine: FlagGlobeStateMachine(),
      isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
      sessionStore: MemoryRuntimeSessionStore(),
      nodeExitStore: NodeExitStore(persistence: MemoryNodeExitPersistence()),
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
    addTearDown(() async {
      await ctrl.logStore.flushDisk();
      ctrl.dispose();
    });

    // 1. Stopped -> unavailable.
    expect(ctrl.backendState.rulesState.statsAvailable, isFalse);
    expect(ctrl.backendState.rulesState.items, isEmpty);

    // 2. Running & rules loaded, BEFORE first telemetry sample -> null (unsampled).
    await backend.start(config: ctrl.isolatedConfig);
    await ctrl.refreshRules();
    final beforeSample = ctrl.backendState.rulesState;
    expect(beforeSample.statsAvailable, isFalse);
    expect(beforeSample.items.length, 5);
    expect(beforeSample.items.every((r) => r.hitCount == null && !r.hasHitData), isTrue);

    // Duplicate identical rules receive distinct ruleIds and ordinal 1 is shadowed.
    expect(beforeSample.items[2].ruleId, isNot(equals(beforeSample.items[3].ruleId)));
    expect(beforeSample.items[2].occurrenceOrdinal, 0);
    expect(beforeSample.items[2].isShadowedDuplicate, isFalse);
    expect(beforeSample.items[3].occurrenceOrdinal, 1);
    expect(beforeSample.items[3].isShadowedDuplicate, isTrue);

    // 3. First telemetry snapshot: rule 0 has 2 hits, rule 1 has genuine 0,
    //    conn-legacy (null ruleIndex) & shadowed duplicate index 3 go to unattributed.
    now = DateTime.utc(2026, 12, 31, 4, 1, 0);
    backend.connections = [
      _conn('conn-1', ruleIndex: 0),
      _conn('conn-2', ruleIndex: 0),
      _conn('conn-dup-shadowed', ruleIndex: 3, rule: 'DOMAIN-SUFFIX', payload: 'dup.invalid'),
      _conn('conn-legacy', ruleIndex: null, rule: 'DOMAIN-SUFFIX', payload: 'beta.invalid'),
    ];
    await ctrl.refreshTelemetry();

    final sampled = ctrl.backendState.rulesState;
    expect(sampled.statsAvailable, isTrue);
    expect(sampled.items[0].hitCount, 2);
    expect(sampled.items[0].hasHitData, isTrue);
    expect(sampled.items[1].hitCount, 0); // genuine zero hits, NOT null!
    expect(sampled.items[1].hasHitData, isTrue);
    expect(sampled.items[2].hitCount, 0);
    expect(sampled.items[3].hitCount, isNull); // shadowed duplicate -> unavailable!
    expect(sampled.items[3].hasHitData, isFalse);
    expect(sampled.uniqueConnectionCount, 2);
    expect(sampled.unattributedConnectionCount, 2);
    expect(sampled.statsPeriodStart, DateTime.utc(2026, 12, 31, 4, 0, 0));
    expect(sampled.statsPeriodEnd, now);

    // Verify JSON contract emits UTC 'Z' timestamps and exact fields.
    final json = ctrl.backendState.toJson()['rulesState'] as Map<String, dynamic>;
    expect(json['statsAvailable'], isTrue);
    expect(json['statsPeriodStart'], '2026-12-31T04:00:00.000Z');
    expect(json['statsPeriodEnd'], '2026-12-31T04:01:00.000Z');

    // Enriched CoreRuleItem getter matches.
    expect(ctrl.rules[0].hitCount, 2);
    expect(ctrl.rules[1].hitCount, 0);
    expect(ctrl.rules[3].hitCount, isNull);

    // 4. Re-polling identical connections does NOT double-count.
    now = DateTime.utc(2026, 12, 31, 4, 1, 5);
    await ctrl.refreshTelemetry();
    expect(ctrl.backendState.rulesState.items[0].hitCount, 2);
    expect(ctrl.backendState.rulesState.uniqueConnectionCount, 2);

    // 5. Display sorting copy never alters backend matching order or ruleIds.
    final rev1Ids = [for (final r in ctrl.backendState.rulesState.items) r.ruleId];
    final sortedForDisplay = List<BackendRuleSummary>.from(
      ctrl.backendState.rulesState.items,
    )..sort((a, b) => (b.hitCount ?? -1).compareTo(a.hitCount ?? -1));
    expect(sortedForDisplay.first.index, 0);
    expect([for (final r in ctrl.backendState.rulesState.items) r.ruleId], rev1Ids);

    // 6. Config apply / reload bumps revision, resets counts, prevents cross-revision bleed.
    final oldRev = ctrl.backendState.rulesState.configRevision;
    now = DateTime.utc(2026, 12, 31, 4, 2, 0);
    backend.connections = const [];
    backend.rules = const [
      CoreRuleItem(index: 0, type: 'DOMAIN-SUFFIX', payload: 'beta.invalid', proxy: 'DIRECT'),
      CoreRuleItem(index: 1, type: 'DOMAIN-SUFFIX', payload: 'alpha.invalid', proxy: 'PROXY'),
      CoreRuleItem(index: 2, type: 'MATCH', payload: '', proxy: 'PROXY'),
    ];
    final dummyYaml = File('${tmp.path}/cfg.yaml');
    await dummyYaml.writeAsString('mixed-port: 17916\n');
    await ctrl.loadConfigFile(dummyYaml.path);
    final afterReload = ctrl.backendState.rulesState;
    expect(afterReload.configRevision, greaterThan(oldRev));
    expect(afterReload.items.length, 3);
    expect(afterReload.items[0].ruleId, isNot(equals(rev1Ids[0])));
    expect(afterReload.items[0].hitCount, 0); // startCore/loadConfigFile sampled once with 0 active conns
    expect(afterReload.uniqueConnectionCount, 0);
    expect(afterReload.statsPeriodStart, now);

    // 7. Stopping core clears rules & marks stats unavailable.
    await ctrl.stopCore(reprobeDirectAfterStop: false);
    expect(ctrl.backendState.rulesState.statsAvailable, isFalse);
    expect(ctrl.backendState.rulesState.items, isEmpty);
  });
}
