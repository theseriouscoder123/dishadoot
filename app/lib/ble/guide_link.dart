import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../geo/geo.dart';
import '../sim/sim_guide.dart';
import '../trails/trail_def.dart';
import '../trails/trail_library.dart';
import '../trek/alert_siren.dart';
import '../trek/hiker_names.dart';
import '../trek/log_cache.dart';
import 'protocol.dart';
import 'transport.dart';

enum LinkState { idle, scanning, connecting, ready, disconnected, failed }

enum UploadPhase { sending, committing, done, failed }

/// One trek file coming over from the Guide.
class LogDownload {
  LogDownload(this.trekNo);

  final int trekNo;

  /// From the Guide's LOG_BEGIN. Null from firmware that predates it, in
  /// which case progress can only be shown as bytes so far.
  int? total;
  int received = 0;
  bool done = false;
  String? error;

  double? get fraction =>
      total == null || total == 0 ? null : (received / total!).clamp(0.0, 1.0);
}

/// How a trek went, as far as the phone saw it live. Shown the moment the
/// leader ends the trek; the full per-hiker summary comes from the SD log.
class TrekResult {
  const TrekResult({
    required this.trekNo,
    required this.trailName,
    required this.elapsed,
    required this.hikers,
    required this.finished,
    required this.sosAlerts,
    required this.offTrailAlerts,
  });

  final int trekNo;
  final String trailName;
  final Duration? elapsed;
  final int hikers;
  final int finished;
  final int sosAlerts;
  final int offTrailAlerts;

  bool get everyoneHome => hikers > 0 && finished == hikers && sosAlerts == 0;
}

class UploadProgress {
  UploadProgress(this.trail, this.total);

  final TrailDef trail;
  final int total;
  int sent = 0;
  UploadPhase phase = UploadPhase.sending;
  String? error;

  double get fraction => total == 0 ? 0 : sent / total;
}

/// Everything the app knows about the Guide, in one place.
///
/// Deliberately a plain ChangeNotifier rather than a state-management package:
/// there is exactly one Guide and exactly one connection, and a capstone
/// reviewer can read this file top to bottom without learning a framework.
///
/// It talks to a [GuideTransport], so a real Guide over Bluetooth and the
/// in-app simulator travel the same path through every decoder and screen.
class GuideLink extends ChangeNotifier {
  GuideLink._();
  static final GuideLink instance = GuideLink._();

  LinkState state = LinkState.idle;
  String status = 'Not connected';
  String? error;

  GuideTransport? _transport;
  final _subs = <StreamSubscription>[];
  StreamSubscription? _adapterSub;

  /// Set while the simulator is the thing on the other end.
  SimGuide? sim;

  /// Kept current by a listener that runs for the life of the app. The
  /// `adapterStateNow` cache flutter_blue_plus exposes stays `unknown` until
  /// something subscribes to the stream, so reading it cold is a trap.
  BluetoothAdapterState adapter = BluetoothAdapterState.unknown;

  int mtu = 23;
  List<TrailInfo> trails = const [];
  TrekSnapshot? snapshot;
  DateTime? lastRosterAt;

  /// Counts every roster notification since connect. A demo where this stops
  /// climbing is a link problem, not a mesh problem, and the two look alike.
  int rosterPackets = 0;

  /// Recent positions per node, for the breadcrumb tails on the map. Reset
  /// whenever the active trail changes, since old tails would cross the new
  /// trail's map for no reason.
  final Map<int, List<GeoPoint>> tracks = {};
  static const _trackCap = 90;
  int? _tracksForTrailId;

  // ------------------------------------------------------------- the card

  /// Trek files on the Guide's SD card, newest first. Null until listed.
  List<LogFileInfo>? logFiles;
  bool listingLogs = false;
  int? sdUsedKb;
  int? sdTotalKb;
  final _listBuf = <LogFileInfo>[];
  Timer? _listTimeout;

  /// The download in progress, or the last one.
  LogDownload? download;
  final _logBuf = BytesBuilder();
  Timer? _logTimeout;
  Completer<String?>? _downloadDone;

  bool get logStreaming => download != null && !download!.done;

  UploadProgress? upload;

