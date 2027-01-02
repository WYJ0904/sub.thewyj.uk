import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';

import '../core/app_update_service.dart';
import '../core/app_version.dart';
import '../core/core_session_controller.dart';
import '../core/log_redactor.dart';
import '../core/mihomo_backend.dart';
import '../core/mihomo_models.dart';
import '../core/profile_manager.dart';
import '../core/runtime_session_store.dart';
import '../globe/flag_globe_state_machine.dart';
import 'mock_data.dart';
import 'ui_preferences.dart';

/// 统一状态控制器：
/// - [RuntimeMode.real]（正式默认启动模式）：接入已锁定 Mihomo 内核 IPC 与真实出口探测，
///   严禁混入任何模拟数据、假节点、假 IP 或假流量；
/// - [RuntimeMode.simulation]（仅 `--mock` / 独立调试环境与回归单测）：保留 Task 04/05/06
///   受控模拟事件，绝不操作真实系统代理、TUN 或 VPN。
class PrototypeState extends ChangeNotifier {
  PrototypeState({
    this.runtimeMode = RuntimeMode.simulation,
    ProxyDemoState initialState = ProxyDemoState.connected,
    ThemeMode initialThemeMode = ThemeMode.system,
    String initialRegionCode = 'HK',
    bool initialSysProxy = true,
    bool initialTun = false,
    bool initialAndroidVpn = true,
    UiMode? initialUiMode,
    UiPreferencesStore? preferencesStore,
    MihomoBackend? mihomoBackend,
    IsolatedCoreConfig? isolatedCoreConfig,
    ProfileManager? profileManager,
    RuntimeSessionStore? sessionStore,
    bool maskIp = false,
  })  : _connectionState = runtimeMode == RuntimeMode.real
            ? ProxyDemoState.disconnected
            : initialState,
        _themeMode = initialThemeMode,
        _regionCode = runtimeMode == RuntimeMode.real ? '' : initialRegionCode,
        _systemProxyEnabled = runtimeMode == RuntimeMode.real ? false : initialSysProxy,
        _tunEnabled = runtimeMode == RuntimeMode.real ? false : initialTun,
        _androidVpnEnabled = runtimeMode == RuntimeMode.real ? false : initialAndroidVpn,
        _uiMode = initialUiMode ?? defaultUiModeForPlatform(),
        _preferencesStore = preferencesStore ?? DeviceUiPreferencesStore() {
    if (runtimeMode == RuntimeMode.real) {
      _nodeName = '';
      _groupName = '';
      _sessionDownMb = 0;
      _sessionUpMb = 0;
      globeStateMachine = FlagGlobeStateMachine(
        initialCoreStatus: GlobeCoreStatus.stopped,
        initialExitState: GlobeExitVerificationState.idle,
        initialMode: _mapMode(_outboundMode),
        initialVerifiedExit: null,
      );
      final backend = mihomoBackend ?? createPlatformMihomoBackend();
      final homeDir = isolatedCoreConfig?.homeDir ?? defaultIsolatedHomeDir();
      final cfg = isolatedCoreConfig ?? IsolatedCoreConfig(homeDir: homeDir);
      coreSession = CoreSessionController(
        backend: backend,
        stateMachine: globeStateMachine,
        isolatedConfig: cfg,
        sessionStore: sessionStore,
        maskIp: maskIp,
      );
      this.profileManager = profileManager ??
          ProfileManager(
            storageDir: ProfileManager.defaultStorageDir(),
            coreSession: coreSession,
          );
      this.profileManager!.coreSession = coreSession;
      coreSession!.onBeforeQuitFlush = () async {
        await this.profileManager?.waitForIdle();
      };
      coreSession!.addListener(_onCoreSessionChanged);
      appUpdateService = AppUpdateService(
        currentVersion: kMeridianSemanticVersion,
        beforeInstallReleaseTakeover: () async {
          await this.profileManager?.waitForIdle();
          final cs = coreSession;
          if (cs == null) return;
          if (Platform.isAndroid && cs.androidBackend?.isVpnRunning == true) {
            await cs.disableAndroidVpn();
          }
          if (Platform.isWindows) {
            if (cs.systemProxy.appliedByUs) {
              final res = await cs.toggleSystemProxy();
              if (!res.success) {
                throw StateError(res.message);
              }
              if (cs.systemProxy.appliedByUs) {
                throw StateError('系统代理未能关闭，已取消安装。');
              }
            }
            if (cs.tunManager.isEnabled) {
              final res = await cs.toggleTun(autoElevate: false);
              if (!res.success) {
                throw StateError(res.message);
              }
              if (cs.tunManager.isEnabled) {
                throw StateError('TUN 虚拟网卡未能关闭，已取消安装。');
              }
            }
          }
          if (cs.backend.isRunning) {
            await cs.stopCore(reprobeDirectAfterStop: false);
          }
        },
        afterWindowsInstallerLaunched: () async {
          await this.profileManager?.waitForIdle();
          final cs = coreSession;
          if (Platform.isWindows && cs != null) {
            // Helper waits for this PID and SingleInstance mutex to exit
            // before verifying SHA-256 and invoking Inno Setup cleanly.
            await cs.desktopBridge.quitApplication();
          }
        },
        onDiagnosticLog: (level, message) {
          coreSession?.logStore.append(
            CoreLogEntry(
              at: DateTime.now(),
              level: level,
              message: LogRedactor.redact(message),
            ),
          );
        },
      );
      unawaited(appUpdateService!.checkOnColdStart());
      _ticker = null;
      return;
    }

    final initRegion = _findRegion(initialRegionCode);
    _nodeName = initRegion?.defaultNode ?? '$initialRegionCode 模拟节点';
    final initialVerified = _makeSnapshot(
      code: initialRegionCode,
      node: _nodeName,
      group: _groupName,
      mode: _mapMode(_outboundMode),
      txId: 1,
    );
    globeStateMachine = FlagGlobeStateMachine(
      initialCoreStatus: initialState == ProxyDemoState.disconnected
          ? GlobeCoreStatus.stopped
          : initialState == ProxyDemoState.connecting
              ? GlobeCoreStatus.starting
              : initialState == ProxyDemoState.failed
                  ? GlobeCoreStatus.error
                  : GlobeCoreStatus.running,
      initialExitState: switch (initialState) {
        ProxyDemoState.connected => GlobeExitVerificationState.verified,
        ProxyDemoState.switching => GlobeExitVerificationState.probing,
        ProxyDemoState.connecting => GlobeExitVerificationState.probing,
        ProxyDemoState.disconnected => GlobeExitVerificationState.idle,
        ProxyDemoState.failed => GlobeExitVerificationState.failed,
        ProxyDemoState.offline => GlobeExitVerificationState.offline,
        ProxyDemoState.unknownExit => GlobeExitVerificationState.unknownRegion,
      },
      initialMode: _mapMode(_outboundMode),
      initialVerifiedExit: initialState == ProxyDemoState.offline ||
              initialState == ProxyDemoState.unknownExit
          ? null
          : initialVerified,
    );
    if (initialState == ProxyDemoState.offline) {
      globeStateMachine.dispatch(const NetworkOfflineEvent(reason: '无网络（模拟）'));
    } else if (initialState == ProxyDemoState.unknownExit) {
      globeStateMachine.dispatch(
        const UnknownExitDetectedEvent(
          txId: 1,
          displayIp: '198.51.100.?',
          reason: 'GeoIP 出口地区暂未返回（模拟）',
        ),
      );
    } else if (initialState == ProxyDemoState.disconnected) {
      globeStateMachine.dispatch(
        const CoreStatusChangedEvent(GlobeCoreStatus.stopped, reason: '已断开（模拟）'),
      );
    }

    _seedInitialTraffic();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  static const int historyLength = 60;

  static String defaultIsolatedHomeDir() {
    if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData != null && localAppData.isNotEmpty) {
        return '$localAppData\\Meridian\\runtime';
      }
      if (kDebugMode) {
        return r'C:\dev\meridian-runtime';
      }
      return '${Directory.systemTemp.path}\\Meridian\\runtime';
    }
    if (Platform.isAndroid) {
      final sep = Platform.pathSeparator;
      return '${Directory.systemTemp.parent.path}${sep}no_backup${sep}meridian-runtime';
    }
    return '${Directory.systemTemp.path}/meridian-runtime';
  }

  final RuntimeMode runtimeMode;
  bool get isRealMode => runtimeMode == RuntimeMode.real;
  bool get isSimulationMode => runtimeMode == RuntimeMode.simulation;

  CoreSessionController? coreSession;
  ProfileManager? profileManager;
  AppUpdateService? appUpdateService;

  late final FlagGlobeStateMachine globeStateMachine;
  Timer? _ticker;
  final List<Timer> _pendingSimTimers = [];
  final math.Random _rng = math.Random(20261229);

  ThemeMode _themeMode;
  ThemeMode get themeMode => _themeMode;

  UiMode _uiMode;
  UiMode get uiMode => _uiMode;
  bool get isProMode => _uiMode == UiMode.pro;
  bool get isSimpleMode => _uiMode == UiMode.simple;

  final UiPreferencesStore _preferencesStore;
  UiPreferencesStore get preferencesStore => _preferencesStore;

  bool _sidebarCollapsed = false;
  bool get sidebarCollapsed => _sidebarCollapsed;

  MotionPreference _motionPreference = MotionPreference.full;

  /// P20-1: Subscribable real-time motion preference tier (`full` / `reduced` / `off`).
  MotionPreference get motionPreference => _motionPreference;

  /// Backward-compatible boolean view (`true` for both `reduced` and `off`).
  bool get reducedMotionOverride => _motionPreference.isReducedOrOff;

  NavTab _currentTab = NavTab.home;
  NavTab get currentTab => _currentTab;

  // Windows 独立高频控制开关（模拟）
  bool _systemProxyEnabled;
  bool get systemProxyEnabled => _systemProxyEnabled;

  bool _tunEnabled;
  bool get tunEnabled => _tunEnabled;

  // Android 原生 VPN Service 独立开关（模拟）
  bool _androidVpnEnabled;
  bool get androidVpnEnabled => _androidVpnEnabled;

  String _tunStack = 'mixed';
  String get tunStack => _tunStack;

  String _selectedCore = 'mihomo-stable';
  String get selectedCore => _selectedCore;

  ProxyDemoState _connectionState;
  ProxyDemoState get connectionState => _connectionState;

  OutboundMode _outboundMode = OutboundMode.rule;
  OutboundMode get outboundMode => _outboundMode;

  String _groupName = kMockGroups.first.name;
  String get groupName => _groupName;

  String _regionCode;
  String get regionCode => _regionCode;

  late String _nodeName;
  String get nodeName => _nodeName;

  int _switchSequence = 0;
  int get switchSequence => _switchSequence;

  int _activeSubscriptionIndex = 0;
  int get activeSubscriptionIndex => _activeSubscriptionIndex;

  // 实时速率曲线（KB/s）
  final List<double> downHistory = List.filled(historyLength, 0.0, growable: true);
  final List<double> upHistory = List.filled(historyLength, 0.0, growable: true);

  double _currentDownKb = 0;
  double get currentDownKb => _currentDownKb;

  double _currentUpKb = 0;
  double get currentUpKb => _currentUpKb;

  double _sessionDownMb = 428.6;
  double get sessionDownMb => _sessionDownMb;

  double _sessionUpMb = 64.2;
  double get sessionUpMb => _sessionUpMb;

  String _failureReason = '';
  String get failureReason => _failureReason;

  String _toastMessage = '';
  String get toastMessage => _toastMessage;
  Timer? _toastTimer;

  void _setToast(String message) {
    _toastTimer?.cancel();
    _toastTimer = null;
    _toastMessage = message;
    if (message.isNotEmpty) {
      _toastTimer = Timer(const Duration(milliseconds: 3500), clearToast);
    }
  }

  MockRegion? _findRegion(String code) {
    final upper = code.trim().toUpperCase();
    for (final r in kMockRegions) {
      if (r.code == upper) return r;
    }
    return null;
  }

  MockRegion get currentRegion => _findRegion(_regionCode) ?? kMockRegions.first;

  MockSubscription get activeSubscription =>
      kMockSubscriptions[_activeSubscriptionIndex];

  GlobeOutboundMode _mapMode(OutboundMode mode) => switch (mode) {
    OutboundMode.rule => GlobeOutboundMode.rule,
    OutboundMode.global => GlobeOutboundMode.global,
    OutboundMode.direct => GlobeOutboundMode.direct,
  };

  VerifiedExitSnapshot _makeSnapshot({
    required String code,
    required String node,
    required String group,
    required GlobeOutboundMode mode,
    required int txId,
    String? overrideIp,
  }) {
    final r = _findRegion(code);
    return VerifiedExitSnapshot(
      regionCode: code.trim().toUpperCase(),
      displayIp: overrideIp ?? r?.mockIp ?? '203.0.113.99',
      city: r?.city ?? code.toUpperCase(),
      isp: r?.isp ?? 'AS64519 模拟线路',
      nodeName: node,
      groupName: group,
      outboundMode: mode,
      txId: txId,
      verifiedAt: DateTime.now(),
      isSimulated: true,
    );
  }

  void _onCoreSessionChanged() {
    final cs = coreSession;
    if (cs == null) return;
    _modeSyncFromCore(cs);
    _sessionDownMb = cs.telemetry.sessionDownMb;
    _sessionUpMb = cs.telemetry.sessionUpMb;
    _groupName = cs.selectedGroupName;
    _nodeName = cs.selectedNodeName;
    _regionCode = cs.lastVerifiedInfo?.countryCode ?? '';
    _failureReason = cs.lastError;
    _connectionState = switch (cs.phase) {
      RealConnectionPhase.stopped => ProxyDemoState.disconnected,
      RealConnectionPhase.starting => ProxyDemoState.connecting,
      RealConnectionPhase.probing => ProxyDemoState.connecting,
      RealConnectionPhase.verified => ProxyDemoState.connected,
      RealConnectionPhase.switching => ProxyDemoState.switching,
      RealConnectionPhase.failed => ProxyDemoState.failed,
      RealConnectionPhase.timedOut => ProxyDemoState.failed,
      RealConnectionPhase.offline => ProxyDemoState.offline,
      RealConnectionPhase.unknownExit => ProxyDemoState.unknownExit,
      RealConnectionPhase.notImplemented => ProxyDemoState.disconnected,
    };
    notifyListeners();
  }

  void _modeSyncFromCore(CoreSessionController cs) {
    _outboundMode = switch (cs.mode) {
      MihomoMode.rule => OutboundMode.rule,
      MihomoMode.global => OutboundMode.global,
      MihomoMode.direct => OutboundMode.direct,
    };
  }

  String get displayIp {
    if (isRealMode && coreSession != null) {
      return coreSession!.formattedExitIp;
    }
    switch (_connectionState) {
      case ProxyDemoState.offline:
        return '—.—.—.—';
      case ProxyDemoState.unknownExit:
        return '198.51.100.?';
      case ProxyDemoState.disconnected:
        return '192.0.2.10';
      case ProxyDemoState.connecting:
        return '探测中…';
      case ProxyDemoState.failed:
        return globeStateMachine.verifiedExit?.displayIp ?? '192.0.2.10';
      case ProxyDemoState.connected:
      case ProxyDemoState.switching:
        return globeStateMachine.verifiedExit?.displayIp ?? currentRegion.mockIp;
    }
  }

  void _scheduleSim(Duration delay, VoidCallback fn) {
    late Timer t;
    t = Timer(delay, () {
      _pendingSimTimers.remove(t);
      fn();
    });
    _pendingSimTimers.add(t);
  }

  void _cancelAllSimTimers() {
    for (final t in _pendingSimTimers) {
      t.cancel();
    }
    _pendingSimTimers.clear();
  }

  void _seedInitialTraffic() {
    for (var i = 0; i < historyLength; i++) {
      if (_connectionState == ProxyDemoState.connected) {
        final wave = math.sin(i * 0.24) * 1400 + math.cos(i * 0.11) * 900;
        downHistory[i] = (3200 + wave + _rng.nextDouble() * 900).clamp(180, 9600);
        upHistory[i] = (420 + wave * 0.14 + _rng.nextDouble() * 240).clamp(40, 2200);
      } else {
        downHistory[i] = 0;
        upHistory[i] = 0;
      }
    }
    _currentDownKb = downHistory.last;
    _currentUpKb = upHistory.last;
  }

  void _onTick() {
    if (isRealMode) return;
    if (!globeStateMachine.isForeground) return;
    if (_connectionState == ProxyDemoState.connected ||
        _connectionState == ProxyDemoState.switching) {
      final prevD = downHistory.last;
      final prevU = upHistory.last;
      final driftD = (_rng.nextDouble() - 0.48) * 1650;
      final driftU = (_rng.nextDouble() - 0.49) * 320;
      final nextD = (prevD * 0.65 + (3100 + driftD) * 0.35 + _rng.nextDouble() * 750)
          .clamp(220.0, 12800.0);
      final nextU = (prevU * 0.68 + (480 + driftU) * 0.32 + _rng.nextDouble() * 140)
          .clamp(45.0, 2600.0);
      _pushTraffic(nextD, nextU);
      _sessionDownMb += nextD / 1024.0;
      _sessionUpMb += nextU / 1024.0;
    } else {
      _pushTraffic(0, 0);
    }
    notifyListeners();
  }

  void _pushTraffic(double downKb, double upKb) {
    downHistory.removeAt(0);
    downHistory.add(downKb);
    upHistory.removeAt(0);
    upHistory.add(upKb);
    _currentDownKb = downKb;
    _currentUpKb = upKb;
  }

  void setThemeMode(ThemeMode mode) {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
  }

  /// 切换「简洁 / 专业」UI 模式：
  /// - 严格不影响任何连接状态、开关、代理模式、节点、流量或旗帜球状态机；
  /// - 各设备独立持久化记忆。
  void setUiMode(UiMode mode, {bool persist = true}) {
    if (_uiMode == mode) return;
    _uiMode = mode;
    _setToast('已切换至${mode.label}（连接与代理状态保持不变）');
    if (persist) {
      unawaited(_preferencesStore.saveUiMode(mode));
    }
    notifyListeners();
  }

  void toggleUiMode({bool persist = true}) {
    setUiMode(
      _uiMode == UiMode.pro ? UiMode.simple : UiMode.pro,
      persist: persist,
    );
  }

  void toggleSidebar() {
    _sidebarCollapsed = !_sidebarCollapsed;
    notifyListeners();
  }

  /// P20-1: Updates the active motion tier (`full` / `reduced` / `off`) and
  /// notifies all listeners while keeping `reducedMotionOverride` and the 3D
  /// flag globe's reduced-motion semantics synchronized.
  void setMotionPreference(MotionPreference value) {
    if (_motionPreference == value) return;
    _motionPreference = value;
    globeStateMachine.setInAppReducedMotion(value.isReducedOrOff);
    notifyListeners();
  }

  /// Backward-compatible boolean toggle used by existing controls.
  /// - `false` switches to [MotionPreference.full].
  /// - `true` switches `full` -> `reduced`, while preserving an explicit `off`.
  void setReducedMotion(bool value) {
    if (!value) {
      setMotionPreference(MotionPreference.full);
      return;
    }
    if (_motionPreference == MotionPreference.full) {
      setMotionPreference(MotionPreference.reduced);
    }
  }

  void setTab(NavTab tab) {
    if (_currentTab == tab) return;
    _currentTab = tab;
    notifyListeners();
  }

  void setSystemProxy(bool enabled) {
    if (_systemProxyEnabled == enabled) return;
    _systemProxyEnabled = enabled;
    _syncDesktopConnectionState();
    _setToast(
      enabled
          ? '已开启系统代理（模拟：127.0.0.1:7890）'
          : '已关闭系统代理（模拟，未改写 WinINet）',
    );
    notifyListeners();
  }

  void setTun(bool enabled) {
    if (_tunEnabled == enabled) return;
    _tunEnabled = enabled;
    _syncDesktopConnectionState();
    _setToast(
      enabled
          ? '已开启虚拟网卡 TUN（模拟：$_tunStack）'
          : '已关闭虚拟网卡 TUN（模拟，未创建网卡）',
    );
    notifyListeners();
  }

  void setTunStack(String stack) {
    _tunStack = stack;
    _setToast('TUN 协议栈已切换为 $stack（模拟）');
    notifyListeners();
  }

  void setSelectedCore(String core) {
    _selectedCore = core;
    _setToast(
      core == 'mihomo-stable'
          ? '当前选中默认内核：Mihomo v1.19.34（稳定版）'
          : '仅原型槽位预览：$core（主线默认仍为官方 Mihomo）',
    );
    notifyListeners();
  }

  void setAndroidVpn(bool enabled) {
    if (_androidVpnEnabled == enabled) return;
    _androidVpnEnabled = enabled;
    _cancelAllSimTimers();
    if (enabled) {
      final txId = globeStateMachine.issueTxId();
      _connectionState = ProxyDemoState.connecting;
      globeStateMachine.dispatch(
        const CoreStatusChangedEvent(GlobeCoreStatus.starting, reason: 'VPN 启动中（模拟）'),
      );
      globeStateMachine.dispatch(
        ExitProbeStartedEvent(
          txId: txId,
          groupName: _groupName,
          nodeName: _nodeName,
          outboundMode: _mapMode(_outboundMode),
          reason: '模拟出口验证中…',
        ),
      );
      _setToast('正在模拟请求 Android VpnService（未建立真实 VPN）');
      notifyListeners();
      _scheduleSim(const Duration(milliseconds: 500), () {
        final accepted = globeStateMachine.dispatch(
          ExitVerifiedEvent(
            snapshot: _makeSnapshot(
              code: _regionCode,
              node: _nodeName,
              group: _groupName,
              mode: _mapMode(_outboundMode),
              txId: txId,
            ),
          ),
        );
        if (accepted) {
          _connectionState = ProxyDemoState.connected;
          if (_currentDownKb < 50) _pushTraffic(2640, 390);
          notifyListeners();
        }
      });
    } else {
      _connectionState = ProxyDemoState.disconnected;
      globeStateMachine.dispatch(
        const CoreStatusChangedEvent(GlobeCoreStatus.stopped, reason: 'VPN 已关闭（模拟）'),
      );
      _setToast('已关闭 VPN 演示态（模拟）');
      notifyListeners();
    }
  }

  void _syncDesktopConnectionState() {
    _cancelAllSimTimers();
    if (_systemProxyEnabled || _tunEnabled) {
      _failureReason = '';
      if (_connectionState == ProxyDemoState.disconnected ||
          _connectionState == ProxyDemoState.failed) {
        final txId = globeStateMachine.issueTxId();
        _connectionState = ProxyDemoState.connecting;
        globeStateMachine.dispatch(
          const CoreStatusChangedEvent(GlobeCoreStatus.starting, reason: '核心启动中（模拟）'),
        );
        globeStateMachine.dispatch(
          ExitProbeStartedEvent(
            txId: txId,
            groupName: _groupName,
            nodeName: _nodeName,
            outboundMode: _mapMode(_outboundMode),
            reason: '正在验证出口（模拟）',
          ),
        );
        _scheduleSim(const Duration(milliseconds: 450), () {
          final accepted = globeStateMachine.dispatch(
            ExitVerifiedEvent(
              snapshot: _makeSnapshot(
                code: _regionCode,
                node: _nodeName,
                group: _groupName,
                mode: _mapMode(_outboundMode),
                txId: txId,
              ),
            ),
          );
          if (accepted) {
            _connectionState = ProxyDemoState.connected;
            if (_currentDownKb < 50) _pushTraffic(2640, 390);
            notifyListeners();
          }
        });
      }
    } else {
      _connectionState = ProxyDemoState.disconnected;
      _failureReason = '';
      globeStateMachine.dispatch(
        const CoreStatusChangedEvent(GlobeCoreStatus.stopped, reason: '代理已关闭（模拟）'),
      );
    }
  }

  void setOutboundMode(OutboundMode mode) {
    if (isRealMode && coreSession != null) {
      final mMode = switch (mode) {
        OutboundMode.rule => MihomoMode.rule,
        OutboundMode.global => MihomoMode.global,
        OutboundMode.direct => MihomoMode.direct,
      };
      _outboundMode = mode;
      _setToast('正在切换出站模式：${mode.label}');
      unawaited(coreSession!.setOutboundMode(mMode));
      notifyListeners();
      return;
    }
    if (_outboundMode == mode) return;
    _outboundMode = mode;
    globeStateMachine.dispatch(OutboundModeChangedEvent(_mapMode(mode)));
    _setToast('已切换代理模式：${mode.label}（模拟）');
    notifyListeners();
  }

  void setActiveSubscription(int index) {
    _activeSubscriptionIndex = index.clamp(0, kMockSubscriptions.length - 1);
    _setToast('已切换订阅配置：${activeSubscription.name}（模拟）');
    notifyListeners();
  }

  /// 仅开发调试面板调用：直接跳至 8 种状态之一
  void setDemoState(ProxyDemoState target) {
    _cancelAllSimTimers();
    _connectionState = target;
    switch (target) {
      case ProxyDemoState.failed:
        _failureReason = '节点握手超时（模拟演示错误）';
        final txId = globeStateMachine.issueTxId();
        globeStateMachine.dispatch(
          ExitProbeStartedEvent(
            txId: txId,
            groupName: _groupName,
            nodeName: _nodeName,
            outboundMode: _mapMode(_outboundMode),
          ),
        );
        globeStateMachine.dispatch(
          ExitProbeFailedEvent(txId: txId, reason: _failureReason),
        );
      case ProxyDemoState.offline:
        _failureReason = '未检测到可用网络接口（模拟）';
        globeStateMachine.dispatch(NetworkOfflineEvent(reason: _failureReason));
      case ProxyDemoState.unknownExit:
        _failureReason = 'GeoIP 出口地区探测暂未返回（模拟）';
        final txId = globeStateMachine.issueTxId();
        globeStateMachine.dispatch(
          UnknownExitDetectedEvent(
            txId: txId,
            displayIp: '198.51.100.?',
            reason: _failureReason,
          ),
        );
      case ProxyDemoState.switching:
        _failureReason = '';
        final idx = kMockRegions.indexWhere((r) => r.code == _regionCode);
        final next = kMockRegions[(idx + 1) % kMockRegions.length];
        selectRegion(next.code);
        return;
      case ProxyDemoState.connected:
        _failureReason = '';
        final txId = globeStateMachine.issueTxId();
        globeStateMachine.dispatch(
          ExitVerifiedEvent(
            snapshot: _makeSnapshot(
              code: _regionCode,
              node: _nodeName,
              group: _groupName,
              mode: _mapMode(_outboundMode),
              txId: txId,
            ),
            forceSpin: false,
          ),
        );
        if (_currentDownKb < 50) _pushTraffic(2840, 410);
      case ProxyDemoState.disconnected:
        _failureReason = '';
        globeStateMachine.dispatch(
          const CoreStatusChangedEvent(GlobeCoreStatus.stopped, reason: '未连接（模拟）'),
        );
      case ProxyDemoState.connecting:
        _failureReason = '';
        globeStateMachine.dispatch(
          const CoreStatusChangedEvent(GlobeCoreStatus.starting, reason: '正在连接（模拟）'),
        );
    }
    notifyListeners();
  }

  /// 模拟切换地区/节点：严格先发 `ExitProbeStartedEvent(txId)`，保持旧旗帜不变，
  /// 待模拟“出口验证成功”事件返回后再提交新旗帜并触发完整 360° 旋球。
  void selectRegion(
    String code, {
    String? group,
    String? node,
    Duration verifyDelay = const Duration(milliseconds: 140),
  }) {
    final normalized = code.trim().toUpperCase();
    final target = _findRegion(normalized);
    final nextGroup = group ?? _groupName;
    final nextNode = node ?? target?.defaultNode ?? '$normalized 模拟节点';
    final txId = globeStateMachine.issueTxId();

    _groupName = nextGroup;
    _nodeName = nextNode;
    _failureReason = '';
    _connectionState = ProxyDemoState.switching;

    // Step 1: Begin probe — old flag stays visible until ExitVerifiedEvent arrives!
    globeStateMachine.dispatch(
      ExitProbeStartedEvent(
        txId: txId,
        groupName: nextGroup,
        nodeName: nextNode,
        outboundMode: _mapMode(_outboundMode),
        reason: '正在验证新出口（模拟 tx#$txId）',
      ),
    );
    _setToast('正在切换至 ${target?.name ?? normalized}（模拟验证中…）');
    notifyListeners();

    // Step 2: Simulated ExitVerifiedEvent matching txId commits new flag + 360° spin.
    _scheduleSim(verifyDelay, () {
      final accepted = globeStateMachine.dispatch(
        ExitVerifiedEvent(
          snapshot: _makeSnapshot(
            code: normalized,
            node: nextNode,
            group: nextGroup,
            mode: _mapMode(_outboundMode),
            txId: txId,
          ),
          forceSpin: true,
        ),
      );
      if (accepted) {
        _regionCode = normalized;
        _switchSequence++;
        _connectionState = ProxyDemoState.connected;
        notifyListeners();
      }
    });
  }

  /// Dev-only scenario: same-region switch still spins 360° and commits latest txId.
  void simulateSameRegionSwitch() {
    final current = _regionCode;
    final altNode = '$current · 备用节点 02 (模拟)';
    selectRegion(current, node: altNode, verifyDelay: const Duration(milliseconds: 100));
  }

  /// Dev-only scenario: rapid A -> B -> C where A and B return late and MUST be discarded.
  void simulateRapidRaceABC() {
    final txA = globeStateMachine.issueTxId();
    globeStateMachine.dispatch(
      ExitProbeStartedEvent(
        txId: txA,
        groupName: _groupName,
        nodeName: 'HK · Race-A',
        outboundMode: _mapMode(_outboundMode),
      ),
    );
    final txB = globeStateMachine.issueTxId();
    globeStateMachine.dispatch(
      ExitProbeStartedEvent(
        txId: txB,
        groupName: _groupName,
        nodeName: 'JP · Race-B',
        outboundMode: _mapMode(_outboundMode),
      ),
    );
    final txC = globeStateMachine.issueTxId();
    globeStateMachine.dispatch(
      ExitProbeStartedEvent(
        txId: txC,
        groupName: _groupName,
        nodeName: 'US · Race-C (最新)',
        outboundMode: _mapMode(_outboundMode),
      ),
    );
    _connectionState = ProxyDemoState.switching;
    notifyListeners();

    // C verifies first (or last): only C commits!
    _scheduleSim(const Duration(milliseconds: 180), () {
      final accepted = globeStateMachine.dispatch(
        ExitVerifiedEvent(
          snapshot: _makeSnapshot(
            code: 'US',
            node: '🇺🇸 美国 · Race-C (最新)',
            group: _groupName,
            mode: _mapMode(_outboundMode),
            txId: txC,
          ),
        ),
      );
      if (accepted) {
        _regionCode = 'US';
        _nodeName = '🇺🇸 美国 · Race-C (最新)';
        _switchSequence++;
        _connectionState = ProxyDemoState.connected;
        notifyListeners();
      }
    });
    // Delayed stale responses for A and B arrive later and are dropped.
    _scheduleSim(const Duration(milliseconds: 420), () {
      globeStateMachine.dispatch(
        ExitVerifiedEvent(
          snapshot: _makeSnapshot(
            code: 'HK',
            node: 'HK · Race-A',
            group: _groupName,
            mode: _mapMode(_outboundMode),
            txId: txA,
          ),
        ),
      );
    });
    _scheduleSim(const Duration(milliseconds: 620), () {
      globeStateMachine.dispatch(
        ExitVerifiedEvent(
          snapshot: _makeSnapshot(
            code: 'JP',
            node: 'JP · Race-B',
            group: _groupName,
            mode: _mapMode(_outboundMode),
            txId: txB,
          ),
        ),
      );
    });
  }

  /// Dev-only scenario: simulates a failed switch that retains the previous verified flag.
  void simulateFailedSwitch() {
    final txId = globeStateMachine.issueTxId();
    _connectionState = ProxyDemoState.switching;
    globeStateMachine.dispatch(
      ExitProbeStartedEvent(
        txId: txId,
        groupName: _groupName,
        nodeName: 'DE · 故障演示节点',
        outboundMode: _mapMode(_outboundMode),
      ),
    );
    notifyListeners();
    _scheduleSim(const Duration(milliseconds: 450), () {
      globeStateMachine.dispatch(
        ExitProbeFailedEvent(txId: txId, reason: '模拟握手失败，已保留原出口'),
      );
      _failureReason = '模拟握手失败，已保留原出口';
      _connectionState = ProxyDemoState.failed;
      notifyListeners();
    });
  }

  /// Dev-only scenario: simulates a timed-out switch.
  void simulateTimeoutSwitch() {
    final txId = globeStateMachine.issueTxId();
    _connectionState = ProxyDemoState.switching;
    globeStateMachine.dispatch(
      ExitProbeStartedEvent(
        txId: txId,
        groupName: _groupName,
        nodeName: 'GB · 超时演示节点',
        outboundMode: _mapMode(_outboundMode),
      ),
    );
    notifyListeners();
    _scheduleSim(const Duration(milliseconds: 450), () {
      globeStateMachine.dispatch(
        ExitProbeTimedOutEvent(txId: txId, reason: '模拟验证超时，已保留原出口'),
      );
      _failureReason = '模拟验证超时，已保留原出口';
      _connectionState = ProxyDemoState.failed;
      notifyListeners();
    });
  }

  /// Dev-only scenario: cancels active probe.
  void simulateCancelActive() {
    final txId = globeStateMachine.activeTxId;
    if (txId == null) {
      final newTx = globeStateMachine.issueTxId();
      globeStateMachine.dispatch(
        ExitProbeStartedEvent(
          txId: newTx,
          groupName: _groupName,
          nodeName: 'SG · 待取消探测',
          outboundMode: _mapMode(_outboundMode),
        ),
      );
      globeStateMachine.dispatch(
        ExitProbeCancelledEvent(txId: newTx, reason: '用户已取消切换（模拟）'),
      );
    } else {
      globeStateMachine.dispatch(
        ExitProbeCancelledEvent(txId: txId, reason: '用户已取消切换（模拟）'),
      );
    }
    _connectionState = ProxyDemoState.connected;
    notifyListeners();
  }

  void notifyMockAction(String message) {
    _setToast(message);
    notifyListeners();
  }

  void clearToast() {
    _toastTimer?.cancel();
    _toastTimer = null;
    if (_toastMessage.isEmpty) return;
    _toastMessage = '';
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _toastTimer?.cancel();
    _toastTimer = null;
    _cancelAllSimTimers();
    appUpdateService?.dispose();
    profileManager?.dispose();
    if (coreSession != null) {
      coreSession!.removeListener(_onCoreSessionChanged);
      final backend = coreSession!.backend;
      coreSession!.dispose();
      if (backend is FlClashCoreDesktopBackend) {
        backend.dispose();
      } else {
        try {
          (backend as dynamic).dispose();
        } on NoSuchMethodError catch (_) {}
      }
    }
    globeStateMachine.dispose();
    super.dispose();
  }
}

String formatSpeedKb(double kb) {
  if (kb >= 1024) return '${(kb / 1024).toStringAsFixed(2)} MB/s';
  return '${kb.toStringAsFixed(kb >= 100 ? 0 : 1)} KB/s';
}

String formatSpeedNumber(double kb) {
  if (kb >= 1024) return (kb / 1024).toStringAsFixed(2);
  return kb.toStringAsFixed(kb >= 100 ? 0 : 1);
}

String formatSpeedUnit(double kb) => kb >= 1024 ? 'MB/s' : 'KB/s';

String formatTrafficMb(double mb) {
  if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
  return '${mb.toStringAsFixed(1)} MB';
}
