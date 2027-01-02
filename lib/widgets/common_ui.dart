import 'package:material_ui/material_ui.dart';

import '../emoji/emoji.dart';
import '../models/mock_data.dart';
import '../models/ui_preferences.dart';
import '../theme/meridian_theme.dart';

/// 状态语义色映射
Color statusColorOf(MeridianColors c, ProxyDemoState state) => switch (state) {
  ProxyDemoState.connected => c.ok,
  ProxyDemoState.connecting => c.warn,
  ProxyDemoState.switching => c.accent,
  ProxyDemoState.failed => c.danger,
  ProxyDemoState.unknownExit => c.warn,
  ProxyDemoState.disconnected => c.offline,
  ProxyDemoState.offline => c.offline,
};

Color statusSoftColorOf(MeridianColors c, ProxyDemoState state) => switch (state) {
  ProxyDemoState.connected => c.okSoft,
  ProxyDemoState.connecting => c.warnSoft,
  ProxyDemoState.switching => c.accentSoft,
  ProxyDemoState.failed => c.dangerSoft,
  ProxyDemoState.unknownExit => c.warnSoft,
  ProxyDemoState.disconnected => c.surfaceSubtle,
  ProxyDemoState.offline => c.surfaceSubtle,
};

/// 克制圆角按钮（6px/8px，严禁胶囊形按钮），带 90ms scale(0.97) 即时按压反馈。
class MeridianButton extends StatefulWidget {
  const MeridianButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.compact = false,
    this.expand = false,
    this.reducedMotion = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool compact;
  final bool expand;
  final bool reducedMotion;

  @override
  State<MeridianButton> createState() => _MeridianButtonState();
}

class _MeridianButtonState extends State<MeridianButton> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final enabled = widget.onPressed != null;

    Color bg;
    Color fg;
    Color border;

    if (!enabled) {
      bg = c.surfaceSubtle;
      fg = c.inkDisabled;
      border = c.hairline;
    } else if (widget.primary) {
      bg = _pressed
          ? Color.alphaBlend(Colors.black.withValues(alpha: 0.14), c.accent)
          : _hovered
              ? Color.alphaBlend(Colors.white.withValues(alpha: 0.08), c.accent)
              : c.accent;
      fg = c.onAccent;
      border = bg;
    } else if (widget.danger) {
      bg = _pressed || _hovered ? c.dangerSoft : c.surface;
      fg = c.danger;
      border = c.danger.withValues(alpha: 0.45);
    } else {
      bg = _pressed
          ? c.surfaceRaised
          : _hovered
              ? c.surfaceSubtle
              : c.surface;
      fg = c.ink;
      border = _hovered ? c.hairlineStrong : c.hairline;
    }

    final h = widget.compact ? 34.0 : 42.0;
    final px = widget.compact ? 10.0 : 14.0;
    final radius = widget.compact ? MeridianRadii.sm : MeridianRadii.md;
    final disableAnim = widget.reducedMotion ||
        MeridianMotionScope.of(context).isOff;

    Widget content = AnimatedScale(
      scale: (_pressed && !disableAnim) ? 0.97 : 1.0,
      duration: MeridianMotion.duration(context, const Duration(milliseconds: 90)),
      curve: Curves.easeOutCubic,
      child: AnimatedContainer(
        duration: MeridianMotion.duration(context, const Duration(milliseconds: 120)),
        constraints: BoxConstraints(minHeight: h),
        padding: EdgeInsets.symmetric(horizontal: px, vertical: 6),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: border, width: 1),
        ),
        child: Row(
          mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (widget.icon != null) ...[
              Icon(widget.icon, size: widget.compact ? 15 : 17, color: fg),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: widget.compact ? 13 : 14,
                  fontWeight: widget.primary ? FontWeight.w600 : FontWeight.w400,
                  color: fg,
                  height: 1.15,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (widget.expand) {
      content = SizedBox(width: double.infinity, child: content);
    }

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(radius),
          mouseCursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onHover: (v) => setState(() => _hovered = v),
          onHighlightChanged: (v) => setState(() => _pressed = v),
          onTap: widget.onPressed,
          child: content,
        ),
      ),
    );
  }
}

