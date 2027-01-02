import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:yaml/yaml.dart';

import '../emoji/emoji_asset_store.dart';
import '../emoji/region_registry.dart';
import 'log_redactor.dart';
import 'script_sandbox.dart';
import 'share_link_codec.dart';
import 'yaml_config_engine.dart';

enum SubStoreSourceKind {
  profile('已导入订阅'),
  inlineText('内联文本/URI/YAML'),
  localFile('本地文件');

  const SubStoreSourceKind(this.label);
  final String label;

  static SubStoreSourceKind fromName(String? raw) {
    for (final v in SubStoreSourceKind.values) {
      if (v.name == raw) return v;
    }
    return SubStoreSourceKind.profile;
  }
}

enum SubStoreConflictPolicy {
  prefixSource('加来源前缀'),
  suffixIndex('加序号后缀'),
  skipDuplicate('跳过重名节点');

  const SubStoreConflictPolicy(this.label);
  final String label;

  static SubStoreConflictPolicy fromName(String? raw) {
    for (final v in SubStoreConflictPolicy.values) {
      if (v.name == raw) return v;
    }
    return SubStoreConflictPolicy.suffixIndex;
  }
}

enum SubStoreOperatorType {
  filterKeyword('关键词过滤'),
  filterRegex('正则过滤'),
  filterRegion('地区筛选'),
  filterProtocol('协议筛选'),
  filterUseless('剔除提示/无效节点'),
  dedup('节点去重'),
  renameRegex('正则重命名'),
  renameDelete('正则删除'),
  renamePrefixSuffix('前缀/后缀'),
  renameFlag('旗帜标签增删'),
  renameTemplate('模板重命名'),
  sort('节点排序'),
  setProperty('批量属性设置'),
  script('安全脚本算子');

  const SubStoreOperatorType(this.label);
  final String label;

  static SubStoreOperatorType fromName(String? raw) {
    for (final v in SubStoreOperatorType.values) {
      if (v.name == raw) return v;
    }
    return SubStoreOperatorType.filterKeyword;
  }
}

enum SubStoreOutputFormat {
  clashYamlFull('完整 Mihomo YAML'),
  clashProxiesOnly('仅 proxies 片段'),
  uriList('URI 分享链接列表'),
  base64Uri('Base64 订阅'),
  json('JSON 节点数组');

  const SubStoreOutputFormat(this.label);
  final String label;

  static SubStoreOutputFormat fromName(String? raw) {
    for (final v in SubStoreOutputFormat.values) {
      if (v.name == raw) return v;
    }
    return SubStoreOutputFormat.clashYamlFull;
  }
}

@immutable
class SubStoreSource {
  const SubStoreSource({
    required this.id,
    required this.label,
    required this.kind,
    this.profileId = '',
    this.inlineText = '',
    this.localPath = '',
    this.enabled = true,
  });

  final String id;
  final String label;
  final SubStoreSourceKind kind;
  final String profileId;
  final String inlineText;
  final String localPath;
  final bool enabled;

  /// True when this source carries non-empty inline subscription content.
  bool get hasInlineText => inlineText.isNotEmpty;

  SubStoreSource copyWith({
    String? label,
    SubStoreSourceKind? kind,
    String? profileId,
    String? inlineText,
    String? localPath,
    bool? enabled,
  }) =>
      SubStoreSource(
        id: id,
        label: label ?? this.label,
        kind: kind ?? this.kind,
        profileId: profileId ?? this.profileId,
        inlineText: inlineText ?? this.inlineText,
        localPath: localPath ?? this.localPath,
        enabled: enabled ?? this.enabled,
      );

  /// Redacted serialization safe for logs, exports, backups, and sync.
  /// Never emits plaintext [inlineText].
  Map<String, dynamic> toJson() => toRedactedJson();

  Map<String, dynamic> toRedactedJson() => {
    'id': id,
    'label': label,
    'kind': kind.name,
    'profileId': profileId,
    'inlineText': '',
    'hasInlineText': hasInlineText,
    'localPath': localPath,
    'enabled': enabled,
  };

  /// Persistence serialization storing OS-sealed [inlineTextEnc] only.
  Map<String, dynamic> toPersistedJson({String inlineTextEnc = ''}) => {
    'id': id,
    'label': label,
    'kind': kind.name,
    'profileId': profileId,
    'inlineText': '',
    'hasInlineText': inlineTextEnc.isNotEmpty,
    if (inlineTextEnc.isNotEmpty) 'inlineTextEnc': inlineTextEnc,
    'localPath': localPath,
    'enabled': enabled,
  };

  factory SubStoreSource.fromJson(Map<String, dynamic> json) => SubStoreSource(
    id: (json['id'] as String?) ?? '',
    label: (json['label'] as String?) ?? '来源',
    kind: SubStoreSourceKind.fromName(json['kind'] as String?),
    profileId: (json['profileId'] as String?) ?? '',
    inlineText: (json['inlineText'] as String?) ?? '',
    localPath: (json['localPath'] as String?) ?? '',
    enabled: json['enabled'] != false,
  );
}

