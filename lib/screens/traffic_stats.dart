part of 'real_logs_screen.dart';

extension _TrafficPage on _RealLogsScreenState {
  Future<void> _retention(int days) async {
    final history = core.telemetry.history;
    if (days == history.retentionDays) return;
    if (days < history.retentionDays) {
      final confirm = await showMeridianModal<bool>(
        context: context,
        maxWidth: 400,
        reducedMotion: MediaQuery.disableAnimationsOf(context),
        builder: (ctx) => SingleChildScrollView(
          padding: const EdgeInsets.all(22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('缩短保留时间？', style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 10),
              Text('将移除 $days 天以前的本地流量记录。此操作无法撤销。'),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('确认调整'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      if (confirm != true || !mounted) return;
    }
    try {
      await history.setRetentionDays(days);
      if (mounted) _updateView(() {});
    } catch (_) {
      _feedback('无法更新保留时间。');
    }
  }

  Widget _buildTrafficStatsTab(BuildContext context) {
    final telemetry = core.telemetry;
    final history = telemetry.history;
    final pm = widget.state.profileManager;
    return UiSlice(
      listenable: Listenable.merge([telemetry, widget.state, ?pm]),
      select: () => (
        telemetry.sessionUpBytes,
        telemetry.sessionDownBytes,
        telemetry.counterResetCount,
        history.bucketCount,
        history.retentionDays,
        history.isLoaded,
        pm?.activeProfile,
        widget.state.isProMode,
        core.maskIp,
        DateTime.now().day,
      ),
      builder: (context, _) {
        final pro = widget.state.isProMode;
        final profile = pm?.activeProfile;
        final quota = profile?.userinfo ?? SubscriptionUserinfo.empty;
        final summary = _cachedTrafficSummary(history);
        final rank = summary.rankFor(_dimension);
        final c = MeridianColors.of(context);
        final style = MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : const AnimationStyle(
                duration: MeridianMotion.layout,
                reverseDuration: MeridianMotion.feedback,
                curve: MeridianMotion.curve,
              );
        final heading = TextStyle(
          fontSize: 16,
          color: c.ink,
          fontWeight: FontWeight.w600,
        );
        final muted = TextStyle(fontSize: 13, color: c.inkMuted, height: 1.5);
        final range = Wrap(
          spacing: 2,
          children: [
            for (final item in TrafficRangeKind.values)
              Semantics(
                selected: _rangeKind == item,
                button: true,
                child: InkWell(
                  key: ValueKey('range-${item.name}'),
                  borderRadius: BorderRadius.circular(6),
                  onTap: () {
                    if (item == TrafficRangeKind.custom) {
                      _pickCustomRange(context);
                    } else {
                      _updateView(() => _rangeKind = item);
                    }
                  },
                  child: AnimatedContainer(
                    duration: MeridianMotion.duration(context),
                    curve: MeridianMotion.curve,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    constraints: const BoxConstraints(minHeight: 44),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(6),
                      color: item == _rangeKind
                          ? c.accentSoft
                          : Colors.transparent,
                    ),
                    child: Center(
                      widthFactor: 1,
                      child: Text(
                        item.label,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: item == _rangeKind
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: item == _rangeKind ? c.accent : c.inkMuted,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
        final menu = PopupMenuButton<int>(
          tooltip: '历史记录设置',
          color: c.surface,
          popUpAnimationStyle: style,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
          onSelected: (v) =>
              v == 0 ? _confirmClearHistory(context) : _retention(v),
          itemBuilder: (_) => [
            for (final days in [7, 14, 30, 90, 180, 365])
              CheckedPopupMenuItem(
                value: days,
                checked: history.retentionDays == days,
                child: Text('保留 $days 天'),
              ),
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 0,
              child: Text('清理历史', style: TextStyle(color: c.danger)),
            ),
          ],
          icon: const Icon(Icons.more_horiz, size: 20),
        );
        Widget summaryGroup(
          String title,
          String total,
          String detail, {
          bool primary = false,
        }) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: muted,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 5),
            Text(
              total,
              style: TextStyle(
                fontSize: primary ? 30 : 24,
                letterSpacing: -.4,
                color: c.ink,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 6),
            Text(detail, style: muted),
          ],
        );
        final local = summaryGroup(
          '本机用量 · ${_rangeKind.label}',
          formatBytes(summary.totalBytes),
          '下载 ${formatBytes(summary.totalDownBytes)}    上传 ${formatBytes(summary.totalUpBytes)}',
          primary: true,
        );
        final remote = summaryGroup(
          profile == null ? '订阅剩余流量' : '订阅剩余 · ${profileDisplayName(profile)}',
          quota.remainingDisplay,
          profile == null
              ? '未选择订阅'
              : !quota.hasAnyData
              ? '订阅未提供额度信息'
              : '总额 ${quota.totalDisplay}    到期 ${quota.expireDisplayWithStatus}',
        );
        final dimSelector = PopupMenuButton<TrafficDimension>(
          tooltip: '排行维度',
          popUpAnimationStyle: style,
          color: c.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
          onSelected: (d) => _updateView(() => _dimension = d),
          itemBuilder: (_) => [
            for (final d in TrafficDimension.values)
              CheckedPopupMenuItem(
                value: d,
                checked: d == _dimension,
                child: Text(d.label),
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '按${_dimension.label}',
                    style: TextStyle(color: c.ink, fontSize: 14),
                  ),
                  const SizedBox(width: 6),
                  Icon(Icons.expand_more, color: c.inkMuted, size: 18),
                ],
              ),
            ),
          ),
        );
        return LayoutBuilder(
          builder: (ctx, box) {
            final wide = box.maxWidth >= 620;
            return CustomScrollView(
              key: const PageStorageKey('traffic-statistics'),
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(child: range),
                          if (pro) ...[
                            if (wide)
                              Text(
                                '本地保留 ${history.retentionDays} 天',
                                style: muted,
                              ),
                            menu,
                          ],
                        ],
                      ),
                      if (_rangeKind == TrafficRangeKind.custom)
                        Text(
                          '${_fmtDate(summary.start)} 至 ${_fmtDate(summary.end)}',
                          style: muted,
                        ),
                      const SizedBox(height: 20),
                      if (wide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: local),
                            const SizedBox(width: 24),
                            Expanded(child: remote),
                          ],
                        )
                      else ...[
                        local,
                        const SizedBox(height: 18),
                        remote,
                      ],
                      if (telemetry.counterResetCount > 0)
                        Text(
                          '已处理 ${telemetry.counterResetCount} 次计数器重置',
                          style: muted,
                        ),
                      const SizedBox(height: 24),
                      const Divider(),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Expanded(child: Text('流量趋势', style: heading)),
                          _TrafficLegend(color: c.accent, label: '下载'),
                          const SizedBox(width: 14),
                          _TrafficLegend(color: c.uploadLine, label: '上传'),
                        ],
                      ),
                      if (summary.totalBytes == 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 36),
                          child: Center(
                            child: Text('此时段没有本机流量记录', style: muted),
                          ),
                        )
                      else
                        _TrafficChart(
                          key: ValueKey((summary.start, summary.end)),
                          points: summary.trend,
                        ),
                      const SizedBox(height: 10),
                      const Divider(),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(child: Text('用量排行', style: heading)),
                          dimSelector,
                        ],
                      ),
                      if (rank.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 20),
                          child: Center(child: Text('暂无可归类的流量', style: muted)),
                        ),
                    ],
                  ),
                ),
                SliverList.builder(
                  itemCount: pro ? rank.length : math.min(rank.length, 10),
                  itemBuilder: (context, i) {
                    final item = rank[i];
                    final name = _dimension == TrafficDimension.app
                        ? item.key.split(RegExp(r'[/\\]')).last
                        : core.maskIp &&
                              InternetAddress.tryParse(item.key) != null
                        ? maskIpAddress(item.key)
                        : LogRedactor.redact(item.key);
                    return _TrafficRank(
                      key: ValueKey((_dimension, item.key)),
                      item: item,
                      name: name,
                      index: i + 1,
                      wide: wide,
                    );
                  },
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            );
          },
        );
      },
    );
  }
}

