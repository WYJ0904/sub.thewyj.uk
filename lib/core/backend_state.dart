import 'package:flutter/foundation.dart';

import 'mihomo_models.dart';
import 'subscription_models.dart';
import 'windows_system_proxy.dart';

/// Explicit outcome state of the most recent user-initiated backend operation.
enum BackendOperationStatus {
  idle,
  inProgress,
  succeeded,
  failed,
  cancelled,
}

/// Domain category of the active or most recent backend operation.
enum BackendOperationKind {
  none,
  startCore,
  stopCore,
  applyProfile,
  switchMode,
  selectNode,
  testDelay,
  verifyExit,
  toggleSystemProxy,
  toggleTun,
  requestElevation,
  toggleAndroidVpn,
}

/// Structured user-facing operation status so the UI never has to parse raw
/// logs or internal exceptions to display feedback.
@immutable
class BackendOperationState {
  const BackendOperationState({
    this.kind = BackendOperationKind.none,
    this.status = BackendOperationStatus.idle,
    this.userMessage = '',
    this.errorCode = '',
    this.technicalDetail = '',
    this.updatedAt,
  });

  static const idle = BackendOperationState();

  final BackendOperationKind kind;
  final BackendOperationStatus status;
  final String userMessage;
  final String errorCode;
  final String technicalDetail;
  final DateTime? updatedAt;

  bool get isBusy => status == BackendOperationStatus.inProgress;
  bool get isFailed => status == BackendOperationStatus.failed;
  bool get isCancelled => status == BackendOperationStatus.cancelled;
  bool get isSucceeded => status == BackendOperationStatus.succeeded;

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'status': status.name,
    'userMessage': userMessage,
    'errorCode': errorCode,
    'technicalDetail': technicalDetail,
    'updatedAt': updatedAt?.toIso8601String() ?? '',
  };
}

/// Ownership classification of the OS system proxy.
enum SystemProxyOwner {
  none,
  meridian,
  external,
  unknown,
}

/// Real OS system proxy status exposed in the unified backend state contract.
@immutable
class BackendSystemProxyState {
  const BackendSystemProxyState({
    required this.supported,
    required this.enabled,
    required this.owner,
    required this.mode,
    this.serverAddress = '',
    this.hasConflict = false,
    this.conflictWarnings = const [],
    this.hasPendingRecovery = false,
  });

  final bool supported;
  final bool enabled;
  final SystemProxyOwner owner;
  final SystemProxyMode mode;
  final String serverAddress;
  final bool hasConflict;
  final List<String> conflictWarnings;
  final bool hasPendingRecovery;

  bool get appliedByMeridian => owner == SystemProxyOwner.meridian;

  Map<String, dynamic> toJson() => {
    'supported': supported,
    'enabled': enabled,
    'owner': owner.name,
    'mode': mode.name,
    'serverAddress': serverAddress,
    'hasConflict': hasConflict,
    'conflictWarnings': conflictWarnings,
    'hasPendingRecovery': hasPendingRecovery,
  };
}

/// Real Windows TUN / Android VPN status exposed to the UI.
@immutable
class BackendTunState {
  const BackendTunState({
    required this.supported,
    required this.enabled,
    required this.adapterUp,
    required this.deviceName,
    required this.stack,
    required this.isElevatedAdmin,
    required this.busy,
    this.requiresElevation = false,
    this.requiresTakeoverConfirmation = false,
    this.elevationPending = false,
    this.activeConflicts = const [],
    this.ignoredSystemAdapters = const [],
    this.lastError = '',
  });

  final bool supported;
  final bool enabled;
  final bool adapterUp;
  final String deviceName;
  final String stack;
  final bool isElevatedAdmin;
  final bool busy;
  final bool requiresElevation;
  final bool requiresTakeoverConfirmation;
  final bool elevationPending;
  final List<String> activeConflicts;
  final List<String> ignoredSystemAdapters;
  final String lastError;

  Map<String, dynamic> toJson() => {
    'supported': supported,
    'enabled': enabled,
    'adapterUp': adapterUp,
    'deviceName': deviceName,
    'stack': stack,
    'isElevatedAdmin': isElevatedAdmin,
    'busy': busy,
    'requiresElevation': requiresElevation,
    'requiresTakeoverConfirmation': requiresTakeoverConfirmation,
    'elevationPending': elevationPending,
    'activeConflicts': activeConflicts,
    'ignoredSystemAdapters': ignoredSystemAdapters,
    'lastError': lastError,
  };
}

