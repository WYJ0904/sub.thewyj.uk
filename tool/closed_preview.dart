import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';

import 'connections_preview.dart' show ConnectionFixture;
import 'nodes_preview.dart' show ReviewState;
import 'settings_preview.dart' show SettingsPreview;

Future<ReviewState> historyFixture(ConnectionFixture source) async {
  final state = ReviewState(source, reviewTab: NavTab.connections);
  final tm = state.coreSession!.telemetry;
  final rows = await source.listConnections();
  for (int length = rows.length; length >= 1; length--) {
    tm.ingestSnapshot(
      current: CoreTraffic.zero,
      total: CoreTraffic.zero,
      memory: CoreMemoryStats.zero,
      connections: rows.take(length).toList(),
      now: source.started.subtract(Duration(seconds: length * 18)),
    );
  }
  return state;
}

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final state = await historyFixture(ConnectionFixture());
  state.setUiMode(
    Platform.isWindows ? UiMode.pro : UiMode.simple,
    persist: false,
  );
  state.clearToast();
  runApp(SettingsPreview(state: state, headline: '连接记录 · 离线样例，不影响真实网络'));
  await binding.endOfFrame;
  VoidCallback? open;
  void visit(Element e) {
    final w = e.widget;
    if (w is TextButton && w.key == const ValueKey('history-open')) {
      open = w.onPressed;
    }
    if (w is PopupMenuButton<String> && w.tooltip == '连接操作') {
      open = () => w.onSelected?.call('history');
    }
    e.visitChildren(visit);
  }

  binding.rootElement!.visitChildren(visit);
  open?.call();
}
