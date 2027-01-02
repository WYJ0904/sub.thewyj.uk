import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

import 'android_mihomo_backend.dart';
import 'dns_diagnostics.dart';
import 'ip_lookup.dart';
import 'log_redactor.dart';
import 'mihomo_models.dart';
import 'win32_named_pipe.dart';
import 'yaml_config_engine.dart';

/// Structured `geoUpdate` event pushed by the locked Go core (`FlClash/core/geo.go`).
@immutable
class CoreGeoUpdateEvent {
  const CoreGeoUpdateEvent({
    required this.geoType,
    required this.updating,
    required this.skipped,
    this.error = '',
    this.at,
  });

  final String geoType;
  final bool updating;
  final bool skipped;
  final String error;
  final DateTime? at;

  factory CoreGeoUpdateEvent.fromCoreEvent(Map<String, dynamic> data) =>
      CoreGeoUpdateEvent(
        geoType: ((data['type'] ?? data['Type']) as String? ?? '')
            .trim()
            .toUpperCase(),
        updating: (data['updating'] ?? data['Updating']) == true,
        skipped: (data['skipped'] ?? data['Skipped']) == true,
        error: ((data['error'] ?? data['Error']) as String?) ?? '',
        at: DateTime.now().toUtc(),
      );
}

/// Optional interface implemented by backends that stream `geoUpdate` events.
/// Kept separate from [MihomoBackend] so existing test stubs remain compatible.
abstract interface class GeoUpdateEventSource {
  Stream<CoreGeoUpdateEvent> get geoUpdates;
}

/// Exception thrown by the real Mihomo / FlClashCore IPC adapter.
class MihomoCoreException implements Exception {
  const MihomoCoreException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'MihomoCoreException($code): $message';
}

/// Abstract backend interface for real Mihomo core operations.
/// Allows clean unit testing of [CoreSessionController] without spawning a
/// live core process, while production Windows uses [FlClashCoreDesktopBackend].
abstract interface class MihomoBackend {
  bool get isSupported;
  bool get isRunning;
  int? get corePid;
  String? get activeHomeDir;
  String? get activeConfigPath;
  int get activeMixedPort;

  Stream<CoreLogEntry> get logs;
  Stream<CoreLifecycleStatus> get statusStream;
  Stream<CoreDnsQueryEntry> get dnsQueries;

  /// Explicitly describes what OS-level integrations are NOT active yet.
  SystemCapabilityStatus get systemProxyCapability;
  SystemCapabilityStatus get tunCapability;
  SystemCapabilityStatus get vpnServiceCapability;
  SystemCapabilityStatus get networkPermissionCapability;

  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  });

  Future<void> stop();

  Future<void> applyConfig({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  });

  Future<void> setMode(MihomoMode mode);

  Future<CoreProxiesSnapshot> listProxies();

  Future<bool> selectProxy({
    required String groupName,
    required String proxyName,
  });

  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  });

  Future<List<CoreProviderItem>> listProviders();

  Future<CoreProviderItem?> getProvider(String name);

  Future<void> updateProvider(String name);

  Future<List<CoreRuleItem>> listRules();

  Future<List<CoreConnectionItem>> listConnections();

  Future<void> closeConnection(String id);

  Future<void> closeAllConnections();

  Future<void> resetConnections();

  Future<CoreTraffic> currentTraffic({bool onlyProxy = false});

  Future<CoreTraffic> totalTraffic({bool onlyProxy = false});

  Future<CoreMemoryStats> memoryStats();

  Future<void> clearDnsCache();

  /// Queries locked Mihomo core `config.validate` for a YAML file path.
  /// Returns `null` when valid, or the error string when invalid.
  Future<String?> validateConfigFile(String path);

  /// Uses locked Mihomo core `shareLink.decode` to convert URI lines to proxy maps.
  Future<List<List<Map<String, dynamic>>>> decodeShareLinks(List<String> lines);

  /// Uses locked Mihomo core `shareLink.encode` to encode proxy maps to URI lines.
  Future<List<String>> encodeShareLinks(List<Map<String, dynamic>> proxies);

  /// Uses locked Mihomo core `proxy.definition` to inspect raw proxy YAML fields.
  Future<Map<String, dynamic>?> getProxyDefinition(String name);

  /// Uses locked Mihomo core `provider.sideLoad` to push local provider content.
  Future<void> sideLoadProvider(String name, String data);

  /// Uses locked Mihomo core `geo.update` (`MMDB` / `ASN` / `GEOIP` / `GEOSITE`).
  Future<void> updateGeoData(String geoType);

  /// Updates GeoX URLs and auto-update settings in the running core.
  Future<void> updateGeoSettings({
    bool? autoUpdate,
    int? intervalHours,
    Map<String, String>? geoxUrls,
  });

  /// Updates the Mihomo `tun` block live (`config.update`).
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig);

  /// Hot-reloads supported top-level parameters via `config.update`.
  Future<void> patchLiveConfig(Map<String, dynamic> patch);

  /// Validates raw YAML content using the real locked Mihomo core (`config.validate`).
  /// Returns `null` when valid, or the core's exact error message.
  Future<String?> validateYamlContent(String yaml);

  /// Validates and applies a user-edited YAML configuration verbatim
  /// (preserving configured DNS, sniffer, ports, bind-address, hosts,
  /// external-controller, etc.) without stripping user settings.
  Future<void> applyConfigExact({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  });

  /// Queries real public IP through the locked Mihomo core (`probe.outboundIp`).
  /// Empty [proxyName] follows tunnel rules/mode; `'DIRECT'` forces direct;
  /// a group name probes that exact group's active outbound exit.
  Future<IpProbeOutcome> probeOutboundIp({
    String proxyName = '',
    Duration timeout = const Duration(seconds: 6),
  });
}

/// Real Windows desktop backend talking directly to the locked `FlClashCore.exe`
/// (`Mihomo v1.19.34`) via FlClash v0.9.5's native Win32 Named Pipe JSON IPC.
///
/// Safety guarantees for Task 07:
/// - Always uses an isolated `homeDir` and isolated `mixedPort` (default 17890);
/// - Always forces `tun.enable = false` in this stage (TUN takeover deferred);
/// - Never modifies Windows WinINet / system proxy registry;
/// - Never attaches to or terminates Clash Party or any unrelated process;
/// - Tracks the exact spawned child PID and confirms termination on [stop].
class FlClashCoreDesktopBackend implements MihomoBackend, GeoUpdateEventSource {
  FlClashCoreDesktopBackend({this._defaultCorePath});

  final String? _defaultCorePath;

  Win32NamedPipeServer? _pipe;
  Process? _process;
  StreamSubscription<Uint8List>? _frameSub;
  StreamSubscription<String?>? _disconnectSub;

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

