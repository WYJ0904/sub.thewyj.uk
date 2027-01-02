part of 'visual_profile_editor.dart';

class _Fields extends StatefulWidget {
  const _Fields({
    required this.group,
    required this.existing,
    required this.nodes,
    required this.groups,
    required this.manager,
    required this.id,
  });
  final bool group;
  final _Entry? existing;
  final List<_Entry> nodes, groups;
  final ProfileManager manager;
  final String id;
  @override
  State<_Fields> createState() => _FieldsState();
}

class _FieldsState extends State<_Fields> {
  final fields = <String, TextEditingController>{};
  final definitions = <String, _Entry?>{};
  late final original = widget.existing ?? <String, dynamic>{};
  late final members = <String>[
    if (original['proxies'] is List)
      for (final m in original['proxies']) m.toString(),
    if (widget.group && widget.existing == null) 'DIRECT',
  ];
  late final candidates = <String>{
    ...members,
    'DIRECT',
    'REJECT',
    ...definitions.keys,
    for (final g in widget.groups)
      if (g['name'] != null && g['name'] != original['name'])
        g['name'].toString(),
  }.toList();
  late bool udp = original['udp'] == true || widget.existing == null;
  late String type = (original['type'] ?? (widget.group ? 'select' : 'ss'))
      .toString();
  String error = '';
  @override
  void initState() {
    super.initState();
    for (final p in widget.nodes) {
      final name = p['name']?.toString() ?? '';
      if (name.isNotEmpty) {
        definitions[name] = definitions.containsKey(name) ? null : p;
      }
    }
    for (final key in [
      'name',
      'type',
      'server',
      'port',
      'password',
      'uuid',
      'cipher',
      'url',
      'interval',
      'filter',
    ]) {
      final fallback = key == 'type'
          ? type
          : key == 'port' && widget.existing == null
          ? '443'
          : '';
      final text = original[key]?.toString() ?? fallback;
      fields[key] = key == 'name'
          ? FlagNameController(text: text)
          : TextEditingController(text: text);
    }
  }

  final _revealedFields = <String>{};

