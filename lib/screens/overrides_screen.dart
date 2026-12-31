import 'package:material_ui/material_ui.dart';

import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';

/// 配置覆写页（对应 Clash Party override.tsx：YAML / JS 脚本覆写与执行日志）
class OverridesScreen extends StatefulWidget {
  const OverridesScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<OverridesScreen> createState() => _OverridesScreenState();
}

class _OverridesScreenState extends State<OverridesScreen> {
  final List<bool> _enabled = kMockOverrides.map((e) => e.enabled).toList();

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final padH = widget.isDesktopLayout ? 20.0 : 14.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(padH, 12, padH, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MeridianPageHeader(
            title: '配置覆写',
            trailing: [
              MeridianButton(
                label: '新建 YAML',
                compact: true,
                onPressed: () =>
                    widget.state.notifyMockAction('YAML 覆写编辑器将在修复 FP-020 后接入'),
              ),
              MeridianButton(
                label: '新建 JS 脚本',
                primary: true,
                compact: true,
                onPressed: () => widget.state.notifyMockAction(
                  '将复用 FlClash rquickjs 沙盒执行脚本',
                ),
              ),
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
              child: ListView.separated(
                itemCount: kMockOverrides.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 1, color: c.hairline),
                itemBuilder: (context, i) {
                  final o = kMockOverrides[i];
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 46,
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: c.surfaceSubtle,
                            borderRadius:
                                BorderRadius.circular(MeridianRadii.xs),
                            border: Border.all(color: c.hairline),
                          ),
                          child: Text(
                            o.type,
                            style: monoStyle(
                              context,
                              size: 10.5,
                              weight: FontWeight.w600,
                              color: o.type == 'JS' ? c.warn : c.accent,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                o.name,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${o.scope}  ·  更新于 ${o.updatedAt}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: c.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        MeridianButton(
                          label: '执行日志',
                          compact: true,
                          onPressed: () => widget.state.notifyMockAction(
                            '已查看「${o.name}」执行日志（模拟）',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Switch(
                          value: _enabled[i],
                          onChanged: (v) => setState(() => _enabled[i] = v),
                        ),
                      ],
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
