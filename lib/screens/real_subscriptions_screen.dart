import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/backend_state.dart';
import 'subscription_actions.dart';
import '../core/profile_manager.dart';
import '../core/subscription_models.dart';
import '../models/app_state.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/qr_code_widget.dart';
import 'config_preview.dart';
import 'subscriptions_list.dart';
import 'subscription_details.dart';
import 'profile_yaml_editor.dart';
import 'visual_profile_editor.dart';
import 'substore_workshop.dart';

/// Task 09 真实「订阅与配置 + YAML 编辑器 + 可视化节点/组 + Sub-Store 工坊」页面。
///
/// 零模拟订阅、零硬编码 URL（不含 `sub.thewyj.uk`）、不读取 Clash Party 私人配置。
class RealSubscriptionsScreen extends StatefulWidget {
  const RealSubscriptionsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
    this.openWorkshop = false,
  });

  final PrototypeState state;
  final bool isDesktopLayout;
  final bool openWorkshop;

  @override
  State<RealSubscriptionsScreen> createState() =>
      _RealSubscriptionsScreenState();
}

class _RealSubscriptionsScreenState extends State<RealSubscriptionsScreen> {
  late int _tab = widget.openWorkshop ? 3 : 0; // 0: 订阅列表, 1: YAML 编辑与备份, 2: 节点与组可视化, 3: Sub-Store 工坊
  int _visualOrigin = 0;
  String _editorId = '';
  bool _busy = false;

  String? _recipeId;
  ProfileManager get pm => widget.state.profileManager!;

  void _flash(String msg) {
    if (!mounted) return;
    widget.state.notifyMockAction(msg);
  }

  @override
  Widget build(BuildContext context) {
    return MeridianPanelMotion(view: _tab, child: ListenableBuilder(
      listenable: pm,
      builder: (context, _) {
        if (_tab == 0) return _profiles();
        if (_tab == 2) {
          final id = pm.activeProfileId;
          return VisualProfileEditor(
            key: ValueKey(id), manager: pm, profile: pm.activeProfile,
            back: () => setState(() => _tab = _visualOrigin),
            yaml: () => setState(() { _editorId = id; _tab = 1; }),
            workshop: () => setState(() => _tab = 3),
          );
        }
        if (_tab == 1) {
          final profile=pm.getProfileById(_editorId);
          return ProfileYamlEditor(
            key: ValueKey(_editorId),
            profile:profile,manager:pm,session:widget.state.coreSession!,
            onBack:()=>setState(()=>_tab=0),
            onBackups:()=>_showBackupsDialog(context,profile!),
            onPreview:()=>_previewAndApplyCompiled(context,profile!),
            onTool:(tab){
              if (tab == 2) _visualOrigin = 1;
              setState(()=>_tab=tab);
            },
          );
        }
        return SubStoreWorkshop(
          manager: pm, selected: _recipeId, onSelect: (id) => _recipeId = id,
          onOpen: (tab) => setState(() {
            if(tab == 1) _editorId = pm.activeProfileId;
            if(tab == 2) _visualOrigin = 3;
            _tab = tab;
          }),
        );
      },
    ));
  }

  // Tab 0: Subscriptions List
  // ---------------------------------------------------------------------------

  String? _pendingProfile;

  Widget _profiles() {
    final session = widget.state.coreSession;
    return ListenableBuilder(
      listenable: session ?? pm,
      builder: (context, _) {
        final snapshot = session?.backendState;
        if (snapshot != null && snapshot.contractVersion != 1) {
          return const Center(child: Text('当前服务版本与订阅页不兼容，请更新 Meridian。'));
        }
        final apply =
            snapshot?.profileApplyState ??
            BackendProfileApplyState(selectedProfileId: pm.activeProfileId);
        return SubscriptionsList(
          profiles: pm.profiles,
          applyState: apply,
          running: snapshot?.coreRunning ?? false,
          updating: pm.updatingIds,
          pending: _pendingProfile,
          busy: _busy,
          onImport: () => _showImportDialog(context),
          onUpdateAll: _updateAllRemote,
          onAction: _profileAction,
          onTool: (tab) {
            setState((){
              if(tab==1)_editorId=pm.activeProfileId;
              if(tab==2)_visualOrigin=0;
              _tab=tab;
            });
          },
          recipeCount: pm.recipes.length,
          profilesLoadFailed: pm.profilesLoadFailed,
          onRetryLoadIndex: () async {
            final ok = await pm.retryLoadProfilesIndex();
            _flash(
              ok
                  ? '已恢复订阅索引。'
                  : '索引仍无法读取，原始文件已保持写保护未覆盖，请从备份恢复 profiles.json。',
            );
          },
          simple: widget.state.isSimpleMode,
        );
      },
    );
  }