/// Subscription summary without exposing any secret URL or credentials.
@immutable
class BackendSubscriptionSummary {
  const BackendSubscriptionSummary({
    required this.id,
    required this.name,
    required this.sourceType,
    required this.proxyCount,
    required this.groupCount,
    required this.ruleCount,
    required this.hasRealNodes,
    this.usedBytes,
    this.totalBytes,
    this.remainingBytes,
    this.expireAt,
    this.updatedAt,
    this.lastUpdateSucceeded = true,
    this.lastError = '',
  });

  final String id;
  final String name;
  final SubscriptionSourceType sourceType;
  final int proxyCount;
  final int groupCount;
  final int ruleCount;
  final bool hasRealNodes;
  final int? usedBytes;
  final int? totalBytes;
  final int? remainingBytes;
  final DateTime? expireAt;
  final DateTime? updatedAt;
  final bool lastUpdateSucceeded;
  final String lastError;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'sourceType': sourceType.name,
    'proxyCount': proxyCount,
    'groupCount': groupCount,
    'ruleCount': ruleCount,
    'hasRealNodes': hasRealNodes,
    'usedBytes': usedBytes,
    'totalBytes': totalBytes,
    'remainingBytes': remainingBytes,
    'expireAt': expireAt?.toIso8601String(),
    'updatedAt': updatedAt?.toIso8601String(),
    'lastUpdateSucceeded': lastUpdateSucceeded,
    'lastError': lastError,
  };
}

/// UI-safe verified egress summary for a single real leaf proxy node.
///
/// Intentionally exposes ONLY `nodeId`, `countryCode`, and UTC `verifiedAt`.
/// Raw/masked exit IPs, passwords, server addresses, and config fingerprints
/// MUST NEVER be placed in this contract object.
@immutable
class BackendVerifiedNodeExit {
  const BackendVerifiedNodeExit({
    required this.nodeId,
    required this.countryCode,
    required this.verifiedAt,
  });

  final String nodeId;
  final String countryCode;

  /// Always normalized to UTC; [toJson] emits an ISO-8601 UTC string ending in `Z`.
  final DateTime verifiedAt;

  Map<String, dynamic> toJson() => {
    'nodeId': nodeId,
    'countryCode': countryCode,
    'verifiedAt': verifiedAt.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BackendVerifiedNodeExit &&
          other.nodeId == nodeId &&
          other.countryCode == countryCode &&
          other.verifiedAt.toUtc() == verifiedAt.toUtc();

  @override
  int get hashCode =>
      Object.hash(nodeId, countryCode, verifiedAt.toUtc().microsecondsSinceEpoch);
}

/// Unified representation of a proxy node inside a group.
@immutable
class BackendProxyNodeSummary {
  const BackendProxyNodeSummary({
    required this.name,
    required this.type,
    required this.isGroup,
    required this.isSelected,
    this.providerName = '',
    this.delayState = ProxyDelayState.untested,
    this.delayMs,
    this.delayDetail = '',
    this.nodeId,
    this.verifiedExit,
  });

  final String name;
  final String type;
  final bool isGroup;
  final bool isSelected;
  final String providerName;
  final ProxyDelayState delayState;
  final int? delayMs;
  final String delayDetail;

  /// Opaque stable identifier populated ONLY when [verifiedExit] is non-null
  /// for a real leaf node with successful attribution evidence.
  /// Always equals `verifiedExit.nodeId`.
  final String? nodeId;

  /// Latest verified exit record for this leaf node, or `null` for groups,
  /// built-ins (`DIRECT`/`REJECT`), unknown lines, and unverified nodes.
  final BackendVerifiedNodeExit? verifiedExit;

  bool get isBuiltIn => name == 'DIRECT' || name == 'REJECT' || name == 'REJECT-DROP';

  Map<String, dynamic> toJson() => {
    'name': name,
    'type': type,
    'isGroup': isGroup,
    'isSelected': isSelected,
    'providerName': providerName,
    'delayState': delayState.name,
    'delayMs': delayMs,
    'delayDetail': delayDetail,
    'nodeId': nodeId,
    'verifiedExit': verifiedExit?.toJson(),
  };
}

/// Unified representation of a proxy group and its member nodes.
@immutable
class BackendProxyGroupSummary {
  const BackendProxyGroupSummary({
    required this.name,
    required this.type,
    required this.typeLabel,
    required this.isSelectable,
    required this.isAutoGroup,
    required this.hidden,
    required this.currentNode,
    required this.nodes,
  });

  final String name;
  final String type;
  final String typeLabel;
  final bool isSelectable;
  final bool isAutoGroup;
  final bool hidden;
  final String currentNode;
  final List<BackendProxyNodeSummary> nodes;

  int get realNodeCount => nodes.where((n) => !n.isBuiltIn && !n.isGroup).length;

