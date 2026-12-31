import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart'
    show CryptoUtils, X509Utils, ECPrivateKey, ECPublicKey;
import 'package:crypto/crypto.dart';

import 'storage.dart';
import 'records.dart';

typedef Verify = Future<bool> Function(String peer, String digits);
const _timeout = Duration(seconds: 75);
bool privateAddress(InternetAddress ip) {
  final b = ip.rawAddress;
  return b.length == 4 &&
      (ip.isLoopback ||
          b[0] == 10 ||
          b[0] == 172 && b[1] >= 16 && b[1] <= 31 ||
          b[0] == 192 && b[1] == 168);
}

class LanInterface {
  const LanInterface({
    required this.name,
    required this.address,
    this.isVirtual = false,
  });

  final String name;
  final InternetAddress address;
  final bool isVirtual;

  String get label =>
      '${isVirtual ? "[虚拟] " : ""}$name · ${address.address}';
}

bool _looksVirtualNic(String name) {
  final lower = name.toLowerCase();
  return lower.contains('tun') ||
      lower.contains('tap') ||
      lower.contains('wintun') ||
      lower.contains('clash') ||
      lower.contains('mihomo') ||
      lower.contains('wireguard') ||
      lower.contains('tailscale') ||
      lower.contains('vethernet') ||
      lower.contains('virtual') ||
      lower.contains('hyper-v') ||
      lower.contains('vmware') ||
      lower.contains('vbox') ||
      lower.contains('wsl') ||
      lower.contains('docker');
}

Future<List<LanInterface>> listPrivateInterfaces() async {
  final out = <LanInterface>[];
  for (final n in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    final virt = _looksVirtualNic(n.name);
    for (final ip in n.addresses) {
      if (privateAddress(ip) && !ip.isLoopback) {
        out.add(LanInterface(name: n.name, address: ip, isVirtual: virt));
      }
    }
  }
  out.sort((a, b) {
    if (a.isVirtual != b.isVirtual) return a.isVirtual ? 1 : -1;
    return a.address.address.compareTo(b.address.address);
  });
  return out;
}

Future<List<InternetAddress>> addresses() async => [
  for (final nic in await listPrivateInterfaces()) nic.address,
];

Json createIdentity() {
  final keys = CryptoUtils.generateEcKeyPair();
  final priv = keys.privateKey as ECPrivateKey;
  final csr = X509Utils.generateEccCsrPem(
    {'CN': 'Local sync'},
    priv,
    keys.publicKey as ECPublicKey,
  );
  final pem = X509Utils.generateSelfSignedCertificate(priv, csr, 365);
  return {
    'cert': pem,
    'key': CryptoUtils.encodeEcPrivateKeyToPem(priv),
    'pin': base64UrlEncode(
      sha256.convert(CryptoUtils.getBytesFromPEMString(pem)).bytes,
    ),
  };
}

String _pin(X509Certificate c) => base64UrlEncode(sha256.convert(c.der).bytes);

class _Channel {
  _Channel(this.socket) : input = StreamIterator(socket);
  final SecureSocket socket;
  final StreamIterator<Uint8List> input;
  Uint8List rest = Uint8List(0);
  Future<void> send(Json m) async {
    final data = utf8.encode(jsonEncode(m));
    check(data.length <= maxBytes);
    socket.add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List());
    socket.add(data);
    await socket.flush().timeout(_timeout);
  }

  Future<Uint8List> _read(int n) async {
    final b = BytesBuilder(copy: false);
    while (b.length < n) {
      if (rest.isEmpty) {
        if (!await input.moveNext()) throw const SocketException('已断开');
        rest = input.current;
      }
      final count = (n - b.length).clamp(0, rest.length);
      b.add(Uint8List.sublistView(rest, 0, count));
      rest = Uint8List.sublistView(rest, count);
    }
    return b.takeBytes();
  }

  Future<Json> read() async {
    final n = ByteData.sublistView(await _read(4).timeout(_timeout))
        .getUint32(0);
    check(n > 0 && n <= maxBytes);
    return decode(await _read(n).timeout(_timeout));
  }

  void close() {
    socket.destroy();
  }
}

