import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

/// Semantic classification of a Windows network adapter.
/// System tunneling pseudo-interfaces (Teredo, IP-HTTPS, 6to4, ISATAP) and
/// virtualization switches (WSL/Hyper-V/VMware/VirtualBox/Docker) MUST NEVER
/// be misclassified as competing proxy TUN adapters.
enum TunAdapterCategory {
  physical,
  systemVirtual,
  ownTun,
  thirdPartyVpn,
  foreignProxyTun,
}

/// Real network adapter entry returned by Win32 `GetAdaptersAddresses`.
@immutable
class WindowsNetworkAdapter {
  const WindowsNetworkAdapter({
    required this.index,
    required this.name,
    required this.description,
    required this.isUp,
    this.ipv4Addresses = const [],
    this.ipv6Addresses = const [],
    this.mtu = 0,
    this.ifType = 0,
    this.ipv6Index = 0,
    this.ipv4PrefixLengths = const {},
    this.ipv4DadStates = const {},
  });

  final int index;
  final String name;
  final String description;
  final bool isUp;
  final List<String> ipv4Addresses;
  final List<String> ipv6Addresses;
  final int mtu;
  final int ifType;
  final int ipv6Index;
  final Map<String, int> ipv4PrefixLengths;
  final Map<String, int> ipv4DadStates;

  /// Classifies this adapter accurately instead of treating every
  /// `IF_TYPE_TUNNEL` (131) or `IF_TYPE_PROP_VIRTUAL` (53) as a conflict.
  TunAdapterCategory classify({String ownDeviceName = 'Meridian-TUN'}) {
    final nameLower = name.trim().toLowerCase();
    final descLower = description.trim().toLowerCase();
    final hay = '$nameLower $descLower';
    final ownLower = ownDeviceName.trim().toLowerCase();

    if (nameLower == ownLower ||
        nameLower == 'meridian-tun' ||
        nameLower == 'thewyj-tun') {
      return TunAdapterCategory.ownTun;
    }

    // Always treat Windows built-in tunnel/pseudo/miniport/hypervisor/LAN
    // virtual adapters as system virtual (NEVER a TUN conflict).
    if (_isSystemVirtualAdapter(hay)) {
      return TunAdapterCategory.systemVirtual;
    }

    // Known proxy client TUN adapters (wintun / Meta Tunnel / Clash / sing-tun).
    if (_isForeignProxyTun(hay)) {
      return TunAdapterCategory.foreignProxyTun;
    }

    // Third-party VPN / gaming accelerator adapters (checked by actual route
    // conflicts rather than blindly rejected because they exist).
    if (_isThirdPartyVpnAdapter(hay)) {
      return TunAdapterCategory.thirdPartyVpn;
    }

    // Remaining `IF_TYPE_PROP_VIRTUAL` (53) or `IF_TYPE_TUNNEL` (131) without
    // known proxy/VPN signatures are treated as system virtual unless they
    // hold a competing low-metric default route (checked in route assessment).
    if (ifType == 53 || ifType == 131) {
      return TunAdapterCategory.systemVirtual;
    }
    return TunAdapterCategory.physical;
  }

  static bool _isSystemVirtualAdapter(String hay) {
    const patterns = [
      'teredo',
      'ip-https',
      'iphttps',
      '6to4',
      'isatap',
      'loopback',
      'wan miniport',
      'wi-fi direct',
      'kernel debug',
      'bluetooth',
      'hyper-v',
      'vethernet',
      'vswitch',
      'wsl',
      'vmware',
      'virtualbox',
      'vboxnet',
      'docker',
      'npcap',
      'microsoft virtual',
      'qos packet',
      'multipoint',
    ];
    for (final p in patterns) {
      if (hay.contains(p)) return true;
    }
    return false;
  }

  static bool _isForeignProxyTun(String hay) {
    const patterns = [
      'meta tunnel',
      'mihomo',
      'flclash',
      'clash',
      'sing-tun',
      'singbox',
      'sing-box',
      'nekoray',
      'v2rayn',
      'shadowrocket',
      'wintun',
      'tun2socks',
    ];
    for (final p in patterns) {
      if (hay.contains(p)) return true;
    }
    return false;
  }

  static bool _isThirdPartyVpnAdapter(String hay) {
    const patterns = [
      'radmin vpn',
      'wireguard',
      'tailscale',
      'zerotier',
      'openvpn',
      'tap-windows',
      'tap-win32',
      'qmtap',
      'netease uu',
      'uu tap',
      'cisco anyconnect',
      'pangp',
      'fortinet',
      'expressvpn',
      'nordlynx',
      'protonvpn',
      'easytier',
    ];
    for (final p in patterns) {
      if (hay.contains(p)) return true;
    }
    return false;
  }

  /// True strictly for active competing proxy TUN adapters or VPN adapters
  /// (never Teredo, IP-HTTPS, 6to4, ISATAP, Hyper-V/WSL, or WAN Miniports).
  bool get isLikelyTunOrVpn {
    final cat = classify();
    return cat == TunAdapterCategory.foreignProxyTun ||
        cat == TunAdapterCategory.thirdPartyVpn;
  }

  String get displayAddresses =>
      [...ipv4Addresses, ...ipv6Addresses].join(', ');
}

/// Real OS default route entry (IPv4 `0.0.0.0/0` or IPv6 `::/0`).
@immutable
class WindowsRouteEntry {
  const WindowsRouteEntry({
    required this.interfaceIndex,
    required this.interfaceAlias,
    required this.destinationPrefix,
    required this.nextHop,
    required this.routeMetric,
    this.interfaceMetric = 0,
  });

  final int interfaceIndex;
  final String interfaceAlias;
  final String destinationPrefix;
  final String nextHop;
  final int routeMetric;
  final int interfaceMetric;

  bool get isDefaultRoute =>
      destinationPrefix == '0.0.0.0/0' || destinationPrefix == '::/0';
  bool get isIpv6 => destinationPrefix.contains(':');
  int get totalMetric => routeMetric + interfaceMetric;

  String get summary =>
      '$destinationPrefix via $nextHop on $interfaceAlias (if=$interfaceIndex, metric=$routeMetric/$interfaceMetric)';
}

/// Severity of a detected TUN environment finding.
enum TunConflictSeverity {
  none,
  informational,
  confirmTakeover,
  blocking,
}

/// Specific reason behind a TUN environment check finding.
enum TunConflictKind {
  systemVirtualIgnored,
  disconnectedAdapterIgnored,
  thirdPartyVpnNoRouteConflict,
  foreignProxyTunActive,
  defaultRouteConflict,
  cidrOverlapConflict,
  portOccupied,
  otherProxyRunning,
}

@immutable
class TunConflictItem {
  const TunConflictItem({
    required this.kind,
    required this.severity,
    required this.adapterOrResource,
    required this.detail,
  });

  final TunConflictKind kind;
  final TunConflictSeverity severity;
  final String adapterOrResource;
  final String detail;
}

/// Complete, real OS assessment run before enabling TUN.
@immutable
class TunEnvironmentAssessment {
  const TunEnvironmentAssessment({
    required this.isElevatedAdmin,
    required this.ownAdapterUp,
    required this.conflicts,
    required this.ignoredAdapters,
    required this.defaultRoutes,
    required this.foreignProxyProcesses,
    this.blockingReason = '',
  });

  final bool isElevatedAdmin;
  final bool ownAdapterUp;
  final List<TunConflictItem> conflicts;
  final List<String> ignoredAdapters;
  final List<WindowsRouteEntry> defaultRoutes;
  final List<String> foreignProxyProcesses;
  final String blockingReason;

  List<TunConflictItem> get takeoverConflicts => [
    for (final c in conflicts)
      if (c.severity == TunConflictSeverity.confirmTakeover) c,
  ];

  List<TunConflictItem> get informationalItems => [
    for (final c in conflicts)
      if (c.severity == TunConflictSeverity.informational) c,
  ];

  bool get requiresElevation => !isElevatedAdmin;
  bool get requiresTakeoverConfirmation => takeoverConflicts.isNotEmpty;
  bool get canEnableDirectly =>
      isElevatedAdmin &&
      blockingReason.isEmpty &&
      !requiresTakeoverConfirmation;
}

/// Real privilege & helper-service readiness snapshot.
@immutable
class WindowsTunPrivilegeStatus {
  const WindowsTunPrivilegeStatus({
    required this.isElevatedAdmin,
    required this.helperServicePresent,
    required this.helperServiceRunning,
    this.helperServiceName = 'FlClashHelperService',
    this.note = '',
  });

  final bool isElevatedAdmin;
  final bool helperServicePresent;
  final bool helperServiceRunning;
  final String helperServiceName;
  final String note;

  /// TUN can safely be created if the app itself is elevated Admin.
  /// We detect `FlClashHelperService` read-only and NEVER hijack it.
  bool get canCreateTunDirectly => isElevatedAdmin;

  String get summaryLabel {
    if (isElevatedAdmin) return '管理员权限已就绪';
    if (helperServiceRunning) {
      return '当前非管理员（检测到系统 $helperServiceName 运行中，为避免冲突不擅自复用）';
    }
    return '需要管理员权限（UAC）以自动重启并开启 TUN';
  }
}

/// Result of attempting to relaunch Meridian with UAC elevation.
enum ElevationLaunchStatus {
  accepted,
  userCancelled,
  failed,
  unsupported,
}

@immutable
class ElevationLaunchResult {
  const ElevationLaunchResult({
    required this.status,
    this.errorCode = 0,
    this.message = '',
  });

  final ElevationLaunchStatus status;
  final int errorCode;
  final String message;

  bool get accepted => status == ElevationLaunchStatus.accepted;
  bool get cancelled => status == ElevationLaunchStatus.userCancelled;
}

/// High-level outcome of `WindowsTunManager.enable(...)`.
enum TunEnableOutcome {
  enabled,
  needsElevation,
  needsTakeoverConfirmation,
  failed,
}

@immutable
class TunEnableResult {
  const TunEnableResult({
    required this.outcome,
    required this.message,
    this.assessment,
  });

  final TunEnableOutcome outcome;
  final String message;
  final TunEnvironmentAssessment? assessment;

  bool get success => outcome == TunEnableOutcome.enabled;
}

/// One-shot persisted intent written right before UAC elevation relaunch so the
/// elevated Meridian instance automatically enables TUN and preserves exact
/// subscription, node selection, proxy mode, and system proxy preference.
@immutable
class PendingTunIntent {
  const PendingTunIntent({
    required this.intentToken,
    required this.sourcePid,
    required this.requestedAtIso,
    required this.tunConfig,
    this.profileId = '',
    this.outboundMode = 'rule',
    this.selectedGroupName = '',
    this.selectedNodeName = '',
    this.selectedMap = const {},
    this.sysProxyWasEnabled = false,
    this.allowTakeoverConfirmed = false,
    this.autoStartCore = true,
  });

