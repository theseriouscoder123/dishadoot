import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../ble/protocol.dart';
import '../ble/transport.dart';
import '../geo/geo.dart';
import '../trails/packed_trail.dart';
import '../trails/trail_assembler.dart';
import '../trails/trail_def.dart';

/// A Guide and its trail nodes, running inside the app.
///
/// This models the firmware's behaviour rather than inventing its own: the
/// Guide polls every 10 s idle and every poll interval on a trek, nodes answer
/// 50-300 ms later and report at once when they cross the corridor edge, SOS
/// and stand-down report immediately, dismissing on the Guide does not close
/// the node's incident, and an uploaded trail reaches the nodes by the same
/// chunk carousel -- through the same reassembly rules -- as over the mesh.
///
/// It speaks bytes, not objects: the app decodes the simulator's roster with
/// the decoder it uses for a real Guide. What it cannot model is radio: ESP-NOW
/// timing, LoRa airtime, relay hops. Loss is a per-node probability, no more.
class SimGuide extends ChangeNotifier {
  SimGuide({required List<TrailDef> compiledTrails})
    : _compiled = [
        for (var i = 0; i < compiledTrails.length; i++)
          SimTrail(
            compiledTrails[i].points,
            compiledTrails[i].id,
            i,
            compiledTrails[i].name,
          ),
      ] {
    nodes = {
      for (final n in [
        SimNode(GuideBle.guideId, battery: 92),
        SimNode(2, battery: 100),
        SimNode(3, battery: 96),
        SimNode(4, battery: 88, linkQuality: 0.75),
        // Powered off from the start, so enrolling it shows a node that never
        // reported in.
        SimNode(5, battery: 100, powered: false),
      ])
        n.id: n,
    };
  }

  static const idlePollMs = 10000;
  static const staleAfterS = 30;
  static const _tickMs = 200;
  static const _rosterNotifyMs = 1000;
  static const _carouselGapMs = 150;
  static const _compiledResyncMs = 5000;

  final List<SimTrail> _compiled;
  late final Map<int, SimNode> nodes;
  final _entries = <int, _Entry>{};
  final _rng = math.Random(7);
  final _due = <_Due>[];

  /// Simulated time. Advanced only by [step], so a test can run a whole trek
  /// in microseconds and get the same result every time.
  int _nowMs = 0;

  final _rosterOut = StreamController<List<int>>.broadcast();
  final _logOut = StreamController<List<int>>.broadcast();

  Timer? _timer;
  int _lastNotifyMs = -_rosterNotifyMs;
  int _nextPollMs = 0;
  int _seq = 0;

  bool trekRunning = false;

  /// Mirrors trekPaused in GuideNode.ino: the trek runs on, nobody walks, the
  /// clock stops.
  bool trekPaused = false;
  int _trekStartMs = 0;
  int _pauseStartedMs = 0;
  int _pausedTotalMs = 0;

  /// Time on the trail with pauses left out (trekElapsedMs() in the firmware).
  int get trekElapsedMs =>
      (trekPaused ? _pauseStartedMs : _ms) - _trekStartMs - _pausedTotalMs;
  int pollSeconds = 15;
  bool enrollmentSet = false;

  /// Mirrors trekNo in GuideNode.ino: counts treks, rides in every POLL.
  int trekNo = 0;

  /// The last "everyone" speed, in tenths: what a node that turns up is
  /// brought to.
  int groupSpeedT = 14;
  static const _speedResendMs = 1500;

  /// Mirrors silentAfterMs() on the Guide: three polls with nothing heard.
  static const _silentPolls = 3;
  static const _silentMinMs = 25000;
  int get _silentAfterMs {
    final gap = trekRunning ? pollSeconds * 1000 : idlePollMs;
    final after = gap * _silentPolls + 3000;
    return after < _silentMinMs ? _silentMinMs : after;
  }

  /// What the Guide counts. The simulator has no relays and no corrupt
  /// frames, so those stay at zero rather than being invented.
  int _rx = 0;
  int _tx = 0;
  int _pollsSent = 0;

  late SimTrail _active = _compiled.first;
  SimTrail? _uploaded;

  final _upload = TrailAssembler();
  String _uploadName = '';

  int _carouselPos = -1;
  int _nextCarouselMs = 0;
  int _nextResyncMs = 0;

