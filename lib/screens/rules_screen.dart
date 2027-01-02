import 'package:material_ui/material_ui.dart';

import '../models/app_state.dart';
import '../models/mock_data.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';

/// 规则及规则集页面（对应 Clash Party rules.tsx + rule-provider.tsx）
class RulesScreen extends StatefulWidget {
  const RulesScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<RulesScreen> createState() => _RulesScreenState();
}

class _RulesScreenState extends State<RulesScreen> {
  int _tab = 0; // 0: 规则列表, 1: 规则集
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final rules = kMockRules.where((r) {
      if (_query.trim().isEmpty) return true;
      final q = _query.trim().toLowerCase();
      return r.payload.toLowerCase().contains(q) ||
          r.type.toLowerCase().contains(q) ||
          r.policy.toLowerCase().contains(q);
    }).toList();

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
            title: '规则及规则集',
            trailing: [
              MeridianButton(
                label: '新增规则',
                icon: Icons.add,
                primary: true,
                compact: true,
                onPressed: () =>
                    widget.state.notifyMockAction('规则可视化编辑器将在后续版本接入'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final tabs = Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final entry in const [(0, '规则列表 · 8'), (1, '规则集 · 4')])
                    MeridianFilterChip(
                      label: entry.$2,
                      selected: _tab == entry.$1,
                      onTap: () => setState(() => _tab = entry.$1),
                    ),
                ],
              );
              final search = _tab == 0
                  ? ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 32),
                      child: TextField(
                        onChanged: (v) => setState(() => _query = v),
                        style: TextStyle(fontSize: 12.5, color: c.ink),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '搜索规则 / 策略',
                          hintStyle: TextStyle(fontSize: 12, color: c.inkMuted),
                          prefixIcon:
                              Icon(Icons.search, size: 15, color: c.inkMuted),
                          filled: true,
                          fillColor: c.surface,
                          contentPadding: EdgeInsets.zero,
                          enabledBorder: OutlineInputBorder(
                            borderRadius:
                                BorderRadius.circular(MeridianRadii.sm),
                            borderSide: BorderSide(color: c.hairline),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius:
                                BorderRadius.circular(MeridianRadii.sm),
                            borderSide: BorderSide(color: c.accent),
                          ),
                        ),
                      ),
                    )
                  : null;
              if (constraints.maxWidth < 430) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    tabs,
                    if (search != null) ...[
                      const SizedBox(height: 8),
                      search,
                    ],
                  ],
                );
              }
              return Row(
                children: [
                  tabs,
                  const Spacer(),
                  if (search != null) SizedBox(width: 240, child: search),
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
              child: _tab == 0
                  ? ListView.separated(
                      itemCount: rules.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: c.hairline),
                      itemBuilder: (context, i) {
                        final r = rules[i];
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: c.surfaceSubtle,
                                  borderRadius:
                                      BorderRadius.circular(MeridianRadii.xs),
                                  border: Border.all(color: c.hairline),
                                ),
                                child: Text(
                                  r.type,
                                  style: monoStyle(
                                    context,
                                    size: 10.5,
                                    color: c.inkMuted,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  r.payload,
                                  style: monoStyle(
                                    context,
                                    size: 12.5,
                                    color: c.ink,
                                  ),
                                ),
                              ),
                              Text(
                                r.policy,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: r.policy == 'REJECT'
                                      ? c.danger
                                      : r.policy == 'DIRECT'
                                          ? c.ok
                                          : c.accent,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Text(
                                '命中 ${r.hits}',
                                style: monoStyle(
                                  context,
                                  size: 11,
                                  color: c.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    )
                  : ListView.separated(
                      itemCount: kMockRuleProviders.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: c.hairline),
                      itemBuilder: (context, i) {
                        final p = kMockRuleProviders[i];
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 11,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      p.name,
                                      style: monoStyle(
                                        context,
                                        size: 13,
                                        weight: FontWeight.w600,
                                        color: c.ink,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${p.behavior}  ·  ${p.format.toUpperCase()}  ·  ${p.count} 条  ·  更新于 ${p.updatedAt}',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: c.inkMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              MeridianButton(
                                label: '更新',
                                compact: true,
                                onPressed: () => widget.state.notifyMockAction(
                                  '已模拟更新规则集 ${p.name}',
                                ),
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
