// Isolated P16 preview. No production data or running proxy service.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/mihomo_backend.dart';
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';
import 'package:thewyj_ui_prototype/core/runtime_session_store.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/real_overrides_screen.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

Future<PrototypeState> reviewState(Directory folder) async {
  final pm = ProfileManager(
    storageDir: folder.path,
    enableAutoUpdateTimer: false,
  );
  await pm.initialize();
  final profile = await pm.importFromText(
    name: '本地测试配置',
    text:
        'mode: rule\nproxies: []\nproxy-groups: []\nrules:\n  - MATCH,DIRECT\n',
    forceSourceType: SubscriptionSourceType.pastedText,
  );
  const entries = ['本地域名直连', '办公网络规则', '保留节点选择', '自定义配置处理', '域名解析偏好'];
  for (final (index, name) in entries.indexed) {
    final script = index == 3;
    await pm.addOverride(
      name: name,
      type: script ? ConfigOverrideType.jsScript : ConfigOverrideType.yamlMerge,
      scope: index.isOdd
          ? ConfigOverrideScope.profile
          : ConfigOverrideScope.global,
      profileId: index.isOdd ? profile.id : '',
      enabled: index == 0 || index == 2,
      content: const [
        'prepend-rules:\n  - DOMAIN,local.invalid,DIRECT',
        'append-rules:\n  - DOMAIN,office.invalid,DIRECT',
        'profile:\n  store-selected: true',
        '// Preview only',
        'dns:\n  enable: true',
      ][index],
    );
  }
  return PrototypeState(
    runtimeMode: RuntimeMode.real,
    profileManager: pm,
    preferencesStore: InMemoryUiPreferencesStore(),
    isolatedCoreConfig: IsolatedCoreConfig(homeDir: folder.path),
    sessionStore: MemoryRuntimeSessionStore(),
    mihomoBackend: UnsupportedPlatformMihomoBackend(
      platformReason: 'UI review',
    ),
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final state = await reviewState(
    await Directory.systemTemp.createTemp('meridian_overrides_preview_'),
  );
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildMeridianTheme(MeridianColors.light),
      home: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('受控数据 · 仅用于配置覆写界面验收'),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (ctx, box) => RealOverridesScreen(
                    state: state,
                    isDesktopLayout: box.maxWidth >= 760,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
