import 'package:material_ui/material_ui.dart';

import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';

/// 日志与诊断页（含实时日志流 + 历史流量统计排行，对应 Clash Party logs.tsx + traffic.tsx）
class LogsScreen extends StatefulWidget {
  const LogsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> {
  int _tab = 0; // 0: 实时日志, 1: 历史流量统计
  String _level = '全部';

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final items = kMockLogs.where((l) {
      if (_level == '全部') return true;
      return l.level == _level;
    }).toList();

    Color levelColor(String level) => switch (level) {
      'ERROR' => c.danger,
      'WARN' => c.warn,
      'DEBUG' => c.inkMuted,
      _ => c.accent,
    };

    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.isDesktopLayout ? 20 : 14,
        12,
        widget.isDesktopLayout ? 20 : 14,
        14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MeridianPageHeader(
            title: '日志与诊断',
            trailing: [
              MeridianButton(
                label: '导出归档',
                compact: true,
                onPressed: () => widget.state
                    .notifyMockAction('历史日志导出与归档将在后续版本补齐（FP-064）'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final entry in const [(0, '实时日志'), (1, '历史流量统计')])
                GestureDetector(
                  onTap: () => setState(() => _tab = entry.$1),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: _tab == entry.$1 ? c.accentSoft : c.surface,
                      borderRadius: BorderRadius.circular(MeridianRadii.sm),
                      border: Border.all(
                        color: _tab == entry.$1 ? c.accent : c.hairline,
                      ),
                    ),
                    child: Text(
                      entry.$2,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: _tab == entry.$1
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: _tab == entry.$1 ? c.accent : c.inkBody,
                      ),
                    ),
                  ),
                ),
              if (_tab == 0) ...[
                const SizedBox(width: 8),
                for (final lv in const ['全部', 'INFO', 'DEBUG', 'WARN', 'ERROR'])
                  GestureDetector(
                    onTap: () => setState(() => _level = lv),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: _level == lv ? c.surfaceRaised : c.surface,
                        borderRadius: BorderRadius.circular(MeridianRadii.xs),
                        border: Border.all(
                          color: _level == lv ? c.hairlineStrong : c.hairline,
                        ),
                      ),
                      child: Text(
                        lv,
                        style: monoStyle(
                          context,
                          size: 11,
                          weight: _level == lv
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: _level == lv ? c.ink : c.inkMuted,
                        ),
                      ),
                    ),
                  ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(MeridianRadii.lg),
                border: Border.all(color: c.hairline),
              ),
              child: _tab == 0
                  ? ListView.separated(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      itemCount: items.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: c.hairline),
                      itemBuilder: (context, index) {
                        final log = items[index];
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 9,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                log.time,
                                style: monoStyle(
                                  context,
                                  size: 11.5,
                                  color: c.inkMuted,
                                ),
                              ),
                              const SizedBox(width: 10),
                              SizedBox(
                                width: 48,
                                child: Text(
                                  log.level,
                                  style: monoStyle(
                                    context,
                                    size: 11.5,
                                    weight: FontWeight.w600,
                                    color: levelColor(log.level),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  log.message,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: c.inkBody,
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(14),
                      itemCount: kMockTrafficRanks.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, i) {
                        final item = kMockTrafficRanks[i];
                        final ratio = (item.downMb / 1300.0).clamp(0.03, 1.0);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 2,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  item.name,
                                  style: monoStyle(
                                    context,
                                    size: 13,
                                    weight: FontWeight.w600,
                                    color: c.ink,
                                  ),
                                ),
                                Text(
                                  '↓ ${item.downMb.toStringAsFixed(1)} MB  ↑ ${item.upMb.toStringAsFixed(1)} MB',
                                  style: monoStyle(
                                    context,
                                    size: 11.5,
                                    color: c.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: ratio,
                                minHeight: 5,
                                backgroundColor: c.surfaceSubtle,
                                valueColor: AlwaysStoppedAnimation(c.accent),
                              ),
                            ),
                          ],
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
