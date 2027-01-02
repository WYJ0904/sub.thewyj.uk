import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../core/core_session_controller.dart';
import '../core/ui_terminology.dart';
import '../emoji/emoji.dart';
import '../core/mihomo_models.dart';
import '../core/traffic_telemetry.dart';
import '../models/app_state.dart';
import '../theme/meridian_theme.dart';
import '../widgets/ui_slice.dart';
import '../widgets/common_ui.dart';
import 'connection_details.dart';

part 'active_connections.dart';
part 'closed_connections.dart';

final RegExp _connIpv4Re = RegExp(r'^(?:\d{1,3}\.){3}\d{1,3}$');

/// Sort options for active and closed connection lists.
enum ConnectionSortMode {
  timeDesc('最新优先'),
  timeAsc('最早优先'),
  speedDesc('实时速率 ↓'),
  totalDesc('累计流量 ↓'),
  downDesc('下载流量 ↓'),
  upDesc('上传流量 ↓'),
  domainAsc('域名 A-Z'),
  appAsc('应用 A-Z');

  const ConnectionSortMode(this.label);
  final String label;
}

/// Full Task 12 Active & Closed Connections screen aligned with Clash Party 2.0.6
/// and Clash Meta for Android, preserving the accepted Meridian design language
/// and Simple / Pro dual modes.
class RealConnectionsScreen extends StatefulWidget {
  const RealConnectionsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<RealConnectionsScreen> createState() => _RealConnectionsScreenState();
}

class _RealConnectionsScreenState extends State<RealConnectionsScreen> {
  bool _showClosed = false;
  String _query = '';
  final search = TextEditingController();
  final focus = FocusNode();
  bool closing = false;
  bool selecting = false;
  @override
  void dispose() {
    search.dispose();
    focus.dispose();
    super.dispose();
  }

  String _protocolFilter = '全部';
  String _policyFilter = '全部';
  String _ruleFilter = '全部';
  ConnectionSortMode _sortMode = ConnectionSortMode.timeDesc;
  final Set<String> _selectedIds = {};

  CoreSessionController get core => widget.state.coreSession!;

  String _formatDuration(Duration d) {
    if (d.inHours > 0) {
      return '${d.inHours}h ${(d.inMinutes % 60).toString().padLeft(2, "0")}m';
    }
    if (d.inMinutes > 0) {
      return '${d.inMinutes}m ${(d.inSeconds % 60).toString().padLeft(2, "0")}s';
    }
    return '${d.inSeconds}s';
  }

