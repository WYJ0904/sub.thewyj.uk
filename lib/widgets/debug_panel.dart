import 'dart:io';
import '../core/log_redactor.dart';
import 'home_controls.dart';
import 'ui_slice.dart';
import 'package:material_ui/material_ui.dart';

import '../emoji/emoji.dart';
import '../globe/flag_globe_state_machine.dart';
import '../globe/flag_textures.dart';
import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import 'common_ui.dart';

/// 独立「开发调试」面板（已彻底从正式首页移除）。
/// 入口：Windows `Ctrl+Shift+D` 或 `高级工具 → 开发调试`；Android `更多 → 开发调试`。
Future<void> showDebugPanel(
  BuildContext context,
  PrototypeState state,
) {
  final reducedMotion =
      state.reducedMotionOverride || MediaQuery.disableAnimationsOf(context);
  return showMeridianModal<void>(
    context: context,
    maxWidth: 720,
    maxHeightFactor: 0.86,
    reducedMotion: reducedMotion,
    builder: (ctx) {
      if (state.isRealMode && state.coreSession != null) {
        return _RealDebugPanelBody(state: state);
      }
      return ListenableBuilder(
        listenable: Listenable.merge([state, state.globeStateMachine]),
        builder: (context, _) {
          final c = MeridianColors.of(context);
          final sm = state.globeStateMachine;
          final cfg = sm.motionConfig;
          final cacheStats = FlagTextureCache.stats;

          return Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.bug_report_outlined, size: 18, color: c.warn),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          '开发调试面板',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const SimDataBadge(compact: true),
                      const Spacer(),
                      IconButton(
                        tooltip: '关闭',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.of(context).pop(),
                        icon: Icon(Icons.close, size: 18, color: c.inkMuted),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '此面板仅用于状态机、动效与双模式验收；正式版首页不包含任何演示按钮。全部事件均为受控模拟，不调用真实内核或网络。',
                    style: TextStyle(fontSize: 12, color: c.inkMuted),
                  ),
                  const SizedBox(height: 12),

                  const SectionHeader(title: '界面模式速切（独立记忆，不影响连接）'),
                  const SizedBox(height: 6),
                  UiModeToggle(
                    value: state.uiMode,
                    onChanged: state.setUiMode,
                    reducedMotion:
                        state.reducedMotionOverride || MediaQuery.disableAnimationsOf(context),
                    expand: true,
                  ),
                  const SizedBox(height: 12),

                  // Live state machine telemetry
                  const SectionHeader(title: '旗帜球状态机实时遥测'),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.surfaceSubtle,
                      borderRadius: BorderRadius.circular(MeridianRadii.sm),
                      border: Border.all(color: c.hairline),
                    ),
                    child: Text(
                      '核心: ${sm.coreStatus.label} · 出口状态: ${sm.exitState.label} · 模式: ${sm.outboundMode.label}\n'
                      '显示旗帜: ${sm.displayedRegionCode} · 已验证: ${sm.verifiedExit?.regionCode ?? "无"} · 活跃事务: ${sm.activeTxId != null ? "tx#${sm.activeTxId}" : "空闲"}\n'
                      '已提交: tx#${sm.lastCommittedTxId} · 丢弃过期: ${sm.ignoredStaleCount} · 已取消: ${sm.cancelledCount} · 连续动画: ${sm.shouldRunSweepAnimation ? "运行" : "静止"}\n'
                      '纹理缓存: ${cacheStats.cachedCount}/${cacheStats.maxCached} (命中 ${cacheStats.hits} / 未命中 ${cacheStats.misses} / 淘汰 ${cacheStats.evictions})',
                      style: monoStyle(context, size: 10.5, color: c.inkBody),
                    ),
                  ),
                  const SizedBox(height: 14),

                  const SectionHeader(title: '模拟连接状态与减少动效'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final demo in ProxyDemoState.values)
                        _DebugChip(
                          label: demo.label,
                          selected: state.connectionState == demo,
                          dotColor: statusColorOf(c, demo),
                          onTap: () => state.setDemoState(demo),
                        ),
                      _DebugChip(
                        label: '减少动效模式',
                        selected: state.reducedMotionOverride,
                        icon: Icons.motion_photos_off_outlined,
                        onTap: () =>
                            state.setReducedMotion(!state.reducedMotionOverride),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  const SectionHeader(title: '竞态 / 失败 / 同地区模拟场景'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _DebugChip(
                        label: '同地区切换 (360°)',
                        selected: false,
                        icon: Icons.refresh,
                        onTap: () {
                          state.simulateSameRegionSwitch();
                          state.setTab(NavTab.home);
                          Navigator.of(context).pop();
                        },
                      ),
                      _DebugChip(
                        label: '快速连切 A→B→C',
                        selected: false,
                        icon: Icons.fast_forward,
                        onTap: () {
                          state.simulateRapidRaceABC();
                          state.setTab(NavTab.home);
                          Navigator.of(context).pop();
                        },
                      ),
                      _DebugChip(
                        label: '模拟切换失败',
                        selected: false,
                        icon: Icons.error_outline,
                        dotColor: c.danger,
                        onTap: () {
                          state.simulateFailedSwitch();
                          state.setTab(NavTab.home);
                          Navigator.of(context).pop();
                        },
                      ),
                      _DebugChip(
                        label: '模拟验证超时',
                        selected: false,
                        icon: Icons.timer_off_outlined,
                        dotColor: c.warn,
                        onTap: () {
                          state.simulateTimeoutSwitch();
                          state.setTab(NavTab.home);
                          Navigator.of(context).pop();
                        },
                      ),
                      _DebugChip(
                        label: '模拟取消切换',
                        selected: false,
                        icon: Icons.cancel_outlined,
                        onTap: () => state.simulateCancelActive(),
                      ),
                      _DebugChip(
                        label: '核心未启动',
                        selected: sm.coreStatus == GlobeCoreStatus.stopped,
                        onTap: () => sm.dispatch(
                          const CoreStatusChangedEvent(
                            GlobeCoreStatus.stopped,
                            reason: '调试模拟未启动',
                          ),
                        ),
                      ),
                      _DebugChip(
                        label: '核心启动中',
                        selected: sm.coreStatus == GlobeCoreStatus.starting,
                        onTap: () => sm.dispatch(
                          const CoreStatusChangedEvent(
                            GlobeCoreStatus.starting,
                            reason: '调试模拟启动中',
                          ),
                        ),
                      ),
                      _DebugChip(
                        label: '核心异常',
                        selected: sm.coreStatus == GlobeCoreStatus.error,
                        onTap: () => sm.dispatch(
                          const CoreStatusChangedEvent(
                            GlobeCoreStatus.error,
                            reason: '调试模拟异常',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  const SectionHeader(title: '运动参数实时调节（仅当前调试会话）'),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      SizedBox(
                        width: 112,
                        child: Text(
                          '旋转时长 ${cfg.clampedSpinDurationMs}ms',
                          style: monoStyle(context, size: 11, color: c.inkBody),
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          min: GlobeMotionConfig.minSpinDurationMs.toDouble(),
                          max: GlobeMotionConfig.maxSpinDurationMs.toDouble(),
                          divisions: 6,
                          value: cfg.clampedSpinDurationMs.toDouble(),
                          onChanged: (v) => sm.setMotionConfig(
                            cfg.copyWith(spinDurationMs: v.round()),
                          ),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      SizedBox(
                        width: 112,
                        child: Text(
                          '点击抖动 ${cfg.clampedClickWobbleDegrees.toStringAsFixed(1)}°',
                          style: monoStyle(context, size: 11, color: c.inkBody),
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          min: GlobeMotionConfig.minClickWobbleDegrees,
                          max: GlobeMotionConfig.maxClickWobbleDegrees,
                          divisions: 12,
                          value: cfg.clampedClickWobbleDegrees,
                          onChanged: (v) => sm.setMotionConfig(
                            cfg.copyWith(clickWobbleDegrees: v),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  const SectionHeader(title: '模拟地区切换（含特殊比例旗帜 NP/CH/VA/CQ/EA）'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final code in [
                        ...kMockRegions.map((r) => r.code),
                        'NP',
                        'CH',
                        'VA',
                        'CQ',
                        'EA',
                      ])
                        _RegionSwitchChip(
                          code: code,
                          selected: sm.displayedRegionCode == code,
                          onTap: () {
                            state.selectRegion(code);
                            state.setTab(NavTab.home);
                            Navigator.of(context).pop();
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  const SectionHeader(title: '外观主题速切'),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      for (final entry in const [
                        (ThemeMode.system, '跟随系统'),
                        (ThemeMode.light, '浅色'),
                        (ThemeMode.dark, '深色'),
                      ])
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.only(
                              right: entry.$1 == ThemeMode.dark ? 0 : 8,
                            ),
                            child: _DebugChip(
                              label: entry.$2,
                              selected: state.themeMode == entry.$1,
                              onTap: () => state.setThemeMode(entry.$1),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  const SectionHeader(title: '最近状态机事件追踪'),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: c.surfaceSubtle,
                      borderRadius: BorderRadius.circular(MeridianRadii.sm),
                      border: Border.all(color: c.hairline),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (sm.recentTrace.isEmpty)
                          Text(
                            '尚无事件记录',
                            style: monoStyle(context, size: 10.5, color: c.inkMuted),
                          )
                        else
                          for (final item in sm.recentTrace.take(6))
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 1.5),
                              child: Text(
                                '${item.accepted ? "✓" : "×"} ${item.summary}',
                                style: monoStyle(
                                  context,
                                  size: 10.5,
                                  color: item.accepted ? c.inkBody : c.warn,
                                ),
                              ),
                            ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  const SectionHeader(title: '内置 Emoji 渲染引擎自检（离线 Twemoji + flag-icons）'),
                  const SizedBox(height: 8),
                  _EmojiSelfCheckCard(stats: EmojiRenderer.store.stats),
                  const SizedBox(height: 12),
                  Divider(height: 1, color: c.hairline),
                  const SizedBox(height: 10),
                  Text(
                    '快捷键：Ctrl+Shift+M 切换简洁/专业 · Ctrl+Shift+D 打开调试面板',
                    style: monoStyle(context, size: 11, color: c.inkMuted),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

class _RealDebugPanelBody extends StatefulWidget {
  const _RealDebugPanelBody({required this.state});
  final PrototypeState state;
  @override
  State<_RealDebugPanelBody> createState() => _RuntimePanelState();
}

class _RuntimePanelState extends State<_RealDebugPanelBody> {
  bool details = false;
  @override
  Widget build(BuildContext context) {
    final state = widget.state,
        core = state.coreSession!,
        sm = state.globeStateMachine;
    final c = MeridianColors.of(context);
    final subdued = TextStyle(fontSize: 13, color: c.inkMuted, height: 1.5);
    Widget line(String name, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 100, child: Text(name, style: subdued)),
          Expanded(
            child: SelectableText(
              value.isEmpty ? '—' : value,
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 14, color: c.ink),
            ),
          ),
        ],
      ),
    );
    return Material(
      color: Colors.transparent,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 14, 22, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '运行诊断面板',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                HomeAction('关闭', Icons.close, () => Navigator.pop(context)),
              ],
            ),
            const SizedBox(height: 8),
            UiSlice(
              listenable: core,
              select: () {
                final s = core.backendState,
                    p = s.systemProxy,
                    t = s.tun,
                    e = s.exit;
                return (
                  s.contractVersion,
                  s.coreLifecycle,
                  s.outboundMode,
                  p.supported,
                  p.enabled,
                  p.owner,
                  t.supported,
                  t.enabled,
                  t.adapterUp,
                  t.busy,
                  s.androidVpnRunning,
                  s.androidVpnStateLabel,
                  e.verificationState,
                  e.countryCode,
                  e.displayIp,
                  e.sourceHost,
                  e.delayMs,
                  core.maskIp,
                );
              },
              builder: (ctx, _) {
                final s = core.backendState,
                    p = s.systemProxy,
                    t = s.tun,
                    e = s.exit;
                if (s.contractVersion != 1) {
                  return const Text('服务版本不兼容，无法显示运行状态。');
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    line('内核状态', s.coreLifecycle.label),
                    line('出站模式', s.outboundMode.label),
                    if (Platform.isAndroid)
                      line(
                        'Android VPN',
                        switch (s.androidVpnStateLabel) {
                          'starting' => '正在连接',
                          'stopping' => '正在断开',
                          'error' => '连接失败',
                          _ => s.androidVpnRunning ? '运行中' : '未运行',
                        },
                      )
                    else ...[
                      line(
                        '系统代理',
                        !p.supported
                            ? '不支持'
                            : !p.enabled
                            ? '关闭'
                            : p.appliedByMeridian
                            ? '由 Meridian 接管'
                            : '已开启，非 Meridian 接管',
                      ),
                      line(
                        'TUN',
                        !t.supported
                            ? '不支持'
                            : t.busy
                            ? '处理中'
                            : !t.enabled
                            ? '关闭'
                            : t.adapterUp
                            ? '已开启'
                            : '已启用，等待网卡就绪',
                      ),
                    ],
                    const Divider(),
                    line(
                      '出口地区',
                      e.isVerified
                          ? e.countryCode
                          : e.verificationState == 'probing'
                          ? '正在验证'
                          : '尚未验证',
                    ),
                    line(
                      '公网 IP',
                      e.isVerified || e.verificationState == 'unknownRegion'
                          ? e.displayIp
                          : '',
                    ),
                    line(
                      '检测来源',
                      [
                        if (e.sourceHost.isNotEmpty) e.sourceHost,
                        if (e.delayMs > 0) '${e.delayMs} ms',
                      ].join(' · '),
                    ),
                    AccessRow(
                      label: '脱敏显示公网 IP',
                      icon: Icons.visibility_off_outlined,
                      value: core.maskIp,
                      onTap: () => core.setMaskIp(!core.maskIp),
                    ),
                  ],
                );
              },
            ),
            const Divider(),
            ListenableBuilder(
              listenable: sm,
              builder: (ctx, _) {
                final cfg = sm.motionConfig;
                return Column(
                  children: [
                    line('旗帜球旋转时长', '${cfg.clampedSpinDurationMs} ms'),
                    Slider(
                      min: GlobeMotionConfig.minSpinDurationMs.toDouble(),
                      max: GlobeMotionConfig.maxSpinDurationMs.toDouble(),
                      value: cfg.clampedSpinDurationMs.toDouble(),
                      onChanged: (v) => sm.setMotionConfig(
                        cfg.copyWith(spinDurationMs: v.round()),
                      ),
                    ),
                  ],
                );
              },
            ),
            Semantics(
              button: true,
              expanded: details,
              child: InkWell(
                key: const ValueKey('runtime-details'),
                onTap: () => setState(() => details = !details),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 46),
                  child: Row(
                    children: [
                      Expanded(child: Text('进程与事件详情', style: subdued)),
                      AnimatedRotation(
                        turns: details ? 0.5 : 0,
                        duration: MeridianMotion.duration(context),
                        curve: MeridianMotion.curve,
                        child: Icon(
                          Icons.expand_more,
                          color: c.inkMuted,
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            MeridianReveal(
              open: details,
              builder: () => UiSlice(
                listenable: Listenable.merge([core, sm]),
                select: () {
                  final d = core.backendState.diagnostics;
                  return (
                    core.backendState.contractVersion,
                    d.corePid,
                    d.activeHomeDir,
                    d.activeMixedPort,
                    core.phase,
                    core.activeProbeTarget,
                    sm.activeTxId,
                    sm.lastCommittedTxId,
                    sm.cancelledCount,
                    sm.ignoredStaleCount,
                    sm.displayedRegionCode,
                    sm.recentTrace.firstOrNull,
                  );
                },
                builder: (ctx, _) {
                  if (core.backendState.contractVersion != 1) {
                    return const SizedBox.shrink();
                  }
                  final d = core.backendState.diagnostics;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      line('进程 ID', d.corePid?.toString() ?? ''),
                      line('内核目录', d.activeHomeDir),
                      line(
                        '混合端口',
                        d.activeMixedPort > 0
                            ? d.activeMixedPort.toString()
                            : '',
                      ),
                      line('当前阶段', core.phase.label),
                      line('探测目标', core.activeProbeTarget),
                      line('旗帜地区', sm.displayedRegionCode),
                      line('缓存命中', FlagTextureCache.stats.hits.toString()),
                      line(
                        '验证事务',
                        '当前 ${sm.activeTxId ?? '—'} · 已提交 ${sm.lastCommittedTxId} · 取消 ${sm.cancelledCount} · 丢弃 ${sm.ignoredStaleCount}',
                      ),
                      if (sm.recentTrace.isNotEmpty) const Divider(),
                      for (final entry in sm.recentTrace.take(8))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Text(
                            '${entry.accepted ? "✓" : "×"} ${LogRedactor.sanitizeError(entry.summary)}',
                            style: monoStyle(
                              ctx,
                              size: 12,
                              color: entry.accepted ? c.inkBody : c.warn,
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RegionSwitchChip extends StatelessWidget {
  const _RegionSwitchChip({
    required this.code,
    required this.selected,
    required this.onTap,
  });

  final String code;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final info = EmojiAssetStore.instance.regions.lookup(code);
    final label = info?.zhCn ?? code;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? c.accentSoft : c.surfaceSubtle,
          borderRadius: BorderRadius.circular(MeridianRadii.xs),
          border: Border.all(
            color: selected ? c.accent : c.hairline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            MiniFlagSwatch(code: code, width: 18, height: 12),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: selected ? c.accent : c.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DebugChip extends StatelessWidget {
  const _DebugChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.dotColor,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? dotColor;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? c.accentSoft : c.surfaceSubtle,
          borderRadius: BorderRadius.circular(MeridianRadii.xs),
          border: Border.all(
            color: selected ? c.accent : c.hairline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (dotColor != null) ...[
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
            ],
            if (icon != null) ...[
              Icon(
                icon,
                size: 13.5,
                color: selected ? c.accent : c.inkMuted,
              ),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? c.accent : c.inkBody,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmojiSelfCheckCard extends StatelessWidget {
  const _EmojiSelfCheckCard({required this.stats});
  final EmojiCacheStats stats;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    const samples = [
      ('独立四区', '🇭🇰 🇹\uFE0F🇼 🇲🇴 🇨🇳'),
      ('常用国家', '🇺🇸 🇯🇵 🇸🇬 🇬🇧 🇩🇪 🇰🇷 🏴󠁧󠁢󠁥󠁮󠁧󠁿'),
      ('ZWJ 序列', '👨‍👩‍👧‍👦 🏳️‍🌈 👩‍💻 🏃🏻‍♀️‍➡️'),
      ('肤色 / 键帽', '👍🏻 👍🏽 👍🏿 1️⃣ 2️⃣ #️⃣ *️⃣'),
      ('变体 / 混排', '❤️ ✈️ ☀️ 中Eng🚀⚡🔥'),
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.surfaceSubtle,
        borderRadius: BorderRadius.circular(MeridianRadii.sm),
        border: Border.all(color: c.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Twemoji v17.0.3: ${stats.emojiAssetCount} · flag-icons v7.10.0: ${stats.flagAssetCount} · 地区: ${stats.regionCount} · 命中/缺失: ${stats.imageHits}/${stats.missingKeys.length}',
            style: monoStyle(context, size: 10.5, color: c.inkMuted),
          ),
          const SizedBox(height: 8),
          for (final row in samples)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2.5),
              child: Row(
                children: [
                  SizedBox(
                    width: 78,
                    child: Text(
                      row.$1,
                      style: TextStyle(fontSize: 11.5, color: c.inkMuted),
                    ),
                  ),
                  Expanded(
                    child: EmojiText(
                      row.$2,
                      emojiSize: 16,
                      style: TextStyle(fontSize: 12.5, color: c.ink),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          Row(
            children: [
              SizedBox(
                width: 78,
                child: Text(
                  '缺失占位',
                  style: TextStyle(fontSize: 11.5, color: c.inkMuted),
                ),
              ),
              const EmojiPlaceholderWidget(size: 16, tooltip: 'demo-missing'),
              const SizedBox(width: 6),
              Text(
                '不回退操作系统 Emoji 字体',
                style: TextStyle(fontSize: 11, color: c.inkMuted),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
