import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_version.dart';
import 'mihomo_models.dart';

/// Unified privacy redactor for logs, diagnostics, exports, and error messages.
///
/// Guarantees that complete subscription URLs, authentication credentials,
/// controller secrets, bearer/basic tokens, proxy passwords/UUIDs, and
/// unconfirmed personal query tokens are NEVER persisted or exported verbatim.
class LogRedactor {
  LogRedactor._();

  static const int maxDynamicSecrets = 512;
  static const int _maxVerbatimSecretLength = 512;
  static final LinkedHashSet<String> _dynamicSensitiveValues =
      LinkedHashSet<String>();
  static List<String>? _cachedSortedDynamicSecrets;

  static final Set<String> _sensitiveQueryKeys = {
    'token',
    'access_token',
    'access-token',
    'refresh_token',
    'refresh-token',
    'id_token',
    'id-token',
    'secret',
    'key',
    'api_key',
    'api-key',
    'apikey',
    'api_token',
    'api-token',
    'auth',
    'password',
    'passwd',
    'pass',
    'passphrase',
    'uuid',
    'sig',
    'signature',
    'code',
    'sid',
    'sub',
    'subscribe',
  };

  static bool _addDynamicSecret(String value) {
    final trimmed = value.trim();
    if (trimmed.length < 4 || trimmed.length > _maxVerbatimSecretLength) {
      return false;
    }
    if (_dynamicSensitiveValues.remove(trimmed)) {
      _dynamicSensitiveValues.add(trimmed);
      return false;
    }
    _dynamicSensitiveValues.add(trimmed);
    while (_dynamicSensitiveValues.length > maxDynamicSecrets) {
      _dynamicSensitiveValues.remove(_dynamicSensitiveValues.first);
    }
    return true;
  }

  /// Registers exact secret strings (e.g., active subscription URL, controller
  /// secret, WebDAV password) so they are scrubbed even when appearing without
  /// a surrounding key name.
  static void registerSensitiveValue(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.length < 4) return;
    var changed = false;
    // Skip verbatim registration of multi-KB YAML/text blobs; extract embedded
    // proxy URIs, HTTP(S) URLs, and key-value secrets instead (STAB-04).
    if (trimmed.length > _maxVerbatimSecretLength) {
      for (final m in _proxyUriRe.allMatches(trimmed)) {
        final full = m.group(0);
        if (full != null) changed = _addDynamicSecret(full) || changed;
      }
      for (final m in _urlWithQueryOrUserInfoRe.allMatches(trimmed)) {
        final full = m.group(0);
        if (full != null) {
          final uri = Uri.tryParse(full);
          if (uri != null &&
              (uri.hasQuery || uri.userInfo.isNotEmpty || uri.hasFragment)) {
            changed = _addDynamicSecret(full) || changed;
            if (uri.query.isNotEmpty) {
              changed = _addDynamicSecret(uri.query) || changed;
            }
            if (uri.userInfo.isNotEmpty) {
              changed = _addDynamicSecret(uri.userInfo) || changed;
            }
            for (final entry in uri.queryParameters.entries) {
              final k = entry.key.toLowerCase();
              final v = entry.value.trim();
              if ((_sensitiveQueryKeys.contains(k) && v.length >= 8) ||
                  v.length >= 20) {
                changed = _addDynamicSecret(v) || changed;
              }
            }
          }
        }
      }
      if (changed) _cachedSortedDynamicSecrets = null;
      return;
    }