class Lan {
  Lan(this.vault, this.confirm);
  final Vault vault;
  final Verify confirm;
  SecureServerSocket? _server;
  RawDatagramSocket? _beacon;
  final _sessions = <_Channel>{};
  String? _once;
  DateTime? _end;
  Timer? _expiry;
  bool get inviting => _once != null;
  bool get hosting => _server != null;
  int get port => _server!.port;
  Json get peers => Map<String, dynamic>.from(vault.local['peers'] ?? {});
  Future<void> _bind(String id, Json? info) async {
    final map = peers;
    if (info == null) {
      map.remove(id);
    } else {
      map[id] = info;
    }
    await vault.metadata({'peers': map});
  }

  Future<void> listen(InternetAddress address, {int port = 0}) async {
    check(!hosting && privateAddress(address));
    final identity =
        vault.local['identity'] as Json? ??
        await Isolate.run<Json>(createIdentity);
    if (vault.local['identity'] == null) {
      await vault.metadata({'identity': identity});
    }
    final ctx = SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2
      ..useCertificateChainBytes(utf8.encode(identity['cert']))
      ..usePrivateKeyBytes(utf8.encode(identity['key']));
    _server = await SecureServerSocket.bind(address, port, ctx, backlog: 5);
    _server!.listen((socket) {
      if (!privateAddress(socket.remoteAddress) || _sessions.length >= 4) {
        socket.destroy();
        return;
      }
      final c = _Channel(socket);
      _sessions.add(c);
      unawaited(
        _serve(c).catchError((Object _) {}).whenComplete(() {
          _sessions.remove(c);
          c.close();
        }),
      );
    }, onError: (Object _) {});
  }

  String invite({Duration ttl = const Duration(minutes: 2)}) {
    check(hosting && ttl <= const Duration(minutes: 2));
    cancelInvite();
    _once = token(16);
    _end = DateTime.now().add(ttl);
    _expiry = Timer(ttl, cancelInvite);
    return '${_server!.address.address}:$port/${vault.local['identity']['pin']}/$_once';
  }

  void cancelInvite() {
    _once = null;
    _expiry?.cancel();
    _beacon?.close();
    _beacon = null;
  }

