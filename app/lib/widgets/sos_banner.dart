import 'package:flutter/material.dart';

import '../ble/guide_link.dart';
import '../ble/protocol.dart';
import '../trek/alert_siren.dart';
import '../theme.dart';
import '../trek/hiker_names.dart';

/// Red bar across the top whenever any node has an open SOS. Below it, the
/// amber bar for hikers the Guide has stopped hearing from.
///
/// It pulses rather than flashes: a hard blink is hard to read and hard to
/// photograph, and the leader has to be able to read the node id off it.
class SosBanner extends StatefulWidget {
  const SosBanner({super.key});

  @override
  State<SosBanner> createState() => _SosBannerState();
}

/// Nothing heard from someone for several polls running. Quieter than an SOS
/// -- nobody has pressed anything -- but it is the shape a fall makes from the
/// Guide's side, so it gets a bar of its own rather than grey text in a list.
class LostContactBanner extends StatelessWidget {
  const LostContactBanner({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) {
      final link = GuideLink.instance;
      final lost = [
        for (final n in link.snapshot?.nodes ?? const <NodeStatus>[])
          if (n.lostContact) n,
      ];
      if (lost.isEmpty) return const SizedBox.shrink();
      final who = lost.map((n) => n.display).join(', ');
      final worst = lost
          .map((n) => n.ageSeconds)
          .reduce((a, b) => a > b ? a : b);

      return Container(
        width: double.infinity,
        color: TrekColors.drift.withValues(alpha: 0.22),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          children: [
            const Icon(Icons.hearing_disabled, color: TrekColors.drift),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    lost.length == 1
                        ? 'No contact with $who'
                        : 'No contact with $who',
                    style: const TextStyle(
                      color: TrekColors.drift,
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                  Text(
                    'Nothing heard for ${_mmss(worst)}. Stop the group and '
                    'look back down the trail.',
                    style: const TextStyle(
                      color: TrekColors.drift,
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );

  static String _mmss(int seconds) => seconds < 60
      ? '$seconds s'
      : '${seconds ~/ 60} min ${(seconds % 60).toString().padLeft(2, '0')} s';
}

class _SosBannerState extends State<SosBanner>
    with SingleTickerProviderStateMixin {
  // Created in initState, not lazily: a lazy controller that was never shown
  // gets created for the first time inside dispose(), on a widget already
  // being torn down -- which is an error every time the screen closes
  // without an SOS having happened.
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  // Listens for itself. It is built as `const SosBanner()`, and Flutter never
  // rebuilds an identical const widget when its parent rebuilds -- so without
  // this the banner rendered once, with no SOS, and never looked again.
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final link = GuideLink.instance;
    final alerting = link.snapshot?.alerting ?? const [];
    if (alerting.isEmpty) return const SizedBox.shrink();

    final who = alerting.map((n) => n.display).join(', ');
    // Told, and the node confirmed it: the person holding the button can see
    // their own light change.
    final told = alerting.every((n) => n.helpComing);

    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, child) => Container(
        width: double.infinity,
        // Deeper than TrekColors.sos at both ends of the pulse: that colour
        // is tuned to be read *on* the dark field, and white text sitting on
        // it would drop under 3:1 at the bright end of every beat.
        color: Color.lerp(
          const Color(0xFFCE3F45),
          const Color(0xFF8E1C20),
          _pulse.value,
        ),
        child: child,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(
          children: [
            const Icon(Icons.emergency_share, color: Colors.white),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    alerting.length == 1 ? 'SOS from $who' : 'SOS from $who',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                    ),
                  ),
                  Text(
                    alerting.first.hasFix
                        ? alerting.first.position
                        : 'position unknown',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  // The node confirms this, so the leader is not told it
                  // happened until the hiker's own light has changed.
                  told
                      ? const Row(
                          children: [
                            Icon(
                              Icons.check_circle,
                              size: 15,
                              color: Colors.white,
                            ),
                            SizedBox(width: 6),
                            // The banner is narrow once the buttons are in.
                            Expanded(
                              child: Text(
                                'They have been told help is coming',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        )
                      : OutlinedButton.icon(
                          onPressed: () async {
                            for (final n in alerting) {
                              await link.sendHelpComing(n.id);
                            }
                          },
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white54),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            visualDensity: VisualDensity.compact,
                          ),
                          icon: const Icon(Icons.volunteer_activism, size: 16),
                          label: const Text('Help is on the way'),
                        ),
                ],
              ),
            ),
            if (AlertSiren.instance.sounding)
              IconButton(
                tooltip: 'Silence',
                onPressed: () => setState(AlertSiren.instance.silence),
                icon: const Icon(Icons.volume_off, color: Colors.white),
              ),
            TextButton(
              onPressed: () => _confirmDismiss(context, link),
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              child: const Text('Dismiss'),
            ),
          ],
        ),
      ),
    );
  }

  /// Confirmed, because clearing an alert the group is still responding to is
  /// not something a mis-tap should be able to do.
  Future<void> _confirmDismiss(BuildContext context, GuideLink link) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: TrekColors.surfaceHigh,
        title: const Text('Dismiss the SOS?'),
        content: const Text(
          'This clears the alert on the Guide only. It does not tell the node '
          'anything -- if the hiker is still in trouble, the next status will '
          'raise it again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: TrekColors.sos),
            child: const Text('Dismiss'),
          ),
        ],
      ),
    );
    if (ok == true) await link.clearSos();
  }
}
