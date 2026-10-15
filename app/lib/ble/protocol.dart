import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../trails/packed_trail.dart';

/// The wire contract shared with GuideNode.ino. Every constant and every byte
/// offset in this file has a twin in the firmware -- change one, change both.
class GuideBle {
  static const deviceName = 'DishaDoot';

  static const service = 'a1b2c000-5f6e-4d3c-8b9a-0f1e2d3c4b5a';
  static const configChar = 'a1b2c001-5f6e-4d3c-8b9a-0f1e2d3c4b5a';
  static const rosterChar = 'a1b2c002-5f6e-4d3c-8b9a-0f1e2d3c4b5a';
  static const logChar = 'a1b2c003-5f6e-4d3c-8b9a-0f1e2d3c4b5a';

  static const guideId = 0x01;
  static const rosterMax = 8; // ids 1..7 are addressable
  static const broadcastId = 0xFF;

  /// Trail node ids the leader can enrol -- the Guide holds 0x01 for itself.
  static const assignableIds = [2, 3, 4, 5, 6, 7];

  static const logChunkTag = 0xA1;
  static const logEndTag = 0xA0;

  /// [0xA2][trekNo:u16][size:u32] -- first notification of a download, so the
  /// app can show real progress.
  static const logBeginTag = 0xA2;

  /// One trek file on the card, in answer to [Cmd.listLogs]. See [LogFileInfo].
  static const logListEntryTag = 0xA3;

  /// [0xA4][usedKB:u32][totalKB:u32] -- the list is complete.
  static const logListEndTag = 0xA4;

  /// [0xA5][ver] then twelve u32s -- the mesh's own counters. See [MeshStats].
  static const meshStatsTag = 0xA5;

  /// Trek number 0 is not a trek: it is the file SOS alerts raised between
  /// treks go to.
  static const outsideTreksNo = 0;

  /// [Cmd.deleteLog] with this number clears every file on the card.
  static const allLogs = 0xFFFF;

  /// Trail index the Guide reports when it is running a trail uploaded from a
  /// phone rather than one compiled into the firmware.
  static const uploadedTrailIndex = 0xFE;

  /// Roster header length by version, then this many bytes per node.
  static const rosterHeaderV1 = 5;
  static const rosterHeaderV2 = 9;
  static const rosterHeaderV3 = 11;
  static const rosterHeaderV4 = 15;
  static const rosterEntryLenV2 = 14;
  static const rosterEntryLenV3 = 17;

  /// Walking speed limits the app offers, in m/s.
  static const minSpeed = 0.0;
  static const maxSpeed = 10.0;

  /// The full roster is 5 + 14*7 = 103 bytes, so the link has to negotiate up
  /// from the 23-byte default before a multi-node trek can be read at all.
  static const minUsefulMtu = 64;
}

/// Command frames written to the config characteristic.
class Cmd {
  static Uint8List setTrail(int index) =>
      Uint8List.fromList([0x01, index & 0xFF]);

  /// [0x02][unixSeconds:u32]. The Guide has no clock of its own; the phone's
  /// time goes into the trek's log file so the summary can carry a real date.
  static Uint8List trekStart([DateTime? now]) {
    final b = ByteData(5);
    b.setUint8(0, 0x02);
    final t = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    b.setUint32(1, t, Endian.little);
    return b.buffer.asUint8List();
  }

  static Uint8List trekStop() => Uint8List.fromList([0x03]);

  /// [0x0F][1 = pause, 0 = resume]. Everyone stands still and the trek clock
  /// stops; the trek stays running, so setup stays locked.
  static Uint8List trekPause(bool pause) =>
      Uint8List.fromList([0x0F, pause ? 1 : 0]);

  static Uint8List setDrift(int nodeId, int metres) {
    final b = ByteData(4);
    b.setUint8(0, 0x04);
    b.setUint8(1, nodeId);
    b.setInt16(2, metres, Endian.little);
    return b.buffer.asUint8List();
  }

  static Uint8List setPollInterval(int seconds) {
    final b = ByteData(3);
    b.setUint8(0, 0x05);
    b.setUint16(1, seconds, Endian.little);
    return b.buffer.asUint8List();
  }

  static Uint8List clearSos() => Uint8List.fromList([0x06]);

  /// [0x07][trekNo:u16]. Streams that trek's file: LOG_BEGIN, chunks, END.
  static Uint8List requestLog(int trekNo) =>
      Uint8List.fromList([0x07, trekNo & 0xFF, (trekNo >> 8) & 0xFF]);

