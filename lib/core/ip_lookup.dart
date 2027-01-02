import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'mihomo_models.dart';

/// Exact port of FlClash v0.9.5's mature public IP lookup sources
/// (`FlClash/lib/common/service_probe.dart` & `IpInfo` parsers in `lib/models/common.dart`).
/// No custom IP lookup server is built or required.
typedef IpSourceParser = IpLookupInfo? Function(
  String sourceUrl,
  String body, {
  int delayMs,
  List<String> chains,
});

const String kBrowserUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

final Map<String, IpSourceParser> kFlClashIpInfoSources = {
  'https://www.cloudflare.com/cdn-cgi/trace': _parseCloudflareTrace,
  'https://api.ip.sb/geoip': _jsonParser(_parseIpSb),
  'https://ipinfo.io/json': _jsonParser(_parseIpInfoIo),
  'https://ipwho.is': _jsonParser(_parseIpWhoIs),
  'https://get.geojs.io/v1/ip/geo.json': _jsonParser(_parseGeoJs),
  'https://api.country.is': _jsonParser(_parseCountryIs),
  'https://api.ipquery.io/?format=json': _jsonParser(_parseIpQuery),
  'https://ident.me/json': _jsonParser(_parseIdentMe),
};

List<String> get kFlClashIpSourceUrls =>
    kFlClashIpInfoSources.keys.toList(growable: false);

IpSourceParser _jsonParser(
  IpLookupInfo? Function(String url, Map<String, dynamic> json, int delayMs, List<String> chains) fn,
) {
  return (String url, String body, {int delayMs = 0, List<String> chains = const []}) {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) return null;
    return fn(url, decoded, delayMs, chains);
  };
}

String _normalizeCc(String raw) {
  final cc = raw.trim().toUpperCase();
  return RegExp(r'^[A-Z]{2}$').hasMatch(cc) ? cc : '';
}

IpLookupInfo? _parseCloudflareTrace(
  String url,
  String body, {
  int delayMs = 0,
  List<String> chains = const [],
}) {
  final fields = <String, String>{};
  for (final line in const LineSplitter().convert(body)) {
    final sep = line.indexOf('=');
    if (sep > 0) {
      fields[line.substring(0, sep).trim()] = line.substring(sep + 1).trim();
    }
  }
  final ip = fields['ip'] ?? '';
  final loc = _normalizeCc(fields['loc'] ?? '');
  if (!isPublicIpAddress(ip)) return null;
  return IpLookupInfo(
    ip: ip,
    countryCode: loc,
    sourceUrl: url,
    city: fields['colo'] ?? '',
    isp: 'Cloudflare Trace',
    delayMs: delayMs,
    chains: chains,
  );
}

IpLookupInfo? _parseIpSb(
  String url,
  Map<String, dynamic> json,
  int delayMs,
  List<String> chains,
) {
  final ip = (json['ip'] as String?)?.trim() ?? '';
  final cc = _normalizeCc((json['country_code'] as String?) ?? '');
  if (!isPublicIpAddress(ip)) return null;
  return IpLookupInfo(
    ip: ip,
    countryCode: cc,
    sourceUrl: url,
    city: (json['city'] as String?) ?? (json['region'] as String?) ?? '',
    isp: (json['organization'] as String?) ?? (json['isp'] as String?) ?? '',
    delayMs: delayMs,
    chains: chains,
  );
}

IpLookupInfo? _parseIpInfoIo(
  String url,
  Map<String, dynamic> json,
  int delayMs,
  List<String> chains,
) {
  final ip = (json['ip'] as String?)?.trim() ?? '';
  final cc = _normalizeCc((json['country'] as String?) ?? '');
  if (!isPublicIpAddress(ip)) return null;
  return IpLookupInfo(
    ip: ip,
    countryCode: cc,
    sourceUrl: url,
    city: (json['city'] as String?) ?? '',
    isp: (json['org'] as String?) ?? '',
    delayMs: delayMs,
    chains: chains,
  );
}