class _TrafficRank extends StatelessWidget {
  const _TrafficRank({
    super.key,
    required this.index,
    required this.name,
    required this.item,
    required this.wide,
  });
  final int index;
  final String name;
  final TrafficRankItem item;
  final bool wide;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final secondary = TextStyle(fontSize: 12, color: c.inkMuted);
    final share = (item.share * 100).toStringAsFixed(1);
    final transfers =
        '↓ ${formatBytes(item.downBytes)}   ↑ ${formatBytes(item.upBytes)}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          SizedBox(width: 32, child: Text('$index', style: secondary)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: name,
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: c.ink,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                    if (wide) ...[
                      Text(transfers, style: secondary),
                      const SizedBox(width: 22),
                    ],
                    Text('$share%', style: secondary),
                    const SizedBox(width: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 86),
                      child: Text(
                        formatBytes(item.totalBytes),
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: c.ink,
                        ),
                      ),
                    ),
                  ],
                ),
                if (!wide)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(transfers, style: secondary),
                  ),
                const SizedBox(height: 9),
                LinearProgressIndicator(
                  value: item.share.clamp(0.0, 1.0),
                  color: c.accent,
                  backgroundColor: c.surfaceRaised,
                  minHeight: 3,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TrafficLegend extends StatelessWidget {
  const _TrafficLegend({required this.color, required this.label});
  final Color color;
  final String label;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(Icons.circle, color: color, size: 8),
      const SizedBox(width: 6),
      Text(
        label,
        style: TextStyle(
          color: MeridianColors.of(context).inkMuted,
          fontSize: 12,
        ),
      ),
    ],
  );
}

