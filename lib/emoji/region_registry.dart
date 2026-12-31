import 'dart:convert';

enum RegionLocale { zhCn, zhTw, en }

class RegionInfo {
  const RegionInfo({
    required this.code,
    required this.iso,
    required this.zhCn,
    required this.zhCnFull,
    required this.zhTw,
    required this.zhTwFull,
    required this.en,
    required this.continent,
    required this.twemojiKey,
    required this.flagKey,
    required this.flagSource,
    required this.aliases,
  });

  final String code;
  final bool iso;
  final String zhCn;
  final String zhCnFull;
  final String zhTw;
  final String zhTwFull;
  final String en;
  final String continent;
  final String? twemojiKey;
  final String flagKey;
  final String flagSource;
  final List<String> aliases;

  String displayName([RegionLocale locale = RegionLocale.zhCn]) =>
      switch (locale) {
        RegionLocale.zhCn => zhCn,
        RegionLocale.zhTw => zhTw,
        RegionLocale.en => en,
      };

  factory RegionInfo.fromJson(Map<String, dynamic> json) {
    return RegionInfo(
      code: (json['code'] as String).toUpperCase(),
      iso: json['iso'] as bool? ?? false,
      zhCn: json['zhCn'] as String? ?? '',
      zhCnFull: json['zhCnFull'] as String? ?? '',
      zhTw: json['zhTw'] as String? ?? '',
      zhTwFull: json['zhTwFull'] as String? ?? '',
      en: json['en'] as String? ?? '',
      continent: json['continent'] as String? ?? '',
      twemojiKey: json['twemojiKey'] as String?,
      flagKey: (json['flagKey'] as String? ?? 'xx').toLowerCase(),
      flagSource: json['flagSource'] as String? ?? 'flag-icons',
      aliases: ((json['aliases'] as List<dynamic>?) ?? const [])
          .map((e) => (e as String).toLowerCase())
          .toList(growable: false),
    );
  }
}

/// Complete ISO 3166-1 + territory/subdivision/organization region registry.
///
/// Guarantees:
/// - `HK` (香港), `TW` (台湾), `MO` (澳门), `CN` (中国) are strictly independent entries.
/// - Handles case normalization, alias matching, Unicode Regional Indicator pairs
///   (including `U+FE0F` variation selectors inside Taiwan flag sequences),
///   subdivision tag flags (`GB-ENG`, `GB-SCT`, `GB-WLS`), and safe fallback (`XX`).
class RegionRegistry {
  RegionRegistry._(
    this._regions,
    this._byCode,
    this._byAlias,
    this._byTwemojiKey,
    this._phraseAliases,
  );

  static const RegionInfo unknown = RegionInfo(
    code: 'XX',
    iso: false,
    zhCn: '未知地区',
    zhCnFull: '未知地区',
    zhTw: '未知地區',
    zhTwFull: '未知地區',
    en: 'Unknown',
    continent: '',
    twemojiKey: null,
    flagKey: 'xx',
    flagSource: 'flag-icons',
    aliases: ['unknown', 'unk', 'xx'],
  );

  final List<RegionInfo> _regions;
  final Map<String, RegionInfo> _byCode;
  final Map<String, RegionInfo> _byAlias;
  final Map<String, RegionInfo> _byTwemojiKey;
  final List<({String alias, RegionInfo region, bool isAscii})> _phraseAliases;

  List<RegionInfo> get all => _regions;
  int get length => _regions.length;
  int get isoCount => _regions.where((r) => r.iso).length;

