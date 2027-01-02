import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:yaml/yaml.dart';

import 'log_redactor.dart';
import 'yaml_config_engine.dart';

/// Status of a read-only redacted YAML preview operation (contractVersion = 1).
enum YamlPreviewStatus {
  ready,
  empty,
  parseError,
  tooLarge,
}

/// Single line inside a [YamlRedactedPreview] mapped back to its 1-based
/// line number in the source YAML document.
@immutable
class YamlRedactedLine {
  const YamlRedactedLine({
    required this.previewLine,
    required this.sourceLine,
    required this.text,
    this.redactedCount = 0,
  });

  /// 1-based line number in [YamlRedactedPreview.redactedYaml].
  final int previewLine;

  /// 1-based line number in the original source YAML.
  final int sourceLine;

  /// Redacted line content (never contains raw credentials).
  final String text;

  /// Number of sensitive spans redacted on this line.
  final int redactedCount;

  Map<String, dynamic> toJson() => {
    'previewLine': previewLine,
    'sourceLine': sourceLine,
    'text': text,
    'redactedCount': redactedCount,
  };
}

/// Complete, read-only, AST-backed redacted YAML preview result.
///
/// SECURITY GUARANTEES:
/// - When [canPreview] is `false` (empty, oversized, invalid YAML, alias bomb,
///   NUL byte, non-map root), [redactedYaml] is ALWAYS `''`, [lines] is empty,
///   and [errorMessage] NEVER includes raw YAML text or credential snippets.
/// - Never logs input YAML or credentials.
/// - Preserves 1:1 line-number alignment (`previewLine -> sourceLine`) across
///   block, flow/inline, nested, and multiline scalars as well as comments.
@immutable
class YamlRedactedPreview {
  const YamlRedactedPreview({
    required this.canPreview,
    required this.status,
    required this.redactedYaml,
    required this.lines,
    this.redactedSpanCount = 0,
    this.redactedCategories = const {},
    this.errorMessage = '',
  });

  final bool canPreview;
  final YamlPreviewStatus status;
  final String redactedYaml;
  final List<YamlRedactedLine> lines;
  final int redactedSpanCount;
  final Set<String> redactedCategories;
  final String errorMessage;

  /// Convenience mapping from 1-based preview line to 1-based source line.
  Map<int, int> get lineMap => {
    for (final line in lines) line.previewLine: line.sourceLine,
  };

  Map<String, dynamic> toJson() => {
    'canPreview': canPreview,
    'status': status.name,
    'redactedYaml': redactedYaml,
    'lines': [for (final l in lines) l.toJson()],
    'lineMap': {for (final l in lines) '${l.previewLine}': l.sourceLine},
    'redactedSpanCount': redactedSpanCount,
    'redactedCategories': (redactedCategories.toList()..sort()),
    'errorMessage': errorMessage,
  };
}

const String _kRedactedToken = '[REDACTED]';

final Set<String> _sensitiveKeys = {
  'secret',
  'password',
  'passwd',
  'pass',
  'uuid',
  'token',
  'access-token',
  'refresh-token',
  'id-token',
  'api-key',
  'apikey',
  'x-api-key',
  'auth',
  'auth-str',
  'authentication',
  'authorization',
  'proxy-authorization',
  'cookie',
  'set-cookie',
  'psk',
  'pre-shared-key',
  'preshared-key',
  'private-key',
  'client-key',
  'public-key',
  'short-id',
  'seed',
  'salt',
  'obfs-password',
  'salamander',
  'credential',
  'credentials',
  'user',
  'username',
  'client-id',
  'proxy-id',
  'key',
  'key-path',
  'private-key-path',
  'client-key-path',
  'session-key',
  'signature',
  'sig',
};

final Set<String> _urlKeys = {
  'url',
  'sub-url',
  'subscription-url',
  'external-ui-url',
  'external-doh-server',
  'geox-url',
  'geoip',
  'geosite',
  'mmdb',
  'asn',
};

final Set<String> _headerContainerKeys = {
  'header',
  'headers',
  'extra-headers',
  'request-headers',
};

final Set<String> _authContainerKeys = {
  'authentication',
};

