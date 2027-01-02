import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/local_file_picker.dart';
import '../core/profile_manager.dart';
import '../core/subscription_models.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/context_help.dart';
import '../widgets/home_controls.dart';
import '../widgets/ui_slice.dart';

const _labels = {
  'GEOIP': 'GeoIP',
  'GEOSITE': 'GeoSite',
  'MMDB': 'MMDB',
  'ASN': 'ASN',
};
const _explanations = {
  'GEOIP': '按 IP 地址所属的国家或地区匹配规则。',
  'GEOSITE': '按域名所属的站点分类匹配规则。',
  'MMDB': '提供 IP 地址对应的地理位置数据。',
  'ASN': '按 IP 所属的自治系统编号匹配网络。',
};
AnimationStyle _motion(BuildContext ctx) => MediaQuery.disableAnimationsOf(ctx)
    ? AnimationStyle.noAnimation
    : const AnimationStyle(
        duration: MeridianMotion.layout,
        reverseDuration: MeridianMotion.feedback,
        curve: MeridianMotion.curve,
      );

class GeoResources extends StatefulWidget {
  const GeoResources({
    super.key,
    required this.manager,
    required this.running,
    required this.back,
    required this.navigate,
  });
  final ProfileManager manager;
  final bool running;
  final VoidCallback back;
  final ValueChanged<int> navigate;
  @override
  State<GeoResources> createState() => _GeoResourcesState();
}

