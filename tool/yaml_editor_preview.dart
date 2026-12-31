import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/real_subscriptions_screen.dart';
import 'package:thewyj_ui_prototype/screens/subscriptions_list.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

const yamlSample = '''# Meridian · 本地测试配置
mode: rule
mixed-port: 17890
allow-lan: false
ipv6: true

dns:
  enable: true
  enhanced-mode: fake-ip

proxies: []
proxy-groups: []
rules:
  - DOMAIN,example.invalid,DIRECT
  - MATCH,DIRECT
''';
Future<PrototypeState> editorState(Directory folder) async {
  final pm = ProfileManager(
    storageDir: folder.path,
    enableAutoUpdateTimer: false,
  );
  await pm.initialize();
  await pm.importFromText(
    name: '本地配置',
    text: yamlSample,
    forceSourceType: SubscriptionSourceType.pastedText,
  );
  return PrototypeState(
    runtimeMode: RuntimeMode.real,
    profileManager: pm,
    preferencesStore: InMemoryUiPreferencesStore(),
    sessionStore: MemoryRuntimeSessionStore(),
    isolatedCoreConfig: IsolatedCoreConfig(homeDir: folder.path),
    mihomoBackend: UnsupportedPlatformMihomoBackend(
      platformReason: 'UI review',
    ),
  );
}

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final state = await editorState(
    await Directory.systemTemp.createTemp('meridian_yaml_review_'),
  );
  final dark = ValueNotifier(false);
  runApp(
    ValueListenableBuilder<bool>(
      valueListenable: dark,
      builder: (ctx, d, _) => MaterialApp(
        theme: buildMeridianTheme(
          d ? MeridianColors.dark : MeridianColors.light,
        ),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Text('受控配置 · 仅在模拟器本地保存'),
                    IconButton(
                      onPressed: () => dark.value = !dark.value,
                      icon: Icon(
                        d
                            ? Icons.light_mode_outlined
                            : Icons.dark_mode_outlined,
                        size: 18,
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: RealSubscriptionsScreen(
                    state: state,
                    isDesktopLayout: false,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await binding.endOfFrame;
  T? find<T extends Widget>(bool Function(T) test) {
    T? target;
    void visit(Element e) {
      final w = e.widget;
      if (w is T && test(w)) target = w;
      e.visitChildren(visit);
    }

    binding.rootElement!.visitChildren(visit);
    return target;
  }

  find<SubscriptionsList>((w) => true)?.onTool(1);
  await Future<void>.delayed(const Duration(milliseconds: 1200));
  find<TextButton>((w) => w.key == const ValueKey('yaml-reveal'))?.onPressed
      ?.call();
}
