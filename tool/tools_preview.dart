import 'package:thewyj_ui_prototype/models/ui_preferences.dart' show UiMode;
// Local preference sandbox for layout review. No network IO.
import 'package:material_ui/material_ui.dart';

import 'dart:io';

import 'settings_preview.dart' show SettingsPreview;

import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.tools);
  state.setUiMode(
    Platform.isAndroid ? UiMode.simple : UiMode.pro,
    persist: false,
  );
  state.clearToast();
  runApp(SettingsPreview(state: state, headline: '工具预览 · 受控会话，仅预览本页'));
}