    changed = _addDynamicSecret(trimmed);
    // Also register URL parts & individual sensitive query parameter values.
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.hasScheme && uri.hasAuthority) {
      if (uri.query.isNotEmpty) {
        changed = _addDynamicSecret(uri.query) || changed;
      }
      if (uri.userInfo.isNotEmpty) {
        changed = _addDynamicSecret(uri.userInfo) || changed;
      }
      if (uri.hasFragment && uri.fragment.trim().length >= 8) {
        changed = _addDynamicSecret(uri.fragment.trim()) || changed;
      }
      for (final entry in uri.queryParameters.entries) {
        final k = entry.key.toLowerCase();
        final v = entry.value.trim();
        if ((_sensitiveQueryKeys.contains(k) && v.length >= 8) ||
            v.length >= 20) {
          changed = _addDynamicSecret(v) || changed;
        }
      }
    }
    if (changed) _cachedSortedDynamicSecrets = null;
  }

  /// Removes a previously registered secret string (for test isolation / sign-out).
  static void unregisterSensitiveValue(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return;
    var changed = _dynamicSensitiveValues.remove(trimmed);
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.hasScheme && uri.hasAuthority) {
      if (uri.query.isNotEmpty) {
        changed = _dynamicSensitiveValues.remove(uri.query) || changed;
      }
      if (uri.userInfo.isNotEmpty) {
        changed = _dynamicSensitiveValues.remove(uri.userInfo) || changed;
      }
      if (uri.hasFragment && uri.fragment.trim().length >= 8) {
        changed =
            _dynamicSensitiveValues.remove(uri.fragment.trim()) || changed;
      }
      for (final entry in uri.queryParameters.entries) {
        final k = entry.key.toLowerCase();
        final v = entry.value.trim();
        if ((_sensitiveQueryKeys.contains(k) && v.length >= 8) ||
            v.length >= 20) {
          changed = _dynamicSensitiveValues.remove(v) || changed;
        }
      }
    }
    if (changed) {
      _cachedSortedDynamicSecrets = null;
    }
  }

  /// Clears all dynamically registered secrets (primarily for tests).
  static void clearRegisteredSecrets() {
    _dynamicSensitiveValues.clear();
    _cachedSortedDynamicSecrets = null;
  }

  static final RegExp _winUserPathRe = RegExp(
    r'''[A-Za-z]:\\Users\\[^\\\s"'<>`]+''',
    caseSensitive: false,
  );
  static final RegExp _posixUserPathRe = RegExp(
    r'''/(?:home|Users)/[^/\s"'<>`]+|/data/user/\d+/[^\s"'<>`]+''',
  );

  /// Scrubs local OS user/app directory paths from logs and diagnostic exports.
  static String scrubUserPaths(String input) {
    if (input.isEmpty) return input;
    var msg = input.replaceAll(_winUserPathRe, r'<USER_DIR>');
    msg = msg.replaceAll(_posixUserPathRe, '<APP_DIR>');
    return msg;
  }

  /// Sanitizes an exception or error message for UI display and persistence:
  /// scrubs secrets, URLs, credentials, AND local user/device paths.
  static String sanitizeError(
    Object error, {
    Iterable<String> extraSecrets = const [],
  }) {
    final msg = redact(error.toString(), extraSecrets: extraSecrets);
    return scrubUserPaths(msg);
  }

  static final RegExp _urlWithQueryOrUserInfoRe = RegExp(
    r'''(https?|wss?|ftp)://([^\s"'<>`]+)''',
    caseSensitive: false,
  );
  static final RegExp _proxyUriRe = RegExp(
    r'''\b(ss|ssr|vmess|vless|trojan|hysteria2?|hy2|tuic|socks5?h?|wg|wireguard|anytls|snell)://([^\s"'<>`]+)''',
    caseSensitive: false,
  );
  static final RegExp _keyValueSecretRe = RegExp(
    r'''(["']?(?:secret|password|passwd|pass|passphrase|token|access[_-]?token|refresh[_-]?token|id[_-]?token|api[_-]?key|api[_-]?token|x-api-key|auth|auth[_-]?str|authorization|proxy-authorization|cookie|set-cookie|uuid|psk|pre[_-]?shared[_-]?key|preshared[_-]?key|private[_-]?key|client[_-]?key|public[_-]?key|short[_-]?id|salamander|obfs[_-]?password|age-secret-key|sub[_-]?url|subscription[_-]?url)["']?\s*[:=]\s*)((?:bearer|basic)\s+)?("[^"\r\n]*"|'[^'\r\n]*'|[^\s"',}\]]+)''',
    caseSensitive: false,
  );
  static final RegExp _emailRe = RegExp(
    r'\b([A-Za-z0-9._%+-])[A-Za-z0-9._%+-]*@([A-Za-z0-9.-]+\.[A-Za-z]{2,})\b',
  );
  static final RegExp _bearerInlineRe = RegExp(
    r'\b(Bearer|Basic)\s+([A-Za-z0-9._~+/=-]{8,})\b',
    caseSensitive: false,
  );

  /// Redacts sensitive values inside [input].
  static String redact(String input, {Iterable<String> extraSecrets = const []}) {
    if (input.isEmpty) return input;
    var out = input;

    // 1. Scrub exact registered & ad-hoc sensitive values first (longest first).
    final List<String> dynamicList;
    if (extraSecrets.isEmpty) {
      dynamicList = _cachedSortedDynamicSecrets ??=
          (_dynamicSensitiveValues.toList(growable: false)
            ..sort((a, b) => b.length.compareTo(a.length)));
    } else {
      dynamicList = <String>{
        ..._dynamicSensitiveValues,
        ...extraSecrets.where((e) => e.trim().length >= 4).map((e) => e.trim()),
      }.toList(growable: false)
        ..sort((a, b) => b.length.compareTo(a.length));
    }
    for (final secret in dynamicList) {
      if (out.contains(secret)) {
        out = out.replaceAll(secret, '[REDACTED]');
      }
    }

    // 2. Scrub proxy share URIs completely beyond scheme.
    final hasScheme = out.contains('://');
    if (hasScheme) {
      out = out.replaceAllMapped(_proxyUriRe, (m) {
        final scheme = m.group(1)!;
        return '$scheme://[REDACTED]';
      });
    }

    // 3. Scrub HTTP(S)/WS(S) URLs that carry userinfo, query parameters,
    //    fragments, or likely subscription/token paths.
    if (hasScheme) {
      out = out.replaceAllMapped(_urlWithQueryOrUserInfoRe, (m) {
        final full = m.group(0)!;
        final scheme = m.group(1)!;
        final uri = Uri.tryParse(full);
        if (uri == null) {
          final slash = full.indexOf('/', scheme.length + 3);
          if (slash > 0) return '${full.substring(0, slash)}/[REDACTED]';
          return '$scheme://[REDACTED]';
        }
        final lowerPath = uri.path.toLowerCase();
        final looksLikeSubPath = lowerPath.contains('sub') ||
            lowerPath.contains('subscribe') ||
            lowerPath.contains('link') ||
            lowerPath.contains('token') ||
            lowerPath.contains('clash') ||
            lowerPath.contains('api/v1/client') ||
            uri.pathSegments.any((seg) => seg.length >= 20);
        final hasSensitiveQuery = uri.query.isNotEmpty;
        final hasUserInfo = uri.userInfo.isNotEmpty;
        final hasFragment = uri.hasFragment;
        if (!hasUserInfo &&
            !hasSensitiveQuery &&
            !hasFragment &&
            !looksLikeSubPath) {
          return full;
        }
        final authority = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
        final userPart = hasUserInfo ? '***:***@' : '';
        final pathPart = looksLikeSubPath ? '/***' : uri.path;
        final queryPart = hasSensitiveQuery ? '?[REDACTED]' : '';
        final fragPart = hasFragment ? '#[REDACTED]' : '';
        return '$scheme://$userPart$authority$pathPart$queryPart$fragPart';
      });
    }

    // 4. Scrub Authorization headers & inline Bearer/Basic tokens.
    if (out.contains(' ')) {
      final lower = out.toLowerCase();
      if (lower.contains('bearer ') || lower.contains('basic ')) {
        out = out.replaceAllMapped(_bearerInlineRe, (m) {
          return '${m.group(1)} [REDACTED]';
        });
      }
    }

    // 5. Scrub structured key=value / key: value secrets.
    if (out.contains(':') || out.contains('=')) {
      out = out.replaceAllMapped(_keyValueSecretRe, (m) {
        final prefix = m.group(1)!;
        final scheme = m.group(2) ?? '';
        final val = m.group(3) ?? '';
        if (val.length >= 2 &&
            ((val.startsWith('"') && val.endsWith('"')) ||
                (val.startsWith("'") && val.endsWith("'")))) {
          final q = val[0];
          return '$prefix$scheme$q[REDACTED]$q';
        }
        return '$prefix$scheme[REDACTED]';
      });
    }

    // 6. Mask email addresses.
    if (out.contains('@')) {
      out = out.replaceAllMapped(_emailRe, (m) {
        return '${m.group(1)}***@${m.group(2)}';
      });
    }

    return out;
  }
}