  Map<String, dynamic> toJson() => {
    'name': name,
    'type': type,
    'typeLabel': typeLabel,
    'isSelectable': isSelectable,
    'isAutoGroup': isAutoGroup,
    'hidden': hidden,
    'currentNode': currentNode,
    'realNodeCount': realNodeCount,
    'nodes': [for (final n in nodes) n.toJson()],
  };
}

/// Verified egress IP & region status (strictly grounded in real probes).
@immutable
class BackendExitStatus {
  const BackendExitStatus({
    required this.verificationState,
    required this.displayIp,
    this.countryCode = '',
    this.city = '',
    this.isp = '',
    this.delayMs = 0,
    this.sourceHost = '',
    this.chains = const [],
  });

  final String verificationState;
  final String displayIp;
  final String countryCode;
  final String city;
  final String isp;
  final int delayMs;
  final String sourceHost;
  final List<String> chains;

  bool get isVerified => verificationState == 'verified';

  Map<String, dynamic> toJson() => {
    'verificationState': verificationState,
    'displayIp': displayIp,
    'countryCode': countryCode,
    'city': city,
    'isp': isp,
    'delayMs': delayMs,
    'sourceHost': sourceHost,
    'chains': chains,
  };
}

/// Traffic speed & cumulative counters (real core metrics only).
@immutable
class BackendTrafficSummary {
  const BackendTrafficSummary({
    required this.uploadBytesPerSec,
    required this.downloadBytesPerSec,
    required this.totalUploadBytes,
    required this.totalDownloadBytes,
  });

  final int uploadBytesPerSec;
  final int downloadBytesPerSec;
  final int totalUploadBytes;
  final int totalDownloadBytes;

  Map<String, dynamic> toJson() => {
    'uploadBytesPerSec': uploadBytesPerSec,
    'downloadBytesPerSec': downloadBytesPerSec,
    'totalUploadBytes': totalUploadBytes,
    'totalDownloadBytes': totalDownloadBytes,
  };
}

/// Advanced diagnostic details separated cleanly from ordinary user state.
@immutable
class BackendDiagnosticsDetail {
  const BackendDiagnosticsDetail({
    this.corePid,
    this.activeMixedPort = 0,
    this.activeConfigPath = '',
    this.activeHomeDir = '',
    this.ruleCount = 0,
    this.providerCount = 0,
    this.coreMemoryRssMb = 0,
    this.defaultRoutes = const [],
    this.foreignProxyProcesses = const [],
    this.rawLastError = '',
  });

  final int? corePid;
  final int activeMixedPort;
  final String activeConfigPath;
  final String activeHomeDir;
  final int ruleCount;
  final int providerCount;
  final double coreMemoryRssMb;
  final List<String> defaultRoutes;
  final List<String> foreignProxyProcesses;
  final String rawLastError;

  Map<String, dynamic> toJson() => {
    'corePid': corePid,
    'activeMixedPort': activeMixedPort,
    'activeConfigPath': activeConfigPath,
    'activeHomeDir': activeHomeDir,
    'ruleCount': ruleCount,
    'providerCount': providerCount,
    'coreMemoryRssMb': coreMemoryRssMb,
    'defaultRoutes': defaultRoutes,
    'foreignProxyProcesses': foreignProxyProcesses,
    'rawLastError': rawLastError,
  };
}

/// Load stage of the external providers list (`provider.list`).
/// Distinguishes uninitialized, loading, non-empty loaded, confirmed empty,
/// and failed refresh (while preserving the last successful list).
enum ProviderLoadStage {
  idle,
  loading,
  loaded,
  empty,
  failed,
}

/// Lifecycle state of an individual provider health-check task.
enum ProviderHealthCheckStatus {
  idle,
  running,
  completed,
  empty,
  cancelled,
  failed,
}

/// Per-task, per-provider health check result isolated from shared batch progress.
@immutable
class BackendProviderHealthCheckResult {
  const BackendProviderHealthCheckResult({
    required this.taskId,
    required this.providerId,
    required this.providerName,
    required this.status,
    required this.availableCount,
    required this.failedCount,
    required this.completedCount,
    required this.totalCount,
    this.message = '',
    required this.updatedAt,
  });

  final String taskId;
  final String providerId;
  final String providerName;
  final ProviderHealthCheckStatus status;
  final int availableCount;
  final int failedCount;
  final int completedCount;
  final int totalCount;
  final String message;

  /// Always normalized to UTC; [toJson] emits ISO-8601 UTC ending with `Z`.
  final DateTime updatedAt;

