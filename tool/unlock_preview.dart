// Explicit isolated sample vault. Never load a real profile or device credential.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/task13/records.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;
import 'settings_preview.dart' show SettingsPreview;

const reviewPhrase = 'MeridianDemo36';
Future<void> main() => runUnlockDemo();
Future<void> runUnlockDemo({bool create = false}) async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.settings);
  state.setUiMode(
    Platform.isAndroid ? UiMode.simple : UiMode.pro,
    persist: false,
  );
  state.clearToast();

  final dir = await Directory.systemTemp.createTemp('meridian-gate-preview-');
  final hub = SettingsHub(state, dir);
  hub.change({'language': 'zh', 'theme': 'light'});
  if (!create) {
    await Vault.unlock(hub.file, reviewPhrase);
  }
  runApp(
    SettingsPreview(
      key: ObjectKey(state),
      state: state,
      headline: create ? '临时资料库 · 仅用于体验创建' : '临时资料库 · 测试口令 $reviewPhrase',
    ),
  );
  await binding.endOfFrame;
  InkWell? target;
  void visit(Element e) {
    final w = e.widget;
    if (w is InkWell && w.key == const ValueKey('settings-go-1')) {
      target = w;
    }
    e.visitChildren(visit);
  }

  binding.rootElement!.visitChildren(visit);
  target?.onTap?.call();
}