final RegExp _proxyUriSchemeRe = RegExp(
  r'\b(ss|ssr|vmess|vless|trojan|hysteria2?|hy2|tuic|socks5?h?|wg|wireguard|anytls|snell)://([^\s"' "'" r'<>`,}\]]+)',
  caseSensitive: false,
);

final RegExp _httpUrlRe = RegExp(
  r'\b(https?|wss?|ftp|h3|tls|quic)://([^\s"' "'" r'<>`,}\]]+)',
  caseSensitive: false,
);

final RegExp _inlineAuthHeaderRe = RegExp(
  r'\b(Bearer|Basic)\s+([A-Za-z0-9._~+/=-]{6,})',
  caseSensitive: false,
);

class _ReplacementSpan {
  const _ReplacementSpan({
    required this.start,
    required this.end,
    required this.replacement,
    required this.category,
  });

  final int start;
  final int end;
  final String replacement;
  final String category;
}

/// Builds a complete, read-only, line-preserving redacted preview for [rawYaml].
///
/// Covers:
/// - Block, flow/inline, nested, and multiline scalars (`|`, `>`, quoted);
/// - Top-level and listener `authentication`, `secret`, keys, and certs;
/// - Proxy credentials (`password`, `uuid`, `psk`, `private-key`, `public-key`,
///   `short-id`, `obfs-password`, `auth-str`, `username`, etc.);
/// - Subscription & provider URLs (including `geox-url`, `proxy-providers`,
///   `rule-providers`, `health-check.url`, and inline URI schemes);
/// - HTTP request headers (`headers`, `header`, `Authorization`, `Cookie`,
///   `X-Api-Key`, tokens, custom auth headers);
/// - Full-line and inline YAML comments (masked entirely to `# [REDACTED]`).
YamlRedactedPreview buildRedactedYamlPreview(
  String rawYaml, {
  int maxChars = 2 * 1024 * 1024,
}) {
  final normalized = rawYaml.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (normalized.trim().isEmpty) {
    return const YamlRedactedPreview(
      canPreview: false,
      status: YamlPreviewStatus.empty,
      redactedYaml: '',
      lines: [],
      errorMessage: 'YAML 内容为空，无法生成预览',
    );
  }
  if (normalized.length > maxChars) {
    return YamlRedactedPreview(
      canPreview: false,
      status: YamlPreviewStatus.tooLarge,
      redactedYaml: '',
      lines: const [],
      errorMessage: 'YAML 体积超过预览上限（${maxChars ~/ (1024 * 1024)} MB），已拒绝返回原文',
    );
  }

  final YamlNode root;
  try {
    root = safeLoadYamlNode(normalized, maxChars: maxChars);
  } on YamlException catch (e) {
    // NEVER include e.span?.text (could contain raw credentials!).
    final line = (e.span?.start.line ?? 0) + 1;
    final col = (e.span?.start.column ?? 0) + 1;
    return YamlRedactedPreview(
      canPreview: false,
      status: YamlPreviewStatus.parseError,
      redactedYaml: '',
      lines: const [],
      errorMessage: 'YAML 解析失败（第 $line 行第 $col 列），已阻止返回原文',
    );
  } on FormatException catch (e) {
    return YamlRedactedPreview(
      canPreview: false,
      status: YamlPreviewStatus.parseError,
      redactedYaml: '',
      lines: const [],
      errorMessage: 'YAML 校验未通过：${LogRedactor.sanitizeError(e.message)}（已阻止返回原文）',
    );
  } catch (_) {
    return const YamlRedactedPreview(
      canPreview: false,
      status: YamlPreviewStatus.parseError,
      redactedYaml: '',
      lines: [],
      errorMessage: 'YAML 解析失败，已阻止返回原文',
    );
  }

  if (root is! YamlMap) {
    return const YamlRedactedPreview(
      canPreview: false,
      status: YamlPreviewStatus.parseError,
      redactedYaml: '',
      lines: [],
      errorMessage: 'YAML 根节点必须是键值映射，已阻止返回原文',
    );
  }

  final spans = <_ReplacementSpan>[];
  _collectNodeSpans(
    normalized,
    root,
    parentKey: '',
    inHeaders: false,
    inAuthList: false,
    inProviderOrUrlSection: false,
    inSensitiveSubtree: false,
    spans: spans,
  );
  _collectCommentSpans(normalized, spans);

  // Sort spans left-to-right; keep the earliest/widest non-overlapping span.
  spans.sort((a, b) {
    final cmp = a.start.compareTo(b.start);
    if (cmp != 0) return cmp;
    return b.end.compareTo(a.end);
  });
  final merged = <_ReplacementSpan>[];
  var cursorEnd = -1;
  final categories = <String>{};
  for (final s in spans) {
    if (s.start < 0 || s.end > normalized.length || s.start >= s.end) continue;
    if (s.start < cursorEnd) continue;
    merged.add(s);
    categories.add(s.category);
    cursorEnd = s.end;
  }

  // Apply replacements while tracking exact 1:1 line counts.
  final buf = StringBuffer();
  final redactedCountByLine = <int, int>{};
  var pos = 0;
  var currentLine = 1;

  void advancePlain(String segment) {
    buf.write(segment);
    for (var i = 0; i < segment.length; i++) {
      if (segment.codeUnitAt(i) == 10) currentLine++;
    }
  }

  for (final s in merged) {
    if (s.start > pos) {
      advancePlain(normalized.substring(pos, s.start));
    }
    final originalSeg = normalized.substring(s.start, s.end);
    final lineBreaks = '\n'.allMatches(originalSeg).length;
    final replacement = _fitReplacementLineCount(s.replacement, lineBreaks);
    buf.write(replacement);
    for (var l = currentLine; l <= currentLine + lineBreaks; l++) {
      redactedCountByLine[l] = (redactedCountByLine[l] ?? 0) + 1;
    }
    currentLine += lineBreaks;
    pos = s.end;
  }
  if (pos < normalized.length) {
    advancePlain(normalized.substring(pos));
  }

  final redactedText = buf.toString();
  final splitLines = const LineSplitter().convert(redactedText);
  final lineEntries = <YamlRedactedLine>[
    for (var i = 0; i < splitLines.length; i++)
      YamlRedactedLine(
        previewLine: i + 1,
        sourceLine: i + 1,
        text: splitLines[i],
        redactedCount: redactedCountByLine[i + 1] ?? 0,
      ),
  ];

  return YamlRedactedPreview(
    canPreview: true,
    status: YamlPreviewStatus.ready,
    redactedYaml: redactedText,
    lines: lineEntries,
    redactedSpanCount: merged.length,
    redactedCategories: categories,
  );
}

