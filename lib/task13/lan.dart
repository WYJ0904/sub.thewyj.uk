import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart'
    show CryptoUtils, X509Utils, ECPrivateKey, ECPublicKey;
import 'package:crypto/crypto.dart';

import '../core/windows_tun_manager.dart';
import 'storage.dart';
import 'records.dart';

typedef Verify = Future<bool> Function(String peer, String digits);
const _timeout = Duration(seconds: 75);
const _preAuthTimeout = Duration(seconds: 5);
const _preAuthMaxBytes = 16 * 1024;
const int _ifTypeEthernet = 6;
const int _ifTypeWifi = 71;
const int _ipDadStatePreferred = 4;

bool privateAddress(InternetAddress ip) {
  final b = ip.rawAddress;
  return b.length == 4 &&
      (ip.isLoopback ||
          b[0] == 10 ||
          b[0] == 172 && b[1] >= 16 && b[1] <= 31 ||
          b[0] == 192 && b[1] == 168);
}

bool _isLinkLocalIpv4(InternetAddress ip) {
  final b = ip.rawAddress;
  return b.length == 4 && b[0] == 169 && b[1] == 254;
}

class LanInterface {
  const LanInterface({
    required this.name,
    required this.address,
    this.isVirtual = false,
    this.description = '',
    this.isUp = true,
    this.ifType = 0,
    this.hasDefaultGateway = false,
    this.prefixLength = 24,
  });

  final String name;
  final InternetAddress address;
  final bool isVirtual;
  final String description;
  final bool isUp;
  final int ifType;
  final bool hasDefaultGateway;
  final int prefixLength;

  bool get isWifi {
    if (ifType == _ifTypeWifi) return true;
    final lower = '$name $description'.toLowerCase();
    return lower.contains('wi-fi') ||
        lower.contains('wlan') ||
        lower.contains('wireless') ||
        lower.contains('802.11');
  }

  String get label =>
      '${isVirtual ? "[虚拟] " : ""}$name · ${address.address}';
}

final RegExp _virtualTokenPattern = RegExp(
  r'(^|[^a-z0-9])(tun\d*|tap\d*|utun\d*|wg\d*|ppp\d*|veth\w*|rmnet\w*|ccmni\w*|p2p\w*|dummy\d*)([^a-z0-9]|$)',
);

bool isVirtualAdapterNameOrDescription(
  String name, {
  String description = '',
}) {
  final lower = '$name $description'.toLowerCase();
  if (_virtualTokenPattern.hasMatch(lower)) return true;
  const substrings = [
    'wintun',
    'meta tunnel',
    'tun2socks',
    'clash',
    'mihomo',
    'sing-tun',
    'singbox',
    'sing-box',
    'nekoray',
    'nekobox',
    'v2rayn',
    'shadowrocket',
    'wireguard',
    'tailscale',
    'zerotier',
    'radmin vpn',
    'openvpn',
    'tap-windows',
    'tap-win32',
    'qmtap',
    'netease uu',
    'uu tap',
    'anyconnect',
    'pangp',
    'fortinet',
    'expressvpn',
    'nordlynx',
    'protonvpn',
    'easytier',
    'vethernet',
    'vswitch',
    'virtual',
    'hyper-v',
    'vmware',
    'vbox',
    'virtualbox',
    'wsl',
    'docker',
    'npcap',
    'bluetooth',
    'wi-fi direct',
    'teredo',
    'ip-https',
    'iphttps',
    '6to4',
    'isatap',
    'loopback',
    'wan miniport',
    'kernel debug',
    'multipoint',
  ];
  for (final s in substrings) {
    if (lower.contains(s)) return true;
  }
  return false;
}

bool _looksVirtualNic(String name, {String description = ''}) =>
    isVirtualAdapterNameOrDescription(name, description: description);

int _rfc1918Rank(InternetAddress ip) {
  final b = ip.rawAddress;
  if (b.length != 4) return 99;
  if (b[0] == 192 && b[1] == 168) return 0;
  if (b[0] == 10) return 1;
  if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return 2;
  return 99;
}

