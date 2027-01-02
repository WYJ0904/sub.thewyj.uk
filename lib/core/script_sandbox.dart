import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'yaml_config_engine.dart';

@immutable
class ScriptRiskFinding {
  const ScriptRiskFinding({
    required this.line,
    required this.token,
    required this.description,
    required this.blocking,
  });

  final int line;
  final String token;
  final String description;
  final bool blocking;
}

@immutable
class ScriptExecutionResult {
  const ScriptExecutionResult({
    required this.success,
    required this.blocked,
    required this.logs,
    required this.durationMs,
    this.outputConfig,
    this.outputProxies,
    this.error = '',
    this.risks = const [],
  });

  final bool success;
  final bool blocked;
  final List<String> logs;
  final int durationMs;
  final Map<String, dynamic>? outputConfig;
  final List<Map<String, dynamic>>? outputProxies;
  final String error;
  final List<ScriptRiskFinding> risks;
}

/// Security-first sandboxed script evaluator for Clash/Mihomo enhancement
/// scripts (`function main(config)`) and Sub-Store proxy operators
/// (`function operator(proxies)`).
///
/// Guarantees:
/// - **NEVER executes untrusted scripts silently**: caller must pass
///   `trustedSha256` matching `sha256Hex(script)`.
/// - **Static risk gate**: blocks network, filesystem, OS process, dynamic
///   code evaluation (`eval`/`Function`), and environment-access tokens.
/// - **Zero external I/O**, bounded step counter, deep-cloned inputs so a
///   failing script can never mutate the live config map.
/// - Honest scope disclosure: runs a safe pure-Dart JS-subset interpreter for
///   common Clash/Sub-Store transformations (does not execute arbitrary ES2023).
class ScriptSandbox {
  const ScriptSandbox._();

  static const int maxSteps = 2000;

  static const Set<String> _deniedConfigKeys = {
    'external-controller',
    'external-controller-tls',
    'external-controller-unix',
    'external-controller-pipe',
    'external-ui',
    'external-ui-url',
    'secret',
    'allow-lan',
    'bind-address',
    'tun',
    'authentication',
    'listeners',
    'geox-url',
  };

  static bool _isDeniedConfigKey(String key) =>
      _deniedConfigKeys.contains(key.trim().toLowerCase().replaceAll('_', '-'));

  static final List<(RegExp, String, bool)> _riskPatterns = [
    (RegExp(r'\bfetch\s*\('), '网络请求 (fetch)', true),
    (RegExp(r'\bXMLHttpRequest\b'), '网络请求 (XMLHttpRequest)', true),
    (RegExp(r'\bWebSocket\b'), '网络请求 (WebSocket)', true),
    (RegExp(r'\brequire\s*\('), '模块加载 (require)', true),
    (RegExp(r'\bimport\s*\('), '动态导入 (import)', true),
    (RegExp(r'\beval\s*\('), '动态代码执行 (eval)', true),
    (RegExp(r'\bnew\s+Function\b'), '动态代码执行 (Function)', true),
    (RegExp(r'\bchild_process\b'), '子进程调用 (child_process)', true),
    (RegExp(r'\bprocess\.'), '进程环境访问 (process.*)', true),
    (RegExp(r'\bfs\.'), '文件系统访问 (fs.*)', true),
    (RegExp(r'\bDeno\.'), 'Deno 运行时访问', true),
    (RegExp(r'\bBun\.'), 'Bun 运行时访问', true),
    (RegExp(r'\bglobalThis\b'), '全局对象访问 (globalThis)', true),
    (RegExp(r'\b__proto__\b'), '原型链修改 (__proto__)', true),
    (RegExp(r'\bconstructor\b'), '构造函数逃逸检查 (constructor)', false),
  ];