  /// The mesh's own counters, from the last [requestStats].
  MeshStats? meshStats;
  bool statsPending = false;

  /// Reconnecting by itself after a dropped link. A leader halfway up a hill
  /// should not have to notice that Bluetooth went away and press a button.
  bool reconnecting = false;
  int reconnectAttempt = 0;
  Timer? _reconnectTimer;

  /// Set while the leader asked to disconnect, so a deliberate disconnect is
  /// not chased by the auto-reconnect.
  bool _wantedDisconnect = false;

  static const _maxReconnectAttempts = 60;

  /// When this phone saw the trek start. The Guide keeps no wall clock, so
  /// joining a trek already under way gives the time since joining instead,
  /// and [trekStartSeen] says which of the two it is.
  DateTime? trekStartedAt;
  bool trekStartSeen = false;

  bool get connected => state == LinkState.ready;
  bool get simulated => _transport?.simulated ?? false;
  bool get trekRunning => snapshot?.trekRunning ?? false;
  bool get trekPaused => trekRunning && (snapshot?.paused ?? false);

  /// Time on the trail, pauses left out. From the Guide's own clock when its
  /// firmware reports one, ticking on between roster packets; otherwise from
  /// when this phone saw the trek start.
  Duration? get trekElapsed {
    final s = snapshot;
    if (s == null || !s.trekRunning) return null;
    final secs = s.trekSeconds;
    if (secs != null) {
      final since = s.paused
          ? Duration.zero
          : DateTime.now().difference(s.receivedAt);
      return Duration(seconds: secs) + since;
    }
    final start = trekStartedAt;
    return start == null ? null : DateTime.now().difference(start);
  }

  /// False when the figure can only be a lower bound: old firmware, and this
  /// phone joined a trek already under way.
  bool get trekElapsedExact => snapshot?.trekSeconds != null || trekStartSeen;

  // Where each node is along the trail, worked out once per roster packet.
  Map<int, double> _along = const {};
  TrekSnapshot? _alongFor;

  /// Metres along the active trail, per node id. Empty until the phone has
  /// the trail the Guide is running.
  Map<int, double> get alongTrail {
    final s = snapshot;
    final trail = activeTrail;
    if (s == null || trail == null) return const {};
    if (identical(_alongFor, s)) return _along;
    _alongFor = s;
    _along = {
      for (final n in s.nodes)
        if (n.hasFix && (s.activeTrailId == null || n.trailSynced))
          n.id: distanceAlongTrack(GeoPoint(n.lat, n.lon), trail.points),
    };
    return _along;
  }

  /// How far behind the leader a hiker is, in metres; negative means ahead.
  /// Null when either position is unknown.
  double? behindLeader(int nodeId) {
    final along = alongTrail;
    final leader = along[GuideBle.guideId], theirs = along[nodeId];
    if (leader == null || theirs == null) return null;
    return leader - theirs;
  }

  /// Front to back of the group, in metres, for the trek header.
  double? get groupSpread {
    final v = alongTrail.values.toList();
    if (v.length < 2) return null;
    v.sort();
    return v.last - v.first;
  }

  // Alerts that began during the running trek, counted from the roster: an
  // SOS or off-trail episode, not every packet that repeats it.
  int _trekSos = 0;
  int _trekOffTrail = 0;
  bool get sdReady => snapshot?.sdReady ?? false;

  bool get bluetoothOff =>
      adapter == BluetoothAdapterState.off ||
      adapter == BluetoothAdapterState.turningOff;

  /// The trail the Guide is running, if the phone has a copy of it. Matched by
  /// id -- the CRC of its geometry -- so a same-named trail with different
  /// points never gets drawn by mistake. Falls back to the name only for v1
  /// firmware, which reports no id.
  TrailDef? get activeTrail {
    final lib = TrailLibrary.instance;
    final s = snapshot;
    if (s == null) return null;
    if (s.activeTrailId != null) return lib.byId(s.activeTrailId);
    for (final t in trails) {
      if (t.index == s.trailIndex) return lib.byName(t.name);
    }
    return null;
  }