String _normalizeKey(String raw) =>
    raw.trim().toLowerCase().replaceAll('_', '-');

bool _isSensitiveKey(String key) {
  if (_sensitiveKeys.contains(key)) return true;
  if (key.endsWith('-secret') ||
      key.endsWith('-password') ||
      key.endsWith('-passwd') ||
      key.endsWith('-token') ||
      key.endsWith('-api-key') ||
      key.endsWith('-private-key') ||
      key.endsWith('-client-key') ||
      key.endsWith('-psk') ||
      key.endsWith('-cookie') ||
      key.endsWith('-authorization')) {
    return true;
  }
  return false;
}

bool _isSensitiveHeaderKey(String key) {
  if (key == 'authorization' ||
      key == 'proxy-authorization' ||
      key == 'cookie' ||
      key == 'set-cookie' ||
      key == 'x-api-key' ||
      key == 'api-key' ||
      key == 'x-auth-token' ||
      key == 'user-agent') {
    return true;
  }
  return key.contains('token') ||
      key.contains('secret') ||
      key.contains('auth') ||
      key.contains('pass') ||
      key.contains('key') ||
      key.contains('cookie') ||
      key.contains('cred') ||
      key.contains('session') ||
      key.contains('sig');
}

String _categoryForKey(String key, {required bool inHeaders, required bool inAuthList}) {
  if (inAuthList || key == 'authentication') return 'authentication';
  if (inHeaders) return 'header';
  if (key == 'secret') return 'secret';
  if (_urlKeys.contains(key)) return 'url';
  if (key.contains('private-key') || key.contains('client-key') || key == 'psk') {
    return 'certificate';
  }
  return 'proxy_credential';
}

