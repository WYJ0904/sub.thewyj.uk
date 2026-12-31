import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../widgets/context_help.dart';
import '../core/windows_system_proxy.dart';
import '../models/app_state.dart';
import '../models/mock_data.dart' show NavTab;
import '../theme/meridian_theme.dart';
import '../widgets/debug_panel.dart';
import '../widgets/preference_rows.dart';
import '../widgets/ui_slice.dart';

enum ToolDestination {
  access(NavTab.networkDns),
  controller(NavTab.networkDns),
  geo(NavTab.rules),
  workshop(NavTab.subscriptions),
  diagnostics(NavTab.logs);

  const ToolDestination(this.tab);
  final NavTab tab;
}

class ToolsScreen extends StatefulWidget {
  const ToolsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
    this.openTool,
  });
  final PrototypeState state;
  final bool isDesktopLayout;
  final ValueChanged<ToolDestination>? openTool;
  @override
  State<ToolsScreen> createState() => _ToolsScreenState();
}

class _ToolsScreenState extends State<ToolsScreen> {
  bool expanded = false, checking = false;
  String? exemptions;

  Future<void> checkUwp() async {
    if (checking) return;
    if (exemptions != null) {
      setState(() => exemptions = null);
      return;
    }
    setState(() => checking = true);
    var text = '无法读取豁免列表，请稍后再试。';
    try {
      final result =
          await WindowsSystemProxyManager.listUwpLoopbackExemptions();
      if (result.success) {
        text = result.output.trim().isEmpty
            ? '系统未返回豁免记录。'
            : result.output.trim();
      }
    } finally {
      if (mounted) {
        setState(() {
          checking = false;
          exemptions = text;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state,
        c = MeridianColors.of(context),
        core = state.coreSession;
    final wide = widget.isDesktopLayout;
    const windowsKey = 'Ctrl + Shift + D';
    void show(ToolDestination tool) {
      if (widget.openTool != null) {
        widget.openTool!(tool);
      } else {
        state.setTab(tool.tab);
      }
    }

    final muted = TextStyle(color: c.inkMuted, fontSize: 13, height: 1.45);
    Widget row(
      String id,
      IconData icon,
      String text,
      String detail,
      VoidCallback? action, {
      Widget? trailing,
      bool? open,
    }) {
      return Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('tools-$id'),
          hoverColor: Colors.transparent,
          onTap: action,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 13),
            child: Row(
              children: [
                Icon(icon, size: 20, color: c.inkMuted),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      HelpLabel(
                        text,
                        state.isRealMode &&
                                const {
                                  'controller',
                                  'geo',
                                  'uwp',
                                  'workshop',
                                }.contains(id)
                            ? detail
                            : '',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: action == null ? c.inkMuted : c.ink,
                        ),
                      ),
                      if (detail.isNotEmpty &&
                          (id == 'plugins' || !state.isRealMode)) ...[
                        const SizedBox(height: 3),
                        Text(detail, style: muted),
                      ],
                    ],
                  ),
                ),
                if (trailing != null) ...[const SizedBox(width: 8), trailing],
                const SizedBox(width: 8),
                if (open != null)
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    duration: MeridianMotion.duration(context),
                    curve: MeridianMotion.curve,
                    child: Icon(Icons.expand_more, size: 18, color: c.inkMuted),
                  )
                else if (action != null)
                  Icon(Icons.chevron_right, size: 18, color: c.inkMuted),
              ],
            ),
          ),
        ),
      );
    }

    return ListView(
      key: const PageStorageKey('advanced-tools'),
      padding: EdgeInsets.fromLTRB(
        wide ? 32 : 16,
        wide ? 22 : 16,
        wide ? 32 : 16,
        24,
      ),
      children: [
        Text(
          '高级工具',
          style: TextStyle(
            fontSize: wide ? 20 : 18,
            fontWeight: FontWeight.w600,
            color: c.ink,
          ),
        ),
        const PreferenceSection('内核与诊断', first: true),
        row(
          'kernel',
          Icons.memory_outlined,
          'Mihomo',
          '查看内核版本与可用选项',
          () => setState(() => expanded = !expanded),
          open: expanded,
          trailing: core == null
              ? Text('模拟环境', style: muted)
              : UiSlice(
                  listenable: core,
                  select: () => (
                    core.backendState.contractVersion,
                    core.backendState.coreLifecycle,
                  ),
                  builder: (ctx, _) {
                    final data = core.backendState;
                    return Text(
                      data.contractVersion == 1
                          ? data.coreLifecycle.label
                          : '状态不可用',
                      style: muted,
                    );
                  },
                ),
        ),
        MeridianReveal(
          open: expanded,
          builder: () => Padding(
            padding: const EdgeInsets.fromLTRB(40, 4, 10, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (state.isRealMode) ...[
                  Text('默认内核为 Mihomo 稳定版 v1.19.34。', style: muted),
                  const SizedBox(height: 6),
                  Text(
                    '此版本暂不支持切换至 Mihomo Alpha 或 Smart Core。Smart Core 还需要独立模型。',
                    style: muted,
                  ),
                ] else
                  UiSlice(
                    listenable: state,
                    select: () => state.selectedCore,
                    builder: (ctx, _) => Column(
                      children: [
                        for (final option in const [
                          ('mihomo-stable', 'Mihomo 稳定版'),
                          ('mihomo-alpha', 'Mihomo Alpha'),
                          ('mihomo-smart', 'Smart Core'),
                        ])
                          row(
                            option.$1,
                            Icons.memory,
                            option.$2,
                            '仅模拟选择',
                            () => state.setSelectedCore(option.$1),
                            trailing: state.selectedCore == option.$1
                                ? Icon(Icons.check, color: c.accent, size: 18)
                                : null,
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        row(
          'runtime',
          Icons.monitor_heart_outlined,
          state.isRealMode ? '运行诊断' : '开发调试',
          state.isRealMode ? '查看代理状态、出口验证和旗帜球动效' : '仅在模拟环境中演练交互状态',
          () => showDebugPanel(context, state),
          trailing: wide ? Text(windowsKey, style: muted) : null,
        ),
        row(
          'diagnostics',
          Icons.troubleshoot_outlined,
          '智能诊断',
          '查看网络检查结果与处理建议',
          () => show(ToolDestination.diagnostics),
        ),
        const PreferenceSection('网络与访问'),
        row(
          'access',
          Icons.lan_outlined,
          '入站端口与访问控制',
          '设置代理端口和局域网访问权限',
          () => show(ToolDestination.access),
        ),
        row(
          'controller',
          Icons.dashboard_customize_outlined,
          '外部控制器与 WebUI',
          '管理控制器地址、访问凭据和网页面板',
          () => show(ToolDestination.controller),
        ),
        if (Platform.isWindows) ...[
          row(
            'uwp',
            Icons.loop_outlined,
            'UWP 回环豁免',
            '只读检查 Windows 应用的本机访问豁免',
            checking ? null : checkUwp,
            open: exemptions != null,
          ),
          if (checking) const LinearProgressIndicator(minHeight: 2),
          MeridianReveal(
            open: exemptions != null,
            builder: () => ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.fromLTRB(40, 5, 10, 10),
                child: SelectableText(exemptions ?? '', style: muted),
              ),
            ),
          ),
        ],
        const PreferenceSection('资源与扩展'),
        row(
          'geo',
          Icons.public_outlined,
          'GeoX 数据资源',
          '管理地区、域名和网络归属数据，或从本机导入',
          () => show(ToolDestination.geo),
        ),
        row(
          'workshop',
          Icons.storefront_outlined,
          'Sub-Store 订阅工坊',
          '管理订阅来源和处理流程',
          () => show(ToolDestination.workshop),
        ),
        row('plugins', Icons.extension_outlined, '插件与 MCP', '此版本暂未开放', null),
      ],
    );
  }
}
