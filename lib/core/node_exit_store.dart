import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'backend_state.dart';
import 'ip_lookup.dart';
import 'subscription_models.dart';

/// Deterministic, opaque, source-isolated node identity utilities for
/// node-level verified exit records.
///
/// Design invariants:
/// - NEVER derives identity solely from a node's display name.
/// - Preserves identity across subscription rename, node rename, key/list
///   reordering, and re-importing the same source.
/// - Invalidates identity on any substantive connection parameter change.
/// - Isolates identities across distinct subscriptions and providers.
/// - Produces opaque `nd_<32 hex>` identifiers that leak no IP, host, port,
///   password, URL, or display name.
class NodeExitIdentity {
  NodeExitIdentity._();

  static const Set<String> _builtInNames = {
    'DIRECT',
    'REJECT',
    'REJECT-DROP',
    'COMPATIBLE',
    'PASS',
  };

  static const Set<String> _nonLeafTypes = {
    '',
    'unknown',
    'direct',
    'reject',
    'rejectdrop',
    'reject-drop',
    'compatible',
    'pass',
    'selector',
    'select',
    'urltest',
    'url-test',
    'fallback',
    'loadbalance',
    'load-balance',
    'relay',
  };

  static const Set<String> _ambiguousGroupTypes = {
    'loadbalance',
    'load-balance',
    'relay',
  };

  /// Display-only metadata keys excluded from the connection fingerprint so
  /// renaming a node or editing purely cosmetic metadata keeps its record.
  static const Set<String> _nonSubstantiveProxyKeys = {
    'name',
    'provider-name',
    'x-flag',
    'flag',
    'emoji',
    'remarks',
    'remark',
    'note',
    'notes',
    'description',
    'comment',
    'icon',
  };

  static bool isBuiltInName(String rawName) =>
      _builtInNames.contains(rawName.trim().toUpperCase());

  static bool isNonLeafType(String rawType) =>
      _nonLeafTypes.contains(rawType.trim().toLowerCase());

  static bool isAmbiguousGroupType(String rawType) =>
      _ambiguousGroupTypes.contains(rawType.trim().toLowerCase());

  static bool isBuiltInOrNonLeaf(String name, String type) =>
      isBuiltInName(name) || isNonLeafType(type);

  /// Normalizes a 2-letter ISO country/region code to uppercase.
  /// Preserves `HK`, `TW`, `MO`, `CN`, `US`, `JP`, etc. independently.
  static String normalizeCountryCode(String raw) {
    final upper = raw.trim().toUpperCase();
    return RegExp(r'^[A-Z]{2}$').hasMatch(upper) ? upper : '';
  }

  /// Computes an opaque source scope key for a [SubscriptionProfile].
  static String computeSourceKey(SubscriptionProfile profile) {
    switch (profile.sourceType) {
      case SubscriptionSourceType.remoteUrl:
        final trimmed = profile.url.trim();
        if (trimmed.isNotEmpty) {
          final canonical = _canonicalizeRemoteUrl(trimmed);
          return _hashHex('meridian:src:url:v1:$canonical');
        }
      case SubscriptionSourceType.localFile:
        final trimmed = profile.localSourcePath.trim();
        if (trimmed.isNotEmpty) {
          final normalized = _normalizeLocalPath(trimmed);
          return _hashHex('meridian:src:file:v1:$normalized');
        }
      case SubscriptionSourceType.subStoreRecipe:
        final trimmed = profile.subStoreRecipeId.trim();
        if (trimmed.isNotEmpty) {
          return _hashHex('meridian:src:recipe:v1:$trimmed');
        }
      case SubscriptionSourceType.pastedText:
      case SubscriptionSourceType.shareLinks:
        break;
    }
    return _hashHex('meridian:src:profile:v1:${profile.id.trim()}');
  }