  /// [0x0D]. The Guide answers on the log characteristic with one
  /// [GuideBle.logListEntryTag] per file, then [GuideBle.logListEndTag].
  static Uint8List listLogs() => Uint8List.fromList([0x0D]);

  /// [0x0E][trekNo:u16]; [GuideBle.allLogs] clears the card.
  static Uint8List deleteLog(int trekNo) =>
      Uint8List.fromList([0x0E, trekNo & 0xFF, (trekNo >> 8) & 0xFF]);

  /// [0x10][nodeId][1 = coming]. Tells that hiker's node a person has read
  /// their SOS and help is on its way; the node shows its own light and
  /// buzzer pattern for it.
  static Uint8List helpComing(int nodeId, bool coming) =>
      Uint8List.fromList([0x10, nodeId, coming ? 1 : 0]);

  /// [0x11]. The Guide answers on the log characteristic with [MeshStats].
  static Uint8List getStats() => Uint8List.fromList([0x11]);

  /// An empty list puts the Guide back into auto mode: anything that announces
  /// itself joins the trek.
  static Uint8List setEnrollment(Iterable<int> nodeIds) =>
      Uint8List.fromList([0x08, ...nodeIds]);

  /// [metresPerSecond] is sent as tenths, so 1.4 m/s goes on the wire as 14.
  static Uint8List setSpeed(int nodeId, double metresPerSecond) {
    final tenths = (metresPerSecond * 10).round().clamp(0, 255);
    return Uint8List.fromList([0x09, nodeId, tenths]);
  }

  // Trail upload: BEGIN, then DATA until every point is sent, then COMMIT.
  // Every frame carries the trail id, so data from an upload that was
  // abandoned halfway can never be mixed into the next one.

  /// [0x0A][id:u32][count:u16][originLat7:i32][originLon7:i32][nameLen][name]
  static Uint8List trailBegin(PackedTrail t, String name) {
    final nameBytes = latin1.encode(
      name.length > 20 ? name.substring(0, 20) : name,
    );
    final b = ByteData(16 + nameBytes.length);
    b.setUint8(0, 0x0A);
    b.setUint32(1, t.id, Endian.little);
    b.setUint16(5, t.count, Endian.little);
    b.setInt32(7, t.originLat7, Endian.little);
    b.setInt32(11, t.originLon7, Endian.little);
    b.setUint8(15, nameBytes.length);
    final out = b.buffer.asUint8List();
    out.setRange(16, 16 + nameBytes.length, nameBytes);
    return out;
  }

  /// [0x0B][id:u32][start:u16][n:u8] then n * [x:i16][y:i16]
  static Uint8List trailData(PackedTrail t, int start, int n) {
    final b = ByteData(8 + n * 4);
    b.setUint8(0, 0x0B);
    b.setUint32(1, t.id, Endian.little);
    b.setUint16(5, start, Endian.little);
    b.setUint8(7, n);
    for (var k = 0; k < n; k++) {
      t.writePoint(start + k, b, 8 + k * 4);
    }
    return b.buffer.asUint8List();
  }

  /// [0x0C][id:u32]. The Guide checks the CRC of what it received against the
  /// id and only then switches -- a corrupted upload changes nothing.
  static Uint8List trailCommit(int id) {
    final b = ByteData(5);
    b.setUint8(0, 0x0C);
    b.setUint32(1, id, Endian.little);
    return b.buffer.asUint8List();
  }
}

/// One trail the firmware has compiled in. The app never hardcodes these --
/// it reads whatever the Guide actually carries, so the two cannot drift apart.
class TrailInfo {
  const TrailInfo({
    required this.index,
    required this.name,
    required this.lengthMetres,
  });

  final int index;
  final String name;
  final int lengthMetres;

  String get lengthLabel => lengthMetres >= 1000
      ? '${(lengthMetres / 1000).toStringAsFixed(2)} km'
      : '$lengthMetres m';

