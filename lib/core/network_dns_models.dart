import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

import 'yaml_config_engine.dart';

/// Whether a configuration change can be hot-reloaded via `config.update`
/// or requires reloading/restarting the Mihomo core via `config.setup`.
///
/// Classification matches locked `FlClash v0.9.5` `core/config.go` (`updateConfig`).
enum ConfigApplyMode {
  hotReload('热更新'),
  restartRequired('需重启/重载内核');

  const ConfigApplyMode(this.label);
  final String label;
}

/// Describes a single changed top-level or nested configuration item.
@immutable
class ConfigChangeItem {
  const ConfigChangeItem({
    required this.keyPath,
    required this.label,
    required this.applyMode,
    this.summary = '',
  });

  final String keyPath;
  final String label;
  final ConfigApplyMode applyMode;
  final String summary;
}

/// Result of parsing or validating a full network/DNS configuration.
@immutable
class FieldValidationIssue {
  const FieldValidationIssue({
    required this.section,
    required this.field,
    required this.message,
    this.isWarning = false,
  });

  final String section;
  final String field;
  final String message;
  final bool isWarning;
}

/// Protocol classification for a Mihomo DNS nameserver entry.
enum DnsServerProtocol {
  udp('UDP'),
  tcp('TCP'),
  doh('DoH'),
  doh3('DoH3'),
  dot('DoT'),
  doq('DoQ'),
  dhcp('DHCP'),
  system('System'),
  rcode('RCode'),
  unknown('未知');

  const DnsServerProtocol(this.label);
  final String label;
}

DnsServerProtocol classifyDnsServerProtocol(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return DnsServerProtocol.unknown;
  // Strip optional Mihomo policy/interface fragment (`#PROXY`, `#eth0`, `#h3=true`)
  final base = s.split('#').first.trim().toLowerCase();
  if (base == 'system') return DnsServerProtocol.system;
  if (base.startsWith('dhcp://')) return DnsServerProtocol.dhcp;
  if (base.startsWith('rcode://')) return DnsServerProtocol.rcode;
  if (base.startsWith('https://')) return DnsServerProtocol.doh;
  if (base.startsWith('h3://')) return DnsServerProtocol.doh3;
  if (base.startsWith('tls://')) return DnsServerProtocol.dot;
  if (base.startsWith('quic://')) return DnsServerProtocol.doq;
  if (base.startsWith('tcp://')) return DnsServerProtocol.tcp;
  if (base.startsWith('udp://')) return DnsServerProtocol.udp;
  // Bare IPv4 / IPv6 / host(:port) defaults to UDP in Mihomo.
  if (_looksLikeHostOrIpPort(base)) return DnsServerProtocol.udp;
  return DnsServerProtocol.unknown;
}

bool _looksLikeHostOrIpPort(String s) {
  if (s.isEmpty || s.contains(' ') || s.contains('://')) return false;
  if (s.startsWith('[')) {
    final end = s.indexOf(']');
    if (end <= 1) return false;
    final rest = s.substring(end + 1);
    if (rest.isEmpty) return true;
    if (!rest.startsWith(':')) return false;
    final port = int.tryParse(rest.substring(1));
    return port != null && port >= 1 && port <= 65535;
  }
  final colonCount = ':'.allMatches(s).length;
  if (colonCount > 1) {
    // Bare IPv6 address without port
    return InternetAddress.tryParse(s)?.type == InternetAddressType.IPv6;
  }
  if (colonCount == 1) {
    final parts = s.split(':');
    final port = int.tryParse(parts[1]);
    return parts[0].isNotEmpty && port != null && port >= 1 && port <= 65535;
  }
  return RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(s);
}

bool isValidDnsServerEntry(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return false;
  final proto = classifyDnsServerProtocol(s);
  if (proto == DnsServerProtocol.unknown) return false;
  final base = s.split('#').first.trim();
  if (proto == DnsServerProtocol.system ||
      proto == DnsServerProtocol.dhcp ||
      proto == DnsServerProtocol.rcode) {
    return true;
  }
  if (proto == DnsServerProtocol.udp && !base.toLowerCase().startsWith('udp://')) {
    return _looksLikeHostOrIpPort(base);
  }
  final uri = Uri.tryParse(base);
  return uri != null && uri.host.isNotEmpty;
}

bool isValidCidr(String raw) {
  final s = raw.trim();
  final parts = s.split('/');
  if (parts.length != 2) return false;
  final prefix = int.tryParse(parts[1]);
  if (prefix == null || prefix < 0) return false;
  final addr = parts[0].trim();
  if (addr.contains(':')) {
    return prefix <= 128 &&
        InternetAddress.tryParse(addr)?.type == InternetAddressType.IPv6;
  }
  final octets = addr.split('.');
  if (octets.length != 4 || prefix > 32) return false;
  for (final o in octets) {
    final n = int.tryParse(o);
    if (n == null || n < 0 || n > 255) return false;
  }
  return true;
}

bool isValidListenHostPort(
  String raw, {
  bool allowEmpty = true,
  bool allowZeroPort = false,
}) {
  final s = raw.trim();
  if (s.isEmpty) return allowEmpty;
  final minPort = allowZeroPort ? 0 : 1;
  if (s.startsWith('[')) {
    final end = s.indexOf(']');
    if (end <= 1) return false;
    final host = s.substring(1, end);
    if (InternetAddress.tryParse(host)?.type != InternetAddressType.IPv6) {
      return false;
    }
    final rest = s.substring(end + 1);
    if (!rest.startsWith(':')) return false;
    final port = int.tryParse(rest.substring(1));
    return port != null && port >= minPort && port <= 65535;
  }
  final idx = s.lastIndexOf(':');
  if (idx < 0) return false;
  final host = s.substring(0, idx).trim();
  final port = int.tryParse(s.substring(idx + 1).trim());
  if (port == null || port < minPort || port > 65535) return false;
  if (host.isEmpty || host == '*') return true;
  if (RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(host)) return true;
  return false;
}

bool isLoopbackHost(String host) {
  final h = host.trim().toLowerCase().replaceAll('[', '').replaceAll(']', '');
  return h == '127.0.0.1' ||
      h == 'localhost' ||
      h == '::1' ||
      h.startsWith('127.');
}

String extractListenHost(String listenAddr) {
  final s = listenAddr.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('[')) {
    final end = s.indexOf(']');
    return end > 1 ? s.substring(1, end) : s;
  }
  final idx = s.lastIndexOf(':');
  if (idx < 0) return s;
  return s.substring(0, idx).trim();
}

int? extractListenPort(String listenAddr) {
  final s = listenAddr.trim();
  if (s.isEmpty) return null;
  final idx = s.lastIndexOf(':');
  if (idx < 0 || idx + 1 >= s.length) return null;
  return int.tryParse(s.substring(idx + 1).trim());
}

bool isControllerExposedBeyondLoopback(String address) {
  final s = address.trim();
  if (s.isEmpty) return false;
  final host = extractListenHost(s);
  if (host.isEmpty || host == '*' || host == '0.0.0.0' || host == '::') {
    return true;
  }
  return !isLoopbackHost(host);
}

bool isValidBindAddress(String raw) {
  final s = raw.trim();
  if (s.isEmpty || s == '*') return true;
  if (s.contains(':')) {
    return InternetAddress.tryParse(s)?.type == InternetAddressType.IPv6;
  }
  final octets = s.split('.');
  if (octets.length == 4) {
    return octets.every((o) {
      final n = int.tryParse(o);
      return n != null && n >= 0 && n <= 255;
    });
  }
  return false;
}

String generateSecureControllerSecret({int length = 32}) {
  const alphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  final rng = math.Random.secure();
  return List.generate(
    length,
    (_) => alphabet[rng.nextInt(alphabet.length)],
  ).join();
}

/// Redacts sensitive values (`secret`, `authentication` passwords) in YAML
/// for safe display, logging, and diagnostic exports.
String maskSecretsInYaml(String rawYaml) {
  final lines = const LineSplitter().convert(rawYaml);
  final out = <String>[];
  var inAuthList = false;

  for (final line in lines) {
    final trimmed = line.trim();
    final isTopLevel =
        line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('\t') && !trimmed.startsWith('#');

    if (isTopLevel) {
      inAuthList = trimmed.startsWith('authentication:');
    }

    if (isTopLevel && RegExp(r'^secret\s*:').hasMatch(trimmed)) {
      final idx = line.indexOf(':');
      final val = line.substring(idx + 1).trim();
      if (val.isNotEmpty && val != '""' && val != "''") {
        out.add('${line.substring(0, idx + 1)} "******"');
        continue;
      }
    }

    if (inAuthList && trimmed.startsWith('-')) {
      final entry = trimmed.substring(1).trim();
      final unquoted = entry.replaceAll('"', '').replaceAll("'", '');
      final colon = unquoted.indexOf(':');
      if (colon > 0) {
        final user = unquoted.substring(0, colon);
        final indent = line.substring(0, line.indexOf('-'));
        out.add('$indent- "$user:******"');
        continue;
      }
    }

    out.add(line);
  }
  return out.join('\n');
}

/// Masks credentials inside a list of `user:pass` authentication strings.
String maskAuthEntry(String entry) {
  final idx = entry.indexOf(':');
  if (idx < 0) return entry;
  return '${entry.substring(0, idx)}:******';
}

/// Fallback filter configuration aligned with Mihomo `RawFallbackFilter`.
@immutable
class DnsFallbackFilterModel {
  const DnsFallbackFilterModel({
    this.geoip = true,
    this.geoipCode = 'CN',
    this.geosite = const [],
    this.ipcidr = const [],
    this.domain = const [],
  });

  final bool geoip;
  final String geoipCode;
  final List<String> geosite;
  final List<String> ipcidr;
  final List<String> domain;

  DnsFallbackFilterModel copyWith({
    bool? geoip,
    String? geoipCode,
    List<String>? geosite,
    List<String>? ipcidr,
    List<String>? domain,
  }) => DnsFallbackFilterModel(
    geoip: geoip ?? this.geoip,
    geoipCode: geoipCode ?? this.geoipCode,
    geosite: geosite ?? this.geosite,
    ipcidr: ipcidr ?? this.ipcidr,
    domain: domain ?? this.domain,
  );

  Map<String, dynamic> toYamlMap() => {
    'geoip': geoip,
    if (geoipCode.trim().isNotEmpty) 'geoip-code': geoipCode.trim().toUpperCase(),
    if (geosite.isNotEmpty) 'geosite': geosite,
    if (ipcidr.isNotEmpty) 'ipcidr': ipcidr,
    if (domain.isNotEmpty) 'domain': domain,
  };
}