  String get trailName {
    final a = activeTrail;
    if (a != null) return a.name;
    final idx = snapshot?.trailIndex;
    if (idx == null) return '--';
    for (final t in trails) {
      if (t.index == idx) return t.name;
    }
    return 'Trail $idx';
  }

  void _set(LinkState s, String message) {
    state = s;
    status = message;
    notifyListeners();
  }

  /// Subscribing here, once, at startup does two jobs: it keeps [adapter]
  /// honest, and it is what makes flutter_blue_plus query the radio at all.
  void init() {
    _adapterSub ??= FlutterBluePlus.adapterState.listen((s) {
      adapter = s;
      notifyListeners();
    });
    // Renaming a hiker has to reach every screen that shows them, and every
    // screen already listens here.
    HikerNames.instance
      ..addListener(notifyListeners)
      ..load();
    // An SOS has to reach a leader whose phone is in a pocket.
    AlertSiren.instance.watch(this);
  }

  // ------------------------------------------------------------- simulator

  /// [realTime] false leaves the simulator's clock to be stepped by hand --
  /// only tests want that.
  Future<void> startSimulator({bool realTime = true}) async {
    if (state == LinkState.scanning || state == LinkState.connecting) return;
    _wantedDisconnect = false;
    _stopReconnecting();
    if (_transport != null) await disconnect(); // e.g. after a dropped link
    error = null;
    final lib = TrailLibrary.instance;
    await lib.load();
    if (lib.compiledMirrors.isEmpty) {
      _set(
        LinkState.failed,
        'The simulator needs the bundled trails, which failed to load',
      );
      return;
    }
    final guide = SimGuide(compiledTrails: lib.compiledMirrors)
      ..start(realTime: realTime);
    sim = guide;
    await _attach(SimTransport(guide), 'Simulated Guide');
  }

  // ------------------------------------------------------------- Bluetooth

