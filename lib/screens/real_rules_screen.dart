import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../widgets/common_ui.dart';
import '../widgets/ui_slice.dart';
import 'geo_resources.dart';
import '../core/profile_manager.dart';
import '../core/subscription_models.dart';
import '../core/yaml_config_engine.dart';
import '../models/app_state.dart';
import '../theme/meridian_theme.dart';
import 'aux_form.dart';
import 'config_preview.dart';
import 'rule_actions.dart';
import 'config_write_contract.dart';
import 'rules_list.dart';
import 'rule_sets_view.dart';


/// Task 09 真实「规则管理、规则提供器与 GeoX 资源」页面。
class RealRulesScreen extends StatefulWidget {
  const RealRulesScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
    this.openGeo = false,
  });

  final PrototypeState state;
  final bool isDesktopLayout;
  final bool openGeo;

  @override
  State<RealRulesScreen> createState() => _RealRulesScreenState();
}

class _RealRulesScreenState extends State<RealRulesScreen> {
  late int _tab = widget.openGeo ? 2 : 0; // 0: 规则列表, 1: 规则提供器, 2: GeoX 资源
  bool _dirty = false;
  bool _saving = false;
  String? _loadingId;
  String? _failedId;
  String _source = '';
  ConfigVersionToken? _version;
  int _request=0;
  int _geoOrigin=0;
  List<RuleDraftEntry> _draftRules = [];
  List<RuleProviderDraft> _draftProviders = [];
  String _loadedProfileId = '';

  ProfileManager get pm => widget.state.profileManager!;

  @override
  void initState() {
    super.initState();
    unawaited(_syncFromActiveProfile());
  }

  void _flash(String msg) {
    if (!mounted) return;
    widget.state.notifyMockAction(msg);
  }

  Future<void> _syncFromActiveProfile({bool keepDraft = false}) async {
    final active = pm.activeProfile;
    if (active == null) return;
    final request = ++_request;
    _loadingId = active.id;
    _failedId = null;
    try {
      final doc = await readProfileDocument(pm, active.id);
      final yaml = doc.text;
      if (!mounted || request != _request) return;
      if (pm.activeProfile?.id != active.id) {
        setState(() => _loadingId = null);
        return;
      }
      final rules = LosslessYamlConfigEditor.readRules(yaml, origin: 'base');
      final providers = LosslessYamlConfigEditor.readRuleProviders(yaml);
      setState(() {
        if (!keepDraft || !_dirty || active.id != _loadedProfileId) {
          _draftRules = List.of(rules);
          _dirty = false;
        }
        _loadedProfileId = active.id;
        _version = doc.version;
        _source = yaml;
        _draftProviders = providers;
        _loadingId = null;
      });
    } catch (_) {
      if (mounted && request == _request) {
        setState(() {
          _failedId = active.id;
          _loadingId = null;
        });
      }
    }
  }

  List<String> _availableTargets() {
    final core = widget.state.coreSession;
    final targets = <String>{'DIRECT', 'REJECT', 'REJECT-DROP', 'PASS'};
    if (core != null) {
      for (final g in core.backendState.groups) {
        targets.add(g.name);
      }
    }
    if (pm.activeProfile != null && _draftRules.isNotEmpty) {
      for (final r in _draftRules) {
        if (r.target.trim().isNotEmpty) targets.add(r.target.trim());
      }
    }
    return targets.toList();
  }

