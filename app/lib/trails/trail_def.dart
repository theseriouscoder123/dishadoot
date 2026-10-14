import '../geo/geo.dart';
import 'gpx.dart';
import 'packed_trail.dart';
import 'simplify.dart';

enum TrailSource { bundled, imported }

/// A trail ready to hand to the mesh: simplified, quantised, and carrying the
/// numbers that describe what that cost.
class TrailDef {
  TrailDef._({
    required this.name,
    required this.source,
    required this.fileName,
    required this.packed,
    required this.points,
    required this.recordedPoints,
    required this.toleranceM,
    required this.maxErrorM,
    required this.notes,
    this.description,
    this.attribution,
  }) : lengthM = trailLengthMeters(points);

  /// The Guide stores names in a 20-byte field.
  static const maxWireNameLen = 20;

  final String name;
  final TrailSource source;
  final String fileName;
  final PackedTrail packed;

  /// Decoded from [packed] -- the exact geometry every node will check against.
  final List<GeoPoint> points;

  /// How many points the GPX file had before simplification.
  final int recordedPoints;

  final double toleranceM;

  /// Worst distance between the recorded track and the trail the nodes get.
  final double maxErrorM;

  final double lengthM;
  final List<String> notes;
  final String? description;

  /// Credit line for the geometry, e.g. "© OpenStreetMap contributors".
  final String? attribution;

  /// A bundled trail that exists only to exercise the system -- the ones
  /// compiled into the firmware. Listed apart from real trails.
  bool get isTestTrail => source == TrailSource.bundled && toleranceM == 0;

  int get id => packed.id;
  String get idHex => trailIdHex(id);
  int get pointCount => packed.count;

  String get wireName =>
      name.length <= maxWireNameLen ? name : name.substring(0, maxWireNameLen);

  String get lengthLabel => lengthM >= 1000
      ? '${(lengthM / 1000).toStringAsFixed(2)} km'
      : '${lengthM.round()} m';

  /// Parse, simplify, quantise. Throws [GpxException] with a message fit to
  /// show the leader when the file cannot become a trail.
  ///
  /// [exact] skips simplification entirely. It exists for the bundled copies
  /// of the firmware's compiled-in trails: Ridge Line is eleven collinear
  /// points, which Douglas-Peucker would rightly collapse to two -- and the
  /// trail id would then no longer match the copy already on every node.
  static TrailDef fromGpx(
    String gpx, {
    required String fileName,
    required TrailSource source,
    double toleranceM = 5.0,
    bool exact = false,
  }) {
    final track = parseGpx(gpx);
    final notes = [...track.notes];

    final List<GeoPoint> cleaned;
    final SimplifyResult s;
    if (exact) {
      cleaned = track.points;
      if (cleaned.length > PackedTrail.maxPoints) {
        throw GpxException(
          '${cleaned.length} points is over the '
          '${PackedTrail.maxPoints}-point limit for an exact trail.',
        );
      }
      s = SimplifyResult(
        keptIndices: [for (var i = 0; i < cleaned.length; i++) i],
        toleranceM: 0,
      );
    } else {
      cleaned = dropStationary(track.points);
      if (cleaned.length < 2) {
        throw GpxException('Every point in this track is in the same place.');
      }
      s = simplifyToFit(
        cleaned,
        maxPoints: PackedTrail.maxPoints,
        startToleranceM: toleranceM,
      );
      if (s.toleranceM > toleranceM) {
        notes.add(
          'Needed a ${s.toleranceM.toStringAsFixed(1)} m tolerance to '
          'fit the ${PackedTrail.maxPoints}-point limit.',
        );
      }
    }

    final simplified = [for (final i in s.keptIndices) cleaned[i]];
    final PackedTrail packed;
    try {
      packed = PackedTrail.pack(simplified);
    } on ArgumentError catch (e) {
      throw GpxException('This trail is too large for the mesh: ${e.message}');
    }
    final decoded = packed.unpack();

    return TrailDef._(
      name: track.name ?? _nameFromFile(fileName),
      source: source,
      fileName: fileName,
      packed: packed,
      points: decoded,
      recordedPoints: track.points.length,
      toleranceM: s.toleranceM,
      maxErrorM: maxDeviationMeters(cleaned, decoded, s.keptIndices),
      notes: notes,
      description: track.description,
      attribution: track.author == null ? null : '© ${track.author}',
    );
  }

  static String _nameFromFile(String fileName) {
    var n = fileName.split(RegExp(r'[\\/]')).last;
    final dot = n.lastIndexOf('.');
    if (dot > 0) n = n.substring(0, dot);
    return n.replaceAll(RegExp(r'[_-]+'), ' ').trim();
  }
}
