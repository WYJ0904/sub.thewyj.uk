// Local review fixture. No subscriptions, real downloads or network checks.
import 'package:thewyj_ui_prototype/core/mihomo_models.dart';

import 'nodes_preview.dart' as nodes;

class ProviderReviewBackend extends nodes.ReviewBackend {
  ProviderReviewBackend({this.slow = true});
  final bool slow;
  final history = <String, DateTime>{};
  final updates = <String>[];
  bool failNext = false;
  final Map<String, List<String>> sources = {
    '亚洲线路': nodes.samples.keys.take(8).toList(),
    '美洲线路': nodes.samples.keys.skip(8).take(2).toList()
      ..add(nodes.samples.keys.elementAt(12)),
    '其他地区': nodes.samples.keys
        .skip(10)
        .where((n) => !n.contains('温哥华'))
        .toList(),
  };
  final rules = {'常用网站': 1684, '流媒体服务': 326, '局域网直连': 25, '广告过滤': 8256};
  final now = DateTime.now();
  @override
  Future<CoreProxiesSnapshot> listProxies() async {
    final base = await super.listProxies();
    return CoreProxiesSnapshot(
      groupNames: base.groupNames,
      items: {
        ...base.items,
        for (final source in sources.entries)
          for (final n in source.value)
            n: CoreProxyItem(
              name: n,
              type: 'Shadowsocks',
              providerName: source.key,
            ),
      },
    );
  }

  @override
  Future<List<CoreProviderItem>> listProviders() async {
    final entries = {
      for (final s in sources.entries) s.key: s.value.length,
      ...rules,
    };
    return [
      for (final (index, entry) in entries.entries.indexed)
        CoreProviderItem(
          name: entry.key,
          type: sources.containsKey(entry.key) ? 'Proxy' : 'Rule',
          vehicleType: entry.key == '局域网直连' ? 'File' : 'HTTP',
          count: entry.value,
          path: '',
          updateAt:
              history[entry.key] ??
              now.subtract(Duration(minutes: 18 + index * 55)),
          subscriptionInfo: index == 0
              ? CoreSubscriptionInfo(
                  upload: 3 << 30,
                  download: 25 << 30,
                  total: 160 << 30,
                  expire:
                      now
                          .add(const Duration(days: 30))
                          .millisecondsSinceEpoch ~/
                      1000,
                )
              : null,
        ),
    ];
  }

  @override
  Future<void> updateProvider(String name) async {
    updates.add(name);
    if (slow) await Future<void>.delayed(const Duration(milliseconds: 640));
    if (failNext) {
      failNext = false;
      throw StateError('controlled failure');
    }
    history[name] = DateTime.now();
  }

  @override
  Future<CoreProviderItem?> getProvider(String name) async =>
      (await listProviders()).where((p) => p.name == name).firstOrNull;
}

Future<void> main() =>
    nodes.runReview(ProviderReviewBackend(), providers: true);