  static const Duration maxAge = Duration(minutes: 5);

  final String intentToken;
  final int sourcePid;
  final String requestedAtIso;
  final WindowsTunConfig tunConfig;
  final String profileId;
  final String outboundMode;
  final String selectedGroupName;
  final String selectedNodeName;
  final Map<String, String> selectedMap;
  final bool sysProxyWasEnabled;
  final bool allowTakeoverConfirmed;
  final bool autoStartCore;

  bool isFresh({DateTime? now}) {
    final ts = DateTime.tryParse(requestedAtIso);
    if (ts == null) return false;
    final ref = now ?? DateTime.now();
    final diff = ref.difference(ts);
    return !diff.isNegative && diff <= maxAge;
  }

  static String generateToken() {
    final rng = math.Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'intentToken': intentToken,
    'sourcePid': sourcePid,
    'requestedAtIso': requestedAtIso,
    'tunConfig': tunConfig.toJson(),
    'profileId': profileId,
    'outboundMode': outboundMode,
    'selectedGroupName': selectedGroupName,
    'selectedNodeName': selectedNodeName,
    'selectedMap': selectedMap,
    'sysProxyWasEnabled': sysProxyWasEnabled,
    'allowTakeoverConfirmed': allowTakeoverConfirmed,
    'autoStartCore': autoStartCore,
  };

  factory PendingTunIntent.fromJson(Map<String, dynamic> json) {
    final rawMap = json['selectedMap'];
    final selMap = <String, String>{};
    if (rawMap is Map) {
      for (final e in rawMap.entries) {
        selMap[e.key.toString()] = e.value.toString();
      }
    }
    return PendingTunIntent(
      intentToken: (json['intentToken'] as String?) ?? '',
      sourcePid: (json['sourcePid'] as num?)?.toInt() ?? 0,
      requestedAtIso: (json['requestedAtIso'] as String?) ?? '',
      tunConfig: WindowsTunConfig.fromJson(
        Map<String, dynamic>.from((json['tunConfig'] as Map?) ?? const {}),
      ),
      profileId: (json['profileId'] as String?) ?? '',
      outboundMode: (json['outboundMode'] as String?) ?? 'rule',
      selectedGroupName: (json['selectedGroupName'] as String?) ?? '',
      selectedNodeName: (json['selectedNodeName'] as String?) ?? '',
      selectedMap: selMap,
      sysProxyWasEnabled: json['sysProxyWasEnabled'] == true,
      allowTakeoverConfirmed: json['allowTakeoverConfirmed'] == true,
      autoStartCore: json['autoStartCore'] != false,
    );
  }
}

/// Atomic one-shot persistence for [PendingTunIntent].
class PendingTunIntentStore {
  PendingTunIntentStore({this.fileOverride});

  final File? fileOverride;

  File _resolveFile() {
    if (fileOverride != null) return fileOverride!;
    final appData = Platform.environment['APPDATA'];
    if (Platform.isWindows && appData != null && appData.isNotEmpty) {
      return File('$appData\\Meridian\\recovery\\pending_tun_intent.json');
    }
    return File('${Directory.systemTemp.path}/meridian_pending_tun_intent.json');
  }

  Future<void> write(PendingTunIntent intent) async {
    final f = _resolveFile();
    await f.parent.create(recursive: true);
    final tmp = File(
      '${f.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(intent.toJson()),
        flush: true,
      );
      await tmp.rename(f.path);
    } catch (e) {
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
  }

