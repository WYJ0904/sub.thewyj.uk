import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// Real runtime vs isolated simulation environment (Task 07 strict separation).
/// In [RuntimeMode.real], NO mock nodes, mock IPs, mock traffic, or mock
/// subscriptions may ever be displayed or used as fallback values.
enum RuntimeMode {
  real('真实运行'),
  simulation('模拟调试');

  const RuntimeMode(this.label);
  final String label;
}

/// Distinct real core lifecycle states (separated from system proxy / TUN / exit state).
enum CoreLifecycleStatus {
  stopped('未启动'),
  starting('正在启动'),
  running('运行中'),
  stopping('正在停止'),
  error('启动/运行异常');

  const CoreLifecycleStatus(this.label);
  final String label;
}

/// Real Mihomo routing mode.
enum MihomoMode {
  rule('rule', '规则'),
  global('global', '全局'),
  direct('direct', '直连');

  const MihomoMode(this.apiValue, this.label);
  final String apiValue;
  final String label;

  static MihomoMode fromApi(String? raw) => switch (raw?.toLowerCase()) {
    'global' => MihomoMode.global,
    'direct' => MihomoMode.direct,
    _ => MihomoMode.rule,
  };
}

/// Parsed IP lookup answer from mature public IP sources (mirrors FlClash v0.9.5).
@immutable
class IpLookupInfo {
  const IpLookupInfo({
    required this.ip,
    required this.countryCode,
    required this.sourceUrl,
    this.city = '',
    this.isp = '',
    this.delayMs = 0,
    this.chains = const [],
  });

  final String ip;
  final String countryCode;
  final String sourceUrl;
  final String city;
  final String isp;
  final int delayMs;
  final List<String> chains;

  /// Returns a privacy-safe redacted representation of the IP address
  /// suitable for UI sharing, logs, and acceptance reports.
  String get maskedIp => maskIpAddress(ip);

  bool get hasValidRegion =>
      countryCode.length == 2 &&
      RegExp(r'^[A-Z]{2}$').hasMatch(countryCode.toUpperCase());
}

/// Masks IPv4 (`203.0.113.45` -> `203.0.113.***`) and IPv6
/// (`2001:db8:abcd::12` -> `2001:db8:****::****`) addresses.
String maskIpAddress(String ip) {
  final trimmed = ip.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.contains(':')) {
    final parts = trimmed.split(':');
    if (parts.length <= 2) return '${parts.first}:****';
    return '${parts[0]}:${parts[1]}:****:****';
  }
  final parts = trimmed.split('.');
  if (parts.length == 4) {
    return '${parts[0]}.${parts[1]}.${parts[2]}.***';
  }
  return '***';
}

/// Real node or proxy group entry returned by `proxy.list` from Mihomo core.
@immutable
class CoreProxyItem {
  const CoreProxyItem({
    required this.name,
    required this.type,
    this.now = '',
    this.all = const [],
    this.providerName = '',
    this.hidden = false,
    this.delayMs,
  });

  final String name;
  final String type;
  final String now;
  final List<String> all;
  final String providerName;
  final bool hidden;
  final int? delayMs;

  bool get isGroup => switch (type.toLowerCase()) {
    'selector' ||
    'urltest' ||
    'url-test' ||
    'fallback' ||
    'relay' ||
    'loadbalance' ||
    'load-balance' =>
      true,
    _ => false,
  };

  /// Built-in global selector group (`GLOBAL`).
  bool get isBuiltInGlobal => name == 'GLOBAL';

  /// Automatic group types defined by the subscription YAML (`url-test`,
  /// `fallback`, `load-balance`, `relay`). App-level policies MUST respect
  /// these and never silently rewrite their behavior.
  bool get isAutoGroup => switch (type.toLowerCase()) {
    'urltest' ||
    'url-test' ||
    'fallback' ||
    'loadbalance' ||
    'load-balance' ||
    'relay' =>
      true,
    _ => false,
  };

  bool get isSelectable => type.toLowerCase() == 'selector';