/// Functional category of a log line for filtering and diagnostics.
enum LogCategory {
  all('全部'),
  core('内核'),
  dns('DNS'),
  node('节点'),
  config('配置'),
  system('系统'),
  local('应用');

  const LogCategory(this.label);
  final String label;

  static LogCategory classify(String message) {
    final lower = message.toLowerCase();
    if (lower.contains('dns') ||
        lower.contains('nameserver') ||
        lower.contains('fake-ip') ||
        lower.contains('servfail') ||
        lower.contains('nxdomain') ||
        lower.contains('doh') ||
        lower.contains('dot') ||
        lower.contains('lookup ')) {
      return LogCategory.dns;
    }
    if (lower.contains('wininet') ||
        lower.contains('系统代理') ||
        lower.contains('tun') ||
        lower.contains('vpn') ||
        lower.contains('wintun') ||
        lower.contains('elevation') ||
        lower.contains('管理员') ||
        lower.contains('clash party') ||
        lower.contains('adapter') ||
        lower.contains('permission denied') ||
        lower.contains('端口冲突')) {
      return LogCategory.system;
    }
    if (lower.contains('yaml') ||
        lower.contains('config') ||
        lower.contains('配置') ||
        lower.contains('rule') ||
        lower.contains('parse error') ||
        lower.contains('invalid') ||
        lower.contains('校验')) {
      return LogCategory.config;
    }
    if (lower.contains('dial ') ||
        lower.contains('proxy') ||
        lower.contains('节点') ||
        lower.contains('测速') ||
        lower.contains('delay') ||
        lower.contains('handshake') ||
        lower.contains('reality') ||
        lower.contains('connection refused') ||
        lower.contains('eof') ||
        lower.contains('timeout') ||
        lower.contains('i/o timeout') ||
        lower.contains('tls')) {
      return LogCategory.node;
    }
    if (lower.contains('core') ||
        lower.contains('flclashcore') ||
        lower.contains('mihomo') ||
        lower.contains('ipc') ||
        lower.contains('pipe') ||
        lower.contains('exitcode') ||
        lower.contains('listen') ||
        lower.contains('restart')) {
      return LogCategory.core;
    }
    return LogCategory.local;
  }
}

/// Diagnostic finding severity.
enum DiagnosticSeverity {
  critical('严重'),
  warning('警告'),
  info('提示');

  const DiagnosticSeverity(this.label);
  final String label;
}

/// Diagnostic category covering the 5 required failure domains.
enum DiagnosticDomain {
  coreError('内核错误'),
  dnsFailure('DNS 故障'),
  nodeFailure('节点故障'),
  configError('配置错误'),
  systemTakeoverError('系统接管错误');

  const DiagnosticDomain(this.label);
  final String label;
}