  /// [auto] marks a retry the app started by itself, which must not clear the
  /// reconnect state it is running inside.
  Future<void> connect({bool auto = false}) async {
    if (!auto &&
        (state == LinkState.scanning || state == LinkState.connecting)) {
      return;
    }
    if (!auto) {
      _wantedDisconnect = false;
      _stopReconnecting();
    }
    // After a dropped link the old transport and its listeners are still
    // attached; clear them so a reconnect starts clean.
    if (_transport != null) await disconnect();
    error = null;

    if (!await FlutterBluePlus.isSupported) {
      _set(LinkState.failed, 'This device has no Bluetooth LE radio');
      return;
    }

    // flutter_blue_plus asks Android for BLUETOOTH_SCAN / BLUETOOTH_CONNECT
    // itself, the first time it needs them. A second permission plugin on top
    // of that only adds a dependency and a second dialog.
    if (adapter != BluetoothAdapterState.on) {
      _set(LinkState.connecting, 'Waiting for Bluetooth...');
      if (Platform.isAndroid) {
        try {
          await FlutterBluePlus.turnOn();
        } catch (e) {
          // Declining the system prompt lands here. Fall through and wait on
          // the adapter anyway -- the user may flip it from the shade instead.
          error = 'Bluetooth enable request refused: $e';
        }
      }
      // Wait on the stream rather than a cached value: the adapter takes a
      // moment to come up after the prompt, and a stale read here is exactly
      // what made the first version stop dead with nothing on screen.
      try {
        await FlutterBluePlus.adapterState
            .firstWhere((s) => s == BluetoothAdapterState.on)
            .timeout(const Duration(seconds: 12));
      } on TimeoutException {
        _set(
          LinkState.failed,
          'Bluetooth is still off. Turn it on, then try again.',
        );
        return;
      } catch (e) {
        _set(LinkState.failed, 'Could not read the Bluetooth adapter: $e');
        return;
      }
    }

    _set(LinkState.scanning, 'Looking for ${GuideBle.deviceName}...');

    BluetoothDevice? found;
    final seen = <String>{};
    final done = Completer<void>();
    final sub = FlutterBluePlus.scanResults.listen((results) {
      for (final r in results) {
        seen.add(r.device.remoteId.str);
        final adv = r.advertisementData;
        final matchesName =
            adv.advName == GuideBle.deviceName ||
            r.device.platformName == GuideBle.deviceName;
        final matchesUuid = adv.serviceUuids.any(
          (u) => u.str.toLowerCase() == GuideBle.service.toLowerCase(),
        );
        if (matchesName || matchesUuid) {
          found = r.device;
          if (!done.isCompleted) done.complete();
          return;
        }
      }
    });

    try {
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 12));
      await done.future.timeout(const Duration(seconds: 12), onTimeout: () {});
    } catch (e) {
      error = '$e';
    } finally {
      await FlutterBluePlus.stopScan();
      await sub.cancel();
    }

    final device = found;
    if (device == null) {
      // The count matters: zero devices after a full sweep means the scan
      // itself never ran (permission, or the radio), which is a different
      // problem from a Guide that is simply not switched on.
      _set(
        LinkState.failed,
        seen.isEmpty
            ? 'The scan saw no Bluetooth devices at all. Check that Nearby '
                  'devices permission is granted in app settings.'
            : 'Scanned ${seen.length} devices, none of them a Guide. Check it '
                  'is powered and its display shows "BLE adv".',
      );
      return;
    }

    _set(LinkState.connecting, 'Connecting to ${GuideBle.deviceName}...');
    try {
      // A 23-byte MTU cannot carry a roster for more than one node, so ask for
      // the maximum up front rather than discovering the clipping later.
      // License.nonprofit is flutter_blue_plus' own term for educational and
      // personal use, which is what this project is.
      await device.connect(
        license: License.nonprofit,
        timeout: const Duration(seconds: 15),
        mtu: 512,
      );

      _set(LinkState.connecting, 'Reading services...');
      final services = await device.discoverServices();
      BluetoothService? svc;
      for (final s in services) {
        if (s.uuid.str.toLowerCase() == GuideBle.service.toLowerCase()) svc = s;
      }
      if (svc == null) {
        await device.disconnect();
        _set(LinkState.failed, 'Connected, but this is not a Guide node');
        return;
      }

      BluetoothCharacteristic? config, roster, log;
      for (final c in svc.characteristics) {
        final u = c.uuid.str.toLowerCase();
        if (u == GuideBle.configChar.toLowerCase()) config = c;
        if (u == GuideBle.rosterChar.toLowerCase()) roster = c;
        if (u == GuideBle.logChar.toLowerCase()) log = c;
      }
      if (config == null || roster == null || log == null) {
        await device.disconnect();
        _set(LinkState.failed, 'Guide service is missing a characteristic');
        return;
      }

      final t = BleTransport(
        device: device,
        config: config,
        roster: roster,
        log: log,
      );
      await _attach(t, GuideBle.deviceName, afterListen: t.enableNotifications);
    } catch (e) {
      error = '$e';
      _set(LinkState.failed, 'Connection failed');
      try {
        await device.disconnect();
      } catch (_) {}
    }
  }

  // ---------------------------------------------------- shared attach path

  /// Everything after "a Guide is reachable" is identical for Bluetooth and
  /// the simulator, and lives here so the two cannot drift apart.
  Future<void> _attach(
    GuideTransport t,
    String name, {
    Future<void> Function()? afterListen,
  }) async {
    // A live link is a link we want kept: connect() clears any earlier
    // "the leader asked to disconnect", including the one its own internal
    // disconnect() sets while it tears down a stale transport.
    _wantedDisconnect = false;
    _transport = t;
    mtu = t.mtu;
    LogCache.scope = t.simulated ? 'sim' : 'guide';
    // The simulator's card starts empty every session, so copies from the
    // last one would only collide with the new trek numbers.
    if (t.simulated) await LogCache.remove(null);
    await TrailLibrary.instance.load();

    _subs.add(
      t.mtuChanges.listen((m) {
        mtu = m;
        notifyListeners();
      }),
    );
    _subs.add(t.dropped.listen((_) => _onDropped()));

    // The trail list comes from the firmware, never from a constant in here.
    try {
      trails = TrailInfo.decode(await t.readConfig());
    } catch (e) {
      trails = const [];
      error = 'Could not read the trail list: $e';
    }

    _subs.add(t.roster.listen(_onRoster));
    _subs.add(t.log.listen(_onLogChunk));
    await afterListen?.call();

    // The Guide pushes a roster on connect, but a read makes the first screen
    // populate even if that notification landed before we subscribed.
    try {
      _onRoster(await t.readRoster());
    } catch (_) {}

    _stopReconnecting();
    _set(LinkState.ready, 'Linked to $name');
  }

  void _onDropped() {
    _set(
      LinkState.disconnected,
      'Lost the Guide. The trek keeps running on the nodes themselves.',
    );
    _scheduleReconnect();
  }

  /// Tries again, backing off from 2 s to 15 s. Bluetooth drops on a hill are
  /// usually the leader walking out of range of their own rucksack for a
  /// moment, so the right answer is to keep trying quietly rather than to put
  /// a button on the screen and wait.
  void _scheduleReconnect() {
    if (_wantedDisconnect || simulated) return;
    if (reconnectAttempt >= _maxReconnectAttempts) {
      reconnecting = false;
      _set(
        LinkState.failed,
        'Could not get the Guide back after $reconnectAttempt tries. '
        'Tap to try again -- the trek is still running on the nodes.',
      );
      return;
    }
    reconnecting = true;
    reconnectAttempt++;
    final wait = Duration(
      seconds: [2, 3, 5, 8, 12, 15][reconnectAttempt.clamp(1, 6) - 1],
    );
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(wait, () async {
      if (_wantedDisconnect || connected) return;
      _set(
        LinkState.connecting,
        'Reconnecting to ${GuideBle.deviceName}... (try $reconnectAttempt)',
      );
      await connect(auto: true);
      if (!connected && !_wantedDisconnect) _scheduleReconnect();
    });
    notifyListeners();
  }

  void _stopReconnecting() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    reconnecting = false;
    reconnectAttempt = 0;
  }

  Future<void> disconnect() async {
    _wantedDisconnect = true;
    _stopReconnecting();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final t = _transport;
    _transport = null;
    await t?.close();
    sim = null;
    snapshot = null;
    trekStartedAt = null;
    rosterPackets = 0;
    tracks.clear();
    upload = null;
    meshStats = null;
    statsPending = false;
    AlertSiren.instance.reset();
    _finishDownload(null, 'Disconnected from the Guide.');
    _logBuf.clear();
    logFiles = null;
    listingLogs = false;
    _set(LinkState.idle, 'Not connected');
  }

  // -------------------------------------------------------------- incoming

  void _onRoster(List<int> data) {
    final s = TrekSnapshot.decode(data);
    if (s == null) return;
    final wasRunning = snapshot?.trekRunning;
    if (s.trekRunning && trekStartedAt == null) {
      trekStartedAt = s.receivedAt;
      // Only a transition we watched happen is the real start.
      trekStartSeen = wasRunning == false;
    } else if (!s.trekRunning) {
      trekStartedAt = null;
    }
    final trekChanged =
        wasRunning != null &&
        (wasRunning != s.trekRunning || snapshot!.trekNo != s.trekNo);
    if (s.trekRunning && wasRunning == false) {
      _trekSos = 0;
      _trekOffTrail = 0;
    }
    if (s.trekRunning) {
      final before = {
        for (final n in snapshot?.nodes ?? const <NodeStatus>[]) n.id: n,
      };
      for (final n in s.nodes) {
        final b = before[n.id];
        if (n.sos && !(b?.sos ?? false)) _trekSos++;
        if (n.outOfPath && !(b?.outOfPath ?? false)) _trekOffTrail++;
      }
    }
    snapshot = s;
    lastRosterAt = s.receivedAt;
    // A trek starting or ending adds or closes a file on the card.
    if (trekChanged && logFiles != null) {
      Future<void>.delayed(const Duration(milliseconds: 500), refreshLogs);
    }
    rosterPackets++;
    _recordTracks(s);
    notifyListeners();
  }

  void _recordTracks(TrekSnapshot s) {
    if (s.activeTrailId != _tracksForTrailId) {
      tracks.clear();
      _tracksForTrailId = s.activeTrailId;
    }
    for (final n in s.nodes) {
      // A node still on the previous trail is somewhere unrelated to the one
      // being drawn; recording it would draw a tail jumping across the map
      // the moment it catches up. v1 firmware has no sync flag -- trust it.
      final onThisTrail = s.activeTrailId == null || n.trailSynced;
      if (!n.hasFix || !onThisTrail) continue;
      final p = GeoPoint(n.lat, n.lon);
      final list = tracks.putIfAbsent(n.id, () => []);
      if (list.isNotEmpty && list.last == p) continue;
      list.add(p);
      if (list.length > _trackCap) list.removeAt(0);
    }
  }

  void _onLogChunk(List<int> data) {
    if (data.isEmpty) return;
    switch (data[0]) {
      case GuideBle.meshStatsTag:
        final m = MeshStats.decode(data);
        if (m != null) meshStats = m;
        statsPending = false;
        notifyListeners();
      case GuideBle.logListEntryTag:
        final f = LogFileInfo.decode(data);
        if (f != null) _listBuf.add(f);
        _armListTimeout();
      case GuideBle.logListEndTag:
        _listTimeout?.cancel();
        if (data.length >= 9) {
          final v = ByteData.sublistView(Uint8List.fromList(data));
          sdUsedKb = v.getUint32(1, Endian.little);
          sdTotalKb = v.getUint32(5, Endian.little);
        }
        logFiles = [..._listBuf]..sort((a, b) => b.trekNo.compareTo(a.trekNo));
        listingLogs = false;
        notifyListeners();
      case GuideBle.logBeginTag:
        final d = download;
        if (d == null || data.length < 7) return;
        d.total = ByteData.sublistView(
          Uint8List.fromList(data),
        ).getUint32(3, Endian.little);
        _armLogTimeout();
        notifyListeners();
      case GuideBle.logChunkTag:
        final d = download;
        if (d == null || d.done) return;
        _logBuf.add(data.sublist(1));
        d.received = _logBuf.length;
        _armLogTimeout();
        notifyListeners();
      case GuideBle.logEndTag:
        final d = download;
        if (d == null || d.done) return;
        final bytes = _logBuf.takeBytes();
        if (bytes.isEmpty) {
          _finishDownload(
            null,
            sdReady
                ? 'Trek ${d.trekNo} is not on the Guide\'s card.'
                : 'The Guide has no SD card mounted, so there is no log. '
                      'Its display shows "SD --" when this happens.',
          );
          return;
        }
        // The CSV is ASCII; latin1 never throws on a byte the stream clipped.
        _finishDownload(latin1.decode(bytes, allowInvalid: true), null);
    }
  }

  void _finishDownload(String? text, String? error) {
    _logTimeout?.cancel();
    final d = download;
    if (d != null && !d.done) {
      d.done = true;
      d.error = error;
    }
    final c = _downloadDone;
    _downloadDone = null;
    if (c != null && !c.isCompleted) c.complete(text);
    notifyListeners();
  }

  /// Silence is the only sign of a stalled stream. Ten seconds is far longer
  /// than the 25 ms the Guide leaves between chunks.
  void _armLogTimeout() {
    _logTimeout?.cancel();
    _logTimeout = Timer(const Duration(seconds: 10), () {
      final d = download;
      if (d == null || d.done) return;
      _logBuf.clear();
      _finishDownload(
        null,
        d.received == 0
            ? 'The Guide never answered the log request.'
            : 'The download stopped partway through, after '
                  '${formatBytes(d.received)}. Try again.',
      );
    });
  }

  void _armListTimeout() {
    _listTimeout?.cancel();
    _listTimeout = Timer(const Duration(seconds: 6), () {
      if (!listingLogs) return;
      listingLogs = false;
      // Whatever arrived is still worth showing.
      logFiles = [..._listBuf]..sort((a, b) => b.trekNo.compareTo(a.trekNo));
      notifyListeners();
    });
  }

  // -------------------------------------------------------------- outgoing

  Future<bool> _send(Uint8List cmd, String what) async {
    final t = _transport;
    if (t == null) {
      error = 'Not connected';
      notifyListeners();
      return false;
    }
    try {
      await t.writeConfig(cmd);
      error = null;
      return true;
    } catch (e) {
      error = 'Failed to $what: $e';
      notifyListeners();
      return false;
    }
  }

  Future<void> setTrail(int index) =>
      _send(Cmd.setTrail(index), 'set the trail');

  Future<void> startTrek() => _send(Cmd.trekStart(), 'start the trek');

  /// Everyone, or with [spread] each hiker a little faster or slower than
  /// [metresPerSecond] -- the group strings out along the trail the way a real
  /// one does, and every figure is one the leader can see and change.
  Future<void> setSpeedForAll(
    double metresPerSecond, {
    bool spread = false,
  }) async {
    if (!spread) {
      await setSpeed(GuideBle.broadcastId, metresPerSecond);
      return;
    }
    const factors = [1.0, 0.85, 1.1, 0.95, 1.05, 0.9, 1.15];
    final ids = [
      for (final n in snapshot?.nodes ?? const <NodeStatus>[])
        if (!n.missing) n.id,
    ];
    for (var i = 0; i < ids.length; i++) {
      final v =
          (metresPerSecond * factors[i % factors.length] * 10).round() / 10;
      await setSpeed(ids[i], v.clamp(0.1, GuideBle.maxSpeed));
    }
  }

  Future<void> stopTrek() => _send(Cmd.trekStop(), 'stop the trek');

  Future<void> pauseTrek(bool pause) =>
      _send(Cmd.trekPause(pause), pause ? 'pause the trek' : 'resume the trek');

  /// The trek as it stands, for the "trek complete" screen. Taken just before
  /// End trek is sent, while the roster still describes the trek.
  TrekResult captureTrekResult() {
    final hikers = [
      for (final n in snapshot?.nodes ?? const <NodeStatus>[])
        if (!n.isGuide && !n.missing && !n.stale) n,
    ];
    return TrekResult(
      trekNo: snapshot?.trekNo ?? 0,
      trailName: trailName,
      elapsed: trekElapsed,
      hikers: hikers.length,
      finished: hikers.where((n) => n.arrived).length,
      sosAlerts: _trekSos,
      offTrailAlerts: _trekOffTrail,
    );
  }

  Future<void> clearSos() => _send(Cmd.clearSos(), 'dismiss the SOS');

  /// Tells that hiker's node a person has read their SOS. The node answers
  /// with its own light and buzzer pattern, and reports it back, which is what
  /// [NodeStatus.helpComing] shows.
  Future<void> sendHelpComing(int nodeId, {bool coming = true}) => _send(
    Cmd.helpComing(nodeId, coming),
    coming ? 'tell them help is coming' : 'withdraw the help message',
  );

  /// Asks the Guide for the mesh counters; the answer lands in [meshStats].
  Future<void> requestStats() async {
    statsPending = true;
    notifyListeners();
    if (!await _send(Cmd.getStats(), 'read the mesh stats')) {
      statsPending = false;
      notifyListeners();
    }
  }

  Future<void> setPollInterval(int seconds) =>
      _send(Cmd.setPollInterval(seconds), 'change the poll interval');

  Future<void> setEnrollment(Iterable<int> ids) =>
      _send(Cmd.setEnrollment(ids), 'set the trek roster');

  Future<void> setDrift(int nodeId, int metres) =>
      _send(Cmd.setDrift(nodeId, metres), 'move node $nodeId off the trail');

  Future<void> setSpeed(int nodeId, double metresPerSecond) =>
      _send(Cmd.setSpeed(nodeId, metresPerSecond), 'change walking speed');

  /// Asks the Guide what is on its card. Answers arrive on the log
  /// characteristic and land in [logFiles].
  Future<void> refreshLogs() async {
    if (listingLogs || !connected) return;
    _listBuf.clear();
    listingLogs = true;
    _armListTimeout();
    notifyListeners();
    if (!await _send(Cmd.listLogs(), 'list the logs')) {
      listingLogs = false;
      notifyListeners();
    }
  }

  /// Deletes one trek's file, or with [GuideBle.allLogs] everything on the
  /// card, then lists the card again.
  Future<void> deleteLog(int trekNo) async {
    await _send(Cmd.deleteLog(trekNo), 'delete the log');
    await LogCache.remove(trekNo == GuideBle.allLogs ? null : trekNo);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await refreshLogs();
  }

  /// The CSV for trek [trekNo]. A finished trek already downloaded comes from
  /// the phone's copy at once; anything else streams from the Guide, with
  /// progress in [download]. Null on failure, with the reason in
  /// `download.error`.
  Future<String?> fetchLog(int trekNo) async {
    LogFileInfo? listed;
    for (final f in logFiles ?? const <LogFileInfo>[]) {
      if (f.trekNo == trekNo) listed = f;
    }
    final running = trekRunning && trekNo == snapshot?.trekNo;
    if (listed != null && !listed.inProgress && !running) {
      final cached = await LogCache.read(trekNo, listed.sizeBytes);
      if (cached != null) {
        download = LogDownload(trekNo)
          ..total = listed.sizeBytes
          ..received = listed.sizeBytes
          ..done = true;
        notifyListeners();
        return cached;
      }
    }

    if (logStreaming) _finishDownload(null, 'Replaced by a newer download.');
    _logBuf.clear();
    final d = LogDownload(trekNo)..total = listed?.sizeBytes;
    download = d;
    final done = Completer<String?>();
    _downloadDone = done;
    _armLogTimeout();
    notifyListeners();
    if (!await _send(Cmd.requestLog(trekNo), 'download the log')) {
      _finishDownload(null, error ?? 'Could not ask the Guide for the log.');
    }
    final text = await done.future;
    if (text != null && !running) await LogCache.write(trekNo, text);
    return text;
  }

  /// Makes [t] the trek's trail by the cheapest route that is still correct.
  ///
  /// A bundled copy of a trail the firmware already has compiled in is
  /// selected by index -- one tiny command. Anything else is uploaded point by
  /// point and then distributed over the mesh by the Guide.
  Future<void> useTrail(TrailDef t) async {
    if (t.source == TrailSource.bundled && t.toleranceM == 0) {
      for (final info in trails) {
        if (info.index != GuideBle.uploadedTrailIndex && info.name == t.name) {
          await setTrail(info.index);
          return;
        }
      }
    }
    await uploadTrail(t);
  }

  /// BEGIN, DATA until every point is across, COMMIT. Each write waits for the
  /// Guide's response, which is the flow control: the next chunk is not sent
  /// until the Guide has taken the last one.
  Future<void> uploadTrail(TrailDef t) async {
    final p = t.packed;
    // Whatever the negotiated MTU leaves after the ATT header (3) and our own
    // [cmd][id][start][n] header (8). Capped, because a huge write gains
    // nothing and a lost one costs more to resend.
    final perWrite = ((mtu - 3 - 8) ~/ 4).clamp(1, 60);

    final u = UploadProgress(t, p.count);
    upload = u;
    notifyListeners();

    Future<void> fail(String why) async {
      u.phase = UploadPhase.failed;
      u.error = why;
      notifyListeners();
    }

    if (!await _send(Cmd.trailBegin(p, t.wireName), 'start the upload')) {
      return fail(error ?? 'Could not start the upload');
    }
    for (var start = 0; start < p.count; start += perWrite) {
      if (upload != u) return; // superseded by a newer upload
      final n = (p.count - start).clamp(0, perWrite);
      if (!await _send(Cmd.trailData(p, start, n), 'send trail points')) {
        return fail(error ?? 'Upload interrupted');
      }
      u.sent = start + n;
      notifyListeners();
    }

    u.phase = UploadPhase.committing;
    notifyListeners();
    if (!await _send(Cmd.trailCommit(p.id), 'commit the trail')) {
      return fail(error ?? 'Could not commit the trail');
    }

    // The commit has no reply of its own. The Guide accepted it if, within a
    // few roster updates, it reports this trail's id as active.
    final deadline = DateTime.now().add(const Duration(seconds: 6));
    while (DateTime.now().isBefore(deadline)) {
      if (snapshot?.activeTrailId == p.id) {
        u.phase = UploadPhase.done;
        // Refresh the list, so the uploaded trail's name shows on other screens.
        try {
          trails = TrailInfo.decode(await _transport!.readConfig());
        } catch (_) {}
        notifyListeners();
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return fail(
      'The Guide did not accept the trail. It checks a CRC of every '
      'point, so a corrupted upload is refused rather than half-applied.',
    );
  }
}
