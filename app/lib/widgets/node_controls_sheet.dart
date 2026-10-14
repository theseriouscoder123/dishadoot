import 'package:flutter/material.dart';

import '../ble/guide_link.dart';
import '../ble/protocol.dart';
import '../geo/geo.dart';
import '../theme.dart';
import '../trek/hiker_names.dart';
import '../trek/trek_summary.dart';

/// The demo controls for one node: push it off the corridor, change how fast
/// it walks. Both are simulation knobs -- on real hardware the GPS decides --
/// so the sheet says so rather than pretending otherwise.
class NodeControlsSheet extends StatefulWidget {
  const NodeControlsSheet({super.key, required this.node});

  final NodeStatus node;

  static Future<void> show(BuildContext context, NodeStatus node) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: TrekColors.surface,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => NodeControlsSheet(node: node),
    );
  }

  @override
  State<NodeControlsSheet> createState() => _NodeControlsSheetState();
}

class _NodeControlsSheetState extends State<NodeControlsSheet> {
  double _drift = 0;
  late double _speed = widget.node.reportsSpeed
      ? widget.node.wantSpeed.clamp(0.0, GuideBle.maxSpeed)
      : 1.4;

  GuideLink get _link => GuideLink.instance;

  /// The node as the latest roster has it, not as it was when the sheet
  /// opened -- the sheet stays up while the node keeps moving.
  NodeStatus _current() {
    for (final n in _link.snapshot?.nodes ?? const <NodeStatus>[]) {
      if (n.id == widget.node.id) return n;
    }
    return widget.node;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _link,
      builder: (context, _) => _build(context, _current()),
    );
  }

  Widget _build(BuildContext context, NodeStatus n) {
    final trail = _link.activeTrail;
    final offTrailM = (trail != null && n.hasFix)
        ? distanceToTrackMeters(GeoPoint(n.lat, n.lon), trail.points)
        : null;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  n.display,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Rename',
                icon: const Icon(Icons.edit_outlined, size: 18),
                onPressed: () => _rename(context, n.id),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            n.position,
            style: monoDigits.copyWith(fontSize: 12, color: TrekColors.textDim),
          ),
          if (!n.isGuide) ...[
            ?() {
              final gap = formatGap(_link.behindLeader(n.id));
              return gap == null
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '$gap along the trail',
                        style: monoDigits.copyWith(
                          fontSize: 13,
                          color: TrekColors.textDim,
                        ),
                      ),
                    );
            }(),
          ],
          if (offTrailM != null) ...[
            const SizedBox(height: 4),
            Text(
              '${offTrailM.round()} m from the trail'
              '${n.outOfPath ? '  ·  off-trail alarm raised' : ''}',
              style: monoDigits.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: n.outOfPath ? TrekColors.drift : TrekColors.trail,
              ),
            ),
          ],
          if (n.sos) ...[
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: n.helpComing
                  ? OutlinedButton.icon(
                      onPressed: null,
                      icon: const Icon(Icons.check_circle, size: 18),
                      label: const Text('They know help is coming'),
                      style: OutlinedButton.styleFrom(
                        disabledForegroundColor: TrekColors.trail,
                      ),
                    )
                  : FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: TrekColors.sos,
                      ),
                      onPressed: () => _link.sendHelpComing(n.id),
                      icon: const Icon(Icons.volunteer_activism, size: 18),
                      label: const Text('Help is on the way'),
                    ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Changes the light and buzzer on their own node, so the person '
              'who pressed the button can see that somebody read it.',
              style: TextStyle(
                color: TrekColors.stale,
                fontSize: 11.5,
                height: 1.45,
              ),
            ),
          ],

          const SizedBox(height: 20),

          // The Guide never applies a drift command to itself, so offering the
          // slider for it would be a control that silently does nothing. And
          // nothing moves before Start trek, so neither does this.
          if (!n.isGuide && _link.trekRunning) ..._driftControls(n),
          if (!n.isGuide && !_link.trekRunning) ...[
            const Text(
              'Off-trail drift is available once the trek starts: until then '
              'everyone waits at the trailhead.',
              style: TextStyle(
                color: TrekColors.stale,
                fontSize: 12,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 20),
          ],

          _speedControls(n),
        ],
      ),
    );
  }

  Future<void> _rename(BuildContext context, int id) async {
    final names = HikerNames.instance;
    final ctrl = TextEditingController(text: names.nameFor(id) ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: TrekColors.surfaceHigh,
        title: Text(
          'Who has ${id == GuideBle.guideId ? 'the Guide' : 'node $id'}?',
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Name'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result != null) await names.set(id, result);
  }

  List<Widget> _driftControls(NodeStatus n) => [
    _Label('Lateral drift', '${_drift.round()} m'),
    Slider(
      value: _drift,
      min: 0,
      max: 300,
      divisions: 30,
      activeColor: _drift >= 100 ? TrekColors.drift : TrekColors.trail,
      onChanged: (v) => setState(() => _drift = v),
      onChangeEnd: (v) => _link.setDrift(n.id, v.round()),
    ),
    const Text(
      'The corridor alarms past 100 m and clears again below 80 m. That '
      'gap is deliberate: without it a hiker walking the edge would flap '
      'the alert on and off every few seconds.',
      style: TextStyle(color: TrekColors.stale, fontSize: 11.5, height: 1.45),
    ),
    const SizedBox(height: 8),
    Row(
      children: [
        Expanded(
          child: OutlinedButton(
            onPressed: () {
              setState(() => _drift = 0);
              _link.setDrift(n.id, 0);
            },
            child: const Text('Back on trail'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: OutlinedButton(
            onPressed: () {
              setState(() => _drift = 150);
              _link.setDrift(n.id, 150);
            },
            child: const Text('Push off trail'),
          ),
        ),
      ],
    ),
    const SizedBox(height: 24),
  ];

  Widget _speedControls(NodeStatus n) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _Label('Walking speed', '${_speed.toStringAsFixed(1)} m/s'),
      if (n.speedPending)
        Text(
          'Walking at ${n.speed.toStringAsFixed(1)} m/s until the node '
          'confirms ${n.wantSpeed.toStringAsFixed(1)} -- the Guide keeps resending.',
          style: const TextStyle(color: TrekColors.drift, fontSize: 12),
        ),
      Slider(
        value: _speed,
        min: 0,
        max: GuideBle.maxSpeed,
        divisions: 100,
        onChanged: (v) => setState(() => _speed = v),
        onChangeEnd: (v) => _link.setSpeed(n.id, v),
      ),
      const Text(
        'A brisk hiker is about 1.4 m/s. Above that is time-lapse: a 6 km '
        'trail takes 70 minutes at walking pace and 10 at 10 m/s.',
        style: TextStyle(color: TrekColors.stale, fontSize: 11.5, height: 1.45),
      ),

      const SizedBox(height: 20),
      SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: () {
            _link.setSpeed(GuideBle.broadcastId, _speed);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Every node now walks at ${_speed.toStringAsFixed(1)} m/s',
                ),
              ),
            );
          },
          icon: const Icon(Icons.groups, size: 18),
          label: const Text('Apply this speed to everyone'),
        ),
      ),
    ],
  );
}

class _Label extends StatelessWidget {
  const _Label(this.title, this.value);

  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(
          value,
          style: monoDigits.copyWith(
            color: TrekColors.trail,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
