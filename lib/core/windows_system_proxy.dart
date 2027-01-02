import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

/// Live snapshot of Windows WinINet proxy settings.
@immutable
class WinInetSnapshot {
  const WinInetSnapshot({
    this.flags = proxyTypeDirect,
    this.proxyServer = '',
    this.proxyOverride = '',
    this.autoConfigUrl = '',
    this.readSucceeded = true,
    this.errorMessage = '',
  });

  static const int proxyTypeDirect = 0x00000001;
  static const int proxyTypeProxy = 0x00000002;
  static const int proxyTypeAutoProxyUrl = 0x00000004;
  static const int proxyTypeAutoDetect = 0x00000008;

  final int flags;
  final String proxyServer;
  final String proxyOverride;
  final String autoConfigUrl;
  final bool readSucceeded;
  final String errorMessage;

  bool get isManualEnabled => (flags & proxyTypeProxy) != 0;
  bool get isPacEnabled => (flags & proxyTypeAutoProxyUrl) != 0;
  bool get isAnyProxyEnabled => isManualEnabled || isPacEnabled;

  String get modeLabel {
    if (!readSucceeded) return '读取失败';
    if (isManualEnabled && isPacEnabled) return '手动 + PAC';
    if (isManualEnabled) return '手动代理';
    if (isPacEnabled) return 'PAC 自动配置';
    return '直连（未启用）';
  }

  /// Extracts port when [proxyServer] is strictly `127.0.0.1:<port>`,
  /// `localhost:<port>`, or multi-protocol `http=127.0.0.1:7890;https=...;socks=...`.
  int? get localManualPort {
    final raw = proxyServer.trim().toLowerCase();
    if (raw.isEmpty) return null;
    int? parseEndpoint(String ep) {
      var s = ep.trim();
      final eqIdx = s.indexOf('=');
      if (eqIdx > 0) {
        s = s.substring(eqIdx + 1).trim();
      }
      for (final prefix in const [
        'http://127.0.0.1:',
        'https://127.0.0.1:',
        'socks://127.0.0.1:',
        'socks5://127.0.0.1:',
        '127.0.0.1:',
        'http://localhost:',
        'https://localhost:',
        'socks://localhost:',
        'socks5://localhost:',
        'localhost:',
      ]) {
        if (s.startsWith(prefix)) {
          final rest = s.substring(prefix.length);
          final port = int.tryParse(rest);
          if (port != null && port > 0 && port <= 65535) return port;
        }
      }
      return null;
    }

    if (!raw.contains(';')) {
      return parseEndpoint(raw);
    }
    int? httpPort;
    int? fallbackPort;
    for (final part in raw.split(';')) {
      final trimmed = part.trim();
      if (trimmed.isEmpty) continue;
      final port = parseEndpoint(trimmed);
      if (port == null) continue;
      if (trimmed.startsWith('http=')) {
        httpPort = port;
        break;
      }
      fallbackPort ??= port;
    }
    return httpPort ?? fallbackPort;
  }

  Map<String, dynamic> toJson() => {
    'flags': flags,
    'proxyServer': proxyServer,
    'proxyOverride': proxyOverride,
    'autoConfigUrl': autoConfigUrl,
    'readSucceeded': readSucceeded,
    'errorMessage': errorMessage,
  };

  factory WinInetSnapshot.fromJson(Map<String, dynamic> json) => WinInetSnapshot(
    flags: (json['flags'] as num?)?.toInt() ?? proxyTypeDirect,
    proxyServer: (json['proxyServer'] as String?) ?? '',
    proxyOverride: (json['proxyOverride'] as String?) ?? '',
    autoConfigUrl: (json['autoConfigUrl'] as String?) ?? '',
    readSucceeded: json['readSucceeded'] != false,
    errorMessage: (json['errorMessage'] as String?) ?? '',
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WinInetSnapshot &&
          flags == other.flags &&
          proxyServer == other.proxyServer &&
          proxyOverride == other.proxyOverride &&
          autoConfigUrl == other.autoConfigUrl &&
          readSucceeded == other.readSucceeded;

  @override
  int get hashCode =>
      Object.hash(flags, proxyServer, proxyOverride, autoConfigUrl, readSucceeded);
}

/// System proxy mode aligned with Clash Party `sysproxy.tsx`.
enum SystemProxyMode {
  manual('手动'),
  pac('PAC');

  const SystemProxyMode(this.label);
  final String label;

  static SystemProxyMode tryParse(String? raw) =>
      raw?.toLowerCase() == 'pac' ? SystemProxyMode.pac : SystemProxyMode.manual;
}

/// Listening TCP socket owner reported by Win32 `GetExtendedTcpTable`.
@immutable
class ListeningPortOwner {
  const ListeningPortOwner({
    required this.port,
    required this.pid,
    required this.isIpv6,
    this.processName = '',
    this.executablePath = '',
  });

  final int port;
  final int pid;
  final bool isIpv6;
  final String processName;
  final String executablePath;

  String get displayLabel {
    final name = processName.isNotEmpty ? processName : 'PID $pid';
    return '$name (PID $pid, :$port${isIpv6 ? " v6" : ""})';
  }
}

/// Result of inspecting ports, running proxy software, and current WinINet
/// state BEFORE touching the host's system proxy.
@immutable
class ProxyConflictReport {
  const ProxyConflictReport({
    required this.targetPort,
    required this.currentSystemProxy,
    this.targetPortOwners = const [],
    this.knownProxyProcesses = const [],
    this.ownedByUs = false,
  });

  final int targetPort;
  final WinInetSnapshot currentSystemProxy;
  final List<ListeningPortOwner> targetPortOwners;
  final List<String> knownProxyProcesses;
  final bool ownedByUs;

  bool get portOccupiedByOther => targetPortOwners.isNotEmpty && !ownedByUs;

  bool get systemProxySetByOther {
    if (ownedByUs) return false;
    return currentSystemProxy.isAnyProxyEnabled;
  }

  bool get hasConflict => portOccupiedByOther || systemProxySetByOther;

  List<String> get warnings {
    final list = <String>[];
    if (portOccupiedByOther) {
      final desc = targetPortOwners.map((e) => e.displayLabel).join('、');
      list.add('目标端口 $targetPort 已被其他进程占用：$desc');
    }
    if (systemProxySetByOther) {
      final target = currentSystemProxy.isManualEnabled
          ? currentSystemProxy.proxyServer
          : currentSystemProxy.autoConfigUrl;
      list.add('系统代理当前已由其他软件接管（$target），为避免冲突不会擅自覆盖');
    }
    if (knownProxyProcesses.isNotEmpty && !ownedByUs) {
      list.add('检测到运行中的其他代理软件：${knownProxyProcesses.join("、")}');
    }
    return list;
  }
}

/// Persisted crash/exit recovery journal written BEFORE modifying WinINet.
@immutable
class ProxyRecoveryRecord {
  const ProxyRecoveryRecord({
    required this.originalSnapshot,
    required this.appliedByPid,
    required this.appliedMode,
    required this.appliedPort,
    this.appliedPacUrl = '',
    required this.appliedAtIso,
    this.appliedProcessCreationTime = 0,
    this.appliedProcessExePath = '',
  });

  final WinInetSnapshot originalSnapshot;
  final int appliedByPid;
  final SystemProxyMode appliedMode;
  final int appliedPort;
  final String appliedPacUrl;
  final String appliedAtIso;
  final int appliedProcessCreationTime;
  final String appliedProcessExePath;

  Map<String, dynamic> toJson() => {
    'originalSnapshot': originalSnapshot.toJson(),
    'appliedByPid': appliedByPid,
    'appliedMode': appliedMode.name,
    'appliedPort': appliedPort,
    'appliedPacUrl': appliedPacUrl,
    'appliedAtIso': appliedAtIso,
    if (appliedProcessCreationTime > 0)
      'appliedProcessCreationTime': appliedProcessCreationTime,
    if (appliedProcessExePath.isNotEmpty)
      'appliedProcessExePath': appliedProcessExePath,
  };

