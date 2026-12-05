import 'package:flutter/material.dart';

import 'models.dart';

/// Üye simgesi. Kız çocuğu simgeleri (🧕🎀, 👧🎀) annenin simgesinden ayrılsın diye
/// biraz küçük çizilir ve köşesine pembe fiyonk rozeti konur. 15 yaş altı simgelerinde rozet 🌱.
class MemberIcon extends StatelessWidget {
  final String icon;
  final double size;
  const MemberIcon(this.icon, {super.key, this.size = 22});

  @override
  Widget build(BuildContext context) {
    final badge = icon == girlScarf || icon == girlPlain ? '🎀' : (kidIcons.contains(icon) ? '🌱' : null);
    if (badge == null) return Text(icon, style: TextStyle(fontSize: size));
    final base = icon.replaceAll(badge, '');
    return SizedBox(
      width: size * 1.35,
      height: size * 1.35,
      child: Stack(clipBehavior: Clip.none, children: [
        Align(alignment: Alignment.center, child: Text(base, style: TextStyle(fontSize: size * 0.82))),
        Positioned(right: 0, bottom: 0, child: Text(badge, style: TextStyle(fontSize: size * 0.48))),
      ]),
    );
  }
}
