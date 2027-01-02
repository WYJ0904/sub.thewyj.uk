import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

import 'dns_diagnostics.dart';
import 'ip_lookup.dart';
import 'log_redactor.dart';
import 'mihomo_backend.dart';
import 'mihomo_models.dart';
import 'yaml_config_engine.dart';

bool _yamlHasIpv6ProxyServer(YamlMap doc) {
  final proxies = doc['proxies'];
  if (proxies is! YamlList) return false;
  for (final item in proxies) {
    if (item is YamlMap) {
      final server = item['server']?.toString().trim() ?? '';
      // Unbracketed or bracketed IPv6 literal contains at least two colons.
      if (':'.allMatches(server).length >= 2) {
        return true;
      }
    }
  }
  return false;
}

/// Ensures Android runtime YAML has an enabled `dns` section so `sing_tun`'s
/// hijacked `*:53` queries always reach an active Mihomo DNS resolver instead
/// of returning `ErrIPNotFound` (`SERVFAIL`), and keeps `ipv6: true` when any
/// proxy uses an IPv6 literal server so dual-stack nodes never hit
/// `dns resolve failed: ip version error`.
///
/// - Leaves any config that already sets `dns.enable: true` (and compatible
///   `ipv6`) completely intact.
/// - Only mutates the isolated runtime copy inside `mihomo_home/config.yaml`,
///   never the user's saved subscription file.
String _quoteUnquotedIpv6ServerLines(String rawYaml) {
  final re = RegExp(
    r'^(\s*(?:-\s+)?server\s*:\s*)([0-9a-fA-F:]+)(\s*(?:#.*)?)$',
    multiLine: true,
  );
  return rawYaml.replaceAllMapped(re, (m) {
    final prefix = m.group(1)!;
    final val = m.group(2)!;
    final suffix = m.group(3)!;
    if (!val.contains(':')) return m.group(0)!;
    final parsed = InternetAddress.tryParse(val);
    if (parsed == null || parsed.type != InternetAddressType.IPv6) {
      return m.group(0)!;
    }
    return '$prefix"$val"$suffix';
  });
}

String ensureAndroidRuntimeDns(String rawYaml) {
  final normalizedYaml = _quoteUnquotedIpv6ServerLines(rawYaml);
  const defaultAndroidDns = <String, dynamic>{
    'enable': true,
    'ipv6': true,
    'enhanced-mode': 'fake-ip',
    'fake-ip-range': '198.18.0.1/16',
    'fake-ip-filter': [
      '*.lan',
      '*.local',
      'localhost.ptlogin2.qq.com',
      '+.msftconnecttest.com',
      '+.msftncsi.com',
      'time.*.com',
      'ntp.*.com',
      '+.ntp.org.cn',
      'connectivitycheck.gstatic.com',
      '+.connectivitycheck.android.com',
    ],
    'default-nameserver': ['223.5.5.5', '119.29.29.29'],
    'nameserver': [
      'https://dns.alidns.com/dns-query',
      'https://doh.pub/dns-query',
      'system',
    ],
    'proxy-server-nameserver': ['223.5.5.5', '119.29.29.29', 'system'],
    'fallback': [
      'https://1.1.1.1/dns-query',
      'https://8.8.8.8/dns-query',
    ],
    'fallback-filter': {
      'geoip': true,
      'geoip-code': 'CN',
      'ipcidr': ['240.0.0.0/4', '0.0.0.0/32'],
    },
  };

  try {
    final doc = safeLoadYamlNode(normalizedYaml);
    if (doc is YamlMap) {
      final dnsNode = doc['dns'];
      final hasEnabledDns = dnsNode is YamlMap && dnsNode['enable'] == true;
      final needsIpv6 = _yamlHasIpv6ProxyServer(doc) && doc['ipv6'] != true;
      if (hasEnabledDns && !needsIpv6) {
        return normalizedYaml;
      }
      final editor = YamlEditor(normalizedYaml);
      if (!hasEnabledDns) {
        editor.update(['dns'], defaultAndroidDns);
      }
      if (needsIpv6) {
        editor.update(['ipv6'], true);
      }
      return editor.toString();
    }
  } on YamlException catch (e) {
    throw MihomoCoreException(
      'config_invalid',
      'YAML 语法错误：${LogRedactor.sanitizeError(e.message)}',
    );
  } on FormatException catch (e) {
    throw MihomoCoreException(
      'config_invalid',
      LogRedactor.sanitizeError(e.message),
    );
  } catch (_) {
    // Non-map or uneditable YAML fails closed below instead of regex patching.
  }

  throw const MihomoCoreException(
    'config_invalid',
    '配置文件根节点必须是有效的 YAML 映射对象',
  );
}

bool _isAndroidLoopbackController(String rawAddr) {
  final addr = rawAddr.trim().toLowerCase();
  if (addr.isEmpty) return true;
  if (addr.startsWith('unix:') || addr.startsWith('pipe:')) return false;
  String host = addr;
  if (addr.startsWith('[')) {
    final close = addr.indexOf(']');
    if (close < 0) return false;
    host = addr.substring(1, close);
  } else {
    final colon = addr.lastIndexOf(':');
    if (colon > 0) host = addr.substring(0, colon);
  }
  return host == '127.0.0.1' || host == '::1' || host == 'localhost';
}

Object? _androidYamlPlain(Object? value) {
  if (value is YamlMap) {
    return <String, Object?>{
      for (final e in value.entries) e.key.toString(): _androidYamlPlain(e.value),
    };
  }
  if (value is YamlList) {
    return <Object?>[for (final e in value) _androidYamlPlain(e)];
  }
  return value;
}

