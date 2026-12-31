import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/secure_credential_store.dart';
import 'package:thewyj_ui_prototype/core/substore_engine.dart';

class _TestOsCredentialStore implements SecureCredentialStore {
  _TestOsCredentialStore({this.available = true});

  final bool available;
  static const String _prefix = 'testenc1:';

  @override
  bool get isHardwareOrOsProtected => available;

  @override
  String get backendLabel => available ? 'TestOS-Sealed' : 'Unavailable';

  @override
  Future<String?> protect(String plaintext) async {
    if (!available) return null;
    return '$_prefix${base64Encode(utf8.encode(plaintext.split('').reversed.join()))}';
  }

  @override
  Future<String?> unprotect(String sealedValue) async {
    if (!available || !sealedValue.startsWith(_prefix)) return null;
    try {
      final decoded = utf8.decode(
        base64Decode(sealedValue.substring(_prefix.length)),
      );
      return decoded.split('').reversed.join();
    } catch (_) {
      return null;
    }
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('meridian_p32_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('RemoteSubStoreSettings and SubStoreSource toJson redact secrets', () {
    const token = 'tok_synthetic_p32_never_leak_987';
    const inline = 'ss://YWVzLTI1Ni1nY206c2VjcmV0@example.invalid:8388#Sample';

    const settings = RemoteSubStoreSettings(
      enabled: true,
      baseUrl: 'https://substore.example.invalid',
      apiToken: token,
    );
    final settingsJson = settings.toJson();
    expect(settingsJson['apiToken'], isEmpty);
    expect(settingsJson['hasApiToken'], isTrue);
    expect(jsonEncode(settingsJson), isNot(contains(token)));

    const source = SubStoreSource(
      id: 'src_1',
      label: 'Inline Sample',
      kind: SubStoreSourceKind.inlineText,
      inlineText: inline,
    );
    final sourceJson = source.toJson();
    expect(sourceJson['inlineText'], isEmpty);
    expect(sourceJson['hasInlineText'], isTrue);
    expect(jsonEncode(sourceJson), isNot(contains(inline)));
  });

  test('Encrypts apiToken and inlineText on disk, restores on restart, clears on empty', () async {
    const token = 'tok_p32_sample_alpha_112233';
    const inline = 'vless://11111111-2222-3333-4444-555555555555@node.example.invalid:443#Test';
    final store = _TestOsCredentialStore();

    final pm1 = ProfileManager(
      storageDir: tempDir.path,
      enableAutoUpdateTimer: false,
      credentialStore: store,
    );
    await pm1.initialize();

    await pm1.updateRemoteSubStoreSettings(
      const RemoteSubStoreSettings(
        enabled: true,
        baseUrl: 'https://remote.example.invalid',
        apiToken: token,
      ),
    );
    final recipe = SubStoreRecipe(
      id: 'ss_p32',
      name: 'Secret Inline Combo',
      sources: const [
        SubStoreSource(
          id: 'src_inline',
          label: 'Pasted',
          kind: SubStoreSourceKind.inlineText,
          inlineText: inline,
        ),
      ],
    );
    await pm1.saveRecipe(recipe);

    // Raw files on disk must NOT contain plaintext token or inlineText.
    final settingsFile = File('${tempDir.path}${Platform.pathSeparator}task09_settings.json');
    final recipesFile = File('${tempDir.path}${Platform.pathSeparator}substore_recipes.json');
    final rawSettings = await settingsFile.readAsString();
    final rawRecipes = await recipesFile.readAsString();
    expect(rawSettings, isNot(contains(token)));
    expect(rawSettings, contains('apiTokenEnc'));
    expect(rawRecipes, isNot(contains(inline)));
    expect(rawRecipes, contains('inlineTextEnc'));
    expect(pm1.workshopPersistenceState.remoteSubStore.secretProtection, SecretProtectionStatus.protected);
    expect(pm1.workshopPersistenceState.recipes.secretProtection, SecretProtectionStatus.protected);
    expect(jsonEncode(pm1.workshopPersistenceState.toJson()), isNot(contains(token)));
    expect(jsonEncode(pm1.workshopPersistenceState.toJson()), isNot(contains(inline)));
    expect(LogRedactor.redact('Bearer $token'), isNot(contains(token)));
    pm1.dispose();

    // Restart with a fresh manager and confirm decrypted values restore cleanly.
    final pm2 = ProfileManager(
      storageDir: tempDir.path,
      enableAutoUpdateTimer: false,
      credentialStore: store,
    );
    await pm2.initialize();
    expect(pm2.remoteSubStore.apiToken, token);
    expect(pm2.recipes.single.sources.single.inlineText, inline);

    // Clear credentials and confirm encrypted blobs are removed from disk.
    await pm2.updateRemoteSubStoreSettings(pm2.remoteSubStore.copyWith(apiToken: ''));
    await pm2.saveRecipe(
      pm2.recipes.single.copyWith(
        sources: [pm2.recipes.single.sources.single.copyWith(inlineText: '')],
      ),
    );
    final clearedSettings = await settingsFile.readAsString();
    final clearedRecipes = await recipesFile.readAsString();
    expect(clearedSettings, isNot(contains('apiTokenEnc')));
    expect(clearedSettings, isNot(contains(token)));
    expect(clearedRecipes, isNot(contains('inlineTextEnc')));
    expect(clearedRecipes, isNot(contains(inline)));
    expect(pm2.workshopPersistenceState.remoteSubStore.secretProtection, SecretProtectionStatus.none);
    expect(pm2.workshopPersistenceState.recipes.secretProtection, SecretProtectionStatus.none);
    pm2.dispose();
  });

