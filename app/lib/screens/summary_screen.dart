import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../ble/guide_link.dart';
import '../theme.dart';
import '../trails/trail_library.dart';
import '../trek/log_cache.dart';
import '../trek/hiker_names.dart';
import '../trek/trek_summary.dart';

/// Fetches trek [trekNo]'s log with a progress dialog the whole way, because
/// over Bluetooth a long trek takes a noticeable while to come across, then
/// hands the CSV to [work] while the dialog says [workLabel]. Null, with the
/// reason shown, if the download failed or the leader cancelled.
Future<T?> withTrekLog<T>(
  BuildContext context,
  int trekNo, {
  required String workLabel,
  required Future<T> Function(String csv) work,
}) async {
  final link = GuideLink.instance;
  final messenger = ScaffoldMessenger.of(context);
  final nav = Navigator.of(context);

  if (!link.sdReady) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text('The Guide has no SD card, so there is no log.'),
      ),
    );
    return null;
  }

  final phase = ValueNotifier<String?>(null); // null while downloading
  var cancelled = false;
  final dialog = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _FetchDialog(
      trekNo: trekNo,
      phase: phase,
      onCancel: () {
        cancelled = true;
        nav.pop();
      },
    ),
  );

  final csv = await link.fetchLog(trekNo);
  if (cancelled) return null;

  T? result;
  if (csv != null && csv.trim().isNotEmpty) {
    phase.value = workLabel;
    result = await work(csv);
  }
  if (cancelled) return null;
  nav.pop(); // the dialog
  await dialog;
  phase.dispose();

  if (result == null) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(link.download?.error ?? 'The log came back empty.'),
      ),
    );
  }
  return result;
}

/// Works out the summary for trek [trekNo] (the latest when null) and opens
/// it. Used by the Log tab and the end-of-trek prompt, so both lead to the
/// same place.
Future<void> openTrekSummary(BuildContext context, {int? trekNo}) async {
  final nav = Navigator.of(context);
  final treks = await withTrekLog(
    context,
    trekNo ?? GuideLink.instance.snapshot?.trekNo ?? 0,
    workLabel: 'Working out the summary...',
    // Off the UI thread: a long trek is thousands of rows, and a frozen
    // spinner reads as a crash.
    work: (csv) => compute(TrekLog.parse, csv),
  );
  if (treks == null) return;
  nav.push(MaterialPageRoute(builder: (_) => SummaryScreen(treks: treks)));
}

class _FetchDialog extends StatelessWidget {
  const _FetchDialog({
    required this.trekNo,
    required this.phase,
    required this.onCancel,
  });

  final int trekNo;
  final ValueNotifier<String?> phase;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(trekNo == 0 ? 'Trek summary' : 'Trek $trekNo summary'),
      content: ListenableBuilder(
        listenable: Listenable.merge([GuideLink.instance, phase]),
        builder: (context, _) {
          final d = GuideLink.instance.download;
          final working = phase.value;
          final String line;
          final double? value;
          if (working != null) {
            line = working;
            value = null;
          } else if (d == null || d.received == 0) {
            line = 'Asking the Guide for the log...';
            value = null;
          } else {
            line = d.total == null
                ? 'Downloading from the Guide... ${formatBytes(d.received)}'
                : 'Downloading from the Guide... '
                      '${formatBytes(d.received)} of ${formatBytes(d.total!)}';
            value = d.fraction;
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LinearProgressIndicator(value: value, minHeight: 4),
              const SizedBox(height: 14),
              Text(line, style: monoDigits.copyWith(fontSize: 13)),
              const SizedBox(height: 8),
              const Text(
                'The mesh keeps running while this downloads. A finished '
                'trek is kept on the phone, so next time it opens at once.',
                style: TextStyle(
                  fontSize: 11.5,
                  color: TrekColors.stale,
                  height: 1.4,
                ),
              ),
            ],
          );
        },
      ),
      actions: [TextButton(onPressed: onCancel, child: const Text('Cancel'))],
    );
  }
}

class SummaryScreen extends StatefulWidget {
  const SummaryScreen({super.key, required this.treks});

  final List<TrekRecord> treks;

