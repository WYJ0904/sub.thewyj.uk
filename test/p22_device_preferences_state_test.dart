import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/android_mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/core/windows_desktop_bridge.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';

class _FakeBackend implements MihomoBackend {
  bool running = false;

  @override
  bool get isSupported => true;

  @override
  bool get isRunning => running;

  @override
  int? get corePid => running ? 1234 : null;

  @override
  int get activeMixedPort => 17890;

  @override
  String? get activeConfigPath => null;

  @override
  String? get activeHomeDir => null;

  @override
  Stream<CoreLogEntry> get logs => const Stream.empty();

  @override
  Stream<CoreLifecycleStatus> get statusStream => const Stream.empty();

  @override
  Stream<CoreDnsQueryEntry> get dnsQueries => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeWinBridge extends WindowsDesktopBridge {
  _FakeWinBridge({this.supported = true});

  final bool supported;
  bool launchEnabled = false;
  bool trayCreated = true;
  String closePolicy = 'ask';
  bool closeToTray = false;
  int hideCalls = 0;
  bool failLaunchWrite = false;

  @override
  bool get isSupported => supported;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> updateTray(WindowsTraySnapshot snapshot) async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<Map<String, dynamic>?> getDevicePrefState() async {
    if (!supported) return null;
    return {
      'launchEnabled': launchEnabled,
      'launchQueryStatus': 0,
      'trayEnabled': trayCreated,
      'trayCreated': trayCreated,
      'closePolicy': closePolicy,
      'closeToTray': closeToTray,
    };
  }

  @override
  Future<Map<String, dynamic>> setLaunchAtStartup(bool enabled) async {
    if (failLaunchWrite) {
      return {
        'ok': false,
        'enabled': launchEnabled,
        'errorCode': 'win32_reg_error_5',
        'message': '写入 Windows 启动项注册表失败',
      };
    }
    launchEnabled = enabled;
    return {
      'ok': true,
      'enabled': launchEnabled,
      'errorCode': '',
      'message': '已更新启动项',
    };
  }

  @override
  Future<Map<String, dynamic>> setTrayEnabled(bool enabled) async {
    trayCreated = enabled;
    if (!enabled && closePolicy == 'tray') {
      closeToTray = false;
    }
    return {
      'ok': true,
      'enabled': trayCreated,
      'closeToTray': closeToTray,
      'errorCode': '',
      'message': enabled ? '系统托盘已启用' : '系统托盘已关闭',
    };
  }

  @override
  Future<Map<String, dynamic>> setClosePolicy(String policy) async {
    closePolicy = policy;
    final trayMissing = policy == 'tray' && !trayCreated;
    closeToTray = policy == 'tray' && trayCreated;
    return {
      'ok': !trayMissing,
      'policy': closePolicy,
      'closeToTray': closeToTray,
      'errorCode': trayMissing ? 'tray_disabled_or_unavailable' : '',
      'message': trayMissing ? '托盘未启用，不会隐藏窗口' : '已更新关闭策略',
    };
  }

  @override
  Future<bool> setCloseToTray(bool enabled) async {
    if (enabled && !trayCreated) return false;
    closeToTray = enabled;
    if (enabled) {
      closePolicy = 'tray';
    } else if (closePolicy == 'tray') {
      closePolicy = 'exit';
    }
    return true;
  }

  @override
  Future<bool> hideWindow() async {
    if (!trayCreated) return false;
    hideCalls++;
    return true;
  }
}

class _FakeAndroidBackend extends AndroidMihomoBackend {
  bool granted = false;
  bool speedEnabled = false;
  bool hideRecents = false;

  @override
  Stream<Map<String, dynamic>> get vpnStateEvents => const Stream.empty();

  @override
  Stream<CoreLogEntry> get logs => const Stream.empty();

  @override
  Stream<CoreLifecycleStatus> get statusStream => const Stream.empty();

  @override
  Stream<CoreDnsQueryEntry> get dnsQueries => const Stream.empty();

