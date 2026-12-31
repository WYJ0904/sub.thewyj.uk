import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';
import 'package:thewyj_ui_prototype/widgets/context_help.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets(
      'Info target / identical resting, hover and pressed pixels, dark $dark',
      (t) async {
        final key = GlobalKey();
        const tip = '按服务器、端口和协议去重';
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(
              dark ? MeridianColors.dark : MeridianColors.light,
            ),
            home: Scaffold(
              body: Center(
                child: RepaintBoundary(
                  key: key,
                  child: Material(
                    color: dark ? Colors.black : Colors.white,
                    child: const ContextHelp(label: '节点去重', message: tip),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final target = find.byType(ContextHelp);
        expect(t.getSize(target), const Size(22, 22));
        final box =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        Future<List<int>> pixels() async {
          final bytes = await t.runAsync(() async {
            final img = await box.toImage();
            final data = await img.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            img.dispose();
            return data!.buffer.asUint8List();
          });
          return bytes!;
        }

        final before = await pixels();
        final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        for (final offset in const [
          Offset(12, 0),
          Offset(-12, 0),
          Offset(0, 12),
          Offset(0, -12),
        ]) {
          await mouse.moveTo(t.getCenter(target) + offset);
          await t.pump(const Duration(milliseconds: 450));
          expect(find.text(tip), findsNothing);
        }
        await mouse.moveTo(t.getCenter(target) + const Offset(10, 0));
        await t.pump(const Duration(milliseconds: 150));
        expect(find.text(tip), findsNothing);
        await t.pump(const Duration(milliseconds: 300));
        await t.pumpAndSettle();
        expect(find.text(tip), findsOneWidget);
        expect(await pixels(), orderedEquals(before));
        await mouse.moveTo(Offset.zero);
        await t.pump(const Duration(milliseconds: 350));
        await t.pumpAndSettle();
        expect(find.text(tip), findsNothing);
        await mouse.removePointer();
        final touch = await t.startGesture(
          t.getBottomRight(target) - const Offset(1, 1),
        );
        await t.pump(const Duration(milliseconds: 180));
        expect(await pixels(), orderedEquals(before));
        await touch.up();
        await t.pumpAndSettle();
        expect(find.text(tip), findsOneWidget);
        await t.tapAt(const Offset(16, 16));
        await t.pumpAndSettle();
        expect(find.text(tip), findsNothing);
      },
    );
  }
}
