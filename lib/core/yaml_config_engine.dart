import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yaml/yaml.dart';
// ignore: implementation_imports
import 'package:yaml/src/event.dart';
// ignore: implementation_imports
import 'package:yaml/src/parser.dart';
import 'package:yaml_edit/yaml_edit.dart';

import 'subscription_models.dart';

/// Bounded, alias-bomb-safe YAML loader matching Task 13/15 security limits.
/// Rejects null bytes, oversized documents, cyclic or excessive alias
/// expansions (`*alias` / billion-laughs bombs), excessive nesting depth,
/// event floods, and oversized scalars while supporting benign anchors/aliases.
YamlNode safeLoadYamlNode(
  String rawYaml, {
  int maxChars = 20 * 1024 * 1024,
  int maxDepth = 32,
  int maxEvents = 120000,
  int maxScalarLength = 65536,
  bool allowAnchors = true,
  int maxAnchors = 64,
  int maxAliasRefs = 256,
  int maxAliasDepth = 4,
}) {
  if (rawYaml.length > maxChars) {
    throw FormatException('YAML 内容超过大小上限 (${maxChars ~/ (1024 * 1024)} MB)');
  }
  if (rawYaml.contains('\u0000')) {
    throw const FormatException('YAML 包含非法空字节 (NUL)');
  }
  final parser = Parser(rawYaml);
  var depth = 0;
  var events = 0;
  var expandedEvents = 0;
  var docCount = 0;
  var anchorCount = 0;
  var aliasRefCount = 0;

  final anchorExpandedCost = <String, int>{};
  final anchorAliasDepth = <String, int>{};
  final openAnchors = <({String? anchor, int cost, int maxChildAliasDepth})>[];
  final openAnchorNames = <String>{};

  void addCost(int c, {int childAliasDepth = 0}) {
    expandedEvents += c;
    if (expandedEvents > maxEvents) {
      throw const FormatException('YAML 展开节点数量超限，已拒绝解析以防 YAML 炸弹');
    }
    for (var i = 0; i < openAnchors.length; i++) {
      final frame = openAnchors[i];
      openAnchors[i] = (
        anchor: frame.anchor,
        cost: frame.cost + c,
        maxChildAliasDepth: childAliasDepth > frame.maxChildAliasDepth
            ? childAliasDepth
            : frame.maxChildAliasDepth,
      );
    }
  }

  while (true) {
    final e = parser.parse();
    if (++events > maxEvents) {
      throw const FormatException('YAML 节点数量超限，已拒绝解析以防资源耗尽');
    }
    if (e is DocumentStartEvent) {
      docCount++;
      if (docCount > 1) {
        throw const FormatException('不支持多文档 YAML 流');
      }
    }
    if (e is AliasEvent) {
      if (!allowAnchors) {
        throw const FormatException('已禁止 YAML 别名引用 (*alias)');
      }
      final name = e.name;
      if (openAnchorNames.contains(name)) {
        throw FormatException('检测到循环 YAML 别名引用 (*$name)');
      }
      final cost = anchorExpandedCost[name];
      if (cost == null) {
        throw FormatException('引用了未定义的 YAML 锚点 (*$name)');
      }
      if (++aliasRefCount > maxAliasRefs) {
        throw FormatException('YAML 别名引用次数超限 ($maxAliasRefs)，已拒绝解析');
      }
      final refDepth = (anchorAliasDepth[name] ?? 0) + 1;
      if (refDepth > maxAliasDepth) {
        throw FormatException('YAML 别名嵌套层数超过上限 ($maxAliasDepth)，已拒绝解析');
      }
      addCost(cost, childAliasDepth: refDepth);
      continue;
    }
    if (!allowAnchors) {
      if (e is MappingStartEvent && (e.anchor != null || e.tag != null)) {
        throw const FormatException('已禁止 YAML 锚点/标签');
      }
      if (e is SequenceStartEvent && (e.anchor != null || e.tag != null)) {
        throw const FormatException('已禁止 YAML 锚点/标签');
      }
    }
    if (e is ScalarEvent) {
      if (e.value.length > maxScalarLength) {
        throw const FormatException('YAML 单个字段值超长，已拒绝解析');
      }
      if (e.tag != null &&
          e.tag != '!' &&
          e.tag != 'tag:yaml.org,2002:str' &&
          e.tag != 'tag:yaml.org,2002:int' &&
          e.tag != 'tag:yaml.org,2002:float' &&
          e.tag != 'tag:yaml.org,2002:bool' &&
          e.tag != 'tag:yaml.org,2002:null') {
        throw FormatException('已禁止非标准 YAML 标签: ${e.tag}');
      }
      if (e.anchor != null) {
        if (!allowAnchors) {
          throw const FormatException('已禁止 YAML 锚点/标签');
        }
        if (++anchorCount > maxAnchors) {
          throw FormatException('YAML 锚点数量超过上限 ($maxAnchors)');
        }
        anchorExpandedCost[e.anchor!] = 1;
        anchorAliasDepth[e.anchor!] = 0;
      }
      addCost(1);
    }
    if (e is MappingStartEvent || e is SequenceStartEvent) {
      if (++depth > maxDepth) {
        throw FormatException('YAML 嵌套深度超过上限 ($maxDepth)');
      }
      final anchor = e is MappingStartEvent
          ? e.anchor
          : (e as SequenceStartEvent).anchor;
      if (anchor != null) {
        if (++anchorCount > maxAnchors) {
          throw FormatException('YAML 锚点数量超过上限 ($maxAnchors)');
        }
        openAnchorNames.add(anchor);
      }
      openAnchors.add((anchor: anchor, cost: 1, maxChildAliasDepth: 0));
      addCost(1);
    }
    if (e.type == EventType.mappingEnd || e.type == EventType.sequenceEnd) {
      depth--;
      if (openAnchors.isNotEmpty) {
        final finished = openAnchors.removeLast();
        if (finished.anchor != null) {
          openAnchorNames.remove(finished.anchor);
          anchorExpandedCost[finished.anchor!] = finished.cost;
          anchorAliasDepth[finished.anchor!] = finished.maxChildAliasDepth;
        }
      }
    }
    if (e.type == EventType.streamEnd) break;
  }
  return loadYamlNode(rawYaml);
}

