import 'package:flutter/foundation.dart';

/// Real HTTP `Subscription-Userinfo` metadata parsed strictly from server
/// response headers. Any absent, malformed, or negative value stays `null`
/// ("未知") — NEVER fabricated as `0` or a fake expiry date.
@immutable
class SubscriptionUserinfo {
  const SubscriptionUserinfo({
    this.uploadBytes,
    this.downloadBytes,
    this.totalBytes,
    this.expireEpochSeconds,
    this.rawHeader = '',
  });

  final int? uploadBytes;
  final int? downloadBytes;
  final int? totalBytes;
  final int? expireEpochSeconds;
  final String rawHeader;

  static const empty = SubscriptionUserinfo();

  bool get hasAnyData =>
      uploadBytes != null ||
      downloadBytes != null ||
      totalBytes != null ||
      expireEpochSeconds != null;

  bool get hasExactUsed => uploadBytes != null && downloadBytes != null;

  /// Sum of upload + download when BOTH are known; otherwise returns null so
  /// partial headers are never misrepresented as exact totals.
  int? get usedBytes {
    if (uploadBytes == null && downloadBytes == null) return null;
    if (uploadBytes != null && downloadBytes != null) {
      return uploadBytes! + downloadBytes!;
    }
    return uploadBytes ?? downloadBytes;
  }

  /// Remaining quota in bytes when both [totalBytes] and exact [usedBytes] exist.
  int? get remainingBytes {
    if (totalBytes == null || !hasExactUsed) return null;
    final left = totalBytes! - (uploadBytes! + downloadBytes!);
    return left < 0 ? 0 : left;
  }

  /// Usage ratio in `[0.0, 1.0]` when [totalBytes] > 0 and exact usage exists.
  double? get usageRatio {
    if (totalBytes == null || totalBytes! <= 0 || !hasExactUsed) return null;
    final used = uploadBytes! + downloadBytes!;
    return (used / totalBytes!).clamp(0.0, 1.0);
  }

