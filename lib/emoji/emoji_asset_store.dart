import 'dart:async' show FutureRecord4;
import 'dart:collection';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'emoji_tokenizer.dart';
import 'region_registry.dart';
import 'twpk_pack.dart';

/// Diagnostic snapshot for Task 04 verification and performance reporting.
class EmojiCacheStats {
  const EmojiCacheStats({
    required this.initialized,
    required this.emojiAssetCount,
    required this.flagAssetCount,
    required this.regionCount,
    required this.twemojiPackBytes,
    required this.flagPackBytes,
    required this.cachedEmojiImages,
    required this.cachedFlagPictures,
    required this.imageHits,
    required this.imageMisses,
    required this.imageEvictions,
    required this.missingKeys,
  });

  final bool initialized;
  final int emojiAssetCount;
  final int flagAssetCount;
  final int regionCount;
  final int twemojiPackBytes;
  final int flagPackBytes;
  final int cachedEmojiImages;
  final int cachedFlagPictures;
  final int imageHits;
  final int imageMisses;
  final int imageEvictions;
  final Set<String> missingKeys;
}

/// Completely offline local asset store for Twemoji v17.0.3 PNGs, flag-icons v7.10.0
/// standard 4:3 SVGs, and the full ISO 3166-1 + extra region mapping table.
///
/// Strictly zero network imports / zero runtime HTTP fetches.
class EmojiAssetStore {
  EmojiAssetStore({
    this.maxCachedEmojiImages = 256,
    this.maxCachedFlagPictures = 96,
  });

  static const String twemojiPackAsset = 'assets/emoji/twemoji_72x72.pack';
  static const String flagsPackAsset = 'assets/emoji/flags_4x3_svg.pack';
  static const String regionsJsonAsset = 'assets/emoji/regions.json';
  static const String manifestJsonAsset = 'assets/emoji/manifest.json';

  /// Global shared instance initialized once at app startup.
  static final EmojiAssetStore instance = EmojiAssetStore();

  final int maxCachedEmojiImages;
  final int maxCachedFlagPictures;

  TwpkPack? _twemojiPack;
  TwpkPack? _flagsPack;
  RegionRegistry _regions = RegionRegistry.empty();
  Map<String, dynamic> _manifest = const {};

  /// Secondary index: variation-selector-stripped key -> canonical pack key.
  /// Handles ZWJ sequences where callers omit or insert `U+FE0F`.
  final Map<String, String> _strippedToCanonical = {};

  /// Bounded LRU caches (insertion-ordered LinkedHashMap; oldest at first key).
  final LinkedHashMap<String, ui.Image> _emojiImageCache = LinkedHashMap();
  final Map<String, Future<ui.Image?>> _emojiImagePending = {};
  final Map<String, int> _emojiRefCounts = {};

  final LinkedHashMap<String, PictureInfo> _flagPictureCache = LinkedHashMap();
  final Map<String, Future<PictureInfo?>> _flagPicturePending = {};
  final Map<String, SvgBytesLoader> _flagLoaderCache = {};

  bool _initialized = false;
  Future<void>? _initFuture;

  int _imageHits = 0;
  int _imageMisses = 0;
  int _imageEvictions = 0;
  final Set<String> _missingKeys = {};
  static const int _maxMissingKeys = 256;

  void _recordMissingKey(String key) {
    if (_missingKeys.length >= _maxMissingKeys) return;
    _missingKeys.add(key);
  }

  /// Retains a canonical emoji key so mounted glyphs never have their image disposed.
  void retainEmoji(String rawKey) {
    final canonical = resolveEmojiKey(rawKey);
    if (canonical == null) return;
    _emojiRefCounts[canonical] = (_emojiRefCounts[canonical] ?? 0) + 1;
  }

  /// Releases a previously retained emoji key.
  void releaseEmoji(String rawKey) {
    final canonical = resolveEmojiKey(rawKey);
    if (canonical == null) return;
    final next = (_emojiRefCounts[canonical] ?? 0) - 1;
    if (next <= 0) {
      _emojiRefCounts.remove(canonical);
    } else {
      _emojiRefCounts[canonical] = next;
    }
  }

  bool get isInitialized => _initialized;
  RegionRegistry get regions => _regions;
  Map<String, dynamic> get manifest => _manifest;
  TwpkPack? get twemojiPack => _twemojiPack;
  TwpkPack? get flagsPack => _flagsPack;

  Future<void> initialize([AssetBundle? bundle]) {
    if (_initialized) return Future.value();
    return _initFuture ??= _loadFromBundle(bundle ?? rootBundle);
  }

