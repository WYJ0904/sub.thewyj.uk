import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../emoji/emoji_asset_store.dart';

/// Cache telemetry exposed to the dev debug panel and deterministic tests.
@immutable
class FlagTextureCacheStats {
  const FlagTextureCacheStats({
    required this.cachedCount,
    required this.maxCached,
    required this.hits,
    required this.misses,
    required this.evictions,
    required this.inFlightCount,
  });

  final int cachedCount;
  final int maxCached;
  final int hits;
  final int misses;
  final int evictions;
  final int inFlightCount;
}

/// Unified Flag Globe Texture Provider interface (shared with Task 07).
///
/// Uses official audited SVG assets from `flags_4x3_svg.pack` (`lipis/flag-icons v7.10.0`
/// MIT + Twemoji `cq`/`ea` SVGs CC-BY 4.0) with bounded LRU caching and deferred disposal.
abstract interface class FlagTextureProvider {
  ui.Image? peek(String code);
  Future<ui.Image> load(String code);
  Future<void> warmUpAll(Iterable<String> codes);
  Future<void> preloadPriority(String activeCode, Iterable<String> neighbors);
  FlagTextureCacheStats get stats;
}

class StandardFlagTextureProvider implements FlagTextureProvider {
  StandardFlagTextureProvider({this.maxCachedTextures = 32});

  static const int width = 1024;
  static const int height = 512;

  final int maxCachedTextures;
  final LinkedHashMap<String, ui.Image> _cache = LinkedHashMap();
  final Map<String, Future<ui.Image>> _pending = {};

  int _hits = 0;
  int _misses = 0;
  int _evictions = 0;

  @override
  FlagTextureCacheStats get stats => FlagTextureCacheStats(
    cachedCount: _cache.length,
    maxCached: maxCachedTextures,
    hits: _hits,
    misses: _misses,
    evictions: _evictions,
    inFlightCount: _pending.length,
  );

  String _normalizeKey(String code) {
    final upper = code.trim().toUpperCase();
    if (upper == 'OFFLINE') return 'OFFLINE';
    if (upper == 'UNKNOWN' || upper == 'XX') return 'UNKNOWN';
    if (upper == 'LOADING') return 'LOADING';
    final region = EmojiAssetStore.instance.regions.lookup(code);
    return region?.code ?? 'UNKNOWN';
  }

  @override
  ui.Image? peek(String code) {
    final key = _normalizeKey(code);
    final img = _cache.remove(key);
    if (img != null) {
      _cache[key] = img;
      _hits += 1;
    }
    return img;
  }

