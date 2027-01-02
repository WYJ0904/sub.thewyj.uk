import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../globe/flag_globe_state_machine.dart';
import 'android_mihomo_backend.dart';
import 'app_update_models.dart';
import 'backend_state.dart';
import 'dns_diagnostics.dart';
import 'ip_lookup.dart';
import 'log_redactor.dart';
import 'mihomo_backend.dart';
import 'mihomo_models.dart';
import 'network_dns_models.dart';
import 'node_exit_store.dart';
import 'node_preferences.dart';
import 'profile_manager.dart';
import 'runtime_session_store.dart';
import 'smart_diagnostics_engine.dart';
import '../task13/bridge.dart' as task13_bridge;
import 'subscription_models.dart';
import 'traffic_telemetry.dart';
import 'windows_desktop_bridge.dart';
import 'windows_system_proxy.dart';
import 'windows_tun_manager.dart';
import 'yaml_config_engine.dart' show LosslessYamlConfigEditor, sha256Hex;

/// User-facing unified status strictly grounded in real core & probe outcomes.
enum RealConnectionPhase {
  stopped('未启动'),
  starting('正在启动'),
  probing('正在检测出口'),
  verified('已验证出口'),
  switching('正在切换'),
  failed('连接失败'),
  timedOut('检测超时'),
  offline('离线'),
  unknownExit('未知出口'),
  notImplemented('尚未实现');

  const RealConnectionPhase(this.label);
  final String label;
}

/// Outcome of restoring recommended network settings (never wipes user data).
@immutable
class RecommendedNetworkRestoreResult {
  const RecommendedNetworkRestoreResult({
    required this.success,
    required this.rolledBack,
    required this.verifiedConsistent,
    required this.message,
    this.restoredItems = const [],
    this.detail = '',
  });

  final bool success;
  final bool rolledBack;
  final bool verifiedConsistent;
  final String message;
  final List<String> restoredItems;
  final String detail;
}

/// Real business-layer session coordinator binding a [MihomoBackend]
/// (locked `FlClashCore.exe` / `Mihomo v1.19.34` IPC) to the deterministic
/// Task 05 [FlagGlobeStateMachine] and Task 08 node/speed-test/provider engine.
///
/// Guarantees:
/// - Zero mock data, zero inferred countries from node names/emojis/server IPs;
/// - Distinguishes core lifecycle, system proxy, TUN/VPN, network permissions,
///   outbound mode, proxy groups/nodes, and exit verification state;
/// - Speed tests ALWAYS target the exact node name directly (working in
///   `global`, `rule`, AND `direct` modes without mutating mode or selection);
/// - Manual node selection is the default; auto-select and failover are
///   independent opt-in toggles that never rewrite config-defined auto groups;
/// - Rapid consecutive switches drop stale probe responses via txId;
/// - Never alters Clash Party, system proxy registry, or TUN adapters.
class CoreSessionController extends ChangeNotifier {
  CoreSessionController({
    required this.backend,
    required this.stateMachine,
    required this.isolatedConfig,
    NodePrefsStore? nodePrefsStore,
    NodeManagementPrefs initialNodePrefs = const NodeManagementPrefs(),
    RuntimeSessionStore? sessionStore,
    NodeExitStore? nodeExitStore,
    DateTime Function()? clock,
    this._maskIp = false,
    WindowsSystemProxyManager? systemProxyManager,
    WindowsTunManager? tunManager,
    WindowsDesktopBridge? desktopBridge,
    TrafficTelemetryController? telemetryController,
    LogStore? logStore,
  })  : _nodePrefsStore = nodePrefsStore ?? DeviceNodePrefsStore(),
        _sessionStore = sessionStore ?? FileRuntimeSessionStore(),
        nodeExitStore = nodeExitStore ?? NodeExitStore(),
        _ownsNodeExitStore = nodeExitStore == null,
        _ownsSystemProxy = systemProxyManager == null,
        _ownsTunManager = tunManager == null,
        _ownsDesktopBridge = desktopBridge == null,
        _ownsTelemetry = telemetryController == null,
        _ownsLogStore = logStore == null,
        _clock = clock ?? DateTime.now,
        _nodePrefs = initialNodePrefs,
        systemProxy = systemProxyManager ?? WindowsSystemProxyManager(),
        tunManager = tunManager ?? WindowsTunManager(),
        desktopBridge = desktopBridge ?? WindowsDesktopBridge(),
        telemetry = telemetryController ??
            TrafficTelemetryController(
              historyStore: TrafficHistoryStore(
                storageFilePath: isolatedConfig.homeDir.isNotEmpty
                    ? '${isolatedConfig.homeDir}${Platform.pathSeparator}traffic_history.json'
                    : null,
              ),
            ),
        logStore = logStore ??
            LogStore(
              logDirPath: isolatedConfig.homeDir.isNotEmpty
                  ? '${isolatedConfig.homeDir}${Platform.pathSeparator}logs'
                  : null,
            ) {
    _logSub = backend.logs.listen(_onCoreLog);
    _statusSub = backend.statusStream.listen(_onCoreLifecycle);
    _dnsSub = backend.dnsQueries.listen(_onDnsQuery);
    this.nodeExitStore.addListener(_onNodeExitStoreChanged);
    final tm = this.tunManager;
    systemProxy.addListener(_onNetworkSubStateChanged);
    tm.addListener(_onNetworkSubStateChanged);
    tm.onNetworkChanged = _scheduleNetworkChangeRecovery;
    tm.onExternalTunLost = () {
      _appendLocalLog('warning', '检测到 TUN 虚拟网卡被外部移除，正在同步内核 TUN 状态');
      if (backend.isRunning) {
        unawaited(
          backend.updateTunConfig(const {'enable': false}).catchError((Object _) {}),
        );
      }
      _pushTraySnapshot();
      _safeNotify();
    };
    final ab = androidBackend;
    if (ab != null) {
      _androidVpnSub = ab.vpnStateEvents.listen((event) {
        final type = event['type'] as String? ?? '';
        if (type == 'vpn_state') {
          _safeNotify();
        } else if (type == 'device_pref_changed') {
          unawaited(refreshDevicePreferencesState());
        } else if (type == 'external_action') {
          final action = event['action'] as String? ?? '';
          if (action == 'sub.thewyj.uk.meridian.ACTION_START') {
            unawaited(enableAndroidVpn());
          } else if (action == 'sub.thewyj.uk.meridian.ACTION_STOP') {
            unawaited(disableAndroidVpn());
          } else if (action == 'sub.thewyj.uk.meridian.ACTION_TOGGLE') {
            unawaited(toggleAndroidVpn());
          }
        }
      });
    }
  }

  final MihomoBackend backend;
  final FlagGlobeStateMachine stateMachine;
  final IsolatedCoreConfig isolatedConfig;
  final NodePrefsStore _nodePrefsStore;
  final RuntimeSessionStore _sessionStore;
  final NodeExitStore nodeExitStore;
  final bool _ownsNodeExitStore;
  final bool _ownsSystemProxy;
  final bool _ownsTunManager;
  final bool _ownsDesktopBridge;
  final bool _ownsTelemetry;
  final bool _ownsLogStore;
  final DateTime Function() _clock;

  String _activeSourceKey = '';
  Map<String, String> _activeNodeIdByName = const {};
  String? _appliedProfileId;
  String? get appliedProfileId => _appliedProfileId;
  String _appliedYamlPath = '';
  String _appliedConfigSha256 = '';
  String get appliedConfigSha256 => _appliedConfigSha256;
  String _appliedSourceKey = '';
  Map<String, String> _appliedNodeIdByName = const {};
  int _appliedRevision = 0;
  ProfileApplyStatus _profileApplyStatus = ProfileApplyStatus.idle;
  String? _lastApplyAttemptProfileId;
  String _lastApplyError = '';
  String _lastApplyErrorCode = '';
  DateTime? _lastApplyUpdatedAt;
  final Map<String, BackendProfileApplyResult> _profileApplyResults = {};

  /// Removes cached apply result for a deleted profile.
  void removeProfileApplyResult(String profileId) {
    if (_profileApplyResults.remove(profileId) != null) {
      if (_lastApplyAttemptProfileId == profileId) {
        _lastApplyAttemptProfileId = null;
      }
      _safeNotify();
    }
  }

  /// Drops cached apply results for any profile ID absent from [activeProfileIds].
  void pruneProfileApplyResults(Set<String> activeProfileIds) {
    final before = _profileApplyResults.length;
    _profileApplyResults.removeWhere((id, _) => !activeProfileIds.contains(id));
    if (_lastApplyAttemptProfileId != null &&
        !activeProfileIds.contains(_lastApplyAttemptProfileId)) {
      _lastApplyAttemptProfileId = null;
    }
    if (_profileApplyResults.length != before) {
      _safeNotify();
    }
  }

  BackendProfileApplyResult? profileApplyResultFor(String profileId) =>
      _profileApplyResults[profileId];

  BackendProfileApplyState get profileApplyState => BackendProfileApplyState(
    selectedProfileId: _activeProfileId,
    appliedProfileId: _appliedProfileId,
    appliedRevision: _appliedRevision,
    appliedYamlPath: _appliedYamlPath,
    status: _profileApplyStatus,
    lastAttemptProfileId: _lastApplyAttemptProfileId,
    lastError: _lastApplyError,
    errorCode: _lastApplyErrorCode,
    updatedAt: _lastApplyUpdatedAt?.toUtc(),
    resultsByProfile: Map.unmodifiable(_profileApplyResults),
  );

  void _recordProfileApplyResult({
    required String profileId,
    required ProfileApplyStatus status,
    String error = '',
    String errorCode = '',
  }) {
    final nowUtc = _clock().toUtc();
    _profileApplyStatus = status;
    _lastApplyAttemptProfileId = profileId.isNotEmpty ? profileId : null;
    _lastApplyError = error;
    _lastApplyErrorCode = errorCode;
    _lastApplyUpdatedAt = nowUtc;
    if (profileId.isNotEmpty) {
      _profileApplyResults[profileId] = BackendProfileApplyResult(
        profileId: profileId,
        status: status,
        appliedProfileId: _appliedProfileId,
        appliedRevision: _appliedRevision,
        error: error,
        errorCode: errorCode,
        updatedAt: nowUtc,
      );
    }
  }

  final Map<String, String> _providerLeafNodeIds = {};
  int _configRevision = 0;
  int _lastCoreEpoch = 0;
  int _lastRouteVersion = 0;

  void _onNodeExitStoreChanged() {
    _proxyRev++;
    _safeNotify();
  }

  /// Loads persisted device-local node exit records into memory and notifies listeners.
  Future<void> loadNodeExitRecords() => nodeExitStore.load();

  PersistedSessionState _persistedSession = const PersistedSessionState();
  PersistedSessionState get persistedSession => _persistedSession;

  MihomoMode? _configuredDefaultMode;
  BackendDefaultModeState _defaultModeState = BackendDefaultModeState.initial;
  BackendDevicePreferencesState _devicePreferencesState =
      BackendDevicePreferencesState.initial;
  ConfigRollbackStatus _lastConfigRollbackStatus = ConfigRollbackStatus.unknown;
  String _lastConfigRollbackDetail = '';

  /// P35-1: Actual rollback outcome from the latest configuration apply attempt.
  ConfigRollbackStatus get lastConfigRollbackStatus =>
      _lastConfigRollbackStatus;

  /// P35-1: Redacted detail linked to [lastConfigRollbackStatus].
  String get lastConfigRollbackDetail => _lastConfigRollbackDetail;

  /// P35-1: Records the real outcome of a config validation/apply/rollback step.
  void recordConfigRollbackOutcome({
    required ConfigRollbackStatus status,
    String detail = '',
  }) {
    _lastConfigRollbackStatus = status;
    _lastConfigRollbackDetail =
        detail.trim().isEmpty ? '' : LogRedactor.sanitizeError(detail);
  }

  /// P21-1: Observable startup default-mode adoption feedback.
  BackendDefaultModeState get defaultModeState => _defaultModeState;

  /// P22-1: Observable real platform state, capability, and apply result for
  /// Windows and Android device preferences.
  BackendDevicePreferencesState get devicePreferencesState =>
      _devicePreferencesState;

  /// P21-1: Updates the saved `defaultMode` preference metadata ONLY.
  /// Never switches the live outbound mode, persists a session, or touches the
  /// running network/core.
  void updateConfiguredDefaultMode(MihomoMode? mode) {
    if (_configuredDefaultMode == mode &&
        _defaultModeState.configuredDefaultMode == mode) {
      return;
    }
    _configuredDefaultMode = mode;
    _defaultModeState = _defaultModeState.copyWith(
      configuredDefaultMode: mode,
      clearConfiguredDefaultMode: mode == null,
    );
    _safeNotify();
  }

  String _activeProfileId = '';
  String get activeProfileId => _activeProfileId;

  String _activeProfileName = '';
  String get activeProfileName => _activeProfileName;

  SubscriptionUserinfo? _activeProfileUserinfo;
  SubscriptionUserinfo? get activeProfileUserinfo => _activeProfileUserinfo;

  /// Active profile's real YAML path pushed by `ProfileManager`.
  /// Always takes precedence over the empty baseline config!
  String? _defaultConfigYamlPath;
  String? get defaultConfigYamlPath => _defaultConfigYamlPath;

  BackendOperationState _operation = BackendOperationState.idle;
  BackendOperationState get operation => _operation;

  bool _elevationPending = false;
  bool get isElevationPending => _elevationPending;

  void _setOperation(
    BackendOperationKind kind,
    BackendOperationStatus status, {
    String userMessage = '',
    String errorCode = '',
    String technicalDetail = '',
  }) {
    _operation = BackendOperationState(
      kind: kind,
      status: status,
      userMessage: userMessage,
      errorCode: errorCode,
      technicalDetail: technicalDetail,
      updatedAt: DateTime.now(),
    );
    _safeNotify();
  }

  /// Restores persisted session preferences and resolves the startup outbound
  /// mode using the documented precedence:
  /// 1. Post-elevation intent (`--admin-restart-for-tun`, handled separately)
  /// 2. Explicit [launchModeOverride]
  /// 3. Persisted last session (`updatedAtIso.isNotEmpty`)
  /// 4. [defaultModePreference] (or previously cached configured default mode)
  /// 5. Built-in fallback (`MihomoMode.rule`)
  Future<void> loadPersistedSession({
    MihomoMode? defaultModePreference,
    MihomoMode? launchModeOverride,
  }) async {
    if (defaultModePreference != null) {
      _configuredDefaultMode = defaultModePreference;
    }
    final loaded = await _sessionStore.load();
    if (_disposed) return;
    _persistedSession = loaded;

    final hasSavedSession = loaded.updatedAtIso.trim().isNotEmpty;
    final MihomoMode resolvedMode;
    final StartupModeSource source;
    final bool adoptedDefault;
    final String reason;

    if (launchModeOverride != null) {
      resolvedMode = launchModeOverride;
      source = StartupModeSource.launchArg;
      adoptedDefault = false;
      reason = '已按启动参数应用代理模式，未采用默认代理模式偏好';
    } else if (hasSavedSession) {
      resolvedMode = loaded.outboundMode;
      source = StartupModeSource.lastSession;
      adoptedDefault = false;
      reason = '已恢复最近会话代理模式，未覆盖为默认代理模式偏好';
    } else if (_configuredDefaultMode != null) {
      resolvedMode = _configuredDefaultMode!;
      source = StartupModeSource.defaultPreference;
      adoptedDefault = true;
      reason = '无历史会话，启动时已采纳默认代理模式偏好';
    } else {
      resolvedMode = loaded.outboundMode;
      source = StartupModeSource.fallback;
      adoptedDefault = false;
      reason = '无历史会话且未提供默认代理模式偏好，使用内置规则模式';
    }

    _mode = resolvedMode;
    _defaultModeState = BackendDefaultModeState(
      configuredDefaultMode: _configuredDefaultMode,
      startupAppliedMode: resolvedMode,
      startupSource: source,
      adoptedOnStartup: adoptedDefault,
      reason: reason,
      evaluatedAt: _clock().toUtc(),
    );

    if (loaded.selectedGroupName.isNotEmpty) {
      _selectedGroupName = loaded.selectedGroupName;
      if (loaded.selectedGroupName != 'GLOBAL') {
        _lastRuleGroupName = loaded.selectedGroupName;
      }
    }
    if (loaded.tunConfig != null) {
      tunManager.updateConfig(loaded.tunConfig!);
    }
    _safeNotify();
  }

  Future<void> _persistSession({bool? wasCoreRunning}) async {
    final persistedRuleGroup = _lastRuleGroupName.isNotEmpty
        ? _lastRuleGroupName
        : (_selectedGroupName == 'GLOBAL' ? '' : _selectedGroupName);
    final next = _persistedSession.copyWith(
      activeProfileId: _activeProfileId.isNotEmpty
          ? _activeProfileId
          : _persistedSession.activeProfileId,
      outboundMode: _mode,
      selectedGroupName: persistedRuleGroup,
      wasCoreRunning: wasCoreRunning ?? backend.isRunning,
      sysProxyWasEnabledByUs: systemProxy.appliedByUs,
      tunConfig: tunManager.config,
    );
    _persistedSession = next;
    try {
      await _sessionStore.save(next);
    } catch (_) {}
  }

  void _recordSelectionInSession(String groupName, String proxyName) {
    final pidKey = _activeProfileId.isNotEmpty ? _activeProfileId : '_default';
    final nextAll = Map<String, Map<String, String>>.from(
      _persistedSession.selectedMapByProfile,
    );
    final curProfileMap = Map<String, String>.from(nextAll[pidKey] ?? const {});
    curProfileMap[groupName] = proxyName;
    nextAll[pidKey] = curProfileMap;
    final persistedRuleGroup = groupName != 'GLOBAL'
        ? groupName
        : _lastRuleGroupName;
    _persistedSession = _persistedSession.copyWith(
      activeProfileId: _activeProfileId,
      outboundMode: _mode,
      selectedGroupName: persistedRuleGroup,
      selectedMapByProfile: nextAll,
      wasCoreRunning: backend.isRunning,
      sysProxyWasEnabledByUs: systemProxy.appliedByUs,
      tunConfig: tunManager.config,
    );
    unawaited(_sessionStore.save(_persistedSession).catchError((_) {}));
  }

  Map<String, String> _savedSelectionMapFor(String profileId) {
    final key = profileId.isNotEmpty ? profileId : '_default';
    return _persistedSession.selectedMapFor(key);
  }

  /// Called by `ProfileManager` on initialization, import, switch, update, or
  /// deletion so the core always loads the real active subscription YAML and
  /// attributes verified exit probes to the correct source-isolated node identity.
  void setActiveProfileContext({
    required String profileId,
    required String profileName,
    required String? configYamlPath,
    required SubscriptionUserinfo? userinfo,
    String? sourceKey,
    Map<String, String>? nodeIdByName,
    bool updateLiveNodeMap = true,
  }) {
    final profileChanged = profileId != _activeProfileId;
    final nextSource = sourceKey ?? (profileChanged ? '' : _activeSourceKey);
    final sourceChanged = updateLiveNodeMap && nextSource != _activeSourceKey;
    final mapChanged = updateLiveNodeMap &&
        nodeIdByName != null &&
        !mapEquals(nodeIdByName, _activeNodeIdByName);
    _activeProfileId = profileId;
    _activeProfileName = profileName;
    _defaultConfigYamlPath =
        (configYamlPath != null && configYamlPath.trim().isNotEmpty)
            ? configYamlPath.trim()
            : null;
    _activeProfileUserinfo = userinfo;
    if (updateLiveNodeMap) {
      _activeSourceKey = nextSource;
      if (nodeIdByName != null) {
        _activeNodeIdByName = Map<String, String>.unmodifiable(nodeIdByName);
      } else if (profileChanged || sourceChanged) {
        _activeNodeIdByName = const {};
      }
      if (profileChanged || sourceChanged || mapChanged) {
        _configRevision++;
        _providerLeafNodeIds.clear();
      }
    }
    if (profileId.isNotEmpty && profileId != _persistedSession.activeProfileId) {
      unawaited(_persistSession());
    }
    _safeNotify();
  }

  /// Notifies the session that the active profile's YAML or metadata changed.
  /// Always bumps [_configRevision] to invalidate any in-flight exit probe.
  /// Updates the live node identity map when [updateLiveNodeMap] is true.
  void onActiveProfileConfigChanged({
    required String profileId,
    required String sourceKey,
    required Map<String, String> nodeIdByName,
    bool updateLiveNodeMap = true,
  }) {
    if (profileId != _activeProfileId) return;
    _configRevision++;
    _providerLeafNodeIds.clear();
    if (updateLiveNodeMap) {
      _activeSourceKey = sourceKey;
      _activeNodeIdByName = Map<String, String>.unmodifiable(nodeIdByName);
    }
    _safeNotify();
  }

  /// Applies the newly activated or updated subscription YAML to the running
  /// core and restores its saved node selections (never falling back to DIRECT).
  ///
  /// Preserves `_appliedProfileId` and live node-identity map on failure so
  /// the frontend can always distinguish selected vs actually-applied config
  /// even after unrelated subsequent operations overwrite `operation`.
  Future<String> _computeNormalizedYamlSha256(String yamlPath) async {
    try {
      final f = File(yamlPath);
      if (!await f.exists()) return '';
      final raw = await f.readAsString();
      final norm = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
      return sha256Hex(norm);
    } catch (_) {
      return '';
    }
  }

  /// Merges persisted node selections with the currently live selections so
  /// reloading a subscription never loses an unsaved active choice.
  Map<String, String> _effectiveSelectionMapFor(String profileId) {
    final merged = Map<String, String>.from(_savedSelectionMapFor(profileId));
    for (final g in _proxies.allGroups) {
      if (g.isSelectable && g.now.isNotEmpty) {
        merged[g.name] = g.now;
      }
    }
    return merged;
  }

  Future<bool> applyActiveProfileConfig({
    required String profileId,
    required String yamlPath,
    String? sourceKey,
    Map<String, String>? nodeIdByName,
    bool force = false,
  }) =>
      _runLifecycle(
        () => _applyActiveProfileConfigUnserialized(
          profileId: profileId,
          yamlPath: yamlPath,
          sourceKey: sourceKey,
          nodeIdByName: nodeIdByName,
          force: force,
        ),
      );

