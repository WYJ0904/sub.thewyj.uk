import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'backend_state.dart';
import 'core_session_controller.dart';
import 'log_redactor.dart';
import 'mihomo_backend.dart';
import 'node_exit_store.dart';
import 'script_sandbox.dart';
import 'secure_credential_store.dart';
import 'share_link_codec.dart';
import 'subscription_models.dart';
import 'substore_engine.dart';
import 'yaml_config_engine.dart';

/// Protection state for persisted workshop secrets (`P32-1`, `contractVersion = 1`).
enum SecretProtectionStatus {
  none,
  protected,
  unavailable,
  migrationFailed,
}

/// Write outcome of a persisted workshop section (`P32-1`).
enum WorkshopPersistenceStatus {
  idle,
  saved,
  failed,
}

/// Observable persistence state for one workshop data store (`P32-1`).
@immutable
class WorkshopPersistenceEntry {
  const WorkshopPersistenceEntry({
    this.status = WorkshopPersistenceStatus.idle,
    this.hasSecret = false,
    this.secretCount = 0,
    this.secretProtection = SecretProtectionStatus.none,
    this.migrationAttempted = false,
    this.migrationSucceeded = true,
    this.retainedPreviousState = false,
    this.lastSavedAt,
    this.lastError = '',
    this.errorCode = '',
  });

  final WorkshopPersistenceStatus status;
  final bool hasSecret;
  final int secretCount;
  final SecretProtectionStatus secretProtection;
  final bool migrationAttempted;
  final bool migrationSucceeded;
  final bool retainedPreviousState;
  final DateTime? lastSavedAt;
  final String lastError;
  final String errorCode;

  Map<String, dynamic> toJson() => {
    'status': status.name,
    'hasSecret': hasSecret,
    'secretCount': secretCount,
    'secretProtection': secretProtection.name,
    'migrationAttempted': migrationAttempted,
    'migrationSucceeded': migrationSucceeded,
    'retainedPreviousState': retainedPreviousState,
    if (lastSavedAt != null) 'lastSavedAt': lastSavedAt!.toUtc().toIso8601String(),
    'lastError': lastError,
    'errorCode': errorCode,
  };
}

/// Combined workshop persistence and secret-protection status (`P32-1`).
@immutable
class WorkshopPersistenceState {
  const WorkshopPersistenceState({
    this.remoteSubStore = const WorkshopPersistenceEntry(),
    this.recipes = const WorkshopPersistenceEntry(),
    this.secretBackendLabel = '',
    this.osProtectionAvailable = false,
  });

  final WorkshopPersistenceEntry remoteSubStore;
  final WorkshopPersistenceEntry recipes;
  final String secretBackendLabel;
  final bool osProtectionAvailable;

  bool get lastWriteFailed =>
      remoteSubStore.status == WorkshopPersistenceStatus.failed ||
      recipes.status == WorkshopPersistenceStatus.failed;

  Map<String, dynamic> toJson() => {
    'remoteSubStore': remoteSubStore.toJson(),
    'recipes': recipes.toJson(),
    'secretBackendLabel': secretBackendLabel,
    'osProtectionAvailable': osProtectionAvailable,
    'lastWriteFailed': lastWriteFailed,
  };
}

/// Outcome of an atomic JS script trust/revoke request (Codex B #1).
@immutable
class ScriptTrustResult {
  const ScriptTrustResult({
    required this.success,
    required this.overrideId,
    required this.trusted,
    this.actualSha256 = '',
    this.expectedSha256 = '',
    this.trustedSha256 = '',
    this.errorCode = '',
    this.message = '',
  });

  final bool success;
  final String overrideId;
  final bool trusted;
  final String actualSha256;
  final String expectedSha256;
  final String trustedSha256;
  final String errorCode;
  final String message;

  Map<String, dynamic> toJson() => {
    'success': success,
    'overrideId': overrideId,
    'trusted': trusted,
    'actualSha256': actualSha256,
    'expectedSha256': expectedSha256,
    'trustedSha256': trustedSha256,
    'errorCode': errorCode,
    'message': message,
  };
}

/// Snapshot of profile + override versions for optimistic concurrency (Codex B #3).
@immutable
class ConfigVersionToken {
  const ConfigVersionToken({
    required this.profileId,
    required this.profileRevision,
    required this.sourceSha256,
    required this.overrideRevision,
    required this.overrideSetSha256,
    required this.capturedAt,
  });

  final String profileId;
  final int profileRevision;
  final String sourceSha256;
  final int overrideRevision;
  final String overrideSetSha256;
  final DateTime capturedAt;

  Map<String, dynamic> toJson() => {
    'profileId': profileId,
    'profileRevision': profileRevision,
    'sourceSha256': sourceSha256,
    'overrideRevision': overrideRevision,
    'overrideSetSha256': overrideSetSha256,
    'capturedAt': capturedAt.toUtc().toIso8601String(),
  };
}

/// Independent backup stage outcome (Codex B #4).
enum BackupStageStatus {
  skipped,
  succeeded,
  failed,
  sourceMissing,
}

/// Independent validation stage outcome (Codex B #4).
enum ValidationStageStatus {
  skipped,
  passed,
  failed,
}

/// Independent apply stage outcome (Codex B #4).
enum ApplyStageStatus {
  notAttempted,
  succeeded,
  failed,
  blockedByConflict,
  blockedByValidation,
  blockedByBackup,
  coreNotRunning,
}

/// Explicit backup creation result separating missing source vs write failure.
@immutable
class BackupCreateResult {
  const BackupCreateResult({
    required this.status,
    this.entry,
    this.errorCode = '',
    this.errorMessage = '',
  });

  final BackupStageStatus status;
  final ConfigBackupEntry? entry;
  final String errorCode;
  final String errorMessage;

  bool get succeeded => status == BackupStageStatus.succeeded && entry != null;
}

/// Detailed multi-stage result for config save / compiled apply (Codex B #3, #4).
@immutable
class ConfigApplyDetailedResult {
  const ConfigApplyDetailedResult({
    required this.success,
    required this.profileId,
    required this.isFirstApply,
    required this.backupStatus,
    required this.validationStatus,
    required this.applyStatus,
    required this.rollbackStatus,
    required this.message,
    required this.completedAt,
    this.backupId = '',
    this.backupError = '',
    this.validationError = '',
    this.applyError = '',
    this.rollbackDetail = '',
    this.conflictDetected = false,
    this.retryable = false,
    this.errorCode = '',
  });

  final bool success;
  final String profileId;
  final bool isFirstApply;
  final BackupStageStatus backupStatus;
  final String backupId;
  final String backupError;
  final ValidationStageStatus validationStatus;
  final String validationError;
  final ApplyStageStatus applyStatus;
  final String applyError;
  final ConfigRollbackStatus rollbackStatus;
  final String rollbackDetail;
  final bool conflictDetected;
  final bool retryable;
  final String errorCode;
  final String message;
  final DateTime completedAt;

  Map<String, dynamic> toJson() => {
    'success': success,
    'profileId': profileId,
    'isFirstApply': isFirstApply,
    'backupStatus': backupStatus.name,
    'backupId': backupId,
    'backupError': backupError,
    'validationStatus': validationStatus.name,
    'validationError': validationError,
    'applyStatus': applyStatus.name,
    'applyError': applyError,
    'rollbackStatus': rollbackStatus.name,
    'rollbackDetail': rollbackDetail,
    'conflictDetected': conflictDetected,
    'retryable': retryable,
    'errorCode': errorCode,
    'message': message,
    'completedAt': completedAt.toUtc().toIso8601String(),
  };
}

/// Status of single-read integrity-verified backup restoration (Codex B #2).
enum BackupRestoreStatus {
  restored,
  notFound,
  fileMissing,
  hashMismatch,
  validationFailed,
  backupFailed,
  applyFailed,
  rollbackSucceeded,
  rollbackFailed,
  versionConflict,
}

/// Detailed result of `restoreBackupVerified` (Codex B #2).
@immutable
class BackupRestoreResult {
  const BackupRestoreResult({
    required this.success,
    required this.status,
    required this.backupId,
    required this.profileId,
    required this.integrityVerified,
    required this.message,
    this.expectedSha256 = '',
    this.actualSha256 = '',
    this.byteLength = 0,
    this.preRestoreBackupId = '',
    this.applyDetail,
    this.errorCode = '',
  });

  final bool success;
  final BackupRestoreStatus status;
  final String backupId;
  final String profileId;
  final bool integrityVerified;
  final String expectedSha256;
  final String actualSha256;
  final int byteLength;
  final String preRestoreBackupId;
  final ConfigApplyDetailedResult? applyDetail;
  final String errorCode;
  final String message;

  Map<String, dynamic> toJson() => {
    'success': success,
    'status': status.name,
    'backupId': backupId,
    'profileId': profileId,
    'integrityVerified': integrityVerified,
    'expectedSha256': expectedSha256,
    'actualSha256': actualSha256,
    'byteLength': byteLength,
    'preRestoreBackupId': preRestoreBackupId,
    'applyDetail': applyDetail?.toJson(),
    'errorCode': errorCode,
    'message': message,
  };
}

/// Compiled result preview before applying changes to the running core.
@immutable
class CompiledProfileResult {
  const CompiledProfileResult({
    required this.profileId,
    required this.baseYaml,
    required this.compiledYaml,
    required this.validation,
    required this.diff,
    this.appliedOverrides = const [],
    this.skippedUntrustedScripts = const [],
    this.scriptLogs = const [],
    this.errors = const [],
    this.sourceRevision = 0,
    this.sourceSha256 = '',
    this.overrideRevision = 0,
    this.overrideSetSha256 = '',
    this.versionToken,
  });

  final String profileId;
  final String baseYaml;
  final String compiledYaml;
  final YamlValidationResult validation;
  final ConfigDiffSummary diff;
  final List<String> appliedOverrides;
  final List<String> skippedUntrustedScripts;
  final List<String> scriptLogs;
  final List<String> errors;
  final int sourceRevision;
  final String sourceSha256;
  final int overrideRevision;
  final String overrideSetSha256;
  final ConfigVersionToken? versionToken;

  bool get canApply => validation.isValid && errors.isEmpty;
}

/// Real subscription, config editor, override, backup/rollback, GeoX resource,
/// and Sub-Store recipe manager.
///
/// Guarantees:
/// - Zero mock subscriptions, zero hardcoded subscription URLs (`sub.thewyj.uk`
///   is NEVER embedded or contacted).
/// - Never reads Clash Party private configuration directories.
/// - Atomic updates: network timeouts, HTTP errors, empty bodies, or invalid
///   YAML ALWAYS preserve the previous working config and previous userinfo.
/// - Untrusted JS enhancement scripts are NEVER executed silently.
class ProfileManager extends ChangeNotifier {
  ProfileManager({
    required this.storageDir,
    CoreSessionController? coreSession,
    NodeExitStore? nodeExitStore,
    this.maxDownloadBytes = 20 * 1024 * 1024,
    this.maxBackupsPerProfile = 20,
    this.enableAutoUpdateTimer = true,
    SecureCredentialStore? credentialStore,
    this._legacyStorageDir,
    this._runtimeConfigPath,
  })  : _explicitNodeExitStore = nodeExitStore,
        _credentialStore = credentialStore ?? PlatformCredentialStore() {
    _coreSession = coreSession;
    _workshopPersistenceState = WorkshopPersistenceState(
      secretBackendLabel: _credentialStore.backendLabel,
      osProtectionAvailable: _credentialStore.isHardwareOrOsProtected,
    );
    _attachNodeExitStoreListener();
    _attachGeoUpdateListener();
  }

  final String storageDir;
  final String? _legacyStorageDir;
  final String? _runtimeConfigPath;
  CoreSessionController? _coreSession;
  CoreSessionController? get coreSession => _coreSession;
  set coreSession(CoreSessionController? value) {
    if (identical(_coreSession, value)) return;
    _detachNodeExitStoreListener();
    _detachGeoUpdateListener();
    _coreSession = value;
    _attachNodeExitStoreListener();
    _attachGeoUpdateListener();
  }

  final NodeExitStore? _explicitNodeExitStore;
  NodeExitStore? _ownedNodeExitStore;
  NodeExitStore? _attachedNodeExitStore;

  /// Shared local-only store for node-level verified exit records.
  NodeExitStore get nodeExitStore {
    if (_explicitNodeExitStore != null) return _explicitNodeExitStore;
    final cs = _coreSession;
    if (cs != null) return cs.nodeExitStore;
    return _ownedNodeExitStore ??= NodeExitStore();
  }

  void _onNodeExitStoreChanged() {
    _safeNotify();
  }

  void _attachNodeExitStoreListener() {
    final target = _explicitNodeExitStore ?? _coreSession?.nodeExitStore;
    if (identical(_attachedNodeExitStore, target)) return;
    _detachNodeExitStoreListener();
    _attachedNodeExitStore = target;
    target?.addListener(_onNodeExitStoreChanged);
  }

  void _detachNodeExitStoreListener() {
    _attachedNodeExitStore?.removeListener(_onNodeExitStoreChanged);
    _attachedNodeExitStore = null;
  }

  final Map<String, _ProfileNodeIndex> _profileNodeIndex = {};

  Future<void> _indexProfileYamlAsync(SubscriptionProfile profile, String yamlText) async {
    if (yamlText.length < 16 * 1024) {
      _indexProfileYaml(profile, yamlText);
      return;
    }
    final sourceKey = NodeExitIdentity.computeSourceKey(profile);
    final nodeIdByName = await Isolate.run<Map<String, String>>(() {
      final map = <String, String>{};
      try {
        final proxies = LosslessYamlConfigEditor.readProxies(yamlText);
        for (final p in proxies) {
          final name = (p['name'] as String?)?.trim() ?? '';
          if (name.isEmpty) continue;
          final id = NodeExitIdentity.computeNodeId(
            sourceKey: sourceKey,
            proxy: p,
          );
          if (id != null) {
            map[name] = id;
          }
        }
      } catch (_) {}
      return map;
    });
    if (_disposed) return;
    _profileNodeIndex[profile.id] = _ProfileNodeIndex(
      sourceKey: sourceKey,
      nodeIdByName: Map<String, String>.unmodifiable(nodeIdByName),
    );
  }

  void _indexProfileYaml(SubscriptionProfile profile, String yamlText) {
    final sourceKey = NodeExitIdentity.computeSourceKey(profile);
    final nodeIdByName = <String, String>{};
    try {
      final proxies = LosslessYamlConfigEditor.readProxies(yamlText);
      for (final p in proxies) {
        final name = (p['name'] as String?)?.trim() ?? '';
        if (name.isEmpty) continue;
        final id = NodeExitIdentity.computeNodeId(
          sourceKey: sourceKey,
          proxy: p,
        );
        if (id != null) {
          nodeIdByName[name] = id;
        }
      }
    } catch (_) {}
    _profileNodeIndex[profile.id] = _ProfileNodeIndex(
      sourceKey: sourceKey,
      nodeIdByName: Map<String, String>.unmodifiable(nodeIdByName),
    );
  }

  /// Synchronous, read-only, in-memory lookup returning the verified exit
  /// summary for a proxy configuration map belonging to [profileId], or `null`
  /// if unverified, invalid, built-in, group, or mismatched.
  ///
  /// Performs zero disk I/O, zero network requests, and never borrows records
  /// across subscriptions or modified draft configs.
  BackendProxyNodeSummary? nodeFlagForProxy(
    String profileId,
    Map<String, dynamic> proxy,
  ) {
    final profile = getProfileById(profileId);
    if (profile == null) return null;
    final sourceKey =
        _profileNodeIndex[profileId]?.sourceKey ??
        NodeExitIdentity.computeSourceKey(profile);
    final nodeId = NodeExitIdentity.computeNodeId(
      sourceKey: sourceKey,
      proxy: proxy,
    );
    if (nodeId == null || nodeId.isEmpty) return null;
    final verified = nodeExitStore.getPublic(nodeId);
    if (verified == null) return null;
    final name = (proxy['name'] as String?)?.trim() ?? '';
    final type = (proxy['type'] as String?)?.trim() ?? 'Unknown';
    final providerName = (proxy['provider-name'] as String?)?.trim() ?? '';
    return BackendProxyNodeSummary(
      name: name,
      type: type,
      isGroup: false,
      isSelected: false,
      providerName: providerName,
      nodeId: verified.nodeId,
      verifiedExit: verified,
    );
  }

  /// Loads persisted node exit records if not yet loaded and notifies listeners.
  Future<void> loadNodeExitRecords() => nodeExitStore.load();

  final int maxDownloadBytes;
  final int maxBackupsPerProfile;
  final bool enableAutoUpdateTimer;
  final SecureCredentialStore _credentialStore;

  /// Verifies that [candidatePath] resolves inside [allowedDir] and is not a
  /// symlink/reparse point escaping the isolated storage root.
  bool _isSafeChildPath(Directory allowedDir, String candidatePath) {
    try {
      final raw = candidatePath.trim();
      if (raw.isEmpty || raw.contains('\u0000')) return false;
      final base = allowedDir.absolute.path
          .replaceAll('/', Platform.pathSeparator)
          .toLowerCase();
      final prefix = base.endsWith(Platform.pathSeparator)
          ? base
          : '$base${Platform.pathSeparator}';
      final targetFile = File(raw);
      final normalized = targetFile.absolute.uri.normalizePath().toFilePath();
      final normLower = normalized.toLowerCase();
      if (!normLower.startsWith(prefix)) return false;
      if (FileSystemEntity.isLinkSync(raw)) return false;
      return true;
    } catch (_) {
      return false;
    }
  }

  File _requireSafeProfileFile(String candidatePath) {
    if (!_isSafeChildPath(_profilesDir, candidatePath)) {
      throw const FileSystemException('配置缓存路径超出安全目录边界，已拒绝访问');
    }
    return File(candidatePath);
  }

  File _requireSafeBackupFile(String candidatePath) {
    if (!_isSafeChildPath(_backupsDir, candidatePath)) {
      throw const FileSystemException('备份文件路径超出安全目录边界，已拒绝访问');
    }
    return File(candidatePath);
  }

  final List<SubscriptionProfile> _profiles = [];
  final Map<String, String> _sealedUrlByProfileId = {};
  List<SubscriptionProfile> get profiles => List.unmodifiable(_profiles);

  String _activeProfileId = '';
  String get activeProfileId => _activeProfileId;

  SubscriptionProfile? get activeProfile {
    for (final p in _profiles) {
      if (p.id == _activeProfileId) return p;
    }
    return _profiles.isNotEmpty ? _profiles.first : null;
  }

  final List<ConfigBackupEntry> _backups = [];
  List<ConfigBackupEntry> get backups => List.unmodifiable(_backups);

  final List<ConfigOverrideEntry> _overrides = [];
  List<ConfigOverrideEntry> get overrides => List.unmodifiable(_overrides);

  final List<SubStoreRecipe> _recipes = [];
  List<SubStoreRecipe> get recipes => List.unmodifiable(_recipes);

  GeoXSettings _geoSettings = const GeoXSettings();
  GeoXSettings get geoSettings => _geoSettings;

  RemoteSubStoreSettings _remoteSubStore = const RemoteSubStoreSettings();
  RemoteSubStoreSettings get remoteSubStore => _remoteSubStore;

  final Set<String> _updatingIds = {};
  Set<String> get updatingIds => Set.unmodifiable(_updatingIds);

  final Map<String, bool> _geoUpdating = {};
  final Map<String, String> _geoErrors = {};
  final Map<String, GeoResourceUpdateState> _geoResourceStates = {};
  GeoSettingsUpdateResult? _lastGeoSettingsResult;
  GeoImportResult? _lastGeoImportResult;
  int _geoRequestSeq = 0;
  StreamSubscription<CoreGeoUpdateEvent>? _geoUpdateSub;
  GeoUpdateEventSource? _attachedGeoSource;

  /// P33-1: Latest GeoX settings save/apply result distinguishing local save
  /// from running-core adoption.
  GeoSettingsUpdateResult? get lastGeoSettingsResult => _lastGeoSettingsResult;

  /// P33-1: Latest local GeoX import result (path-free, accurate backup flag).
  GeoImportResult? get lastGeoImportResult => _lastGeoImportResult;

  /// P33-1: Aggregated GeoX update and auto-update runtime state.
  BackendGeoState get geoUpdateState => BackendGeoState(
    settings: _geoSettings,
    autoUpdateRequested: _geoSettings.autoUpdate,
    autoUpdateActive: _lastGeoSettingsResult?.autoUpdateActive == true &&
        coreSession?.backend.isRunning == true,
    lastSettingsResult: _lastGeoSettingsResult,
    resourcesByType: Map.unmodifiable(_geoResourceStates),
    lastImportResult: _lastGeoImportResult,
  );

  // P32-1: Workshop secret protection & transactional persistence state.
  String _sealedRemoteApiToken = '';
  bool _remoteApiTokenUndecrypted = false;
  final Map<String, String> _sealedInlineBySourceId = {};
  final Set<String> _undecryptedInlineSourceIds = {};
  bool _profilesLoadFailed = false;
  bool _backupsLoadFailed = false;
  bool _overridesLoadFailed = false;
  late WorkshopPersistenceState _workshopPersistenceState;

  /// True when `profiles.json` and its `.previous` backup both failed to parse.
  /// Blocks automatic overwrite until resolved (T4-P2-11 / T1-P2-19).
  bool get profilesLoadFailed => _profilesLoadFailed;
  bool get backupsLoadFailed => _backupsLoadFailed;
  bool get overridesLoadFailed => _overridesLoadFailed;

  /// P32-1: Observable persistence & credential-protection status for workshop
  /// recipes and remote Sub-Store settings. Never contains plaintext secrets.
  WorkshopPersistenceState get workshopPersistenceState =>
      _workshopPersistenceState;

