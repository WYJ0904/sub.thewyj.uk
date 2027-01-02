import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'network_dns_models.dart';

/// Standard DNS record types supported by the diagnostic query tool.
enum DnsQueryType {
  a('A', 1),
  aaaa('AAAA', 28),
  cname('CNAME', 5),
  mx('MX', 15),
  txt('TXT', 16);

  const DnsQueryType(this.label, this.code);
  final String label;
  final int code;
}

/// Real DNS answer record decoded from an RFC 1035 wire response.
@immutable
class DnsAnswerRecord {
  const DnsAnswerRecord({
    required this.name,
    required this.type,
    required this.ttl,
    required this.data,
  });

  final String name;
  final String type;
  final int ttl;
  final String data;
}

/// Real diagnostic result from querying an actual DNS server over
/// UDP, TCP, DoT (TLS), or DoH (HTTPS).
@immutable
class DnsDiagnosticResult {
  const DnsDiagnosticResult({
    required this.success,
    required this.domain,
    required this.queryType,
    required this.server,
    required this.protocol,
    required this.elapsedMs,
    this.rcode = 0,
    this.rcodeName = 'NOERROR',
    this.answers = const [],
    this.error = '',
    this.note = '',
    required this.at,
  });

  final bool success;
  final String domain;
  final DnsQueryType queryType;
  final String server;
  final DnsServerProtocol protocol;
  final int elapsedMs;
  final int rcode;
  final String rcodeName;
  final List<DnsAnswerRecord> answers;
  final String error;
  final String note;
  final DateTime at;
}

/// Real-time DNS query record streamed by Mihomo core (`DnsMessage` event).
@immutable
class CoreDnsQueryEntry {
  const CoreDnsQueryEntry({
    required this.at,
    required this.domain,
    required this.qtype,
    required this.initiator,
    required this.answers,
    required this.elapsedMs,
    required this.rcode,
    this.source = '',
  });

  final DateTime at;
  final String domain;
  final String qtype;
  final String initiator;
  final List<String> answers;
  final int elapsedMs;
  final String rcode;
  final String source;

  factory CoreDnsQueryEntry.fromCoreEvent(Map<String, dynamic> data) {
    final answersRaw = data['answers'] ?? data['Answers'] ?? data['answer'];
    final answers = <String>[];
    if (answersRaw is List) {
      for (final a in answersRaw) {
        if (a is Map) {
          final v = a['data'] ?? a['Data'] ?? a['value'] ?? a.toString();
          answers.add(v.toString());
        } else {
          answers.add(a.toString());
        }
      }
    }
    final question = data['question'] is Map
        ? Map<String, dynamic>.from(data['question'] as Map)
        : (data['Question'] is Map
            ? Map<String, dynamic>.from(data['Question'] as Map)
            : const <String, dynamic>{});
    final name = (data['name'] ??
            data['host'] ??
            data['domain'] ??
            question['name'] ??
            question['Name'] ??
            '')
        .toString();
    final qtype = (data['qtype'] ??
            data['type'] ??
            question['qtype'] ??
            question['Qtype'] ??
            'A')
        .toString();
    final elapsedRaw = data['duration'] ?? data['elapsed'] ?? data['latency'] ?? 0;
    final elapsedMs = elapsedRaw is num ? elapsedRaw.toInt() : 0;
    final rcode = (data['rcode'] ?? data['status'] ?? 'NOERROR').toString();
    final initiator = (data['initiator'] ?? data['Initiator'] ?? '').toString();
    final source = (data['source'] ?? data['server'] ?? '').toString();
    return CoreDnsQueryEntry(
      at: DateTime.now(),
      domain: name,
      qtype: qtype,
      initiator: initiator,
      answers: answers,
      elapsedMs: elapsedMs,
      rcode: rcode,
      source: source,
    );
  }
}

