import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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

class _FakeGeoBackend implements MihomoBackend, GeoUpdateEventSource {
  _FakeGeoBackend({required this.homeDir});

  final String homeDir;
  bool running = false;
  Object? nextGeoSettingsError;
  Object? nextGeoUpdateError;
  final geoUpdatesController = StreamController<CoreGeoUpdateEvent>.broadcast();

  @override
  Stream<CoreGeoUpdateEvent> get geoUpdates => geoUpdatesController.stream;

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => running;
  @override
  int? get corePid => running ? 4242 : null;
  @override
  String? get activeHomeDir => homeDir;
  @override
  String? get activeConfigPath => '';
  @override
  int get activeMixedPort => 17913;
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
  Future<CoreProxiesSnapshot> listProxies() async => const CoreProxiesSnapshot(
    groupNames: [],
    items: {},
  );
  @override
  Future<List<CoreRuleItem>> listRules() async => const [];
  @override
  Future<CoreMemoryStats> memoryStats() async => CoreMemoryStats.zero;
  @override
  Future<void> patchLiveConfig(Map<String, dynamic> patch) async {}
  @override
  Future<IpProbeOutcome> probeOutboundIp({String proxyName = '', Duration timeout = const Duration(seconds: 6)}) async =>
      const IpProbeOutcome(kind: IpProbeOutcomeKind.failed, errorDetail: 'stub');
  @override
  Future<void> resetConnections() async {}
  @override
  Future<bool> selectProxy({required String groupName, required String proxyName}) async => true;
  @override
  Future<void> setMode(MihomoMode mode) async {}
  @override
  Future<void> sideLoadProvider(String name, String data) async {}
  @override
  Future<void> start({required IsolatedCoreConfig config, MihomoMode initialMode = MihomoMode.rule, Map<String, String> selectedMap = const {}}) async {
    running = true;
  }
  @override
  Future<void> stop() async {
    running = false;
  }
  @override
  Future<int> testDelay({required String proxyName, String testUrl = '', Duration timeout = const Duration(seconds: 5)}) async => 50;
  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async => CoreTraffic.zero;
  @override
  Future<void> updateGeoData(String geoType) async {
    if (nextGeoUpdateError != null) throw nextGeoUpdateError!;
  }
  @override
  Future<void> updateGeoSettings({bool? autoUpdate, int? intervalHours, Map<String, String>? geoxUrls}) async {
    if (nextGeoSettingsError != null) throw nextGeoSettingsError!;
  }
  @override
  Future<void> updateProvider(String name) async {}
  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {}
  @override
  Future<String?> validateConfigFile(String path) async => null;
  @override
  Future<String?> validateYamlContent(String yaml) async => null;

  void dispose() {
    geoUpdatesController.close();
  }
}

