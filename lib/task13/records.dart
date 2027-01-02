import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:yaml/yaml.dart';
// ignore: implementation_imports
import 'package:yaml/src/event.dart';
// ignore: implementation_imports
import 'package:yaml/src/parser.dart';

import 'storage.dart';

enum Kind {
  subscription('订阅'),
  yaml('本地 YAML'),
  rules('规则与规则集'),
  override('YAML 覆写'),
  favorite('收藏节点'),
  selection('代理组偏好'),
  setting('通用设置'),
  resource('自定义资源');

  const Kind(this.title);
  final String title;
}

final _id = RegExp(r'^[a-zA-Z0-9_-]{1,96}$');
const _top = {
  'proxies',
  'proxy-groups',
  'rules',
  'rule-providers',
  'proxy-providers',
  'sub-rules',
  'prepend-rules',
  'append-rules',
  'prepend-proxies',
  'append-proxies',
  'prepend-proxy-groups',
  'append-proxy-groups',
};
const _denied = {
  'tun',
  'vpn',
  'dns',
  'listeners',
  'external-controller',
  'external-ui',
  'secret',
  'script',
  'scripts',
  'js',
  'include',
  'exclude-package',
  'include-package',
  'interface-name',
  'routing-mark',
  'authentication',
  'allow-lan',
  'mixed-port',
  'bind-address',
  'certificate',
  'private-key',
  'client-key',
  'client-fingerprint-file',
  'hosts',
  'sniffer',
  'profile',
  'system-proxy',
  'mode',
  'port-range',
  'local-address',
  'local-port',
  'process-name',
  'process-path',
  'package-name',
  'permission',
  'permissions',
  'systemproxy',
  'connection',
  'connected',
  'traffic',
  'session',
  'android',
  'windows',
  'app-list',
  'local-path',
  'system-credentials',
  'exclude-uid',
  'include-uid',
  'controller',
  'device',
  'file',
  'filename',
  'listen',
  'proxy-port',
  'socks-port',
  'redir-port',
  'tproxy-port',
  'external-ui-url',
  'geox-url',
  'access-token',
  'authorization',
  'tun-enabled',
  'vpn-enabled',
};

const Set<String> _allowedPortableRuleTypes = {
  'DOMAIN',
  'DOMAIN-SUFFIX',
  'DOMAIN-KEYWORD',
  'DOMAIN-REGEX',
  'GEOSITE',
  'GEOIP',
  'IP-CIDR',
  'IP-CIDR6',
  'IP-ASN',
  'DST-PORT',
  'SRC-PORT',
  'NETWORK',
  'RULE-SET',
  'MATCH',
};

const Set<String> _compoundRuleTypes = {'AND', 'OR', 'NOT'};

void _validatePortableRuleExpr(String expr, {int depth = 0}) {
  check(depth <= 8);
  final trimmed = expr.trim();
  check(trimmed.isNotEmpty);
  final commaIdx = trimmed.indexOf(',');
  if (commaIdx < 0) {
    // Allow bare MATCH only? Require comma or MATCH.
    check(trimmed.toUpperCase() == 'MATCH');
    return;
  }
  final ruleType = trimmed.substring(0, commaIdx).trim().toUpperCase();
  if (_compoundRuleTypes.contains(ruleType)) {
    final rest = trimmed.substring(commaIdx + 1).trim();
    // Compound format: AND,((clause1),(clause2)),POLICY or NOT,((clause)),POLICY
    check(rest.startsWith('('));
    var paren = 0;
    var endIdx = -1;
    for (var i = 0; i < rest.length; i++) {
      final c = rest[i];
      if (c == '(') paren++;
      if (c == ')') {
        paren--;
        if (paren == 0) {
          endIdx = i;
          break;
        }
      }
    }
    check(endIdx > 1);
    final inner = rest.substring(1, endIdx).trim();
    // Split top-level parenthesized sub-clauses: (A,b),(C,d)
    var subParen = 0;
    var subStart = -1;
    var foundAny = false;
    for (var i = 0; i < inner.length; i++) {
      final c = inner[i];
      if (c == '(') {
        if (subParen == 0) subStart = i + 1;
        subParen++;
      } else if (c == ')') {
        subParen--;
        check(subParen >= 0);
        if (subParen == 0 && subStart >= 0) {
          foundAny = true;
          _validatePortableRuleExpr(
            inner.substring(subStart, i),
            depth: depth + 1,
          );
          subStart = -1;
        }
      } else if (subParen == 0 && c != ',' && c != ' ') {
        throw const FormatException('复合规则子句格式无效');
      }
    }
    check(subParen == 0 && foundAny);
    return;
  }
  check(_allowedPortableRuleTypes.contains(ruleType));
}

