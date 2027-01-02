import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'mihomo_models.dart';

/// Time-range filter for historical traffic analytics.
enum TrafficRangeKind {
  today('今日'),
  thisWeek('本周'),
  thisMonth('本月'),
  custom('自定义');

  const TrafficRangeKind(this.label);
  final String label;
}

/// Grouping dimension for historical traffic rankings.
enum TrafficDimension {
  app('应用'),
  domain('域名'),
  node('代理节点'),
  policy('代理策略'),
  protocol('协议');

  const TrafficDimension(this.label);
  final String label;
}

/// Immutable upload/download byte pair.
@immutable
class TrafficBytes {
  const TrafficBytes({this.up = 0, this.down = 0});
  final int up;
  final int down;
  int get total => up + down;

  TrafficBytes add(int dUp, int dDown) =>
      TrafficBytes(up: up + dUp, down: down + dDown);

  Map<String, dynamic> toJson() => {'up': up, 'down': down};

  factory TrafficBytes.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const TrafficBytes();
    return TrafficBytes(
      up: (json['up'] as num?)?.toInt() ?? 0,
      down: (json['down'] as num?)?.toInt() ?? 0,
    );
  }
}

/// One time-series point for trend charts.
@immutable
class TrafficTrendPoint {
  const TrafficTrendPoint({
    required this.label,
    required this.at,
    required this.upBytes,
    required this.downBytes,
  });

  final String label;
  final DateTime at;
  final int upBytes;
  final int downBytes;
  int get totalBytes => upBytes + downBytes;
}

/// One ranked entry in a dimension breakdown.
@immutable
class TrafficRankItem {
  const TrafficRankItem({
    required this.key,
    required this.upBytes,
    required this.downBytes,
    required this.share,
  });

  final String key;
  final int upBytes;
  final int downBytes;
  final double share; // 0.0..1.0
  int get totalBytes => upBytes + downBytes;
}

/// Aggregated historical traffic query result.
@immutable
class TrafficStatsSummary {
  const TrafficStatsSummary({
    required this.totalUpBytes,
    required this.totalDownBytes,
    required this.trend,
    required this.rankings,
    required this.start,
    required this.end,
  });

  final int totalUpBytes;
  final int totalDownBytes;
  final List<TrafficTrendPoint> trend;
  final Map<TrafficDimension, List<TrafficRankItem>> rankings;
  final DateTime start;
  final DateTime end;

  int get totalBytes => totalUpBytes + totalDownBytes;

  List<TrafficRankItem> rankFor(TrafficDimension dim) =>
      rankings[dim] ?? const [];
}

/// Mutable hourly traffic bucket stored persistently on disk.
class _HourBucket {
  _HourBucket({
    required this.hourKey,
    this.upBytes = 0,
    this.downBytes = 0,
    Map<String, TrafficBytes>? byApp,
    Map<String, TrafficBytes>? byDomain,
    Map<String, TrafficBytes>? byNode,
    Map<String, TrafficBytes>? byPolicy,
    Map<String, TrafficBytes>? byProtocol,
  })  : byApp = byApp ?? {},
        byDomain = byDomain ?? {},
        byNode = byNode ?? {},
        byPolicy = byPolicy ?? {},
        byProtocol = byProtocol ?? {};

  final String hourKey; // YYYY-MM-DDTHH (local time)
  int upBytes;
  int downBytes;
  final Map<String, TrafficBytes> byApp;
  final Map<String, TrafficBytes> byDomain;
  final Map<String, TrafficBytes> byNode;
  final Map<String, TrafficBytes> byPolicy;
  final Map<String, TrafficBytes> byProtocol;

  static const int maxKeysPerDimension = 200;

  void addDimension(
    Map<String, TrafficBytes> map,
    String rawKey,
    int dUp,
    int dDown,
    String fallbackUnknown,
  ) {
    if (dUp <= 0 && dDown <= 0) return;
    final key = rawKey.trim().isNotEmpty ? rawKey.trim() : fallbackUnknown;
    if (map.containsKey(key) || map.length < maxKeysPerDimension) {
      final prev = map[key] ?? const TrafficBytes();
      map[key] = prev.add(dUp, dDown);
    } else {
      final prev = map[fallbackUnknown] ?? const TrafficBytes();
      map[fallbackUnknown] = prev.add(dUp, dDown);
    }
  }

