import 'package:material_ui/material_ui.dart';

import '../core/node_preferences.dart';
import '../core/backend_state.dart';
import '../core/mihomo_models.dart' show MihomoMode;
import '../core/traffic_telemetry.dart';
import '../task13/bridge.dart';
import '../task13/storage.dart' show sharedOptions;
import '../theme/meridian_theme.dart';
import '../widgets/preference_rows.dart';
import '../widgets/ui_slice.dart';

class NodeTrafficPreferences extends StatelessWidget {
  const NodeTrafficPreferences({
    super.key,
    required this.hub,
    required this.back,
    required this.lock,
    required this.english,
  });
  final SettingsHub hub;
  final VoidCallback back, lock;
  final bool english;
  String t(String zh, String en) => english ? en : zh;
  @override
  Widget build(BuildContext context) {
    final session = hub.state.coreSession;
    return UiSlice(
      listenable: session ?? hub,
      select: () {
        final n = session?.nodePrefs;
        return (
          n?.delayTestUrl,
          n?.delayTimeoutMs,
          n?.delayConcurrency,
          n?.autoSelectBest,
          n?.autoFailover,
          n?.connectionSwitchPolicy,
        );
      },
      builder: (context, _) {
        final n = session?.nodePrefs;
        final custom =
            n != null &&
            !NodeManagementPrefs.presetTestUrls.contains(n.delayTestUrl);
        final bits = hub.prefs['unit'] == 'bit/s';
        Widget row(
          String id,
          String name,
          IconData icon, {
          String hint = '',
          Map<Object, String> labels = const {},
          String? display,
        }) => PreferenceRow(
          hub: hub,
          id: id,
          title: name,
          icon: icon,
          help: hint,
          labels: labels,
          display: display,
          english: english,
        );
        return PreferenceLayout(
          hub: hub,
          page: 5,
          back: back,
          lock: lock,
          english: english,
          title: t('节点与流量', 'Nodes & traffic'),
          children: [
            PreferenceSection(t('节点测速', 'Latency checks'), first: true),
            row(
              'testTarget',
              t('测速目标', 'Test target'),
              Icons.language,
              display: custom ? t('自定义地址', 'Custom address') : null,
              labels: const {0: 'Google', 1: 'Cloudflare', 2: 'Apple'},
            ),
            row(
              'testTimeout',
              t('超时时间', 'Timeout'),
              Icons.timer_outlined,
              labels: {
                for (final ms in sharedOptions['testTimeout']!)
                  ms: english
                      ? '${(ms as int) ~/ 1000} s'
                      : '${(ms as int) ~/ 1000} 秒',
              },
            ),
            row('concurrency', t('并发数', 'Concurrency'), Icons.layers_outlined),
            PreferenceSection(t('切换策略', 'Switching')),
            row(
              'autoBest',
              t('自动选优', 'Select fastest node'),
              Icons.speed_outlined,
              hint: t(
                '测速后选择组内延迟最低的可用节点',
                'Use the fastest available node after a check.',
              ),
            ),
            row(
              'failover',
              t('故障切换', 'Automatic failover'),
              Icons.alt_route,
              hint: t(
                '当前节点超时或失败时尝试其他节点',
                'Try another node if the current one fails.',
              ),
            ),
            row(
              'oldConnections',
              t('切换后的旧连接', 'Existing connections'),
              Icons.swap_horiz,
              labels: {
                'closeAll': t('断开旧连接', 'Close'),
                'reset': t('重置解析', 'Reset DNS'),
                'keep': t('保留连接', 'Keep'),
              },
            ),
            _DefaultModePreference(hub: hub, english: english),
            PreferenceSection(t('流量显示', 'Traffic display')),
            row(
              'unit',
              t('网速单位', 'Speed unit'),
              Icons.show_chart,
              labels: const {'B/s': 'B/s', 'bit/s': 'bit/s'},
            ),
            if (session != null)
              UiSlice(
                listenable: Listenable.merge([session, session.telemetry]),
                select: () => (
                  session.backendState.coreRunning,
                  session.currentTraffic.down,
                  session.currentTraffic.up,
                ),
                builder: (ctx, _) {
                  String speed(int value) => bits
                      ? formatRateBps(value * 8.0).replaceAll('B/s', 'bit/s')
                      : formatRateBps(value.toDouble());
                  final now = session.currentTraffic;
                  return RepaintBoundary(
                    child: Padding(
                      padding: const EdgeInsets.only(
                        left: 32,
                        top: 4,
                        bottom: 8,
                      ),
                      child: Text(
                        session.backendState.coreRunning
                            ? '${t('当前网速', 'Current speed')}   ↓ ${speed(now.down)}    ↑ ${speed(now.up)}'
                            : t(
                                '服务启动后会显示当前网速。',
                                'Current speeds appear when the service starts.',
                              ),
                        style: TextStyle(
                          color: MeridianColors.of(ctx).inkMuted,
                          fontSize: 13,
                          height: 1.5,
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}

class _DefaultModePreference extends StatefulWidget {
  const _DefaultModePreference({required this.hub, required this.english});
  final SettingsHub hub;
  final bool english;
  @override
  State<_DefaultModePreference> createState() => _DefaultModePreferenceState();
}

class _DefaultModePreferenceState extends State<_DefaultModePreference> {
  bool open = false;
  String t(String zh, String en) => widget.english ? en : zh;
  String label(MihomoMode? mode) => switch (mode) {
    MihomoMode.rule => t('规则', 'Rule'),
    MihomoMode.global => t('全局', 'Global'),
    MihomoMode.direct => t('直连', 'Direct'),
    null => t('未评估', 'Not evaluated'),
  };
  String source(StartupModeSource value) => switch (value) {
    StartupModeSource.elevationIntent => t('提权重启', 'Elevation restart'),
    StartupModeSource.launchArg => t('启动参数', 'Launch argument'),
    StartupModeSource.lastSession => t('最近会话', 'Last session'),
    StartupModeSource.defaultPreference => t('启动时的默认偏好', 'Default at startup'),
    StartupModeSource.fallback => t('内置规则模式', 'Built-in rule mode'),
  };
  @override
  Widget build(BuildContext context) {
    final hub = widget.hub, core = hub.state.coreSession;
    final c = MeridianColors.of(context);
    return UiSlice(
      listenable: core ?? hub,
      select: () {
        final snap = core?.backendState;
        return (
          snap?.contractVersion,
          snap?.defaultModeState,
          snap?.outboundMode,
          snap?.coreRunning,
        );
      },
      builder: (ctx, _) {
        final snap = core?.backendState;
        final state = snap?.contractVersion == 1
            ? snap?.defaultModeState
            : null;
        final evaluated = state?.startupAppliedMode != null;
        final caption = TextStyle(
          fontSize: 12,
          height: 1.55,
          color: c.inkMuted,
        );
        final when = state?.evaluatedAt
            ?.toLocal()
            .toIso8601String()
            .substring(0, 19)
            .replaceFirst('T', ' ');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PreferenceRow(
              id: 'defaultMode',
              icon: Icons.route_outlined,
              title: t('默认代理模式', 'Default mode'),
              hub: hub,
              english: widget.english,
              detail: t(
                '不会改变当前会话模式',
                'Changing the preference does not switch the active mode.',
              ),
              selectedValue: state?.configuredDefaultMode?.apiValue,
              display: state != null && state.configuredDefaultMode == null
                  ? t('未设置', 'Not set')
                  : null,
              labels: {
                for (final mode in MihomoMode.values)
                  mode.apiValue: label(mode),
              },
            ),
            Semantics(
              button: true,
              expanded: open,
              child: InkWell(
                key: const ValueKey('mode-origin'),
                borderRadius: BorderRadius.circular(6),
                onTap: () => setState(() => open = !open),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 6, 10, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 16,
                        runSpacing: 2,
                        children: [
                          Text(
                            '${t('本次启动', 'Startup')}  ${label(state?.startupAppliedMode)}',
                            style: caption,
                          ),
                          Text(
                            '${t('当前会话', 'Current')}  ${label(snap?.outboundMode)}${snap?.coreRunning == false ? t('（服务未启动）', ' (service stopped)') : ''}',
                            style: caption,
                          ),
                          if (evaluated)
                            Text(
                              '${t('来源', 'Source')}  ${source(state!.startupSource)}',
                              style: caption,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    AnimatedRotation(
                      turns: open ? 0.5 : 0,
                      duration: MeridianMotion.duration(context),
                      curve: MeridianMotion.curve,
                      child: Icon(
                        Icons.expand_more,
                        size: 18,
                        color: c.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            ),
            MeridianReveal(
              open: open,
              builder: () => Padding(
                padding: const EdgeInsets.fromLTRB(32, 4, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (evaluated) ...[
                      Text(
                        state!.reason.isNotEmpty && !widget.english
                            ? state.reason
                            : state.adoptedOnStartup
                            ? t(
                                '启动时采纳了当时的默认偏好。',
                                'The preference at startup was used.',
                              )
                            : t(
                                '本次启动未采用默认偏好。',
                                'The default preference was not used.',
                              ),
                        style: TextStyle(fontSize: 13, color: c.inkBody),
                      ),
                      if (when != null)
                        Text(
                          '${t('评估时间', 'Evaluated')}  $when',
                          style: caption,
                        ),
                      if (state.adoptedOnStartup &&
                          state.configuredDefaultMode !=
                              state.startupAppliedMode)
                        Text(
                          t(
                            '偏好已更新，本次启动结果保持不变。',
                            'Preference changed after startup.',
                          ),
                          style: caption,
                        ),
                    ] else
                      Text(
                        t('尚未收到启动评估结果。', 'Startup information is unavailable.'),
                        style: caption,
                      ),
                    const SizedBox(height: 6),
                    Text(
                      t(
                        '优先级从高到低为提权重启、启动参数、最近会话、默认偏好、内置规则模式。订阅中的模式不参与选择。',
                        'Priority runs from elevation restart to launch argument, last session, default preference and built-in rule mode. Subscription mode is excluded.',
                      ),
                      style: caption,
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