  Map<String, dynamic> toJson() => {
    'taskId': taskId,
    'providerId': providerId,
    'providerName': providerName,
    'status': status.name,
    'availableCount': availableCount,
    'failedCount': failedCount,
    'completedCount': completedCount,
    'totalCount': totalCount,
    'message': message,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}

/// Type-qualified summary of a single external provider (`proxy` or `rule`).
@immutable
class BackendProviderSummary {
  const BackendProviderSummary({
    required this.providerId,
    required this.name,
    required this.type,
    required this.kind,
    required this.vehicleType,
    required this.count,
    this.updateAt,
    this.isUpdating = false,
    this.lastError = '',
    this.hasNameCollision = false,
    this.isShadowedByCoreNameCollision = false,
    this.healthCheck,
  });

  /// Stable type-qualified ID (`proxy:<name>` / `rule:<name>`).
  final String providerId;
  final String name;
  final String type;
  final String kind;
  final String vehicleType;
  final int count;
  final DateTime? updateAt;
  final bool isUpdating;
  final String lastError;

  /// True when another provider of a different type shares the same [name].
  final bool hasNameCollision;

  /// True when the locked Go core IPC (`lookupExternalProvider`) shadows this
  /// `proxy-provider` behind a same-named `rule-provider`.
  final bool isShadowedByCoreNameCollision;

  final BackendProviderHealthCheckResult? healthCheck;

  Map<String, dynamic> toJson() => {
    'providerId': providerId,
    'name': name,
    'type': type,
    'kind': kind,
    'vehicleType': vehicleType,
    'count': count,
    'updateAt': updateAt?.toUtc().toIso8601String(),
    'isUpdating': isUpdating,
    'lastError': lastError,
    'hasNameCollision': hasNameCollision,
    'isShadowedByCoreNameCollision': isShadowedByCoreNameCollision,
    'healthCheck': healthCheck?.toJson(),
  };
}

/// Outcome status of applying a subscription profile configuration to the core.
enum ProfileApplyStatus {
  idle,
  applying,
  applied,
  failed,
}

/// Per-profile latest core application result so unrelated subsequent
/// operations (`setOutboundMode`, `selectNode`, delay tests, etc.) never erase
/// whether a specific profile succeeded or failed when applied to the core.
@immutable
class BackendProfileApplyResult {
  const BackendProfileApplyResult({
    required this.profileId,
    required this.status,
    this.appliedProfileId,
    this.appliedRevision = 0,
    this.error = '',
    this.errorCode = '',
    required this.updatedAt,
  });

  final String profileId;
  final ProfileApplyStatus status;
  final String? appliedProfileId;
  final int appliedRevision;
  final String error;
  final String errorCode;

  /// Always normalized to UTC; [toJson] emits ISO-8601 UTC ending with `Z`.
  final DateTime updatedAt;

  Map<String, dynamic> toJson() => {
    'profileId': profileId,
    'status': status.name,
    'appliedProfileId': appliedProfileId,
    'appliedRevision': appliedRevision,
    'error': error,
    'errorCode': errorCode,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}

/// Persistent distinction between the user-selected subscription profile and
/// the profile configuration ACTUALLY applied inside the running core.
@immutable
class BackendProfileApplyState {
  const BackendProfileApplyState({
    this.selectedProfileId = '',
    this.appliedProfileId,
    this.appliedRevision = 0,
    this.appliedYamlPath = '',
    this.status = ProfileApplyStatus.idle,
    this.lastAttemptProfileId,
    this.lastError = '',
    this.errorCode = '',
    this.updatedAt,
    this.resultsByProfile = const {},
  });

  static const idle = BackendProfileApplyState();

  /// Currently selected subscription ID (`ProfileManager.activeProfileId`).
  final String selectedProfileId;

  /// Subscription ID whose YAML is ACTUALLY loaded in the running core, or
  /// `null` when the core is stopped or no profile config has been applied.
  final String? appliedProfileId;

  /// Monotonic counter incremented only when a core start/apply succeeds.
  final int appliedRevision;

  /// YAML file path currently loaded inside the running core (empty if stopped).
  final String appliedYamlPath;

  final ProfileApplyStatus status;

  /// Profile targeted by the latest apply attempt (even if it failed).
  final String? lastAttemptProfileId;

  /// Sanitized user-readable error of the latest failed apply attempt.
  final String lastError;
  final String errorCode;

  /// Always normalized to UTC; [toJson] emits ISO-8601 UTC ending with `Z`.
  final DateTime? updatedAt;

  /// Per-profile latest apply result preserved across unrelated operations.
  final Map<String, BackendProfileApplyResult> resultsByProfile;

  /// True when a core is running a different profile than the selected one.
  bool get hasPendingMismatch =>
      selectedProfileId.isNotEmpty &&
      appliedProfileId != null &&
      appliedProfileId != selectedProfileId;

