import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

/// Official Meridian M3 brand mark rendered verbatim from
/// `assets/branding/meridian-logo.svg` (orbit & network nodes).
/// Preserves exact original proportions, geometry, and palette (#DCE7EF / #102C4B).
class MeridianLogo extends StatelessWidget {
  const MeridianLogo({
    super.key,
    this.size = 28,
    this.semanticLabel = 'Meridian',
  });

  final double size;
  final String semanticLabel;

  static const String assetPath = 'assets/branding/meridian-logo.svg';

  @override
  Widget build(BuildContext context) {
    return SvgPicture.asset(
      assetPath,
      width: size,
      height: size,
      fit: BoxFit.contain,
      semanticsLabel: semanticLabel,
    );
  }
}
