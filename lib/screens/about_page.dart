import 'package:flutter/foundation.dart' show LicenseEntry, LicenseRegistry;
import 'package:flutter/services.dart' show LogicalKeyboardKey, rootBundle;
import 'package:material_ui/material_ui.dart';

import '../core/app_version.dart';
import '../task13/bridge.dart';
import '../theme/meridian_theme.dart';
import '../widgets/app_update_prompt.dart';
import '../widgets/common_ui.dart';
import '../widgets/home_controls.dart';
import '../widgets/meridian_logo.dart';
import '../widgets/preference_rows.dart';

const meridianVersion = kMeridianVersion;
const _assets = {
  'Twemoji · CC BY 4.0': 'TWEMOJI-LICENSE-GRAPHICS-CC-BY-4.0.txt',
  'Twemoji · MIT': 'TWEMOJI-LICENSE-MIT.txt',
  'flag-icons · MIT': 'FLAG-ICONS-LICENSE-MIT.txt',
  'JetBrains Mono · SIL OFL 1.1': 'JETBRAINS-MONO-OFL-1.1.txt',
  'GeoNames · CC BY 4.0': 'NODE_COUNTRY_CODES.txt',
};

class MeridianAboutPage extends StatelessWidget {
  const MeridianAboutPage({
    super.key,
    required this.hub,
    required this.english,
    required this.back,
    required this.lock,
  });
  final SettingsHub hub;
  final bool english;
  final VoidCallback back, lock;
  String t(String zh, String en) => english ? en : zh;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final muted = TextStyle(color: c.inkMuted, fontSize: 13, height: 1.5);
    final body = TextStyle(color: c.ink, fontSize: 15, height: 1.45);
    Widget info(String title, String detail) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Wrap(
        spacing: 16,
        runSpacing: 3,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(title, style: body),
          SelectableText(detail, style: muted),
        ],
      ),
    );
    Widget link(
      String key,
      String title,
      String subtitle,
      IconData icon, {
      bool packages = false,
    }) => InkWell(
      key: ValueKey('about-$key'),
      borderRadius: BorderRadius.circular(6),
      onTap: () => showMeridianModal<void>(
        context: context,
        maxWidth: packages ? 680 : 570,
        builder: (ctx) => ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: packages ? double.infinity : 410,
          ),
          child: _Notices(english: english, packages: packages, title: title),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 3),
        child: Row(
          children: [
            Icon(icon, size: 20, color: c.inkMuted),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: body),
                  const SizedBox(height: 3),
                  Text(subtitle, style: muted),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Icon(Icons.chevron_right, size: 18, color: c.inkMuted),
          ],
        ),
      ),
    );
    return PreferenceLayout(
      hub: hub,
      title: t('关于及开源许可证', 'About & licenses'),
      back: back,
      lock: lock,
      page: 7,
      english: english,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 24, bottom: 16),
          child: Row(
            children: [
              const MeridianLogo(size: 64),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Meridian',
                      style: TextStyle(
                        fontSize: 25,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.6,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 4),
                    SelectableText(meridianVersion, style: muted),
                  ],
                ),
              ),
            ],
          ),
        ),
        info(t('开发者', 'Developer'), 'TheWYJ'),
        info(t('Android 包名', 'Android package'), 'sub.thewyj.uk.meridian'),
        info(t('项目许可证', 'Project license'), 'GPL-3.0'),
        if (hub.state.appUpdateService != null)
          InkWell(
            key: const ValueKey('about-check-update'),
            borderRadius: BorderRadius.circular(6),
            onTap: () => AppUpdateHost.check(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 3),
              child: Row(
                children: [
                  Icon(Icons.system_update_outlined, size: 20, color: c.inkMuted),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(t('检查更新', 'Check for updates'), style: body),
                        const SizedBox(height: 3),
                        Text(
                          t(
                            '检查 GitHub 发布并校验签名清单',
                            'Check GitHub releases with signed manifest verification',
                          ),
                          style: muted,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Icon(Icons.chevron_right, size: 18, color: c.inkMuted),
                ],
              ),
            ),
          ),
        const SizedBox(height: 6),
        PreferenceSection(t('上游项目与组件', 'Upstream projects and components')),
        info(t('应用架构', 'App framework'), 'FlClash v0.9.5  ·  GPL-3.0'),
        info(t('代理内核', 'Proxy core'), 'Mihomo v1.19.34  ·  GPL-3.0'),
        info(
          t('Android 扫码', 'Android QR scanner'),
          'ZXing Core 3.5.3  ·  Apache-2.0',
        ),
        const SizedBox(height: 6),
        PreferenceSection(t('署名与许可', 'Attributions and licenses')),
        link(
          'assets',
          t('资源署名', 'Asset credits'),
          t(
            'Twemoji、flag-icons、JetBrains Mono 和 GeoNames',
            'Twemoji, flag-icons, JetBrains Mono and GeoNames',
          ),
          Icons.attribution_outlined,
        ),
        link(
          'packages',
          t('依赖许可', 'Package licenses'),
          t(
            '查看 Flutter 和随应用分发的依赖许可原文',
            'View license texts for Flutter and bundled dependencies',
          ),
          Icons.article_outlined,
          packages: true,
        ),
      ],
    );
  }
}

