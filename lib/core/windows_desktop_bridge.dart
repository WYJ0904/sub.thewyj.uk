import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'mihomo_models.dart';

/// Snapshot pushed to the native Win32 system tray menu so tray state ALWAYS
/// reflects real system proxy, real TUN, and real Mihomo outbound mode.
@immutable
class WindowsTraySnapshot {
  const WindowsTraySnapshot({
    this.tooltip = 'Meridian',
    this.coreRunning = false,
    this.mode = MihomoMode.rule,
    this.systemProxyEnabled = false,
    this.tunEnabled = false,
    this.mixedPort = IsolatedCoreConfig.defaultMixedPort,
    this.closeToTray = false,
  });

  final String tooltip;
  final bool coreRunning;
  final MihomoMode mode;
  final bool systemProxyEnabled;
  final bool tunEnabled;
  final int mixedPort;
  final bool closeToTray;

  Map<String, dynamic> toChannelMap() => {
    'tooltip': tooltip,
    'coreRunning': coreRunning,
    'mode': mode.name,
    'systemProxyEnabled': systemProxyEnabled,
    'tunEnabled': tunEnabled,
    'mixedPort': mixedPort,
    'closeToTray': closeToTray,
  };
}

/// Bridges Dart `CoreSessionController` with the native Windows runner's
/// `Shell_NotifyIconW` system tray, close-to-tray behavior, and `WM_ENDSESSION`
/// graceful shutdown/restore hooks.
class WindowsDesktopBridge {
  WindowsDesktopBridge({
    this.channel = const MethodChannel('sub.thewyj.uk.meridian/win_desktop'),
  });

  final MethodChannel channel;
  bool _initialized = false;
  Map<String, dynamic>? _lastTrayMap;

  void Function(MihomoMode mode)? onModeSelected;
  Future<void> Function()? onToggleSystemProxy;
  Future<void> Function()? onToggleTun;
  Future<void> Function()? onCopyEnvCommand;
  Future<void> Function()? onRequestExit;
  Future<void> Function()? onCloseRequested;
  Future<void> Function()? onSessionEnding;
  Future<void> Function()? onPowerSuspend;
  Future<void> Function()? onPowerResume;
  Future<void> Function()? onSessionLock;
  Future<void> Function()? onSessionUnlock;

  bool get isSupported => !kIsWeb && Platform.isWindows;

  Future<void> initialize() async {
    if (_initialized || !isSupported) return;
    _initialized = true;
    channel.setMethodCallHandler(_handleCall);
    try {
      await channel.invokeMethod<bool>('initTray');
    } catch (_) {
      // Safe fallback in headless `flutter test` environments without runner.
    }
  }

