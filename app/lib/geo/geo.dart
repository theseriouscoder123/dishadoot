import 'dart:math' as math;

/// A line-for-line port of libraries/MeshProtocol/src/corridor.cpp.
///
/// The simulator and the map both have to agree with the firmware about what
/// "100 m off the trail" means, so this is a mirror, not a reimplementation --
/// same projection, same constants, same clamping. If corridor.cpp changes,
/// this file changes with it.

const double earthRadiusM = 6371000.0;
const double _degToRad = math.pi / 180.0;

class GeoPoint {
  const GeoPoint(this.lat, this.lon);

  final double lat;
  final double lon;

  @override
  bool operator ==(Object other) =>
      other is GeoPoint && other.lat == lat && other.lon == lon;

  @override
  int get hashCode => Object.hash(lat, lon);

  @override
  String toString() => '(${lat.toStringAsFixed(6)}, ${lon.toStringAsFixed(6)})';
}

/// Local east/north offset in metres. Named to match the firmware's (x, y).
class LocalXY {
  const LocalXY(this.x, this.y);

  final double x;
  final double y;
}

/// Equirectangular projection around [origin]. Good at trail scale; not for
/// long spans or near the poles -- same caveat as the C++.
LocalXY toLocalMeters(GeoPoint p, GeoPoint origin) {
  final latRad = origin.lat * _degToRad;
  return LocalXY(
    (p.lon - origin.lon) * _degToRad * earthRadiusM * math.cos(latRad),
    (p.lat - origin.lat) * _degToRad * earthRadiusM,
  );
}

GeoPoint fromLocalMeters(double x, double y, GeoPoint origin) {
  final latRad = origin.lat * _degToRad;
  return GeoPoint(
    origin.lat + (y / (earthRadiusM * _degToRad)),
    origin.lon + (x / (earthRadiusM * _degToRad * math.cos(latRad))),
  );
}

double distanceToSegmentMeters(GeoPoint point, GeoPoint a, GeoPoint b) {
  final p = toLocalMeters(point, a);
  final bb = toLocalMeters(b, a);

  final lenSq = bb.x * bb.x + bb.y * bb.y;
  var t = 0.0;
  if (lenSq > 1e-9) {
    t = ((p.x * bb.x + p.y * bb.y) / lenSq).clamp(0.0, 1.0);
  }
  final dx = p.x - t * bb.x;
  final dy = p.y - t * bb.y;
  return math.sqrt(dx * dx + dy * dy);
}

/// Shortest distance to any segment. -1 for an empty trail, as in the C++.
double distanceToTrackMeters(GeoPoint point, List<GeoPoint> trail) {
  if (trail.isEmpty) return -1.0;
  if (trail.length == 1) {
    return distanceToSegmentMeters(point, trail[0], trail[0]);
  }

  var best = distanceToSegmentMeters(point, trail[0], trail[1]);
  for (var i = 1; i + 1 < trail.length; i++) {
    final d = distanceToSegmentMeters(point, trail[i], trail[i + 1]);
    if (d < best) best = d;
  }
  return best;
}

double trailLengthMeters(List<GeoPoint> trail) {
  if (trail.length < 2) return 0.0;
  var total = 0.0;
  for (var i = 0; i + 1 < trail.length; i++) {
    final d = toLocalMeters(trail[i + 1], trail[i]);
    total += math.sqrt(d.x * d.x + d.y * d.y);
  }
  return total;
}

/// Position [distanceM] along the trail, clamped to the ends, together with
/// the unit heading of the segment it lands on.
({GeoPoint point, double hx, double hy}) pointAlongTrail(
  List<GeoPoint> trail,
  double distanceM,
) {
  if (trail.isEmpty) return (point: const GeoPoint(0, 0), hx: 0.0, hy: 1.0);
  if (trail.length == 1) return (point: trail[0], hx: 0.0, hy: 1.0);
  if (distanceM < 0) distanceM = 0;

  var travelled = 0.0;
  for (var i = 0; i + 1 < trail.length; i++) {
    final d = toLocalMeters(trail[i + 1], trail[i]);
    final segLen = math.sqrt(d.x * d.x + d.y * d.y);
    if (segLen < 1e-6) continue;

    final lastSegment = i + 2 == trail.length;
    if (distanceM <= travelled + segLen || lastSegment) {
      var into = distanceM - travelled;
      if (into > segLen) into = segLen;
      final t = into / segLen;
      return (
        point: fromLocalMeters(t * d.x, t * d.y, trail[i]),
        hx: d.x / segLen,
        hy: d.y / segLen,
      );
    }
    travelled += segLen;
  }
  return (point: trail.last, hx: 0.0, hy: 1.0);
}

/// How far along [trail] a position has got, in metres from its start.
///
/// The point is projected onto the nearest segment, so a hiker standing a few
/// metres off the path still has a sensible place in the line. Where a trail
/// doubles back near itself the nearest segment can be the wrong one; with a
/// 100 m corridor that is rare enough to accept, and the figure is only ever
/// shown as a rough "behind / ahead", never acted on.
double distanceAlongTrack(GeoPoint point, List<GeoPoint> trail) {
  if (trail.length < 2) return 0.0;
  var travelled = 0.0, bestAlong = 0.0, bestDist = double.infinity;
  for (var i = 0; i + 1 < trail.length; i++) {
    final seg = toLocalMeters(trail[i + 1], trail[i]);
    final segLen = math.sqrt(seg.x * seg.x + seg.y * seg.y);
    if (segLen < 1e-6) continue;
    final p = toLocalMeters(point, trail[i]);
    var t = (p.x * seg.x + p.y * seg.y) / (segLen * segLen);
    if (t < 0) t = 0;
    if (t > 1) t = 1;
    final dx = p.x - t * seg.x, dy = p.y - t * seg.y;
    final dist = math.sqrt(dx * dx + dy * dy);
    if (dist < bestDist) {
      bestDist = dist;
      bestAlong = travelled + t * segLen;
    }
    travelled += segLen;
  }
  return bestAlong;
}

/// IN_PATH / OUT_PATH with hysteresis: trips above [outThresholdM], only
/// clears below [clearThresholdM]. Between the two it holds its last state.
class CorridorTracker {
  CorridorTracker({this.outThresholdM = 100.0, this.clearThresholdM = 80.0});

  final double outThresholdM;
  final double clearThresholdM;

  bool outOfPath = false;
  double lastDistanceM = 0.0;

  bool update(GeoPoint fix, List<GeoPoint> trail) {
    final dist = distanceToTrackMeters(fix, trail);
    if (dist < 0) return outOfPath; // no trail loaded: hold state
    lastDistanceM = dist;
    if (!outOfPath && dist > outThresholdM) {
      outOfPath = true;
    } else if (outOfPath && dist < clearThresholdM) {
      outOfPath = false;
    }
    return outOfPath;
  }
}