  /// Computes an opaque, deterministic `nodeId` for a real leaf proxy map
  /// within [sourceKey], or returns `null` if [proxy] is a group, built-in,
  /// or lacks required connection identity fields.
  static String? computeNodeId({
    required String sourceKey,
    required Map<String, dynamic> proxy,
    String providerName = '',
  }) {
    final cleanSource = sourceKey.trim();
    if (cleanSource.isEmpty) return null;

    final name = (proxy['name'] as String?)?.trim() ?? '';
    if (name.isNotEmpty && isBuiltInName(name)) return null;

    final rawType = proxy['type']?.toString().trim().toLowerCase() ?? '';
    if (isNonLeafType(rawType)) return null;

    final canonicalType = switch (rawType) {
      'shadowsocks' => 'ss',
      'hysteria2' => 'hy2',
      _ => rawType,
    };

    final canonical = _canonicalizeProxyMap(proxy, canonicalType);
    if (canonical == null) return null;

    final effectiveProvider = providerName.trim().isNotEmpty
        ? providerName.trim()
        : (proxy['provider-name']?.toString().trim() ?? '');
    final providerPart =
        effectiveProvider.isNotEmpty ? 'provider:$effectiveProvider' : '';

    final payload = jsonEncode(canonical);
    final hex = _hashHex(
      'meridian:node:v1\n$cleanSource\n$providerPart\n$payload',
    );
    return 'nd_${hex.substring(0, 32)}';
  }

  static Map<String, dynamic>? _canonicalizeProxyMap(
    Map<String, dynamic> proxy,
    String canonicalType,
  ) {
    // Require a substantive endpoint address (or non-empty peers list for WireGuard).
    final server = proxy['server']?.toString().trim() ?? '';
    final peers = proxy['peers'];
    final hasPeers = peers is List && peers.isNotEmpty;
    if (server.isEmpty && !(canonicalType == 'wireguard' && hasPeers)) {
      return null;
    }

    final sorted = SplayTreeMap<String, dynamic>();
    for (final entry in proxy.entries) {
      final key = entry.key.trim();
      if (key.isEmpty || _nonSubstantiveProxyKeys.contains(key.toLowerCase())) {
        continue;
      }
      final value = entry.value;
      if (value == null) continue;
      if (key == 'type') {
        sorted[key] = canonicalType;
      } else if (key == 'server' && value is String) {
        sorted[key] = value.trim().toLowerCase();
      } else if (key == 'port') {
        sorted[key] = _normalizeIntLike(value);
      } else {
        final norm = _normalizeJsonValue(value);
        if (norm != null) {
          sorted[key] = norm;
        }
      }
    }
    sorted['type'] = canonicalType;
    return sorted;
  }

  static dynamic _normalizeIntLike(dynamic value) {
    if (value is int) return value;
    if (value is num && value == value.roundToDouble()) return value.toInt();
    if (value is String) {
      final parsed = int.tryParse(value.trim());
      if (parsed != null) return parsed;
    }
    return value;
  }

  static dynamic _normalizeJsonValue(dynamic value) {
    if (value == null) return null;
    if (value is bool || value is num || value is String) return value;
    if (value is List) {
      return [
        for (final item in value)
          if (item != null) _normalizeJsonValue(item),
      ];
    }
    if (value is Map) {
      final sorted = SplayTreeMap<String, dynamic>();
      for (final entry in value.entries) {
        final k = entry.key.toString();
        final v = _normalizeJsonValue(entry.value);
        if (v != null) {
          sorted[k] = v;
        }
      }
      return sorted;
    }
    return value.toString();
  }

  static String _canonicalizeRemoteUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      return rawUrl;
    }
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final includePort = uri.hasPort &&
        !((scheme == 'http' && uri.port == 80) ||
            (scheme == 'https' && uri.port == 443));
    final authority = includePort ? '$host:${uri.port}' : host;
    final userPart = uri.userInfo.isNotEmpty ? '${uri.userInfo}@' : '';
    final path = uri.path;
    final query = uri.hasQuery ? '?${uri.query}' : '';
    // Fragment is client-side only and never sent to subscription servers.
    return '$scheme://$userPart$authority$path$query';
  }

  static String _normalizeLocalPath(String rawPath) {
    var normalized = rawPath.replaceAll('\\', '/');
    if (Platform.isWindows) {
      normalized = normalized.toLowerCase();
    }
    return normalized;
  }

  static String _hashHex(String input) =>
      sha256.convert(utf8.encode(input)).toString();
}

