import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'mihomo_models.dart';
import 'windows_tun_manager.dart';

/// Persisted real backend session state so restarts and UAC elevation relaunches
/// faithfully restore the active subscription, proxy mode, selected nodes per
/// profile, and TUN preferences.
@immutable
class PersistedSessionState {
  const PersistedSessionState({
    this.activeProfileId = '',
    this.outboundMode = MihomoMode.rule,
    this.selectedGroupName = '',
    this.selectedMapByProfile = const {},
    this.wasCoreRunning = false,
    this.sysProxyWasEnabledByUs = false,
    this.tunConfig,
    this.updatedAtIso = '',
  });

  final String activeProfileId;
  final MihomoMode outboundMode;
  final String selectedGroupName;
  final Map<String, Map<String, String>> selectedMapByProfile;
  final bool wasCoreRunning;
  final bool sysProxyWasEnabledByUs;
  final WindowsTunConfig? tunConfig;
  final String updatedAtIso;

  Map<String, String> selectedMapFor(String profileId) {
    final m = selectedMapByProfile[profileId];
    return m == null ? const {} : Map<String, String>.unmodifiable(m);
  }

  PersistedSessionState copyWith({
    String? activeProfileId,
    MihomoMode? outboundMode,
    String? selectedGroupName,
    Map<String, Map<String, String>>? selectedMapByProfile,
    bool? wasCoreRunning,
    bool? sysProxyWasEnabledByUs,
    WindowsTunConfig? tunConfig,
    String? updatedAtIso,
  }) {
    return PersistedSessionState(
      activeProfileId: activeProfileId ?? this.activeProfileId,
      outboundMode: outboundMode ?? this.outboundMode,
      selectedGroupName: selectedGroupName ?? this.selectedGroupName,
      selectedMapByProfile: selectedMapByProfile ?? this.selectedMapByProfile,
      wasCoreRunning: wasCoreRunning ?? this.wasCoreRunning,
      sysProxyWasEnabledByUs:
          sysProxyWasEnabledByUs ?? this.sysProxyWasEnabledByUs,
      tunConfig: tunConfig ?? this.tunConfig,
      updatedAtIso: updatedAtIso ?? DateTime.now().toIso8601String(),
    );
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'activeProfileId': activeProfileId,
    'outboundMode': outboundMode.apiValue,
    'selectedGroupName': selectedGroupName,
    'selectedMapByProfile': {
      for (final entry in selectedMapByProfile.entries)
        entry.key: Map<String, String>.from(entry.value),
    },
    'wasCoreRunning': wasCoreRunning,
    'sysProxyWasEnabledByUs': sysProxyWasEnabledByUs,
    if (tunConfig != null) 'tunConfig': tunConfig!.toJson(),
    'updatedAtIso': updatedAtIso,
  };

  factory PersistedSessionState.fromJson(Map<String, dynamic> json) {
    final rawMap = json['selectedMapByProfile'];
    final parsedSelections = <String, Map<String, String>>{};
    if (rawMap is Map) {
      for (final entry in rawMap.entries) {
        final key = entry.key.toString();
        final val = entry.value;
        if (val is Map) {
          parsedSelections[key] = {
            for (final e in val.entries)
              e.key.toString(): e.value.toString(),
          };
        }
      }
    }
    final rawTun = json['tunConfig'];
    return PersistedSessionState(
      activeProfileId: (json['activeProfileId'] as String?) ?? '',
      outboundMode: MihomoMode.fromApi(json['outboundMode'] as String?),
      selectedGroupName: (json['selectedGroupName'] as String?) ?? '',
      selectedMapByProfile: parsedSelections,
      wasCoreRunning: json['wasCoreRunning'] == true,
      sysProxyWasEnabledByUs: json['sysProxyWasEnabledByUs'] == true,
      tunConfig: rawTun is Map
          ? WindowsTunConfig.fromJson(Map<String, dynamic>.from(rawTun))
          : null,
      updatedAtIso: (json['updatedAtIso'] as String?) ?? '',
    );
  }
}

