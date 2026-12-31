import 'package:material_ui/material_ui.dart';

import 'settings_preview.dart' as settings;

Future<void> main() async {
  await settings.main();
  final binding = WidgetsBinding.instance;
  await binding.endOfFrame;
  InkWell? target;
  void visit(Element e) {
    final w = e.widget;
    if (w is InkWell && w.key == const ValueKey('settings-go-7')) target = w;
    e.visitChildren(visit);
  }

  binding.rootElement!.visitChildren(visit);
  target?.onTap?.call();
}