  /// Layout: [ver][count] then per trail [index][lengthMetres:u16le][nameLen][name].
  static List<TrailInfo> decode(List<int> data) {
    if (data.length < 2 || data[0] != 0x01) return const [];
    final bytes = Uint8List.fromList(data);
    final view = ByteData.sublistView(bytes);
    final count = bytes[1];
    final out = <TrailInfo>[];
    var i = 2;
    while (out.length < count && i + 4 <= bytes.length) {
      final index = bytes[i];
      final lengthMetres = view.getUint16(i + 1, Endian.little);
      final nameLen = bytes[i + 3];
      i += 4;
      if (i + nameLen > bytes.length) break; // truncated by a small MTU
      final name = latin1.decode(bytes.sublist(i, i + nameLen));
      i += nameLen;
      out.add(TrailInfo(index: index, name: name, lengthMetres: lengthMetres));
    }
    return out;
  }
}

/// A single node as the Guide last saw it.
class NodeStatus {
  const NodeStatus({
    required this.id,
    required this.flags,
    required this.battery,
    required this.rssi,
    required this.ageSeconds,
    required this.lat,
    required this.lon,
    this.speedTenths = 0,
    this.wantSpeedTenths = 0,
    this.walkFlags = 0,
  });

  final int id;
  final int flags;
  final int battery;
  final int rssi;
  final int ageSeconds;
  final double lat;
  final double lon;

  bool get outOfPath => flags & 0x01 != 0;
  bool get sos => flags & 0x02 != 0;
  bool get stale => flags & 0x04 != 0;
  bool get isGuide => flags & 0x08 != 0;
  bool get enrolled => flags & 0x10 != 0;

  /// On the trek list but has never reported in -- a node that failed to boot
  /// looks different from one that has gone quiet mid-trek, and the leader
  /// needs to tell those apart.
  bool get missing => flags & 0x20 != 0;

  /// The node reported the same trail id as the Guide's active trail, so it is
  /// judging "off trail" against the same path everyone else is.
  bool get trailSynced => flags & 0x40 != 0;

  /// Nothing heard for several polls running. Separate from [stale], which is
  /// only "a while since we heard": this is the Guide saying it has given up
  /// expecting them, and it is an alert.
  bool get lostContact => flags & 0x80 != 0;

  /// The leader told this node help is on the way, and it confirmed.
  bool get helpComing => walkFlags & 0x04 != 0;

  /// What the node says it walks at, in tenths of m/s; 0 when its firmware
  /// predates speed reports.
  final int speedTenths;

  /// What the leader asked for. The Guide resends until the node agrees.
  final int wantSpeedTenths;
  final int walkFlags;

  bool get reportsSpeed => speedTenths > 0 || wantSpeedTenths > 0;
  double get speed => speedTenths / 10.0;
  double get wantSpeed => wantSpeedTenths / 10.0;

  /// The leader changed the speed and the node has not confirmed it yet.
  bool get speedPending =>
      reportsSpeed && !missing && speedTenths != wantSpeedTenths;

  bool get walking => walkFlags & 0x01 != 0;
  bool get arrived => walkFlags & 0x02 != 0;

  bool get hasFix => lat.abs() > 0.000001 || lon.abs() > 0.000001;

  String get label =>
      isGuide ? 'Guide' : 'Node ${id.toRadixString(16).toUpperCase()}';

  String get position => hasFix
      ? '${lat.toStringAsFixed(6)}, ${lon.toStringAsFixed(6)}'
      : 'no position';
}

/// One roster notification: the whole trek in a single packet.
class TrekSnapshot {
  const TrekSnapshot({
    required this.trekRunning,
    required this.sdReady,
    required this.distributing,
    required this.trailIndex,
    required this.activeTrailId,
    required this.pollSeconds,
    required this.nodes,
    required this.receivedAt,
    required this.truncated,
    this.trekNo = 0,
    this.paused = false,
    this.trekSeconds,
  });

  /// The leader paused the trek: nobody walks and the clock is stopped.
  final bool paused;

  /// Time on the trail by the Guide's clock, pauses left out. Null before v4
  /// firmware, which leaves the phone to time the trek itself.
  final int? trekSeconds;

  /// The Guide's trek counter: the running trek's number, or the last one's.
  /// Also the number of that trek's log file. 0 before v3 firmware.
  final int trekNo;

  final bool trekRunning;

  /// The Guide is still pushing its trail out over the mesh because at least
  /// one node has not confirmed it holds it.
  final bool distributing;

  /// CRC id of the trail the Guide is running. Null from v1 firmware, which
  /// predates trail ids.
  final int? activeTrailId;

