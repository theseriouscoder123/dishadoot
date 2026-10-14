import 'package:flutter/material.dart';

import '../ble/guide_link.dart';
import '../sim/sim_guide.dart';
import '../theme.dart';
import '../trails/packed_trail.dart';
import '../trek/hiker_names.dart';

/// Only exists while the simulator is connected. Opens the controls a real
/// trek gets from people: switching a node on or off, pressing its SOS button,
/// walking it out of radio range.
class SimFab extends StatelessWidget {
  const SimFab({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final sim = GuideLink.instance.sim;
    if (sim == null) return const SizedBox.shrink();
    return FloatingActionButton.extended(
      heroTag: null,
      onPressed: () => SimControlsSheet.show(context, sim),
      backgroundColor: TrekColors.surfaceHigh,
      foregroundColor: TrekColors.text,
      icon: const Icon(Icons.science_outlined, size: 20),
      label: const Text('Simulator'),
    );
  }
}

class SimControlsSheet extends StatelessWidget {
  const SimControlsSheet({super.key, required this.sim});

  final SimGuide sim;

  static Future<void> show(BuildContext context, SimGuide sim) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: TrekColors.surface,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => SimControlsSheet(sim: sim),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: sim,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Simulated trail nodes',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            const Text(
              'What a hiker would do with the box in their hand. The Guide '
              'only learns about it the way it would over the mesh.',
              style: TextStyle(
                color: TrekColors.stale,
                fontSize: 12,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            for (final n in sim.trailNodes) ...[
              _NodeRow(sim: sim, node: n),
              const SizedBox(height: 10),
            ],
          ],
        ),
      ),
    );
  }
}

class _NodeRow extends StatelessWidget {
  const _NodeRow({required this.sim, required this.node});

  final SimGuide sim;
  final SimNode node;

  @override
  Widget build(BuildContext context) {
    final n = node;
    final weak = n.linkQuality < 0.9;
    final trailId = n.trail?.id;
    final receiving = n.assembler.active;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: TrekColors.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: n.sosIncident
            ? Border.all(color: TrekColors.sos, width: 1.5)
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                HikerNames.instance.label(n.id),
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: n.powered ? TrekColors.text : TrekColors.stale,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  !n.powered
                      ? 'switched off'
                      : receiving
                      ? 'receiving trail ${n.assembler.received}/${n.assembler.expected}'
                      : 'trail ${trailId == null ? '--' : trailIdHex(trailId)}',
                  style: monoDigits.copyWith(
                    fontSize: 11,
                    color: TrekColors.stale,
                  ),
                ),
              ),
              Switch(value: n.powered, onChanged: (v) => sim.setPowered(n, v)),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: n.sosIncident
                    ? OutlinedButton(
                        onPressed: () => sim.standDown(n),
                        child: const Text('Double-press: stand down'),
                      )
                    : FilledButton(
                        onPressed: n.powered ? () => sim.pressSos(n) : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: TrekColors.sos,
                        ),
                        child: const Text('Press SOS'),
                      ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message:
                    'A weak link loses a quarter of its frames, which is '
                    'what makes a trail upload need more than one pass.',
                child: FilterChip(
                  label: const Text('Weak link'),
                  selected: weak,
                  onSelected: (on) => sim.setLinkQuality(n, on ? 0.75 : 0.95),
                  backgroundColor: TrekColors.surface,
                  selectedColor: TrekColors.drift.withValues(alpha: 0.22),
                  checkmarkColor: TrekColors.drift,
                  side: BorderSide.none,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