@immutable
class SubStoreOperatorConfig {
  const SubStoreOperatorConfig({
    required this.id,
    required this.type,
    this.enabled = true,
    this.params = const {},
  });

  final String id;
  final SubStoreOperatorType type;
  final bool enabled;
  final Map<String, dynamic> params;

  String get summary {
    switch (type) {
      case SubStoreOperatorType.filterKeyword:
        final mode = params['exclude'] == true ? '排除' : '保留';
        return '$mode关键词: ${params['keywords'] ?? ''}';
      case SubStoreOperatorType.filterRegex:
        final mode = params['exclude'] == true ? '排除' : '保留';
        return '$mode正则: ${params['pattern'] ?? ''}';
      case SubStoreOperatorType.filterRegion:
        final mode = params['exclude'] == true ? '排除' : '保留';
        return '$mode地区: ${params['regions'] ?? ''}';
      case SubStoreOperatorType.filterProtocol:
        final mode = params['exclude'] == true ? '排除' : '保留';
        return '$mode协议: ${params['protocols'] ?? ''}';
      case SubStoreOperatorType.filterUseless:
        return '过滤流量/到期/官网等提示节点';
      case SubStoreOperatorType.dedup:
        return '去重依据: ${params['key'] ?? 'serverPortType'} (${params['keep'] ?? 'first'})';
      case SubStoreOperatorType.renameRegex:
        return '替换 "${params['pattern'] ?? ''}" → "${params['replacement'] ?? ''}"';
      case SubStoreOperatorType.renameDelete:
        return '删除正则: ${params['pattern'] ?? ''}';
      case SubStoreOperatorType.renamePrefixSuffix:
        return '前缀 "${params['prefix'] ?? ''}" / 后缀 "${params['suffix'] ?? ''}"';
      case SubStoreOperatorType.renameFlag:
        return params['remove'] == true ? '移除旗帜 Emoji' : '前置地区旗帜（仅作显示）';
      case SubStoreOperatorType.renameTemplate:
        return '模板: ${params['template'] ?? '{flag} {region} {index:2} {name}'}';
      case SubStoreOperatorType.sort:
        return '排序: ${params['mode'] ?? 'nameAsc'}';
      case SubStoreOperatorType.setProperty:
        return '设置属性: ${params['key'] ?? 'udp'}=${params['value'] ?? true}';
      case SubStoreOperatorType.script:
        final trusted = ScriptSandbox.isTrustedHash(
          (params['script'] ?? '').toString(),
          (params['trustedSha256'] ?? '').toString(),
        );
        return trusted ? '已信任脚本算子' : '未信任脚本算子（已拦截）';
    }
  }

  SubStoreOperatorConfig copyWith({
    bool? enabled,
    Map<String, dynamic>? params,
  }) =>
      SubStoreOperatorConfig(
        id: id,
        type: type,
        enabled: enabled ?? this.enabled,
        params: params ?? this.params,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.name,
    'enabled': enabled,
    'params': params,
  };

  factory SubStoreOperatorConfig.fromJson(Map<String, dynamic> json) =>
      SubStoreOperatorConfig(
        id: (json['id'] as String?) ?? '',
        type: SubStoreOperatorType.fromName(json['type'] as String?),
        enabled: json['enabled'] != false,
        params: (json['params'] is Map)
            ? Map<String, dynamic>.from(json['params'] as Map)
            : const {},
      );
}

@immutable
class SubStoreRecipe {
  const SubStoreRecipe({
    required this.id,
    required this.name,
    this.sources = const [],
    this.operators = const [],
    this.conflictPolicy = SubStoreConflictPolicy.suffixIndex,
    this.outputFormat = SubStoreOutputFormat.clashYamlFull,
    this.updatedAt,
  });

  final String id;
  final String name;
  final List<SubStoreSource> sources;
  final List<SubStoreOperatorConfig> operators;
  final SubStoreConflictPolicy conflictPolicy;
  final SubStoreOutputFormat outputFormat;
  final DateTime? updatedAt;

  SubStoreRecipe copyWith({
    String? name,
    List<SubStoreSource>? sources,
    List<SubStoreOperatorConfig>? operators,
    SubStoreConflictPolicy? conflictPolicy,
    SubStoreOutputFormat? outputFormat,
    DateTime? updatedAt,
  }) =>
      SubStoreRecipe(
        id: id,
        name: name ?? this.name,
        sources: sources ?? this.sources,
        operators: operators ?? this.operators,
        conflictPolicy: conflictPolicy ?? this.conflictPolicy,
        outputFormat: outputFormat ?? this.outputFormat,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'sources': [for (final s in sources) s.toJson()],
    'operators': [for (final o in operators) o.toJson()],
    'conflictPolicy': conflictPolicy.name,
    'outputFormat': outputFormat.name,
    if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
  };

