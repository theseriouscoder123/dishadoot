import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ble/guide_link.dart';
import '../ble/protocol.dart';
import '../geo/geo.dart';
import '../theme.dart';
import '../trails/gpx.dart';
import '../trails/trail_def.dart';
import '../trails/trail_library.dart';
import '../trek/hiker_names.dart';
import 'trek_controls.dart';

/// Choosing the trek's trail: the phone's library, importing a GPX, and
/// following a trail out to every node.
class TrailSection extends StatelessWidget {
  const TrailSection({super.key});

  @override
  Widget build(BuildContext context) {
    final lib = TrailLibrary.instance;
    return AnimatedBuilder(
      animation: Listenable.merge([lib, GuideLink.instance]),
      builder: (context, _) {
        final link = GuideLink.instance;
        final active = link.activeTrail;
        final libNames = {for (final t in lib.trails) t.name};
        // Compiled into the firmware but not in this phone's library -- a
        // newer Guide build, say. Still selectable, just not drawable.
        final guideOnly = link.trails
            .where(
              (t) =>
                  t.index != GuideBle.uploadedTrailIndex &&
                  !libNames.contains(t.name),
            )
            .toList();

        final real = lib.trails.where((t) => !t.isTestTrail).toList();
        final tests = lib.trails.where((t) => t.isTestTrail).toList();
        final locked = link.trekRunning;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (locked) const TrekLockedNote(what: 'The trail is'),
            const _SyncStatus(),
            for (final t in real)
              _TrailTile(trail: t, active: active?.id == t.id),
            OutlinedButton.icon(
              onPressed: locked ? null : () => _import(context),
              icon: const Icon(Icons.upload_file, size: 20),
              label: const Text('Import GPX file'),
            ),
            if (tests.isNotEmpty || guideOnly.isNotEmpty) ...[
              const SizedBox(height: 20),
              const Text(
                'Test trails built into the firmware',
                style: TextStyle(fontSize: 12, color: TrekColors.stale),
              ),
              const SizedBox(height: 8),
              for (final t in tests)
                _TrailTile(trail: t, active: active?.id == t.id),
              for (final g in guideOnly) _GuideOnlyTile(info: g),
            ],
            if (lib.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  lib.error!,
                  style: const TextStyle(color: TrekColors.sos, fontSize: 12),
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _import(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final t = await TrailLibrary.instance.importFromPicker();
      if (t == null) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '${t.name}: ${_fmt(t.recordedPoints)} recorded points '
            'became ${t.pointCount}, within ${t.maxErrorM.toStringAsFixed(1)} m.',
          ),
        ),
      );
      if (context.mounted) TrailDetailSheet.show(context, t);
    } on GpxException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Import failed: $e')));
    }
  }
}

String _fmt(int n) => n.toString().replaceAllMapped(
  RegExp(r'(\d)(?=(\d{3})+$)'),
  (m) => '${m[1]},',
);

/// Where the active trail has got to: phone to Guide, then Guide to nodes.
class _SyncStatus extends StatelessWidget {
  const _SyncStatus();

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: GuideLink.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final link = GuideLink.instance;
    final u = link.upload;
    final snap = link.snapshot;
    final unsynced = snap?.unsynced ?? const <NodeStatus>[];

    Widget? body;
    if (u != null && u.phase == UploadPhase.sending) {
      body = _Progress(
        icon: Icons.bluetooth,
        title: 'Sending ${u.trail.name} to the Guide',
        detail: '${u.sent} of ${u.total} points',
        value: u.fraction,
      );
    } else if (u != null && u.phase == UploadPhase.committing) {
      body = const _Progress(
        icon: Icons.verified_outlined,
        title: 'Guide is checking the trail',
        detail: 'Comparing a CRC of every point against the trail id',
      );
    } else if (u != null && u.phase == UploadPhase.failed) {
      body = _Message(
        icon: Icons.error_outline,
        colour: TrekColors.sos,
        title: 'Upload failed',
        detail: u.error ?? '',
        action: TextButton(
          onPressed: () => link.uploadTrail(u.trail),
          child: const Text('Retry'),
        ),
      );
    } else if (unsynced.isNotEmpty) {
      final nodes = (snap?.nodes ?? const <NodeStatus>[])
          .where((n) => !n.isGuide && !n.missing)
          .toList();
      final have = nodes.length - unsynced.length;
      body = _Progress(
        icon: Icons.cell_tower,
        title: snap!.distributing
            ? 'Guide is sending the trail to the nodes'
            : 'Waiting on nodes that are out of contact',
        detail:
            '$have of ${nodes.length} have it  ·  waiting on '
            '${unsynced.map((n) => n.display).join(', ')}',
        value: nodes.isEmpty ? null : have / nodes.length,
      );
    }