  @override
  void dispose() {
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  String value(String key) => fields[key]!.text.trim();
  bool uuidType(String protocol) =>
      const {'vmess', 'vless', 'tuic'}.contains(protocol);
  void commit() {
    void fail(String message) => setState(() => error = message);
    final next = _Entry.from(original);
    final name = value('name');
    if (name.isEmpty) return fail('请填写名称。');
    if (name != original['name'] &&
        [
          ...widget.nodes,
          ...widget.groups,
        ].any((entry) => entry['name'] == name)) {
      return fail('名称已存在，请换一个名称。');
    }
    next['name'] = name;
    void optional(String key, {bool secret = false}) {
      final text = secret ? fields[key]!.text : value(key);
      if (text == (original[key]?.toString() ?? '')) return;
      if (text.isEmpty) {
        next.remove(key);
      } else {
        next[key] = text;
      }
    }

    if (widget.group) {
      next['type'] = type;
      if (original.containsKey('proxies') ||
          members.isNotEmpty ||
          widget.existing == null) {
        next['proxies'] = List<String>.of(members);
      }
      if (type != 'select') {
        optional('url');
        final interval = value('interval');
        if (interval.isEmpty) {
          next.remove('interval');
        } else {
          final number = int.tryParse(interval);
          if (number == null || number <= 0) return fail('间隔应为正整数。');
          next['interval'] = number;
        }
      }
      optional('filter');
    } else {
      final protocol = value('type').toLowerCase();
      if (protocol.isEmpty || value('server').isEmpty) {
        return fail('请填写协议和服务器地址。');
      }
      final port = int.tryParse(value('port'));
      if (port == null || port < 1 || port > 65535) {
        return fail('端口应在 1 到 65535 之间。');
      }
      next['type'] = protocol;
      next['server'] = value('server');
      next['port'] = port;
      if (widget.existing == null || original.containsKey('udp') || udp) {
        next['udp'] = udp;
      }
      if (uuidType(protocol) || original.containsKey('uuid')) {
        optional('uuid', secret: true);
      }
      if (!uuidType(protocol) ||
          protocol == 'tuic' ||
          original.containsKey('password')) {
        optional('password', secret: true);
      }
      optional('cipher');
    }
    Navigator.pop(context, next);
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final group = widget.group;
    final title =
        '${widget.existing == null ? "新增" : "编辑"}${group ? "代理组" : "节点"}';
    final muted = TextStyle(color: c.inkMuted, fontSize: 13, height: 1.5);
    Widget field(
      String key,
      String label, {
      bool secret = false,
      bool number = false,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        key: ValueKey('draft-$key'),
        controller: fields[key],
        obscureText: secret && !_revealedFields.contains(key),
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        autocorrect: false,
        keyboardType: number
            ? TextInputType.number
            : secret
            ? TextInputType.visiblePassword
            : TextInputType.text,
        onChanged: (v) {
          if (key == 'type' || error.isNotEmpty) {
            setState(() {
              if (key == 'type') type = v.trim().toLowerCase();
              error = '';
            });
          }
        },
        style: TextStyle(color: c.ink, fontSize: 14),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: muted,
          filled: true,
          fillColor: c.surfaceSubtle,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 13,
            vertical: 12,
          ),
          suffixIcon: secret
              ? IconButton(
                  tooltip: _revealedFields.contains(key) ? '隐藏' : '显示',
                  onPressed: () => setState(() {
                    if (!_revealedFields.add(key)) {
                      _revealedFields.remove(key);
                    }
                  }),
                  icon: Icon(
                    _revealedFields.contains(key)
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 18,
                  ),
                )
              : null,
          border: OutlineInputBorder(
            borderSide: BorderSide.none,
            borderRadius: BorderRadius.circular(6),
          ),
        ),
      ),
    );
    Widget form() => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        field('name', group ? '组名称' : '节点名称'),
        if (group) ...[
          PopupMenuButton<String>(
            tooltip: '组类型',
            color: c.surface,
            position: PopupMenuPosition.under,
            popUpAnimationStyle: MediaQuery.disableAnimationsOf(context)
                ? AnimationStyle.noAnimation
                : const AnimationStyle(
                    duration: MeridianMotion.layout,
                    reverseDuration: MeridianMotion.feedback,
                    curve: MeridianMotion.curve,
                  ),
            onSelected: (v) => setState(() => type = v),
            itemBuilder: (_) => [
              for (final v in _types.entries)
                CheckedPopupMenuItem(
                  value: v.key,
                  checked: v.key == type,
                  child: Text(v.value),
                ),
            ],
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  const Expanded(child: Text('组类型')),
                  Text(_types[type] ?? type),
                  const SizedBox(width: 8),
                  const Icon(Icons.unfold_more, size: 17),
                ],
              ),
            ),
          ),
          if (type != 'select') ...[
            field('url', '测速 URL'),
            field('interval', '间隔（秒）', number: true),
          ],
          field('filter', '成员筛选正则（可选）'),
          Text('选择成员  ·  已选 ${members.length} 项', style: muted),
          const SizedBox(height: 6),
        ] else ...[
          field('type', '协议类型'),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: field('server', '服务器地址')),
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 96, maxWidth: 130),
                child: field('port', '端口', number: true),
              ),
            ],
          ),
          if (uuidType(type) || original.containsKey('uuid'))
            field('uuid', 'UUID', secret: true),
          if (!uuidType(type) ||
              type == 'tuic' ||
              original.containsKey('password'))
            field('password', '密码', secret: true),
          field('cipher', '加密方式（可选）'),
          AccessRow(
            label: '启用 UDP',
            icon: Icons.swap_vert,
            value: udp,
            onTap: () => setState(() => udp = !udp),
          ),
        ],
      ],
    );
    Widget member(int i) {
      final name = candidates[i],
          proxy = definitions[name],
          selected = members.contains(name);
      final style = TextStyle(fontSize: 14, color: selected ? c.accent : c.ink);
      return Semantics(
        checked: selected,
        child: InkWell(
          key: ValueKey('member-$i'),
          onTap: () => setState(() {
            if (selected) {
              members.remove(name);
            } else {
              members.add(name);
            }
          }),
          child: AnimatedContainer(
            duration: MeridianMotion.duration(context),
            curve: MeridianMotion.curve,
            constraints: const BoxConstraints(minHeight: 46),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              color: selected ? c.accentSoft : Colors.transparent,
            ),
            child: Row(
              children: [
                Expanded(
                  child: proxy == null
                      ? EmojiText(
                          name,
                          style: style,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        )
                      : ListenableBuilder(
                          listenable: widget.manager.nodeExitStore,
                          builder: (_, _) => NodeFlagLabel(
                            name: name,
                            info: subscriptionFlag(
                              widget.manager,
                              widget.id,
                              proxy,
                            ),
                            style: style,
                            width: 17,
                          ),
                        ),
                ),
                if (selected) Icon(Icons.check, size: 17, color: c.accent),
              ],
            ),
          ),
        ),
      );
    }

    return Material(
      color: Colors.transparent,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 10, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                HomeAction('关闭', Icons.close, () => Navigator.pop(context)),
              ],
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: !group,
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
              itemCount: group ? candidates.length + 1 : 1,
              itemBuilder: (ctx, i) => i == 0 ? form() : member(i - 1),
            ),
          ),
          if (error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(error, style: muted.copyWith(color: c.danger)),
            ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 18, 12),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: commit,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(92, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ),
                  child: const Text('更新草稿'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