String _enforceAndroidIsolatedSafety(
  String rawYaml, {
  required int mixedPort,
  required MihomoMode mode,
  required bool enableIpv6,
}) {
  final withDns = ensureAndroidRuntimeDns(rawYaml);
  final normalized = withDns.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final YamlNode node;
  try {
    node = safeLoadYamlNode(normalized);
  } on YamlException catch (e) {
    throw MihomoCoreException(
      'config_invalid',
      'YAML 语法错误：${LogRedactor.sanitizeError(e.message)}',
    );
  } on FormatException catch (e) {
    throw MihomoCoreException(
      'config_invalid',
      LogRedactor.sanitizeError(e.message),
    );
  }
  if (node is! YamlMap) {
    throw const MihomoCoreException('config_invalid', '配置文件根节点必须是 YAML 映射对象');
  }

  final editor = YamlEditor(normalized);
  for (final dropKey in const [
    'port',
    'socks-port',
    'redir-port',
    'tproxy-port',
    'external-controller',
    'external-controller-tls',
    'external-controller-unix',
    'external-controller-pipe',
    'external-ui',
    'external-ui-url',
    'secret',
    'authentication',
    'listeners',
  ]) {
    if (node.containsKey(dropKey)) {
      try {
        editor.remove([dropKey]);
      } catch (_) {}
    }
  }
  editor.update(['mixed-port'], mixedPort);
  editor.update(['allow-lan'], false);
  editor.update(['bind-address'], '127.0.0.1');
  editor.update(['mode'], mode.apiValue);
  editor.update(['tun'], {'enable': false});
  if (enableIpv6) {
    editor.update(['ipv6'], true);
    if (node['dns'] is YamlMap) {
      editor.update(['dns', 'ipv6'], true);
    }
  }
  return editor.toString();
}

({String yaml, int? mixedPort, String? ctrlAddr, String? ctrlSecret})
_enforceAndroidExactSafety(
  String rawYaml, {
  required MihomoMode mode,
  required bool enableIpv6,
}) {
  final withDns = ensureAndroidRuntimeDns(rawYaml);
  final normalized = withDns.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final node = safeLoadYamlNode(normalized);
  if (node is! YamlMap) {
    throw const MihomoCoreException('config_invalid', '配置文件根节点必须是 YAML 映射对象');
  }
  final secretRaw = node['secret']?.toString().trim() ?? '';
  for (final ctrlKey in const [
    'external-controller',
    'external-controller-tls',
    'external-controller-unix',
    'external-controller-pipe',
  ]) {
    final ctrlVal = node[ctrlKey]?.toString().trim() ?? '';
    if (ctrlVal.isEmpty) continue;
    final isLocal =
        ctrlKey == 'external-controller' && _isAndroidLoopbackController(ctrlVal);
    if (!isLocal && secretRaw.length < 16) {
      throw MihomoCoreException(
        'config_unsafe',
        '拒绝绑定非回环控制接口 ($ctrlKey)：必须同时配置至少 16 字符的 secret',
      );
    }
  }

  final editor = YamlEditor(normalized);
  editor.update(['mode'], mode.apiValue);
  final rawTun = node['tun'];
  if (rawTun is YamlMap && rawTun['enable'] == true) {
    final tunMap = _androidYamlPlain(rawTun) as Map<String, Object?>;
    tunMap['enable'] = false;
    editor.update(['tun'], tunMap);
  }
  if (enableIpv6) {
    editor.update(['ipv6'], true);
    if (node['dns'] is YamlMap) {
      editor.update(['dns', 'ipv6'], true);
    }
  }

  final mixedRaw = node['mixed-port'];
  final mixedPort = mixedRaw is int
      ? mixedRaw
      : int.tryParse(mixedRaw?.toString().trim() ?? '');
  final ctrlAddr = node.containsKey('external-controller')
      ? (node['external-controller']?.toString().trim() ?? '')
      : null;
  final ctrlSecret =
      node.containsKey('secret') ? (node['secret']?.toString().trim() ?? '') : null;

  return (
    yaml: editor.toString(),
    mixedPort: (mixedPort != null && mixedPort > 0 && mixedPort <= 65535)
        ? mixedPort
        : null,
    ctrlAddr: ctrlAddr,
    ctrlSecret: ctrlSecret,
  );
}

/// Installed Android application entry for per-app VPN proxy rules.
@immutable
class AndroidInstalledApp {
  const AndroidInstalledApp({
    required this.packageName,
    required this.label,
    required this.isSystem,
  });

  final String packageName;
  final String label;
  final bool isSystem;
}

/// Per-app VPN access control mode aligned with CMFA & FlClash.
enum AndroidAccessControlMode {
  all('all', '全部应用（自动排除本应用）'),
  accept('accept', '仅允许选定应用'),
  reject('reject', '排除选定应用（绕过 VPN）');

  const AndroidAccessControlMode(this.key, this.label);
  final String key;
  final String label;
}

/// Real Android VPN configuration mirrored to [TheWyjVpnService] (`VpnOptions`).
@immutable
class AndroidVpnConfig {
  const AndroidVpnConfig({
    this.ipv6 = false,
    this.dnsHijacking = true,
    this.allowBypass = true,
    this.bypassPrivateRoutes = true,
    this.mtu = 9000,
    this.stack = 'mips',
    this.congestionController = 'cubic',
    this.accessControlMode = AndroidAccessControlMode.all,
    this.accessControlPackages = const {},
    this.systemProxy = false,
  });

  final bool ipv6;
  final bool dnsHijacking;
  final bool allowBypass;
  final bool bypassPrivateRoutes;
  final int mtu;
  final String stack;
  final String congestionController;
  final AndroidAccessControlMode accessControlMode;
  final Set<String> accessControlPackages;
  final bool systemProxy;

  AndroidVpnConfig copyWith({
    bool? ipv6,
    bool? dnsHijacking,
    bool? allowBypass,
    bool? bypassPrivateRoutes,
    int? mtu,
    String? stack,
    String? congestionController,
    AndroidAccessControlMode? accessControlMode,
    Set<String>? accessControlPackages,
    bool? systemProxy,
  }) {
    return AndroidVpnConfig(
      ipv6: ipv6 ?? this.ipv6,
      dnsHijacking: dnsHijacking ?? this.dnsHijacking,
      allowBypass: allowBypass ?? this.allowBypass,
      bypassPrivateRoutes: bypassPrivateRoutes ?? this.bypassPrivateRoutes,
      mtu: (mtu ?? this.mtu).clamp(1280, 9000),
      stack: stack ?? this.stack,
      congestionController: congestionController ?? this.congestionController,
      accessControlMode: accessControlMode ?? this.accessControlMode,
      accessControlPackages:
          accessControlPackages ?? this.accessControlPackages,
      systemProxy: systemProxy ?? this.systemProxy,
    );
  }

