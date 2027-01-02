import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'records.dart';
import 'storage.dart';

class DavFailure implements Exception {
  const DavFailure(this.status, [this.detail = '']);
  final int status;
  final String detail;
  @override
  String toString() =>
      detail.isEmpty ? 'WebDAV HTTP $status' : 'WebDAV $detail';
}

class WebDav {
  WebDav(
    this.vault,
    Uri base,
    String directory,
    String user,
    String password,
    this._phrase, {
    SecurityContext? trust,
    this.english = false,
  }) : _auth = 'Basic ${base64Encode(utf8.encode('$user:$password'))}',
       _context = trust {
    check(
      base.isScheme('https') &&
          base.host.isNotEmpty &&
          !base.hasQuery &&
          !base.hasFragment &&
          base.userInfo.isEmpty &&
          !user.contains(':') &&
          user.isNotEmpty &&
          password.isNotEmpty &&
          _phrase.runes.length >= 12,
    );
    final parts = directory.split('/');
    check(
      parts.length <= 8 &&
          parts.every(
            (x) => RegExp(r'^[\w\u4e00-\u9fff -]{1,64}$').hasMatch(x),
          ),
    );
    var folder = base.path.endsWith('/')
        ? base
        : base.replace(path: '${base.path}/');
    _root = folder;
    for (final p in parts) {
      folder = folder.resolve('${Uri.encodeComponent(p)}/');
      _folders.add(folder);
    }
    _file = folder.resolve('data-v1.wyj');
    _revKey = digest(_file.toString());
  }
  final Vault vault;
  final String _auth, _phrase;
  final SecurityContext? _context;
  final bool english;
  late final Uri _root, _file;
  late final String _revKey;
  final _folders = <Uri>[];
  String? _etag, _seen;
  bool _active = false;

  String _tr(String zh, String en) => english ? en : zh;

  int get _lastKnownRev {
    final map = vault.local['davRevisions'];
    if (map is Map && map[_revKey] is int) return map[_revKey] as int;
    return 0;
  }