  /// Friendly Chinese label for group/node types.
  String get typeLabel => switch (type.toLowerCase()) {
    'selector' => '手动选择',
    'urltest' || 'url-test' => '自动测速',
    'fallback' => '故障转移',
    'loadbalance' || 'load-balance' => '负载均衡',
    'relay' => '链式(旧)',
    'direct' => '直连',
    'reject' => '拒绝',
    'compatible' => '兼容',
    _ => type,
  };

  CoreProxyItem copyWith({
    String? now,
    int? delayMs,
  }) {
    return CoreProxyItem(
      name: name,
      type: type,
      now: now ?? this.now,
      all: all,
      providerName: providerName,
      hidden: hidden,
      delayMs: delayMs ?? this.delayMs,
    );
  }

  factory CoreProxyItem.fromJson(String fallbackName, Map<String, dynamic> json) {
    final rawAll = json['all'];
    final allList = rawAll is List
        ? rawAll.map((e) => e.toString()).toList(growable: false)
        : const <String>[];
    return CoreProxyItem(
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? (json['name'] as String).trim()
          : fallbackName,
      type: (json['type'] as String?) ?? 'Unknown',
      now: (json['now'] as String?) ?? '',
      all: allList,
      providerName: (json['provider-name'] as String?) ?? '',
      hidden: json['hidden'] == true,
    );
  }
}

/// Snapshot of all proxies & ordered group names returned by `proxy.list`.
@immutable
class CoreProxiesSnapshot {
  const CoreProxiesSnapshot({
    required this.groupNames,
    required this.items,
  });

  static const empty = CoreProxiesSnapshot(groupNames: [], items: {});

  final List<String> groupNames;
  final Map<String, CoreProxyItem> items;

  List<CoreProxyItem> get visibleGroups => [
    for (final name in groupNames)
      if (items[name] != null && !items[name]!.hidden) items[name]!,
  ];

  List<CoreProxyItem> get allGroups => [
    for (final name in groupNames)
      if (items[name] != null) items[name]!,
  ];

  CoreProxyItem? operator [](String name) => items[name];

  /// Resolves the actual nested selection chain starting from [startName]
  /// with strict cycle protection (mirrors `core/route.go` and fixes the
  /// unbounded recursion risk documented in KNOWN_ISSUES.md Path B).
  ProxyChainResolution resolveChain(String startName) {
    final trimmed = startName.trim();
    if (trimmed.isEmpty) {
      return const ProxyChainResolution(chain: [], hasCycle: false);
    }
    final chain = <String>[];
    final visited = <String>{};
    var currentName = trimmed;
    while (currentName.isNotEmpty) {
      if (!visited.add(currentName)) {
        return ProxyChainResolution(
          chain: chain,
          leafName: currentName,
          leafType: items[currentName]?.type ?? 'Unknown',
          hasCycle: true,
          cycleAt: currentName,
        );
      }
      chain.add(currentName);
      final node = items[currentName];
      if (node == null || !node.isGroup || node.now.isEmpty) {
        return ProxyChainResolution(
          chain: chain,
          leafName: currentName,
          leafType: node?.type ?? 'Unknown',
          hasCycle: false,
        );
      }
      currentName = node.now;
    }
    return ProxyChainResolution(
      chain: chain,
      leafName: chain.isNotEmpty ? chain.last : '',
      leafType: chain.isNotEmpty ? (items[chain.last]?.type ?? 'Unknown') : '',
      hasCycle: false,
    );
  }
}

/// Resolved nested selection chain for a proxy group or node.
@immutable
class ProxyChainResolution {
  const ProxyChainResolution({
    required this.chain,
    this.leafName = '',
    this.leafType = '',
    required this.hasCycle,
    this.cycleAt = '',
  });

  final List<String> chain;
  final String leafName;
  final String leafType;
  final bool hasCycle;
  final String cycleAt;

  String get formattedChain =>
      hasCycle ? '${chain.join(" → ")} ↻ $cycleAt (环路)' : chain.join(' → ');
}

/// Explicit per-node delay measurement states (never fabricates latencies).
enum ProxyDelayState {
  untested,
  testing,
  ok,
  timeout,
  failed,
  cancelled,
  slotBusy,
  cycle,
}