/// Pure-Dart RFC 1035 / RFC 7858 / RFC 8484 DNS wire encoder & decoder.
class DnsWireCodec {
  static Uint8List encodeQuery({
    required String domain,
    required DnsQueryType type,
    int? transactionId,
  }) {
    final txId = transactionId ?? math.Random.secure().nextInt(0x10000);
    final builder = BytesBuilder(copy: false);

    // Header (12 bytes): ID, Flags(RD=1), QDCOUNT=1, AN=0, NS=0, AR=0
    builder.add([
      (txId >> 8) & 0xFF,
      txId & 0xFF,
      0x01, 0x00,
      0x00, 0x01,
      0x00, 0x00,
      0x00, 0x00,
      0x00, 0x00,
    ]);

    final normalized = domain.trim().replaceAll(RegExp(r'\.+$'), '');
    if (normalized.isEmpty) {
      throw const FormatException('域名不能为空');
    }
    for (final label in normalized.split('.')) {
      final bytes = utf8.encode(label);
      if (bytes.isEmpty || bytes.length > 63) {
        throw FormatException('域名标签长度非法：$label');
      }
      builder.addByte(bytes.length);
      builder.add(bytes);
    }
    builder.addByte(0x00); // root terminator
    builder.add([(type.code >> 8) & 0xFF, type.code & 0xFF]); // QTYPE
    builder.add([0x00, 0x01]); // QCLASS = IN
    return builder.toBytes();
  }

  static ({int id, int rcode, String rcodeName, List<DnsAnswerRecord> answers})
      decodeResponse(Uint8List packet) {
    if (packet.length < 12) {
      throw const FormatException('DNS 响应报文长度不足 12 字节');
    }
    final bd = ByteData.sublistView(packet);
    final id = bd.getUint16(0);
    final flags = bd.getUint16(2);
    final rcode = flags & 0x0F;
    final qdCount = bd.getUint16(4);
    final anCount = bd.getUint16(6);

    var offset = 12;
    for (var i = 0; i < qdCount; i++) {
      final (_, nextOffset) = _readName(packet, offset);
      offset = nextOffset + 4; // QTYPE + QCLASS
      if (offset > packet.length) {
        throw const FormatException('DNS Question 区越界');
      }
    }

    final answers = <DnsAnswerRecord>[];
    for (var i = 0; i < anCount; i++) {
      if (offset >= packet.length) break;
      final (name, afterName) = _readName(packet, offset);
      if (afterName + 10 > packet.length) break;
      final type = bd.getUint16(afterName);
      final ttl = bd.getUint32(afterName + 4);
      final rdLen = bd.getUint16(afterName + 8);
      final rdStart = afterName + 10;
      if (rdStart + rdLen > packet.length) break;

      final data = _decodeRdata(packet, type, rdStart, rdLen);
      answers.add(
        DnsAnswerRecord(
          name: name,
          type: _typeName(type),
          ttl: ttl,
          data: data,
        ),
      );
      offset = rdStart + rdLen;
    }

    return (
      id: id,
      rcode: rcode,
      rcodeName: rcodeLabel(rcode),
      answers: answers,
    );
  }

  static (String, int) _readName(Uint8List packet, int startOffset) {
    final labels = <String>[];
    var offset = startOffset;
    var endOffset = -1;
    var jumps = 0;

    while (offset < packet.length) {
      final len = packet[offset];
      if (len == 0) {
        if (endOffset == -1) endOffset = offset + 1;
        break;
      }
      if ((len & 0xC0) == 0xC0) {
        if (offset + 1 >= packet.length) {
          throw const FormatException('DNS 压缩指针越界');
        }
        final ptr = ((len & 0x3F) << 8) | packet[offset + 1];
        if (endOffset == -1) endOffset = offset + 2;
        offset = ptr;
        if (++jumps > 20) {
          throw const FormatException('DNS 压缩指针存在环路');
        }
        continue;
      }
      offset++;
      if (offset + len > packet.length) {
        throw const FormatException('DNS 标签越界');
      }
      labels.add(utf8.decode(packet.sublist(offset, offset + len), allowMalformed: true));
      offset += len;
    }
    return (labels.join('.'), endOffset == -1 ? offset : endOffset);
  }

