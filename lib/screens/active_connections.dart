part of 'real_connections_screen.dart';

class _ConnectionList extends StatelessWidget {
  const _ConnectionList({
    required this.state,
    required this.pro,
    required this.running,
    required this.connections,
    required this.policies,
    required this.rules,
    required this.download,
    required this.upload,
    required this.totalBytes,
    required this.totalCount,
    required this.closedCount,
    required this.closed,
  });
  final _RealConnectionsScreenState state;
  final bool pro, running, closed;
  final List<TrackedConnection> connections;
  final List<String> policies, rules;
  final double download, upload;
  final int totalBytes, totalCount, closedCount;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final current = state._selectedIds;
    final selecting = !closed && (pro || state.selecting);
    final canClose = running && !state.closing;
    final filtered =
        state._query.isNotEmpty ||
        state._protocolFilter != '全部' ||
        state._ruleFilter != '全部' ||
        state._policyFilter != '全部';
    final motion = MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: MeridianMotion.layout,
            reverseDuration: MeridianMotion.feedback,
            curve: MeridianMotion.curve,
          );
    void reset() => state.updateView(() {
      state._query = '';
      state.search.clear();
      state._protocolFilter = state._ruleFilter = state._policyFilter = '全部';
    });
    void history() => state.updateView(() {
      state._query = '';
      state.search.clear();
      state._protocolFilter = state._ruleFilter = state._policyFilter = '全部';
      state._previousSort = state._sortMode;
      state._sortMode = ConnectionSortMode.timeDesc;
      state.focus.unfocus();
      state._showClosed = true;
      state.selecting = false;
      current.clear();
    });
    final label = TextStyle(
      color: c.inkMuted,
      fontSize: 13,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    Widget filter(
      String title,
      String value,
      List<String> options,
      ValueChanged<String> onSelect,
    ) => PopupMenuButton<String>(
      tooltip: '筛选$title',
      popUpAnimationStyle: motion,
      onSelected: (v) => state.updateView(() => onSelect(v)),
      itemBuilder: (_) => [
        for (final op in options)
          CheckedPopupMenuItem(
            value: op,
            checked: op == value,
            child: EmojiText(
              op == '全部' ? '全部$title' : op,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      child: Container(
        constraints: const BoxConstraints(maxWidth: 152, minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: EmojiText(
                value == '全部' ? title : value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: value == '全部' ? c.inkBody : c.accent,
                ),
              ),
            ),
            Icon(Icons.expand_more, size: 17, color: c.inkMuted),
          ],
        ),
      ),
    );
    return LayoutBuilder(
      builder: (ctx, box) {
        final wide =
            box.maxWidth >= 740 &&
            MediaQuery.textScalerOf(context).scale(14) < 19;
        final pad = wide ? 32.0 : 16.0;
        final all =
            connections.isNotEmpty &&
            connections.every((tc) => current.contains(tc.id));
        final controls = Wrap(
          spacing: 2,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            filter(
              '协议',
              state._protocolFilter,
              {
                '全部',
                'TCP',
                'UDP',
                'QUIC',
                ...(closed
                        ? state.core.telemetry.closedConnections
                        : state.core.telemetry.activeConnections)
                    .map((e) => e.item.protocolLabel),
              }.toList(),
              (v) => state._protocolFilter = v,
            ),
            filter(
              '策略',
              state._policyFilter,
              policies,
              (v) => state._policyFilter = v,
            ),
            filter(
              '规则',
              state._ruleFilter,
              rules,
              (v) => state._ruleFilter = v,
            ),
            PopupMenuButton<ConnectionSortMode>(
              tooltip: '连接排序',
              popUpAnimationStyle: motion,
              icon: Icon(
                Icons.sort,
                size: 20,
                color: state._sortMode == ConnectionSortMode.timeDesc
                    ? c.inkMuted
                    : c.accent,
              ),
              itemBuilder: (_) => [
                for (final m in ConnectionSortMode.values)
                  CheckedPopupMenuItem(
                    value: m,
                    checked: m == state._sortMode,
                    enabled:
                        !closed ||
                        m != ConnectionSortMode.speedDesc ||
                        state.core.telemetry.closedConnections.any(
                          (t) => t.upSpeedBps != 0 || t.downSpeedBps != 0,
                        ),
                    child: Text(
                      closed && m == ConnectionSortMode.speedDesc
                          ? '实时速率（已结束）'
                          : m.label,
                    ),
                  ),
              ],
              onSelected: (m) => state.updateView(() => state._sortMode = m),
            ),
            if (filtered)
              IconButton(
                tooltip: '清除筛选',
                icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                onPressed: reset,
              ),
          ],
        );
        final search = TextField(
          controller: state.search,
          focusNode: state.focus,
          onChanged: (v) => state.updateView(() => state._query = v),
          style: TextStyle(fontSize: 14, color: c.ink),
          decoration: InputDecoration(
            isDense: true,
            hintText: wide ? '搜索域名、IP、应用或规则' : '搜索域名、应用或节点',
            hintStyle: label,
            prefixIcon: Icon(Icons.search, size: 19, color: c.inkMuted),
            suffixIcon: state.search.text.isEmpty
                ? null
                : IconButton(
                    onPressed: () => state.updateView(() {
                      state.search.clear();
                      state._query = '';
                    }),
                    tooltip: '清空搜索',
                    icon: const Icon(Icons.close, size: 17),
                  ),
            filled: true,
            fillColor: c.surfaceSubtle,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 14,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(
                color: c.accent.withValues(alpha: .55),
                width: 1.5,
              ),
            ),
          ),
        );
        final menu = PopupMenuButton<String>(
          tooltip: '连接操作',
          popUpAnimationStyle: motion,
          icon: const Icon(Icons.more_horiz, size: 20),
          itemBuilder: (_) => [
            if (!pro)
              PopupMenuItem(
                value: 'multi',
                child: Text(selecting ? '结束多选' : '多选连接'),
              ),
            if (!wide)
              PopupMenuItem(
                value: 'history',
                child: Text('已关闭 ($closedCount)'),
              ),
            PopupMenuItem(
              value: 'all',
              enabled: canClose && totalCount > 0,
              child: Text(
                '断开全部',
                style: TextStyle(
                  color: canClose && totalCount > 0 ? c.danger : c.inkMuted,
                ),
              ),
            ),
          ],
          onSelected: (key) {
            switch (key) {
              case 'history':
                history();
              case 'multi':
                state.updateView(() {
                  state.selecting = !state.selecting;
                  current.clear();
                });
              case 'all':
                state.disconnect(all: true);
            }
          },
        );
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                state.focus.requestFocus,
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (state.focus.hasFocus) {
                if (state.search.text.isNotEmpty) {
                  state.updateView(() {
                    state.search.clear();
                    state._query = '';
                  });
                } else {
                  state.focus.unfocus();
                }
                return;
              }
              if (state.search.text.isNotEmpty) {
                state.updateView(() {
                  state.search.clear();
                  state._query = '';
                });
                return;
              }
              if (closed && !filtered) {
                state.returnToLive();
              }
            },
          },
          child: Focus(
            autofocus: true,
            child: CustomScrollView(
              key: PageStorageKey(
                closed ? 'connections-closed' : 'connections-active',
              ),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(pad, wide ? 20 : 8, pad, 0),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            if (closed)
                              IconButton(
                                tooltip:
                                    '返回${UiTerminology.connectionsTitle(simple: !pro)}',
                                onPressed: state.returnToLive,
                                icon: const Icon(Icons.arrow_back, size: 20),
                              ),
                            Expanded(
                              child: Text(
                                closed
                                    ? '已关闭连接'
                                    : UiTerminology.connectionsTitle(
                                        simple: !pro,
                                      ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: wide ? 20 : 18,
                                  fontWeight: FontWeight.w600,
                                  color: c.ink,
                                ),
                              ),
                            ),
                            if (closed)
                              IconButton(
                                tooltip: '清空记录',
                                onPressed: totalCount > 0
                                    ? state.clearClosed
                                    : null,
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                ),
                              )
                            else if (wide)
                              TextButton.icon(
                                key: const ValueKey('history-open'),
                                onPressed: history,
                                style: TextButton.styleFrom(
                                  foregroundColor: c.inkBody,
                                ),
                                icon: const Icon(Icons.history, size: 18),
                                label: Text('已关闭 ($closedCount)'),
                              ),
                            if (current.isNotEmpty)
                              TextButton(
                                onPressed: canClose
                                    ? () => state.disconnect()
                                    : null,
                                child: Text(
                                  '断开选中 (${current.length})',
                                  style: TextStyle(color: c.danger),
                                ),
                              ),
                            if (!closed) menu,
                          ],
                        ),
                        SizedBox(height: wide ? 22 : 8),
                        Wrap(
                          spacing: wide ? 24 : 14,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              filtered
                                  ? '显示 ${connections.length} / $totalCount 条'
                                  : '$totalCount 条连接',
                              style: TextStyle(
                                fontSize: 14,
                                color: c.ink,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (closed) ...[
                              Text(
                                '${filtered ? '全部累计' : '累计'} ${formatBytes(totalBytes)}',
                                style: label,
                              ),
                            ] else if (running || totalCount > 0) ...[
                              Text(
                                '↓ ${formatRateBps(download)}',
                                style: label.copyWith(color: c.accent),
                              ),
                              Text(
                                '↑ ${formatRateBps(upload)}',
                                style: label.copyWith(color: c.inkBody),
                              ),
                              if (pro)
                                Text(
                                  '累计 ${formatBytes(totalBytes)}',
                                  style: label,
                                ),
                            ] else
                              Text('服务未启动', style: label),
                          ],
                        ),
                        const SizedBox(height: 16),
                        if (wide)
                          Row(
                            children: [
                              Expanded(child: search),
                              const SizedBox(width: 12),
                              controls,
                            ],
                          )
                        else ...[
                          search,
                          Align(
                            alignment: Alignment.centerRight,
                            child: controls,
                          ),
                        ],
                        if (wide) const SizedBox(height: 12),
                        if (closed && wide && connections.isNotEmpty)
                          _HistoryColumns(style: label)
                        else if (!closed && connections.isNotEmpty) ...[
                          Row(
                            children: [
                              if (selecting)
                                Tooltip(
                                  message: all ? '取消全选' : '全选当前',
                                  child: Checkbox(
                                    side: BorderSide(
                                      color: c.inkMuted.withValues(alpha: .6),
                                      width: 1.25,
                                    ),
                                    value: all
                                        ? true
                                        : current.isEmpty
                                        ? false
                                        : null,
                                    tristate: true,
                                    onChanged: (_) => state.updateView(() {
                                      current.clear();
                                      if (!all) {
                                        current.addAll(
                                          connections.map((tc) => tc.id),
                                        );
                                      }
                                    }),
                                  ),
                                ),
                              if (wide) ...[
                                Expanded(
                                  flex: 5,
                                  child: Text('目标与应用', style: label),
                                ),
                                Expanded(
                                  flex: 4,
                                  child: Text('策略与规则', style: label),
                                ),
                                SizedBox(
                                  width: 84,
                                  child: Text('时长', style: label),
                                ),
                                SizedBox(
                                  width: 128,
                                  child: Text(
                                    '速率与用量',
                                    textAlign: TextAlign.end,
                                    style: label,
                                  ),
                                ),
                                const SizedBox(width: 48),
                              ] else if (selecting)
                                Text('全选当前', style: label),
                            ],
                          ),
                          if (!selecting && wide) const SizedBox(height: 10),
                        ],
                        const Divider(),
                      ],
                    ),
                  ),
                ),
                if (connections.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              closed ? Icons.history : Icons.cable_outlined,
                              size: 32,
                              color: c.inkMuted,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              filtered
                                  ? '没有匹配的连接'
                                  : closed
                                  ? '暂无已关闭连接记录'
                                  : running
                                  ? '暂无活跃连接'
                                  : '服务未启动',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            if (!closed || filtered) const SizedBox(height: 8),
                            if (!closed || filtered)
                              Text(
                                filtered
                                    ? '试试其他关键词或筛选条件。'
                                    : running
                                    ? '等待新连接。'
                                    : '在首页启动代理服务后，即可查看经过 Meridian 的连接。',
                                textAlign: TextAlign.center,
                                style: label,
                              ),
                            if (filtered)
                              TextButton(
                                onPressed: reset,
                                child: const Text('清除筛选'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, 0, pad, 24),
                    sliver: SliverList.builder(
                      itemCount: connections.length,
                      itemBuilder: (ctx, i) {
                        final tc = connections[i];
                        if (closed) {
                          return _HistoryRow(
                            key: ObjectKey(tc),
                            tc: tc,
                            wide: wide,
                            pro: pro,
                            mask: state.core.maskIp,
                            duration: state._formatDuration(tc.duration),
                            detail: () => state._showDetailModal(context, tc),
                          );
                        }
                        return _LiveRow(
                          key: ValueKey(tc.id),
                          tc: tc,
                          wide: wide,
                          pro: pro,
                          mask: state.core.maskIp,
                          duration: state._formatDuration(tc.duration),
                          selected: current.contains(tc.id),
                          selecting: selecting,
                          toggle: () => state.updateView(() {
                            if (!current.add(tc.id)) current.remove(tc.id);
                          }),
                          detail: () => state._showDetailModal(context, tc),
                          close: canClose && tc.isActive
                              ? () => state.disconnect(id: tc.id)
                              : null,
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LiveRow extends StatelessWidget {
  const _LiveRow({
    super.key,
    required this.tc,
    required this.wide,
    required this.pro,
    required this.mask,
    required this.duration,
    required this.selected,
    required this.selecting,
    required this.toggle,
    required this.detail,
    required this.close,
  });
  final TrackedConnection tc;
  final bool wide, pro, mask, selected, selecting;
  final String duration;
  final VoidCallback toggle, detail;
  final VoidCallback? close;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context), item = tc.item;
    final host = item.domain;
    final ip = _connIpv4Re.hasMatch(host) || host.contains(':');
    final destination = mask && ip ? maskIpAddress(host) : host;
    final address = destination + (item.port.isNotEmpty ? ':${item.port}' : '');
    final app = item.appName;
    final policy = pro
        ? (item.chains.isEmpty ? '未知节点' : item.chains.join(' → '))
        : item.outboundNode;
    final rule = item.rule.isEmpty ? '未知规则' : item.rule;
    final main = TextStyle(
      color: c.ink,
      fontWeight: FontWeight.w500,
      fontSize: 14,
    );
    final caption = TextStyle(
      color: c.inkMuted,
      fontSize: 12.5,
      height: 1.45,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final destinationText = Tooltip(
      message: address,
      child: Text(
        address,
        style: main,
        overflow: TextOverflow.ellipsis,
        maxLines: 1,
      ),
    );
    final chain = EmojiText(
      policy,
      style: wide ? main : caption,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final rates =
        '↓ ${formatRateBps(tc.downSpeedBps)}  ↑ ${formatRateBps(tc.upSpeedBps)}';
    final totals =
        '↓ ${formatBytes(item.download)}  ↑ ${formatBytes(item.upload)}';
    return Column(
      children: [
        AnimatedContainer(
          duration: MeridianMotion.duration(context),
          curve: MeridianMotion.curve,
          decoration: BoxDecoration(
            color: selected ? c.surfaceRaised : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: detail,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(
                  children: [
                    if (selecting)
                      Checkbox(
                        side: BorderSide(
                          color: c.inkMuted.withValues(alpha: .6),
                          width: 1.25,
                        ),
                        value: selected,
                        onChanged: (_) => toggle(),
                      ),
                    Expanded(
                      flex: 5,
                      child: Padding(
                        padding: EdgeInsets.only(right: wide ? 16 : 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            destinationText,
                            const SizedBox(height: 3),
                            Text(
                              [
                                item.protocolLabel,
                                app,
                                if (!wide && pro) rule,
                                if (!wide) duration,
                              ].join('  ·  '),
                              style: caption,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                            if (!wide) ...[
                              chain,
                              const SizedBox(height: 4),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  rates,
                                  style: caption.copyWith(color: c.inkBody),
                                ),
                              ),
                              if (pro)
                                Text(
                                  totals,
                                  style: caption,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                )
                              else
                                Text(
                                  formatBytes(tc.totalBytes),
                                  style: caption,
                                ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (wide) ...[
                      Expanded(
                        flex: 4,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              chain,
                              const SizedBox(height: 3),
                              Text(
                                rule,
                                style: caption,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 84,
                        child: Text(
                          duration,
                          style: caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      SizedBox(
                        width: 128,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '↓ ${formatRateBps(tc.downSpeedBps)}',
                                style: caption.copyWith(color: c.ink),
                              ),
                            ),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '↑ ${formatRateBps(tc.upSpeedBps)}',
                                style: caption,
                              ),
                            ),
                            if (pro)
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(totals, style: caption),
                              )
                            else
                              Text(formatBytes(tc.totalBytes), style: caption),
                          ],
                        ),
                      ),
                    ],
                    if (close != null)
                      IconButton(
                        tooltip: '断开连接',
                        onPressed: close,
                        icon: Icon(Icons.close, size: 17, color: c.inkMuted),
                      )
                    else if (wide)
                      const SizedBox(width: 48),
                  ],
                ),
              ),
            ),
          ),
        ),
        const Divider(),
      ],
    );
  }
}
