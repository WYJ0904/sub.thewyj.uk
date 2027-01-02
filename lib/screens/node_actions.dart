import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/core_session_controller.dart';
import '../core/mihomo_models.dart';
import '../core/node_preferences.dart';
import '../emoji/emoji.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/node_flag.dart';
import 'aux_form.dart';

Future<bool?> loadLocalConfig(
  BuildContext context,
  CoreSessionController core, {
  bool reduced = false,
}) {
  var paste = false;
  return openForm<bool>(
    context,
    title: '加载本地配置',
    action: '加载配置',
    reduced: reduced,
    fields: (f) => [
      f.note(
        Platform.isWindows
            ? '将使用独立端口并关闭 TUN。请仅加载可信配置。'
            : '将启动内核或替换运行中的配置。请仅加载可信来源。',
        warning: true,
      ),
      f.choices(
        const {false: '本地文件', true: '粘贴 YAML'},
        paste,
        (v) => paste = v,
      ),
      if (paste)
        f.field('yaml', '配置内容', lines: 10, code: true)
      else
        yamlPathField(f),
    ],
    submit: (f) async {
      final value = f.input(paste ? 'yaml' : 'path').text.trim();
      if (value.isEmpty) throw FormIssue(paste ? '请粘贴 YAML 内容。' : '请选择配置文件。');
      if (!paste && !await File(value).exists()) {
        throw const FormIssue('未找到文件，请检查路径。');
      }
      if (!f.mounted) return false;
      final ok = paste
          ? await core.loadInlineTestYaml(value)
          : await core.loadConfigFile(value);
      if (!ok) throw const FormIssue('未能加载，请检查配置和内核状态。');
      return true;
    },
  );
}