/// Complete Mihomo `dns` + `profile.store-fake-ip` + `clash-for-android.append-system-dns`.
@immutable
class DnsConfigModel {
  const DnsConfigModel({
    this.enable = false,
    this.listen = '',
    this.listenRoutingMark = 0,
    this.ipv6 = false,
    this.ipv6Timeout = 100,
    this.preferH3 = false,
    this.respectRules = false,
    this.useHosts = true,
    this.useSystemHosts = true,
    this.cacheAlgorithm = 'lru',
    this.cacheMaxSize = 4096,
    this.enhancedMode = 'fake-ip',
    this.fakeIpRange = '198.18.0.1/16',
    this.fakeIpRange6 = '',
    this.fakeIpFilterMode = 'blacklist',
    this.fakeIpFilter = const [
      '*.lan',
      'localhost.ptlogin2.qq.com',
      '+.msftconnecttest.com',
      '+.msftncsi.com',
    ],
    this.fakeIpTtl = 1,
    this.storeFakeIp = true,
    this.defaultNameserver = const ['223.5.5.5', '119.29.29.29'],
    this.nameserver = const [
      'https://dns.alidns.com/dns-query',
      'https://doh.pub/dns-query',
    ],
    this.fallback = const [],
    this.fallbackLazyQuery = false,
    this.directNameserver = const [],
    this.directNameserverFollowPolicy = false,
    this.proxyServerNameserver = const [],
    this.nameserverPolicy = const {},
    this.proxyServerNameserverPolicy = const {},
    this.fallbackFilter = const DnsFallbackFilterModel(),
    this.appendSystemDns = false,
  });

  static const List<String> enhancedModes = ['fake-ip', 'redir-host', 'normal'];
  static const List<String> fakeIpFilterModes = ['blacklist', 'whitelist', 'rule'];
  static const List<String> cacheAlgorithms = ['lru', 'arc'];

  final bool enable;
  final String listen;
  final int listenRoutingMark;
  final bool ipv6;
  final int ipv6Timeout;
  final bool preferH3;
  final bool respectRules;
  final bool useHosts;
  final bool useSystemHosts;
  final String cacheAlgorithm;
  final int cacheMaxSize;
  final String enhancedMode;
  final String fakeIpRange;
  final String fakeIpRange6;
  final String fakeIpFilterMode;
  final List<String> fakeIpFilter;
  final int fakeIpTtl;
  final bool storeFakeIp;
  final List<String> defaultNameserver;
  final List<String> nameserver;
  final List<String> fallback;
  final bool fallbackLazyQuery;
  final List<String> directNameserver;
  final bool directNameserverFollowPolicy;
  final List<String> proxyServerNameserver;
  final Map<String, List<String>> nameserverPolicy;
  final Map<String, List<String>> proxyServerNameserverPolicy;
  final DnsFallbackFilterModel fallbackFilter;
  final bool appendSystemDns;

  DnsConfigModel copyWith({
    bool? enable,
    String? listen,
    int? listenRoutingMark,
    bool? ipv6,
    int? ipv6Timeout,
    bool? preferH3,
    bool? respectRules,
    bool? useHosts,
    bool? useSystemHosts,
    String? cacheAlgorithm,
    int? cacheMaxSize,
    String? enhancedMode,
    String? fakeIpRange,
    String? fakeIpRange6,
    String? fakeIpFilterMode,
    List<String>? fakeIpFilter,
    int? fakeIpTtl,
    bool? storeFakeIp,
    List<String>? defaultNameserver,
    List<String>? nameserver,
    List<String>? fallback,
    bool? fallbackLazyQuery,
    List<String>? directNameserver,
    bool? directNameserverFollowPolicy,
    List<String>? proxyServerNameserver,
    Map<String, List<String>>? nameserverPolicy,
    Map<String, List<String>>? proxyServerNameserverPolicy,
    DnsFallbackFilterModel? fallbackFilter,
    bool? appendSystemDns,
  }) => DnsConfigModel(
    enable: enable ?? this.enable,
    listen: listen ?? this.listen,
    listenRoutingMark: listenRoutingMark ?? this.listenRoutingMark,
    ipv6: ipv6 ?? this.ipv6,
    ipv6Timeout: ipv6Timeout ?? this.ipv6Timeout,
    preferH3: preferH3 ?? this.preferH3,
    respectRules: respectRules ?? this.respectRules,
    useHosts: useHosts ?? this.useHosts,
    useSystemHosts: useSystemHosts ?? this.useSystemHosts,
    cacheAlgorithm: cacheAlgorithm ?? this.cacheAlgorithm,
    cacheMaxSize: cacheMaxSize ?? this.cacheMaxSize,
    enhancedMode: enhancedMode ?? this.enhancedMode,
    fakeIpRange: fakeIpRange ?? this.fakeIpRange,
    fakeIpRange6: fakeIpRange6 ?? this.fakeIpRange6,
    fakeIpFilterMode: fakeIpFilterMode ?? this.fakeIpFilterMode,
    fakeIpFilter: fakeIpFilter ?? this.fakeIpFilter,
    fakeIpTtl: fakeIpTtl ?? this.fakeIpTtl,
    storeFakeIp: storeFakeIp ?? this.storeFakeIp,
    defaultNameserver: defaultNameserver ?? this.defaultNameserver,
    nameserver: nameserver ?? this.nameserver,
    fallback: fallback ?? this.fallback,
    fallbackLazyQuery: fallbackLazyQuery ?? this.fallbackLazyQuery,
    directNameserver: directNameserver ?? this.directNameserver,
    directNameserverFollowPolicy:
        directNameserverFollowPolicy ?? this.directNameserverFollowPolicy,
    proxyServerNameserver: proxyServerNameserver ?? this.proxyServerNameserver,
    nameserverPolicy: nameserverPolicy ?? this.nameserverPolicy,
    proxyServerNameserverPolicy:
        proxyServerNameserverPolicy ?? this.proxyServerNameserverPolicy,
    fallbackFilter: fallbackFilter ?? this.fallbackFilter,
    appendSystemDns: appendSystemDns ?? this.appendSystemDns,
  );

  List<FieldValidationIssue> validate() {
    final issues = <FieldValidationIssue>[];
    if (listen.trim().isNotEmpty &&
        !isValidListenHostPort(listen, allowZeroPort: true)) {
      issues.add(
        FieldValidationIssue(
          section: 'DNS',
          field: 'listen',
          message: 'DNS 监听地址格式无效：$listen（示例 127.0.0.1:1053）',
        ),
      );
    }
    if (!enhancedModes.contains(enhancedMode)) {
      issues.add(
        FieldValidationIssue(
          section: 'DNS',
          field: 'enhanced-mode',
          message: '不支持的 DNS 增强模式：$enhancedMode',
        ),
      );
    }
    if (fakeIpRange.trim().isNotEmpty && !isValidCidr(fakeIpRange)) {
      issues.add(
        FieldValidationIssue(
          section: 'DNS',
          field: 'fake-ip-range',
          message: 'Fake-IP IPv4 网段格式无效：$fakeIpRange',
        ),
      );
    }
    if (fakeIpRange6.trim().isNotEmpty && !isValidCidr(fakeIpRange6)) {
      issues.add(
        FieldValidationIssue(
          section: 'DNS',
          field: 'fake-ip-range6',
          message: 'Fake-IP IPv6 网段格式无效：$fakeIpRange6',
        ),
      );
    }
    if (fakeIpTtl < 0 || fakeIpTtl > 86400) {
      issues.add(
        FieldValidationIssue(
          section: 'DNS',
          field: 'fake-ip-ttl',
          message: 'Fake-IP TTL 应在 0..86400 秒之间',
        ),
      );
    }
    if (cacheMaxSize < 0 || cacheMaxSize > 1000000) {
      issues.add(
        FieldValidationIssue(
          section: 'DNS',
          field: 'cache-max-size',
          message: 'DNS 缓存上限应在 0..1000000 之间',
        ),
      );
    }
    if (respectRules && proxyServerNameserver.isEmpty) {
      issues.add(
        const FieldValidationIssue(
          section: 'DNS',
          field: 'respect-rules',
          message: '开启 respect-rules 时建议配置 proxy-server-nameserver 防止节点域名解析死锁',
          isWarning: true,
        ),
      );
    }
    void checkServers(String field, List<String> list) {
      for (final s in list) {
        if (!isValidDnsServerEntry(s)) {
          issues.add(
            FieldValidationIssue(
              section: 'DNS',
              field: field,
              message: '$field 中存在无效服务器：$s',
            ),
          );
        }
      }
    }

    checkServers('default-nameserver', defaultNameserver);
    checkServers('nameserver', nameserver);
    checkServers('fallback', fallback);
    checkServers('direct-nameserver', directNameserver);
    checkServers('proxy-server-nameserver', proxyServerNameserver);
    for (final e in nameserverPolicy.entries) {
      checkServers('nameserver-policy[${e.key}]', e.value);
    }
    for (final e in proxyServerNameserverPolicy.entries) {
      checkServers('proxy-server-nameserver-policy[${e.key}]', e.value);
    }
    for (final cidr in fallbackFilter.ipcidr) {
      if (!isValidCidr(cidr)) {
        issues.add(
          FieldValidationIssue(
            section: 'DNS',
            field: 'fallback-filter.ipcidr',
            message: '无效 CIDR：$cidr',
          ),
        );
      }
    }
    return issues;
  }

  /// All unique DNS servers configured across every pool (for diagnostics quick-pick).
  List<String> get allConfiguredServers {
    final seen = <String>{};
    for (final list in [
      nameserver,
      defaultNameserver,
      fallback,
      directNameserver,
      proxyServerNameserver,
      ...nameserverPolicy.values,
    ]) {
      for (final s in list) {
        final t = s.trim();
        if (t.isNotEmpty) seen.add(t);
      }
    }
    return seen.toList();
  }
}

/// Per-protocol sniffer rule matching Mihomo `RawSniffingConfig`.
@immutable
class SniffProtocolConfig {
  const SniffProtocolConfig({
    this.ports = const [],
    this.overrideDestination,
  });

  final List<String> ports;
  final bool? overrideDestination;

  SniffProtocolConfig copyWith({
    List<String>? ports,
    bool? overrideDestination,
    bool clearOverride = false,
  }) => SniffProtocolConfig(
    ports: ports ?? this.ports,
    overrideDestination:
        clearOverride ? null : (overrideDestination ?? this.overrideDestination),
  );
}

/// Full Mihomo `sniffer` configuration.
@immutable
class SnifferConfigModel {
  const SnifferConfigModel({
    this.enable = false,
    this.overrideDestination = true,
    this.forceDnsMapping = true,
    this.parsePureIp = true,
    this.http = const SniffProtocolConfig(ports: ['80', '8080-8880']),
    this.tls = const SniffProtocolConfig(ports: ['443', '8443']),
    this.quic = const SniffProtocolConfig(ports: ['443', '8443']),
    this.forceDomain = const [],
    this.skipDomain = const ['Mijia Cloud', '+.push.apple.com'],
    this.skipSrcAddress = const [],
    this.skipDstAddress = const [],
  });

