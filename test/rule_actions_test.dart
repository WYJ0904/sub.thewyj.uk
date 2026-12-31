import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/screens/rule_actions.dart';

import 'aux_host.dart';

void main() {
  testWidgets(
    '49–50 · searchable targets edit a draft without changing its other flags',
    (t) async {
      RuleEdit? result;
      const row = RuleDraftEntry(
        type: 'IP-CIDR',
        payload: '192.0.2.0/24',
        target: 'DIRECT',
        enabled: false,
        noResolve: true,
        extraParams: ['extra'],
      );
      await launch(t, (ctx) async {
        result = await editRule(ctx, ['DIRECT', 'REJECT', 'Test group'], row);
      });
      await t.tap(find.byTooltip('选择策略'));
      await t.pumpAndSettle();
      await t.enterText(field('search'), 'group');
      await t.pumpAndSettle();
      await press(t, 'Test group');
      await press(t, '更新草稿');
      expect(
        result!.entry.toClashRuleLine(),
        'IP-CIDR,192.0.2.0/24,Test group,no-resolve,extra',
      );
      expect(result!.entry.enabled, isFalse);
    },
  );
  testWidgets('50 · empty payload rejected, MATCH hides payload', (t) async {
    RuleEdit? result;
    await launch(t, (ctx) async {
      result = await editRule(ctx, ['DIRECT'], null);
    }, wide: true);
    await press(t, '更新草稿');
    expect(find.text('请输入匹配值。'), findsOneWidget);
    await t.tap(find.byType(DropdownButtonFormField<String>));
    await t.pumpAndSettle();
    await t.drag(find.byType(ListView).last, const Offset(0, -440));
    await t.pumpAndSettle();
    await press(t, 'MATCH');
    expect(field('payload'), findsNothing);
    await press(t, '更新草稿');
    expect(result!.entry.toClashRuleLine(), 'MATCH,DIRECT');
  });
  testWidgets(
    '52 · URL, interval and inline validation preserve unknown fields',
    (t) async {
      RuleProviderDraft? saved;
      const draft = RuleProviderDraft(
        name: 'domain',
        extraFields: {'x-test': true},
        url: 'https://example.invalid',
      );
      await launch(
        t,
        (ctx) => editRuleProvider(ctx, draft, {'domain'}, (d) async {
          saved = d;
        }),
      );
      expect(t.widget<TextField>(field('url')).obscureText, isTrue);
      await t.enterText(field('interval'), '0');
      await press(t, '保存');
      expect(find.textContaining('正整数'), findsOneWidget);
      await press(t, '内联');
      await press(t, '保存');
      expect(find.textContaining('请至少'), findsOneWidget);
      await t.enterText(field('payload'), 'example.org\nexample.net');
      await press(t, '保存');
      expect(saved!.payload, ['example.org', 'example.net']);
      expect(saved!.extraFields, draft.extraFields);
    },
  );
}