  List<TrackedConnection> _filterAndSort(List<TrackedConnection> source) {
    final q = _query.trim().toLowerCase();
    final filtered = source
        .where((tc) {
          final c = tc.item;
          if (_protocolFilter != '全部' && c.protocolLabel != _protocolFilter) {
            return false;
          }
          if (_policyFilter != '全部' && c.policyGroup != _policyFilter) {
            return false;
          }
          if (_ruleFilter != '全部' &&
              (c.rule.isEmpty ? '未知规则' : c.rule) != _ruleFilter) {
            return false;
          }
          if (q.isEmpty) return true;
          return c.domain.toLowerCase().contains(q) ||
              c.host.toLowerCase().contains(q) ||
              c.targetAddress.toLowerCase().contains(q) ||
              c.port.toLowerCase().contains(q) ||
              c.appName.toLowerCase().contains(q) ||
              c.rule.toLowerCase().contains(q) ||
              c.rulePayload.toLowerCase().contains(q) ||
              c.chains.any((ch) => ch.toLowerCase().contains(q)) ||
              c.protocolLabel.toLowerCase().contains(q);
        })
        .toList(growable: false);

    filtered.sort(
      (a, b) => switch (_sortMode) {
        ConnectionSortMode.timeDesc =>
          (b.closedAt ?? b.item.startTime ?? b.firstSeen).compareTo(
            a.closedAt ?? a.item.startTime ?? a.firstSeen,
          ),
        ConnectionSortMode.timeAsc =>
          (a.closedAt ?? a.item.startTime ?? a.firstSeen).compareTo(
            b.closedAt ?? b.item.startTime ?? b.firstSeen,
          ),
        ConnectionSortMode.speedDesc =>
          (b.downSpeedBps + b.upSpeedBps).compareTo(
            a.downSpeedBps + a.upSpeedBps,
          ),
        ConnectionSortMode.totalDesc => b.totalBytes.compareTo(a.totalBytes),
        ConnectionSortMode.downDesc => b.item.download.compareTo(
          a.item.download,
        ),
        ConnectionSortMode.upDesc => b.item.upload.compareTo(a.item.upload),
        ConnectionSortMode.domainAsc => a.item.domain.toLowerCase().compareTo(
          b.item.domain.toLowerCase(),
        ),
        ConnectionSortMode.appAsc => a.item.appName.toLowerCase().compareTo(
          b.item.appName.toLowerCase(),
        ),
      },
    );
    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    return MeridianPanelMotion(
      view: _showClosed,
      child: UiSlice(
        listenable: Listenable.merge([core, widget.state]),
        select: () {
          final s = core.backendState;
          return (
            s.contractVersion,
            s.coreRunning,
            s.coreLifecycle,
            core.maskIp,
            widget.state.isProMode,
          );
        },
        builder: (context, _) {
          final isPro = widget.state.isProMode;
          final state = core.backendState;
          if (state.contractVersion != 1) {
            return const Center(child: Text('当前服务版本与连接页不兼容，请更新 Meridian。'));
          }
          final running =
              state.coreRunning &&
              state.coreLifecycle == CoreLifecycleStatus.running;
          final telemetry = core.telemetry;
          return UiSlice<Object>(
            listenable: telemetry,
            select: () => _showClosed
                ? _ClosedSnapshot(telemetry.closedConnections)
                : telemetry.telemetryVersion,
            builder: (context, _) {
              final source = _showClosed
                  ? telemetry.closedConnections
                  : telemetry.activeConnections;

              // Collect dynamic filter options from live data (zero hardcoded mocks).
              final policySet = <String>{'全部'};
              final ruleSet = <String>{'全部'};
              for (final tc in source) {
                policySet.add(tc.item.policyGroup);
                ruleSet.add(tc.item.rule.isEmpty ? '未知规则' : tc.item.rule);
              }
              final activePolicyFilter = policySet.contains(_policyFilter)
                  ? _policyFilter
                  : '全部';
              final activeRuleFilter = ruleSet.contains(_ruleFilter)
                  ? _ruleFilter
                  : '全部';
              if (activePolicyFilter != _policyFilter) _policyFilter = '全部';
              if (activeRuleFilter != _ruleFilter) _ruleFilter = '全部';

              if (_showClosed) {
                _selectedIds.clear();
                if (_sortMode == ConnectionSortMode.speedDesc &&
                    !source.any(
                      (t) => t.upSpeedBps != 0 || t.downSpeedBps != 0,
                    )) {
                  _sortMode = ConnectionSortMode.timeDesc;
                }
              }

              final visible = _filterAndSort(source);
              final totalDownBps = source.fold<double>(
                0,
                (s, e) => s + e.downSpeedBps,
              );
              final totalUpBps = source.fold<double>(
                0,
                (s, e) => s + e.upSpeedBps,
              );
              final totalBytes = source.fold<int>(
                0,
                (s, e) => s + e.totalBytes,
              );

              if (!_showClosed && _selectedIds.isNotEmpty) {
                final ids = visible.map((tc) => tc.id).toSet();
                _selectedIds.removeWhere((id) => !ids.contains(id));
              }
              final list = _ConnectionList(
                state: this,
                pro: isPro,
                running: running,
                connections: visible,
                policies: policySet.toList(),
                rules: ruleSet.toList(),
                download: totalDownBps,
                upload: totalUpBps,
                totalBytes: totalBytes,
                totalCount: source.length,
                closedCount: telemetry.closedConnectionCount,
                closed: _showClosed,
              );
              if (!_showClosed) return list;
              return PopScope(
                canPop: false,
                onPopInvokedWithResult: (popped, _) {
                  if (!popped) returnToLive();
                },
                child: list,
              );
            },
          );
        },
      ),
    );
  }

