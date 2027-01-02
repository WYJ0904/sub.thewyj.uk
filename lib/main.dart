import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core/legacy_migration.dart';
import 'core/log_redactor.dart';
import 'core/mihomo_models.dart';
import 'emoji/emoji.dart';
import 'globe/flag_globe_state_machine.dart' show AppVisibilityChangedEvent;
import 'models/app_state.dart';
import 'models/mock_data.dart';
import 'models/ui_preferences.dart';
import 'shell/app_shell.dart';
import 'task13/bridge.dart';
import 'theme/meridian_theme.dart';
import 'widgets/app_update_prompt.dart';
import 'widgets/ui_slice.dart';

ThemeMode _parseThemeMode(String raw) => switch (raw.toLowerCase()) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

ProxyDemoState _parseInitialState(String raw) => switch (raw.toLowerCase()) {
  'disconnected' => ProxyDemoState.disconnected,
  'connecting' => ProxyDemoState.connecting,
  'switching' => ProxyDemoState.switching,
  'failed' => ProxyDemoState.failed,
  'offline' => ProxyDemoState.offline,
  'unknown' || 'unknownexit' => ProxyDemoState.unknownExit,
  _ => ProxyDemoState.connected,
};

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // 初始化完全离线的内置 Emoji 与标准旗帜渲染引擎（零网络请求）
  await EmojiRenderer.initialize();

  // Task 07: 默认以真实运行模式启动（严禁混入模拟数据）。
  // 仅当显式传入 --mock / --debug-sim 时进入隔离模拟调试环境。
  await LegacyDataMigration.migrateWindowsAppDataIfNeeded();
  var themeArg = const String.fromEnvironment('THEME', defaultValue: 'system');
  var stateArg = const String.fromEnvironment('STATE', defaultValue: 'connected');
  var regionArg = const String.fromEnvironment('REGION', defaultValue: 'HK');
  var tabArg = const String.fromEnvironment('TAB', defaultValue: 'home');
  var uiModeArg = const String.fromEnvironment('UI_MODE', defaultValue: '');
  var openDebugArg = const bool.fromEnvironment('DEBUG_PANEL', defaultValue: false);
  var reducedMotionArg = const bool.fromEnvironment('REDUCED_MOTION', defaultValue: false);
  var mockModeArg = const bool.fromEnvironment('MOCK_MODE', defaultValue: false);
  var autoStartCoreArg = const bool.fromEnvironment('AUTO_START_CORE', defaultValue: false);
  var maskIpArg = const bool.fromEnvironment('MASK_IP', defaultValue: false);
  var configPathArg = const String.fromEnvironment('CONFIG_PATH', defaultValue: '');
  var homeDirArg = const String.fromEnvironment('HOME_DIR', defaultValue: '');
  var mixedPortArg = const int.fromEnvironment(
    'MIXED_PORT',
    defaultValue: IsolatedCoreConfig.defaultMixedPort,
  );

  for (final arg in args) {
    if (arg.startsWith('--theme=')) themeArg = arg.substring(8);
    if (arg.startsWith('--state=')) stateArg = arg.substring(8);
    if (arg.startsWith('--region=')) regionArg = arg.substring(9).toUpperCase();
    if (arg.startsWith('--tab=')) tabArg = arg.substring(6).toLowerCase();
    if (arg.startsWith('--ui-mode=')) uiModeArg = arg.substring(10).toLowerCase();
    if (arg == '--debug-panel') openDebugArg = true;
    if (arg == '--reduced-motion') reducedMotionArg = true;
    if (arg == '--mock' || arg == '--debug-sim') mockModeArg = true;
    if (arg == '--auto-start-core') autoStartCoreArg = true;
    if (arg == '--mask-ip') maskIpArg = true;
    if (arg.startsWith('--config=')) configPathArg = arg.substring(9);
    if (arg.startsWith('--home-dir=')) homeDirArg = arg.substring(11);
    if (arg.startsWith('--port=')) {
      mixedPortArg = int.tryParse(arg.substring(7)) ?? mixedPortArg;
    }
  }

  // Android 边到边透明系统栏适配（兼容 Galaxy S25+ 挖孔与手势条）
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  final prefsStore = DeviceUiPreferencesStore();
  final persistedUiMode = await prefsStore.loadUiMode();
  final previewUiMode = UiMode.tryParse(uiModeArg);
  final effectiveUiMode =
      previewUiMode ?? persistedUiMode ?? defaultUiModeForPlatform();

  final runtimeMode =
      mockModeArg ? RuntimeMode.simulation : RuntimeMode.real;

  final isolatedCfg = IsolatedCoreConfig(
    homeDir: homeDirArg.isNotEmpty
        ? homeDirArg
        : PrototypeState.defaultIsolatedHomeDir(),
    mixedPort: mixedPortArg,
    configYamlPath: configPathArg.isNotEmpty ? configPathArg : null,
  );

  final state = PrototypeState(
    runtimeMode: runtimeMode,
    initialState: _parseInitialState(stateArg),
    initialThemeMode: _parseThemeMode(themeArg),
    initialRegionCode: regionArg,
    initialUiMode: effectiveUiMode,
    preferencesStore: prefsStore,
    isolatedCoreConfig: isolatedCfg,
    maskIp: maskIpArg,
  );
  if (reducedMotionArg) state.setReducedMotion(true);
  final initialTab = switch (tabArg) {
    'nodes' => NavTab.nodes,
    'subs' || 'subscriptions' => NavTab.subscriptions,
    'rules' => NavTab.rules,
    'connections' || 'requests' => NavTab.connections,
    'network' || 'dns' => NavTab.networkDns,
    'overrides' => NavTab.overrides,
    'logs' => NavTab.logs,
    'settings' => NavTab.settings,
    'tools' => NavTab.tools,
    _ => NavTab.home,
  };
  state.setTab(initialTab);

  // Task 07-16R1 / P20-1 / P21-1: 真实运行模式先恢复节点偏好与 SettingsHub
  // （使 motion 全/减/关档位与 defaultMode 在启动评估前就绪，不切换现有网络），
  // 再恢复会话与订阅、初始化平台服务并绑定活动订阅 YAML。
  if (runtimeMode == RuntimeMode.real && state.coreSession != null) {
    await state.coreSession!.loadNodePreferences();
    try {
      final hasCliTheme = args.any((a) => a.startsWith('--theme=')) ||
          const String.fromEnvironment('THEME').isNotEmpty;
      final hasCliMode = previewUiMode != null;
      SettingsHub(
        state,
        appFolder(),
        cliThemeOverride: hasCliTheme ? _parseThemeMode(themeArg) : null,
        cliModeOverride: hasCliMode ? previewUiMode : null,
        cliReducedMotionOverride: reducedMotionArg,
      );
    } catch (_) {
      state.notifyMockAction('设置存储不可用，原文件已保留');
    }
    final rawDefaultMode = hubs[state]?.prefs['defaultMode']?.toString();
    final defaultModePref = rawDefaultMode != null
        ? MihomoMode.fromApi(rawDefaultMode)
        : null;
    await state.coreSession!.loadPersistedSession(
      defaultModePreference: defaultModePref,
    );
    if (state.profileManager != null) {
      await state.profileManager!.initialize();
      for (final p in state.profileManager!.profiles) {
        if (p.url.trim().isNotEmpty) {
          LogRedactor.registerSensitiveValue(p.url);
        }
      }
      // Restore last active profile if persisted session points at an existing one.
      final savedProfileId = state.coreSession!.persistedSession.activeProfileId;
      if (savedProfileId.isNotEmpty &&
          state.profileManager!.getProfileById(savedProfileId) != null &&
          state.profileManager!.activeProfileId != savedProfileId) {
        await state.profileManager!.setActiveProfile(savedProfileId, applyToCore: false);
      }
    }
    await state.coreSession!.initializeTask10Services(
      launchArgs: args,
      defaultModePreference: defaultModePref,
    );
    if (autoStartCoreArg &&
        state.coreSession!.backend.isSupported &&
        !state.coreSession!.backend.isRunning) {
      unawaited(state.coreSession!.startCore());
    } else if (!state.coreSession!.backend.isRunning) {
      unawaited(state.coreSession!.probeInitialNetworkExit());
    }
  }

  runApp(TheWyjPrototypeApp(state: state, openDebugOnStart: openDebugArg));
}

