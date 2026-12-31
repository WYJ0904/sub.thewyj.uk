import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../core/backend_state.dart';
import '../core/core_session_controller.dart';
import '../core/mihomo_models.dart';
import 'common_ui.dart';

bool needsTunConsent(BackendStateSnapshot s) =>
    s.contractVersion == 1 &&
    s.tun.supported &&
    !s.tun.enabled &&
    !s.tun.busy &&
    !s.tun.elevationPending &&
    s.tun.requiresTakeoverConfirmation &&
    s.operation.kind == BackendOperationKind.toggleTun &&
    s.operation.isFailed &&
    s.operation.errorCode == 'needsTakeoverConfirmation';

/// Shared confirmation and feedback for user-initiated actions only.
/// Platform ownership, journaling and UAC remain with the controller.
mixin NetworkAccessActions<T extends StatefulWidget> on State<T> {
  CoreSessionController get core;
  String? pending;
  bool accessReduced(BuildContext context);
  bool accessBusy(BackendStateSnapshot s) =>
      pending != null ||
      s.operation.isBusy ||
      s.tun.busy ||
      s.tun.elevationPending ||
      s.coreLifecycle == CoreLifecycleStatus.starting ||
      s.coreLifecycle == CoreLifecycleStatus.stopping;

  void message(String text) {
    if (!mounted) return;
    final host = ScaffoldMessenger.of(context);
    host.clearSnackBars();
    host.showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 3)),
    );
  }

  Future<bool> confirm(
    String title,
    String text, {
    String accept = '确认接管',
  }) async {
    if (!mounted) return false;
    return await showMeridianModal<bool>(
          context: context,
          maxWidth: 410,
          reducedMotion: accessReduced(context),
          builder: (ctx) => SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 12),
                Text(text),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(accept),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ) ??
        false;
  }

  Future<void> perform(String id, Future<void> Function() action) async {
    if (pending != null) return;
    setState(() => pending = id);
    try {
      await action();
    } catch (_) {
      message('操作未完成，请在日志与诊断中查看原因。');
    } finally {
      if (mounted) setState(() => pending = null);
    }
  }

  Future<void> systemProxy() => perform('proxy', () async {
    final initial = core.backendState.systemProxy;
    final external = initial.enabled && !initial.appliedByMeridian;
    if (external &&
        !await confirm('接管系统代理？', '其他应用正在管理系统代理。继续将切换到 Meridian，关闭后恢复此前设置。')) {
      return;
    }
    if (!mounted) return;
    if (!initial.appliedByMeridian &&
        !core.backendState.coreRunning &&
        !await core.startCore()) {
      message('代理服务启动失败，请检查订阅或配置。');
      return;
    }
    if (!mounted) return;
    final current = core.backendState.systemProxy;
    if (current.enabled != initial.enabled ||
        current.owner != initial.owner ||
        current.serverAddress != initial.serverAddress) {
      message('系统代理已变化，请核对后重新操作。');
      return;
    }
    final result = await core.toggleSystemProxy(
      allowOverrideExisting: external,
    );
    if (!result.success) message('未能切换系统代理，请在网络与 DNS 中检查冲突。');
  });

  bool _startupChecked = false;

  // The elevated process can receive a conflict result before runApp.
  // Only respond to that completed action, never a passive network scan.
  void resumeTakeoverIfNeeded(BackendStateSnapshot s) {
    if (_startupChecked) return;
    _startupChecked = true;
    if (!needsTunConsent(s)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || pending != null || !needsTunConsent(core.backendState)) {
        return;
      }
      perform('tun', () => _confirmTun(core.backendState));
    });
  }

  Future<void> _confirmTun(BackendStateSnapshot before) async {
    final conflicts = before.tun.activeConflicts;
    final detail = conflicts.isEmpty
        ? '检测到其他 VPN 或虚拟网卡正在使用网络。'
        : '检测到 ${conflicts.length} 项网络路由冲突。';
    if (!await confirm('接管网络路由？', '$detail继续可能影响其他 VPN 或代理连接。') || !mounted) {
      return;
    }
    final current = core.backendState;
    if (!needsTunConsent(current) ||
        !listEquals(conflicts, current.tun.activeConflicts)) {
      message('网络状态已变化，请重新检查后再操作。');
      return;
    }
    final result = await core.toggleTun(allowTakeoverConfirmed: true);
    if (!result.success) message('未能开启 TUN，请检查网络与权限。');
  }

  Future<void> tun() => perform('tun', () async {
    final result = await core.toggleTun();
    if (!mounted || result.success) return;
    final s = core.backendState;
    if (needsTunConsent(s)) {
      await _confirmTun(s);
    } else {
      message(s.operation.isCancelled ? '已取消管理员授权。' : '未能切换 TUN，请检查权限或网络冲突。');
    }
  });

  Future<void> vpn() => perform('vpn', () async {
    final result = await core.toggleAndroidVpn();
    if (!result.success) message('VPN 未能切换，请检查系统授权。');
  });
}