  final bool enable;
  final bool overrideDestination;
  final bool forceDnsMapping;
  final bool parsePureIp;
  final SniffProtocolConfig http;
  final SniffProtocolConfig tls;
  final SniffProtocolConfig quic;
  final List<String> forceDomain;
  final List<String> skipDomain;
  final List<String> skipSrcAddress;
  final List<String> skipDstAddress;

  SnifferConfigModel copyWith({
    bool? enable,
    bool? overrideDestination,
    bool? forceDnsMapping,
    bool? parsePureIp,
    SniffProtocolConfig? http,
    SniffProtocolConfig? tls,
    SniffProtocolConfig? quic,
    List<String>? forceDomain,
    List<String>? skipDomain,
    List<String>? skipSrcAddress,
    List<String>? skipDstAddress,
  }) => SnifferConfigModel(
    enable: enable ?? this.enable,
    overrideDestination: overrideDestination ?? this.overrideDestination,
    forceDnsMapping: forceDnsMapping ?? this.forceDnsMapping,
    parsePureIp: parsePureIp ?? this.parsePureIp,
    http: http ?? this.http,
    tls: tls ?? this.tls,
    quic: quic ?? this.quic,
    forceDomain: forceDomain ?? this.forceDomain,
    skipDomain: skipDomain ?? this.skipDomain,
    skipSrcAddress: skipSrcAddress ?? this.skipSrcAddress,
    skipDstAddress: skipDstAddress ?? this.skipDstAddress,
  );

  List<FieldValidationIssue> validate() {
    final issues = <FieldValidationIssue>[];
    final portRangeRe = RegExp(r'^\d{1,5}(-\d{1,5})?$');
    void checkPorts(String proto, List<String> ports) {
      for (final p in ports) {
        final t = p.trim();
        if (t.isEmpty) continue;
        if (!portRangeRe.hasMatch(t)) {
          issues.add(
            FieldValidationIssue(
              section: 'Sniffer',
              field: 'sniff.$proto.ports',
              message: '$proto 端口格式无效：$t（支持单端口或范围如 8080-8880）',
            ),
          );
          continue;
        }
        for (final part in t.split('-')) {
          final n = int.tryParse(part);
          if (n == null || n < 1 || n > 65535) {
            issues.add(
              FieldValidationIssue(
                section: 'Sniffer',
                field: 'sniff.$proto.ports',
                message: '$proto 端口超出 1..65535：$t',
              ),
            );
            break;
          }
        }
      }
    }

    checkPorts('HTTP', http.ports);
    checkPorts('TLS', tls.ports);
    checkPorts('QUIC', quic.ports);
    for (final c in skipSrcAddress) {
      if (!isValidCidr(c)) {
        issues.add(
          FieldValidationIssue(
            section: 'Sniffer',
            field: 'skip-src-address',
            message: '无效源地址 CIDR：$c',
          ),
        );
      }
    }
    for (final c in skipDstAddress) {
      if (!isValidCidr(c)) {
        issues.add(
          FieldValidationIssue(
            section: 'Sniffer',
            field: 'skip-dst-address',
            message: '无效目标地址 CIDR：$c',
          ),
        );
      }
    }
    return issues;
  }
}

/// Complete Mihomo advanced networking parameters aligned with Clash Party,
/// FlClash, and CMFA.
@immutable
class AdvancedNetworkConfigModel {
  const AdvancedNetworkConfigModel({
    this.ipv6 = true,
    this.allowLan = false,
    this.bindAddress = '*',
    this.mixedPort = 17890,
    this.httpPort = 0,
    this.socksPort = 0,
    this.redirPort = 0,
    this.tproxyPort = 0,
    this.authentication = const [],
    this.skipAuthPrefixes = const ['127.0.0.1/8', '::1/128'],
    this.lanAllowedIps = const ['0.0.0.0/0', '::/0'],
    this.lanDisallowedIps = const [],
    this.tcpConcurrent = false,
    this.inboundTfo = false,
    this.inboundMptcp = false,
    this.disableKeepAlive = false,
    this.keepAliveIdle = 15,
    this.keepAliveInterval = 15,
    this.unifiedDelay = true,
    this.findProcessMode = 'strict',
    this.interfaceName = '',
    this.routingMark = 0,
    this.geodataMode = true,
    this.geodataLoader = 'memconservative',
    this.geositeMatcher = 'succinct',
    this.logLevel = 'info',
    this.globalUa = '',
    this.globalClientFingerprint = '',
    this.etagSupport = true,
    this.storeSelected = true,
    this.tunDevice = 'Meridian-TUN',
    this.tunStack = 'mixed',
    this.tunAutoRoute = true,
    this.tunStrictRoute = true,
    this.tunAutoDetectInterface = true,
    this.tunMtu = 9000,
    this.tunDnsHijack = const ['any:53'],
    this.tunRouteAddress = const [],
    this.tunRouteExcludeAddress = const [],
    this.tunIncludeInterface = const [],
    this.tunExcludeInterface = const [],
    this.tunUdpTimeout = 300,
    this.tunIcmpTimeout = 0,
    this.tunEndpointIndependentNat = false,
    this.tunDisableIcmpForwarding = false,
    this.tunCongestionController = 'cubic',
    this.hosts = const {},
  });

  static const List<String> findProcessModes = ['always', 'strict', 'off'];
  static const List<String> logLevels = ['debug', 'info', 'warning', 'error', 'silent'];
  static const List<String> geodataLoaders = ['memconservative', 'standard'];
  static const List<String> geositeMatchers = ['succinct', 'mph'];
  static const List<String> tunStacks = ['mixed', 'gvisor', 'system', 'mips'];
  static const List<String> clientFingerprints = [
    '',
    'chrome',
    'firefox',
    'safari',
    'ios',
    'android',
    'edge',
    '360',
    'qq',
    'random',
  ];

  // IPv4 is always enabled in Mihomo; IPv6 is explicitly toggled.
  final bool ipv6;
  final bool allowLan;
  final String bindAddress;
  final int mixedPort;
  final int httpPort;
  final int socksPort;
  final int redirPort;
  final int tproxyPort;
  final List<String> authentication;
  final List<String> skipAuthPrefixes;
  final List<String> lanAllowedIps;
  final List<String> lanDisallowedIps;
  final bool tcpConcurrent;
  final bool inboundTfo;
  final bool inboundMptcp;
  final bool disableKeepAlive;
  final int keepAliveIdle;
  final int keepAliveInterval;
  final bool unifiedDelay;
  final String findProcessMode;
  final String interfaceName;
  final int routingMark;
  final bool geodataMode;
  final String geodataLoader;
  final String geositeMatcher;
  final String logLevel;
  final String globalUa;
  final String globalClientFingerprint;
  final bool etagSupport;
  final bool storeSelected;
  final String tunDevice;
  final String tunStack;
  final bool tunAutoRoute;
  final bool tunStrictRoute;
  final bool tunAutoDetectInterface;
  final int tunMtu;
  final List<String> tunDnsHijack;
  final List<String> tunRouteAddress;
  final List<String> tunRouteExcludeAddress;
  final List<String> tunIncludeInterface;
  final List<String> tunExcludeInterface;
  final int tunUdpTimeout;
  final int tunIcmpTimeout;
  final bool tunEndpointIndependentNat;
  final bool tunDisableIcmpForwarding;
  final String tunCongestionController;
  final Map<String, List<String>> hosts;

  AdvancedNetworkConfigModel copyWith({
    bool? ipv6,
    bool? allowLan,
    String? bindAddress,
    int? mixedPort,
    int? httpPort,
    int? socksPort,
    int? redirPort,
    int? tproxyPort,
    List<String>? authentication,
    List<String>? skipAuthPrefixes,
    List<String>? lanAllowedIps,
    List<String>? lanDisallowedIps,
    bool? tcpConcurrent,
    bool? inboundTfo,
    bool? inboundMptcp,
    bool? disableKeepAlive,
    int? keepAliveIdle,
    int? keepAliveInterval,
    bool? unifiedDelay,
    String? findProcessMode,
    String? interfaceName,
    int? routingMark,
    bool? geodataMode,
    String? geodataLoader,
    String? geositeMatcher,
    String? logLevel,
    String? globalUa,
    String? globalClientFingerprint,
    bool? etagSupport,
    bool? storeSelected,
    String? tunDevice,
    String? tunStack,
    bool? tunAutoRoute,
    bool? tunStrictRoute,
    bool? tunAutoDetectInterface,
    int? tunMtu,
    List<String>? tunDnsHijack,
    List<String>? tunRouteAddress,
    List<String>? tunRouteExcludeAddress,
    List<String>? tunIncludeInterface,
    List<String>? tunExcludeInterface,
    int? tunUdpTimeout,
    int? tunIcmpTimeout,
    bool? tunEndpointIndependentNat,
    bool? tunDisableIcmpForwarding,
    String? tunCongestionController,
    Map<String, List<String>>? hosts,
  }) => AdvancedNetworkConfigModel(
    ipv6: ipv6 ?? this.ipv6,
    allowLan: allowLan ?? this.allowLan,
    bindAddress: bindAddress ?? this.bindAddress,
    mixedPort: mixedPort ?? this.mixedPort,
    httpPort: httpPort ?? this.httpPort,
    socksPort: socksPort ?? this.socksPort,
    redirPort: redirPort ?? this.redirPort,
    tproxyPort: tproxyPort ?? this.tproxyPort,
    authentication: authentication ?? this.authentication,
    skipAuthPrefixes: skipAuthPrefixes ?? this.skipAuthPrefixes,
    lanAllowedIps: lanAllowedIps ?? this.lanAllowedIps,
    lanDisallowedIps: lanDisallowedIps ?? this.lanDisallowedIps,
    tcpConcurrent: tcpConcurrent ?? this.tcpConcurrent,
    inboundTfo: inboundTfo ?? this.inboundTfo,
    inboundMptcp: inboundMptcp ?? this.inboundMptcp,
    disableKeepAlive: disableKeepAlive ?? this.disableKeepAlive,
    keepAliveIdle: keepAliveIdle ?? this.keepAliveIdle,
    keepAliveInterval: keepAliveInterval ?? this.keepAliveInterval,
    unifiedDelay: unifiedDelay ?? this.unifiedDelay,
    findProcessMode: findProcessMode ?? this.findProcessMode,
    interfaceName: interfaceName ?? this.interfaceName,
    routingMark: routingMark ?? this.routingMark,
    geodataMode: geodataMode ?? this.geodataMode,
    geodataLoader: geodataLoader ?? this.geodataLoader,
    geositeMatcher: geositeMatcher ?? this.geositeMatcher,
    logLevel: logLevel ?? this.logLevel,
    globalUa: globalUa ?? this.globalUa,
    globalClientFingerprint:
        globalClientFingerprint ?? this.globalClientFingerprint,
    etagSupport: etagSupport ?? this.etagSupport,
    storeSelected: storeSelected ?? this.storeSelected,
    tunDevice: tunDevice ?? this.tunDevice,
    tunStack: tunStack ?? this.tunStack,
    tunAutoRoute: tunAutoRoute ?? this.tunAutoRoute,
    tunStrictRoute: tunStrictRoute ?? this.tunStrictRoute,
    tunAutoDetectInterface:
        tunAutoDetectInterface ?? this.tunAutoDetectInterface,
    tunMtu: tunMtu ?? this.tunMtu,
    tunDnsHijack: tunDnsHijack ?? this.tunDnsHijack,
    tunRouteAddress: tunRouteAddress ?? this.tunRouteAddress,
    tunRouteExcludeAddress:
        tunRouteExcludeAddress ?? this.tunRouteExcludeAddress,
    tunIncludeInterface: tunIncludeInterface ?? this.tunIncludeInterface,
    tunExcludeInterface: tunExcludeInterface ?? this.tunExcludeInterface,
    tunUdpTimeout: tunUdpTimeout ?? this.tunUdpTimeout,
    tunIcmpTimeout: tunIcmpTimeout ?? this.tunIcmpTimeout,
    tunEndpointIndependentNat:
        tunEndpointIndependentNat ?? this.tunEndpointIndependentNat,
    tunDisableIcmpForwarding:
        tunDisableIcmpForwarding ?? this.tunDisableIcmpForwarding,
    tunCongestionController:
        tunCongestionController ?? this.tunCongestionController,
    hosts: hosts ?? this.hosts,
  );