  factory SubStoreRecipe.fromJson(Map<String, dynamic> json) => SubStoreRecipe(
    id: (json['id'] as String?) ?? '',
    name: (json['name'] as String?) ?? '未命名组合',
    sources: (json['sources'] is List)
        ? [
            for (final s in json['sources'] as List)
              if (s is Map) SubStoreSource.fromJson(Map<String, dynamic>.from(s)),
          ]
        : const [],
    operators: (json['operators'] is List)
        ? [
            for (final o in json['operators'] as List)
              if (o is Map)
                SubStoreOperatorConfig.fromJson(Map<String, dynamic>.from(o)),
          ]
        : const [],
    conflictPolicy:
        SubStoreConflictPolicy.fromName(json['conflictPolicy'] as String?),
    outputFormat:
        SubStoreOutputFormat.fromName(json['outputFormat'] as String?),
    updatedAt: DateTime.tryParse((json['updatedAt'] as String?) ?? ''),
  );
}

@immutable
class SubStoreStepTrace {
  const SubStoreStepTrace({
    required this.label,
    required this.inputCount,
    required this.outputCount,
    required this.enabled,
    this.note = '',
    this.error = '',
    this.durationMs = 0,
  });

  final String label;
  final int inputCount;
  final int outputCount;
  final bool enabled;
  final String note;
  final String error;
  final int durationMs;
}

@immutable
class SubStorePipelineResult {
  const SubStorePipelineResult({
    required this.proxies,
    required this.traces,
    required this.outputText,
    required this.outputFormat,
    this.warnings = const [],
    this.rawInputCount = 0,
  });

  final List<Map<String, dynamic>> proxies;
  final List<SubStoreStepTrace> traces;
  final String outputText;
  final SubStoreOutputFormat outputFormat;
  final List<String> warnings;
  final int rawInputCount;
}

/// Optional remote Sub-Store API settings (OFF by default, zero hardcoded URLs).
@immutable
class RemoteSubStoreSettings {
  const RemoteSubStoreSettings({
    this.enabled = false,
    this.baseUrl = '',
    this.apiToken = '',
    this.timeoutSeconds = 12,
  });

  final bool enabled;
  final String baseUrl;
  final String apiToken;
  final int timeoutSeconds;

  /// True when a non-empty remote API token is configured in memory.
  bool get hasApiToken => apiToken.trim().isNotEmpty;

  RemoteSubStoreSettings copyWith({
    bool? enabled,
    String? baseUrl,
    String? apiToken,
    int? timeoutSeconds,
  }) =>
      RemoteSubStoreSettings(
        enabled: enabled ?? this.enabled,
        baseUrl: baseUrl ?? this.baseUrl,
        apiToken: apiToken ?? this.apiToken,
        timeoutSeconds: timeoutSeconds ?? this.timeoutSeconds,
      );

  /// Redacted serialization safe for logs, exports, backups, and sync.
  /// Never emits plaintext [apiToken].
  Map<String, dynamic> toJson() => toRedactedJson();

  Map<String, dynamic> toRedactedJson() => {
    'enabled': enabled,
    'baseUrl': baseUrl,
    'apiToken': '',
    'hasApiToken': hasApiToken,
    'timeoutSeconds': timeoutSeconds,
  };

  /// Persistence serialization storing OS-sealed [apiTokenEnc] only.
  Map<String, dynamic> toPersistedJson({String apiTokenEnc = ''}) => {
    'enabled': enabled,
    'baseUrl': baseUrl,
    'apiToken': '',
    'hasApiToken': apiTokenEnc.isNotEmpty,
    if (apiTokenEnc.isNotEmpty) 'apiTokenEnc': apiTokenEnc,
    'timeoutSeconds': timeoutSeconds,
  };

  factory RemoteSubStoreSettings.fromJson(Map<String, dynamic> json) =>
      RemoteSubStoreSettings(
        enabled: json['enabled'] == true,
        baseUrl: (json['baseUrl'] as String?) ?? '',
        apiToken: (json['apiToken'] as String?) ?? '',
        timeoutSeconds:
            (json['timeoutSeconds'] as num?)?.toInt().clamp(3, 60) ?? 12,
      );
}

/// Pure-Dart local Sub-Store equivalent engine:
/// - Multi-source merge (subscriptions, local YAML, Base64/URI share links)
/// - Full operator pipeline: filter (keyword/regex/region/protocol/useless),
///   dedup, rename (regex/delete/prefix-suffix/flag/template), sort,
///   set-property, guarded JS-subset script
/// - Format conversion: full Mihomo YAML, proxies snippet, URI list, Base64, JSON
/// - Zero external Node.js bundle bloat, zero network leaks, zero fabricated data.
class SubStoreEngine {
  const SubStoreEngine._();

