import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/app_update_models.dart';
import 'package:thewyj_ui_prototype/core/app_version.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/smart_diagnostics_engine.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/ui_terminology.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/real_home_screen.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';
import 'package:thewyj_ui_prototype/widgets/home_controls.dart';

import '../tool/nodes_preview.dart' show ReviewBackend, ReviewState;

void main() {
  test('V2.0 version metadata bumped above V1.5.3', () {
    expect(kMeridianVersionName, '2.0.0');
    expect(kMeridianBuildNumber, 20600);
    expect(kMeridianBuildNumber, greaterThan(20503));
  });

  test('UiTerminology matches owner-approved Simple vs Pro labels', () {
    expect(UiTerminology.outboundMode(MihomoMode.rule, simple: true), '规则');
    expect(UiTerminology.outboundMode(MihomoMode.global, simple: true), '全局');
    expect(UiTerminology.outboundMode(MihomoMode.direct, simple: true), '不代理');
    expect(UiTerminology.outboundMode(MihomoMode.direct, simple: false), '直连');
    expect(UiTerminology.systemProxy(simple: true), '应用网络管理');
    expect(UiTerminology.systemProxy(simple: false), '系统代理');
    expect(UiTerminology.tun(simple: true), '接管设备网络');
    expect(UiTerminology.tun(simple: false), '虚拟网卡 TUN');
    expect(UiTerminology.connectionsTitle(simple: true), '正在联网的应用');
    expect(UiTerminology.connectionsTitle(simple: false), '活跃连接');
    expect(UiTerminology.logsTitle(simple: true), '智能诊断');
    expect(UiTerminology.logsTitle(simple: false), '日志与诊断');
  });

  testWidgets('RouteModeControl uses 1:1:1 equal width in Simple Mode', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);

    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: RouteModeControl(
              value: MihomoMode.rule,
              simple: true,
              onChange: (_) {},
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();

    final rule = t.getRect(find.text('规则'));
    final global = t.getRect(find.text('全局'));
    final direct = t.getRect(find.text('不代理'));
    expect(find.text('不使用代理（直连）'), findsNothing);
    expect(rule.center.dy, closeTo(global.center.dy, 1.0));
    expect(global.center.dy, closeTo(direct.center.dy, 1.0));
    // Equal 1:1:1 slot centers across 350px width (20px..370px).
    expect(global.center.dx - rule.center.dx, closeTo(direct.center.dx - global.center.dx, 2.0));
  });

  testWidgets(
    'Windows Simple Mode first-use hides 启动服务 and keeps + 添加订阅 as single primary CTA',
    (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final state = ReviewState(ReviewBackend(), reviewTab: NavTab.home);
      state.setUiMode(UiMode.simple);
      addTearDown(() async {
        debugDefaultTargetPlatformOverride = null;
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 9));
        state.dispose();
        t.view.reset();
      });

      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1280, 800);
      await t.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.light),
          home: Scaffold(
            body: RealHomeScreen(state: state, isDesktopLayout: true),
          ),
        ),
      );
      await t.pumpAndSettle();

      expect(find.byKey(const ValueKey('home-quick-add-sub')), findsOneWidget);
      expect(find.text('启动服务'), findsNothing);
      expect(find.text('应用网络管理'), findsOneWidget);
      expect(find.text('接管设备网络'), findsOneWidget);
      expect(find.text('不代理'), findsOneWidget);
    },
  );

  test('SimpleDiagnosticsEvaluator covers all 13 required conditions and honest unknown fallback', () {
    final now = DateTime.now();

    // Helper for base snapshot.
    BackendStateSnapshot snap({
      bool coreRunning = true,
      CoreLifecycleStatus lifecycle = CoreLifecycleStatus.running,
      String exitState = 'verified',
      bool androidVpnRunning = false,
      String androidVpnStateLabel = 'stopped',
      bool tunEnabled = false,
      bool tunAdapterUp = false,
      bool sysProxyEnabled = false,
      bool sysProxyOwned = false,
      bool sysProxyRecovery = false,
      String selectedNode = 'Node A',
      Map<String, ProxyDelayResult> delays = const {},
      List<BackendProxyGroupSummary> groups = const [],
      String selectedProfileId = 'p1',
    }) {
      return BackendStateSnapshot(
        contractVersion: 1,
        coreRunning: coreRunning,
        coreLifecycle: lifecycle,
        outboundMode: MihomoMode.rule,
        exit: BackendExitStatus(
          verificationState: exitState,
          displayIp: '',
        ),
        androidVpnRunning: androidVpnRunning,
        androidVpnStateLabel: androidVpnStateLabel,
        activeSubscription: null,
        tun: BackendTunState(
          supported: true,
          enabled: tunEnabled,
          adapterUp: tunAdapterUp,
          deviceName: 'Meridian-TUN',
          stack: 'mixed',
          isElevatedAdmin: false,
          busy: false,
        ),
        systemProxy: BackendSystemProxyState(
          supported: true,
          enabled: sysProxyEnabled,
          owner: sysProxyOwned
              ? SystemProxyOwner.meridian
              : sysProxyEnabled
              ? SystemProxyOwner.external
              : SystemProxyOwner.none,
          mode: SystemProxyMode.manual,
          hasPendingRecovery: sysProxyRecovery,
        ),
        selectedGroupName: '',
        selectedNodeName: selectedNode,
        nodeDelays: delays,
        groups: groups,
        traffic: const BackendTrafficSummary(
          uploadBytesPerSec: 0,
          downloadBytesPerSec: 0,
          totalUploadBytes: 0,
          totalDownloadBytes: 0,
        ),
        operation: BackendOperationState.idle,
        userErrorMessage: '',
        diagnostics: const BackendDiagnosticsDetail(),
        profileApplyState: BackendProfileApplyState(
          selectedProfileId: selectedProfileId,
        ),
      );
    }

    // 1. Offline
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(exitState: 'offline'),
        baseFindings: const [],
        logs: const [],
        isAndroid: false,
      ).map((e) => e.id),
      contains('device_offline'),
    );

    // 2. Subscription download failed
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(),
        baseFindings: const [],
        logs: const [],
        isAndroid: false,
        profiles: [
          SubscriptionProfile(
            id: 'p1',
            name: 'Sub',
            sourceType: SubscriptionSourceType.remoteUrl,
            url: 'https://example.invalid/s',
            cachedYamlPath: 'a.yaml',
            lastUpdateSucceeded: false,
            lastError: 'HTTP 502',
          ),
        ],
      ).map((e) => e.id),
      contains('subscription_download_failed'),
    );

    // 3. Subscription format error
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(),
        baseFindings: [
          DiagnosticFinding(
            id: 'config_validation_error',
            domain: DiagnosticDomain.configError,
            severity: DiagnosticSeverity.critical,
            title: 'yaml',
            summary: 'bad yaml',
            suggestion: 'fix',
            sampleLine: 'yaml: line 3',
            occurrenceCount: 1,
            lastSeen: now,
          ),
        ],
        logs: const [],
        isAndroid: false,
      ).map((e) => e.id),
      contains('subscription_format_error'),
    );

    // 4. Subscription empty nodes
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(selectedProfileId: 'p1'),
        baseFindings: const [],
        logs: const [],
        isAndroid: false,
        profiles: const [
          SubscriptionProfile(
            id: 'p1',
            name: 'Empty',
            sourceType: SubscriptionSourceType.remoteUrl,
            cachedYamlPath: 'a.yaml',
            proxyCount: 0,
            lastUpdateSucceeded: true,
          ),
        ],
      ).map((e) => e.id),
      contains('subscription_empty_nodes'),
    );

    // 5. Current node unreachable
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(
          selectedNode: 'HK',
          delays: {
            'HK': const ProxyDelayResult(state: ProxyDelayState.timeout),
          },
        ),
        baseFindings: const [],
        logs: const [],
        isAndroid: false,
      ).map((e) => e.id),
      contains('node_dial_failure'),
    );

    // 6. Android VPN permission missing
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(androidVpnStateLabel: 'error'),
        baseFindings: const [],
        logs: const [],
        isAndroid: true,
        androidVpnError: 'VPN 授权被拒绝',
      ).map((e) => e.id),
      contains('android_vpn_permission'),
    );

    // 7. Windows takeover permission insufficient
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(),
        baseFindings: const [],
        logs: const [],
        isAndroid: false,
        activeCoreError: 'TUN 权限不足，需要管理员授权',
      ).map((e) => e.id),
      contains('windows_takeover_permission'),
    );

    // 8. Other proxy conflict
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(sysProxyEnabled: true, sysProxyOwned: false),
        baseFindings: const [],
        logs: const [],
        isAndroid: false,
      ).map((e) => e.id),
      contains('proxy_conflict'),
    );

    // 9. DNS failure
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(),
        baseFindings: [
          DiagnosticFinding(
            id: 'dns_timeout_or_servfail',
            domain: DiagnosticDomain.dnsFailure,
            severity: DiagnosticSeverity.warning,
            title: 'dns',
            summary: 'timeout',
            suggestion: 'fix',
            sampleLine: 'SERVFAIL',
            occurrenceCount: 1,
            lastSeen: now,
          ),
        ],
        logs: const [],
        isAndroid: false,
      ).map((e) => e.id),
      contains('dns_failure'),
    );

    // 10. Core error
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(
          coreRunning: false,
          lifecycle: CoreLifecycleStatus.error,
        ),
        baseFindings: const [],
        logs: const [],
        isAndroid: false,
      ).map((e) => e.id),
      contains('core_error'),
    );

    // 11. Takeover state mismatch
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(tunEnabled: true, tunAdapterUp: false),
        baseFindings: const [],
        logs: const [],
        isAndroid: false,
      ).map((e) => e.id),
      contains('takeover_state_mismatch'),
    );

    // 12. Update failed
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(),
        baseFindings: const [],
        logs: const [],
        isAndroid: false,
        updateState: const AppUpdateState(
          status: AppUpdateStatus.failed,
          currentVersion: kMeridianSemanticVersion,
          platform: 'windows',
          arch: 'x64',
          variant: 'setup',
          errorMessage: '网络中断',
        ),
      ).map((e) => e.id),
      contains('update_failed'),
    );

    // 13. Profiles index load failed
    expect(
      SimpleDiagnosticsEvaluator.evaluate(
        snapshot: snap(),
        baseFindings: const [],
        logs: const [],
        isAndroid: false,
        profilesLoadFailed: true,
      ).map((e) => e.id),
      contains('profiles_index_load_failed'),
    );

    // Explicit honest unknown fallback (no fabricated cause)
    final unknown = SimpleDiagnosticsEvaluator.evaluate(
      snapshot: snap(),
      baseFindings: const [],
      logs: const [],
      isAndroid: false,
      activeCoreError: 'mystery_code_999',
    );
    expect(unknown, hasLength(1));
    expect(unknown.first.causeConfirmed, isFalse);
    expect(unknown.first.cause, '暂未确定原因');
  });

  testWidgets('Restore recommended settings preserves data and rolls back on failure', (
    t,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final state = ReviewState(ReviewBackend(), reviewTab: NavTab.home);
    final core = state.coreSession!;
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 9));
      state.dispose();
    });

    // Customize settings away from defaults.
    core.systemProxy.setProxyMode(SystemProxyMode.pac);
    core.systemProxy.setBypassDomains(['custom.example.org']);
    core.tunManager.updateConfig(
      const WindowsTunConfig(stack: 'gvisor', mtu: 1400, enableIpv6: true),
    );
    core.toggleFavoriteNode('HK-01');

    // Inject failure -> must automatically roll back!
    final failed = await t.runAsync(
      () => core.restoreRecommendedNetworkSettings(
        onBeforeVerify: () async => throw StateError('simulated verify failure'),
      ),
    );
    expect(failed!.success, isFalse);
    expect(failed.rolledBack, isTrue);
    expect(core.systemProxy.mode, SystemProxyMode.pac);
    expect(core.systemProxy.bypassDomains, ['custom.example.org']);
    expect(core.tunManager.config.stack, 'gvisor');
    expect(core.tunManager.config.mtu, 1400);
    expect(core.nodePrefs.favorites, contains('HK-01'));

    // Normal restore -> restores safe defaults while preserving favorites!
    final ok = await t.runAsync(() => core.restoreRecommendedNetworkSettings());
    expect(ok!.success, isTrue);
    expect(ok.rolledBack, isFalse);
    expect(core.systemProxy.mode, SystemProxyMode.manual);
    expect(core.tunManager.config.stack, 'mixed');
    expect(core.tunManager.config.autoRoute, isTrue);
    expect(core.tunManager.config.strictRoute, isTrue);
    expect(core.tunManager.config.enableIpv6, isFalse);
    expect(core.nodePrefs.favorites, contains('HK-01'));
  });

  test('ProfileManager retryLoadProfilesIndex preserves corrupt file and recovers from .previous', () async {
    final dir = Directory.systemTemp.createTempSync('meridian-v20-pm-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final indexFile = File('${dir.path}${Platform.pathSeparator}profiles.json');
    const corrupt = '{not valid json';
    indexFile.writeAsStringSync(corrupt);

    final pm = ProfileManager(
      storageDir: dir.path,
      enableAutoUpdateTimer: false,
    );
    await pm.initialize();
    expect(pm.profilesLoadFailed, isTrue);
    // Corrupt primary evidence must be quarantined safely (never erased).
    final quarantined = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('profiles.json.corrupt.'))
        .toList();
    expect(quarantined, isNotEmpty);
    expect(quarantined.first.readAsStringSync(), corrupt);

    // Retry while neither valid primary nor .previous exists -> stays protected.
    expect(await pm.retryLoadProfilesIndex(), isFalse);
    expect(pm.profilesLoadFailed, isTrue);

    // Provide healthy .previous backup -> non-destructive retry recovers cleanly.
    final prevFile = File('${indexFile.path}.previous');
    prevFile.writeAsStringSync(
      '{"activeProfileId":"local_1","profiles":[{"id":"local_1","name":"保留配置","sourceType":"localFile","cachedYamlPath":""}]}',
    );
    expect(await pm.retryLoadProfilesIndex(), isTrue);
    expect(pm.profilesLoadFailed, isFalse);
    expect(pm.profiles.map((p) => p.name), contains('保留配置'));
  });

  testWidgets('Dual-mode switching keeps core, mode, node and settings uninterrupted', (
    t,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final state = ReviewState(ReviewBackend(), reviewTab: NavTab.home);
    state.setUiMode(UiMode.simple);
    final core = state.coreSession!;
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 9));
      state.dispose();
    });

    await t.runAsync(() async {
      await core.startCore();
      await core.refreshProxies();
      await core.setOutboundMode(MihomoMode.global);
    });
    final beforeRunning = core.backendState.coreRunning;
    final beforeMode = core.backendState.outboundMode;
    final beforeNode = core.backendState.selectedNodeName;
    final beforeGroup = core.backendState.selectedGroupName;

    state.setUiMode(UiMode.pro);
    expect(core.backendState.coreRunning, beforeRunning);
    expect(core.backendState.outboundMode, beforeMode);
    expect(core.backendState.selectedNodeName, beforeNode);
    expect(core.backendState.selectedGroupName, beforeGroup);

    state.setUiMode(UiMode.simple);
    expect(core.backendState.coreRunning, beforeRunning);
    expect(core.backendState.outboundMode, beforeMode);
    expect(core.backendState.selectedNodeName, beforeNode);
    expect(core.backendState.selectedGroupName, beforeGroup);
  });

  test('New user can add subscription and connect with safe defaults without touching advanced settings', () async {
    final dir = Directory.systemTemp.createTempSync('meridian-v20-oob-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    // Isolate from the host machine's %APPDATA%\Meridian\config.yaml orphan
    // recovery check by seeding an explicit empty profiles.json.
    File('${dir.path}${Platform.pathSeparator}profiles.json')
        .writeAsStringSync('{"activeProfileId":"","profiles":[]}');
    final pm = ProfileManager(
      storageDir: dir.path,
      enableAutoUpdateTimer: false,
    );
    await pm.initialize();
    expect(pm.profiles, isEmpty);

    // Brand-new user pastes a valid subscription YAML — zero advanced settings touched.
    const validSubYaml = '''
proxies:
  - name: "Sample HK"
    type: ss
    server: 198.51.100.10
    port: 443
    cipher: aes-128-gcm
    password: synthetic-test-password
proxy-groups:
  - name: "手动选择"
    type: select
    proxies:
      - "Sample HK"
      - DIRECT
rules:
  - MATCH,手动选择
''';
    final profile = await pm.importFromText(
      text: validSubYaml,
      name: '新手测试订阅',
    );
    expect(profile.proxyCount, greaterThan(0));
    expect(pm.activeProfileId, profile.id);
    expect(pm.activeProfile?.name, '新手测试订阅');

    // Recommended defaults remain safe and compatible out-of-box.
    const defaultTun = WindowsTunConfig();
    expect(defaultTun.stack, 'mixed');
    expect(defaultTun.autoRoute, isTrue);
    expect(defaultTun.strictRoute, isTrue);
    expect(defaultTun.autoDetectInterface, isTrue);
    expect(defaultTun.enableIpv6, isFalse);
  });

  test('Existing user custom configs survive V2.0 initialization untouched', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });
    final dir = Directory.systemTemp.createTempSync('meridian-v20-upgrade-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final profilesDir = Directory('${dir.path}${Platform.pathSeparator}profiles')
      ..createSync(recursive: true);
    final yamlFile = File('${profilesDir.path}${Platform.pathSeparator}user_pro_01.yaml')
      ..writeAsStringSync('''
proxies:
  - name: "Custom Node"
    type: ss
    server: 203.0.113.20
    port: 8443
    cipher: aes-128-gcm
    password: synthetic-user-password
proxy-groups:
  - name: "PRO"
    type: select
    proxies:
      - "Custom Node"
rules:
  - MATCH,PRO
''');
    File('${dir.path}${Platform.pathSeparator}profiles.json').writeAsStringSync(
      '{"activeProfileId":"user_pro_01","profiles":[{"id":"user_pro_01","name":"我的自定义订阅","sourceType":"localFile","cachedYamlPath":"${yamlFile.path.replaceAll('\\', '\\\\')}","proxyCount":1,"groupCount":1,"ruleCount":1}]}',
    );

    final pm = ProfileManager(
      storageDir: dir.path,
      enableAutoUpdateTimer: false,
    );
    await pm.initialize();
    expect(pm.profilesLoadFailed, isFalse);
    expect(pm.activeProfileId, 'user_pro_01');
    expect(pm.activeProfile?.name, '我的自定义订阅');
    expect(pm.activeProfile?.proxyCount, 1);

    // Custom runtime settings stay untouched when not explicitly restored.
    final state = ReviewState(ReviewBackend(), reviewTab: NavTab.home);
    addTearDown(state.dispose);
    final core = state.coreSession!;
    core.systemProxy.setProxyMode(SystemProxyMode.pac);
    core.systemProxy.setBypassDomains(['intranet.local']);
    core.tunManager.updateConfig(
      const WindowsTunConfig(stack: 'gvisor', mtu: 1420, enableIpv6: true),
    );
    core.toggleFavoriteNode('Custom Node');

    state.setUiMode(UiMode.simple);
    state.setUiMode(UiMode.pro);
    expect(core.systemProxy.mode, SystemProxyMode.pac);
    expect(core.systemProxy.bypassDomains, ['intranet.local']);
    expect(core.tunManager.config.stack, 'gvisor');
    expect(core.tunManager.config.mtu, 1420);
    expect(core.tunManager.config.enableIpv6, isTrue);
    expect(core.nodePrefs.favorites, contains('Custom Node'));
  });
}
