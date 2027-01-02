import 'dart:io';
import 'dart:async';

import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';

import 'package:thewyj_ui_prototype/widgets/home_controls.dart';
import 'package:thewyj_ui_prototype/widgets/speed_chart.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe.dart';

import 'package:thewyj_ui_prototype/widgets/network_dns_tabs.dart';
import 'package:thewyj_ui_prototype/core/network_dns_models.dart';

import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/widgets/node_flag.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/real_home_screen.dart';
import 'package:thewyj_ui_prototype/screens/real_network_screen.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

BackendProxyNodeSummary member(
  String name,
  String id,
  String? country, {
  String? recordId,
  bool selected = true,
  bool group = false,
  DateTime? when,
}) => BackendProxyNodeSummary(
  name: name,
  type: 'test',
  isGroup: group,
  isSelected: selected,
  nodeId: id,
  verifiedExit: country == null
      ? null
      : BackendVerifiedNodeExit(
          nodeId: recordId ?? id,
          countryCode: country,
          verifiedAt: when ?? DateTime.utc(2026, 12, 30, 8),
        ),
);

// Controller double only for exercising the UI permission boundary.
// No platform methods, network calls, or persisted user preferences.
class _Session extends CoreSessionController {
  _Session(PrototypeState state)
    : super(
        stateMachine: state.globeStateMachine,
        backend: UnsupportedPlatformMihomoBackend(platformReason: 'unit test'),
        sessionStore: MemoryRuntimeSessionStore(),
        isolatedConfig: const IsolatedCoreConfig(homeDir: ''),
      );
  @override
  Future<({bool success, String message})> refreshSystemNetworkState() async =>
      (success: true, message: '');
  final savedDrafts = <String>[];
  bool rejectSave = false;
  @override
  Future<({bool success, String message, bool hotReloaded, bool rolledBack})>
  applyNetworkDnsConfig({
    required FullNetworkDnsConfig previousConfig,
    required FullNetworkDnsConfig nextConfig,
    required String previousYaml,
    required String nextYaml,
    required String targetYamlPath,
    Future<void> Function(String yaml)? persistYaml,
  }) async {
    savedDrafts.add(nextYaml);
    return (
      success: !rejectSave,
      message: 'fake-private-backend-info',
      hotReloaded: false,
      rolledBack: rejectSave,
    );
  }

  final queries = <DnsQueryType>[];
  final diagnostic = Completer<DnsDiagnosticResult>();
  @override
  Future<DnsDiagnosticResult> runDnsDiagnostic({
    required String domain,
    required String server,
    DnsQueryType type = DnsQueryType.a,
    Duration timeout = const Duration(seconds: 5),
    String? localMihomoDnsListen,
  }) {
    queries.add(type);
    return diagnostic.future;
  }

  bool requiresConsent = true;
  bool postElevation = false;
  bool cancelled = false;
  int version = 1;
  BackendProfileApplyState apply = BackendProfileApplyState.idle;
  SystemProxyOwner owner = SystemProxyOwner.external;
  List<BackendProxyNodeSummary> members = const [];
  void emit(List<BackendProxyNodeSummary> next) {
    members = next;
    notifyListeners();
  }

  String conflict = 'test route';
  final calls = <bool>[];
  @override
  Future<({bool success, String message})> toggleTun({
    bool allowTakeoverConfirmed = false,
    bool autoElevate = true,
  }) async {
    calls.add(allowTakeoverConfirmed);
    postElevation = !allowTakeoverConfirmed;
    notifyListeners();
    return (success: allowTakeoverConfirmed, message: '');
  }

