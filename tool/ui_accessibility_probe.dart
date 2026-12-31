// Runs the actual application shell with a disconnected in-memory driver.
// No native network setup, OS preference writes or global keyboard injection.
import 'dart:async';
import 'dart:io';

import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/main.dart' show TheWyjPrototypeApp;
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final sem = binding.ensureSemantics();
  void mark(String step) {
    stdout.writeln(
      'P16 ${DateTime.now().toIso8601String()} $step semantics=${binding.semanticsEnabled}',
    );
  }

  mark(kReleaseMode ? 'release' : 'debug');
  await EmojiRenderer.initialize();
  if (!(EmojiRenderer.store.hasEmojiKey('1f600') &&
      EmojiRenderer.store.resolveFlagKey('hk') != null)) {
    throw StateError('Missing pack data');
  }
  mark('EMOJI_OK');
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.tools);
  state.setUiMode(UiMode.pro, persist: false);
  state.clearToast();
  runApp(TheWyjPrototypeApp(state: state));
  Future<void> wait(int ms) async {
    await Future<void>.delayed(Duration(milliseconds: ms));
    await binding.endOfFrame;
  }

  T? find<T extends Widget>(bool Function(T) match) {
    T? hit;
    void visit(Element e) {
      final w = e.widget;
      if (w is T && match(w)) hit = w;
      e.visitChildren(visit);
    }

    binding.rootElement!.visitChildren(visit);
    return hit;
  }

  void inspect(String phase, bool dialog) {
    var scopes = 0, sliders = 0, nodes = 0;
    bool visit(SemanticsNode node) {
      final data = node.getSemanticsData();
      if (data.flagsCollection.scopesRoute) scopes++;
      if (data.flagsCollection.isSlider) sliders++;
      nodes++;
      node.visitChildren(visit);
      return true;
    }

    final root =
        binding.renderViews.first.owner?.semanticsOwner?.rootSemanticsNode;
    if (root == null) throw StateError('No root semantics node');
    visit(root);
    mark('$phase scopes=$scopes sliders=$sliders nodes=$nodes');
    if (dialog && (scopes == 0 || sliders == 0)) {
      throw StateError('Missing dialog semantics');
    }
    if (!dialog && sliders != 0) throw StateError('Stale slider semantics');
  }

  Future<void> drag(int i) async {
    RenderBox? box;
    void visit(Element e) {
      if (e.widget is Slider) box = e.findRenderObject() as RenderBox?;
      e.visitChildren(visit);
    }

    binding.rootElement!.visitChildren(visit);
    final b = box!;
    final start = b.localToGlobal(
      Offset(b.size.width * 0.45, b.size.height / 2),
    );
    final prev = state.globeStateMachine.motionConfig.clampedSpinDurationMs;
    final pointer = i + 100;
    final view = binding.platformDispatcher.implicitView!.viewId;
    binding.handlePointerEvent(
      PointerDownEvent(viewId: view, pointer: pointer, position: start),
    );
    await wait(60);
    final delta = Offset(i.isEven ? 48 : -36, 0);
    binding.handlePointerEvent(
      PointerMoveEvent(
        viewId: view,
        pointer: pointer,
        position: start + delta,
        delta: delta,
      ),
    );
    await wait(95);
    binding.handlePointerEvent(
      PointerUpEvent(viewId: view, pointer: pointer, position: start + delta),
    );
    await wait(120);
    final next = state.globeStateMachine.motionConfig.clampedSpinDurationMs;
    mark('DRAG_$i $prev->$next');
    if (next == prev) throw StateError('Slider value did not change');
  }

  await wait(1300);
  inspect('INITIAL', false);
  for (int i = 1; i <= 4; i++) {
    mark('OPEN_$i');
    final button = find<InkWell>(
      (w) => w.key == const ValueKey('tools-runtime'),
    );
    if (button == null) throw StateError('Missing diagnostics launcher');
    button.onTap!();
    await wait(620);
    if (find<Text>((w) => w.data == '运行诊断面板') == null) {
      throw StateError('Missing diagnostics');
    }
    inspect('VISIBLE_$i', true);
    if (i > 1) {
      await drag(i);
      if (i == 3) state.setThemeMode(ThemeMode.dark);
      state.coreSession!.setMaskIp(i.isEven);
      find<InkWell>((w) => w.key == const ValueKey('runtime-details'))?.onTap
          ?.call();
      mark('CHANGE_$i');
      await wait(530);
    }
    mark('CLOSE_$i');
    final close = find<IconButton>((w) => w.tooltip == '关闭');
    if (close == null) throw StateError('Missing close');
    close.onPressed!();
    await wait(600);
    if (find<Text>((w) => w.data == '运行诊断面板') != null) {
      throw StateError('Stale popup');
    }
    inspect('CLOSED_$i', false);
  }
  await wait(700);
  if (!binding.semanticsEnabled) throw StateError('Accessibility unavailable');
  mark('PROBE_COMPLETE');
  // Keep the handle live for the life of the test, including native UIA reads.
  if (Platform.environment['P16_STAY'] != 'yes') {
    await stdout.flush();
    exit(0);
  }
  Timer.periodic(
    const Duration(seconds: 15),
    (_) => mark('LIVE handle=${sem.hashCode}'),
  );
}