class TheWyjPrototypeApp extends StatefulWidget {
  const TheWyjPrototypeApp({
    super.key,
    required this.state,
    this.openDebugOnStart = false,
  });

  final PrototypeState state;
  final bool openDebugOnStart;

  @override
  State<TheWyjPrototypeApp> createState() => _TheWyjPrototypeAppState();
}

class _TheWyjPrototypeAppState extends State<TheWyjPrototypeApp>
    with WidgetsBindingObserver {
  bool? _lastDarkTitleBar;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isForeground =
        state == AppLifecycleState.resumed ||
        (defaultTargetPlatform == TargetPlatform.windows &&
            state == AppLifecycleState.inactive);
    widget.state.globeStateMachine.dispatch(
      AppVisibilityChangedEvent(isForeground),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    hubs[widget.state]?.dispose();
    widget.state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return UiSlice(
      listenable: widget.state,
      select: () => (widget.state.themeMode, widget.state.isRealMode, widget.state.motionPreference),
      builder: (context, _) {
        final lightTheme = buildMeridianTheme(MeridianColors.light);
        final darkTheme = buildMeridianTheme(MeridianColors.dark);
        return MaterialApp(
          title: widget.state.isRealMode
              ? 'Meridian'
              : 'Meridian (模拟调试)',
          debugShowCheckedModeBanner: false,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [
            Locale('zh', 'CN'),
            Locale('en'),
          ],
          theme: lightTheme,
          darkTheme: darkTheme,
          themeMode: widget.state.themeMode,
          themeAnimationDuration: MeridianMotion.themeDuration(widget.state.motionPreference),
          builder: (context, child) {
            final isDark = Theme.of(context).brightness == Brightness.dark;
            final bridge = widget.state.coreSession?.desktopBridge;
            if (bridge != null && bridge.isSupported && _lastDarkTitleBar != isDark) {
              _lastDarkTitleBar = isDark;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                unawaited(bridge.setDarkTitleBar(isDark));
              });
            }
            final mq = MediaQuery.of(context);
            final level = mq.disableAnimations && !widget.state.motionPreference.isOff
                ? MotionPreference.reduced
                : widget.state.motionPreference;
            final theme = level.isReducedOrOff
                ? Theme.of(context).copyWith(splashFactory: NoSplash.splashFactory)
                : Theme.of(context);
            return MeridianMotionScope(
              level: level,
              child: MediaQuery(
                data: mq.copyWith(disableAnimations: level.isOff),
                child: Theme(
                  data: theme,
                  child: AnnotatedRegion<SystemUiOverlayStyle>(
                    value: SystemUiOverlayStyle(
                      statusBarColor: Colors.transparent,
                      systemNavigationBarColor: Colors.transparent,
                      statusBarIconBrightness:
                          isDark ? Brightness.light : Brightness.dark,
                      systemNavigationBarIconBrightness:
                          isDark ? Brightness.light : Brightness.dark,
                    ),
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              ),
            );
          },
          home: AppUpdateHost(
            state: widget.state,
            child: AppShell(
              state: widget.state,
              openDebugOnStart: widget.openDebugOnStart,
            ),
          ),
        );
      },
    );
  }
}
