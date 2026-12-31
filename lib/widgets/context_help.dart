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
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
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
        color: const Color(0xff090909),
        borderRadius: BorderRadius.circular(5),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      textStyle: const TextStyle(
        color: Colors.white,
        fontSize: 14,
        height: 1.45,
      ),
      textAlign: TextAlign.start,
      child: SizedBox.square(
        dimension: 22,
        child: IconButton(
          // Keep the approved 22 × 22 hit area visually transparent.
          style: const ButtonStyle(
            backgroundColor: WidgetStatePropertyAll(Colors.transparent),
            overlayColor: WidgetStatePropertyAll(Colors.transparent),
            shadowColor: WidgetStatePropertyAll(Colors.transparent),
            splashFactory: NoSplash.splashFactory,
          ),
          padding: const EdgeInsets.only(left: 3, bottom: 4),
          alignment: Alignment.centerLeft,
          mouseCursor: SystemMouseCursors.help,
          onPressed: () => tip.currentState?.ensureTooltipVisible(),
          icon: Icon(
            Icons.info_outline_rounded,
            color: c.accent,
            size: 16,
            semanticLabel: '${widget.label}说明',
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
