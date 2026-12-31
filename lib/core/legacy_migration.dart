import 'dart:io';

import 'package:flutter/foundation.dart';

/// Non-destructive legacy data migration helper for Meridian V1.0.0.
/// Copies existing Windows user configuration from `%APPDATA%\TheWYJProxyPrototype`
/// into `%APPDATA%\Meridian` on first launch without deleting or modifying the
/// legacy folder or any third-party proxy client data.
class LegacyDataMigration {
  LegacyDataMigration._();

  static const String legacyWinDirName = 'TheWYJProxyPrototype';
  static const String currentWinDirName = 'Meridian';

  static String? get windowsAppDataDir {
    if (kIsWeb || !Platform.isWindows) return null;
    final appData = Platform.environment['APPDATA'];
    if (appData == null || appData.isEmpty) return null;
    return appData;
  }

  static String windowsDataRoot() {
    final appData = windowsAppDataDir ?? '.';
    return '$appData\\$currentWinDirName';
  }

  /// Copies legacy files into the new Meridian directory only when the target
  /// file does not already exist. Never deletes or alters legacy files.
  static Future<int> migrateWindowsAppDataIfNeeded() async {
    final appData = windowsAppDataDir;
    if (appData == null) return 0;
    final legacyRoot = Directory('$appData\\$legacyWinDirName');
    if (!legacyRoot.existsSync()) return 0;

    final targetRoot = Directory('$appData\\$currentWinDirName');
    var copied = 0;
    try {
      await for (final entity in legacyRoot.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final rel = entity.path.substring(legacyRoot.path.length);
        final dest = File('${targetRoot.path}$rel');
        if (dest.existsSync()) continue;
        dest.parent.createSync(recursive: true);
        await entity.copy(dest.path);
        copied++;
      }
    } catch (_) {
      // Never block startup or damage legacy data if migration encounters a lock.
    }

    // Also non-destructively migrate non-config runtime history/logs from
    // `%LOCALAPPDATA%\TheWYJProxy\task07-runtime` to `%LOCALAPPDATA%\Meridian\runtime`.
    // Intentionally do NOT copy stale dummy `config.yaml`!
    try {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData != null && localAppData.isNotEmpty) {
        final legacyRuntime = Directory('$localAppData\\TheWYJProxy\\task07-runtime');
        final targetRuntime = Directory('$localAppData\\Meridian\\runtime');
        if (legacyRuntime.existsSync()) {
          for (final fileName in const [
            'traffic_history.json',
            'ASN.mmdb',
            'GEOIP.dat',
            'GEOIP.metadb',
            'GEOSITE.dat',
          ]) {
            final src = File('${legacyRuntime.path}\\$fileName');
            final dst = File('${targetRuntime.path}\\$fileName');
            if (src.existsSync() && !dst.existsSync()) {
              dst.parent.createSync(recursive: true);
              await src.copy(dst.path);
              copied++;
            }
          }
        }
      }
    } catch (_) {}
    return copied;
  }
}
