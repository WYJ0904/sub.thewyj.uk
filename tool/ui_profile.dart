// Windows Profile-only Flutter timings. No network or OS take-over.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FrameTiming, FramePhase;

import 'package:flutter/foundation.dart' show kProfileMode;
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/main.dart' show TheWyjPrototypeApp;
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';

import 'nodes_preview.dart' show ReviewBackend;

class _Driver extends ReviewBackend {
  final names = List.generate(60, (i) => '测试节点 ${i + 1}');
  int tests = 0;
  @override
  Future<CoreProxiesSnapshot> listProxies() async => CoreProxiesSnapshot(
    groupNames: const ['测试组'],
    items: {
      '测试组': CoreProxyItem(
        name: '测试组',
        type: 'Selector',
        now: names.first,
        all: names,
      ),
      for (final name in names)
        name: CoreProxyItem(
          name: name,
          type: 'Shadowsocks',
          providerName: '控件测试',
        ),
    },
  );
  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = '',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    tests++;
    final ms = 80 + names.indexOf(proxyName) % 10 * 9;
    await Future<void>.delayed(Duration(milliseconds: ms));
    return ms;
  }
}

Future<void> main() async {
  if (!kProfileMode || !Platform.isWindows) {
    throw StateError('Requires Windows Profile mode');
  }
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final temp = await Directory.systemTemp.createTemp('meridian-ui-frames-');
  final driver = _Driver();
  final state = PrototypeState(
    runtimeMode: RuntimeMode.real,
    initialUiMode: UiMode.pro,
    initialThemeMode: ThemeMode.light,
    preferencesStore: InMemoryUiPreferencesStore(),
    profileManager: ProfileManager(
      storageDir: temp.path,
      enableAutoUpdateTimer: false,
    ),
    mihomoBackend: driver,
    sessionStore: MemoryRuntimeSessionStore(),
    isolatedCoreConfig: IsolatedCoreConfig(homeDir: temp.path),
  );
  final session = state.coreSession!;
  await session.startCore();
  state.setTab(NavTab.logs);
  final frames = <FrameTiming>[];
  binding.addTimingsCallback(frames.addAll);
  final windows = <Map<String, dynamic>>[];
  int sequence = 0;
  void append(int count) {
    for (int i = 0; i < count; i++) {
      sequence++;
      session.logStore.append(
        CoreLogEntry(
          at: DateTime.now(),
          level: i % 5 == 0 ? 'warning' : 'info',
          message: '本机界面测试 $sequence · 记录已接收',
        ),
      );
    }
  }

  append(1200);
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: [
          const ColoredBox(
            color: Color(0xfff5f5f7),
            child: Center(
              child: Text(
                '性能测量 · 受控数据 · 无真实代理',
                style: TextStyle(
                  fontSize: 14,
                  height: 2,
                  color: Color(0xff333333),
                ),
              ),
            ),
          ),
          Expanded(child: TheWyjPrototypeApp(state: state)),
        ],
      ),
    ),
  );
  Future<void> wait(int ms) async {
    await Future<void>.delayed(Duration(milliseconds: ms));
    await binding.endOfFrame;
  }

  ScrollPosition position() {
    final all = <ScrollPosition>[];
    void visit(Element e) {
      if (e is StatefulElement && e.state is ScrollableState) {
        final p = (e.state as ScrollableState).position;
        if (p.hasContentDimensions &&
            p.axis == Axis.vertical &&
            p.maxScrollExtent > 100) {
          all.add(p);
        }
      }
      e.visitChildren(visit);
    }

    binding.rootElement!.visitChildren(visit);
    all.sort((a, b) => b.maxScrollExtent.compareTo(a.maxScrollExtent));
    return all.first;
  }

  Future<void> measure(String name, Future<void> Function() action) async {
    await wait(600);
    final start = binding.currentSystemFrameTimeStamp.inMicroseconds;
    await action();
    await binding.endOfFrame;
    final end = binding.currentSystemFrameTimeStamp.inMicroseconds;
    windows.add({'scenario': name, 'start': start, 'end': end});
  }

  Future<void> move(int ms) async {
    final p = position();
    final target = p.maxScrollExtent.clamp(0.0, 3500.0);
    await p.animateTo(
      target,
      duration: Duration(milliseconds: ms),
      curve: Curves.linear,
    );
    await p.animateTo(
      0,
      duration: Duration(milliseconds: ms),
      curve: Curves.linear,
    );
  }

  await wait(1900);
  await move(420);
  await measure('logs_scroll', () => move(1700));
  await measure('logs_scroll_and_2000_appends', () async {
    int batches = 0;
    final tick = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      append(80);
      if (++batches == 25) timer.cancel();
    });
    await move(1800);
    tick.cancel();
  });
  state.setTab(NavTab.nodes);
  await wait(1000);
  await move(340);
  await measure('nodes_scroll_and_60_delays', () async {
    await Future.wait([
      session.testBatchDelays(driver.names, concurrency: 3),
      move(1950),
    ]);
  });
  await wait(1700);
  final raw = [
    for (final f in frames)
      [
        f.timestampInMicroseconds(FramePhase.vsyncStart),
        f.buildDuration.inMicroseconds,
        f.rasterDuration.inMicroseconds,
        f.totalSpan.inMicroseconds,
      ],
  ];
  final out = File(
    const String.fromEnvironment(
      'MERIDIAN_FRAME_REPORT',
      defaultValue: 'ui-profile.json',
    ),
  );
  await out.writeAsString(
    jsonEncode({
      'mode': 'profile',
      'os': 'windows',
      'controlled': true,
      'physicalSize': [
        binding.platformDispatcher.views.first.physicalSize.width,
        binding.platformDispatcher.views.first.physicalSize.height,
      ],
      'refreshHz': binding.platformDispatcher.views.first.display.refreshRate,
      'tests': driver.tests,
      'logsAdded': sequence - 1200,
      'windows': windows,
      'columns': ['vsync_us', 'ui_us', 'raster_us', 'span_us'],
      'frames': raw,
    }),
  );
  binding.removeTimingsCallback(frames.addAll);
  stdout.writeln('MERIDIAN_UI_TIMINGS_READY');
}