void _collectNodeSpans(
  String source,
  YamlNode node, {
  required String parentKey,
  required bool inHeaders,
  required bool inAuthList,
  required bool inProviderOrUrlSection,
  bool inSensitiveSubtree = false,
  required List<_ReplacementSpan> spans,
}) {
  if (node is YamlMap) {
    for (final entry in node.nodes.entries) {
      final keyNode = entry.key;
      if (keyNode is YamlScalar) {
        final keyRaw = keyNode.value?.toString() ?? '';
        if (keyRaw.isNotEmpty &&
            (_proxyUriSchemeRe.hasMatch(keyRaw) ||
                _inlineAuthHeaderRe.hasMatch(keyRaw) ||
                _containsSensitiveHttpUrl(keyRaw))) {
          _addUrlOrInlineSecretSpan(source, keyNode, spans: spans);
        }
      }
      final rawKey = entry.key is YamlScalar
          ? (entry.key as YamlScalar).value?.toString() ?? ''
          : entry.key.toString();
      final key = _normalizeKey(rawKey);
      final valueNode = entry.value;

      final nextInHeaders = inHeaders || _headerContainerKeys.contains(key);
      final nextInAuth = _authContainerKeys.contains(key);
      final nextInProviderOrUrl = inProviderOrUrlSection ||
          key == 'proxy-providers' ||
          key == 'rule-providers' ||
          key == 'geox-url' ||
          key == 'health-check';
      final isKeySensitive =
          _isSensitiveKey(key) && !_headerContainerKeys.contains(key);
      final nextInSensitiveSubtree = inSensitiveSubtree || isKeySensitive;

      // If this map sits inside `headers` / `header`, check header name sensitivity.
      if (inHeaders && valueNode is YamlScalar) {
        final rawVal = valueNode.value?.toString() ?? '';
        if (rawVal.isNotEmpty &&
            (inSensitiveSubtree ||
                _isSensitiveHeaderKey(key) ||
                _inlineAuthHeaderRe.hasMatch(rawVal) ||
                _httpUrlRe.hasMatch(rawVal) ||
                _proxyUriSchemeRe.hasMatch(rawVal))) {
          _addScalarSpan(
            source,
            valueNode,
            category: 'header',
            spans: spans,
          );
          continue;
        }
      }
      if (inHeaders && valueNode is YamlList) {
        for (final item in valueNode.nodes) {
          if (item is YamlScalar) {
            final rawVal = item.value?.toString() ?? '';
            if (rawVal.isNotEmpty &&
                (inSensitiveSubtree ||
                    _isSensitiveHeaderKey(key) ||
                    _inlineAuthHeaderRe.hasMatch(rawVal) ||
                    _httpUrlRe.hasMatch(rawVal) ||
                    _proxyUriSchemeRe.hasMatch(rawVal))) {
              _addScalarSpan(
                source,
                item,
                category: 'header',
                spans: spans,
              );
            }
          } else {
            _collectNodeSpans(
              source,
              item,
              parentKey: key,
              inHeaders: true,
              inAuthList: false,
              inProviderOrUrlSection: nextInProviderOrUrl,
              inSensitiveSubtree: nextInSensitiveSubtree,
              spans: spans,
            );
          }
        }
        continue;
      }

      if (nextInAuth && valueNode is YamlList) {
        for (final item in valueNode.nodes) {
          if (item is YamlScalar && (item.value?.toString().isNotEmpty ?? false)) {
            _addScalarSpan(
              source,
              item,
              category: 'authentication',
              spans: spans,
            );
          } else {
            _collectNodeSpans(
              source,
              item,
              parentKey: key,
              inHeaders: false,
              inAuthList: true,
              inProviderOrUrlSection: nextInProviderOrUrl,
              inSensitiveSubtree: nextInSensitiveSubtree,
              spans: spans,
            );
          }
        }
        continue;
      }

      if (key == 'geox-url' && valueNode is YamlMap) {
        for (final geoEntry in valueNode.nodes.entries) {
          final gv = geoEntry.value;
          if (gv is YamlScalar && (gv.value?.toString().isNotEmpty ?? false)) {
            _addUrlScalarSpan(source, gv, forceRedact: true, spans: spans);
          }
        }
        continue;
      }

      if (nextInSensitiveSubtree && !_headerContainerKeys.contains(key)) {
        if (valueNode is YamlScalar) {
          final str = valueNode.value?.toString() ?? '';
          if (str.isNotEmpty) {
            _addScalarSpan(
              source,
              valueNode,
              category: _categoryForKey(
                isKeySensitive ? key : parentKey,
                inHeaders: inHeaders,
                inAuthList: inAuthList,
              ),
              spans: spans,
            );
          }
          continue;
        }
        if (valueNode is YamlList) {
          for (final item in valueNode.nodes) {
            if (item is YamlScalar && (item.value?.toString().isNotEmpty ?? false)) {
              _addScalarSpan(
                source,
                item,
                category: _categoryForKey(
                  isKeySensitive ? key : parentKey,
                  inHeaders: inHeaders,
                  inAuthList: inAuthList,
                ),
                spans: spans,
              );
            } else {
              _collectNodeSpans(
                source,
                item,
                parentKey: key,
                inHeaders: nextInHeaders,
                inAuthList: nextInAuth,
                inProviderOrUrlSection: nextInProviderOrUrl,
                inSensitiveSubtree: true,
                spans: spans,
              );
            }
          }
          continue;
        }
      }

      if (_urlKeys.contains(key) && valueNode is YamlScalar) {
        final str = valueNode.value?.toString() ?? '';
        if (str.isNotEmpty) {
          _addUrlScalarSpan(
            source,
            valueNode,
            forceRedact: inProviderOrUrlSection ||
                key == 'sub-url' ||
                key == 'subscription-url' ||
                key == 'external-ui-url',
            spans: spans,
          );
          continue;
        }
      }

      _collectNodeSpans(
        source,
        valueNode,
        parentKey: key,
        inHeaders: nextInHeaders,
        inAuthList: nextInAuth,
        inProviderOrUrlSection: nextInProviderOrUrl,
        inSensitiveSubtree: nextInSensitiveSubtree,
        spans: spans,
      );
    }
    return;
  }

  if (node is YamlList) {
    for (final item in node.nodes) {
      if (inAuthList && item is YamlScalar) {
        if (item.value?.toString().isNotEmpty ?? false) {
          _addScalarSpan(source, item, category: 'authentication', spans: spans);
        }
        continue;
      }
      _collectNodeSpans(
        source,
        item,
        parentKey: parentKey,
        inHeaders: inHeaders,
        inAuthList: inAuthList,
        inProviderOrUrlSection: inProviderOrUrlSection,
        inSensitiveSubtree: inSensitiveSubtree,
        spans: spans,
      );
    }
    return;
  }

  if (node is YamlScalar) {
    final text = node.value?.toString() ?? '';
    if (text.isEmpty) return;
    if (inSensitiveSubtree) {
      _addScalarSpan(
        source,
        node,
        category: _categoryForKey(
          parentKey,
          inHeaders: inHeaders,
          inAuthList: inAuthList,
        ),
        spans: spans,
      );
      return;
    }
    if (_proxyUriSchemeRe.hasMatch(text) ||
        _inlineAuthHeaderRe.hasMatch(text) ||
        _containsSensitiveHttpUrl(text)) {
      _addUrlOrInlineSecretSpan(source, node, spans: spans);
    }
  }
}

