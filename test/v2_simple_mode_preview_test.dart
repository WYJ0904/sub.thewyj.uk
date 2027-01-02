// Stage B visual preview capture harness (offline, isolated temp dirs).
// Renders real Meridian Flutter widgets for owner review without touching
// production code, host proxy, or live devices.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/more_screen.dart';
import 'package:thewyj_ui_prototype/screens/real_connections_screen.dart';
import 'package:thewyj_ui_prototype/screens/real_home_screen.dart';
import 'package:thewyj_ui_prototype/screens/real_logs_screen.dart';
import 'package:thewyj_ui_prototype/screens/real_network_screen.dart';
import 'package:thewyj_ui_prototype/screens/subscriptions_list.dart';
import 'package:thewyj_ui_prototype/shell/app_shell.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/logs_preview.dart' show appendSample;
import '../tool/nodes_preview.dart' show ReviewBackend, ReviewState;

final _outDir = Directory(
  r'C:\Users\78252\.gemini\antigravity\brain\5278d367-6999-4687-a306-326f1474e8cf\scratch\stage_b_screenshots',
);

Future<void> _loadPreviewFonts() async {
  final font = File('C:/Windows/Fonts/msyh.ttc');
  if (font.existsSync()) {
    final loader = FontLoader('PreviewUI')
      ..addFont(Future.value(ByteData.sublistView(font.readAsBytesSync())));
    await loader.load();
  }
  final mono = File('assets/fonts/JetBrainsMono-Regular.ttf');
  if (mono.existsSync()) {
    final loader = FontLoader('JetBrainsMono')
      ..addFont(Future.value(ByteData.sublistView(mono.readAsBytesSync())));
    await loader.load();
  }
  final icons = FontLoader('MaterialIcons')
    ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
}

