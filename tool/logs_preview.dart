import 'package:thewyj_ui_prototype/models/ui_preferences.dart' show UiMode;
// Offline log fixture for layout review. No network IO.
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/shell/app_shell.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;

void appendSample(ReviewState state, String level, String message, int age) {
  state.coreSession!.logStore.append(
    CoreLogEntry(
      at: DateTime.now().subtract(Duration(seconds: age)),
      level: level,
      message: message,
    ),
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.logs);
  state.setUiMode(UiMode.pro, persist: false);
  const entries = [
    ('INFO', '已读取本地配置'),
    ('DEBUG', '加载规则集 · 局域网直连'),
    ('INFO', '订阅检查完成，未发现更改'),
    ('INFO', 'DNS 缓存已清空'),
    ('ERROR', '更新规则集失败，请检查来源地址'),
    ('DEBUG', '已匹配域名规则 · assets.example.org'),
    ('INFO', '节点测速完成 · 8 项'),
    ('WARNING', 'DNS 查询超时 · cdn.example.net'),
    ('INFO', '已恢复网络连接'),
    ('INFO', '已刷新系统代理状态'),
  ];
  for (final (i, row) in entries.indexed) {
    appendSample(state, row.$1, row.$2, (entries.length - i) * 7);
  }
  runApp(LogsPreview(state: state));
}

class LogsPreview extends StatelessWidget {
  const LogsPreview({super.key, required this.state});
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
                        '日志预览 · 受控数据 · 独立临时目录',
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
