import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_session_controller.dart';
import '../core/log_redactor.dart';
import '../core/mihomo_models.dart';
import '../core/traffic_telemetry.dart';
import '../emoji/emoji.dart';
import '../theme/meridian_theme.dart';
import '../widgets/home_controls.dart';

Future<void> showConnectionDetails(
  BuildContext context,
  CoreSessionController core,
  TrackedConnection connection, {
  required bool reducedMotion,
}) => showGeneralDialog<void>(
  context: context,
  barrierDismissible: true,
  barrierLabel: '关闭连接详情',
  barrierColor: Colors.black.withValues(
    alpha: MeridianColors.of(context).isDark ? 0.58 : 0.28,
  ),
  transitionDuration: reducedMotion ? Duration.zero : MeridianMotion.modal,
  pageBuilder: (context, _, _) => ConnectionDetails(
    core: core,
    initial: connection,
    reduced: reducedMotion,
  ),
  transitionBuilder: (_, animation, _, child) => FadeTransition(
    opacity: animation.drive(CurveTween(curve: MeridianMotion.curve)),
    child: child,
  ),
);

class ConnectionDetails extends StatefulWidget {
  const ConnectionDetails({
    super.key,
    required this.core,
    required this.initial,
    required this.reduced,
  });
  final CoreSessionController core;
  final TrackedConnection initial;
  final bool reduced;
  @override
  State<ConnectionDetails> createState() => _ConnectionDetailsState();
}

String _time(DateTime instant) {
  final t = instant.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}/${two(t.month)}/${two(t.day)}  ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

String _duration(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  return [if (h > 0) '$h 小时', if (m > 0 || h > 0) '$m 分', '$s 秒'].join(' ');
}

// All copy operations use the same visible fields as the dialog. Do not
// include private process paths, UIDs, or internal identifiers in the export.
class _Presentation {
  _Presentation(this.item, this.mask);
  final CoreConnectionItem item;
  final bool mask;
  static final _ipv4 = RegExp(r'^(?:\d{1,3}\.){3}\d{1,3}$');
  String address(String value) {
    if (value.isEmpty) return '—';
    final bare = value.replaceAll(RegExp(r'[\[\]]'), '');
    return mask && (_ipv4.hasMatch(bare) || bare.contains(':'))
        ? maskIpAddress(bare)
        : value;
  }

  String get host => address(item.domain);
  String get target => address(item.targetAddress);
  String get source => item.sourceIP.isEmpty
      ? '—'
      : [
          address(item.sourceIP),
          if (item.sourcePort.isNotEmpty) item.sourcePort,
        ].join(' · ');
  String get chain => item.chains.isEmpty ? '未知节点' : item.chains.join(' → ');
  String get payload {
    final raw = item.rulePayload;
    if (!mask || raw.isEmpty) return raw;
    if (item.rule.toUpperCase() == 'PROCESS-PATH') return '已隐藏路径';
    final parts = raw.split('/');
    if (item.rule.toUpperCase().contains('CIDR') ||
        _ipv4.hasMatch(parts.first) ||
        parts.first.contains(':')) {
      return [
        maskIpAddress(parts.first),
        if (parts.length == 2 && int.tryParse(parts.last) != null) parts.last,
      ].join('/');
    }
    return raw;
  }

  String get rule => [
    item.rule.isEmpty ? '未知规则' : item.rule,
    if (payload.isNotEmpty) payload,
  ].join(' · ');
  String get explanation {
    if (item.rulePayload.trim().isEmpty) return item.ruleExplanation;
    return item.ruleExplanation.replaceAll(item.rulePayload.trim(), payload);
  }

  String get clipboard => LogRedactor.sanitizeError(
    [
      'host=$host${item.port.isEmpty ? '' : ':${item.port}'}',
      'proto=${item.protocolLabel}',
      'app=${item.appName}',
      'rule=$rule',
      'chains=$chain',
      'down=${item.download}B up=${item.upload}B',
    ].join('\n'),
  );
}

