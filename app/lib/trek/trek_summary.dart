import 'dart:math' as math;

import '../ble/protocol.dart';
import '../geo/geo.dart';

/// One row of the Guide's SD log:
/// `ms,event,srcId,seq,lat,lon,pathState,batt,rssi`.
class LogRow {
  const LogRow(
    this.ms,
    this.event,
    this.src,
    this.lat,
    this.lon,
    this.path,
    this.batt,
    this.rssi,
  );

  final int ms;
  final String event;
  final int src;
  final double lat;
  final double lon;
  final String path;
  final int batt;
  final int rssi;

  bool get hasFix => lat.abs() > 1e-6 || lon.abs() > 1e-6;

  static LogRow? parse(String line) {
    final f = line.trim().split(',');
    if (f.length < 9) return null;
    final ms = int.tryParse(f[0]);
    final src = int.tryParse(f[2]);
    if (ms == null || src == null) return null; // the header, or a torn line
    return LogRow(
      ms,
      f[1],
      src,
      double.tryParse(f[4]) ?? 0,
      double.tryParse(f[5]) ?? 0,
      f[6],
      int.tryParse(f[7]) ?? 0,
      int.tryParse(f[8]) ?? 0,
    );
  }
}

/// What one hiker's trek looked like, from the Guide's point of view.
class HikerStats {
  HikerStats(this.id);

  final int id;
  int reports = 0;
  int offTrailMs = 0;
  int offTrailEpisodes = 0;
  int sosIncidents = 0;

  /// Longest stretch with nothing heard from the node. For a trail node this
  /// is the figure that matters most: silence is what a fall looks like.
  int longestSilenceMs = 0;

  double distanceM = 0;
  int? batteryStart;
  int? batteryEnd;
  int? weakestRssi;

  bool get isGuide => id == GuideBle.guideId;
  int? get batteryUsed => (batteryStart != null && batteryEnd != null)
      ? batteryStart! - batteryEnd!
      : null;
}

class TrekRecord {
  TrekRecord({
    required this.startMs,
    required this.endMs,
    required this.endedCleanly,
    required this.hasMarkers,
    required this.trailIdHex,
    required this.hikers,
    this.trekNo,
    this.startedAt,
    this.trailName,
    this.pausedMs = 0,
  });

  /// Time the leader had the trek paused. Left out of [durationMs], the same
  /// way the Guide's clock leaves it out.
  final int pausedMs;

  /// From the file's `#trek` line, which firmware that writes one file per
  /// trek puts first. All null for an older single-file log.
  final int? trekNo;

  /// Wall-clock start, from the phone's time sent with Start trek.
  final DateTime? startedAt;
  final String? trailName;

  final int startMs;
  final int endMs;

  /// False when the log stops, or the Guide restarted, before an End trek.
  final bool endedCleanly;

  /// False for a log written before trek markers existed; the record then
  /// covers everything since the Guide last booted.
  final bool hasMarkers;
  final String? trailIdHex;

  /// Sorted by id, Guide first.
  final List<HikerStats> hikers;

  int get durationMs => math.max(0, endMs - startMs - pausedMs);
  int get sosTotal => hikers.fold(0, (a, h) => a + h.sosIncidents);
  int get offTrailTotalMs => hikers.fold(0, (a, h) => a + h.offTrailMs);
  int get offTrailEpisodes => hikers.fold(0, (a, h) => a + h.offTrailEpisodes);

  HikerStats? get longestSilence {
    HikerStats? worst;
    for (final h in hikers.where((h) => !h.isGuide)) {
      if (worst == null || h.longestSilenceMs > worst.longestSilenceMs) {
        worst = h;
      }
    }
    return worst;
  }
}

/// Turns the Guide's CSV into one record per trek, newest last.
class TrekLog {
  /// A jump bigger than this between two fixes is a trail reload moving the
  /// node, not walking, and is left out of the distance.
  static const _maxStepM = 2000.0;

