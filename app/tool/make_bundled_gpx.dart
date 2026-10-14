// Regenerates assets/trails/*.gpx.
//
//   cd app && dart run tool/make_bundled_gpx.dart
//
// Three files mirror the trails compiled into the firmware (trails.h) point
// for point, so the app can draw them without an upload. The fourth is a
// synthetic 1 Hz recording with GPS noise: it exists to exercise the
// simplification pipeline on something shaped like a real GPX export, and is
// labelled synthetic in its name so nobody mistakes it for surveyed data.
import 'dart:io';
import 'dart:math' as math;

import 'package:dishadoot/geo/geo.dart';
import 'package:dishadoot/trails/gpx.dart';

// ---- copied verbatim from libraries/MeshProtocol/src/trails.h -------------

const ridgeLine = [
  GeoPoint(18.5200, 73.8560),
  GeoPoint(18.5209, 73.8560),
  GeoPoint(18.5218, 73.8560),
  GeoPoint(18.5227, 73.8560),
  GeoPoint(18.5236, 73.8560),
  GeoPoint(18.5245, 73.8560),
  GeoPoint(18.5254, 73.8560),
  GeoPoint(18.5263, 73.8560),
  GeoPoint(18.5272, 73.8560),
  GeoPoint(18.5281, 73.8560),
  GeoPoint(18.5290, 73.8560),
];

const valleyLoop = [
  GeoPoint(18.5200, 73.8560),
  GeoPoint(18.5209, 73.8560),
  GeoPoint(18.5218, 73.8560),
  GeoPoint(18.5227, 73.8560),
  GeoPoint(18.5236, 73.8560),
  GeoPoint(18.5245, 73.8560),
  GeoPoint(18.5245, 73.8569),
  GeoPoint(18.5245, 73.8579),
  GeoPoint(18.5245, 73.8588),
  GeoPoint(18.5245, 73.8598),
  GeoPoint(18.5245, 73.8607),
  GeoPoint(18.5254, 73.8607),
  GeoPoint(18.5263, 73.8607),
  GeoPoint(18.5272, 73.8607),
];

const switchback = [
  GeoPoint(18.5200, 73.8560),
  GeoPoint(18.5205, 73.8567),
  GeoPoint(18.5210, 73.8560),
  GeoPoint(18.5215, 73.8567),
  GeoPoint(18.5220, 73.8560),
  GeoPoint(18.5225, 73.8567),
  GeoPoint(18.5230, 73.8560),
  GeoPoint(18.5235, 73.8567),
  GeoPoint(18.5240, 73.8560),
];

// ---------------------------------------------------------------------------

/// A winding ~3 km climb sampled once a second at walking pace, with the kind
/// of error a phone GPS actually has: a slowly wandering bias (multipath,
/// satellite geometry) plus per-fix jitter. Seeded, so the file is identical
/// every run and the report's numbers are reproducible.
List<GeoPoint> syntheticRecording() {
  const origin = GeoPoint(18.5300, 73.8620);
  final rng = math.Random(20260921);

  double gauss() {
    // Box-Muller.
    final u = 1 - rng.nextDouble();
    final v = rng.nextDouble();
    return math.sqrt(-2 * math.log(u)) * math.cos(2 * math.pi * v);
  }

  // The "true" path, parameterised by t. Sampled by arc length below so the
  // walker moves at a constant speed however the curve bends.
  (double, double) path(double t) => (
    t * 0.55 + 140 * math.sin(t / 210) + 35 * math.sin(t / 47),
    t * 0.80 + 70 * math.sin(t / 130),
  );

  const walkSpeed = 1.25; // m/s
  const targetLength = 3000.0;
  final out = <GeoPoint>[];

  var t = 0.0;
  var (px, py) = path(0);
  var arc = 0.0;
  var nextSample = 0.0;
  var biasX = 0.0, biasY = 0.0;

  while (arc < targetLength) {
    t += 0.05;
    final (x, y) = path(t);
    arc += math.sqrt((x - px) * (x - px) + (y - py) * (y - py));
    px = x;
    py = y;
    if (arc < nextSample) continue;
    nextSample += walkSpeed;

    biasX = biasX * 0.98 + gauss() * 0.35;
    biasY = biasY * 0.98 + gauss() * 0.35;
    out.add(
      fromLocalMeters(
        x + biasX + gauss() * 1.5,
        y + biasY + gauss() * 1.5,
        origin,
      ),
    );
  }
  return out;
}

void main() {
  final dir = Directory('assets/trails')..createSync(recursive: true);

  void write(String file, String name, List<GeoPoint> pts) {
    File('${dir.path}/$file').writeAsStringSync(writeGpx(name, pts));
    stdout.writeln('${dir.path}/$file  ${pts.length} points  "$name"');
  }

  write('ridge_line.gpx', 'Ridge Line', ridgeLine);
  write('valley_loop.gpx', 'Valley Loop', valleyLoop);
  write('switchback.gpx', 'Switchback', switchback);
  write(
    'synthetic_recording.gpx',
    'Synthetic 1Hz Recording',
    syntheticRecording(),
  );
}