  List<FieldValidationIssue> validate() {
    final issues = <FieldValidationIssue>[];
    final seenPorts = <int, String>{};
    void checkPort(String name, int p) {
      if (p == 0) return;
      if (p < 1 || p > 65535) {
        issues.add(
          FieldValidationIssue(
            section: '网络',
            field: name,
            message: '$name 端口超出范围 1..65535：$p',
          ),
        );
        return;
      }
      final prev = seenPorts[p];
      if (prev != null) {
        issues.add(
          FieldValidationIssue(
            section: '网络',
            field: name,
            message: '$name 端口 $p 与 $prev 冲突',
          ),
        );
      } else {
        seenPorts[p] = name;
      }
    }

    checkPort('mixed-port', mixedPort);
    checkPort('port', httpPort);
    checkPort('socks-port', socksPort);
    checkPort('redir-port', redirPort);
    checkPort('tproxy-port', tproxyPort);

    if (!isValidBindAddress(bindAddress)) {
      issues.add(
        FieldValidationIssue(
          section: '网络',
          field: 'bind-address',
          message: 'bind-address 格式无效：$bindAddress（支持 * 或合法 IPv4/IPv6）',
        ),
      );
    }
    for (final a in authentication) {
      if (!a.contains(':') || a.startsWith(':')) {
        issues.add(
          FieldValidationIssue(
            section: '网络',
            field: 'authentication',
            message: '认证项格式应为 user:password（已脱敏）：${maskAuthEntry(a)}',
          ),
        );
      }
    }
    for (final c in skipAuthPrefixes) {
      if (!isValidCidr(c)) {
        issues.add(
          FieldValidationIssue(
            section: '网络',
            field: 'skip-auth-prefixes',
            message: '无效 CIDR：$c',
          ),
        );
      }
    }
    for (final c in lanAllowedIps) {
      if (!isValidCidr(c)) {
        issues.add(
          FieldValidationIssue(
            section: '网络',
            field: 'lan-allowed-ips',
            message: '无效 CIDR：$c',
          ),
        );
      }
    }
    for (final c in lanDisallowedIps) {
      if (!isValidCidr(c)) {
        issues.add(
          FieldValidationIssue(
            section: '网络',
            field: 'lan-disallowed-ips',
            message: '无效 CIDR：$c',
          ),
        );
      }
    }
    if (!findProcessModes.contains(findProcessMode)) {
      issues.add(
        FieldValidationIssue(
          section: '网络',
          field: 'find-process-mode',
          message: '无效进程匹配模式：$findProcessMode',
        ),
      );
    }
    if (keepAliveIdle < 0 || keepAliveInterval < 0) {
      issues.add(
        const FieldValidationIssue(
          section: '网络',
          field: 'keep-alive',
          message: 'Keep Alive 参数不能为负数',
        ),
      );
    }
    if (tunMtu < 1280 || tunMtu > 65535) {
      issues.add(
        FieldValidationIssue(
          section: 'TUN',
          field: 'tun.mtu',
          message: 'MTU 应在 1280..65535 之间：$tunMtu',
        ),
      );
    }
    for (final c in tunRouteAddress) {
      if (!isValidCidr(c)) {
        issues.add(
          FieldValidationIssue(
            section: 'TUN',
            field: 'tun.route-address',
            message: '无效路由 CIDR：$c',
          ),
        );
      }
    }
    for (final c in tunRouteExcludeAddress) {
      if (!isValidCidr(c)) {
        issues.add(
          FieldValidationIssue(
            section: 'TUN',
            field: 'tun.route-exclude-address',
            message: '无效排除路由 CIDR：$c',
          ),
        );
      }
    }
    if (allowLan && authentication.isEmpty) {
      issues.add(
        const FieldValidationIssue(
          section: '网络',
          field: 'allow-lan',
          message: '已允许局域网连接但未设置身份认证，建议配置 authentication 以提升安全性',
          isWarning: true,
        ),
      );
    }
    return issues;
  }

  @override
  String toString() =>
      'AdvancedNetworkConfigModel(mixedPort: $mixedPort, allowLan: $allowLan, '
      'authCount: ${authentication.length}, ipv6: $ipv6)';
}

/// External controller settings with strict loopback-by-default security and
/// redaction of [secret] so credentials can never leak into logs or `toString()`.
@immutable
class ExternalControllerConfigModel {
  const ExternalControllerConfigModel({
    this.externalController = '127.0.0.1:19090',
    this.externalControllerTls = '',
    this.externalControllerUnix = '',
    this.externalControllerPipe = '',
    this.secret = '',
    this.corsAllowOrigins = const [],
    this.corsAllowPrivateNetwork = false,
    this.externalUi = '',
    this.externalUiUrl = '',
    this.externalUiName = '',
    this.externalDohServer = '',
    this.allowExternalExposeConfirmed = false,
  });

  final String externalController;
  final String externalControllerTls;
  final String externalControllerUnix;
  final String externalControllerPipe;
  final String secret;
  final List<String> corsAllowOrigins;
  final bool corsAllowPrivateNetwork;
  final String externalUi;
  final String externalUiUrl;
  final String externalUiName;
  final String externalDohServer;

  /// Explicit user confirmation required before exposing controller beyond loopback.
  final bool allowExternalExposeConfirmed;

  bool get isExposedBeyondLoopback =>
      isControllerExposedBeyondLoopback(externalController) ||
      isControllerExposedBeyondLoopback(externalControllerTls);

  ExternalControllerConfigModel copyWith({
    String? externalController,
    String? externalControllerTls,
    String? externalControllerUnix,
    String? externalControllerPipe,
    String? secret,
    List<String>? corsAllowOrigins,
    bool? corsAllowPrivateNetwork,
    String? externalUi,
    String? externalUiUrl,
    String? externalUiName,
    String? externalDohServer,
    bool? allowExternalExposeConfirmed,
  }) => ExternalControllerConfigModel(
    externalController: externalController ?? this.externalController,
    externalControllerTls: externalControllerTls ?? this.externalControllerTls,
    externalControllerUnix:
        externalControllerUnix ?? this.externalControllerUnix,
    externalControllerPipe:
        externalControllerPipe ?? this.externalControllerPipe,
    secret: secret ?? this.secret,
    corsAllowOrigins: corsAllowOrigins ?? this.corsAllowOrigins,
    corsAllowPrivateNetwork:
        corsAllowPrivateNetwork ?? this.corsAllowPrivateNetwork,
    externalUi: externalUi ?? this.externalUi,
    externalUiUrl: externalUiUrl ?? this.externalUiUrl,
    externalUiName: externalUiName ?? this.externalUiName,
    externalDohServer: externalDohServer ?? this.externalDohServer,
    allowExternalExposeConfirmed:
        allowExternalExposeConfirmed ?? this.allowExternalExposeConfirmed,
  );

  List<FieldValidationIssue> validate() {
    final issues = <FieldValidationIssue>[];
    if (externalController.trim().isNotEmpty &&
        !isValidListenHostPort(externalController)) {
      issues.add(
        FieldValidationIssue(
          section: '外部控制器',
          field: 'external-controller',
          message: '监听地址格式无效：$externalController（示例 127.0.0.1:9090）',
        ),
      );
    }
    if (externalControllerTls.trim().isNotEmpty &&
        !isValidListenHostPort(externalControllerTls)) {
      issues.add(
        FieldValidationIssue(
          section: '外部控制器',
          field: 'external-controller-tls',
          message: 'TLS 监听地址格式无效：$externalControllerTls',
        ),
      );
    }
    if (isExposedBeyondLoopback && !allowExternalExposeConfirmed) {
      issues.add(
        const FieldValidationIssue(
          section: '外部控制器',
          field: 'external-controller',
          message: '检测到外部控制器监听非本地回环地址！对外暴露前请确认风险并勾选“我确认对外暴露外部控制器”。',
        ),
      );
    }
    if (isExposedBeyondLoopback && secret.trim().isEmpty) {
      issues.add(
        const FieldValidationIssue(
          section: '外部控制器',
          field: 'secret',
          message: '对外暴露外部控制器时必须设置强 Secret 密钥，禁止无鉴权暴露。',
        ),
      );
    }
    if (externalController.trim().isNotEmpty &&
        !isExposedBeyondLoopback &&
        secret.trim().isEmpty) {
      issues.add(
        const FieldValidationIssue(
          section: '外部控制器',
          field: 'secret',
          message: '建议为本地外部控制器设置 Secret 密钥，防止本机其他进程未授权访问。',
          isWarning: true,
        ),
      );
    }
    return issues;
  }

  /// Redacts [secret] unconditionally.
  @override
  String toString() =>
      'ExternalControllerConfigModel(addr: $externalController, '
      'tls: $externalControllerTls, secretConfigured: ${secret.isNotEmpty}, '
      'exposed: $isExposedBeyondLoopback)';
}

