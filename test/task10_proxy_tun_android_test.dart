import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/android_mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';

class _FakeWinInetAdapter implements WinInetAdapter {
  _FakeWinInetAdapter({
    this.snapshot = const WinInetSnapshot(),
    this.listeners = const [],
    this.alivePids = const {},
    this.otherProcs = const [],
  });

  @override
  bool isSupported = true;

  WinInetSnapshot snapshot;
  List<ListeningPortOwner> listeners;
  Set<int> alivePids;
  List<String> otherProcs;
  int applyCount = 0;

  @override
  WinInetSnapshot queryCurrentProxy() => snapshot;

  @override
  bool applyManualProxy({
    required String host,
    required int port,
    required String bypassList,
  }) {
    applyCount++;
    snapshot = WinInetSnapshot(
      flags: WinInetSnapshot.proxyTypeDirect | WinInetSnapshot.proxyTypeProxy,
      proxyServer: '$host:$port',
      proxyOverride: bypassList,
      autoConfigUrl: '',
    );
    return true;
  }

  @override
  bool applyPacProxy({required String pacUrl}) {
    applyCount++;
    snapshot = WinInetSnapshot(
      flags: WinInetSnapshot.proxyTypeDirect |
          WinInetSnapshot.proxyTypeAutoProxyUrl,
      autoConfigUrl: pacUrl,
    );
    return true;
  }

  @override
  bool applySnapshot(WinInetSnapshot next) {
    applyCount++;
    snapshot = next;
    return true;
  }

  @override
  bool disableProxy() {
    applyCount++;
    snapshot = const WinInetSnapshot(flags: WinInetSnapshot.proxyTypeDirect);
    return true;
  }

  @override
  List<ListeningPortOwner> listListeningPorts({int? filterPort}) => [
    for (final l in listeners)
      if (filterPort == null || l.port == filterPort) l,
  ];

  @override
  bool isPidAlive(int pid) => alivePids.contains(pid);

  @override
  List<String> detectOtherProxyProcesses({int? ownCorePid}) => otherProcs;
}

class _FakeTunEnvironment implements WindowsTunEnvironment {
  _FakeTunEnvironment({
    this.elevated = false,
    List<WindowsNetworkAdapter>? adapters,
  }) : adapters = adapters ??
            const [
              WindowsNetworkAdapter(
                index: 1,
                name: 'Ethernet',
                description: 'Realtek PCIe',
                isUp: true,
                ipv4Addresses: ['192.168.1.20'],
              ),
            ];

  @override
  bool isSupported = true;
  bool elevated;
  List<WindowsNetworkAdapter> adapters;
  Set<int> alivePids = const {};
  int elevationRequests = 0;

  @override
  WindowsTunPrivilegeStatus checkPrivilege() => WindowsTunPrivilegeStatus(
    isElevatedAdmin: elevated,
    helperServicePresent: false,
    helperServiceRunning: false,
  );

  @override
  List<WindowsNetworkAdapter> listAdapters() => adapters;

  @override
  List<WindowsRouteEntry> listDefaultRoutes() => const [];

  @override
  List<String> detectOtherProxyProcesses() => const [];

  @override
  ElevationLaunchResult requestElevationRelaunchWithStatus({
    List<String> extraArgs = const [],
  }) => ElevationLaunchResult(
    status: requestElevationRelaunch()
        ? ElevationLaunchStatus.accepted
        : ElevationLaunchStatus.userCancelled,
  );

  @override
  bool requestElevationRelaunch() {
    elevationRequests++;
    return true;
  }

  @override
  bool isPidAlive(int pid) => alivePids.contains(pid);
}