void main() {
  late Directory tempDir;
  late _FakeGeoBackend backend;
  late NodeExitStore nodeExitStore;
  late CoreSessionController session;
  late ProfileManager pm;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('meridian_p33_');
    backend = _FakeGeoBackend(homeDir: tempDir.path);
    nodeExitStore = NodeExitStore(persistence: MemoryNodeExitPersistence());
    session = CoreSessionController(
      backend: backend,
      stateMachine: FlagGlobeStateMachine(),
      isolatedConfig: IsolatedCoreConfig(homeDir: tempDir.path),
      systemProxyManager: WindowsSystemProxyManager(
        adapter: _NoopWinInet(),
        journal: ProxyRecoveryJournal(fileOverride: File('${tempDir.path}/sp.json')),
      ),
      tunManager: WindowsTunManager(
        environment: _NoopTunEnv(),
        intentStore: PendingTunIntentStore(fileOverride: File('${tempDir.path}/pi.json')),
        journalFileOverride: File('${tempDir.path}/tj.json'),
      ),
      desktopBridge: _NoopBridge(),
      sessionStore: MemoryRuntimeSessionStore(),
      nodeExitStore: nodeExitStore,
    );
    pm = ProfileManager(
      storageDir: '${tempDir.path}/profiles',
      coreSession: session,
      enableAutoUpdateTimer: false,
    );
    await pm.initialize();
  });

  tearDown(() async {
    await pm.waitForIdle();
    await session.logStore.flushDisk();
    pm.dispose();
    session.dispose();
    nodeExitStore.dispose();
    backend.dispose();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('Distinguishes local save when core stopped vs core push failure vs applied', () async {
    // 1. Core stopped: locally saved, NOT active in core.
    final stoppedRes = await pm.updateGeoSettings(
      const GeoXSettings(autoUpdate: true, intervalHours: 12),
    );
    expect(stoppedRes.localSaved, isTrue);
    expect(stoppedRes.coreApplyStatus, GeoCoreApplyStatus.notRunning);
    expect(stoppedRes.coreApplied, isFalse);
    expect(stoppedRes.autoUpdateRequested, isTrue);
    expect(stoppedRes.autoUpdateActive, isFalse);
    expect(pm.geoUpdateState.autoUpdateActive, isFalse);

    // 2. Core running, push fails: locally saved, core failed, NOT active.
    backend.running = true;
    backend.nextGeoSettingsError = StateError('ipc rejected');
    final failedRes = await pm.updateGeoSettings(
      const GeoXSettings(autoUpdate: true, intervalHours: 6),
    );
    expect(failedRes.localSaved, isTrue);
    expect(failedRes.coreApplyStatus, GeoCoreApplyStatus.failed);
    expect(failedRes.autoUpdateActive, isFalse);
    expect(failedRes.errorCode, 'geo_settings_core_apply_failed');

    // 3. Core running, push succeeds: auto-update is actually active.
    backend.nextGeoSettingsError = null;
    final okRes = await pm.updateGeoSettings(
      const GeoXSettings(autoUpdate: true, intervalHours: 24),
    );
    expect(okRes.localSaved, isTrue);
    expect(okRes.coreApplyStatus, GeoCoreApplyStatus.applied);
    expect(okRes.autoUpdateActive, isTrue);
    expect(pm.geoUpdateState.autoUpdateActive, isTrue);
  });

  test('Links triggerGeoUpdate request with async core geoUpdate completion and inspectGeoResources', () async {
    backend.running = true;
    final req = await pm.triggerGeoUpdate('GEOIP');
    expect(req.success, isTrue);
    expect(pm.geoUpdateState.resourcesByType['GEOIP']?.phase, GeoUpdatePhase.requested);
    expect(pm.geoUpdateState.resourcesByType['GEOIP']?.requestId, isNotEmpty);

    // Simulate async core update lifecycle: updating -> succeeded.
    backend.geoUpdatesController.add(
      const CoreGeoUpdateEvent(geoType: 'GEOIP', updating: true, skipped: false),
    );
    await Future<void>.delayed(Duration.zero);
    expect(pm.geoUpdateState.resourcesByType['GEOIP']?.phase, GeoUpdatePhase.updating);

    final geoFile = File('${tempDir.path}${Platform.pathSeparator}GEOIP.dat');
    await geoFile.writeAsBytes([1, 2, 3, 4, 5]);
    backend.geoUpdatesController.add(
      const CoreGeoUpdateEvent(geoType: 'GEOIP', updating: false, skipped: false),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));

    final list = await pm.inspectGeoResources();
    final geoip = list.firstWhere((e) => e.geoType == 'GEOIP');
    expect(geoip.updatePhase, GeoUpdatePhase.succeeded);
    expect(geoip.requestId, pm.geoUpdateState.resourcesByType['GEOIP']?.requestId);
    expect(geoip.exists, isTrue);
    expect(geoip.lastCompletedAt, isNotNull);

    // Simulate failure for GEOSITE.
    backend.geoUpdatesController.add(
      const CoreGeoUpdateEvent(
        geoType: 'GEOSITE',
        updating: false,
        skipped: false,
        error: 'timeout downloading geosite',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(pm.geoUpdateState.resourcesByType['GEOSITE']?.phase, GeoUpdatePhase.failed);
  });

  test('First local import reports no prior backup and never leaks filesystem paths', () async {
    final srcDir = await Directory.systemTemp.createTemp('meridian_p33_src_');
    try {
      final srcFile = File('${srcDir.path}${Platform.pathSeparator}custom_geoip.dat');
      await srcFile.writeAsBytes([10, 20, 30, 40]);

      final firstRes = await pm.importLocalGeoFile(
        geoType: 'GEOIP',
        sourcePath: srcFile.path,
      );
      expect(firstRes.success, isTrue);
      expect(firstRes.message, contains('首次导入'));
      expect(firstRes.message, contains('未创建备份'));
      expect(firstRes.message, isNot(contains(srcFile.path)));
      expect(firstRes.message, isNot(contains(tempDir.path)));
      expect(pm.lastGeoImportResult?.hadExistingFile, isFalse);
      expect(pm.lastGeoImportResult?.backupCreated, isFalse);

      // Second import overwrites an existing file and actually creates a backup.
      await srcFile.writeAsBytes([50, 60, 70, 80, 90]);
      final secondRes = await pm.importLocalGeoFile(
        geoType: 'GEOIP',
        sourcePath: srcFile.path,
      );
      expect(secondRes.success, isTrue);
      expect(secondRes.message, contains('已备份原有文件'));
      expect(secondRes.message, isNot(contains(srcFile.path)));
      expect(secondRes.message, isNot(contains(tempDir.path)));
      expect(pm.lastGeoImportResult?.hadExistingFile, isTrue);
      expect(pm.lastGeoImportResult?.backupCreated, isTrue);
    } finally {
      if (srcDir.existsSync()) await srcDir.delete(recursive: true);
    }
  });
}