bool _isPrivateOrSpecialIpLiteral(InternetAddress ip) {
  if (ip.isLoopback || ip.isLinkLocal || ip.isMulticast) return true;
  final b = ip.rawAddress;
  if (b.length == 4) {
    if (b[0] == 0) return true;
    if (b[0] == 10) return true;
    if (b[0] == 100 && b[1] >= 64 && b[1] <= 127) return true;
    if (b[0] == 127) return true;
    if (b[0] == 169 && b[1] == 254) return true;
    if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
    if (b[0] == 192 && b[1] == 168) return true;
    if (b[0] == 198 && (b[1] == 18 || b[1] == 19)) return true;
    if (b[0] >= 240) return true;
    return false;
  }
  if (b.length == 16) {
    final allZero = b.every((x) => x == 0);
    if (allZero) return true;
    if ((b[0] & 0xfe) == 0xfc) return true; // fc00::/7 ULA
    if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return true; // fe80::/10
    final isMapped = b.take(10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
    if (isMapped) {
      return _isPrivateOrSpecialIpLiteral(
        InternetAddress.fromRawAddress(Uint8List.fromList(b.sublist(12, 16))),
      );
    }
  }
  return false;
}

void _validateProviderUrl(String rawUrl) {
  final uri = Uri.tryParse(rawUrl.trim());
  check(
    uri != null &&
        uri.isScheme('https') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment,
  );
  final host = uri!.host.toLowerCase().replaceAll('[', '').replaceAll(']', '');
  check(host != 'localhost' && !host.endsWith('.localhost'));
  final ip = InternetAddress.tryParse(host);
  if (ip != null) {
    check(!_isPrivateOrSpecialIpLiteral(ip));
  }
}

void _safeString(String s) {
  check(
    s.length <= 65536 &&
        !s.contains('\u0000') &&
        !s.contains('\\') &&
        !RegExp(
          r'(^|[/\\])\.\.([/\\]|$)|file:|^[a-z]:/|^/(data|sdcard|storage|home|Users|etc|proc|sys|var|tmp|opt|root|mnt|dev)/|^~/|^//',
          caseSensitive: false,
        ).hasMatch(s),
  );
}

void _walk(Object? v, {bool inProviders = false, bool inRules = false}) {
  if (v is Map) {
    for (final e in v.entries) {
      check(e.key is String);
      final key = (e.key as String).toLowerCase().replaceAll('_', '-');
      _safeString(key);
      check(
        !_denied.contains(key) &&
            !key.contains('script') &&
            !key.contains('controller') &&
            !key.contains('package') &&
            !key.endsWith('-file') &&
            !key.endsWith('-path'),
      );
      if (key == 'path') {
        check(
          e.value is String &&
              (e.value as String).startsWith('/') &&
              (e.value as String).length < 256 &&
              !v.containsKey('behavior') &&
              !v.containsKey('url') &&
              !v.containsKey('type'),
        );
      }
      if (inProviders && key == 'url') {
        check(e.value is String);
        _validateProviderUrl(e.value as String);
      }
      final nextInProviders =
          inProviders || key == 'proxy-providers' || key == 'rule-providers';
      final nextInRules =
          key == 'rules' ||
          key == 'prepend-rules' ||
          key == 'append-rules' ||
          (inRules && key == 'sub-rules');
      _walk(
        e.value,
        inProviders: nextInProviders,
        inRules: nextInRules || key == 'sub-rules',
      );
    }
  } else if (v is List) {
    for (final e in v) {
      if (inRules && e is String) {
        _safeString(e);
        _validatePortableRuleExpr(e);
      } else {
        _walk(e, inProviders: inProviders, inRules: inRules);
      }
    }
  } else if (v is String) {
    _safeString(v);
  }
}

void _inspectYaml(Object? x) {
  if (x is Map) {
    for (final entry in x.entries) {
      check(entry.key is String);
      final k = entry.key.toString().toLowerCase();
      check(
        !{
          'script',
          'scripts',
          'js',
          'external-ui',
          'external-ui-url',
        }.contains(k),
      );
      if (k == 'path' || k.endsWith('-path') || k.endsWith('-file')) {
        final value = entry.value;
        check(value is String);
        _safeString(value);
        check(!value.startsWith('//') && !value.contains('..'));
      }
      _inspectYaml(entry.value);
    }
  } else if (x is List) {
    for (final item in x) {
      _inspectYaml(item);
    }
  }
}

void validateYaml(String s, {required bool portable}) {
  check(s.isNotEmpty && s.length <= 2097152 && !s.contains('\u0000'));
  final parser = Parser(s);
  var depth = 0, events = 0;
  while (true) {
    final e = parser.parse();
    check(++events <= 90000 && e is! AliasEvent);
    if (e is MappingStartEvent) check(e.anchor == null && e.tag == null);
    if (e is SequenceStartEvent) check(e.anchor == null && e.tag == null);
    if (e is ScalarEvent) {
      check(
        e.anchor == null &&
            (e.tag == null || e.tag == '!') &&
            e.value.length <= 65536,
      );
    }
    if (e is MappingStartEvent || e is SequenceStartEvent) check(++depth <= 32);
    if (e.type == EventType.mappingEnd || e.type == EventType.sequenceEnd) {
      depth--;
    }
    if (e.type == EventType.streamEnd) break;
  }
  final m = loadYaml(s);
  check(m is YamlMap && m.isNotEmpty);
  _inspectYaml(m);
  if (portable) {
    check(!s.contains('#') && !s.contains('\\'));
    check((m as YamlMap).keys.every(_top.contains));
    _walk(m);
  }
}

void _fields(Json v, Set<String> keys) {
  check(v.length == keys.length && v.keys.every(keys.contains));
}

void validate(Kind kind, String id, Json value, {required bool sync}) {
  check(_id.hasMatch(id));
  if (kind == Kind.setting) {
    _fields(value, {'value'});
    check(sharedOptions[id]?.contains(value['value']) == true);
    return;
  }
  final label = value['name'] as String;
  check(label.trim().isNotEmpty && label.length <= 200);
  if (sync) _safeString(label);
  switch (kind) {
    case Kind.setting:
      return;
    case Kind.favorite:
      _fields(value, {'name'});
    case Kind.selection:
      _fields(value, {'name', 'node'});
      _safeString(value['node'] as String);
    case Kind.resource:
      check(
        !sync &&
            RegExp(r'^[\w-]{1,80}\.(txt|mrs|dat|png|yaml)$').hasMatch(label),
      );
      _fields(value, {'name', 'bytes'});
      final data = base64Decode(value['bytes'] as String);
      check(data.isNotEmpty && data.length <= 8388608);
      if (label.endsWith('.yaml')) {
        validateYaml(utf8.decode(data), portable: false);
      }
    case Kind.subscription:
      _fields(value, {'name', 'url', 'yaml'});
      final uri = Uri.parse(value['url'] as String);
      check(
        (uri.isScheme('https') || (!sync && uri.isScheme('http'))) &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty &&
            !uri.hasFragment &&
            uri.toString().length <= 4096,
      );
      validateYaml(value['yaml'], portable: sync);
    case Kind.rules:
    case Kind.yaml:
    case Kind.override:
      _fields(value, {'name', 'yaml'});
      validateYaml(value['yaml'], portable: sync);
  }
}

class RecordItem {
  RecordItem(
    this.kind,
    this.id,
    Json? data,
    Map<String, int> clock, {
    bool sync = false,
  }) : value = data == null
           ? null
           : Map.unmodifiable({
               for (final k in data.keys.toList()..sort()) k: data[k],
             }),
       version = Map.unmodifiable({
         for (final k in clock.keys.toList()..sort()) k: clock[k]!,
       }) {
    check(
      _id.hasMatch(id) &&
          clock.isNotEmpty &&
          clock.length <= 64 &&
          (!sync || kind != Kind.resource),
    );
    for (final e in clock.entries) {
      check(_id.hasMatch(e.key) && e.value > 0 && e.value < 9007199254740991);
    }
    if (data != null) validate(kind, id, data, sync: sync);
    if (sync && kind == Kind.setting) check(sharedOptions.containsKey(id));
  }
  final Kind kind;
  final String id;
  final Json? value;
  final Map<String, int> version;
  String get key => '${kind.name}:$id';
  bool get deleted => value == null;
  late final bool shareable = _canShare();
  bool _canShare() {
    if (kind == Kind.resource) return false;
    try {
      if (value != null) validate(kind, id, value!, sync: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  late final String hash = digest(
    value == null
        ? null
        : (value!.keys.toList()..sort()).map((k) => [k, value![k]]).toList(),
  );
  Json toJson() => {'kind': kind.name, 'id': id, 'v': version, 'data': value};
  factory RecordItem.parse(Json m, {required bool sync}) {
    _fields(m, {'kind', 'id', 'v', 'data'});
    return RecordItem(
      Kind.values.byName(m['kind']),
      m['id'],
      m['data'],
      Map<String, int>.from(m['v']),
      sync: sync,
    );
  }
  bool covers(RecordItem other) =>
      other.version.entries.every((e) => (version[e.key] ?? 0) >= e.value);
  RecordItem join(RecordItem? other, Json? data, [String? actor]) {
    final next = {...version};
    for (final e in other?.version.entries ?? const <MapEntry<String, int>>[]) {
      if (e.value > (next[e.key] ?? 0)) next[e.key] = e.value;
    }
    if (actor != null) next[actor] = (next[actor] ?? 0) + 1;
    return RecordItem(kind, id, data, next);
  }
}

Map<String, RecordItem> parseItems(Json doc, {required bool sync}) {
  _fields(doc, {'version', 'items'});
  check(
    doc['version'] == 1 && doc['items'] is List && doc['items'].length <= 5000,
  );
  final result = <String, RecordItem>{};
  for (final raw in doc['items']) {
    final item = RecordItem.parse(raw, sync: sync);
    check(!result.containsKey(item.key));
    result[item.key] = item;
  }
  return result;
}

Json packet(Iterable<RecordItem> records) => {
  'version': 1,
  'items': records.map((e) => e.toJson()).toList(),
};

class Vault {
  Vault._(this.disk, this.box, this.actor);
  final AtomicFile disk;
  final CipherBox box;
  final String actor;
  Map<String, RecordItem> _items = {}, _pending = {};
  Json _local = {};
  Map<String, RecordItem> get items => Map.unmodifiable(_items);
  Map<String, RecordItem> get pending => Map.unmodifiable(_pending);
  Json get local => Map.unmodifiable(_local);
  void Function()? onChanged;
  bool _busy = false;
  File get snapshot => File('${disk.file.path}.snapshot');
  Future<List<RecordItem>> previewSnapshot() async {
    final payload = await box.open(
      await bounded(snapshot.openRead()),
      'snapshot',
    );
    return parseItems(
      payload,
      sync: false,
    ).values.where((x) => !x.deleted).toList();
  }

  static Future<Vault> unlock(File file, String password) async {
    final store = AtomicFile(file);
    if (!store.exists) {
      final v = Vault._(store, await CipherBox.derive(password), token());
      await v._save({}, {}, {});
      return v;
    }
    for (final f in [file, store.previous]) {
      if (!f.existsSync()) continue;
      try {
        final bytes = await bounded(f.openRead());
        final key = await CipherBox.derive(password, existing: bytes);
        final raw = await key.open(bytes, 'vault');
        check(raw['version'] == 1 && _id.hasMatch(raw['actor']));
        final v = Vault._(store, key, raw['actor']);
        v._items = parseItems(raw['main'], sync: false);
        v._pending = parseItems(raw['pending'], sync: true);
        v._local = raw['local'];
        if (f.path == store.previous.path) {
          v._local.remove('peers');
          v._local.remove('identity');
          v._local['recovered'] = true;
          v._local['davNeedsVerify'] = true;
          store.recover(await key.seal({...raw, 'local': v._local}, 'vault'));
        }
        return v;
      } catch (_) {
        continue;
      }
    }
    throw const FormatException('口令错误或数据已损坏');
  }

  Future<void> _save(
    Map<String, RecordItem> next,
    Map<String, RecordItem> pending,
    Json local, {
    void Function()? fault,
  }) async {
    if (_busy) throw StateError('正在保存，请重试');
    _busy = true;
    try {
      check(next.length <= 5000 && pending.length <= 5000);
      final bytes = await box.seal({
        'version': 1,
        'actor': actor,
        'main': packet(next.values),
        'pending': packet(pending.values),
        'local': local,
      }, 'vault');
      if (!identical(next, _items) && _items.isNotEmpty) {
        AtomicFile(snapshot)
            .recover(await box.seal(packet(_items.values), 'snapshot'));
      }
      disk.write(bytes, beforeCommit: fault);
      _items = next;
      _pending = pending;
      _local = local;
      onChanged?.call();
    } finally {
      _busy = false;
    }
  }

  Future<void> metadata(Json changes) =>
      _save(_items, _pending, {..._local, ...changes});
  Future<void> put(Kind kind, String id, Json? data) =>
      edit([(kind, id, data)]);
  Future<void> edit(
    List<(Kind, String, Json?)> changes, {
    void Function()? fault,
  }) async {
    final next = {..._items};
    for (final (kind, id, value) in changes) {
      final candidate = RecordItem(kind, id, value, {actor: 1});
      final old = next[candidate.key];
      if (old?.hash == candidate.hash) continue;
      next[candidate.key] = old == null
          ? candidate
          : old.join(null, value, actor);
    }
    if (next.entries.any((e) => e.value != _items[e.key])) {
      await _save(next, _pending, _local, fault: fault);
    }
  }

  Iterable<RecordItem> get portable => _items.values.where((x) => x.shareable);
  Json get summary => {for (final x in portable) x.key: digest(x.toJson())};
  Json delta(Json known) =>
      packet(portable.where((x) => known[x.key] != digest(x.toJson())));
  Vault stage(Json incoming) {
    final staged = Vault._(disk, box, actor);
    staged._base = _items;
    staged._priorPending = _pending;
    final next = {..._items}, waiting = {..._pending};
    var changed = false;
    for (final remote in parseItems(incoming, sync: true).values) {
      final here = next[remote.key];
      if (here != null && here.covers(remote)) {
        check(!remote.covers(here) || here.hash == remote.hash);
        continue;
      }
      final prior = waiting[remote.key];
      if (prior != null) {
        if (prior.covers(remote)) {
          check(!remote.covers(prior) || prior.hash == remote.hash);
          continue;
        }
        if (!remote.covers(prior)) {
          // 3-way concurrent conflict: preserve conflict deterministically
          // without aborting sync for the rest of the vault (T4-P2-10).
          final mergedPrior = prior.join(remote, remote.value);
          if (prior.hash == remote.hash ||
              digest(remote.toJson()).compareTo(digest(prior.toJson())) > 0) {
            waiting[remote.key] = mergedPrior;
          } else {
            waiting[remote.key] = prior.join(remote, prior.value);
          }
          changed = true;
          continue;
        }
      }
      changed = true;
      if (here != null && here.hash == remote.hash) {
        next[remote.key] = here.join(remote, here.value);
        waiting.remove(remote.key);
      } else if ((remote.deleted && here != null) ||
          (here != null && !remote.covers(here))) {
        waiting[remote.key] = remote;
      } else {
        next[remote.key] = remote;
        waiting.remove(remote.key);
      }
    }
    staged._items = changed ? next : _items;
    staged._pending = changed ? waiting : _pending;
    return staged;
  }

  Map<String, RecordItem>? _base, _priorPending;
  Future<void> commit(Vault staged, {void Function()? fault}) async {
    check(
      identical(staged._base, _items) &&
          identical(staged._priorPending, _pending),
    );
    if (!identical(staged._items, _items)) {
      await _save(staged._items, staged._pending, _local, fault: fault);
    }
  }

  Future<void> merge(Json incoming, {void Function()? fault}) async {
    await commit(stage(incoming), fault: fault);
  }

  Future<void> resolve(String key, {required bool accept}) async {
    final other = _pending[key]!, current = _items[key]!;
    await _save(
      {
        ..._items,
        key: current.join(other, accept ? other.value : current.value, actor),
      },
      {..._pending}..remove(key),
      _local,
    );
  }

  Future<Uint8List> backup(Set<Kind> selected, String pass) async {
    final data = _items.values.where(
      (x) => selected.contains(x.kind) && !x.deleted,
    );
    check(data.isNotEmpty);
    return (await CipherBox.derive(pass)).seal(packet(data), 'backup');
  }

  static Future<List<RecordItem>> preview(List<int> bytes, String pass) async {
    final key = await CipherBox.derive(pass, existing: bytes);
    final result = parseItems(
      await key.open(bytes, 'backup'),
      sync: false,
    ).values;
    check(result.isNotEmpty && !result.any((x) => x.deleted));
    return result.toList();
  }

  Future<void> restore(
    Iterable<RecordItem> selected, {
    void Function()? fault,
  }) async {
    check(selected.isNotEmpty && !selected.any((x) => x.deleted));
    await edit([
      for (final x in selected) (x.kind, x.id, x.value),
    ], fault: fault);
  }
}

String? extractRules(String text) {
  validateYaml(text, portable: false);
  final map = loadYaml(text) as YamlMap;
  final rules = {
    for (final k in ['rules', 'rule-providers', 'sub-rules'])
      if (map.containsKey(k)) k: map[k],
  };
  return rules.isEmpty ? null : jsonEncode(rules);
}
