import 'package:flutter/material.dart';

import '../ble/guide_link.dart';
import '../ble/protocol.dart';
import '../theme.dart';
import '../trek/hiker_names.dart';
import '../trek/trek_summary.dart';

class NodeCard extends StatelessWidget {
  const NodeCard({super.key, required this.node, required this.onTap});

  final NodeStatus node;
  final VoidCallback onTap;

  /// One colour per condition, worst first. The leader should be able to read
  /// the group's state from across a clearing without parsing any text.
  Color get _accent {
    if (node.sos) return TrekColors.sos;
    if (node.lostContact) return TrekColors.sos;
    if (node.missing) return TrekColors.stale;
    if (node.outOfPath) return TrekColors.drift;
    if (node.stale) return TrekColors.stale;
    if (node.isGuide) return TrekColors.guide;
    return TrekColors.trail;
  }

  String get _condition {
    if (node.sos) return node.helpComing ? 'SOS -- help coming' : 'SOS';
    if (node.lostContact) return 'LOST CONTACT';
    if (node.missing) return 'never reported in';
    if (node.outOfPath) return 'off trail';
    if (node.stale) return 'no contact ${node.ageSeconds}s';
    if (node.arrived) return 'finished';
    return 'on trail';
  }

  @override
  Widget build(BuildContext context) {
    final dim = node.missing || node.stale;
    // How far back down the trail they are. The leader is the yardstick, so
    // there is nothing to say about the leader.
    final gap = node.isGuide || node.missing
        ? null
        : formatGap(GuideLink.instance.behindLeader(node.id));

    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border(left: BorderSide(color: _accent, width: 4)),
          ),
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            node.display,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              color: dim ? TrekColors.textDim : TrekColors.text,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: _Chip(label: _condition, color: _accent),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      node.position,
                      style: monoDigits.copyWith(
                        fontSize: 12.5,
                        color: node.hasFix
                            ? TrekColors.textDim
                            : TrekColors.stale,
                      ),
                    ),
                    if (gap != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        gap,
                        style: monoDigits.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: dim ? TrekColors.stale : TrekColors.textDim,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    // Wraps rather than overflowing on a narrow phone.
                    Wrap(
                      spacing: 16,
                      runSpacing: 4,
                      children: [
                        _Stat(
                          icon: Icons.battery_std,
                          value: node.missing ? '--' : '${node.battery}%',
                          warn: !node.missing && node.battery < 20,
                        ),
                        _Stat(
                          icon: Icons.signal_cellular_alt,
                          value: node.missing ? '--' : '${node.rssi} dBm',
                          warn: !node.missing && node.rssi < -85,
                        ),
                        _Stat(
                          icon: Icons.schedule,
                          value: node.missing ? '--' : '${node.ageSeconds}s',
                          warn: node.stale,
                        ),
                        if (node.reportsSpeed && !node.missing)
                          _Stat(
                            icon: Icons.directions_walk,
                            value: node.speedPending
                                ? '${node.speed.toStringAsFixed(1)} -> '
                                      '${node.wantSpeed.toStringAsFixed(1)} m/s'
                                : '${node.speed.toStringAsFixed(1)} m/s',
                            warn: node.speedPending,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const Icon(Icons.tune, size: 18, color: TrekColors.stale),
            ],
          ),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        overflow: TextOverflow.ellipsis,
        maxLines: 1,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.icon, required this.value, this.warn = false});

  final IconData icon;
  final String value;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    final c = warn ? TrekColors.drift : TrekColors.textDim;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: c),
        const SizedBox(width: 4),
        Text(value, style: monoDigits.copyWith(fontSize: 12, color: c)),
      ],
    );
  }
}
