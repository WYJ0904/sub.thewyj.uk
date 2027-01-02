import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'node_actions.dart';
import '../widgets/context_help.dart';
import '../core/backend_state.dart';
import '../core/core_session_controller.dart';
import '../core/mihomo_models.dart';
import '../core/ui_terminology.dart';
import '../core/subscription_models.dart' show formatTrafficBytes;
import '../core/traffic_telemetry.dart';
import '../emoji/emoji.dart';
import '../globe/flag_globe.dart';
import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../task13/bridge.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart' show DelayBadge;
import '../widgets/home_controls.dart';
import '../widgets/ui_slice.dart';
import '../widgets/node_flag.dart';
import '../widgets/meridian_logo.dart';
import '../widgets/speed_chart.dart';
import '../widgets/network_access_actions.dart';
export '../widgets/network_access_actions.dart' show needsTunConsent;

/// Service availability, OS ownership and verified egress are separate facts.
({String title, String note, bool active, bool warning, bool explanatory})
describeHome(
  BackendStateSnapshot s, {
  required bool android,
  bool simple = false,
}) {
  final owned = android
      ? s.androidVpnRunning
      : (s.systemProxy.enabled && s.systemProxy.appliedByMeridian) ||
            (s.tun.enabled && s.tun.adapterUp);
  final direct = s.outboundMode == MihomoMode.direct;
  final routed = owned && s.coreRunning && !direct;
  final failed = const {
    'failed',
    'timeout',
    'offline',
    'unknownRegion',
  }.contains(s.exit.verificationState);
  final apply = s.profileApplyState;
  final applying = apply.status == ProfileApplyStatus.applying;
  final applyFailed =
      apply.status == ProfileApplyStatus.failed ||
      apply.resultsByProfile[apply.selectedProfileId]?.status ==
          ProfileApplyStatus.failed;
  final pendingProfile = applying || applyFailed || apply.hasPendingMismatch;
  if (pendingProfile) {
    final previous = s.coreRunning && apply.appliedProfileId != null;
    return (
      title: applying
          ? '正在应用配置'
          : applyFailed
          ? '配置应用失败'
          : '配置尚未生效',
      note: previous ? '当前仍使用原配置，详情见订阅管理。' : '请在订阅管理中查看配置状态。',
      active: false,
      explanatory: false,
      warning: !applying,
    );
  }
  final modeFailed =
      s.operation.kind == BackendOperationKind.switchMode &&
      s.operation.isFailed;
  final title = modeFailed && s.coreRunning
      ? '代理模式未确认'
      : s.coreLifecycle == CoreLifecycleStatus.starting
      ? '正在启动'
      : s.coreLifecycle == CoreLifecycleStatus.stopping
      ? '正在停止'
      : s.coreLifecycle == CoreLifecycleStatus.error
      ? '服务异常'
      : !s.coreRunning
      ? '未启用代理'
      : direct
      ? UiTerminology.directTitle(simple: simple)
      : !owned
      ? '服务已启动'
      : failed
      ? '出口未确认'
      : !s.exit.isVerified
      ? '正在验证出口'
      : s.outboundMode == MihomoMode.rule
      ? '按规则代理'
      : '全局代理已开启';
  final note = s.coreLifecycle == CoreLifecycleStatus.error
      ? (simple
            ? '请检查订阅或配置，详情见智能诊断。'
            : '请检查订阅或配置，详情见日志与诊断。')
      : s.operation.isFailed &&
            s.operation.kind == BackendOperationKind.switchMode
      ? '模式切换失败，请核对服务状态。'
      : !s.coreRunning
      ? android
            ? (simple
                  ? '添加订阅后开启开关即可连接。'
                  : '开启 VPN 即可启动代理服务。')
            : (simple
                  ? '添加订阅后开启应用网络管理或接管设备网络即可连接。'
                  : '开启系统代理或 TUN 时会自动启动服务。')
      : direct
      ? UiTerminology.directHelp
      : !owned
      ? android
            ? (simple ? '尚未开启接管。' : 'VPN 未开启。')
            : 'Meridian 尚未接管系统流量。'
      : failed
      ? '无法验证当前出口，请重试。'
      : s.outboundMode == MihomoMode.rule
      ? '根据规则选择代理或直连。'
      : '';
  return (
    title: title,
    note: note,
    explanatory:
        !modeFailed &&
        s.coreLifecycle != CoreLifecycleStatus.error &&
        (!s.coreRunning ||
            direct ||
            (owned && !failed && s.outboundMode == MihomoMode.rule)),
    active: routed && s.exit.isVerified && !modeFailed,
    warning:
        failed || modeFailed || s.coreLifecycle == CoreLifecycleStatus.error,
  );
}

