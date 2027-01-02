import 'package:material_ui/material_ui.dart';

import '../core/subscription_models.dart';
import '../theme/meridian_theme.dart';
import 'aux_form.dart';

Future<String?> chooseRuleTarget(
  BuildContext context,
  List<String> targets,
  String selected,
) {
  var query = '';
  return openForm<String>(
    context,
    title: '选择规则策略',
    fields: (f) {
      final visible = targets
          .where((t) => t.toLowerCase().contains(query))
          .toList();
      return [
        f.field(
          'search',
          '搜索策略',
          onChanged: (v) => f.change(() => query = v.trim().toLowerCase()),
        ),
        if (visible.isEmpty)
          f.note('没有匹配的策略')
        else
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(f.context).height * .5,
            ),
            child: ListView.builder(
              shrinkWrap: true,
              primary: false,
              itemCount: visible.length,
              itemBuilder: (ctx, i) {
                final value = visible[i];
                return ListTile(
                  selected: value == selected,
                  selectedTileColor: MeridianColors.of(ctx).surfaceRaised,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6),
                  ),
                  title: Text(value),
                  trailing: value == selected
                      ? const Icon(Icons.check, size: 18)
                      : null,
                  onTap: () => Navigator.pop(ctx, value),
                );
              },
            ),
          ),
      ];
    },
  );
}

typedef RuleEdit = ({RuleDraftEntry entry, bool prepend});

