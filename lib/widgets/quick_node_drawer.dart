import 'package:material_ui/material_ui.dart';

import '../emoji/emoji.dart';
import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import 'common_ui.dart';

/// 快速切换地区 / 节点面板（宽屏居中弹窗、窄屏底部抽屉；选择后触发首页三维旗帜球 360° 旋转）
Future<void> showQuickNodeSheet(
  BuildContext context,
  PrototypeState state,
) {
  final reducedMotion =
      state.reducedMotionOverride || MediaQuery.disableAnimationsOf(context);
  return showMeridianModal<void>(
    context: context,
    maxWidth: 520,
    maxHeightFactor: 0.76,
    reducedMotion: reducedMotion,
    builder: (ctx) {
      final c = MeridianColors.of(ctx);
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '切换地区与节点',
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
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
            const SizedBox(height: 6),
            Text(
              '香港、台湾、澳门、中国独立标识；点击任意地区触发旗帜球 360° 旋转演示。',
              style: TextStyle(fontSize: 12, color: c.inkMuted),
            ),
            const SizedBox(height: 10),
            Divider(height: 1, color: c.hairline),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: kMockRegions.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 1, color: c.hairline),
                itemBuilder: (context, index) {
                  final region = kMockRegions[index];
                  final selected = region.code == state.regionCode;
                  return InkWell(
                    onTap: () {
                      Navigator.of(context).pop();
                      state.selectRegion(region.code);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 11,
                      ),
                      color: selected ? c.accentSoft : Colors.transparent,
                      child: Row(
                        children: [
                          MiniFlagSwatch(
                            code: region.code,
                            width: 28,
                            height: 19,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                EmojiText(
                                  '${region.name} · ${region.defaultNode}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  emojiSize: 14.5,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: selected ? c.accent : c.ink,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${region.city}  ${region.mockIp}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: monoStyle(
                                    context,
                                    size: 11.5,
                                    color: c.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          DelayBadge(latencyMs: region.baseLatencyMs),
                          if (selected) ...[
                            const SizedBox(width: 8),
                            Icon(Icons.check, size: 16, color: c.accent),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );
    },
  );
}
