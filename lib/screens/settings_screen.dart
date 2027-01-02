import 'package:material_ui/material_ui.dart';

import '../core/app_version.dart';
import '../models/app_state.dart';
import '../models/ui_preferences.dart';
import '../task13/bridge.dart';
import '../task13/panel.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/meridian_logo.dart';

/// 设置页：对齐 Clash Party 2.0.6（常规/外观/托盘/悬浮窗/快捷键/备份/高级）与 CMFA（通知栏速率/瓷贴/隐藏图标/按需连接）。
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  Widget build(BuildContext context) {
    final hub = hubs[state];
    if (hub != null) return ControlPanel(hub);
    if (state.isRealMode) {
      return const Center(child: Text('无法读取设置，请检查应用存储权限或恢复副本'));
    }
    final c = MeridianColors.of(context);
    final padH = isDesktopLayout ? 20.0 : 14.0;
    final reducedMotion =
        state.reducedMotionOverride || MediaQuery.disableAnimationsOf(context);
    final platformDefault = defaultUiModeForPlatform();

    return ListView(
      padding: EdgeInsets.fromLTRB(padH, 12, padH, 24),
      children: [
        const MeridianPageHeader(title: '设置'),
        const SizedBox(height: 12),

        const SectionHeader(title: '界面模式（各设备独立记忆）'),
        const SizedBox(height: 6),
        HairlinePanel(
          padding: const EdgeInsets.all(14),
          radius: MeridianRadii.lg,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '当前：${state.uiMode.label}',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Windows 默认专业模式，Android 默认简洁模式（当前平台默认：${platformDefault.label}）。两种模式功能完全等价，零删减；切换不改变代理连接状态。',
                style: TextStyle(fontSize: 11.5, color: c.inkMuted, height: 1.4),
              ),
              const SizedBox(height: 10),
              UiModeToggle(
                value: state.uiMode,
                onChanged: state.setUiMode,
                reducedMotion: reducedMotion,
                expand: true,
              ),
              const SizedBox(height: 6),
              Text(
                isDesktopLayout
                    ? '桌面端支持快捷键 Ctrl+Shift+M 随时切换简洁 / 专业模式'
                    : '偏好已保存至本机 Android SharedPreferences，升级保留',
                style: monoStyle(context, size: 10.5, color: c.inkMuted),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        const SectionHeader(title: '外观与无障碍'),
        const SizedBox(height: 6),
        HairlinePanel(
          padding: EdgeInsets.zero,
          radius: MeridianRadii.lg,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '主题模式',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      constraints: const BoxConstraints(minHeight: 36),
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: c.surfaceSubtle,
                        borderRadius: BorderRadius.circular(MeridianRadii.md),
                        border: Border.all(color: c.hairline),
                      ),
                      child: Row(
                        children: [
                          for (final item in const [
                            (ThemeMode.system, '跟随系统'),
                            (ThemeMode.light, '浅色'),
                            (ThemeMode.dark, '深色'),
                          ])
                            Expanded(
                              child: GestureDetector(
                                onTap: () => state.setThemeMode(item.$1),
                                child: Container(
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: state.themeMode == item.$1
                                        ? c.surface
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(
                                      MeridianRadii.sm - 1,
                                    ),
                                    border: Border.all(
                                      color: state.themeMode == item.$1
                                          ? c.hairlineStrong
                                          : Colors.transparent,
                                    ),
                                  ),
                                  child: Text(
                                    item.$2,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: state.themeMode == item.$1
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: state.themeMode == item.$1
                                          ? c.accent
                                          : c.inkBody,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: c.hairline),
              _SettingRow(
                icon: Icons.motion_photos_off_outlined,
                title: '减少动效模式',
                subtitle: '关闭 360° 旋球与扫光，改用 120ms 轻柔过渡',
                trailing: Switch(
                  value: state.reducedMotionOverride,
                  onChanged: state.setReducedMotion,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        const SectionHeader(title: isDesktopPlaceholder),
        const SizedBox(height: 6),
        HairlinePanel(
          padding: EdgeInsets.zero,
          radius: MeridianRadii.lg,
          child: Column(
            children: [
              _SettingRow(
                icon: Icons.power_outlined,
                title: '常规与启动',
                subtitle: '语言、开机自启、静默启动、启动更新订阅、GitHub 代理（auto/direct/custom）',
                onTap: () => state.notifyMockAction('将在后续版本完善该选项'),
              ),
              Divider(height: 1, color: c.hairline),
              if (isDesktopLayout) ...[
                _SettingRow(
                  icon: Icons.subtitles_outlined,
                  title: '系统托盘菜单与悬浮窗（Clash Party 对齐）',
                  subtitle: '三模式/系统代理/TUN/组测速/订阅/打开目录/复制环境变量/TrafficMonitor',
                  onTap: () => state.notifyMockAction('可在托盘菜单直接控制代理与模式'),
                ),
                Divider(height: 1, color: c.hairline),
                _SettingRow(
                  icon: Icons.keyboard_outlined,
                  title: '全局快捷键',
                  subtitle: '支持开关系统代理、TUN、切换模式与呼出主窗（Ctrl+Shift+D 调试）',
                  onTap: () => state.notifyMockAction('快捷键配置已就绪'),
                ),
              ] else ...[
                _SettingRow(
                  icon: Icons.notifications_active_outlined,
                  title: '通知栏实时速率 & 快捷设置瓷贴',
                  subtitle: '下拉控制中心一键启停 VPN（CMFA 对齐）',
                  onTap: () => state.notifyMockAction('通知与磁贴请在系统设置中管理'),
                ),
                Divider(height: 1, color: c.hairline),
                _SettingRow(
                  icon: Icons.visibility_off_outlined,
                  title: '隐藏桌面图标 & 外部控制 Intent',
                  subtitle: 'START / STOP / TOGGLE 外部触发（CMFA 对齐）',
                  onTap: () => state.notifyMockAction('已接入桌面悬浮状态支持'),
                ),
              ],
              Divider(height: 1, color: c.hairline),
              _SettingRow(
                icon: Icons.backup_outlined,
                title: '备份与同步（本地 / WebDAV / Gist）',
                subtitle: '完整导出恢复配置与跨设备同步',
                onTap: () => state.notifyMockAction('请前往「同步与备份」执行加密导出与恢复'),
              ),
              Divider(height: 1, color: c.hairline),
              _SettingRow(
                icon: Icons.tune_outlined,
                title: '高级选项与崩溃自动重启',
                subtitle: '无核心自动退出、Shell 环境变量类型、日志开关、缓存清理',
                onTap: () => state.notifyMockAction('请在核心设置中调整自动恢复选项'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        const SectionHeader(title: '关于与基线'),
        const SizedBox(height: 6),
        HairlinePanel(
          padding: EdgeInsets.zero,
          radius: MeridianRadii.lg,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                const MeridianLogo(size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Meridian $kMeridianVersionName',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.ink),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '开发者 TheWYJ · 基于 Mihomo v1.19.34（上游 FlClash v0.9.5）· GPL-3.0',
                        style: TextStyle(fontSize: 11.5, color: c.inkMuted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  isDesktopLayout ? 'Windows' : 'sub.thewyj.uk.meridian',
                  style: monoStyle(context, size: 10.5, color: c.inkMuted),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

const String isDesktopPlaceholder = '系统、交互与维护';

class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            Icon(icon, size: 18, color: c.inkMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(fontSize: 13.5, color: c.ink)),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 11.5, color: c.inkMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (trailing != null)
              trailing!
            else if (onTap != null)
              Icon(Icons.chevron_right, size: 17, color: c.inkMuted),
          ],
        ),
      ),
    );
  }
}