  @override
  Widget build(BuildContext context) {
    final core = widget.state.coreSession!;
    if(_tab==2){
      return MeridianPanelMotion(view:_tab,child:UiSlice(
        listenable:core,
        select:()=> (core.backendState.contractVersion,core.backendState.coreRunning),
        builder:(context,_)=>core.backendState.contractVersion!=1
            ?const Center(child:Text('当前服务版本与规则页不兼容，请更新 Meridian。'))
            :GeoResources(manager:pm,running:core.backendState.coreRunning,
              back:()=>setState(()=>_tab=_geoOrigin),
              navigate:(tab)=>setState(()=>_tab=tab)),
      ));
    }
    return MeridianPanelMotion(
      view: _tab,
      child: UiSlice(
        listenable: Listenable.merge([core, pm]),
        select: () {
          final snap = core.backendState;
          return (
            pm.activeProfile?.id,
            pm.activeProfile?.name,
            snap.contractVersion,
            snap.coreRunning,
            snap.rulesState.configRevision,
            snap.rulesState.items.length,
            snap.rulesState.uniqueConnectionCount,
            snap.rulesState.statsAvailable,
            snap.providersState,
            snap.profileApplyState,
          );
        },
        builder: (context, _) {

        final profile = pm.activeProfile;
        if (profile != null &&
            profile.id != _loadedProfileId &&
            profile.id != _loadingId &&
            profile.id != _failedId) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _loadingId != profile.id) {
              unawaited(_syncFromActiveProfile());
            }
          });
        }
        final snapshot = core.backendState;
        final running = snapshot.coreRunning;
        if (snapshot.contractVersion != 1) {
          return const Center(child: Text('当前服务版本与规则页不兼容，请更新 Meridian。'));
        }
        if (_tab == 0) {
          final ready =
              profile != null &&
              profile.id == _loadedProfileId &&
              _loadingId == null &&
              _failedId != profile.id;
          final runtime = profile == null && running;
          final entries = ready ? _draftRules : <RuleDraftEntry>[];
          return RulesList(
            key: ValueKey(profile?.id ?? 'runtime'),
            rules: entries,
            stats: snapshot.rulesState,
            maskIp: core.maskIp,
            profile: profile,
            applyState: snapshot.profileApplyState,
            runtime: runtime,
            running: running,
            loading: !ready && profile != null && _failedId != profile.id,
            failed: profile != null && _failedId == profile.id,
            dirty: ready && _dirty,
            saving: _saving,
            reload: () {
              setState(() {
                _failedId = null;
              });
              unawaited(_syncFromActiveProfile());
            },
            add: () => _showRuleEditorDialog(context, null),
            save: _saveRulesWithPreview,
            edit: (i) => _showRuleEditorDialog(context, i),
            target: (i) => _showTargetPicker(context, i, _draftRules[i]),
            change: (i, action) => _changeRule(i, action),
            resources: (tab) {
              setState(() => _tab = tab);
              if (tab == 2) _geoOrigin=0;
            },
          );
        }
        if (_tab == 1) {
          final ready =
              profile != null &&
              profile.id == _loadedProfileId &&
              _loadingId == null &&
              _failedId != profile.id;
          return RuleSetsView(
            key: ValueKey(profile?.id),
            profile: profile,
            defined: ready ? _draftProviders : const [],
            live: snapshot.providersState,
            apply: snapshot.profileApplyState,
            running: running,
            loading: !ready && profile != null && _failedId != profile.id,
            failed: profile != null && _failedId == profile.id,
            back: () => setState(() => _tab = 0),
            geo: () {
              setState(() => _tab = 2);
              _geoOrigin=1;
            },
            add: () => _showProviderEditorDialog(context, null),
            edit: (i) => _showProviderEditorDialog(context, i),
            delete: _deleteProvider,
            update: core.updateProviderById,
            reload: () {
              setState(() => _failedId = null);
              unawaited(_syncFromActiveProfile(keepDraft: true));
            },
            refresh: core.refreshProviders,
          );
        }
        return const SizedBox.shrink();
      },
    ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tab 0: Rules List
  // ---------------------------------------------------------------------------

  void _changeRule(int index, RuleAction action) {
    if (_saving ||
        pm.activeProfile?.id != _loadedProfileId ||
        index < 0 ||
        index >= _draftRules.length) {
      return;
    }
    final row = _draftRules[index];
    final removed = action == RuleAction.delete ? row : null;
    setState(() {
      _dirty = true;
      switch (action) {
        case RuleAction.toggle:
          _draftRules[index] = row.copyWith(enabled: !row.enabled);
        case RuleAction.up:
        case RuleAction.down:
          final next = index + (action == RuleAction.up ? -1 : 1);
          if (next >= 0 && next < _draftRules.length) {
            _draftRules.insert(next, _draftRules.removeAt(index));
          }
        case RuleAction.delete:
          _draftRules.removeAt(index);
      }
    });
    if (removed != null && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('已从草稿删除：${removed.type},${removed.payload}'),
            action: SnackBarAction(
              label: '撤销',
              onPressed: () {
                if (!mounted ||
                    _saving ||
                    pm.activeProfile?.id != _loadedProfileId) {
                  return;
                }
                setState(() {
                  final pos = index.clamp(0, _draftRules.length);
                  _draftRules.insert(pos, removed);
                  _dirty = true;
                });
              },
            ),
          ),
        );
    }
  }

  // ---------------------------------------------------------------------------
  // Dialogs
  // ---------------------------------------------------------------------------

  Future<void> _showTargetPicker(
    BuildContext context,
    int origIdx,
    RuleDraftEntry r,
  ) async {
    final id = _loadedProfileId;
    final target = await chooseRuleTarget(context, _availableTargets(), r.target);
    if (target == null || target == r.target || !mounted || _saving ||
        id != _loadedProfileId || id != pm.activeProfileId ||
        origIdx >= _draftRules.length || !identical(_draftRules[origIdx], r)) {
      return;
    }
    setState(() {
      _dirty = true;
      _draftRules[origIdx] = r.copyWith(target: target);
    });
  }

  Future<void> _showRuleEditorDialog(BuildContext context, int? origIdx) async {
    final id = _loadedProfileId;
    final existing = origIdx == null ? null : _draftRules[origIdx];
    final edit = await editRule(context, _availableTargets(), existing);
    if (edit == null || !mounted || _saving ||
        id != _loadedProfileId || id != pm.activeProfileId) {
      return;
    }
    if (origIdx != null && (origIdx >= _draftRules.length ||
        !identical(_draftRules[origIdx], existing))) {
      return;
    }
    setState(() {
      _dirty = true;
      if (origIdx == null) {
        _draftRules.insert(edit.prepend ? 0 : _draftRules.length, edit.entry);
      } else {
        _draftRules[origIdx] = edit.entry;
      }
    });
  }

  Future<void> _saveRulesWithPreview() async {
    final active = pm.activeProfile;
    final version = _version;
    if (active == null ||
        _saving ||
        _loadedProfileId != active.id ||
        version == null ||
        version.profileId != active.id) {
      return;
    }
    setState(() => _saving = true);
    try {
      final oldYaml = await pm.readProfileYaml(active.id, bypassCache: true);
      if (!mounted || pm.activeProfile?.id != active.id) return;
      if (oldYaml != _source) {
        _flash('配置已在其他位置更新。请先核对原配置，草稿尚未保存。');
        return;
      }
      final lines = [
        for (final r in _draftRules)
          r.enabled ? r.toClashRuleLine() : '#${r.toClashRuleLine()}',
      ];
      final nextYaml = LosslessYamlConfigEditor.replaceRules(oldYaml, lines);
      final diff = computeConfigDiff(oldYaml, nextYaml);
      if (!mounted) return;
      final approved = await previewChanges(
        context,
        title: '规则变更预览',
        action: '确认保存并备份',
        before: oldYaml,
        after: nextYaml,
        diff: diff,
        confirm: () async => true,
      );

      if (approved != true || !mounted || pm.activeProfile?.id != active.id) {
        return;
      }
      final latest = await pm.readProfileYaml(active.id, bypassCache: true);
      if (!mounted || pm.activeProfile?.id != active.id) return;
      if (latest != oldYaml) {
        _flash('配置已有变化，未覆盖原文件。');
        return;
      }
      final result = await saveProtectedProfile(
        pm,
        version,
        nextYaml,
        'pre-rule-save',
      );
      final written = result.success
          ? await writtenVersion(pm, version, nextYaml)
          : null;
      if (!mounted || pm.activeProfile?.id != active.id) return;
      if (result.success) {
        setState(() {
          _version = written;
          _source = nextYaml;
          _dirty = false;
        });
        if (written == null) {
          await _syncFromActiveProfile();
        }
        _flash(written == null ? '保存后配置已变化，请重新核对。' : '已备份并保存规则，运行中的配置未自动切换。');
      } else {
        _flash(configOutcome(result));
      }
    } catch (_) {
      _flash('规则未能保存，草稿已保留。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _showProviderEditorDialog(BuildContext context, int? idx) async {
    final id = _loadedProfileId;
    final source = _source;
    final version = _version;
    if (version == null || version.profileId != id) return;
    final saved = await editRuleProvider(
      context,
      idx == null ? null : _draftProviders[idx],
      _draftProviders.map((p) => p.name).toSet(),
      (draft) async {
        final raw = await pm.readProfileYaml(id, bypassCache: true);
        if (!mounted ||
            pm.activeProfileId != id ||
            _loadedProfileId != id ||
            raw != source ||
            _source != source) {
          throw const FormIssue('配置已有变化，未覆盖原文件。');
        }
        final result = await saveProtectedProfile(
          pm,
          version,
          LosslessYamlConfigEditor.upsertRuleProvider(raw, draft),
          'pre-provider-save',
        );
        if (!result.success) throw FormIssue(configOutcome(result));
      },
    );
    if (saved != true || !mounted || pm.activeProfileId != id) return;
    await _syncFromActiveProfile(keepDraft: true);
    _flash('规则集已保存到配置。');
  }

  Future<void> _deleteProvider(String name) async {
    final active = pm.activeProfile;
    final version = _version;
    if (active == null ||
        active.id != _loadedProfileId ||
        version == null ||
        version.profileId != active.id) {
      return;
    }
    final accepted = await showMeridianModal<bool>(
      context: context,
      maxWidth: 420,
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('删除规则集？', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 10),
            Text('将从所选配置移除「$name」。引用该规则集的规则需要另行检查。'),
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: MeridianColors.of(ctx).danger,
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('删除'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (accepted != true || !mounted || pm.activeProfile?.id != active.id) {
      return;
    }
    try {
      final raw = await pm.readProfileYaml(active.id, bypassCache: true);
      if (!mounted || pm.activeProfile?.id != active.id || raw != _source) {
        _flash('配置已有变化，未删除规则集。');
        return;
      }
      final nextYaml = LosslessYamlConfigEditor.deleteRuleProvider(raw, name);
      final result = await saveProtectedProfile(
        pm,
        version,
        nextYaml,
        'pre-provider-del',
      );
      if (!mounted) return;
      if (result.success) {
        await _syncFromActiveProfile(keepDraft: true);
      }
      _flash(result.success ? '已从配置删除规则集。' : configOutcome(result));
    } catch (_) {
      _flash('未能删除规则集，请检查配置。');
    }
  }
}