  Map<String, dynamic> toJson() => {
        'u': upBytes,
        'd': downBytes,
        'a': {for (final e in byApp.entries) e.key: e.value.toJson()},
        'm': {for (final e in byDomain.entries) e.key: e.value.toJson()},
        'n': {for (final e in byNode.entries) e.key: e.value.toJson()},
        'p': {for (final e in byPolicy.entries) e.key: e.value.toJson()},
        't': {for (final e in byProtocol.entries) e.key: e.value.toJson()},
      };

  static Map<String, TrafficBytes> _decodeMap(dynamic raw) {
    if (raw is! Map) return {};
    final out = <String, TrafficBytes>{};
    for (final entry in raw.entries) {
      final v = entry.value;
      if (v is Map) {
        out[entry.key.toString()] =
            TrafficBytes.fromJson(Map<String, dynamic>.from(v));
      }
    }
    return out;
  }

  factory _HourBucket.fromJson(String hourKey, Map<String, dynamic> json) {
    return _HourBucket(
      hourKey: hourKey,
      upBytes: (json['u'] as num?)?.toInt() ?? 0,
      downBytes: (json['d'] as num?)?.toInt() ?? 0,
      byApp: _decodeMap(json['a']),
      byDomain: _decodeMap(json['m']),
      byNode: _decodeMap(json['n']),
      byPolicy: _decodeMap(json['p']),
      byProtocol: _decodeMap(json['t']),
    );
  }
}

/// Persistent hourly traffic history store with retention pruning and honest
/// `未知*` attribution for unattributed bytes.
class TrafficHistoryStore {
  TrafficHistoryStore({
    this.storageFilePath,
    this.retentionDays = 30,
  });

  final String? storageFilePath;
  int retentionDays;
  final Map<String, _HourBucket> _buckets = {};
  bool _loaded = false;
  bool _dirty = false;
  String _lastPruneHourKey = '';
  int _tmpSeq = 0;
  Future<void> _saveQueue = Future<void>.value();

  bool get isLoaded => _loaded;
  int get bucketCount => _buckets.length;

  static String formatHourKey(DateTime dt) {
    final l = dt.toLocal();
    return '${l.year.toString().padLeft(4, "0")}-'
        '${l.month.toString().padLeft(2, "0")}-'
        '${l.day.toString().padLeft(2, "0")}T'
        '${l.hour.toString().padLeft(2, "0")}';
  }

  static DateTime? parseHourKey(String key) {
    if (key.length < 13) return null;
    final y = int.tryParse(key.substring(0, 4));
    final m = int.tryParse(key.substring(5, 7));
    final d = int.tryParse(key.substring(8, 10));
    final h = int.tryParse(key.substring(11, 13));
    if (y == null || m == null || d == null || h == null) return null;
    return DateTime(y, m, d, h);
  }

  Future<void> load() async {
    _loaded = true;
    final path = storageFilePath;
    if (path == null || path.isEmpty) return;
    final candidates = [File(path), File('$path.previous')];
    for (final file in candidates) {
      if (!await file.exists()) continue;
      try {
        final loaded = await _loadBucketsOffThread(file.path);
        if (loaded == null) continue;
        if (loaded.retentionDays != null && loaded.retentionDays! >= 1) {
          retentionDays = loaded.retentionDays!.clamp(1, 365);
        }
        _buckets
          ..clear()
          ..addAll(loaded.buckets);
        pruneExpired();
        return;
      } catch (_) {
        // Try `.previous` backup if primary history file is corrupted.
      }
    }
  }

