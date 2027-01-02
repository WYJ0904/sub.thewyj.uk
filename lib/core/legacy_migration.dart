import 'dart:io';

import 'package:flutter/foundation.dart';

/// Non-destructive legacy data migration helper for Meridian V1.5.0.
/// Copies existing Windows user configuration from `%APPDATA%\TheWYJProxyPrototype`
/// into `%APPDATA%\Meridian` on first launch without deleting or modifying the
/// legacy folder or any third-party proxy client data.
class LegacyDataMigration {
  LegacyDataMigration._();

  static const String legacyWinDirName = 'TheWYJProxyPrototype';
  static const String currentWinDirName = 'Meridian';
  static int _tmpSeq = 0;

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

  /// Atomically copies [src] to [dst] via a sibling `.tmp` file, flush, and
  /// rename so an interrupted copy never leaves a truncated destination file.
  static Future<void> _atomicCopyFile(File src, File dst) async {
    await dst.parent.create(recursive: true);
    final tmp = File(
      '${dst.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}_${++_tmpSeq}.tmp',
    );
    try {
      final bytes = await src.readAsBytes();
      final raf = await tmp.open(mode: FileMode.writeOnly);
      try {
        await raf.writeFrom(bytes);
        await raf.flush();
      } finally {
        await raf.close();
      }
      if (await dst.exists()) {
        // Never overwrite an existing target file during non-destructive migration.
        if (await tmp.exists()) await tmp.delete();
        return;
      }
      await tmp.rename(dst.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  /// Copies legacy files into the new Meridian directory only when the target
  /// file does not already exist. Never deletes or alters legacy files.
  /// Per-file errors (e.g. a locked file) never abort the remaining migration.
  static Future<int> migrateWindowsAppDataIfNeeded() async {
    final appData = windowsAppDataDir;
    if (appData == null) return 0;
    final legacyRoot = Directory('$appData\\$legacyWinDirName');
    if (!legacyRoot.existsSync()) return 0;

    final targetRoot = Directory('$appData\\$currentWinDirName');
    var copied = 0;
    try {
      await for (final entity
          in legacyRoot.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        try {
          final rel = entity.path.substring(legacyRoot.path.length);
          final dest = File('${targetRoot.path}$rel');
          if (dest.existsSync()) continue;
          await _atomicCopyFile(entity, dest);
          copied++;
        } catch (_) {
          // Continue migrating remaining files if one file is locked/unreadable.
        }
      }
    } catch (_) {
      // Never block startup or damage legacy data if directory listing fails.
    }

    // Also non-destructively migrate non-config runtime history/logs from
    // `%LOCALAPPDATA%\TheWYJProxy\task07-runtime` to `%LOCALAPPDATA%\Meridian\runtime`.
    // Intentionally do NOT copy stale dummy `config.yaml`!
    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData != null && localAppData.isNotEmpty) {
      final legacyRuntime =
          Directory('$localAppData\\TheWYJProxy\\task07-runtime');
      final targetRuntime = Directory('$localAppData\\Meridian\\runtime');
      if (legacyRuntime.existsSync()) {
        for (final fileName in const [
          'traffic_history.json',
          'ASN.mmdb',
          'GEOIP.dat',
          'GEOIP.metadb',
          'GEOSITE.dat',
        ]) {
          try {
            final src = File('${legacyRuntime.path}\\$fileName');
            final dst = File('${targetRuntime.path}\\$fileName');
            if (src.existsSync() && !dst.existsSync()) {
              await _atomicCopyFile(src, dst);
              copied++;
            }
          } catch (_) {
            // Continue migrating remaining runtime assets.
          }
        }
      }
    }
    return copied;
  }
}
