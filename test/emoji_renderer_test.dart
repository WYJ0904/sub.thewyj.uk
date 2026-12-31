import 'dart:convert';
import 'dart:io';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';

void main() {
  late EmojiAssetStore store;

  setUpAll(() {
    final twBytes = File('assets/emoji/twemoji_72x72.pack').readAsBytesSync();
    final fiBytes = File('assets/emoji/flags_4x3_svg.pack').readAsBytesSync();
    final regionsJson = File('assets/emoji/regions.json').readAsStringSync();
    final manifestJson = File('assets/emoji/manifest.json').readAsStringSync();

    store = EmojiAssetStore.instance;
    store.initializeFromMemory(
      twemojiPackBytes: twBytes,
      flagsPackBytes: fiBytes,
      regionsJson: regionsJson,
      manifestJson: manifestJson,
    );
  });

  test('Offline asset packs contain pinned Twemoji, flag-icons, and ISO regions', () {
    expect(store.isInitialized, isTrue);
    expect(store.twemojiPack!.length, 4009);
    expect(store.flagsPack!.length, 280);
    expect(store.regions.length, 282);
    expect(store.regions.isoCount, 249);
  });

  test('HK, TW, MO, CN are strictly independent across names, aliases, Twemoji, and SVG flags', () {
    final hk = store.regions.lookup('HK')!;
    final tw = store.regions.lookup('TW')!;
    final mo = store.regions.lookup('MO')!;
    final cn = store.regions.lookup('CN')!;

    expect({hk.code, tw.code, mo.code, cn.code}, {'HK', 'TW', 'MO', 'CN'});
    expect({hk.twemojiKey, tw.twemojiKey, mo.twemojiKey, cn.twemojiKey}.length, 4);
    expect({hk.flagKey, tw.flagKey, mo.flagKey, cn.flagKey}, {'hk', 'tw', 'mo', 'cn'});

    // Distinct binary SVG payloads
    final svgPayloads = ['hk', 'tw', 'mo', 'cn']
        .map((k) => base64Encode(store.getFlagSvgBytes(k)!))
        .toSet();
    expect(svgPayloads.length, 4);

    // Distinct aliases & multi-language names
    expect(store.regions.lookup('hk')?.code, 'HK');
    expect(store.regions.lookup('香港')?.code, 'HK');
    expect(store.regions.lookup('Hong Kong')?.code, 'HK');
    expect(store.regions.lookup('HKG')?.code, 'HK');

    expect(store.regions.lookup('tw')?.code, 'TW');
    expect(store.regions.lookup('台湾')?.code, 'TW');
    expect(store.regions.lookup('台灣')?.code, 'TW');
    expect(store.regions.lookup('Taiwan')?.code, 'TW');
    expect(store.regions.lookup('TWN')?.code, 'TW');

    expect(store.regions.lookup('mo')?.code, 'MO');
    expect(store.regions.lookup('澳门')?.code, 'MO');
    expect(store.regions.lookup('澳門')?.code, 'MO');
    expect(store.regions.lookup('Macau')?.code, 'MO');
    expect(store.regions.lookup('Macao')?.code, 'MO');
    expect(store.regions.lookup('MAC')?.code, 'MO');

    expect(store.regions.lookup('cn')?.code, 'CN');
    expect(store.regions.lookup('中国')?.code, 'CN');
    expect(store.regions.lookup('中國')?.code, 'CN');
    expect(store.regions.lookup('China')?.code, 'CN');
    expect(store.regions.lookup('PRC')?.code, 'CN');
    expect(store.regions.lookup('CHN')?.code, 'CN');
  });

  test('Taiwan flag sequence handles U+FE0F variation selector in all positions', () {
    const variants = [
      '🇹🇼',                   // standard 1F1F9 1F1FC
      '🇹\uFE0F🇼',             // inner U+FE0F
      '🇹🇼\uFE0F',             // trailing U+FE0F
      '🇹\uFE0F🇼\uFE0F',       // both U+FE0F
      '1f1f9-fe0f-1f1fc',       // key string with U+FE0F
      '1f1f9-1f1fc-fe0f',       // key string trailing U+FE0F
    ];

    for (final v in variants) {
      expect(store.regions.lookup(v)?.code, 'TW', reason: 'lookup failed for $v');
      expect(store.resolveFlagKey(v), 'tw', reason: 'flag key failed for $v');
    }

    // Tokenizer keeps Taiwan with inner/trailing U+FE0F as a SINGLE flag token
    for (final v in ['🇹🇼', '🇹\uFE0F🇼', '🇹🇼\uFE0F', '🇹\uFE0F🇼\uFE0F']) {
      final tokens = EmojiRenderer.parse(v);
      expect(tokens.length, 1, reason: 'token count for $v');
      expect(tokens.first.isEmoji, isTrue);
      expect(tokens.first.isFlag, isTrue);
      expect(tokens.first.regionCode, 'TW');
      expect(tokens.first.normalizedKey, '1f1f9-1f1fc');
      expect(store.resolveEmojiKey(tokens.first.normalizedKey!), '1f1f9-1f1fc');
    }
  });

  test('All 282 regions map to valid local SVG flags and Twemoji PNGs where supported', () {
    var twemojiFlagCount = 0;
    for (final r in store.regions.all) {
      // Lookup by canonical code, lowercase code, and localized names
      expect(store.regions.lookup(r.code)?.code, r.code, reason: 'code ${r.code}');
      expect(store.regions.lookup(r.code.toLowerCase())?.code, r.code);
      expect(r.zhCn, isNotEmpty, reason: 'zhCn empty for ${r.code}');
      expect(r.zhTw, isNotEmpty, reason: 'zhTw empty for ${r.code}');
      expect(r.en, isNotEmpty, reason: 'en empty for ${r.code}');

      // SVG flag exists and is non-empty XML
      final svgBytes = store.getFlagSvgBytes(r.code);
      expect(svgBytes, isNotNull, reason: 'SVG missing for ${r.code}');
      expect(svgBytes!.length, greaterThan(60), reason: 'SVG too small for ${r.code}');
      final svgText = utf8.decode(svgBytes);
      expect(svgText.contains('<svg'), isTrue, reason: 'Invalid SVG for ${r.code}');

      // Twemoji PNG exists with valid PNG magic header
      if (r.twemojiKey != null) {
        twemojiFlagCount++;
        final pngBytes = store.getEmojiPngBytes(r.twemojiKey!);
        expect(pngBytes, isNotNull, reason: 'Twemoji PNG missing for ${r.code} (${r.twemojiKey})');
        expect(pngBytes!.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47], reason: 'Invalid PNG magic for ${r.code}');
      }
    }
    expect(twemojiFlagCount, greaterThanOrEqualTo(260));
  });

  test('All 280 standard SVG flags parse cleanly with vector_graphics / flutter_svg', () async {
    var parsedCount = 0;
    var failed = <String>[];
    for (final key in store.flagsPack!.keys) {
      final bytes = store.flagsPack!.getBytes(key)!;
      try {
        final info = await vg.loadPicture(SvgBytesLoader(bytes), null);
        info.picture.dispose();
        parsedCount++;
      } catch (e) {
        failed.add('$key: $e');
      }
    }
    expect(failed, isEmpty, reason: 'Flags failed SVG parse: $failed');
    expect(parsedCount, 280);

    // Explicitly verify US and UM expanded <marker> into 50 explicit star paths
    for (final k in ['us', 'um']) {
      final text = utf8.decode(store.flagsPack!.getBytes(k)!);
      expect(text.contains('<marker'), isFalse, reason: '$k still contains <marker>');
      final starCount = RegExp(r'transform="translate\(').allMatches(text).length;
      expect(starCount, 50, reason: '$k expected 50 expanded stars');
    }
  });

  test('Common regions, aliases, unknown fallback, and node-name auto-detection', () {
    const common = ['HK', 'TW', 'MO', 'CN', 'US', 'JP', 'SG', 'GB', 'DE', 'KR', 'FR', 'NL', 'CA', 'AU', 'EU', 'UN', 'XK', 'AC', 'TA', 'CQ', 'EA', 'GB-ENG', 'GB-SCT', 'GB-WLS'];
    for (final code in common) {
      expect(store.resolveFlagKey(code), isNotNull, reason: 'Missing flag for $code');
    }
    expect(store.regions.lookup('UK')?.code, 'GB');
    expect(store.regions.lookup('usa')?.code, 'US');
    expect(store.regions.lookupOrUnknown('ZZZ-NO-SUCH-REGION').code, 'XX');

    expect(store.regions.detectFromNodeName('🇭🇰 香港 · 专线 01 ⚡')?.code, 'HK');
    expect(store.regions.detectFromNodeName('🇹\uFE0F🇼 TW-Taipei-02 🎬')?.code, 'TW');
    expect(store.regions.detectFromNodeName('🇲🇴 澳门 · 直连 01')?.code, 'MO');
    expect(store.regions.detectFromNodeName('🇨🇳 中国 · 回国 01')?.code, 'CN');
    expect(store.regions.detectFromNodeName('🇺🇸 US West 01')?.code, 'US');
    expect(store.regions.detectFromNodeName('🏴󠁧󠁢󠁥󠁮󠁧󠁿 London Edge')?.code, 'GB-ENG');
    // Must not falsely match "US" inside "status"
    expect(store.regions.detectFromNodeName('status-check-node-01'), isNull);
  });

  test('Tokenizer supports regular emoji, flags, ZWJ, skin tones, keycaps, VS16/VS15, and mixed text', () {
    final samples = <String, String>{
      '🚀': '1f680',
      '⚡': '26a1',
      '🔥': '1f525',
      '❤️': '2764',
      '✈️': '2708',
      '☀️': '2600',
      '©️': 'a9',
      '®️': 'ae',
      '1️⃣': '31-20e3',
      '#️⃣': '23-20e3',
      '*️⃣': '2a-20e3',
      '👍🏻': '1f44d-1f3fb',
      '👍🏽': '1f44d-1f3fd',
      '👍🏿': '1f44d-1f3ff',
      '👨‍👩‍👧‍👦': '1f468-200d-1f469-200d-1f467-200d-1f466',
      '🏳️‍🌈': '1f3f3-fe0f-200d-1f308',
      '👩‍💻': '1f469-200d-1f4bb',
      '🏴󠁧󠁢󠁥󠁮󠁧󠁿': '1f3f4-e0067-e0062-e0065-e006e-e0067-e007f',
      '🇭🇰': '1f1ed-1f1f0',
      '🇹\uFE0F🇼': '1f1f9-1f1fc',
      '🇲🇴': '1f1f2-1f1f4',
      '🇨🇳': '1f1e8-1f1f3',
    };

    for (final entry in samples.entries) {
      final tokens = EmojiRenderer.parse(entry.key);
      expect(tokens.length, 1, reason: 'Expected 1 token for ${entry.key}, got $tokens');
      expect(tokens.first.isEmoji, isTrue);
      final resolved = store.resolveEmojiKey(tokens.first.rawKey ?? '') ??
          store.resolveEmojiKey(tokens.first.normalizedKey ?? '');
      expect(resolved, entry.value, reason: 'Mismatch for ${entry.key}');
    }

    // ZWJ without FE0F also resolves via secondary stripped index
    expect(store.resolveEmojiKey('1f3f3-200d-1f308'), '1f3f3-fe0f-200d-1f308');

    // Text presentation VS15 stays text
    final textHeart = EmojiRenderer.parse('❤\uFE0E');
    expect(textHeart.length, 1);
    expect(textHeart.first.isEmoji, isFalse);

    // Plain ASCII digits stay text
    final plainNode = EmojiRenderer.parse('香港 01 #2');
    expect(plainNode.every((t) => !t.isEmoji), isTrue);

    // Mixed CJK + EN + Emoji node name
    final mixed = EmojiRenderer.parse('🇭🇰 HK-专线 01 ⚡ 1️⃣');
    expect(mixed.where((t) => t.isEmoji).length, 3);
    expect(mixed.where((t) => !t.isEmoji).map((t) => t.text).join(), ' HK-专线 01  ');
  });

  test('Missing emoji produces EmojiPlaceholderWidget (never falls back to OS emoji font)', () {
    // Use an unassigned codepoint inside emoji block (0x1FAFF is currently unassigned)
    const missing = '\u{1FAFF}';
    final tokens = EmojiRenderer.parse(missing);
    expect(tokens.length, 1);
    expect(tokens.first.isEmoji, isTrue);
    expect(store.resolveEmojiKey(tokens.first.normalizedKey!), isNull);

    final span = EmojiRenderer.buildTextSpan('test $missing end') as TextSpan;
    expect(span.children!.whereType<WidgetSpan>().length, 1);
    // Raw missing emoji codepoint must NOT appear in any plain TextSpan
    final plainTexts = span.children!.whereType<TextSpan>().map((s) => s.text ?? '').join();
    expect(plainTexts.contains(missing), isFalse);
  });

  test('Zero runtime network imports or URLs in EmojiRenderer & FlagTextureProvider', () {
    final files = [
      ...Directory('lib/emoji').listSync().whereType<File>(),
      File('lib/globe/flag_textures.dart'),
    ];
    for (final f in files) {
      final src = f.readAsStringSync();
      expect(src.contains('dart:io'), isFalse, reason: '${f.path} imports dart:io');
      expect(src.contains('package:http'), isFalse, reason: '${f.path} imports http');
      expect(src.contains('http://'), isFalse, reason: '${f.path} contains http://');
      expect(src.contains('https://'), isFalse, reason: '${f.path} contains https://');
    }
  });

  test('Tokenization performance: 5,000 mixed node names stay under 250ms', () {
    final inputs = [
      '🇭🇰 香港 · 专线 01 ⚡',
      '🇹\uFE0F🇼 台湾 · 家宽 02 🎬',
      '🇲🇴 澳门 · 直连 01',
      '🇨🇳 中国 · 回国 01',
      '🇺🇸 US-West-01 👩‍💻 🤖 1️⃣',
      '🇯🇵 日本 · 东京 03 🎮 👍🏽',
      '🇸🇬 新加坡 · 优化 02 🚀 🏳️‍🌈',
      '🇬🇧 英国 · 伦敦 01 🏴󠁧󠁢󠁥󠁮󠁧󠁿',
      '🇩🇪 德国 · 法兰克福 02',
      '🇰🇷 韩国 · 首尔 01 ❤️',
    ];
    final sw = Stopwatch()..start();
    var totalTokens = 0;
    for (var i = 0; i < 500; i++) {
      for (final s in inputs) {
        totalTokens += EmojiRenderer.parse(s).length;
      }
    }
    sw.stop();
    // Print timing for Task 04 report
    // ignore: avoid_print
    print('PERF tokenize 5000 mixed node names: ${sw.elapsedMilliseconds} ms ($totalTokens tokens)');
    expect(sw.elapsedMilliseconds, lessThan(250));
  });

  testWidgets('Debug panel renders Emoji self-check card and placeholder cleanly', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.reset());

    final state = PrototypeState(
      initialThemeMode: ThemeMode.dark,
      initialRegionCode: 'TW',
    );
    await tester.pumpWidget(
      TheWyjPrototypeApp(state: state, openDebugOnStart: true),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('内置 Emoji 渲染引擎自检（离线 Twemoji + flag-icons）'), findsOneWidget);
    expect(find.byType(EmojiPlaceholderWidget), findsOneWidget);
    expect(find.byType(EmojiGlyph), findsWidgets);
  });
}