  /// Whether the Guide has its SD card mounted. Without it there is no log to
  /// download and no record of the trek, so the app says so rather than
  /// offering a button that quietly does nothing.
  final bool sdReady;
  final int trailIndex;
  final int pollSeconds;
  final List<NodeStatus> nodes;
  final DateTime receivedAt;

  /// True when the packet claimed more nodes than it carried -- the sign of a
  /// notification clipped by an MTU that never got negotiated up.
  final bool truncated;

  bool get anySos => nodes.any((n) => n.sos);
  bool get anyOutOfPath => nodes.any((n) => n.outOfPath && !n.missing);
  List<NodeStatus> get alerting => nodes.where((n) => n.sos).toList();

  /// Nodes that are reporting in but hold a different trail from the Guide.
  List<NodeStatus> get unsynced =>
      nodes.where((n) => !n.missing && !n.isGuide && !n.trailSynced).toList();

  /// v1: [1][flags][trailIndex][pollSeconds][count]
  /// v2: [2][flags][trailIndex][pollSeconds][activeTrailId:u32le][count]
  /// v3: [3][flags][trailIndex][pollSeconds][activeTrailId:u32le][trekNo:u16le][count]
  /// v4: v3 with [trekSeconds:u32le] before the count; header flag bit3 = paused.
  /// then [id][flags][battery][rssi:i8][age:u16le][lat:i32le][lon:i32le] per
  /// node, and from v3 [speedT][wantSpeedT][walk] after it.
  /// Header flags: bit0 trek running, bit1 SD mounted, bit2 distributing.
  /// Parses only as many entries as the buffer actually holds, so a clipped
  /// packet degrades to fewer rows instead of throwing.
  static TrekSnapshot? decode(List<int> data) {
    if (data.isEmpty) return null;
    final version = data[0];
    final headerLen = switch (version) {
      1 => GuideBle.rosterHeaderV1,
      2 => GuideBle.rosterHeaderV2,
      3 => GuideBle.rosterHeaderV3,
      4 => GuideBle.rosterHeaderV4,
      _ => -1,
    };
    final entryLen = version >= 3
        ? GuideBle.rosterEntryLenV3
        : GuideBle.rosterEntryLenV2;
    if (headerLen < 0 || data.length < headerLen) return null;

    final bytes = Uint8List.fromList(data);
    final view = ByteData.sublistView(bytes);
    final claimed = bytes[headerLen - 1];
    final activeId = version >= 2 ? view.getUint32(4, Endian.little) : null;

    final nodes = <NodeStatus>[];
    var i = headerLen;
    while (nodes.length < claimed && i + entryLen <= bytes.length) {
      nodes.add(
        NodeStatus(
          id: bytes[i],
          flags: bytes[i + 1],
          battery: bytes[i + 2],
          rssi: view.getInt8(i + 3),
          ageSeconds: view.getUint16(i + 4, Endian.little),
          lat: view.getInt32(i + 6, Endian.little) / 1e6,
          lon: view.getInt32(i + 10, Endian.little) / 1e6,
          speedTenths: version >= 3 ? bytes[i + 14] : 0,
          wantSpeedTenths: version >= 3 ? bytes[i + 15] : 0,
          walkFlags: version >= 3 ? bytes[i + 16] : 0,
        ),
      );
      i += entryLen;
    }

    nodes.sort((a, b) => a.id.compareTo(b.id));
    return TrekSnapshot(
      trekRunning: bytes[1] & 0x01 != 0,
      sdReady: bytes[1] & 0x02 != 0,
      distributing: bytes[1] & 0x04 != 0,
      trailIndex: bytes[2],
      activeTrailId: activeId,
      pollSeconds: bytes[3],
      nodes: nodes,
      receivedAt: DateTime.now(),
      truncated: nodes.length < claimed,
      trekNo: version >= 3 ? view.getUint16(8, Endian.little) : 0,
      paused: version >= 4 && bytes[1] & 0x08 != 0,
      trekSeconds: version >= 4 ? view.getUint32(10, Endian.little) : null,
    );
  }
}

