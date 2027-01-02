import 'package:material_ui/material_ui.dart';

import '../task13/bridge.dart';
import '../core/backend_state.dart';
import '../widgets/home_controls.dart';
import '../theme/meridian_theme.dart';
import '../widgets/preference_rows.dart';
import '../widgets/ui_slice.dart';

class DevicePreferences extends StatefulWidget {
  const DevicePreferences({
    super.key,
    required this.hub,
    required this.english,
    required this.back,
    required this.lock,
  });
  final SettingsHub hub;
  final bool english;
  final VoidCallback back, lock;
  @override
  State<DevicePreferences> createState() => _DevicePreferencesState();
}

class _DevicePreferencesState extends State<DevicePreferences>
    with WidgetsBindingObserver {
  SettingsHub get hub => widget.hub;
  bool get english => widget.english;
  bool loading = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) refresh();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted && state == AppLifecycleState.resumed && hub.prefs.android) {
      refresh();
    }
  }

  Future<void> refresh() async {
    final core = hub.state.coreSession;
    if (core == null || loading) return;
    setState(() => loading = true);
    try {
      await core.refreshDevicePreferencesState(desired: hub.prefs.device);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(t('未能刷新系统状态。', 'Unable to refresh system status.')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  String describe(
    BackendDevicePrefItem item,
    BackendDevicePreferencesState state,
  ) {
    final actual = item.actualValue;
    String value(Object? v) => switch (v) {
      true => t('已开启', 'On'),
      false => t('已关闭', 'Off'),
      'tray' => t('最小化到托盘', 'Minimize to tray'),
      'ask' => t('询问', 'Ask'),
      'exit' => t('退出', 'Exit'),
      _ => t('未知', 'Unknown'),
    };
    final parts = <String>[];
    if (item.status == DevicePrefApplyStatus.unsupported) {
      return t('当前平台不支持', 'Unavailable on this platform');
    }
    if (item.status == DevicePrefApplyStatus.idle) {
      return t('等待系统状态', 'Waiting for system status');
    }
    final actualKnown =
        actual != null && !item.errorCode.startsWith('win32_reg_error');
    if (actualKnown) {
      parts.add(t('实际状态 · ${value(actual)}', 'Actual · ${value(actual)}'));
    }
    if (item.permissionGranted != null) {
      parts.add(
        item.permissionGranted!
            ? t('通知权限已授予', 'Permission granted')
            : t('通知权限未授予', 'Permission not granted'),
      );
    }
    switch (item.status) {
      case DevicePrefApplyStatus.failed:
        parts.add(t('应用失败', 'Failed'));
        if (item.message.isNotEmpty) {
          parts.add(
            english
                ? (item.errorCode.isNotEmpty
                    ? 'Error (${item.errorCode})'
                    : 'Unable to apply this setting')
                : item.message,
          );
        }
      case DevicePrefApplyStatus.pendingRestart:
        parts.add(t('等待重启', 'Pending restart'));
      case DevicePrefApplyStatus.awaitingPermission:
        parts.add(t('等待授权', 'Waiting for permission'));
      case DevicePrefApplyStatus.applied:
        if (!actualKnown) parts.add(t('未返回实际状态', 'Actual state unavailable'));
      default:
        break;
    }
    if (item.key == 'onClose' &&
        state.closePolicy == ClosePolicy.tray &&
        !state.closeToTrayEffective) {
      parts.add(t('托盘不可用，窗口不会隐藏', 'Tray unavailable. Window stays visible.'));
    }
    if (item.key == 'speedNotification' &&
        state.notify.permissionGranted == false &&
        actual == true) {
      parts.add(t('通知权限未授予，暂不可见', 'Hidden until notifications are allowed'));
    }
    return parts.join(' · ');
  }

  String t(String zh, String en) => english ? en : zh;
  @override
  Widget build(BuildContext context) {
    final core = hub.state.coreSession;
    final android = hub.prefs.android;
    Widget pref(
      String key,
      IconData icon,
      String title, {
      Map<Object, String> labels = const {},
    }) {
      if (key == 'historyLimit') {
        return PreferenceRow(
          hub: hub,
          id: key,
          icon: icon,
          title: title,
          labels: labels,
          english: english,
        );
      }
      return UiSlice(
        listenable: core ?? hub,
        select: () {
          final snap = core?.backendState;
          final d = snap?.devicePreferencesState;
          return (
            snap?.contractVersion,
            d?.itemFor(key),
            d?.closeToTrayEffective,
            d?.notify.permissionGranted,
          );
        },
        builder: (ctx, _) {
          final snap = core?.backendState;
          final state = snap != null && snap.contractVersion == 1
              ? snap.devicePreferencesState
              : BackendDevicePreferencesState.initial;
          final item = state.itemFor(key)!;
          final enabled =
              !loading &&
              item.status != DevicePrefApplyStatus.idle &&
              item.status != DevicePrefApplyStatus.unsupported &&
              item.capability != DevicePrefCapability.unsupported;
          return PreferenceRow(
            hub: hub,
            id: key,
            icon: icon,
            title: title,
            labels: labels,
            english: english,
            enabled: enabled,
            selectedValue:
                hub.prefs[key] ?? item.desiredValue ?? item.actualValue,
            detail: describe(item, state),
          );
        },
      );
    }

    Widget note(String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          height: 1.55,
          color: MeridianColors.of(context).inkMuted,
        ),
      ),
    );
    final history = hub.prefs['historyLimit'];
    return PreferenceLayout(
      hub: hub,
      english: english,
      page: 6,
      title: t('本机与启动', 'This device'),
      back: widget.back,
      lock: widget.lock,
      children: [
        Row(
          children: [
            Expanded(
              child: PreferenceSection(
                android
                    ? t('通知与最近任务', 'Notifications and recent apps')
                    : t('启动与后台运行', 'Startup and background'),
                first: true,
                help: t(
                  '右侧为期望设置，下方为系统返回的状态。',
                  'Controls show preferences. Details show system status.',
                ),
              ),
            ),
            if (loading)
              const Padding(
                padding: EdgeInsets.all(13),
                child: SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              HomeAction(
                t('刷新系统状态', 'Refresh system status'),
                Icons.refresh,
                refresh,
              ),
          ],
        ),
        if (!android) ...[
          pref(
            'launch',
            Icons.power_settings_new,
            t('开机启动', 'Launch at sign-in'),
          ),
          pref('minimized', Icons.unfold_less, t('启动时最小化', 'Start minimized')),
          pref(
            'tray',
            Icons.desktop_windows_outlined,
            t('托盘运行', 'Run in the system tray'),
          ),
        ],
        pref(
          'notify',
          Icons.notifications_none,
          t('允许通知', 'Allow notifications'),
        ),
        if (android) ...[
          pref(
            'speedNotification',
            Icons.speed_outlined,
            t('通知栏显示速率', 'Show speed in notifications'),
          ),
          pref(
            'hideRecents',
            Icons.visibility_off_outlined,
            t('从最近任务隐藏', 'Hide from recent apps'),
          ),
        ] else ...[
          PreferenceSection(t('窗口行为', 'Window behavior')),
          pref(
            'onClose',
            Icons.close_fullscreen,
            t('关闭窗口', 'When closing'),
            labels: {
              'ask': t('询问', 'Ask'),
              'tray': t('最小化到托盘', 'Minimize to tray'),
              'exit': t('退出', 'Exit'),
            },
          ),
        ],
        PreferenceSection(t('同步日志', 'Sync history')),
        pref(
          'historyLimit',
          Icons.history,
          t('保留条数', 'Retention'),
          labels: {
            0: t('不记录', 'Off'),
            for (final days in [10, 30, 100])
              days: english ? '$days entries' : '$days 条',
          },
        ),
        if (history == 0)
          note(t('不再记录后续同步。', 'New sync events will not be recorded.')),
      ],
    );
  }
}
