import 'dart:async';

import 'package:flutter/material.dart';

import '../ble/guide_link.dart';
import '../ble/protocol.dart';
import '../screens/trek_complete_screen.dart';
import '../theme.dart';
import '../trek/hiker_names.dart';
import '../trek/trek_summary.dart';

enum _Level { ok, warn, stop }

class _Check {
  const _Check(this.level, this.title, [this.detail]);

  final _Level level;
  final String title;
  final String? detail;
}

/// The headcount a guide does at the trailhead, done from the roster.
///
/// Nothing here blocks a start outright -- the leader can see things the
/// system cannot -- but every problem is named before the trek is under way,
/// because afterwards the trail and the roster are locked.
List<_Check> _preflight(GuideLink link) {
  final snap = link.snapshot;
  if (snap == null) {
    return const [_Check(_Level.stop, 'No contact with the Guide yet')];
  }
  final names = HikerNames.instance;
  final checks = <_Check>[];

  final trail = link.trailName;
  final unsynced = snap.unsynced;
  if (unsynced.isEmpty) {
    checks.add(
      _Check(_Level.ok, 'Trail: $trail', 'every node that is reporting has it'),
    );
  } else {
    checks.add(
      _Check(
        _Level.warn,
        'Trail: $trail -- not everyone has it yet',
        'still waiting on ${unsynced.map((n) => names.short(n.id)).join(', ')}. '
            'They would judge "off trail" against a different path.',
      ),
    );
  }

  final hikers = snap.nodes.where((n) => !n.isGuide).toList();
  final missing = hikers.where((n) => n.missing).toList();
  final quiet = hikers.where((n) => !n.missing && n.stale).toList();
  final present = hikers.where((n) => !n.missing && !n.stale).toList();

  if (hikers.isEmpty) {
    checks.add(
      const _Check(
        _Level.warn,
        'No hikers on the roster',
        'Nobody but the Guide is reporting. Set the group on the Setup tab.',
      ),
    );
  } else {
    checks.add(
      _Check(
        missing.isEmpty && quiet.isEmpty ? _Level.ok : _Level.warn,
        '${present.length} of ${hikers.length} hikers reporting',
        [
          if (missing.isNotEmpty)
            'never reported in: ${missing.map((n) => names.short(n.id)).join(', ')}',
          if (quiet.isNotEmpty)
            'gone quiet: ${quiet.map((n) => names.short(n.id)).join(', ')}',
        ].join('\n').ifEmpty(null),
      ),
    );
  }

  final unnamed = present.where((n) => names.nameFor(n.id) == null).toList();
  if (unnamed.isNotEmpty) {
    checks.add(
      _Check(
        _Level.warn,
        'Not everyone is named',
        '${unnamed.map((n) => n.display).join(', ')}. Names make an SOS readable at a glance.',
      ),
    );
  }

  final low = present.where((n) => n.battery < 20).toList();
  if (low.isNotEmpty) {
    checks.add(
      _Check(
        _Level.warn,
        'Low battery',
        low.map((n) => '${n.display} ${n.battery}%').join(', '),
      ),
    );
  }

  final slow = present.where((n) => n.speedPending).toList();
  if (slow.isNotEmpty) {
    checks.add(
      _Check(
        _Level.warn,
        'Speed not confirmed yet',
        '${slow.map((n) => n.display).join(', ')} still report the old speed. '
            'The Guide keeps resending; this usually clears within a poll.',
      ),
    );
  }

  if (snap.anySos) {
    checks.add(
      _Check(
        _Level.warn,
        'An SOS is still open',
        snap.alerting.map((n) => n.display).join(', '),
      ),
    );
  }
  return checks;
}

extension on String {
  String? ifEmpty(String? fallback) => isEmpty ? fallback : this;
}