  static Future<({int? retentionDays, Map<String, _HourBucket> buckets})?>
      _loadBucketsOffThread(String path) {
    return Isolate.run(() async {
      final text = await File(path).readAsString();
      final raw = jsonDecode(text);
      if (raw is! Map<String, dynamic>) return null;
      final savedRetention = (raw['retentionDays'] as num?)?.toInt();
      final buckets = <String, _HourBucket>{};
      final rawBuckets = raw['buckets'];
      if (rawBuckets is Map) {
        for (final entry in rawBuckets.entries) {
          if (entry.value is Map) {
            final key = entry.key.toString();
            buckets[key] = _HourBucket.fromJson(
              key,
              Map<String, dynamic>.from(entry.value as Map),
            );
          }
        }
      }
      return (retentionDays: savedRetention, buckets: buckets);
    });
  }

  /// Adds attributed bytes to the hour bucket for [at].
  void record({
    required DateTime at,
    required int deltaUp,
    required int deltaDown,
    String app = '',
    String domain = '',
    String node = '',
    String policy = '',
    String protocol = '',
  }) {
    if (deltaUp <= 0 && deltaDown <= 0) return;
    final key = formatHourKey(at);
    if (key != _lastPruneHourKey) {
      _lastPruneHourKey = key;
      pruneExpired(now: at);
    }
    final b = _buckets.putIfAbsent(key, () => _HourBucket(hourKey: key));
    b.upBytes += deltaUp;
    b.downBytes += deltaDown;
    b.addDimension(b.byApp, app, deltaUp, deltaDown, '未知应用');
    b.addDimension(b.byDomain, domain, deltaUp, deltaDown, '未知域名');
    b.addDimension(b.byNode, node, deltaUp, deltaDown, '未知节点');
    b.addDimension(b.byPolicy, policy, deltaUp, deltaDown, '未知策略');
    b.addDimension(b.byProtocol, protocol, deltaUp, deltaDown, '未知协议');
    _dirty = true;
  }

  /// Changes the retention policy in days and immediately prunes old buckets.
  Future<void> setRetentionDays(int days) async {
    retentionDays = days.clamp(1, 365);
    pruneExpired();
    _dirty = true;
    await save(force: true);
  }

  /// Drops buckets older than [retentionDays] relative to [now].
  int pruneExpired({DateTime? now}) {
    final cutoff = (now ?? DateTime.now()).subtract(Duration(days: retentionDays));
    final toRemove = <String>[];
    for (final key in _buckets.keys) {
      final dt = parseHourKey(key);
      if (dt == null || dt.isBefore(DateTime(cutoff.year, cutoff.month, cutoff.day))) {
        toRemove.add(key);
      }
    }
    for (final k in toRemove) {
      _buckets.remove(k);
    }
    if (toRemove.isNotEmpty) _dirty = true;
    return toRemove.length;
  }

  /// Deletes all historical traffic records before [cutoff].
  Future<int> clearBefore(DateTime cutoff) async {
    final toRemove = <String>[];
    for (final key in _buckets.keys) {
      final dt = parseHourKey(key);
      if (dt != null && dt.isBefore(cutoff)) toRemove.add(key);
    }
    for (final k in toRemove) {
      _buckets.remove(k);
    }
    if (toRemove.isNotEmpty) {
      _dirty = true;
      await save(force: true);
    }
    return toRemove.length;
  }

  /// Clears every historical traffic bucket from memory and disk.
  Future<void> clearAll() async {
    _buckets.clear();
    _dirty = true;
    await save(force: true);
  }

  /// Atomically persists traffic history to disk when dirty.
  /// Offloads bucket serialization, JSON encoding, and file I/O to a
  /// background isolate so 30-day histories never stall the UI thread.
  Future<void> save({bool force = false}) {
    final path = storageFilePath;
    if (path == null || path.isEmpty) return Future<void>.value();
    pruneExpired();
    if (!_dirty && !force) return Future<void>.value();
    _dirty = false;
    final retention = retentionDays;
    final savedAt = DateTime.now().toIso8601String();
    // Shallow copy of sendable `_HourBucket` references (no deep `toJson()` on UI thread!).
    final bucketSnapshot = Map<String, _HourBucket>.from(_buckets);
    final tmpPath =
        '$path.${pid}_${DateTime.now().microsecondsSinceEpoch}_${++_tmpSeq}.tmp';
    _saveQueue = _saveQueue.then((_) async {
      try {
        await _saveBucketsOffThread(
          path: path,
          tmpPath: tmpPath,
          retention: retention,
          savedAt: savedAt,
          buckets: bucketSnapshot,
        );
      } catch (_) {
        // Restore dirty flag so failed writes retry on the next tick/shutdown.
        _dirty = true;
      }
    });
    return _saveQueue;
  }

