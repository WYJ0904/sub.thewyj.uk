import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/node_preferences.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';

/// Minimal controlled HTTP forward proxy server for Task 08 live IPC tests.
/// Adds an optional artificial latency and supports plain HTTP requests (like
/// Mihomo's `proxy.URLTest` hitting a local `/generate_204` endpoint) and
/// HTTP CONNECT tunnels.
class _ControlledHttpProxy {
  _ControlledHttpProxy({this.delay = Duration.zero, this.failAll = false});

  final Duration delay;
  final bool failAll;
  ServerSocket? _server;

  int get port => _server!.port;

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handleClient, onError: (_) {});
  }

  void _handleClient(Socket client) {
    if (failAll) {
      client.destroy();
      return;
    }
    final buffer = <int>[];
    var dispatched = false;
    Socket? upstreamSocket;
    StreamSubscription<List<int>>? sub;

    sub = client.listen(
      (chunk) async {
        if (dispatched) {
          upstreamSocket?.add(chunk);
          return;
        }
        buffer.addAll(chunk);
        final headerEnd = _indexOfHeaderEnd(buffer);
        if (headerEnd < 0) return;
        dispatched = true;
        sub?.pause();

        try {
          final headerStr = String.fromCharCodes(buffer.sublist(0, headerEnd));
          final firstLine = headerStr.split('\r\n').first;
          final parts = firstLine.split(' ');
          if (parts.length < 2) {
            client.destroy();
            return;
          }
          if (delay > Duration.zero) {
            await Future<void>.delayed(delay);
          }

          final method = parts[0].toUpperCase();
          final target = parts[1];
          if (method == 'CONNECT') {
            final hostPort = target.split(':');
            final host = hostPort[0];
            final p = hostPort.length > 1 ? int.tryParse(hostPort[1]) ?? 80 : 80;
            final upstream = await Socket.connect(host, p, timeout: const Duration(seconds: 3));
            upstreamSocket = upstream;
            client.add('HTTP/1.1 200 Connection Established\r\n\r\n'.codeUnits);
            await client.flush();
            final rest = buffer.sublist(headerEnd + 4);
            if (rest.isNotEmpty) upstream.add(rest);
            sub?.resume();
            upstream.listen(
              client.add,
              onDone: client.destroy,
              onError: (_) => client.destroy(),
            );
          } else {
            final uri = Uri.tryParse(target);
            if (uri == null || uri.host.isEmpty) {
              client.destroy();
              return;
            }
            final upstream = await Socket.connect(
              uri.host,
              uri.hasPort ? uri.port : 80,
              timeout: const Duration(seconds: 3),
            );
            upstreamSocket = upstream;
            final pathWithQuery = uri.hasQuery
                ? '${uri.path}?${uri.query}'
                : (uri.path.isEmpty ? '/' : uri.path);
            final lines = headerStr.split('\r\n');
            final outLines = <String>['$method $pathWithQuery HTTP/1.1'];
            for (var i = 1; i < lines.length; i++) {
              final line = lines[i];
              if (line.toLowerCase().startsWith('proxy-connection:')) continue;
              outLines.add(line);
            }
            upstream.add('${outLines.join('\r\n')}\r\n\r\n'.codeUnits);
            final rest = buffer.sublist(headerEnd + 4);
            if (rest.isNotEmpty) upstream.add(rest);
            await upstream.flush();
            sub?.resume();
            upstream.listen(
              client.add,
              onDone: client.destroy,
              onError: (_) => client.destroy(),
            );
          }
        } catch (_) {
          upstreamSocket?.destroy();
          client.destroy();
        }
      },
      onDone: () => upstreamSocket?.destroy(),
      onError: (_) {
        upstreamSocket?.destroy();
        client.destroy();
      },
    );
  }

  int _indexOfHeaderEnd(List<int> data) {
    for (var i = 0; i <= data.length - 4; i++) {
      if (data[i] == 13 && data[i + 1] == 10 && data[i + 2] == 13 && data[i + 3] == 10) {
        return i;
      }
    }
    return -1;
  }

  Future<void> close() async {
    await _server?.close();
    _server = null;
  }
}

