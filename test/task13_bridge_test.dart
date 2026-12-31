import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/task13/records.dart';
import 'package:thewyj_ui_prototype/task13/storage.dart';

void main() {
  test('Task09 profile manager, explicit import, JS exclusion, no connection change', () async {
    final dir = await Directory.systemTemp.createTemp('bridge-');
    final app = PrototypeState(
      initialSysProxy: false,
      initialTun: false,
      initialAndroidVpn: false,
      preferencesStore: InMemoryUiPreferencesStore(),
    );
    final pm = ProfileManager(
      storageDir: '${dir.path}/profiles',
      enableAutoUpdateTimer: false,
    );
    app.profileManager = pm;
    final hub = SettingsHub(app, dir);
    addTearDown(() async {
      hub.dispose();
      app.dispose();
      await dir.delete(recursive: true);
    });
    await pm.initialize();
    await pm.importFromText(
      text: 'proxies: []\nrules:\n  - MATCH,DIRECT\n',
      name: 'Local',
    );
    await pm.addOverride(
      name: 'never',
      type: ConfigOverrideType.jsScript,
      scope: ConfigOverrideScope.global,
      content: 'function main(config){return config;}',
    );
    final pass = token();
    await hub.unlock(pass, (_, _) async => false);
    await hub.collect(Kind.values.toSet());
    await hub.collect(Kind.values.toSet());
    final v = hub.vault!;
    expect(v.items.values.where((x) => x.kind == Kind.override), isEmpty);
    expect(v.items.values.where((x) => x.kind == Kind.rules).length, 1);
    expect(
      v.items.values.where((x) => x.kind == Kind.setting).length,
      sharedOptions.length,
    );
    final other = await Vault.unlock(File('${dir.path}/other'), pass);
    await other.merge(v.delta({}));
    final loaded = other.items.values.singleWhere((x) => x.kind == Kind.yaml);
    expect(pm.profiles.length, 1);
    await hub.apply(loaded);
    expect(pm.profiles.length, 2);
    expect(
      app.systemProxyEnabled || app.tunEnabled || app.androidVpnEnabled,
      isFalse,
    );
    expect(pm.overrides.single.isTrusted, isFalse);
    await v.metadata({
      'peers': {
        'fixture': {'secret': token()},
      },
    });
    await v.metadata({
      'history': ['ok'],
    });
    await hub.lock();
    hub.file.writeAsStringSync('broken');
    final recovered = await Vault.unlock(hub.file, pass);
    expect(recovered.local.containsKey('peers'), isFalse);
    expect(recovered.local['recovered'], isTrue);
  });
}
