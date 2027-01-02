import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/core_session_controller.dart';
import '../core/profile_manager.dart';
import 'config_write_contract.dart';
import '../core/subscription_models.dart';
import '../core/yaml_config_engine.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/home_controls.dart';
import '../widgets/yaml_editor_view.dart';
import 'subscriptions_list.dart' show profileDisplayName;

typedef ProfileYamlDraft = ({
  String base,
  String text,
  ConfigVersionToken version,
});

/// Unsaved text stays scoped to this manager and profile, in memory only.
final _draftStore = Expando<Map<String, ProfileYamlDraft>>();

Map<String, ProfileYamlDraft> profileYamlDrafts(ProfileManager manager) =>
    _draftStore[manager] ??= <String, ProfileYamlDraft>{};

class ProfileYamlEditor extends StatefulWidget {
  const ProfileYamlEditor({
    super.key,
    required this.profile,
    required this.manager,
    required this.session,
    required this.onBack,
    required this.onBackups,
    required this.onPreview,
    required this.onTool,
    this.initialDraft,
    this.onConsumed,
  });
  final SubscriptionProfile? profile;
  final ProfileManager manager;
  final CoreSessionController session;
  final VoidCallback onBack;
  final Future<void> Function() onBackups, onPreview;
  final ValueChanged<int> onTool;
  final ProfileYamlDraft? initialDraft;
  final VoidCallback? onConsumed;
  @override
  State<ProfileYamlEditor> createState() => _ProfileYamlEditorState();
}

