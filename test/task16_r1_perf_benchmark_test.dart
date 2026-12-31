import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/node_exit_store.dart';
import 'package:thewyj_ui_prototype/core/node_preferences.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/core/traffic_telemetry.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';
import 'package:thewyj_ui_prototype/task13/storage.dart';

/// Measures main-isolate event-loop stalls using a high-resolution periodic
/// watchdog timer firing every 4ms. When a synchronous call blocks the main
/// isolate, the gap between expected and actual wakeup directly captures the
/// exact frame-budget stall (16.67ms = 1 dropped 60fps frame).
class EventLoopStallProbe {
  EventLoopStallProbe({this.interval = const Duration(milliseconds: 4)});

  final Duration interval;
  final List<double> _gapsMs = [];
  Timer? _timer;
  int _lastTickUs = 0;
  final Stopwatch _sw = Stopwatch();

  void start() {
    _gapsMs.clear();
    _sw
      ..reset()
      ..start();
    _lastTickUs = 0;
    _timer = Timer.periodic(interval, (_) {
      final nowUs = _sw.elapsedMicroseconds;
      final gapMs = (nowUs - _lastTickUs) / 1000.0;
      _lastTickUs = nowUs;
      _gapsMs.add(gapMs);
    });
  }

  Map<String, dynamic> stop() {
    _timer?.cancel();
    _timer = null;
    final nowUs = _sw.elapsedMicroseconds;
    if (_lastTickUs > 0) {
      _gapsMs.add((nowUs - _lastTickUs) / 1000.0);
    }
    _sw.stop();
    if (_gapsMs.isEmpty) {
      return {
        'samples': 0,
        'p50_ms': 0.0,
        'p95_ms': 0.0,
        'p99_ms': 0.0,
        'max_ms': 0.0,
        'slow_frames_16ms': 0,
        'jank_frames_50ms': 0,
        'severe_jank_100ms': 0,
      };
    }
    final sorted = List<double>.from(_gapsMs)..sort();
    double pct(double p) {
      final idx = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
      return double.parse(sorted[idx].toStringAsFixed(2));
    }

    return {
      'samples': sorted.length,
      'p50_ms': pct(0.50),
      'p95_ms': pct(0.95),
      'p99_ms': pct(0.99),
      'max_ms': double.parse(sorted.last.toStringAsFixed(2)),
      'slow_frames_16ms': sorted.where((g) => g > 16.67).length,
      'jank_frames_50ms': sorted.where((g) => g > 50.0).length,
      'severe_jank_100ms': sorted.where((g) => g > 100.0).length,
    };
  }
}

/// Measures the exact synchronous main-isolate blocking duration of calling
/// [fn] by timing from before invocation until the event loop yields back.
Future<Map<String, dynamic>> measureTask(
  String label,
  FutureOr<void> Function() fn,
) async {
  final probe = EventLoopStallProbe();
  // Prime loop briefly
  await Future<void>.delayed(const Duration(milliseconds: 12));
  probe.start();
  final rssBefore = ProcessInfo.currentRss;
  final sw = Stopwatch()..start();
  await fn();
  sw.stop();
  // Let one final watchdog tick settle
  await Future<void>.delayed(const Duration(milliseconds: 12));
  final stall = probe.stop();
  final rssAfter = ProcessInfo.currentRss;
  final result = {
    'label': label,
    'wall_ms': double.parse((sw.elapsedMicroseconds / 1000.0).toStringAsFixed(2)),
    'rss_mb_before': double.parse((rssBefore / (1024 * 1024)).toStringAsFixed(1)),
    'rss_mb_after': double.parse((rssAfter / (1024 * 1024)).toStringAsFixed(1)),
    ...stall,
  };
  return result;
}

/// Lightweight fake backend for deterministic notification/batch-test benchmarks.
class _PerfFakeBackend implements MihomoBackend {
  _PerfFakeBackend({required this.proxyCount});

