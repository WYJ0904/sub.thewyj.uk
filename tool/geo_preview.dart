import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';

import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/rules_list.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;
import 'settings_preview.dart' show SettingsPreview;

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final dir = await Directory.systemTemp.createTemp('meridian-geo-review-');
  final manager = ProfileManager(
    storageDir: dir.path,
    enableAutoUpdateTimer: false,
  );
  await manager.initialize();
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.rules);
  state.profileManager?.dispose();
  state.profileManager = manager;
  manager.coreSession = state.coreSession;
  state.setUiMode(
    Platform.isWindows ? UiMode.pro : UiMode.simple,
    persist: false,
  );
  state.clearToast();
  final home = Directory(state.coreSession!.isolatedConfig.homeDir);
  await File('${home.path}/GEOIP.dat')
      .writeAsString('Meridian offline UI sample only');
  runApp(SettingsPreview(state: state, headline: '临时目录 · 示例文件非真实数据库'));
  await binding.endOfFrame;
  RulesList? list;
  void visit(Element e) {
    final w = e.widget;
    if (w is RulesList) list = w;
    e.visitChildren(visit);
  }

  binding.rootElement!.visitChildren(visit);
  list?.resources(2);
}