/// Device-local persisted exit verification record for a single leaf node.
///
/// SECURITY: Holds the real public exit IP strictly for local persistence and
/// backend comparison. NEVER expose this type directly to UI, logs, exports,
/// crash reports, backups, or sync payloads. Always convert via
/// [toPublicSummary] before crossing into the UI contract.
@immutable
class PersistedNodeExitRecord {
  const PersistedNodeExitRecord({
    required this.nodeId,
    required this.exitIp,
    required this.countryCode,
    required this.verifiedAt,
    this.sourceKey = '',
  });

  final String nodeId;
  final String exitIp;
  final String countryCode;

  /// Always normalized to UTC.
  final DateTime verifiedAt;

  /// Optional opaque source scope key used for orphan record pruning.
  final String sourceKey;

  BackendVerifiedNodeExit toPublicSummary() => BackendVerifiedNodeExit(
    nodeId: nodeId,
    countryCode: countryCode,
    verifiedAt: verifiedAt.toUtc(),
  );

  Map<String, dynamic> toJson() => {
    'nodeId': nodeId,
    'exitIp': exitIp,
    'countryCode': countryCode,
    'verifiedAt': verifiedAt.toUtc().toIso8601String(),
    if (sourceKey.isNotEmpty) 'sourceKey': sourceKey,
  };

  static PersistedNodeExitRecord? fromJson(Map<String, dynamic> json) {
    final nodeId = (json['nodeId'] as String?)?.trim() ?? '';
    final exitIp = (json['exitIp'] as String?)?.trim() ?? '';
    final cc = NodeExitIdentity.normalizeCountryCode(
      (json['countryCode'] as String?) ?? '',
    );
    final rawDt = (json['verifiedAt'] as String?)?.trim() ?? '';
    final dt = DateTime.tryParse(rawDt)?.toUtc();
    final sourceKey = (json['sourceKey'] as String?)?.trim() ?? '';
    if (nodeId.isEmpty ||
        !isPublicIpAddress(exitIp) ||
        cc.isEmpty ||
        dt == null) {
      return null;
    }
    return PersistedNodeExitRecord(
      nodeId: nodeId,
      exitIp: exitIp,
      countryCode: cc,
      verifiedAt: dt,
      sourceKey: sourceKey,
    );
  }

  /// Redacted string representation so accidental interpolation never leaks IP.
  @override
  String toString() =>
      'PersistedNodeExitRecord(nodeId: $nodeId, countryCode: $countryCode, '
      'verifiedAt: ${verifiedAt.toUtc().toIso8601String()})';
}

/// Abstract local persistence backend for [NodeExitStore].
abstract interface class NodeExitPersistence {
  Future<Map<String, PersistedNodeExitRecord>> load();
  Future<void> save(Map<String, PersistedNodeExitRecord> records);
}

/// Atomic device-local file persistence excluded from cloud/LAN sync,
/// subscription backups, logs, and Android Auto Backup (`no_backup/`).
class FileNodeExitPersistence implements NodeExitPersistence {
  FileNodeExitPersistence({this.fileOverride});

  static const int schemaVersion = 1;
  static String? _androidNoBackupDirOverride;

  /// Configures the exact Android `noBackupFilesDir` reported by native
  /// `getAppDirs()` before the first read/write.
  static void configureAndroidNoBackupDir(String path) {
    final trimmed = path.trim();
    if (trimmed.isNotEmpty) {
      _androidNoBackupDirOverride = trimmed;
    }
  }

  final File? fileOverride;
  int _tmpSeq = 0;

