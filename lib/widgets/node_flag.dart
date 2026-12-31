import 'package:material_ui/material_ui.dart';

import '../core/backend_state.dart';
import '../core/profile_manager.dart';
import '../emoji/emoji.dart';
import '../theme/meridian_theme.dart';
import 'node_country_codes.dart';

// Node labels are untrusted display hints, never an egress measurement.
// Interpret short codes only in the leading region field. A protocol,
// provider, or route suffix must never supply or override this field.
final _countryPrefix = RegExp(
  r'^[\s\d\p{P}\p{S}]*([A-Za-z]{2,3})(?![A-Za-z])',
  unicode: true,
);
final _transportLabel = RegExp(
  r'^(?:cf|ss|ws|tls)[\s\p{P}]*(?:中转|中轉|优选|優選|relay|cdn|反代|trojan|vless|vmess|hy2|tuic)',
  caseSensitive: false,
  unicode: true,
);
// Build once from the licensed country registry. Do not include its city
// aliases. Longest-first alternatives consume e.g. 南苏丹 before 苏丹.
final _namesByRegistry = Expando<_CountryNames>();

class _CountryNames {
  final Map<String, String> codes = {};
  late final RegExp pattern;
  _CountryNames(RegionRegistry regions) {
    for (final region in regions.all.where((e) => e.iso)) {
      for (final alias in [
        region.zhCn,
        region.zhTw,
        region.zhCnFull,
        region.zhTwFull,
        region.en,
      ]) {
        if (alias.length >= 2) codes[alias.toLowerCase()] = region.code;
      }
    }
    final keys = codes.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final ascii = RegExp('[a-z]');
    pattern = RegExp(
      keys.isEmpty
          ? r'(?!)'
          : keys
                .map((key) {
                  final left = ascii.hasMatch(key[0]) ? r'(?<![a-z])' : '';
                  final right = ascii.hasMatch(key[key.length - 1])
                      ? r'(?![a-z])'
                      : '';
                  return '$left${RegExp.escape(key)}$right';
                })
                .join('|'),
    );
  }
}

RegionInfo? nodeDisplayRegion(String name, RegionRegistry regions) {
  final text = name.trim();
  if (text.isEmpty) return null;
  final flag =
      RegionRegistry.extractSubdivisionTagKey(text.runes.toList()) ??
      RegionRegistry.extractRegionalIndicatorCode(text);
  if (flag != null) return regions.lookup(flag);

  final names = _namesByRegistry[regions] ??= _CountryNames(regions);
  String? named;
  for (final match in names.pattern.allMatches(text.toLowerCase())) {
    final code = names.codes[match[0]];
    if (named != null && named != code) return null;
    named = code;
  }
  if (named != null) return regions.lookup(named);
  final prefix = _countryPrefix.firstMatch(text)?.group(1)?.toUpperCase();
  if (prefix == null || _transportLabel.hasMatch(text)) return null;
  final code = prefix.length == 3 ? nodeCountryCodes[prefix] : prefix;
  if (code == null) return null;
  final region = regions.lookup(code);
  return region?.iso == true ? region : null;
}

enum NodeFlagSource { verified, label, unknown, group }

/// Pure UI projection. This never reads the session exit, server IP, raw YAML
/// text, logs, or a name-indexed history. AGY owns validation and storage.
@immutable
class NodeFlagInfo {
  const NodeFlagInfo._(this.region, this.source, [this.verifiedAt]);
  final RegionInfo? region;
  final NodeFlagSource source;
  final DateTime? verifiedAt;

  static const unknown = NodeFlagInfo._(null, NodeFlagSource.unknown);
  static const group = NodeFlagInfo._(null, NodeFlagSource.group);

  factory NodeFlagInfo.fromName(String name) {
    final region = nodeDisplayRegion(name, EmojiAssetStore.instance.regions);
    return region == null || region.code == 'XX'
        ? unknown
        : NodeFlagInfo._(region, NodeFlagSource.label);
  }

  factory NodeFlagInfo.fromNode(BackendProxyNodeSummary item) {
    if (item.isGroup) return group;
    if (item.isBuiltIn) return unknown;
    final id = item.nodeId;
    final verified = item.verifiedExit;
    if (id != null &&
        id.trim().isNotEmpty &&
        verified != null &&
        verified.nodeId == id &&
        verified.verifiedAt.isUtc) {
      final code = verified.countryCode;
      final region = EmojiAssetStore.instance.regions.lookup(code);
      if (region != null && region.iso && region.code == code) {
        return NodeFlagInfo._(
          region,
          NodeFlagSource.verified,
          verified.verifiedAt,
        );
      }
    }
    return NodeFlagInfo.fromName(item.name);
  }

  /// Remove conflicting inline flag glyphs only from rendered text. The
  /// original name remains the only value sent to existing action methods.
  String displayName(String name) {
    final label = withoutInlineFlags(name);
    return label.isNotEmpty ? label : region?.zhCn ?? '未命名节点';
  }

  String get description => switch (source) {
    NodeFlagSource.verified => '上次验证的出口 · ${region!.zhCn}',
    NodeFlagSource.label => '节点名称标注 · ${region!.zhCn}',
    NodeFlagSource.unknown => '地区未知',
    NodeFlagSource.group => '代理组',
  };
}

String withoutInlineFlags(String name) {
  if (!name.contains('\ud83c')) return name;
  return EmojiTokenizer.tokenize(name)
      .where((t) => !t.isFlag)
      .map((t) => t.text)
      .join()
      .trim();
}

class NodeFlag extends StatelessWidget {
  const NodeFlag({super.key, required this.info, this.width = 24});
  final NodeFlagInfo info;
  final double width;
  @override
  Widget build(BuildContext context) {
    final region = info.region;
    return Tooltip(
      message: info.description,
      child: Semantics(
        label: info.description,
        image: true,
        child: SizedBox(
          width: width,
          child: region == null
              ? Icon(
                  info.source == NodeFlagSource.group
                      ? Icons.layers_outlined
                      : Icons.language,
                  color: MeridianColors.of(context).inkMuted,
                  size: width * .8,
                )
              : FlagIconWidget(
                  code: region.code,
                  width: width,
                  height: width * .75,
                  borderRadius: 2,
                ),
        ),
      ),
    );
  }
}

class NodeFlagLabel extends StatelessWidget {
  const NodeFlagLabel({
    super.key,
    required this.name,
    required this.info,
    required this.style,
    this.width = 20,
  });
  final String name;
  final NodeFlagInfo info;
  final TextStyle style;
  final double width;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      NodeFlag(info: info, width: width),
      const SizedBox(width: 8),
      Flexible(
        child: EmojiText(
          info.displayName(name),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      ),
    ],
  );
}

NodeFlagInfo subscriptionFlag(
  ProfileManager pm,
  String profileId,
  Map<String, dynamic> proxy,
) {
  final item = profileId.isEmpty ? null : pm.nodeFlagForProxy(profileId, proxy);
  if (item != null) {
    final info = NodeFlagInfo.fromNode(item);
    if (info.source == NodeFlagSource.verified) return info;
  }
  return NodeFlagInfo.fromName(proxy['name']?.toString() ?? '');
}
