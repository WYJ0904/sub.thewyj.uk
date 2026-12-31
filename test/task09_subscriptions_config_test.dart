import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/script_sandbox.dart';
import 'package:thewyj_ui_prototype/core/share_link_codec.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/substore_engine.dart';
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:thewyj_ui_prototype/emoji/region_registry.dart';
import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/screens/rules_list.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/widgets/qr_code_widget.dart';

const String _validSampleYaml = '''
# 用户原始注释必须保留
mixed-port: 17890
allow-lan: false
mode: rule
x-custom-vendor: keep-me-123
experimental:
  quic-go-disable-gso: true
proxies:
  - name: "🇭🇰 HK-01"
    type: ss
    server: 198.51.100.1
    port: 8388
    cipher: aes-256-gcm
    password: demo-password-only
    x-proxy-extra: preserved
  - name: "🇹🇼 TW-01"
    type: trojan
    server: 198.51.100.2
    port: 443
    password: demo-trojan-password
    sni: tw.example.test
  - name: "剩余流量：12.3 GB"
    type: http
    server: 198.51.100.3
    port: 8080
proxy-groups:
  - name: "Proxy"
    type: select
    proxies:
      - "🇭🇰 HK-01"
      - "🇹🇼 TW-01"
      - DIRECT
    x-group-meta: keep
rule-providers:
  demo-domains:
    type: inline
    behavior: domain
    payload:
      - "+.example.test"
rules:
  - DOMAIN-SUFFIX,example.test,DIRECT
  - MATCH,Proxy
''';