/// Explicit rollback outcome linked to a configuration apply attempt (`P35-1`).
///
/// Only report a rollback state when backed by an actual apply/rollback result;
/// never assume auto-rollback from a log message alone.
enum ConfigRollbackStatus {
  unknown('未关联回滚记录'),
  notAttempted('未触发回滚'),
  notNeeded('应用前已拦截，无需回滚'),
  succeeded('已实际回滚至先前配置'),
  failed('回滚失败');

  const ConfigRollbackStatus(this.label);
  final String label;
}

/// Actionable diagnostic finding derived strictly from real observed logs/state.
@immutable
class DiagnosticFinding {
  const DiagnosticFinding({
    required this.id,
    required this.domain,
    required this.severity,
    required this.title,
    required this.summary,
    required this.suggestion,
    required this.occurrenceCount,
    required this.lastSeen,
    required this.sampleLine,
    this.rollbackStatus = ConfigRollbackStatus.unknown,
    this.rollbackDetail = '',
  });

  final String id;
  final DiagnosticDomain domain;
  final DiagnosticSeverity severity;
  final String title;
  final String summary;
  final String suggestion;
  final int occurrenceCount;
  final DateTime lastSeen;
  final String sampleLine;
  final ConfigRollbackStatus rollbackStatus;
  final String rollbackDetail;
}

/// Pure, deterministic diagnostics analyzer driven strictly by real logs and
/// runtime error states. Returns an empty list when no issues are present.
class DiagnosticsEngine {
  DiagnosticsEngine._();

  static final List<_DiagnosticPattern> _patterns = [
    _DiagnosticPattern(
      id: 'core_crash_or_exit',
      domain: DiagnosticDomain.coreError,
      severity: DiagnosticSeverity.critical,
      title: '内核异常退出或 IPC 中断',
      summary: '检测到 Mihomo 内核进程意外退出或命名管道/IPC 通信断开。',
      suggestion: '检查日志中的最后一条内核错误，确认未与其他程序冲突后重新启动内核。',
      match: (l) =>
          l.contains('意外退出') ||
          l.contains('exitcode=') ||
          l.contains('ipc 连接中断') ||
          l.contains('ipc_closed') ||
          l.contains('panic:') ||
          l.contains('fatal'),
    ),
    _DiagnosticPattern(
      id: 'core_port_in_use',
      domain: DiagnosticDomain.coreError,
      severity: DiagnosticSeverity.critical,
      title: '本地监听端口被占用',
      summary: '内核尝试绑定的入站端口或控制器端口已被其他进程占用。',
      suggestion: '在「网络与 DNS → 入站端口」更换未占用端口，或关闭冲突进程（请勿未经确认关闭 Clash Party）。',
      match: (l) =>
          l.contains('address already in use') ||
          l.contains('only one usage of each socket') ||
          l.contains('bind:') && l.contains('in use') ||
          l.contains('端口被占用'),
    ),
    _DiagnosticPattern(
      id: 'dns_timeout_or_servfail',
      domain: DiagnosticDomain.dnsFailure,
      severity: DiagnosticSeverity.warning,
      title: 'DNS 解析超时或上游故障',
      summary: '检测到 DNS 上游服务器超时、SERVFAIL 或无法完成域名解析。',
      suggestion: '前往「网络与 DNS → DNS 诊断」测试 UDP/DoT/DoH 连通性，切换可靠上游 DNS 或尝试清空 DNS 缓存。',
      match: (l) =>
          (l.contains('dns') && (l.contains('timeout') || l.contains('fail') || l.contains('error'))) ||
          l.contains('servfail') ||
          l.contains('nxdomain') ||
          l.contains('no such host') ||
          l.contains('server misbehaving'),
    ),
    _DiagnosticPattern(
      id: 'node_dial_failure',
      domain: DiagnosticDomain.nodeFailure,
      severity: DiagnosticSeverity.warning,
      title: '代理节点连接或握手失败',
      summary: '检测到向目标节点建立连接超时、被拒绝或 TLS/认证握手异常。',
      suggestion: '在「节点与代理组」执行单节点测速确认延迟与可用性；检查系统时间误差、TLS 证书与节点配置。',
      match: (l) =>
          l.contains('dial ') &&
              (l.contains('timeout') ||
                  l.contains('refused') ||
                  l.contains('eof') ||
                  l.contains('reset') ||
                  l.contains('error')) ||
          l.contains('tls handshake') ||
          l.contains('authentication failed') ||
          l.contains('proxy error') ||
          l.contains('连接失败/不可用') ||
          l.contains('节点故障'),
    ),
    _DiagnosticPattern(
      id: 'config_validation_error',
      domain: DiagnosticDomain.configError,
      severity: DiagnosticSeverity.critical,
      title: '配置文件校验或解析失败',
      summary: '内核拒绝了 YAML 配置（可能存在语法错误、字段类型错误、重复端口或引用了不存在的策略组）。',
      suggestion: '在「订阅与配置」或「网络与 DNS → YAML 联动」检查报错行号，修复后重新校验应用。',
      match: (l) =>
          l.contains('配置校验失败') ||
          l.contains('yaml:') ||
          l.contains('parse config') ||
          l.contains('config_invalid') ||
          l.contains('unmarshal') ||
          l.contains('not found in proxies') ||
          l.contains('invalid rule') ||
          l.contains('configuration error'),
    ),
    _DiagnosticPattern(
      id: 'system_takeover_error',
      domain: DiagnosticDomain.systemTakeoverError,
      severity: DiagnosticSeverity.warning,
      title: '系统代理 / TUN / VPN 接管异常',
      summary: '检测到系统代理端口冲突、TUN 权限不足或 Android VPN 授权/建隧异常。',
      suggestion: 'Windows 请确认管理员权限与冲突软件（如 Clash Party）；Android 请检查系统 VPN 授权与电池优化设置。',
      match: (l) =>
          l.contains('端口冲突') ||
          l.contains('拒绝覆盖') ||
          l.contains('wininet') && (l.contains('fail') || l.contains('error') || l.contains('冲突')) ||
          l.contains('tun') && (l.contains('fail') || l.contains('error') || l.contains('权限') || l.contains('denied')) ||
          l.contains('vpn') && (l.contains('fail') || l.contains('error') || l.contains('denied') || l.contains('revoked') || l.contains('异常')),
    ),
  ];

