import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

Future<void> launch(
  WidgetTester t,
  ValueChanged<BuildContext> open, {
  bool wide = false,
  Widget? child,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = wide ? const Size(1024, 720) : const Size(340, 640);
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: buildMeridianTheme(
        wide ? MeridianColors.light : MeridianColors.dark,
      ),
      home: Scaffold(
        body: Builder(
          builder: (ctx) =>
              child ??
              TextButton(onPressed: () => open(ctx), child: const Text('打开')),
        ),
      ),
    ),
  );
  if (child == null) await press(t, '打开');
}

Future<void> press(WidgetTester t, String label) async {
  final item = find.text(label).last;
  await t.ensureVisible(item);
  await t.pumpAndSettle();
  await t.tap(item);
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

Finder field(String id) => find.byKey(ValueKey('field-$id'));