  static Future<void> _saveBucketsOffThread({
    required String path,
    required String tmpPath,
    required int retention,
    required String savedAt,
    required Map<String, _HourBucket> buckets,
  }) {
    return Isolate.run(() async {
      final snapshot = jsonEncode({
        'version': 1,
        'retentionDays': retention,
        'savedAt': savedAt,
        'buckets': {
          for (final e in buckets.entries) e.key: e.value.toJson(),
        },
      });
      final file = File(path);
      await file.parent.create(recursive: true);
      final tmp = File(tmpPath);
      try {
        await tmp.writeAsString(snapshot, flush: true);
        if (await file.exists()) {
          final prev = File('$path.previous');
          final prevTmp = File('$tmpPath.prev');
          try {
            await prevTmp.writeAsBytes(await file.readAsBytes(), flush: true);
            await prevTmp.rename(prev.path);
          } catch (_) {
            try {
              if (await prevTmp.exists()) await prevTmp.delete();
            } catch (_) {}
          }
        }
        await tmp.rename(path);
      } catch (_) {
        if (await tmp.exists()) await tmp.delete();
        rethrow;
      }
    });
  }

  /// Queries aggregated stats for [kind] (or [customStart]/[customEnd] when custom).
  /// When [onlyDimension] is provided, only that dimension's ranking is
  /// accumulated and sorted (avoiding wasted work on hidden tabs).
  TrafficStatsSummary query({
    required TrafficRangeKind kind,
    DateTime? customStart,
    DateTime? customEnd,
    DateTime? now,
    TrafficDimension? onlyDimension,
  }) {
    final ref = (now ?? DateTime.now()).toLocal();
    final DateTime start;
    final DateTime end;
    switch (kind) {
      case TrafficRangeKind.today:
        start = DateTime(ref.year, ref.month, ref.day, 0);
        end = DateTime(ref.year, ref.month, ref.day, 23, 59, 59);
      case TrafficRangeKind.thisWeek:
        final weekDayOffset = ref.weekday - 1;
        final monday = ref.subtract(Duration(days: weekDayOffset));
        start = DateTime(monday.year, monday.month, monday.day, 0);
        end = DateTime(ref.year, ref.month, ref.day, 23, 59, 59);
      case TrafficRangeKind.thisMonth:
        start = DateTime(ref.year, ref.month, 1, 0);
        end = DateTime(ref.year, ref.month, ref.day, 23, 59, 59);
      case TrafficRangeKind.custom:
        final s = (customStart ?? ref.subtract(const Duration(days: 6))).toLocal();
        final e = (customEnd ?? ref).toLocal();
        start = DateTime(s.year, s.month, s.day, 0);
        end = DateTime(e.year, e.month, e.day, 23, 59, 59);
    }

    var totalUp = 0;
    var totalDown = 0;
    final targetDims = onlyDimension == null
        ? TrafficDimension.values
        : [onlyDimension];
    final byDim = <TrafficDimension, Map<String, TrafficBytes>>{
      for (final d in targetDims) d: {},
    };
    final useHourly = kind == TrafficRangeKind.today ||
        end.difference(start).inDays <= 2;
    final trendMap = <String, TrafficBytes>{};

    void merge(Map<String, TrafficBytes> target, Map<String, TrafficBytes> src) {
      for (final e in src.entries) {
        final prev = target[e.key] ?? const TrafficBytes();
        target[e.key] = prev.add(e.value.up, e.value.down);
      }
    }

    for (final b in _buckets.values) {
      final dt = parseHourKey(b.hourKey);
      if (dt == null || dt.isBefore(start) || dt.isAfter(end)) continue;
      totalUp += b.upBytes;
      totalDown += b.downBytes;
      for (final d in targetDims) {
        final src = switch (d) {
          TrafficDimension.app => b.byApp,
          TrafficDimension.domain => b.byDomain,
          TrafficDimension.node => b.byNode,
          TrafficDimension.policy => b.byPolicy,
          TrafficDimension.protocol => b.byProtocol,
        };
        merge(byDim[d]!, src);
      }
      final tk = useHourly ? b.hourKey : b.hourKey.substring(0, 10);
      final prev = trendMap[tk] ?? const TrafficBytes();
      trendMap[tk] = prev.add(b.upBytes, b.downBytes);
    }

    final trend = <TrafficTrendPoint>[];
    if (useHourly) {
      var cursor = DateTime(start.year, start.month, start.day, start.hour);
      final stop = DateTime(end.year, end.month, end.day, end.hour);
      while (!cursor.isAfter(stop)) {
        final key = formatHourKey(cursor);
        final tb = trendMap[key] ?? const TrafficBytes();
        trend.add(
          TrafficTrendPoint(
            label: '${cursor.hour.toString().padLeft(2, "0")}:00',
            at: cursor,
            upBytes: tb.up,
            downBytes: tb.down,
          ),
        );
        cursor = cursor.add(const Duration(hours: 1));
      }
    } else {
      var cursor = DateTime(start.year, start.month, start.day);
      final stop = DateTime(end.year, end.month, end.day);
      while (!cursor.isAfter(stop)) {
        final key =
            '${cursor.year.toString().padLeft(4, "0")}-${cursor.month.toString().padLeft(2, "0")}-${cursor.day.toString().padLeft(2, "0")}';
        final tb = trendMap[key] ?? const TrafficBytes();
        trend.add(
          TrafficTrendPoint(
            label: '${cursor.month}/${cursor.day}',
            at: cursor,
            upBytes: tb.up,
            downBytes: tb.down,
          ),
        );
        cursor = cursor.add(const Duration(days: 1));
      }
    }

    final grandTotal = totalUp + totalDown;
    final rankings = <TrafficDimension, List<TrafficRankItem>>{};
    for (final d in targetDims) {
      final list = [
        for (final e in byDim[d]!.entries)
          TrafficRankItem(
            key: e.key,
            upBytes: e.value.up,
            downBytes: e.value.down,
            share: grandTotal > 0 ? e.value.total / grandTotal : 0.0,
          ),
      ]..sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
      rankings[d] = list;
    }

    return TrafficStatsSummary(
      totalUpBytes: totalUp,
      totalDownBytes: totalDown,
      trend: trend,
      rankings: rankings,
      start: start,
      end: end,
    );
  }
}