class _ConnectionDetailsState extends State<ConnectionDetails> {
  late TrackedConnection last = widget.initial;
  bool expanded = false, closing = false, missing = false;
  late bool running;
  void updateSession() {
    if (!mounted) return;
    final snapshot = widget.core.backendState;
    setState(() {
      running = snapshot.contractVersion == 1 && snapshot.coreRunning;
    });
  }

  String feedback = '';
  bool same(TrackedConnection t) =>
      t.id == widget.initial.id && t.firstSeen == widget.initial.firstSeen;
  TrafficTelemetryController get telemetry => widget.core.telemetry;

  @override
  void initState() {
    super.initState();
    final snapshot = widget.core.backendState;
    running = snapshot.contractVersion == 1 && snapshot.coreRunning;
    widget.core.addListener(updateSession);
    telemetry.addListener(refresh);
    syncLatest();
  }

  @override
  void dispose() {
    widget.core.removeListener(updateSession);
    telemetry.removeListener(refresh);
    super.dispose();
  }

  void syncLatest() {
    if (!last.isActive) return;
    final match =
        telemetry.activeConnections.where(same).firstOrNull ??
        telemetry.closedConnections.where(same).firstOrNull;
    missing = match == null;
    if (match != null) last = match;
    if (!last.isActive || missing) feedback = '';
  }

  void refresh() {
    if (mounted && last.isActive) setState(syncLatest);
  }

  Future<void> disconnect() async {
    if (closing ||
        !last.isActive ||
        missing ||
        !widget.core.backendState.coreRunning) {
      return;
    }
    if (!telemetry.activeConnections.any(same)) {
      refresh();
      return;
    }
    setState(() {
      closing = true;
      feedback = '';
    });
    try {
      await widget.core.closeConnection(last.id);
      if (!mounted) return;
      syncLatest();
      if (last.isActive && !missing) feedback = '断开请求已提交，等待状态更新。';
    } catch (_) {
      if (mounted) feedback = '未能断开，请重试。';
    } finally {
      if (mounted) setState(() => closing = false);
    }
  }