  Future<void> _profileAction(
    ProfileAction action,
    SubscriptionProfile p,
  ) async {
    if (_busy || pm.getProfileById(p.id) == null) return;
    setState(() {
      _busy = true;
      _pendingProfile = action == ProfileAction.edit ? null : p.id;
    });
    try {
      switch (action) {
        case ProfileAction.retryApply:
          final session = widget.state.coreSession;
          if (session == null) return;
          final before = session.backendState;
          if (before.profileApplyState.status == ProfileApplyStatus.applying) {
            return;
          }
          await pm.setActiveProfile(p.id, applyToCore: true);
          if (!mounted || pm.activeProfileId != p.id) return;
          if (!before.coreRunning && !session.backendState.coreRunning) {
            await session.startCore();
          }
        case ProfileAction.yaml:
          setState((){
            _editorId=p.id;
            _tab=1;
          });
        case ProfileAction.activate:
          await pm.setActiveProfile(p.id);
          if (!mounted || pm.activeProfileId != p.id) return;
        case ProfileAction.update:
          final result = await pm.updateSubscription(p.id);
          if (!mounted) return;
          final latest = pm.getProfileById(p.id);
          final downloaded =
              result.success ||
              (latest != null &&
                  latest.lastUpdateSucceeded &&
                  latest.updatedAt != p.updatedAt);
          final apply =
              widget.state.coreSession?.backendState.profileApplyState;
          final failed =
              apply?.selectedProfileId == p.id &&
              apply?.lastAttemptProfileId == p.id &&
              apply?.status == ProfileApplyStatus.failed;
          _flash(
            !downloaded
                ? '未能更新，请检查来源。'
                : failed
                ? '更新已保存，但应用失败。'
                : p.isRemote
                ? '订阅已下载并保存'
                : '本地配置已重新加载',
          );
        case ProfileAction.apply:
          await _previewAndApplyCompiled(context, p);
        case ProfileAction.edit:
          await _showEditMetadataDialog(context, p);
        case ProfileAction.copy:
          final copy = await pm.duplicateProfile(p.id);
          if (mounted) _flash(copy == null ? '未能复制配置。' : '已创建配置副本');
        case ProfileAction.qr:
          showQrShareDialog(
            context,
            title: '订阅二维码 · ${profileDisplayName(p)}',
            data: p.url,
            sensitive: true,
          );
        case ProfileAction.backups:
          await _showBackupsDialog(context, p);
        case ProfileAction.delete:
          await _confirmDeleteProfile(context, p);
      }
    } catch (_) {
      if (mounted) _flash('操作未完成，请检查订阅或配置。');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _pendingProfile = null;
        });
      }
    }
  }

  // ---------------------------------------------------------------------------
  Future<void> _updateAllRemote() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final results = await pm.updateAllRemoteSubscriptions();
      if (!mounted) return;
      final ok = results.values.where((v) => v).length;
      _flash('订阅更新任务完成，返回成功 $ok / ${results.length}。实际生效状态见列表。');
    } catch (_) {
      if (mounted) _flash('部分订阅未能更新，请检查订阅来源。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _previewAndApplyCompiled(
    BuildContext context,
    SubscriptionProfile profile,
  ) => previewCompiled(context, pm, profile, _flash);

  Future<void> _showImportDialog(BuildContext context) async {
    final created = await importSubscription(context, pm);
    if (created != null) {
      _flash('已导入「${profileDisplayName(created)}」 · ${created.proxyCount} 节点 · ${created.ruleCount} 规则');
    }
  }

  Future<void> _showEditMetadataDialog(
    BuildContext context,
    SubscriptionProfile profile,
  ) async {
    final saved = await showSubscriptionDetails(context, pm, profile);
    if (saved == true && mounted) _flash('已保存订阅设置');
  }

  Future<void> _confirmDeleteProfile(
    BuildContext context,
    SubscriptionProfile profile,
  ) async {
    final name = profileDisplayName(profile);
    await showMeridianModal<void>(
      context: context,
      maxWidth: 420,
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('删除订阅', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 10),
            Text('确定删除「$name」？（已创建的备份快照仍保留在本地）'),
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                MeridianButton(
                  label: '取消',
                  compact: true,
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
                MeridianButton(
                  label: '删除',
                  danger: true,
                  compact: true,
                  onPressed: () async {
                    await pm.deleteProfile(profile.id);
                    if (ctx.mounted) Navigator.of(ctx).pop();
                    _flash('已删除「$name」');
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showBackupsDialog(
    BuildContext context,
    SubscriptionProfile profile,
  ) async {
    final message = await subscriptionBackups(context, pm, profile);
    if (message != null) _flash(message);
  }
}
