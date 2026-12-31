// Local Windows Debug asset test. No profile, network or proxy operations.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show LicenseRegistry, kDebugMode;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/emoji/flag_name_controller.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe.dart';
import 'package:thewyj_ui_prototype/globe/flag_globe_state_machine.dart';
import 'package:thewyj_ui_prototype/globe/flag_textures.dart';
import 'package:thewyj_ui_prototype/widgets/node_flag.dart';

const _flags = {'TW': '🇹🇼', 'HK': '🇭🇰', 'MO': '🇲🇴'};
void _check(bool valid, String reason) {
  if (!valid) throw StateError(reason);
}

Future<void> main() async {
  _check(kDebugMode && Platform.isWindows, 'Requires Windows Debug');
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final stamp = DateTime.now().microsecondsSinceEpoch;
  await EmojiRenderer.initialize();
  final store = EmojiAssetStore.instance;
  final notices = await rootBundle.load('NOTICES.Z');
  final raw = gzip.decode(
    notices.buffer.asUint8List(notices.offsetInBytes, notices.lengthInBytes),
  );
  final licenses = await LicenseRegistry.licenses.length.timeout(
    const Duration(seconds: 15),
  );
  _check(raw.isNotEmpty && licenses > 0, 'Missing notices');
  final counts = [
    store.twemojiPack!.length,
    store.flagsPack!.length,
    store.regions.all.length,
  ];
  _check(counts.join(',') == '4009,280,282', 'Asset counts $counts');
  final records = <String, List<String>>{};
  final globes = <String, FlagGlobeStateMachine>{};
  for (final entry in _flags.entries) {
    final code = entry.key;
    final region = store.regions.lookup(code)!;
    final key = EmojiRenderer.resolveEmojiKey(entry.value)!;
    _check(
      key == store.resolveEmojiKey(region.twemojiKey!) &&
          store.resolveFlagKey(code) == code.toLowerCase() &&
          NodeFlagInfo.fromName(entry.value).region?.code == code,
      'Region mismatch $code',
    );
    final emoji = await store.loadEmojiImage(key);
    _check(emoji?.width == 72 && emoji?.height == 72, 'Emoji decode $code');
    _check(await store.loadFlagPicture(code) != null, 'SVG decode $code');
    final globe = await FlagTextureCache.load(code);
    final pixels = (await globe.toByteData())!;
    records[code] = [
      sha256.convert(store.getEmojiPngBytes(key)!).toString(),
      sha256.convert(store.getFlagSvgBytes(code)!).toString(),
      sha256
          .convert(
            pixels.buffer.asUint8List(
              pixels.offsetInBytes,
              pixels.lengthInBytes,
            ),
          )
          .toString(),
    ];
    globes[code] = FlagGlobeStateMachine(
      initialVerifiedExit: VerifiedExitSnapshot(
        regionCode: code,
        displayIp: '',
        city: '',
        isp: '',
        nodeName: code,
        groupName: '',
        outboundMode: GlobeOutboundMode.rule,
        txId: 1,
        verifiedAt: DateTime.now(),
      ),
    );
  }
  for (var i = 0; i < 3; i++) {
    _check(
      records.values.map((v) => v[i]).toSet().length == 3,
      'Duplicate asset $i',
    );
  }
  final capture = GlobalKey();
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: RepaintBoundary(
            key: capture,
            child: ColoredBox(
              color: Colors.white,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Meridian · Windows Debug · 本地资源验证（受控数据）'),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final e in _flags.entries)
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FlagGlobe(
                                stateMachine: globes[e.key]!,
                                size: 160,
                                reducedMotion: true,
                                motionOff: true,
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(e.key),
                                  const SizedBox(width: 12),
                                  EmojiText(
                                    e.value,
                                    style: const TextStyle(fontSize: 28),
                                  ),
                                  const SizedBox(width: 12),
                                  NodeFlag(
                                    info: NodeFlagInfo.fromName(e.value),
                                    width: 36,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  SizedBox(
                    width: 340,
                    child: TextField(
                      controller: FlagNameController(
                        text: '🇹🇼 台湾   🇭🇰 香港   🇲🇴 澳门',
                      ),
                      decoration: const InputDecoration(
                        labelText: '订阅名称',
                        border: InputBorder.none,
                      ),
                      style: const TextStyle(fontSize: 14),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await binding.endOfFrame;
  await Future<void>.delayed(const Duration(milliseconds: 900));
  await binding.endOfFrame;
  const folder = String.fromEnvironment('MERIDIAN_ASSET_REPORT');
  final report = {
    'run': stamp,
    'counts': counts,
    'noticesBytes': raw.length,
    'licenses': licenses,
    'sha256': records,
  };
  if (folder.isNotEmpty) {
    await Directory(folder).create(recursive: true);
    final stem = '$folder/restart-$stamp';
    final boundary =
        capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.5);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('$stem.png').writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
    await File('$stem.json').writeAsString(jsonEncode(report));
  }
  stdout.writeln('MERIDIAN_ASSETS_OK $stamp counts=$counts licenses=$licenses');
}
