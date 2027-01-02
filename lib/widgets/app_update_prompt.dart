import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/app_update_models.dart';
import '../core/app_update_service.dart';
import '../core/traffic_telemetry.dart' show formatBytes, formatRateBps;
import '../models/app_state.dart';
import '../task13/bridge.dart';
import '../theme/meridian_theme.dart';
import 'common_ui.dart';
import 'meridian_logo.dart';

/// The service starts before runApp. Read its first snapshot as well as
/// listening for a later result. Manual requests share this same route.
class AppUpdateHost extends StatefulWidget {
  const AppUpdateHost({super.key, required this.state, required this.child});
  final PrototypeState state;
  final Widget child;

  static bool _usesEnglish(PrototypeState state) {
    final language = hubs[state]?.prefs['language'];
    return language == 'en' ||
        (language == 'system' && Platform.localeName.startsWith('en'));
  }

  static void check(BuildContext context) {
    context.findAncestorStateOfType<_AppUpdateHostState>()?._show(manual: true);
  }

  @override
  State<AppUpdateHost> createState() => _AppUpdateHostState();
}

class _AppUpdateHostState extends State<AppUpdateHost> {
  late final service = widget.state.appUpdateService;
  bool _shown = false;
  bool _open = false;
  // Guard async platform detection, staging and the pre-install recheck,
  // which can all precede the first status notification.
  final _action = ValueNotifier<_Action?>(null);
  int _actionGen = 0;
  _Action? _failed;

