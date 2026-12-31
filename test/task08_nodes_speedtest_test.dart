import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/node_preferences.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';
import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';

class _ControlledFakeBackend implements MihomoBackend {
  final StreamController<CoreLogEntry> _logs = StreamController.broadcast();
  final StreamController<CoreLifecycleStatus> _status =
      StreamController.broadcast();

  bool running = false;
  MihomoMode mode = MihomoMode.rule;
  int modeChangeCount = 0;
  int closeAllCount = 0;
  int resetConnCount = 0;
  int activeDelayCalls = 0;
  int maxObservedConcurrency = 0;
  final List<String> testedNodes = [];
  final List<(String, String)> selectCalls = [];
  final List<String> updatedProviders = [];
  bool failProviderUpdate = false;

  Future<int> Function(String proxyName, String testUrl, Duration timeout)?
      delayHandler;
  Future<IpProbeOutcome> Function(String proxyName)? probeHandler;

  CoreProxiesSnapshot snapshot = const CoreProxiesSnapshot(
    groupNames: ['GLOBAL', '主选择', '嵌套选择', '自动测速', '故障转移', '环路A', '环路B'],
    items: {
      'GLOBAL': CoreProxyItem(
        name: 'GLOBAL',
        type: 'Selector',
        now: 'REJECT', // Dead GLOBAL target to test global-mode direct speedtest!
        all: ['DIRECT', 'REJECT', '主选择', '🇯🇵 假日本-实测US', 'FastNode', 'SlowNode', 'DeadNode'],
        hidden: true,
      ),
      '主选择': CoreProxyItem(
        name: '主选择',
        type: 'Selector',
        now: '嵌套选择',
        all: ['嵌套选择', '自动测速', '故障转移', '🇯🇵 假日本-实测US', 'FastNode', 'SlowNode', 'DeadNode', 'TimeoutNode'],
      ),
      '嵌套选择': CoreProxyItem(
        name: '嵌套选择',
        type: 'Selector',
        now: 'SlowNode',
        all: ['FastNode', 'SlowNode', 'DeadNode', 'TimeoutNode'],
      ),
      '自动测速': CoreProxyItem(
        name: '自动测速',
        type: 'URLTest',
        now: 'FastNode',
        all: ['FastNode', 'SlowNode'],
      ),
      '故障转移': CoreProxyItem(
        name: '故障转移',
        type: 'Fallback',
        now: 'FastNode',
        all: ['FastNode', 'DeadNode'],
      ),
      '环路A': CoreProxyItem(
        name: '环路A',
        type: 'Selector',
        now: '环路B',
        all: ['环路B'],
      ),
      '环路B': CoreProxyItem(
        name: '环路B',
        type: 'Selector',
        now: '环路A',
        all: ['环路A'],
      ),
      '🇯🇵 假日本-实测US': CoreProxyItem(
        name: '🇯🇵 假日本-实测US',
        type: 'Http',
      ),
      'FastNode': CoreProxyItem(
        name: 'FastNode',
        type: 'Http',
        providerName: 'local-nodes',
      ),
      'SlowNode': CoreProxyItem(
        name: 'SlowNode',
        type: 'Http',
        providerName: 'local-nodes',
      ),
      'DeadNode': CoreProxyItem(
        name: 'DeadNode',
        type: 'Http',
        providerName: 'local-nodes',
      ),
      'TimeoutNode': CoreProxyItem(
        name: 'TimeoutNode',
        type: 'Http',
      ),
      'DIRECT': CoreProxyItem(name: 'DIRECT', type: 'Direct'),
      'REJECT': CoreProxyItem(name: 'REJECT', type: 'Reject'),
    },
  );

  List<CoreProviderItem> providers = [
    CoreProviderItem(
      name: 'local-nodes',
      type: 'Proxy',
      vehicleType: 'File',
      count: 3,
      path: r'C:\isolated\providers\local-nodes.yaml',
      updateAt: DateTime(2026, 12, 30, 12, 0),
    ),
    const CoreProviderItem(
      name: 'custom-rules',
      type: 'Rule',
      vehicleType: 'HTTP',
      count: 120,
      path: r'C:\isolated\providers\custom-rules.yaml',
    ),
  ];

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => running;
  @override
  int? get corePid => running ? 12345 : null;
  @override
  String? get activeHomeDir => r'C:\isolated\t08';
  @override
  String? get activeConfigPath => r'C:\isolated\t08\config.yaml';
  @override
  int get activeMixedPort => 17898;
  @override
  Stream<CoreLogEntry> get logs => _logs.stream;
  @override
  Stream<CoreLifecycleStatus> get statusStream => _status.stream;