  Map<String, dynamic> toJson() => {
    'selectedProfileId': selectedProfileId,
    'appliedProfileId': appliedProfileId,
    'appliedRevision': appliedRevision,
    'appliedYamlPath': appliedYamlPath,
    'status': status.name,
    'lastAttemptProfileId': lastAttemptProfileId,
    'lastError': lastError,
    'errorCode': errorCode,
    'hasPendingMismatch': hasPendingMismatch,
    'updatedAt': updatedAt?.toUtc().toIso8601String(),
    'resultsByProfile': {
      for (final entry in resultsByProfile.entries)
        entry.key: entry.value.toJson(),
    },
  };
}

/// Read-only unified status of external providers list refresh & per-provider health checks.
@immutable
class BackendProvidersState {
  const BackendProvidersState({
    this.loadStage = ProviderLoadStage.idle,
    this.lastRefreshSucceeded,
    this.lastError = '',
    this.lastLoadedAt,
    this.items = const [],
    this.updatingProviderIds = const [],
    this.providerErrorsById = const {},
    this.collidingNames = const [],
    this.coreNote = '',
  });

  static const idle = BackendProvidersState();

  final ProviderLoadStage loadStage;
  final bool? lastRefreshSucceeded;
  final String lastError;
  final DateTime? lastLoadedAt;
  final List<BackendProviderSummary> items;
  final List<String> updatingProviderIds;
  final Map<String, String> providerErrorsById;
  final List<String> collidingNames;
  final String coreNote;

  Map<String, dynamic> toJson() => {
    'loadStage': loadStage.name,
    'lastRefreshSucceeded': lastRefreshSucceeded,
    'lastError': lastError,
    'lastLoadedAt': lastLoadedAt?.toUtc().toIso8601String(),
    'items': [for (final item in items) item.toJson()],
    'updatingProviderIds': updatingProviderIds,
    'providerErrorsById': providerErrorsById,
    'collidingNames': collidingNames,
    'coreNote': coreNote,
  };
}

/// Read-only rule entry with stable revision-scoped identity and nullable
/// unique-connection hit statistics (`null` = no data, `0` = real zero hits).
@immutable
class BackendRuleSummary {
  const BackendRuleSummary({
    required this.ruleId,
    required this.index,
    required this.type,
    required this.payload,
    required this.proxy,
    required this.configRevision,
    this.hitCount,
    this.occurrenceOrdinal = 0,
    this.isShadowedDuplicate = false,
    this.statsPeriodStart,
    this.statsPeriodEnd,
  });

  final String ruleId;

  /// 0-based Mihomo matching priority index (invariant under UI display sorts).
  final int index;
  final String type;
  final String payload;
  final String proxy;
  final int configRevision;

  /// `null` when core stopped, unsampled, or duplicate-shadowed;
  /// `0` when sampled with genuinely zero matches; `>0` unique connections.
  final int? hitCount;
  final int occurrenceOrdinal;
  final bool isShadowedDuplicate;

  /// Always normalized to UTC; [toJson] emits ISO-8601 UTC ending in `Z`.
  final DateTime? statsPeriodStart;
  final DateTime? statsPeriodEnd;

  bool get hasHitData => hitCount != null;

  Map<String, dynamic> toJson() => {
    'ruleId': ruleId,
    'index': index,
    'type': type,
    'payload': payload,
    'proxy': proxy,
    'configRevision': configRevision,
    'hitCount': hitCount,
    'hasHitData': hasHitData,
    'occurrenceOrdinal': occurrenceOrdinal,
    'isShadowedDuplicate': isShadowedDuplicate,
    'statsPeriodStart': statsPeriodStart?.toUtc().toIso8601String(),
    'statsPeriodEnd': statsPeriodEnd?.toUtc().toIso8601String(),
  };
}

/// Unified per-revision rule hit statistics container exposed on `backendState`.
@immutable
class BackendRuleStatsState {
  const BackendRuleStatsState({
    this.configRevision = 0,
    this.statsAvailable = false,
    this.statsPeriodStart,
    this.statsPeriodEnd,
    this.uniqueConnectionCount = 0,
    this.unattributedConnectionCount = 0,
    this.truncated = false,
    this.items = const [],
  });

  static const empty = BackendRuleStatsState();

  final int configRevision;
  final bool statsAvailable;

  /// Always normalized to UTC; [toJson] emits ISO-8601 UTC ending in `Z`.
  final DateTime? statsPeriodStart;
  final DateTime? statsPeriodEnd;

  final int uniqueConnectionCount;
  final int unattributedConnectionCount;
  final bool truncated;

