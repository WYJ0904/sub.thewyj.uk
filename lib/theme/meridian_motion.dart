part of 'meridian_theme.dart';

class MeridianMotionScope extends InheritedWidget {
  const MeridianMotionScope({
    super.key,
    required this.level,
    required super.child,
  });
  final MotionPreference level;
  static MotionPreference of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<MeridianMotionScope>()
          ?.level ??
      (MediaQuery.disableAnimationsOf(context)
          ? MotionPreference.off
          : MotionPreference.full);
  @override
  bool updateShouldNotify(MeridianMotionScope oldWidget) =>
      level != oldWidget.level;
}

/// Clip the actual contents in both directions. A closed group owns no
/// controls, tickers or focus targets after its final frame.
class MeridianReveal extends StatefulWidget {
  const MeridianReveal({
    super.key,
    required this.open,
    required this.builder,
    this.reduced = false,
  });
  final bool open, reduced;
  final Widget Function() builder;
  @override
  State<MeridianReveal> createState() => _MeridianRevealState();
}

class _MeridianRevealState extends State<MeridianReveal>
    with SingleTickerProviderStateMixin {
  late final progress = AnimationController(
    vsync: this,
    value: widget.open ? 1 : 0,
    duration: MeridianMotion.layout,
  )..addStatusListener(finished);
  late final size = progress.drive(
    CurveTween(curve: const Cubic(.3, .08, .35, 1)),
  );
  bool systemReduced = false;
  bool get instant => systemReduced || widget.reduced;
  void finished(AnimationStatus status) {
    if (!instant && status == AnimationStatus.dismissed && mounted) {
      setState(() {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    systemReduced = MediaQuery.disableAnimationsOf(context);
    if (instant) progress.value = widget.open ? 1 : 0;
  }

  @override
  void didUpdateWidget(MeridianReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (instant) {
      progress.value = widget.open ? 1 : 0;
    } else if (oldWidget.open != widget.open) {
      if (widget.open) {
        progress.forward();
      } else {
        progress.reverse();
      }
    }
  }

  @override
  void dispose() {
    progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.open && progress.isDismissed) return const SizedBox.shrink();
    return SizeTransition(
      sizeFactor: size,
      alignment: Alignment.topCenter,
      child: ExcludeSemantics(
        excluding: !widget.open,
        child: ExcludeFocus(
          excluding: !widget.open,
          child: IgnorePointer(ignoring: !widget.open, child: widget.builder()),
        ),
      ),
    );
  }
}

/// Keep the tab row mounted. Only user navigation starts a new transition.
/// No duplicate outgoing listeners or inputs are mounted during the change.
class MeridianPanelMotion extends StatefulWidget {
  const MeridianPanelMotion({
    super.key,
    required this.view,
    required this.child,
  });
  final Object view;
  final Widget child;
  @override
  State<MeridianPanelMotion> createState() => _MeridianPanelMotionState();
}

class _MeridianPanelMotionState extends State<MeridianPanelMotion>
    with SingleTickerProviderStateMixin {
  late final progress = AnimationController(
    vsync: this,
    value: 1,
    duration: MeridianMotion.layout,
  );
  late final eased = progress.drive(CurveTween(curve: MeridianMotion.curve));
  late final offset = eased.drive(Tween<double>(begin: 8, end: 0));
  late final opacity = eased.drive(Tween<double>(begin: .64, end: 1));
  MotionPreference level = MotionPreference.full;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    level = MeridianMotionScope.of(context);
    progress.duration = level == MotionPreference.reduced
        ? MeridianMotion.reducedFeedback
        : MeridianMotion.layout;
    if (level.isReducedOrOff) progress.value = 1;
  }

  @override
  void didUpdateWidget(MeridianPanelMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.view != widget.view && !level.isOff) {
      progress.forward(from: 0);
    }
  }

  @override
  void dispose() {
    progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: progress,
    child: widget.child,
    builder: (context, child) => Transform.translate(
      offset: Offset(0, level.isReducedOrOff ? 0 : offset.value),
      child: FadeTransition(opacity: opacity, child: child),
    ),
  );
}

/// A stationary tint for mouse, touch and keyboard activation. Quick clicks
/// finish their press phase before returning to rest.
class _MeridianPressFactory extends InteractiveInkFeatureFactory {
  const _MeridianPressFactory();
  @override
  InteractiveInkFeature create({
    required MaterialInkController controller,
    required RenderBox referenceBox,
    required Offset position,
    required Color color,
    required TextDirection textDirection,
    bool containedInkWell = false,
    RectCallback? rectCallback,
    BorderRadius? borderRadius,
    ShapeBorder? customBorder,
    double? radius,
    VoidCallback? onRemoved,
  }) {
    return _MeridianPress(
      controller: controller,
      referenceBox: referenceBox,
      color: color,
      bounds: rectCallback,
      corners: borderRadius ?? BorderRadius.circular(6),
      customBorder: customBorder,
      direction: textDirection,
      onRemoved: onRemoved,
    );
  }
}

