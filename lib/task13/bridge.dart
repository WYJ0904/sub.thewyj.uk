import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/mihomo_models.dart';
import '../core/node_preferences.dart';
import '../core/subscription_models.dart';
import '../models/app_state.dart';
import '../models/ui_preferences.dart';
import 'dav.dart';
import 'lan.dart';
import 'records.dart';
import 'storage.dart';

final hubs = Expando<SettingsHub>();
Directory appFolder() {
  if (Platform.isWindows) {
    final base = Platform.environment['APPDATA'];
    check(base != null && base.isNotEmpty);
    return Directory('$base/Meridian/task13');
  }
  if (Platform.isAndroid) {
    final base = Directory.systemTemp.parent;
    check(base.path.endsWith('/sub.thewyj.uk.meridian'));
    return Directory('${base.path}/no_backup/task13');
  }
  throw UnsupportedError('平台未接入');
}

class SettingsHub extends ChangeNotifier {
  SettingsHub(
    this.state,
    this.root, {
    bool? android,
    ThemeMode? cliThemeOverride,
    UiMode? cliModeOverride,
    bool cliReducedMotionOverride = false,
    MotionPreference? cliMotionOverride,
  }) : prefs = Preferences(
         AtomicFile(File('${root.path}/settings.json')),
         android: android ?? Platform.isAndroid,
       ) {
    prefs.load(
      legacy: {
        'ui_mode': state.uiMode.name,
        'theme': state.themeMode.name,
        ...nodeSettings,
      },
    );
    final persistedMotion = prefs['motion']?.toString() ?? 'full';
    final effectiveCliMotion = cliMotionOverride?.storageValue ??
        (cliReducedMotionOverride
            ? (persistedMotion == 'off' ? 'off' : 'reduced')
            : null);
    _cliThemeValue = cliThemeOverride?.name;
    _cliModeValue = cliModeOverride?.name;
    _cliMotionValue = effectiveCliMotion;
    // CLI flags take startup precedence over persisted values without
    // clobbering the persisted preferences of other platforms/runs.
    setLive({
      'theme': _cliThemeValue ?? prefs['theme'],
      'mode': _cliModeValue ?? prefs['mode'],
      'motion': _cliMotionValue ?? persistedMotion,
    });
    // Report the saved `defaultMode` preference to CoreSessionController as
    // read-only metadata without changing the live outbound mode or network.
    state.coreSession?.updateConfiguredDefaultMode(
      MihomoMode.fromApi(prefs['defaultMode']?.toString()),
    );
    // P22-1: Read-only platform state refresh for device-local preferences.
    final core = state.coreSession;
    if (core != null) {
      unawaited(core.refreshDevicePreferencesState(desired: prefs.device));
    }
    state.addListener(_mirror);
    hubs[state] = this;
  }
  String? _cliThemeValue;
  String? _cliModeValue;
  String? _cliMotionValue;
  final PrototypeState state;
  final Directory root;
  final Preferences prefs;
  Vault? vault;
  Lan? lan;
  WebDav? cloud;
  Timer? timer;
  bool working = false, closed = false;
  String status = '';
  String? target;
  Json get nodeSettings {
    final n = state.coreSession?.nodePrefs;
    if (n == null) return {};
    final target = NodeManagementPrefs.presetTestUrls.indexOf(n.delayTestUrl);
    return allowed({
      'testTimeout': n.delayTimeoutMs,
      'concurrency': n.delayConcurrency,
      'autoBest': n.autoSelectBest,
      'failover': n.autoFailover,
      'oldConnections': n.connectionSwitchPolicy.name,
      if (target >= 0) 'testTarget': target,
    }, sharedOptions);
  }

  Json get current => {...prefs.shared, ...prefs.device, ...nodeSettings};
  File get file => File('${root.path}/library.wyj');
  List<String> get history => List<String>.from(vault?.local['history'] ?? []);
  void changed() {
    if (!closed) notifyListeners();
  }