bool _containsSensitiveHttpUrl(String text) {
  for (final m in _httpUrlRe.allMatches(text)) {
    final url = m.group(0)!;
    final uri = Uri.tryParse(url);
    if (uri == null) return true;
    if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) return true;
    final lowerPath = uri.path.toLowerCase();
    if (lowerPath.contains('sub') ||
        lowerPath.contains('token') ||
        lowerPath.contains('clash') ||
        lowerPath.contains('client') ||
        uri.pathSegments.any((seg) => seg.length >= 16)) {
      return true;
    }
  }
  return false;
}

String _redactUrlText(String rawUrl, {required bool forceRedact}) {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
    return _kRedactedToken;
  }
  final hasSensitiveParts = uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.pathSegments.any((seg) => seg.length >= 16) ||
      uri.path.toLowerCase().contains('sub') ||
      uri.path.toLowerCase().contains('token') ||
      uri.path.toLowerCase().contains('clash');
  if (!forceRedact && !hasSensitiveParts) return rawUrl;
  final authority = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  final userPart = uri.userInfo.isNotEmpty ? '***:***@' : '';
  final pathPart = (forceRedact || uri.path.length > 1) ? '/$_kRedactedToken' : '';
  final queryPart = uri.hasQuery ? '?$_kRedactedToken' : '';
  return '${uri.scheme}://$userPart$authority$pathPart$queryPart';
}