  ConnectionSortMode _previousSort = ConnectionSortMode.timeDesc;
  void returnToLive() {
    if (!mounted || !_showClosed) return;
    setState(() {
      _query = '';
      search.clear();
      focus.unfocus();
      _protocolFilter = _policyFilter = _ruleFilter = '全部';
      _sortMode = _previousSort;
      _showClosed = false;
    });
  }

  Future<void> clearClosed() async {
    final source = core.telemetry;
    if (source.closedConnectionCount == 0) return;
    final ok = await showMeridianModal<bool>(
      context: context,
      maxWidth: 420,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('清空已关闭连接？', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 12),
            const Text('将清空全部已关闭记录，包括筛选外的记录。此操作无法撤销，不影响活跃连接和流量统计。'),
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: MeridianColors.of(ctx).danger,
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('确认清空'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (ok != true ||
        !mounted ||
        !_showClosed ||
        !identical(core.telemetry, source)) {
      return;
    }
    source.clearClosedConnections();
    setState(() {
      _query = '';
      search.clear();
      _protocolFilter = _policyFilter = _ruleFilter = '全部';
    });
  }

  Future<void> disconnect({String? id, bool all = false}) async {
    if (closing || !core.backendState.coreRunning) return;
    final ids = id == null ? Set<String>.of(_selectedIds) : {id};
    if (!all && ids.isEmpty) return;
    if (all || id == null) {
      final ok = await showMeridianModal<bool>(
        context: context,
        maxWidth: 400,
        reducedMotion: MediaQuery.disableAnimationsOf(context),
        builder: (ctx) => SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                all ? '断开全部连接？' : '断开选中的 ${ids.length} 条连接？',
                style: Theme.of(ctx).textTheme.titleLarge,
              ),
              const SizedBox(height: 12),
              Text(all ? '所有活跃连接都会断开，包括未在此列表显示的连接。' : '仅断开刚才选中的连接，应用可能自动重新连接。'),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('取消'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(
                      '确认断开',
                      style: TextStyle(color: MeridianColors.of(ctx).danger),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      if (!mounted || ok != true || !core.backendState.coreRunning) {
        return;
      }
    }
    setState(() => closing = true);
    try {
      if (all) {
        await core.closeAllConnections();
      } else {
        final active = core.telemetry.activeConnections
            .map((t) => t.id)
            .toSet();
        ids.retainAll(active);
        if (ids.isEmpty) return;
        if (id != null) {
          await core.closeConnection(id);
        } else {
          final done = await core.closeConnections(ids);
          if (mounted) {
            widget.state.notifyMockAction('已提交 $done 条连接的断开请求');
          }
        }
      }
      if (mounted) {
        setState(() {
          if (all) {
            _selectedIds.clear();
          } else {
            _selectedIds.removeAll(ids);
          }
        });
      }
    } catch (_) {
      if (mounted) widget.state.notifyMockAction('未能断开连接，请刷新后重试。');
    } finally {
      if (mounted) setState(() => closing = false);
    }
  }

  void updateView(VoidCallback fn) => setState(fn);

  Future<void> _showDetailModal(BuildContext context, TrackedConnection tc) {
    return showConnectionDetails(
      context,
      core,
      tc,
      reducedMotion:
          widget.state.reducedMotionOverride ||
          MediaQuery.disableAnimationsOf(context),
    );
  }
}