/// Combined Task 11 network, DNS, sniffer, and external controller state.
@immutable
class FullNetworkDnsConfig {
  const FullNetworkDnsConfig({
    this.dns = const DnsConfigModel(),
    this.sniffer = const SnifferConfigModel(),
    this.network = const AdvancedNetworkConfigModel(),
    this.controller = const ExternalControllerConfigModel(),
    this.unknownTopLevelKeys = const [],
  });

  final DnsConfigModel dns;
  final SnifferConfigModel sniffer;
  final AdvancedNetworkConfigModel network;
  final ExternalControllerConfigModel controller;
  final List<String> unknownTopLevelKeys;

  FullNetworkDnsConfig copyWith({
    DnsConfigModel? dns,
    SnifferConfigModel? sniffer,
    AdvancedNetworkConfigModel? network,
    ExternalControllerConfigModel? controller,
    List<String>? unknownTopLevelKeys,
  }) => FullNetworkDnsConfig(
    dns: dns ?? this.dns,
    sniffer: sniffer ?? this.sniffer,
    network: network ?? this.network,
    controller: controller ?? this.controller,
    unknownTopLevelKeys: unknownTopLevelKeys ?? this.unknownTopLevelKeys,
  );

  List<FieldValidationIssue> validate() => [
    ...dns.validate(),
    ...sniffer.validate(),
    ...network.validate(),
    ...controller.validate(),
  ];

  bool get hasErrors => validate().any((i) => !i.isWarning);

  /// Classifies every difference between `this` (before) and [next] (after)
  /// as hot-reloadable vs restart/reload-required.
  List<ConfigChangeItem> diffApplyMode(FullNetworkDnsConfig next) {
    final changes = <ConfigChangeItem>[];
    void cmp<T>(
      String path,
      String label,
      T a,
      T b,
      ConfigApplyMode mode,
    ) {
      if (a is List && b is List) {
        if (listEquals(a, b)) return;
      } else if (a is Map && b is Map) {
        if (_deepEquals(a, b)) return;
      } else if (a == b) {
        return;
      }
      changes.add(ConfigChangeItem(keyPath: path, label: label, applyMode: mode));
    }

    // Hot-reloadable via FlClashCore `config.update`
    cmp('mixed-port', '混合端口', network.mixedPort, next.network.mixedPort, ConfigApplyMode.hotReload);
    cmp('allow-lan', '允许局域网', network.allowLan, next.network.allowLan, ConfigApplyMode.hotReload);
    cmp('ipv6', 'IPv6 总开关', network.ipv6, next.network.ipv6, ConfigApplyMode.hotReload);
    cmp('tcp-concurrent', 'TCP 并发', network.tcpConcurrent, next.network.tcpConcurrent, ConfigApplyMode.hotReload);
    cmp('unified-delay', '统一延迟', network.unifiedDelay, next.network.unifiedDelay, ConfigApplyMode.hotReload);
    cmp('find-process-mode', '进程匹配模式', network.findProcessMode, next.network.findProcessMode, ConfigApplyMode.hotReload);
    cmp('log-level', '日志级别', network.logLevel, next.network.logLevel, ConfigApplyMode.hotReload);
    cmp('authentication', '身份认证', network.authentication, next.network.authentication, ConfigApplyMode.hotReload);
    cmp('external-controller', '外部控制器地址', controller.externalController, next.controller.externalController, ConfigApplyMode.hotReload);
    cmp('secret', '外部控制器密钥', controller.secret, next.controller.secret, ConfigApplyMode.hotReload);
    cmp('tun.device', 'TUN 设备名', network.tunDevice, next.network.tunDevice, ConfigApplyMode.hotReload);
    cmp('tun.stack', 'TUN 协议栈', network.tunStack, next.network.tunStack, ConfigApplyMode.hotReload);
    cmp('tun.auto-route', 'TUN 自动路由', network.tunAutoRoute, next.network.tunAutoRoute, ConfigApplyMode.hotReload);

    // Restart / full `config.setup` reload required
    cmp('port', 'HTTP 端口', network.httpPort, next.network.httpPort, ConfigApplyMode.restartRequired);
    cmp('socks-port', 'SOCKS 端口', network.socksPort, next.network.socksPort, ConfigApplyMode.restartRequired);
    cmp('redir-port', 'Redir 端口', network.redirPort, next.network.redirPort, ConfigApplyMode.restartRequired);
    cmp('tproxy-port', 'TProxy 端口', network.tproxyPort, next.network.tproxyPort, ConfigApplyMode.restartRequired);
    cmp('bind-address', '监听地址', network.bindAddress, next.network.bindAddress, ConfigApplyMode.restartRequired);
    cmp('skip-auth-prefixes', '跳过认证网段', network.skipAuthPrefixes, next.network.skipAuthPrefixes, ConfigApplyMode.restartRequired);
    cmp('lan-allowed-ips', 'LAN 允许 IP', network.lanAllowedIps, next.network.lanAllowedIps, ConfigApplyMode.restartRequired);
    cmp('lan-disallowed-ips', 'LAN 禁止 IP', network.lanDisallowedIps, next.network.lanDisallowedIps, ConfigApplyMode.restartRequired);
    cmp('inbound-tfo', 'Inbound TFO', network.inboundTfo, next.network.inboundTfo, ConfigApplyMode.restartRequired);
    cmp('inbound-mptcp', 'Inbound MPTCP', network.inboundMptcp, next.network.inboundMptcp, ConfigApplyMode.restartRequired);
    cmp('disable-keep-alive', '禁用 Keep Alive', network.disableKeepAlive, next.network.disableKeepAlive, ConfigApplyMode.restartRequired);
    cmp('keep-alive-idle', 'Keep Alive Idle', network.keepAliveIdle, next.network.keepAliveIdle, ConfigApplyMode.restartRequired);
    cmp('keep-alive-interval', 'Keep Alive 间隔', network.keepAliveInterval, next.network.keepAliveInterval, ConfigApplyMode.restartRequired);
    cmp('interface-name', '出站网卡接口', network.interfaceName, next.network.interfaceName, ConfigApplyMode.restartRequired);
    cmp('routing-mark', 'Routing Mark', network.routingMark, next.network.routingMark, ConfigApplyMode.restartRequired);
    cmp('geodata-mode', 'GeoData 模式', network.geodataMode, next.network.geodataMode, ConfigApplyMode.restartRequired);
    cmp('geodata-loader', 'GeoData 加载器', network.geodataLoader, next.network.geodataLoader, ConfigApplyMode.restartRequired);
    cmp('geosite-matcher', 'GeoSite 匹配器', network.geositeMatcher, next.network.geositeMatcher, ConfigApplyMode.restartRequired);
    cmp('global-ua', '全局 User-Agent', network.globalUa, next.network.globalUa, ConfigApplyMode.restartRequired);
    cmp('global-client-fingerprint', '全局 TLS 指纹', network.globalClientFingerprint, next.network.globalClientFingerprint, ConfigApplyMode.restartRequired);
    cmp('etag-support', 'ETag 支持', network.etagSupport, next.network.etagSupport, ConfigApplyMode.restartRequired);
    cmp('profile.store-selected', '持久化选中节点', network.storeSelected, next.network.storeSelected, ConfigApplyMode.restartRequired);
    cmp('profile.store-fake-ip', 'Fake-IP 持久化', dns.storeFakeIp, next.dns.storeFakeIp, ConfigApplyMode.restartRequired);
    cmp('hosts', 'Hosts 映射', network.hosts, next.network.hosts, ConfigApplyMode.restartRequired);
    cmp('tun.mtu', 'TUN MTU', network.tunMtu, next.network.tunMtu, ConfigApplyMode.restartRequired);
    cmp('tun.strict-route', 'TUN 严格路由', network.tunStrictRoute, next.network.tunStrictRoute, ConfigApplyMode.restartRequired);
    cmp('tun.auto-detect-interface', 'TUN 自动探测网卡', network.tunAutoDetectInterface, next.network.tunAutoDetectInterface, ConfigApplyMode.restartRequired);
    cmp('tun.dns-hijack', 'TUN DNS 劫持', network.tunDnsHijack, next.network.tunDnsHijack, ConfigApplyMode.restartRequired);
    cmp('tun.route-address', 'TUN 路由网段', network.tunRouteAddress, next.network.tunRouteAddress, ConfigApplyMode.restartRequired);
    cmp('tun.route-exclude-address', 'TUN 排除网段', network.tunRouteExcludeAddress, next.network.tunRouteExcludeAddress, ConfigApplyMode.restartRequired);
    cmp('tun.include-interface', 'TUN 包含网卡', network.tunIncludeInterface, next.network.tunIncludeInterface, ConfigApplyMode.restartRequired);
    cmp('tun.exclude-interface', 'TUN 排除网卡', network.tunExcludeInterface, next.network.tunExcludeInterface, ConfigApplyMode.restartRequired);
    cmp('tun.udp-timeout', 'TUN UDP 超时', network.tunUdpTimeout, next.network.tunUdpTimeout, ConfigApplyMode.restartRequired);
    cmp('tun.icmp-timeout', 'TUN ICMP 超时', network.tunIcmpTimeout, next.network.tunIcmpTimeout, ConfigApplyMode.restartRequired);
    cmp('tun.endpoint-independent-nat', 'TUN 独立 NAT', network.tunEndpointIndependentNat, next.network.tunEndpointIndependentNat, ConfigApplyMode.restartRequired);
    cmp('tun.disable-icmp-forwarding', 'TUN 禁用 ICMP 转发', network.tunDisableIcmpForwarding, next.network.tunDisableIcmpForwarding, ConfigApplyMode.restartRequired);
    cmp('tun.congestion-controller', 'TUN 拥塞控制', network.tunCongestionController, next.network.tunCongestionController, ConfigApplyMode.restartRequired);

    // DNS block changes require core config reload (`config.setup`)
    if (!_dnsEquals(dns, next.dns)) {
      changes.add(
        const ConfigChangeItem(
          keyPath: 'dns',
          label: 'DNS 配置',
          applyMode: ConfigApplyMode.restartRequired,
        ),
      );
    }

    // Sniffer block changes require core config reload (`config.setup`)
    if (!_snifferEquals(sniffer, next.sniffer)) {
      changes.add(
        const ConfigChangeItem(
          keyPath: 'sniffer',
          label: '域名嗅探 (Sniffer)',
          applyMode: ConfigApplyMode.restartRequired,
        ),
      );
    }

    // Extended controller options require core reload
    cmp('external-controller-tls', '控制器 TLS', controller.externalControllerTls, next.controller.externalControllerTls, ConfigApplyMode.restartRequired);
    cmp('external-controller-unix', '控制器 Unix Socket', controller.externalControllerUnix, next.controller.externalControllerUnix, ConfigApplyMode.restartRequired);
    cmp('external-controller-pipe', '控制器 Named Pipe', controller.externalControllerPipe, next.controller.externalControllerPipe, ConfigApplyMode.restartRequired);
    cmp('external-controller-cors', '控制器 CORS', controller.corsAllowOrigins, next.controller.corsAllowOrigins, ConfigApplyMode.restartRequired);
    cmp('external-controller-cors.allow-private-network', 'CORS 私有网络', controller.corsAllowPrivateNetwork, next.controller.corsAllowPrivateNetwork, ConfigApplyMode.restartRequired);
    cmp('external-ui', 'WebUI 目录', controller.externalUi, next.controller.externalUi, ConfigApplyMode.restartRequired);
    cmp('external-ui-url', 'WebUI 下载地址', controller.externalUiUrl, next.controller.externalUiUrl, ConfigApplyMode.restartRequired);
    cmp('external-ui-name', 'WebUI 名称', controller.externalUiName, next.controller.externalUiName, ConfigApplyMode.restartRequired);
    cmp('external-doh-server', '外部 DoH 服务', controller.externalDohServer, next.controller.externalDohServer, ConfigApplyMode.restartRequired);

    return changes;
  }