  void _mirror() {
    final updates = <String, Object>{};
    final liveMode = state.uiMode.name;
    final liveTheme = state.themeMode.name;
    final liveMotion = state.motionPreference.storageValue;

    if (_cliModeValue != null) {
      if (liveMode != _cliModeValue) {
        _cliModeValue = null;
        if (liveMode != prefs['mode']) updates['mode'] = liveMode;
      }
    } else if (liveMode != prefs['mode']) {
      updates['mode'] = liveMode;
    }

    if (_cliThemeValue != null) {
      if (liveTheme != _cliThemeValue) {
        _cliThemeValue = null;
        if (liveTheme != prefs['theme']) updates['theme'] = liveTheme;
      }
    } else if (liveTheme != prefs['theme']) {
      updates['theme'] = liveTheme;
    }

    if (_cliMotionValue != null) {
      if (liveMotion != _cliMotionValue) {
        _cliMotionValue = null;
        if (liveMotion != prefs['motion']) updates['motion'] = liveMotion;
      }
    } else if (liveMotion != prefs['motion']) {
      updates['motion'] = liveMotion;
    }

    if (updates.isNotEmpty) {
      try {
        prefs.update(updates);
      } catch (_) {
        status = '偏好保存失败';
      }
      changed();
    }
  }

  void setLive(Json data) {
    if (data.containsKey('theme')) {
      state.setThemeMode(ThemeMode.values.byName(data['theme']));
    }
    if (data.containsKey('mode')) {
      state.setUiMode(UiMode.values.byName(data['mode']), persist: false);
    }
    if (data.containsKey('motion')) {
      final parsed = MotionPreference.tryParse(data['motion']?.toString());
      if (parsed != null) {
        state.setMotionPreference(parsed);
      }
    }
    if (data.containsKey('defaultMode')) {
      // P21-1: Never switch the live network/outbound mode when editing the
      // `defaultMode` preference; only publish the updated preference metadata.
      state.coreSession?.updateConfiguredDefaultMode(
        MihomoMode.fromApi(data['defaultMode']?.toString()),
      );
    }
    if (data.keys.any(nodeSettings.containsKey) ||
        data.containsKey('testTarget')) {
      state.coreSession?.updateNodePreferences(
        (n) => n.copyWith(
          autoSelectBest: data['autoBest'],
          autoFailover: data['failover'],
          delayTimeoutMs: data['testTimeout'],
          delayConcurrency: data['concurrency'],
          delayTestUrl: data.containsKey('testTarget')
              ? NodeManagementPrefs.presetTestUrls[data['testTarget']]
              : null,
          connectionSwitchPolicy: ConnectionSwitchPolicy.tryParse(
            data['oldConnections'],
          ),
        ),
      );
    }
  }

  void change(Json data) {
    if (data.containsKey('theme')) _cliThemeValue = null;
    if (data.containsKey('mode')) _cliModeValue = null;
    if (data.containsKey('motion')) _cliMotionValue = null;
    prefs.update(data);
    setLive(data);
    final core = state.coreSession;
    if (core != null) {
      const tracked = {
        'launch',
        'minimized',
        'tray',
        'onClose',
        'notify',
        'speedNotification',
        'hideRecents',
      };
      final deviceUpdates = <String, Object?>{
        for (final entry in data.entries)
          if (tracked.contains(entry.key)) entry.key: entry.value,
      };
      if (deviceUpdates.isNotEmpty) {
        unawaited(core.applyDevicePreferences(deviceUpdates));
      }
    }
    changed();
  }

  Future<void> unlock(String pass, Verify verify) async {
    check(vault == null);
    final v = await Vault.unlock(file, pass);
    vault = v;
    lan = Lan(v, verify);
    v.onChanged = changed;
    changed();
  }

  Future<void> lock() async {
    timer?.cancel();
    timer = null;
    cloud = null;
    target = null;
    vault?.onChanged = null;
    vault = null;
    final server = lan;
    lan = null;
    await server?.close();
    changed();
  }