/// Known Mihomo/Clash top-level configuration keys. Any key outside this set
/// is tracked explicitly as an "unknown/extension field" and preserved verbatim.
const Set<String> kKnownMihomoTopLevelKeys = {
  'port',
  'socks-port',
  'redir-port',
  'tproxy-port',
  'mixed-port',
  'authentication',
  'skip-auth-prefixes',
  'lan-allowed-ips',
  'lan-disallowed-ips',
  'allow-lan',
  'bind-address',
  'inbound-tfo',
  'inbound-mptcp',
  'mode',
  'unified-delay',
  'log-level',
  'ipv6',
  'external-controller',
  'external-controller-tls',
  'external-controller-unix',
  'external-controller-pipe',
  'external-controller-cors',
  'external-ui',
  'external-ui-url',
  'external-ui-name',
  'external-doh-server',
  'secret',
  'interface-name',
  'routing-mark',
  'tunnels',
  'geo-auto-update',
  'geo-update-interval',
  'geodata-mode',
  'geodata-loader',
  'geosite-matcher',
  'geox-url',
  'global-ua',
  'etag-support',
  'keep-alive-idle',
  'keep-alive-interval',
  'disable-keep-alive',
  'tcp-concurrent',
  'find-process-mode',
  'global-client-fingerprint',
  'tls',
  'dns',
  'sniffer',
  'tun',
  'profile',
  'hosts',
  'ntp',
  'experimental',
  'ebpf',
  'proxies',
  'proxy-groups',
  'proxy-providers',
  'rules',
  'rule-providers',
  'sub-rules',
  'listeners',
};

enum YamlDiagnosticSeverity { error, warning, info }

@immutable
class YamlDiagnostic {
  const YamlDiagnostic({
    required this.line,
    required this.column,
    required this.severity,
    required this.message,
    this.snippet = '',
  });

  final int line; // 1-based
  final int column; // 1-based
  final YamlDiagnosticSeverity severity;
  final String message;
  final String snippet;
}

@immutable
class YamlValidationResult {
  const YamlValidationResult({
    required this.isValid,
    required this.diagnostics,
    this.proxyCount = 0,
    this.groupCount = 0,
    this.ruleCount = 0,
    this.proxyProviderCount = 0,
    this.ruleProviderCount = 0,
    this.unknownTopLevelKeys = const [],
    this.parsedMap,
  });

  final bool isValid;
  final List<YamlDiagnostic> diagnostics;
  final int proxyCount;
  final int groupCount;
  final int ruleCount;
  final int proxyProviderCount;
  final int ruleProviderCount;
  final List<String> unknownTopLevelKeys;
  final Map<String, dynamic>? parsedMap;

  int get errorCount =>
      diagnostics.where((d) => d.severity == YamlDiagnosticSeverity.error).length;
  int get warningCount =>
      diagnostics.where((d) => d.severity == YamlDiagnosticSeverity.warning).length;
}

enum DiffLineKind { context, added, removed, header }

@immutable
class UnifiedDiffLine {
  const UnifiedDiffLine({
    required this.kind,
    required this.text,
    this.oldLine,
    this.newLine,
  });

  final DiffLineKind kind;
  final String text;
  final int? oldLine;
  final int? newLine;
}

@immutable
class ConfigDiffSummary {
  const ConfigDiffSummary({
    required this.lines,
    required this.addedCount,
    required this.removedCount,
    required this.proxyDelta,
    required this.groupDelta,
    required this.ruleDelta,
    required this.preservedUnknownKeys,
    required this.droppedUnknownKeys,
  });

  final List<UnifiedDiffLine> lines;
  final int addedCount;
  final int removedCount;
  final int proxyDelta;
  final int groupDelta;
  final int ruleDelta;
  final List<String> preservedUnknownKeys;
  final List<String> droppedUnknownKeys;

  bool get hasChanges => addedCount > 0 || removedCount > 0;
}

String sha256Hex(String input) => sha256.convert(utf8.encode(input)).toString();

String sha256BytesHex(List<int> bytes) => sha256.convert(bytes).toString();

Future<String> sha256FileHex(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}