  static String _decodeRdata(
    Uint8List packet,
    int type,
    int start,
    int len,
  ) {
    if (type == 1 && len == 4) {
      return '${packet[start]}.${packet[start + 1]}.${packet[start + 2]}.${packet[start + 3]}';
    }
    if (type == 28 && len == 16) {
      final groups = <String>[];
      for (var i = 0; i < 16; i += 2) {
        final v = (packet[start + i] << 8) | packet[start + i + 1];
        groups.add(v.toRadixString(16));
      }
      return InternetAddress(groups.join(':')).address;
    }
    if (type == 5 || type == 2 || type == 12) {
      final (name, _) = _readName(packet, start);
      return name;
    }
    if (type == 15 && len >= 3) {
      final pref = (packet[start] << 8) | packet[start + 1];
      final (exch, _) = _readName(packet, start + 2);
      return '$pref $exch';
    }
    if (type == 16) {
      final parts = <String>[];
      var pos = start;
      final end = start + len;
      while (pos < end) {
        final segLen = packet[pos++];
        if (pos + segLen > end) break;
        parts.add(utf8.decode(packet.sublist(pos, pos + segLen), allowMalformed: true));
        pos += segLen;
      }
      return parts.join();
    }
    return packet
        .sublist(start, start + len)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static String _typeName(int type) => switch (type) {
    1 => 'A',
    2 => 'NS',
    5 => 'CNAME',
    12 => 'PTR',
    15 => 'MX',
    16 => 'TXT',
    28 => 'AAAA',
    _ => 'TYPE$type',
  };

  static String rcodeLabel(int rcode) => switch (rcode) {
    0 => 'NOERROR',
    1 => 'FORMERR',
    2 => 'SERVFAIL',
    3 => 'NXDOMAIN',
    4 => 'NOTIMP',
    5 => 'REFUSED',
    _ => 'RCODE($rcode)',
  };
}

/// Real DNS query & diagnostics runner. Never fabricates results.
class DnsDiagnosticsService {
  static Future<DnsDiagnosticResult> query({
    required String domain,
    required String server,
    DnsQueryType type = DnsQueryType.a,
    Duration timeout = const Duration(seconds: 5),
    String? fallbackLocalMihomoDnsListen,
  }) async {
    final cleanDomain = domain.trim();
    final cleanServer = server.trim();
    final baseServer = cleanServer.split('#').first.trim();
    final proto = classifyDnsServerProtocol(baseServer);
    final sw = Stopwatch()..start();

    try {
      final queryBytes = DnsWireCodec.encodeQuery(domain: cleanDomain, type: type);

      Uint8List responseBytes;
      String note = '';

      switch (proto) {
        case DnsServerProtocol.udp:
          final (host, port) = _parseHostPort(
            baseServer.replaceFirst(RegExp(r'^udp://', caseSensitive: false), ''),
            53,
          );
          responseBytes = await _sendUdp(host, port, queryBytes, timeout);
          break;
        case DnsServerProtocol.tcp:
          final (host, port) = _parseHostPort(
            baseServer.replaceFirst(RegExp(r'^tcp://', caseSensitive: false), ''),
            53,
          );
          responseBytes = await _sendTcp(host, port, queryBytes, timeout);
          break;
        case DnsServerProtocol.dot:
          final (host, port) = _parseHostPort(
            baseServer.replaceFirst(RegExp(r'^tls://', caseSensitive: false), ''),
            853,
          );
          responseBytes = await _sendDot(host, port, queryBytes, timeout);
          break;
        case DnsServerProtocol.doh:
          responseBytes = await _sendDoh(baseServer, queryBytes, timeout);
          break;
        case DnsServerProtocol.doq:
        case DnsServerProtocol.doh3:
          // Dart stdlib does not ship a raw QUIC transport; never fake DoQ probes.
          if (fallbackLocalMihomoDnsListen != null &&
              fallbackLocalMihomoDnsListen.trim().isNotEmpty) {
            final (host, port) = _parseHostPort(fallbackLocalMihomoDnsListen, 53);
            responseBytes = await _sendUdp(host, port, queryBytes, timeout);
            note = '已通过运行中 Mihomo 本地 DNS 监听器 ($fallbackLocalMihomoDnsListen) 发起真实查询（Dart 原生不含 QUIC 直连）';
          } else {
            sw.stop();
            return DnsDiagnosticResult(
              success: false,
              domain: cleanDomain,
              queryType: type,
              server: cleanServer,
              protocol: proto,
              elapsedMs: sw.elapsedMilliseconds,
              error: 'Dart 直连诊断暂不支持原始 QUIC (${proto.label}) 握手；请配置并启用 Mihomo DNS 监听地址后通过内核实测',
              at: DateTime.now(),
            );
          }
          break;
        case DnsServerProtocol.system:
          final addrs = await InternetAddress.lookup(
            cleanDomain,
            type: type == DnsQueryType.aaaa
                ? InternetAddressType.IPv6
                : InternetAddressType.IPv4,
          ).timeout(timeout);
          sw.stop();
          return DnsDiagnosticResult(
            success: true,
            domain: cleanDomain,
            queryType: type,
            server: 'system',
            protocol: proto,
            elapsedMs: sw.elapsedMilliseconds,
            answers: [
              for (final a in addrs)
                DnsAnswerRecord(
                  name: cleanDomain,
                  type: a.type == InternetAddressType.IPv6 ? 'AAAA' : 'A',
                  ttl: 0,
                  data: a.address,
                ),
            ],
            note: '系统解析器查询结果（OS 不返回 TTL）',
            at: DateTime.now(),
          );
        case DnsServerProtocol.dhcp:
        case DnsServerProtocol.rcode:
        case DnsServerProtocol.unknown:
          sw.stop();
          return DnsDiagnosticResult(
            success: false,
            domain: cleanDomain,
            queryType: type,
            server: cleanServer,
            protocol: proto,
            elapsedMs: sw.elapsedMilliseconds,
            error: '该服务器类型 (${proto.label}) 不支持直连主动查询',
            at: DateTime.now(),
          );
      }

      final decoded = DnsWireCodec.decodeResponse(responseBytes);
      if (queryBytes.length >= 2) {
        final expectedTxId = (queryBytes[0] << 8) | queryBytes[1];
        if (decoded.id != expectedTxId) {
          throw const FormatException('DNS 响应事务 ID 不匹配，已拒绝');
        }
      }
      sw.stop();
      return DnsDiagnosticResult(
        success: decoded.rcode == 0,
        domain: cleanDomain,
        queryType: type,
        server: cleanServer,
        protocol: proto,
        elapsedMs: sw.elapsedMilliseconds,
        rcode: decoded.rcode,
        rcodeName: decoded.rcodeName,
        answers: decoded.answers,
        error: decoded.rcode == 0 ? '' : 'DNS 返回 ${decoded.rcodeName}',
        note: note,
        at: DateTime.now(),
      );
    } on TimeoutException {
      sw.stop();
      return DnsDiagnosticResult(
        success: false,
        domain: cleanDomain,
        queryType: type,
        server: cleanServer,
        protocol: proto,
        elapsedMs: sw.elapsedMilliseconds,
        error: 'DNS 查询超时（>${timeout.inSeconds}s）',
        at: DateTime.now(),
      );
    } catch (e) {
      sw.stop();
      return DnsDiagnosticResult(
        success: false,
        domain: cleanDomain,
        queryType: type,
        server: cleanServer,
        protocol: proto,
        elapsedMs: sw.elapsedMilliseconds,
        error: e.toString(),
        at: DateTime.now(),
      );
    }
  }