  @override
  void initState() {
    super.initState();
    if (service == null) return;
    service!.addListener(_onUpdate);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onUpdate();
    });
  }

  void _onUpdate() {
    if (_shown || service!.state.status != AppUpdateStatus.available) return;
    _show();
  }

  Future<void> _show({bool manual = false}) async {
    final api = service;
    if (_open || api == null) return;
    final english = AppUpdateHost._usesEnglish(widget.state);
    _shown = _open = true;
    api.removeListener(_onUpdate);
    final reduced =
        widget.state.reducedMotionOverride ||
        MediaQuery.disableAnimationsOf(context);
    final status = api.state.status;
    if (manual &&
        !api.state.canInstall &&
        !api.state.canCancel &&
        status != AppUpdateStatus.verifying &&
        _action.value == null) {
      unawaited(_run(_Action.check));
    }
    try {
      await showMeridianModal<void>(
        context: context,
        reducedMotion: reduced,
        maxWidth: 480,
        builder: (ctx) => ListenableBuilder(
          listenable: Listenable.merge([api, _action]),
          builder: (context, _) => _UpdatePanel(
            snapshot: api.state,
            english: english,
            reduced: reduced,
            busy: _action.value,
            failed: _failed,
            run: _run,
            cancel: _cancelAndMaybeClose(ctx, api),
          ),
        ),
      );
    } finally {
      _open = false;
    }
  }

  VoidCallback _cancelAndMaybeClose(BuildContext modalCtx, AppUpdateService api) {
    return () {
      final wasChecking =
          api.state.isChecking || _action.value == _Action.check;
      _actionGen++;
      _action.value = null;
      _failed = null;
      api.cancel();
      if (wasChecking && modalCtx.mounted) {
        Navigator.of(modalCtx).pop();
      }
    };
  }

  Future<void> _run(_Action action) async {
    if (_action.value != null) return;
    final api = service!;
    final gen = ++_actionGen;
    _failed = null;
    _action.value = action;
    try {
      switch (action) {
        case _Action.check:
          await api.checkForUpdates();
        case _Action.download:
          await api.downloadSelectedAsset();
        case _Action.retry:
          await api.retry();
        case _Action.settings:
          await api.openInstallPermissionSettings();
        case _Action.install:
          await api.installUpdate();
      }
    } catch (e) {
      if (gen == _actionGen) {
        // Record redacted technical detail in diagnostic logs instead of
        // dumping raw platform exceptions onto the user-facing modal.
        api.recordDiagnostic(
          'warning',
          'modal action=${action.name} failed: $e',
        );
        _failed = action;
      }
    } finally {
      if (mounted && gen == _actionGen) _action.value = null;
    }
  }

  @override
  void dispose() {
    service?.removeListener(_onUpdate);
    _action.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

enum _Action { check, download, retry, settings, install }

class _UpdatePanel extends StatelessWidget {
  const _UpdatePanel({
    required this.snapshot,
    required this.english,
    required this.reduced,
    required this.busy,
    required this.failed,
    required this.run,
    required this.cancel,
  });
  final AppUpdateState snapshot;
  final bool english, reduced;
  final _Action? busy, failed;
  final ValueChanged<_Action> run;
  final VoidCallback cancel;

  String t(String zh, String en) => english ? en : zh;

  @override
  Widget build(BuildContext context) {
    final s = snapshot;
    final colors = MeridianColors.of(context);
    final muted = TextStyle(color: colors.inkMuted, fontSize: 13, height: 1.5);
    final portable = s.errorCode == AppUpdateErrorCode.portableManualRequired;
    final checking = busy == _Action.check && !s.isChecking;
    final status = checking ? AppUpdateStatus.checking : s.status;
    final installing = busy == _Action.install && s.canInstall;
    final isCheckFailure =
        failed == _Action.check ||
        (failed == null &&
            status == AppUpdateStatus.failed &&
            !portable &&
            !s.manifestVerified);
    final title = installing
        ? t('正在复核安装包', 'Rechecking package')
        : failed != null
        ? (isCheckFailure
              ? t('检查更新失败', 'Check failed')
              : t('更新失败', 'Update failed'))
        : switch (status) {
            AppUpdateStatus.idle ||
            AppUpdateStatus.checking => t('正在检查更新', 'Checking for updates'),
            AppUpdateStatus.upToDate => t('已是最新版本', 'Up to date'),
            AppUpdateStatus.available => t('发现新版本', 'Update available'),
            AppUpdateStatus.downloading => t('正在下载', 'Downloading'),
            AppUpdateStatus.verifying => t('正在校验安装包', 'Verifying package'),
            AppUpdateStatus.readyToInstall => t('校验通过', 'Ready to install'),
            AppUpdateStatus.permissionRequired => t(
              '需要安装权限',
              'Installation permission required',
            ),
            AppUpdateStatus.installing =>
              busy == _Action.install
                  ? t('正在调用系统安装程序', 'Opening system installer')
                  : t('已调起系统安装程序', 'System installer opened'),
            AppUpdateStatus.cancelled => t('已取消更新', 'Update cancelled'),
            AppUpdateStatus.failed =>
              portable
                  ? t('手动更新便携版', 'Update manually')
                  : isCheckFailure
                  ? t('检查更新失败', 'Check failed')
                  : t('更新失败', 'Update failed'),
          };
    void close() => Navigator.of(context).pop();
    Widget button(String label, VoidCallback? press, {bool primary = false}) =>
        MeridianButton(
          label: label,
          reducedMotion: reduced,
          primary: primary,
          onPressed: press,
        );
    Widget action(String label, _Action command, {bool primary = true}) =>
        button(
          label,
          busy == null ? () => run(command) : null,
          primary: primary,
        );
    final actions = <Widget>[
      if (failed != null) ...[
        button(t('关闭', 'Close'), close),
        action(t('重试', 'Retry'), failed!),
      ] else if (s.canCancel || checking)
        button(t('取消', 'Cancel'), cancel)
      else if (status == AppUpdateStatus.available) ...[
        button(t('稍后更新', 'Later'), close),
        action(t('立即更新', 'Update now'), _Action.download),
      ] else if (s.canInstall && !checking) ...[
        if (status == AppUpdateStatus.permissionRequired)
          action(t('去设置', 'Settings'), _Action.settings, primary: false)
        else
          button(t('稍后安装', 'Later'), close),
        action(
          s.variant == 'portable'
              ? t('查看文件位置', 'Show file location')
              : t('立即安装', 'Install now'),
          _Action.install,
        ),
      ] else ...[
        button(t('关闭', 'Close'), close),
        if (s.canRetry && !portable) action(t('重试', 'Retry'), _Action.retry),
      ],
    ];
    final progress = s.progress;
    final details = !checking && s.manifestVerified && s.selectedAsset != null;
    return Padding(
      padding: const EdgeInsets.all(22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const MeridianLogo(size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  header: true,
                  child: Text(
                    title,
                    style: TextStyle(
                      color: colors.ink,
                      fontSize: 19,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      Text(s.currentVersion.displayVersion, style: muted),
                      if (details) ...[
                        Text(
                          '→ ${s.latestVersion?.displayVersion ?? s.releaseTag}',
                          style: muted.copyWith(
                            color: colors.ink,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(formatBytes(s.selectedAsset!.size), style: muted),
                      ],
                    ],
                  ),
                  if (status == AppUpdateStatus.readyToInstall &&
                      s.variant != 'portable') ...[
                    const SizedBox(height: 12),
                    Text(
                      t(
                        '安装前会断开代理连接。',
                        'The proxy will disconnect before installation.',
                      ),
                      style: muted,
                    ),
                  ],
                  if (!checking &&
                      failed == null &&
                      status == AppUpdateStatus.permissionRequired) ...[
                    const SizedBox(height: 12),
                    Text(
                      english ? _reason(s.errorCode) : s.errorMessage,
                      style: muted.copyWith(color: colors.danger),
                    ),
                  ] else if (!checking &&
                      failed == null &&
                      status == AppUpdateStatus.failed &&
                      portable) ...[
                    const SizedBox(height: 12),
                    Text(
                      english ? _reason(s.errorCode) : s.errorMessage,
                      style: muted.copyWith(color: colors.ink),
                    ),
                    SelectableText(s.downloadedFilePath, style: muted),
                  ],
                  if (details && s.releaseNotes.trim().isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      s.releaseNotes.trim(),
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.55,
                        color: colors.ink,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (s.isDownloading) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(
              value: progress.fraction,
              color: colors.accent,
              backgroundColor: colors.accentSoft,
            ),
            const SizedBox(height: 6),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              children: [
                Text(
                  '${(progress.fraction * 100).floor()}% · ${formatBytes(progress.receivedBytes)}',
                  style: muted,
                ),
                Text(formatRateBps(progress.bytesPerSecond), style: muted),
              ],
            ),
          ] else if (status == AppUpdateStatus.checking ||
              status == AppUpdateStatus.verifying ||
              status == AppUpdateStatus.installing ||
              installing) ...[
            const SizedBox(height: 16),
            if (MeridianMotionScope.of(context).isOff)
              Text(t('处理中，请稍候…', 'Working, please wait…'), style: muted)
            else
              LinearProgressIndicator(
                minHeight: 3,
                color: colors.accent,
                backgroundColor: colors.accentSoft,
              ),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 10,
              runSpacing: 8,
              children: actions,
            ),
          ],
        ],
      ),
    );
  }
}

String _reason(AppUpdateErrorCode code) => switch (code) {
  AppUpdateErrorCode.networkError => 'Network error. Check your connection.',
  AppUpdateErrorCode.rateLimited => 'Too many requests. Try again later.',
  AppUpdateErrorCode.manifestMissing =>
    'The signed release manifest is missing.',
  AppUpdateErrorCode.manifestSignatureInvalid => 'Invalid release signature.',
  AppUpdateErrorCode.manifestUntrustedKey =>
    'The release signing key is not trusted.',
  AppUpdateErrorCode.manifestVersionMismatch ||
  AppUpdateErrorCode.downgradeRejected => 'Invalid release version.',
  AppUpdateErrorCode.archMismatch ||
  AppUpdateErrorCode.apkAbiMismatch => 'No compatible package for this device.',
  AppUpdateErrorCode.assetNotFound => 'Package unavailable.',
  AppUpdateErrorCode.untrustedOrigin => 'Untrusted download source.',
  AppUpdateErrorCode.sizeMismatch ||
  AppUpdateErrorCode.hashMismatch => 'Package integrity check failed.',
  AppUpdateErrorCode.apkPackageMismatch => 'Incorrect Android package.',
  AppUpdateErrorCode.apkVersionRejected => 'Android version check failed.',
  AppUpdateErrorCode.apkSignatureMismatch => 'APK signature mismatch.',
  AppUpdateErrorCode.permissionDenied =>
    'Allow Meridian to install apps in Settings, then try installing again.',
  AppUpdateErrorCode.installLaunchFailed =>
    'Could not open the installer. Reconnect the proxy if needed.',
  AppUpdateErrorCode.takeoverReleaseFailed =>
    'Could not disconnect the proxy. Disconnect manually and retry.',
  AppUpdateErrorCode.portableManualRequired =>
    'Quit Meridian and extract this ZIP over your portable installation.',
  AppUpdateErrorCode.unsupportedPlatform =>
    'Updates are unavailable on this platform.',
  _ => 'Invalid update response.',
};
