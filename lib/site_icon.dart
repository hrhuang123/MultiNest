import 'dart:typed_data';
import 'package:flutter/material.dart';

import 'favicon.dart';
import 'site.dart';

class SiteIcon extends StatelessWidget {
  const SiteIcon(this.site, {super.key, this.size = 34});
  final Site site;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fallback = ColoredBox(
      color: Color(site.color),
      child: Center(
        child: Text(
          site.name.characters.first.toUpperCase(),
          style: TextStyle(
            color: Colors.white,
            fontSize: size * .51,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).ceil();
    final asset = bundledIcons[site.url.origin];
    Widget render(ImageProvider image) => Image(
      image: ResizeImage.resizeIfNeeded(pixels, null, image),
      fit: BoxFit.contain,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => fallback,
    );
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * .27),
        child: asset != null
            ? render(AssetImage(asset))
            : FutureBuilder<Uint8List?>(
                key: ValueKey(site.url.origin),
                future: FaviconCache.shared.load(site.url),
                builder: (_, snapshot) {
                  final bytes = snapshot.data;
                  return bytes == null ? fallback : render(MemoryImage(bytes));
                },
              ),
      ),
    );
  }
}