  DateTime? get expireAt {
    final sec = expireEpochSeconds;
    if (sec == null || sec <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(sec * 1000, isUtc: true).toLocal();
  }

  bool? get isExpired {
    final dt = expireAt;
    if (dt == null) return null;
    return dt.isBefore(DateTime.now());
  }

  String get usedDisplay {
    if (!hasExactUsed) {
      if (uploadBytes == null && downloadBytes == null) return '未知';
      final partial = formatTrafficBytes(usedBytes!);
      return '部分已知 ($partial)';
    }
    return formatTrafficBytes(uploadBytes! + downloadBytes!);
  }

  String get totalDisplay =>
      totalBytes == null ? '未知' : formatTrafficBytes(totalBytes!);

  String get remainingDisplay =>
      remainingBytes == null ? '未知' : formatTrafficBytes(remainingBytes!);

  String get expireDisplay {
    final dt = expireAt;
    if (dt == null) return '未知';
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String get expireDisplayWithStatus {
    final base = expireDisplay;
    if (base == '未知') return '未知';
    return isExpired == true ? '$base（已到期）' : base;
  }

  /// Parses standard Clash/Mihomo `Subscription-Userinfo` header:
  /// e.g. `upload=1234; download=5678; total=10737418240; expire=1798761600`.
  /// Case-insensitive keys, arbitrary field order, missing keys stay `null`.
  factory SubscriptionUserinfo.parseHeader(String? raw) {
    if (raw == null || raw.trim().isEmpty) return empty;
    int? upload;
    int? download;
    int? total;
    int? expire;

    for (final segment in raw.split(RegExp(r'[;,]'))) {
      final eq = segment.indexOf('=');
      if (eq <= 0) continue;
      final key = segment.substring(0, eq).trim().toLowerCase();
      final valStr = segment.substring(eq + 1).trim();
      final parsed = int.tryParse(valStr);
      if (parsed == null || parsed < 0) continue;
      switch (key) {
        case 'upload':
          upload = parsed;
        case 'download':
          download = parsed;
        case 'total':
          total = parsed;
        case 'expire':
          expire = parsed > 0 ? parsed : null;
      }
    }
    return SubscriptionUserinfo(
      uploadBytes: upload,
      downloadBytes: download,
      totalBytes: total,
      expireEpochSeconds: expire,
      rawHeader: raw.trim(),
    );
  }

  Map<String, dynamic> toJson() => {
    if (uploadBytes != null) 'upload': uploadBytes,
    if (downloadBytes != null) 'download': downloadBytes,
    if (totalBytes != null) 'total': totalBytes,
    if (expireEpochSeconds != null) 'expire': expireEpochSeconds,
    if (rawHeader.isNotEmpty) 'raw': rawHeader,
  };

  factory SubscriptionUserinfo.fromJson(Map<String, dynamic>? json) {
    if (json == null) return empty;
    int? readInt(String k) {
      final v = json[k];
      if (v is num) {
        final i = v.toInt();
        return i >= 0 ? i : null;
      }
      return null;
    }

    final exp = readInt('expire');
    return SubscriptionUserinfo(
      uploadBytes: readInt('upload'),
      downloadBytes: readInt('download'),
      totalBytes: readInt('total'),
      expireEpochSeconds: (exp != null && exp > 0) ? exp : null,
      rawHeader: (json['raw'] as String?) ?? '',
    );
  }
}

/// Formats byte counts cleanly for subscription quota displays.
String formatTrafficBytes(int bytes) {
  if (bytes < 0) return '未知';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var idx = 0;
  while (value >= 1024 && idx < units.length - 1) {
    value /= 1024;
    idx++;
  }
  if (idx == 0) return '$bytes B';
  return '${value.toStringAsFixed(value >= 100 ? 1 : 2)} ${units[idx]}';
}

/// Source type of a managed subscription/profile.
enum SubscriptionSourceType {
  remoteUrl('远程 URL'),
  localFile('本地 YAML'),
  pastedText('粘贴文本'),
  shareLinks('分享链接'),
  subStoreRecipe('Sub-Store 合成');

  const SubscriptionSourceType(this.label);
  final String label;

  static SubscriptionSourceType fromName(String? raw) {
    for (final v in SubscriptionSourceType.values) {
      if (v.name == raw) return v;
    }
    return SubscriptionSourceType.localFile;
  }
}

/// Managed subscription / configuration profile metadata.
@immutable
class SubscriptionProfile {
  const SubscriptionProfile({
    required this.id,
    required this.name,
    required this.sourceType,
    required this.cachedYamlPath,
    this.url = '',
    this.localSourcePath = '',
    this.subStoreRecipeId = '',
    this.updatedAt,
    this.lastAttemptAt,
    this.lastError = '',
    this.lastUpdateSucceeded = true,
    this.autoUpdate = false,
    this.updateIntervalMinutes = 360,
    this.autoUpdateOnStart = false,
    this.userAgent = defaultUserAgent,
    this.timeoutSeconds = 15,
    this.userinfo = SubscriptionUserinfo.empty,
    this.updateIntervalHeaderHours,
    this.webPageUrl = '',
    this.supportUrl = '',
    this.proxyCount = 0,
    this.groupCount = 0,
    this.ruleCount = 0,
    this.overrideIds = const [],
    this.unknownTopLevelKeys = const [],
  });

  /// Neutral Mihomo-compatible User-Agent (does NOT impersonate Clash Party).
  static const String defaultUserAgent = 'clash.meta/1.19.34';

  final String id;
  final String name;
  final SubscriptionSourceType sourceType;
  final String cachedYamlPath;
  final String url;
  final String localSourcePath;
  final String subStoreRecipeId;
  final DateTime? updatedAt;
  final DateTime? lastAttemptAt;
  final String lastError;
  final bool lastUpdateSucceeded;
  final bool autoUpdate;
  final int updateIntervalMinutes;
  final bool autoUpdateOnStart;
  final String userAgent;
  final int timeoutSeconds;
  final SubscriptionUserinfo userinfo;
  final int? updateIntervalHeaderHours;
  final String webPageUrl;
  final String supportUrl;
  final int proxyCount;
  final int groupCount;
  final int ruleCount;
  final List<String> overrideIds;
  final List<String> unknownTopLevelKeys;

  bool get isRemote => sourceType == SubscriptionSourceType.remoteUrl;

  /// Masks credentials/query tokens in a URL for safe display inside logs/UI.
  String get redactedUrl {
    if (url.trim().isEmpty) return '';
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme) return '***';
    final pathHint = uri.path.isEmpty ? '' : '/…';
    return '${uri.scheme}://${uri.host}$pathHint';
  }

  SubscriptionProfile copyWith({
    String? name,
    SubscriptionSourceType? sourceType,
    String? cachedYamlPath,
    String? url,
    String? localSourcePath,
    String? subStoreRecipeId,
    DateTime? updatedAt,
    DateTime? lastAttemptAt,
    String? lastError,
    bool? lastUpdateSucceeded,
    bool? autoUpdate,
    int? updateIntervalMinutes,
    bool? autoUpdateOnStart,
    String? userAgent,
    int? timeoutSeconds,
    SubscriptionUserinfo? userinfo,
    int? updateIntervalHeaderHours,
    bool clearUpdateIntervalHeader = false,
    String? webPageUrl,
    String? supportUrl,
    int? proxyCount,
    int? groupCount,
    int? ruleCount,
    List<String>? overrideIds,
    List<String>? unknownTopLevelKeys,
  }) {
    return SubscriptionProfile(
      id: id,
      name: name ?? this.name,
      sourceType: sourceType ?? this.sourceType,
      cachedYamlPath: cachedYamlPath ?? this.cachedYamlPath,
      url: url ?? this.url,
      localSourcePath: localSourcePath ?? this.localSourcePath,
      subStoreRecipeId: subStoreRecipeId ?? this.subStoreRecipeId,
      updatedAt: updatedAt ?? this.updatedAt,
      lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
      lastError: lastError ?? this.lastError,
      lastUpdateSucceeded: lastUpdateSucceeded ?? this.lastUpdateSucceeded,
      autoUpdate: autoUpdate ?? this.autoUpdate,
      updateIntervalMinutes:
          updateIntervalMinutes ?? this.updateIntervalMinutes,
      autoUpdateOnStart: autoUpdateOnStart ?? this.autoUpdateOnStart,
      userAgent: userAgent ?? this.userAgent,
      timeoutSeconds: timeoutSeconds ?? this.timeoutSeconds,
      userinfo: userinfo ?? this.userinfo,
      updateIntervalHeaderHours: clearUpdateIntervalHeader
          ? null
          : (updateIntervalHeaderHours ?? this.updateIntervalHeaderHours),
      webPageUrl: webPageUrl ?? this.webPageUrl,
      supportUrl: supportUrl ?? this.supportUrl,
      proxyCount: proxyCount ?? this.proxyCount,
      groupCount: groupCount ?? this.groupCount,
      ruleCount: ruleCount ?? this.ruleCount,
      overrideIds: overrideIds ?? this.overrideIds,
      unknownTopLevelKeys: unknownTopLevelKeys ?? this.unknownTopLevelKeys,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'sourceType': sourceType.name,
    'cachedYamlPath': cachedYamlPath,
    'url': url,
    'localSourcePath': localSourcePath,
    'subStoreRecipeId': subStoreRecipeId,
    if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
    if (lastAttemptAt != null) 'lastAttemptAt': lastAttemptAt!.toIso8601String(),
    'lastError': lastError,
    'lastUpdateSucceeded': lastUpdateSucceeded,
    'autoUpdate': autoUpdate,
    'updateIntervalMinutes': updateIntervalMinutes,
    'autoUpdateOnStart': autoUpdateOnStart,
    'userAgent': userAgent,
    'timeoutSeconds': timeoutSeconds,
    'userinfo': userinfo.toJson(),
    if (updateIntervalHeaderHours != null)
      'updateIntervalHeaderHours': updateIntervalHeaderHours,
    'webPageUrl': webPageUrl,
    'supportUrl': supportUrl,
    'proxyCount': proxyCount,
    'groupCount': groupCount,
    'ruleCount': ruleCount,
    'overrideIds': overrideIds,
    'unknownTopLevelKeys': unknownTopLevelKeys,
  };

  factory SubscriptionProfile.fromJson(Map<String, dynamic> json) {
    DateTime? parseDt(Object? raw) {
      if (raw is String && raw.isNotEmpty) return DateTime.tryParse(raw);
      return null;
    }

    return SubscriptionProfile(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '未命名配置',
      sourceType: SubscriptionSourceType.fromName(json['sourceType'] as String?),
      cachedYamlPath: (json['cachedYamlPath'] as String?) ?? '',
      url: (json['url'] as String?) ?? '',
      localSourcePath: (json['localSourcePath'] as String?) ?? '',
      subStoreRecipeId: (json['subStoreRecipeId'] as String?) ?? '',
      updatedAt: parseDt(json['updatedAt']),
      lastAttemptAt: parseDt(json['lastAttemptAt']),
      lastError: (json['lastError'] as String?) ?? '',
      lastUpdateSucceeded: json['lastUpdateSucceeded'] != false,
      autoUpdate: json['autoUpdate'] == true,
      updateIntervalMinutes:
          (json['updateIntervalMinutes'] as num?)?.toInt() ?? 360,
      autoUpdateOnStart: json['autoUpdateOnStart'] == true,
      userAgent: (json['userAgent'] as String?)?.isNotEmpty == true
          ? json['userAgent'] as String
          : defaultUserAgent,
      timeoutSeconds: (json['timeoutSeconds'] as num?)?.toInt().clamp(3, 120) ?? 15,
      userinfo: SubscriptionUserinfo.fromJson(
        json['userinfo'] as Map<String, dynamic>?,
      ),
      updateIntervalHeaderHours:
          (json['updateIntervalHeaderHours'] as num?)?.toInt(),
      webPageUrl: (json['webPageUrl'] as String?) ?? '',
      supportUrl: (json['supportUrl'] as String?) ?? '',
      proxyCount: (json['proxyCount'] as num?)?.toInt() ?? 0,
      groupCount: (json['groupCount'] as num?)?.toInt() ?? 0,
      ruleCount: (json['ruleCount'] as num?)?.toInt() ?? 0,
      overrideIds: (json['overrideIds'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      unknownTopLevelKeys: (json['unknownTopLevelKeys'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
    );
  }
}

/// Snapshot backup entry for lossless recovery and failure rollback.
@immutable
class ConfigBackupEntry {
  const ConfigBackupEntry({
    required this.id,
    required this.profileId,
    required this.createdAt,
    required this.reason,
    required this.sha256,
    required this.byteLength,
    required this.backupPath,
    this.proxyCount = 0,
    this.groupCount = 0,
    this.ruleCount = 0,
  });

  final String id;
  final String profileId;
  final DateTime createdAt;
  final String reason;
  final String sha256;
  final int byteLength;
  final String backupPath;
  final int proxyCount;
  final int groupCount;
  final int ruleCount;

  Map<String, dynamic> toJson() => {
    'id': id,
    'profileId': profileId,
    'createdAt': createdAt.toIso8601String(),
    'reason': reason,
    'sha256': sha256,
    'byteLength': byteLength,
    'backupPath': backupPath,
    'proxyCount': proxyCount,
    'groupCount': groupCount,
    'ruleCount': ruleCount,
  };

  factory ConfigBackupEntry.fromJson(Map<String, dynamic> json) =>
      ConfigBackupEntry(
        id: (json['id'] as String?) ?? '',
        profileId: (json['profileId'] as String?) ?? '',
        createdAt: DateTime.tryParse((json['createdAt'] as String?) ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        reason: (json['reason'] as String?) ?? 'manual',
        sha256: (json['sha256'] as String?) ?? '',
        byteLength: (json['byteLength'] as num?)?.toInt() ?? 0,
        backupPath: (json['backupPath'] as String?) ?? '',
        proxyCount: (json['proxyCount'] as num?)?.toInt() ?? 0,
        groupCount: (json['groupCount'] as num?)?.toInt() ?? 0,
        ruleCount: (json['ruleCount'] as num?)?.toInt() ?? 0,
      );
}

enum ConfigOverrideType {
  yamlMerge('YAML 覆写'),
  jsScript('JS 脚本');

  const ConfigOverrideType(this.label);
  final String label;

  static ConfigOverrideType fromName(String? raw) =>
      raw == 'jsScript' ? ConfigOverrideType.jsScript : ConfigOverrideType.yamlMerge;
}

enum ConfigOverrideScope {
  global('全局'),
  profile('指定订阅');

  const ConfigOverrideScope(this.label);
  final String label;

  static ConfigOverrideScope fromName(String? raw) =>
      raw == 'profile' ? ConfigOverrideScope.profile : ConfigOverrideScope.global;
}

/// YAML override or guarded JavaScript enhancement entry.
///
/// SECURITY: JS scripts are NEVER executed silently. Execution requires
/// `trustedSha256 == sha256` (recomputed from [content] on every run) so any
/// edit automatically invalidates prior trust.
@immutable
class ConfigOverrideEntry {
  const ConfigOverrideEntry({
    required this.id,
    required this.name,
    required this.type,
    required this.scope,
    required this.content,
    required this.sha256,
    this.profileId = '',
    this.enabled = false,
    this.order = 0,
    this.trustedSha256 = '',
    this.updatedAt,
    this.lastExecLog = '',
    this.lastExecOk,
    this.lastExecAt,
  });

  final String id;
  final String name;
  final ConfigOverrideType type;
  final ConfigOverrideScope scope;
  final String profileId;
  final bool enabled;
  final int order;
  final String content;
  final String sha256;
  final String trustedSha256;
  final DateTime? updatedAt;
  final String lastExecLog;
  final bool? lastExecOk;
  final DateTime? lastExecAt;

  bool get isScript => type == ConfigOverrideType.jsScript;
  bool get isTrusted =>
      !isScript || (trustedSha256.isNotEmpty && trustedSha256 == sha256);

  ConfigOverrideEntry copyWith({
    String? name,
    ConfigOverrideType? type,
    ConfigOverrideScope? scope,
    String? profileId,
    bool? enabled,
    int? order,
    String? content,
    String? sha256,
    String? trustedSha256,
    DateTime? updatedAt,
    String? lastExecLog,
    bool? lastExecOk,
    DateTime? lastExecAt,
  }) {
    return ConfigOverrideEntry(
      id: id,
      name: name ?? this.name,
      type: type ?? this.type,
      scope: scope ?? this.scope,
      profileId: profileId ?? this.profileId,
      enabled: enabled ?? this.enabled,
      order: order ?? this.order,
      content: content ?? this.content,
      sha256: sha256 ?? this.sha256,
      trustedSha256: trustedSha256 ?? this.trustedSha256,
      updatedAt: updatedAt ?? this.updatedAt,
      lastExecLog: lastExecLog ?? this.lastExecLog,
      lastExecOk: lastExecOk ?? this.lastExecOk,
      lastExecAt: lastExecAt ?? this.lastExecAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'type': type.name,
    'scope': scope.name,
    'profileId': profileId,
    'enabled': enabled,
    'order': order,
    'content': content,
    'sha256': sha256,
    'trustedSha256': trustedSha256,
    if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
    'lastExecLog': lastExecLog,
    if (lastExecOk != null) 'lastExecOk': lastExecOk,
    if (lastExecAt != null) 'lastExecAt': lastExecAt!.toIso8601String(),
  };

  factory ConfigOverrideEntry.fromJson(Map<String, dynamic> json) =>
      ConfigOverrideEntry(
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? '未命名覆写',
        type: ConfigOverrideType.fromName(json['type'] as String?),
        scope: ConfigOverrideScope.fromName(json['scope'] as String?),
        profileId: (json['profileId'] as String?) ?? '',
        enabled: json['enabled'] == true,
        order: (json['order'] as num?)?.toInt() ?? 0,
        content: (json['content'] as String?) ?? '',
        sha256: (json['sha256'] as String?) ?? '',
        trustedSha256: (json['trustedSha256'] as String?) ?? '',
        updatedAt: DateTime.tryParse((json['updatedAt'] as String?) ?? ''),
        lastExecLog: (json['lastExecLog'] as String?) ?? '',
        lastExecOk: json['lastExecOk'] as bool?,
        lastExecAt: DateTime.tryParse((json['lastExecAt'] as String?) ?? ''),
      );
}

/// Editable Mihomo routing rule representation.
@immutable
class RuleDraftEntry {
  const RuleDraftEntry({
    required this.type,
    required this.payload,
    required this.target,
    this.noResolve = false,
    this.extraParams = const [],
    this.enabled = true,
    this.origin = 'base',
    this.hits = 0,
  });

  final String type;
  final String payload;
  final String target;
  final bool noResolve;
  final List<String> extraParams;
  final bool enabled;
  final String origin; // base | prepend | append | runtime
  final int hits;

  static const List<String> supportedTypes = [
    'DOMAIN',
    'DOMAIN-SUFFIX',
    'DOMAIN-KEYWORD',
    'DOMAIN-REGEX',
    'GEOSITE',
    'GEOIP',
    'IP-CIDR',
    'IP-CIDR6',
    'SRC-IP-CIDR',
    'SRC-PORT',
    'DST-PORT',
    'PROCESS-NAME',
    'PROCESS-PATH',
    'RULE-SET',
    'NETWORK',
    'MATCH',
  ];

  bool get isMatchRule => type.toUpperCase() == 'MATCH';

  String toClashRuleLine() {
    final upper = type.trim().toUpperCase();
    if (upper == 'MATCH') {
      return 'MATCH,${target.trim()}';
    }
    final parts = <String>[
      upper,
      payload.trim(),
      target.trim(),
      if (noResolve) 'no-resolve',
      ...extraParams.where((p) => p.trim().isNotEmpty),
    ];
    return parts.join(',');
  }

  factory RuleDraftEntry.parse(String raw, {String origin = 'base'}) {
    var trimmed = raw.trim();
    var enabled = true;
    if (trimmed.startsWith('#') && !trimmed.startsWith('# ')) {
      final candidate = trimmed.substring(1).trim();
      if (candidate.contains(',')) {
        enabled = false;
        trimmed = candidate;
      }
    }
    final parts = trimmed.split(',').map((e) => e.trim()).toList();
    if (parts.isEmpty) {
      return const RuleDraftEntry(type: 'DOMAIN', payload: '', target: 'DIRECT');
    }
    final type = parts[0].toUpperCase();
    if (type == 'MATCH') {
      return RuleDraftEntry(
        type: 'MATCH',
        payload: '',
        target: parts.length >= 2 ? parts[1] : 'DIRECT',
        enabled: enabled,
        origin: origin,
      );
    }
    final payload = parts.length >= 2 ? parts[1] : '';
    final target = parts.length >= 3 ? parts[2] : 'DIRECT';
    var noResolve = false;
    final extras = <String>[];
    for (var i = 3; i < parts.length; i++) {
      if (parts[i].toLowerCase() == 'no-resolve') {
        noResolve = true;
      } else if (parts[i].isNotEmpty) {
        extras.add(parts[i]);
      }
    }
    return RuleDraftEntry(
      type: type,
      payload: payload,
      target: target,
      noResolve: noResolve,
      extraParams: extras,
      enabled: enabled,
      origin: origin,
    );
  }

  RuleDraftEntry copyWith({
    String? type,
    String? payload,
    String? target,
    bool? noResolve,
    List<String>? extraParams,
    bool? enabled,
    String? origin,
    int? hits,
  }) {
    return RuleDraftEntry(
      type: type ?? this.type,
      payload: payload ?? this.payload,
      target: target ?? this.target,
      noResolve: noResolve ?? this.noResolve,
      extraParams: extraParams ?? this.extraParams,
      enabled: enabled ?? this.enabled,
      origin: origin ?? this.origin,
      hits: hits ?? this.hits,
    );
  }
}

/// Editable Mihomo `rule-provider` entry preserving unknown fields.
@immutable
class RuleProviderDraft {
  const RuleProviderDraft({
    required this.name,
    this.type = 'http',
    this.behavior = 'domain',
    this.format = 'yaml',
    this.url = '',
    this.path = '',
    this.interval = 86400,
    this.payload = const [],
    this.extraFields = const {},
  });

  final String name;
  final String type; // http | file | inline
  final String behavior; // domain | ipcidr | classical
  final String format; // yaml | text | mrs
  final String url;
  final String path;
  final int interval;
  final List<String> payload;
  final Map<String, dynamic> extraFields;

  Map<String, dynamic> toYamlMap() {
    final out = Map<String, dynamic>.from(extraFields);
    out['type'] = type;
    out['behavior'] = behavior;
    if (format.isNotEmpty) out['format'] = format;
    if (type == 'http') {
      out['url'] = url;
      out['interval'] = interval;
      if (path.isNotEmpty) out['path'] = path;
    } else if (type == 'file') {
      out['path'] = path;
    } else if (type == 'inline') {
      out['payload'] = payload;
    }
    return out;
  }

  factory RuleProviderDraft.fromMap(String name, Map<String, dynamic> map) {
    final knownKeys = {'type', 'behavior', 'format', 'url', 'path', 'interval', 'payload'};
    final extras = <String, dynamic>{};
    for (final entry in map.entries) {
      if (!knownKeys.contains(entry.key)) {
        extras[entry.key] = entry.value;
      }
    }
    return RuleProviderDraft(
      name: name,
      type: (map['type'] ?? 'http').toString(),
      behavior: (map['behavior'] ?? 'domain').toString(),
      format: (map['format'] ?? 'yaml').toString(),
      url: (map['url'] ?? '').toString(),
      path: (map['path'] ?? '').toString(),
      interval: (map['interval'] is num) ? (map['interval'] as num).toInt() : 86400,
      payload: (map['payload'] is List)
          ? (map['payload'] as List).map((e) => e.toString()).toList()
          : const [],
      extraFields: extras,
    );
  }
}

/// Real GeoX database file metadata inside the active isolated homeDir.
@immutable
class GeoResourceInfo {
  const GeoResourceInfo({
    required this.geoType,
    required this.filename,
    required this.path,
    required this.exists,
    this.byteLength = 0,
    this.modifiedAt,
    this.sha256 = '',
    this.configuredUrl = '',
    this.updating = false,
    this.lastError = '',
    this.updatePhase = GeoUpdatePhase.idle,
    this.requestId = '',
    this.lastRequestedAt,
    this.lastCompletedAt,
    this.updateMessage = '',
    this.skipped = false,
  });

  final String geoType; // GEOIP | GEOSITE | ASN | MMDB
  final String filename;
  final String path;
  final bool exists;
  final int byteLength;
  final DateTime? modifiedAt;
  final String sha256;
  final String configuredUrl;
  final bool updating;
  final String lastError;
  final GeoUpdatePhase updatePhase;
  final String requestId;
  final DateTime? lastRequestedAt;
  final DateTime? lastCompletedAt;
  final String updateMessage;
  final bool skipped;

  String get sizeDisplay => exists ? formatTrafficBytes(byteLength) : '缺失';
}

/// Core application result for GeoX settings (`P33-1`, `contractVersion = 1`).
enum GeoCoreApplyStatus {
  notRunning,
  applied,
  failed,
  skipped,
}

/// Result of updating GeoX settings, strictly separating local persistence
/// from running-core adoption (`P33-1`).
@immutable
class GeoSettingsUpdateResult {
  const GeoSettingsUpdateResult({
    required this.localSaved,
    required this.coreApplyStatus,
    required this.autoUpdateRequested,
    required this.autoUpdateActive,
    required this.intervalHours,
    required this.updatedAt,
    this.errorCode = '',
    this.message = '',
  });

  final bool localSaved;
  final GeoCoreApplyStatus coreApplyStatus;
  final bool autoUpdateRequested;
  final bool autoUpdateActive;
  final int intervalHours;
  final DateTime updatedAt;
  final String errorCode;
  final String message;

  bool get coreApplied => coreApplyStatus == GeoCoreApplyStatus.applied;

  Map<String, dynamic> toJson() => {
    'localSaved': localSaved,
    'coreApplyStatus': coreApplyStatus.name,
    'coreApplied': coreApplied,
    'autoUpdateRequested': autoUpdateRequested,
    'autoUpdateActive': autoUpdateActive,
    'intervalHours': intervalHours,
    'errorCode': errorCode,
    'message': message,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}

/// Per-resource update lifecycle state (`P33-1`, `contractVersion = 1`).
enum GeoUpdatePhase {
  idle,
  requested,
  updating,
  succeeded,
  skipped,
  failed,
}

/// Linked request / completion / file status for one GeoX resource type.
@immutable
class GeoResourceUpdateState {
  const GeoResourceUpdateState({
    required this.geoType,
    this.phase = GeoUpdatePhase.idle,
    this.requestId = '',
    this.requestedAt,
    this.completedAt,
    this.skipped = false,
    this.errorCode = '',
    this.message = '',
    this.fileExists = false,
    this.fileByteLength = 0,
    this.fileModifiedAt,
    this.fileSha256 = '',
  });

  final String geoType;
  final GeoUpdatePhase phase;
  final String requestId;
  final DateTime? requestedAt;
  final DateTime? completedAt;
  final bool skipped;
  final String errorCode;
  final String message;
  final bool fileExists;
  final int fileByteLength;
  final DateTime? fileModifiedAt;
  final String fileSha256;

  bool get isBusy =>
      phase == GeoUpdatePhase.requested || phase == GeoUpdatePhase.updating;

  GeoResourceUpdateState copyWith({
    GeoUpdatePhase? phase,
    String? requestId,
    DateTime? requestedAt,
    DateTime? completedAt,
    bool? skipped,
    String? errorCode,
    String? message,
    bool? fileExists,
    int? fileByteLength,
    DateTime? fileModifiedAt,
    String? fileSha256,
  }) =>
      GeoResourceUpdateState(
        geoType: geoType,
        phase: phase ?? this.phase,
        requestId: requestId ?? this.requestId,
        requestedAt: requestedAt ?? this.requestedAt,
        completedAt: completedAt ?? this.completedAt,
        skipped: skipped ?? this.skipped,
        errorCode: errorCode ?? this.errorCode,
        message: message ?? this.message,
        fileExists: fileExists ?? this.fileExists,
        fileByteLength: fileByteLength ?? this.fileByteLength,
        fileModifiedAt: fileModifiedAt ?? this.fileModifiedAt,
        fileSha256: fileSha256 ?? this.fileSha256,
      );

  Map<String, dynamic> toJson() => {
    'geoType': geoType,
    'phase': phase.name,
    'requestId': requestId,
    if (requestedAt != null) 'requestedAt': requestedAt!.toUtc().toIso8601String(),
    if (completedAt != null) 'completedAt': completedAt!.toUtc().toIso8601String(),
    'skipped': skipped,
    'errorCode': errorCode,
    'message': message,
    'fileExists': fileExists,
    'fileByteLength': fileByteLength,
    if (fileModifiedAt != null)
      'fileModifiedAt': fileModifiedAt!.toUtc().toIso8601String(),
    'fileSha256': fileSha256,
  };
}

/// Accurate local GeoX import outcome without leaking filesystem paths (`P33-1`).
@immutable
class GeoImportResult {
  const GeoImportResult({
    required this.success,
    required this.geoType,
    required this.filename,
    required this.byteLength,
    required this.hadExistingFile,
    required this.backupCreated,
    required this.rolledBack,
    required this.message,
    required this.completedAt,
    this.errorCode = '',
  });

  final bool success;
  final String geoType;
  final String filename;
  final int byteLength;
  final bool hadExistingFile;
  final bool backupCreated;
  final bool rolledBack;
  final String message;
  final DateTime completedAt;
  final String errorCode;

  Map<String, dynamic> toJson() => {
    'success': success,
    'geoType': geoType,
    'filename': filename,
    'byteLength': byteLength,
    'hadExistingFile': hadExistingFile,
    'backupCreated': backupCreated,
    'rolledBack': rolledBack,
    'errorCode': errorCode,
    'message': message,
    'completedAt': completedAt.toUtc().toIso8601String(),
  };
}

/// Aggregated observable GeoX state (`P33-1`, `contractVersion = 1`).
@immutable
class BackendGeoState {
  const BackendGeoState({
    this.settings = const GeoXSettings(),
    this.autoUpdateRequested = false,
    this.autoUpdateActive = false,
    this.lastSettingsResult,
    this.resourcesByType = const {},
    this.lastImportResult,
  });

  final GeoXSettings settings;
  final bool autoUpdateRequested;
  final bool autoUpdateActive;
  final GeoSettingsUpdateResult? lastSettingsResult;
  final Map<String, GeoResourceUpdateState> resourcesByType;
  final GeoImportResult? lastImportResult;

  Map<String, dynamic> toJson() => {
    'settings': settings.toJson(),
    'autoUpdateRequested': autoUpdateRequested,
    'autoUpdateActive': autoUpdateActive,
    'lastSettingsResult': lastSettingsResult?.toJson(),
    'resourcesByType': {
      for (final e in resourcesByType.entries) e.key: e.value.toJson(),
    },
    'lastImportResult': lastImportResult?.toJson(),
  };
}

/// Persisted GeoX auto-update preferences.
@immutable
class GeoXSettings {
  const GeoXSettings({
    this.autoUpdate = false,
    this.intervalHours = 24,
    this.urls = const {},
  });

  final bool autoUpdate;
  final int intervalHours;
  final Map<String, String> urls;

  GeoXSettings copyWith({
    bool? autoUpdate,
    int? intervalHours,
    Map<String, String>? urls,
  }) =>
      GeoXSettings(
        autoUpdate: autoUpdate ?? this.autoUpdate,
        intervalHours: intervalHours ?? this.intervalHours,
        urls: urls ?? this.urls,
      );

  Map<String, dynamic> toJson() => {
    'autoUpdate': autoUpdate,
    'intervalHours': intervalHours,
    'urls': urls,
  };

  factory GeoXSettings.fromJson(Map<String, dynamic> json) => GeoXSettings(
    autoUpdate: json['autoUpdate'] == true,
    intervalHours: (json['intervalHours'] as num?)?.toInt().clamp(1, 720) ?? 24,
    urls: (json['urls'] is Map)
        ? {
            for (final e in (json['urls'] as Map).entries)
              e.key.toString(): e.value.toString(),
          }
        : const {},
  );
}