  Future<void> perform(Future<String> Function() action) async {
    if (working) return;
    working = true;
    status = '处理中…';
    changed();
    try {
      status = await action();
    } on DavFailure catch (e) {
      status = e.toString();
    } on HandshakeException {
      status = 'TLS 身份验证失败';
    } on SocketException {
      status = '连接失败，请检查设备和网络';
    } on TimeoutException {
      status = '连接超时';
    } on FileSystemException {
      status = '无法读写，请检查路径和权限';
    } catch (_) {
      status = '未完成，请检查口令、格式、版本或授权';
    } finally {
      working = false;
      changed();
    }
  }

  /// Applies ONLY safe, whitelisted routine changes (settings & favorites)
  /// after the user has explicitly authorized at least one peer/target and
  /// opted into `autoApplySafe`. Never touches connection state, system proxy,
  /// TUN, VPN, permissions, YAML configs, overrides, or scripts.
  int applySafeChangesFromSync(Map<String, RecordItem> beforeItems) {
    final v = vault;
    if (v == null || prefs['autoApplySafe'] != true) return 0;
    final hasAuth =
        (lan?.peers.isNotEmpty ?? false) || cloud != null || target != null;
    if (!hasAuth) return 0;
    var applied = 0;
    for (final entry in v.items.entries) {
      final item = entry.value;
      if (item.deleted) continue;
      final prev = beforeItems[entry.key];
      if (prev != null && prev.hash == item.hash) continue;
      if (item.kind == Kind.setting &&
          item.value != null &&
          sharedOptions.containsKey(item.id)) {
        try {
          change({item.id: item.value!['value']});
          applied++;
        } catch (_) {}
      } else if (item.kind == Kind.favorite && item.value != null) {
        final ctrl = state.coreSession;
        final name = item.value!['name'];
        if (ctrl != null && name is String && !ctrl.isFavoriteNode(name)) {
          ctrl.toggleFavoriteNode(name);
          applied++;
        }
      }
    }
    return applied;
  }

  Future<String> synchronize() async {
    final id = target;
    check(id != null);
    var result = '同步完成';
    final beforeItems = vault != null
        ? Map<String, RecordItem>.from(vault!.items)
        : const <String, RecordItem>{};
    try {
      if (id == 'dav') {
        result = await retrySync(cloud!.sync);
      } else {
        await retrySync(() => lan!.sync(id!));
      }
      if (vault!.pending.isNotEmpty) {
        result = '等待确认';
      } else {
        final autoApplied = applySafeChangesFromSync(beforeItems);
        if (autoApplied > 0) {
          result = '$result（已自动应用 $autoApplied 项安全偏好）';
        }
      }
      return result;
    } catch (_) {
      result = '同步失败';
      rethrow;
    } finally {
      final limit = prefs['historyLimit'] as int;
      if (limit > 0 && vault != null) {
        final entry =
            '${DateTime.now().toIso8601String().substring(0, 16).replaceFirst("T", " ")}  ${id == "dav" ? "WebDAV" : "LAN"}  $result';
        await vault!.metadata({
          'history': [entry, ...history].take(limit).toList(),
        });
      }
    }
  }

  void schedule(int minutes) {
    check(minutes == 0 || target != null);
    change({'interval': minutes});
    timer?.cancel();
    timer = null;
    if (minutes != 0) {
      timer = Timer.periodic(
        Duration(minutes: minutes),
        (_) => unawaited(perform(synchronize)),
      );
    }
    changed();
  }

