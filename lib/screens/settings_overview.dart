import 'package:material_ui/material_ui.dart';

import '../core/app_version.dart';
import '../task13/bridge.dart';
import '../theme/meridian_theme.dart';
import '../widgets/app_update_prompt.dart';
import '../widgets/home_controls.dart';
import '../widgets/mode_choice.dart';
import '../widgets/ui_slice.dart';

class SettingsOverview extends StatelessWidget {
  const SettingsOverview({
    super.key,
    required this.hub,
    required this.english,
    required this.navigate,
    required this.lock,
  });
  final SettingsHub hub;
  final bool english;
  final ValueChanged<int> navigate;
  final VoidCallback lock;

  String t(String zh, String en) => english ? en : zh;

  @override
  Widget build(BuildContext context) {
    final state = hub.state;
    return UiSlice(
      listenable: state,
      select: () => (state.themeMode, state.uiMode, state.motionPreference),
      builder: (context, _) {
        final c = MeridianColors.of(context);
        final blocked = hub.working;
        final reduced =
            MediaQuery.disableAnimationsOf(context) ||
            state.reducedMotionOverride;
        final motion = reduced
            ? AnimationStyle.noAnimation
            : const AnimationStyle(
                duration: MeridianMotion.layout,
                reverseDuration: MeridianMotion.feedback,
                curve: MeridianMotion.curve,
              );
        final muted = TextStyle(fontSize: 13, color: c.inkMuted, height: 1.5);
        void change(String key, String value) {
          if (blocked) return;
          try {
            hub.change({key: value});
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    t(
                      '偏好未能保存，请检查本地存储。',
                      'Unable to save this preference. Check local storage.',
                    ),
                  ),
                ),
              );
            }
          }
        }

        Widget group(String title) => Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 5),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 13,
              color: c.inkMuted,
              fontWeight: FontWeight.w500,
            ),
          ),
        );
        Widget link(int page, IconData icon, String title, String subtitle) =>
            InkWell(
              key: ValueKey('settings-go-$page'),
              borderRadius: BorderRadius.circular(6),
              onTap: blocked ? null : () => navigate(page),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 11),
                child: Row(
                  children: [
                    Icon(icon, size: 20, color: c.inkMuted),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: TextStyle(color: c.ink, fontSize: 15),
                          ),
                          const SizedBox(height: 2),
                          Text(subtitle, style: muted),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: Icon(
                        Icons.chevron_right,
                        size: 19,
                        color: c.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
            );
        Widget select(
          IconData icon,
          String title,
          String id,
          Map<String, String> choices,
          String value,
        ) {
          return PopupMenuButton<String>(
            key: ValueKey('setting-$id'),
            tooltip: title,
            enabled: !blocked,
            popUpAnimationStyle: motion,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(7),
            ),
            color: c.surface,
            position: PopupMenuPosition.under,
            onSelected: (v) => change(id, v),
            itemBuilder: (_) => [
              for (final item in choices.entries)
                CheckedPopupMenuItem(
                  value: item.key,
                  checked: value == item.key,
                  child: Text(item.value),
                ),
            ],
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 54),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: c.inkMuted),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(fontSize: 15, color: c.ink),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: AnimatedDefaultTextStyle(
                        duration: MeridianMotion.duration(context),
                        style: TextStyle(fontSize: 14, color: c.inkBody),
                        child: Text(
                          choices[value] ?? value,
                          textAlign: TextAlign.end,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Icon(Icons.unfold_more, size: 17, color: c.inkMuted),
                  ),
                ],
              ),
            ),
          );
        }

        final language = hub.prefs['language'] as String;
        final motionMode = state.motionPreference.storageValue;
        final peers = hub.lan?.peers.length ?? 0;
        final pending = hub.vault?.pending.length ?? 0;
        return LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 690;
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final stack = box.maxWidth < 340 || scale > 1.22;
            final label = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.view_sidebar_outlined, size: 20, color: c.inkMuted),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    t('界面模式', 'Layout'),
                    style: TextStyle(fontSize: 15, color: c.ink),
                  ),
                ),
              ],
            );
            final segmented = ModeChoice(
              value: state.uiMode,
              onChanged: (mode) => change('mode', mode.name),
              prefix: 'setting',
              reduced: reduced,
              english: english,
              blocked: blocked,
            );
            return ListView(
              key: const PageStorageKey('settings-overview'),
              padding: EdgeInsets.fromLTRB(
                wide ? 32 : 16,
                wide ? 20 : 8,
                wide ? 32 : 16,
                24,
              ),
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          t('设置', 'Settings'),
                          style: TextStyle(
                            fontSize: wide ? 20 : 18,
                            fontWeight: FontWeight.w600,
                            color: c.ink,
                          ),
                        ),
                      ),
                      if (hub.vault != null)
                        HomeAction(
                          t('锁定', 'Lock'),
                          Icons.lock_outline,
                          blocked ? null : lock,
                        ),
                    ],
                  ),
                ),
                if (hub.status.isNotEmpty)
                  Semantics(
                    liveRegion: true,
                    child: Text(hub.status, style: muted),
                  ),
                group(t('外观与交互', 'Appearance')),
                if (stack) ...[
                  label,
                  const SizedBox(height: 8),
                  segmented,
                ] else
                  Row(
                    children: [
                      Expanded(child: label),
                      SizedBox(width: wide ? 180 : 146, child: segmented),
                    ],
                  ),
                select(Icons.contrast, t('主题', 'Theme'), 'theme', {
                  'system': t('跟随系统', 'System'),
                  'light': t('浅色', 'Light'),
                  'dark': t('深色', 'Dark'),
                }, state.themeMode.name),
                select(
                  Icons.motion_photos_on_outlined,
                  t('动效', 'Motion'),
                  'motion',
                  {
                    'full': t('标准', 'Normal'),
                    'reduced': t('减少', 'Reduce'),
                    'off': t('关闭', 'Off'),
                  },
                  motionMode,
                ),
                select(
                  Icons.language,
                  t('设置页语言', 'Settings language'),
                  'language',
                  {
                    'system': t('跟随系统', 'System'),
                    'zh': '简体中文',
                    'en': 'English',
                  },
                  language,
                ),
                const SizedBox(height: 8),
                const Divider(),
                group(t('偏好设置', 'Preferences')),
                link(
                  5,
                  Icons.tune,
                  t('节点与流量', 'Nodes & traffic'),
                  t(
                    '测速、节点切换和流量单位',
                    'Latency checks, switching and traffic units',
                  ),
                ),
                link(
                  6,
                  Icons.devices_outlined,
                  t('本机与启动', 'This device'),
                  hub.prefs.android
                      ? t(
                          '通知、最近任务和本机偏好',
                          'Notifications, recent apps and local preferences',
                        )
                      : t(
                          '启动方式、托盘和通知',
                          'Startup, system tray and notifications',
                        ),
                ),
                const SizedBox(height: 8),
                const Divider(),
                group(t('数据管理', 'Data')),
                link(
                  1,
                  Icons.inventory_2_outlined,
                  t('备份与恢复', 'Backup & restore'),
                  t('选择内容、加密导出和预览恢复', 'Choose data, export and review backups'),
                ),
                link(
                  2,
                  Icons.sync_rounded,
                  t('跨设备同步', 'Device sync'),
                  hub.vault == null
                      ? t('局域网配对与 WebDAV · 已锁定', 'LAN and WebDAV · Locked')
                      : t(
                          '$peers 台设备 · $pending 项待确认',
                          '$peers devices · $pending pending',
                        ),
                ),
                const SizedBox(height: 8),
                const Divider(),
                const SizedBox(height: 8),
                if (state.appUpdateService != null)
                  InkWell(
                    key: const ValueKey('settings-check-update'),
                    borderRadius: BorderRadius.circular(6),
                    onTap: blocked ? null : () => AppUpdateHost.check(context),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      child: Row(
                        children: [
                          Icon(
                            Icons.system_update_outlined,
                            size: 20,
                            color: c.inkMuted,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  t('检查更新', 'Check for updates'),
                                  style: TextStyle(color: c.ink, fontSize: 15),
                                ),
                                const SizedBox(height: 2),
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
                          const SizedBox(width: 8),
                          Padding(
                            padding: const EdgeInsets.only(right: 10),
                            child: Icon(
                              Icons.chevron_right,
                              size: 19,
                              color: c.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                link(
                  7,
                  Icons.info_outline,
                  t('版本与开源许可', 'About & licenses'),
                  'Meridian $kMeridianVersion  ·  Mihomo 1.19.34  ·  TheWYJ',
                ),
              ],
            );
          },
        );
      },
    );
  }
}
