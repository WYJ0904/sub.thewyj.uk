import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/network_dns_models.dart';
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

class _FakeDiagBackend implements MihomoBackend {
  bool running = true;
  Object? nextApplyError;
  String? nextValidateError;

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => running;
  @override
  int? get corePid => running ? 5151 : null;
  @override
  String? get activeHomeDir => '';
  @override
  String? get activeConfigPath => '';
  @override
  int get activeMixedPort => 17915;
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
  Future<void> applyConfigExact({required String configYamlPath, Map<String, String> selectedMap = const {}}) async {
    if (nextApplyError != null) throw nextApplyError!;
  }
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
  Future<void> updateGeoData(String geoType) async {}
  @override
  Future<void> updateGeoSettings({bool? autoUpdate, int? intervalHours, Map<String, String>? geoxUrls}) async {}
  @override
  Future<void> updateProvider(String name) async {}
  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {}
  @override
  Future<String?> validateConfigFile(String path) async => nextValidateError;
  @override
  Future<String?> validateYamlContent(String yaml) async => nextValidateError;
}

void main() {
  late Directory tempDir;
  late _FakeDiagBackend backend;
  late NodeExitStore nodeExitStore;
  late CoreSessionController session;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('meridian_p35_');
    backend = _FakeDiagBackend();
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
  });

  tearDown(() async {
    await session.logStore.flushDisk();
    session.dispose();
    nodeExitStore.dispose();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('Log-only invalid rule never claims auto-rollback', () {
    final findings = DiagnosticsEngine.diagnose([
      CoreLogEntry(
        at: DateTime.now(),
        level: 'error',
        message: 'invalid rule syntax at line 12',
      ),
    ]);
    final cfg = findings.singleWhere((f) => f.id == 'config_validation_error');
    expect(cfg.rollbackStatus, ConfigRollbackStatus.unknown);
    expect(cfg.suggestion, isNot(contains('已自动回滚')));
    expect(
      DiagnosticsEngine.formatReport(findings: findings, recentLogs: const []),
      isNot(contains('已自动回滚')),
    );
  });

  test('Validation-only rejection records notNeeded and not-yet-applied records notAttempted', () async {
    const prev = FullNetworkDnsConfig();
    const next = FullNetworkDnsConfig(
      network: AdvancedNetworkConfigModel(httpPort: 7891),
    );
    final yamlFile = '${tempDir.path}${Platform.pathSeparator}config.yaml';

    // Validation-only rejection before write.
    backend.nextValidateError = 'invalid rule: bad target';
    final rejected = await session.applyNetworkDnsConfig(
      previousConfig: prev,
      nextConfig: next,
      previousYaml: 'mixed-port: 7890\n',
      nextYaml: 'mixed-port: 7891\n',
      targetYamlPath: yamlFile,
    );
    expect(rejected.success, isFalse);
    expect(rejected.rolledBack, isFalse);
    expect(session.lastConfigRollbackStatus, ConfigRollbackStatus.notNeeded);

    final f1 = DiagnosticsEngine.diagnose(
      [CoreLogEntry(at: DateTime.now(), level: 'error', message: 'invalid rule')],
      configRollbackStatus: session.lastConfigRollbackStatus,
      configRollbackDetail: session.lastConfigRollbackDetail,
    ).single;
    expect(f1.rollbackStatus, ConfigRollbackStatus.notNeeded);
    expect(f1.suggestion, isNot(contains('已自动回滚')));
    expect(f1.suggestion, contains('未写入配置'));

    // Not yet applied (core stopped).
    backend.nextValidateError = null;
    backend.running = false;
    final savedOnly = await session.applyNetworkDnsConfig(
      previousConfig: prev,
      nextConfig: next,
      previousYaml: 'mixed-port: 7890\n',
      nextYaml: 'mixed-port: 7891\n',
      targetYamlPath: yamlFile,
    );
    expect(savedOnly.success, isTrue);
    expect(session.lastConfigRollbackStatus, ConfigRollbackStatus.notAttempted);
    final f2 = DiagnosticsEngine.diagnose(
      [CoreLogEntry(at: DateTime.now(), level: 'error', message: 'invalid rule')],
      configRollbackStatus: session.lastConfigRollbackStatus,
    ).single;
    expect(f2.rollbackStatus, ConfigRollbackStatus.notAttempted);
    expect(f2.suggestion, contains('未触发回滚'));
  });

  test('Distinguishes real rollback success vs rollback failure', () async {
    const prev = FullNetworkDnsConfig();
    const next = FullNetworkDnsConfig(
      network: AdvancedNetworkConfigModel(httpPort: 7891),
    );
    final yamlFile = '${tempDir.path}${Platform.pathSeparator}config.yaml';

    // Apply fails AND rollback fails!
    backend.running = true;
    backend.nextValidateError = null;
    backend.nextApplyError = StateError('apply rejected');
    var persistCalls = 0;
    final rbFail = await session.applyNetworkDnsConfig(
      previousConfig: prev,
      nextConfig: next,
      previousYaml: 'mixed-port: 7890\n',
      nextYaml: 'mixed-port: 7891\n',
      targetYamlPath: yamlFile,
      persistYaml: (yaml) async {
        persistCalls++;
        if (persistCalls == 2) throw const FileSystemException('rollback disk error');
      },
    );
    expect(rbFail.success, isFalse);
    expect(rbFail.rolledBack, isFalse);
    expect(session.lastConfigRollbackStatus, ConfigRollbackStatus.failed);
    final fFail = DiagnosticsEngine.diagnose(
      [CoreLogEntry(at: DateTime.now(), level: 'error', message: 'invalid rule')],
      configRollbackStatus: session.lastConfigRollbackStatus,
      configRollbackDetail: session.lastConfigRollbackDetail,
    ).single;
    expect(fFail.rollbackStatus, ConfigRollbackStatus.failed);
    expect(fFail.suggestion, contains('回滚失败'));
    expect(fFail.suggestion, isNot(contains('已自动回滚')));

    // Explicit succeeded state reports truthful rollback success.
    session.recordConfigRollbackOutcome(
      status: ConfigRollbackStatus.succeeded,
      detail: 'restored previous',
    );
    final fOk = DiagnosticsEngine.diagnose(
      [CoreLogEntry(at: DateTime.now(), level: 'error', message: 'invalid rule')],
      configRollbackStatus: session.lastConfigRollbackStatus,
      configRollbackDetail: session.lastConfigRollbackDetail,
    ).single;
    expect(fOk.rollbackStatus, ConfigRollbackStatus.succeeded);
    expect(fOk.suggestion, contains('已实际回滚至先前配置'));
  });
}
