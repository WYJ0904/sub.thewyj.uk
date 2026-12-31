/// Represents a parsed segment of mixed text + Emoji / Flag sequences.
class EmojiToken {
  const EmojiToken.text(this.text)
      : isEmoji = false,
        rawKey = null,
        normalizedKey = null,
        regionCode = null,
        isFlag = false;

  const EmojiToken.emoji({
    required this.text,
    required this.rawKey,
    required this.normalizedKey,
    this.regionCode,
    this.isFlag = false,
  }) : isEmoji = true;

  final String text;
  final bool isEmoji;
  final bool isFlag;

  /// Exact lowercase hyphen-separated hex codepoints (e.g. `1f3f3-fe0f-200d-1f308`).
  final String? rawKey;

  /// Canonical variation-selector-normalized key (e.g. `1f1f9-1f1fc` for Taiwan
  /// even if the source text inserted `U+FE0F`).
  final String? normalizedKey;

  /// Resolved ISO 3166-1 / subdivision code if this token is a flag sequence.
  final String? regionCode;

  @override
  String toString() => isEmoji
      ? 'EmojiToken.emoji($normalizedKey, flag=$isFlag, region=$regionCode)'
      : 'EmojiToken.text("$text")';
}

/// Pure Dart Unicode Emoji sequence tokenizer (zero OS font dependency).
///
/// Correctly handles:
/// - Country & region flags (Regional Indicator pairs, including stray `U+FE0F`
///   inside Taiwan or other flag sequences)
/// - Subdivision tag flags (`🏴󠁧󠁢󠁥󠁮󠁧󠁿`, `🏴󠁧󠁢󠁳󠁣󠁴󠁿`, `🏴󠁧󠁢󠁷󠁬󠁳󠁿`)
/// - Keycap combining sequences (`0️⃣`–`9️⃣`, `#️⃣`, `*️⃣`)
/// - ZWJ composite sequences (`👨‍👩‍👧‍👦`, `👩‍💻`, `🏳️‍🌈`, `🏃🏻‍♀️‍➡️`, etc.)
/// - Skin tone modifiers (`U+1F3FB`–`U+1F3FF`)
/// - Variation selectors (`U+FE0F` emoji presentation, `U+FE0E` text presentation)
/// - Mixed CJK, Latin, digits, punctuation, and Emoji inline text
class EmojiTokenizer {
  EmojiTokenizer._();

  static const int _zwj = 0x200D;
  static const int _vs15Text = 0xFE0E;
  static const int _vs16Emoji = 0xFE0F;
  static const int _keycapEnclosing = 0x20E3;
  static const int _blackFlag = 0x1F3F4;
  static const int _tagEnd = 0xE007F;