/// Computes the directed IPv4 subnet broadcast address (e.g. 192.168.1.36/24 -> 192.168.1.255).
InternetAddress? computeSubnetBroadcast(
  InternetAddress ip,
  int prefixLength,
) {
  final b = ip.rawAddress;
  if (b.length != 4 || prefixLength < 8 || prefixLength > 30) return null;
  final addrInt = (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
  final mask = (0xFFFFFFFF << (32 - prefixLength)) & 0xFFFFFFFF;
  final bcast = (addrInt & mask) | (~mask & 0xFFFFFFFF);
  return InternetAddress.fromRawAddress(
    Uint8List.fromList([
      (bcast >> 24) & 0xFF,
      (bcast >> 16) & 0xFF,
      (bcast >> 8) & 0xFF,
      bcast & 0xFF,
    ]),
  );
}

int _compareLanInterfaces(LanInterface a, LanInterface b) {
  if (a.isVirtual != b.isVirtual) return a.isVirtual ? 1 : -1;
  if (a.isUp != b.isUp) return a.isUp ? -1 : 1;
  if (a.hasDefaultGateway != b.hasDefaultGateway) {
    return a.hasDefaultGateway ? -1 : 1;
  }
  final rankCmp = _rfc1918Rank(a.address).compareTo(_rfc1918Rank(b.address));
  if (rankCmp != 0) return rankCmp;
  return a.address.address.compareTo(b.address.address);
}

/// Pure, testable filter/selector for Windows adapters returned by Win32
/// `GetAdaptersAddresses` + `GetIpForwardTable2`.
List<LanInterface> selectWindowsLanInterfaces(
  List<WindowsNetworkAdapter> adapters, {
  List<WindowsRouteEntry> defaultRoutes = const [],
  bool includeVirtual = false,
}) {
  final gwIfIndexes = <int>{
    for (final r in defaultRoutes)
      if (!r.isIpv6 && r.isDefaultRoute) r.interfaceIndex,
  };
  final excludedCidrs = <String>{};
  final excludedIps = <String>{};
  for (final a in adapters) {
    final cat = a.classify();
    final virt =
        cat != TunAdapterCategory.physical ||
        _looksVirtualNic(a.name, description: a.description);
    if (!virt) continue;
    for (final rawIp in a.ipv4Addresses) {
      excludedIps.add(rawIp);
      final pfx = a.ipv4PrefixLengths[rawIp];
      if (pfx != null &&
          pfx >= 8 &&
          pfx <= 32 &&
          (cat == TunAdapterCategory.ownTun ||
              cat == TunAdapterCategory.foreignProxyTun)) {
        // Avoid blacklisting an entire 10.0.0.0/8 corporate/home LAN when a
        // physical default-gateway interface lives there; only widen to /8-/11
        // when no physical gateway NIC shares that prefix.
        final overlapsPhysicalGw = pfx < 12 &&
            adapters.any(
              (other) =>
                  other.classify() == TunAdapterCategory.physical &&
                  other.isUp &&
                  gwIfIndexes.contains(other.index) &&
                  other.ipv4Addresses.any(
                    (oip) => ipv4AddressOverlapsCidr(oip, '$rawIp/$pfx'),
                  ),
            );
        if (!overlapsPhysicalGw) {
          excludedCidrs.add('$rawIp/$pfx');
        }
      }
    }
  }

  final out = <LanInterface>[];
  final seenIps = <String>{};
  for (final a in adapters) {
    final cat = a.classify();
    final physicalType =
        a.ifType == 0 || a.ifType == _ifTypeEthernet || a.ifType == _ifTypeWifi;
    final virt =
        cat != TunAdapterCategory.physical ||
        !physicalType ||
        _looksVirtualNic(a.name, description: a.description);
    if (!includeVirtual && (virt || !a.isUp)) continue;

    for (final rawIp in a.ipv4Addresses) {
      if (!includeVirtual) {
        if (excludedIps.contains(rawIp)) continue;
        if (excludedCidrs.any((c) => ipv4AddressOverlapsCidr(rawIp, c))) {
          continue;
        }
        final dad = a.ipv4DadStates[rawIp];
        if (dad != null && dad != 0 && dad != _ipDadStatePreferred) {
          continue;
        }
      }
      final ip = InternetAddress.tryParse(rawIp);
      if (ip == null ||
          ip.type != InternetAddressType.IPv4 ||
          ip.isLoopback ||
          _isLinkLocalIpv4(ip) ||
          !privateAddress(ip)) {
        continue;
      }
      if (!seenIps.add(ip.address)) continue;
      final prefixLen = a.ipv4PrefixLengths[rawIp] ?? 24;
      out.add(
        LanInterface(
          name: a.name,
          address: ip,
          isVirtual: virt,
          description: a.description,
          isUp: a.isUp,
          ifType: a.ifType,
          hasDefaultGateway: gwIfIndexes.contains(a.index),
          prefixLength: prefixLen,
        ),
      );
    }
  }
  out.sort(_compareLanInterfaces);
  return out;
}

/// Pure, testable filter returning only usable physical, non-loopback LAN interfaces.
List<LanInterface> filterUsablePhysicalInterfaces(
  Iterable<LanInterface> candidates,
) {
  final out = <LanInterface>[
    for (final nic in candidates)
      if (!nic.isVirtual &&
          nic.isUp &&
          nic.address.type == InternetAddressType.IPv4 &&
          privateAddress(nic.address) &&
          !nic.address.isLoopback &&
          !_isLinkLocalIpv4(nic.address) &&
          !_looksVirtualNic(nic.name, description: nic.description))
        nic,
  ];
  out.sort(_compareLanInterfaces);
  return out;
}

Future<List<LanInterface>> listPrivateInterfaces({
  bool includeVirtual = false,
}) async {
  if (Platform.isWindows) {
    try {
      final env = NativeWindowsTunEnvironment();
      final adapters = await env.listAdaptersAsync();
      if (adapters.isNotEmpty) {
        final routes = await env.listDefaultRoutesAsync();
        return selectWindowsLanInterfaces(
          adapters,
          defaultRoutes: routes,
          includeVirtual: includeVirtual,
        );
      }
    } catch (_) {
      // Fall back to Dart NetworkInterface enumeration below.
    }
  }
  final out = <LanInterface>[];
  final seenIps = <String>{};
  for (final n in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    final virt = _looksVirtualNic(n.name);
    if (!includeVirtual && virt) continue;
    for (final ip in n.addresses) {
      if (privateAddress(ip) && !ip.isLoopback && !_isLinkLocalIpv4(ip)) {
        if (!seenIps.add(ip.address)) continue;
        out.add(LanInterface(name: n.name, address: ip, isVirtual: virt));
      }
    }
  }
  out.sort(_compareLanInterfaces);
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
  final pem = X509Utils.generateSelfSignedCertificate(priv, csr, 3650);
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

  Future<Json> read({Duration? timeout, int? maxFrameBytes}) async {
    final limit = timeout ?? _timeout;
    final cap = maxFrameBytes ?? maxBytes;
    final n = ByteData.sublistView(await _read(4).timeout(limit)).getUint32(0);
    check(n > 0 && n <= cap);
    return decode(await _read(n).timeout(limit));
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
  InternetAddress? get boundAddress => _server?.address;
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
    if (peers.isNotEmpty) {
      try {
        await advertise();
      } catch (_) {
        // Best-effort beacon: port may already be bound in multi-instance tests.
      }
    }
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
    // Keep UDP discovery beacon alive while already-paired peers exist (T1-P1-14).
    if (!hosting || peers.isEmpty) {
      _beacon?.close();
      _beacon = null;
    }
  }

  static const _discoveryPort = 47913;
  static const _beaconCooldown = Duration(milliseconds: 500);
  Future<void> advertise({int discoveryPort = _discoveryPort}) async {
    check(hosting && (inviting || peers.isNotEmpty));
    _beacon?.close();
    _beacon = null;
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      discoveryPort,
      reuseAddress: !Platform.isWindows,
    );
    if (!hosting || (!inviting && peers.isEmpty)) {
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
          final p = int.tryParse(m[1]!);
          if (p != null && p >= 1 && p <= 65535) {
            found.add('${d.address.address}:$p');
          }
        }
      });
      final payload = ascii.encode('WYJ1?');
      if (targetAddress != null) {
        s.send(payload, targetAddress, discoveryPort);
      } else {
        // Send directed subnet broadcasts for active physical LAN interfaces
        // first so discovery still reaches peers when a TUN route hijacks
        // 255.255.255.255/32.
        final targets = <String, InternetAddress>{};
        try {
          for (final nic in await listPrivateInterfaces()) {
            final bcast = computeSubnetBroadcast(nic.address, nic.prefixLength);
            if (bcast != null) targets[bcast.address] = bcast;
          }
        } catch (_) {}
        targets['255.255.255.255'] = InternetAddress('255.255.255.255');
        for (final dest in targets.values) {
          try {
            s.send(payload, dest, discoveryPort);
          } catch (_) {}
        }
      }
      await Future<void>.delayed(timeout);
    } finally {
      s.close();
    }
    return found;
  }

  Future<void> _serve(_Channel c) async {
    final nonce = token();
    await c.send({'nonce': nonce, 'id': vault.actor});
    final req = await c.read(
      timeout: _preAuthTimeout,
      maxFrameBytes: _preAuthMaxBytes,
    );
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
    final rawHost = endpoint['host'];
    final rawPort = endpoint['port'];
    check(rawHost is String && rawPort is int && rawPort > 0 && rawPort <= 65535);
    final address = InternetAddress.tryParse(rawHost as String);
    check(address != null && privateAddress(address));
    final socket = await SecureSocket.connect(
      address!,
      rawPort as int,
      context: SecurityContext(withTrustedRoots: false)
        ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2,
      onBadCertificate: (cert) =>
          endpoint['pin'] is String &&
          constantTimeEquals(_pin(cert), endpoint['pin'] as String),
      timeout: const Duration(seconds: 8),
    );
    final c = _Channel(socket);
    _sessions.add(c);
    try {
      final cert = socket.peerCertificate!;
      check(
        endpoint['pin'] is String &&
            constantTimeEquals(_pin(cert), endpoint['pin'] as String) &&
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

  Future<void> _syncEndpoint(
    String id,
    Json ep, {
    required bool revoke,
  }) async {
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
      final savedSecret = peers[id]?['secret'];
      check(
        savedSecret is String &&
            ep['secret'] is String &&
            constantTimeEquals(savedSecret, ep['secret'] as String),
      );
      await vault.merge(result['changes']);
    });
  }

  Future<void> sync(
    String id, {
    bool revoke = false,
    bool allowRediscovery = true,
    Future<Set<String>> Function()? discoverPeers,
  }) async {
    final ep = Map<String, dynamic>.from(peers[id] as Json);
    try {
      await _syncEndpoint(id, ep, revoke: revoke);
      return;
    } catch (e) {
      if (!allowRediscovery || !(e is SocketException || e is TimeoutException)) {
        rethrow;
      }
      final savedHost = ep['host'] is String
          ? InternetAddress.tryParse(ep['host'] as String)
          : null;
      // Do not broadcast on the LAN for loopback-only test endpoints.
      if (savedHost != null && savedHost.isLoopback && discoverPeers == null) {
        rethrow;
      }
      final originalKey = '${ep['host']}:${ep['port']}';
      final candidates = await (discoverPeers ?? Lan.discover)();
      var tried = 0;
      for (final item in candidates) {
        if (item == originalKey || tried >= 8) continue;
        final parts = item.split(':');
        if (parts.length != 2) continue;
        final host = InternetAddress.tryParse(parts[0]);
        final port = int.tryParse(parts[1]);
        if (host == null ||
            !privateAddress(host) ||
            port == null ||
            port <= 0 ||
            port > 65535) {
          continue;
        }
        tried++;
        final nextEp = <String, dynamic>{
          ...ep,
          'host': host.address,
          'port': port,
        };
        try {
          // Strict TLS pin + peer ID + shared secret verification runs inside
          // _syncEndpoint before we ever trust or persist the updated address.
          await _syncEndpoint(id, nextEp, revoke: revoke);
          if (!revoke && peers[id]?['secret'] == ep['secret']) {
            await _bind(id, nextEp);
          }
          return;
        } catch (_) {
          // Try the next discovered candidate; original error is rethrown if none verify.
        }
      }
      rethrow;
    }
  }

  Future<void> forget(String id) async {
    if (peers[id]?['host'] != null) {
      try {
        await sync(id, revoke: true);
      } catch (_) {
        // Always allow revoking local trust even if peer is offline/unreachable (T4-P2-09).
      }
    }
    await _bind(id, null);
    if (peers.isEmpty && !inviting) {
      _beacon?.close();
      _beacon = null;
    }
  }

  Future<void> close() async {
    _once = null;
    _expiry?.cancel();
    _beacon?.close();
    _beacon = null;
    final s = _server;
    _server = null;
    for (final c in _sessions.toList()) {
      c.close();
    }
    await s?.close();
  }
}