void main() {
  group('Subscription-Userinfo honest parsing', () {
    test('parses complete case-insensitive unordered header accurately', () {
      final info = SubscriptionUserinfo.parseHeader(
        'Expire=1900000000; TOTAL=10737418240; download=2147483648; upload=1073741824',
      );
      expect(info.uploadBytes, 1073741824);
      expect(info.downloadBytes, 2147483648);
      expect(info.totalBytes, 10737418240);
      expect(info.expireEpochSeconds, 1900000000);
      expect(info.hasExactUsed, isTrue);
      expect(info.usedBytes, 3221225472);
      expect(info.remainingBytes, 7516192768);
      expect(info.usageRatio, closeTo(0.3, 0.001));
      expect(info.isExpired, isFalse);
    });

    test('missing header or missing fields explicitly stay null / 未知', () {
      final empty = SubscriptionUserinfo.parseHeader(null);
      expect(empty.hasAnyData, isFalse);
      expect(empty.usedDisplay, '未知');
      expect(empty.totalDisplay, '未知');
      expect(empty.remainingDisplay, '未知');
      expect(empty.expireDisplay, '未知');
      expect(empty.usageRatio, isNull);

      final partial = SubscriptionUserinfo.parseHeader('upload=1024; expire=0');
      expect(partial.uploadBytes, 1024);
      expect(partial.downloadBytes, isNull);
      expect(partial.totalBytes, isNull);
      expect(partial.expireEpochSeconds, isNull);
      expect(partial.remainingDisplay, '未知');
      expect(partial.totalDisplay, '未知');
      expect(partial.expireDisplay, '未知');
      expect(partial.usedDisplay, contains('部分已知'));
    });

    test('detects expired subscription timestamp cleanly', () {
      final expired = SubscriptionUserinfo.parseHeader('upload=100; download=200; total=1000; expire=1577836800');
      expect(expired.isExpired, isTrue);
      expect(expired.expireDisplayWithStatus, contains('已到期'));
    });
  });

  group('Controlled HTTP subscription server tests', () {
    late HttpServer server;
    late Directory tempDir;
    late ProfileManager pm;
    String nextBody = _validSampleYaml;
    int nextStatus = 200;
    String? nextUserinfo = 'upload=1048576; download=2097152; total=1073741824; expire=1900000000';
    Duration nextDelay = Duration.zero;
    String lastUserAgent = '';

    late HttpOverrides? prevOverrides;

    setUp(() async {
      prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      tempDir = await Directory.systemTemp.createTemp('thewyj_t09_sub_');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        lastUserAgent = req.headers.value(HttpHeaders.userAgentHeader) ?? '';
        if (nextDelay > Duration.zero) {
          await Future<void>.delayed(nextDelay);
        }
        req.response.statusCode = nextStatus;
        if (nextUserinfo != null) {
          req.response.headers.set('Subscription-Userinfo', nextUserinfo!);
        }
        req.response.headers.set('Content-Disposition', 'attachment; filename="ControlledSub.yaml"');
        req.response.write(nextBody);
        await req.response.close();
      });
      pm = ProfileManager(storageDir: tempDir.path, enableAutoUpdateTimer: false);
      await pm.initialize();
    });

    tearDown(() async {
      pm.dispose();
      await server.close(force: true);
      HttpOverrides.global = prevOverrides;
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    test('normal import, missing userinfo, failure preservation, timeout, invalid YAML, empty body', () async {
      final url = 'http://127.0.0.1:${server.port}/sub';

      // 1) Normal import with real Subscription-Userinfo
      final sub = await pm.importFromUrl(url: url, timeoutSeconds: 3);
      expect(sub.name, 'ControlledSub');
      expect(sub.proxyCount, 3);
      expect(sub.groupCount, 1);
      expect(sub.ruleCount, 2);
      expect(sub.userinfo.totalBytes, 1073741824);
      expect(sub.unknownTopLevelKeys, containsAll(['x-custom-vendor']));
      expect(lastUserAgent, SubscriptionProfile.defaultUserAgent);

      // 2) HTTP 503 preserves previous working YAML
      nextStatus = 503;
      nextBody = 'Service Unavailable';
      final err503 = await pm.updateSubscription(sub.id);
      expect(err503.success, isFalse);
      final after503 = pm.getProfileById(sub.id)!;
      expect(after503.lastUpdateSucceeded, isFalse);
      expect(after503.lastError, contains('已保留原有可用配置'));
      expect(await pm.readProfileYaml(sub.id), _validSampleYaml.trim());

      // 3) Timeout preserves previous working YAML
      nextStatus = 200;
      nextBody = _validSampleYaml;
      nextDelay = const Duration(seconds: 5);
      final errTimeout = await pm.updateSubscription(sub.id);
      expect(errTimeout.success, isFalse);
      expect(pm.getProfileById(sub.id)!.lastError, contains('超时'));
      expect(await pm.readProfileYaml(sub.id), _validSampleYaml.trim());

      // 4) Invalid YAML rejected & preserves previous working YAML
      nextDelay = Duration.zero;
      nextBody = 'proxies:\n\t- broken: [unclosed';
      final errInvalid = await pm.updateSubscription(sub.id);
      expect(errInvalid.success, isFalse);
      expect(await pm.readProfileYaml(sub.id), _validSampleYaml.trim());

      // 5) Empty response rejected & preserves previous working YAML
      nextBody = '   \n  ';
      final errEmpty = await pm.updateSubscription(sub.id);
      expect(errEmpty.success, isFalse);
      expect(await pm.readProfileYaml(sub.id), _validSampleYaml.trim());

      // 6) Recovery update with NO Subscription-Userinfo header shows 未知 honestly
      nextUserinfo = null;
      nextBody = _validSampleYaml.replaceAll('HK-01', 'HK-01-Updated');
      final okRecover = await pm.updateSubscription(sub.id);
      expect(okRecover.success, isTrue);
      final recovered = pm.getProfileById(sub.id)!;
      expect(recovered.lastUpdateSucceeded, isTrue);
      expect(recovered.userinfo.hasAnyData, isFalse);
      expect(recovered.userinfo.totalDisplay, '未知');
      expect(recovered.userinfo.expireDisplay, '未知');
      expect(await pm.readProfileYaml(sub.id), contains('HK-01-Updated'));
      // Backup was automatically created before overwriting!
      expect(pm.backupsForProfile(sub.id).isNotEmpty, isTrue);
    });

    test('multi-profile lifecycle: duplicate, edit, switch, delete, Base64 URI import', () async {
      final links = [
        'ss://YWVzLTI1Ni1nY206ZGVtby1wYXNz@198.51.100.10:8388#HK-Link',
        'trojan://demo-pass@198.51.100.11:443?sni=sg.example.test#SG-Link',
      ].join('\n');
      nextBody = base64Encode(utf8.encode(links));
      nextUserinfo = null;
      nextStatus = 200;

      final p1 = await pm.importFromUrl(
        url: 'http://127.0.0.1:${server.port}/b64',
        name: 'B64-Sub',
      );
      expect(p1.proxyCount, 2);

      final p2 = await pm.duplicateProfile(p1.id);
      expect(p2, isNotNull);
      await pm.editProfileMetadata(id: p2!.id, name: 'B64-Copy', autoUpdate: true, updateIntervalMinutes: 120);
      expect(pm.getProfileById(p2.id)!.name, 'B64-Copy');
      await pm.setActiveProfile(p2.id);
      expect(pm.activeProfileId, p2.id);

      await pm.deleteProfile(p1.id);
      expect(pm.profiles.length, 1);
      expect(pm.activeProfileId, p2.id);
    });
  });

  group('Lossless YAML editor, validation, overrides, script security & rollback', () {
    test('preserves comments, unknown fields, and catches tab/cycle/syntax errors', () {
      final okVal = validateMihomoYaml(_validSampleYaml);
      expect(okVal.isValid, isTrue);
      expect(okVal.unknownTopLevelKeys, contains('x-custom-vendor'));

      final edited = LosslessYamlConfigEditor.replaceRules(
        _validSampleYaml,
        ['DOMAIN,added.example.test,DIRECT', 'MATCH,Proxy'],
      );
      expect(edited, contains('# 用户原始注释必须保留'));
      expect(edited, contains('x-custom-vendor: keep-me-123'));
      expect(edited, contains('x-proxy-extra: preserved'));
      expect(edited, contains('x-group-meta: keep'));

      final diff = computeConfigDiff(_validSampleYaml, edited);
      expect(diff.hasChanges, isTrue);
      expect(diff.preservedUnknownKeys, contains('x-custom-vendor'));
      expect(diff.droppedUnknownKeys, isEmpty);

      final tabErr = validateMihomoYaml('proxies:\n\t- name: bad\n');
      expect(tabErr.isValid, isFalse);
      expect(tabErr.diagnostics.any((d) => d.message.contains('Tab')), isTrue);

      final cycleWarn = validateMihomoYaml('''
proxy-groups:
  - name: A
    type: select
    proxies: [B]
  - name: B
    type: select
    proxies: [A]
''');
      expect(cycleWarn.diagnostics.any((d) => d.message.contains('环路')), isTrue);
    });

    test('YAML override merge supports prepend/append/delete-keys while preserving unknown fields', () {
      final merged = LosslessYamlConfigEditor.applyYamlOverrideMerge(
        _validSampleYaml,
        '''
prepend-rules:
  - DOMAIN,top.example.test,REJECT
append-rules:
  - DOMAIN,tail.example.test,DIRECT
experimental:
  enable-http-dns: true
''',
      );
      expect(merged, contains('x-custom-vendor: keep-me-123'));
      expect(merged, contains('DOMAIN,top.example.test,REJECT'));
      expect(merged, contains('DOMAIN,tail.example.test,DIRECT'));
      expect(merged, contains('quic-go-disable-gso: true'));
      expect(merged, contains('enable-http-dns: true'));
    });

    test('untrusted JS script is blocked, trusted safe script runs, edit revokes trust, risky APIs blocked', () {
      const safeScript = '''
function main(config) {
  config.rules.unshift("DOMAIN,scripted.example.test,DIRECT");
  console.log("applied test rule");
  return config;
}
''';
      final baseMap = validateMihomoYaml(_validSampleYaml).parsedMap!;

      // Untrusted -> BLOCKED
      final blocked = ScriptSandbox.runConfigMain(
        script: safeScript,
        trustedSha256: '',
        inputConfig: baseMap,
      );
      expect(blocked.blocked, isTrue);
      expect(blocked.success, isFalse);

      // Trusted -> RUNS safely
      final hash = sha256Hex(safeScript);
      final ok = ScriptSandbox.runConfigMain(
        script: safeScript,
        trustedSha256: hash,
        inputConfig: baseMap,
      );
      expect(ok.success, isTrue);
      expect((ok.outputConfig!['rules'] as List).first, 'DOMAIN,scripted.example.test,DIRECT');

      // High-risk script -> BLOCKED even with matching hash!
      const riskyScript = 'function main(config) { fetch("https://evil.test"); return config; }';
      final riskyRes = ScriptSandbox.runConfigMain(
        script: riskyScript,
        trustedSha256: sha256Hex(riskyScript),
        inputConfig: baseMap,
      );
      expect(riskyRes.blocked, isTrue);
      expect(riskyRes.risks.isNotEmpty, isTrue);
    });

    test('ProfileManager editing script revokes trust & backup restore works', () async {
      final dir = await Directory.systemTemp.createTemp('thewyj_t09_ov_');
      final pm = ProfileManager(storageDir: dir.path, enableAutoUpdateTimer: false);
      try {
        await pm.initialize();
        final p = await pm.importFromText(text: _validSampleYaml, name: 'LocalBase');
        const script = 'function main(config) {\n  config.rules.unshift("DOMAIN,ok.test,DIRECT");\n  return config;\n}';
        final ov = await pm.addOverride(
          name: 'TestScript',
          type: ConfigOverrideType.jsScript,
          scope: ConfigOverrideScope.global,
          content: script,
          enabled: true,
        );
        // Initially untrusted -> skipped
        final c1 = await pm.compileProfile(p.id);
        expect(c1.skippedUntrustedScripts, contains('TestScript'));

        // Trust -> applied
        await pm.setScriptTrust(ov.id, trusted: true);
        final c2 = await pm.compileProfile(p.id);
        expect(c2.appliedOverrides, contains('JS: TestScript'));

        // Edit content -> trust automatically revoked!
        await pm.updateOverride(
          pm.overrides.first.copyWith(content: '$script\n// modified'),
        );
        expect(pm.overrides.first.isTrusted, isFalse);

        // Save edit + restore from backup
        final modified = _validSampleYaml.replaceAll('example.test', 'changed.test');
        final saved = await pm.saveProfileYaml(profileId: p.id, newYaml: modified);
        expect(saved.success, isTrue);
        final bak = pm.backupsForProfile(p.id).first;
        final restored = await pm.restoreBackup(bak.id);
        expect(restored.success, isTrue);
        expect(await pm.readProfileYaml(p.id), _validSampleYaml.trim());

        // GeoX local import with backup
        final srcGeo = File('${dir.path}\\sample_geo.dat');
        await srcGeo.writeAsBytes(List.filled(64, 7));
        final gRes = await pm.importLocalGeoFile(geoType: 'GEOIP', sourcePath: srcGeo.path);
        expect(gRes.success, isTrue);
        final infos = await pm.inspectGeoResources();
        expect(infos.firstWhere((e) => e.geoType == 'GEOIP').exists, isTrue);
      } finally {
        pm.dispose();
        if (dir.existsSync()) await dir.delete(recursive: true);
      }
    });
  });

  group('ShareLinkCodec & Sub-Store equivalent pipeline', () {
    test('decodes & encodes major protocols cleanly', () {
      const vless = 'vless://11111111-1111-1111-1111-111111111111@198.51.100.20:443?security=reality&sni=cdn.example.test&fp=chrome&pbk=PUBKEY&sid=01ab#JP-Reality';
      const hy2 = 'hysteria2://demo-secret@198.51.100.21:8443?sni=hy.example.test&insecure=1#SG-Hy2';
      const tuic = 'tuic://22222222-2222-2222-2222-222222222222:tuicpass@198.51.100.22:9443?congestion_control=bbr&sni=tuic.example.test#US-TUIC';
      final decoded = ShareLinkCodec.decodeText('$vless\n$hy2\n$tuic');
      expect(decoded.proxies.length, 3);
      expect(decoded.proxies[0]['type'], 'vless');
      expect(decoded.proxies[0]['reality-opts']['public-key'], 'PUBKEY');
      expect(decoded.proxies[1]['type'], 'hysteria2');
      expect(decoded.proxies[2]['type'], 'tuic');

      final encoded = ShareLinkCodec.encodeProxy(decoded.proxies[0]);
      expect(encoded, startsWith('vless://'));
      expect(encoded, contains('pbk=PUBKEY'));
    });

    test('full Sub-Store merge, filter, dedup, rename, sort, setProperty, convert pipeline', () {
      final registry = RegionRegistry.fromJsonString(jsonEncode({
        'regions': [
          {'code': 'HK', 'iso': true, 'zhCn': '香港', 'zhCnFull': '中国香港', 'zhTw': '香港', 'zhTwFull': '香港', 'en': 'Hong Kong', 'continent': 'AS', 'flagKey': 'hk', 'aliases': ['hk', '香港']},
          {'code': 'TW', 'iso': true, 'zhCn': '台湾', 'zhCnFull': '台湾', 'zhTw': '台灣', 'zhTwFull': '台灣', 'en': 'Taiwan', 'continent': 'AS', 'flagKey': 'tw', 'aliases': ['tw', '台湾']},
          {'code': 'JP', 'iso': true, 'zhCn': '日本', 'zhCnFull': '日本', 'zhTw': '日本', 'zhTwFull': '日本', 'en': 'Japan', 'continent': 'AS', 'flagKey': 'jp', 'aliases': ['jp', '日本']},
        ],
      }));

      const srcA = '''
proxies:
  - name: "香港 A1"
    type: ss
    server: 198.51.100.1
    port: 8388
    cipher: aes-128-gcm
    password: p1
  - name: "剩余流量：99 GB"
    type: http
    server: 198.51.100.2
    port: 80
  - name: "台湾 TW-Node"
    type: trojan
    server: 198.51.100.3
    port: 443
    password: p2
''';
      const srcB = '''
ss://YWVzLTEyOC1nY206cDE=@198.51.100.1:8388#HK-Dup
trojan://p3@198.51.100.4:443#JP-Edge
''';

      const recipe = SubStoreRecipe(
        id: 'r1',
        name: 'Combined',
        sources: [
          SubStoreSource(id: 's1', label: 'A', kind: SubStoreSourceKind.inlineText),
          SubStoreSource(id: 's2', label: 'B', kind: SubStoreSourceKind.inlineText),
        ],
        operators: [
          SubStoreOperatorConfig(id: 'o1', type: SubStoreOperatorType.filterUseless),
          SubStoreOperatorConfig(id: 'o2', type: SubStoreOperatorType.dedup, params: {'key': 'serverPortType'}),
          SubStoreOperatorConfig(id: 'o3', type: SubStoreOperatorType.setProperty, params: {'key': 'udp', 'value': true}),
          SubStoreOperatorConfig(id: 'o4', type: SubStoreOperatorType.renameFlag),
          SubStoreOperatorConfig(id: 'o5', type: SubStoreOperatorType.sort, params: {'mode': 'regionOrder', 'regionOrder': 'TW,HK,JP'}),
        ],
        outputFormat: SubStoreOutputFormat.clashYamlFull,
      );

      final res = SubStoreEngine.runRecipe(
        recipe: recipe,
        resolvedSourceTexts: {'s1': srcA, 's2': srcB},
        regions: registry,
      );
      expect(res.rawInputCount, 5);
      expect(res.proxies.length, 3); // useless + duplicate removed
      expect(res.proxies.every((p) => p['udp'] == true), isTrue);
      expect(res.proxies.first['name'], contains('TW'));
      expect(res.outputText, contains('proxy-groups:'));

      // Check all other output formats render cleanly
      expect(SubStoreEngine.formatOutput(proxies: res.proxies, format: SubStoreOutputFormat.clashProxiesOnly), contains('proxies:'));
      expect(SubStoreEngine.formatOutput(proxies: res.proxies, format: SubStoreOutputFormat.uriList), contains('://'));
      expect(SubStoreEngine.formatOutput(proxies: res.proxies, format: SubStoreOutputFormat.base64Uri).isNotEmpty, isTrue);
      expect(jsonDecode(SubStoreEngine.formatOutput(proxies: res.proxies, format: SubStoreOutputFormat.json)), isA<List>());
    });
  });

  group('Task 09 UI & responsive layout verification', () {
    testWidgets('RealSubscriptionsScreen, RealRulesScreen, RealOverridesScreen render cleanly on desktop & mobile', (tester) async {
      late Directory dir;
      late ProfileManager pm;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('thewyj_t09_ui_');
        pm = ProfileManager(storageDir: dir.path, enableAutoUpdateTimer: false);
        await pm.initialize();
        await pm.importFromText(text: _validSampleYaml, name: 'UI-Test-Sub');
        await pm.addOverride(
          name: 'UI-Script',
          type: ConfigOverrideType.jsScript,
          scope: ConfigOverrideScope.global,
          content: 'function main(config) { return config; }',
        );
      });

      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        initialUiMode: UiMode.pro,
        preferencesStore: InMemoryUiPreferencesStore(),
        profileManager: pm,
        isolatedCoreConfig: IsolatedCoreConfig(homeDir: dir.path),
      );
      addTearDown(() async {
        // Properly unmount widgets and await all in-flight real disk I/O
        // before deleting temp dir — NO swallowed exceptions.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          await pm.waitForIdle().timeout(const Duration(seconds: 10));
          if (dir.existsSync()) {
            expect(dir.parent.path, Directory.systemTemp.path);
            expect(dir.uri.pathSegments.where((s) => s.isNotEmpty).last,
                startsWith('thewyj_t09_ui_'));
            await dir.delete(recursive: true);
            expect(dir.existsSync(), isFalse);
          }
        });
      });

      // Reading the profile and capturing its disk version each cross the
      // real I/O queue. Interleave real time with FakeAsync microtasks until
      // both complete. A settled animation alone is not a loaded document.
      Future<void> openRules() async {
        state.setTab(NavTab.rules);
        await tester.pump();
        final page = find.byType(RulesList);
        final deadline = Stopwatch()..start();
        while (page.evaluate().isEmpty || tester.widget<RulesList>(page).loading) {
          if (deadline.elapsed > const Duration(seconds: 10)) {
            fail('Rules did not finish loading before navigation');
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 12)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        final loaded = tester.widget<RulesList>(page);
        expect(loaded.failed, isFalse);
        expect(loaded.profile?.id, pm.activeProfileId);
        expect(loaded.rules, isNotEmpty);
      }

      // Desktop 1280x760
      tester.view.physicalSize = const Size(1280, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      state.setTab(NavTab.subscriptions);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('UI-Test-Sub'), findsOneWidget);
      expect(find.textContaining('未知'), findsWidgets);

      await openRules();
      expect(find.text('规则管理'), findsOneWidget);
      expect(find.text('保存规则'), findsOneWidget);
      expect(find.text('新增规则'), findsOneWidget);

      state.setTab(NavTab.overrides);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('UI-Script'), findsOneWidget);
      expect(find.textContaining('未信任'), findsWidgets);

      // Mobile narrow 360x780 check (zero overflow!)
      tester.view.physicalSize = const Size(360, 780);
      state.setTab(NavTab.subscriptions);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);

      await openRules();
      expect(tester.takeException(), isNull);

      state.setTab(NavTab.overrides);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);

      // QR widget offline render check
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: QrCodeView(data: 'https://example.test/sub'))));
      await tester.pump();
      expect(find.byType(QrCodeView), findsOneWidget);
    });
  });
}
