import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'mihomo_models.dart';

/// Persisted per-device preferences for Task 08 real node management,
/// speed-test controls, and node-selection policies.
///
/// Defaults strictly preserve manual node selection (auto-select and failover
/// both OFF) and match Clash Party 2.0.6 / FlClash v0.9.5 (`closeAll` on switch).
@immutable
class NodeManagementPrefs {
  const NodeManagementPrefs({
    this.favorites = const {},
    this.sortMode = NodeSortMode.defaultOrder,
    this.hideTimeout = false,
    this.hideNotSelectable = false,
    this.showHiddenGroups = false,
    this.onlyFavorites = false,
    this.onlyAvailable = false,
    this.autoSelectBest = false,
    this.autoFailover = false,
    this.connectionSwitchPolicy = ConnectionSwitchPolicy.closeAll,
    this.delayTestUrl = kDefaultDelayTestUrl,
    this.delayTimeoutMs = 5000,
    this.delayConcurrency = 8,
  });

  static const String kDefaultDelayTestUrl = 'https://www.gstatic.com/generate_204';

  static const List<String> presetTestUrls = [
    'https://www.gstatic.com/generate_204',
    'https://cp.cloudflare.com/generate_204',
    'https://www.apple.com/library/test/success.html',
  ];

  final Set<String> favorites;
  final NodeSortMode sortMode;
  final bool hideTimeout;
  final bool hideNotSelectable;
  final bool showHiddenGroups;
  final bool onlyFavorites;
  final bool onlyAvailable;

  /// Independent toggle: automatically pick lowest-latency node in a
  /// user-selected `Selector` group after delay tests finish. Default FALSE.
  final bool autoSelectBest;

  /// Independent toggle: automatically fail over to another reachable node
  /// when the active node in a `Selector` group fails/times out. Default FALSE.
  final bool autoFailover;

  /// How existing connections are handled when manually or automatically
  /// switching nodes. Matches Clash Party 2.0.6 / FlClash v0.9.5 (`closeAll`).
  final ConnectionSwitchPolicy connectionSwitchPolicy;

  final String delayTestUrl;
  final int delayTimeoutMs;
  final int delayConcurrency;

  NodeManagementPrefs copyWith({
    Set<String>? favorites,
    NodeSortMode? sortMode,
    bool? hideTimeout,
    bool? hideNotSelectable,
    bool? showHiddenGroups,
    bool? onlyFavorites,
    bool? onlyAvailable,
    bool? autoSelectBest,
    bool? autoFailover,
    ConnectionSwitchPolicy? connectionSwitchPolicy,
    String? delayTestUrl,
    int? delayTimeoutMs,
    int? delayConcurrency,
  }) {
    return NodeManagementPrefs(
      favorites: favorites ?? this.favorites,
      sortMode: sortMode ?? this.sortMode,
      hideTimeout: hideTimeout ?? this.hideTimeout,
      hideNotSelectable: hideNotSelectable ?? this.hideNotSelectable,
      showHiddenGroups: showHiddenGroups ?? this.showHiddenGroups,
      onlyFavorites: onlyFavorites ?? this.onlyFavorites,
      onlyAvailable: onlyAvailable ?? this.onlyAvailable,
      autoSelectBest: autoSelectBest ?? this.autoSelectBest,
      autoFailover: autoFailover ?? this.autoFailover,
      connectionSwitchPolicy:
          connectionSwitchPolicy ?? this.connectionSwitchPolicy,
      delayTestUrl: delayTestUrl ?? this.delayTestUrl,
      delayTimeoutMs: (delayTimeoutMs ?? this.delayTimeoutMs).clamp(500, 15000),
      delayConcurrency: (delayConcurrency ?? this.delayConcurrency).clamp(1, 32),
    );
  }

  Map<String, dynamic> toJson() => {
    'favorites': favorites.toList()..sort(),
    'sortMode': sortMode.name,
    'hideTimeout': hideTimeout,
    'hideNotSelectable': hideNotSelectable,
    'showHiddenGroups': showHiddenGroups,
    'onlyFavorites': onlyFavorites,
    'onlyAvailable': onlyAvailable,
    'autoSelectBest': autoSelectBest,
    'autoFailover': autoFailover,
    'connectionSwitchPolicy': connectionSwitchPolicy.name,
    'delayTestUrl': delayTestUrl,
    'delayTimeoutMs': delayTimeoutMs,
    'delayConcurrency': delayConcurrency,
  };

