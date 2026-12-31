import 'package:thewyj_ui_prototype/core/substore_engine.dart';

import 'visual_preview.dart' show visualSample;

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

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final dir = await Directory.systemTemp.createTemp(
    'meridian-workshop-review-',
  );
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
  final recipe = manager.createEmptyRecipe(name: '日常使用');
  await manager.saveRecipe(
    recipe.copyWith(
      operators: const [
        SubStoreOperatorConfig(
          id: 'clean',
          type: SubStoreOperatorType.filterUseless,
        ),
        SubStoreOperatorConfig(id: 'merge', type: SubStoreOperatorType.dedup),
      ],
    ),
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
  runApp(SettingsPreview(state: state, headline: '本地工坊 · 仅使用临时样例'));
  await binding.endOfFrame;
  SubscriptionsList? list;
  void visit(Element e) {
    final w = e.widget;
    if (w is SubscriptionsList) list = w;
    e.visitChildren(visit);
  }

  binding.rootElement!.visitChildren(visit);
  list?.onTool(3);
}