/// 分段模式切换器：规则 / 全局 / 直连（紧凑矩形槽，非胶囊）
class OutboundSegmentControl extends StatelessWidget {
  const OutboundSegmentControl({
    super.key,
    required this.value,
    required this.onChanged,
    this.compact = false,
  });

  final OutboundMode value;
  final ValueChanged<OutboundMode> onChanged;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Container(
      constraints: BoxConstraints(minHeight: compact ? 34 : 40),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.surfaceSubtle,
        borderRadius: BorderRadius.circular(MeridianRadii.md),
        border: Border.all(color: c.hairline, width: 1),
      ),
      child: Row(
        children: [
          for (final mode in OutboundMode.values)
            Expanded(
              child: _SegmentOption(
                label: mode.label,
                selected: mode == value,
                compact: compact,
                onTap: () => onChanged(mode),
              ),
            ),
        ],
      ),
    );
  }
}

class _SegmentOption extends StatelessWidget {
  const _SegmentOption({
    required this.label,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final br = BorderRadius.circular(MeridianRadii.sm - 1);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: br,
          onTap: onTap,
          child: AnimatedContainer(
            duration: MeridianMotion.duration(context),
            curve: Curves.easeOutCubic,
            constraints: BoxConstraints(minHeight: compact ? 28 : 34),
            padding: const EdgeInsets.symmetric(vertical: 4),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? c.surface : Colors.transparent,
              borderRadius: br,
              border: Border.all(
                color: selected ? c.hairlineStrong : Colors.transparent,
                width: 1,
              ),
            ),
            child: Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: compact ? 12.5 : 13.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? c.accent : c.inkBody,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 明确标识“模拟数据”的克制角标
class SimDataBadge extends StatelessWidget {
  const SimDataBadge({super.key, this.compact = false, this.isReal = false});

  final bool compact;
  final bool isReal;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final color = isReal ? c.ok : c.warn;
    final bg = isReal ? c.okSoft : c.warnSoft;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 7,
        vertical: compact ? 2 : 3,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(MeridianRadii.xs),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 1),
      ),
      child: Text(
        isReal ? '真实内核' : '模拟数据',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
          height: 1.05,
        ),
      ),
    );
  }
}

/// 真实运行模式 9 态统一徽标
class RealPhasePill extends StatelessWidget {
  const RealPhasePill({
    super.key,
    required this.label,
    required this.tone,
  });

  final String label;
  final RealPillTone tone;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final fg = switch (tone) {
      RealPillTone.ok => c.ok,
      RealPillTone.accent => c.accent,
      RealPillTone.warn => c.warn,
      RealPillTone.danger => c.danger,
      RealPillTone.muted => c.offline,
    };
    final bg = switch (tone) {
      RealPillTone.ok => c.okSoft,
      RealPillTone.accent => c.accentSoft,
      RealPillTone.warn => c.warnSoft,
      RealPillTone.danger => c.dangerSoft,
      RealPillTone.muted => c.surfaceSubtle,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(MeridianRadii.xs),
        border: Border.all(color: fg.withValues(alpha: 0.28), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6.5,
            height: 6.5,
            decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: fg,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

enum RealPillTone { ok, accent, warn, danger, muted }

/// 代理连接状态语义徽标
class ConnectionStatusPill extends StatelessWidget {
  const ConnectionStatusPill({
    super.key,
    required this.state,
    this.showLabel = true,
  });

  final ProxyDemoState state;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final fg = statusColorOf(c, state);
    final bg = statusSoftColorOf(c, state);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(MeridianRadii.xs),
        border: Border.all(color: fg.withValues(alpha: 0.25), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6.5,
            height: 6.5,
            decoration: BoxDecoration(
              color: fg,
              shape: BoxShape.circle,
            ),
          ),
          if (showLabel) ...[
            const SizedBox(width: 6),
            Text(
              state.label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: fg,
                height: 1.05,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 节点延迟数值徽标（等宽数字，语义配色）
class DelayBadge extends StatelessWidget {
  const DelayBadge({super.key, required this.latencyMs});

  final int latencyMs;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final timeout = latencyMs < 0;
    final fg = timeout
        ? c.danger
        : latencyMs < 120
            ? c.ok
            : latencyMs < 240
                ? c.warn
                : c.danger;
    return Text(
      timeout ? '超时' : '${latencyMs}ms',
      style: monoStyle(
        context,
        size: 12,
        weight: FontWeight.w600,
        color: fg,
      ),
    );
  }
}

/// 桌面键盘快捷键帽
class KeycapHint extends StatelessWidget {
  const KeycapHint(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: c.surfaceSubtle,
        borderRadius: BorderRadius.circular(MeridianRadii.xs),
        border: Border.all(color: c.hairline, width: 1),
      ),
      child: Text(
        text,
        style: monoStyle(context, size: 10.5, color: c.inkMuted, height: 1.1),
      ),
    );
  }
}

/// 细线分组标题
class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.trailing,
  });

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: c.inkMuted,
              letterSpacing: 0.2,
            ),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          trailing!,
        ],
      ],
    );
  }
}