  factory NodeManagementPrefs.fromJson(Map<String, dynamic> json) {
    final rawFavs = json['favorites'];
    final favSet = rawFavs is List
        ? rawFavs.map((e) => e.toString()).where((s) => s.isNotEmpty).toSet()
        : <String>{};
    return NodeManagementPrefs(
      favorites: favSet,
      sortMode: NodeSortMode.tryParse(json['sortMode']?.toString()) ??
          NodeSortMode.defaultOrder,
      hideTimeout: json['hideTimeout'] == true,
      hideNotSelectable: json['hideNotSelectable'] == true,
      showHiddenGroups: json['showHiddenGroups'] == true,
      onlyFavorites: json['onlyFavorites'] == true,
      onlyAvailable: json['onlyAvailable'] == true,
      autoSelectBest: json['autoSelectBest'] == true,
      autoFailover: json['autoFailover'] == true,
      connectionSwitchPolicy: ConnectionSwitchPolicy.tryParse(
            json['connectionSwitchPolicy']?.toString(),
          ) ??
          ConnectionSwitchPolicy.closeAll,
      delayTestUrl: (json['delayTestUrl'] as String?)?.trim().isNotEmpty == true
          ? (json['delayTestUrl'] as String).trim()
          : kDefaultDelayTestUrl,
      delayTimeoutMs: ((json['delayTimeoutMs'] as num?)?.toInt() ?? 5000)
          .clamp(500, 15000),
      delayConcurrency:
          ((json['delayConcurrency'] as num?)?.toInt() ?? 8).clamp(1, 32),
    );
  }
}

/// Device-local storage interface for [NodeManagementPrefs].
abstract interface class NodePrefsStore {
  Future<NodeManagementPrefs> load();
  Future<void> save(NodeManagementPrefs prefs);
}

class InMemoryNodePrefsStore implements NodePrefsStore {
  InMemoryNodePrefsStore([this._prefs = const NodeManagementPrefs()]);

  NodeManagementPrefs _prefs;
  int saveCount = 0;

  @override
  Future<NodeManagementPrefs> load() async => _prefs;

  @override
  Future<void> save(NodeManagementPrefs prefs) async {
    _prefs = prefs;
    saveCount++;
  }
}

class DeviceNodePrefsStore implements NodePrefsStore {
  DeviceNodePrefsStore({
    this.fileOverride,
    this.channel = const MethodChannel('sub.thewyj.uk.meridian/ui_prefs'),
  });

  static const String _storageKey = 'node_management_prefs_v1';

  final File? fileOverride;
  final MethodChannel channel;
  int _tmpSeq = 0;
  Future<void> _writeQueue = Future<void>.value();

  bool get _useAndroidChannel =>
      fileOverride == null &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android;

  File _resolveFile() {
    if (fileOverride != null) return fileOverride!;
    final appData = Platform.environment['APPDATA'];
    if (Platform.isWindows && appData != null && appData.isNotEmpty) {
      return File('$appData\\Meridian\\node_prefs.json');
    }
    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        Directory.current.path;
    final sep = Platform.pathSeparator;
    return File('$home$sep.config${sep}meridian${sep}node_prefs.json');
  }

  File _previousFile(File main) => File('${main.path}.previous');

  @override
  Future<NodeManagementPrefs> load() async {
    try {
      String? raw;
      if (_useAndroidChannel) {
        raw = await channel.invokeMethod<String>(
          'getString',
          const {'key': _storageKey},
        );
      } else if (!kIsWeb) {
        final file = _resolveFile();
        if (await file.exists()) {
          try {
            raw = await file.readAsString();
            final decoded = jsonDecode(raw);
            if (decoded is Map<String, dynamic>) {
              return NodeManagementPrefs.fromJson(decoded);
            }
          } catch (_) {
            raw = null;
          }
        }
        final prev = _previousFile(file);
        if (await prev.exists()) {
          raw = await prev.readAsString();
        }
      }
      if (raw == null || raw.trim().isEmpty) return const NodeManagementPrefs();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return NodeManagementPrefs.fromJson(decoded);
      }
    } catch (_) {}
    return const NodeManagementPrefs();
  }

  @override
  Future<void> save(NodeManagementPrefs prefs) {
    final encoded = const JsonEncoder.withIndent('  ').convert(prefs.toJson());
    _writeQueue = _writeQueue.catchError((_) {}).then((_) async {
      try {
        if (_useAndroidChannel) {
          await channel.invokeMethod<bool>(
            'setString',
            {'key': _storageKey, 'value': encoded},
          );
          return;
        }
        if (kIsWeb) return;
        final file = _resolveFile();
        await file.parent.create(recursive: true);
        final tmp = File(
          '${file.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}_${++_tmpSeq}.tmp',
        );
        try {
          await tmp.writeAsString(encoded, flush: true);
          if (await file.exists()) {
            final prev = _previousFile(file);
            final prevTmp = File('${prev.path}.${++_tmpSeq}.tmp');
            try {
              await prevTmp.writeAsBytes(await file.readAsBytes(), flush: true);
              await prevTmp.rename(prev.path);
            } catch (_) {
              try {
                if (await prevTmp.exists()) await prevTmp.delete();
              } catch (_) {}
            }
          }
          await tmp.rename(file.path);
        } catch (_) {
          if (tmp.existsSync()) await tmp.delete();
          rethrow;
        }
      } catch (_) {}
    });
    return _writeQueue;
  }
}
