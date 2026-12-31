import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Task 06 双界面模式枚举：
/// - `simple`：简洁模式（Android 默认）——低信息密度、核心操作直达、高级入口收纳而不删减
/// - `pro`：专业模式（Windows 默认）——完整呈现高级控制、详细网络统计与全量模块入口
enum UiMode {
  simple('simple', '简洁模式', '简洁'),
  pro('pro', '专业模式', '专业');

  const UiMode(this.storageValue, this.label, this.shortLabel);

  final String storageValue;
  final String label;
  final String shortLabel;

  static UiMode? tryParse(String? raw) {
    if (raw == null) return null;
    return switch (raw.trim().toLowerCase()) {
      'simple' || 'lite' || 'basic' => UiMode.simple,
      'pro' || 'professional' || 'advanced' || 'expert' => UiMode.pro,
      _ => null,
    };
  }
}

/// P20-1: Real-time motion preference tier aligned with `SettingsHub` (`motion`):
/// - `full`: standard animations
/// - `reduced`: reduced motion (120ms gentle transitions, no spin/shimmer)
/// - `off`: animations disabled
enum MotionPreference {
  full('full', '标准'),
  reduced('reduced', '减少'),
  off('off', '关闭');

  const MotionPreference(this.storageValue, this.label);

  final String storageValue;
  final String label;

  /// Backward-compatible reduced-motion semantics (`reduced` and `off`).
  bool get isReducedOrOff => this != MotionPreference.full;
  bool get isOff => this == MotionPreference.off;

  static MotionPreference? tryParse(String? raw) {
    if (raw == null) return null;
    return switch (raw.trim().toLowerCase()) {
      'full' || 'normal' || 'standard' => MotionPreference.full,
      'reduced' || 'reduce' => MotionPreference.reduced,
      'off' || 'none' => MotionPreference.off,
      _ => null,
    };
  }
}

/// 根据目标平台返回默认 UI 模式：
/// Windows/桌面默认专业模式，Android/移动端默认简洁模式。
UiMode defaultUiModeForPlatform([TargetPlatform? platform]) {
  final target = platform ?? defaultTargetPlatform;
  return switch (target) {
    TargetPlatform.android || TargetPlatform.iOS => UiMode.simple,
    TargetPlatform.windows ||
    TargetPlatform.linux ||
    TargetPlatform.macOS ||
    TargetPlatform.fuchsia =>
      UiMode.pro,
  };
}

/// 各设备独立的轻量 UI 偏好存储接口（严禁跨设备同步或影响代理连接状态）。
abstract interface class UiPreferencesStore {
  Future<UiMode?> loadUiMode();
  Future<void> saveUiMode(UiMode mode);
}

/// 单元测试与 Widget 测试使用的内存存储实现。
class InMemoryUiPreferencesStore implements UiPreferencesStore {
  InMemoryUiPreferencesStore({this.initialMode});

  UiMode? initialMode;
  int saveCount = 0;

  @override
  Future<UiMode?> loadUiMode() async => initialMode;

  @override
  Future<void> saveUiMode(UiMode mode) async {
    initialMode = mode;
    saveCount++;
  }
}

/// 零第三方依赖的设备本地持久化存储：
/// - Android：通过原生 `SharedPreferences("thewyj_ui_prefs")` 持久化（升级保留）
/// - Windows/桌面：通过 `%APPDATA%\Meridian\ui_prefs.json` 本地文件持久化
class DeviceUiPreferencesStore implements UiPreferencesStore {
  DeviceUiPreferencesStore({
    this.fileOverride,
    this.channel = const MethodChannel('sub.thewyj.uk.meridian/ui_prefs'),
  });

  static const String uiModeKey = 'ui_mode';

  final File? fileOverride;
  final MethodChannel channel;

  bool get _useAndroidChannel =>
      fileOverride == null && !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  File _resolvePrefsFile() {
    if (fileOverride != null) return fileOverride!;
    final appData = Platform.environment['APPDATA'];
    if (Platform.isWindows && appData != null && appData.isNotEmpty) {
      return File('$appData\\Meridian\\ui_prefs.json');
    }
    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        Directory.current.path;
    final sep = Platform.pathSeparator;
    return File('$home$sep.config${sep}thewyj_proxy_prototype${sep}ui_prefs.json');
  }

  @override
  Future<UiMode?> loadUiMode() async {
    if (_useAndroidChannel) {
      try {
        final raw = await channel.invokeMethod<String>(
          'getString',
          const {'key': uiModeKey},
        );
        return UiMode.tryParse(raw);
      } catch (_) {
        return null;
      }
    }
    if (kIsWeb) return null;
    try {
      final file = _resolvePrefsFile();
      if (!await file.exists()) return null;
      final content = await file.readAsString();
      final decoded = jsonDecode(content);
      if (decoded is Map<String, dynamic>) {
        return UiMode.tryParse(decoded[uiModeKey]?.toString());
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> saveUiMode(UiMode mode) async {
    if (_useAndroidChannel) {
      try {
        await channel.invokeMethod<bool>(
          'setString',
          {'key': uiModeKey, 'value': mode.storageValue},
        );
      } catch (_) {
        // 平台通道不可用时静默降级为会话内记忆，避免影响 UI 切换体验。
      }
      return;
    }
    if (kIsWeb) return;
    try {
      final file = _resolvePrefsFile();
      await file.parent.create(recursive: true);
      Map<String, dynamic> map = {};
      if (await file.exists()) {
        try {
          final existing = jsonDecode(await file.readAsString());
          if (existing is Map<String, dynamic>) {
            map = Map<String, dynamic>.from(existing);
          }
        } catch (_) {
          // 损坏的旧配置文件将被安全重写
        }
      }
      map[uiModeKey] = mode.storageValue;
      map['updated_at'] = DateTime.now().toIso8601String();
      final tmp = File('${file.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}.tmp');
      try {
        await tmp.writeAsString(
          const JsonEncoder.withIndent('  ').convert(map),
          flush: true,
        );
        await tmp.rename(file.path);
      } catch (_) {
        if (tmp.existsSync()) await tmp.delete();
        rethrow;
      }
    } catch (_) {
      // 文件不可写时静默降级为会话内记忆
    }
  }
}