  Future<void> _loadFromBundle(AssetBundle bundle) async {
    // A debug restart can overlap the Windows asset bundle being refreshed.
    // Read each named asset independently of completion order. Never keep a
    // failed future as the store's permanent initialization result.
    try {
      Future<Uint8List> bytes(String key) async {
        for (var attempt = 0; ; attempt++) {
          try {
            final data = await bundle.load(key);
            if (data.lengthInBytes == 0) {
              throw FlutterError('Empty asset: $key');
            }
            return data.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            );
          } on FlutterError {
            if (attempt >= 3) rethrow;
            bundle.evict(key);
            await Future<void>.delayed(Duration(milliseconds: 80 << attempt));
          }
        }
      }

      final (emoji, flags, regions, manifest) = await (
        bytes(twemojiPackAsset),
        bytes(flagsPackAsset),
        bytes(regionsJsonAsset),
        bytes(manifestJsonAsset),
      ).wait;
      initializeFromMemory(
        twemojiPackBytes: emoji,
        flagsPackBytes: flags,
        regionsJson: utf8.decode(regions),
        manifestJson: utf8.decode(manifest),
      );
    } finally {
      _initFuture = null;
    }
  }

  /// Direct synchronous initialization from pre-loaded bytes (ideal for unit tests).
  void initializeFromMemory({
    required Uint8List twemojiPackBytes,
    required Uint8List flagsPackBytes,
    required String regionsJson,
    String? manifestJson,
  }) {
    final emoji = TwpkPack.fromBytes(twemojiPackBytes);
    final flags = TwpkPack.fromBytes(flagsPackBytes);
    final regions = RegionRegistry.fromJsonString(regionsJson);
    final manifest = manifestJson == null
        ? <String, dynamic>{}
        : jsonDecode(manifestJson) as Map<String, dynamic>;
    _twemojiPack = emoji;
    _flagsPack = flags;
    _regions = regions;
    _manifest = manifest;
    _strippedToCanonical.clear();
    for (final k in _twemojiPack!.keys) {
      final stripped = EmojiTokenizer.stripVariationSelectors(k);
      _strippedToCanonical.putIfAbsent(stripped, () => k);
    }
    _initialized = true;
  }

  /// Resolves an arbitrary codepoint sequence key against the local Twemoji pack.
  /// Returns the canonical pack key if present, or `null` if missing.
  String? resolveEmojiKey(String rawKey) {
    final pack = _twemojiPack;
    if (pack == null || rawKey.isEmpty) return null;

    final lower = rawKey.toLowerCase();
    // 1. Exact match (best for ZWJ sequences with FE0F).
    if (pack.contains(lower)) return lower;

    // 2. Canonical Twemoji normalization (strips FE0F/FE0E when no ZWJ).
    final norm = EmojiTokenizer.normalizeKey(lower);
    if (pack.contains(norm)) return norm;

    // 3. Unconditionally stripped VS match (handles Taiwan U+FE0F and ZWJ variants).
    final stripped = EmojiTokenizer.stripVariationSelectors(lower);
    if (pack.contains(stripped)) return stripped;
    return _strippedToCanonical[stripped];
  }

  bool hasEmojiKey(String key) => resolveEmojiKey(key) != null;

  Uint8List? getEmojiPngBytes(String rawKey) {
    final canonical = resolveEmojiKey(rawKey);
    if (canonical == null) {
      _recordMissingKey(rawKey);
      return null;
    }
    return _twemojiPack?.getBytes(canonical);
  }

  /// Resolves a standard 4:3 SVG flag key (`hk`, `tw`, `mo`, `cn`, `sh-ac`, `cq`, ...).
  String? resolveFlagKey(String regionOrAlias) {
    final pack = _flagsPack;
    if (pack == null) return null;

    final lower = regionOrAlias.trim().toLowerCase();
    if (pack.contains(lower)) return lower;

    final region = _regions.lookup(regionOrAlias);
    if (region != null && pack.contains(region.flagKey)) {
      return region.flagKey;
    }
    return null;
  }

  Uint8List? getFlagSvgBytes(String regionOrAlias) {
    final key = resolveFlagKey(regionOrAlias);
    if (key == null) return null;
    return _flagsPack?.getBytes(key);
  }

  SvgBytesLoader? getFlagSvgLoader(String regionOrAlias) {
    final key = resolveFlagKey(regionOrAlias);
    if (key == null) return null;
    final existing = _flagLoaderCache[key];
    if (existing != null) return existing;
    final bytes = _flagsPack?.getBytes(key);
    if (bytes == null) return null;
    final loader = SvgBytesLoader(bytes);
    _flagLoaderCache[key] = loader;
    return loader;
  }

  /// Synchronously peeks a decoded emoji `ui.Image` from the LRU cache.
  ui.Image? peekEmojiImage(String rawKey) {
    final canonical = resolveEmojiKey(rawKey);
    if (canonical == null) return null;
    final img = _emojiImageCache.remove(canonical);
    if (img != null) {
      _emojiImageCache[canonical] = img; // Mark most-recently-used.
      _imageHits++;
    }
    return img;
  }

  /// Asynchronously decodes and LRU-caches a Twemoji 72×72 PNG image.
  Future<ui.Image?> loadEmojiImage(String rawKey) {
    final canonical = resolveEmojiKey(rawKey);
    if (canonical == null) {
      _recordMissingKey(rawKey);
      _imageMisses++;
      return Future.value(null);
    }
    final cached = _emojiImageCache.remove(canonical);
    if (cached != null) {
      _emojiImageCache[canonical] = cached;
      _imageHits++;
      return Future.value(cached);
    }
    final pending = _emojiImagePending[canonical];
    if (pending != null) return pending;

    _imageMisses++;
    final bytes = _twemojiPack?.getBytes(canonical);
    if (bytes == null) return Future.value(null);

    final future = () async {
      try {
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        codec.dispose();
        final img = frame.image;
        _insertEmojiImage(canonical, img);
        return img;
      } catch (_) {
        _recordMissingKey(canonical);
        return null;
      } finally {
        _emojiImagePending.remove(canonical);
      }
    }();

    _emojiImagePending[canonical] = future;
    return future;
  }

  void _insertEmojiImage(String key, ui.Image image) {
    final existing = _emojiImageCache.remove(key);
    if (existing != null && existing != image && (_emojiRefCounts[key] ?? 0) <= 0) {
      _deferDisposeImage(existing);
    }
    _emojiImageCache[key] = image;
    if (_emojiImageCache.length <= maxCachedEmojiImages) return;
    final toEvict = <String>[];
    for (final k in _emojiImageCache.keys) {
      if (_emojiImageCache.length - toEvict.length <= maxCachedEmojiImages) break;
      if ((_emojiRefCounts[k] ?? 0) <= 0) {
        toEvict.add(k);
      }
    }
    for (final k in toEvict) {
      final oldestImg = _emojiImageCache.remove(k);
      _imageEvictions++;
      if (oldestImg != null) {
        _deferDisposeImage(oldestImg);
      }
    }
  }

  /// Deferred disposal avoids crashing any frame that may still reference an evicted image.
  void _deferDisposeImage(ui.Image image) {
    Future<void>.delayed(const Duration(seconds: 2), () {
      try {
        image.dispose();
      } catch (_) {}
    });
  }

  /// Asynchronously loads & caches an SVG `PictureInfo` for a standard 4:3 flag.
  Future<PictureInfo?> loadFlagPicture(String regionOrAlias) {
    final key = resolveFlagKey(regionOrAlias);
    if (key == null) return Future.value(null);

    final cached = _flagPictureCache.remove(key);
    if (cached != null) {
      _flagPictureCache[key] = cached;
      return Future.value(cached);
    }
    final pending = _flagPicturePending[key];
    if (pending != null) return pending;

    final bytes = _flagsPack?.getBytes(key);
    if (bytes == null) return Future.value(null);

    final future = () async {
      try {
        final info = await vg.loadPicture(SvgBytesLoader(bytes), null);
        _insertFlagPicture(key, info);
        return info;
      } catch (_) {
        _recordMissingKey('flag:$key');
        return null;
      } finally {
        _flagPicturePending.remove(key);
      }
    }();

    _flagPicturePending[key] = future;
    return future;
  }

  void _insertFlagPicture(String key, PictureInfo info) {
    final existing = _flagPictureCache.remove(key);
    if (existing != null && !identical(existing, info)) {
      Future<void>.delayed(const Duration(seconds: 2), () {
        try {
          existing.picture.dispose();
        } catch (_) {}
      });
    }
    _flagPictureCache[key] = info;
    while (_flagPictureCache.length > maxCachedFlagPictures) {
      final oldestKey = _flagPictureCache.keys.first;
      final oldest = _flagPictureCache.remove(oldestKey);
      if (oldest != null) {
        Future<void>.delayed(const Duration(seconds: 2), () {
          try {
            oldest.picture.dispose();
          } catch (_) {}
        });
      }
    }
  }

  EmojiCacheStats get stats => EmojiCacheStats(
    initialized: _initialized,
    emojiAssetCount: _twemojiPack?.length ?? 0,
    flagAssetCount: _flagsPack?.length ?? 0,
    regionCount: _regions.length,
    twemojiPackBytes: _twemojiPack?.totalBytes ?? 0,
    flagPackBytes: _flagsPack?.totalBytes ?? 0,
    cachedEmojiImages: _emojiImageCache.length,
    cachedFlagPictures: _flagPictureCache.length,
    imageHits: _imageHits,
    imageMisses: _imageMisses,
    imageEvictions: _imageEvictions,
    missingKeys: Set.unmodifiable(_missingKeys),
  );
}
