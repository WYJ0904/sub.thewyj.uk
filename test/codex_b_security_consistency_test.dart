import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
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

class _FakeBackend implements MihomoBackend {
  bool running = false;
  String? nextValidateError;
  Object? nextApplyError;

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => running;
  @override
  int? get corePid => running ? 6060 : null;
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
  Future<void> applyConfig({required String configYamlPath, Map<String, String> selectedMap = const {}}) async {
    if (nextApplyError != null) throw nextApplyError!;
  }
  @override
  Future<void> applyConfigExact({required String configYamlPath, Map<String, String> selectedMap = const {}}) =>
      applyConfig(configYamlPath: configYamlPath, selectedMap: selectedMap);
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
  Future<CoreProxiesSnapshot> listProxies() async =>
      const CoreProxiesSnapshot(groupNames: [], items: {});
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
  Future<int> testDelay({required String proxyName, String testUrl = '', Duration timeout = const Duration(seconds: 5)}) async => 30;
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

String _sampleYaml(String nodeName, int port) => '''
mixed-port: 7890
mode: rule
proxies:
  - name: "$nodeName"
    type: trojan
    server: 198.51.100.10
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
  late Directory tempDir;
  late _FakeBackend backend;
  late NodeExitStore nodeExitStore;
  late CoreSessionController session;
  late ProfileManager pm;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('meridian_codex_b_');
    backend = _FakeBackend();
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
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('1. Atomic script trust verification', () {
    test('rejects stale SHA-256, empty SHA-256, non-JS, and write failure', () async {
      const scriptA = 'function main(config) { return config; }';
      const scriptB = 'function main(config) { config.mode = "global"; return config; }';
      final ov = await pm.addOverride(
        name: 'Audit Script',
        type: ConfigOverrideType.jsScript,
        scope: ConfigOverrideScope.global,
        content: scriptA,
      );
      final shaA = sha256Hex(scriptA);

      // Empty expected hash fails closed.
      final emptyRes = await pm.setScriptTrustVerified(
        ov.id,
        trusted: true,
        expectedSha256: '',
      );
      expect(emptyRes.success, isFalse);
      expect(emptyRes.errorCode, 'missing_expected_sha256');
      expect(pm.overrides.single.trustedSha256, isEmpty);

      // Script replaced after audit opened -> stale hash rejected!
      await pm.updateOverride(ov.copyWith(content: scriptB));
      final staleRes = await pm.setScriptTrust(
        ov.id,
        trusted: true,
        expectedSha256: shaA,
      );
      expect(staleRes.success, isFalse);
      expect(staleRes.errorCode, 'sha256_mismatch');
      expect(staleRes.actualSha256, sha256Hex(scriptB));
      expect(staleRes.expectedSha256, shaA);
      expect(pm.overrides.single.trustedSha256, isEmpty);

      // Matching current hash succeeds atomically.
      final okRes = await pm.setScriptTrust(
        ov.id,
        trusted: true,
        expectedSha256: sha256Hex(scriptB),
      );
      expect(okRes.success, isTrue);
      expect(okRes.trusted, isTrue);
      expect(pm.overrides.single.trustedSha256, sha256Hex(scriptB));

      // Write failure on revoke keeps prior trust intact.
      pm.debugWriteFile = (target, content) async {
        throw const FileSystemException('simulated write failure');
      };
      final failRevoke = await pm.setScriptTrust(ov.id, trusted: false);
      expect(failRevoke.success, isFalse);
      expect(failRevoke.errorCode, 'persist_failed');
      expect(pm.overrides.single.trustedSha256, sha256Hex(scriptB));
      pm.debugWriteFile = null;

      // Non-JS override rejected.
      final yamlOv = await pm.addOverride(
        name: 'YAML',
        type: ConfigOverrideType.yamlMerge,
        scope: ConfigOverrideScope.global,
        content: 'log-level: debug\n',
      );
      final nonJsRes = await pm.setScriptTrust(yamlOv.id, trusted: true);
      expect(nonJsRes.success, isFalse);
      expect(nonJsRes.errorCode, 'not_js_script');
    });
  });

  group('2. Single-read integrity-verified backup restore', () {
    test('rejects tampered valid-YAML backup and restores intact backup', () async {
      final p = await pm.importFromText(name: 'P', text: _sampleYaml('Orig', 443));
      final bak = await pm.createBackup(profileId: p.id, reason: 'manual');
      expect(bak, isNotNull);

      // Update profile to v2.
      final saveV2 = await pm.saveProfileYaml(profileId: p.id, newYaml: _sampleYaml('V2', 8443));
      expect(saveV2.success, isTrue);

      // Tamper backup with VALID BUT DIFFERENT YAML.
      final bakFile = File(bak!.backupPath);
      final origBackupText = await bakFile.readAsString();
      await bakFile.writeAsString(_sampleYaml('Tampered', 9443));

      final badRestore = await pm.restoreBackupVerified(bak.id);
      expect(badRestore.success, isFalse);
      expect(badRestore.status, BackupRestoreStatus.hashMismatch);
      expect(badRestore.integrityVerified, isFalse);
      expect(await pm.readProfileYaml(p.id, bypassCache: true), contains('V2'));

      // Restore original backup bytes and verify single-read restore succeeds.
      await bakFile.writeAsString(origBackupText);
      final okRestore = await pm.restoreBackupVerified(bak.id);
      expect(okRestore.success, isTrue);
      expect(okRestore.status, BackupRestoreStatus.restored);
      expect(okRestore.integrityVerified, isTrue);
      expect(await pm.readProfileYaml(p.id, bypassCache: true), contains('Orig'));

      // Missing ID and missing file.
      final missingId = await pm.restoreBackupVerified('bak_does_not_exist');
      expect(missingId.status, BackupRestoreStatus.notFound);
      await bakFile.delete();
      final missingFile = await pm.restoreBackupVerified(bak.id);
      expect(missingFile.status, BackupRestoreStatus.fileMissing);
    });
  });

  group('3. Config and override version consistency', () {
    test('detects external disk edit and override mutation before save/apply', () async {
      backend.running = true;
      final p = await pm.importFromText(name: 'Ver', text: _sampleYaml('Base', 443));
      final compiled = await pm.compileProfile(p.id);
      expect(compiled.sourceSha256, isNotEmpty);
      expect(compiled.versionToken, isNotNull);

      // External modification directly on disk (bypassing manager!).
      final externalYaml = _sampleYaml('ExternalEdit', 1443);
      await File(p.cachedYamlPath).writeAsString(externalYaml);

      // Save with stale expectedSourceSha256 is rejected with retryable conflict.
      final saveConflict = await pm.saveProfileYamlDetailed(
        profileId: p.id,
        newYaml: _sampleYaml('Mine', 2443),
        expectedSourceSha256: compiled.sourceSha256,
      );
      expect(saveConflict.success, isFalse);
      expect(saveConflict.conflictDetected, isTrue);
      expect(saveConflict.retryable, isTrue);
      expect(saveConflict.errorCode, 'config_version_conflict');

      // Apply stale compiled result is blocked before touching core.
      final applyConflict = await pm.applyCompiledToCoreDetailed(compiled);
      expect(applyConflict.success, isFalse);
      expect(applyConflict.applyStatus, ApplyStageStatus.blockedByConflict);
      expect(applyConflict.conflictDetected, isTrue);
      expect(applyConflict.retryable, isTrue);

      // Recompile picks up external disk edit immediately.
      final recompiled = await pm.compileProfile(p.id);
      expect(recompiled.baseYaml, contains('ExternalEdit'));

      // Mutating overrides after compile also blocks apply.
      await pm.addOverride(
        name: 'Late Override',
        type: ConfigOverrideType.yamlMerge,
        scope: ConfigOverrideScope.global,
        content: 'log-level: warning\n',
        enabled: true,
      );
      final ovConflict = await pm.applyCompiledToCoreDetailed(recompiled);
      expect(ovConflict.success, isFalse);
      expect(ovConflict.applyStatus, ApplyStageStatus.blockedByConflict);
      expect(ovConflict.errorCode, 'config_version_conflict');
    });
  });

  group('4. Separated backup, validation, apply, and rollback states', () {
    test('covers first apply rejection, missing source backup, backup failure, core reject rollback & rollback failure', () async {
      backend.running = true;
      final p = await pm.importFromText(name: 'Stages', text: _sampleYaml('S1', 443));
      final compiled = await pm.compileProfile(p.id);
      final candidateFile = File('${pm.storageDir}${Platform.pathSeparator}active_compiled.yaml');

      // 4a. First apply rejected by core validation -> removes candidate, rollbackStatus = notAttempted.
      backend.nextValidateError = 'bad rule line 1';
      final firstFail = await pm.applyCompiledToCoreDetailed(compiled);
      expect(firstFail.success, isFalse);
      expect(firstFail.isFirstApply, isTrue);
      expect(firstFail.backupStatus, BackupStageStatus.succeeded);
      expect(firstFail.validationStatus, ValidationStageStatus.failed);
      expect(firstFail.applyStatus, ApplyStageStatus.blockedByValidation);
      expect(firstFail.rollbackStatus, ConfigRollbackStatus.notAttempted);
      expect(candidateFile.existsSync(), isFalse);

      // 4b. Missing source file with requireBackup=true -> blockedByBackup.
      final origYaml = await File(p.cachedYamlPath).readAsString();
      await File(p.cachedYamlPath).delete();
      backend.nextValidateError = null;
      final missingSrc = await pm.applyCompiledToCoreDetailed(
        compiled,
        enforceVersionCheck: false,
        requireBackup: true,
      );
      expect(missingSrc.success, isFalse);
      expect(missingSrc.backupStatus, BackupStageStatus.sourceMissing);
      expect(missingSrc.applyStatus, ApplyStageStatus.blockedByBackup);
      await File(p.cachedYamlPath).writeAsString(origYaml);

      // 4c. Backup write failure with requireBackup=true -> blockedByBackup.
      pm.debugWriteFile = (target, content) async {
        throw const FileSystemException('backup disk full');
      };
      final backupFail = await pm.applyCompiledToCoreDetailed(
        compiled,
        enforceVersionCheck: false,
        requireBackup: true,
      );
      expect(backupFail.success, isFalse);
      expect(backupFail.backupStatus, BackupStageStatus.failed);
      expect(backupFail.applyStatus, ApplyStageStatus.blockedByBackup);
      pm.debugWriteFile = null;

      // 4d. First apply succeeds cleanly.
      final firstOk = await pm.applyCompiledToCoreDetailed(
        compiled,
        enforceVersionCheck: false,
      );
      expect(firstOk.success, isTrue);
      expect(firstOk.isFirstApply, isTrue);
      expect(firstOk.backupStatus, BackupStageStatus.succeeded);
      expect(firstOk.validationStatus, ValidationStageStatus.passed);
      expect(firstOk.applyStatus, ApplyStageStatus.succeeded);
      expect(firstOk.rollbackStatus, ConfigRollbackStatus.notNeeded);
      final prevCandidateContent = await candidateFile.readAsString();

      // 4e. Subsequent core apply rejection restores previous candidate truthfully.
      backend.nextApplyError = StateError('core refused reload');
      final rejectRbOk = await pm.applyCompiledToCoreDetailed(
        compiled,
        enforceVersionCheck: false,
      );
      expect(rejectRbOk.success, isFalse);
      expect(rejectRbOk.isFirstApply, isFalse);
      expect(rejectRbOk.validationStatus, ValidationStageStatus.passed);
      expect(rejectRbOk.applyStatus, ApplyStageStatus.failed);
      expect(rejectRbOk.rollbackStatus, ConfigRollbackStatus.succeeded);
      expect(await candidateFile.readAsString(), prevCandidateContent);

      // 4f. Core apply rejection AND rollback write failure -> rollbackStatus = failed!
      var candidateWrites = 0;
      pm.debugWriteFile = (target, content) async {
        if (target.path.endsWith('active_compiled.yaml')) {
          candidateWrites++;
          // Let first candidate write pass, fail only the rollback write.
          if (candidateWrites >= 2) {
            throw const FileSystemException('rollback write failed');
          }
        }
        await target.parent.create(recursive: true);
        await target.writeAsString(content);
      };
      final rejectRbFail = await pm.applyCompiledToCoreDetailed(
        compiled,
        enforceVersionCheck: false,
      );
      expect(rejectRbFail.success, isFalse);
      expect(rejectRbFail.rollbackStatus, ConfigRollbackStatus.failed);
      expect(rejectRbFail.message, isNot(contains('已回滚至')));
      pm.debugWriteFile = null;
    });
  });
}