  final int proxyCount;
  int ipcCalls = 0;
  bool _running = false;
  final _logs = StreamController<CoreLogEntry>.broadcast();
  final _status = StreamController<CoreLifecycleStatus>.broadcast();
  final _dns = StreamController<CoreDnsQueryEntry>.broadcast();

  void emitDns(CoreDnsQueryEntry e) => _dns.add(e);
  void emitLog(CoreLogEntry e) => _logs.add(e);

  late final CoreProxiesSnapshot _snap = () {
    final names = <String>[for (var i = 0; i < proxyCount; i++) 'Node-$i'];
    final items = <String, CoreProxyItem>{
      'GLOBAL': CoreProxyItem(
        name: 'GLOBAL',
        type: 'Selector',
        all: ['PROXY', 'DIRECT'],
        now: 'PROXY',
      ),
      'PROXY': CoreProxyItem(
        name: 'PROXY',
        type: 'Selector',
        all: [...names, 'DIRECT'],
        now: names.first,
      ),
      for (final n in names)
        n: CoreProxyItem(name: n, type: 'ss', all: const [], now: ''),
    };
    return CoreProxiesSnapshot(groupNames: ['GLOBAL', 'PROXY'], items: items);
  }();

  @override
  bool get isSupported => true;
  @override
  bool get isRunning => _running;
  @override
  int? get corePid => _running ? 99999 : null;
  @override
  String? get activeHomeDir => null;
  @override
  String? get activeConfigPath => null;
  @override
  int get activeMixedPort => 17992;
  @override
  Stream<CoreLogEntry> get logs => _logs.stream;
  @override
  Stream<CoreLifecycleStatus> get statusStream => _status.stream;
  @override
  Stream<CoreDnsQueryEntry> get dnsQueries => _dns.stream;
  @override
  SystemCapabilityStatus get systemProxyCapability =>
      const SystemCapabilityStatus(available: true, enabled: false, statusText: 'ok');
  @override
  SystemCapabilityStatus get tunCapability =>
      const SystemCapabilityStatus(available: true, enabled: false, statusText: 'ok');
  @override
  SystemCapabilityStatus get vpnServiceCapability =>
      const SystemCapabilityStatus(available: false, enabled: false, statusText: 'n/a');
  @override
  SystemCapabilityStatus get networkPermissionCapability =>
      const SystemCapabilityStatus(available: true, enabled: true, statusText: 'ok');

  @override
  Future<void> start({
    required IsolatedCoreConfig config,
    MihomoMode initialMode = MihomoMode.rule,
    Map<String, String> selectedMap = const {},
  }) async {
    ipcCalls++;
    _running = true;
    _status.add(CoreLifecycleStatus.running);
  }

  @override
  Future<void> stop() async {
    ipcCalls++;
    _running = false;
    _status.add(CoreLifecycleStatus.stopped);
  }

  @override
  Future<void> applyConfig({
    required String configYamlPath,
    Map<String, String> selectedMap = const {},
  }) async {
    ipcCalls++;
  }

  @override
  Future<void> setMode(MihomoMode mode) async {
    ipcCalls++;
  }

  @override
  Future<CoreProxiesSnapshot> listProxies() async {
    ipcCalls++;
    return _snap;
  }

  @override
  Future<bool> selectProxy({required String groupName, required String proxyName}) async {
    ipcCalls++;
    return true;
  }