  static final RegExp defaultUselessPattern = RegExp(
    r'(剩余流量|距离下次重置|套餐到期|到期时间|过期时间|官方网址|官网|最新域名|失联|公告|客服|群组|频道|expire|traffic|reset|website|telegram)',
    caseSensitive: false,
  );

  /// Parses proxies from YAML (`proxies: [...]`), raw URI list, or Base64 URI list.
  static ({List<Map<String, dynamic>> proxies, List<String> warnings})
      parseSourceText(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      return (proxies: const [], warnings: const ['来源内容为空']);
    }

    // Try YAML first if it looks like YAML
    if (trimmed.contains('proxies:') || trimmed.contains('- name:')) {
      try {
        final node = safeLoadYamlNode(trimmed);
        if (node is YamlMap && node['proxies'] is YamlList) {
          final list = normalizeYamlValue(node['proxies']) as List;
          return (
            proxies: [
              for (final item in list)
                if (item is Map) Map<String, dynamic>.from(item),
            ],
            warnings: const [],
          );
        }
        if (node is YamlList) {
          final list = normalizeYamlValue(node) as List;
          return (
            proxies: [
              for (final item in list)
                if (item is Map) Map<String, dynamic>.from(item),
            ],
            warnings: const [],
          );
        }
      } catch (e) {
        // Fall through to share-link decoder before giving up
        if (!ShareLinkCodec.looksLikeShareLinks(trimmed)) {
          return (proxies: const [], warnings: ['YAML 解析失败：$e']);
        }
      }
    }

