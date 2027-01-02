import 'package:material_ui/material_ui.dart';

import '../emoji/emoji.dart';
import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';

/// 请求记录页（模拟连接列表、规则命中、出口链路与搜索筛选）
class RequestsScreen extends StatefulWidget {
  const RequestsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<RequestsScreen> createState() => _RequestsScreenState();
}

class _RequestsScreenState extends State<RequestsScreen> {
  String _query = '';
  String _network = '全部';

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final items = kMockRequests.where((item) {
      if (_network != '全部' && item.network != _network) return false;
      if (_query.trim().isEmpty) return true;
      final q = _query.trim().toLowerCase();
      return item.host.toLowerCase().contains(q) ||
          item.rule.toLowerCase().contains(q) ||
          item.chain.toLowerCase().contains(q);
    }).toList();

    final isPro = widget.state.isProMode;
    final totalDownKb = items.fold<double>(0, (acc, e) => acc + e.downKb);
    final totalUpKb = items.fold<double>(0, (acc, e) => acc + e.upKb);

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
            title: isPro ? '活跃连接' : '连接',
            trailing: [
              MeridianButton(
                label: '断开全部',
                compact: true,
                danger: true,
                onPressed: () =>
                    widget.state.notifyMockAction('已模拟清空活跃连接（无真实连接）'),
              ),
            ],
          ),
          if (isPro) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                  '活跃：${items.length} 条',
                  style: monoStyle(context, size: 11, color: c.inkMuted),
                ),
                Text(
                  '↓ ${formatSpeedKb(totalDownKb)}',
                  style: monoStyle(context, size: 11, color: c.accent),
                ),
                Text(
                  '↑ ${formatSpeedKb(totalUpKb)}',
                  style: monoStyle(context, size: 11, color: c.uploadLine),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final search = ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 34),
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  style: TextStyle(fontSize: 13, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '过滤域名、规则或出口链路',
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
              final pills = [
                for (final net in const ['全部', 'TCP', 'UDP', 'QUIC'])
                  MeridianFilterChip(
                    label: net,
                    selected: _network == net,
                    monospace: true,
                    height: 34,
                    onTap: () => setState(() => _network = net),
                  ),
              ];
              if (constraints.maxWidth < 480) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    search,
                    const SizedBox(height: 6),
                    Wrap(spacing: 6, runSpacing: 6, children: pills),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: search),
                  const SizedBox(width: 8),
                  for (final p in pills) ...[
                    const SizedBox(width: 4),
                    p,
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: 10),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(MeridianRadii.lg),
                border: Border.all(color: c.hairline),
              ),
              clipBehavior: Clip.antiAlias,
              child: ListView.separated(
                itemCount: items.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 1, color: c.hairline),
                itemBuilder: (context, index) {
                  final item = items[index];
                  final isReject = item.chain.contains('REJECT');
                  return InkWell(
                    onTap: () => _showDetail(context, item),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 44,
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: c.surfaceSubtle,
                              borderRadius: BorderRadius.circular(
                                MeridianRadii.xs,
                              ),
                              border: Border.all(color: c.hairline),
                            ),
                            child: Text(
                              item.network,
                              style: monoStyle(
                                context,
                                size: 10.5,
                                color: c.inkMuted,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.host,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: monoStyle(
                                    context,
                                    size: 12.5,
                                    weight: FontWeight.w600,
                                    color: c.ink,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                EmojiText(
                                  isPro
                                      ? '${item.process}  ·  ${item.rule}  →  ${item.chain}'
                                      : item.chain,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  emojiSize: 13,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: isReject ? c.danger : c.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                '↓ ${formatSpeedKb(item.downKb)}',
                                style: monoStyle(
                                  context,
                                  size: 11,
                                  color: c.accent,
                                ),
                              ),
                              Text(
                                item.time,
                                style: monoStyle(
                                  context,
                                  size: 10.5,
                                  color: c.inkMuted,
                                ),
                              ),
                            ],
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

  void _showDetail(BuildContext context, MockRequestItem item) {
    final c = MeridianColors.of(context);
    final reducedMotion = widget.state.reducedMotionOverride ||
        MediaQuery.disableAnimationsOf(context);
    showMeridianModal<void>(
      context: context,
      maxWidth: 460,
      maxHeightFactor: 0.78,
      reducedMotion: reducedMotion,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('连接详情', style: Theme.of(ctx).textTheme.titleMedium),
                const SizedBox(width: 8),
                const SimDataBadge(compact: true),
                const Spacer(),
                IconButton(
                  tooltip: '关闭',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(ctx).pop(),
                  icon: Icon(Icons.close, size: 18, color: c.inkMuted),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Divider(height: 1, color: c.hairline),
            const SizedBox(height: 8),
            for (final pair in [
              ('目标地址', item.host),
              ('协议', item.network),
              ('来源进程', item.process),
              ('命中规则', item.rule),
              ('出口链路', item.chain),
              ('下行速率', formatSpeedKb(item.downKb)),
              ('上行速率', formatSpeedKb(item.upKb)),
              ('建立时间', item.time),
            ])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 68,
                      child: Text(
                        pair.$1,
                        style: TextStyle(fontSize: 12, color: c.inkMuted),
                      ),
                    ),
                    Expanded(
                      child: EmojiText(
                        pair.$2,
                        emojiSize: 13.5,
                        style: monoStyle(ctx, size: 12, color: c.ink),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: MeridianButton(
                label: '关闭',
                compact: true,
                reducedMotion: reducedMotion,
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