  /// Parses [input] into an ordered list of text and emoji tokens.
  ///
  /// [hasAssetKey] is an optional predicate backed by `EmojiAssetStore` so that
  /// bundled emoji singletons (even edge Unicode 17.0 codepoints) are detected
  /// with 100% accuracy while unrecognized emoji codepoints still become
  /// placeholder tokens rather than silently falling back to the OS emoji font.
  static List<EmojiToken> tokenize(
    String input, {
    bool Function(String key)? hasAssetKey,
  }) {
    if (input.isEmpty) return const [];

    final runes = input.runes.toList(growable: false);
    final tokens = <EmojiToken>[];
    final textBuf = StringBuffer();
    var i = 0;

    void flushText() {
      if (textBuf.isNotEmpty) {
        tokens.add(EmojiToken.text(textBuf.toString()));
        textBuf.clear();
      }
    }

    while (i < runes.length) {
      final r = runes[i];

      // 1. Subdivision tag flag: U+1F3F4 + U+E0020..U+E007E + U+E007F
      if (r == _blackFlag && i + 2 < runes.length && _isTagSpec(runes[i + 1])) {
        var j = i + 1;
        while (j < runes.length && _isTagSpec(runes[j])) {
          j++;
        }
        if (j < runes.length && runes[j] == _tagEnd) {
          flushText();
          final seq = runes.sublist(i, j + 1);
          final key = _joinHex(seq);
          tokens.add(
            EmojiToken.emoji(
              text: String.fromCharCodes(seq),
              rawKey: key,
              normalizedKey: key,
              regionCode: _tagSeqToRegionCode(seq),
              isFlag: true,
            ),
          );
          i = j + 1;
          continue;
        }
      }

      // 2. Regional Indicator pair (country / region flag).
      // Explicitly tolerates stray U+FE0F / U+FE0E before, between, or after the pair
      // (covers Taiwan flag text sequence U+1F1F9 U+FE0F U+1F1FC etc.).
      if (_isRegionalIndicator(r)) {
        var j = i + 1;
        while (j < runes.length && _isVariationSelector(runes[j])) {
          j++;
        }
        if (j < runes.length && _isRegionalIndicator(runes[j])) {
          final secondRi = runes[j];
          var end = j + 1;
          while (end < runes.length && _isVariationSelector(runes[end])) {
            end++;
          }
          flushText();
          final rawSeq = runes.sublist(i, end);
          final normSeq = [r, secondRi];
          final region = String.fromCharCodes([
            0x41 + (r - 0x1F1E6),
            0x41 + (secondRi - 0x1F1E6),
          ]);
          tokens.add(
            EmojiToken.emoji(
              text: String.fromCharCodes(rawSeq),
              rawKey: _joinHex(rawSeq),
              normalizedKey: _joinHex(normSeq),
              regionCode: region,
              isFlag: true,
            ),
          );
          i = end;
          continue;
        }
      }

      // 3. Keycap combining sequence: [0-9#*] + optional VS16/VS15 + U+20E3
      if (_isKeycapBase(r)) {
        var j = i + 1;
        if (j < runes.length && _isVariationSelector(runes[j])) {
          j++;
        }
        if (j < runes.length && runes[j] == _keycapEnclosing) {
          flushText();
          final rawSeq = runes.sublist(i, j + 1);
          final normSeq = [r, _keycapEnclosing];
          tokens.add(
            EmojiToken.emoji(
              text: String.fromCharCodes(rawSeq),
              rawKey: _joinHex(rawSeq),
              normalizedKey: _joinHex(normSeq),
            ),
          );
          i = j + 1;
          continue;
        }
      }

      // 4. General emoji / ZWJ / skin-tone / variation-selector sequence
      final next = i + 1 < runes.length ? runes[i + 1] : -1;
      final explicitText = next == _vs15Text;
      final explicitEmoji = next == _vs16Emoji;
      final hasSkin = _isSkinToneModifier(next);
      final singleHex = r.toRadixString(16);

      // Ignore plain ASCII / CJK unless forced with U+FE0F (e.g. ©️, ®️, ™️).
      final isAsciiOrCjk = r < 0x80 ||
          (r >= 0x4E00 && r <= 0x9FFF) ||
          (r >= 0x3000 && r <= 0x303F) ||
          (r >= 0xFF00 && r <= 0xFFEF);
      final startsEmoji = !explicitText &&
          ((explicitEmoji && _canTakeEmojiPresentation(r)) ||
              hasSkin ||
              (!isAsciiOrCjk &&
                  (_isLikelyEmoji(r) ||
                      (hasAssetKey != null && hasAssetKey(singleHex)))));

      if (startsEmoji) {
        var j = i + 1;
        // Consume optional variation selector & skin tone modifier on base.
        if (j < runes.length && runes[j] == _vs16Emoji) j++;
        if (j < runes.length && _isSkinToneModifier(runes[j])) j++;

        // Greedily consume ZWJ chains: ZWJ + next emoji + optional VS16 + optional skin tone.
        while (j + 1 < runes.length && runes[j] == _zwj) {
          var k = j + 1;
          final part = runes[k];
          if (_isLikelyEmoji(part) ||
              _isRegionalIndicator(part) ||
              part == 0x2640 ||
              part == 0x2642 ||
              part == 0x2695 ||
              part == 0x2696 ||
              part == 0x2708 ||
              part == 0x2764 ||
              part == 0x27A1 ||
              part == 0x2B05 ||
              part == 0x2B06 ||
              part == 0x2B07 ||
              (hasAssetKey != null && hasAssetKey(part.toRadixString(16)))) {
            k++;
            if (k < runes.length && runes[k] == _vs16Emoji) k++;
            if (k < runes.length && _isSkinToneModifier(runes[k])) k++;
            if (k < runes.length && runes[k] == _vs16Emoji) k++;
            j = k;
          } else {
            break;
          }
        }

        // Handle trailing keycap if ever preceded by VS.
        if (j < runes.length && runes[j] == _keycapEnclosing) {
          j++;
        }

        flushText();
        final rawSeq = runes.sublist(i, j);
        final rawKey = _joinHex(rawSeq);
        final normKey = normalizeKey(rawKey);
        tokens.add(
          EmojiToken.emoji(
            text: String.fromCharCodes(rawSeq),
            rawKey: rawKey,
            normalizedKey: normKey,
          ),
        );
        i = j;
        continue;
      }

      // Skip lone variation selectors so they never appear as tofu glyphs.
      if (_isVariationSelector(r)) {
        i++;
        continue;
      }

      textBuf.writeCharCode(r);
      i++;
    }

    flushText();
    return tokens;
  }

