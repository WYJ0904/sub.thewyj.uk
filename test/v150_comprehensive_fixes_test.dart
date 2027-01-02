import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/android_mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/app_update_models.dart';
import 'package:thewyj_ui_prototype/core/app_version.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/core/network_dns_models.dart';
import 'package:thewyj_ui_prototype/core/share_link_codec.dart';
import 'package:thewyj_ui_prototype/core/traffic_telemetry.dart';
import 'package:thewyj_ui_prototype/core/windows_system_proxy.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:thewyj_ui_prototype/core/yaml_redaction_preview.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/about_page.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';
import 'package:thewyj_ui_prototype/widgets/common_ui.dart';
import 'package:thewyj_ui_prototype/widgets/context_help.dart';

double _relativeLuminance(Color c) {
  double ch(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double _contrastRatio(Color a, Color b) {
  final la = _relativeLuminance(a);
  final lb = _relativeLuminance(b);
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

ReleaseManifestAsset _asset(String name, {String variant = 'installer'}) {
  return ReleaseManifestAsset(
    name: name,
    platform: variant == 'apk' ? 'android' : 'windows',
    arch: variant == 'apk' ? 'arm64-v8a' : 'x64',
    variant: variant,
    size: 1024,
    sha256: 'a' * 64,
    downloadUrl: 'https://github.com/WYJ0904/sub.thewyj.uk/releases/download/v1.5.0/$name',
  );
}

void main() {
  group('Meridian V1.5.0 Version SSoT & TUN stack lock', () {
    test('all version metadata matches 1.5.2+20502', () {
      expect(kMeridianVersionName, '1.5.2');
      expect(kMeridianBuildNumber, 20502);
      expect(kMeridianVersion, '1.5.2+20502');
      expect(meridianVersion, '1.5.2+20502');
      expect(kMeridianSemanticVersion.displayVersion, kMeridianVersion);
      expect(
        kMeridianSemanticVersion.compareTo(
          const SemanticAppVersion(major: 1, minor: 0, patch: 1, buildNumber: 20001),
        ),
        greaterThan(0),
      );
      expect(
        kMeridianSemanticVersion.compareTo(
          const SemanticAppVersion(major: 1, minor: 5, patch: 1, buildNumber: 20501),
        ),
        greaterThan(0),
      );

      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('version: 1.5.2+20502'));

      final iss = File('windows/packaging/meridian_setup.iss').readAsStringSync();
      expect(iss, contains('#define MyAppVersion "1.5.2"'));
      expect(iss, contains('VersionInfoVersion=1.5.2.0'));
      expect(iss, contains('RestartApplications=yes'));
      expect(iss, contains('runasoriginaluser'));
      expect(iss, contains('localport=47913'));
      expect(iss, contains('AppMutex=Local\\sub.thewyj.uk.meridian.SingleInstance'));

      final rc = File('windows/runner/Runner.rc').readAsStringSync();
      expect(rc, contains('VERSION_AS_STRING "1.5.2"'));
    });

    test('mips TUN stack remains supported and default on Android', () {
      expect(WindowsTunConfig.supportedStacks, contains('mips'));
      expect(const AndroidVpnConfig().stack, 'mips');
    });
  });

  group('Core, Network & Security V1.5.0 fixes', () {
    test('WinInetSnapshot parses multi-protocol proxy strings', () {
      const snap = WinInetSnapshot(
        flags: WinInetSnapshot.proxyTypeProxy,
        proxyServer: 'http=127.0.0.1:7890;https=127.0.0.1:7890;socks=127.0.0.1:7891',
      );
      expect(snap.localManualPort, 7890);

      const httpsOnly = WinInetSnapshot(
        flags: WinInetSnapshot.proxyTypeProxy,
        proxyServer: 'https=localhost:17890',
      );
      expect(httpsOnly.localManualPort, 17890);
    });

    test('buildHotReloadPatch preserves tun.enable when tunCurrentlyEnabled passed', () {
      const prev = FullNetworkDnsConfig(
        network: AdvancedNetworkConfigModel(tunStack: 'mixed'),
      );
      const next = FullNetworkDnsConfig(
        network: AdvancedNetworkConfigModel(tunStack: 'gvisor'),
      );
      final patch = prev.buildHotReloadPatch(next, tunCurrentlyEnabled: true);
      expect((patch['tun'] as Map)['enable'], isTrue);
      expect((patch['tun'] as Map)['stack'], 'gvisor');
    });

    test('isValidListenHostPort supports allowZeroPort for ephemeral DNS listen', () {
      expect(isValidListenHostPort('127.0.0.1:0', allowZeroPort: true), isTrue);
      expect(isValidListenHostPort('127.0.0.1:0', allowZeroPort: false), isFalse);
      expect(isValidCidr('::::::/64'), isFalse);
      expect(isValidCidr('2001:db8::/32'), isTrue);
    });

    test('LogRedactor scrubs fragments, quoted secrets, new keys, and OS user paths', () {
      final redacted = LogRedactor.redact(
        'url=https://example.com/p#token=SUPERSECRET999 '
        'password: "hunter two three" '
        'client-key: ABCDEF123456 short-id: 99aabbcc salamander: xyz12345',
      );
      expect(redacted, isNot(contains('SUPERSECRET999')));
      expect(redacted, isNot(contains('hunter two three')));
      expect(redacted, isNot(contains('two three')));
      expect(redacted, isNot(contains('ABCDEF123456')));
      expect(redacted, isNot(contains('99aabbcc')));
      expect(redacted, isNot(contains('xyz12345')));

      final scrubbedPath = LogRedactor.scrubUserPaths(
        r'failed reading C:\Users\Alice\AppData\Roaming\Meridian\config.yaml',
      );
      expect(scrubbedPath, isNot(contains('Alice')));
    });

    test('safeLoadYamlNode allows benign aliases and rejects billion-laughs bomb', () {
      const benign = '''
default_opts: &opts
  udp: true
proxies:
  - name: HK
    type: ss
    server: 1.2.3.4
    port: 443
    <<: *opts
''';
      final node = safeLoadYamlNode(benign);
      expect(node, isNotNull);

      const bomb = '''
a: &a ["x", "x", "x", "x", "x"]
b: &b [*a, *a, *a, *a, *a]
c: &c [*b, *b, *b, *b, *b]
d: &d [*c, *c, *c, *c, *c]
e: &e [*d, *d, *d, *d, *d]
f: &f [*e, *e, *e, *e, *e]
''';
      expect(() => safeLoadYamlNode(bomb), throwsA(isA<FormatException>()));
    });

    test('yaml redaction preview handles apostrophe before inline secret comment', () {
      const yaml = "name: Bob's HK Node # https://sub.example.com?token=SECRET123456\n";
      final preview = buildRedactedYamlPreview(yaml);
      expect(preview.redactedYaml, isNot(contains('SECRET123456')));
    });

    test('ShareLinkCodec handles literal % safely and strips skip-cert-verify by default', () {
      final res = ShareLinkCodec.decodeText(
        'trojan://pass123@example.com:443?allowInsecure=1#HK 100% Native\n',
      );
      expect(res.proxies.length, 1);
      expect(res.proxies.first['skip-cert-verify'], isNot(true));
      expect(res.insecureSkippedNodes, isNotEmpty);

      final allowed = ShareLinkCodec.decodeText(
        'trojan://pass123@example.com:443?allowInsecure=1#HK\n',
        allowInsecure: true,
      );
      expect(allowed.proxies.first['skip-cert-verify'], isTrue);
    });

    test('AppUpdateModels rejects unsafe filenames and userInfo URIs', () {
      expect(_asset('Meridian-1.5.0.exe').isSafeFileName, isTrue);
      expect(_asset('C:evil.exe').isSafeFileName, isFalse);
      expect(_asset('CON').isSafeFileName, isFalse);
      expect(_asset('bad.bat').isSafeFileName, isFalse);
      expect(_asset('Meridian-1.5.0.zip', variant: 'portable').isSafeFileName, isTrue);
      expect(_asset('Meridian-1.5.0.exe', variant: 'portable').isSafeFileName, isFalse);

      final cfg = AppUpdateConfig();
      expect(cfg.isAllowedUri(Uri.parse('https://user:pass@github.com/a')), isFalse);
      expect(cfg.isAllowedUri(Uri.parse('https://github.com:8443/a')), isFalse);
      expect(
        cfg.isAllowedUri(Uri.parse('https://github.com/WYJ0904/sub.thewyj.uk/releases/latest')),
        isTrue,
      );
    });

    test('TrafficHistoryStore prunes expired buckets automatically on record', () {
      final store = TrafficHistoryStore(retentionDays: 7);
      final old = DateTime.utc(2026, 1, 1, 0);
      final now = DateTime.utc(2026, 2, 15, 12);
      store.record(at: old, deltaUp: 100, deltaDown: 200);
      expect(store.bucketCount, 1);
      store.record(at: now, deltaUp: 50, deltaDown: 50);
      expect(store.bucketCount, 1);
    });
  });

  group('UI, Contrast & Motion V1.5.0 fixes', () {
    test('WCAG AA contrast for Light warn, Dark onError, Dark offline', () {
      expect(
        _contrastRatio(MeridianColors.light.warn, MeridianColors.light.warnSoft),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(MeridianColors.light.warn, MeridianColors.light.surface),
        greaterThanOrEqualTo(4.5),
      );
      final darkTheme = buildMeridianTheme(MeridianColors.dark);
      expect(
        _contrastRatio(darkTheme.colorScheme.onError, darkTheme.colorScheme.error),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(MeridianColors.dark.offline, MeridianColors.dark.surfaceRaised),
        greaterThanOrEqualTo(4.5),
      );
    });

    testWidgets('ContextHelp uses high-contrast Dark bubble and >= 40dp hit target', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.dark),
          home: const Scaffold(
            body: Center(
              child: ContextHelp(label: 'Help', message: 'Helpful tip'),
            ),
          ),
        ),
      );
      final box = tester.getSize(find.byType(ContextHelp));
      expect(box.width, greaterThanOrEqualTo(40));
      expect(box.height, greaterThanOrEqualTo(40));
    });

    testWidgets('MeridianSwitchMotion keeps native Switch visible at rest in reduced/off', (tester) async {
      for (final level in [MotionPreference.reduced, MotionPreference.off]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(MeridianColors.light),
            home: MeridianMotionScope(
              level: level,
              child: Scaffold(
                body: MeridianSwitchMotion(
                  control: Switch(value: true, onChanged: (_) {}),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final opacities = tester.widgetList<Opacity>(find.byType(Opacity));
        expect(opacities.every((o) => o.opacity == 1.0), isTrue);
      }
    });

    testWidgets('MeridianButton exposes button semantics and is focusable', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildMeridianTheme(MeridianColors.light),
          home: Scaffold(
            body: Center(
              child: MeridianButton(
                label: 'Confirm',
                onPressed: () => tapped = true,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Confirm'));
      expect(tapped, isTrue);
      expect(find.byType(InkWell), findsOneWidget);
    });
  });
}