  Future<String> collect(Set<Kind> kinds) async {
    final v = vault!;
    final changes = <(Kind, String, Json?)>[];
    var skipped = 0;
    void add(Kind k, String id, Json data) {
      if (!kinds.contains(k)) return;
      try {
        validate(k, id, data, sync: false);
        final candidate = RecordItem(k, id, data, {v.actor: 1});
        if ((k == Kind.yaml || k == Kind.subscription || k == Kind.override) &&
            v.items.values.any(
              (x) => x.id != id && x.kind == k && x.hash == candidate.hash,
            )) {
          return;
        }
        changes.add((k, id, data));
      } catch (_) {
        skipped++;
      }
    }

    for (final e in {...prefs.shared, ...nodeSettings}.entries) {
      add(Kind.setting, e.key, {'value': e.value});
    }
    final ctrl = state.coreSession;
    for (final f in ctrl?.nodePrefs.favorites ?? const <String>{}) {
      add(Kind.favorite, digest(f), {'name': f});
    }
    if (ctrl != null &&
        ctrl.selectedGroupName.isNotEmpty &&
        ctrl.selectedNodeName.isNotEmpty) {
      add(Kind.selection, digest(ctrl.selectedGroupName), {
        'name': ctrl.selectedGroupName,
        'node': ctrl.selectedNodeName,
      });
    }
    final pm = state.profileManager;
    if (pm != null) {
      for (final p in pm.profiles) {
        final k = p.isRemote ? Kind.subscription : Kind.yaml;
        if (!kinds.contains(k) && !kinds.contains(Kind.rules)) continue;
        final file = File(p.cachedYamlPath);
        if (!file.existsSync() || file.lengthSync() > 2097152) {
          skipped++;
          continue;
        }
        final text = await pm.readProfileYaml(p.id);
        add(k, p.id, {
          'name': p.name,
          if (p.isRemote) 'url': p.url,
          'yaml': text,
        });
        if (kinds.contains(Kind.rules)) {
          try {
            final rules = extractRules(text);
            if (rules != null) {
              add(Kind.rules, p.id, {'name': p.name, 'yaml': rules});
            }
          } catch (_) {
            skipped++;
          }
        }
      }
      for (final o in pm.overrides) {
        if (!o.isScript) {
          add(Kind.override, o.id, {'name': o.name, 'yaml': o.content});
        }
      }
    }
    await v.edit(changes);
    return '已核对 ${changes.length} 项，跳过 $skipped 项';
  }

  Future<String> apply(RecordItem item) async {
    final data = item.value!;
    final pm = state.profileManager;
    switch (item.kind) {
      case Kind.setting:
        change({item.id: data['value']});
      case Kind.favorite:
        final ctrl = state.coreSession!;
        if (!ctrl.isFavoriteNode(data['name'])) {
          ctrl.toggleFavoriteNode(data['name']);
        }
      case Kind.yaml:
      case Kind.subscription:
        final profile = await pm!.importFromText(
          text: data['yaml'],
          name: data['name'],
          forceSourceType: item.kind == Kind.subscription
              ? SubscriptionSourceType.remoteUrl
              : SubscriptionSourceType.pastedText,
        );
        if (item.kind == Kind.subscription) {
          try {
            await pm.editProfileMetadata(
              id: profile.id,
              url: data['url'],
              autoUpdate: false,
              autoUpdateOnStart: false,
            );
          } catch (_) {
            await pm.deleteProfile(profile.id);
            rethrow;
          }
        }
        return '已另存为配置，未连接';
      case Kind.rules:
      case Kind.override:
        await pm!.addOverride(
          name: data['name'],
          type: ConfigOverrideType.yamlMerge,
          scope: ConfigOverrideScope.global,
          content: data['yaml'],
          enabled: false,
        );
        return '已另存为停用的覆写';
      case Kind.resource:
      case Kind.selection:
        throw UnsupportedError('需手动使用');
    }
    return '已应用';
  }

  Future<String> resource(File source) async {
    check(source.lengthSync() <= 8388608);
    final name = source.uri.pathSegments.last;
    await vault!.put(Kind.resource, digest(name), {
      'name': name,
      'bytes': base64Encode(await source.readAsBytes()),
    });
    return '已加入，仅供备份';
  }

  @override
  void dispose() {
    closed = true;
    state.removeListener(_mirror);
    hubs[state] = null;
    unawaited(lock());
    super.dispose();
  }
}