  static List<TrekRecord> parse(String csv) {
    final lines = csv.split('\n');
    final meta = TrekFileHeader.parse(lines.first);
    final rows = <LogRow>[for (final line in lines) ?LogRow.parse(line)];
    if (rows.isEmpty) return const [];
    final records = _parseRows(rows);
    if (meta == null) return records;
    return [
      for (final r in records)
        TrekRecord(
          startMs: r.startMs,
          pausedMs: r.pausedMs,
          endMs: r.endMs,
          endedCleanly: r.endedCleanly,
          hasMarkers: r.hasMarkers,
          trailIdHex: r.trailIdHex ?? meta.trailIdHex,
          hikers: r.hikers,
          trekNo: meta.trekNo,
          startedAt: meta.wallClock(r.startMs),
          trailName: meta.trailName.isEmpty ? null : meta.trailName,
        ),
    ];
  }

  static List<TrekRecord> _parseRows(List<LogRow> rows) {
    // The Guide's clock is milliseconds since boot, so a restart shows up as
    // time going backwards. Each boot is summarised on its own.
    final boots = <List<LogRow>>[[]];
    for (final r in rows) {
      if (boots.last.isNotEmpty && r.ms + 1000 < boots.last.last.ms) {
        boots.add([]);
      }
      boots.last.add(r);
    }

    final hasMarkers = rows.any((r) => r.event == 'TREK_START');
    final out = <TrekRecord>[];

    if (!hasMarkers) {
      final b = boots.last;
      out.add(
        _summarise(
          b,
          b.first.ms,
          b.last.ms,
          endedCleanly: false,
          hasMarkers: false,
          trailId: null,
        ),
      );
      return out;
    }

    for (final b in boots) {
      int? start;
      String? trailId;
      var from = 0;
      for (var i = 0; i < b.length; i++) {
        final r = b[i];
        if (r.event == 'TREK_START') {
          start = r.ms;
          trailId = r.path;
          from = i;
        } else if (r.event == 'TREK_END' && start != null) {
          out.add(
            _summarise(
              b.sublist(from, i + 1),
              start,
              r.ms,
              endedCleanly: true,
              hasMarkers: true,
              trailId: trailId,
            ),
          );
          start = null;
        }
      }
      // Still open when the log (or this boot) ran out.
      if (start != null) {
        out.add(
          _summarise(
            b.sublist(from),
            start,
            b.last.ms,
            endedCleanly: false,
            hasMarkers: true,
            trailId: trailId,
          ),
        );
      }
    }
    return out;
  }

  static TrekRecord _summarise(
    List<LogRow> rows,
    int startMs,
    int endMs, {
    required bool endedCleanly,
    required bool hasMarkers,
    required String? trailId,
  }) {
    final byNode = <int, List<LogRow>>{};
    for (final r in rows) {
      final relevant = r.src == GuideBle.guideId
          ? r.event == 'CORRIDOR'
          : (r.event == 'STATUS' || r.event == 'SOS');
      if (relevant) byNode.putIfAbsent(r.src, () => []).add(r);
    }

    final hikers = <HikerStats>[
      for (final e in byNode.entries) _hiker(e.key, e.value, startMs, endMs),
    ];
    if (!byNode.containsKey(GuideBle.guideId)) {
      hikers.add(HikerStats(GuideBle.guideId)); // the leader was there too
    }
    hikers.sort((a, b) => a.id.compareTo(b.id));

    // Paused spans, from TREK_PAUSE / TREK_RESUME rows. One still open when
    // the trek ended runs to the end.
    var pausedMs = 0;
    int? pausedAt;
    for (final r in rows) {
      if (r.event == 'TREK_PAUSE') pausedAt ??= r.ms;
      if (r.event == 'TREK_RESUME' && pausedAt != null) {
        pausedMs += r.ms - pausedAt;
        pausedAt = null;
      }
    }
    if (pausedAt != null) pausedMs += math.max(0, endMs - pausedAt);

    return TrekRecord(
      startMs: startMs,
      pausedMs: pausedMs,
      endMs: math.max(endMs, startMs),
      endedCleanly: endedCleanly,
      hasMarkers: hasMarkers,
      trailIdHex: trailId,
      hikers: hikers,
    );
  }