  /// Optional test-only writer override for deterministic write-failure tests.
  @visibleForTesting
  Future<void> Function(File target, String content)? debugWriteFile;

  void _attachGeoUpdateListener() {
    final backend = _coreSession?.backend;
    final GeoUpdateEventSource? source =
        backend is GeoUpdateEventSource ? (backend as GeoUpdateEventSource) : null;
    if (identical(_attachedGeoSource, source)) return;
    _detachGeoUpdateListener();
    _attachedGeoSource = source;
    _geoUpdateSub = source?.geoUpdates.listen(_onGeoUpdateEvent);
  }

  void _detachGeoUpdateListener() {
    unawaited(_geoUpdateSub?.cancel());
    _geoUpdateSub = null;
    _attachedGeoSource = null;
  }

  void _onGeoUpdateEvent(CoreGeoUpdateEvent event) {
    final key = event.geoType.trim().toUpperCase();
    if (key.isEmpty) return;
    final nowUtc = (event.at ?? DateTime.now()).toUtc();
    final prev = _geoResourceStates[key] ?? GeoResourceUpdateState(geoType: key);
    if (event.updating) {
      _geoUpdating[key] = true;
      _geoErrors.remove(key);
      _geoResourceStates[key] = prev.copyWith(
        phase: GeoUpdatePhase.updating,
        skipped: false,
        errorCode: '',
        message: '内核正在更新 $key 资源',
      );
      _safeNotify();
      return;
    }

    _geoUpdating[key] = false;
    final safeErr =
        event.error.trim().isEmpty ? '' : _sanitizeGeoMessage(event.error);
    if (safeErr.isNotEmpty) {
      _geoErrors[key] = safeErr;
      _geoResourceStates[key] = prev.copyWith(
        phase: GeoUpdatePhase.failed,
        completedAt: nowUtc,
        skipped: event.skipped,
        errorCode: 'geo_update_failed',
        message: '$key 更新失败：$safeErr',
      );
    } else if (event.skipped) {
      _geoErrors.remove(key);
      _geoResourceStates[key] = prev.copyWith(
        phase: GeoUpdatePhase.skipped,
        completedAt: nowUtc,
        skipped: true,
        errorCode: '',
        message: '$key 已是最新或内核跳过更新',
      );
    } else {
      _geoErrors.remove(key);
      _geoResourceStates[key] = prev.copyWith(
        phase: GeoUpdatePhase.succeeded,
        completedAt: nowUtc,
        skipped: false,
        errorCode: '',
        message: '$key 更新已完成',
      );
    }
    unawaited(_refreshSingleGeoFileMeta(key));
    _safeNotify();
  }

  String _sanitizeGeoMessage(String raw) {
    var msg = LogRedactor.sanitizeError(raw);
    final homeDir = coreSession?.backend.activeHomeDir ??
        coreSession?.isolatedConfig.homeDir ??
        storageDir;
    if (homeDir.isNotEmpty) {
      msg = msg.replaceAll(homeDir, '<app-data>');
    }
    msg = msg.replaceAll(storageDir, '<app-data>');
    return msg;
  }

  Future<void> _refreshSingleGeoFileMeta(String geoType) async {
    final spec = geoAssetSpecs.where((s) => s.$1 == geoType).firstOrNull;
    if (spec == null) return;
    final homeDir = coreSession?.backend.activeHomeDir ??
        coreSession?.isolatedConfig.homeDir ??
        storageDir;
    final f = File('$homeDir${Platform.pathSeparator}${spec.$2}');
    final exists = f.existsSync();
    var size = 0;
    DateTime? mtime;
    var hash = '';
    if (exists) {
      try {
        final stat = await f.stat();
        size = stat.size;
        mtime = stat.modified.toUtc();
        if (size > 0 && size <= 64 * 1024 * 1024) {
          hash = await sha256FileHex(f);
        }
      } catch (_) {}
    }
    final prev = _geoResourceStates[geoType] ?? GeoResourceUpdateState(geoType: geoType);
    _geoResourceStates[geoType] = prev.copyWith(
      fileExists: exists,
      fileByteLength: size,
      fileModifiedAt: mtime,
      fileSha256: hash,
    );
    _safeNotify();
  }

  bool _loaded = false;
  bool get isLoaded => _loaded;

  Timer? _autoUpdateTimer;
  bool _disposed = false;
  int _tmpSeq = 0;
  final Map<String, Future<void>> _writeQueues = {};
  final Set<Future<Object?>> _inFlightOps = {};
  static const int _maxYamlCacheEntries = 8;
  static const int _maxYamlCacheBytes = 16 * 1024 * 1024;
  final LinkedHashMap<String, String> _yamlCache =
      LinkedHashMap<String, String>();
  final LinkedHashMap<String, _CachedYamlMeta> _yamlCacheMeta =
      LinkedHashMap<String, _CachedYamlMeta>();
  int _yamlCacheTotalBytes = 0;
  final Map<String, int> _profileRevisions = {};
  int _overrideRevision = 0;
  BackupRestoreResult? _lastBackupRestoreResult;
  ConfigApplyDetailedResult? _lastConfigApplyDetail;

  /// Codex B #2: Detailed outcome of the latest `restoreBackup*` call.
  BackupRestoreResult? get lastBackupRestoreResult => _lastBackupRestoreResult;

  /// Codex B #4: Detailed multi-stage outcome of the latest save/apply call.
  ConfigApplyDetailedResult? get lastConfigApplyDetail => _lastConfigApplyDetail;

  /// Codex B #3: Monotonic semantic revision counter for overrides/scripts.
  /// Increments only when override content, order, enabled, scope, or trust changes.
  int get overrideRevision => _overrideRevision;

  /// Codex B #3: Monotonic revision counter for a specific profile's YAML.
  int profileRevisionOf(String profileId) => _profileRevisions[profileId] ?? 0;

  int _bumpProfileRevision(String profileId) {
    final next = (_profileRevisions[profileId] ?? 0) + 1;
    _profileRevisions[profileId] = next;
    return next;
  }

  /// Computes a canonical digest over semantic override/script fields for [profileId]
  /// (excludes execution logs/timestamps so compiling never invalidates its own token).
  String overrideSetSha256ForProfile(String profileId) {
    final matching = _overrides
        .where((o) =>
            o.scope == ConfigOverrideScope.global || o.profileId == profileId)
        .toList()
      ..sort((a, b) => a.order.compareTo(b.order));
    final canonical = [
      for (final o in matching)
        {
          'id': o.id,
          'type': o.type.name,
          'scope': o.scope.name,
          'profileId': o.profileId,
          'enabled': o.enabled,
          'order': o.order,
          'sha256': sha256Hex(o.content),
          'trustedSha256': o.trustedSha256,
        },
    ];
    return sha256Hex(jsonEncode(canonical));
  }

  /// Reads the live on-disk SHA-256 for [profileId] without trusting memory cache.
  Future<String> computeProfileDiskSha256(String profileId) async {
    final p = getProfileById(profileId);
    if (p == null || p.cachedYamlPath.isEmpty) return '';
    final f = _requireSafeProfileFile(p.cachedYamlPath);
    if (!await f.exists()) return '';
    final bytes = await f.readAsBytes();
    return sha256BytesHex(bytes);
  }

  /// Captures a live disk-backed [ConfigVersionToken] for optimistic concurrency checks.
  Future<ConfigVersionToken> captureConfigVersion(String profileId) async {
    final sourceSha = await computeProfileDiskSha256(profileId);
    return ConfigVersionToken(
      profileId: profileId,
      profileRevision: profileRevisionOf(profileId),
      sourceSha256: sourceSha,
      overrideRevision: _overrideRevision,
      overrideSetSha256: overrideSetSha256ForProfile(profileId),
      capturedAt: DateTime.now().toUtc(),
    );
  }

  /// Awaits all in-flight asynchronous file operations owned by this manager.
  /// Useful for deterministic shutdown and clean test teardown on Windows.
  Future<void> waitForIdle() async {
    while (_inFlightOps.isNotEmpty || _writeQueues.isNotEmpty) {
      final ops = List<Future<Object?>>.from(_inFlightOps);
      final queues = List<Future<void>>.from(_writeQueues.values);
      await Future.wait([
        for (final op in ops) op.catchError((_) => null),
        for (final q in queues) q.catchError((_) {}),
      ]);
      if (ops.isEmpty && queues.isEmpty) break;
    }
  }

  Future<T> _trackOp<T>(Future<T> op) {
    _inFlightOps.add(op);
    return op.whenComplete(() {
      _inFlightOps.remove(op);
    });
  }

  Directory get _profilesDir => Directory('$storageDir${Platform.pathSeparator}profiles');
  Directory get _backupsDir => Directory('$storageDir${Platform.pathSeparator}backups');
  File get _profilesIndexFile => File('$storageDir${Platform.pathSeparator}profiles.json');
  File get _backupsIndexFile => File('$storageDir${Platform.pathSeparator}backups.json');
  File get _overridesFile => File('$storageDir${Platform.pathSeparator}overrides.json');
  File get _recipesFile => File('$storageDir${Platform.pathSeparator}substore_recipes.json');
  File get _settingsFile => File('$storageDir${Platform.pathSeparator}task09_settings.json');

  static String? _androidNoBackupDirOverride;

  /// Configures the Android `noBackupFilesDir` root explicitly from Kotlin
  /// instead of inferring it from `Directory.systemTemp.parent` (T3-P1-13).
  static void configureAndroidNoBackupDir(String? path) {
    final trimmed = path?.trim() ?? '';
    _androidNoBackupDirOverride = trimmed.isEmpty ? null : trimmed;
  }

