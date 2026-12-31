// Offline evidence only. Run with flutter test --no-pub tool/render_globes_test.dart
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/globe/flag_textures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Export stills with the shipped fragment shader and actual SVG atlas',
    () async {
      final store = EmojiAssetStore.instance;
      store.initializeFromMemory(
        twemojiPackBytes: File('assets/emoji/twemoji_72x72.pack')
            .readAsBytesSync(),
        flagsPackBytes: File('assets/emoji/flags_4x3_svg.pack')
            .readAsBytesSync(),
        regionsJson: File('assets/emoji/regions.json').readAsStringSync(),
        manifestJson: File('assets/emoji/manifest.json').readAsStringSync(),
      );
      final program = await ui.FragmentProgram.fromAsset(
        'shaders/flag_globe.frag',
      );
      final folder = Directory('../evidence/globes')
        ..createSync(recursive: true);
      const size = 384;
      final provider = StandardFlagTextureProvider(maxCachedTextures: 8);
      final keys = <String>{};
      for (final entry in store.regions.all) {
        if (entry.code == 'XX' || !keys.add(entry.flagKey)) continue;
        expect(store.resolveFlagKey(entry.code), entry.flagKey);
        expect(
          await store.loadFlagPicture(entry.code),
          isNotNull,
          reason: entry.code,
        );
        final texture = await provider.load(entry.code);
        for (final step in [0, 2, 1, 3]) {
          final shader = program.fragmentShader();
          final floats = <double>[
            size + 0.0,
            size + 0.0,
            math.pi * step / 2,
            .18,
            1,
            0,
            0,
            0,
            0,
            0,
          ];
          for (final (i, value) in floats.indexed) {
            shader.setFloat(i, value);
          }
          shader
            ..setImageSampler(0, texture)
            ..setImageSampler(1, texture);
          final rec = ui.PictureRecorder();
          ui.Canvas(rec).drawRect(
            const ui.Rect.fromLTWH(0, 0, 384, 384),
            ui.Paint()..shader = shader,
          );
          final picture = rec.endRecording();
          final img = await picture.toImage(size, size);
          final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
          File('${folder.path}/${entry.flagKey}-$step.png')
              .writeAsBytesSync(bytes!.buffer.asUint8List());
          img.dispose();
          picture.dispose();
          shader.dispose();
        }
      }
      expect(keys.length, 279);
    },
    timeout: const Timeout(Duration(minutes: 12)),
  );
}