class _MeridianPress extends InteractiveInkFeature {
  _MeridianPress({
    required super.controller,
    required super.referenceBox,
    required super.color,
    required this.bounds,
    required this.corners,
    required super.customBorder,
    required this.direction,
    super.onRemoved,
  }) {
    controller.addInkFeature(this);
    strength
      ..addListener(controller.markNeedsPaint)
      ..addStatusListener(status)
      ..forward();
  }
  final RectCallback? bounds;
  final BorderRadius corners;
  final TextDirection direction;
  bool released = false;
  late final strength = AnimationController(
    vsync: controller.vsync,
    duration: const Duration(milliseconds: 70),
    reverseDuration: MeridianMotion.feedback,
  );
  void status(AnimationStatus state) {
    if (state == AnimationStatus.completed && released) strength.reverse();
    if (state == AnimationStatus.dismissed) dispose();
  }

  @override
  void confirm() {
    released = true;
    if (strength.isCompleted) strength.reverse();
  }

  @override
  void cancel() {
    if (strength.value == 0) {
      dispose();
    } else {
      strength.reverse();
    }
  }

  @override
  void paintFeature(Canvas canvas, Matrix4 transform) {
    final rect = bounds?.call() ?? (Offset.zero & referenceBox.size);
    final paint = Paint()
      ..color = color.withValues(alpha: color.a * strength.value);
    canvas.save();
    canvas.transform(transform.storage);
    if (customBorder == null) {
      canvas.drawRRect(corners.toRRect(rect), paint);
    } else {
      canvas.drawPath(
        customBorder!.getOuterPath(rect, textDirection: direction),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  void dispose() {
    strength.dispose();
    super.dispose();
  }
}

/// The native switch retains hit testing, focus, semantics and dragging.
/// For a discrete value change paint the thumb and rail on one timeline.
/// A drag is already continuous, so do not replay it after release.
class MeridianSwitchMotion extends StatefulWidget {
  const MeridianSwitchMotion({super.key, required this.control});
  final Switch control;
  @override
  State<MeridianSwitchMotion> createState() => _MeridianSwitchMotionState();
}

class _MeridianSwitchMotionState extends State<MeridianSwitchMotion> {
  Offset? down;
  bool dragged = false;
  @override
  Widget build(BuildContext context) {
    final control = widget.control;
    final c = MeridianColors.of(context);
    final off = control.inactiveTrackColor ?? c.surfaceRaised;
    final on = control.activeTrackColor ?? c.accent;
    final destination = control.value ? 1.0 : 0.0;
    final level = MeridianMotionScope.of(context);
    return Listener(
      onPointerDown: (e) {
        down = e.position;
        dragged = false;
      },
      onPointerMove: (e) {
        if (down != null && (e.position.dx - down!.dx).abs() > 8) {
          dragged = true;
        }
      },
      onPointerUp: (_) {
        down = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          dragged = false;
        });
      },
      onPointerCancel: (_) {
        down = null;
        dragged = false;
      },
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: destination),
        duration: dragged || level.isOff
            ? Duration.zero
            : level == MotionPreference.reduced
            ? MeridianMotion.reducedFeedback
            : MeridianMotion.layout,
        curve: const Cubic(.3, .08, .35, 1),
        child: control,
        builder: (context, t, child) {
          final moving = level.isReducedOrOff || t != destination;
          if (level.isOff) t = destination;
          final diameter = 16 + 8 * t;
          return Stack(
            alignment: Alignment.center,
            children: [
              Opacity(
                opacity: moving ? 0 : 1,
                alwaysIncludeSemantics: true,
                child: child,
              ),
              if (moving)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        width: 52,
                        height: 32,
                        decoration: BoxDecoration(
                          color: Color.lerp(off, on, t),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Stack(
                          children: [
                            PositionedDirectional(
                              start: 16 + 20 * t - diameter / 2,
                              top: (32 - diameter) / 2,
                              child: Container(
                                width: diameter,
                                height: diameter,
                                decoration: BoxDecoration(
                                  color: Color.lerp(
                                    control.inactiveThumbColor ?? c.inkMuted,
                                    control.activeThumbColor ?? c.onAccent,
                                    t,
                                  ),
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