  @override
  Stream<CoreDnsQueryEntry> get dnsQueries => const Stream.empty();
  @override
  SystemCapabilityStatus get systemProxyCapability =>
      const SystemCapabilityStatus(available: false, enabled: false, statusText: '未接管');
  @override
  SystemCapabilityStatus get tunCapability =>
      const SystemCapabilityStatus(available: false, enabled: false, statusText: '未创建');
  @override
  SystemCapabilityStatus get vpnServiceCapability =>
      const SystemCapabilityStatus(available: false, enabled: false, statusText: '桌面端不适用');
  @override
  SystemCapabilityStatus get networkPermissionCapability =>
      const SystemCapabilityStatus(available: true, enabled: true, statusText: '可用');

  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    running = true;
    mode = initialMode;
    _status.add(CoreLifecycleStatus.running);
  }

  @override
  Future<void> stop() async {
    running = false;
    _status.add(CoreLifecycleStatus.stopped);
  }

  @override
  Future<void> applyConfig({required String configYamlPath, Map<String, String> selectedMap = const {}}) async {}

  @override
  Future<void> setMode(MihomoMode nextMode) async {
    mode = nextMode;
    modeChangeCount++;
  }

  @override
  Future<CoreProxiesSnapshot> listProxies() async => snapshot;

  @override
  Future<bool> selectProxy({required String groupName, required String proxyName}) async {
    selectCalls.add((groupName, proxyName));
    final cur = snapshot.items[groupName];
    if (cur == null) return false;
    final changed = cur.now != proxyName;
    final updated = Map<String, CoreProxyItem>.from(snapshot.items);
    updated[groupName] = cur.copyWith(now: proxyName);
    snapshot = CoreProxiesSnapshot(groupNames: snapshot.groupNames, items: updated);
    return changed;
  }

  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    testedNodes.add(proxyName);
    activeDelayCalls++;
    if (activeDelayCalls > maxObservedConcurrency) {
      maxObservedConcurrency = activeDelayCalls;
    }
    try {
      if (delayHandler != null) {
        return await delayHandler!(proxyName, testUrl, timeout);
      }
      return switch (proxyName) {
        'FastNode' => 24,
        'SlowNode' => 185,
        'DeadNode' => -2,
        'TimeoutNode' => -1,
        '🇯🇵 假日本-实测US' => 92,
        _ => 40,
      };
    } finally {
      activeDelayCalls--;
    }
  }

  @override
  Future<List<CoreProviderItem>> listProviders() async => providers;

  @override
  Future<CoreProviderItem?> getProvider(String name) async {
    for (final p in providers) {
      if (p.name == name) return p;
    }
    return null;
  }

  @override
  Future<void> updateProvider(String name) async {
    updatedProviders.add(name);
    if (failProviderUpdate) {
      throw const MihomoCoreException('provider_update_error', 'HTTP 503');
    }
  }

  @override
  Future<List<CoreRuleItem>> listRules() async => const [
    CoreRuleItem(index: 0, type: 'Match', payload: '', proxy: '主选择'),
  ];

  @override
  Future<List<CoreConnectionItem>> listConnections() async => const [];

  @override
  Future<void> closeConnection(String id) async {}

  @override
  Future<void> closeAllConnections() async {
    closeAllCount++;
  }

  @override
  Future<void> resetConnections() async {
    resetConnCount++;
  }

  @override
  Future<CoreTraffic> currentTraffic({bool onlyProxy = false}) async => CoreTraffic.zero;
  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async => CoreTraffic.zero;
  @override
  Future<CoreMemoryStats> memoryStats() async => CoreMemoryStats.zero;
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
    if (probeHandler != null) return probeHandler!(proxyName);
    return const IpProbeOutcome(
      kind: IpProbeOutcomeKind.verified,
      info: IpLookupInfo(
        ip: '1.1.1.1',
        countryCode: 'US',
        sourceUrl: 'https://www.cloudflare.com/cdn-cgi/trace',
        city: 'LAX',
        delayMs: 80,
        chains: ['🇯🇵 假日本-实测US', '主选择'],
      ),
    );
  }
}

