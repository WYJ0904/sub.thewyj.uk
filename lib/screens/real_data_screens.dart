import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/mihomo_models.dart';
import '../models/app_state.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';

/// Real Rules page (strictly grounded in Mihomo `rule.list`).
class RealRulesScreen extends StatelessWidget {
  const RealRulesScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  Widget build(BuildContext context) {
    final core = state.coreSession!;
    return ListenableBuilder(
      listenable: core,
      builder: (context, _) {
        final c = MeridianColors.of(context);
        final running = core.lifecycle == CoreLifecycleStatus.running;
        return Padding(
          padding: EdgeInsets.fromLTRB(isDesktopLayout ? 22 : 14, 12, isDesktopLayout ? 22 : 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MeridianPageHeader(
                title: '分流规则',
                isRealMode: true,
                trailing: [
                  MeridianButton(
                    label: '刷新',
                    icon: Icons.refresh,
                    compact: true,
                    onPressed: running ? () => unawaited(core.refreshRules()) : null,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Expanded(
                child: !running
                    ? const Center(
                        child: _EmptyRealNotice(
                          icon: Icons.rule_outlined,
                          title: '内核尚未启动',
                          message: '启动内核后显示当前配置加载的真实分流规则。',
                        ),
                      )
                    : HairlinePanel(
                        padding: EdgeInsets.zero,
                        radius: MeridianRadii.lg,
                        child: ListView.separated(
                          itemCount: core.rules.length,
                          separatorBuilder: (_, _) => Divider(height: 1, color: c.hairline),
                          itemBuilder: (context, i) {
                            final r = core.rules[i];
                            return Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 110,
                                    child: Text(
                                      r.type,
                                      style: monoStyle(context, size: 11.5, weight: FontWeight.w600, color: c.accent),
                                    ),
                                  ),
                                  Expanded(
                                    child: Text(
                                      r.payload.isNotEmpty ? r.payload : '—',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: monoStyle(context, size: 12, color: c.ink),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    r.proxy,
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.inkBody),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Real Active Connections page (strictly grounded in Mihomo `connection.list`).
class RealConnectionsScreen extends StatelessWidget {
  const RealConnectionsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  Widget build(BuildContext context) {
    final core = state.coreSession!;
    return ListenableBuilder(
      listenable: core,
      builder: (context, _) {
        final c = MeridianColors.of(context);
        final running = core.lifecycle == CoreLifecycleStatus.running;
        return Padding(
          padding: EdgeInsets.fromLTRB(isDesktopLayout ? 22 : 14, 12, isDesktopLayout ? 22 : 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MeridianPageHeader(
                title: '活跃连接',
                isRealMode: true,
                trailing: [
                  MeridianButton(
                    label: '断开全部',
                    danger: true,
                    compact: true,
                    onPressed: running && core.connections.isNotEmpty
                        ? () => unawaited(core.closeAllConnections())
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Expanded(
                child: !running
                    ? const Center(
                        child: _EmptyRealNotice(
                          icon: Icons.cable_outlined,
                          title: '内核尚未启动',
                          message: '启动内核后实时展示真实活跃连接（不包含模拟请求）。',
                        ),
                      )
                    : core.connections.isEmpty
                        ? const Center(
                            child: _EmptyRealNotice(
                              icon: Icons.cable_outlined,
                              title: '当前无活跃连接',
                              message: '经过隔离监听端口的真实流量会在此实时显示。',
                            ),
                          )
                        : HairlinePanel(
                            padding: EdgeInsets.zero,
                            radius: MeridianRadii.lg,
                            child: ListView.separated(
                              itemCount: core.connections.length,
                              separatorBuilder: (_, _) => Divider(height: 1, color: c.hairline),
                              itemBuilder: (context, i) {
                                final conn = core.connections[i];
                                return Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              conn.host,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: monoStyle(context, size: 12, weight: FontWeight.w600, color: c.ink),
                                            ),
                                            Text(
                                              '${conn.network.toUpperCase()} · ${conn.chains.join(" → ")} · ${conn.rule}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(fontSize: 11, color: c.inkMuted),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => unawaited(core.closeConnection(conn.id)),
                                        icon: Icon(Icons.close, size: 16, color: c.danger),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Real Core Logs page (strictly grounded in Mihomo `log.start` & real probe events).
class RealLogsScreen extends StatelessWidget {
  const RealLogsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  Widget build(BuildContext context) {
    final core = state.coreSession!;
    return ListenableBuilder(
      listenable: core,
      builder: (context, _) {
        final c = MeridianColors.of(context);
        return Padding(
          padding: EdgeInsets.fromLTRB(isDesktopLayout ? 22 : 14, 12, isDesktopLayout ? 22 : 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MeridianPageHeader(
                title: '内核与探测日志',
                isRealMode: true,
                trailing: [
                  Text(
                    '${core.logs.length} 条',
                    style: monoStyle(context, size: 11.5, color: c.inkMuted),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Expanded(
                child: core.logs.isEmpty
                    ? const Center(
                        child: _EmptyRealNotice(
                          icon: Icons.article_outlined,
                          title: '暂无日志',
                          message: '出口验证与 Mihomo 内核运行日志会在此实时输出。',
                        ),
                      )
                    : HairlinePanel(
                        padding: const EdgeInsets.all(8),
                        radius: MeridianRadii.lg,
                        child: ListView.separated(
                          itemCount: core.logs.length,
                          separatorBuilder: (_, _) => Divider(height: 1, color: c.hairline),
                          itemBuilder: (context, i) {
                            final entry = core.logs[i];
                            final color = switch (entry.level.toLowerCase()) {
                              'error' => c.danger,
                              'warning' => c.warn,
                              _ => c.inkBody,
                            };
                            final ts =
                                '${entry.at.hour.toString().padLeft(2, "0")}:${entry.at.minute.toString().padLeft(2, "0")}:${entry.at.second.toString().padLeft(2, "0")}';
                            return Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                              child: Text(
                                '[$ts] [${entry.level.toUpperCase()}] ${entry.message}',
                                style: monoStyle(context, size: 11.5, color: color),
                              ),
                            );
                          },
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Honest deferred-module notice in Real Mode (never presents mock data as live).
class RealPendingFeatureScreen extends StatelessWidget {
  const RealPendingFeatureScreen({
    super.key,
    required this.title,
    required this.description,
    required this.isDesktopLayout,
  });

  final String title;
  final String description;
  final bool isDesktopLayout;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(isDesktopLayout ? 22 : 14, 12, isDesktopLayout ? 22 : 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MeridianPageHeader(title: title, isRealMode: true),
          Expanded(
            child: Center(
              child: _EmptyRealNotice(
                icon: Icons.construction_outlined,
                title: '$title（后续 Task 接入）',
                message: description,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyRealNotice extends StatelessWidget {
  const _EmptyRealNotice({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Container(
      constraints: const BoxConstraints(maxWidth: 420),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(MeridianRadii.lg),
        border: Border.all(color: c.hairline),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 28, color: c.inkMuted),
          const SizedBox(height: 10),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.ink),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: c.inkMuted, height: 1.45),
          ),
        ],
      ),
    );
  }
}