  /// The SD card: one file per trek number, and number 0 for SOS alerts
  /// raised between treks -- the same layout as /treks on the Guide.
  final files = <int, _SimLogFile>{};
  static const _csvHeader = 'ms,event,srcId,seq,lat,lon,pathState,batt,rssi';
  static const _cardKb = 7580000; // an 8 GB card, as FAT32 reports it

  int get _ms => _nowMs;
  SimNode get _guide => nodes[GuideBle.guideId]!;
  List<SimNode> get trailNodes =>
      nodes.values.where((n) => !n.isGuide).toList()
        ..sort((a, b) => a.id - b.id);

  Stream<List<int>> get rosterStream => _rosterOut.stream;
  Stream<List<int>> get logStream => _logOut.stream;

  bool get distributing =>
      _active.index == GuideBle.uploadedTrailIndex &&
      _unsyncedIds(freshOnly: true).isNotEmpty;

  // ------------------------------------------------------------- lifecycle

  /// Boots every device. With [realTime] a timer drives [step]; tests pass
  /// false and step the clock themselves.
  void start({bool realTime = true}) {
    for (final n in nodes.values) {
      n.load(_active);
    }
    for (final n in trailNodes.where((n) => n.powered)) {
      _schedule(1000 + n.id * 150, () => _statusFrom(n)); // announce on boot
    }
    if (realTime) {
      _timer = Timer.periodic(
        const Duration(milliseconds: _tickMs),
        (_) => step(_tickMs),
      );
    }
  }

  /// Advances simulated time by [ms] and runs one pass of every device.
  void step(int ms) {
    _nowMs += ms;
    _tick(ms / 1000.0);
  }

  Future<void> stop() async {
    _timer?.cancel();
    await _rosterOut.close();
    await _logOut.close();
  }

  // ---------------------------------------------------- simulation controls

  void setPowered(SimNode n, bool on) {
    if (n.powered == on) return;
    n.powered = on;
    if (on) {
      // Boots from its stored trail, as a real node reads NVS.
      n.load(n.trail ?? _active);
      _schedule(1000, () => _statusFrom(n));
    }
    notifyListeners();
  }

  void setLinkQuality(SimNode n, double q) {
    n.linkQuality = q;
    notifyListeners();
  }

  /// One press of the node's GPIO 4 button with no incident open.
  void pressSos(SimNode n) {
    if (!n.powered || n.sosIncident) return;
    n.sosIncident = true;
    _schedule(80, () {
      final e = _entry(n.id);
      _heard(n, e);
      e.sos = true;
      e.pos = n.pos;
      _log('SOS', n.id, e.pos, 'SOS', e.battery, e.rssi);
      _log('SOS_ACK', n.id, const GeoPoint(0, 0), 'ACK', 0, 0);
      _notify();
    });
    notifyListeners();
  }

  /// The double press. The node closes its own incident and reports at once.
  void standDown(SimNode n) {
    if (!n.sosIncident) return;
    n.sosIncident = false;
    n.helpComing = false;
    if (n.powered) _schedule(100, () => _statusFrom(n));
    notifyListeners();
  }

  // ------------------------------------------------------------- the loop

  void _tick(double dt) {
    final now = _ms;

    for (final n in nodes.values) {
      if (!n.powered) continue;
      n.walk(dt);
      n.drainBattery(dt, trekRunning);
      // Nodes judge the corridor for themselves and speak up the moment it
      // changes -- they do not wait to be asked.
      if (n.updateCorridor()) {
        if (n.isGuide) {
          _log(
            'CORRIDOR',
            n.id,
            n.pos,
            n.corridor.outOfPath ? 'OUT_PATH' : 'IN_PATH',
            n.battery.round(),
            0,
          );
        } else {
          _statusFrom(n);
        }
      }
    }
    _updateSelf();

    _runDue(now);

    _watchSilence();

    if (now >= _nextPollMs) {
      _nextPollMs = now + (trekRunning ? pollSeconds * 1000 : idlePollMs);
      _poll();
    }

    _runDistribution(now);

    if (now - _lastNotifyMs >= _rosterNotifyMs) _notify();
  }

  /// Mirrors tickSilenceWatch(): nothing heard for three polls is an alert,
  /// not a grey row.
  void _watchSilence() {
    for (final e in _entries.entries) {
      if (e.key == GuideBle.guideId) continue;
      final v = e.value;
      if (!v.valid || v.silent) continue;
      if (_ms - v.lastSeenMs <= _silentAfterMs) continue;
      v.silent = true;
      _log('SILENT', e.key, v.pos, 'SILENT', v.battery, v.rssi);
      _notify();
    }
  }