  @override
  State<SummaryScreen> createState() => _SummaryScreenState();
}

class _SummaryScreenState extends State<SummaryScreen> {
  late final List<TrekRecord> _treks = widget.treks;
  late int _index = _treks.isEmpty ? 0 : _treks.length - 1;

  String _trailName(TrekRecord t) {
    if (t.trailName != null) return t.trailName!;
    final hex = t.trailIdHex;
    final id = hex == null ? null : int.tryParse(hex, radix: 16);
    return TrailLibrary.instance.byId(id)?.name ??
        (hex == null ? 'Unknown trail' : 'Trail $hex');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: HikerNames.instance,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: const Text('Trek summary'),
          actions: [
            if (_treks.isNotEmpty)
              IconButton(
                tooltip: 'Share',
                icon: const Icon(Icons.ios_share),
                onPressed: () => SharePlus.instance.share(
                  ShareParams(
                    text: _asText(_treks[_index]),
                    subject: 'Trek summary',
                  ),
                ),
              ),
          ],
        ),
        body: _treks.isEmpty ? _empty() : _body(_treks[_index]),
      ),
    );
  }

  Widget _empty() => const Center(
    child: Padding(
      padding: EdgeInsets.all(32),
      child: Text(
        'The log has no trek in it yet. Start and end a trek, then try again.',
        textAlign: TextAlign.center,
        style: TextStyle(color: TrekColors.stale),
      ),
    ),
  );

  Widget _body(TrekRecord t) {
    final silent = t.longestSilence;
    final names = HikerNames.instance;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      children: [
        if (_treks.length > 1) _picker(),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _trailName(t),
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                if (t.startedAt != null || t.trekNo != null)
                  Text(
                    [
                      if (t.trekNo != null) 'Trek ${t.trekNo}',
                      if (t.startedAt != null) formatWhen(t.startedAt!),
                    ].join('  ·  '),
                    style: const TextStyle(color: TrekColors.textDim),
                  ),
                Text(
                  '${formatDuration(t.durationMs)}  ·  '
                  '${t.hikers.length} ${t.hikers.length == 1 ? 'person' : 'people'}',
                  style: monoDigits.copyWith(color: TrekColors.textDim),
                ),
                if (!t.endedCleanly) ...[
                  const SizedBox(height: 8),
                  Text(
                    t.hasMarkers
                        ? 'The log ends before this trek was ended, so the '
                              'figures run to the last row recorded.'
                        : 'This log predates trek markers; it covers everything '
                              'since the Guide last started.',
                    style: const TextStyle(
                      fontSize: 12,
                      color: TrekColors.drift,
                      height: 1.4,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        // Same height whatever each tile holds, so the row reads as one strip.
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Tile(
                label: 'SOS incidents',
                value: '${t.sosTotal}',
                colour: t.sosTotal > 0 ? TrekColors.sos : TrekColors.trail,
              ),
              const SizedBox(width: 10),
              _Tile(
                label: 'off trail',
                value: formatDuration(t.offTrailTotalMs),
                sub: '${t.offTrailEpisodes}×',
                colour: t.offTrailEpisodes > 0
                    ? TrekColors.drift
                    : TrekColors.trail,
              ),
              const SizedBox(width: 10),
              _Tile(
                label: 'longest silence',
                value: silent == null
                    ? '--'
                    : formatDuration(silent.longestSilenceMs),
                sub: silent == null ? null : names.short(silent.id),
                colour: (silent?.longestSilenceMs ?? 0) > 60000
                    ? TrekColors.drift
                    : TrekColors.trail,
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        const Text(
          'BY HIKER',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: TrekColors.textDim,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 10),
        for (final h in t.hikers) ...[
          _HikerCard(stats: h),
          const SizedBox(height: 10),
        ],
        const SizedBox(height: 8),
        const Text(
          'Computed on the phone from the Guide\'s SD log. Silence is measured '
          'between reports the Guide actually received, so it includes polls '
          'lost on the way as well as a node that stopped transmitting.',
          style: TextStyle(
            fontSize: 11.5,
            color: TrekColors.stale,
            height: 1.45,
          ),
        ),
      ],
    );
  }

  Widget _picker() => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        IconButton(
          onPressed: _index > 0 ? () => setState(() => _index--) : null,
          icon: const Icon(Icons.chevron_left),
        ),
        Expanded(
          child: Text(
            'Trek ${_index + 1} of ${_treks.length}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        IconButton(
          onPressed: _index < _treks.length - 1
              ? () => setState(() => _index++)
              : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    ),
  );

  String _asText(TrekRecord t) {
    final names = HikerNames.instance;
    final b = StringBuffer()
      ..writeln('Trek summary: ${_trailName(t)}')
      ..writeln(
        [
          if (t.trekNo != null) 'Trek ${t.trekNo}',
          if (t.startedAt != null) formatWhen(t.startedAt!),
        ].join(', '),
      )
      ..writeln(
        'Duration ${formatDuration(t.durationMs)}, ${t.hikers.length} people',
      )
      ..writeln('SOS incidents: ${t.sosTotal}')
      ..writeln(
        'Off trail: ${formatDuration(t.offTrailTotalMs)} over ${t.offTrailEpisodes} episodes',
      )
      ..writeln();
    for (final h in t.hikers) {
      b.writeln(names.label(h.id));
      if (!h.isGuide) {
        b.writeln(
          '  distance ${formatDistance(h.distanceM)}, ${h.reports} reports',
        );
        b.writeln('  longest silence ${formatDuration(h.longestSilenceMs)}');
        b.writeln('  SOS incidents ${h.sosIncidents}');
        if (h.batteryUsed != null) {
          b.writeln('  battery ${h.batteryStart}% -> ${h.batteryEnd}%');
        }
      }
      b.writeln(
        '  off trail ${formatDuration(h.offTrailMs)} (${h.offTrailEpisodes}x)',
      );
    }
    return b.toString();
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.label,
    required this.value,
    required this.colour,
    this.sub,
  });

  final String label;
  final String value;
  final String? sub;
  final Color colour;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: monoDigits.copyWith(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: colour,
                  ),
                ),
              ),
              if (sub != null)
                Text(
                  sub!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: TrekColors.textDim,
                  ),
                ),
              const SizedBox(height: 2),
              Text(
                label,
                style: const TextStyle(fontSize: 11, color: TrekColors.stale),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HikerCard extends StatelessWidget {
  const _HikerCard({required this.stats});

  final HikerStats stats;

  @override
  Widget build(BuildContext context) {
    final h = stats;
    final accent = h.sosIncidents > 0
        ? TrekColors.sos
        : h.offTrailEpisodes > 0
        ? TrekColors.drift
        : (h.isGuide ? TrekColors.guide : TrekColors.trail);

    final rows = <(String, String, bool)>[
      if (!h.isGuide) ('Distance', formatDistance(h.distanceM), false),
      (
        'Off trail',
        h.offTrailEpisodes == 0
            ? 'never'
            : '${formatDuration(h.offTrailMs)}  (${h.offTrailEpisodes}×)',
        h.offTrailEpisodes > 0,
      ),
      if (!h.isGuide)
        ('SOS incidents', '${h.sosIncidents}', h.sosIncidents > 0),
      if (!h.isGuide)
        (
          'Longest silence',
          formatDuration(h.longestSilenceMs),
          h.longestSilenceMs > 60000,
        ),
      if (h.batteryUsed != null)
        (
          'Battery',
          '${h.batteryStart}% → ${h.batteryEnd}%',
          (h.batteryEnd ?? 100) < 20,
        ),
      if (h.weakestRssi != null)
        ('Weakest signal', '${h.weakestRssi} dBm', h.weakestRssi! < -85),
      if (!h.isGuide) ('Reports received', '${h.reports}', false),
    ];

    return Card(
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border(left: BorderSide(color: accent, width: 4)),
        ),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              HikerNames.instance.label(h.id),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            for (final (k, v, warn) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        k,
                        style: const TextStyle(
                          fontSize: 13,
                          color: TrekColors.textDim,
                        ),
                      ),
                    ),
                    Text(
                      v,
                      style: monoDigits.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: warn ? TrekColors.drift : TrekColors.text,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
