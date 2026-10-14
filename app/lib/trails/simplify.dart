import 'dart:math' as math;

import '../geo/geo.dart';

/// Douglas-Peucker line simplification, run in local metres.
///
/// A recorded GPX track logs a point every second or so -- thousands per
/// trail, most of them redundant on any straight stretch. Douglas-Peucker keeps
/// only the points needed to stay within [toleranceM] of the original line,
/// which is exactly the guarantee the corridor check needs: a node judged
/// against the simplified trail is never more than [toleranceM] wrong about
/// where the real path was.
///
/// Iterative rather than recursive: a 10 000-point recording must not be able
/// to blow the stack.
List<int> douglasPeucker(List<GeoPoint> points, double toleranceM) {
  final n = points.length;
  if (n <= 2) return [for (var i = 0; i < n; i++) i];

  // Project once. Every distance below is then plain 2D arithmetic.
  final origin = points.first;
  final xs = List<double>.filled(n, 0);
  final ys = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final l = toLocalMeters(points[i], origin);
    xs[i] = l.x;
    ys[i] = l.y;
  }

  final keep = List<bool>.filled(n, false);
  keep[0] = true;
  keep[n - 1] = true;

  final stack = <(int, int)>[(0, n - 1)];
  while (stack.isNotEmpty) {
    final (a, b) = stack.removeLast();
    if (b - a < 2) continue;

    var worst = -1.0;
    var worstIdx = -1;
    for (var i = a + 1; i < b; i++) {
      final d = _segDist(xs[i], ys[i], xs[a], ys[a], xs[b], ys[b]);
      if (d > worst) {
        worst = d;
        worstIdx = i;
      }
    }
    if (worst > toleranceM) {
      keep[worstIdx] = true;
      stack.add((a, worstIdx));
      stack.add((worstIdx, b));
    }
  }

  return [
    for (var i = 0; i < n; i++)
      if (keep[i]) i,
  ];
}

double _segDist(
  double px,
  double py,
  double ax,
  double ay,
  double bx,
  double by,
) {
  final dx = bx - ax;
  final dy = by - ay;
  final lenSq = dx * dx + dy * dy;
  var t = 0.0;
  if (lenSq > 1e-9) {
    t = (((px - ax) * dx + (py - ay) * dy) / lenSq).clamp(0.0, 1.0);
  }
  final ex = px - (ax + t * dx);
  final ey = py - (ay + t * dy);
  return math.sqrt(ex * ex + ey * ey);
}

/// Drops consecutive points closer than [minSpacingM]. A GPS standing still
/// at a viewpoint logs hundreds of near-identical fixes; they add nothing but
/// work for Douglas-Peucker.
List<GeoPoint> dropStationary(
  List<GeoPoint> points, {
  double minSpacingM = 0.5,
}) {
  if (points.length < 2) return List.of(points);
  final out = <GeoPoint>[points.first];
  for (var i = 1; i < points.length; i++) {
    final d = toLocalMeters(points[i], out.last);
    if (math.sqrt(d.x * d.x + d.y * d.y) >= minSpacingM) out.add(points[i]);
  }
  // Never lose the true end of the trail.
  if (out.last != points.last) out.add(points.last);
  return out;
}

class SimplifyResult {
  const SimplifyResult({required this.keptIndices, required this.toleranceM});

  /// Indices into the (de-duplicated) input, first and last always included.
  final List<int> keptIndices;

  /// The tolerance that finally produced a trail within the point budget.
  final double toleranceM;
}

/// Simplifies at [startToleranceM], and if that still leaves too many points
/// for the mesh, loosens the tolerance until it fits. The tolerance actually
/// used is reported, so an import that had to be squeezed hard says so rather
/// than hiding it.
SimplifyResult simplifyToFit(
  List<GeoPoint> points, {
  required int maxPoints,
  double startToleranceM = 5.0,
}) {
  var tol = startToleranceM;
  var kept = douglasPeucker(points, tol);
  while (kept.length > maxPoints) {
    tol *= 1.25;
    kept = douglasPeucker(points, tol);
  }
  return SimplifyResult(keptIndices: kept, toleranceM: tol);
}

/// The honest error figure: for every original point, its distance from the
/// segment that replaced it in [simplified], taking the maximum. [keptIndices]
/// maps each simplified vertex back to its index in [original].
///
/// Measured against the final, quantised trail -- so it includes both the
/// simplification and the whole-metre rounding, which is the error a node
/// actually lives with.
double maxDeviationMeters(
  List<GeoPoint> original,
  List<GeoPoint> simplified,
  List<int> keptIndices,
) {
  var worst = 0.0;
  for (var s = 0; s + 1 < keptIndices.length; s++) {
    final a = simplified[s];
    final b = simplified[s + 1];
    for (var i = keptIndices[s]; i <= keptIndices[s + 1]; i++) {
      final d = distanceToSegmentMeters(original[i], a, b);
      if (d > worst) worst = d;
    }
  }
  return worst;
}