    if (body == null) return const SizedBox.shrink();
    return Padding(padding: const EdgeInsets.only(bottom: 12), child: body);
  }
}

class _Progress extends StatelessWidget {
  const _Progress({
    required this.icon,
    required this.title,
    required this.detail,
    this.value,
  });

  final IconData icon;
  final String title;
  final String detail;
  final double? value;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: TrekColors.guide),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: value,
              minHeight: 4,
              borderRadius: BorderRadius.circular(2),
            ),
            const SizedBox(height: 8),
            Text(
              detail,
              style: const TextStyle(fontSize: 12, color: TrekColors.textDim),
            ),
          ],
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.colour,
    required this.title,
    required this.detail,
    this.action,
  });

  final IconData icon;
  final Color colour;
  final String title;
  final String detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: colour),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: colour,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    detail,
                    style: const TextStyle(
                      fontSize: 12,
                      color: TrekColors.textDim,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }
}

class _TrailTile extends StatelessWidget {
  const _TrailTile({required this.trail, required this.active});

  final TrailDef trail;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final t = trail;
    final simplified = t.recordedPoints != t.pointCount;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => TrailDetailSheet.show(context, t),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: active ? TrekColors.trail : Colors.transparent,
              ),
            ),
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                SizedBox(
                  width: 44,
                  height: 44,
                  child: CustomPaint(
                    painter: TrailPreviewPainter(t.points, active: active),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              t.name,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _Tag(
                            t.source == TrailSource.bundled
                                ? 'built-in'
                                : 'imported',
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        simplified
                            ? '${t.lengthLabel}  ·  ${t.pointCount} pts from ${_fmt(t.recordedPoints)}'
                            : '${t.lengthLabel}  ·  ${t.pointCount} pts',
                        style: monoDigits.copyWith(
                          fontSize: 12,
                          color: TrekColors.textDim,
                        ),
                      ),
                    ],
                  ),
                ),
                if (active)
                  const Padding(
                    padding: EdgeInsets.only(left: 8),
                    child: Icon(
                      Icons.check_circle,
                      color: TrekColors.trail,
                      size: 20,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GuideOnlyTile extends StatelessWidget {
  const _GuideOnlyTile({required this.info});

  final TrailInfo info;

  @override
  Widget build(BuildContext context) {
    final link = GuideLink.instance;
    final active = link.snapshot?.trailIndex == info.index;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        child: ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: active ? TrekColors.trail : Colors.transparent,
            ),
          ),
          leading: const Icon(Icons.memory, color: TrekColors.stale),
          title: Text(info.name),
          subtitle: Text(
            '${info.lengthLabel}  ·  on the Guide only, no map',
            style: const TextStyle(fontSize: 12, color: TrekColors.textDim),
          ),
          onTap: () => link.setTrail(info.index),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: TrekColors.surfaceHigh,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: const TextStyle(fontSize: 10, color: TrekColors.textDim),
      ),
    );
  }
}

/// A trail's full account: what it cost to fit it on the mesh, and the button
/// that sends it there.
class TrailDetailSheet extends StatelessWidget {
  const TrailDetailSheet({super.key, required this.trail});

  final TrailDef trail;

