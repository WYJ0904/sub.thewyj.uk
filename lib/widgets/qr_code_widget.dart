import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../theme/meridian_theme.dart';
import 'common_ui.dart';

/// Pure-Dart offline QR code matrix renderer backed by `qr` (BSD-3-Clause).
/// Zero network calls, crisp quiet zone for reliable camera scanning.
class QrCodeView extends StatelessWidget {
  const QrCodeView({
    super.key,
    required this.data,
    this.size = 200,
    this.errorCorrectLevel = QrErrorCorrectLevel.M,
  });

  final String data;
  final double size;
  final int errorCorrectLevel;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    QrImage? qrImage;
    String? err;
    try {
      final qr = QrCode.fromData(
        data: data,
        errorCorrectLevel: errorCorrectLevel,
      );
      qrImage = QrImage(qr);
    } catch (e) {
      err = e.toString();
    }

    if (qrImage == null) {
      return Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.surfaceSubtle,
          borderRadius: BorderRadius.circular(MeridianRadii.md),
          border: Border.all(color: c.hairline),
        ),
        child: Text(
          '内容过长或无法生成二维码\n${err ?? ""}',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11.5, color: c.danger),
        ),
      );
    }

    return Semantics(
      label: '二维码',
      image: true,
      child: Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(MeridianRadii.md),
          border: Border.all(color: c.hairline),
        ),
        child: CustomPaint(
          painter: _QrPainter(qrImage),
          size: Size.square(size - 24),
        ),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.qr);

  final QrImage qr;

  @override
  void paint(Canvas canvas, Size size) {
    final count = qr.moduleCount;
    final moduleSize = size.width / count;
    final paint = Paint()..color = const Color(0xFF111827);

    for (var row = 0; row < count; row++) {
      for (var col = 0; col < count; col++) {
        if (qr.isDark(row, col)) {
          canvas.drawRect(
            Rect.fromLTWH(
              col * moduleSize,
              row * moduleSize,
              moduleSize + 0.25,
              moduleSize + 0.25,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.qr != qr;
}

/// Opens a privacy-aware QR share dialog for a subscription URL or proxy URI.
Future<void> showQrShareDialog(
  BuildContext context, {
  required String title,
  required String data,
  bool sensitive = false,
}) async {
  var revealed = !sensitive;
  await showMeridianModal<void>(
    context: context,
    maxWidth: 360,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setState) {
          final c = MeridianColors.of(ctx);
          return SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
                const SizedBox(height: 14),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 300),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (sensitive && !revealed)
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: c.warnSoft,
                              borderRadius: BorderRadius.circular(MeridianRadii.md),
                              border: Border.all(
                                color: c.warn.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Column(
                              children: [
                                Icon(
                                  Icons.visibility_off_outlined,
                                  color: c.warn,
                                  size: 28,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  '此二维码包含订阅令牌或节点凭据。\n请确认屏幕未在共享或录屏中后点击显示。',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: c.inkBody,
                                    height: 1.45,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                MeridianButton(
                                  label: '确认显示二维码',
                                  primary: true,
                                  compact: true,
                                  onPressed: () => setState(() => revealed = true),
                                ),
                              ],
                            ),
                          )
                        else ...[
                          QrCodeView(data: data, size: 210),
                          const SizedBox(height: 10),
                          Text(
                            '纯本地离线生成（零网络请求）',
                            style: TextStyle(fontSize: 11, color: c.inkMuted),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    MeridianButton(
                      label: '复制内容',
                      icon: Icons.copy,
                      compact: true,
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: data));
                        if (ctx.mounted) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            const SnackBar(content: Text('已复制到剪贴板')),
                          );
                          Navigator.of(ctx).pop();
                        }
                      },
                    ),
                    MeridianButton(
                      label: '关闭',
                      compact: true,
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
    },
  );
}