  /// Rules in exact Mihomo matching priority order (`0..N-1`).
  final List<BackendRuleSummary> items;

  Map<String, dynamic> toJson() => {
    'configRevision': configRevision,
    'statsAvailable': statsAvailable,
    'statsPeriodStart': statsPeriodStart?.toUtc().toIso8601String(),
    'statsPeriodEnd': statsPeriodEnd?.toUtc().toIso8601String(),
    'uniqueConnectionCount': uniqueConnectionCount,
    'unattributedConnectionCount': unattributedConnectionCount,
    'truncated': truncated,
    'items': [for (final item in items) item.toJson()],
  };
}

/// P21-1: Source that actually determined the startup outbound mode.
///
/// Precedence (highest -> lowest):
/// 1. [elevationIntent] (`--admin-restart-for-tun` one-shot `PendingTunIntent`)
/// 2. [launchArg] (explicit startup mode override parameter)
/// 3. [lastSession] (persisted `runtime_session.json` when present)
/// 4. [defaultPreference] (`SettingsHub` `defaultMode` preference)
/// 5. [fallback] (built-in `MihomoMode.rule`)
///
/// Subscription YAML `mode:` is always overridden by the active session mode
/// and never dictates startup mode.
enum StartupModeSource {
  fallback,
  defaultPreference,
  lastSession,
  launchArg,
  elevationIntent,
}

/// P21-1: Observable feedback explaining whether `defaultMode` was adopted on
/// startup without changing the live network when the preference is edited.
@immutable
class BackendDefaultModeState {
  const BackendDefaultModeState({
    this.configuredDefaultMode,
    this.startupAppliedMode,
    this.startupSource = StartupModeSource.fallback,
    this.adoptedOnStartup = false,
    this.reason = '',
    this.evaluatedAt,
  });

  static const initial = BackendDefaultModeState();

  /// Currently saved `defaultMode` preference (`null` when not yet supplied).
  final MihomoMode? configuredDefaultMode;

  /// Effective outbound mode resolved during startup (`null` before evaluation).
  final MihomoMode? startupAppliedMode;

  /// Which source actually won at startup.
  final StartupModeSource startupSource;

  /// `true` only when `defaultMode` itself was adopted on startup.
  final bool adoptedOnStartup;

  /// Concise, user-safe explanation of why `defaultMode` was or was not adopted.
  final String reason;

  /// Always normalized to UTC; [toJson] emits ISO-8601 UTC ending in `Z`.
  final DateTime? evaluatedAt;

  BackendDefaultModeState copyWith({
    MihomoMode? configuredDefaultMode,
    bool clearConfiguredDefaultMode = false,
    MihomoMode? startupAppliedMode,
    StartupModeSource? startupSource,
    bool? adoptedOnStartup,
    String? reason,
    DateTime? evaluatedAt,
  }) {
    return BackendDefaultModeState(
      configuredDefaultMode: clearConfiguredDefaultMode
          ? null
          : (configuredDefaultMode ?? this.configuredDefaultMode),
      startupAppliedMode: startupAppliedMode ?? this.startupAppliedMode,
      startupSource: startupSource ?? this.startupSource,
      adoptedOnStartup: adoptedOnStartup ?? this.adoptedOnStartup,
      reason: reason ?? this.reason,
      evaluatedAt: evaluatedAt ?? this.evaluatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'configuredDefaultMode': configuredDefaultMode?.apiValue,
    'startupAppliedMode': startupAppliedMode?.apiValue,
    'startupSource': startupSource.name,
    'adoptedOnStartup': adoptedOnStartup,
    'reason': reason,
    'evaluatedAt': evaluatedAt?.toUtc().toIso8601String(),
  };
}

/// P22-1: Platform capability classification for a device-local preference.
enum DevicePrefCapability {
  supported,
  unsupported,
  requiresPermission,
  sessionOnly,
}

/// P22-1: Real platform application status for a device-local preference.
enum DevicePrefApplyStatus {
  idle,
  applied,
  pendingRestart,
  awaitingPermission,
  unsupported,
  failed,
}

/// P22-1: Three-state Windows close behavior coordinated with `setCloseToTray`.
enum ClosePolicy {
  ask('ask', '询问'),
  tray('tray', '最小化到托盘'),
  exit('exit', '退出');

