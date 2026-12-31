import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/backend_state.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/screens/rules_list.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

void main() {
  const profile = SubscriptionProfile(
    id: 'p',
    name: '规则测试',
    sourceType: SubscriptionSourceType.pastedText,
    cachedYamlPath: '',
  );
  const data = [
    RuleDraftEntry(type: 'IP-CIDR', payload: '192.0.2.10/32', target: 'DIRECT'),
    RuleDraftEntry(
      type: 'DOMAIN-SUFFIX',
      payload: 'example.net',
      target: 'Proxy',
      hits: 11,
    ),
    RuleDraftEntry(
      type: 'DOMAIN',
      payload: 'docs.example.org',
      target: 'REJECT',
    ),
    RuleDraftEntry(type: 'MATCH', payload: '', target: 'Proxy'),
  ];
  final actions = <String>[];
  Future<void> mount(
    WidgetTester t, {
    bool runtime = false,
    BackendRuleStatsState? stats,
    bool dirty = false,
    bool empty = false,
    bool failed = false,
    Size size = const Size(1150, 770),
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: RulesList(
            rules: empty ? const [] : data,
            maskIp: true,
            profile: runtime ? null : profile,
            applyState: const BackendProfileApplyState(selectedProfileId: 'p'),
            running: !failed && !empty,
            stats:
                stats ??
                BackendRuleStatsState(
                  configRevision: 1,
                  statsAvailable: true,
                  items: [
                    for (final (i, r) in data.indexed)
                      BackendRuleSummary(
                        ruleId: 'fixture$i',
                        index: i,
                        type: r.type,
                        payload: r.payload,
                        proxy: r.target,
                        configRevision: 1,
                        hitCount: i == 1 ? 11 : 0,
                      ),
                  ],
                ),
            runtime: runtime,
            loading: false,
            failed: failed,
            dirty: dirty,
            saving: false,
            reload: () => actions.add('reload'),
            add: () => actions.add('add'),
            save: () => actions.add('save'),
            edit: (i) => actions.add('edit$i'),
            target: (i) => actions.add('target$i'),
            change: (i, a) => actions.add('${a.name}$i'),
            resources: (i) => actions.add('resource$i'),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  setUp(actions.clear);
  testWidgets(
    'Search and sort retain the real priority index without changing rule order',
    (t) async {
      await mount(t);
      expect(find.text('192.0.2.***/32'), findsOneWidget);
      expect(find.textContaining('192.0.2.10'), findsNothing);
      await t.tap(find.byTooltip('显示排序'));
      await t.pumpAndSettle();
      await t.tapAt(t.getCenter(find.text('采样命中次数')));
      await t.pumpAndSettle();
      expect(
        t.getTopLeft(find.text('example.net')).dy,
        lessThan(t.getTopLeft(find.text('192.0.2.***/32')).dy),
      );
      expect(find.text('11 次'), findsOneWidget);
      await t.tap(find.text('返回草稿'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'docs');
      await t.pumpAndSettle();
      await t.tap(find.byType(Checkbox));
      await t.tap(find.text('拒绝'));
      await t.tap(find.byTooltip('编辑规则 3'));
      expect(actions, ['toggle2', 'target2', 'edit2']);
      expect(data.first.payload, '192.0.2.10/32');
      await t.tap(find.byTooltip('重置筛选'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('规则 2 的操作'));
      await t.pumpAndSettle();
      await t.tap(find.text('上移'));
      await t.pumpAndSettle();
      expect(actions.last, 'up1');
    },
  );
  testWidgets(
    'Empty/filter recovery, read-only runtime and explicit failure retry',
    (t) async {
      await mount(t, runtime: true);
      expect(find.text('运行规则 · 只读'), findsOneWidget);
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text('保存规则'), findsNothing);
      await t.enterText(find.byType(TextField), 'no-match-sample');
      await t.pumpAndSettle();
      expect(find.text('没有匹配的规则'), findsOneWidget);
      await t.tap(find.text('清除筛选'));
      await t.pumpAndSettle();
      expect(find.text('其余所有流量'), findsOneWidget);
      await mount(t, empty: true, failed: true);
      await t.tap(find.text('重试'));
      expect(actions, ['reload']);
      await mount(t, empty: true);
      await t.tap(find.text('新增规则'));
      expect(actions.last, 'add');
    },
  );
  testWidgets(
    'Compact and landscape layouts preserve rule controls and draft feedback',
    (t) async {
      await mount(t, dirty: true, size: const Size(320, 780));
      for (final size in [
        const Size(320, 780),
        const Size(400, 720),
        const Size(820, 360),
        const Size(780, 560),
      ]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        expect(find.text('有未保存的修改'), findsOneWidget);
        expect(t.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'Sampled rules remain revision-scoped and duplicate counts stay null',
    (t) async {
      const rows = [
        BackendRuleSummary(
          ruleId: 'a',
          index: 0,
          type: 'DOMAIN',
          payload: 'sample.invalid',
          proxy: 'P',
          configRevision: 3,
          hitCount: 7,
        ),
        BackendRuleSummary(
          ruleId: 'b',
          index: 1,
          type: 'DOMAIN',
          payload: 'sample.invalid',
          proxy: 'P',
          configRevision: 3,
          occurrenceOrdinal: 1,
          isShadowedDuplicate: true,
        ),
        BackendRuleSummary(
          ruleId: 'c',
          index: 2,
          type: 'DOMAIN',
          payload: 'zero.invalid',
          proxy: 'P',
          configRevision: 3,
          hitCount: 0,
        ),
        BackendRuleSummary(
          ruleId: 'd',
          index: 3,
          type: 'DOMAIN',
          payload: 'unknown.invalid',
          proxy: 'P',
          configRevision: 3,
        ),
        BackendRuleSummary(
          ruleId: 'old',
          index: 4,
          type: 'DOMAIN',
          payload: 'old.invalid',
          proxy: 'P',
          configRevision: 2,
          hitCount: 92,
        ),
      ];
      await mount(
        t,
        runtime: true,
        stats: BackendRuleStatsState(
          configRevision: 3,
          statsAvailable: true,
          items: rows,
          statsPeriodStart: DateTime.utc(2026, 12, 11),
          statsPeriodEnd: DateTime.utc(2026, 12, 12),
          unattributedConnectionCount: 2,
          truncated: true,
        ),
      );
      expect(find.text('7 次'), findsOneWidget);
      expect(find.text('0 次'), findsOneWidget);
      expect(find.text('重复 · 暂无数据'), findsOneWidget);
      expect(find.text('暂无数据'), findsOneWidget);
      expect(find.textContaining('采样已截断'), findsOneWidget);
      expect(find.textContaining('未归因 2'), findsOneWidget);
      expect(find.text('92 次'), findsNothing);
      expect(find.byKey(const ValueKey((3, 'b'))), findsOneWidget);
      await mount(
        t,
        runtime: true,
        stats: const BackendRuleStatsState(configRevision: 4, items: rows),
        size: const Size(360, 780),
      );
      expect(find.text('7 次'), findsNothing);
      expect(find.textContaining('本次配置暂无采样数据'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