  static List<DiagnosticFinding> diagnose(
    Iterable<CoreLogEntry> logs, {
    String? activeCoreError,
    String? activeSystemProxyError,
    String? activeTunOrVpnError,
    ConfigRollbackStatus? configRollbackStatus,
    String? configRollbackDetail,
  }) {
    final buckets = <String, _FindingAccum>{};

    void checkLine(String level, String message, DateTime at) {
      final redacted = LogRedactor.redact(message);
      final lower = redacted.toLowerCase();
      final isProblem = level.toLowerCase() == 'error' ||
          level.toLowerCase() == 'warning' ||
          level.toLowerCase() == 'warn' ||
          lower.contains('failed') ||
          lower.contains('error') ||
          lower.contains('servfail') ||
          lower.contains('refused') ||
          lower.contains('冲突') ||
          lower.contains('失败') ||
          lower.contains('异常');
      if (!isProblem) return;
      for (final p in _patterns) {
        if (p.match(lower)) {
          final acc = buckets.putIfAbsent(p.id, () => _FindingAccum(p, at, redacted));
          acc.count++;
          if (at.isAfter(acc.lastSeen)) {
            acc.lastSeen = at;
            acc.sampleLine = redacted;
          }
        }
      }
    }

    for (final entry in logs) {
      checkLine(entry.level, entry.message, entry.at);
    }

    final now = DateTime.now();
    if (activeCoreError != null && activeCoreError.trim().isNotEmpty) {
      checkLine('error', activeCoreError, now);
    }
    if (activeSystemProxyError != null && activeSystemProxyError.trim().isNotEmpty) {
      checkLine('warning', 'WinINet 系统代理异常：$activeSystemProxyError', now);
    }
    if (activeTunOrVpnError != null && activeTunOrVpnError.trim().isNotEmpty) {
      checkLine('warning', 'TUN/VPN 异常：$activeTunOrVpnError', now);
    }

    final safeRollbackDetail = configRollbackDetail == null
        ? ''
        : LogRedactor.sanitizeError(configRollbackDetail);
    final effectiveRollbackStatus =
        configRollbackStatus ?? ConfigRollbackStatus.unknown;

    String buildSuggestion(_DiagnosticPattern pattern) {
      if (pattern.id != 'config_validation_error') return pattern.suggestion;
      return switch (effectiveRollbackStatus) {
        ConfigRollbackStatus.unknown => pattern.suggestion,
        ConfigRollbackStatus.notAttempted =>
          '${pattern.suggestion}（尚未应用该配置，未触发回滚。）',
        ConfigRollbackStatus.notNeeded =>
          '${pattern.suggestion}（本次仅执行校验或在应用前已拦截，未写入配置且未触发回滚。）',
        ConfigRollbackStatus.succeeded =>
          '${pattern.suggestion}（最近一次配置应用已实际回滚至先前配置。）',
        ConfigRollbackStatus.failed =>
          '${pattern.suggestion}（警告：最近一次配置应用回滚失败，请立即核对当前配置或手动恢复备份。）',
      };
    }

    final result = [
      for (final acc in buckets.values)
        DiagnosticFinding(
          id: acc.pattern.id,
          domain: acc.pattern.domain,
          severity: acc.pattern.severity,
          title: acc.pattern.title,
          summary: acc.pattern.summary,
          suggestion: buildSuggestion(acc.pattern),
          occurrenceCount: acc.count,
          lastSeen: acc.lastSeen,
          sampleLine: acc.sampleLine,
          rollbackStatus: acc.pattern.id == 'config_validation_error'
              ? effectiveRollbackStatus
              : ConfigRollbackStatus.unknown,
          rollbackDetail: acc.pattern.id == 'config_validation_error'
              ? safeRollbackDetail
              : '',
        ),
    ];

    int sevRank(DiagnosticSeverity s) => switch (s) {
      DiagnosticSeverity.critical => 0,
      DiagnosticSeverity.warning => 1,
      DiagnosticSeverity.info => 2,
    };
    result.sort((a, b) {
      final sr = sevRank(a.severity).compareTo(sevRank(b.severity));
      if (sr != 0) return sr;
      return b.occurrenceCount.compareTo(a.occurrenceCount);
    });
    return result;
  }