class _GeoResourcesState extends State<GeoResources> {
  ProfileManager get pm => widget.manager;
  List<GeoResourceInfo> assets = const [];
  final expanded = <String>{};
  String pending = '', message = '';
  bool failed = false;
  bool get busy => pending.isNotEmpty;
  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    if (busy) return;
    setState(() {
      pending = 'inspect';
      message = '';
    });
    await inspect();
  }

  Future<void> inspect() async {
    try {
      final list = await pm.inspectGeoResources();
      if (mounted) {
        setState(() {
          assets = list;
          failed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => pending = '');
    }
  }

  Future<void> save(GeoXSettings settings) async {
    if (busy) return;
    setState(() {
      pending = 'save';
      message = '';
    });
    try {
      final result = await pm.updateGeoSettings(settings);
      if (!mounted) return;
      setState(
        () => message = !result.localSaved
            ? '本机保存失败，已保留原设置。'
            : switch (result.coreApplyStatus) {
                GeoCoreApplyStatus.applied =>
                  result.autoUpdateActive ? '已保存并应用，自动更新已启用。' : '已保存并应用。',
                GeoCoreApplyStatus.notRunning => '已保存到本机，服务未启动。',
                GeoCoreApplyStatus.failed => '已保存到本机，但内核应用失败。请检查更新源后重试。',
                GeoCoreApplyStatus.skipped => '已保存到本机，内核尚未应用。',
              },
      );
    } catch (_) {
      if (mounted) setState(() => message = '设置未能保存，请检查本机存储。');
    } finally {
      if (mounted) setState(() => pending = '');
    }
  }

  Future<void> configure() async {
    final current = pm.geoSettings;
    final result = await showMeridianModal<GeoXSettings>(
      context: context,
      maxWidth: 520,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => AnimatedPadding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        duration: MeridianMotion.duration(ctx),
        curve: MeridianMotion.curve,
        child: _Sources(current: current),
      ),
    );
    if (!mounted || result == null) return;
    if (!identical(current, pm.geoSettings)) {
      setState(() => message = '更新设置已变化，请重新核对。');
      return;
    }
    await save(result);
  }

  bool updating(GeoResourceInfo file) =>
      pm.geoUpdateState.resourcesByType[file.geoType]?.isBusy ?? file.updating;
  Future<void> update(GeoResourceInfo file) async {
    if (busy || !widget.running || updating(file)) return;
    setState(() {
      pending = file.geoType;
      message = '';
    });
    try {
      final result = await pm.triggerGeoUpdate(file.geoType);
      if (mounted) {
        setState(
          () => message = result.success
              ? (pm.geoUpdateState.resourcesByType[file.geoType] == null
                    ? '已提交 ${file.geoType} 更新请求。'
                    : '')
              : '更新请求失败，请检查服务与更新源。',
        );
      }
    } catch (_) {
      if (mounted) setState(() => message = '更新请求失败，请稍后重试。');
    }
    if (mounted) await inspect();
  }

  Future<void> importFile(GeoResourceInfo file) async {
    if (busy || updating(file)) return;
    final path = await showMeridianModal<String>(
      context: context,
      maxWidth: 490,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => AnimatedPadding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        duration: MeridianMotion.duration(ctx),
        curve: MeridianMotion.curve,
        child: _Import(file: file),
      ),
    );
    if (!mounted || path == null || busy || updating(file)) return;
    setState(() {
      pending = file.geoType;
      message = '';
    });
    try {
      final r = await pm.importLocalGeoFile(
        geoType: file.geoType,
        sourcePath: path,
      );
      if (mounted) {
        final result = pm.lastGeoImportResult;
        final same =
            result != null &&
            result.geoType == file.geoType &&
            result.success == r.success;
        setState(
          () => message = same
              ? (result.success
                    ? '已导入 ${result.filename}。${result.backupCreated
                          ? "原文件已备份。"
                          : result.hadExistingFile
                          ? "未创建旧文件备份。"
                          : "首次导入，无需备份。"}'
                    : result.rolledBack
                    ? '导入失败，已恢复原文件。'
                    : result.backupCreated
                    ? '导入失败，未能恢复原文件。'
                    : '导入失败，请检查文件和权限。')
              : r.success
              ? '已导入 ${file.filename}。'
              : '导入失败，请检查文件和权限。',
        );
      }
    } catch (_) {
      if (mounted) setState(() => message = '导入失败，请检查文件和访问权限。');
    }
    if (mounted) await inspect();
  }

  void back() {
    if (!busy) widget.back();
  }

  @override
  Widget build(BuildContext context) => UiSlice(
    listenable: pm,
    select: () {
      final geo = pm.geoUpdateState, files = geo.resourcesByType;
      return (
        pm.geoSettings,
        geo.autoUpdateActive,
        geo.lastSettingsResult,
        geo.lastImportResult,
        files['GEOIP'],
        files['GEOSITE'],
        files['ASN'],
        files['MMDB'],
      );
    },
    builder: (context, _) => content(context),
  );
  Widget content(BuildContext context) {
    final c = MeridianColors.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final muted = TextStyle(color: c.inkMuted, fontSize: 13, height: 1.5);
    final body = TextStyle(
      color: c.ink,
      fontSize: 15,
      fontWeight: FontWeight.w500,
    );
    final settings = pm.geoSettings, geo = pm.geoUpdateState;
    Widget resource(GeoResourceInfo item) {
      final type = item.geoType;
      final open = expanded.contains(type);
      final live = geo.resourcesByType[type];
      final phase = live?.phase ?? item.updatePhase;
      final disabled = busy || updating(item);
      final exists = live?.fileExists ?? item.exists;
      final bytes = live?.fileByteLength ?? item.byteLength;
      final hash = live?.fileSha256 ?? item.sha256;
      final time = (live == null ? item.modifiedAt : live.fileModifiedAt)
          ?.toLocal()
          .toString()
          .split('.')
          .first;
      final status = switch (phase) {
        GeoUpdatePhase.idle => item.lastError.isNotEmpty ? '上次更新失败。' : '',
        GeoUpdatePhase.requested => '已提交 $type 更新请求。等待内核回报。',
        GeoUpdatePhase.updating => '正在更新…',
        GeoUpdatePhase.skipped => '内核已跳过此次更新。',
        GeoUpdatePhase.succeeded => '更新完成',
        GeoUpdatePhase.failed => '更新失败，请检查服务和更新源。',
      };
      final title = _labels[type] ?? type;
      return Column(
        key: ValueKey('geo-$type'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  expanded: open,
                  child: InkWell(
                    key: ValueKey('geo-details-$type'),
                    onTap: () => setState(() {
                      if (!expanded.add(type)) expanded.remove(type);
                    }),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Row(
                        children: [
                          AnimatedRotation(
                            turns: open ? 0.25 : 0,
                            curve: MeridianMotion.curve,
                            duration: MeridianMotion.duration(context),
                            child: Icon(
                              Icons.chevron_right,
                              size: 18,
                              color: c.inkMuted,
                            ),
                          ),
                          const SizedBox(width: 10),
                        Expanded(
                          child: HelpLabel(
                            title,
                            _explanations[type] ?? '',
                            style: body,
                          ),
                        ),
                        if (wide)
                          Expanded(child: Text(item.filename, style: muted)),
                        if (pending == type || updating(item))
                          const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          Text(
                            exists ? formatTrafficBytes(bytes) : '未安装',
                            style: muted,
                          ),
                      ],
                    ),
                  ),
                ),
                ),
              ),
              const SizedBox(width: 12),
              if (wide)
                TextButton.icon(
                  key: ValueKey('geo-update-$type'),
                  onPressed: disabled || !widget.running
                      ? null
                      : () => update(item),
                  icon: const Icon(Icons.cloud_download_outlined, size: 18),
                  label: const Text('在线更新'),
                ),
              if (wide)
                TextButton.icon(
                  key: ValueKey('geo-import-$type'),
                  onPressed: disabled ? null : () => importFile(item),
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  label: const Text('本地导入'),
                ),
              if (!wide)
                PopupMenuButton<String>(
                  key: ValueKey('geo-menu-$type'),
                  tooltip: '$title 操作',
                  enabled: !disabled,
                  color: c.surface,
                  popUpAnimationStyle: _motion(context),
                  icon: const Icon(Icons.more_horiz, size: 20),
                  onSelected: (op) =>
                      op == 'import' ? importFile(item) : update(item),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'update',
                      enabled: widget.running,
                      child: const Text('在线更新'),
                    ),
                    const PopupMenuItem(value: 'import', child: Text('本地导入')),
                  ],
                ),
            ],
          ),
          if (status.isNotEmpty)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.only(left: 28, bottom: 6),
                child: Text(
                  status,
                  style: phase == GeoUpdatePhase.failed
                      ? muted.copyWith(color: c.danger)
                      : muted,
                ),
              ),
            ),
          MeridianReveal(
            open: open,
            builder: () => Padding(
              padding: const EdgeInsets.fromLTRB(28, 0, 6, 15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!wide) SelectableText(item.filename, style: muted),
                  Text(
                    '更新源  ${(settings.urls[type.toLowerCase()] ?? settings.urls[type] ?? "").isEmpty ? "默认" : "自定义"}',
                    style: muted,
                  ),
                  if (time != null) Text('修改时间  $time', style: muted),
                  if (exists)
                    SelectableText(
                      'SHA-256  ${hash.isEmpty ? "未提供" : hash}',
                      style: monoStyle(context, size: 12, color: c.inkBody),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) back();
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): back},
        child: Focus(
          autofocus: true,
          child: ListView(
            key: const PageStorageKey('geo-resources'),
            padding: EdgeInsets.fromLTRB(
              wide ? 32 : 16,
              wide ? 20 : 8,
              wide ? 32 : 16,
              24,
            ),
            children: [
              Row(
                children: [
                  HomeAction('返回', Icons.arrow_back, busy ? null : back),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      'GeoX 资源',
                      style: TextStyle(
                        color: c.ink,
                        fontSize: wide ? 20 : 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  HomeAction('刷新状态', Icons.refresh, busy ? null : refresh),
                  PopupMenuButton<int>(
                    tooltip: '规则与资源',
                    enabled: !busy,
                    popUpAnimationStyle: _motion(context),
                    color: c.surface,
                    onSelected: widget.navigate,
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 0, child: Text('规则列表')),
                      PopupMenuItem(value: 1, child: Text('规则集管理')),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              AccessRow(
                label: '自动更新',
                icon: Icons.autorenew,
                detail: settings.autoUpdate
                    ? (geo.autoUpdateActive
                          ? '内核已启用'
                          : !widget.running
                          ? '服务未启动'
                          : geo.lastSettingsResult?.coreApplyStatus ==
                                GeoCoreApplyStatus.failed
                          ? '内核应用失败'
                          : '尚未确认启用')
                    : '',
                value: settings.autoUpdate,
                pending: pending == 'save',
                onTap: busy
                    ? null
                    : () => save(
                        settings.copyWith(autoUpdate: !settings.autoUpdate),
                      ),
              ),
              InkWell(
                key: const ValueKey('geo-settings'),
                borderRadius: BorderRadius.circular(6),
                onTap: busy ? null : configure,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 54),
                  child: Row(
                    children: [
                      Icon(Icons.link, size: 20, color: c.inkMuted),
                      const SizedBox(width: 12),
                      Expanded(child: Text('更新源与周期', style: body)),
                      Text('每 ${settings.intervalHours} 小时', style: muted),
                      const SizedBox(width: 12),
                      Icon(Icons.chevron_right, size: 18, color: c.inkMuted),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Divider(height: 1),
              const SizedBox(height: 20),
              Text('本机资源', style: body),
              if (!widget.running)
                Padding(
                  padding: const EdgeInsets.only(top: 7),
                  child: Text('服务未启动，仍可从本机导入。', style: muted),
                ),
              if (message.isNotEmpty)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(message, style: muted),
                  ),
                ),
              const SizedBox(height: 10),
              if (pending == 'inspect')
                const LinearProgressIndicator(minHeight: 2),
              if (failed)
                TextButton(
                  onPressed: busy ? null : refresh,
                  child: Text(
                    assets.isEmpty ? '无法读取本机资源，点击重试' : '刷新失败，当前为上次读取的结果。点击重试',
                  ),
                ),
              if (!busy && !failed && assets.isEmpty)
                Text('暂无资源记录', style: muted),
              for (final file in assets) resource(file),
            ],
          ),
        ),
      ),
    );
  }
}

