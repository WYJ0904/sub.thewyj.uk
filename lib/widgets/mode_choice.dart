import 'package:material_ui/material_ui.dart';

import '../models/ui_preferences.dart';
import '../theme/meridian_theme.dart';

class ModeChoice extends StatelessWidget {
  const ModeChoice({
    super.key,
    required this.value,
    required this.onChanged,
    required this.prefix,
    required this.reduced,
    this.english = false,
    this.blocked = false,
  });
  final UiMode value;
  final ValueChanged<UiMode> onChanged;
  final String prefix;
  final bool reduced, english, blocked;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: 46 * scale.clamp(1, 2)),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surfaceSubtle,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          children: [
            for (final mode in [UiMode.simple, UiMode.pro])
              Expanded(
                child: Semantics(
                  selected: value == mode,
                  button: true,
                  child: InkWell(
                    key: ValueKey('$prefix-${mode.name}'),
                    borderRadius: BorderRadius.circular(6),
                    onTap: blocked ? null : () => onChanged(mode),
                    child: AnimatedContainer(
                      duration: reduced
                          ? Duration.zero
                          : MeridianMotion.feedback,
                      curve: MeridianMotion.curve,
                      margin: const EdgeInsets.all(2),
                      constraints: BoxConstraints(
                        minHeight: 44 * scale.clamp(1, 2),
                      ),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: value == mode
                            ? c.surfaceRaised
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        mode == UiMode.simple
                            ? (english ? 'Simple' : '简洁')
                            : (english ? 'Pro' : '专业'),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: value == mode
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: value == mode ? c.ink : c.inkMuted,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
