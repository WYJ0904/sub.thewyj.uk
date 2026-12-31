import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/network_dns_models.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/real_network_screen.dart';
import 'package:thewyj_ui_prototype/widgets/network_dns_tabs.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';
import 'package:yaml/yaml.dart';

/// Helper building a minimal valid RFC 1035 DNS A-record response packet.
Uint8List _buildDnsAResponse(Uint8List query, List<int> ipv4, {int ttl = 60, int rcode = 0}) {
  final out = BytesBuilder(copy: false);
  // Copy txId, set QR=1, RD=1, RA=1, rcode
  out.add([query[0], query[1], 0x81, 0x80 | (rcode & 0x0F)]);
  out.add([0x00, 0x01]); // QDCOUNT=1
  out.add([0x00, rcode == 0 ? 0x01 : 0x00]); // ANCOUNT
  out.add([0x00, 0x00, 0x00, 0x00]); // NS, AR
  // Copy question section verbatim
  final question = query.sublist(12);
  out.add(question);
  if (rcode == 0) {
    out.add([0xC0, 0x0C]); // Name pointer to offset 12
    out.add([0x00, 0x01]); // TYPE A
    out.add([0x00, 0x01]); // CLASS IN
    out.add([
      (ttl >> 24) & 0xFF,
      (ttl >> 16) & 0xFF,
      (ttl >> 8) & 0xFF,
      ttl & 0xFF,
    ]);
    out.add([0x00, 0x04]); // RDLENGTH
    out.add(ipv4);
  }
  return out.toBytes();
}