  void _poll() {
    _pollsSent++;
    _tx++;
    for (final n in trailNodes) {
      if (!n.powered) continue;
      // The poll or its reply can be lost; the node just misses this round.
      if (_rng.nextDouble() > n.linkQuality) continue;
      // The poll carries the trek flag and number: this is how a node learns
      // to set off from the trailhead, or to stop. A node that misses the poll
      // finds out at the next one, as on the real mesh.
      n.onPoll(trekRunning, trekNo, paused: trekPaused);
      _schedule(50 + _rng.nextInt(250), () => _statusFrom(n));
    }
  }

  void _statusFrom(SimNode n) {
    if (!n.powered) return;
    final e = _entry(n.id);
    _heard(n, e);
    e.pos = n.pos;
    e.out = n.corridor.outOfPath;
    // The node's own view of its incident wins, exactly as in rosterUpdate().
    e.sos = n.sosIncident;
    e.helpComing = n.helpComing;
    e.battery = n.battery.round();
    e.trailId = n.trail?.id ?? 0;
    e.speedT = n.speedTenths;
    e.walk = n.walkFlags;
    if (e.wantSpeedT == 0) e.wantSpeedT = groupSpeedT;
    // Same as rosterUpdate(): a node that disagrees with what the leader
    // asked for is told again. The resend can be lost too.
    if (e.speedT != e.wantSpeedT && _ms - e.lastSpeedSendMs >= _speedResendMs) {
      e.lastSpeedSendMs = _ms;
      _sendSpeed(n, e.wantSpeedT);
    }
    _log(
      'STATUS',
      n.id,
      e.pos,
      e.sos ? 'SOS' : (e.out ? 'OUT_PATH' : 'IN_PATH'),
      e.battery,
      e.rssi,
    );
  }

  void _heard(SimNode n, _Entry e) {
    _rx++;
    _tx++; // the ACK the Guide sends back
    if (e.silent) {
      e.silent = false;
      _log('HEARD', n.id, e.pos, 'HEARD', e.battery, e.rssi);
    }
    e.valid = true;
    if (!enrollmentSet) e.expected = true;
    e.lastSeenMs = _ms;
    e.rssi = _rssiFor(n);
  }

  void _updateSelf() {
    final g = _guide;
    final e = _entry(g.id)
      ..valid = true
      ..expected = true
      ..pos = g.pos
      ..out = g.corridor.outOfPath
      ..battery = g.battery.round()
      ..lastSeenMs = _ms
      ..trailId = _active.id
      ..speedT = g.speedTenths
      ..wantSpeedT = g.speedTenths
      ..walk = g.walkFlags;
    e.rssi = 0;
  }

  /// One SET_SPEED frame to [n]: lost as often as its link loses anything.
  /// When it lands, the node confirms at once, as the firmware does.
  void _sendSpeed(SimNode n, int tenths) {
    if (!n.powered || _rng.nextDouble() > n.linkQuality) return;
    n.speed = tenths / 10.0;
    _schedule(50 + _rng.nextInt(350), () => _statusFrom(n));
  }

  /// Log-distance path loss from the Guide, plus a little noise.
  int _rssiFor(SimNode n) {
    final d = toLocalMeters(n.pos, _guide.pos);
    final m = math.max(1.0, math.sqrt(d.x * d.x + d.y * d.y));
    final noise = (_rng.nextDouble() - 0.5) * 6;
    return (-35 - 22 * math.log(m) / math.ln10 + noise).round().clamp(
      -120,
      -30,
    );
  }

  // ---------------------------------------------------- trail distribution

  /// Nodes that have reported in on a trail other than the Guide's.
  ///
  /// With [freshOnly], only those heard within the stale window. That is the
  /// set worth transmitting for: a node that powered off halfway through a
  /// download still shows as unsynced on the roster -- that is the truth -- but
  /// it must not keep the Guide broadcasting chunks at nobody forever. The
  /// carousel resumes the moment it is heard again.
  List<int> _unsyncedIds({bool freshOnly = false}) => [
    for (final e in _entries.entries)
      if (e.key != GuideBle.guideId &&
          e.value.valid &&
          e.value.trailId != _active.id &&
          (!freshOnly || _ms - e.value.lastSeenMs <= staleAfterS * 1000))
        e.key,
  ];