@immutable
class ProxyDelayResult {
  const ProxyDelayResult({
    required this.state,
    this.delayMs,
    this.testedAt,
    this.testUrl = '',
    this.detail = '',
  });

  static const untested = ProxyDelayResult(state: ProxyDelayState.untested);
  static const testing = ProxyDelayResult(state: ProxyDelayState.testing);

  final ProxyDelayState state;
  final int? delayMs;
  final DateTime? testedAt;
  final String testUrl;
  final String detail;

  bool get isAvailable =>
      state == ProxyDelayState.ok && delayMs != null && delayMs! > 0;

  bool get isError =>
      state == ProxyDelayState.timeout ||
      state == ProxyDelayState.failed ||
      state == ProxyDelayState.slotBusy ||
      state == ProxyDelayState.cycle;

  /// Legacy numeric encoding compatible with `DelayBadge`:
  /// `> 0` ok ms, `-1` timeout, `-2` failed, `-3` cancelled, `-4` slotBusy, `-5` cycle.
  int get numericValue => switch (state) {
    ProxyDelayState.ok => delayMs ?? -2,
    ProxyDelayState.timeout => -1,
    ProxyDelayState.failed => -2,
    ProxyDelayState.cancelled => -3,
    ProxyDelayState.slotBusy => -4,
    ProxyDelayState.cycle => -5,
    ProxyDelayState.untested || ProxyDelayState.testing => 0,
  };

  factory ProxyDelayResult.fromRawCode(
    int raw, {
    String testUrl = '',
    String detail = '',
    DateTime? testedAt,
  }) {
    final ts = testedAt ?? DateTime.now();
    if (raw > 0) {
      return ProxyDelayResult(
        state: ProxyDelayState.ok,
        delayMs: raw,
        testedAt: ts,
        testUrl: testUrl,
      );
    }
    return switch (raw) {
      -1 => ProxyDelayResult(
          state: ProxyDelayState.timeout,
          testedAt: ts,
          testUrl: testUrl,
          detail: detail.isNotEmpty ? detail : '测速超时',
        ),
      -3 => ProxyDelayResult(
          state: ProxyDelayState.cancelled,
          testedAt: ts,
          testUrl: testUrl,
          detail: detail.isNotEmpty ? detail : '已取消',
        ),
      -4 => ProxyDelayResult(
          state: ProxyDelayState.slotBusy,
          testedAt: ts,
          testUrl: testUrl,
          detail: detail.isNotEmpty ? detail : '内核测速并发槽位已满',
        ),
      -5 => ProxyDelayResult(
          state: ProxyDelayState.cycle,
          testedAt: ts,
          testUrl: testUrl,
          detail: detail.isNotEmpty ? detail : '检测到代理组嵌套环路',
        ),
      _ => ProxyDelayResult(
          state: ProxyDelayState.failed,
          testedAt: ts,
          testUrl: testUrl,
          detail: detail.isNotEmpty ? detail : '连接失败/不可用',
        ),
    };
  }
}

/// Real external provider metadata from `provider.list` / `provider.get`.
@immutable
class CoreSubscriptionInfo {
  const CoreSubscriptionInfo({
    required this.upload,
    required this.download,
    required this.total,
    required this.expire,
  });

  final int upload;
  final int download;
  final int total;
  final int expire;

  int get used => upload + download;
  int get remaining => (total - used).clamp(0, total);
  double get usageRatio => total > 0 ? (used / total).clamp(0.0, 1.0) : 0.0;

  factory CoreSubscriptionInfo.fromJson(Map<String, dynamic> json) =>
      CoreSubscriptionInfo(
        upload: (json['Upload'] ?? json['upload'] as num?)?.toInt() ?? 0,
        download: (json['Download'] ?? json['download'] as num?)?.toInt() ?? 0,
        total: (json['Total'] ?? json['total'] as num?)?.toInt() ?? 0,
        expire: (json['Expire'] ?? json['expire'] as num?)?.toInt() ?? 0,
      );
}

@immutable
class CoreProviderItem {
  const CoreProviderItem({
    required this.name,
    required this.type,
    required this.vehicleType,
    required this.count,
    required this.path,
    this.updateAt,
    this.subscriptionInfo,
  });

