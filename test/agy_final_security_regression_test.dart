import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/network_dns_models.dart';
import 'package:thewyj_ui_prototype/core/node_exit_store.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/windows_desktop_bridge.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';

class _NoopWinInet implements WinInetAdapter {
  @override
  bool get isSupported => false;
  @override
  bool applyManualProxy({
    required String host,
    required int port,
    required String bypassList,
  }) => false;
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

class _ControlledBackend implements MihomoBackend {
  _ControlledBackend({
    this.running = true,
    this.applyError,
    this.applyFailCount = 0,
  });

  bool running;
  Object? applyError;
  int applyFailCount;
  int applyCalls = 0;

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => running;
  @override
  int? get corePid => running ? 5252 : null;
  @override
  String? get activeHomeDir => '';
  @override
  String? get activeConfigPath => '';
  @override
  int get activeMixedPort => 17920;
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
  }) => applyConfigExact(configYamlPath: configYamlPath, selectedMap: selectedMap);
  @override
  Future<void> applyConfigExact({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {
    applyCalls++;
    if (applyError != null && applyCalls <= applyFailCount) {
      throw applyError!;
    }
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
    groupNames: ['PROXY'],
    items: {
      'PROXY': CoreProxyItem(name: 'PROXY', type: 'Selector', now: 'DIRECT', all: ['DIRECT']),
    },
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
    running = true;
  }
  @override
  Future<void> stop() async {
    running = false;
  }
  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = '',
    Duration timeout = const Duration(seconds: 5),
  }) async => 42;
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

CoreSessionController _makeSession(Directory tmp, _ControlledBackend backend) {
  final store = NodeExitStore(persistence: MemoryNodeExitPersistence());
  return CoreSessionController(
    backend: backend,
    stateMachine: FlagGlobeStateMachine(),
    isolatedConfig: IsolatedCoreConfig(homeDir: tmp.path),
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
    sessionStore: MemoryRuntimeSessionStore(),
    nodeExitStore: store,
  );
}

const _baseYaml = '''
mixed-port: 17920
mode: rule
proxies:
  - name: Node-A
    type: socks5
    server: 198.51.100.10
    port: 1080
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - Node-A
rules:
  - MATCH,PROXY
''';