  static (String, int) _parseHostPort(String raw, int defaultPort) {
    final s = raw.trim();
    if (s.startsWith('[')) {
      final end = s.indexOf(']');
      final host = s.substring(1, end);
      final rest = s.substring(end + 1);
      final port = rest.startsWith(':')
          ? (int.tryParse(rest.substring(1)) ?? defaultPort)
          : defaultPort;
      return (host, port);
    }
    final colonCount = ':'.allMatches(s).length;
    if (colonCount > 1) return (s, defaultPort);
    if (colonCount == 1) {
      final parts = s.split(':');
      return (parts[0], int.tryParse(parts[1]) ?? defaultPort);
    }
    return (s, defaultPort);
  }

  static Future<Uint8List> _sendUdp(
    String host,
    int port,
    Uint8List query,
    Duration timeout,
  ) async {
    final target = await _resolveAddress(host, timeout);
    final socket = await RawDatagramSocket.bind(
      target.type == InternetAddressType.IPv6
          ? InternetAddress.anyIPv6
          : InternetAddress.anyIPv4,
      0,
    );
    final completer = Completer<Uint8List>();
    late StreamSubscription<RawSocketEvent> sub;
    sub = socket.listen((event) {
      if (event == RawSocketEvent.read) {
        final dg = socket.receive();
        if (dg == null || completer.isCompleted) return;
        // Verify source matches queried DNS server raw IP bytes, port, QR bit, and txId.
        if (dg.port != port) return;
        final srcBytes = dg.address.rawAddress;
        final dstBytes = target.rawAddress;
        if (srcBytes.length != dstBytes.length) return;
        for (var i = 0; i < srcBytes.length; i++) {
          if (srcBytes[i] != dstBytes[i]) return;
        }
        if (dg.data.length < 12 || (dg.data[2] & 0x80) == 0) return;
        if (query.length >= 2 &&
            (dg.data[0] != query[0] || dg.data[1] != query[1])) {
          return;
        }
        completer.complete(dg.data);
      }
    });
    try {
      socket.send(query, target, port);
      return await completer.future.timeout(timeout);
    } finally {
      await sub.cancel();
      socket.close();
    }
  }

