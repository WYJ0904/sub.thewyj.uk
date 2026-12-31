import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

import 'dns_diagnostics.dart';
import 'ip_lookup.dart';
import 'log_redactor.dart';
import 'mihomo_backend.dart';
import 'mihomo_models.dart';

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
String ensureAndroidRuntimeDns(String rawYaml) {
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
    final doc = loadYamlNode(rawYaml);
    if (doc is YamlMap) {
      final dnsNode = doc['dns'];
      final hasEnabledDns = dnsNode is YamlMap && dnsNode['enable'] == true;
      final needsIpv6 = _yamlHasIpv6ProxyServer(doc) && doc['ipv6'] != true;
      if (hasEnabledDns && !needsIpv6) {
        return rawYaml;
      }
      final editor = YamlEditor(rawYaml);
      if (!hasEnabledDns) {
        editor.update(['dns'], defaultAndroidDns);
      }
      if (needsIpv6) {
        editor.update(['ipv6'], true);
      }
      return editor.toString();
    }
  } catch (_) {
    // Fall through to safe text patch if YamlEditor cannot mutate a flow/anchor doc.
  }

  var result = rawYaml;
  final hasIpv6Literal = RegExp(
    r'''server\s*:\s*["']?\[?[0-9a-fA-F]{0,4}:[0-9a-fA-F:]+:[0-9a-fA-F:]*\]?["']?''',
  ).hasMatch(result);
  if (hasIpv6Literal) {
    final ipv6Line = RegExp(r'^ipv6\s*:\s*false\b', multiLine: true);
    if (ipv6Line.hasMatch(result)) {
      result = result.replaceFirst(ipv6Line, 'ipv6: true');
    } else if (!RegExp(r'^ipv6\s*:', multiLine: true).hasMatch(result)) {
      result = 'ipv6: true\n$result';
    }
  }

  final fallbackBlock = '''

dns:
  enable: true
  ipv6: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter:
    - '*.lan'
    - '*.local'
    - localhost.ptlogin2.qq.com
    - +.msftconnecttest.com
    - +.msftncsi.com
    - time.*.com
    - ntp.*.com
    - +.ntp.org.cn
    - connectivitycheck.gstatic.com
    - +.connectivitycheck.android.com
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver:
    - https://dns.alidns.com/dns-query
    - https://doh.pub/dns-query
    - system
  proxy-server-nameserver:
    - 223.5.5.5
    - 119.29.29.29
    - system
  fallback:
    - https://1.1.1.1/dns-query
    - https://8.8.8.8/dns-query
  fallback-filter:
    geoip: true
    geoip-code: CN
    ipcidr:
      - 240.0.0.0/4
      - 0.0.0.0/32
''';
  if (RegExp(r'^\s*dns\s*:', multiLine: true).hasMatch(result)) {
    return result;
  }
  return '$result$fallbackBlock';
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

  StreamSubscription<dynamic>? _eventSub;
  bool _running = false;
  bool _vpnRunning = false;
  String _vpnStateLabel = 'stopped';
  String _vpnError = '';
  String _activeNetworkLabel = '未监听';
  String? _activeHomeDir;
  String? _activeConfigPath;
  int _activeMixedPort = IsolatedCoreConfig.defaultMixedPort;
  int _nextCallId = 0;

  AndroidVpnConfig _vpnConfig = const AndroidVpnConfig();
  AndroidVpnConfig get vpnConfig => _vpnConfig;
  bool get isVpnRunning => _vpnRunning;
  String get vpnStateLabel => _vpnStateLabel;
  String get vpnError => _vpnError;
  String get activeNetworkLabel => _activeNetworkLabel;
  Stream<Map<String, dynamic>> get vpnStateEvents => _vpnStateEvents.stream;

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
          _vpnStateEvents.add(map);
        } else if (type == 'core_event') {
          final raw = map['payload'] as String?;
          if (raw != null && raw.isNotEmpty) {
            try {
              final decoded = jsonDecode(raw);
              if (decoded is Map && decoded['type'] == 'log') {
                final data = decoded['data'];
                if (data is Map) {
                  _emitLog(
                    (data['LogLevel'] as String?) ?? 'info',
                    (data['Payload'] as String?) ?? '',
                  );
                }
              } else if (decoded is Map && decoded['type'] == 'dns') {
                final data = decoded['data'];
                if (data is Map && !_dnsQueries.isClosed) {
                  _dnsQueries.add(
                    CoreDnsQueryEntry.fromCoreEvent(
                      Map<String, dynamic>.from(data),
                    ),
                  );
                }
              } else if (decoded is Map && decoded['type'] == 'geoUpdate') {
                final data = decoded['data'];
                if (data is Map && !_geoUpdates.isClosed) {
                  _geoUpdates.add(
                    CoreGeoUpdateEvent.fromCoreEvent(
                      Map<String, dynamic>.from(data),
                    ),
                  );
                }
              }
            } catch (_) {}
          }
        } else if (type == 'external_action') {
          _vpnStateEvents.add(map);
        }
      },
      onError: (Object err) {
        _emitLog('warning', '原生事件通道异常：$err');
      },
    );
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

  Future<dynamic> _invoke(String method, [Map<String, dynamic>? params]) async {
    final id = 'and_${++_nextCallId}';
    final req = jsonEncode({
      'id': id,
      'method': method,
      'arguments': params ?? const <String, dynamic>{},
    });
    final raw = await bridge.invokeMethod<String>('invokeMethod', {'payload': req});
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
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

  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    _ensureEventListener();
    _status.add(CoreLifecycleStatus.starting);
    try {
      final initInfo = await bridge.invokeMapMethod<String, dynamic>('initCore');
      _activeHomeDir = (initInfo?['homeDir'] as String?) ?? config.homeDir;
      _activeMixedPort = config.mixedPort;

      // Ensure a valid config.yaml exists inside mihomo_home before quickSetup
      // (FlClashCore's quickSetup opens `<home-dir>/config.yaml` unconditionally).
      final homeDir = Directory(_activeHomeDir!);
      if (!homeDir.existsSync()) {
        await homeDir.create(recursive: true);
      }
      final runtimeConfig = File('${homeDir.path}/config.yaml');
      if (config.configYamlPath != null && config.configYamlPath!.trim().isNotEmpty) {
        final srcFile = File(config.configYamlPath!.trim());
        if (srcFile.existsSync()) {
          final rawYaml = await srcFile.readAsString();
          await runtimeConfig.writeAsString(
            ensureAndroidRuntimeDns(rawYaml),
            flush: true,
          );
          _activeConfigPath = srcFile.path;
        }
      }
      if (!runtimeConfig.existsSync()) {
        await runtimeConfig.writeAsString(
          ensureAndroidRuntimeDns(
            IsolatedCoreConfig.buildIsolatedTestConfigYaml(
              mixedPort: _activeMixedPort,
              mode: initialMode.apiValue,
            ),
          ),
          flush: true,
        );
        _activeConfigPath = runtimeConfig.path;
      } else if (_activeConfigPath == null || _activeConfigPath!.isEmpty) {
        final existingYaml = await runtimeConfig.readAsString();
        final patchedYaml = ensureAndroidRuntimeDns(existingYaml);
        if (patchedYaml != existingYaml) {
          await runtimeConfig.writeAsString(patchedYaml, flush: true);
        }
        _activeConfigPath = runtimeConfig.path;
      }

      final initJson = jsonEncode({
        'home-dir': _activeHomeDir,
        'version': 0,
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
      // apply runtime general overrides live via `config.update` without
      // reloading the YAML or clearing `selected-map`.
      try {
        await patchLiveConfig({
          'mixed-port': _activeMixedPort,
          'allow-lan': false,
          'mode': initialMode.apiValue,
          'log-level': 'info',
          if (_vpnConfig.ipv6) 'ipv6': true,
        });
      } catch (e) {
        _emitLog('warning', 'Android 运行时通用参数更新失败：$e');
      }
      _running = true;
      _status.add(CoreLifecycleStatus.running);
      _emitLog('info', 'Android 内置 Mihomo v1.19.34 内核已启动（端口 $_activeMixedPort）');
    } catch (e) {
      _running = false;
      _status.add(CoreLifecycleStatus.error);
      _emitLog('error', 'Android 内核启动失败：$e');
      rethrow;
    }
  }

  @override
  Future<void> stop() async {
    _status.add(CoreLifecycleStatus.stopping);
    try {
      await stopVpn();
      await bridge.invokeMethod<bool>('stopListener');
    } catch (_) {}
    _running = false;
    _status.add(CoreLifecycleStatus.stopped);
    _emitLog('info', 'Android 内置 Mihomo 内核已停止');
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
    final nextYaml = ensureAndroidRuntimeDns(await source.readAsString());
    await target.parent.create(recursive: true);
    await target.writeAsString(nextYaml, flush: true);

    final setupJson = jsonEncode({
      'selected-map': selectedMap,
      'options': {
        'test-url': 'https://www.gstatic.com/generate_204',
      },
    });
    final err = await bridge.invokeMethod<String>('quickSetup', {
      'initParams': jsonEncode({'home-dir': home, 'version': 0}),
      'setupParams': setupJson,
    });
    if (err != null && err.isNotEmpty) {
      if (previousYaml != null) {
        await target.writeAsString(previousYaml, flush: true);
        try {
          await bridge.invokeMethod<String>('quickSetup', {
            'initParams': jsonEncode({'home-dir': home, 'version': 0}),
            'setupParams': setupJson,
          });
        } catch (_) {}
      }
      throw MihomoCoreException('apply_failed', err);
    }
    try {
      await patchLiveConfig({
        'mixed-port': _activeMixedPort,
        'allow-lan': false,
        if (_vpnConfig.ipv6) 'ipv6': true,
      });
    } catch (_) {}
    _activeConfigPath = configYamlPath;
  }

  @override
  Future<void> setMode(MihomoMode mode) async {
    await _invoke('config.update', {'mode': mode.apiValue});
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
    final prev = target.existsSync() ? await target.readAsString() : null;
    await target.writeAsString(ensureAndroidRuntimeDns(raw), flush: true);
    final setupJson = jsonEncode({
      'selected-map': selectedMap,
      'options': {
        'test-url': 'https://www.gstatic.com/generate_204',
      },
    });
    final err = await bridge.invokeMethod<String>('quickSetup', {
      'initParams': jsonEncode({'home-dir': home, 'version': 0}),
      'setupParams': setupJson,
    });
    if (err != null && err.isNotEmpty) {
      if (prev != null) {
        await target.writeAsString(prev, flush: true);
        await bridge.invokeMethod<String>('quickSetup', {
          'initParams': jsonEncode({'home-dir': home, 'version': 0}),
          'setupParams': setupJson,
        });
      }
      throw MihomoCoreException('apply_failed', err);
    }
    // Bind/rotate external-controller & secret via config.update (config.setup skips ReCreateServer).
    final ctrlMatch = RegExp(
      r'''^external-controller\s*:\s*["']?([^"'\r\n]*)["']?''',
      multiLine: true,
    ).firstMatch(raw);
    final secretMatch = RegExp(
      r'''^secret\s*:\s*["']?([^"'\r\n]*)["']?''',
      multiLine: true,
    ).firstMatch(raw);
    if (ctrlMatch != null || secretMatch != null) {
      final ctrlAddr = ctrlMatch?.group(1)!.trim() ?? '';
      final ctrlSecret = secretMatch?.group(1)!.trim() ?? '';
      if (ctrlAddr.isNotEmpty) {
        await _invoke('config.update', {'external-controller': ''});
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
      await _invoke('config.update', {
        'external-controller': ctrlAddr,
        'secret': ctrlSecret,
      });
    }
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
      return raw['changed'] == true;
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
      final raw = await _invoke('proxy.testDelay', {
        'proxy-name': proxyName,
        'test-url': testUrl,
        'timeout': timeout.inMilliseconds,
      });
      if (raw == null) return -4;
      if (raw is Map) {
        return (raw['value'] as num?)?.toInt() ?? -2;
      }
      return -2;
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
    await _invoke('provider.update', {'name': name});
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
    await _invoke('geo.update', {'geoType': geoType});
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
      final raw = await _invoke('probe.outboundIp', {
        'proxy-name': proxyName,
        'urls': kFlClashIpSourceUrls,
        'timeout': timeout.inMilliseconds,
      });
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
}