  void _runDistribution(int now) {
    if (_unsyncedIds(freshOnly: true).isEmpty) {
      _carouselPos = -1;
      return;
    }

    if (_active.index == GuideBle.uploadedTrailIndex) {
      // Carousel: BEGIN, every chunk, BEGIN again... until every node reports
      // the trail. No per-node acks or retransmit requests -- the repetition
      // is the retransmission, which is what makes it work over relays.
      if (now < _nextCarouselMs) return;
      _nextCarouselMs = now + _carouselGapMs;
      _deliverCarouselFrame();
    } else if (now >= _nextResyncMs) {
      // A node on the wrong compiled trail only needs the index again.
      _nextResyncMs = now + _compiledResyncMs;
      for (final n in trailNodes) {
        if (n.powered && _rng.nextDouble() <= n.linkQuality) {
          _applySetTrail(n, _active.index);
        }
      }
    }
  }

  void _deliverCarouselFrame() {
    final t = _uploaded!;
    final packed = t.packed!;
    final chunks = (packed.count + 5) ~/ 6;

    for (final n in trailNodes) {
      if (!n.powered || n.trail?.id == t.id) continue;
      if (_rng.nextDouble() > n.linkQuality) continue;

      if (_carouselPos < 0) {
        n.assembler.begin(
          t.id,
          packed.count,
          packed.originLat7,
          packed.originLon7,
        );
      } else {
        final start = _carouselPos * 6;
        final count = math.min(6, packed.count - start);
        final buf = ByteData(count * 4);
        for (var k = 0; k < count; k++) {
          packed.writePoint(start + k, buf, k * 4);
        }
        n.assembler.addPoints(t.id, start, count, buf.buffer.asUint8List());
        final done = n.assembler.verified();
        if (done != null) {
          n.heldUpload = t;
          n.load(t);
          n.assembler.reset();
          notifyListeners();
        }
      }
    }
    _carouselPos = _carouselPos + 1 >= chunks ? -1 : _carouselPos + 1;
  }

  void _applySetTrail(SimNode n, int index) {
    if (index < _compiled.length) {
      n.load(_compiled[index]);
    } else if (index == GuideBle.uploadedTrailIndex && n.heldUpload != null) {
      n.load(n.heldUpload!);
    }
  }

  // --------------------------------------------------------------- commands

