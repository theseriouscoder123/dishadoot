import 'package:flutter/material.dart';

import '../ble/guide_link.dart';
import '../ble/protocol.dart';
import '../theme.dart';
import '../trek/hiker_names.dart';
import '../trek/trek_summary.dart';
import '../widgets/trail_section.dart';
import '../widgets/brand.dart';
import '../widgets/trek_controls.dart';

/// Where every trek begins: the app is in charge until Start trek, and this
/// screen is everything that happens before it -- the trail, who is on the
/// trek and who has which box, how fast the simulated hikers walk, how often
/// the Guide polls -- ending in the Start button. Locked while a trek runs.
///
/// A plain scroll view rather than a lazy sliver list on purpose: the roster
/// rebuilds this screen every second, and a lazy list recycling a Slider's
/// element while it was being dragged is what crashed the poll slider.
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  /// Null until the leader touches the chips. While it is null the screen
  /// mirrors whatever the Guide reports, so opening Setup mid-trek shows the
  /// real roster rather than a stale local guess.
  Set<int>? _pending;
  double _poll = 5;
  bool _pollInitialised = false;
  double _groupSpeed = 1.4;
  bool _speedInitialised = false;

  GuideLink get _link => GuideLink.instance;

  Set<int> _enrolledFromGuide() {
    final nodes = _link.snapshot?.nodes ?? const [];
    return nodes
        .where((n) => n.enrolled && !n.isGuide)
        .map((n) => n.id)
        .toSet();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final link = _link;
    final snap = link.snapshot;
    final locked = link.trekRunning;

    if (!_pollInitialised && snap != null && snap.pollSeconds > 0) {
      _poll = snap.pollSeconds.toDouble().clamp(2, 30);
      _pollInitialised = true;
    }
    if (!_speedInitialised && snap != null) {
      for (final n in snap.nodes) {
        if (n.isGuide && n.reportsSpeed) {
          _groupSpeed = n.wantSpeed.clamp(0.5, GuideBle.maxSpeed);
          _speedInitialised = true;
        }
      }
    }

    // The radio decides how fast the Guide can poll, not the leader. The
    // Guide reports what a POLL and a STATUS cost it; with ESP-NOW that is a
    // millisecond and the floor stays where it always was, and with LoRa it
    // grows with the spreading factor and the size of the group.
    final hikers = (snap?.nodes ?? const <NodeStatus>[])
        .where((n) => n.enrolled && !n.isGuide)
        .length;
    final minPoll = link.meshStats?.minPollSeconds(hikers == 0 ? 1 : hikers) ?? 2;
    if (_poll < minPoll) _poll = minPoll.toDouble();

    final selected = _pending ?? _enrolledFromGuide();
    final byId = {for (final n in snap?.nodes ?? const <NodeStatus>[]) n.id: n};

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        leading: const BrandLeading(),
        leadingWidth: BrandLeading.width,
        title: const Text('Setup'),
        actions: [
          IconButton(
            tooltip: 'Disconnect',
            onPressed: link.disconnect,
            icon: const Icon(Icons.link_off),
          ),
        ],
      ),
      bottomNavigationBar: const _StartBar(),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (locked) const TrekLockedNote(what: 'Setup is'),
            const _Section('Trail'),
            const TrailSection(),

            const SizedBox(height: 28),
            const _Section('Group'),
            const _Note(
              'Tick the boxes handed out at the trailhead and write who is '
              'carrying each one. A ticked box that never reports in shows as '
              'missing -- the case that matters, since nobody notices a hiker '
              'who was never counted. Names stay on this phone.',
            ),
            const SizedBox(height: 12),
            for (final id in nameableIds)
              _CheckInRow(
                key: ValueKey('checkin-$id'),
                id: id,
                node: byId[id],
                enrolled: id == GuideBle.guideId || selected.contains(id),
                locked: locked,
                trekRunning: link.trekRunning,
                onEnrolled: (on) => setState(() {
                  final next = {...selected};
                  on ? next.add(id) : next.remove(id);
                  _pending = next;
                }),
              ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: locked
                        ? null
                        : () async {
                            setState(() => _pending = {});
                            await link.setEnrollment(const []);
                            _toast('Accepting any node that reports in');
                          },
                    child: const Text('Accept anyone'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: selected.isEmpty || locked
                        ? null
                        : () async {
                            await link.setEnrollment(selected.toList()..sort());
                            _toast(
                              'Group of ${selected.length} sent to the Guide',
                            );
                          },
                    child: const Text('Set group'),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 28),
            const _Section('Walking speed'),
            const _Note(
              'How fast the simulated hikers walk. A brisk hiker is about '
              '1.4 m/s; above that is time-lapse -- a 6 km trail takes 70 '
              'minutes at walking pace and 10 at 10 m/s. Tap a speed in the '
              'group above to set one hiker on their own.',
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Slider(
                    key: const ValueKey('group-speed'),
                    value: _groupSpeed,
                    min: 0.5,
                    max: GuideBle.maxSpeed,
                    divisions: 95,
                    onChanged: locked
                        ? null
                        : (v) => setState(() {
                            _groupSpeed = v;
                            _speedInitialised = true;
                          }),
                  ),
                ),
                _Value('${_groupSpeed.toStringAsFixed(1)} m/s', width: 84),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: locked
                        ? null
                        : () async {
                            await link.setSpeedForAll(_groupSpeed);
                            _toast(
                              'Everyone walks at '
                              '${_groupSpeed.toStringAsFixed(1)} m/s',
                            );
                          },
                    icon: const Icon(Icons.groups, size: 18),
                    label: const Text('Everyone'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: locked
                        ? null
                        : () async {
                            await link.setSpeedForAll(
                              _groupSpeed,
                              spread: true,
                            );
                            _toast(
                              'Each hiker a little faster or slower than '
                              '${_groupSpeed.toStringAsFixed(1)} m/s',
                            );
                          },
                    icon: const Icon(Icons.stacked_line_chart, size: 18),
                    label: const Text('Spread out'),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 28),
            const _Section('Poll interval'),
            const _Note(
              'How often the Guide asks every node for a position during a '
              'trek. Faster means the leader sees a problem sooner and every '
              'node spends more of its battery on the radio.',
            ),
            Row(
              children: [
                Expanded(
                  // No value bubble (the figure is beside it) and a fixed
                  // key: the bubble is an overlay tied to this element, and a
                  // roster rebuild mid-drag orphaned it.
                  child: Slider(
                    key: const ValueKey('poll-interval'),
                    value: _poll.clamp(minPoll, 30).toDouble(),
                    min: minPoll.toDouble(),
                    max: 30,
                    divisions: 30 - minPoll,
                    onChanged: locked
                        ? null
                        : (v) => setState(() {
                            _poll = v;
                            _pollInitialised = true;
                          }),
                    onChangeEnd: (v) => link.setPollInterval(v.round()),
                  ),
                ),
                _Value('${_poll.clamp(minPoll, 30).round()}s', width: 44),
              ],
            ),
            if (minPoll > 2) _RadioFloorNote(stats: link.meshStats, min: minPoll),

            const SizedBox(height: 28),
            const _Section('Mesh'),
            const _Note(
              'What the radios have actually done. Relayed frames are the ones '
              'this Guide passed on for a node it could not reach directly, and '
              'duplicates are the copies the de-dup cache threw away -- '
              'together they are the difference between a mesh and four nodes '
              'shouting at one box.',
            ),
            const SizedBox(height: 10),
            const _MeshPanel(),

            const SizedBox(height: 28),
            const _Section('Link'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    _row('Guide', GuideBle.deviceName),
                    _row('Negotiated MTU', '${link.mtu} bytes'),
                    _row('Roster packets', '${link.rosterPackets}'),
                    if (link.mtu < GuideBle.minUsefulMtu)
                      const Padding(
                        padding: EdgeInsets.only(top: 10),
                        child: Text(
                          'That MTU is too small to carry a full roster. '
                          'Disconnect and reconnect to renegotiate.',
                          style: TextStyle(
                            color: TrekColors.drift,
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          k,
          style: const TextStyle(color: TrekColors.textDim, fontSize: 13),
        ),
        Text(v, style: monoDigits.copyWith(fontSize: 13)),
      ],
    ),
  );

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
}