Future<RuleEdit?> editRule(
  BuildContext context,
  List<String> targets,
  RuleDraftEntry? current,
) {
  final original =
      current ??
      const RuleDraftEntry(
        type: 'DOMAIN-SUFFIX',
        payload: '',
        target: 'DIRECT',
      );
  var type = original.type;
  var noResolve = original.noResolve;
  var prepend = true;
  return openForm<RuleEdit>(
    context,
    title: current == null ? '新增规则' : '编辑规则',
    action: '更新草稿',
    fields: (f) => [
      DropdownButtonFormField<String>(
        initialValue: type,
        isExpanded: true,
        decoration: const InputDecoration(labelText: '规则类型'),
        items: [
          for (final item in {...RuleDraftEntry.supportedTypes, type})
            DropdownMenuItem(
              value: item,
              child: Text(item, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (v) => f.change(() => type = v ?? type),
      ),
      if (type != 'MATCH')
        f.field('payload', switch (type) {
          'RULE-SET' => '规则集名称',
          'IP-CIDR' || 'IP-CIDR6' || 'SRC-IP-CIDR' => '地址段（CIDR）',
          'DST-PORT' || 'SRC-PORT' => '端口',
          _ => '匹配值',
        }, initial: original.payload),
      f.field(
        'target',
        '目标策略',
        initial: original.target,
        suffix: IconButton(
          tooltip: '选择策略',
          icon: const Icon(Icons.expand_more),
          onPressed: () async {
            final result = await chooseRuleTarget(
              f.context,
              targets,
              f.input('target').text,
            );
            if (result != null && f.mounted) {
              f.change(() => f.input('target').text = result);
            }
          },
        ),
      ),
      if (type != 'MATCH')
        MergeSemantics(
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => f.change(() => noResolve = !noResolve),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  const Expanded(child: Text('跳过 DNS 解析')),
                  MeridianSwitchMotion(
                    control: Switch(
                      value: noResolve,
                      onChanged: (v) => f.change(() => noResolve = v),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      if (current == null)
        MergeSemantics(
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => f.change(() => prepend = !prepend),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  const Expanded(child: Text('插入列表顶部')),
                  MeridianSwitchMotion(
                    control: Switch(
                      value: prepend,
                      onChanged: (v) => f.change(() => prepend = v),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
    ],
    submit: (f) {
      final payload = type == 'MATCH' ? '' : f.input('payload').text.trim();
      final target = f.input('target').text.trim();
      if (type != 'MATCH' && payload.isEmpty) throw const FormIssue('请输入匹配值。');
      if (target.isEmpty) throw const FormIssue('请输入或选择目标策略。');
      if ([payload, target].any((s) => s.contains(RegExp(r'[,\r\n]')))) {
        throw const FormIssue('匹配值和策略不能包含英文逗号或换行。');
      }
      return (
        entry: original.copyWith(
          type: type,
          payload: payload,
          target: target,
          noResolve: type != 'MATCH' && noResolve,
        ),
        prepend: prepend,
      );
    },
  );
}

Future<bool?> editRuleProvider(
  BuildContext context,
  RuleProviderDraft? current,
  Set<String> names,
  Future<void> Function(RuleProviderDraft draft) save,
) {
  final original = current ?? const RuleProviderDraft(name: '');
  var type = original.type;
  var behavior = original.behavior;
  var format = original.format;
  Widget option(FormBody f, String label, Widget choices) => LayoutBuilder(
    builder: (ctx, box) {
      if (box.maxWidth < 420 || MediaQuery.textScalerOf(ctx).scale(14) > 16) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [f.note(label), const SizedBox(height: 4), choices],
        );
      }
      return Row(
        children: [
          SizedBox(width: 90, child: f.note(label)),
          Expanded(child: choices),
        ],
      );
    },
  );
  return openForm<bool>(
    context,
    title: current == null ? '新增规则集' : '编辑规则集',
    action: '保存',
    fields: (f) => [
      f.field(
        'name',
        '规则集名称',
        initial: original.name,
        enabled: current == null,
      ),
      option(
        f,
        '来源',
        f.choices(
          const {'http': '远程', 'file': '本地文件', 'inline': '内联'},
          type,
          (v) => type = v,
        ),
      ),
      option(
        f,
        '匹配方式',
        f.choices(
          const {'domain': '域名', 'ipcidr': 'IP 地址段', 'classical': '完整规则'},
          behavior,
          (v) => behavior = v,
        ),
      ),
      if (type != 'inline') ...[
        option(
          f,
          '文件格式',
          f.choices(
            const {'yaml': 'YAML', 'text': '文本', 'mrs': 'MRS'},
            format,
            (v) => format = v,
          ),
        ),
      ],
      if (type == 'http') ...[
        f.field(
          'url',
          '下载地址',
          initial: original.url,
          secret: true,
          keyboard: TextInputType.url,
        ),
        f.field(
          'interval',
          '更新间隔（秒）',
          initial: '${original.interval}',
          keyboard: TextInputType.number,
        ),
      ],
      if (type == 'inline')
        f.field(
          'payload',
          '每行一项',
          lines: 8,
          initial: original.payload.join('\n'),
          code: true,
        )
      else
        f.field(
          'path',
          type == 'http' ? '缓存路径（可选）' : '本地文件路径',
          initial: original.path,
        ),
    ],
    submit: (f) async {
      final name = f.input('name').text.trim();
      if (name.isEmpty || name.contains(',')) {
        throw const FormIssue('请输入不含英文逗号的规则集名称。');
      }
      if (current == null && names.contains(name)) {
        throw const FormIssue('已有同名规则集。');
      }
      final url = f.input('url', original.url).text.trim();
      final interval = int.tryParse(
        f.input('interval', '${original.interval}').text.trim(),
      );
      final path = f.input('path', original.path).text.trim();
      final payload = f
          .input('payload', original.payload.join('\n'))
          .text
          .split('\n')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (type == 'http' && !validWebUrl(url)) {
        throw const FormIssue('请输入有效的下载地址。');
      }
      if (type == 'http' && (interval == null || interval <= 0)) {
        throw const FormIssue('更新间隔须为正整数。');
      }
      if (type == 'file' && path.isEmpty) throw const FormIssue('请填写文件路径。');
      if (type == 'inline' && payload.isEmpty) {
        throw const FormIssue('请至少填写一条规则。');
      }
      if (type != 'inline' && format == 'mrs' && behavior == 'classical') {
        throw const FormIssue('MRS 仅支持域名或 IP 地址段。');
      }
      await save(
        RuleProviderDraft(
          name: name,
          type: type,
          behavior: behavior,
          format: type == 'inline' && original.type != 'inline'
              ? 'yaml'
              : format,
          url: url,
          path: path,
          interval: interval ?? original.interval,
          payload: payload,
          extraFields: original.extraFields,
        ),
      );
      return true;
    },
  );
}
