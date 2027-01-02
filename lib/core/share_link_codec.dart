import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Result of decoding raw text (share links, base64 subscription body, or YAML).
@immutable
class ShareLinkDecodeResult {
  const ShareLinkDecodeResult({
    required this.proxies,
    this.errors = const [],
    this.detectedFormat = 'unknown',
    this.insecureSkippedNodes = const [],
  });

  final List<Map<String, dynamic>> proxies;
  final List<String> errors;
  final String detectedFormat;

  /// Node names whose `allowInsecure`/`insecure` flag was stripped because
  /// `allowInsecure` was `false` (default secure behavior, T4-P1-08).
  final List<String> insecureSkippedNodes;

  bool get hasProxies => proxies.isNotEmpty;
}

/// Pure-Dart safe share-link & Base64 subscription decoder/encoder.
/// Works offline even when the Mihomo core is stopped, and complements the
/// locked `FlClashCore.exe` `shareLink.decode` / `shareLink.encode` IPC calls.
///
/// Privacy rule: error messages never echo raw passwords, UUIDs, or tokens.
class ShareLinkCodec {
  const ShareLinkCodec._();

  static final RegExp _uriSchemeRe = RegExp(
    r'^(ss|ssr|vmess|vless|trojan|hysteria2|hy2|tuic|socks5|socks|http|https)://',
    caseSensitive: false,
  );

  /// Returns true when [text] looks like one or more proxy URIs or a Base64
  /// encoded URI list.
  static bool looksLikeShareLinks(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    final firstLine = trimmed.split(RegExp(r'\r?\n')).first.trim();
    if (_uriSchemeRe.hasMatch(firstLine)) return true;
    final decoded = tryDecodeBase64Text(trimmed);
    if (decoded != null) {
      for (final line in decoded.split(RegExp(r'\r?\n'))) {
        if (_uriSchemeRe.hasMatch(line.trim())) return true;
      }
    }
    return false;
  }

  /// Safely decodes standard or URL-safe Base64 (with or without padding).
  static String? tryDecodeBase64Text(String raw) {
    final compact = raw.replaceAll(RegExp(r'\s+'), '');
    if (compact.length < 8) return null;
    if (!RegExp(r'^[A-Za-z0-9+/=_\-]+$').hasMatch(compact)) return null;
    final normalized = compact.replaceAll('-', '+').replaceAll('_', '/');
    final mod = normalized.length % 4;
    final padded = mod == 0 ? normalized : normalized + ('=' * (4 - mod));
    try {
      final bytes = base64Decode(padded);
      return utf8.decode(bytes, allowMalformed: false);
    } catch (_) {
      return null;
    }
  }

  /// Safely percent-decodes a URI component without crashing on literal `%`.
  static String _safeDecodeComponent(String s) {
    if (!s.contains('%')) return s;
    try {
      return Uri.decodeComponent(s);
    } on ArgumentError {
      return s;
    }
  }

  static ShareLinkDecodeResult decodeText(
    String input, {
    bool allowInsecure = false,
  }) {
    var content = input.trim();
    var format = 'uri-list';
    if (content.isEmpty) {
      return const ShareLinkDecodeResult(proxies: [], errors: ['输入内容为空']);
    }

    if (!_uriSchemeRe.hasMatch(content.split(RegExp(r'\r?\n')).first.trim())) {
      final b64 = tryDecodeBase64Text(content);
      if (b64 != null && b64.contains('://')) {
        content = b64;
        format = 'base64-uri';
      }
    }

    final proxies = <Map<String, dynamic>>[];
    final errors = <String>[];
    final insecureSkipped = <String>[];
    final usedNames = <String>{};

    final lines = const LineSplitter().convert(content);
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      Map<String, dynamic>? decoded;
      var lineRequestedInsecure = false;
      try {
        final res = _decodeLineInternal(line, allowInsecure: allowInsecure);
        decoded = res.proxy;
        lineRequestedInsecure = res.skippedInsecure;
      } catch (_) {
        errors.add('第 ${i + 1} 行分享链接格式异常，已跳过');
        continue;
      }
      if (decoded == null) {
        errors.add('第 ${i + 1} 行无法解析为支持的分享链接');
        continue;
      }
      var name = (decoded['name']?.toString() ?? '').trim();
      if (name.isEmpty) {
        name = '${decoded['type']}-${decoded['server']}:${decoded['port']}';
      }
      var unique = name;
      var seq = 2;
      while (!usedNames.add(unique)) {
        unique = '$name #$seq';
        seq++;
      }
      decoded['name'] = unique;
      if (lineRequestedInsecure) {
        insecureSkipped.add(unique);
      }
      proxies.add(decoded);
    }