  /// Builds a hot-reload patch map suitable for `config.update` when all
  /// changes are hot-reloadable.
  ///
  /// When [tunCurrentlyEnabled] is provided, it is included as `tun.enable` so
  /// Go's non-pointer `tunSchema.Enable` does not accidentally disable an
  /// active TUN adapter (T1-P1-05).
  Map<String, dynamic> buildHotReloadPatch(
    FullNetworkDnsConfig next, {
    bool? tunCurrentlyEnabled,
  }) {
    final patch = <String, dynamic>{};
    if (network.mixedPort != next.network.mixedPort) {
      patch['mixed-port'] = next.network.mixedPort;
    }
    if (network.allowLan != next.network.allowLan) {
      patch['allow-lan'] = next.network.allowLan;
    }
    if (network.ipv6 != next.network.ipv6) {
      patch['ipv6'] = next.network.ipv6;
    }
    if (network.tcpConcurrent != next.network.tcpConcurrent) {
      patch['tcp-concurrent'] = next.network.tcpConcurrent;
    }
    if (network.unifiedDelay != next.network.unifiedDelay) {
      patch['unified-delay'] = next.network.unifiedDelay;
    }
    if (network.findProcessMode != next.network.findProcessMode) {
      patch['find-process-mode'] = next.network.findProcessMode;
    }
    if (network.logLevel != next.network.logLevel) {
      patch['log-level'] = next.network.logLevel;
    }
    if (!listEquals(network.authentication, next.network.authentication)) {
      patch['authentication'] = next.network.authentication;
    }
    if (controller.externalController != next.controller.externalController) {
      patch['external-controller'] = next.controller.externalController;
    }
    if (controller.secret != next.controller.secret) {
      patch['secret'] = next.controller.secret;
    }
    if (network.tunDevice != next.network.tunDevice ||
        network.tunStack != next.network.tunStack ||
        network.tunAutoRoute != next.network.tunAutoRoute) {
      patch['tun'] = {
        'enable': ?tunCurrentlyEnabled,
        'device': next.network.tunDevice,
        'stack': next.network.tunStack,
        'auto-route': next.network.tunAutoRoute,
      };
    }
    return patch;
  }
}

bool _deepEquals(dynamic a, dynamic b) {
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !_deepEquals(a[k], b[k])) return false;
    }
    return true;
  }
  return a == b;
}

bool _dnsEquals(DnsConfigModel a, DnsConfigModel b) =>
    a.enable == b.enable &&
    a.listen == b.listen &&
    a.listenRoutingMark == b.listenRoutingMark &&
    a.ipv6 == b.ipv6 &&
    a.ipv6Timeout == b.ipv6Timeout &&
    a.preferH3 == b.preferH3 &&
    a.respectRules == b.respectRules &&
    a.useHosts == b.useHosts &&
    a.useSystemHosts == b.useSystemHosts &&
    a.cacheAlgorithm == b.cacheAlgorithm &&
    a.cacheMaxSize == b.cacheMaxSize &&
    a.enhancedMode == b.enhancedMode &&
    a.fakeIpRange == b.fakeIpRange &&
    a.fakeIpRange6 == b.fakeIpRange6 &&
    a.fakeIpFilterMode == b.fakeIpFilterMode &&
    listEquals(a.fakeIpFilter, b.fakeIpFilter) &&
    a.fakeIpTtl == b.fakeIpTtl &&
    listEquals(a.defaultNameserver, b.defaultNameserver) &&
    listEquals(a.nameserver, b.nameserver) &&
    listEquals(a.fallback, b.fallback) &&
    a.fallbackLazyQuery == b.fallbackLazyQuery &&
    listEquals(a.directNameserver, b.directNameserver) &&
    a.directNameserverFollowPolicy == b.directNameserverFollowPolicy &&
    listEquals(a.proxyServerNameserver, b.proxyServerNameserver) &&
    _deepEquals(a.nameserverPolicy, b.nameserverPolicy) &&
    _deepEquals(a.proxyServerNameserverPolicy, b.proxyServerNameserverPolicy) &&
    a.fallbackFilter.geoip == b.fallbackFilter.geoip &&
    a.fallbackFilter.geoipCode == b.fallbackFilter.geoipCode &&
    listEquals(a.fallbackFilter.geosite, b.fallbackFilter.geosite) &&
    listEquals(a.fallbackFilter.ipcidr, b.fallbackFilter.ipcidr) &&
    listEquals(a.fallbackFilter.domain, b.fallbackFilter.domain) &&
    a.appendSystemDns == b.appendSystemDns;

bool _snifferEquals(SnifferConfigModel a, SnifferConfigModel b) =>
    a.enable == b.enable &&
    a.overrideDestination == b.overrideDestination &&
    a.forceDnsMapping == b.forceDnsMapping &&
    a.parsePureIp == b.parsePureIp &&
    listEquals(a.http.ports, b.http.ports) &&
    a.http.overrideDestination == b.http.overrideDestination &&
    listEquals(a.tls.ports, b.tls.ports) &&
    a.tls.overrideDestination == b.tls.overrideDestination &&
    listEquals(a.quic.ports, b.quic.ports) &&
    a.quic.overrideDestination == b.quic.overrideDestination &&
    listEquals(a.forceDomain, b.forceDomain) &&
    listEquals(a.skipDomain, b.skipDomain) &&
    listEquals(a.skipSrcAddress, b.skipSrcAddress) &&
    listEquals(a.skipDstAddress, b.skipDstAddress);

List<String> _asStringList(dynamic raw, [List<String> fallback = const []]) {
  if (raw == null) return fallback;
  if (raw is List) {
    return [for (final e in raw) e.toString().trim()].where((e) => e.isNotEmpty).toList();
  }
  final s = raw.toString().trim();
  return s.isEmpty ? fallback : [s];
}

Map<String, List<String>> _asStringListMap(dynamic raw) {
  if (raw is! Map) return const {};
  final out = <String, List<String>>{};
  for (final e in raw.entries) {
    final k = e.key.toString().trim();
    if (k.isEmpty) continue;
    final vals = _asStringList(e.value);
    if (vals.isNotEmpty) out[k] = vals;
  }
  return out;
}

int _asInt(dynamic raw, int fallback) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim()) ?? fallback;
  return fallback;
}

bool _asBool(dynamic raw, bool fallback) {
  if (raw is bool) return raw;
  if (raw is String) {
    final s = raw.trim().toLowerCase();
    if (s == 'true') return true;
    if (s == 'false') return false;
  }
  return fallback;
}

