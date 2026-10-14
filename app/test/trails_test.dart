import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dishadoot/geo/geo.dart';
import 'package:dishadoot/trails/gpx.dart';
import 'package:dishadoot/trails/packed_trail.dart';
import 'package:dishadoot/trails/simplify.dart';
import 'package:dishadoot/trails/trail_def.dart';

String asset(String name) => File('assets/trails/$name').readAsStringSync();

TrailDef bundled(String file) => TrailDef.fromGpx(
  asset(file),
  fileName: file,
  source: TrailSource.bundled,
  exact: true,
);

void main() {
  group('geo mirror of corridor.cpp', () {
    // These three lengths are what the firmware printed on the Guide's serial
    // for its compiled-in trails. Matching them to the metre is the evidence
    // that the Dart projection is the same arithmetic as the C++ one.
    test('trail lengths match the firmware', () {
      // Raw points, as the firmware holds its compiled trails. TrailDef.points
      // are the quantised copy, which the whole-metre grid makes up to a metre
      // longer -- Valley Loop comes out at 1297 m that way.
      double raw(String f) => trailLengthMeters(parseGpx(asset(f)).points);
      expect(raw('ridge_line.gpx').round(), 1001);
      expect(raw('valley_loop.gpx').round(), 1296);
      expect(raw('switchback.gpx').round(), 739);
    });

    test('quantising a trail barely changes its length', () {
      for (final f in ['ridge_line.gpx', 'valley_loop.gpx', 'switchback.gpx']) {
        final raw = trailLengthMeters(parseGpx(asset(f)).points);
        expect((bundled(f).lengthM - raw).abs(), lessThan(2.0), reason: f);
      }
    });

    test('corridor trips at 100 m and only clears below 80 m', () {
      final trail = bundled('ridge_line.gpx').points;
      final mid = trail[5];
      final c = CorridorTracker();
      GeoPoint east(double m) => fromLocalMeters(m, 0, mid);

      expect(c.update(east(90), trail), isFalse);
      expect(c.update(east(110), trail), isTrue);
      expect(
        c.update(east(90), trail),
        isTrue,
        reason: 'inside the band: hold',
      );
      expect(c.update(east(70), trail), isFalse);
    });

    test('pointAlongTrail walks to the far end and clamps', () {
      final trail = bundled('valley_loop.gpx').points;
      final len = trailLengthMeters(trail);
      final end = pointAlongTrail(trail, len + 500).point;
      expect(
        distanceToSegmentMeters(end, trail.last, trail.last),
        lessThan(0.01),
      );
    });
  });

  group('CRC-32', () {
    test('standard check value', () {
      expect(crc32(ascii.encode('123456789')), 0xCBF43926);
    });

    test('empty input', () {
      expect(crc32(const []), 0);
    });
  });

  group('PackedTrail', () {
    test('round-trips through its canonical bytes', () {
      final p = bundled('switchback.gpx').packed;
      final back = PackedTrail.decode(p.encode())!;
      expect(back.id, p.id);
      expect(back.count, p.count);
    });

    test('quantisation error is under 0.71 m per point', () {
      final original = parseGpx(asset('valley_loop.gpx')).points;
      final decoded = PackedTrail.pack(original).unpack();
      for (var i = 0; i < original.length; i++) {
        final d = toLocalMeters(decoded[i], original[i]);
        expect(d.x * d.x + d.y * d.y, lessThan(0.71 * 0.71));
      }
    });

    test('rejects a malformed buffer', () {
      final bytes = bundled('ridge_line.gpx').packed.encode();
      expect(PackedTrail.decode(bytes.sublist(0, bytes.length - 1)), isNull);
      expect(PackedTrail.decode([1, 2, 3]), isNull);
    });

    test('refuses a trail that reaches past the int16 grid', () {
      expect(
        () => PackedTrail.pack(const [
          GeoPoint(18.5, 73.8),
          GeoPoint(18.9, 73.8),
        ]),
        throwsArgumentError,
      );
    });

    // tests_optional/test_trail_codec pins these same three values for the
    // firmware's compiled-in trails. If the C++ and Dart encoders ever
    // disagree on a single byte, one side of this pair fails.
    test('compiled-trail ids match the firmware', () {
      expect(bundled('ridge_line.gpx').idHex, '89CF4BDA');
      expect(bundled('valley_loop.gpx').idHex, '36017CF4');
      expect(bundled('switchback.gpx').idHex, '7008D652');
    });
  });

  group('Douglas-Peucker', () {
    test('collinear points collapse to the endpoints', () {
      final pts = parseGpx(asset('ridge_line.gpx')).points;
      expect(douglasPeucker(pts, 5), [0, pts.length - 1]);
    });

    test('keeps the corners of an L', () {
      final pts = parseGpx(asset('valley_loop.gpx')).points;
      final kept = douglasPeucker(pts, 5);
      // Start, the two turns, and the end.
      expect(kept, [0, 5, 10, 13]);
    });

    test('simplifyToFit loosens the tolerance until the budget is met', () {
      final pts = parseGpx(asset('synthetic_recording.gpx')).points;
      final r = simplifyToFit(pts, maxPoints: 20, startToleranceM: 1);
      expect(r.keptIndices.length, lessThanOrEqualTo(20));
      expect(r.toleranceM, greaterThan(1));
    });
  });

  group('GPX import', () {
    test('a noisy 1 Hz recording simplifies to a mesh-sized trail', () {
      final t = TrailDef.fromGpx(
        asset('synthetic_recording.gpx'),
        fileName: 'synthetic_recording.gpx',
        source: TrailSource.imported,
      );

      expect(t.recordedPoints, greaterThan(2000));
      expect(t.pointCount, lessThanOrEqualTo(PackedTrail.maxPoints));
      // DP tolerance plus the half-metre grid: nothing a node relies on moved
      // further than this from where the hiker actually walked.
      expect(t.maxErrorM, lessThanOrEqualTo(t.toleranceM + 0.71));
      // ignore: avoid_print
      print(
        'synthetic: ${t.recordedPoints} -> ${t.pointCount} points, '
        'tolerance ${t.toleranceM.toStringAsFixed(1)} m, '
        'max error ${t.maxErrorM.toStringAsFixed(2)} m, '
        '${t.lengthLabel}, ${(t.pointCount / 6).ceil()} mesh frames',
      );
    });

    test('reads a route when there is no track', () {
      const gpx = '''<?xml version="1.0"?>
<gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1">
  <rte><name>Hand drawn</name>
    <rtept lat="18.52" lon="73.85"/><rtept lat="18.53" lon="73.86"/>
  </rte>
</gpx>''';
      final t = parseGpx(gpx);
      expect(t.name, 'Hand drawn');
      expect(t.points.length, 2);
    });

    test('joins track segments and says so', () {
      const gpx = '''<gpx version="1.1"><trk><name>Two parts</name>
<trkseg><trkpt lat="18.52" lon="73.85"/><trkpt lat="18.521" lon="73.85"/></trkseg>
<trkseg><trkpt lat="18.522" lon="73.85"/><trkpt lat="18.523" lon="73.85"/></trkseg>
</trk></gpx>''';
      final t = parseGpx(gpx);
      expect(t.points.length, 4);
      expect(t.notes.single, contains('Joined 2'));
    });

    test('a waypoint-only file is refused with a reason', () {
      const gpx = '<gpx version="1.1"><wpt lat="18.5" lon="73.8"/></gpx>';
      expect(
        () => parseGpx(gpx),
        throwsA(
          isA<GpxException>().having(
            (e) => e.message,
            'message',
            contains('waypoints'),
          ),
        ),
      );
    });

    test('garbage is refused with a reason', () {
      expect(
        () => parseGpx('not xml at all <<<'),
        throwsA(isA<GpxException>()),
      );
      expect(() => parseGpx('<kml></kml>'), throwsA(isA<GpxException>()));
    });

    test('the name falls back to the file name', () {
      const gpx =
          '<gpx version="1.1"><trk><trkseg>'
          '<trkpt lat="18.52" lon="73.85"/><trkpt lat="18.53" lon="73.85"/>'
          '</trkseg></trk></gpx>';
      final t = TrailDef.fromGpx(
        gpx,
        fileName: '/storage/emulated/0/Download/sinhagad_fort-trail.gpx',
        source: TrailSource.imported,
      );
      expect(t.name, 'sinhagad fort trail');
    });

    test('writeGpx output parses back to the same points', () {
      final original = bundled('switchback.gpx').points;
      final back = parseGpx(writeGpx('rt', original)).points;
      expect(back.length, original.length);
      for (var i = 0; i < original.length; i++) {
        expect(back[i].lat, closeTo(original[i].lat, 1e-7));
        expect(back[i].lon, closeTo(original[i].lon, 1e-7));
      }
    });
  });
}