IpLookupInfo? _parseIpWhoIs(
  String url,
  Map<String, dynamic> json,
  int delayMs,
  List<String> chains,
) {
  final ip = (json['ip'] as String?)?.trim() ?? '';
  final cc = _normalizeCc((json['country_code'] as String?) ?? '');
  if (!isPublicIpAddress(ip)) return null;
  final conn = json['connection'];
  final isp = conn is Map<String, dynamic>
      ? (conn['org'] as String?) ?? (conn['isp'] as String?) ?? ''
      : '';
  return IpLookupInfo(
    ip: ip,
    countryCode: cc,
    sourceUrl: url,
    city: (json['city'] as String?) ?? '',
    isp: isp,
    delayMs: delayMs,
    chains: chains,
  );
}

IpLookupInfo? _parseGeoJs(
  String url,
  Map<String, dynamic> json,
  int delayMs,
  List<String> chains,
) {
  final ip = (json['ip'] as String?)?.trim() ?? '';
  final cc = _normalizeCc((json['country_code'] as String?) ?? '');
  if (!isPublicIpAddress(ip)) return null;
  return IpLookupInfo(
    ip: ip,
    countryCode: cc,
    sourceUrl: url,
    city: (json['city'] as String?) ?? '',
    isp: (json['organization_name'] as String?) ??
        (json['organization'] as String?) ??
        '',
    delayMs: delayMs,
    chains: chains,
  );
}

IpLookupInfo? _parseCountryIs(
  String url,
  Map<String, dynamic> json,
  int delayMs,
  List<String> chains,
) {
  final ip = (json['ip'] as String?)?.trim() ?? '';
  final cc = _normalizeCc((json['country'] as String?) ?? '');
  if (!isPublicIpAddress(ip)) return null;
  return IpLookupInfo(
    ip: ip,
    countryCode: cc,
    sourceUrl: url,
    delayMs: delayMs,
    chains: chains,
  );
}

IpLookupInfo? _parseIpQuery(
  String url,
  Map<String, dynamic> json,
  int delayMs,
  List<String> chains,
) {
  final ip = (json['ip'] as String?)?.trim() ?? '';
  final location = json['location'];
  final ispMap = json['isp'];
  final cc = location is Map<String, dynamic>
      ? _normalizeCc((location['country_code'] as String?) ?? '')
      : '';
  if (!isPublicIpAddress(ip)) return null;
  return IpLookupInfo(
    ip: ip,
    countryCode: cc,
    sourceUrl: url,
    city: location is Map<String, dynamic>
        ? (location['city'] as String?) ?? ''
        : '',
    isp: ispMap is Map<String, dynamic> ? (ispMap['isp'] as String?) ?? '' : '',
    delayMs: delayMs,
    chains: chains,
  );
}

IpLookupInfo? _parseIdentMe(
  String url,
  Map<String, dynamic> json,
  int delayMs,
  List<String> chains,
) {
  final ip = (json['ip'] as String?)?.trim() ?? '';
  final cc = _normalizeCc((json['cc'] as String?) ?? '');
  if (!isPublicIpAddress(ip)) return null;
  return IpLookupInfo(
    ip: ip,
    countryCode: cc,
    sourceUrl: url,
    city: (json['city'] as String?) ?? '',
    isp: (json['aso'] as String?) ?? '',
    delayMs: delayMs,
    chains: chains,
  );
}

