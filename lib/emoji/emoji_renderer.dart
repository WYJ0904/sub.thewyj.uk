import 'dart:ui' as ui;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import 'emoji_asset_store.dart';
import 'emoji_tokenizer.dart';
import 'region_registry.dart';

/// Unified offline Emoji & Flag rendering engine for Windows and Android.
///
/// Design invariants:
/// 1. Completely independent of OS color Emoji fonts (`Segoe UI Emoji` / `Noto Color Emoji`).
/// 2. 100% offline — all assets come from local `TWPK` binary packs (`Twemoji v17.0.3`
///    & `flag-icons v7.10.0`).
/// 3. Missing assets render an explicit built-in placeholder widget, NEVER silently
///    falling back to OS emoji glyphs.
/// 4. Shared `RegionRegistry` ensures `HK`, `TW`, `MO`, `CN` map independently and
///    consistently across text, node lists, proxy groups, and the 3D flag globe.
class EmojiRenderer {
  EmojiRenderer._();

  static EmojiAssetStore get store => EmojiAssetStore.instance;
  static RegionRegistry get regions => store.regions;

  static Future<void> initialize([AssetBundle? bundle]) =>
      store.initialize(bundle);

  /// Parses mixed CJK / Latin / Emoji / Flag text into deterministic tokens.
  static List<EmojiToken> parse(String text) {
    return EmojiTokenizer.tokenize(
      text,
      hasAssetKey: store.isInitialized ? store.hasEmojiKey : null,
    );
  }

  /// Resolves an emoji sequence or hex key to its canonical local Twemoji key,
  /// returning `null` when unavailable (will render placeholder, never OS emoji).
  static String? resolveEmojiKey(String input) {
    if (RegExp(r'^[0-9a-fA-F-]+$').hasMatch(input.trim())) {
      return store.resolveEmojiKey(input.trim());
    }
    final tokens = parse(input);
    final first = tokens.where((t) => t.isEmoji).firstOrNull;
    if (first == null) return null;
    return store.resolveEmojiKey(first.rawKey ?? '') ??
        store.resolveEmojiKey(first.normalizedKey ?? '');
  }

  /// Resolves a region code, alias, or flag emoji to a standard 4:3 SVG flag key.
  static String? resolveFlagKey(String regionOrAlias) =>
      store.resolveFlagKey(regionOrAlias);

  /// Builds an inline `TextSpan` mixing normal text with built-in emoji `WidgetSpan`s.
  ///
  /// Every recognized emoji token is replaced with an `EmojiGlyph` (or built-in
  /// `EmojiPlaceholderWidget` if missing) so OS emoji fonts are never invoked.
  static InlineSpan buildTextSpan(
    String text, {
    TextStyle? style,
    double? emojiSize,
    TextScaler? textScaler,
  }) {
    final tokens = parse(text);
    final rawSize = emojiSize ?? ((style?.fontSize ?? 14.0) * 1.12);
    final baseSize = textScaler != null ? textScaler.scale(rawSize) : rawSize;

    if (tokens.isEmpty) {
      return TextSpan(text: '', style: style);
    }

    // Fast path: pure text with zero emoji tokens.
    if (tokens.length == 1 && !tokens.first.isEmoji) {
      return TextSpan(text: tokens.first.text, style: style);
    }

    final children = <InlineSpan>[];
    for (final token in tokens) {
      if (!token.isEmoji) {
        children.add(TextSpan(text: token.text, style: style));
      } else {
        final key = (token.rawKey != null
                ? store.resolveEmojiKey(token.rawKey!)
                : null) ??
            (token.normalizedKey != null
                ? store.resolveEmojiKey(token.normalizedKey!)
                : null);

        final accessibleLabel = token.regionCode != null
            ? (regions.lookup(token.regionCode!)?.zhCn ?? token.text)
            : token.text;

        children.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1.0),
              child: key != null
                  ? EmojiGlyph(
                      assetKey: key,
                      size: baseSize,
                      semanticLabel: accessibleLabel,
                    )
                  : EmojiPlaceholderWidget(
                      size: baseSize,
                      tooltip: token.normalizedKey ?? 'missing',
                    ),
            ),
          ),
        );
      }
    }

    return TextSpan(style: style, children: children);
  }
}

/// Drop-in text widget rendering mixed Chinese, English, digits, flags, and Emoji
/// identically on Windows and Android without OS Emoji font fallback.
class EmojiText extends StatelessWidget {
  const EmojiText(
    this.text, {
    super.key,
    this.style,
    this.maxLines,
    this.overflow = TextOverflow.clip,
    this.textAlign = TextAlign.start,
    this.emojiSize,
  });

  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow overflow;
  final TextAlign textAlign;
  final double? emojiSize;

  @override
  Widget build(BuildContext context) {
    final effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    return Text.rich(
      EmojiRenderer.buildTextSpan(
        text,
        style: effectiveStyle,
        emojiSize: emojiSize,
        textScaler: MediaQuery.textScalerOf(context),
      ),
      maxLines: maxLines,
      overflow: overflow,
      textAlign: textAlign,
    );
  }
}