class _Notices extends StatefulWidget {
  const _Notices({
    required this.english,
    required this.packages,
    required this.title,
  });
  final bool english, packages;
  final String title;
  @override
  State<_Notices> createState() => _NoticesState();
}

class _NoticesState extends State<_Notices> {
  String t(String zh, String en) => widget.english ? en : zh;
  final scroll = ScrollController();
  String? current;
  final packages = <String, List<LicenseEntry>>{};
  late final files = {
    t('第三方资源署名原文', 'Original asset notices'): 'ATTRIBUTION.txt',
    ..._assets,
  };
  late Future<List<String>> index = load();
  Future<String>? text;

  Future<List<String>> load() async {
    if (!widget.packages) return files.keys.toList();
    // Flutter reads this asset in an asynchronous onListen callback. Check
    // availability first so missing assets surface as a retryable UI error.
    final bundle = await DefaultAssetBundle.of(context).load('NOTICES.Z');
    if (bundle.lengthInBytes == 0) throw const FormatException();
    if (!mounted) return const [];
    final entries = <String, List<LicenseEntry>>{};
    await for (final entry in LicenseRegistry.licenses) {
      if (!mounted) return const [];
      final names = entry.packages;
      for (final name
          in names.isEmpty ? [t('其他许可', 'Other licenses')] : names) {
        (entries[name] ??= []).add(entry);
      }
    }
    packages.addAll(entries);
    return entries.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  Future<String> read(String key) async {
    if (!widget.packages) {
      return rootBundle.loadString('assets/emoji/licenses/${files[key]}');
    }
    return packages[key]!
        .map((entry) => entry.paragraphs.map((p) => p.text).join('\n\n'))
        .join('\n\n────────\n\n');
  }

  void open(String key) {
    setState(() {
      current = key;
      text = read(key);
    });
  }

  void back() => setState(() {
    current = null;
    text = null;
  });
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    Widget retry(VoidCallback task) => Center(
      child: TextButton(
        onPressed: task,
        child: Text(t('加载失败，点击重试', 'Could not load. Retry')),
      ),
    );
    const loading = Center(child: CircularProgressIndicator());
    return CallbackShortcuts(
      bindings: {
        if (current != null)
          const SingleActivator(LogicalKeyboardKey.escape): back,
      },
      child: PopScope(
        canPop: current == null,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && current != null) back();
        },
        child: Material(
        color: Colors.transparent,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 12, 8),
              child: Row(
                children: [
                  if (current != null)
                    HomeAction(
                      t('返回列表', 'Back to list'),
                      Icons.arrow_back,
                      back,
                    ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      current ?? widget.title,
                      style: Theme.of(context).textTheme.titleMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  HomeAction(
                    t('关闭', 'Close'),
                    Icons.close,
                    () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: MeridianPanelMotion(
                view: current ?? 'index',
                child: current == null
                    ? FutureBuilder<List<String>>(
                        key: ObjectKey(index),
                        future: index,
                        builder: (ctx, s) {
                          if (s.hasError) {
                            return retry(
                              () => setState(() {
                                index = load();
                              }),
                            );
                          }
                          if (!s.hasData) return loading;
                          final keys = s.requireData;
                          if (keys.isEmpty) {
                            return Center(
                              child: Text(
                                t(
                                  '当前构建未提供依赖许可。',
                                  'No package notices in this build.',
                                ),
                              ),
                            );
                          }
                          return ListView.builder(
                            key: const PageStorageKey('notice-list'),
                            controller: scroll,
                            padding: const EdgeInsets.fromLTRB(14, 6, 14, 18),
                            itemCount: keys.length,
                            itemBuilder: (ctx, i) => InkWell(
                              key: ValueKey('notice-${keys[i]}'),
                              borderRadius: BorderRadius.circular(6),
                              onTap: () => open(keys[i]),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 50,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 8,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          keys[i],
                                          style: TextStyle(
                                            color: c.ink,
                                            fontSize: 15,
                                          ),
                                        ),
                                      ),
                                      Icon(
                                        Icons.chevron_right,
                                        size: 18,
                                        color: c.inkMuted,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      )
                    : FutureBuilder<String>(
                        future: text,
                        builder: (ctx, s) {
                          if (s.hasError) return retry(() => open(current!));
                          if (!s.hasData) return loading;
                          return SingleChildScrollView(
                            primary: false,
                            padding: const EdgeInsets.all(20),
                            child: SelectableText(
                              s.requireData,
                              style: TextStyle(
                                fontSize: 14,
                                color: c.inkBody,
                                height: 1.6,
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}