  static String defaultStorageDir() {
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        return '$appData\\Meridian\\profiles';
      }
      if (kDebugMode) {
        return r'C:\dev\thewyj-task09-data';
      }
      throw StateError('APPDATA 环境变量不可用，无法确定配置存储目录');
    }
    if (Platform.isAndroid) {
      final override = _androidNoBackupDirOverride;
      if (override != null && override.isNotEmpty) {
        return '$override${Platform.pathSeparator}thewyj-task09-data';
      }
      final sep = Platform.pathSeparator;
      return '${Directory.systemTemp.parent.path}${sep}no_backup${sep}thewyj-task09-data';
    }
    return '${Directory.systemTemp.path}/thewyj-task09-data';
  }

  static String? defaultLegacyStorageDir() {
    if (Platform.isAndroid) {
      final sep = Platform.pathSeparator;
      return '${Directory.systemTemp.path}${sep}thewyj-task09-data';
    }
    return null;
  }

  static String? defaultRuntimeConfigPath() {
    if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData != null && localAppData.isNotEmpty) {
        return '$localAppData\\Meridian\\runtime\\config.yaml';
      }
      return null;
    }
    if (Platform.isAndroid) {
      final sep = Platform.pathSeparator;
      return '${Directory.systemTemp.parent.path}${sep}files${sep}mihomo_home${sep}config.yaml';
    }
    return null;
  }

  static String? defaultAndroidRuntimeConfigPath() =>
      Platform.isAndroid ? defaultRuntimeConfigPath() : null;

  String? get _effectiveLegacyStorageDir {
    final explicit = _legacyStorageDir;
    if (explicit != null) return explicit.trim().isEmpty ? null : explicit;
    return defaultLegacyStorageDir();
  }

  String? get _effectiveRuntimeConfigPath {
    final explicit = _runtimeConfigPath;
    if (explicit != null) return explicit.trim().isEmpty ? null : explicit;
    return defaultRuntimeConfigPath();
  }

  int _countProfilesInIndexFile(File indexFile) {
    try {
      if (!indexFile.existsSync()) return 0;
      final decoded = jsonDecode(indexFile.readAsStringSync());
      if (decoded is Map && decoded['profiles'] is List) {
        return (decoded['profiles'] as List).length;
      }
    } catch (_) {}
    return 0;
  }

  Future<void> _atomicCopyFile(File src, File dst) async {
    await dst.parent.create(recursive: true);
    final seq = ++_tmpSeq;
    final tmp = File(
      '${dst.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}_$seq.tmp',
    );
    try {
      final bytes = await src.readAsBytes();
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(dst.path);
    } catch (_) {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<Object?> _readJsonWithPreviousFallback(
    File target, {
    required bool Function(Object? decoded) isValid,
    required void Function() onBothCorrupt,
  }) async {
    final prev = File('${target.path}.previous');
    var primaryExisted = false;
    var prevExisted = false;
    for (final candidate in [target, prev]) {
      if (!candidate.existsSync()) continue;
      if (identical(candidate, target)) {
        primaryExisted = true;
      } else {
        prevExisted = true;
      }
      try {
        final rawText = await candidate.readAsString();
        final decoded = jsonDecode(rawText);
        if (!isValid(decoded)) {
          throw const FormatException('JSON schema mismatch');
        }
        if (identical(candidate, prev)) {
          // Preserve corrupt primary evidence before restoring healthy .previous.
          if (primaryExisted && target.existsSync()) {
            final ts = DateTime.now().millisecondsSinceEpoch;
            try {
              await target.rename('${target.path}.corrupt.$ts');
            } catch (_) {}
          }
          // Restore healthy .previous over corrupt primary.
          await _atomicWriteText(target, rawText, updatePrevious: false);
        }
        return decoded;
      } catch (_) {
        continue;
      }
    }
    if (primaryExisted || prevExisted) {
      // Quarantine corrupt files so subsequent saves never silently hide data loss.
      final ts = DateTime.now().millisecondsSinceEpoch;
      if (primaryExisted) {
        try {
          await target.rename('${target.path}.corrupt.$ts');
        } catch (_) {}
      }
      onBothCorrupt();
    }
    return null;
  }

  /// Non-destructively migrates legacy Android `cache/thewyj-task09-data` into
  /// persistent `no_backup/thewyj-task09-data`.
  ///
  /// - Never deletes legacy files or user data.
  /// - Never overwrites a non-empty target `profiles.json` with an empty one.
  /// - Copies missing profile YAMLs, backups, overrides, recipes, and settings
  ///   atomically (`.tmp` + `flush` + `rename`, T4-P2-12).
  Future<void> _migrateLegacyStorageIfNeeded() async {
    final legacyPath = _effectiveLegacyStorageDir;
    if (legacyPath == null || legacyPath.isEmpty) return;
    final legacyDir = Directory(legacyPath);
    if (!legacyDir.existsSync()) return;
    final targetDir = Directory(storageDir);
    if (legacyDir.absolute.path == targetDir.absolute.path) return;

    try {
      // 1. Copy missing profile/backup YAMLs first so index references resolve.
      for (final subName in const ['profiles', 'backups']) {
        final srcSub = Directory('$legacyPath${Platform.pathSeparator}$subName');
        if (!srcSub.existsSync()) continue;
        final dstSub = Directory('$storageDir${Platform.pathSeparator}$subName');
        await dstSub.create(recursive: true);
        await for (final entity in srcSub.list(followLinks: false)) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.last;
          if (name.isEmpty) continue;
          final dstFile = File('${dstSub.path}${Platform.pathSeparator}$name');
          if (!dstFile.existsSync()) {
            try {
              await _atomicCopyFile(entity, dstFile);
            } catch (_) {}
          }
        }
      }

      // 2. Migrate profiles.json if target is missing or empty while legacy has profiles.
      final srcIndex = File('$legacyPath${Platform.pathSeparator}profiles.json');
      if (srcIndex.existsSync()) {
        final srcCount = _countProfilesInIndexFile(srcIndex);
        final dstCount = _countProfilesInIndexFile(_profilesIndexFile);
        if (srcCount > 0 && dstCount == 0) {
          if (_profilesIndexFile.existsSync()) {
            final backupEmpty = File('${_profilesIndexFile.path}.pre_migrate.bak');
            if (!backupEmpty.existsSync()) {
              try {
                await _atomicCopyFile(_profilesIndexFile, backupEmpty);
              } catch (_) {}
            }
          }
          await _atomicWriteText(_profilesIndexFile, await srcIndex.readAsString());
        }
      }

      // 3. Copy auxiliary index files only if missing at target.
      for (final fileName in const [
        'backups.json',
        'overrides.json',
        'substore_recipes.json',
        'task09_settings.json',
      ]) {
        final srcFile = File('$legacyPath${Platform.pathSeparator}$fileName');
        final dstFile = File('$storageDir${Platform.pathSeparator}$fileName');
        if (srcFile.existsSync() && !dstFile.existsSync()) {
          try {
            await _atomicCopyFile(srcFile, dstFile);
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('[ProfileManager] legacy migration warning: ${e.runtimeType}');
    }
  }

  /// Reconciles an orphan runtime `config.yaml` (Windows or Android) into the
  /// subscription library ONLY when `_profiles` is completely empty, no index
  /// file (or `.previous` backup) exists, and the runtime YAML contains real
  /// user proxies/providers (never the built-in empty default config, and
  /// never fabricating a remote subscription URL).
  Future<void> _reconcileRuntimeConfigIfEmpty() async {
    if (_profiles.isNotEmpty || _profilesLoadFailed) return;
    if (_profilesIndexFile.existsSync() ||
        File('${_profilesIndexFile.path}.previous').existsSync()) {
      return;
    }
    final runtimePath = _effectiveRuntimeConfigPath;
    if (runtimePath == null || runtimePath.isEmpty) return;
    final runtimeFile = File(runtimePath);
    if (!runtimeFile.existsSync()) return;

    try {
      final rawYaml = await runtimeFile.readAsString();
      if (rawYaml.trim().isEmpty) return;
      final validation = await validateMihomoYamlAsync(
        rawYaml,
        includeParsedMap: false,
      );
      if (!validation.isValid) return;
      final hasProxies = validation.proxyCount > 0;
      final hasProviders = RegExp(
        r'^\s*proxy-providers\s*:\s*\S+',
        multiLine: true,
      ).hasMatch(rawYaml);
      if (!hasProxies && !hasProviders) return;

      final hash = sha256Hex(rawYaml).substring(0, 12);
      final id = 'local_recovered_$hash';
      final dstFile = File('${_profilesDir.path}${Platform.pathSeparator}$id.yaml');
      await _atomicWriteText(dstFile, rawYaml);
      _updateYamlCache(dstFile.path, rawYaml);
      final now = DateTime.now();
      final profile = SubscriptionProfile(
        id: id,
        name: '本地运行配置',
        sourceType: SubscriptionSourceType.localFile,
        cachedYamlPath: dstFile.path,
        localSourcePath: runtimeFile.path,
        updatedAt: now,
        lastAttemptAt: now,
        lastUpdateSucceeded: true,
        proxyCount: validation.proxyCount,
        groupCount: validation.groupCount,
        ruleCount: validation.ruleCount,
        unknownTopLevelKeys: validation.unknownTopLevelKeys,
      );
      _profiles.add(profile);
      _activeProfileId = profile.id;
      await _indexProfileYamlAsync(profile, rawYaml);
      await _saveProfiles();
    } catch (e) {
      debugPrint('[ProfileManager] runtime reconcile warning: ${e.runtimeType}');
    }
  }

  String _generateId(String prefix) {
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final rnd = math.Random().nextInt(0xFFFF).toRadixString(16).padLeft(4, '0');
    return '${prefix}_${ts}_$rnd';
  }

  /// Exposes the read-only index path so recovery UI can report it accurately
  /// without ever mutating or erasing corrupted user data.
  String get profilesIndexPath => _profilesIndexFile.path;

  /// Non-destructively attempts to re-read `profiles.json` (and `.previous`
  /// backup) when the index previously failed to load. Never clears write
  /// protection unless a valid index or `.previous` backup actually exists.
  Future<bool> retryLoadProfilesIndex() async {
    final hasPrimary = _profilesIndexFile.existsSync();
    final hasPrev = File('${_profilesIndexFile.path}.previous').existsSync();
    if (!hasPrimary && !hasPrev) {
      _profilesLoadFailed = true;
      _safeNotify();
      return false;
    }
    _profilesLoadFailed = false;
    await _loadAll();
    if (!_profilesLoadFailed) {
      await _reconcileRuntimeConfigIfEmpty();
      await _syncActiveProfileToSession(applyIfRunning: false);
    }
    _safeNotify();
    return !_profilesLoadFailed;
  }

  Future<void> initialize() async {
    if (_loaded) return;
    await Directory(storageDir).create(recursive: true);
    await _profilesDir.create(recursive: true);
    await _backupsDir.create(recursive: true);

    await _migrateLegacyStorageIfNeeded();
    await _loadAll();
    await _reconcileRuntimeConfigIfEmpty();
    _loaded = true;
    await _syncActiveProfileToSession(applyIfRunning: false);

    if (enableAutoUpdateTimer) {
      _autoUpdateTimer?.cancel();
      _autoUpdateTimer = Timer.periodic(
        const Duration(minutes: 1),
        (_) => unawaited(_checkScheduledUpdates()),
      );
      unawaited(runStartupAutoUpdates());
    }
    _safeNotify();
  }

  Future<void> _loadAll() async {
    final profilesDecoded = await _readJsonWithPreviousFallback(
      _profilesIndexFile,
      isValid: (d) => d is Map<String, dynamic>,
      onBothCorrupt: () => _profilesLoadFailed = true,
    );
    if (profilesDecoded is Map<String, dynamic>) {
      try {
        final raw = profilesDecoded;
        _activeProfileId = (raw['activeProfileId'] as String?) ?? '';
        final list = raw['profiles'];
        _profiles.clear();
        _sealedUrlByProfileId.clear();
        var needsMigration = false;
        if (list is List) {
          for (final item in list) {
            if (item is Map) {
              final map = Map<String, dynamic>.from(item);
              final profileId = (map['id'] as String?) ?? '';
              final urlEnc = map['urlEnc'] as String?;
              if (urlEnc != null && urlEnc.isNotEmpty) {
                if (profileId.isNotEmpty) {
                  _sealedUrlByProfileId[profileId] = urlEnc;
                }
                final decrypted = await _credentialStore.unprotect(urlEnc);
                if (decrypted != null) {
                  map['url'] = decrypted;
                } else if ((map['lastError'] as String?)?.trim().isEmpty != false) {
                  // Surface honest non-destructive notice without erasing urlEnc.
                  map['lastError'] = '订阅链接凭据无法在当前账户下解密，原加密数据已保留，请核对运行账户或手动更新链接';
                }
              } else if ((map['url'] as String?)?.isNotEmpty == true &&
                  _credentialStore.isHardwareOrOsProtected) {
                // Legacy plaintext URL detected — migrate on save.
                needsMigration = true;
              }
              var p = SubscriptionProfile.fromJson(map);
              // Strictly reject path traversal segments inside cachedYamlPath.
              if (p.cachedYamlPath.isNotEmpty &&
                  RegExp(r'(^|[/\\])\.\.([/\\]|$)').hasMatch(p.cachedYamlPath)) {
                continue;
              }
              // Remap migrated legacy cachedYamlPath into `_profilesDir` if the
              // matching file exists there (or copy it from the legacy directory)
              // — NEVER silently drop a user's subscription record from memory!
              if (p.cachedYamlPath.isNotEmpty &&
                  !_isSafeChildPath(_profilesDir, p.cachedYamlPath)) {
                final fileName = p.cachedYamlPath.split(RegExp(r'[/\\]')).last;
                final candidate =
                    '${_profilesDir.path}${Platform.pathSeparator}$fileName';
                if (fileName.isNotEmpty &&
                    _isSafeChildPath(_profilesDir, candidate) &&
                    File(candidate).existsSync()) {
                  p = p.copyWith(cachedYamlPath: candidate);
                  needsMigration = true;
                } else {
                  final legacyDirPath = _effectiveLegacyStorageDir;
                  final legacyCandidate = (legacyDirPath != null &&
                          legacyDirPath.isNotEmpty &&
                          fileName.isNotEmpty)
                      ? '$legacyDirPath${Platform.pathSeparator}profiles${Platform.pathSeparator}$fileName'
                      : '';
                  if (legacyCandidate.isNotEmpty &&
                      File(legacyCandidate).existsSync() &&
                      _isSafeChildPath(_profilesDir, candidate)) {
                    try {
                      await _atomicCopyFile(File(legacyCandidate), File(candidate));
                      p = p.copyWith(cachedYamlPath: candidate);
                      needsMigration = true;
                    } catch (_) {
                      p = p.copyWith(
                        cachedYamlPath: candidate,
                        lastError: p.lastError.isNotEmpty
                            ? p.lastError
                            : '本地缓存文件待恢复，请刷新订阅',
                      );
                      needsMigration = true;
                    }
                  } else {
                    // Keep the subscription entry so the user can see/refresh it
                    // rather than silently erasing it on upgrade.
                    p = p.copyWith(
                      cachedYamlPath: candidate,
                      lastError: p.lastError.isNotEmpty
                          ? p.lastError
                          : (p.isRemote
                              ? '本地缓存文件缺失，请点击刷新恢复'
                              : '本地配置文件路径变更或缺失'),
                    );
                    needsMigration = true;
                  }
                }
              }
              if (p.url.trim().isNotEmpty) {
                LogRedactor.registerSensitiveValue(p.url);
              }
              _profiles.add(p);
              if (p.cachedYamlPath.isNotEmpty) {
                try {
                  final f = _requireSafeProfileFile(p.cachedYamlPath);
                  if (await f.exists()) {
                    final yamlText = await f.readAsString();
                    _updateYamlCache(p.cachedYamlPath, yamlText);
                    await _indexProfileYamlAsync(p, yamlText);
                  }
                } catch (_) {}
              }
            }
          }
        }
        // Reconcile missing/dangling activeProfileId without deleting profiles.
        if (_profiles.isNotEmpty &&
            (_activeProfileId.isEmpty ||
                _profiles.every((p) => p.id != _activeProfileId))) {
          _activeProfileId = _profiles.first.id;
          needsMigration = true;
        }
        if (needsMigration) {
          await _saveProfiles();
        }
      } catch (_) {
        _profilesLoadFailed = true;
      }
    }

    final backupsDecoded = await _readJsonWithPreviousFallback(
      _backupsIndexFile,
      isValid: (d) => d is List,
      onBothCorrupt: () => _backupsLoadFailed = true,
    );
    if (backupsDecoded is List) {
      try {
        _backups.clear();
        for (final item in backupsDecoded) {
          if (item is Map) {
            _backups.add(
              ConfigBackupEntry.fromJson(Map<String, dynamic>.from(item)),
            );
          }
        }
      } catch (_) {
        _backupsLoadFailed = true;
      }
    }

    final overridesDecoded = await _readJsonWithPreviousFallback(
      _overridesFile,
      isValid: (d) => d is List,
      onBothCorrupt: () => _overridesLoadFailed = true,
    );
    if (overridesDecoded is List) {
      try {
        _overrides.clear();
        for (final item in overridesDecoded) {
          if (item is Map) {
            _overrides.add(
              ConfigOverrideEntry.fromJson(Map<String, dynamic>.from(item)),
            );
          }
        }
      } catch (_) {
        _overridesLoadFailed = true;
      }
    }

    if (_recipesFile.existsSync()) {
      try {
        final list = jsonDecode(await _recipesFile.readAsString());
        _recipes.clear();
        _sealedInlineBySourceId.clear();
        _undecryptedInlineSourceIds.clear();
        var recipesNeedMigration = false;
        var recipeDecryptFailed = false;
        var inlineCount = 0;
        if (list is List) {
          for (final item in list) {
            if (item is Map) {
              final map = Map<String, dynamic>.from(item);
              final rawSources = map['sources'];
              if (rawSources is List) {
                final fixedSources = <Map<String, dynamic>>[];
                for (final rs in rawSources) {
                  if (rs is! Map) continue;
                  final sm = Map<String, dynamic>.from(rs);
                  final srcId = (sm['id'] as String?) ?? '';
                  final enc = (sm['inlineTextEnc'] as String?) ?? '';
                  if (enc.isNotEmpty) {
                    inlineCount++;
                    final plain = await _credentialStore.unprotect(enc);
                    if (plain != null) {
                      sm['inlineText'] = plain;
                      _sealedInlineBySourceId[srcId] = enc;
                      if (plain.isNotEmpty) {
                        LogRedactor.registerSensitiveValue(plain);
                      }
                    } else {
                      sm['inlineText'] = '';
                      _sealedInlineBySourceId[srcId] = enc;
                      _undecryptedInlineSourceIds.add(srcId);
                      recipeDecryptFailed = true;
                    }
                  } else {
                    final plain = (sm['inlineText'] as String?) ?? '';
                    if (plain.isNotEmpty) {
                      inlineCount++;
                      LogRedactor.registerSensitiveValue(plain);
                      recipesNeedMigration = true;
                    }
                  }
                  fixedSources.add(sm);
                }
                map['sources'] = fixedSources;
              }
              _recipes.add(SubStoreRecipe.fromJson(map));
            }
          }
        }
        if (recipesNeedMigration) {
          if (_credentialStore.isHardwareOrOsProtected) {
            try {
              final jsonText = await _serializeRecipes(_recipes);
              await _atomicWriteText(_recipesFile, jsonText);
              _updateRecipesPersistence(
                WorkshopPersistenceEntry(
                  status: WorkshopPersistenceStatus.saved,
                  hasSecret: inlineCount > 0,
                  secretCount: inlineCount,
                  secretProtection: SecretProtectionStatus.protected,
                  migrationAttempted: true,
                  migrationSucceeded: true,
                  lastSavedAt: DateTime.now().toUtc(),
                ),
              );
            } catch (e) {
              _updateRecipesPersistence(
                WorkshopPersistenceEntry(
                  status: WorkshopPersistenceStatus.failed,
                  hasSecret: inlineCount > 0,
                  secretCount: inlineCount,
                  secretProtection: SecretProtectionStatus.migrationFailed,
                  migrationAttempted: true,
                  migrationSucceeded: false,
                  retainedPreviousState: true,
                  lastError: LogRedactor.sanitizeError(e),
                  errorCode: 'recipe_secret_migration_failed',
                ),
              );
            }
          } else {
            _updateRecipesPersistence(
              WorkshopPersistenceEntry(
                status: WorkshopPersistenceStatus.idle,
                hasSecret: inlineCount > 0,
                secretCount: inlineCount,
                secretProtection: SecretProtectionStatus.unavailable,
                migrationAttempted: true,
                migrationSucceeded: false,
                errorCode: 'secure_storage_unavailable',
              ),
            );
          }
        } else {
          _updateRecipesPersistence(
            WorkshopPersistenceEntry(
              status: WorkshopPersistenceStatus.idle,
              hasSecret: inlineCount > 0,
              secretCount: inlineCount,
              secretProtection: inlineCount == 0
                  ? SecretProtectionStatus.none
                  : (recipeDecryptFailed
                      ? SecretProtectionStatus.migrationFailed
                      : (_credentialStore.isHardwareOrOsProtected
                          ? SecretProtectionStatus.protected
                          : SecretProtectionStatus.unavailable)),
              errorCode: recipeDecryptFailed ? 'secret_decrypt_failed' : '',
            ),
          );
        }
      } catch (e) {
        _updateRecipesPersistence(
          WorkshopPersistenceEntry(
            status: WorkshopPersistenceStatus.failed,
            lastError: LogRedactor.sanitizeError(e),
            errorCode: 'recipes_load_failed',
          ),
        );
      }
    }

    if (_settingsFile.existsSync()) {
      try {
        final raw = jsonDecode(await _settingsFile.readAsString()) as Map<String, dynamic>;
        if (raw['geo'] is Map) {
          _geoSettings = GeoXSettings.fromJson(Map<String, dynamic>.from(raw['geo'] as Map));
        }
        if (raw['remoteSubStore'] is Map) {
          final rm = Map<String, dynamic>.from(raw['remoteSubStore'] as Map);
          final enc = (rm['apiTokenEnc'] as String?) ?? '';
          var remoteNeedsMigration = false;
          var remoteDecryptFailed = false;
          _sealedRemoteApiToken = '';
          _remoteApiTokenUndecrypted = false;
          if (enc.isNotEmpty) {
            final plain = await _credentialStore.unprotect(enc);
            _sealedRemoteApiToken = enc;
            if (plain != null) {
              rm['apiToken'] = plain;
              if (plain.trim().isNotEmpty) {
                LogRedactor.registerSensitiveValue(plain.trim());
              }
            } else {
              rm['apiToken'] = '';
              _remoteApiTokenUndecrypted = true;
              remoteDecryptFailed = true;
            }
          } else {
            final plain = (rm['apiToken'] as String?) ?? '';
            if (plain.trim().isNotEmpty) {
              LogRedactor.registerSensitiveValue(plain.trim());
              remoteNeedsMigration = true;
            }
          }
          _remoteSubStore = RemoteSubStoreSettings.fromJson(rm);
          final hasSecret =
              _remoteSubStore.hasApiToken || _sealedRemoteApiToken.isNotEmpty;
          if (remoteNeedsMigration) {
            if (_credentialStore.isHardwareOrOsProtected) {
              try {
                final serialized = await _serializeSettings(
                  geo: _geoSettings,
                  remote: _remoteSubStore,
                );
                await _atomicWriteText(_settingsFile, serialized.jsonText);
                _sealedRemoteApiToken = serialized.sealedApiToken;
                _updateRemotePersistence(
                  WorkshopPersistenceEntry(
                    status: WorkshopPersistenceStatus.saved,
                    hasSecret: hasSecret,
                    secretCount: hasSecret ? 1 : 0,
                    secretProtection: SecretProtectionStatus.protected,
                    migrationAttempted: true,
                    migrationSucceeded: true,
                    lastSavedAt: DateTime.now().toUtc(),
                  ),
                );
              } catch (e) {
                _updateRemotePersistence(
                  WorkshopPersistenceEntry(
                    status: WorkshopPersistenceStatus.failed,
                    hasSecret: hasSecret,
                    secretCount: hasSecret ? 1 : 0,
                    secretProtection: SecretProtectionStatus.migrationFailed,
                    migrationAttempted: true,
                    migrationSucceeded: false,
                    retainedPreviousState: true,
                    lastError: LogRedactor.sanitizeError(e),
                    errorCode: 'remote_token_migration_failed',
                  ),
                );
              }
            } else {
              _updateRemotePersistence(
                WorkshopPersistenceEntry(
                  status: WorkshopPersistenceStatus.idle,
                  hasSecret: hasSecret,
                  secretCount: hasSecret ? 1 : 0,
                  secretProtection: SecretProtectionStatus.unavailable,
                  migrationAttempted: true,
                  migrationSucceeded: false,
                  errorCode: 'secure_storage_unavailable',
                ),
              );
            }
          } else {
            _updateRemotePersistence(
              WorkshopPersistenceEntry(
                status: WorkshopPersistenceStatus.idle,
                hasSecret: hasSecret,
                secretCount: hasSecret ? 1 : 0,
                secretProtection: !hasSecret
                    ? SecretProtectionStatus.none
                    : (remoteDecryptFailed
                        ? SecretProtectionStatus.migrationFailed
                        : (_credentialStore.isHardwareOrOsProtected
                            ? SecretProtectionStatus.protected
                            : SecretProtectionStatus.unavailable)),
                errorCode: remoteDecryptFailed ? 'secret_decrypt_failed' : '',
              ),
            );
          }
        }
      } catch (e) {
        _updateRemotePersistence(
          WorkshopPersistenceEntry(
            status: WorkshopPersistenceStatus.failed,
            lastError: LogRedactor.sanitizeError(e),
            errorCode: 'settings_load_failed',
          ),
        );
      }
    }
  }

  Future<void> _saveProfilesList(
    List<SubscriptionProfile> profilesToSave, {
    String? activeProfileIdOverride,
  }) async {
    if (_profilesLoadFailed) {
      throw StateError('订阅索引文件加载失败，已阻止覆盖以保护原有数据');
    }
    final nextSealedUrls = Map<String, String>.from(_sealedUrlByProfileId);
    final serializedProfiles = <Map<String, dynamic>>[];
    for (final p in profilesToSave) {
      final json = p.toJson();
      final rawUrl = (json['url'] as String?) ?? '';
      if (rawUrl.isNotEmpty && _credentialStore.isHardwareOrOsProtected) {
        final sealed = await _credentialStore.protect(rawUrl);
        if (sealed == null || sealed.isEmpty) {
          // Fail closed: never silently downgrade a protected subscription URL to plaintext.
          throw StateError('系统密钥库加密订阅地址失败，已拒绝明文落盘');
        }
        nextSealedUrls[p.id] = sealed;
        json['url'] = '';
        json['urlEnc'] = sealed;
      } else if (rawUrl.isEmpty) {
        final retained = nextSealedUrls[p.id];
        if (retained != null && retained.isNotEmpty) {
          // Preserve encrypted URL when a transient OS decrypt failure occurred at load.
          json['url'] = '';
          json['urlEnc'] = retained;
        }
      } else {
        nextSealedUrls.remove(p.id);
      }
      serializedProfiles.add(json);
    }
    await _atomicWriteText(
      _profilesIndexFile,
      const JsonEncoder.withIndent('  ').convert({
        'activeProfileId': activeProfileIdOverride ?? _activeProfileId,
        'profiles': serializedProfiles,
      }),
    );
    _sealedUrlByProfileId
      ..clear()
      ..addAll(nextSealedUrls);
  }

  Future<void> _saveProfiles() => _saveProfilesList(_profiles);

  Future<void> _saveBackups() async {
    if (_backupsLoadFailed) {
      throw StateError('备份索引文件加载失败，已阻止覆盖以保护原有数据');
    }
    await _atomicWriteText(
      _backupsIndexFile,
      const JsonEncoder.withIndent('  ').convert([
        for (final b in _backups) b.toJson(),
      ]),
    );
  }

  Future<void> _saveOverrides() async {
    if (_overridesLoadFailed) {
      throw StateError('覆写索引文件加载失败，已阻止覆盖以保护原有数据');
    }
    await _atomicWriteText(
      _overridesFile,
      const JsonEncoder.withIndent('  ').convert([
        for (final o in _overrides) o.toJson(),
      ]),
    );
  }

  void _updateRecipesPersistence(WorkshopPersistenceEntry entry) {
    _workshopPersistenceState = WorkshopPersistenceState(
      remoteSubStore: _workshopPersistenceState.remoteSubStore,
      recipes: entry,
      secretBackendLabel: _credentialStore.backendLabel,
      osProtectionAvailable: _credentialStore.isHardwareOrOsProtected,
    );
  }

  void _updateRemotePersistence(WorkshopPersistenceEntry entry) {
    _workshopPersistenceState = WorkshopPersistenceState(
      remoteSubStore: entry,
      recipes: _workshopPersistenceState.recipes,
      secretBackendLabel: _credentialStore.backendLabel,
      osProtectionAvailable: _credentialStore.isHardwareOrOsProtected,
    );
  }

  Future<String> _protectRequiredSecret(String value, String label) async {
    if (!_credentialStore.isHardwareOrOsProtected) {
      throw StateError('当前环境不支持系统级安全存储，已阻止以明文保存$label');
    }
    final sealed = await _credentialStore.protect(value);
    if (sealed == null || sealed.isEmpty) {
      throw StateError('$label加密失败，已阻止以明文保存');
    }
    return sealed;
  }

  Future<String> _serializeRecipes(List<SubStoreRecipe> recipes) async {
    final sealedMap = <String, String>{};
    final out = <Map<String, dynamic>>[];
    for (final r in recipes) {
      final serializedSources = <Map<String, dynamic>>[];
      for (final s in r.sources) {
        String enc = '';
        if (s.inlineText.isNotEmpty) {
          enc = await _protectRequiredSecret(s.inlineText, '内联订阅凭据');
          sealedMap[s.id] = enc;
        } else if (_undecryptedInlineSourceIds.contains(s.id) &&
            (_sealedInlineBySourceId[s.id]?.isNotEmpty ?? false)) {
          // Preserve encrypted inline secret after a transient decrypt failure (T4-P1-05).
          enc = _sealedInlineBySourceId[s.id]!;
          sealedMap[s.id] = enc;
        }
        serializedSources.add(s.toPersistedJson(inlineTextEnc: enc));
      }
      out.add({
        'id': r.id,
        'name': r.name,
        'sources': serializedSources,
        'operators': [for (final o in r.operators) o.toJson()],
        'conflictPolicy': r.conflictPolicy.name,
        'outputFormat': r.outputFormat.name,
        if (r.updatedAt != null) 'updatedAt': r.updatedAt!.toIso8601String(),
      });
    }
    _pendingSealedInlineBySourceId = sealedMap;
    return const JsonEncoder.withIndent('  ').convert(out);
  }

  Map<String, String>? _pendingSealedInlineBySourceId;

  Future<({String jsonText, String sealedApiToken})> _serializeSettings({
    required GeoXSettings geo,
    required RemoteSubStoreSettings remote,
    bool preserveExistingSealedToken = false,
  }) async {
    String sealedToken = '';
    if (preserveExistingSealedToken &&
        remote.apiToken.trim().isEmpty &&
        _sealedRemoteApiToken.isNotEmpty) {
      sealedToken = _sealedRemoteApiToken;
    } else if (remote.apiToken.trim().isNotEmpty) {
      sealedToken = await _protectRequiredSecret(
        remote.apiToken.trim(),
        '远端 Sub-Store API 令牌',
      );
    }
    final jsonText = const JsonEncoder.withIndent('  ').convert({
      'geo': geo.toJson(),
      'remoteSubStore': remote.toPersistedJson(apiTokenEnc: sealedToken),
    });
    return (jsonText: jsonText, sealedApiToken: sealedToken);
  }

  Future<void> _atomicWriteText(
    File target,
    String content, {
    bool updatePrevious = true,
  }) {
    final overrideWriter = debugWriteFile;
    if (overrideWriter != null) {
      return _trackOp(overrideWriter(target, content));
    }
    final key = target.path.toLowerCase();
    final prev = _writeQueues[key] ?? Future<void>.value();
    final completer = Completer<void>();
    final next = prev.catchError((_) {}).then((_) async {
      await target.parent.create(recursive: true);
      if (updatePrevious && target.existsSync()) {
        try {
          final existingText = await target.readAsString();
          var existingGood = existingText.isNotEmpty;
          if (existingGood && target.path.toLowerCase().endsWith('.json')) {
            try {
              jsonDecode(existingText);
            } catch (_) {
              existingGood = false;
            }
          }
          if (existingGood) {
            final prevFile = File('${target.path}.previous');
            final seqPrev = ++_tmpSeq;
            final tmpPrev = File(
              '${prevFile.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}_$seqPrev.tmp',
            );
            try {
              await tmpPrev.writeAsString(existingText, flush: true);
              await tmpPrev.rename(prevFile.path);
            } catch (_) {
              if (await tmpPrev.exists()) {
                try {
                  await tmpPrev.delete();
                } catch (_) {}
              }
            }
          }
        } catch (_) {}
      }
      final seq = ++_tmpSeq;
      final tmp = File(
        '${target.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}_$seq.tmp',
      );
      try {
        await tmp.writeAsString(content, flush: true);
        await tmp.rename(target.path);
      } catch (e) {
        if (await tmp.exists()) {
          await tmp.delete();
        }
        rethrow;
      }
    });
    _writeQueues[key] = next;
    _trackOp(next).then(
      (_) {
        if (identical(_writeQueues[key], next)) {
          _writeQueues.remove(key);
        }
        completer.complete();
      },
      onError: (Object e, StackTrace st) {
        if (identical(_writeQueues[key], next)) {
          _writeQueues.remove(key);
        }
        completer.completeError(e, st);
      },
    );
    return completer.future;
  }

  void _updateYamlCache(String path, String content, {FileStat? stat}) {
    final key = path.toLowerCase();
    final oldMeta = _yamlCacheMeta.remove(key);
    if (oldMeta != null) {
      _yamlCacheTotalBytes -= oldMeta.byteLength;
    }
    _yamlCache.remove(key);
    FileStat? resolvedStat = stat;
    if (resolvedStat == null) {
      try {
        final f = File(path);
        if (f.existsSync()) resolvedStat = f.statSync();
      } catch (_) {}
    }
    final byteLen = resolvedStat?.size ?? utf8.encode(content).length;
    if (byteLen > _maxYamlCacheBytes) {
      // Do not evict everything to store a single huge document.
      return;
    }
    _yamlCache[key] = content;
    _yamlCacheMeta[key] = _CachedYamlMeta(
      content: content,
      sha256: sha256Hex(content),
      byteLength: byteLen,
      modifiedAtUtc: resolvedStat?.modified.toUtc(),
    );
    _yamlCacheTotalBytes += byteLen;
    while (_yamlCache.length > _maxYamlCacheEntries ||
        _yamlCacheTotalBytes > _maxYamlCacheBytes) {
      final oldestKey = _yamlCache.keys.first;
      _yamlCache.remove(oldestKey);
      final removed = _yamlCacheMeta.remove(oldestKey);
      if (removed != null) _yamlCacheTotalBytes -= removed.byteLength;
    }
  }

  void _evictYamlCache(String path) {
    final key = path.toLowerCase();
    _yamlCache.remove(key);
    final removed = _yamlCacheMeta.remove(key);
    if (removed != null) _yamlCacheTotalBytes -= removed.byteLength;
  }

  SubscriptionProfile? getProfileById(String id) {
    for (final p in _profiles) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Reads profile YAML with disk freshness validation (Codex B #3).
  /// Pass [bypassCache] = `true` to always read fresh bytes from disk.
  Future<String> readProfileYaml(
    String profileId, {
    bool bypassCache = false,
  }) async {
    final p = getProfileById(profileId);
    if (p == null) return '';
    final key = p.cachedYamlPath.toLowerCase();
    final f = _requireSafeProfileFile(p.cachedYamlPath);
    if (!bypassCache) {
      final meta = _yamlCacheMeta[key];
      if (meta != null) {
        try {
          if (!await f.exists()) {
            _evictYamlCache(p.cachedYamlPath);
            return '';
          }
          final st = await f.stat();
          final mtimeUtc = st.modified.toUtc();
          final sameSize = st.size == meta.byteLength;
          final sameMtime = meta.modifiedAtUtc != null &&
              mtimeUtc == meta.modifiedAtUtc;
          if (sameSize && sameMtime) {
            return meta.content;
          }
        } catch (_) {}
      }
    }
    return _trackOp(() async {
      if (!await f.exists()) {
        _evictYamlCache(p.cachedYamlPath);
        return '';
      }
      final bytes = await f.readAsBytes();
      final text = utf8.decode(bytes);
      FileStat? st;
      try {
        st = await f.stat();
      } catch (_) {}
      if (!_disposed) {
        _updateYamlCache(p.cachedYamlPath, text, stat: st);
      }
      return text;
    }());
  }

  // ---------------------------------------------------------------------------
  // Subscriptions: Import, Update, Edit, Duplicate, Delete, Switch
  // ---------------------------------------------------------------------------

  /// Imports a remote URL subscription via controlled HTTP(S) request.
  /// Parses real `Subscription-Userinfo` header (missing fields stay `null` / 未知).
  Future<SubscriptionProfile> importFromUrl({
    required String url,
    String name = '',
    String userAgent = SubscriptionProfile.defaultUserAgent,
    int timeoutSeconds = 15,
    bool autoUpdate = false,
    int updateIntervalMinutes = 360,
    bool autoUpdateOnStart = false,
  }) async {
    final trimmedUrl = url.trim();
    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const FormatException('请输入有效的 HTTP/HTTPS 订阅链接');
    }
    LogRedactor.registerSensitiveValue(trimmedUrl);

    final _FetchedSubscription fetched;
    try {
      fetched = await _fetchSubscriptionHttp(
        uri: uri,
        userAgent: userAgent,
        timeoutSeconds: timeoutSeconds,
      );
    } catch (e) {
      if (e is FormatException) {
        throw FormatException(
          LogRedactor.sanitizeError(e.message, extraSecrets: [trimmedUrl]),
        );
      }
      if (e is HttpException) {
        throw HttpException(
          LogRedactor.sanitizeError(e.message, extraSecrets: [trimmedUrl]),
        );
      }
      throw HttpException(
        LogRedactor.sanitizeError(e, extraSecrets: [trimmedUrl]),
      );
    }

    final normalizedYaml = _normalizeDownloadedBodyToYaml(
      fetched.body,
      profileName: name.trim().isNotEmpty ? name.trim() : uri.host,
    );
    final validation = await validateMihomoYamlAsync(
      normalizedYaml,
      includeParsedMap: false,
    );
    if (!validation.isValid) {
      final firstErr = validation.diagnostics.firstOrNull?.message ?? '无效 YAML';
      throw FormatException('订阅内容校验失败：$firstErr');
    }

    final id = _generateId('sub');
    final yamlFile = File('${_profilesDir.path}${Platform.pathSeparator}$id.yaml');
    await _atomicWriteText(yamlFile, normalizedYaml);
    _updateYamlCache(yamlFile.path, normalizedYaml);

    final resolvedName = name.trim().isNotEmpty
        ? name.trim()
        : (fetched.suggestedName.isNotEmpty ? fetched.suggestedName : uri.host);
    final now = DateTime.now();

    final profile = SubscriptionProfile(
      id: id,
      name: resolvedName,
      sourceType: SubscriptionSourceType.remoteUrl,
      cachedYamlPath: yamlFile.path,
      url: trimmedUrl,
      updatedAt: now,
      lastAttemptAt: now,
      lastUpdateSucceeded: true,
      autoUpdate: autoUpdate,
      updateIntervalMinutes: updateIntervalMinutes,
      autoUpdateOnStart: autoUpdateOnStart,
      userAgent: userAgent.trim().isNotEmpty
          ? userAgent.trim()
          : SubscriptionProfile.defaultUserAgent,
      timeoutSeconds: timeoutSeconds.clamp(3, 120),
      userinfo: fetched.userinfo,
      updateIntervalHeaderHours: fetched.updateIntervalHours,
      webPageUrl: fetched.webPageUrl,
      supportUrl: fetched.supportUrl,
      proxyCount: validation.proxyCount,
      groupCount: validation.groupCount,
      ruleCount: validation.ruleCount,
      unknownTopLevelKeys: validation.unknownTopLevelKeys,
    );

    final nextActiveId =
        _activeProfileId.isEmpty ? profile.id : _activeProfileId;
    final candidate = List<SubscriptionProfile>.from(_profiles)..add(profile);
    try {
      await _saveProfilesList(candidate, activeProfileIdOverride: nextActiveId);
    } catch (_) {
      try {
        if (yamlFile.existsSync()) await yamlFile.delete();
      } catch (_) {}
      _evictYamlCache(yamlFile.path);
      rethrow;
    }
    _profiles
      ..clear()
      ..addAll(candidate);
    _activeProfileId = nextActiveId;
    await _indexProfileYamlAsync(profile, normalizedYaml);
    if (_activeProfileId == profile.id) {
      await _syncActiveProfileToSession(applyIfRunning: false);
    }
    _safeNotify();
    return profile;
  }

  /// Imports a local YAML file by copying it into isolated storage (never
  /// modifying the user's original file).
  Future<SubscriptionProfile> importFromLocalFile({
    required String filePath,
    String name = '',
  }) async {
    final file = File(filePath.trim());
    if (!file.existsSync()) {
      throw FileSystemException('本地 YAML 文件不存在', filePath);
    }
    final raw = await file.readAsString();
    final fallbackName = file.uri.pathSegments.isNotEmpty
        ? file.uri.pathSegments.last.replaceAll(RegExp(r'\.(ya?ml)$', caseSensitive: false), '')
        : '本地配置';
    return _importRawContent(
      rawContent: raw,
      name: name.trim().isNotEmpty ? name.trim() : fallbackName,
      sourceType: SubscriptionSourceType.localFile,
      localSourcePath: file.path,
    );
  }

  /// Imports pasted YAML text, Base64 subscription, or proxy share links.
  Future<SubscriptionProfile> importFromText({
    required String text,
    String name = '',
    SubscriptionSourceType? forceSourceType,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('粘贴内容为空');
    }
    final isLinks = forceSourceType == SubscriptionSourceType.shareLinks ||
        ShareLinkCodec.looksLikeShareLinks(trimmed);
    return _importRawContent(
      rawContent: trimmed,
      name: name.trim().isNotEmpty ? name.trim() : (isLinks ? '分享链接导入' : '粘贴配置'),
      sourceType: isLinks
          ? SubscriptionSourceType.shareLinks
          : (forceSourceType ?? SubscriptionSourceType.pastedText),
    );
  }

  Future<SubscriptionProfile> _importRawContent({
    required String rawContent,
    required String name,
    required SubscriptionSourceType sourceType,
    String localSourcePath = '',
    String subStoreRecipeId = '',
  }) async {
    final yamlText = sourceType == SubscriptionSourceType.shareLinks
        ? _normalizeDownloadedBodyToYaml(rawContent, profileName: name)
        : rawContent;
    final validation = await validateMihomoYamlAsync(
      yamlText,
      includeParsedMap: false,
    );
    if (!validation.isValid) {
      final firstErr = validation.diagnostics.firstOrNull?.message ?? '无效 YAML';
      throw FormatException('配置校验失败：$firstErr');
    }
    final id = _generateId('sub');
    final yamlFile = File('${_profilesDir.path}${Platform.pathSeparator}$id.yaml');
    await _atomicWriteText(yamlFile, yamlText);
    _updateYamlCache(yamlFile.path, yamlText);
    final now = DateTime.now();
    final profile = SubscriptionProfile(
      id: id,
      name: name,
      sourceType: sourceType,
      cachedYamlPath: yamlFile.path,
      localSourcePath: localSourcePath,
      subStoreRecipeId: subStoreRecipeId,
      updatedAt: now,
      lastAttemptAt: now,
      lastUpdateSucceeded: true,
      proxyCount: validation.proxyCount,
      groupCount: validation.groupCount,
      ruleCount: validation.ruleCount,
      unknownTopLevelKeys: validation.unknownTopLevelKeys,
    );
    _profiles.add(profile);
    await _indexProfileYamlAsync(profile, yamlText);
    if (_activeProfileId.isEmpty) _activeProfileId = profile.id;
    await _saveProfiles();
    if (_activeProfileId == profile.id) {
      await _syncActiveProfileToSession(applyIfRunning: false);
    }
    _safeNotify();
    return profile;
  }

  /// Updates a remote URL subscription atomically.
  /// On ANY failure (timeout, HTTP error, empty body, invalid YAML), the
  /// previous working YAML and previous `Subscription-Userinfo` are kept intact!
  Future<({bool success, String message})> updateSubscription(String id) async {
    final idx = _profiles.indexWhere((p) => p.id == id);
    if (idx < 0) return (success: false, message: '未找到订阅');
    final profile = _profiles[idx];
    if (_updatingIds.contains(id)) {
      return (success: false, message: '正在更新中');
    }

    if (profile.sourceType == SubscriptionSourceType.localFile &&
        profile.localSourcePath.isNotEmpty) {
      _updatingIds.add(id);
      _safeNotify();
      try {
        final f = File(profile.localSourcePath);
        if (!f.existsSync()) {
          final currentIdx = _profiles.indexWhere((p) => p.id == id);
          if (currentIdx >= 0) {
            _profiles[currentIdx] = _profiles[currentIdx].copyWith(
              lastAttemptAt: DateTime.now(),
              lastUpdateSucceeded: false,
              lastError: '原本地文件不存在，已保留缓存配置',
            );
            await _saveProfiles();
          }
          return (success: false, message: '原本地文件不存在，已保留原有可用配置');
        }
        final raw = await f.readAsString();
        final val = await validateMihomoYamlAsync(raw, includeParsedMap: false);
        if (!val.isValid) {
          final err = val.diagnostics.firstOrNull?.message ?? '无效 YAML';
          final currentIdx = _profiles.indexWhere((p) => p.id == id);
          if (currentIdx >= 0) {
            _profiles[currentIdx] = _profiles[currentIdx].copyWith(
              lastAttemptAt: DateTime.now(),
              lastUpdateSucceeded: false,
              lastError: '本地文件校验失败（$err），已保留原有可用配置',
            );
            await _saveProfiles();
          }
          return (success: false, message: '本地文件无效，已保留原有可用配置');
        }
        final previousYaml = await readProfileYaml(id, bypassCache: true);
        final unchanged = previousYaml.isNotEmpty &&
            sha256Hex(previousYaml.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim()) ==
                sha256Hex(raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim());
        if (!unchanged) {
          await createBackup(profileId: id, reason: 'pre-update');
          await _atomicWriteText(File(profile.cachedYamlPath), raw);
          _updateYamlCache(profile.cachedYamlPath, raw);
        }
        final currentIdx = _profiles.indexWhere((p) => p.id == id);
        if (currentIdx < 0) {
          return (success: false, message: '订阅在更新过程中已被删除');
        }
        _profiles[currentIdx] = _profiles[currentIdx].copyWith(
          updatedAt: DateTime.now(),
          lastAttemptAt: DateTime.now(),
          lastUpdateSucceeded: true,
          lastError: '',
          proxyCount: val.proxyCount,
          groupCount: val.groupCount,
          ruleCount: val.ruleCount,
          unknownTopLevelKeys: val.unknownTopLevelKeys,
        );
        if (!unchanged) {
          await _indexProfileYamlAsync(_profiles[currentIdx], raw);
        }
        await _saveProfiles();
        if (_activeProfileId == id) {
          final cs = coreSession;
          if (unchanged &&
              cs != null &&
              cs.backend.isRunning &&
              cs.appliedProfileId == id) {
            return (success: true, message: '本地配置内容无变化，已保持当前连接与接管状态');
          }
          await _syncActiveProfileToSession(applyIfRunning: true);
        }
        return (success: true, message: '已重新载入本地文件');
      } catch (e) {
        final reason = LogRedactor.sanitizeError(e);
        final currentIdx = _profiles.indexWhere((p) => p.id == id);
        if (currentIdx >= 0) {
          _profiles[currentIdx] = _profiles[currentIdx].copyWith(
            lastAttemptAt: DateTime.now(),
            lastUpdateSucceeded: false,
            lastError: '本地文件读取失败（$reason），已保留原有可用配置',
          );
          await _saveProfiles();
        }
        return (success: false, message: '更新失败：$reason（已保留原有可用配置）');
      } finally {
        _updatingIds.remove(id);
        _safeNotify();
      }
    }

    if (!profile.isRemote || profile.url.trim().isEmpty) {
      return (success: false, message: '当前配置为本地/静态来源，不支持远程更新');
    }

    _updatingIds.add(id);
    _safeNotify();

    try {
      final uri = Uri.parse(profile.url.trim());
      final fetched = await _fetchSubscriptionHttp(
        uri: uri,
        userAgent: profile.userAgent,
        timeoutSeconds: profile.timeoutSeconds,
      );
      final candidateYaml = _normalizeDownloadedBodyToYaml(
        fetched.body,
        profileName: profile.name,
      );
      final val = await validateMihomoYamlAsync(
        candidateYaml,
        includeParsedMap: false,
      );
      if (!val.isValid) {
        final firstErr = val.diagnostics.firstOrNull?.message ?? 'YAML 无效';
        throw FormatException('YAML 校验失败：$firstErr');
      }

      // Re-check profile existence after async HTTP/validation (T1-P2-02).
      if (_profiles.indexWhere((p) => p.id == id) < 0) {
        return (success: false, message: '订阅在更新过程中已被删除');
      }

      // Compare normalized content before touching backups, disk, or live core.
      final previousYaml = await readProfileYaml(id, bypassCache: true);
      final unchanged = previousYaml.isNotEmpty &&
          sha256Hex(previousYaml.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim()) ==
              sha256Hex(candidateYaml.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim());
      if (!unchanged) {
        // Backup current working config BEFORE replacing
        await createBackup(profileId: id, reason: 'pre-update');
        final checkIdx = _profiles.indexWhere((p) => p.id == id);
        if (checkIdx < 0) {
          return (success: false, message: '订阅在更新过程中已被删除');
        }
        await _atomicWriteText(File(_profiles[checkIdx].cachedYamlPath), candidateYaml);
        _updateYamlCache(_profiles[checkIdx].cachedYamlPath, candidateYaml);
      }

      final currentIdx = _profiles.indexWhere((p) => p.id == id);
      if (currentIdx < 0) {
        return (success: false, message: '订阅在更新过程中已被删除');
      }
      final now = DateTime.now();
      // Strictly report what the server actually sent on this successful fetch
      // so missing metadata displays "未知" honestly!
      _profiles[currentIdx] = _profiles[currentIdx].copyWith(
        updatedAt: now,
        lastAttemptAt: now,
        lastUpdateSucceeded: true,
        lastError: '',
        userinfo: fetched.userinfo,
        updateIntervalHeaderHours: fetched.updateIntervalHours,
        clearUpdateIntervalHeader: fetched.updateIntervalHours == null,
        webPageUrl: fetched.webPageUrl,
        supportUrl: fetched.supportUrl,
        proxyCount: val.proxyCount,
        groupCount: val.groupCount,
        ruleCount: val.ruleCount,
        unknownTopLevelKeys: val.unknownTopLevelKeys,
      );
      if (!unchanged) {
        await _indexProfileYamlAsync(_profiles[currentIdx], candidateYaml);
      }
      await _saveProfiles();
      final finalIdx = _profiles.indexWhere((p) => p.id == id);
      if (_activeProfileId == id && finalIdx >= 0) {
        final cs = coreSession;
        if (unchanged &&
            cs != null &&
            cs.backend.isRunning &&
            cs.appliedProfileId == id) {
          // Only refresh metadata (userinfo) without bumping configRevision or reloading core.
          cs.setActiveProfileContext(
            profileId: _profiles[finalIdx].id,
            profileName: _profiles[finalIdx].name,
            configYamlPath: cs.defaultConfigYamlPath,
            userinfo: _profiles[finalIdx].userinfo,
            updateLiveNodeMap: false,
          );
          return (
            success: true,
            message: '更新成功，配置内容无变化，已保持当前连接与接管状态',
          );
        }
        final applied = await _syncActiveProfileToSession(applyIfRunning: true);
        if (!applied) {
          return (
            success: true,
            message: '更新已保存（${val.proxyCount} 节点 / ${val.ruleCount} 规则），但应用到运行中内核失败，原配置仍在生效',
          );
        }
      }
      return (success: true, message: '更新成功（${val.proxyCount} 节点 / ${val.ruleCount} 规则）');
    } catch (e) {
      final rawReason = e is TimeoutException
          ? '请求超时（${profile.timeoutSeconds}s）'
          : e.toString();
      final reason = LogRedactor.sanitizeError(
        rawReason,
        extraSecrets: [profile.url],
      );
      final currentIdx = _profiles.indexWhere((p) => p.id == id);
      if (currentIdx >= 0) {
        _profiles[currentIdx] = _profiles[currentIdx].copyWith(
          lastAttemptAt: DateTime.now(),
          lastUpdateSucceeded: false,
          lastError: '$reason；已保留原有可用配置',
        );
        await _saveProfiles();
      }
      return (success: false, message: '更新失败：$reason（已保留原有可用配置）');
    } finally {
      _updatingIds.remove(id);
      _safeNotify();
    }
  }

  Future<Map<String, bool>> updateAllRemoteSubscriptions() async {
    final results = <String, bool>{};
    for (final p in _profiles.toList()) {
      if (!p.isRemote) continue;
      final res = await updateSubscription(p.id);
      results[p.id] = res.success;
    }
    return results;
  }

  Future<void> runStartupAutoUpdates() async {
    for (final p in _profiles.toList()) {
      if (p.isRemote && p.autoUpdateOnStart) {
        await updateSubscription(p.id);
      }
    }
  }

  Future<void> _checkScheduledUpdates() async {
    final now = DateTime.now();
    for (final p in _profiles.toList()) {
      if (!p.isRemote || !p.autoUpdate || p.updateIntervalMinutes <= 0) continue;
      final last = p.lastAttemptAt ?? p.updatedAt;
      if (last == null ||
          now.difference(last).inMinutes >= p.updateIntervalMinutes) {
        await updateSubscription(p.id);
      }
    }
  }

  Future<void> editProfileMetadata({
    required String id,
    String? name,
    String? url,
    String? userAgent,
    int? timeoutSeconds,
    bool? autoUpdate,
    int? updateIntervalMinutes,
    bool? autoUpdateOnStart,
  }) async {
    final idx = _profiles.indexWhere((p) => p.id == id);
    if (idx < 0) return;
    final prevProfile = _profiles[idx];
    final prevUrl = prevProfile.url;
    final prevSourceKey = _profileNodeIndex[id]?.sourceKey;
    final updated = prevProfile.copyWith(
      name: name,
      url: url,
      userAgent: userAgent,
      timeoutSeconds: timeoutSeconds?.clamp(3, 120),
      autoUpdate: autoUpdate,
      updateIntervalMinutes: updateIntervalMinutes,
      autoUpdateOnStart: autoUpdateOnStart,
    );
    if (url != null) {
      if (url.trim().isNotEmpty) {
        LogRedactor.registerSensitiveValue(url.trim());
      }
    }
    final candidate = List<SubscriptionProfile>.from(_profiles);
    candidate[idx] = updated;
    final hadSealedUrl = _sealedUrlByProfileId.containsKey(id);
    final savedSealed = hadSealedUrl ? _sealedUrlByProfileId[id] : null;
    if (url != null && url.trim().isEmpty) {
      // Allow explicit URL clearing instead of resurrecting stale urlEnc (T1-P3-02).
      _sealedUrlByProfileId.remove(id);
    }
    try {
      await _saveProfilesList(candidate);
    } catch (_) {
      if (savedSealed != null) {
        _sealedUrlByProfileId[id] = savedSealed;
      }
      rethrow;
    }
    if (url != null && prevUrl.trim().isNotEmpty && prevUrl.trim() != url.trim()) {
      LogRedactor.unregisterSensitiveValue(prevUrl.trim());
    }
    final liveIdx = _profiles.indexWhere((p) => p.id == id);
    if (liveIdx >= 0) {
      _profiles[liveIdx] = updated;
    }
    final nextSourceKey = NodeExitIdentity.computeSourceKey(updated);
    if (prevSourceKey != nextSourceKey) {
      final cachedYaml = await readProfileYaml(id);
      _indexProfileYaml(updated, cachedYaml);
      if (_activeProfileId == id) {
        final idxEntry = _profileNodeIndex[id];
        _coreSession?.onActiveProfileConfigChanged(
          profileId: id,
          sourceKey: idxEntry?.sourceKey ?? nextSourceKey,
          nodeIdByName: idxEntry?.nodeIdByName ?? const {},
          updateLiveNodeMap: _coreSession?.backend.isRunning != true,
        );
      }
    }
    _safeNotify();
  }

  Future<SubscriptionProfile?> duplicateProfile(String id) async {
    final src = getProfileById(id);
    if (src == null) return null;
    final raw = await readProfileYaml(id);
    final newId = _generateId('sub');
    final newFile = File('${_profilesDir.path}${Platform.pathSeparator}$newId.yaml');
    await _atomicWriteText(newFile, raw);
    _updateYamlCache(newFile.path, raw);
    final copy = SubscriptionProfile(
      id: newId,
      name: '${src.name} (副本)',
      sourceType: src.sourceType,
      cachedYamlPath: newFile.path,
      url: src.url,
      localSourcePath: src.localSourcePath,
      updatedAt: DateTime.now(),
      lastUpdateSucceeded: src.lastUpdateSucceeded,
      autoUpdate: false,
      updateIntervalMinutes: src.updateIntervalMinutes,
      userAgent: src.userAgent,
      timeoutSeconds: src.timeoutSeconds,
      userinfo: src.userinfo,
      proxyCount: src.proxyCount,
      groupCount: src.groupCount,
      ruleCount: src.ruleCount,
      unknownTopLevelKeys: src.unknownTopLevelKeys,
    );
    final candidate = List<SubscriptionProfile>.from(_profiles)..add(copy);
    try {
      await _saveProfilesList(candidate);
    } catch (_) {
      try {
        if (newFile.existsSync()) await newFile.delete();
      } catch (_) {}
      _evictYamlCache(newFile.path);
      rethrow;
    }
    _profiles
      ..clear()
      ..addAll(candidate);
    _indexProfileYaml(copy, raw);
    _safeNotify();
    return copy;
  }

  Future<void> deleteProfile(String id) async {
    final idx = _profiles.indexWhere((p) => p.id == id);
    if (idx < 0) return;
    final removed = _profiles.removeAt(idx);
    _profileNodeIndex.remove(id);
    _sealedUrlByProfileId.remove(id);
    _profileRevisions.remove(id);
    if (removed.url.trim().isNotEmpty) {
      LogRedactor.unregisterSensitiveValue(removed.url.trim());
    }
    _evictYamlCache(removed.cachedYamlPath);
    try {
      final f = _requireSafeProfileFile(removed.cachedYamlPath);
      if (f.existsSync()) await f.delete();
    } catch (_) {}
    if (_activeProfileId == id) {
      _activeProfileId = _profiles.isNotEmpty ? _profiles.first.id : '';
    }
    await _saveProfiles();
    await _syncActiveProfileToSession(applyIfRunning: true);
    _safeNotify();
  }

  /// Resolves the active profile's real YAML path on disk (compiling enabled
  /// overrides to `active_compiled.yaml` when present). Returns `null` only if
  /// no active profile exists or its cached YAML file is missing.
  Future<String?> resolveActiveConfigPath({bool compileOverrides = true}) async {
    final active = activeProfile;
    if (active == null || active.cachedYamlPath.isEmpty) return null;
    if (!File(active.cachedYamlPath).existsSync()) return null;

    if (compileOverrides) {
      final hasEnabledOverrides = _overrides.any(
        (o) =>
            o.enabled &&
            (o.scope == ConfigOverrideScope.global || o.profileId == active.id),
      );
      if (hasEnabledOverrides) {
        final compiled = await compileProfile(active.id);
        if (compiled.canApply) {
          final compiledFile =
              File('$storageDir${Platform.pathSeparator}active_compiled.yaml');
          await _atomicWriteText(compiledFile, compiled.compiledYaml);
          return compiledFile.path;
        }
      }
    }
    return active.cachedYamlPath;
  }

  /// Pushes the active subscription metadata & real YAML path into [coreSession]
  /// so starting the core never falls back to the empty DIRECT/REJECT baseline.
  /// When [applyIfRunning] is true and the core is already running, reloads the
  /// core with the new active profile YAML and saved node selections.
  Future<_ProfileNodeIndex> _effectiveNodeIndexForActive(
    SubscriptionProfile active,
    String? resolvedPath,
  ) async {
    final sourceKey =
        _profileNodeIndex[active.id]?.sourceKey ??
        NodeExitIdentity.computeSourceKey(active);
    if (resolvedPath != null && resolvedPath != active.cachedYamlPath) {
      try {
        final compiledFile = File(resolvedPath);
        if (compiledFile.existsSync()) {
          final yamlText = await compiledFile.readAsString();
          final nodeIdByName = <String, String>{};
          for (final p in LosslessYamlConfigEditor.readProxies(yamlText)) {
            final name = (p['name'] as String?)?.trim() ?? '';
            if (name.isEmpty) continue;
            final nodeId = NodeExitIdentity.computeNodeId(
              sourceKey: sourceKey,
              proxy: p,
            );
            if (nodeId != null) nodeIdByName[name] = nodeId;
          }
          return _ProfileNodeIndex(
            sourceKey: sourceKey,
            nodeIdByName: Map<String, String>.unmodifiable(nodeIdByName),
          );
        }
      } catch (_) {}
    }
    final existing = _profileNodeIndex[active.id];
    if (existing != null) return existing;
    final yamlText = await readProfileYaml(active.id);
    _indexProfileYaml(active, yamlText);
    return _profileNodeIndex[active.id] ??
        _ProfileNodeIndex(sourceKey: sourceKey, nodeIdByName: const {});
  }

  Future<bool> _syncActiveProfileToSession({
    required bool applyIfRunning,
  }) async {
    final cs = coreSession;
    if (cs == null) return true;
    final active = activeProfile;
    if (active == null) {
      cs.setActiveProfileContext(
        profileId: '',
        profileName: '',
        configYamlPath: null,
        userinfo: null,
        sourceKey: '',
        nodeIdByName: const {},
      );
      return true;
    }
    final resolvedPath = await resolveActiveConfigPath(compileOverrides: true);
    final effectiveIdx = await _effectiveNodeIndexForActive(active, resolvedPath);
    final willApplyLive =
        applyIfRunning && cs.backend.isRunning && resolvedPath != null;
    cs.setActiveProfileContext(
      profileId: active.id,
      profileName: active.name,
      configYamlPath: resolvedPath,
      userinfo: active.userinfo,
      sourceKey: effectiveIdx.sourceKey,
      nodeIdByName: effectiveIdx.nodeIdByName,
      updateLiveNodeMap: !willApplyLive,
    );
    if (willApplyLive) {
      return cs.applyActiveProfileConfig(
        profileId: active.id,
        yamlPath: resolvedPath,
        sourceKey: effectiveIdx.sourceKey,
        nodeIdByName: effectiveIdx.nodeIdByName,
      );
    }
    return true;
  }

  Future<void> setActiveProfile(
    String id, {
    bool applyToCore = true,
  }) async {
    if (_profiles.every((p) => p.id != id)) return;
    _activeProfileId = id;
    await _saveProfiles();
    await _syncActiveProfileToSession(applyIfRunning: applyToCore);
    _safeNotify();
  }

  // ---------------------------------------------------------------------------
  // Config Editing, Overrides, Scripts, Diff Preview, Backup & Rollback
  // ---------------------------------------------------------------------------

  /// Creates a backup snapshot with explicit status distinguishing missing source
  /// from write/IO errors (Codex B #4).
  Future<BackupCreateResult> createBackupDetailed({
    required String profileId,
    required String reason,
  }) async {
    final profile = getProfileById(profileId);
    if (profile == null) {
      return const BackupCreateResult(
        status: BackupStageStatus.sourceMissing,
        errorCode: 'profile_not_found',
        errorMessage: '未找到目标配置',
      );
    }
    File src;
    try {
      src = _requireSafeProfileFile(profile.cachedYamlPath);
    } catch (e) {
      return BackupCreateResult(
        status: BackupStageStatus.failed,
        errorCode: 'backup_source_invalid',
        errorMessage: LogRedactor.sanitizeError(e),
      );
    }
    if (!src.existsSync()) {
      return const BackupCreateResult(
        status: BackupStageStatus.sourceMissing,
        errorCode: 'backup_source_missing',
        errorMessage: '源配置文件不存在，无法创建备份',
      );
    }
    try {
      final bytes = await src.readAsBytes();
      final content = utf8.decode(bytes);
      final val = await validateMihomoYamlAsync(
        content,
        includeParsedMap: false,
      );
      final backupId = _generateId('bak');
      final dir =
          Directory('${_backupsDir.path}${Platform.pathSeparator}$profileId');
      await dir.create(recursive: true);
      final dst = File('${dir.path}${Platform.pathSeparator}$backupId.yaml');
      await _atomicWriteText(dst, content);
      final entry = ConfigBackupEntry(
        id: backupId,
        profileId: profileId,
        createdAt: DateTime.now(),
        reason: reason,
        sha256: sha256BytesHex(bytes),
        byteLength: bytes.length,
        backupPath: dst.path,
        proxyCount: val.proxyCount,
        groupCount: val.groupCount,
        ruleCount: val.ruleCount,
      );
      _backups.insert(0, entry);

      final forProfile =
          _backups.where((b) => b.profileId == profileId).toList();
      if (forProfile.length > maxBackupsPerProfile) {
        for (final stale in forProfile.sublist(maxBackupsPerProfile)) {
          _backups.remove(stale);
          try {
            final f = _requireSafeBackupFile(stale.backupPath);
            if (f.existsSync()) await f.delete();
          } catch (_) {}
        }
      }
      await _saveBackups();
      _safeNotify();
      return BackupCreateResult(
        status: BackupStageStatus.succeeded,
        entry: entry,
      );
    } catch (e) {
      return BackupCreateResult(
        status: BackupStageStatus.failed,
        errorCode: 'backup_write_failed',
        errorMessage: LogRedactor.sanitizeError(e),
      );
    }
  }

  Future<ConfigBackupEntry?> createBackup({
    required String profileId,
    required String reason,
  }) async {
    final res = await createBackupDetailed(profileId: profileId, reason: reason);
    return res.entry;
  }

  List<ConfigBackupEntry> backupsForProfile(String profileId) =>
      _backups.where((b) => b.profileId == profileId).toList(growable: false);

  Future<String> readBackupContent(ConfigBackupEntry backup) async {
    final f = _requireSafeBackupFile(backup.backupPath);
    if (!f.existsSync()) return '';
    return f.readAsString();
  }

  /// Single-read integrity-verified backup restoration (Codex B #2).
  Future<BackupRestoreResult> restoreBackupVerified(
    String backupId, {
    bool applyToCore = false,
    int? expectedSourceRevision,
    String? expectedSourceSha256,
    String? expectedOverrideSetSha256,
    bool requireBackup = false,
  }) async {
    final entry = _backups.where((b) => b.id == backupId).firstOrNull;
    if (entry == null) {
      final res = BackupRestoreResult(
        success: false,
        status: BackupRestoreStatus.notFound,
        backupId: backupId,
        profileId: '',
        integrityVerified: false,
        errorCode: 'backup_not_found',
        message: '未找到备份记录',
      );
      _lastBackupRestoreResult = res;
      return res;
    }

    final File f;
    try {
      f = _requireSafeBackupFile(entry.backupPath);
    } catch (e) {
      final res = BackupRestoreResult(
        success: false,
        status: BackupRestoreStatus.fileMissing,
        backupId: entry.id,
        profileId: entry.profileId,
        expectedSha256: entry.sha256,
        integrityVerified: false,
        errorCode: 'backup_path_invalid',
        message: '备份文件路径异常：${LogRedactor.sanitizeError(e)}',
      );
      _lastBackupRestoreResult = res;
      return res;
    }

    if (!f.existsSync()) {
      final res = BackupRestoreResult(
        success: false,
        status: BackupRestoreStatus.fileMissing,
        backupId: entry.id,
        profileId: entry.profileId,
        expectedSha256: entry.sha256,
        integrityVerified: false,
        errorCode: 'backup_file_missing',
        message: '备份文件已丢失',
      );
      _lastBackupRestoreResult = res;
      return res;
    }

    final List<int> bytes;
    try {
      bytes = await f.readAsBytes();
    } catch (e) {
      final res = BackupRestoreResult(
        success: false,
        status: BackupRestoreStatus.fileMissing,
        backupId: entry.id,
        profileId: entry.profileId,
        expectedSha256: entry.sha256,
        integrityVerified: false,
        errorCode: 'backup_read_failed',
        message: '读取备份文件失败：${LogRedactor.sanitizeError(e)}',
      );
      _lastBackupRestoreResult = res;
      return res;
    }

    final actualSha = sha256BytesHex(bytes);
    final expectedSha = entry.sha256.trim().toLowerCase();
    final lengthOk = entry.byteLength <= 0 || bytes.length == entry.byteLength;
    if (expectedSha.isEmpty ||
        actualSha.toLowerCase() != expectedSha ||
        !lengthOk) {
      final res = BackupRestoreResult(
        success: false,
        status: BackupRestoreStatus.hashMismatch,
        backupId: entry.id,
        profileId: entry.profileId,
        expectedSha256: entry.sha256,
        actualSha256: actualSha,
        byteLength: bytes.length,
        integrityVerified: false,
        errorCode: 'backup_integrity_mismatch',
        message: '备份完整性校验失败（内容与登记 SHA-256 或长度不一致），已阻止恢复',
      );
      _lastBackupRestoreResult = res;
      return res;
    }

    final String content;
    try {
      content = utf8.decode(bytes);
    } catch (_) {
      final res = BackupRestoreResult(
        success: false,
        status: BackupRestoreStatus.validationFailed,
        backupId: entry.id,
        profileId: entry.profileId,
        expectedSha256: entry.sha256,
        actualSha256: actualSha,
        byteLength: bytes.length,
        integrityVerified: true,
        errorCode: 'backup_utf8_invalid',
        message: '备份文件不是有效的 UTF-8 文本，已阻止恢复',
      );
      _lastBackupRestoreResult = res;
      return res;
    }

    final detail = await saveProfileYamlDetailed(
      profileId: entry.profileId,
      newYaml: content,
      reason: 'pre-restore',
      applyToCore: applyToCore,
      expectedSourceRevision: expectedSourceRevision,
      expectedSourceSha256: expectedSourceSha256,
      expectedOverrideSetSha256: expectedOverrideSetSha256,
      requireBackup: requireBackup,
    );

    final status = detail.success
        ? BackupRestoreStatus.restored
        : (detail.conflictDetected
            ? BackupRestoreStatus.versionConflict
            : (detail.applyStatus == ApplyStageStatus.blockedByBackup
                ? BackupRestoreStatus.backupFailed
                : (detail.validationStatus == ValidationStageStatus.failed
                    ? BackupRestoreStatus.validationFailed
                    : (detail.rollbackStatus == ConfigRollbackStatus.succeeded
                        ? BackupRestoreStatus.rollbackSucceeded
                        : (detail.rollbackStatus == ConfigRollbackStatus.failed
                            ? BackupRestoreStatus.rollbackFailed
                            : BackupRestoreStatus.applyFailed)))));

    final res = BackupRestoreResult(
      success: detail.success,
      status: status,
      backupId: entry.id,
      profileId: entry.profileId,
      expectedSha256: entry.sha256,
      actualSha256: actualSha,
      byteLength: bytes.length,
      preRestoreBackupId: detail.backupId,
      integrityVerified: true,
      applyDetail: detail,
      errorCode: detail.errorCode,
      message: detail.success
          ? '已通过完整性校验并恢复至快照 ${entry.id}'
          : detail.message,
    );
    _lastBackupRestoreResult = res;
    return res;
  }

  /// Restores a profile from a specific backup (automatically backing up the
  /// current version first so restore itself is reversible).
  Future<({bool success, String message})> restoreBackup(
    String backupId, {
    bool applyToCore = false,
  }) async {
    final res = await restoreBackupVerified(
      backupId,
      applyToCore: applyToCore,
    );
    return (success: res.success, message: res.message);
  }

  /// Detailed version-checked save/apply with explicit backup, validation,
  /// apply, and rollback stages (Codex B #3, #4).
  Future<ConfigApplyDetailedResult> saveProfileYamlDetailed({
    required String profileId,
    required String newYaml,
    String reason = 'pre-save',
    bool applyToCore = false,
    int? expectedSourceRevision,
    String? expectedSourceSha256,
    int? expectedOverrideRevision,
    String? expectedOverrideSetSha256,
    bool requireBackup = false,
  }) async {
    final nowUtc = DateTime.now().toUtc();
    final idx = _profiles.indexWhere((p) => p.id == profileId);
    if (idx < 0) {
      final res = ConfigApplyDetailedResult(
        success: false,
        profileId: profileId,
        isFirstApply: false,
        backupStatus: BackupStageStatus.skipped,
        validationStatus: ValidationStageStatus.skipped,
        applyStatus: ApplyStageStatus.notAttempted,
        rollbackStatus: ConfigRollbackStatus.notNeeded,
        errorCode: 'profile_not_found',
        message: '未找到配置',
        completedAt: nowUtc,
      );
      _lastConfigApplyDetail = res;
      return res;
    }
    final profile = _profiles[idx];

    final livePreviousYaml = await readProfileYaml(profileId, bypassCache: true);
    final liveSourceSha =
        livePreviousYaml.isEmpty ? '' : sha256Hex(livePreviousYaml);
    final liveSourceRev = profileRevisionOf(profileId);
    final liveOverrideSha = overrideSetSha256ForProfile(profileId);
    final isFirstSave = livePreviousYaml.isEmpty;

    String? conflictReason;
    if (expectedSourceRevision != null &&
        expectedSourceRevision != liveSourceRev) {
      conflictReason = '配置修订号已变更（预期 $expectedSourceRevision，当前 $liveSourceRev）';
    } else if (expectedSourceSha256 != null &&
        expectedSourceSha256.trim().toLowerCase() !=
            liveSourceSha.toLowerCase()) {
      conflictReason = '磁盘配置内容已被外部或管理器修改';
    } else if (expectedOverrideRevision != null &&
        expectedOverrideRevision != _overrideRevision) {
      conflictReason =
          '覆写版本已变更（预期 $expectedOverrideRevision，当前 $_overrideRevision）';
    } else if (expectedOverrideSetSha256 != null &&
        expectedOverrideSetSha256.trim().toLowerCase() !=
            liveOverrideSha.toLowerCase()) {
      conflictReason = '覆写内容或脚本授信状态已变更';
    }
    if (conflictReason != null) {
      coreSession?.recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.notNeeded,
        detail: '保存前检测到版本冲突，未写入配置',
      );
      final res = ConfigApplyDetailedResult(
        success: false,
        profileId: profileId,
        isFirstApply: isFirstSave,
        backupStatus: BackupStageStatus.skipped,
        validationStatus: ValidationStageStatus.skipped,
        applyStatus: ApplyStageStatus.blockedByConflict,
        rollbackStatus: ConfigRollbackStatus.notNeeded,
        conflictDetected: true,
        retryable: true,
        errorCode: 'config_version_conflict',
        message: '保存前检测到版本冲突：$conflictReason，请刷新或重新编译后重试',
        completedAt: DateTime.now().toUtc(),
      );
      _lastConfigApplyDetail = res;
      return res;
    }

    final val = await validateMihomoYamlAsync(
      newYaml,
      includeParsedMap: false,
    );
    if (!val.isValid) {
      final firstErr = val.diagnostics.firstOrNull?.message ?? 'YAML 无效';
      coreSession?.recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.notNeeded,
        detail: '保存前校验失败，未写入或应用',
      );
      final res = ConfigApplyDetailedResult(
        success: false,
        profileId: profileId,
        isFirstApply: isFirstSave,
        backupStatus: BackupStageStatus.skipped,
        validationStatus: ValidationStageStatus.failed,
        validationError: firstErr,
        applyStatus: ApplyStageStatus.blockedByValidation,
        rollbackStatus: ConfigRollbackStatus.notNeeded,
        errorCode: 'yaml_validation_failed',
        message: '保存前校验失败：$firstErr',
        completedAt: DateTime.now().toUtc(),
      );
      _lastConfigApplyDetail = res;
      return res;
    }

    final shouldApplyToCore =
        applyToCore &&
        profileId == _activeProfileId &&
        coreSession != null &&
        coreSession!.backend.isRunning;

    // Validate candidate YAML against running core BEFORE overwriting disk (T1-P1-13 / T4-P1-04).
    if (shouldApplyToCore) {
      try {
        final coreErr =
            await coreSession!.backend.validateYamlContent(newYaml);
        if (coreErr != null && coreErr.trim().isNotEmpty) {
          final safeErr = LogRedactor.sanitizeError(coreErr);
          coreSession!.recordConfigRollbackOutcome(
            status: ConfigRollbackStatus.notNeeded,
            detail: '内核预校验失败，未写入或应用',
          );
          final res = ConfigApplyDetailedResult(
            success: false,
            profileId: profileId,
            isFirstApply: isFirstSave,
            backupStatus: BackupStageStatus.skipped,
            validationStatus: ValidationStageStatus.failed,
            validationError: safeErr,
            applyStatus: ApplyStageStatus.blockedByValidation,
            rollbackStatus: ConfigRollbackStatus.notNeeded,
            errorCode: 'core_validation_failed',
            message: '内核预校验失败：$safeErr',
            completedAt: DateTime.now().toUtc(),
          );
          _lastConfigApplyDetail = res;
          return res;
        }
      } catch (e) {
        final safeErr = LogRedactor.sanitizeError(e);
        coreSession!.recordConfigRollbackOutcome(
          status: ConfigRollbackStatus.notNeeded,
          detail: '内核预校验异常，未写入或应用',
        );
        final res = ConfigApplyDetailedResult(
          success: false,
          profileId: profileId,
          isFirstApply: isFirstSave,
          backupStatus: BackupStageStatus.skipped,
          validationStatus: ValidationStageStatus.failed,
          validationError: safeErr,
          applyStatus: ApplyStageStatus.blockedByValidation,
          rollbackStatus: ConfigRollbackStatus.notNeeded,
          errorCode: 'core_validation_failed',
          message: '内核预校验异常：$safeErr',
          completedAt: DateTime.now().toUtc(),
        );
        _lastConfigApplyDetail = res;
        return res;
      }
    }

    final backupRes = await createBackupDetailed(
      profileId: profileId,
      reason: reason,
    );
    if (requireBackup && !backupRes.succeeded) {
      coreSession?.recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.notNeeded,
        detail: '备份失败，未写入配置',
      );
      final res = ConfigApplyDetailedResult(
        success: false,
        profileId: profileId,
        isFirstApply: isFirstSave,
        backupStatus: backupRes.status,
        backupError: backupRes.errorMessage,
        validationStatus: ValidationStageStatus.passed,
        applyStatus: ApplyStageStatus.blockedByBackup,
        rollbackStatus: ConfigRollbackStatus.notNeeded,
        errorCode: backupRes.errorCode.isNotEmpty
            ? backupRes.errorCode
            : 'backup_required_failed',
        message: '备份失败，已阻止保存/应用：${backupRes.errorMessage}',
        completedAt: DateTime.now().toUtc(),
      );
      _lastConfigApplyDetail = res;
      return res;
    }

    final yamlFile = File(profile.cachedYamlPath);
    try {
      await _atomicWriteText(yamlFile, newYaml);
      _updateYamlCache(yamlFile.path, newYaml);
    } catch (e) {
      final safeErr = LogRedactor.sanitizeError(e);
      coreSession?.recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.notNeeded,
        detail: '配置写入未提交，未触发回滚',
      );
      final res = ConfigApplyDetailedResult(
        success: false,
        profileId: profileId,
        isFirstApply: isFirstSave,
        backupStatus: backupRes.status,
        backupId: backupRes.entry?.id ?? '',
        backupError: backupRes.errorMessage,
        validationStatus: ValidationStageStatus.passed,
        applyStatus: ApplyStageStatus.failed,
        applyError: safeErr,
        rollbackStatus: ConfigRollbackStatus.notNeeded,
        errorCode: 'config_write_failed',
        message: '写入配置失败：$safeErr',
        completedAt: DateTime.now().toUtc(),
      );
      _lastConfigApplyDetail = res;
      return res;
    }

    if (shouldApplyToCore) {
      try {
        // Route through _syncActiveProfileToSession so enabled overrides &
        // trusted scripts are compiled and applied cleanly (T1-P1-13 / T4-P1-04).
        final ok = await _syncActiveProfileToSession(applyIfRunning: true);
        if (!ok) {
          throw StateError(coreSession!.lastError.isNotEmpty
              ? coreSession!.lastError
              : '内核拒绝配置');
        }
        coreSession!.recordConfigRollbackOutcome(
          status: ConfigRollbackStatus.unknown,
        );
      } catch (e) {
        final safeErr = LogRedactor.sanitizeError(e);
        if (livePreviousYaml.isEmpty) {
          coreSession!.recordConfigRollbackOutcome(
            status: ConfigRollbackStatus.notAttempted,
            detail: '无可用上一版本内容，未触发回滚',
          );
          final res = ConfigApplyDetailedResult(
            success: false,
            profileId: profileId,
            isFirstApply: true,
            backupStatus: backupRes.status,
            backupId: backupRes.entry?.id ?? '',
            backupError: backupRes.errorMessage,
            validationStatus: ValidationStageStatus.passed,
            validationError: '',
            applyStatus: ApplyStageStatus.failed,
            applyError: safeErr,
            rollbackStatus: ConfigRollbackStatus.notAttempted,
            rollbackDetail: '无可用旧版本可供自动回滚',
            errorCode: 'core_apply_failed',
            message: '内核应用失败（$safeErr），无可用旧版本可供自动回滚',
            completedAt: DateTime.now().toUtc(),
          );
          _lastConfigApplyDetail = res;
          return res;
        }
        try {
          await _atomicWriteText(yamlFile, livePreviousYaml);
          _updateYamlCache(yamlFile.path, livePreviousYaml);
          final rbDetail = backupRes.entry != null
              ? '已回滚至先前配置（快照 ${backupRes.entry!.id}）'
              : '已回滚至写入前的磁盘内容';
          coreSession!.recordConfigRollbackOutcome(
            status: ConfigRollbackStatus.succeeded,
            detail: rbDetail,
          );
          final res = ConfigApplyDetailedResult(
            success: false,
            profileId: profileId,
            isFirstApply: false,
            backupStatus: backupRes.status,
            backupId: backupRes.entry?.id ?? '',
            backupError: backupRes.errorMessage,
            validationStatus: ValidationStageStatus.passed,
            validationError: '',
            applyStatus: ApplyStageStatus.failed,
            applyError: safeErr,
            rollbackStatus: ConfigRollbackStatus.succeeded,
            rollbackDetail: rbDetail,
            errorCode: 'core_apply_failed',
            message: '内核应用失败（$safeErr），$rbDetail',
            completedAt: DateTime.now().toUtc(),
          );
          _lastConfigApplyDetail = res;
          return res;
        } catch (rbErr) {
          final safeRb = LogRedactor.sanitizeError(rbErr);
          coreSession!.recordConfigRollbackOutcome(
            status: ConfigRollbackStatus.failed,
            detail: safeRb,
          );
          final res = ConfigApplyDetailedResult(
            success: false,
            profileId: profileId,
            isFirstApply: false,
            backupStatus: backupRes.status,
            backupId: backupRes.entry?.id ?? '',
            backupError: backupRes.errorMessage,
            validationStatus: ValidationStageStatus.passed,
            validationError: '',
            applyStatus: ApplyStageStatus.failed,
            applyError: safeErr,
            rollbackStatus: ConfigRollbackStatus.failed,
            rollbackDetail: safeRb,
            errorCode: 'core_apply_and_rollback_failed',
            message: '内核应用失败（$safeErr），且自动回滚失败（$safeRb）',
            completedAt: DateTime.now().toUtc(),
          );
          _lastConfigApplyDetail = res;
          return res;
        }
      }
    }

    _bumpProfileRevision(profileId);
    final currentIdx = _profiles.indexWhere((p) => p.id == profileId);
    if (currentIdx >= 0) {
      _profiles[currentIdx] = _profiles[currentIdx].copyWith(
        updatedAt: DateTime.now(),
        proxyCount: val.proxyCount,
        groupCount: val.groupCount,
        ruleCount: val.ruleCount,
        unknownTopLevelKeys: val.unknownTopLevelKeys,
      );
      await _indexProfileYamlAsync(_profiles[currentIdx], newYaml);
    }
    if (_activeProfileId == profileId) {
      final entry = _profileNodeIndex[profileId];
      if (entry != null) {
        _coreSession?.onActiveProfileConfigChanged(
          profileId: profileId,
          sourceKey: entry.sourceKey,
          nodeIdByName: entry.nodeIdByName,
          updateLiveNodeMap:
              shouldApplyToCore || _coreSession?.backend.isRunning != true,
        );
      }
    }
    await _saveProfiles();
    _safeNotify();
    final backupNote = switch (backupRes.status) {
      BackupStageStatus.succeeded => '已自动备份',
      BackupStageStatus.sourceMissing => '无旧文件，未创建备份',
      BackupStageStatus.failed => '注意：备份失败',
      BackupStageStatus.skipped => '未创建备份',
    };
    final inactiveNote =
        (applyToCore && profileId != _activeProfileId) ? '（非当前激活配置，未切换运行内核）' : '';
    final res = ConfigApplyDetailedResult(
      success: true,
      profileId: profileId,
      isFirstApply: isFirstSave,
      backupStatus: backupRes.status,
      backupId: backupRes.entry?.id ?? '',
      backupError: backupRes.errorMessage,
      validationStatus: ValidationStageStatus.passed,
      applyStatus: shouldApplyToCore
          ? ApplyStageStatus.succeeded
          : ApplyStageStatus.notAttempted,
      rollbackStatus: ConfigRollbackStatus.notNeeded,
      message: shouldApplyToCore
          ? '已保存并应用至内核（$backupNote）'
          : '已保存（$backupNote）$inactiveNote',
      completedAt: DateTime.now().toUtc(),
    );
    _lastConfigApplyDetail = res;
    return res;
  }

  /// Saves edited YAML after creating an automatic backup and validating.
  /// If [applyToCore] is true and core validation/apply fails, rolls back the
  /// saved file to the previous snapshot automatically!
  Future<({bool success, String message})> saveProfileYaml({
    required String profileId,
    required String newYaml,
    String reason = 'pre-save',
    bool applyToCore = false,
    int? expectedSourceRevision,
    String? expectedSourceSha256,
    int? expectedOverrideRevision,
    String? expectedOverrideSetSha256,
    bool requireBackup = false,
  }) async {
    final res = await saveProfileYamlDetailed(
      profileId: profileId,
      newYaml: newYaml,
      reason: reason,
      applyToCore: applyToCore,
      expectedSourceRevision: expectedSourceRevision,
      expectedSourceSha256: expectedSourceSha256,
      expectedOverrideRevision: expectedOverrideRevision,
      expectedOverrideSetSha256: expectedOverrideSetSha256,
      requireBackup: requireBackup,
    );
    return (success: res.success, message: res.message);
  }

  /// Compiles a profile by applying enabled global + profile-scoped YAML
  /// overrides and TRUSTED JS scripts, returning full preview diff & diagnostics.
  Future<CompiledProfileResult> compileProfile(String profileId) async {
    final baseYaml = await readProfileYaml(profileId, bypassCache: true);
    final sourceSha = baseYaml.isEmpty ? '' : sha256Hex(baseYaml);
    final sourceRev = profileRevisionOf(profileId);
    final ovRevAtStart = _overrideRevision;
    final ovSetShaAtStart = overrideSetSha256ForProfile(profileId);
    var workingYaml = baseYaml;
    final appliedOverrides = <String>[];
    final skippedUntrusted = <String>[];
    final scriptLogs = <String>[];
    final errors = <String>[];

    final matching = _overrides
        .where((o) =>
            o.enabled &&
            (o.scope == ConfigOverrideScope.global || o.profileId == profileId))
        .toList()
      ..sort((a, b) => a.order.compareTo(b.order));

    for (var i = 0; i < matching.length; i++) {
      final entry = matching[i];
      final ovIdx = _overrides.indexWhere((x) => x.id == entry.id);
      if (entry.type == ConfigOverrideType.yamlMerge) {
        try {
          workingYaml = LosslessYamlConfigEditor.applyYamlOverrideMerge(
            workingYaml,
            entry.content,
          );
          appliedOverrides.add('YAML: ${entry.name}');
          if (ovIdx >= 0) {
            _overrides[ovIdx] = entry.copyWith(
              lastExecOk: true,
              lastExecAt: DateTime.now(),
              lastExecLog: 'YAML 深度合并成功',
            );
          }
        } catch (e) {
          errors.add('YAML 覆写「${entry.name}」失败：$e');
          if (ovIdx >= 0) {
            _overrides[ovIdx] = entry.copyWith(
              lastExecOk: false,
              lastExecAt: DateTime.now(),
              lastExecLog: '失败：$e',
            );
          }
        }
      } else {
        // Guarded JS Script! NEVER run untrusted scripts silently.
        final valBefore = validateMihomoYaml(workingYaml);
        final res = ScriptSandbox.runConfigMain(
          script: entry.content,
          trustedSha256: entry.trustedSha256,
          inputConfig: valBefore.parsedMap ?? <String, dynamic>{},
        );
        final logText = res.logs.join('\n');
        scriptLogs.add('[${entry.name}] $logText');
        if (ovIdx >= 0) {
          _overrides[ovIdx] = entry.copyWith(
            lastExecOk: res.success,
            lastExecAt: DateTime.now(),
            lastExecLog: logText,
          );
        }
        if (res.blocked) {
          skippedUntrusted.add(entry.name);
        } else if (!res.success || res.outputConfig == null) {
          errors.add('脚本「${entry.name}」执行失败：${res.error}');
        } else {
          workingYaml = LosslessYamlConfigEditor.applyScriptResultMap(
            workingYaml,
            res.outputConfig!,
          );
          appliedOverrides.add('JS: ${entry.name}');
        }
      }
    }

    if (matching.isNotEmpty) {
      await _saveOverrides();
    }

    final validation = await validateMihomoYamlAsync(
      workingYaml,
      includeParsedMap: false,
    );
    final diff = computeConfigDiff(baseYaml, workingYaml);
    final token = ConfigVersionToken(
      profileId: profileId,
      profileRevision: sourceRev,
      sourceSha256: sourceSha,
      overrideRevision: ovRevAtStart,
      overrideSetSha256: ovSetShaAtStart,
      capturedAt: DateTime.now().toUtc(),
    );
    return CompiledProfileResult(
      profileId: profileId,
      baseYaml: baseYaml,
      compiledYaml: workingYaml,
      validation: validation,
      diff: diff,
      appliedOverrides: appliedOverrides,
      skippedUntrustedScripts: skippedUntrusted,
      scriptLogs: scriptLogs,
      errors: errors,
      sourceRevision: sourceRev,
      sourceSha256: sourceSha,
      overrideRevision: ovRevAtStart,
      overrideSetSha256: ovSetShaAtStart,
      versionToken: token,
    );
  }

  /// Detailed version-checked compiled apply distinguishing backup, validation,
  /// apply, and rollback stages (Codex B #3, #4).
  Future<ConfigApplyDetailedResult> applyCompiledToCoreDetailed(
    CompiledProfileResult compiled, {
    bool enforceVersionCheck = true,
    bool requireBackup = false,
  }) async {
    final nowUtc = DateTime.now().toUtc();
    if (!compiled.canApply) {
      coreSession?.recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.notNeeded,
        detail: '编译结果存在错误，应用前已拦截',
      );
      final res = ConfigApplyDetailedResult(
        success: false,
        profileId: compiled.profileId,
        isFirstApply: false,
        backupStatus: BackupStageStatus.skipped,
        validationStatus: ValidationStageStatus.failed,
        validationError: compiled.errors.isNotEmpty
            ? compiled.errors.join('；')
            : (compiled.validation.diagnostics.firstOrNull?.message ?? '编译结果无效'),
        applyStatus: ApplyStageStatus.blockedByValidation,
        rollbackStatus: ConfigRollbackStatus.notNeeded,
        errorCode: 'compile_invalid',
        message: '编译结果存在错误，已阻止应用',
        completedAt: nowUtc,
      );
      _lastConfigApplyDetail = res;
      return res;
    }

    final cs = coreSession;
    if (cs == null || !cs.backend.isRunning) {
      cs?.recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.notAttempted,
        detail: '内核尚未启动，未执行应用',
      );
      final res = ConfigApplyDetailedResult(
        success: false,
        profileId: compiled.profileId,
        isFirstApply: false,
        backupStatus: BackupStageStatus.skipped,
        validationStatus: ValidationStageStatus.skipped,
        applyStatus: ApplyStageStatus.coreNotRunning,
        rollbackStatus: ConfigRollbackStatus.notAttempted,
        errorCode: 'core_not_running',
        message: '内核尚未启动；编译预览已就绪，启动内核后可应用',
        completedAt: nowUtc,
      );
      _lastConfigApplyDetail = res;
      return res;
    }

    if (enforceVersionCheck && compiled.sourceSha256.isNotEmpty) {
      final liveSourceSha = await computeProfileDiskSha256(compiled.profileId);
      final liveSourceRev = profileRevisionOf(compiled.profileId);
      final liveOverrideSha = overrideSetSha256ForProfile(compiled.profileId);
      String? conflictReason;
      if (compiled.sourceSha256.toLowerCase() != liveSourceSha.toLowerCase()) {
        conflictReason = '源配置文件在编译后已被外部或管理器修改';
      } else if (compiled.sourceRevision > 0 &&
          compiled.sourceRevision != liveSourceRev) {
        conflictReason =
            '源配置修订号已变更（编译时 ${compiled.sourceRevision}，当前 $liveSourceRev）';
      } else if (compiled.overrideSetSha256.isNotEmpty &&
          compiled.overrideSetSha256.toLowerCase() !=
              liveOverrideSha.toLowerCase()) {
        conflictReason = '覆写配置或脚本授信状态在编译后已变更';
      }
      if (conflictReason != null) {
        cs.recordConfigRollbackOutcome(
          status: ConfigRollbackStatus.notNeeded,
          detail: '检测到版本冲突，未写入候选配置',
        );
        final res = ConfigApplyDetailedResult(
          success: false,
          profileId: compiled.profileId,
          isFirstApply: false,
          backupStatus: BackupStageStatus.skipped,
          validationStatus: ValidationStageStatus.skipped,
          applyStatus: ApplyStageStatus.blockedByConflict,
          rollbackStatus: ConfigRollbackStatus.notNeeded,
          conflictDetected: true,
          retryable: true,
          errorCode: 'config_version_conflict',
          message: '应用前检测到版本冲突：$conflictReason，请重新编译预览后再应用',
          completedAt: DateTime.now().toUtc(),
        );
        _lastConfigApplyDetail = res;
        return res;
      }
    }

    final candidateFile =
        File('$storageDir${Platform.pathSeparator}active_compiled.yaml');
    final hasPreviousCandidate = candidateFile.existsSync();
    final isFirstApply = !hasPreviousCandidate;
    String previousContent = '';
    if (hasPreviousCandidate) {
      try {
        previousContent = await candidateFile.readAsString();
      } catch (e) {
        final safeErr = LogRedactor.sanitizeError(e);
        final res = ConfigApplyDetailedResult(
          success: false,
          profileId: compiled.profileId,
          isFirstApply: false,
          backupStatus: BackupStageStatus.skipped,
          validationStatus: ValidationStageStatus.skipped,
          applyStatus: ApplyStageStatus.failed,
          applyError: safeErr,
          rollbackStatus: ConfigRollbackStatus.notNeeded,
          errorCode: 'candidate_read_failed',
          message: '读取现有候选配置失败，已阻止覆盖：$safeErr',
          completedAt: DateTime.now().toUtc(),
        );
        _lastConfigApplyDetail = res;
        return res;
      }
    }

    final backupRes = await createBackupDetailed(
      profileId: compiled.profileId,
      reason: 'pre-apply',
    );
    if (requireBackup && !backupRes.succeeded) {
      cs.recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.notNeeded,
        detail: '备份失败，未写入候选配置',
      );
      final res = ConfigApplyDetailedResult(
        success: false,
        profileId: compiled.profileId,
        isFirstApply: isFirstApply,
        backupStatus: backupRes.status,
        backupError: backupRes.errorMessage,
        validationStatus: ValidationStageStatus.skipped,
        applyStatus: ApplyStageStatus.blockedByBackup,
        rollbackStatus: ConfigRollbackStatus.notNeeded,
        errorCode: backupRes.errorCode.isNotEmpty
            ? backupRes.errorCode
            : 'backup_required_failed',
        message: '备份未成功，已阻止应用：${backupRes.errorMessage}',
        completedAt: DateTime.now().toUtc(),
      );
      _lastConfigApplyDetail = res;
      return res;
    }

    try {
      await _atomicWriteText(candidateFile, compiled.compiledYaml);
    } catch (e) {
      final safeErr = LogRedactor.sanitizeError(e);
      cs.recordConfigRollbackOutcome(
        status: ConfigRollbackStatus.notNeeded,
        detail: '候选配置写入失败，未触及运行中内核',
      );
      final res = ConfigApplyDetailedResult(
        success: false,
        profileId: compiled.profileId,
        isFirstApply: isFirstApply,
        backupStatus: backupRes.status,
        backupId: backupRes.entry?.id ?? '',
        backupError: backupRes.errorMessage,
        validationStatus: ValidationStageStatus.skipped,
        applyStatus: ApplyStageStatus.failed,
        applyError: safeErr,
        rollbackStatus: ConfigRollbackStatus.notNeeded,
        errorCode: 'candidate_write_failed',
        message: '写入候选配置失败：$safeErr',
        completedAt: DateTime.now().toUtc(),
      );
      _lastConfigApplyDetail = res;
      return res;
    }

    var coreValidationPassed = false;
    try {
      final err = await cs.backend.validateConfigFile(candidateFile.path);
      if (err != null && err.trim().isNotEmpty) {
        throw StateError(err);
      }
      coreValidationPassed = true;
      final profileObj = getProfileById(compiled.profileId);
      final bool ok;
      if (profileObj != null) {
        final effectiveIdx =
            await _effectiveNodeIndexForActive(profileObj, candidateFile.path);
        ok = await cs.applyActiveProfileConfig(
          profileId: compiled.profileId,
          yamlPath: candidateFile.path,
          sourceKey: effectiveIdx.sourceKey,
          nodeIdByName: effectiveIdx.nodeIdByName,
          force: true,
        );
      } else {
        ok = await cs.loadConfigFile(candidateFile.path);
      }
      if (!ok) {
        throw StateError(cs.lastError.isNotEmpty ? cs.lastError : '内核应用失败');
      }
      cs.recordConfigRollbackOutcome(status: ConfigRollbackStatus.unknown);
      final backupNote = switch (backupRes.status) {
        BackupStageStatus.succeeded => '已创建备份快照 ${backupRes.entry!.id}',
        BackupStageStatus.sourceMissing => '未创建备份（源配置文件不存在）',
        BackupStageStatus.failed => '注意：备份失败（${backupRes.errorMessage}）',
        BackupStageStatus.skipped => '未创建备份',
      };
      final res = ConfigApplyDetailedResult(
        success: true,
        profileId: compiled.profileId,
        isFirstApply: isFirstApply,
        backupStatus: backupRes.status,
        backupId: backupRes.entry?.id ?? '',
        backupError: backupRes.errorMessage,
        validationStatus: ValidationStageStatus.passed,
        applyStatus: ApplyStageStatus.succeeded,
        rollbackStatus: ConfigRollbackStatus.notNeeded,
        message: '已成功应用配置（$backupNote）',
        completedAt: DateTime.now().toUtc(),
      );
      _lastConfigApplyDetail = res;
      return res;
    } catch (e) {
      final safeErr = LogRedactor.sanitizeError(e);
      if (isFirstApply || !hasPreviousCandidate) {
        var cleanupOk = false;
        String cleanupErr = '';
        try {
          if (candidateFile.existsSync()) await candidateFile.delete();
          cleanupOk = true;
        } catch (de) {
          cleanupErr = LogRedactor.sanitizeError(de);
        }
        final rbStatus = cleanupOk
            ? ConfigRollbackStatus.notAttempted
            : ConfigRollbackStatus.failed;
        final rbDetail = cleanupOk
            ? '首次应用，无旧候选配置；已移除未生效的新候选文件'
            : '首次应用，无旧候选配置，且清理失败（$cleanupErr）';
        cs.recordConfigRollbackOutcome(status: rbStatus, detail: rbDetail);
        final res = ConfigApplyDetailedResult(
          success: false,
          profileId: compiled.profileId,
          isFirstApply: true,
          backupStatus: backupRes.status,
          backupId: backupRes.entry?.id ?? '',
          backupError: backupRes.errorMessage,
          validationStatus: coreValidationPassed
              ? ValidationStageStatus.passed
              : ValidationStageStatus.failed,
          validationError: coreValidationPassed ? '' : safeErr,
          applyStatus: coreValidationPassed
              ? ApplyStageStatus.failed
              : ApplyStageStatus.blockedByValidation,
          applyError: coreValidationPassed ? safeErr : '',
          rollbackStatus: rbStatus,
          rollbackDetail: rbDetail,
          errorCode: coreValidationPassed
              ? 'core_apply_failed'
              : 'core_validation_failed',
          message: '应用失败（$safeErr）；$rbDetail',
          completedAt: DateTime.now().toUtc(),
        );
        _lastConfigApplyDetail = res;
        return res;
      }

      try {
        await _atomicWriteText(candidateFile, previousContent);
        cs.recordConfigRollbackOutcome(
          status: ConfigRollbackStatus.succeeded,
          detail: '已回滚至先前候选配置',
        );
        final res = ConfigApplyDetailedResult(
          success: false,
          profileId: compiled.profileId,
          isFirstApply: false,
          backupStatus: backupRes.status,
          backupId: backupRes.entry?.id ?? '',
          backupError: backupRes.errorMessage,
          validationStatus: coreValidationPassed
              ? ValidationStageStatus.passed
              : ValidationStageStatus.failed,
          validationError: coreValidationPassed ? '' : safeErr,
          applyStatus: coreValidationPassed
              ? ApplyStageStatus.failed
              : ApplyStageStatus.blockedByValidation,
          applyError: coreValidationPassed ? safeErr : '',
          rollbackStatus: ConfigRollbackStatus.succeeded,
          rollbackDetail: '已恢复先前候选配置',
          errorCode: coreValidationPassed
              ? 'core_apply_failed'
              : 'core_validation_failed',
          message: '应用失败（$safeErr），已回滚至先前可用候选配置',
          completedAt: DateTime.now().toUtc(),
        );
        _lastConfigApplyDetail = res;
        return res;
      } catch (rbErr) {
        final safeRb = LogRedactor.sanitizeError(rbErr);
        cs.recordConfigRollbackOutcome(
          status: ConfigRollbackStatus.failed,
          detail: safeRb,
        );
        final res = ConfigApplyDetailedResult(
          success: false,
          profileId: compiled.profileId,
          isFirstApply: false,
          backupStatus: backupRes.status,
          backupId: backupRes.entry?.id ?? '',
          backupError: backupRes.errorMessage,
          validationStatus: coreValidationPassed
              ? ValidationStageStatus.passed
              : ValidationStageStatus.failed,
          validationError: coreValidationPassed ? '' : safeErr,
          applyStatus: coreValidationPassed
              ? ApplyStageStatus.failed
              : ApplyStageStatus.blockedByValidation,
          applyError: coreValidationPassed ? safeErr : '',
          rollbackStatus: ConfigRollbackStatus.failed,
          rollbackDetail: safeRb,
          errorCode: 'core_apply_and_rollback_failed',
          message: '应用失败（$safeErr），且回滚先前候选配置失败（$safeRb）',
          completedAt: DateTime.now().toUtc(),
        );
        _lastConfigApplyDetail = res;
        return res;
      }
    }
  }

  /// Applies a compiled preview to the running core safely with backup + rollback.
  Future<({bool success, String message})> applyCompiledToCore(
    CompiledProfileResult compiled, {
    bool enforceVersionCheck = true,
    bool requireBackup = false,
  }) async {
    final res = await applyCompiledToCoreDetailed(
      compiled,
      enforceVersionCheck: enforceVersionCheck,
      requireBackup: requireBackup,
    );
    return (success: res.success, message: res.message);
  }

  Future<void> _saveOverridesList(List<ConfigOverrideEntry> list) async {
    if (_overridesLoadFailed) {
      throw StateError('覆写索引文件加载失败，已阻止覆盖以保护原有数据');
    }
    await _atomicWriteText(
      _overridesFile,
      const JsonEncoder.withIndent('  ').convert([
        for (final o in list) o.toJson(),
      ]),
    );
  }

  // Override CRUD & Script Trust Management
  Future<ConfigOverrideEntry> addOverride({
    required String name,
    required ConfigOverrideType type,
    required ConfigOverrideScope scope,
    String profileId = '',
    required String content,
    bool enabled = false,
  }) async {
    final hash = sha256Hex(content);
    final entry = ConfigOverrideEntry(
      id: _generateId('ov'),
      name: name.trim().isNotEmpty ? name.trim() : type.label,
      type: type,
      scope: scope,
      profileId: profileId,
      enabled: enabled,
      order: _overrides.length,
      content: content,
      sha256: hash,
      trustedSha256: '', // NEVER auto-trusted!
      updatedAt: DateTime.now(),
    );
    final candidate = List<ConfigOverrideEntry>.from(_overrides)..add(entry);
    await _saveOverridesList(candidate);
    _overrides
      ..clear()
      ..addAll(candidate);
    _overrideRevision++;
    _safeNotify();
    return entry;
  }

  Future<void> updateOverride(ConfigOverrideEntry updated) async {
    final idx = _overrides.indexWhere((o) => o.id == updated.id);
    if (idx < 0) return;
    final current = _overrides[idx];
    final currentHash = sha256Hex(current.content);
    final newHash = sha256Hex(updated.content);
    final contentChanged = newHash != currentHash;
    final nextTrusted = contentChanged
        ? ''
        : (updated.trustedSha256 == newHash ? updated.trustedSha256 : '');
    final candidate = List<ConfigOverrideEntry>.from(_overrides);
    candidate[idx] = updated.copyWith(
      sha256: newHash,
      trustedSha256: nextTrusted,
      updatedAt: DateTime.now(),
    );
    await _saveOverridesList(candidate);
    _overrides
      ..clear()
      ..addAll(candidate);
    _overrideRevision++;
    _safeNotify();
  }

  /// Atomically verifies [expectedSha256] (when supplied) against the current
  /// on-memory script content before committing trust (Codex B #1).
  Future<ScriptTrustResult> setScriptTrustVerified(
    String overrideId, {
    required bool trusted,
    String? expectedSha256,
  }) async {
    final idx = _overrides.indexWhere((o) => o.id == overrideId);
    if (idx < 0) {
      return ScriptTrustResult(
        success: false,
        overrideId: overrideId,
        trusted: false,
        expectedSha256: expectedSha256 ?? '',
        errorCode: 'override_not_found',
        message: '未找到指定覆写项',
      );
    }
    final cur = _overrides[idx];
    final actualHash = sha256Hex(cur.content);
    if (trusted) {
      if (cur.type != ConfigOverrideType.jsScript) {
        return ScriptTrustResult(
          success: false,
          overrideId: overrideId,
          trusted: false,
          actualSha256: actualHash,
          expectedSha256: expectedSha256 ?? '',
          trustedSha256: cur.trustedSha256,
          errorCode: 'not_js_script',
          message: '仅 JS 脚本支持授信操作',
        );
      }
      if (expectedSha256 != null) {
        final normExpected = expectedSha256.trim().toLowerCase();
        if (normExpected.isEmpty) {
          return ScriptTrustResult(
            success: false,
            overrideId: overrideId,
            trusted: cur.trustedSha256.isNotEmpty &&
                cur.trustedSha256.toLowerCase() == actualHash.toLowerCase(),
            actualSha256: actualHash,
            expectedSha256: '',
            trustedSha256: cur.trustedSha256,
            errorCode: 'missing_expected_sha256',
            message: '预期脚本 SHA-256 为空，已拒绝授信',
          );
        }
        if (actualHash.toLowerCase() != normExpected) {
          return ScriptTrustResult(
            success: false,
            overrideId: overrideId,
            trusted: cur.trustedSha256.isNotEmpty &&
                cur.trustedSha256.toLowerCase() == actualHash.toLowerCase(),
            actualSha256: actualHash,
            expectedSha256: normExpected,
            trustedSha256: cur.trustedSha256,
            errorCode: 'sha256_mismatch',
            message: '脚本内容已变化（SHA-256 与审计版本不一致），已拒绝授信',
          );
        }
      }
    }

    final nextTrustedHash = trusted ? actualHash : '';
    final candidate = List<ConfigOverrideEntry>.from(_overrides);
    candidate[idx] = cur.copyWith(
      sha256: actualHash,
      trustedSha256: nextTrustedHash,
    );
    try {
      await _saveOverridesList(candidate);
      _overrides
        ..clear()
        ..addAll(candidate);
      _overrideRevision++;
      _safeNotify();
      return ScriptTrustResult(
        success: true,
        overrideId: overrideId,
        trusted: trusted,
        actualSha256: actualHash,
        expectedSha256: expectedSha256 ?? actualHash,
        trustedSha256: nextTrustedHash,
        message: trusted ? '已完成指纹核验并授信当前脚本' : '已撤销脚本授信',
      );
    } catch (e) {
      return ScriptTrustResult(
        success: false,
        overrideId: overrideId,
        trusted: cur.trustedSha256.isNotEmpty &&
            cur.trustedSha256.toLowerCase() == actualHash.toLowerCase(),
        actualSha256: actualHash,
        expectedSha256: expectedSha256 ?? '',
        trustedSha256: cur.trustedSha256,
        errorCode: 'persist_failed',
        message: '保存脚本授信状态失败：${LogRedactor.sanitizeError(e)}',
      );
    }
  }

  Future<ScriptTrustResult> setScriptTrust(
    String overrideId, {
    required bool trusted,
    String? expectedSha256,
  }) =>
      setScriptTrustVerified(
        overrideId,
        trusted: trusted,
        expectedSha256: expectedSha256,
      );

  Future<void> deleteOverride(String id) async {
    final candidate = _overrides.where((o) => o.id != id).toList();
    await _saveOverridesList(candidate);
    _overrides
      ..clear()
      ..addAll(candidate);
    _overrideRevision++;
    _safeNotify();
  }

  Future<void> reorderOverrides(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= _overrides.length) return;
    if (newIndex > oldIndex) newIndex--;
    final candidate = List<ConfigOverrideEntry>.from(_overrides);
    final item = candidate.removeAt(oldIndex);
    candidate.insert(newIndex.clamp(0, candidate.length), item);
    for (var i = 0; i < candidate.length; i++) {
      candidate[i] = candidate[i].copyWith(order: i);
    }
    await _saveOverridesList(candidate);
    _overrides
      ..clear()
      ..addAll(candidate);
    _overrideRevision++;
    _safeNotify();
  }

  // ---------------------------------------------------------------------------
  // Sub-Store Recipes
  // ---------------------------------------------------------------------------

  Future<SubStoreRecipe> saveRecipe(SubStoreRecipe recipe) async {
    final stamped = recipe.copyWith(updatedAt: DateTime.now());
    final candidate = List<SubStoreRecipe>.from(_recipes);
    final idx = candidate.indexWhere((r) => r.id == stamped.id);
    if (idx >= 0) {
      candidate[idx] = stamped;
    } else {
      candidate.add(stamped);
    }
    final inlineCount = candidate.fold<int>(
      0,
      (acc, r) => acc + r.sources.where((s) => s.inlineText.isNotEmpty).length,
    );
    try {
      final jsonText = await _serializeRecipes(candidate);
      await _atomicWriteText(_recipesFile, jsonText);
      // Commit in-memory state ONLY after atomic write succeeds.
      _recipes
        ..clear()
        ..addAll(candidate);
      _sealedInlineBySourceId
        ..clear()
        ..addAll(_pendingSealedInlineBySourceId ?? const {});
      _pendingSealedInlineBySourceId = null;
      for (final s in stamped.sources) {
        if (s.inlineText.isNotEmpty) {
          _undecryptedInlineSourceIds.remove(s.id);
          LogRedactor.registerSensitiveValue(s.inlineText);
        } else if (!_undecryptedInlineSourceIds.contains(s.id)) {
          _undecryptedInlineSourceIds.remove(s.id);
        }
      }
      _updateRecipesPersistence(
        WorkshopPersistenceEntry(
          status: WorkshopPersistenceStatus.saved,
          hasSecret: inlineCount > 0,
          secretCount: inlineCount,
          secretProtection: inlineCount == 0
              ? SecretProtectionStatus.none
              : SecretProtectionStatus.protected,
          lastSavedAt: DateTime.now().toUtc(),
        ),
      );
      _safeNotify();
      return stamped;
    } catch (e) {
      _pendingSealedInlineBySourceId = null;
      final prevInlineCount = _recipes.fold<int>(
        0,
        (acc, r) => acc + r.sources.where((s) => s.inlineText.isNotEmpty).length,
      );
      _updateRecipesPersistence(
        WorkshopPersistenceEntry(
          status: WorkshopPersistenceStatus.failed,
          hasSecret: prevInlineCount > 0,
          secretCount: prevInlineCount,
          secretProtection: _workshopPersistenceState.recipes.secretProtection,
          retainedPreviousState: true,
          lastSavedAt: _workshopPersistenceState.recipes.lastSavedAt,
          lastError: LogRedactor.sanitizeError(e),
          errorCode: e is StateError
              ? 'secure_storage_unavailable'
              : 'recipe_write_failed',
        ),
      );
      _safeNotify();
      rethrow;
    }
  }

  SubStoreRecipe createEmptyRecipe({String name = '新建组合订阅'}) => SubStoreRecipe(
    id: _generateId('ss'),
    name: name,
    sources: [
      if (_profiles.isNotEmpty)
        SubStoreSource(
          id: _generateId('src'),
          label: _profiles.first.name,
          kind: SubStoreSourceKind.profile,
          profileId: _profiles.first.id,
        ),
    ],
    operators: const [],
    updatedAt: DateTime.now(),
  );

  Future<void> deleteRecipe(String id) async {
    final removedRecipe = _recipes.where((r) => r.id == id).firstOrNull;
    final candidate = _recipes.where((r) => r.id != id).toList();
    final inlineCount = candidate.fold<int>(
      0,
      (acc, r) => acc + r.sources.where((s) => s.inlineText.isNotEmpty).length,
    );
    try {
      final jsonText = await _serializeRecipes(candidate);
      await _atomicWriteText(_recipesFile, jsonText);
      // Commit in-memory state ONLY after atomic write succeeds.
      _recipes
        ..clear()
        ..addAll(candidate);
      _sealedInlineBySourceId
        ..clear()
        ..addAll(_pendingSealedInlineBySourceId ?? const {});
      _pendingSealedInlineBySourceId = null;
      if (removedRecipe != null) {
        for (final s in removedRecipe.sources) {
          _undecryptedInlineSourceIds.remove(s.id);
          if (s.inlineText.isNotEmpty) {
            LogRedactor.unregisterSensitiveValue(s.inlineText);
          }
        }
      }
      _updateRecipesPersistence(
        WorkshopPersistenceEntry(
          status: WorkshopPersistenceStatus.saved,
          hasSecret: inlineCount > 0,
          secretCount: inlineCount,
          secretProtection: inlineCount == 0
              ? SecretProtectionStatus.none
              : SecretProtectionStatus.protected,
          lastSavedAt: DateTime.now().toUtc(),
        ),
      );
      _safeNotify();
    } catch (e) {
      _pendingSealedInlineBySourceId = null;
      final prevInlineCount = _recipes.fold<int>(
        0,
        (acc, r) => acc + r.sources.where((s) => s.inlineText.isNotEmpty).length,
      );
      _updateRecipesPersistence(
        WorkshopPersistenceEntry(
          status: WorkshopPersistenceStatus.failed,
          hasSecret: prevInlineCount > 0,
          secretCount: prevInlineCount,
          secretProtection: _workshopPersistenceState.recipes.secretProtection,
          retainedPreviousState: true,
          lastSavedAt: _workshopPersistenceState.recipes.lastSavedAt,
          lastError: LogRedactor.sanitizeError(e),
          errorCode: 'recipe_delete_write_failed',
        ),
      );
      _safeNotify();
      rethrow;
    }
  }

  Future<SubStorePipelineResult> runRecipe(SubStoreRecipe recipe) async {
    final resolved = <String, String>{};
    for (final src in recipe.sources) {
      if (!src.enabled) continue;
      switch (src.kind) {
        case SubStoreSourceKind.profile:
          resolved[src.id] = await readProfileYaml(src.profileId);
        case SubStoreSourceKind.inlineText:
          resolved[src.id] = src.inlineText;
        case SubStoreSourceKind.localFile:
          final f = File(src.localPath);
          resolved[src.id] = f.existsSync() ? await f.readAsString() : '';
      }
    }
    return SubStoreEngine.runRecipe(
      recipe: recipe,
      resolvedSourceTexts: resolved,
    );
  }

  Future<SubscriptionProfile> materializeRecipeAsProfile(SubStoreRecipe recipe) async {
    final result = await runRecipe(
      recipe.copyWith(outputFormat: SubStoreOutputFormat.clashYamlFull),
    );
    return _importRawContent(
      rawContent: result.outputText,
      name: recipe.name,
      sourceType: SubscriptionSourceType.subStoreRecipe,
      subStoreRecipeId: recipe.id,
    );
  }

  Future<void> updateRemoteSubStoreSettings(
    RemoteSubStoreSettings next, {
    bool preserveExistingSealedToken = true,
  }) async {
    try {
      final keepSealed = preserveExistingSealedToken &&
          _remoteApiTokenUndecrypted &&
          next.apiToken.trim().isEmpty;
      final serialized = await _serializeSettings(
        geo: _geoSettings,
        remote: next,
        preserveExistingSealedToken: keepSealed,
      );
      await _atomicWriteText(_settingsFile, serialized.jsonText);
      // Commit in-memory state ONLY after atomic write succeeds.
      _remoteSubStore = next;
      _sealedRemoteApiToken = serialized.sealedApiToken;
      if (next.apiToken.trim().isNotEmpty) {
        _remoteApiTokenUndecrypted = false;
        LogRedactor.registerSensitiveValue(next.apiToken.trim());
      } else if (!keepSealed) {
        _remoteApiTokenUndecrypted = false;
      }
      final hasSecret = next.hasApiToken || serialized.sealedApiToken.isNotEmpty;
      _updateRemotePersistence(
        WorkshopPersistenceEntry(
          status: WorkshopPersistenceStatus.saved,
          hasSecret: hasSecret,
          secretCount: hasSecret ? 1 : 0,
          secretProtection: hasSecret
              ? SecretProtectionStatus.protected
              : SecretProtectionStatus.none,
          lastSavedAt: DateTime.now().toUtc(),
        ),
      );
      _safeNotify();
    } catch (e) {
      final prevHasSecret =
          _remoteSubStore.hasApiToken || _sealedRemoteApiToken.isNotEmpty;
      _updateRemotePersistence(
        WorkshopPersistenceEntry(
          status: WorkshopPersistenceStatus.failed,
          hasSecret: prevHasSecret,
          secretCount: prevHasSecret ? 1 : 0,
          secretProtection:
              _workshopPersistenceState.remoteSubStore.secretProtection,
          retainedPreviousState: true,
          lastSavedAt: _workshopPersistenceState.remoteSubStore.lastSavedAt,
          lastError: LogRedactor.sanitizeError(e),
          errorCode: e is StateError
              ? 'secure_storage_unavailable'
              : 'remote_settings_write_failed',
        ),
      );
      _safeNotify();
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // GeoX Resources Management
  // ---------------------------------------------------------------------------

  static const List<(String, String)> geoAssetSpecs = [
    ('GEOIP', 'GEOIP.dat'),
    ('MMDB', 'GEOIP.metadb'),
    ('GEOSITE', 'GEOSITE.dat'),
    ('ASN', 'ASN.mmdb'),
  ];

  Future<List<GeoResourceInfo>> inspectGeoResources() => _trackOp(() async {
    final homeDir = coreSession?.backend.activeHomeDir ??
        coreSession?.isolatedConfig.homeDir ??
        storageDir;
    final list = <GeoResourceInfo>[];
    for (final (geoType, filename) in geoAssetSpecs) {
      final f = File('$homeDir${Platform.pathSeparator}$filename');
      final exists = f.existsSync();
      var size = 0;
      DateTime? mtime;
      var hash = '';
      if (exists) {
        final stat = await f.stat();
        size = stat.size;
        mtime = stat.modified.toUtc();
        // Avoid blocking UI for huge files (>64MB); compute SHA-256 otherwise.
        if (size > 0 && size <= 64 * 1024 * 1024) {
          hash = await sha256FileHex(f);
        }
      }
      final prev =
          _geoResourceStates[geoType] ?? GeoResourceUpdateState(geoType: geoType);
      final updatedState = prev.copyWith(
        fileExists: exists,
        fileByteLength: size,
        fileModifiedAt: mtime,
        fileSha256: hash,
      );
      _geoResourceStates[geoType] = updatedState;
      list.add(
        GeoResourceInfo(
          geoType: geoType,
          filename: filename,
          path: f.path,
          exists: exists,
          byteLength: size,
          modifiedAt: mtime,
          sha256: hash,
          configuredUrl: _geoSettings.urls[geoType.toLowerCase()] ??
              _geoSettings.urls[geoType] ??
              '',
          updating: _geoUpdating[geoType] == true || updatedState.isBusy,
          lastError: _geoErrors[geoType] ?? '',
          updatePhase: updatedState.phase,
          requestId: updatedState.requestId,
          lastRequestedAt: updatedState.requestedAt,
          lastCompletedAt: updatedState.completedAt,
          updateMessage: updatedState.message,
          skipped: updatedState.skipped,
        ),
      );
    }
    return list;
  }());

  Future<GeoSettingsUpdateResult> updateGeoSettings(GeoXSettings next) async {
    final nowUtc = DateTime.now().toUtc();
    // 1. Persist locally first without corrupting memory if write fails.
    try {
      final serialized = await _serializeSettings(
        geo: next,
        remote: _remoteSubStore,
        preserveExistingSealedToken: true,
      );
      await _atomicWriteText(_settingsFile, serialized.jsonText);
      _geoSettings = next;
    } catch (e) {
      final safeErr = _sanitizeGeoMessage(e.toString());
      final result = GeoSettingsUpdateResult(
        localSaved: false,
        coreApplyStatus: GeoCoreApplyStatus.skipped,
        autoUpdateRequested: next.autoUpdate,
        autoUpdateActive: false,
        intervalHours: next.intervalHours,
        updatedAt: nowUtc,
        errorCode: 'geo_settings_save_failed',
        message: 'GeoX 设置本机保存失败：$safeErr',
      );
      _lastGeoSettingsResult = result;
      _safeNotify();
      return result;
    }

    // 2. Push to running core and truthfully record adoption result.
    final cs = coreSession;
    if (cs == null || !cs.backend.isRunning) {
      final result = GeoSettingsUpdateResult(
        localSaved: true,
        coreApplyStatus: GeoCoreApplyStatus.notRunning,
        autoUpdateRequested: next.autoUpdate,
        autoUpdateActive: false,
        intervalHours: next.intervalHours,
        updatedAt: nowUtc,
        errorCode: 'core_not_running',
        message: 'GeoX 设置已保存至本机；内核未启动，自动更新尚未运行',
      );
      _lastGeoSettingsResult = result;
      _safeNotify();
      return result;
    }

    try {
      await cs.backend.updateGeoSettings(
        autoUpdate: next.autoUpdate,
        intervalHours: next.intervalHours,
        geoxUrls: next.urls,
      );
      final result = GeoSettingsUpdateResult(
        localSaved: true,
        coreApplyStatus: GeoCoreApplyStatus.applied,
        autoUpdateRequested: next.autoUpdate,
        autoUpdateActive: next.autoUpdate,
        intervalHours: next.intervalHours,
        updatedAt: nowUtc,
        message: next.autoUpdate
            ? 'GeoX 设置已保存并应用至运行中内核，自动更新已启用（每 ${next.intervalHours} 小时）'
            : 'GeoX 设置已保存并应用至运行中内核，自动更新已关闭',
      );
      _lastGeoSettingsResult = result;
      _safeNotify();
      return result;
    } catch (e) {
      final safeErr = _sanitizeGeoMessage(e.toString());
      final result = GeoSettingsUpdateResult(
        localSaved: true,
        coreApplyStatus: GeoCoreApplyStatus.failed,
        autoUpdateRequested: next.autoUpdate,
        autoUpdateActive: false,
        intervalHours: next.intervalHours,
        updatedAt: nowUtc,
        errorCode: 'geo_settings_core_apply_failed',
        message: 'GeoX 设置已保存至本机，但下发至运行中内核失败：$safeErr',
      );
      _lastGeoSettingsResult = result;
      _safeNotify();
      return result;
    }
  }

  Future<({bool success, String message})> triggerGeoUpdate(String geoType) async {
    final key = geoType.toUpperCase();
    final nowUtc = DateTime.now().toUtc();
    final reqId = 'geo_${++_geoRequestSeq}';
    final prev = _geoResourceStates[key] ?? GeoResourceUpdateState(geoType: key);
    final cs = coreSession;
    if (cs == null || !cs.backend.isRunning) {
      _geoErrors[key] = '内核尚未启动，无法触发 Geo 更新';
      _geoResourceStates[key] = prev.copyWith(
        phase: GeoUpdatePhase.failed,
        requestId: reqId,
        requestedAt: nowUtc,
        completedAt: nowUtc,
        errorCode: 'core_not_running',
        message: '内核尚未启动，无法触发 $key 更新',
      );
      _safeNotify();
      return (success: false, message: '内核尚未启动，无法触发 Geo 更新');
    }
    _geoUpdating[key] = true;
    _geoErrors.remove(key);
    _geoResourceStates[key] = prev.copyWith(
      phase: GeoUpdatePhase.requested,
      requestId: reqId,
      requestedAt: nowUtc,
      skipped: false,
      errorCode: '',
      message: '已提交 $key 更新请求，等待内核执行结果',
    );
    _safeNotify();
    try {
      await cs.backend.updateGeoData(key);
      // Core `geo.update` spawns async download and emits `geoUpdate` events.
      // Only mark `requested` here; completion is updated by `_onGeoUpdateEvent`.
      final current = _geoResourceStates[key];
      if (current != null &&
          current.requestId == reqId &&
          current.phase == GeoUpdatePhase.requested) {
        _geoResourceStates[key] = current.copyWith(
          phase: GeoUpdatePhase.requested,
          message: '已向内核发起 $key 更新请求（下载结果待内核回报）',
        );
      }
      _safeNotify();
      return (success: true, message: '已向内核发起 $key 更新请求（尚未确认下载完成）');
    } catch (e) {
      final safeErr = _sanitizeGeoMessage(e.toString());
      _geoUpdating[key] = false;
      _geoErrors[key] = safeErr;
      _geoResourceStates[key] = prev.copyWith(
        phase: GeoUpdatePhase.failed,
        requestId: reqId,
        requestedAt: nowUtc,
        completedAt: DateTime.now().toUtc(),
        errorCode: 'geo_update_request_failed',
        message: '$key 更新请求失败：$safeErr',
      );
      _safeNotify();
      return (success: false, message: '$key 更新失败：$safeErr');
    }
  }

  Future<({bool success, String message})> importLocalGeoFile({
    required String geoType,
    required String sourcePath,
  }) async {
    final nowUtc = DateTime.now().toUtc();
    final key = geoType.toUpperCase();
    final spec = geoAssetSpecs.where((s) => s.$1 == key).firstOrNull;
    if (spec == null) {
      _lastGeoImportResult = GeoImportResult(
        success: false,
        geoType: key,
        filename: '',
        byteLength: 0,
        hadExistingFile: false,
        backupCreated: false,
        rolledBack: false,
        errorCode: 'unsupported_geo_type',
        message: '不支持的 Geo 类型：$key',
        completedAt: nowUtc,
      );
      return (success: false, message: '不支持的 Geo 类型：$key');
    }
    final src = File(sourcePath.trim());
    if (!src.existsSync()) {
      _lastGeoImportResult = GeoImportResult(
        success: false,
        geoType: key,
        filename: spec.$2,
        byteLength: 0,
        hadExistingFile: false,
        backupCreated: false,
        rolledBack: false,
        errorCode: 'source_not_found',
        message: '本地 Geo 文件不存在',
        completedAt: nowUtc,
      );
      return (success: false, message: '本地 Geo 文件不存在');
    }
    final stat = await src.stat();
    if (stat.size <= 0) {
      _lastGeoImportResult = GeoImportResult(
        success: false,
        geoType: key,
        filename: spec.$2,
        byteLength: 0,
        hadExistingFile: false,
        backupCreated: false,
        rolledBack: false,
        errorCode: 'source_empty',
        message: '文件为空，已拒绝导入',
        completedAt: nowUtc,
      );
      return (success: false, message: '文件为空，已拒绝导入');
    }

    final homeDir = coreSession?.backend.activeHomeDir ??
        coreSession?.isolatedConfig.homeDir ??
        storageDir;
    await Directory(homeDir).create(recursive: true);
    final target = File('$homeDir${Platform.pathSeparator}${spec.$2}');
    final uniqueTag =
        '${pid}_${DateTime.now().microsecondsSinceEpoch}_${++_tmpSeq}';
    final backup = File('${target.path}.$uniqueTag.bak');
    final tmp = File('${target.path}.$uniqueTag.tmp');
    final hadExistingFile = target.existsSync();
    var backupCreated = false;
    try {
      if (hadExistingFile) {
        await target.copy(backup.path);
        backupCreated = true;
      }
      await src.copy(tmp.path);
      try {
        await tmp.rename(target.path);
      } on FileSystemException catch (renameErr) {
        // Windows mmap lock while Mihomo core holds the Geo DB open (T1-P2-14).
        if (Platform.isWindows && coreSession?.backend.isRunning == true) {
          throw FileSystemException(
            '运行中内核正占用 ${spec.$2}（Windows 文件映射锁定），请先停止内核后重试导入',
            target.path,
            renameErr.osError,
          );
        }
        rethrow;
      }
      _geoErrors.remove(spec.$1);
      final coreRunning = coreSession?.backend.isRunning == true;
      var reloadNote = '';
      if (coreRunning) {
        final reloaded = await _syncActiveProfileToSession(applyIfRunning: true);
        reloadNote = reloaded ? '，已触发内核重载' : '，内核重载未完成（重启内核后生效）';
      }
      final msg = hadExistingFile
          ? (backupCreated
              ? '已导入 ${spec.$2}（${formatTrafficBytes(stat.size)}），已备份原有文件$reloadNote'
              : '已导入 ${spec.$2}（${formatTrafficBytes(stat.size)}），未能创建旧文件备份$reloadNote')
          : '已首次导入 ${spec.$2}（${formatTrafficBytes(stat.size)}），此前无旧文件，未创建备份$reloadNote';
      _lastGeoImportResult = GeoImportResult(
        success: true,
        geoType: spec.$1,
        filename: spec.$2,
        byteLength: stat.size,
        hadExistingFile: hadExistingFile,
        backupCreated: backupCreated,
        rolledBack: false,
        message: msg,
        completedAt: DateTime.now().toUtc(),
      );
      await _refreshSingleGeoFileMeta(spec.$1);
      final prev = _geoResourceStates[spec.$1] ??
          GeoResourceUpdateState(geoType: spec.$1);
      _geoResourceStates[spec.$1] = prev.copyWith(
        phase: GeoUpdatePhase.succeeded,
        completedAt: DateTime.now().toUtc(),
        skipped: false,
        errorCode: '',
        message: msg,
      );
      _safeNotify();
      return (success: true, message: msg);
    } catch (e) {
      final safeErr = _sanitizeGeoMessage(e.toString());
      var rolledBack = false;
      try {
        if (tmp.existsSync()) await tmp.delete();
        if (backupCreated && backup.existsSync()) {
          await _atomicCopyFile(backup, target);
          rolledBack = true;
        }
      } catch (_) {}
      final msg = backupCreated
          ? (rolledBack
              ? '导入 ${spec.$2} 失败并已恢复旧文件：$safeErr'
              : '导入 ${spec.$2} 失败，且恢复旧文件失败：$safeErr')
          : '首次导入 ${spec.$2} 失败（此前无旧文件）：$safeErr';
      _lastGeoImportResult = GeoImportResult(
        success: false,
        geoType: spec.$1,
        filename: spec.$2,
        byteLength: stat.size,
        hadExistingFile: hadExistingFile,
        backupCreated: backupCreated,
        rolledBack: rolledBack,
        errorCode: 'geo_import_failed',
        message: msg,
        completedAt: DateTime.now().toUtc(),
      );
      _geoErrors[spec.$1] = safeErr;
      final prev = _geoResourceStates[spec.$1] ??
          GeoResourceUpdateState(geoType: spec.$1);
      _geoResourceStates[spec.$1] = prev.copyWith(
        phase: GeoUpdatePhase.failed,
        completedAt: DateTime.now().toUtc(),
        errorCode: 'geo_import_failed',
        message: msg,
      );
      _safeNotify();
      return (success: false, message: msg);
    }
  }

  // ---------------------------------------------------------------------------
  // HTTP Fetch Helper (controlled redirects, size cap, exact header parsing)
  // ---------------------------------------------------------------------------

  bool _isRestrictedRedirectHost(String host) {
    final h = host.trim().toLowerCase().replaceAll('[', '').replaceAll(']', '');
    if (h == 'localhost' || h.endsWith('.localhost')) return true;
    final ip = InternetAddress.tryParse(h);
    if (ip == null) return false;
    if (ip.isLoopback || ip.isLinkLocal || ip.isMulticast) return true;
    final b = ip.rawAddress;
    if (b.length == 4) {
      if (b[0] == 0) return true;
      if (b[0] == 169 && b[1] == 254) return true;
    } else if (b.length == 16) {
      if (b.every((x) => x == 0)) return true;
    }
    return false;
  }

  Future<_FetchedSubscription> _fetchSubscriptionHttp({
    required Uri uri,
    required String userAgent,
    required int timeoutSeconds,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = Duration(seconds: timeoutSeconds);
    final initialHost = uri.host.toLowerCase();
    final initialRestricted = _isRestrictedRedirectHost(initialHost);
    try {
      var currentUri = uri;
      final startedHttps = uri.isScheme('https');
      if (currentUri.userInfo.isNotEmpty ||
          RegExp(r'[\r\n\u0000]').hasMatch(currentUri.toString())) {
        throw const FormatException('订阅链接包含不允许的凭据或控制字符');
      }
      for (var hop = 0; hop < 5; hop++) {
        if (!currentUri.isScheme('http') && !currentUri.isScheme('https')) {
          throw const HttpException('已拦截非 HTTP/HTTPS 协议跳转');
        }
        if (startedHttps && currentUri.isScheme('http')) {
          throw const HttpException('已拦截不安全的 HTTPS → HTTP 降级跳转');
        }
        final req = await client
            .getUrl(currentUri)
            .timeout(Duration(seconds: timeoutSeconds));
        req.followRedirects = false;
        req.headers.set(
          HttpHeaders.userAgentHeader,
          userAgent.trim().isNotEmpty
              ? userAgent.trim()
              : SubscriptionProfile.defaultUserAgent,
        );
        final resp = await req
            .close()
            .timeout(Duration(seconds: timeoutSeconds));

        if (resp.statusCode >= 300 && resp.statusCode < 400) {
          final loc = resp.headers.value(HttpHeaders.locationHeader);
          if (loc == null || loc.isEmpty) {
            throw HttpException('重定向响应缺少 Location 头 (${resp.statusCode})');
          }
          if (RegExp(r'[\r\n\u0000]').hasMatch(loc)) {
            throw const HttpException('重定向目标包含非法控制字符');
          }
          final nextUri = currentUri.resolve(loc);
          if (nextUri.userInfo.isNotEmpty) {
            throw const HttpException('已拦截含内嵌凭据的重定向目标');
          }
          if (!initialRestricted && _isRestrictedRedirectHost(nextUri.host)) {
            throw const HttpException('已拦截指向本地回环或链路本地地址的重定向');
          }
          currentUri = nextUri;
          await resp.drain<void>();
          continue;
        }

        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          await resp.drain<void>();
          throw HttpException('HTTP ${resp.statusCode} ${resp.reasonPhrase}');
        }

        final chunks = <int>[];
        await for (final chunk in resp.timeout(Duration(seconds: timeoutSeconds))) {
          chunks.addAll(chunk);
          if (chunks.length > maxDownloadBytes) {
            throw const FormatException('订阅响应超过大小上限 (20 MB)');
          }
        }
        final body = utf8.decode(chunks, allowMalformed: false).trim();
        if (body.isEmpty) {
          throw const FormatException('订阅服务器返回空内容');
        }

        final userinfoRaw = resp.headers.value('subscription-userinfo');
        final intervalRaw = resp.headers.value('profile-update-interval');
        final webUrl = resp.headers.value('profile-web-page-url') ?? '';
        final supportUrl = resp.headers.value('support-url') ?? '';
        final disposition = resp.headers.value('content-disposition') ?? '';

        return _FetchedSubscription(
          body: body,
          userinfo: SubscriptionUserinfo.parseHeader(userinfoRaw),
          updateIntervalHours: int.tryParse(intervalRaw?.trim() ?? ''),
          webPageUrl: webUrl.trim(),
          supportUrl: supportUrl.trim(),
          suggestedName: _parseDispositionFilename(disposition),
        );
      }
      throw const HttpException('重定向次数过多');
    } finally {
      client.close(force: true);
    }
  }

  String _normalizeDownloadedBodyToYaml(
    String rawBody, {
    required String profileName,
  }) {
    if (ShareLinkCodec.looksLikeShareLinks(rawBody)) {
      final decoded = ShareLinkCodec.decodeText(rawBody);
      if (decoded.proxies.isEmpty) {
        throw const FormatException('分享链接或 Base64 订阅未解析出任何有效节点');
      }
      return SubStoreEngine.formatOutput(
        proxies: decoded.proxies,
        format: SubStoreOutputFormat.clashYamlFull,
        profileName: profileName,
      );
    }
    return rawBody;
  }

  String _parseDispositionFilename(String header) {
    if (header.isEmpty) return '';
    final utf8Match = RegExp(r"filename\*=UTF-8''([^;]+)", caseSensitive: false)
        .firstMatch(header);
    if (utf8Match != null) {
      try {
        return Uri.decodeComponent(utf8Match.group(1)!.trim())
            .replaceAll(RegExp(r'\.(ya?ml)$', caseSensitive: false), '');
      } catch (_) {}
    }
    final plain = RegExp(r'filename="?([^";]+)"?', caseSensitive: false)
        .firstMatch(header);
    if (plain != null) {
      return plain
          .group(1)!
          .trim()
          .replaceAll(RegExp(r'\.(ya?ml)$', caseSensitive: false), '');
    }
    return '';
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _autoUpdateTimer?.cancel();
    _detachNodeExitStoreListener();
    _detachGeoUpdateListener();
    _ownedNodeExitStore?.dispose();
    for (final p in _profiles) {
      if (p.url.trim().isNotEmpty) {
        LogRedactor.unregisterSensitiveValue(p.url.trim());
      }
    }
    if (_remoteSubStore.apiToken.trim().isNotEmpty) {
      LogRedactor.unregisterSensitiveValue(_remoteSubStore.apiToken.trim());
    }
    _sealedUrlByProfileId.clear();
    _sealedInlineBySourceId.clear();
    _undecryptedInlineSourceIds.clear();
    _profileRevisions.clear();
    _profileNodeIndex.clear();
    _yamlCache.clear();
    _yamlCacheMeta.clear();
    _yamlCacheTotalBytes = 0;
    super.dispose();
  }
}

class _CachedYamlMeta {
  const _CachedYamlMeta({
    required this.content,
    required this.sha256,
    required this.byteLength,
    this.modifiedAtUtc,
  });

  final String content;
  final String sha256;
  final int byteLength;
  final DateTime? modifiedAtUtc;
}

class _ProfileNodeIndex {
  const _ProfileNodeIndex({
    required this.sourceKey,
    required this.nodeIdByName,
  });

  final String sourceKey;
  final Map<String, String> nodeIdByName;
}

class _FetchedSubscription {
  const _FetchedSubscription({
    required this.body,
    required this.userinfo,
    this.updateIntervalHours,
    this.webPageUrl = '',
    this.supportUrl = '',
    this.suggestedName = '',
  });

  final String body;
  final SubscriptionUserinfo userinfo;
  final int? updateIntervalHours;
  final String webPageUrl;
  final String supportUrl;
  final String suggestedName;
}
