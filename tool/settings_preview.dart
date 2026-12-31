import 'package:thewyj_ui_prototype/models/ui_preferences.dart' show UiMode;
// Local preference sandbox for layout review. No network IO.
import 'package:material_ui/material_ui.dart';

import 'dart:io';

import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/widgets/ui_slice.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/shell/app_shell.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import 'nodes_preview.dart' show ReviewBackend, ReviewState;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.settings);
  state.setUiMode(
    Platform.isAndroid ? UiMode.simple : UiMode.pro,
    persist: false,
  );
  state.clearToast();
  final folder = const bool.fromEnvironment('P20_RESTORE_DEMO')
      ? await Directory(
          '${Directory.systemTemp.path}/meridian-motion-P20-20261231',
        ).create(recursive: true)
      : await Directory.systemTemp.createTemp('meridian-settings-preview-');
  final hub = SettingsHub(state, folder);
  hub.change({'language': 'zh', 'theme': 'light'});
  await state.coreSession!.loadPersistedSession();
  runApp(SettingsPreview(state: state));
}

class SettingsPreview extends StatelessWidget {
  const SettingsPreview({
    super.key,
    required this.state,
    this.headline = "设置预览 · 仅保存到独立临时目录",
  });
  final String headline;
  final ReviewState state;
  @override
  Widget build(BuildContext context) => UiSlice(
    listenable: state,
    select: () => (state.themeMode, state.motionPreference),
    builder: (context, _) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildMeridianTheme(MeridianColors.light),
      darkTheme: buildMeridianTheme(MeridianColors.dark),
      themeMode: state.themeMode,
      themeAnimationDuration: MeridianMotion.themeDuration(
        state.motionPreference,
      ),
      builder: (context, child) {
        final c = MeridianColors.of(context);
        return Material(
          color: c.sidebar,
          child: SafeArea(
            child: Column(
              children: [
                SizedBox(
                  height: 40,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        headline,
                        style: TextStyle(fontSize: 12, color: c.inkBody),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        onPressed: () => state.setThemeMode(
                          c.isDark ? ThemeMode.light : ThemeMode.dark,
                        ),
                        icon: Icon(
                          c.isDark
                              ? Icons.light_mode_outlined
                              : Icons.dark_mode_outlined,
                          size: 17,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(child: child!),
              ],
            ),
          ),
        );
      },
      home: AppShell(state: state),
    ),
  );
}