  test('Migrates legacy plaintext token and inlineText to sealed storage on load', () async {
    const legacyToken = 'legacy_plain_token_p32_xyz';
    const legacyInline = 'trojan://legacy-pass@legacy.example.invalid:443#Old';

    final settingsFile = File('${tempDir.path}${Platform.pathSeparator}task09_settings.json');
    final recipesFile = File('${tempDir.path}${Platform.pathSeparator}substore_recipes.json');
    await settingsFile.writeAsString(jsonEncode({
      'geo': {'autoUpdate': false, 'intervalHours': 24, 'urls': {}},
      'remoteSubStore': {
        'enabled': true,
        'baseUrl': 'https://legacy.example.invalid',
        'apiToken': legacyToken,
        'timeoutSeconds': 10,
      },
    }));
    await recipesFile.writeAsString(jsonEncode([
      {
        'id': 'ss_legacy',
        'name': 'Legacy',
        'sources': [
          {
            'id': 's_old',
            'label': 'Old',
            'kind': 'inlineText',
            'inlineText': legacyInline,
            'enabled': true,
          }
        ],
        'operators': [],
      }
    ]));

    final pm = ProfileManager(
      storageDir: tempDir.path,
      enableAutoUpdateTimer: false,
      credentialStore: _TestOsCredentialStore(),
    );
    await pm.initialize();

    expect(pm.remoteSubStore.apiToken, legacyToken);
    expect(pm.recipes.single.sources.single.inlineText, legacyInline);
    expect(pm.workshopPersistenceState.remoteSubStore.migrationAttempted, isTrue);
    expect(pm.workshopPersistenceState.remoteSubStore.migrationSucceeded, isTrue);
    expect(pm.workshopPersistenceState.recipes.migrationAttempted, isTrue);
    expect(pm.workshopPersistenceState.recipes.migrationSucceeded, isTrue);

    final afterSettings = await settingsFile.readAsString();
    final afterRecipes = await recipesFile.readAsString();
    expect(afterSettings, isNot(contains(legacyToken)));
    expect(afterSettings, contains('apiTokenEnc'));
    expect(afterRecipes, isNot(contains(legacyInline)));
    expect(afterRecipes, contains('inlineTextEnc'));
    pm.dispose();
  });

  test('Write failures keep previous in-memory state for saveRecipe, deleteRecipe, and remote settings', () async {
    final store = _TestOsCredentialStore();
    final pm = ProfileManager(
      storageDir: tempDir.path,
      enableAutoUpdateTimer: false,
      credentialStore: store,
    );
    await pm.initialize();

    await pm.updateRemoteSubStoreSettings(
      const RemoteSubStoreSettings(
        enabled: true,
        baseUrl: 'https://good.example.invalid',
        apiToken: 'tok_good_01',
      ),
    );
    final goodRecipe = await pm.saveRecipe(
      const SubStoreRecipe(id: 'r_good', name: 'Good Recipe'),
    );

    // Inject deterministic write failure.
    pm.debugWriteFile = (target, content) async {
      throw const FileSystemException('disk full (simulated)');
    };

    await expectLater(
      pm.saveRecipe(goodRecipe.copyWith(name: 'Should Not Stick')),
      throwsA(isA<FileSystemException>()),
    );
    expect(pm.recipes.single.name, 'Good Recipe');
    expect(pm.workshopPersistenceState.recipes.status, WorkshopPersistenceStatus.failed);
    expect(pm.workshopPersistenceState.recipes.retainedPreviousState, isTrue);

    await expectLater(
      pm.deleteRecipe(goodRecipe.id),
      throwsA(isA<FileSystemException>()),
    );
    expect(pm.recipes.map((r) => r.id), ['r_good']);
    expect(pm.workshopPersistenceState.recipes.retainedPreviousState, isTrue);

    await expectLater(
      pm.updateRemoteSubStoreSettings(
        const RemoteSubStoreSettings(
          enabled: false,
          baseUrl: 'https://bad.example.invalid',
          apiToken: 'tok_bad_99',
        ),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(pm.remoteSubStore.baseUrl, 'https://good.example.invalid');
    expect(pm.remoteSubStore.apiToken, 'tok_good_01');
    expect(pm.workshopPersistenceState.remoteSubStore.status, WorkshopPersistenceStatus.failed);
    expect(pm.workshopPersistenceState.remoteSubStore.retainedPreviousState, isTrue);
    expect(pm.workshopPersistenceState.lastWriteFailed, isTrue);
    pm.dispose();
  });

  test('Fails closed instead of writing plaintext when OS credential protection is unavailable', () async {
    final pm = ProfileManager(
      storageDir: tempDir.path,
      enableAutoUpdateTimer: false,
      credentialStore: _TestOsCredentialStore(available: false),
    );
    await pm.initialize();

    await expectLater(
      pm.updateRemoteSubStoreSettings(
        const RemoteSubStoreSettings(
          enabled: true,
          baseUrl: 'https://x.example.invalid',
          apiToken: 'must_not_persist_plaintext',
        ),
      ),
      throwsA(isA<StateError>()),
    );
    expect(pm.remoteSubStore.apiToken, isEmpty);
    expect(pm.workshopPersistenceState.remoteSubStore.errorCode, 'secure_storage_unavailable');

    final settingsFile = File('${tempDir.path}${Platform.pathSeparator}task09_settings.json');
    expect(settingsFile.existsSync(), isFalse);
    pm.dispose();
  });
}
