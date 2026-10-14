import 'package:flutter/material.dart';

import '../theme.dart';

/// The DishaDoot emblem. Two files rather than one so a 28 px app-bar mark
/// does not decode a 640 px image on every screen.
class BrandEmblem extends StatelessWidget {
  const BrandEmblem({super.key, this.size = 28, this.opacity = 1});

  final double size;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final small = size <= 96;
    final image = Image.asset(
      small ? 'assets/brand/emblem-sm.png' : 'assets/brand/emblem.png',
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      // The emblem is decoration; a leader who cannot see it loses nothing.
      excludeFromSemantics: true,
    );
    return opacity >= 1 ? image : Opacity(opacity: opacity, child: image);
  }
}

/// The emblem and the wordmark together, the way the logo is printed. The
/// wordmark is gold-on-cream artwork, so it is given its own cream panel
/// instead of being dropped onto the dark field where the blue half of
/// "DishaDoot" would all but disappear.
class BrandLockup extends StatelessWidget {
  const BrandLockup({super.key, this.emblemSize = 200, this.wordmarkWidth = 240});

  final double emblemSize;
  final double wordmarkWidth;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        BrandEmblem(size: emblemSize),
        const SizedBox(height: 18),
        Semantics(
          label: 'DishaDoot',
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            decoration: BoxDecoration(
              // color: TrekColors.cream,
              borderRadius: BorderRadius.circular(14),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x33000000),
                  blurRadius: 18,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: Image.asset(
              'assets/brand/wordmark.png',
              width: wordmarkWidth,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.medium,
              excludeFromSemantics: true,
            ),
          ),
        ),
      ],
    );
  }
}

/// A faint emblem behind a screen's content -- present, but never competing
/// with a number the leader is trying to read.
class BrandWatermark extends StatelessWidget {
  const BrandWatermark({
    super.key,
    required this.child,
    this.size = 220,
    this.opacity = 0.05,
    this.alignment = Alignment.bottomRight,
  });

  final Widget child;
  final double size;
  final double opacity;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: Align(
              alignment: alignment,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: BrandEmblem(size: size, opacity: opacity),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// The emblem as an app-bar leading mark. Sized and padded here so every bar
/// in the app carries it at the same weight.
class BrandLeading extends StatelessWidget {
  const BrandLeading({super.key});

  /// What the surrounding [AppBar] should set as its `leadingWidth`. The
  /// emblem is wider than it is tall, so this has to cover the padding plus
  /// the full width of a 28 px-high mark or the bar squeezes it shorter.
  static const width = 56.0;

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.fromLTRB(14, 8, 8, 8),
    child: BrandEmblem(size: 28),
  );
}