/// Asks, then starts. Returns once the command is sent.
Future<void> confirmStartTrek(BuildContext context) async {
  final link = GuideLink.instance;
  final checks = _preflight(link);
  final problems = checks.where((c) => c.level != _Level.ok).length;

  final go = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: TrekColors.surface,
    isScrollControlled: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Before you set off',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            const Text(
              'Once the trek starts, the trail and the group are locked until you end it.',
              style: TextStyle(
                fontSize: 12.5,
                color: TrekColors.stale,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            for (final c in checks) _CheckRow(check: c),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Not yet'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: link.snapshot == null
                        ? null
                        : () => Navigator.pop(ctx, true),
                    style: problems > 0
                        ? FilledButton.styleFrom(
                            backgroundColor: TrekColors.drift,
                          )
                        : null,
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(problems > 0 ? 'Start anyway' : 'Start trek'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  if (go == true) await link.startTrek();
}

/// Asks, ends the trek, then shows how it went -- the natural next thing a
/// leader wants when the group is back at the car.
Future<void> confirmEndTrek(BuildContext context) async {
  final link = GuideLink.instance;
  final elapsed = link.trekElapsed?.inMilliseconds;

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: TrekColors.surfaceHigh,
      title: const Text('End the trek?'),
      content: Text(
        [
          if (elapsed != null)
            '${link.trekElapsedExact ? '' : 'At least '}${formatDuration(elapsed)} on the trail.',
          'Everyone stops where they are and the trail and group unlock.',
          if (link.snapshot?.anySos ?? false) 'An SOS is still open.',
        ].join('\n\n'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Keep going'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('End trek'),
        ),
      ],
    ),
  );
  if (ok != true) return;
  final result = link.captureTrekResult();
  await link.stopTrek();
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => TrekCompleteScreen(result: result),
    ),
  );
}

/// Pause or resume, and End: the two things a leader does to a running trek.
/// On the Trek tab and on the pinned bar of the (locked) Setup tab.
class TrekRunControls extends StatelessWidget {
  const TrekRunControls({super.key, this.compact = false});

  /// Icon-and-label buttons sized for the Setup bar rather than full width.
  final bool compact;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) {
      final link = GuideLink.instance;
      final paused = link.trekPaused;
      final pause = FilledButton.tonalIcon(
        onPressed: () => link.pauseTrek(!paused),
        style: paused
            ? FilledButton.styleFrom(
                backgroundColor: TrekColors.trail,
                foregroundColor: const Color(0xFF06170F),
              )
            : null,
        icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
        label: Text(paused ? 'Resume' : 'Pause'),
      );
      final end = OutlinedButton.icon(
        onPressed: () => confirmEndTrek(context),
        icon: const Icon(Icons.stop_circle_outlined, size: 20),
        label: const Text('End'),
      );
      if (compact) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [pause, const SizedBox(width: 8), end],
        );
      }
      return Row(
        children: [
          Expanded(child: pause),
          const SizedBox(width: 10),
          Expanded(child: end),
        ],
      );
    },
  );
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({required this.check});

  final _Check check;

  @override
  Widget build(BuildContext context) {
    final (icon, colour) = switch (check.level) {
      _Level.ok => (Icons.check_circle, TrekColors.trail),
      _Level.warn => (Icons.warning_amber_rounded, TrekColors.drift),
      _Level.stop => (Icons.error, TrekColors.sos),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: colour),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  check.title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (check.detail != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    check.detail!,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: TrekColors.textDim,
                      height: 1.4,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Elapsed trek time, ticking once a second.
class TrekClock extends StatefulWidget {
  const TrekClock({super.key, this.style});

  final TextStyle? style;

  @override
  State<TrekClock> createState() => _TrekClockState();
}

class _TrekClockState extends State<TrekClock> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final link = GuideLink.instance;
    final d = link.trekElapsed;
    if (d == null) return const SizedBox.shrink();
    String two(int n) => n.toString().padLeft(2, '0');
    final text =
        '${d.inHours}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
    return Text(
      link.trekElapsedExact ? text : '≥ $text',
      style: widget.style ?? monoDigits.copyWith(fontWeight: FontWeight.w600),
    );
  }
}

/// Shown wherever a control is locked because a trek is running.
class TrekLockedNote extends StatelessWidget {
  const TrekLockedNote({super.key, required this.what});

  final String what;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: TrekColors.guide.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          const Icon(Icons.lock_outline, size: 18, color: TrekColors.guide),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$what locked while the trek is running. End the trek to change it.',
              style: const TextStyle(
                fontSize: 12.5,
                color: TrekColors.guide,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Everyone the leader can name: the Guide plus every assignable id.
const nameableIds = [GuideBle.guideId, ...GuideBle.assignableIds];
