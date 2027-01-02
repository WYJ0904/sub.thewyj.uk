import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../theme/meridian_theme.dart';

/// Optional context for a visible label. Warnings and live state stay inline.
class ContextHelp extends StatefulWidget {
  const ContextHelp({super.key, required this.label, required this.message});
  final String label, message;
  @override
  State<ContextHelp> createState() => _ContextHelpState();
}

class _ContextHelpState extends State<ContextHelp> {
  final tip = GlobalKey<TooltipState>();
  Timer? _hoverTimer;
  bool _openedByHover = false;

  @override
  void dispose() {
    _hoverTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final english = Localizations.maybeLocaleOf(context)?.languageCode == 'en';
    return Tooltip(
      key: tip,
      message: widget.message,
      triggerMode: TooltipTriggerMode.manual,
      showOnFocus: true,
      preferBelow: false,
      verticalOffset: 20,
      waitDuration: const Duration(milliseconds: 260),
      exitDuration: const Duration(milliseconds: 90),
      enableFeedback: false,
      constraints: BoxConstraints(
        maxWidth: (MediaQuery.sizeOf(context).width - 36).clamp(120.0, 292.0),
      ),
      decoration: BoxDecoration(
        color: c.isDark ? c.surfaceRaised : c.ink,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: c.hairlineStrong, width: 1),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      textStyle: TextStyle(
        color: c.isDark ? c.ink : c.canvas,
        fontSize: 14,
        height: 1.45,
      ),
      textAlign: TextAlign.start,
      child: MouseRegion(
        onEnter: (_) {
          _hoverTimer?.cancel();
          _hoverTimer = Timer(const Duration(milliseconds: 260), () {
            if (mounted) {
              _openedByHover = true;
              tip.currentState?.ensureTooltipVisible();
            }
          });
        },
        onExit: (_) {
          _hoverTimer?.cancel();
          if (_openedByHover) {
            _openedByHover = false;
            Tooltip.dismissAllToolTips();
          }
        },
        cursor: SystemMouseCursors.help,
        child: SizedBox(
          width: 40,
          height: 40,
          child: IconButton(
            style: ButtonStyle(
              backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
              overlayColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.focused)
                    ? c.accent.withValues(alpha: 0.14)
                    : Colors.transparent,
              ),
              shadowColor: const WidgetStatePropertyAll(Colors.transparent),
              splashFactory: NoSplash.splashFactory,
            ),
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
            alignment: Alignment.center,
            mouseCursor: SystemMouseCursors.help,
            onPressed: () {
              _hoverTimer?.cancel();
              _openedByHover = false;
              tip.currentState?.ensureTooltipVisible();
            },
            icon: Icon(
              Icons.info_outline_rounded,
              color: c.accent,
              size: 16,
              semanticLabel: english ? '${widget.label} help' : '${widget.label}说明',
            ),
          ),
        ),
      ),
    );
  }
}

class HelpLabel extends StatelessWidget {
  const HelpLabel(
    this.title,
    this.explanation, {
    super.key,
    required this.style,
    this.helpKey,
  });
  final String title, explanation;
  final TextStyle style;
  final Key? helpKey;
  @override
  Widget build(BuildContext context) => explanation.isEmpty
      ? Text(title, style: style)
      : Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                title,
                style: style,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ContextHelp(key: helpKey, label: title, message: explanation),
          ],
        );
}
