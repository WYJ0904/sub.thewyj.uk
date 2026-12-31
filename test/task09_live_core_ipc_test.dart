import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/node_preferences.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';

void main() {
  test(
    'LIVE Task 09 FlClashCore IPC: config.validate, shareLink codec, proxy.definition & automatic rollback',
    () async {
      if (!Platform.isWindows) return;
      const corePath = r'C:\dev\flclash-portable-test\FlClashCore.exe';
      if (!File(corePath).existsSync()) {
        markTestSkipped('Locked FlClashCore.exe not found at $corePath');
        return;
      }

      final tempDir = await Directory.systemTemp.createTemp('thewyj_t09_live_');
      final storageDir = Directory('${tempDir.path}\\profiles_store');
      await storageDir.create(recursive: true);

      final goodYaml = '''
mixed-port: 17897
allow-lan: false
bind-address: 127.0.0.1
mode: rule
log-level: info
ipv6: false
external-controller: ""
tun:
  enable: false
proxies:
  - name: "Demo-SS"
    type: ss
    server: 198.51.100.50
    port: 8388
    cipher: aes-256-gcm
    password: controlled-test-pass
proxy-groups:
  - name: "Proxy"
    type: select
    proxies:
      - "Demo-SS"
      - DIRECT
rules:
  - MATCH,Proxy
''';
      final goodFile = File('${tempDir.path}\\good.yaml');
      await goodFile.writeAsString(goodYaml);
      final badSyntaxFile = File('${tempDir.path}\\bad_syntax.yaml');
      await badSyntaxFile.writeAsString('proxies:\n  - name: [unclosed\n');
      final badProtoFile = File('${tempDir.path}\\bad_proto.yaml');
      await badProtoFile.writeAsString('proxies:\n  - name: broken\n    type: unknown_proto_xyz\n');

      final backend = FlClashCoreDesktopBackend(defaultCorePath: corePath);
      final sm = FlagGlobeStateMachine();
      final ctrl = CoreSessionController(
        backend: backend,
        stateMachine: sm,
        isolatedConfig: IsolatedCoreConfig(
          homeDir: tempDir.path,
          mixedPort: 17897,
          configYamlPath: goodFile.path,
        ),
        nodePrefsStore: InMemoryNodePrefsStore(),
      );
      final pm = ProfileManager(
        storageDir: storageDir.path,
        coreSession: ctrl,
        enableAutoUpdateTimer: false,
      );
      int? spawnedPid;

      try {
        await pm.initialize();
        expect(await ctrl.startCore(initialMode: MihomoMode.rule), isTrue);
        spawnedPid = backend.corePid;

        // 1) Real config.validate (catches malformed YAML syntax)
        expect(await backend.validateConfigFile(goodFile.path), isNull);
        final invalidMsg = await backend.validateConfigFile(badSyntaxFile.path);
        expect(invalidMsg, isNotNull);
        // ignore: avoid_print
        print('[LIVE T09] config.validate: good=OK, bad="$invalidMsg"');

        // 2) Real shareLink.encode & shareLink.decode roundtrip via FlClashCore.exe
        final encoded = await backend.encodeShareLinks([
          {
            'name': 'Core-SS',
            'type': 'ss',
            'server': '198.51.100.51',
            'port': 8388,
            'cipher': 'aes-256-gcm',
            'password': 'controlled-test-pass',
          },
        ]);
        expect(encoded.length, 1);
        expect(encoded.first, startsWith('ss://'));
        final decoded = await backend.decodeShareLinks(encoded);
        expect(decoded.first.first['name'], 'Core-SS');
        expect(decoded.first.first['type'], 'ss');
        // ignore: avoid_print
        print('[LIVE T09] shareLink roundtrip OK: type=${decoded.first.first['type']}');

        // 3) Real proxy.definition
        final def = await backend.getProxyDefinition('Demo-SS');
        expect(def, isNotNull);
        expect(def!['type'], 'ss');
        expect(def['port'], 8388);

        // 4) Automatic rollback when core rejects invalid proxy protocol during apply
        final profile = await pm.importFromText(text: goodYaml, name: 'RollbackTest');
        final badSave = await pm.saveProfileYaml(
          profileId: profile.id,
          newYaml: await badProtoFile.readAsString(),
          applyToCore: true,
        );
        expect(badSave.success, isFalse);
        expect(badSave.message, contains('回滚'));
        expect(await pm.readProfileYaml(profile.id), goodYaml.trim());
        // ignore: avoid_print
        print('[LIVE T09] automatic rollback verified: ${badSave.message}');
      } finally {
        pm.dispose();
        await ctrl.stopCore(reprobeDirectAfterStop: false);
        ctrl.dispose();
        sm.dispose();
        backend.dispose();
        if (spawnedPid != null) {
          final check = await Process.run('tasklist', ['/FI', 'PID eq $spawnedPid', '/NH']);
          expect(check.stdout.toString(), isNot(contains('$spawnedPid')));
        }
        try {
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