  static HikerStats _hiker(int id, List<LogRow> rows, int startMs, int endMs) {
    final h = HikerStats(id);
    var out = false;
    var sos = false;
    var lastMs = startMs;
    LogRow? lastFix;

    for (final r in rows) {
      final gap = r.ms - lastMs;
      if (!h.isGuide && gap > h.longestSilenceMs) h.longestSilenceMs = gap;
      if (out) h.offTrailMs += gap;
      lastMs = r.ms;

      // Corridor state. An SOS row says nothing about the corridor either
      // way, so the previous state carries through it.
      final nowOut = switch (r.path) {
        'OUT_PATH' => true,
        'IN_PATH' => false,
        _ => out,
      };
      if (nowOut && !out) h.offTrailEpisodes++;
      out = nowOut;

      if (h.isGuide) continue;

      // An incident opens on the first SOS and closes on the first report
      // without one; the retries in between are the same emergency.
      final nowSos = r.event == 'SOS' || r.path == 'SOS';
      if (nowSos && !sos) h.sosIncidents++;
      if (r.event == 'STATUS') sos = r.path == 'SOS';
      if (r.event == 'SOS') sos = true;

      if (r.event == 'STATUS') {
        h.reports++;
        h.batteryStart ??= r.batt;
        h.batteryEnd = r.batt;
        if (r.rssi != 0) h.weakestRssi = math.min(h.weakestRssi ?? 0, r.rssi);
      }
      if (r.hasFix) {
        final prev = lastFix;
        if (prev != null) {
          final d = toLocalMeters(
            GeoPoint(r.lat, r.lon),
            GeoPoint(prev.lat, prev.lon),
          );
          final step = math.sqrt(d.x * d.x + d.y * d.y);
          if (step < _maxStepM) h.distanceM += step;
        }
        lastFix = r;
      }
    }

    // The stretch from the last report to the end of the trek counts too: a
    // node that went quiet ten minutes before the end was silent for ten.
    final tail = math.max(0, endMs - lastMs);
    if (!h.isGuide && tail > h.longestSilenceMs) h.longestSilenceMs = tail;
    if (out) h.offTrailMs += tail;
    return h;
  }
}

/// "1 h 04 min", "3 min 20 s", "45 s".
String formatDuration(int ms) {
  final s = (ms / 1000).round();
  if (s < 60) return '$s s';
  final m = s ~/ 60;
  if (m < 60) return '$m min ${(s % 60).toString().padLeft(2, '0')} s';
  return '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} min';
}

/// "340 m behind", "1.2 km ahead", "with the leader". Null for the leader
/// themself or when either position is unknown.
///
/// Measured along the trail, not straight line: what a leader wants to know is
/// how far back down the path someone is, not how far away as the crow flies.
String? formatGap(double? metres) {
  if (metres == null) return null;
  if (metres.abs() < 15) return 'with the leader';
  return metres > 0
      ? '${formatDistance(metres)} behind'
      : '${formatDistance(-metres)} ahead';
}

String formatDistance(double m) =>
    m >= 1000 ? '${(m / 1000).toStringAsFixed(2)} km' : '${m.round()} m';

/// `#trek,<no>,<unixSeconds>,<startMs>,<trailIdHex>,<trailName>` -- the first
/// line of a per-trek file. The Guide's own clock is milliseconds since boot;
/// this pins one of those readings to the phone's wall clock.
class TrekFileHeader {
  const TrekFileHeader({
    required this.trekNo,
    required this.unixSeconds,
    required this.startMs,
    required this.trailIdHex,
    required this.trailName,
  });

  final int trekNo;
  final int unixSeconds;
  final int startMs;
  final String trailIdHex;
  final String trailName;

  /// The wall-clock time of Guide time [ms]; null if the phone sent no time.
  DateTime? wallClock(int ms) => unixSeconds == 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(
          unixSeconds * 1000 + (ms - startMs),
        );

  static TrekFileHeader? parse(String line) {
    final f = line.trim().split(',');
    if (f.length < 5 || f[0] != '#trek') return null;
    final no = int.tryParse(f[1]);
    if (no == null) return null;
    return TrekFileHeader(
      trekNo: no,
      unixSeconds: int.tryParse(f[2]) ?? 0,
      startMs: int.tryParse(f[3]) ?? 0,
      trailIdHex: f[4],
      trailName: f.length > 5 ? f.sublist(5).join(',') : '',
    );
  }
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// "22 Sep, 10:14".
String formatWhen(DateTime t) =>
    '${t.day} ${_months[t.month - 1]}, '
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