/// Pinned to the bottom of Setup: the one action the whole screen leads to.
class _StartBar extends StatelessWidget {
  const _StartBar();

  // Const, so it would never rebuild with its parent: it listens itself.
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final link = GuideLink.instance;
    final snap = link.snapshot;
    final hikers = (snap?.nodes ?? const <NodeStatus>[])
        .where((n) => !n.isGuide)
        .toList();
    final present = hikers.where((n) => !n.missing && !n.stale).length;

    return Material(
      color: TrekColors.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      link.trekPaused
                          ? 'Trek paused'
                          : link.trekRunning
                          ? 'Trek in progress'
                          : link.trailName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      hikers.isEmpty
                          ? 'no hikers reporting yet'
                          : '$present of ${hikers.length} hikers reporting',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: TrekColors.textDim,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              link.trekRunning
                  ? const TrekRunControls(compact: true)
                  : FilledButton.icon(
                      onPressed: snap == null
                          ? null
                          : () => confirmStartTrek(context),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('Start trek'),
                    ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The Guide's own counters, read on demand. Nothing here is needed to run a
/// trek; it is the evidence that the protocol underneath is doing its job.
class _MeshPanel extends StatefulWidget {
  const _MeshPanel();

  @override
  State<_MeshPanel> createState() => _MeshPanelState();
}

class _MeshPanelState extends State<_MeshPanel> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final link = GuideLink.instance;
      if (link.connected && link.meshStats == null) link.requestStats();
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final link = GuideLink.instance;
    final m = link.meshStats;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    m == null
                        ? 'No figures yet'
                        : 'Guide up ${formatDuration(m.uptimeSeconds * 1000)}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (link.statsPending)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  IconButton(
                    tooltip: 'Refresh',
                    visualDensity: VisualDensity.compact,
                    onPressed: link.connected ? link.requestStats : null,
                    icon: const Icon(Icons.refresh, size: 18),
                  ),
              ],
            ),
            if (m != null) ...[
              const SizedBox(height: 4),
              _row('Frames received', '${m.received}'),
              _row('Delivered to this node', '${m.delivered}'),
              _row('Relayed onward', '${m.relayed}', good: m.relayed > 0),
              _row('Duplicates suppressed', '${m.duplicates}'),
              _row('Frames sent', '${m.transmitted}'),
              _row('Send failures', '${m.txFailed}', warn: m.txFailed > 0),
              _row('Queue drops', '${m.queueDrops}', warn: m.queueDrops > 0),
              _row('Malformed', '${m.malformed}', warn: m.malformed > 0),
              _row('Polls sent', '${m.pollsSent}'),
              _row('Rows logged', '${m.loggedRows}'),
              _row('Free memory', '${m.freeHeapKb} KB'),
            ] else
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'Connect to the Guide and refresh to read them.',
                  style: TextStyle(fontSize: 12, color: TrekColors.stale),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _row(String k, String v, {bool warn = false, bool good = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              k,
              style: const TextStyle(color: TrekColors.textDim, fontSize: 13),
            ),
            Text(
              v,
              style: monoDigits.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: warn
                    ? TrekColors.drift
                    : good
                    ? TrekColors.trail
                    : TrekColors.text,
              ),
            ),
          ],
        ),
      );
}

