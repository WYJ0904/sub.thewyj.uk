import 'package:material_ui/material_ui.dart';

import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';

/// 订阅管理页（演示余量、更新、导入、二维码分享入口，不修改真实订阅服务）
class SubscriptionsScreen extends StatelessWidget {
  const SubscriptionsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isDesktopLayout ? 22 : 16,
        isDesktopLayout ? 14 : 10,
        isDesktopLayout ? 22 : 16,
        14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MeridianPageHeader(
            title: '订阅与配置',
            trailing: [
              MeridianButton(
                label: '更新全部',
                icon: Icons.sync,
                compact: true,
                onPressed: () =>
                    state.notifyMockAction('已模拟刷新全部订阅（未请求真实服务）'),
              ),
              MeridianButton(
                label: '添加订阅',
                icon: Icons.add,
                primary: true,
                compact: true,
                onPressed: () =>
                    state.notifyMockAction('添加订阅表单将在后续正式版本接入'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(MeridianRadii.lg),
                border: Border.all(color: c.hairline),
              ),
              clipBehavior: Clip.antiAlias,
              child: ListView.separated(
                itemCount: kMockSubscriptions.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 1, color: c.hairline),
                itemBuilder: (context, index) {
                  final sub = kMockSubscriptions[index];
                  final active = index == state.activeSubscriptionIndex;
                  return InkWell(
                    onTap: () => state.setActiveSubscription(index),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      color: active ? c.accentSoft : Colors.transparent,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                active
                                    ? Icons.check_box
                                    : Icons.check_box_outline_blank,
                                size: 17,
                                color: active ? c.accent : c.inkMuted,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  sub.name,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                    color: active ? c.accent : c.ink,
                                  ),
                                ),
                              ),
                              Text(
                                '${sub.nodeCount} 节点',
                                style: monoStyle(
                                  context,
                                  size: 11.5,
                                  color: c.inkMuted,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Padding(
                            padding: const EdgeInsets.only(left: 27),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${sub.provider}  ·  更新于 ${sub.updatedAt}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: c.inkMuted,
                                  ),
                                ),
                                if (sub.totalGb > 0) ...[
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 10,
                                    runSpacing: 2,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        '剩余 ${sub.remainingGb.toStringAsFixed(1)} GB',
                                        style: monoStyle(
                                          context,
                                          size: 12,
                                          weight: FontWeight.w600,
                                          color: c.ink,
                                        ),
                                      ),
                                      Text(
                                        '共 ${sub.totalGb.toStringAsFixed(0)} GB  ·  到期 ${sub.expiresAt}',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: c.inkMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 5),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(2),
                                    child: LinearProgressIndicator(
                                      value: sub.usageRatio,
                                      minHeight: 4,
                                      backgroundColor: c.surfaceSubtle,
                                      valueColor: AlwaysStoppedAnimation(
                                        c.accent,
                                      ),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    _SubAction(
                                      label: '更新',
                                      onTap: () => state.notifyMockAction(
                                        '已模拟更新「${sub.name}」',
                                      ),
                                    ),
                                    _SubAction(
                                      label: '编辑 YAML',
                                      onTap: () => state.notifyMockAction(
                                        'YAML 编辑器将在修复 FP-020 后接入',
                                      ),
                                    ),
                                    _SubAction(
                                      label: '二维码分享',
                                      onTap: () => state.notifyMockAction(
                                        '二维码分享将对齐 CMFA v2.11.39 在后续任务实现',
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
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

class _SubAction extends StatelessWidget {
  const _SubAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(MeridianRadii.xs),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: c.surfaceSubtle,
          borderRadius: BorderRadius.circular(MeridianRadii.xs),
          border: Border.all(color: c.hairline),
        ),
        child: Text(
          label,
          style: TextStyle(fontSize: 11.5, color: c.inkBody),
        ),
      ),
    );
  }
}
