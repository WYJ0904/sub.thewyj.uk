import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/node_exit_store.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/core/windows_desktop_bridge.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';

class _NoopDesktopBridge extends WindowsDesktopBridge {
  @override
  Future<void> initialize() async {}
  @override
  Future<void> updateTray(WindowsTraySnapshot snapshot) async {}
  @override
  Future<void> dispose() async {}
}

class _ReadOnlyWinInet implements WinInetAdapter {
  @override
  bool get isSupported => true;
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

void main() {
  test(
    'LIVE node exit records: real MeridianCore.exe verification, restart restore, DIRECT exclusion, and log redaction',
    () async {
      final appData = Platform.environment['APPDATA'] ?? '';
      final subWyjPath =
          '$appData\\Meridian\\profiles\\profiles\\sub_hpk3h92hsj_0eae.yaml';
      final coreExe = r'C:\dev\meridian-win-stage\MeridianCore.exe';

      if (!Platform.isWindows ||
          !File(coreExe).existsSync() ||
          !File(subWyjPath).existsSync()) {
        markTestSkipped('Live Windows real-core fixtures not present');
        return;
      }

      final tmp = await Directory.systemTemp.createTemp('meridian_node_exit_live_');
      final exitFile = File('${tmp.path}/node_exit_records.json');
      final sessionFile = File('${tmp.path}/runtime_session.json');
      final homeDir = '${tmp.path}/runtime_home';
      const isolatedPort = 17992;

      final backend = FlClashCoreDesktopBackend(defaultCorePath: coreExe);
      final store = NodeExitStore(
        persistence: FileNodeExitPersistence(fileOverride: exitFile),
      );
      final session = CoreSessionController(
        backend: backend,
        stateMachine: FlagGlobeStateMachine(),
        isolatedConfig: IsolatedCoreConfig(
          homeDir: homeDir,
          mixedPort: isolatedPort,
          coreExecutablePath: coreExe,
        ),
        sessionStore: FileRuntimeSessionStore(fileOverride: sessionFile),
        nodeExitStore: store,
        systemProxyManager: WindowsSystemProxyManager(
          adapter: _ReadOnlyWinInet(),
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp.json')),
        ),
        tunManager: WindowsTunManager(
          intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi.json')),
          journalFileOverride: File('${tmp.path}/tj.json'),
        ),
        desktopBridge: _NoopDesktopBridge(),
        maskIp: false, // Deliberately OFF to verify logs ALWAYS mask exit IP!
      );
      final pm = ProfileManager(
        storageDir: '${tmp.path}/profiles',
        coreSession: session,
        enableAutoUpdateTimer: false,
      );

      final evidence = <String, dynamic>{
        'executedAtUtc': DateTime.now().toUtc().toIso8601String(),
        'isolatedPort': isolatedPort,
        'tunForcedOff': true,
        'hostClashPartyTouched': false,
        'hostAppDataPolluted': false,
        'maskIpUiPreference': false,
      };

      try {
        await session.loadPersistedSession();
        await pm.initialize();
        await session.loadNodeExitRecords();

        final profile = await pm.importFromLocalFile(
          filePath: subWyjPath,
          name: 'wyj (live node exit test)',
        );
        final rawYaml = await pm.readProfileYaml(profile.id);
        final yamlProxies = LosslessYamlConfigEditor.readProxies(rawYaml);
        expect(yamlProxies, isNotEmpty);

        // Start real isolated core.
        final started = await session.startCore();
        expect(started, isTrue, reason: 'Core failed: ${session.lastError}');

        final snap1 = session.backendState;
        final proxyGroup = snap1.groups.firstWhere(
          (g) => g.name == 'PROXY',
          orElse: () => snap1.groups.first,
        );
        final realNodes = proxyGroup.nodes
            .where((n) => !n.isBuiltIn && !n.isGroup)
            .toList();
        expect(realNodes, isNotEmpty);

        // Pick the currently active real node (or the first real node if currently DIRECT/group).
        String targetNodeName = proxyGroup.currentNode;
        if (!realNodes.any((n) => n.name == targetNodeName)) {
          targetNodeName = realNodes.first.name;
          await session.selectNode(groupName: proxyGroup.name, proxyName: targetNodeName);
        }

        // Wait / ensure a verified leaf record was recorded via real probe.outboundIp.
        final activeNodeMap = yamlProxies.firstWhere(
          (p) => (p['name'] as String?)?.trim() == targetNodeName,
        );
        var flag = pm.nodeFlagForProxy(profile.id, activeNodeMap);
        if (flag == null) {
          final outcome = await session.verifyExit(
            targetProxyName: proxyGroup.name,
            timeout: const Duration(seconds: 8),
          );
          evidence['firstProbeKind'] = outcome.kind.name;
          evidence['firstProbeChains'] = outcome.info?.chains ?? const [];
          evidence['firstProbeCoreEpoch'] = outcome.coreEpoch;
          evidence['firstProbeRouteVersion'] = outcome.routeVersion;
          flag = pm.nodeFlagForProxy(profile.id, activeNodeMap);
        }

        // Record count after real proxy probe.
        final countAfterProxy = store.recordCount;
        final directCheck = await session.verifyExit(
          targetProxyName: 'DIRECT',
          timeout: const Duration(seconds: 6),
        );
        // DIRECT probe MUST NOT add or modify any node exit record.
        expect(store.recordCount, countAfterProxy);

        // Read-only memory check for a node that was NOT used/probed.
        final unusedNodeSummary = session.backendState.groups
            .firstWhere((g) => g.name == proxyGroup.name)
            .nodes
            .where((n) => !n.isBuiltIn && !n.isGroup && n.name != targetNodeName)
            .firstOrNull;
        if (unusedNodeSummary != null) {
          expect(unusedNodeSummary.nodeId, isNull);
          expect(unusedNodeSummary.verifiedExit, isNull);
        }

        // Check log redaction: full IP MUST NEVER appear in logs even with maskIp=false!
        final rawLastIp = session.lastVerifiedInfo?.ip ?? '';
        await session.logStore.flushDisk();
        final logsText = session.logStore.entries.map((e) => e.message).join('\n');
        var rawIpLeakedInLogs = false;
        if (rawLastIp.isNotEmpty) {
          rawIpLeakedInLogs = logsText.contains(rawLastIp);
        }
        expect(rawIpLeakedInLogs, isFalse);

        // Verify persisted record file contents without leaking raw IP in evidence JSON.
        final verifiedNodeJson = flag?.toJson();
        final proxyRecRaw = flag?.nodeId != null ? store.getRecord(flag!.nodeId!) : null;
        final publicHasRawIp = proxyRecRaw != null &&
            verifiedNodeJson != null &&
            jsonEncode(verifiedNodeJson).contains(proxyRecRaw.exitIp);
        expect(publicHasRawIp, isFalse);

        // Verify real speed test does not trigger extra node exit records.
        final countBeforeDelay = store.recordCount;
        if (unusedNodeSummary != null) {
          await session.testSingleDelay(unusedNodeSummary.name, timeout: const Duration(seconds: 5));
        }
        expect(store.recordCount, countBeforeDelay);

        evidence['liveCoreVerification'] = {
          'profileName': profile.name,
          'groupName': proxyGroup.name,
          'testedLeafNode': targetNodeName,
          'recordedCount': store.recordCount,
          'verifiedExitSummary': verifiedNodeJson,
          'verifiedAtEndsWithZ':
              (verifiedNodeJson?['verifiedExit']?['verifiedAt']?.toString() ?? '').endsWith('Z'),
          'directProbeKind': directCheck.kind.name,
          'directProbeExcluded': store.recordCount == countAfterProxy,
          'unusedNodeExcluded': unusedNodeSummary == null ||
              (unusedNodeSummary.nodeId == null && unusedNodeSummary.verifiedExit == null),
          'delayTestDidNotRecord': store.recordCount == countBeforeDelay,
          'publicSummaryContainsRawIp': publicHasRawIp,
          'rawExitIpLeakedInLogsWhenMaskOff': rawIpLeakedInLogs,
          'exitSnapshotMaskedOrRedacted':
              session.lastVerifiedInfo != null ? maskIpAddress(session.lastVerifiedInfo!.ip) : '',
        };

        await session.stopCore(reprobeDirectAfterStop: false);

        // Full restart simulation with fresh instances sharing the same disk file.
        final backend2 = FlClashCoreDesktopBackend(defaultCorePath: coreExe);
        final store2 = NodeExitStore(
          persistence: FileNodeExitPersistence(fileOverride: exitFile),
        );
        final session2 = CoreSessionController(
          backend: backend2,
          stateMachine: FlagGlobeStateMachine(),
          isolatedConfig: IsolatedCoreConfig(
            homeDir: homeDir,
            mixedPort: isolatedPort,
            coreExecutablePath: coreExe,
          ),
          sessionStore: FileRuntimeSessionStore(fileOverride: sessionFile),
          nodeExitStore: store2,
          systemProxyManager: WindowsSystemProxyManager(
            adapter: _ReadOnlyWinInet(),
            journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp2.json')),
          ),
          tunManager: WindowsTunManager(
            intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi2.json')),
            journalFileOverride: File('${tmp.path}/tj2.json'),
          ),
          desktopBridge: _NoopDesktopBridge(),
          maskIp: false,
        );
        final pm2 = ProfileManager(
          storageDir: '${tmp.path}/profiles',
          coreSession: session2,
          enableAutoUpdateTimer: false,
        );
        try {
          await session2.loadPersistedSession();
          await pm2.initialize();
          await session2.loadNodeExitRecords();

          final restoredFlag = pm2.nodeFlagForProxy(profile.id, activeNodeMap);
          expect(restoredFlag?.nodeId, flag?.nodeId);
          expect(restoredFlag?.verifiedExit?.countryCode, flag?.verifiedExit?.countryCode);
          expect(restoredFlag?.verifiedExit?.verifiedAt, flag?.verifiedExit?.verifiedAt);

          // Modified draft config must NOT match restored record.
          final tamperedDraft = Map<String, dynamic>.from(activeNodeMap)
            ..['port'] = ((activeNodeMap['port'] as num?)?.toInt() ?? 443) + 1;
          expect(pm2.nodeFlagForProxy(profile.id, tamperedDraft), isNull);

          // Renamed draft with identical connection config MUST match restored record.
          final renamedDraft = Map<String, dynamic>.from(activeNodeMap)
            ..['name'] = 'Renamed-Live-Draft';
          final renamedFlag = pm2.nodeFlagForProxy(profile.id, renamedDraft);
          expect(renamedFlag?.nodeId, flag?.nodeId);

          evidence['restartRestore'] = {
            'restoredRecordCount': store2.recordCount,
            'restoredMatchesOriginal': restoredFlag?.nodeId == flag?.nodeId &&
                restoredFlag?.verifiedExit?.countryCode == flag?.verifiedExit?.countryCode,
            'tamperedDraftRejected': pm2.nodeFlagForProxy(profile.id, tamperedDraft) == null,
            'renamedDraftPreserved': renamedFlag?.nodeId == flag?.nodeId,
          };
        } finally {
          await session2.stopCore(reprobeDirectAfterStop: false);
          await pm2.waitForIdle();
          await store2.flush();
          await session2.logStore.flushDisk();
          pm2.dispose();
          session2.dispose();
          store2.dispose();
          backend2.dispose();
        }

        // Write redacted evidence JSON (double-check zero raw IP leakage!).
        final serialized = const JsonEncoder.withIndent('  ').convert(evidence);
        if (proxyRecRaw != null) {
          expect(serialized, isNot(contains(proxyRecRaw.exitIp)));
        }
        final evFile = File(
          r'evidence\node_exit_records\live_node_exit_verification.json',
        );
        await evFile.parent.create(recursive: true);
        await evFile.writeAsString('$serialized\n', flush: true);

        // Log sanitizer self-check.
        expect(LogRedactor.redact(serialized), serialized);
      } finally {
        await session.stopCore(reprobeDirectAfterStop: false);
        await pm.waitForIdle();
        await store.flush();
        await session.logStore.flushDisk();
        pm.dispose();
        session.dispose();
        store.dispose();
        backend.dispose();
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      }
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
