import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ble/guide_link.dart';
import '../theme.dart';
import '../widgets/brand.dart';
import '../trek/trek_summary.dart';
import 'summary_screen.dart';

/// Shown the moment the leader ends a trek: the same sunrise, summit flag and
/// fireworks the Guide's display switches to, with what the phone saw of the
/// trek. The per-hiker detail is one tap away, in the summary from the SD log.
class TrekCompleteScreen extends StatefulWidget {
  const TrekCompleteScreen({super.key, required this.result});

  final TrekResult result;

  @override
  State<TrekCompleteScreen> createState() => _TrekCompleteScreenState();
}

class _TrekCompleteScreenState extends State<TrekCompleteScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 6),
    )..repeat();
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.result;
    final link = GuideLink.instance;

    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 300,
            child: Stack(
              fit: StackFit.expand,
              children: [
                RepaintBoundary(
                  child: CustomPaint(painter: SummitPainter(_anim)),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Trek complete',
                          style: TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                            shadows: [
                              Shadow(blurRadius: 8, color: Color(0x66000000)),
                            ],
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          // Only claimed when it is true: this is a safety app.
                          r.everyoneHome
                              ? 'Everyone reached the end. Well done.'
                              : 'Well done, team.',
                          style: const TextStyle(
                            fontSize: 14,
                            color: Colors.white,
                            fontWeight: FontWeight.w500,
                            shadows: [
                              Shadow(blurRadius: 6, color: Color(0x66000000)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // The mark sits opposite the heading, clear of the flag the
                // painter plants in the middle of the ridge.
                const Positioned(
                  top: 14,
                  right: 16,
                  child: SafeArea(child: BrandEmblem(size: 58, opacity: 0.9)),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
              children: [
                Text(
                  r.trekNo > 0
                      ? 'Trek ${r.trekNo} · ${r.trailName}'
                      : r.trailName,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 14),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Tile(
                        icon: Icons.timer_outlined,
                        value: r.elapsed == null
                            ? '--'
                            : formatDuration(r.elapsed!.inMilliseconds),
                        label: 'on the trail',
                        colour: TrekColors.guide,
                      ),
                      const SizedBox(width: 10),
                      _Tile(
                        icon: Icons.flag_outlined,
                        value: r.hikers == 0
                            ? '--'
                            : '${r.finished}/${r.hikers}',
                        label: 'reached the end',
                        colour: TrekColors.trail,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Tile(
                        icon: Icons.sos_outlined,
                        value: '${r.sosAlerts}',
                        label: r.sosAlerts == 1 ? 'SOS alert' : 'SOS alerts',
                        colour: r.sosAlerts > 0
                            ? TrekColors.sos
                            : TrekColors.trail,
                      ),
                      const SizedBox(width: 10),
                      _Tile(
                        icon: Icons.alt_route,
                        value: '${r.offTrailAlerts}',
                        label: 'off-trail alerts',
                        colour: r.offTrailAlerts > 0
                            ? TrekColors.drift
                            : TrekColors.trail,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Counted live on this phone. The full summary -- per hiker, '
                  'from the Guide\'s SD log -- has distance, silences and '
                  'battery too.',
                  style: TextStyle(
                    fontSize: 12,
                    color: TrekColors.stale,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Done'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: link.sdReady ? () => _summary(context) : null,
                      icon: const Icon(Icons.insights),
                      label: const Text('Full summary'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Opens on top of this screen; backing out of the summary lands here.
  Future<void> _summary(BuildContext context) async {
    // Give the Guide a moment to write TREK_END and close the file.
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (!mounted) return;
    await openTrekSummary(this.context, trekNo: widget.result.trekNo);
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.icon,
    required this.value,
    required this.label,
    required this.colour,
  });

  final IconData icon;
  final String value;
  final String label;
  final Color colour;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: colour),
              const SizedBox(height: 8),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: monoDigits.copyWith(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: colour,
                  ),
                ),
              ),
              Text(
                label,
                style: const TextStyle(fontSize: 12, color: TrekColors.textDim),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Sunrise over two ranges with a flag on the summit and fireworks, drawn
/// from the same ridge outlines as the Guide's display so the two match.
class SummitPainter extends CustomPainter {
  SummitPainter(this.t) : super(repaint: t);

  final Animation<double> t;

  static const _back = [
    0,
    150,
    40,
    118,
    78,
    136,
    122,
    92,
    162,
    124,
    204,
    98,
    246,
    132,
    288,
    104,
    320,
    126,
  ];
  static const _front = [
    0,
    192,
    52,
    160,
    96,
    180,
    150,
    116,
    204,
    166,
    252,
    146,
    292,
    174,
    320,
    160,
  ];

  Path _ridge(List<int> pts, Size size, double bottom) {
    final sx = size.width / 320, sy = size.height / 200;
    final p = Path()..moveTo(0, bottom);
    for (var i = 0; i < pts.length; i += 2) {
      p.lineTo(pts[i] * sx, pts[i + 1] * sy);
    }
    return p
      ..lineTo(size.width, bottom)
      ..close();
  }

  /// The snow: the ridge clipped to a band just under its crests.
  void _snow(Canvas c, Path ridge, List<int> pts, Size size, Color colour) {
    final sy = size.height / 200;
    c.save();
    c.clipPath(ridge);
    final snow = Path();
    final sx = size.width / 320;
    snow.moveTo(0, 0);
    for (var i = 0; i < pts.length; i += 2) {
      final y = pts[i + 1] * sy;
      snow.lineTo(pts[i] * sx, y + (y < 130 * sy ? 14 * sy : 0));
    }
    snow
      ..lineTo(size.width, 0)
      ..close();
    c.drawPath(snow, Paint()..color = colour);
    c.restore();
  }

  @override
  void paint(Canvas c, Size size) {
    final w = size.width, h = size.height;
    c.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF3C6EC8), Color(0xFFE8A86A), Color(0xFFF7C37A)],
          stops: [0, 0.75, 1],
        ).createShader(Offset.zero & size),
    );

    // The sun, rising a little over the loop.
    final phase = t.value;
    final sunY = h * (0.62 - 0.03 * math.sin(phase * 2 * math.pi));
    c.drawCircle(
      Offset(w * 0.82, sunY),
      w * 0.09,
      Paint()..color = const Color(0xFFFFD678),
    );

    final back = _ridge(_back, size, h);
    c.drawPath(back, Paint()..color = const Color(0xFF76608C));
    _snow(c, back, _back, size, const Color(0xFFFFECE1));
    final front = _ridge(_front, size, h);
    c.drawPath(front, Paint()..color = const Color(0xFF343250));
    _snow(c, front, _front, size, const Color(0xFFFFFAF5));

    // Fireworks: three bursts on staggered cycles.
    for (var b = 0; b < 3; b++) {
      final local = (phase * 3 + b / 3) % 1.0;
      final rnd = math.Random(b * 7 + (phase * 3 + b / 3).floor());
      final centre = Offset(
        w * (0.45 + 0.45 * rnd.nextDouble()),
        h * (0.22 + 0.2 * rnd.nextDouble()),
      );
      final colour = [
        const Color(0xFFFFF066),
        const Color(0xFF7ADCFF),
        const Color(0xFFFF7AA0),
      ][b];
      final fade = (1 - local).clamp(0.0, 1.0);
      final radius = w * 0.14 * Curves.easeOut.transform(local);
      final paint = Paint()..color = colour.withValues(alpha: fade);
      for (var i = 0; i < 16; i++) {
        final a = i * 2 * math.pi / 16;
        final p =
            centre +
            Offset(math.cos(a), math.sin(a)) * radius +
            Offset(0, local * local * h * 0.06);
        c.drawCircle(p, 2.2, paint);
      }
    }

    // The summit flag, waving.
    final sx = w / 320, sy = h / 200;
    final base = Offset(150 * sx, 116 * sy);
    final top = base - Offset(0, 40 * sy);
    c.drawLine(
      base,
      top,
      Paint()
        ..color = Colors.white
        ..strokeWidth = 2,
    );
    final wave = math.sin(phase * 2 * math.pi * 3) * 3 * sy;
    final flag = Path()
      ..moveTo(top.dx + 1, top.dy)
      ..quadraticBezierTo(
        top.dx + 14 * sx,
        top.dy + 2 * sy + wave,
        top.dx + 26 * sx,
        top.dy + 7 * sy,
      )
      ..quadraticBezierTo(
        top.dx + 14 * sx,
        top.dy + 12 * sy - wave,
        top.dx + 1,
        top.dy + 15 * sy,
      )
      ..close();
    c.drawPath(flag, Paint()..color = TrekColors.trail);
  }

  @override
  bool shouldRepaint(SummitPainter old) => false;
}