  @override
  Future<ui.Image> load(String code) {
    final key = _normalizeKey(code);
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      _hits += 1;
      return Future.value(cached);
    }
    _misses += 1;
    return _pending.putIfAbsent(key, () async {
      try {
        final image = await _renderEquirectangular(key);
        _insert(key, image);
        return image;
      } finally {
        _pending.remove(key);
      }
    });
  }

  @override
  Future<void> warmUpAll(Iterable<String> codes) async {
    for (final c in codes) {
      if (_cache.length >= maxCachedTextures) break;
      await load(c);
    }
  }

  @override
  Future<void> preloadPriority(
    String activeCode,
    Iterable<String> neighbors,
  ) async {
    await load(activeCode);
    final activeKey = _normalizeKey(activeCode);
    for (final n in neighbors) {
      if (_normalizeKey(n) == activeKey) continue;
      if (_cache.length >= maxCachedTextures) break;
      await load(n);
    }
  }

  void _insert(String key, ui.Image image) {
    final old = _cache.remove(key);
    if (old != null && old != image) {
      Future<void>.delayed(const Duration(seconds: 2), () {
        try {
          old.dispose();
        } catch (_) {}
      });
    }
    _cache[key] = image;
    while (_cache.length > maxCachedTextures) {
      // Pin LOADING so active globes never hold a disposed placeholder image.
      final candidate = _cache.keys.firstWhere(
        (k) => k != 'LOADING',
        orElse: () => '',
      );
      if (candidate.isEmpty) break;
      final oldest = _cache.remove(candidate);
      _evictions += 1;
      if (oldest != null) {
        Future<void>.delayed(const Duration(seconds: 2), () {
          try {
            oldest.dispose();
          } catch (_) {}
        });
      }
    }
  }

  Future<ui.Image> _renderEquirectangular(String normalizedCode) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    );

    if (normalizedCode == 'OFFLINE') {
      _paintOffline(canvas);
    } else if (normalizedCode == 'UNKNOWN') {
      _paintUnknown(canvas);
    } else if (normalizedCode == 'LOADING') {
      _paintLoading(canvas);
    } else {
      await _paintSvgFlagTexture(canvas, normalizedCode);
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    return image;
  }

  Future<void> _paintSvgFlagTexture(Canvas canvas, String regionCode) async {
    final store = EmojiAssetStore.instance;
    if (!store.isInitialized) {
      await store.initialize();
    }

    final info =
        await store.loadFlagPicture(regionCode) ??
        await store.loadFlagPicture('xx');
    if (info == null) {
      _paintUnknown(canvas);
      return;
    }

    // Rasterize the full licensed vector once. The two square supplements
    // contain their flag between y=5 and y=31 in a 36-unit emoji viewport.
    const w = 768;
    const h = 576;
    final source = ui.PictureRecorder();
    final picture = Canvas(source);
    final square = regionCode == 'CQ' || regionCode == 'EA';
    final src = info.size;
    final bounds = square
        ? Rect.fromLTWH(0, src.height * 5 / 36, src.width, src.height * 26 / 36)
        : Offset.zero & src;
    picture.scale(w / bounds.width, h / bounds.height);
    picture.translate(-bounds.left, -bounds.top);
    if (regionCode == 'NP') {
      // Center the non-rectangular pennant on its white field.
      picture.translate(src.width * .22, 0);
    }
    picture.drawPicture(info.picture);
    final vector = source.endRecording();
    final image = await vector.toImage(w, h);
    vector.dispose();

    // Bake a spherical atlas once per region. Both edges meet on the
    // antimeridian. Latitude is close to equal-area near the equator, with
    // enough angular contribution for the outermost stripes to stay visible.
    // A 4:3 source has equal horizontal/vertical scale at the front center.
    const area = Rect.fromLTWH(0, 0, width * 1.0, height * 1.0);
    canvas.drawRect(
      area,
      Paint()
        ..color = switch (regionCode) {
          'EA' => const Color(0xffc60a1d),
          'CQ' => const Color(0xffeeeeee),
          _ => Colors.white,
        },
    );
    final shader = ui.ImageShader(
      image,
      TileMode.clamp,
      TileMode.clamp,
      Matrix4.identity().storage,
      filterQuality: FilterQuality.low,
    );
    final paint = Paint()..shader = shader;
    // Split the US atlas at the hoist, behind the left limb. Route the fly
    // through the back so all thirteen bands continue, with a single canton.
    void patch(double start, double end, double Function(double) longitude) {
      const nx = 96, ny = 64;
      final pos = Float32List((nx + 1) * (ny + 1) * 2);
      final uv = Float32List(pos.length);
      final indexes = Uint16List(nx * ny * 6);
      int p = 0, k = 0;
      for (int y = 0; y <= ny; y++) {
        final lat = (y / ny - .5) * math.pi;
        final v = .5 + .5 * (.78 * math.sin(lat) + .22 * lat / (math.pi / 2));
        for (int x = 0; x <= nx; x++) {
          final t = start + (end - start) * x / nx;
          pos[p] = t * width;
          uv[p++] = .5 + (w - 1) * longitude(t);
          pos[p] = y / ny * height;
          uv[p++] = .5 + (h - 1) * v;
          if (x == nx || y == ny) continue;
          final i = y * (nx + 1) + x;
          indexes[k++] = i;
          indexes[k++] = i + 1;
          indexes[k++] = i + nx + 1;
          indexes[k++] = i + 1;
          indexes[k++] = i + nx + 2;
          indexes[k++] = i + nx + 1;
        }
      }
      final mesh = ui.Vertices.raw(
        ui.VertexMode.triangles,
        pos,
        textureCoordinates: uv,
        indices: indexes,
      );
      canvas.drawVertices(mesh, BlendMode.srcOver, paint);
      mesh.dispose();
    }

    if (regionCode == 'US') {
      patch(0, .21875, (t) => .8 - .16 * t / .21875);
      patch(.21875, .78125, (t) {
        final x = (t - .5) / .28125;
        return .5 + .5 * (1.22 * x - .22 * x * x * x);
      });
      patch(.78125, 1, (t) => 1 - .2 * (t - .78125) / .21875);
    } else {
      // Continuous cloth: reverse side shares both limbs with the face,
      // avoiding a hard cut even when the hoist and fly differ in color.
      patch(0, 1, (t) {
        final x = math.sin((t - .5) * math.pi * 2);
        return .5 + .5 * x * (.69 + .31 * x * x * x * x);
      });
    }
    shader.dispose();
    image.dispose();
  }

  void _paintLoading(Canvas canvas) {
    final full = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
    canvas.drawRect(full, Paint()..color = const Color(0xFF424B58));
    final c = const Offset(width / 2, height / 2);
    canvas.drawCircle(
      c,
      90,
      Paint()
        ..color = const Color(0x55A7B3C6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..isAntiAlias = true,
    );
  }

  void _paintUnknown(Canvas canvas) {
    final full = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
    canvas.drawRect(full, Paint()..color = const Color(0xFF566070));
    final c = const Offset(width / 2, height / 2);
    canvas.drawCircle(
      c,
      106,
      Paint()
        ..color = const Color(0x99E5A93C)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..isAntiAlias = true,
    );
    final tp = TextPainter(
      text: const TextSpan(
        text: '?',
        style: TextStyle(
          fontFamily: 'JetBrainsMono',
          fontSize: 124,
          fontWeight: FontWeight.w600,
          color: Color(0xFFE9EEF5),
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(c.dx - tp.width / 2, c.dy - tp.height / 2));
    tp.dispose();
  }

  void _paintOffline(Canvas canvas) {
    final full = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
    canvas.drawRect(full, Paint()..color = const Color(0xFF474E59));
    final c = const Offset(width / 2, height / 2);
    final rad = math.min(width, height) * 0.21;
    final stroke = Paint()
      ..color = const Color(0xAAC7CDD8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    canvas.drawCircle(c, rad, stroke);
    canvas.drawLine(
      Offset(c.dx - rad * 0.72, c.dy + rad * 0.72),
      Offset(c.dx + rad * 0.72, c.dy - rad * 0.72),
      stroke,
    );
  }
}

/// Static façade kept clean for `FlagGlobe` & Task 07 handoff.
class FlagTextureCache {
  FlagTextureCache._();

  static const int width = StandardFlagTextureProvider.width;
  static const int height = StandardFlagTextureProvider.height;

  static final FlagTextureProvider provider = StandardFlagTextureProvider();

  static FlagTextureCacheStats get stats => provider.stats;
  static ui.Image? peek(String code) => provider.peek(code);
  static Future<ui.Image> load(String code) => provider.load(code);
  static Future<void> warmUpAll(Iterable<String> codes) =>
      provider.warmUpAll(codes);
  static Future<void> preloadPriority(
    String activeCode,
    Iterable<String> neighbors,
  ) => provider.preloadPriority(activeCode, neighbors);
}