  static Future<void> show(BuildContext context, TrailDef t) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: TrekColors.surface,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => TrailDetailSheet(trail: t),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = trail;
    final link = GuideLink.instance;
    final active = link.activeTrail?.id == t.id;
    final frames = (t.pointCount / 6).ceil();
    final compiled = t.source == TrailSource.bundled && t.toleranceM == 0;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t.name,
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 2),
            Text(
              'id ${t.idHex}  ·  ${t.source == TrailSource.bundled ? 'built-in' : 'imported'}',
              style: monoDigits.copyWith(fontSize: 12, color: TrekColors.stale),
            ),
            if (t.description != null) ...[
              const SizedBox(height: 8),
              Text(t.description!, style: const TextStyle(height: 1.4)),
            ],
            if (t.attribution != null) ...[
              const SizedBox(height: 4),
              Text(
                'Trail geometry ${t.attribution}',
                style: const TextStyle(fontSize: 11.5, color: TrekColors.stale),
              ),
            ],
            const SizedBox(height: 16),
            Container(
              height: 170,
              decoration: BoxDecoration(
                color: TrekColors.bg,
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.all(16),
              child: CustomPaint(
                painter: TrailPreviewPainter(
                  t.points,
                  active: true,
                  stroke: 2.5,
                ),
              ),
            ),
            const SizedBox(height: 16),
            _Stats(
              rows: [
                ('Length', t.lengthLabel),
                ('Points on the mesh', '${t.pointCount}'),
                if (t.recordedPoints != t.pointCount)
                  ('Recorded in the GPX', _fmt(t.recordedPoints)),
                if (!compiled)
                  (
                    'Simplification tolerance',
                    '${t.toleranceM.toStringAsFixed(1)} m',
                  ),
                (
                  'Worst error vs the GPX',
                  '${t.maxErrorM.toStringAsFixed(2)} m',
                ),
                (
                  'Mesh frames to send',
                  compiled ? 'none, already on every node' : '$frames',
                ),
              ],
            ),
            if (t.notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              for (final n in t.notes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '• $n',
                    style: const TextStyle(
                      fontSize: 12,
                      color: TrekColors.drift,
                      height: 1.4,
                    ),
                  ),
                ),
            ],
            const SizedBox(height: 8),
            Text(
              compiled
                  ? 'This trail is compiled into the firmware, so selecting it '
                        'sends one small command and nothing else.'
                  : 'The worst error is measured against the corridor the nodes '
                        'actually use: nothing a node judges "on trail" moved '
                        'further than this from where the GPX says the path is. '
                        'Against a 100 m corridor, a few metres is noise.',
              style: const TextStyle(
                fontSize: 12,
                color: TrekColors.stale,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 18),
            if (active)
              const _Message(
                icon: Icons.check_circle,
                colour: TrekColors.trail,
                title: 'This is the trek\'s trail',
                detail: 'The Guide is running it now.',
              ),
            if (!active && link.trekRunning)
              const TrekLockedNote(what: 'The trail is')
            else if (!active)
              FilledButton.icon(
                onPressed: link.connected
                    ? () {
                        link.useTrail(t);
                        Navigator.pop(context);
                      }
                    : null,
                icon: Icon(compiled ? Icons.check : Icons.send, size: 20),
                label: Text(
                  compiled
                      ? 'Use this trail'
                      : 'Send to the Guide and every node',
                ),
              ),
            if (t.source == TrailSource.imported && !active) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () async {
                  await TrailLibrary.instance.remove(t);
                  if (context.mounted) Navigator.pop(context);
                },
                style: TextButton.styleFrom(foregroundColor: TrekColors.sos),
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Remove from this phone'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Stats extends StatelessWidget {
  const _Stats({required this.rows});

  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (final (k, v) in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  k,
                  style: const TextStyle(
                    color: TrekColors.textDim,
                    fontSize: 13,
                  ),
                ),
                Text(
                  v,
                  style: monoDigits.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// The trail's shape, fitted to whatever box it is given.
class TrailPreviewPainter extends CustomPainter {
  TrailPreviewPainter(this.points, {this.active = false, this.stroke = 2});

  final List<GeoPoint> points;
  final bool active;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    final o = points.first;
    final xy = [for (final p in points) toLocalMeters(p, o)];
    final minX = xy.map((p) => p.x).reduce(math.min);
    final maxX = xy.map((p) => p.x).reduce(math.max);
    final minY = xy.map((p) => p.y).reduce(math.min);
    final maxY = xy.map((p) => p.y).reduce(math.max);
    final s = math.min(
      size.width / math.max(maxX - minX, 1),
      size.height / math.max(maxY - minY, 1),
    );
    final ox = (size.width - (maxX - minX) * s) / 2;
    final oy = (size.height - (maxY - minY) * s) / 2;

    Offset px(LocalXY p) =>
        Offset(ox + (p.x - minX) * s, size.height - oy - (p.y - minY) * s);

    final path = Path()..moveTo(px(xy.first).dx, px(xy.first).dy);
    for (final p in xy.skip(1)) {
      final o = px(p);
      path.lineTo(o.dx, o.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = active ? TrekColors.trail : TrekColors.textDim,
    );
    canvas.drawCircle(
      px(xy.first),
      stroke + 1.5,
      Paint()..color = TrekColors.trail,
    );
  }

  @override
  bool shouldRepaint(TrailPreviewPainter old) =>
      old.points != points || old.active != active;
}