void _addUrlScalarSpan(
  String source,
  YamlScalar node, {
  required bool forceRedact,
  required List<_ReplacementSpan> spans,
}) {
  final rawText = node.value?.toString() ?? '';
  if (rawText.isEmpty) return;
  final redacted = _redactUrlText(rawText, forceRedact: forceRedact);
  if (redacted == rawText) return;
  final start = node.span.start.offset;
  final end = node.span.end.offset;
  if (start >= end || end > source.length) return;
  final orig = source.substring(start, end);
  final quote = (orig.length >= 2 &&
          ((orig.startsWith('"') && orig.endsWith('"')) ||
              (orig.startsWith("'") && orig.endsWith("'"))))
      ? orig[0]
      : '';
  spans.add(
    _ReplacementSpan(
      start: start,
      end: end,
      replacement: quote.isNotEmpty ? '$quote$redacted$quote' : redacted,
      category: 'url',
    ),
  );
}

void _addUrlOrInlineSecretSpan(
  String source,
  YamlScalar node, {
  required List<_ReplacementSpan> spans,
}) {
  final start = node.span.start.offset;
  final end = node.span.end.offset;
  if (start >= end || end > source.length) return;
  final orig = source.substring(start, end);
  var out = orig.replaceAllMapped(_proxyUriSchemeRe, (m) => '${m.group(1)}://$_kRedactedToken');
  out = out.replaceAllMapped(_inlineAuthHeaderRe, (m) => '${m.group(1)} $_kRedactedToken');
  out = out.replaceAllMapped(_httpUrlRe, (m) => _redactUrlText(m.group(0)!, forceRedact: false));
  if (out != orig) {
    spans.add(
      _ReplacementSpan(
        start: start,
        end: end,
        replacement: out,
        category: _proxyUriSchemeRe.hasMatch(orig) || _httpUrlRe.hasMatch(orig)
            ? 'url'
            : 'header',
      ),
    );
  }
}

void _addScalarSpan(
  String source,
  YamlScalar node, {
  required String category,
  required List<_ReplacementSpan> spans,
}) {
  var start = node.span.start.offset;
  var end = node.span.end.offset;
  if (start < 0 || end > source.length || start >= end) return;
  // Preserve trailing newline so line numbers never collapse on block scalars.
  while (end > start && source.codeUnitAt(end - 1) == 10) {
    end--;
  }
  if (start >= end) return;
  final orig = source.substring(start, end);
  if (orig.contains('\n')) {
    // Multiline block (`|`, `>`) or multiline quoted scalar: keep header line
    // (e.g. `|` or `>-`) and mask every non-empty content line preserving indent.
    final origLines = orig.split('\n');
    final maskedLines = <String>[];
    for (var i = 0; i < origLines.length; i++) {
      final line = origLines[i];
      if (i == 0 && RegExp(r'^[|>][+-]?\d*$').hasMatch(line.trim())) {
        maskedLines.add(line);
        continue;
      }
      if (line.trim().isEmpty) {
        maskedLines.add(line);
        continue;
      }
      final leadLen = line.length - line.trimLeft().length;
      final lead = line.substring(0, leadLen);
      if (i == 0 && (orig.startsWith('"') || orig.startsWith("'"))) {
        maskedLines.add('$lead${orig[0]}$_kRedactedToken');
      } else if (i == origLines.length - 1 &&
          (orig.endsWith('"') || orig.endsWith("'"))) {
        maskedLines.add('$lead$_kRedactedToken${orig[orig.length - 1]}');
      } else {
        maskedLines.add('$lead$_kRedactedToken');
      }
    }
    spans.add(
      _ReplacementSpan(
        start: start,
        end: end,
        replacement: maskedLines.join('\n'),
        category: category,
      ),
    );
    return;
  }
  final quote = (orig.length >= 2 &&
          ((orig.startsWith('"') && orig.endsWith('"')) ||
              (orig.startsWith("'") && orig.endsWith("'"))))
      ? orig[0]
      : '';
  spans.add(
    _ReplacementSpan(
      start: start,
      end: end,
      replacement: quote.isNotEmpty
          ? '$quote$_kRedactedToken$quote'
          : '"$_kRedactedToken"',
      category: category,
    ),
  );
}

