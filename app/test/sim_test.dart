import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:dishadoot/ble/protocol.dart';
import 'package:dishadoot/sim/sim_guide.dart';
import 'package:dishadoot/trails/packed_trail.dart';
import 'package:dishadoot/trails/trail_def.dart';

/// The simulator driven through the same command bytes the app sends and read
/// back through the same decoder the app uses. Several of these reproduce bugs
/// found on real hardware, so the fix stays fixed.
void main() {
  TrailDef load(String f, {bool exact = true}) => TrailDef.fromGpx(
    File('assets/trails/$f').readAsStringSync(),
    fileName: f,
    source: exact ? TrailSource.bundled : TrailSource.imported,
    exact: exact,
  );

  late List<TrailDef> compiled;
  late SimGuide sim;

  setUp(() {
    compiled = [
      load('ridge_line.gpx'),
      load('valley_loop.gpx'),
      load('switchback.gpx'),
    ];
    sim = SimGuide(compiledTrails: compiled)..start(realTime: false);
  });

  tearDown(() => sim.stop());

  void run(double seconds) {
    for (var t = 0; t < seconds * 5; t++) {
      sim.step(200);
    }
  }

  TrekSnapshot roster() => TrekSnapshot.decode(sim.rosterBytes())!;
  NodeStatus? node(int id) {
    for (final n in roster().nodes) {
      if (n.id == id) return n;
    }
    return null;
  }

  Future<void> send(List<int> cmd) =>
      sim.handleCommand(cmd is Uint8List ? cmd : Uint8List.fromList(cmd));

  test('boot: the Guide and the three powered nodes report in', () {
    run(2);
    final ids = roster().nodes.map((n) => n.id).toList();
    expect(ids, [1, 2, 3, 4]);
    expect(roster().activeTrailId, compiled[0].id);
    expect(node(1)!.isGuide, isTrue);
  });

  // Hardware bug: the Guide only polled during a trek, so an idle roster went
  // stale after 30 s and came back only when a node happened to transmit.
  test('an idle roster stays fresh with no trek running', () {
    run(90);
    expect(roster().trekRunning, isFalse);
    for (final n in roster().nodes) {
      expect(n.stale, isFalse, reason: '${n.label} went stale while idle');
    }
  });

  test('enrolling a node that never boots shows it as missing', () async {
    run(2);
    await send(Cmd.setEnrollment([2, 3, 4, 5]));
    final five = node(5)!;
    expect(five.missing, isTrue);
    expect(five.enrolled, isTrue);
    expect(node(2)!.missing, isFalse);
  });

  test('the corridor holds between 80 and 100 m, then clears', () async {
    run(2);
    await send(Cmd.setDrift(2, 110));
    run(15);
    expect(node(2)!.outOfPath, isTrue);

    await send(Cmd.setDrift(2, 90));
    run(5);
    expect(node(2)!.outOfPath, isTrue, reason: 'inside the hysteresis band');

    await send(Cmd.setDrift(2, 60));
    run(5);
    expect(node(2)!.outOfPath, isFalse);
  });

  // Hardware bug: loadTrail() hardcoded 1.4 m/s, and Start trek reloads the
  // trail, so the speed the leader had just set was silently thrown away.
  test('walking speed survives pressing Start trek', () async {
    run(2);
    await send(Cmd.setSpeed(2, 4.0));
    await send(Cmd.trekStart());
    expect(sim.nodes[2]!.speed, 4.0);
  });

  test('both coordinates move on a trail that turns', () async {
    await send(Cmd.setTrail(1)); // Valley Loop turns east halfway
    await send(Cmd.setSpeed(GuideBle.broadcastId, 5.0));
    await send(Cmd.trekStart());
    run(1);
    final lats = <double>{}, lons = <double>{};
    for (var i = 0; i < 20; i++) {
      run(10);
      lats.add(sim.nodes[3]!.pos.lat);
      lons.add(sim.nodes[3]!.pos.lon);
    }
    expect(lats.length, greaterThan(5));
    expect(lons.length, greaterThan(5));
  });

  test(
    'dismissing an SOS on the Guide does not close it on the node',
    () async {
      run(2);
      sim.pressSos(sim.nodes[3]!);
      run(1);
      expect(node(3)!.sos, isTrue);

      await send(Cmd.clearSos());
      expect(node(3)!.sos, isFalse);

      run(12); // the next idle poll
      expect(
        node(3)!.sos,
        isTrue,
        reason: 'the node still has its incident open',
      );

      sim.standDown(sim.nodes[3]!);
      run(1);
      expect(node(3)!.sos, isFalse);
    },
  );

  group('trek lifecycle', () {
    // What Start trek means to a node: stand at the trailhead until the
    // leader starts, walk at your own pace, stop at the end or when told.

    test('hikers wait at the trailhead until the trek starts', () {
      run(2);
      final before = {for (final n in sim.trailNodes) n.id: n.distanceAlong};
      run(40);
      for (final n in sim.trailNodes) {
        expect(
          n.distanceAlong,
          before[n.id],
          reason: '${n.label} walked while idle',
        );
        expect(
          n.distanceAlong,
          lessThanOrEqualTo(20),
          reason: 'at the trailhead',
        );
      }
    });

    test(
      'after Start they set off at their own pace and stop at the end',
      () async {
        // Perfect links, so every node hears the start poll at once and only
        // pace separates them. (With node 4's default weak link it can miss the
        // "go" poll and set off one poll late -- faithful, but not this test.)
        for (final n in sim.trailNodes) {
          sim.setLinkQuality(n, 1.0);
        }
        run(2);
        await send(Cmd.setSpeed(GuideBle.broadcastId, 5.0));
        // What "Spread the group" sends: a speed per node.
        await send(Cmd.setSpeed(3, 4.5));
        await send(Cmd.setSpeed(4, 5.5));
        await send(Cmd.trekStart());
        run(60);
        final n3 = sim.nodes[3]!, n4 = sim.nodes[4]!;
        expect(n3.distanceAlong, greaterThan(100));
        expect(
          n4.distanceAlong - n3.distanceAlong,
          greaterThan(40),
          reason: 'a metre a second apart for a minute, from 5 m apart',
        );

        run(600); // long enough to finish a kilometre at 4.5 m/s
        for (final n in sim.trailNodes.where((n) => n.powered)) {
          expect(n.arrived, isTrue, reason: '${n.label} should have finished');
        }
        final done = n3.distanceAlong;
        run(30);
        expect(n3.distanceAlong, done, reason: 'no bouncing back from the end');
      },
    );

    test('End trek stops everyone where they are', () async {
      // A node on a lossy link can miss the "stop" poll and walk on until the
      // next one; that is covered by the poll, not by this test.
      for (final n in sim.trailNodes) {
        sim.setLinkQuality(n, 1.0);
      }
      run(2);
      await send(Cmd.setSpeed(GuideBle.broadcastId, 3.0));
      await send(Cmd.trekStart());
      run(20);
      await send(Cmd.trekStop());
      run(2); // the poll that carries the news goes out 300 ms later
      final at = {for (final n in sim.trailNodes) n.id: n.distanceAlong};
      run(30);
      for (final n in sim.trailNodes) {
        expect(n.distanceAlong, closeTo(at[n.id]!, 0.001), reason: n.label);
      }
    });

    test(
      'a second Start does not send everyone back to the trailhead',
      () async {
        run(2);
        await send(Cmd.setSpeed(GuideBle.broadcastId, 3.0));
        await send(Cmd.trekStart());
        run(30);
        final walked = sim.nodes[2]!.distanceAlong;
        await send(Cmd.trekStart());
        run(1);
        expect(sim.nodes[2]!.distanceAlong, greaterThanOrEqualTo(walked));
      },
    );

    test('the trail and group are locked while the trek runs', () async {
      run(2);
      await send(Cmd.trekStart());
      run(1);
      await send(Cmd.setTrail(2));
      expect(
        roster().activeTrailId,
        compiled[0].id,
        reason: 'trail change refused',
      );

      await send(Cmd.setEnrollment([2, 3, 4, 5]));
      expect(
        roster().nodes.any((n) => n.id == 5),
        isFalse,
        reason: 'enrolment change refused',
      );

      await send(Cmd.trekStop());
      await send(Cmd.setTrail(2));
      expect(
        roster().activeTrailId,
        compiled[2].id,
        reason: 'unlocked after the end',
      );
    });
  });

  group('pause', () {
    test(
      'everyone stands still and the clock stops, then both resume',
      () async {
        for (final n in sim.trailNodes) {
          sim.setLinkQuality(n, 1.0);
        }
        run(2);
        await send(Cmd.setSpeed(GuideBle.broadcastId, 3.0));
        await send(Cmd.trekStart());
        run(20);
        await send(Cmd.trekPause(true));
        run(2); // the poll that carries it goes out 300 ms later
        expect(roster().paused, isTrue);
        expect(roster().trekRunning, isTrue, reason: 'paused, not ended');
        final at = {for (final n in sim.trailNodes) n.id: n.distanceAlong};
        final clock = roster().trekSeconds!;
        expect(node(2)!.walking, isFalse);

        run(60);
        for (final n in sim.trailNodes) {
          expect(n.distanceAlong, closeTo(at[n.id]!, 0.001), reason: n.label);
        }
        expect(
          roster().trekSeconds,
          clock,
          reason: 'the trek clock is stopped',
        );

        // Setup stays locked while paused.
        await send(Cmd.setTrail(2));
        expect(roster().activeTrailId, compiled[0].id);

        await send(Cmd.trekPause(false));
        run(10);
        expect(roster().paused, isFalse);
        expect(sim.nodes[2]!.distanceAlong, greaterThan(at[2]! + 20));
        expect(roster().trekSeconds, inInclusiveRange(clock + 9, clock + 11));
      },
    );

    test('pause is ignored with no trek running', () async {
      run(2);
      await send(Cmd.trekPause(true));
      expect(roster().paused, isFalse);
    });
  });

  group('walking speed', () {
    // Hardware bug: SET_SPEED was one unacknowledged frame. Lost, and the node
    // kept its old speed while the app showed the new one.
    test(
      'a speed change reaches a node whose link drops most frames',
      () async {
        sim.setLinkQuality(sim.nodes[4]!, 0.3);
        run(2);
        await send(Cmd.setSpeed(4, 3.0));
        run(90);
        expect(sim.nodes[4]!.speed, 3.0);
        expect(node(4)!.speed, 3.0);
        expect(node(4)!.speedPending, isFalse);
      },
    );

    test('each node keeps its own speed, shown on the roster', () async {
      for (final n in sim.trailNodes) {
        sim.setLinkQuality(n, 1.0);
      }
      run(2);
      await send(Cmd.setSpeed(2, 3.0));
      await send(Cmd.setSpeed(3, 1.0));
      run(2);
      expect(node(2)!.speed, 3.0);
      expect(node(3)!.speed, 1.0);
      expect(node(4)!.speed, 1.4, reason: 'untouched');

      await send(Cmd.trekStart());
      run(30);
      expect(
        sim.nodes[2]!.distanceAlong,
        greaterThan(sim.nodes[3]!.distanceAlong),
      );
      expect(node(2)!.walking, isTrue);
    });

    test('the pending flag shows until the node confirms', () async {
      sim.setLinkQuality(sim.nodes[3]!, 0.0); // nothing gets through
      run(2);
      await send(Cmd.setSpeed(3, 4.0));
      expect(node(3)!.wantSpeed, 4.0);
      expect(node(3)!.speedPending, isTrue);
    });

    test('a node that joins late is brought to the group speed', () async {
      run(2);
      await send(Cmd.setSpeed(GuideBle.broadcastId, 2.5));
      sim.setPowered(sim.nodes[5]!, true); // boots at the default 1.4
      run(30);
      expect(sim.nodes[5]!.speed, 2.5);
    });

    // Hardware bug: a node that finished one trek at the far end stayed there
    // if it missed the one SET_TRAIL broadcast at the next start.
    test(
      'a new trek sends a finished hiker back even without SET_TRAIL',
      () async {
        for (final n in sim.trailNodes) {
          sim.setLinkQuality(n, 1.0);
        }
        run(2);
        await send(Cmd.setSpeed(GuideBle.broadcastId, 10.0));
        await send(Cmd.trekStart());
        run(300);
        expect(sim.nodes[3]!.arrived, isTrue);
        expect(node(3)!.arrived, isTrue);
        await send(Cmd.trekStop());
        run(2);

        sim.setLinkQuality(sim.nodes[3]!, 0.0); // misses the start broadcast
        await send(Cmd.trekStart());
        sim.setLinkQuality(sim.nodes[3]!, 1.0);
        run(20); // ...but hears a poll
        expect(sim.nodes[3]!.arrived, isFalse);
        expect(sim.nodes[3]!.distanceAlong, lessThan(300));
        expect(sim.nodes[3]!.seenTrekNo, 2);
      },
    );
  });

  group('silence and help', () {
    // A hiker who has stopped transmitting is what a fall looks like from the
    // Guide's side, so it is an alert rather than a grey row.
    test('a node that goes quiet raises an alarm, and clears on return', () {
      run(2);
      expect(node(3)!.lostContact, isFalse);

      sim.setPowered(sim.nodes[3]!, false);
      run(20);
      expect(node(3)!.lostContact, isFalse, reason: 'not yet -- one poll');
      run(40);
      expect(node(3)!.lostContact, isTrue);
      expect(node(2)!.lostContact, isFalse, reason: 'only the quiet one');

      sim.setPowered(sim.nodes[3]!, true);
      run(5);
      expect(node(3)!.lostContact, isFalse);
    });

    test('a node that never reported is missing, not silent', () async {
      run(2);
      await send(Cmd.setEnrollment([2, 3, 4, 5]));
      run(60);
      expect(node(5)!.missing, isTrue);
      expect(node(5)!.lostContact, isFalse);
    });

    test('telling a hiker help is coming reaches the node', () async {
      sim.setLinkQuality(sim.nodes[3]!, 1.0);
      run(2);
      sim.pressSos(sim.nodes[3]!);
      run(1);
      expect(node(3)!.sos, isTrue);
      expect(node(3)!.helpComing, isFalse);

      await send(Cmd.helpComing(3, true));
      run(2);
      expect(sim.nodes[3]!.helpComing, isTrue);
      expect(node(3)!.helpComing, isTrue, reason: 'the node confirms it');

      // Standing the incident down ends the help message with it.
      sim.standDown(sim.nodes[3]!);
      run(2);
      expect(node(3)!.helpComing, isFalse);
    });

    test('the mesh stats answer what the Guide has actually done', () async {
      final out = <List<int>>[];
      final sub = sim.logStream.listen(out.add);
      run(30);
      await send(Cmd.getStats());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await sub.cancel();

      final m = MeshStats.decode(out.single)!;
      expect(m.pollsSent, greaterThan(0));
      expect(m.received, greaterThan(0));
      expect(m.uptimeSeconds, inInclusiveRange(28, 32));
      // No relays are modelled here, and the panel says so rather than
      // inventing traffic.
      expect(m.relayed, 0);
      expect(m.duplicates, 0);
    });
  });

  group('trek log files', () {
    Future<List<List<int>>> collect(List<int> cmd, int endTag) async {
      final out = <List<int>>[];
      final sub = sim.logStream.listen(out.add);
      await send(cmd);
      while (out.isEmpty || out.last.first != endTag) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await sub.cancel();
      return out;
    }

    Future<List<LogFileInfo>> list() async => [
      for (final m in await collect(Cmd.listLogs(), GuideBle.logListEndTag))
        ?LogFileInfo.decode(m),
    ];

    test(
      'each trek gets its own file, and nothing is logged between',
      () async {
        run(2);
        await send(Cmd.trekStart(DateTime(2026, 9, 24, 10, 15)));
        run(20);
        await send(Cmd.trekStop());
        run(60); // idle polls: not logged
        await send(Cmd.trekStart());
        run(10);

        final files = await list();
        expect(files.map((f) => f.trekNo), [2, 1]);
        expect(files[0].inProgress, isTrue);
        expect(files[1].inProgress, isFalse);
        expect(files[1].startedAt, DateTime(2026, 9, 24, 10, 15));
        expect(files[1].trailName, 'Ridge Line');

        final msgs = await collect(Cmd.requestLog(1), GuideBle.logEndTag);
        expect(msgs.first.first, GuideBle.logBeginTag);
        final csv = String.fromCharCodes([
          for (final m in msgs)
            if (m.first == GuideBle.logChunkTag) ...m.sublist(1),
        ]);
        expect(csv.startsWith('#trek,1,'), isTrue);
        expect('TREK_START'.allMatches(csv).length, 1);
        expect('TREK_END'.allMatches(csv).length, 1);
      },
    );

    test('an SOS between treks goes to the alerts file', () async {
      run(2);
      sim.pressSos(sim.nodes[2]!);
      run(2);
      final files = await list();
      expect(files.single.trekNo, GuideBle.outsideTreksNo);
    });

    test('delete one, then clear the card; both refused mid-trek', () async {
      run(2);
      for (var i = 0; i < 3; i++) {
        await send(Cmd.trekStart());
        run(5);
        await send(Cmd.trekStop());
        run(1);
      }
      await send(Cmd.deleteLog(2));
      expect((await list()).map((f) => f.trekNo), [3, 1]);

      await send(Cmd.trekStart());
      await send(Cmd.deleteLog(GuideBle.allLogs));
      expect((await list()).length, 3, reason: 'locked during a trek');

      await send(Cmd.trekStop());
      await send(Cmd.deleteLog(GuideBle.allLogs));
      expect(await list(), isEmpty);
    });
  });

  group('trail upload and distribution', () {
    late TrailDef upload;

    setUp(() => upload = load('synthetic_recording.gpx', exact: false));

    Future<void> uploadAll(PackedTrail p, {int perWrite = 50}) async {
      await send(Cmd.trailBegin(p, 'Test'));
      for (var s = 0; s < p.count; s += perWrite) {
        final n = (p.count - s).clamp(0, perWrite);
        await send(Cmd.trailData(p, s, n));
      }
      await send(Cmd.trailCommit(p.id));
    }

    test('reaches every node, including one on a lossy link', () async {
      run(2);
      await uploadAll(upload.packed);

      expect(roster().activeTrailId, upload.id);
      expect(roster().trailIndex, GuideBle.uploadedTrailIndex);
      expect(roster().distributing, isTrue);
      expect(roster().unsynced.map((n) => n.id), containsAll([2, 3, 4]));

      // Node 4 loses a quarter of its frames. The carousel's repetition is
      // what gets it there; give it a few passes and several polls.
      run(90);
      expect(roster().unsynced, isEmpty);
      expect(roster().distributing, isFalse);
      for (final id in [2, 3, 4]) {
        expect(sim.nodes[id]!.trail!.id, upload.id, reason: 'node $id');
      }
    });

    test('a corrupted upload is refused and changes nothing', () async {
      run(2);
      final p = upload.packed;
      await send(Cmd.trailBegin(p, 'Test'));
      for (var s = 0; s < p.count; s += 50) {
        final n = (p.count - s).clamp(0, 50);
        final frame = Cmd.trailData(p, s, n);
        if (s == 50) frame[9] ^= 0x01; // one bit flipped in flight
        await send(frame);
      }
      await send(Cmd.trailCommit(p.id));

      expect(roster().activeTrailId, compiled[0].id);
      expect(roster().distributing, isFalse);
    });

    test(
      'a node that is switched off does not keep the carousel running',
      () async {
        run(2);
        sim.setPowered(sim.nodes[4]!, false);
        await uploadAll(upload.packed);
        run(60);

        // Still honestly reported as not holding the trail...
        expect(roster().unsynced.map((n) => n.id), [4]);
        // ...but no longer worth transmitting to.
        expect(roster().distributing, isFalse);

        sim.setPowered(sim.nodes[4]!, true);
        run(60);
        expect(roster().unsynced, isEmpty);
      },
    );

    test('selecting a compiled trail again brings every node back', () async {
      run(2);
      await uploadAll(upload.packed);
      run(90);
      await send(Cmd.setTrail(2));
      run(15);
      expect(roster().activeTrailId, compiled[2].id);
      expect(roster().unsynced, isEmpty);
    });
  });
}
