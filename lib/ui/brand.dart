import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../core/theme.dart';
import 'kit.dart';

/// [c], lighter in the middle (a little above it) and darker at the edge.
RadialGradient _lit(Color c) => RadialGradient(
      center: const Alignment(0, -0.12),
      radius: 0.85,
      colors: [
        Color.lerp(c, const Color(0xFFFFFFFF), .12)!,
        c,
        Color.lerp(c, const Color(0xFF000000), .38)!,
      ],
      stops: const [0, .55, 1],
    );

/// The app's calligraphy (the launcher icon's) on its green tile, tinted
/// [glyph]. It's taller than wide: [inset] is its margin top and bottom.
class AppLogoTile extends StatelessWidget {
  final double size;
  final double radius;
  final Color glyph;
  final Color? background;
  final double inset;
  const AppLogoTile({
    super.key,
    this.size = 34,
    this.radius = 9,
    this.glyph = kHeroInk,
    this.background,
    this.inset = 6,
  });

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        padding: EdgeInsets.all(inset),
        // Lit from the middle, as the launcher icon is.
        decoration: BoxDecoration(
          gradient: _lit(background ?? pal(context).hero),
          borderRadius: BorderRadius.circular(radius),
        ),
        child: SvgPicture.asset('assets/brand/rasikh_icon.svg',
            colorFilter: ColorFilter.mode(glyph, BlendMode.srcIn)),
      );
}
