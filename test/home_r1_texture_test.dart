import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/globe/flag_textures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    EmojiAssetStore.instance.initializeFromMemory(
      twemojiPackBytes: File('assets/emoji/twemoji_72x72.pack')
          .readAsBytesSync(),
      flagsPackBytes: File('assets/emoji/flags_4x3_svg.pack').readAsBytesSync(),
      regionsJson: File('assets/emoji/regions.json').readAsStringSync(),
      manifestJson: File('assets/emoji/manifest.json').readAsStringSync(),
    );
  });
  test(
    'US atlas has 13 stripes around the fly, no grey caps or transparent holes',
    () async {
      await EmojiRenderer.initialize();
      final provider = StandardFlagTextureProvider();
      final image = await provider.load('US');
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      int pixel(int x, int y) => bytes.getUint32(4 * (y * image.width + x));
      for (int y = 0; y < image.height; y++) {
        for (int x = 0; x < image.width; x++) {
          final p = pixel(x, y);
          if ((p & 255) != 255 || p == 0x47505eff) {
            fail('Invalid textile at $x, $y');
          }
        }
        expect(pixel(0, y), pixel(image.width - 1, y));
      }
      for (final x in [1, 180, 650, 780, 970, 1023]) {
        int stripes = 1;
        bool white(int y) => ((pixel(x, y) >> 16) & 255) > 155;
        for (int y = 1; y < image.height; y++) {
          if (white(y) != white(y - 1)) stripes++;
        }
        expect(stripes, 13, reason: 'column $x');
        expect(white(0) || white(511), isFalse);
      }
    },
  );
  test(
    'Independent licensed regional resources fully cover both poles',
    () async {
      await EmojiRenderer.initialize();
      final provider = StandardFlagTextureProvider();
      final signatures = <int>{};
      for (final code in ['HK', 'MO', 'TW', 'JP', 'FR', 'NP', 'EA', 'CQ']) {
        final img = await provider.load(code);
        final bytes = (await img.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        for (final row in [0, 1, 256, 510, 511]) {
          for (int x = 0; x < img.width; x++) {
            if (bytes.getUint8((row * img.width + x) * 4 + 3) != 255) {
              fail('hole in $code');
            }
          }
        }
        if (['HK', 'MO', 'TW'].contains(code)) {
          signatures.add(
            Object.hashAll(
              bytes.buffer.asUint8List().whereIndexedForSignature(),
            ),
          );
        }
      }
      expect(signatures.length, 3);
    },
  );
}

extension on List<int> {
  Iterable<int> whereIndexedForSignature() sync* {
    for (int i = 0; i < length; i += 101) {
      yield this[i];
    }
  }
}
