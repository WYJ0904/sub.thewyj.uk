import 'package:material_ui/material_ui.dart';

import '../emoji/emoji.dart';
import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';

/// 节点与策略组页（FlClash v0.9.5 & CMFA 对齐：分组切换、搜索、排序、隐藏超时、延迟标识）
class NodesScreen extends StatefulWidget {
  const NodesScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<NodesScreen> createState() => _NodesScreenState();
}

class _NodesScreenState extends State<NodesScreen> {
  int _selectedGroup = 0;
  String _query = '';
  bool _sortByLatency = false;
  bool _hideTimeout = false;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final group = kMockGroups[_selectedGroup];
    var nodes = group.nodes.where((n) {
      if (_hideTimeout && n.latencyMs < 0) return false;
      if (_query.trim().isEmpty) return true;
      final q = _query.trim().toLowerCase();
      final regionInfo = EmojiRenderer.regions.lookup(n.regionCode);
      return n.name.toLowerCase().contains(q) ||
          n.protocol.toLowerCase().contains(q) ||
          n.regionCode.toLowerCase().contains(q) ||
          (regionInfo?.en.toLowerCase().contains(q) ?? false) ||
          (regionInfo?.zhCn.toLowerCase().contains(q) ?? false) ||
          (regionInfo?.zhTw.toLowerCase().contains(q) ?? false);
    }).toList();

    if (_sortByLatency) {
      nodes.sort((a, b) {
        if (a.latencyMs < 0 && b.latencyMs < 0) return 0;
        if (a.latencyMs < 0) return 1;
        if (b.latencyMs < 0) return -1;
        return a.latencyMs.compareTo(b.latencyMs);
      });
    }

    final isPro = widget.state.isProMode;
    final onlineCount = group.nodes.where((n) => n.latencyMs >= 0).length;
    final avgLatency = onlineCount == 0
        ? 0
        : (group.nodes
                    .where((n) => n.latencyMs >= 0)
                    .fold<int>(0, (acc, n) => acc + n.latencyMs) /
                onlineCount)
            .round();

    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.isDesktopLayout ? 22 : 14,
        widget.isDesktopLayout ? 14 : 10,
        widget.isDesktopLayout ? 22 : 14,
        14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MeridianPageHeader(
            title: isPro ? '节点与代理组' : '节点',
            trailing: [
              MeridianButton(
                label: '测速',
                icon: Icons.speed_outlined,
                compact: true,
                onPressed: () {
                  widget.state.notifyMockAction('已执行模拟并发测速（未发出网络探测）');
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          // 策略组栏
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var index = 0; index < kMockGroups.length; index++) ...[
                    if (index > 0) const SizedBox(width: 6),
                    Builder(
                      builder: (context) {
                        final g = kMockGroups[index];
                        final active = index == _selectedGroup;
                        return Semantics(
                          button: true,
                          selected: active,
                          child: Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(MeridianRadii.sm),
                              onTap: () => setState(() => _selectedGroup = index),
                              child: Container(
                                constraints: const BoxConstraints(minHeight: 36),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: active ? c.accentSoft : c.surface,
                                  borderRadius: BorderRadius.circular(MeridianRadii.sm),
                                  border: Border.all(
                                    color: active ? c.accent : c.hairline,
                                  ),
                                ),
                                child: EmojiText(
                                  isPro ? '${g.name} · ${g.type} · ${g.nodes.length}' : g.name,
                                  emojiSize: 13.5,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                                    color: active ? c.accent : c.inkBody,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (isPro) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                  '类型：${group.type}',
                  style: monoStyle(context, size: 11, color: c.inkMuted),
                ),
                Text(
                  '可用：$onlineCount/${group.nodes.length}',
                  style: monoStyle(context, size: 11, color: c.ok),
                ),
                Text(
                  '平均延迟：${avgLatency}ms',
                  style: monoStyle(context, size: 11, color: c.inkBody),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          // 搜索与筛选工具栏（窄屏自动换行，绝不溢出）
          LayoutBuilder(
            builder: (context, constraints) {
              final searchField = ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 34),
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  style: TextStyle(fontSize: 13, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '搜索节点名称、地区或协议',
                    hintStyle: TextStyle(fontSize: 12.5, color: c.inkMuted),
                    prefixIcon: Icon(
                      Icons.search,
                      size: 16,
                      color: c.inkMuted,
                    ),
                    filled: true,
                    fillColor: c.surface,
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(MeridianRadii.sm),
                      borderSide: BorderSide(color: c.hairline),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(MeridianRadii.sm),
                      borderSide: BorderSide(color: c.accent),
                    ),
                  ),
                ),
              );
              final filters = [
                MeridianFilterChip(
                  label: '延迟排序',
                  selected: _sortByLatency,
                  height: 34,
                  onTap: () => setState(() => _sortByLatency = !_sortByLatency),
                ),
                MeridianFilterChip(
                  label: '隐藏超时',
                  selected: _hideTimeout,
                  height: 34,
                  onTap: () => setState(() => _hideTimeout = !_hideTimeout),
                ),
              ];
              if (constraints.maxWidth < 400) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    searchField,
                    const SizedBox(height: 6),
                    Wrap(spacing: 6, runSpacing: 6, children: filters),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: searchField),
                  const SizedBox(width: 8),
                  filters[0],
                  const SizedBox(width: 6),
                  filters[1],
                ],
              );
            },
          ),
          const SizedBox(height: 10),
          // 节点网格 / 列表
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(MeridianRadii.lg),
                border: Border.all(color: c.hairline),
              ),
              clipBehavior: Clip.antiAlias,
              child: nodes.isEmpty
                  ? Center(
                      child: Text(
                        '没有匹配的模拟节点',
                        style: TextStyle(fontSize: 13, color: c.inkMuted),
                      ),
                    )
                  : ListView.separated(
                      itemCount: nodes.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: c.hairline),
                      itemBuilder: (context, index) {
                        final node = nodes[index];
                        final selected = widget.state.nodeName == node.name &&
                            widget.state.groupName == group.name;
                        return InkWell(
                          onTap: () {
                            widget.state.selectRegion(
                              node.regionCode,
                              group: group.name,
                              node: node.name,
                            );
                            widget.state.setTab(NavTab.home);
                          },
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: isPro ? 9 : 11,
                            ),
                            color: selected ? c.accentSoft : Colors.transparent,
                            child: Row(
                              children: [
                                MiniFlagSwatch(
                                  code: node.regionCode,
                                  width: 26,
                                  height: 18,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      EmojiText(
                                        node.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        emojiSize: 15,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: selected
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                          color: selected ? c.accent : c.ink,
                                        ),
                                      ),
                                      if (isPro) ...[
                                        const SizedBox(height: 2),
                                        Row(
                                          children: [
                                            Text(
                                              node.protocol,
                                              style: monoStyle(
                                                context,
                                                size: 11,
                                                color: c.inkMuted,
                                              ),
                                            ),
                                            if (node.isUdp) ...[
                                              const SizedBox(width: 8),
                                              Text(
                                                'UDP',
                                                style: monoStyle(
                                                  context,
                                                  size: 10.5,
                                                  color: c.inkMuted,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                DelayBadge(latencyMs: node.latencyMs),
                                const SizedBox(width: 10),
                                Icon(
                                  selected
                                      ? Icons.check_circle
                                      : Icons.radio_button_unchecked,
                                  size: 16,
                                  color: selected ? c.accent : c.hairlineStrong,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
