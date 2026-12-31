import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart';
import 'package:thewyj_ui_prototype/screens/log_actions.dart';

import 'aux_host.dart';

void main() {
  testWidgets(
    '59 · preview totals, cancel then apply without changing file count',
    (t) async {
      final store = LogStore();
      addTearDown(store.dispose);
      await launch(t, (ctx) => editLogLimits(ctx, store));
      expect(find.textContaining('合计上限 6 MiB'), findsOneWidget);
      await t.drag(find.byType(Slider).last, const Offset(340, 0));
      await t.pumpAndSettle();
      expect(find.textContaining('合计上限 30 MiB'), findsOneWidget);
      await press(t, '取消');
      expect(store.maxTotalDiskBytes, 6 * 1024 * 1024);
      await press(t, '打开');
      await t.drag(find.byType(Slider).first, const Offset(-340, 0));
      await t.drag(find.byType(Slider).last, const Offset(340, 0));
      await t.pumpAndSettle();
      await press(t, '应用');
      expect(store.maxMemoryEntries, 500);
      expect(store.maxTotalDiskBytes, 30 * 1024 * 1024);
      expect(store.maxDiskFiles, 3);
    },
  );
  for (final wide in [false, true]) {
    testWidgets(
      '62 · invalid, reversed, future and inclusive ranges, wide=$wide',
      (t) async {
        final now = DateTime(2026, 3, 1, 17);
        DateTimeRange? result;
        await launch(t, (ctx) async {
          result = await chooseTrafficRange(ctx, now: now);
        }, wide: wide);
        await t.tap(find.byTooltip('选择开始日期'));
        await t.pumpAndSettle();
        expect(find.byType(CalendarDatePicker), findsOneWidget);
        await press(t, '近 30 天');
        expect(find.text('2026-01-31'), findsOneWidget);
        await t.enterText(field('start'), '2026-02-29');
        await press(t, '查看统计');
        expect(find.textContaining('填写有效日期'), findsOneWidget);
        await t.enterText(field('start'), '2026-03-02');
        await press(t, '查看统计');
        expect(find.textContaining('不能晚于'), findsOneWidget);
        await t.enterText(field('end'), '2026-03-02');
        await press(t, '查看统计');
        expect(find.textContaining('超出可选范围'), findsOneWidget);
        await press(t, '近 7 天');
        await press(t, '查看统计');
        expect(result!.start, DateTime(2026, 2, 23));
        expect(result!.end, DateTime(2026, 3, 1));
      },
    );
  }
}