/// Live or closed tracked connection with computed real-time byte rates.
@immutable
class TrackedConnection {
  const TrackedConnection({
    required this.item,
    required this.isActive,
    required this.upSpeedBps,
    required this.downSpeedBps,
    required this.firstSeen,
    required this.lastSeen,
    this.closedAt,
  });

  final CoreConnectionItem item;
  final bool isActive;
  final double upSpeedBps;
  final double downSpeedBps;
  final DateTime firstSeen;
  final DateTime lastSeen;
  final DateTime? closedAt;

  String get id => item.id;
  int get totalBytes => item.upload + item.download;

  Duration get duration {
    final start = item.startTime ?? firstSeen;
    final end = closedAt ?? lastSeen;
    final diff = end.difference(start);
    return diff.isNegative ? Duration.zero : diff;
  }
}

/// Isolated telemetry controller (decoupled from FlagGlobe & home shell).
///
/// Updates ONLY telemetry listeners (`RealTimeSpeedChart`, speed readouts,
/// `RealConnectionsScreen`, and `TrafficStatsView`) on 1-second ticks so the
/// flag globe and non-telemetry chrome NEVER rebuild when rates refresh.
class TrafficTelemetryController extends ChangeNotifier {
  TrafficTelemetryController({
    TrafficHistoryStore? historyStore,
    this.historyLength = 60,
    this.maxClosedConnections = 500,
    this.autoSaveEveryTicks = 15,
  }) : history = historyStore ?? TrafficHistoryStore();