  static Future<Uint8List> _sendTcp(
    String host,
    int port,
    Uint8List query,
    Duration timeout,
  ) async {
    final socket = await Socket.connect(host, port, timeout: timeout);
    try {
      return await _exchangeLengthPrefixed(socket, query, timeout);
    } finally {
      socket.destroy();
    }
  }

  static Future<Uint8List> _sendDot(
    String host,
    int port,
    Uint8List query,
    Duration timeout,
  ) async {
    final socket = await SecureSocket.connect(host, port, timeout: timeout);
    try {
      return await _exchangeLengthPrefixed(socket, query, timeout);
    } finally {
      socket.destroy();
    }
  }

  static Future<Uint8List> _exchangeLengthPrefixed(
    Socket socket,
    Uint8List query,
    Duration timeout,
  ) async {
    final frame = Uint8List(query.length + 2);
    frame[0] = (query.length >> 8) & 0xFF;
    frame[1] = query.length & 0xFF;
    frame.setRange(2, frame.length, query);
    socket.add(frame);
    await socket.flush();

    final buffer = BytesBuilder(copy: false);
    final completer = Completer<Uint8List>();
    int? expected;
    final sub = socket.listen(
      (chunk) {
        buffer.add(chunk);
        final all = buffer.toBytes();
        if (expected == null && all.length >= 2) {
          expected = (all[0] << 8) | all[1];
        }
        if (expected != null && all.length >= expected! + 2 && !completer.isCompleted) {
          completer.complete(Uint8List.sublistView(all, 2, 2 + expected!));
        }
      },
      onError: (Object e) {
        if (!completer.isCompleted) completer.completeError(e);
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.completeError(const SocketException('DNS TCP 连接提前关闭'));
        }
      },
    );
    try {
      return await completer.future.timeout(timeout);
    } finally {
      await sub.cancel();
    }
  }

  static Future<Uint8List> _sendDoh(
    String url,
    Uint8List query,
    Duration timeout,
  ) async {
    const maxDohResponseBytes = 65536;
    final deadline = DateTime.now().add(timeout);
    Duration remaining() {
      final rem = deadline.difference(DateTime.now());
      return rem.isNegative ? Duration.zero : rem;
    }

    final client = HttpClient()..connectionTimeout = timeout;
    HttpClientRequest? req;
    try {
      req = await client.postUrl(Uri.parse(url)).timeout(remaining());
      req.followRedirects = false;
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/dns-message');
      req.headers.set(HttpHeaders.acceptHeader, 'application/dns-message');
      req.add(query);
      final resp = await req.close().timeout(remaining());
      if (resp.statusCode != 200) {
        await resp.drain<void>().timeout(remaining()).catchError((_) {});
        throw HttpException('DoH HTTP ${resp.statusCode}');
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(remaining())) {
        if (builder.length + chunk.length > maxDohResponseBytes) {
          try {
            req.abort();
          } catch (_) {}
          throw const FormatException('DoH 响应超过 64 KiB 安全上限');
        }
        builder.add(chunk);
      }
      return builder.toBytes();
    } finally {
      client.close(force: true);
    }
  }

  static Future<InternetAddress> _resolveAddress(
    String host,
    Duration timeout,
  ) async {
    final parsed = InternetAddress.tryParse(host);
    if (parsed != null) return parsed;
    final list = await InternetAddress.lookup(host).timeout(timeout);
    if (list.isEmpty) {
      throw SocketException('无法解析 DNS 服务器地址：$host');
    }
    return list.first;
  }
}
