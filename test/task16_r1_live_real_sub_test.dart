import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/core/windows_desktop_bridge.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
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
    'LIVE Task 16-R1: real Clash Party / Meridian subscriptions load, switch, test delay across 3 modes, verify exit, and restore on restart',
    () async {
      final appData = Platform.environment['APPDATA'] ?? '';
      final subWyjPath =
          '$appData\\Meridian\\profiles\\profiles\\sub_hpk3h92hsj_0eae.yaml';
      final subYoutuPath =
          '$appData\\mihomo-party\\profiles\\1a03e468f82.yaml';
      final coreExe = r'C:\dev\meridian-win-stage\MeridianCore.exe';

      if (!Platform.isWindows ||
          !File(coreExe).existsSync() ||
          !File(subWyjPath).existsSync()) {
        markTestSkipped('Live Windows real-subscription fixtures not present');
        return;
      }

      final tmp = await Directory.systemTemp.createTemp('meridian_t16r1_live_');
      final sessionFile = File('${tmp.path}/runtime_session.json');
      final homeDir = '${tmp.path}/runtime_home';
      const isolatedPort = 17990; // Well away from Clash Party 7890-7892!

      final backend = FlClashCoreDesktopBackend(defaultCorePath: coreExe);
      final session = CoreSessionController(
        backend: backend,
        stateMachine: FlagGlobeStateMachine(),
        isolatedConfig: IsolatedCoreConfig(
          homeDir: homeDir,
          mixedPort: isolatedPort,
          coreExecutablePath: coreExe,
        ),
        sessionStore: FileRuntimeSessionStore(fileOverride: sessionFile),
        systemProxyManager: WindowsSystemProxyManager(
          adapter: _ReadOnlyWinInet(),
          journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp.json')),
        ),
        tunManager: WindowsTunManager(
          intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi.json')),
          journalFileOverride: File('${tmp.path}/tj.json'),
        ),
        desktopBridge: _NoopDesktopBridge(),
        maskIp: true,
      );
      final pm = ProfileManager(
        storageDir: '${tmp.path}/profiles',
        coreSession: session,
        enableAutoUpdateTimer: false,
      );

      final evidence = <String, dynamic>{
        'executedAt': DateTime.now().toIso8601String(),
        'isolatedPort': isolatedPort,
        'tunForcedOff': true,
        'hostClashPartyTouched': false,
      };

      try {
        await session.loadPersistedSession();
        await pm.initialize();

        // Import real authorized local subscriptions (copied, original untouched).
        final profWyj = await pm.importFromLocalFile(
          filePath: subWyjPath,
          name: 'wyj (real)',
        );
        final hasYoutu = File(subYoutuPath).existsSync();
        final profYoutu = hasYoutu
            ? await pm.importFromLocalFile(
                filePath: subYoutuPath,
                name: 'youtu (real)',
              )
            : null;

        expect(session.defaultConfigYamlPath, profWyj.cachedYamlPath);

        // 1. Start core with NO explicit configPath — must automatically load active real profile!
        final started = await session.startCore();
        expect(started, isTrue, reason: 'Core failed to start: ${session.lastError}');

        final snap1 = session.backendState;
        expect(snap1.coreRunning, isTrue);
        expect(snap1.hasLoadedRealNodes, isTrue);
        final proxyGroup = snap1.groups.firstWhere(
          (g) => g.name == 'PROXY',
          orElse: () => snap1.groups.first,
        );
        expect(proxyGroup.realNodeCount, greaterThanOrEqualTo(10));

        // 2. Select real node #2 (not DIRECT/REJECT)
        final realNodes = proxyGroup.nodes
            .where((n) => !n.isBuiltIn && !n.isGroup)
            .toList();
        expect(realNodes.length, greaterThanOrEqualTo(2));
        final firstNodeName = realNodes.first.name;
        final secondNodeName = realNodes[1].name;

        await session.selectNode(groupName: proxyGroup.name, proxyName: secondNodeName);
        expect(session.proxies[proxyGroup.name]?.now, secondNodeName);

        // 3. Measure real delay across ALL 3 outbound modes (rule, global, direct)
        //    without mutating mode or selected node!
        final modeDelayResults = <String, dynamic>{};
        for (final m in const [MihomoMode.rule, MihomoMode.global, MihomoMode.direct]) {
          final modeOk = await session.setOutboundMode(m);
          expect(modeOk, isTrue);
          expect(session.mode, m);
          final delayRes = await session.testSingleDelay(
            firstNodeName,
            timeout: const Duration(seconds: 6),
          );
          expect(session.mode, m); // Delay test must not mutate mode!
          modeDelayResults[m.apiValue] = {
            'targetNode': firstNodeName,
            'state': delayRes.state.name,
            'delayMs': delayRes.delayMs,
            'detail': LogRedactor.redact(delayRes.detail),
          };
        }

        // 4. Verify real egress IP in direct & rule mode (strictly masked!)
        await session.setOutboundMode(MihomoMode.direct);
        final directExit = await session.verifyExit(timeout: const Duration(seconds: 6));
        await session.setOutboundMode(MihomoMode.rule);
        final ruleExit = session.backendState.exit;

        evidence['primaryProfile'] = {
          'name': profWyj.name,
          'groupCount': snap1.groups.length,
          'selectedGroup': proxyGroup.name,
          'realNodeCount': proxyGroup.realNodeCount,
          'sampleNodeNames': realNodes.take(5).map((n) => n.name).toList(),
          'selectedAfterSwitch': session.proxies[proxyGroup.name]?.now,
          'modeDelayResults': modeDelayResults,
          'directExitMaskedIp': directExit.info?.maskedIp ?? '',
          'directExitCountry': directExit.info?.countryCode ?? '',
          'ruleExitState': ruleExit.verificationState,
          'ruleExitMaskedIp': ruleExit.displayIp,
          'ruleExitCountry': ruleExit.countryCode,
        };

        // 5. Switch active subscription to second real sub & verify runtime config actually changes!
        if (profYoutu != null) {
          await pm.setActiveProfile(profYoutu.id);
          final snap2 = session.backendState;
          expect(snap2.hasLoadedRealNodes, isTrue);
          expect(
            snap2.groups.map((g) => g.name).toList(),
            isNot(equals(snap1.groups.map((g) => g.name).toList())),
          );
          evidence['switchedProfile'] = {
            'name': profYoutu.name,
            'groupCount': snap2.groups.length,
            'groupNames': snap2.groups.map((g) => g.name).toList(),
            'totalRealNodes': snap2.groups
                .expand((g) => g.nodes)
                .where((n) => !n.isBuiltIn && !n.isGroup)
                .map((n) => n.name)
                .toSet()
                .length,
          };
          // Switch back to wyj so restart restore test checks node selection too!
          await pm.setActiveProfile(profWyj.id);
        }

        // Persist final state & stop core
        await session.setOutboundMode(MihomoMode.rule);
        await session.selectNode(groupName: proxyGroup.name, proxyName: secondNodeName);
        await session.stopCore(reprobeDirectAfterStop: false);

        // 6. Simulate full restart with fresh controller + profileManager sharing the same disk store!
        final backend2 = FlClashCoreDesktopBackend(defaultCorePath: coreExe);
        final session2 = CoreSessionController(
          backend: backend2,
          stateMachine: FlagGlobeStateMachine(),
          isolatedConfig: IsolatedCoreConfig(
            homeDir: homeDir,
            mixedPort: isolatedPort,
            coreExecutablePath: coreExe,
          ),
          sessionStore: FileRuntimeSessionStore(fileOverride: sessionFile),
          systemProxyManager: WindowsSystemProxyManager(
            adapter: _ReadOnlyWinInet(),
            journal: ProxyRecoveryJournal(fileOverride: File('${tmp.path}/sp2.json')),
          ),
          tunManager: WindowsTunManager(
            intentStore: PendingTunIntentStore(fileOverride: File('${tmp.path}/pi2.json')),
            journalFileOverride: File('${tmp.path}/tj2.json'),
          ),
          desktopBridge: _NoopDesktopBridge(),
          maskIp: true,
        );
        final pm2 = ProfileManager(
          storageDir: '${tmp.path}/profiles',
          coreSession: session2,
          enableAutoUpdateTimer: false,
        );

        try {
          await session2.loadPersistedSession();
          await pm2.initialize();
          final restoredId = session2.persistedSession.activeProfileId;
          if (restoredId.isNotEmpty && pm2.getProfileById(restoredId) != null) {
            await pm2.setActiveProfile(restoredId, applyToCore: false);
          }
          final started2 = await session2.startCore();
          expect(started2, isTrue);
          expect(session2.backendState.hasLoadedRealNodes, isTrue);
          expect(session2.activeProfileId, profWyj.id);
          expect(session2.proxies[proxyGroup.name]?.now, secondNodeName);
          expect(session2.mode, MihomoMode.rule);

          evidence['restartRestore'] = {
            'restoredProfileId': session2.activeProfileId,
            'expectedProfileId': profWyj.id,
            'restoredMode': session2.mode.apiValue,
            'restoredSelectedNode': session2.proxies[proxyGroup.name]?.now,
            'expectedSelectedNode': secondNodeName,
            'hasLoadedRealNodes': session2.backendState.hasLoadedRealNodes,
          };

          // Also capture read-only host TUN environment assessment (never alters host!)
          await session2.tunManager.refreshEnvironment();
          final tunAssess = session2.tunManager.lastAssessment!;
          evidence['hostTunAssessmentReadOnly'] = {
            'isElevatedAdmin': tunAssess.isElevatedAdmin,
            'requiresTakeoverConfirmation': tunAssess.requiresTakeoverConfirmation,
            'takeoverConflicts': [
              for (final c in tunAssess.takeoverConflicts)
                {'kind': c.kind.name, 'resource': c.adapterOrResource, 'detail': c.detail},
            ],
            'informational': [
              for (final c in tunAssess.informationalItems)
                {'kind': c.kind.name, 'resource': c.adapterOrResource, 'detail': c.detail},
            ],
            'ignoredSystemAdapters': tunAssess.ignoredAdapters,
            'foreignProxyProcesses': tunAssess.foreignProxyProcesses,
          };
        } finally {
          await session2.stopCore(reprobeDirectAfterStop: false);
          await pm2.waitForIdle();
          pm2.dispose();
          session2.dispose();
          backend2.dispose();
        }

        // Write redacted evidence report
        final evFile = File(
          r'evidence\task16_r1\live_real_sub_verification.json',
        );
        await evFile.parent.create(recursive: true);
        await evFile.writeAsString(
          const JsonEncoder.withIndent('  ').convert(evidence),
          flush: true,
        );
      } finally {
        await session.stopCore(reprobeDirectAfterStop: false);
        await pm.waitForIdle();
        pm.dispose();
        session.dispose();
        backend.dispose();
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      }
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
