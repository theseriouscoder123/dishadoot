import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:dishadoot/ble/protocol.dart';
import 'package:dishadoot/sim/sim_guide.dart';
import 'package:dishadoot/trails/trail_def.dart';
import 'package:dishadoot/trek/hiker_names.dart';
import 'package:dishadoot/trek/trek_summary.dart';

/// Rows in the Guide's exact CSV format. Positions step 10 m north per row so
/// the distance figure has a known answer.
String row(
  int s,
  String event,
  int src,
  String path, {
  int batt = 90,
  int rssi = -70,
  int step = 0,
}) =>
    '${s * 1000},$event,$src,0,${(18.5 + step * 10 / 111194.9).toStringAsFixed(6)},73.800000,$path,$batt,$rssi';

void main() {
  const header = 'ms,event,srcId,seq,lat,lon,pathState,batt,rssi';

  test('paused time is left out of the duration', () {
    final csv = [
      '#trek,4,1790000000,0,36017CF4,Valley Loop',
      header,
      row(0, 'TREK_START', 1, '36017CF4'),
      row(10, 'STATUS', 2, 'IN_PATH'),
      row(20, 'TREK_PAUSE', 1, '36017CF4'),
      row(80, 'STATUS', 2, 'IN_PATH'),
      row(100, 'TREK_RESUME', 1, '36017CF4'),
      row(110, 'TREK_PAUSE', 1, '36017CF4'),
      row(130, 'TREK_END', 1, '36017CF4'), // ended while paused
    ].join('\n');
    final t = TrekLog.parse(csv).single;
    expect(t.pausedMs, 80000 + 20000);
    expect(t.durationMs, 30000);
    expect(t.trekNo, 4);
    expect(t.trailName, 'Valley Loop');
  });

  group('one trek, worked by hand', () {
    // Node 2: reports every 10 s. Off the corridor from 30 s to 60 s. SOS at
    // 70 s with two retries, stood down at 100 s. Then silent from 100 s to
    // 160 s. Trek ends at 180 s.
    final csv = [
      header,
      row(0, 'TREK_START', 1, '36017CF4'),
      row(10, 'STATUS', 2, 'IN_PATH', batt: 100, step: 1),
      row(20, 'STATUS', 2, 'IN_PATH', step: 2),
      row(30, 'STATUS', 2, 'OUT_PATH', step: 3),
      row(40, 'STATUS', 2, 'OUT_PATH', step: 4),
      row(45, 'CORRIDOR', 1, 'OUT_PATH'),
      row(50, 'STATUS', 2, 'OUT_PATH', step: 5),
      row(55, 'CORRIDOR', 1, 'IN_PATH'),
      row(60, 'STATUS', 2, 'IN_PATH', step: 6),
      row(70, 'SOS', 2, 'SOS', step: 7),
      row(75, 'SOS', 2, 'SOS', step: 7),
      row(80, 'SOS', 2, 'SOS', step: 7),
      row(90, 'STATUS', 2, 'SOS', rssi: -91, step: 7),
      row(100, 'STATUS', 2, 'IN_PATH', batt: 84, step: 8),
      row(160, 'STATUS', 2, 'IN_PATH', batt: 82, step: 9),
      row(180, 'TREK_END', 1, '36017CF4'),
    ].join('\n');

    late TrekRecord t;
    late HikerStats n2;
    setUp(() {
      final treks = TrekLog.parse(csv);
      expect(treks, hasLength(1));
      t = treks.single;
      n2 = t.hikers.firstWhere((h) => h.id == 2);
    });

    test('trek boundaries come from the markers', () {
      expect(t.durationMs, 180000);
      expect(t.endedCleanly, isTrue);
      expect(t.trailIdHex, '36017CF4');
    });

    test('time off trail is counted between reports', () {
      // OUT at 30, 40, 50; back IN at 60 -> 30 s, one episode.
      expect(n2.offTrailMs, 30000);
      expect(n2.offTrailEpisodes, 1);
    });

    test('SOS retries are one incident, not three', () {
      expect(n2.sosIncidents, 1);
      expect(t.sosTotal, 1);
    });

    test('longest silence is the 60 s gap, not the poll interval', () {
      expect(n2.longestSilenceMs, 60000);
      expect(t.longestSilence!.id, 2);
    });

    test('distance, battery and signal', () {
      expect(n2.distanceM, closeTo(80, 0.5)); // 9 fixes, 10 m apart
      expect(n2.batteryStart, 100);
      expect(n2.batteryEnd, 82);
      expect(n2.weakestRssi, -91);
      expect(n2.reports, 9);
    });

    test('the Guide gets its own off-trail time from CORRIDOR rows', () {
      final g = t.hikers.firstWhere((h) => h.isGuide);
      expect(g.offTrailMs, 10000);
      expect(g.offTrailEpisodes, 1);
    });
  });

  test('a Guide restart splits the log and closes the open trek', () {
    final csv = [
      header,
      row(0, 'TREK_START', 1, 'AAAAAAAA'),
      row(10, 'STATUS', 2, 'IN_PATH'),
      row(20, 'STATUS', 2, 'IN_PATH'),
      // Guide rebooted: the clock starts again from zero.
      row(1, 'TREK_START', 1, 'BBBBBBBB'),
      row(5, 'STATUS', 2, 'IN_PATH'),
      row(9, 'TREK_END', 1, 'BBBBBBBB'),
    ].join('\n');
    final treks = TrekLog.parse(csv);
    expect(treks, hasLength(2));
    expect(treks[0].endedCleanly, isFalse, reason: 'cut short by the restart');
    expect(treks[0].trailIdHex, 'AAAAAAAA');
    expect(treks[1].endedCleanly, isTrue);
    expect(treks[1].durationMs, 8000);
  });

  test('a log without trek markers is summarised since the last boot', () {
    final csv = [
      header,
      row(3, 'STATUS', 2, 'IN_PATH'),
      row(9, 'STATUS', 2, 'OUT_PATH'),
    ].join('\n');
    final t = TrekLog.parse(csv).single;
    expect(t.hasMarkers, isFalse);
    expect(t.durationMs, 6000);
  });

  test('torn lines and the header are skipped, not fatal', () {
    final csv = [
      header,
      'garbage',
      '12,STATUS',
      row(0, 'TREK_START', 1, 'X'),
      row(4, 'TREK_END', 1, 'X'),
    ].join('\n');
    expect(TrekLog.parse(csv), hasLength(1));
    expect(TrekLog.parse(''), isEmpty);
  });

  test('durations read naturally', () {
    expect(formatDuration(45000), '45 s');
    expect(formatDuration(200000), '3 min 20 s');
    expect(formatDuration(3840000), '1 h 04 min');
  });

  test('hiker labels keep the box id in front of the name', () async {
    final names = HikerNames.instance;
    await names.set(3, '  Priya  ');
    expect(names.label(3), 'Node 3 · Priya');
    expect(names.short(3), 'Priya');
    expect(names.label(4), 'Node 4');
    await names.set(3, '');
    expect(names.label(3), 'Node 3');
  });

  // End to end: the simulator writes the log exactly as the Guide does, and
  // the summary has to find in it what actually happened on the trek.
  test('a simulated trek summarises to what happened on it', () async {
    TrailDef load(String f) => TrailDef.fromGpx(
      File('assets/trails/$f').readAsStringSync(),
      fileName: f,
      source: TrailSource.bundled,
      exact: true,
    );
    final sim = SimGuide(
      compiledTrails: [load('ridge_line.gpx'), load('valley_loop.gpx')],
    )..start(realTime: false);
    for (final n in sim.trailNodes) {
      sim.setLinkQuality(n, 1.0);
    }
    void run(double s) {
      for (var i = 0; i < s * 5; i++) {
        sim.step(200);
      }
    }

    Future<void> send(Uint8List c) => sim.handleCommand(c);

    run(2);
    await send(Cmd.setPollInterval(5));
    await send(Cmd.trekStart());
    run(20);
    await send(Cmd.setDrift(2, 150)); // node 2 wanders off...
    run(40);
    await send(Cmd.setDrift(2, 0)); // ...and comes back
    run(30);
    sim.pressSos(sim.nodes[3]!);
    run(20);
    sim.standDown(sim.nodes[3]!);
    run(10);
    await send(Cmd.trekStop());
    run(1);

    final bytes = BytesBuilder();
    final done = Completer<void>();
    final sub = sim.logStream.listen((c) {
      if (c.first == GuideBle.logChunkTag) bytes.add(c.sublist(1));
      if (c.first == GuideBle.logEndTag) done.complete();
    });
    await send(Cmd.requestLog(1));
    await done.future.timeout(const Duration(seconds: 10));
    await sub.cancel();
    await sim.stop();

    final t = TrekLog.parse(latin1.decode(bytes.takeBytes())).single;
    expect(t.endedCleanly, isTrue);
    // From the file's #trek line.
    expect(t.trekNo, 1);
    expect(t.trailName, 'Ridge Line');
    expect(t.startedAt, isNotNull);
    expect(t.durationMs, inInclusiveRange(120000, 125000));

    final n2 = t.hikers.firstWhere((h) => h.id == 2);
    final n3 = t.hikers.firstWhere((h) => h.id == 3);
    expect(n2.offTrailEpisodes, 1);
    expect(n2.offTrailMs, inInclusiveRange(20000, 60000));
    expect(n2.sosIncidents, 0);
    expect(n3.sosIncidents, 1);
    expect(n3.offTrailEpisodes, 0);
    expect(t.sosTotal, 1);
    // With perfect links and a 5 s poll nobody goes quiet for long.
    expect(t.longestSilence!.longestSilenceMs, lessThan(12000));
  });
}