  final String name;
  final String type;
  final String vehicleType;
  final int count;
  final String path;
  final DateTime? updateAt;
  final CoreSubscriptionInfo? subscriptionInfo;

  bool get isProxyProvider => type.toLowerCase().contains('proxy');
  bool get isRuleProvider => type.toLowerCase().contains('rule');
  bool get isHttp => vehicleType.toUpperCase() == 'HTTP';

  /// Normalized provider category (`proxy` / `rule` / `unknown`).
  String get providerKind =>
      isRuleProvider ? 'rule' : (isProxyProvider ? 'proxy' : 'unknown');

  /// Type-qualified stable identifier (`proxy:<name>` / `rule:<name>`).
  /// Distinguishes a `proxy-provider` and a `rule-provider` sharing a name.
  String get providerId => '$providerKind:$name';

  factory CoreProviderItem.fromJson(Map<String, dynamic> json) {
    final rawSub = json['subscription-info'];
    final rawUpdated = json['update-at']?.toString();
    DateTime? parsedAt;
    if (rawUpdated != null &&
        rawUpdated.isNotEmpty &&
        !rawUpdated.startsWith('0001-01-01')) {
      parsedAt = DateTime.tryParse(rawUpdated);
    }
    return CoreProviderItem(
      name: (json['name'] as String?) ?? '',
      type: (json['type'] as String?) ?? '',
      vehicleType: (json['vehicle-type'] as String?) ?? '',
      count: (json['count'] as num?)?.toInt() ?? 0,
      path: (json['path'] as String?) ?? '',
      updateAt: parsedAt,
      subscriptionInfo: rawSub is Map<String, dynamic>
          ? CoreSubscriptionInfo.fromJson(rawSub)
          : null,
    );
  }
}

/// Sort options aligned with Clash Party 2.0.6 & CMFA v2.11.39 (`FP-008`).
enum NodeSortMode {
  defaultOrder('默认'),
  nameAsc('名称'),
  delayAsc('延迟');

  const NodeSortMode(this.label);
  final String label;

  static NodeSortMode? tryParse(String? raw) {
    for (final v in NodeSortMode.values) {
      if (v.name == raw) return v;
    }
    return null;
  }
}

/// Existing-connection handling when switching nodes (matches Clash Party / FlClash).
enum ConnectionSwitchPolicy {
  closeAll('断开旧连接', '切换节点后关闭已有活跃连接（对齐 Clash Party / FlClash 默认）'),
  reset('重置解析', '仅重置 DNS/连接解析器，不主动中断长连接'),
  keep('保留连接', '切换仅对新发起的连接生效');

  const ConnectionSwitchPolicy(this.label, this.description);
  final String label;
  final String description;

  static ConnectionSwitchPolicy? tryParse(String? raw) {
    for (final v in ConnectionSwitchPolicy.values) {
      if (v.name == raw) return v;
    }
    return null;
  }
}

/// Progress snapshot for batch speed tests.
@immutable
class BatchDelayProgress {
  const BatchDelayProgress({
    required this.running,
    required this.completed,
    required this.total,
    this.label = '',
    this.cancelling = false,
  });

  static const idle = BatchDelayProgress(
    running: false,
    completed: 0,
    total: 0,
  );

  final bool running;
  final int completed;
  final int total;
  final String label;
  final bool cancelling;

  double get fraction => total > 0 ? (completed / total).clamp(0.0, 1.0) : 0.0;
}

/// Real traffic counters (`traffic.current` / `traffic.total`).
@immutable
class CoreTraffic {
  const CoreTraffic({required this.up, required this.down});

  static const zero = CoreTraffic(up: 0, down: 0);

  final int up;
  final int down;