/// 列表行内独立小旗帜（使用经审计的 `flag-icons v7.10.0` 标准 4:3 SVG 资产，
/// 共享统一 RegionRegistry，香港/台湾/澳门/中国严格独立映射，不依赖系统 Emoji 字体）
class MiniFlagSwatch extends StatelessWidget {
  const MiniFlagSwatch({
    super.key,
    required this.code,
    this.width = 24,
    this.height = 16,
  });

  final String code;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return FlagIconWidget(
      code: code,
      width: width,
      height: height,
      borderRadius: 2.5,
      borderColor: c.hairlineStrong.withValues(alpha: 0.65),
    );
  }
}

/// 细线结构容器（替代浮夸阴影大卡片）
class HairlinePanel extends StatelessWidget {
  const HairlinePanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.color,
    this.radius = MeridianRadii.md,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? c.surface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: c.hairline, width: 1),
      ),
      child: child,
    );
  }
}

/// Task 06 双 UI 模式共享分段切换器（「简洁 / 专业」）。
/// 切换仅影响界面信息密度与入口组织，不改变连接、代理、节点或流量状态。
class UiModeToggle extends StatelessWidget {
  const UiModeToggle({
    super.key,
    required this.value,
    required this.onChanged,
    this.compact = false,
    this.reducedMotion = false,
    this.expand = false,
  });

  final UiMode value;
  final ValueChanged<UiMode> onChanged;
  final bool compact;
  final bool reducedMotion;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final duration =
        reducedMotion ? Duration.zero : const Duration(milliseconds: 140);

    Widget buildOption(UiMode mode) {
      final selected = mode == value;
      final br = BorderRadius.circular(MeridianRadii.sm - 1);
      final text = compact ? mode.shortLabel : mode.label;
      final item = Semantics(
        button: true,
        selected: selected,
        label: text,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: br,
            onTap: () => onChanged(mode),
            child: AnimatedContainer(
              duration: duration,
              curve: Curves.easeOutCubic,
              constraints: BoxConstraints(minHeight: compact ? 32 : 40),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 : 12,
                vertical: 4,
              ),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? c.surface : Colors.transparent,
                borderRadius: br,
              ),
              child: Text(
                text,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: compact ? 13 : 14,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? c.accent : c.inkBody,
                  height: 1.1,
                ),
              ),
            ),
          ),
        ),
      );
      return expand ? Expanded(child: item) : item;
    }

    return Semantics(
      label: '界面模式切换',
      child: Container(
        constraints: BoxConstraints(minHeight: compact ? 36 : 44),
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: c.surfaceRaised,
          borderRadius: BorderRadius.circular(MeridianRadii.sm),

        ),
        child: Row(
          mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
          children: [
            buildOption(UiMode.simple),
            const SizedBox(width: 2),
            buildOption(UiMode.pro),
          ],
        ),
      ),
    );
  }
}

/// 统一响应式页面头：窄屏或大字号 DPI 下自动将操作区换行，杜绝横向 Overflow。
class MeridianPageHeader extends StatelessWidget {
  const MeridianPageHeader({
    super.key,
    required this.title,
    this.showSimBadge = true,
    this.isRealMode = false,
    this.leading,
    this.trailing = const [],
  });

  final String title;
  final bool showSimBadge;
  final bool isRealMode;
  final Widget? leading;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < (trailing.length <= 1 ? 330 : 420);
        final titleRow = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading != null) ...[
              leading!,
              const SizedBox(width: 6),
            ],
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            if (showSimBadge) ...[
              const SizedBox(width: 8),
              SimDataBadge(compact: true, isReal: isRealMode),
            ],
          ],
        );

        if (trailing.isEmpty) {
          return titleRow;
        }

        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              titleRow,
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.start,
                children: trailing,
              ),
            ],
          );
        }

        return Row(
          children: [
            Expanded(child: titleRow),
            const SizedBox(width: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: trailing,
            ),
          ],
        );
      },
    );
  }
}