/// Parses [FullNetworkDnsConfig] from any Mihomo YAML string without losing
/// unknown fields. Returns a best-effort config even if unrelated keys exist.
FullNetworkDnsConfig parseFullNetworkDnsConfig(
  String rawYaml, {
  bool preserveExposeConfirmation = false,
}) {
  if (rawYaml.trim().isEmpty) return const FullNetworkDnsConfig();
  final node = safeLoadYamlNode(rawYaml);
  if (node is! YamlMap) return const FullNetworkDnsConfig();
  final map = normalizeYamlValue(node) as Map<String, dynamic>;

  final unknownTopLevel = [
    for (final k in map.keys)
      if (!kKnownMihomoTopLevelKeys.contains(k)) k,
  ];

  final dnsMap = map['dns'] is Map
      ? Map<String, dynamic>.from(map['dns'] as Map)
      : const <String, dynamic>{};
  final profileMap = map['profile'] is Map
      ? Map<String, dynamic>.from(map['profile'] as Map)
      : const <String, dynamic>{};
  final cfaMap = map['clash-for-android'] is Map
      ? Map<String, dynamic>.from(map['clash-for-android'] as Map)
      : const <String, dynamic>{};
  final ffMap = dnsMap['fallback-filter'] is Map
      ? Map<String, dynamic>.from(dnsMap['fallback-filter'] as Map)
      : const <String, dynamic>{};

  final dns = DnsConfigModel(
    enable: _asBool(dnsMap['enable'], false),
    listen: dnsMap['listen']?.toString() ?? '',
    listenRoutingMark: _asInt(dnsMap['listen-routing-mark'], 0),
    ipv6: _asBool(dnsMap['ipv6'], false),
    ipv6Timeout: _asInt(dnsMap['ipv6-timeout'], 100),
    preferH3: _asBool(dnsMap['prefer-h3'], false),
    respectRules: _asBool(dnsMap['respect-rules'], false),
    useHosts: _asBool(dnsMap['use-hosts'], true),
    useSystemHosts: _asBool(dnsMap['use-system-hosts'], true),
    cacheAlgorithm: dnsMap['cache-algorithm']?.toString() ?? 'lru',
    cacheMaxSize: _asInt(dnsMap['cache-max-size'], 4096),
    enhancedMode: dnsMap['enhanced-mode']?.toString() ?? 'fake-ip',
    fakeIpRange: dnsMap['fake-ip-range']?.toString() ?? '198.18.0.1/16',
    fakeIpRange6: dnsMap['fake-ip-range6']?.toString() ?? '',
    fakeIpFilterMode: dnsMap['fake-ip-filter-mode']?.toString() ?? 'blacklist',
    fakeIpFilter: dnsMap.containsKey('fake-ip-filter')
        ? _asStringList(dnsMap['fake-ip-filter'])
        : const DnsConfigModel().fakeIpFilter,
    fakeIpTtl: _asInt(dnsMap['fake-ip-ttl'], 1),
    storeFakeIp: _asBool(profileMap['store-fake-ip'], true),
    defaultNameserver: dnsMap.containsKey('default-nameserver')
        ? _asStringList(dnsMap['default-nameserver'])
        : const DnsConfigModel().defaultNameserver,
    nameserver: dnsMap.containsKey('nameserver')
        ? _asStringList(dnsMap['nameserver'])
        : const DnsConfigModel().nameserver,
    fallback: _asStringList(dnsMap['fallback']),
    fallbackLazyQuery: _asBool(dnsMap['fallback-lazy-query'], false),
    directNameserver: _asStringList(dnsMap['direct-nameserver']),
    directNameserverFollowPolicy:
        _asBool(dnsMap['direct-nameserver-follow-policy'], false),
    proxyServerNameserver: _asStringList(dnsMap['proxy-server-nameserver']),
    nameserverPolicy: _asStringListMap(dnsMap['nameserver-policy']),
    proxyServerNameserverPolicy:
        _asStringListMap(dnsMap['proxy-server-nameserver-policy']),
    fallbackFilter: DnsFallbackFilterModel(
      geoip: _asBool(ffMap['geoip'], true),
      geoipCode: ffMap['geoip-code']?.toString() ?? 'CN',
      geosite: _asStringList(ffMap['geosite']),
      ipcidr: _asStringList(ffMap['ipcidr']),
      domain: _asStringList(ffMap['domain']),
    ),
    appendSystemDns: _asBool(cfaMap['append-system-dns'], false),
  );

  final snifferMap = map['sniffer'] is Map
      ? Map<String, dynamic>.from(map['sniffer'] as Map)
      : const <String, dynamic>{};
  final sniffProtocols = snifferMap['sniff'] is Map
      ? Map<String, dynamic>.from(snifferMap['sniff'] as Map)
      : const <String, dynamic>{};

  SniffProtocolConfig parseProto(String key, List<String> defaultPorts) {
    final p = sniffProtocols[key];
    if (p is! Map) return SniffProtocolConfig(ports: defaultPorts);
    return SniffProtocolConfig(
      ports: p.containsKey('ports') ? _asStringList(p['ports']) : defaultPorts,
      overrideDestination: p.containsKey('override-destination')
          ? _asBool(p['override-destination'], true)
          : null,
    );
  }

  final sniffer = SnifferConfigModel(
    enable: _asBool(snifferMap['enable'], false),
    overrideDestination: _asBool(snifferMap['override-destination'], true),
    forceDnsMapping: _asBool(snifferMap['force-dns-mapping'], true),
    parsePureIp: _asBool(snifferMap['parse-pure-ip'], true),
    http: parseProto('HTTP', const ['80', '8080-8880']),
    tls: parseProto('TLS', const ['443', '8443']),
    quic: parseProto('QUIC', const ['443', '8443']),
    forceDomain: _asStringList(snifferMap['force-domain']),
    skipDomain: snifferMap.containsKey('skip-domain')
        ? _asStringList(snifferMap['skip-domain'])
        : const SnifferConfigModel().skipDomain,
    skipSrcAddress: _asStringList(snifferMap['skip-src-address']),
    skipDstAddress: _asStringList(snifferMap['skip-dst-address']),
  );

  final tunMap = map['tun'] is Map
      ? Map<String, dynamic>.from(map['tun'] as Map)
      : const <String, dynamic>{};

  final network = AdvancedNetworkConfigModel(
    ipv6: _asBool(map['ipv6'], true),
    allowLan: _asBool(map['allow-lan'], false),
    bindAddress: map['bind-address']?.toString() ?? '*',
    mixedPort: _asInt(map['mixed-port'], 17890),
    httpPort: _asInt(map['port'], 0),
    socksPort: _asInt(map['socks-port'], 0),
    redirPort: _asInt(map['redir-port'], 0),
    tproxyPort: _asInt(map['tproxy-port'], 0),
    authentication: _asStringList(map['authentication']),
    skipAuthPrefixes: map.containsKey('skip-auth-prefixes')
        ? _asStringList(map['skip-auth-prefixes'])
        : const AdvancedNetworkConfigModel().skipAuthPrefixes,
    lanAllowedIps: map.containsKey('lan-allowed-ips')
        ? _asStringList(map['lan-allowed-ips'])
        : const AdvancedNetworkConfigModel().lanAllowedIps,
    lanDisallowedIps: _asStringList(map['lan-disallowed-ips']),
    tcpConcurrent: _asBool(map['tcp-concurrent'], false),
    inboundTfo: _asBool(map['inbound-tfo'], false),
    inboundMptcp: _asBool(map['inbound-mptcp'], false),
    disableKeepAlive: _asBool(map['disable-keep-alive'], false),
    keepAliveIdle: _asInt(map['keep-alive-idle'], 15),
    keepAliveInterval: _asInt(map['keep-alive-interval'], 15),
    unifiedDelay: _asBool(map['unified-delay'], true),
    findProcessMode: map['find-process-mode']?.toString() ?? 'strict',
    interfaceName: map['interface-name']?.toString() ?? '',
    routingMark: _asInt(map['routing-mark'], 0),
    geodataMode: _asBool(map['geodata-mode'], true),
    geodataLoader: map['geodata-loader']?.toString() ?? 'memconservative',
    geositeMatcher: map['geosite-matcher']?.toString() ?? 'succinct',
    logLevel: map['log-level']?.toString() ?? 'info',
    globalUa: map['global-ua']?.toString() ?? '',
    globalClientFingerprint:
        map['global-client-fingerprint']?.toString() ?? '',
    etagSupport: _asBool(map['etag-support'], true),
    storeSelected: _asBool(profileMap['store-selected'], true),
    tunDevice: tunMap['device']?.toString() ?? 'Meridian-TUN',
    tunStack: tunMap['stack']?.toString() ?? 'mixed',
    tunAutoRoute: _asBool(tunMap['auto-route'], true),
    tunStrictRoute: _asBool(tunMap['strict-route'], true),
    tunAutoDetectInterface: _asBool(tunMap['auto-detect-interface'], true),
    tunMtu: _asInt(tunMap['mtu'], 9000),
    tunDnsHijack: tunMap.containsKey('dns-hijack')
        ? _asStringList(tunMap['dns-hijack'])
        : const ['any:53'],
    tunRouteAddress: _asStringList(tunMap['route-address']),
    tunRouteExcludeAddress: _asStringList(tunMap['route-exclude-address']),
    tunIncludeInterface: _asStringList(tunMap['include-interface']),
    tunExcludeInterface: _asStringList(tunMap['exclude-interface']),
    tunUdpTimeout: _asInt(tunMap['udp-timeout'], 300),
    tunIcmpTimeout: _asInt(tunMap['icmp-timeout'], 0),
    tunEndpointIndependentNat:
        _asBool(tunMap['endpoint-independent-nat'], false),
    tunDisableIcmpForwarding:
        _asBool(tunMap['disable-icmp-forwarding'], false),
    tunCongestionController:
        tunMap['congestion-controller']?.toString() ?? 'cubic',
    hosts: _asStringListMap(map['hosts']),
  );

  final corsMap = map['external-controller-cors'] is Map
      ? Map<String, dynamic>.from(map['external-controller-cors'] as Map)
      : const <String, dynamic>{};

  final controller = ExternalControllerConfigModel(
    externalController: map['external-controller']?.toString() ?? '',
    externalControllerTls: map['external-controller-tls']?.toString() ?? '',
    externalControllerUnix: map['external-controller-unix']?.toString() ?? '',
    externalControllerPipe: map['external-controller-pipe']?.toString() ?? '',
    secret: map['secret']?.toString() ?? '',
    corsAllowOrigins: _asStringList(corsMap['allow-origins']),
    corsAllowPrivateNetwork: _asBool(corsMap['allow-private-network'], false),
    externalUi: map['external-ui']?.toString() ?? '',
    externalUiUrl: map['external-ui-url']?.toString() ?? '',
    externalUiName: map['external-ui-name']?.toString() ?? '',
    externalDohServer: map['external-doh-server']?.toString() ?? '',
    allowExternalExposeConfirmed: preserveExposeConfirmation,
  );

  return FullNetworkDnsConfig(
    dns: dns,
    sniffer: sniffer,
    network: network,
    controller: controller,
    unknownTopLevelKeys: unknownTopLevel,
  );
}

