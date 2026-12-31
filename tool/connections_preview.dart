// Offline telemetry fixture for layout review. No network IO.
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/shell/app_shell.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;

class ConnectionFixture extends ReviewBackend {
  final started = DateTime.now();
  final closed = <String>{};
  int sample = 0;
  static const data = [
    (
      'video.example.org',
      '视频播放器',
      'tcp',
      '443',
      '香港 01',
      '流媒体',
      'DOMAIN-SUFFIX',
    ),
    ('docs.example.net', '浏览器', 'udp', '443', '东京 01', '工作', 'DOMAIN'),
    ('sync.example.org', '同步服务', 'tcp', '443', 'DIRECT', '', 'GEOIP'),
    ('assets.example.com', '浏览器', 'tcp', '443', '香港 01', '手动选择', 'RULE-SET'),
    ('images.example.net', '相册', 'udp', '443', '新加坡 01', '手动选择', 'MATCH'),
    ('mail.example.org', '邮件', 'tcp', '993', '东京 01', '工作', 'DOMAIN'),
    ('dns.example.com', '系统服务', 'udp', '53', 'DIRECT', '', 'IP-CIDR'),
    (
      'media.example.net',
      '音乐播放器',
      'tcp',
      '443',
      '香港 01',
      '流媒体',
      'DOMAIN-SUFFIX',
    ),
    ('store.example.org', '应用商店', 'tcp', '443', 'DIRECT', '', 'MATCH'),
  ];
  @override
  Future<List<CoreConnectionItem>> listConnections() async {
    sample++;
    return [
      for (final (i, d) in data.indexed)
        if (!closed.contains('row$i'))
          CoreConnectionItem(
            id: 'row$i',
            host: '${d.$1}:${d.$4}',
            rawHost: d.$1,
            destinationPort: d.$4,
            network: d.$3,
            type: d.$3 == 'tcp' ? 'HTTPS' : 'UDP',
            sourceIP: '192.0.2.20',
            sourcePort: '${49000 + i}',
            destinationIP: '198.51.100.${18 + i}',
            dnsMode: 'normal',
            process: d.$2,
            start: started
                .subtract(Duration(seconds: 7 + i * 37))
                .toIso8601String(),
            chains: [d.$5, if (d.$6.isNotEmpty) d.$6],
            rule: d.$7,
            rulePayload: d.$7 == 'MATCH'
                ? ''
                : d.$7 == 'DOMAIN-SUFFIX'
                ? 'example.org'
                : d.$1,
            upload: (sample + 3) * (i + 1) * 740,
            download: (sample + 4) * (2100000 ~/ (1 + i * i * 2)),
          ),
    ];
  }

  @override
  Future<void> closeConnection(String id) async {
    closed.add(id);
  }

  @override
  Future<void> closeAllConnections() async {
    for (int i = 0; i < data.length; i++) {
      closed.add('row$i');
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final driver = ConnectionFixture();
  final state = ReviewState(driver, reviewTab: NavTab.connections);
  await state.coreSession!.startCore();
  runApp(ConnectionPreview(state: state));
}

class ConnectionPreview extends StatelessWidget {
  const ConnectionPreview({super.key, required this.state});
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
                        '连接预览 · 受控数据 · 不影响真实网络',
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
