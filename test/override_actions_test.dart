import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/subscription_models.dart';
import 'package:thewyj_ui_prototype/core/yaml_config_engine.dart';
import 'package:thewyj_ui_prototype/screens/override_actions.dart';

import 'aux_host.dart';

ConfigOverrideEntry _script(String text) => ConfigOverrideEntry(
  id: 'id',
  name: 'test',
  type: ConfigOverrideType.jsScript,
  scope: ConfigOverrideScope.global,
  content: text,
  sha256: sha256Hex(text),
);

class _Profiles extends ProfileManager {
  _Profiles() : super(storageDir: 'unused', enableAutoUpdateTimer: false);
  ConfigOverrideEntry entry = _script(
    'function main(config){ return config; }',
  );
  int calls = 0;
  @override
  List<ConfigOverrideEntry> get overrides => [entry];
  @override
  Future<ScriptTrustResult> setScriptTrustVerified(
    String overrideId, {
    required bool trusted,
    String? expectedSha256,
  }) async {
    calls++;
    expect(expectedSha256, entry.sha256);
    entry = entry.copyWith(trustedSha256: trusted ? entry.sha256 : '');
    return ScriptTrustResult(
      success: true,
      overrideId: overrideId,
      trusted: trusted,
      actualSha256: entry.sha256,
      expectedSha256: entry.sha256,
      trustedSha256: entry.trustedSha256,
    );
  }

  @override
  Future<void> updateOverride(ConfigOverrideEntry updated) async {
    entry = updated;
    calls++;
  }
}

void main() {
  testWidgets('55 · risk block, audit, explicit trust and revocation', (
    t,
  ) async {
    final pm = _Profiles()..entry = _script('fetch("https://example.invalid")');
    await launch(t, (ctx) => auditScript(ctx, pm, pm.entry, 'test'));
    expect(
      t
          .widget<FilledButton>(find.byKey(const ValueKey('form-submit')))
          .onPressed,
      isNull,
    );
    await press(t, '取消');
    pm.entry = _script('function main(config){ return config; }');
    await press(t, '打开');
    await press(t, '信任此版本');
    expect(pm.calls, 0);
    await press(t, '查看脚本源码');
    await press(t, '信任此版本');
    expect(pm.entry.isTrusted, isTrue);
    await press(t, '打开');
    await press(t, '撤销信任');
    expect(pm.entry.isTrusted, isFalse);
    expect(pm.calls, 2);
  });
  testWidgets('55 · recheck identity at confirmation', (t) async {
    final pm = _Profiles();
    await launch(
      t,
      (ctx) => auditScript(ctx, pm, pm.entry, 'test'),
      wide: true,
    );
    await press(t, '查看脚本源码');
    pm.entry = _script('changed');
    await press(t, '信任此版本');
    expect(find.textContaining('覆写已变化'), findsOneWidget);
    expect(pm.calls, 0);
  });
  testWidgets('56 · invalid YAML and missing profile preserve draft', (
    t,
  ) async {
    final pm = _Profiles();
    pm.entry = pm.entry.copyWith(
      content: 'mode: rule',
      type: ConfigOverrideType.yamlMerge,
    );
    await launch(t, (ctx) => editOverride(ctx, pm, pm.entry.type, pm.entry));
    await t.enterText(field('content'), '[]');
    await press(t, '保存');
    expect(find.textContaining('有效的 YAML'), findsOneWidget);
    await t.enterText(field('content'), 'mode: direct');
    await press(t, '指定订阅');
    await press(t, '保存');
    expect(pm.calls, 0);
    await press(t, '全局');
    await press(t, '保存');
    expect(pm.calls, 1);
    expect(pm.entry.content, 'mode: direct');
  });
  testWidgets('57 · logs hide tokens and addresses', (t) async {
    final row = _Profiles().entry.copyWith(
      lastExecLog: 'token=private-value\\n192.0.2.24'.replaceAll(r'\n', '\n'),
    );
    await launch(t, (ctx) => executionLog(ctx, row, 'test', maskIp: true));
    final text = t.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(text, isNot(contains('private-value')));
    expect(text, isNot(contains('192.0.2.24')));
    await press(t, '关闭');
  });
}