/// Converts any [YamlNode] or Dart structure into plain mutable JSON-compatible
/// Dart collections while preserving unknown fields verbatim.
dynamic normalizeYamlValue(dynamic node) {
  if (node is YamlScalar) return node.value;
  if (node is YamlList) {
    return [for (final item in node.nodes) normalizeYamlValue(item)];
  }
  if (node is YamlMap) {
    final map = <String, dynamic>{};
    for (final entry in node.nodes.entries) {
      final k = entry.key is YamlScalar
          ? (entry.key as YamlScalar).value?.toString() ?? ''
          : entry.key.toString();
      map[k] = normalizeYamlValue(entry.value);
    }
    return map;
  }
  if (node is Map) {
    return <String, dynamic>{
      for (final e in node.entries) e.key.toString(): normalizeYamlValue(e.value),
    };
  }
  if (node is List) {
    return [for (final e in node) normalizeYamlValue(e)];
  }
  return node;
}

/// Offloads large YAML validation (>= 16 KiB) to a background isolate so
/// the Flutter UI thread never stalls on multi-thousand-rule subscriptions.
/// Set [includeParsedMap] to `false` when callers only need diagnostics/counts
/// to avoid marshaling thousands of nested map/list entries across isolates.
Future<YamlValidationResult> validateMihomoYamlAsync(
  String rawYaml, {
  int isolateThreshold = 16 * 1024,
  bool includeParsedMap = true,
}) async {
  if (rawYaml.length < isolateThreshold) {
    final res = validateMihomoYaml(rawYaml);
    if (includeParsedMap) return res;
    return YamlValidationResult(
      isValid: res.isValid,
      diagnostics: res.diagnostics,
      proxyCount: res.proxyCount,
      groupCount: res.groupCount,
      ruleCount: res.ruleCount,
      proxyProviderCount: res.proxyProviderCount,
      ruleProviderCount: res.ruleProviderCount,
      unknownTopLevelKeys: res.unknownTopLevelKeys,
    );
  }
  return Isolate.run(() {
    final res = validateMihomoYaml(rawYaml);
    if (includeParsedMap) return res;
    return YamlValidationResult(
      isValid: res.isValid,
      diagnostics: res.diagnostics,
      proxyCount: res.proxyCount,
      groupCount: res.groupCount,
      ruleCount: res.ruleCount,
      proxyProviderCount: res.proxyProviderCount,
      ruleProviderCount: res.ruleProviderCount,
      unknownTopLevelKeys: res.unknownTopLevelKeys,
    );
  });
}