  factory RegionRegistry.fromJsonString(String jsonStr) {
    final map = jsonDecode(jsonStr) as Map<String, dynamic>;
    final rawList = (map['regions'] as List<dynamic>?) ?? const [];
    final regions = <RegionInfo>[];
    final byCode = <String, RegionInfo>{};
    final byAlias = <String, RegionInfo>{};
    final byTwemojiKey = <String, RegionInfo>{};
    final phraseAliases = <({String alias, RegionInfo region, bool isAscii})>[];

    // First pass: register canonical codes.
    for (final item in rawList) {
      final info = RegionInfo.fromJson(item as Map<String, dynamic>);
      regions.add(info);
      byCode[info.code] = info;
      byAlias[info.code.toLowerCase()] = info;
      if (info.twemojiKey != null) {
        byTwemojiKey[info.twemojiKey!.toLowerCase()] = info;
      }
    }

    // Second pass: register aliases without ever overwriting a canonical 2-letter code
    // or cross-contaminating HK/TW/MO/CN.
    const protectedCodes = {'HK', 'TW', 'MO', 'CN'};
    for (final info in regions) {
      for (final rawAlias in info.aliases) {
        final alias = rawAlias.trim().toLowerCase();
        if (alias.isEmpty) continue;
        final existing = byAlias[alias];
        if (existing != null) {
          if (existing.code == info.code) continue;
          // Never overwrite canonical code match or protected region alias.
          if (alias == existing.code.toLowerCase() ||
              protectedCodes.contains(existing.code)) {
            continue;
          }
        }
        byAlias[alias] = info;
      }
      // Prepare phrase list for node-name auto-detection (exclude tiny 1-char aliases).
      for (final rawAlias in info.aliases) {
        final a = rawAlias.trim().toLowerCase();
        if (a.length < 2) continue;
        if (a == 'xx' || a == 'unknown' || a == 'unk') continue;
        final isAscii = a.codeUnits.every((c) => c < 128);
        // Require ASCII aliases to match at word boundaries.
        phraseAliases.add((alias: a, region: info, isAscii: isAscii));
      }
    }

    // Longest phrase first to prevent partial shadowing (e.g. "northern ireland" before "ireland").
    phraseAliases.sort((a, b) => b.alias.length.compareTo(a.alias.length));

    return RegionRegistry._(
      List.unmodifiable(regions),
      Map.unmodifiable(byCode),
      Map.unmodifiable(byAlias),
      Map.unmodifiable(byTwemojiKey),
      List.unmodifiable(phraseAliases),
    );
  }

  /// Creates an empty fallback registry (useful before assets load or in unit tests).
  factory RegionRegistry.empty() => RegionRegistry._(
        const [unknown],
        const {'XX': unknown},
        const {'xx': unknown, 'unknown': unknown},
        const {},
        const [],
      );

  /// Extracts a normalized 2-letter regional indicator code (e.g. `TW`) from a string
  /// that may contain `U+FE0F` / `U+FE0E` variation selectors anywhere inside the pair.
  static String? extractRegionalIndicatorCode(String input) {
    final filtered = <int>[];
    for (final r in input.runes) {
      if (r == 0xFE0F || r == 0xFE0E) continue;
      filtered.add(r);
    }
    for (var i = 0; i + 1 < filtered.length; i++) {
      final a = filtered[i];
      final b = filtered[i + 1];
      if (_isRegionalIndicator(a) && _isRegionalIndicator(b)) {
        return String.fromCharCodes([
          0x41 + (a - 0x1F1E6),
          0x41 + (b - 0x1F1E6),
        ]);
      }
    }
    return null;
  }

  /// Extracts Twemoji key for a subdivision tag flag (e.g. England `GB-ENG`).
  static String? extractSubdivisionTagKey(List<int> runes) {
    for (var i = 0; i < runes.length; i++) {
      if (runes[i] != 0x1F3F4) continue;
      var j = i + 1;
      final tag = <int>[0x1F3F4];
      while (j < runes.length && runes[j] >= 0xE0020 && runes[j] <= 0xE007E) {
        tag.add(runes[j]);
        j++;
      }
      if (tag.length > 1 && j < runes.length && runes[j] == 0xE007F) {
        tag.add(0xE007F);
        return tag.map((r) => r.toRadixString(16)).join('-');
      }
    }
    return null;
  }