  /// Generates a privacy-redacted plain-text diagnostic report suitable for export.
  static String formatReport({
    required List<DiagnosticFinding> findings,
    required List<CoreLogEntry> recentLogs,
    String appVersion = kMeridianVersionName,
    String platformLabel = '',
  }) {
    final buf = StringBuffer()
      ..writeln('=== Meridian · 脱敏诊断报告 ===')
      ..writeln('生成时间: ${DateTime.now().toIso8601String()}')
      ..writeln('版本: $appVersion${platformLabel.isNotEmpty ? " ($platformLabel)" : ""}')
      ..writeln('脱敏说明: 已自动移除完整订阅 URL、认证信息、控制器 Secret 与私人字段。')
      ..writeln()
      ..writeln('--- 诊断发现 (${findings.length} 项) ---');
    if (findings.isEmpty) {
      buf.writeln('未检测到内核、DNS、节点、配置或系统接管错误。');
    } else {
      for (final f in findings) {
        buf
          ..writeln('[${f.severity.label}] [${f.domain.label}] ${f.title} (×${f.occurrenceCount})')
          ..writeln('  说明: ${f.summary}')
          ..writeln('  建议: ${f.suggestion}');
        if (f.rollbackStatus != ConfigRollbackStatus.unknown) {
          buf.writeln(
            '  回滚状态: ${f.rollbackStatus.label}${f.rollbackDetail.isNotEmpty ? "（${f.rollbackDetail}）" : ""}',
          );
        }
        buf.writeln(
          '  样本: ${LogRedactor.scrubUserPaths(LogRedactor.redact(f.sampleLine))}',
        );
      }
    }
    buf
      ..writeln()
      ..writeln('--- 最近日志 (${recentLogs.length} 条, 已脱敏) ---');
    for (final e in recentLogs) {
      buf.writeln(
        '[${e.at.toIso8601String()}] [${e.level.toUpperCase()}] ${LogRedactor.scrubUserPaths(LogRedactor.redact(e.message))}',
      );
    }
    return buf.toString();
  }
}

class _DiagnosticPattern {
  const _DiagnosticPattern({
    required this.id,
    required this.domain,
    required this.severity,
    required this.title,
    required this.summary,
    required this.suggestion,
    required this.match,
  });

  final String id;
  final DiagnosticDomain domain;
  final DiagnosticSeverity severity;
  final String title;
  final String summary;
  final String suggestion;
  final bool Function(String lower) match;
}

class _FindingAccum {
  _FindingAccum(this.pattern, this.lastSeen, this.sampleLine);
  final _DiagnosticPattern pattern;
  int count = 0;
  DateTime lastSeen;
  String sampleLine;
}

/// Bounded in-memory + rotating disk log store with unified redaction and UI pause.
class LogStore extends ChangeNotifier {
  LogStore({
    this.logDirPath,
    this.maxMemoryEntries = 2000,
    this.maxDiskFileBytes = 2 * 1024 * 1024, // 2 MiB per file
    this.maxDiskFiles = 3, // core.log + core.1.log + core.2.log (<= 6 MiB total)
  });

  final String? logDirPath;
  int maxMemoryEntries;
  int maxDiskFileBytes;
  int maxDiskFiles;

  final ListQueue<CoreLogEntry> _entries = ListQueue<CoreLogEntry>();
  final ListQueue<CoreLogEntry> _pausedBuffer = ListQueue<CoreLogEntry>();
  final List<String> _pendingDiskLines = <String>[];
  bool _diskFlushScheduled = false;
  Timer? _notifyTimer;
  bool _notifyPending = false;
  bool _paused = false;
  int _droppedCount = 0;
  int _diskBytesWritten = 0;
  bool _diskInitDone = false;
  DateTime? _rotateBackoffUntil;
  Future<void> _diskQueue = Future<void>.value();
  bool _disposed = false;

  bool get isPaused => _paused;
  int get pausedBufferedCount => _pausedBuffer.length;
  int get droppedCount => _droppedCount;
  int get entryCount => _entries.length;
  int get maxTotalDiskBytes => maxDiskFileBytes * maxDiskFiles;

  /// Returns newest-first immutable view of visible log entries.
  List<CoreLogEntry> get entries => List.unmodifiable(_entries);

  /// Sets new memory & disk growth caps immediately and enforces truncation.
  void updateLimits({
    int? maxMemory,
    int? maxFileBytes,
    int? maxFiles,
  }) {
    if (maxMemory != null) maxMemoryEntries = maxMemory.clamp(100, 10000);
    if (maxFileBytes != null) maxDiskFileBytes = maxFileBytes.clamp(64 * 1024, 20 * 1024 * 1024);
    if (maxFiles != null) maxDiskFiles = maxFiles.clamp(1, 10);
    while (_entries.length > maxMemoryEntries) {
      _entries.removeLast();
      _droppedCount++;
    }
    _notify();
  }