  Future<bool> _applyActiveProfileConfigUnserialized({
    required String profileId,
    required String yamlPath,
    String? sourceKey,
    Map<String, String>? nodeIdByName,
    bool force = false,
  }) async {
    _defaultConfigYamlPath = yamlPath;
    if (!backend.isRunning) {
      if (sourceKey != null) _activeSourceKey = sourceKey;
      if (nodeIdByName != null) {
        _activeNodeIdByName = Map<String, String>.unmodifiable(nodeIdByName);
      }
      _configRevision++;
      _providerLeafNodeIds.clear();
      _safeNotify();
      return true;
    }

    final candidateSha = await _computeNormalizedYamlSha256(yamlPath);
    if (!force &&
        _appliedProfileId == profileId &&
        _appliedConfigSha256.isNotEmpty &&
        candidateSha.isNotEmpty &&
        candidateSha == _appliedConfigSha256) {
      // No substantive config change: skip core reload completely so active
      // connections, proxy mode, selected node, system proxy & TUN stay intact.
      _appliedYamlPath = yamlPath;
      _appendLocalLog('info', '订阅配置内容无变化，跳过内核重载（保留现有连接、模式、节点、系统代理与 TUN）');
      _recordProfileApplyResult(
        profileId: profileId,
        status: ProfileApplyStatus.applied,
      );
      _setOperation(
        BackendOperationKind.applyProfile,
        BackendOperationStatus.succeeded,
        userMessage: '订阅配置无变化，已保留现有连接与接管状态',
      );
      return true;
    }

    final prevAppliedSourceKey = _appliedSourceKey;
    final prevAppliedNodeMap = _appliedNodeIdByName;
    final prevAppliedSha = _appliedConfigSha256;
    final prevSelectedGroup = _selectedGroupName;
    final prevSelectedNode = _selectedNodeName;
    final hadSysProxy = systemProxy.appliedByUs;
    final hadTun = tunManager.isEnabled;
    final nextSourceKey = sourceKey ?? _activeSourceKey;
    final nextNodeMap = nodeIdByName != null
        ? Map<String, String>.unmodifiable(nodeIdByName)
        : _activeNodeIdByName;

    _recordProfileApplyResult(
      profileId: profileId,
      status: ProfileApplyStatus.applying,
    );
    _setOperation(
      BackendOperationKind.applyProfile,
      BackendOperationStatus.inProgress,
      userMessage: '正在应用订阅配置…',
    );
    cancelDelayTests();
    _lastError = '';
    tunManager.setReloading(true);
    try {
      final savedMap = _effectiveSelectionMapFor(profileId);
      await backend.applyConfig(
        configYamlPath: yamlPath,
        selectedMap: savedMap,
      );
      // Commit applied state ONLY after core apply succeeds!
      _appliedProfileId = profileId;
      _appliedYamlPath = yamlPath;
      if (candidateSha.isNotEmpty) {
        _appliedConfigSha256 = candidateSha;
      }
      _appliedSourceKey = nextSourceKey;
      _appliedNodeIdByName = nextNodeMap;
      _appliedRevision++;
      _activeSourceKey = nextSourceKey;
      _activeNodeIdByName = nextNodeMap;
      _configRevision++;
      _providerLeafNodeIds.clear();
      _resetRuleHitStats(newRevision: _appliedRevision);
      _delayResults.clear();
      _providerErrors.clear();
      _providerErrorsById.clear();
      _updatingProviderIds.clear();
      _providerHealthResults.clear();
      _providerHealthTaskGen.updateAll((_, v) => v + 1);
      _proxyRev++;
      _providerRev++;
      // Preserve current selected group & node when still present after reload.
      _selectedGroupName = prevSelectedGroup;
      _selectedNodeName = prevSelectedNode;
      _recordProfileApplyResult(
        profileId: profileId,
        status: ProfileApplyStatus.applied,
      );
      await refreshCoreSnapshot();
      // Re-verify real OS proxy/TUN state after reload completes to distinguish
      // genuine disconnects from transient reload state.
      tunManager.setReloading(false);
      if (Platform.isWindows) {
        final port = backend.isRunning ? backend.activeMixedPort : isolatedConfig.mixedPort;
        await systemProxy.refreshStatus(
          targetPort: port,
          ownCorePid: backend.corePid,
          checkRecoveryJournal: false,
        );
        await tunManager.refreshEnvironment(checkJournal: false);
        if (hadTun && !tunManager.isEnabled) {
          _appendLocalLog('warning', '订阅重载后检测到 TUN 虚拟网卡未恢复（真实断开）');
        }
        if (hadSysProxy && !systemProxy.isSystemProxyActuallyEnabled) {
          _appendLocalLog('warning', '订阅重载后检测到系统代理状态已变更（真实断开）');
        }
        _pushTraySnapshot();
      }
      await verifyExit(
        targetProxyName: _resolveProbeTarget(),
        isSwitch: true,
        forceSpin: true,
      );
      _setOperation(
        BackendOperationKind.applyProfile,
        BackendOperationStatus.succeeded,
        userMessage: '已加载订阅配置（${_proxies.visibleGroups.length} 个代理组）',
      );
      return true;
    } catch (e) {
      tunManager.setReloading(false);
      // Keep the previously applied profile, hash, selections & live node-identity map intact!
      _activeSourceKey = prevAppliedSourceKey;
      _activeNodeIdByName = prevAppliedNodeMap;
      _appliedConfigSha256 = prevAppliedSha;
      _selectedGroupName = prevSelectedGroup;
      _selectedNodeName = prevSelectedNode;
      _lastError = LogRedactor.sanitizeError(e);
      final userMsg = _toUserFriendlyError(_lastError);
      _recordProfileApplyResult(
        profileId: profileId,
        status: ProfileApplyStatus.failed,
        error: userMsg,
        errorCode: 'apply_profile_failed',
      );
      _appendLocalLog('error', '切换订阅配置失败（已保留原配置与网络接管状态）：$_lastError');
      _setOperation(
        BackendOperationKind.applyProfile,
        BackendOperationStatus.failed,
        userMessage: '切换订阅配置失败，已保留原生效配置',
        errorCode: 'apply_profile_failed',
        technicalDetail: _lastError,
      );
      return false;
    } finally {
      tunManager.setReloading(false);
    }
  }

  /// Real Windows WinINet system proxy controller (conflict-safe, journaled).
  final WindowsSystemProxyManager systemProxy;

  /// Real Windows TUN virtual adapter controller (privilege-checked, journaled).
  final WindowsTunManager tunManager;

  /// Native Windows system tray, close-to-tray, and WM_ENDSESSION bridge.
  final WindowsDesktopBridge desktopBridge;

  /// Isolated real-time traffic, connection tracker, and persistent history controller.
  /// Listeners on [telemetry] update WITHOUT rebuilding the flag globe or home shell.
  final TrafficTelemetryController telemetry;

  /// Bounded, redacted, pause-capable log store with rotating disk persistence.
  final LogStore logStore;

  StreamSubscription<CoreLogEntry>? _logSub;
  StreamSubscription<CoreLifecycleStatus>? _statusSub;
  StreamSubscription<CoreDnsQueryEntry>? _dnsSub;
  StreamSubscription<Map<String, dynamic>>? _androidVpnSub;
  final ListQueue<CoreDnsQueryEntry> _dnsHistory = ListQueue<CoreDnsQueryEntry>();
  List<CoreDnsQueryEntry> get dnsQueryHistory => List.unmodifiable(_dnsHistory);
  void clearDnsQueryHistory() {
    _dnsHistory.clear();
    _safeNotify();
  }
  Timer? _pollTimer;
  Timer? _dnsNotifyTimer;
  Timer? _networkChangeDebounceTimer;
  Timer? _powerResumeDebounceTimer;
  int _networkChangeGen = 0;
  int _powerResumeGen = 0;
  int _modeSeq = 0;
  bool _dnsNotifyPending = false;
  DateTime? _lastBatchNotifyAt;
  bool _disposed = false;
  bool _telemetryInFlight = false;
  Future<void> _lifecycleQueue = Future<void>.value();
  Future<({bool success, String message})>? _toggleTunInFlight;
  Future<({bool success, String message})>? _toggleSysProxyInFlight;
  bool _closeToTray = false;
  bool get closeToTray => _closeToTray;

