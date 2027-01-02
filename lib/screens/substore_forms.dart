part of 'substore_workshop.dart';

enum _Mode { create, source, step, remote }

class _Choice<T> extends StatelessWidget {
  const _Choice({
    required this.title,
    required this.value,
    required this.values,
    required this.onChanged,
    this.help,
  });
  final String title;
  final String? help;
  final T value;
  final Map<T, String> values;
  final ValueChanged<T>? onChanged;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final popup = PopupMenuButton<T>(
      key: ValueKey('choice-$title'),
      tooltip: help == null ? title : '',
      enabled: onChanged != null && values.isNotEmpty,
      position: PopupMenuPosition.under,
      popUpAnimationStyle: _motion(context),
      color: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      onSelected: onChanged,
      itemBuilder: (_) => [
        for (final item in values.entries)
          CheckedPopupMenuItem<T>(
            value: item.key,
            checked: item.key == value,
            child: Text(
              item.value,
              overflow: TextOverflow.ellipsis,
              maxLines: 2,
            ),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 49),
        child: Row(
          children: [
            if (help == null)
              Expanded(
                flex: 2,
                child: Text(
                  title,
                  style: TextStyle(color: c.ink, fontSize: 14),
                ),
              ),
            Expanded(
              flex: 3,
              child: Text(
                values[value] ?? '暂无可用订阅',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(color: c.inkBody, fontSize: 14),
              ),
            ),
            const SizedBox(width: 10),
            Icon(Icons.unfold_more, size: 17, color: c.inkMuted),
          ],
        ),
      ),
    );
    if (help == null) return popup;
    // Sibling controls keep menu hover, focus and taps off the info target.
    return Row(
      children: [
        Flexible(
          flex: 2,
          fit: FlexFit.tight,
          child: Align(
            alignment: Alignment.centerLeft,
            child: HelpLabel(
              title,
              help!,
              style: TextStyle(color: c.ink, fontSize: 14),
              helpKey: ValueKey('help-$title'),
            ),
          ),
        ),
        Expanded(flex: 3, child: popup),
      ],
    );
  }
}

class _WorkshopForm extends StatefulWidget {
  const _WorkshopForm({required this.manager, required this.mode});
  final ProfileManager manager;
  final _Mode mode;
  @override
  State<_WorkshopForm> createState() => _WorkshopFormState();
}

class _WorkshopFormState extends State<_WorkshopForm> {
  late final pm = widget.manager;
  late final mode = widget.mode;
  final p1Ctrl = TextEditingController(), p2Ctrl = TextEditingController();
  late String profileId = pm.profiles.firstOrNull?.id ?? '';
  var kind = SubStoreSourceKind.profile;
  var selectedType = SubStoreOperatorType.filterUseless;
  bool exclude = false;
  late bool enabled = pm.remoteSubStore.enabled;
  bool _showSecret = false;
  bool _tokenEdited = false;
  String error = '';
  @override
  void initState() {
    super.initState();
    if (mode == _Mode.remote) {
      p1Ctrl.text = pm.remoteSubStore.baseUrl;
      p2Ctrl.text = pm.remoteSubStore.apiToken;
    }
    if (mode == _Mode.source && pm.profiles.isNotEmpty) {
      p1Ctrl.text = profileDisplayName(pm.profiles.first);
    }
  }

  @override
  void dispose() {
    p1Ctrl.dispose();
    p2Ctrl.dispose();
    super.dispose();
  }