  void setPaused(bool paused) {
    if (_paused == paused) return;
    _paused = paused;
    if (!paused && _pausedBuffer.isNotEmpty) {
      // Flush buffered entries in chronological order onto newest-first queue.
      while (_pausedBuffer.isNotEmpty) {
        _entries.addFirst(_pausedBuffer.removeFirst());
        while (_entries.length > maxMemoryEntries) {
          _entries.removeLast();
          _droppedCount++;
        }
      }
    }
    _notify();
  }

  /// Appends a log line after mandatory redaction (unless already marked
  /// [CoreLogEntry.redacted] or [alreadyRedacted] is true).
  /// Updates in-memory entries immediately while coalescing UI notifications.
  void append(CoreLogEntry rawEntry, {bool alreadyRedacted = false}) {
    final safeEntry = (alreadyRedacted || rawEntry.redacted)
        ? (rawEntry.redacted
            ? rawEntry
            : CoreLogEntry(
                at: rawEntry.at,
                level: rawEntry.level,
                message: rawEntry.message,
                redacted: true,
              ))
        : CoreLogEntry(
            at: rawEntry.at,
            level: rawEntry.level,
            message: LogRedactor.redact(rawEntry.message),
            redacted: true,
          );
    if (_paused) {
      _pausedBuffer.addLast(safeEntry);
      while (_pausedBuffer.length > maxMemoryEntries) {
        _pausedBuffer.removeFirst();
        _droppedCount++;
      }
    } else {
      _entries.addFirst(safeEntry);
      while (_entries.length > maxMemoryEntries) {
        _entries.removeLast();
        _droppedCount++;
      }
    }
    _enqueueDiskWrite(safeEntry);
    _scheduleNotify();
  }

  /// Filters entries by level, category, and search query.
  List<CoreLogEntry> filter({
    String level = 'ALL',
    LogCategory category = LogCategory.all,
    String query = '',
  }) {
    final upperLevel = level.toUpperCase();
    final q = query.trim().toLowerCase();
    return _entries.where((e) {
      if (upperLevel != 'ALL' && upperLevel != '全部') {
        final el = e.level.toUpperCase();
        if (upperLevel == 'WARN' || upperLevel == 'WARNING') {
          if (el != 'WARN' && el != 'WARNING') return false;
        } else if (el != upperLevel) {
          return false;
        }
      }
      if (category != LogCategory.all && LogCategory.classify(e.message) != category) {
        return false;
      }
      if (q.isNotEmpty &&
          !e.message.toLowerCase().contains(q) &&
          !e.level.toLowerCase().contains(q)) {
        return false;
      }
      return true;
    }).toList(growable: false);
  }

  /// Clears in-memory log entries (and optionally rotating disk archive files).
  Future<void> clear({bool clearDisk = false}) async {
    _entries.clear();
    _pausedBuffer.clear();
    _pendingDiskLines.clear();
    _droppedCount = 0;
    if (clearDisk && logDirPath != null && logDirPath!.isNotEmpty) {
      await _diskQueue;
      _diskQueue = _diskQueue.then((_) async {
        try {
          final dir = Directory(logDirPath!);
          if (dir.existsSync()) {
            for (final f in await _listArchiveFiles(dir)) {
              try {
                await f.delete();
              } catch (_) {}
            }
          }
          _diskBytesWritten = 0;
        } catch (_) {}
      });
      await _diskQueue;
    }
    _notify();
  }

  /// Returns current total bytes consumed by rotating disk logs.
  Future<int> diskUsageBytes() async {
    if (logDirPath == null || logDirPath!.isEmpty) return 0;
    final dir = Directory(logDirPath!);
    if (!dir.existsSync()) return 0;
    var total = 0;
    for (final f in await _listArchiveFiles(dir)) {
      try {
        total += await f.length();
      } catch (_) {}
    }
    return total;
  }

  /// Exports filtered (or all) redacted logs to [outputPath].
  Future<File> exportToFile(
    String outputPath, {
    List<CoreLogEntry>? subset,
    List<DiagnosticFinding>? findings,
    String appVersion = kMeridianVersionName,
  }) async {
    final target = File(outputPath);
    await target.parent.create(recursive: true);
    final list = subset ?? entries;
    final text = findings != null
        ? DiagnosticsEngine.formatReport(
            findings: findings,
            recentLogs: list,
            appVersion: appVersion,
          )
        : list
            .map(
              (e) =>
                  '[${e.at.toIso8601String()}] [${e.level.toUpperCase()}] ${LogRedactor.scrubUserPaths(LogRedactor.redact(e.message))}',
            )
            .join('\n');
    await target.writeAsString('$text\n', flush: true);
    return target;
  }

  Future<void> flushDisk() async {
    while (_pendingDiskLines.isNotEmpty || _diskFlushScheduled) {
      if (!_diskFlushScheduled) {
        _scheduleDiskFlush();
      }
      await _diskQueue;
    }
    await _diskQueue;
  }

