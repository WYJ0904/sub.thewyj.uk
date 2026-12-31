import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/backend_state.dart';
import '../core/core_session_controller.dart';
import 'common_ui.dart';

/// Mounted once above all real pages. Only a native close request can open the prompt.
class WindowClosePrompt extends StatefulWidget {
  const WindowClosePrompt({super.key, required this.core});
  final CoreSessionController core;
  @override
  State<WindowClosePrompt> createState() => _WindowClosePromptState();
}

class _WindowClosePromptState extends State<WindowClosePrompt> {
  bool showing = false;
  @override
  void initState() {
    super.initState();
    widget.core.addListener(check);
    check();
  }

  @override
  void didUpdateWidget(WindowClosePrompt old) {
    super.didUpdateWidget(old);
    if (old.core != widget.core) {
      old.core.removeListener(check);
      widget.core.addListener(check);
      check();
    }
  }

  @override
  void dispose() {
    widget.core.removeListener(check);
    super.dispose();
  }

  void check() {
    if (showing || !mounted) return;
    final s = widget.core.backendState;
    if (s.contractVersion != 1 ||
        !s.devicePreferencesState.pendingClosePrompt) {
      return;
    }
    showing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(prompt());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> prompt() async {
    final core = widget.core;
    try {
      final before = core.backendState.devicePreferencesState;
      if (!before.pendingClosePrompt) return;
      // Startup may have read the tray before initTray completed. A fresh
      // observation is required before offering to hide this window.
      var observed = false;
      try {
        await core.refreshDevicePreferencesState(
          desired: {
            for (final entry in before.byKey.entries)
              entry.key: entry.value.desiredValue,
          },
        );
        observed = true;
      } catch (_) {
        // Keep cancel and exit available when a platform query fails.
      }
      if (!mounted ||
          !core.backendState.devicePreferencesState.pendingClosePrompt) {
        return;
      }
      final answer = await showMeridianModal<ClosePolicy>(
        context: context,
        maxWidth: 455,
        reducedMotion: MediaQuery.disableAnimationsOf(context),
        builder: (ctx) => ListenableBuilder(
          listenable: core,
          builder: (context, _) {
            final tray =
                observed &&
                core.backendState.devicePreferencesState.tray.actualValue ==
                    true;
            return SingleChildScrollView(
              padding: const EdgeInsets.all(22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '关闭 Meridian？',
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    tray
                        ? '最小化后仍在托盘运行。退出将停止服务并恢复系统代理。'
                        : '系统托盘不可用。退出将停止服务并恢复系统代理。',
                  ),
                  const SizedBox(height: 18),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, ClosePolicy.ask),
                        child: const Text('取消'),
                      ),
                      TextButton(
                        onPressed: tray
                            ? () => Navigator.pop(ctx, ClosePolicy.tray)
                            : null,
                        child: const Text('最小化到托盘'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(ctx, ClosePolicy.exit),
                        child: const Text('退出'),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      );
      if (!mounted ||
          widget.core != core ||
          !core.backendState.devicePreferencesState.pendingClosePrompt) {
        return;
      }
      final blocked =
          answer == ClosePolicy.tray &&
          core.backendState.devicePreferencesState.tray.actualValue != true;
      await core.resolveClosePrompt(
        blocked ? ClosePolicy.ask : answer ?? ClosePolicy.ask,
      );
    } finally {
      showing = false;
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