class _Section extends StatelessWidget {
  const _Section(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, top: 4),
      child: Text(
        title.toUpperCase(),
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: TrekColors.textDim,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 12.5,
        color: TrekColors.stale,
        height: 1.5,
      ),
    );
  }
}

class _Value extends StatelessWidget {
  const _Value(this.text, {required this.width});

  final String text;
  final double width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Text(
        text,
        textAlign: TextAlign.end,
        style: monoDigits.copyWith(
          fontWeight: FontWeight.w600,
          color: TrekColors.trail,
        ),
      ),
    );
  }
}

/// One box in the group: whether it is on this trek, who has it, what it is
/// doing right now, and how fast it walks.
class _CheckInRow extends StatefulWidget {
  const _CheckInRow({
    super.key,
    required this.id,
    required this.node,
    required this.enrolled,
    required this.locked,
    required this.trekRunning,
    required this.onEnrolled,
  });

  final int id;

  /// As the Guide last reported it; null if it has never been on the roster.
  final NodeStatus? node;
  final bool enrolled;
  final bool locked;
  final bool trekRunning;
  final ValueChanged<bool> onEnrolled;

  @override
  State<_CheckInRow> createState() => _CheckInRowState();
}

class _CheckInRowState extends State<_CheckInRow> {
  late final TextEditingController _name = TextEditingController(
    text: HikerNames.instance.nameFor(widget.id) ?? '',
  );

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  (String, Color) get _state {
    final n = widget.node;
    if (n == null) {
      return widget.enrolled
          ? ('not heard yet', TrekColors.stale)
          : ('off', TrekColors.stale);
    }
    if (n.missing) return ('missing', TrekColors.sos);
    if (n.sos) return ('SOS', TrekColors.sos);
    if (n.stale) return ('no signal', TrekColors.stale);
    if (n.arrived) return ('finished', TrekColors.guide);
    if (widget.trekRunning) {
      return n.walking
          ? ('walking', TrekColors.trail)
          : ('waiting', TrekColors.drift);
    }
    return ('at the trailhead', TrekColors.trail);
  }

