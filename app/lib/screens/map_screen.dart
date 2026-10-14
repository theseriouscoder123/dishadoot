import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ble/guide_link.dart';
import '../ble/protocol.dart';
import '../geo/geo.dart';
import '../theme.dart';
import '../trails/packed_trail.dart';
import '../trails/trail_def.dart';
import '../trek/hiker_names.dart';
import '../widgets/node_controls_sheet.dart';
import '../widgets/sim_fab.dart';

/// The trail, its corridor and every node, drawn to scale in metres.
///
/// No map tiles: this has to work with no signal, which is the only situation
/// the product exists for. What the leader needs is not the terrain -- they
/// can see that -- but where each hiker is relative to the path and to the
/// corridor edge, and that is geometry the phone already has.
class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen>
    with SingleTickerProviderStateMixin {
  // In initState, not lazily -- see SosBanner for why that matters.
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  /// View state: metres per logical pixel is 1/_scale; _center is the local
  /// point (metres from the trail start) at the middle of the canvas. Null
  /// until the first layout fits the trail.
  double? _scale;

  /// The canvas size the current fit was made for, and whether the leader
  /// has since panned or zoomed. The canvas changes size when the SOS banner
  /// appears; an untouched map re-fits, a map someone has zoomed stays put.
  Size? _fittedSize;
  bool _userMoved = false;
  bool _showLegend = false;
  Offset _center = Offset.zero;
  int? _fittedFor;

  /// The hiker the map is holding in view. Set by itself when an alert comes
  /// in -- the leader should not have to hunt the map for the person in
  /// trouble -- and released by panning, or by the chip.
  int? _following;
  int? _alertSeen;
  bool _focusPending = false;

  double _gestureStartScale = 1;
  Offset _gestureStartCenter = Offset.zero;
  Offset _gestureStartFocal = Offset.zero;

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  void _fit(TrailDef t, Size size) {
    final o = t.points.first;
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (final p in t.points) {
      final l = toLocalMeters(p, o);
      minX = math.min(minX, l.x);
      maxX = math.max(maxX, l.x);
      minY = math.min(minY, l.y);
      maxY = math.max(maxY, l.y);
    }
    // Leave room for the whole 100 m corridor plus a little air.
    const margin = 130.0;
    final w = (maxX - minX) + margin * 2;
    final h = (maxY - minY) + margin * 2;
    _scale = math.min(size.width / w, size.height / h);
    _center = Offset((minX + maxX) / 2, (minY + maxY) / 2);
    _fittedFor = t.id;
    _fittedSize = size;
    _userMoved = false;
  }

  /// Centres on [n] and zooms in enough to see them and the corridor, without
  /// zooming back out if the leader was already closer in.
  void _focusOn(NodeStatus n, TrailDef trail, Size size) {
    final l = toLocalMeters(GeoPoint(n.lat, n.lon), trail.points.first);
    _center = Offset(l.x, l.y);
    const acrossM = 600.0; // the corridor is 100 m wide, so this frames it
    final want = size.shortestSide / acrossM;
    _scale = math.max(_scale ?? want, want).clamp(0.02, 20.0);
    _userMoved = true; // a deliberate view: do not re-fit under it
  }

  /// Whoever the leader most needs to see: an SOS first, then anyone off the
  /// corridor. Null when the group is fine.
  NodeStatus? _alerting(TrekSnapshot? snap) {
    if (snap == null) return null;
    for (final n in snap.nodes) {
      if (n.sos && !n.missing) return n;
    }
    for (final n in snap.nodes) {
      if (n.lostContact) return n;
    }
    for (final n in snap.nodes) {
      if (n.outOfPath && !n.missing) return n;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final link = GuideLink.instance;
    final trail = link.activeTrail;
    final snap = link.snapshot;

    // A new alert takes the map to that hiker; when it clears, the map stays
    // where it is rather than jumping away under the leader's eyes.
    final alert = _alerting(snap);
    if (alert?.id != _alertSeen) {
      _alertSeen = alert?.id;
      if (alert != null && alert.hasFix) {
        _following = alert.id;
        _focusPending = true;
      } else {
        _following = null;
      }
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: const SimFab(),
      body: Column(
        children: [
          _Header(link: link, trail: trail),
          Expanded(
            child: trail == null
                ? _NoTrail(snap: snap)
                : LayoutBuilder(
                    builder: (context, box) {
                      final size = box.biggest;
                      if (_scale == null ||
                          _fittedFor != trail.id ||
                          (!_userMoved && _fittedSize != size)) {
                        _fit(trail, size);
                      }
                      // Keep the followed hiker centred as their position
                      // updates, once the first frame has a size to zoom to.
                      final followed = _following == null
                          ? null
                          : snap?.nodes
                                .where((n) => n.id == _following && n.hasFix)
                                .firstOrNull;
                      if (followed != null) {
                        if (_focusPending) {
                          _focusOn(followed, trail, size);
                          _focusPending = false;
                        } else {
                          final l = toLocalMeters(
                            GeoPoint(followed.lat, followed.lon),
                            trail.points.first,
                          );
                          _center = Offset(l.x, l.y);
                        }
                      }
                      return Stack(
                        children: [
                          GestureDetector(
                            onScaleStart: (d) {
                              _userMoved = true;
                              // Taking hold of the map releases the follow.
                              _following = null;
                              _gestureStartScale = _scale!;
                              _gestureStartCenter = _center;
                              _gestureStartFocal = d.localFocalPoint;
                            },
                            onScaleUpdate: (d) => setState(() {
                              final s = (_gestureStartScale * d.scale).clamp(
                                0.02,
                                20.0,
                              );
                              // Keep the metre under the fingers under the fingers.
                              final focalM = _toMetres(
                                _gestureStartFocal,
                                size,
                                _gestureStartScale,
                                _gestureStartCenter,
                              );
                              _scale = s;
                              _center =
                                  focalM -
                                  Offset(
                                    (d.localFocalPoint.dx - size.width / 2) / s,
                                    -(d.localFocalPoint.dy - size.height / 2) /
                                        s,
                                  );
                            }),
                            onTapUp: (d) =>
                                _tapAt(d.localPosition, size, trail),
                            child: CustomPaint(
                              size: size,
                              painter: _TrailPainter(
                                trail: trail,
                                nodes: snap?.nodes ?? const [],
                                tracks: link.tracks,
                                scale: _scale!,
                                center: _center,
                                pulse: _pulse,
                              ),
                            ),
                          ),
                          Positioned(
                            right: 12,
                            top: 12,
                            child: _MapButton(
                              icon: Icons.fit_screen,
                              tooltip: 'Fit trail',
                              onTap: () => setState(() => _fit(trail, size)),
                            ),
                          ),
                          if (followed != null)
                            Positioned(
                              left: 0,
                              right: 0,
                              // Clear of the simulator button in the corner.
                              bottom: 76,
                              child: Center(
                                child: _FollowChip(
                                  node: followed,
                                  onRelease: () =>
                                      setState(() => _following = null),
                                ),
                              ),
                            ),
                          Positioned(
                            left: 12,
                            top: 12,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _MapButton(
                                  icon: _showLegend
                                      ? Icons.close
                                      : Icons.info_outline,
                                  tooltip: 'What the colours mean',
                                  onTap: () => setState(
                                    () => _showLegend = !_showLegend,
                                  ),
                                ),
                                if (_showLegend) ...[
                                  const SizedBox(height: 8),
                                  const _Legend(),
                                ],
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Offset _toMetres(Offset px, Size size, double scale, Offset center) => Offset(
    center.dx + (px.dx - size.width / 2) / scale,
    center.dy - (px.dy - size.height / 2) / scale,
  );

  void _tapAt(Offset px, Size size, TrailDef trail) {
    final snap = GuideLink.instance.snapshot;
    if (snap == null) return;
    final o = trail.points.first;
    NodeStatus? best;
    var bestD = 28.0; // finger-sized hit radius, in pixels
    for (final n in snap.nodes) {
      if (!n.hasFix || n.missing) continue;
      final l = toLocalMeters(GeoPoint(n.lat, n.lon), o);
      final p = Offset(
        size.width / 2 + (l.x - _center.dx) * _scale!,
        size.height / 2 - (l.y - _center.dy) * _scale!,
      );
      final d = (p - px).distance;
      if (d < bestD) {
        bestD = d;
        best = n;
      }
    }
    if (best != null) NodeControlsSheet.show(context, best);
  }
}

class _TrailPainter extends CustomPainter {
  _TrailPainter({
    required this.trail,
    required this.nodes,
    required this.tracks,
    required this.scale,
    required this.center,
    required this.pulse,
  }) : super(repaint: pulse);

  final TrailDef trail;
  final List<NodeStatus> nodes;
  final Map<int, List<GeoPoint>> tracks;
  final double scale;
  final Offset center;
  final Animation<double> pulse;

  static const outM = 100.0;
  static const clearM = 80.0;

  late Size _size;

  Offset _px(GeoPoint p) {
    final l = toLocalMeters(p, trail.points.first);
    return Offset(
      _size.width / 2 + (l.x - center.dx) * scale,
      _size.height / 2 - (l.y - center.dy) * scale,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    _size = size;
    canvas.clipRect(Offset.zero & size);

    _grid(canvas, size);

    final path = Path();
    final first = _px(trail.points.first);
    path.moveTo(first.dx, first.dy);
    for (final p in trail.points.skip(1)) {
      final o = _px(p);
      path.lineTo(o.dx, o.dy);
    }

    // A stroke with round caps and joins, as wide as the corridor, covers
    // exactly the ground within that distance of the trail -- so these two
    // strokes are the corridor, not an approximation of it. The amber ring
    // between them is the hysteresis band: a node in it keeps whatever state
    // it already had.
    Paint band(double metres, Color c) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = metres * 2 * scale
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = c;

    canvas.drawPath(path, band(outM, TrekColors.drift.withValues(alpha: 0.16)));
    canvas.drawPath(path, band(clearM, TrekColors.bg));
    canvas.drawPath(
      path,
      band(clearM, TrekColors.trail.withValues(alpha: 0.10)),
    );

    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = TrekColors.trail,
    );

    _endpoint(canvas, _px(trail.points.first), 'S');
    _endpoint(canvas, _px(trail.points.last), 'E');

    // Tails first, so every dot sits on top of every tail.
    for (final n in nodes) {
      final t = tracks[n.id];
      if (t == null || t.length < 2 || n.missing) continue;
      final tail = Path();
      final s = _px(t.first);
      tail.moveTo(s.dx, s.dy);
      for (final p in t.skip(1)) {
        final o = _px(p);
        tail.lineTo(o.dx, o.dy);
      }
      canvas.drawPath(
        tail,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round
          ..color = _colour(n).withValues(alpha: 0.35),
      );
    }

    // Guide last, so it is never hidden under a hiker standing next to it.
    final ordered = [...nodes]
      ..sort((a, b) => (a.isGuide ? 1 : 0) - (b.isGuide ? 1 : 0));
    for (final n in ordered) {
      if (!n.hasFix || n.missing) continue;
      _node(canvas, n);
    }
    _labels(canvas, ordered);

    _scaleBar(canvas, size);
    _north(canvas, size);
  }

  Color _colour(NodeStatus n) {
    if (n.sos) return TrekColors.sos;
    if (n.stale) return TrekColors.stale;
    if (n.outOfPath) return TrekColors.drift;
    if (n.isGuide) return TrekColors.guide;
    return TrekColors.trail;
  }

  void _node(Canvas canvas, NodeStatus n) {
    final c = _px(GeoPoint(n.lat, n.lon));
    final colour = _colour(n);

    if (n.sos) {
      final t = pulse.value;
      canvas.drawCircle(
        c,
        10 + t * 26,
        Paint()..color = TrekColors.sos.withValues(alpha: (1 - t) * 0.55),
      );
    }

    const r = 10.0;
    if (n.stale) {
      // Hollow: the last known position, not a live one.
      canvas.drawCircle(c, r, Paint()..color = TrekColors.bg);
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..color = colour,
      );
    } else {
      canvas.drawCircle(c, r + 2, Paint()..color = TrekColors.bg);
      canvas.drawCircle(c, r, Paint()..color = colour);
    }

    _text(
      canvas,
      n.isGuide ? 'G' : '${n.id}',
      c,
      TextStyle(
        color: n.stale ? colour : TrekColors.bg,
        fontSize: 11,
        fontWeight: FontWeight.w800,
      ),
    );
  }

  /// Hikers' names beside their dots. Placed greedily, most urgent first, on
  /// whichever side is free; a name that would land on another label or dot
  /// is left off rather than stacked -- a group bunched at the trailhead would
  /// otherwise be an unreadable pile. Everyone is still named in the list.
  void _labels(Canvas canvas, List<NodeStatus> nodes) {
    const r = 10.0;
    int rank(NodeStatus n) =>
        n.sos ? 0 : (n.outOfPath ? 1 : (n.isGuide ? 3 : 2));
    final shown = nodes.where((n) => n.hasFix && !n.missing).toList()
      ..sort((a, b) => rank(a) - rank(b));

    final taken = <Rect>[
      for (final n in shown)
        Rect.fromCircle(center: _px(GeoPoint(n.lat, n.lon)), radius: r + 2),
    ];
    final bounds = Offset.zero & _size;

    for (final n in shown) {
      final name = HikerNames.instance.nameFor(n.id);
      if (name == null) continue;
      final c = _px(GeoPoint(n.lat, n.lon));
      final tp = TextPainter(
        text: TextSpan(
          text: name,
          style: const TextStyle(
            color: TrekColors.text,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final w = tp.width + 10, h = tp.height + 4;
      final options = [
        Rect.fromLTWH(c.dx + r + 5, c.dy - h / 2, w, h), // right
        Rect.fromLTWH(c.dx - r - 5 - w, c.dy - h / 2, w, h), // left
      ];
      Rect? box;
      for (final o in options) {
        final self = Rect.fromCircle(center: c, radius: r + 2);
        if (!bounds.contains(o.topLeft) || !bounds.contains(o.bottomRight)) {
          continue;
        }
        if (taken.any((t) => t != self && t.overlaps(o))) continue;
        box = o;
        break;
      }
      if (box == null) continue;
      taken.add(box);
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(6)),
        Paint()..color = TrekColors.bg.withValues(alpha: 0.82),
      );
      tp.paint(canvas, Offset(box.left + 5, box.top + 2));
    }
  }

  void _endpoint(Canvas canvas, Offset c, String label) {
    final rect = Rect.fromCenter(center: c, width: 18, height: 18);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      Paint()..color = TrekColors.surfaceHigh,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = TrekColors.trail,
    );
    _text(
      canvas,
      label,
      c,
      const TextStyle(
        color: TrekColors.trail,
        fontSize: 10,
        fontWeight: FontWeight.w800,
      ),
    );
  }

  /// A grid spaced at a round number of metres, chosen so lines stay a
  /// comfortable distance apart at any zoom.
  void _grid(Canvas canvas, Size size) {
    final step = _niceStep(56 / scale);
    final paint = Paint()
      ..color = TrekColors.surfaceHigh.withValues(alpha: 0.6)
      ..strokeWidth = 1;

    final left = center.dx - size.width / 2 / scale;
    final right = center.dx + size.width / 2 / scale;
    final bottom = center.dy - size.height / 2 / scale;
    final top = center.dy + size.height / 2 / scale;

    for (var x = (left / step).floor() * step; x <= right; x += step) {
      final px = size.width / 2 + (x - center.dx) * scale;
      canvas.drawLine(Offset(px, 0), Offset(px, size.height), paint);
    }
    for (var y = (bottom / step).floor() * step; y <= top; y += step) {
      final py = size.height / 2 - (y - center.dy) * scale;
      canvas.drawLine(Offset(0, py), Offset(size.width, py), paint);
    }
  }

  void _scaleBar(Canvas canvas, Size size) {
    // Rounded down, not up: rounding up can make the bar 2.5x its target
    // length and run it under the controls.
    final metres = _niceFloor(size.width * 0.28 / scale);
    final len = metres * scale;
    final y = size.height - 20;
    const x = 16.0;
    final p = Paint()
      ..color = TrekColors.textDim
      ..strokeWidth = 2;
    canvas.drawLine(Offset(x, y), Offset(x + len, y), p);
    canvas.drawLine(Offset(x, y - 5), Offset(x, y + 5), p);
    canvas.drawLine(Offset(x + len, y - 5), Offset(x + len, y + 5), p);
    final label = metres >= 1000
        ? '${(metres / 1000).toStringAsFixed(metres % 1000 == 0 ? 0 : 1)} km'
        : '${metres.round()} m';
    _text(
      canvas,
      label,
      Offset(x + len / 2, y - 12),
      const TextStyle(
        color: TrekColors.textDim,
        fontSize: 11,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  /// Top right, under the fit button: the bottom corner belongs to the
  /// simulator button whenever the simulator is running.
  void _north(Canvas canvas, Size size) {
    final c = Offset(size.width - 36, 84);
    final arrow = Path()
      ..moveTo(c.dx, c.dy - 12)
      ..lineTo(c.dx + 7, c.dy + 6)
      ..lineTo(c.dx, c.dy + 2)
      ..lineTo(c.dx - 7, c.dy + 6)
      ..close();
    canvas.drawPath(arrow, Paint()..color = TrekColors.textDim);
    _text(
      canvas,
      'N',
      c.translate(0, 18),
      const TextStyle(
        color: TrekColors.textDim,
        fontSize: 10,
        fontWeight: FontWeight.w700,
      ),
    );
  }

  /// Largest 1/2/5 x 10^n that does not exceed [raw].
  static double _niceFloor(double raw) {
    if (raw <= 0) return 1;
    final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    for (final f in [5.0, 2.0, 1.0]) {
      if (f * mag <= raw) return f * mag;
    }
    return mag;
  }

  /// Smallest 1/2/5 x 10^n that is at least [raw].
  static double _niceStep(double raw) {
    if (raw <= 0) return 1;
    final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    for (final f in [1.0, 2.0, 5.0, 10.0]) {
      if (raw <= f * mag) return f * mag;
    }
    return 10 * mag;
  }

  void _text(Canvas canvas, String s, Offset centre, TextStyle style) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, centre - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(_TrailPainter old) =>
      old.trail.id != trail.id ||
      old.nodes != nodes ||
      old.scale != scale ||
      old.center != center ||
      old.tracks != tracks;
}

/// Says the map is holding someone in view, and gets out of the way when the
/// leader wants the whole trail back.
class _FollowChip extends StatelessWidget {
  const _FollowChip({required this.node, required this.onRelease});

  final NodeStatus node;
  final VoidCallback onRelease;

  @override
  Widget build(BuildContext context) {
    final colour = node.sos || node.lostContact
        ? TrekColors.sos
        : TrekColors.drift;
    return Material(
      color: TrekColors.surfaceHigh.withValues(alpha: 0.95),
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onRelease,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                node.sos
                    ? Icons.emergency_share
                    : node.lostContact
                    ? Icons.hearing_disabled
                    : Icons.alt_route,
                size: 16,
                color: colour,
              ),
              const SizedBox(width: 8),
              Text(
                'Following ${node.display}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: colour,
                ),
              ),
              const SizedBox(width: 6),
              const Icon(Icons.close, size: 15, color: TrekColors.textDim),
            ],
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.link, required this.trail});

  final GuideLink link;
  final TrailDef? trail;

  @override
  Widget build(BuildContext context) {
    final snap = link.snapshot;
    final nodes = (snap?.nodes ?? const <NodeStatus>[])
        .where((n) => !n.isGuide && !n.missing)
        .toList();
    final synced = nodes.where((n) => n.trailSynced).length;
    final hasIds = snap?.activeTrailId != null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  trail?.name ?? link.trailName,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (trail != null) trail!.lengthLabel,
                    if (trail != null) '${trail!.pointCount} pts',
                    if (hasIds) 'id ${trailIdHex(snap!.activeTrailId!)}',
                  ].join('  ·  '),
                  style: monoDigits.copyWith(
                    fontSize: 11.5,
                    color: TrekColors.stale,
                  ),
                ),
              ],
            ),
          ),
          if (hasIds && nodes.isNotEmpty)
            _SyncChip(
              synced: synced,
              total: nodes.length,
              distributing: snap!.distributing,
            ),
        ],
      ),
    );
  }
}

/// How many nodes are checking against the same trail as the Guide.
class _SyncChip extends StatelessWidget {
  const _SyncChip({
    required this.synced,
    required this.total,
    required this.distributing,
  });

  final int synced;
  final int total;
  final bool distributing;

  @override
  Widget build(BuildContext context) {
    final all = synced == total;
    final c = all ? TrekColors.trail : TrekColors.drift;
    return Tooltip(
      message: all
          ? 'Every node is checking against this trail'
          : 'Some nodes still hold a different trail',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (distributing && !all)
              const Padding(
                padding: EdgeInsets.only(right: 6),
                child: SizedBox(
                  width: 10,
                  height: 10,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: TrekColors.drift,
                  ),
                ),
              )
            else
              Icon(
                all ? Icons.check_circle : Icons.sync_problem,
                size: 14,
                color: c,
              ),
            if (!distributing || all) const SizedBox(width: 5),
            Text(
              '$synced/$total synced',
              style: monoDigits.copyWith(
                color: c,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    Widget row(Color c, String s, {bool ring = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: ring ? null : c,
              borderRadius: BorderRadius.circular(3),
              border: ring ? Border.all(color: c, width: 2) : null,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            s,
            style: const TextStyle(fontSize: 10.5, color: TrekColors.textDim),
          ),
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: TrekColors.surface.withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          row(TrekColors.trail.withValues(alpha: 0.35), 'within 80 m'),
          row(
            TrekColors.drift.withValues(alpha: 0.45),
            '80-100 m: holds state',
          ),
          row(TrekColors.stale, 'no recent contact', ring: true),
        ],
      ),
    );
  }
}

class _MapButton extends StatelessWidget {
  const _MapButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: TrekColors.surface.withValues(alpha: 0.9),
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onTap,
        icon: Icon(icon, size: 20),
      ),
    );
  }
}

class _NoTrail extends StatelessWidget {
  const _NoTrail({required this.snap});

  final TrekSnapshot? snap;

  @override
  Widget build(BuildContext context) {
    final id = snap?.activeTrailId;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.map_outlined, size: 44, color: TrekColors.stale),
            const SizedBox(height: 14),
            const Text(
              "This phone doesn't have the Guide's trail",
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              id == null
                  ? 'Waiting for the Guide to report which trail it is running.'
                  : 'The Guide is running trail id ${trailIdHex(id)}, probably '
                        'uploaded from another phone. Import the same GPX file on '
                        'the Setup tab and the map will appear.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: TrekColors.stale,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