  Future<void> handleCommand(Uint8List d) async {
    if (d.isEmpty) return;
    final v = ByteData.sublistView(d);

    // Mirrors lockedDuringTrek() in GuideNode.ino.
    const locked = {0x01, 0x08, 0x0A, 0x0B, 0x0C, 0x0E};
    if (trekRunning && locked.contains(d[0])) {
      _notify();
      return;
    }

    switch (d[0]) {
      case 0x01 when d.length >= 2:
        _setTrail(d[1]);
      case 0x02:
        if (trekRunning) break; // a second press must not reset everyone
        trekRunning = true;
        trekPaused = false;
        _trekStartMs = _ms;
        _pausedTotalMs = 0;
        trekNo++;
        _guide.onPoll(true, trekNo);
        _nextPollMs = _ms + 500;
        _broadcastSetTrail();
        final unix = d.length >= 5 ? v.getUint32(1, Endian.little) : 0;
        final name = _active.name.replaceAll(',', ' ');
        files[trekNo] = _SimLogFile(
          '#trek,$trekNo,$unix,$_ms,${trailIdHex(_active.id)},$name\n'
          '$_csvHeader\n',
          unix: unix,
          trailId: _active.id,
          trailName: name,
        );
        _log(
          'TREK_START',
          GuideBle.guideId,
          _guide.pos,
          trailIdHex(_active.id),
          0,
          0,
        );
      case 0x03:
        if (!trekRunning) break;
        // Written before the flag drops, so it lands in the trek's own file.
        _log(
          'TREK_END',
          GuideBle.guideId,
          _guide.pos,
          trailIdHex(_active.id),
          0,
          0,
        );
        if (trekPaused) _pausedTotalMs += _ms - _pauseStartedMs;
        trekPaused = false;
        trekRunning = false;
        _guide.onPoll(false, trekNo);
        _nextPollMs =
            _ms + 300; // tell the nodes now, not at the next idle poll
      case 0x0F when d.length >= 2:
        final pause = d[1] != 0;
        if (!trekRunning || pause == trekPaused) break;
        if (pause) {
          _pauseStartedMs = _ms;
        } else {
          _pausedTotalMs += _ms - _pauseStartedMs;
        }
        trekPaused = pause;
        _guide.onPoll(true, trekNo, paused: pause);
        _nextPollMs = _ms + 300; // tell the nodes now
        _log(
          pause ? 'TREK_PAUSE' : 'TREK_RESUME',
          GuideBle.guideId,
          _guide.pos,
          trailIdHex(_active.id),
          0,
          0,
        );
      case 0x04 when d.length >= 4:
        // Unicast to the node, as the firmware does. The Guide does not
        // apply drift to itself.
        final n = nodes[d[1]];
        if (n != null && !n.isGuide && n.powered) {
          n.driftTarget = v.getInt16(2, Endian.little).toDouble();
        }
      case 0x05 when d.length >= 3:
        final s = v.getUint16(1, Endian.little);
        if (s >= 2) pollSeconds = s;
      case 0x06:
        for (final e in _entries.values) {
          e.sos = false;
        }
      case 0x07:
        _streamLog(d.length >= 3 ? v.getUint16(1, Endian.little) : trekNo);
      case 0x0D:
        _streamList();
      case 0x10 when d.length >= 3:
        // Unicast, and it can be lost like any other frame; the node confirms
        // it in its next STATUS, which is what the app actually shows.
        final n = nodes[d[1]];
        _tx++;
        if (n != null && n.powered && _rng.nextDouble() <= n.linkQuality) {
          n.helpComing = d[2] != 0;
          _schedule(50 + _rng.nextInt(250), () => _statusFrom(n));
        }
        _log(
          d[2] != 0 ? 'HELP_COMING' : 'HELP_WITHDRAWN',
          d[1],
          _entry(d[1]).pos,
          'SOS',
          _entry(d[1]).battery,
          _entry(d[1]).rssi,
        );
      case 0x11:
        _sendStats();
      case 0x0E when d.length >= 3:
        final no = v.getUint16(1, Endian.little);
        if (no == GuideBle.allLogs) {
          files.clear();
        } else {
          files.remove(no);
        }
      case 0x08:
        _setEnrollment(d.sublist(1));
      case 0x09 when d.length >= 3:
        // Remembered per node, then sent -- and the frame may be lost, which
        // is what the resend in _statusFrom is for.
        final all = d[1] == GuideBle.broadcastId;
        if (all) groupSpeedT = d[2];
        for (final n in nodes.values) {
          if (!all && d[1] != n.id) continue;
          _entry(n.id)
            ..wantSpeedT = d[2]
            ..lastSpeedSendMs = _ms;
          if (n.isGuide) {
            n.speed = d[2] / 10.0;
          } else {
            _sendSpeed(n, d[2]);
          }
        }
      case 0x0A when d.length >= 16:
        _upload.begin(
          v.getUint32(1, Endian.little),
          v.getUint16(5, Endian.little),
          v.getInt32(7, Endian.little),
          v.getInt32(11, Endian.little),
        );
        final nameLen = math.min(d[15], d.length - 16);
        _uploadName = latin1.decode(d.sublist(16, 16 + nameLen));
      case 0x0B when d.length >= 8:
        final n = d[7];
        if (d.length >= 8 + n * 4) {
          _upload.addPoints(
            v.getUint32(1, Endian.little),
            v.getUint16(5, Endian.little),
            n,
            d.sublist(8, 8 + n * 4),
          );
        }
      case 0x0C when d.length >= 5:
        _commitUpload(v.getUint32(1, Endian.little));
    }
    _notify();
  }

  void _setTrail(int index) {
    if (index < _compiled.length) {
      _active = _compiled[index];
    } else if (index == GuideBle.uploadedTrailIndex && _uploaded != null) {
      _active = _uploaded!;
    } else {
      return;
    }
    _broadcastSetTrail();
    notifyListeners();
  }

  void _broadcastSetTrail() {
    _guide.load(_active);
    for (final n in trailNodes) {
      if (n.powered && _rng.nextDouble() <= n.linkQuality) {
        _applySetTrail(n, _active.index);
      }
    }
  }

  void _commitUpload(int id) {
    final packed = _upload.id == id ? _upload.verified() : null;
    _upload.reset();
    if (packed == null) return; // corrupt or incomplete: nothing changes

    _uploaded = SimTrail(
      packed.unpack(),
      packed.id,
      GuideBle.uploadedTrailIndex,
      _uploadName,
      packed: packed,
    );
    _active = _uploaded!;
    _guide.load(_active);
    _guide.heldUpload = _uploaded;
    _carouselPos = -1;
    _log('TRAIL', GuideBle.guideId, _active.points.first, trailIdHex(id), 0, 0);
    notifyListeners();
  }

