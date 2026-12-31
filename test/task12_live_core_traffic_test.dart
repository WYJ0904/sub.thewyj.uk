import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';

/// Live integration test against the locked `FlClashCore.exe` (Mihomo v1.19.34)
/// and a controlled local HTTP traffic server.
///
/// Strictly isolated: port 17930, temp homeDir, TUN=false, NO system proxy changes,
/// NEVER touches Clash Party (7890-7892).
void main() {
  test('live core: real byte traffic, connections create/close, logs redaction, persistence, restart recovery', () async {
    final coreExe = File(r'C:\dev\flclash-portable-test\FlClashCore.exe');
    if (!Platform.isWindows || !coreExe.existsSync()) {
      markTestSkipped('Locked FlClashCore.exe not found on this host');
      return;
    }

    final tmp = await Directory.systemTemp.createTemp('thewyj_t12_live_');
    final homeDir = '${tmp.path}${Platform.pathSeparator}home';
    await Directory(homeDir).create(recursive: true);

    // Controlled local HTTP server serving deterministic 64 KiB payloads
    // (including a slow streaming endpoint so connections stay visibly active).
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final payload = List<int>.filled(65536, 0x41); // 64 KiB
    server.listen((req) async {
      if (req.uri.path == '/hold') {
        req.response.statusCode = 200;
        req.response.write('hello-chunk');
        await req.response.flush();
        await Future<void>.delayed(const Duration(seconds: 6));
        try {
          await req.response.close();
        } catch (_) {}
      } else {
        req.response.statusCode = 200;
        req.response.add(payload);
        await req.response.close();
      }
    });

    final secret = 'T12LiveSecret_DoNotLeak_9988';
    LogRedactor.registerSensitiveValue(secret);

    final cfgPath = '$homeDir${Platform.pathSeparator}live-t12.yaml';
    await File(cfgPath).writeAsString('''
mixed-port: 17930
allow-lan: false
bind-address: 127.0.0.1
mode: rule
log-level: info
ipv6: false
external-controller: ""
secret: "$secret"
tun:
  enable: false
proxies: []
proxy-groups:
  - name: "出口选择"
    type: select
    proxies:
      - DIRECT
rules:
  - MATCH,出口选择
''', flush: true);

    final backend = FlClashCoreDesktopBackend(defaultCorePath: coreExe.path);
    final sm = FlagGlobeStateMachine(initialCoreStatus: GlobeCoreStatus.stopped);
    final session = CoreSessionController(
      backend: backend,
      stateMachine: sm,
      isolatedConfig: IsolatedCoreConfig(
        homeDir: homeDir,
        mixedPort: 17930,
        configYamlPath: cfgPath,
        coreExecutablePath: coreExe.path,
      ),
    );

    final heldSockets = <HttpClient>[];
    try {
      await session.telemetry.initialize();
      final started = await session.startCore(configYamlPath: cfgPath);
      expect(started, isTrue, reason: 'FlClashCore should start cleanly: ${session.lastError}');

      // 1. Send deterministic traffic through the isolated Mihomo proxy (127.0.0.1:17930).
      final client = HttpClient();
      client.findProxy = (_) => 'PROXY 127.0.0.1:17930';
      for (var i = 0; i < 4; i++) {
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}/blob'));
        final resp = await req.close();
        final body = await resp.fold<int>(0, (acc, chunk) => acc + chunk.length);
        expect(body, 65536);
      }
      client.close();

      // 2. Open 3 held connections so we can verify active connection listing & close.
      for (var i = 0; i < 3; i++) {
        final hc = HttpClient();
        hc.findProxy = (_) => 'PROXY 127.0.0.1:17930';
        heldSockets.add(hc);
        final req = await hc.getUrl(Uri.parse('http://127.0.0.1:${server.port}/hold'));
        unawaited(req.close().then((r) => r.drain<void>()).catchError((_) {}));
      }
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await session.refreshTelemetry();

      // Verify real byte counts recorded (4 × 64 KiB = 262,144 B minimum download).
      expect(session.telemetry.sessionDownBytes, greaterThanOrEqualTo(65536 * 4));
      final activeCountBefore = session.telemetry.activeConnectionCount;
      expect(activeCountBefore, greaterThanOrEqualTo(1));
      stdout.writeln(
        'LIVE_T12_TRAFFIC down=${session.telemetry.sessionDownBytes}B '
        'up=${session.telemetry.sessionUpBytes}B activeConns=$activeCountBefore',
      );

      // 3. Close one active connection and verify closed archive updates.
      final firstId = session.telemetry.activeConnections.first.id;
      await session.closeConnection(firstId);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await session.refreshTelemetry();
      expect(session.telemetry.closedConnectionCount, greaterThanOrEqualTo(1));

      // Close remaining active connections.
      await session.closeAllConnections();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await session.refreshTelemetry();

      // 4. Verify logs captured real Mihomo lines and NEVER leak registered secrets.
      expect(session.logStore.entryCount, greaterThan(0));
      for (final entry in session.logStore.entries) {
        expect(entry.message.contains(secret), isFalse);
      }
      await session.logStore.flushDisk();

      // Verify history persisted to disk.
      await session.telemetry.history.save(force: true);
      final histFile = File('$homeDir${Platform.pathSeparator}traffic_history.json');
      expect(histFile.existsSync(), isTrue);
      final savedBeforeRestart = session.telemetry.sessionDownBytes;

      // 5. Restart the real locked core and verify totals NEVER go negative / lose history.
      await session.stopCore(reprobeDirectAfterStop: false);
      final restarted = await session.startCore(configYamlPath: cfgPath);
      expect(restarted, isTrue);

      final client2 = HttpClient();
      client2.findProxy = (_) => 'PROXY 127.0.0.1:17930';
      final req2 = await client2.getUrl(Uri.parse('http://127.0.0.1:${server.port}/blob'));
      final resp2 = await req2.close();
      await resp2.drain<void>();
      client2.close();

      await Future<void>.delayed(const Duration(milliseconds: 400));
      await session.refreshTelemetry();
      expect(session.telemetry.sessionDownBytes, greaterThanOrEqualTo(savedBeforeRestart + 65536));
      stdout.writeln(
        'LIVE_T12_RESTART_RECOVERY before=${savedBeforeRestart}B '
        'after=${session.telemetry.sessionDownBytes}B '
        'logs=${session.logStore.entryCount} '
        'diskLogBytes=${await session.logStore.diskUsageBytes()}',
      );
      stdout.writeln(
        'LIVE_T12_HISTORY_SAMPLE=${utf8.decode(await histFile.readAsBytes()).length} bytes',
      );
    } finally {
      for (final hc in heldSockets) {
        hc.close(force: true);
      }
      await session.stopCore(reprobeDirectAfterStop: false);
      session.dispose();
      backend.dispose();
      await server.close(force: true);
      LogRedactor.clearRegisteredSecrets();
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    }
  }, timeout: const Timeout(Duration(seconds: 60)));
}