    return ShareLinkDecodeResult(
      proxies: proxies,
      errors: errors,
      detectedFormat: format,
      insecureSkippedNodes: insecureSkipped,
    );
  }

  static Map<String, dynamic>? decodeLine(
    String line, {
    bool allowInsecure = false,
  }) =>
      _decodeLineInternal(line, allowInsecure: allowInsecure).proxy;

  static ({Map<String, dynamic>? proxy, bool skippedInsecure})
      _decodeLineInternal(
    String line, {
    bool allowInsecure = false,
  }) {
    final trimmed = line.trim();
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('ss://')) {
      return (proxy: _decodeSs(trimmed), skippedInsecure: false);
    }
    if (lower.startsWith('ssr://')) {
      return (proxy: _decodeSsr(trimmed), skippedInsecure: false);
    }
    if (lower.startsWith('vmess://')) {
      return (proxy: _decodeVmess(trimmed), skippedInsecure: false);
    }
    if (lower.startsWith('vless://')) {
      return (proxy: _decodeVless(trimmed), skippedInsecure: false);
    }
    if (lower.startsWith('trojan://')) {
      return _decodeTrojan(trimmed, allowInsecure: allowInsecure);
    }
    if (lower.startsWith('hysteria2://') || lower.startsWith('hy2://')) {
      return _decodeHysteria2(trimmed, allowInsecure: allowInsecure);
    }
    if (lower.startsWith('tuic://')) {
      return _decodeTuic(trimmed, allowInsecure: allowInsecure);
    }
    if (lower.startsWith('socks5://') || lower.startsWith('socks://')) {
      return (
        proxy: _decodeSocksOrHttp(trimmed, 'socks5'),
        skippedInsecure: false,
      );
    }
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return (
        proxy: _decodeSocksOrHttp(
          trimmed,
          'http',
          tls: lower.startsWith('https://'),
        ),
        skippedInsecure: false,
      );
    }
    return (proxy: null, skippedInsecure: false);
  }

  static Map<String, dynamic>? _decodeSs(String line) {
    final hashIdx = line.indexOf('#');
    final name = hashIdx >= 0
        ? _safeDecodeComponent(line.substring(hashIdx + 1))
        : '';
    final body = hashIdx >= 0 ? line.substring(5, hashIdx) : line.substring(5);
    final qIdx = body.indexOf('?');
    final query = qIdx >= 0 ? Uri.splitQueryString(body.substring(qIdx + 1)) : const <String, String>{};
    final mainPart = qIdx >= 0 ? body.substring(0, qIdx) : body;

    String cipher = '';
    String password = '';
    String server = '';
    int? port;

    if (mainPart.contains('@')) {
      final atIdx = mainPart.lastIndexOf('@');
      final userPart = mainPart.substring(0, atIdx);
      final hostPart = mainPart.substring(atIdx + 1);
      final hp = _parseHostPort(hostPart);
      if (hp == null) return null;
      server = hp.$1;
      port = hp.$2;

      final decodedUser = tryDecodeBase64Text(userPart);
      final cred = decodedUser != null && decodedUser.contains(':')
          ? decodedUser
          : _safeDecodeComponent(userPart);
      final colon = cred.indexOf(':');
      if (colon <= 0) return null;
      cipher = cred.substring(0, colon);
      password = cred.substring(colon + 1);
    } else {
      final decoded = tryDecodeBase64Text(mainPart);
      if (decoded == null || !decoded.contains('@')) return null;
      final atIdx = decoded.lastIndexOf('@');
      final cred = decoded.substring(0, atIdx);
      final hp = _parseHostPort(decoded.substring(atIdx + 1));
      if (hp == null) return null;
      final colon = cred.indexOf(':');
      if (colon <= 0) return null;
      cipher = cred.substring(0, colon);
      password = cred.substring(colon + 1);
      server = hp.$1;
      port = hp.$2;
    }

    final out = <String, dynamic>{
      'name': name.isNotEmpty ? name : 'SS $server:$port',
      'type': 'ss',
      'server': server,
      'port': port,
      'cipher': cipher,
      'password': password,
      'udp': true,
    };
    if (query['uot'] == '1') out['udp-over-tcp'] = true;
    return out;
  }

  static Map<String, dynamic>? _decodeSsr(String line) {
    final decoded = tryDecodeBase64Text(line.substring(6));
    if (decoded == null) return null;
    final splitQ = decoded.split('/?');
    final parts = splitQ.first.split(':');
    if (parts.length < 6) return null;
    final port = int.tryParse(parts[1]);
    if (port == null || port <= 0 || port > 65535) return null;
    final password = tryDecodeBase64Text(parts[5]) ?? parts[5];
    final params = splitQ.length > 1
        ? Uri.splitQueryString(splitQ[1])
        : const <String, String>{};
    final name = params['remarks'] != null
        ? (tryDecodeBase64Text(params['remarks']!) ?? params['remarks']!)
        : 'SSR ${parts[0]}:$port';
    return {
      'name': name,
      'type': 'ssr',
      'server': parts[0],
      'port': port,
      'protocol': parts[2],
      'cipher': parts[3],
      'obfs': parts[4],
      'password': password,
      if (params['obfsparam'] != null && params['obfsparam']!.isNotEmpty)
        'obfs-param': tryDecodeBase64Text(params['obfsparam']!) ?? '',
      if (params['protoparam'] != null && params['protoparam']!.isNotEmpty)
        'protocol-param': tryDecodeBase64Text(params['protoparam']!) ?? '',
    };
  }

  static Map<String, dynamic>? _decodeVmess(String line) {
    final payload = line.substring(8).trim();
    final jsonText = tryDecodeBase64Text(payload);
    if (jsonText != null && jsonText.trim().startsWith('{')) {
      try {
        final obj = jsonDecode(jsonText) as Map<String, dynamic>;
        final server = (obj['add'] ?? '').toString().trim();
        final port = int.tryParse((obj['port'] ?? '').toString());
        final uuid = (obj['id'] ?? '').toString().trim();
        if (server.isEmpty || port == null || uuid.isEmpty) return null;
        final net = (obj['net'] ?? 'tcp').toString();
        final out = <String, dynamic>{
          'name': (obj['ps'] ?? 'VMess $server:$port').toString(),
          'type': 'vmess',
          'server': server,
          'port': port,
          'uuid': uuid,
          'alterId': int.tryParse((obj['aid'] ?? '0').toString()) ?? 0,
          'cipher': (obj['scy'] ?? 'auto').toString(),
          'tls': (obj['tls'] ?? '').toString().toLowerCase() == 'tls',
          if (net.isNotEmpty && net != 'tcp') 'network': net,
          if ((obj['sni'] ?? '').toString().isNotEmpty)
            'servername': obj['sni'].toString(),
        };
        if (net == 'ws') {
          out['ws-opts'] = {
            if ((obj['path'] ?? '').toString().isNotEmpty) 'path': obj['path'],
            if ((obj['host'] ?? '').toString().isNotEmpty)
              'headers': {'Host': obj['host']},
          };
        } else if (net == 'grpc' && (obj['path'] ?? '').toString().isNotEmpty) {
          out['grpc-opts'] = {'grpc-service-name': obj['path']};
        }
        return out;
      } catch (_) {
        return null;
      }
    }
    // URI form fallback
    final uri = Uri.tryParse(line);
    if (uri == null || uri.host.isEmpty || uri.port <= 0 || uri.userInfo.isEmpty) {
      return null;
    }
    final q = uri.queryParameters;
    final out = <String, dynamic>{
      'name': uri.fragment.isNotEmpty ? _safeDecodeComponent(uri.fragment) : 'VMess ${uri.host}:${uri.port}',
      'type': 'vmess',
      'server': uri.host,
      'port': uri.port,
      'uuid': uri.userInfo,
      'alterId': 0,
      'cipher': q['encryption'] ?? 'auto',
      'tls': q['security'] == 'tls',
      if ((q['type'] ?? '') != '' && q['type'] != 'tcp') 'network': q['type'],
      if ((q['sni'] ?? '').isNotEmpty) 'servername': q['sni'],
    };
    return out;
  }

  static Map<String, dynamic>? _decodeVless(String line) {
    final uri = Uri.tryParse(line);
    if (uri == null || uri.host.isEmpty || uri.port <= 0 || uri.userInfo.isEmpty) {
      return null;
    }
    final q = uri.queryParameters;
    final net = q['type'] ?? 'tcp';
    final security = q['security'] ?? 'none';
    final out = <String, dynamic>{
      'name': uri.fragment.isNotEmpty ? _safeDecodeComponent(uri.fragment) : 'VLESS ${uri.host}:${uri.port}',
      'type': 'vless',
      'server': uri.host,
      'port': uri.port,
      'uuid': uri.userInfo,
      'udp': true,
      'tls': security == 'tls' || security == 'reality',
      if ((q['flow'] ?? '').isNotEmpty) 'flow': q['flow'],
      if ((q['sni'] ?? '').isNotEmpty) 'servername': q['sni'],
      if ((q['fp'] ?? '').isNotEmpty) 'client-fingerprint': q['fp'],
      if (net != 'tcp') 'network': net,
    };
    if (security == 'reality') {
      out['reality-opts'] = {
        if ((q['pbk'] ?? '').isNotEmpty) 'public-key': q['pbk'],
        if ((q['sid'] ?? '').isNotEmpty) 'short-id': q['sid'],
      };
    }
    if (net == 'ws') {
      out['ws-opts'] = {
        if ((q['path'] ?? '').isNotEmpty) 'path': q['path'],
        if ((q['host'] ?? '').isNotEmpty) 'headers': {'Host': q['host']},
      };
    } else if (net == 'grpc' && (q['serviceName'] ?? '').isNotEmpty) {
      out['grpc-opts'] = {'grpc-service-name': q['serviceName']};
    }
    return out;
  }

  static ({Map<String, dynamic>? proxy, bool skippedInsecure}) _decodeTrojan(
    String line, {
    bool allowInsecure = false,
  }) {
    final uri = Uri.tryParse(line);
    if (uri == null || uri.host.isEmpty || uri.port <= 0) {
      return (proxy: null, skippedInsecure: false);
    }
    final q = uri.queryParameters;
    final wantsInsecure = q['allowInsecure'] == '1' || q['insecure'] == '1';
    final out = <String, dynamic>{
      'name': uri.fragment.isNotEmpty ? _safeDecodeComponent(uri.fragment) : 'Trojan ${uri.host}:${uri.port}',
      'type': 'trojan',
      'server': uri.host,
      'port': uri.port,
      'password': _safeDecodeComponent(uri.userInfo),
      'udp': true,
      if ((q['sni'] ?? '').isNotEmpty) 'sni': q['sni'],
      if (wantsInsecure && allowInsecure) 'skip-cert-verify': true,
      if ((q['type'] ?? '').isNotEmpty && q['type'] != 'tcp')
        'network': q['type'],
      if ((q['alpn'] ?? '').isNotEmpty) 'alpn': q['alpn']!.split(','),
    };
    return (proxy: out, skippedInsecure: wantsInsecure && !allowInsecure);
  }

  static ({Map<String, dynamic>? proxy, bool skippedInsecure}) _decodeHysteria2(
    String line, {
    bool allowInsecure = false,
  }) {
    final normalized = line.toLowerCase().startsWith('hy2://')
        ? 'hysteria2://${line.substring(6)}'
        : line;
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.host.isEmpty || uri.port <= 0) {
      return (proxy: null, skippedInsecure: false);
    }
    final q = uri.queryParameters;
    final wantsInsecure = q['insecure'] == '1';
    return (
      proxy: {
        'name': uri.fragment.isNotEmpty ? _safeDecodeComponent(uri.fragment) : 'Hy2 ${uri.host}:${uri.port}',
        'type': 'hysteria2',
        'server': uri.host,
        'port': uri.port,
        'password': _safeDecodeComponent(uri.userInfo),
        if ((q['sni'] ?? '').isNotEmpty) 'sni': q['sni'],
        if (wantsInsecure && allowInsecure) 'skip-cert-verify': true,
        if ((q['obfs'] ?? '').isNotEmpty) 'obfs': q['obfs'],
        if ((q['obfs-password'] ?? '').isNotEmpty)
          'obfs-password': q['obfs-password'],
        if ((q['mport'] ?? '').isNotEmpty) 'ports': q['mport'],
      },
      skippedInsecure: wantsInsecure && !allowInsecure,
    );
  }

  static ({Map<String, dynamic>? proxy, bool skippedInsecure}) _decodeTuic(
    String line, {
    bool allowInsecure = false,
  }) {
    final uri = Uri.tryParse(line);
    if (uri == null || uri.host.isEmpty || uri.port <= 0) {
      return (proxy: null, skippedInsecure: false);
    }
    final userParts = uri.userInfo.split(':');
    final q = uri.queryParameters;
    final wantsInsecure = q['allow_insecure'] == '1';
    return (
      proxy: {
        'name': uri.fragment.isNotEmpty ? _safeDecodeComponent(uri.fragment) : 'TUIC ${uri.host}:${uri.port}',
        'type': 'tuic',
        'server': uri.host,
        'port': uri.port,
        'uuid': _safeDecodeComponent(userParts.first),
        if (userParts.length > 1)
          'password': _safeDecodeComponent(userParts.sublist(1).join(':')),
        if ((q['congestion_control'] ?? '').isNotEmpty)
          'congestion-controller': q['congestion_control'],
        if ((q['sni'] ?? '').isNotEmpty) 'sni': q['sni'],
        if ((q['alpn'] ?? '').isNotEmpty) 'alpn': q['alpn']!.split(','),
        if (wantsInsecure && allowInsecure) 'skip-cert-verify': true,
      },
      skippedInsecure: wantsInsecure && !allowInsecure,
    );
  }

  static Map<String, dynamic>? _decodeSocksOrHttp(
    String line,
    String type, {
    bool tls = false,
  }) {
    final uri = Uri.tryParse(line);
    if (uri == null || uri.host.isEmpty || uri.port <= 0) return null;
    final out = <String, dynamic>{
      'name': uri.fragment.isNotEmpty ? _safeDecodeComponent(uri.fragment) : '${type.toUpperCase()} ${uri.host}:${uri.port}',
      'type': type,
      'server': uri.host,
      'port': uri.port,
      if (tls) 'tls': true,
    };
    if (uri.userInfo.isNotEmpty) {
      final colon = uri.userInfo.indexOf(':');
      if (colon >= 0) {
        out['username'] = _safeDecodeComponent(uri.userInfo.substring(0, colon));
        out['password'] = _safeDecodeComponent(uri.userInfo.substring(colon + 1));
      } else {
        out['username'] = _safeDecodeComponent(uri.userInfo);
      }
    }
    return out;
  }

  static (String, int)? _parseHostPort(String hostPort) {
    final clean = hostPort.trim();
    if (clean.startsWith('[')) {
      final endBracket = clean.indexOf(']');
      if (endBracket <= 0) return null;
      final host = clean.substring(1, endBracket);
      final rest = clean.substring(endBracket + 1);
      if (!rest.startsWith(':')) return null;
      final port = int.tryParse(rest.substring(1));
      if (port == null || port <= 0 || port > 65535) return null;
      return (host, port);
    }
    final colon = clean.lastIndexOf(':');
    if (colon <= 0) return null;
    final host = clean.substring(0, colon);
    final port = int.tryParse(clean.substring(colon + 1));
    if (port == null || port <= 0 || port > 65535) return null;
    return (host, port);
  }

  /// Encodes a single proxy map into a share URI (returns empty string for
  /// unsupported types).
  static String encodeProxy(Map<String, dynamic> proxy) {
    final type = (proxy['type'] ?? '').toString().toLowerCase();
    final name = (proxy['name'] ?? '').toString();
    final server = (proxy['server'] ?? '').toString();
    final port = proxy['port']?.toString() ?? '';
    if (server.isEmpty || port.isEmpty) return '';
    final host = server.contains(':') ? '[$server]:$port' : '$server:$port';
    final frag = Uri.encodeComponent(name);

    switch (type) {
      case 'ss':
      case 'shadowsocks':
        final cred = '${proxy['cipher'] ?? ''}:${proxy['password'] ?? ''}';
        final enc = base64Url.encode(utf8.encode(cred)).replaceAll('=', '');
        return 'ss://$enc@$host#$frag';
      case 'vmess':
        final obj = {
          'v': '2',
          'ps': name,
          'add': server,
          'port': port,
          'id': (proxy['uuid'] ?? '').toString(),
          'aid': (proxy['alterId'] ?? 0).toString(),
          'scy': (proxy['cipher'] ?? 'auto').toString(),
          'net': (proxy['network'] ?? 'tcp').toString(),
          'tls': proxy['tls'] == true ? 'tls' : '',
          if (proxy['servername'] != null) 'sni': proxy['servername'].toString(),
        };
        return 'vmess://${base64Encode(utf8.encode(jsonEncode(obj)))}';
      case 'vless':
        final q = <String, String>{
          if (proxy['tls'] == true)
            'security': proxy['reality-opts'] != null ? 'reality' : 'tls',
          if (proxy['network'] != null) 'type': proxy['network'].toString(),
          if (proxy['servername'] != null) 'sni': proxy['servername'].toString(),
          if (proxy['flow'] != null) 'flow': proxy['flow'].toString(),
          if (proxy['client-fingerprint'] != null)
            'fp': proxy['client-fingerprint'].toString(),
        };
        if (proxy['reality-opts'] is Map) {
          final r = proxy['reality-opts'] as Map;
          if (r['public-key'] != null) q['pbk'] = r['public-key'].toString();
          if (r['short-id'] != null) q['sid'] = r['short-id'].toString();
        }
        final qs = q.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&');
        final uuid = Uri.encodeComponent((proxy['uuid'] ?? '').toString());
        return 'vless://$uuid@$host${qs.isNotEmpty ? '?$qs' : ''}#$frag';
      case 'trojan':
        final q = <String, String>{
          if (proxy['sni'] != null) 'sni': proxy['sni'].toString(),
          if (proxy['skip-cert-verify'] == true) 'allowInsecure': '1',
        };
        final qs = q.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&');
        return 'trojan://${Uri.encodeComponent((proxy['password'] ?? '').toString())}@$host${qs.isNotEmpty ? '?$qs' : ''}#$frag';
      case 'hysteria2':
      case 'hy2':
        final q = <String, String>{
          if (proxy['sni'] != null) 'sni': proxy['sni'].toString(),
          if (proxy['skip-cert-verify'] == true) 'insecure': '1',
          if (proxy['obfs'] != null) 'obfs': proxy['obfs'].toString(),
          if (proxy['obfs-password'] != null)
            'obfs-password': proxy['obfs-password'].toString(),
        };
        final qs = q.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&');
        return 'hysteria2://${Uri.encodeComponent((proxy['password'] ?? '').toString())}@$host${qs.isNotEmpty ? '?$qs' : ''}#$frag';
      case 'tuic':
        final uuid = Uri.encodeComponent((proxy['uuid'] ?? '').toString());
        final user = proxy['password'] != null
            ? '$uuid:${Uri.encodeComponent(proxy['password'].toString())}'
            : uuid;
        return 'tuic://$user@$host#$frag';
      case 'socks5':
      case 'http':
        final scheme = type == 'http' && proxy['tls'] == true ? 'https' : type;
        final u = (proxy['username'] ?? '').toString();
        final p = (proxy['password'] ?? '').toString();
        final auth = u.isNotEmpty
            ? '${Uri.encodeComponent(u)}${p.isNotEmpty ? ':${Uri.encodeComponent(p)}' : ''}@'
            : '';
        return '$scheme://$auth$host#$frag';
      default:
        return '';
    }
  }
}
