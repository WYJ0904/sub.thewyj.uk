import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../task13/bridge.dart';
import '../task13/storage.dart' show sharedOptions, deviceOptions;
import '../theme/meridian_theme.dart';
import 'home_controls.dart';
import 'context_help.dart';

class PreferenceLayout extends StatelessWidget {
  const PreferenceLayout({
    super.key,
    required this.hub,
    required this.title,
    required this.back,
    required this.lock,
    required this.children,
    this.showHeaderStatus = true,
    required this.page,
    required this.english,
  });
  final SettingsHub hub;
  final bool showHeaderStatus;
  final String title;
  final VoidCallback back, lock;
  final List<Widget> children;
  final int page;
  final bool english;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 760;
    void leave() {
      if (!hub.working) back();
    }

    return PopScope(
      canPop: !Platform.isAndroid,
      onPopInvokedWithResult: (popped, result) {
        if (!popped) leave();
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): leave},
        child: Focus(
          autofocus: true,
          child: ListView(
            key: PageStorageKey('preference-$page'),
            padding: EdgeInsets.fromLTRB(
              wide ? 32 : 16,
              wide ? 20 : 8,
              wide ? 32 : 16,
              24,
            ),
            children: [
              Row(
                children: [
                  HomeAction(
                    english ? 'Back' : '返回',
                    Icons.arrow_back,
                    hub.working ? null : back,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: wide ? 20 : 18,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ),
                  if (hub.vault != null)
                    HomeAction(
                      english ? 'Lock' : '锁定',
                      Icons.lock_outline,
                      hub.working ? null : lock,
                    ),
                ],
              ),
              if (showHeaderStatus && hub.status.isNotEmpty)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    hub.status,
                    style: TextStyle(fontSize: 13, color: c.inkMuted),
                  ),
                ),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

class PreferenceSection extends StatelessWidget {
  const PreferenceSection(
    this.title, {
    super.key,
    this.first = false,
    this.help = '',
    this.helpKey,
  });
  final String title;
  final bool first;
  final String help;
  final Key? helpKey;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (!first) ...[const SizedBox(height: 10), const Divider()],
      Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 6),
        child: HelpLabel(
          title,
          help,
          helpKey: helpKey,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: MeridianColors.of(context).inkMuted,
          ),
        ),
      ),
    ],
  );
}

class PreferenceRow extends StatelessWidget {
  const PreferenceRow({
    super.key,
    required this.hub,
    required this.id,
    required this.title,
    required this.icon,
    this.detail = '',
    this.help = '',
    this.labels = const {},
    this.display,
    this.enabled = true,
    this.selectedValue,
    this.english = false,
  });
  final SettingsHub hub;
  final IconData icon;
  final String title, id, detail, help;
  final String? display;
  final bool enabled;
  final Object? selectedValue;
  final Map<Object, String> labels;
  final bool english;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final choices = sharedOptions[id] ?? deviceOptions[id]!;
    final active = selectedValue ?? hub.current[id] ?? choices.first;
    void save(Object next) {
      if (!enabled || hub.working) return;
      try {
        hub.change({id: next});
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                english ? 'Unable to save this preference.' : '未能保存此项偏好。',
              ),
            ),
          );
        }
      }
    }

    if (active is bool) {
      return AccessRow(
        key: ValueKey('pref-$id'),
        label: title,
        detail: detail,
        help: help,
        icon: icon,
        value: active,
        onTap: !enabled || hub.working ? null : () => save(!active),
      );
    }
    final reduced =
        MediaQuery.disableAnimationsOf(context) ||
        hub.state.reducedMotionOverride;
    return PopupMenuButton<Object>(
      key: ValueKey('pref-$id'),
      tooltip: title,
      enabled: enabled && !hub.working,
      color: c.surface,
      popUpAnimationStyle: reduced
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: MeridianMotion.layout,
              reverseDuration: MeridianMotion.feedback,
              curve: MeridianMotion.curve,
            ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
      position: PopupMenuPosition.under,
      onSelected: save,
      itemBuilder: (_) => [
        for (final option in choices)
          CheckedPopupMenuItem(
            value: option,
            checked: display == null && active == option,
            child: Text(labels[option] ?? option.toString()),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 54),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              Icon(icon, size: 20, color: c.inkMuted),
              const SizedBox(width: 12),
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    HelpLabel(
                      title,
                      help,
                      style: TextStyle(fontSize: 15, color: c.ink),
                    ),
                    if (detail.isNotEmpty)
                      Text(
                        detail,
                        style: TextStyle(
                          fontSize: 12,
                          color: c.inkMuted,
                          height: 1.5,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                flex: 2,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    display ?? labels[active] ?? active.toString(),
                    textAlign: TextAlign.end,
                    style: TextStyle(fontSize: 14, color: c.inkBody),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Icon(Icons.unfold_more, size: 17, color: c.inkMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