  const ClosePolicy(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static ClosePolicy? tryParse(String? raw) {
    if (raw == null) return null;
    return switch (raw.trim().toLowerCase()) {
      'ask' => ClosePolicy.ask,
      'tray' => ClosePolicy.tray,
      'exit' => ClosePolicy.exit,
      _ => null,
    };
  }
}

/// P22-1: Real observed state, capability, and apply outcome for a single
/// device preference key. Never fabricates `applied` when a native channel is
/// unavailable or a permission has not been granted.
@immutable
class BackendDevicePrefItem {
  const BackendDevicePrefItem({
    required this.key,
    this.capability = DevicePrefCapability.unsupported,
    this.desiredValue,
    this.actualValue,
    this.permissionGranted,
    this.status = DevicePrefApplyStatus.idle,
    this.errorCode = '',
    this.message = '',
    this.updatedAt,
  });

  final String key;
  final DevicePrefCapability capability;
  final Object? desiredValue;
  final Object? actualValue;
  final bool? permissionGranted;
  final DevicePrefApplyStatus status;
  final String errorCode;
  final String message;

  /// Always normalized to UTC; [toJson] emits ISO-8601 UTC ending in `Z`.
  final DateTime? updatedAt;

  BackendDevicePrefItem copyWith({
    DevicePrefCapability? capability,
    Object? desiredValue,
    Object? actualValue,
    bool clearActualValue = false,
    bool? permissionGranted,
    bool clearPermissionGranted = false,
    DevicePrefApplyStatus? status,
    String? errorCode,
    String? message,
    DateTime? updatedAt,
  }) {
    return BackendDevicePrefItem(
      key: key,
      capability: capability ?? this.capability,
      desiredValue: desiredValue ?? this.desiredValue,
      actualValue: clearActualValue ? null : (actualValue ?? this.actualValue),
      permissionGranted: clearPermissionGranted
          ? null
          : (permissionGranted ?? this.permissionGranted),
      status: status ?? this.status,
      errorCode: errorCode ?? this.errorCode,
      message: message ?? this.message,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'key': key,
    'capability': capability.name,
    'desiredValue': desiredValue,
    'actualValue': actualValue,
    'permissionGranted': permissionGranted,
    'status': status.name,
    'errorCode': errorCode,
    'message': message,
    'updatedAt': updatedAt?.toUtc().toIso8601String(),
  };
}

/// P22-1: Unified observable status for Windows (`launch`, `minimized`, `tray`,
/// `onClose`) and Android (`notify`, `speedNotification`, `hideRecents`) device
/// preferences.
@immutable
class BackendDevicePreferencesState {
  const BackendDevicePreferencesState({
    this.launch = const BackendDevicePrefItem(key: 'launch'),
    this.minimized = const BackendDevicePrefItem(key: 'minimized'),
    this.tray = const BackendDevicePrefItem(key: 'tray'),
    this.onClose = const BackendDevicePrefItem(key: 'onClose'),
    this.notify = const BackendDevicePrefItem(key: 'notify'),
    this.speedNotification = const BackendDevicePrefItem(key: 'speedNotification'),
    this.hideRecents = const BackendDevicePrefItem(key: 'hideRecents'),
    this.closePolicy = ClosePolicy.ask,
    this.closeToTrayEffective = false,
    this.pendingClosePrompt = false,
  });

  static const initial = BackendDevicePreferencesState();

  final BackendDevicePrefItem launch;
  final BackendDevicePrefItem minimized;
  final BackendDevicePrefItem tray;
  final BackendDevicePrefItem onClose;
  final BackendDevicePrefItem notify;
  final BackendDevicePrefItem speedNotification;
  final BackendDevicePrefItem hideRecents;

  /// Effective three-state close policy (`ask` / `tray` / `exit`).
  final ClosePolicy closePolicy;

  /// Effective boolean passed to the native Windows runner `setCloseToTray`.
  /// Strictly `true` only when `closePolicy == ClosePolicy.tray` and the tray
  /// icon is actually created on Windows.
  final bool closeToTrayEffective;

  /// Set `true` when the user clicks window close (`X`) while
  /// `closePolicy == ClosePolicy.ask`, leaving the window open until resolved.
  final bool pendingClosePrompt;

  Map<String, BackendDevicePrefItem> get byKey => {
    'launch': launch,
    'minimized': minimized,
    'tray': tray,
    'onClose': onClose,
    'notify': notify,
    'speedNotification': speedNotification,
    'hideRecents': hideRecents,
  };

  BackendDevicePrefItem? itemFor(String key) => byKey[key];