  Map<String, dynamic> toChannelMap({required int port}) => {
    'ipv6': ipv6,
    'dnsHijacking': dnsHijacking,
    'allowBypass': allowBypass,
    'bypassPrivateRoutes': bypassPrivateRoutes,
    'mtu': mtu,
    'stack': stack,
    'congestionController': congestionController,
    'accessControlMode': accessControlMode.key,
    'accessControlPackages': accessControlPackages.toList()..sort(),
    'systemProxy': systemProxy,
    'port': port,
  };
}

/// Real Android backend communicating with the locked `libclash.so`
/// (`FlClash v0.9.5` / `Mihomo v1.19.34`) and native [TheWyjVpnService]
/// over `MethodChannel` + `EventChannel`.
class AndroidMihomoBackend implements MihomoBackend, GeoUpdateEventSource {
  AndroidMihomoBackend({
    this.bridge = const MethodChannel('sub.thewyj.uk.meridian/core_bridge'),
    this.events = const EventChannel('sub.thewyj.uk.meridian/core_events'),
  });

  final MethodChannel bridge;
  final EventChannel events;

  final StreamController<CoreLogEntry> _logs =
      StreamController<CoreLogEntry>.broadcast();
  final StreamController<CoreLifecycleStatus> _status =
      StreamController<CoreLifecycleStatus>.broadcast();
  final StreamController<CoreDnsQueryEntry> _dnsQueries =
      StreamController<CoreDnsQueryEntry>.broadcast();
  final StreamController<CoreGeoUpdateEvent> _geoUpdates =
      StreamController<CoreGeoUpdateEvent>.broadcast();

  @override
  Stream<CoreGeoUpdateEvent> get geoUpdates => _geoUpdates.stream;
  final StreamController<Map<String, dynamic>> _vpnStateEvents =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<Map<String, dynamic>> _devicePrefEvents =
      StreamController<Map<String, dynamic>>.broadcast();

  StreamSubscription<dynamic>? _eventSub;
  bool _running = false;
  bool _starting = false;
  bool _vpnRunning = false;
  String _vpnStateLabel = 'stopped';
  String _vpnError = '';
  String _activeNetworkLabel = '未监听';
  String? _activeHomeDir;
  String? _activeConfigPath;
  int _activeMixedPort = IsolatedCoreConfig.defaultMixedPort;
  int _androidSdkInt = 0;
  int _nextCallId = 0;
  int _tmpSeq = 0;
  MihomoMode _activeMode = MihomoMode.rule;
  Map<String, String> _lastAppliedSelectedMap = const {};

  static const int _maxSpilledResponseBytes = 16 * 1024 * 1024;

  AndroidVpnConfig _vpnConfig = const AndroidVpnConfig();
  AndroidVpnConfig get vpnConfig => _vpnConfig;
  bool get isVpnRunning => _vpnRunning;
  String get vpnStateLabel => _vpnStateLabel;
  String get vpnError => _vpnError;
  String get activeNetworkLabel => _activeNetworkLabel;
  int get androidSdkInt => _androidSdkInt;
  Stream<Map<String, dynamic>> get vpnStateEvents => _vpnStateEvents.stream;
  Stream<Map<String, dynamic>> get devicePrefEvents => _devicePrefEvents.stream;

  /// Attaches the native `EventChannel` listener early (e.g. during startup)
  /// so `vpn_state`, `external_action`, and `device_pref_changed` events are
  /// never missed before the core starts.
  void attachEventChannel() => _ensureEventListener();