/// Applies [config] onto [baseYaml] losslessly using [YamlEditor], preserving
/// ALL unknown top-level AND nested extension fields (`x-custom`, vendor keys,
/// comments where possible, `proxies`, `proxy-groups`, `rules`, etc.).
String applyFullNetworkDnsConfigToYaml(
  String baseYaml,
  FullNetworkDnsConfig config,
) {
  final source = baseYaml.trim().isEmpty ? 'mode: rule\n' : baseYaml;
  final existingRoot = safeLoadYamlNode(source);
  final existingMap = existingRoot is YamlMap
      ? normalizeYamlValue(existingRoot) as Map<String, dynamic>
      : <String, dynamic>{};
  final editor = YamlEditor(source);

  void setTop(String key, dynamic value) {
    if (value == null) {
      if (existingMap.containsKey(key)) {
        editor.remove([key]);
      }
      return;
    }
    editor.update([key], value);
  }

  // Merge helper preserving unknown nested keys inside a map section.
  Map<String, dynamic> mergedMap(
    String topKey,
    Map<String, dynamic> updates, {
    Set<String> removeIfNull = const {},
  }) {
    final prev = existingMap[topKey] is Map
        ? Map<String, dynamic>.from(existingMap[topKey] as Map)
        : <String, dynamic>{};
    for (final k in removeIfNull) {
      if (!updates.containsKey(k)) {
        prev.remove(k);
      }
    }
    for (final e in updates.entries) {
      prev[e.key] = e.value;
    }
    return prev;
  }

  final n = config.network;
  setTop('ipv6', n.ipv6);
  setTop('allow-lan', n.allowLan);
  setTop('bind-address', n.bindAddress.trim().isEmpty ? '*' : n.bindAddress.trim());
  setTop('mixed-port', n.mixedPort);
  setTop('port', n.httpPort > 0 ? n.httpPort : null);
  setTop('socks-port', n.socksPort > 0 ? n.socksPort : null);
  setTop('redir-port', n.redirPort > 0 ? n.redirPort : null);
  setTop('tproxy-port', n.tproxyPort > 0 ? n.tproxyPort : null);
  setTop('authentication', n.authentication);
  setTop('skip-auth-prefixes', n.skipAuthPrefixes);
  setTop('lan-allowed-ips', n.lanAllowedIps);
  if (n.lanDisallowedIps.isNotEmpty || existingMap.containsKey('lan-disallowed-ips')) {
    setTop('lan-disallowed-ips', n.lanDisallowedIps);
  }
  setTop('tcp-concurrent', n.tcpConcurrent);
  setTop('inbound-tfo', n.inboundTfo);
  setTop('inbound-mptcp', n.inboundMptcp);
  setTop('disable-keep-alive', n.disableKeepAlive);
  setTop('keep-alive-idle', n.keepAliveIdle);
  setTop('keep-alive-interval', n.keepAliveInterval);
  setTop('unified-delay', n.unifiedDelay);
  setTop('find-process-mode', n.findProcessMode);
  setTop('interface-name', n.interfaceName.trim().isNotEmpty ? n.interfaceName.trim() : null);
  setTop('routing-mark', n.routingMark > 0 ? n.routingMark : null);
  setTop('geodata-mode', n.geodataMode);
  setTop('geodata-loader', n.geodataLoader);
  setTop('geosite-matcher', n.geositeMatcher);
  setTop('log-level', n.logLevel);
  setTop('global-ua', n.globalUa.trim().isNotEmpty ? n.globalUa.trim() : null);
  setTop(
    'global-client-fingerprint',
    n.globalClientFingerprint.trim().isNotEmpty
        ? n.globalClientFingerprint.trim()
        : null,
  );
  setTop('etag-support', n.etagSupport);

  // Hosts (preserve existing empty/absent cleanly)
  if (n.hosts.isNotEmpty) {
    final hostsMap = <String, dynamic>{
      for (final e in n.hosts.entries)
        e.key: e.value.length == 1 ? e.value.first : e.value,
    };
    setTop('hosts', hostsMap);
  } else if (existingMap.containsKey('hosts')) {
    editor.remove(['hosts']);
  }

  // Profile (preserve unknown keys under profile)
  setTop(
    'profile',
    mergedMap('profile', {
      'store-selected': n.storeSelected,
      'store-fake-ip': config.dns.storeFakeIp,
    }),
  );

  // clash-for-android (only write when append-system-dns is enabled or already existed)
  if (config.dns.appendSystemDns || existingMap.containsKey('clash-for-android')) {
    setTop(
      'clash-for-android',
      mergedMap('clash-for-android', {
        'append-system-dns': config.dns.appendSystemDns,
      }),
    );
  }

  // DNS block (preserve unknown nested keys under dns)
  final d = config.dns;
  final prevDns = existingMap['dns'] is Map
      ? Map<String, dynamic>.from(existingMap['dns'] as Map)
      : <String, dynamic>{};
  final prevFf = prevDns['fallback-filter'] is Map
      ? Map<String, dynamic>.from(prevDns['fallback-filter'] as Map)
      : <String, dynamic>{};
  final nextFf = <String, dynamic>{
    ...prevFf,
    'geoip': d.fallbackFilter.geoip,
    'geoip-code': d.fallbackFilter.geoipCode.trim().isEmpty
        ? 'CN'
        : d.fallbackFilter.geoipCode.trim().toUpperCase(),
    'geosite': d.fallbackFilter.geosite,
    'ipcidr': d.fallbackFilter.ipcidr,
    'domain': d.fallbackFilter.domain,
  };
  final dnsPolicyMap = <String, dynamic>{
    for (final e in d.nameserverPolicy.entries)
      e.key: e.value.length == 1 ? e.value.first : e.value,
  };
  final proxyPolicyMap = <String, dynamic>{
    for (final e in d.proxyServerNameserverPolicy.entries)
      e.key: e.value.length == 1 ? e.value.first : e.value,
  };
  final nextDns = <String, dynamic>{
    ...prevDns,
    'enable': d.enable,
    if (d.listen.trim().isNotEmpty) 'listen': d.listen.trim(),
    if (d.listenRoutingMark > 0) 'listen-routing-mark': d.listenRoutingMark,
    'ipv6': d.ipv6,
    'ipv6-timeout': d.ipv6Timeout,
    'prefer-h3': d.preferH3,
    'respect-rules': d.respectRules,
    'use-hosts': d.useHosts,
    'use-system-hosts': d.useSystemHosts,
    'cache-algorithm': d.cacheAlgorithm,
    if (d.cacheMaxSize > 0) 'cache-max-size': d.cacheMaxSize,
    'enhanced-mode': d.enhancedMode,
    if (d.fakeIpRange.trim().isNotEmpty) 'fake-ip-range': d.fakeIpRange.trim(),
    if (d.fakeIpRange6.trim().isNotEmpty) 'fake-ip-range6': d.fakeIpRange6.trim(),
    'fake-ip-filter-mode': d.fakeIpFilterMode,
    'fake-ip-filter': d.fakeIpFilter,
    'fake-ip-ttl': d.fakeIpTtl,
    'default-nameserver': d.defaultNameserver,
    'nameserver': d.nameserver,
    'fallback': d.fallback,
    'fallback-lazy-query': d.fallbackLazyQuery,
    'direct-nameserver': d.directNameserver,
    'direct-nameserver-follow-policy': d.directNameserverFollowPolicy,
    'proxy-server-nameserver': d.proxyServerNameserver,
    if (dnsPolicyMap.isNotEmpty) 'nameserver-policy': dnsPolicyMap,
    if (proxyPolicyMap.isNotEmpty) 'proxy-server-nameserver-policy': proxyPolicyMap,
    'fallback-filter': nextFf,
  };
  if (d.listen.trim().isEmpty) nextDns.remove('listen');
  if (d.listenRoutingMark <= 0) nextDns.remove('listen-routing-mark');
  if (d.fakeIpRange6.trim().isEmpty) nextDns.remove('fake-ip-range6');
  if (d.cacheMaxSize <= 0) nextDns.remove('cache-max-size');
  if (dnsPolicyMap.isEmpty) nextDns.remove('nameserver-policy');
  if (proxyPolicyMap.isEmpty) nextDns.remove('proxy-server-nameserver-policy');
  setTop('dns', nextDns);

  // Sniffer block (preserve unknown nested keys)
  final s = config.sniffer;
  final prevSniffer = existingMap['sniffer'] is Map
      ? Map<String, dynamic>.from(existingMap['sniffer'] as Map)
      : <String, dynamic>{};
  final prevSniffMap = prevSniffer['sniff'] is Map
      ? Map<String, dynamic>.from(prevSniffer['sniff'] as Map)
      : <String, dynamic>{};
  Map<String, dynamic> buildProto(String key, SniffProtocolConfig pc) {
    final prevProto = prevSniffMap[key] is Map
        ? Map<String, dynamic>.from(prevSniffMap[key] as Map)
        : <String, dynamic>{};
    prevProto['ports'] = pc.ports;
    if (pc.overrideDestination != null) {
      prevProto['override-destination'] = pc.overrideDestination;
    } else {
      prevProto.remove('override-destination');
    }
    return prevProto;
  }

  final nextSniffer = <String, dynamic>{
    ...prevSniffer,
    'enable': s.enable,
    'override-destination': s.overrideDestination,
    'force-dns-mapping': s.forceDnsMapping,
    'parse-pure-ip': s.parsePureIp,
    'sniff': {
      ...prevSniffMap,
      'HTTP': buildProto('HTTP', s.http),
      'TLS': buildProto('TLS', s.tls),
      'QUIC': buildProto('QUIC', s.quic),
    },
    'force-domain': s.forceDomain,
    'skip-domain': s.skipDomain,
    'skip-src-address': s.skipSrcAddress,
    'skip-dst-address': s.skipDstAddress,
  };
  setTop('sniffer', nextSniffer);

  // TUN block (preserve existing `enable` & unknown nested keys)
  final prevTun = existingMap['tun'] is Map
      ? Map<String, dynamic>.from(existingMap['tun'] as Map)
      : <String, dynamic>{};
  final nextTun = <String, dynamic>{
    ...prevTun,
    'enable': prevTun['enable'] ?? false,
    'device': n.tunDevice,
    'stack': n.tunStack,
    'auto-route': n.tunAutoRoute,
    'strict-route': n.tunStrictRoute,
    'auto-detect-interface': n.tunAutoDetectInterface,
    'mtu': n.tunMtu,
    'dns-hijack': n.tunDnsHijack,
    if (n.tunRouteAddress.isNotEmpty) 'route-address': n.tunRouteAddress,
    if (n.tunRouteExcludeAddress.isNotEmpty)
      'route-exclude-address': n.tunRouteExcludeAddress,
    if (n.tunIncludeInterface.isNotEmpty)
      'include-interface': n.tunIncludeInterface,
    if (n.tunExcludeInterface.isNotEmpty)
      'exclude-interface': n.tunExcludeInterface,
    'udp-timeout': n.tunUdpTimeout,
    if (n.tunIcmpTimeout > 0) 'icmp-timeout': n.tunIcmpTimeout,
    'endpoint-independent-nat': n.tunEndpointIndependentNat,
    'disable-icmp-forwarding': n.tunDisableIcmpForwarding,
    'congestion-controller': n.tunCongestionController,
  };
  if (n.tunRouteAddress.isEmpty) nextTun.remove('route-address');
  if (n.tunRouteExcludeAddress.isEmpty) nextTun.remove('route-exclude-address');
  if (n.tunIncludeInterface.isEmpty) nextTun.remove('include-interface');
  if (n.tunExcludeInterface.isEmpty) nextTun.remove('exclude-interface');
  if (n.tunIcmpTimeout <= 0) nextTun.remove('icmp-timeout');
  setTop('tun', nextTun);

  // External controller
  final c = config.controller;
  setTop('external-controller', c.externalController.trim());
  setTop('secret', c.secret.trim());
  setTop(
    'external-controller-tls',
    c.externalControllerTls.trim().isNotEmpty
        ? c.externalControllerTls.trim()
        : null,
  );
  setTop(
    'external-controller-unix',
    c.externalControllerUnix.trim().isNotEmpty
        ? c.externalControllerUnix.trim()
        : null,
  );
  setTop(
    'external-controller-pipe',
    c.externalControllerPipe.trim().isNotEmpty
        ? c.externalControllerPipe.trim()
        : null,
  );
  if (c.corsAllowOrigins.isNotEmpty ||
      c.corsAllowPrivateNetwork ||
      existingMap.containsKey('external-controller-cors')) {
    setTop(
      'external-controller-cors',
      mergedMap('external-controller-cors', {
        'allow-origins': c.corsAllowOrigins,
        'allow-private-network': c.corsAllowPrivateNetwork,
      }),
    );
  }
  setTop('external-ui', c.externalUi.trim().isNotEmpty ? c.externalUi.trim() : null);
  setTop(
    'external-ui-url',
    c.externalUiUrl.trim().isNotEmpty ? c.externalUiUrl.trim() : null,
  );
  setTop(
    'external-ui-name',
    c.externalUiName.trim().isNotEmpty ? c.externalUiName.trim() : null,
  );
  setTop(
    'external-doh-server',
    c.externalDohServer.trim().isNotEmpty ? c.externalDohServer.trim() : null,
  );

  final out = editor.toString();
  return out.endsWith('\n') ? out : '$out\n';
}