  @override
  Future<Map<String, dynamic>?> getDevicePrefState() async => {
    'notificationsGranted': granted,
    'notificationsRequiresPermission': true,
    'notificationsPreferred': true,
    'speedNotificationEnabled': speedEnabled,
    'hideRecentsEnabled': hideRecents,
  };

  @override
  Future<Map<String, dynamic>> setNotificationEnabled(bool enabled) async {
    if (enabled && !granted) {
      return {
        'ok': false,
        'awaitingPermission': true,
        'granted': false,
        'enabled': false,
        'errorCode': 'permission_required',
        'message': '请在系统弹窗中允许通知权限',
      };
    }
    return {
      'ok': true,
      'awaitingPermission': false,
      'granted': granted,
      'enabled': enabled && granted,
      'errorCode': '',
      'message': 'ok',
    };
  }

  @override
  Future<Map<String, dynamic>> setSpeedNotificationEnabled(bool enabled) async {
    speedEnabled = enabled;
    return {'ok': true, 'enabled': enabled, 'errorCode': '', 'message': 'ok'};
  }

  @override
  Future<Map<String, dynamic>> setHideRecentsEnabled(bool enabled) async {
    hideRecents = enabled;
    return {'ok': true, 'enabled': enabled, 'errorCode': '', 'message': 'ok'};
  }
}

void main() {
  group('P22-1 Windows device preferences & close policy coordination', () {
    test('reports real Windows states, honest failures, and pendingRestart for minimized', () async {
      final win = _FakeWinBridge(supported: true);
      final session = CoreSessionController(
        backend: _FakeBackend(),
        stateMachine: FlagGlobeStateMachine(),
        isolatedConfig: const IsolatedCoreConfig(homeDir: 'C:\\temp\\p22-win'),
        sessionStore: MemoryRuntimeSessionStore(),
        desktopBridge: win,
        clock: () => DateTime.utc(2026, 12, 31, 5, 0, 0),
      );
      addTearDown(session.dispose);

      await session.refreshDevicePreferencesState(
        desired: const {
          'launch': false,
          'minimized': true,
          'tray': true,
          'onClose': 'ask',
        },
      );

      var st = session.devicePreferencesState;
      expect(st.launch.status, DevicePrefApplyStatus.applied);
      expect(st.launch.actualValue, isFalse);
      expect(st.minimized.status, DevicePrefApplyStatus.pendingRestart);
      expect(st.minimized.actualValue, isFalse);
      expect(st.tray.actualValue, isTrue);
      expect(st.closePolicy, ClosePolicy.ask);
      expect(st.closeToTrayEffective, isFalse);
      // Android-only items are honestly marked unsupported on Windows.
      expect(st.notify.capability, DevicePrefCapability.unsupported);
      expect(st.notify.status, DevicePrefApplyStatus.unsupported);
      expect(st.notify.actualValue, isNull);
      expect(st.speedNotification.status, DevicePrefApplyStatus.unsupported);
      expect(st.hideRecents.status, DevicePrefApplyStatus.unsupported);

      // Registry failure reports real error code and keeps actualValue truthful.
      win.failLaunchWrite = true;
      await session.applyDevicePreferences(const {'launch': true});
      st = session.devicePreferencesState;
      expect(st.launch.status, DevicePrefApplyStatus.failed);
      expect(st.launch.errorCode, 'win32_reg_error_5');
      expect(st.launch.actualValue, isFalse);

      // JSON contract exposes UTC Z timestamp and policy fields.
      final json = session.backendState.toJson()['devicePreferencesState'] as Map<String, dynamic>;
      expect(json['closePolicy'], 'ask');
      expect((json['items'] as Map)['launch']['updatedAt'], endsWith('Z'));
    });

    test('coordinates three-state onClose with setCloseToTray without collapsing ask into exit', () async {
      final win = _FakeWinBridge(supported: true);
      final session = CoreSessionController(
        backend: _FakeBackend(),
        stateMachine: FlagGlobeStateMachine(),
        isolatedConfig: const IsolatedCoreConfig(homeDir: 'C:\\temp\\p22-close'),
        sessionStore: MemoryRuntimeSessionStore(),
        desktopBridge: win,
        clock: () => DateTime.utc(2026, 12, 31, 5, 0, 0),
      );
      addTearDown(session.dispose);

      // ask + setCloseToTray(false) preserves ask.
      session.setCloseToTray(false);
      expect(session.devicePreferencesState.closePolicy, ClosePolicy.ask);
      expect(session.devicePreferencesState.closeToTrayEffective, isFalse);

      // tray enables closeToTray only when tray icon exists.
      await session.applyDevicePreferences(const {'onClose': 'tray'});
      expect(session.devicePreferencesState.closePolicy, ClosePolicy.tray);
      expect(session.devicePreferencesState.closeToTrayEffective, isTrue);

      // Disabling tray prevents hiding window into a missing tray.
      await session.applyDevicePreferences(const {'tray': false});
      expect(session.devicePreferencesState.tray.actualValue, isFalse);
      expect(session.devicePreferencesState.closeToTrayEffective, isFalse);

      // Setting onClose=tray while tray is disabled reports failure.
      await session.applyDevicePreferences(const {'onClose': 'tray'});
      expect(session.devicePreferencesState.onClose.status, DevicePrefApplyStatus.failed);
      expect(session.devicePreferencesState.onClose.errorCode, 'tray_disabled_or_unavailable');
      expect(session.devicePreferencesState.closeToTrayEffective, isFalse);

      // Re-enable tray, switch to tray, then setCloseToTray(false) transitions tray -> exit.
      await session.applyDevicePreferences(const {'tray': true, 'onClose': 'tray'});
      expect(session.devicePreferencesState.closeToTrayEffective, isTrue);
      session.setCloseToTray(false);
      expect(session.devicePreferencesState.closePolicy, ClosePolicy.exit);
      expect(session.devicePreferencesState.closeToTrayEffective, isFalse);

      // resolveClosePrompt hides window when user chooses tray.
      await session.resolveClosePrompt(ClosePolicy.tray);
      expect(win.hideCalls, 1);
      expect(session.devicePreferencesState.pendingClosePrompt, isFalse);
    });
  });

  group('P22-1 Android device preferences state', () {
    test('reports awaitingPermission, applies speed notification and hideRecents truthfully', () async {
      final win = _FakeWinBridge(supported: false);
      final android = _FakeAndroidBackend();
      final session = CoreSessionController(
        backend: android,
        stateMachine: FlagGlobeStateMachine(),
        isolatedConfig: const IsolatedCoreConfig(homeDir: 'C:\\temp\\p22-android'),
        sessionStore: MemoryRuntimeSessionStore(),
        desktopBridge: win,
        clock: () => DateTime.utc(2026, 12, 31, 5, 0, 0),
      );
      addTearDown(session.dispose);

      await session.refreshDevicePreferencesState();
      var st = session.devicePreferencesState;
      expect(st.launch.status, DevicePrefApplyStatus.unsupported);
      expect(st.notify.capability, DevicePrefCapability.requiresPermission);
      expect(st.notify.permissionGranted, isFalse);
      expect(st.notify.status, DevicePrefApplyStatus.awaitingPermission);

      await session.applyDevicePreferences(const {
        'notify': true,
        'speedNotification': true,
        'hideRecents': true,
      });
      st = session.devicePreferencesState;
      expect(st.notify.status, DevicePrefApplyStatus.awaitingPermission);
      expect(st.notify.errorCode, 'permission_required');
      expect(st.speedNotification.status, DevicePrefApplyStatus.applied);
      expect(st.speedNotification.actualValue, isTrue);
      expect(st.hideRecents.status, DevicePrefApplyStatus.applied);
      expect(st.hideRecents.actualValue, isTrue);

      android.granted = true;
      await session.applyDevicePreferences(const {'notify': true});
      st = session.devicePreferencesState;
      expect(st.notify.status, DevicePrefApplyStatus.applied);
      expect(st.notify.permissionGranted, isTrue);
      expect(st.notify.actualValue, isTrue);
    });
  });
}
