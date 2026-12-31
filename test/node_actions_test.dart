import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/screens/node_actions.dart';

import '../tool/nodes_preview.dart' as demo;
import 'aux_host.dart';

void main() {
  testWidgets(
    '37 · missing input stays open, keyboard and mode changes retain drafts',
    (t) async {
      final state = demo.ReviewState(demo.ReviewBackend());
      addTearDown(state.dispose);
      await launch(t, (ctx) => loadLocalConfig(ctx, state.coreSession!));
      await press(t, '加载配置');
      expect(find.text('请选择配置文件。'), findsOneWidget);
      await press(t, '粘贴 YAML');
      await t.enterText(field('yaml'), 'rules: []');
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      await t.pumpAndSettle();
      await press(t, '本地文件');
      await press(t, '粘贴 YAML');
      expect(find.text('rules: []'), findsOneWidget);
      await press(t, '取消');
      expect(state.coreSession!.backendState.coreRunning, isFalse);
    },
  );
  testWidgets(
    '38 · filter and select a real controller member using the review adapter',
    (t) async {
      final backend = demo.ReviewBackend();
      final state = demo.ReviewState(backend);
      final core = state.coreSession!;
      addTearDown(state.dispose);
      await core.startCore();
      await launch(t, (ctx) => pickQuickNode(ctx, core, (_) {}));
      await t.enterText(field('search'), '不存在');
      await t.pumpAndSettle();
      expect(find.text('没有匹配的节点'), findsOneWidget);
      await t.enterText(field('search'), '东京');
      await t.pumpAndSettle();
      await t.tap(find.byType(ListTile).first);
      await t.pumpAndSettle();
      expect(backend.selected.values.single, contains('东京'));
      await core.focusGroup('自动选择');
      await press(t, '打开');
      expect(t.widget<ListTile>(find.byType(ListTile).first).enabled, isFalse);
      await press(t, '关闭');
    },
  );
  testWidgets('39 · independent switches and concurrency', (t) async {
    final state = demo.ReviewState(demo.ReviewBackend());
    addTearDown(state.dispose);
    final core = state.coreSession!;
    await launch(
      t,
      (_) {},
      child: ListenableBuilder(
        listenable: core,
        builder: (_, _) => NodePolicyPanel(core: core),
      ),
    );
    await t.tap(find.byType(Switch).first);
    await t.pumpAndSettle();
    expect(core.nodePrefs.autoSelectBest, isTrue);
    expect(core.nodePrefs.autoFailover, isFalse);
    await press(t, '并发上限');
    await t.tap(
      find.byWidgetPredicate(
        (w) => w is CheckedPopupMenuItem<int> && w.value == 12,
      ),
    );
    await t.pumpAndSettle();
    expect(core.nodePrefs.delayConcurrency, 12);
  });
  testWidgets('40 · invalid URL is rejected and presets update immediately', (
    t,
  ) async {
    final state = demo.ReviewState(demo.ReviewBackend());
    addTearDown(state.dispose);
    final core = state.coreSession!;
    await launch(t, (ctx) => editDelayUrl(ctx, core), wide: true);
    await t.enterText(field('url'), 'ftp://example.invalid');
    await press(t, '保存');
    expect(find.textContaining('请填写'), findsOneWidget);
    await press(t, 'www.apple.com');
    expect(
      t
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'www.apple.com'))
          .selected,
      isTrue,
    );
    await press(t, '保存');
    expect(Uri.parse(core.nodePrefs.delayTestUrl).host, 'www.apple.com');
  });
}