  @override
  BackendStateSnapshot get backendState => BackendStateSnapshot(
    contractVersion: version,
    coreLifecycle: CoreLifecycleStatus.running,
    coreRunning: true,
    outboundMode: MihomoMode.rule,
    profileApplyState: apply,
    systemProxy: BackendSystemProxyState(
      supported: true,
      enabled: true,
      owner: owner,
      mode: SystemProxyMode.manual,
    ),
    tun: BackendTunState(
      supported: true,
      enabled: false,
      adapterUp: false,
      deviceName: '',
      stack: '',
      isElevatedAdmin: true,
      busy: false,
      requiresTakeoverConfirmation: requiresConsent,
      activeConflicts: [conflict],
    ),
    androidVpnRunning: false,
    androidVpnStateLabel: 'stopped',
    activeSubscription: const BackendSubscriptionSummary(
      id: 'a',
      name: 'a',
      sourceType: SubscriptionSourceType.remoteUrl,
      proxyCount: 1,
      groupCount: 1,
      ruleCount: 0,
      hasRealNodes: true,
      remainingBytes: 1073741824,
    ),
    groups: [
      if (members.isNotEmpty)
        BackendProxyGroupSummary(
          name: 'group',
          type: 'Selector',
          typeLabel: '手动选择',
          isSelectable: true,
          isAutoGroup: false,
          hidden: false,
          currentNode: members.first.name,
          nodes: members,
        ),
    ],
    selectedGroupName: 'group',
    selectedNodeName: members.isEmpty ? 'v1-test-target' : members.first.name,
    nodeDelays: const {},
    exit: const BackendExitStatus(
      verificationState: 'verified',
      displayIp: '192.0.2.***',
      countryCode: 'JP',
    ),
    traffic: const BackendTrafficSummary(
      uploadBytesPerSec: 65536,
      downloadBytesPerSec: 131072,
      totalUploadBytes: 100,
      totalDownloadBytes: 20,
    ),
    operation: !postElevation
        ? BackendOperationState.idle
        : BackendOperationState(
            kind: BackendOperationKind.toggleTun,
            status: cancelled
                ? BackendOperationStatus.cancelled
                : BackendOperationStatus.failed,
            errorCode: 'needsTakeoverConfirmation',
          ),
    userErrorMessage: '',
    diagnostics: const BackendDiagnosticsDetail(
      corePid: 54321,
      activeConfigPath: 'private-path',
      rawLastError: 'private-error',
    ),
  );
}