  Future<PendingTunIntent?> read() async {
    try {
      final f = _resolveFile();
      if (!await f.exists()) return null;
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is Map) {
        return PendingTunIntent.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  /// Reads, verifies freshness & optional nonce token, and deletes atomically.
  Future<PendingTunIntent?> consume({String? expectedToken}) async {
    final intent = await read();
    if (intent == null) {
      await clear();
      return null;
    }
    if (!intent.isFresh()) {
      await clear();
      return null;
    }
    if (expectedToken != null &&
        expectedToken.isNotEmpty &&
        intent.intentToken != expectedToken) {
      // Do not consume another instance's valid pending intent on token mismatch.
      return null;
    }
    await clear();
    return intent;
  }

  Future<void> clear() async {
    try {
      final f = _resolveFile();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

/// TUN configuration aligned with Mihomo `sing-tun`, FlClash, and Clash Party `tun.tsx`.
@immutable
class WindowsTunConfig {
  const WindowsTunConfig({
    this.device = 'Meridian-TUN',
    this.stack = 'mixed',
    this.autoRoute = true,
    this.strictRoute = true,
    this.autoDetectInterface = true,
    this.dnsHijack = const ['any:53'],
    this.mtu = 9000,
    this.inet4Address = '172.19.0.1/30',
    this.inet6Address = 'fdfe:dcba:9876::1/126',
    this.enableIpv6 = false,
    this.routeExcludeAddress = const [],
    this.excludeInterface = const [],
  });

  static const List<String> supportedStacks = [
    'mixed',
    'gvisor',
    'system',
    'mips',
  ];

  final String device;
  final String stack;
  final bool autoRoute;
  final bool strictRoute;
  final bool autoDetectInterface;
  final List<String> dnsHijack;
  final int mtu;
  final String inet4Address;
  final String inet6Address;
  final bool enableIpv6;
  final List<String> routeExcludeAddress;
  final List<String> excludeInterface;

  WindowsTunConfig copyWith({
    String? device,
    String? stack,
    bool? autoRoute,
    bool? strictRoute,
    bool? autoDetectInterface,
    List<String>? dnsHijack,
    int? mtu,
    String? inet4Address,
    String? inet6Address,
    bool? enableIpv6,
    List<String>? routeExcludeAddress,
    List<String>? excludeInterface,
  }) {
    return WindowsTunConfig(
      device: device ?? this.device,
      stack: stack ?? this.stack,
      autoRoute: autoRoute ?? this.autoRoute,
      strictRoute: strictRoute ?? this.strictRoute,
      autoDetectInterface: autoDetectInterface ?? this.autoDetectInterface,
      dnsHijack: dnsHijack ?? this.dnsHijack,
      mtu: (mtu ?? this.mtu).clamp(1280, 65535),
      inet4Address: inet4Address ?? this.inet4Address,
      inet6Address: inet6Address ?? this.inet6Address,
      enableIpv6: enableIpv6 ?? this.enableIpv6,
      routeExcludeAddress: routeExcludeAddress ?? this.routeExcludeAddress,
      excludeInterface: excludeInterface ?? this.excludeInterface,
    );
  }

  /// Validates config before attempting to create a virtual adapter.
  String? validate() {
    if (device.trim().isEmpty) return '虚拟网卡名称不能为空';
    if (!supportedStacks.contains(stack.toLowerCase())) {
      return '不支持的 TUN 协议栈：$stack';
    }
    if (mtu < 1280 || mtu > 65535) return 'MTU 必须在 1280..65535 之间';
    if (!_isValidCidr(inet4Address)) return '无效的 IPv4 CIDR：$inet4Address';
    if (enableIpv6 && !_isValidCidr(inet6Address)) {
      return '无效的 IPv6 CIDR：$inet6Address';
    }
    for (final cidr in routeExcludeAddress) {
      if (!_isValidCidr(cidr)) return '无效的排除路由网段：$cidr';
    }
    return null;
  }

  static bool _isValidCidr(String raw) {
    final parts = raw.trim().split('/');
    if (parts.length != 2) return false;
    final addr = InternetAddress.tryParse(parts[0]);
    final prefix = int.tryParse(parts[1]);
    if (addr == null || prefix == null) return false;
    if (addr.type == InternetAddressType.IPv4) {
      return prefix >= 0 && prefix <= 32;
    }
    return prefix >= 0 && prefix <= 128;
  }

  /// Builds the exact Mihomo YAML `tun:` map.
  Map<String, dynamic> toMihomoMap({required bool enable}) => {
    'enable': enable,
    'device': device.trim(),
    'stack': stack.toLowerCase(),
    'auto-route': autoRoute,
    'strict-route': strictRoute,
    'auto-detect-interface': autoDetectInterface,
    'dns-hijack': dnsHijack.isEmpty ? ['any:53'] : dnsHijack,
    'mtu': mtu,
    'inet4-address': [inet4Address],
    if (enableIpv6) 'inet6-address': [inet6Address],
    if (routeExcludeAddress.isNotEmpty)
      'route-exclude-address': routeExcludeAddress,
    if (excludeInterface.isNotEmpty) 'exclude-interface': excludeInterface,
  };

  Map<String, dynamic> toJson() => {
    'device': device,
    'stack': stack,
    'autoRoute': autoRoute,
    'strictRoute': strictRoute,
    'autoDetectInterface': autoDetectInterface,
    'dnsHijack': dnsHijack,
    'mtu': mtu,
    'inet4Address': inet4Address,
    'inet6Address': inet6Address,
    'enableIpv6': enableIpv6,
    'routeExcludeAddress': routeExcludeAddress,
    'excludeInterface': excludeInterface,
  };

  factory WindowsTunConfig.fromJson(Map<String, dynamic> json) =>
      WindowsTunConfig(
        device: (json['device'] as String?) ?? 'Meridian-TUN',
        stack: (json['stack'] as String?) ?? 'mixed',
        autoRoute: json['autoRoute'] != false,
        strictRoute: json['strictRoute'] != false,
        autoDetectInterface: json['autoDetectInterface'] != false,
        dnsHijack: (json['dnsHijack'] is List)
            ? (json['dnsHijack'] as List).map((e) => e.toString()).toList()
            : const ['any:53'],
        mtu: ((json['mtu'] as num?)?.toInt() ?? 9000).clamp(1280, 65535),
        inet4Address: (json['inet4Address'] as String?) ?? '172.19.0.1/30',
        inet6Address:
            (json['inet6Address'] as String?) ?? 'fdfe:dcba:9876::1/126',
        enableIpv6: json['enableIpv6'] == true,
        routeExcludeAddress: (json['routeExcludeAddress'] is List)
            ? (json['routeExcludeAddress'] as List)
                .map((e) => e.toString())
                .toList()
            : const [],
        excludeInterface: (json['excludeInterface'] is List)
            ? (json['excludeInterface'] as List)
                .map((e) => e.toString())
                .toList()
            : const [],
      );
}

/// Persisted TUN recovery record to detect orphan adapters/routes after crash.
@immutable
class TunRecoveryRecord {
  const TunRecoveryRecord({
    required this.deviceName,
    required this.appliedByPid,
    required this.appliedAtIso,
  });

  final String deviceName;
  final int appliedByPid;
  final String appliedAtIso;

  Map<String, dynamic> toJson() => {
    'deviceName': deviceName,
    'appliedByPid': appliedByPid,
    'appliedAtIso': appliedAtIso,
  };

  factory TunRecoveryRecord.fromJson(Map<String, dynamic> json) =>
      TunRecoveryRecord(
        deviceName: (json['deviceName'] as String?) ?? '',
        appliedByPid: (json['appliedByPid'] as num?)?.toInt() ?? 0,
        appliedAtIso: (json['appliedAtIso'] as String?) ?? '',
      );
}

/// Immutable off-thread snapshot returned by [AsyncWindowsTunEnvironment].
@immutable
class WindowsTunEnvSnapshot {
  const WindowsTunEnvSnapshot({
    required this.privilege,
    required this.adapters,
    required this.defaultRoutes,
    required this.foreignProxyProcesses,
  });

  final WindowsTunPrivilegeStatus privilege;
  final List<WindowsNetworkAdapter> adapters;
  final List<WindowsRouteEntry> defaultRoutes;
  final List<String> foreignProxyProcesses;
}

/// Optional async capability interface so native OS enumeration runs inside
/// a background isolate without breaking existing `implements WindowsTunEnvironment`
/// test stubs.
abstract interface class AsyncWindowsTunEnvironment {
  Future<WindowsTunEnvSnapshot> captureSnapshotAsync({
    bool includeHelperService = true,
  });
  Future<List<WindowsNetworkAdapter>> listAdaptersAsync();
  Future<List<WindowsRouteEntry>> listDefaultRoutesAsync();
}

/// Abstract OS TUN environment adapter for clean testing without creating
/// live virtual adapters on the user's host.
abstract interface class WindowsTunEnvironment {
  bool get isSupported;
  WindowsTunPrivilegeStatus checkPrivilege();
  List<WindowsNetworkAdapter> listAdapters();
  List<WindowsRouteEntry> listDefaultRoutes() => const [];
  List<String> detectOtherProxyProcesses() => const [];
  ElevationLaunchResult requestElevationRelaunchWithStatus({
    List<String> extraArgs = const [],
  }) => ElevationLaunchResult(
    status: requestElevationRelaunch()
        ? ElevationLaunchStatus.accepted
        : ElevationLaunchStatus.failed,
  );
  bool requestElevationRelaunch();
  bool isPidAlive(int pid);
}

/// Callback invoked when applying/disabling TUN in the running Mihomo core.
typedef CoreTunApplyFn = Future<({bool success, String error})> Function(
  Map<String, dynamic> tunConfig,
);

/// Pure IPv4 CIDR helper for checking subnet overlap with our TUN address.
bool ipv4AddressOverlapsCidr(String ipRaw, String cidrRaw) {
  final parts = cidrRaw.trim().split('/');
  if (parts.length != 2) return false;
  final prefix = int.tryParse(parts[1]);
  final ip = InternetAddress.tryParse(ipRaw.trim());
  final net = InternetAddress.tryParse(parts[0].trim());
  if (ip == null ||
      net == null ||
      prefix == null ||
      prefix < 0 ||
      prefix > 32 ||
      ip.type != InternetAddressType.IPv4 ||
      net.type != InternetAddressType.IPv4) {
    return false;
  }
  final mask = prefix == 0 ? 0 : (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF;
  int toInt(InternetAddress a) {
    final b = a.rawAddress;
    return (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
  }
  return (toInt(ip) & mask) == (toInt(net) & mask);
}

/// Manages Windows TUN configuration, privilege checks, accurate virtual
/// adapter & route conflict analysis, UAC elevation intent persistence,
/// network-switch detection, recovery journal, and coexistence with System Proxy.
class WindowsTunManager extends ChangeNotifier {
  WindowsTunManager({
    WindowsTunEnvironment? environment,
    this.journalFileOverride,
    PendingTunIntentStore? intentStore,
  })  : _env = environment ?? NativeWindowsTunEnvironment(),
        intentStore = intentStore ?? PendingTunIntentStore();

  final WindowsTunEnvironment _env;
  final File? journalFileOverride;
  final PendingTunIntentStore intentStore;

  bool get isSupported => _env.isSupported;

  WindowsTunConfig _config = const WindowsTunConfig();
  WindowsTunConfig get config => _config;

  WindowsTunPrivilegeStatus _privilege = const WindowsTunPrivilegeStatus(
    isElevatedAdmin: false,
    helperServicePresent: false,
    helperServiceRunning: false,
  );
  WindowsTunPrivilegeStatus get privilege => _privilege;

  List<WindowsNetworkAdapter> _adapters = const [];
  List<WindowsNetworkAdapter> get adapters => _adapters;

  List<WindowsRouteEntry> _defaultRoutes = const [];
  List<WindowsRouteEntry> get defaultRoutes => _defaultRoutes;

  List<String> _foreignProxyProcesses = const [];
  List<String> get foreignProxyProcesses => _foreignProxyProcesses;

  TunEnvironmentAssessment? _lastAssessment;
  TunEnvironmentAssessment? get lastAssessment => _lastAssessment;

  bool _enabled = false;
  bool get isEnabled => _enabled;

  bool _reloading = false;
  bool get isReloading => _reloading;

  /// Suppresses premature disconnect sync while an intentional config reload
  /// is recreating core listeners/TUN. Callers must clear this in `finally`
  /// and trigger a real [refreshEnvironment] afterwards.
  void setReloading(bool value) {
    if (_reloading == value) return;
    _reloading = value;
  }

  bool _busy = false;
  bool get isBusy => _busy;

  String _lastError = '';
  String get lastError => _lastError;

  String _lastMessage = '';
  String get lastMessage => _lastMessage;

  String _lastNetworkFingerprint = '';
  TunRecoveryRecord? _orphanRecord;
  TunRecoveryRecord? get orphanRecord => _orphanRecord;

  Timer? _networkWatchTimer;
  Future<void>? _refreshInFlight;
  DateTime? _lastFullRefreshAt;
  DateTime? _lastHelperCheckAt;
  bool _cachedHelperPresent = false;
  bool _cachedHelperRunning = false;
  String _lastNotifySignature = '';
  int _watchTickCount = 0;
  bool _inBackground = false;
  bool _watchTickRunning = false;
  static const Duration _fullRefreshCacheTtl = Duration(milliseconds: 2500);
  static const Duration _helperServiceCacheTtl = Duration(seconds: 15);
  static const Duration _envProbeTimeout = Duration(seconds: 8);
  VoidCallback? onNetworkChanged;
  VoidCallback? onExternalTunLost;
  bool _disposed = false;

  /// Adjusts network watcher polling interval between foreground (5s) and
  /// background/locked (20s) to reduce idle CPU wakeups.
  void setBackground(bool background) {
    if (_inBackground == background) return;
    _inBackground = background;
    if (_networkWatchTimer != null && _enabled && !_disposed) {
      _startNetworkWatch();
    }
  }

  File _resolveJournalFile() {
    if (journalFileOverride != null) return journalFileOverride!;
    final appData = Platform.environment['APPDATA'];
    if (Platform.isWindows && appData != null && appData.isNotEmpty) {
      return File('$appData\\Meridian\\recovery\\tun_journal.json');
    }
    return File('${Directory.systemTemp.path}/meridian_tun_journal.json');
  }

  /// Active virtual adapter matching our configured [WindowsTunConfig.device]
  /// (or legacy `TheWYJ-TUN`).
  WindowsNetworkAdapter? get activeOwnAdapter {
    final target = _config.device.trim().toLowerCase();
    for (final a in _adapters) {
      final n = a.name.trim().toLowerCase();
      if (n == target) return a;
    }
    for (final a in _adapters) {
      if (a.classify(ownDeviceName: _config.device) ==
          TunAdapterCategory.ownTun) {
        return a;
      }
    }
    return null;
  }

  /// Adapters that ACTUALLY conflict with enabling Meridian TUN (excludes
  /// Teredo, IP-HTTPS, 6to4, ISATAP, WSL/Hyper-V, WAN Miniports, disconnected
  /// adapters, and low-priority VPN adapters without competing default routes).
  List<WindowsNetworkAdapter> get foreignTunAdapters {
    final assessment = _lastAssessment ?? _buildAssessment();
    final conflictingNames = {
      for (final c in assessment.takeoverConflicts)
        c.adapterOrResource.toLowerCase(),
    };
    return [
      for (final a in _adapters)
        if (a.isUp &&
            (a.classify(ownDeviceName: _config.device) ==
                    TunAdapterCategory.foreignProxyTun ||
                conflictingNames.contains(a.name.toLowerCase())))
          a,
    ];
  }

  /// Real OS truth: true only when our configured adapter is actually UP.
  bool get isAdapterActuallyUp => activeOwnAdapter?.isUp == true;

  TunEnvironmentAssessment _buildAssessment({
    List<String> additionalWarnings = const [],
  }) {
    final conflicts = <TunConflictItem>[];
    final ignored = <String>[];
    final byIndex = <int, WindowsNetworkAdapter>{
      for (final a in _adapters) a.index: a,
    };

    for (final a in _adapters) {
      final cat = a.classify(ownDeviceName: _config.device);
      if (cat == TunAdapterCategory.ownTun) continue;
      if (cat == TunAdapterCategory.systemVirtual) {
        ignored.add('${a.name}（系统虚拟/隧道接口，不冲突）');
        continue;
      }
      if (!a.isUp) {
        if (cat == TunAdapterCategory.foreignProxyTun ||
            cat == TunAdapterCategory.thirdPartyVpn) {
          ignored.add('${a.name}（已断开，不冲突）');
        }
        continue;
      }

      final adapterRoutes = [
        for (final r in _defaultRoutes)
          if ((r.interfaceIndex == a.index ||
                  (a.ipv6Index > 0 && r.interfaceIndex == a.ipv6Index)) &&
              r.isDefaultRoute)
            r,
      ];
      final hasLowMetricDefaultRoute =
          adapterRoutes.any((r) => r.totalMetric <= 100);
      final overlapsTunSubnet = a.ipv4Addresses.any(
        (ip) => ipv4AddressOverlapsCidr(ip, _config.inet4Address),
      );

      if (cat == TunAdapterCategory.foreignProxyTun) {
        conflicts.add(
          TunConflictItem(
            kind: TunConflictKind.foreignProxyTunActive,
            severity: TunConflictSeverity.confirmTakeover,
            adapterOrResource: a.name,
            detail: adapterRoutes.isNotEmpty
                ? '检测到其他代理虚拟网卡 ${a.name} (${a.description}) 正在接管默认路由：${adapterRoutes.map((r) => r.summary).join("；")}'
                : '检测到其他代理虚拟网卡 ${a.name} (${a.description}) 处于开启状态',
          ),
        );
      } else if (overlapsTunSubnet) {
        conflicts.add(
          TunConflictItem(
            kind: TunConflictKind.cidrOverlapConflict,
            severity: TunConflictSeverity.confirmTakeover,
            adapterOrResource: a.name,
            detail:
                '网卡 ${a.name} 的 IPv4 地址 (${a.ipv4Addresses.join(", ")}) 与 TUN 网段 ${_config.inet4Address} 重叠',
          ),
        );
      } else if (cat == TunAdapterCategory.thirdPartyVpn) {
        if (hasLowMetricDefaultRoute) {
          conflicts.add(
            TunConflictItem(
              kind: TunConflictKind.defaultRouteConflict,
              severity: TunConflictSeverity.confirmTakeover,
              adapterOrResource: a.name,
              detail:
                  '第三方 VPN 网卡 ${a.name} 持有高优先级默认路由：${adapterRoutes.map((r) => r.summary).join("；")}',
            ),
          );
        } else {
          conflicts.add(
            TunConflictItem(
              kind: TunConflictKind.thirdPartyVpnNoRouteConflict,
              severity: TunConflictSeverity.informational,
              adapterOrResource: a.name,
              detail: adapterRoutes.isNotEmpty
                  ? '第三方 VPN 网卡 ${a.name} 活跃，但路由优先级较低（${adapterRoutes.first.routeMetric}），通常不阻塞 TUN'
                  : '第三方 VPN 网卡 ${a.name} 活跃，未发现默认路由或网段冲突',
            ),
          );
        }
      }
    }

    // Check default routes referencing an unknown non-physical adapter name
    for (final r in _defaultRoutes) {
      if (!r.isDefaultRoute || r.totalMetric > 100) continue;
      final a = byIndex[r.interfaceIndex];
      if (a != null) continue;
      final hay = r.interfaceAlias.toLowerCase();
      if (hay.contains('mihomo') || hay.contains('clash') || hay.contains('sing-tun')) {
        conflicts.add(
          TunConflictItem(
            kind: TunConflictKind.defaultRouteConflict,
            severity: TunConflictSeverity.confirmTakeover,
            adapterOrResource: r.interfaceAlias,
            detail: '默认路由正由 ${r.interfaceAlias} 接管：${r.summary}',
          ),
        );
      }
    }

    for (final w in additionalWarnings) {
      if (w.trim().isNotEmpty) {
        conflicts.add(
          TunConflictItem(
            kind: TunConflictKind.otherProxyRunning,
            severity: TunConflictSeverity.informational,
            adapterOrResource: 'proxy-service',
            detail: w,
          ),
        );
      }
    }

    return TunEnvironmentAssessment(
      isElevatedAdmin: _privilege.isElevatedAdmin,
      ownAdapterUp: isAdapterActuallyUp,
      conflicts: conflicts,
      ignoredAdapters: ignored,
      defaultRoutes: _defaultRoutes,
      foreignProxyProcesses: _foreignProxyProcesses,
    );
  }

  /// Performs a full read-only environment assessment (privilege, adapters,
  /// default routes, running proxy services) without altering host state.
  Future<TunEnvironmentAssessment> assessEnvironment() async {
    final env = _env;
    if (env is! AsyncWindowsTunEnvironment) {
      _privilege = env.checkPrivilege();
      _adapters = env.listAdapters();
      _defaultRoutes = env.listDefaultRoutes();
      _foreignProxyProcesses = env.detectOtherProxyProcesses();
      _lastFullRefreshAt = DateTime.now();
      _lastAssessment = _buildAssessment();
      _lastNetworkFingerprint = _fingerprint(_adapters);
    } else {
      await refreshEnvironment(force: false);
    }
    return _lastAssessment!;
  }

  String _fingerprint(List<WindowsNetworkAdapter> list) {
    final target = _config.device.trim().toLowerCase();
    final parts = [
      for (final a in list)
        if (a.isUp &&
            a.name.trim().toLowerCase() != target &&
            a.classify(ownDeviceName: _config.device) !=
                TunAdapterCategory.systemVirtual)
          '${a.index}:${a.ipv4Addresses.join(",")}',
    ]..sort();
    return parts.join('|');
  }

  String _computeNotifySignature() {
    final adapterSig = [
      for (final a in _adapters)
        '${a.index}:${a.isUp ? 1 : 0}:${a.ipv4Addresses.join(",")}',
    ].join(';');
    final routeSig = [
      for (final r in _defaultRoutes)
        '${r.interfaceIndex}:${r.destinationPrefix}:${r.nextHop}:${r.routeMetric}/${r.interfaceMetric}',
    ].join(';');
    final procSig = _foreignProxyProcesses.join(',');
    final conflictSig = [
      for (final c in _lastAssessment?.conflicts ?? const <TunConflictItem>[])
        '${c.kind.name}:${c.severity.name}:${c.adapterOrResource}:${c.detail}',
    ].join('|');
    return '${_privilege.isElevatedAdmin}|${_privilege.helperServicePresent}|'
        '${_privilege.helperServiceRunning}|$_enabled|$_busy|$_lastError|'
        '$_lastMessage|${_orphanRecord?.deviceName ?? ""}|$adapterSig|'
        '$routeSig|$procSig|$conflictSig';
  }

  void _notifyIfChanged() {
    final next = _computeNotifySignature();
    if (next == _lastNotifySignature) return;
    _lastNotifySignature = next;
    _safeNotify();
  }

  Future<void> refreshEnvironment({
    bool checkJournal = false,
    bool force = false,
    bool adaptersOnly = false,
  }) async {
    if (!isSupported) return;

    // Single-flight dedup: share any active refresh rather than stacking scans.
    final active = _refreshInFlight;
    if (active != null) {
      await active;
      if (!force && !checkJournal) return;
    }

    // Short-TTL cache ONLY for real async OS enumeration (never mask instant
    // state flips in synchronous test stubs!).
    final lastFull = _lastFullRefreshAt;
    if (_env is AsyncWindowsTunEnvironment &&
        !force &&
        !checkJournal &&
        !adaptersOnly &&
        lastFull != null &&
        DateTime.now().difference(lastFull) < _fullRefreshCacheTtl &&
        _lastAssessment != null) {
      return;
    }

    final future = _doRefreshEnvironment(
      checkJournal: checkJournal,
      adaptersOnly: adaptersOnly,
    );
    _refreshInFlight = future;
    try {
      await future;
    } finally {
      if (identical(_refreshInFlight, future)) {
        _refreshInFlight = null;
      }
    }
  }

  Future<void> _doRefreshEnvironment({
    required bool checkJournal,
    required bool adaptersOnly,
  }) async {
    final env = _env;
    final asyncEnv = env is AsyncWindowsTunEnvironment
        ? env as AsyncWindowsTunEnvironment
        : null;
    if (adaptersOnly && _lastAssessment != null) {
      final nextAdapters = asyncEnv != null
          ? await asyncEnv.listAdaptersAsync().timeout(
                _envProbeTimeout,
                onTimeout: () => _adapters,
              )
          : env.listAdapters();
      if (_disposed) return;
      _adapters = nextAdapters;
      final fp = _fingerprint(_adapters);
      final changed = _lastNetworkFingerprint.isNotEmpty &&
          fp != _lastNetworkFingerprint;
      if (_enabled && changed) {
        _lastMessage = '检测到宿主机网络切换，已触发连接重置与出口复核';
        onNetworkChanged?.call();
      }
      _lastNetworkFingerprint = fp;
      if (_enabled && !isAdapterActuallyUp && !_busy && !_reloading) {
        _handleExternalTunLost();
      }
      _lastAssessment = _buildAssessment();
      if (changed) {
        // Refresh full route/process state off-thread when network topology shifted.
        await _doRefreshEnvironment(checkJournal: false, adaptersOnly: false);
        return;
      }
      _notifyIfChanged();
      return;
    }

    final now = DateTime.now();
    final needHelper = _lastHelperCheckAt == null ||
        now.difference(_lastHelperCheckAt!) >= _helperServiceCacheTtl;

    if (asyncEnv != null) {
      try {
        final snap = await asyncEnv
            .captureSnapshotAsync(includeHelperService: needHelper)
            .timeout(_envProbeTimeout);
        if (_disposed) return;
        if (needHelper) {
          _lastHelperCheckAt = now;
          _cachedHelperPresent = snap.privilege.helperServicePresent;
          _cachedHelperRunning = snap.privilege.helperServiceRunning;
          _privilege = snap.privilege;
        } else {
          _privilege = WindowsTunPrivilegeStatus(
            isElevatedAdmin: snap.privilege.isElevatedAdmin,
            helperServicePresent: _cachedHelperPresent,
            helperServiceRunning: _cachedHelperRunning,
            helperServiceName: snap.privilege.helperServiceName,
            note: snap.privilege.note,
          );
        }
        _adapters = snap.adapters;
        _defaultRoutes = snap.defaultRoutes;
        _foreignProxyProcesses = snap.foreignProxyProcesses;
      } catch (_) {
        if (_disposed) return;
      }
    } else {
      _privilege = env.checkPrivilege();
      _adapters = env.listAdapters();
      _defaultRoutes = env.listDefaultRoutes();
      _foreignProxyProcesses = env.detectOtherProxyProcesses();
    }

    _lastFullRefreshAt = DateTime.now();
    _lastAssessment = _buildAssessment();

    final fp = _fingerprint(_adapters);
    if (_enabled &&
        _lastNetworkFingerprint.isNotEmpty &&
        fp != _lastNetworkFingerprint) {
      _lastMessage = '检测到宿主机网络切换，已触发连接重置与出口复核';
      onNetworkChanged?.call();
    }
    _lastNetworkFingerprint = fp;

    // Sync real state if adapter vanished unexpectedly.
    if (_enabled && !isAdapterActuallyUp && !_busy && !_reloading) {
      _handleExternalTunLost();
    }

    if (checkJournal) {
      await _inspectOrphanJournal();
    }
    _notifyIfChanged();
  }

  void _handleExternalTunLost() {
    _enabled = false;
    _lastError = '虚拟网卡 ${_config.device} 已断开或被外部移除';
    _networkWatchTimer?.cancel();
    _networkWatchTimer = null;
    unawaited(_clearJournal());
    onExternalTunLost?.call();
  }

  Future<void> _inspectOrphanJournal() async {
    try {
      final f = _resolveJournalFile();
      if (!await f.exists()) {
        _orphanRecord = null;
        return;
      }
      final rec = TunRecoveryRecord.fromJson(
        jsonDecode(await f.readAsString()) as Map<String, dynamic>,
      );
      final alive = rec.appliedByPid > 0 && _env.isPidAlive(rec.appliedByPid);
      if (alive && rec.appliedByPid != pid) return;
      final stillUp = _adapters.any(
        (a) =>
            a.name.trim().toLowerCase() == rec.deviceName.trim().toLowerCase() &&
            a.isUp,
      );
      if (!alive && stillUp) {
        _orphanRecord = rec;
      } else if (!alive && !stillUp) {
        await f.delete();
        _orphanRecord = null;
      }
    } catch (_) {}
  }

  Future<void> _writeJournal() async {
    final f = _resolveJournalFile();
    await f.parent.create(recursive: true);
    final rec = TunRecoveryRecord(
      deviceName: _config.device,
      appliedByPid: pid,
      appliedAtIso: DateTime.now().toIso8601String(),
    );
    final tmp = File(
      '${f.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(rec.toJson()),
        flush: true,
      );
      await tmp.rename(f.path);
    } catch (_) {
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
  }

  Future<void> _clearJournal() async {
    try {
      final f = _resolveJournalFile();
      if (await f.exists()) await f.delete();
    } catch (_) {}
    _orphanRecord = null;
  }

  void updateConfig(WindowsTunConfig next) {
    _config = next;
    _lastAssessment = _buildAssessment();
    _safeNotify();
  }

  bool requestElevationRelaunch({List<String> extraArgs = const []}) =>
      _env.requestElevationRelaunchWithStatus(extraArgs: extraArgs).accepted;

  ElevationLaunchResult requestElevationRelaunchWithStatus({
    List<String> extraArgs = const [],
  }) => _env.requestElevationRelaunchWithStatus(extraArgs: extraArgs);

  /// Saves a one-shot [PendingTunIntent] and triggers foreground UAC relaunch
  /// matching Clash Party's exact Windows elevation pattern.
  ///
  /// Never bypasses UAC! If the user declines UAC, deletes the pending intent
  /// immediately and returns `ElevationLaunchStatus.userCancelled`.
  Future<ElevationLaunchResult> persistIntentAndRequestElevation(
    PendingTunIntent intent,
  ) async {
    await intentStore.write(intent);
    final extraArgs = <String>[
      '--admin-restart-for-tun',
      '--admin-restart-wait-pid=${intent.sourcePid}',
      '--tun-intent-token=${intent.intentToken}',
    ];
    final res = _env.requestElevationRelaunchWithStatus(extraArgs: extraArgs);
    if (!res.accepted) {
      await intentStore.clear();
      _lastError = res.cancelled
          ? '已取消管理员权限申请，TUN 未开启'
          : (res.message.isNotEmpty ? res.message : '申请管理员权限失败，TUN 未开启');
      _safeNotify();
    } else {
      _lastError = '';
      _lastMessage = '已通过 UAC 授权，正在以管理员身份重启并自动开启 TUN…';
      _safeNotify();
    }
    return res;
  }

  /// Safely enables Windows TUN with real precondition & route checks:
  /// 1. Validates config (CIDRs, MTU, stack);
  /// 2. Checks elevation/privilege (returns `needsElevation` when non-admin);
  /// 3. Runs accurate adapter + route conflict analysis (Teredo/WSL/disconnected
  ///    adapters are IGNORED, NOT treated as conflicts);
  /// 4. Applies Mihomo `tun` config and verifies adapter comes UP;
  /// 5. Rolls back to `enable: false` if anything fails!
  Future<({bool success, String message})> enable({
    required bool coreRunning,
    required CoreTunApplyFn applyToCore,
    bool allowTakeoverConfirmed = false,
  }) async {
    final res = await enableDetailed(
      coreRunning: coreRunning,
      applyToCore: applyToCore,
      allowTakeoverConfirmed: allowTakeoverConfirmed,
    );
    return (success: res.success, message: res.message);
  }

  Future<TunEnableResult> enableDetailed({
    required bool coreRunning,
    required CoreTunApplyFn applyToCore,
    bool allowTakeoverConfirmed = false,
  }) async {
    if (_busy) {
      return const TunEnableResult(
        outcome: TunEnableOutcome.failed,
        message: 'TUN 状态变更正在进行中，请勿重复操作',
      );
    }
    if (!isSupported) {
      _lastError = '当前平台不支持 Windows TUN';
      _safeNotify();
      return TunEnableResult(outcome: TunEnableOutcome.failed, message: _lastError);
    }
    final validationErr = _config.validate();
    if (validationErr != null) {
      _lastError = validationErr;
      _safeNotify();
      return TunEnableResult(outcome: TunEnableOutcome.failed, message: _lastError);
    }

    _busy = true;
    _safeNotify();
    try {
      final env = _env;
      if (env is! AsyncWindowsTunEnvironment) {
        _privilege = env.checkPrivilege();
        _adapters = env.listAdapters();
        _defaultRoutes = env.listDefaultRoutes();
        _foreignProxyProcesses = env.detectOtherProxyProcesses();
        _lastFullRefreshAt = DateTime.now();
        _lastAssessment = _buildAssessment();
        _lastNetworkFingerprint = _fingerprint(_adapters);
      } else {
        await refreshEnvironment(force: false);
      }
      final assessment = _lastAssessment!;

      if (!_privilege.canCreateTunDirectly) {
        _lastError = '权限不足：需要管理员权限（UAC）才能开启 Windows TUN';
        return TunEnableResult(
          outcome: TunEnableOutcome.needsElevation,
          message: _lastError,
          assessment: assessment,
        );
      }

      if (!coreRunning) {
        _lastError = '请先启动 Mihomo 内核后再开启 TUN';
        return TunEnableResult(
          outcome: TunEnableOutcome.failed,
          message: _lastError,
          assessment: assessment,
        );
      }

      final takeoverConflicts = assessment.takeoverConflicts;
      if (takeoverConflicts.isNotEmpty && !allowTakeoverConfirmed) {
        final summary = takeoverConflicts.map((e) => e.detail).join('；');
        _lastError = '检测到真实的第三方路由/虚拟网卡冲突，需要确认接管：$summary';
        return TunEnableResult(
          outcome: TunEnableOutcome.needsTakeoverConfirmation,
          message: _lastError,
          assessment: assessment,
        );
      }

      await _writeJournal();
      final res = await applyToCore(_config.toMihomoMap(enable: true));
      if (!res.success) {
        await applyToCore({'enable': false});
        await _clearJournal();
        _lastError = 'TUN 启动失败：${res.error}';
        return TunEnableResult(
          outcome: TunEnableOutcome.failed,
          message: _lastError,
          assessment: assessment,
        );
      }

      // Confirm adapter creation off the UI thread (poll up to ~2.5s).
      final asyncEnv = env is AsyncWindowsTunEnvironment
          ? env as AsyncWindowsTunEnvironment
          : null;
      _adapters = asyncEnv != null
          ? await asyncEnv.listAdaptersAsync().timeout(
                _envProbeTimeout,
                onTimeout: () => _adapters,
              )
          : env.listAdapters();
      for (var i = 0; i < 10 && !isAdapterActuallyUp; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        _adapters = asyncEnv != null
            ? await asyncEnv.listAdaptersAsync().timeout(
                  _envProbeTimeout,
                  onTimeout: () => _adapters,
                )
            : env.listAdapters();
      }
      _defaultRoutes = asyncEnv != null
          ? await asyncEnv.listDefaultRoutesAsync().timeout(
                _envProbeTimeout,
                onTimeout: () => _defaultRoutes,
              )
          : env.listDefaultRoutes();
      _lastFullRefreshAt = DateTime.now();
      _lastAssessment = _buildAssessment();

      if (!isAdapterActuallyUp) {
        await applyToCore({'enable': false});
        await _clearJournal();
        _lastError = '内核已接收配置但虚拟网卡 ${_config.device} 未能就绪，已安全回滚路由';
        return TunEnableResult(
          outcome: TunEnableOutcome.failed,
          message: _lastError,
          assessment: _lastAssessment,
        );
      }

      _enabled = true;
      _lastError = '';
      final own = activeOwnAdapter!;
      final routeAdded = _defaultRoutes.any(
        (r) =>
            (r.interfaceIndex == own.index ||
                (own.ipv6Index > 0 && r.interfaceIndex == own.ipv6Index)) &&
            r.isDefaultRoute,
      );
      _lastMessage = routeAdded || !_config.autoRoute
          ? 'TUN 虚拟网卡 ${_config.device} 已启动并接管路由（${_config.stack}）'
          : 'TUN 虚拟网卡 ${_config.device} 已启动（${_config.stack}，未检测到默认路由项，请复核 auto-route）';
      _startNetworkWatch();
      return TunEnableResult(
        outcome: TunEnableOutcome.enabled,
        message: _lastMessage,
        assessment: _lastAssessment,
      );
    } catch (e) {
      try {
        await applyToCore({'enable': false});
      } catch (_) {}
      await _clearJournal();
      _lastError = 'TUN 启动异常：$e（已尝试回滚）';
      return TunEnableResult(
        outcome: TunEnableOutcome.failed,
        message: _lastError,
        assessment: _lastAssessment,
      );
    } finally {
      _busy = false;
      _safeNotify();
    }
  }

  Future<({bool success, String message})> disable({
    required CoreTunApplyFn applyToCore,
  }) async {
    if (_busy) {
      return (success: false, message: 'TUN 状态变更正在进行中，请勿重复操作');
    }
    _busy = true;
    _safeNotify();
    try {
      final res = await applyToCore({'enable': false});
      final env = _env;
      final asyncEnv = env is AsyncWindowsTunEnvironment
          ? env as AsyncWindowsTunEnvironment
          : null;
      _adapters = asyncEnv != null
          ? await asyncEnv.listAdaptersAsync().timeout(
                _envProbeTimeout,
                onTimeout: () => _adapters,
              )
          : env.listAdapters();
      // Give WinTUN up to 2s to tear down when core accepted disable cleanly.
      if (res.success) {
        for (var i = 0; i < 8 && isAdapterActuallyUp; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          _adapters = asyncEnv != null
              ? await asyncEnv.listAdaptersAsync().timeout(
                    _envProbeTimeout,
                    onTimeout: () => _adapters,
                  )
              : env.listAdapters();
        }
      }
      _defaultRoutes = asyncEnv != null
          ? await asyncEnv.listDefaultRoutesAsync().timeout(
                _envProbeTimeout,
                onTimeout: () => _defaultRoutes,
              )
          : env.listDefaultRoutes();
      _lastFullRefreshAt = DateTime.now();
      _lastAssessment = _buildAssessment();
      if (!res.success && isAdapterActuallyUp) {
        _lastError = '关闭 TUN 失败，虚拟网卡仍处于活动状态：${res.error}';
        return (success: false, message: _lastError);
      }
      if (res.success && isAdapterActuallyUp) {
        _lastError = '内核已接收关闭指令，但虚拟网卡 ${_config.device} 仍处于活动状态';
        return (success: false, message: _lastError);
      }
      _networkWatchTimer?.cancel();
      _networkWatchTimer = null;
      _enabled = false;
      await _clearJournal();
      if (!res.success) {
        _lastError = '关闭 TUN 时核心返回错误：${res.error}';
        return (success: false, message: _lastError);
      }
      _lastError = '';
      _lastMessage = 'TUN 虚拟网卡已关闭并恢复路由';
      return (success: true, message: _lastMessage);
    } finally {
      _busy = false;
      _safeNotify();
    }
  }

  void _startNetworkWatch() {
    _networkWatchTimer?.cancel();
    _watchTickCount = 0;
    final interval = _inBackground
        ? const Duration(seconds: 20)
        : const Duration(seconds: 5);
    _networkWatchTimer = Timer.periodic(
      interval,
      (_) {
        if (_disposed || _watchTickRunning || _refreshInFlight != null) return;
        _watchTickRunning = true;
        _watchTickCount++;
        // Lightweight adapter-only off-thread poll on most ticks; refresh routes
        // every 6th foreground tick (~30s) or 3rd background tick (~60s).
        final fullScan = _watchTickCount % (_inBackground ? 3 : 6) == 0;
        unawaited(
          refreshEnvironment(
            force: fullScan,
            adaptersOnly: !fullScan,
          ).whenComplete(() {
            _watchTickRunning = false;
          }),
        );
      },
    );
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _networkWatchTimer?.cancel();
    super.dispose();
  }
}

// =============================================================================
// Native Win32 FFI Implementation (TokenElevation, GetAdaptersAddresses, UAC)
// =============================================================================

typedef _GetCurrentProcessCNative = Pointer<Void> Function();
typedef _GetCurrentProcessDart = Pointer<Void> Function();

typedef _OpenProcessTokenCNative = Int32 Function(
  Pointer<Void> processHandle,
  Uint32 desiredAccess,
  Pointer<Pointer<Void>> tokenHandle,
);
typedef _OpenProcessTokenDart = int Function(
  Pointer<Void> processHandle,
  int desiredAccess,
  Pointer<Pointer<Void>> tokenHandle,
);

typedef _GetTokenInformationCNative = Int32 Function(
  Pointer<Void> tokenHandle,
  Uint32 tokenInformationClass,
  Pointer<Void> tokenInformation,
  Uint32 tokenInformationLength,
  Pointer<Uint32> returnLength,
);
typedef _GetTokenInformationDart = int Function(
  Pointer<Void> tokenHandle,
  int tokenInformationClass,
  Pointer<Void> tokenInformation,
  int tokenInformationLength,
  Pointer<Uint32> returnLength,
);

typedef _CloseHandleCNative = Int32 Function(Pointer<Void> hObject);
typedef _CloseHandleDart = int Function(Pointer<Void> hObject);

typedef _GetAdaptersAddressesCNative = Uint32 Function(
  Uint32 family,
  Uint32 flags,
  Pointer<Void> reserved,
  Pointer<Void> adapterAddresses,
  Pointer<Uint32> sizePointer,
);
typedef _GetAdaptersAddressesDart = int Function(
  int family,
  int flags,
  Pointer<Void> reserved,
  Pointer<Void> adapterAddresses,
  Pointer<Uint32> sizePointer,
);

typedef _ShellExecuteWCNative = IntPtr Function(
  Pointer<Void> hwnd,
  Pointer<Utf16> lpOperation,
  Pointer<Utf16> lpFile,
  Pointer<Utf16> lpParameters,
  Pointer<Utf16> lpDirectory,
  Int32 nShowCmd,
);
typedef _ShellExecuteWDart = int Function(
  Pointer<Void> hwnd,
  Pointer<Utf16> lpOperation,
  Pointer<Utf16> lpFile,
  Pointer<Utf16> lpParameters,
  Pointer<Utf16> lpDirectory,
  int nShowCmd,
);

typedef _GetForegroundWindowCNative = Pointer<Void> Function();
typedef _GetForegroundWindowDart = Pointer<Void> Function();

typedef _GetLastErrorCNative = Uint32 Function();
typedef _GetLastErrorDart = int Function();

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

typedef _GetExitCodeProcessCNative = Int32 Function(
  Pointer<Void> hProcess,
  Pointer<Uint32> lpExitCode,
);
typedef _GetExitCodeProcessDart = int Function(
  Pointer<Void> hProcess,
  Pointer<Uint32> lpExitCode,
);

typedef _OpenSCManagerWCNative = Pointer<Void> Function(
  Pointer<Utf16> lpMachineName,
  Pointer<Utf16> lpDatabaseName,
  Uint32 dwDesiredAccess,
);
typedef _OpenSCManagerWDart = Pointer<Void> Function(
  Pointer<Utf16> lpMachineName,
  Pointer<Utf16> lpDatabaseName,
  int dwDesiredAccess,
);

typedef _OpenServiceWCNative = Pointer<Void> Function(
  Pointer<Void> hSCManager,
  Pointer<Utf16> lpServiceName,
  Uint32 dwDesiredAccess,
);
typedef _OpenServiceWDart = Pointer<Void> Function(
  Pointer<Void> hSCManager,
  Pointer<Utf16> lpServiceName,
  int dwDesiredAccess,
);

typedef _QueryServiceStatusCNative = Int32 Function(
  Pointer<Void> hService,
  Pointer<Uint32> lpServiceStatus,
);
typedef _QueryServiceStatusDart = int Function(
  Pointer<Void> hService,
  Pointer<Uint32> lpServiceStatus,
);

typedef _CloseServiceHandleCNative = Int32 Function(Pointer<Void> hSCObject);
typedef _CloseServiceHandleDart = int Function(Pointer<Void> hSCObject);

typedef _GetIpForwardTable2CNative = Uint32 Function(
  Uint16 family,
  Pointer<Pointer<Uint8>> table,
);
typedef _GetIpForwardTable2Dart = int Function(
  int family,
  Pointer<Pointer<Uint8>> table,
);

typedef _GetIpInterfaceTableCNative = Uint32 Function(
  Uint16 family,
  Pointer<Pointer<Uint8>> table,
);
typedef _GetIpInterfaceTableDart = int Function(
  int family,
  Pointer<Pointer<Uint8>> table,
);

typedef _FreeMibTableCNative = Void Function(Pointer<Void> memory);
typedef _FreeMibTableDart = void Function(Pointer<Void> memory);

typedef _ConvertInterfaceLuidToAliasCNative = Uint32 Function(
  Pointer<Uint64> interfaceLuid,
  Pointer<Utf16> interfaceAlias,
  IntPtr length,
);
typedef _ConvertInterfaceLuidToAliasDart = int Function(
  Pointer<Uint64> interfaceLuid,
  Pointer<Utf16> interfaceAlias,
  int length,
);

typedef _CreateToolhelp32SnapshotCNative = Pointer<Void> Function(
  Uint32 dwFlags,
  Uint32 th32ProcessID,
);
typedef _CreateToolhelp32SnapshotDart = Pointer<Void> Function(
  int dwFlags,
  int th32ProcessID,
);

typedef _Process32FirstWCNative = Int32 Function(
  Pointer<Void> hSnapshot,
  Pointer<Uint8> lppe,
);
typedef _Process32FirstWDart = int Function(
  Pointer<Void> hSnapshot,
  Pointer<Uint8> lppe,
);

typedef _Process32NextWCNative = Int32 Function(
  Pointer<Void> hSnapshot,
  Pointer<Uint8> lppe,
);
typedef _Process32NextWDart = int Function(
  Pointer<Void> hSnapshot,
  Pointer<Uint8> lppe,
);

class NativeWindowsTunEnvironment
    implements WindowsTunEnvironment, AsyncWindowsTunEnvironment {
  static const int _tokenQuery = 0x0008;
  static const int _tokenElevationClass = 20;
  static const int _afUnspec = 0;
  static const int _afInet = 2;
  static const int _afInet6 = 23;
  static const int _gaaFlagSkipAnycast = 0x0002;
  static const int _gaaFlagSkipMulticast = 0x0004;
  static const int _gaaFlagSkipDnsServer = 0x0008;
  static const int _errorBufferOverflow = 111;
  static const int _noError = 0;
  static const int _swShowNormal = 1;
  static const int _processQueryLimitedInfo = 0x1000;
  static const int _stillActive = 259;
  static const int _seErrAccessDenied = 5;
  static const int _errorCancelled = 1223;
  static const int _scManagerConnect = 0x0001;
  static const int _serviceQueryStatus = 0x0004;
  static const int _serviceRunning = 4;
  static const int _th32csSnapProcess = 0x00000002;
  static const int _invalidHandleValue = -1;
  static const int _processEntry32WSize = 568;
  static const int _mibForwardRow2Size = 104;
  static const int _mibInterfaceRowSize = 168;
  static const int _mibInterfaceMetricOffset = 148;
  static const int _ifMaxStringSizePlus1 = 257;

  bool _initialized = false;
  _GetCurrentProcessDart? _getCurrentProcess;
  _OpenProcessTokenDart? _openProcessToken;
  _GetTokenInformationDart? _getTokenInformation;
  _CloseHandleDart? _closeHandle;
  _GetAdaptersAddressesDart? _getAdaptersAddresses;
  _ShellExecuteWDart? _shellExecuteW;
  _GetForegroundWindowDart? _getForegroundWindow;
  _GetLastErrorDart? _getLastError;
  _OpenProcessDart? _openProcess;
  _GetExitCodeProcessDart? _getExitCodeProcess;
  _OpenSCManagerWDart? _openSCManagerW;
  _OpenServiceWDart? _openServiceW;
  _QueryServiceStatusDart? _queryServiceStatus;
  _CloseServiceHandleDart? _closeServiceHandle;
  _GetIpForwardTable2Dart? _getIpForwardTable2;
  _GetIpInterfaceTableDart? _getIpInterfaceTable;
  _FreeMibTableDart? _freeMibTable;
  _ConvertInterfaceLuidToAliasDart? _convertInterfaceLuidToAlias;
  _CreateToolhelp32SnapshotDart? _createToolhelp32Snapshot;
  _Process32FirstWDart? _process32FirstW;
  _Process32NextWDart? _process32NextW;

  void _ensureInit() {
    if (_initialized || !Platform.isWindows) return;
    _initialized = true;
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final advapi32 = DynamicLibrary.open('advapi32.dll');
    final iphlpapi = DynamicLibrary.open('iphlpapi.dll');
    final shell32 = DynamicLibrary.open('shell32.dll');
    final user32 = DynamicLibrary.open('user32.dll');
    _getCurrentProcess = kernel32
        .lookupFunction<_GetCurrentProcessCNative, _GetCurrentProcessDart>(
          'GetCurrentProcess',
        );
    _openProcessToken = advapi32
        .lookupFunction<_OpenProcessTokenCNative, _OpenProcessTokenDart>(
          'OpenProcessToken',
        );
    _getTokenInformation = advapi32
        .lookupFunction<_GetTokenInformationCNative, _GetTokenInformationDart>(
          'GetTokenInformation',
        );
    _closeHandle = kernel32
        .lookupFunction<_CloseHandleCNative, _CloseHandleDart>('CloseHandle');
    _getAdaptersAddresses = iphlpapi.lookupFunction<
        _GetAdaptersAddressesCNative,
        _GetAdaptersAddressesDart>('GetAdaptersAddresses');
    _shellExecuteW = shell32
        .lookupFunction<_ShellExecuteWCNative, _ShellExecuteWDart>(
          'ShellExecuteW',
        );
    _getForegroundWindow = user32
        .lookupFunction<_GetForegroundWindowCNative, _GetForegroundWindowDart>(
          'GetForegroundWindow',
        );
    _getLastError = kernel32
        .lookupFunction<_GetLastErrorCNative, _GetLastErrorDart>('GetLastError');
    _openProcess = kernel32
        .lookupFunction<_OpenProcessCNative, _OpenProcessDart>('OpenProcess');
    _getExitCodeProcess = kernel32
        .lookupFunction<_GetExitCodeProcessCNative, _GetExitCodeProcessDart>(
          'GetExitCodeProcess',
        );
    _openSCManagerW = advapi32
        .lookupFunction<_OpenSCManagerWCNative, _OpenSCManagerWDart>(
          'OpenSCManagerW',
        );
    _openServiceW = advapi32
        .lookupFunction<_OpenServiceWCNative, _OpenServiceWDart>(
          'OpenServiceW',
        );
    _queryServiceStatus = advapi32
        .lookupFunction<_QueryServiceStatusCNative, _QueryServiceStatusDart>(
          'QueryServiceStatus',
        );
    _closeServiceHandle = advapi32
        .lookupFunction<_CloseServiceHandleCNative, _CloseServiceHandleDart>(
          'CloseServiceHandle',
        );
    _getIpForwardTable2 = iphlpapi
        .lookupFunction<_GetIpForwardTable2CNative, _GetIpForwardTable2Dart>(
          'GetIpForwardTable2',
        );
    _getIpInterfaceTable = iphlpapi
        .lookupFunction<_GetIpInterfaceTableCNative, _GetIpInterfaceTableDart>(
          'GetIpInterfaceTable',
        );
    _freeMibTable = iphlpapi
        .lookupFunction<_FreeMibTableCNative, _FreeMibTableDart>('FreeMibTable');
    _convertInterfaceLuidToAlias = iphlpapi.lookupFunction<
        _ConvertInterfaceLuidToAliasCNative,
        _ConvertInterfaceLuidToAliasDart>('ConvertInterfaceLuidToAlias');
    _createToolhelp32Snapshot = kernel32.lookupFunction<
        _CreateToolhelp32SnapshotCNative,
        _CreateToolhelp32SnapshotDart>('CreateToolhelp32Snapshot');
    _process32FirstW = kernel32
        .lookupFunction<_Process32FirstWCNative, _Process32FirstWDart>(
          'Process32FirstW',
        );
    _process32NextW = kernel32
        .lookupFunction<_Process32NextWCNative, _Process32NextWDart>(
          'Process32NextW',
        );
  }

  @override
  Future<WindowsTunEnvSnapshot> captureSnapshotAsync({
    bool includeHelperService = true,
  }) {
    if (!Platform.isWindows) {
      return Future.value(
        const WindowsTunEnvSnapshot(
          privilege: WindowsTunPrivilegeStatus(
            isElevatedAdmin: false,
            helperServicePresent: false,
            helperServiceRunning: false,
            note: '非 Windows 平台',
          ),
          adapters: [],
          defaultRoutes: [],
          foreignProxyProcesses: [],
        ),
      );
    }
    return Isolate.run(() {
      final env = NativeWindowsTunEnvironment();
      return WindowsTunEnvSnapshot(
        privilege: env._checkPrivilegeNative(
          includeHelperService: includeHelperService,
        ),
        adapters: env.listAdapters(),
        defaultRoutes: env.listDefaultRoutes(),
        foreignProxyProcesses: env.detectOtherProxyProcesses(),
      );
    });
  }

  @override
  Future<List<WindowsNetworkAdapter>> listAdaptersAsync() {
    if (!Platform.isWindows) return Future.value(const []);
    return Isolate.run(() => NativeWindowsTunEnvironment().listAdapters());
  }

  @override
  Future<List<WindowsRouteEntry>> listDefaultRoutesAsync() {
    if (!Platform.isWindows) return Future.value(const []);
    return Isolate.run(() => NativeWindowsTunEnvironment().listDefaultRoutes());
  }

  @override
  bool get isSupported => Platform.isWindows;

  bool _isElevated() {
    if (!Platform.isWindows) return false;
    _ensureInit();
    final tokenPtr = calloc<Pointer<Void>>();
    final elevPtr = calloc<Uint32>();
    final retLenPtr = calloc<Uint32>();
    try {
      final opened = _openProcessToken!(
        _getCurrentProcess!(),
        _tokenQuery,
        tokenPtr,
      );
      if (opened == 0 || tokenPtr.value == nullptr) return false;
      try {
        final ok = _getTokenInformation!(
          tokenPtr.value,
          _tokenElevationClass,
          elevPtr.cast<Void>(),
          4,
          retLenPtr,
        );
        return ok != 0 && elevPtr.value != 0;
      } finally {
        _closeHandle!(tokenPtr.value);
      }
    } finally {
      calloc.free(tokenPtr);
      calloc.free(elevPtr);
      calloc.free(retLenPtr);
    }
  }

  @override
  WindowsTunPrivilegeStatus checkPrivilege() =>
      _checkPrivilegeNative(includeHelperService: true);

  WindowsTunPrivilegeStatus _checkPrivilegeNative({
    required bool includeHelperService,
  }) {
    if (!Platform.isWindows) {
      return const WindowsTunPrivilegeStatus(
        isElevatedAdmin: false,
        helperServicePresent: false,
        helperServiceRunning: false,
        note: '非 Windows 平台',
      );
    }
    final elevated = _isElevated();
    var helperPresent = false;
    var helperRunning = false;
    if (includeHelperService) {
      // Pure native Win32 SCM query (< 1ms, zero sc.exe subprocess!).
      _ensureInit();
      final scm = _openSCManagerW!(nullptr, nullptr, _scManagerConnect);
      if (scm != nullptr) {
        final svcName = 'FlClashHelperService'.toNativeUtf16();
        final statusBuf = calloc<Uint32>(7); // sizeof(SERVICE_STATUS) = 28 bytes
        try {
          final svc = _openServiceW!(scm, svcName, _serviceQueryStatus);
          if (svc != nullptr) {
            helperPresent = true;
            try {
              if (_queryServiceStatus!(svc, statusBuf) != 0) {
                helperRunning = statusBuf[1] == _serviceRunning;
              }
            } finally {
              _closeServiceHandle!(svc);
            }
          }
        } finally {
          calloc.free(svcName);
          calloc.free(statusBuf);
          _closeServiceHandle!(scm);
        }
      }
    }
    return WindowsTunPrivilegeStatus(
      isElevatedAdmin: elevated,
      helperServicePresent: helperPresent,
      helperServiceRunning: helperRunning,
    );
  }

  @override
  List<WindowsNetworkAdapter> listAdapters() {
    if (!Platform.isWindows) return const [];
    _ensureInit();
    final sizePtr = calloc<Uint32>();
    Pointer<Uint8> buf = nullptr;
    try {
      sizePtr.value = 16384;
      const flags = _gaaFlagSkipAnycast |
          _gaaFlagSkipMulticast |
          _gaaFlagSkipDnsServer;
      var res = _errorBufferOverflow;
      for (var i = 0; i < 3 && res == _errorBufferOverflow; i++) {
        if (buf != nullptr) calloc.free(buf);
        buf = calloc<Uint8>(sizePtr.value);
        res = _getAdaptersAddresses!(
          _afUnspec,
          flags,
          nullptr,
          buf.cast<Void>(),
          sizePtr,
        );
      }
      if (res != _noError || buf == nullptr) return const [];

      final out = <WindowsNetworkAdapter>[];
      var node = buf;
      var guard = 0;
      while (node != nullptr && guard++ < 256) {
        final view = ByteData.sublistView(node.asTypedList(112));
        final ifIndex = view.getUint32(4, Endian.host);
        final nextAddr = view.getUint64(8, Endian.host);
        final unicastAddr = view.getUint64(24, Endian.host);
        final descAddr = view.getUint64(64, Endian.host);
        final friendlyAddr = view.getUint64(72, Endian.host);
        final mtu = view.getUint32(96, Endian.host);
        final ifType = view.getUint32(100, Endian.host);
        final operStatus = view.getUint32(104, Endian.host);
        final ipv6Index = view.getUint32(108, Endian.host);

        final name = friendlyAddr != 0
            ? Pointer<Utf16>.fromAddress(friendlyAddr).toDartString()
            : '';
        final desc = descAddr != 0
            ? Pointer<Utf16>.fromAddress(descAddr).toDartString()
            : '';

        final ipv4s = <String>[];
        final ipv6s = <String>[];
        final ipv4Prefixes = <String, int>{};
        final ipv4DadStates = <String, int>{};
        var uniPtr = unicastAddr != 0
            ? Pointer<Uint8>.fromAddress(unicastAddr)
            : nullptr;
        var uGuard = 0;
        while (uniPtr != nullptr && uGuard++ < 32) {
          final uv = ByteData.sublistView(uniPtr.asTypedList(28));
          final uLen = uv.getUint32(0, Endian.host);
          final uNext = uv.getUint64(8, Endian.host);
          final sockPtrAddr = uv.getUint64(16, Endian.host);
          final sockLen = uv.getInt32(24, Endian.host);
          if (sockPtrAddr != 0 && sockLen >= 16) {
            final sock = Pointer<Uint8>.fromAddress(sockPtrAddr)
                .asTypedList(sockLen);
            final family = sock[0] | (sock[1] << 8);
            if (family == 2 && sockLen >= 8) {
              final ip = '${sock[4]}.${sock[5]}.${sock[6]}.${sock[7]}';
              ipv4s.add(ip);
              if (uLen >= 44) {
                final ext = ByteData.sublistView(uniPtr.asTypedList(44));
                ipv4DadStates[ip] = ext.getUint32(40, Endian.host);
              }
              if (uLen >= 57) {
                final ext = ByteData.sublistView(uniPtr.asTypedList(57));
                final prefixLen = ext.getUint8(56);
                if (prefixLen >= 1 && prefixLen <= 32) {
                  ipv4Prefixes[ip] = prefixLen;
                }
              }
            } else if (family == 23 && sockLen >= 24) {
              final raw = sock.sublist(8, 24);
              final addr = InternetAddress.fromRawAddress(
                Uint8List.fromList(raw),
                type: InternetAddressType.IPv6,
              );
              ipv6s.add(addr.address);
            }
          }
          uniPtr = uNext != 0 ? Pointer<Uint8>.fromAddress(uNext) : nullptr;
        }

        out.add(
          WindowsNetworkAdapter(
            index: ifIndex,
            name: name,
            description: desc,
            isUp: operStatus == 1,
            ipv4Addresses: ipv4s,
            ipv6Addresses: ipv6s,
            mtu: mtu,
            ifType: ifType,
            ipv6Index: ipv6Index,
            ipv4PrefixLengths: ipv4Prefixes,
            ipv4DadStates: ipv4DadStates,
          ),
        );
        node = nextAddr != 0 ? Pointer<Uint8>.fromAddress(nextAddr) : nullptr;
      }
      return out;
    } finally {
      if (buf != nullptr) calloc.free(buf);
      calloc.free(sizePtr);
    }
  }

  Map<int, int> _queryInterfaceMetrics() {
    final metrics = <int, int>{};
    final tablePtr = calloc<Pointer<Uint8>>();
    try {
      for (final family in const [_afInet, _afInet6]) {
        tablePtr.value = nullptr;
        final rc = _getIpInterfaceTable!(family, tablePtr);
        if (rc != _noError || tablePtr.value == nullptr) continue;
        final tbl = tablePtr.value;
        try {
          final count = ByteData.sublistView(tbl.asTypedList(8))
              .getUint32(0, Endian.host);
          if (count == 0 || count > 4096) continue;
          final raw = tbl.asTypedList(8 + count * _mibInterfaceRowSize);
          final view = ByteData.sublistView(raw);
          for (var i = 0; i < count; i++) {
            final off = 8 + i * _mibInterfaceRowSize;
            final ifIdx = view.getUint32(off + 16, Endian.host);
            final metric = view.getUint32(
              off + _mibInterfaceMetricOffset,
              Endian.host,
            );
            metrics[(family << 32) | ifIdx] = metric;
          }
        } finally {
          _freeMibTable!(tbl.cast<Void>());
        }
      }
    } finally {
      calloc.free(tablePtr);
    }
    return metrics;
  }

  String _lookupInterfaceAlias(
    int luidValue,
    Pointer<Uint64> luidPtr,
    Pointer<Utf16> aliasBuf,
  ) {
    luidPtr.value = luidValue;
    final rc = _convertInterfaceLuidToAlias!(
      luidPtr,
      aliasBuf,
      _ifMaxStringSizePlus1,
    );
    if (rc != _noError) return '';
    return aliasBuf.toDartString();
  }

  @override
  List<WindowsRouteEntry> listDefaultRoutes() {
    if (!Platform.isWindows) return const [];
    _ensureInit();
    // Pure native Win32 GetIpForwardTable2 (< 2ms, replaces >1000ms PowerShell Get-NetRoute!).
    final metrics = _queryInterfaceMetrics();
    final tablePtr = calloc<Pointer<Uint8>>();
    final luidPtr = calloc<Uint64>();
    final aliasBuf = calloc<Uint16>(_ifMaxStringSizePlus1).cast<Utf16>();
    final out = <WindowsRouteEntry>[];
    try {
      for (final family in const [_afInet, _afInet6]) {
        tablePtr.value = nullptr;
        final rc = _getIpForwardTable2!(family, tablePtr);
        if (rc != _noError || tablePtr.value == nullptr) continue;
        final tbl = tablePtr.value;
        try {
          final count = ByteData.sublistView(tbl.asTypedList(8))
              .getUint32(0, Endian.host);
          if (count == 0 || count > 16384) continue;
          final raw = tbl.asTypedList(8 + count * _mibForwardRow2Size);
          final view = ByteData.sublistView(raw);
          for (var i = 0; i < count; i++) {
            final off = 8 + i * _mibForwardRow2Size;
            final prefixLen = raw[off + 40];
            if (prefixLen != 0) continue; // Only default routes (0.0.0.0/0, ::/0).
            final destFamily = view.getUint16(off + 12, Endian.host);
            if (destFamily != _afInet && destFamily != _afInet6) continue;
            final luid = view.getUint64(off, Endian.host);
            final ifIdx = view.getUint32(off + 8, Endian.host);
            final routeMetric = view.getUint32(off + 84, Endian.host);
            final nextHopFamily = view.getUint16(off + 44, Endian.host);
            String nextHop = '';
            if (nextHopFamily == _afInet) {
              nextHop =
                  '${raw[off + 48]}.${raw[off + 49]}.${raw[off + 50]}.${raw[off + 51]}';
            } else if (nextHopFamily == _afInet6) {
              nextHop = InternetAddress.fromRawAddress(
                Uint8List.fromList(raw.sublist(off + 52, off + 68)),
                type: InternetAddressType.IPv6,
              ).address;
            }
            final alias = _lookupInterfaceAlias(luid, luidPtr, aliasBuf);
            final ifMetric = metrics[(destFamily << 32) | ifIdx] ?? 0;
            out.add(
              WindowsRouteEntry(
                interfaceIndex: ifIdx,
                interfaceAlias: alias,
                destinationPrefix: destFamily == _afInet ? '0.0.0.0/0' : '::/0',
                nextHop: nextHop,
                routeMetric: routeMetric,
                interfaceMetric: ifMetric,
              ),
            );
          }
        } finally {
          _freeMibTable!(tbl.cast<Void>());
        }
      }
      return out;
    } catch (_) {
      return const [];
    } finally {
      calloc.free(tablePtr);
      calloc.free(luidPtr);
      calloc.free(aliasBuf);
    }
  }

  @override
  List<String> detectOtherProxyProcesses() {
    if (!Platform.isWindows) return const [];
    _ensureInit();
    // Pure native Win32 Toolhelp32 snapshot (< 2ms, replaces ~650ms tasklist.exe!).
    final snap = _createToolhelp32Snapshot!(_th32csSnapProcess, 0);
    if (snap == nullptr || snap.address == _invalidHandleValue) {
      return const [];
    }
    final entry = calloc<Uint8>(_processEntry32WSize);
    final found = <String>{};
    const known = {
      'clash party.exe': 'Clash Party',
      'clash-verge.exe': 'Clash Verge',
      'clash verge.exe': 'Clash Verge',
      'flclash.exe': 'FlClash',
      'v2rayn.exe': 'v2rayN',
      'xray.exe': 'Xray',
      'sing-box.exe': 'sing-box',
      'nekoray.exe': 'NekoRay',
      'nekobox.exe': 'NekoBox',
      'mihomo.exe': 'Mihomo',
    };
    try {
      ByteData.sublistView(entry.asTypedList(4))
          .setUint32(0, _processEntry32WSize, Endian.host);
      var ok = _process32FirstW!(snap, entry);
      var guard = 0;
      while (ok != 0 && guard++ < 8192) {
        final exeName =
            (entry + 44).cast<Utf16>().toDartString().toLowerCase();
        final match = known[exeName];
        if (match != null) {
          found.add(match);
        }
        ok = _process32NextW!(snap, entry);
      }
      return found.toList()..sort();
    } catch (_) {
      return const [];
    } finally {
      calloc.free(entry);
      _closeHandle!(snap);
    }
  }

  /// Implements exact Win32 `CommandLineToArgvW` quoting rules (doubling
  /// backslashes before quotes and trailing backslashes before closing quote).
  static String _quoteWin32Arg(String arg) {
    if (arg.isEmpty) return '""';
    final needsQuotes =
        arg.contains(' ') || arg.contains('\t') || arg.contains('"');
    if (!needsQuotes) return arg;
    final sb = StringBuffer('"');
    var backslashes = 0;
    for (var i = 0; i < arg.length; i++) {
      final ch = arg[i];
      if (ch == r'\') {
        backslashes++;
      } else if (ch == '"') {
        sb.write(r'\' * (backslashes * 2 + 1));
        sb.write('"');
        backslashes = 0;
      } else {
        if (backslashes > 0) {
          sb.write(r'\' * backslashes);
          backslashes = 0;
        }
        sb.write(ch);
      }
    }
    if (backslashes > 0) {
      sb.write(r'\' * (backslashes * 2));
    }
    sb.write('"');
    return sb.toString();
  }

  @override
  ElevationLaunchResult requestElevationRelaunchWithStatus({
    List<String> extraArgs = const [],
  }) {
    if (!Platform.isWindows) {
      return const ElevationLaunchResult(
        status: ElevationLaunchStatus.unsupported,
        message: '仅 Windows 支持 UAC 提权重启',
      );
    }
    _ensureInit();
    // Filter out any stale elevation flags before appending fresh ones.
    final baseArgs = Platform.executableArguments.where(
      (a) =>
          a != '--admin-restart-for-tun' &&
          !a.startsWith('--admin-restart-wait-pid=') &&
          !a.startsWith('--tun-intent-token='),
    );
    final mergedArgs = [...baseArgs, ...extraArgs].map(_quoteWin32Arg).join(' ');
    final exePath = Platform.resolvedExecutable;
    final exeDir = File(exePath).parent.path;
    final hwnd = _getForegroundWindow!();
    final op = 'runas'.toNativeUtf16();
    final exe = exePath.toNativeUtf16();
    final args = mergedArgs.toNativeUtf16();
    final dir = exeDir.toNativeUtf16();
    try {
      final res = _shellExecuteW!(
        hwnd,
        op,
        exe,
        args,
        dir,
        _swShowNormal,
      );
      if (res > 32) {
        return const ElevationLaunchResult(
          status: ElevationLaunchStatus.accepted,
          message: 'UAC 授权成功，正在重启 Meridian',
        );
      }
      final errCode = _getLastError!();
      if (res == _seErrAccessDenied || errCode == _errorCancelled) {
        return ElevationLaunchResult(
          status: ElevationLaunchStatus.userCancelled,
          errorCode: errCode != 0 ? errCode : res,
          message: '用户取消了管理员权限授权（UAC）',
        );
      }
      return ElevationLaunchResult(
        status: ElevationLaunchStatus.failed,
        errorCode: errCode != 0 ? errCode : res,
        message: 'UAC 提权重启失败（code=$res, err=$errCode）',
      );
    } finally {
      calloc.free(op);
      calloc.free(exe);
      calloc.free(args);
      calloc.free(dir);
    }
  }

  @override
  bool requestElevationRelaunch() =>
      requestElevationRelaunchWithStatus().accepted;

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
}
