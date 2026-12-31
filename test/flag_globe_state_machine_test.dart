import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';
import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/widgets/common_ui.dart';
import 'package:thewyj_ui_prototype/widgets/debug_panel.dart';

VerifiedExitSnapshot _snap(
  String code,
  int txId, {
  String? node,
  String? ip,
}) {
  return VerifiedExitSnapshot(
    regionCode: code,
    displayIp: ip ?? '203.0.113.$txId',
    city: code,
    isp: 'AS64512 TEST',
    nodeName: node ?? '$code-01',
    groupName: 'PROXY',
    outboundMode: GlobeOutboundMode.rule,
    txId: txId,
    verifiedAt: DateTime.utc(2026, 12, 30, 10, 0, txId % 60),
    isSimulated: true,
  );
}

void main() {
  setUpAll(() {
    final twBytes = File('assets/emoji/twemoji_72x72.pack').readAsBytesSync();
    final fiBytes = File('assets/emoji/flags_4x3_svg.pack').readAsBytesSync();
    final regionsJson = File('assets/emoji/regions.json').readAsStringSync();
    final manifestJson = File('assets/emoji/manifest.json').readAsStringSync();
    EmojiAssetStore.instance.initializeFromMemory(
      twemojiPackBytes: twBytes,
      flagsPackBytes: fiBytes,
      regionsJson: regionsJson,
      manifestJson: manifestJson,
    );
  });

  group('GlobeMotionMath deterministic trajectory & swap window', () {
    test('360° spin is monotonic and swaps texture ONLY inside back hemisphere (162°..198°)', () {
      double prevYaw = -1.0;
      double prevSwap = -1.0;
      for (var i = 0; i <= 200; i++) {
        final t = i / 200.0;
        final s = GlobeMotionMath.sampleSpin(t);
        expect(s.yawDegrees, greaterThanOrEqualTo(prevYaw - 1e-9));
        expect(s.swapMix, greaterThanOrEqualTo(prevSwap - 1e-9));
        prevYaw = s.yawDegrees;
        prevSwap = s.swapMix;

        if (s.yawDegrees <= 161.9) {
          expect(s.swapMix, 0.0, reason: 'Swapped too early at ${s.yawDegrees}°');
        }
        if (s.yawDegrees >= 198.1) {
          expect(s.swapMix, 1.0, reason: 'Swap incomplete at ${s.yawDegrees}°');
        }
      }
      final start = GlobeMotionMath.sampleSpin(0.0);
      final end = GlobeMotionMath.sampleSpin(1.0);
      expect(start.yawDegrees, closeTo(0.0, 1e-6));
      expect(start.swapMix, 0.0);
      expect(end.yawDegrees, closeTo(360.0, 1e-6));
      expect(end.swapMix, 1.0);
    });

    test('Reduced motion keeps yaw/tilt at 0 and performs linear short cross-dissolve', () {
      for (var i = 0; i <= 20; i++) {
        final t = i / 20.0;
        final s = GlobeMotionMath.sampleSpin(t, reducedMotion: true);
        expect(s.yawRadians, 0.0);
        expect(s.tiltRadians, 0.0);
        expect(s.swapMix, closeTo(t, 1e-9));
      }
    });

    test('Click wobble is bounded, damped, returns to 0, and disabled in reduced motion', () {
      var sawPositive = false;
      var sawNegative = false;
      for (var i = 0; i <= 100; i++) {
        final t = i / 100.0;
        final rad = GlobeMotionMath.sampleClickWobbleRadians(t, maxDegrees: 6.0);
        final deg = rad * 180.0 / 3.141592653589793;
        expect(deg.abs(), lessThanOrEqualTo(6.0001));
        if (deg > 0.5) sawPositive = true;
        if (deg < -0.5) sawNegative = true;
        expect(
          GlobeMotionMath.sampleClickWobbleRadians(t, maxDegrees: 6.0, reducedMotion: true),
          0.0,
        );
      }
      expect(sawPositive, isTrue);
      expect(sawNegative, isTrue);
      expect(GlobeMotionMath.sampleClickWobbleRadians(0.0, maxDegrees: 6.0), 0.0);
      expect(GlobeMotionMath.sampleClickWobbleRadians(1.0, maxDegrees: 6.0), 0.0);
    });

    test('Interrupt planner retargets before back-hemisphere and queues after', () {
      final early = GlobeMotionMath.resolveInterruptPlan(
        currentAngleNorm: 0.25,
        currentFromCode: 'HK',
        currentToCode: 'JP',
        nextToCode: 'US',
      );
      expect(early.action, InterruptAction.retargetInPlace);
      expect(early.fromCode, 'HK');
      expect(early.toCode, 'US');

      final late = GlobeMotionMath.resolveInterruptPlan(
        currentAngleNorm: 0.50,
        currentFromCode: 'HK',
        currentToCode: 'JP',
        nextToCode: 'US',
      );
      expect(late.action, InterruptAction.queueAfterCurrent);
      expect(late.fromCode, 'JP');
      expect(late.toCode, 'US');
    });
  });

  group('FlagGlobeStateMachine determinism & race protection', () {
    test('Keeps old verified flag until matching ExitVerifiedEvent commits', () {
      final sm = FlagGlobeStateMachine(initialVerifiedExit: _snap('HK', 1));
      final tx2 = sm.issueTxId();
      expect(
        sm.dispatch(
          ExitProbeStartedEvent(
            txId: tx2,
            groupName: 'PROXY',
            nodeName: 'TW-01',
            outboundMode: GlobeOutboundMode.rule,
          ),
        ),
        isTrue,
      );
      expect(sm.exitState, GlobeExitVerificationState.probing);
      // Old flag must stay visible during probe!
      expect(sm.displayedRegionCode, 'HK');
      expect(sm.transition.seq, 0);

      expect(sm.dispatch(ExitVerifiedEvent(snapshot: _snap('TW', tx2))), isTrue);
      expect(sm.exitState, GlobeExitVerificationState.verified);
      expect(sm.displayedRegionCode, 'TW');
      expect(sm.transition.fromCode, 'HK');
      expect(sm.transition.toCode, 'TW');
      expect(sm.transition.triggerSpin, isTrue);
      expect(sm.transition.isSameRegion, isFalse);
      expect(sm.lastCommittedTxId, tx2);
    });

    test('Rapid A -> B -> C drops delayed stale A and B responses; only C commits', () {
      final sm = FlagGlobeStateMachine(initialVerifiedExit: _snap('SG', 1));
      final txA = sm.issueTxId();
      final txB = sm.issueTxId();
      final txC = sm.issueTxId();

      sm.dispatch(ExitProbeStartedEvent(txId: txA, groupName: 'P', nodeName: 'HK-A', outboundMode: GlobeOutboundMode.rule));
      sm.dispatch(ExitProbeStartedEvent(txId: txB, groupName: 'P', nodeName: 'JP-B', outboundMode: GlobeOutboundMode.rule));
      sm.dispatch(ExitProbeStartedEvent(txId: txC, groupName: 'P', nodeName: 'US-C', outboundMode: GlobeOutboundMode.rule));
      expect(sm.cancelledCount, 2);
      expect(sm.displayedRegionCode, 'SG');

      // Stale A arrives early
      expect(sm.dispatch(ExitVerifiedEvent(snapshot: _snap('HK', txA))), isFalse);
      expect(sm.displayedRegionCode, 'SG');

      // C commits
      expect(sm.dispatch(ExitVerifiedEvent(snapshot: _snap('US', txC))), isTrue);
      expect(sm.displayedRegionCode, 'US');
      expect(sm.lastCommittedTxId, txC);

      // Delayed B arrives after C committed
      expect(sm.dispatch(ExitVerifiedEvent(snapshot: _snap('JP', txB))), isFalse);
      expect(sm.displayedRegionCode, 'US');
      expect(sm.ignoredStaleCount, 2);
      expect(sm.lastIgnoredTxId, txB);
    });

    test('Failure, timeout, and cancel never fake success and retain previous flag', () {
      final sm = FlagGlobeStateMachine(initialVerifiedExit: _snap('HK', 1, ip: '203.0.113.18'));

      final txFail = sm.issueTxId();
      sm.dispatch(ExitProbeStartedEvent(txId: txFail, groupName: 'P', nodeName: 'DE-01', outboundMode: GlobeOutboundMode.rule));
      sm.dispatch(ExitProbeFailedEvent(txId: txFail, reason: 'handshake error'));
      expect(sm.exitState, GlobeExitVerificationState.failed);
      expect(sm.displayedRegionCode, 'HK');
      expect(sm.displayIp, '203.0.113.18');

      final txTo = sm.issueTxId();
      sm.dispatch(ExitProbeStartedEvent(txId: txTo, groupName: 'P', nodeName: 'GB-01', outboundMode: GlobeOutboundMode.rule));
      sm.dispatch(ExitProbeTimedOutEvent(txId: txTo));
      expect(sm.exitState, GlobeExitVerificationState.timedOut);
      expect(sm.displayedRegionCode, 'HK');

      final txCancel = sm.issueTxId();
      sm.dispatch(ExitProbeStartedEvent(txId: txCancel, groupName: 'P', nodeName: 'MO-01', outboundMode: GlobeOutboundMode.rule));
      sm.dispatch(ExitProbeCancelledEvent(txId: txCancel));
      expect(sm.exitState, GlobeExitVerificationState.verified);
      expect(sm.displayedRegionCode, 'HK');
      expect(sm.cancelledCount, 1);
    });

    test('Same-region switch still triggers full 360° spin and commits latest txId', () {
      final sm = FlagGlobeStateMachine(initialVerifiedExit: _snap('HK', 1, node: 'HK-01'));
      final tx2 = sm.issueTxId();
      sm.dispatch(ExitProbeStartedEvent(txId: tx2, groupName: 'P', nodeName: 'HK-02', outboundMode: GlobeOutboundMode.rule));
      sm.dispatch(ExitVerifiedEvent(snapshot: _snap('HK', tx2, node: 'HK-02')));

      expect(sm.displayedRegionCode, 'HK');
      expect(sm.transition.seq, 1);
      expect(sm.transition.isSameRegion, isTrue);
      expect(sm.transition.triggerSpin, isTrue);
      expect(sm.lastCommittedTxId, tx2);
      expect(sm.verifiedExit?.nodeName, 'HK-02');
    });

    test('Offline, unknown, stopped core, and background pause continuous animation', () {
      final sm = FlagGlobeStateMachine(initialVerifiedExit: _snap('TW', 1));
      expect(sm.shouldRunSweepAnimation, isFalse);

      final tx = sm.issueTxId();
      sm.dispatch(ExitProbeStartedEvent(txId: tx, groupName: 'P', nodeName: 'JP', outboundMode: GlobeOutboundMode.rule));
      expect(sm.shouldRunSweepAnimation, isTrue);

      sm.dispatch(const AppVisibilityChangedEvent(false));
      expect(sm.shouldRunSweepAnimation, isFalse);

      sm.dispatch(const AppVisibilityChangedEvent(true));
      expect(sm.shouldRunSweepAnimation, isTrue);

      sm.dispatch(UnknownExitDetectedEvent(txId: tx, displayIp: '198.51.100.?'));
      expect(sm.displayedRegionCode, 'UNKNOWN');
      expect(sm.exitState, GlobeExitVerificationState.unknownRegion);
      expect(sm.shouldRunSweepAnimation, isFalse);

      sm.dispatch(const NetworkOfflineEvent());
      expect(sm.displayedRegionCode, 'OFFLINE');
      expect(sm.exitState, GlobeExitVerificationState.offline);
      expect(sm.shouldRunSweepAnimation, isFalse);

      sm.dispatch(const CoreStatusChangedEvent(GlobeCoreStatus.stopped));
      expect(sm.coreStatus, GlobeCoreStatus.stopped);
      expect(sm.shouldRunSweepAnimation, isFalse);
    });
  });

  group('Task 05 Widget & static network isolation tests', () {
    testWidgets('Tapping FlagGlobe ONLY fires rate-limited wobble; dragging is disabled; never navigates', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final state = PrototypeState(
        initialThemeMode: ThemeMode.dark,
        initialState: ProxyDemoState.connected,
        initialRegionCode: 'HK',
      );
      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      await tester.pump();

      expect(find.text('点击轻微摆动'), findsOneWidget);
      expect(find.textContaining('拖拽'), findsNothing);
      expect(find.text('点击球体切换节点 · 拖拽查看曲率'), findsNothing);
      // Formal home must NOT contain Task 05 debug scenario buttons
      expect(find.text('快速连切 A→B→C'), findsNothing);
      expect(find.text('同地区切换 (360°)'), findsNothing);

      final globeDetector = tester.widget<GestureDetector>(
        find.descendant(
          of: find.byType(FlagGlobe),
          matching: find.byType(GestureDetector),
        ),
      );
      expect(globeDetector.onPanStart, isNull);
      expect(globeDetector.onPanUpdate, isNull);
      expect(globeDetector.onPanEnd, isNull);

      final beforeTx = state.globeStateMachine.lastCommittedTxId;
      final beforeRegion = state.globeStateMachine.displayedRegionCode;
      await tester.tap(find.byType(FlagGlobe));
      await tester.pump(const Duration(milliseconds: 80));

      // No quick-node drawer opened, no switch triggered, no state change
      expect(find.text('快速切换节点'), findsNothing);
      expect(state.globeStateMachine.lastCommittedTxId, beforeTx);
      expect(state.globeStateMachine.displayedRegionCode, beforeRegion);

      // Dragging the globe must not trigger any switch or drawer.
      await tester.drag(find.byType(FlagGlobe), const Offset(120, 30));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('快速切换节点'), findsNothing);
      expect(state.globeStateMachine.lastCommittedTxId, beforeTx);
      expect(state.globeStateMachine.displayedRegionCode, beforeRegion);
    });

    testWidgets('Extended region switch updates desktop thumbnail MiniFlagSwatch without falling back to HK', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final state = PrototypeState(
        initialThemeMode: ThemeMode.dark,
        initialState: ProxyDemoState.connected,
        initialRegionCode: 'TW',
      );
      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      await tester.pump();

      state.selectRegion('NP', verifyDelay: const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();

      expect(state.globeStateMachine.displayedRegionCode, 'NP');
      final npSwatches = tester.widgetList<MiniFlagSwatch>(find.byType(MiniFlagSwatch));
      expect(npSwatches, isNotEmpty);
      for (final swatch in npSwatches) {
        expect(swatch.code, 'NP');
      }

      state.selectRegion('CQ', verifyDelay: const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();

      expect(state.globeStateMachine.displayedRegionCode, 'CQ');
      final cqSwatches = tester.widgetList<MiniFlagSwatch>(find.byType(MiniFlagSwatch));
      expect(cqSwatches, isNotEmpty);
      for (final swatch in cqSwatches) {
        expect(swatch.code, 'CQ');
      }
      await tester.pump(const Duration(milliseconds: 900));
    });

    testWidgets('Extended region switch updates mobile thumbnail MiniFlagSwatch without falling back to HK', (tester) async {
      tester.view.physicalSize = const Size(412, 892);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final state = PrototypeState(
        initialThemeMode: ThemeMode.dark,
        initialState: ProxyDemoState.connected,
        initialRegionCode: 'MO',
      );
      await tester.pumpWidget(TheWyjPrototypeApp(state: state));
      await tester.pump();

      state.selectRegion('EA', verifyDelay: const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();

      expect(state.globeStateMachine.displayedRegionCode, 'EA');
      final eaSwatches = tester.widgetList<MiniFlagSwatch>(find.byType(MiniFlagSwatch));
      expect(eaSwatches, isNotEmpty);
      for (final swatch in eaSwatches) {
        expect(swatch.code, 'EA');
      }
      await tester.pump(const Duration(milliseconds: 900));
    });

    testWidgets('Rapid clicking FlagGlobe obeys cooldown rate-limiting', (tester) async {
      final sm = FlagGlobeStateMachine(initialVerifiedExit: _snap('HK', 1));
      var clicks = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: FlagGlobe(
                stateMachine: sm,
                size: 160,
                reducedMotion: false,
                onClickFeedback: () => clicks++,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Immediate double tap should only trigger once due to 180ms cooldown.
      await tester.tap(find.byType(FlagGlobe));
      await tester.tap(find.byType(FlagGlobe));
      await tester.tap(find.byType(FlagGlobe));
      expect(clicks, 1);
    });

    testWidgets('Debug panel exposes Task 05 telemetry, race buttons, sliders, and NP/CH/VA/CQ/EA', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final state = PrototypeState();
      addTearDown(state.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showDebugPanel(context, state),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('旗帜球状态机实时遥测'), findsOneWidget);
      expect(find.text('同地区切换 (360°)'), findsOneWidget);
      expect(find.text('快速连切 A→B→C'), findsOneWidget);
      expect(find.text('模拟切换失败'), findsOneWidget);
      expect(find.text('模拟验证超时'), findsOneWidget);
      expect(find.text('尼泊尔'), findsOneWidget);
      expect(find.text('瑞士'), findsOneWidget);
      expect(find.text('梵蒂冈'), findsOneWidget);
      expect(find.text('萨克岛'), findsOneWidget);
      expect(find.text('休达及梅利利亚'), findsOneWidget);
      expect(find.byType(Slider), findsNWidgets(2));
    });

    test('Static zero-network audit on lib/globe/', () {
      final dir = Directory('lib/globe');
      final files = dir.listSync(recursive: true).whereType<File>();
      for (final file in files) {
        final content = file.readAsStringSync();
        expect(content.contains('dart:io'), isFalse, reason: '${file.path} imports dart:io');
        expect(content.contains('package:http'), isFalse, reason: '${file.path} uses http');
        expect(content.contains('http://'), isFalse, reason: '${file.path} contains http://');
        expect(content.contains('https://'), isFalse, reason: '${file.path} contains https://');
      }
    });
  });
}