  factory ProxyRecoveryRecord.fromJson(Map<String, dynamic> json) =>
      ProxyRecoveryRecord(
        originalSnapshot: WinInetSnapshot.fromJson(
          Map<String, dynamic>.from(
            (json['originalSnapshot'] as Map?) ?? const {},
          ),
        ),
        appliedByPid: (json['appliedByPid'] as num?)?.toInt() ?? 0,
        appliedMode: SystemProxyMode.tryParse(json['appliedMode'] as String?),
        appliedPort: (json['appliedPort'] as num?)?.toInt() ?? 0,
        appliedPacUrl: (json['appliedPacUrl'] as String?) ?? '',
        appliedAtIso: (json['appliedAtIso'] as String?) ?? '',
        appliedProcessCreationTime:
            (json['appliedProcessCreationTime'] as num?)?.toInt() ?? 0,
        appliedProcessExePath: (json['appliedProcessExePath'] as String?) ?? '',
      );
}

/// Normalized bypass list utilities ported from FlClash `wininet.rs` & Clash Party.
abstract final class WinInetBypassHelper {
  static const List<String> defaultBypassDomains = [
    'localhost',
    '127.*',
    '192.168.*',
    '10.*',
    '172.16.*',
    '172.17.*',
    '172.18.*',
    '172.19.*',
    '172.20.*',
    '172.21.*',
    '172.22.*',
    '172.23.*',
    '172.24.*',
    '172.25.*',
    '172.26.*',
    '172.27.*',
    '172.28.*',
    '172.29.*',
    '172.30.*',
    '172.31.*',
    '<local>',
  ];

  static const String pacPath = '/thewyj.pac';

  static final RegExp _ipv4OrHostname = RegExp(r'^[a-zA-Z0-9._\-*<>]+$');

  /// WinINet rejects the entire list over one bare IPv6 literal or trailing `/`.
  static String normalizeBypassList(List<String> bypassDomains) {
    final out = <String>[];
    for (final raw in bypassDomains) {
      var entry = raw.trim();
      while (entry.endsWith('/')) {
        entry = entry.substring(0, entry.length - 1).trim();
      }
      if (entry.isEmpty) continue;
      if (_isBareIpv6(entry)) {
        entry = '[$entry]';
      }
      if (!out.contains(entry)) {
        out.add(entry);
      }
    }
    return out.join(';');
  }