Future<void> pickQuickNode(
  BuildContext context,
  CoreSessionController core,
  ValueChanged<String> feedback, {
  bool reduced = false,
}) async {
  var query = '';
  final result = await openForm<(String, String)>(
    context,
    title: '选择代理组与节点',
    reduced: reduced,
    width: 560,
    fields: (f) => [
      f.field(
        'search',
        '搜索节点',
        onChanged: (v) => f.change(() => query = v.trim().toLowerCase()),
        suffix: query.isEmpty
            ? null
            : IconButton(
                tooltip: '清空搜索',
                icon: const Icon(Icons.close),
                onPressed: () => f.change(() {
                  query = '';
                  f.input('search').clear();
                }),
              ),
      ),
      ListenableBuilder(
        listenable: core,
        builder: (ctx, _) {
          final c = MeridianColors.of(ctx);
          final snapshot = core.backendState;
          final isGlobalMode = snapshot.outboundMode == MihomoMode.global;
          final groups = snapshot.groups
              .where(
                (g) =>
                    isGlobalMode
                        ? g.name == 'GLOBAL'
                        : (!g.hidden || g.name == snapshot.selectedGroupName) &&
                            g.name != 'GLOBAL',
              )
              .toList(growable: false);
          final effectiveGroups = groups.isNotEmpty
              ? groups
              : snapshot.groups
                  .where((g) => !g.hidden || g.name == snapshot.selectedGroupName)
                  .toList(growable: false);
          final group = isGlobalMode
              ? (effectiveGroups.where((g) => g.name == 'GLOBAL').firstOrNull ??
                  effectiveGroups.firstOrNull)
              : (effectiveGroups
                      .where((g) => g.name == snapshot.selectedGroupName)
                      .firstOrNull ??
                  effectiveGroups.firstOrNull);
          if (group == null) return f.note('当前配置没有可选节点');
          final nodes = group.nodes
              .where((n) => n.name.toLowerCase().contains(query))
              .toList();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (snapshot.outboundMode == MihomoMode.direct)
                f.note('当前为直连模式，流量不经过代理组。'),
              DropdownButton<String>(
                isExpanded: true,
                itemHeight: 48,
                value: group.name,
                items: [
                  for (final g in effectiveGroups)
                    DropdownMenuItem(
                      value: g.name,
                      child: EmojiText(
                        g.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: effectiveGroups.length < 2
                    ? null
                    : (name) {
                        if (name != null && name != group.name) {
                          f.change(() {
                            query = '';
                            f.input('search').clear();
                          });
                          unawaited(core.focusGroup(name));
                        }
                      },
              ),
              if (!group.isSelectable)
                f.note('${group.typeLabel} 组由订阅管理，不能手动切换。'),
              if (nodes.isEmpty)
                f.note(query.isEmpty ? '当前组没有节点' : '没有匹配的节点')
              else
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(ctx).height * .42,
                  ),
                  child: ListView.builder(
                    key: ValueKey((group.name, query)),
                    shrinkWrap: true,
                    primary: false,
                    itemCount: nodes.length,
                    itemBuilder: (ctx, i) {
                      final node = nodes[i];
                      final flag = NodeFlagInfo.fromNode(node);
                      final ms = snapshot.nodeDelays[node.name]?.numericValue;
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                        ),
                        selected: node.isSelected,
                        selectedTileColor: c.surfaceRaised,
                        leading: NodeFlag(info: flag),
                        title: EmojiText(
                          flag.displayName(node.name),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: node.type.isEmpty ? null : Text(node.type),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (ms != null) DelayBadge(latencyMs: ms),
                            if (node.isSelected)
                              Icon(Icons.check, size: 18, color: c.accent),
                          ],
                        ),
                        enabled: group.isSelectable,
                        onTap: () =>
                            Navigator.pop(ctx, (group.name, node.name)),
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    ],
  );
  if (result == null || !context.mounted) return;
  final (group, name) = result;
  final ok = await core.selectNode(groupName: group, proxyName: name);
  if (!ok && context.mounted) {
    feedback(
      core.backendState.groups.any(
            (g) => g.name == group && g.currentNode == name,
          )
          ? '已切换节点，出口尚未验证。'
          : '切换未完成，请检查连接。',
    );
  }
}

Future<void> editDelayUrl(
  BuildContext context,
  CoreSessionController core,
) async {
  final next = await openForm<String>(
    context,
    title: '测速地址',
    action: '保存',
    fields: (f) {
      final input = f.input('url', core.nodePrefs.delayTestUrl);
      return [
        f.field(
          'url',
          'HTTP 或 HTTPS 地址',
          keyboard: TextInputType.url,
          onChanged: (_) => f.change(() {}),
        ),
        f.choices(
          {
            for (final url in NodeManagementPrefs.presetTestUrls)
              url: Uri.parse(url).host,
          },
          input.text.trim(),
          (url) => input.text = url,
        ),
      ];
    },
    submit: (f) {
      final value = f.input('url').text.trim();
      if (!validWebUrl(value) || Uri.parse(value).userInfo.isNotEmpty) {
        throw const FormIssue('请填写不含凭据的 HTTP 或 HTTPS 地址。');
      }
      return value;
    },
  );
  if (next != null && context.mounted) {
    core.updateNodePreferences((p) => p.copyWith(delayTestUrl: next));
  }
}

class NodePolicyPanel extends StatelessWidget {
  const NodePolicyPanel({super.key, required this.core});
  final CoreSessionController core;

  @override
  Widget build(BuildContext context) {
    final p = core.nodePrefs;
    final c = MeridianColors.of(context);
    Widget toggle(String label, bool value, ValueChanged<bool> update) =>
        MergeSemantics(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label),
              const SizedBox(width: 8),
              MeridianSwitchMotion(
                control: Switch(value: value, onChanged: update),
              ),
            ],
          ),
        );
    Widget choice<T>(
      String title,
      T value,
      Map<T, String> options,
      ValueChanged<T> update,
    ) => PopupMenuButton<T>(
      tooltip: title,
      initialValue: value,
      onSelected: update,
      popUpAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: MeridianMotion.layout,
              reverseDuration: MeridianMotion.feedback,
              curve: MeridianMotion.curve,
            ),
      itemBuilder: (_) => [
        for (final e in options.entries)
          CheckedPopupMenuItem(
            value: e.key,
            checked: e.key == value,
            child: Text(e.value),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: TextStyle(color: c.inkMuted, fontSize: 13)),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                options[value] ?? '$value',
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Icon(Icons.expand_more, size: 18),
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 24,
          children: [
            toggle('自动选优', p.autoSelectBest, core.setAutoSelectBest),
            toggle('故障切换', p.autoFailover, core.setAutoFailover),
          ],
        ),
        Divider(height: 1, color: c.hairline),
        Wrap(
          spacing: 20,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            choice('切换节点时', p.connectionSwitchPolicy, {
              for (final v in ConnectionSwitchPolicy.values) v: v.label,
            }, core.setConnectionSwitchPolicy),
            choice(
              '超时',
              p.delayTimeoutMs,
              {
                for (final ms in {
                  ...[2000, 3000, 5000, 8000],
                  p.delayTimeoutMs,
                })
                  ms: '${ms / 1000} 秒'.replaceAll('.0 ', ' '),
              },
              (v) => core.updateNodePreferences(
                (cur) => cur.copyWith(delayTimeoutMs: v),
              ),
            ),
            choice(
              '并发上限',
              p.delayConcurrency,
              {
                for (final n in {
                  ...[4, 8, 12, 16],
                  p.delayConcurrency,
                })
                  n: '$n',
              },
              (v) => core.updateNodePreferences(
                (cur) => cur.copyWith(delayConcurrency: v),
              ),
            ),
            TextButton.icon(
              onPressed: () => editDelayUrl(context, core),
              icon: const Icon(Icons.link, size: 18),
              label: Text(
                '测速地址 · ${Uri.tryParse(p.delayTestUrl)?.host ?? "自定义"}',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
