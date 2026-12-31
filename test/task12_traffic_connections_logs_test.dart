import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/traffic_telemetry.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/real_connections_screen.dart';
import 'package:thewyj_ui_prototype/screens/real_home_screen.dart';
import 'package:thewyj_ui_prototype/screens/real_logs_screen.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

class _NoopPrefsStore implements UiPreferencesStore {
  @override
  Future<UiMode?> loadUiMode() async => null;

  @override
  Future<void> saveUiMode(UiMode mode) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    EmojiAssetStore.instance.initializeFromMemory(
      twemojiPackBytes: File('assets/emoji/twemoji_72x72.pack').readAsBytesSync(),
      flagsPackBytes: File('assets/emoji/flags_4x3_svg.pack').readAsBytesSync(),
      regionsJson: File('assets/emoji/regions.json').readAsStringSync(),
      manifestJson: File('assets/emoji/manifest.json').readAsStringSync(),
    );
  });

  tearDown(() {
    LogRedactor.clearRegisteredSecrets();
  });

  group('LogRedactor & DiagnosticsEngine', () {
    test('redacts subscription URLs, secrets, proxy URIs, auth headers, and emails', () {
      const subUrl = 'https://sub.example.com/api/v1/client/subscribe?token=secretTok987654&flag=clash';
      LogRedactor.registerSensitiveValue(subUrl);
      LogRedactor.registerSensitiveValue('SuperSecretControllerKey!');

      final input = 'fetch $subUrl failed; secret: SuperSecretControllerKey!; '
          'Authorization: Bearer abcdefgh12345678; '
          'node=vless://uuid-1234@1.2.3.4:443?security=reality#US; '
          'password=MyPassword99; user=alice.smith@example.org';
      final redacted = LogRedactor.redact(input);

      expect(redacted.contains('secretTok987654'), isFalse);
      expect(redacted.contains('SuperSecretControllerKey!'), isFalse);
      expect(redacted.contains('abcdefgh12345678'), isFalse);
      expect(redacted.contains('uuid-1234'), isFalse);
      expect(redacted.contains('MyPassword99'), isFalse);
      expect(redacted.contains('alice.smith@example.org'), isFalse);
      expect(redacted, contains('[REDACTED]'));
      expect(redacted, contains('a***@example.org'));
    });

    test('diagnoses all 5 required failure domains cleanly from real logs', () {
      final now = DateTime.now();
      final logs = [
        CoreLogEntry(at: now, level: 'error', message: 'FlClashCore 意外退出（exitCode=2）'),
        CoreLogEntry(at: now, level: 'warning', message: 'DNS lookup failed: SERVFAIL on example.com'),
        CoreLogEntry(at: now, level: 'warning', message: 'dial US-1 failed: TLS handshake timeout'),
        CoreLogEntry(at: now, level: 'error', message: '配置校验失败：yaml: line 12: did not find expected key'),
        CoreLogEntry(at: now, level: 'warning', message: '系统代理端口冲突 7890，拒绝覆盖 Clash Party'),
      ];
      final findings = DiagnosticsEngine.diagnose(logs);
      final domains = findings.map((f) => f.domain).toSet();
      expect(domains, contains(DiagnosticDomain.coreError));
      expect(domains, contains(DiagnosticDomain.dnsFailure));
      expect(domains, contains(DiagnosticDomain.nodeFailure));
      expect(domains, contains(DiagnosticDomain.configError));
      expect(domains, contains(DiagnosticDomain.systemTakeoverError));
    });

    test('LogStore enforces pause buffer, memory cap, disk rotation, and export redaction', () async {
      final tmp = await Directory.systemTemp.createTemp('thewyj_t12_logstore_');
      try {
        final store = LogStore(
          logDirPath: tmp.path,
          maxMemoryEntries: 100,
          maxDiskFileBytes: 64 * 1024,
          maxDiskFiles: 2,
        );
        for (var i = 0; i < 150; i++) {
          store.append(
            CoreLogEntry(
              at: DateTime.now(),
              level: i.isEven ? 'info' : 'warning',
              message: 'entry #$i secret=TOPSECRET_$i',
            ),
          );
        }
        expect(store.entryCount, 100);
        expect(store.droppedCount, 50);
        expect(store.entries.every((e) => !e.message.contains('TOPSECRET_')), isTrue);

        // Pause buffering
        store.setPaused(true);
        final beforePause = store.entryCount;
        store.append(CoreLogEntry(at: DateTime.now(), level: 'error', message: 'paused msg'));
        expect(store.entryCount, beforePause);
        expect(store.pausedBufferedCount, 1);
        store.setPaused(false);
        expect(store.pausedBufferedCount, 0);
        expect(store.entries.first.message, 'paused msg');

        // Disk flush & export
        await store.flushDisk();
        final diskBytes = await store.diskUsageBytes();
        expect(diskBytes, greaterThan(0));
        expect(diskBytes, lessThanOrEqualTo(store.maxTotalDiskBytes + 4096));

        final out = await store.exportToFile('${tmp.path}${Platform.pathSeparator}export.txt');
        final content = await out.readAsString();
        expect(content, isNot(contains('TOPSECRET_')));
        expect(content, contains('[REDACTED]'));

        // Clear disk & memory
        await store.clear(clearDisk: true);
        expect(store.entryCount, 0);
        expect(await store.diskUsageBytes(), 0);
        store.dispose();
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });

  group('TrafficTelemetryController & TrafficHistoryStore', () {
    test('handles counter reset, core restart, unattributed bytes, and retention persistence', () async {
      final tmp = await Directory.systemTemp.createTemp('thewyj_t12_hist_');
      final histPath = '${tmp.path}${Platform.pathSeparator}traffic_history.json';
      try {
        final store = TrafficHistoryStore(storageFilePath: histPath, retentionDays: 30);
        final tm = TrafficTelemetryController(historyStore: store, autoSaveEveryTicks: 999);
        final t0 = DateTime(2026, 12, 30, 10, 0, 0);

        // First poll with one active connection and extra unattributed bytes.
        tm.ingestSnapshot(
          current: const CoreTraffic(up: 1000, down: 5000),
          total: const CoreTraffic(up: 1500, down: 6000),
          memory: CoreMemoryStats.zero,
          now: t0,
          currentNodeName: 'US-01',
          currentGroupName: 'Proxy',
          connections: const [
            CoreConnectionItem(
              id: 'c1',
              host: 'example.com:443',
              network: 'tcp',
              type: 'HTTP',
              chains: ['US-01', 'Proxy'],
              rule: 'DOMAIN-SUFFIX',
              rulePayload: 'example.com',
              upload: 1000,
              download: 5000,
              process: 'curl.exe',
            ),
          ],
        );
        expect(tm.sessionUpBytes, 1500);
        expect(tm.sessionDownBytes, 6000);
        expect(tm.activeConnectionCount, 1);

        // Counter reset (core restarted silently with lower counters!)
        tm.ingestSnapshot(
          current: const CoreTraffic(up: 200, down: 400),
          total: const CoreTraffic(up: 200, down: 400),
          memory: CoreMemoryStats.zero,
          now: t0.add(const Duration(seconds: 2)),
          currentNodeName: 'JP-01',
          currentGroupName: 'Proxy',
          connections: const [
            CoreConnectionItem(
              id: 'c2',
              host: 'no-proc.test:443',
              network: 'udp',
              type: 'TUN',
              chains: ['JP-01', 'Proxy'],
              rule: 'MATCH',
              rulePayload: '',
              upload: 200,
              download: 400,
            ),
          ],
        );
        expect(tm.counterResetCount, 1);
        expect(tm.sessionUpBytes, 1700);
        expect(tm.sessionDownBytes, 6400);
        // c1 moved to closed, c2 active!
        expect(tm.activeConnectionCount, 1);
        expect(tm.closedConnectionCount, 1);
        expect(tm.closedConnections.first.id, 'c1');
        expect(tm.activeConnections.first.item.appName, '未知应用');
        expect(tm.activeConnections.first.item.protocolLabel, 'QUIC');

        // Persist and reload from disk
        await store.save(force: true);
        final reloaded = TrafficHistoryStore(storageFilePath: histPath, retentionDays: 30);
        await reloaded.load();
        final summary = reloaded.query(kind: TrafficRangeKind.today, now: t0);
        expect(summary.totalUpBytes, 1700);
        expect(summary.totalDownBytes, 6400);
        expect(summary.rankFor(TrafficDimension.app).map((e) => e.key), contains('curl.exe'));
        expect(summary.rankFor(TrafficDimension.app).map((e) => e.key), contains('未知应用'));
        expect(summary.rankFor(TrafficDimension.node).map((e) => e.key), containsAll(['US-01', 'JP-01']));

        // Retention pruning
        reloaded.record(
          at: t0.subtract(const Duration(days: 45)),
          deltaUp: 100,
          deltaDown: 200,
          app: 'old.exe',
        );
        expect(reloaded.pruneExpired(now: t0), 1);
        await reloaded.clearAll();
        expect(reloaded.query(kind: TrafficRangeKind.today, now: t0).totalBytes, 0);

        tm.dispose();
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('high-volume benchmark: 1,200 connections & 5,000 logs stay bounded', () {
      final tm = TrafficTelemetryController(maxClosedConnections: 500);
      final logStore = LogStore(maxMemoryEntries: 2000);
      final now = DateTime.now();

      final swConn = Stopwatch()..start();
      final conns = List.generate(
        1200,
        (i) => CoreConnectionItem(
          id: 'conn-$i',
          host: 'host-$i.example.com:443',
          network: i.isEven ? 'tcp' : 'udp',
          type: 'HTTP',
          chains: ['Node-${i % 8}', 'Proxy'],
          rule: 'MATCH',
          rulePayload: '',
          upload: 1024 * (i % 10 + 1),
          download: 4096 * (i % 10 + 1),
          process: i % 5 == 0 ? '' : 'app-${i % 12}.exe',
        ),
      );
      tm.ingestSnapshot(
        current: const CoreTraffic(up: 50000, down: 250000),
        total: const CoreTraffic(up: 1000000, down: 5000000),
        memory: CoreMemoryStats.zero,
        connections: conns,
        now: now,
      );
      swConn.stop();

      final swLog = Stopwatch()..start();
      for (var i = 0; i < 5000; i++) {
        logStore.append(
          CoreLogEntry(
            at: now,
            level: i % 10 == 0 ? 'error' : 'info',
            message: 'high volume log #$i host=sub.test/api?token=abc$i',
          ),
        );
      }
      swLog.stop();

      expect(tm.activeConnectionCount, 1200);
      expect(logStore.entryCount, 2000);
      expect(logStore.droppedCount, 3000);
      // Verify bounded memory & fast execution (sanity bounds)
      final rssMb = ProcessInfo.currentRss / (1024 * 1024);
      // ignore: avoid_print
      print(
        'BENCH_T12_VOLUME conns=${tm.activeConnectionCount} ingestMs=${swConn.elapsedMilliseconds} '
        'logs=5000(kept=${logStore.entryCount},dropped=${logStore.droppedCount}) '
        'logMs=${swLog.elapsedMilliseconds} rssMb=${rssMb.toStringAsFixed(1)}',
      );
      expect(swConn.elapsedMilliseconds, lessThan(2000));
      expect(swLog.elapsedMilliseconds, lessThan(5000));

      tm.dispose();
      logStore.dispose();
    });
  });

  group('Task 12 Widget & Rebuild Isolation Tests', () {
    testWidgets('traffic chart refresh does NOT rebuild FlagGlobe or CoreSession listeners', (tester) async {
      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        initialUiMode: UiMode.pro,
        preferencesStore: _NoopPrefsStore(),
        mihomoBackend: UnsupportedPlatformMihomoBackend(platformReason: 'test'),
        isolatedCoreConfig: const IsolatedCoreConfig(homeDir: ''),
      );
      addTearDown(state.dispose);

      var coreSessionNotifications = 0;
      state.coreSession!.addListener(() => coreSessionNotifications++);

      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.dark),
          home: Scaffold(
            body: RealHomeScreen(state: state, isDesktopLayout: true),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(FlagGlobe), findsOneWidget);

      final beforeNotifies = coreSessionNotifications;
      final beforeGlobeEl = tester.element(find.byType(FlagGlobe));

      // Simulate 10 consecutive 1-second telemetry refreshes.
      final base = DateTime(2026, 12, 30, 12, 0, 0);
      for (var i = 1; i <= 10; i++) {
        state.coreSession!.telemetry.ingestSnapshot(
          current: CoreTraffic(up: 1024 * i, down: 4096 * i),
          total: CoreTraffic(up: 1024 * i * 2, down: 4096 * i * 2),
          memory: CoreMemoryStats.zero,
          connections: const [],
          now: base.add(Duration(seconds: i)),
        );
        await tester.pump();
      }

      // CoreSessionController MUST NOT have emitted notifications for telemetry ticks.
      expect(coreSessionNotifications, beforeNotifies);
      // FlagGlobe element identity stays completely intact with zero rebuild triggers.
      expect(tester.element(find.byType(FlagGlobe)), same(beforeGlobeEl));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Connections & Logs screens render cleanly on desktop and 360px mobile in both modes', (tester) async {
      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        initialUiMode: UiMode.pro,
        preferencesStore: _NoopPrefsStore(),
        mihomoBackend: UnsupportedPlatformMihomoBackend(platformReason: 'test'),
        isolatedCoreConfig: const IsolatedCoreConfig(homeDir: ''),
      );
      addTearDown(state.dispose);

      state.coreSession!.telemetry.ingestSnapshot(
        current: const CoreTraffic(up: 2048, down: 16384),
        total: const CoreTraffic(up: 4096, down: 32768),
        memory: CoreMemoryStats.zero,
        connections: const [
          CoreConnectionItem(
            id: 'w1',
            host: 'api.example.com:443',
            network: 'tcp',
            type: 'HTTPS',
            chains: ['US-Node', 'Proxy'],
            rule: 'DOMAIN-SUFFIX',
            rulePayload: 'example.com',
            upload: 2048,
            download: 16384,
            process: 'browser.exe',
          ),
        ],
      );
      state.coreSession!.logStore.append(
        CoreLogEntry(
          at: DateTime.now(),
          level: 'warning',
          message: 'DNS timeout for test.local',
        ),
      );

      for (final sz in const [Size(1280, 800), Size(360, 780)]) {
        for (final mode in const [UiMode.pro, UiMode.simple]) {
          state.setUiMode(mode, persist: false);
          await tester.binding.setSurfaceSize(sz);
          final isDesktop = sz.width >= 760;

          await tester.pumpWidget(
            MaterialApp(
              theme: buildMeridianTheme(MeridianColors.light),
              home: Scaffold(
                body: RealConnectionsScreen(state: state, isDesktopLayout: isDesktop),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull, reason: 'Connections overflow at $sz $mode');

          for (final tab in const [0, 1, 2]) {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildMeridianTheme(MeridianColors.light),
                home: Scaffold(
                  body: RealLogsScreen(
                    state: state,
                    isDesktopLayout: isDesktop,
                    initialTab: tab,
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull, reason: 'Logs tab=$tab overflow at $sz $mode');
          }
        }
      }
    });
  });
}