/// Renders a single bundled Twemoji 72×72 PNG glyph using the LRU image cache.
/// Displays [EmojiPlaceholderWidget] if the key is missing or fails to decode.
class EmojiGlyph extends StatefulWidget {
  const EmojiGlyph({
    super.key,
    required this.assetKey,
    this.size = 18,
    this.semanticLabel,
  });

  final String assetKey;
  final double size;
  final String? semanticLabel;

  @override
  State<EmojiGlyph> createState() => _EmojiGlyphState();
}

class _EmojiGlyphState extends State<EmojiGlyph> {
  ui.Image? _image;
  bool _failed = false;
  String? _retainedKey;

  void _releaseCurrent() {
    final k = _retainedKey;
    if (k != null) {
      EmojiAssetStore.instance.releaseEmoji(k);
      _retainedKey = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant EmojiGlyph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.assetKey != widget.assetKey) {
      _releaseCurrent();
      _resolve();
    }
  }

  @override
  void dispose() {
    _releaseCurrent();
    super.dispose();
  }

  void _resolve() {
    final store = EmojiAssetStore.instance;
    if (!store.isInitialized) {
      _image = null;
      _failed = false;
      store.initialize().then((_) {
        if (mounted) _resolve();
      });
      return;
    }

    final peeked = store.peekEmojiImage(widget.assetKey);
    if (peeked != null) {
      _releaseCurrent();
      store.retainEmoji(widget.assetKey);
      _retainedKey = widget.assetKey;
      _image = peeked;
      _failed = false;
      return;
    }

    _image = null;
    _failed = false;
    final key = widget.assetKey;
    store.loadEmojiImage(key).then((img) {
      if (!mounted || widget.assetKey != key) return;
      if (img != null) {
        _releaseCurrent();
        store.retainEmoji(key);
        _retainedKey = key;
      }
      setState(() {
        _image = img;
        _failed = img == null;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return EmojiPlaceholderWidget(size: widget.size, tooltip: widget.assetKey);
    }
    final img = _image;
    if (img == null) {
      return SizedBox(width: widget.size, height: widget.size);
    }
    final raw = RawImage(
      image: img,
      width: widget.size,
      height: widget.size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
    );
    final label = widget.semanticLabel;
    if (label == null || label.isEmpty) {
      return ExcludeSemantics(child: raw);
    }
    return Semantics(
      label: label,
      image: true,
      child: raw,
    );
  }
}

/// Renders an official, audited standard 4:3 flat SVG flag from `flags_4x3_svg.pack`
/// (`lipis/flag-icons v7.10.0` MIT + Twemoji `cq`/`ea` SVGs CC-BY 4.0).
///
/// Shares the exact same `RegionRegistry` as the 3D flag globe and text tokenizer.
class FlagIconWidget extends StatelessWidget {
  const FlagIconWidget({
    super.key,
    required this.code,
    this.width = 24,
    this.height = 18,
    this.borderRadius = 2.5,
    this.borderColor,
  });

  final String code;
  final double width;
  final double height;
  final double borderRadius;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final store = EmojiAssetStore.instance;
    final upper = code.trim().toUpperCase();
    final isOffline = upper == 'OFFLINE';
    final loader = isOffline ? null : store.getFlagSvgLoader(code);

    Widget inner;
    if (isOffline) {
      inner = Container(
        color: const Color(0xFF474E59),
        alignment: Alignment.center,
        child: const Icon(Icons.wifi_off, size: 11, color: Color(0xFFE2E6EC)),
      );
    } else if (loader != null) {
      inner = SvgPicture(
        loader,
        width: width,
        height: height,
        fit: BoxFit.cover,
        excludeFromSemantics: true,
      );
    } else {
      inner = EmojiPlaceholderWidget(size: height, tooltip: 'flag:$code');
    }

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: borderColor ?? const Color(0x388892A2),
          width: 0.7,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: inner,
    );
  }
}

/// Built-in monochrome geometric placeholder for missing Emoji / Flag assets.
///
/// Explicitly guarantees we NEVER silently fall back to the OS Emoji font.
class EmojiPlaceholderWidget extends StatelessWidget {
  const EmojiPlaceholderWidget({
    super.key,
    required this.size,
    this.tooltip,
  });

  final double size;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF232832) : const Color(0xFFE6E9EF);
    final fg = isDark ? const Color(0xFF8C96A6) : const Color(0xFF636C7B);
    final box = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(size * 0.22),
        border: Border.all(color: fg.withValues(alpha: 0.45), width: 0.8),
      ),
      child: Text(
        '?',
        style: TextStyle(
          fontFamily: 'JetBrainsMono',
          fontSize: (size * 0.62).clamp(8.0, 20.0),
          fontWeight: FontWeight.w600,
          color: fg,
          height: 1.0,
        ),
      ),
    );
    if (tooltip == null || tooltip!.isEmpty) return box;
    return Semantics(label: '缺失图标 $tooltip', child: box);
  }
}