void main() {
  setUpAll(() {
    EmojiAssetStore.instance.initializeFromMemory(
      twemojiPackBytes: File('assets/emoji/twemoji_72x72.pack')
          .readAsBytesSync(),
      flagsPackBytes: File('assets/emoji/flags_4x3_svg.pack').readAsBytesSync(),
      regionsJson: File('assets/emoji/regions.json').readAsStringSync(),
      manifestJson: File('assets/emoji/manifest.json').readAsStringSync(),
    );
  });
  Future<_Session> mount(
    WidgetTester tester, {
    bool elevated = false,
    int version = 1,
    double? networkWidth,
  }) async {
    tester.view.physicalSize = Size(networkWidth ?? 1180, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = PrototypeState(
      initialUiMode: UiMode.pro,
      runtimeMode: RuntimeMode.real,
      sessionStore: MemoryRuntimeSessionStore(),
      mihomoBackend: UnsupportedPlatformMihomoBackend(platformReason: 'test'),
    );
    state.coreSession!.dispose();
    final session = _Session(state)
      ..postElevation = elevated
      ..version = version;
    state.coreSession = session;
    addTearDown(state.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: networkWidth == null
              ? RealHomeScreen(state: state, isDesktopLayout: true)
              : RealNetworkScreen(
                  state: state,
                  isDesktopLayout: networkWidth >= 720,
                ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return session;
  }

  test('Only a matching verified leaf overrides a name, never a sibling, group, or direct connection', () {
    NodeFlagInfo view(BackendProxyNodeSummary row) =>
        NodeFlagInfo.fromNode(row);
    expect(view(member('高速线路 01', 'b', null)).source, NodeFlagSource.unknown);
    expect(view(member('JP 01', 'a', 'US')).region?.code, 'US');
    expect(view(member('JP 01', 'b', 'US', recordId: 'a')).region?.code, 'JP');
    expect(view(member('高速线路 01', 'b', 'US', recordId: 'a')).region, isNull);
    expect(
      view(member('高速线路 01', 'b', 'SG', when: DateTime(2026))).region,
      isNull,
    );
    expect(view(member('高速线路 01', '', 'SG')).region, isNull);
    expect(view(member('高速线路 01', 'b', 'XX')).region, isNull);
    expect(view(member('DIRECT', 'direct', 'SG')).region, isNull);
    expect(
      view(member('Group', 'g', 'SG', group: true)).source,
      NodeFlagSource.group,
    );
    for (final code in ['HK', 'TW', 'MO']) {
      expect(view(member('JP-A', code, code)).region?.code, code);
    }
  });
  testWidgets(
    'Home and open picker react to independent node records; no session-exit attribution',
    (t) async {
      final session = await mount(t);
      const label = '高速线路 01';
      BackendProxyNodeSummary a() =>
          member('🇯🇵 JP 01', 'a', 'US', selected: false);
      BackendProxyNodeSummary b(String? code) => member(label, 'b', code);
      List<String> flags() => t
          .widgetList<FlagIconWidget>(find.byType(FlagIconWidget))
          .map((f) => f.code)
          .toList();
      session.emit([b(null), a()]);
      await t.pumpAndSettle();
      expect(
        flags(),
        isEmpty,
      ); // Snapshot has session-wide JP but no proof for b.
      await t.tap(find.text(label));
      await t.pumpAndSettle();
      expect(flags(), ['US']);
      expect(find.text('JP 01'), findsOneWidget);
      session.emit([b('SG'), a()]);
      await t.pumpAndSettle();
      expect(flags(), ['SG', 'SG', 'US']);
      session.emit([b('DE'), a()]);
      await t.pumpAndSettle();
      expect(flags(), ['DE', 'DE', 'US']);
      for (final code in ['TW', 'HK', 'MO']) {
        session.emit([b(code), a()]);
        await t.pumpAndSettle();
        expect(flags(), [code, code, 'US']);
        expect(find.byType(EmojiPlaceholderWidget), findsNothing);
      }
      expect(session.calls, isEmpty);
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
  testWidgets(
    'v1 measurements, external ownership and masked IP come from snapshot',
    (t) async {
      final session = await mount(t);
      for (final label in [
        '服务已启动',
        '已开启，由其他应用管理',
        '192.0.2.***',
        'v1-test-target',
        '128.0 KB/s',
        '64.0 KB/s',
        '120 B',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.textContaining('订阅剩余  1'), findsOneWidget);
      expect(find.text('接管网络路由？'), findsNothing);
      expect(session.calls, isEmpty);
      await t.tap(find.byTooltip('首页选项'));
      await t.pumpAndSettle();
      await t.tap(find.text('显示详细信息'));
      await t.pumpAndSettle();
      expect(find.textContaining('private-'), findsNothing);
      expect(find.textContaining('54321'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
  testWidgets(
    'TUN needs explicit consent before retry and respects cancellation',
    (t) async {
      final session = await mount(t);
      await t.tap(find.text('虚拟网卡 TUN'));
      await t.pumpAndSettle();
      expect(session.calls, [false]);
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(session.calls, [false]);
      await t.tap(find.text('虚拟网卡 TUN'));
      await t.pumpAndSettle();
      await t.tap(find.text('确认接管'));
      await t.pumpAndSettle();
      expect(session.calls, [false, false, true]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
  testWidgets(
    'A pending conflict after elevation is shown once, stale approval is rejected',
    (t) async {
      final session = await mount(t, elevated: true);
      expect(find.text('接管网络路由？'), findsOneWidget);
      session.conflict = 'changed';
      await t.tap(find.text('确认接管'));
      await t.pumpAndSettle();
      expect(session.calls, isEmpty);
      expect(find.text('接管网络路由？'), findsNothing);
      session.cancelled = true;
      expect(needsTunConsent(session.backendState), isFalse);
      session.cancelled = false;
      session.requiresConsent = false;
      expect(needsTunConsent(session.backendState), isFalse);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
  testWidgets('Unsupported snapshot does not offer platform actions', (
    t,
  ) async {
    final session = await mount(t, version: 2, elevated: true);
    expect(find.byType(Switch), findsNothing);
    expect(find.textContaining('不兼容'), findsOneWidget);
    expect(session.calls, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets(
    'Home refuses a success label on failed apply even if the old exit is verified',
    (t) async {
      final session = await mount(t);
      session.owner = SystemProxyOwner.meridian;
      for (final live in ['old', 'new']) {
        session.apply = BackendProfileApplyState(
          selectedProfileId: 'new',
          appliedProfileId: live,
          lastAttemptProfileId: 'new',
          status: ProfileApplyStatus.failed,
        );
        final description = describeHome(session.backendState, android: false);
        expect(description.title, '配置应用失败');
        expect(description.warning, isTrue);
        expect(description.active, isFalse);
      }
      session.apply = const BackendProfileApplyState(
        selectedProfileId: 'new',
        appliedProfileId: 'new',
        lastAttemptProfileId: 'new',
        status: ProfileApplyStatus.applied,
      );
      expect(describeHome(session.backendState, android: false).active, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Access / compact Windows keeps external ownership and guards takeover',
    (tester) async {
      final session = await mount(tester, networkWidth: 360);
      expect(find.text('Android VPN'), findsNothing);
      expect(find.textContaining('由其他应用管理'), findsOneWidget);
      await tester.tap(find.text('系统代理'));
      // While consent is pending the proxy row has an indeterminate indicator.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(session.calls, isEmpty);
      expect(find.text('接管系统代理？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('虚拟网卡 TUN'));
      await tester.pumpAndSettle();
      expect(find.text('接管网络路由？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(session.calls, [false]);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Access / draft survives collapsing and expanding advanced options',
    (tester) async {
      final session = await mount(tester, networkWidth: 1080);
      final header = find.byKey(const ValueKey('network-代理排除列表'));
      Future<void> toggle() async {
        await tester.tap(header);
        await tester.pumpAndSettle();
      }

      await toggle();
      await tester.enterText(find.byType(TextField), 'test.invalid');
      await toggle();
      expect(find.byType(TextField), findsNothing);
      await toggle();
      expect(find.text('test.invalid'), findsOneWidget);
      await toggle();
      await tester.tap(find.text('路由设置'));
      await tester.pumpAndSettle();
      expect(find.text('严格路由'), findsOneWidget);
      expect(session.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  Future<void> click(WidgetTester t, String text) async {
    final finder = find.text(text).first;
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  testWidgets('DNS / edits remain local, validate and undo across tabs', (
    t,
  ) async {
    final session = await mount(t, networkWidth: 1100);
    await click(t, 'DNS');
    await click(t, '主服务器');
    final box = find.byType(TextField);
    await t.enterText(box, 'bogus://bad');
    await click(t, '更新草稿');
    expect(find.text('请检查服务器地址或协议。'), findsOneWidget);
    await t.enterText(box, 'tls://dns.example.com');
    await click(t, '更新草稿');
    expect(find.text('1 项 · DoT'), findsOneWidget);
    expect(find.text('DNS 更改尚未应用'), findsOneWidget);
    await click(t, '接入与代理');
    await click(t, 'DNS');
    expect(find.text('1 项 · DoT'), findsOneWidget);
    await click(t, '撤销 DNS 更改');
    expect(find.text('DNS 更改尚未应用'), findsNothing);
    expect(session.calls, isEmpty);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'DNS / compact policy editor preserves malformed text for correction',
    (t) async {
      await mount(t, networkWidth: 360);
      await click(t, 'DNS');
      await click(t, '域名策略与回退条件');
      await click(t, '域名策略');
      final box = find.byType(TextField);
      await t.enterText(box, 'a.example = 1.1.1.1\na.example = 9.9.9.9');
      await click(t, '更新草稿');
      expect(find.text('同一规则的服务器请写在一行。'), findsOneWidget);
      expect(t.widget<TextField>(box).controller!.text, contains('9.9.9.9'));
      await click(t, '取消');
      expect(find.text('撤销 DNS 更改'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'DNS / invalid TTL blocked and hidden advanced groups are accessible',
    (t) async {
      await mount(t, networkWidth: 360);
      await click(t, 'DNS');
      for (final name in ['查询偏好', '其他服务器', '监听与缓存']) {
        await click(t, name);
        expect(t.takeException(), isNull);
        await click(t, name);
      }
      final section = find.byKey(const ValueKey('network-Fake-IP'));
      await t.ensureVisible(section);
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: section, matching: find.text('Fake-IP')));
      await t.pumpAndSettle();
      await click(t, '生存时间（秒）');
      await t.enterText(find.byType(TextField), '86401');
      await click(t, '更新草稿');
      expect(find.textContaining('86400'), findsOneWidget);
      await click(t, '取消');
      expect(find.text('撤销 DNS 更改'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Network / duplicate ports, protocol validation and DNS draft isolation',
    (t) async {
      final session = await mount(t, networkWidth: 1200);
      await click(t, 'DNS');
      await click(t, '内置 DNS');
      await click(t, '网络与嗅探');
      await click(t, '监听端口');
      await click(t, 'HTTP 端口');
      await t.enterText(find.byType(TextField), '17890');
      await click(t, '更新草稿');
      expect(find.textContaining('不重复的端口'), findsOneWidget);
      await click(t, '取消');
      await click(t, '嗅探规则');
      await click(t, 'TLS 嗅探端口');
      await t.enterText(find.byType(TextField), '99999');
      await click(t, '更新草稿');
      expect(find.textContaining('请检查端口范围'), findsOneWidget);
      await t.enterText(find.byType(TextField), '443, 8080-8880');
      await click(t, '更新草稿');
      expect(find.text('网络更改尚未应用'), findsOneWidget);
      await click(t, '撤销本页更改');
      expect(find.text('网络更改尚未应用'), findsNothing);
      await t.drag(find.byType(ListView).first, const Offset(0, 700));
      await t.pumpAndSettle();
      await click(t, 'DNS');
      expect(find.text('DNS 更改尚未应用'), findsOneWidget);
      expect(session.calls, isEmpty);
    },
  );
  testWidgets(
    'Network / LAN warning and authentication stays hidden until explicit disclosure',
    (t) async {
      await mount(t, networkWidth: 360);
      await click(t, '网络与嗅探');
      await click(t, '允许局域网连接');
      expect(find.textContaining('局域网访问未设置身份认证'), findsOneWidget);
      await click(t, '访问控制');
      await click(t, '身份认证');
      expect(find.byType(TextField), findsNothing);
      await click(t, '显示并编辑明文');
      await t.enterText(find.byType(TextField), 'local:fixture-only');
      await click(t, '更新草稿');
      expect(find.textContaining('fixture-only'), findsNothing);
      expect(find.textContaining('局域网访问未设置身份认证'), findsNothing);
      await click(t, '身份认证');
      expect(find.byType(TextField), findsNothing);
      await click(t, '取消');
      for (final name in ['连接与出站', 'TUN 高级路由', '高级选项']) {
        await click(t, name);
        expect(t.takeException(), isNull);
        await click(t, name);
      }
    },
  );

  testWidgets(
    'Motion / switching tabs retains the tab bar and toggling retains the switch',
    (t) async {
      await mount(t, networkWidth: 1100);
      final tab = find.byKey(const ValueKey('network-tab-network'));
      final identity = t.element(tab);
      await t.tap(tab);
      await t.pump();
      expect(t.element(tab), same(identity));
      await t.pump(const Duration(milliseconds: 70));
      final fade = find
          .descendant(
            of: find.byType(MeridianPanelMotion),
            matching: find.byType(FadeTransition),
          )
          .first;
      expect(
        t.widget<FadeTransition>(fade).opacity.value,
        inExclusiveRange(0, 1),
      );
      await t.pumpAndSettle();
      final control = find.byType(Switch).first;
      final original = t.element(control);
      final before = t.getCenter(control).dy;
      await t.tap(control);
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      final middle = t.getCenter(control).dy;
      final thumb = find.descendant(
        of: find.byType(MeridianSwitchMotion).first,
        matching: find.byType(PositionedDirectional),
      );
      expect(
        t.widget<PositionedDirectional>(thumb).start,
        inExclusiveRange(8.0, 24.0),
      );
      expect(t.element(control), same(original));
      await t.pumpAndSettle();
      expect(middle, inExclusiveRange(before, t.getCenter(control).dy));
      await t.tap(control);
      await t.pump();
      await t.pump(const Duration(milliseconds: 70));
      expect(t.element(control), same(original));
      await t.pumpAndSettle();
      expect(t.getCenter(control).dy, closeTo(before, 0.1));
      expect(find.text('网络更改尚未应用'), findsNothing);
      await click(t, '嗅探规则');
      await t.tap(find.text('嗅探规则'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      expect(find.text('强制 DNS 映射'), findsOneWidget);
      await t.pumpAndSettle();
      expect(find.text('强制 DNS 映射'), findsNothing);
    },
  );
  testWidgets(
    'Motion / rapid reversal and reduced motion settle without orphan controls',
    (t) async {
      Future<void> render(bool open, {bool reduced = false}) async {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MeridianReveal(
                open: open,
                reduced: reduced,
                builder: () => const SizedBox(height: 160, child: Text('body')),
              ),
            ),
          ),
        );
      }

      await render(false);
      await render(true);
      await t.pump(const Duration(milliseconds: 90));
      final box = find.byType(MeridianReveal);
      final mid = t.getSize(box).height;
      expect(mid, inExclusiveRange(0, 160));
      await render(false);
      expect(t.getSize(box).height, closeTo(mid, 0.1));
      await t.pump(const Duration(milliseconds: 40));
      expect(t.getSize(box).height, lessThan(mid));
      await render(true, reduced: true);
      expect(t.getSize(box).height, 160);
      await render(false, reduced: true);
      expect(find.text('body'), findsNothing);
    },
  );

  testWidgets(
    'Motion / deferred YAML conversion includes the latest changes, not transient values',
    (t) async {
      final session = await mount(t, networkWidth: 1120);
      await click(t, 'DNS');
      await click(t, '内置 DNS');
      await click(t, '网络与嗅探');
      for (var i = 0; i < 3; i++) {
        await t.tap(find.text('域名嗅探'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 45));
      }
      await t.pumpAndSettle();
      await click(t, 'YAML 联动');
      final displayed = t
          .widget<YamlSyncTab>(find.byType(YamlSyncTab))
          .yamlController
          .text;
      final latest = parseFullNetworkDnsConfig(displayed);
      expect(latest.dns.enable, isTrue);
      expect(latest.sniffer.enable, isTrue);
      expect(session.calls, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  Future<void> edit(WidgetTester t, String title, String next) async {
    await click(t, title);
    await t.enterText(find.byType(TextField), next);
    await click(t, '更新草稿');
  }

  testWidgets(
    'Controller / HTTP and TLS consent is scoped to address and credential',
    (t) async {
      await mount(t, networkWidth: 1250);
      await click(t, '外部控制器');
      await edit(t, 'TLS 地址', '192.0.2.8:9443');
      AccessRow consent() => t.widget<AccessRow>(
        find.byWidgetPredicate((w) => w is AccessRow && w.label == '确认外部访问'),
      );
      expect(consent().onTap, isNull);
      await click(t, '访问密钥');
      await edit(t, '编辑密钥', 'fixture-only-credential');
      expect(find.textContaining('fixture-only'), findsNothing);
      expect(consent().value, isFalse);
      await click(t, '确认外部访问');
      await click(t, '取消');
      expect(consent().value, isFalse);
      await click(t, '确认外部访问');
      await click(t, '确认允许');
      expect(consent().value, isTrue);
      await edit(t, 'TLS 地址', '192.0.2.9:9443');
      expect(consent().value, isFalse);
      await click(t, '确认外部访问');
      await click(t, '确认允许');
      await edit(t, '编辑密钥', 'fixture-only-replacement');
      expect(consent().value, isFalse);
      await click(t, '仅限本机');
      expect(find.text('确认外部访问'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Controller / compact editing, masked secret and independent IPC fields',
    (t) async {
      await mount(t, networkWidth: 360);
      await click(t, '外部控制器');
      await click(t, '访问密钥');
      await click(t, '编辑密钥');
      expect(t.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
      await t.tap(find.byTooltip('显示密钥'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(find.byType(TextField)).obscureText, isFalse);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(t.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await click(t, '取消');
      await click(t, '访问密钥');
      await click(t, '本地通信与 DoH');
      await edit(t, 'Windows 命名管道', 'fixture-a');
      await edit(t, 'Unix 套接字', '/tmp/pipe-example');
      await click(t, 'Windows 命名管道');
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'fixture-a',
      );
      await click(t, '取消');
      await click(t, '跨域访问');
      await click(t, '网页控制台');
      await t.drag(find.byType(ListView).first, const Offset(0, 900));
      await t.pumpAndSettle();
      await click(t, '关闭控制器');
      await click(t, '取消');
      await click(t, '撤销本页更改');
      expect(find.text('控制器更改尚未应用'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Link / raw edits survive masking and masked projection is never submitted',
    (t) async {
      final session = await mount(t, networkWidth: 1140);
      await click(t, 'YAML 联动');
      YamlSyncTab readTab() => t.widget<YamlSyncTab>(find.byType(YamlSyncTab));
      expect(readTab().maskSecrets, isTrue);
      await click(t, '查看原文');
      await click(t, '查看并编辑');
      const text =
          'mixed-port: 17555\nallow-lan: false\nsecret: dummy-fixture-secret\ncustom: preserved-extension\n';
      readTab().yamlController.text = text;
      await t.pumpAndSettle();
      await click(t, '隐藏原文');
      expect(readTab().yamlController.text, isNot(contains('fixture')));
      expect(readTab().unsynced, isTrue);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '保存并应用'))
            .onPressed,
        isNull,
      );
      await click(t, '查看原文');
      await click(t, '查看并编辑');
      expect(readTab().yamlController.text, text);
      await click(t, '同步到表单');
      await click(t, '隐藏原文');
      expect(readTab().yamlController.text, contains('17555'));
      expect(readTab().yamlController.text, isNot(contains('fixture')));
      await click(t, '保存并应用');
      expect(session.savedDrafts, [text]);
      expect(find.textContaining('fake-private'), findsNothing);
      await click(t, '回滚上次配置');
      await click(t, '取消');
      expect(session.savedDrafts.length, 1);
      await click(t, '回滚上次配置');
      await click(t, '确认回滚');
      expect(session.savedDrafts.last, contains('17890'));
      expect(session.savedDrafts.length, 2);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Link / narrow editor, failed apply, raw draft masked on background',
    (t) async {
      final session = await mount(t, networkWidth: 360);
      await click(t, 'YAML 联动');
      await t.tap(find.byTooltip('查找'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await click(t, '查看原文');
      await click(t, '查看并编辑');
      YamlSyncTab tab() => t.widget<YamlSyncTab>(find.byType(YamlSyncTab));
      tab().yamlController.text = 'mixed-port: 12223\nsecret: dummy-fixture\n';
      await t.pumpAndSettle();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pumpAndSettle();
      expect(tab().maskSecrets, isTrue);
      expect(tab().yamlController.text, isNot(contains('dummy-fixture')));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await click(t, '查看原文');
      await click(t, '查看并编辑');
      await click(t, '同步到表单');
      session.rejectSave = true;
      await click(t, '保存并应用');
      expect(tab().dirty, isTrue);
      expect(tab().coreValidationResult, contains('应用失败'));
      expect(find.textContaining('fake-private'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Diagnostics / explicit queries only, in-flight guard and masked failure',
    (t) async {
      final session = await mount(t, networkWidth: 360);
      await click(t, 'DNS 诊断');
      await click(t, '默认草稿中的服务器');
      await t.tap(find.byType(ListTile).first);
      await t.pumpAndSettle();
      await click(t, 'TXT');
      expect(session.queries, isEmpty);
      await t.tap(find.text('查询'));
      await t.pump();
      expect(find.text('查询中…'), findsOneWidget);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '查询中…'))
            .onPressed,
        isNull,
      );
      expect(session.queries, [DnsQueryType.txt]);
      session.diagnostic.complete(
        DnsDiagnosticResult(
          success: false,
          domain: 'check.invalid',
          queryType: DnsQueryType.txt,
          server: 'https://invalid.test/fixture-secret',
          protocol: DnsServerProtocol.doh,
          elapsedMs: 40,
          at: DateTime.now(),
          error: 'failed https://invalid.test/fixture-secret',
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('查询失败'), findsOneWidget);
      expect(find.textContaining('fixture-secret'), findsNothing);
      expect(find.textContaining('NOERROR'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Home / unrelated notifications do not rebuild globe, status or access controls',
    (t) async {
      final session = await mount(t);
      final globe = t.widget<FlagGlobe>(find.byType(FlagGlobe));
      final access = t.widget<AccessRow>(find.byType(AccessRow).first);
      final route = t.widget<RouteModeControl>(find.byType(RouteModeControl));
      final chart = t
          .widgetList<RealTimeSpeedChart>(find.byType(RealTimeSpeedChart))
          .firstOrNull;
      session.emit(const []);
      await t.pump();
      expect(t.widget<FlagGlobe>(find.byType(FlagGlobe)), same(globe));
      expect(t.widget<AccessRow>(find.byType(AccessRow).first), same(access));
      expect(
        t.widget<RouteModeControl>(find.byType(RouteModeControl)),
        same(route),
      );
      if (chart != null) {
        expect(
          t.widget<RealTimeSpeedChart>(find.byType(RealTimeSpeedChart)),
          same(chart),
        );
      }
      session.version = 9;
      session.emit(const []);
      await t.pump();
      expect(find.textContaining('不兼容'), findsOneWidget);
      expect(find.byType(FlagGlobe), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