  Future<dynamic> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'trayAction':
        final args = call.arguments;
        final action = args is Map ? (args['action'] as String?) ?? '' : '';
        switch (action) {
          case 'mode_rule':
            onModeSelected?.call(MihomoMode.rule);
          case 'mode_global':
            onModeSelected?.call(MihomoMode.global);
          case 'mode_direct':
            onModeSelected?.call(MihomoMode.direct);
          case 'toggle_sysproxy':
            await onToggleSystemProxy?.call();
          case 'toggle_tun':
            await onToggleTun?.call();
          case 'copy_env':
            await onCopyEnvCommand?.call();
          case 'exit':
            await onRequestExit?.call();
          case 'close_requested':
            await onCloseRequested?.call();
        }
      case 'sessionEnding':
        await onSessionEnding?.call();
      case 'powerSuspend':
        await onPowerSuspend?.call();
      case 'powerResume':
        await onPowerResume?.call();
      case 'sessionLock':
        await onSessionLock?.call();
      case 'sessionUnlock':
        await onSessionUnlock?.call();
    }
    return null;
  }

  /// Queries native Windows launch arguments (e.g. `['--autostart']`).
  /// Supports both `Map` (`{isAutostart: bool, args?: List}`) returned by
  /// `flutter_window.cpp` and `List<String>` responses.
  Future<List<String>> getLaunchArgs() async {
    if (!isSupported) return const [];
    try {
      final raw = await channel.invokeMethod<dynamic>('getLaunchArgs');
      if (raw is List) {
        return [for (final item in raw) item.toString()];
      }
      if (raw is Map) {
        final args = <String>[];
        final rawArgs = raw['args'];
        if (rawArgs is List) {
          for (final item in rawArgs) {
            args.add(item.toString());
          }
        }
        if (raw['isAutostart'] == true && !args.contains('--autostart')) {
          args.add('--autostart');
        }
        return args;
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Returns true when the current Windows process was launched via autostart.
  Future<bool> getIsAutostart() async {
    if (!isSupported) return false;
    try {
      final flag = await channel.invokeMethod<bool>('isAutostart');
      if (flag != null) return flag;
    } catch (_) {}
    final args = await getLaunchArgs();
    if (args.contains('--autostart')) return true;
    try {
      final state = await getDevicePrefState();
      if (state?['isAutostart'] == true) return true;
    } catch (_) {}
    return Platform.executableArguments.contains('--autostart');
  }

  /// Hints the native runner to start hidden in tray (e.g. autostart + minimized).
  Future<bool> setStartHidden(bool hidden) async {
    if (!isSupported) return false;
    if (hidden) {
      try {
        final ok = await channel.invokeMethod<bool>('confirmStartHidden');
        return ok ?? false;
      } catch (_) {
        return false;
      }
    }
    await showWindow();
    return true;
  }

  /// Signals the native runner that Flutter's first frame is ready to present.
  Future<bool> readyToShow() async {
    if (!isSupported) return false;
    try {
      final ok = await channel.invokeMethod<bool>('readyToShow');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Applies immersive dark/light title bar chrome via native DWM attribute.
  Future<bool> setDarkTitleBar(bool dark) async {
    if (!isSupported) return false;
    try {
      final ok = await channel.invokeMethod<bool>(
        'setDarkTitleBar',
        {'dark': dark},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> updateTray(WindowsTraySnapshot snapshot) async {
    if (!isSupported) return;
    final nextMap = snapshot.toChannelMap();
    if (_lastTrayMap != null && mapEquals(_lastTrayMap, nextMap)) {
      return;
    }
    _lastTrayMap = nextMap;
    try {
      await channel.invokeMethod<bool>('updateTray', nextMap);
    } catch (_) {
      _lastTrayMap = null;
    }
  }

  Future<bool> setCloseToTray(bool enabled) async {
    if (!isSupported) return false;
    try {
      final ok = await channel.invokeMethod<bool>(
        'setCloseToTray',
        {'enabled': enabled},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// P22-1: Reads real OS state for Windows device preferences. Returns `null`
  /// when unsupported or the native channel is unavailable (e.g. headless test).
  Future<Map<String, dynamic>?> getDevicePrefState() async {
    if (!isSupported) return null;
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>(
        'getDevicePrefState',
      );
      return raw == null ? null : Map<String, dynamic>.from(raw);
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> setLaunchAtStartup(bool enabled) async {
    if (!isSupported) {
      return {
        'ok': false,
        'errorCode': 'platform_unsupported',
        'message': '仅 Windows 桌面平台支持开机自启',
      };
    }
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>(
        'setLaunchAtStartup',
        {'enabled': enabled},
      );
      return raw == null
          ? {
              'ok': false,
              'errorCode': 'empty_response',
              'message': '原生启动项接口未返回结果',
            }
          : Map<String, dynamic>.from(raw);
    } catch (_) {
      return {
        'ok': false,
        'errorCode': 'channel_unavailable',
        'message': '当前运行环境未挂载 Windows 原生桌面通道',
      };
    }
  }

  Future<Map<String, dynamic>> setTrayEnabled(bool enabled) async {
    if (!isSupported) {
      return {
        'ok': false,
        'errorCode': 'platform_unsupported',
        'message': '仅 Windows 桌面平台支持系统托盘',
      };
    }
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>(
        'setTrayEnabled',
        {'enabled': enabled},
      );
      return raw == null
          ? {
              'ok': false,
              'errorCode': 'empty_response',
              'message': '原生托盘接口未返回结果',
            }
          : Map<String, dynamic>.from(raw);
    } catch (_) {
      return {
        'ok': false,
        'errorCode': 'channel_unavailable',
        'message': '当前运行环境未挂载 Windows 原生桌面通道',
      };
    }
  }

  Future<Map<String, dynamic>> setClosePolicy(String policy) async {
    if (!isSupported) {
      return {
        'ok': false,
        'errorCode': 'platform_unsupported',
        'message': '仅 Windows 桌面平台支持三态关闭策略',
      };
    }
    try {
      final raw = await channel.invokeMapMethod<String, dynamic>(
        'setClosePolicy',
        {'policy': policy},
      );
      return raw == null
          ? {
              'ok': false,
              'errorCode': 'empty_response',
              'message': '原生关闭策略接口未返回结果',
            }
          : Map<String, dynamic>.from(raw);
    } catch (_) {
      return {
        'ok': false,
        'errorCode': 'channel_unavailable',
        'message': '当前运行环境未挂载 Windows 原生桌面通道',
      };
    }
  }

  Future<bool> hideWindow() async {
    if (!isSupported) return false;
    try {
      final ok = await channel.invokeMethod<bool>('hideWindow');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> showWindow() async {
    if (!isSupported) return;
    try {
      await channel.invokeMethod<bool>('showWindow');
    } catch (_) {}
  }

  Future<void> quitApplication() async {
    if (!isSupported) return;
    try {
      await channel.invokeMethod<bool>('quitApplication');
    } catch (_) {}
  }

  Future<void> dispose() async {
    if (!_initialized) return;
    if (isSupported) {
      try {
        await channel.invokeMethod<bool>('destroyTray');
      } catch (_) {}
    }
    channel.setMethodCallHandler(null);
    _initialized = false;
  }
}