class RealHomeScreen extends StatefulWidget {
  const RealHomeScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<RealHomeScreen> createState() => _RealHomeScreenState();
}

class _RealHomeScreenState extends State<RealHomeScreen>
    with NetworkAccessActions<RealHomeScreen> {
  bool expanded = false;
  PrototypeState get state => widget.state;
  @override
  CoreSessionController get core => state.coreSession!;
  bool get android =>
      Platform.isAndroid || defaultTargetPlatform == TargetPlatform.android;
  @override
  bool accessReduced(BuildContext context) =>
      state.reducedMotionOverride || MediaQuery.disableAnimationsOf(context);

  Future<void> service() => perform('service', () async {
    final data = core.backendState;
    if (data.coreRunning) {
      if (data.systemProxy.appliedByMeridian ||
          data.tun.enabled ||
          data.androidVpnRunning) {
        message('请先关闭 Meridian 的系统代理、TUN 或 VPN，再停止服务。');
        return;
      }
      await core.stopCore();
    } else if (!await core.startCore()) {
      message('服务启动失败，请检查订阅或配置。');
    }
  });

  @override
  Widget build(BuildContext context) => UiSlice(
    listenable: Listenable.merge([core, state]),
    select: () => (
      core.backendState.contractVersion,
      state.isProMode,
      state.motionPreference,
      state.themeMode,
    ),
    builder: (context, _) {
      final s = core.backendState;
      if (s.contractVersion != 1) {
        return const Center(child: Text('当前服务版本与首页不兼容，请更新 Meridian。'));
      }
      final c = MeridianColors.of(context);
      return LayoutBuilder(
        builder: (context, box) {
          final wide =
              box.maxWidth >= 688 &&
              MediaQuery.textScalerOf(context).scale(14) < 21;
          final inset = wide ? (box.maxWidth >= 950 ? 56.0 : 32.0) : 20.0;
          final ballSize = wide
              ? math
                    .min(box.maxWidth * .34, box.maxHeight * .405)
                    .clamp(210.0, 338.0)
              : (box.maxHeight * .255).clamp(140.0, 222.0);
          final globe = UiSlice(
            listenable: core,
            select: () {
              final v = core.backendState;
              return (
                accessBusy(v),
                core.maskIp,
                core.isPlatformUnimplemented,
                v.exit.countryCode,
                v.exit.displayIp,
                v.exit.verificationState,
                v.exit.isVerified,
              );
            },
            builder: (ctx, _) {
              final v = core.backendState;
              return exitView(c, v, ballSize, accessBusy(v));
            },
          );
          final status = UiSlice(
            listenable: core,
            select: () {
              final v = core.backendState;
              final group = v.groups
                  .where((g) => g.name == v.selectedGroupName)
                  .firstOrNull;
              final selected = group?.nodes
                  .where((n) => n.isSelected)
                  .singleOrNull;
              return (
                describeHome(v, android: android, simple: state.isSimpleMode),
                state.isSimpleMode,
                v.coreRunning,
                accessBusy(v),
                v.outboundMode,
                v.selectedGroupName,
                v.selectedNodeName,
                v.nodeDelays[v.selectedNodeName],
                v.activeSubscription?.id,
                selected?.nodeId,
                selected?.name,
                selected?.verifiedExit?.nodeId,
                selected?.verifiedExit?.countryCode,
                v.groups.any((g) => !g.hidden || g.name == v.selectedGroupName),
              );
            },
            builder: (ctx, _) {
              final v = core.backendState;
              return RepaintBoundary(child: summary(c, v, accessBusy(v), wide));
            },
          );
          final controls = UiSlice(
            listenable: core,
            select: () {
              final v = core.backendState, p = v.systemProxy, t = v.tun;
              return (
                accessBusy(v),
                v.outboundMode,
                p.appliedByMeridian,
                p.enabled,
                p.hasPendingRecovery,
                p.supported,
                t.enabled,
                t.adapterUp,
                t.supported,
                t.busy,
                t.elevationPending,
                t.requiresElevation,
                needsTunConsent(v),
                v.androidVpnRunning,
                v.androidVpnStateLabel,
              );
            },
            builder: (ctx, _) {
              final v = core.backendState;
              resumeTakeoverIfNeeded(v);
              return RepaintBoundary(child: access(c, v, accessBusy(v)));
            },
          );
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1180),
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(inset, wide ? 20 : 6, inset, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    UiSlice(
                      listenable: core,
                      select: () => (
                        core.backendState.coreRunning,
                        accessBusy(core.backendState),
                      ),
                      builder: (ctx, _) {
                        final v = core.backendState;
                        return header(c, v, wide, accessBusy(v));
                      },
                    ),
                    if (wide) ...[
                      SizedBox(height: (box.maxHeight * .06).clamp(20, 60)),
                      Row(
                        children: [
                          Expanded(
                            flex: 10,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                status,
                                const SizedBox(height: 32),
                                controls,
                              ],
                            ),
                          ),
                          const SizedBox(width: 40),
                          Expanded(flex: 11, child: globe),
                        ],
                      ),
                      SizedBox(height: (box.maxHeight * .065).clamp(24, 64)),
                    ] else ...[
                      const SizedBox(height: 8),
                      status,
                      const SizedBox(height: 8),
                      globe,
                      const SizedBox(height: 12),
                      controls,
                      const SizedBox(height: 16),
                    ],
                    const Divider(),
                    SizedBox(height: wide ? 28 : 16),
                    UiSlice(
                      listenable: Listenable.merge([
                        core,
                        core.telemetry,
                        state,
                        if (state.profileManager != null) state.profileManager!,
                      ]),
                      select: () {
                        final t = core.telemetry;
                        final rate = t.currentTraffic;
                        final exit = core.stateMachine.verifiedExit;
                        return (
                          rate.up,
                          rate.down,
                          t.sessionUpBytes,
                          t.sessionDownBytes,
                          t.activeConnectionCount,
                          t.chartVersion,
                          state.profileManager?.activeProfile?.userinfo.remainingBytes,
                          state.profileManager?.activeProfile?.id,
                          hubs[state]?.prefs['unit'],
                          core.backend.isRunning,
                          core.selectedGroupName,
                          exit?.regionCode,
                          exit?.displayIp,
                          exit != null,
                          core.mode,
                        );
                      },
                      builder: (context, _) => RepaintBoundary(
                        child: traffic(c, core.backendState, wide),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );

  Widget header(
    MeridianColors c,
    BackendStateSnapshot s,
    bool wide,
    bool busy,
  ) {
    final reduced = accessReduced(context);
    return Row(
      children: [
        if (!widget.isDesktopLayout) ...[
          const MeridianLogo(size: 26),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Text(
            widget.isDesktopLayout ? '首页' : 'Meridian',
            style: TextStyle(
              fontSize: wide ? 20 : 18,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
        ),
        HomeAction(
          c.isDark ? '切换至浅色' : '切换至深色',
          c.isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
          () => state.setThemeMode(c.isDark ? ThemeMode.light : ThemeMode.dark),
        ),
        PopupMenuButton<String>(
          tooltip: '首页选项',
          icon: Icon(Icons.more_horiz, color: c.inkBody),
          color: c.surface,
          elevation: 2,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          popUpAnimationStyle: reduced
              ? AnimationStyle.noAnimation
              : const AnimationStyle(
                  duration: MeridianMotion.layout,
                  reverseDuration: MeridianMotion.feedback,
                  curve: MeridianMotion.curve,
                ),
          onSelected: (key) {
            switch (key) {
              case 'service':
                service();
              case 'config':
                _showLoadConfigDialog(context);
              case 'theme':
                state.setThemeMode(ThemeMode.system);
              case 'density':
                state.toggleUiMode();
              case 'motion':
                state.setReducedMotion(!state.reducedMotionOverride);
              case 'details':
                setState(() => expanded = !expanded);
              case 'network':
                state.setTab(NavTab.networkDns);
              case 'logs':
                state.setTab(NavTab.logs);
            }
          },
          itemBuilder: (ctx) => [
            if (android || s.coreRunning)
              PopupMenuItem(
                value: 'service',
                enabled: !busy && !core.isPlatformUnimplemented,
                child: Text(s.coreRunning ? '停止代理服务' : '启动代理服务'),
              ),
            PopupMenuItem(
              value: 'config',
              enabled: !busy && !core.isPlatformUnimplemented,
              child: const Text('加载本地配置'),
            ),
            PopupMenuItem(
              value: 'details',
              child: Text(expanded ? '收起详细信息' : '显示详细信息'),
            ),
            PopupMenuItem(
              value: 'network',
              child: Text(UiTerminology.networkTitle(simple: state.isSimpleMode)),
            ),
            PopupMenuItem(
              value: 'logs',
              child: Text(UiTerminology.logsTitle(simple: state.isSimpleMode)),
            ),
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'density',
              child: Text(state.isProMode ? '切换至简洁模式' : '切换至专业模式'),
            ),
            CheckedPopupMenuItem(
              value: 'theme',
              checked: state.themeMode == ThemeMode.system,
              child: const Text('外观跟随系统'),
            ),
            CheckedPopupMenuItem(
              value: 'motion',
              checked: state.reducedMotionOverride,
              child: const Text('减少动态效果'),
            ),
          ],
        ),
      ],
    );
  }

  Widget summary(
    MeridianColors c,
    BackendStateSnapshot s,
    bool busy,
    bool wide,
  ) {
    final simple = state.isSimpleMode;
    final info = describeHome(s, android: android, simple: simple);
    final isHelp = info.explanatory && !s.coreRunning;
    final needsFirstSub =
        simple &&
        !s.coreRunning &&
        s.activeSubscription == null &&
        !s.groups.any((g) => !g.hidden);
    final delay = s.nodeDelays[s.selectedNodeName];
    final currentGroup = s.groups
        .where((g) => g.name == s.selectedGroupName)
        .firstOrNull;
    // The membership comes from the selected group snapshot. An in-flight
    // choice cannot borrow the previous member's verified flag.
    final selected = currentGroup?.nodes
        .where((node) => node.isSelected)
        .singleOrNull;
    final flag = selected != null && selected.name == s.selectedNodeName
        ? NodeFlagInfo.fromNode(selected)
        : NodeFlagInfo.fromName(s.selectedNodeName);
    final isDirectSelection =
        s.outboundMode == MihomoMode.direct ||
        s.selectedNodeName.trim().toUpperCase() == 'DIRECT';
    final displayNodeLabel = isDirectSelection
        ? (simple ? UiTerminology.directTitle(simple: true) : '直连（DIRECT）')
        : flag.displayName(s.selectedNodeName);
    final showStart =
        !android && !s.coreRunning && !core.isPlatformUnimplemented;
    final canPick =
        s.coreRunning &&
        s.groups.any(
          (g) =>
              !g.hidden ||
              g.name == s.selectedGroupName ||
              (s.outboundMode == MihomoMode.global && g.name == 'GLOBAL'),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            AnimatedContainer(
              duration: MeridianMotion.duration(context),
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: info.active
                    ? c.ok
                    : info.warning
                    ? c.warn
                    : c.inkDisabled,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: HelpLabel(
                info.title,
                isHelp ? info.note : '',
                style: TextStyle(
                  fontSize: wide ? 32 : 24,
                  letterSpacing: -.6,
                  height: 1.24,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
            ),
            if (showStart && !needsFirstSub)
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: busy ? null : service,
                child: Text(pending == 'service' ? '启动中…' : '启动服务'),
              ),
          ],
        ),
        if (!info.explanatory && info.note.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(info.note, style: TextStyle(fontSize: 13, color: c.inkMuted)),
        ],
        if (needsFirstSub) ...[
          const SizedBox(height: 12),
          Text(
            '粘贴订阅链接即可开始使用，无需配置参数。',
            style: TextStyle(fontSize: 13, color: c.inkMuted, height: 1.4),
          ),
        ],
        SizedBox(height: wide ? 24 : 8),
        if (needsFirstSub)
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                key: const ValueKey('home-quick-add-sub'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: busy ? null : () => state.setTab(NavTab.subscriptions),
                icon: const Icon(Icons.add, size: 18),
                label: Text(UiTerminology.addSubscription(simple: true)),
              ),
              if (showStart)
                TextButton(
                  onPressed: busy ? null : () => state.setTab(NavTab.subscriptions),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    foregroundColor: c.inkBody,
                  ),
                  child: const Text('导入本地配置'),
                ),
            ],
          )
        else
        Row(
          children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: busy
                    ? null
                    : () => canPick
                          ? _showRealNodePicker(context)
                          : state.setTab(NavTab.subscriptions),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      if (s.coreRunning &&
                          s.selectedNodeName.isNotEmpty &&
                          !isDirectSelection)
                        NodeFlag(info: flag, width: 20)
                      else
                        Icon(
                          isDirectSelection
                              ? Icons.near_me_outlined
                              : Icons.hub_outlined,
                          color: c.inkMuted,
                          size: 20,
                        ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              s.outboundMode == MihomoMode.global
                                  ? '当前节点（全局 · GLOBAL）'
                                  : '当前节点',
                              style: TextStyle(fontSize: 12, color: c.inkMuted),
                            ),
                            const SizedBox(height: 3),
                            EmojiText(
                              s.coreRunning && s.selectedNodeName.isNotEmpty
                                  ? displayNodeLabel
                                  : !s.coreRunning &&
                                        s.activeSubscription != null
                                  ? '启动后加载节点'
                                  : canPick
                                  ? '选择节点'
                                  : '添加订阅或配置',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        canPick ? Icons.unfold_more : Icons.chevron_right,
                        size: 18,
                        color: c.inkMuted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (canPick && s.selectedNodeName.isNotEmpty && !isDirectSelection)
              TextButton.icon(
                onPressed: busy || delay?.state == ProxyDelayState.testing
                    ? null
                    : () => core.testSingleDelay(
                        s.selectedNodeName,
                        evaluateAutoFailover: true,
                      ),
                icon: const Icon(Icons.speed, size: 17),
                label: delay?.isAvailable == true
                    ? DelayBadge(latencyMs: delay!.delayMs ?? 0)
                    : Text(
                        delay?.state == ProxyDelayState.testing
                            ? '测速中'
                            : delay?.state == ProxyDelayState.timeout
                            ? '超时'
                            : delay?.state == ProxyDelayState.failed
                            ? '失败'
                            : '测速',
                      ),
              ),
          ],
        ),
      ],
    );
  }

  Widget access(MeridianColors c, BackendStateSnapshot s, bool busy) {
    final sp = s.systemProxy;
    final t = s.tun;
    final simple = state.isSimpleMode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RouteModeControl(
          value: s.outboundMode,
          simple: simple,
          onChange: busy
              ? null
              : (mode) {
                  if (mode != s.outboundMode) {
                    perform('mode', () async {
                      if (!await core.setOutboundMode(mode)) {
                        message(
                          simple
                              ? '模式切换失败，请查看智能诊断。'
                              : '模式切换失败，请查看日志与诊断。',
                        );
                      }
                    });
                  }
                },
        ),
        const SizedBox(height: 12),
        if (android)
          AccessRow(
            label: simple ? '接管设备网络' : 'Android VPN',
            icon: Icons.vpn_key_outlined,
            value: s.androidVpnRunning,
            help: simple ? UiTerminology.androidVpnHelp : '',
            detail: s.androidVpnRunning
                ? '已开启'
                : core.isPlatformUnimplemented
                ? '当前设备不可用'
                : switch (s.androidVpnStateLabel) {
                    'starting' => '正在建立连接',
                    'stopping' => '正在断开连接',
                    'error' => simple
                        ? '尚未完成系统授权，点击重试'
                        : 'VPN 未能启动，请检查授权',
                    _ => simple ? '开启后自动接管设备联网' : '通过 VPN 接管设备流量',
                  },
            pending:
                pending == 'vpn' ||
                const {'starting', 'stopping'}.contains(s.androidVpnStateLabel),
            onTap: busy || core.isPlatformUnimplemented ? null : vpn,
          )
        else ...[
          AccessRow(
            label: UiTerminology.systemProxy(simple: simple),
            icon: Icons.language,
            value: sp.enabled && sp.appliedByMeridian,
            help: simple ? UiTerminology.systemProxyHelp : '',
            detail: sp.enabled && !sp.appliedByMeridian
                ? '已开启，由其他应用管理'
                : sp.hasPendingRecovery
                ? '有待恢复的代理设置'
                : !sp.supported
                ? '当前平台不可用'
                : '',
            pending: pending == 'proxy',
            onTap: busy || !sp.supported ? null : systemProxy,
          ),
          const Divider(),
          AccessRow(
            label: UiTerminology.tun(simple: simple),
            icon: Icons.router_outlined,
            value: t.enabled,
            help: simple ? UiTerminology.tunHelp : '',
            detail: t.elevationPending
                ? '正在等待管理员授权'
                : t.enabled && !t.adapterUp
                ? '正在确认网卡状态'
                : !t.supported
                ? '当前平台不可用'
                : !t.enabled && t.requiresElevation
                ? '开启时将请求管理员权限'
                : '',
            pending: t.busy || (pending == 'tun' && !needsTunConsent(s)),
            onTap: busy || !t.supported ? null : tun,
          ),
        ],
      ],
    );
  }

  Widget exitView(
    MeridianColors c,
    BackendStateSnapshot s,
    double size,
    bool busy,
  ) {
    final code = s.exit.countryCode;
    final region = EmojiAssetStore.instance.regions.lookup(code)?.zhCn;
    final verifying = s.exit.verificationState == 'probing';
    final ip = s.exit.displayIp;
    final showIp =
        ip.isNotEmpty &&
        (s.exit.isVerified || s.exit.verificationState == 'unknownRegion');
    final title = s.exit.isVerified && region != null
        ? '出口 · $region'
        : switch (s.exit.verificationState) {
            'offline' => '网络离线',
            'timeout' => '出口检测超时',
            'failed' => '出口验证失败',
            'probing' => '正在验证出口',
            'starting' => '服务启动中',
            'unknownRegion' => '出口地区未知',
            'notImplemented' => '当前设备不支持出口验证',
            _ => '出口待验证',
          };
    return Column(
      children: [
        RepaintBoundary(
          child: FlagGlobe(
            stateMachine: state.globeStateMachine,
            size: size,
            motionOff: state.motionPreference.isOff,
            reducedMotion: accessReduced(context),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: c.ink,
          ),
          textAlign: TextAlign.center,
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (showIp) ...[
              Flexible(
                child: Tooltip(
                  message: '复制当前显示的 IP',
                  child: TextButton(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: ip));
                      message('已复制当前显示的 IP');
                    },
                    child: Text(
                      ip,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.inkMuted,
                        fontSize: 14,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
              HomeAction(
                core.maskIp ? '显示完整 IP' : '隐藏完整 IP',
                core.maskIp
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                () => core.setMaskIp(!core.maskIp),
              ),
            ] else if (!verifying &&
                !s.exit.isVerified &&
                region != null &&
                code != 'UNKNOWN' &&
                code != 'OFFLINE')
              Flexible(
                child: Text(
                  '上次验证 · $region',
                  style: TextStyle(color: c.inkMuted),
                ),
              ),
            HomeAction(
              '重新验证出口',
              Icons.refresh,
              busy || verifying || core.isPlatformUnimplemented
                  ? null
                  : () => perform('refresh', () async {
                      await core.verifyExit();
                    }),
            ),
          ],
        ),
      ],
    );
  }

  Widget traffic(MeridianColors c, BackendStateSnapshot s, bool wide) {
    final tm = core.telemetry;
    final active = s.profileApplyState.hasPendingMismatch
        ? state.profileManager?.getProfileById(s.appliedProfileId!)
        : null;
    final quota = s.profileApplyState.hasPendingMismatch
        ? active?.userinfo.remainingBytes
        : s.activeSubscription?.remainingBytes;
    final remaining = quota;
    final hasSubscription = s.profileApplyState.hasPendingMismatch
        ? active != null
        : s.activeSubscription != null;
    final bits = hubs[state]?.prefs['unit'] == 'bit/s';
    String speed(int bytesPerSecond) => s.coreRunning
        ? bits
              ? formatRateBps(bytesPerSecond * 8.0).replaceAll('B/s', 'bit/s')
              : formatRateBps(bytesPerSecond.toDouble())
        : '—';
    Widget stat(IconData icon, String label, String value, Color color) =>
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 16, color: color),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      style: TextStyle(color: c.inkMuted, fontSize: 13),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: TextStyle(
                    fontSize: wide ? 25 : 17,
                    color: c.ink,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            stat(
              Icons.south_rounded,
              '下载',
              speed(s.traffic.downloadBytesPerSec),
              c.accent,
            ),
            const SizedBox(width: 8),
            stat(
              Icons.north_rounded,
              '上传',
              speed(s.traffic.uploadBytesPerSec),
              c.uploadLine,
            ),
            const SizedBox(width: 8),
            stat(
              Icons.data_usage,
              '本次流量',
              formatBytes(
                s.traffic.totalDownloadBytes + s.traffic.totalUploadBytes,
              ),
              c.inkMuted,
            ),
          ],
        ),
        if (s.coreRunning && (state.isProMode || expanded)) ...[
          const SizedBox(height: 12),
          RepaintBoundary(
            child: RealTimeSpeedChart(
              downValues: tm.downHistoryKb,
              upValues: tm.upHistoryKb,
              height: wide ? 84 : 64,
              version: tm.chartVersion,
            ),
          ),
        ],
        if (hasSubscription || s.coreRunning || expanded) ...[
          const SizedBox(height: 14),
          Wrap(
            spacing: 24,
            runSpacing: 8,
            children:
                [
                      if (hasSubscription)
                        Text(
                          '订阅剩余  ${remaining == null ? '未知' : formatTrafficBytes(remaining)}',
                        ),
                      if (state.isProMode || expanded) ...[
                        Text(
                          '累计下载  ${formatBytes(s.traffic.totalDownloadBytes)}',
                        ),
                        Text(
                          '累计上传  ${formatBytes(s.traffic.totalUploadBytes)}',
                        ),
                        if (s.coreRunning)
                          Text('活跃连接  ${tm.activeConnectionCount}'),
                      ],
                    ]
                    .map(
                      (w) => DefaultTextStyle(
                        style: TextStyle(color: c.inkMuted, fontSize: 13),
                        child: w,
                      ),
                    )
                    .toList(),
          ),
        ],
        if (expanded) ...[
          const SizedBox(height: 16),
          SelectableText(
            [
              if (s.exit.isVerified)
                s.coreRunning ? '当前验证出口 · ${s.outboundMode.label}模式' : '当前网络出口',
              if (s.selectedGroupName.isNotEmpty) '代理组  ${s.selectedGroupName}',
              if (s.exit.sourceHost.isNotEmpty) '验证来源  ${s.exit.sourceHost}',
              '服务  ${s.coreLifecycle.label}',
            ].join('\n'),
            style: TextStyle(color: c.inkMuted, fontSize: 13, height: 1.7),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => state.setTab(NavTab.logs),
              child: Text(
                state.isSimpleMode ? '查看智能诊断' : '查看日志与诊断',
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _showLoadConfigDialog(BuildContext context) async {
    final loaded = await loadLocalConfig(
      context,
      core,
      reduced: accessReduced(context),
    );
    if (mounted && loaded == true) message('已加载本地配置。');
  }

  Future<void> _showRealNodePicker(BuildContext context) =>
      pickQuickNode(context, core, message, reduced: accessReduced(context));
}
