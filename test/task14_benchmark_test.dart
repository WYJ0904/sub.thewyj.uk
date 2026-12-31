import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/traffic_telemetry.dart';
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:thewyj_ui_prototype/task13/storage.dart';

void main() {
  test('Task 14 controlled micro-benchmarks (real measured timings & RSS)', () async {
    final rssStart = ProcessInfo.currentRss;
    final dir = await Directory.systemTemp.createTemp('t14-bench-');
    try {
      // 1. Large subscription & rule YAML parsing (500 proxies + 5,000 rules)
      final yamlBuf = StringBuffer('mixed-port: 17890\nproxies:\n');
      for (var i = 0; i < 500; i++) {
        yamlBuf.writeln(
          '  - {name: "Node-$i", type: ss, server: "198.51.100.${(i % 250) + 1}", port: 443, cipher: aes-128-gcm, password: "p$i"}',
        );
      }
      yamlBuf.writeln('proxy-groups:');
      yamlBuf.writeln('  - name: AUTO');
      yamlBuf.writeln('    type: select');
      yamlBuf.writeln('    proxies: [Node-0, Node-1, DIRECT]');
      yamlBuf.writeln('rules:');
      for (var i = 0; i < 5000; i++) {
        yamlBuf.writeln('  - DOMAIN-SUFFIX,example$i.invalid,AUTO');
      }
      yamlBuf.writeln('  - MATCH,DIRECT');
      final bigYaml = yamlBuf.toString();

      final swYaml = Stopwatch()..start();
      final val = validateMihomoYaml(bigYaml);
      swYaml.stop();
      // ignore: avoid_print
      print('STAGE yaml_validate_ms=${swYaml.elapsedMilliseconds}');
      expect(val.isValid, isTrue);
      expect(val.proxyCount, 500);
      expect(val.ruleCount, 5001);

      // 2. Large active connections ingestion (1,500 connections)
      final historyFile = File('${dir.path}/traffic_history.json');
      final telemetry = TrafficTelemetryController(
        historyStore: TrafficHistoryStore(storageFilePath: historyFile.path),
      );
      final conns = List<CoreConnectionItem>.generate(
        1500,
        (i) => CoreConnectionItem(
          id: 'conn-$i',
          type: 'HTTP',
          upload: 1024 * (i % 50 + 1),
          download: 4096 * (i % 100 + 1),
          start: DateTime.now()
              .subtract(Duration(seconds: i % 300))
              .toIso8601String(),
          host: 'host-$i.example.invalid',
          destinationPort: '443',
          network: i.isEven ? 'tcp' : 'udp',
          process: 'app-${i % 15}.exe',
          rule: 'DOMAIN-SUFFIX',
          rulePayload: 'example.invalid',
          chains: ['Node-${i % 20}', 'AUTO'],
        ),
      );
      final swConn = Stopwatch()..start();
      telemetry.ingestSnapshot(
        current: const CoreTraffic(up: 512000, down: 4096000),
        total: const CoreTraffic(up: 50 * 1024 * 1024, down: 500 * 1024 * 1024),
        memory: const CoreMemoryStats(
          rssBytes: 42 * 1024 * 1024,
          heapInuseBytes: 24 * 1024 * 1024,
          heapIdleBytes: 6 * 1024 * 1024,
          stackInuseBytes: 2 * 1024 * 1024,
          runtimeOtherBytes: 10 * 1024 * 1024,
        ),
        connections: conns,
        currentNodeName: 'Node-0',
        currentGroupName: 'AUTO',
      );
      swConn.stop();
      // ignore: avoid_print
      print('STAGE connections_ingest_ms=${swConn.elapsedMilliseconds}');
      expect(telemetry.activeConnectionCount, 1500);

      // 3. Large log burst redaction (5,000 sensitive lines)
      LogRedactor.clearRegisteredSecrets();
      for (var i = 0; i < 10; i++) {
        LogRedactor.registerSensitiveValue('https://secret$i.example.invalid/sub?token=tok_$i');
      }
      final logStore = LogStore(
        logDirPath: '${dir.path}/logs',
        maxMemoryEntries: 2000,
        maxDiskFileBytes: 2 * 1024 * 1024,
        maxDiskFiles: 3,
      );
      final swLog = Stopwatch()..start();
      for (var i = 0; i < 5000; i++) {
        logStore.append(
          CoreLogEntry(
            at: DateTime.now(),
            level: i % 10 == 0 ? 'warning' : 'info',
            message:
                'dial https://secret${i % 10}.example.invalid/sub?token=tok_${i % 10} Authorization: Bearer secret_token_$i',
          ),
        );
      }
      await logStore.flushDisk();
      swLog.stop();
      // ignore: avoid_print
      print('STAGE logs_redact_and_disk_ms=${swLog.elapsedMilliseconds}');
      expect(logStore.entryCount, 2000);
      expect(logStore.droppedCount, 3000);
      final logDiskBytes = await logStore.diskUsageBytes();

      // 4. Sync encryption/decryption overhead (Argon2id + AES-256-GCM on 1 MiB)
      final pass = token();
      final payload = <String, dynamic>{
        'blob': 'A' * (1024 * 1024),
      };
      final swDerive = Stopwatch()..start();
      final box = await CipherBox.derive(pass);
      swDerive.stop();
      // ignore: avoid_print
      print('STAGE crypto_argon2id_ms=${swDerive.elapsedMilliseconds}');
      final swSeal = Stopwatch()..start();
      final sealed = await box.seal(payload, 'bench');
      swSeal.stop();
      // ignore: avoid_print
      print('STAGE crypto_seal_1mib_ms=${swSeal.elapsedMilliseconds}');
      final swOpen = Stopwatch()..start();
      final opened = await box.open(sealed, 'bench');
      swOpen.stop();
      // ignore: avoid_print
      print('STAGE crypto_open_1mib_ms=${swOpen.elapsedMilliseconds}');
      expect((opened['blob'] as String).length, 1024 * 1024);

      // 5. History growth & atomic save time (720 hourly buckets = 30 days)
      final now = DateTime.now();
      for (var h = 0; h < 720; h++) {
        telemetry.history.record(
          at: now.subtract(Duration(hours: h)),
          deltaUp: 1024 * (h + 1),
          deltaDown: 8192 * (h + 1),
          app: 'app-${h % 10}.exe',
          domain: 'd${h % 25}.example.invalid',
          node: 'Node-${h % 12}',
          policy: 'AUTO',
          protocol: 'tcp',
        );
      }
      final swSave = Stopwatch()..start();
      await telemetry.history.save(force: true);
      swSave.stop();
      final historyBytes = historyFile.existsSync() ? historyFile.lengthSync() : 0;

      final rssEnd = ProcessInfo.currentRss;
      // Emit machine-readable benchmark summary for TASK14_REPORT.md.
      // ignore: avoid_print
      print(jsonEncode({
        'yaml_bytes': bigYaml.length,
        'yaml_proxies': val.proxyCount,
        'yaml_rules': val.ruleCount,
        'yaml_validate_ms': swYaml.elapsedMilliseconds,
        'connections_count': conns.length,
        'connections_ingest_ms': swConn.elapsedMilliseconds,
        'logs_count': 5000,
        'logs_redact_and_disk_ms': swLog.elapsedMilliseconds,
        'logs_disk_bytes': logDiskBytes,
        'crypto_argon2id_ms': swDerive.elapsedMilliseconds,
        'crypto_seal_1mib_ms': swSeal.elapsedMilliseconds,
        'crypto_open_1mib_ms': swOpen.elapsedMilliseconds,
        'crypto_sealed_bytes': sealed.length,
        'history_buckets_30d': 720,
        'history_save_ms': swSave.elapsedMilliseconds,
        'history_file_bytes': historyBytes,
        'rss_start_mb': (rssStart / (1024 * 1024)).toStringAsFixed(1),
        'rss_end_mb': (rssEnd / (1024 * 1024)).toStringAsFixed(1),
      }));

      telemetry.dispose();
      logStore.dispose();
      LogRedactor.clearRegisteredSecrets();
    } finally {
      await dir.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
