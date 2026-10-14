import 'dart:typed_data';

import 'packed_trail.dart';

/// Dart twin of mesh::TrailAssembler (trail_codec.cpp). The simulator runs
/// every simulated Guide and node through this, so the reassembly rules the
/// app is tested against are the firmware's rules: chunks in any order, any
/// number of times, a repeated BEGIN keeps progress, a different id starts
/// over, and nothing counts until the CRC matches.
class TrailAssembler {
  int? _id;
  int _count = 0;
  int _lat7 = 0;
  int _lon7 = 0;
  Int16List _xy = Int16List(0);
  List<bool> _have = const [];
  int _received = 0;

  bool get active => _id != null;
  int? get id => _id;
  int get expected => _count;
  int get received => _received;
  bool get complete => active && _received == _count;

  void reset() {
    _id = null;
    _count = 0;
    _xy = Int16List(0);
    _have = const [];
    _received = 0;
  }

  void begin(int id, int count, int originLat7, int originLon7) {
    if (_id == id && _count == count) return; // carousel repeat: keep progress
    reset();
    if (count < 2 || count > PackedTrail.maxPoints) return;
    _id = id;
    _count = count;
    _lat7 = originLat7;
    _lon7 = originLon7;
    _xy = Int16List(count * 2);
    _have = List<bool>.filled(count, false);
  }

  /// [xyLE] is n points as [x:i16 LE][y:i16 LE].
  bool addPoints(int id, int start, int n, List<int> xyLE) {
    if (_id != id || n == 0 || start + n > _count || xyLE.length < n * 4) {
      return false;
    }
    final v = ByteData.sublistView(Uint8List.fromList(xyLE));
    for (var k = 0; k < n; k++) {
      final i = start + k;
      _xy[i * 2] = v.getInt16(k * 4, Endian.little);
      _xy[i * 2 + 1] = v.getInt16(k * 4 + 2, Endian.little);
      if (!_have[i]) {
        _have[i] = true;
        _received++;
      }
    }
    return true;
  }

  /// The reassembled trail, only if complete and its CRC matches the id.
  PackedTrail? verified() {
    if (!complete) return null;
    final b = ByteData(10 + _count * 4);
    b.setInt32(0, _lat7, Endian.little);
    b.setInt32(4, _lon7, Endian.little);
    b.setUint16(8, _count, Endian.little);
    for (var i = 0; i < _xy.length; i++) {
      b.setInt16(10 + i * 2, _xy[i], Endian.little);
    }
    final t = PackedTrail.decode(b.buffer.asUint8List());
    return (t != null && t.id == _id) ? t : null;
  }
}
