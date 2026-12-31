import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;
import 'settings_preview.dart' show SettingsPreview;

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.settings);
  final dir = await Directory.systemTemp.createTemp('meridian-more-review-');
  final hub = SettingsHub(state, dir);
  hub.change({'language': 'zh', 'theme': 'light', 'mode': 'simple'});
  state.clearToast();
  runApp(SettingsPreview(state: state, headline: '更多功能预览 · 临时设置，仅开放本页与设置'));
  await binding.endOfFrame;
  VoidCallback? action;
  void find(Element e) {
    final w = e.widget;
    if (w is Text && (w.data == '更多功能' || w.data == '更多')) {
      e.visitAncestorElements((parent) {
        final p = parent.widget;
        if (p is InkWell && p.onTap != null) {
          action = p.onTap;
          return false;
        }
        if (p is GestureDetector && p.onTap != null) {
          action = p.onTap;
          return false;
        }
        return true;
      });
    }
    e.visitChildren(find);
  }

  binding.rootElement!.visitChildren(find);
  action?.call();
}