  static const _discoveryPort = 47913;
  static const _beaconCooldown = Duration(milliseconds: 500);
  Future<void> advertise({int discoveryPort = _discoveryPort}) async {
    check(_once != null);
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      discoveryPort,
      reuseAddress: true,
    );
    if (_once == null) {
      socket.close();
      return;
    }
    _beacon = socket;
    final lastReply = <String, DateTime>{};
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final d = socket.receive();
      if (d == null ||
          !privateAddress(d.address) ||
          ascii.decode(d.data, allowInvalid: true) != 'WYJ1?') {
        return;
      }
      final now = DateTime.now();
      final key = d.address.address;
      final prev = lastReply[key];
      if (prev != null && now.difference(prev) < _beaconCooldown) return;
      if (lastReply.length >= 256) {
        lastReply.removeWhere((_, t) => now.difference(t) > _beaconCooldown);
        if (lastReply.length >= 256) lastReply.clear();
      }
      lastReply[key] = now;
      socket.send(ascii.encode('WYJ1 $port'), d.address, d.port);
    });
  }

  static Future<Set<String>> discover({
    int discoveryPort = _discoveryPort,
    InternetAddress? targetAddress,
    Duration timeout = const Duration(milliseconds: 1200),
  }) async {
    final found = <String>{};
    final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    try {
      s.broadcastEnabled = true;
      s.listen((event) {
        if (event != RawSocketEvent.read) return;
        final d = s.receive();
        if (d == null || !privateAddress(d.address)) return;
        final m = RegExp(r'^WYJ1 (\d{1,5})$')
            .firstMatch(ascii.decode(d.data, allowInvalid: true));
        if (m != null && found.length < 32) {
          found.add('${d.address.address}:${m[1]}');
        }
      });
      s.send(
        ascii.encode('WYJ1?'),
        targetAddress ?? InternetAddress('255.255.255.255'),
        discoveryPort,
      );
      await Future<void>.delayed(timeout);
    } finally {
      s.close();
    }
    return found;
  }

  Future<void> _serve(_Channel c) async {
    final nonce = token();
    await c.send({'nonce': nonce, 'id': vault.actor});
    final req = await c.read();
    final id = req['id'] as String;
    check(
      req['nonce'] is String &&
          constantTimeEquals(req['nonce'] as String, nonce) &&
          RegExp(r'^[\w-]{32}$').hasMatch(id) &&
          id != vault.actor,
    );
    if (req['op'] == 'pair') {
      check(
        _once != null &&
            DateTime.now().isBefore(_end!) &&
            req['secret'] is String &&
            constantTimeEquals(req['secret'] as String, _once!),
      );
      final deadline = _end!;
      cancelInvite();
      final digits = token(6);
      await c.send({'compare': digits});
      final agreed = await confirm(id, digits).timeout(_timeout);
      check(
        agreed &&
            (await c.read())['accept'] == true &&
            hosting &&
            DateTime.now().isBefore(deadline),
      );
      final secret = token(32);
      await _bind(id, {'secret': secret});
      await c.send({'granted': secret});
      return;
    }
    bool authorized() =>
        peers[id] != null &&
        peers[id]['secret'] is String &&
        req['secret'] is String &&
        constantTimeEquals(
          peers[id]['secret'] as String,
          req['secret'] as String,
        );
    check(authorized());
    if (req['op'] == 'revoke') {
      await _bind(id, null);
      await c.send({'ok': true});
      return;
    }
    check(req['op'] == 'sync');
    await c.send({'known': vault.summary});
    final push = await c.read();
    check(authorized());
    await vault.merge(push['changes']);
    await c.send({'changes': vault.delta(push['known'])});
  }

  Future<T> _connect<T>(
    Json endpoint,
    Future<T> Function(_Channel, Json) run,
  ) async {
    final address = InternetAddress(endpoint['host']);
    check(privateAddress(address));
    final socket = await SecureSocket.connect(
      address,
      endpoint['port'],
      context: SecurityContext(withTrustedRoots: false)
        ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2,
      onBadCertificate: (cert) => _pin(cert) == endpoint['pin'],
      timeout: const Duration(seconds: 8),
    );
    final c = _Channel(socket);
    _sessions.add(c);
    try {
      final cert = socket.peerCertificate!;
      check(
        _pin(cert) == endpoint['pin'] &&
            cert.endValidity.isAfter(DateTime.now()) &&
            cert.startValidity.isBefore(DateTime.now()),
      );
      return await run(c, await c.read());
    } finally {
      _sessions.remove(c);
      c.close();
    }
  }

  Future<String> pair(String code) async {
    final p = code.trim().split('/');
    check(p.length == 3 && p[1].length == 44 && p[2].length == 22);
    final host = p[0].split(':');
    check(host.length == 2);
    final ep = {'host': host.first, 'port': int.parse(host.last), 'pin': p[1]};
    return _connect(ep, (c, hello) async {
      final id = hello['id'] as String;
      check(RegExp(r'^[\w-]{32}$').hasMatch(id) && id != vault.actor);
      await c.send({
        'op': 'pair',
        'nonce': hello['nonce'],
        'id': vault.actor,
        'secret': p[2],
      });
      final digits = (await c.read())['compare'] as String;
      check(
        RegExp(r'^[\w-]{8}$').hasMatch(digits) &&
            await confirm(id, digits).timeout(_timeout),
      );
      await c.send({'accept': true});
      final secret = (await c.read())['granted'] as String;
      check(secret.length == 43);
      await _bind(id, {...ep, 'secret': secret});
      return id;
    });
  }

  Future<void> sync(String id, {bool revoke = false}) async {
    final ep = peers[id] as Json;
    await _connect(ep, (c, hello) async {
      check(hello['id'] == id);
      await c.send({
        'op': revoke ? 'revoke' : 'sync',
        'nonce': hello['nonce'],
        'id': vault.actor,
        'secret': ep['secret'],
      });
      final reply = await c.read();
      if (revoke) {
        check(reply['ok'] == true);
        return;
      }
      await c.send({
        'changes': vault.delta(reply['known']),
        'known': vault.summary,
      });
      final result = await c.read();
      check(peers[id]?['secret'] == ep['secret']);
      await vault.merge(result['changes']);
    });
  }

  Future<void> forget(String id) async {
    if (peers[id]?['host'] != null) await sync(id, revoke: true);
    await _bind(id, null);
  }

  Future<void> close() async {
    cancelInvite();
    final s = _server;
    _server = null;
    for (final c in _sessions.toList()) {
      c.close();
    }
    await s?.close();
  }
}
