import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/subscriptions_list.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;
import 'settings_preview.dart' show SettingsPreview;

const visualSample = '''
# Local preview, no real servers or credentials
mode: rule
proxies:
  - {name: '香港 01', type: socks5, server: hk.example.invalid, port: 1080, udp: true, x-extra: keep}
  - {name: '日本 01', type: http, server: jp.example.invalid, port: 8080}
  - {name: '新加坡 01', type: socks5, server: sg.example.invalid, port: 1080}
  - {name: '美国 01', type: http, server: us.example.invalid, port: 8080}
  - {name: '德国 01', type: socks5, server: de.example.invalid, port: 1080}
  - {name: '高速线路 01', type: http, server: relay.example.invalid, port: 8080}
proxy-groups:
  - name: 日常使用
    type: select
    proxies: [香港 01, 日本 01, 新加坡 01, 自动选择, DIRECT]
    x-meta: keep
  - name: 自动选择
    type: url-test
    proxies: [香港 01, 日本 01, 新加坡 01]
    url: https://example.invalid/test
    interval: 300
  - name: 影音
    type: select
    proxies: [美国 01, 日本 01, 德国 01]
  - name: 备用线路
    type: fallback
    proxies: [新加坡 01, 高速线路 01]
    url: https://example.invalid/test
    interval: 300
rules:
  - MATCH,日常使用
''';

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final dir = await Directory.systemTemp.createTemp('meridian-visual-review-');
  final manager = ProfileManager(
    storageDir: dir.path,
    enableAutoUpdateTimer: false,
  );
  await manager.initialize();
  await manager.importFromText(
    name: '示例配置',
    text: visualSample,
    forceSourceType: SubscriptionSourceType.pastedText,
  );
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.subscriptions);
  state.profileManager?.dispose();
  state.profileManager = manager;
  manager.coreSession = state.coreSession;
  state.setUiMode(
    Platform.isWindows ? UiMode.pro : UiMode.simple,
    persist: false,
  );
  state.clearToast();
  runApp(SettingsPreview(state: state, headline: '受控配置 · 仅使用临时样例'));
  await binding.endOfFrame;
  SubscriptionsList? list;
  void visit(Element e) {
    final w = e.widget;
    if (w is SubscriptionsList) list = w;
    e.visitChildren(visit);
  }

  binding.rootElement!.visitChildren(visit);
  list?.onTool(2);
}