  /// Normalizes a hyphen-separated hex codepoint sequence to match Twemoji's
  /// canonical asset naming rule:
  /// - Strips `fe0f` and `fe0e` whenever no ZWJ (`200d`) is present.
  /// - Preserves `fe0f` when ZWJ is present (while `EmojiAssetStore` also
  ///   maintains a stripped-VS fallback map for full resilience).
  static String normalizeKey(String rawKey) {
    final parts = rawKey
        .toLowerCase()
        .split('-')
        .where((p) => p.isNotEmpty)
        .map((p) => int.tryParse(p, radix: 16)?.toRadixString(16) ?? p)
        .toList();
    final hasZwj = parts.contains('200d');
    final cleaned = hasZwj
        ? parts.where((p) => p != 'fe0e').toList()
        : parts.where((p) => p != 'fe0f' && p != 'fe0e').toList();
    return cleaned.join('-');
  }

  /// Strips all `fe0f` and `fe0e` variation selectors unconditionally.
  static String stripVariationSelectors(String key) {
    return key
        .toLowerCase()
        .split('-')
        .where((p) => p.isNotEmpty && p != 'fe0f' && p != 'fe0e')
        .join('-');
  }

  static String _joinHex(List<int> runes) =>
      runes.map((r) => r.toRadixString(16)).join('-');

  static bool _isRegionalIndicator(int r) => r >= 0x1F1E6 && r <= 0x1F1FF;
  static bool _isSkinToneModifier(int r) => r >= 0x1F3FB && r <= 0x1F3FF;
  static bool _isVariationSelector(int r) => r == _vs15Text || r == _vs16Emoji;
  static bool _isTagSpec(int r) => r >= 0xE0020 && r <= 0xE007E;
  static bool _isKeycapBase(int r) =>
      (r >= 0x30 && r <= 0x39) || r == 0x23 || r == 0x2A;

  static bool _canTakeEmojiPresentation(int r) {
    return _isLikelyEmoji(r) ||
        r == 0x00A9 || // ©
        r == 0x00AE || // ®
        r == 0x203C || // ‼
        r == 0x2049 || // ⁉
        r == 0x2122 || // ™
        r == 0x2139 || // ℹ
        (r >= 0x2194 && r <= 0x21AA) ||
        (r >= 0x231A && r <= 0x27BF) ||
        r == 0x2934 ||
        r == 0x2935 ||
        (r >= 0x2B05 && r <= 0x2B55) ||
        r == 0x3030 ||
        r == 0x303D ||
        r == 0x3297 ||
        r == 0x3299;
  }

  static String? _tagSeqToRegionCode(List<int> seq) {
    // 1f3f4 + e0067 ('g') + e0062 ('b') + ... + e007f
    if (seq.length < 4 || seq.first != _blackFlag || seq.last != _tagEnd) {
      return null;
    }
    final chars = <int>[];
    for (var i = 1; i < seq.length - 1; i++) {
      final t = seq[i];
      if (t >= 0xE0061 && t <= 0xE007A) {
        chars.add(0x41 + (t - 0xE0061));
      } else if (t >= 0xE0030 && t <= 0xE0039) {
        chars.add(0x30 + (t - 0xE0030));
      }
    }
    if (chars.length >= 4) {
      final raw = String.fromCharCodes(chars);
      return '${raw.substring(0, 2)}-${raw.substring(2)}';
    }
    return null;
  }

  /// Broad Unicode Emoji block detector covering Unicode Emoji 17.0.
  static bool _isLikelyEmoji(int r) {
    if (r >= 0x1F300 && r <= 0x1FAFF) return true; // Misc Symbols..Symbols & Pictographs Ext-A
    if (r >= 0x1F000 && r <= 0x1F2FF) return true; // Mahjong, Playing Cards, Enclosed
    if (r >= 0x2600 && r <= 0x27BF) return true;   // Misc Symbols & Dingbats
    if (r >= 0x2300 && r <= 0x23FF) return true;   // Misc Technical (watch, hourglass, etc.)
    if (r >= 0x2B00 && r <= 0x2BFF) return true;   // Stars, arrows, squares
    if (r == 0x203C || r == 0x2049 || r == 0x2139) return true;
    if (r >= 0x25A0 && r <= 0x25FF && (r == 0x25AA || r == 0x25AB || r == 0x25B6 || r == 0x25C0 || r >= 0x25FB)) {
      return true;
    }
    if (r == 0x2934 || r == 0x2935 || r == 0x3030 || r == 0x303D || r == 0x3297 || r == 0x3299) {
      return true;
    }
    return false;
  }
}