/// The Guide's side of the roster notification, in Dart. Used by the
/// simulator so it speaks exactly the bytes the firmware does, which means the
/// app's real decoder is what the simulator exercises.
Uint8List encodeRosterV4({
  required bool trekRunning,
  bool paused = false,
  int trekSeconds = 0,
  required bool sdReady,
  required bool distributing,
  required int trailIndex,
  required int activeTrailId,
  required int pollSeconds,
  required int trekNo,
  required List<NodeStatus> nodes,
}) {
  const h = GuideBle.rosterHeaderV4, e = GuideBle.rosterEntryLenV3;
  final b = ByteData(h + e * nodes.length);
  b.setUint8(0, 4);
  b.setUint8(
    1,
    (trekRunning ? 0x01 : 0) |
        (sdReady ? 0x02 : 0) |
        (distributing ? 0x04 : 0) |
        (trekRunning && paused ? 0x08 : 0),
  );
  b.setUint8(2, trailIndex);
  b.setUint8(3, pollSeconds.clamp(0, 255));
  b.setUint32(4, activeTrailId, Endian.little);
  b.setUint16(8, trekNo, Endian.little);
  b.setUint32(10, trekSeconds, Endian.little);
  b.setUint8(14, nodes.length);
  var i = h;
  for (final n in nodes) {
    b.setUint8(i, n.id);
    b.setUint8(i + 1, n.flags);
    b.setUint8(i + 2, n.battery.clamp(0, 100));
    b.setInt8(i + 3, n.rssi.clamp(-128, 127));
    b.setUint16(i + 4, n.ageSeconds.clamp(0, 65535), Endian.little);
    b.setInt32(i + 6, (n.lat * 1e6).round(), Endian.little);
    b.setInt32(i + 10, (n.lon * 1e6).round(), Endian.little);
    b.setUint8(i + 14, n.speedTenths.clamp(0, 255));
    b.setUint8(i + 15, n.wantSpeedTenths.clamp(0, 255));
    b.setUint8(i + 16, n.walkFlags);
    i += e;
  }
  return b.buffer.asUint8List();
}

/// The mesh's own counters, from [Cmd.getStats]:
/// `[0xA5][ver=1]` then twelve little-endian u32s.
///
/// Relays and suppressed duplicates are the difference between a mesh and
/// four nodes shouting at one box, and they are otherwise invisible outside
/// the Guide's serial log.
class MeshStats {
  const MeshStats({
    required this.received,
    required this.delivered,
    required this.duplicates,
    required this.relayed,
    required this.transmitted,
    required this.txFailed,
    required this.queueDrops,
    required this.malformed,
    required this.pollsSent,
    required this.loggedRows,
    required this.uptimeSeconds,
    required this.freeHeapKb,
    required this.receivedAt,
    this.pollAirtimeUs = 0,
    this.statusAirtimeUs = 0,
    this.radioName = '',
  });

  final int received;
  final int delivered;
  final int duplicates;
  final int relayed;
  final int transmitted;
  final int txFailed;
  final int queueDrops;
  final int malformed;
  final int pollsSent;
  final int loggedRows;
  final int uptimeSeconds;
  final int freeHeapKb;
  final DateTime receivedAt;

  /// How long one POLL and one STATUS occupy the air, as the Guide's own radio
  /// reports it. Zero from a v1 Guide, which did not know.
  final int pollAirtimeUs;
  final int statusAirtimeUs;

  /// Which transport the Guide is actually running, so it is never a guess.
  final String radioName;

  bool get knowsAirtime => statusAirtimeUs > 0;

  /// The shortest poll interval this radio can actually keep up with, for a
  /// group of [nodeCount] nodes.
  ///
  /// A poll round is the Guide's POLL plus one STATUS back from every node, and
  /// the air is simply busy for that long. The 50% on top is headroom for
  /// relays, retries and the jitter that stops nodes transmitting over each
  /// other. On ESP-NOW this works out at the old 2 s floor, because a packet is
  /// gone in about a millisecond; on LoRa at a long-range spreading factor it
  /// is several seconds, and offering 2 s there would be offering a setting
  /// that quietly misses most of its polls.
  int minPollSeconds(int nodeCount) {
    if (!knowsAirtime) return 2;
    final roundUs = pollAirtimeUs + nodeCount * statusAirtimeUs;
    final seconds = (roundUs * 1.5 / 1000000).ceil();
    return seconds < 2 ? 2 : seconds;
  }

  /// Frames this Guide passed on for somebody else: the mesh doing its job.
  bool get hasRelayed => relayed > 0;