  Future<T> _runLifecycle<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _lifecycleQueue = _lifecycleQueue.catchError((_) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  void _scheduleNetworkChangeRecovery() {
    if (_disposed) return;
    final gen = ++_networkChangeGen;
    _networkChangeDebounceTimer?.cancel();
    _networkChangeDebounceTimer = Timer(const Duration(milliseconds: 600), () {
      if (_disposed || gen != _networkChangeGen) return;
      unawaited(() async {
        _appendLocalLog('warning', '检测到宿主机默认网络切换，正在重置连接并复核出口');
        if (backend.isRunning) {
          try {
            await backend.resetConnections();
          } catch (_) {}
          if (_disposed || gen != _networkChangeGen) return;
          await verifyExit();
        }
      }());
    });
  }

  void _schedulePowerResumeRecovery() {
    if (_disposed) return;
    final gen = ++_powerResumeGen;
    _powerResumeDebounceTimer?.cancel();
    _powerResumeDebounceTimer = Timer(const Duration(milliseconds: 1500), () {
      if (_disposed || gen != _powerResumeGen) return;
      unawaited(() async {
        _appendLocalLog('info', '检测到系统从休眠恢复，正在重置连接、清理 DNS 缓存并刷新网络状态');
        telemetry.resetSampleClock();
        if (backend.isRunning) {
          try {
            await backend.resetConnections();
          } catch (_) {}
          try {
            await backend.clearDnsCache();
          } catch (_) {}
        }
        if (Platform.isWindows) {
          final port =
              backend.isRunning ? backend.activeMixedPort : isolatedConfig.mixedPort;
          await tunManager.refreshEnvironment(force: true);
          await systemProxy.refreshStatus(
            targetPort: port,
            ownCorePid: backend.corePid,
            force: true,
          );
          _pushTraySnapshot();
        }
        if (_disposed || gen != _powerResumeGen) return;
        if (backend.isRunning) {
          await verifyExit();
        }
      }());
    });
  }

  // Independent revision counters so 1Hz telemetry / delay ticks do NOT rebuild
  // 5,000-30,000 `BackendRuleSummary` objects or untouched proxy group lists.
  int _stateRevision = 0;
  int _proxyRev = 0;
  int _ruleRev = 0;
  int _providerRev = 0;
  int _cachedBackendStateRevision = -1;
  bool _cachedBackendRunning = false;
  int? _cachedBackendPid;
  int _cachedBackendMixedPort = -1;
  BackendStateSnapshot? _cachedBackendState;
  int _cachedGroupsProxyRev = -1;
  List<BackendProxyGroupSummary>? _cachedGroupSummaries;
  int _cachedRulesRev = -1;
  bool _cachedRulesRunning = false;
  BackendRuleStatsState? _cachedRuleStatsState;
  int _cachedProvidersRev = -1;
  BackendProvidersState? _cachedProvidersState;

  /// Android-specific convenience getters strictly grounded in OS state.
  AndroidMihomoBackend? get androidBackend =>
      backend is AndroidMihomoBackend ? backend as AndroidMihomoBackend : null;
  bool get isAndroidVpnRunning => androidBackend?.isVpnRunning ?? false;
  String get androidVpnStateLabel => androidBackend?.vpnStateLabel ?? 'stopped';
  String get androidVpnError => androidBackend?.vpnError ?? '';
  String get androidNetworkLabel => androidBackend?.activeNetworkLabel ?? '未监听';
  AndroidVpnConfig get androidVpnConfig =>
      androidBackend?.vpnConfig ?? const AndroidVpnConfig();

  /// True strictly when real OS WinINet proxy AND TUN are BOTH active.
  bool get isDualProxyAndTunActive =>
      Platform.isWindows &&
      systemProxy.isSystemProxyActuallyEnabled &&
      tunManager.isEnabled;

  void _onNetworkSubStateChanged() {
    _pushTraySnapshot();
    _safeNotify();
  }

  /// Initializes Task 10 platform integrations read-only on startup:
  /// - Never closes Clash Party or alters live WinINet / TUN without user action;
  /// - Detects port conflicts, running proxies, privilege level, and stale recovery journals;
  /// - When relaunched after UAC elevation (`--admin-restart-for-tun`), securely
  ///   consumes the one-shot [PendingTunIntent] and automatically enables TUN
  ///   while preserving subscription, node selection, mode, and UI preferences.
  Future<void> initializeTask10Services({
    List<String> launchArgs = const [],
    MihomoMode? defaultModePreference,
    MihomoMode? launchModeOverride,
  }) async {
    await telemetry.initialize();
    await loadPersistedSession(
      defaultModePreference: defaultModePreference,
      launchModeOverride: launchModeOverride,
    );
    // Non-blocking startup load of local-only node exit records; notifies listeners when ready.
    unawaited(nodeExitStore.load());
    if (Platform.isWindows) {
      await systemProxy.refreshStatus(
        targetPort: isolatedConfig.mixedPort,
        ownCorePid: backend.corePid,
        checkRecoveryJournal: true,
      );
      await tunManager.refreshEnvironment(checkJournal: true);
      desktopBridge.onModeSelected = (m) => unawaited(setOutboundMode(m));
      desktopBridge.onToggleSystemProxy = () async {
        await toggleSystemProxy();
      };
      desktopBridge.onToggleTun = () async {
        await toggleTun();
      };
      desktopBridge.onCopyEnvCommand = () async {
        final cmd = WinInetBypassHelper.envCommand(
          backend.isRunning ? backend.activeMixedPort : isolatedConfig.mixedPort,
          shell: 'powershell',
        );
        await Clipboard.setData(ClipboardData(text: cmd));
        _appendLocalLog('info', '已复制 PowerShell 代理环境变量命令');
      };
      desktopBridge.onRequestExit = () async {
        await restoreAndQuit();
      };
      desktopBridge.onCloseRequested = () async {
        _devicePreferencesState = _devicePreferencesState.copyWith(
          pendingClosePrompt: true,
        );
        _safeNotify();
      };
      desktopBridge.onSessionEnding = () async {
        await systemProxy.restoreOnExit();
        if (tunManager.isEnabled && backend.isRunning) {
          await tunManager.disable(applyToCore: _applyTunPatch);
        }
      };
      desktopBridge.onPowerSuspend = () async {
        _powerResumeDebounceTimer?.cancel();
        _powerResumeGen++;
        tunManager.setBackground(true);
        _appendLocalLog('info', '检测到系统进入休眠，已暂停高频网络轮询');
      };
      desktopBridge.onPowerResume = () async {
        tunManager.setBackground(false);
        _schedulePowerResumeRecovery();
      };
      desktopBridge.onSessionLock = () async {
        stateMachine.dispatch(const AppVisibilityChangedEvent(false));
        tunManager.setBackground(true);
      };
      desktopBridge.onSessionUnlock = () async {
        stateMachine.dispatch(const AppVisibilityChangedEvent(true));
        tunManager.setBackground(false);
      };
      await desktopBridge.initialize();
      _pushTraySnapshot();

      // Handle post-UAC elevation restart cleanly (one-shot, no loop).
      final effectiveLaunchArgs = launchArgs.isNotEmpty
          ? launchArgs
          : await desktopBridge.getLaunchArgs();
      final isAdminRestartForTun =
          effectiveLaunchArgs.contains('--admin-restart-for-tun');
      final tokenArg = effectiveLaunchArgs
          .where((a) => a.startsWith('--tun-intent-token='))
          .firstOrNull;
      final expectedToken = tokenArg?.substring('--tun-intent-token='.length);
      if (isAdminRestartForTun) {
        await _consumePostElevationTunIntent(expectedToken: expectedToken);
      } else {
        // Clear any leftover expired intent from prior abandoned launch.
        await tunManager.intentStore.clear();
      }
    } else if (androidBackend != null) {
      final ab = androidBackend!;
      ab.attachEventChannel();
      try {
        final dirs = await ab.getAppDirs();
        final noBackupDir = dirs?['noBackupDir'];
        if (noBackupDir != null && noBackupDir.isNotEmpty) {
          FileRuntimeSessionStore.configureAndroidNoBackupDir(noBackupDir);
          FileNodeExitPersistence.configureAndroidNoBackupDir(noBackupDir);
          ProfileManager.configureAndroidNoBackupDir(noBackupDir);
          task13_bridge.configureAndroidNoBackupDir(noBackupDir);
        }
      } catch (_) {}
      try {
        final opts = await ab.getLastVpnOptions();
        if (opts != null && opts.isNotEmpty) {
          final modeStr = (opts['accessControlMode'] as String?) ?? 'all';
          final mode = AndroidAccessControlMode.values.firstWhere(
            (m) => m.key == modeStr,
            orElse: () => AndroidAccessControlMode.all,
          );
          final pkgsRaw = opts['accessControlPackages'];
          final pkgs = pkgsRaw is List
              ? pkgsRaw.map((e) => e.toString()).toSet()
              : <String>{};
          ab.updateVpnConfig(
            ab.vpnConfig.copyWith(
              ipv6: opts['ipv6'] as bool?,
              dnsHijacking: opts['dnsHijacking'] as bool?,
              allowBypass: opts['allowBypass'] as bool?,
              bypassPrivateRoutes: opts['bypassPrivateRoutes'] as bool?,
              mtu: (opts['mtu'] as num?)?.toInt(),
              stack: opts['stack'] as String?,
              congestionController: opts['congestionController'] as String?,
              accessControlMode: mode,
              accessControlPackages: pkgs,
              systemProxy: opts['systemProxy'] as bool?,
            ),
          );
        }
      } catch (_) {}
      await ab.refreshVpnState();
      _safeNotify();
    }
  }

  Future<void> _consumePostElevationTunIntent({String? expectedToken}) async {
    final intent = await tunManager.intentStore.consume(
      expectedToken: expectedToken,
    );
    if (!tunManager.privilege.isElevatedAdmin) {
      _setOperation(
        BackendOperationKind.toggleTun,
        BackendOperationStatus.failed,
        userMessage: '管理员重启后仍未获得管理员权限，已取消自动开启 TUN（不会循环弹窗）',
        errorCode: 'elevation_missing_after_restart',
      );
      return;
    }
    if (intent == null) {
      _setOperation(
        BackendOperationKind.toggleTun,
        BackendOperationStatus.failed,
        userMessage: '未找到有效的待执行 TUN 启动意图（可能已过期），请重新点击开启',
        errorCode: 'pending_tun_intent_invalid',
      );
      return;
    }

    _appendLocalLog('info', '检测到 UAC 提权重启成功，正在恢复订阅/节点/模式并自动开启 TUN');
    tunManager.updateConfig(intent.tunConfig);
    _mode = MihomoMode.fromApi(intent.outboundMode);
    _defaultModeState = BackendDefaultModeState(
      configuredDefaultMode: _configuredDefaultMode,
      startupAppliedMode: _mode,
      startupSource: StartupModeSource.elevationIntent,
      adoptedOnStartup: false,
      reason: '已按管理员提权重启意图恢复代理模式，未采用默认代理模式偏好',
      evaluatedAt: _clock().toUtc(),
    );
    if (intent.selectedGroupName.isNotEmpty) {
      _selectedGroupName = intent.selectedGroupName;
    }
    if (intent.selectedMap.isNotEmpty && intent.profileId.isNotEmpty) {
      final merged = Map<String, Map<String, String>>.from(
        _persistedSession.selectedMapByProfile,
      );
      merged[intent.profileId] = Map<String, String>.from(intent.selectedMap);
      _persistedSession = _persistedSession.copyWith(
        activeProfileId: intent.profileId,
        outboundMode: _mode,
        selectedGroupName: _selectedGroupName,
        selectedMapByProfile: merged,
        tunConfig: intent.tunConfig,
      );
    }

    if (intent.autoStartCore && !backend.isRunning) {
      final started = await startCore(
        configYamlPath: _defaultConfigYamlPath ?? isolatedConfig.configYamlPath,
        initialMode: _mode,
      );
      if (!started) {
        _setOperation(
          BackendOperationKind.toggleTun,
          BackendOperationStatus.failed,
          userMessage: '提权后内核启动失败，TUN 未开启',
          errorCode: 'core_start_failed_after_elevation',
          technicalDetail: LogRedactor.sanitizeError(_lastError),
        );
        return;
      }
    }

    final tunRes = await tunManager.enableDetailed(
      coreRunning: backend.isRunning,
      applyToCore: _applyTunPatch,
      allowTakeoverConfirmed: intent.allowTakeoverConfirmed,
    );
    if (tunRes.success && intent.sysProxyWasEnabled && !systemProxy.appliedByUs) {
      await systemProxy.enable(
        port: backend.isRunning ? backend.activeMixedPort : isolatedConfig.mixedPort,
        coreRunning: backend.isRunning,
        ownCorePid: backend.corePid,
      );
    }
    _setOperation(
      BackendOperationKind.toggleTun,
      tunRes.success
          ? BackendOperationStatus.succeeded
          : BackendOperationStatus.failed,
      userMessage: tunRes.message,
      errorCode: tunRes.success ? '' : tunRes.outcome.name,
    );
    _pushTraySnapshot();
  }

  void _pushTraySnapshot() {
    if (!Platform.isWindows || _disposed) return;
    final port = backend.isRunning ? backend.activeMixedPort : isolatedConfig.mixedPort;
    final tipParts = <String>[
      'Meridian',
      '模式:${mode.label}',
      if (systemProxy.isSystemProxyActuallyEnabled) '系统代理:开',
      if (tunManager.isEnabled) 'TUN:开',
      if (!backend.isRunning) '内核:未启动',
    ];
    unawaited(
      desktopBridge.updateTray(
        WindowsTraySnapshot(
          tooltip: tipParts.join(' | '),
          coreRunning: backend.isRunning,
          mode: mode,
          systemProxyEnabled: systemProxy.isSystemProxyActuallyEnabled,
          tunEnabled: tunManager.isEnabled,
          mixedPort: port,
          closeToTray: _closeToTray,
        ),
      ),
    );
  }

  void setCloseToTray(bool enabled) {
    if (enabled) {
      unawaited(applyDevicePreferences(const {'onClose': 'tray'}));
      return;
    }
    final nextPolicy = _devicePreferencesState.closePolicy == ClosePolicy.tray
        ? ClosePolicy.exit
        : _devicePreferencesState.closePolicy;
    _closeToTray = false;
    final nowUtc = _clock().toUtc();
    _devicePreferencesState = _devicePreferencesState.copyWith(
      closePolicy: nextPolicy,
      closeToTrayEffective: false,
      onClose: _devicePreferencesState.onClose.copyWith(
        actualValue: nextPolicy.storageValue,
        status: desktopBridge.isSupported
            ? DevicePrefApplyStatus.applied
            : DevicePrefApplyStatus.unsupported,
        updatedAt: nowUtc,
      ),
    );
    unawaited(desktopBridge.setCloseToTray(false));
    _pushTraySnapshot();
    _safeNotify();
  }

  /// P22-1: Resolves a pending close confirmation prompt triggered while
  /// `closePolicy == ClosePolicy.ask`.
  Future<void> resolveClosePrompt(ClosePolicy choice) async {
    _devicePreferencesState = _devicePreferencesState.copyWith(
      pendingClosePrompt: false,
    );
    _safeNotify();
    if (choice == ClosePolicy.tray) {
      await desktopBridge.hideWindow();
    } else if (choice == ClosePolicy.exit) {
      await restoreAndQuit();
    }
  }

  /// P22-1: Read-only refresh of real platform state for all 7 device
  /// preferences. Never triggers permission popups or modifies OS settings.
  Future<void> refreshDevicePreferencesState({
    Map<String, Object?> desired = const {},
  }) async {
    final nowUtc = _clock().toUtc();
    final isWin = desktopBridge.isSupported;
    final isAndroid = androidBackend != null;

    BackendDevicePrefItem unsupportedItem(String key, String message) =>
        BackendDevicePrefItem(
          key: key,
          capability: DevicePrefCapability.unsupported,
          desiredValue: desired[key],
          actualValue: null,
          status: DevicePrefApplyStatus.unsupported,
          errorCode: 'platform_unsupported',
          message: message,
          updatedAt: nowUtc,
        );

    BackendDevicePrefItem launchItem;
    BackendDevicePrefItem minimizedItem;
    BackendDevicePrefItem trayItem;
    BackendDevicePrefItem onCloseItem;
    ClosePolicy effectivePolicy = _devicePreferencesState.closePolicy;
    bool effectiveCloseToTray = false;

    if (isWin) {
      final raw = await desktopBridge.getDevicePrefState();
      if (raw == null) {
        BackendDevicePrefItem unavailable(String key) => BackendDevicePrefItem(
          key: key,
          capability: DevicePrefCapability.supported,
          desiredValue: desired[key],
          actualValue: null,
          status: DevicePrefApplyStatus.failed,
          errorCode: 'channel_unavailable',
          message: '当前运行环境未挂载 Windows 原生桌面通道',
          updatedAt: nowUtc,
        );
        launchItem = unavailable('launch');
        minimizedItem = unavailable('minimized');
        trayItem = unavailable('tray');
        onCloseItem = unavailable('onClose');
      } else {
        final launchActual = raw['launchEnabled'] == true;
        final launchSt = raw['launchQueryStatus'];
        final launchErr = (launchSt is int && launchSt != 0 && launchSt != 2)
            ? 'win32_reg_error_$launchSt'
            : '';
        launchItem = BackendDevicePrefItem(
          key: 'launch',
          capability: DevicePrefCapability.supported,
          desiredValue: desired['launch'],
          actualValue: launchActual,
          status: launchErr.isNotEmpty
              ? DevicePrefApplyStatus.failed
              : DevicePrefApplyStatus.applied,
          errorCode: launchErr,
          message: launchErr.isNotEmpty
              ? '读取 Windows 启动项注册表失败'
              : (launchActual ? '当前已开启开机启动' : '当前未开启开机启动'),
          updatedAt: nowUtc,
        );

        final desiredMin = desired['minimized'] == true;
        minimizedItem = BackendDevicePrefItem(
          key: 'minimized',
          capability: DevicePrefCapability.sessionOnly,
          desiredValue: desired['minimized'],
          actualValue: false,
          status: desiredMin
              ? DevicePrefApplyStatus.pendingRestart
              : DevicePrefApplyStatus.applied,
          message: desiredMin ? '已保存，将在下次自启动时生效' : '正常显示主窗口',
          updatedAt: nowUtc,
        );

        final trayCreated = raw['trayCreated'] == true;
        trayItem = BackendDevicePrefItem(
          key: 'tray',
          capability: DevicePrefCapability.supported,
          desiredValue: desired['tray'],
          actualValue: trayCreated,
          status: DevicePrefApplyStatus.applied,
          message: trayCreated ? '系统托盘已创建' : '系统托盘未启用',
          updatedAt: nowUtc,
        );

        effectivePolicy =
            ClosePolicy.tryParse(raw['closePolicy']?.toString()) ??
            ClosePolicy.ask;
        effectiveCloseToTray = raw['closeToTray'] == true && trayCreated;
        _closeToTray = effectiveCloseToTray;
        onCloseItem = BackendDevicePrefItem(
          key: 'onClose',
          capability: DevicePrefCapability.supported,
          desiredValue: desired['onClose'],
          actualValue: effectivePolicy.storageValue,
          status: DevicePrefApplyStatus.applied,
          message: switch (effectivePolicy) {
            ClosePolicy.ask => '关闭窗口时将询问处理方式',
            ClosePolicy.tray =>
              effectiveCloseToTray ? '关闭窗口时隐藏到系统托盘' : '托盘不可用，不会隐藏窗口',
            ClosePolicy.exit => '关闭窗口时恢复代理并退出',
          },
          updatedAt: nowUtc,
        );
      }
    } else {
      const msg = '仅 Windows 桌面平台支持该偏好';
      launchItem = unsupportedItem('launch', msg);
      minimizedItem = unsupportedItem('minimized', msg);
      trayItem = unsupportedItem('tray', msg);
      onCloseItem = unsupportedItem('onClose', msg);
    }

    BackendDevicePrefItem notifyItem;
    BackendDevicePrefItem speedItem;
    BackendDevicePrefItem hideRecentsItem;

    if (isAndroid) {
      final raw = await androidBackend!.getDevicePrefState();
      if (raw == null) {
        BackendDevicePrefItem unavailable(String key) => BackendDevicePrefItem(
          key: key,
          capability: DevicePrefCapability.supported,
          desiredValue: desired[key],
          actualValue: null,
          status: DevicePrefApplyStatus.failed,
          errorCode: 'channel_unavailable',
          message: '当前运行环境未挂载 Android 原生通道',
          updatedAt: nowUtc,
        );
        notifyItem = unavailable('notify');
        speedItem = unavailable('speedNotification');
        hideRecentsItem = unavailable('hideRecents');
      } else {
        final granted = raw['notificationsGranted'] == true;
        final needsPerm = raw['notificationsRequiresPermission'] == true;
        final preferred = raw['notificationsPreferred'] != false;
        notifyItem = BackendDevicePrefItem(
          key: 'notify',
          capability: needsPerm
              ? DevicePrefCapability.requiresPermission
              : DevicePrefCapability.supported,
          desiredValue: desired['notify'],
          actualValue: granted && preferred,
          permissionGranted: granted,
          status: granted
              ? DevicePrefApplyStatus.applied
              : DevicePrefApplyStatus.awaitingPermission,
          errorCode: granted ? '' : 'permission_required',
          message: granted ? '通知权限已授权' : '通知权限未授权或已在系统设置中关闭',
          updatedAt: nowUtc,
        );

        final speedActual = raw['speedNotificationEnabled'] == true;
        speedItem = BackendDevicePrefItem(
          key: 'speedNotification',
          capability: DevicePrefCapability.supported,
          desiredValue: desired['speedNotification'],
          actualValue: speedActual,
          status: DevicePrefApplyStatus.applied,
          message: speedActual ? '已启用通知栏速率刷新' : '已关闭通知栏速率刷新',
          updatedAt: nowUtc,
        );

        final hideActual = raw['hideRecentsEnabled'] == true;
        hideRecentsItem = BackendDevicePrefItem(
          key: 'hideRecents',
          capability: DevicePrefCapability.supported,
          desiredValue: desired['hideRecents'],
          actualValue: hideActual,
          status: DevicePrefApplyStatus.applied,
          message: hideActual ? '已对最近任务隐藏' : '最近任务保持可见',
          updatedAt: nowUtc,
        );
      }
    } else {
      const msg = '仅 Android 平台支持该偏好';
      notifyItem = unsupportedItem('notify', msg);
      speedItem = unsupportedItem('speedNotification', msg);
      hideRecentsItem = unsupportedItem('hideRecents', msg);
    }

    _devicePreferencesState = BackendDevicePreferencesState(
      launch: launchItem,
      minimized: minimizedItem,
      tray: trayItem,
      onClose: onCloseItem,
      notify: notifyItem,
      speedNotification: speedItem,
      hideRecents: hideRecentsItem,
      closePolicy: effectivePolicy,
      closeToTrayEffective: effectiveCloseToTray,
      pendingClosePrompt: _devicePreferencesState.pendingClosePrompt,
    );
    _safeNotify();
  }

  /// P22-1: Applies device-local preference changes to the current platform
  /// bridge when supported, strictly without touching outbound mode, active
  /// core, system proxy, TUN, or VPN state.
  Future<void> applyDevicePreferences(Map<String, Object?> changes) async {
    final nowUtc = _clock().toUtc();
    var next = _devicePreferencesState;
    final isWin = desktopBridge.isSupported;
    final isAndroid = androidBackend != null;

    if (changes.containsKey('launch')) {
      final desired = changes['launch'] == true;
      if (!isWin) {
        next = next.copyWith(
          launch: BackendDevicePrefItem(
            key: 'launch',
            capability: DevicePrefCapability.unsupported,
            desiredValue: desired,
            actualValue: null,
            status: DevicePrefApplyStatus.unsupported,
            errorCode: 'platform_unsupported',
            message: '仅 Windows 桌面平台支持开机自启',
            updatedAt: nowUtc,
          ),
        );
      } else {
        final res = await desktopBridge.setLaunchAtStartup(desired);
        final ok = res['ok'] == true;
        next = next.copyWith(
          launch: BackendDevicePrefItem(
            key: 'launch',
            capability: DevicePrefCapability.supported,
            desiredValue: desired,
            actualValue: res.containsKey('enabled') ? res['enabled'] == true : null,
            status: ok
                ? DevicePrefApplyStatus.applied
                : DevicePrefApplyStatus.failed,
            errorCode: (res['errorCode'] as String?) ?? '',
            message: (res['message'] as String?) ?? '',
            updatedAt: nowUtc,
          ),
        );
      }
    }

    if (changes.containsKey('minimized')) {
      final desired = changes['minimized'] == true;
      next = next.copyWith(
        minimized: isWin
            ? BackendDevicePrefItem(
                key: 'minimized',
                capability: DevicePrefCapability.sessionOnly,
                desiredValue: desired,
                actualValue: false,
                status: desired
                    ? DevicePrefApplyStatus.pendingRestart
                    : DevicePrefApplyStatus.applied,
                message: desired ? '已保存，将在下次自启动时生效' : '正常显示主窗口',
                updatedAt: nowUtc,
              )
            : BackendDevicePrefItem(
                key: 'minimized',
                capability: DevicePrefCapability.unsupported,
                desiredValue: desired,
                actualValue: null,
                status: DevicePrefApplyStatus.unsupported,
                errorCode: 'platform_unsupported',
                message: '仅 Windows 桌面平台支持启动最小化',
                updatedAt: nowUtc,
              ),
      );
    }

    if (changes.containsKey('tray')) {
      final desired = changes['tray'] == true;
      if (!isWin) {
        next = next.copyWith(
          tray: BackendDevicePrefItem(
            key: 'tray',
            capability: DevicePrefCapability.unsupported,
            desiredValue: desired,
            actualValue: null,
            status: DevicePrefApplyStatus.unsupported,
            errorCode: 'platform_unsupported',
            message: '仅 Windows 桌面平台支持系统托盘',
            updatedAt: nowUtc,
          ),
        );
      } else {
        final res = await desktopBridge.setTrayEnabled(desired);
        final ok = res['ok'] == true;
        final actual = res.containsKey('enabled') ? res['enabled'] == true : null;
        final closeToTray = res['closeToTray'] == true && actual == true;
        _closeToTray = closeToTray;
        next = next.copyWith(
          tray: BackendDevicePrefItem(
            key: 'tray',
            capability: DevicePrefCapability.supported,
            desiredValue: desired,
            actualValue: actual,
            status: ok
                ? DevicePrefApplyStatus.applied
                : DevicePrefApplyStatus.failed,
            errorCode: (res['errorCode'] as String?) ?? '',
            message: (res['message'] as String?) ?? '',
            updatedAt: nowUtc,
          ),
          closeToTrayEffective: closeToTray,
        );
      }
    }

    if (changes.containsKey('onClose')) {
      final policy =
          ClosePolicy.tryParse(changes['onClose']?.toString()) ?? ClosePolicy.ask;
      if (!isWin) {
        next = next.copyWith(
          closePolicy: policy,
          closeToTrayEffective: false,
          onClose: BackendDevicePrefItem(
            key: 'onClose',
            capability: DevicePrefCapability.unsupported,
            desiredValue: policy.storageValue,
            actualValue: null,
            status: DevicePrefApplyStatus.unsupported,
            errorCode: 'platform_unsupported',
            message: '仅 Windows 桌面平台支持三态关闭策略',
            updatedAt: nowUtc,
          ),
        );
      } else {
        final res = await desktopBridge.setClosePolicy(policy.storageValue);
        final ok = res['ok'] == true;
        final actualPolicy =
            ClosePolicy.tryParse(res['policy']?.toString()) ?? policy;
        final closeToTray = res['closeToTray'] == true;
        _closeToTray = closeToTray;
        next = next.copyWith(
          closePolicy: actualPolicy,
          closeToTrayEffective: closeToTray,
          onClose: BackendDevicePrefItem(
            key: 'onClose',
            capability: DevicePrefCapability.supported,
            desiredValue: policy.storageValue,
            actualValue: ok ? actualPolicy.storageValue : null,
            status: ok
                ? DevicePrefApplyStatus.applied
                : DevicePrefApplyStatus.failed,
            errorCode: (res['errorCode'] as String?) ?? '',
            message: (res['message'] as String?) ?? '',
            updatedAt: nowUtc,
          ),
        );
        _pushTraySnapshot();
      }
    }

    if (changes.containsKey('notify')) {
      final desired = changes['notify'] == true;
      if (!isAndroid) {
        next = next.copyWith(
          notify: BackendDevicePrefItem(
            key: 'notify',
            capability: DevicePrefCapability.unsupported,
            desiredValue: desired,
            actualValue: null,
            status: DevicePrefApplyStatus.unsupported,
            errorCode: 'platform_unsupported',
            message: '仅 Android 平台支持通知权限管理',
            updatedAt: nowUtc,
          ),
        );
      } else {
        final res = await androidBackend!.setNotificationEnabled(desired);
        final ok = res['ok'] == true;
        final awaiting = res['awaitingPermission'] == true;
        final granted = res.containsKey('granted') ? res['granted'] == true : null;
        next = next.copyWith(
          notify: BackendDevicePrefItem(
            key: 'notify',
            capability: DevicePrefCapability.requiresPermission,
            desiredValue: desired,
            actualValue: res.containsKey('enabled') ? res['enabled'] == true : null,
            permissionGranted: granted,
            status: awaiting
                ? DevicePrefApplyStatus.awaitingPermission
                : (ok
                    ? DevicePrefApplyStatus.applied
                    : DevicePrefApplyStatus.failed),
            errorCode: (res['errorCode'] as String?) ?? '',
            message: (res['message'] as String?) ?? '',
            updatedAt: nowUtc,
          ),
        );
      }
    }

    if (changes.containsKey('speedNotification')) {
      final desired = changes['speedNotification'] == true;
      if (!isAndroid) {
        next = next.copyWith(
          speedNotification: BackendDevicePrefItem(
            key: 'speedNotification',
            capability: DevicePrefCapability.unsupported,
            desiredValue: desired,
            actualValue: null,
            status: DevicePrefApplyStatus.unsupported,
            errorCode: 'platform_unsupported',
            message: '仅 Android 平台支持通知栏速率显示',
            updatedAt: nowUtc,
          ),
        );
      } else {
        final res = await androidBackend!.setSpeedNotificationEnabled(desired);
        final ok = res['ok'] == true;
        next = next.copyWith(
          speedNotification: BackendDevicePrefItem(
            key: 'speedNotification',
            capability: DevicePrefCapability.supported,
            desiredValue: desired,
            actualValue: res.containsKey('enabled') ? res['enabled'] == true : null,
            status: ok
                ? DevicePrefApplyStatus.applied
                : DevicePrefApplyStatus.failed,
            errorCode: (res['errorCode'] as String?) ?? '',
            message: (res['message'] as String?) ?? '',
            updatedAt: nowUtc,
          ),
        );
      }
    }

    if (changes.containsKey('hideRecents')) {
      final desired = changes['hideRecents'] == true;
      if (!isAndroid) {
        next = next.copyWith(
          hideRecents: BackendDevicePrefItem(
            key: 'hideRecents',
            capability: DevicePrefCapability.unsupported,
            desiredValue: desired,
            actualValue: null,
            status: DevicePrefApplyStatus.unsupported,
            errorCode: 'platform_unsupported',
            message: '仅 Android 平台支持最近任务隐藏',
            updatedAt: nowUtc,
          ),
        );
      } else {
        final res = await androidBackend!.setHideRecentsEnabled(desired);
        final ok = res['ok'] == true;
        next = next.copyWith(
          hideRecents: BackendDevicePrefItem(
            key: 'hideRecents',
            capability: DevicePrefCapability.supported,
            desiredValue: desired,
            actualValue: res.containsKey('enabled') ? res['enabled'] == true : null,
            status: ok
                ? DevicePrefApplyStatus.applied
                : DevicePrefApplyStatus.failed,
            errorCode: (res['errorCode'] as String?) ?? '',
            message: (res['message'] as String?) ?? '',
            updatedAt: nowUtc,
          ),
        );
      }
    }

    _devicePreferencesState = next;
    _safeNotify();
  }

  Future<({bool success, String error})> _applyTunPatch(
    Map<String, dynamic> tunConfig,
  ) async {
    try {
      await backend.updateTunConfig(tunConfig);
      return (success: true, error: '');
    } catch (e) {
      return (success: false, error: e.toString());
    }
  }

  Future<({bool success, String message})> refreshSystemNetworkState() async {
    if (Platform.isWindows) {
      final port = backend.isRunning ? backend.activeMixedPort : isolatedConfig.mixedPort;
      await systemProxy.refreshStatus(
        targetPort: port,
        ownCorePid: backend.corePid,
        checkRecoveryJournal: true,
      );
      await tunManager.refreshEnvironment(checkJournal: true);
      _pushTraySnapshot();
      return (success: true, message: '已刷新系统代理、端口冲突与网卡状态');
    }
    if (androidBackend != null) {
      await androidBackend!.refreshVpnState();
      _safeNotify();
      return (success: true, message: '已刷新 Android VPN 状态');
    }
    return (success: false, message: '当前平台无可用网络接口');
  }

  Future<({bool success, String message})> toggleSystemProxy({
    bool allowOverrideExisting = false,
  }) async {
    final active = _toggleSysProxyInFlight;
    if (active != null) return active;
    final future = _runLifecycle(
      () => _doToggleSystemProxy(
        allowOverrideExisting: allowOverrideExisting,
      ),
    );
    _toggleSysProxyInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_toggleSysProxyInFlight, future)) {
        _toggleSysProxyInFlight = null;
      }
    }
  }

  Future<({bool success, String message})> _doToggleSystemProxy({
    bool allowOverrideExisting = false,
  }) async {
    final port = backend.isRunning ? backend.activeMixedPort : isolatedConfig.mixedPort;
    if (systemProxy.appliedByUs) {
      final res = await systemProxy.disableAndRestore(
        targetPort: port,
        ownCorePid: backend.corePid,
      );
      _appendLocalLog(res.success ? 'info' : 'warning', res.message);
      _pushTraySnapshot();
      return res;
    }
    final res = await systemProxy.enable(
      port: port,
      coreRunning: backend.isRunning,
      ownCorePid: backend.corePid,
      allowOverrideExisting: allowOverrideExisting,
    );
    _appendLocalLog(res.success ? 'info' : 'warning', res.message);
    _pushTraySnapshot();
    return res;
  }

  Future<({bool success, String message})> toggleTun({
    bool allowTakeoverConfirmed = false,
    bool autoElevate = true,
  }) async {
    final active = _toggleTunInFlight;
    if (active != null) return active;
    final future = _runLifecycle(
      () => _doToggleTun(
        allowTakeoverConfirmed: allowTakeoverConfirmed,
        autoElevate: autoElevate,
      ),
    );
    _toggleTunInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_toggleTunInFlight, future)) {
        _toggleTunInFlight = null;
      }
    }
  }

  Future<({bool success, String message})> _doToggleTun({
    bool allowTakeoverConfirmed = false,
    bool autoElevate = true,
  }) async {
    if (tunManager.isEnabled) {
      _setOperation(
        BackendOperationKind.toggleTun,
        BackendOperationStatus.inProgress,
        userMessage: '正在关闭 TUN 并恢复路由…',
      );
      final res = await tunManager.disable(applyToCore: _applyTunPatch);
      _appendLocalLog(res.success ? 'info' : 'warning', res.message);
      _setOperation(
        BackendOperationKind.toggleTun,
        res.success
            ? BackendOperationStatus.succeeded
            : BackendOperationStatus.failed,
        userMessage: res.message,
        errorCode: res.success ? '' : 'tun_disable_failed',
      );
      _pushTraySnapshot();
      return res;
    }

    _setOperation(
      BackendOperationKind.toggleTun,
      BackendOperationStatus.inProgress,
      userMessage: '正在检查管理员权限与网络路由冲突…',
    );
    await tunManager.refreshEnvironment();

    // Non-admin path: automatically persist pending TUN intent and request UAC.
    if (Platform.isWindows && !tunManager.privilege.canCreateTunDirectly) {
      if (!autoElevate) {
        const msg = '开启 Windows TUN 需要管理员权限（UAC）';
        _setOperation(
          BackendOperationKind.toggleTun,
          BackendOperationStatus.failed,
          userMessage: msg,
          errorCode: 'needs_elevation',
        );
        return (success: false, message: msg);
      }

      final intent = PendingTunIntent(
        intentToken: PendingTunIntent.generateToken(),
        sourcePid: pid,
        requestedAtIso: DateTime.now().toIso8601String(),
        tunConfig: tunManager.config,
        profileId: _activeProfileId,
        outboundMode: _mode.apiValue,
        selectedGroupName: _selectedGroupName,
        selectedNodeName: _selectedNodeName,
        selectedMap: _savedSelectionMapFor(_activeProfileId),
        sysProxyWasEnabled: systemProxy.appliedByUs,
        allowTakeoverConfirmed: allowTakeoverConfirmed,
        autoStartCore: true,
      );
      _elevationPending = true;
      _setOperation(
        BackendOperationKind.requestElevation,
        BackendOperationStatus.inProgress,
        userMessage: '正在申请管理员权限（UAC），授权后将自动重启并开启 TUN…',
      );
      final elev = await tunManager.persistIntentAndRequestElevation(intent);
      if (!elev.accepted) {
        _elevationPending = false;
        _setOperation(
          BackendOperationKind.requestElevation,
          elev.cancelled
              ? BackendOperationStatus.cancelled
              : BackendOperationStatus.failed,
          userMessage: elev.cancelled
              ? '已取消管理员权限申请，TUN 未开启（现有配置保持不变）'
              : (elev.message.isNotEmpty ? elev.message : '申请管理员权限失败'),
          errorCode: elev.status.name,
        );
        return (success: false, message: _operation.userMessage);
      }

      // User accepted UAC: gracefully stop owned core & restore system proxy
      // before exiting so the elevated instance takes over cleanly!
      await _persistSession(wasCoreRunning: true);
      try {
        await systemProxy.restoreOnExit().timeout(const Duration(seconds: 3));
      } catch (_) {}
      try {
        if (backend.isRunning) {
          await _stopCoreUnserialized(reprobeDirectAfterStop: false)
              .timeout(const Duration(seconds: 3));
        }
      } catch (_) {}
      await desktopBridge.quitApplication();
      return (success: true, message: '已授权管理员权限，正在重启并自动开启 TUN…');
    }

    // Already elevated admin: auto-start core if needed, then enable TUN.
    if (!backend.isRunning) {
      final started = await _startCoreUnserialized(
        configYamlPath: _defaultConfigYamlPath ?? isolatedConfig.configYamlPath,
        initialMode: _mode,
      );
      if (!started) {
        final msg = _lastError.isNotEmpty ? '内核启动失败：$_lastError' : '内核启动失败，无法开启 TUN';
        _setOperation(
          BackendOperationKind.toggleTun,
          BackendOperationStatus.failed,
          userMessage: msg,
          errorCode: 'core_start_failed',
        );
        return (success: false, message: msg);
      }
    }

    final res = await tunManager.enableDetailed(
      coreRunning: backend.isRunning,
      applyToCore: _applyTunPatch,
      allowTakeoverConfirmed: allowTakeoverConfirmed,
    );
    _appendLocalLog(res.success ? 'info' : 'warning', res.message);
    _setOperation(
      BackendOperationKind.toggleTun,
      res.success
          ? BackendOperationStatus.succeeded
          : BackendOperationStatus.failed,
      userMessage: res.message,
      errorCode: res.success ? '' : res.outcome.name,
    );
    _pushTraySnapshot();
    return (success: res.success, message: res.message);
  }

  void setAndroidVpnConfig(AndroidVpnConfig next) {
    final ab = androidBackend;
    if (ab == null) return;
    ab.updateVpnConfig(next);
    unawaited(ab.saveVpnOptions(next).catchError((_) => false));
    _safeNotify();
  }

  Future<({bool success, String message})> enableAndroidVpn() =>
      _runLifecycle(_enableAndroidVpnUnserialized);

  Future<({bool success, String message})> _enableAndroidVpnUnserialized() async {
    final ab = androidBackend;
    if (ab == null) return (success: false, message: '非 Android 平台');
    if (!backend.isRunning) {
      final ok = await _startCoreUnserialized();
      if (!ok) {
        return (success: false, message: lastError.isNotEmpty ? lastError : '内核启动失败');
      }
    }
    final granted = await ab.prepareVpn();
    if (!granted) {
      _appendLocalLog('warning', '用户未授予 Android VPN 权限');
      _safeNotify();
      return (success: false, message: '用户未授予 Android VPN 权限');
    }
    final res = await ab.startVpn();
    _appendLocalLog(
      res.started ? 'info' : 'warning',
      res.started ? '正在启动 Android 原生 VpnService…' : res.message,
    );
    _safeNotify();
    return (success: res.started, message: res.started ? '已启动 VPN 服务' : res.message);
  }

  Future<({bool success, String message})> disableAndroidVpn() =>
      _runLifecycle(_disableAndroidVpnUnserialized);

  Future<({bool success, String message})> _disableAndroidVpnUnserialized() async {
    final ab = androidBackend;
    if (ab == null) return (success: false, message: '非 Android 平台');
    await ab.stopVpn();
    _appendLocalLog('info', '已请求断开 Android VPN');
    _safeNotify();
    return (success: true, message: '已断开 VPN');
  }

  Future<({bool success, String message})> toggleAndroidVpn() {
    if (isAndroidVpnRunning) return disableAndroidVpn();
    return enableAndroidVpn();
  }

  Future<List<AndroidInstalledApp>> listAndroidInstalledApps({
    bool includeSystem = false,
  }) async {
    final ab = androidBackend;
    if (ab == null) return const [];
    return ab.listInstalledApps(includeSystem: includeSystem);
  }

  Future<void> openAndroidBatterySettings() async {
    await androidBackend?.openBatterySettings();
  }

  /// Optional callback invoked before process quit (tray/window exit) so
  /// pending subscription/profile persistence finishes cleanly.
  Future<void> Function()? onBeforeQuitFlush;

  Future<void> restoreAndQuit() async {
    try {
      await onBeforeQuitFlush?.call().timeout(const Duration(seconds: 3));
    } catch (_) {}
    try {
      await systemProxy.restoreOnExit().timeout(const Duration(seconds: 3));
    } catch (_) {}
    try {
      if (tunManager.isEnabled && backend.isRunning) {
        await tunManager
            .disable(applyToCore: _applyTunPatch)
            .timeout(const Duration(seconds: 3));
      }
    } catch (_) {}
    try {
      if (backend.isRunning) {
        await stopCore().timeout(const Duration(seconds: 3));
      }
    } catch (_) {}
    await desktopBridge.quitApplication();
  }

  CoreLifecycleStatus _lifecycle = CoreLifecycleStatus.stopped;
  CoreLifecycleStatus get lifecycle => _lifecycle;

  RealConnectionPhase _phase = RealConnectionPhase.stopped;
  RealConnectionPhase get phase => _phase;

  MihomoMode _mode = MihomoMode.rule;
  MihomoMode get mode => _mode;

  CoreProxiesSnapshot _proxies = CoreProxiesSnapshot.empty;
  CoreProxiesSnapshot get proxies => _proxies;

  List<CoreProviderItem> _providers = const [];
  List<CoreProviderItem> get providers => _providers;

  final Map<String, String> _providerErrors = {};
  Map<String, String> get providerErrors => Map.unmodifiable(_providerErrors);

  final Set<String> _updatingProviders = {};
  Set<String> get updatingProviders => Set.unmodifiable(_updatingProviders);

  ProviderLoadStage _providerLoadStage = ProviderLoadStage.idle;
  bool? _lastProviderRefreshSucceeded;
  String _providerRefreshError = '';
  DateTime? _lastProvidersLoadedAt;
  int _providerRefreshSeq = 0;

  final Map<String, String> _providerErrorsById = {};
  Map<String, String> get providerErrorsById =>
      Map.unmodifiable(_providerErrorsById);

  final Set<String> _updatingProviderIds = {};
  Set<String> get updatingProviderIds => Set.unmodifiable(_updatingProviderIds);

  final Map<String, BackendProviderHealthCheckResult> _providerHealthResults = {};
  Map<String, BackendProviderHealthCheckResult> get providerHealthResults =>
      Map.unmodifiable(_providerHealthResults);

  final Map<String, int> _providerHealthTaskGen = {};
  int _providerHealthTaskSeq = 0;

  BackendProviderHealthCheckResult? latestProviderHealthCheck(String providerId) =>
      _providerHealthResults[providerId];

  Set<String> _computeCollidingProviderNames() {
    final kindsByName = <String, Set<String>>{};
    for (final p in _providers) {
      kindsByName.putIfAbsent(p.name, () => <String>{}).add(p.providerKind);
    }
    return {
      for (final entry in kindsByName.entries)
        if (entry.value.length > 1) entry.key,
    };
  }

  /// Structured, read-only external provider state exposed via `backendState`.
  BackendProvidersState get providersState {
    final cached = _cachedProvidersState;
    if (cached != null && _cachedProvidersRev == _providerRev) {
      return cached;
    }
    final collisions = _computeCollidingProviderNames();
    final sortedCollisions = collisions.toList()..sort();
    final next = BackendProvidersState(
      loadStage: _providerLoadStage,
      lastRefreshSucceeded: _lastProviderRefreshSucceeded,
      lastError: _providerRefreshError,
      lastLoadedAt: _lastProvidersLoadedAt?.toUtc(),
      items: [
        for (final p in _providers)
          BackendProviderSummary(
            providerId: p.providerId,
            name: p.name,
            type: p.type,
            kind: p.providerKind,
            vehicleType: p.vehicleType,
            count: p.count,
            updateAt: p.updateAt?.toUtc(),
            isUpdating: _updatingProviderIds.contains(p.providerId) ||
                (!collisions.contains(p.name) &&
                    _updatingProviders.contains(p.name)),
            lastError: _providerErrorsById[p.providerId] ??
                (!collisions.contains(p.name)
                    ? (_providerErrors[p.name] ?? '')
                    : ''),
            hasNameCollision: collisions.contains(p.name),
            isShadowedByCoreNameCollision:
                collisions.contains(p.name) && p.isProxyProvider,
            healthCheck: _providerHealthResults[p.providerId],
          ),
      ],
      updatingProviderIds: (_updatingProviderIds.toList()..sort()),
      providerErrorsById: Map.unmodifiable(_providerErrorsById),
      collidingNames: sortedCollisions,
      coreNote: sortedCollisions.isEmpty
          ? ''
          : '检测到同名跨类型提供器（${sortedCollisions.join('、')}）；当前锁定内核 IPC 按名称寻址时规则提供器会覆盖代理提供器，请重命名以避免冲突。',
    );
    _cachedProvidersState = next;
    _cachedProvidersRev = _providerRev;
    return next;
  }

  String _selectedGroupName = '';
  String get selectedGroupName => _selectedGroupName;

  String _lastRuleGroupName = '';

  String _selectedNodeName = '';
  String get selectedNodeName => _selectedNodeName;

  /// Aligns `_selectedGroupName` and `_selectedNodeName` strictly with the
  /// active outbound mode and the live core proxy snapshot:
  /// - `global`: ALWAYS binds to `GLOBAL` and its real `now` value (including `DIRECT`).
  /// - `rule`: ALWAYS binds to the active subscription rule group (never `GLOBAL`).
  /// - `direct`: keeps `_lastRuleGroupName` intact and reports `DIRECT`.
  void _syncSelectionForCurrentMode() {
    if (_proxies.items.isEmpty) return;
    switch (_mode) {
      case MihomoMode.global:
        final globalGroup = _proxies['GLOBAL'];
        if (globalGroup != null) {
          if (_selectedGroupName.isNotEmpty && _selectedGroupName != 'GLOBAL') {
            _lastRuleGroupName = _selectedGroupName;
          }
          _selectedGroupName = 'GLOBAL';
          _selectedNodeName = globalGroup.now;
        }
      case MihomoMode.rule:
        final visibleNonGlobal = _proxies.visibleGroups
            .where((g) => g.name != 'GLOBAL')
            .toList(growable: false);
        final allNonGlobal = _proxies.allGroups
            .where((g) => g.name != 'GLOBAL')
            .toList(growable: false);
        CoreProxyItem? target;
        if (_lastRuleGroupName.isNotEmpty &&
            _lastRuleGroupName != 'GLOBAL' &&
            _proxies[_lastRuleGroupName] != null) {
          target = _proxies[_lastRuleGroupName];
        } else if (_selectedGroupName.isNotEmpty &&
            _selectedGroupName != 'GLOBAL' &&
            _proxies[_selectedGroupName] != null) {
          target = _proxies[_selectedGroupName];
        } else if (visibleNonGlobal.isNotEmpty) {
          target = visibleNonGlobal.first;
        } else if (allNonGlobal.isNotEmpty) {
          target = allNonGlobal.first;
        } else if (_proxies.visibleGroups.isNotEmpty) {
          target = _proxies.visibleGroups.first;
        } else if (_proxies.allGroups.isNotEmpty) {
          target = _proxies.allGroups.first;
        }
        if (target != null) {
          if (target.name != 'GLOBAL') {
            _lastRuleGroupName = target.name;
          }
          _selectedGroupName = target.name;
          _selectedNodeName = target.now;
        }
      case MihomoMode.direct:
        if (_selectedGroupName.isNotEmpty && _selectedGroupName != 'GLOBAL') {
          _lastRuleGroupName = _selectedGroupName;
        }
        _selectedGroupName = '';
        _selectedNodeName = 'DIRECT';
    }
  }

  List<CoreRuleItem> _rules = const [];
  List<CoreRuleItem> get rules => _buildEnrichedRules();

  // P06-1 / STAB-02: Per-revision unique-connection rule hit tracking with
  // active-set + bounded recent-closed LRU pruning so stats never freeze.
  static const int _maxRecentClosedRuleConnIds = 2000;
  int _ruleStatsRevision = 0;
  String _lastRuleListSignature = '';
  DateTime? _ruleStatsPeriodStart;
  DateTime? _ruleStatsPeriodEnd;
  bool _ruleStatsSampled = false;
  bool _ruleStatsTruncated = false;
  final Map<int, int> _ruleHitCountsByIndex = {};
  final Set<String> _seenRuleConnIds = {};
  final Set<String> _unattributedConnIds = {};
  final LinkedHashSet<String> _recentClosedRuleConnIds = LinkedHashSet<String>();
  final LinkedHashSet<String> _recentClosedUnattrConnIds =
      LinkedHashSet<String>();

  void _resetRuleHitStats({int? newRevision, bool clearRules = false}) {
    if (newRevision != null) {
      _ruleStatsRevision = newRevision;
    } else if (_appliedRevision > _ruleStatsRevision) {
      _ruleStatsRevision = _appliedRevision;
    } else {
      _ruleStatsRevision++;
    }
    _ruleStatsPeriodStart = null;
    _ruleStatsPeriodEnd = null;
    _ruleStatsSampled = false;
    _ruleStatsTruncated = false;
    _ruleHitCountsByIndex.clear();
    _seenRuleConnIds.clear();
    _unattributedConnIds.clear();
    _recentClosedRuleConnIds.clear();
    _recentClosedUnattrConnIds.clear();
    if (clearRules) {
      _rules = const [];
      _lastRuleListSignature = '';
    }
    _ruleRev++;
    _stateRevision++;
  }

  static List<CoreRuleItem> _assignRuleIdentities(
    List<CoreRuleItem> rawRules, {
    required int configRevision,
  }) {
    final seenCounts = <String, int>{};
    return List<CoreRuleItem>.generate(rawRules.length, (i) {
      final r = rawRules[i];
      final key = '${r.type}\u0000${r.payload}\u0000${r.proxy}';
      final ordinal = seenCounts[key] ?? 0;
      seenCounts[key] = ordinal + 1;
      final ruleId = CoreRuleItem.computeRuleId(
        configRevision: configRevision,
        type: r.type,
        payload: r.payload,
        proxy: r.proxy,
        occurrenceOrdinal: ordinal,
      );
      return CoreRuleItem(
        index: i,
        type: r.type,
        payload: r.payload,
        proxy: r.proxy,
        ruleId: ruleId,
        configRevision: configRevision,
        occurrenceOrdinal: ordinal,
        isShadowedDuplicate: ordinal > 0,
      );
    }, growable: false);
  }

  static Future<List<CoreRuleItem>> _assignRuleIdentitiesAsync(
    List<CoreRuleItem> rawRules, {
    required int configRevision,
  }) {
    if (rawRules.length < 100) {
      return Future.value(
        _assignRuleIdentities(rawRules, configRevision: configRevision),
      );
    }
    return Isolate.run(
      () => _assignRuleIdentities(rawRules, configRevision: configRevision),
    );
  }

  String _computeRuleListSignature(List<CoreRuleItem> list) {
    final sb = StringBuffer();
    for (var i = 0; i < list.length; i++) {
      final r = list[i];
      sb
        ..write(i)
        ..write('|')
        ..write(r.type)
        ..write('|')
        ..write(r.payload)
        ..write('|')
        ..write(r.proxy)
        ..write('\n');
    }
    return sb.toString();
  }

  List<CoreRuleItem> _buildEnrichedRules() {
    final canReportCounts = backend.isRunning && _ruleStatsSampled;
    return List<CoreRuleItem>.generate(_rules.length, (i) {
      final r = _rules[i];
      final hitCount = (!canReportCounts || r.isShadowedDuplicate)
          ? null
          : (_ruleHitCountsByIndex[i] ?? 0);
      return r.copyWithStats(
        hitCount: hitCount,
        clearHitCount: hitCount == null,
        statsPeriodStart: _ruleStatsPeriodStart?.toUtc(),
        statsPeriodEnd: _ruleStatsPeriodEnd?.toUtc(),
      );
    }, growable: false);
  }

  bool _ingestRuleHitsFromConnections(List<CoreConnectionItem> conns) {
    if (!backend.isRunning) return false;
    final nowUtc = _clock().toUtc();
    var changed = false;
    if (!_ruleStatsSampled) {
      _ruleStatsSampled = true;
      _ruleStatsPeriodStart ??= nowUtc;
      changed = true;
    }
    _ruleStatsPeriodEnd = nowUtc;

    final activeIds = <String>{};
    for (final c in conns) {
      final id = c.id.trim();
      final idx = c.ruleIndex;
      if (id.isEmpty) continue;
      activeIds.add(id);
      if (idx == null || idx < 0 || idx >= _rules.length) {
        if (!_seenRuleConnIds.contains(id) &&
            !_recentClosedRuleConnIds.contains(id) &&
            !_unattributedConnIds.contains(id) &&
            !_recentClosedUnattrConnIds.contains(id)) {
          _unattributedConnIds.add(id);
          changed = true;
        }
        continue;
      }
      if (_rules[idx].isShadowedDuplicate) {
        // Locked Go core (`rule_index.go`) maps duplicate `(type, payload, target)`
        // to the first index; never misattribute hits onto shadowed duplicates.
        if (!_unattributedConnIds.contains(id) &&
            !_recentClosedUnattrConnIds.contains(id)) {
          _unattributedConnIds.add(id);
          changed = true;
        }
        continue;
      }
      if (_seenRuleConnIds.contains(id) ||
          _recentClosedRuleConnIds.contains(id)) {
        continue;
      }
      _seenRuleConnIds.add(id);
      _ruleHitCountsByIndex[idx] = (_ruleHitCountsByIndex[idx] ?? 0) + 1;
      changed = true;
    }

    // Prune closed connection IDs into a bounded LRU so long sessions never
    // permanently cap or freeze rule hit tracking at 50k connections.
    final closedSeen = _seenRuleConnIds
        .where((id) => !activeIds.contains(id))
        .toList(growable: false);
    for (final id in closedSeen) {
      _seenRuleConnIds.remove(id);
      _recentClosedRuleConnIds.add(id);
    }
    while (_recentClosedRuleConnIds.length > _maxRecentClosedRuleConnIds) {
      _recentClosedRuleConnIds.remove(_recentClosedRuleConnIds.first);
    }

    final closedUnattr = _unattributedConnIds
        .where((id) => !activeIds.contains(id))
        .toList(growable: false);
    for (final id in closedUnattr) {
      _unattributedConnIds.remove(id);
      _recentClosedUnattrConnIds.add(id);
    }
    while (_recentClosedUnattrConnIds.length > _maxRecentClosedRuleConnIds) {
      _recentClosedUnattrConnIds.remove(_recentClosedUnattrConnIds.first);
    }

    if (changed) {
      _ruleRev++;
      _stateRevision++;
    }
    return changed;
  }

  /// Unified, read-only per-revision rule hit statistics (P06-1).
  BackendRuleStatsState get ruleStatsState {
    final canReportCounts = backend.isRunning && _ruleStatsSampled;
    final cached = _cachedRuleStatsState;
    if (cached != null &&
        _cachedRulesRev == _ruleRev &&
        _cachedRulesRunning == canReportCounts) {
      return cached;
    }
    final items = List<BackendRuleSummary>.generate(_rules.length, (i) {
      final r = _rules[i];
      final hitCount = (!canReportCounts || r.isShadowedDuplicate)
          ? null
          : (_ruleHitCountsByIndex[i] ?? 0);
      return BackendRuleSummary(
        ruleId: r.ruleId,
        index: r.index,
        type: r.type,
        payload: r.payload,
        proxy: r.proxy,
        configRevision: r.configRevision,
        hitCount: hitCount,
        occurrenceOrdinal: r.occurrenceOrdinal,
        isShadowedDuplicate: r.isShadowedDuplicate,
        statsPeriodStart: _ruleStatsPeriodStart?.toUtc(),
        statsPeriodEnd: _ruleStatsPeriodEnd?.toUtc(),
      );
    }, growable: false);
    final next = BackendRuleStatsState(
      configRevision: _ruleStatsRevision,
      statsAvailable: canReportCounts,
      statsPeriodStart: _ruleStatsPeriodStart?.toUtc(),
      statsPeriodEnd: _ruleStatsPeriodEnd?.toUtc(),
      uniqueConnectionCount: _seenRuleConnIds.length + _recentClosedRuleConnIds.length,
      unattributedConnectionCount:
          _unattributedConnIds.length + _recentClosedUnattrConnIds.length,
      truncated: _ruleStatsTruncated,
      items: items,
    );
    _cachedRuleStatsState = next;
    _cachedRulesRev = _ruleRev;
    _cachedRulesRunning = canReportCounts;
    return next;
  }

  List<CoreConnectionItem> get connections => telemetry.rawConnections;

  CoreTraffic get currentTraffic => telemetry.currentTraffic;

  CoreTraffic get totalTraffic => telemetry.totalTraffic;

  CoreMemoryStats get memory => telemetry.memory;

  List<CoreLogEntry> get logs => logStore.entries;

  final Map<String, ProxyDelayResult> _delayResults = {};
  Map<String, ProxyDelayResult> get delayResults =>
      Map.unmodifiable(_delayResults);

  /// Backwards-compatible numeric delay map (`>0` ms, `-1` timeout, `-2` failed,
  /// `-3` cancelled, `-4` slotBusy, `-5` cycle).
  Map<String, int> get nodeDelays => {
    for (final entry in _delayResults.entries)
      if (entry.value.state != ProxyDelayState.untested &&
          entry.value.state != ProxyDelayState.testing)
        entry.key: entry.value.numericValue,
  };

  BatchDelayProgress _batchProgress = BatchDelayProgress.idle;
  BatchDelayProgress get batchProgress => _batchProgress;
  int _delayBatchGeneration = 0;

  NodeManagementPrefs _nodePrefs;
  NodeManagementPrefs get nodePrefs => _nodePrefs;

  IpLookupInfo? _lastVerifiedInfo;
  IpLookupInfo? get lastVerifiedInfo => _lastVerifiedInfo;

  String _lastError = '';
  String get lastError => _lastError;

  String _activeProbeTarget = '';
  String get activeProbeTarget => _activeProbeTarget;

  bool _maskIp;
  bool get maskIp => _maskIp;

  int _probeGeneration = 0;

  /// True when the current platform lacks native Mihomo core AND network
  /// permissions (e.g. Android prototype before AAR/VpnService Task).
  bool get isPlatformUnimplemented =>
      !backend.isSupported && !backend.networkPermissionCapability.available;

  /// Loads persisted per-device node preferences (favorites, sort, filters,
  /// independent auto-select/failover toggles, speed-test & switch policy).
  Future<void> loadNodePreferences() async {
    final loaded = await _nodePrefsStore.load();
    if (_disposed) return;
    _nodePrefs = loaded;
    _safeNotify();
  }

  void updateNodePreferences(
    NodeManagementPrefs Function(NodeManagementPrefs cur) updater, {
    bool persist = true,
  }) {
    final next = updater(_nodePrefs);
    if (next == _nodePrefs) return;
    _nodePrefs = next;
    if (persist) {
      unawaited(_nodePrefsStore.save(next));
    }
    _safeNotify();
  }

  void toggleFavoriteNode(String nodeName) {
    final trimmed = nodeName.trim();
    if (trimmed.isEmpty) return;
    updateNodePreferences((cur) {
      final nextFavs = Set<String>.from(cur.favorites);
      if (!nextFavs.add(trimmed)) {
        nextFavs.remove(trimmed);
      }
      return cur.copyWith(favorites: nextFavs);
    });
  }

  bool isFavoriteNode(String nodeName) => _nodePrefs.favorites.contains(nodeName);

  void setAutoSelectBest(bool enabled) {
    updateNodePreferences((cur) => cur.copyWith(autoSelectBest: enabled));
    _appendLocalLog(
      'info',
      enabled
          ? '已开启自动选优（仅作用于手动选择组 Selector，尊重配置内自动组）'
          : '已关闭自动选优（恢复纯手动选择节点）',
    );
  }

  void setAutoFailover(bool enabled) {
    updateNodePreferences((cur) => cur.copyWith(autoFailover: enabled));
    _appendLocalLog(
      'info',
      enabled
          ? '已开启故障切换（当前节点测速失败/超时时自动切至可用节点）'
          : '已关闭故障切换',
    );
  }

  void setConnectionSwitchPolicy(ConnectionSwitchPolicy policy) {
    updateNodePreferences(
      (cur) => cur.copyWith(connectionSwitchPolicy: policy),
    );
    _appendLocalLog('info', '节点切换连接处理策略：${policy.label}');
  }

  /// Resolves the actual nested selection chain for [name] with cycle guard.
  ProxyChainResolution resolveChain(String name) => _proxies.resolveChain(name);

  /// Human-readable exit IP respecting the privacy redaction toggle and
  /// distinguishing unimplemented platform features from network failures.
  String get formattedExitIp {
    if (_phase == RealConnectionPhase.notImplemented) return '尚未实现';
    final info = _lastVerifiedInfo;
    if (_phase == RealConnectionPhase.offline) return '—.—.—.—';
    if (info == null) {
      if (_phase == RealConnectionPhase.probing ||
          _phase == RealConnectionPhase.switching) {
        return '检测中…';
      }
      return '未获取';
    }
    return _maskIp ? info.maskedIp : info.ip;
  }

  String get verifiedSourceLabel {
    final info = _lastVerifiedInfo;
    if (info == null) return '';
    final uri = Uri.tryParse(info.sourceUrl);
    return uri?.host ?? info.sourceUrl;
  }

  String get activeConfigPath =>
      backend.activeConfigPath ?? isolatedConfig.configYamlPath ?? '';

  /// Explains what the flag globe currently represents.
  String get globeSemanticDescription {
    if (isPlatformUnimplemented) {
      return 'Android 原生内核、网络权限与 VpnService 尚未实现（非网络故障）';
    }
    if (_lifecycle != CoreLifecycleStatus.running) {
      return '内核未启动 · 旗帜球显示当前正常网络直连出口';
    }
    return switch (_mode) {
      MihomoMode.direct => '直连模式 · 旗帜球显示真实直连出口',
      MihomoMode.global => '全局模式 · 旗帜球显示 GLOBAL 实际验证出口',
      MihomoMode.rule => _selectedGroupName.isNotEmpty
          ? '规则模式 · 旗帜球代表代理组「$_selectedGroupName」实际验证出口'
          : '规则模式 · 旗帜球代表当前出站路径实际验证出口',
    };
  }

  void setMaskIp(bool value) {
    if (_maskIp == value) return;
    _maskIp = value;
    final info = _lastVerifiedInfo;
    final currentVerified = stateMachine.verifiedExit;
    if (info != null && currentVerified != null) {
      // Update display IP in-place without triggering a spin.
      stateMachine.dispatch(
        ExitVerifiedEvent(
          snapshot: VerifiedExitSnapshot(
            regionCode: currentVerified.regionCode,
            displayIp: _maskIp ? info.maskedIp : info.ip,
            city: currentVerified.city,
            isp: currentVerified.isp,
            nodeName: currentVerified.nodeName,
            groupName: currentVerified.groupName,
            outboundMode: currentVerified.outboundMode,
            txId: currentVerified.txId,
            verifiedAt: currentVerified.verifiedAt,
            isSimulated: false,
          ),
          forceSpin: false,
          setCoreRunning: _lifecycle == CoreLifecycleStatus.running,
        ),
      );
    }
    _safeNotify();
  }

  /// First-launch probe: detects current normal direct network exit WITHOUT
  /// starting any proxy listener or touching system proxy / TUN.
  /// On platforms lacking native kernel + network permissions (Android
  /// prototype), explicitly reports `notImplemented` instead of a fake network error.
  Future<void> probeInitialNetworkExit({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (isPlatformUnimplemented) {
      _markNotImplemented();
      return;
    }
    await verifyExit(
      targetProxyName: _lifecycle == CoreLifecycleStatus.running
          ? _resolveProbeTarget()
          : 'DIRECT',
      isSwitch: false,
      forceSpin: true,
      timeout: timeout,
      viaDirectHttpWhenStopped: true,
    );
  }

  void _markNotImplemented() {
    _phase = RealConnectionPhase.notImplemented;
    _lastError =
        '${backend.vpnServiceCapability.statusText}；${backend.networkPermissionCapability.statusText}';
    stateMachine.dispatch(
      CoreStatusChangedEvent(GlobeCoreStatus.stopped, reason: _lastError),
    );
    _appendLocalLog('info', '平台能力状态：$_lastError');
    _safeNotify();
  }

  /// Starts the real locked `MeridianCore.exe` in an isolated directory & port,
  /// ALWAYS preferring the active subscription's real YAML path over the empty
  /// baseline, restoring saved mode & node selections, syncing real
  /// groups/nodes/providers/rules, and verifying the real outbound exit.
  Future<bool> startCore({
    String? configYamlPath,
    MihomoMode? initialMode,
  }) =>
      _runLifecycle(
        () => _startCoreUnserialized(
          configYamlPath: configYamlPath,
          initialMode: initialMode,
        ),
      );

  Future<bool> _startCoreUnserialized({
    String? configYamlPath,
    MihomoMode? initialMode,
  }) async {
    if (isPlatformUnimplemented) {
      _markNotImplemented();
      return false;
    }
    final targetMode = initialMode ?? _mode;
    final resolvedConfigPath = (configYamlPath != null && configYamlPath.trim().isNotEmpty)
        ? configYamlPath.trim()
        : (_defaultConfigYamlPath ?? isolatedConfig.configYamlPath);
    final savedMap = _savedSelectionMapFor(_activeProfileId);

    _lastError = '';
    _configRevision++;
    _providerLeafNodeIds.clear();
    _lastCoreEpoch = 0;
    _lastRouteVersion = 0;
    _lifecycle = CoreLifecycleStatus.starting;
    _phase = RealConnectionPhase.starting;
    _setOperation(
      BackendOperationKind.startCore,
      BackendOperationStatus.inProgress,
      userMessage: resolvedConfigPath != null
          ? '正在启动内核并加载订阅节点…'
          : '正在启动内核（当前无活动订阅）…',
    );
    stateMachine.dispatch(
      const CoreStatusChangedEvent(
        GlobeCoreStatus.starting,
        reason: '正在启动已锁定 Mihomo 内核…',
      ),
    );
    _safeNotify();

    try {
      final cfg = IsolatedCoreConfig(
        homeDir: isolatedConfig.homeDir,
        mixedPort: isolatedConfig.mixedPort,
        controllerAddress: isolatedConfig.controllerAddress,
        configYamlPath: resolvedConfigPath,
        coreExecutablePath: isolatedConfig.coreExecutablePath,
      );
      await backend.start(
        config: cfg,
        initialMode: targetMode,
        selectedMap: savedMap,
      );
      _mode = targetMode;
      _lifecycle = CoreLifecycleStatus.running;
      if (_activeProfileId.isNotEmpty &&
          resolvedConfigPath != null &&
          resolvedConfigPath == _defaultConfigYamlPath) {
        _appliedProfileId = _activeProfileId;
        _appliedYamlPath = resolvedConfigPath;
        _appliedConfigSha256 = await _computeNormalizedYamlSha256(
          resolvedConfigPath,
        );
        _appliedSourceKey = _activeSourceKey;
        _appliedNodeIdByName = _activeNodeIdByName;
        _appliedRevision++;
        _recordProfileApplyResult(
          profileId: _activeProfileId,
          status: ProfileApplyStatus.applied,
        );
      } else {
        _appliedProfileId = null;
        final effectivePath = (resolvedConfigPath != null && resolvedConfigPath.isNotEmpty)
            ? resolvedConfigPath
            : (backend.activeConfigPath ?? '');
        _appliedYamlPath = effectivePath;
        _appliedConfigSha256 = effectivePath.isNotEmpty
            ? await _computeNormalizedYamlSha256(effectivePath)
            : '';
        // When running a standalone local/runtime config without a ProfileManager
        // subscription, derive a strict file-isolated source key so verified
        // leaf exits (e.g. Oregon -> US) still bind safely to this exact file
        // without ever cross-contaminating other configs or subscriptions.
        if (_activeProfileId.isEmpty && effectivePath.isNotEmpty) {
          final sk = sha256Hex('meridian:src:runtime_file:v1:$effectivePath');
          _appliedSourceKey = sk;
          _activeSourceKey = sk;
          final indexed = await _indexStandaloneRuntimeYaml(sk, effectivePath);
          _activeNodeIdByName = indexed;
          _appliedNodeIdByName = indexed;
        } else {
          _appliedSourceKey = '';
          _appliedNodeIdByName = const {};
        }
      }
      _resetRuleHitStats(
        newRevision: _appliedRevision > _ruleStatsRevision
            ? _appliedRevision
            : _ruleStatsRevision + 1,
      );
      stateMachine.dispatch(
        CoreStatusChangedEvent(
          GlobeCoreStatus.running,
          reason: '已运行（127.0.0.1:${backend.activeMixedPort}）',
        ),
      );
      stateMachine.dispatch(OutboundModeChangedEvent(_toGlobeMode(_mode)));
      await refreshCoreSnapshot();
      unawaited(_persistSession(wasCoreRunning: true));
      _startPolling();
      await verifyExit(
        targetProxyName: _resolveProbeTarget(),
        isSwitch: false,
        forceSpin: true,
      );
      _setOperation(
        BackendOperationKind.startCore,
        BackendOperationStatus.succeeded,
        userMessage: backendState.hasLoadedRealNodes
            ? '内核已启动，已加载 ${_proxies.visibleGroups.length} 个代理组'
            : '内核已启动（当前配置暂无外部代理节点）',
      );
      return true;
    } catch (e) {
      _lifecycle = CoreLifecycleStatus.error;
      _phase = RealConnectionPhase.failed;
      _lastError = e.toString();
      _appliedProfileId = null;
      _appliedYamlPath = '';
      _appliedSourceKey = '';
      _appliedNodeIdByName = const {};
      _recordProfileApplyResult(
        profileId: _activeProfileId,
        status: ProfileApplyStatus.failed,
        error: _toUserFriendlyError(_lastError),
        errorCode: 'start_core_failed',
      );
      stateMachine.dispatch(
        CoreStatusChangedEvent(GlobeCoreStatus.error, reason: _lastError),
      );
      _appendLocalLog('error', '启动内核失败：$_lastError');
      _setOperation(
        BackendOperationKind.startCore,
        BackendOperationStatus.failed,
        userMessage: _toUserFriendlyError(_lastError),
        errorCode: 'start_core_failed',
        technicalDetail: LogRedactor.sanitizeError(e),
      );
      return false;
    }
  }

  /// Cleanly stops the owned core process and verifies the normal network exit.
  Future<void> stopCore({bool reprobeDirectAfterStop = true}) =>
      _runLifecycle(
        () => _stopCoreUnserialized(
          reprobeDirectAfterStop: reprobeDirectAfterStop,
        ),
      );

  Future<void> _stopCoreUnserialized({
    bool reprobeDirectAfterStop = true,
  }) async {
    cancelDelayTests();
    _stopPolling();
    _probeGeneration++; // Invalidate any in-flight core probes.
    _configRevision++;
    _providerLeafNodeIds.clear();
    _lastCoreEpoch = 0;
    _lastRouteVersion = 0;
    _appliedProfileId = null;
    _appliedYamlPath = '';
    _appliedConfigSha256 = '';
    _appliedSourceKey = '';
    _appliedNodeIdByName = const {};
    _profileApplyStatus = ProfileApplyStatus.idle;
    _lifecycle = CoreLifecycleStatus.stopping;
    _safeNotify();

    // Release OS network takeover cleanly BEFORE stopping the core process.
    if (Platform.isWindows) {
      if (systemProxy.appliedByUs) {
        try {
          await systemProxy.restoreOnExit().timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
      if (tunManager.isEnabled && backend.isRunning) {
        try {
          await tunManager
              .disable(applyToCore: _applyTunPatch)
              .timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
    } else if (androidBackend != null && androidBackend!.isVpnRunning) {
      try {
        await androidBackend!.stopVpn();
      } catch (_) {}
    }

    await backend.stop();

    _lifecycle = CoreLifecycleStatus.stopped;
    _phase = RealConnectionPhase.stopped;
    _proxies = CoreProxiesSnapshot.empty;
    _providers = const [];
    _providerErrors.clear();
    _providerErrorsById.clear();
    _updatingProviders.clear();
    _updatingProviderIds.clear();
    _providerHealthResults.clear();
    _providerHealthTaskGen.updateAll((_, v) => v + 1);
    _providerRefreshSeq++;
    _providerLoadStage = ProviderLoadStage.idle;
    _lastProviderRefreshSucceeded = null;
    _providerRefreshError = '';
    _lastProvidersLoadedAt = null;
    _delayResults.clear();
    _proxyRev++;
    _providerRev++;
    _resetRuleHitStats(clearRules: true);
    telemetry.onCoreDisconnected();
    _selectedGroupName = '';
    _selectedNodeName = '';
    _lastError = '';

    stateMachine.dispatch(
      const CoreStatusChangedEvent(
        GlobeCoreStatus.stopped,
        reason: '内核已停止',
      ),
    );
    _pushTraySnapshot();
    _safeNotify();

    if (reprobeDirectAfterStop && !_disposed && !isPlatformUnimplemented) {
      await verifyExit(
        targetProxyName: 'DIRECT',
        isSwitch: false,
        forceSpin: true,
        viaDirectHttpWhenStopped: true,
      );
    }
  }

  Future<Map<String, String>> _indexStandaloneRuntimeYaml(
    String sourceKey,
    String yamlPath,
  ) async {
    try {
      final f = File(yamlPath);
      if (!f.existsSync()) return const {};
      final yamlText = await f.readAsString();
      final map = <String, String>{};
      for (final p in LosslessYamlConfigEditor.readProxies(yamlText)) {
        final name = (p['name'] as String?)?.trim() ?? '';
        if (name.isEmpty) continue;
        final id = NodeExitIdentity.computeNodeId(
          sourceKey: sourceKey,
          proxy: p,
        );
        if (id != null && id.isNotEmpty) {
          map[name] = id;
        }
      }
      return Map<String, String>.unmodifiable(map);
    } catch (_) {
      return const {};
    }
  }

  /// Loads and validates a real local YAML config into the running core.
  Future<bool> loadConfigFile(
    String yamlPath, {
    String? appliedProfileId,
    String? sourceKey,
    Map<String, String>? nodeIdByName,
    bool refreshOsStatus = true,
  }) =>
      _runLifecycle(
        () => _loadConfigFileUnserialized(
          yamlPath,
          appliedProfileId: appliedProfileId,
          sourceKey: sourceKey,
          nodeIdByName: nodeIdByName,
          refreshOsStatus: refreshOsStatus,
        ),
      );

  Future<bool> _loadConfigFileUnserialized(
    String yamlPath, {
    String? appliedProfileId,
    String? sourceKey,
    Map<String, String>? nodeIdByName,
    bool refreshOsStatus = true,
  }) async {
    if (!backend.isRunning) {
      return _startCoreUnserialized(configYamlPath: yamlPath);
    }
    cancelDelayTests();
    _configRevision++;
    _providerLeafNodeIds.clear();
    _lastError = '';
    try {
      final candidateSha = await _computeNormalizedYamlSha256(yamlPath);
      tunManager.setReloading(true);
      await backend.applyConfig(
        configYamlPath: yamlPath,
        selectedMap: _effectiveSelectionMapFor(
          appliedProfileId ?? _activeProfileId,
        ),
      );
      if (appliedProfileId != null) {
        _appliedProfileId = appliedProfileId;
      }
      if (sourceKey != null) {
        _appliedSourceKey = sourceKey;
        _activeSourceKey = sourceKey;
      }
      if (nodeIdByName != null) {
        final frozen = Map<String, String>.unmodifiable(nodeIdByName);
        _appliedNodeIdByName = frozen;
        _activeNodeIdByName = frozen;
      }
      if (candidateSha.isNotEmpty) {
        _appliedConfigSha256 = candidateSha;
      }
      _appliedYamlPath = yamlPath;
      _appliedRevision++;
      _delayResults.clear();
      _proxyRev++;
      _resetRuleHitStats(newRevision: _appliedRevision);
      _providerErrors.clear();
      _providerErrorsById.clear();
      _providerHealthResults.clear();
      _providerHealthTaskGen.updateAll((_, v) => v + 1);
      _providerRev++;
      await refreshCoreSnapshot();
      tunManager.setReloading(false);
      if (refreshOsStatus && Platform.isWindows) {
        final port =
            backend.isRunning ? backend.activeMixedPort : isolatedConfig.mixedPort;
        await systemProxy.refreshStatus(
          targetPort: port,
          ownCorePid: backend.corePid,
          checkRecoveryJournal: false,
        );
        await tunManager.refreshEnvironment(checkJournal: false);
        _pushTraySnapshot();
      }
      await verifyExit(
        targetProxyName: _resolveProbeTarget(),
        isSwitch: true,
        forceSpin: true,
      );
      return true;
    } catch (e) {
      tunManager.setReloading(false);
      _lastError = e.toString();
      _appendLocalLog('error', '加载配置失败：$_lastError');
      _safeNotify();
      return false;
    } finally {
      tunManager.setReloading(false);
    }
  }

  /// Saves user-provided inline YAML text to the isolated runtime directory
  /// (never reads or overwrites Clash Party configs) and loads it.
  Future<bool> loadInlineTestYaml(String yamlContent) async {
    final trimmed = yamlContent.trim();
    if (trimmed.isEmpty) {
      _lastError = 'YAML 内容不能为空';
      _safeNotify();
      return false;
    }
    try {
      final dir = Directory(isolatedConfig.homeDir);
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      final file = File(
        '${dir.path}${Platform.pathSeparator}user-test-config.yaml',
      );
      await file.writeAsString(trimmed, flush: true);
      return await loadConfigFile(file.path);
    } catch (e) {
      _lastError = '保存测试配置失败：$e';
      _appendLocalLog('error', _lastError);
      _safeNotify();
      return false;
    }
  }

  /// Switches real Mihomo outbound mode (`rule` / `global` / `direct`) and
  /// re-verifies the actual outbound exit path. Persists session ONLY after
  /// IPC succeeds; rolls back local state cleanly on failure.
  Future<bool> setOutboundMode(MihomoMode nextMode) async {
    final prevMode = _mode;
    final prevGroup = _selectedGroupName;
    final prevNode = _selectedNodeName;
    final prevLastRuleGroup = _lastRuleGroupName;
    final seq = ++_modeSeq;

    if (!backend.isRunning) {
      if (_mode == MihomoMode.rule &&
          _selectedGroupName.isNotEmpty &&
          _selectedGroupName != 'GLOBAL') {
        _lastRuleGroupName = _selectedGroupName;
      }
      _mode = nextMode;
      _syncSelectionForCurrentMode();
      stateMachine.dispatch(OutboundModeChangedEvent(_toGlobeMode(nextMode)));
      unawaited(_persistSession());
      _safeNotify();
      return true;
    }

    if (_mode == MihomoMode.rule &&
        _selectedGroupName.isNotEmpty &&
        _selectedGroupName != 'GLOBAL') {
      _lastRuleGroupName = _selectedGroupName;
    }
    _mode = nextMode;
    _syncSelectionForCurrentMode();
    stateMachine.dispatch(OutboundModeChangedEvent(_toGlobeMode(nextMode)));
    _safeNotify();

    _setOperation(
      BackendOperationKind.switchMode,
      BackendOperationStatus.inProgress,
      userMessage: '正在切换代理模式为${nextMode.label}…',
    );
    try {
      await backend.setMode(nextMode);
      if (seq != _modeSeq || _disposed) return false;
      unawaited(_persistSession());
      await verifyExit(
        targetProxyName: _resolveProbeTarget(),
        isSwitch: true,
        forceSpin: true,
      );
      if (seq != _modeSeq || _disposed) return false;
      _setOperation(
        BackendOperationKind.switchMode,
        BackendOperationStatus.succeeded,
        userMessage: '已切换为${nextMode.label}模式',
      );
      _pushTraySnapshot();
      return true;
    } catch (e) {
      if (seq == _modeSeq && !_disposed) {
        _mode = prevMode;
        _selectedGroupName = prevGroup;
        _selectedNodeName = prevNode;
        _lastRuleGroupName = prevLastRuleGroup;
        stateMachine.dispatch(OutboundModeChangedEvent(_toGlobeMode(prevMode)));
        _lastError = e.toString();
        _appendLocalLog('error', '切换模式失败（已回滚）：$_lastError');
        _setOperation(
          BackendOperationKind.switchMode,
          BackendOperationStatus.failed,
          userMessage: _toUserFriendlyError(_lastError),
          errorCode: 'switch_mode_failed',
          technicalDetail: LogRedactor.sanitizeError(e),
        );
        _pushTraySnapshot();
      }
      return false;
    }
  }

  /// Switches active node inside a real Mihomo `Selector` group, applies
  /// [NodeManagementPrefs.connectionSwitchPolicy] (default `closeAll` matching
  /// Clash Party / FlClash), and re-verifies the actual outbound exit IP &
  /// country before triggering Task 05's 360° globe spin.
  ///
  /// Refuses to mutate config-defined automatic groups (`url-test`, `fallback`,
  /// `load-balance`).
  Future<bool> selectNode({
    required String groupName,
    required String proxyName,
  }) async {
    if (!backend.isRunning) {
      _lastError = isPlatformUnimplemented
          ? 'Android 原生内核尚未实现，无法切换真实节点'
          : '内核尚未启动，无法切换真实节点';
      _safeNotify();
      return false;
    }

    final grp = _proxies[groupName];
    if (grp != null && !grp.isSelectable) {
      _lastError = '代理组「$groupName」为 ${grp.typeLabel}（${grp.type}），遵循订阅配置自动策略，不支持手动改写';
      _appendLocalLog('warning', _lastError);
      _safeNotify();
      return false;
    }

    _lastError = '';
    final prevGroup = _selectedGroupName;
    final prevNode = _selectedNodeName;
    final prevLastRuleGroup = _lastRuleGroupName;
    final prevPhase = _phase;
    if (groupName != 'GLOBAL') {
      _lastRuleGroupName = groupName;
    }
    final affectsActiveHome = switch (_mode) {
      MihomoMode.global => groupName == 'GLOBAL',
      MihomoMode.rule => groupName != 'GLOBAL',
      MihomoMode.direct => false,
    };
    if (affectsActiveHome) {
      _selectedGroupName = groupName;
      _selectedNodeName = proxyName;
      _phase = RealConnectionPhase.switching;
    }

    final txId = affectsActiveHome ? stateMachine.issueTxId() : 0;
    final gen = affectsActiveHome ? ++_probeGeneration : _probeGeneration;
    if (affectsActiveHome) {
      _activeProbeTarget = groupName;
      // Immediately show switching/probing while keeping the last verified flag!
      stateMachine.dispatch(
        ExitProbeStartedEvent(
          txId: txId,
          groupName: groupName,
          nodeName: proxyName,
          outboundMode: _toGlobeMode(_mode),
          reason: '正在切换并验证出口…',
        ),
      );
    }
    _safeNotify();

    try {
      final changed = await backend.selectProxy(
        groupName: groupName,
        proxyName: proxyName,
      );
      if (affectsActiveHome && (_disposed || gen != _probeGeneration)) {
        if (!_disposed) {
          stateMachine.dispatch(
            ExitProbeCancelledEvent(txId: txId, reason: '已被新切换覆盖'),
          );
        }
        return false;
      }

      if (changed) {
        if (affectsActiveHome) {
          telemetry.onNodeSwitched();
          await _applyConnectionSwitchPolicy();
        }
      }
      _recordSelectionInSession(groupName, proxyName);
      if (_disposed || (affectsActiveHome && gen != _probeGeneration)) {
        if (affectsActiveHome && !_disposed) {
          stateMachine.dispatch(
            ExitProbeCancelledEvent(txId: txId, reason: '已被新切换覆盖'),
          );
        }
        return false;
      }

      await refreshProxies();
      if (!affectsActiveHome) {
        // Group updated in core & saved separately; keep current mode's Home state truthful.
        return true;
      }
      if (_disposed || gen != _probeGeneration) {
        if (!_disposed) {
          stateMachine.dispatch(
            ExitProbeCancelledEvent(txId: txId, reason: '已被新切换覆盖'),
          );
        }
        return false;
      }

      await _runProbeForTx(
        txId: txId,
        gen: gen,
        targetProxyName: _resolveProbeTarget(preferredGroup: groupName),
        nodeName: proxyName,
        groupName: groupName,
        expectedRequestedNodeName: proxyName,
        forceSpin: true,
        viaDirectHttpWhenStopped: false,
      );
      return _phase == RealConnectionPhase.verified;
    } catch (e) {
      if (affectsActiveHome && gen == _probeGeneration && !_disposed) {
        _selectedGroupName = prevGroup;
        _selectedNodeName = prevNode;
        _lastRuleGroupName = prevLastRuleGroup;
        _lastError = e.toString();
        _phase = prevPhase == RealConnectionPhase.verified
            ? RealConnectionPhase.verified
            : RealConnectionPhase.failed;
        stateMachine.dispatch(
          ExitProbeFailedEvent(txId: txId, reason: '切换节点失败：$e'),
        );
        _safeNotify();
      } else if (!_disposed) {
        _lastRuleGroupName = prevLastRuleGroup;
        _lastError = e.toString();
        _safeNotify();
      }
      return false;
    }
  }

  Future<void> _applyConnectionSwitchPolicy() async {
    try {
      switch (_nodePrefs.connectionSwitchPolicy) {
        case ConnectionSwitchPolicy.closeAll:
          await backend.closeAllConnections();
          _appendLocalLog('info', '已按策略断开旧的活跃连接');
        case ConnectionSwitchPolicy.reset:
          await backend.resetConnections();
          _appendLocalLog('info', '已按策略重置 DNS/连接解析器');
        case ConnectionSwitchPolicy.keep:
          break;
      }
    } catch (e) {
      _appendLocalLog('warning', '处理旧连接失败：$e');
    }
  }

  /// Selects which proxy group the home flag globe tracks in Rule mode and
  /// verifies its actual exit path. No-op in `GLOBAL` or `DIRECT` mode so it
  /// never corrupts the active mode's selection state.
  Future<void> focusGroup(String groupName) async {
    if (_mode != MihomoMode.rule || groupName == 'GLOBAL') return;
    _lastRuleGroupName = groupName;
    _selectedGroupName = groupName;
    final grp = _proxies[groupName];
    if (grp != null && grp.now.isNotEmpty) {
      _selectedNodeName = grp.now;
    }
    _safeNotify();
    if (backend.isRunning) {
      await verifyExit(
        targetProxyName: _resolveProbeTarget(preferredGroup: groupName),
        isSwitch: true,
        forceSpin: true,
      );
    }
  }

  /// Triggers a real outbound IP verification through the actual active path.
  Future<IpProbeOutcome> verifyExit({
    String? targetProxyName,
    bool isSwitch = false,
    bool forceSpin = true,
    Duration timeout = const Duration(seconds: 6),
    bool viaDirectHttpWhenStopped = true,
  }) async {
    if (isPlatformUnimplemented) {
      _markNotImplemented();
      return const IpProbeOutcome(
        kind: IpProbeOutcomeKind.failed,
        errorDetail: 'Android 原生内核与网络权限尚未实现',
      );
    }

    final target = targetProxyName ?? _resolveProbeTarget();
    final txId = stateMachine.issueTxId();
    final gen = ++_probeGeneration;
    _activeProbeTarget = target;
    _lastError = '';
    _phase =
        isSwitch ? RealConnectionPhase.switching : RealConnectionPhase.probing;

    final groupLabel = _lifecycle == CoreLifecycleStatus.running
        ? (_selectedGroupName.isNotEmpty ? _selectedGroupName : target)
        : '直连网络';
    final nodeLabel = _lifecycle == CoreLifecycleStatus.running
        ? (_selectedNodeName.isNotEmpty ? _selectedNodeName : target)
        : 'DIRECT（内核未启动）';

    stateMachine.dispatch(
      ExitProbeStartedEvent(
        txId: txId,
        groupName: groupLabel,
        nodeName: nodeLabel,
        outboundMode: _toGlobeMode(_mode),
        reason: isSwitch ? '正在切换并验证出口…' : '正在检测真实公网出口…',
      ),
    );
    _safeNotify();

    return _runProbeForTx(
      txId: txId,
      gen: gen,
      targetProxyName: target,
      nodeName: nodeLabel,
      groupName: groupLabel,
      forceSpin: forceSpin,
      timeout: timeout,
      viaDirectHttpWhenStopped: viaDirectHttpWhenStopped,
    );
  }

  Future<IpProbeOutcome> _runProbeForTx({
    required int txId,
    required int gen,
    required String targetProxyName,
    required String nodeName,
    required String groupName,
    String? expectedRequestedNodeName,
    required bool forceSpin,
    Duration timeout = const Duration(seconds: 6),
    required bool viaDirectHttpWhenStopped,
  }) async {
    final probeProfileId = _activeProfileId;
    final probeConfigRevision = _configRevision;
    final probeMode = _mode;
    final probeSourceKey = _activeSourceKey;
    final probeNodeIdByName = _activeNodeIdByName;

    IpProbeOutcome outcome;
    try {
      if (backend.isRunning) {
        outcome = await backend.probeOutboundIp(
          proxyName: targetProxyName,
          timeout: timeout,
        );
      } else if (viaDirectHttpWhenStopped) {
        outcome = await probeDirectHttpExit(
          timeout: timeout,
          isCancelled: () => _disposed || gen != _probeGeneration,
        );
      } else {
        outcome = const IpProbeOutcome(
          kind: IpProbeOutcomeKind.failed,
          errorDetail: '内核未启动',
        );
      }
    } catch (e) {
      outcome = IpProbeOutcome(
        kind: IpProbeOutcomeKind.failed,
        errorDetail: e.toString(),
      );
    }

    if (_disposed) return outcome;

    // Crucial Task 05/07/08 race guard: stale responses are dropped at the state machine!
    if (gen != _probeGeneration) {
      if (outcome.info != null) {
        stateMachine.dispatch(
          ExitVerifiedEvent(
            snapshot: _buildSnapshot(
              outcome.info!,
              txId: txId,
              groupName: groupName,
              nodeName: nodeName,
            ),
            forceSpin: false,
            setCoreRunning: backend.isRunning,
          ),
        );
      } else if (outcome.kind == IpProbeOutcomeKind.timeout) {
        stateMachine.dispatch(
          ExitProbeTimedOutEvent(txId: txId, reason: '过期超时回包'),
        );
      } else {
        stateMachine.dispatch(
          ExitProbeFailedEvent(txId: txId, reason: '过期失败回包'),
        );
      }
      return outcome;
    }

    switch (outcome.kind) {
      case IpProbeOutcomeKind.verified:
        final info = outcome.info!;
        _lastVerifiedInfo = info;
        _phase = RealConnectionPhase.verified;
        _lastError = '';
        stateMachine.dispatch(
          ExitVerifiedEvent(
            snapshot: _buildSnapshot(
              info,
              txId: txId,
              groupName: groupName,
              nodeName: nodeName,
            ),
            forceSpin: forceSpin,
            setCoreRunning: backend.isRunning,
          ),
        );
        _appendLocalLog(
          'info',
          '出口验证成功：$targetProxyName → ${info.countryCode} '
          '(${info.maskedIp}) [${info.delayMs}ms, '
          '${Uri.tryParse(info.sourceUrl)?.host ?? info.sourceUrl}]',
        );
        final recorded = await _recordVerifiedLeafExitIfProven(
          outcome: outcome,
          gen: gen,
          probeProfileId: probeProfileId,
          probeConfigRevision: probeConfigRevision,
          probeMode: probeMode,
          probeTarget: targetProxyName,
          probeSourceKey: probeSourceKey,
          probeNodeIdByName: probeNodeIdByName,
          expectedRequestedNodeName: expectedRequestedNodeName,
          viaDirectHttpWhenStopped: viaDirectHttpWhenStopped,
        );
        if (recorded) {
          _appendLocalLog(
            'info',
            '已记录节点出口地区：${info.countryCode}（链长度 ${info.chains.length}）',
          );
        }
      case IpProbeOutcomeKind.unknownRegion:
        final info = outcome.info;
        _lastVerifiedInfo = info;
        _phase = RealConnectionPhase.unknownExit;
        _lastError = '已获取公网 IP，但地区代码缺失或无法识别';
        stateMachine.dispatch(
          UnknownExitDetectedEvent(
            txId: txId,
            displayIp: info != null
                ? (_maskIp ? info.maskedIp : info.ip)
                : '未知',
            reason: _lastError,
          ),
        );
      case IpProbeOutcomeKind.timeout:
        _phase = RealConnectionPhase.timedOut;
        _lastError =
            outcome.errorDetail.isNotEmpty ? outcome.errorDetail : '出口检测超时';
        stateMachine.dispatch(
          ExitProbeTimedOutEvent(txId: txId, reason: _lastError),
        );
        _appendLocalLog('warning', '出口检测超时（$targetProxyName）：$_lastError');
      case IpProbeOutcomeKind.offline:
        _phase = RealConnectionPhase.offline;
        _lastError =
            outcome.errorDetail.isNotEmpty ? outcome.errorDetail : '当前无可用网络';
        stateMachine.dispatch(
          NetworkOfflineEvent(txId: txId, reason: _lastError),
        );
        _appendLocalLog('warning', '网络离线：$_lastError');
      case IpProbeOutcomeKind.failed:
        _phase = RealConnectionPhase.failed;
        _lastError =
            outcome.errorDetail.isNotEmpty ? outcome.errorDetail : '出口检测失败';
        stateMachine.dispatch(
          ExitProbeFailedEvent(txId: txId, reason: _lastError),
        );
        _appendLocalLog('warning', '出口验证失败（$targetProxyName）：$_lastError');
    }
    _safeNotify();
    return outcome;
  }

  void _logNodeExitSkip(String reason) {
    _appendLocalLog('debug', '跳过节点出口记录：$reason');
  }

  /// Strict node-level exit attribution gate.
  ///
  /// Persists a record ONLY when the probe proves the request actually exited
  /// through a concrete, non-built-in leaf proxy node of the current active
  /// subscription and configuration revision.
  Future<bool> _recordVerifiedLeafExitIfProven({
    required IpProbeOutcome outcome,
    required int gen,
    required String probeProfileId,
    required int probeConfigRevision,
    required MihomoMode probeMode,
    required String probeTarget,
    required String probeSourceKey,
    required Map<String, String> probeNodeIdByName,
    required String? expectedRequestedNodeName,
    required bool viaDirectHttpWhenStopped,
  }) async {
    if (_disposed || !backend.isRunning) {
      _logNodeExitSkip('core_stopped');
      return false;
    }
    if (probeMode == MihomoMode.direct || _mode == MihomoMode.direct) {
      _logNodeExitSkip('direct_mode');
      return false;
    }
    if (gen != _probeGeneration || probeConfigRevision != _configRevision) {
      _logNodeExitSkip('stale_revision');
      return false;
    }
    final matchesActiveProfile = probeProfileId.isNotEmpty &&
        (_appliedProfileId != null
            ? _appliedProfileId == probeProfileId
            : _activeProfileId == probeProfileId);
    final matchesStandaloneRuntimeConfig =
        probeProfileId.isEmpty &&
        _activeProfileId.isEmpty &&
        _appliedProfileId == null &&
        probeSourceKey.isNotEmpty &&
        probeSourceKey == _activeSourceKey &&
        _appliedSourceKey == _activeSourceKey;
    if (!matchesActiveProfile && !matchesStandaloneRuntimeConfig) {
      _logNodeExitSkip('profile_mismatch');
      return false;
    }
    if (outcome.kind != IpProbeOutcomeKind.verified) {
      _logNodeExitSkip('not_verified');
      return false;
    }
    final info = outcome.info;
    if (info == null) {
      _logNodeExitSkip('missing_info');
      return false;
    }

    // Enforce monotonic core epoch / route version when reported by the core.
    if (outcome.coreEpoch > 0) {
      if (_lastCoreEpoch > 0 && outcome.coreEpoch < _lastCoreEpoch) {
        _logNodeExitSkip('epoch_regression');
        return false;
      }
      if (outcome.coreEpoch == _lastCoreEpoch &&
          outcome.routeVersion > 0 &&
          _lastRouteVersion > 0 &&
          outcome.routeVersion < _lastRouteVersion) {
        _logNodeExitSkip('route_version_regression');
        return false;
      }
      if (outcome.coreEpoch > _lastCoreEpoch) {
        _lastCoreEpoch = outcome.coreEpoch;
        _lastRouteVersion = outcome.routeVersion;
      } else if (outcome.routeVersion > _lastRouteVersion) {
        _lastRouteVersion = outcome.routeVersion;
      }
    }

    final cc = NodeExitIdentity.normalizeCountryCode(info.countryCode);
    if (!isPublicIpAddress(info.ip) || cc.isEmpty) {
      _logNodeExitSkip('invalid_ip_or_country');
      return false;
    }

    // Reject empty chains, direct/built-in exits, groups, load-balance, relay,
    // unknown lines, and any mismatch against requested target/node.
    final chains = info.chains;
    if (chains.isEmpty) {
      _logNodeExitSkip('empty_chain');
      return false;
    }

    final leafName = chains.first.trim();
    if (leafName.isEmpty || NodeExitIdentity.isBuiltInName(leafName)) {
      _logNodeExitSkip('builtin_leaf');
      return false;
    }

    final leafItem = _proxies[leafName];
    if (leafItem == null ||
        leafItem.isGroup ||
        NodeExitIdentity.isNonLeafType(leafItem.type)) {
      _logNodeExitSkip('non_leaf');
      return false;
    }

    for (final hop in chains.skip(1)) {
      final cleanHop = hop.trim();
      if (cleanHop.isEmpty || NodeExitIdentity.isBuiltInName(cleanHop)) {
        _logNodeExitSkip('builtin_hop');
        return false;
      }
      final hopItem = _proxies[cleanHop];
      if (hopItem != null && NodeExitIdentity.isAmbiguousGroupType(hopItem.type)) {
        _logNodeExitSkip('ambiguous_hop');
        return false;
      }
    }

    final cleanTarget = probeTarget.trim();
    if (cleanTarget.isNotEmpty && cleanTarget != leafName) {
      if (!chains.contains(cleanTarget)) {
        _logNodeExitSkip('target_not_in_chain');
        return false;
      }
      final targetItem = _proxies[cleanTarget];
      if (targetItem != null && !targetItem.isGroup) {
        _logNodeExitSkip('target_mismatch');
        return false;
      }
    }

    final cleanRequested = expectedRequestedNodeName?.trim() ?? '';
    if (cleanRequested.isNotEmpty && cleanRequested != leafName) {
      if (!chains.contains(cleanRequested)) {
        _logNodeExitSkip('requested_not_in_chain');
        return false;
      }
      final requestedItem = _proxies[cleanRequested];
      if (requestedItem != null && !requestedItem.isGroup) {
        _logNodeExitSkip('requested_mismatch');
        return false;
      }
    }

    if (cleanTarget.isNotEmpty) {
      final targetItem = _proxies[cleanTarget];
      if (targetItem != null && targetItem.isSelectable) {
        final liveNow = targetItem.now.trim();
        if (liveNow.isNotEmpty && liveNow != leafName) {
          final liveNowItem = _proxies[liveNow];
          if (liveNowItem == null || !liveNowItem.isGroup) {
            _logNodeExitSkip('live_now_mismatch');
            return false;
          }
        }
      }
    }

    if (probeSourceKey.isEmpty) {
      _logNodeExitSkip('missing_source_key');
      return false;
    }

    String? nodeId;
    if (leafItem.providerName.isEmpty) {
      nodeId = probeNodeIdByName[leafName];
    } else {
      nodeId = _providerLeafNodeIds[leafName];
    }

    if (nodeId == null || nodeId.isEmpty) {
      try {
        final def = await backend.getProxyDefinition(leafName);
        if (_disposed ||
            !backend.isRunning ||
            gen != _probeGeneration ||
            probeConfigRevision != _configRevision ||
            _activeProfileId != probeProfileId) {
          _logNodeExitSkip('stale_after_def');
          return false;
        }
        if (def != null) {
          nodeId = NodeExitIdentity.computeNodeId(
            sourceKey: probeSourceKey,
            proxy: def,
            providerName: leafItem.providerName,
          );
          if (nodeId != null && nodeId.isNotEmpty) {
            if (leafItem.providerName.isNotEmpty) {
              _providerLeafNodeIds[leafName] = nodeId;
            } else {
              // Cache fallback nodeId so `_buildNodeSummary` resolves the
              // verified exit immediately for inline nodes missing from the
              // initial YAML index (e.g. compiled overrides).
              final updated = Map<String, String>.from(_activeNodeIdByName)
                ..[leafName] = nodeId;
              _activeNodeIdByName = Map<String, String>.unmodifiable(updated);
              if (_appliedProfileId == probeProfileId) {
                _appliedNodeIdByName = _activeNodeIdByName;
              }
            }
          }
        }
      } catch (_) {
        _logNodeExitSkip('def_lookup_error');
        return false;
      }
    }

    if (nodeId == null || nodeId.isEmpty) {
      _logNodeExitSkip('missing_node_id');
      return false;
    }

    final saved = await nodeExitStore.recordVerifiedExit(
      nodeId: nodeId,
      exitIp: info.ip,
      countryCode: cc,
      verifiedAt: _clock().toUtc(),
      sourceKey: probeSourceKey,
    );
    if (!saved) {
      _logNodeExitSkip('persist_rejected_or_failed');
    }
    return saved;
  }

  /// Resolves local `nodeId` ONLY for currently selected leaf nodes that lack
  /// a cached ID (e.g. provider-backed leaves after restart). Never probes the
  /// network and never batch-scans unused nodes.
  Future<void> _warmSelectedLeafNodeIds() async {
    if (_disposed || !backend.isRunning || _activeSourceKey.isEmpty) return;
    if (!nodeExitStore.isLoaded) {
      await nodeExitStore.load();
      if (_disposed || !backend.isRunning || _activeSourceKey.isEmpty) return;
    }
    final probeProfileId = _activeProfileId;
    final probeRevision = _configRevision;
    final probeSourceKey = _activeSourceKey;
    final selectedLeaves = <String>{};
    for (final g in _proxies.allGroups) {
      final nowName = g.now.trim();
      if (nowName.isEmpty || NodeExitIdentity.isBuiltInName(nowName)) continue;
      final item = _proxies[nowName];
      if (item == null ||
          item.isGroup ||
          NodeExitIdentity.isNonLeafType(item.type)) {
        continue;
      }
      final existing = item.providerName.isEmpty
          ? _activeNodeIdByName[nowName]
          : _providerLeafNodeIds[nowName];
      if (existing == null || existing.isEmpty) {
        selectedLeaves.add(nowName);
      }
    }
    // If running a standalone runtime YAML whose unquoted IPv6 literals could
    // not be indexed by package:yaml, hydrate local nodeIds (zero network I/O)
    // when persisted exit records exist so flags survive cold restarts.
    if (_activeProfileId.isEmpty &&
        _activeNodeIdByName.isEmpty &&
        nodeExitStore.recordCount > 0) {
      for (final g in _proxies.allGroups) {
        for (final member in g.all) {
          final name = member.trim();
          if (name.isEmpty || NodeExitIdentity.isBuiltInName(name)) continue;
          final item = _proxies[name];
          if (item == null ||
              item.isGroup ||
              NodeExitIdentity.isNonLeafType(item.type)) {
            continue;
          }
          selectedLeaves.add(name);
        }
      }
    }
    if (selectedLeaves.isEmpty) return;
    var restoredAny = false;
    for (final leafName in selectedLeaves) {
      if (_disposed ||
          !backend.isRunning ||
          _activeProfileId != probeProfileId ||
          _configRevision != probeRevision) {
        return;
      }
      final item = _proxies[leafName];
      if (item == null) continue;
      try {
        final def = await backend.getProxyDefinition(leafName);
        if (_disposed ||
            !backend.isRunning ||
            _activeProfileId != probeProfileId ||
            _configRevision != probeRevision) {
          return;
        }
        if (def == null) continue;
        final nodeId = NodeExitIdentity.computeNodeId(
          sourceKey: probeSourceKey,
          proxy: def,
          providerName: item.providerName,
        );
        if (nodeId == null || nodeId.isEmpty) continue;
        if (item.providerName.isNotEmpty) {
          _providerLeafNodeIds[leafName] = nodeId;
        } else {
          final updated = Map<String, String>.from(_activeNodeIdByName)
            ..[leafName] = nodeId;
          _activeNodeIdByName = Map<String, String>.unmodifiable(updated);
          if (_appliedProfileId == probeProfileId) {
            _appliedNodeIdByName = _activeNodeIdByName;
          }
        }
        if (nodeExitStore.getPublic(nodeId) != null) {
          restoredAny = true;
        }
      } catch (_) {}
    }
    if (restoredAny && !_disposed) {
      _safeNotify();
    }
  }

  BackendProxyNodeSummary _buildNodeSummary(
    String member, {
    required bool isSelected,
  }) {
    final item = _proxies[member];
    final type = item?.type ?? 'Unknown';
    final isGroup = item?.isGroup ?? false;
    final providerName = item?.providerName ?? '';
    final delay = _delayResults[member];

    BackendVerifiedNodeExit? verifiedExit;
    String? nodeId;
    if (item != null &&
        !isGroup &&
        !NodeExitIdentity.isBuiltInOrNonLeaf(member, type)) {
      final trimmedMember = member.trim();
      final candidateId = providerName.isEmpty
          ? (_activeNodeIdByName[member] ?? _activeNodeIdByName[trimmedMember])
          : (_providerLeafNodeIds[member] ?? _providerLeafNodeIds[trimmedMember]);
      if (candidateId != null && candidateId.isNotEmpty) {
        final rec = nodeExitStore.getPublic(candidateId);
        if (rec != null) {
          nodeId = rec.nodeId;
          verifiedExit = rec;
        }
      }
    }

    return BackendProxyNodeSummary(
      name: member,
      type: type,
      isGroup: isGroup,
      isSelected: isSelected,
      providerName: providerName,
      delayState: delay?.state ?? ProxyDelayState.untested,
      delayMs: delay?.delayMs,
      delayDetail: delay?.detail ?? '',
      nodeId: nodeId,
      verifiedExit: verifiedExit,
    );
  }

  VerifiedExitSnapshot _buildSnapshot(
    IpLookupInfo info, {
    required int txId,
    required String groupName,
    required String nodeName,
  }) {
    final chainSuffix =
        info.chains.isNotEmpty ? '链路：${info.chains.join(" → ")}' : '';
    return VerifiedExitSnapshot(
      regionCode: info.countryCode,
      displayIp: _maskIp ? info.maskedIp : info.ip,
      city: info.city.isNotEmpty
          ? info.city
          : (Uri.tryParse(info.sourceUrl)?.host ?? info.countryCode),
      isp: info.isp.isNotEmpty ? info.isp : chainSuffix,
      nodeName: nodeName,
      groupName: groupName,
      outboundMode: _toGlobeMode(_mode),
      txId: txId,
      verifiedAt: DateTime.now(),
      isSimulated: false,
    );
  }

  String _resolveProbeTarget({String? preferredGroup}) {
    if (!backend.isRunning) return 'DIRECT';
    return switch (_mode) {
      MihomoMode.direct => 'DIRECT',
      MihomoMode.global => 'GLOBAL',
      MihomoMode.rule => (preferredGroup != null && preferredGroup.isNotEmpty)
          ? preferredGroup
          : (_selectedGroupName.isNotEmpty ? _selectedGroupName : ''),
    };
  }

  Future<void> refreshCoreSnapshot() async {
    if (!backend.isRunning) return;
    await Future.wait([
      refreshProxies(notify: false),
      refreshProviders(notify: false),
      refreshRules(notify: false),
    ]);
    await refreshTelemetry();
    _safeNotify();
  }

  Future<void> refreshProxies({bool notify = true}) async {
    if (!backend.isRunning) return;
    try {
      final snap = await backend.listProxies();
      _proxies = snap;
      _syncSelectionForCurrentMode();
      _proxyRev++;
      _stateRevision++;
      unawaited(_warmSelectedLeafNodeIds());
      if (notify) _safeNotify();
    } catch (e) {
      _appendLocalLog('warning', '读取代理组失败：$e');
    }
  }

  Future<void> refreshProviders({bool notify = true}) async {
    if (!backend.isRunning) return;
    final seq = ++_providerRefreshSeq;
    _providerLoadStage = ProviderLoadStage.loading;
    _providerRev++;
    _stateRevision++;
    if (notify) _safeNotify();
    try {
      final list = await backend.listProviders();
      if (_disposed || !backend.isRunning || seq != _providerRefreshSeq) return;
      _providers = list;
      _lastProviderRefreshSucceeded = true;
      _providerRefreshError = '';
      _lastProvidersLoadedAt = _clock().toUtc();
      _providerLoadStage =
          list.isEmpty ? ProviderLoadStage.empty : ProviderLoadStage.loaded;
      _providerRev++;
      _stateRevision++;
      if (notify) _safeNotify();
    } catch (e) {
      if (_disposed || !backend.isRunning || seq != _providerRefreshSeq) return;
      // Preserve last successful `_providers` and `_lastProvidersLoadedAt`.
      _lastProviderRefreshSucceeded = false;
      _providerRefreshError = _toUserFriendlyError(e.toString());
      _providerLoadStage = ProviderLoadStage.failed;
      _appendLocalLog('warning', '读取 Provider 失败：$_providerRefreshError');
      _providerRev++;
      _stateRevision++;
      if (notify) _safeNotify();
    }
  }

  /// Updates an external provider by its type-qualified [providerId]
  /// (`proxy:<name>` / `rule:<name>`). Refuses shadowed `proxy-provider`
  /// updates when a same-named `rule-provider` exists in the locked Go core.
  Future<bool> updateProviderById(String providerId) async {
    if (!backend.isRunning) return false;
    final item = _providers.where((p) => p.providerId == providerId).firstOrNull;
    if (item == null) {
      final msg = '未找到提供器（$providerId）';
      _providerErrorsById[providerId] = msg;
      _safeNotify();
      return false;
    }
    final collisions = _computeCollidingProviderNames();
    if (collisions.contains(item.name) && item.isProxyProvider) {
      const msg = '检测到同名规则提供器与代理提供器，当前内核按名称寻址无法安全区分，请先重命名其中一个提供器';
      _providerErrorsById[providerId] = msg;
      _providerRev++;
      _appendLocalLog('warning', '阻止同名冲突 Provider 更新（$providerId）：$msg');
      _safeNotify();
      return false;
    }

    _updatingProviderIds.add(providerId);
    _updatingProviders.add(item.name);
    _providerErrorsById.remove(providerId);
    _providerErrors.remove(item.name);
    _providerRev++;
    _safeNotify();
    try {
      await backend.updateProvider(item.name);
      final updated = await backend.getProvider(item.name);
      if (updated != null && updated.providerId == providerId) {
        _providers = [
          for (final p in _providers)
            p.providerId == providerId ? updated : p,
        ];
        _lastProvidersLoadedAt = _clock().toUtc();
        _providerLoadStage = _providers.isEmpty
            ? ProviderLoadStage.empty
            : ProviderLoadStage.loaded;
      } else {
        await refreshProviders();
      }
      await refreshProxies();
      await refreshRules();
      return true;
    } catch (e) {
      final safeErr = _toUserFriendlyError(e.toString());
      _providerErrorsById[providerId] = safeErr;
      _providerErrors[item.name] = safeErr;
      _appendLocalLog('warning', '更新 Provider 失败（${item.name}）：$safeErr');
      return false;
    } finally {
      _updatingProviderIds.remove(providerId);
      _updatingProviders.remove(item.name);
      _providerRev++;
      _safeNotify();
    }
  }

  Future<bool> updateProvider(String name) async {
    if (!backend.isRunning) return false;
    final matches = _providers.where((p) => p.name == name).toList();
    final collisions = _computeCollidingProviderNames();
    if (collisions.contains(name)) {
      const msg = '检测到同名跨类型提供器，请按 providerId 分别处理或重命名';
      for (final m in matches) {
        _providerErrorsById[m.providerId] = msg;
      }
      _providerErrors[name] = msg;
      _appendLocalLog('warning', '阻止同名冲突 Provider 更新（$name）：$msg');
      _safeNotify();
      return false;
    }
    if (matches.length == 1) {
      return updateProviderById(matches.single.providerId);
    }

    // Legacy fallback when caller invokes updateProvider before listProviders populated item.
    _updatingProviders.add(name);
    _providerErrors.remove(name);
    _safeNotify();
    try {
      await backend.updateProvider(name);
      final updated = await backend.getProvider(name);
      if (updated != null) {
        _providers = [
          for (final p in _providers) p.name == name ? updated : p,
        ];
      } else {
        await refreshProviders();
      }
      await refreshProxies();
      await refreshRules();
      return true;
    } catch (e) {
      final safeErr = _toUserFriendlyError(e.toString());
      _providerErrors[name] = safeErr;
      _appendLocalLog('warning', '更新 Provider 失败（$name）：$safeErr');
      return false;
    } finally {
      _updatingProviders.remove(name);
      _safeNotify();
    }
  }

  Future<void> updateAllProviders() async {
    if (!backend.isRunning || _providers.isEmpty) return;
    final ids = _providers.map((p) => p.providerId).toList(growable: false);
    for (final id in ids) {
      if (_disposed || !backend.isRunning) break;
      await updateProviderById(id);
    }
  }

  /// Cancels an active per-provider health check task by [providerId].
  void cancelProviderHealthCheck(String providerId) {
    final cur = _providerHealthResults[providerId];
    if (cur == null || cur.status != ProviderHealthCheckStatus.running) return;
    _providerHealthTaskGen[providerId] =
        (_providerHealthTaskGen[providerId] ?? 0) + 1;
    _providerHealthResults[providerId] = BackendProviderHealthCheckResult(
      taskId: cur.taskId,
      providerId: cur.providerId,
      providerName: cur.providerName,
      status: ProviderHealthCheckStatus.cancelled,
      availableCount: cur.availableCount,
      failedCount: cur.failedCount,
      completedCount: cur.completedCount,
      totalCount: cur.totalCount,
      message: '已取消健康检查',
      updatedAt: _clock().toUtc(),
    );
    _providerRev++;
    _safeNotify();
  }

  /// Runs an isolated, cancellable, task-stamped health check for a specific
  /// proxy provider identified by [providerId] (`proxy:<name>`).
  ///
  /// Does not collide with concurrent health checks on other providers or with
  /// stale completions from a previously cancelled run on the same provider.
  Future<BackendProviderHealthCheckResult> runProviderHealthCheck(
    String providerId, {
    String? testUrl,
    Duration? timeout,
    int? concurrency,
  }) async {
    final item = _providers.where((p) => p.providerId == providerId).firstOrNull;
    final providerName = item?.name ??
        (providerId.contains(':')
            ? providerId.substring(providerId.indexOf(':') + 1)
            : providerId);
    final taskId = 'phc_${++_providerHealthTaskSeq}';
    final myGen = (_providerHealthTaskGen[providerId] ?? 0) + 1;
    _providerHealthTaskGen[providerId] = myGen;

    BackendProviderHealthCheckResult storeResult(
      ProviderHealthCheckStatus status, {
      int availableCount = 0,
      int failedCount = 0,
      int completedCount = 0,
      int totalCount = 0,
      String message = '',
    }) {
      final res = BackendProviderHealthCheckResult(
        taskId: taskId,
        providerId: providerId,
        providerName: providerName,
        status: status,
        availableCount: availableCount,
        failedCount: failedCount,
        completedCount: completedCount,
        totalCount: totalCount,
        message: message,
        updatedAt: _clock().toUtc(),
      );
      if (!_disposed && _providerHealthTaskGen[providerId] == myGen) {
        _providerHealthResults[providerId] = res;
        _providerRev++;
        if (status == ProviderHealthCheckStatus.running &&
            completedCount > 0 &&
            completedCount < totalCount) {
          _notifyBatchProgressThrottled();
        } else {
          _safeNotify();
        }
      }
      return res;
    }

    if (!backend.isRunning) {
      return storeResult(
        ProviderHealthCheckStatus.failed,
        message: isPlatformUnimplemented ? 'Android 原生内核尚未实现' : '内核尚未启动',
      );
    }
    if (item != null && item.isRuleProvider) {
      return storeResult(
        ProviderHealthCheckStatus.failed,
        message: '规则提供器不支持节点延迟检查',
      );
    }
    final collisions = _computeCollidingProviderNames();
    if (collisions.contains(providerName) && (item == null || item.isProxyProvider)) {
      return storeResult(
        ProviderHealthCheckStatus.failed,
        message: '检测到同名跨类型提供器，请先重命名后再执行健康检查',
      );
    }

    final nodes = _proxies.items.values
        .where((entry) => !entry.isGroup && entry.providerName == providerName)
        .map((entry) => entry.name)
        .toSet()
        .toList(growable: false);

    if (nodes.isEmpty) {
      _appendLocalLog('info', 'Provider「$providerName」无可测速代理节点');
      return storeResult(
        ProviderHealthCheckStatus.empty,
        message: '无可测速成员',
      );
    }

    final effectiveUrl = (testUrl != null && testUrl.trim().isNotEmpty)
        ? testUrl.trim()
        : _nodePrefs.delayTestUrl;
    final effectiveTimeout =
        timeout ?? Duration(milliseconds: _nodePrefs.delayTimeoutMs);
    final limit = (concurrency ?? _nodePrefs.delayConcurrency).clamp(1, 32);

    var availableCount = 0;
    var failedCount = 0;
    var completedCount = 0;
    var nextIndex = 0;

    for (final name in nodes) {
      _delayResults[name] = ProxyDelayResult(
        state: ProxyDelayState.testing,
        testUrl: effectiveUrl,
      );
    }
    storeResult(
      ProviderHealthCheckStatus.running,
      totalCount: nodes.length,
      message: '正在检查 ${nodes.length} 个成员节点…',
    );

    Future<void> worker() async {
      while (!_disposed &&
          backend.isRunning &&
          _providerHealthTaskGen[providerId] == myGen) {
        final idx = nextIndex;
        if (idx >= nodes.length) break;
        nextIndex++;
        final name = nodes[idx];
        ProxyDelayResult result;
        try {
          final raw = await backend.testDelay(
            proxyName: name,
            testUrl: effectiveUrl,
            timeout: effectiveTimeout,
          );
          result = ProxyDelayResult.fromRawCode(raw, testUrl: effectiveUrl);
        } catch (e) {
          result = ProxyDelayResult.fromRawCode(
            -2,
            testUrl: effectiveUrl,
            detail: _toUserFriendlyError(e.toString()),
          );
        }
        if (_disposed ||
            !backend.isRunning ||
            _providerHealthTaskGen[providerId] != myGen) {
          break;
        }
        _delayResults[name] = result;
        completedCount++;
        _proxyRev++;
        if (result.isAvailable) {
          availableCount++;
        } else {
          failedCount++;
        }
        storeResult(
          ProviderHealthCheckStatus.running,
          availableCount: availableCount,
          failedCount: failedCount,
          completedCount: completedCount,
          totalCount: nodes.length,
          message: '已检查 $completedCount/${nodes.length}',
        );
      }
    }

    final workerCount = limit < nodes.length ? limit : nodes.length;
    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);

    if (_disposed || _providerHealthTaskGen[providerId] != myGen) {
      return _providerHealthResults[providerId] ??
          BackendProviderHealthCheckResult(
            taskId: taskId,
            providerId: providerId,
            providerName: providerName,
            status: ProviderHealthCheckStatus.cancelled,
            availableCount: availableCount,
            failedCount: failedCount,
            completedCount: completedCount,
            totalCount: nodes.length,
            message: '已取消健康检查',
            updatedAt: _clock().toUtc(),
          );
    }

    return storeResult(
      ProviderHealthCheckStatus.completed,
      availableCount: availableCount,
      failedCount: failedCount,
      completedCount: completedCount,
      totalCount: nodes.length,
      message: '可用 $availableCount / 总数 ${nodes.length}',
    );
  }

  /// Health-checks all real nodes belonging to a proxy-provider using the
  /// isolated per-provider health check runner without mutating mode or selection.
  Future<void> healthCheckProvider(String providerName) async {
    if (!backend.isRunning) return;
    final collisions = _computeCollidingProviderNames();
    final targetId = collisions.contains(providerName)
        ? 'proxy:$providerName'
        : (_providers
                .where((p) => p.name == providerName)
                .firstOrNull
                ?.providerId ??
            'proxy:$providerName');
    await runProviderHealthCheck(targetId);
  }

  Future<void> refreshRules({bool notify = true}) async {
    if (!backend.isRunning) return;
    try {
      final rawRules = await backend.listRules();
      if (_disposed || !backend.isRunning) return;
      final sig = _computeRuleListSignature(rawRules);
      if (_lastRuleListSignature.isNotEmpty && sig != _lastRuleListSignature) {
        _resetRuleHitStats(
          newRevision: _appliedRevision > _ruleStatsRevision
              ? _appliedRevision
              : _ruleStatsRevision + 1,
        );
      } else if (_lastRuleListSignature.isEmpty && _appliedRevision > _ruleStatsRevision) {
        _ruleStatsRevision = _appliedRevision;
      }
      _lastRuleListSignature = sig;
      _ruleStatsPeriodStart ??= _clock().toUtc();
      final assigned = await _assignRuleIdentitiesAsync(
        rawRules,
        configRevision: _ruleStatsRevision,
      );
      if (_disposed || !backend.isRunning) return;
      _rules = assigned;
      _ruleRev++;
      _stateRevision++;
      if (notify) _safeNotify();
    } catch (e) {
      _appendLocalLog('warning', '读取规则失败：$e');
    }
  }

  Future<void> refreshTelemetry() async {
    if (!backend.isRunning || _telemetryInFlight) return;
    _telemetryInFlight = true;
    try {
      final results = await Future.wait<Object>([
        backend.currentTraffic(),
        backend.totalTraffic(),
        backend.memoryStats(),
        backend.listConnections(),
      ]);
      final cur = results[0] as CoreTraffic;
      final tot = results[1] as CoreTraffic;
      final mem = results[2] as CoreMemoryStats;
      final conns = results[3] as List<CoreConnectionItem>;
      if (_disposed || !backend.isRunning) return;
      // Intentionally do NOT call _safeNotify() on CoreSessionController here:
      // only telemetry listeners (speed chart/figures/connections) repaint so
      // FlagGlobe and the home shell are never rebuilt on 1s ticks.
      telemetry.ingestSnapshot(
        current: cur,
        total: tot,
        memory: mem,
        connections: conns,
        currentNodeName: _selectedNodeName,
        currentGroupName: _selectedGroupName,
      );
      _ingestRuleHitsFromConnections(conns);
    } catch (_) {
    } finally {
      _telemetryInFlight = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Task 08 Real Speed Testing (single / group / batch / cancel / concurrency)
  // ---------------------------------------------------------------------------

  /// Tests a single node directly via Mihomo `proxy.testDelay`.
  ///
  /// Strictly read-only: NEVER switches outbound mode (`rule`/`global`/`direct`)
  /// and NEVER modifies the selected node of any group. Works identically in
  /// `global` mode, `rule` mode, and `direct` mode!
  Future<ProxyDelayResult> testSingleDelay(
    String proxyName, {
    String? testUrl,
    Duration? timeout,
    bool evaluateAutoFailover = false,
  }) async {
    if (!backend.isRunning) {
      return ProxyDelayResult.fromRawCode(
        -2,
        detail: isPlatformUnimplemented ? 'Android 原生内核尚未实现' : '内核未启动',
      );
    }

    // Cycle protection when testing a group entry directly.
    final item = _proxies[proxyName];
    if (item != null && item.isGroup) {
      final resolution = _proxies.resolveChain(proxyName);
      if (resolution.hasCycle) {
        final cycleRes = ProxyDelayResult.fromRawCode(
          -5,
          detail: '检测到环路：${resolution.formattedChain}',
        );
        _delayResults[proxyName] = cycleRes;
        _appendLocalLog('warning', '测速中止（$proxyName）：${cycleRes.detail}');
        _safeNotify();
        return cycleRes;
      }
    }

    final effectiveUrl = (testUrl != null && testUrl.trim().isNotEmpty)
        ? testUrl.trim()
        : _nodePrefs.delayTestUrl;
    final effectiveTimeout =
        timeout ?? Duration(milliseconds: _nodePrefs.delayTimeoutMs);

    _delayResults[proxyName] = ProxyDelayResult(
      state: ProxyDelayState.testing,
      testUrl: effectiveUrl,
    );
    _proxyRev++;
    _safeNotify();

    ProxyDelayResult result;
    try {
      final raw = await backend.testDelay(
        proxyName: proxyName,
        testUrl: effectiveUrl,
        timeout: effectiveTimeout,
      );
      result = ProxyDelayResult.fromRawCode(raw, testUrl: effectiveUrl);
    } catch (e) {
      result = ProxyDelayResult.fromRawCode(
        -2,
        testUrl: effectiveUrl,
        detail: e.toString(),
      );
    }

    if (!_disposed) {
      _delayResults[proxyName] = result;
      _proxyRev++;
      _safeNotify();
      if (evaluateAutoFailover &&
          _nodePrefs.autoFailover &&
          result.isError &&
          _selectedGroupName.isNotEmpty &&
          _selectedNodeName == proxyName) {
        unawaited(_tryFailoverForGroup(_selectedGroupName, failedNode: proxyName));
      }
    }
    return result;
  }

  /// Backwards-compatible wrapper used by existing Task 07 callers.
  Future<int> testNodeDelay(String proxyName) async {
    final res = await testSingleDelay(proxyName, evaluateAutoFailover: true);
    return res.numericValue;
  }

  /// Tests all member nodes of a specific proxy group with bounded concurrency.
  /// Works directly in `global`, `rule`, and `direct` modes without switching
  /// modes. When [autoSelectBest] is enabled AND the group is a `Selector`,
  /// switches to the lowest-latency reachable node after the test finishes.
  Future<void> testGroupDelays(
    String groupName, {
    String? testUrl,
    Duration? timeout,
    int? concurrency,
  }) async {
    final grp = _proxies[groupName];
    if (grp == null || !backend.isRunning) return;
    final targets = <String>[];
    final seen = <String>{};
    for (final name in grp.all) {
      if (!seen.add(name)) continue;
      final item = _proxies[name];
      if (item != null && item.isGroup) {
        final res = _proxies.resolveChain(name);
        if (res.hasCycle) {
          _delayResults[name] = ProxyDelayResult.fromRawCode(
            -5,
            detail: '检测到环路：${res.formattedChain}',
          );
          continue;
        }
      }
      targets.add(name);
    }
    _safeNotify();

    await testBatchDelays(
      targets,
      label: '组测速：$groupName',
      testUrl: testUrl,
      timeout: timeout,
      concurrency: concurrency,
      policyGroupName: groupName,
    );
  }

  /// Batch-tests all unique leaf nodes across visible groups (or all groups
  /// in Global mode / when [includeHidden] is true) with bounded concurrency.
  Future<void> testAllGroupsDelays({
    bool includeHidden = false,
    String? testUrl,
    Duration? timeout,
    int? concurrency,
  }) async {
    if (!backend.isRunning) return;
    final groups = includeHidden || _mode == MihomoMode.global
        ? _proxies.allGroups
        : _proxies.visibleGroups;
    final seen = <String>{};
    final targets = <String>[];
    for (final grp in groups) {
      for (final name in grp.all) {
        if (seen.add(name)) {
          final item = _proxies[name];
          if (item != null && item.isGroup) {
            final res = _proxies.resolveChain(name);
            if (res.hasCycle) {
              _delayResults[name] = ProxyDelayResult.fromRawCode(
                -5,
                detail: '检测到环路：${res.formattedChain}',
              );
              continue;
            }
          }
          targets.add(name);
        }
      }
    }
    await testBatchDelays(
      targets,
      label: '批量测速（${targets.length} 项）',
      testUrl: testUrl,
      timeout: timeout,
      concurrency: concurrency,
    );
  }

  /// Runs a bounded-concurrency, cancellable delay test over [proxyNames].
  /// Strictly read-only with respect to Mihomo mode and selections unless the
  /// user explicitly opted into [NodeManagementPrefs.autoSelectBest] or
  /// [NodeManagementPrefs.autoFailover] for a `Selector` [policyGroupName].
  Future<void> testBatchDelays(
    List<String> proxyNames, {
    String label = '批量测速',
    String? testUrl,
    Duration? timeout,
    int? concurrency,
    String? policyGroupName,
  }) async {
    if (!backend.isRunning || proxyNames.isEmpty) return;

    final batchGen = ++_delayBatchGeneration;
    final effectiveUrl = (testUrl != null && testUrl.trim().isNotEmpty)
        ? testUrl.trim()
        : _nodePrefs.delayTestUrl;
    final effectiveTimeout =
        timeout ?? Duration(milliseconds: _nodePrefs.delayTimeoutMs);
    final limit = (concurrency ?? _nodePrefs.delayConcurrency).clamp(1, 32);

    final uniqueNames = <String>[];
    final seen = <String>{};
    for (final name in proxyNames) {
      if (name.isNotEmpty && seen.add(name)) {
        uniqueNames.add(name);
        _delayResults[name] = ProxyDelayResult(
          state: ProxyDelayState.testing,
          testUrl: effectiveUrl,
        );
      }
    }

    var completed = 0;
    var nextIndex = 0;
    _batchProgress = BatchDelayProgress(
      running: true,
      completed: 0,
      total: uniqueNames.length,
      label: label,
    );
    _proxyRev++;
    _safeNotify();

    Future<void> worker() async {
      while (!_disposed && batchGen == _delayBatchGeneration) {
        final idx = nextIndex;
        if (idx >= uniqueNames.length) break;
        nextIndex++;
        final name = uniqueNames[idx];
        ProxyDelayResult result;
        try {
          final raw = await backend.testDelay(
            proxyName: name,
            testUrl: effectiveUrl,
            timeout: effectiveTimeout,
          );
          result = ProxyDelayResult.fromRawCode(raw, testUrl: effectiveUrl);
        } catch (e) {
          result = ProxyDelayResult.fromRawCode(
            -2,
            testUrl: effectiveUrl,
            detail: e.toString(),
          );
        }
        if (_disposed || batchGen != _delayBatchGeneration) {
          // Batch cancelled while this node was in-flight.
          if (!_disposed &&
              _delayResults[name]?.state == ProxyDelayState.testing) {
            _delayResults[name] = ProxyDelayResult.fromRawCode(
              -3,
              testUrl: effectiveUrl,
            );
          }
          break;
        }
        _delayResults[name] = result;
        completed++;
        _proxyRev++;
        _batchProgress = BatchDelayProgress(
          running: true,
          completed: completed,
          total: uniqueNames.length,
          label: label,
        );
        if (completed >= uniqueNames.length) {
          _safeNotify();
        } else {
          _notifyBatchProgressThrottled();
        }
      }
    }

    final workerCount = limit < uniqueNames.length ? limit : uniqueNames.length;
    await Future.wait([
      for (var i = 0; i < workerCount; i++) worker(),
    ]);

    if (_disposed) return;

    if (batchGen == _delayBatchGeneration) {
      _batchProgress = BatchDelayProgress.idle;
      _proxyRev++;
      _appendLocalLog(
        'info',
        '$label 完成（$completed/${uniqueNames.length}，并发上限=$workerCount，模式=${_mode.label}）',
      );
      _safeNotify();

      if (policyGroupName != null) {
        await _applyOptInPoliciesAfterGroupTest(policyGroupName);
      }
    }
  }

  /// Cancels any currently running batch speed test and active provider health checks immediately.
  void cancelDelayTests() {
    var cancelledAny = false;
    if (_batchProgress.running) {
      _delayBatchGeneration++;
      _batchProgress = BatchDelayProgress.idle;
      cancelledAny = true;
    }
    for (final entry in _providerHealthResults.entries.toList(growable: false)) {
      if (entry.value.status == ProviderHealthCheckStatus.running) {
        _providerHealthTaskGen[entry.key] =
            (_providerHealthTaskGen[entry.key] ?? 0) + 1;
        _providerHealthResults[entry.key] = BackendProviderHealthCheckResult(
          taskId: entry.value.taskId,
          providerId: entry.value.providerId,
          providerName: entry.value.providerName,
          status: ProviderHealthCheckStatus.cancelled,
          availableCount: entry.value.availableCount,
          failedCount: entry.value.failedCount,
          completedCount: entry.value.completedCount,
          totalCount: entry.value.totalCount,
          message: '已取消健康检查',
          updatedAt: _clock().toUtc(),
        );
        cancelledAny = true;
      }
    }
    if (!cancelledAny) return;
    for (final key in _delayResults.keys.toList(growable: false)) {
      if (_delayResults[key]?.state == ProxyDelayState.testing) {
        _delayResults[key] = ProxyDelayResult.fromRawCode(-3);
      }
    }
    _proxyRev++;
    _providerRev++;
    _appendLocalLog('info', '已取消正在进行的批量测速/健康检查');
    _safeNotify();
  }

  Future<void> _applyOptInPoliciesAfterGroupTest(String groupName) async {
    final grp = _proxies[groupName];
    // Respect config-defined auto groups (url-test / fallback / load-balance).
    if (grp == null || !grp.isSelectable) return;

    if (_nodePrefs.autoSelectBest) {
      final best = _pickBestAvailableNode(grp.all, exclude: null);
      if (best != null && best != grp.now) {
        _appendLocalLog(
          'info',
          '自动选优生效：$groupName → $best（${_delayResults[best]?.delayMs}ms）',
        );
        await selectNode(groupName: groupName, proxyName: best);
      }
      return;
    }

    if (_nodePrefs.autoFailover) {
      final currentDelay = _delayResults[grp.now];
      if (currentDelay != null && currentDelay.isError) {
        await _tryFailoverForGroup(groupName, failedNode: grp.now);
      }
    }
  }

  Future<void> _tryFailoverForGroup(
    String groupName, {
    required String failedNode,
  }) async {
    final grp = _proxies[groupName];
    if (grp == null || !grp.isSelectable) return;
    final candidate = _pickBestAvailableNode(grp.all, exclude: failedNode);
    if (candidate == null) {
      _appendLocalLog(
        'warning',
        '故障切换未找到可用备选节点（$groupName 当前节点 $failedNode 不可用）',
      );
      return;
    }
    _appendLocalLog('info', '故障切换生效：$groupName ($failedNode) → $candidate');
    await selectNode(groupName: groupName, proxyName: candidate);
  }

  String? _pickBestAvailableNode(List<String> members, {String? exclude}) {
    String? bestName;
    int? bestMs;
    for (final name in members) {
      if (exclude != null && name == exclude) continue;
      if (name == 'REJECT' || name == 'REJECT-DROP') continue;
      final r = _delayResults[name];
      if (r != null && r.isAvailable) {
        if (bestMs == null || r.delayMs! < bestMs) {
          bestMs = r.delayMs;
          bestName = name;
        }
      }
    }
    return bestName;
  }

  Future<void> closeConnection(String id) async {
    if (!backend.isRunning) return;
    await backend.closeConnection(id);
    await refreshTelemetry();
  }

  /// Disconnects a batch of selected active connections.
  Future<int> closeConnections(Iterable<String> ids) async {
    if (!backend.isRunning) return 0;
    var closed = 0;
    for (final id in ids.toList(growable: false)) {
      if (id.isEmpty) continue;
      try {
        await backend.closeConnection(id);
        closed++;
      } catch (_) {}
    }
    await refreshTelemetry();
    _appendLocalLog('info', '已批量断开 $closed 条选中连接');
    return closed;
  }

  Future<void> closeAllConnections() async {
    if (!backend.isRunning) return;
    await backend.closeAllConnections();
    await refreshTelemetry();
  }

  /// Runs real rule-based diagnostics across the 5 required failure domains.
  List<DiagnosticFinding> diagnoseCurrentState() {
    final conflictMsg = systemProxy.conflictReport?.hasConflict == true
        ? systemProxy.conflictReport!.warnings.join('；')
        : '';
    return DiagnosticsEngine.diagnose(
      logStore.entries,
      activeCoreError: _lastError.isNotEmpty ? _lastError : null,
      activeSystemProxyError: conflictMsg.isNotEmpty ? conflictMsg : null,
      activeTunOrVpnError: androidVpnError.isNotEmpty ? androidVpnError : null,
      configRollbackStatus: _lastConfigRollbackStatus,
      configRollbackDetail: _lastConfigRollbackDetail.isNotEmpty
          ? _lastConfigRollbackDetail
          : null,
    );
  }

  /// Evaluates all 13 Simple Mode Smart Diagnostics conditions purely from
  /// real local state, subscription metadata, updater state, and redacted logs.
  List<SimpleDiagnosticItem> diagnoseSimpleState({
    bool? isAndroidOverride,
    bool profilesLoadFailed = false,
    List<SubscriptionProfile> profiles = const [],
    AppUpdateState? updateState,
  }) {
    final isAndroid =
        isAndroidOverride ??
        (Platform.isAndroid || defaultTargetPlatform == TargetPlatform.android);
    final conflict = systemProxy.conflictReport;
    final conflictMsg = conflict?.hasConflict == true
        ? conflict!.warnings.join('；')
        : '';
    return SimpleDiagnosticsEvaluator.evaluate(
      snapshot: backendState,
      baseFindings: diagnoseCurrentState(),
      logs: logStore.entries,
      isAndroid: isAndroid,
      profilesLoadFailed: profilesLoadFailed,
      profiles: profiles,
      updateState: updateState,
      activeCoreError: _lastError,
      androidVpnError: androidVpnError,
      hasProxyConflict: conflict?.hasConflict == true,
      proxyConflictDetail: conflictMsg,
    );
  }

  /// Restores safe, compatible recommended network settings WITHOUT touching
  /// subscriptions, nodes, favorites, sync records, history, or accounts.
  ///
  /// Always saves a pre-restore snapshot first, verifies real takeover state
  /// consistency after applying, and rolls back automatically on failure.
  Future<RecommendedNetworkRestoreResult> restoreRecommendedNetworkSettings({
    @visibleForTesting Future<void> Function()? onBeforeVerify,
  }) async {
    final isAndroid =
        Platform.isAndroid || defaultTargetPlatform == TargetPlatform.android;
    final prevProxyMode = systemProxy.mode;
    final prevBypass = List<String>.unmodifiable(systemProxy.bypassDomains);
    final prevTunConfig = tunManager.config;
    final prevAndroidConfig = androidVpnConfig;
    final restoredItems = <String>[];

    try {
      if (isAndroid) {
        if (androidBackend != null) {
          setAndroidVpnConfig(const AndroidVpnConfig());
          restoredItems.add('推荐 VPN 路由与自动 DNS 设置');
        } else {
          restoredItems.add('推荐联网参数');
        }
      } else {
        systemProxy.setProxyMode(SystemProxyMode.manual);
        systemProxy.resetDefaultBypassDomains();
        restoredItems.add('应用网络管理默认方式与局域网排除列表');

        tunManager.updateConfig(const WindowsTunConfig());
        restoredItems.add('接管设备网络默认安全路由与自动 DNS');
      }

      if (onBeforeVerify != null) {
        await onBeforeVerify();
      }

      final refreshRes = await refreshSystemNetworkState();
      final snap = backendState;
      final tunMismatch =
          !isAndroid &&
          snap.tun.enabled &&
          !snap.tun.busy &&
          !snap.tun.elevationPending &&
          !snap.tun.adapterUp;
      final vpnMismatch =
          isAndroid && snap.androidVpnRunning && !snap.coreRunning;
      final consistent = refreshRes.success && !tunMismatch && !vpnMismatch;

      recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.notNeeded,
        detail: '已恢复推荐网络设置',
      );
      _appendLocalLog(
        'info',
        consistent ? '已恢复推荐网络设置，且网络接管状态一致。' : '已恢复推荐网络设置，但实际接管状态仍需核对。',
      );
      _safeNotify();
      return RecommendedNetworkRestoreResult(
        success: true,
        rolledBack: false,
        verifiedConsistent: consistent,
        restoredItems: restoredItems,
        message: consistent
            ? '已恢复推荐网络设置，原有订阅、节点、收藏与历史记录均已保留。'
            : '已恢复推荐网络设置；检测到实际接管状态与显示尚未一致，请稍后刷新核对。',
      );
    } catch (e) {
      // Deterministic rollback to pre-restore snapshot.
      try {
        if (isAndroid) {
          if (androidBackend != null) {
            setAndroidVpnConfig(prevAndroidConfig);
          }
        } else {
          systemProxy.setProxyMode(prevProxyMode);
          systemProxy.setBypassDomains(prevBypass);
          tunManager.updateConfig(prevTunConfig);
        }
      } catch (_) {
        // Still report the failure honestly with sanitized detail.
      }
      final detail = LogRedactor.sanitizeError(e);
      recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.succeeded,
        detail: '恢复推荐网络设置失败，已回滚原设置：$detail',
      );
      _appendLocalLog('warning', '恢复推荐网络设置失败，已回滚原设置：$detail');
      _safeNotify();
      return RecommendedNetworkRestoreResult(
        success: false,
        rolledBack: true,
        verifiedConsistent: false,
        restoredItems: const [],
        message: '恢复推荐网络设置未能完成，已自动回滚为原有设置。',
        detail: detail,
      );
    }
  }

  Future<void> clearDnsCache() async {
    if (!backend.isRunning) return;
    await backend.clearDnsCache();
    _appendLocalLog('info', '已清空内核 DNS 缓存');
    _safeNotify();
  }

  /// Runs a real DNS diagnostic query over UDP/TCP/DoT/DoH (or via local Mihomo
  /// DNS listener for DoQ/DoH3 when available). Never returns fake data.
  Future<DnsDiagnosticResult> runDnsDiagnostic({
    required String domain,
    required String server,
    DnsQueryType type = DnsQueryType.a,
    Duration timeout = const Duration(seconds: 5),
    String? localMihomoDnsListen,
  }) => DnsDiagnosticsService.query(
    domain: domain,
    server: server,
    type: type,
    timeout: timeout,
    fallbackLocalMihomoDnsListen:
        backend.isRunning ? localMihomoDnsListen : null,
  );

  /// Validates and applies a Task 11 network/DNS configuration change:
  /// - Distinguishes hot-reload (`config.update`) vs full reload (`config.setup`);
  /// - Validates against the REAL running kernel before saving;
  /// - Automatically rolls back on disk and in core on failure.
  Future<({bool success, String message, bool hotReloaded, bool rolledBack})>
      applyNetworkDnsConfig({
    required FullNetworkDnsConfig previousConfig,
    required FullNetworkDnsConfig nextConfig,
    required String previousYaml,
    required String nextYaml,
    required String targetYamlPath,
    Future<void> Function(String yaml)? persistYaml,
  }) async {
    final issues = nextConfig.validate();
    final errors = issues.where((i) => !i.isWarning).toList();
    if (errors.isNotEmpty) {
      recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.notNeeded,
        detail: '参数校验未通过，未写入配置',
      );
      return (
        success: false,
        message: '参数校验失败：${errors.first.message}',
        hotReloaded: false,
        rolledBack: false,
      );
    }

    final changes = previousConfig.diffApplyMode(nextConfig);
    final needsRestart =
        changes.any((c) => c.applyMode == ConfigApplyMode.restartRequired);
    final targetFile = File(targetYamlPath);
    final effectiveSelected = _effectiveSelectionMapFor(_activeProfileId);

    if (backend.isRunning) {
      final coreErr = await backend.validateYamlContent(nextYaml);
      if (coreErr != null && coreErr.trim().isNotEmpty) {
        recordConfigRollbackOutcome(
          status: ConfigRollbackStatus.notNeeded,
          detail: '内核预校验拒绝，未写入配置',
        );
        return (
          success: false,
          message: '内核校验拒绝（已阻止写入）：$coreErr',
          hotReloaded: false,
          rolledBack: false,
        );
      }
    }

    var writeCommitted = false;
    try {
      if (persistYaml != null) {
        await persistYaml(nextYaml);
      } else {
        await targetFile.parent.create(recursive: true);
        await targetFile.writeAsString(nextYaml, flush: true);
      }
      writeCommitted = true;
      final nextSha = sha256Hex(
        nextYaml.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim(),
      );

      if (!backend.isRunning) {
        if (nextSha.isNotEmpty) _appliedConfigSha256 = nextSha;
        recordConfigRollbackOutcome(
          status: ConfigRollbackStatus.notAttempted,
          detail: '内核未启动，仅保存配置',
        );
        _appendLocalLog('info', '已保存网络与 DNS 配置（内核未启动，启动后生效）');
        return (
          success: true,
          message: '已保存配置（内核未启动，启动后自动应用）',
          hotReloaded: false,
          rolledBack: false,
        );
      }

      if (!needsRestart && changes.isNotEmpty) {
        final patch = previousConfig.buildHotReloadPatch(nextConfig);
        if (patch.isNotEmpty) {
          // Always preserve real OS TUN enablement inside `patch['tun']`.
          if (patch['tun'] is Map) {
            final tunPatch = Map<String, dynamic>.from(patch['tun'] as Map);
            tunPatch['enable'] = tunManager.isEnabled;
            patch['tun'] = tunPatch;
          }
          await backend.patchLiveConfig(patch);
        }
        if (nextSha.isNotEmpty) _appliedConfigSha256 = nextSha;
        recordConfigRollbackOutcome(status: ConfigRollbackStatus.unknown);
        return (
          success: true,
          message: '已热更新 ${changes.length} 项配置（无需重启内核）',
          hotReloaded: true,
          rolledBack: false,
        );
      }

      await backend.applyConfigExact(
        configYamlPath: targetFile.path,
        selectedMap: effectiveSelected,
      );
      if (nextSha.isNotEmpty) _appliedConfigSha256 = nextSha;
      recordConfigRollbackOutcome(status: ConfigRollbackStatus.unknown);
      _resetRuleHitStats();
      await refreshCoreSnapshot();
      return (
        success: true,
        message: changes.isEmpty
            ? '已校验并重载配置'
            : '已通过内核校验并重载 ${changes.length} 项配置',
        hotReloaded: false,
        rolledBack: false,
      );
    } catch (e) {
      final safeErr = LogRedactor.sanitizeError(e);
      if (!writeCommitted) {
        // First write failed before committing: never invoke rollback callback
        // and never misreport uncommitted failure as rollback failure.
        recordConfigRollbackOutcome(
          status: ConfigRollbackStatus.notNeeded,
          detail: '配置写入未提交，未触发回滚',
        );
        _appendLocalLog('error', '配置写入失败（未提交，未触发回滚）：$safeErr');
        return (
          success: false,
          message: '配置写入失败（未提交）：$safeErr',
          hotReloaded: false,
          rolledBack: false,
        );
      }
      // Automatic rollback to previous working YAML on disk and in core.
      var rolledBack = false;
      String rollbackError = '';
      try {
        if (persistYaml != null) {
          await persistYaml(previousYaml);
        } else {
          await targetFile.writeAsString(previousYaml, flush: true);
        }
        if (backend.isRunning) {
          await backend.applyConfigExact(
            configYamlPath: targetFile.path,
            selectedMap: effectiveSelected,
          );
        }
        rolledBack = true;
      } catch (rbErr) {
        rollbackError = LogRedactor.sanitizeError(rbErr);
      }
      if (rolledBack) {
        recordConfigRollbackOutcome(
          status: ConfigRollbackStatus.succeeded,
          detail: '应用失败后已自动回滚至先前配置',
        );
        _appendLocalLog('error', '配置应用失败并已自动回滚：$safeErr');
        return (
          success: false,
          message: '配置应用失败（$safeErr），已自动回滚至原配置',
          hotReloaded: false,
          rolledBack: true,
        );
      }
      recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.failed,
        detail: rollbackError,
      );
      _appendLocalLog('error', '配置应用失败，且自动回滚失败：$safeErr（回滚错误：$rollbackError）');
      return (
        success: false,
        message: '配置应用失败（$safeErr），且自动回滚失败（$rollbackError），请手动检查配置或恢复备份',
        hotReloaded: false,
        rolledBack: false,
      );
    }
  }

  void _onDnsQuery(CoreDnsQueryEntry entry) {
    _dnsHistory.addFirst(entry);
    while (_dnsHistory.length > 300) {
      _dnsHistory.removeLast();
    }
    _scheduleDnsNotify();
  }

  void _scheduleDnsNotify() {
    if (_disposed) return;
    _dnsNotifyPending = true;
    if (_dnsNotifyTimer?.isActive == true) return;
    _dnsNotifyTimer = Timer(const Duration(milliseconds: 80), () {
      _dnsNotifyTimer = null;
      if (_dnsNotifyPending && !_disposed) {
        _dnsNotifyPending = false;
        _safeNotify();
      }
    });
  }

  void _notifyBatchProgressThrottled() {
    _stateRevision++;
    final now = DateTime.now();
    final last = _lastBatchNotifyAt;
    if (last == null || now.difference(last).inMilliseconds >= 100) {
      _lastBatchNotifyAt = now;
      _safeNotify();
    }
  }

  void _startPolling() {
    _stopPolling();
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !backend.isRunning || !stateMachine.isForeground) return;
      unawaited(refreshTelemetry());
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _onCoreLog(CoreLogEntry entry) {
    // Route logs strictly through LogStore (redacted, bounded, pause-capable).
    // Do NOT notify CoreSessionController listeners so log bursts never
    // rebuild the flag globe or home shell.
    logStore.append(entry);
  }

  void _appendLocalLog(String level, String message) {
    _onCoreLog(
      CoreLogEntry(at: DateTime.now(), level: level, message: message),
    );
  }

  void _onCoreLifecycle(CoreLifecycleStatus status) {
    if (_disposed) return;
    _lifecycle = status;
    if (status == CoreLifecycleStatus.error) {
      cancelDelayTests();
      _stopPolling();
      _appliedProfileId = null;
      _appliedYamlPath = '';
      _appliedConfigSha256 = '';
      _appliedSourceKey = '';
      _appliedNodeIdByName = const {};
      _proxies = CoreProxiesSnapshot.empty;
      _proxyRev++;
      telemetry.onCoreDisconnected();
      _phase = RealConnectionPhase.failed;
      // Crash-safety: immediately restore WinINet system proxy if our dead core
      // owned it, preventing a total Windows HTTP/HTTPS blackout on exit/crash.
      if (Platform.isWindows && systemProxy.appliedByUs) {
        unawaited(
          systemProxy.restoreOnExit().catchError((Object _) {}),
        );
      }
      if (Platform.isWindows) {
        unawaited(
          tunManager.refreshEnvironment(force: true).catchError((Object _) {}),
        );
      } else if (androidBackend != null && androidBackend!.isVpnRunning) {
        unawaited(
          androidBackend!.stopVpn().catchError((Object _) {}),
        );
      }
      stateMachine.dispatch(
        CoreStatusChangedEvent(GlobeCoreStatus.error, reason: _lastError),
      );
      _pushTraySnapshot();
    }
    _safeNotify();
  }

  /// User-facing plain-language translation of internal backend errors.
  String _toUserFriendlyError(String raw) {
    final lower = raw.toLowerCase();
    if (lower.contains('core_not_found') || lower.contains('未找到已锁定')) {
      return '未找到代理内核文件，请重新安装或检查程序完整性';
    }
    if (lower.contains('config_missing') || lower.contains('配置文件不存在')) {
      return '当前订阅配置文件不存在，请重新更新订阅';
    }
    if (lower.contains('config_invalid') || lower.contains('yaml')) {
      return '订阅配置格式无效，请检查 YAML 内容或更新订阅';
    }
    if (lower.contains('address already in use') ||
        lower.contains('only one usage')) {
      return '本地代理端口被其他程序占用，请更换端口或关闭冲突程序';
    }
    if (lower.contains('timeout') || lower.contains('超时')) {
      return '操作超时，请检查网络连接后重试';
    }
    if (lower.contains('permission') || lower.contains('权限')) {
      return '权限不足，需要授权管理员权限后才能继续';
    }
    if (raw.trim().isEmpty) return '';
    return LogRedactor.sanitizeError(raw);
  }

  /// Unified, immutable, log-free backend state snapshot for the frontend layer.
  /// Memoized by [_stateRevision] (decoupled from 1Hz telemetry ticks) + live
  /// backend markers so repeated reads or traffic ticks never rebuild rules.
  BackendStateSnapshot get backendState {
    final running = backend.isRunning;
    final cPid = backend.corePid;
    final mixedPort = running ? backend.activeMixedPort : isolatedConfig.mixedPort;
    final cached = _cachedBackendState;
    if (cached != null &&
        _cachedBackendStateRevision == _stateRevision &&
        _cachedBackendRunning == running &&
        _cachedBackendPid == cPid &&
        _cachedBackendMixedPort == mixedPort) {
      return cached;
    }

    final snapshot = _buildBackendStateSnapshot(
      running: running,
      corePid: cPid,
      mixedPort: mixedPort,
    );
    _cachedBackendState = snapshot;
    _cachedBackendStateRevision = _stateRevision;
    _cachedBackendRunning = running;
    _cachedBackendPid = cPid;
    _cachedBackendMixedPort = mixedPort;
    return snapshot;
  }

  BackendStateSnapshot _buildBackendStateSnapshot({
    required bool running,
    required int? corePid,
    required int mixedPort,
  }) {
    final spOwner = systemProxy.appliedByUs
        ? SystemProxyOwner.meridian
        : (systemProxy.isSystemProxyActuallyEnabled
            ? SystemProxyOwner.external
            : SystemProxyOwner.none);
    final assessment = tunManager.lastAssessment;
    final subUser = _activeProfileUserinfo;
    final totalBytes = subUser?.totalBytes;
    final usedBytes = subUser != null && subUser.hasAnyData
        ? subUser.usedBytes
        : null;
    final remainingBytes = subUser?.remainingBytes;
    final totalNodes = _proxies.items.values
        .where((i) => !i.isGroup && i.name != 'DIRECT' && i.name != 'REJECT')
        .length;
    final subSummary = _activeProfileId.isNotEmpty
        ? BackendSubscriptionSummary(
            id: _activeProfileId,
            name: _activeProfileName,
            sourceType: SubscriptionSourceType.remoteUrl,
            proxyCount: totalNodes,
            groupCount: _proxies.visibleGroups.length,
            ruleCount: _rules.length,
            hasRealNodes: totalNodes > 0,
            usedBytes: usedBytes,
            totalBytes: totalBytes,
            remainingBytes: remainingBytes,
            expireAt: subUser?.expireAt,
          )
        : null;

    final List<BackendProxyGroupSummary> groupSummaries;
    if (_cachedGroupSummaries != null && _cachedGroupsProxyRev == _proxyRev) {
      groupSummaries = _cachedGroupSummaries!;
    } else {
      groupSummaries = [
        for (final g in _proxies.allGroups)
          BackendProxyGroupSummary(
            name: g.name,
            type: g.type,
            typeLabel: g.typeLabel,
            isSelectable: g.isSelectable,
            isAutoGroup: g.isAutoGroup,
            hidden: g.hidden,
            currentNode: g.now,
            nodes: [
              for (final member in g.all)
                _buildNodeSummary(member, isSelected: g.now == member),
            ],
          ),
      ];
      _cachedGroupSummaries = groupSummaries;
      _cachedGroupsProxyRev = _proxyRev;
    }

    final exitInfo = _lastVerifiedInfo;
    final exitStatus = BackendExitStatus(
      verificationState: switch (_phase) {
        RealConnectionPhase.verified => 'verified',
        RealConnectionPhase.probing || RealConnectionPhase.switching => 'probing',
        RealConnectionPhase.timedOut => 'timeout',
        RealConnectionPhase.offline => 'offline',
        RealConnectionPhase.unknownExit => 'unknownRegion',
        RealConnectionPhase.failed => 'failed',
        RealConnectionPhase.starting => 'starting',
        RealConnectionPhase.notImplemented => 'notImplemented',
        RealConnectionPhase.stopped => 'idle',
      },
      displayIp: formattedExitIp,
      countryCode: exitInfo?.countryCode ?? '',
      city: exitInfo?.city ?? '',
      isp: exitInfo?.isp ?? '',
      delayMs: exitInfo?.delayMs ?? 0,
      sourceHost: verifiedSourceLabel,
      chains: exitInfo?.chains ?? const [],
    );

    return BackendStateSnapshot(
      contractVersion: BackendStateSnapshot.currentContractVersion,
      coreLifecycle: _lifecycle,
      coreRunning: running,
      outboundMode: _mode,
      systemProxy: BackendSystemProxyState(
        supported: systemProxy.isSupported,
        enabled: systemProxy.isSystemProxyActuallyEnabled,
        owner: spOwner,
        mode: systemProxy.mode,
        serverAddress: systemProxy.liveSnapshot.proxyServer,
        hasConflict: systemProxy.conflictReport?.hasConflict ?? false,
        conflictWarnings: systemProxy.conflictReport?.warnings ?? const [],
        hasPendingRecovery: systemProxy.pendingRecoveryRecord != null,
      ),
      tun: BackendTunState(
        supported: tunManager.isSupported,
        enabled: tunManager.isEnabled,
        adapterUp: tunManager.isAdapterActuallyUp,
        deviceName: tunManager.config.device,
        stack: tunManager.config.stack,
        isElevatedAdmin: tunManager.privilege.isElevatedAdmin,
        busy: tunManager.isBusy,
        requiresElevation: assessment?.requiresElevation ??
            !tunManager.privilege.isElevatedAdmin,
        requiresTakeoverConfirmation:
            assessment?.requiresTakeoverConfirmation ?? false,
        elevationPending: _elevationPending,
        activeConflicts: [
          for (final c in assessment?.takeoverConflicts ?? const []) c.detail,
        ],
        ignoredSystemAdapters: assessment?.ignoredAdapters ?? const [],
        lastError: _toUserFriendlyError(tunManager.lastError),
      ),
      androidVpnRunning: isAndroidVpnRunning,
      androidVpnStateLabel: androidVpnStateLabel,
      activeSubscription: subSummary,
      groups: groupSummaries,
      selectedGroupName: _selectedGroupName,
      selectedNodeName: _selectedNodeName,
      nodeDelays: delayResults,
      exit: exitStatus,
      traffic: BackendTrafficSummary(
        uploadBytesPerSec: currentTraffic.up,
        downloadBytesPerSec: currentTraffic.down,
        totalUploadBytes: totalTraffic.up,
        totalDownloadBytes: totalTraffic.down,
      ),
      operation: _operation,
      userErrorMessage: _toUserFriendlyError(_lastError),
      providersState: providersState,
      profileApplyState: profileApplyState,
      rulesState: ruleStatsState,
      defaultModeState: _defaultModeState,
      devicePreferencesState: _devicePreferencesState,
      diagnostics: BackendDiagnosticsDetail(
        corePid: corePid,
        activeMixedPort: mixedPort,
        activeConfigPath: activeConfigPath,
        activeHomeDir: backend.activeHomeDir ?? isolatedConfig.homeDir,
        ruleCount: _rules.length,
        providerCount: _providers.length,
        coreMemoryRssMb: memory.rssMb,
        defaultRoutes: [
          for (final r in tunManager.defaultRoutes) r.summary,
        ],
        foreignProxyProcesses: tunManager.foreignProxyProcesses,
        rawLastError: LogRedactor.sanitizeError(_lastError),
      ),
    );
  }

  GlobeOutboundMode _toGlobeMode(MihomoMode m) => switch (m) {
    MihomoMode.rule => GlobeOutboundMode.rule,
    MihomoMode.global => GlobeOutboundMode.global,
    MihomoMode.direct => GlobeOutboundMode.direct,
  };

  void _safeNotify() {
    _stateRevision++;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _delayBatchGeneration++;
    _networkChangeGen++;
    _powerResumeGen++;
    _dnsNotifyTimer?.cancel();
    _dnsNotifyTimer = null;
    _networkChangeDebounceTimer?.cancel();
    _networkChangeDebounceTimer = null;
    _powerResumeDebounceTimer?.cancel();
    _powerResumeDebounceTimer = null;
    _stopPolling();
    unawaited(_logSub?.cancel());
    unawaited(_statusSub?.cancel());
    unawaited(_dnsSub?.cancel());
    unawaited(_androidVpnSub?.cancel());
    systemProxy.removeListener(_onNetworkSubStateChanged);
    tunManager.removeListener(_onNetworkSubStateChanged);
    nodeExitStore.removeListener(_onNodeExitStoreChanged);
    if (_ownsNodeExitStore) {
      nodeExitStore.dispose();
    }
    if (_ownsDesktopBridge) {
      unawaited(desktopBridge.dispose());
    }
    if (_ownsSystemProxy) {
      systemProxy.dispose();
    }
    if (_ownsTunManager) {
      tunManager.dispose();
    }
    if (_ownsTelemetry) {
      telemetry.dispose();
    }
    if (_ownsLogStore) {
      logStore.dispose();
    }
    super.dispose();
  }
}