  final TrafficHistoryStore history;
  final int historyLength;
  final int maxClosedConnections;
  final int autoSaveEveryTicks;

  late final List<double> _downHistoryKb =
      List<double>.filled(historyLength, 0.0, growable: true);
  late final List<double> _upHistoryKb =
      List<double>.filled(historyLength, 0.0, growable: true);
  int _chartVersion = 0;

  CoreTraffic _currentTraffic = CoreTraffic.zero;
  CoreTraffic _lastCoreTotal = CoreTraffic.zero;
  CoreMemoryStats _memory = CoreMemoryStats.zero;

  int _sessionUpBytes = 0;
  int _sessionDownBytes = 0;
  int _counterResetCount = 0;
  int _ticksSinceSave = 0;
  int _telemetryVersion = 0;
  DateTime? _lastPollAt;
  bool _hasCoreBaseline = false;
  bool _disposed = false;

  final Map<String, TrackedConnection> _activeMap = {};
  final Map<String, _ConnPrev> _prevBytesById = {};
  final ListQueue<TrackedConnection> _closedQueue = ListQueue<TrackedConnection>();
  List<CoreConnectionItem> _rawConnections = const [];
  List<TrackedConnection> _activeConnections = const [];
  List<TrackedConnection> _closedConnections = const [];

  CoreTraffic get currentTraffic => _currentTraffic;
  CoreTraffic get totalTraffic =>
      CoreTraffic(up: _sessionUpBytes, down: _sessionDownBytes);
  CoreTraffic get rawCoreTotal => _lastCoreTotal;
  CoreMemoryStats get memory => _memory;
  int get sessionUpBytes => _sessionUpBytes;
  int get sessionDownBytes => _sessionDownBytes;
  double get sessionUpMb => _sessionUpBytes / (1024.0 * 1024.0);
  double get sessionDownMb => _sessionDownBytes / (1024.0 * 1024.0);
  double get currentDownKb => _currentTraffic.down / 1024.0;
  double get currentUpKb => _currentTraffic.up / 1024.0;
  List<double> get downHistoryKb => _downHistoryKb;
  List<double> get upHistoryKb => _upHistoryKb;
  int get chartVersion => _chartVersion;
  int get telemetryVersion => _telemetryVersion;
  int get counterResetCount => _counterResetCount;

  List<CoreConnectionItem> get rawConnections => _rawConnections;
  List<TrackedConnection> get activeConnections => _activeConnections;
  List<TrackedConnection> get closedConnections => _closedConnections;
  int get activeConnectionCount => _activeConnections.length;
  int get closedConnectionCount => _closedConnections.length;

  Future<void> initialize() => history.load();

  /// Updates limits for bounded history storage.
  void clearClosedConnections() {
    _closedQueue.clear();
    _closedConnections = const [];
    _telemetryVersion++;
    _notify();
  }

  /// Handles core stop / disconnect: zeroes live speed, archives active
  /// connections as closed, and PRESERVES accumulated local session bytes.
  void onCoreDisconnected({DateTime? now}) {
    final ts = now ?? DateTime.now();
    _currentTraffic = CoreTraffic.zero;
    _pushRate(0, 0);
    for (final tc in _activeMap.values) {
      _pushClosed(
        TrackedConnection(
          item: tc.item,
          isActive: false,
          upSpeedBps: 0,
          downSpeedBps: 0,
          firstSeen: tc.firstSeen,
          lastSeen: ts,
          closedAt: ts,
        ),
      );
    }
    _activeMap.clear();
    _prevBytesById.clear();
    _rawConnections = const [];
    _activeConnections = const [];
    _closedConnections = List.unmodifiable(_closedQueue);
    _lastCoreTotal = CoreTraffic.zero;
    _hasCoreBaseline = false;
    _lastPollAt = null;
    _memory = CoreMemoryStats.zero;
    unawaited(history.save());
    _telemetryVersion++;
    _notify();
  }