/// Parses a raw core `probe.outboundIp` response without guessing or fabricating.
IpLookupInfo? parseCoreOutboundIpResponse(CoreOutboundIpResponse response) {
  if (response.hasError || response.body.trim().isEmpty) return null;
  final parser = kFlClashIpInfoSources[response.url];
  if (parser == null) return null;
  try {
    return parser(
      response.url,
      response.body,
      delayMs: response.delayMs,
      chains: response.chains,
    );
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}

/// Rejects private, loopback, link-local, unspecified, fake-IP, reserved,
/// documentation, IPv4-mapped non-public, and RFC 6598 CGNAT addresses.
bool isPublicIpAddress(String raw) {
  final addr = InternetAddress.tryParse(raw.trim());
  if (addr == null) return false;
  if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return false;
  final bytes = addr.rawAddress;
  if (addr.type == InternetAddressType.IPv4 && bytes.length == 4) {
    final b0 = bytes[0];
    final b1 = bytes[1];
    final b2 = bytes[2];
    if (b0 == 0 || b0 == 10 || b0 == 127) return false;
    if (b0 == 169 && b1 == 254) return false;
    if (b0 == 172 && b1 >= 16 && b1 <= 31) return false;
    if (b0 == 192 && b1 == 168) return false;
    if (b0 == 100 && b1 >= 64 && b1 <= 127) return false; // RFC 6598 CGNAT
    if (b0 == 192 && b1 == 0 && b2 == 0) return false; // IETF protocol assignments
    if (b0 == 192 && b1 == 0 && b2 == 2) return false; // TEST-NET-1
    if (b0 == 192 && b1 == 88 && b2 == 99) return false; // RFC 6890 192.88.99.0/24 (6to4 relay)
    if (b0 == 198 && (b1 == 18 || b1 == 19)) return false; // Benchmarking / Mihomo fake-IP
    if (b0 == 198 && b1 == 51 && b2 == 100) return false; // TEST-NET-2
    if (b0 == 203 && b1 == 0 && b2 == 113) return false; // TEST-NET-3
    if (b0 >= 240) return false; // Reserved / broadcast (240.0.0.0/4)
    return true;
  }
  if (addr.type == InternetAddressType.IPv6 && bytes.length == 16) {
    final allZero = bytes.every((b) => b == 0);
    if (allZero) return false;
    // Unwrap IPv4-mapped IPv6 (::ffff:0:0/96) and validate as IPv4.
    final isV4Mapped =
        bytes.sublist(0, 10).every((b) => b == 0) &&
        bytes[10] == 0xFF &&
        bytes[11] == 0xFF;
    if (isV4Mapped) {
      final v4 = '${bytes[12]}.${bytes[13]}.${bytes[14]}.${bytes[15]}';
      return isPublicIpAddress(v4);
    }
    // Discard-only prefix 100::/64
    if (bytes[0] == 0x01 &&
        bytes[1] == 0x00 &&
        bytes.sublist(2, 8).every((b) => b == 0)) {
      return false;
    }
    // NAT64 well-known prefix 64:ff9b::/96 (RFC 6052 / RFC 6890)
    if (bytes[0] == 0x00 &&
        bytes[1] == 0x64 &&
        bytes[2] == 0xFF &&
        bytes[3] == 0x9B &&
        bytes.sublist(4, 12).every((b) => b == 0)) {
      return false;
    }
    // Teredo prefix 2001::/32 (RFC 4380 / RFC 6890)
    if (bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x00 &&
        bytes[3] == 0x00) {
      return false;
    }
    // Benchmarking prefix 2001:2::/48 (RFC 5180 / RFC 6890)
    if (bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x00 &&
        bytes[3] == 0x02 &&
        bytes[4] == 0x00 &&
        bytes[5] == 0x00) {
      return false;
    }
    // ORCHID 2001:10::/28 & ORCHIDv2 2001:20::/28 (RFC 6890 / RFC 7343)
    if (bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x00 &&
        ((bytes[3] & 0xF0) == 0x10 || (bytes[3] & 0xF0) == 0x20)) {
      return false;
    }
    // Documentation prefix 2001:db8::/32
    if (bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x0D &&
        bytes[3] == 0xB8) {
      return false;
    }
    // Deprecated site-local fec0::/10 (RFC 3879 / RFC 6890)
    if (bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0) return false;
    // fc00::/7 ULA
    if ((bytes[0] & 0xFE) == 0xFC) return false;
    // fe80::/10 link-local
    if (bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80) return false;
    return true;
  }
  return false;
}

/// Performs a staggered concurrent direct HTTP probe using the exact same
/// FlClash v0.9.5 public IP sources (used when the core is NOT running so the
/// app can still detect the current normal network exit on first launch).
Future<IpProbeOutcome> probeDirectHttpExit({
  Duration timeout = const Duration(seconds: 6),
  List<String>? sources,
  bool Function()? isCancelled,
}) async {
  final urls = sources ?? kFlClashIpSourceUrls;
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..idleTimeout = const Duration(seconds: 2)
    ..userAgent = kBrowserUserAgent
    // Never inherit system proxy blindly for explicit direct exit detection?
    // Actually when core is stopped, `findProxy` follows normal OS network path
    // so the user sees their true current normal network exit!
    ;

  final deadline = DateTime.now().add(timeout);
  final completer = Completer<IpProbeOutcome>();
  final activeRequests = <HttpClientRequest>[];
  var nextIndex = 0;
  var inFlight = 0;
  var sawNetworkError = false;
  var sawTimeout = false;
  var lastError = '';
  Timer? staggerTimer;
  Timer? deadlineTimer;

  void finish(IpProbeOutcome outcome) {
    if (completer.isCompleted) return;
    staggerTimer?.cancel();
    deadlineTimer?.cancel();
    for (final req in activeRequests) {
      try {
        req.abort();
      } catch (_) {}
    }
    client.close(force: true);
    completer.complete(outcome);
  }

  void launchNext() {
    if (completer.isCompleted) return;
    if (isCancelled?.call() == true) {
      finish(
        const IpProbeOutcome(
          kind: IpProbeOutcomeKind.failed,
          errorDetail: 'cancelled',
        ),
      );
      return;
    }
    if (nextIndex >= urls.length || inFlight >= 3) return;
    final url = urls[nextIndex++];
    inFlight++;
    final sw = Stopwatch()..start();
    () async {
      try {
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          sawTimeout = true;
          return;
        }
        final req = await client.getUrl(Uri.parse(url)).timeout(remaining);
        activeRequests.add(req);
        req.headers.set(HttpHeaders.userAgentHeader, kBrowserUserAgent);
        final res = await req.close().timeout(remaining);
        if (res.statusCode != HttpStatus.ok) {
          lastError = 'HTTP ${res.statusCode}';
          return;
        }
        final bytes = <int>[];
        var overflow = false;
        await for (final chunk
            in res.timeout(deadline.difference(DateTime.now()))) {
          if (bytes.length + chunk.length > 8192) {
            overflow = true;
            try {
              req.abort();
            } catch (_) {}
            break;
          }
          bytes.addAll(chunk);
        }
        if (overflow) return;
        final body = utf8.decode(bytes, allowMalformed: true);
        final parser = kFlClashIpInfoSources[url];
        if (parser == null) return;
        final parsed = parser(
          url,
          body,
          delayMs: sw.elapsedMilliseconds,
          chains: const ['DIRECT'],
        );
        if (parsed != null && !completer.isCompleted) {
          finish(
            IpProbeOutcome(
              kind: parsed.hasValidRegion
                  ? IpProbeOutcomeKind.verified
                  : IpProbeOutcomeKind.unknownRegion,
              info: parsed,
            ),
          );
        }
      } on TimeoutException catch (e) {
        sawTimeout = true;
        lastError = e.message ?? '请求超时';
      } on SocketException catch (e) {
        sawNetworkError = true;
        lastError = e.message;
      } catch (e) {
        lastError = e.toString();
      } finally {
        inFlight--;
        if (!completer.isCompleted) {
          if (nextIndex < urls.length) {
            launchNext();
          } else if (inFlight == 0) {
            if (sawTimeout && !sawNetworkError) {
              finish(
                IpProbeOutcome(
                  kind: IpProbeOutcomeKind.timeout,
                  errorDetail: lastError.isEmpty ? '检测超时' : lastError,
                ),
              );
            } else if (sawNetworkError) {
              final offline = await _looksOffline();
              finish(
                IpProbeOutcome(
                  kind: offline
                      ? IpProbeOutcomeKind.offline
                      : IpProbeOutcomeKind.failed,
                  errorDetail: lastError.isEmpty ? '网络连接失败' : lastError,
                ),
              );
            } else {
              finish(
                IpProbeOutcome(
                  kind: IpProbeOutcomeKind.failed,
                  errorDetail: lastError.isEmpty ? '未获取到有效公网 IP' : lastError,
                ),
              );
            }
          }
        }
      }
    }();
  }

  deadlineTimer = Timer(timeout, () {
    if (!completer.isCompleted) {
      finish(
        IpProbeOutcome(
          kind: IpProbeOutcomeKind.timeout,
          errorDetail: '出口检测超时（${timeout.inSeconds}s）',
        ),
      );
    }
  });

  launchNext();
  staggerTimer = Timer.periodic(const Duration(milliseconds: 700), (_) {
    launchNext();
  });

  return completer.future;
}

Future<bool> _looksOffline() async {
  try {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      type: InternetAddressType.any,
    );
    return interfaces.every((iface) => iface.addresses.isEmpty);
  } catch (_) {
    return false;
  }
}