  factory CoreTraffic.fromJson(Map<String, dynamic>? json) {
    if (json == null) return zero;
    return CoreTraffic(
      up: (json['up'] as num?)?.toInt() ?? 0,
      down: (json['down'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Real memory usage stats (`core.memory`).
@immutable
class CoreMemoryStats {
  const CoreMemoryStats({
    required this.rssBytes,
    required this.heapInuseBytes,
    required this.heapIdleBytes,
    required this.stackInuseBytes,
    required this.runtimeOtherBytes,
  });

  static const zero = CoreMemoryStats(
    rssBytes: 0,
    heapInuseBytes: 0,
    heapIdleBytes: 0,
    stackInuseBytes: 0,
    runtimeOtherBytes: 0,
  );

  final int rssBytes;
  final int heapInuseBytes;
  final int heapIdleBytes;
  final int stackInuseBytes;
  final int runtimeOtherBytes;

  double get rssMb => rssBytes / (1024.0 * 1024.0);

  factory CoreMemoryStats.fromJson(Map<String, dynamic>? json) {
    if (json == null) return zero;
    return CoreMemoryStats(
      rssBytes: (json['rss'] as num?)?.toInt() ?? 0,
      heapInuseBytes: (json['heap-inuse'] as num?)?.toInt() ?? 0,
      heapIdleBytes: (json['heap-idle'] as num?)?.toInt() ?? 0,
      stackInuseBytes: (json['stack-inuse'] as num?)?.toInt() ?? 0,
      runtimeOtherBytes: (json['runtime-other'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Real rule item from `rule.list`, optionally enriched with stable identity
/// and per-revision unique-connection hit statistics (contractVersion = 1).
@immutable
class CoreRuleItem {
  const CoreRuleItem({
    required this.index,
    required this.type,
    required this.payload,
    required this.proxy,
    this.ruleId = '',
    this.configRevision = 0,
    this.hitCount,
    this.statsPeriodStart,
    this.statsPeriodEnd,
    this.occurrenceOrdinal = 0,
    this.isShadowedDuplicate = false,
  });

  final int index;
  final String type;
  final String payload;
  final String proxy;

  /// Deterministic revision-scoped rule ID:
  /// `rl_<configRevision>_<sha256(type|payload|proxy)[0..12]>_<occurrenceOrdinal>`.
  final String ruleId;

  /// Effective core configuration revision corresponding to this rule snapshot.
  final int configRevision;

  /// Nullable unique-connection hit count for the current [configRevision]:
  /// - `null`: unavailable (core stopped, unsampled, or shadowed duplicate);
  /// - `0`: sampled with genuinely zero matched connections;
  /// - `>0`: distinct connection IDs matched at this rule index.
  final int? hitCount;

  /// UTC start timestamp of the hit-counting period for [configRevision].
  final DateTime? statsPeriodStart;

  /// UTC timestamp of the most recent telemetry sample for [configRevision].
  final DateTime? statsPeriodEnd;

  /// Zero-based occurrence ordinal among rules sharing `(type, payload, proxy)`.
  final int occurrenceOrdinal;

  /// True when an earlier rule in the same list shares `(type, payload, proxy)`.
  /// The locked Go core (`rule_index.go`) maps `ruleKey` to the first matching
  /// index, so later duplicates cannot be independently attributed and report
  /// `hitCount == null`.
  final bool isShadowedDuplicate;

  bool get hasHitData => hitCount != null;

  static String computeRuleId({
    required int configRevision,
    required String type,
    required String payload,
    required String proxy,
    required int occurrenceOrdinal,
  }) {
    final digest = sha256
        .convert(
          utf8.encode('meridian:rule:v1|$configRevision|$type|$payload|$proxy|$occurrenceOrdinal'),
        )
        .toString()
        .substring(0, 12);
    return 'rl_${configRevision}_${digest}_$occurrenceOrdinal';
  }

  CoreRuleItem copyWithStats({
    String? ruleId,
    int? configRevision,
    int? hitCount,
    bool clearHitCount = false,
    DateTime? statsPeriodStart,
    DateTime? statsPeriodEnd,
    int? occurrenceOrdinal,
    bool? isShadowedDuplicate,
  }) {
    return CoreRuleItem(
      index: index,
      type: type,
      payload: payload,
      proxy: proxy,
      ruleId: ruleId ?? this.ruleId,
      configRevision: configRevision ?? this.configRevision,
      hitCount: clearHitCount ? null : (hitCount ?? this.hitCount),
      statsPeriodStart: statsPeriodStart ?? this.statsPeriodStart,
      statsPeriodEnd: statsPeriodEnd ?? this.statsPeriodEnd,
      occurrenceOrdinal: occurrenceOrdinal ?? this.occurrenceOrdinal,
      isShadowedDuplicate: isShadowedDuplicate ?? this.isShadowedDuplicate,
    );
  }

  factory CoreRuleItem.fromJson(int index, Map<String, dynamic> json) {
    return CoreRuleItem(
      index: index,
      type: (json['type'] as String?) ?? '',
      payload: (json['payload'] as String?) ?? '',
      proxy: (json['target'] as String?) ?? (json['proxy'] as String?) ?? '',
    );
  }
}

/// Real active connection entry from `connection.list`.
@immutable
class CoreConnectionItem {
  const CoreConnectionItem({
    required this.id,
    required this.host,
    required this.network,
    required this.type,
    required this.chains,
    required this.rule,
    required this.rulePayload,
    required this.upload,
    required this.download,
    this.process = '',
    this.processPath = '',
    this.start = '',
    this.rawHost = '',
    this.sourceIP = '',
    this.sourcePort = '',
    this.destinationIP = '',
    this.destinationPort = '',
    this.inboundIP = '',
    this.inboundPort = '',
    this.inboundName = '',
    this.dnsMode = '',
    this.sniffHost = '',
    this.uid = 0,
    this.ruleIndex,
  });

  final String id;
  final String host;
  final String network;
  final String type;
  final List<String> chains;
  final String rule;
  final String rulePayload;
  final int upload;
  final int download;
  final String process;
  final String processPath;
  final String start;
  final String rawHost;
  final String sourceIP;
  final String sourcePort;
  final String destinationIP;
  final String destinationPort;
  final String inboundIP;
  final String inboundPort;
  final String inboundName;
  final String dnsMode;
  final String sniffHost;
  final int uid;

  /// Exact 0-based rule table index emitted by the locked Go core
  /// (`rule_index.go`), or `null` when unavailable or opened before the
  /// current rule list was applied.
  final int? ruleIndex;

  /// Clean domain name (without port) or `'未知域名'`.
  String get domain {
    if (sniffHost.trim().isNotEmpty) return sniffHost.trim();
    if (rawHost.trim().isNotEmpty) return rawHost.trim();
    final idx = host.lastIndexOf(':');
    if (idx > 0 && !host.contains(']')) return host.substring(0, idx);
    return host.trim().isNotEmpty ? host.trim() : '未知域名';
  }

  /// Target address (IP if reported, else host) without port.
  String get targetAddress {
    if (destinationIP.trim().isNotEmpty) return destinationIP.trim();
    return domain;
  }

  /// Destination port string (empty if unavailable).
  String get port {
    if (destinationPort.trim().isNotEmpty) return destinationPort.trim();
    final idx = host.lastIndexOf(':');
    if (idx > 0 && idx < host.length - 1) return host.substring(idx + 1);
    return '';
  }

  /// Display application name strictly without fabricating missing attribution.
  String get appName {
    final p = process.trim();
    if (p.isNotEmpty) return p;
    final path = processPath.trim();
    if (path.isNotEmpty) {
      final sep = path.contains('\\') ? '\\' : '/';
      final seg = path.split(sep).last.trim();
      if (seg.isNotEmpty) return seg;
    }
    return '未知应用';
  }

  /// Normalized protocol badge (`TCP` / `UDP` / `QUIC` / `UNKNOWN`).
  String get protocolLabel {
    final net = network.trim().toUpperCase();
    final t = type.trim().toUpperCase();
    if (t.contains('QUIC') || (net == 'UDP' && port == '443')) return 'QUIC';
    if (net.isNotEmpty) return net;
    if (t.isNotEmpty) return t;
    return '未知协议';
  }

  /// Outbound leaf node name or `'未知节点'`.
  String get outboundNode =>
      chains.isNotEmpty && chains.first.trim().isNotEmpty
          ? chains.first.trim()
          : '未知节点';

  /// Policy group / final rule target or `'未知策略'`.
  String get policyGroup =>
      chains.length >= 2 && chains.last.trim().isNotEmpty
          ? chains.last.trim()
          : (chains.isNotEmpty && chains.last.trim().isNotEmpty
              ? chains.last.trim()
              : '未知策略');

  /// Parsed connection start timestamp if available.
  DateTime? get startTime =>
      start.trim().isNotEmpty ? DateTime.tryParse(start.trim()) : null;

  /// Human-readable rule match explanation.
  String get ruleExplanation {
    final r = rule.trim();
    final payload = rulePayload.trim();
    final target = chains.isNotEmpty ? chains.join(' → ') : '未知出站';
    if (r.isEmpty) {
      return '内核未返回具体匹配规则，最终出站链路：$target。';
    }
    final upper = r.toUpperCase();
    final desc = switch (upper) {
      'DOMAIN' => '精确域名匹配「$payload」',
      'DOMAIN-SUFFIX' => '域名后缀匹配「$payload」',
      'DOMAIN-KEYWORD' => '域名关键字匹配「$payload」',
      'DOMAIN-REGEX' => '域名正则匹配「$payload」',
      'GEOSITE' => 'GeoSite 域名集匹配「$payload」',
      'GEOIP' => 'GeoIP 归属地匹配「$payload」',
      'IP-CIDR' || 'IP-CIDR6' => '目标 IP 网段匹配「$payload」',
      'SRC-IP-CIDR' => '来源 IP 网段匹配「$payload」',
      'DST-PORT' => '目标端口匹配「$payload」',
      'SRC-PORT' => '来源端口匹配「$payload」',
      'PROCESS-NAME' => '进程名称匹配「$payload」',
      'PROCESS-PATH' => '进程路径匹配「$payload」',
      'RULE-SET' => '规则集匹配「$payload」',
      'NETWORK' => '传输层协议匹配「$payload」',
      'MATCH' => '未命中前置规则，由兜底规则 MATCH 接管',
      _ => '$r 规则匹配${payload.isNotEmpty ? "「$payload」" : ""}',
    };
    return '$desc，按代理链路由至：$target。';
  }

  factory CoreConnectionItem.fromJson(Map<String, dynamic> json) {
    final metadata = json['metadata'] is Map<String, dynamic>
        ? json['metadata'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final rawHost = (metadata['host'] as String?) ?? '';
    final dstIp = (metadata['destinationIP'] as String?) ?? '';
    final hostBase = rawHost.isNotEmpty ? rawHost : dstIp;
    final dstPort = metadata['destinationPort']?.toString() ?? '';
    final rawChains = json['chains'];
    final process = (metadata['process'] as String?) ?? '';
    final processPath = (metadata['processPath'] as String?) ?? '';
    return CoreConnectionItem(
      id: (json['id'] as String?) ?? '',
      host: dstPort.isNotEmpty && hostBase.isNotEmpty
          ? '$hostBase:$dstPort'
          : hostBase,
      network: (metadata['network'] as String?) ?? '',
      type: (metadata['type'] as String?) ?? '',
      chains: rawChains is List
          ? rawChains.map((e) => e.toString()).toList(growable: false)
          : const [],
      rule: (json['rule'] as String?) ?? '',
      rulePayload: (json['rulePayload'] as String?) ?? '',
      upload: (json['upload'] as num?)?.toInt() ?? 0,
      download: (json['download'] as num?)?.toInt() ?? 0,
      process: process.isNotEmpty ? process : processPath,
      processPath: processPath,
      start: (json['start'] as String?) ?? '',
      rawHost: rawHost,
      sourceIP: (metadata['sourceIP'] as String?) ?? '',
      sourcePort: metadata['sourcePort']?.toString() ?? '',
      destinationIP: dstIp,
      destinationPort: dstPort,
      inboundIP: (metadata['inboundIP'] as String?) ?? '',
      inboundPort: metadata['inboundPort']?.toString() ?? '',
      inboundName: (metadata['inboundName'] as String?) ?? '',
      dnsMode: (metadata['dnsMode'] as String?) ?? '',
      sniffHost: (metadata['sniffHost'] as String?) ?? '',
      uid: (metadata['uid'] as num?)?.toInt() ?? 0,
      ruleIndex: json['ruleIndex'] is num ? (json['ruleIndex'] as num).toInt() : null,
    );
  }
}

/// Real log line emitted by `log.start` core event stream.
@immutable
class CoreLogEntry {
  const CoreLogEntry({
    required this.at,
    required this.level,
    required this.message,
    this.redacted = false,
  });

  final DateTime at;
  final String level;
  final String message;

  /// True when [message] has already passed through `LogRedactor.redact`.
  final bool redacted;
}

/// Raw result returned by `probe.outboundIp` from FlClashCore.exe.
@immutable
class CoreOutboundIpResponse {
  const CoreOutboundIpResponse({
    required this.url,
    required this.body,
    required this.delayMs,
    required this.chains,
    required this.error,
    required this.coreEpoch,
    required this.routeVersion,
  });

  final String url;
  final String body;
  final int delayMs;
  final List<String> chains;
  final String error;
  final int coreEpoch;
  final int routeVersion;

  bool get isTimeout => error == 'timeout';
  bool get hasError => error.isNotEmpty;

  factory CoreOutboundIpResponse.fromJson(Map<String, dynamic> json) {
    final rawChains = json['chains'];
    return CoreOutboundIpResponse(
      url: (json['url'] as String?) ?? '',
      body: (json['body'] as String?) ?? '',
      delayMs: (json['delay'] as num?)?.toInt() ?? 0,
      chains: rawChains is List
          ? rawChains.map((e) => e.toString()).toList(growable: false)
          : const [],
      error: (json['error'] as String?) ?? '',
      coreEpoch: (json['core-epoch'] as num?)?.toInt() ?? 0,
      routeVersion: (json['route-version'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Explicit status of a system-level capability that may not be integrated yet.
@immutable
class SystemCapabilityStatus {
  const SystemCapabilityStatus({
    required this.available,
    required this.enabled,
    required this.statusText,
  });

  final bool available;
  final bool enabled;
  final String statusText;
}

/// Isolated runtime settings for real core verification (never collides with Clash Party).
@immutable
class IsolatedCoreConfig {
  const IsolatedCoreConfig({
    required this.homeDir,
    this.mixedPort = defaultMixedPort,
    this.controllerAddress = '',
    this.configYamlPath,
    this.coreExecutablePath,
  });

  /// Dedicated port well away from Clash Party (7890-7892) and FlClash default.
  static const int defaultMixedPort = 17890;

  final String homeDir;
  final int mixedPort;
  final String controllerAddress;
  final String? configYamlPath;
  final String? coreExecutablePath;

  /// Safe baseline config with isolated port, TUN disabled, and a selectable
  /// group containing built-in DIRECT and REJECT so real outbound checks work
  /// immediately without touching any system proxy, TUN, or Clash Party config.
  static String buildIsolatedTestConfigYaml({
    int mixedPort = defaultMixedPort,
    String mode = 'rule',
  }) {
    return '''
mixed-port: $mixedPort
allow-lan: false
bind-address: 127.0.0.1
mode: $mode
log-level: info
ipv6: false
unified-delay: true
external-controller: ""
tun:
  enable: false
dns:
  enable: true
  listen: 127.0.0.1:0
  nameserver:
    - 223.5.5.5
    - 1.1.1.1
proxies: []
proxy-groups:
  - name: "出口选择"
    type: select
    proxies:
      - DIRECT
      - REJECT
rules:
  - MATCH,出口选择
''';
  }
}

/// Outcome of a real outbound IP verification attempt.
enum IpProbeOutcomeKind {
  verified,
  unknownRegion,
  timeout,
  offline,
  failed,
}

@immutable
class IpProbeOutcome {
  const IpProbeOutcome({
    required this.kind,
    this.info,
    this.errorDetail = '',
    this.coreEpoch = 0,
    this.routeVersion = 0,
  });

  final IpProbeOutcomeKind kind;
  final IpLookupInfo? info;
  final String errorDetail;
  final int coreEpoch;
  final int routeVersion;
}
