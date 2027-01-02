import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';

typedef Json = Map<String, dynamic>;
const maxBytes = 24 * 1024 * 1024;

void check(bool valid) {
  if (!valid) throw const FormatException('内容无效、超限或版本不支持');
}

Uint8List randomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

String token([int n = 24]) =>
    base64UrlEncode(randomBytes(n)).replaceAll('=', '');
String digest(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

/// Constant-time UTF-8 string comparison for secrets, nonces, and tokens.
bool constantTimeEquals(String a, String b) {
  final x = utf8.encode(a);
  final y = utf8.encode(b);
  var diff = x.length ^ y.length;
  final maxLen = x.length > y.length ? x.length : y.length;
  for (var i = 0; i < maxLen; i++) {
    final bx = i < x.length ? x[i] : 0;
    final by = i < y.length ? y[i] : 0;
    diff |= bx ^ by;
  }
  return diff == 0;
}

Json decode(List<int> bytes) {
  check(bytes.length <= maxBytes);
  final s = utf8.decode(bytes);
  var depth = 0, nodes = 0;
  bool quote = false, escape = false;
  for (final c in s.codeUnits) {
    if (escape) {
      escape = false;
      continue;
    }
    if (quote && c == 92) {
      escape = true;
      continue;
    }
    if (c == 34) {
      quote = !quote;
      continue;
    }
    if (quote) continue;
    if (c == 91 || c == 123) check(++depth <= 32);
    if (c == 93 || c == 125) depth--;
    if (c == 44 || c == 58) check(++nodes < 300000);
  }
  final data = jsonDecode(s);
  check(data is Json);
  return data as Json;
}

Future<Json> decodeAsync(List<int> bytes) async {
  if (bytes.length < 32768) return decode(bytes);
  return Isolate.run(() => decode(bytes));
}

Future<Uint8List> bounded(Stream<List<int>> input) async {
  final b = BytesBuilder(copy: false);
  await for (final part in input) {
    check(b.length + part.length <= maxBytes);
    b.add(part);
  }
  return b.takeBytes();
}

class AtomicFile {
  AtomicFile(this.file);
  final File file;
  File get previous => File('${file.path}.previous');
  bool get exists => file.existsSync() || previous.existsSync();
  T read<T>(T Function(Uint8List) parse) {
    for (final f in [file, previous]) {
      if (!f.existsSync()) continue;
      try {
        check(f.lengthSync() <= maxBytes);
        final b = f.readAsBytesSync();
        final result = parse(b);
        if (f.path == previous.path) _swap(file, b);
        return result;
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      } on ArgumentError {
        continue;
      } on FileSystemException {
        continue;
      }
    }
    throw const FormatException('文件与恢复副本均不可用');
  }

  void recover(List<int> b) {
    check(b.length <= maxBytes);
    _swap(file, b);
  }

  void _swap(File dest, List<int> b) {
    final tmp = File('${dest.path}.${token()}.part');
    try {
      tmp.writeAsBytesSync(b, flush: true);
      tmp.renameSync(dest.path);
    } finally {
      if (tmp.existsSync()) tmp.deleteSync();
    }
  }

  void write(
    List<int> b, {
    void Function()? beforeCommit,
    bool Function(Uint8List)? isValidExisting,
  }) {
    check(b.length <= maxBytes);
    file.parent.createSync(recursive: true);
    if (file.existsSync()) {
      final len = file.lengthSync();
      if (len > 0 && len <= maxBytes) {
        try {
          final existingBytes = file.readAsBytesSync();
          if (isValidExisting == null || isValidExisting(existingBytes)) {
            _swap(previous, existingBytes);
          }
        } catch (_) {
          // Do not overwrite last-known-good .previous with unreadable primary.
        }
      }
    }
    beforeCommit?.call();
    _swap(file, b);
  }
}

const sharedOptions = <String, List<Object>>{
  'theme': ['system', 'light', 'dark'],
  'motion': ['full', 'reduced', 'off'],
  'language': ['system', 'zh', 'en'],
  'unit': ['B/s', 'bit/s'],
  'testTimeout': [2000, 3000, 5000, 8000, 10000, 15000],
  'concurrency': [1, 2, 4, 8, 16, 32],
  'testTarget': [0, 1, 2],
  'defaultMode': ['rule', 'direct', 'global'],
  'autoBest': [false, true],
  'failover': [false, true],
  'oldConnections': ['closeAll', 'reset', 'keep'],
};
const deviceOptions = <String, List<Object>>{
  'mode': ['simple', 'pro'],
  'launch': [false, true],
  'minimized': [false, true],
  'onClose': ['ask', 'tray', 'exit'],
  'tray': [true, false],
  'notify': [true, false],
  'hideRecents': [false, true],
  'speedNotification': [false, true],
  'historyLimit': [0, 10, 30, 100],
  'interval': [0, 5, 15, 60],
  'autoApplySafe': [false, true],
};
Json allowed(Json data, Map<String, List<Object>> options) => {
  for (final e in options.entries)
    if (e.value.contains(data[e.key])) e.key: data[e.key],
};

class Preferences {
  Preferences(this.store, {required this.android});
  final AtomicFile store;
  final bool android;
  late Json _data;
  String get platform => android ? 'android' : 'windows';
  Json get shared => allowed(_data['shared'], sharedOptions);
  Json get device => allowed(_data[platform], deviceOptions);
  Object? operator [](String key) => shared[key] ?? device[key];

  void load({Json legacy = const {}}) {
    final needsNormalize = !store.exists;
    var loadedVersion = 2;
    final Json nextData = store.exists
        ? store.read((b) {
            final m = decode(b);
            final Json raw;
            if (m.containsKey('payload')) {
              check(m['hash'] == digest(m['payload']));
              raw = m['payload'] as Json;
            } else {
              check((m['version'] ?? 1) == 1);
              raw = m;
            }
            check([null, 1, 2].contains(raw['version']));
            loadedVersion = (raw['version'] as int?) ?? 1;
            final normalized = <String, dynamic>{
              ...raw,
              'version': 2,
              'shared': <String, dynamic>{
                for (final e in sharedOptions.entries) e.key: e.value.first,
                'testTimeout': 5000,
                'concurrency': 8,
                ...allowed(raw, sharedOptions),
                ...?raw['shared'] as Json?,
              },
              platform: <String, dynamic>{
                'mode': android ? 'simple' : 'pro',
                'historyLimit': 30,
                if (raw['version'] != 2 &&
                    ['simple', 'pro'].contains(raw['ui_mode']))
                  'mode': raw['ui_mode'],
                ...?raw[platform] as Json?,
              },
            };
            check(
              allowed(normalized['shared'], sharedOptions).length ==
                      sharedOptions.length &&
                  allowed(normalized[platform], deviceOptions)['mode'] != null,
            );
            return normalized;
          })
        : () {
            check([null, 1, 2].contains(legacy['version']));
            loadedVersion = (legacy['version'] as int?) ?? 1;
            final normalized = <String, dynamic>{
              ...legacy,
              'version': 2,
              'shared': <String, dynamic>{
                for (final e in sharedOptions.entries) e.key: e.value.first,
                'testTimeout': 5000,
                'concurrency': 8,
                ...allowed(legacy, sharedOptions),
                ...?legacy['shared'] as Json?,
              },
              platform: <String, dynamic>{
                'mode': android ? 'simple' : 'pro',
                'historyLimit': 30,
                if (legacy['version'] != 2 &&
                    ['simple', 'pro'].contains(legacy['ui_mode']))
                  'mode': legacy['ui_mode'],
                ...?legacy[platform] as Json?,
              },
            };
            check(
              allowed(normalized['shared'], sharedOptions).length ==
                      sharedOptions.length &&
                  allowed(normalized[platform], deviceOptions)['mode'] != null,
            );
            return normalized;
          }();
    _data = nextData;
    if (needsNormalize || loadedVersion != 2) update({});
  }

  void update(Json changes) {
    final s = allowed(changes, sharedOptions),
        d = allowed(changes, deviceOptions);
    check(s.length + d.length == changes.length);
    final next = {
      ..._data,
      'shared': <String, dynamic>{..._data['shared'], ...s},
      platform: <String, dynamic>{..._data[platform], ...d},
    };
    store.write(
      utf8.encode(jsonEncode({'payload': next, 'hash': digest(next)})),
      isValidExisting: (bytes) {
        try {
          final m = decode(bytes);
          if (m.containsKey('payload')) {
            return m['hash'] == digest(m['payload']);
          }
          return (m['version'] ?? 1) == 1;
        } catch (_) {
          return false;
        }
      },
    );
    _data = next;
  }
}

class CipherBox {
  CipherBox._(this._keyBytes, this.header)
      : _key = SecretKey(Uint8List.fromList(_keyBytes));
  final Uint8List _keyBytes;
  final SecretKey _key;
  final Uint8List header;
  bool _disposed = false;
  static const prefix = 'WYJ1';

  /// Best-effort zeroes raw key material held in memory upon vault lock.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _keyBytes.fillRange(0, _keyBytes.length, 0);
  }

  static Future<CipherBox> derive(
    String password, {
    List<int>? existing,
  }) async {
    check(password.runes.length >= 12 && password.length <= 1024);
    if (existing != null) {
      check(
        existing.length >= 48 &&
            existing.length <= maxBytes &&
            ascii.decode(existing.take(4).toList()) == prefix,
      );
    }
    final h = Uint8List.fromList(
      existing?.take(20).toList() ??
          [...ascii.encode(prefix), ...randomBytes(16)],
    );
    final k = await Isolate.run(() async {
      final key =
          await Argon2id(
            parallelism: 1,
            memory: 19456,
            iterations: 2,
            hashLength: 32,
          ).deriveKey(
            secretKey: SecretKey(utf8.encode(password)),
            nonce: h.sublist(4),
          );
      return key.extractBytes();
    });
    return CipherBox._(Uint8List.fromList(k), h);
  }

  Future<Uint8List> seal(Json payload, String purpose) async {
    check(!_disposed);
    final plain = utf8.encode(jsonEncode(payload));
    check(plain.length <= maxBytes - 48);
    final key = _key, h = header;
    return Isolate.run(() async {
      final box = await AesGcm.with256bits().encrypt(
        plain,
        secretKey: key,
        nonce: randomBytes(12),
        aad: [...h, ...ascii.encode(purpose)],
      );
      return Uint8List.fromList([...h, ...box.concatenation()]);
    });
  }

  Future<Json> open(List<int> bytes, String purpose) async {
    check(!_disposed);
    check(
      bytes.length >= 48 &&
          bytes.length <= maxBytes &&
          base64Encode(bytes.sublist(0, 20)) == base64Encode(header),
    );
    final key = _key, h = header;
    return Isolate.run(() async {
      final box = SecretBox.fromConcatenation(
        bytes.sublist(20),
        nonceLength: 12,
        macLength: 16,
      );
      return decode(
        await AesGcm.with256bits().decrypt(
          box,
          secretKey: key,
          aad: [...h, ...ascii.encode(purpose)],
        ),
      );
    });
  }
}