  static List<String> parseLines(String text) {
    return text
        .split(RegExp(r'[\r\n;]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  static bool _isBareIpv6(String entry) {
    if (entry.startsWith('[') && entry.endsWith(']')) return false;
    if (!entry.contains(':')) return false;
    final zoneIdx = entry.indexOf('%');
    final addr = zoneIdx >= 0 ? entry.substring(0, zoneIdx) : entry;
    if (_ipv4OrHostname.hasMatch(addr)) return false;
    return InternetAddress.tryParse(addr)?.type == InternetAddressType.IPv6;
  }

  /// Generates shell commands to export proxy environment variables.
  static String envCommand(int port, {String shell = 'powershell'}) {
    final url = 'http://127.0.0.1:$port';
    return switch (shell.toLowerCase()) {
      'cmd' => 'set http_proxy=$url && set https_proxy=$url && set all_proxy=$url',
      'bash' || 'sh' || 'zsh' =>
        'export http_proxy=$url https_proxy=$url all_proxy=$url',
      _ =>
        '\$env:http_proxy="$url"; \$env:https_proxy="$url"; \$env:all_proxy="$url"',
    };
  }

  static String defaultPacScript({
    required int port,
    List<String> bypassDomains = defaultBypassDomains,
  }) {
    final cleaned = bypassDomains
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && e != '<local>')
        .map((e) => '"${e.replaceAll('"', '')}"')
        .join(', ');
    return '''
function FindProxyForURL(url, host) {
  if (isPlainHostName(host) || host === "localhost" || host === "127.0.0.1") {
    return "DIRECT";
  }
  var bypass = [$cleaned];
  for (var i = 0; i < bypass.length; i++) {
    if (shExpMatch(host, bypass[i])) {
      return "DIRECT";
    }
  }
  return "PROXY 127.0.0.1:$port; SOCKS5 127.0.0.1:$port; DIRECT";
}
''';
  }
}

/// Immutable single-pass off-thread WinINet & listening-port status snapshot.
@immutable
class WinInetStatusSnapshot {
  const WinInetStatusSnapshot({
    required this.proxy,
    required this.targetPortOwners,
    required this.otherProxyProcesses,
  });

  final WinInetSnapshot proxy;
  final List<ListeningPortOwner> targetPortOwners;
  final List<String> otherProxyProcesses;
}

/// Optional async capability interface so WinINet & TCP table enumeration run
/// off the Flutter main isolate without breaking `implements WinInetAdapter`
/// test stubs.
abstract interface class AsyncWinInetAdapter {
  Future<WinInetStatusSnapshot> queryStatusAsync({
    required int targetPort,
    int? ownCorePid,
  });
  Future<WinInetSnapshot> queryCurrentProxyAsync();
  Future<bool> applyManualProxyAsync({
    required String host,
    required int port,
    required String bypassList,
  });
  Future<bool> applyPacProxyAsync({required String pacUrl});
  Future<bool> applySnapshotAsync(WinInetSnapshot snapshot);
  Future<bool> disableProxyAsync();
  Future<bool> isPidAliveAsync(int pid);
}

/// Optional interface for PID-reuse-safe process identity verification
/// without breaking `implements WinInetAdapter` test stubs.
abstract interface class ProcessIdentityWinInetAdapter {
  Future<({bool alive, int creationTime, String exePath})>
  inspectProcessIdentityAsync(int pid);
  ({bool alive, int creationTime, String exePath}) inspectProcessIdentity(
    int pid,
  );
}

/// Abstract OS WinINet & process inspection adapter for safe unit testing.
abstract interface class WinInetAdapter {
  bool get isSupported;
  WinInetSnapshot queryCurrentProxy();
  bool applyManualProxy({required String host, required int port, required String bypassList});
  bool applyPacProxy({required String pacUrl});
  bool applySnapshot(WinInetSnapshot snapshot);
  bool disableProxy();
  List<ListeningPortOwner> listListeningPorts({int? filterPort});
  bool isPidAlive(int pid);
  List<String> detectOtherProxyProcesses({int? ownCorePid});
}

/// Persistent recovery journal so abnormal exits / crashes never strand the
/// user's Windows system proxy pointing at a dead local port.
class ProxyRecoveryJournal {
  ProxyRecoveryJournal({this.fileOverride});

  final File? fileOverride;

  File _resolveFile() {
    if (fileOverride != null) return fileOverride!;
    final appData = Platform.environment['APPDATA'];
    if (Platform.isWindows && appData != null && appData.isNotEmpty) {
      return File('$appData\\Meridian\\recovery\\sysproxy_journal.json');
    }
    return File('${Directory.systemTemp.path}/thewyj_sysproxy_journal.json');
  }

  Future<ProxyRecoveryRecord?> read() async {
    try {
      final f = _resolveFile();
      if (!await f.exists()) return null;
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is Map<String, dynamic>) {
        return ProxyRecoveryRecord.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }

  Future<void> write(ProxyRecoveryRecord record) async {
    final f = _resolveFile();
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}.tmp');
    try {
      await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(record.toJson()),
        flush: true,
      );
      await tmp.rename(f.path);
    } catch (e) {
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
  }

  Future<void> clear() async {
    try {
      final f = _resolveFile();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

/// Loopback-only HTTP PAC script server bound strictly to `127.0.0.1:0`.
class LocalPacServer {
  HttpServer? _server;
  String _script = '';
  int _revision = 0;

  bool get isRunning => _server != null;
  int? get port => _server?.port;
  String get url => _server == null
      ? ''
      : 'http://127.0.0.1:${_server!.port}${WinInetBypassHelper.pacPath}?v=$_revision';

  Future<String> start(String script) async {
    _script = script;
    _revision++;
    if (_server == null) {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(
        _server!.forEach((req) async {
          try {
            if (req.uri.path == WinInetBypassHelper.pacPath) {
              req.response.statusCode = HttpStatus.ok;
              req.response.headers.set(
                HttpHeaders.contentTypeHeader,
                'application/x-ns-proxy-autoconfig; charset=utf-8',
              );
              req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
              req.response.write(_script);
            } else {
              req.response.statusCode = HttpStatus.notFound;
            }
            await req.response.close();
          } catch (_) {
            try {
              await req.response.close();
            } catch (_) {}
          }
        }).catchError((Object _) {}),
      );
    }
    return url;
  }

  void updateScript(String script) {
    _script = script;
    _revision++;
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    if (s != null) {
      await s.close(force: true);
    }
  }
}

/// Coordinates real Windows System Proxy state, conflict protection, PAC server,
/// exit recovery, and abnormal-exit recovery.
class WindowsSystemProxyManager extends ChangeNotifier {
  WindowsSystemProxyManager({
    WinInetAdapter? adapter,
    ProxyRecoveryJournal? journal,
    LocalPacServer? pacServer,
    this._currentPidOverride,
  })  : _adapter = adapter ?? NativeWinInetAdapter(),
        _journal = journal ?? ProxyRecoveryJournal(),
        _pacServer = pacServer ?? LocalPacServer();

  final WinInetAdapter _adapter;
  final ProxyRecoveryJournal _journal;
  final LocalPacServer _pacServer;
  final int? _currentPidOverride;

  int get _selfPid => _currentPidOverride ?? pid;

  bool get isSupported => _adapter.isSupported;

  WinInetSnapshot _liveSnapshot = const WinInetSnapshot();
  WinInetSnapshot get liveSnapshot => _liveSnapshot;

  ProxyConflictReport? _conflictReport;
  ProxyConflictReport? get conflictReport => _conflictReport;

  SystemProxyMode _mode = SystemProxyMode.manual;
  SystemProxyMode get mode => _mode;

  List<String> _bypassDomains =
      List<String>.from(WinInetBypassHelper.defaultBypassDomains);
  List<String> get bypassDomains => List.unmodifiable(_bypassDomains);

  String _customPacScript = '';
  String get customPacScript => _customPacScript;

  bool _appliedByUs = false;
  bool get appliedByUs => _appliedByUs;

  SystemProxyMode? _appliedMode;
  SystemProxyMode? get appliedMode => _appliedMode;

  WinInetSnapshot? _preTakeoverSnapshot;

  int _appliedPort = 0;
  int get appliedPort => _appliedPort;

  String _appliedPacUrl = '';
  String get appliedPacUrl => _appliedPacUrl;

  ProxyRecoveryRecord? _pendingRecoveryRecord;
  ProxyRecoveryRecord? get pendingRecoveryRecord => _pendingRecoveryRecord;

  String _lastError = '';
  String get lastError => _lastError;

  String _lastMessage = '';
  String get lastMessage => _lastMessage;

  bool _disposed = false;
  Future<void> _opMutex = Future<void>.value();
  Future<ProxyConflictReport>? _refreshInFlight;
  int _refreshInFlightPort = -1;
  DateTime? _lastRefreshAt;
  String _lastNotifySignature = '';
  final Set<Timer> _activeTimeoutTimers = {};
  static const Duration _refreshCacheTtl = Duration(milliseconds: 1500);
  static const Duration _winInetTimeout = Duration(seconds: 6);

  Future<T> _runSerialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _opMutex = _opMutex.catchError((_) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<T> _withCancellableTimeout<T>(Future<T> future, Duration timeout) {
    final completer = Completer<T>();
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException('WinINet operation timed out', timeout),
        );
      }
    });
    _activeTimeoutTimers.add(timer);
    future.then(
      (value) {
        _activeTimeoutTimers.remove(timer);
        timer.cancel();
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object error, StackTrace st) {
        _activeTimeoutTimers.remove(timer);
        timer.cancel();
        if (!completer.isCompleted) completer.completeError(error, st);
      },
    );
    return completer.future;
  }

  /// True strictly when the REAL Windows WinINet state is enabled!
  bool get isSystemProxyActuallyEnabled => _liveSnapshot.isAnyProxyEnabled;

  String _computeNotifySignature() {
    final warnings = _conflictReport?.warnings.join('|') ?? '';
    return '${_liveSnapshot.flags}|${_liveSnapshot.proxyServer}|'
        '${_liveSnapshot.proxyOverride}|${_liveSnapshot.autoConfigUrl}|'
        '${_liveSnapshot.readSucceeded}|${_mode.name}|${_appliedMode?.name ?? ""}|$_appliedByUs|'
        '$_appliedPort|$_appliedPacUrl|${_conflictReport?.hasConflict}|'
        '$warnings|${_pendingRecoveryRecord?.appliedByPid}|$_lastError|'
        '$_lastMessage';
  }

  void _notifyIfChanged() {
    final next = _computeNotifySignature();
    if (next == _lastNotifySignature) return;
    _lastNotifySignature = next;
    _safeNotify();
  }

  /// Reads real WinINet state, checks conflicts against [targetPort], and
  /// checks for any stale recovery journal from a prior abnormal exit.
  Future<ProxyConflictReport> refreshStatus({
    required int targetPort,
    int? ownCorePid,
    bool checkRecoveryJournal = false,
    bool force = false,
  }) async {
    final active = _refreshInFlight;
    if (active != null && _refreshInFlightPort == targetPort) {
      final res = await active;
      if (!force && !checkRecoveryJournal) return res;
    }

    // Short-TTL cache only for real async OS enumeration (never mask instant
    // state flips in synchronous test stubs).
    final last = _lastRefreshAt;
    if (_adapter is AsyncWinInetAdapter &&
        !force &&
        !checkRecoveryJournal &&
        _conflictReport != null &&
        _conflictReport!.targetPort == targetPort &&
        last != null &&
        DateTime.now().difference(last) < _refreshCacheTtl) {
      return _conflictReport!;
    }

    final future = _doRefreshStatus(
      targetPort: targetPort,
      ownCorePid: ownCorePid,
      checkRecoveryJournal: checkRecoveryJournal,
    );
    _refreshInFlight = future;
    _refreshInFlightPort = targetPort;
    try {
      return await future;
    } finally {
      if (identical(_refreshInFlight, future)) {
        _refreshInFlight = null;
        _refreshInFlightPort = -1;
      }
    }
  }

  Future<ProxyConflictReport> _doRefreshStatus({
    required int targetPort,
    int? ownCorePid,
    required bool checkRecoveryJournal,
  }) async {
    final adapter = _adapter;
    final asyncAdapter =
        adapter is AsyncWinInetAdapter ? adapter as AsyncWinInetAdapter : null;
    final List<ListeningPortOwner> filteredOwners;
    final List<String> otherProcs;
    if (asyncAdapter != null) {
      final snap = await _withCancellableTimeout(
        asyncAdapter.queryStatusAsync(
          targetPort: targetPort,
          ownCorePid: ownCorePid,
        ),
        _winInetTimeout,
      );
      if (_disposed) {
        return _conflictReport ??
            ProxyConflictReport(
              targetPort: targetPort,
              currentSystemProxy: snap.proxy,
            );
      }
      _liveSnapshot = snap.proxy;
      filteredOwners = snap.targetPortOwners;
      otherProcs = snap.otherProxyProcesses;
    } else {
      _liveSnapshot = adapter.queryCurrentProxy();
      final owners = adapter.listListeningPorts(filterPort: targetPort);
      filteredOwners = [
        for (final o in owners)
          if (ownCorePid == null || o.pid != ownCorePid) o,
      ];
      otherProcs = adapter.detectOtherProxyProcesses(ownCorePid: ownCorePid);
    }

    final owned = _appliedByUs &&
        ((_appliedMode == SystemProxyMode.manual &&
                _liveSnapshot.isManualEnabled &&
                _liveSnapshot.localManualPort == _appliedPort) ||
            (_appliedMode == SystemProxyMode.pac &&
                _liveSnapshot.isPacEnabled &&
                _liveSnapshot.autoConfigUrl == _appliedPacUrl));

    _conflictReport = ProxyConflictReport(
      targetPort: targetPort,
      currentSystemProxy: _liveSnapshot,
      targetPortOwners: filteredOwners,
      knownProxyProcesses: otherProcs,
      ownedByUs: owned,
    );
    _lastRefreshAt = DateTime.now();

    if (checkRecoveryJournal) {
      await _inspectStaleJournal();
    }
    _notifyIfChanged();
    return _conflictReport!;
  }

  Future<void> _inspectStaleJournal() async {
    final rec = await _journal.read();
    if (rec == null) {
      _pendingRecoveryRecord = null;
      return;
    }
    // Never touch a record belonging to this live process.
    if (rec.appliedByPid == _selfPid && _appliedByUs) {
      _pendingRecoveryRecord = null;
      return;
    }
    // Only offer recovery if previous process is dead (accounting for PID reuse)
    // AND live WinINet still matches what our previous crashed instance wrote.
    final prevAlive = await _isRecordProcessAlive(rec);
    final matchesLive = _recordMatchesSnapshot(rec, _liveSnapshot);
    if (!prevAlive && matchesLive) {
      _pendingRecoveryRecord = rec;
    } else if (!prevAlive && !matchesLive) {
      // Stale journal no longer matches live OS settings — safe to clear.
      await _journal.clear();
      _pendingRecoveryRecord = null;
    }
  }

  bool _recordMatchesSnapshot(ProxyRecoveryRecord rec, WinInetSnapshot snap) {
    return (rec.appliedMode == SystemProxyMode.manual &&
            snap.isManualEnabled &&
            snap.localManualPort == rec.appliedPort) ||
        (rec.appliedMode == SystemProxyMode.pac &&
            snap.isPacEnabled &&
            rec.appliedPacUrl.isNotEmpty &&
            snap.autoConfigUrl == rec.appliedPacUrl);
  }

  Future<bool> _isRecordProcessAlive(ProxyRecoveryRecord rec) async {
    if (rec.appliedByPid <= 0) return false;
    final adapter = _adapter;
    if (adapter is ProcessIdentityWinInetAdapter) {
      final idAdapter = adapter as ProcessIdentityWinInetAdapter;
      final info = adapter is AsyncWinInetAdapter
          ? await idAdapter.inspectProcessIdentityAsync(rec.appliedByPid)
          : idAdapter.inspectProcessIdentity(rec.appliedByPid);
      if (!info.alive) return false;
      // Guard against Windows PID reuse: if journal recorded creation time or
      // exe path and the live process differs, the original process is dead!
      if (rec.appliedProcessCreationTime > 0 &&
          info.creationTime > 0 &&
          info.creationTime != rec.appliedProcessCreationTime) {
        return false;
      }
      if (rec.appliedProcessExePath.isNotEmpty &&
          info.exePath.isNotEmpty &&
          info.exePath.toLowerCase() != rec.appliedProcessExePath.toLowerCase()) {
        return false;
      }
      return true;
    }
    return adapter is AsyncWinInetAdapter
        ? await (adapter as AsyncWinInetAdapter).isPidAliveAsync(rec.appliedByPid)
        : adapter.isPidAlive(rec.appliedByPid);
  }

  /// Restores the original snapshot saved before a previous crashed run.
  Future<({bool success, String message})> recoverFromAbnormalExit() =>
      _runSerialized(_doRecoverFromAbnormalExit);

  Future<({bool success, String message})> _doRecoverFromAbnormalExit() async {
    final rec = _pendingRecoveryRecord;
    if (rec == null) {
      return (success: false, message: '未发现需要恢复的异常退出记录');
    }
    final adapter = _adapter;
    final asyncAdapter =
        adapter is AsyncWinInetAdapter ? adapter as AsyncWinInetAdapter : null;
    bool ok;
    try {
      ok = asyncAdapter != null
          ? await asyncAdapter
              .applySnapshotAsync(rec.originalSnapshot)
              .timeout(_winInetTimeout)
          : adapter.applySnapshot(rec.originalSnapshot);
    } on TimeoutException {
      // Preserve journal until a follow-up query confirms OS state.
      _lastError = '恢复异常退出前的系统代理超时，已保留恢复记录';
      _safeNotify();
      return (success: false, message: _lastError);
    }
    _liveSnapshot = asyncAdapter != null
        ? await asyncAdapter.queryCurrentProxyAsync().timeout(_winInetTimeout)
        : adapter.queryCurrentProxy();
    if (!ok) {
      _lastError = '恢复异常退出前的系统代理失败';
      _safeNotify();
      return (success: false, message: _lastError);
    }
    await _journal.clear();
    _pendingRecoveryRecord = null;
    _lastError = '';
    _lastMessage = '已从异常退出记录恢复原始系统代理状态';
    _safeNotify();
    return (success: true, message: _lastMessage);
  }

  Future<void> dismissRecoveryRecord() async {
    await _journal.clear();
    _pendingRecoveryRecord = null;
    _safeNotify();
  }

  void setProxyMode(SystemProxyMode nextMode) {
    if (_mode == nextMode) return;
    _mode = nextMode;
    _safeNotify();
  }

  void setBypassDomains(List<String> domains) {
    _bypassDomains = List<String>.from(domains);
    _safeNotify();
  }

  void resetDefaultBypassDomains() {
    _bypassDomains = List<String>.from(WinInetBypassHelper.defaultBypassDomains);
    _safeNotify();
  }

  void setCustomPacScript(String script) {
    final changed = _customPacScript != script;
    _customPacScript = script;
    if (_pacServer.isRunning) {
      _pacServer.updateScript(script);
      if (changed && _appliedByUs && _appliedMode == SystemProxyMode.pac) {
        final nextUrl = _pacServer.url;
        unawaited(_reapplyPacUrl(nextUrl));
      }
    }
    _safeNotify();
  }

  Future<void> _reapplyPacUrl(String nextUrl) => _runSerialized(() async {
        if (!_appliedByUs || _appliedMode != SystemProxyMode.pac || _disposed) {
          return;
        }
        final adapter = _adapter;
        final asyncAdapter = adapter is AsyncWinInetAdapter
            ? adapter as AsyncWinInetAdapter
            : null;
        try {
          final ok = asyncAdapter != null
              ? await asyncAdapter
                  .applyPacProxyAsync(pacUrl: nextUrl)
                  .timeout(_winInetTimeout)
              : adapter.applyPacProxy(pacUrl: nextUrl);
          if (ok) {
            _appliedPacUrl = nextUrl;
            final original = _preTakeoverSnapshot ?? _liveSnapshot;
            final selfIdentity = await _captureSelfIdentity();
            await _journal.write(
              ProxyRecoveryRecord(
                originalSnapshot: original,
                appliedByPid: _selfPid,
                appliedMode: SystemProxyMode.pac,
                appliedPort: _appliedPort,
                appliedPacUrl: nextUrl,
                appliedAtIso: DateTime.now().toIso8601String(),
                appliedProcessCreationTime: selfIdentity.creationTime,
                appliedProcessExePath: selfIdentity.exePath,
              ),
            );
            _safeNotify();
          }
        } catch (_) {}
      });

  Future<({int creationTime, String exePath})> _captureSelfIdentity() async {
    final adapter = _adapter;
    if (adapter is ProcessIdentityWinInetAdapter) {
      final idAdapter = adapter as ProcessIdentityWinInetAdapter;
      final info = adapter is AsyncWinInetAdapter
          ? await idAdapter.inspectProcessIdentityAsync(_selfPid)
          : idAdapter.inspectProcessIdentity(_selfPid);
      return (creationTime: info.creationTime, exePath: info.exePath);
    }
    return (creationTime: 0, exePath: '');
  }

  /// Enables system proxy with strict conflict protection:
  /// - Refuses to overwrite another running proxy unless [allowOverrideExisting]
  ///   is explicitly true (default false!).
  /// - Fails closed when live WinINet settings cannot be read.
  /// - Preserves pre-crash `originalSnapshot` when re-enabling over a matching
  ///   stale crash journal.
  /// - Persists the pre-takeover WinINet snapshot BEFORE touching WinINet.
  Future<({bool success, String message})> enable({
    required int port,
    required bool coreRunning,
    int? ownCorePid,
    bool allowOverrideExisting = false,
  }) =>
      _runSerialized(
        () => _doEnable(
          port: port,
          coreRunning: coreRunning,
          ownCorePid: ownCorePid,
          allowOverrideExisting: allowOverrideExisting,
        ),
      );

  Future<({bool success, String message})> _doEnable({
    required int port,
    required bool coreRunning,
    int? ownCorePid,
    bool allowOverrideExisting = false,
  }) async {
    if (!isSupported) {
      _lastError = '当前平台不支持 Windows 系统代理';
      _safeNotify();
      return (success: false, message: _lastError);
    }
    if (!coreRunning) {
      _lastError = '请先启动 Mihomo 内核后再开启系统代理';
      _safeNotify();
      return (success: false, message: _lastError);
    }

    final report = await refreshStatus(
      targetPort: port,
      ownCorePid: ownCorePid,
      force: true,
    );
    if (!_liveSnapshot.readSucceeded) {
      _lastError = '无法读取当前 Windows 系统代理状态，已拒绝修改（fail closed）';
      _safeNotify();
      return (success: false, message: _lastError);
    }
    if (report.portOccupiedByOther) {
      _lastError = '端口 $port 已被其他进程占用，已拒绝擅自接管';
      _safeNotify();
      return (success: false, message: _lastError);
    }
    if (report.systemProxySetByOther && !allowOverrideExisting) {
      _lastError = '系统代理当前已被其他软件接管，请先关闭对方代理或显式确认切换';
      _safeNotify();
      return (success: false, message: _lastError);
    }

    // Inherit true pre-crash snapshot if re-enabling over a matching stale journal.
    final pendingRec = _pendingRecoveryRecord;
    final inheritsStaleJournal = !_appliedByUs &&
        pendingRec != null &&
        _recordMatchesSnapshot(pendingRec, _liveSnapshot);
    final original = _appliedByUs
        ? (_preTakeoverSnapshot ?? _liveSnapshot)
        : (inheritsStaleJournal ? pendingRec.originalSnapshot : _liveSnapshot);

    final targetMode = _mode;
    String pacUrl = '';
    if (targetMode == SystemProxyMode.pac) {
      final script = _customPacScript.trim().isNotEmpty
          ? _customPacScript
          : WinInetBypassHelper.defaultPacScript(
              port: port,
              bypassDomains: _bypassDomains,
            );
      pacUrl = await _pacServer.start(script);
    }

    final selfIdentity = await _captureSelfIdentity();
    try {
      await _journal.write(
        ProxyRecoveryRecord(
          originalSnapshot: original,
          appliedByPid: _selfPid,
          appliedMode: targetMode,
          appliedPort: port,
          appliedPacUrl: pacUrl,
          appliedAtIso: DateTime.now().toIso8601String(),
          appliedProcessCreationTime: selfIdentity.creationTime,
          appliedProcessExePath: selfIdentity.exePath,
        ),
      );
    } catch (_) {
      if (!_appliedByUs || _appliedMode != SystemProxyMode.pac) {
        await _pacServer.stop();
      }
      rethrow;
    }

    final adapter = _adapter;
    final asyncAdapter =
        adapter is AsyncWinInetAdapter ? adapter as AsyncWinInetAdapter : null;
    final bypass = WinInetBypassHelper.normalizeBypassList(_bypassDomains);
    bool ok;
    try {
      ok = targetMode == SystemProxyMode.manual
          ? (asyncAdapter != null
              ? await asyncAdapter
                  .applyManualProxyAsync(
                    host: '127.0.0.1',
                    port: port,
                    bypassList: bypass,
                  )
                  .timeout(_winInetTimeout)
              : adapter.applyManualProxy(
                  host: '127.0.0.1',
                  port: port,
                  bypassList: bypass,
                ))
          : (asyncAdapter != null
              ? await asyncAdapter
                  .applyPacProxyAsync(pacUrl: pacUrl)
                  .timeout(_winInetTimeout)
              : adapter.applyPacProxy(pacUrl: pacUrl));
    } on TimeoutException {
      // Preserve journal until follow-up query confirms OS state.
      _lastError = '写入 Windows WinINet 系统代理超时，已保留恢复记录';
      _safeNotify();
      return (success: false, message: _lastError);
    }

    if (!ok) {
      if (!_appliedByUs || _appliedMode != SystemProxyMode.pac) {
        await _pacServer.stop();
      }
      if (!inheritsStaleJournal && !_appliedByUs) {
        await _journal.clear();
      }
      _lastError = '写入 Windows WinINet 系统代理失败';
      _liveSnapshot = asyncAdapter != null
          ? await asyncAdapter.queryCurrentProxyAsync().timeout(_winInetTimeout)
          : adapter.queryCurrentProxy();
      _safeNotify();
      return (success: false, message: _lastError);
    }

    if (targetMode == SystemProxyMode.manual && _pacServer.isRunning) {
      await _pacServer.stop();
    }
    _preTakeoverSnapshot = original;
    _pendingRecoveryRecord = null;
    _appliedByUs = true;
    _appliedMode = targetMode;
    _appliedPort = port;
    _appliedPacUrl = pacUrl;
    _lastError = '';
    _lastMessage = targetMode == SystemProxyMode.manual
        ? '已开启系统代理：127.0.0.1:$port'
        : '已开启 PAC 系统代理：$pacUrl';
    await refreshStatus(targetPort: port, ownCorePid: ownCorePid, force: true);
    return (success: true, message: _lastMessage);
  }

  /// Disables ONLY the proxy applied by this run and restores the exact
  /// pre-takeover WinINet snapshot (never wiping another app's proxy).
  Future<({bool success, String message})> disableAndRestore({
    int? targetPort,
    int? ownCorePid,
    bool forceClearIfDirect = false,
  }) =>
      _runSerialized(
        () => _doDisableAndRestore(
          targetPort: targetPort,
          ownCorePid: ownCorePid,
          forceClearIfDirect: forceClearIfDirect,
        ),
      );

  Future<({bool success, String message})> _doDisableAndRestore({
    int? targetPort,
    int? ownCorePid,
    bool forceClearIfDirect = false,
  }) async {
    final adapter = _adapter;
    final asyncAdapter =
        adapter is AsyncWinInetAdapter ? adapter as AsyncWinInetAdapter : null;
    if (!_appliedByUs) {
      await _pacServer.stop();
      if (forceClearIfDirect) {
        final ok = asyncAdapter != null
            ? await asyncAdapter.disableProxyAsync().timeout(_winInetTimeout)
            : adapter.disableProxy();
        _liveSnapshot = asyncAdapter != null
            ? await asyncAdapter.queryCurrentProxyAsync().timeout(_winInetTimeout)
            : adapter.queryCurrentProxy();
        _safeNotify();
        return (success: ok, message: ok ? '已关闭系统代理' : '关闭系统代理失败');
      }
      _liveSnapshot = asyncAdapter != null
          ? await asyncAdapter.queryCurrentProxyAsync().timeout(_winInetTimeout)
          : adapter.queryCurrentProxy();
      _safeNotify();
      return (success: true, message: '本次运行未接管系统代理，已保持系统原状');
    }

    // Re-verify live WinINet ownership using IMMUTABLE `_appliedMode` (never
    // mutable UI `_mode`) so toggling Manual<->PAC before exit never strands OS proxy.
    final prevPort = _appliedPort;
    final effectiveMode = _appliedMode ?? _mode;
    final current = asyncAdapter != null
        ? await asyncAdapter.queryCurrentProxyAsync().timeout(_winInetTimeout)
        : adapter.queryCurrentProxy();
    final stillOwned =
        (effectiveMode == SystemProxyMode.manual &&
            current.isManualEnabled &&
            current.localManualPort == prevPort) ||
        (effectiveMode == SystemProxyMode.pac &&
            current.isPacEnabled &&
            current.autoConfigUrl == _appliedPacUrl);
    if (!stillOwned) {
      await _pacServer.stop();
      _appliedByUs = false;
      _appliedMode = null;
      _appliedPort = 0;
      _appliedPacUrl = '';
      _preTakeoverSnapshot = null;
      await _journal.clear();
      _liveSnapshot = current;
      _lastError = '';
      _lastMessage = '检测到系统代理已由其他程序修改，已放弃覆盖并清除接管记录';
      await refreshStatus(
        targetPort: targetPort ?? prevPort,
        ownCorePid: ownCorePid,
        force: true,
      );
      return (success: true, message: _lastMessage);
    }

    final snapshotToRestore = _preTakeoverSnapshot;
    bool ok;
    try {
      ok = snapshotToRestore != null
          ? (asyncAdapter != null
              ? await asyncAdapter
                  .applySnapshotAsync(snapshotToRestore)
                  .timeout(_winInetTimeout)
              : adapter.applySnapshot(snapshotToRestore))
          : (asyncAdapter != null
              ? await asyncAdapter.disableProxyAsync().timeout(_winInetTimeout)
              : adapter.disableProxy());
    } on TimeoutException {
      // Keep journal & ownership state intact until a follow-up check confirms OS state.
      _lastError = '恢复原始系统代理设置超时，已保留恢复记录';
      _safeNotify();
      return (success: false, message: _lastError);
    }

    if (ok) {
      // Stop local PAC server only after WinINet restore succeeds so we never
      // leave the OS pointing at a dead PAC URL.
      await _pacServer.stop();
      _appliedByUs = false;
      _appliedMode = null;
      _appliedPort = 0;
      _appliedPacUrl = '';
      _preTakeoverSnapshot = null;
      await _journal.clear();
      _lastError = '';
      _lastMessage = '已关闭系统代理并恢复接管前设置';
    } else {
      _lastError = '恢复原始系统代理设置失败，请检查系统网络设置';
    }
    await refreshStatus(
      targetPort: targetPort ?? prevPort,
      ownCorePid: ownCorePid,
      force: true,
    );
    return (success: ok, message: ok ? _lastMessage : _lastError);
  }

  /// Safe shutdown hook called on app exit or Windows `WM_ENDSESSION`.
  Future<void> restoreOnExit() async {
    if (_appliedByUs) {
      await disableAndRestore();
    } else {
      await _runSerialized(() => _pacServer.stop());
    }
  }

  /// Opens Windows UWP loopback info via system `CheckNetIsolation.exe`
  /// (avoids redistributing proprietary `EnableLoopback.exe`, `LIC-02`).
  static Future<({bool success, String output})> listUwpLoopbackExemptions() async {
    if (!Platform.isWindows) {
      return (success: false, output: '仅 Windows 支持 UWP 回环豁免检查');
    }
    try {
      final result = await Process.run(
        'CheckNetIsolation.exe',
        const ['LoopbackExempt', '-s'],
        stdoutEncoding: const SystemEncoding(),
        stderrEncoding: const SystemEncoding(),
      );
      return (
        success: result.exitCode == 0,
        output: result.stdout.toString().trim().isNotEmpty
            ? result.stdout.toString().trim()
            : result.stderr.toString().trim(),
      );
    } catch (e) {
      return (success: false, output: '调用 CheckNetIsolation.exe 失败：$e');
    }
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final t in _activeTimeoutTimers) {
      t.cancel();
    }
    _activeTimeoutTimers.clear();
    unawaited(_pacServer.stop());
    super.dispose();
  }
}

// =============================================================================
// Native Win32 FFI WinINet Adapter (no external subprocesses, zero pub deps)
// =============================================================================

final class _InternetPerConnOptionW extends Struct {
  @Uint32()
  external int dwOption;
  @Uint32()
  external int reservedPad;
  @Uint64()
  external int valueBits;
}

final class _InternetPerConnOptionListW extends Struct {
  @Uint32()
  external int dwSize;
  @Uint32()
  external int reservedPad;
  external Pointer<Utf16> pszConnection;
  @Uint32()
  external int dwOptionCount;
  @Uint32()
  external int dwOptionError;
  external Pointer<_InternetPerConnOptionW> pOptions;
}

typedef _InternetSetOptionCNative = Int32 Function(
  Pointer<Void> hInternet,
  Uint32 dwOption,
  Pointer<Void> lpBuffer,
  Uint32 dwBufferLength,
);
typedef _InternetSetOptionDart = int Function(
  Pointer<Void> hInternet,
  int dwOption,
  Pointer<Void> lpBuffer,
  int dwBufferLength,
);

typedef _InternetQueryOptionCNative = Int32 Function(
  Pointer<Void> hInternet,
  Uint32 dwOption,
  Pointer<Void> lpBuffer,
  Pointer<Uint32> lpdwBufferLength,
);
typedef _InternetQueryOptionDart = int Function(
  Pointer<Void> hInternet,
  int dwOption,
  Pointer<Void> lpBuffer,
  Pointer<Uint32> lpdwBufferLength,
);

typedef _GlobalFreeCNative = Pointer<Void> Function(Pointer<Void> hMem);
typedef _GlobalFreeDart = Pointer<Void> Function(Pointer<Void> hMem);

typedef _GetExtendedTcpTableCNative = Uint32 Function(
  Pointer<Void> pTcpTable,
  Pointer<Uint32> pdwSize,
  Int32 bOrder,
  Uint32 ulAf,
  Uint32 tableClass,
  Uint32 reserved,
);
typedef _GetExtendedTcpTableDart = int Function(
  Pointer<Void> pTcpTable,
  Pointer<Uint32> pdwSize,
  int bOrder,
  int ulAf,
  int tableClass,
  int reserved,
);

typedef _OpenProcessCNative = Pointer<Void> Function(
  Uint32 dwDesiredAccess,
  Int32 bInheritHandle,
  Uint32 dwProcessId,
);
typedef _OpenProcessDart = Pointer<Void> Function(
  int dwDesiredAccess,
  int bInheritHandle,
  int dwProcessId,
);

typedef _CloseHandleCNative = Int32 Function(Pointer<Void> hObject);
typedef _CloseHandleDart = int Function(Pointer<Void> hObject);

typedef _QueryFullProcessImageNameWCNative = Int32 Function(
  Pointer<Void> hProcess,
  Uint32 dwFlags,
  Pointer<Utf16> lpExeName,
  Pointer<Uint32> lpdwSize,
);
typedef _QueryFullProcessImageNameWDart = int Function(
  Pointer<Void> hProcess,
  int dwFlags,
  Pointer<Utf16> lpExeName,
  Pointer<Uint32> lpdwSize,
);

typedef _GetExitCodeProcessCNative = Int32 Function(
  Pointer<Void> hProcess,
  Pointer<Uint32> lpExitCode,
);
typedef _GetExitCodeProcessDart = int Function(
  Pointer<Void> hProcess,
  Pointer<Uint32> lpExitCode,
);

typedef _GetProcessTimesCNative = Int32 Function(
  Pointer<Void> hProcess,
  Pointer<Uint64> lpCreationTime,
  Pointer<Uint64> lpExitTime,
  Pointer<Uint64> lpKernelTime,
  Pointer<Uint64> lpUserTime,
);
typedef _GetProcessTimesDart = int Function(
  Pointer<Void> hProcess,
  Pointer<Uint64> lpCreationTime,
  Pointer<Uint64> lpExitTime,
  Pointer<Uint64> lpKernelTime,
  Pointer<Uint64> lpUserTime,
);

/// Shared competing proxy process tokens used by both WinINet and TUN checks.
const List<String> kCompetingProxyProcessTokens = [
  'clash',
  'mihomo',
  'flclash',
  'v2ray',
  'sing-box',
  'xray',
  'verge',
  'nekoray',
  'nekobox',
];

class NativeWinInetAdapter
    implements WinInetAdapter, AsyncWinInetAdapter, ProcessIdentityWinInetAdapter {
  NativeWinInetAdapter();

  static const int _internetOptionRefresh = 37;
  static const int _internetOptionSettingsChanged = 39;
  static const int _internetOptionPerConnectionOption = 75;
  static const int _perConnFlags = 1;
  static const int _perConnFlagsUi = 10;
  static const int _perConnProxyServer = 2;
  static const int _perConnProxyBypass = 3;
  static const int _perConnAutoConfigUrl = 4;

  static const int _afInet = 2;
  static const int _afInet6 = 23;
  static const int _tcpTableOwnerPidListener = 3;
  static const int _errorInsufficientBuffer = 122;
  static const int _noError = 0;
  static const int _processQueryLimitedInfo = 0x1000;
  static const int _stillActive = 259;

  DynamicLibrary? _wininet;
  DynamicLibrary? _kernel32;
  DynamicLibrary? _iphlpapi;

  _InternetSetOptionDart? _internetSetOption;
  _InternetQueryOptionDart? _internetQueryOption;
  _GlobalFreeDart? _globalFree;
  _GetExtendedTcpTableDart? _getExtendedTcpTable;
  _OpenProcessDart? _openProcess;
  _CloseHandleDart? _closeHandle;
  _QueryFullProcessImageNameWDart? _queryFullProcessImageName;
  _GetExitCodeProcessDart? _getExitCodeProcess;
  _GetProcessTimesDart? _getProcessTimes;

  bool _initialized = false;

  void _ensureInit() {
    if (_initialized || !Platform.isWindows) return;
    _initialized = true;
    _wininet = DynamicLibrary.open('wininet.dll');
    _kernel32 = DynamicLibrary.open('kernel32.dll');
    _iphlpapi = DynamicLibrary.open('iphlpapi.dll');
    _internetSetOption = _wininet!
        .lookupFunction<_InternetSetOptionCNative, _InternetSetOptionDart>(
          'InternetSetOptionW',
        );
    _internetQueryOption = _wininet!
        .lookupFunction<_InternetQueryOptionCNative, _InternetQueryOptionDart>(
          'InternetQueryOptionW',
        );
    _globalFree = _kernel32!
        .lookupFunction<_GlobalFreeCNative, _GlobalFreeDart>('GlobalFree');
    _getExtendedTcpTable = _iphlpapi!
        .lookupFunction<_GetExtendedTcpTableCNative, _GetExtendedTcpTableDart>(
          'GetExtendedTcpTable',
        );
    _openProcess = _kernel32!
        .lookupFunction<_OpenProcessCNative, _OpenProcessDart>('OpenProcess');
    _closeHandle = _kernel32!
        .lookupFunction<_CloseHandleCNative, _CloseHandleDart>('CloseHandle');
    _queryFullProcessImageName = _kernel32!.lookupFunction<
        _QueryFullProcessImageNameWCNative,
        _QueryFullProcessImageNameWDart>('QueryFullProcessImageNameW');
    _getExitCodeProcess = _kernel32!
        .lookupFunction<_GetExitCodeProcessCNative, _GetExitCodeProcessDart>(
          'GetExitCodeProcess',
        );
    _getProcessTimes = _kernel32!
        .lookupFunction<_GetProcessTimesCNative, _GetProcessTimesDart>(
          'GetProcessTimes',
        );
  }

  @override
  bool get isSupported => Platform.isWindows;

  @override
  Future<WinInetStatusSnapshot> queryStatusAsync({
    required int targetPort,
    int? ownCorePid,
  }) {
    if (!Platform.isWindows) {
      return Future.value(
        const WinInetStatusSnapshot(
          proxy: WinInetSnapshot(readSucceeded: false, errorMessage: '非 Windows 平台'),
          targetPortOwners: [],
          otherProxyProcesses: [],
        ),
      );
    }
    return Isolate.run(() {
      final adapter = NativeWinInetAdapter();
      final proxy = adapter.queryCurrentProxy();
      // Single-pass TCP table walk (avoids scanning IPv4+IPv6 listeners twice!).
      final allListeners = adapter.listListeningPorts();
      final targetOwners = <ListeningPortOwner>[];
      final otherProcs = <String>{};
      for (final l in allListeners) {
        if (ownCorePid != null && l.pid == ownCorePid) continue;
        if (l.port == targetPort) {
          targetOwners.add(l);
        }
        final lower = l.processName.toLowerCase();
        if (kCompetingProxyProcessTokens.any(lower.contains)) {
          otherProcs.add('${l.processName} (PID ${l.pid}, :${l.port})');
        }
      }
      final sortedProcs = otherProcs.toList()..sort();
      return WinInetStatusSnapshot(
        proxy: proxy,
        targetPortOwners: targetOwners,
        otherProxyProcesses: sortedProcs,
      );
    });
  }

  @override
  Future<WinInetSnapshot> queryCurrentProxyAsync() {
    if (!Platform.isWindows) {
      return Future.value(
        const WinInetSnapshot(readSucceeded: false, errorMessage: '非 Windows 平台'),
      );
    }
    return Isolate.run(() => NativeWinInetAdapter().queryCurrentProxy());
  }

  @override
  Future<bool> applyManualProxyAsync({
    required String host,
    required int port,
    required String bypassList,
  }) {
    if (!Platform.isWindows) return Future.value(false);
    return Isolate.run(
      () => NativeWinInetAdapter().applyManualProxy(
        host: host,
        port: port,
        bypassList: bypassList,
      ),
    );
  }

  @override
  Future<bool> applyPacProxyAsync({required String pacUrl}) {
    if (!Platform.isWindows) return Future.value(false);
    return Isolate.run(
      () => NativeWinInetAdapter().applyPacProxy(pacUrl: pacUrl),
    );
  }

  @override
  Future<bool> applySnapshotAsync(WinInetSnapshot snapshot) {
    if (!Platform.isWindows) return Future.value(false);
    return Isolate.run(() => NativeWinInetAdapter().applySnapshot(snapshot));
  }

  @override
  Future<bool> disableProxyAsync() {
    if (!Platform.isWindows) return Future.value(false);
    return Isolate.run(() => NativeWinInetAdapter().disableProxy());
  }

  @override
  Future<bool> isPidAliveAsync(int pidValue) {
    if (!Platform.isWindows || pidValue <= 0) return Future.value(false);
    return Isolate.run(() => NativeWinInetAdapter().isPidAlive(pidValue));
  }

  @override
  Future<({bool alive, int creationTime, String exePath})>
  inspectProcessIdentityAsync(int pidValue) {
    if (!Platform.isWindows || pidValue <= 0) {
      return Future.value((alive: false, creationTime: 0, exePath: ''));
    }
    return Isolate.run(
      () => NativeWinInetAdapter().inspectProcessIdentity(pidValue),
    );
  }

  @override
  ({bool alive, int creationTime, String exePath}) inspectProcessIdentity(
    int pidValue,
  ) {
    if (!Platform.isWindows || pidValue <= 0) {
      return (alive: false, creationTime: 0, exePath: '');
    }
    _ensureInit();
    final handle = _openProcess!(_processQueryLimitedInfo, 0, pidValue);
    if (handle == nullptr) {
      return (alive: false, creationTime: 0, exePath: '');
    }
    final codePtr = calloc<Uint32>();
    final createPtr = calloc<Uint64>();
    final exitPtr = calloc<Uint64>();
    final kernelPtr = calloc<Uint64>();
    final userPtr = calloc<Uint64>();
    final buf = calloc<Uint16>(1024);
    final size = calloc<Uint32>();
    try {
      final alive =
          _getExitCodeProcess!(handle, codePtr) != 0 &&
          codePtr.value == _stillActive;
      final creationTime = _getProcessTimes!(
                handle,
                createPtr,
                exitPtr,
                kernelPtr,
                userPtr,
              ) !=
              0
          ? createPtr.value
          : 0;
      size.value = 1024;
      final exePath = _queryFullProcessImageName!(
                handle,
                0,
                buf.cast<Utf16>(),
                size,
              ) !=
              0
          ? buf.cast<Utf16>().toDartString(length: size.value)
          : '';
      return (alive: alive, creationTime: creationTime, exePath: exePath);
    } finally {
      calloc.free(codePtr);
      calloc.free(createPtr);
      calloc.free(exitPtr);
      calloc.free(kernelPtr);
      calloc.free(userPtr);
      calloc.free(buf);
      calloc.free(size);
      _closeHandle!(handle);
    }
  }

  @override
  WinInetSnapshot queryCurrentProxy() {
    if (!Platform.isWindows) {
      return const WinInetSnapshot(
        readSucceeded: false,
        errorMessage: '非 Windows 平台',
      );
    }
    _ensureInit();
    WinInetSnapshot? queryWithFlagsOption(int flagsOption) {
      final options = calloc<_InternetPerConnOptionW>(4);
      final list = calloc<_InternetPerConnOptionListW>();
      final sizePtr = calloc<Uint32>();
      try {
        options[0].dwOption = flagsOption;
        options[1].dwOption = _perConnProxyServer;
        options[2].dwOption = _perConnProxyBypass;
        options[3].dwOption = _perConnAutoConfigUrl;

        list.ref
          ..dwSize = sizeOf<_InternetPerConnOptionListW>()
          ..pszConnection = nullptr
          ..dwOptionCount = 4
          ..dwOptionError = 0
          ..pOptions = options;
        sizePtr.value = sizeOf<_InternetPerConnOptionListW>();

        final ok = _internetQueryOption!(
          nullptr,
          _internetOptionPerConnectionOption,
          list.cast<Void>(),
          sizePtr,
        );
        if (ok == 0) return null;

        String takeStr(int bits) {
          if (bits == 0) return '';
          final ptr = Pointer<Utf16>.fromAddress(bits);
          try {
            return ptr.toDartString();
          } finally {
            _globalFree!(ptr.cast<Void>());
          }
        }

        return WinInetSnapshot(
          flags: options[0].valueBits & 0xFFFFFFFF,
          proxyServer: takeStr(options[1].valueBits),
          proxyOverride: takeStr(options[2].valueBits),
          autoConfigUrl: takeStr(options[3].valueBits),
          readSucceeded: true,
        );
      } finally {
        calloc.free(options);
        calloc.free(list);
        calloc.free(sizePtr);
      }
    }

    try {
      // Query INTERNET_PER_CONN_FLAGS_UI (10) first to preserve WPAD AUTO_DETECT;
      // fall back to INTERNET_PER_CONN_FLAGS (1) on older WinINet stacks.
      return queryWithFlagsOption(_perConnFlagsUi) ??
          queryWithFlagsOption(_perConnFlags) ??
          const WinInetSnapshot(
            readSucceeded: false,
            errorMessage: 'InternetQueryOptionW 读取失败',
          );
    } catch (e) {
      return WinInetSnapshot(
        readSucceeded: false,
        errorMessage: e.toString(),
      );
    }
  }

  bool _notifyChanged() {
    final c = _internetSetOption!(nullptr, _internetOptionSettingsChanged, nullptr, 0);
    final r = _internetSetOption!(nullptr, _internetOptionRefresh, nullptr, 0);
    return c != 0 && r != 0;
  }

  @override
  bool applyManualProxy({
    required String host,
    required int port,
    required String bypassList,
  }) {
    if (!Platform.isWindows) return false;
    _ensureInit();
    final options = calloc<_InternetPerConnOptionW>(4);
    final list = calloc<_InternetPerConnOptionListW>();
    final serverPtr = '$host:$port'.toNativeUtf16();
    final bypassPtr = bypassList.toNativeUtf16();
    final emptyPacPtr = ''.toNativeUtf16();
    try {
      options[0]
        ..dwOption = _perConnFlags
        ..valueBits =
            WinInetSnapshot.proxyTypeDirect | WinInetSnapshot.proxyTypeProxy;
      options[1]
        ..dwOption = _perConnProxyServer
        ..valueBits = serverPtr.address;
      options[2]
        ..dwOption = _perConnProxyBypass
        ..valueBits = bypassPtr.address;
      options[3]
        ..dwOption = _perConnAutoConfigUrl
        ..valueBits = emptyPacPtr.address;

      list.ref
        ..dwSize = sizeOf<_InternetPerConnOptionListW>()
        ..pszConnection = nullptr
        ..dwOptionCount = 4
        ..dwOptionError = 0
        ..pOptions = options;
      final ok = _internetSetOption!(
        nullptr,
        _internetOptionPerConnectionOption,
        list.cast<Void>(),
        sizeOf<_InternetPerConnOptionListW>(),
      );
      return ok != 0 && _notifyChanged();
    } finally {
      calloc.free(options);
      calloc.free(list);
      calloc.free(serverPtr);
      calloc.free(bypassPtr);
      calloc.free(emptyPacPtr);
    }
  }

  @override
  bool applyPacProxy({required String pacUrl}) {
    if (!Platform.isWindows) return false;
    _ensureInit();
    final options = calloc<_InternetPerConnOptionW>(2);
    final list = calloc<_InternetPerConnOptionListW>();
    final pacPtr = pacUrl.toNativeUtf16();
    try {
      options[0]
        ..dwOption = _perConnFlags
        ..valueBits = WinInetSnapshot.proxyTypeDirect |
            WinInetSnapshot.proxyTypeAutoProxyUrl;
      options[1]
        ..dwOption = _perConnAutoConfigUrl
        ..valueBits = pacPtr.address;
      list.ref
        ..dwSize = sizeOf<_InternetPerConnOptionListW>()
        ..pszConnection = nullptr
        ..dwOptionCount = 2
        ..dwOptionError = 0
        ..pOptions = options;
      final ok = _internetSetOption!(
        nullptr,
        _internetOptionPerConnectionOption,
        list.cast<Void>(),
        sizeOf<_InternetPerConnOptionListW>(),
      );
      return ok != 0 && _notifyChanged();
    } finally {
      calloc.free(options);
      calloc.free(list);
      calloc.free(pacPtr);
    }
  }

  @override
  bool applySnapshot(WinInetSnapshot snapshot) {
    if (!Platform.isWindows) return false;
    _ensureInit();
    final options = calloc<_InternetPerConnOptionW>(4);
    final list = calloc<_InternetPerConnOptionListW>();
    final serverPtr = snapshot.proxyServer.toNativeUtf16();
    final bypassPtr = snapshot.proxyOverride.toNativeUtf16();
    final pacPtr = snapshot.autoConfigUrl.toNativeUtf16();
    try {
      options[0]
        ..dwOption = _perConnFlags
        ..valueBits = snapshot.flags;
      options[1]
        ..dwOption = _perConnProxyServer
        ..valueBits = serverPtr.address;
      options[2]
        ..dwOption = _perConnProxyBypass
        ..valueBits = bypassPtr.address;
      options[3]
        ..dwOption = _perConnAutoConfigUrl
        ..valueBits = pacPtr.address;
      list.ref
        ..dwSize = sizeOf<_InternetPerConnOptionListW>()
        ..pszConnection = nullptr
        ..dwOptionCount = 4
        ..dwOptionError = 0
        ..pOptions = options;
      final ok = _internetSetOption!(
        nullptr,
        _internetOptionPerConnectionOption,
        list.cast<Void>(),
        sizeOf<_InternetPerConnOptionListW>(),
      );
      return ok != 0 && _notifyChanged();
    } finally {
      calloc.free(options);
      calloc.free(list);
      calloc.free(serverPtr);
      calloc.free(bypassPtr);
      calloc.free(pacPtr);
    }
  }

  @override
  bool disableProxy() {
    if (!Platform.isWindows) return false;
    _ensureInit();
    final options = calloc<_InternetPerConnOptionW>(1);
    final list = calloc<_InternetPerConnOptionListW>();
    try {
      options[0]
        ..dwOption = _perConnFlags
        ..valueBits = WinInetSnapshot.proxyTypeDirect;
      list.ref
        ..dwSize = sizeOf<_InternetPerConnOptionListW>()
        ..pszConnection = nullptr
        ..dwOptionCount = 1
        ..dwOptionError = 0
        ..pOptions = options;
      final ok = _internetSetOption!(
        nullptr,
        _internetOptionPerConnectionOption,
        list.cast<Void>(),
        sizeOf<_InternetPerConnOptionListW>(),
      );
      return ok != 0 && _notifyChanged();
    } finally {
      calloc.free(options);
      calloc.free(list);
    }
  }

  String _lookupProcessPath(int pidValue) {
    if (pidValue <= 0) return '';
    final handle = _openProcess!(_processQueryLimitedInfo, 0, pidValue);
    if (handle == nullptr) return '';
    final buf = calloc<Uint16>(1024);
    final size = calloc<Uint32>();
    try {
      size.value = 1024;
      final ok = _queryFullProcessImageName!(
        handle,
        0,
        buf.cast<Utf16>(),
        size,
      );
      if (ok == 0) return '';
      return buf.cast<Utf16>().toDartString(length: size.value);
    } finally {
      calloc.free(buf);
      calloc.free(size);
      _closeHandle!(handle);
    }
  }

  @override
  bool isPidAlive(int pidValue) {
    if (!Platform.isWindows || pidValue <= 0) return false;
    _ensureInit();
    final handle = _openProcess!(_processQueryLimitedInfo, 0, pidValue);
    if (handle == nullptr) return false;
    final codePtr = calloc<Uint32>();
    try {
      final ok = _getExitCodeProcess!(handle, codePtr);
      return ok != 0 && codePtr.value == _stillActive;
    } finally {
      calloc.free(codePtr);
      _closeHandle!(handle);
    }
  }

  List<ListeningPortOwner> _queryTcpFamily(int family, {int? filterPort}) {
    final sizePtr = calloc<Uint32>();
    Pointer<Uint8> buf = nullptr;
    try {
      var res = _getExtendedTcpTable!(
        nullptr,
        sizePtr,
        0,
        family,
        _tcpTableOwnerPidListener,
        0,
      );
      for (var i = 0; i < 3 && res == _errorInsufficientBuffer; i++) {
        if (buf != nullptr) calloc.free(buf);
        buf = calloc<Uint8>(sizePtr.value);
        res = _getExtendedTcpTable!(
          buf.cast<Void>(),
          sizePtr,
          0,
          family,
          _tcpTableOwnerPidListener,
          0,
        );
      }
      if (res != _noError || buf == nullptr) return const [];
      final data = ByteData.sublistView(buf.asTypedList(sizePtr.value));
      final count = data.getUint32(0, Endian.host);
      final out = <ListeningPortOwner>[];
      final rowSize = family == _afInet ? 24 : 56;
      for (var i = 0; i < count; i++) {
        final offset = 4 + i * rowSize;
        if (offset + rowSize > data.lengthInBytes) break;
        final rawPort = family == _afInet
            ? data.getUint32(offset + 8, Endian.host)
            : data.getUint32(offset + 20, Endian.host);
        final port = ((rawPort & 0xFF) << 8) | ((rawPort >> 8) & 0xFF);
        if (filterPort != null && port != filterPort) continue;
        final ownerPid = family == _afInet
            ? data.getUint32(offset + 20, Endian.host)
            : data.getUint32(offset + 52, Endian.host);
        final exePath = _lookupProcessPath(ownerPid);
        final exeName = exePath.isNotEmpty
            ? exePath.split(Platform.pathSeparator).last
            : '';
        out.add(
          ListeningPortOwner(
            port: port,
            pid: ownerPid,
            isIpv6: family == _afInet6,
            processName: exeName,
            executablePath: exePath,
          ),
        );
      }
      return out;
    } finally {
      if (buf != nullptr) calloc.free(buf);
      calloc.free(sizePtr);
    }
  }

  @override
  List<ListeningPortOwner> listListeningPorts({int? filterPort}) {
    if (!Platform.isWindows) return const [];
    _ensureInit();
    return [
      ..._queryTcpFamily(_afInet, filterPort: filterPort),
      ..._queryTcpFamily(_afInet6, filterPort: filterPort),
    ];
  }

  @override
  List<String> detectOtherProxyProcesses({int? ownCorePid}) {
    if (!Platform.isWindows) return const [];
    final found = <String>{};
    try {
      final listeners = listListeningPorts();
      for (final l in listeners) {
        if (ownCorePid != null && l.pid == ownCorePid) continue;
        final lower = l.processName.toLowerCase();
        if (lower.contains('clash') ||
            lower.contains('mihomo') ||
            lower.contains('v2ray') ||
            lower.contains('sing-box') ||
            lower.contains('xray') ||
            lower.contains('verge') ||
            lower.contains('nekoray')) {
          found.add('${l.processName} (PID ${l.pid}, :${l.port})');
        }
      }
    } catch (_) {}
    final list = found.toList()..sort();
    return list;
  }
}