class _Sources extends StatefulWidget {
  const _Sources({required this.current});
  final GeoXSettings current;
  @override
  State<_Sources> createState() => _SourcesState();
}

class _SourcesState extends State<_Sources> {
  late final hours = TextEditingController(
    text: widget.current.intervalHours.toString(),
  );
  late final urls = {
    for (final key in _labels.keys)
      key: TextEditingController(
        text:
            widget.current.urls[key.toLowerCase()] ??
            widget.current.urls[key] ??
            '',
      ),
  };
  String error = '';
  @override
  void dispose() {
    hours.dispose();
    for (final c in urls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void submit() {
    final h = int.tryParse(hours.text.trim());
    if (h == null || h < 1 || h > 720) {
      setState(() => error = '请输入 1 至 720 之间的整数小时。');
      return;
    }
    final updated = {...widget.current.urls};
    for (final item in urls.entries) {
      final raw = item.value.text.trim();
      updated.remove(item.key);
      updated.remove(item.key.toLowerCase());
      if (raw.isEmpty) continue;
      final uri = Uri.tryParse(raw);
      if (uri == null ||
          !uri.hasScheme ||
          (uri.host.isEmpty && uri.scheme != 'file')) {
        setState(() => error = '请检查 ${_labels[item.key]} 的地址。');
        return;
      }
      updated[item.key.toLowerCase()] = raw;
    }
    Navigator.pop(
      context,
      widget.current.copyWith(intervalHours: h, urls: updated),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _GeoForm(
      title: '更新源与周期',
      action: '保存',
      error: error,
      onSubmit: submit,
      children: [
        _GeoInput(controller: hours, label: '更新间隔（小时）', numeric: true),
        const SizedBox(height: 8),
        HelpLabel(
          '自定义更新源',
          '留空使用默认地址。修改会保存在本机。',
          style: Theme.of(context).textTheme.titleSmall!,
        ),
        const SizedBox(height: 6),
        for (final item in urls.entries)
          _GeoInput(controller: item.value, label: '${_labels[item.key]} URL'),
      ],
    );
  }
}

class _Import extends StatefulWidget {
  const _Import({required this.file});
  final GeoResourceInfo file;
  @override
  State<_Import> createState() => _ImportState();
}

class _ImportState extends State<_Import> {
  final path = TextEditingController();
  String error = '';
  bool selecting = false;
  @override
  void dispose() {
    path.dispose();
    super.dispose();
  }

  Future<void> choose() async {
    setState(() {
      selecting = true;
      error = '';
    });
    try {
      final value = await LocalFilePicker.pickFile(
        title: '选择本地 ${widget.file.geoType} 数据文件',
        filters: const [
          (
            label: 'Geo 数据库 (*.dat;*.mmdb;*.metadb)',
            pattern: '*.dat;*.mmdb;*.metadb',
          ),
          (label: '所有文件 (*.*)', pattern: '*.*'),
        ],
      );
      if (value != null && mounted) path.text = value;
    } catch (_) {
      if (mounted) setState(() => error = '未能读取文件，可手动输入路径。');
    } finally {
      if (mounted) setState(() => selecting = false);
    }
  }

  @override
  Widget build(BuildContext context) => _GeoForm(
    title: '导入 ${widget.file.filename}',
    action: '导入',
    error: error,
    onSubmit: selecting
        ? null
        : () {
            if (path.text.trim().isEmpty) {
              setState(() => error = '请选择文件或输入路径。');
              return;
            }
            Navigator.pop(context, path.text.trim());
          },
    children: [
      _GeoInput(controller: path, label: '本地文件路径'),
      if (LocalFilePicker.isNativeDialogSupported)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: selecting ? null : choose,
            icon: const Icon(Icons.folder_open_outlined, size: 18),
            label: const Text('选择文件'),
          ),
        ),
      Text(
        widget.file.exists
            ? '导入将替换现有文件并备份原文件。请确认文件来源可信。'
            : '请确认文件来源可信，且与所选资源类型一致。',
      ),
    ],
  );
}

class _GeoInput extends StatelessWidget {
  const _GeoInput({
    required this.controller,
    required this.label,
    this.numeric = false,
  });
  final TextEditingController controller;
  final String label;
  final bool numeric;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: TextField(
        key: ValueKey('geo-field-$label'),
        controller: controller,
        keyboardType: numeric ? TextInputType.number : TextInputType.text,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        style: TextStyle(fontSize: 14, color: c.ink),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(color: c.inkMuted, fontSize: 13),
          filled: true,
          fillColor: c.surfaceSubtle,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(6),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }
}

class _GeoForm extends StatelessWidget {
  const _GeoForm({
    required this.title,
    required this.action,
    required this.error,
    required this.onSubmit,
    required this.children,
  });
  final String title, action, error;
  final VoidCallback? onSubmit;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 14),
          ...children,
          if (error.isNotEmpty)
            Text(
              error,
              style: TextStyle(color: MeridianColors.of(context).danger),
            ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                key: const ValueKey('geo-submit'),
                onPressed: onSubmit,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(82, 44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                  ),
                ),
                child: Text(action),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
