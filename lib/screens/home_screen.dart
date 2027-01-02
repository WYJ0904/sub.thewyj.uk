import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../emoji/emoji.dart';
import '../globe/flag_globe.dart';
import '../globe/flag_globe_state_machine.dart';
import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/quick_node_drawer.dart';
import '../widgets/speed_chart.dart';

/// Task 06 首页（支持「简洁 / 专业」双模式，保留 R2 设计语言与 Task 05 旗帜球）：
/// - Windows 专业模式（默认）：完整 R2 控制台（系统代理 / TUN / 三模式 / 订阅余量进度 / 节点与测速 /
///   60s 双线实时曲线 / 详细统计 / 6 模块快捷入口）。
/// - Windows 简洁模式：保留三大核心开关与旗帜球，降低默认信息密度，高级统计与快捷入口可一键展开（零删减）。
/// - Android 简洁模式（默认）：精简低密度单手布局，独立显示完整不截断的累计上下行流量，详情按需展开。
/// - Android 专业模式：完整呈现原生 VPN 服务、网络协议摘要、订阅余量进度、60s 实时曲线、2×2 详细统计与模块直达。
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _simpleDetailsExpanded = false;

  PrototypeState get state => widget.state;

  bool _effectiveReducedMotion(BuildContext context) {
    return state.reducedMotionOverride ||
        MediaQuery.disableAnimationsOf(context);
  }

  String _currentNodeFlagCode() {
    final sm = state.globeStateMachine;
    if (state.connectionState == ProxyDemoState.offline ||
        sm.exitState == GlobeExitVerificationState.offline ||
        sm.displayedRegionCode == 'OFFLINE') {
      return 'OFFLINE';
    }
    if (sm.exitState == GlobeExitVerificationState.unknownRegion ||
        sm.displayedRegionCode == 'UNKNOWN') {
      return 'UNKNOWN';
    }
    return sm.displayedRegionCode;
  }

  String _regionTitle() {
    final sm = state.globeStateMachine;
    if (sm.coreStatus == GlobeCoreStatus.stopped) {
      final last = sm.verifiedExit?.regionCode ?? state.regionCode;
      final name = EmojiAssetStore.instance.regions.lookup(last)?.zhCn ?? last;
      return '未代理 · $name';
    }
    if (sm.exitState == GlobeExitVerificationState.offline ||
        sm.displayedRegionCode == 'OFFLINE') {
      return '无网络';
    }
    if (sm.exitState == GlobeExitVerificationState.unknownRegion ||
        sm.displayedRegionCode == 'UNKNOWN') {
      return '未知出口';
    }
    final info = EmojiAssetStore.instance.regions.lookup(sm.displayedRegionCode);
    return info?.zhCn ?? sm.displayedRegionCode;
  }

  String _regionSubtitle() {
    final sm = state.globeStateMachine;
    if (sm.coreStatus == GlobeCoreStatus.stopped) return '开关已关闭 · 本机模拟地址';
    if (sm.coreStatus == GlobeCoreStatus.starting) return '正在启动模拟核心…';
    if (sm.coreStatus == GlobeCoreStatus.error) {
      return sm.statusDetail.isNotEmpty ? sm.statusDetail : '模拟核心异常';
    }
    return switch (sm.exitState) {
      GlobeExitVerificationState.offline => '未检测到可用网络',
      GlobeExitVerificationState.unknownRegion => 'GeoIP 探测待完成',
      GlobeExitVerificationState.failed =>
        sm.statusDetail.isNotEmpty ? sm.statusDetail : '切换失败，已保持原出口',
      GlobeExitVerificationState.timedOut =>
        sm.statusDetail.isNotEmpty ? sm.statusDetail : '检测超时，已保持原出口',
      GlobeExitVerificationState.probing => '出口检测中（保持原出口）',
      GlobeExitVerificationState.idle => '尚未验证出口',
      GlobeExitVerificationState.verified =>
        sm.verifiedExit?.city ?? state.regionCode,
    };
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state.globeStateMachine,
      builder: (context, _) {
        return widget.isDesktopLayout
            ? _buildDesktop(context)
            : _buildMobile(context);
      },
    );
  }

  Widget _buildDesktop(BuildContext context) {
    final c = MeridianColors.of(context);
    final reducedMotion = _effectiveReducedMotion(context);
    final isPro = state.isProMode;
    final region = state.currentRegion;
    final sub = state.activeSubscription;

    return LayoutBuilder(
      builder: (context, constraints) {
        final globeSize = (math.min(
                  constraints.maxHeight * 0.28,
                  constraints.maxWidth * 0.20,
                ))
            .clamp(146.0, 184.0);
        final tight = constraints.maxHeight < 660;
        final stackColumns = constraints.maxWidth < 860;

        final topControls = _buildDesktopTopControls(c);

        final globeCard = Container(
          constraints: BoxConstraints(
            minHeight: stackColumns ? 0 : (tight ? 380 : (isPro ? 414 : 368)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(MeridianRadii.lg),
            border: Border.all(color: c.hairline, width: 1),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ConnectionStatusPill(state: state.connectionState),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _regionTitle(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              FlagGlobe(
                stateMachine: state.globeStateMachine,
                size: globeSize,
                reducedMotion: reducedMotion,
              ),
              const SizedBox(height: 6),
              _IpDisplayRow(
                ip: state.displayIp,
                subtitle: _regionSubtitle(),
                onCopy: () {
                  Clipboard.setData(ClipboardData(text: state.displayIp));
                  state.notifyMockAction('已复制模拟 IP：${state.displayIp}');
                },
              ),
              const SizedBox(height: 8),
              Text(
                '点击轻微摆动',
                style: TextStyle(fontSize: 11, color: c.inkMuted),
              ),
            ],
          ),
        );

        final consoleCard = Container(
          constraints: BoxConstraints(
            minHeight: stackColumns ? 0 : (tight ? 380 : (isPro ? 414 : 368)),
          ),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(MeridianRadii.lg),
            border: Border.all(color: c.hairline, width: 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 订阅配置（简洁模式精简余量细节，专业模式完整展示进度条与到期日）
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: tight ? 10 : 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SectionHeader(
                      title: '当前订阅配置',
                      trailing: InkWell(
                        onTap: () => state.setTab(NavTab.subscriptions),
                        child: Text(
                          '管理订阅 →',
                          style: TextStyle(fontSize: 11.5, color: c.accent),
                        ),
                      ),
                    ),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        Expanded(child: _SubscriptionDropdown(state: state)),
                        const SizedBox(width: 8),
                        MeridianButton(
                          label: '更新',
                          icon: Icons.sync,
                          compact: true,
                          reducedMotion: reducedMotion,
                          onPressed: () => state.notifyMockAction(
                            '已模拟更新「${sub.name}」（未请求真实服务）',
                          ),
                        ),
                      ],
                    ),
                    if (sub.totalGb > 0 && isPro) ...[
                      const SizedBox(height: 7),
                      Row(
                        children: [
                          Text(
                            '剩余 ${sub.remainingGb.toStringAsFixed(1)} GB',
                            style: monoStyle(
                              context,
                              size: 11.5,
                              weight: FontWeight.w600,
                              color: c.accent,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '已用 ${sub.usedGb.toStringAsFixed(1)} / ${sub.totalGb.toStringAsFixed(0)} GB  ·  到期 ${sub.expiresAt}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: c.inkMuted,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: sub.usageRatio,
                          minHeight: 3.5,
                          backgroundColor: c.surfaceSubtle,
                          valueColor: AlwaysStoppedAnimation(c.accent),
                        ),
                      ),
                    ] else if (sub.totalGb > 0 && !isPro) ...[
                      const SizedBox(height: 5),
                      Text(
                        '剩余 ${sub.remainingGb.toStringAsFixed(0)} GB · 到期 ${sub.expiresAt}',
                        style: TextStyle(fontSize: 11.5, color: c.inkMuted),
                      ),
                    ],
                  ],
                ),
              ),
              Divider(height: 1, color: c.hairline),

              // 当前节点与代理组 + 测速 + 切换
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: tight ? 10 : 12,
                ),
                child: Row(
                  children: [
                    MiniFlagSwatch(
                      code: _currentNodeFlagCode(),
                      width: 28,
                      height: 19,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: EmojiText(
                                  state.nodeName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  emojiSize: 15,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: c.ink,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              DelayBadge(
                                latencyMs:
                                    state.connectionState == ProxyDemoState.offline
                                        ? -1
                                        : region.baseLatencyMs,
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          EmojiText(
                            isPro
                                ? '代理组：${state.groupName}  ·  ${state.globeStateMachine.verifiedExit?.isp ?? region.isp}'
                                : '代理组：${state.groupName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            emojiSize: 12.5,
                            style: TextStyle(fontSize: 11.5, color: c.inkMuted),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    MeridianButton(
                      label: '测速',
                      icon: Icons.speed_outlined,
                      compact: true,
                      reducedMotion: reducedMotion,
                      onPressed: () =>
                          state.notifyMockAction('已模拟并发测速（尊重并发上限设置）'),
                    ),
                    const SizedBox(width: 6),
                    MeridianButton(
                      label: '选择节点',
                      icon: Icons.swap_horiz,
                      compact: true,
                      primary: true,
                      reducedMotion: reducedMotion,
                      onPressed: () => showQuickNodeSheet(context, state),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: c.hairline),

              // 实时速率（专业模式常显曲线与 4 项统计；简洁模式精简显示并支持展开）
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: tight ? 10 : 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SectionHeader(
                      title: isPro ? '实时速率（近 60 秒 · 模拟）' : '实时速率（模拟）',
                      trailing: isPro
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _LegendDot(color: c.accent, label: '下载'),
                                const SizedBox(width: 10),
                                _LegendDot(color: c.uploadLine, label: '上传'),
                              ],
                            )
                          : null,
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: _SpeedFigure(
                            label: '下载速度',
                            kb: state.currentDownKb,
                            color: c.accent,
                          ),
                        ),
                        Container(
                          width: 1,
                          height: 28,
                          color: c.hairline,
                          margin: const EdgeInsets.symmetric(horizontal: 14),
                        ),
                        Expanded(
                          child: _SpeedFigure(
                            label: '上传速度',
                            kb: state.currentUpKb,
                            color: c.uploadLine,
                          ),
                        ),
                      ],
                    ),
                    if (isPro || _simpleDetailsExpanded) ...[
                      const SizedBox(height: 6),
                      RealTimeSpeedChart(
                        downValues: state.downHistory,
                        upValues: state.upHistory,
                        height: tight ? 72 : 86,
                      ),
                    ],
                  ],
                ),
              ),
              Divider(height: 1, color: c.hairline),

              // 累计流量与运行摘要
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: isPro || _simpleDetailsExpanded
                    ? _DesktopSummaryStrip(state: state)
                    : Row(
                        children: [
                          Expanded(
                            child: TrafficTotalRow(
                              downText: formatTrafficMb(state.sessionDownMb),
                              upText: formatTrafficMb(state.sessionUpMb),
                              compact: true,
                            ),
                          ),
                          const SizedBox(width: 12),
                          MeridianButton(
                            label: _simpleDetailsExpanded
                                ? '收起详情'
                                : '高级统计与入口',
                            icon: Icons.expand_more,
                            compact: true,
                            reducedMotion: reducedMotion,
                            onPressed: () => setState(
                              () => _simpleDetailsExpanded =
                                  !_simpleDetailsExpanded,
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        );

        final quickModulesRow = _buildDesktopQuickModules(c);

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(0, constraints.maxHeight - 26),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                MeridianPageHeader(
                  title: '首页',
                  trailing: [
                    UiModeToggle(
                      value: state.uiMode,
                      onChanged: state.setUiMode,
                      compact: true,
                      reducedMotion: reducedMotion,
                    ),
                    if (isPro)
                      Text(
                        '核心：Mihomo v1.19.34（模拟占位）',
                        style: monoStyle(context, size: 11, color: c.inkMuted),
                      ),
                  ],
                ),
                const SizedBox(height: 10),

                topControls,
                const SizedBox(height: 10),

                if (stackColumns) ...[
                  globeCard,
                  const SizedBox(height: 10),
                  consoleCard,
                ] else
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 34, child: globeCard),
                        const SizedBox(width: 10),
                        Expanded(flex: 66, child: consoleCard),
                      ],
                    ),
                  ),
                const SizedBox(height: 10),

                AnimatedSize(
                  duration: reducedMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: isPro || _simpleDetailsExpanded
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            quickModulesRow,
                            if (!isPro && _simpleDetailsExpanded) ...[
                              const SizedBox(height: 8),
                              Align(
                                alignment: Alignment.centerRight,
                                child: InkWell(
                                  onTap: () => setState(
                                    () => _simpleDetailsExpanded = false,
                                  ),
                                  borderRadius:
                                      BorderRadius.circular(MeridianRadii.xs),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    child: Text(
                                      '收起高级统计与快捷入口',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: c.inkMuted,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildDesktopTopControls(MeridianColors c) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 78),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 32,
            child: _DesktopControlToggle(
              title: '系统代理',
              status: state.systemProxyEnabled
                  ? '已开启 · 127.0.0.1:7890'
                  : '已关闭 · WinINet 未改写',
              icon: Icons.public_outlined,
              value: state.systemProxyEnabled,
              accentColor: c.ok,
              onChanged: state.setSystemProxy,
              onDetail: () => state.setTab(NavTab.networkDns),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 32,
            child: _DesktopControlToggle(
              title: '虚拟网卡 TUN',
              status: state.tunEnabled
                  ? '已开启 · ${state.tunStack}'
                  : '已关闭 · 虚拟网卡未创建',
              icon: Icons.router_outlined,
              value: state.tunEnabled,
              accentColor: c.accent,
              onChanged: state.setTun,
              onDetail: () => state.setTab(NavTab.networkDns),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 36,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(MeridianRadii.md),
                border: Border.all(color: c.hairline, width: 1),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      Text(
                        '代理模式',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: c.inkMuted,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        state.outboundMode.label,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: c.accent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  OutboundSegmentControl(
                    value: state.outboundMode,
                    onChanged: state.setOutboundMode,
                    compact: true,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildDesktopQuickModules(MeridianColors c) {
    const entries = [
      (NavTab.rules, Icons.rule_outlined, '规则及规则集', '1,482 条'),
      (NavTab.connections, Icons.cable_outlined, '活跃连接', '24 条'),
      (NavTab.networkDns, Icons.dns_outlined, '网络与 DNS', 'Fake-IP'),
      (NavTab.overrides, Icons.extension_outlined, '配置覆写', '2 项启用'),
      (NavTab.logs, Icons.article_outlined, '日志与诊断', '含历史流量'),
      (NavTab.tools, Icons.build_outlined, '高级工具', '内核/诊断'),
    ];
    return Row(
      children: [
        for (final entry in entries)
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(right: entry.$1 == NavTab.tools ? 0 : 8),
              child: _QuickModuleTile(
                icon: entry.$2,
                title: entry.$3,
                meta: entry.$4,
                onTap: () => state.setTab(entry.$1),
              ),
            ),
          ),
      ],
    );
  }

  /// Android 移动端首页（简洁默认 / 专业可选；累计上下行流量彻底防截断）。
  Widget _buildMobile(BuildContext context) {
    final c = MeridianColors.of(context);
    final reducedMotion = _effectiveReducedMotion(context);
    final isPro = state.isProMode;
    final region = state.currentRegion;
    final sub = state.activeSubscription;
    final showAdvancedDetails = isPro || _simpleDetailsExpanded;

    return LayoutBuilder(
      builder: (context, constraints) {
        final globeSize = (constraints.maxWidth * 0.29).clamp(106.0, 134.0);
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MeridianPageHeader(
                title: '首页',
                trailing: [
                  UiModeToggle(
                    value: state.uiMode,
                    onChanged: state.setUiMode,
                    compact: true,
                    reducedMotion: reducedMotion,
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // 紧凑左球右文状态区（保留 Task 05 旗帜球）
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(MeridianRadii.lg),
                  border: Border.all(color: c.hairline),
                ),
                child: Row(
                  children: [
                    FlagGlobe(
                      stateMachine: state.globeStateMachine,
                      size: globeSize,
                      reducedMotion: reducedMotion,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              ConnectionStatusPill(state: state.connectionState),
                              Text(
                                _regionTitle(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.ink,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          InkWell(
                            onTap: () {
                              Clipboard.setData(
                                ClipboardData(text: state.displayIp),
                              );
                              state.notifyMockAction(
                                '已复制模拟 IP：${state.displayIp}',
                              );
                            },
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                state.displayIp,
                                style: monoStyle(
                                  context,
                                  size: 18,
                                  weight: FontWeight.w600,
                                  color: c.ink,
                                  letterSpacing: -0.3,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _regionSubtitle(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: c.inkMuted),
                          ),
                          if (isPro) ...[
                            const SizedBox(height: 5),
                            Text(
                              'Mihomo v1.19.34 · ${state.globeStateMachine.verifiedExit?.isp ?? region.isp}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: monoStyle(
                                context,
                                size: 10.5,
                                color: c.inkMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // Android 原生 VPN Service 独立控制 + 代理模式（两种模式均高频直达）
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(MeridianRadii.lg),
                  border: Border.all(color: c.hairline),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: state.androidVpnEnabled
                                ? c.okSoft
                                : c.surfaceSubtle,
                            borderRadius:
                                BorderRadius.circular(MeridianRadii.sm),
                          ),
                          child: Icon(
                            Icons.vpn_key_outlined,
                            size: 18,
                            color: state.androidVpnEnabled ? c.ok : c.inkMuted,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Android VPN 服务',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: c.ink,
                                ),
                              ),
                              Text(
                                state.androidVpnEnabled
                                    ? 'VpnService 运行中（模拟）'
                                    : '已停止 · 点击申请 VPN 权限（模拟）',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: state.androidVpnEnabled
                                      ? c.ok
                                      : c.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: state.androidVpnEnabled,
                          onChanged: state.setAndroidVpn,
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    OutboundSegmentControl(
                      value: state.outboundMode,
                      onChanged: state.setOutboundMode,
                      compact: true,
                    ),
                    if (isPro) ...[
                      const SizedBox(height: 9),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          _StatusChip(
                            label: 'Fake-IP',
                            active: true,
                            onTap: () => state.setTab(NavTab.networkDns),
                          ),
                          _StatusChip(
                            label: 'Sniffer',
                            active: true,
                            onTap: () => state.setTab(NavTab.networkDns),
                          ),
                          _StatusChip(
                            label: '私网绕过',
                            active: true,
                            onTap: () => state.setTab(NavTab.networkDns),
                          ),
                          _StatusChip(
                            label: '覆写 2',
                            active: true,
                            onTap: () => state.setTab(NavTab.overrides),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // 订阅与节点速切
              Container(
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(MeridianRadii.lg),
                  border: Border.all(color: c.hairline),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.layers_outlined,
                                size: 17,
                                color: c.inkMuted,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      sub.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        color: c.ink,
                                      ),
                                    ),
                                    Text(
                                      sub.totalGb > 0
                                          ? '剩余 ${sub.remainingGb.toStringAsFixed(0)} GB  ·  ${sub.expiresAt}'
                                          : '本地配置  ·  ${sub.nodeCount} 节点',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: c.inkMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              MeridianButton(
                                label: '切换',
                                compact: true,
                                reducedMotion: reducedMotion,
                                onPressed: () =>
                                    state.setTab(NavTab.subscriptions),
                              ),
                            ],
                          ),
                          if (isPro && sub.totalGb > 0) ...[
                            const SizedBox(height: 7),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: sub.usageRatio,
                                minHeight: 3.5,
                                backgroundColor: c.surfaceSubtle,
                                valueColor: AlwaysStoppedAnimation(c.accent),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                Text(
                                  '已用 ${sub.usedGb.toStringAsFixed(1)} / ${sub.totalGb.toStringAsFixed(0)} GB',
                                  style: monoStyle(
                                    context,
                                    size: 10.5,
                                    color: c.inkMuted,
                                  ),
                                ),
                                const Spacer(),
                                InkWell(
                                  onTap: () => state.notifyMockAction(
                                    '已模拟更新「${sub.name}」（未请求真实服务）',
                                  ),
                                  child: Text(
                                    '更新订阅',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: c.accent,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    Divider(height: 1, color: c.hairline),
                    InkWell(
                      onTap: () => showQuickNodeSheet(context, state),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            MiniFlagSwatch(
                              code: _currentNodeFlagCode(),
                              width: 24,
                              height: 16,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  EmojiText(
                                    state.nodeName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    emojiSize: 14,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: c.ink,
                                    ),
                                  ),
                                  if (isPro)
                                    EmojiText(
                                      '代理组：${state.groupName}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      emojiSize: 11.5,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: c.inkMuted,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            DelayBadge(
                              latencyMs:
                                  state.connectionState == ProxyDemoState.offline
                                      ? -1
                                      : region.baseLatencyMs,
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.chevron_right,
                              size: 16,
                              color: c.inkMuted,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (isPro) ...[
                      Divider(height: 1, color: c.hairline),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: MeridianButton(
                                label: '测速',
                                icon: Icons.speed_outlined,
                                compact: true,
                                expand: true,
                                reducedMotion: reducedMotion,
                                onPressed: () =>
                                    state.notifyMockAction('已模拟并发测速'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: MeridianButton(
                                label: '切换节点',
                                icon: Icons.swap_horiz,
                                primary: true,
                                compact: true,
                                expand: true,
                                reducedMotion: reducedMotion,
                                onPressed: () =>
                                    showQuickNodeSheet(context, state),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // 实时速率与累计上下行流量（彻底修复窄屏文字截断！）
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(MeridianRadii.lg),
                  border: Border.all(color: c.hairline),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _SpeedFigure(
                            label: '下载速度',
                            kb: state.currentDownKb,
                            color: c.accent,
                          ),
                        ),
                        Container(
                          width: 1,
                          height: 28,
                          color: c.hairline,
                          margin: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        Expanded(
                          child: _SpeedFigure(
                            label: '上传速度',
                            kb: state.currentUpKb,
                            color: c.uploadLine,
                          ),
                        ),
                      ],
                    ),
                    AnimatedSize(
                      duration: reducedMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      child: showAdvancedDetails
                          ? Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: RealTimeSpeedChart(
                                downValues: state.downHistory,
                                upValues: state.upHistory,
                                height: 70,
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    const SizedBox(height: 9),
                    Divider(height: 1, color: c.hairline),
                    const SizedBox(height: 9),
                    // 独立整行展示累计下载 / 累计上传，杜绝 `463.3 MB/70.1 ...` 截断
                    TrafficTotalRow(
                      downText: formatTrafficMb(state.sessionDownMb),
                      upText: formatTrafficMb(state.sessionUpMb),
                    ),
                    if (showAdvancedDetails) ...[
                      const SizedBox(height: 9),
                      Divider(height: 1, color: c.hairline),
                      const SizedBox(height: 9),
                      Row(
                        children: [
                          Expanded(
                            child: _InlineStat(
                              label: '活跃连接',
                              value: '24 条',
                              onTap: () => state.setTab(NavTab.connections),
                            ),
                          ),
                          Expanded(
                            child: _InlineStat(
                              label: '内核内存',
                              value: '31.5 MB',
                              onTap: () => state.setTab(NavTab.logs),
                            ),
                          ),
                          Expanded(
                            child: _InlineStat(
                              label: '当前规则',
                              value: '1,482 条',
                              onTap: () => state.setTab(NavTab.rules),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // 简洁模式提供一键展开详细统计与快捷入口；专业模式默认直接展示
              if (!isPro)
                InkWell(
                  onTap: () => setState(
                    () => _simpleDetailsExpanded = !_simpleDetailsExpanded,
                  ),
                  borderRadius: BorderRadius.circular(MeridianRadii.md),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(MeridianRadii.md),
                      border: Border.all(color: c.hairline),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.analytics_outlined,
                          size: 16,
                          color: c.inkMuted,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _simpleDetailsExpanded
                                ? '收起详细曲线与快捷入口'
                                : '展开详细统计与快捷入口（零功能删减）',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, color: c.inkBody),
                          ),
                        ),
                        Icon(
                          _simpleDetailsExpanded
                              ? Icons.expand_less
                              : Icons.expand_more,
                          size: 18,
                          color: c.inkMuted,
                        ),
                      ],
                    ),
                  ),
                ),

              AnimatedSize(
                duration: reducedMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                child: showAdvancedDetails
                    ? Padding(
                        padding: EdgeInsets.only(top: isPro ? 0 : 8),
                        child: Row(
                          children: [
                            for (final item in const [
                              (NavTab.rules, Icons.rule_outlined, '规则'),
                              (NavTab.networkDns, Icons.dns_outlined, 'DNS'),
                              (NavTab.overrides, Icons.extension_outlined, '覆写'),
                              (NavTab.logs, Icons.article_outlined, '日志'),
                              (NavTab.tools, Icons.build_outlined, '工具'),
                            ])
                              Expanded(
                                child: Padding(
                                  padding: EdgeInsets.only(
                                    right: item.$1 == NavTab.tools ? 0 : 6,
                                  ),
                                  child: InkWell(
                                    onTap: () => state.setTab(item.$1),
                                    borderRadius:
                                        BorderRadius.circular(MeridianRadii.sm),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: c.surface,
                                        borderRadius: BorderRadius.circular(
                                          MeridianRadii.sm,
                                        ),
                                        border: Border.all(color: c.hairline),
                                      ),
                                      child: Column(
                                        children: [
                                          Icon(
                                            item.$2,
                                            size: 17,
                                            color: c.inkBody,
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            item.$3,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: c.inkMuted,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DesktopSummaryStrip extends StatelessWidget {
  const _DesktopSummaryStrip({required this.state});
  final PrototypeState state;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          flex: 2,
          child: TrafficTotalRow(
            downText: formatTrafficMb(state.sessionDownMb),
            upText: formatTrafficMb(state.sessionUpMb),
            compact: true,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _InlineStat(
            label: '活跃连接',
            value: '24 条',
            onTap: () => state.setTab(NavTab.connections),
          ),
        ),
        Expanded(
          child: _InlineStat(
            label: '内核内存',
            value: '31.5 MB',
            onTap: () => state.setTab(NavTab.logs),
          ),
        ),
        Expanded(
          child: _InlineStat(
            label: '当前规则',
            value: '1,482 条',
            onTap: () => state.setTab(NavTab.rules),
          ),
        ),
      ],
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(MeridianRadii.xs),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: active ? c.surfaceSubtle : c.surface,
          borderRadius: BorderRadius.circular(MeridianRadii.xs),
          border: Border.all(color: c.hairline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 5,
              height: 5,
              decoration: BoxDecoration(
                color: active ? c.ok : c.offline,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: monoStyle(context, size: 10.5, color: c.inkBody),
            ),
          ],
        ),
      ),
    );
  }
}

class _DesktopControlToggle extends StatelessWidget {
  const _DesktopControlToggle({
    required this.title,
    required this.status,
    required this.icon,
    required this.value,
    required this.accentColor,
    required this.onChanged,
    required this.onDetail,
  });

  final String title;
  final String status;
  final IconData icon;
  final bool value;
  final Color accentColor;
  final ValueChanged<bool> onChanged;
  final VoidCallback onDetail;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(MeridianRadii.md),
        border: Border.all(
          color: value ? accentColor.withValues(alpha: 0.45) : c.hairline,
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: value
                  ? accentColor.withValues(alpha: 0.12)
                  : c.surfaceSubtle,
              borderRadius: BorderRadius.circular(MeridianRadii.sm),
            ),
            child: Icon(icon, size: 18, color: value ? accentColor : c.inkMuted),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: InkWell(
              onTap: onDetail,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: c.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: value ? accentColor : c.offline,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: value ? accentColor : c.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _SubscriptionDropdown extends StatelessWidget {
  const _SubscriptionDropdown({required this.state});
  final PrototypeState state;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 34),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: c.surfaceSubtle,
        borderRadius: BorderRadius.circular(MeridianRadii.sm),
        border: Border.all(color: c.hairline),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: state.activeSubscriptionIndex,
          isExpanded: true,
          dropdownColor: c.surface,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: c.ink,
          ),
          items: [
            for (final (idx, sub) in kMockSubscriptions.indexed)
              DropdownMenuItem<int>(
                value: idx,
                child: Text(
                  '${sub.name}（${sub.nodeCount} 节点）',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (idx) {
            if (idx != null) state.setActiveSubscription(idx);
          },
        ),
      ),
    );
  }
}

class _QuickModuleTile extends StatelessWidget {
  const _QuickModuleTile({
    required this.icon,
    required this.title,
    required this.meta,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String meta;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(MeridianRadii.md),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(MeridianRadii.md),
          border: Border.all(color: c.hairline),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: c.inkMuted),
            const SizedBox(width: 7),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: c.inkMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IpDisplayRow extends StatelessWidget {
  const _IpDisplayRow({
    required this.ip,
    required this.subtitle,
    required this.onCopy,
  });

  final String ip;
  final String subtitle;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Column(
      children: [
        InkWell(
          onTap: onCopy,
          borderRadius: BorderRadius.circular(MeridianRadii.xs),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  ip,
                  style: monoStyle(
                    context,
                    size: 18,
                    weight: FontWeight.w600,
                    color: c.ink,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(width: 5),
                Icon(Icons.copy_outlined, size: 13, color: c.inkMuted),
              ],
            ),
          ),
        ),
        const SizedBox(height: 1),
        Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, color: c.inkMuted),
        ),
      ],
    );
  }
}

class _SpeedFigure extends StatelessWidget {
  const _SpeedFigure({
    required this.label,
    required this.kb,
    required this.color,
  });

  final String label;
  final double kb;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: c.inkMuted),
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                formatSpeedNumber(kb),
                style: monoStyle(
                  context,
                  size: 18,
                  weight: FontWeight.w600,
                  color: c.ink,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                formatSpeedUnit(kb),
                style: monoStyle(context, size: 11, color: c.inkMuted),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _InlineStat extends StatelessWidget {
  const _InlineStat({
    required this.label,
    required this.value,
    this.onTap,
  });

  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final child = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, color: c.inkMuted),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            style: monoStyle(
              context,
              size: 12.5,
              weight: FontWeight.w600,
              color: onTap != null ? c.accent : c.ink,
            ),
          ),
        ),
      ],
    );
    return onTap != null ? InkWell(onTap: onTap, child: child) : child;
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 2.5, color: color),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(fontSize: 11, color: c.inkMuted)),
      ],
    );
  }
}
