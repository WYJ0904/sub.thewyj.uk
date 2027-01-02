import 'context_help.dart';

import 'package:material_ui/material_ui.dart';

import '../core/mihomo_models.dart';
import '../core/ui_terminology.dart';
import '../theme/meridian_theme.dart';

class HomeAction extends StatelessWidget {
  const HomeAction(this.label, this.icon, this.onTap, {super.key});
  final String label;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: label,
    icon: Icon(icon, size: 20),
    color: MeridianColors.of(context).inkMuted,
    onPressed: onTap,
    style: IconButton.styleFrom(
      minimumSize: const Size.square(44),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
  );
}

class AccessRow extends StatelessWidget {
  const AccessRow({
    super.key,
    required this.label,
    required this.icon,
    required this.value,
    required this.onTap,
    this.detail = '',
    this.help = '',
    this.pending = false,
  });
  final String label, detail, help;
  final IconData icon;
  final bool value, pending;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final tap = pending ? null : onTap;
    final control = InkWell(
      onTap: tap,
      borderRadius: BorderRadius.circular(6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Row(
          children: [
            Icon(icon, size: 20, color: c.inkMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  HelpLabel(
                    label,
                    help,
                    style: TextStyle(color: c.ink, fontSize: 15),
                  ),
                  if (detail.isNotEmpty)
                    Text(
                      detail,
                      style: TextStyle(
                        color: c.inkMuted,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                ],
              ),
            ),
            if (pending)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: c.accent,
                  ),
                ),
              ),
            ExcludeFocus(
              child: MeridianSwitchMotion(
                control: Switch(
                  value: value,
                  onChanged: tap == null ? null : (_) => tap(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return help.isEmpty ? MergeSemantics(child: control) : control;
  }
}

class RouteModeControl extends StatelessWidget {
  const RouteModeControl({
    super.key,
    required this.value,
    required this.onChange,
    this.simple = false,
  });
  final MihomoMode value;
  final ValueChanged<MihomoMode>? onChange;
  final bool simple;
  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Semantics(
      label: '代理模式',
      child: Material(
        color: c.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 46),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: AnimatedAlign(
                  duration: MeridianMotion.duration(context),
                  curve: MeridianMotion.curve,
                  alignment: Alignment(value.index - 1.0, 0),
                  child: FractionallySizedBox(
                    widthFactor: 1 / 3,
                    heightFactor: 1,
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: c.isDark ? c.hairlineStrong : c.canvas,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  for (final m in MihomoMode.values)
                    Expanded(
                      child: Semantics(
                        selected: value == m,
                        button: true,
                        child: InkWell(
                          onTap: onChange == null ? null : () => onChange!(m),
                          borderRadius: BorderRadius.circular(6),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 46),
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 8,
                                ),
                                child: Text(
                                  UiTerminology.outboundMode(
                                    m,
                                    simple: simple,
                                  ),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: value == m
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: value == m ? c.ink : c.inkMuted,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