  BackendDevicePreferencesState copyWith({
    BackendDevicePrefItem? launch,
    BackendDevicePrefItem? minimized,
    BackendDevicePrefItem? tray,
    BackendDevicePrefItem? onClose,
    BackendDevicePrefItem? notify,
    BackendDevicePrefItem? speedNotification,
    BackendDevicePrefItem? hideRecents,
    ClosePolicy? closePolicy,
    bool? closeToTrayEffective,
    bool? pendingClosePrompt,
  }) {
    return BackendDevicePreferencesState(
      launch: launch ?? this.launch,
      minimized: minimized ?? this.minimized,
      tray: tray ?? this.tray,
      onClose: onClose ?? this.onClose,
      notify: notify ?? this.notify,
      speedNotification: speedNotification ?? this.speedNotification,
      hideRecents: hideRecents ?? this.hideRecents,
      closePolicy: closePolicy ?? this.closePolicy,
      closeToTrayEffective: closeToTrayEffective ?? this.closeToTrayEffective,
      pendingClosePrompt: pendingClosePrompt ?? this.pendingClosePrompt,
    );
  }

  Map<String, dynamic> toJson() => {
    'closePolicy': closePolicy.storageValue,
    'closeToTrayEffective': closeToTrayEffective,
    'pendingClosePrompt': pendingClosePrompt,
    'items': {
      for (final entry in byKey.entries) entry.key: entry.value.toJson(),
    },
  };
}

/// Unified, immutable, log-free backend state snapshot for the frontend layer.
///
/// The frontend SHOULD consume this contract rather than parsing raw logs or
/// inspecting internal platform flags.
@immutable
class BackendStateSnapshot {
  const BackendStateSnapshot({
    required this.contractVersion,
    required this.coreLifecycle,
    required this.coreRunning,
    required this.outboundMode,
    required this.systemProxy,
    required this.tun,
    required this.androidVpnRunning,
    required this.androidVpnStateLabel,
    required this.activeSubscription,
    required this.groups,
    required this.selectedGroupName,
    required this.selectedNodeName,
    required this.nodeDelays,
    required this.exit,
    required this.traffic,
    required this.operation,
    required this.userErrorMessage,
    required this.diagnostics,
    this.providersState = BackendProvidersState.idle,
    this.profileApplyState = BackendProfileApplyState.idle,
    this.rulesState = BackendRuleStatsState.empty,
    this.defaultModeState = BackendDefaultModeState.initial,
    this.devicePreferencesState = BackendDevicePreferencesState.initial,
  });

  static const int currentContractVersion = 1;

  final int contractVersion;
  final CoreLifecycleStatus coreLifecycle;
  final bool coreRunning;
  final MihomoMode outboundMode;
  final BackendSystemProxyState systemProxy;
  final BackendTunState tun;
  final bool androidVpnRunning;
  final String androidVpnStateLabel;
  final BackendSubscriptionSummary? activeSubscription;
  final List<BackendProxyGroupSummary> groups;
  final String selectedGroupName;
  final String selectedNodeName;
  final Map<String, ProxyDelayResult> nodeDelays;
  final BackendExitStatus exit;
  final BackendTrafficSummary traffic;
  final BackendOperationState operation;
  final String userErrorMessage;
  final BackendDiagnosticsDetail diagnostics;
  final BackendProvidersState providersState;
  final BackendProfileApplyState profileApplyState;
  final BackendRuleStatsState rulesState;
  final BackendDefaultModeState defaultModeState;
  final BackendDevicePreferencesState devicePreferencesState;

  /// Convenience getter for the currently selected subscription ID.
  String get selectedProfileId => profileApplyState.selectedProfileId;

  /// Convenience getter for the subscription ID actually applied in the core.
  String? get appliedProfileId => profileApplyState.appliedProfileId;

  /// True when at least one non-built-in proxy node is loaded in the running core.
  bool get hasLoadedRealNodes => groups.any((g) => g.realNodeCount > 0);

  Map<String, dynamic> toJson() => {
    'contractVersion': contractVersion,
    'coreLifecycle': coreLifecycle.name,
    'coreRunning': coreRunning,
    'outboundMode': outboundMode.apiValue,
    'systemProxy': systemProxy.toJson(),
    'tun': tun.toJson(),
    'androidVpnRunning': androidVpnRunning,
    'androidVpnStateLabel': androidVpnStateLabel,
    'activeSubscription': activeSubscription?.toJson(),
    'hasLoadedRealNodes': hasLoadedRealNodes,
    'groups': [for (final g in groups) g.toJson()],
    'selectedGroupName': selectedGroupName,
    'selectedNodeName': selectedNodeName,
    'exit': exit.toJson(),
    'traffic': traffic.toJson(),
    'operation': operation.toJson(),
    'userErrorMessage': userErrorMessage,
    'diagnostics': diagnostics.toJson(),
    'providersState': providersState.toJson(),
    'profileApplyState': profileApplyState.toJson(),
    'rulesState': rulesState.toJson(),
    'defaultModeState': defaultModeState.toJson(),
    'devicePreferencesState': devicePreferencesState.toJson(),
  };
}
