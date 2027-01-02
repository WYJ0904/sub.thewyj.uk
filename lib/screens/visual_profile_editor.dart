import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/context_help.dart';
import '../core/profile_manager.dart';
import 'config_write_contract.dart';
import '../core/share_link_codec.dart';
import '../core/subscription_models.dart';
import '../core/yaml_config_engine.dart';
import '../emoji/emoji.dart';
import '../emoji/flag_name_controller.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/home_controls.dart';
import '../widgets/node_flag.dart';
import '../widgets/qr_code_widget.dart';
import 'profile_yaml_editor.dart';
import 'subscriptions_list.dart' show profileDisplayName;

part 'visual_profile_fields.dart';

typedef _Entry = Map<String, dynamic>;
const _types = {
  'select': '手动选择',
  'url-test': '自动测速',
  'fallback': '故障转移',
  'load-balance': '负载均衡',
};

class VisualProfileEditor extends StatefulWidget {
  const VisualProfileEditor({
    super.key,
    required this.manager,
    required this.profile,
    required this.back,
    required this.yaml,
    required this.workshop,
  });
  final ProfileManager manager;
  final SubscriptionProfile? profile;
  final VoidCallback back, yaml, workshop;
  @override
  State<VisualProfileEditor> createState() => _VisualProfileEditorState();
}