/// Validates YAML syntax, Mihomo schema, rule format, duplicate keys,
/// tab-indentation errors, group references, and nested group cycles.
YamlValidationResult validateMihomoYaml(String rawYaml) {
  final diagnostics = <YamlDiagnostic>[];
  final lines = const LineSplitter().convert(rawYaml);

  if (rawYaml.trim().isEmpty) {
    return const YamlValidationResult(
      isValid: false,
      diagnostics: [
        YamlDiagnostic(
          line: 1,
          column: 1,
          severity: YamlDiagnosticSeverity.error,
          message: '配置内容为空',
        ),
      ],
    );
  }

  // Fast pre-scan for tab indentation (classic YAML failure cause).
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.startsWith('\t') || RegExp(r'^ +\t').hasMatch(line)) {
      diagnostics.add(
        YamlDiagnostic(
          line: i + 1,
          column: 1,
          severity: YamlDiagnosticSeverity.error,
          message: '检测到制表符（Tab）缩进，YAML 必须使用空格缩进',
          snippet: line,
        ),
      );
    }
  }

  YamlNode root;
  try {
    root = safeLoadYamlNode(rawYaml);
  } on YamlException catch (e) {
    final span = e.span;
    diagnostics.add(
      YamlDiagnostic(
        line: (span?.start.line ?? 0) + 1,
        column: (span?.start.column ?? 0) + 1,
        severity: YamlDiagnosticSeverity.error,
        message: 'YAML 语法错误：${e.message}',
        snippet: span?.text.split('\n').first ?? '',
      ),
    );
    return YamlValidationResult(isValid: false, diagnostics: diagnostics);
  } catch (e) {
    diagnostics.add(
      YamlDiagnostic(
        line: 1,
        column: 1,
        severity: YamlDiagnosticSeverity.error,
        message: 'YAML 解析失败：$e',
      ),
    );
    return YamlValidationResult(isValid: false, diagnostics: diagnostics);
  }

  if (root is! YamlMap) {
    diagnostics.add(
      const YamlDiagnostic(
        line: 1,
        column: 1,
        severity: YamlDiagnosticSeverity.error,
        message: '根节点必须是 YAML 映射（key: value）',
      ),
    );
    return YamlValidationResult(isValid: false, diagnostics: diagnostics);
  }

  final map = normalizeYamlValue(root) as Map<String, dynamic>;
  final unknownKeys = <String>[
    for (final k in map.keys)
      if (!kKnownMihomoTopLevelKeys.contains(k)) k,
  ];
  if (unknownKeys.isNotEmpty) {
    diagnostics.add(
      YamlDiagnostic(
        line: 1,
        column: 1,
        severity: YamlDiagnosticSeverity.info,
        message: '保留 ${unknownKeys.length} 个未知/扩展顶层字段：${unknownKeys.take(8).join(", ")}'
            '${unknownKeys.length > 8 ? " 等" : ""}',
      ),
    );
  }

  // Validate proxies
  final proxyNames = <String>{};
  final rawProxies = map['proxies'];
  var proxyCount = 0;
  if (rawProxies != null) {
    if (rawProxies is! List) {
      diagnostics.add(
        const YamlDiagnostic(
          line: 1,
          column: 1,
          severity: YamlDiagnosticSeverity.error,
          message: '`proxies` 必须是列表',
        ),
      );
    } else {
      proxyCount = rawProxies.length;
      for (var i = 0; i < rawProxies.length; i++) {
        final item = rawProxies[i];
        if (item is! Map) {
          diagnostics.add(
            YamlDiagnostic(
              line: _findLineOfKey(lines, 'proxies'),
              column: 1,
              severity: YamlDiagnosticSeverity.error,
              message: 'proxies[$i] 必须是节点对象',
            ),
          );
          continue;
        }
        final name = item['name']?.toString().trim() ?? '';
        final type = item['type']?.toString().trim() ?? '';
        if (name.isEmpty) {
          diagnostics.add(
            YamlDiagnostic(
              line: _findLineOfKey(lines, 'proxies'),
              column: 1,
              severity: YamlDiagnosticSeverity.error,
              message: 'proxies[$i] 缺少 name 字段',
            ),
          );
        } else if (!proxyNames.add(name)) {
          diagnostics.add(
            YamlDiagnostic(
              line: _findLineContaining(lines, name),
              column: 1,
              severity: YamlDiagnosticSeverity.error,
              message: '存在重复节点名称："$name"',
            ),
          );
        }
        if (type.isEmpty) {
          diagnostics.add(
            YamlDiagnostic(
              line: name.isNotEmpty ? _findLineContaining(lines, name) : 1,
              column: 1,
              severity: YamlDiagnosticSeverity.error,
              message: '节点 "$name" 缺少 type 字段',
            ),
          );
        }
        final port = item['port'];
        if (port != null && (port is! num || port <= 0 || port > 65535)) {
          diagnostics.add(
            YamlDiagnostic(
              line: name.isNotEmpty ? _findLineContaining(lines, name) : 1,
              column: 1,
              severity: YamlDiagnosticSeverity.warning,
              message: '节点 "$name" 的 port ($port) 超出有效范围 1..65535',
            ),
          );
        }
      }
    }
  }

  // Validate proxy-providers
  final rawProxyProviders = map['proxy-providers'];
  final proxyProviderCount = rawProxyProviders is Map ? rawProxyProviders.length : 0;

  // Validate proxy-groups + cycle check
  final groupNames = <String>{};
  final groupEdges = <String, List<String>>{};
  final rawGroups = map['proxy-groups'];
  var groupCount = 0;
  if (rawGroups != null) {
    if (rawGroups is! List) {
      diagnostics.add(
        const YamlDiagnostic(
          line: 1,
          column: 1,
          severity: YamlDiagnosticSeverity.error,
          message: '`proxy-groups` 必须是列表',
        ),
      );
    } else {
      groupCount = rawGroups.length;
      for (var i = 0; i < rawGroups.length; i++) {
        final item = rawGroups[i];
        if (item is! Map) {
          diagnostics.add(
            YamlDiagnostic(
              line: _findLineOfKey(lines, 'proxy-groups'),
              column: 1,
              severity: YamlDiagnosticSeverity.error,
              message: 'proxy-groups[$i] 必须是代理组对象',
            ),
          );
          continue;
        }
        final name = item['name']?.toString().trim() ?? '';
        final type = item['type']?.toString().trim() ?? '';
        if (name.isEmpty) {
          diagnostics.add(
            YamlDiagnostic(
              line: _findLineOfKey(lines, 'proxy-groups'),
              column: 1,
              severity: YamlDiagnosticSeverity.error,
              message: 'proxy-groups[$i] 缺少 name 字段',
            ),
          );
        } else if (!groupNames.add(name)) {
          diagnostics.add(
            YamlDiagnostic(
              line: _findLineContaining(lines, name),
              column: 1,
              severity: YamlDiagnosticSeverity.error,
              message: '存在重复代理组名称："$name"',
            ),
          );
        }
        if (type.isEmpty) {
          diagnostics.add(
            YamlDiagnostic(
              line: name.isNotEmpty ? _findLineContaining(lines, name) : 1,
              column: 1,
              severity: YamlDiagnosticSeverity.error,
              message: '代理组 "$name" 缺少 type 字段',
            ),
          );
        }
        final members = item['proxies'];
        if (members is List) {
          groupEdges[name] = [for (final m in members) m.toString()];
        }
      }

      // Warn on references to unknown members when no provider/include-all is used
      final builtIns = {'DIRECT', 'REJECT', 'REJECT-DROP', 'PASS', 'COMPATIBLE', 'GLOBAL'};
      for (final item in rawGroups) {
        if (item is! Map) continue;
        final name = item['name']?.toString().trim() ?? '';
        final hasProvider =
            (item['use'] is List && (item['use'] as List).isNotEmpty) ||
            item['include-all'] == true ||
            item['include-all-proxies'] == true ||
            item['include-all-providers'] == true;
        final members = item['proxies'];
        if (!hasProvider && members is List) {
          for (final m in members) {
            final ms = m.toString();
            if (!builtIns.contains(ms) &&
                !proxyNames.contains(ms) &&
                !groupNames.contains(ms) &&
                proxyProviderCount == 0) {
              diagnostics.add(
                YamlDiagnostic(
                  line: _findLineContaining(lines, ms),
                  column: 1,
                  severity: YamlDiagnosticSeverity.warning,
                  message: '代理组 "$name" 引用了未定义的节点或组："$ms"',
                ),
              );
            }
          }
        }
      }

      // Cycle detection
      for (final g in groupNames) {
        final visiting = <String>{};
        if (_hasGroupCycle(g, groupEdges, visiting, <String>{})) {
          diagnostics.add(
            YamlDiagnostic(
              line: _findLineContaining(lines, g),
              column: 1,
              severity: YamlDiagnosticSeverity.warning,
              message: '检测到代理组嵌套环路，涉及组 "$g"',
            ),
          );
          break;
        }
      }
    }
  }

  // Validate rule-providers
  final rawRuleProviders = map['rule-providers'];
  final ruleProviderCount = rawRuleProviders is Map ? rawRuleProviders.length : 0;

  // Validate rules
  final rawRules = map['rules'];
  var ruleCount = 0;
  if (rawRules != null) {
    if (rawRules is! List) {
      diagnostics.add(
        const YamlDiagnostic(
          line: 1,
          column: 1,
          severity: YamlDiagnosticSeverity.error,
          message: '`rules` 必须是列表',
        ),
      );
    } else {
      ruleCount = rawRules.length;
      for (var i = 0; i < rawRules.length; i++) {
        final r = rawRules[i]?.toString().trim() ?? '';
        if (r.isEmpty) continue;
        final parts = r.split(',');
        final type = parts.first.trim().toUpperCase();
        if (type == 'MATCH') {
          if (parts.length < 2 || parts[1].trim().isEmpty) {
            diagnostics.add(
              YamlDiagnostic(
                line: _findLineContaining(lines, r),
                column: 1,
                severity: YamlDiagnosticSeverity.error,
                message: '规则 #$i MATCH 缺少目标策略：$r',
              ),
            );
          }
        } else if (parts.length < 3) {
          diagnostics.add(
            YamlDiagnostic(
              line: _findLineContaining(lines, r),
              column: 1,
              severity: YamlDiagnosticSeverity.warning,
              message: '规则 #$i 参数不足（预期 类型,值,策略）：$r',
            ),
          );
        }
      }
    }
  }

  final hasError =
      diagnostics.any((d) => d.severity == YamlDiagnosticSeverity.error);
  return YamlValidationResult(
    isValid: !hasError,
    diagnostics: diagnostics,
    proxyCount: proxyCount,
    groupCount: groupCount,
    ruleCount: ruleCount,
    proxyProviderCount: proxyProviderCount,
    ruleProviderCount: ruleProviderCount,
    unknownTopLevelKeys: unknownKeys,
    parsedMap: map,
  );
}

