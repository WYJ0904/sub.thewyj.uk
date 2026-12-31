import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;
import 'logs_preview.dart' show appendSample;
import 'settings_preview.dart' show SettingsPreview;

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.logs);
  state.setUiMode(
    Platform.isAndroid ? UiMode.simple : UiMode.pro,
    persist: false,
  );
  state.coreSession!.setMaskIp(true);
  state.clearToast();
  appendSample(state, 'error', '配置校验失败 · invalid rule', 205);
  appendSample(state, 'warning', 'DNS timeout · assets.example.invalid', 153);
  appendSample(state, 'warning', 'DNS timeout · images.example.invalid', 114);
  appendSample(state, 'warning', 'DNS timeout · 192.0.2.47', 77);
  appendSample(state, 'warning', 'dial example.invalid:443 refused', 35);
  runApp(SettingsPreview(state: state, headline: '诊断预览 · 临时日志，不访问网络'));
  await binding.endOfFrame;
  InkWell? tab;
  void visit(Element e) {
    final w = e.widget;
    if (w is InkWell && w.key == const ValueKey('logs-tab-2')) tab = w;
    e.visitChildren(visit);
  }

  binding.rootElement!.visitChildren(visit);
  tab?.onTap?.call();
}