  final Map<String, Completer<dynamic>> _pending = {};
  Future<void> _frameQueue = Future<void>.value();
  int _pendingAsyncFrameCount = 0;
  int _nextCallId = 0;
  bool _running = false;
  bool _starting = false;
  bool _stopping = false;
  String? _activeHomeDir;
  String? _activeConfigPath;
  int _activeMixedPort = IsolatedCoreConfig.defaultMixedPort;
  MihomoMode _activeMode = MihomoMode.rule;
  Map<String, dynamic>? _activeTunConfig;
  Map<String, String> _lastAppliedSelectedMap = const {};
  int _tmpSeq = 0;

  static const int _maxSpilledResponseBytes = 16 * 1024 * 1024;

  /// Active Meridian-managed TUN config preserved across subscription reloads.
  Map<String, dynamic>? get activeTunConfig =>
      _activeTunConfig == null ? null : Map<String, dynamic>.unmodifiable(_activeTunConfig!);

  /// Whether the user currently has Meridian-managed TUN enabled in this core.
  bool get hasActiveTun =>
      _activeTunConfig != null && _activeTunConfig!['enable'] == true;

  @override
  bool get isSupported => Platform.isWindows;

  @override
  bool get isRunning => _running && _process != null;

  @override
  int? get corePid => _process?.pid;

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
        available: true,
        enabled: false,
        statusText: 'WinINet 系统代理已就绪（独立开关控制）',
      );

  @override
  SystemCapabilityStatus get tunCapability => const SystemCapabilityStatus(
    available: true,
    enabled: false,
    statusText: 'Windows TUN 已就绪（需管理员权限，独立开关控制）',
  );

  @override
  SystemCapabilityStatus get vpnServiceCapability =>
      const SystemCapabilityStatus(
        available: false,
        enabled: false,
        statusText: '桌面端不适用',
      );

  @override
  SystemCapabilityStatus get networkPermissionCapability =>
      const SystemCapabilityStatus(
        available: true,
        enabled: true,
        statusText: '桌面端网络可用',
      );

  static bool _isContainedInDir(String candidatePath, String rootDirPath) {
    try {
      final rootResolved = Directory(rootDirPath)
          .resolveSymbolicLinksSync()
          .replaceAll('\\', '/');
      final candResolved = File(candidatePath)
          .resolveSymbolicLinksSync()
          .replaceAll('\\', '/');
      final rootNorm = rootResolved.endsWith('/') ? rootResolved : '$rootResolved/';
      if (Platform.isWindows) {
        return candResolved.toLowerCase().startsWith(rootNorm.toLowerCase());
      }
      return candResolved.startsWith(rootNorm);
    } catch (_) {
      return false;
    }
  }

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

  String _resolveCoreExecutable(IsolatedCoreConfig config) {
    final installDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      if (config.coreExecutablePath != null &&
          config.coreExecutablePath!.isNotEmpty)
        config.coreExecutablePath!,
      if (_defaultCorePath != null && _defaultCorePath.isNotEmpty)
        _defaultCorePath,
      // Adjacent to app executable in portable/release bundles.
      '$installDir${Platform.pathSeparator}MeridianCore.exe',
      if (kDebugMode) '$installDir${Platform.pathSeparator}FlClashCore.exe',
      // Dev-time locked build location (NEVER used in release builds, CWE-426).
      if (kDebugMode) r'C:\dev\meridian-win-stage\MeridianCore.exe',
      if (kDebugMode) r'C:\dev\flclash-portable-test\FlClashCore.exe',
    ];
    for (final path in candidates) {
      final f = File(path);
      if (!f.existsSync()) continue;
      // In release mode, enforce that default adjacent resolution cannot escape
      // the install directory via symlinks or junctions.
      if (!kDebugMode &&
          config.coreExecutablePath == null &&
          _defaultCorePath == null &&
          !_isContainedInDir(path, installDir)) {
        continue;
      }
      return path;
    }
    throw MihomoCoreException(
      'core_not_found',
      kDebugMode
          ? '未找到已锁定的 Mihomo 内核文件（已检查：${candidates.join("；")}）'
          : '未找到安装目录内的 MeridianCore.exe 内核文件，请重新安装或检查程序完整性',
    );
  }

  /// Ensures GeoIP/GeoSite/ASN assets exist in the isolated homeDir so Mihomo
  /// never fails rule evaluation or tries to download geo databases during startup.
  Future<void> _seedGeoAssets(String homeDir, String coreExePath) async {
    final exeDir = File(coreExePath).parent.path;
    final sources = [
      '$exeDir${Platform.pathSeparator}geo',
      '$exeDir${Platform.pathSeparator}data${Platform.pathSeparator}flutter_assets${Platform.pathSeparator}assets${Platform.pathSeparator}data',
      if (kDebugMode) r'C:\dev\meridian-geo-v1',
      if (kDebugMode)
        r'C:\dev\flclash-portable-test\data\flutter_assets\assets\data',
    ];
    String? sourceDir;
    for (final s in sources) {
      if (Directory(s).existsSync()) {
        sourceDir = s;
        break;
      }
    }
    if (sourceDir == null) return;
    for (final name in const [
      'ASN.mmdb',
      'GEOIP.dat',
      'GEOIP.metadb',
      'GEOSITE.dat',
    ]) {
      final src = File('$sourceDir${Platform.pathSeparator}$name');
      final dst = File('$homeDir${Platform.pathSeparator}$name');
      if (src.existsSync() && !dst.existsSync()) {
        if (!kDebugMode && !_isContainedInDir(src.path, exeDir)) continue;
        await src.copy(dst.path);
      }
    }
  }

  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    if (!isSupported) {
      throw const MihomoCoreException(
        'unsupported_platform',
        '当前平台尚未集成原生 Mihomo 内核适配器',
      );
    }
    if (_starting) {
      throw const MihomoCoreException(
        'core_starting',
        '内核正在启动中，请勿重复操作',
      );
    }
    // Set `_starting` synchronously BEFORE awaiting `stop()` so concurrent
    // calls cannot race through startup.
    _starting = true;
    _stopping = false;
    try {
      if (_running) {
        await stop();
        if (_stopping) {
          throw const MihomoCoreException('stopped', '启动已被停止请求中断');
        }
      }
      _stopping = false;
      _status.add(CoreLifecycleStatus.starting);

      final coreExe = _resolveCoreExecutable(config);
      final homeDir = Directory(config.homeDir);
      if (!homeDir.existsSync()) {
        await homeDir.create(recursive: true);
      }
      await _seedGeoAssets(homeDir.path, coreExe);

      final runtimeConfigFile = File(
        '${homeDir.path}${Platform.pathSeparator}config.yaml',
      );
      if (config.configYamlPath != null &&
          config.configYamlPath!.trim().isNotEmpty) {
        final userFile = File(config.configYamlPath!.trim());
        if (!await userFile.exists()) {
          throw MihomoCoreException(
            'config_missing',
            '配置文件不存在：${LogRedactor.sanitizeError(userFile.path)}',
          );
        }
        final rawYaml = await userFile.readAsString();
        final sanitized = await _enforceIsolatedSafetyOverridesAsync(
          rawYaml,
          mixedPort: config.mixedPort,
          mode: initialMode,
        );
        await _atomicWriteFile(runtimeConfigFile, sanitized);
      } else if (!await runtimeConfigFile.exists()) {
        await _atomicWriteFile(
          runtimeConfigFile,
          IsolatedCoreConfig.buildIsolatedTestConfigYaml(
            mixedPort: config.mixedPort,
            mode: initialMode.apiValue,
          ),
        );
      }

      _activeHomeDir = homeDir.path;
      _activeConfigPath = config.configYamlPath ?? runtimeConfigFile.path;
      _activeMixedPort = config.mixedPort;
      _activeMode = initialMode;
      _activeTunConfig = null;
      _lastAppliedSelectedMap = Map<String, String>.from(selectedMap);

      final csprng = math.Random.secure();
      final randHex = List.generate(
        16,
        (_) => csprng.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      final pipeName = r'\\.\pipe\thewyj-mihomo-' + randHex;

      final pipe = Win32NamedPipeServer(pipeName);
      await pipe.open();
      _pipe = pipe;

      _frameSub = pipe.frames.listen(_handleFrame);
      _disconnectSub = pipe.onDisconnected.listen((reason) {
        if (!_stopping && _running) {
          _running = false;
          _failAllPending(
            MihomoCoreException('ipc_closed', reason ?? '内核 IPC 连接中断'),
          );
          _status.add(CoreLifecycleStatus.error);
          _emitLog('error', reason ?? '内核 IPC 连接中断');
        }
      });

      final proc = await Process.start(
        coreExe,
        [pipeName],
        workingDirectory: homeDir.path,
        runInShell: false,
      );
      _process = proc;
      pipe.setExpectedClientPid(proc.pid);
      proc.stdout.transform(utf8.decoder).listen((chunk) {
        final text = chunk.trim();
        if (text.isNotEmpty) _emitLog('info', LogRedactor.redact(text));
      });
      proc.stderr.transform(utf8.decoder).listen((chunk) {
        final text = chunk.trim();
        if (text.isNotEmpty) _emitLog('warning', LogRedactor.redact(text));
      });
      unawaited(
        proc.exitCode.then((code) {
          if (!_stopping && identical(_process, proc)) {
            _running = false;
            _failAllPending(
              MihomoCoreException('core_exited', '内核意外退出（exitCode=$code）'),
            );
            _status.add(CoreLifecycleStatus.error);
            _emitLog('error', 'FlClashCore 意外退出（exitCode=$code）');
          }
        }),
      );

      await pipe.waitUntilConnected(timeout: const Duration(seconds: 12));

      // Initialize FlClashCore with isolated homeDir
      await _invoke<dynamic>('core.init', {
        'home-dir': homeDir.path,
        'version': 1,
      });

      // Apply config & enforce safe isolated settings (TUN=false, isolated port)
      await _invoke<dynamic>('config.setup', {
        'selected-map': selectedMap,
        'options': {
          'test-url': 'https://www.gstatic.com/generate_204',
          'skip-cert-verify': false,
          'delay-test-timeout': 5000,
          'mitm-capture': false,
        },
      });

      await _invoke<dynamic>('config.update', {
        'mixed-port': config.mixedPort,
        'allow-lan': false,
        'mode': initialMode.apiValue,
        'external-controller': config.controllerAddress,
        'tun': {'enable': false},
      });

      await _invoke<dynamic>('listener.start', <String, dynamic>{});
      await _invoke<dynamic>('log.start', <String, dynamic>{});

      _running = true;
      _starting = false;
      _status.add(CoreLifecycleStatus.running);
      _emitLog(
        'info',
        'Meridian Core 已在隔离环境启动（PID=${proc.pid}，端口=127.0.0.1:${config.mixedPort}，TUN=关闭，系统代理=未接管）',
      );
    } catch (e) {
      final wasStopping = _stopping;
      _starting = false;
      await _cleanupResources();
      if (!wasStopping) {
        _status.add(CoreLifecycleStatus.error);
      }
      if (e is MihomoCoreException) rethrow;
      throw MihomoCoreException('start_failed', LogRedactor.sanitizeError(e));
    }
  }

  /// Runs [_enforceIsolatedSafetyOverrides] on a background isolate when
  /// [rawYaml] is large so starting/reloading multi-MB subscriptions never
  /// stalls the Flutter UI thread.
  static Future<String> _enforceIsolatedSafetyOverridesAsync(
    String rawYaml, {
    required int mixedPort,
    required MihomoMode mode,
    Map<String, dynamic>? activeTunConfig,
  }) async {
    if (rawYaml.length < 4096) {
      return _enforceIsolatedSafetyOverrides(
        rawYaml,
        mixedPort: mixedPort,
        mode: mode,
        activeTunConfig: activeTunConfig,
      );
    }
    final tunCopy = activeTunConfig == null
        ? null
        : Map<String, dynamic>.from(activeTunConfig);
    return Isolate.run(
      () => _enforceIsolatedSafetyOverrides(
        rawYaml,
        mixedPort: mixedPort,
        mode: mode,
        activeTunConfig: tunCopy,
      ),
    );
  }

  /// Exposed solely for unit tests to verify YAML safety overrides (such as
  /// session `mode` taking precedence over subscription YAML `mode:`, and
  /// preserving active Meridian-managed TUN config during reloads).
  @visibleForTesting
  static String enforceIsolatedSafetyOverridesForTest(
    String rawYaml, {
    required int mixedPort,
    required MihomoMode mode,
    Map<String, dynamic>? activeTunConfig,
  }) => _enforceIsolatedSafetyOverrides(
    rawYaml,
    mixedPort: mixedPort,
    mode: mode,
    activeTunConfig: activeTunConfig,
  );

  /// Computes a `config.update` hot-reload patch when ONLY hot-reloadable
  /// top-level fields changed between [prevYaml] and [nextYaml]. Returns `null`
  /// if proxies, groups, rules, providers, dns, sniffer, hosts, listeners, or
  /// tun differ (requiring `config.setup`).
  @visibleForTesting
  static Map<String, dynamic>? computeHotReloadPatchIfOnlyGeneralChanged(
    String prevYaml,
    String nextYaml,
  ) {
    try {
      final prevNode = safeLoadYamlNode(prevYaml.replaceAll('\r\n', '\n'));
      final nextNode = safeLoadYamlNode(nextYaml.replaceAll('\r\n', '\n'));
      if (prevNode is! YamlMap || nextNode is! YamlMap) return null;
      const hotKeys = <String>{
        'log-level',
        'ipv6',
        'find-process-mode',
        'tcp-concurrent',
        'unified-delay',
        'mode',
      };
      final allKeys = <String>{
        for (final k in prevNode.keys) k.toString(),
        for (final k in nextNode.keys) k.toString(),
      };
      final patch = <String, dynamic>{};
      for (final key in allKeys) {
        final prevVal = _yamlNodeToPlain(prevNode[key]);
        final nextVal = _yamlNodeToPlain(nextNode[key]);
        if (_deepEquals(prevVal, nextVal)) continue;
        if (!hotKeys.contains(key)) return null;
        if (nextNode.containsKey(key)) {
          patch[key] = nextVal;
        } else {
          return null;
        }
      }
      return patch;
    } catch (_) {
      return null;
    }
  }

  static Object? _yamlNodeToPlain(Object? value) {
    if (value is YamlMap) {
      return <String, Object?>{
        for (final e in value.entries) e.key.toString(): _yamlNodeToPlain(e.value),
      };
    }
    if (value is YamlList) {
      return <Object?>[for (final e in value) _yamlNodeToPlain(e)];
    }
    return value;
  }

  static bool _deepEquals(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a == b) return true;
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final e in a.entries) {
        if (!b.containsKey(e.key)) return false;
        if (!_deepEquals(e.value, b[e.key])) return false;
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_deepEquals(a[i], b[i])) return false;
      }
      return true;
    }
    return false;
  }

  /// Ensures user-supplied YAML files cannot accidentally enable TUN, take over
  /// Clash Party's ports (7890-7892), expose the external controller, or bind LAN
  /// interfaces during isolated runs. Uses parsed YAML enforcement (NOT fragile
  /// line-by-line text matching) so flow maps, comments, or nested keys cannot
  /// bypass the safety boundary.
  static String _enforceIsolatedSafetyOverrides(
    String rawYaml, {
    required int mixedPort,
    required MihomoMode mode,
    Map<String, dynamic>? activeTunConfig,
  }) {
    final normalized = rawYaml.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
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
      'external-controller-tls',
      'external-controller-unix',
      'external-controller-pipe',
      'external-ui',
      'external-ui-url',
      'authentication',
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
    editor.update(['external-controller'], '');
    editor.update(['secret'], '');
    // Preserve Meridian-managed active TUN config during live reloads;
    // otherwise prevent untrusted subscription YAML from enabling TUN.
    if (activeTunConfig != null && activeTunConfig['enable'] == true) {
      editor.update(['tun'], Map<String, dynamic>.from(activeTunConfig));
    } else {
      editor.update(['tun'], {'enable': false});
    }
    return editor.toString();
  }

  @override
  Future<void> stop() async {
    if (!_running && _process == null && _pipe == null) {
      _status.add(CoreLifecycleStatus.stopped);
      return;
    }
    _stopping = true;
    _status.add(CoreLifecycleStatus.stopping);
    try {
      if (_running && _pipe?.isConnected == true) {
        try {
          await _invoke<dynamic>('log.stop', <String, dynamic>{})
              .timeout(const Duration(seconds: 2));
        } catch (_) {}
        try {
          await _invoke<dynamic>('listener.stop', <String, dynamic>{})
              .timeout(const Duration(seconds: 2));
        } catch (_) {}
      }
    } finally {
      await _cleanupResources();
      _running = false;
      _stopping = false;
      _status.add(CoreLifecycleStatus.stopped);
      _emitLog('info', 'FlClashCore 已安全停止并释放进程');
    }
  }

  Future<void> _cleanupResources() async {
    _failAllPending(const MihomoCoreException('stopped', '内核已停止'));
    await _frameSub?.cancel();
    _frameSub = null;
    await _disconnectSub?.cancel();
    _disconnectSub = null;

    final pipe = _pipe;
    _pipe = null;
    if (pipe != null) {
      await pipe.close();
    }
    _activeTunConfig = null;

    final proc = _process;
    _process = null;
    if (proc != null) {
      // Closing the pipe already signals FlClashCore to exit cleanly; wait briefly
      // before terminating the owned child PID explicitly.
      try {
        await proc.exitCode.timeout(const Duration(milliseconds: 1500));
      } on TimeoutException {
        proc.kill();
        try {
          await proc.exitCode.timeout(const Duration(seconds: 3));
        } on TimeoutException {
          proc.kill(ProcessSignal.sigkill);
          try {
            await proc.exitCode.timeout(const Duration(seconds: 2));
          } catch (_) {}
        }
      }
    }
  }

  @override
  Future<void> applyConfig({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {
    _requireRunning();
    final source = File(configYamlPath);
    if (!source.existsSync()) {
      throw MihomoCoreException('config_missing', '配置文件不存在：$configYamlPath');
    }
    final raw = await source.readAsString();
    final preservedTun = _activeTunConfig == null
        ? null
        : Map<String, dynamic>.from(_activeTunConfig!);
    final sanitized = await _enforceIsolatedSafetyOverridesAsync(
      raw,
      mixedPort: _activeMixedPort,
      mode: _activeMode,
      activeTunConfig: preservedTun,
    );
    final homeDir = _activeHomeDir!;
    final target = File('$homeDir${Platform.pathSeparator}config.yaml');
    final previousYaml = target.existsSync() ? await target.readAsString() : null;
    final previousSelectedMap = Map<String, String>.from(_lastAppliedSelectedMap);
    final normPrev = previousYaml?.replaceAll('\r\n', '\n').trim();
    final normNext = sanitized.replaceAll('\r\n', '\n').trim();

    // 1. No substantive change: avoid config.setup, keep connections & TUN intact.
    if (normPrev != null && normPrev == normNext) {
      _activeConfigPath = configYamlPath;
      _emitLog('info', '配置无实质变化，跳过内核重载（保留现有连接、系统代理与 TUN）');
      return;
    }

    final candidate = File('$homeDir${Platform.pathSeparator}config.validate.yaml');
    await _atomicWriteFile(candidate, sanitized);

    try {
      final errMsg = await _invoke<String?>(
        'config.validate',
        {'path': candidate.path},
      );
      if (errMsg != null && errMsg.trim().isNotEmpty) {
        throw MihomoCoreException('config_invalid', '配置校验失败：$errMsg');
      }

      // 2. Prefer hot-reload (`config.update`) when only general runtime fields changed.
      if (previousYaml != null) {
        final hotPatch = computeHotReloadPatchIfOnlyGeneralChanged(
          previousYaml,
          sanitized,
        );
        if (hotPatch != null) {
          await _atomicWriteFile(target, sanitized);
          if (hotPatch.isNotEmpty) {
            await _invoke<dynamic>('config.update', hotPatch);
          }
          _activeConfigPath = configYamlPath;
          _emitLog('info', '已通过热更新应用配置变更（保留现有连接与 TUN）');
          return;
        }
      }

      // 3. Full setup required (proxies/groups/rules/dns changed): back up previous
      // target YAML and roll back if Go `config.setup` rejects (Go otherwise falls
      // back to empty DefaultRawConfig with tun=false!).
      await _atomicWriteFile(target, sanitized);
      try {
        await _invoke<dynamic>('config.setup', {
          'selected-map': selectedMap,
          'options': {
            'test-url': 'https://www.gstatic.com/generate_204',
            'skip-cert-verify': false,
            'delay-test-timeout': 5000,
            'mitm-capture': false,
          },
        });
      } catch (e) {
        if (previousYaml != null) {
          await _atomicWriteFile(target, previousYaml);
          try {
            await _invoke<dynamic>('config.setup', {
              'selected-map': previousSelectedMap,
              'options': {
                'test-url': 'https://www.gstatic.com/generate_204',
                'skip-cert-verify': false,
                'delay-test-timeout': 5000,
                'mitm-capture': false,
              },
            });
            await _invoke<dynamic>('config.update', {
              'mixed-port': _activeMixedPort,
              'allow-lan': false,
              'mode': _activeMode.apiValue,
              if (preservedTun != null && preservedTun['enable'] == true)
                'tun': preservedTun,
            });
          } catch (_) {}
        }
        rethrow;
      }

      // Enforce isolated listener port/LAN policy WITHOUT disabling active TUN.
      final postPatch = <String, dynamic>{
        'mixed-port': _activeMixedPort,
        'allow-lan': false,
        'mode': _activeMode.apiValue,
      };
      if (preservedTun != null && preservedTun['enable'] == true) {
        postPatch['tun'] = preservedTun;
      }
      await _invoke<dynamic>('config.update', postPatch);
      _lastAppliedSelectedMap = Map<String, String>.from(selectedMap);
      _activeConfigPath = configYamlPath;
      _emitLog(
        'info',
        preservedTun != null && preservedTun['enable'] == true
            ? '已加载并校验配置文件（保留当前模式、节点与 TUN 状态）：${LogRedactor.sanitizeError(configYamlPath)}'
            : '已加载并校验配置文件：${LogRedactor.sanitizeError(configYamlPath)}',
      );
    } finally {
      try {
        if (candidate.existsSync()) await candidate.delete();
      } catch (_) {}
    }
  }

  @override
  Future<void> setMode(MihomoMode mode) async {
    _requireRunning();
    await _invoke<dynamic>('config.update', {'mode': mode.apiValue});
    _activeMode = mode;
    _emitLog('info', '已切换内核出站模式：${mode.label} (${mode.apiValue})');
  }

  @override
  Future<CoreProxiesSnapshot> listProxies() async {
    _requireRunning();
    final raw = await _invoke<Map<String, dynamic>>('proxy.list', null);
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
    _requireRunning();
    final raw = await _invoke<Map<String, dynamic>>('proxy.select', {
      'group-name': groupName,
      'proxy-name': proxyName,
    });
    final message = (raw['message'] as String?) ?? '';
    if (message.isNotEmpty) {
      throw MihomoCoreException('select_failed', message);
    }
    final changed = raw['changed'] == true;
    if (changed) {
      _lastAppliedSelectedMap = Map<String, String>.from(_lastAppliedSelectedMap)
        ..[groupName] = proxyName;
    }
    _emitLog('info', '代理组切换：$groupName → $proxyName (changed=$changed)');
    return changed;
  }

  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    _requireRunning();
    try {
      final raw = await _invoke<Map<String, dynamic>?>(
        'proxy.testDelay',
        {
          'proxy-name': proxyName,
          'test-url': testUrl,
          'timeout': timeout.inMilliseconds,
        },
        callTimeout: timeout + const Duration(seconds: 3),
      );
      // FlClashCore returns `null` when all 50 delayTestSlots are busy.
      // Report `-4` (slotBusy) instead of throwing TypeError or lying as timeout.
      if (raw == null) return -4;
      return (raw['value'] as num?)?.toInt() ?? -2;
    } on MihomoCoreException catch (e) {
      if (e.code == 'timeout') return -1;
      return -2;
    }
  }

  @override
  Future<List<CoreProviderItem>> listProviders() async {
    _requireRunning();
    final raw = await _invoke<dynamic>('provider.list', null);
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map<String, dynamic>) CoreProviderItem.fromJson(item),
    ];
  }

  @override
  Future<CoreProviderItem?> getProvider(String name) async {
    _requireRunning();
    final raw = await _invoke<Map<String, dynamic>?>('provider.get', {
      'name': name,
    });
    if (raw == null) return null;
    return CoreProviderItem.fromJson(raw);
  }

  @override
  Future<void> updateProvider(String name) async {
    _requireRunning();
    await _invoke<dynamic>(
      'provider.update',
      {'name': name},
      callTimeout: const Duration(seconds: 30),
    );
    _emitLog('info', '已更新 Provider：$name');
  }

  @override
  Future<List<CoreRuleItem>> listRules() async {
    _requireRunning();
    final raw = await _invoke<dynamic>('rule.list', null);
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
    _requireRunning();
    final raw = await _invoke<Map<String, dynamic>>('connection.list', null);
    final list = raw['connections'];
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map<String, dynamic>) CoreConnectionItem.fromJson(item),
    ];
  }

  @override
  Future<void> closeConnection(String id) async {
    _requireRunning();
    await _invoke<dynamic>('connection.close', {'id': id});
  }

  @override
  Future<void> closeAllConnections() async {
    _requireRunning();
    await _invoke<dynamic>('connection.closeAll', null);
  }

  @override
  Future<void> resetConnections() async {
    _requireRunning();
    await _invoke<dynamic>('connection.reset', null);
  }

  @override
  Future<CoreTraffic> currentTraffic({bool onlyProxy = false}) async {
    _requireRunning();
    final raw = await _invoke<Map<String, dynamic>>(
      'traffic.current',
      {'only-proxy': onlyProxy},
    );
    return CoreTraffic.fromJson(raw);
  }

  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async {
    _requireRunning();
    final raw = await _invoke<Map<String, dynamic>>(
      'traffic.total',
      {'only-proxy': onlyProxy},
    );
    return CoreTraffic.fromJson(raw);
  }

  @override
  Future<CoreMemoryStats> memoryStats() async {
    _requireRunning();
    final raw = await _invoke<Map<String, dynamic>>('core.memory', null);
    return CoreMemoryStats.fromJson(raw);
  }

  @override
  Future<void> clearDnsCache() async {
    _requireRunning();
    await _invoke<dynamic>('dns.clearCache', null);
  }

  @override
  Future<String?> validateConfigFile(String path) async {
    _requireRunning();
    return _invoke<String?>('config.validate', {'path': path});
  }

  @override
  Future<List<List<Map<String, dynamic>>>> decodeShareLinks(
    List<String> lines,
  ) async {
    _requireRunning();
    final raw = await _invoke<dynamic>('shareLink.decode', {'lines': lines});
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
    _requireRunning();
    final raw = await _invoke<dynamic>('shareLink.encode', {'proxies': proxies});
    if (raw is! List) return const [];
    return [for (final item in raw) (item ?? '').toString()];
  }

  @override
  Future<Map<String, dynamic>?> getProxyDefinition(String name) async {
    _requireRunning();
    final raw = await _invoke<Map<String, dynamic>?>('proxy.definition', {
      'name': name,
    });
    return raw == null ? null : Map<String, dynamic>.from(raw);
  }

  @override
  Future<void> sideLoadProvider(String name, String data) async {
    _requireRunning();
    await _invoke<dynamic>('provider.sideLoad', {'name': name, 'data': data});
    _emitLog('info', '已侧载 Provider 数据：$name');
  }

  @override
  Future<void> updateGeoData(String geoType) async {
    _requireRunning();
    await _invoke<dynamic>(
      'geo.update',
      {'type': geoType.toUpperCase()},
      callTimeout: const Duration(seconds: 60),
    );
    _emitLog('info', '已触发 Geo 资源更新：${geoType.toUpperCase()}');
  }

  @override
  Future<void> updateGeoSettings({
    bool? autoUpdate,
    int? intervalHours,
    Map<String, String>? geoxUrls,
  }) async {
    _requireRunning();
    final params = <String, dynamic>{
      'geo-auto-update': ?autoUpdate,
      'geo-update-interval': ?intervalHours,
      if (geoxUrls != null && geoxUrls.isNotEmpty) 'geox-url': geoxUrls,
    };
    if (params.isEmpty) return;
    await _invoke<dynamic>('config.update', params);
    _emitLog('info', '已同步 GeoX 设置至内核');
  }

  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {
    _requireRunning();
    await _invoke<dynamic>('config.update', {'tun': tunConfig});
    if (tunConfig['enable'] == true) {
      _activeTunConfig = Map<String, dynamic>.from(tunConfig);
    } else {
      _activeTunConfig = null;
    }
    _emitLog(
      'info',
      tunConfig['enable'] == true
          ? '已下发 TUN 启用配置（${tunConfig['stack'] ?? 'mixed'}）'
          : '已下发 TUN 关闭配置',
    );
  }

  @override
  Future<void> patchLiveConfig(Map<String, dynamic> patch) async {
    _requireRunning();
    if (patch.isEmpty) return;
    await _invoke<dynamic>('config.update', patch);
    if (patch['mixed-port'] is int) {
      _activeMixedPort = patch['mixed-port'] as int;
    }
    final tunPatch = patch['tun'];
    if (tunPatch is Map) {
      final map = Map<String, dynamic>.from(tunPatch);
      if (map['enable'] == true) {
        _activeTunConfig = map;
      } else if (map['enable'] == false) {
        _activeTunConfig = null;
      }
    }
    final safeKeys = patch.keys.toList()..sort();
    _emitLog('info', '已热更新配置字段：${safeKeys.join(", ")}');
  }

  @override
  Future<String?> validateYamlContent(String yaml) async {
    _requireRunning();
    final homeDir = _activeHomeDir!;
    final candidate = File(
      '$homeDir${Platform.pathSeparator}config.validate.${DateTime.now().microsecondsSinceEpoch}.yaml',
    );
    await candidate.writeAsString(yaml, flush: true);
    try {
      return await _invoke<String?>('config.validate', {'path': candidate.path});
    } finally {
      try {
        if (candidate.existsSync()) await candidate.delete();
      } catch (_) {}
    }
  }

  static bool _isLoopbackControllerAddr(String rawAddr) {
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

  /// Validates YAML invariants for `applyConfigExact()` using parsed YAML
  /// (never regexes): rejects non-loopback controllers lacking a strong secret,
  /// strips unauthorized `tun.enable: true`, and preserves `_activeMode` &
  /// Meridian-owned `_activeTunConfig`.
  static ({String yaml, int? mixedPort, String? ctrlAddr, String? ctrlSecret})
  _enforceExactConfigSafety(
    String rawYaml, {
    required MihomoMode activeMode,
    required Map<String, dynamic>? activeTunConfig,
  }) {
    final normalized = rawYaml.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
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
          ctrlKey == 'external-controller' && _isLoopbackControllerAddr(ctrlVal);
      if (!isLocal && secretRaw.length < 16) {
        throw MihomoCoreException(
          'config_unsafe',
          '拒绝绑定非回环控制接口 ($ctrlKey)：必须同时配置至少 16 字符的 secret',
        );
      }
    }

    final editor = YamlEditor(normalized);
    editor.update(['mode'], activeMode.apiValue);

    final rawTun = node['tun'];
    final ownsTun = activeTunConfig != null && activeTunConfig['enable'] == true;
    if (ownsTun) {
      final mergedTun = Map<String, dynamic>.from(activeTunConfig);
      if (rawTun is YamlMap) {
        for (final entry in rawTun.entries) {
          final k = entry.key.toString();
          if (k != 'enable') {
            mergedTun[k] = _yamlNodeToPlain(entry.value);
          }
        }
      }
      mergedTun['enable'] = true;
      editor.update(['tun'], mergedTun);
    } else if (rawTun is YamlMap && rawTun['enable'] == true) {
      editor.update(['tun', 'enable'], false);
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

  @override
  Future<void> applyConfigExact({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {
    _requireRunning();
    final source = File(configYamlPath);
    if (!source.existsSync()) {
      throw MihomoCoreException(
        'config_missing',
        '配置文件不存在：${LogRedactor.sanitizeError(configYamlPath)}',
      );
    }
    final raw = await source.readAsString();
    final preservedTun = _activeTunConfig == null
        ? null
        : Map<String, dynamic>.from(_activeTunConfig!);
    final checked = _enforceExactConfigSafety(
      raw,
      activeMode: _activeMode,
      activeTunConfig: preservedTun,
    );

    final homeDir = _activeHomeDir!;
    final target = File('$homeDir${Platform.pathSeparator}config.yaml');
    final candidate = File(
      '$homeDir${Platform.pathSeparator}config.exact.validate.${DateTime.now().microsecondsSinceEpoch}.yaml',
    );
    final previousYaml = target.existsSync() ? await target.readAsString() : null;
    final previousSelectedMap = Map<String, String>.from(_lastAppliedSelectedMap);
    await _atomicWriteFile(candidate, checked.yaml);

    try {
      final errMsg = await _invoke<String?>(
        'config.validate',
        {'path': candidate.path},
      );
      if (errMsg != null && errMsg.trim().isNotEmpty) {
        throw MihomoCoreException('config_invalid', '配置校验失败：$errMsg');
      }
      await _atomicWriteFile(target, checked.yaml);
      try {
        await _invoke<dynamic>('config.setup', {
          'selected-map': selectedMap,
          'options': {
            'test-url': 'https://www.gstatic.com/generate_204',
            'skip-cert-verify': false,
            'delay-test-timeout': 5000,
            'mitm-capture': false,
          },
        });
      } catch (e) {
        // Restore previous working runtime config & selections on apply failure.
        if (previousYaml != null) {
          await _atomicWriteFile(target, previousYaml);
          try {
            await _invoke<dynamic>('config.setup', {
              'selected-map': previousSelectedMap,
              'options': {
                'test-url': 'https://www.gstatic.com/generate_204',
                'skip-cert-verify': false,
                'delay-test-timeout': 5000,
                'mitm-capture': false,
              },
            });
            await _invoke<dynamic>('config.update', {
              'mixed-port': _activeMixedPort,
              'mode': _activeMode.apiValue,
              if (preservedTun != null && preservedTun['enable'] == true)
                'tun': preservedTun,
            });
          } catch (_) {}
        }
        rethrow;
      }

      if (checked.mixedPort != null) {
        _activeMixedPort = checked.mixedPort!;
      }
      final postPatch = <String, dynamic>{
        'mode': _activeMode.apiValue,
        if (preservedTun != null && preservedTun['enable'] == true)
          'tun': preservedTun,
      };
      await _invoke<dynamic>('config.update', postPatch);

      // FlClashCore's `config.setup` does not call `route.ReCreateServer`;
      // invoke `config.update` explicitly so external-controller/secret bind live.
      if (checked.ctrlAddr != null || checked.ctrlSecret != null) {
        final ctrlAddr = checked.ctrlAddr ?? '';
        final ctrlSecret = checked.ctrlSecret ?? '';
        if (ctrlAddr.isNotEmpty) {
          await _invoke<dynamic>('config.update', {'external-controller': ''});
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
        await _invoke<dynamic>('config.update', {
          'external-controller': ctrlAddr,
          'secret': ctrlSecret,
        });
      }
      _lastAppliedSelectedMap = Map<String, String>.from(selectedMap);
      _activeConfigPath = configYamlPath;
      _emitLog('info', '已通过内核校验并重载完整配置（保留所有安全扩展字段）');
    } finally {
      try {
        if (candidate.existsSync()) await candidate.delete();
      } catch (_) {}
    }
  }

  @override
  Future<IpProbeOutcome> probeOutboundIp({
    String proxyName = '',
    Duration timeout = const Duration(seconds: 6),
  }) async {
    _requireRunning();
    try {
      final raw = await _invoke<Map<String, dynamic>>(
        'probe.outboundIp',
        {
          'proxy-name': proxyName,
          'urls': kFlClashIpSourceUrls,
          'timeout': timeout.inMilliseconds,
        },
        callTimeout: timeout + const Duration(seconds: 4),
      );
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
        errorDetail: '内核 IPC 检测调用超时',
      );
    } on MihomoCoreException catch (e) {
      return IpProbeOutcome(
        kind: IpProbeOutcomeKind.failed,
        errorDetail: e.message,
      );
    }
  }

  void _requireRunning() {
    if (!isRunning || _pipe == null || !_pipe!.isConnected) {
      throw const MihomoCoreException('not_running', 'Mihomo 内核尚未启动');
    }
  }

  Future<T> _invoke<T>(
    String method,
    Object? arguments, {
    Duration callTimeout = const Duration(seconds: 15),
  }) async {
    final pipe = _pipe;
    if (pipe == null || !pipe.isConnected) {
      throw const MihomoCoreException('ipc_not_ready', 'IPC 通道未连接');
    }
    final id = '${++_nextCallId}';
    final completer = Completer<dynamic>();
    _pending[id] = completer;

    final payload = utf8.encode(
      jsonEncode({
        'id': id,
        'method': method,
        'arguments': arguments,
      }),
    );
    pipe.sendFrame(Uint8List.fromList(payload));

    try {
      final result = await completer.future.timeout(callTimeout);
      return result as T;
    } on TimeoutException {
      _pending.remove(id);
      throw MihomoCoreException('timeout', '内核调用超时：$method');
    }
  }

  void _handleFrame(Uint8List bytes) {
    // Fast path for normal small inline frames when no async decode is in flight.
    if (_pendingAsyncFrameCount == 0 && bytes.length < 65536) {
      Map<String, dynamic> envelope;
      try {
        final decoded = jsonDecode(utf8.decode(bytes));
        if (decoded is! Map<String, dynamic>) return;
        envelope = decoded;
      } catch (_) {
        return;
      }
      final filePath = envelope['file'] as String?;
      if (filePath == null || filePath.isEmpty) {
        _dispatchDecodedEnvelope(envelope);
        return;
      }
      _enqueueAsyncFrame(bytes, spilledFilePath: filePath);
      return;
    }
    _enqueueAsyncFrame(bytes);
  }

  void _enqueueAsyncFrame(Uint8List bytes, {String? spilledFilePath}) {
    final homeDir = _activeHomeDir;
    _pendingAsyncFrameCount++;
    _frameQueue = _frameQueue.then((_) async {
      try {
        final envelope = await _decodeFrameOffThread(
          bytes,
          spilledFilePath,
          homeDir,
        );
        if (envelope != null) {
          _dispatchDecodedEnvelope(envelope);
        }
      } catch (e) {
        _emitLog('warning', 'IPC 响应解码失败：${LogRedactor.sanitizeError(e)}');
      }
    }).whenComplete(() {
      if (_pendingAsyncFrameCount > 0) _pendingAsyncFrameCount--;
    });
  }

  /// Static helper guarantees the `Isolate.run` closure NEVER captures `this`.
  /// Strictly enforces canonical containment inside `<homeDir>\responses\`,
  /// enforces a 16 MiB size cap, and deletes spilled files in `finally`.
  static Future<Map<String, dynamic>?> _decodeFrameOffThread(
    Uint8List bytes,
    String? spilledFilePath,
    String? homeDir,
  ) {
    return Isolate.run<Map<String, dynamic>?>(() async {
      Future<Map<String, dynamic>?> readSpilled(String fp) async {
        if (homeDir == null || homeDir.isEmpty) {
          throw const MihomoCoreException(
            'spill_denied',
            '拒绝读取未绑定 homeDir 的溢写响应文件',
          );
        }
        final responsesDir =
            Directory('$homeDir${Platform.pathSeparator}responses');
        final file = File(fp);
        final rootResolved = responsesDir
            .resolveSymbolicLinksSync()
            .replaceAll('\\', '/');
        final fileResolved =
            file.resolveSymbolicLinksSync().replaceAll('\\', '/');
        final rootPrefix =
            rootResolved.endsWith('/') ? rootResolved : '$rootResolved/';
        final inside = Platform.isWindows
            ? fileResolved.toLowerCase().startsWith(rootPrefix.toLowerCase())
            : fileResolved.startsWith(rootPrefix);
        if (!inside) {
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
          final decoded = jsonDecode(content);
          return decoded is Map<String, dynamic> ? decoded : null;
        } finally {
          try {
            if (await file.exists()) await file.delete();
          } catch (_) {}
        }
      }

      if (spilledFilePath != null && spilledFilePath.isNotEmpty) {
        return readSpilled(spilledFilePath);
      }
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) return null;
      final fp = decoded['file'] as String?;
      if (fp != null && fp.isNotEmpty) {
        return readSpilled(fp);
      }
      return decoded;
    });
  }

  void _dispatchDecodedEnvelope(Map<String, dynamic> envelope) {
    // Async event batch from FlClashCore (`method: "message"`).
    if (envelope['method'] == 'message') {
      final args = envelope['arguments'];
      if (args is List) {
        for (final item in args) {
          _handleEventItem(item);
        }
      } else {
        _handleEventItem(args);
      }
      return;
    }

    final id = envelope['id'] as String?;
    if (id == null) return;
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;

    final err = envelope['error'];
    if (err is Map<String, dynamic>) {
      completer.completeError(
        MihomoCoreException(
          (err['code'] as String?) ?? 'core_error',
          (err['message'] as String?) ?? '未知内核错误',
        ),
      );
      return;
    }
    completer.complete(envelope['result']);
  }

  void _handleEventItem(dynamic item) {
    if (item is! Map<String, dynamic>) return;
    final type = item['type'] as String?;
    final data = item['data'];
    if (type == 'log' && data is Map<String, dynamic>) {
      final level = (data['log-level'] as String?) ??
          (data['LogLevel'] as String?) ??
          'info';
      final msg = (data['payload'] as String?) ??
          (data['Payload'] as String?) ??
          '';
      if (msg.isNotEmpty) _emitLog(level, msg);
    } else if (type == 'dns' && data is Map<String, dynamic>) {
      if (!_dnsQueries.isClosed) {
        _dnsQueries.add(CoreDnsQueryEntry.fromCoreEvent(data));
      }
    } else if (type == 'geoUpdate' && data is Map<String, dynamic>) {
      if (!_geoUpdates.isClosed) {
        _geoUpdates.add(CoreGeoUpdateEvent.fromCoreEvent(data));
      }
    }
  }

  String _redactSecrets(String message) => LogRedactor.redact(message);

  void _emitLog(String level, String message) {
    if (!_logs.isClosed) {
      _logs.add(
        CoreLogEntry(
          at: DateTime.now(),
          level: level,
          message: _redactSecrets(message),
          redacted: true,
        ),
      );
    }
  }

  void _failAllPending(MihomoCoreException error) {
    final copy = Map<String, Completer<dynamic>>.from(_pending);
    _pending.clear();
    for (final c in copy.values) {
      if (!c.isCompleted) c.completeError(error);
    }
  }

  void dispose() {
    unawaited(stop());
    unawaited(_logs.close());
    unawaited(_status.close());
    unawaited(_dnsQueries.close());
    unawaited(_geoUpdates.close());
  }
}

/// Honest placeholder backend used on Android emulator / non-Windows platforms
/// during Task 07 compatibility verification (never fakes running core/VPN).
class UnsupportedPlatformMihomoBackend
    implements MihomoBackend, GeoUpdateEventSource {
  UnsupportedPlatformMihomoBackend({required this.platformReason});

  final String platformReason;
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

  @override
  bool get isSupported => false;

  @override
  bool get isRunning => false;

  @override
  int? get corePid => null;

  @override
  String? get activeHomeDir => null;

  @override
  String? get activeConfigPath => null;

  @override
  int get activeMixedPort => IsolatedCoreConfig.defaultMixedPort;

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
        statusText: '移动端不适用',
      );

  @override
  SystemCapabilityStatus get tunCapability => const SystemCapabilityStatus(
    available: false,
    enabled: false,
    statusText: '移动端使用 VpnService（待后续 Task 接入）',
  );

  @override
  SystemCapabilityStatus get vpnServiceCapability =>
      const SystemCapabilityStatus(
        available: false,
        enabled: false,
        statusText: 'Android 原生 VpnService 与 Mihomo AAR 尚未实现（待后续 Task 接入）',
      );

  @override
  SystemCapabilityStatus get networkPermissionCapability =>
      const SystemCapabilityStatus(
        available: false,
        enabled: false,
        statusText: 'Android 网络权限（INTERNET）与原生内核尚未实现，非网络故障',
      );

  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    throw MihomoCoreException('unsupported_platform', platformReason);
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> applyConfig({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {
    throw MihomoCoreException('unsupported_platform', platformReason);
  }

  @override
  Future<void> setMode(MihomoMode mode) async {
    throw MihomoCoreException('unsupported_platform', platformReason);
  }

  @override
  Future<CoreProxiesSnapshot> listProxies() async => CoreProxiesSnapshot.empty;

  @override
  Future<bool> selectProxy({
    required String groupName,
    required String proxyName,
  }) async {
    throw MihomoCoreException('unsupported_platform', platformReason);
  }

  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  }) async => -2;

  @override
  Future<List<CoreProviderItem>> listProviders() async => const [];

  @override
  Future<CoreProviderItem?> getProvider(String name) async => null;

  @override
  Future<void> updateProvider(String name) async {
    throw MihomoCoreException('not_implemented', platformReason);
  }

  @override
  Future<List<CoreRuleItem>> listRules() async => const [];

  @override
  Future<List<CoreConnectionItem>> listConnections() async => const [];

  @override
  Future<void> closeConnection(String id) async {}

  @override
  Future<void> closeAllConnections() async {}

  @override
  Future<void> resetConnections() async {}

  @override
  Future<CoreTraffic> currentTraffic({bool onlyProxy = false}) async =>
      CoreTraffic.zero;

  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async =>
      CoreTraffic.zero;

  @override
  Future<CoreMemoryStats> memoryStats() async => CoreMemoryStats.zero;

  @override
  Future<void> clearDnsCache() async {}

  @override
  Future<String?> validateConfigFile(String path) async =>
      '当前平台尚未实现原生 Mihomo 内核校验';

  @override
  Future<List<List<Map<String, dynamic>>>> decodeShareLinks(
    List<String> lines,
  ) async =>
      const [];

  @override
  Future<List<String>> encodeShareLinks(
    List<Map<String, dynamic>> proxies,
  ) async =>
      const [];

  @override
  Future<Map<String, dynamic>?> getProxyDefinition(String name) async => null;

  @override
  Future<void> sideLoadProvider(String name, String data) async {
    throw MihomoCoreException('not_implemented', platformReason);
  }

  @override
  Future<void> updateGeoData(String geoType) async {
    throw MihomoCoreException('not_implemented', platformReason);
  }

  @override
  Future<void> updateGeoSettings({
    bool? autoUpdate,
    int? intervalHours,
    Map<String, String>? geoxUrls,
  }) async {
    throw MihomoCoreException('not_implemented', platformReason);
  }

  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {
    throw MihomoCoreException('not_implemented', platformReason);
  }

  @override
  Future<void> patchLiveConfig(Map<String, dynamic> patch) async {
    throw MihomoCoreException('not_implemented', platformReason);
  }

  @override
  Future<String?> validateYamlContent(String yaml) async =>
      '当前平台尚未实现原生 Mihomo 内核校验';

  @override
  Future<void> applyConfigExact({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {
    throw MihomoCoreException('not_implemented', platformReason);
  }

  @override
  Future<IpProbeOutcome> probeOutboundIp({
    String proxyName = '',
    Duration timeout = const Duration(seconds: 6),
  }) async {
    // Even without a bundled Android AAR, normal direct network exit verification
    // can still run via mature public IP sources!
    return probeDirectHttpExit(timeout: timeout);
  }

  void dispose() {
    unawaited(_logs.close());
    unawaited(_status.close());
    unawaited(_dnsQueries.close());
    unawaited(_geoUpdates.close());
  }
}

MihomoBackend createPlatformMihomoBackend() {
  if (Platform.isWindows) {
    return FlClashCoreDesktopBackend();
  }
  if (Platform.isAndroid) {
    return AndroidMihomoBackend();
  }
  return UnsupportedPlatformMihomoBackend(
    platformReason: '当前平台尚未接入原生 Mihomo 内核',
  );
}