bool _hasGroupCycle(
  String node,
  Map<String, List<String>> edges,
  Set<String> visiting,
  Set<String> visited,
) {
  if (visited.contains(node)) return false;
  if (!visiting.add(node)) return true;
  for (final next in edges[node] ?? const <String>[]) {
    if (edges.containsKey(next) &&
        _hasGroupCycle(next, edges, visiting, visited)) {
      return true;
    }
  }
  visiting.remove(node);
  visited.add(node);
  return false;
}

int _findLineOfKey(List<String> lines, String key) {
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].startsWith('$key:')) return i + 1;
  }
  return 1;
}

int _findLineContaining(List<String> lines, String needle) {
  if (needle.isEmpty) return 1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].contains(needle)) return i + 1;
  }
  return 1;
}

/// Lossless YAML config editor backed by `yaml_edit` (`YamlEditor`) to preserve
/// comments, formatting, key ordering, and unknown/extension fields verbatim.
class LosslessYamlConfigEditor {
  const LosslessYamlConfigEditor._();

  static List<Map<String, dynamic>> readProxies(String rawYaml) {
    final map = _safeMap(rawYaml);
    final raw = map?['proxies'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static List<Map<String, dynamic>> readProxyGroups(String rawYaml) {
    final map = _safeMap(rawYaml);
    final raw = map?['proxy-groups'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static List<RuleDraftEntry> readRules(String rawYaml, {String origin = 'base'}) {
    final map = _safeMap(rawYaml);
    final raw = map?['rules'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        RuleDraftEntry.parse(item.toString(), origin: origin),
    ];
  }

  static List<RuleProviderDraft> readRuleProviders(String rawYaml) {
    final map = _safeMap(rawYaml);
    final raw = map?['rule-providers'];
    if (raw is! Map) return const [];
    return [
      for (final e in raw.entries)
        if (e.value is Map)
          RuleProviderDraft.fromMap(
            e.key.toString(),
            Map<String, dynamic>.from(e.value as Map),
          ),
    ];
  }

  static GeoXSettings readGeoSettings(String rawYaml) {
    final map = _safeMap(rawYaml);
    if (map == null) return const GeoXSettings();
    final urlsRaw = map['geox-url'];
    return GeoXSettings(
      autoUpdate: map['geo-auto-update'] == true,
      intervalHours: (map['geo-update-interval'] is num)
          ? (map['geo-update-interval'] as num).toInt()
          : 24,
      urls: urlsRaw is Map
          ? {
              for (final e in urlsRaw.entries)
                e.key.toString(): e.value.toString(),
            }
          : const {},
    );
  }

  static String updateTopLevelKey(String rawYaml, List<Object> path, Object? value) {
    final editor = YamlEditor(rawYaml);
    editor.update(path, value);
    return editor.toString();
  }

  static String replaceProxies(String rawYaml, List<Map<String, dynamic>> proxies) =>
      updateTopLevelKey(rawYaml, ['proxies'], proxies);

  static String replaceProxyGroups(
    String rawYaml,
    List<Map<String, dynamic>> groups,
  ) =>
      updateTopLevelKey(rawYaml, ['proxy-groups'], groups);

  static String replaceRules(String rawYaml, List<String> rules) =>
      updateTopLevelKey(rawYaml, ['rules'], rules);

  static String upsertRuleProvider(String rawYaml, RuleProviderDraft draft) {
    final editor = YamlEditor(rawYaml);
    final map = _safeMap(rawYaml) ?? <String, dynamic>{};
    if (map['rule-providers'] is! Map) {
      editor.update(['rule-providers'], {draft.name: draft.toYamlMap()});
    } else {
      editor.update(['rule-providers', draft.name], draft.toYamlMap());
    }
    return editor.toString();
  }

  static String deleteRuleProvider(String rawYaml, String name) {
    final editor = YamlEditor(rawYaml);
    final map = _safeMap(rawYaml);
    if (map?['rule-providers'] is Map &&
        (map!['rule-providers'] as Map).containsKey(name)) {
      editor.remove(['rule-providers', name]);
    }
    return editor.toString();
  }

  static String applyGeoSettings(String rawYaml, GeoXSettings settings) {
    final editor = YamlEditor(rawYaml);
    editor.update(['geo-auto-update'], settings.autoUpdate);
    editor.update(['geo-update-interval'], settings.intervalHours);
    if (settings.urls.isNotEmpty) {
      final clean = <String, String>{};
      for (final e in settings.urls.entries) {
        if (e.value.trim().isNotEmpty) clean[e.key] = e.value.trim();
      }
      if (clean.isNotEmpty) {
        editor.update(['geox-url'], clean);
      }
    }
    return editor.toString();
  }

  /// Applies a YAML override on top of [baseYaml] using lossless deep merge.
  /// Supports Clash-standard directive keys:
  /// - `prepend-rules`, `append-rules`
  /// - `prepend-proxies`, `append-proxies`
  /// - `prepend-proxy-groups`, `append-proxy-groups`
  /// - `delete-keys`
  /// Preserves all untouched keys, comments, and unknown extension fields!
  static String applyYamlOverrideMerge(String baseYaml, String overrideYaml) {
    if (overrideYaml.trim().isEmpty) return baseYaml;
    final overrideNode = safeLoadYamlNode(overrideYaml, maxChars: 2 * 1024 * 1024);
    if (overrideNode is! YamlMap) {
      throw const FormatException('YAML 覆写根节点必须是映射对象');
    }
    final patch = normalizeYamlValue(overrideNode) as Map<String, dynamic>;
    final editor = YamlEditor(baseYaml);
    final baseMap = _safeMap(baseYaml) ?? <String, dynamic>{};

    // Delete keys explicitly requested
    final deleteKeys = patch['delete-keys'];
    if (deleteKeys is List) {
      for (final k in deleteKeys) {
        final ks = k.toString();
        if (baseMap.containsKey(ks)) {
          try {
            editor.remove([ks]);
            baseMap.remove(ks);
          } catch (_) {}
        }
      }
    }

    // List splice helpers
    void spliceList(String key, String prependKey, String appendKey) {
      final prepend = patch[prependKey];
      final append = patch[appendKey];
      if (prepend is! List && append is! List) return;
      final existing = baseMap[key] is List
          ? List<dynamic>.from(baseMap[key] as List)
          : <dynamic>[];
      final next = <dynamic>[
        if (prepend is List) ...prepend,
        ...existing,
        if (append is List) ...append,
      ];
      editor.update([key], next);
      baseMap[key] = next;
    }

    spliceList('rules', 'prepend-rules', 'append-rules');
    spliceList('proxies', 'prepend-proxies', 'append-proxies');
    spliceList('proxy-groups', 'prepend-proxy-groups', 'append-proxy-groups');

    const directives = {
      'prepend-rules',
      'append-rules',
      'prepend-proxies',
      'append-proxies',
      'prepend-proxy-groups',
      'append-proxy-groups',
      'delete-keys',
    };

    for (final entry in patch.entries) {
      if (directives.contains(entry.key)) continue;
      final existing = baseMap[entry.key];
      if (existing is Map && entry.value is Map) {
        final merged = _deepMergeMap(
          Map<String, dynamic>.from(existing),
          Map<String, dynamic>.from(entry.value as Map),
        );
        editor.update([entry.key], merged);
        baseMap[entry.key] = merged;
      } else {
        editor.update([entry.key], entry.value);
        baseMap[entry.key] = entry.value;
      }
    }
    return editor.toString();
  }

  /// Replaces top-level config fields from a full modified map (e.g. after a
  /// trusted JS script returns an updated config object), preserving any
  /// untouched keys via `yaml_edit`.
  static String applyScriptResultMap(
    String baseYaml,
    Map<String, dynamic> nextMap,
  ) {
    final editor = YamlEditor(baseYaml);
    final baseMap = _safeMap(baseYaml) ?? <String, dynamic>{};

    // Remove deleted keys
    for (final k in baseMap.keys.toList()) {
      if (!nextMap.containsKey(k)) {
        try {
          editor.remove([k]);
        } catch (_) {}
      }
    }
    // Update changed or added keys
    for (final entry in nextMap.entries) {
      final before = _safeJsonEncode(baseMap[entry.key]);
      final after = _safeJsonEncode(entry.value);
      if (!baseMap.containsKey(entry.key) || before != after) {
        editor.update([entry.key], entry.value);
      }
    }
    return editor.toString();
  }

  static dynamic _sanitizeForJson(dynamic value) {
    if (value is double && !value.isFinite) {
      if (value.isNaN) return '__NaN__';
      return value.isNegative ? '__-Infinity__' : '__+Infinity__';
    }
    if (value is List) {
      return [for (final item in value) _sanitizeForJson(item)];
    }
    if (value is Map) {
      return <String, dynamic>{
        for (final e in value.entries)
          e.key.toString(): _sanitizeForJson(e.value),
      };
    }
    return value;
  }

  static String _safeJsonEncode(dynamic value) =>
      jsonEncode(_sanitizeForJson(value));

  static Map<String, dynamic> _deepMergeMap(
    Map<String, dynamic> target,
    Map<String, dynamic> patch,
  ) {
    for (final e in patch.entries) {
      final cur = target[e.key];
      if (cur is Map && e.value is Map) {
        target[e.key] = _deepMergeMap(
          Map<String, dynamic>.from(cur),
          Map<String, dynamic>.from(e.value as Map),
        );
      } else {
        target[e.key] = e.value;
      }
    }
    return target;
  }

  static Map<String, dynamic>? _safeMap(String rawYaml) {
    try {
      final node = safeLoadYamlNode(rawYaml);
      if (node is YamlMap) {
        return normalizeYamlValue(node) as Map<String, dynamic>;
      }
    } catch (_) {}
    return null;
  }

  /// Encodes a clean YAML fragment for export/preview (used by Sub-Store &
  /// share-link imports when no base document exists).
  static String encodeYamlDocument(Map<String, dynamic> data) {
    final editor = YamlEditor('{}');
    for (final entry in data.entries) {
      editor.update([entry.key], entry.value);
    }
    final out = editor.toString().trim();
    return '$out\n';
  }
}

/// Computes a clean line-level diff summary and unknown-field preservation audit.
ConfigDiffSummary computeConfigDiff(String beforeYaml, String afterYaml) {
  final oldLines = const LineSplitter().convert(beforeYaml);
  final newLines = const LineSplitter().convert(afterYaml);
  final beforeVal = validateMihomoYaml(beforeYaml);
  final afterVal = validateMihomoYaml(afterYaml);

  final beforeUnknown = beforeVal.unknownTopLevelKeys.toSet();
  final afterUnknown = afterVal.unknownTopLevelKeys.toSet();
  final preserved = beforeUnknown.intersection(afterUnknown).toList()..sort();
  final dropped = beforeUnknown.difference(afterUnknown).toList()..sort();

  // Simple bounded LCS diff (falls back to prefix/suffix diff for huge files).
  final diffLines = <UnifiedDiffLine>[];
  var added = 0;
  var removed = 0;

  if (oldLines.length * newLines.length <= 250000) {
    final m = oldLines.length;
    final n = newLines.length;
    final dp = List.generate(m + 1, (_) => List<int>.filled(n + 1, 0));
    for (var i = m - 1; i >= 0; i--) {
      for (var j = n - 1; j >= 0; j--) {
        if (oldLines[i] == newLines[j]) {
          dp[i][j] = dp[i + 1][j + 1] + 1;
        } else {
          dp[i][j] = dp[i + 1][j] >= dp[i][j + 1] ? dp[i + 1][j] : dp[i][j + 1];
        }
      }
    }
    var i = 0;
    var j = 0;
    while (i < m && j < n) {
      if (oldLines[i] == newLines[j]) {
        diffLines.add(UnifiedDiffLine(
          kind: DiffLineKind.context,
          text: oldLines[i],
          oldLine: i + 1,
          newLine: j + 1,
        ));
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        diffLines.add(UnifiedDiffLine(
          kind: DiffLineKind.removed,
          text: oldLines[i],
          oldLine: i + 1,
        ));
        removed++;
        i++;
      } else {
        diffLines.add(UnifiedDiffLine(
          kind: DiffLineKind.added,
          text: newLines[j],
          newLine: j + 1,
        ));
        added++;
        j++;
      }
    }
    while (i < m) {
      diffLines.add(UnifiedDiffLine(
        kind: DiffLineKind.removed,
        text: oldLines[i],
        oldLine: i + 1,
      ));
      removed++;
      i++;
    }
    while (j < n) {
      diffLines.add(UnifiedDiffLine(
        kind: DiffLineKind.added,
        text: newLines[j],
        newLine: j + 1,
      ));
      added++;
      j++;
    }
  } else {
    var prefix = 0;
    while (prefix < oldLines.length &&
        prefix < newLines.length &&
        oldLines[prefix] == newLines[prefix]) {
      prefix++;
    }
    var suffix = 0;
    while (suffix < oldLines.length - prefix &&
        suffix < newLines.length - prefix &&
        oldLines[oldLines.length - 1 - suffix] ==
            newLines[newLines.length - 1 - suffix]) {
      suffix++;
    }
    for (var k = (prefix - 2).clamp(0, prefix); k < prefix; k++) {
      diffLines.add(UnifiedDiffLine(
        kind: DiffLineKind.context,
        text: oldLines[k],
        oldLine: k + 1,
        newLine: k + 1,
      ));
    }
    for (var k = prefix; k < oldLines.length - suffix; k++) {
      diffLines.add(UnifiedDiffLine(
        kind: DiffLineKind.removed,
        text: oldLines[k],
        oldLine: k + 1,
      ));
      removed++;
    }
    for (var k = prefix; k < newLines.length - suffix; k++) {
      diffLines.add(UnifiedDiffLine(
        kind: DiffLineKind.added,
        text: newLines[k],
        newLine: k + 1,
      ));
      added++;
    }
  }

  return ConfigDiffSummary(
    lines: diffLines,
    addedCount: added,
    removedCount: removed,
    proxyDelta: afterVal.proxyCount - beforeVal.proxyCount,
    groupDelta: afterVal.groupCount - beforeVal.groupCount,
    ruleDelta: afterVal.ruleCount - beforeVal.ruleCount,
    preservedUnknownKeys: preserved,
    droppedUnknownKeys: dropped,
  );
}

/// Lightweight zero-dependency YAML syntax highlighter used by the raw YAML
/// editor (avoids `code_forge` FP-020 instability).
TextSpan buildYamlHighlightedSpan({
  required String text,
  required TextStyle baseStyle,
  required Color keyColor,
  required Color stringColor,
  required Color commentColor,
  required Color numberColor,
  required Color markerColor,
  Set<int> errorLines = const {},
  Color? errorBgColor,
}) {
  final children = <TextSpan>[];
  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final lineNum = i + 1;
    final lineBg = errorLines.contains(lineNum) ? errorBgColor : null;
    final lineBase = lineBg != null ? baseStyle.copyWith(backgroundColor: lineBg) : baseStyle;

    final trimmed = line.trimLeft();
    if (trimmed.startsWith('#')) {
      children.add(TextSpan(text: line, style: lineBase.copyWith(color: commentColor)));
    } else {
      final keyMatch = RegExp(r'^(\s*(?:-\s+)?)([A-Za-z0-9_.\-/]+)(\s*:)(\s*)(.*)$').firstMatch(line);
      if (keyMatch != null) {
        final lead = keyMatch.group(1) ?? '';
        final key = keyMatch.group(2) ?? '';
        final colon = keyMatch.group(3) ?? '';
        final space = keyMatch.group(4) ?? '';
        final rest = keyMatch.group(5) ?? '';
        if (lead.isNotEmpty) {
          children.add(TextSpan(text: lead, style: lineBase.copyWith(color: markerColor)));
        }
        children.add(TextSpan(text: key, style: lineBase.copyWith(color: keyColor, fontWeight: FontWeight.w600)));
        children.add(TextSpan(text: '$colon$space', style: lineBase));
        children.add(_highlightYamlScalar(rest, lineBase, stringColor, numberColor, commentColor));
      } else if (trimmed.startsWith('- ')) {
        final dashIdx = line.indexOf('- ');
        children.add(TextSpan(text: line.substring(0, dashIdx + 2), style: lineBase.copyWith(color: markerColor)));
        children.add(_highlightYamlScalar(line.substring(dashIdx + 2), lineBase, stringColor, numberColor, commentColor));
      } else {
        children.add(TextSpan(text: line, style: lineBase));
      }
    }
    if (i < lines.length - 1) {
      children.add(TextSpan(text: '\n', style: lineBase));
    }
  }
  return TextSpan(style: baseStyle, children: children);
}

TextSpan _highlightYamlScalar(
  String value,
  TextStyle base,
  Color stringColor,
  Color numberColor,
  Color commentColor,
) {
  if (value.isEmpty) return TextSpan(text: '', style: base);
  final commentIdx = value.indexOf(' #');
  if (commentIdx >= 0) {
    final before = value.substring(0, commentIdx);
    final comment = value.substring(commentIdx);
    return TextSpan(
      children: [
        _highlightYamlScalar(before, base, stringColor, numberColor, commentColor),
        TextSpan(text: comment, style: base.copyWith(color: commentColor)),
      ],
    );
  }
  final t = value.trim();
  if ((t.startsWith('"') && t.endsWith('"')) ||
      (t.startsWith("'") && t.endsWith("'"))) {
    return TextSpan(text: value, style: base.copyWith(color: stringColor));
  }
  if (t == 'true' || t == 'false' || t == 'null' || t == '~' || RegExp(r'^-?\d+(\.\d+)?$').hasMatch(t)) {
    return TextSpan(text: value, style: base.copyWith(color: numberColor));
  }
  return TextSpan(text: value, style: base);
}
