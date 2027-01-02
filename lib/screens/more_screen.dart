import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/ui_terminology.dart';
import '../widgets/app_update_prompt.dart';
import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import '../widgets/debug_panel.dart';
import '../widgets/home_controls.dart';
import '../widgets/mode_choice.dart';
import '../widgets/preference_rows.dart';
import '../widgets/ui_slice.dart';

class MoreScreen extends StatelessWidget {
  const MoreScreen({
    super.key,
    required this.state,
    this.isDesktopLayout = false,
    this.onOpen,
    this.onBack,
  });
  final PrototypeState state;
  final bool isDesktopLayout;
  final ValueChanged<NavTab>? onOpen;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final wide = isDesktopLayout, c = MeridianColors.of(context);
    final navigate = onOpen ?? state.setTab;
    final subtitle = TextStyle(fontSize: 13, color: c.inkMuted, height: 1.45);
    final body = TextStyle(
      fontSize: 15,
      color: c.ink,
      fontWeight: FontWeight.w500,
    );
    Widget row(
      IconData icon,
      String label,
      String detail,
      NavTab? tab, {
      bool hasCount = false,
      String? actionId,
      VoidCallback? onAction,
    }) {
      return Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('more-${tab?.name ?? actionId}'),
          borderRadius: BorderRadius.circular(6),
          onTap: tab == null ? onAction : () => navigate(tab),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 5),
            child: Row(
              children: [
                Icon(icon, size: 20, color: c.inkMuted),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: body),
                      if (detail.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          detail,
                          style: subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Icon(Icons.chevron_right, size: 18, color: c.inkMuted),
              ],
            ),
          ),
        ),
      );
    }

    Widget rules() {
      final core = state.coreSession;
      const title = '规则及规则集';
      const hint = '管理分流规则、规则集和 GeoX 资源';
      if (core == null) {
        return row(Icons.rule_outlined, title, hint, NavTab.rules);
      }
      return UiSlice(
        listenable: Listenable.merge([core, state.profileManager]),
        select: () {
          final s = core.backendState;
          return (
            s.contractVersion,
            s.coreRunning,
            s.diagnostics.ruleCount,
            state.profileManager?.activeProfile?.ruleCount,
          );
        },
        builder: (ctx, _) {
          final s = core.backendState;
          final selectedCount = state.profileManager?.activeProfile?.ruleCount;
          return row(
            Icons.rule_outlined,
            title,
            s.contractVersion == 1 &&
                    s.coreRunning &&
                    s.diagnostics.ruleCount > 0
                ? '已加载 ${s.diagnostics.ruleCount} 条规则 · 规则集与 GeoX 资源'
                : selectedCount != null && s.contractVersion == 1
                ? '所选配置含 $selectedCount 条规则 · 规则集与 GeoX 资源'
                : hint,
            NavTab.rules,
            hasCount:
                s.contractVersion == 1 &&
                (selectedCount != null ||
                    (s.coreRunning && s.diagnostics.ruleCount > 0)),
          );
        },
      );
    }

    final choice = UiSlice(
      listenable: state,
      select: () => (state.uiMode, state.motionPreference),
      builder: (ctx, _) => ModeChoice(
        value: state.uiMode,
        onChanged: state.setUiMode,
        prefix: 'more-mode',
        reduced:
            state.reducedMotionOverride || MediaQuery.disableAnimationsOf(ctx),
      ),
    );
    return PopScope(
      canPop: onBack == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) onBack?.call();
      },
      child: Focus(
        autofocus: true,
        child: ListView(
          key: const PageStorageKey('more-list'),
          padding: EdgeInsets.fromLTRB(
            wide ? 32 : 16,
            wide ? 20 : 8,
            wide ? 32 : 16,
            24,
          ),
          children: [
            Row(
              children: [
                if (onBack != null) ...[
                  HomeAction('返回', Icons.arrow_back, onBack),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    '更多与工具',
                    style: TextStyle(
                      color: c.ink,
                      fontWeight: FontWeight.w600,
                      fontSize: wide ? 20 : 18,
                    ),
                  ),
                ),
              ],
            ),
            if (!wide) ...[
              const SizedBox(height: 14),
              LayoutBuilder(
                builder: (ctx, box) {
                  final label = Row(
                    children: [
                      Icon(
                        Icons.view_sidebar_outlined,
                        size: 20,
                        color: c.inkMuted,
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Text('界面模式', style: body)),
                    ],
                  );
                  if (box.maxWidth < 310 ||
                      MediaQuery.textScalerOf(context).scale(14) > 17) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [label, const SizedBox(height: 10), choice],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: label),
                      SizedBox(width: 146, child: choice),
                    ],
                  );
                },
              ),
              const SizedBox(height: 8),
            ],
            PreferenceSection('代理与网络', first: wide),
            rules(),
            row(
              Icons.dns_outlined,
              UiTerminology.networkTitle(simple: state.isSimpleMode),
              state.isSimpleMode
                  ? (Platform.isAndroid
                        ? '自动配置 DNS，管理联网方式与恢复推荐设置'
                        : '自动配置 DNS，管理应用网络与恢复推荐设置')
                  : (Platform.isAndroid ? 'VPN、分应用代理和域名解析' : '系统代理、TUN 和域名解析'),
              NavTab.networkDns,
            ),
            row(
              Icons.extension_outlined,
              '配置覆写',
              '编辑 YAML 覆写，管理脚本和执行记录',
              NavTab.overrides,
            ),
            row(
              Icons.article_outlined,
              UiTerminology.logsTitle(simple: state.isSimpleMode),
              state.isSimpleMode
                  ? '查看问题现象、可能原因和推荐操作'
                  : '查看实时日志、流量统计和智能诊断',
              NavTab.logs,
            ),
            const PreferenceSection('应用与工具'),
            row(
              Icons.settings_outlined,
              '设置',
              '外观、设备偏好、备份与跨设备同步',
              NavTab.settings,
            ),
            row(Icons.build_outlined, '高级工具', '内核、外部控制器和订阅工坊', NavTab.tools),
            row(
              Icons.monitor_heart_outlined,
              state.isRealMode ? '运行诊断' : '开发调试面板',
              state.isRealMode ? '查看当前代理状态和出口验证结果' : '在模拟环境中检查交互状态与动效',
              null,
              actionId: 'debug',
              onAction: () => showDebugPanel(context, state),
            ),
            if (state.appUpdateService != null)
              row(
                Icons.refresh,
                '检查更新',
                '检查 GitHub 发布并校验签名清单',
                null,
                actionId: 'check-update',
                onAction: () => AppUpdateHost.check(context),
              ),
          ],
        ),
      ),
    );
  }
}
