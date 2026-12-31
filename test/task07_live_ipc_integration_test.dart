import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/ip_lookup.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';

void main() {
  test(
    'LIVE Windows IPC integration with locked FlClashCore.exe (isolated port 17899)',
    () async {
      if (!Platform.isWindows) {
        return;
      }
      const corePath = r'C:\dev\flclash-portable-test\FlClashCore.exe';
      if (!File(corePath).existsSync()) {
        markTestSkipped('Locked FlClashCore.exe not found at $corePath');
        return;
      }

      final tempDir = await Directory.systemTemp.createTemp('thewyj_t07_ipc_');
      final backend = FlClashCoreDesktopBackend(defaultCorePath: corePath);
      int? spawnedPid;

      try {
        await backend.start(
          config: IsolatedCoreConfig(
            homeDir: tempDir.path,
            mixedPort: 17899,
          ),
          initialMode: MihomoMode.rule,
        );
        spawnedPid = backend.corePid;
        expect(backend.isRunning, isTrue);
        expect(spawnedPid, isNotNull);

        // Read real proxies & rules
        final proxies = await backend.listProxies();
        expect(proxies['出口选择'], isNotNull);
        expect(proxies['出口选择']!.all, containsAll(['DIRECT', 'REJECT']));
        final rules = await backend.listRules();
        expect(rules, isNotEmpty);

        // Real memory & traffic calls
        final mem = await backend.memoryStats();
        expect(mem.rssBytes, greaterThan(0));
        final traffic = await backend.totalTraffic();
        expect(traffic.down, greaterThanOrEqualTo(0));

        // Real outbound IP probe via DIRECT (no fake IP, mask before printing!)
        final directOutcome = await backend.probeOutboundIp(
          proxyName: 'DIRECT',
          timeout: const Duration(seconds: 8),
        );
        expect(
          directOutcome.kind,
          anyOf(IpProbeOutcomeKind.verified, IpProbeOutcomeKind.unknownRegion),
          reason: 'DIRECT probe failed: ${directOutcome.errorDetail}',
        );
        expect(directOutcome.info, isNotNull);
        expect(isPublicIpAddress(directOutcome.info!.ip), isTrue);
        // ignore: avoid_print
        print(
          '[LIVE IPC] DIRECT verified -> '
          'region=${directOutcome.info!.countryCode}, '
          'maskedIp=${directOutcome.info!.maskedIp}, '
          'source=${Uri.tryParse(directOutcome.info!.sourceUrl)?.host}, '
          'delay=${directOutcome.info!.delayMs}ms',
        );

        // Switch mode to global and direct cleanly
        await backend.setMode(MihomoMode.direct);
        await backend.setMode(MihomoMode.rule);

        // Switch group to REJECT and verify real probe failure (NO fake IP!)
        final changed = await backend.selectProxy(
          groupName: '出口选择',
          proxyName: 'REJECT',
        );
        expect(changed, isTrue);
        final rejectOutcome = await backend.probeOutboundIp(
          proxyName: '出口选择',
          timeout: const Duration(seconds: 5),
        );
        expect(
          rejectOutcome.kind,
          anyOf(IpProbeOutcomeKind.failed, IpProbeOutcomeKind.timeout),
        );
        expect(rejectOutcome.info, isNull);
        // ignore: avoid_print
        print('[LIVE IPC] REJECT failed as expected -> ${rejectOutcome.kind.name}');

        // Switch back to DIRECT and verify recovery
        await backend.selectProxy(groupName: '出口选择', proxyName: 'DIRECT');
        final recoveredOutcome = await backend.probeOutboundIp(
          proxyName: '出口选择',
          timeout: const Duration(seconds: 8),
        );
        expect(
          recoveredOutcome.kind,
          anyOf(IpProbeOutcomeKind.verified, IpProbeOutcomeKind.unknownRegion),
        );
        // ignore: avoid_print
        print(
          '[LIVE IPC] Recovery DIRECT -> '
          'region=${recoveredOutcome.info!.countryCode}, '
          'maskedIp=${recoveredOutcome.info!.maskedIp}',
        );

        // Invalid YAML must be rejected without crashing the core
        final badYaml = File('${tempDir.path}\\bad.yaml');
        await badYaml.writeAsString('mixed-port: [not-valid\n  broken: {{{');
        await expectLater(
          () => backend.applyConfig(configYamlPath: badYaml.path),
          throwsA(isA<MihomoCoreException>()),
        );
        expect(backend.isRunning, isTrue);
      } finally {
        await backend.stop();
        backend.dispose();
        expect(backend.isRunning, isFalse);

        // Confirm child process is truly terminated
        if (spawnedPid != null) {
          final check = await Process.run('tasklist', ['/FI', 'PID eq $spawnedPid', '/NH']);
          expect(check.stdout.toString(), isNot(contains('$spawnedPid')));
        }
        try {
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