  void accept() {
    void invalid(String detail) => setState(() => error = detail);
    final text = p1Ctrl.text.trim();
    switch (mode) {
      case _Mode.create:
        if (text.isEmpty) {
          return invalid('请填写组合名称。');
        }
        Navigator.pop(context, text);
      case _Mode.remote:
        final uri = Uri.tryParse(text);
        final isLoopback = uri != null &&
            const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host);
        if (enabled &&
            (uri == null ||
                uri.host.isEmpty ||
                (uri.scheme != 'https' &&
                    !(uri.scheme == 'http' && isLoopback)))) {
          return invalid('远端服务需使用 HTTPS 地址（仅本机回环地址允许 HTTP）。');
        }
        Navigator.pop(
          context,
          pm.remoteSubStore.copyWith(
            enabled: enabled,
            baseUrl: text,
            apiToken: _tokenEdited
                ? p2Ctrl.text.trim()
                : pm.remoteSubStore.apiToken,
          ),
        );
      case _Mode.source:
        if (kind == SubStoreSourceKind.profile &&
            pm.getProfileById(profileId) == null) {
          return invalid('请选择已导入的订阅。');
        }
        if (kind != SubStoreSourceKind.profile && p2Ctrl.text.trim().isEmpty) {
          return invalid('请填写来源内容。');
        }
        Navigator.pop(
          context,
          SubStoreSource(
            id: 'src_${DateTime.now().microsecondsSinceEpoch}',
            label: text.isEmpty ? kind.label : text,
            kind: kind,
            profileId: kind == SubStoreSourceKind.profile ? profileId : '',
            localPath: kind == SubStoreSourceKind.localFile
                ? p2Ctrl.text.trim()
                : '',
            inlineText: kind == SubStoreSourceKind.inlineText
                ? p2Ctrl.text
                : '',
          ),
        );
      case _Mode.step:
        final params = <String, dynamic>{};
        switch (selectedType) {
          case SubStoreOperatorType.filterKeyword:
            params['keywords'] = p1Ctrl.text.trim();
            params['exclude'] = exclude;
          case SubStoreOperatorType.filterRegex:
            params['pattern'] = p1Ctrl.text.trim();
            params['exclude'] = exclude;
          case SubStoreOperatorType.filterRegion:
            params['regions'] = p1Ctrl.text.trim();
            params['exclude'] = exclude;
          case SubStoreOperatorType.filterProtocol:
            params['protocols'] = p1Ctrl.text.trim();
            params['exclude'] = exclude;
          case SubStoreOperatorType.renameRegex:
            params['pattern'] = p1Ctrl.text;
            params['replacement'] = p2Ctrl.text;
          case SubStoreOperatorType.renameDelete:
            params['pattern'] = p1Ctrl.text;
          case SubStoreOperatorType.renamePrefixSuffix:
            params['prefix'] = p1Ctrl.text;
            params['suffix'] = p2Ctrl.text;
          case SubStoreOperatorType.renameTemplate:
            params['template'] = p1Ctrl.text.trim();
          case SubStoreOperatorType.sort:
            params['mode'] = p1Ctrl.text.trim();
          case SubStoreOperatorType.setProperty:
            final v = p2Ctrl.text.trim();
            params['key'] = p1Ctrl.text.trim();
            params['value'] = v == 'true' ? true : (v == 'false' ? false : v);
          case SubStoreOperatorType.script:
            params['script'] = p1Ctrl.text;
            params['trustedSha256'] = ''; // Never auto-trusted!
          case SubStoreOperatorType.filterUseless:
          case SubStoreOperatorType.dedup:
          case SubStoreOperatorType.renameFlag:
            break;
        }
        final op = SubStoreOperatorConfig(
          id: 'op_${DateTime.now().microsecondsSinceEpoch}',
          type: selectedType,
          params: params,
        );

        Navigator.pop(context, op);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final muted = TextStyle(fontSize: 13, height: 1.5, color: c.inkMuted);
    Widget field(
      TextEditingController ctl,
      String label, {
      bool secret = false,
      int lines = 1,
    }) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: TextField(
        controller: ctl,
        key: ValueKey(label),
        maxLines: lines,
        obscureText: secret && !_showSecret,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        onChanged: secret ? (_) => _tokenEdited = true : null,
        style: TextStyle(fontSize: 14, color: c.ink),
        decoration: InputDecoration(
          labelText: label,
          filled: true,
          fillColor: c.surfaceSubtle,
          suffixIcon: secret
              ? IconButton(
                  tooltip: _showSecret ? '隐藏' : '显示',
                  onPressed: () => setState(() => _showSecret = !_showSecret),
                  icon: Icon(
                    _showSecret
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 18,
                  ),
                )
              : null,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(7),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
    final filters = {
      SubStoreOperatorType.filterKeyword: '关键词（逗号分隔）',
      SubStoreOperatorType.filterRegex: '正则表达式',
      SubStoreOperatorType.filterRegion: '国家或地区代码（如 HK,JP）',
      SubStoreOperatorType.filterProtocol: '协议（逗号分隔）',
    };
    final title = switch (mode) {
      _Mode.create => '新建组合',
      _Mode.remote => '远端 API 设置',
      _Mode.source => '添加来源',
      _Mode.step => '添加步骤',
    };
    return Material(
      color: Colors.transparent,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (mode == _Mode.create && pm.profiles.isNotEmpty)
              HelpLabel(
                title,
                '新组合会以第一份订阅作为初始来源，可随时调整。',
                style: Theme.of(context).textTheme.titleLarge!,
              )
            else
              Text(title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 14),
            if (mode == _Mode.create) ...[field(p1Ctrl, '组合名称')],
            if (mode == _Mode.source) ...[
              _Choice(
                title: '来源类型',
                value: kind,
                values: {for (final k in SubStoreSourceKind.values) k: k.label},
                onChanged: (k) => setState(() {
                  kind = k;
                  error = '';
                  p2Ctrl.clear();
                  p1Ctrl.text =
                      k == SubStoreSourceKind.profile && pm.profiles.isNotEmpty
                      ? profileDisplayName(pm.profiles.first)
                      : '';
                }),
              ),
              if (kind == SubStoreSourceKind.profile)
                _Choice(
                  title: '选择订阅',
                  value: profileId,
                  values: {
                    for (final p in pm.profiles) p.id: profileDisplayName(p),
                  },
                  onChanged: (id) => setState(() {
                    profileId = id;
                    p1Ctrl.text = profileDisplayName(pm.getProfileById(id)!);
                    error = '';
                  }),
                ),
              field(p1Ctrl, '来源别名'),
              if (kind != SubStoreSourceKind.profile)
                field(
                  p2Ctrl,
                  kind == SubStoreSourceKind.localFile
                      ? '本地文件路径'
                      : '粘贴 YAML、Base64 或分享链接',
                  lines: 4,
                ),
              if (kind == SubStoreSourceKind.inlineText)
                Text(
                  pm.workshopPersistenceState.osProtectionAvailable
                      ? '粘贴内容可能包含订阅凭据，需由系统加密保存。'
                      : '系统安全存储不可用，无法保存敏感内容。',
                  style: muted,
                ),
            ],
            if (mode == _Mode.step) ...[
              _Choice(
                title: '处理方式',
                help: '启用的步骤从上到下依次执行。可在步骤菜单里调整顺序。',
                value: selectedType,
                values: {
                  for (final op in SubStoreOperatorType.values) op: op.label,
                },
                onChanged: (op) => setState(() {
                  selectedType = op;
                  error = '';
                  exclude = false;
                  p2Ctrl.clear();
                  p1Ctrl.text = switch (op) {
                    SubStoreOperatorType.renameTemplate =>
                      '{flag} {region} {index:2} {name}',
                    SubStoreOperatorType.setProperty => 'udp',
                    SubStoreOperatorType.script =>
                      'function operator(proxies) {\n  return proxies;\n}',
                    SubStoreOperatorType.sort => 'regionOrder',
                    _ => '',
                  };
                  if (op == SubStoreOperatorType.setProperty) {
                    p2Ctrl.text = 'true';
                  }
                }),
              ),
              if (filters.containsKey(selectedType)) ...[
                field(p1Ctrl, filters[selectedType]!),
                AccessRow(
                  label: '排除匹配项',
                  icon: Icons.filter_alt_outlined,
                  value: exclude,
                  onTap: () => setState(() => exclude = !exclude),
                ),
              ] else if (selectedType == SubStoreOperatorType.renameRegex) ...[
                field(p1Ctrl, '查找正则'),
                field(p2Ctrl, '替换为'),
              ] else if (selectedType == SubStoreOperatorType.renameDelete)
                field(p1Ctrl, '要删除的正则')
              else if (selectedType ==
                  SubStoreOperatorType.renamePrefixSuffix) ...[
                field(p1Ctrl, '前缀'),
                field(p2Ctrl, '后缀'),
              ] else if (selectedType == SubStoreOperatorType.renameTemplate)
                field(p1Ctrl, '命名模板')
              else if (selectedType == SubStoreOperatorType.setProperty) ...[
                field(p1Ctrl, '字段名'),
                field(p2Ctrl, '值（true、false 或文本）'),
              ] else if (selectedType == SubStoreOperatorType.script) ...[
                field(p1Ctrl, '脚本', lines: 5),
                Text('新脚本默认不受信任，添加不会授权执行。', style: muted),
              ] else if (selectedType == SubStoreOperatorType.sort)
                _Choice(
                  title: '排序方式',
                  value: p1Ctrl.text,
                  values: const {
                    'nameAsc': '名称升序',
                    'nameDesc': '名称降序',
                    'regionOrder': '按地区',
                    'protocol': '按协议',
                    'reverse': '反转顺序',
                  },
                  onChanged: (v) => setState(() => p1Ctrl.text = v),
                ),
            ],
            if (mode == _Mode.remote) ...[
              AccessRow(
                label: '启用远端 API',
                icon: Icons.cloud_outlined,
                value: enabled,
                onTap: () => setState(() => enabled = !enabled),
              ),
              field(p1Ctrl, '服务地址'),
              field(p2Ctrl, 'API Token（可选）', secret: true),
              Text(
                pm.workshopPersistenceState.remoteSubStore.secretProtection ==
                        SecretProtectionStatus.protected
                    ? '已保存的令牌由系统保护。清空后保存将移除令牌。'
                    : pm.workshopPersistenceState.osProtectionAvailable
                    ? '保存不会测试连接。令牌仅在系统保护可用时保存。'
                    : '系统安全存储不可用，无法保存令牌。',
                style: muted,
              ),
            ],
            if (error.isNotEmpty)
              Text(error, style: muted.copyWith(color: c.danger)),
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                FilledButton(
                  key: const ValueKey('workshop-accept'),
                  onPressed: accept,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(84, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ),
                  child: Text(
                    mode == _Mode.create
                        ? '创建'
                        : mode == _Mode.remote
                        ? '保存'
                        : '添加',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
