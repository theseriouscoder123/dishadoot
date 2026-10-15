import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:dishadoot/ble/protocol.dart';

/// These tests exist because the decoder and the firmware encoder are the same
/// contract written twice, in two languages, and nothing but a test keeps the
/// two honest. Every byte layout here is copied from GuideNode.ino.
void main() {
  Uint8List rosterPacket({
    required bool trek,
    required int trailIndex,
    required int pollS,
    required List<List<int>> entries,
    int? claimedCount,
    bool sd = true,
  }) {
    final b = BytesBuilder();
    final flags = (trek ? 0x01 : 0) | (sd ? 0x02 : 0);
    b.add([0x01, flags, trailIndex, pollS, claimedCount ?? entries.length]);
    for (final e in entries) {
      b.add(e);
    }
    return b.takeBytes();
  }

  List<int> entry({
    required int id,
    int flags = 0,
    int battery = 100,
    int rssi = -60,
    int age = 3,
    double lat = 18.5,
    double lon = 73.8,
  }) {
    final d = ByteData(14);
    d.setUint8(0, id);
    d.setUint8(1, flags);
    d.setUint8(2, battery);
    d.setInt8(3, rssi);
    d.setUint16(4, age, Endian.little);
    d.setInt32(6, (lat * 1e6).round(), Endian.little);
    d.setInt32(10, (lon * 1e6).round(), Endian.little);
    return d.buffer.asUint8List();
  }

  group('v3 roster and log files', () {
    test('speed and walk state round-trip through the v3 roster', () {
      final bytes = encodeRosterV4(
        trekRunning: true,
        sdReady: true,
        distributing: false,
        trailIndex: 1,
        activeTrailId: 0x89CF4BDA,
        pollSeconds: 5,
        trekNo: 513,
        paused: true,
        trekSeconds: 3725,
        nodes: const [
          NodeStatus(
            id: 3,
            flags: 0x10,
            battery: 80,
            rssi: -70,
            ageSeconds: 2,
            lat: 18.36,
            lon: 73.75,
            speedTenths: 14,
            wantSpeedTenths: 30,
            walkFlags: 0x01,
          ),
        ],
      );
      expect(bytes.length, GuideBle.rosterHeaderV4 + GuideBle.rosterEntryLenV3);
      final s = TrekSnapshot.decode(bytes)!;
      expect(s.trekNo, 513);
      expect(s.paused, isTrue);
      expect(s.trekSeconds, 3725);
      expect(s.activeTrailId, 0x89CF4BDA);
      final n = s.nodes.single;
      expect(n.speed, 1.4);
      expect(n.wantSpeed, 3.0);
      expect(n.speedPending, isTrue);
      expect(n.walking, isTrue);
      expect(n.arrived, isFalse);
      expect(n.lat, closeTo(18.36, 1e-6));
    });

    test('a v2 roster still decodes, with no speed', () {
      final b = BytesBuilder()
        ..add([2, 0x03, 0, 5, 0, 0, 0, 0, 1])
        ..add(entry(id: 2));
      final n = TrekSnapshot.decode(b.takeBytes())!.nodes.single;
      expect(n.reportsSpeed, isFalse);
      expect(n.speedPending, isFalse);
    });

    test('the silence alarm and help flags decode', () {
      final bytes = encodeRosterV4(
        trekRunning: true,
        sdReady: true,
        distributing: false,
        trailIndex: 0,
        activeTrailId: 1,
        pollSeconds: 5,
        trekNo: 1,
        nodes: const [
          NodeStatus(
            id: 2,
            flags: 0x10 | 0x80, // enrolled, and heard from for too long
            battery: 70,
            rssi: -80,
            ageSeconds: 95,
            lat: 18.3,
            lon: 73.7,
            walkFlags: 0x01 | 0x04, // walking, and told help is coming
          ),
        ],
      );
      final n = TrekSnapshot.decode(bytes)!.nodes.single;
      expect(n.lostContact, isTrue);
      expect(n.helpComing, isTrue);
      expect(n.missing, isFalse, reason: 'it has reported before');
      expect(Cmd.helpComing(3, true), [0x10, 3, 1]);
      expect(Cmd.getStats(), [0x11]);
    });

    test('mesh stats round-trip', () {
      final m = MeshStats(
        received: 1200,
        delivered: 1100,
        duplicates: 64,
        relayed: 38,
        transmitted: 900,
        txFailed: 2,
        queueDrops: 0,
        malformed: 1,
        pollsSent: 310,
        loggedRows: 2400,
        uptimeSeconds: 3600,
        freeHeapKb: 182,
        receivedAt: DateTime.now(),
      );
      final back = MeshStats.decode(m.encode())!;
      expect(back.received, 1200);
      expect(back.relayed, 38);
      expect(back.hasRelayed, isTrue);
      expect(back.malformed, 1);
      expect(back.freeHeapKb, 182);
      expect(MeshStats.decode([0xA5, 1]), isNull, reason: 'truncated');
    });

    test('mesh stats v2 carries what the radio costs', () {
      final m = MeshStats(
        received: 10,
        delivered: 10,
        duplicates: 0,
        relayed: 0,
        transmitted: 10,
        txFailed: 0,
        queueDrops: 0,
        malformed: 0,
        pollsSent: 10,
        loggedRows: 0,
        uptimeSeconds: 60,
        freeHeapKb: 180,
        receivedAt: DateTime.now(),
        pollAirtimeUs: 288800,
        statusAirtimeUs: 411600,
        radioName: 'LoRa',
      );
      final back = MeshStats.decode(m.encode())!;
      expect(back.radioName, 'LoRa');
      expect(back.pollAirtimeUs, 288800);
      expect(back.statusAirtimeUs, 411600);
      expect(back.knowsAirtime, isTrue);
      expect(back.received, 10, reason: 'the v1 fields still decode');
    });

    // A Guide built before this field existed must still be readable, and must
    // not be made to look as though it reported a zero-cost radio.
    test('a v1 Guide still decodes, and admits it does not know', () {
      final v1 = Uint8List(2 + 12 * 4);
      v1[0] = 0xA5;
      v1[1] = 1;
      final back = MeshStats.decode(v1)!;
      expect(back.knowsAirtime, isFalse);
      expect(back.radioName, '');
      expect(back.minPollSeconds(7), 2, reason: 'falls back to the old floor');
    });

    test('the poll floor follows the radio and the size of the group', () {
      MeshStats withAir(int pollUs, int statusUs) => MeshStats(
        received: 0,
        delivered: 0,
        duplicates: 0,
        relayed: 0,
        transmitted: 0,
        txFailed: 0,
        queueDrops: 0,
        malformed: 0,
        pollsSent: 0,
        loggedRows: 0,
        uptimeSeconds: 0,
        freeHeapKb: 0,
        receivedAt: DateTime.now(),
        pollAirtimeUs: pollUs,
        statusAirtimeUs: statusUs,
        radioName: 'test',
      );

      // ESP-NOW: a packet is gone in a millisecond, so nothing changes.
      expect(withAir(1000, 1000).minPollSeconds(7), 2);

      // LoRa SF10: POLL 288.8 ms, STATUS 411.6 ms. Seven nodes is 3.17 s on
      // the air, 4.76 s with headroom -- so the old 2 s was never deliverable.
      expect(withAir(288800, 411600).minPollSeconds(7), 5);

      // The same radio with a smaller group needs less.
      expect(withAir(288800, 411600).minPollSeconds(3), 3);

      // ...and a bigger group needs more.
      expect(withAir(288800, 411600).minPollSeconds(10), 7);

      // SF7 is fast enough that the floor stays where it was.
      expect(withAir(46300, 66800).minPollSeconds(7), 2);
    });

    test('a log file entry round-trips', () {
      final f = LogFileInfo(
        trekNo: 7,
        sizeBytes: 46120,
        startedAt: DateTime(2026, 9, 24, 10, 15),
        trailId: 0x36017CF4,
        inProgress: true,
        trailName: 'Sinhagad',
      );
      final back = LogFileInfo.decode(f.encode())!;
      expect(back.trekNo, 7);
      expect(back.sizeBytes, 46120);
      expect(back.startedAt, DateTime(2026, 9, 24, 10, 15));
      expect(back.trailId, 0x36017CF4);
      expect(back.inProgress, isTrue);
      expect(back.trailName, 'Sinhagad');
    });

    test('Start trek carries the phone time, little-endian', () {
      final t = DateTime.fromMillisecondsSinceEpoch(0x01020304 * 1000);
      expect(Cmd.trekStart(t), [0x02, 0x04, 0x03, 0x02, 0x01]);
      expect(Cmd.requestLog(0x0102), [0x07, 0x02, 0x01]);
      expect(Cmd.deleteLog(GuideBle.allLogs), [0x0E, 0xFF, 0xFF]);
    });
  });

  group('TrekSnapshot', () {
    test('decodes a running trek with two nodes', () {
      final snap = TrekSnapshot.decode(
        rosterPacket(
          trek: true,
          trailIndex: 2,
          pollS: 5,
          entries: [
            entry(id: 1, flags: 0x08 | 0x10),
            entry(id: 2, flags: 0x10, battery: 74, rssi: -91, age: 12),
          ],
        ),
      )!;

      expect(snap.trekRunning, isTrue);
      expect(snap.sdReady, isTrue);
      expect(snap.trailIndex, 2);
      expect(snap.pollSeconds, 5);
      expect(snap.nodes.length, 2);
      expect(snap.truncated, isFalse);

      expect(snap.nodes[0].isGuide, isTrue);
      expect(snap.nodes[1].battery, 74);
      expect(snap.nodes[1].rssi, -91, reason: 'rssi is signed on the wire');
      expect(snap.nodes[1].ageSeconds, 12);
      expect(snap.nodes[1].lat, closeTo(18.5, 1e-6));
    });

    test('reads each flag bit', () {
      final snap = TrekSnapshot.decode(
        rosterPacket(
          trek: false,
          trailIndex: 0,
          pollS: 5,
          entries: [entry(id: 3, flags: 0x01 | 0x02 | 0x04 | 0x10 | 0x20)],
        ),
      )!;
      final n = snap.nodes.single;

      expect(n.outOfPath, isTrue);
      expect(n.sos, isTrue);
      expect(n.stale, isTrue);
      expect(n.enrolled, isTrue);
      expect(n.missing, isTrue);
      expect(n.isGuide, isFalse);
      expect(snap.anySos, isTrue);
    });

    test('a southern or western position stays negative', () {
      final snap = TrekSnapshot.decode(
        rosterPacket(
          trek: false,
          trailIndex: 0,
          pollS: 5,
          entries: [entry(id: 2, lat: -33.86, lon: -70.65)],
        ),
      )!;

      expect(snap.nodes.single.lat, closeTo(-33.86, 1e-6));
      expect(snap.nodes.single.lon, closeTo(-70.65, 1e-6));
    });

    test(
      'a packet clipped by a small MTU yields fewer rows, not an exception',
      () {
        final full = rosterPacket(
          trek: true,
          trailIndex: 0,
          pollS: 5,
          entries: [entry(id: 1), entry(id: 2), entry(id: 3)],
        );
        // Chop mid-way through the third entry, the way a 23-byte MTU would.
        final clipped = full.sublist(0, 5 + 14 * 2 + 6);

        final snap = TrekSnapshot.decode(clipped)!;
        expect(snap.nodes.length, 2);
        expect(
          snap.truncated,
          isTrue,
          reason: 'the UI has to be able to warn about this',
        );
      },
    );

    test('trek and SD are independent bits of the same flags byte', () {
      final noSd = TrekSnapshot.decode(
        rosterPacket(
          trek: true,
          sd: false,
          trailIndex: 0,
          pollS: 5,
          entries: [entry(id: 2)],
        ),
      )!;
      expect(noSd.trekRunning, isTrue);
      expect(noSd.sdReady, isFalse);

      final idleWithSd = TrekSnapshot.decode(
        rosterPacket(
          trek: false,
          sd: true,
          trailIndex: 0,
          pollS: 5,
          entries: [entry(id: 2)],
        ),
      )!;
      expect(idleWithSd.trekRunning, isFalse);
      expect(idleWithSd.sdReady, isTrue);
    });

    test('rejects a short or wrong-version buffer', () {
      expect(TrekSnapshot.decode([0x01, 0x00]), isNull);
      expect(TrekSnapshot.decode([0x02, 0, 0, 5, 0]), isNull);
    });

    test('a node with no fix reports no position', () {
      final snap = TrekSnapshot.decode(
        rosterPacket(
          trek: false,
          trailIndex: 0,
          pollS: 5,
          entries: [entry(id: 2, lat: 0, lon: 0)],
        ),
      )!;
      expect(snap.nodes.single.hasFix, isFalse);
      expect(snap.nodes.single.position, 'no position');
    });
  });

  group('TrailInfo', () {
    Uint8List trailBlob(List<(int, int, String)> trails) {
      final b = BytesBuilder();
      b.add([0x01, trails.length]);
      for (final (index, len, name) in trails) {
        b.add([index, len & 0xFF, (len >> 8) & 0xFF, name.length]);
        b.add(name.codeUnits);
      }
      return b.takeBytes();
    }

    test('decodes the compiled-in trail list', () {
      final list = TrailInfo.decode(
        trailBlob([
          (0, 1001, 'Ridge Line'),
          (1, 1296, 'Valley Loop'),
          (2, 739, 'Switchback'),
        ]),
      );

      expect(list.length, 3);
      expect(list[1].name, 'Valley Loop');
      expect(list[1].lengthMetres, 1296);
      expect(list[1].lengthLabel, '1.30 km');
      expect(list[2].lengthLabel, '739 m');
    });

    test('stops cleanly when a name runs past the end of the buffer', () {
      final blob = trailBlob([
        (0, 1001, 'Ridge Line'),
        (1, 1296, 'Valley Loop'),
      ]);
      final list = TrailInfo.decode(blob.sublist(0, blob.length - 5));
      expect(list.length, 1);
      expect(list.single.name, 'Ridge Line');
    });

    test('an empty or malformed blob gives an empty list', () {
      expect(TrailInfo.decode([]), isEmpty);
      expect(TrailInfo.decode([0x99, 0x03]), isEmpty);
    });
  });

  group('Cmd', () {
    test('encodes drift as a signed little-endian int16', () {
      expect(Cmd.setDrift(3, 150), [0x04, 3, 150, 0]);
      expect(Cmd.setDrift(3, -150), [0x04, 3, 0x6A, 0xFF]);
    });

    test('encodes the poll interval as little-endian', () {
      expect(Cmd.setPollInterval(300), [0x05, 0x2C, 0x01]);
    });

    test('sends speed in tenths of a metre per second', () {
      expect(Cmd.setSpeed(2, 1.4), [0x09, 2, 14]);
      expect(Cmd.setSpeed(GuideBle.broadcastId, 0.0), [0x09, 0xFF, 0]);
      expect(Cmd.setSpeed(2, 99.0), [
        0x09,
        2,
        255,
      ], reason: 'clamped to a byte');
    });

    test('an empty enrollment list is the auto-accept command', () {
      expect(Cmd.setEnrollment(const []), [0x08]);
      expect(Cmd.setEnrollment([2, 3, 4]), [0x08, 2, 3, 4]);
    });
  });
}
