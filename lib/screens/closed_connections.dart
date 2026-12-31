part of 'real_connections_screen.dart';

/// The telemetry service replaces the list on rate ticks but retains the
/// immutable closed entries. Ignore unrelated rate and chart notifications.
class _ClosedSnapshot {
  const _ClosedSnapshot(this.items);
  final List<TrackedConnection> items;
  @override
  bool operator ==(Object other) =>
      other is _ClosedSnapshot && listEquals(items, other.items);
  @override
  int get hashCode => Object.hashAll(items);
}

class _HistoryColumns extends StatelessWidget {
  const _HistoryColumns({required this.style});
  final TextStyle style;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: DefaultTextStyle(
      style: style,
      child: const Row(
        children: [
          Expanded(flex: 5, child: Text('目标与应用')),
          Expanded(flex: 4, child: Text('策略与规则')),
          SizedBox(width: 116, child: Text('关闭时间')),
          SizedBox(width: 92, child: Text('时长')),
          SizedBox(width: 114, child: Text('流量', textAlign: TextAlign.end)),
          SizedBox(width: 32),
        ],
      ),
    ),
  );
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    super.key,
    required this.tc,
    required this.wide,
    required this.pro,
    required this.mask,
    required this.duration,
    required this.detail,
  });
  final TrackedConnection tc;
  final bool wide, pro, mask;
  final String duration;
  final VoidCallback detail;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context), item = tc.item;
    final main = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w500,
      color: c.ink,
    );
    final subtle = TextStyle(
      fontSize: 12.5,
      color: c.inkMuted,
      height: 1.45,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final value = subtle.copyWith(color: c.inkBody, fontSize: 13);
    final raw = item.domain;
    final address =
        mask &&
            (raw.contains(':') ||
                RegExp(r'^(?:\d{1,3}\.){3}\d{1,3}$').hasMatch(raw))
        ? maskIpAddress(raw)
        : raw;
    final host = item.port.isEmpty ? address : '$address:${item.port}';
    final closed = tc.closedAt?.toLocal();
    String digits(int i) => i.toString().padLeft(2, '0');
    final date = closed == null
        ? ''
        : '${closed.year}-${digits(closed.month)}-${digits(closed.day)}';
    final time = closed == null
        ? '—'
        : '${digits(closed.hour)}:${digits(closed.minute)}:${digits(closed.second)}';
    final chain = pro && item.chains.isNotEmpty
        ? item.chains.join(' → ')
        : item.outboundNode;
    final rule = item.rule.isEmpty ? '未知规则' : item.rule;
    final total = formatBytes(tc.totalBytes);
    final up = '↑ ${formatBytes(item.upload)}',
        down = '↓ ${formatBytes(item.download)}';
    Widget line(String text, TextStyle style) =>
        Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    Widget target() => Tooltip(message: host, child: line(host, main));
    final meta = '${item.protocolLabel}  ·  ${item.appName}';
    Widget stack(Widget heading, Widget sub) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [heading, const SizedBox(height: 3), sub],
    );
    return Column(
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey(('history-detail', tc.id, tc.firstSeen, tc.closedAt)),
            onTap: detail,
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 13),
              child: wide
                  ? Row(
                      children: [
                        Expanded(
                          flex: 5,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 14),
                            child: stack(target(), line(meta, subtle)),
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 14),
                            child: stack(
                              EmojiText(
                                chain,
                                style: main,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              line(rule, subtle),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 116,
                          child: stack(line(time, value), line(date, subtle)),
                        ),
                        SizedBox(width: 92, child: line(duration, value)),
                        SizedBox(
                          width: 114,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              if (pro) ...[
                                Text(down, style: value),
                                Text(up, style: subtle),
                              ] else
                                Text(total, style: main),
                            ],
                          ),
                        ),
                        SizedBox(
                          width: 32,
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Icon(
                              Icons.chevron_right,
                              size: 18,
                              color: c.inkMuted,
                            ),
                          ),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(child: target()),
                            const SizedBox(width: 10),
                            Text(total, style: value),
                          ],
                        ),
                        const SizedBox(height: 4),
                        EmojiText(
                          [meta, chain, if (pro) rule].join('  ·  '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: subtle,
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            Text('$date $time', style: subtle),
                            Text('时长 $duration', style: subtle),
                            if (pro) Text('$down  $up', style: subtle),
                          ],
                        ),
                      ],
                    ),
            ),
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}
