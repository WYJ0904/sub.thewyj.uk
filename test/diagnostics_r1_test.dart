import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/core/log_redactor.dart'
    show ConfigRollbackStatus;
import 'package:thewyj_ui_prototype/screens/real_logs_screen.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/nodes_preview.dart' show ReviewBackend, ReviewState;
import '../tool/logs_preview.dart' show appendSample;

void main() {
  for (final compact in [false, true]) {
    testWidgets(
      'Diagnostics / categories, live counters, disclosure, export $compact',
      (t) async {
        final state = ReviewState(ReviewBackend(), reviewTab: NavTab.logs);
        state.setUiMode(UiMode.pro);
        final core = state.coreSession!;
        core.setMaskIp(true);
        final dir = Directory(core.isolatedConfig.homeDir);
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(compact ? 360 : 1140, 850);
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          state.dispose();
          t.view.reset();
          if (dir.parent.path == Directory.systemTemp.path &&
              dir.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('meridian-review-')) {
            dir.deleteSync(recursive: true);
          }
        });
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(
              compact ? MeridianColors.dark : MeridianColors.light,
            ),
            home: Scaffold(
              body: RealLogsScreen(
                state: state,
                isDesktopLayout: !compact,
                initialTab: 2,
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        // Clear any synthetic startup updater HTTP 400 warning emitted during
        // initial pump by TestWidgetsFlutterBinding before asserting empty state.
        if (core.logStore.entries.isNotEmpty &&
            core.logStore.entries.every(
              (e) => e.message.contains('[Updater]'),
            )) {
          core.logStore.clear();
          await t.pumpAndSettle();
        }
        expect(find.text('暂无诊断数据'), findsOneWidget);
        appendSample(state, 'info', 'sample log', 45);
        await t.pump(const Duration(seconds: 1));
        await t.pumpAndSettle();
        expect(find.text('当前记录未发现匹配的问题'), findsOneWidget);
        appendSample(state, 'error', 'invalid rule', 32);
        appendSample(state, 'warning', 'DNS timeout 198.51.100.48', 18);
        appendSample(
          state,
          'warning',
          'DNS timeout 198.51.100.48 token=fixture-private',
          12,
        );
        await t.pump(const Duration(seconds: 1));
        await t.pumpAndSettle();
        expect(find.text('2 项诊断发现'), findsOneWidget);
        expect(find.text('2 次'), findsOneWidget);
        expect(find.textContaining('已自动回滚'), findsNothing);
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.tap(f);
          await t.pumpAndSettle();
        }

        core.recordConfigRollbackOutcome(status: ConfigRollbackStatus.failed);
        appendSample(state, 'info', 'refresh', 0);
        await t.pump(const Duration(seconds: 1));
        await t.pumpAndSettle();
        await tap(
          find.byKey(const ValueKey('finding-config_validation_error')),
        );
        expect(find.text('回滚状态 · 回滚失败'), findsOneWidget);
        await tap(find.byTooltip('诊断类别'));
        expect(find.textContaining('DNS 故障  ·  2 次'), findsOneWidget);
        await tap(
          find.widgetWithText(CheckedPopupMenuItem<int>, 'DNS 故障  ·  2 次'),
        );
        expect(find.text('1 项诊断发现'), findsOneWidget);
        expect(find.text('严重'), findsNothing);
        await tap(
          find.byKey(const ValueKey('finding-dns_timeout_or_servfail')),
        );
        expect(find.textContaining('最近发现'), findsOneWidget);
        expect(find.textContaining('198.51.100.48'), findsNothing);
        expect(find.textContaining('fixture-private'), findsNothing);
        core.logStore.setPaused(true);
        appendSample(state, 'error', 'DNS timeout', 0);
        await t.pump(const Duration(seconds: 1));
        await t.pumpAndSettle();
        expect(find.textContaining('日志已暂停'), findsOneWidget);
        expect(find.text('2 次'), findsOneWidget);
        core.logStore.setPaused(false);
        await t.pumpAndSettle();
        expect(find.text('3 次'), findsOneWidget);
        final export = t.widget<TextButton>(
          find.widgetWithText(TextButton, '导出诊断报告'),
        );
        final output = Directory('${dir.path}/exports');
        await t.runAsync(() async {
          export.onPressed!();
          final timer = Stopwatch()..start();
          while (timer.elapsed.inSeconds < 5) {
            if (output.existsSync() &&
                output.listSync().whereType<File>().any(
                  (f) => f.lengthSync() > 0,
                )) {
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 35));
          }
        });
        await t.pumpAndSettle();
        final report = output
            .listSync()
            .whereType<File>()
            .single
            .readAsStringSync();
        expect(report, contains('DNS 解析超时'));
        expect(report, contains('回滚状态: 回滚失败'));
        expect(report, contains('配置文件校验或解析失败'));
        expect(report, isNot(contains('198.51.100.48')));
        expect(report, isNot(contains('fixture-private')));
        expect(report, isNot(contains('已自动回滚')));
        expect(find.textContaining(dir.path), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }
}