  /// Resets the baseline on intentional core restart without losing local usage.
  void onCoreRestarted() {
    onCoreDisconnected();
    _counterResetCount++;
  }

  /// Resets the polling sample clock (e.g. after system sleep/wake) so the
  /// next tick computes instantaneous rates from a clean interval without
  /// discarding accumulated session or history byte totals.
  void resetSampleClock() {
    _lastPollAt = null;
    _currentTraffic = CoreTraffic.zero;
    _telemetryVersion++;
    _notify();
  }

  /// Ingests one real polling snapshot from Mihomo core.
  ///
  /// - Correctly detects counter resets / core restarts (`next < prev`) and
  ///   rebases WITHOUT losing accumulated bytes or recording negative deltas.
  /// - Detects negative clock jumps or sleep gaps (>30s), zeroing instantaneous
  ///   rates on the wake tick without losing byte totals.
  /// - Computes exact per-connection upload/download rates and deltas.
  /// - Attributes unattributed remainder (`coreTotalDelta - sum(connDeltas)`)
  ///   explicitly to `未知*` so totals always reconcile honestly.
  void ingestSnapshot({
    required CoreTraffic current,
    required CoreTraffic total,
    required CoreMemoryStats memory,
    required List<CoreConnectionItem> connections,
    String currentNodeName = '',
    String currentGroupName = '',
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    final rawDiffMs =
        _lastPollAt == null ? 1000 : ts.difference(_lastPollAt!).inMilliseconds;
    final clockJumpOrSleep = _lastPollAt != null &&
        (rawDiffMs < 0 || rawDiffMs > 30000);
    final elapsedSec = clockJumpOrSleep
        ? 1.0
        : (rawDiffMs / 1000.0).clamp(0.1, 30.0);
    _lastPollAt = ts;

    // 1. Handle total counter delta & reset/restart detection.
    int coreDeltaUp = 0;
    int coreDeltaDown = 0;
    if (!_hasCoreBaseline) {
      // First reading from a running core: treat existing core counters as
      // real local usage accumulated since this core process booted.
      coreDeltaUp = total.up > 0 ? total.up : 0;
      coreDeltaDown = total.down > 0 ? total.down : 0;
      _hasCoreBaseline = true;
    } else if (total.up < _lastCoreTotal.up || total.down < _lastCoreTotal.down) {
      // Counter reset or silent core restart! Keep accumulated totals intact.
      _counterResetCount++;
      coreDeltaUp = total.up > 0 ? total.up : 0;
      coreDeltaDown = total.down > 0 ? total.down : 0;
    } else {
      coreDeltaUp = total.up - _lastCoreTotal.up;
      coreDeltaDown = total.down - _lastCoreTotal.down;
    }
    _lastCoreTotal = total;
    _sessionUpBytes += coreDeltaUp;
    _sessionDownBytes += coreDeltaDown;

    // 2. Update live rates & 60s history chart ring.
    _currentTraffic = clockJumpOrSleep ? CoreTraffic.zero : current;
    _memory = memory;
    _pushRate(
      clockJumpOrSleep ? 0.0 : current.down / 1024.0,
      clockJumpOrSleep ? 0.0 : current.up / 1024.0,
    );

    // 3. Reconcile active vs closed connections & per-connection deltas.
    final seenIds = <String>{};
    var attributedUp = 0;
    var attributedDown = 0;
    final nextActive = <String, TrackedConnection>{};

    for (final conn in connections) {
      final id = conn.id.isNotEmpty
          ? conn.id
          : '${conn.host}|${conn.network}|${conn.start}';
      seenIds.add(id);
      final prev = _prevBytesById[id];
      final existing = _activeMap[id];
      int dUp = 0;
      int dDown = 0;
      if (prev != null) {
        dUp = conn.upload >= prev.up ? conn.upload - prev.up : conn.upload;
        dDown = conn.download >= prev.down ? conn.download - prev.down : conn.download;
      } else {
        dUp = conn.upload > 0 ? conn.upload : 0;
        dDown = conn.download > 0 ? conn.download : 0;
      }
      _prevBytesById[id] = _ConnPrev(conn.upload, conn.download);
      attributedUp += dUp;
      attributedDown += dDown;

      if (dUp > 0 || dDown > 0) {
        history.record(
          at: ts,
          deltaUp: dUp,
          deltaDown: dDown,
          app: conn.appName,
          domain: conn.domain,
          node: conn.outboundNode,
          policy: conn.policyGroup,
          protocol: conn.protocolLabel,
        );
      }

      nextActive[id] = TrackedConnection(
        item: conn,
        isActive: true,
        upSpeedBps: clockJumpOrSleep ? 0.0 : dUp / elapsedSec,
        downSpeedBps: clockJumpOrSleep ? 0.0 : dDown / elapsedSec,
        firstSeen: existing?.firstSeen ?? conn.startTime ?? ts,
        lastSeen: ts,
      );
    }

    // Move vanished active connections to the bounded closed buffer.
    for (final entry in _activeMap.entries) {
      if (!seenIds.contains(entry.key)) {
        final tc = entry.value;
        _pushClosed(
          TrackedConnection(
            item: tc.item,
            isActive: false,
            upSpeedBps: 0,
            downSpeedBps: 0,
            firstSeen: tc.firstSeen,
            lastSeen: tc.lastSeen,
            closedAt: ts,
          ),
        );
        _prevBytesById.remove(entry.key);
      }
    }

    // Attribute any unattributed short-lived delta honestly.
    final unattrUp = coreDeltaUp > attributedUp ? coreDeltaUp - attributedUp : 0;
    final unattrDown =
        coreDeltaDown > attributedDown ? coreDeltaDown - attributedDown : 0;
    if (unattrUp > 0 || unattrDown > 0) {
      history.record(
        at: ts,
        deltaUp: unattrUp,
        deltaDown: unattrDown,
        app: '未知应用',
        domain: '未知域名',
        node: currentNodeName.trim().isNotEmpty ? currentNodeName.trim() : '未知节点',
        policy: currentGroupName.trim().isNotEmpty ? currentGroupName.trim() : '未知策略',
        protocol: '未知协议',
      );
    }

    _activeMap
      ..clear()
      ..addAll(nextActive);
    _rawConnections = List.unmodifiable(connections);
    _activeConnections = List.unmodifiable(_activeMap.values);
    _closedConnections = List.unmodifiable(_closedQueue);

    _ticksSinceSave++;
    if (_ticksSinceSave >= autoSaveEveryTicks) {
      _ticksSinceSave = 0;
      unawaited(history.save());
    }

    _telemetryVersion++;
    _notify();
  }

  /// Explicitly records a node switch marker (resets rate spike cleanly without
  /// losing accumulated session or historical usage).
  void onNodeSwitched() {
    _telemetryVersion++;
    _notify();
  }

  void _pushRate(double downKb, double upKb) {
    _downHistoryKb.removeAt(0);
    _downHistoryKb.add(downKb);
    _upHistoryKb.removeAt(0);
    _upHistoryKb.add(upKb);
    _chartVersion++;
  }

  void _pushClosed(TrackedConnection tc) {
    _closedQueue.addFirst(tc);
    while (_closedQueue.length > maxClosedConnections) {
      _closedQueue.removeLast();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(history.save());
    super.dispose();
  }
}

class _ConnPrev {
  const _ConnPrev(this.up, this.down);
  final int up;
  final int down;
}

/// Formats raw byte counts cleanly (`0 B`, `12.4 KB`, `3.2 MB`, `1.45 GB`).
String formatBytes(int bytes) {
  if (bytes < 0) bytes = 0;
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Formats live speed in bytes per second (`0 B/s`, `42.5 KB/s`, `1.8 MB/s`).
String formatRateBps(double bps) {
  if (bps <= 0) return '0 B/s';
  if (bps < 1024) return '${bps.toStringAsFixed(0)} B/s';
  if (bps < 1024 * 1024) return '${(bps / 1024).toStringAsFixed(1)} KB/s';
  return '${(bps / (1024 * 1024)).toStringAsFixed(2)} MB/s';
}