  @override
  Widget build(BuildContext context) {
    final isGuide = widget.id == GuideBle.guideId;
    final label = isGuide
        ? 'Guide'
        : 'Node ${widget.id.toRadixString(16).toUpperCase()}';
    final n = widget.node;
    final (state, colour) = _state;
    final heard = n != null && !n.missing;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 44,
                  child: isGuide
                      // The leader is always on their own trek.
                      ? const Icon(
                          Icons.flag,
                          size: 20,
                          color: TrekColors.guide,
                        )
                      : Checkbox(
                          value: widget.enrolled,
                          onChanged: widget.locked
                              ? null
                              : (v) => widget.onEnrolled(v ?? false),
                        ),
                ),
                Text(
                  label,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 8),
                Icon(Icons.circle, size: 8, color: colour),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    state,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: colour),
                  ),
                ),
                if (heard && n.reportsSpeed)
                  _SpeedChip(
                    node: n,
                    enabled: !widget.locked,
                    onTap: () => _editSpeed(context, n),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                onChanged: (v) => HikerNames.instance.set(widget.id, v),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: isGuide ? 'Leader\'s name' : 'Who is carrying it?',
                  hintStyle: const TextStyle(
                    color: TrekColors.stale,
                    fontSize: 13,
                  ),
                  filled: true,
                  fillColor: TrekColors.bg,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editSpeed(BuildContext context, NodeStatus n) async {
    final v = await showDialog<double>(
      context: context,
      builder: (_) => _SpeedDialog(
        title: HikerNames.instance.label(n.id),
        initial: n.wantSpeed.clamp(0.5, GuideBle.maxSpeed),
      ),
    );
    if (v != null) await GuideLink.instance.setSpeed(n.id, v);
  }
}

class _SpeedChip extends StatelessWidget {
  const _SpeedChip({
    required this.node,
    required this.enabled,
    required this.onTap,
  });

  final NodeStatus node;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pending = node.speedPending;
    final c = pending ? TrekColors.drift : TrekColors.textDim;
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: TrekColors.bg,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.directions_walk, size: 14, color: c),
            const SizedBox(width: 4),
            Text(
              '${node.wantSpeed.toStringAsFixed(1)} m/s',
              style: monoDigits.copyWith(fontSize: 12, color: c),
            ),
            if (pending) ...[
              const SizedBox(width: 6),
              // The node has not confirmed it yet; the Guide keeps resending.
              const SizedBox(
                width: 10,
                height: 10,
                child: CircularProgressIndicator(
                  strokeWidth: 1.5,
                  color: TrekColors.drift,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SpeedDialog extends StatefulWidget {
  const _SpeedDialog({required this.title, required this.initial});

  final String title;
  final double initial;

  @override
  State<_SpeedDialog> createState() => _SpeedDialogState();
}

class _SpeedDialogState extends State<_SpeedDialog> {
  late double _v = widget.initial;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: TrekColors.surfaceHigh,
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${_v.toStringAsFixed(1)} m/s',
            style: monoDigits.copyWith(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: TrekColors.trail,
            ),
          ),
          Slider(
            value: _v,
            min: 0.5,
            max: GuideBle.maxSpeed,
            divisions: 95,
            onChanged: (v) => setState(() => _v = v),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _v),
          child: const Text('Set'),
        ),
      ],
    );
  }
}

/// Says why the slider will not go any lower. Without this the leader just
/// finds a control that mysteriously stops short -- and the honest reason is
/// interesting: the air is busy for that long.
class _RadioFloorNote extends StatelessWidget {
  const _RadioFloorNote({required this.stats, required this.min});

  final MeshStats? stats;
  final int min;

  @override
  Widget build(BuildContext context) {
    final radio = stats?.radioName ?? '';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.radio_outlined, size: 15, color: TrekColors.drift),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              radio.isEmpty
                  ? 'The radio cannot poll faster than every ${min}s with this '
                        'many nodes -- one round of asking everyone takes that '
                        'long on the air.'
                  : 'On $radio, one round of asking everyone takes about '
                        '${min}s on the air with this many nodes, so the Guide '
                        'cannot poll faster than that.',
              style: const TextStyle(
                fontSize: 12,
                color: TrekColors.drift,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