void main() {
  group('AGY Final Security & Rollback Timing Regressions', () {
    test('applyNetworkDnsConfig: first persistYaml failure never invokes rollback callback and reports notNeeded (uncommitted)', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_agy_uncommitted_');
      addTearDown(() => tmp.delete(recursive: true));
      final session = _makeSession(tmp, _ControlledBackend(running: true));
      addTearDown(() async {
        await session.logStore.flushDisk();
        session.dispose();
      });

      // Seed a prior failed rollback state to ensure it gets cleared accurately.
      session.recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.failed,
        detail: 'stale',
      );

      final calls = <String>[];
      const prevCfg = FullNetworkDnsConfig();
      const nextCfg = FullNetworkDnsConfig(
        network: AdvancedNetworkConfigModel(httpPort: 7891),
      );

      final res = await session.applyNetworkDnsConfig(
        previousConfig: prevCfg,
        nextConfig: nextCfg,
        previousYaml: _baseYaml,
        nextYaml: '$_baseYaml\nport: 7891\n',
        targetYamlPath: '${tmp.path}${Platform.pathSeparator}config.yaml',
        persistYaml: (yaml) async {
          calls.add(yaml);
          throw StateError(r'disk full at C:\Users\secretUser\config.yaml token=supersecret123');
        },
      );

      expect(res.success, isFalse);
      expect(res.rolledBack, isFalse);
      expect(calls.length, 1, reason: 'Rollback callback must NOT run when first write never committed.');
      expect(session.lastConfigRollbackStatus, ConfigRollbackStatus.notNeeded);
      expect(res.message, contains('未提交'));
      expect(res.message, isNot(contains('回滚失败')));
      expect(res.message, isNot(contains('secretUser')));
      expect(res.message, isNot(contains('supersecret123')));
    });

    test('applyNetworkDnsConfig: direct write failure before commit reports notNeeded (uncommitted)', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_agy_dirfail_');
      addTearDown(() => tmp.delete(recursive: true));
      final backend = _ControlledBackend(running: true);
      final session = _makeSession(tmp, backend);
      addTearDown(() async {
        await session.logStore.flushDisk();
        session.dispose();
      });

      // Target path is an existing directory, so writeAsString fails pre-commit.
      final dirTarget = Directory('${tmp.path}${Platform.pathSeparator}blocked_config');
      await dirTarget.create();

      const prevCfg = FullNetworkDnsConfig();
      const nextCfg = FullNetworkDnsConfig(
        network: AdvancedNetworkConfigModel(httpPort: 7891),
      );
      final res = await session.applyNetworkDnsConfig(
        previousConfig: prevCfg,
        nextConfig: nextCfg,
        previousYaml: _baseYaml,
        nextYaml: '$_baseYaml\nport: 7891\n',
        targetYamlPath: dirTarget.path,
      );

      expect(res.success, isFalse);
      expect(res.rolledBack, isFalse);
      expect(backend.applyCalls, 0);
      expect(session.lastConfigRollbackStatus, ConfigRollbackStatus.notNeeded);
      expect(res.message, contains('未提交'));
    });

    test('applyNetworkDnsConfig: committed write followed by core reject triggers rollback and reports succeeded', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_agy_rb_ok_');
      addTearDown(() => tmp.delete(recursive: true));
      final backend = _ControlledBackend(
        running: true,
        applyError: StateError('core rejected config'),
        applyFailCount: 1,
      );
      final session = _makeSession(tmp, backend);
      addTearDown(() async {
        await session.logStore.flushDisk();
        session.dispose();
      });

      final calls = <String>[];
      const prevCfg = FullNetworkDnsConfig();
      const nextCfg = FullNetworkDnsConfig(
        network: AdvancedNetworkConfigModel(httpPort: 7891),
      );

      final res = await session.applyNetworkDnsConfig(
        previousConfig: prevCfg,
        nextConfig: nextCfg,
        previousYaml: _baseYaml,
        nextYaml: '$_baseYaml\nport: 7891\n',
        targetYamlPath: '${tmp.path}${Platform.pathSeparator}config.yaml',
        persistYaml: (yaml) async {
          calls.add(yaml);
        },
      );

      expect(res.success, isFalse);
      expect(res.rolledBack, isTrue);
      expect(calls.length, 2);
      expect(calls.last, _baseYaml);
      expect(session.lastConfigRollbackStatus, ConfigRollbackStatus.succeeded);
      expect(res.message, contains('已自动回滚'));
    });

    test('applyNetworkDnsConfig: committed write followed by core reject AND rollback failure reports failed', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_agy_rb_fail_');
      addTearDown(() => tmp.delete(recursive: true));
      final backend = _ControlledBackend(
        running: true,
        applyError: StateError('core rejected config'),
        applyFailCount: 1,
      );
      final session = _makeSession(tmp, backend);
      addTearDown(() async {
        await session.logStore.flushDisk();
        session.dispose();
      });

      var writeCount = 0;
      const prevCfg = FullNetworkDnsConfig();
      const nextCfg = FullNetworkDnsConfig(
        network: AdvancedNetworkConfigModel(httpPort: 7891),
      );

      final res = await session.applyNetworkDnsConfig(
        previousConfig: prevCfg,
        nextConfig: nextCfg,
        previousYaml: _baseYaml,
        nextYaml: '$_baseYaml\nport: 7891\n',
        targetYamlPath: '${tmp.path}${Platform.pathSeparator}config.yaml',
        persistYaml: (yaml) async {
          writeCount++;
          if (writeCount == 2) {
            throw StateError(r'rollback write failed at C:\Users\victim\file');
          }
        },
      );

      expect(res.success, isFalse);
      expect(res.rolledBack, isFalse);
      expect(writeCount, 2);
      expect(session.lastConfigRollbackStatus, ConfigRollbackStatus.failed);
      expect(res.message, contains('自动回滚失败'));
      expect(res.message, isNot(contains('victim')));
    });

    test('ProfileManager abnormal matrix: stale cache, external modification, corrupted/missing backup, script swap, and missing source', () async {
      final tmp = await Directory.systemTemp.createTemp('meridian_agy_matrix_');
      addTearDown(() => tmp.delete(recursive: true));
      final backend = _ControlledBackend(running: true);
      final session = _makeSession(tmp, backend);
      final pm = ProfileManager(
        storageDir: tmp.path,
        enableAutoUpdateTimer: false,
      );
      pm.coreSession = session;
      addTearDown(() async {
        await pm.waitForIdle();
        await session.logStore.flushDisk();
        pm.dispose();
        session.dispose();
      });
      await pm.initialize();

      final profile = await pm.importFromText(text: _baseYaml, name: 'Sub-Matrix');
      final token = await pm.captureConfigVersion(profile.id);

      // 1. External modification invalidates cache even without bypassCache.
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final mutated = _baseYaml.replaceAll('Node-A', 'Node-External');
      await File(profile.cachedYamlPath).writeAsString(mutated, flush: true);
      final readBack = await pm.readProfileYaml(profile.id);
      expect(readBack, contains('Node-External'));

      // 2. Saving with stale token is blocked with config_version_conflict.
      final conflict = await pm.saveProfileYamlDetailed(
        profileId: profile.id,
        newYaml: _baseYaml.replaceAll('Node-A', 'Node-StaleSave'),
        expectedSourceRevision: token.profileRevision,
        expectedSourceSha256: token.sourceSha256,
        expectedOverrideSetSha256: token.overrideSetSha256,
        requireBackup: true,
      );
      expect(conflict.success, isFalse);
      expect(conflict.conflictDetected, isTrue);
      expect(conflict.retryable, isTrue);
      expect(conflict.applyStatus, ApplyStageStatus.blockedByConflict);
      expect(session.lastConfigRollbackStatus, ConfigRollbackStatus.notNeeded);

      // 3. Corrupted backup & missing backup rejected on single read.
      final backup = await pm.createBackupDetailed(
        profileId: profile.id,
        reason: 'manual',
      );
      expect(backup.succeeded, isTrue);
      final bFile = File(backup.entry!.backupPath);
      await bFile.writeAsString('corrupted-yaml-content', flush: true);
      final corruptRes = await pm.restoreBackupVerified(backup.entry!.id);
      expect(corruptRes.success, isFalse);
      expect(corruptRes.status, BackupRestoreStatus.hashMismatch);

      await bFile.delete();
      final missingRes = await pm.restoreBackupVerified(backup.entry!.id);
      expect(missingRes.success, isFalse);
      expect(missingRes.status, BackupRestoreStatus.fileMissing);

      // 4. Script replaced after audit cannot be trusted with stale SHA-256.
      final ov = await pm.addOverride(
        name: 'Audit-Script',
        type: ConfigOverrideType.jsScript,
        scope: ConfigOverrideScope.global,
        content: 'function main(c) { return c; }',
      );
      final auditedHash = sha256Hex(ov.content);
      await pm.updateOverride(
        ov.copyWith(content: 'function main(c) { c.mode = "global"; return c; }'),
      );
      final trustRes = await pm.setScriptTrustVerified(
        ov.id,
        trusted: true,
        expectedSha256: auditedHash,
      );
      expect(trustRes.success, isFalse);
      expect(trustRes.trusted, isFalse);
      expect(trustRes.errorCode, 'sha256_mismatch');

      // 5. Missing source file blocks requireBackup save.
      await File(profile.cachedYamlPath).delete();
      final noSrcRes = await pm.saveProfileYamlDetailed(
        profileId: profile.id,
        newYaml: _baseYaml,
        requireBackup: true,
      );
      expect(noSrcRes.success, isFalse);
      expect(noSrcRes.applyStatus, ApplyStageStatus.blockedByBackup);
      expect(noSrcRes.backupStatus, BackupStageStatus.sourceMissing);
      expect(noSrcRes.rollbackStatus, ConfigRollbackStatus.notNeeded);
      expect(session.lastConfigRollbackStatus, ConfigRollbackStatus.notNeeded);
    });
  });
}