  void _setEnrollment(List<int> ids) {
    for (final e in _entries.values) {
      e.expected = false;
    }
    _entry(GuideBle.guideId).expected = true;
    enrollmentSet = ids.isNotEmpty;
    for (final id in ids) {
      if (id >= 1 && id < GuideBle.rosterMax) _entry(id).expected = true;
    }
    if (!enrollmentSet) {
      for (final e in _entries.values) {
        if (e.valid) e.expected = true;
      }
    }
    // Drop rows that are neither heard nor expected, as the firmware's roster
    // simply stops listing them.
    _entries.removeWhere((_, e) => !e.valid && !e.expected);
  }

  // --------------------------------------------------------------- outputs

  List<int> trailInfo() {
    final all = [..._compiled, ?_uploaded];
    final b = BytesBuilder()..add([0x01, all.length]);
    for (final t in all) {
      final name = latin1.encode(
        t.name.length > 20 ? t.name.substring(0, 20) : t.name,
      );
      final len = t.length.round().clamp(0, 65535);
      b.add([t.index, len & 0xFF, len >> 8, name.length, ...name]);
    }
    return b.takeBytes();
  }

  List<int> rosterBytes() {
    final now = _ms;
    final unsynced = _unsyncedIds().toSet();
    final list = <NodeStatus>[];
    for (var id = 1; id < GuideBle.rosterMax; id++) {
      final e = _entries[id];
      if (e == null || (!e.valid && !e.expected)) continue;
      final age = e.valid ? (now - e.lastSeenMs) ~/ 1000 : 0;
      var flags = 0;
      if (e.out) flags |= 0x01;
      if (e.sos) flags |= 0x02;
      if (e.valid && age > staleAfterS) flags |= 0x04;
      if (id == GuideBle.guideId) flags |= 0x08;
      if (e.expected) flags |= 0x10;
      if (!e.valid) flags |= 0x20;
      if (e.valid && !unsynced.contains(id)) flags |= 0x40;
      if (e.silent) flags |= 0x80;
      list.add(
        NodeStatus(
          id: id,
          flags: flags,
          battery: e.battery,
          rssi: e.rssi,
          ageSeconds: age,
          lat: e.valid ? e.pos.lat : 0,
          lon: e.valid ? e.pos.lon : 0,
          speedTenths: e.speedT,
          wantSpeedTenths: e.wantSpeedT == 0 ? groupSpeedT : e.wantSpeedT,
          walkFlags: e.walk | (e.helpComing ? 0x04 : 0),
        ),
      );
    }
    return encodeRosterV4(
      trekRunning: trekRunning,
      paused: trekPaused,
      trekSeconds: trekRunning ? trekElapsedMs ~/ 1000 : 0,
      sdReady: true,
      distributing: distributing,
      trailIndex: _active.index,
      activeTrailId: _active.id,
      pollSeconds: pollSeconds,
      trekNo: trekNo,
      nodes: list,
    );
  }

  void _notify() {
    _lastNotifyMs = _ms;
    if (!_rosterOut.isClosed) _rosterOut.add(rosterBytes());
  }

