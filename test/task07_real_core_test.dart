import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:thewyj_ui_prototype/globe/flag_globe.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/ip_lookup.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';
import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/widgets/debug_panel.dart';

class _FakeMihomoBackend implements MihomoBackend {
  final StreamController<CoreLogEntry> _logs = StreamController.broadcast();
  final StreamController<CoreLifecycleStatus> _status = StreamController.broadcast();

  bool running = false;
  int? pid = 42424;
  int mixedPort = 17890;
  MihomoMode lastMode = MihomoMode.rule;
  final List<String> probedTargets = [];
  final List<(String, String)> selectedCalls = [];
  bool failStart = false;
  Future<IpProbeOutcome> Function(String proxyName)? probeHandler;

  CoreProxiesSnapshot snapshot = const CoreProxiesSnapshot(
    groupNames: ['出口选择', 'GLOBAL'],
    items: {
      '出口选择': CoreProxyItem(
        name: '出口选择',
        type: 'Selector',
        now: 'DIRECT',
        all: ['DIRECT', 'REJECT', 'Node-A', 'Node-B', 'Node-C'],
      ),
      'GLOBAL': CoreProxyItem(
        name: 'GLOBAL',
        type: 'Selector',
        now: 'DIRECT',
        all: ['DIRECT', 'REJECT'],
        hidden: true,
      ),
      'DIRECT': CoreProxyItem(name: 'DIRECT', type: 'Direct'),
      'REJECT': CoreProxyItem(name: 'REJECT', type: 'Reject'),
      'Node-A': CoreProxyItem(name: 'Node-A', type: 'Shadowsocks'),
      'Node-B': CoreProxyItem(name: 'Node-B', type: 'Trojan'),
      'Node-C': CoreProxyItem(name: 'Node-C', type: 'Vmess'),
    },
  );

  @override
  bool get isSupported => true;

  @override
  bool get isRunning => running;

  @override
  int? get corePid => running ? pid : null;

  @override
  String? get activeHomeDir => r'C:\isolated\task07';

  @override
  String? get activeConfigPath => r'C:\isolated\task07\config.yaml';

  @override
  int get activeMixedPort => mixedPort;

  @override
  Stream<CoreLogEntry> get logs => _logs.stream;

  @override
  Stream<CoreLifecycleStatus> get statusStream => _status.stream;

  @override
  Stream<CoreDnsQueryEntry> get dnsQueries => const Stream.empty();

  @override
  SystemCapabilityStatus get systemProxyCapability =>
      const SystemCapabilityStatus(
        available: false,
        enabled: false,
        statusText: '未接管系统代理（专项留至后续 Task）',
      );

  @override
  SystemCapabilityStatus get tunCapability => const SystemCapabilityStatus(
    available: false,
    enabled: false,
    statusText: '未创建虚拟网卡 TUN（专项留至后续 Task）',
  );

  @override
  SystemCapabilityStatus get vpnServiceCapability =>
      const SystemCapabilityStatus(
        available: false,
        enabled: false,
        statusText: '桌面端不适用',
      );