void main() {
  group('Task 08 models, cycle detection, and preferences', () {
    test('resolveChain follows nested groups and catches cycles cleanly', () {
      final fake = _ControlledFakeBackend();
      final nested = fake.snapshot.resolveChain('主选择');
      expect(nested.hasCycle, isFalse);
      expect(nested.chain, ['主选择', '嵌套选择', 'SlowNode']);
      expect(nested.leafName, 'SlowNode');

      final cycle = fake.snapshot.resolveChain('环路A');
      expect(cycle.hasCycle, isTrue);
      expect(cycle.cycleAt, '环路A');
      expect(cycle.formattedChain, contains('环路'));
    });

    test('NodeManagementPrefs defaults to manual selection & Clash Party closeAll', () {
      const prefs = NodeManagementPrefs();
      expect(prefs.autoSelectBest, isFalse);
      expect(prefs.autoFailover, isFalse);
      expect(prefs.connectionSwitchPolicy, ConnectionSwitchPolicy.closeAll);
      expect(prefs.delayConcurrency, 8);
      expect(prefs.delayTimeoutMs, 5000);

      final roundTrip = NodeManagementPrefs.fromJson(
        prefs.copyWith(
          favorites: {'FastNode', '🇯🇵 假日本-实测US'},
          autoFailover: true,
          sortMode: NodeSortMode.delayAsc,
        ).toJson(),
      );
      expect(roundTrip.autoSelectBest, isFalse);
      expect(roundTrip.autoFailover, isTrue);
      expect(roundTrip.favorites, containsAll(['FastNode', '🇯🇵 假日本-实测US']));
      expect(roundTrip.sortMode, NodeSortMode.delayAsc);
    });

    test('ProxyDelayResult distinguishes ok, timeout, failed, cancelled, slotBusy, cycle', () {
      expect(ProxyDelayResult.fromRawCode(32).state, ProxyDelayState.ok);
      expect(ProxyDelayResult.fromRawCode(-1).state, ProxyDelayState.timeout);
      expect(ProxyDelayResult.fromRawCode(-2).state, ProxyDelayState.failed);
      expect(ProxyDelayResult.fromRawCode(-3).state, ProxyDelayState.cancelled);
      expect(ProxyDelayResult.fromRawCode(-4).state, ProxyDelayState.slotBusy);
      expect(ProxyDelayResult.fromRawCode(-5).state, ProxyDelayState.cycle);
    });
  });

  group('Task 08 speedtest modes, concurrency, cancellation, and policies', () {
    test('direct speed test works in GLOBAL, RULE, and DIRECT without changing mode or selection', () async {
      final fake = _ControlledFakeBackend();
      final sm = FlagGlobeStateMachine();
      final ctrl = CoreSessionController(
        backend: fake,
        stateMachine: sm,
        isolatedConfig: const IsolatedCoreConfig(homeDir: r'C:\isolated\t08'),
        nodePrefsStore: InMemoryNodePrefsStore(),
      );
      await ctrl.startCore(initialMode: MihomoMode.global);
      final initialModeChanges = fake.modeChangeCount;
      final initialSelects = fake.selectCalls.length;

      // Global mode (even with GLOBAL pointing to REJECT!) tests target directly.
      final gRes = await ctrl.testSingleDelay('FastNode');
      expect(gRes.state, ProxyDelayState.ok);
      expect(gRes.delayMs, 24);
      expect(ctrl.mode, MihomoMode.global);
      expect(fake.modeChangeCount, initialModeChanges);
      expect(fake.selectCalls.length, initialSelects);

      // Direct mode targeting a specific proxy tests THAT proxy, NOT DIRECT!
      await ctrl.setOutboundMode(MihomoMode.direct);
      final dRes = await ctrl.testSingleDelay('SlowNode');
      expect(dRes.state, ProxyDelayState.ok);
      expect(dRes.delayMs, 185);
      expect(fake.testedNodes.last, 'SlowNode');
      expect(ctrl.mode, MihomoMode.direct);

      // Rule mode direct test
      await ctrl.setOutboundMode(MihomoMode.rule);
      final rRes = await ctrl.testSingleDelay('DeadNode');
      expect(rRes.state, ProxyDelayState.failed);
      expect(ctrl.mode, MihomoMode.rule);

      // Cycle group refuses to hang
      final cRes = await ctrl.testSingleDelay('环路A');
      expect(cRes.state, ProxyDelayState.cycle);

      ctrl.dispose();
      sm.dispose();
    });

    test('batch speed test respects concurrency limit and supports mid-flight cancel', () async {
      final fake = _ControlledFakeBackend();
      final gates = <String, Completer<int>>{};
      fake.delayHandler = (name, _, _) {
        final c = Completer<int>();
        gates[name] = c;
        return c.future;
      };
      final sm = FlagGlobeStateMachine();
      final ctrl = CoreSessionController(
        backend: fake,
        stateMachine: sm,
        isolatedConfig: const IsolatedCoreConfig(homeDir: r'C:\isolated\t08'),
        nodePrefsStore: InMemoryNodePrefsStore(),
      );
      await ctrl.startCore();

      final targets = ['N1', 'N2', 'N3', 'N4', 'N5', 'N6'];
      final batchFuture = ctrl.testBatchDelays(targets, concurrency: 2);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(ctrl.batchProgress.running, isTrue);
      expect(fake.maxObservedConcurrency, lessThanOrEqualTo(2));
      expect(fake.activeDelayCalls, 2);

      // Cancel mid-flight!
      ctrl.cancelDelayTests();
      expect(ctrl.batchProgress.running, isFalse);
      for (final g in gates.values) {
        if (!g.isCompleted) g.complete(50);
      }
      await batchFuture;

      expect(ctrl.delayResults['N1']?.state, ProxyDelayState.cancelled);
      expect(ctrl.delayResults['N6']?.state, ProxyDelayState.cancelled);

      ctrl.dispose();
      sm.dispose();
    });

    test('manual default, independent auto-select & failover, respects auto groups, and switch policy', () async {
      final fake = _ControlledFakeBackend();
      final store = InMemoryNodePrefsStore();
      final sm = FlagGlobeStateMachine();
      final ctrl = CoreSessionController(
        backend: fake,
        stateMachine: sm,
        isolatedConfig: const IsolatedCoreConfig(homeDir: r'C:\isolated\t08'),
        nodePrefsStore: store,
      );
      await ctrl.startCore();

      // Default: manual selection — group test MUST NOT switch SlowNode -> FastNode.
      await ctrl.testGroupDelays('嵌套选择');
      expect(fake.selectCalls, isEmpty);

      // Refuses to mutate config-defined URLTest / Fallback auto groups.
      final autoOk = await ctrl.selectNode(groupName: '自动测速', proxyName: 'SlowNode');
      expect(autoOk, isFalse);
      expect(ctrl.lastError, contains('自动测速'));
      expect(fake.selectCalls, isEmpty);

      // Enable ONLY autoFailover (autoSelectBest stays OFF).
      ctrl.setAutoFailover(true);
      expect(ctrl.nodePrefs.autoFailover, isTrue);
      expect(ctrl.nodePrefs.autoSelectBest, isFalse);
      await ctrl.selectNode(groupName: '嵌套选择', proxyName: 'DeadNode');
      expect(fake.closeAllCount, 1); // Default Clash Party / FlClash policy
      await ctrl.testSingleDelay('DeadNode', evaluateAutoFailover: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(fake.snapshot['嵌套选择']?.now, 'FastNode');

      // Switch policy to reset connections
      ctrl.setConnectionSwitchPolicy(ConnectionSwitchPolicy.reset);
      await ctrl.selectNode(groupName: '嵌套选择', proxyName: 'SlowNode');
      expect(fake.resetConnCount, 1);

      // Enable autoSelectBest -> group test picks FastNode
      ctrl.setAutoSelectBest(true);
      await ctrl.testGroupDelays('嵌套选择');
      expect(fake.snapshot['嵌套选择']?.now, 'FastNode');

      // Misleading Emoji node name `🇯🇵 假日本-实测US` MUST spin globe to US (real exit), NOT JP!
      final seqBefore = sm.transition.seq;
      final ok = await ctrl.selectNode(groupName: '主选择', proxyName: '🇯🇵 假日本-实测US');
      expect(ok, isTrue);
      expect(sm.displayedRegionCode, 'US');
      expect(sm.displayedRegionCode, isNot('JP'));
      expect(sm.transition.seq, greaterThan(seqBefore));
      expect(sm.transition.triggerSpin, isTrue);

      ctrl.dispose();
      sm.dispose();
    });

    test('provider update records real error without crashing and healthCheckProvider tests member nodes', () async {
      final fake = _ControlledFakeBackend();
      final sm = FlagGlobeStateMachine();
      final ctrl = CoreSessionController(
        backend: fake,
        stateMachine: sm,
        isolatedConfig: const IsolatedCoreConfig(homeDir: r'C:\isolated\t08'),
        nodePrefsStore: InMemoryNodePrefsStore(),
      );
      await ctrl.startCore();
      expect(ctrl.providers.length, 2);

      expect(await ctrl.updateProvider('local-nodes'), isTrue);
      expect(fake.updatedProviders, contains('local-nodes'));

      fake.failProviderUpdate = true;
      expect(await ctrl.updateProvider('custom-rules'), isFalse);
      expect(ctrl.providerErrors['custom-rules'], contains('503'));

      await ctrl.healthCheckProvider('local-nodes');
      expect(ctrl.delayResults['FastNode']?.delayMs, 24);
      expect(ctrl.delayResults['SlowNode']?.delayMs, 185);
      expect(ctrl.delayResults['DeadNode']?.state, ProxyDelayState.failed);

      ctrl.dispose();
      sm.dispose();
    });
  });

  group('Task 08 UI & Android honest not-implemented verification', () {
    testWidgets('RealNodesScreen displays nested chain, filters, policies, and Providers cleanly', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final fake = _ControlledFakeBackend();
      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        initialThemeMode: ThemeMode.dark,
        initialUiMode: UiMode.pro,
        mihomoBackend: fake,
      );
      state.setTab(NavTab.nodes);
      // AGY persists the startup session using asynchronous file IO.
      expect(await tester.runAsync(() => state.coreSession!.startCore()), isTrue);

      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      await tester.pumpAndSettle();

      expect(find.text('真实内核'), findsNothing);
      expect(find.text('节点与代理组'), findsOneWidget);
      expect(find.textContaining('当前选择链：主选择 → 嵌套选择 → SlowNode'), findsOneWidget);
      expect(find.text('全部测速'), findsOneWidget);
      expect(find.text('Provider 提供器 (2)'), findsOneWidget);

      // Expand policy panel and verify independent toggles default off
      await tester.tap(find.text('策略与测速'));
      await tester.pumpAndSettle();
      expect(find.text('自动选优'), findsOneWidget);
      expect(find.text('故障切换'), findsOneWidget);
      expect(find.text('断开旧连接'), findsOneWidget);

      // Switch to Providers tab
      await tester.tap(find.text('Provider 提供器 (2)'));
      await tester.pumpAndSettle();
      expect(find.text('local-nodes'), findsOneWidget);
      expect(find.text('custom-rules'), findsOneWidget);
      expect(find.text('健康检查'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Android RealNodesScreen reports 尚未实现 instead of network error', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        initialThemeMode: ThemeMode.dark,
        initialUiMode: UiMode.simple,
        mihomoBackend: UnsupportedPlatformMihomoBackend(
          platformReason: 'Android 原生 Mihomo AAR 尚未实现',
        ),
      );
      await state.coreSession!.probeInitialNetworkExit();
      expect(state.coreSession!.phase, RealConnectionPhase.notImplemented);
      state.setTab(NavTab.nodes);

      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      await tester.pumpAndSettle();

      expect(find.text('节点与测速引擎尚未实现'), findsOneWidget);
      expect(find.textContaining('非网络故障'), findsOneWidget);
      expect(find.text('连接失败'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