  Future<void> copy(_Presentation data) async {
    try {
      await Clipboard.setData(ClipboardData(text: data.clipboard));
      if (mounted) setState(() => feedback = '已复制详情');
    } catch (_) {
      if (mounted) setState(() => feedback = '复制失败，请重试。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final screen = MediaQuery.sizeOf(context);
    final phone = screen.width < 620;
    final compact = screen.height < 480;
    final active = last.isActive && !missing;
    final data = _Presentation(last.item, widget.core.maskIp);
    final item = last.item;
    final muted = TextStyle(
      color: c.inkMuted,
      fontSize: 13,
      height: 1.45,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final body = TextStyle(color: c.inkBody, fontSize: 14, height: 1.45);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
    );
    final pad = phone ? 20.0 : 24.0;
    Widget pair(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: phone ? 82 : 102,
            child: Text(label, style: muted),
          ),
          Expanded(
            child: SelectableText(value.isEmpty ? '—' : value, style: body),
          ),
        ],
      ),
    );
    Widget metric(
      IconData icon,
      String label,
      double rate,
      int bytes,
      Color color,
    ) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: color),
              const SizedBox(width: 6),
              Flexible(child: Text(label, style: muted)),
            ],
          ),
          const SizedBox(height: 5),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              active ? formatRateBps(rate) : formatBytes(bytes),
              style: TextStyle(
                fontSize: phone ? 20 : 24,
                fontWeight: FontWeight.w600,
                color: c.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (active) Text('累计  ${formatBytes(bytes)}', style: muted),
        ],
      ),
    );
    final heading = Padding(
      padding: EdgeInsets.fromLTRB(pad, compact ? 6 : 16, 12, compact ? 6 : 16),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    AnimatedContainer(
                      duration: widget.reduced
                          ? Duration.zero
                          : MeridianMotion.feedback,
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: active ? c.ok : c.inkMuted,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${active
                            ? '活动连接'
                            : missing
                            ? '最后一次记录'
                            : '已关闭'}  ·  ${_duration(last.duration)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: muted,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Tooltip(
                  message: data.host,
                  child: Text(
                    data.host,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: phone ? 19 : 22,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                      letterSpacing: -.25,
                    ),
                  ),
                ),
              ],
            ),
          ),
          HomeAction('关闭详情', Icons.close, () => Navigator.pop(context)),
        ],
      ),
    );
    final content = SingleChildScrollView(
      padding: EdgeInsets.symmetric(horizontal: pad, vertical: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              metric(
                Icons.south_rounded,
                '下载',
                last.downSpeedBps,
                item.download,
                c.accent,
              ),
              const SizedBox(width: 20),
              metric(
                Icons.north_rounded,
                '上传',
                last.upSpeedBps,
                item.upload,
                c.uploadLine,
              ),
            ],
          ),
          const SizedBox(height: 20),
          const Divider(),
          const SizedBox(height: 14),
          pair('应用', item.appName),
          pair(
            '传输协议',
            [
              item.protocolLabel,
              if (item.type.isNotEmpty && item.type != item.protocolLabel)
                item.type,
            ].join(' · '),
          ),
          pair('目标端口', item.port),
          pair('匹配规则', data.rule),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: phone ? 82 : 102,
                  child: Text('代理链', style: muted),
                ),
                Expanded(child: EmojiText(data.chain, style: body)),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 16),
            child: EmojiText(data.explanation, style: muted),
          ),
          const Divider(),
          InkWell(
            key: const ValueKey('connection-technical'),
            onTap: () => setState(() => expanded = !expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 18, color: c.inkMuted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '技术信息',
                      style: body.copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0,
                    curve: MeridianMotion.curve,
                    duration: widget.reduced
                        ? Duration.zero
                        : MeridianMotion.feedback,
                    child: Icon(Icons.expand_more, color: c.inkMuted, size: 20),
                  ),
                ],
              ),
            ),
          ),
          MeridianReveal(
            reduced: widget.reduced,
            open: expanded,
            builder: () => Column(
              children: [
                pair('域名', data.host),
                if (item.sniffHost.isNotEmpty)
                  pair('嗅探域名', data.address(item.sniffHost)),
                pair('目标地址', data.target),
                pair('来源地址', data.source),
                if (item.processPath.isNotEmpty)
                  pair('进程路径', data.mask ? '已隐藏路径' : item.processPath),
                if (item.uid > 0) pair('UID', '${item.uid}'),
                if (item.dnsMode.isNotEmpty) pair('DNS 模式', item.dnsMode),
                pair('连接时间', _time(item.startTime ?? last.firstSeen)),
                if (last.closedAt != null) pair('关闭时间', _time(last.closedAt!)),
                pair('连接 ID', item.id),
              ],
            ),
          ),
          if (feedback.isNotEmpty)
            Semantics(liveRegion: true, child: Text(feedback, style: muted)),
        ],
      ),
    );
    return SafeArea(
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(phone ? 0 : 20),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: phone ? screen.width : 568,
              maxHeight: phone ? screen.height : 740,
            ),
            child: Material(
              color: c.surface,
              borderRadius: BorderRadius.circular(phone ? 0 : 10),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: phone ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  heading,
                  const Divider(),
                  Flexible(
                    fit: phone ? FlexFit.tight : FlexFit.loose,
                    child: content,
                  ),
                  const Divider(),
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: pad,
                      vertical: compact ? 4 : 12,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: TextButton.icon(
                            style: TextButton.styleFrom(
                              minimumSize: const Size(44, 44),
                              shape: shape,
                              foregroundColor: c.inkBody,
                            ),
                            icon: const Icon(Icons.copy_outlined, size: 17),
                            onPressed: () => copy(data),
                            label: const Text('复制详情'),
                          ),
                        ),
                        if (active && running)
                          Flexible(
                            child: TextButton(
                              style: TextButton.styleFrom(
                                foregroundColor: c.danger,
                                minimumSize: const Size(44, 44),
                                shape: shape,
                              ),
                              onPressed: closing ? null : disconnect,
                              child: Text(closing ? '正在断开…' : '断开连接'),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