class _ProfileYamlEditorState extends State<ProfileYamlEditor>
    with WidgetsBindingObserver {
  var _panel = GlobalKey<YamlEditorPanelState>();
  final _editor = YamlHighlightController();
  final _preview = RedactedYamlController();
  late final _id = widget.profile?.id ?? '';
  late final Map<String, ProfileYamlDraft> drafts = profileYamlDrafts(
    widget.manager,
  );
  late ConfigVersionToken _version;
  String _base = '', _message = '', _last = '';
  bool _visible = false,
      _reading = true,
      _failed = false,
      _stale = false,
      _saving = false,
      _checking = false,
      _opening = false;
  bool get _busy => _reading || _saving || _checking || _opening;
  bool get _dirty => _base != _editor.text;
  bool get _exists =>
      _id.isNotEmpty && widget.manager.getProfileById(_id) != null;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _editor.addListener(_edited);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _editor.removeListener(_edited);
    _editor.dispose();
    _preview.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _visible && mounted) _hide();
  }

  void _summarize() => _preview.load(_editor.text);

  void _hide() {
    FocusScope.of(context).unfocus();
    _summarize();
    setState(() {
      _visible = false;
      _panel = GlobalKey<YamlEditorPanelState>();
    });
  }

  void _edited() {
    if (_reading || _editor.text == _last) return;
    _last = _editor.text;
    if (_dirty) {
      drafts[_id] = (base: _base, version: _version, text: _last);
    } else {
      drafts.remove(_id);
    }
    if (mounted) setState(() => _message = '');
  }

  Future<void> _load({bool discard = false}) async {
    if (!_exists) return;
    final generation = ++_generation;
    if (!_reading) {
      setState(() {
        _reading = true;
        _visible = false;
      });
    }
    try {
      final document = await readProfileDocument(widget.manager, _id);
      final text = document.text;
      if (!mounted || generation != _generation || !_exists) return;
      if (discard) drafts.remove(_id);
      final pending = discard ? null : (drafts[_id] ?? widget.initialDraft);
      if (pending != null) drafts[_id] = pending;
      widget.onConsumed?.call();
      _version = pending?.version ?? document.version;
      _base = pending?.base ?? text;
      _editor.text = _last = pending?.text ?? text;
      _summarize();
      setState(() {
        _reading = false;
        _failed = false;
        _stale = text != _base || !sameVersion(_version, document.version);
        _message = pending == null ? '' : '已恢复此订阅的未保存草稿。';
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _reading = false;
          _failed = true;
        });
      }
    }
  }

  Future<void> _validate() async {
    if (_busy || !_exists || _failed) return;
    final text = _editor.text;
    setState(() {
      _checking = true;
      _message = '';
    });
    String result;
    try {
      final local = validateMihomoYaml(text);
      if (!local.isValid) {
        result = '本地校验发现 ${local.errorCount} 个问题，请检查原文。';
      } else if (!widget.session.backendState.coreRunning) {
        result = '本地校验通过。服务尚未启动，未进行内核校验。';
      } else {
        final error = await widget.session.backend.validateYamlContent(text);
        result = error == null || error.trim().isEmpty
            ? '内核校验通过，未保存更改。'
            : '内核未通过校验，请检查原文。';
      }
    } catch (_) {
      result = '校验未完成，请检查配置与服务状态。';
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      if (text == _editor.text) _message = result;
    });
  }

  Future<void> _save() async {
    if (_busy || !_exists || !_dirty || _stale || _failed) return;
    final text = _editor.text;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _message = '';
    });
    try {
      final disk = await widget.manager.captureConfigVersion(_id);
      if (!mounted || !_exists) return;
      if (!sameVersion(disk, _version)) {
        setState(() => _stale = true);
        return;
      }
      if (!validateMihomoYaml(text).isValid) {
        setState(() => _message = '请先修正原文中的错误。');
        return;
      }
      final manager = widget.manager;
      final result = await saveProtectedProfile(
        manager,
        _version,
        text,
        'pre-save',
      );
      final next = result.success
          ? await writtenVersion(manager, _version, text)
          : null;
      if (!mounted) {
        if (result.success && drafts[_id]?.text == text) drafts.remove(_id);
        return;
      }
      if (result.success) {
        if (next == null) {
          _stale = true;
          _message = '保存后配置已变化，请重新读取。';
          return;
        }
        _version = next;
        _base = text;
        if (!_dirty) {
          drafts.remove(_id);
        } else {
          drafts[_id] = (base: _base, version: _version, text: _editor.text);
        }
        _message = '已保存到本地，尚未应用。';
      } else {
        _stale = result.conflictDetected;
        _message = '${configOutcome(result)}草稿已保留。';
      }
    } catch (_) {
      if (mounted) _message = '未能保存，请检查配置。草稿已保留。';
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _reload() async {
    if (_busy || !_exists) return;
    if (_dirty) {
      final ok = await showMeridianModal<bool>(
        context: context,
        reducedMotion: MediaQuery.disableAnimationsOf(context),
        maxWidth: 395,
        builder: (ctx) => SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('放弃未保存的更改？', style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 10),
              const Text('重新读取本地文件后，当前草稿将被替换。'),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('重新读取'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      if (!mounted || ok != true) return;
    }
    await _load(discard: true);
  }

  Future<void> _open(bool preview) async {
    if (_busy || !_exists) return;
    if (_dirty || _stale) {
      setState(() => _message = '请先保存或放弃当前草稿。');
      return;
    }
    setState(() => _opening = true);
    try {
      if (preview) {
        await widget.onPreview();
      } else {
        await widget.onBackups();
        if (mounted && _exists) await _load();
      }
    } catch (_) {
      if (mounted) _message = '操作未完成，请稍后重试。';
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context), profile = widget.profile;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final valid = _exists && profile != null;
    final ready = valid && !_reading && !_failed;
    final canSave = ready && !_busy && _dirty && !_stale;
    final actions = PopupMenuButton<int>(
      enabled: valid && !_busy,
      tooltip: '编辑器操作',
      color: c.surface,
      icon: const Icon(Icons.more_horiz),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      popUpAnimationStyle: reduced
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: MeridianMotion.layout,
              reverseDuration: MeridianMotion.feedback,
              curve: MeridianMotion.curve,
            ),
      onSelected: (id) {
        switch (id) {
          case 0:
            _open(false);
          case 1:
            _open(true);
          case 2:
          case 3:
            widget.onTool(id);
          case 4:
            _reload();
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 0, child: Text('备份快照')),
        const PopupMenuItem(value: 1, child: Text('预览并应用')),
        const PopupMenuItem(value: 4, child: Text('重新读取')),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 2,
          enabled: widget.manager.activeProfileId == _id && !_dirty,
          child: const Text('节点与代理组编辑'),
        ),
        const PopupMenuItem(value: 3, child: Text('Sub-Store 工坊')),
      ],
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_saving) {
          if (_visible) {
            _hide();
          } else {
            widget.onBack();
          }
        }
      },
      child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            _panel.currentState?.openSearch(),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_visible) {
            _hide();
          } else if (!_busy) {
            widget.onBack();
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, box) {
            final narrow = box.maxWidth < 680;
            return ListView(
              padding: EdgeInsets.fromLTRB(
                narrow ? 16 : 32,
                narrow ? 8 : 20,
                narrow ? 16 : 32,
                24,
              ),
              children: [
                Row(
                  children: [
                    HomeAction(
                      '返回订阅',
                      Icons.arrow_back,
                      _saving ? null : widget.onBack,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        'YAML 编辑器',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.ink,
                          fontSize: narrow ? 18 : 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (ready) ...[
                      if (narrow)
                        HomeAction(
                          '校验配置',
                          Icons.verified_outlined,
                          _busy ? null : _validate,
                        )
                      else
                        TextButton.icon(
                          onPressed: _busy ? null : _validate,
                          icon: const Icon(Icons.verified_outlined, size: 18),
                          label: Text(_checking ? '校验中…' : '校验配置'),
                        ),
                      if (narrow)
                        HomeAction(
                          '保存',
                          Icons.save_outlined,
                          canSave ? _save : null,
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(85, 44),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(7),
                              ),
                            ),
                            onPressed: canSave ? _save : null,
                            icon: const Icon(Icons.save_outlined, size: 18),
                            label: Text(_saving ? '保存中…' : '保存'),
                          ),
                        ),
                      actions,
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                if (!valid)
                  const Center(child: Text('请先在订阅列表中选择要编辑的配置。'))
                else if (_reading)
                  const LinearProgressIndicator(minHeight: 2)
                else if (_failed)
                  Center(
                    child: TextButton(
                      onPressed: () => _load(),
                      child: const Text('文件读取失败，点击重试'),
                    ),
                  )
                else ...[
                  Row(
                    children: [
                      const SizedBox(width: 10),
                      Icon(
                        Icons.description_outlined,
                        size: 18,
                        color: c.inkMuted,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              profileDisplayName(profile),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                color: c.ink,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              _dirty
                                  ? '未保存 · 本次运行期间保留草稿'
                                  : _visible
                                  ? '原文可能包含凭据，请留意周围环境。'
                                  : '脱敏预览 · 只读',
                              style: TextStyle(
                                height: 1.5,
                                fontSize: 12,
                                color: _dirty ? c.warn : c.inkMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('yaml-reveal'),
                        onPressed: _saving
                            ? null
                            : () {
                                if (_visible) {
                                  _hide();
                                } else {
                                  setState(() {
                                    _visible = true;
                                    _panel = GlobalKey<YamlEditorPanelState>();
                                  });
                                }
                              },
                        child: Text(_visible ? '隐藏原文' : '显示并编辑'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Divider(),
                  if (_stale)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '本地文件已更改，已暂停保存。请先复制草稿，再重新读取。',
                            style: TextStyle(color: c.warn, fontSize: 13),
                          ),
                        ),
                        TextButton(
                          onPressed: _reload,
                          child: const Text('重新读取'),
                        ),
                      ],
                    ),
                  MeridianReveal(
                    open: _message.isNotEmpty,
                    builder: () => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          _message,
                          style: TextStyle(color: c.inkBody, fontSize: 13),
                        ),
                      ),
                    ),
                  ),
                  AbsorbPointer(
                    absorbing: _saving,
                    child: MeridianPanelMotion(
                      view: _visible,
                      child: YamlEditorPanel(
                        key: _panel,
                        controller: _visible ? _editor : _preview,
                        readOnly: !_visible,
                        linkedHeight: (box.maxHeight - 222)
                            .clamp(250.0, 1200.0)
                            .toDouble(),
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
      ),
    );
  }
}
