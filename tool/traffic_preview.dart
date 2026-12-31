import 'package:thewyj_ui_prototype/models/ui_preferences.dart' show UiMode;
// Offline traffic fixture for layout review. No network IO.
import 'package:material_ui/material_ui.dart';

import 'dart:io';

import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/shell/app_shell.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;

class _Quota extends ProfileManager {
  _Quota()
    : super(
        storageDir: Directory.systemTemp.createTempSync('meridian-stats-').path,
        enableAutoUpdateTimer: false,
      );
  @override
  SubscriptionProfile get activeProfile => const SubscriptionProfile(
    id: 'traffic-sample',
    name: '本地样例',
    sourceType: SubscriptionSourceType.pastedText,
    cachedYamlPath: '',
    userinfo: SubscriptionUserinfo(
      totalBytes: 200 << 30,
      uploadBytes: 6 << 30,
      downloadBytes: 57 << 30,
    ),
  );
}

void choose(String id) {
  InkWell? target;
  void visit(Element e) {
    final w = e.widget;
    if (w is InkWell && w.key == ValueKey(id)) target = w;
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement!.visitChildren(visit);
  target?.onTap?.call();
}

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.logs);
  state.profileManager?.dispose();
  state.profileManager = _Quota();
  state.setUiMode(UiMode.pro, persist: false);
  state.clearToast();
  final now = DateTime.now();
  const apps = ['浏览器', '视频播放器', '文件同步', '邮件', '应用商店'];
  const domains = [
    'docs.example.org',
    'video.example.org',
    'sync.example.org',
    'mail.example.org',
    'apps.example.org',
  ];
  final history = state.coreSession!.telemetry.history;
  for (int i = 0; i < 744; i++) {
    final at = now.subtract(Duration(hours: i));
    final j = (i + i ~/ 7) % 5;
    final load = (11 + (i * 17 + i ~/ 3 * 13) % 29) * (i ~/ 24 % 5 + 2);
    history.record(
      at: at,
      deltaUp: (load * (1 + i % 3) * 32000),
      deltaDown: (load * (5 - j) * 180000),
      app: apps[j],
      domain: domains[j],
      policy: i.isOdd ? '自动选择' : '手动选择',
      node: i.isOdd ? '线路 01' : '线路 02',
      protocol: i % 5 == 0 ? 'UDP' : 'TCP',
    );
  }
  runApp(TrafficPreview(state: state));
  await binding.endOfFrame;
  choose('logs-tab-1');
  await binding.endOfFrame;
  choose('range-thisMonth');
}

class TrafficPreview extends StatelessWidget {
  const TrafficPreview({super.key, required this.state});
  final ReviewState state;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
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
                        '流量统计 · 受控数据 · 独立临时目录',
                        style: TextStyle(fontSize: 12, color: c.inkBody),
                      ),
                      const SizedBox(width: 8),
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
      home: AppShell(state: state),
    ),
  );
}