  Future<void> _atomicWriteFile(File target, String content) async {
    await target.parent.create(recursive: true);
    final tmp = File(
      '${target.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}_${++_tmpSeq}.tmp',
    );
    try {
      await tmp.writeAsString(content, flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  void updateVpnConfig(AndroidVpnConfig next) {
    _vpnConfig = next;
  }

  @override
  bool get isSupported => Platform.isAndroid;

  @override
  bool get isRunning => _running;

  @override
  int? get corePid => null;

  @override
  String? get activeHomeDir => _activeHomeDir;

  @override
  String? get activeConfigPath => _activeConfigPath;

  @override
  int get activeMixedPort => _activeMixedPort;

  @override
  Stream<CoreLogEntry> get logs => _logs.stream;

  @override
  Stream<CoreLifecycleStatus> get statusStream => _status.stream;

  @override
  Stream<CoreDnsQueryEntry> get dnsQueries => _dnsQueries.stream;

  @override
  SystemCapabilityStatus get systemProxyCapability =>
      const SystemCapabilityStatus(
        available: false,
        enabled: false,
        statusText: 'Android 使用原生 VpnService，不适用桌面系统代理',
      );

  @override
  SystemCapabilityStatus get tunCapability => const SystemCapabilityStatus(
    available: false,
    enabled: false,
    statusText: 'Android 虚拟网卡通过原生 VpnService 管理',
  );

  @override
  SystemCapabilityStatus get vpnServiceCapability => SystemCapabilityStatus(
    available: true,
    enabled: _vpnRunning,
    statusText: _vpnRunning
        ? 'VPN 已连接（$_activeNetworkLabel）'
        : (_vpnError.isNotEmpty ? 'VPN 异常：$_vpnError' : 'VPN 已就绪（未连接）'),
  );

  @override
  SystemCapabilityStatus get networkPermissionCapability =>
      const SystemCapabilityStatus(
        available: true,
        enabled: true,
        statusText: '已声明 INTERNET / VpnService 权限',
      );

  void _ensureEventListener() {
    if (_eventSub != null) return;
    _eventSub = events.receiveBroadcastStream().listen(
      (event) {
        if (event is! Map) return;
        final map = Map<String, dynamic>.from(event);
        final type = map['type'] as String? ?? '';
        if (type == 'vpn_state') {
          _vpnRunning = map['running'] == true;
          _vpnStateLabel = (map['state'] as String?) ?? 'stopped';
          _vpnError = (map['error'] as String?) ?? '';
          _activeNetworkLabel = (map['network'] as String?) ?? '未监听';
          if (!_vpnRunning &&
              (_vpnStateLabel == 'revoked' || _vpnStateLabel == 'error')) {
            _emitLog(
              'warning',
              _vpnError.isNotEmpty
                  ? 'Android VPN 已中断（$_vpnStateLabel）：$_vpnError'
                  : 'Android VPN 状态已变更为 $_vpnStateLabel',
            );
          }
          if (!_vpnStateEvents.isClosed) _vpnStateEvents.add(map);
        } else if (type == 'device_pref_changed') {
          if (!_devicePrefEvents.isClosed) _devicePrefEvents.add(map);
          if (!_vpnStateEvents.isClosed) _vpnStateEvents.add(map);
        } else if (type == 'core_event') {
          final raw = map['payload'] as String?;
          if (raw != null && raw.isNotEmpty) {
            try {
              final decoded = jsonDecode(raw);
              if (decoded is Map && decoded['method'] == 'message') {
                // Unwrap Go messageBatchCall envelope (`{method: "message", arguments: [...]}`).
                final args = decoded['arguments'];
                if (args is List) {
                  for (final item in args) {
                    _dispatchCoreEventItem(item);
                  }
                } else {
                  _dispatchCoreEventItem(args);
                }
              } else {
                // Single-item fallback for existing unit tests / direct events.
                _dispatchCoreEventItem(decoded);
              }
            } catch (_) {}
          }
        } else if (type == 'external_action') {
          if (!_vpnStateEvents.isClosed) _vpnStateEvents.add(map);
        }
      },
      onError: (Object err) {
        _emitLog('warning', '原生事件通道异常：$err');
      },
    );
  }

  void _dispatchCoreEventItem(dynamic item) {
    if (item is! Map) return;
    final eventType = item['type'];
    final data = item['data'];
    if (data is! Map) return;
    if (eventType == 'log') {
      _emitLog(
        (data['log-level'] as String?) ??
            (data['LogLevel'] as String?) ??
            'info',
        (data['payload'] as String?) ??
            (data['Payload'] as String?) ??
            '',
      );
    } else if (eventType == 'dns' && !_dnsQueries.isClosed) {
      _dnsQueries.add(
        CoreDnsQueryEntry.fromCoreEvent(Map<String, dynamic>.from(data)),
      );
    } else if (eventType == 'geoUpdate' && !_geoUpdates.isClosed) {
      _geoUpdates.add(
        CoreGeoUpdateEvent.fromCoreEvent(Map<String, dynamic>.from(data)),
      );
    }
  }

  void _emitLog(String level, String message) {
    if (_logs.isClosed) return;
    _logs.add(
      CoreLogEntry(
        at: DateTime.now(),
        level: level,
        message: LogRedactor.redact(message),
      ),
    );
  }

  Future<dynamic> _invoke(
    String method, [
    Map<String, dynamic>? params,
    Duration callTimeout = const Duration(seconds: 15),
  ]) async {
    final id = 'and_${++_nextCallId}';
    final req = jsonEncode({
      'id': id,
      'method': method,
      'arguments': params ?? const <String, dynamic>{},
    });
    final raw = await bridge
        .invokeMethod<String>('invokeMethod', {'payload': req})
        .timeout(callTimeout);
    if (raw == null || raw.isEmpty) return null;
    dynamic decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      final spilledFile = decoded['file'] as String?;
      if (spilledFile != null && spilledFile.isNotEmpty) {
        final homeDir = _activeHomeDir;
        decoded = await _readSpilledResponseSafely(spilledFile, homeDir);
      }
    }
    if (decoded is Map<String, dynamic>) {
      final err = decoded['error'];
      if (err != null && err.toString().isNotEmpty) {
        if (err is Map) {
          throw MihomoCoreException(
            (err['code'] as String?) ?? 'rpc_error',
            (err['message'] as String?) ?? err.toString(),
          );
        }
        throw MihomoCoreException('rpc_error', err.toString());
      }
      return decoded.containsKey('result') ? decoded['result'] : decoded['data'];
    }
    return decoded;
  }

  static Future<dynamic> _readSpilledResponseSafely(
    String spilledFilePath,
    String? homeDir,
  ) {
    return Isolate.run<dynamic>(() async {
      if (homeDir == null || homeDir.isEmpty) {
        throw const MihomoCoreException(
          'spill_denied',
          '拒绝读取未绑定 homeDir 的溢写响应文件',
        );
      }
      final responsesDir =
          Directory('$homeDir${Platform.pathSeparator}responses');
      final file = File(spilledFilePath);
      final rootResolved = responsesDir.resolveSymbolicLinksSync();
      final fileResolved = file.resolveSymbolicLinksSync();
      final rootPrefix = rootResolved.endsWith(Platform.pathSeparator)
          ? rootResolved
          : '$rootResolved${Platform.pathSeparator}';
      if (!fileResolved.startsWith(rootPrefix)) {
        throw const MihomoCoreException(
          'spill_denied',
          '拒绝读取越界溢写响应文件',
        );
      }
      try {
        final stat = await file.stat();
        if (stat.size > _maxSpilledResponseBytes) {
          throw const MihomoCoreException(
            'spill_too_large',
            '溢写响应文件超过 16 MiB 安全上限',
          );
        }
        final content = await file.readAsString();
        return jsonDecode(content);
      } finally {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    });
  }

  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    if (_starting) {
      throw const MihomoCoreException(
        'core_starting',
        'Android 内核正在启动中，请勿重复操作',
      );
    }
    _starting = true;
    _ensureEventListener();
    _status.add(CoreLifecycleStatus.starting);
    try {
      final initInfo = await bridge.invokeMapMethod<String, dynamic>('initCore');
      _activeHomeDir = (initInfo?['homeDir'] as String?) ?? config.homeDir;
      _androidSdkInt = (initInfo?['sdkInt'] as num?)?.toInt() ?? _androidSdkInt;
      _activeMixedPort = config.mixedPort;
      _activeMode = initialMode;

      // Ensure a valid isolated config.yaml exists inside mihomo_home before quickSetup.
      final homeDir = Directory(_activeHomeDir!);
      if (!homeDir.existsSync()) {
        await homeDir.create(recursive: true);
      }
      final runtimeConfig = File('${homeDir.path}/config.yaml');
      if (config.configYamlPath != null && config.configYamlPath!.trim().isNotEmpty) {
        final srcFile = File(config.configYamlPath!.trim());
        if (srcFile.existsSync()) {
          final rawYaml = await srcFile.readAsString();
          final safeYaml = _enforceAndroidIsolatedSafety(
            rawYaml,
            mixedPort: _activeMixedPort,
            mode: _activeMode,
            enableIpv6: _vpnConfig.ipv6,
          );
          await _atomicWriteFile(runtimeConfig, safeYaml);
          _activeConfigPath = srcFile.path;
        }
      }
      if (!runtimeConfig.existsSync()) {
        final safeYaml = _enforceAndroidIsolatedSafety(
          IsolatedCoreConfig.buildIsolatedTestConfigYaml(
            mixedPort: _activeMixedPort,
            mode: _activeMode.apiValue,
          ),
          mixedPort: _activeMixedPort,
          mode: _activeMode,
          enableIpv6: _vpnConfig.ipv6,
        );
        await _atomicWriteFile(runtimeConfig, safeYaml);
        _activeConfigPath = runtimeConfig.path;
      } else if (_activeConfigPath == null || _activeConfigPath!.isEmpty) {
        final existingYaml = await runtimeConfig.readAsString();
        final safeYaml = _enforceAndroidIsolatedSafety(
          existingYaml,
          mixedPort: _activeMixedPort,
          mode: _activeMode,
          enableIpv6: _vpnConfig.ipv6,
        );
        if (safeYaml != existingYaml) {
          await _atomicWriteFile(runtimeConfig, safeYaml);
        }
        _activeConfigPath = runtimeConfig.path;
      }

      final initJson = jsonEncode({
        'home-dir': _activeHomeDir,
        'version': _androidSdkInt,
      });
      final setupJson = jsonEncode({
        'selected-map': selectedMap,
        'options': {
          'test-url': 'https://www.gstatic.com/generate_204',
        },
      });
      final err = await bridge.invokeMethod<String>('quickSetup', {
        'initParams': initJson,
        'setupParams': setupJson,
      });
      if (err != null && err.isNotEmpty) {
        throw MihomoCoreException('quick_setup_failed', err);
      }
      await bridge.invokeMethod<bool>('startListener');
      // `quickSetup` ignores a top-level `config` map in core/protocol.go, so
      // apply runtime general overrides live via `config.update`.
      try {
        await patchLiveConfig({
          'mixed-port': _activeMixedPort,
          'allow-lan': false,
          'mode': _activeMode.apiValue,
          'log-level': 'info',
          if (_vpnConfig.ipv6) 'ipv6': true,
          if (_vpnConfig.ipv6) 'dns': {'ipv6': true},
        });
      } catch (e) {
        _emitLog('warning', 'Android 运行时通用参数更新失败：$e');
      }
      try {
        await _invoke('log.start', const <String, dynamic>{});
      } catch (_) {}
      _lastAppliedSelectedMap = Map<String, String>.from(selectedMap);
      _running = true;
      _status.add(CoreLifecycleStatus.running);
      _emitLog('info', 'Android 内置 Mihomo v1.19.34 内核已启动（端口 $_activeMixedPort，SDK=$_androidSdkInt）');
    } catch (e) {
      _running = false;
      _status.add(CoreLifecycleStatus.error);
      _emitLog('error', 'Android 内核启动失败：${LogRedactor.sanitizeError(e)}');
      rethrow;
    } finally {
      _starting = false;
    }
  }

  @override
  Future<void> stop() async {
    _status.add(CoreLifecycleStatus.stopping);
    try {
      await _invoke('log.stop', const <String, dynamic>{}, const Duration(seconds: 2));
    } catch (_) {}
    try {
      await stopVpn();
      await bridge.invokeMethod<bool>('stopListener');
    } catch (_) {}
    _running = false;
    _status.add(CoreLifecycleStatus.stopped);
    _emitLog('info', 'Android 内置 Mihomo 内核已停止');
  }

  /// Queries native Android app directories (`noBackupDir`, `filesDir`, `cacheDir`).
  Future<Map<String, String>?> getAppDirs() async {
    try {
      final raw = await bridge.invokeMapMethod<String, dynamic>('getAppDirs');
      if (raw == null) return null;
      return {
        for (final e in raw.entries)
          if (e.value != null) e.key: e.value.toString(),
      };
    } catch (_) {
      return null;
    }
  }

  /// Reads persisted native VPN options from SharedPreferences (SSoT with Kotlin Always-On).
  Future<Map<String, dynamic>?> getLastVpnOptions() async {
    try {
      final raw = await bridge.invokeMethod<dynamic>('getLastVpnOptions');
      if (raw is String && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } else if (raw is Map) {
        return Map<String, dynamic>.from(raw);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Saves VPN options back to SharedPreferences so Always-On and Flutter stay in sync.
  Future<bool> saveVpnOptions(AndroidVpnConfig config) async {
    try {
      final payload = jsonEncode(config.toChannelMap(port: _activeMixedPort));
      final ok = await bridge.invokeMethod<bool>(
        'saveVpnOptions',
        {'optionsJson': payload},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// Checks whether this app is currently exempt from Android battery optimizations.
  Future<bool?> isIgnoringBatteryOptimizations() async {
    try {
      return await bridge.invokeMethod<bool>('isIgnoringBatteryOptimizations');
    } catch (_) {
      return null;
    }
  }

  /// Deletes a temporary staged file created by native Android picker/scanner
  /// via the `platform_io` MethodChannel.
  Future<bool> deleteStagedFile(String path) async {
    if (path.trim().isEmpty) return false;
    try {
      const platformIo = MethodChannel('sub.thewyj.uk.meridian/platform_io');
      final ok = await platformIo.invokeMethod<bool>(
        'deleteStagedFile',
        {'path': path},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> prepareVpn() async {
    try {
      final ok = await bridge.invokeMethod<bool>('prepareVpn');
      return ok == true;
    } catch (e) {
      _vpnError = '$e';
      return false;
    }
  }

  Future<({bool started, bool needsPermission, String message})> startVpn() async {
    _ensureEventListener();
    final res = await bridge.invokeMapMethod<String, dynamic>(
      'startVpn',
      _vpnConfig.toChannelMap(port: _activeMixedPort),
    );
    final started = res?['started'] == true;
    final needsPerm = res?['needsPermission'] == true;
    final msg = (res?['message'] as String?) ?? '';
    return (started: started, needsPermission: needsPerm, message: msg);
  }

  Future<void> stopVpn() async {
    try {
      await bridge.invokeMethod<bool>('stopVpn');
    } catch (_) {}
  }

  Future<void> refreshVpnState() async {
    try {
      final map = await bridge.invokeMapMethod<String, dynamic>('getVpnState');
      if (map != null) {
        _vpnRunning = map['running'] == true;
        _vpnStateLabel = (map['state'] as String?) ?? 'stopped';
        _vpnError = (map['error'] as String?) ?? '';
        _activeNetworkLabel = (map['network'] as String?) ?? '未监听';
      }
    } catch (_) {}
  }

  Future<List<AndroidInstalledApp>> listInstalledApps({
    bool includeSystem = false,
  }) async {
    final raw = await bridge.invokeListMethod<dynamic>('getInstalledApps', {
      'includeSystem': includeSystem,
    });
    if (raw == null) return const [];
    final out = <AndroidInstalledApp>[];
    for (final item in raw) {
      if (item is Map) {
        out.add(
          AndroidInstalledApp(
            packageName: (item['packageName'] as String?) ?? '',
            label: (item['label'] as String?) ?? '',
            isSystem: item['isSystem'] == true,
          ),
        );
      }
    }
    return out;
  }

  Future<void> openBatterySettings() async {
    await bridge.invokeMethod<bool>('openBatterySettings');
  }

  /// P22-1: Reads real Android OS status for notification permission, speed
  /// notification flag, and recents visibility. Returns `null` when channel is
  /// unavailable.
  Future<Map<String, dynamic>?> getDevicePrefState() async {
    try {
      final raw = await bridge.invokeMapMethod<String, dynamic>(
        'getDevicePrefState',
      );
      return raw == null ? null : Map<String, dynamic>.from(raw);
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> setNotificationEnabled(bool enabled) async {
    try {
      final raw = await bridge.invokeMapMethod<String, dynamic>(
        'setNotificationEnabled',
        {'enabled': enabled},
      );
      return raw == null
          ? {
              'ok': false,
              'errorCode': 'empty_response',
              'message': 'Android 通知权限接口未返回结果',
            }
          : Map<String, dynamic>.from(raw);
    } catch (_) {
      return {
        'ok': false,
        'errorCode': 'channel_unavailable',
        'message': '当前运行环境未挂载 Android 原生通道',
      };
    }
  }

  Future<Map<String, dynamic>> setSpeedNotificationEnabled(bool enabled) async {
    try {
      final raw = await bridge.invokeMapMethod<String, dynamic>(
        'setSpeedNotificationEnabled',
        {'enabled': enabled},
      );
      return raw == null
          ? {
              'ok': false,
              'errorCode': 'empty_response',
              'message': 'Android 通知栏速率接口未返回结果',
            }
          : Map<String, dynamic>.from(raw);
    } catch (_) {
      return {
        'ok': false,
        'errorCode': 'channel_unavailable',
        'message': '当前运行环境未挂载 Android 原生通道',
      };
    }
  }

  Future<Map<String, dynamic>> setHideRecentsEnabled(bool enabled) async {
    try {
      final raw = await bridge.invokeMapMethod<String, dynamic>(
        'setHideRecentsEnabled',
        {'enabled': enabled},
      );
      return raw == null
          ? {
              'ok': false,
              'errorCode': 'empty_response',
              'message': 'Android 最近任务可见性接口未返回结果',
            }
          : Map<String, dynamic>.from(raw);
    } catch (_) {
      return {
        'ok': false,
        'errorCode': 'channel_unavailable',
        'message': '当前运行环境未挂载 Android 原生通道',
      };
    }
  }

  @override
  Future<void> applyConfig({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {
    final source = File(configYamlPath);
    if (!source.existsSync()) {
      throw MihomoCoreException('config_missing', '配置文件不存在：$configYamlPath');
    }
    final home = _activeHomeDir ?? '';
    final target = File('$home/config.yaml');
    final previousYaml = target.existsSync() ? await target.readAsString() : null;
    final previousSelectedMap = Map<String, String>.from(_lastAppliedSelectedMap);
    final nextYaml = _enforceAndroidIsolatedSafety(
      await source.readAsString(),
      mixedPort: _activeMixedPort,
      mode: _activeMode,
      enableIpv6: _vpnConfig.ipv6,
    );
    await _atomicWriteFile(target, nextYaml);

    final setupJson = jsonEncode({
      'selected-map': selectedMap,
      'options': {
        'test-url': 'https://www.gstatic.com/generate_204',
      },
    });
    final err = await bridge.invokeMethod<String>('quickSetup', {
      'initParams': jsonEncode({'home-dir': home, 'version': _androidSdkInt}),
      'setupParams': setupJson,
    });
    if (err != null && err.isNotEmpty) {
      if (previousYaml != null) {
        await _atomicWriteFile(target, previousYaml);
        try {
          await bridge.invokeMethod<String>('quickSetup', {
            'initParams': jsonEncode({'home-dir': home, 'version': _androidSdkInt}),
            'setupParams': jsonEncode({
              'selected-map': previousSelectedMap,
              'options': {
                'test-url': 'https://www.gstatic.com/generate_204',
              },
            }),
          });
          await patchLiveConfig({
            'mixed-port': _activeMixedPort,
            'allow-lan': false,
            'mode': _activeMode.apiValue,
            if (_vpnConfig.ipv6) 'ipv6': true,
            if (_vpnConfig.ipv6) 'dns': {'ipv6': true},
          });
        } catch (_) {}
      }
      throw MihomoCoreException('apply_failed', err);
    }
    try {
      await patchLiveConfig({
        'mixed-port': _activeMixedPort,
        'allow-lan': false,
        'mode': _activeMode.apiValue,
        if (_vpnConfig.ipv6) 'ipv6': true,
        if (_vpnConfig.ipv6) 'dns': {'ipv6': true},
      });
    } catch (_) {}
    _lastAppliedSelectedMap = Map<String, String>.from(selectedMap);
    _activeConfigPath = configYamlPath;
  }

  @override
  Future<void> setMode(MihomoMode mode) async {
    await _invoke('config.update', {'mode': mode.apiValue});
    _activeMode = mode;
  }

  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {
    // Android manages TUN lifecycle natively via VpnService.
  }

  @override
  Future<void> patchLiveConfig(Map<String, dynamic> patch) async {
    if (patch.isEmpty) return;
    await _invoke('config.update', patch);
    if (patch['mixed-port'] is int) {
      _activeMixedPort = patch['mixed-port'] as int;
    }
  }

  @override
  Future<String?> validateYamlContent(String yaml) async {
    final home = _activeHomeDir;
    if (home == null || home.isEmpty) return 'Android 内核尚未初始化';
    final candidate = File(
      '$home/config.validate.${DateTime.now().microsecondsSinceEpoch}.yaml',
    );
    await candidate.writeAsString(yaml, flush: true);
    try {
      return await validateConfigFile(candidate.path);
    } finally {
      try {
        if (candidate.existsSync()) await candidate.delete();
      } catch (_) {}
    }
  }

  @override
  Future<void> applyConfigExact({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {
    final source = File(configYamlPath);
    if (!source.existsSync()) {
      throw MihomoCoreException('config_missing', '配置文件不存在：$configYamlPath');
    }
    final errMsg = await validateConfigFile(configYamlPath);
    if (errMsg != null && errMsg.trim().isNotEmpty) {
      throw MihomoCoreException('config_invalid', '配置校验失败：$errMsg');
    }
    final home = _activeHomeDir ?? '';
    final target = File('$home/config.yaml');
    final raw = await source.readAsString();
    final checked = _enforceAndroidExactSafety(
      raw,
      mode: _activeMode,
      enableIpv6: _vpnConfig.ipv6,
    );
    final prev = target.existsSync() ? await target.readAsString() : null;
    final prevSelected = Map<String, String>.from(_lastAppliedSelectedMap);
    await _atomicWriteFile(target, checked.yaml);
    final setupJson = jsonEncode({
      'selected-map': selectedMap,
      'options': {
        'test-url': 'https://www.gstatic.com/generate_204',
      },
    });
    final err = await bridge.invokeMethod<String>('quickSetup', {
      'initParams': jsonEncode({'home-dir': home, 'version': _androidSdkInt}),
      'setupParams': setupJson,
    });
    if (err != null && err.isNotEmpty) {
      if (prev != null) {
        await _atomicWriteFile(target, prev);
        try {
          await bridge.invokeMethod<String>('quickSetup', {
            'initParams': jsonEncode({'home-dir': home, 'version': _androidSdkInt}),
            'setupParams': jsonEncode({
              'selected-map': prevSelected,
              'options': {
                'test-url': 'https://www.gstatic.com/generate_204',
              },
            }),
          });
          await patchLiveConfig({
            'mixed-port': _activeMixedPort,
            'mode': _activeMode.apiValue,
          });
        } catch (_) {}
      }
      throw MihomoCoreException('apply_failed', err);
    }
    if (checked.mixedPort != null) {
      _activeMixedPort = checked.mixedPort!;
    }
    // Bind/rotate external-controller & secret via config.update (config.setup skips ReCreateServer).
    if (checked.ctrlAddr != null || checked.ctrlSecret != null) {
      final ctrlAddr = checked.ctrlAddr ?? '';
      final ctrlSecret = checked.ctrlSecret ?? '';
      if (ctrlAddr.isNotEmpty) {
        await _invoke('config.update', {'external-controller': ''});
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
      await _invoke('config.update', {
        'external-controller': ctrlAddr,
        'secret': ctrlSecret,
      });
    }
    _lastAppliedSelectedMap = Map<String, String>.from(selectedMap);
    _activeConfigPath = configYamlPath;
  }

  @override
  Future<CoreProxiesSnapshot> listProxies() async {
    final raw = await _invoke('proxy.list');
    if (raw is! Map<String, dynamic>) return CoreProxiesSnapshot.empty;
    final rawAll = raw['all'];
    final rawProxies = raw['proxies'];
    final groupNames = rawAll is List
        ? rawAll.map((e) => e.toString()).toList(growable: false)
        : const <String>[];
    final items = <String, CoreProxyItem>{};
    if (rawProxies is Map<String, dynamic>) {
      for (final entry in rawProxies.entries) {
        if (entry.value is Map<String, dynamic>) {
          items[entry.key] = CoreProxyItem.fromJson(
            entry.key,
            entry.value as Map<String, dynamic>,
          );
        }
      }
    }
    return CoreProxiesSnapshot(groupNames: groupNames, items: items);
  }

  @override
  Future<bool> selectProxy({
    required String groupName,
    required String proxyName,
  }) async {
    final raw = await _invoke('proxy.select', {
      'group-name': groupName,
      'proxy-name': proxyName,
    });
    if (raw is Map<String, dynamic>) {
      final message = (raw['message'] as String?) ?? '';
      if (message.isNotEmpty) {
        throw MihomoCoreException('select_failed', message);
      }
      final changed = raw['changed'] == true;
      if (changed) {
        _lastAppliedSelectedMap = Map<String, String>.from(_lastAppliedSelectedMap)
          ..[groupName] = proxyName;
      }
      return changed;
    }
    return true;
  }

  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    try {
      final raw = await _invoke(
        'proxy.testDelay',
        {
          'proxy-name': proxyName,
          'test-url': testUrl,
          'timeout': timeout.inMilliseconds,
        },
        timeout + const Duration(seconds: 3),
      );
      if (raw == null) return -4;
      if (raw is Map) {
        return (raw['value'] as num?)?.toInt() ?? -2;
      }
      return -2;
    } on TimeoutException {
      return -1;
    } on MihomoCoreException catch (e) {
      if (e.code == 'timeout') return -1;
      return -2;
    }
  }

  @override
  Future<List<CoreProviderItem>> listProviders() async {
    final raw = await _invoke('provider.list');
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map<String, dynamic>) CoreProviderItem.fromJson(item),
    ];
  }

  @override
  Future<CoreProviderItem?> getProvider(String name) async {
    final raw = await _invoke('provider.get', {'name': name});
    if (raw is Map<String, dynamic>) {
      return CoreProviderItem.fromJson(raw);
    }
    return null;
  }

  @override
  Future<void> updateProvider(String name) async {
    await _invoke(
      'provider.update',
      {'name': name},
      const Duration(seconds: 30),
    );
  }

  @override
  Future<List<CoreRuleItem>> listRules() async {
    final raw = await _invoke('rule.list');
    final list = raw is Map<String, dynamic> ? raw['rules'] : raw;
    if (list is! List) return const [];
    final rules = <CoreRuleItem>[];
    for (var i = 0; i < list.length; i++) {
      final item = list[i];
      if (item is Map<String, dynamic>) {
        rules.add(CoreRuleItem.fromJson(i, item));
      }
    }
    return rules;
  }

  @override
  Future<List<CoreConnectionItem>> listConnections() async {
    final raw = await _invoke('connection.list');
    final list = raw is Map<String, dynamic> ? raw['connections'] : null;
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map<String, dynamic>) CoreConnectionItem.fromJson(item),
    ];
  }

  @override
  Future<void> closeConnection(String id) async {
    await _invoke('connection.close', {'id': id});
  }

  @override
  Future<void> closeAllConnections() async {
    await _invoke('connection.closeAll');
  }

  @override
  Future<void> resetConnections() async {
    await _invoke('connection.reset');
  }

  @override
  Future<CoreTraffic> currentTraffic({bool onlyProxy = false}) async {
    try {
      final raw = await bridge.invokeMethod<String>('getTraffic', {
        'onlyProxy': onlyProxy,
      });
      if (raw == null || raw.isEmpty) return CoreTraffic.zero;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return CoreTraffic.zero;
      return CoreTraffic.fromJson(decoded);
    } catch (e) {
      _emitLog('warning', '读取实时流量失败：${e.runtimeType}');
      return CoreTraffic.zero;
    }
  }

  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async {
    try {
      final raw = await bridge.invokeMethod<String>('getTotalTraffic', {
        'onlyProxy': onlyProxy,
      });
      if (raw == null || raw.isEmpty) return CoreTraffic.zero;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return CoreTraffic.zero;
      return CoreTraffic.fromJson(decoded);
    } catch (e) {
      _emitLog('warning', '读取累计流量失败：${e.runtimeType}');
      return CoreTraffic.zero;
    }
  }

  @override
  Future<CoreMemoryStats> memoryStats() async {
    final raw = await _invoke('core.memory');
    if (raw is Map<String, dynamic>) {
      return CoreMemoryStats.fromJson(raw);
    }
    return CoreMemoryStats.zero;
  }

  @override
  Future<void> clearDnsCache() async {
    await _invoke('dns.clearCache');
  }

  @override
  Future<String?> validateConfigFile(String path) async {
    final data = await _invoke('config.validate', {'path': path});
    final s = data?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }

  @override
  Future<List<List<Map<String, dynamic>>>> decodeShareLinks(
    List<String> lines,
  ) async {
    final raw = await _invoke('shareLink.decode', {'lines': lines});
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is List)
          [
            for (final p in item)
              if (p is Map) Map<String, dynamic>.from(p),
          ]
        else
          const <Map<String, dynamic>>[],
    ];
  }

  @override
  Future<List<String>> encodeShareLinks(
    List<Map<String, dynamic>> proxies,
  ) async {
    final raw = await _invoke('shareLink.encode', {'proxies': proxies});
    if (raw is! List) return const [];
    return [for (final item in raw) (item ?? '').toString()];
  }

  @override
  Future<Map<String, dynamic>?> getProxyDefinition(String name) async {
    final raw = await _invoke('proxy.definition', {'name': name});
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  @override
  Future<void> sideLoadProvider(String name, String data) async {
    await _invoke('provider.sideLoad', {'name': name, 'data': data});
  }

  @override
  Future<void> updateGeoData(String geoType) async {
    await _invoke(
      'geo.update',
      {'type': geoType.trim().toUpperCase()},
      const Duration(seconds: 60),
    );
  }

  @override
  Future<void> updateGeoSettings({
    bool? autoUpdate,
    int? intervalHours,
    Map<String, String>? geoxUrls,
  }) async {
    final params = <String, dynamic>{
      'geo-auto-update': ?autoUpdate,
      'geo-update-interval': ?intervalHours,
      'geox-url': ?geoxUrls,
    };
    if (params.isEmpty) return;
    await _invoke('config.update', params);
  }

  @override
  Future<IpProbeOutcome> probeOutboundIp({
    String proxyName = '',
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (!_running) {
      return probeDirectHttpExit(timeout: timeout);
    }
    try {
      final raw = await _invoke(
        'probe.outboundIp',
        {
          'proxy-name': proxyName,
          'urls': kFlClashIpSourceUrls,
          'timeout': timeout.inMilliseconds,
        },
        timeout + const Duration(seconds: 4),
      );
      if (raw is! Map<String, dynamic>) {
        return const IpProbeOutcome(
          kind: IpProbeOutcomeKind.failed,
          errorDetail: '出口检测返回格式异常',
        );
      }
      final response = CoreOutboundIpResponse.fromJson(raw);
      if (response.isTimeout) {
        return IpProbeOutcome(
          kind: IpProbeOutcomeKind.timeout,
          errorDetail: '出口检测超时',
          coreEpoch: response.coreEpoch,
          routeVersion: response.routeVersion,
        );
      }
      if (response.hasError) {
        return IpProbeOutcome(
          kind: IpProbeOutcomeKind.failed,
          errorDetail: response.error == 'failed'
              ? '无法经由当前出站路径访问公网 IP 检测源'
              : response.error,
          coreEpoch: response.coreEpoch,
          routeVersion: response.routeVersion,
        );
      }
      final parsed = parseCoreOutboundIpResponse(response);
      if (parsed == null) {
        return IpProbeOutcome(
          kind: IpProbeOutcomeKind.failed,
          errorDetail: 'IP 检测源返回格式无法解析或非公网地址',
          coreEpoch: response.coreEpoch,
          routeVersion: response.routeVersion,
        );
      }
      return IpProbeOutcome(
        kind: parsed.hasValidRegion
            ? IpProbeOutcomeKind.verified
            : IpProbeOutcomeKind.unknownRegion,
        info: parsed,
        coreEpoch: response.coreEpoch,
        routeVersion: response.routeVersion,
      );
    } on TimeoutException {
      return const IpProbeOutcome(
        kind: IpProbeOutcomeKind.timeout,
        errorDetail: '出口检测调用超时',
      );
    } on MihomoCoreException catch (e) {
      return IpProbeOutcome(
        kind: IpProbeOutcomeKind.failed,
        errorDetail: e.message,
      );
    }
  }

  /// Cancels the event subscription and closes all broadcast stream controllers.
  Future<void> dispose() async {
    await _eventSub?.cancel();
    _eventSub = null;
    if (!_logs.isClosed) await _logs.close();
    if (!_status.isClosed) await _status.close();
    if (!_dnsQueries.isClosed) await _dnsQueries.close();
    if (!_geoUpdates.isClosed) await _geoUpdates.close();
    if (!_vpnStateEvents.isClosed) await _vpnStateEvents.close();
    if (!_devicePrefEvents.isClosed) await _devicePrefEvents.close();
  }
}