  File _resolveFile() {
    if (fileOverride != null) return fileOverride!;
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        return File('$appData\\Meridian\\node_exit_records.json');
      }
      if (kDebugMode) {
        return File(r'C:\dev\meridian-data\node_exit_records.json');
      }
      return File('${Directory.systemTemp.path}\\Meridian\\node_exit_records.json');
    }
    if (Platform.isAndroid) {
      final sep = Platform.pathSeparator;
      final dir = _androidNoBackupDirOverride ??
          '${Directory.systemTemp.parent.path}${sep}no_backup';
      return File('$dir${sep}node_exit_records.json');
    }
    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        Directory.systemTemp.path;
    final sep = Platform.pathSeparator;
    return File('$home$sep.config${sep}meridian${sep}node_exit_records.json');
  }

  @override
  Future<Map<String, PersistedNodeExitRecord>> load() async {
    try {
      final file = _resolveFile();
      if (!await file.exists()) return {};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return {};
      final rawRecords = decoded['records'];
      if (rawRecords is! Map) return {};
      final out = <String, PersistedNodeExitRecord>{};
      for (final entry in rawRecords.entries) {
        final key = entry.key.toString().trim();
        final value = entry.value;
        if (key.isEmpty || value is! Map) continue;
        final rec = PersistedNodeExitRecord.fromJson(
          Map<String, dynamic>.from(value),
        );
        if (rec != null && rec.nodeId == key) {
          out[key] = rec;
        }
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  @override
  Future<void> save(Map<String, PersistedNodeExitRecord> records) async {
    final file = _resolveFile();
    await file.parent.create(recursive: true);
    final tmp = File(
      '${file.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}_${++_tmpSeq}.tmp',
    );
    final payload = {
      'version': schemaVersion,
      'records': {
        for (final entry in records.entries) entry.key: entry.value.toJson(),
      },
    };
    try {
      await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
        flush: true,
      );
      await tmp.rename(file.path);
    } catch (e) {
      debugPrint('[NodeExitStore] save failed: ${e.runtimeType}');
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }
}

/// In-memory persistence backend for isolated unit tests.
class MemoryNodeExitPersistence implements NodeExitPersistence {
  MemoryNodeExitPersistence([
    Map<String, PersistedNodeExitRecord>? initial,
  ]) : _stored = initial == null
            ? {}
            : Map<String, PersistedNodeExitRecord>.from(initial);

  Map<String, PersistedNodeExitRecord> _stored;
  bool failOnSave = false;
  int loadCount = 0;
  int saveCount = 0;

  Map<String, PersistedNodeExitRecord> get rawStored =>
      Map.unmodifiable(_stored);

  @override
  Future<Map<String, PersistedNodeExitRecord>> load() async {
    loadCount++;
    return Map<String, PersistedNodeExitRecord>.from(_stored);
  }

  @override
  Future<void> save(Map<String, PersistedNodeExitRecord> records) async {
    if (failOnSave) {
      throw const FileSystemException('Simulated disk write failure');
    }
    saveCount++;
    _stored = Map<String, PersistedNodeExitRecord>.from(records);
  }
}

/// Thread-safe (event-loop serialized), local-only store for node-level
/// verified exit records with O(1) synchronous in-memory queries.
class NodeExitStore extends ChangeNotifier {
  NodeExitStore({
    NodeExitPersistence? persistence,
    this.maxRecords = defaultMaxRecords,
  }) : _persistence = persistence ?? FileNodeExitPersistence();

  static const int defaultMaxRecords = 2000;

  final NodeExitPersistence _persistence;
  final int maxRecords;
  final Map<String, PersistedNodeExitRecord> _records = {};
  Future<void> _queue = Future<void>.value();
  Future<void>? _loadFuture;
  bool _loaded = false;
  bool _disposed = false;

  bool get isLoaded => _loaded;
  int get recordCount => _records.length;

  void _evictOverflow(Map<String, PersistedNodeExitRecord> target) {
    if (maxRecords <= 0 || target.length <= maxRecords) return;
    final entries = target.entries.toList()
      ..sort(
        (a, b) => a.value.verifiedAt.toUtc().compareTo(b.value.verifiedAt.toUtc()),
      );
    final toDrop = entries.length - maxRecords;
    for (var i = 0; i < toDrop; i++) {
      target.remove(entries[i].key);
    }
  }

  /// Loads persisted records from local storage once (subsequent calls reuse
  /// the in-flight or completed load). Never throws on corrupt files.
  Future<void> load() {
    return _loadFuture ??= _enqueue(() async {
      final loaded = await _persistence.load();
      if (_disposed) return;
      for (final entry in loaded.entries) {
        final existing = _records[entry.key];
        if (existing == null ||
            entry.value.verifiedAt.toUtc().isAfter(existing.verifiedAt.toUtc())) {
          _records[entry.key] = entry.value;
        }
      }
      _loaded = true;
      _safeNotify();
    });
  }

  /// Synchronous O(1) in-memory read returning the UI-safe public summary
  /// (`nodeId`, `countryCode`, UTC `verifiedAt`), or `null` if unverified.
  BackendVerifiedNodeExit? getPublic(String nodeId) {
    final rec = _records[nodeId];
    return rec?.toPublicSummary();
  }

  /// Synchronous O(1) backend-internal read including raw local exit IP.
  PersistedNodeExitRecord? getRecord(String nodeId) => _records[nodeId];

  /// Atomically records a verified exit for [nodeId] if and only if:
  /// - [nodeId] is non-empty;
  /// - [exitIp] is a valid public IP address;
  /// - [countryCode] is a valid 2-letter uppercase ISO code (`HK`/`TW`/`MO` distinct);
  /// - [verifiedAt] (normalized to UTC) is strictly newer than any existing record.
  ///
  /// Persists to local storage first; notifies listeners only after persistence succeeds.
  /// On write failure, preserves the previous in-memory record and returns `false`.
  Future<bool> recordVerifiedExit({
    required String nodeId,
    required String exitIp,
    required String countryCode,
    required DateTime verifiedAt,
    String sourceKey = '',
  }) {
    final cleanId = nodeId.trim();
    final cleanIp = exitIp.trim();
    final cleanSourceKey = sourceKey.trim();
    final cc = NodeExitIdentity.normalizeCountryCode(countryCode);
    final utc = verifiedAt.toUtc();
    if (cleanId.isEmpty || !isPublicIpAddress(cleanIp) || cc.isEmpty) {
      return Future<bool>.value(false);
    }

    return _enqueue<bool>(() async {
      if (_disposed) return false;
      final existing = _records[cleanId];
      if (existing != null && !utc.isAfter(existing.verifiedAt.toUtc())) {
        return false;
      }

      final nextRec = PersistedNodeExitRecord(
        nodeId: cleanId,
        exitIp: cleanIp,
        countryCode: cc,
        verifiedAt: utc,
        sourceKey: cleanSourceKey.isNotEmpty
            ? cleanSourceKey
            : (existing?.sourceKey ?? ''),
      );
      final candidate = Map<String, PersistedNodeExitRecord>.from(_records)
        ..[cleanId] = nextRec;
      _evictOverflow(candidate);
      try {
        await _persistence.save(candidate);
      } catch (_) {
        // Disk write failure MUST keep previous successful record intact.
        return false;
      }
      if (_disposed) return false;
      _records
        ..clear()
        ..addAll(candidate);
      _safeNotify();
      return true;
    });
  }

  /// Removes persisted records whose recorded `sourceKey` is non-empty and
  /// absent from [activeSourceKeys]. Returns the number of pruned entries.
  Future<int> pruneOrphanSourceKeys(Set<String> activeSourceKeys) {
    return _enqueue<int>(() async {
      if (_disposed) return 0;
      final candidate = Map<String, PersistedNodeExitRecord>.from(_records);
      final removeKeys = <String>[];
      for (final entry in candidate.entries) {
        final sk = entry.value.sourceKey;
        if (sk.isNotEmpty && !activeSourceKeys.contains(sk)) {
          removeKeys.add(entry.key);
        }
      }
      if (removeKeys.isEmpty) return 0;
      for (final k in removeKeys) {
        candidate.remove(k);
      }
      try {
        await _persistence.save(candidate);
      } catch (_) {
        return 0;
      }
      if (_disposed) return 0;
      for (final k in removeKeys) {
        _records.remove(k);
      }
      _safeNotify();
      return removeKeys.length;
    });
  }

  /// Explicitly removes records for the given opaque [nodeIds], persists,
  /// and notifies listeners if anything changed.
  Future<bool> removeNodeIds(Iterable<String> nodeIds) {
    return _enqueue<bool>(() async {
      if (_disposed) return false;
      final candidate = Map<String, PersistedNodeExitRecord>.from(_records);
      var changed = false;
      for (final id in nodeIds) {
        if (candidate.remove(id) != null) changed = true;
      }
      if (!changed) return false;
      try {
        await _persistence.save(candidate);
      } catch (_) {
        return false;
      }
      if (_disposed) return false;
      for (final id in nodeIds) {
        _records.remove(id);
      }
      _safeNotify();
      return true;
    });
  }

  /// Waits for all queued loads/saves to complete.
  Future<void> flush() => _queue;

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.catchError((_) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