class _TrafficChart extends StatefulWidget {
  const _TrafficChart({super.key, required this.points});
  final List<TrafficTrendPoint> points;
  @override
  State<_TrafficChart> createState() => _TrafficChartState();
}

class _TrafficChartState extends State<_TrafficChart> {
  int? index;
  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final points = widget.points;
    final selected = index != null && index! < points.length
        ? points[index!]
        : null;
    if (points.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            selected == null
                ? (points.first.label.contains(':') ? '每小时用量' : '每日用量')
                : '${selected.at.month}/${selected.at.day} ${selected.label.contains(':') ? selected.label : ''}   ↓ ${formatBytes(selected.downBytes)}   ↑ ${formatBytes(selected.upBytes)}',
            style: TextStyle(fontSize: 12, color: c.inkMuted),
          ),
        ),
        LayoutBuilder(
          builder: (context, box) {
            final width = math.max(box.maxWidth, points.length * 7.0);
            void choose(double dx) {
              final next = (dx / width * points.length).floor().clamp(
                0,
                points.length - 1,
              );
              if (index != next) setState(() => index = next);
            }

            return Scrollbar(
              controller: scroll,
              thumbVisibility: width > box.maxWidth,
              child: SingleChildScrollView(
                controller: scroll,
                scrollDirection: Axis.horizontal,
                child: MouseRegion(
                  onHover: (event) => choose(event.localPosition.dx),
                  onExit: (_) {
                    if (mounted && index != null) setState(() => index = null);
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (event) => choose(event.localPosition.dx),
                    child: RepaintBoundary(
                      child: Semantics(
                        label: '流量趋势，选择时段查看下载与上传用量',
                        child: CustomPaint(
                          size: Size(width, 165),
                          painter: _TrafficPainter(points, c, index),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _TrafficPainter extends CustomPainter {
  const _TrafficPainter(this.points, this.c, this.selected);
  final List<TrafficTrendPoint> points;
  final MeridianColors c;
  final int? selected;
  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty || size.width <= 0) return;
    final maxValue = points.fold<int>(
      1,
      (m, p) => math.max(m, math.max(p.downBytes, p.upBytes)),
    );
    const top = 20.0;
    final base = size.height - 28;
    final h = base - top;
    void text(String value, double x, double y) {
      final label = TextPainter(
        text: TextSpan(
          text: value,
          style: TextStyle(color: c.inkMuted, fontSize: 11),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(
        canvas,
        Offset(
          (x - label.width / 2).clamp(
            0.0,
            math.max(0.0, size.width - label.width),
          ),
          y,
        ),
      );
      label.dispose();
    }

    text(formatBytes(maxValue), 0, 0);
    final grid = Paint()
      ..color = c.hairline
      ..strokeWidth = 1;
    for (final y in [top, top + h / 2, base]) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final step = size.width / points.length;
    final bar = math.min(14.0, step * .34);
    final spacing = math.min(1.5, step * .055);
    final labelStep = (52 / step).ceil().clamp(1, points.length);
    for (final (i, p) in points.indexed) {
      final x = (i + .5) * step;
      if (selected == i) {
        canvas.drawRect(
          Rect.fromLTWH(step * i, top, step, h),
          Paint()..color = c.accentSoft,
        );
      }
      void draw(double start, int value, Color color) {
        if (value <= 0) return;
        final height = math.max(1.0, value / maxValue * h);
        canvas.drawRRect(
          RRect.fromRectAndCorners(
            Rect.fromLTWH(start, base - height, bar, height),
            topLeft: const Radius.circular(2),
            topRight: const Radius.circular(2),
          ),
          Paint()..color = color,
        );
      }

      draw(x - bar - spacing, p.downBytes, c.accent);
      draw(x + spacing, p.upBytes, c.uploadLine);
      if (i % labelStep == 0) text(p.label, x, base + 6);
    }
  }

  @override
  bool shouldRepaint(_TrafficPainter old) =>
      old.points != points || old.c != c || old.selected != selected;
}
