// Explicit offline visual review entry point. Never imported by lib/main.dart.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/node_preferences.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/shell/app_shell.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

const samples = {
  '🇭🇰 香港 01': 34,
  '🇭🇰 香港 02': 41,
  '🇯🇵 东京 01': 56,
  '🇯🇵 大阪 02': 62,
  '🇸🇬 新加坡 01': 73,
  '🇹🇼 台北 01': 49,
  '🇲🇴 澳门 01': 47,
  '🇰🇷 首尔 01': 62,
  '🇺🇸 洛杉矶 01': 146,
  '🇺🇸 西雅图 02': 159,
  '🇬🇧 伦敦 01': -1,
  '🇩🇪 法兰克福 01': 205,
  '🇨🇦 温哥华 01': 183,
  '🇦🇺 悉尼 01': 212,
};

class ReviewBackend extends UnsupportedPlatformMihomoBackend {
  ReviewBackend() : super(platformReason: '本地预览');
  final groups = <String, List<String>>{
    '手动选择': samples.keys.toList(),
    '自动选择': samples.keys.take(8).toList(),
    '影音服务': samples.keys.skip(2).take(6).toList(),
    '工作': samples.keys.skip(6).toList(),
    '其他流量': ['手动选择', '自动选择', 'DIRECT'],
  };
  final selected = <String, String>{};
  bool running = false, seed = true;
  @override
  bool get isSupported => true;
  @override
  bool get isRunning => running;
  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    running = true;
  }

  @override
  Future<void> stop() async {
    running = false;
  }

  @override
  Future<CoreProxiesSnapshot> listProxies() async => CoreProxiesSnapshot(
    groupNames: groups.keys.toList(),
    items: {
      for (final g in groups.entries)
        g.key: CoreProxyItem(
          name: g.key,
          type: g.key == '自动选择' ? 'URLTest' : 'Selector',
          now: selected[g.key] ?? g.value.first,
          all: g.value,
        ),
      for (final n in samples.keys)
        n: CoreProxyItem(name: n, type: 'Shadowsocks', providerName: '本地预览'),
      'DIRECT': const CoreProxyItem(name: 'DIRECT', type: 'Direct'),
    },
  );
  @override
  Future<bool> selectProxy({
    required String groupName,
    required String proxyName,
  }) async {
    selected[groupName] = proxyName;
    return true;
  }

  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = '',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (!seed) {
      await Future<void>.delayed(
        Duration(milliseconds: 350 + ((samples[proxyName] ?? 50) * 3)),
      );
    }
    return samples[proxyName] ?? -2;
  }

  @override
  Future<IpProbeOutcome> probeOutboundIp({
    String proxyName = '',
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final code =
        EmojiAssetStore.instance.regions
            .detectFromNodeName(selected[proxyName] ?? samples.keys.first)
            ?.code ??
        'XX';
    return IpProbeOutcome(
      kind: IpProbeOutcomeKind.verified,
      info: IpLookupInfo(ip: '192.0.2.9', countryCode: code, sourceUrl: ''),
    );
  }
}

class ReviewState extends PrototypeState {
  ReviewState(ReviewBackend backend, {this.reviewTab = NavTab.nodes})
    : super(
        runtimeMode: RuntimeMode.real,
        mihomoBackend: backend,
        initialThemeMode: ThemeMode.light,
        preferencesStore: InMemoryUiPreferencesStore(),
      ) {
    coreSession!.dispose();
    coreSession = CoreSessionController(
      backend: backend,
      stateMachine: globeStateMachine,
      isolatedConfig: IsolatedCoreConfig(
        homeDir: Directory.systemTemp.createTempSync('meridian-review-').path,
      ),
      sessionStore: MemoryRuntimeSessionStore(),
      nodePrefsStore: InMemoryNodePrefsStore(),
      initialNodePrefs: NodeManagementPrefs(
        favorites: {samples.keys.first, samples.keys.elementAt(2)},
      ),
    );
    profileManager?.coreSession = coreSession;
    super.setTab(reviewTab);
  }
  final NavTab reviewTab;
  @override
  void setTab(NavTab tab) {
    if (tab != reviewTab) notifyMockAction('当前只预览此页面');
  }
}

Future<void> main() => runReview(ReviewBackend());

Future<void> runReview(ReviewBackend driver, {bool providers = false}) async {
  WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final state = ReviewState(driver);
  await state.coreSession!.startCore();
  if (!providers) await state.coreSession!.testGroupDelays('手动选择');
  driver.seed = false;
  runApp(
    ListenableBuilder(
      listenable: state,
      builder: (context, _) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildMeridianTheme(MeridianColors.light),
        darkTheme: buildMeridianTheme(MeridianColors.dark),
        themeMode: state.themeMode,
        builder: (context, child) {
          final c = MeridianColors.of(context);
          return Material(
            color: c.sidebar,
            child: SafeArea(
              child: Column(
                children: [
                  SizedBox(
                    height: 40,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          providers
                              ? '提供器预览 · 受控数据 · 不接入网络'
                              : '节点预览 · 受控数据 · 不接入网络',
                          style: TextStyle(fontSize: 12, color: c.inkBody),
                        ),
                        const SizedBox(width: 12),
                        IconButton(
                          onPressed: () => state.setThemeMode(
                            c.isDark ? ThemeMode.light : ThemeMode.dark,
                          ),
                          icon: Icon(
                            c.isDark
                                ? Icons.light_mode_outlined
                                : Icons.dark_mode_outlined,
                            size: 17,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(child: child!),
                ],
              ),
            ),
          );
        },
        home: AppShell(state: state, openProviders: providers),
      ),
    ),
  );
}