class _VisualProfileEditorState extends State<VisualProfileEditor> {
  bool groups = false, loading = true, failed = false, stale = false;
  late ConfigVersionToken version;
  String base = '', text = '', notice = '';
  List<_Entry> nodes = const [], sets = const [];
  late final id = widget.profile?.id ?? '';
  bool get valid =>
      mounted &&
      widget.manager.activeProfileId == id &&
      widget.manager.getProfileById(id) != null;
  bool get dirty => base != text;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (id.isEmpty) return;
    try {
      final document = await readProfileDocument(widget.manager, id);
      final file = document.text;
      if (!valid) return;
      final draft = profileYamlDrafts(widget.manager)[id];
      base = draft?.base ?? file;
      version = draft?.version ?? document.version;
      stale = base != file || !sameVersion(version, document.version);
      populate(draft?.text ?? file);
      setState(() {
        loading = false;
        failed = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          loading = false;
          failed = true;
        });
      }
    }
  }

  void populate(String value) {
    final parsed = validateMihomoYaml(value).parsedMap;
    if (parsed == null) throw const FormatException();
    List<_Entry> section(String key) {
      if (!parsed.containsKey(key)) return const [];
      final list = parsed[key];
      if (list is! List || list.any((item) => item is! Map)) {
        throw const FormatException();
      }
      return [for (final item in list) Map<String, dynamic>.from(item)];
    }

    final nextNodes = section('proxies'), nextSets = section('proxy-groups');
    nodes = nextNodes;
    sets = nextSets;
    text = value;
  }

  void update(bool group, int? index, _Entry? entry) {
    if (!valid || stale) return;
    final next = List<_Entry>.of(group ? sets : nodes);
    if (entry == null) {
      next.removeAt(index!);
    } else if (index == null) {
      next.add(entry);
    } else {
      next[index] = entry;
    }
    try {
      final nextText = group
          ? LosslessYamlConfigEditor.replaceProxyGroups(text, next)
          : LosslessYamlConfigEditor.replaceProxies(text, next);
      populate(nextText);
      final drafts = profileYamlDrafts(widget.manager);
      if (dirty) {
        drafts[id] = (base: base, text: text, version: version);
      } else {
        drafts.remove(id);
      }
      setState(() => notice = '');
    } catch (_) {
      setState(() => notice = '未能更新草稿，请在 YAML 编辑器中核对原文。');
    }
  }

  Future<void> edit(bool group, [int? index]) async {
    final current = index == null ? null : (group ? sets : nodes)[index];
    final value = await showMeridianModal<_Entry>(
      context: context,
      maxWidth: 520,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => AnimatedPadding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        duration: MeridianMotion.duration(ctx),
        curve: MeridianMotion.curve,
        child: _Fields(
          group: group,
          existing: current,
          nodes: nodes,
          groups: sets,
          manager: widget.manager,
          id: id,
        ),
      ),
    );
    if (value != null && valid) update(group, index, value);
  }

  Future<void> remove(bool group, int index) async {
    final item = (group ? sets : nodes)[index];
    final ok = await showMeridianModal<bool>(
      context: context,
      maxWidth: 440,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              group ? '从草稿移除代理组？' : '从草稿移除节点？',
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            EmojiText('“${item["name"]}” 的引用不会自动删除。保存前请核对代理组与规则。'),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: MeridianColors.of(ctx).danger,
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('确认移除'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (ok == true && valid) update(group, index, null);
  }

  void share(_Entry item) {
    try {
      final link = ShareLinkCodec.encodeProxy(item);
      if (link.isNotEmpty) {
        showQrShareDialog(
          context,
          title: '节点分享 · ${item["name"]}',
          data: link,
          sensitive: true,
        );
        return;
      }
    } catch (_) {}
    setState(() => notice = '此节点暂不支持导出分享二维码。');
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context), profile = widget.profile;
    final muted = TextStyle(fontSize: 13, height: 1.5, color: c.inkMuted);
    final title = TextStyle(
      fontSize: 15,
      color: c.ink,
      fontWeight: FontWeight.w500,
    );
    final reduce = MediaQuery.disableAnimationsOf(context);
    final motion = reduce
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: MeridianMotion.layout,
            reverseDuration: MeridianMotion.feedback,
            curve: MeridianMotion.curve,
          );
    Widget list(bool group) {
      final items = group ? sets : nodes;
      if (items.isEmpty) {
        return Center(child: Text(group ? '暂无代理组' : '此配置没有本地节点', style: muted));
      }
      return ListView.builder(
        key: PageStorageKey('visual-$id-$group'),
        primary: false,
        itemCount: items.length,
        itemBuilder: (ctx, i) {
          final e = items[i];
          final name = e['name']?.toString() ?? '未命名';
          final type = e['type']?.toString() ?? '';
          final members = e['proxies'] is List
              ? (e['proxies'] as List).length
              : 0;
          final providers = e['use'] is List ? (e['use'] as List).length : 0;
          return Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('visual-${group ? "group" : "node"}-$i'),
              borderRadius: BorderRadius.circular(6),
              onTap: () => edit(group, i),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(5, 10, 0, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (group)
                            EmojiText(
                              name,
                              style: title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            )
                          else
                            ListenableBuilder(
                              listenable: widget.manager.nodeExitStore,
                              builder: (_, _) => NodeFlagLabel(
                                name: name,
                                info: subscriptionFlag(widget.manager, id, e),
                                style: title,
                              ),
                            ),
                          const SizedBox(height: 3),
                          Padding(
                            padding: EdgeInsets.only(left: group ? 0 : 28),
                            child: Text(
                              group
                                  ? [
                                      if (type.isNotEmpty) _types[type] ?? type,
                                      '$members 个成员',
                                      if (providers > 0) '$providers 个提供器',
                                    ].join('  ·  ')
                                  : [
                                      type.toUpperCase(),
                                      if (e['port'] != null) '端口 ${e["port"]}',
                                    ].where((s) => s.isNotEmpty).join('  ·  '),
                              style: muted,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    PopupMenuButton<String>(
                      key: ValueKey('visual-menu-$group-$i'),
                      tooltip: group ? '代理组操作' : '节点操作',
                      icon: const Icon(Icons.more_horiz, size: 20),
                      color: c.surface,
                      popUpAnimationStyle: motion,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      onSelected: (v) {
                        switch (v) {
                          case 'edit':
                            edit(group, i);
                          case 'share':
                            share(e);
                          case 'delete':
                            remove(group, i);
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: 'edit', child: Text('编辑')),
                        if (!group)
                          const PopupMenuItem(
                            value: 'share',
                            child: Text('导出分享二维码'),
                          ),
                        PopupMenuItem(
                          value: 'delete',
                          child: Text('移除', style: TextStyle(color: c.danger)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    }

    String heading(bool group) =>
        group ? '代理组  ${sets.length}' : '节点  ${nodes.length}';
    Widget add(bool group) =>
        HomeAction(group ? '新增代理组' : '新增节点', Icons.add, () => edit(group));
    Widget panel(bool group) => Column(
      children: [
        Row(
          children: [
            Expanded(child: Text(heading(group), style: title)),
            add(group),
          ],
        ),
        const Divider(height: 1),
        Expanded(child: list(group)),
      ],
    );
    Widget compact() => Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 4,
                runSpacing: 2,
                children: [
                  for (final tab in [false, true])
                    Semantics(
                      button: true,
                      selected: groups == tab,
                      child: InkWell(
                        key: ValueKey('visual-tab-$tab'),
                        onTap: () => setState(() => groups = tab),
                        child: AnimatedContainer(
                          duration: MeridianMotion.duration(context),
                          curve: MeridianMotion.curve,
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 6,
                          ),
                          constraints: const BoxConstraints(minHeight: 46),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                width: 2,
                                color: groups == tab
                                    ? c.accent
                                    : Colors.transparent,
                              ),
                            ),
                          ),
                          child: Text(
                            heading(tab),
                            style: title.copyWith(
                              color: groups == tab ? c.ink : c.inkMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            add(groups),
          ],
        ),
        const Divider(height: 1),
        Expanded(
          child: MeridianPanelMotion(view: groups, child: list(groups)),
        ),
      ],
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) widget.back();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): widget.back,
        },
        child: Focus(
          autofocus: true,
          child: LayoutBuilder(
            builder: (ctx, box) {
              final wide = box.maxWidth >= 740;
              return Padding(
                padding: EdgeInsets.fromLTRB(
                  wide ? 32 : 16,
                  wide ? 20 : 8,
                  wide ? 32 : 16,
                  8,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        HomeAction('返回', Icons.arrow_back, widget.back),
                        const SizedBox(width: 4),
                        Expanded(
                          child: HelpLabel(
                            '节点与代理组',
                            '编辑只修改草稿，不会切换连接。请在 YAML 中核对并保存。',
                            style: TextStyle(
                              fontSize: wide ? 20 : 18,
                              fontWeight: FontWeight.w600,
                              color: c.ink,
                            ),
                          ),
                        ),
                        if (profile != null)
                          TextButton(
                            onPressed: widget.yaml,
                            child: Text(wide ? '核对 YAML' : 'YAML'),
                          ),
                        PopupMenuButton<int>(
                          tooltip: '更多操作',
                          icon: const Icon(Icons.more_horiz),
                          color: c.surface,
                          popUpAnimationStyle: motion,
                          onSelected: (v) =>
                              v == 0 ? widget.workshop() : widget.back(),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 0,
                              child: Text('Sub-Store 工坊'),
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (profile != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: EmojiText(
                          [
                            profileDisplayName(profile),
                            if (stale)
                              '原配置已更新，请在 YAML 中核对草稿'
                            else if (dirty)
                              '草稿未保存，请在 YAML 中核对并保存',
                          ].join('  ·  '),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: muted.copyWith(
                            color: dirty || stale ? c.warn : c.inkMuted,
                          ),
                        ),
                      ),
                    if (notice.isNotEmpty)
                      Semantics(
                        liveRegion: true,
                        child: Text(notice, style: muted),
                      ),
                    Expanded(
                      child: profile == null
                          ? Center(child: Text('请先导入或选择一个配置', style: muted))
                          : loading
                          ? const Center(child: CircularProgressIndicator())
                          : failed
                          ? Center(
                              child: TextButton(
                                onPressed: () {
                                  setState(() => loading = true);
                                  load();
                                },
                                child: const Text('无法读取节点与代理组，请核对 YAML 或重试'),
                              ),
                            )
                          : stale
                          ? Center(
                              child: TextButton(
                                onPressed: widget.yaml,
                                child: const Text('打开 YAML 草稿'),
                              ),
                            )
                          : wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(flex: 11, child: panel(false)),
                                const VerticalDivider(width: 36),
                                Expanded(flex: 9, child: panel(true)),
                              ],
                            )
                          : compact(),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