  Future<void> _streamLog(int no) async {
    final f = files[no];
    final bytes = latin1.encode(f?.text.toString() ?? '');
    final begin = ByteData(7)
      ..setUint8(0, GuideBle.logBeginTag)
      ..setUint16(1, no, Endian.little)
      ..setUint32(3, bytes.length, Endian.little);
    _logOut.add(begin.buffer.asUint8List());
    for (var i = 0; i < bytes.length; i += 180) {
      if (_logOut.isClosed) return;
      final end = math.min(i + 180, bytes.length);
      _logOut.add([GuideBle.logChunkTag, ...bytes.sublist(i, end)]);
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    if (!_logOut.isClosed) _logOut.add([GuideBle.logEndTag]);
  }

  /// The same packet the Guide sends for [Cmd.getStats].
  void _sendStats() {
    if (_logOut.isClosed) return;
    var rows = 0;
    for (final f in files.values) {
      rows += f.rows;
    }
    _logOut.add(
      MeshStats(
        received: _rx,
        delivered: _rx,
        duplicates: 0, // no relays here, so nothing arrives twice
        relayed: 0,
        transmitted: _tx,
        txFailed: 0,
        queueDrops: 0,
        malformed: 0,
        pollsSent: _pollsSent,
        loggedRows: rows,
        uptimeSeconds: _ms ~/ 1000,
        freeHeapKb: 182,
        receivedAt: DateTime.now(),
        // The simulator stands in for a Guide on ESP-NOW, where a packet is
        // gone in about a millisecond whatever its length.
        pollAirtimeUs: 1000,
        statusAirtimeUs: 1000,
        radioName: 'ESP-NOW (sim)',
      ).encode(),
    );
  }

  Future<void> _streamList() async {
    final nos = files.keys.toList()..sort((a, b) => b.compareTo(a));
    var used = 0;
    for (final no in nos) {
      final f = files[no]!;
      final size = latin1.encode(f.text.toString()).length;
      used += size;
      if (_logOut.isClosed) return;
      _logOut.add(
        LogFileInfo(
          trekNo: no,
          sizeBytes: size,
          startedAt: f.unix == 0
              ? null
              : DateTime.fromMillisecondsSinceEpoch(f.unix * 1000),
          trailId: f.trailId,
          inProgress: trekRunning && no == trekNo,
          trailName: f.trailName,
        ).encode(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    final end = ByteData(9)
      ..setUint8(0, GuideBle.logListEndTag)
      ..setUint32(1, (used + 1023) ~/ 1024, Endian.little)
      ..setUint32(5, _cardKb, Endian.little);
    if (!_logOut.isClosed) _logOut.add(end.buffer.asUint8List());
  }

  /// Mirrors logEvent(): during a trek every row goes to that trek's file;
  /// between treks only an SOS and its ACK are kept, in file 0.
  void _log(
    String event,
    int src,
    GeoPoint p,
    String path,
    int batt,
    int rssi,
  ) {
    final _SimLogFile f;
    if (trekRunning) {
      final t = files[trekNo];
      if (t == null) return;
      f = t;
    } else if (event == 'SOS' || event == 'SOS_ACK') {
      f = files.putIfAbsent(
        GuideBle.outsideTreksNo,
        () => _SimLogFile('#alerts\n$_csvHeader\n'),
      );
    } else {
      return;
    }
    // Capped so a simulator left running all afternoon stays small.
    if (f.rows >= 6000) return;
    f.text.writeln(
      '$_ms,$event,$src,${_seq++},${p.lat.toStringAsFixed(6)},'
      '${p.lon.toStringAsFixed(6)},$path,$batt,$rssi',
    );
    f.rows++;
  }

  // ---------------------------------------------------------------- helpers

  _Entry _entry(int id) => _entries.putIfAbsent(id, _Entry.new);

  void _schedule(int delayMs, void Function() fn) =>
      _due.add(_Due(_ms + delayMs, fn));

  void _runDue(int now) {
    final ready = _due.where((d) => d.atMs <= now).toList();
    _due.removeWhere((d) => d.atMs <= now);
    for (final d in ready) {
      d.fn();
    }
  }
}

/// One simulated device, walking the trail the way SimulatedWalker does.
class SimNode {
  SimNode(
    this.id, {
    required double battery,
    this.powered = true,
    this.linkQuality = 0.95,
  }) : battery = battery.toDouble();

  final int id;
  bool powered;

  /// Chance that any one frame reaches this node, and its reply gets back.
  double linkQuality;

  bool sosIncident = false;

  /// The leader told this node a person is coming. Mirrors helpComing in
  /// TrailNode.ino: the node's own light and buzzer change.
  bool helpComing = false;
  double battery;

  /// Walking speed in m/s, as this node last heard it from the Guide.
  double speed = 1.4;
  double driftTarget = 0;

  /// Whether this node believes a trek is running -- learned from the POLL,
  /// so it can lag the Guide by a missed poll, exactly like the firmware.
  bool trekLive = false;

  /// The trek this node last set off on (seenTrekNo in TrailNode.ino).
  int seenTrekNo = 0;

  bool get arrived => trail != null && _distance >= trail!.length;
  bool trekPaused = false;
  bool get walking => trekLive && !trekPaused && !arrived;
  double get distanceAlong => _distance;

  int get speedTenths => (speed * 10).round().clamp(0, 255);
  int get walkFlags => (walking ? 0x01 : 0) | (arrived ? 0x02 : 0);

  /// Mirrors onPollReceived(): a new trek number sends the node back to the
  /// trailhead before it sets off, whether or not it heard SET_TRAIL.
  void onPoll(bool live, int trekNo, {bool paused = false}) {
    trekLive = live;
    trekPaused = live && paused;
    if (live && trekNo != 0 && trekNo != seenTrekNo) {
      seenTrekNo = trekNo;
      final t = trail;
      if (t != null) load(t);
    }
  }

  SimTrail? trail;
  SimTrail? heldUpload;
  final assembler = TrailAssembler();

  double _distance = 0;
  double _drift = 0;
  GeoPoint pos = const GeoPoint(0, 0);
  CorridorTracker corridor = CorridorTracker();

  bool get isGuide => id == GuideBle.guideId;
  String get label => isGuide ? 'Guide' : 'Node $id';
  double get drift => _drift;

  /// Mirrors loadTrail(): everyone at the trailhead, 5 m apart, until the
  /// trek starts. Speed survives a reload -- that was the bug.
  void load(SimTrail t) {
    trail = t;
    _distance = (5.0 * (id - 1)).clamp(0.0, t.length);
    corridor = CorridorTracker();
    _recompute();
  }

  void walk(double dt) {
    final t = trail;
    if (t == null || t.length <= 0) return;
    // Walks only during a trek, and stops for good at the end of the trail.
    if (trekLive && !trekPaused) {
      _distance = math.min(t.length, _distance + speed * dt);
    }
    // Drift ramps at 10 m/s so the hysteresis band is visible as it moves.
    if (_drift != driftTarget) {
      final step = 10.0 * dt;
      final remaining = driftTarget - _drift;
      _drift += remaining.abs() <= step ? remaining : step * remaining.sign;
    }
    _recompute();
  }

  void _recompute() {
    final t = trail;
    if (t == null || t.points.isEmpty) return;
    final a = pointAlongTrail(t.points, _distance);
    pos = _drift == 0
        ? a.point
        : fromLocalMeters(_drift * -a.hy, _drift * a.hx, a.point);
  }

  /// True when the node's corridor state flipped this tick.
  bool updateCorridor() {
    final t = trail;
    if (t == null) return false;
    final was = corridor.outOfPath;
    return corridor.update(pos, t.points) != was;
  }

  void drainBattery(double dt, bool trek) {
    battery = math.max(0, battery - dt * (trek ? 1 / 180 : 1 / 900));
  }
}

class SimTrail {
  SimTrail(this.points, this.id, this.index, this.name, {this.packed})
    : length = trailLengthMeters(points);

  final List<GeoPoint> points;
  final int id;
  final int index;
  final String name;
  final double length;
  final PackedTrail? packed;
}

class _Entry {
  bool valid = false;
  bool expected = false;
  bool out = false;
  bool sos = false;
  GeoPoint pos = const GeoPoint(0, 0);
  int battery = 0;
  int rssi = 0;
  int lastSeenMs = 0;
  int trailId = 0;
  bool silent = false;
  bool helpComing = false;
  int speedT = 0;
  int wantSpeedT = 0;
  int walk = 0;
  int lastSpeedSendMs = -100000;
}

class _SimLogFile {
  _SimLogFile(
    String header, {
    this.unix = 0,
    this.trailId = 0,
    this.trailName = '',
  }) : text = StringBuffer(header);

  final StringBuffer text;
  final int unix;
  final int trailId;
  final String trailName;
  int rows = 0;
}

class _Due {
  _Due(this.atMs, this.fn);

  final int atMs;
  final void Function() fn;
}

/// The simulator behind the same interface as a Bluetooth Guide.
class SimTransport implements GuideTransport {
  SimTransport(this.guide);

  final SimGuide guide;

  @override
  bool get simulated => true;

  /// What a typical Android phone negotiates with NimBLE.
  @override
  int get mtu => 247;

  @override
  Stream<List<int>> get roster => guide.rosterStream;

  @override
  Stream<List<int>> get log => guide.logStream;

  @override
  Stream<int> get mtuChanges => const Stream.empty();

  @override
  Stream<void> get dropped => const Stream.empty();

  @override
  Future<List<int>> readConfig() async => guide.trailInfo();

  @override
  Future<List<int>> readRoster() async => guide.rosterBytes();

  /// A real write-with-response round trip is tens of milliseconds; keeping a
  /// delay here means upload progress looks like it will on hardware.
  @override
  Future<void> writeConfig(Uint8List data) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await guide.handleCommand(data);
  }

  @override
  Future<void> close() => guide.stop();
}