  static MeshStats? decode(List<int> data) {
    if (data.length < 2 + 12 * 4 || data[0] != GuideBle.meshStatsTag) {
      return null;
    }
    final v = ByteData.sublistView(Uint8List.fromList(data));
    int at(int i) => v.getUint32(2 + i * 4, Endian.little);

    // v2 appends two airtimes and a radio name. A v1 Guide is still readable:
    // it reports no airtime, and the app falls back to the old fixed floor.
    final version = data[1];
    var pollAir = 0;
    var statusAir = 0;
    var radio = '';
    if (version >= 2 && data.length >= 2 + 14 * 4) {
      pollAir = at(12);
      statusAir = at(13);
      final nameBytes = data.sublist(2 + 14 * 4).takeWhile((b) => b != 0);
      radio = String.fromCharCodes(nameBytes);
    }
    return MeshStats(
      received: at(0),
      delivered: at(1),
      duplicates: at(2),
      relayed: at(3),
      transmitted: at(4),
      txFailed: at(5),
      queueDrops: at(6),
      malformed: at(7),
      pollsSent: at(8),
      loggedRows: at(9),
      uptimeSeconds: at(10),
      freeHeapKb: at(11),
      receivedAt: DateTime.now(),
      pollAirtimeUs: pollAir,
      statusAirtimeUs: statusAir,
      radioName: radio,
    );
  }

  Uint8List encode() {
    final name = radioName.codeUnits.take(15).toList();
    final b = ByteData(2 + 14 * 4 + name.length + 1);
    b.setUint8(0, GuideBle.meshStatsTag);
    b.setUint8(1, 2);
    const fields = 14;
    final values = [
      received,
      delivered,
      duplicates,
      relayed,
      transmitted,
      txFailed,
      queueDrops,
      malformed,
      pollsSent,
      loggedRows,
      uptimeSeconds,
      freeHeapKb,
      pollAirtimeUs,
      statusAirtimeUs,
    ];
    for (var i = 0; i < fields; i++) {
      b.setUint32(2 + i * 4, values[i], Endian.little);
    }
    for (var i = 0; i < name.length; i++) {
      b.setUint8(2 + fields * 4 + i, name[i]);
    }
    b.setUint8(2 + fields * 4 + name.length, 0);
    return b.buffer.asUint8List();
  }
}

/// One file on the Guide's card, from [Cmd.listLogs]:
/// [0xA3][trekNo:u16][size:u32][startUnix:u32][trailId:u32][flags][nameLen][name]
/// flags bit0 = the trek is still running.
class LogFileInfo {
  const LogFileInfo({
    required this.trekNo,
    required this.sizeBytes,
    required this.startedAt,
    required this.trailId,
    required this.inProgress,
    required this.trailName,
  });

  final int trekNo;
  final int sizeBytes;

  /// Null when the phone did not send the time at Start trek.
  final DateTime? startedAt;
  final int trailId;
  final bool inProgress;
  final String trailName;

  bool get isOutsideTreks => trekNo == GuideBle.outsideTreksNo;

  static LogFileInfo? decode(List<int> data) {
    if (data.length < 17 || data[0] != GuideBle.logListEntryTag) return null;
    final bytes = Uint8List.fromList(data);
    final v = ByteData.sublistView(bytes);
    final unix = v.getUint32(7, Endian.little);
    final nameLen = bytes[16];
    final end = math.min(bytes.length, 17 + nameLen);
    return LogFileInfo(
      trekNo: v.getUint16(1, Endian.little),
      sizeBytes: v.getUint32(3, Endian.little),
      startedAt: unix == 0
          ? null
          : DateTime.fromMillisecondsSinceEpoch(unix * 1000),
      trailId: v.getUint32(11, Endian.little),
      inProgress: bytes[15] & 0x01 != 0,
      trailName: latin1.decode(bytes.sublist(17, end)),
    );
  }

  Uint8List encode() {
    final name = latin1.encode(
      trailName.length > 20 ? trailName.substring(0, 20) : trailName,
    );
    final b = ByteData(17 + name.length);
    b.setUint8(0, GuideBle.logListEntryTag);
    b.setUint16(1, trekNo, Endian.little);
    b.setUint32(3, sizeBytes, Endian.little);
    b.setUint32(
      7,
      startedAt == null ? 0 : startedAt!.millisecondsSinceEpoch ~/ 1000,
      Endian.little,
    );
    b.setUint32(11, trailId, Endian.little);
    b.setUint8(15, inProgress ? 1 : 0);
    b.setUint8(16, name.length);
    final out = b.buffer.asUint8List();
    out.setRange(17, 17 + name.length, name);
    return out;
  }
}