Future<void> _capture(WidgetTester t, GlobalKey key, String filename) async {
  await t.pumpAndSettle(const Duration(milliseconds: 220));
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await t.runAsync(() async {
    _outDir.createSync(recursive: true);
    final image = await boundary.toImage(pixelRatio: 1.5);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File(
      '${_outDir.path}${Platform.pathSeparator}$filename',
    ).writeAsBytesSync(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadPreviewFonts();
    await EmojiAssetStore.instance.initialize();
  });

  Widget wrap({
    required GlobalKey key,
    required Widget child,
    required bool dark,
    double textScale = 1.0,
    Size size = const Size(1280, 800),
  }) {
    final base = buildMeridianTheme(
      dark ? MeridianColors.dark : MeridianColors.light,
    );
    return RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: base.copyWith(
          textTheme: base.textTheme.apply(fontFamily: 'PreviewUI'),
        ),
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: child,
        ),
      ),
    );
  }

  Future<void> cleanup(WidgetTester t, ReviewState state) async {
    debugDefaultTargetPlatformOverride = null;
    final dir = Directory(state.coreSession!.isolatedConfig.homeDir);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 9));
    state.dispose();
    t.view.reset();
    try {
      if (dir.existsSync() &&
          dir.parent.path == Directory.systemTemp.path &&
          dir.path
              .split(Platform.pathSeparator)
              .last
              .startsWith('meridian-review-')) {
        dir.deleteSync(recursive: true);
      }
    } catch (_) {
      // Best-effort temp cleanup on Windows when OS holds a transient handle.
    }
  }

  testWidgets('Stage B screenshots — Windows Simple Mode', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final state = ReviewState(ReviewBackend(), reviewTab: NavTab.home);
    state.setUiMode(UiMode.simple);
    state.clearToast();
    addTearDown(() => cleanup(t, state));

    final key = GlobalKey();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1280, 800);

    // 1. Desktop Home — First-use empty state (Light)
    await t.pumpWidget(
      wrap(key: key, dark: false, child: AppShell(state: state)),
    );
    await _capture(t, key, 'win_simple_home_first_use_light.png');

    // 2. Desktop Home — First-use empty state (Dark)
    state.setThemeMode(ThemeMode.dark);
    await t.pumpWidget(
      wrap(key: key, dark: true, child: AppShell(state: state)),
    );
    await _capture(t, key, 'win_simple_home_first_use_dark.png');

    // 3. Desktop Home — Running state with sample nodes (Light)
    state.setThemeMode(ThemeMode.light);
    await t.runAsync(() async {
      await state.coreSession!.startCore();
      await state.coreSession!.refreshProxies();
      await state.coreSession!.setOutboundMode(MihomoMode.rule);
    });
    await t.pumpWidget(
      wrap(key: key, dark: false, child: AppShell(state: state)),
    );
    await _capture(t, key, 'win_simple_home_active_light.png');

    // 4. Desktop Home — Narrow width 720x800 (Light)
    t.view.physicalSize = const Size(720, 800);
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        size: const Size(720, 800),
        child: Scaffold(
          body: RealHomeScreen(state: state, isDesktopLayout: false),
        ),
      ),
    );
    await _capture(t, key, 'win_simple_home_narrow_light.png');

    // 5. Desktop Smart Diagnostics (Light & Dark)
    t.view.physicalSize = const Size(1280, 800);
    appendSample(state, 'warning', 'DNS timeout 198.51.100.48', 12);
    appendSample(state, 'warning', 'dial timeout proxy node', 8);
    appendSample(state, 'error', 'invalid rule yaml', 5);
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        child: Scaffold(
          body: RealLogsScreen(
            state: state,
            isDesktopLayout: true,
            initialTab: 2,
          ),
        ),
      ),
    );
    await _capture(t, key, 'win_simple_diagnostics_light.png');

    await t.pumpWidget(
      wrap(
        key: key,
        dark: true,
        child: Scaffold(
          body: RealLogsScreen(
            state: state,
            isDesktopLayout: true,
            initialTab: 2,
          ),
        ),
      ),
    );
    await _capture(t, key, 'win_simple_diagnostics_dark.png');

    // 6. Desktop Network Settings (Light)
    state.setTab(NavTab.networkDns);
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        child: Scaffold(
          body: RealNetworkScreen(state: state, isDesktopLayout: true),
        ),
      ),
    );
    await _capture(t, key, 'win_simple_network_light.png');

    // 7. Desktop Connections ("正在联网的应用", Light)
    state.setTab(NavTab.connections);
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        child: Scaffold(
          body: RealConnectionsScreen(state: state, isDesktopLayout: true),
        ),
      ),
    );
    await _capture(t, key, 'win_simple_connections_light.png');

    // 8. Desktop Subscriptions empty state ("添加订阅", Light)
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        child: Scaffold(
          body: SubscriptionsList(
            profiles: const [],
            applyState: const BackendProfileApplyState(),
            running: false,
            updating: const {},
            pending: null,
            busy: false,
            simple: true,
            recipeCount: 0,
            onImport: () {},
            onUpdateAll: () {},
            onTool: (_) {},
            onAction: (_, _) {},
          ),
        ),
      ),
    );
    await _capture(t, key, 'win_simple_subs_empty_light.png');

    // 9. Desktop Subscriptions load-failed recovery state (Light)
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        child: Scaffold(
          body: SubscriptionsList(
            profiles: const [],
            applyState: const BackendProfileApplyState(),
            running: false,
            updating: const {},
            pending: null,
            busy: false,
            simple: true,
            profilesLoadFailed: true,
            recipeCount: 0,
            onImport: () {},
            onUpdateAll: () {},
            onTool: (_) {},
            onAction: (_, _) {},
          ),
        ),
      ),
    );
    await _capture(t, key, 'win_simple_subs_load_fail_light.png');

    // 10. Desktop Subscriptions populated (Light)
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        child: Scaffold(
          body: SubscriptionsList(
            profiles: [
              SubscriptionProfile(
                id: 'demo-remote',
                name: '示例远程订阅',
                sourceType: SubscriptionSourceType.remoteUrl,
                url: 'https://example.invalid/sub',
                cachedYamlPath: 'C:/preview/demo.yaml',
                updatedAt: DateTime(2027, 1, 2, 12, 0),
                proxyCount: 17,
                groupCount: 3,
                ruleCount: 42,
                lastUpdateSucceeded: true,
              ),
              SubscriptionProfile(
                id: 'demo-local',
                name: '办公室本地配置',
                sourceType: SubscriptionSourceType.localFile,
                cachedYamlPath: 'C:/preview/local.yaml',
                updatedAt: DateTime(2027, 1, 1, 9, 30),
                proxyCount: 6,
                groupCount: 1,
                ruleCount: 12,
                lastUpdateSucceeded: true,
              ),
            ],
            applyState: const BackendProfileApplyState(
              selectedProfileId: 'demo-remote',
              appliedProfileId: 'demo-remote',
              status: ProfileApplyStatus.applied,
            ),
            running: true,
            updating: const {},
            pending: null,
            busy: false,
            simple: true,
            recipeCount: 0,
            onImport: () {},
            onUpdateAll: () {},
            onTool: (_) {},
            onAction: (_, _) {},
          ),
        ),
      ),
    );
    await _capture(t, key, 'win_simple_subs_list_light.png');

    // 11. Desktop More (Light)
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        child: Scaffold(body: MoreScreen(state: state, isDesktopLayout: true)),
      ),
    );
    await _capture(t, key, 'win_simple_more_light.png');

    expect(t.takeException(), isNull);
  });

  testWidgets('Stage B screenshots — Android Simple Mode', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final state = ReviewState(ReviewBackend(), reviewTab: NavTab.home);
    state.setUiMode(UiMode.simple);
    state.clearToast();
    addTearDown(() => cleanup(t, state));

    final key = GlobalKey();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);

    // 1. Mobile Home — First-use empty state (Light)
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        size: const Size(390, 844),
        child: AppShell(state: state),
      ),
    );
    await _capture(t, key, 'android_simple_home_first_use_light.png');

    // 2. Mobile Home — First-use empty state (Dark)
    await t.pumpWidget(
      wrap(
        key: key,
        dark: true,
        size: const Size(390, 844),
        child: AppShell(state: state),
      ),
    );
    await _capture(t, key, 'android_simple_home_first_use_dark.png');

    // 3. Mobile Home — Running state, 1.3x large text (Light)
    await t.runAsync(() async {
      await state.coreSession!.startCore();
      await state.coreSession!.refreshProxies();
    });
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        textScale: 1.3,
        size: const Size(390, 844),
        child: Scaffold(
          body: RealHomeScreen(state: state, isDesktopLayout: false),
        ),
      ),
    );
    await _capture(t, key, 'android_simple_home_large_text_light.png');

    // 4. Mobile Smart Diagnostics (Light)
    appendSample(state, 'warning', 'DNS timeout 198.51.100.48', 12);
    appendSample(state, 'warning', 'dial timeout proxy node', 8);
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        size: const Size(390, 844),
        child: Scaffold(
          body: RealLogsScreen(
            state: state,
            isDesktopLayout: false,
            initialTab: 2,
          ),
        ),
      ),
    );
    await _capture(t, key, 'android_simple_diagnostics_light.png');

    // 5. Mobile Network Settings (Light)
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        size: const Size(390, 844),
        child: Scaffold(
          body: RealNetworkScreen(state: state, isDesktopLayout: false),
        ),
      ),
    );
    await _capture(t, key, 'android_simple_network_light.png');

    // 6. Mobile More (Light)
    await t.pumpWidget(
      wrap(
        key: key,
        dark: false,
        size: const Size(390, 844),
        child: Scaffold(body: MoreScreen(state: state, isDesktopLayout: false)),
      ),
    );
    await _capture(t, key, 'android_simple_more_light.png');

    expect(t.takeException(), isNull);
  });
}
