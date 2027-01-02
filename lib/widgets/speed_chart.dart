import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/meridian_theme.dart';

/// 克制、精密的 60 秒实时速率双线图（无炫彩渐变、无发光特效）。
/// 独立包裹于 RepaintBoundary，与三维旗帜球渲染层完全隔离。
class RealTimeSpeedChart extends StatelessWidget {
  const RealTimeSpeedChart({
    super.key,
    required this.downValues,
    required this.upValues,
    this.height = 92,
    this.version = 0,
  });

  final List<double> downValues;
  final List<double> upValues;
  final double height;
  final int version;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return RepaintBoundary(
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: CustomPaint(
          painter: _SpeedChartPainter(
            down: downValues,
            up: upValues,
            downColor: c.accent,
            upColor: c.uploadLine,
            gridColor: c.hairline,
            labelColor: c.inkMuted,
            version: version,
          ),
        ),
      ),
    );
  }
}

class _SpeedChartPainter extends CustomPainter {
  const _SpeedChartPainter({
    required this.down,
    required this.up,
    required this.downColor,
    required this.upColor,
    required this.gridColor,
    required this.labelColor,
    required this.version,
  });

  final List<double> down;
  final List<double> up;
  final Color downColor;
  final Color upColor;
  final Color gridColor;
  final Color labelColor;
  final int version;

  @override
  void paint(Canvas canvas, Size size) {
    if (down.length < 2 || size.width <= 0 || size.height <= 0) return;

    const topPad = 8.0;
    const bottomPad = 4.0;
    final chartH = size.height - topPad - bottomPad;

    double maxVal = 1024.0; // 最低 1 MB/s 刻度避免静止噪点放大
    for (final v in down) {
      if (v > maxVal) maxVal = v;
    }
    for (final v in up) {
      if (v > maxVal) maxVal = v;
    }
    final ceiling = maxVal * 1.18;

    // 极简水平参考线（3 条）
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 2; i++) {
      final y = topPad + chartH * (i / 2);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    // 顶部刻度标注
    final scaleLabel = ceiling >= 1024
        ? '${(ceiling / 1024).toStringAsFixed(1)} MB/s'
        : '${ceiling.toStringAsFixed(0)} KB/s';
    final tp = TextPainter(
      text: TextSpan(
        text: scaleLabel,
        style: TextStyle(
          fontFamily: 'JetBrainsMono',
          fontSize: 10,
          color: labelColor,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(size.width - tp.width, topPad + 2));
    tp.dispose();

    Path buildLine(List<double> values) {
      final path = Path();
      final stepX = size.width / (values.length - 1);
      for (var i = 0; i < values.length; i++) {
        final x = i * stepX;
        final ratio = (values[i] / ceiling).clamp(0.0, 1.0);
        final y = topPad + chartH * (1 - ratio);
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          final prevX = (i - 1) * stepX;
          final prevRatio = (values[i - 1] / ceiling).clamp(0.0, 1.0);
          final prevY = topPad + chartH * (1 - prevRatio);
          final midX = (prevX + x) / 2;
          path.cubicTo(midX, prevY, midX, y, x, y);
        }
      }
      return path;
    }

    final downPath = buildLine(down);
    final upPath = buildLine(up);

    // 极淡单一纯色填充（非装饰性渐变，仅提升曲线可读性）
    final fillPath = Path.from(downPath)
      ..lineTo(size.width, topPad + chartH)
      ..lineTo(0, topPad + chartH)
      ..close();
    canvas.drawPath(
      fillPath,
      Paint()..color = downColor.withValues(alpha: 0.08),
    );

    // 上行线
    canvas.drawPath(
      upPath,
      Paint()
        ..color = upColor.withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true,
    );

    // 下行主线
    canvas.drawPath(
      downPath,
      Paint()
        ..color = downColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.75
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true,
    );

    // 末端实时点（无发光光晕）
    final lastDownY =
        topPad + chartH * (1 - (down.last / ceiling).clamp(0.0, 1.0));
    canvas.drawCircle(
      Offset(math.max(2, size.width - 2), lastDownY),
      2.6,
      Paint()..color = downColor,
    );
  }

  @override
  bool shouldRepaint(covariant _SpeedChartPainter old) {
    return old.version != version ||
        old.downColor != downColor ||
        old.upColor != upColor ||
        old.gridColor != gridColor ||
        old.labelColor != labelColor ||
        old.down.length != down.length ||
        old.up.length != up.length;
  }
}