  static bool _isRegionalIndicator(int r) => r >= 0x1F1E6 && r <= 0x1F1FF;

  static bool _isAsciiWordChar(int codeUnit) =>
      (codeUnit >= 0x30 && codeUnit <= 0x39) ||
      (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
      (codeUnit >= 0x61 && codeUnit <= 0x7A);

  /// Strict lookup returning `null` if no matching region is found.
  RegionInfo? lookup(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // Special sentinel names used by prototype states.
    final upper = trimmed.toUpperCase();
    if (upper == 'UNKNOWN' || upper == 'OFFLINE') {
      return _byCode['XX'] ?? unknown;
    }

    // 1. Direct canonical code hit (case-insensitive).
    final direct = _byCode[upper];
    if (direct != null) return direct;

    // 2. Subdivision tag flag check.
    final subKey = extractSubdivisionTagKey(trimmed.runes.toList());
    if (subKey != null) {
      final sub = _byTwemojiKey[subKey];
      if (sub != null) return sub;
    }

    // 3. Regional Indicator flag check (handles Taiwan U+FE0F normalization).
    final ri = extractRegionalIndicatorCode(trimmed);
    if (ri != null) {
      final riMatch = _byCode[ri];
      if (riMatch != null) return riMatch;
    }

    // 4. Twemoji asset key lookup (e.g. "1f1f9-fe0f-1f1fc" or "1f1ed-1f1f0").
    final normalizedKey = trimmed
        .toLowerCase()
        .replaceAll('-fe0f', '')
        .replaceAll('-fe0e', '');
    final byTw = _byTwemojiKey[normalizedKey];
    if (byTw != null) return byTw;

    // 5. Normalized alias lookup.
    final aliasKey = trimmed.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    return _byAlias[aliasKey];
  }

  /// Safe lookup that returns `XX` (`unknown`) when unrecognized.
  RegionInfo lookupOrUnknown(String? raw) =>
      lookup(raw) ?? _byCode['XX'] ?? unknown;

  /// Looks up a region from a Twemoji flag asset key (e.g. `"1f1ed-1f1f0"` -> `HK`).
  RegionInfo? lookupByTwemojiKey(String key) {
    final norm = key
        .toLowerCase()
        .replaceAll('-fe0f', '')
        .replaceAll('-fe0e', '');
    return _byTwemojiKey[norm];
  }

  /// Detects a region from a full proxy node name (e.g. `"🇭🇰 香港 · 专线 01"`,
  /// `"🇹🇼 TW-Taipei-02"`, `"🇺🇸 US West"`).
  RegionInfo? detectFromNodeName(String nodeName) {
    if (nodeName.trim().isEmpty) return null;

    // 1. Embedded subdivision tag flag (highest specificity).
    final subKey = extractSubdivisionTagKey(nodeName.runes.toList());
    if (subKey != null) {
      final match = _byTwemojiKey[subKey];
      if (match != null) return match;
    }

    // 2. Embedded Regional Indicator pair (with U+FE0F normalization).
    final ri = extractRegionalIndicatorCode(nodeName);
    if (ri != null) {
      final match = _byCode[ri];
      if (match != null) return match;
    }

    // 3. Phrase / alias scan (longest-first, word-boundary safe for ASCII).
    final lower = nodeName.toLowerCase();
    for (final item in _phraseAliases) {
      final idx = lower.indexOf(item.alias);
      if (idx < 0) continue;
      if (item.isAscii) {
        final beforeOk =
            idx == 0 || !_isAsciiWordChar(lower.codeUnitAt(idx - 1));
        final end = idx + item.alias.length;
        final afterOk =
            end >= lower.length || !_isAsciiWordChar(lower.codeUnitAt(end));
        if (!beforeOk || !afterOk) continue;
      }
      return item.region;
    }
    return null;
  }

  String displayName(
    String codeOrAlias, {
    RegionLocale locale = RegionLocale.zhCn,
  }) =>
      lookupOrUnknown(codeOrAlias).displayName(locale);
}