/// 统一克制筛选/页签芯片（用于节点、规则、连接、日志、工具页）。
class MeridianFilterChip extends StatelessWidget {
  const MeridianFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.monospace = false,
    this.labelWidget,
    this.height = 32,
  });

  final String label;
  final Widget? labelWidget;
  final bool selected;
  final VoidCallback onTap;
  final bool monospace;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final br = BorderRadius.circular(MeridianRadii.sm);
    return Semantics(
      button: true,
      selected: selected,
      label: label.isEmpty ? null : label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: br,
          onTap: onTap,
          child: Container(
            constraints: BoxConstraints(minHeight: height),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: selected ? c.accentSoft : c.surface,
              borderRadius: br,
              border: Border.all(
                color: selected ? c.accent : c.hairline,
                width: 1,
              ),
            ),
            child: Center(
              widthFactor: 1.0,
              child: labelWidget ?? Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: monospace
                    ? monoStyle(
                        context,
                        size: 11.5,
                        weight: selected ? FontWeight.w600 : FontWeight.w400,
                        color: selected ? c.accent : c.inkBody,
                      )
                    : TextStyle(
                        fontSize: 12,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                        color: selected ? c.accent : c.inkBody,
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 窄屏防截断的累计上下行流量组件：将下载与上传拆分并确保等宽完整显示。
class TrafficTotalRow extends StatelessWidget {
  const TrafficTotalRow({
    super.key,
    required this.downText,
    required this.upText,
    this.compact = false,
  });

  final String downText;
  final String upText;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '累计下载',
                style: TextStyle(fontSize: 11, color: c.inkMuted),
              ),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  '↓ $downText',
                  maxLines: 1,
                  style: monoStyle(
                    context,
                    size: compact ? 12.5 : 13,
                    weight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '累计上传',
                style: TextStyle(fontSize: 11, color: c.inkMuted),
              ),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  '↑ $upText',
                  maxLines: 1,
                  style: monoStyle(
                    context,
                    size: compact ? 12.5 : 13,
                    weight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 统一自适应弹窗容器：宽屏居中细线对话框，窄屏底部抽屉；兼容减少动效。
Future<T?> showMeridianModal<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double maxWidth = 620,
  double maxHeightFactor = 0.84,
  bool? reducedMotion,
}) {
  final size = MediaQuery.sizeOf(context);
  final useDialog = size.width >= 720;
  final c = MeridianColors.of(context);
  final effectiveReduced =
      reducedMotion ?? MeridianMotionScope.of(context).isReducedOrOff;

  if (useDialog) {
    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black.withValues(alpha: c.isDark ? 0.56 : 0.34),
      transitionDuration:
          effectiveReduced ? Duration.zero : MeridianMotion.modal,
      pageBuilder: (ctx, _, _) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Material(
              color: Colors.transparent,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxWidth,
                  maxHeight: size.height * maxHeightFactor,
                ),
                child: Container(
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(MeridianRadii.lg),
                    border: Border.all(color: c.hairlineStrong, width: 1),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: builder(ctx),
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (ctx, anim, _, child) {
        if (effectiveReduced) return child;
        final curved =
            CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
        return FadeTransition(
          // The route and descendants (including Slider’s overlay) must enter
          // and leave the Windows accessibility tree in the same frame.
          alwaysIncludeSemantics: true,
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  return showModalBottomSheet<T>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    sheetAnimationStyle: effectiveReduced
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: MeridianMotion.layout,
            reverseDuration: MeridianMotion.feedback,
          ),
    builder: (ctx) {
      final bottomInset = MediaQuery.paddingOf(ctx).bottom;
      return Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * maxHeightFactor,
        ),
        padding: EdgeInsets.only(bottom: bottomInset),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(MeridianRadii.lg),
          ),
          border: Border(top: BorderSide(color: c.hairlineStrong, width: 1)),
        ),
        clipBehavior: Clip.antiAlias,
        child: builder(ctx),
      );
    },
  );
}