/// Abstract persistence interface for [PersistedSessionState].
abstract interface class RuntimeSessionStore {
  Future<PersistedSessionState> load();
  Future<void> save(PersistedSessionState state);
}

/// File-backed atomic store under `%APPDATA%\Meridian\runtime_session.json`
/// (or Android `noBackupDir`) with serialized writes and `.previous` fallback.
class FileRuntimeSessionStore implements RuntimeSessionStore {
  FileRuntimeSessionStore({this.fileOverride});

  static String? _androidNoBackupDirOverride;

  /// Configures the exact Android `noBackupFilesDir` reported by native
  /// `getAppDirs()` before the first read/write.
  static void configureAndroidNoBackupDir(String path) {
    final trimmed = path.trim();
    if (trimmed.isNotEmpty) {
      _androidNoBackupDirOverride = trimmed;
    }
  }

  final File? fileOverride;
  int _tmpSeq = 0;
  Future<void> _writeQueue = Future<void>.value();

  File _resolveFile() {
    if (fileOverride != null) return fileOverride!;
    final appData = Platform.environment['APPDATA'];
    if (Platform.isWindows && appData != null && appData.isNotEmpty) {
      return File('$appData\\Meridian\\runtime_session.json');
    }
    if (Platform.isAndroid) {
      final sep = Platform.pathSeparator;
      final dir = _androidNoBackupDirOverride ??
          '${Directory.systemTemp.parent.path}${sep}no_backup';
      return File('$dir${sep}meridian_runtime_session.json');
    }
    return File('${Directory.systemTemp.path}/meridian_runtime_session.json');
  }

  File _previousFile(File main) => File('${main.path}.previous');

  File? _resolveLegacyAndroidFile() {
    if (!Platform.isAndroid || fileOverride != null) return null;
    final sep = Platform.pathSeparator;
    return File('${Directory.systemTemp.path}${sep}meridian_runtime_session.json');
  }

  Future<PersistedSessionState?> _tryRead(File file) async {
    try {
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        return PersistedSessionState.fromJson(
          Map<String, dynamic>.from(decoded),
        );
      }
    } catch (_) {}
    return null;
  }

  Future<void> _atomicWriteString(File target, String content) async {
    await target.parent.create(recursive: true);
    final tmp = File(
      '${target.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}_${++_tmpSeq}.tmp',
    );
    try {
      await tmp.writeAsString(content, flush: true);
      if (await target.exists()) {
        final prev = _previousFile(target);
        final prevTmp = File('${prev.path}.${++_tmpSeq}.tmp');
        try {
          await prevTmp.writeAsBytes(await target.readAsBytes(), flush: true);
          await prevTmp.rename(prev.path);
        } catch (_) {
          try {
            if (await prevTmp.exists()) await prevTmp.delete();
          } catch (_) {}
        }
      }
      await tmp.rename(target.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<PersistedSessionState> load() async {
    final f = _resolveFile();
    final mainState = await _tryRead(f);
    if (mainState != null) return mainState;

    final prevState = await _tryRead(_previousFile(f));
    if (prevState != null) return prevState;

    final legacy = _resolveLegacyAndroidFile();
    if (legacy != null) {
      final legacyState = await _tryRead(legacy);
      if (legacyState != null) {
        try {
          await _atomicWriteString(
            f,
            const JsonEncoder.withIndent('  ').convert(legacyState.toJson()),
          );
        } catch (_) {}
        return legacyState;
      }
    }
    return const PersistedSessionState();
  }

  @override
  Future<void> save(PersistedSessionState state) {
    final encoded = const JsonEncoder.withIndent('  ').convert(state.toJson());
    final f = _resolveFile();
    _writeQueue = _writeQueue
        .catchError((_) {})
        .then((_) => _atomicWriteString(f, encoded));
    return _writeQueue;
  }
}

/// In-memory session store for isolated unit tests.
class MemoryRuntimeSessionStore implements RuntimeSessionStore {
  MemoryRuntimeSessionStore([this._state = const PersistedSessionState()]);

  PersistedSessionState _state;

  @override
  Future<PersistedSessionState> load() async => _state;

  @override
  Future<void> save(PersistedSessionState state) async {
    _state = state;
  }
}
