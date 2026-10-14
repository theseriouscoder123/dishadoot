import 'dart:typed_data';

import '../geo/geo.dart';

/// The one form a trail takes on the wire and in flash, on every device.
///
/// Canonical bytes (all little-endian):
///
///     [originLat:i32 deg*1e7][originLon:i32 deg*1e7][count:u16]
///     then count * [x:i16][y:i16]   -- whole metres east/north of the origin
///
/// The trail's identity is the CRC-32 of exactly those bytes. Every node
/// reports the id of the trail it is checking against, so the Guide can see at
/// a glance that the whole group agrees on where the path is -- two nodes
/// silently checking against different trails is a failure nothing else would
/// catch. Mirrored by trail_codec.cpp in MeshProtocol.
///
/// Whole-metre offsets cost at most 0.71 m of position error (half a metre on
/// each axis). Against a 100 m corridor that is noise, and it is what lets a
/// point fit in 4 bytes and six points fit in one 32-byte mesh frame.
class PackedTrail {
  PackedTrail._(this.originLat7, this.originLon7, this.xy);

  /// Hard ceiling shared with the firmware (MAX_TRAIL_POINTS). Sized so the
  /// decoded trail costs a trail node ~3 KB of RAM and a full distribution is
  /// ~34 mesh frames.
  static const maxPoints = 200;

  /// int16 range. A trail cannot reach further than this from its first point.
  static const maxOffsetM = 32767;

  final int originLat7;
  final int originLon7;

  /// Interleaved x, y.
  final Int16List xy;

  int get count => xy.length ~/ 2;

  GeoPoint get origin => GeoPoint(originLat7 / 1e7, originLon7 / 1e7);

  /// Quantises [points] onto the grid. Throws [ArgumentError] if the trail is
  /// too long or reaches too far -- callers simplify first.
  factory PackedTrail.pack(List<GeoPoint> points) {
    if (points.length < 2) {
      throw ArgumentError('A trail needs at least 2 points');
    }
    if (points.length > maxPoints) {
      throw ArgumentError('${points.length} points; the limit is $maxPoints');
    }
    final lat7 = (points.first.lat * 1e7).round();
    final lon7 = (points.first.lon * 1e7).round();
    final origin = GeoPoint(lat7 / 1e7, lon7 / 1e7);

    final xy = Int16List(points.length * 2);
    for (var i = 0; i < points.length; i++) {
      final l = toLocalMeters(points[i], origin);
      final x = l.x.round();
      final y = l.y.round();
      if (x.abs() > maxOffsetM || y.abs() > maxOffsetM) {
        throw ArgumentError(
          'Point $i is ${(l.x.abs() > l.y.abs() ? l.x : l.y).abs().round()} m '
          'from the start; the limit is $maxOffsetM m',
        );
      }
      xy[i * 2] = x;
      xy[i * 2 + 1] = y;
    }
    return PackedTrail._(lat7, lon7, xy);
  }

  /// Rebuilds from canonical bytes. Returns null on anything malformed.
  static PackedTrail? decode(List<int> bytes) {
    if (bytes.length < 10) return null;
    final v = ByteData.sublistView(Uint8List.fromList(bytes));
    final count = v.getUint16(8, Endian.little);
    if (count < 2 || count > maxPoints || bytes.length != 10 + count * 4) {
      return null;
    }
    final xy = Int16List(count * 2);
    for (var i = 0; i < count * 2; i++) {
      xy[i] = v.getInt16(10 + i * 2, Endian.little);
    }
    return PackedTrail._(
      v.getInt32(0, Endian.little),
      v.getInt32(4, Endian.little),
      xy,
    );
  }

  Uint8List encode() {
    final b = ByteData(10 + count * 4);
    b.setInt32(0, originLat7, Endian.little);
    b.setInt32(4, originLon7, Endian.little);
    b.setUint16(8, count, Endian.little);
    for (var i = 0; i < xy.length; i++) {
      b.setInt16(10 + i * 2, xy[i], Endian.little);
    }
    return b.buffer.asUint8List();
  }

  int get id => crc32(encode());

  /// The trail exactly as a node will reconstruct it. The map and simulator use
  /// this, never the pre-quantisation points, so the phone draws the same path
  /// the nodes are checking against.
  List<GeoPoint> unpack() {
    final o = origin;
    return [
      for (var i = 0; i < count; i++)
        fromLocalMeters(xy[i * 2].toDouble(), xy[i * 2 + 1].toDouble(), o),
    ];
  }

  /// Point [i] as the 4 raw bytes it occupies on the wire.
  void writePoint(int i, ByteData out, int offset) {
    out.setInt16(offset, xy[i * 2], Endian.little);
    out.setInt16(offset + 2, xy[i * 2 + 1], Endian.little);
  }
}

String trailIdHex(int id) => id.toRadixString(16).padLeft(8, '0').toUpperCase();

// ------------------------------------------------------------------- CRC-32

/// IEEE 802.3 CRC-32 (reflected, poly 0xEDB88320, init and final-xor
/// 0xFFFFFFFF) -- the zlib/PNG one. Check value: "123456789" -> 0xCBF43926.
/// Hand-rolled on both sides rather than borrowed from a library, so the phone
/// and the ESP32 are provably running the same arithmetic.
int crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

final Uint32List _crcTable = () {
  final t = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    }
    t[n] = c;
  }
  return t;
}();