void main() {
  test(
    'LIVE Task 08 controlled proxy matrix: global/rule/direct speedtest, nested groups, provider, and cycles',
    () async {
      if (!Platform.isWindows) return;
      const corePath = r'C:\dev\flclash-portable-test\FlClashCore.exe';
      if (!File(corePath).existsSync()) {
        markTestSkipped('Locked FlClashCore.exe not found at $corePath');
        return;
      }

      // Local controlled HTTP 204 test target (zero external dependency, zero Clash Party use)
      final http204 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      http204.listen((req) {
        req.response.statusCode = HttpStatus.noContent;
        req.response.close();
      });
      final testUrl = 'http://127.0.0.1:${http204.port}/generate_204';

      final fastProxy = _ControlledHttpProxy(delay: const Duration(milliseconds: 5));
      final slowProxy = _ControlledHttpProxy(delay: const Duration(milliseconds: 120));
      final deadProxy = _ControlledHttpProxy(failAll: true);
      await Future.wait([fastProxy.start(), slowProxy.start(), deadProxy.start()]);

      final tempDir = await Directory.systemTemp.createTemp('thewyj_t08_ipc_');
      final providerFile = File('${tempDir.path}\\local-provider.yaml');
      await providerFile.writeAsString('''
proxies:
  - name: "Provider-Fast"
    type: http
    server: 127.0.0.1
    port: ${fastProxy.port}
  - name: "Provider-Slow"
    type: http
    server: 127.0.0.1
    port: ${slowProxy.port}
''');

      final configFile = File('${tempDir.path}\\controlled-t08.yaml');
      await configFile.writeAsString('''
mixed-port: 17898
allow-lan: false
bind-address: 127.0.0.1
mode: global
log-level: info
ipv6: false
unified-delay: false
external-controller: ""
tun:
  enable: false
proxies:
  - name: "🇯🇵 Fast-Local"
    type: http
    server: 127.0.0.1
    port: ${fastProxy.port}
  - name: "🇺🇸 Slow-Local"
    type: http
    server: 127.0.0.1
    port: ${slowProxy.port}
  - name: "Dead-Local"
    type: http
    server: 127.0.0.1
    port: ${deadProxy.port}
proxy-providers:
  local-provider:
    type: file
    path: ./local-provider.yaml
    health-check:
      enable: false
proxy-groups:
  - name: "主选择"
    type: select
    proxies:
      - "嵌套组"
      - "自动测速组"
      - "故障转移组"
      - "🇯🇵 Fast-Local"
      - "🇺🇸 Slow-Local"
      - "Dead-Local"
      - REJECT
  - name: "嵌套组"
    type: select
    proxies:
      - "🇺🇸 Slow-Local"
      - "🇯🇵 Fast-Local"
      - "Dead-Local"
  - name: "自动测速组"
    type: url-test
    url: $testUrl
    interval: 300
    proxies:
      - "🇯🇵 Fast-Local"
      - "🇺🇸 Slow-Local"
  - name: "故障转移组"
    type: fallback
    url: $testUrl
    interval: 300
    proxies:
      - "Dead-Local"
      - "🇯🇵 Fast-Local"
  - name: "Provider组"
    type: select
    use:
      - local-provider
rules:
  - MATCH,主选择
''');

      final backend = FlClashCoreDesktopBackend(defaultCorePath: corePath);
      final sm = FlagGlobeStateMachine();
      final ctrl = CoreSessionController(
        backend: backend,
        stateMachine: sm,
        isolatedConfig: IsolatedCoreConfig(
          homeDir: tempDir.path,
          mixedPort: 17898,
          configYamlPath: configFile.path,
        ),
        nodePrefsStore: InMemoryNodePrefsStore(),
      );
      int? spawnedPid;

      try {
        // Start DIRECTLY in GLOBAL mode and point GLOBAL to REJECT (worst case!)
        expect(await ctrl.startCore(initialMode: MihomoMode.global), isTrue);
        spawnedPid = backend.corePid;
        await backend.selectProxy(groupName: 'GLOBAL', proxyName: 'REJECT');
        expect(ctrl.mode, MihomoMode.global);

        // 1) GLOBAL mode direct speed test MUST succeed WITHOUT switching to rule mode!
        final fastGlobal = await ctrl.testSingleDelay(
          '🇯🇵 Fast-Local',
          testUrl: testUrl,
          timeout: const Duration(seconds: 3),
        );
        final slowGlobal = await ctrl.testSingleDelay(
          '🇺🇸 Slow-Local',
          testUrl: testUrl,
          timeout: const Duration(seconds: 3),
        );
        final deadGlobal = await ctrl.testSingleDelay(
          'Dead-Local',
          testUrl: testUrl,
          timeout: const Duration(seconds: 3),
        );
        expect(
          fastGlobal.isAvailable,
          isTrue,
          reason: 'fastGlobal state=${fastGlobal.state}, detail=${fastGlobal.detail}, delay=${fastGlobal.delayMs}',
        );
        expect(
          slowGlobal.isAvailable,
          isTrue,
          reason: 'slowGlobal state=${slowGlobal.state}, detail=${slowGlobal.detail}, delay=${slowGlobal.delayMs}',
        );
        expect(slowGlobal.delayMs!, greaterThan(fastGlobal.delayMs!));
        expect(deadGlobal.isError, isTrue);
        expect(ctrl.mode, MihomoMode.global);
        // ignore: avoid_print
        print(
          '[LIVE T08] GLOBAL mode direct test (GLOBAL=REJECT): '
          'fast=${fastGlobal.delayMs}ms, slow=${slowGlobal.delayMs}ms, dead=${deadGlobal.state.name}',
        );

        // 2) DIRECT mode targeting specific proxy MUST test that exact proxy!
        await ctrl.setOutboundMode(MihomoMode.direct);
        final slowDirect = await ctrl.testSingleDelay(
          '🇺🇸 Slow-Local',
          testUrl: testUrl,
          timeout: const Duration(seconds: 3),
        );
        expect(slowDirect.isAvailable, isTrue);
        expect(slowDirect.delayMs!, greaterThanOrEqualTo(100));
        expect(ctrl.mode, MihomoMode.direct);
        // ignore: avoid_print
        print('[LIVE T08] DIRECT mode specific-node test: slow=${slowDirect.delayMs}ms');

        // 3) RULE mode group test + nested chain inspection
        await ctrl.setOutboundMode(MihomoMode.rule);
        final nestedChain = ctrl.resolveChain('主选择');
        expect(nestedChain.chain, ['主选择', '嵌套组', '🇺🇸 Slow-Local']);
        expect(nestedChain.hasCycle, isFalse);

        await ctrl.testGroupDelays(
          '嵌套组',
          testUrl: testUrl,
          timeout: const Duration(seconds: 3),
          concurrency: 2,
        );
        expect(ctrl.delayResults['🇯🇵 Fast-Local']?.isAvailable, isTrue);
        expect(ctrl.delayResults['🇺🇸 Slow-Local']?.isAvailable, isTrue);
        expect(ctrl.delayResults['Dead-Local']?.isError, isTrue);
        // Default manual mode: nested group MUST stay on Slow-Local!
        expect(ctrl.proxies['嵌套组']?.now, '🇺🇸 Slow-Local');
        // ignore: avoid_print
        print(
          '[LIVE T08] RULE mode group test (嵌套组): '
          'fast=${ctrl.delayResults['🇯🇵 Fast-Local']?.delayMs}ms, '
          'slow=${ctrl.delayResults['🇺🇸 Slow-Local']?.delayMs}ms, '
          'dead=${ctrl.delayResults['Dead-Local']?.state.name}',
        );

        // 4) Real Provider listing, update & health check
        await ctrl.refreshProviders();
        expect(ctrl.providers.any((p) => p.name == 'local-provider'), isTrue);
        expect(await ctrl.updateProvider('local-provider'), isTrue);
        await ctrl.testBatchDelays(
          ['Provider-Fast', 'Provider-Slow'],
          testUrl: testUrl,
          timeout: const Duration(seconds: 3),
          concurrency: 2,
        );
        expect(ctrl.delayResults['Provider-Fast']?.isAvailable, isTrue);
        expect(ctrl.delayResults['Provider-Slow']?.isAvailable, isTrue);
        // ignore: avoid_print
        print(
          '[LIVE T08] Provider health check: '
          'Provider-Fast=${ctrl.delayResults['Provider-Fast']?.delayMs}ms, '
          'Provider-Slow=${ctrl.delayResults['Provider-Slow']?.delayMs}ms',
        );

        // 5) Real connection close/reset RPC succeeds
        await backend.resetConnections();
        await backend.closeAllConnections();

        // 6) Respects config-defined auto groups (URLTest / Fallback)
        expect(await ctrl.selectNode(groupName: '自动测速组', proxyName: '🇺🇸 Slow-Local'), isFalse);
        expect(await ctrl.selectNode(groupName: '故障转移组', proxyName: 'Dead-Local'), isFalse);

        // 7) Real outbound check through local proxy rejects fake region (NEVER trusts 🇯🇵 Emoji!)
        await ctrl.selectNode(groupName: '嵌套组', proxyName: '🇯🇵 Fast-Local');
        expect(sm.displayedRegionCode, isNot('JP'));
        // ignore: avoid_print
        print(
          '[LIVE T08] Non-Emoji guard: node="🇯🇵 Fast-Local", '
          'globeRegion="${sm.displayedRegionCode}", phase=${ctrl.phase.name}',
        );
      } finally {
        await ctrl.stopCore(reprobeDirectAfterStop: false);
        ctrl.dispose();
        sm.dispose();
        backend.dispose();
        await Future.wait([
          fastProxy.close(),
          slowProxy.close(),
          deadProxy.close(),
          http204.close(force: true),
        ]);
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