void main() {
  group('Windows System Proxy (WinINet bypass, conflict, PAC, recovery)', () {
    test('normalizes bypass list safely for WinINet', () {
      final normalized = WinInetBypassHelper.normalizeBypassList([
        ' localhost ',
        'example.test/',
        'example.test',
        ' ::1 ',
        'fe80::1',
        '[fd00::1]',
        '<local>',
        '<local>',
        '/',
      ]);
      expect(
        normalized,
        'localhost;example.test;[::1];[fe80::1];[fd00::1];<local>',
      );
      expect(WinInetBypassHelper.envCommand(17890, shell: 'cmd'), contains('17890'));
      expect(WinInetBypassHelper.envCommand(17890, shell: 'powershell'), contains('\$env:all_proxy'));
      expect(WinInetBypassHelper.defaultPacScript(port: 17890), contains('FindProxyForURL'));
    });

    test('refuses to hijack occupied port or existing third-party system proxy', () async {
      final dir = await Directory.systemTemp.createTemp('thewyj_t10_sp_conflict_');
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final adapter = _FakeWinInetAdapter(
        snapshot: const WinInetSnapshot(
          flags: WinInetSnapshot.proxyTypeDirect | WinInetSnapshot.proxyTypeProxy,
          proxyServer: '127.0.0.1:7890',
        ),
        listeners: const [
          ListeningPortOwner(
            port: 17890,
            pid: 9999,
            isIpv6: false,
            processName: 'other-proxy.exe',
          ),
        ],
        otherProcs: const ['Clash Party (PID 9999, :7890)'],
      );
      final mgr = WindowsSystemProxyManager(
        adapter: adapter,
        journal: ProxyRecoveryJournal(fileOverride: File('${dir.path}/j.json')),
      );
      addTearDown(mgr.dispose);

      final res = await mgr.enable(port: 17890, coreRunning: true, ownCorePid: 1234);
      expect(res.success, isFalse);
      expect(adapter.applyCount, 0);
      expect(mgr.conflictReport?.portOccupiedByOther, isTrue);
      expect(mgr.conflictReport?.systemProxySetByOther, isTrue);
      expect(mgr.conflictReport?.warnings, isNotEmpty);

      // Clear port conflict, existing WinINet proxy still blocks silent override.
      adapter.listeners = const [];
      final res2 = await mgr.enable(port: 17890, coreRunning: true, ownCorePid: 1234);
      expect(res2.success, isFalse);
      expect(adapter.applyCount, 0);
    });

    test('manual enable writes journal, disables & restores exact pre-takeover snapshot', () async {
      final dir = await Directory.systemTemp.createTemp('thewyj_t10_sp_manual_');
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      const orig = WinInetSnapshot(
        flags: WinInetSnapshot.proxyTypeDirect,
        proxyServer: '',
        proxyOverride: 'corp.local;<local>',
      );
      final journalFile = File('${dir.path}/sysproxy_journal.json');
      final adapter = _FakeWinInetAdapter(snapshot: orig);
      final mgr = WindowsSystemProxyManager(
        adapter: adapter,
        journal: ProxyRecoveryJournal(fileOverride: journalFile),
        currentPidOverride: 4242,
      );
      addTearDown(mgr.dispose);

      final onRes = await mgr.enable(port: 17890, coreRunning: true);
      expect(onRes.success, isTrue);
      expect(mgr.isSystemProxyActuallyEnabled, isTrue);
      expect(mgr.appliedByUs, isTrue);
      expect(adapter.snapshot.proxyServer, '127.0.0.1:17890');
      expect(await journalFile.exists(), isTrue);

      final offRes = await mgr.disableAndRestore();
      expect(offRes.success, isTrue);
      expect(mgr.isSystemProxyActuallyEnabled, isFalse);
      expect(mgr.appliedByUs, isFalse);
      expect(adapter.snapshot.proxyOverride, 'corp.local;<local>');
      expect(await journalFile.exists(), isFalse);
    });

    test('PAC mode serves live loopback script and stops cleanly', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);
      final dir = await Directory.systemTemp.createTemp('thewyj_t10_sp_pac_');
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final adapter = _FakeWinInetAdapter();
      final mgr = WindowsSystemProxyManager(
        adapter: adapter,
        journal: ProxyRecoveryJournal(fileOverride: File('${dir.path}/j.json')),
      );
      addTearDown(mgr.dispose);

      mgr.setProxyMode(SystemProxyMode.pac);
      final res = await mgr.enable(port: 17890, coreRunning: true);
      expect(res.success, isTrue);
      expect(adapter.snapshot.isPacEnabled, isTrue);
      final pacResp = await http.get(Uri.parse(adapter.snapshot.autoConfigUrl));
      expect(pacResp.statusCode, 200);
      expect(pacResp.body, contains('FindProxyForURL'));
      expect(pacResp.body, contains('127.0.0.1:17890'));

      await mgr.disableAndRestore();
      expect(adapter.snapshot.isPacEnabled, isFalse);
    });

    test('detects and restores stale recovery journal after simulated crash', () async {
      final dir = await Directory.systemTemp.createTemp('thewyj_t10_sp_crash_');
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final journalFile = File('${dir.path}/j.json');
      final journal = ProxyRecoveryJournal(fileOverride: journalFile);
      await journal.write(
        const ProxyRecoveryRecord(
          originalSnapshot: WinInetSnapshot(flags: WinInetSnapshot.proxyTypeDirect),
          appliedByPid: 55555, // dead PID
          appliedMode: SystemProxyMode.manual,
          appliedPort: 17890,
          appliedAtIso: '2026-12-30T00:00:00Z',
        ),
      );

      final adapter = _FakeWinInetAdapter(
        snapshot: const WinInetSnapshot(
          flags: WinInetSnapshot.proxyTypeDirect | WinInetSnapshot.proxyTypeProxy,
          proxyServer: '127.0.0.1:17890',
        ),
        alivePids: const {}, // 55555 is dead
      );
      final mgr = WindowsSystemProxyManager(
        adapter: adapter,
        journal: journal,
        currentPidOverride: 10001,
      );
      addTearDown(mgr.dispose);

      await mgr.refreshStatus(targetPort: 17890, checkRecoveryJournal: true);
      expect(mgr.pendingRecoveryRecord, isNotNull);

      final recRes = await mgr.recoverFromAbnormalExit();
      expect(recRes.success, isTrue);
      expect(adapter.snapshot.isAnyProxyEnabled, isFalse);
      expect(mgr.pendingRecoveryRecord, isNull);
      expect(await journalFile.exists(), isFalse);
    });
  });

  group('Windows TUN lifecycle, conflict protection, rollback & coexistence', () {
    test('validates config, checks privilege, blocks foreign TUN, rolls back on failure', () async {
      final dir = await Directory.systemTemp.createTemp('thewyj_t10_tun_');
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final env = _FakeTunEnvironment(elevated: false);
      final tun = WindowsTunManager(
        environment: env,
        journalFileOverride: File('${dir.path}/tun.json'),
      );
      addTearDown(tun.dispose);

      // Invalid CIDR rejected before core call.
      expect(
        const WindowsTunConfig(routeExcludeAddress: ['not-a-cidr']).validate(),
        isNotNull,
      );

      // Non-admin blocked cleanly.
      var coreCalls = 0;
      final permRes = await tun.enable(
        coreRunning: true,
        applyToCore: (cfg) async {
          coreCalls++;
          return (success: true, error: '');
        },
      );
      expect(permRes.success, isFalse);
      expect(permRes.message, contains('权限不足'));
      expect(coreCalls, 0);

      // Elevated but foreign TUN adapter active -> blocked cleanly.
      env.elevated = true;
      env.adapters = const [
        WindowsNetworkAdapter(
          index: 9,
          name: 'Mihomo-Other',
          description: 'Wintun Userspace Tunnel',
          isUp: true,
          ifType: 53,
        ),
      ];
      final conflictRes = await tun.enable(
        coreRunning: true,
        applyToCore: (_) async {
          coreCalls++;
          return (success: true, error: '');
        },
      );
      expect(conflictRes.success, isFalse);
      expect(conflictRes.message, contains('冲突'));
      expect(coreCalls, 0);

      // Core accepts config, adapter comes UP, network switch fires, disable cleans up.
      env.adapters = const [
        WindowsNetworkAdapter(
          index: 1,
          name: 'Ethernet',
          description: 'Realtek',
          isUp: true,
          ipv4Addresses: ['192.168.1.20'],
        ),
      ];
      var switchCount = 0;
      tun.onNetworkChanged = () => switchCount++;
      final okRes = await tun.enable(
        coreRunning: true,
        applyToCore: (cfg) async {
          if (cfg['enable'] == true) {
            env.adapters = const [
              WindowsNetworkAdapter(
                index: 1,
                name: 'Ethernet',
                description: 'Realtek',
                isUp: true,
                ipv4Addresses: ['192.168.1.20'],
              ),
              WindowsNetworkAdapter(
                index: 2,
                name: 'TheWYJ-TUN',
                description: 'Wintun Tunnel',
                isUp: true,
                ifType: 53,
                ipv4Addresses: ['172.19.0.1'],
              ),
            ];
          } else {
            env.adapters = const [
              WindowsNetworkAdapter(
                index: 1,
                name: 'Ethernet',
                description: 'Realtek',
                isUp: true,
                ipv4Addresses: ['192.168.1.20'],
              ),
            ];
          }
          return (success: true, error: '');
        },
      );
      expect(okRes.success, isTrue);
      expect(tun.isEnabled, isTrue);

      // Simulate host switching Wi-Fi/subnet.
      env.adapters = const [
        WindowsNetworkAdapter(
          index: 5,
          name: 'Wi-Fi',
          description: 'Intel AX',
          isUp: true,
          ipv4Addresses: ['10.0.0.8'],
        ),
        WindowsNetworkAdapter(
          index: 2,
          name: 'TheWYJ-TUN',
          description: 'Wintun Tunnel',
          isUp: true,
          ifType: 53,
          ipv4Addresses: ['172.19.0.1'],
        ),
      ];
      await tun.refreshEnvironment();
      expect(switchCount, 1);

      final offRes = await tun.disable(
        applyToCore: (cfg) async {
          env.adapters = const [];
          return (success: true, error: '');
        },
      );
      expect(offRes.success, isTrue);
      expect(tun.isEnabled, isFalse);
    });

    test('read-only native host inspection succeeds without mutating WinINet', () {
      if (!Platform.isWindows) return;
      final adapter = NativeWinInetAdapter();
      final snap = adapter.queryCurrentProxy();
      expect(snap.readSucceeded, isTrue);
      final listeners = adapter.listListeningPorts();
      expect(listeners, isA<List<ListeningPortOwner>>());
      final tunEnv = NativeWindowsTunEnvironment();
      final adapters = tunEnv.listAdapters();
      expect(adapters, isNotEmpty);
      final priv = tunEnv.checkPrivilege();
      expect(priv.summaryLabel, isNotEmpty);
    });
  });

  group('Android VPN config & UI regression guards', () {
    test('AndroidVpnConfig serializes access control safely', () {
      const cfg = AndroidVpnConfig(
        ipv6: true,
        dnsHijacking: true,
        accessControlMode: AndroidAccessControlMode.reject,
        accessControlPackages: {'com.example.b', 'com.example.a'},
      );
      final map = cfg.toChannelMap(port: 17890);
      expect(map['accessControlMode'], 'reject');
      expect(map['accessControlPackages'], ['com.example.a', 'com.example.b']);
      expect(map['port'], 17890);
    });

    testWidgets('RealConnectionPhase.notImplemented NEVER renders 网络离线 and RealNetworkScreen has zero overflow', (tester) async {
      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        initialUiMode: UiMode.pro,
        preferencesStore: InMemoryUiPreferencesStore(),
        mihomoBackend: UnsupportedPlatformMihomoBackend(
          platformReason: 'Test unimplemented backend',
        ),
      );
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      state.coreSession!.probeInitialNetworkExit();
      await tester.pump(const Duration(milliseconds: 200));
      expect(state.coreSession!.phase, RealConnectionPhase.notImplemented);
      expect(find.text('网络离线'), findsNothing);
      expect(find.text('当前设备不支持出口验证'), findsOneWidget);

      // Navigate to real Network & DNS page on mobile (360x780) & desktop (1280x760).
      state.setTab(NavTab.networkDns);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(1280, 760);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('系统代理'), findsOneWidget);
      expect(find.text('虚拟网卡 TUN'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