String _fitReplacementLineCount(String replacement, int expectedBreaks) {
  final actualBreaks = '\n'.allMatches(replacement).length;
  if (actualBreaks == expectedBreaks) return replacement;
  if (actualBreaks < expectedBreaks) {
    return replacement + ('\n' * (expectedBreaks - actualBreaks));
  }
  final lines = replacement.split('\n');
  return lines.take(expectedBreaks + 1).join('\n');
}

/// Scans YAML text line-by-line (respecting quotes and block scalars `|` / `>`)
/// and replaces every full-line and inline comment body with `# [REDACTED]`.
void _collectCommentSpans(String source, List<_ReplacementSpan> spans) {
  var offset = 0;
  var blockScalarIndent = -1;
  final lines = source.split('\n');

  for (final line in lines) {
    final trimmed = line.trimLeft();
    final indent = line.length - trimmed.length;

    if (blockScalarIndent >= 0) {
      if (trimmed.isEmpty || indent > blockScalarIndent) {
        offset += line.length + 1;
        continue;
      }
      blockScalarIndent = -1;
    }

    var inSingle = false;
    var inDouble = false;
    var escaped = false;
    var commentIdx = -1;

    for (var i = 0; i < line.length; i++) {
      final ch = line.codeUnitAt(i);
      if (escaped) {
        escaped = false;
        continue;
      }
      if (inDouble && ch == 92) {
        escaped = true;
        continue;
      }
      if (inSingle) {
        if (ch == 39) {
          if (i + 1 < line.length && line.codeUnitAt(i + 1) == 39) {
            i++;
          } else {
            inSingle = false;
          }
        }
        continue;
      }
      if (inDouble) {
        if (ch == 34) inDouble = false;
        continue;
      }
      if (ch == 39 || ch == 34) {
        // Only enter a quoted YAML scalar when quote begins a token (prevents
        // apostrophes inside plain scalars like "Bob's Node #secret" from
        // hiding inline comments — T4-P2-06).
        final startsToken = i == 0 ||
            const {32, 9, 58, 45, 91, 123, 44}.contains(line.codeUnitAt(i - 1));
        if (startsToken) {
          if (ch == 39) {
            inSingle = true;
          } else {
            inDouble = true;
          }
          continue;
        }
      }
      if (ch == 35) {
        // YAML comment starts at `#` when at start-of-line or preceded by whitespace.
        if (i == 0 || line.codeUnitAt(i - 1) == 32 || line.codeUnitAt(i - 1) == 9) {
          commentIdx = i;
          break;
        }
      }
    }

    if (commentIdx >= 0) {
      final bodyStart = offset + commentIdx;
      final bodyEnd = offset + line.length;
      final contentAfterHash = line.substring(commentIdx + 1).trim();
      if (contentAfterHash.isNotEmpty) {
        spans.add(
          _ReplacementSpan(
            start: bodyStart,
            end: bodyEnd,
            replacement: '# $_kRedactedToken',
            category: 'comment',
          ),
        );
      }
    }

    // Detect block scalar header (`|` / `>`) outside comments.
    final codePart = commentIdx >= 0 ? line.substring(0, commentIdx) : line;
    final colonIdx = codePart.lastIndexOf(':');
    if (colonIdx >= 0) {
      final afterColon = codePart.substring(colonIdx + 1).trim();
      if (RegExp(r'^[|>][+-]?\d*$').hasMatch(afterColon)) {
        blockScalarIndent = indent;
      }
    }

    offset += line.length + 1;
  }
}
