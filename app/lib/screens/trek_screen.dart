import 'dart:async';

import 'package:flutter/material.dart';

import '../ble/guide_link.dart';
import '../trek/trek_summary.dart';
import '../theme.dart';
import '../widgets/node_card.dart';
import '../widgets/brand.dart';
import '../widgets/node_controls_sheet.dart';
import '../widgets/sim_fab.dart';
import '../widgets/trek_controls.dart';
import 'home_screen.dart';

class TrekScreen extends StatefulWidget {
  const TrekScreen({super.key});

  @override
  State<TrekScreen> createState() => _TrekScreenState();
}

class _TrekScreenState extends State<TrekScreen> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // The Guide notifies once a second, but "last heard N seconds ago" has to
    // keep counting even when nothing arrives -- that silence is the signal.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final link = GuideLink.instance;
    final snap = link.snapshot;
    final nodes = snap?.nodes ?? const [];

    // Front to back of the group: the figure a leader watches on a long climb.
    final spread = link.groupSpread;
    final sinceRoster = link.lastRosterAt == null
        ? null
        : DateTime.now().difference(link.lastRosterAt!).inSeconds;
    final linkStale = sinceRoster != null && sinceRoster > 5;

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: const SimFab(),
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            floating: true,
            leading: const BrandLeading(),
            leadingWidth: BrandLeading.width,
            title: const Text('Trek'),
            actions: [
              IconButton(
                tooltip: 'Disconnect',
                onPressed: link.disconnect,
                icon: const Icon(Icons.link_off),
              ),
            ],
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            sliver: SliverList.list(
              children: [
                _StatusHeader(
                  link: link,
                  sinceRoster: sinceRoster,
                  linkStale: linkStale,
                ),
                if (snap?.truncated ?? false) ...[
                  const SizedBox(height: 12),
                  const _Warning(
                    'The roster packet arrived clipped. The phone did not get a '
                    'large enough MTU, so nodes are missing from this list. '
                    'Reconnect to renegotiate.',
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      spread == null
                          ? 'Group (${nodes.length})'
                          : 'Group (${nodes.length})  ·  spread ${formatDistance(spread)}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: TrekColors.textDim,
                        letterSpacing: 0.4,
                      ),
                    ),
                    if (snap != null && snap.anyOutOfPath)
                      const Flexible(
                        child: Text(
                          'someone is off trail',
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: TrekColors.drift,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (nodes.isEmpty)
                  const _Empty()
                else
                  for (final n in nodes) ...[
                    NodeCard(
                      node: n,
                      onTap: () => NodeControlsSheet.show(context, n),
                    ),
                    const SizedBox(height: 10),
                  ],
                // Clear of the simulator button, so it never covers the last card.
                if (link.simulated) const SizedBox(height: 64),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusHeader extends StatelessWidget {
  const _StatusHeader({
    required this.link,
    required this.sinceRoster,
    required this.linkStale,
  });

  final GuideLink link;
  final int? sinceRoster;
  final bool linkStale;

  @override
  Widget build(BuildContext context) {
    final running = link.trekRunning;
    final paused = link.trekPaused;
    final poll = link.snapshot?.pollSeconds ?? 0;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: paused
                        ? TrekColors.drift
                        : running
                        ? TrekColors.trail
                        : TrekColors.stale,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  paused
                      ? 'Trek paused'
                      : running
                      ? 'Trek in progress'
                      : 'Idle',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 12),
                // Imported GPX files can carry any name, so this one gives way.
                Expanded(
                  child: Text(
                    link.trailName,
                    textAlign: TextAlign.end,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: TrekColors.textDim,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      running
                          ? TrekClock(
                              style: monoDigits.copyWith(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            )
                          : Text(
                              '--',
                              style: monoDigits.copyWith(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                      const Text(
                        'on trail',
                        style: TextStyle(fontSize: 11, color: TrekColors.stale),
                      ),
                    ],
                  ),
                ),
                _Metric(label: 'reporting', value: _headcount(link)),
                _Metric(label: 'poll', value: poll > 0 ? '${poll}s' : '--'),
                _Metric(
                  label: 'last update',
                  value: sinceRoster == null ? '--' : '${sinceRoster}s',
                  warn: linkStale,
                ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: running
                  ? const TrekRunControls()
                  // Starting happens on Setup, after the checks there.
                  : FilledButton.tonalIcon(
                      onPressed: () => homeTab.value = HomeTab.setup,
                      icon: const Icon(Icons.tune),
                      label: const Text('Set up and start'),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "3/4": hikers heard recently, out of everyone on the roster.
String _headcount(GuideLink link) {
  final hikers = (link.snapshot?.nodes ?? const [])
      .where((n) => !n.isGuide)
      .toList();
  if (hikers.isEmpty) return '--';
  final present = hikers.where((n) => !n.missing && !n.stale).length;
  return '$present/${hikers.length}';
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value, this.warn = false});

  final String label;
  final String value;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: monoDigits.copyWith(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: warn ? TrekColors.drift : TrekColors.text,
            ),
          ),
          Text(
            label,
            style: const TextStyle(fontSize: 11, color: TrekColors.stale),
          ),
        ],
      ),
    );
  }
}

class _Warning extends StatelessWidget {
  const _Warning(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: TrekColors.drift.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            color: TrekColors.drift,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                color: TrekColors.drift,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
        child: Column(
          children: [
            const Icon(Icons.sensors_off, size: 36, color: TrekColors.stale),
            const SizedBox(height: 12),
            const Text(
              'No nodes yet',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            const Text(
              'Assign node ids on the Setup tab, or power a trail node and it '
              'will announce itself within a second.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: TrekColors.stale,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