  static List<ScriptRiskFinding> scanRisks(String script) {
    final findings = <ScriptRiskFinding>[];
    final lines = const LineSplitter().convert(script);
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.trimLeft().startsWith('//')) continue;
      for (final (re, desc, blocking) in _riskPatterns) {
        final m = re.firstMatch(line);
        if (m != null) {
          findings.add(
            ScriptRiskFinding(
              line: i + 1,
              token: m.group(0) ?? desc,
              description: desc,
              blocking: blocking,
            ),
          );
        }
      }
    }
    return findings;
  }

  static bool isTrustedHash(String script, String trustedSha256) {
    if (trustedSha256.trim().isEmpty) return false;
    return sha256Hex(script) == trustedSha256.trim();
  }

  /// Executes a Clash/Mihomo `function main(config)` enhancement script safely.
  static ScriptExecutionResult runConfigMain({
    required String script,
    required String trustedSha256,
    required Map<String, dynamic> inputConfig,
  }) {
    final sw = Stopwatch()..start();
    final logs = <String>[];
    final risks = scanRisks(script);

    if (!isTrustedHash(script, trustedSha256)) {
      sw.stop();
      return ScriptExecutionResult(
        success: false,
        blocked: true,
        logs: const ['安全门禁拦截：脚本未经用户信任或内容在授权后被修改（SHA-256 不匹配）。'],
        durationMs: sw.elapsedMilliseconds,
        error: '不可信脚本禁止静默执行，请先审计脚本并确认信任当前哈希。',
        risks: risks,
      );
    }

    final blockingRisks = risks.where((r) => r.blocking).toList();
    if (blockingRisks.isNotEmpty) {
      sw.stop();
      return ScriptExecutionResult(
        success: false,
        blocked: true,
        logs: [
          for (final r in blockingRisks)
            '安全扫描拦截 L${r.line}: ${r.description} (${r.token})',
        ],
        durationMs: sw.elapsedMilliseconds,
        error: '脚本包含高风险禁止调用（${blockingRisks.first.description}），已拒绝执行。',
        risks: risks,
      );
    }

    final cloned = jsonDecode(jsonEncode(inputConfig)) as Map<String, dynamic>;
    try {
      final body = _extractFunctionBody(script, 'main') ?? script;
      _execSafeStatements(body, config: cloned, proxies: null, logs: logs);
      sw.stop();
      return ScriptExecutionResult(
        success: true,
        blocked: false,
        logs: [
          ...logs,
          '执行完成（安全沙盒模式，耗时 ${sw.elapsedMilliseconds}ms）。',
        ],
        durationMs: sw.elapsedMilliseconds,
        outputConfig: cloned,
        risks: risks,
      );
    } catch (e) {
      sw.stop();
      return ScriptExecutionResult(
        success: false,
        blocked: false,
        logs: [...logs, '脚本执行异常：$e'],
        durationMs: sw.elapsedMilliseconds,
        error: e.toString(),
        risks: risks,
      );
    }
  }

  /// Executes a Sub-Store style `function operator(proxies)` script safely.
  static ScriptExecutionResult runProxyOperator({
    required String script,
    required String trustedSha256,
    required List<Map<String, dynamic>> inputProxies,
  }) {
    final sw = Stopwatch()..start();
    final logs = <String>[];
    final risks = scanRisks(script);

    if (!isTrustedHash(script, trustedSha256)) {
      sw.stop();
      return ScriptExecutionResult(
        success: false,
        blocked: true,
        logs: const ['安全门禁拦截：脚本算子未经用户信任或 SHA-256 已变化。'],
        durationMs: sw.elapsedMilliseconds,
        error: '不可信脚本禁止静默执行，请先审计脚本并确认信任。',
        risks: risks,
      );
    }
    final blockingRisks = risks.where((r) => r.blocking).toList();
    if (blockingRisks.isNotEmpty) {
      sw.stop();
      return ScriptExecutionResult(
        success: false,
        blocked: true,
        logs: [
          for (final r in blockingRisks)
            '安全扫描拦截 L${r.line}: ${r.description}',
        ],
        durationMs: sw.elapsedMilliseconds,
        error: '脚本包含高风险禁止调用，已拒绝执行。',
        risks: risks,
      );
    }

    final cloned = [
      for (final p in inputProxies)
        jsonDecode(jsonEncode(p)) as Map<String, dynamic>,
    ];
    try {
      final body = _extractFunctionBody(script, 'operator') ?? script;
      final out =
          _execSafeStatements(body, config: null, proxies: cloned, logs: logs);
      sw.stop();
      return ScriptExecutionResult(
        success: true,
        blocked: false,
        logs: [
          ...logs,
          '算子执行完成：${inputProxies.length} → ${out.length} 节点（${sw.elapsedMilliseconds}ms）。',
        ],
        durationMs: sw.elapsedMilliseconds,
        outputProxies: out,
        risks: risks,
      );
    } catch (e) {
      sw.stop();
      return ScriptExecutionResult(
        success: false,
        blocked: false,
        logs: [...logs, '算子执行异常：$e'],
        durationMs: sw.elapsedMilliseconds,
        error: e.toString(),
        risks: risks,
      );
    }
  }

  static String? _extractFunctionBody(String script, String fnName) {
    final re = RegExp(
      'function\\s+$fnName\\s*\\([^)]*\\)\\s*\\{',
    );
    final match = re.firstMatch(script);
    if (match == null) return null;
    final start = match.end;
    var depth = 1;
    String? quote;
    var escaped = false;
    var inLineComment = false;
    var inBlockComment = false;
    for (var i = start; i < script.length; i++) {
      final ch = script[i];
      if (inLineComment) {
        if (ch == '\n') inLineComment = false;
        continue;
      }
      if (inBlockComment) {
        if (ch == '*' && i + 1 < script.length && script[i + 1] == '/') {
          inBlockComment = false;
          i++;
        }
        continue;
      }
      if (escaped) {
        escaped = false;
        continue;
      }
      if (quote != null) {
        if (ch == '\\') {
          escaped = true;
        } else if (ch == quote) {
          quote = null;
        }
        continue;
      }
      if (ch == '/' && i + 1 < script.length) {
        final next = script[i + 1];
        if (next == '/') {
          inLineComment = true;
          i++;
          continue;
        }
        if (next == '*') {
          inBlockComment = true;
          i++;
          continue;
        }
      }
      if (ch == '"' || ch == "'" || ch == '`') {
        quote = ch;
        continue;
      }
      if (ch == '{') depth++;
      if (ch == '}') {
        depth--;
        if (depth == 0) return script.substring(start, i);
      }
    }
    return null;
  }

  static List<Map<String, dynamic>> _execSafeStatements(
    String body, {
    Map<String, dynamic>? config,
    List<Map<String, dynamic>>? proxies,
    required List<String> logs,
  }) {
    var workingProxies = proxies ?? const <Map<String, dynamic>>[];
    var steps = 0;

    final statements = _splitStatements(body);
    for (final raw in statements) {
      steps++;
      if (steps > maxSteps) {
        throw StateError('超出安全执行步数上限 ($maxSteps)');
      }
      final stmt = raw.trim();
      if (stmt.isEmpty ||
          stmt.startsWith('//') ||
          stmt.startsWith('/*') ||
          stmt.startsWith('return ')) {
        continue;
      }

      // console.log(...)
      final logMatch = RegExp(r'^console\.log\((.*)\)$').firstMatch(stmt);
      if (logMatch != null) {
        logs.add('[console] ${_unquote(logMatch.group(1) ?? '')}');
        continue;
      }

      // config.<key>.unshift("...") or config["rules"].unshift("...")
      final spliceMatch = RegExp(
        r'''^config(?:\.([A-Za-z0-9_\-]+)|\['([^']+)'\]|\["([^"]+)"\])\.(unshift|push)\((.+)\)$''',
      ).firstMatch(stmt);
      if (spliceMatch != null && config != null) {
        final key =
            spliceMatch.group(1) ?? spliceMatch.group(2) ?? spliceMatch.group(3)!;
        if (_isDeniedConfigKey(key)) {
          throw StateError('安全门禁：禁止脚本修改关键配置项 ($key)');
        }
        final op = spliceMatch.group(4)!;
        final argRaw = spliceMatch.group(5)!.trim();
        final list = config[key] is List
            ? List<dynamic>.from(config[key] as List)
            : <dynamic>[];
        final value = _parseSimpleLiteral(argRaw);
        if (op == 'unshift') {
          list.insert(0, value);
        } else {
          list.add(value);
        }
        config[key] = list;
        logs.add('config.$key.$op($value)');
        continue;
      }

      // config.<key> = <literal> or config["<key>"] = <literal>
      final assignMatch = RegExp(
        r'''^config(?:\.([A-Za-z0-9_\-]+)|\['([^']+)'\]|\["([^"]+)"\])\s*=\s*(.+)$''',
      ).firstMatch(stmt);
      if (assignMatch != null && config != null) {
        final key =
            assignMatch.group(1) ?? assignMatch.group(2) ?? assignMatch.group(3)!;
        if (_isDeniedConfigKey(key)) {
          throw StateError('安全门禁：禁止脚本修改关键配置项 ($key)');
        }
        final rhs = assignMatch.group(4)!.trim();
        // config.proxies = config.proxies.filter(...)
        final filterMatch = RegExp(
          r'''^config(?:\.([A-Za-z0-9_\-]+)|\['([^']+)'\]|\["([^"]+)"\])\.filter\(\s*\(?([A-Za-z_]\w*)\)?\s*=>\s*(!)?\4\.name\.(includes|startsWith|endsWith)\((['"])(.*?)\7\)\s*\)$''',
        ).firstMatch(rhs);
        if (filterMatch != null) {
          final srcKey = filterMatch.group(1) ??
              filterMatch.group(2) ??
              filterMatch.group(3)!;
          final negate = filterMatch.group(5) == '!';
          final method = filterMatch.group(6)!;
          final needle = filterMatch.group(8)!;
          final src = config[srcKey] is List
              ? List<dynamic>.from(config[srcKey] as List)
              : <dynamic>[];
          final filtered = src.where((item) {
            final name = item is Map ? (item['name'] ?? '').toString() : '';
            final hit = switch (method) {
              'includes' => name.contains(needle),
              'startsWith' => name.startsWith(needle),
              'endsWith' => name.endsWith(needle),
              _ => false,
            };
            return negate ? !hit : hit;
          }).toList();
          config[key] = filtered;
          logs.add('config.$key filtered (${src.length} → ${filtered.length})');
          continue;
        }
        config[key] = _parseSimpleLiteral(rhs);
        logs.add('config.$key = ${config[key]}');
        continue;
      }

      // delete config.<key>
      final delMatch = RegExp(
        r'''^delete\s+config(?:\.([A-Za-z0-9_\-]+)|\['([^']+)'\]|\["([^"]+)"\])$''',
      ).firstMatch(stmt);
      if (delMatch != null && config != null) {
        final key = delMatch.group(1) ?? delMatch.group(2) ?? delMatch.group(3)!;
        if (_isDeniedConfigKey(key)) {
          throw StateError('安全门禁：禁止脚本删除关键配置项 ($key)');
        }
        config.remove(key);
        logs.add('delete config.$key');
        continue;
      }

      // Sub-Store: proxies = proxies.filter(p => !p.name.includes("..."))
      final pFilterMatch = RegExp(
        r'''^proxies\s*=\s*proxies\.filter\(\s*\(?([A-Za-z_]\w*)\)?\s*=>\s*(!)?\1\.name\.(includes|startsWith|endsWith)\((['"])(.*?)\4\)\s*\)$''',
      ).firstMatch(stmt);
      if (pFilterMatch != null && proxies != null) {
        final negate = pFilterMatch.group(2) == '!';
        final method = pFilterMatch.group(3)!;
        final needle = pFilterMatch.group(5)!;
        final before = workingProxies.length;
        workingProxies = workingProxies.where((p) {
          final name = (p['name'] ?? '').toString();
          final hit = switch (method) {
            'includes' => name.contains(needle),
            'startsWith' => name.startsWith(needle),
            'endsWith' => name.endsWith(needle),
            _ => false,
          };
          return negate ? !hit : hit;
        }).toList();
        logs.add('proxies.filter ($before → ${workingProxies.length})');
        continue;
      }

      // Sub-Store: proxies.forEach(p => { p.name = "..." + p.name; p.udp = true; })
      final forEachMatch = RegExp(
        r'^proxies\.forEach\(\s*\(?([A-Za-z_]\w*)\)?\s*=>\s*\{([\s\S]*)\}\s*\)$',
      ).firstMatch(stmt);
      if (forEachMatch != null && proxies != null) {
        final varName = forEachMatch.group(1)!;
        final innerStmts = _splitStatements(forEachMatch.group(2)!);
        for (final p in workingProxies) {
          steps++;
          if (steps > maxSteps) throw StateError('超出安全执行步数上限 ($maxSteps)');
          for (final innerRaw in innerStmts) {
            steps++;
            if (steps > maxSteps) throw StateError('超出安全执行步数上限 ($maxSteps)');
            final inner = innerRaw.trim();
            if (inner.isEmpty) continue;
            final prefixMatch = RegExp(
              '^$varName\\.name\\s*=\\s*([\'"`])(.*?)\\1\\s*\\+\\s*$varName\\.name\$',
            ).firstMatch(inner);
            if (prefixMatch != null) {
              p['name'] = '${prefixMatch.group(2)}${p['name'] ?? ''}';
              continue;
            }
            final suffixMatch = RegExp(
              '^$varName\\.name\\s*=\\s*$varName\\.name\\s*\\+\\s*([\'"`])(.*?)\\1\$',
            ).firstMatch(inner);
            if (suffixMatch != null) {
              p['name'] = '${p['name'] ?? ''}${suffixMatch.group(2)}';
              continue;
            }
            final replaceMatch = RegExp(
              '^$varName\\.name\\s*=\\s*$varName\\.name\\.replace\\(([\'"`])(.*?)\\1\\s*,\\s*([\'"`])(.*?)\\3\\)\$',
            ).firstMatch(inner);
            if (replaceMatch != null) {
              p['name'] = (p['name'] ?? '')
                  .toString()
                  .replaceAll(replaceMatch.group(2)!, replaceMatch.group(4)!);
              continue;
            }
            final propAssign = RegExp(
              '''^$varName(?:\\.([A-Za-z0-9_\\-]+)|\\['([^']+)'\\]|\\["([^"]+)"\\])\\s*=\\s*(.+)\$''',
            ).firstMatch(inner);
            if (propAssign != null) {
              final k = propAssign.group(1) ??
                  propAssign.group(2) ??
                  propAssign.group(3)!;
              p[k] = _parseSimpleLiteral(propAssign.group(4)!.trim());
            }
          }
        }
        logs.add('proxies.forEach updated ${workingProxies.length} nodes');
        continue;
      }

      throw FormatException(
        '安全沙盒子集暂不支持此语句：$stmt（支持 config 属性赋值/删除、rules.unshift/push、proxies.filter/forEach、console.log）',
      );
    }

    return workingProxies;
  }

  static List<String> _splitStatements(String code) {
    final result = <String>[];
    final buf = StringBuffer();
    var braceDepth = 0;
    var parenDepth = 0;
    String? quote;
    var escaped = false;

    for (var i = 0; i < code.length; i++) {
      final ch = code[i];
      if (escaped) {
        buf.write(ch);
        escaped = false;
        continue;
      }
      if (ch == '\\' && quote != null) {
        buf.write(ch);
        escaped = true;
        continue;
      }
      if (quote != null) {
        buf.write(ch);
        if (ch == quote) quote = null;
        continue;
      }
      if (ch == '"' || ch == "'" || ch == '`') {
        quote = ch;
        buf.write(ch);
        continue;
      }
      if (ch == '/' && i + 1 < code.length && code[i + 1] == '/') {
        while (i < code.length && code[i] != '\n') {
          i++;
        }
        continue;
      }
      if (ch == '{') braceDepth++;
      if (ch == '}') braceDepth--;
      if (ch == '(') parenDepth++;
      if (ch == ')') parenDepth--;

      if ((ch == ';' || ch == '\n') && braceDepth == 0 && parenDepth == 0) {
        final s = buf.toString().trim();
        if (s.isNotEmpty) result.add(s);
        buf.clear();
        continue;
      }
      buf.write(ch);
    }
    final tail = buf.toString().trim();
    if (tail.isNotEmpty) result.add(tail);
    return result;
  }

  static String _unquote(String raw) {
    final t = raw.trim();
    if (t.length >= 2 &&
        ((t.startsWith('"') && t.endsWith('"')) ||
            (t.startsWith("'") && t.endsWith("'")))) {
      return t.substring(1, t.length - 1);
    }
    return t;
  }

  static dynamic _parseSimpleLiteral(String raw) {
    final t = raw.trim();
    if (t == 'true') return true;
    if (t == 'false') return false;
    if (t == 'null') return null;
    final i = int.tryParse(t);
    if (i != null) return i;
    final d = double.tryParse(t);
    if (d != null) return d;
    if ((t.startsWith('"') && t.endsWith('"')) ||
        (t.startsWith("'") && t.endsWith("'"))) {
      return t.substring(1, t.length - 1);
    }
    if ((t.startsWith('[') && t.endsWith(']')) ||
        (t.startsWith('{') && t.endsWith('}'))) {
      try {
        return jsonDecode(t);
      } catch (_) {}
    }
    return t;
  }
}
