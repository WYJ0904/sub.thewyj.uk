import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/node_actions.dart';
import 'package:thewyj_ui_prototype/screens/real_nodes_screen.dart';

import '../tool/nodes_preview.dart' show ReviewBackend;

const _names = ['🇹🇼 Alpha', '🇭🇰 Beta', '🇲🇴 Gamma'];

class _Driver extends ReviewBackend {
  @override
  Future<CoreProxiesSnapshot> listProxies() async => CoreProxiesSnapshot(
    groupNames: const ['测试组'],
    items: {
      '测试组': CoreProxyItem(
        name: '测试组',
        type: 'Selector',
        now: _names.first,
        all: _names,
      ),
      for (final name in _names)
        name: CoreProxyItem(name: name, type: 'Shadowsocks'),
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    EmojiAssetStore.instance.initializeFromMemory(
      twemojiPackBytes: File('assets/emoji/twemoji_72x72.pack')
          .readAsBytesSync(),
      flagsPackBytes: File('assets/emoji/flags_4x3_svg.pack').readAsBytesSync(),
      regionsJson: File('assets/emoji/regions.json').readAsStringSync(),
      manifestJson: File('assets/emoji/manifest.json').readAsStringSync(),
    );
  });

  testWidgets('Log burst and tab fades keep the incoming content attached', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1280, 800);
    addTearDown(t.view.reset);
    expect(t.binding.semanticsEnabled, isTrue);
    final dir = Directory.systemTemp.createTempSync('meridian-scroll-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final state = PrototypeState(
      runtimeMode: RuntimeMode.real,
      initialUiMode: UiMode.pro,
      preferencesStore: InMemoryUiPreferencesStore(),
      profileManager: ProfileManager(
        storageDir: dir.path,
        enableAutoUpdateTimer: false,
      ),
      sessionStore: MemoryRuntimeSessionStore(),
      isolatedCoreConfig: IsolatedCoreConfig(homeDir: dir.path),
      mihomoBackend: _Driver(),
    );
    final core = state.coreSession!;
    await core.startCore();
    state.setTab(NavTab.logs);
    var n = 0;
    void append(int count) {
      for (var i = 0; i < count; i++) {
        core.logStore.append(
          CoreLogEntry(
            at: DateTime.now(),
            level: 'info',
            message: 'message ${++n}',
          ),
        );
      }
    }

    append(1200);
    await t.pumpWidget(TheWyjPrototypeApp(state: state));
    await t.pumpAndSettle();
    final logs = find.semantics.byLabel(RegExp('message [0-9]+'));
    final alpha = find.semantics.byLabel(RegExp('Alpha'));
    expect(logs, findsWidgets);
    final list = find.byKey(const PageStorageKey('log-list'));
    await t.drag(list, const Offset(0, -420));
    for (var i = 0; i < 25; i++) {
      append(80);
      await t.pump(const Duration(milliseconds: 100));
      expect(logs, findsWidgets);
    }
    state.setTab(NavTab.nodes);
    await t.pump();
    expect(
      alpha,
      findsWidgets,
      reason: 'Incoming list is attached on the first fade frame',
    );
    final firstIds = alpha.evaluate().map((node) => node.id).toSet();
    await t.pump(const Duration(milliseconds: 32));
    expect(alpha.evaluate().map((node) => node.id), unorderedEquals(firstIds));
    await t.pumpAndSettle();
    expect(logs, findsNothing);
    expect(alpha.evaluate().map((node) => node.id), unorderedEquals(firstIds));
    void checkIcons(Finder parent) {
      final icons = find.descendant(
        of: parent,
        matching: find.byType(FlagIconWidget),
      );
      expect(
        t.widgetList<FlagIconWidget>(icons).map((icon) => icon.code),
        containsAll(['TW', 'HK', 'MO']),
      );
    }

    final page = find.byType(RealNodesScreen);
    checkIcons(page);
    final pick = pickQuickNode(t.element(page), core, (_) {});
    await t.pumpAndSettle();
    checkIcons(find.byType(ListTile));
    Navigator.of(t.element(page)).pop();
    await t.pumpAndSettle();
    await pick;
    state.setTab(NavTab.logs);
    await t.pump();
    expect(logs, findsWidgets);
    await t.pumpAndSettle();
    expect(alpha, findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