  @override
  SystemCapabilityStatus get networkPermissionCapability =>
      const SystemCapabilityStatus(
        available: true,
        enabled: true,
        statusText: '桌面端网络可用',
      );

  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    if (failStart) throw const MihomoCoreException('start_failed', 'simulated start error');
    running = true;
    mixedPort = config.mixedPort;
    lastMode = initialMode;
    _status.add(CoreLifecycleStatus.running);
  }

  @override
  Future<void> stop() async {
    running = false;
    _status.add(CoreLifecycleStatus.stopped);
  }

  @override
  Future<void> applyConfig({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {}

  @override
  Future<void> setMode(MihomoMode mode) async {
    lastMode = mode;
  }

  @override
  Future<CoreProxiesSnapshot> listProxies() async => snapshot;

  @override
  Future<bool> selectProxy({
    required String groupName,
    required String proxyName,
  }) async {
    selectedCalls.add((groupName, proxyName));
    final cur = snapshot.items[groupName];
    if (cur != null) {
      final updated = Map<String, CoreProxyItem>.from(snapshot.items);
      updated[groupName] = cur.copyWith(now: proxyName);
      snapshot = CoreProxiesSnapshot(groupNames: snapshot.groupNames, items: updated);
    }
    return true;
  }

  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  }) async => 42;

  @override
  Future<List<CoreProviderItem>> listProviders() async => const [];

  @override
  Future<CoreProviderItem?> getProvider(String name) async => null;

  @override
  Future<void> updateProvider(String name) async {}

  @override
  Future<List<CoreRuleItem>> listRules() async => const [
    CoreRuleItem(index: 0, type: 'Match', payload: '', proxy: '出口选择'),
  ];

  @override
  Future<List<CoreConnectionItem>> listConnections() async => const [];

  @override
  Future<void> closeConnection(String id) async {}

  @override
  Future<void> closeAllConnections() async {}

  @override
  Future<void> resetConnections() async {}

  @override
  Future<CoreTraffic> currentTraffic({bool onlyProxy = false}) async =>
      const CoreTraffic(up: 1024, down: 4096);

  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async =>
      const CoreTraffic(up: 20480, down: 102400);

  @override
  Future<CoreMemoryStats> memoryStats() async => const CoreMemoryStats(
    rssBytes: 42 * 1024 * 1024,
    heapInuseBytes: 12 * 1024 * 1024,
    heapIdleBytes: 4 * 1024 * 1024,
    stackInuseBytes: 1024 * 1024,
    runtimeOtherBytes: 1024 * 1024,
  );

  @override
  Future<void> clearDnsCache() async {}

  @override
  Future<String?> validateConfigFile(String path) async => null;

  @override
  Future<List<List<Map<String, dynamic>>>> decodeShareLinks(List<String> lines) async => const [];

  @override
  Future<List<String>> encodeShareLinks(List<Map<String, dynamic>> proxies) async => const [];

  @override
  Future<Map<String, dynamic>?> getProxyDefinition(String name) async => null;

  @override
  Future<void> sideLoadProvider(String name, String data) async {}

  @override
  Future<void> updateGeoData(String geoType) async {}

  @override
  Future<void> updateGeoSettings({
    bool? autoUpdate,
    int? intervalHours,
    Map<String, String>? geoxUrls,
  }) async {}

  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {}

  @override
  Future<void> patchLiveConfig(Map<String, dynamic> patch) async {}

  @override
  Future<String?> validateYamlContent(String yaml) async => null;

  @override
  Future<void> applyConfigExact({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {}

  @override
  Future<IpProbeOutcome> probeOutboundIp({
    String proxyName = '',
    Duration timeout = const Duration(seconds: 6),
  }) async {
    probedTargets.add(proxyName);
    if (probeHandler != null) return probeHandler!(proxyName);
    return const IpProbeOutcome(
      kind: IpProbeOutcomeKind.verified,
      info: IpLookupInfo(
        ip: '1.1.1.1',
        countryCode: 'US',
        sourceUrl: 'https://www.cloudflare.com/cdn-cgi/trace',
        city: 'LAX',
        isp: 'Cloudflare',
        delayMs: 85,
        chains: ['DIRECT'],
      ),
    );
  }
}

void main() {
  group('FlClash v0.9.5 IP source parsers & privacy masking', () {
    test('parses all 8 mature FlClash IP sources accurately', () {
      final cases = <(String, String, String, String)>[
        (
          'https://www.cloudflare.com/cdn-cgi/trace',
          'ip=1.1.1.1\nloc=HK\ncolo=HKG\n',
          '1.1.1.1',
          'HK',
        ),
        (
          'https://api.ip.sb/geoip',
          '{"ip":"8.8.8.8","country_code":"TW","city":"Taipei","organization":"Google"}',
          '8.8.8.8',
          'TW',
        ),
        (
          'https://ipinfo.io/json',
          '{"ip":"9.9.9.9","country":"MO","city":"Macau","org":"AS1234"}',
          '9.9.9.9',
          'MO',
        ),
        (
          'https://ipwho.is',
          '{"ip":"223.5.5.5","country_code":"CN","city":"Hangzhou","connection":{"isp":"Alibaba"}}',
          '223.5.5.5',
          'CN',
        ),
        (
          'https://get.geojs.io/v1/ip/geo.json',
          '{"ip":"1.0.0.1","country_code":"JP","city":"Tokyo"}',
          '1.0.0.1',
          'JP',
        ),
        (
          'https://api.country.is',
          '{"ip":"8.8.4.4","country":"SG"}',
          '8.8.4.4',
          'SG',
        ),
        (
          'https://api.ipquery.io/?format=json',
          '{"ip":"4.2.2.1","location":{"country_code":"GB","city":"London"},"isp":{"isp":"Level3"}}',
          '4.2.2.1',
          'GB',
        ),
        (
          'https://ident.me/json',
          '{"ip":"4.2.2.2","cc":"DE","city":"Frankfurt","aso":"Lumen"}',
          '4.2.2.2',
          'DE',
        ),
      ];

      for (final c in cases) {
        final parsed = parseCoreOutboundIpResponse(
          CoreOutboundIpResponse(
            url: c.$1,
            body: c.$2,
            delayMs: 55,
            chains: const ['DIRECT'],
            error: '',
            coreEpoch: 1,
            routeVersion: 1,
          ),
        );
        expect(parsed, isNotNull, reason: 'Failed parsing ${c.$1}');
        expect(parsed!.ip, c.$3);
        expect(parsed.countryCode, c.$4);
      }
    });

    test('rejects private, loopback, CGNAT, and RFC TEST-NET addresses', () {
      expect(isPublicIpAddress('127.0.0.1'), isFalse);
      expect(isPublicIpAddress('10.0.0.1'), isFalse);
      expect(isPublicIpAddress('172.16.5.4'), isFalse);
      expect(isPublicIpAddress('192.168.1.1'), isFalse);
      expect(isPublicIpAddress('100.64.0.5'), isFalse);
      expect(isPublicIpAddress('198.51.100.12'), isFalse);
      expect(isPublicIpAddress('203.0.113.99'), isFalse);
      expect(isPublicIpAddress('1.1.1.1'), isTrue);
      expect(isPublicIpAddress('8.8.8.8'), isTrue);
      expect(isPublicIpAddress('223.5.5.5'), isTrue);
    });

    test('masks IPv4 and IPv6 addresses properly', () {
      expect(maskIpAddress('1.2.3.4'), '1.2.3.***');
      expect(maskIpAddress('2001:4860:4860::8888'), '2001:4860:****:****');
    });
  });

  group('CoreSessionController real-state binding & race guards', () {
    test('start, rule/global/direct probe targets, failure, timeout, offline, unknown', () async {
      final fake = _FakeMihomoBackend();
      final sm = FlagGlobeStateMachine(
        initialCoreStatus: GlobeCoreStatus.stopped,
        initialExitState: GlobeExitVerificationState.idle,
      );
      final ctrl = CoreSessionController(
        backend: fake,
        stateMachine: sm,
        isolatedConfig: const IsolatedCoreConfig(homeDir: r'C:\isolated\task07'),
      );

      expect(ctrl.phase, RealConnectionPhase.stopped);
      expect(await ctrl.startCore(), isTrue);
      expect(ctrl.lifecycle, CoreLifecycleStatus.running);
      expect(ctrl.phase, RealConnectionPhase.verified);
      // Rule mode MUST probe the selected group name (NOT system-wide empty route)!
      expect(fake.probedTargets.last, '出口选择');

      await ctrl.setOutboundMode(MihomoMode.global);
      expect(fake.lastMode, MihomoMode.global);
      expect(fake.probedTargets.last, 'GLOBAL');

      await ctrl.setOutboundMode(MihomoMode.direct);
      expect(fake.lastMode, MihomoMode.direct);
      expect(fake.probedTargets.last, 'DIRECT');

      // Failure retains previous verified flag (US) instead of fabricating fake flag/IP!
      fake.probeHandler = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.failed,
        errorDetail: 'REJECTED',
      );
      await ctrl.verifyExit(targetProxyName: 'REJECT');
      expect(ctrl.phase, RealConnectionPhase.failed);
      expect(sm.displayedRegionCode, 'US');

      // Timeout is explicitly distinct from generic failure
      fake.probeHandler = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.timeout,
        errorDetail: 'timeout 6s',
      );
      await ctrl.verifyExit(targetProxyName: 'Node-A');
      expect(ctrl.phase, RealConnectionPhase.timedOut);
      expect(sm.exitState, GlobeExitVerificationState.timedOut);

      // Offline updates globe to OFFLINE
      fake.probeHandler = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.offline,
        errorDetail: 'no interface',
      );
      await ctrl.verifyExit(targetProxyName: 'DIRECT');
      expect(ctrl.phase, RealConnectionPhase.offline);
      expect(sm.displayedRegionCode, 'OFFLINE');
      expect(ctrl.formattedExitIp, '—.—.—.—');

      // Unknown region displays UNKNOWN without guessing from node name
      fake.probeHandler = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.unknownRegion,
        info: IpLookupInfo(
          ip: '8.8.4.4',
          countryCode: '',
          sourceUrl: 'https://api.country.is',
        ),
      );
      await ctrl.verifyExit(targetProxyName: 'Node-B');
      expect(ctrl.phase, RealConnectionPhase.unknownExit);
      expect(sm.displayedRegionCode, 'UNKNOWN');

      // IP masking updates display in-place without triggering a new spin
      final prevSeq = sm.transition.seq;
      fake.probeHandler = (_) async => const IpProbeOutcome(
        kind: IpProbeOutcomeKind.verified,
        info: IpLookupInfo(
          ip: '8.8.8.8',
          countryCode: 'HK',
          sourceUrl: 'https://api.ip.sb/geoip',
        ),
      );
      await ctrl.verifyExit(targetProxyName: 'DIRECT');
      final seqAfterVerify = sm.transition.seq;
      expect(seqAfterVerify, greaterThan(prevSeq));
      ctrl.setMaskIp(true);
      expect(ctrl.formattedExitIp, '8.8.8.***');
      expect(sm.transition.seq, seqAfterVerify + 1);
      expect(sm.transition.triggerSpin, isFalse);

      // Stop clears proxies/rules/traffic cleanly
      await ctrl.stopCore(reprobeDirectAfterStop: false);
      expect(ctrl.lifecycle, CoreLifecycleStatus.stopped);
      expect(ctrl.proxies.allGroups, isEmpty);
      expect(ctrl.rules, isEmpty);

      ctrl.dispose();
      sm.dispose();
    });

    test('rapid consecutive switches drop stale A/B responses and commit only C', () async {
      final fake = _FakeMihomoBackend();
      final sm = FlagGlobeStateMachine(
        initialCoreStatus: GlobeCoreStatus.stopped,
        initialExitState: GlobeExitVerificationState.idle,
      );
      final ctrl = CoreSessionController(
        backend: fake,
        stateMachine: sm,
        isolatedConfig: const IsolatedCoreConfig(homeDir: r'C:\isolated\task07'),
      );
      await ctrl.startCore();

      final cA = Completer<IpProbeOutcome>();
      final cB = Completer<IpProbeOutcome>();
      final cC = Completer<IpProbeOutcome>();
      fake.probeHandler = (target) {
        final now = fake.snapshot['出口选择']?.now;
        return switch (now) {
          'Node-A' => cA.future,
          'Node-B' => cB.future,
          _ => cC.future,
        };
      };

      final fA = ctrl.selectNode(groupName: '出口选择', proxyName: 'Node-A');
      final fB = ctrl.selectNode(groupName: '出口选择', proxyName: 'Node-B');
      final fC = ctrl.selectNode(groupName: '出口选择', proxyName: 'Node-C');

      // C completes first with TW
      cC.complete(
        const IpProbeOutcome(
          kind: IpProbeOutcomeKind.verified,
          info: IpLookupInfo(
            ip: '1.1.1.2',
            countryCode: 'TW',
            sourceUrl: 'https://api.ip.sb/geoip',
          ),
        ),
      );
      await fC;

      // Late A (HK) and B (MO) arrive afterwards and MUST be discarded!
      cA.complete(
        const IpProbeOutcome(
          kind: IpProbeOutcomeKind.verified,
          info: IpLookupInfo(
            ip: '1.1.1.3',
            countryCode: 'HK',
            sourceUrl: 'https://api.ip.sb/geoip',
          ),
        ),
      );
      cB.complete(
        const IpProbeOutcome(
          kind: IpProbeOutcomeKind.verified,
          info: IpLookupInfo(
            ip: '1.1.1.4',
            countryCode: 'MO',
            sourceUrl: 'https://api.ip.sb/geoip',
          ),
        ),
      );
      await Future.wait([fA, fB]);

      expect(sm.displayedRegionCode, 'TW');
      expect(sm.cancelledCount, greaterThanOrEqualTo(2));
      expect(sm.ignoredStaleCount, greaterThanOrEqualTo(2));

      ctrl.dispose();
      sm.dispose();
    });
  });

  group('Real mode UI separation & honest capability labeling', () {
    testWidgets('Windows real mode shows honest controls with ZERO mock data', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      debugDefaultTargetPlatformOverride=TargetPlatform.windows;
      addTearDown(()=>debugDefaultTargetPlatformOverride=null);
      final fake = _FakeMihomoBackend();
      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        initialThemeMode: ThemeMode.dark,
        initialUiMode: UiMode.pro,
        mihomoBackend: fake,
      );
      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      await tester.pump();

      expect(find.text('真实内核'), findsNothing);
      expect(find.textContaining('PID'), findsNothing);
      expect(find.textContaining('config.yaml'), findsNothing);
      expect(find.text('模拟数据'), findsNothing);
      expect(find.text('Mihomo 内核'), findsNothing);
      expect(find.text('系统代理'), findsOneWidget);
      expect(find.text('虚拟网卡 TUN'), findsOneWidget);
      expect(find.byType(Switch), findsNWidgets(2));
      expect(find.text('启动服务'), findsOneWidget);
      expect(find.text('未启用代理'), findsOneWidget);
      expect(find.text('下载'), findsOneWidget);
      expect(find.text('上传'), findsOneWidget);
      expect(find.text('本次流量'), findsOneWidget);
      await tester.tap(find.byType(FlagGlobe));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.drag(find.byType(FlagGlobe), const Offset(80, 0));
      expect(fake.probedTargets, isEmpty);
      expect(fake.selectedCalls,isEmpty);
      expect(fake.running,isFalse);
      tester.view.physicalSize=const Size(360,780);
      await tester.pumpAndSettle();
      expect(find.text('系统代理'),findsOneWidget);
      expect(find.text('虚拟网卡 TUN'),findsOneWidget);
      expect(find.text('Android VPN'),findsNothing);
      expect(tester.takeException(),isNull);
      tester.view.physicalSize=const Size(1280,800);
      await tester.pumpAndSettle();

      // Real debug panel must NOT expose simulation injection controls
      unawaited(
        showDebugPanel(
          tester.element(find.byType(Scaffold).first),
          state,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('运行诊断面板'), findsOneWidget);
      expect(find.text('A→B→C 竞态'), findsNothing);
      expect(find.text('模拟失败'), findsNothing);
      debugDefaultTargetPlatformOverride=null;
    });

    testWidgets('Android real mode narrow 360x780 shows honest VPN pending notice', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride=null);
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        initialThemeMode: ThemeMode.dark,
        initialUiMode: UiMode.simple,
        mihomoBackend: UnsupportedPlatformMihomoBackend(
          platformReason: 'Android 原生 VpnService 与 Mihomo AAR 待后续 Task 接入',
        ),
      );
      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      await tester.pump();

      expect(find.text('真实内核'), findsNothing);
      expect(find.textContaining('PID'), findsNothing);
      expect(find.textContaining('config.yaml'), findsNothing);
      expect(find.text('模拟数据'), findsNothing);
      expect(find.text('Android VPN'), findsOneWidget);
      expect(find.text('当前设备不可用'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).onChanged,isNull);
      debugDefaultTargetPlatformOverride=null;
      expect(tester.takeException(), isNull);
    });
  });
}
