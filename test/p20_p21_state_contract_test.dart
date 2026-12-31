import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/core/core_session_controller.dart';
import 'package:thewyj_ui_prototype/core/dns_diagnostics.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';

class _FakeBackend implements MihomoBackend {
  bool running = false;
  MihomoMode mode = MihomoMode.rule;
  int setModeCalls = 0;

  @override
  bool get isSupported => true;

  @override
  bool get isRunning => running;

  @override
  int? get corePid => running ? 4242 : null;

  @override
  int get activeMixedPort => 17890;

  @override
  String? get activeConfigPath => null;

  @override
  String? get activeHomeDir => null;

  MihomoMode activeMode = MihomoMode.rule;

  @override
  Stream<CoreLogEntry> get logs => const Stream.empty();

  @override
  Stream<CoreLifecycleStatus> get statusStream => const Stream.empty();

  @override
  Stream<CoreDnsQueryEntry> get dnsQueries => const Stream.empty();

  @override
  Future<void> setMode(MihomoMode next) async {
    setModeCalls++;
    mode = next;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CoreSessionController _makeSession({
  required RuntimeSessionStore sessionStore,
  MihomoBackend? backend,
  DateTime Function()? clock,
}) {
  return CoreSessionController(
    backend: backend ?? _FakeBackend(),
    stateMachine: FlagGlobeStateMachine(),
    isolatedConfig: const IsolatedCoreConfig(homeDir: 'C:\\temp\\meridian-test'),
    sessionStore: sessionStore,
    clock: clock ?? () => DateTime.utc(2026, 12, 31, 4, 0, 0),
  );
}

void main() {
  group('P20-1 motion preference live state', () {
    test('distinguishes full / reduced / off while keeping reducedMotionOverride compatible', () async {
      final dir = await Directory.systemTemp.createTemp('p20-motion-');
      final state = PrototypeState(
        runtimeMode: RuntimeMode.simulation,
        preferencesStore: InMemoryUiPreferencesStore(initialMode: UiMode.pro),
      );
      final hub = SettingsHub(state, dir, android: false);
      var notifications = 0;
      state.addListener(() => notifications++);
      addTearDown(() async {
        hub.dispose();
        state.dispose();
        await dir.delete(recursive: true);
      });

      expect(state.motionPreference, MotionPreference.full);
      expect(state.reducedMotionOverride, isFalse);

      hub.change({'motion': 'reduced'});
      expect(state.motionPreference, MotionPreference.reduced);
      expect(state.reducedMotionOverride, isTrue);
      expect(hub.prefs['motion'], 'reduced');

      hub.change({'motion': 'off'});
      expect(state.motionPreference, MotionPreference.off);
      expect(state.reducedMotionOverride, isTrue);
      expect(hub.prefs['motion'], 'off');

      // Boolean compatibility toggle must NOT downgrade explicit `off` to `reduced`.
      state.setReducedMotion(true);
      expect(state.motionPreference, MotionPreference.off);
      expect(state.reducedMotionOverride, isTrue);
      expect(hub.prefs['motion'], 'off');

      // Turning reduced motion off resets to `full` and mirrors to prefs.
      state.setReducedMotion(false);
      expect(state.motionPreference, MotionPreference.full);
      expect(state.reducedMotionOverride, isFalse);
      expect(hub.prefs['motion'], 'full');
      expect(notifications, greaterThanOrEqualTo(3));

      // Direct enum update mirrors back to prefs (quick-toggle consistency).
      state.setMotionPreference(MotionPreference.off);
      expect(state.motionPreference, MotionPreference.off);
      expect(hub.prefs['motion'], 'off');
      expect(state.reducedMotionOverride, isTrue);
    });

    test('restores persisted off tier on startup and protects prefs during CLI override', () async {
      final dir = await Directory.systemTemp.createTemp('p20-restore-');
      try {
        final seed = PrototypeState(
          runtimeMode: RuntimeMode.simulation,
          preferencesStore: InMemoryUiPreferencesStore(initialMode: UiMode.pro),
        );
        final seedHub = SettingsHub(seed, dir, android: false);
        seedHub.change({'motion': 'off'});
        seedHub.dispose();
        seed.dispose();

        // Normal restart restores exact `off` tier.
        final restored = PrototypeState(
          runtimeMode: RuntimeMode.simulation,
          preferencesStore: InMemoryUiPreferencesStore(initialMode: UiMode.pro),
        );
        final restoredHub = SettingsHub(restored, dir, android: false);
        expect(restored.motionPreference, MotionPreference.off);
        expect(restored.reducedMotionOverride, isTrue);
        restoredHub.dispose();
        restored.dispose();

        // Seed `full`, reopen with CLI `--reduced-motion`, trigger unrelated notifications.
        final seed2 = PrototypeState(
          runtimeMode: RuntimeMode.simulation,
          preferencesStore: InMemoryUiPreferencesStore(initialMode: UiMode.pro),
        );
        final seedHub2 = SettingsHub(seed2, dir, android: false);
        seedHub2.change({'motion': 'full'});
        seedHub2.dispose();
        seed2.dispose();

        final cli = PrototypeState(
          runtimeMode: RuntimeMode.simulation,
          preferencesStore: InMemoryUiPreferencesStore(initialMode: UiMode.pro),
        );
        final cliHub = SettingsHub(
          cli,
          dir,
          android: false,
          cliReducedMotionOverride: true,
        );
        expect(cli.motionPreference, MotionPreference.reduced);
        expect(cli.reducedMotionOverride, isTrue);
        cli.setTab(NavTab.settings);
        cli.toggleSidebar();
        expect(cliHub.prefs['motion'], 'full');

        // Explicit user change overrides CLI and persists.
        cli.setMotionPreference(MotionPreference.off);
        expect(cliHub.prefs['motion'], 'off');
        cliHub.dispose();
        cli.dispose();
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('P21-1 defaultMode startup precedence and observable state', () {
    test('adopts defaultMode on startup when no persisted session exists', () async {
      final session = _makeSession(sessionStore: MemoryRuntimeSessionStore());
      addTearDown(session.dispose);

      await session.loadPersistedSession(
        defaultModePreference: MihomoMode.global,
      );

      final st = session.defaultModeState;
      expect(session.mode, MihomoMode.global);
      expect(st.configuredDefaultMode, MihomoMode.global);
      expect(st.startupAppliedMode, MihomoMode.global);
      expect(st.startupSource, StartupModeSource.defaultPreference);
      expect(st.adoptedOnStartup, isTrue);
      expect(st.evaluatedAt?.isUtc, isTrue);
      expect(st.toJson()['evaluatedAt'], endsWith('Z'));
      expect(
        session.backendState.toJson()['defaultModeState'],
        containsPair('adoptedOnStartup', true),
      );
    });

    test('persisted last session takes precedence over defaultMode', () async {
      final session = _makeSession(
        sessionStore: MemoryRuntimeSessionStore(
          const PersistedSessionState(
            outboundMode: MihomoMode.direct,
            updatedAtIso: '2026-12-30T10:00:00.000Z',
          ),
        ),
      );
      addTearDown(session.dispose);

      await session.loadPersistedSession(
        defaultModePreference: MihomoMode.global,
      );

      final st = session.defaultModeState;
      expect(session.mode, MihomoMode.direct);
      expect(st.configuredDefaultMode, MihomoMode.global);
      expect(st.startupAppliedMode, MihomoMode.direct);
      expect(st.startupSource, StartupModeSource.lastSession);
      expect(st.adoptedOnStartup, isFalse);

      // Re-loading without explicitly re-passing the parameter retains cached preference.
      await session.loadPersistedSession();
      expect(session.defaultModeState.configuredDefaultMode, MihomoMode.global);
      expect(session.defaultModeState.startupSource, StartupModeSource.lastSession);
    });

    test('explicit launchModeOverride takes precedence over last session and defaultMode', () async {
      final session = _makeSession(
        sessionStore: MemoryRuntimeSessionStore(
          const PersistedSessionState(
            outboundMode: MihomoMode.direct,
            updatedAtIso: '2026-12-30T10:00:00.000Z',
          ),
        ),
      );
      addTearDown(session.dispose);

      await session.loadPersistedSession(
        defaultModePreference: MihomoMode.rule,
        launchModeOverride: MihomoMode.global,
      );

      final st = session.defaultModeState;
      expect(session.mode, MihomoMode.global);
      expect(st.configuredDefaultMode, MihomoMode.rule);
      expect(st.startupAppliedMode, MihomoMode.global);
      expect(st.startupSource, StartupModeSource.launchArg);
      expect(st.adoptedOnStartup, isFalse);
    });

    test('falls back to rule when neither session nor defaultMode is provided', () async {
      final session = _makeSession(sessionStore: MemoryRuntimeSessionStore());
      addTearDown(session.dispose);

      await session.loadPersistedSession();

      final st = session.defaultModeState;
      expect(session.mode, MihomoMode.rule);
      expect(st.configuredDefaultMode, isNull);
      expect(st.startupAppliedMode, MihomoMode.rule);
      expect(st.startupSource, StartupModeSource.fallback);
      expect(st.adoptedOnStartup, isFalse);
    });

    test('editing defaultMode via SettingsHub updates metadata only without switching network', () async {
      final dir = await Directory.systemTemp.createTemp('p21-default-mode-');
      final fakeBackend = _FakeBackend()..running = true;
      final state = PrototypeState(
        runtimeMode: RuntimeMode.real,
        mihomoBackend: fakeBackend,
        isolatedCoreConfig: const IsolatedCoreConfig(homeDir: 'C:\\temp\\meridian-test'),
        sessionStore: MemoryRuntimeSessionStore(
          const PersistedSessionState(
            outboundMode: MihomoMode.direct,
            updatedAtIso: '2026-12-30T10:00:00.000Z',
          ),
        ),
        preferencesStore: InMemoryUiPreferencesStore(initialMode: UiMode.pro),
      );
      final hub = SettingsHub(state, dir, android: false);
      addTearDown(() async {
        hub.dispose();
        state.dispose();
        await dir.delete(recursive: true);
      });

      await state.coreSession!.loadPersistedSession(
        defaultModePreference: MihomoMode.fromApi(hub.prefs['defaultMode']?.toString()),
      );
      expect(state.coreSession!.mode, MihomoMode.direct);
      expect(state.coreSession!.defaultModeState.adoptedOnStartup, isFalse);

      hub.change({'defaultMode': 'global'});
      expect(hub.prefs['defaultMode'], 'global');
      expect(state.coreSession!.mode, MihomoMode.direct);
      expect(fakeBackend.setModeCalls, 0);
      expect(state.coreSession!.defaultModeState.configuredDefaultMode, MihomoMode.global);
      expect(state.coreSession!.defaultModeState.startupSource, StartupModeSource.lastSession);
      expect(state.coreSession!.defaultModeState.adoptedOnStartup, isFalse);
    });

    test('subscription YAML mode is overridden by active session mode', () {
      const yaml = 'mode: global\nproxies: []\nrules:\n  - MATCH,DIRECT\n';
      final result =
          FlClashCoreDesktopBackend.enforceIsolatedSafetyOverridesForTest(
            yaml,
            mixedPort: 17890,
            mode: MihomoMode.direct,
          );
      expect(result, contains('mode: direct'));
    });
  });
}