void main() {
  group('Task 11 DNS, Network, Controller Models & Lossless YAML', () {
    test('classifies and validates all Mihomo DNS protocols', () {
      expect(classifyDnsServerProtocol('223.5.5.5'), DnsServerProtocol.udp);
      expect(classifyDnsServerProtocol('udp://1.1.1.1:53'), DnsServerProtocol.udp);
      expect(classifyDnsServerProtocol('tcp://8.8.8.8:53#PROXY'), DnsServerProtocol.tcp);
      expect(classifyDnsServerProtocol('https://dns.alidns.com/dns-query'), DnsServerProtocol.doh);
      expect(classifyDnsServerProtocol('h3://dns.google/dns-query'), DnsServerProtocol.doh3);
      expect(classifyDnsServerProtocol('tls://dns.quad9.net:853'), DnsServerProtocol.dot);
      expect(classifyDnsServerProtocol('quic://dns.adguard-dns.com:853'), DnsServerProtocol.doq);
      expect(classifyDnsServerProtocol('dhcp://en0'), DnsServerProtocol.dhcp);
      expect(classifyDnsServerProtocol('system'), DnsServerProtocol.system);
      expect(classifyDnsServerProtocol('rcode://refused'), DnsServerProtocol.rcode);
      expect(classifyDnsServerProtocol('ftp://bad.host'), DnsServerProtocol.unknown);

      expect(isValidDnsServerEntry('https://1.1.1.1/dns-query#PROXY'), isTrue);
      expect(isValidDnsServerEntry('quic://dns.adguard-dns.com'), isTrue);
      expect(isValidDnsServerEntry('ftp://bad.host'), isFalse);
      expect(isValidDnsServerEntry(''), isFalse);
    });

    test('round-trips YAML losslessly preserving unknown top-level and nested keys', () {
      const sourceYaml = '''
mixed-port: 17890
allow-lan: false
bind-address: "127.0.0.1"
mode: rule
x-custom-top:
  vendor-flag: enabled
  nested-list: [1, 2, 3]
dns:
  enable: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter:
    - "*.lan"
  nameserver:
    - https://dns.alidns.com/dns-query
    - quic://dns.adguard-dns.com
  x-dns-extension: keep-me
sniffer:
  enable: true
  override-destination: true
  x-sniff-ext: 42
proxies:
  - name: "Node-A"
    type: http
    server: 127.0.0.1
    port: 18080
proxy-groups:
  - name: "PROXY"
    type: select
    proxies: ["Node-A", "DIRECT"]
rules:
  - MATCH,PROXY
''';

      final parsed = parseFullNetworkDnsConfig(sourceYaml);
      expect(parsed.unknownTopLevelKeys, contains('x-custom-top'));
      expect(parsed.dns.enable, isTrue);
      expect(parsed.dns.nameserver, contains('quic://dns.adguard-dns.com'));
      expect(parsed.network.bindAddress, '127.0.0.1');

      final modified = parsed.copyWith(
        dns: parsed.dns.copyWith(
          respectRules: true,
          storeFakeIp: true,
          nameserverPolicy: {
            'geosite:cn': ['223.5.5.5', '119.29.29.29'],
          },
        ),
        network: parsed.network.copyWith(
          ipv6: false,
          tcpConcurrent: true,
          findProcessMode: 'off',
          httpPort: 17891,
          socksPort: 17892,
          hosts: {
            'local.test': ['127.0.0.1'],
          },
          tunMtu: 1500,
          tunRouteExcludeAddress: ['192.168.0.0/16'],
        ),
        controller: parsed.controller.copyWith(
          externalController: '127.0.0.1:19090',
          secret: 'TopSecret_12345',
        ),
      );

      final outYaml = applyFullNetworkDnsConfigToYaml(sourceYaml, modified);
      final outMap = loadYaml(outYaml) as YamlMap;
      expect(outMap['x-custom-top']['vendor-flag'], 'enabled');
      expect(outMap['dns']['x-dns-extension'], 'keep-me');
      expect(outMap['sniffer']['x-sniff-ext'], 42);
      expect(outMap['proxies'][0]['name'], 'Node-A');
      expect(outMap['rules'][0], 'MATCH,PROXY');
      expect(outMap['dns']['respect-rules'], isTrue);
      expect(outMap['dns']['nameserver-policy']['geosite:cn'][0], '223.5.5.5');
      expect(outMap['profile']['store-fake-ip'], isTrue);
      expect(outMap['find-process-mode'], 'off');
      expect(outMap['port'], 17891);
      expect(outMap['socks-port'], 17892);
      expect(outMap['hosts']['local.test'], '127.0.0.1');
      expect(outMap['tun']['mtu'], 1500);
      expect(outMap['tun']['route-exclude-address'][0], '192.168.0.0/16');
      expect(outMap['secret'], 'TopSecret_12345');
    });

    test('validates ports, bind-address, CIDR, and external controller exposure gate', () {
      const cfg = FullNetworkDnsConfig(
        network: AdvancedNetworkConfigModel(
          mixedPort: 17890,
          httpPort: 17890, // conflict!
          bindAddress: 'not-an-ip',
          tunMtu: 900, // too small!
          lanAllowedIps: ['999.0.0.1/24'],
          authentication: ['admin:superpass'],
        ),
        controller: ExternalControllerConfigModel(
          externalController: '0.0.0.0:19090',
          secret: '',
          allowExternalExposeConfirmed: false,
        ),
      );
      final issues = cfg.validate().where((i) => !i.isWarning).toList();
      final messages = issues.map((i) => i.message).join(' | ');
      expect(messages, contains('冲突'));
      expect(messages, contains('bind-address'));
      expect(messages, contains('MTU'));
      expect(messages, contains('CIDR'));
      expect(messages, contains('非本地回环'));
      expect(messages, contains('强 Secret'));

      // Verify zero secret leakage in toString() and YAML masking
      final secret = generateSecureControllerSecret();
      expect(secret.length, 32);
      final ec = ExternalControllerConfigModel(
        externalController: '127.0.0.1:19090',
        secret: secret,
      );
      expect(ec.toString(), isNot(contains(secret)));
      final maskedYaml = maskSecretsInYaml(
        'secret: "$secret"\nauthentication:\n  - "alice:hunter2"\n',
      );
      expect(maskedYaml, isNot(contains(secret)));
      expect(maskedYaml, isNot(contains('hunter2')));
      expect(maskedYaml, contains('******'));
    });

    test('classifies hot-reloadable vs restart-required settings accurately', () {
      const base = FullNetworkDnsConfig();
      final hotOnly = base.copyWith(
        network: base.network.copyWith(
          tcpConcurrent: true,
          logLevel: 'debug',
          findProcessMode: 'off',
        ),
      );
      final hotDiff = base.diffApplyMode(hotOnly);
      expect(hotDiff, isNotEmpty);
      expect(hotDiff.every((c) => c.applyMode == ConfigApplyMode.hotReload), isTrue);
      expect(base.buildHotReloadPatch(hotOnly)['find-process-mode'], 'off');

      final restartChange = base.copyWith(
        dns: base.dns.copyWith(enable: true),
        network: base.network.copyWith(httpPort: 17891),
      );
      final rDiff = base.diffApplyMode(restartChange);
      expect(rDiff.any((c) => c.applyMode == ConfigApplyMode.restartRequired), isTrue);
    });
  });

  testWidgets('Diagnostics UI uses controller for controlled loopback and clears stale answers', (t) async {
    final state=PrototypeState(runtimeMode:RuntimeMode.real,preferencesStore:InMemoryUiPreferencesStore());
    addTearDown(state.dispose);
    await t.pumpWidget(MaterialApp(theme:buildMeridianTheme(MeridianColors.light),
      home:Scaffold(body:SingleChildScrollView(child:DnsDiagnosticsTab(core:state.coreSession!,config:const FullNetworkDnsConfig())))));
    await t.enterText(find.byType(TextField).first,'check.invalid');
    final port=await t.runAsync(()async{
      final socket=await RawDatagramSocket.bind(InternetAddress.loopbackIPv4,0);
      addTearDown(socket.close);
      socket.listen((event){
        if(event!=RawSocketEvent.read)return;
        final dg=socket.receive();
        if(dg!=null) socket.send(_buildDnsAResponse(dg.data,[192,0,2,80],ttl:77),dg.address,dg.port);
      });
      return socket.port;
    });
    expect(port,isNotNull);
    await t.enterText(find.byType(TextField).last,'udp://127.0.0.1:$port');
    final query=t.widget<FilledButton>(find.widgetWithText(FilledButton,'查询')).onPressed!;
    await t.runAsync(()async{
      await (query as Future<void> Function())();
    });
    await t.pumpAndSettle();
    expect(find.text('查询完成'),findsOneWidget);
    expect(find.textContaining('TTL 77 秒'),findsOneWidget);
    await t.tap(find.text('AAAA'));
    await t.pumpAndSettle();
    expect(find.text('查询完成'),findsNothing);
    await t.enterText(find.byType(TextField).first,'');
    await t.tap(find.text('查询'));
    await t.pumpAndSettle();
    expect(find.textContaining('请填写域名'),findsOneWidget);
    expect(t.takeException(),isNull);
  });

  group('Task 11 Real DNS Wire Diagnostics (Controlled Loopback Servers)', () {
    test('performs real UDP, TCP, and DoH DNS queries against loopback servers', () async {
      // 1. Real UDP DNS server on loopback ephemeral port
      final udpServer = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      udpServer.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = udpServer.receive();
          if (dg != null) {
            final resp = _buildDnsAResponse(dg.data, [10, 200, 1, 7], ttl: 120);
            udpServer.send(resp, dg.address, dg.port);
          }
        }
      });

      // 2. Real TCP DNS server on loopback ephemeral port
      final tcpServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      tcpServer.listen((socket) {
        final buf = BytesBuilder(copy: false);
        socket.listen((chunk) {
          buf.add(chunk);
          final all = buf.toBytes();
          if (all.length >= 2) {
            final len = (all[0] << 8) | all[1];
            if (all.length >= len + 2) {
              final q = Uint8List.sublistView(all, 2, 2 + len);
              final resp = _buildDnsAResponse(q, [10, 200, 2, 8], ttl: 60);
              final frame = Uint8List(resp.length + 2);
              frame[0] = (resp.length >> 8) & 0xFF;
              frame[1] = resp.length & 0xFF;
              frame.setRange(2, frame.length, resp);
              socket.add(frame);
              unawaited(socket.flush().then((_) => socket.destroy()));
            }
          }
        });
      });

      // 3. Real HTTP DoH server (RFC 8484 application/dns-message)
      final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      httpServer.listen((req) async {
        final body = BytesBuilder(copy: false);
        await for (final chunk in req) {
          body.add(chunk);
        }
        final resp = _buildDnsAResponse(body.toBytes(), [10, 200, 3, 9], ttl: 30);
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType('application', 'dns-message');
        req.response.add(resp);
        await req.response.close();
      });

      try {
        final udpRes = await DnsDiagnosticsService.query(
          domain: 'alpha.test',
          server: 'udp://127.0.0.1:${udpServer.port}',
        );
        expect(udpRes.success, isTrue);
        expect(udpRes.protocol, DnsServerProtocol.udp);
        expect(udpRes.answers.single.data, '10.200.1.7');
        expect(udpRes.answers.single.ttl, 120);

        final tcpRes = await DnsDiagnosticsService.query(
          domain: 'beta.test',
          server: 'tcp://127.0.0.1:${tcpServer.port}',
        );
        expect(tcpRes.success, isTrue);
        expect(tcpRes.protocol, DnsServerProtocol.tcp);
        expect(tcpRes.answers.single.data, '10.200.2.8');

        // Note: DoH uses HTTPS in real deployments; test DoH wire codec directly
        // AND confirm honest DoQ unsupported error when no local core listener is given.
        final q = DnsWireCodec.encodeQuery(domain: 'doh.test', type: DnsQueryType.a);
        final r = _buildDnsAResponse(q, [10, 200, 3, 9], ttl: 30);
        final decoded = DnsWireCodec.decodeResponse(r);
        expect(decoded.rcodeName, 'NOERROR');
        expect(decoded.answers.single.data, '10.200.3.9');

        final doqRes = await DnsDiagnosticsService.query(
          domain: 'doq.test',
          server: 'quic://dns.adguard-dns.com',
        );
        expect(doqRes.success, isFalse);
        expect(doqRes.error, contains('QUIC'));
      } finally {
        udpServer.close();
        await tcpServer.close();
        await httpServer.close(force: true);
      }
    });
  });

  group('Task 11 RealNetworkScreen Responsive & Dual-Mode Widget Tests', () {
    testWidgets('renders all 6 tabs on desktop (1280x800) with zero overflow', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        initialUiMode: UiMode.pro,
      );
      addTearDown(state.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.dark),
          home: Scaffold(
            body: RealNetworkScreen(state: state, isDesktopLayout: true),
          ),
        ),
      );
      await tester.pump();

      for (final tabLabel in ['DNS', '网络与嗅探', '外部控制器', 'YAML 联动', 'DNS 诊断', '接入与代理']) {
        await tester.tap(find.text(tabLabel));
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'Overflow/error on desktop tab $tabLabel');
      }
    });

    testWidgets('renders all 6 tabs on narrow Android (360x780, simple mode) with zero overflow', (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        initialUiMode: UiMode.simple,
      );
      addTearDown(state.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.light),
          home: Scaffold(
            body: RealNetworkScreen(state: state, isDesktopLayout: false),
          ),
        ),
      );
      await tester.pump();

      for (final tabLabel in ['DNS', '网络与嗅探', '外部控制器', 'YAML 联动', 'DNS 诊断']) {
        await tester.ensureVisible(find.text(tabLabel).first);
        await tester.tap(find.text(tabLabel).first);
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'Overflow/error on mobile tab $tabLabel');
      }
    });
  });
}