    final decoded = ShareLinkCodec.decodeText(trimmed);
    return (proxies: decoded.proxies, warnings: decoded.errors);
  }

  /// Executes a complete [SubStoreRecipe] across resolved source texts.
  static SubStorePipelineResult runRecipe({
    required SubStoreRecipe recipe,
    required Map<String, String> resolvedSourceTexts,
    RegionRegistry? regions,
  }) {
    final registry = regions ?? EmojiAssetStore.instance.regions;
    final warnings = <String>[];
    final traces = <SubStoreStepTrace>[];
    final merged = <Map<String, dynamic>>[];
    final usedNames = <String>{};

    // Stage 1: Merge all enabled sources
    for (final src in recipe.sources) {
      if (!src.enabled) continue;
      final text = resolvedSourceTexts[src.id] ?? '';
      final parsed = parseSourceText(text);
      if (parsed.warnings.isNotEmpty) {
        warnings.addAll(parsed.warnings.map((w) => '[${src.label}] $w'));
      }
      var added = 0;
      for (final raw in parsed.proxies) {
        final p = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
        var name = (p['name'] ?? '').toString().trim();
        if (name.isEmpty) {
          name = '${p['type'] ?? 'node'}-${p['server'] ?? ''}:${p['port'] ?? ''}';
        }
        if (recipe.conflictPolicy == SubStoreConflictPolicy.prefixSource &&
            src.label.trim().isNotEmpty) {
          name = '[${src.label.trim()}] $name';
        }
        if (usedNames.contains(name)) {
          switch (recipe.conflictPolicy) {
            case SubStoreConflictPolicy.skipDuplicate:
              continue;
            case SubStoreConflictPolicy.prefixSource:
            case SubStoreConflictPolicy.suffixIndex:
              var idx = 2;
              var candidate = '$name #$idx';
              while (usedNames.contains(candidate)) {
                idx++;
                candidate = '$name #$idx';
              }
              name = candidate;
          }
        }
        usedNames.add(name);
        p['name'] = name;
        merged.add(p);
        added++;
      }
      traces.add(
        SubStoreStepTrace(
          label: '合并来源: ${src.label}',
          inputCount: parsed.proxies.length,
          outputCount: added,
          enabled: true,
          note: added < parsed.proxies.length
              ? '跳过重名 ${parsed.proxies.length - added} 个'
              : '已合并',
        ),
      );
    }

    final rawInputCount = merged.length;
    var current = merged;

    // Stage 2: Execute ordered operators
    for (final op in recipe.operators) {
      if (!op.enabled) {
        traces.add(
          SubStoreStepTrace(
            label: op.type.label,
            inputCount: current.length,
            outputCount: current.length,
            enabled: false,
            note: '已跳过（禁用）',
          ),
        );
        continue;
      }
      final sw = Stopwatch()..start();
      final before = current.length;
      try {
        final step = _applyOperator(op, current, registry);
        current = step.proxies;
        sw.stop();
        if (step.error.isNotEmpty) warnings.add('[${op.type.label}] ${step.error}');
        traces.add(
          SubStoreStepTrace(
            label: op.type.label,
            inputCount: before,
            outputCount: current.length,
            enabled: true,
            note: step.note,
            error: step.error,
            durationMs: sw.elapsedMilliseconds,
          ),
        );
      } catch (e) {
        sw.stop();
        warnings.add('[${op.type.label}] $e');
        traces.add(
          SubStoreStepTrace(
            label: op.type.label,
            inputCount: before,
            outputCount: before,
            enabled: true,
            error: e.toString(),
            durationMs: sw.elapsedMilliseconds,
          ),
        );
      }
    }

    final outputText = formatOutput(
      proxies: current,
      format: recipe.outputFormat,
      profileName: recipe.name,
    );

    return SubStorePipelineResult(
      proxies: current,
      traces: traces,
      outputText: outputText,
      outputFormat: recipe.outputFormat,
      warnings: warnings,
      rawInputCount: rawInputCount,
    );
  }

  static const int maxRegexPatternLength = 256;

  static RegExp _compileSafeRegex(
    String pattern, {
    bool caseSensitive = false,
  }) {
    if (pattern.length > maxRegexPatternLength) {
      throw FormatException('正则表达式长度超过安全上限 ($maxRegexPatternLength 字符)');
    }
    return RegExp(pattern, caseSensitive: caseSensitive);
  }

  static ({List<Map<String, dynamic>> proxies, String note, String error})
      _applyOperator(
    SubStoreOperatorConfig op,
    List<Map<String, dynamic>> input,
    RegionRegistry registry,
  ) {
    final p = op.params;
    switch (op.type) {
      case SubStoreOperatorType.filterKeyword:
        final raw = (p['keywords'] ?? '').toString();
        final keywords = raw
            .split(RegExp(r'[,;\n]+'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
        if (keywords.isEmpty) {
          return (proxies: input, note: '未填写关键词，保持不变', error: '');
        }
        final exclude = p['exclude'] == true;
        final caseSensitive = p['caseSensitive'] == true;
        final matchAll = p['matchAll'] == true;
        final out = input.where((node) {
          final name = (node['name'] ?? '').toString();
          final hay = caseSensitive ? name : name.toLowerCase();
          final hit = matchAll
              ? keywords.every((k) => hay.contains(caseSensitive ? k : k.toLowerCase()))
              : keywords.any((k) => hay.contains(caseSensitive ? k : k.toLowerCase()));
          return exclude ? !hit : hit;
        }).toList();
        return (
          proxies: out,
          note: '${exclude ? "排除" : "保留"} ${input.length - out.length} / ${out.length}',
          error: '',
        );

      case SubStoreOperatorType.filterRegex:
        final pat = (p['pattern'] ?? '').toString();
        if (pat.isEmpty) return (proxies: input, note: '正则为空', error: '');
        final re = _compileSafeRegex(pat, caseSensitive: p['caseSensitive'] == true);
        final exclude = p['exclude'] == true;
        final out = input.where((node) {
          final hit = re.hasMatch((node['name'] ?? '').toString());
          return exclude ? !hit : hit;
        }).toList();
        return (proxies: out, note: '剩余 ${out.length} 个', error: '');

      case SubStoreOperatorType.filterRegion:
        final raw = (p['regions'] ?? '').toString();
        final codes = raw
            .split(RegExp(r'[,;\s]+'))
            .map((e) => e.trim().toUpperCase())
            .where((e) => e.isNotEmpty)
            .toSet();
        if (codes.isEmpty) return (proxies: input, note: '未指定地区', error: '');
        final exclude = p['exclude'] == true;
        final out = input.where((node) {
          final detected = registry.detectFromNodeName((node['name'] ?? '').toString());
          final code = detected?.code.toUpperCase() ?? 'XX';
          final hit = codes.contains(code);
          return exclude ? !hit : hit;
        }).toList();
        return (proxies: out, note: '匹配地区 ${codes.join("/")}', error: '');

      case SubStoreOperatorType.filterProtocol:
        final raw = (p['protocols'] ?? '').toString();
        final protos = raw
            .split(RegExp(r'[,;\s]+'))
            .map((e) => e.trim().toLowerCase())
            .where((e) => e.isNotEmpty)
            .toSet();
        if (protos.isEmpty) return (proxies: input, note: '未指定协议', error: '');
        final exclude = p['exclude'] == true;
        final out = input.where((node) {
          final type = (node['type'] ?? '').toString().toLowerCase();
          final hit = protos.contains(type);
          return exclude ? !hit : hit;
        }).toList();
        return (proxies: out, note: '协议筛选 ${protos.join("/")}', error: '');

      case SubStoreOperatorType.filterUseless:
        final customPat = (p['pattern'] ?? '').toString().trim();
        final re = customPat.isNotEmpty
            ? _compileSafeRegex(customPat, caseSensitive: false)
            : defaultUselessPattern;
        final out = input
            .where((node) => !re.hasMatch((node['name'] ?? '').toString()))
            .toList();
        return (
          proxies: out,
          note: '剔除 ${input.length - out.length} 个提示/无效节点',
          error: '',
        );

      case SubStoreOperatorType.dedup:
        final keyMode = (p['key'] ?? 'serverPortType').toString();
        final keepLast = (p['keep'] ?? 'first').toString() == 'last';
        String keyOf(Map<String, dynamic> node) {
          switch (keyMode) {
            case 'name':
              return (node['name'] ?? '').toString().trim().toLowerCase();
            case 'serverPortCredential':
              return [
                (node['type'] ?? '').toString().toLowerCase(),
                (node['server'] ?? '').toString().toLowerCase(),
                (node['port'] ?? '').toString(),
                sha256Hex('${node['uuid'] ?? ''}|${node['password'] ?? ''}|${node['cipher'] ?? ''}'),
              ].join(':');
            default:
              return [
                (node['type'] ?? '').toString().toLowerCase(),
                (node['server'] ?? '').toString().toLowerCase(),
                (node['port'] ?? '').toString(),
              ].join(':');
          }
        }

        final seen = <String, Map<String, dynamic>>{};
        final order = <String>[];
        for (final node in input) {
          final k = keyOf(node);
          if (!seen.containsKey(k)) {
            seen[k] = node;
            order.add(k);
          } else if (keepLast) {
            seen[k] = node;
          }
        }
        final out = [for (final k in order) seen[k]!];
        return (
          proxies: out,
          note: '去重移除 ${input.length - out.length} 个重复节点',
          error: '',
        );

      case SubStoreOperatorType.renameRegex:
        final pat = (p['pattern'] ?? '').toString();
        final rep = (p['replacement'] ?? '').toString();
        if (pat.isEmpty) return (proxies: input, note: '正则为空', error: '');
        final re = _compileSafeRegex(pat, caseSensitive: p['caseSensitive'] == true);
        final out = [
          for (final n in input)
            {
              ...n,
              'name': (n['name'] ?? '').toString().replaceAll(re, rep).trim(),
            },
        ];
        return (proxies: out, note: '已应用正则重命名', error: '');

      case SubStoreOperatorType.renameDelete:
        final pat = (p['pattern'] ?? '').toString();
        if (pat.isEmpty) return (proxies: input, note: '正则为空', error: '');
        final re = _compileSafeRegex(pat, caseSensitive: p['caseSensitive'] == true);
        final out = [
          for (final n in input)
            {
              ...n,
              'name': (n['name'] ?? '').toString().replaceAll(re, '').trim(),
            },
        ];
        return (proxies: out, note: '已清理匹配文本', error: '');

      case SubStoreOperatorType.renamePrefixSuffix:
        final prefix = (p['prefix'] ?? '').toString();
        final suffix = (p['suffix'] ?? '').toString();
        final out = [
          for (final n in input)
            {
              ...n,
              'name': '$prefix${n['name'] ?? ''}$suffix',
            },
        ];
        return (proxies: out, note: '已添加前/后缀', error: '');

      case SubStoreOperatorType.renameFlag:
        final remove = p['remove'] == true;
        final out = <Map<String, dynamic>>[];
        for (final n in input) {
          var name = (n['name'] ?? '').toString();
          if (remove) {
            name = _stripFlagEmojis(name).trim();
          } else {
            final clean = _stripFlagEmojis(name).trim();
            final region = registry.detectFromNodeName(name);
            if (region != null && region.code.length == 2 && region.iso) {
              name = '${_flagEmojiForIso(region.code)} $clean';
            } else {
              name = clean;
            }
          }
          out.add({...n, 'name': name});
        }
        return (
          proxies: out,
          note: remove ? '已移除名称旗帜' : '已前置名称旗帜（仅作显示，不代表实测出口）',
          error: '',
        );

      case SubStoreOperatorType.renameTemplate:
        final template = (p['template'] ?? '{flag} {region} {index:2} {name}').toString();
        final out = <Map<String, dynamic>>[];
        for (var i = 0; i < input.length; i++) {
          final n = input[i];
          final origName = (n['name'] ?? '').toString();
          final region = registry.detectFromNodeName(origName);
          final code = region?.code ?? 'XX';
          final flag = (region != null && region.iso) ? _flagEmojiForIso(code) : '';
          var formatted = template
              .replaceAll('{name}', _stripFlagEmojis(origName).trim())
              .replaceAll('{region}', code)
              .replaceAll('{regionName}', region?.zhCn ?? '未知')
              .replaceAll('{flag}', flag)
              .replaceAll('{type}', (n['type'] ?? '').toString().toUpperCase())
              .replaceAll('{server}', (n['server'] ?? '').toString())
              .replaceAll('{port}', (n['port'] ?? '').toString());
          formatted = formatted.replaceAllMapped(
            RegExp(r'\{index(?::(\d+))?\}'),
            (m) {
              final width = int.tryParse(m.group(1) ?? '') ?? 1;
              return (i + 1).toString().padLeft(width, '0');
            },
          );
          formatted = formatted.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
          out.add({...n, 'name': formatted});
        }
        return (proxies: out, note: '模板重命名完成', error: '');

      case SubStoreOperatorType.sort:
        final mode = (p['mode'] ?? 'nameAsc').toString();
        final out = List<Map<String, dynamic>>.from(input);
        switch (mode) {
          case 'nameDesc':
            out.sort((a, b) => (b['name'] ?? '').toString().toLowerCase().compareTo((a['name'] ?? '').toString().toLowerCase()));
          case 'protocol':
            out.sort((a, b) {
              final t = (a['type'] ?? '').toString().compareTo((b['type'] ?? '').toString());
              return t != 0 ? t : (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString());
            });
          case 'regionOrder':
            final orderList = ((p['regionOrder'] ?? 'HK,TW,MO,JP,SG,US,GB,DE').toString())
                .split(RegExp(r'[,;\s]+'))
                .map((e) => e.trim().toUpperCase())
                .where((e) => e.isNotEmpty)
                .toList();
            int rankOf(Map<String, dynamic> n) {
              final code = registry.detectFromNodeName((n['name'] ?? '').toString())?.code.toUpperCase() ?? 'XX';
              final idx = orderList.indexOf(code);
              return idx >= 0 ? idx : orderList.length + 1;
            }
            out.sort((a, b) {
              final d = rankOf(a).compareTo(rankOf(b));
              return d != 0 ? d : (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString());
            });
          case 'regexPriority':
            final pats = ((p['patterns'] ?? '').toString())
                .split('\n')
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .map((e) => _compileSafeRegex(e, caseSensitive: false))
                .toList();
            int rankOf(Map<String, dynamic> n) {
              final name = (n['name'] ?? '').toString();
              for (var i = 0; i < pats.length; i++) {
                if (pats[i].hasMatch(name)) return i;
              }
              return pats.length + 1;
            }
            out.sort((a, b) => rankOf(a).compareTo(rankOf(b)));
          case 'reverse':
            final rev = out.reversed.toList();
            return (proxies: rev, note: '已倒序排列', error: '');
          default:
            out.sort((a, b) => (a['name'] ?? '').toString().toLowerCase().compareTo((b['name'] ?? '').toString().toLowerCase()));
        }
        return (proxies: out, note: '排序模式：$mode', error: '');

      case SubStoreOperatorType.setProperty:
        final key = (p['key'] ?? '').toString().trim();
        if (key.isEmpty) return (proxies: input, note: '未指定属性名', error: '');
        final val = p['value'];
        final out = [
          for (final n in input) {...n, key: val},
        ];
        return (proxies: out, note: '批量设置 $key=$val', error: '');

      case SubStoreOperatorType.script:
        final script = (p['script'] ?? '').toString();
        final trusted = (p['trustedSha256'] ?? '').toString();
        final res = ScriptSandbox.runProxyOperator(
          script: script,
          trustedSha256: trusted,
          inputProxies: input,
        );
        if (!res.success || res.outputProxies == null) {
          return (proxies: input, note: res.blocked ? '已拦截' : '失败', error: res.error);
        }
        return (proxies: res.outputProxies!, note: '脚本算子成功', error: '');
    }
  }

  static String formatOutput({
    required List<Map<String, dynamic>> proxies,
    required SubStoreOutputFormat format,
    String profileName = 'Sub-Store',
  }) {
    switch (format) {
      case SubStoreOutputFormat.clashProxiesOnly:
        return LosslessYamlConfigEditor.encodeYamlDocument({'proxies': proxies});
      case SubStoreOutputFormat.clashYamlFull:
        final names = [for (final p in proxies) (p['name'] ?? '').toString()];
        return LosslessYamlConfigEditor.encodeYamlDocument({
          'mixed-port': 7890,
          'allow-lan': false,
          'mode': 'rule',
          'log-level': 'info',
          'proxies': proxies,
          'proxy-groups': [
            {
              'name': '节点选择',
              'type': 'select',
              'proxies': [...names, 'DIRECT'],
            },
          ],
          'rules': ['MATCH,节点选择'],
        });
      case SubStoreOutputFormat.uriList:
        return proxies
            .map(ShareLinkCodec.encodeProxy)
            .where((l) => l.isNotEmpty)
            .join('\n');
      case SubStoreOutputFormat.base64Uri:
        final uris = proxies
            .map(ShareLinkCodec.encodeProxy)
            .where((l) => l.isNotEmpty)
            .join('\n');
        return base64Encode(utf8.encode(uris));
      case SubStoreOutputFormat.json:
        return const JsonEncoder.withIndent('  ').convert(proxies);
    }
  }

  static String _flagEmojiForIso(String iso2) {
    final up = iso2.toUpperCase();
    if (up.length != 2) return '';
    return String.fromCharCodes([
      0x1F1E6 + (up.codeUnitAt(0) - 0x41),
      0x1F1E6 + (up.codeUnitAt(1) - 0x41),
    ]);
  }

  static String _stripFlagEmojis(String text) {
    final runes = text.runes.toList();
    final out = <int>[];
    for (var i = 0; i < runes.length; i++) {
      final r = runes[i];
      if (r == 0xFE0F || r == 0xFE0E) continue;
      if (r >= 0x1F1E6 && r <= 0x1F1FF) continue;
      if (r == 0x1F3F4) {
        // Skip tag flag sequence up to E007F if present
        var j = i + 1;
        while (j < runes.length && runes[j] >= 0xE0020 && runes[j] <= 0xE007E) {
          j++;
        }
        if (j < runes.length && runes[j] == 0xE007F) {
          i = j;
          continue;
        }
      }
      out.add(r);
    }
    return String.fromCharCodes(out);
  }
}

/// Optional client for a user-supplied remote Sub-Store API endpoint.
/// Strictly disabled by default and never pre-configured with any third-party host.
class RemoteSubStoreClient {
  const RemoteSubStoreClient._();

  static const int maxResponseBytes = 20 * 1024 * 1024; // 20 MiB

  static bool _isLoopbackHost(String host) {
    final h = host.trim().toLowerCase().replaceAll('[', '').replaceAll(']', '');
    return h == '127.0.0.1' || h == 'localhost' || h == '::1';
  }

  static Future<String> fetchEndpointText({
    required RemoteSubStoreSettings settings,
    required String relativePath,
  }) async {
    if (!settings.enabled) {
      throw StateError('远端 Sub-Store 接口未启用');
    }
    final cleanRel = relativePath.trim();
    if (cleanRel.contains('://') ||
        RegExp(r'[\r\n\u0000]').hasMatch(cleanRel) ||
        cleanRel.split('/').any((seg) => seg == '..')) {
      throw const FormatException('远端 Sub-Store 相对路径无效');
    }
    final base = settings.baseUrl.trim().replaceAll(RegExp(r'/$'), '');
    if (RegExp(r'[\r\n\u0000]').hasMatch(base)) {
      throw const FormatException('远端 Sub-Store URL 包含非法控制字符');
    }
    final uri = Uri.tryParse('$base/${cleanRel.replaceAll(RegExp(r'^/'), '')}');
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const FormatException('远端 Sub-Store URL 格式无效');
    }
    if (uri.userInfo.isNotEmpty) {
      throw const FormatException('远端 Sub-Store URL 不允许包含内嵌凭据');
    }
    final isHttps = uri.isScheme('https');
    final isLocalHttp = uri.isScheme('http') && _isLoopbackHost(uri.host);
    if (!isHttps && !isLocalHttp) {
      throw const FormatException('远端 Sub-Store 必须使用 HTTPS（仅本地回环地址允许 HTTP）');
    }

    final timeout = Duration(seconds: settings.timeoutSeconds);
    final deadline = DateTime.now().add(timeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      return left.isNegative ? Duration.zero : left;
    }

    final client = HttpClient()..connectionTimeout = timeout;
    final token = settings.apiToken.trim();
    final extraSecrets = <String>[
      if (token.isNotEmpty) token,
      if (base.isNotEmpty) base,
    ];
    try {
      final req = await client.getUrl(uri).timeout(remaining());
      req.followRedirects = false;
      if (token.isNotEmpty) {
        req.headers.set('Authorization', 'Bearer $token');
      }
      final resp = await req.close().timeout(remaining());
      if (resp.statusCode >= 300 && resp.statusCode < 400) {
        await resp.drain<void>();
        throw HttpException('已拦截远端 Sub-Store 重定向响应 (HTTP ${resp.statusCode})');
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.drain<void>();
        throw HttpException('HTTP ${resp.statusCode}');
      }
      if (resp.contentLength > maxResponseBytes) {
        await resp.drain<void>();
        throw const FormatException('远端 Sub-Store 响应超过大小上限 (20 MB)');
      }
      final bytes = <int>[];
      await for (final chunk in resp.timeout(remaining())) {
        bytes.addAll(chunk);
        if (bytes.length > maxResponseBytes) {
          throw const FormatException('远端 Sub-Store 响应超过大小上限 (20 MB)');
        }
        if (remaining() == Duration.zero) {
          throw const FormatException('远端 Sub-Store 响应读取超时');
        }
      }
      return utf8.decode(bytes);
    } on FormatException catch (e) {
      throw FormatException(
        LogRedactor.sanitizeError(e.message, extraSecrets: extraSecrets),
      );
    } on HttpException catch (e) {
      throw HttpException(
        LogRedactor.sanitizeError(e.message, extraSecrets: extraSecrets),
      );
    } catch (e) {
      throw HttpException(
        LogRedactor.sanitizeError(e, extraSecrets: extraSecrets),
      );
    } finally {
      client.close(force: true);
    }
  }
}
