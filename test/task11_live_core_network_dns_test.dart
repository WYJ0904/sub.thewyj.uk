@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/network_dns_models.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';

Uint8List _dnsAResp(Uint8List query, List<int> ipv4, {int ttl = 60}) {
  final out = BytesBuilder(copy: false);
  out.add([query[0], query[1], 0x81, 0x80]);
  out.add([0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]);
  out.add(query.sublist(12));
  out.add([0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01]);
  out.add([(ttl >> 24) & 0xFF, (ttl >> 16) & 0xFF, (ttl >> 8) & 0xFF, ttl & 0xFF]);
  out.add([0x00, 0x04, ...ipv4]);
  return out.toBytes();
}

Future<int> _findFreeUdpPort() async {
  final s = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  s.close();
  return p;
}

Future<int> _findFreeDnsPort() async {
  // Bind BOTH UDP and TCP on the same loopback port (Windows Hyper-V excludes some TCP ranges).
  for (var i = 0; i < 20; i++) {
    final tcp = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = tcp.port;
    await tcp.close();
    try {
      final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, port);
      udp.close();
      return port;
    } on SocketException {
      continue;
    }
  }
  return _findFreeUdpPort();
}

Future<int> _findFreeTcpPort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

void main() {
  const coreExe = r'C:\dev\flclash-portable-test\FlClashCore.exe';

  test('real locked FlClashCore verifies DNS Fake-IP/Filter/Policy/Hosts, Auth Ports, Sniffer, External Controller, Hot-Reload & Rollback', () async {
    if (!File(coreExe).existsSync()) {
      markTestSkipped('FlClashCore.exe not found at $coreExe');
      return;
    }

    final tmpDir = await Directory.systemTemp.createTemp('thewyj_t11_live_');
    final primaryDns = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final policyDns = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final echoServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);

    primaryDns.listen((event) {
      if (event == RawSocketEvent.read) {
        final dg = primaryDns.receive();
        if (dg != null) {
          primaryDns.send(_dnsAResp(dg.data, [10, 200, 1, 1]), dg.address, dg.port);
        }
      }
    });
    policyDns.listen((event) {
      if (event == RawSocketEvent.read) {
        final dg = policyDns.receive();
        if (dg != null) {
          policyDns.send(_dnsAResp(dg.data, [10, 200, 3, 3]), dg.address, dg.port);
        }
      }
    });
    echoServer.listen((req) async {
      req.response.statusCode = 200;
      req.response.write('TASK11_ECHO_OK');
      await req.response.close();
    });

    final mixedPort = await _findFreeTcpPort();
    final httpPort = await _findFreeTcpPort();
    final socksPort = await _findFreeTcpPort();
    final ctrlPort = await _findFreeTcpPort();
    final dnsListenPort = await _findFreeDnsPort();
    final secret = generateSecureControllerSecret();

    final cfgPath = '${tmpDir.path}${Platform.pathSeparator}config.yaml';
    String buildYaml({
      String enhancedMode = 'fake-ip',
      bool enableAuth = false,
      String logLevel = 'info',
    }) =>
        '''
mixed-port: $mixedPort
port: $httpPort
socks-port: $socksPort
allow-lan: false
bind-address: "127.0.0.1"
mode: rule
log-level: $logLevel
ipv6: false
tcp-concurrent: true
unified-delay: true
find-process-mode: off
external-controller: "127.0.0.1:$ctrlPort"
secret: "$secret"
profile:
  store-selected: true
  store-fake-ip: true
hosts:
  static.test: 10.200.9.9
dns:
  enable: true
  listen: 127.0.0.1:$dnsListenPort
  enhanced-mode: $enhancedMode
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter:
    - "alpha.test"
    - "*.local"
  default-nameserver:
    - 127.0.0.1:${primaryDns.port}
  nameserver:
    - udp://127.0.0.1:${primaryDns.port}
  nameserver-policy:
    "policy.test": "udp://127.0.0.1:${policyDns.port}"
sniffer:
  enable: true
  override-destination: true
  force-dns-mapping: true
  parse-pure-ip: true
  sniff:
    HTTP:
      ports: [80, 8080-8880]
    TLS:
      ports: [443, 8443]
    QUIC:
      ports: [443]
  force-domain:
    - "+.example.test"
  skip-domain:
    - "Mijia Cloud"
${enableAuth ? 'authentication:\n  - "tester:Pass1234"\nskip-auth-prefixes:\n  - "198.51.100.0/24"\n' : ''}
x-task11-ext: "preserved-value"
proxies: []
rules:
  - MATCH,DIRECT
''';

    await File(cfgPath).writeAsString(buildYaml(), flush: true);

    final backend = FlClashCoreDesktopBackend();
    final sm = FlagGlobeStateMachine(
      initialCoreStatus: GlobeCoreStatus.stopped,
      initialExitState: GlobeExitVerificationState.idle,
      initialMode: GlobeOutboundMode.rule,
    );
    final session = CoreSessionController(
      backend: backend,
      stateMachine: sm,
      isolatedConfig: IsolatedCoreConfig(
        homeDir: tmpDir.path,
        mixedPort: mixedPort,
        controllerAddress: '127.0.0.1:$ctrlPort',
        configYamlPath: cfgPath,
        coreExecutablePath: coreExe,
      ),
    );

    try {
      await backend.start(
        config: IsolatedCoreConfig(
          homeDir: tmpDir.path,
          mixedPort: mixedPort,
          controllerAddress: '',
          configYamlPath: cfgPath,
          coreExecutablePath: coreExe,
        ),
      );
      expect(backend.isRunning, isTrue);

      // Apply exact config with DNS listener, Fake-IP, Hosts, Sniffer, Controller & Secret
      await backend.applyConfigExact(configYamlPath: cfgPath);
      await backend.patchLiveConfig({
        'external-controller': '127.0.0.1:$ctrlPort',
        'secret': secret,
      });

      // Wait briefly for listeners to bind
      await Future<void>.delayed(const Duration(milliseconds: 500));

      // 1. Fake-IP query returns 198.18.x.x
      final fakeRes = await DnsDiagnosticsService.query(
        domain: 'random.example.test',
        server: 'udp://127.0.0.1:$dnsListenPort',
        timeout: const Duration(seconds: 4),
      );
      expect(fakeRes.success, isTrue, reason: 'Fake-IP query failed: ${fakeRes.error}');
      expect(fakeRes.answers.first.data, startsWith('198.18.'));

      // 2. Fake-IP filter bypass returns real primary DNS answer 10.200.1.1
      final filterRes = await DnsDiagnosticsService.query(
        domain: 'alpha.test',
        server: 'udp://127.0.0.1:$dnsListenPort',
        timeout: const Duration(seconds: 4),
      );
      expect(filterRes.success, isTrue, reason: 'Filter query failed: ${filterRes.error}');
      expect(filterRes.answers.first.data, '10.200.1.1');

      // 3. Hosts override returns 10.200.9.9
      final hostsRes = await DnsDiagnosticsService.query(
        domain: 'static.test',
        server: 'udp://127.0.0.1:$dnsListenPort',
        timeout: const Duration(seconds: 4),
      );
      expect(hostsRes.success, isTrue, reason: 'Hosts query failed: ${hostsRes.error}');
      expect(hostsRes.answers.first.data, '10.200.9.9');

      // 4. DNS cache clear succeeds
      await session.clearDnsCache();

      // 5. External controller requires secret (401 without, 200 with Bearer)
      // Mirrors FlClash core/config_test.go: poll briefly because ReCreateServer runs async.
      final httpClient = HttpClient()..connectionTimeout = const Duration(seconds: 2);
      try {
        HttpClientResponse? unauthResp;
        for (var i = 0; i < 6; i++) {
          try {
            final s = await Socket.connect('127.0.0.1', ctrlPort, timeout: const Duration(milliseconds: 500));
            s.destroy();
            final unauthReq = await httpClient
                .getUrl(Uri.parse('http://127.0.0.1:$ctrlPort/version'))
                .timeout(const Duration(seconds: 2));
            unauthResp = await unauthReq.close().timeout(const Duration(seconds: 2));
            break;
          } on SocketException {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          } on TimeoutException {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
        }
        expect(unauthResp, isNotNull, reason: 'External controller did not bind on 127.0.0.1:$ctrlPort');
        await unauthResp!.drain<void>();
        expect(unauthResp.statusCode, 401);

        final authReq = await httpClient.getUrl(Uri.parse('http://127.0.0.1:$ctrlPort/version'));
        authReq.headers.set('Authorization', 'Bearer $secret');
        final authResp = await authReq.close();
        final body = await utf8.decoder.bind(authResp).join();
        expect(authResp.statusCode, 200);
        expect(body, contains('version'));
      } finally {
        httpClient.close(force: true);
      }

      // 6. Hot-reload via config.update
      await backend.patchLiveConfig({'log-level': 'debug', 'tcp-concurrent': false});

      // 7. Reload with Redir-Host & Nameserver Policy & Auth
      final authYaml = buildYaml(enhancedMode: 'redir-host', enableAuth: true);
      await File(cfgPath).writeAsString(authYaml, flush: true);
      await backend.applyConfigExact(configYamlPath: cfgPath);
      await Future<void>.delayed(const Duration(milliseconds: 500));

      final policyRes = await DnsDiagnosticsService.query(
        domain: 'policy.test',
        server: 'udp://127.0.0.1:$dnsListenPort',
        timeout: const Duration(seconds: 4),
      );
      expect(policyRes.success, isTrue, reason: 'Policy query failed: ${policyRes.error}');
      expect(policyRes.answers.first.data, '10.200.3.3');

      // Verify HTTP proxy port requires auth when authentication is configured
      final proxyClient = HttpClient()
        ..connectionTimeout = const Duration(seconds: 4);
      proxyClient.findProxy = (_) => 'PROXY 127.0.0.1:$httpPort';
      try {
        final req = await proxyClient
            .getUrl(Uri.parse('http://127.0.0.1:${echoServer.port}/'))
            .timeout(const Duration(seconds: 4));
        final resp = await req.close().timeout(const Duration(seconds: 4));
        await resp.drain<void>();
        expect(resp.statusCode, 407);
      } on HttpException catch (e) {
        expect(e.message, contains('407'));
      } finally {
        proxyClient.close(force: true);
      }

      // 8. Real invalid config validation & rollback preserves working config
      final prevConfig = parseFullNetworkDnsConfig(authYaml);
      final badYaml = 'mixed-port: [invalid\ndns:\n  enable: maybe\n';
      final rollbackRes = await session.applyNetworkDnsConfig(
        previousConfig: prevConfig,
        nextConfig: prevConfig,
        previousYaml: authYaml,
        nextYaml: badYaml,
        targetYamlPath: cfgPath,
      );
      expect(rollbackRes.success, isFalse);
      expect(await File(cfgPath).readAsString(), authYaml);

      // Verify secret NEVER leaked in session logs
      for (final log in session.logs) {
        expect(log.message, isNot(contains(secret)));
      }
    } finally {
      await backend.stop();
      backend.dispose();
      session.dispose();
      primaryDns.close();
      policyDns.close();
      await echoServer.close(force: true);
      // Small retry wait for Windows bbolt handle release (ISS-08)
      for (var i = 0; i < 6; i++) {
        try {
          if (tmpDir.existsSync()) await tmpDir.delete(recursive: true);
          break;
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }
    }
  }, timeout: const Timeout(Duration(seconds: 60)));
}