  Future<List<File>> _listArchiveFiles(Directory dir) async {
    final out = <File>[];
    for (var i = 0; i < maxDiskFiles + 5; i++) {
      final name = i == 0 ? 'core.log' : 'core.$i.log';
      final f = File('${dir.path}${Platform.pathSeparator}$name');
      if (f.existsSync()) out.add(f);
    }
    return out;
  }

  void _enqueueDiskWrite(CoreLogEntry entry) {
    final dirPath = logDirPath;
    if (dirPath == null || dirPath.isEmpty) return;
    _pendingDiskLines.add(
      '[${entry.at.toIso8601String()}] [${entry.level.toUpperCase()}] ${entry.message}\n',
    );
    if (!_diskFlushScheduled) {
      _scheduleDiskFlush();
    }
  }

  void _scheduleDiskFlush() {
    final dirPath = logDirPath;
    if (dirPath == null || dirPath.isEmpty) return;
    _diskFlushScheduled = true;
    _diskQueue = _diskQueue.then((_) async {
      try {
        while (_pendingDiskLines.isNotEmpty) {
          final batch = List<String>.from(_pendingDiskLines);
          _pendingDiskLines.clear();
          final dir = Directory(dirPath);
          if (!dir.existsSync()) {
            await dir.create(recursive: true);
          }
          final active = File('$dirPath${Platform.pathSeparator}core.log');
          if (!_diskInitDone) {
            _diskInitDone = true;
            _diskBytesWritten = active.existsSync() ? await active.length() : 0;
          }
          final chunk = StringBuffer();
          var chunkBytes = 0;
          Future<void> flushChunk() async {
            if (chunkBytes == 0) return;
            await active.writeAsString(
              chunk.toString(),
              mode: FileMode.append,
              flush: false,
            );
            _diskBytesWritten += chunkBytes;
            chunk.clear();
            chunkBytes = 0;
          }

          for (final line in batch) {
            final lineBytes = line.length;
            if (_diskBytesWritten + chunkBytes + lineBytes > maxDiskFileBytes) {
              await flushChunk();
              final now = DateTime.now();
              final canRotate = _rotateBackoffUntil == null ||
                  !now.isBefore(_rotateBackoffUntil!);
              if (canRotate) {
                final rotated = await _rotate(dir);
                if (rotated) {
                  _diskBytesWritten = 0;
                  _rotateBackoffUntil = null;
                } else {
                  // Rotation failed (e.g., Windows lock): attempt in-place
                  // truncation before falling back to accurate byte count + backoff.
                  var truncated = false;
                  try {
                    if (active.existsSync()) {
                      await active.writeAsString('', flush: true);
                      _diskBytesWritten = 0;
                      truncated = true;
                    }
                  } catch (_) {}
                  if (!truncated) {
                    _rotateBackoffUntil = now.add(const Duration(seconds: 30));
                    if (active.existsSync()) {
                      try {
                        _diskBytesWritten = await active.length();
                      } catch (_) {}
                    }
                    // Drop excess line while locked so disk cannot grow unbounded.
                    continue;
                  }
                }
              } else {
                // In rotation backoff: avoid unbounded disk growth.
                continue;
              }
            }
            chunk.write(line);
            chunkBytes += lineBytes;
          }
          await flushChunk();
        }
      } catch (_) {
      } finally {
        _diskFlushScheduled = false;
      }
    });
  }

  Future<bool> _rotate(Directory dir) async {
    final active = File('${dir.path}${Platform.pathSeparator}core.log');
    if (maxDiskFiles <= 1) {
      if (!active.existsSync()) return true;
      try {
        await active.writeAsString('', flush: true);
        return true;
      } catch (_) {
        return false;
      }
    }
    final oldest =
        File('${dir.path}${Platform.pathSeparator}core.${maxDiskFiles - 1}.log');
    if (oldest.existsSync()) {
      try {
        await oldest.delete();
      } catch (_) {
        return false;
      }
    }
    for (var i = maxDiskFiles - 2; i >= 1; i--) {
      final src = File('${dir.path}${Platform.pathSeparator}core.$i.log');
      final dst = File('${dir.path}${Platform.pathSeparator}core.${i + 1}.log');
      if (src.existsSync()) {
        try {
          await src.rename(dst.path);
        } catch (_) {
          return false;
        }
      }
    }
    if (active.existsSync()) {
      try {
        await active.rename('${dir.path}${Platform.pathSeparator}core.1.log');
      } catch (_) {
        return false;
      }
    }
    return true;
  }

  void _scheduleNotify() {
    if (_disposed) return;
    _notifyPending = true;
    if (_notifyTimer?.isActive == true) return;
    _notifyTimer = Timer(const Duration(milliseconds: 80), () {
      _notifyTimer = null;
      if (_notifyPending && !_disposed) {
        _notifyPending = false;
        notifyListeners();
      }
    });
  }

  /// Immediately delivers any coalesced log notification.
  void flushPendingNotifications() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    if (_notifyPending && !_disposed) {
      _notifyPending = false;
      notifyListeners();
    }
  }

  void _notify() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _notifyPending = false;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _notifyTimer?.cancel();
    _notifyTimer = null;
    super.dispose();
  }
}
