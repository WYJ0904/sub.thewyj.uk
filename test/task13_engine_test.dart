import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/task13/storage.dart';
import 'package:thewyj_ui_prototype/task13/records.dart';
import 'package:thewyj_ui_prototype/task13/lan.dart';
import 'package:thewyj_ui_prototype/task13/dav.dart';

void main() {
  final pass = token(), secret = token();
  late Directory dir;
  File file(String name) => File('${dir.path}/$name');
  late Vault a, b;
  final sub = <String, dynamic>{
    'name': 'demo',
    'url': 'https://demo.invalid/$secret',
    'yaml': 'proxies: []\nrules: [MATCH]',
  };
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sync13-');
    a = await Vault.unlock(file('a'), pass);
    b = await Vault.unlock(file('b'), pass);
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  test(
    'settings: defaults, migration, isolation, unknown keys, crash fallback',
    () {
      final fileA = AtomicFile(file('prefs'));
      final settings = Preferences(fileA, android: false)..load();
      expect(settings['mode'], 'pro');
      final phone = Preferences(AtomicFile(file('other')), android: true)
        ..load();
      expect(phone['mode'], 'simple');
      fileA.file.writeAsStringSync(
        '{"version":1,"ui_mode":"simple","extra":42,"shared":{"future":3}}',
      );
      settings.load();
      expect(settings['mode'], 'simple');
      settings.update({'theme': 'dark', 'mode': 'pro', 'launch': true});
      final migrated = Preferences(fileA, android: true)..load();
      expect(migrated['mode'], 'simple');
      expect(migrated['theme'], 'dark');
      expect(migrated.shared.containsKey('launch'), isFalse);
      expect(
        jsonDecode(
          fileA.file.readAsStringSync(),
        )['payload']['shared']['future'],
        3,
      );
      expect(jsonDecode(fileA.file.readAsStringSync())['payload']['extra'], 42);
      settings.update({'theme': 'light'});
      fileA.file.writeAsStringSync('invalid');
      settings.load();
      expect(settings['theme'], 'dark');
      expect(() => settings.update({'vpn': true}), throwsFormatException);
    },
  );
  test('encrypted selective export, wrong password, tampering, rollback and restart', () async {
    await a.edit([
      (Kind.subscription, 'one', sub),
      (
        Kind.resource,
        'img',
        {
          'name': 'test.txt',
          'bytes': base64Encode([1]),
        },
      ),
      (Kind.setting, 'theme', {'value': 'dark'}),
    ]);
    final data = await a.backup({Kind.subscription, Kind.setting}, pass);
    expect(latin1.decode(data).contains(secret), isFalse);
    expect(
      latin1.decode(file('a').readAsBytesSync()).contains(secret),
      isFalse,
    );
    await expectLater(Vault.preview(data, token()), throwsA(anything));
    final list = await Vault.preview(data, pass);
    expect(list.length, 2);
    await b.restore(list.take(1));
    expect(b.items.length, 1);
    await expectLater(
      b.restore(list, fault: () => throw const FileSystemException()),
      throwsA(isA<FileSystemException>()),
    );
    expect(b.items.length, 1);
    expect((await Vault.unlock(file('b'), pass)).items.length, 1);
    expect(file('b.previous').existsSync(), isTrue);
    expect((await b.previewSnapshot()).length, 1);
    data.last ^= 1;
    await expectLater(Vault.preview(data, pass), throwsA(anything));
    await expectLater(
      Vault.preview([80, 75, 3, 4], pass),
      throwsFormatException,
    );
  });
  test(
    'schema, traversal, aliases, nested YAML, executable and state rejected',
    () async {
      expect(
        () => parseItems({'version': 2, 'items': []}, sync: true),
        throwsFormatException,
      );
      expect(
        () => RecordItem(
          Kind.resource,
          'img',
          {'name': '../test.txt', 'bytes': 'MA=='},
          {'a': 1},
        ),
        throwsFormatException,
      );
      for (final s in [
        'a: &a [*a]',
        'a: !!str x',
        'proxies: ${'[' * 40}x${']' * 40}',
        'tun: {enable: true}',
        'proxies: []\nscript: {}',
        'proxy-providers: {a: {path: ../../x}}',
        'rules: [PROCESS-NAME,foo]',
        'proxies: []\nexternal-controller: localhost:9876',
      ]) {
        expect(
          () => validateYaml(s, portable: true),
          throwsA(anything),
          reason: s,
        );
      }
      for (final k in [
        'vpn',
        'tun',
        'systemProxy',
        'permission',
        'port',
        'traffic',
        'auth',
        'androidPackages',
        'path',
        'mode',
      ]) {
        expect(
          () => RecordItem(
            Kind.setting,
            k,
            {'value': true},
            {'a': 1},
            sync: true,
          ),
          throwsFormatException,
        );
      }
      await expectLater(
        a.put(Kind.yaml, 'bad', {'name': 'x', 'yaml': 'x' * 2097153}),
        throwsFormatException,
      );
      await a.put(Kind.yaml, 'local', {
        'name': 'device',
        'yaml': 'tun: {enable: true}',
      });
      expect(a.summary.keys, isNot(contains('yaml:local')));
      await a.put(Kind.resource, 'img', {'name': 'image.png', 'bytes': 'AQ=='});
      expect(a.summary.keys, isNot(contains('resource:img')));
    },
  );
  test('two writers, explicit conflict resolution, tombstone approval, idempotence', () async {
    await a.put(Kind.subscription, 'one', sub);
    await b.merge(a.delta(b.summary));
    await a.put(Kind.setting, 'theme', {'value': 'light'});
    await b.put(Kind.setting, 'theme', {'value': 'system'});
    await a.merge(b.delta(a.summary));
    expect(a.pending.length, 1);
    await a.resolve('setting:theme', accept: true);
    await b.merge(a.delta(b.summary));
    expect(b.pending, isEmpty);
    final before = b.summary;
    await b.merge(a.delta({}));
    expect(b.summary, before);
    await a.put(Kind.subscription, 'one', null);
    await b.merge(a.delta(b.summary));
    expect(b.items['subscription:one']!.deleted, isFalse);
    await b.resolve('subscription:one', accept: true);
    expect(b.items['subscription:one']!.deleted, isTrue);
    await a.merge(b.delta(a.summary));
    expect(a.delta(b.summary)['items'], isEmpty);
  });
  test('real loopback TLS, confirmation, expiry, pin, replay, offline retry, revocation', () async {
    String? sas;
    final host = Lan(a, (id, code) async {
      sas = code;
      return true;
    });
    final peer = Lan(b, (id, code) async => true);
    addTearDown(host.close);
    addTearDown(peer.close);
    expect(privateAddress(InternetAddress.anyIPv4), isFalse);
    expect(privateAddress(InternetAddress('192.0.2.1')), isFalse);
    await host.listen(InternetAddress.loopbackIPv4);
    final expired = host.invite(ttl: Duration.zero);
    await expectLater(peer.pair(expired), throwsA(anything));
    final code = host.invite();
    await expectLater(
      peer.pair(code.replaceFirst(code.split('/')[1], 'X' * 44)),
      throwsA(anything),
    );
    final deny = Lan(b, (id, code) async => false);
    await expectLater(deny.pair(code), throwsA(anything));
    expect(host.peers, isEmpty);
    final finalCode = host.invite();
    final id = await peer.pair(finalCode);
    expect(sas, isNotEmpty);
    await expectLater(peer.pair(finalCode), throwsA(anything));
    await a.put(Kind.favorite, 'node', {'name': 'demo'});
    await peer.sync(id);
    expect(b.items.containsKey('favorite:node'), isTrue);
    final port = host.port;
    await host.close();
    var attempts = 0;
    await retrySync(() async {
      if (++attempts == 2) {
        await host.listen(InternetAddress.loopbackIPv4, port: port);
      }
      await peer.sync(id);
    }, delay: const Duration(milliseconds: 50));
    expect(attempts, 2);
    await host.forget(b.actor);
    await expectLater(peer.sync(id), throwsA(anything));
  });
  test('WsgiDAV HTTPS Basic, encrypted PUT, GET, 304, faults, tamper, no credential logs', () async {
    final env = <String, String>{};
    final existingPyPath = Platform.environment['PYTHONPATH'] ?? '';
    final pinnedDir = Platform.environment['TASK13_DAV_PYTHONPATH'] ??
        r'C:\dev\wyj-ref13-dav';
    if (existingPyPath.isEmpty && Directory(pinnedDir).existsSync()) {
      env['PYTHONPATH'] = pinnedDir;
    }
    final server = await Process.start(
      'py',
      ['tool/task13_dav.py'],
      environment: env.isEmpty ? null : env,
    );
    final lines = StreamIterator(
      server.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    addTearDown(() async {
      server.stdin.writeln('exit');
      await server.stdin.close();
      await server.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          server.kill();
          return -1;
        },
      );
    });
    expect(await lines.moveNext(), isTrue);
    final fixture = jsonDecode(lines.current);
    final uri = Uri.parse('https://127.0.0.1:${fixture['port']}/');
    final trust = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificates(fixture['cert']);
    WebDav client(Vault v, {bool trusted = true}) => WebDav(
      v,
      uri,
      'group/one',
      'fixture',
      fixture['password'],
      pass,
      trust: trusted ? trust : null,
    );
    await expectLater(
      client(a, trusted: false).test(),
      throwsA(isA<HandshakeException>()),
    );
    final first = client(a), second = client(b);
    Future<void> inject(String verb) async {
      server.stdin.writeln(verb);
      expect(await lines.moveNext(), isTrue);
    }

    await first.test();
    await a.put(Kind.subscription, 'cloud', sub);
    await inject('PUT');
    await expectLater(first.sync(), throwsA(isA<DavFailure>()));
    await inject('');
    expect(await first.sync(), '已上传');
    final blob = File('${fixture['root']}/group/one/data-v1.wyj');
    expect(latin1.decode(blob.readAsBytesSync()).contains(secret), isFalse);
    final logs = <String>[];
    await runZoned(
      () async {
        await inject('GET');
        await expectLater(second.sync(), throwsA(isA<DavFailure>()));
        await inject('');
        expect(await second.sync(), '已核对');
        expect(
          b.items['subscription:cloud']!.value!['url'] == sub['url'],
          isTrue,
        );
        expect(await second.sync(), '无变化');
        await a.put(Kind.favorite, 'fresh', {'name': 'new remote'});
        await first.sync();
        await b.put(Kind.favorite, 'local', {'name': 'new local'});
        final snapshot = b.summary;
        await inject('PUT');
        await expectLater(second.sync(), throwsA(isA<DavFailure>()));
        expect(b.summary, snapshot);
        await inject('');
        await second.sync();
        expect(b.items.containsKey('favorite:fresh'), isTrue);
        final bytes = blob.readAsBytesSync();
        bytes.last ^= 1;
        blob.writeAsBytesSync(bytes);
        final before = b.summary;
        await expectLater(client(b).sync(), throwsA(anything));
        expect(before, b.summary);
      },
      zoneSpecification: ZoneSpecification(
        print: (z, p, s, line) => logs.add(line),
      ),
    );
    for (final needle in [secret, pass, fixture['password']]) {
      expect(logs.join().contains(needle), isFalse);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
