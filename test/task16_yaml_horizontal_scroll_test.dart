import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';
import 'package:thewyj_ui_prototype/widgets/yaml_editor_view.dart';

void main() {
  final longLine =
      '  - DOMAIN-SUFFIX,very-long-meridian-verification-subdomain.example-network-routing.test,PROXY-GROUP-NAME-FOR-HORIZONTAL-SCROLL-CHECK-${'x' * 120}';
  final sampleYaml = [
    'port: 7890',
    'mode: rule',
    'rules:',
    longLine,
    '  - MATCH,DIRECT',
  ].join('\n');

  Future<void> pumpEditor(
    WidgetTester tester, {
    required Size size,
    required double dpr,
    required YamlHighlightController controller,
  }) async {
    tester.view.physicalSize = Size(size.width * dpr, size.height * dpr);
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: SizedBox(
            width: size.width,
            height: size.height,
            child: YamlEditorPanel(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final scenario in [
    (label: 'Windows narrow 640x480 @1.0x', size: const Size(640, 480), dpr: 1.0),
    (label: 'Windows narrow 640x480 @1.5x', size: const Size(640, 480), dpr: 1.5),
    (label: 'Android narrow 360x780 @2.0x', size: const Size(360, 780), dpr: 2.0),
    (label: 'Android narrow 360x780 @3.0x', size: const Size(360, 780), dpr: 3.0),
  ]) {
    testWidgets('YAML editor horizontal scroll works: ${scenario.label}', (
      tester,
    ) async {
      final controller = YamlHighlightController(text: sampleYaml);
      addTearDown(controller.dispose);

      await pumpEditor(
        tester,
        size: scenario.size,
        dpr: scenario.dpr,
        controller: controller,
      );

      final hScrollable = find.byWidgetPredicate(
        (w) => w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
      );
      expect(hScrollable, findsOneWidget);

      final scrollWidget = tester.widget<SingleChildScrollView>(hScrollable);
      final hCtrl = scrollWidget.controller!;
      expect(hCtrl.hasClients, isTrue);
      expect(
        hCtrl.position.maxScrollExtent,
        greaterThan(200.0),
        reason: 'Long YAML line must extend horizontal maxScrollExtent',
      );

      // Jump to end horizontally, confirm offset moves cleanly.
      hCtrl.jumpTo(hCtrl.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(hCtrl.offset, greaterThan(200.0));

      // Place caret at end of long line and verify selection stays valid.
      final longLineStart = sampleYaml.indexOf(longLine);
      final longLineEnd = longLineStart + longLine.length;
      controller.selection = TextSelection.collapsed(offset: longLineEnd);
      await tester.pumpAndSettle();
      expect(controller.selection.extentOffset, longLineEnd);

      // Select last 10 chars and edit, ensuring caret & text integrity.
      controller.selection = TextSelection(
        baseOffset: longLineEnd - 10,
        extentOffset: longLineEnd,
      );
      await tester.pumpAndSettle();
      expect(controller.selection.textInside(controller.text).length, 10);

      // Toggle wrap mode on and back off without losing caret.
      await tester.tap(find.text('横向滚动'));
      await tester.pumpAndSettle();
      expect(find.text('自动换行'), findsOneWidget);
      expect(controller.selection.extentOffset, longLineEnd);

      await tester.tap(find.text('自动换行'));
      await tester.pumpAndSettle();
      expect(find.text('横向滚动'), findsOneWidget);
      expect(controller.selection.extentOffset, longLineEnd);
    });
  }
}