  @override
  Future<int> testDelay({
    required String proxyName,
    String testUrl = 'https://www.gstatic.com/generate_204',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    ipcCalls++;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    return 42 + (proxyName.hashCode.abs() % 180);
  }

  @override
  Future<List<CoreProviderItem>> listProviders() async {
    ipcCalls++;
    return [
      CoreProviderItem(
        name: 'prov_a',
        type: 'Proxy',
        vehicleType: 'HTTP',
        path: '',
        count: proxyCount,
        updateAt: DateTime.now().toUtc(),
      ),
    ];
  }

  @override
  Future<CoreProviderItem?> getProvider(String name) async {
    ipcCalls++;
    return null;
  }

  @override
  Future<void> updateProvider(String name) async {
    ipcCalls++;
  }

  @override
  Future<List<CoreRuleItem>> listRules() async {
    ipcCalls++;
    return List<CoreRuleItem>.generate(
      500,
      (i) => CoreRuleItem(
        index: i,
        type: 'DOMAIN-SUFFIX',
        payload: 'example$i.invalid',
        proxy: 'PROXY',
      ),
    );
  }

  @override
  Future<List<CoreConnectionItem>> listConnections() async {
    ipcCalls++;
    return const [];
  }

  @override
  Future<void> closeConnection(String id) async {
    ipcCalls++;
  }

  @override
  Future<void> closeAllConnections() async {
    ipcCalls++;
  }

  @override
  Future<void> resetConnections() async {
    ipcCalls++;
  }

  @override
  Future<CoreTraffic> currentTraffic({bool onlyProxy = false}) async {
    ipcCalls++;
    return const CoreTraffic(up: 1024, down: 8192);
  }

  @override
  Future<CoreTraffic> totalTraffic({bool onlyProxy = false}) async {
    ipcCalls++;
    return const CoreTraffic(up: 102400, down: 819200);
  }

  @override
  Future<CoreMemoryStats> memoryStats() async {
    ipcCalls++;
    return CoreMemoryStats.zero;
  }

  @override
  Future<void> clearDnsCache() async {
    ipcCalls++;
  }

  @override
  Future<String?> validateConfigFile(String path) async => null;
  @override
  Future<List<List<Map<String, dynamic>>>> decodeShareLinks(List<String> lines) async => const [];
  @override
  Future<List<String>> encodeShareLinks(List<Map<String, dynamic>> proxies) async => const [];
  @override
  Future<Map<String, dynamic>?> getProxyDefinition(String name) async => null;
  @override
  Future<void> sideLoadProvider(String name, String data) async {}
  @override
  Future<void> updateGeoData(String geoType) async {}
  @override
  Future<void> updateGeoSettings({bool? autoUpdate, int? intervalHours, Map<String, String>? geoxUrls}) async {}
  @override
  Future<void> updateTunConfig(Map<String, dynamic> tunConfig) async {}
  @override
  Future<void> patchLiveConfig(Map<String, dynamic> patch) async {}
  @override
  Future<String?> validateYamlContent(String yaml) async => null;
  @override
  Future<void> applyConfigExact({required String configYamlPath, Map<String, String> selectedMap = const {}}) async {}
  @override
  Future<IpProbeOutcome> probeOutboundIp({String proxyName = '', Duration timeout = const Duration(seconds: 6)}) async =>
      const IpProbeOutcome(kind: IpProbeOutcomeKind.failed, errorDetail: 'stub');

  Future<void> dispose() async {
    await _logs.close();
    await _status.close();
    await _dns.close();
  }
}

String _buildBigYaml({int proxyCount = 500, int ruleCount = 5000}) {
  final b = StringBuffer('mixed-port: 17992\nproxies:\n');
  for (var i = 0; i < proxyCount; i++) {
    b.writeln(
      '  - {name: "Node-$i", type: ss, server: "198.51.100.${(i % 250) + 1}", port: 443, cipher: aes-128-gcm, password: "p$i"}',
    );
  }
  b.writeln('proxy-groups:');
  b.writeln('  - name: PROXY');
  b.writeln('    type: select');
  b.writeln('    proxies: [Node-0, Node-1, DIRECT]');
  b.writeln('rules:');
  for (var i = 0; i < ruleCount; i++) {
    b.writeln('  - DOMAIN-SUFFIX,example$i.invalid,PROXY');
  }
  b.writeln('  - MATCH,DIRECT');
  return b.toString();
}

void main() {
  test('Task 16-R1-PERF comprehensive read-only host + backend benchmark', () async {
    final tag = Platform.environment['PERF_TAG'] ?? 'run';
    final tempDir = await Directory.systemTemp.createTemp('meridian-perf-$tag-');
    final results = <Map<String, dynamic>>[];

    try {
      // 0. Idle event-loop baseline (500ms)
      results.add(await measureTask('idle_500ms', () async {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }));

      // 1-4. Windows read-only native OS probes (NO system modifications!)
      if (Platform.isWindows) {
        final tunEnv = NativeWindowsTunEnvironment();
        results.add(await measureTask('win_tun_checkPrivilege', () {
          final priv = tunEnv.checkPrivilege();
          expect(priv.helperServicePresent, isA<bool>());
          // ignore: avoid_print
          print('NATIVE_PRIV elevated=${priv.isElevatedAdmin} helperPresent=${priv.helperServicePresent} helperRunning=${priv.helperServiceRunning}');
        }));
        results.add(await measureTask('win_tun_listAdapters', () {
          final ad = tunEnv.listAdapters();
          expect(ad, isNotEmpty);
        }));
        results.add(await measureTask('win_tun_listDefaultRoutes', () {
          final routes = tunEnv.listDefaultRoutes();
          expect(routes, isNotEmpty);
          // ignore: avoid_print
          print('NATIVE_ROUTES count=${routes.length} summary=${routes.map((r) => r.summary).toList()}');
        }));
        results.add(await measureTask('win_tun_detectOtherProxyProcesses', () {
          final procs = tunEnv.detectOtherProxyProcesses();
          // ignore: avoid_print
          print('NATIVE_PROCS $procs');
        }));

        results.add(await measureTask('win_tun_captureSnapshotAsync', () async {
          final snap = await tunEnv.captureSnapshotAsync();
          expect(snap.adapters, isNotEmpty);
          expect(snap.defaultRoutes, isNotEmpty);
        }));

        final tunMgr = WindowsTunManager(
          journalFileOverride: File('${tempDir.path}/tun_journal.json'),
          intentStore: PendingTunIntentStore(
            fileOverride: File('${tempDir.path}/pending_tun_intent.json'),
          ),
        );
        var tunNotifies = 0;
        tunMgr.addListener(() => tunNotifies++);
        final tunRefreshRes = await measureTask('win_tunManager_refreshEnvironment_x2', () async {
          await tunMgr.refreshEnvironment();
          await tunMgr.refreshEnvironment();
        });
        tunRefreshRes['notifications'] = tunNotifies;
        results.add(tunRefreshRes);
        tunMgr.dispose();

        final sysAdapter = NativeWinInetAdapter();
        results.add(await measureTask('win_sysproxy_queryCurrentProxy', () {
          sysAdapter.queryCurrentProxy();
        }));
        results.add(await measureTask('win_sysproxy_listListeningPorts_filter', () {
          sysAdapter.listListeningPorts(filterPort: 17992);
        }));
        results.add(await measureTask('win_sysproxy_detectOtherProxyProcesses', () {
          sysAdapter.detectOtherProxyProcesses();
        }));

        results.add(await measureTask('win_sysproxy_queryStatusAsync', () async {
          final snap = await sysAdapter.queryStatusAsync(targetPort: 17992);
          expect(snap.proxy.readSucceeded, isTrue);
        }));

        final sysMgr = WindowsSystemProxyManager(
          journal: ProxyRecoveryJournal(
            fileOverride: File('${tempDir.path}/sysproxy_journal.json'),
          ),
        );
        var sysNotifies = 0;
        sysMgr.addListener(() => sysNotifies++);
        final sysRefreshRes = await measureTask('win_sysproxyManager_refreshStatus_x2', () async {
          await sysMgr.refreshStatus(targetPort: 17992);
          await sysMgr.refreshStatus(targetPort: 17992);
        });
        sysRefreshRes['notifications'] = sysNotifies;
        results.add(sysRefreshRes);
        sysMgr.dispose();
      }

      // 5. CoreSessionController notification storms & backendState memoization
      final fakeBackend = _PerfFakeBackend(proxyCount: 60);
      final sm = FlagGlobeStateMachine(
        initialCoreStatus: GlobeCoreStatus.stopped,
        initialExitState: GlobeExitVerificationState.idle,
        initialMode: GlobeOutboundMode.rule,
        initialVerifiedExit: null,
      );
      final cs = CoreSessionController(
        backend: fakeBackend,
        stateMachine: sm,
        isolatedConfig: IsolatedCoreConfig(
          homeDir: '${tempDir.path}/core',
          mixedPort: 17992,
        ),
        nodePrefsStore: InMemoryNodePrefsStore(),
        sessionStore: MemoryRuntimeSessionStore(),
        nodeExitStore: NodeExitStore(persistence: MemoryNodeExitPersistence()),
      );
      var csNotifies = 0;
      cs.addListener(() => csNotifies++);
      await fakeBackend.start(config: cs.isolatedConfig);

      csNotifies = 0;
      final snapCallsBefore = fakeBackend.ipcCalls;
      final snapRes = await measureTask('core_refreshCoreSnapshot', () async {
        await cs.refreshCoreSnapshot();
      });
      snapRes['notifications'] = csNotifies;
      snapRes['ipc_calls'] = fakeBackend.ipcCalls - snapCallsBefore;
      results.add(snapRes);

      csNotifies = 0;
      final batchCallsBefore = fakeBackend.ipcCalls;
      final batchRes = await measureTask('core_testBatchDelays_60_nodes', () async {
        await cs.testGroupDelays('PROXY', concurrency: 8);
      });
      batchRes['notifications'] = csNotifies;
      batchRes['ipc_calls'] = fakeBackend.ipcCalls - batchCallsBefore;
      results.add(batchRes);

      // backendState repeated reads (100x)
      final stateReadRes = await measureTask('core_backendState_read_100x', () {
        var totalNodes = 0;
        for (var i = 0; i < 100; i++) {
          totalNodes += cs.backendState.groups.fold<int>(0, (s, g) => s + g.nodes.length);
        }
        expect(totalNodes, greaterThan(0));
      });
      results.add(stateReadRes);

      // DNS event burst (200 events)
      csNotifies = 0;
      final dnsRes = await measureTask('core_dns_burst_200', () async {
        for (var i = 0; i < 200; i++) {
          fakeBackend.emitDns(
            CoreDnsQueryEntry(
              at: DateTime.now(),
              domain: 'd$i.example.invalid',
              qtype: 'A',
              initiator: 'test',
              answers: const ['198.51.100.1'],
              elapsedMs: 12,
              rcode: 'NOERROR',
            ),
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      dnsRes['notifications'] = csNotifies;
      results.add(dnsRes);

      // Log burst (2,000 sensitive lines)
      LogRedactor.clearRegisteredSecrets();
      for (var i = 0; i < 5; i++) {
        LogRedactor.registerSensitiveValue('https://secret$i.example.invalid/sub?token=tok_$i');
      }
      var logNotifies = 0;
      cs.logStore.addListener(() => logNotifies++);
      final logRes = await measureTask('core_log_burst_2000', () async {
        for (var i = 0; i < 2000; i++) {
          fakeBackend.emitLog(
            CoreLogEntry(
              at: DateTime.now(),
              level: i % 10 == 0 ? 'warning' : 'info',
              message: LogRedactor.redact(
                'dial https://secret${i % 5}.example.invalid/sub?token=tok_${i % 5} Authorization: Bearer secret_token_$i',
              ),
              redacted: true,
            ),
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await cs.logStore.flushDisk();
      logRes['notifications'] = logNotifies;
      results.add(logRes);

      // 6. TrafficHistoryStore 30-day save & load
      final histFile = File('${tempDir.path}/traffic_history.json');
      final hist = TrafficHistoryStore(storageFilePath: histFile.path);
      final now = DateTime.now();
      for (var h = 0; h < 720; h++) {
        hist.record(
          at: now.subtract(Duration(hours: h)),
          deltaUp: 1024 * (h + 1),
          deltaDown: 8192 * (h + 1),
          app: 'app-${h % 10}.exe',
          domain: 'd${h % 25}.example.invalid',
          node: 'Node-${h % 12}',
          policy: 'PROXY',
          protocol: 'tcp',
        );
      }
      final histSaveRes = await measureTask('traffic_history_save_720_buckets', () async {
        await hist.save(force: true);
      });
      histSaveRes['file_bytes'] = histFile.existsSync() ? histFile.lengthSync() : 0;
      results.add(histSaveRes);

      final hist2 = TrafficHistoryStore(storageFilePath: histFile.path);
      results.add(await measureTask('traffic_history_load_720_buckets', () async {
        await hist2.load();
      }));

      // 7. Large YAML validation & ProfileManager import/read
      final bigYaml = _buildBigYaml(proxyCount: 500, ruleCount: 5000);
      final yamlRes = await measureTask('yaml_validate_500p_5000r', () async {
        final v = await validateMihomoYamlAsync(bigYaml);
        expect(v.isValid, isTrue);
      });
      yamlRes['yaml_bytes'] = bigYaml.length;
      results.add(yamlRes);

      final pm = ProfileManager(
        storageDir: '${tempDir.path}/profiles',
        enableAutoUpdateTimer: false,
      );
      await pm.initialize();
      results.add(await measureTask('profile_import_500p_5000r', () async {
        await pm.importFromText(text: bigYaml, name: 'BigSub');
      }));
      pm.dispose();

      // 8. task13 AtomicFile write & read (1 MiB)
      final atomFile = AtomicFile(File('${tempDir.path}/task13_atom.bin'));
      final payloadBytes = utf8.encode(jsonEncode({'blob': 'A' * (1024 * 1024)}));
      results.add(await measureTask('task13_atomic_write_1mib', () {
        atomFile.write(payloadBytes);
      }));
      results.add(await measureTask('task13_atomic_read_decode_1mib', () {
        final parsed = atomFile.read((b) => decode(b));
        expect((parsed['blob'] as String).length, 1024 * 1024);
      }));

      // 9. Controlled real MeridianCore.exe isolated benchmark (port 17993, tun: false)
      final coreExe = File(r'C:\dev\meridian-win-stage\MeridianCore.exe');
      if (Platform.isWindows && coreExe.existsSync()) {
        final realYamlPath = '${tempDir.path}/real_bench.yaml';
        await File(realYamlPath).writeAsString(bigYaml, flush: true);
        final realBackend = FlClashCoreDesktopBackend();
        final realCfg = IsolatedCoreConfig(
          homeDir: '${tempDir.path}/real_core_home',
          mixedPort: 17993,
          configYamlPath: realYamlPath,
          coreExecutablePath: coreExe.path,
        );
        results.add(await measureTask('real_core_start_500p_5000r', () async {
          await realBackend.start(config: realCfg, initialMode: MihomoMode.rule);
        }));
        results.add(await measureTask('real_core_listProxies_500p', () async {
          final snap = await realBackend.listProxies();
          expect(snap.items.length, greaterThan(400));
        }));
        results.add(await measureTask('real_core_listRules_5000r', () async {
          final rules = await realBackend.listRules();
          expect(rules.length, greaterThan(4000));
        }));
        results.add(await measureTask('real_core_stop', () async {
          await realBackend.stop();
        }));
        realBackend.dispose();
      }

      cs.dispose();
      await fakeBackend.dispose();
      LogRedactor.clearRegisteredSecrets();

      final outFile = File(
        'evidence/task16_r1_perf/$tag.json',
      );
      await outFile.parent.create(recursive: true);
      await outFile.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'tag': tag,
          'captured_at': DateTime.now().toUtc().toIso8601String(),
          'platform': Platform.operatingSystem,
          'dart_version': Platform.version,
          'results': results,
        }),
        flush: true,
      );

      // ignore: avoid_print
      print('PERF_REPORT_WRITTEN=${outFile.path}');
      for (final r in results) {
        // ignore: avoid_print
        print(jsonEncode(r));
      }
    } finally {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