  Future<void> _recordRev(int rev) async {
    final raw = vault.local['davRevisions'];
    final next = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    next[_revKey] = rev;
    await vault.metadata({'davRevisions': next});
  }
  Future<(int, String?, Uint8List)> _request(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    List<int>? data,
  }) async {
    final effectiveContext = _context ??
        (SecurityContext(withTrustedRoots: true)
          ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2);
    final client = HttpClient(context: effectiveContext)
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 10)
      ..findProxy = (_) => 'DIRECT';
    try {
      final req = await client.openUrl(method, url);
      req.followRedirects = false;
      req.headers.set('Authorization', _auth);
      req.headers.set('Accept-Encoding', 'identity');
      headers.forEach(req.headers.set);
      if (method == 'PROPFIND') req.headers.set('Depth', '0');
      req.contentLength = data?.length ?? 0;
      if (data != null) {
        req.headers.contentType = ContentType.binary;
        req.add(data);
      }
      final response = await req.close().timeout(const Duration(seconds: 30));
      check(response.contentLength <= maxBytes);
      final body = await bounded(response).timeout(const Duration(seconds: 45));
      return (response.statusCode, response.headers.value('etag'), body);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> test() async {
    final (status, _, _) = await _request('PROPFIND', _root);
    if (status != 207) throw DavFailure(status);
  }

  Future<void> _prepare() async {
    for (final folder in _folders) {
      final (s, _, _) = await _request('PROPFIND', folder);
      if (s == 207) continue;
      if (s != 404) throw DavFailure(s);
      final (status, _, _) = await _request('MKCOL', folder);
      if (status != 201 && status != 405) throw DavFailure(status);
    }
  }

  Future<String> sync() async {
    if (_active) throw StateError(_tr('同步进行中', 'Sync in progress'));
    _active = true;
    try {
      await _prepare();
      final needsVerify = vault.local['davNeedsVerify'] == true;
      final conditional =
          !needsVerify &&
          _etag != null &&
          _seen == digest(vault.summary) &&
          vault.pending.isEmpty;
      final (s, tag, data) = await _request(
        'GET',
        _file,
        headers: {if (conditional) 'If-None-Match': _etag!},
      );
      if (s == 304 && conditional) return _tr('无变化', 'No changes');
      if (s != 200 && s != 404) throw DavFailure(s);
      if (s == 404 && (_etag != null || _lastKnownRev > 0 || needsVerify)) {
        throw DavFailure(
          409,
          _tr(
            '远端加密同步文件丢失或被回退，已拒绝重置',
            'Remote encrypted sync file is missing or rolled back',
          ),
        );
      }
      Json? incoming;
      var remoteRev = 0;
      if (s == 200) {
        check(tag != null && RegExp(r'^(?:W/)?"[^"\r\n]+"$').hasMatch(tag));
        final envelope = await (await CipherBox.derive(
          _phrase,
          existing: data,
        )).open(data, 'dav');
        // Extract optional monotonic anti-rollback revision if present.
        if (envelope.containsKey('rev')) {
          check(envelope['rev'] is int && (envelope['rev'] as int) >= 0);
          remoteRev = envelope['rev'] as int;
          if (remoteRev < _lastKnownRev) {
            throw DavFailure(
              409,
              _tr(
                '检测到远端密文版本回退，已拒绝同步',
                'Remote ciphertext version rollback detected',
              ),
            );
          }
          incoming = {
            'version': envelope['version'],
            'items': envelope['items'],
          };
        } else {
          // Legacy v1 ciphertext without rev field: reject only if we already
          // observed a strictly higher revision on this exact remote path.
          if (_lastKnownRev > 0) {
            throw DavFailure(
              409,
              _tr(
                '检测到缺少版本序号的旧密文回退，已拒绝同步',
                'Legacy ciphertext without revision rejected',
              ),
            );
          }
          incoming = envelope;
        }
      }
      final staged = vault.stage(incoming ?? packet([]));
      if (staged.pending.isNotEmpty) {
        await vault.commit(staged);
        if (remoteRev > _lastKnownRev) await _recordRev(remoteRev);
        if (needsVerify) await vault.metadata({'davNeedsVerify': false});
        return _tr('等待确认', 'Awaiting review');
      }
      final outgoing = packet(staged.portable);
      final summary = staged.summary;
      final stamp = digest(summary);
      if (incoming != null) {
        check(parseItems(incoming, sync: true).keys.every(summary.containsKey));
      }
      if (incoming != null &&
          staged.delta({
            for (final x in parseItems(incoming, sync: true).values)
              x.key: digest(x.toJson()),
          })['items'].isEmpty) {
        await vault.commit(staged);
        if (remoteRev > _lastKnownRev) await _recordRev(remoteRev);
        if (needsVerify) await vault.metadata({'davNeedsVerify': false});
        _etag = tag;
        _seen = stamp;
        return _tr('已核对', 'Verified');
      }
      final nextRev = (remoteRev > _lastKnownRev ? remoteRev : _lastKnownRev) + 1;
      final sealed = await (await CipherBox.derive(_phrase))
          .seal({...outgoing, 'rev': nextRev}, 'dav');
      final (status, next, _) = await _request(
        'PUT',
        _file,
        data: sealed,
        headers: s == 404 ? {'If-None-Match': '*'} : {'If-Match': tag!},
      );
      if (![200, 201, 204].contains(status)) throw DavFailure(status);
      // Record confirmed remote state immediately even if a concurrent local
      // edit makes commit(staged) fail (T4-P2-08).
      if (next != null) _etag = next;
      await _recordRev(nextRev);
      if (needsVerify) await vault.metadata({'davNeedsVerify': false});
      await vault.commit(staged);
      _seen = stamp;
      return _tr('已上传', 'Uploaded');
    } finally {
      _active = false;
    }
  }
}

Future<T> retrySync<T>(
  Future<T> Function() op, {
  Duration delay = const Duration(seconds: 1),
}) async {
  for (var n = 0; ; n++) {
    try {
      return await op();
    } catch (e) {
      if (n >= 2 ||
          !(e is SocketException ||
              e is TimeoutException ||
              e is DavFailure && (e.status == 412 || e.status >= 500))) {
        rethrow;
      }
      await Future<void>.delayed(delay * (1 << n));
    }
  }
}
